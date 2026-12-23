// FibEngineModule.mqh — First-Class Real-Time Per-Wave Fibonacci Engine (IIziModule).
//
// Plugs directly into CModuleBus right after CWaveInfoModule so every tick (250ms) and
// every bar close maintains an authoritative, restart-safe real-time Fibonacci state:
//   1. Dual-Scale Structural Anchoring:
//        - Active Wave Retracement Leg (A -> B): stretches live as wave makes new peaks.
//        - Structural Extension Leg (ABC): walks m_waveInfo.GetHistory(0..4) for the
//          nearest qualifying >= 1.5 ATR swing (eliminating tiny-ripple ext=4.4x artifacts)
//          and projects 100%, 127.2%, 161.8%, 200.0%, and 261.8%.
//   2. Real-Time State Machine & Bus Events:
//        - Tracks IMPULSE -> SHALLOW -> GOLDEN -> DEEP -> BROKEN and EXT100..EXT261.
//        - Detects Golden Pocket (38.2%-61.8%) wick touch + live rejection snap-back.
//        - Detects clean closed-bar breaks past 161.8% -> auto-promotes target to 200%/261.8%.
//        - Publishes EVT_FIB_ZONE_CHANGED, EVT_FIB_GOLDEN_TOUCH, EVT_FIB_EXT_REACHED,
//          and EVT_FIB_STRUCTURE_BROKEN onto CModuleBus.
//   3. Real-Time Confluence Scoring (Fib x S/R x Volume Profile):
//        - Scores every key level (1=Fib only, 2=Fib+S/R or Fib+VP, 3=Fib+S/R+VP).
//   4. Unified Real-Time Chart Visuals + JSON Stream:
//        - Draws zero-flicker shaded Golden Pocket + active extension ladder on MT5.
//        - Emits compact JSON for /heartbeat so Webapp (:9000) & Mini-App (:9101)
//          render the exact same live per-wave Fib grid.
#ifndef IZIWAVE_MODULE_FIB_ENGINE_MQH
#define IZIWAVE_MODULE_FIB_ENGINE_MQH

#include <iziWave/Core/WaveInfoModule.mqh>
#include <iziWave/Core/FibTypes.mqh>
#include <iziWave/SrZones.mqh>

#define XAU_FIB_OBJ_PREFIX "xau_fib_"

