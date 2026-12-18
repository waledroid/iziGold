// ExitRideModule.mqh — Strategy Module 4 of 4:
// +0.50 ATR Pyramid TP Harvest, 0.03 Trend Ride 1.0 ATR Trailing Stop & S/R Wall Rejection Exit:
//   1. +0.50 ATR Pyramid TP Harvest: closes all 0.10 pyramid adds & locks 0.03 runner at Breakeven
//   2. 1.0 ATR Trailing Stop: trails the retained 0.03 leg 1.0 ATR behind peak price
//   3. S/R Wall Watcher & Reversal Rejection Exit
#ifndef XAU_MODULE_EXIT_RIDE_MQH
#define XAU_MODULE_EXIT_RIDE_MQH

#include <Trade/Trade.mqh>
#include <iziWave/Strategy.mqh>
#include <iziWave/UiApi.mqh>
#include <iziWave/SrZones.mqh>

struct SSrWallWatchCfg
  {
   string tiers;
   bool   isM15Mode;
   bool   addsOnly;
   string armedKey;
   string peakKey;
   string farKey;
   string srExitPriceKey;
   string srReentryArmedKey;
   string srReentryDirKey;
   // M15 ATR fallback & wave-origin arming
   double minAdvAtr;
   double waveOriginPx;
   double minWaveTravelAtr;
   double minEntryAdvAtr;
   // H1 profit floor
   double h1MinProfitAtr;
   double h1MinProfitPrice;
   // Rejection thresholds
   double retraceAtr;
   double retraceRejectAtr;
   // Stage 8 Fib-guided arming & dip trigger (M15)
   bool   useFibArm;
   double fibExtPct;
   double minFibExtPct;
   double minProfitPrice;
   double fibRetracePct;
   double minFibRetrace;
   string fibConfTag;

   void Reset()
     {
      tiers             = "";
      isM15Mode         = false;
      addsOnly          = false;
      armedKey          = "";
      peakKey           = "";
      farKey            = "";
      srExitPriceKey    = "";
      srReentryArmedKey = "";
      srReentryDirKey   = "";
      minAdvAtr         = 2.50;
      waveOriginPx      = 0.0;
      minWaveTravelAtr  = 2.00;
      minEntryAdvAtr    = 0.75;
      h1MinProfitAtr    = 0.75;
      h1MinProfitPrice  = 0.0;
      retraceAtr        = 0.35;
      retraceRejectAtr  = 0.30;
      useFibArm         = false;
      fibExtPct         = -1.0;
      minFibExtPct      = 1.00;
      minProfitPrice    = 0.0;
      fibRetracePct     = -1.0;
      minFibRetrace     = 0.0;
      fibConfTag        = "";
     }
  };

