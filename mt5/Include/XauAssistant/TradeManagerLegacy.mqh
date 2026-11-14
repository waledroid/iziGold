#ifndef XAU_TRADEMANAGER_MQH
#define XAU_TRADEMANAGER_MQH
#include <Trade/Trade.mqh>
#include <XauAssistant/Strategy.mqh>
#include <XauAssistant/RiskManager.mqh>
#include <XauAssistant/UiApi.mqh>
#include <XauAssistant/SrZones.mqh>

class CTradeManager
  {
private:
   CTrade            m_trade;
   CRiskManager     *m_risk;
   CTradeEventSink  *m_sink;
   long          m_magic;
   bool          m_pyramid;
   // Per-lane add permission (2026-09-07): the EA sets this from the
   // ACTIVE strategy's AllowsAdds() before every Manage() pass, so the M15
   // lane can ride without adds while the M5 lane keeps its ADR adds.
   // Global EnablePyramiding (m_pyramid) still wins when false.
   bool          m_addsAllowed;
   bool          m_isModelA;
   bool          m_isModelB;
   int           m_maxPos;
   double        m_addTriggerAtr, m_firstAddTriggerAtr, m_targetPct, m_stopAtrMult;
   double        m_trailLockPct, m_trailActivateR;
   double        m_lastEntryPrice;
   double        m_ratios[3];
   // Phase 2: 1.5R partial scale-out and stagnation exit parameters
   // Twin Orders (Banker + Runner) architecture
   bool          m_enableTwinOrders;
   double        m_bankerTpRatioR;
   double        m_breakevenTriggerR;
   bool          m_partialScaleOutEnabled;
   double        m_partialScaleOutR;
   double        m_partialScaleOutPct;
   double        m_partialScaleOutR2;
   double        m_partialScaleOutPct2;
   double        m_partialScaleOutR3;
   double        m_partialScaleOutPct3;
   bool          m_stagnationExitEnabled;
   int           m_stagnationBars;
   double        m_stagnationMaxR;
   double        m_stagnationMaxAdx;
   // Phase 3: Pullback limit order entry parameters
   bool          m_pullbackLimitEnabled;
   double        m_pullbackLimitAtr;
   int           m_pullbackExpirationBars;
   // S/R wall awareness for pyramid adds & partial profit taking
   CSrZoneSet   *m_srZones;
   string        m_srTiers;
   double        m_srPyramidRoomAtr;
   bool          m_srPyramidGuard;
   // Fixed sizing state
   bool          m_useFixedLot;
   double        m_fixedLots;
   // Reversal exit & continuation re-entry state
   bool          m_reversalExitEnabled;
   double        m_reversalMinPeakAtr;
   double        m_reversalThresholdAtr;
   bool          m_enableContinuationReentry;
   // S/R wall exit & breakout continuation state
   bool          m_enableSrExit;
   double        m_srExitRoomAtr;
   double        m_srExitMinProfitR;
   string        m_srExitOverride;


   string CycleKey() { return "XAU_CYCLE_BAL_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string PeakKey() { return "XAU_PEAK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   // Sticky per-basket entry mode (0=ADR, 1=FIXED). Written once at basket
   // open (OnSignal), read by Manage() every bar so a mid-trade restart
   // cannot turn a FIXED ride into ADR management or vice versa. Meaningful
   // only while a basket exists — stale after CloseAll until the next open
   // overwrites it, same pattern as CycleKey (never reset on close).
   string BasketModeKey() { return "XAU_BASKET_MODE_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   // 1 = this FIXED basket already sent its one target alert (restart-safe;
   // reset to 0 on every basket open)
   string TpAlertKey()    { return "XAU_TP_ALERTED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   // Phase 2: Per-basket partial scale-out flag and initial risk (R)
   string PartialTakenKey()   { return "XAU_PARTIAL_TAKEN_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string InitialRKey()       { return "XAU_INITIAL_R_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string LastEntryPriceKey() { return "XAU_LAST_ENTRY_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string BreakevenLockedKey() { return "XAU_BE_LOCKED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   // Heavy reversal exit & continuation re-entry keys
   string PeakAdvanceKey()   { return "XAU_PEAK_ADV_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ReentryArmedKey()  { return "XAU_REENTRY_ARMED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ReentryDirKey()    { return "XAU_REENTRY_DIR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ReentryPriceKey()  { return "XAU_REENTRY_PX_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ReentrySrWallKey() { return "XAU_REENTRY_SR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrRakedKey()       { return "XAU_SR_RAKED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }


   // "adr"/"fixed"/"hybrid" string for the CURRENT basket's mode — used to tag trade
   // events (open/add/close) with the mode that basket was actually running
   // under, independent of whatever the runtime switch has moved on to.
   string CurrentEntryModeStr()
     {
      double m = GlobalVariableGet(BasketModeKey());
      if(m > 1.5) return "hybrid";
      if(m > 0.5) return "fixed";
      return "adr";
     }

   // FixedLots is a direct target size (not a risk ceiling that must never
   // be exceeded like CalcLots' output), so round to the nearest step
   // rather than floor, then clamp to the broker's min/max.
   double ClampToVolume(double raw)
     {
      if(raw <= 0) return 0.0; // fail closed: a misconfigured 0.0 must not silently round up to broker min-lot
      double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
      double vmin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      double vmax = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
      double lots = raw;
      if(step > 0) lots = MathRound(lots / step) * step;
      return MathMin(MathMax(lots, vmin), vmax);
     }

   double AdaptiveVolumeCeiling(double equity, string symbol)
     {
      double step = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
      if(step <= 0) step = 0.01;
      if(StringFind(symbol, "BTC") >= 0 || StringFind(symbol, "btc") >= 0)
        {
         if(equity < 500.0) return 0.01;
         double maxBtc = MathMin(MathMax(equity * 0.000015, 0.01), 0.10);
         return MathFloor(maxBtc / step) * step;
        }
      // Gold (XAUUSD)
      if(equity <= 200.0) return 0.01;
      if(equity <= 500.0) return 0.02;
      if(equity <= 2000.0) return 0.05;
      // Pro/Expansion tier ($2,000+): smooth compounding
      double maxGold = MathMin(MathMax(equity * 0.000024, 0.05), 0.15);
      return MathFloor(maxGold / step) * step;
     }

   int AdaptiveMaxPositions(double equity)
     {
      if(equity <= 200.0) return 1;
      if(equity <= 500.0) return 2;
      return m_maxPos;
     }

   int CountOwn()
     {
      int n = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
         if(PositionGetTicket(i) > 0 &&
            PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol) n++;
      return n;
     }

   long OwnType()
     {
      for(int i = PositionsTotal() - 1; i >= 0; i--)
         if(PositionGetTicket(i) > 0 &&
            PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
            return PositionGetInteger(POSITION_TYPE);
      return -1;
     }

   // Price at which the CURRENT basket's total profit reaches the cycle's
   // target$ (m_targetPct of the cycle-start balance). All own positions are
   // same-direction by construction (OnSignal never adds to an opposite
   // basket), so a single signed price delta from the current bid/ask
   // applies uniformly across legs. Returns 0.0 when there is nothing to
   // target (target disabled, no cycle balance, no positions), the target is
   // already met/exceeded, or a tick denominator is unusable.
   double BasketTargetPrice()
     {
      double cycleBal = GlobalVariableGet(CycleKey());
      if(m_targetPct <= 0 || cycleBal <= 0) return 0.0;

      double sumLots = 0;
      long   ptype = -1;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
         if(PositionGetTicket(i) > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
           {
            sumLots += PositionGetDouble(POSITION_VOLUME);
            if(ptype == -1) ptype = PositionGetInteger(POSITION_TYPE);
           }
      if(ptype == -1 || sumLots <= 0) return 0.0;

      double tick_val  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
      double tick_size = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
      if(tick_size <= 0 || tick_val <= 0) return 0.0;
      double perPriceUnit = sumLots * tick_val / tick_size;   // $ profit per $1 price move, whole basket
      if(perPriceUnit <= 0) return 0.0;

      double remaining = cycleBal * m_targetPct / 100.0 - BasketProfit();
      if(remaining <= 0) return 0.0;                          // already at/past target

      double delta = remaining / perPriceUnit;                // unsigned price distance still needed
      double current = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                     : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      return (ptype == POSITION_TYPE_BUY) ? current + delta : current - delta;
     }

   // Ratchet the whole basket's stop as each pyramid add lands. This function
   // runs right AFTER a successful add, so CountOwn() already includes the
   // new leg. Own legs are sorted by ticket ascending (oldest first) into
   // index k = 0..count-1; k (the newest leg's index) equals addCount, the
   // number of positions beyond the original entry.
   //
   //  add1 (addCount == 1): halfway ratchet from the current stop toward the
   //  original entry, instead of snapping straight to breakeven. Instant
   //  breakeven parked the stop right inside normal retracement range, so a
   //  routine pullback would scratch out the old legs and — if it happened
   //  right after an add — leave the freshly added leg unprotected-in-profit
   //  until the next management tick. The halfway ratchet trades a little
   //  retained risk for retracement tolerance (user directive 2026-08-05).
   //
   //  add2+ (addCount >= 2): lagging halfway-entry ladder. The stop moves to
   //  the midpoint of the entries of the two legs BEFORE the newest one
   //  (add2 -> halfway(open, add1); add3 -> halfway(add1, add2); ...) —
   //  deliberately one step behind the newest add. This secures the basket's
   //  veteran legs while still giving the newest add room to breathe, and it
   //  pairs with the shrinking-size cap on adds (see Manage()) that keeps
   //  each new leg the smallest-risk leg in the basket. Replaces the
   //  short-lived lot-weighted-average-entry lock (user directive
   //  2026-08-05).
   //
   // The OLDEST own position (lowest ticket) is treated as the basket of
   // record: its POSITION_PRICE_OPEN is the original entry E, and its
   // current POSITION_SL is the basket stop S — read fresh from the broker
   // (not cached) each call, so this is correct even after an EA/terminal
   // reload. Every own leg (including the just-opened add, which has no SL
   // yet) is then modified to the same new stop N; each leg's TP is left
   // as-is.
   void RatchetBasketStop()
     {
      // Collect every own leg (magic+symbol match), oldest first by ticket.
      ulong  tickets[];
      double entries[];
      double sls[];
      bool   buys[];
      double tps[];
      int    count = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk == 0 || PositionGetInteger(POSITION_MAGIC) != m_magic ||
            PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         count++;
         ArrayResize(tickets, count);
         ArrayResize(entries, count);
         ArrayResize(sls, count);
         ArrayResize(buys, count);
         ArrayResize(tps, count);
         tickets[count - 1] = tk;
         entries[count - 1] = PositionGetDouble(POSITION_PRICE_OPEN);
         sls[count - 1]     = PositionGetDouble(POSITION_SL);
         buys[count - 1]    = PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;
         tps[count - 1]     = PositionGetDouble(POSITION_TP);
        }
      if(count == 0) return;                      // no own positions

      // Insertion sort by ticket ascending (oldest first) — basket sizes are
      // small (bounded by m_maxPos), O(n^2) is plenty and keeps this
      // dependency-free.
      for(int i = 1; i < count; i++)
        {
         ulong tk = tickets[i]; double en = entries[i]; double sl = sls[i];
         bool  bd = buys[i];    double tp = tps[i];
         int j = i - 1;
         while(j >= 0 && tickets[j] > tk)
           {
            tickets[j + 1] = tickets[j]; entries[j + 1] = entries[j];
            sls[j + 1] = sls[j]; buys[j + 1] = buys[j]; tps[j + 1] = tps[j];
            j--;
           }
         tickets[j + 1] = tk; entries[j + 1] = en; sls[j + 1] = sl;
         buys[j + 1] = bd; tps[j + 1] = tp;
        }

      ulong  oldestTicket = tickets[0];
      double E = entries[0];
      double S = sls[0];
      bool   isBuy = buys[0];
      if(S == 0)
        {
         Print("TradeManager: ratchet skipped — oldest leg #", oldestTicket, " has no stop");
         return;                                 // never invent a stop
        }

      int k = count - 1;                          // index (and count) of adds beyond the original
      int addCount = k;
      double N;
      if(addCount <= 1)
        {
         // add1: halfway ratchet toward original entry.
         N = isBuy ? S + (E - S) / 2.0 : S - (S - E) / 2.0;
         // Only move toward entry, never past it and never backward. If the
         // stop is already at/through entry (legacy breakeven-or-better
         // state from before this change), leave it alone.
         bool alreadyAtOrPastEntry = isBuy ? (S >= E) : (S <= E);
         bool advancesTowardEntry  = isBuy ? (N > S && N < E) : (N < S && N > E);
         if(alreadyAtOrPastEntry || !advancesTowardEntry) return;
        }
      else
        {
         // add2+: lagging halfway-entry ladder — midpoint of the two legs
         // BEFORE the newest one.
         N = NormalizeDouble((entries[k - 2] + entries[k - 1]) / 2.0, _Digits);
         // Only tighten, never loosen.
         bool advances = isBuy ? (N > S) : (N < S);
         if(!advances) return;
        }

      for(int i = 0; i < count; i++)
        {
         if(!m_trade.PositionModify(tickets[i], N, tps[i]))
            Print("TradeManager: ratchet move failed #", tickets[i],
                  " sl ", DoubleToString(N, _Digits),
                  " retcode ", m_trade.ResultRetcode());
        }
     }

public:
   double BasketProfit()
     {
      double p = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
         if(PositionGetTicket(i) > 0 &&
            PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
            p += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      return p;
     }

   bool CloseTicket(ulong tk)
     {
      if(tk <= 0) return false;
      return m_trade.PositionClose(tk);
     }

   void Init(CRiskManager *risk, long magic, bool pyramid, int maxPos,
             double addAtr, double firstAddAtr, double targetPct, double stopAtrMult,
             double trailLockPct, double trailActivateR,
             CTradeEventSink *sink = NULL)
     {
      m_risk = risk; m_magic = magic; m_pyramid = pyramid; m_maxPos = maxPos;
      m_addTriggerAtr = addAtr; m_firstAddTriggerAtr = firstAddAtr;
      m_targetPct = targetPct; m_stopAtrMult = stopAtrMult;
      m_trailLockPct = trailLockPct; m_trailActivateR = trailActivateR;
      m_sink = sink;
      m_addsAllowed = true;
      m_isModelA = false;
      m_isModelB = false;
      m_trade.SetExpertMagicNumber(magic);
      m_ratios[0] = 1.0; m_ratios[1] = 0.7; m_ratios[2] = 0.4;
      m_enableTwinOrders = true;
      m_bankerTpRatioR = 1.5;
      m_breakevenTriggerR = 1.0;
      m_partialScaleOutEnabled = true;
      m_partialScaleOutR = 1.5;
      m_partialScaleOutPct = 0.50;
      m_partialScaleOutR2 = 0.0;
      m_partialScaleOutPct2 = 0.0;
      m_partialScaleOutR3 = 0.0;
      m_partialScaleOutPct3 = 0.0;
      m_stagnationExitEnabled = true;
      m_stagnationBars = 20;
      m_stagnationMaxR = 0.20;
      m_stagnationMaxAdx = 10.0;
      m_pullbackLimitEnabled = false;
      m_pullbackLimitAtr = 0.30;
      m_pullbackExpirationBars = 3;
      m_srZones = NULL;
      m_srTiers = "H4,H1,M15";
      m_srPyramidRoomAtr = 1.0;
      m_srPyramidGuard = true;
      m_useFixedLot = true;
      m_fixedLots = 0.03;
      m_reversalExitEnabled = true;
      m_reversalMinPeakAtr = 1.5;
      m_reversalThresholdAtr = 1.0;
      m_enableContinuationReentry = true;
      m_enableSrExit = true;
      m_srExitRoomAtr = 0.3;
      m_srExitMinProfitR = 0.7;
      m_srExitOverride = "";
     }

   void SetSrZones(CSrZoneSet *zones, string tiers = "H4,H1,M15", double roomAtr = 1.0, bool guard = true)
     {
      m_srZones = zones;
      m_srTiers = tiers;
      m_srPyramidRoomAtr = roomAtr;
      m_srPyramidGuard = guard;
     }

   void SetSrExit(bool enable, double roomAtr = 0.3, double minProfitR = 0.7)
     {
      m_enableSrExit = enable;
      m_srExitRoomAtr = roomAtr;
      m_srExitMinProfitR = minProfitR;
     }

   void SetSrExitOverride(string v)
     {
      if(v == "off" || v == "on" || v == "")
         m_srExitOverride = v;
     }

   bool SrExitEnforced()
     {
      if(m_srExitOverride == "off") return false;
      if(m_srExitOverride == "on")  return true;
      return m_enableSrExit;
     }

   void SetFixedSizing(bool useFixed, double lots = 0.03)
     {
      m_useFixedLot = useFixed;
      m_fixedLots = lots;
     }

   void SetReversalExit(bool enabled, double minPeakAtr = 1.5, double thrAtr = 1.0, bool enableReentry = true)
     {
      m_reversalExitEnabled = enabled;
      m_reversalMinPeakAtr = minPeakAtr;
      m_reversalThresholdAtr = thrAtr;
      m_enableContinuationReentry = enableReentry;
     }

   ENUM_SIGNAL GetReentryDir()
     {
      if(GlobalVariableGet(ReentryArmedKey()) < 0.5) return SIGNAL_NONE;
      long ptype = (long)GlobalVariableGet(ReentryDirKey());
      return (ptype == POSITION_TYPE_BUY) ? SIGNAL_BUY : SIGNAL_SELL;
     }

   bool CheckContinuationReentry(double atr_value, bool conditionStillTrue, ENUM_SIGNAL &outSig, double &outSl)
     {
      outSig = SIGNAL_NONE;
      outSl = 0.0;
      if(!m_enableContinuationReentry || GlobalVariableGet(ReentryArmedKey()) < 0.5)
         return false;

      // If market condition is no longer true (e.g. trend broken), cancel re-entry
      if(!conditionStillTrue)
        {
         GlobalVariableSet(ReentryArmedKey(), 0);
         GlobalVariableSet(ReentrySrWallKey(), 0);
         Print("TradeManager: continuation re-entry cancelled — trend condition no longer valid");
         return false;
        }

      long ptype = (long)GlobalVariableGet(ReentryDirKey());
      ENUM_SIGNAL dir = (ptype == POSITION_TYPE_BUY) ? SIGNAL_BUY : SIGNAL_SELL;
      double close1 = iClose(_Symbol, _Period, 1);
      double open1  = iOpen(_Symbol, _Period, 1);
      double close2 = iClose(_Symbol, _Period, 2);

      // Require candle in trend direction + price moving back in trend
      bool momentumConfirmed = false;
      if(dir == SIGNAL_BUY && close1 > open1 && close1 >= close2)
         momentumConfirmed = true;
      else if(dir == SIGNAL_SELL && close1 < open1 && close1 <= close2)
         momentumConfirmed = true;

      if(!momentumConfirmed) return false;

      // Check S/R wall: make sure we aren't re-entering straight into opposing wall
      if(m_srZones != NULL && atr_value > 0)
        {
         string wallTier = "";
         double currentPx = (dir == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
         if(m_srZones.Verdict(dir, currentPx, m_srPyramidRoomAtr * atr_value, m_srTiers, wallTier) == 0)
           {
            PrintFormat("TradeManager: continuation re-entry waiting — opposing %s wall ahead", wallTier);
            return false;
           }
        }

      // Confirmed! Disarm latch and emit re-entry
      GlobalVariableSet(ReentryArmedKey(), 0);
      GlobalVariableSet(ReentrySrWallKey(), 0);
      outSig = dir;
      double currentPx = (dir == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      outSl = (dir == SIGNAL_BUY) ? currentPx - m_stopAtrMult * atr_value : currentPx + m_stopAtrMult * atr_value;
      PrintFormat("TradeManager: continuation re-entry CONFIRMED for %s at %s, SL=%s",
                  (dir == SIGNAL_BUY ? "BUY" : "SELL"), DoubleToString(currentPx, _Digits), DoubleToString(outSl, _Digits));
      return true;
     }



   int OpenCount() { return CountOwn(); }

   // Public read of the current basket's sticky mode ("adr"/"fixed"), for
   // callers outside TradeManager that report trade events it didn't
   // originate (e.g. the EA's OnTradeTransaction handler for a broker-side
   // SL/TP close).
   string EntryModeStr() { return CurrentEntryModeStr(); }

   ENUM_SIGNAL BasketDirection()
     {
      long t = OwnType();
      if(t == POSITION_TYPE_BUY)  return SIGNAL_BUY;
      if(t == POSITION_TYPE_SELL) return SIGNAL_SELL;
      return SIGNAL_NONE;
     }

   // Owner tapped [🔒 Move SL to here] (Telegram movesl: -> pre-approved
   // proposal -> "move_sl" command): ratchet every own leg's stop to the
   // current market price plus the broker's minimum stop distance, locking
   // in whatever the basket has gained at tap time. Tighten-only — a leg
   // whose stop already sits inside the new level is left alone, so a
   // repeat tap can only ever lock MORE, never give back. Returns true when
   // at least one leg moved; `detail` carries the human-readable outcome
   // either way (rendered verbatim into the Telegram edit).
   // Called by the EA before each Manage() with the active lane's answer.
    void SetAddsAllowed(bool v) { m_addsAllowed = v; }
    void SetTradeModel(bool isModelA, bool isModelB) { m_isModelA = isModelA; m_isModelB = isModelB; }
    void SetProfitTargetPct(double value) { if(value >= 0.0) m_targetPct = value; }

   bool MoveStopsTight(string &detail)
     {
      long ptype = OwnType();
      if(ptype < 0) { detail = "nothing open"; return false; }
      bool isBuy = (ptype == POSITION_TYPE_BUY);
      // Broker floor for stop distance; 30-point ($0.30) floor keeps the
      // request valid on brokers reporting a 0 stops level.
      double bufPts = MathMax((double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL), 30.0);
      double px = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                        : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double newSl = NormalizeDouble(isBuy ? px - bufPts * _Point
                                           : px + bufPts * _Point, _Digits);
      int total = 0, moved = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk == 0 || PositionGetInteger(POSITION_MAGIC) != m_magic ||
            PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         total++;
         double curSl = PositionGetDouble(POSITION_SL);
         bool tightens = (curSl == 0) || (isBuy ? newSl > curSl : newSl < curSl);
         if(!tightens) continue;
         if(m_trade.PositionModify(tk, newSl, PositionGetDouble(POSITION_TP)))
            moved++;
         else
            Print("TradeManager: move_sl failed #", tk,
                  " sl ", DoubleToString(newSl, _Digits),
                  " retcode ", m_trade.ResultRetcode());
        }
      if(moved > 0)
        {
         detail = StringFormat("SL → %s (%d of %d legs)",
                               DoubleToString(newSl, _Digits), moved, total);
         return true;
        }
      detail = (total > 0) ? "SL already tighter than current price"
                           : "nothing open";
      return false;
     }

   void SetTwinOrders(bool enable, double bankerTpRatioR = 1.5, double breakevenTriggerR = 1.0)
     {
      m_enableTwinOrders  = enable;
      m_bankerTpRatioR    = bankerTpRatioR;
      m_breakevenTriggerR = breakevenTriggerR;
     }

   void SetPartialScaleOut(bool enabled, double r = 1.5, double pct = 0.50,
                           double r2 = 0.0, double pct2 = 0.0,
                           double r3 = 0.0, double pct3 = 0.0)
     {
      m_partialScaleOutEnabled = enabled;
      m_partialScaleOutR = r;
      m_partialScaleOutPct = pct;
      m_partialScaleOutR2 = r2;
      m_partialScaleOutPct2 = pct2;
      m_partialScaleOutR3 = r3;
      m_partialScaleOutPct3 = pct3;
     }

   void SetStagnationExit(bool enabled, int bars = 20, double maxR = 0.20, double maxAdx = 10.0)
     {
      m_stagnationExitEnabled = enabled;
      m_stagnationBars = bars;
      m_stagnationMaxR = maxR;
      m_stagnationMaxAdx = maxAdx;
     }

   void SetPullbackLimit(bool enabled, double atrDiscount = 0.30, int expireBars = 3)
     {
      m_pullbackLimitEnabled = enabled;
      m_pullbackLimitAtr = atrDiscount;
      m_pullbackExpirationBars = expireBars;
     }


   bool CloseHalf(string &detail)
     {
      int count = CountOwn();
      if(count == 0) { detail = "nothing open"; return false; }
      int closed = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk == 0 || PositionGetInteger(POSITION_MAGIC) != m_magic ||
            PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         double vol = PositionGetDouble(POSITION_VOLUME);
         double halfVol = ClampToVolume(vol * 0.5);
         if(halfVol > 0 && halfVol < vol)
           {
            if(m_trade.PositionClosePartial(tk, halfVol)) closed++;
           }
         else if(vol > 0)
           {
            if(m_trade.PositionClose(tk)) closed++;
           }
        }
      if(closed > 0)
        {
         detail = StringFormat("closed 50%% on %d legs", closed);
         return true;
        }
      detail = "could not partial close";
      return false;
     }

   bool MoveStopsBreakeven(string &detail)
     {
      long ptype = OwnType();
      if(ptype < 0) { detail = "nothing open"; return false; }
      bool isBuy = (ptype == POSITION_TYPE_BUY);
      int total = 0, moved = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk == 0 || PositionGetInteger(POSITION_MAGIC) != m_magic ||
            PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         total++;
         double openPx = PositionGetDouble(POSITION_PRICE_OPEN);
         double curSl = PositionGetDouble(POSITION_SL);
         bool tightens = (curSl == 0) || (isBuy ? openPx > curSl : openPx < curSl);
         if(!tightens) continue;
         if(m_trade.PositionModify(tk, openPx, PositionGetDouble(POSITION_TP)))
            moved++;
         else
            Print("TradeManager: move_sl_be failed #", tk, " sl ", DoubleToString(openPx, _Digits),
                  " retcode ", m_trade.ResultRetcode());
        }
      if(moved > 0)
        {
         detail = StringFormat("SL moved to Breakeven (%d of %d legs)", moved, total);
         return true;
        }
      detail = (total > 0) ? "SL already at or past breakeven" : "nothing open";
      return false;
     }

   void CloseAll(string reason)

     {
      // Capture the basket direction/size/profit BEFORE closing — after the
      // loop below there are no own positions left to read them from.
      long ptype = OwnType();
      double totalLots = 0;
      double basketProfit = BasketProfit();
      string entryModeStr = CurrentEntryModeStr();
      for(int i = PositionsTotal() - 1; i >= 0; i--)
         if(PositionGetTicket(i) > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
            totalLots += PositionGetDouble(POSITION_VOLUME);

      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
            m_trade.PositionClose(tk);
        }
      GlobalVariableSet(PeakKey(), 0);
      GlobalVariableSet(PeakAdvanceKey(), 0);
      GlobalVariableSet(LastEntryPriceKey(), 0);
      GlobalVariableSet(BreakevenLockedKey(), 0);
      m_lastEntryPrice = 0.0;
      Print("TradeManager: closed all (", reason, ")");

      // One "close" event per CloseAll call (not per ticket), only when there
      // was actually a basket to close.
      if(m_sink != NULL && ptype != -1)
        {
         string dir = (ptype == POSITION_TYPE_BUY) ? "BUY" : "SELL";
         double price = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                      : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         m_sink.OnTradeEvent("close", dir, totalLots, price, 0.0, reason, 0, basketProfit, 0.0,
                             true, entryModeStr);
        }
     }

   // Returns true ONLY when an order was actually opened (used by the EA to
   // detect AUTO-mode entry rejections). EXIT closes rather than opens, so
   // it returns false; every blocked/no-op path returns false too.
   // entryModeFixed/fixedLots are passed per-call (trailing defaulted params,
   // same style as the existing stopPrice default) rather than threaded
   // through Init as persistent members: the runtime mode can change every
   // heartbeat (5s) while a basket can sit open for hours, so the EA already
   // has to re-evaluate "which mode applies to a NEW entry" at every
   // OnSignal call site anyway (AUTO's ProcessBar call and the MANUAL
   // Telegram-execute call in OnTimer) — passing it in keeps TradeManager
   // stateless about the runtime switch and makes "the reversal path uses
   // the CURRENT runtime mode for the new basket" automatic (same call,
   // same fresh param) rather than requiring a setter call ordered before
   // every OnSignal.
   // newsOverride (2026-09-02 bugfix): an approved-execute during a news
   // blackout passed g_risk.CanEnter(...,true) in the EA, but OnSignal then
   // re-ran CanEnter WITHOUT the flag and the blackout blocked the owner's
   // explicit yes a second time ("blocked by risk checks"). Thread the
   // override through so the internal gate honours the same decision. AUTO
   // entries pass false, so their blackout behaviour is unchanged.
   bool OnSignal(ENUM_SIGNAL sig, double atr_value, double stopPrice = 0,
                bool entryModeFixed = false, double fixedLots = 0.0,
                bool newsOverride = false, int entryMode = -1,
                double riskRatioMult = 1.0,
                double probationLots = 0.0)
     {
      if(sig == SIGNAL_EXIT) { CloseAll("strategy EXIT"); return false; }
      if(sig != SIGNAL_BUY && sig != SIGNAL_SELL) return false;
      bool wasReversal = false;
      if(CountOwn() > 0)
        {
         long ptype = OwnType();
         bool opposite = (sig == SIGNAL_BUY  && ptype == POSITION_TYPE_SELL) ||
                         (sig == SIGNAL_SELL && ptype == POSITION_TYPE_BUY);
         if(!opposite) return false;         // same direction: one cycle at a time
         CloseAll("reversal");               // stop-and-reverse, then enter below
         if(CountOwn() > 0)                 // guard: close incomplete
           { Print("TradeManager: reversal aborted — close incomplete, still ", CountOwn(), " open"); return false; }
         wasReversal = true;
        }
      string why;
      if(!m_risk.CanEnter(why, newsOverride)) { Print("Entry blocked: ", why); return false; }
      double price = (sig == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                         : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double sl;
      bool validStop = stopPrice > 0 &&
                       ((sig == SIGNAL_BUY  && stopPrice < price) ||
                        (sig == SIGNAL_SELL && stopPrice > price));
      if(validStop) sl = stopPrice;
      else sl = (sig == SIGNAL_BUY) ? price - m_stopAtrMult * atr_value
                                    : price + m_stopAtrMult * atr_value;
      double sl_points = MathAbs(price - sl) / _Point;
      int effectiveEntryMode = entryMode;
      if(effectiveEntryMode < 0)
         effectiveEntryMode = (entryModeFixed || m_useFixedLot) ? 1 : 0;

      double effectiveRatio = m_ratios[0] * MathMax(riskRatioMult, 0.1);
      double lots = 0.0;
      if(effectiveEntryMode == 2)
        {
         // Hybrid Sizing: Dynamic Risk % with Equity-Adaptive Guardrails ($50 - $5,000)
         double eq = AccountInfoDouble(ACCOUNT_EQUITY);
         if(eq <= 0) eq = AccountInfoDouble(ACCOUNT_BALANCE);
         double dyn = m_risk.CalcLots(sl_points, effectiveRatio);
         double minAllowed = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
         if(minAllowed <= 0) minAllowed = 0.01;
         double maxAllowed = AdaptiveVolumeCeiling(eq, _Symbol);
         if(maxAllowed < minAllowed) maxAllowed = minAllowed;

         if(StringFind(_Symbol, "BTC") >= 0 || StringFind(_Symbol, "btc") >= 0)
           {
            lots = (dyn > 0) ? dyn : minAllowed;
           }
         else
           {
            double targetLots = (m_fixedLots > 0) ? m_fixedLots : (fixedLots > 0 ? fixedLots : 0.03);
            if(dyn <= 0) dyn = targetLots * riskRatioMult;
            lots = dyn;
           }
         lots = MathMin(MathMax(lots, minAllowed), maxAllowed);
         lots = ClampToVolume(lots);
        }
      else if(effectiveEntryMode == 1)
        {
         lots = ClampToVolume((m_fixedLots > 0 ? m_fixedLots : fixedLots) * riskRatioMult);
        }
      else
        {
         lots = m_risk.CalcLots(sl_points, effectiveRatio);
        }
      if(probationLots > 0.0)
        {
         lots = probationLots;
         double minAllowed = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
         if(minAllowed > 0 && lots < minAllowed) lots = minAllowed;
         lots = ClampToVolume(lots);
         PrintFormat("TradeManager: probation entry lot size set to %.2f", lots);
        }
      if(lots <= 0) return false;
      ulong t0 = GetTickCount64();
      bool ok = false;
      if(m_pullbackLimitEnabled && atr_value > 0)
        {
         double limitPrice = (sig == SIGNAL_BUY) ? price - m_pullbackLimitAtr * atr_value
                                                 : price + m_pullbackLimitAtr * atr_value;
         limitPrice = NormalizeDouble(limitPrice, _Digits);
         datetime expireTime = TimeCurrent() + m_pullbackExpirationBars * (int)MathMax(PeriodSeconds(), 300);
         ok = (sig == SIGNAL_BUY) ? m_trade.BuyLimit(lots, limitPrice, _Symbol, sl, 0, ORDER_TIME_SPECIFIED, expireTime)
                                  : m_trade.SellLimit(lots, limitPrice, _Symbol, sl, 0, ORDER_TIME_SPECIFIED, expireTime);
         if(!ok)
           {
            // Fail-open fallback: execute at market if limit order rejected
            ok = (sig == SIGNAL_BUY) ? m_trade.Buy(lots, _Symbol, 0, sl)
                                     : m_trade.Sell(lots, _Symbol, 0, sl);
           }
        }
      else
        {
         double rDist = MathAbs(price - sl);
         double bankerTp = 0.0;
         if(m_enableTwinOrders && m_bankerTpRatioR > 0.0 && rDist > 0.0)
           {
            bankerTp = (sig == SIGNAL_BUY) ? NormalizeDouble(price + m_bankerTpRatioR * rDist, _Digits)
                                           : NormalizeDouble(price - m_bankerTpRatioR * rDist, _Digits);
           }

         double minVol = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
         if(minVol <= 0) minVol = 0.01;
         double halfVol = ClampToVolume(lots * 0.50);
         double runnerVol = ClampToVolume(lots - halfVol);
         bool isTwin = (m_enableTwinOrders && bankerTp > 0.0 && halfVol >= minVol && runnerVol >= minVol);

         if(isTwin)
           {
            // Leg 1: Banker (Hard Broker TP at 1.5R)
            bool ok1 = (sig == SIGNAL_BUY) ? m_trade.Buy(halfVol, _Symbol, 0, sl, bankerTp)
                                           : m_trade.Sell(halfVol, _Symbol, 0, sl, bankerTp);
            ulong order1 = (ulong)m_trade.ResultOrder();

            // Leg 2: Runner (Open-ended TP for macro trend riding)
            bool ok2 = (sig == SIGNAL_BUY) ? m_trade.Buy(runnerVol, _Symbol, 0, sl, 0.0)
                                           : m_trade.Sell(runnerVol, _Symbol, 0, sl, 0.0);
            ulong order2 = (ulong)m_trade.ResultOrder();

            ok = ok1 || ok2;
            PrintFormat("TradeManager: 👯 Twin Orders opened on %s — Leg 1 Banker: %.2f lots (order #%I64u, TP %.2f @ %.1fR), Leg 2 Runner: %.2f lots (order #%I64u, open TP)",
                        _Symbol, halfVol, order1, bankerTp, m_bankerTpRatioR, runnerVol, order2);
           }
         else
           {
            double singleTp = (m_enableTwinOrders && bankerTp > 0.0) ? bankerTp : 0.0;
            ok = (sig == SIGNAL_BUY) ? m_trade.Buy(lots, _Symbol, 0, sl, singleTp)
                                     : m_trade.Sell(lots, _Symbol, 0, sl, singleTp);
           }
        }
      ulong execMs = GetTickCount64() - t0;

      double fillPrice = m_trade.ResultPrice();
      if(fillPrice <= 0.0) fillPrice = price;
      double slippagePts = (sig == SIGNAL_BUY) ? (fillPrice - price) / _Point : (price - fillPrice) / _Point;
      if(ok)
        {
         m_lastEntryPrice = fillPrice;
         GlobalVariableSet(LastEntryPriceKey(), fillPrice);
         GlobalVariableSet(CycleKey(), AccountInfoDouble(ACCOUNT_BALANCE));
         GlobalVariableSet(PeakKey(), 0);
         GlobalVariableSet(BasketModeKey(), (double)effectiveEntryMode);
         GlobalVariableSet(PeakAdvanceKey(), 0);
         GlobalVariableSet(ReentryArmedKey(), 0);
         GlobalVariableSet(ReentrySrWallKey(), 0);
         GlobalVariableSet(SrRakedKey(), 0);
         GlobalVariableSet(TpAlertKey(), 0);   // fresh basket, alert re-armed
         double initialR = MathAbs(fillPrice - sl);
         GlobalVariableSet(InitialRKey(), initialR);
         GlobalVariableSet(PartialTakenKey(), 0);
          GlobalVariableSet(BreakevenLockedKey(), 0);
         // Basket-open state must survive a hard kill (2026-08-31); the
         // per-tick PeakKey update below stays UNflushed on purpose — a
         // rolled-back peak only locks profit earlier, the safe direction.
         GlobalVariablesFlush();

         if(m_sink != NULL)
           {
            string dir = (sig == SIGNAL_BUY) ? "BUY" : "SELL";
            string openReason = wasReversal ? "reversal" : ("signal " + dir);
            if(probationLots > 0.0)
               openReason += " [probation 0.02]";
            m_sink.OnTradeEvent("open", dir, lots, fillPrice, sl, openReason,
                                (long)m_trade.ResultOrder(), 0.0,
                                (effectiveEntryMode == 0) ? BasketTargetPrice() : 0.0,
                                true, CurrentEntryModeStr(),
                                slippagePts, (int)execMs, price);
           }
        }
      return ok;
     }

   void RecoverBasketStateIfNeeded()
     {
      if(m_lastEntryPrice <= 0.0)
        {
         double gvPx = GlobalVariableGet(LastEntryPriceKey());
         if(gvPx > 0.0)
           {
            m_lastEntryPrice = gvPx;
           }
         else
           {
            datetime newestTime = 0;
            double newestPx = 0.0;
            for(int i = PositionsTotal() - 1; i >= 0; i--)
              {
               ulong tk = PositionGetTicket(i);
               if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
                  PositionGetString(POSITION_SYMBOL) == _Symbol)
                 {
                  datetime t = (datetime)PositionGetInteger(POSITION_TIME);
                  if(newestTime == 0 || t > newestTime)
                    {
                     newestTime = t;
                     newestPx = PositionGetDouble(POSITION_PRICE_OPEN);
                    }
                 }
              }
            if(newestPx > 0.0)
              {
               m_lastEntryPrice = newestPx;
               GlobalVariableSet(LastEntryPriceKey(), newestPx);
               PrintFormat("TradeManager: recovered m_lastEntryPrice = %.2f from open position on %s", newestPx, _Symbol);
              }
           }
        }

      if(GlobalVariableGet(InitialRKey()) <= 0.0)
        {
         datetime oldestTime = 0;
         double oldestPx = 0.0;
         double oldestSl = 0.0;
         for(int i = PositionsTotal() - 1; i >= 0; i--)
           {
            ulong tk = PositionGetTicket(i);
            if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
               PositionGetString(POSITION_SYMBOL) == _Symbol)
              {
               datetime t = (datetime)PositionGetInteger(POSITION_TIME);
               if(oldestTime == 0 || t < oldestTime)
                 {
                  oldestTime = t;
                  oldestPx = PositionGetDouble(POSITION_PRICE_OPEN);
                  oldestSl = PositionGetDouble(POSITION_SL);
                 }
              }
           }
         if(oldestPx > 0.0 && oldestSl > 0.0)
           {
            double r = MathAbs(oldestPx - oldestSl);
            if(r > 0.0)
              {
               GlobalVariableSet(InitialRKey(), r);
               PrintFormat("TradeManager: recovered InitialR = %.2f from oldest position on %s", r, _Symbol);
              }
           }
        }
     }

      void LockRunnerAtBreakeven()
     {
      double openPx = m_lastEntryPrice;
      if(openPx <= 0.0) openPx = GlobalVariableGet(LastEntryPriceKey());
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
           {
            PositionSelectByTicket(tk);
            long ptype = PositionGetInteger(POSITION_TYPE);
            double curSl = PositionGetDouble(POSITION_SL);
            double curTp = PositionGetDouble(POSITION_TP);
            if(openPx <= 0.0) openPx = PositionGetDouble(POSITION_PRICE_OPEN);
            bool shouldMove = (ptype == POSITION_TYPE_BUY) ? (curSl < openPx) : (curSl <= 0.0 || curSl > openPx);
            if(shouldMove)
              {
               m_trade.PositionModify(tk, openPx, curTp);
               PrintFormat("TradeManager: 🛡️ Banker TP executed! Remaining runner #%I64u stop locked at Breakeven (%.2f)", tk, openPx);
              }
           }
        }
      GlobalVariableSet(PartialTakenKey(), 1.0);
      GlobalVariableSet(BreakevenLockedKey(), 1.0);
     }

   void Manage(double atr_value, bool conditionStillTrue, double adx_value = 0.0)
     {
      int n = CountOwn();
      if(n == 0) return;
      RecoverBasketStateIfNeeded();

            // --- Automatic Breakeven Stop Lock at +1.0R Advance ---
      if(m_breakevenTriggerR > 0.0 && GlobalVariableGet(BreakevenLockedKey()) < 0.5)
        {
         double initR = GlobalVariableGet(InitialRKey());
         if(initR > 0.0)
           {
            long ptype = OwnType();
            double currentPx = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                            : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            double adv = (ptype == POSITION_TYPE_BUY) ? currentPx - m_lastEntryPrice
                                                      : m_lastEntryPrice - currentPx;
            if(adv >= m_breakevenTriggerR * initR)
              {
               for(int i = PositionsTotal() - 1; i >= 0; i--)
                 {
                  ulong tk = PositionGetTicket(i);
                  if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
                     PositionGetString(POSITION_SYMBOL) == _Symbol)
                    {
                     PositionSelectByTicket(tk);
                     double openPx = PositionGetDouble(POSITION_PRICE_OPEN);
                     double curSl  = PositionGetDouble(POSITION_SL);
                     double curTp  = PositionGetDouble(POSITION_TP);
                     bool shouldMove = (ptype == POSITION_TYPE_BUY) ? (curSl < openPx) : (curSl <= 0.0 || curSl > openPx);
                     if(shouldMove)
                       {
                        m_trade.PositionModify(tk, openPx, curTp);
                        PrintFormat("TradeManager: 🛡️ Breakeven Stop (+%.1fR advance) locked on #%I64u at %.2f",
                                    m_breakevenTriggerR, tk, openPx);
                       }
                    }
                 }
               GlobalVariableSet(BreakevenLockedKey(), 1.0);
              }
           }
        }

      // --- Phase 2: Stagnation Exit ---
      // If trade open for >= stagnationBars, chopping within +/- 0.2R, and ADX < 10
      if(m_stagnationExitEnabled && n > 0)
        {
         double initR = GlobalVariableGet(InitialRKey());
         if(initR > 0)
           {
            datetime oldestTime = 0;
            double oldestOpenPx = 0.0;
            for(int i = PositionsTotal() - 1; i >= 0; i--)
              {
               ulong tk = PositionGetTicket(i);
               if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
                  PositionGetString(POSITION_SYMBOL) == _Symbol)
                 {
                  datetime t = (datetime)PositionGetInteger(POSITION_TIME);
                  if(oldestTime == 0 || t < oldestTime)
                    {
                     oldestTime = t;
                     oldestOpenPx = PositionGetDouble(POSITION_PRICE_OPEN);
                    }
                 }
              }
            if(oldestTime > 0)
              {
               int barsHeld = (int)((TimeCurrent() - oldestTime) / MathMax(PeriodSeconds(), 300));
               if(barsHeld >= m_stagnationBars)
                 {
                  long ptype = OwnType();
                  double currentPx = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                                  : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
                  double pnlPts = MathAbs(currentPx - oldestOpenPx);
                  if(pnlPts <= m_stagnationMaxR * initR && (adx_value <= 0.0 || adx_value < m_stagnationMaxAdx))
                    {
                     CloseAll(StringFormat("stagnation exit (bars=%d, adx=%.1f)", barsHeld, adx_value));
                     return;
                    }
                 }
              }
           }
        }

      // --- Phase 2: 1.5R Partial Profit Scale-Out ---
      // When profit >= 1.5R, scale out 50% and ratchet remaining stop to breakeven
      // --- Phase 2: 1.5R Partial Profit Scale-Out & Breakeven Lock ---
      // When profit >= 1.5R OR opposing S/R wall reached in profit >= 0.8R
      if(m_partialScaleOutEnabled && GlobalVariableGet(PartialTakenKey()) < 0.5)
        {
         double initR = GlobalVariableGet(InitialRKey());
         if(initR > 0)
           {
            long ptype = OwnType();
            double currentPx = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                            : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            double advance = (ptype == POSITION_TYPE_BUY) ? currentPx - m_lastEntryPrice
                                                          : m_lastEntryPrice - currentPx;
            bool hitSrWall = false;
            string wallTier = "";
            if(m_srZones != NULL && advance >= 0.8 * initR)
              {
               ENUM_SIGNAL pdir = (ptype == POSITION_TYPE_BUY) ? SIGNAL_BUY : SIGNAL_SELL;
               double roomPts = 0.5 * atr_value;
               if(m_srZones.Verdict(pdir, currentPx, roomPts, m_srTiers, wallTier) == 0)
                  hitSrWall = true;
              }
            if(advance >= m_partialScaleOutR * initR || hitSrWall)
              {
               ulong oldestTk = 0;
               double oldestVol = 0.0;
               datetime oldestTime = 0;
               double oldestOpenPx = 0.0;
               for(int i = PositionsTotal() - 1; i >= 0; i--)
                 {
                  ulong tk = PositionGetTicket(i);
                  if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
                     PositionGetString(POSITION_SYMBOL) == _Symbol)
                    {
                     datetime t = (datetime)PositionGetInteger(POSITION_TIME);
                     if(oldestTime == 0 || t < oldestTime)
                       {
                        oldestTk = tk;
                        oldestVol = PositionGetDouble(POSITION_VOLUME);
                        oldestTime = t;
                        oldestOpenPx = PositionGetDouble(POSITION_PRICE_OPEN);
                       }
                    }
                 }
               if(oldestTk > 0 && oldestVol > 0)
                 {
                  if(m_isModelB && !hitSrWall)
                    {
                     // FMAV Pillar 3 (Model B Asymmetric Exit): Bank 100% of non-trending scalp at 1.0R
                     GlobalVariableSet(PartialTakenKey(), 3);
                     CloseAll(StringFormat("FMAV Model B 1.0R full scalp bank (%.1fR)", m_partialScaleOutR));
                     return;
                    }
                  if(m_isModelA && !hitSrWall)
                    {
                     // FMAV Pillar 3 (Model A Asymmetric Exit): Keep 100% of trend runner, lock SL at Breakeven
                     GlobalVariableSet(PartialTakenKey(), 1);
                     PositionSelectByTicket(oldestTk);
                     if(MathAbs(PositionGetDouble(POSITION_SL) - oldestOpenPx) > _Point) m_trade.PositionModify(oldestTk, oldestOpenPx, PositionGetDouble(POSITION_TP));
                     PrintFormat("TradeManager: FMAV Model A 1.0R breakeven lock set on #%I64u at %.2f (100%% runner kept for trend ride)",
                                 oldestTk, oldestOpenPx);
                    }
                  else
                    {
                     double closeVol = ClampToVolume(oldestVol * m_partialScaleOutPct);
                     if(closeVol > 0 && closeVol < oldestVol)
                       {
                        if(m_trade.PositionClosePartial(oldestTk, closeVol))
                          {
                           GlobalVariableSet(PartialTakenKey(), 1);
                           string pReason = hitSrWall ? StringFormat("S/R wall (%s) partial scale-out", wallTier)
                                                      : "1.5R partial scale-out";
                           PrintFormat("TradeManager: %s executed #%I64u vol %.2f", pReason, oldestTk, closeVol);
                     PositionSelectByTicket(oldestTk);
                     if(MathAbs(PositionGetDouble(POSITION_SL) - oldestOpenPx) > _Point) m_trade.PositionModify(oldestTk, oldestOpenPx, PositionGetDouble(POSITION_TP));
                           if(m_sink != NULL)
                             {
                              string dir = (ptype == POSITION_TYPE_BUY) ? "BUY" : "SELL";
                              m_sink.OnTradeEvent("partial_close", dir, closeVol, currentPx, oldestOpenPx,
                                                  pReason, (long)oldestTk, 0.0,
                                                  BasketTargetPrice(), true, CurrentEntryModeStr());
                             }
                          }
                       }
                     else if(oldestVol <= 0.01)
                       {
                        // Cannot split minimum lot (0.01); protect trade by moving SL to Breakeven
                        GlobalVariableSet(PartialTakenKey(), 1);
                     PositionSelectByTicket(oldestTk);
                     if(MathAbs(PositionGetDouble(POSITION_SL) - oldestOpenPx) > _Point) m_trade.PositionModify(oldestTk, oldestOpenPx, PositionGetDouble(POSITION_TP));
                        PrintFormat("TradeManager: breakeven stop set on #%I64u at %.2f (vol=%.2f)", oldestTk, oldestOpenPx, oldestVol);
                       }
                    }
                 }
              }
           }
        }

      // --- Stage 2: TP2 (e.g. 2.0R) Scale-Out & Profit Lock (+1.0R SL) ---
      if(m_partialScaleOutEnabled && m_partialScaleOutR2 > 0 && GlobalVariableGet(PartialTakenKey()) >= 0.5 && GlobalVariableGet(PartialTakenKey()) < 1.5)
        {
         double initR = GlobalVariableGet(InitialRKey());
         if(initR > 0)
           {
            long ptype = OwnType();
            double currentPx = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                            : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            double advance = (ptype == POSITION_TYPE_BUY) ? currentPx - m_lastEntryPrice
                                                          : m_lastEntryPrice - currentPx;
            if(advance >= m_partialScaleOutR2 * initR)
              {
               ulong oldestTk = 0;
               double oldestVol = 0.0;
               datetime oldestTime = 0;
               double oldestOpenPx = 0.0;
               for(int i = PositionsTotal() - 1; i >= 0; i--)
                 {
                  ulong tk = PositionGetTicket(i);
                  if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
                     PositionGetString(POSITION_SYMBOL) == _Symbol)
                    {
                     datetime t = (datetime)PositionGetInteger(POSITION_TIME);
                     if(oldestTime == 0 || t < oldestTime)
                       {
                        oldestTk = tk;
                        oldestVol = PositionGetDouble(POSITION_VOLUME);
                        oldestTime = t;
                        oldestOpenPx = PositionGetDouble(POSITION_PRICE_OPEN);
                       }
                    }
                 }
               if(oldestTk > 0 && oldestVol > 0)
                 {
                  if(m_isModelA || oldestVol <= 0.01)
                    {
                     // FMAV Model A (or minimum 0.01 lot runner): keep 100% of trend runner, lock SL at +1.0R
                     GlobalVariableSet(PartialTakenKey(), 2);
                     double newSl = (ptype == POSITION_TYPE_BUY) ? (oldestOpenPx + m_partialScaleOutR * initR)
                                                                 : (oldestOpenPx - m_partialScaleOutR * initR);
                     m_trade.PositionModify(oldestTk, newSl, PositionGetDouble(POSITION_TP));
                     PrintFormat("TradeManager: TP2 (%.1fR) +1.0R stop lock set on #%I64u at %.2f (vol=%.2f)",
                                 m_partialScaleOutR2, oldestTk, newSl, oldestVol);
                    }
                  else
                    {
                     double closeVol = ClampToVolume(oldestVol * m_partialScaleOutPct2);
                     if(closeVol > 0 && closeVol < oldestVol)
                       {
                        if(m_trade.PositionClosePartial(oldestTk, closeVol))
                          {
                           GlobalVariableSet(PartialTakenKey(), 2);
                           double newSl = (ptype == POSITION_TYPE_BUY) ? (oldestOpenPx + m_partialScaleOutR * initR)
                                                                       : (oldestOpenPx - m_partialScaleOutR * initR);
                           m_trade.PositionModify(oldestTk, newSl, PositionGetDouble(POSITION_TP));
                           PrintFormat("TradeManager: TP2 (%.1fR) executed #%I64u vol %.2f (SL locked at %.2f)",
                                       m_partialScaleOutR2, oldestTk, closeVol, newSl);
                           if(m_sink != NULL)
                             {
                              string dir = (ptype == POSITION_TYPE_BUY) ? "BUY" : "SELL";
                              m_sink.OnTradeEvent("tp2_close", dir, closeVol, currentPx, oldestOpenPx,
                                                  StringFormat("TP2 (%.1fR) profit lock", m_partialScaleOutR2),
                                                  (long)oldestTk, 0.0, BasketTargetPrice(), true, CurrentEntryModeStr());
                             }
                          }
                       }
                    }
                 }
              }
           }
        }

      // --- Stage 3: TP3 (e.g. 3.0R) Scale-Out / Final Target ---
      if(m_partialScaleOutEnabled && m_partialScaleOutR3 > 0 && GlobalVariableGet(PartialTakenKey()) >= 1.5 && GlobalVariableGet(PartialTakenKey()) < 2.5)
        {
         double initR = GlobalVariableGet(InitialRKey());
         if(initR > 0)
           {
            long ptype = OwnType();
            double currentPx = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                            : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
            double advance = (ptype == POSITION_TYPE_BUY) ? currentPx - m_lastEntryPrice
                                                          : m_lastEntryPrice - currentPx;
            if(advance >= m_partialScaleOutR3 * initR)
              {
               CloseAll(StringFormat("TP3 (%.1fR) full target", m_partialScaleOutR3));
               GlobalVariableSet(PartialTakenKey(), 3);
              }
           }
        }

      // FIXED baskets skip adds + profit target + profit lock entirely —
      // pure trend ride to a confirmed reversal or the shared stop, neither
      // of which lives in Manage() (reversal is OnSignal's close-and-open;
      // the stop is broker-side on each leg). Nothing below this line has a
      // consumer without the lock/target/pyramid it belongs to (peak
      // tracking below exists only to feed the lock), so returning here is
      // a full skip, not a partial one — except the one-time TARGET ALERT:
      // the ride still WATCHES the ADR target level and tells the owner
      // (Telegram, with a tap-to-exit button) the first time it's crossed.
      // The ride itself continues; only the owner's tap ends it early.
      // --- Heavy Reversal Exit & Peak Advance Tracking ---
      long ptype = OwnType();
      double currentPx = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                      : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double advance = (ptype == POSITION_TYPE_BUY) ? currentPx - m_lastEntryPrice
                                                    : m_lastEntryPrice - currentPx;
      double peakAdv = GlobalVariableGet(PeakAdvanceKey());
      if(advance > peakAdv)
        {
         peakAdv = advance;
         GlobalVariableSet(PeakAdvanceKey(), peakAdv);
        }

      // --- S/R Wall Profit Rake: Close pyramid adds, protect runner with BE stop ---
      // When approaching or touching an opposing S/R wall in profit, rake in pyramid gains
      // and leave a single base runner with Breakeven stop to ride any breakout or exit on sharp reversal.
      if(SrExitEnforced() && m_srZones != NULL && atr_value > 0)
        {
         ENUM_SIGNAL pdir = (ptype == POSITION_TYPE_BUY) ? SIGNAL_BUY : SIGNAL_SELL;
         double roomPts = m_srExitRoomAtr * atr_value;
         string wallTier = "";
         int srVerdict = m_srZones.Verdict(pdir, currentPx, roomPts, m_srTiers, wallTier);

         // Once cleared past the wall into open space, re-arm rake for any higher tier wall
         if(srVerdict == 1 && GlobalVariableGet(SrRakedKey()) > 0.5)
            GlobalVariableSet(SrRakedKey(), 0);

         double initR = GlobalVariableGet(InitialRKey());
         double minAdvance = (initR > 0) ? (m_srExitMinProfitR * initR) : (0.3 * atr_value);
         if(srVerdict == 0 && advance >= minAdvance && BasketProfit() > 0 && GlobalVariableGet(SrRakedKey()) < 0.5)
           {
            GlobalVariableSet(SrRakedKey(), 1.0);
            int totalPos = CountOwn();
            ulong oldestTk = 0;
            datetime oldestTime = 0;
            double oldestOpenPx = 0.0;
            double oldestVol = 0.0;

            // Identify the original base trade
            for(int i = PositionsTotal() - 1; i >= 0; i--)
              {
               ulong tk = PositionGetTicket(i);
               if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
                  PositionGetString(POSITION_SYMBOL) == _Symbol)
                 {
                  datetime t = (datetime)PositionGetInteger(POSITION_TIME);
                  if(oldestTime == 0 || t < oldestTime)
                    {
                     oldestTk = tk;
                     oldestTime = t;
                     oldestOpenPx = PositionGetDouble(POSITION_PRICE_OPEN);
                     oldestVol = PositionGetDouble(POSITION_VOLUME);
                    }
                 }
              }

            // Case A: Multiple positions (pyramid adds exist) -> Close all adds, keep base runner
            if(totalPos > 1 && oldestTk > 0)
              {
               int closedAdds = 0;
               double closedAddVol = 0.0;
               for(int i = PositionsTotal() - 1; i >= 0; i--)
                 {
                  ulong tk = PositionGetTicket(i);
                  if(tk > 0 && tk != oldestTk &&
                     PositionGetInteger(POSITION_MAGIC) == m_magic &&
                     PositionGetString(POSITION_SYMBOL) == _Symbol)
                    {
                     double v = PositionGetDouble(POSITION_VOLUME);
                     if(m_trade.PositionClose(tk))
                       {
                        closedAdds++;
                        closedAddVol += v;
                       }
                    }
                 }
               // Lock base runner at Breakeven
                     PositionSelectByTicket(oldestTk);
                     if(MathAbs(PositionGetDouble(POSITION_SL) - oldestOpenPx) > _Point) m_trade.PositionModify(oldestTk, oldestOpenPx, PositionGetDouble(POSITION_TP));
               string rakeReason = StringFormat("S/R wall (%s) profit rake: banked %d adds (%.2f lots), runner active with BE stop",
                                                wallTier, closedAdds, closedAddVol);
               PrintFormat("TradeManager: %s", rakeReason);
               if(m_sink != NULL)
                 {
                  string dirStr = (ptype == POSITION_TYPE_BUY) ? "BUY" : "SELL";
                  m_sink.OnTradeEvent("close", dirStr, closedAddVol, currentPx, oldestOpenPx,
                                      rakeReason, (long)oldestTk, 0.0,
                                      BasketTargetPrice(), false, CurrentEntryModeStr());
                 }
              }
            // Case B: Single position -> Full exit when approaching S/R wall
            else if(totalPos == 1 && oldestTk > 0 && oldestVol > 0)
              {
               if(m_trade.PositionClose(oldestTk))
                 {
                  string exitReason = StringFormat("S/R wall (%s) approach exit: closed %s at %.2f ATR of wall",
                                                   wallTier, (ptype == POSITION_TYPE_BUY ? "BUY" : "SELL"), m_srExitRoomAtr);
                  PrintFormat("TradeManager: %s", exitReason);
                  if(m_sink != NULL)
                    {
                     string dirStr = (ptype == POSITION_TYPE_BUY) ? "BUY" : "SELL";
                     m_sink.OnTradeEvent("close", dirStr, oldestVol, currentPx, oldestOpenPx,
                                         exitReason, (long)oldestTk, 0.0,
                                         BasketTargetPrice(), false, CurrentEntryModeStr());
                    }
                 }
              }
           }
        }

      if(m_reversalExitEnabled && atr_value > 0)
        {
         double minPeakPts = m_reversalMinPeakAtr * atr_value;
         if(peakAdv >= minPeakPts)
           {
            double pullbackPts = peakAdv - advance;
            double thresholdPts = m_reversalThresholdAtr * atr_value;
            if(pullbackPts >= thresholdPts)
              {
               if(m_enableContinuationReentry)
                 {
                  GlobalVariableSet(ReentryArmedKey(), 1.0);
                  GlobalVariableSet(ReentryDirKey(), (double)ptype);
                  GlobalVariableSet(ReentryPriceKey(), currentPx);
                 }
               string revReason = StringFormat("heavy reversal exit (peak=%.1f ATR, pullback=%.1f ATR >= %.1f thr)",
                                               peakAdv / atr_value, pullbackPts / atr_value, m_reversalThresholdAtr);
               CloseAll(revReason);
               return;
              }
           }
        }

      int bmode = (int)MathRound(GlobalVariableGet(BasketModeKey()));
      // bmode: 0 = ADR, 1 = FIXED, 2 = HYBRID

      // Pure FIXED baskets: alert on target and return (skip profit target close, profit lock, adds)
      if(bmode == 1)
        {
         double cycleBalFixed = GlobalVariableGet(CycleKey());
         if(m_targetPct > 0 && cycleBalFixed > 0 &&
            GlobalVariableGet(TpAlertKey()) < 0.5 &&
            BasketProfit() >= cycleBalFixed * m_targetPct / 100.0)
           {
            // Flag BEFORE the sink call: a notify hiccup must not re-alert
            // every bar (fail-open — one shot per basket, delivered or not).
            GlobalVariableSet(TpAlertKey(), 1);
            if(m_sink != NULL)
               m_sink.OnTargetAlert(BasketProfit());
           }
         return;
        }

      // ADR baskets: close everything at +targetPct of cycle-start balance
      if(bmode == 0)
        {
         double cycleBal = GlobalVariableGet(CycleKey());
         if(m_targetPct > 0 && cycleBal > 0 && BasketProfit() >= cycleBal * m_targetPct / 100.0)
           { CloseAll("profit target"); return; }
        }
      // HYBRID baskets: Stage 1 has already banked 50% profit; the remaining runner
      // does NOT exit on m_targetPct, but continues riding the trend freely!

      // proportional profit lock: once peak basket profit reaches TrailActivateR
      // times the per-trade risk budget, close the basket if profit falls back
      // to TrailLockPct% of that peak — locks in gains without a fixed target.
      if(m_trailLockPct > 0)
        {
         double profit = BasketProfit();
         double peak = GlobalVariableGet(PeakKey());
         if(profit > peak) { peak = profit; GlobalVariableSet(PeakKey(), peak); }
         double cycleBal = GlobalVariableGet(CycleKey());
         double riskBudget = cycleBal * m_risk.RiskPct() / 100.0;
         if(riskBudget <= 0 && (GlobalVariableGet(BasketModeKey()) > 0.5 || m_useFixedLot))
           {
            double initR = GlobalVariableGet(InitialRKey());
            double tick_val = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
            double tick_size = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
            if(tick_size > 0 && tick_val > 0)
               riskBudget = m_fixedLots * (initR / tick_size) * tick_val;
           }
         if(riskBudget > 0 && peak >= m_trailActivateR * riskBudget &&
            profit <= peak * m_trailLockPct / 100.0)
           { CloseAll("profit lock"); return; }
        }

      // pyramid: add only in profit, only while condition true, shrinking size
      double eqPyramid = AccountInfoDouble(ACCOUNT_EQUITY);
      if(eqPyramid <= 0) eqPyramid = AccountInfoDouble(ACCOUNT_BALANCE);
      int maxAllowedPos = (bmode == 2) ? AdaptiveMaxPositions(eqPyramid) : m_maxPos;
      if(!m_pyramid || !m_addsAllowed || !conditionStillTrue || n >= maxAllowedPos) return;
      if(BasketProfit() <= 0) return;               // never add in loss
      // Graduated Model A (Pyramiding) baskets add at m_addTriggerAtr (1.0 ATR) intervals in profit
      ptype = -1;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
         if(PositionGetTicket(i) > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
           { ptype = PositionGetInteger(POSITION_TYPE); break; }
      double price = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                                  : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      advance = (ptype == POSITION_TYPE_BUY) ? price - m_lastEntryPrice
                                             : m_lastEntryPrice - price;
      double needTriggerAtr = (n == 1) ? m_firstAddTriggerAtr : m_addTriggerAtr;
      if(m_addsAllowed && m_addTriggerAtr > 0)
         needTriggerAtr = m_addTriggerAtr;
      if(advance < needTriggerAtr * atr_value) return;

      // S/R wall guard: NEVER add into an opposing support/resistance wall
      if(m_srPyramidGuard && m_srZones != NULL)
        {
         string wallTier = "";
         ENUM_SIGNAL addDir = (ptype == POSITION_TYPE_BUY) ? SIGNAL_BUY : SIGNAL_SELL;
         double roomPts = m_srPyramidRoomAtr * atr_value;
         int srVerdict = m_srZones.Verdict(addDir, price, roomPts, m_srTiers, wallTier);
         if(srVerdict == 0)
           {
            PrintFormat("TradeManager: pyramid add BLOCKED — opposing %s wall within %.1f ATR",
                        wallTier, m_srPyramidRoomAtr);
            return;
           }
        }

      // Daily loss brake gates adds too — an add is NEW exposure. Manage()
      // deliberately bypasses CanEnter (window/exposure/spread must not
      // strand a live basket mid-management), so this one money gate is
      // checked explicitly. Exits above are never blocked by it.
      if(m_risk.DailyLossBreached())
        { Print("TradeManager: pyramid add blocked — daily loss limit"); return; }
      // Same reasoning for the news blackout: an add is new exposure around a
      // high-impact release. Exits above are never blocked by it either.
      if(m_risk.NewsBlackout())
        { Print("TradeManager: pyramid add blocked — news blackout"); return; }
      double sl_points = m_stopAtrMult * atr_value / _Point;
      double lots = 0.0;
      if(bmode == 1 || m_useFixedLot)
        {
         lots = ClampToVolume(m_fixedLots * m_ratios[MathMin(n, 2)]);
         if(lots <= 0) lots = ClampToVolume(m_fixedLots);
        }
      else if(bmode == 2)
        {
         // Hybrid pyramid add: scaled diminish from base size
         lots = ClampToVolume(m_fixedLots * m_ratios[MathMin(n, 2)]);
         if(lots <= 0) lots = ClampToVolume(0.01);
        }
      else
        {
         lots = m_risk.CalcLots(sl_points, m_ratios[MathMin(n, 2)]);
        }
      if(lots <= 0) return;
      // Cap each add at 70% of the previous (newest existing) own leg's
      // size — adds must never outweigh veterans. Growing late legs were the
      // root cause of two retracement losses. Re-apply the broker's lot
      // step/min floor the same way CalcLots does after the cap; the
      // min-lot floor may override the shrink on very small volumes —
      // acceptable, it's the broker's hard minimum.
      ulong  newestTicket = 0;
      double prevLots = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk == 0 || PositionGetInteger(POSITION_MAGIC) != m_magic ||
            PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         if(newestTicket == 0 || tk > newestTicket)
           { newestTicket = tk; prevLots = PositionGetDouble(POSITION_VOLUME); }
        }
      lots = MathMin(lots, NormalizeDouble(prevLots * 0.7, 2));
      double volStep = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
      double volMin  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      lots = MathFloor(lots / volStep) * volStep;
      if(lots < volMin) lots = volMin;
      if(lots <= 0) return;
      // The add carries the same ATR stop its lot size was computed from —
      // sent WITH the order so the leg is never live without broker-side
      // protection even before RatchetBasketStop below runs (a stop this
      // close to market may not always be modifiable to the new shared
      // level right away, so the leg still needs its own stop from birth).
      double addSl = (ptype == POSITION_TYPE_BUY) ? price - m_stopAtrMult * atr_value
                                                  : price + m_stopAtrMult * atr_value;
      ulong t0 = GetTickCount64();
      bool ok = (ptype == POSITION_TYPE_BUY) ? m_trade.Buy(lots, _Symbol, 0, addSl)
                                             : m_trade.Sell(lots, _Symbol, 0, addSl);
      ulong execMs = GetTickCount64() - t0;
      double fillPrice = m_trade.ResultPrice();
      if(fillPrice <= 0.0) fillPrice = price;
      double slippagePts = (ptype == POSITION_TYPE_BUY) ? (fillPrice - price) / _Point : (price - fillPrice) / _Point;
      if(ok)
        {
         m_lastEntryPrice = fillPrice;
         GlobalVariableSet(LastEntryPriceKey(), fillPrice);
         RatchetBasketStop();
         if(m_sink != NULL)
           {
            string dir = (ptype == POSITION_TYPE_BUY) ? "BUY" : "SELL";
            m_sink.OnTradeEvent("add", dir, lots, fillPrice, addSl, "pyramid add",
                                (long)m_trade.ResultOrder(), 0.0, BasketTargetPrice(),
                                true, CurrentEntryModeStr(),
                                slippagePts, (int)execMs, price);
           }
        }
     }
  };
#endif