class CFibEngineModule : public IIziModule
  {
private:
   CSrZoneSet *m_srZones;
   SFibState   m_state;
   long        m_lastWaveId;
   ENUM_FIB_ZONE m_lastZone;
   bool        m_emittedGoldenTouch;
   bool        m_emittedBroken;
   int         m_lastEmittedExtTier;
   datetime    m_lastBarScan;
   string      m_lastDrawKey;

   // Upgrade #2: Per-wave locked structural extension ruler (prevents mid-wave ATR-spike jumps)
   bool        m_rulerLocked;
   double      m_lockedExtBaseRange;
   double      m_lockedExtAnchorC;
   double      m_lockedPriorFlipRet;

   // Upgrade #3a: Cached confluence scores & tags (zero wasted S/R x VP scans between bar/peak moves)
   bool        m_confCacheValid;
   datetime    m_confCacheBar;
   double      m_confCacheB;
   double      m_confCachePoc;
   string      m_confTags[7];

   // Upgrade #4: One-time restart-proof closed-bar backfill per wave attach
   bool        m_backfilledWave;

   static string JsonEsc(string s)
     {
      string out = s;
      StringReplace(out, "\\", "\\\\");
      StringReplace(out, "\"", "\\\"");
      return out;
     }

   void ResetPerWaveCaches()
     {
      m_lastZone           = FIB_ZONE_NONE;
      m_emittedGoldenTouch = false;
      m_emittedBroken      = false;
      m_lastEmittedExtTier = 0;
      m_rulerLocked        = false;
      m_lockedExtBaseRange = 0.0;
      m_lockedExtAnchorC   = 0.0;
      m_lockedPriorFlipRet = -1.0;
      m_confCacheValid     = false;
      m_confCacheBar       = 0;
      m_confCacheB         = 0.0;
      m_confCachePoc       = 0.0;
      for(int i = 0; i < 7; i++) m_confTags[i] = "";
      m_backfilledWave     = false;
     }

   // Scores Fib x S/R x VP confluence (1 = Fib only, 2 = Fib+SR or Fib+VP, 3 = Fib+SR+VP)
   int ScoreLevelConfluence(double lvlPx, double atrVal, const SWaveState &w, string &outTag) const
     {
      outTag = "";
      if(lvlPx <= 0.0 || atrVal <= 0.0) return 1;
      double tol = 0.25 * atrVal;
      bool hitSr = false;
      bool hitVp = false;
      string srTag = "";
      string vpTag = "";

      if(m_srZones != NULL && m_srZones.Seeded())
        {
         for(int ti = m_srZones.TierCount() - 1; ti >= 0 && !hitSr; ti--)
           {
            CSrZoneTier *tier = m_srZones.Tier(ti);
            if(tier == NULL) continue;
            for(int role = 0; role <= 1; role++)
              {
               SrZone cz;
               if(tier.GetCanonical(role, cz) && !cz.projected)
                 {
                  if(lvlPx >= (cz.lo - tol) && lvlPx <= (cz.hi + tol))
                    {
                     hitSr = true;
                     srTag = (cz.label != "") ? cz.label : tier.Name();
                     break;
                    }
                 }
              }
           }
        }

      if(w.vpPoc > 0.0 && MathAbs(lvlPx - w.vpPoc) <= tol)
        {
         hitVp = true;
         vpTag = "POC";
        }
      else if(w.vpVah > 0.0 && MathAbs(lvlPx - w.vpVah) <= tol)
        {
         hitVp = true;
         vpTag = "VAH";
        }
      else if(w.vpVal > 0.0 && MathAbs(lvlPx - w.vpVal) <= tol)
        {
         hitVp = true;
         vpTag = "VAL";
        }

      if(hitSr && hitVp) { outTag = srTag + "+" + vpTag; return 3; }
      if(hitSr)          { outTag = srTag; return 2; }
      if(hitVp)          { outTag = vpTag; return 2; }
      return 1;
     }

   void CheckClosestActiveLevel(double livePx, double atrVal)
     {
      m_state.activeLevelLabel   = "";
      m_state.activeLevelPrice   = 0.0;
      m_state.activeClusterScore = 0;
      m_state.activeClusterTag   = "";
      if(livePx <= 0.0 || atrVal <= 0.0) return;

      double prices[7]   = { m_state.ret382, m_state.ret500, m_state.ret618,
                             m_state.ext1272, m_state.ext1618, m_state.ext2000, m_state.ext2618 };
      string labels[7]   = { "38.2%", "50.0%", "61.8%", "127.2%", "161.8%", "200.0%", "261.8%" };
      int    clusters[7] = { m_state.ret382Cluster, m_state.ret500Cluster, m_state.ret618Cluster,
                             m_state.ext1272Cluster, m_state.ext1618Cluster, m_state.ext2000Cluster, m_state.ext2618Cluster };

      double bestDist = 0.30 * atrVal;
      int    bestIdx  = -1;
      for(int i = 0; i < 7; i++)
        {
         if(prices[i] <= 0.0) continue;
         double d = MathAbs(livePx - prices[i]);
         if(d <= bestDist)
           {
            bestDist = d;
            bestIdx  = i;
           }
        }
      if(bestIdx >= 0)
        {
         m_state.activeLevelLabel   = labels[bestIdx];
         m_state.activeLevelPrice   = prices[bestIdx];
         m_state.activeClusterScore = clusters[bestIdx];
         m_state.activeClusterTag   = m_confTags[bestIdx];
        }
     }

   // Upgrade #3b: Zero-flicker in-place horizontal ray + right-aligned label upsert
   void DrawRay(string suffix, double price, datetime tLeft, datetime tRight,
                color clr, ENUM_LINE_STYLE style, int width, string label, datetime lblTime = 0)
     {
      string ln = XAU_FIB_OBJ_PREFIX + suffix + "_ln";
      string lb = XAU_FIB_OBJ_PREFIX + suffix + "_lb";
      if(price <= 0.0)
        {
         if(ObjectFind(0, ln) >= 0) ObjectDelete(0, ln);
         if(ObjectFind(0, lb) >= 0) ObjectDelete(0, lb);
         return;
        }
      if(ObjectFind(0, ln) < 0)
        {
         if(ObjectCreate(0, ln, OBJ_TREND, 0, tLeft, price, tRight, price))
           {
            ObjectSetInteger(0, ln, OBJPROP_RAY_RIGHT, false);
            ObjectSetInteger(0, ln, OBJPROP_BACK, true);
            ObjectSetInteger(0, ln, OBJPROP_SELECTABLE, false);
            ObjectSetInteger(0, ln, OBJPROP_HIDDEN, true);
           }
        }
      else
        {
         ObjectMove(0, ln, 0, tLeft, price);
         ObjectMove(0, ln, 1, tRight, price);
        }
      if(ObjectFind(0, ln) >= 0)
        {
         ObjectSetInteger(0, ln, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, ln, OBJPROP_STYLE, style);
         ObjectSetInteger(0, ln, OBJPROP_WIDTH, width);
        }

      datetime effectiveLblTime = (lblTime > 0) ? lblTime : tRight;
      if(ObjectFind(0, lb) < 0)
        {
         if(ObjectCreate(0, lb, OBJ_TEXT, 0, effectiveLblTime, price))
           {
            ObjectSetInteger(0, lb, OBJPROP_FONTSIZE, 7);
            ObjectSetString(0, lb, OBJPROP_FONT, "Consolas");
            ObjectSetInteger(0, lb, OBJPROP_ANCHOR, ANCHOR_RIGHT_LOWER);
            ObjectSetInteger(0, lb, OBJPROP_SELECTABLE, false);
            ObjectSetInteger(0, lb, OBJPROP_HIDDEN, true);
            ObjectSetInteger(0, lb, OBJPROP_BACK, false);
           }
        }
      else
        {
         ObjectMove(0, lb, 0, effectiveLblTime, price);
        }
      if(ObjectFind(0, lb) >= 0)
        {
         ObjectSetString(0, lb, OBJPROP_TEXT, label + " ");
         ObjectSetInteger(0, lb, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, lb, OBJPROP_ANCHOR, ANCHOR_RIGHT_LOWER);
        }
     }

   void RemoveRay(string suffix)
     {
      string ln = XAU_FIB_OBJ_PREFIX + suffix + "_ln";
      string lb = XAU_FIB_OBJ_PREFIX + suffix + "_lb";
      if(ObjectFind(0, ln) >= 0) ObjectDelete(0, ln);
      if(ObjectFind(0, lb) >= 0) ObjectDelete(0, lb);
     }

   // Upgrade #4: Fast 1-time closed-bar backfill on wave attach / MT5 restart
   void BackfillWaveHistoryFromBars(const SWaveState &wave, bool isBuy, double atr)
     {
      if(m_backfilledWave) return;
      m_backfilledWave = true;
      if(!m_state.valid || wave.startTime <= 0 || wave.barsAlive < 2 || atr <= 0.0) return;

      int startShift = iBarShift(_Symbol, PERIOD_CURRENT, wave.startTime, false);
      if(startShift < 1) return;
      int maxScan = MathMin(startShift, 120);
      double clearBuf = 0.15 * atr;

      for(int idx = maxScan; idx >= 1; idx--)
        {
         datetime bt = iTime(_Symbol, PERIOD_CURRENT, idx);
         if(bt < wave.startTime) continue;
         double bc = iClose(_Symbol, PERIOD_CURRENT, idx);
         double bh = iHigh(_Symbol, PERIOD_CURRENT, idx);
         double bl = iLow(_Symbol, PERIOD_CURRENT, idx);
         if(bc <= 0.0) continue;

         // Restore structural breakdown (>78.6% closed break)
         if(m_state.ret786 > 0.0 && !m_state.structureBroken)
           {
            bool broke786 = isBuy ? (bc < m_state.ret786) : (bc > m_state.ret786);
            if(broke786)
              {
               m_state.structureBroken = true;
               m_emittedBroken = true;
              }
           }

         // Restore clean extension breaks (161.8% -> 200% -> 261.8%)
         if(m_state.ext1618 > 0.0)
           {
            bool cleared200 = (m_state.ext2000 > 0.0) &&
                              (isBuy ? (bc >= m_state.ext2000 + clearBuf) : (bc <= m_state.ext2000 - clearBuf));
            bool cleared161 = isBuy ? (bc >= m_state.ext1618 + clearBuf) : (bc <= m_state.ext1618 - clearBuf);
            if(cleared200 && m_state.extCleanBreaks < 2)      m_state.extCleanBreaks = 2;
            else if(cleared161 && m_state.extCleanBreaks < 1) m_state.extCleanBreaks = 1;
           }

         // Restore Golden Pocket wick touch strictly after wave peak bar
         if(wave.peakTime > 0 && bt > wave.peakTime && m_state.ret382 > 0.0 && !m_state.goldenTouched)
           {
            bool hitGp = isBuy ? (bl <= m_state.ret382) : (bh >= m_state.ret382);
            if(hitGp) m_state.goldenTouched = true;
           }
        }
     }

   static string ClusterBadge(int sc)
     {
      if(sc >= 3) return " *3";
      if(sc == 2) return " *2";
      return "";
     }

public:
   CFibEngineModule()
      : IIziModule("fib_engine", true),
        m_srZones(NULL),
        m_lastWaveId(0),
        m_lastZone(FIB_ZONE_NONE),
        m_emittedGoldenTouch(false),
        m_emittedBroken(false),
        m_lastEmittedExtTier(0),
        m_lastBarScan(0),
        m_lastDrawKey(""),
        m_rulerLocked(false),
        m_lockedExtBaseRange(0.0),
        m_lockedExtAnchorC(0.0),
        m_lockedPriorFlipRet(-1.0),
        m_confCacheValid(false),
        m_confCacheBar(0),
        m_confCacheB(0.0),
        m_confCachePoc(0.0),
        m_backfilledWave(false)
     {
      m_state.Reset();
      ResetPerWaveCaches();
     }

   void Configure(CSrZoneSet *srZones)
     {
      m_srZones = srZones;
     }

   const SFibState State() const { return m_state; }

   string StateSummary(bool fibFilterOn, bool fibTradeOn = false) const
     {
      string mode = (fibFilterOn && fibTradeOn) ? "ON+T"
                  : (fibFilterOn ? "ON" : (fibTradeOn ? "TRADE" : "OFF"));
      if(!m_state.valid) return mode;
      string zt = m_state.ZoneTag();
      string out = mode;
      if(zt != "") out += " " + zt;
      if(m_state.curRetracePct >= 0.0)
         out += StringFormat(" ret=%.0f%%", m_state.curRetracePct * 100.0);
      if(m_state.curExtPct > 0.0)
         out += StringFormat(" ext=%.2fx", m_state.curExtPct);
      if(m_state.activeClusterScore >= 2)
         out += StringFormat(" *%d", m_state.activeClusterScore);
      return out;
     }

   // Compact JSON streamed on /heartbeat so Webapp (:9000) & Mini-App (:9101) draw the exact
   // live wave Fib levels in real time (zero client-side recomputation drift!).
   string BuildFibJson(bool fibFilterOn, bool drawChart, bool fibTradeOn = false) const
     {
      if(!m_state.valid) return "";
      int dg = _Digits;
      if(dg < 0 || dg > 5) dg = 2;
      string j = "{";
      j += "\"wave_id\":" + (string)m_state.waveId;
      j += ",\"dir\":\"" + SignalToString(m_state.dir) + "\"";
      j += ",\"enabled\":" + (fibFilterOn ? "true" : "false");
      j += ",\"fib_trade\":" + (fibTradeOn ? "true" : "false");
      j += ",\"draw\":" + (drawChart ? "true" : "false");
      j += ",\"t_a\":" + (string)(long)m_state.retAnchorATime;
      j += ",\"a\":" + DoubleToString(m_state.retAnchorA, dg);
      j += ",\"b\":" + DoubleToString(m_state.retAnchorB, dg);
      j += ",\"r236\":" + DoubleToString(m_state.ret236, dg);
      j += ",\"r382\":" + DoubleToString(m_state.ret382, dg);
      j += ",\"r500\":" + DoubleToString(m_state.ret500, dg);
      j += ",\"r618\":" + DoubleToString(m_state.ret618, dg);
      j += ",\"r786\":" + DoubleToString(m_state.ret786, dg);
      j += ",\"e1000\":" + DoubleToString(m_state.ext1000, dg);
      j += ",\"e1272\":" + DoubleToString(m_state.ext1272, dg);
      j += ",\"e1618\":" + DoubleToString(m_state.ext1618, dg);
      j += ",\"e2000\":" + DoubleToString(m_state.ext2000, dg);
      j += ",\"e2618\":" + DoubleToString(m_state.ext2618, dg);
      j += ",\"ret_pct\":" + DoubleToString(MathMax(0.0, m_state.curRetracePct), 3);
      j += ",\"ext_pct\":" + DoubleToString(MathMax(0.0, m_state.curExtPct), 3);
      j += ",\"zone\":\"" + m_state.ZoneTag() + "\"";
      j += ",\"active_lvl\":\"" + JsonEsc(m_state.activeLevelLabel) + "\"";
      j += ",\"cluster\":" + (string)m_state.activeClusterScore;
      j += ",\"cluster_tag\":\"" + JsonEsc(m_state.activeClusterTag) + "\"";
      j += ",\"golden_touch\":" + (m_state.goldenTouched ? "true" : "false");
      j += ",\"golden_rej\":" + (m_state.goldenRejected ? "true" : "false");
      j += ",\"broken\":" + (m_state.structureBroken ? "true" : "false");
      j += ",\"ext_tier\":" + (string)m_state.activeExtTier;
      j += ",\"ext_breaks\":" + (string)m_state.extCleanBreaks;
      j += ",\"c382\":" + (string)m_state.ret382Cluster;
      j += ",\"c500\":" + (string)m_state.ret500Cluster;
      j += ",\"c618\":" + (string)m_state.ret618Cluster;
      j += ",\"c1272\":" + (string)m_state.ext1272Cluster;
      j += ",\"c1618\":" + (string)m_state.ext1618Cluster;
      j += ",\"c2000\":" + (string)m_state.ext2000Cluster;
      j += ",\"c2618\":" + (string)m_state.ext2618Cluster;
      j += "}";
      return j;
     }

   virtual void OnEvent(const SModuleEvent &evt) override
     {
      if(!m_enabled) return;
      if(evt.type == EVT_WAVE_BORN)
        {
         m_lastWaveId = evt.waveId;
         ResetPerWaveCaches();
         m_state.goldenTouched   = false;
         m_state.goldenRejected  = false;
         m_state.structureBroken = false;
         m_state.extCleanBreaks  = 0;
        }
     }

   // Fired automatically on every CWaveInfoModule::Update() (every 250ms tick + bar close)
   virtual void OnWaveUpdate(const SWaveState &wave, bool isNewBar) override
     {
      if(!m_enabled) return;
      if(wave.waveId <= 0 || (wave.dir != SIGNAL_BUY && wave.dir != SIGNAL_SELL) || wave.atrLive <= 0.0)
        {
         m_state.Reset();
         ResetPerWaveCaches();
         return;
        }

      // Detect wave transition even if EVT_WAVE_BORN fired before attach
      if(wave.waveId != m_lastWaveId)
        {
         m_lastWaveId = wave.waveId;
         ResetPerWaveCaches();
         m_state.Reset();
        }

      double atr = wave.atrLive;
      bool isBuy = (wave.dir == SIGNAL_BUY);
      double livePx = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(livePx <= 0.0) livePx = iClose(_Symbol, PERIOD_CURRENT, 0);
      if(livePx <= 0.0) return;

      m_state.waveId  = wave.waveId;
      m_state.dir     = wave.dir;
      m_state.atrLive = atr;
      m_state.livePx  = livePx;

      // ---- 1. Active Wave Retracement Leg (A -> B) ----
      double aPx = (wave.swingStartPrice > 0.0) ? wave.swingStartPrice : wave.originPrice;
      double bPx = wave.peakPrice;
      if(isBuy && livePx > bPx)  bPx = livePx;
      if(!isBuy && (bPx <= 0.0 || livePx < bPx)) bPx = livePx;

      double span = (aPx > 0.0 && bPx > 0.0) ? (isBuy ? (bPx - aPx) : (aPx - bPx)) : 0.0;
      m_state.retAnchorATime = (wave.swingStartTime > 0) ? wave.swingStartTime : wave.startTime;
      m_state.retAnchorA     = aPx;
      m_state.retAnchorB     = bPx;
      m_state.retSpan        = span;

      if(span >= 0.40 * atr)
        {
         double sgn = isBuy ? -1.0 : 1.0;
         m_state.ret236 = bPx + sgn * 0.236 * span;
         m_state.ret382 = bPx + sgn * 0.382 * span;
         m_state.ret500 = bPx + sgn * 0.500 * span;
         m_state.ret618 = bPx + sgn * 0.618 * span;
         m_state.ret786 = bPx + sgn * 0.786 * span;
         double pbDist  = isBuy ? (bPx - livePx) : (livePx - bPx);
         m_state.curRetracePct = MathMax(0.0, pbDist / span);
        }
      else
        {
         m_state.ret236 = 0.0; m_state.ret382 = 0.0; m_state.ret500 = 0.0;
         m_state.ret618 = 0.0; m_state.ret786 = 0.0; m_state.curRetracePct = -1.0;
        }

      // ---- 2. Structural Extension Leg (ABC locked once per waveId — zero mid-wave ATR jumps!) ----
      // Walks wave history [0..4] ONCE on wave birth/attach using atrAtStart (fallback live ATR)
      // so fast London/NY volatility spikes NEVER switch the structural ruler mid-trade.
      if(!m_rulerLocked)
        {
         double refAtr = (wave.atrAtStart > 0.0) ? wave.atrAtStart : atr;
         double qualRange = 0.0;
         double qualLo = 0.0, qualHi = 0.0;
         double bestFallbackRange = 0.0, fbLo = 0.0, fbHi = 0.0;
         if(m_waveInfo != NULL)
           {
            int hCnt = m_waveInfo.HistoryCount();
            for(int i = 0; i < hCnt; i++)
              {
               SWaveRecord rec;
               if(!m_waveInfo.GetHistory(i, rec)) continue;
               double r = rec.highPrice - rec.lowPrice;
               if(r > bestFallbackRange)
                 {
                  bestFallbackRange = r;
                  fbLo = rec.lowPrice;
                  fbHi = rec.highPrice;
                 }
               if(r >= 1.50 * refAtr)
                 {
                  qualRange = r;
                  qualLo    = rec.lowPrice;
                  qualHi    = rec.highPrice;
                  break;
                 }
              }
           }
         if(qualRange <= 0.0 && bestFallbackRange >= 0.75 * refAtr)
           {
            qualRange = bestFallbackRange;
            qualLo    = fbLo;
            qualHi    = fbHi;
           }
         // Floor structural range at 1.50 ATR so extensions are always macro-meaningful
         if(qualRange > 0.0 && qualRange < 1.50 * refAtr)
            qualRange = 1.50 * refAtr;

         double anchorC = (aPx > 0.0) ? aPx : (isBuy ? qualLo : qualHi);
         if(qualRange > 0.0 && anchorC > 0.0)
           {
            m_lockedExtBaseRange = qualRange;
            m_lockedExtAnchorC   = anchorC;
            if(wave.originPrice > 0.0 && qualHi > qualLo)
              {
               double pSpan = qualHi - qualLo;
               m_lockedPriorFlipRet = isBuy
                                      ? MathMax(0.0, (wave.originPrice - qualLo) / pSpan)
                                      : MathMax(0.0, (qualHi - wave.originPrice) / pSpan);
              }
            else
               m_lockedPriorFlipRet = wave.fibPriorFlipRetracePct;
            m_rulerLocked = true;
           }
        }

      m_state.extBaseRange = m_rulerLocked ? m_lockedExtBaseRange : 0.0;
      m_state.extAnchorC   = m_rulerLocked ? m_lockedExtAnchorC   : 0.0;

      if(m_rulerLocked && m_state.extBaseRange > 0.0 && m_state.extAnchorC > 0.0)
        {
         double esgn = isBuy ? 1.0 : -1.0;
         m_state.ext1000 = m_state.extAnchorC + esgn * 1.000 * m_state.extBaseRange;
         m_state.ext1272 = m_state.extAnchorC + esgn * 1.272 * m_state.extBaseRange;
         m_state.ext1618 = m_state.extAnchorC + esgn * 1.618 * m_state.extBaseRange;
         m_state.ext2000 = m_state.extAnchorC + esgn * 2.000 * m_state.extBaseRange;
         m_state.ext2618 = m_state.extAnchorC + esgn * 2.618 * m_state.extBaseRange;
         m_state.curExtPct = isBuy ? ((livePx - m_state.extAnchorC) / m_state.extBaseRange)
                                   : ((m_state.extAnchorC - livePx) / m_state.extBaseRange);
         m_state.priorFlipRetracePct = m_lockedPriorFlipRet;
        }
      else
        {
         m_state.ext1000 = 0.0; m_state.ext1272 = 0.0; m_state.ext1618 = 0.0;
         m_state.ext2000 = 0.0; m_state.ext2618 = 0.0;
         m_state.curExtPct = -1.0;
         m_state.priorFlipRetracePct = wave.fibPriorFlipRetracePct;
        }

      m_state.valid = (m_state.ret382 > 0.0 || m_state.ext1272 > 0.0);
      if(!m_state.valid) return;

      datetime bar0T = iTime(_Symbol, PERIOD_CURRENT, 0);
      datetime bar1T = iTime(_Symbol, PERIOD_CURRENT, 1);

      // ---- 3. Cached Confluence Cluster Scoring (Fib x S/R x VP) ----
      // Recomputes ONLY on new wave, new bar, or >= 0.05 ATR move in wave peak / VP POC!
      bool needConf = (!m_confCacheValid || isNewBar || bar0T != m_confCacheBar ||
                       MathAbs(m_state.retAnchorB - m_confCacheB) >= 0.05 * atr ||
                       MathAbs(wave.vpPoc - m_confCachePoc) >= 0.05 * atr);
      if(needConf)
        {
         m_state.ret382Cluster  = ScoreLevelConfluence(m_state.ret382,  atr, wave, m_confTags[0]);
         m_state.ret500Cluster  = ScoreLevelConfluence(m_state.ret500,  atr, wave, m_confTags[1]);
         m_state.ret618Cluster  = ScoreLevelConfluence(m_state.ret618,  atr, wave, m_confTags[2]);
         m_state.ext1272Cluster = ScoreLevelConfluence(m_state.ext1272, atr, wave, m_confTags[3]);
         m_state.ext1618Cluster = ScoreLevelConfluence(m_state.ext1618, atr, wave, m_confTags[4]);
         m_state.ext2000Cluster = ScoreLevelConfluence(m_state.ext2000, atr, wave, m_confTags[5]);
         m_state.ext2618Cluster = ScoreLevelConfluence(m_state.ext2618, atr, wave, m_confTags[6]);
         m_confCacheValid = true;
         m_confCacheBar   = bar0T;
         m_confCacheB     = m_state.retAnchorB;
         m_confCachePoc   = wave.vpPoc;
        }
      CheckClosestActiveLevel(livePx, atr);

      // ---- 3b. Restart-Proof 1-Time Historical Bar Backfill on Wave Attach ----
      BackfillWaveHistoryFromBars(wave, isBuy, atr);

      // ---- 4. Real-Time Interaction: Golden Pocket Wick Rejection & Clean Body Breaks ----
      double c1 = iClose(_Symbol, PERIOD_CURRENT, 1);
      double o1 = iOpen(_Symbol, PERIOD_CURRENT, 1);
      double h1 = iHigh(_Symbol, PERIOD_CURRENT, 1);
      double l1 = iLow(_Symbol, PERIOD_CURRENT, 1);
      double h0 = iHigh(_Symbol, PERIOD_CURRENT, 0);
      double l0 = iLow(_Symbol, PERIOD_CURRENT, 0);
      double o0 = iOpen(_Symbol, PERIOD_CURRENT, 0);

      // 4a. Structural breakdown: closed candle broke > 78.6% retracement
      if(m_state.ret786 > 0.0 && c1 > 0.0 && wave.barsAlive >= 1)
        {
         bool broke786 = isBuy ? (c1 < m_state.ret786) : (c1 > m_state.ret786);
         if(broke786) m_state.structureBroken = true;
        }

      // 4b. Clean closed-bar extension break -> auto-promote target 161.8% -> 200% -> 261.8%
      if((isNewBar || bar1T != m_lastBarScan) && c1 > 0.0 && m_state.ext1618 > 0.0)
        {
         m_lastBarScan = bar1T;
         double clearBuf = 0.15 * atr;
         bool cleared161 = isBuy ? (c1 >= m_state.ext1618 + clearBuf) : (c1 <= m_state.ext1618 - clearBuf);
         bool cleared200 = (m_state.ext2000 > 0.0) &&
                           (isBuy ? (c1 >= m_state.ext2000 + clearBuf) : (c1 <= m_state.ext2000 - clearBuf));
         if(cleared200 && m_state.extCleanBreaks < 2)      m_state.extCleanBreaks = 2;
         else if(cleared161 && m_state.extCleanBreaks < 1) m_state.extCleanBreaks = 1;
        }

      // 4c. Real-Time Golden Pocket (38.2% - 61.8%) Pullback Touch & Directional Rejection
      //     Requires a genuine pullback strictly AFTER the wave peak bar (never an impulse
      //     bar moving through 38.2%-61.8% or a falling red candle ticking +0.15 ATR).
      m_state.goldenRejected = false;
      if(m_state.curRetracePct >= 0.0 && m_state.curRetracePct < 0.05)
         m_state.goldenTouched = false;  // Fresh peak resets prior pullback memory

      if(m_state.ret382 > 0.0 && m_state.ret618 > 0.0 && !m_state.structureBroken &&
         wave.barsAlive >= 2 && wave.peakTime > 0)
        {
         bool bar1AfterPeak = (bar1T > wave.peakTime);
         bool bar0AfterPeak = (bar0T > wave.peakTime);
         bool bar1HitGp = bar1AfterPeak && (isBuy ? (l1 <= m_state.ret382) : (h1 >= m_state.ret382));
         bool bar0HitGp = bar0AfterPeak && (isBuy ? (l0 <= m_state.ret382) : (h0 >= m_state.ret382));
         bool priceInGp = (m_state.curRetracePct >= 0.382 && m_state.curRetracePct <= 0.65);

         if(bar1HitGp || bar0HitGp || priceInGp)
            m_state.goldenTouched = true;

         bool closedPast618 = (c1 > 0.0) && (isBuy ? (c1 < m_state.ret618 - 0.10 * atr)
                                                   : (c1 > m_state.ret618 + 0.10 * atr));
         if(m_state.goldenTouched && !closedPast618 &&
            m_state.curRetracePct >= 0.15 && m_state.curRetracePct <= 0.618)
           {
            // Option 1: Confirmed closed directional rejection candle out of Golden Pocket
            bool closedRejBuy  = isBuy && bar1HitGp && (c1 > o1) && (c1 > m_state.ret618) &&
                                 ((c1 - l1) >= 0.25 * atr) && (livePx >= c1);
            bool closedRejSell = !isBuy && bar1HitGp && (c1 < o1) && (c1 < m_state.ret618) &&
                                 ((h1 - c1) >= 0.25 * atr) && (livePx <= c1);
            // Option 2: Strong live directional bounce candle (strictly green for BUY / red for SELL!)
            bool liveRejBuy    = isBuy && bar0HitGp && (livePx > o0) && (livePx > m_state.ret618) &&
                                 ((livePx - l0) >= 0.30 * atr) && (livePx > m_state.ret500);
            bool liveRejSell   = !isBuy && bar0HitGp && (livePx < o0) && (livePx < m_state.ret618) &&
                                 ((h0 - livePx) >= 0.30 * atr) && (livePx < m_state.ret500);
            if(closedRejBuy || closedRejSell || liveRejBuy || liveRejSell)
               m_state.goldenRejected = true;
           }
        }

      // ---- 5. Classify Live Fib Zone & Extension Tier ----
      m_state.activeExtTier = 0;
      if(m_state.curExtPct >= 2.60)      m_state.activeExtTier = 4;
      else if(m_state.curExtPct >= 1.98) m_state.activeExtTier = 3;
      else if(m_state.curExtPct >= 1.60) m_state.activeExtTier = 2;
      else if(m_state.curExtPct >= 1.25) m_state.activeExtTier = 1;

      ENUM_FIB_ZONE newZone = FIB_ZONE_IMPULSE;
      if(m_state.structureBroken || m_state.curRetracePct > 0.786)
         newZone = FIB_ZONE_BROKEN;
      else if(m_state.curRetracePct >= 0.618)
         newZone = FIB_ZONE_DEEP;
      else if(m_state.curRetracePct >= 0.382)
         newZone = FIB_ZONE_GOLDEN;
      else if(m_state.curRetracePct >= 0.236)
         newZone = FIB_ZONE_SHALLOW;
      else if(m_state.curExtPct >= 2.60)
         newZone = FIB_ZONE_EXT_261;
      else if(m_state.curExtPct >= 1.98)
         newZone = FIB_ZONE_EXT_200;
      else if(m_state.curExtPct >= 1.60)
         newZone = FIB_ZONE_EXT_161;
      else if(m_state.curExtPct >= 1.25)
         newZone = FIB_ZONE_EXT_127;
      else if(m_state.curExtPct >= 0.98)
         newZone = FIB_ZONE_EXT_100;
      else
         newZone = FIB_ZONE_IMPULSE;

      m_state.zone = newZone;

      // ---- 6. Publish Typed Real-Time Bus Events ----
      if(m_bus != NULL)
        {
         if(m_lastZone != FIB_ZONE_NONE && newZone != m_lastZone)
           {
            m_bus.EmitSimple(EVT_FIB_ZONE_CHANGED, m_id, wave.dir, wave.waveId, livePx,
                             m_state.curRetracePct, m_state.ZoneTag(),
                             StringFormat("Fib %s -> %s", SFibState::ZoneToString(m_lastZone), m_state.ZoneTag()));
           }
         if(m_state.goldenRejected && !m_emittedGoldenTouch)
           {
            m_emittedGoldenTouch = true;
            m_bus.EmitSimple(EVT_FIB_GOLDEN_TOUCH, m_id, wave.dir, wave.waveId, livePx,
                             m_state.curRetracePct, "GOLDEN_REJ",
                             StringFormat("Fib Golden Pocket rejection (ret=%.1f%%)", m_state.curRetracePct * 100.0));
           }
         if(m_state.activeExtTier > m_lastEmittedExtTier)
           {
            m_lastEmittedExtTier = m_state.activeExtTier;
            m_bus.EmitSimple(EVT_FIB_EXT_REACHED, m_id, wave.dir, wave.waveId, livePx,
                             m_state.curExtPct, m_state.ZoneTag(),
                             StringFormat("Fib extension reached %s (%.2fx)", m_state.ZoneTag(), m_state.curExtPct));
           }
         if(m_state.structureBroken && !m_emittedBroken)
           {
            m_emittedBroken = true;
            m_bus.EmitSimple(EVT_FIB_STRUCTURE_BROKEN, m_id, wave.dir, wave.waveId, livePx,
                             m_state.curRetracePct, "BROKEN",
                             StringFormat("Fib 78.6%% broken (%.2f)", m_state.ret786));
           }
        }
      m_lastZone = newZone;
     }

   // ---- 7. Real-Time MT5 Per-Wave Fib Visuals (Zero-Flicker In-Place Upsert + F 100%) ----
   void DrawChartOverlay(bool shouldDraw, bool hasOpenPos)
     {
      if(!shouldDraw || !m_state.valid || m_state.waveId <= 0)
        {
         if(m_lastDrawKey != "")
           {
            ObjectsDeleteAll(0, XAU_FIB_OBJ_PREFIX);
            m_lastDrawKey = "";
           }
         return;
        }

      datetime now = iTime(_Symbol, PERIOD_CURRENT, 0);
      if(now == 0) return;
      int barSecs = PeriodSeconds(_Period);
      if(barSecs <= 0) barSecs = 900;

      // Quantize price keys by 0.05 ATR so tiny BTC/XAU ticks don't churn chart objects
      double qStep = MathMax(_Point * 10.0, 0.05 * m_state.atrLive);
      long q382 = (long)MathRound(m_state.ret382 / qStep);
      long q618 = (long)MathRound(m_state.ret618 / qStep);
      long q100 = (long)MathRound(m_state.ext1000 / qStep);
      long q161 = (long)MathRound(m_state.ext1618 / qStep);

      string key = StringFormat("%I64d|%d|%d|%d|%d|%d|%I64d|%I64d|%I64d|%I64d|%s",
                                m_state.waveId, (int)hasOpenPos, (int)now,
                                (int)m_state.zone, (int)m_state.goldenRejected, m_state.extCleanBreaks,
                                q382, q618, q100, q161, m_state.activeLevelLabel);
      if(key == m_lastDrawKey) return;
      m_lastDrawKey = key;

      // Right -> Left lane order: VP (bars+lbl) | space | Fib numbers | space | S/R wall numbers
      int visBars = (int)ChartGetInteger(0, CHART_VISIBLE_BARS);
      double shiftPct = ChartGetDouble(0, CHART_SHIFT_SIZE);
      if(visBars <= 10) visBars = 52;
      if(shiftPct <= 5.0) shiftPct = 32.0;
      int marginBars = (int)MathFloor(visBars * (shiftPct / 100.0)) - 1;
      if(marginBars < 8) marginBars = 8;
      if(marginBars > 24) marginBars = 24;
      int vpHistW = MathMin(6, MathMax(4, marginBars / 3));
      int fibEndBars = MathMax(3, marginBars - vpHistW - 6);

      // Anchor visual Fib box strictly at the current HalfTrend wave flip (waveId),
      // while keeping the swing-high/low price math anchored at retAnchorA (A -> B).
      datetime waveFlipT = (m_state.waveId > 0) ? (datetime)m_state.waveId : m_state.retAnchorATime;
      datetime tLeft  = (waveFlipT > 0 && waveFlipT <= now)
                        ? MathMax(waveFlipT, now - 56 * barSecs)
                        : (now - 1 * barSecs);
      datetime tRight = now + fibEndBars * barSecs;
      datetime lblTime = tRight;

      // Shaded Golden Pocket (38.2% - 61.8%) rectangle — updated in-place (zero flicker)
      string gpBox = XAU_FIB_OBJ_PREFIX + "gp_box";
      if(m_state.ret382 > 0.0 && m_state.ret618 > 0.0)
        {
         bool gpActive = (m_state.zone == FIB_ZONE_GOLDEN || m_state.goldenRejected);
         if(ObjectFind(0, gpBox) < 0)
           {
            if(ObjectCreate(0, gpBox, OBJ_RECTANGLE, 0, tLeft, m_state.ret382, tRight, m_state.ret618))
              {
               ObjectSetInteger(0, gpBox, OBJPROP_FILL, true);
               ObjectSetInteger(0, gpBox, OBJPROP_BACK, true);
               ObjectSetInteger(0, gpBox, OBJPROP_WIDTH, 1);
               ObjectSetInteger(0, gpBox, OBJPROP_SELECTABLE, false);
               ObjectSetInteger(0, gpBox, OBJPROP_HIDDEN, true);
              }
           }
         else
           {
            ObjectMove(0, gpBox, 0, tLeft, m_state.ret382);
            ObjectMove(0, gpBox, 1, tRight, m_state.ret618);
           }
         if(ObjectFind(0, gpBox) >= 0)
            ObjectSetInteger(0, gpBox, OBJPROP_COLOR, gpActive ? C'58,28,74' : C'32,26,48');

         color c382 = (m_state.activeLevelLabel == "38.2%") ? C'245,158,11' : C'167,139,250';
         color c500 = (m_state.activeLevelLabel == "50.0%") ? C'245,158,11' : C'192,132,252';
         color c618 = (m_state.goldenRejected || m_state.activeLevelLabel == "61.8%") ? C'244,114,182' : C'217,70,239';

         DrawRay("r382", m_state.ret382, tLeft, tRight, c382, STYLE_DOT,  1,
                 "F 38.2%" + ClusterBadge(m_state.ret382Cluster), lblTime);
         DrawRay("r500", m_state.ret500, tLeft, tRight, c500, STYLE_DASH, 1,
                 "F 50.0%" + ClusterBadge(m_state.ret500Cluster), lblTime);
         DrawRay("r618", m_state.ret618, tLeft, tRight, c618, STYLE_SOLID, gpActive ? 2 : 1,
                 (m_state.goldenRejected ? "F 61.8% REJ" : "F 61.8%") + ClusterBadge(m_state.ret618Cluster), lblTime);
         if(m_state.ret786 > 0.0)
            DrawRay("r786", m_state.ret786, tLeft, tRight, C'120,130,150', STYLE_DOT, 1, "F 78.6%", lblTime);
         else
            RemoveRay("r786");
        }
      else
        {
         if(ObjectFind(0, gpBox) >= 0) ObjectDelete(0, gpBox);
         RemoveRay("r382"); RemoveRay("r500"); RemoveRay("r618"); RemoveRay("r786");
        }

      // Live Structural Extension Ladder (100% / 127.2% / 161.8% / 200.0% / 261.8%)
      if(m_state.ext1000 > 0.0)
        {
         bool hit100 = (m_state.zone == FIB_ZONE_EXT_100);
         DrawRay("e1000", m_state.ext1000, tLeft, tRight, hit100 ? C'45,212,191' : C'71,130,138',
                 STYLE_DOT, 1, "F 100%", lblTime);
        }
      else RemoveRay("e1000");

      if(m_state.ext1272 > 0.0)
        {
         color c127 = (m_state.activeLevelLabel == "127.2%") ? C'56,189,248' : C'71,126,162';
         DrawRay("e1272", m_state.ext1272, tLeft, tRight, c127, STYLE_DOT, 1,
                 "Ext 127.2%" + ClusterBadge(m_state.ext1272Cluster), lblTime);
        }
      else RemoveRay("e1272");

      if(m_state.ext1618 > 0.0)
        {
         bool hit161 = (m_state.activeExtTier == 2 || m_state.activeLevelLabel == "161.8%");
         color c161  = hit161 ? C'255,87,34' : C'251,146,60';
         DrawRay("e1618", m_state.ext1618, tLeft, tRight, c161, STYLE_SOLID, hit161 ? 2 : 1,
                 (hit161 ? "Ext 161.8% !" : "Ext 161.8%") + ClusterBadge(m_state.ext1618Cluster), lblTime);
        }
      else RemoveRay("e1618");

      if(m_state.ext2000 > 0.0 && (m_state.extCleanBreaks >= 1 || m_state.curExtPct >= 1.45 || hasOpenPos))
        {
         bool hit200 = (m_state.activeExtTier == 3 || m_state.activeLevelLabel == "200.0%");
         DrawRay("e2000", m_state.ext2000, tLeft, tRight, hit200 ? C'255,87,34' : C'245,158,11',
                 STYLE_DASH, hit200 ? 2 : 1, "Ext 200%" + ClusterBadge(m_state.ext2000Cluster), lblTime);
        }
      else RemoveRay("e2000");

      if(m_state.ext2618 > 0.0 && (m_state.extCleanBreaks >= 2 || m_state.curExtPct >= 1.90))
        {
         bool hit261 = (m_state.activeExtTier == 4 || m_state.activeLevelLabel == "261.8%");
         DrawRay("e2618", m_state.ext2618, tLeft, tRight, C'239,68,68', STYLE_SOLID, hit261 ? 2 : 1,
                 "Ext 261.8%" + ClusterBadge(m_state.ext2618Cluster), lblTime);
        }
      else RemoveRay("e2618");
     }

   void ClearChartOverlay()
     {
      ObjectsDeleteAll(0, XAU_FIB_OBJ_PREFIX);
      m_lastDrawKey = "";
     }
  };

#endif
