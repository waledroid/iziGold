// ExitRideModule.mqh — Strategy Module 4 of 4:
// +0.50 ATR Pyramid TP Harvest, 0.03 Trend Ride 1.0 ATR Trailing Stop & S/R Wall Rejection Exit:
//   1. +0.50 ATR Pyramid TP Harvest: closes all 0.10 pyramid adds & locks 0.03 runner at Breakeven
//   2. 1.0 ATR Trailing Stop: trails the retained 0.03 leg 1.0 ATR behind peak price
//   3. S/R Wall Watcher & Reversal Rejection Exit
#ifndef XAU_MODULE_EXIT_RIDE_MQH
#define XAU_MODULE_EXIT_RIDE_MQH

#include <Trade/Trade.mqh>
#include <XauAssistant/Strategy.mqh>
#include <XauAssistant/UiApi.mqh>
#include <XauAssistant/SrZones.mqh>

class CExitRideModule
  {
public:
   // 1. S/R Wall Watcher & Quick Reversal Exit (0.30 ATR proximity -> 0.30-0.35 ATR rejection).
   //    Returns true if a rejection exit should fire (adds-only or full basket per caller).
   static bool EvaluateSrWallWatcherExit(CSrZoneSet *srZones, string srTiers,
                                         bool isBuy, double currentPx, double atr_value, double basketProfit,
                                         string srWatcherArmedKey, string srWatcherPeakKey, string srWatcherFarKey,
                                         string srExitPriceKey, string srReentryArmedKey, string srReentryDirKey,
                                         string &outExitReason,
                                         bool h4Only = false, bool addsOnly = false)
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
            GlobalVariableSet(srWatcherArmedKey, 1.0);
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
      if(GlobalVariableGet(srWatcherArmedKey) >= 0.5)
        {
         double far = GlobalVariableGet(srWatcherFarKey);
         if(far > 0.0)
           {
            bool broken = isBuy ? (currentPx > far + 0.30 * atr_value) : (currentPx < far - 0.30 * atr_value);
            if(broken)
              {
               GlobalVariableSet(srWatcherArmedKey, 0);
               PrintFormat("TradeManager: [Module 4: ExitRide] 🚀 Clean breakout past %s wall! Price %.2f cleared far edge %.2f + 0.30 ATR — Watcher disarmed",
                           wallTier, currentPx, far);
              }
           }
        }

      // Quick reversal exit check
      if(GlobalVariableGet(srWatcherArmedKey) >= 0.5)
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

            if(triggerReversal && basketProfit > 0)
              {
               GlobalVariableSet(srWatcherArmedKey, 0);
               if(!addsOnly)
                 {
                  GlobalVariableSet(srExitPriceKey, currentPx);
                  GlobalVariableSet(srReentryArmedKey, 1.0);
                  GlobalVariableSet(srReentryDirKey, (double)pdir);
                 }

               outExitReason = StringFormat("S/R wall (%s) reversal exit (%s): retraced %.2f ATR from peak %.2f",
                                            wallTier, addsOnly ? "adds-only" : "full", retrace / atr_value, peakPx);
               PrintFormat("TradeManager: [Module 4: ExitRide] 🛑 %s — %s",
                           outExitReason,
                           addsOnly ? "closing pyramid adds only, keeping 0.03 base runner"
                                    : StringFormat("closing basket | Re-entry armed at %.2f", currentPx));
               return true;
              }
           }
        }
      return false;
     }

   // 2. +0.50 ATR Pyramid TP Harvest: Clear all pyramid adds & lock 0.03 runner at Breakeven.
   static void CheckPyramidHarvestAtHalfAtr(CTrade &trade, CTradeEventSink *sink, long magic,
                                            bool isBuy, double currentPx, double atr_value, double totalAdv,
                                            ulong oldestTk, double oldestOpenPx, bool &bankerDone,
                                            string bankerHarvestedKey, string breakevenLockedKey, string ratchetStepKey,
                                            string add1TkKey, string add2TkKey, string entryModeStr,
                                            bool closeAdds = true, bool lockBreakeven = true)
     {
      if((!closeAdds && !lockBreakeven) || bankerDone || atr_value <= 0.0 || totalAdv < 0.50 * atr_value)
         return;

      int bankedAdds = 0;
      double bankedVol = 0.0;
      if(closeAdds)
        {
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
                  bankedAdds++;
                  bankedVol += v;
                  if(sink != NULL)
                     sink.OnTradeEvent("close", isBuy ? "BUY" : "SELL", v, currentPx, 0.0,
                                       "0.5 ATR pyramid TP", (long)tk, legPl, 0.0,
                                       false, entryModeStr);
                 }
              }
           }
         GlobalVariableSet(add1TkKey, 0);
         GlobalVariableSet(add2TkKey, 0);
        }

      // Lock base 0.03 position Stop Loss to Breakeven (+2 points buffer) for trend ride
      if(lockBreakeven && PositionSelectByTicket(oldestTk))
        {
         double bePrice = isBuy ? oldestOpenPx + 2 * _Point : oldestOpenPx - 2 * _Point;
         bePrice = NormalizeDouble(bePrice, _Digits);
         double curSl = PositionGetDouble(POSITION_SL);
         bool shouldMove = isBuy ? (curSl < bePrice) : (curSl <= 0.0 || curSl > bePrice);
         if(shouldMove)
            trade.PositionModify(oldestTk, bePrice, 0.0);
         GlobalVariableSet(breakevenLockedKey, 1.0);
         PrintFormat("TradeManager: [Module 4: ExitRide] 💰 0.50 ATR PYRAMID TP HARVESTED! Closed %d pyramid adds (%.2f lots banked), 0.03 runner #%I64u retained & locked at Breakeven (%.2f)",
                     bankedAdds, bankedVol, oldestTk, bePrice);
        }
      else if(closeAdds)
        {
         PrintFormat("TradeManager: [Module 4: ExitRide] 💰 0.50 ATR PYRAMID TP HARVESTED! Closed %d pyramid adds (%.2f lots banked), base leg SL kept wide (BE disabled)",
                     bankedAdds, bankedVol);
        }

      GlobalVariableSet(bankerHarvestedKey, 1.0);
      GlobalVariableSet(ratchetStepKey, 0.5);
      bankerDone = true;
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
  };

#endif
