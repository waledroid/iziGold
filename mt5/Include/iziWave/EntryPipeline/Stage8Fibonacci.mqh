// Stage8Fibonacci.mqh — Plug-and-Play Stage 8 Fibonacci Policy & Decision Module.
//
// Consumes real-time SFibState produced by CFibEngineModule (on CModuleBus) and applies
// 5 independently toggleable, hot-synced decision modifiers:
//   1. pullback_golden_zone : Stage 4.2 Golden Pocket (38.2%-61.8%) filter + real-time
//                             wick-rejection probe trigger (enters at 0.65x probe first!)
//   2. sr_confluence        : Boosts S/R wall priority when Cluster >= 2 (Fib + S/R/VP)
//   3. ext_exit_161         : Progressive 127.2% confluent BE + 161.8% -> 200% -> 261.8%
//                             rejection watcher with clean-body-break auto-promotion &
//                             38.2% proportional runner giveback on >= 3.5 ATR waves
//   4. pyramid_ext_guard    : Stage 5 blocks Add #2 near active extension ceiling / Cluster >= 2 wall
//   5. flip_retrace_sizing  : Stage 3 early (<50%) 1.0x vs mid-range (50-78.6%) 0.65x probe
//
// When master `stage8_fibonacci.enabled == false`, EVERY decision method is an instant
// no-op pass-through (100% identical to baseline fixed-ATR EA), while `shadow_log`
// records Fib telemetry for /api/fib-scorecard and `draw_chart` renders live per-wave Fibs.
#ifndef XAU_STAGE8_FIBONACCI_MQH
#define XAU_STAGE8_FIBONACCI_MQH

#include <iziWave/EntryPipeline/EntryNode.mqh>
#include <iziWave/Core/WaveTypes.mqh>
#include <iziWave/Core/FibTypes.mqh>

