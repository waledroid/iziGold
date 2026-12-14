// Stage8Fibonacci.mqh — Plug-and-Play Stage 8 Fibonacci Retracement & Extension Engine.
//
// Consumes pure Fibonacci facts computed by CWaveInfoModule (SWaveState) and applies
// 5 independently toggleable, hot-synced decision modifiers:
//   1. pullback_golden_zone : Stage 4.2 38.2%-61.8% golden pocket + >61.8% wave break
//   2. sr_confluence        : Boosts S/R wall priority when within 0.25 ATR of a Fib level
//   3. ext_exit_161         : Stage 6 161.8% extension rejection watcher & 38.2% runner giveback
//   4. pyramid_ext_guard    : Stage 5 blocks Add #2 within 0.30 ATR of 161.8% exhaustion
//   5. flip_retrace_sizing  : Stage 3 early (<50%) 1.0x vs mid-range (50-78.6%) 0.65x probe
//
// When master `stage8_fibonacci.enabled == false`, EVERY decision method is an instant
// no-op pass-through (100% identical to baseline fixed-ATR EA), while `shadow_log`
// continues recording Fib telemetry for A/B scorecard comparison (/api/fib-scorecard).
#ifndef XAU_STAGE8_FIBONACCI_MQH
#define XAU_STAGE8_FIBONACCI_MQH

#include <iziWave/EntryPipeline/EntryNode.mqh>
#include <iziWave/Core/WaveTypes.mqh>

#define XAU_FIB_PREFIX "xau_fib_"

