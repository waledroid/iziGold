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
   // 1. S/R Wall Watcher & Quick Reversal Exit (0.30 ATR proximity -> 0.30-0.35 ATR rejection).
   //    Returns true if a rejection exit should fire (adds-only or full basket per caller).
   //    For non-H4 (H1) walls in full-basket mode, requires >= h1MinProfitAtr (0.75 ATR) peak
   //    profit travel from oldestOpenPx (and curAdv > 0) so early intraday H1 noise never closes
   //    the base runner at breakeven before the trade has had room to expand.
   static bool EvaluateSrWallWatcherExit(CSrZoneSet *srZones, string srTiers,
                                         bool isBuy, double currentPx, double atr_value, double basketProfit,
                                         string srWatcherArmedKey, string srWatcherPeakKey, string srWatcherFarKey,
                                         string srExitPriceKey, string srReentryArmedKey, string srReentryDirKey,
                                         string &outExitReason,
                                         bool h4Only = false, bool addsOnly = false,
                                         double oldestOpenPx = 0.0, double h1MinProfitAtr = 0.75,
                                         double h1MinProfitPrice = 0.0)
     {
      outExitReason = "";
      if(srZones == NULL || atr_value <= 0.0) return false;

      string activeTiers = h4Only ? "H4" : srTiers;
      ENUM_SIGNAL pdir = isBuy ? SIGNAL_BUY : SIGNAL_SELL;
      string wallTier = "";
      double wallEdge = 0.0, farEdge = 0.0;
      int srVerdict = srZones.VerdictWithEdge(pdir, currentPx, 0.30 * atr_value, activeTiers, wallTier, wallEdge, farEdge);

      // Arm or update watcher when price approaches within 0.30 ATR or enters wall
      if(srVerdict == 0)
        {
         double armed = GlobalVariableGet(srWatcherArmedKey);
         if(armed < 0.5)
           {
            GlobalVariableSet(srWatcherArmedKey, EncodeWallTier(wallTier));
            GlobalVariableSet(srWatcherPeakKey, currentPx);
            GlobalVariableSet(srWatcherFarKey, farEdge);
            PrintFormat("TradeManager: [Module 4: ExitRide] 👁️ S/R Watcher ARMED at %s wall (edge=%.2f, price=%.2f within 0.30 ATR, scope=%s)",
                        wallTier, wallEdge, currentPx, addsOnly ? "adds-only" : "full-basket");
           }
         else
           {
            double peakPx = GlobalVariableGet(srWatcherPeakKey);
            if(isBuy && currentPx > peakPx)
               GlobalVariableSet(srWatcherPeakKey, currentPx);
            else if(!isBuy && (peakPx <= 0.0 || currentPx < peakPx))
               GlobalVariableSet(srWatcherPeakKey, currentPx);
           }
        }

      // Disarm watcher if clean breakout occurs (cleared far edge beyond 0.30 ATR radius)
      double armedCode = GlobalVariableGet(srWatcherArmedKey);
      if(armedCode >= 0.5)
        {
         double far = GlobalVariableGet(srWatcherFarKey);
         if(far > 0.0)
           {
            bool broken = isBuy ? (currentPx > far + 0.30 * atr_value) : (currentPx < far - 0.30 * atr_value);
            if(broken)
              {
               string armedTier = (wallTier != "") ? wallTier : DecodeWallTier(armedCode);
               GlobalVariableSet(srWatcherArmedKey, 0);
               armedCode = 0.0;
               PrintFormat("TradeManager: [Module 4: ExitRide] 🚀 Clean breakout past %s wall! Price %.2f cleared far edge %.2f + 0.30 ATR — Watcher disarmed",
                           armedTier, currentPx, far);
              }
           }
        }

      // Quick reversal exit check
      if(armedCode >= 0.5)
        {
         double peakPx = GlobalVariableGet(srWatcherPeakKey);
         if(peakPx > 0.0)
           {
            double retrace = isBuy ? (peakPx - currentPx) : (currentPx - peakPx);
            double curO = iOpen(_Symbol, _Period, 0);
            double curC = iClose(_Symbol, _Period, 0);
            bool rejectingCandle = isBuy ? (curC < curO) : (curC > curO);

            bool triggerReversal = (retrace >= 0.35 * atr_value) ||
                                   (rejectingCandle && retrace >= 0.30 * atr_value);

            string exitTier = (wallTier != "") ? wallTier : DecodeWallTier(armedCode);
            bool isH4Wall = (exitTier == "H4");
            bool profitGateOk = (basketProfit > 0.0);
            if(!isH4Wall && !addsOnly && (h1MinProfitPrice > 0.0 || h1MinProfitAtr > 0.0) && oldestOpenPx > 0.0)
              {
               double peakAdv = isBuy ? (peakPx - oldestOpenPx) : (oldestOpenPx - peakPx);
               double curAdv  = isBuy ? (currentPx - oldestOpenPx) : (oldestOpenPx - currentPx);
               double reqH1Px = (h1MinProfitPrice > 0.0) ? h1MinProfitPrice : (h1MinProfitAtr * atr_value);
               profitGateOk = profitGateOk && (peakAdv >= reqH1Px) && (curAdv > 0.0);
              }

            if(triggerReversal && profitGateOk)
              {
               GlobalVariableSet(srWatcherArmedKey, 0);
               if(!addsOnly)
                 {
                  // Arm Breakout Re-Entry at peakPx (the actual wall peak that rejected price, not the lower retraced exit)
                  double rearmPx = (peakPx > 0.0) ? peakPx : currentPx;
                  GlobalVariableSet(srExitPriceKey, rearmPx);
                  GlobalVariableSet(srReentryArmedKey, 1.0);
                  GlobalVariableSet(srReentryDirKey, (double)pdir);
                 }

               outExitReason = StringFormat("S/R wall (%s) reversal exit (%s): retraced %.2f ATR from peak %.2f",
                                            exitTier, addsOnly ? "adds-only" : "full", retrace / atr_value, peakPx);
               PrintFormat("TradeManager: [Module 4: ExitRide] 🛑 %s — %s",
                           outExitReason,
                           addsOnly ? "closing pyramid adds only, keeping 0.03 base runner"
                                    : StringFormat("closing basket | Re-entry armed above peak %.2f", peakPx));
               return true;
              }
           }
        }
      return false;
     }

   // 1b. Extended-Wave M15 S/R Wall Exit (full basket + arms Stage 4 breakout re-entry):
   //     - Arms ONLY when price enters within 0.30 ATR of an opposing M15 S/R wall (not already
   //       cleanly past farEdge) AND EITHER:
   //         (a) Current-wave travel from actual wave start (originPrice) >= minWaveTravelAtr
   //             (default 2.00 ATR, live-configurable via config/strategy.json) AND the open
   //             trade itself has at least +0.75 ATR profit cushion (basketProfit > 0), OR
   //         (b) Fallback when waveOriginPx is unavailable: entry-to-wall advance >= minAdvAtr (2.50 ATR).
   //     - NEVER exits on first touch: tracks peakPx while pushing into/through the M15 wall.
   //     - Clean breakout past farEdge + 0.30 ATR disarms watcher so real breakouts keep riding.
   //     - Exits ONLY when price retraces back off peakPx (>= 0.35 ATR, or >= 0.30 ATR on a
   //       rejecting candle) while basketProfit > 0 — closes full basket & arms Stage 4 re-entry.
   static bool EvaluateM15ExtendedWallExit(CSrZoneSet *srZones,
                                           bool isBuy, double currentPx, double oldestOpenPx,
                                           double atr_value, double basketProfit,
                                           string m15ArmedKey, string m15PeakKey, string m15FarKey,
                                           string srExitPriceKey, string srReentryArmedKey, string srReentryDirKey,
                                           string &outExitReason,
                                           double minAdvAtr = 2.50,
                                           double waveOriginPx = 0.0,
                                           double minWaveTravelAtr = 2.00,
                                           double minEntryAdvAtr = 0.75,
                                           double retraceAtr = 0.35,
                                           double retraceRejectAtr = 0.30,
                                           bool   useFibArm = false,
                                           double fibExtPct = -1.0,
                                           double minFibExtPct = 1.00,
                                           double minProfitPrice = 0.0,
                                           double fibRetracePct = -1.0,
                                           double minFibRetrace = 0.0,
                                           string fibConfTag = "")
     {
      outExitReason = "";
      if(srZones == NULL || atr_value <= 0.0 || oldestOpenPx <= 0.0) return false;
      double reqAtr          = (minAdvAtr > 0.0) ? minAdvAtr : 2.50;
      double reqWaveAtr      = (minWaveTravelAtr > 0.0) ? minWaveTravelAtr : 2.00;
      double reqEntryAtr     = (minEntryAdvAtr > 0.0) ? minEntryAdvAtr : 0.75;
      double reqRetrace      = (retraceAtr > 0.0) ? retraceAtr : 0.35;
      double reqRetraceRej   = (retraceRejectAtr > 0.0) ? retraceRejectAtr : 0.30;

      ENUM_SIGNAL pdir = isBuy ? SIGNAL_BUY : SIGNAL_SELL;
      string wallTier = "";
      double wallEdge = 0.0, farEdge = 0.0;
      int srVerdict = srZones.VerdictWithEdge(pdir, currentPx, 0.30 * atr_value, "M15", wallTier, wallEdge, farEdge);

      double totalAdv     = isBuy ? (currentPx - oldestOpenPx) : (oldestOpenPx - currentPx);
      double waveTotalAdv = (waveOriginPx > 0.0)
                            ? (isBuy ? (currentPx - waveOriginPx) : (waveOriginPx - currentPx))
                            : 0.0;
      double armed        = GlobalVariableGet(m15ArmedKey);

      // Arm when entering 0.30 ATR of an opposing M15 wall once the ACTUAL current wave has
      // traveled >= minWaveTravelAtr (2.0 ATR) from originPrice AND entry advance >= 0.75 ATR.
      if(srVerdict == 0)
        {
         if(armed < 0.5)
           {
            bool alreadyPastFar = (farEdge > 0.0) &&
                                  (isBuy ? (currentPx > farEdge + 0.15 * atr_value)
                                         : (currentPx < farEdge - 0.15 * atr_value));
            double zoneTrigger    = isBuy ? (wallEdge - 0.30 * atr_value) : (wallEdge + 0.30 * atr_value);
            double distBeforeZone = isBuy ? (zoneTrigger - oldestOpenPx)  : (oldestOpenPx - zoneTrigger);
            bool   entryArmedOk   = (!alreadyPastFar &&
                                     distBeforeZone >= reqAtr * atr_value && totalAdv >= reqAtr * atr_value);

            double waveWallDist   = (waveOriginPx > 0.0)
                                    ? (isBuy ? (wallEdge - waveOriginPx) : (waveOriginPx - wallEdge))
                                    : 0.0;
            bool   waveArmedOk    = (!alreadyPastFar && waveOriginPx > 0.0 && basketProfit > 0.0 &&
                                     totalAdv >= reqEntryAtr * atr_value &&
                                     waveWallDist >= reqWaveAtr * atr_value &&
                                     waveTotalAdv >= reqWaveAtr * atr_value);

            bool   fibProfitOk    = (minProfitPrice > 0.0) ? (totalAdv >= minProfitPrice)
                                                           : (totalAdv >= reqEntryAtr * atr_value);
            bool   fibArmedOk     = (useFibArm && !alreadyPastFar && basketProfit > 0.0 &&
                                     fibExtPct >= minFibExtPct && fibProfitOk);

            bool   shouldArm      = useFibArm ? fibArmedOk : (waveArmedOk || entryArmedOk);
            if(shouldArm)
              {
               GlobalVariableSet(m15ArmedKey, 1.0);
               GlobalVariableSet(m15PeakKey, currentPx);
               GlobalVariableSet(m15FarKey, farEdge);
               armed = 1.0;
               if(useFibArm)
                  PrintFormat("TradeManager: [Module 4: ExitRide] 👁️ M15 Fib Wall Watcher ARMED (Fib ext=%.1f%% >= %.1f%%, adv=+%.2f ATR%s | edge=%.2f, px=%.2f)",
                              fibExtPct * 100.0, minFibExtPct * 100.0, totalAdv / atr_value,
                              (fibConfTag != "" ? " [M15xFib " + fibConfTag + "]" : ""), wallEdge, currentPx);
               else if(waveArmedOk)
                  PrintFormat("TradeManager: [Module 4: ExitRide] 👁️ M15 Wave Wall Watcher ARMED (wave=+%.2f ATR >= %.2f from wave start %.2f, entry=+%.2f ATR >= %.2f | edge=%.2f, px=%.2f)",
                              waveTotalAdv / atr_value, reqWaveAtr, waveOriginPx, totalAdv / atr_value, reqEntryAtr, wallEdge, currentPx);
               else
                  PrintFormat("TradeManager: [Module 4: ExitRide] 👁️ M15 Extended Watcher ARMED (adv=+%.2f ATR, distToWallZone=%.2f ATR >= %.2f | edge=%.2f, px=%.2f)",
                              totalAdv / atr_value, distBeforeZone / atr_value, reqAtr, wallEdge, currentPx);
              }
           }
         else
           {
            double peakPx = GlobalVariableGet(m15PeakKey);
            if(isBuy && currentPx > peakPx)
               GlobalVariableSet(m15PeakKey, currentPx);
            else if(!isBuy && (peakPx <= 0.0 || currentPx < peakPx))
               GlobalVariableSet(m15PeakKey, currentPx);
           }
        }

      // If armed and price continues advancing past wall edge, keep peakPx fresh
      if(armed >= 0.5)
        {
         double peakPx = GlobalVariableGet(m15PeakKey);
         if(isBuy && currentPx > peakPx)
            GlobalVariableSet(m15PeakKey, currentPx);
         else if(!isBuy && (peakPx <= 0.0 || currentPx < peakPx))
            GlobalVariableSet(m15PeakKey, currentPx);

         // Disarm on clean breakout past farEdge + 0.30 ATR
         double far = GlobalVariableGet(m15FarKey);
         if(far > 0.0)
           {
            bool broken = isBuy ? (currentPx > far + 0.30 * atr_value) : (currentPx < far - 0.30 * atr_value);
            if(broken)
              {
               GlobalVariableSet(m15ArmedKey, 0.0);
               armed = 0.0;
               PrintFormat("TradeManager: [Module 4: ExitRide] 🚀 Clean breakout past M15 wall! Price %.2f cleared far edge %.2f + 0.30 ATR — M15 Watcher disarmed",
                           currentPx, far);
              }
           }
        }

      // Retrace-back rejection trigger (ONLY after arming inside 0.30 ATR of the M15 wall)
      if(armed >= 0.5)
        {
         double peakPx = GlobalVariableGet(m15PeakKey);
         if(peakPx > 0.0)
           {
            double retrace = isBuy ? (peakPx - currentPx) : (currentPx - peakPx);
            double curO = iOpen(_Symbol, _Period, 0);
            double curC = iClose(_Symbol, _Period, 0);
            bool rejectingCandle = isBuy ? (curC < curO) : (curC > curO);

            bool fibRetTrigger = (useFibArm && minFibRetrace > 0.0 && fibRetracePct >= minFibRetrace);
            bool triggerReversal = (retrace >= reqRetrace * atr_value) ||
                                   (rejectingCandle && retrace >= reqRetraceRej * atr_value) ||
                                   fibRetTrigger;

            if(triggerReversal && basketProfit > 0.0)
              {
               GlobalVariableSet(m15ArmedKey, 0.0);
               // Arm Breakout Re-Entry at peakPx (must break past the rejecting peak, never re-enter under it)
               double rearmPx = (peakPx > 0.0) ? peakPx : currentPx;
               GlobalVariableSet(srExitPriceKey, rearmPx);
               GlobalVariableSet(srReentryArmedKey, 1.0);
               GlobalVariableSet(srReentryDirKey, (double)pdir);

               if(useFibArm)
                  outExitReason = StringFormat("M15 S/R wall rejection (Fib %.0f%%%s, entry +%.2f ATR, retraced %.2f ATR from peak %.2f)",
                                               fibExtPct * 100.0,
                                               (fibConfTag != "" ? " x " + fibConfTag : ""),
                                               totalAdv / atr_value, retrace / atr_value, peakPx);
               else if(waveOriginPx > 0.0)
                  outExitReason = StringFormat("M15 S/R wall rejection (wave +%.2f ATR, entry +%.2f ATR, retraced %.2f ATR from peak %.2f)",
                                               waveTotalAdv / atr_value, totalAdv / atr_value, retrace / atr_value, peakPx);
               else
                  outExitReason = StringFormat("M15 S/R wall rejection (extended +%.2f ATR, retraced %.2f ATR from peak %.2f)",
                                               totalAdv / atr_value, retrace / atr_value, peakPx);
               PrintFormat("TradeManager: [Module 4: ExitRide] 🛑 %s — closing full basket | Breakout re-entry armed above peak %.2f",
                           outExitReason, rearmPx);
               return true;
              }
           }
        }
      return false;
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