class CStage8Fibonacci : public CEntryNode
  {
public:
   CEntryNode m_shadowLog;
   CEntryNode m_pullbackGoldenZone;
   CEntryNode m_srConfluence;
   CEntryNode m_extExit161;
   CEntryNode m_pyramidExtGuard;
   CEntryNode m_flipRetraceSizing;
   CEntryNode m_drawChart;

   CStage8Fibonacci()
      : CEntryNode("stage8_fibonacci", true),
        m_shadowLog("stage8_fibonacci.shadow_log", true),
        m_pullbackGoldenZone("stage8_fibonacci.pullback_golden_zone", true),
        m_srConfluence("stage8_fibonacci.sr_confluence", true),
        m_extExit161("stage8_fibonacci.ext_exit_161", true),
        m_pyramidExtGuard("stage8_fibonacci.pyramid_ext_guard", true),
        m_flipRetraceSizing("stage8_fibonacci.flip_retrace_sizing", true),
        m_drawChart("stage8_fibonacci.draw_chart", true)
     {}

   void Init() {}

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

   // 1. Stage 3 Flip Retracement Sizing (Phase 0 validated: <50% = 71.4% WR, 50-78.6% = 39-43% WR)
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

   // 2a. Stage 4.2 Pullback Golden Pocket Gate (30%-61.8% allowed; >61.8% / >78.6% broken / >=161.8% climax rejected)
   bool EvaluatePullbackGoldenZone(const SFibState &f, string &outWhy) const
     {
      outWhy = "";
      if(!UsePullbackGolden()) return true;
      if(!f.valid || f.curRetracePct < 0.0) return true;

      if(f.structureBroken)
        {
         outWhy = StringFormat("Fib structural breakdown (>78.6%% @ %.2f)", f.ret786);
         return false;
        }
      if(f.curExtPct >= 1.618)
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

   // 3. S/R Wall + Fibonacci Confluence (within 0.25 ATR of any active Fib level)
   bool IsSrWallConfluent(double wallLo, double wallHi, double atrVal, const SFibState &f, string &outLvl) const
     {
      outLvl = "";
      if(!f.valid || atrVal <= 0.0 || wallHi < wallLo) return false;
      double tol = 0.25 * atrVal;
      double lvls[7]  = { f.ret382, f.ret500, f.ret618, f.ext1272, f.ext1618, f.ext2000, f.ext2618 };
      string names[7] = { "38.2%", "50.0%", "61.8%", "127.2%", "161.8%", "200.0%", "261.8%" };
      for(int i = 0; i < 7; i++)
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

   // 4. Stage 5 Pyramid Exhaustion Guard (blocks Add #2 near active extension ceiling or Cluster>=2 wall)
   bool AllowPyramidAdd2(const SFibState &f, bool isBuy, double curPx, double atrVal, string &outWhy) const
     {
      outWhy = "";
      if(!UsePyramidExtGuard()) return true;
      if(!f.valid || atrVal <= 0.0 || curPx <= 0.0) return true;

      // Block if right underneath a Cluster >= 2 confluent 127.2% wall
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

      // Block if within 0.30 ATR of active primary extension target (161.8% / 200% / 261.8%)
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

   // 5a. Confluent 127.2% Early Breakeven Lock Signal
   bool ShouldLockBeAt127(const SFibState &f, bool isBuy, double currentPx, double atrVal, double basketProfit) const
     {
      if(!UseExtExit161() || !f.valid || f.ext1272 <= 0.0 || atrVal <= 0.0 || basketProfit <= 0.0)
         return false;
      if(f.ext1272Cluster < 2) return false;
      return isBuy ? (currentPx >= f.ext1272) : (currentPx <= f.ext1272);
     }

   // 5b. Progressive Stage 6 Extension Rejection Watcher (161.8% -> 200% -> 261.8%) & 38.2% Runner Giveback
   //     If a closed candle cleanly clears 161.8% + 0.15 ATR, CFibEngineModule increments
   //     f.extCleanBreaks so ActiveExtensionTargetPrice() auto-promotes to 200% then 261.8%!
   bool EvaluateExtensionExit(bool isBuy, double currentPx, double oldestOpenPx,
                              double atrVal, double basketProfit,
                              const SWaveState &w, const SFibState &f,
                              string fibArmedKey, string fibPeakKey, string &outReason) const
     {
      outReason = "";
      if(!UseExtExit161()) return false;
      if(!f.valid || atrVal <= 0.0 || oldestOpenPx <= 0.0 || basketProfit <= 0.0) return false;

      double tgtPx    = f.ActiveExtensionTargetPrice();
      string tgtLabel = f.ActiveExtensionTargetLabel();
      int    tgtTier  = (f.extCleanBreaks >= 2) ? 3 : ((f.extCleanBreaks >= 1) ? 2 : 1);

      if(tgtPx > 0.0)
        {
         double armedTier = GlobalVariableGet(fibArmedKey);
         // If price cleanly promoted to a higher tier (e.g. 161.8% -> 200%), disarm the old tier so runner rides!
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

            // Tighter rejection retrace (0.25 ATR) on Cluster >= 2 wall vs 0.32 ATR on standalone Fib
            double rejAtr = (f.ActiveExtensionTargetCluster() >= 2) ? 0.25 : 0.32;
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

      // Proportional 38.2% runner giveback guard (only on large >= 3.5 ATR waves)
      if(w.wavePeakTravelAtr >= 3.50 && f.curRetracePct >= 0.382)
        {
         double curAdv = isBuy ? (currentPx - oldestOpenPx) : (oldestOpenPx - currentPx);
         if(curAdv >= 0.50 * atrVal)
           {
            GlobalVariableSet(fibArmedKey, 0.0);
            GlobalVariableSet(fibPeakKey, 0.0);
            outReason = StringFormat("Fib 38.2%% runner giveback (wave %.2f ATR, retrace=%.1f%%)",
                                     w.wavePeakTravelAtr, f.curRetracePct * 100.0);
            return true;
           }
        }
      return false;
     }
  };

#endif