class CStage8Fibonacci : public CEntryNode
  {
private:
   string m_lastDrawKey;

   void DrawRightRail(string suffix, double price, datetime tLeft, datetime tRight,
                      color clr, ENUM_LINE_STYLE style, int width, string label)
     {
      if(price <= 0.0) return;
      string ln = XAU_FIB_PREFIX + suffix + "_ln";
      ObjectDelete(0, ln);
      if(ObjectCreate(0, ln, OBJ_TREND, 0, tLeft, price, tRight, price))
        {
         ObjectSetInteger(0, ln, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, ln, OBJPROP_STYLE, style);
         ObjectSetInteger(0, ln, OBJPROP_WIDTH, width);
         ObjectSetInteger(0, ln, OBJPROP_RAY_RIGHT, false);
         ObjectSetInteger(0, ln, OBJPROP_BACK, true);
         ObjectSetInteger(0, ln, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, ln, OBJPROP_HIDDEN, true);
        }
      string lb = XAU_FIB_PREFIX + suffix + "_lb";
      ObjectDelete(0, lb);
      if(ObjectCreate(0, lb, OBJ_TEXT, 0, tRight, price))
        {
         ObjectSetString(0, lb, OBJPROP_TEXT, " " + label);
         ObjectSetInteger(0, lb, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, lb, OBJPROP_FONTSIZE, 7);
         ObjectSetString(0, lb, OBJPROP_FONT, "Consolas");
         ObjectSetInteger(0, lb, OBJPROP_ANCHOR, ANCHOR_LEFT);
         ObjectSetInteger(0, lb, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, lb, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, lb, OBJPROP_BACK, false);
        }
     }

public:
   CEntryNode m_shadowLog;
   CEntryNode m_pullbackGoldenZone;
   CEntryNode m_srConfluence;
   CEntryNode m_extExit161;
   CEntryNode m_pyramidExtGuard;
   CEntryNode m_flipRetraceSizing;
   CEntryNode m_drawChart;

   CStage8Fibonacci()
      : CEntryNode("stage8_fibonacci", false),
        m_lastDrawKey(""),
        m_shadowLog("stage8_fibonacci.shadow_log", true),
        m_pullbackGoldenZone("stage8_fibonacci.pullback_golden_zone", true),
        m_srConfluence("stage8_fibonacci.sr_confluence", true),
        m_extExit161("stage8_fibonacci.ext_exit_161", true),
        m_pyramidExtGuard("stage8_fibonacci.pyramid_ext_guard", true),
        m_flipRetraceSizing("stage8_fibonacci.flip_retrace_sizing", true),
        m_drawChart("stage8_fibonacci.draw_chart", false)
     {}

   void Init()
     {
      m_lastDrawKey = "";
     }

   bool UseShadowLog()         const { return m_shadowLog.IsEnabled(); }
   bool UsePullbackGolden()    const { return IsEnabled() && m_pullbackGoldenZone.IsEnabled(); }
   bool UseSrConfluence()      const { return IsEnabled() && m_srConfluence.IsEnabled(); }
   bool UseExtExit161()        const { return IsEnabled() && m_extExit161.IsEnabled(); }
   bool UsePyramidExtGuard()   const { return IsEnabled() && m_pyramidExtGuard.IsEnabled(); }
   bool UseFlipRetraceSizing() const { return IsEnabled() && m_flipRetraceSizing.IsEnabled(); }
   bool ShouldDrawChart()      const { return m_drawChart.IsEnabled(); }

   // Compact mode tag persisted on trades.fib_mode for /api/fib-scorecard A/B cohort analysis
   string ModeTag() const
     {
      if(!IsEnabled())
         return m_shadowLog.IsEnabled() ? "off" : "";
      string tag = "on:";
      if(m_pullbackGoldenZone.IsEnabled()) tag += "P";
      if(m_srConfluence.IsEnabled())       tag += "C";
      if(m_extExit161.IsEnabled())         tag += "E";
      if(m_pyramidExtGuard.IsEnabled())    tag += "A";
      if(m_flipRetraceSizing.IsEnabled())  tag += "S";
      return tag;
     }

   string StateSummary(const SWaveState &w) const
     {
      string mode = IsEnabled() ? "ON" : "OFF";
      if(w.fibPriorFlipRetracePct < 0.0 && w.fibCurRetracePct < 0.0)
         return mode;
      return StringFormat("%s ret=%.0f%% ext=%.2fx",
                          mode,
                          (w.fibCurRetracePct >= 0.0 ? w.fibCurRetracePct * 100.0 : MathMax(0.0, w.fibPriorFlipRetracePct * 100.0)),
                          (w.fibCurExtPct > 0.0 ? w.fibCurExtPct : 0.0));
     }

   // 1. Stage 3 Flip Retracement Sizing (Phase 0 validated: <50% = 71.4% WR, 50-78.6% = 39-43% WR)
   void EvaluateFlipSizing(const SWaveState &w, double &outScale, bool &outLockPyr, string &outTag) const
     {
      outScale   = 1.0;
      outLockPyr = false;
      outTag     = "";
      if(!UseFlipRetraceSizing()) return;
      if(w.fibPriorRange <= 0.0 || w.fibPriorFlipRetracePct < 0.0) return;

      double r = w.fibPriorFlipRetracePct;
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

   // 2. Stage 4.2 Pullback Golden Pocket (30%-61.8% retracement allowed; >61.8% structural breakdown)
   bool EvaluatePullbackGoldenZone(const SWaveState &w, string &outWhy) const
     {
      outWhy = "";
      if(!UsePullbackGolden()) return true;
      if(w.fibCurRetracePct < 0.0) return true;

      if(w.fibCurRetracePct > 0.618)
        {
         outWhy = StringFormat("Fib breakdown: pullback %.1f%% > 61.8%% (%.2f)",
                               w.fibCurRetracePct * 100.0, w.fibRet618);
         return false;
        }
      if(w.fibCurRetracePct < 0.30)
        {
         outWhy = StringFormat("Fib shallow pullback %.1f%% < 30.0%% (waiting 38.2%% @ %.2f)",
                               w.fibCurRetracePct * 100.0, w.fibRet382);
         return false;
        }
      return true;
     }

   // 3. S/R Wall + Fibonacci Confluence (within 0.25 ATR of 38.2 / 50.0 / 61.8 / 127.2 / 161.8)
   bool IsSrWallConfluent(double wallLo, double wallHi, double atrVal, const SWaveState &w, string &outLvl) const
     {
      outLvl = "";
      if(atrVal <= 0.0 || wallHi < wallLo) return false;
      double tol = 0.25 * atrVal;
      double lvls[5]   = { w.fibRet382, w.fibRet500, w.fibRet618, w.fibExt1272, w.fibExt1618 };
      string names[5]  = { "38.2%", "50.0%", "61.8%", "127.2%", "161.8%" };
      for(int i = 0; i < 5; i++)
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

   // 4. Stage 5 Pyramid Exhaustion Guard (blocks Add #2 within 0.30 ATR of 161.8% extension)
   bool AllowPyramidAdd2(const SWaveState &w, bool isBuy, double curPx, double atrVal, string &outWhy) const
     {
      outWhy = "";
      if(!UsePyramidExtGuard()) return true;
      if(w.fibExt1618 <= 0.0 || atrVal <= 0.0 || curPx <= 0.0) return true;
      double distTo161 = isBuy ? (w.fibExt1618 - curPx) : (curPx - w.fibExt1618);
      if(distTo161 <= 0.30 * atrVal)
        {
         outWhy = StringFormat("Fib 161.8%% exhaustion zone (%.2f, dist=%.2f ATR)",
                               w.fibExt1618, distTo161 / atrVal);
         return false;
        }
      return true;
     }

   // 5. Stage 6 Extension Rejection Watcher (161.8% peak + 0.30 ATR pullback) & 38.2% Runner Giveback
   bool EvaluateExtensionExit(bool isBuy, double currentPx, double oldestOpenPx,
                              double atrVal, double basketProfit, const SWaveState &w,
                              string fibArmedKey, string fibPeakKey, string &outReason) const
     {
      outReason = "";
      if(!UseExtExit161()) return false;
      if(atrVal <= 0.0 || oldestOpenPx <= 0.0 || basketProfit <= 0.0) return false;

      // 5a. 161.8% Fib extension rejection watcher
      if(w.fibExt1618 > 0.0)
        {
         bool reached161 = isBuy ? (currentPx >= w.fibExt1618 - 0.15 * atrVal)
                                 : (currentPx <= w.fibExt1618 + 0.15 * atrVal);
         double armed = GlobalVariableGet(fibArmedKey);
         if(reached161 && armed < 0.5)
           {
            GlobalVariableSet(fibArmedKey, 1.0);
            GlobalVariableSet(fibPeakKey, currentPx);
            armed = 1.0;
            PrintFormat("Stage8Fib: 👁️ Fib 161.8%% watcher ARMED (ext=%.2f, px=%.2f)", w.fibExt1618, currentPx);
           }
         if(armed >= 0.5)
           {
            double peakPx = GlobalVariableGet(fibPeakKey);
            if(isBuy && currentPx > peakPx)      { peakPx = currentPx; GlobalVariableSet(fibPeakKey, peakPx); }
            else if(!isBuy && (peakPx <= 0.0 || currentPx < peakPx)) { peakPx = currentPx; GlobalVariableSet(fibPeakKey, peakPx); }

            double retrace = isBuy ? (peakPx - currentPx) : (currentPx - peakPx);
            if(retrace >= 0.30 * atrVal)
              {
               GlobalVariableSet(fibArmedKey, 0.0);
               GlobalVariableSet(fibPeakKey, 0.0);
               outReason = StringFormat("Fib 161.8%% extension rejection: retraced %.2f ATR from peak %.2f",
                                        retrace / atrVal, peakPx);
               return true;
              }
           }
        }

      // 5b. Proportional 38.2% runner giveback guard (only on large >= 3.5 ATR waves)
      if(w.wavePeakTravelAtr >= 3.50 && w.fibCurRetracePct >= 0.382)
        {
         double curAdv = isBuy ? (currentPx - oldestOpenPx) : (oldestOpenPx - currentPx);
         if(curAdv >= 0.50 * atrVal)
           {
            GlobalVariableSet(fibArmedKey, 0.0);
            GlobalVariableSet(fibPeakKey, 0.0);
            outReason = StringFormat("Fib 38.2%% runner giveback (wave %.2f ATR, retrace=%.1f%%)",
                                     w.wavePeakTravelAtr, w.fibCurRetracePct * 100.0);
            return true;
           }
        }
      return false;
     }

   // Contextual right-margin Fib chart visuals (only drawn when draw_chart == true)
   void DrawChartOverlay(const SWaveState &w, bool hasOpenPos)
     {
      if(!ShouldDrawChart() || w.waveId <= 0 || w.dir == SIGNAL_NONE)
        {
         if(m_lastDrawKey != "")
           {
            ObjectsDeleteAll(0, XAU_FIB_PREFIX);
            m_lastDrawKey = "";
           }
         return;
        }
      datetime now = iTime(_Symbol, PERIOD_CURRENT, 0);
      if(now == 0) return;
      int barSecs = PeriodSeconds(_Period);
      if(barSecs <= 0) barSecs = 900;

      string key = StringFormat("%I64d|%d|%d|%.1f|%.1f|%.1f",
                                w.waveId, (int)hasOpenPos, (int)now,
                                w.fibRet382, w.fibRet618, w.fibExt1618);
      if(key == m_lastDrawKey) return;
      m_lastDrawKey = key;

      ObjectsDeleteAll(0, XAU_FIB_PREFIX);
      datetime tLeft  = now - 16 * barSecs;
      datetime tRight = now + 4 * barSecs;

      if(!hasOpenPos && w.fibRet382 > 0.0 && w.fibRet618 > 0.0)
        {
         // Golden Pocket (38.2% - 61.8%) when flat and waiting for pullback
         DrawRightRail("382", w.fibRet382, tLeft, tRight, C'192,132,252', STYLE_DOT,  1, "Fib 38.2%");
         DrawRightRail("500", w.fibRet500, tLeft, tRight, C'168,85,247',  STYLE_DASH, 1, "Fib 50.0%");
         DrawRightRail("618", w.fibRet618, tLeft, tRight, C'217,70,239',  STYLE_SOLID,1, "Fib 61.8%");
        }
      else if(hasOpenPos && w.fibExt1272 > 0.0 && w.fibExt1618 > 0.0)
        {
         // Extension targets (127.2% / 161.8%) when riding an open trade
         DrawRightRail("1272", w.fibExt1272, tLeft, tRight, C'56,189,248', STYLE_DASH,  1, "Fib 127.2%");
         DrawRightRail("1618", w.fibExt1618, tLeft, tRight, C'251,146,60', STYLE_SOLID, 2, "Fib 161.8%");
        }
     }

   void ClearChartOverlay()
     {
      ObjectsDeleteAll(0, XAU_FIB_PREFIX);
      m_lastDrawKey = "";
     }
  };

#endif
