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
//     1. fib_sl       : Regime-aware Fib Stop-Loss (chop=tight 61.8%/78.6% [0.75-1.25 ATR],
//                       hybrid=balanced 78.6%/A [1.00-1.85 ATR], wave_rider=wide A [1.25-2.25 ATR])
//     2. fib_pyramids : Replaces fixed +0.75/+1.25 ATR with Add #1 @ 100% breakout &
//                       Add #2 @ 127.2% breakout (winners only, internal SL behind prior Fib)
//     3. fib_tp       : Distinct 3-regime Fib Take-Profit & SL Ratchet:
//                       - chop_defense  : Early BE @ +0.50 ATR / 100%, full exit fast @ 100%/127.2%
//                       - hybrid_runner : Harvest adds @ 161.8% (or 127.2% Cluster>=2), runner -> 200%/261.8%
//                       - wave_rider    : No early harvest; structural SL ratchet (127.2->BE, 161.8->127.2, 200->161.8)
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

   // =========================================================================
   // LAYER B: FIB TRADE (SL, Pyramids, TP & Distinct 3-Regime Execution)
   // Powered by the exact same CFibEngineModule SFibState!
   // =========================================================================

   // B1. Regime-Differentiated Entry Policy (when Fib Trade is ON)
   bool EvaluateFibTradeRegimeEntry(string activeRegime, const SFibState &f,
                                    double &outScale, bool &outLockPyr, string &outBlockWhy) const
     {
      outScale    = 1.0;
      outLockPyr  = false;
      outBlockWhy = "";
      if(!UseFibTrade()) return true;

      if(activeRegime == "chop_defense")
        {
         // Chop Defense: strict hit-and-run probe sizing, zero pyramiding
         outScale   = 0.65;
         outLockPyr = true;
         return true;
        }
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
      // hybrid_runner: full sizing + Fib pyramids active
      return true;
     }

   // B2. Regime-Aware Structural Fib Stop-Loss (replaces blind fixed ATR SL when Fib Trade SL is ON)
   double ComputeFibStopLoss(bool isBuy, double entryPx, double baseSl, double atrVal,
                             string activeRegime, const SFibState &f, string &outTag) const
     {
      outTag = "";
      if(!UseFibSl() || !f.valid || entryPx <= 0.0 || atrVal <= 0.0)
         return baseSl;

      double anchor = 0.0;
      double bufAtr = 0.20, minAtr = 1.00, maxAtr = 1.85;
      string anchorName = "";

      if(activeRegime == "chop_defense")
        {
         // Tight chop stop: F 61.8% (fallback 78.6%), clamped [0.75, 1.25] ATR
         anchor     = (f.ret618 > 0.0) ? f.ret618 : f.ret786;
         anchorName = (f.ret618 > 0.0) ? "F61.8" : "F78.6";
         bufAtr     = 0.15;
         minAtr     = 0.75;
         maxAtr     = 1.25;
        }
      else if(activeRegime == "wave_rider")
        {
         // Wide structural runner stop: Swing A + 0.25 ATR cushion, clamped [1.25, 2.25] ATR
         anchor     = (f.retAnchorA > 0.0) ? f.retAnchorA : f.ret786;
         anchorName = (f.retAnchorA > 0.0) ? "SwingA" : "F78.6";
         bufAtr     = 0.25;
         minAtr     = 1.25;
         maxAtr     = 2.25;
        }
      else
        {
         // Hybrid Runner balanced stop: F 78.6% (fallback Swing A) + 0.20 ATR, clamped [1.00, 1.85] ATR
         anchor     = (f.ret786 > 0.0) ? f.ret786 : f.retAnchorA;
         anchorName = (f.ret786 > 0.0) ? "F78.6" : "SwingA";
         bufAtr     = 0.20;
         minAtr     = 1.00;
         maxAtr     = 1.85;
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

      outTag = StringFormat("FibSL[%s/%s]=%.2f (%.2f ATR)",
                            activeRegime, anchorName, finalSl, clampedDist / atrVal);
      return finalSl;
     }

   // B3. Fib-Driven Pyramid Trigger (replaces fixed +0.75/+1.25 ATR with 100% & 127.2% breakouts!)
   //     Strictly winners-only: requires totalAdv >= 0.40 ATR before any add can fire.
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

      // Add #1: clears 100% structural swing equality (fallback +0.75 ATR if ext1000 already behind entry)
      if(allowAdd1 && !add1Fired)
        {
         bool useExt100 = (f.ext1000 > 0.0) &&
                          (isBuy ? (f.ext1000 > oldestOpenPx + 0.30 * atrVal)
                                 : (f.ext1000 < oldestOpenPx - 0.30 * atrVal));
         bool hitAdd1 = useExt100
                        ? (isBuy ? (currentPx >= f.ext1000) : (currentPx <= f.ext1000))
                        : (totalAdv >= 0.75 * atrVal);
         if(hitAdd1)
           {
            outSlot = 1;
            // Tuck Add #1 internal SL behind F61.8 or E0 + 0.20 ATR (strictly protecting E0)
            double minLock = isBuy ? (oldestOpenPx + 0.20 * atrVal) : (oldestOpenPx - 0.20 * atrVal);
            double fibSl   = minLock;
            if(f.ret618 > 0.0)
              {
               if(isBuy && f.ret618 > minLock && f.ret618 < currentPx - 0.25 * atrVal) fibSl = f.ret618;
               if(!isBuy && f.ret618 < minLock && f.ret618 > currentPx + 0.25 * atrVal) fibSl = f.ret618;
              }
            outInternalSl = fibSl;
            outTag = useExt100 ? StringFormat("Fib 100%% breakout (%.2f)", f.ext1000)
                               : "Fib Add#1 (+0.75 ATR winner)";
            return true;
           }
        }

      // Add #2: clears 127.2% extension with >= 0.30 ATR clear runway to 161.8%
      if(allowAdd2 && add1Fired && !add2Fired && add1EntryPx > 0.0)
        {
         bool pastAdd1 = isBuy ? (currentPx > add1EntryPx + 0.20 * atrVal)
                               : (currentPx < add1EntryPx - 0.20 * atrVal);
         bool useExt127 = (f.ext1272 > 0.0) &&
                          (isBuy ? (f.ext1272 > add1EntryPx + 0.20 * atrVal)
                                 : (f.ext1272 < add1EntryPx - 0.20 * atrVal));
         bool hitAdd2 = pastAdd1 && (useExt127
                        ? (isBuy ? (currentPx >= f.ext1272) : (currentPx <= f.ext1272))
                        : (totalAdv >= 1.25 * atrVal));
         if(hitAdd2)
           {
            // Enforce clear room to 161.8% ceiling
            if(f.ext1618 > 0.0)
              {
               double room161 = isBuy ? (f.ext1618 - currentPx) : (currentPx - f.ext1618);
               if(room161 < 0.30 * atrVal) return false;
              }
            outSlot       = 2;
            outInternalSl = add1EntryPx; // Protect basket net positive at Add #1 entry
            outTag        = useExt127 ? StringFormat("Fib 127.2%% breakout (%.2f)", f.ext1272)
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

   // B4a. Single Source of Truth: Regime-Aware Structural Fib Shelf Stop
   //      Every trigger level MUST be strictly ahead of oldestOpenPx (entry price),
   //      so entering already past 100%/127.2% waits for the NEXT Fib milestone ahead!
   //      - chop_defense  : next Fib level ahead (100% or 127.2%) -> BE (fallback +0.50 ATR)
   //      - hybrid_runner : 100% -> BE, 127.2% -> 100%, 161.8% -> 127.2%, 200% -> 161.8%, 261.8% -> 200%
   //      - wave_rider    : 127.2% -> BE, 161.8% -> 127.2%, 200% -> 161.8%, 261.8% -> 200%
   bool ComputeFibShelfStop(bool isBuy, double currentPx, double oldestOpenPx, double atrVal,
                            double totalAdv, string activeRegime, const SFibState &f,
                            double &outTargetSl, string &outReason) const
     {
      outTargetSl = 0.0;
      outReason   = "";
      if(!UseFibTp() || !f.valid || atrVal <= 0.0 || oldestOpenPx <= 0.0 || totalAdv <= 0.0)
         return false;

      if(activeRegime == "chop_defense")
        {
         bool cleared100Ahead = IsLevelAheadOfEntry(isBuy, f.ext1000, oldestOpenPx) &&
                                (isBuy ? (currentPx >= f.ext1000 + 0.15 * atrVal)
                                       : (currentPx <= f.ext1000 - 0.15 * atrVal));
         bool cleared127Ahead = IsLevelAheadOfEntry(isBuy, f.ext1272, oldestOpenPx) &&
                                (isBuy ? (currentPx >= f.ext1272 + 0.15 * atrVal)
                                       : (currentPx <= f.ext1272 - 0.15 * atrVal));
         if(totalAdv >= 0.50 * atrVal || cleared100Ahead || cleared127Ahead)
           {
            outTargetSl = oldestOpenPx;
            outReason   = "Fib Trade [chop_defense] early BE lock (+0.50 ATR / next Fib)";
            return true;
           }
         return false;
        }

      // Shared top shelves for both wave_rider & hybrid_runner:
      // Each trigger level must lie ahead of entry; lock prior shelf if ahead of BE, else lock BE.
      if(IsLevelAheadOfEntry(isBuy, f.ext2618, oldestOpenPx) &&
         (isBuy ? (currentPx >= f.ext2618 + 0.15 * atrVal) : (currentPx <= f.ext2618 - 0.15 * atrVal)))
        {
         bool shelfInProfit = IsLevelAheadOfEntry(isBuy, f.ext2000, oldestOpenPx);
         outTargetSl = shelfInProfit ? f.ext2000 : oldestOpenPx;
         outReason   = shelfInProfit
                       ? StringFormat("Fib Trade [%s] shelf SL -> 200%% (%.2f)", activeRegime, f.ext2000)
                       : StringFormat("Fib Trade [%s] cleared 261.8%% -> lock BE", activeRegime);
         return true;
        }
      if(IsLevelAheadOfEntry(isBuy, f.ext2000, oldestOpenPx) &&
         (isBuy ? (currentPx >= f.ext2000 + 0.15 * atrVal) : (currentPx <= f.ext2000 - 0.15 * atrVal)))
        {
         bool shelfInProfit = IsLevelAheadOfEntry(isBuy, f.ext1618, oldestOpenPx);
         outTargetSl = shelfInProfit ? f.ext1618 : oldestOpenPx;
         outReason   = shelfInProfit
                       ? StringFormat("Fib Trade [%s] shelf SL -> 161.8%% (%.2f)", activeRegime, f.ext1618)
                       : StringFormat("Fib Trade [%s] cleared 200%% -> lock BE", activeRegime);
         return true;
        }
      if(IsLevelAheadOfEntry(isBuy, f.ext1618, oldestOpenPx) &&
         (isBuy ? (currentPx >= f.ext1618 + 0.15 * atrVal) : (currentPx <= f.ext1618 - 0.15 * atrVal)))
        {
         bool shelfInProfit = IsLevelAheadOfEntry(isBuy, f.ext1272, oldestOpenPx);
         outTargetSl = shelfInProfit ? f.ext1272 : oldestOpenPx;
         outReason   = shelfInProfit
                       ? StringFormat("Fib Trade [%s] shelf SL -> 127.2%% (%.2f)", activeRegime, f.ext1272)
                       : StringFormat("Fib Trade [%s] cleared 161.8%% -> lock BE", activeRegime);
         return true;
        }

      if(activeRegime == "wave_rider")
        {
         // Wave-Rider waits for 127.2% ahead of entry before locking BE (never choked at 100%)
         if(IsLevelAheadOfEntry(isBuy, f.ext1272, oldestOpenPx) &&
            (isBuy ? (currentPx >= f.ext1272 + 0.15 * atrVal) : (currentPx <= f.ext1272 - 0.15 * atrVal)))
           {
            outTargetSl = oldestOpenPx;
            outReason   = "Fib Trade [wave_rider] cleared 127.2% -> lock BE";
            return true;
           }
         return false;
        }

      // hybrid_runner: 127.2% ahead -> lock 100% (if ahead of BE, else BE); 100% ahead -> lock BE
      if(IsLevelAheadOfEntry(isBuy, f.ext1272, oldestOpenPx) &&
         (isBuy ? (currentPx >= f.ext1272 + 0.15 * atrVal) : (currentPx <= f.ext1272 - 0.15 * atrVal)))
        {
         bool ext100InProfit = IsLevelAheadOfEntry(isBuy, f.ext1000, oldestOpenPx);
         outTargetSl = ext100InProfit ? f.ext1000 : oldestOpenPx;
         outReason   = ext100InProfit
                       ? StringFormat("Fib Trade [hybrid_runner] shelf SL -> 100%% (%.2f)", f.ext1000)
                       : "Fib Trade [hybrid_runner] cleared 127.2% -> lock BE";
         return true;
        }
      if(IsLevelAheadOfEntry(isBuy, f.ext1000, oldestOpenPx) &&
         (isBuy ? (currentPx >= f.ext1000 + 0.15 * atrVal) : (currentPx <= f.ext1000 - 0.15 * atrVal)))
        {
         outTargetSl = oldestOpenPx;
         outReason   = "Fib Trade [hybrid_runner] cleared 100% -> lock BE";
         return true;
        }
      return false;
     }

   // B4b. Distinct 3-Regime Fib Take-Profit, Banker Harvest & Structural SL Ratchet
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

      // --- REGIME 1: CHOP_DEFENSE (Fast hit-and-run: FULL TP @ 127.2%/100%, BE @ +0.50 ATR) ---
      if(activeRegime == "chop_defense")
        {
         if(f.ext1272 > 0.0 && totalAdv >= 0.45 * atrVal)
           {
            bool hit127 = isBuy ? (currentPx >= f.ext1272 - 0.05 * atrVal)
                                : (currentPx <= f.ext1272 + 0.05 * atrVal);
            if(hit127)
              {
               outReason = StringFormat("Fib Trade [chop_defense] TP1 @ 127.2%% (%.2f, +%.2f ATR)",
                                        f.ext1272, totalAdv / atrVal);
               return FIB_ACTION_CLOSE_ALL;
              }
           }
         if(f.ext1000 > 0.0 && totalAdv >= 0.65 * atrVal)
           {
            bool hit100 = isBuy ? (currentPx >= f.ext1000 - 0.05 * atrVal)
                                : (currentPx <= f.ext1000 + 0.05 * atrVal);
            if(hit100)
              {
               outReason = StringFormat("Fib Trade [chop_defense] TP1 @ 100%% (%.2f, +%.2f ATR)",
                                        f.ext1000, totalAdv / atrVal);
               return FIB_ACTION_CLOSE_ALL;
              }
           }
         if(ComputeFibShelfStop(isBuy, currentPx, oldestOpenPx, atrVal, totalAdv, activeRegime, f, outTargetSl, outReason))
            return FIB_ACTION_TIGHTEN_SL;
         return FIB_ACTION_NONE;
        }

      // --- REGIME 2: WAVE_RIDER (Pure Trend Runner: watcher ALWAYS runs first, then shelf SL) ---
      if(activeRegime == "wave_rider")
        {
         // Always evaluate 161.8% -> 200% -> 261.8% peak watcher FIRST so ratchet never starves it!
         string wrReason = "";
         if(EvaluateExtensionExit(isBuy, currentPx, oldestOpenPx, atrVal, basketProfit, w, f,
                                  fibArmedKey, fibPeakKey, wrReason))
           {
            outReason = "[wave_rider] " + wrReason;
            return FIB_ACTION_CLOSE_ALL;
           }
         if(ComputeFibShelfStop(isBuy, currentPx, oldestOpenPx, atrVal, totalAdv, activeRegime, f, outTargetSl, outReason))
            return FIB_ACTION_TIGHTEN_SL;
         return FIB_ACTION_NONE;
        }

      // --- REGIME 3: HYBRID_RUNNER (Banker Harvest adds -> Extension Watcher -> Shelf SL) ---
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

      // Always evaluate 161.8% -> 200% -> 261.8% peak watcher BEFORE shelf SL ratchet return!
      string hyReason = "";
      if(EvaluateExtensionExit(isBuy, currentPx, oldestOpenPx, atrVal, basketProfit, w, f,
                               fibArmedKey, fibPeakKey, hyReason))
        {
         outReason = "[hybrid_runner] " + hyReason;
         return FIB_ACTION_CLOSE_ALL;
        }
      if(ComputeFibShelfStop(isBuy, currentPx, oldestOpenPx, atrVal, totalAdv, activeRegime, f, outTargetSl, outReason))
         return FIB_ACTION_TIGHTEN_SL;
      return FIB_ACTION_NONE;
     }
  };

#endif