class CExitRideModule
  {
private:
   static double EncodeWallTier(string tier)
     {
      if(tier == "H4")  return 4.0;
      if(tier == "H1")  return 3.0;
      if(tier == "M15") return 2.0;
      return 1.0;
     }

   static string DecodeWallTier(double code)
     {
      if(code >= 3.5) return "H4";
      if(code >= 2.5) return "H1";
      if(code >= 1.5) return "M15";
      return "S/R";
     }

public:
   // 1. Unified S/R Wall Watcher Exit (single state machine for H4, H1, and M15 walls):
   //    Step A: Detect opposing wall within 0.30 ATR -> arm (applying tier/Fib gate) & save farEdge.
   //    Step B: Keep peakPx fresh while pushing into wall; disarm cleanly past farEdge + 0.30 ATR.
   //    Step C: On rejection pullback off peakPx (while basketProfit > 0 & tier profit floor met),
   //            close basket (or adds-only) and arm Stage 4 Breakout Re-Entry at peakPx.
   static bool EvaluateUnifiedSrWallExit(CSrZoneSet *srZones, const SSrWallWatchCfg &cfg,
                                         bool isBuy, double currentPx, double oldestOpenPx,
                                         double atr_value, double basketProfit,
                                         string &outExitReason)
     {
      outExitReason = "";
      if(srZones == NULL || atr_value <= 0.0 || cfg.tiers == "") return false;
      if(cfg.isM15Mode && oldestOpenPx <= 0.0) return false;

      double reqAtr        = (cfg.minAdvAtr > 0.0) ? cfg.minAdvAtr : 2.50;
      double reqWaveAtr    = (cfg.minWaveTravelAtr > 0.0) ? cfg.minWaveTravelAtr : 2.00;
      double reqEntryAtr   = (cfg.minEntryAdvAtr > 0.0) ? cfg.minEntryAdvAtr : 0.75;
      double reqRetrace    = (cfg.retraceAtr > 0.0) ? cfg.retraceAtr : 0.35;
      double reqRetraceRej = (cfg.retraceRejectAtr > 0.0) ? cfg.retraceRejectAtr : 0.30;

      ENUM_SIGNAL pdir = isBuy ? SIGNAL_BUY : SIGNAL_SELL;
      string wallTier = "";
      double wallEdge = 0.0, farEdge = 0.0;
      int srVerdict = srZones.VerdictWithEdge(pdir, currentPx, 0.30 * atr_value, cfg.tiers, wallTier, wallEdge, farEdge);

      double totalAdv     = (oldestOpenPx > 0.0) ? (isBuy ? (currentPx - oldestOpenPx) : (oldestOpenPx - currentPx)) : 0.0;
      double waveTotalAdv = (cfg.waveOriginPx > 0.0)
                            ? (isBuy ? (currentPx - cfg.waveOriginPx) : (cfg.waveOriginPx - currentPx))
                            : 0.0;
      double armedCode    = GlobalVariableGet(cfg.armedKey);

      // Step A: Arm watcher when price enters within 0.30 ATR of an opposing wall
      if(srVerdict == 0 && armedCode < 0.5)
        {
         bool shouldArm = true;
         bool waveArmedOk = false;
         if(cfg.isM15Mode)
           {
            bool alreadyPastFar = (farEdge > 0.0) &&
                                  (isBuy ? (currentPx > farEdge + 0.15 * atr_value)
                                         : (currentPx < farEdge - 0.15 * atr_value));
            double zoneTrigger    = isBuy ? (wallEdge - 0.30 * atr_value) : (wallEdge + 0.30 * atr_value);
            double distBeforeZone = isBuy ? (zoneTrigger - oldestOpenPx)  : (oldestOpenPx - zoneTrigger);
            bool   entryArmedOk   = (!alreadyPastFar &&
                                     distBeforeZone >= reqAtr * atr_value && totalAdv >= reqAtr * atr_value);
            double waveWallDist   = (cfg.waveOriginPx > 0.0)
                                    ? (isBuy ? (wallEdge - cfg.waveOriginPx) : (cfg.waveOriginPx - wallEdge))
                                    : 0.0;
            waveArmedOk = (!alreadyPastFar && cfg.waveOriginPx > 0.0 && basketProfit > 0.0 &&
                           totalAdv >= reqEntryAtr * atr_value &&
                           waveWallDist >= reqWaveAtr * atr_value &&
                           waveTotalAdv >= reqWaveAtr * atr_value);
            bool fibProfitOk = (cfg.minProfitPrice > 0.0) ? (totalAdv >= cfg.minProfitPrice)
                                                          : (totalAdv >= reqEntryAtr * atr_value);
            bool fibArmedOk  = (cfg.useFibArm && !alreadyPastFar && basketProfit > 0.0 &&
                                cfg.fibExtPct >= cfg.minFibExtPct && fibProfitOk);
            shouldArm = cfg.useFibArm ? fibArmedOk : (waveArmedOk || entryArmedOk);
           }

         if(shouldArm)
           {
            armedCode = cfg.isM15Mode ? 1.0 : EncodeWallTier(wallTier);
            GlobalVariableSet(cfg.armedKey, armedCode);
            GlobalVariableSet(cfg.peakKey, currentPx);
            GlobalVariableSet(cfg.farKey, farEdge);
            if(cfg.isM15Mode)
              {
               if(cfg.useFibArm)
                  PrintFormat("TradeManager: [ExitRide] 👁️ M15 Fib Wall Watcher ARMED (Fib ext=%.1f%% >= %.1f%%, adv=+%.2f ATR%s | edge=%.2f, px=%.2f)",
                              cfg.fibExtPct * 100.0, cfg.minFibExtPct * 100.0, totalAdv / atr_value,
                              (cfg.fibConfTag != "" ? " [M15xFib " + cfg.fibConfTag + "]" : ""), wallEdge, currentPx);
               else
                  PrintFormat("TradeManager: [ExitRide] 👁️ M15 Wall Watcher ARMED (wave=+%.2f ATR, entry=+%.2f ATR | edge=%.2f, px=%.2f)",
                              waveTotalAdv / atr_value, totalAdv / atr_value, wallEdge, currentPx);
              }
            else
               PrintFormat("TradeManager: [ExitRide] 👁️ S/R Watcher ARMED at %s wall (edge=%.2f, price=%.2f within 0.30 ATR, scope=%s)",
                           wallTier, wallEdge, currentPx, cfg.addsOnly ? "adds-only" : "full-basket");
           }
        }

      if(armedCode < 0.5) return false;

      // Step B: Track live peakPx & disarm cleanly on breakout past farEdge + 0.30 ATR
      double peakPx = GlobalVariableGet(cfg.peakKey);
      if(isBuy && currentPx > peakPx)
        { peakPx = currentPx; GlobalVariableSet(cfg.peakKey, peakPx); }
      else if(!isBuy && (peakPx <= 0.0 || currentPx < peakPx))
        { peakPx = currentPx; GlobalVariableSet(cfg.peakKey, peakPx); }

      double far = GlobalVariableGet(cfg.farKey);
      if(far > 0.0)
        {
         bool broken = isBuy ? (currentPx > far + 0.30 * atr_value) : (currentPx < far - 0.30 * atr_value);
         if(broken)
           {
            string brkTier = cfg.isM15Mode ? "M15" : ((wallTier != "") ? wallTier : DecodeWallTier(armedCode));
            GlobalVariableSet(cfg.armedKey, 0.0);
            PrintFormat("TradeManager: [ExitRide] 🚀 Clean breakout past %s wall! Price %.2f cleared far edge %.2f + 0.30 ATR — Watcher disarmed",
                        brkTier, currentPx, far);
            return false;
           }
        }

      // Step C: Rejection pullback trigger (profit-gated + tier profit floor)
      if(peakPx <= 0.0) return false;
      double retrace = isBuy ? (peakPx - currentPx) : (currentPx - peakPx);
      double curO = iOpen(_Symbol, _Period, 0);
      double curC = iClose(_Symbol, _Period, 0);
      bool rejectingCandle = isBuy ? (curC < curO) : (curC > curO);

      bool fibRetTrigger = (cfg.isM15Mode && cfg.useFibArm && cfg.minFibRetrace > 0.0 &&
                            cfg.fibRetracePct >= cfg.minFibRetrace);
      bool triggerReversal = (retrace >= reqRetrace * atr_value) ||
                             (rejectingCandle && retrace >= reqRetraceRej * atr_value) ||
                             fibRetTrigger;
      if(!triggerReversal) return false;

      string exitTier = cfg.isM15Mode ? "M15" : ((wallTier != "") ? wallTier : DecodeWallTier(armedCode));
      bool profitGateOk = (basketProfit > 0.0);
      if(!cfg.isM15Mode && exitTier != "H4" && !cfg.addsOnly &&
         (cfg.h1MinProfitPrice > 0.0 || cfg.h1MinProfitAtr > 0.0) && oldestOpenPx > 0.0)
        {
         double peakAdv = isBuy ? (peakPx - oldestOpenPx) : (oldestOpenPx - peakPx);
         double reqH1Px = (cfg.h1MinProfitPrice > 0.0) ? cfg.h1MinProfitPrice : (cfg.h1MinProfitAtr * atr_value);
         profitGateOk = profitGateOk && (peakAdv >= reqH1Px) && (totalAdv > 0.0);
        }
      if(!profitGateOk) return false;

      GlobalVariableSet(cfg.armedKey, 0.0);
      if(!cfg.addsOnly)
        {
         double rearmPx = (peakPx > 0.0) ? peakPx : currentPx;
         GlobalVariableSet(cfg.srExitPriceKey, rearmPx);
         GlobalVariableSet(cfg.srReentryArmedKey, 1.0);
         GlobalVariableSet(cfg.srReentryDirKey, (double)pdir);
        }

      if(cfg.isM15Mode)
        {
         if(cfg.useFibArm)
            outExitReason = StringFormat("M15 S/R wall rejection (Fib %.0f%%%s, entry +%.2f ATR, retraced %.2f ATR from peak %.2f)",
                                         cfg.fibExtPct * 100.0,
                                         (cfg.fibConfTag != "" ? " x " + cfg.fibConfTag : ""),
                                         totalAdv / atr_value, retrace / atr_value, peakPx);
         else if(cfg.waveOriginPx > 0.0)
            outExitReason = StringFormat("M15 S/R wall rejection (wave +%.2f ATR, entry +%.2f ATR, retraced %.2f ATR from peak %.2f)",
                                         waveTotalAdv / atr_value, totalAdv / atr_value, retrace / atr_value, peakPx);
         else
            outExitReason = StringFormat("M15 S/R wall rejection (extended +%.2f ATR, retraced %.2f ATR from peak %.2f)",
                                         totalAdv / atr_value, retrace / atr_value, peakPx);
        }
      else
        {
         outExitReason = StringFormat("S/R wall (%s) reversal exit (%s): retraced %.2f ATR from peak %.2f",
                                      exitTier, cfg.addsOnly ? "adds-only" : "full", retrace / atr_value, peakPx);
        }

      PrintFormat("TradeManager: [ExitRide] 🛑 %s — %s",
                  outExitReason,
                  cfg.addsOnly ? "closing pyramid adds only, keeping base runner"
                               : StringFormat("closing basket | Re-entry armed above peak %.2f", peakPx));
      return true;
     }

   // 2. Wide Banker Pyramid TP Harvest (+1.75/+1.50 ATR) & independent +0.50 ATR Breakeven Lock.
   static void CheckPyramidHarvestAtHalfAtr(CTrade &trade, CTradeEventSink *sink, long magic,
                                            bool isBuy, double currentPx, double atr_value, double totalAdv,
                                            ulong oldestTk, double oldestOpenPx, bool &bankerDone,
                                            string bankerHarvestedKey, string breakevenLockedKey, string ratchetStepKey,
                                            string add1TkKey, string add2TkKey, string entryModeStr,
                                            bool closeAdds = true, bool lockBreakeven = true,
                                            double harvestAtr = 1.75)
     {
      if((!closeAdds && !lockBreakeven) || atr_value <= 0.0)
         return;

      // 2a. Optional +0.85 ATR Breakeven lock for base 0.03 leg (Chop/Defense mode;
      //     raised from 0.50 ATR so normal single-candle M15 wicks don't scratch trends)
      bool beDone = (GlobalVariableGet(breakevenLockedKey) >= 0.5);
      if(lockBreakeven && !beDone && totalAdv >= 0.85 * atr_value && PositionSelectByTicket(oldestTk))
        {
         double bePrice = isBuy ? oldestOpenPx + 2 * _Point : oldestOpenPx - 2 * _Point;
         bePrice = NormalizeDouble(bePrice, _Digits);
         double curSl = PositionGetDouble(POSITION_SL);
         bool shouldMove = isBuy ? (curSl < bePrice) : (curSl <= 0.0 || curSl > bePrice);
         if(shouldMove)
            trade.PositionModify(oldestTk, bePrice, 0.0);
         GlobalVariableSet(breakevenLockedKey, 1.0);
         PrintFormat("TradeManager: [Module 4: ExitRide] 🔒 +0.85 ATR Breakeven locked on base 0.03 leg #%I64u at %.2f",
                     oldestTk, bePrice);
        }

      // 2b. Wide Banker Pyramid TP Harvest (+1.75 ATR for 2-add / +1.50 ATR for 1-add)
      double targetAtr = (harvestAtr > 0.0) ? harvestAtr : 1.75;
      if(!closeAdds || bankerDone || totalAdv < targetAtr * atr_value)
         return;

      int bankedAdds = 0;
      double bankedVol = 0.0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk > 0 && tk != oldestTk &&
            PositionGetInteger(POSITION_MAGIC) == magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
           {
            double v = PositionGetDouble(POSITION_VOLUME);
            double legPl = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
            if(trade.PositionClose(tk))
              {
               long dealTk = (long)trade.ResultDeal();
               bankedAdds++;
               bankedVol += v;
               if(sink != NULL)
                  sink.OnTradeEvent("close", isBuy ? "BUY" : "SELL", v, currentPx, 0.0,
                                    StringFormat("%.2f ATR banker pyramid TP", targetAtr), dealTk, legPl, 0.0,
                                    false, entryModeStr);
              }
           }
        }
      GlobalVariableSet(add1TkKey, 0);
      GlobalVariableSet(add2TkKey, 0);
      GlobalVariableSet(bankerHarvestedKey, 1.0);
      GlobalVariableSet(ratchetStepKey, targetAtr);
      bankerDone = true;

      if(bankedAdds > 0)
         PrintFormat("TradeManager: [Module 4: ExitRide] 💰 %.2f ATR WIDE BANKER HARVESTED! Closed %d pyramid adds (%.2f lots banked), 0.03 runner #%I64u riding wave",
                     targetAtr, bankedAdds, bankedVol, oldestTk);
     }

   // 3. Trend-Ride Trailing Stop (1.0 ATR tight or 1.5 ATR wide; tick-level or bar-close-only).
   static void UpdateTrendRideTrailingStop(CTrade &trade, long magic,
                                           bool isBuy, double currentPx, double oldestOpenPx,
                                           double atr_value, string peakKey,
                                           bool barCloseOnly = false, bool wide15Atr = false,
                                           string lastTrailBarKey = "")
     {
      if(atr_value <= 0.0) return;

      double trailMult = wide15Atr ? 1.5 : 1.0;
      double evalPx    = currentPx;
      if(barCloseOnly)
        {
         datetime bar1Time = iTime(_Symbol, _Period, 1);
         if(bar1Time <= 0) return;
         if(lastTrailBarKey != "" && (datetime)(long)GlobalVariableGet(lastTrailBarKey) == bar1Time)
            return;
         evalPx = iClose(_Symbol, _Period, 1);
         if(evalPx <= 0.0) return;
         if(lastTrailBarKey != "")
            GlobalVariableSet(lastTrailBarKey, (double)bar1Time);
        }

      double peakPx = GlobalVariableGet(peakKey);
      if(peakPx <= 0.0)
        {
         peakPx = evalPx;
         GlobalVariableSet(peakKey, peakPx);
        }
      else if(isBuy && evalPx > peakPx)
        {
         peakPx = evalPx;
         GlobalVariableSet(peakKey, peakPx);
        }
      else if(!isBuy && evalPx < peakPx)
        {
         peakPx = evalPx;
         GlobalVariableSet(peakKey, peakPx);
        }

      double peakAdv = isBuy ? (peakPx - oldestOpenPx) : (oldestOpenPx - peakPx);
      if(peakAdv >= trailMult * atr_value)
        {
         double trailSl = isBuy ? (peakPx - trailMult * atr_value) : (peakPx + trailMult * atr_value);
         trailSl = NormalizeDouble(trailSl, _Digits);

         for(int i = PositionsTotal() - 1; i >= 0; i--)
           {
            ulong tk = PositionGetTicket(i);
            if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == magic &&
               PositionGetString(POSITION_SYMBOL) == _Symbol)
              {
               PositionSelectByTicket(tk);
               double curSl = PositionGetDouble(POSITION_SL);
               bool tightens = isBuy ? (trailSl > curSl) : (curSl <= 0.0 || trailSl < curSl);
               if(tightens)
                 {
                  trade.PositionModify(tk, trailSl, 0.0);
                  PrintFormat("TradeManager: [Module 4: ExitRide] 🛡️ %.1f ATR Trailing Stop (%s) ratcheted to %.2f (peak=%.2f, ATR=%.2f) on ticket #%I64u",
                              trailMult, barCloseOnly ? "bar-close" : "tick", trailSl, peakPx, atr_value, tk);
                 }
              }
           }
        }
     }

   // 4. Two-Tier Closed-Bar Wave Retracement Exit (profit-gated, bar[1] close only):
   //    - Tier 1 (ema21_reversal):   peak >= emaArmAtr (3.0) AND bar[1] crosses EMA21 AND retrace >= emaRetAtr (1.0)
   //    - Tier 2 (atr_reversal_cap): peak >= capArmAtr (5.0) AND retrace >= capRetAtr (2.5)
   //    Evaluated strictly once per closed M15 bar to avoid intra-bar wick shakeouts; pairs with Stage 4 same_wave re-entry.
   static bool EvaluateWaveRetracementExit(bool isBuy, double oldestOpenPx, double atr_value,
                                           double ema21Val, double basketProfit,
                                           string barPeakKey, string lastBarKey,
                                           bool useEma21, bool useAtrCap,
                                           double emaArmAtr, double emaRetAtr,
                                           double capArmAtr, double capRetAtr,
                                           string &outReason,
                                           bool   useFibRet = false,
                                           double fibExtAnchorA = 0.0,
                                           double fibExtRefRange = 0.0,
                                           double fibRetracePct = -1.0)
     {
      outReason = "";
      if((!useEma21 && !useAtrCap) || atr_value <= 0.0) return false;

      datetime bar1Time = iTime(_Symbol, _Period, 1);
      if(bar1Time <= 0) return false;
      if(lastBarKey != "" && (datetime)(long)GlobalVariableGet(lastBarKey) == bar1Time)
         return false;

      double bar1Close = iClose(_Symbol, _Period, 1);
      if(bar1Close <= 0.0) return false;
      if(lastBarKey != "")
         GlobalVariableSet(lastBarKey, (double)bar1Time);

      double barPeak = GlobalVariableGet(barPeakKey);
      if(barPeak <= 0.0)
        {
         barPeak = bar1Close;
         GlobalVariableSet(barPeakKey, barPeak);
        }
      else if(isBuy && bar1Close > barPeak)
        {
         barPeak = bar1Close;
         GlobalVariableSet(barPeakKey, barPeak);
        }
      else if(!isBuy && bar1Close < barPeak)
        {
         barPeak = bar1Close;
         GlobalVariableSet(barPeakKey, barPeak);
        }

      double peakAdv = (isBuy ? (barPeak - oldestOpenPx) : (oldestOpenPx - barPeak)) / atr_value;
      double curAdv  = (isBuy ? (bar1Close - oldestOpenPx) : (oldestOpenPx - bar1Close)) / atr_value;
      double retrace = (isBuy ? (barPeak - bar1Close) : (bar1Close - barPeak)) / atr_value;

      // Profit-gated: proven mandatory on 2-year XAUUSD/BTCUSD backtest
      if(curAdv <= 0.0 || basketProfit <= 0.0) return false;

      // Upgrade #3: Fib-driven Wave Retracement Exit (replaces fixed +3.0/+5.0 ATR when Fib is ON)
      if(useFibRet && fibExtRefRange > 0.0 && fibExtAnchorA > 0.0 && fibRetracePct >= 0.0)
        {
         double peakFibExt = (isBuy ? (barPeak - fibExtAnchorA) : (fibExtAnchorA - barPeak)) / fibExtRefRange;
         // Tier 2 (Fib >= 200% parabolic runner giveback >= 38.2%)
         if(useAtrCap && peakFibExt >= 2.00 && fibRetracePct >= 0.382)
           {
            outReason = StringFormat("Fib wave retracement cap (peakFib=%.0f%% >= 200%%, retrace=%.1f%% >= 38.2%%)",
                                     peakFibExt * 100.0, fibRetracePct * 100.0);
            PrintFormat("TradeManager: [Module 4: ExitRide] 🌊 %s — banking Fib wave profit", outReason);
            return true;
           }
         // Tier 1 (Fib >= 127.2% + EMA21 structure break + >= 38.2% Fib pullback)
         bool fibEmaBroken = (ema21Val > 0.0) && (isBuy ? (bar1Close < ema21Val) : (bar1Close > ema21Val));
         if(useEma21 && fibEmaBroken && peakFibExt >= 1.272 && fibRetracePct >= 0.382)
           {
            outReason = StringFormat("Fib EMA21 reversal exit (peakFib=%.0f%% >= 127.2%%, close=%.2f vs EMA21=%.2f, retrace=%.1f%%)",
                                     peakFibExt * 100.0, bar1Close, ema21Val, fibRetracePct * 100.0);
            PrintFormat("TradeManager: [Module 4: ExitRide] 🌊 %s — banking Fib wave profit", outReason);
            return true;
           }
         return false;
        }

      // Tier 2: Parabolic snap-back cap (Fib OFF ATR fallback)
      if(useAtrCap && capArmAtr > 0.0 && capRetAtr > 0.0 &&
         peakAdv >= capArmAtr && retrace >= capRetAtr)
        {
         outReason = StringFormat("wave retracement cap (peak=+%.2f ATR, retrace=%.2f ATR >= %.2f)",
                                  peakAdv, retrace, capRetAtr);
         PrintFormat("TradeManager: [Module 4: ExitRide] 🌊 %s — banking wave profit (same-wave re-entry eligible)", outReason);
         return true;
        }

      // Tier 1: Confirmed bar-close EMA21 structure break
      bool emaBroken = (ema21Val > 0.0) && (isBuy ? (bar1Close < ema21Val) : (bar1Close > ema21Val));
      if(useEma21 && emaBroken && emaArmAtr > 0.0 && emaRetAtr > 0.0 &&
         peakAdv >= emaArmAtr && retrace >= emaRetAtr)
        {
         outReason = StringFormat("wave EMA21 reversal exit (peak=+%.2f ATR, close=%.2f vs EMA21=%.2f, retrace=%.2f ATR)",
                                  peakAdv, bar1Close, ema21Val, retrace);
         PrintFormat("TradeManager: [Module 4: ExitRide] 🌊 %s — banking wave profit (same-wave re-entry eligible)", outReason);
         return true;
        }

      return false;
     }
  };

#endif
