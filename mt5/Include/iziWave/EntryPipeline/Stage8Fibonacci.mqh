// Stage8Fibonacci.mqh — Unified Stage 8 Fibonacci Filter & Fib Trade Policy Module.
//
// Powered by a SINGLE source of truth — CFibEngineModule (SFibState on CModuleBus) —
// split into TWO independently toggleable layers (hot-synced every 1s via /pipeline):
//
//   LAYER A: Fib Filter (`stage8_fibonacci.enabled`)
//     1. pullback_golden_zone : Stage 4.2 Golden Pocket (38.2%-61.8%) filter + real-time probe
//     2. sr_confluence        : Boosts S/R wall priority when Cluster >= 2 (Fib + S/R/VP)
//     3. ext_exit_161         : Progressive 127.2% confluent BE + 161.8%->200%->261.8% watcher
//     4. pyramid_ext_guard    : Stage 5 blocks Add #2 near active extension ceiling
//     5. flip_retrace_sizing  : Stage 3 early (<50%) 1.0x vs mid-range (50-78.6%) 0.65x probe
//
//   LAYER B: Fib Trade (`stage8_fibonacci.fib_trade.enabled` — INDEPENDENT of Fib Filter!)
//     1. fib_sl       : 2-regime Fib Stop-Loss (hybrid=balanced 78.6%/A [1.00-1.85 ATR],
//                       wave_rider=wide SwingA [1.25-2.25 ATR])
//     2. fib_pyramids : Replaces fixed +0.75/+1.25 ATR with Add #1 @ 100% breakout &
//                       Add #2 @ 127.2% breakout (winners only, internal SL behind prior Fib)
//     3. fib_tp       : Clean 2-regime Fib Take-Profit & Post-Harvest 2-Floor Cushion:
//                       - hybrid_runner : Base SL untouched until adds harvest @ 161.8% (+ BE),
//                                         post-harvest free runner 2-floor cushion (200->127.2, 261.8->161.8)
//                       - wave_rider    : Base SL untouched; exits on 161.8%/200%/261.8% rejection or 38.2% giveback
#ifndef XAU_STAGE8_FIBONACCI_MQH
#define XAU_STAGE8_FIBONACCI_MQH

#include <iziWave/EntryPipeline/EntryNode.mqh>
#include <iziWave/Core/WaveTypes.mqh>
#include <iziWave/Core/FibTypes.mqh>

#define FIB_ACTION_NONE         0
#define FIB_ACTION_TIGHTEN_SL   1
#define FIB_ACTION_HARVEST_ADDS 2
#define FIB_ACTION_CLOSE_ALL    3

