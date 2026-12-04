// PyramidModule.mqh — Strategy Module 3 of 4:
// EMA55 Pyramid Engine (0 -> 0.50 ATR) & Tick-Monitored Internal SL Ladder:
//   - Base 0.03 leg uses its strong 1.0 ATR hard broker SL
//   - Add #1 (0.10 lots at +0.17 ATR) uses Initial 0.03 entry (E0) as its internal SL
//   - Add #2 (0.10 lots at +0.33 ATR) uses Add #1 entry (E1) as its internal SL
#ifndef XAU_MODULE_PYRAMID_MQH
#define XAU_MODULE_PYRAMID_MQH

#include <Trade/Trade.mqh>
#include <XauAssistant/Strategy.mqh>
#include <XauAssistant/UiApi.mqh>
#include <XauAssistant/SrZones.mqh>

class CPyramidModule
  {
public:
   // 1. Tick-level Internal Stop Loss enforcement for Pyramid Add #2 (at E1) and Add #1 (at E0).
   static void EnforceInternalStops(CTrade &trade, CTradeEventSink *sink, long magic,
                                    bool isBuy, double currentPx, ulong oldestTk, double oldestOpenPx,
                                    string add1TkKey, string add1PxKey, string add2TkKey,
                                    string entryModeStr)
     {
      // Check Add #2 internal SL (Add #1 entry E1)
      ulong add2Tk = (ulong)(long)GlobalVariableGet(add2TkKey);
      if(add2Tk > 0 && add2Tk != oldestTk)
        {
         if(!PositionSelectByTicket(add2Tk) ||
            PositionGetInteger(POSITION_MAGIC) != magic ||
            PositionGetString(POSITION_SYMBOL) != _Symbol)
           {
            GlobalVariableSet(add2TkKey, 0);
           }
         else
           {
            double e1 = GlobalVariableGet(add1PxKey);
            if(e1 <= 0.0) e1 = oldestOpenPx;
            bool hitAdd2Sl = isBuy ? (currentPx <= e1) : (currentPx >= e1);
            if(hitAdd2Sl)
              {
               double v2 = PositionGetDouble(POSITION_VOLUME);
               double p2 = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
               if(trade.PositionClose(add2Tk))
                 {
                  long dealTk2 = (long)trade.ResultDeal();
                  GlobalVariableSet(add2TkKey, 0);
                  PrintFormat("TradeManager: [Module 3: Pyramid] 🛡️ Internal SL hit for Pyramid Add #2 (#%I64u, %.2f lots) at %.2f (Add #1 entry E1=%.2f) — closed Add #2",
                              add2Tk, v2, currentPx, e1);
                  if(sink != NULL)
                     sink.OnTradeEvent("close", isBuy ? "BUY" : "SELL", v2, currentPx, 0.0,
                                       "internal SL (add1 entry)", dealTk2, p2, 0.0,
                                       false, entryModeStr);
                 }
              }
           }
        }

      // Check Add #1 internal SL (Initial 0.03 entry E0 = oldestOpenPx)
      ulong add1Tk = (ulong)(long)GlobalVariableGet(add1TkKey);
      if(add1Tk > 0 && add1Tk != oldestTk)
        {
         if(!PositionSelectByTicket(add1Tk) ||
            PositionGetInteger(POSITION_MAGIC) != magic ||
            PositionGetString(POSITION_SYMBOL) != _Symbol)
           {
            GlobalVariableSet(add1TkKey, 0);
           }
         else
           {
            bool hitAdd1Sl = isBuy ? (currentPx <= oldestOpenPx) : (currentPx >= oldestOpenPx);
            if(hitAdd1Sl)
              {
               double v1 = PositionGetDouble(POSITION_VOLUME);
               double p1 = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
               if(trade.PositionClose(add1Tk))
                 {
                  long dealTk1 = (long)trade.ResultDeal();
                  GlobalVariableSet(add1TkKey, 0);
                  PrintFormat("TradeManager: [Module 3: Pyramid] 🛡️ Internal SL hit for Pyramid Add #1 (#%I64u, %.2f lots) at %.2f (Initial entry E0=%.2f) — closed Add #1",
                              add1Tk, v1, currentPx, oldestOpenPx);
                  if(sink != NULL)
                     sink.OnTradeEvent("close", isBuy ? "BUY" : "SELL", v1, currentPx, 0.0,
                                       "internal SL (base entry)", dealTk1, p1, 0.0,
                                       false, entryModeStr);
                 }
              }
           }
        }
     }

   static double ClampLotsToFreeMargin(ENUM_ORDER_TYPE orderType, double reqLots, double px, double maxFreeFrac = 0.85)
     {
      if(reqLots <= 0.0 || px <= 0.0) return 0.0;
      double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      double minLot     = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      double lotStep    = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
      if(minLot <= 0.0)  minLot  = 0.01;
      if(lotStep <= 0.0) lotStep = 0.01;
      double reqMargin = 0.0;
      if(!OrderCalcMargin(orderType, _Symbol, reqLots, px, reqMargin) || reqMargin <= 0.0)
         return reqLots; // fail-open if broker does not report margin
      double budget = freeMargin * maxFreeFrac;
      if(reqMargin <= budget)
         return reqLots;
      if(budget <= 0.0)
         return 0.0;
      double marginPerLot = reqMargin / reqLots;
      double maxLots = MathFloor((budget / marginPerLot) / lotStep) * lotStep;
      maxLots = NormalizeDouble(maxLots, 2);
      if(maxLots < minLot)
         return 0.0;
      return MathMin(reqLots, maxLots);
     }

   // 2. Wide Banker EMA55-gated pyramid additions:
   //    - Add #1 (0.05 lots at +0.50 ATR) -> internal SL = E0 (0.50 ATR breathing room)
   //    - Add #2 (0.10 lots at +1.00 ATR) -> internal SL = E1 (0.50 ATR breathing room)
   //    - Harvested at +1.75 ATR (2-add) or +1.50 ATR (1-add) for positive R:R
   static void EvaluatePyramidAdds(CTrade &trade, CTradeEventSink *sink,
                                   bool isBuy, double currentPx, double atr_value, double totalAdv,
                                   double oldestOpenPx, double oldestSl,
                                   bool bankerDone, bool emaConfirmed,
                                   CSrZoneSet *srZones, double srPyramidRoomAtr, string srTiers,
                                   double add1Lots,
                                   string add1TkKey, string add1PxKey, string add1FiredKey,
                                   string add2TkKey, string add2PxKey, string add2FiredKey,
                                   string lastEntryPxKey, double &lastEntryPrice,
                                   bool allowAdd1 = true, bool allowAdd2 = true,
                                   bool requireEma55Gate = true, bool useSrGuard = true,
                                   double harvestAtr = 1.75,
                                   double add2Lots = 0.0)
     {
      double capAtr = (harvestAtr > 0.0) ? harvestAtr : (allowAdd2 ? 1.75 : 1.50);
      if(bankerDone || (requireEma55Gate && !emaConfirmed) || atr_value <= 0.0 || totalAdv >= capAtr * atr_value)
         return;

      bool add1Fired = (GlobalVariableGet(add1FiredKey) >= 0.5);
      bool add2Fired = (GlobalVariableGet(add2FiredKey) >= 0.5);
      int  wantSlot  = 0;
      double triggerAtr = 0.0;
      double internalSl = 0.0;

      if(allowAdd1 && !add1Fired && totalAdv >= 0.50 * atr_value)
        {
         wantSlot   = 1;
         triggerAtr = 0.50;
         internalSl = oldestOpenPx;
        }
      else if(allowAdd2 && add1Fired && !add2Fired && (ulong)(long)GlobalVariableGet(add1TkKey) > 0 &&
              totalAdv >= 1.00 * atr_value)
        {
         double e1 = GlobalVariableGet(add1PxKey);
         bool pastAdd1 = (e1 > 0.0) && (isBuy ? (currentPx > e1) : (currentPx < e1));
         if(pastAdd1)
           {
            wantSlot   = 2;
            triggerAtr = 1.00;
            internalSl = e1;
           }
        }

      if(wantSlot <= 0) return;

      double slotLots = (wantSlot == 2 && add2Lots > 0.0) ? add2Lots : add1Lots;
      if(slotLots <= 0.0) return;

      // S/R Wall Impact Guard (H4 major walls only within 0.50 ATR — protects 0.05/0.10 adds without choking H1/M15 momentum)
      if(useSrGuard && srZones != NULL && atr_value > 0.0 && StringFind(srTiers, "H4") >= 0)
        {
         string wallTier = "";
         ENUM_SIGNAL pdir = isBuy ? SIGNAL_BUY : SIGNAL_SELL;
         double roomPts = (srPyramidRoomAtr > 0.0 ? srPyramidRoomAtr : 0.50) * atr_value;
         if(srZones.Verdict(pdir, currentPx, roomPts, "H4", wallTier) == 0)
           {
            PrintFormat("TradeManager: [Module 3: Pyramid] Pyramid Add #%d BLOCKED upon opposing %s wall within %.2f ATR",
                        wantSlot, wallTier, srPyramidRoomAtr);
            return;
           }
        }

      // Broker catastrophic SL at the same 1.0 ATR floor as the base leg
      double brokerSl = (oldestSl > 0.0) ? oldestSl
                                         : NormalizeDouble(isBuy ? (oldestOpenPx - 1.0 * atr_value)
                                                                 : (oldestOpenPx + 1.0 * atr_value), _Digits);
      double askOrBid = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      ENUM_ORDER_TYPE oType = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      double origLots = slotLots;
      slotLots = ClampLotsToFreeMargin(oType, slotLots, (askOrBid > 0.0 ? askOrBid : currentPx), 0.85);
      if(slotLots <= 0.0)
        {
         static datetime s_lastMarginLog = 0;
         if(TimeCurrent() - s_lastMarginLog >= 60)
           {
            s_lastMarginLog = TimeCurrent();
            PrintFormat("TradeManager: [Module 3: Pyramid] Pyramid Add #%d (%.2f lots) skipped — insufficient free margin ($%.2f)",
                        wantSlot, origLots, AccountInfoDouble(ACCOUNT_MARGIN_FREE));
           }
         return;
        }
      if(slotLots < origLots - 0.0001)
         PrintFormat("TradeManager: [Module 3: Pyramid] Pyramid Add #%d clamped %.2f -> %.2f lots (85%% free margin guard, free=$%.2f)",
                     wantSlot, origLots, slotLots, AccountInfoDouble(ACCOUNT_MARGIN_FREE));

      bool addOk = isBuy ? trade.Buy(slotLots, _Symbol, 0, brokerSl, 0.0)
                         : trade.Sell(slotLots, _Symbol, 0, brokerSl, 0.0);
      if(addOk)
        {
         ulong newTk = trade.ResultOrder();
         double fillPx = trade.ResultPrice();
         if(fillPx <= 0.0) fillPx = (askOrBid > 0.0 ? askOrBid : currentPx);
         lastEntryPrice = fillPx;
         GlobalVariableSet(lastEntryPxKey, fillPx);
         if(wantSlot == 1)
           {
            GlobalVariableSet(add1TkKey, (double)newTk);
            GlobalVariableSet(add1PxKey, fillPx);
            GlobalVariableSet(add1FiredKey, 1.0);
           }
         else
           {
            GlobalVariableSet(add2TkKey, (double)newTk);
            GlobalVariableSet(add2PxKey, fillPx);
            GlobalVariableSet(add2FiredKey, 1.0);
           }
         PrintFormat("TradeManager: [Module 3: Pyramid] 🧱 Pyramid Add #%d (%.2f lots) opened at %.2f (adv=%.2f ATR >= %.2f ATR) | Internal SL=%.2f | EMA55 confirmed",
                     wantSlot, slotLots, fillPx, totalAdv / atr_value, triggerAtr, internalSl);
         if(sink != NULL)
           {
            sink.OnTradeEvent("add", isBuy ? "BUY" : "SELL", slotLots, fillPx, internalSl,
                              StringFormat("pyramid add #%d", wantSlot),
                              (long)newTk, 0.0, 0.0, true, "fixed");
           }
        }
     }
  };

#endif