class CStage8Fibonacci : public CEntryNode
  {
public:
   // Layer A: Fib Filter nodes
   CEntryNode m_shadowLog;
   CEntryNode m_pullbackGoldenZone;
   CEntryNode m_srConfluence;
   CEntryNode m_extExit161;
   CEntryNode m_pyramidExtGuard;
   CEntryNode m_flipRetraceSizing;
   CEntryNode m_drawChart;

   // Layer B: Fib Trade nodes (independent of Layer A master toggle!)
   CEntryNode m_fibTrade;
   CEntryNode m_fibSl;
   CEntryNode m_fibPyramids;
   CEntryNode m_fibTp;

   CStage8Fibonacci()
      : CEntryNode("stage8_fibonacci", true),
        m_shadowLog("stage8_fibonacci.shadow_log", true),
        m_pullbackGoldenZone("stage8_fibonacci.pullback_golden_zone", true),
        m_srConfluence("stage8_fibonacci.sr_confluence", true),
        m_extExit161("stage8_fibonacci.ext_exit_161", true),
        m_pyramidExtGuard("stage8_fibonacci.pyramid_ext_guard", true),
        m_flipRetraceSizing("stage8_fibonacci.flip_retrace_sizing", true),
        m_drawChart("stage8_fibonacci.draw_chart", true),
        m_fibTrade("stage8_fibonacci.fib_trade", true),
        m_fibSl("stage8_fibonacci.fib_trade.fib_sl", true),
        m_fibPyramids("stage8_fibonacci.fib_trade.fib_pyramids", true),
        m_fibTp("stage8_fibonacci.fib_trade.fib_tp", true)
     {}

   void Init() {}

   static bool IsBtcSymbol()
     {
      string sym = _Symbol;
      StringToUpper(sym);
      return (StringFind(sym, "BTC") >= 0);
     }

   // Layer A (Fib Filter) flags
   bool UseShadowLog()         const { return m_shadowLog.IsEnabled(); }
   bool UsePullbackGolden()    const { return IsEnabled() && m_pullbackGoldenZone.IsEnabled(); }
   bool UseSrConfluence()      const { return IsEnabled() && m_srConfluence.IsEnabled(); }
   bool UseExtExit161()        const { return IsEnabled() && m_extExit161.IsEnabled(); }
   bool UsePyramidExtGuard()   const { return IsEnabled() && m_pyramidExtGuard.IsEnabled(); }
   bool UseFlipRetraceSizing() const { return IsEnabled() && m_flipRetraceSizing.IsEnabled(); }
   bool ShouldDrawChart()      const { return m_drawChart.IsEnabled(); }

   // Layer B (Fib Trade — independently toggleable from Fib Filter!)
   bool UseFibTrade()          const { return m_fibTrade.IsEnabled(); }
   bool UseFibSl()             const { return m_fibTrade.IsEnabled() && m_fibSl.IsEnabled(); }
   bool UseFibPyramids()       const { return m_fibTrade.IsEnabled() && m_fibPyramids.IsEnabled(); }
   bool UseFibTp()             const { return m_fibTrade.IsEnabled() && m_fibTp.IsEnabled(); }

   // Compact mode tag persisted on trades.fib_mode for /api/fib-scorecard A/B cohorts:
   //   "on:PCEAS+T:SPT" -> fib_full (both Filter & Trade ON)
   //   "on:PCEAS"       -> fib_on   (Filter ON, Trade OFF)
   //   "trade:SPT"      -> fib_trade (Filter OFF, Trade ON)
   //   "off"            -> fib_off  (both OFF, shadow logging active)
   string ModeTag() const
     {
      string fTag = "";
      if(IsEnabled())
        {
         fTag = "on:";
         if(m_pullbackGoldenZone.IsEnabled()) fTag += "P";
         if(m_srConfluence.IsEnabled())       fTag += "C";
         if(m_extExit161.IsEnabled())         fTag += "E";
         if(m_pyramidExtGuard.IsEnabled())    fTag += "A";
         if(m_flipRetraceSizing.IsEnabled())  fTag += "S";
        }
      string tTag = "";
      if(m_fibTrade.IsEnabled())
        {
         if(m_fibSl.IsEnabled())       tTag += "S";
         if(m_fibPyramids.IsEnabled()) tTag += "P";
         if(m_fibTp.IsEnabled())       tTag += "T";
        }
      if(fTag != "" && tTag != "") return fTag + "+T:" + tTag;
      if(fTag != "")               return fTag;
      if(tTag != "")               return "trade:" + tTag;
      return m_shadowLog.IsEnabled() ? "off" : "";
     }

   // =========================================================================
   // LAYER A: FIB FILTER (Entries, Confluence, Exhaustion Guards)
   // =========================================================================

   // 1. Stage 3 Flip Retracement Sizing (<50% = 1.0x, 50-78.6% = 0.65x probe + pyr lock)
   void EvaluateFlipSizing(const SFibState &f, double &outScale, bool &outLockPyr, string &outTag) const
     {
      outScale   = 1.0;
      outLockPyr = false;
      outTag     = "";
      if(!UseFlipRetraceSizing()) return;
      if(!f.valid || f.priorFlipRetracePct < 0.0) return;

      double r = f.priorFlipRetracePct;
      if(r >= 0.50 && r < 0.786)
        {
         outScale   = 0.65;
         outLockPyr = true;
         outTag     = StringFormat("Fib mid-range %.0f%% -> 0.65x probe", r * 100.0);
        }
      else if(r >= 0.786)
        {
         outScale   = 0.75;
         outLockPyr = false;
         outTag     = StringFormat("Fib late %.0f%% -> 0.75x", r * 100.0);
        }
      else
        {
         outScale   = 1.0;
         outTag     = StringFormat("Fib early %.0f%% -> 1.0x", r * 100.0);
        }
     }

   // 2a. Stage 4.2 Pullback Golden Pocket Gate
   bool EvaluatePullbackGoldenZone(const SFibState &f, string &outWhy, bool isDeferredWave = false) const
     {
      outWhy = "";
      if(!UsePullbackGolden()) return true;
      if(!f.valid || f.curRetracePct < 0.0) return true;

      if(f.structureBroken)
        {
         outWhy = StringFormat("Fib structural breakdown (>78.6%% @ %.2f)", f.ret786);
         return false;
        }
      if(!isDeferredWave && f.curExtPct >= 1.618)
        {
         outWhy = StringFormat("Fib climax exhausted (ext=%.2fx >= 1.618x)", f.curExtPct);
         return false;
        }
      if(f.curRetracePct > 0.618 && !f.goldenRejected)
        {
         outWhy = StringFormat("Fib deep pullback %.1f%% > 61.8%% (%.2f)",
                               f.curRetracePct * 100.0, f.ret618);
         return false;
        }
      if(f.curRetracePct < 0.30 && !f.goldenRejected)
        {
         outWhy = StringFormat("Fib shallow pullback %.1f%% < 30.0%% (waiting 38.2%% @ %.2f)",
                               f.curRetracePct * 100.0, f.ret382);
         return false;
        }
      return true;
     }

   // 2b. Stage 4.2 Real-Time Golden Pocket Wick-Rejection Probe Trigger (probe size first!)
   bool HasGoldenPocketProbeTrigger(const SFibState &f, string &outReason) const
     {
      outReason = "";
      if(!UsePullbackGolden()) return false;
      if(!f.valid || f.structureBroken || !f.goldenRejected) return false;
      if(f.curExtPct >= 1.618) return false;
      if(f.curRetracePct < 0.15 || f.curRetracePct > 0.618) return false;
      string cTag = (f.activeClusterScore >= 2 && f.activeClusterTag != "")
                    ? StringFormat(" [Cluster *%d %s]", f.activeClusterScore, f.activeClusterTag)
                    : "";
      outReason = StringFormat("Fib Golden Pocket rejection (ret=%.0f%%)%s [probe]",
                               MathMax(0.0, f.curRetracePct * 100.0), cTag);
      return true;
     }

   // 3. S/R Wall + Fibonacci Confluence
   bool IsSrWallConfluent(double wallLo, double wallHi, double atrVal, const SFibState &f, string &outLvl) const
     {
      outLvl = "";
      if(!f.valid || atrVal <= 0.0 || wallHi < wallLo) return false;
      double tol = 0.25 * atrVal;
      double lvls[8]  = { f.ret382, f.ret500, f.ret618, f.ext1000, f.ext1272, f.ext1618, f.ext2000, f.ext2618 };
      string names[8] = { "38.2%", "50.0%", "61.8%", "100.0%", "127.2%", "161.8%", "200.0%", "261.8%" };
      for(int i = 0; i < 8; i++)
        {
         if(lvls[i] <= 0.0) continue;
         if(lvls[i] >= (wallLo - tol) && lvls[i] <= (wallHi + tol))
           {
            outLvl = names[i];
            return true;
           }
        }
      return false;
     }

   // 4. Stage 5 Pyramid Exhaustion Guard (blocks Add #2 near active extension ceiling)
   bool AllowPyramidAdd2(const SFibState &f, bool isBuy, double curPx, double atrVal, string &outWhy) const
     {
      outWhy = "";
      if(!UsePyramidExtGuard()) return true;
      if(!f.valid || atrVal <= 0.0 || curPx <= 0.0) return true;

      if(f.ext1272 > 0.0 && f.ext1272Cluster >= 2)
        {
         double d127 = isBuy ? (f.ext1272 - curPx) : (curPx - f.ext1272);
         if(d127 >= -0.10 * atrVal && d127 <= 0.30 * atrVal)
           {
            outWhy = StringFormat("Fib 127.2%% Cluster *%d wall (%.2f, dist=%.2f ATR)",
                                  f.ext1272Cluster, f.ext1272, d127 / atrVal);
            return false;
           }
        }
      double tgtPx = f.ActiveExtensionTargetPrice();
      if(tgtPx > 0.0)
        {
         double distTgt = isBuy ? (tgtPx - curPx) : (curPx - tgtPx);
         if(distTgt >= -0.15 * atrVal && distTgt <= 0.30 * atrVal)
           {
            outWhy = StringFormat("Fib %s exhaustion zone (%.2f, dist=%.2f ATR)",
                                  f.ActiveExtensionTargetLabel(), tgtPx, distTgt / atrVal);
            return false;
           }
        }
      return true;
     }

   // 5a. Confluent 127.2% Early Breakeven Lock Signal (Layer A)
   bool ShouldLockBeAt127(const SFibState &f, bool isBuy, double currentPx, double atrVal, double basketProfit) const
     {
      if(!UseExtExit161() || !f.valid || f.ext1272 <= 0.0 || atrVal <= 0.0 || basketProfit <= 0.0)
         return false;
      if(f.ext1272Cluster < 2) return false;
      return isBuy ? (currentPx >= f.ext1272) : (currentPx <= f.ext1272);
     }

   // 5b. Progressive Stage 6 Extension Rejection Watcher (161.8% -> 200% -> 261.8%) & 38.2% Giveback
   bool EvaluateExtensionExit(bool isBuy, double currentPx, double oldestOpenPx,
                              double atrVal, double basketProfit,
                              const SWaveState &w, const SFibState &f,
                              string fibArmedKey, string fibPeakKey, string &outReason) const
     {
      outReason = "";
      if(!UseExtExit161() && !UseFibTp()) return false;
      if(!f.valid || atrVal <= 0.0 || oldestOpenPx <= 0.0 || basketProfit <= 0.0) return false;

      double tgtPx    = f.ActiveExtensionTargetPrice();
      string tgtLabel = f.ActiveExtensionTargetLabel();
      int    tgtTier  = (f.extCleanBreaks >= 2) ? 3 : ((f.extCleanBreaks >= 1) ? 2 : 1);

      if(tgtPx > 0.0)
        {
         double armedTier = GlobalVariableGet(fibArmedKey);
         if(armedTier > 0.5 && (int)MathRound(armedTier) < tgtTier)
           {
            GlobalVariableSet(fibArmedKey, 0.0);
            GlobalVariableSet(fibPeakKey, 0.0);
            armedTier = 0.0;
            PrintFormat("Stage8Fib: 🚀 Clean break promoted extension target -> %s (%.2f)", tgtLabel, tgtPx);
           }

         bool reachedTgt = isBuy ? (currentPx >= tgtPx - 0.15 * atrVal)
                                 : (currentPx <= tgtPx + 0.15 * atrVal);
         if(reachedTgt && armedTier < 0.5)
           {
            GlobalVariableSet(fibArmedKey, (double)tgtTier);
            GlobalVariableSet(fibPeakKey, currentPx);
            armedTier = (double)tgtTier;
            PrintFormat("Stage8Fib: 👁️ Fib %s watcher ARMED (tgt=%.2f, cluster=*%d, px=%.2f)",
                        tgtLabel, tgtPx, f.ActiveExtensionTargetCluster(), currentPx);
           }
         if(armedTier >= 0.5)
           {
            double peakPx = GlobalVariableGet(fibPeakKey);
            if(isBuy && currentPx > peakPx)      { peakPx = currentPx; GlobalVariableSet(fibPeakKey, peakPx); }
            else if(!isBuy && (peakPx <= 0.0 || currentPx < peakPx)) { peakPx = currentPx; GlobalVariableSet(fibPeakKey, peakPx); }

            bool isBtcExt = IsBtcSymbol();
            double rejAtr = isBtcExt
                            ? ((f.ActiveExtensionTargetCluster() >= 2) ? 0.30 : 0.38)
                            : ((f.ActiveExtensionTargetCluster() >= 2) ? 0.25 : 0.32);
            double retrace = isBuy ? (peakPx - currentPx) : (currentPx - peakPx);
            if(retrace >= rejAtr * atrVal)
              {
               GlobalVariableSet(fibArmedKey, 0.0);
               GlobalVariableSet(fibPeakKey, 0.0);
               outReason = StringFormat("Fib %s extension rejection: retraced %.2f ATR from peak %.2f",
                                        tgtLabel, retrace / atrVal, peakPx);
               return true;
              }
           }
        }

      // Closed-bar 38.2% wave giveback is handled in one single place:
      // CExitRideModule::EvaluateWaveRetracementExit() (zero intra-bar duplicate).
      return false;
     }

   // =========================================================================
   // LAYER B: FIB TRADE (SL, Pyramids, TP & Distinct 3-Regime Execution)
   // Powered by the exact same CFibEngineModule SFibState!
   // =========================================================================

   // B1. 2-Regime Entry Policy (when Fib Trade is ON)
   //     Chop sizing (0.65x + pyramid lock) is already handled automatically in DecisionManager
   //     by priorChopProbe & VP LOW, keeping regimes clean and simple!
   bool EvaluateFibTradeRegimeEntry(string activeRegime, const SFibState &f,
                                    double &outScale, bool &outLockPyr, string &outBlockWhy) const
     {
      outScale    = 1.0;
      outLockPyr  = false;
      outBlockWhy = "";
      if(!UseFibTrade()) return true;

      if(activeRegime == "wave_rider")
        {
         // Wave-Rider: clean single-leg runner; probe first (0.65x) in 127.2%-161.8%,
         // only hard-block chasing past 161.8% climax with <25% retrace
         outLockPyr = true;
         if(f.valid && f.curExtPct >= 1.618 && f.curRetracePct >= 0.0 && f.curRetracePct < 0.25)
           {
            outBlockWhy = StringFormat("Wave-Rider Fib climax no-chase (ext=%.2fx >= 1.618x, ret=%.0f%% < 25%%)",
                                       f.curExtPct, f.curRetracePct * 100.0);
            return false;
           }
         if(f.valid && f.curExtPct >= 1.272 && f.curRetracePct >= 0.0 && f.curRetracePct < 0.25)
           {
            outScale = 0.65;
           }
         return true;
        }
      // hybrid_runner (default): full sizing + Fib pyramids active (chop probes scaled by DecisionManager)
      return true;
     }

   // B2. Market-Aware 2-Regime Structural Fib Stop-Loss (separate Gold vs BTC wick safety rails)
   double ComputeFibStopLoss(bool isBuy, double entryPx, double baseSl, double atrVal,
                             string activeRegime, const SFibState &f, string &outTag) const
     {
      outTag = "";
      if(!UseFibSl() || !f.valid || entryPx <= 0.0 || atrVal <= 0.0)
         return baseSl;

      bool isBtc = IsBtcSymbol();
      double anchor = 0.0;
      double bufAtr = 0.20, minAtr = 1.00, maxAtr = 1.85;
      string anchorName = "";

      if(activeRegime == "wave_rider")
        {
         // Wide structural runner stop: Swing A + market-aware wick cushion
         //   Gold: +0.25 ATR [1.25, 2.25] | BTC: +0.40 ATR [1.50, 2.75]
         anchor     = (f.retAnchorA > 0.0) ? f.retAnchorA : f.ret786;
         anchorName = (f.retAnchorA > 0.0) ? "SwingA" : "F78.6";
         bufAtr     = isBtc ? 0.40 : 0.25;
         minAtr     = isBtc ? 1.50 : 1.25;
         maxAtr     = isBtc ? 2.75 : 2.25;
        }
      else
        {
         // Hybrid Runner balanced stop: F 78.6% (fallback Swing A) + market-aware wick cushion
         //   Gold: +0.20 ATR [1.00, 1.85] | BTC: +0.35 ATR [1.25, 2.40]
         anchor     = (f.ret786 > 0.0) ? f.ret786 : f.retAnchorA;
         anchorName = (f.ret786 > 0.0) ? "F78.6" : "SwingA";
         bufAtr     = isBtc ? 0.35 : 0.20;
         minAtr     = isBtc ? 1.25 : 1.00;
         maxAtr     = isBtc ? 2.40 : 1.85;
        }

      if(anchor <= 0.0) return baseSl;

      double rawSl = isBuy ? (anchor - bufAtr * atrVal) : (anchor + bufAtr * atrVal);
      double dist  = isBuy ? (entryPx - rawSl) : (rawSl - entryPx);
      if(dist <= 0.0)
        {
         // Anchor is ahead of entry (e.g. early flip before pullback): clamp at minAtr floor
         dist = minAtr * atrVal;
        }
      double clampedDist = MathMin(MathMax(dist, minAtr * atrVal), maxAtr * atrVal);
      double finalSl     = NormalizeDouble(isBuy ? (entryPx - clampedDist) : (entryPx + clampedDist), _Digits);

      if((isBuy && finalSl >= entryPx) || (!isBuy && finalSl <= entryPx))
         return baseSl;

      outTag = StringFormat("FibSL[%s/%s/%s]=%.2f (%.2f ATR)",
                            isBtc ? "BTC" : "XAU", activeRegime, anchorName, finalSl, clampedDist / atrVal);
      return finalSl;
     }

   // B3. Fib-Driven Pyramid Trigger ("Next Fib Step Ahead" with >= 0.40 ATR minimum spacing)
   //     Walks forward Fib milestones [61.8%, 78.6%, 100%, 127.2%] so early flips (~30-45%)
   //     don't have to wait +2 ATR for 100% while Add #1 -> Add #2 stay cleanly spaced (>= 0.40 ATR)
   //     and strictly winners-only (>= +0.40 ATR) with protective internal SLs (E0+0.25 / Add#1).
   bool EvaluateFibPyramidTrigger(bool isBuy, double currentPx, double oldestOpenPx, double atrVal,
                                  double totalAdv, bool add1Fired, bool add2Fired,
                                  double add1EntryPx, bool allowAdd1, bool allowAdd2,
                                  const SFibState &f,
                                  int &outSlot, double &outInternalSl, string &outTag) const
     {
      outSlot       = 0;
      outInternalSl = 0.0;
      outTag        = "";
      if(!UseFibPyramids() || !f.valid || atrVal <= 0.0 || totalAdv < 0.40 * atrVal)
         return false;

      // Never add if already at or past primary 161.8% harvest target
      if(f.ext1618 > 0.0)
        {
         bool past161 = isBuy ? (currentPx >= f.ext1618 - 0.15 * atrVal)
                              : (currentPx <= f.ext1618 + 0.15 * atrVal);
         if(past161) return false;
        }

      double esgn    = isBuy ? 1.0 : -1.0;
      bool   hasBase = (f.extAnchorC > 0.0 && f.extBaseRange > 0.0);
      double lvl618  = hasBase ? (f.extAnchorC + esgn * 0.618 * f.extBaseRange) : 0.0;
      double lvl786  = hasBase ? (f.extAnchorC + esgn * 0.786 * f.extBaseRange) : 0.0;
      double lvl1000 = f.ext1000;
      double lvl1272 = f.ext1272;

      double minStep = 0.40 * atrVal;
      double minRoom = 0.30 * atrVal;

      // Add #1: first Fib step >= +0.40 ATR ahead of entry with >= 0.30 ATR room to 161.8%
      //         (fallback +0.75 ATR winner if no Fib step sits in that window)
      if(allowAdd1 && !add1Fired)
        {
         double cands1[4] = { lvl618, lvl786, lvl1000, lvl1272 };
         string lbls1[4]  = { "61.8%", "78.6%", "100%", "127.2%" };
         double target1   = 0.0;
         string target1Lbl = "";
         for(int i = 0; i < 4; i++)
           {
            double lv = cands1[i];
            if(lv <= 0.0) continue;
            bool farEnough = isBuy ? (lv >= oldestOpenPx + minStep) : (lv <= oldestOpenPx - minStep);
            if(!farEnough) continue;
            if(f.ext1618 > 0.0)
              {
               double rm = isBuy ? (f.ext1618 - lv) : (lv - f.ext1618);
               if(rm < minRoom) continue;
              }
            target1    = lv;
            target1Lbl = lbls1[i];
            break;
           }

         bool hitAdd1 = (target1 > 0.0)
                        ? (isBuy ? (currentPx >= target1) : (currentPx <= target1))
                        : (totalAdv >= 0.75 * atrVal);
         if(hitAdd1)
           {
            if(f.ext1618 > 0.0)
              {
               double room161 = isBuy ? (f.ext1618 - currentPx) : (currentPx - f.ext1618);
               if(room161 < minRoom) return false;
              }
            outSlot = 1;
            // Tuck Add #1 internal SL at E0 + 0.25 ATR (or F61.8 if further in profit, strictly protecting E0)
            double minLock = isBuy ? (oldestOpenPx + 0.25 * atrVal) : (oldestOpenPx - 0.25 * atrVal);
            double fibSl   = minLock;
            if(f.ret618 > 0.0)
              {
               if(isBuy && f.ret618 > minLock && f.ret618 < currentPx - 0.25 * atrVal) fibSl = f.ret618;
               if(!isBuy && f.ret618 < minLock && f.ret618 > currentPx + 0.25 * atrVal) fibSl = f.ret618;
              }
            outInternalSl = fibSl;
            outTag = (target1 > 0.0) ? StringFormat("Fib %s breakout (%.2f)", target1Lbl, target1)
                                     : "Fib Add#1 (+0.75 ATR winner)";
            return true;
           }
        }

      // Add #2: next Fib step >= +0.40 ATR past Add #1 with >= 0.30 ATR clear runway to 161.8%
      //         Internal SL at Add #1 entry so a reversal never turns a winning basket negative.
      if(allowAdd2 && add1Fired && !add2Fired && add1EntryPx > 0.0)
        {
         bool pastAdd1 = isBuy ? (currentPx >= add1EntryPx + minStep)
                               : (currentPx <= add1EntryPx - minStep);
         if(!pastAdd1) return false;

         double cands2[3] = { lvl786, lvl1000, lvl1272 };
         string lbls2[3]  = { "78.6%", "100%", "127.2%" };
         double target2   = 0.0;
         string target2Lbl = "";
         for(int i = 0; i < 3; i++)
           {
            double lv = cands2[i];
            if(lv <= 0.0) continue;
            bool farEnough = isBuy ? (lv >= add1EntryPx + minStep) : (lv <= add1EntryPx - minStep);
            if(!farEnough) continue;
            if(f.ext1618 > 0.0)
              {
               double rm = isBuy ? (f.ext1618 - lv) : (lv - f.ext1618);
               if(rm < minRoom) continue;
              }
            target2    = lv;
            target2Lbl = lbls2[i];
            break;
           }

         bool hitAdd2 = (target2 > 0.0)
                        ? (isBuy ? (currentPx >= target2) : (currentPx <= target2))
                        : (totalAdv >= 1.25 * atrVal);
         if(hitAdd2)
           {
            // Enforce clear room to 161.8% ceiling
            if(f.ext1618 > 0.0)
              {
               double room161 = isBuy ? (f.ext1618 - currentPx) : (currentPx - f.ext1618);
               if(room161 < minRoom) return false;
              }
            outSlot       = 2;
            outInternalSl = add1EntryPx; // Protect basket net positive at Add #1 entry
            outTag        = (target2 > 0.0) ? StringFormat("Fib %s Add#2 (%.2f)", target2Lbl, target2)
                                            : "Fib Add#2 (+1.25 ATR winner)";
            return true;
           }
        }
      return false;
     }

   // Helper: true ONLY if levelPx is strictly in profit ahead of entryPx.
   // Prevents late / stretch-probe entries from locking BE 1 second after opening
   // on a Fib level price had ALREADY passed before the trade opened!
   static bool IsLevelAheadOfEntry(bool isBuy, double levelPx, double entryPx)
     {
      if(levelPx <= 0.0 || entryPx <= 0.0) return false;
      return isBuy ? (levelPx > entryPx) : (levelPx < entryPx);
     }

   // B4a. Single Source of Truth: 2-Regime Post-Harvest Structural Fib Shelf Stop
   //      - wave_rider    : Base runner keeps its original broker SL untouched (no BE/shelf trail)
   //      - hybrid_runner : Base runner keeps its original broker SL untouched until pyramid adds
   //                        are harvested (bankerDone == true); post-harvest runner uses a relaxed
   //                        2-floor Fib cushion (stays BE at 161.8%, 200%->127.2%, 261.8%->161.8%)
   bool ComputeFibShelfStop(bool isBuy, double currentPx, double oldestOpenPx, double atrVal,
                            double totalAdv, string activeRegime, const SFibState &f,
                            double &outTargetSl, string &outReason, bool bankerDone = false) const
     {
      outTargetSl = 0.0;
      outReason   = "";
      if(!UseFibTp() || !f.valid || atrVal <= 0.0 || oldestOpenPx <= 0.0 || totalAdv <= 0.0)
         return false;

      // Wave-Rider keeps the base runner's original broker SL untouched
      if(activeRegime == "wave_rider")
         return false;

      // Hybrid-Runner keeps the base runner's original broker SL untouched until pyramid adds
      // have been harvested (bankerDone == true). After harvest, it stays at Break-Even at 161.8%
      // and leaves 1 extra Fib floor of pullback room (2-step cushion):
      //   - Clears 200%   -> SL locks at 127.2% (room to retest 161.8%)
      //   - Clears 261.8% -> SL locks at 161.8% (room to retest 200%)
      if(!bankerDone)
         return false;

      if(IsLevelAheadOfEntry(isBuy, f.ext2618, oldestOpenPx) &&
         (isBuy ? (currentPx >= f.ext2618 + 0.15 * atrVal) : (currentPx <= f.ext2618 - 0.15 * atrVal)))
        {
         bool shelfInProfit = IsLevelAheadOfEntry(isBuy, f.ext1618, oldestOpenPx);
         outTargetSl = shelfInProfit ? f.ext1618 : oldestOpenPx;
         outReason   = shelfInProfit
                       ? StringFormat("Fib Trade [hybrid_runner] post-harvest shelf SL -> 161.8%% (%.2f, 2-floor cushion)", f.ext1618)
                       : "Fib Trade [hybrid_runner] post-harvest cleared 261.8% -> hold BE";
         return true;
        }
      if(IsLevelAheadOfEntry(isBuy, f.ext2000, oldestOpenPx) &&
         (isBuy ? (currentPx >= f.ext2000 + 0.15 * atrVal) : (currentPx <= f.ext2000 - 0.15 * atrVal)))
        {
         bool shelfInProfit = IsLevelAheadOfEntry(isBuy, f.ext1272, oldestOpenPx);
         outTargetSl = shelfInProfit ? f.ext1272 : oldestOpenPx;
         outReason   = shelfInProfit
                       ? StringFormat("Fib Trade [hybrid_runner] post-harvest shelf SL -> 127.2%% (%.2f, 2-floor cushion)", f.ext1272)
                       : "Fib Trade [hybrid_runner] post-harvest cleared 200% -> hold BE";
         return true;
        }
      return false;
     }

   // B4b. Clean 2-Regime Fib Take-Profit, Banker Harvest & Post-Harvest Runner Trail
   //      Extension peak watcher ALWAYS evaluates before SL ratchet return so
   //      161.8% -> 200% -> 261.8% peak tracking is never starved above 161.8%!
   int EvaluateFibTradeExit(bool isBuy, double currentPx, double oldestOpenPx, double atrVal,
                            double totalAdv, double basketProfit, int openCount, bool bankerDone,
                            string activeRegime, const SWaveState &w, const SFibState &f,
                            string fibArmedKey, string fibPeakKey,
                            double &outTargetSl, string &outReason) const
     {
      outTargetSl = 0.0;
      outReason   = "";
      if(!UseFibTp() || !f.valid || atrVal <= 0.0 || oldestOpenPx <= 0.0 || basketProfit <= 0.0)
         return FIB_ACTION_NONE;

      // --- REGIME 1: WAVE_RIDER (Pure Trend Runner: original broker SL untouched,
      //     exits on 161.8% -> 200% -> 261.8% extension rejection or 38.2% giveback) ---
      if(activeRegime == "wave_rider")
        {
         string wrReason = "";
         if(EvaluateExtensionExit(isBuy, currentPx, oldestOpenPx, atrVal, basketProfit, w, f,
                                  fibArmedKey, fibPeakKey, wrReason))
           {
            outReason = "[wave_rider] " + wrReason;
            return FIB_ACTION_CLOSE_ALL;
           }
         return FIB_ACTION_NONE;
        }

      // --- REGIME 2: HYBRID_RUNNER (Banker Harvest adds -> Extension Watcher -> Post-Harvest 2-Floor Shelf) ---
      if(!bankerDone && openCount > 1 && totalAdv >= 0.75 * atrVal)
        {
         bool harvest127Cluster = (f.ext1272 > 0.0 && f.ext1272Cluster >= 2) &&
                                  (isBuy ? (currentPx >= f.ext1272) : (currentPx <= f.ext1272));
         bool harvest161        = (f.ext1618 > 0.0) &&
                                  (isBuy ? (currentPx >= f.ext1618 - 0.10 * atrVal)
                                         : (currentPx <= f.ext1618 + 0.10 * atrVal));
         bool fallbackHarvest   = (f.ext1618 <= 0.0 && totalAdv >= 1.75 * atrVal);
         if(harvest127Cluster || harvest161 || fallbackHarvest)
           {
            outTargetSl = oldestOpenPx;
            if(harvest127Cluster)
               outReason = StringFormat("Fib Trade [hybrid_runner] Banker Harvest adds @ 127.2%% Cluster *%d (%.2f)",
                                        f.ext1272Cluster, f.ext1272);
            else if(harvest161)
               outReason = StringFormat("Fib Trade [hybrid_runner] Banker Harvest adds @ 161.8%% (%.2f)", f.ext1618);
            else
               outReason = "Fib Trade [hybrid_runner] Banker Harvest adds (+1.75 ATR fallback)";
            return FIB_ACTION_HARVEST_ADDS;
           }
        }

      // Always evaluate 161.8% -> 200% -> 261.8% peak watcher BEFORE post-harvest shelf SL!
      string hyReason = "";
      if(EvaluateExtensionExit(isBuy, currentPx, oldestOpenPx, atrVal, basketProfit, w, f,
                               fibArmedKey, fibPeakKey, hyReason))
        {
         outReason = "[hybrid_runner] " + hyReason;
         return FIB_ACTION_CLOSE_ALL;
        }
      if(ComputeFibShelfStop(isBuy, currentPx, oldestOpenPx, atrVal, totalAdv, activeRegime, f,
                             outTargetSl, outReason, bankerDone))
         return FIB_ACTION_TIGHTEN_SL;
      return FIB_ACTION_NONE;
     }
  };

#endif
