#ifndef XAU_TRADEMANAGER_MQH
#define XAU_TRADEMANAGER_MQH
#include <Trade/Trade.mqh>
#include <XauAssistant/Strategy.mqh>
#include <XauAssistant/RiskManager.mqh>
#include <XauAssistant/UiApi.mqh>
#include <XauAssistant/SrZones.mqh>
#include <XauAssistant/Modules/ReentryModule.mqh>
#include <XauAssistant/Modules/PyramidModule.mqh>
#include <XauAssistant/Modules/ExitRideModule.mqh>
#include <XauAssistant/Modules/WaveEngine.mqh>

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
   // Plug-and-play Stage 5 pyramid pipeline flags
   bool          m_plAllowAdd1;
   bool          m_plAllowAdd2;
   bool          m_plReqEma55;
   bool          m_plUseSrGuard;
   bool          m_plUseInternalSl;
   // Plug-and-play Stage 6 exit-ride pipeline flags
   bool          m_plExitSrWatcher;
   bool          m_plExitSrAddsOnly;
   bool          m_plExitSrH4Only;
   bool          m_plExitSrM15Ext;
   double        m_srM15ExtMinAtr;
   double        m_srM15WaveMinAtr;
   CWaveEngine  *m_wave;
   bool          m_plExitHalfHarvest;
   bool          m_plExitHalfBe;
   bool          m_plExitTrendTrail;
   bool          m_plExitTrailBarClose;
   bool          m_plExitTrailWide15;
   bool          m_plExitWaveEma21;
   bool          m_plExitWaveAtrCap;
   double        m_waveEmaArmAtr;
   double        m_waveEmaRetAtr;
   double        m_waveCapArmAtr;
   double        m_waveCapRetAtr;
   // Adaptive equity sizing (Option A ladder) & spread-to-ATR efficiency guard
   bool          m_adaptiveEquitySizing;
   double        m_maxSpreadAtrRatio;
   // Stage 7 Volume Profile guard for Stage 5 adds (POC wall + real-time VP energy level: 0=LOW, 1=MED, 2=HIGH)
   bool          m_plVpNoPocAdds;
   double        m_vpPocPrice;
   int           m_vpEnergyLevel;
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
   string TrailBarKey() { return "XAU_TRAIL_BAR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string BarPeakKey() { return "XAU_BAR_PEAK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string RetraceBarKey() { return "XAU_RETRACE_BAR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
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
   string LastStoppedWaveKey() { return "XAU_STOPPED_WAVE_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string LastSlTimeKey()      { return "XAU_LAST_SL_TIME_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string LastExitTimeKey()    { return "XAU_LAST_EXIT_TIME_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string BankerHarvestedKey() { return "XAU_BANKER_HARVEST_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string RatchetStepKey()     { return "XAU_RATCHET_STEP_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add1TicketKey()      { return "XAU_ADD1_TK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add1EntryKey()       { return "XAU_ADD1_PX_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add1FiredKey()       { return "XAU_ADD1_FIRED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add2TicketKey()      { return "XAU_ADD2_TK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add2EntryKey()       { return "XAU_ADD2_PX_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add2FiredKey()       { return "XAU_ADD2_FIRED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   // Heavy reversal exit & continuation re-entry keys
   string PeakAdvanceKey()   { return "XAU_PEAK_ADV_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ReentryArmedKey()  { return "XAU_REENTRY_ARMED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ReentryDirKey()    { return "XAU_REENTRY_DIR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ReentryPriceKey()  { return "XAU_REENTRY_PX_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ReentrySrWallKey() { return "XAU_REENTRY_SR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrRakedKey()       { return "XAU_SR_RAKED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   // S/R Wall Watcher, Sudden Reversal Exit & Breakout Re-entry
   string SrWatcherArmedKey()    { return "XAU_SR_WATCH_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrWatcherPeakKey()     { return "XAU_SR_PEAK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrWatcherFarKey()      { return "XAU_SR_FAR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrM15WatcherArmedKey() { return "XAU_SR_M15_WATCH_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrM15WatcherPeakKey()  { return "XAU_SR_M15_PEAK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrM15WatcherFarKey()   { return "XAU_SR_M15_FAR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrExitPriceKey()    { return "XAU_SR_EXIT_PX_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrReentryArmedKey() { return "XAU_SR_REENTRY_ARM_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrReentryDirKey()   { return "XAU_SR_REENTRY_DIR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }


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

   // Option A Adaptive Equity Sizing Ladder (base entry lots):
   //   <= $100   -> 0.01
   //   $101-199  -> 0.02
   //   $200-3999 -> 0.03 (minimum base/probe floor whenever balance >= $200)
   //   >= $4000  -> smooth linear scaling (0.03 * equity / 4000, capped at 0.15)
   double AdaptiveBaseLots(double equity)
     {
      double raw = 0.03;
      if(equity <= 100.0)       raw = 0.01;
      else if(equity < 200.0)   raw = 0.02;
      else if(equity < 4000.0)  raw = 0.03;
      else                      raw = MathMin(0.15, MathMax(0.03, 0.03 * (equity / 4000.0)));
      return ClampToVolume(raw);
     }

   // Option A Adaptive Equity Sizing Ladder (Wide Banker pyramid Add #1 lots):
   //   <= $100  -> 0.01
   //   $101-499 -> 0.03
   //   $500-3999 -> 0.05
   //   >= $4000 -> smooth linear scaling (~1.67x base, capped at 0.25)
   double AdaptivePyramidAddLots(double equity)
     {
      double raw = 0.05;
      if(equity <= 100.0)       raw = 0.01;
      else if(equity < 500.0)   raw = 0.03;
      else if(equity < 4000.0)  raw = 0.05;
      else                      raw = MathMin(0.25, MathMax(0.05, AdaptiveBaseLots(equity) * (5.0 / 3.0)));
      return ClampToVolume(raw);
     }

   // Option A Adaptive Equity Sizing Ladder (Wide Banker pyramid Add #2 lots — winners-only, SL=E1):
   //   <= $100  -> 0.01
   //   $101-499 -> 0.05
   //   $500-3999 -> 0.10
   //   >= $4000 -> smooth linear scaling (~3.33x base, capped at 0.30)
   double AdaptivePyramidAdd2Lots(double equity)
     {
      double raw = 0.10;
      if(equity <= 100.0)       raw = 0.01;
      else if(equity < 500.0)   raw = 0.05;
      else if(equity < 4000.0)  raw = 0.10;
      else                      raw = MathMin(0.30, MathMax(0.10, AdaptiveBaseLots(equity) * (10.0 / 3.0)));
      return ClampToVolume(raw);
     }

   // Spread-to-ATR efficiency guard: blocks entries/adds when live spread eats too much of ATR(14).
   bool SpreadWithinAtrBudget(double atr_value, string &why)
     {
      why = "";
      if(m_maxSpreadAtrRatio <= 0.0 || atr_value <= 0.0) return true;
      double spreadPx = MathMax((double)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD), 0.0) * _Point;
      double ratio = spreadPx / atr_value;
      if(ratio > m_maxSpreadAtrRatio)
        {
         why = StringFormat("spread/ATR ratio %.2f > max %.2f (spread=%.2f, ATR=%.2f)",
                            ratio, m_maxSpreadAtrRatio, spreadPx, atr_value);
         return false;
        }
      return true;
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

   long Magic() const { return m_magic; }

   bool CloseTicket(ulong tk)
     {
      if(tk <= 0) return false;
      bool ok = m_trade.PositionClose(tk);
      if(ok && CountOwn() == 0)
         RecordExitTime();
      return ok;
     }

   void ConfigureBrokerFillingMode()
     {
      long filling = SymbolInfoInteger(_Symbol, SYMBOL_FILLING_MODE);
      if((filling & SYMBOL_FILLING_FOK) != 0)
         m_trade.SetTypeFilling(ORDER_FILLING_FOK);
      else if((filling & SYMBOL_FILLING_IOC) != 0)
         m_trade.SetTypeFilling(ORDER_FILLING_IOC);
      else
         m_trade.SetTypeFilling(ORDER_FILLING_RETURN);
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
      ConfigureBrokerFillingMode();
      m_ratios[0] = 1.0; m_ratios[1] = 0.7; m_ratios[2] = 0.4;
      m_enableTwinOrders = true;
      m_bankerTpRatioR = 1.0;
      m_breakevenTriggerR = 1.0;
      m_partialScaleOutEnabled = true;
      m_partialScaleOutR = 1.0;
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
      m_srTiers = "H4,H1";
      m_srPyramidRoomAtr = 0.50;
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
      m_plAllowAdd1 = true;
      m_plAllowAdd2 = true;
      m_plReqEma55 = true;
      m_plUseSrGuard = true;
      m_plUseInternalSl = true;
      m_plExitSrWatcher = true;
      m_plExitSrAddsOnly = true;
      m_plExitSrH4Only = true;
      m_plExitSrM15Ext = true;
      m_srM15ExtMinAtr = 2.50;
      m_srM15WaveMinAtr = 2.00;
      m_wave = NULL;
      m_plExitHalfHarvest = true;
      m_plExitHalfBe = false;
      m_plExitTrendTrail = false;
      m_plExitTrailBarClose = true;
      m_plExitTrailWide15 = true;
      m_plExitWaveEma21 = true;
      m_plExitWaveAtrCap = true;
      m_waveEmaArmAtr = 3.0;
      m_waveEmaRetAtr = 1.0;
      m_waveCapArmAtr = 5.0;
      m_waveCapRetAtr = 2.5;
      m_adaptiveEquitySizing = true;
      m_maxSpreadAtrRatio = 0.15;
      m_plVpNoPocAdds = false;
      m_vpPocPrice = 0.0;
      m_vpEnergyLevel = 2;
     }

   void SetSrZones(CSrZoneSet *zones, string tiers = "H4,H1", double roomAtr = 0.50, bool guard = true)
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
      return SIGNAL_NONE;
     }

   bool CheckContinuationReentry(double atr_value, bool conditionStillTrue, ENUM_SIGNAL &outSig, double &outSl)
     {
      outSig = SIGNAL_NONE;
      outSl = 0.0;
      return false;
     }

   string SrReentryDirKeyPub() { return SrReentryDirKey(); }

   bool CheckSrBreakoutReentry(double atr_value, bool conditionStillTrue, ENUM_SIGNAL &outSig, double &outSl, double &outExitPx)
     {
      return CReentryModule::CheckSrBreakoutReentry(
         atr_value, conditionStillTrue,
         SrReentryArmedKey(), SrExitPriceKey(), SrReentryDirKey(), InitialRKey(),
         outSig, outSl, outExitPx, LastExitTime());
     }



   bool IsWaveStopped(long waveId)
     {
      if(waveId <= 0) return false;
      return ((long)GlobalVariableGet(LastStoppedWaveKey()) == waveId);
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

   // Move SL on every open leg for this symbol to an explicit operator-chosen price level.
   // Validates market side (BUY: below Bid; SELL: above Ask) and broker stops level.
   bool MoveStopsToPrice(double targetSl, string &detail)
     {
      long ptype = OwnType();
      if(ptype < 0) { detail = "nothing open"; return false; }
      if(targetSl <= 0.0) { detail = "invalid SL price"; return false; }

      bool isBuy = (ptype == POSITION_TYPE_BUY);
      double minPts = MathMax((double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL), 10.0);
      double px = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                        : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double newSl = NormalizeDouble(targetSl, _Digits);
      if(isBuy && newSl >= px - minPts * _Point)
        {
         detail = StringFormat("BUY SL %.2f must be below Bid %.2f", newSl, px);
         return false;
        }
      if(!isBuy && newSl <= px + minPts * _Point)
        {
         detail = StringFormat("SELL SL %.2f must be above Ask %.2f", newSl, px);
         return false;
        }

      int total = 0, moved = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk == 0 || PositionGetInteger(POSITION_MAGIC) != m_magic ||
            PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         total++;
         double curSl = PositionGetDouble(POSITION_SL);
         if(MathAbs(curSl - newSl) < _Point * 0.5)
           {
            moved++;
            continue;
           }
         if(m_trade.PositionModify(tk, newSl, PositionGetDouble(POSITION_TP)))
            moved++;
         else
            Print("TradeManager: move_sl_px failed #", tk,
                  " sl ", DoubleToString(newSl, _Digits),
                  " retcode ", m_trade.ResultRetcode());
        }
      if(moved > 0)
        {
         detail = StringFormat("SL → %s (%d of %d legs)",
                               DoubleToString(newSl, _Digits), moved, total);
         return true;
        }
      detail = (total > 0) ? "broker rejected SL modify" : "nothing open";
      return false;
     }

   void SetTwinOrders(bool enable, double bankerTpRatioR = 1.0, double breakevenTriggerR = 1.0)
     {
      m_enableTwinOrders  = enable;
      m_bankerTpRatioR    = bankerTpRatioR;
      m_breakevenTriggerR = breakevenTriggerR;
     }

   void SetPartialScaleOut(bool enabled, double r = 1.0, double pct = 0.50,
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
      GlobalVariableSet(TrailBarKey(), 0);
      GlobalVariableSet(BarPeakKey(), 0);
      GlobalVariableSet(RetraceBarKey(), 0);
      GlobalVariableSet(PeakAdvanceKey(), 0);
      GlobalVariableSet(LastEntryPriceKey(), 0);
      GlobalVariableSet(BreakevenLockedKey(), 0);
      GlobalVariableSet(Add1TicketKey(), 0);
      GlobalVariableSet(Add1EntryKey(), 0);
      GlobalVariableSet(Add1FiredKey(), 0);
      GlobalVariableSet(Add2TicketKey(), 0);
      GlobalVariableSet(Add2EntryKey(), 0);
      GlobalVariableSet(Add2FiredKey(), 0);
      m_lastEntryPrice = 0.0;
      RecordExitTime();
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
   void SetPyramidPipelineFlags(bool allowAdd1, bool allowAdd2, bool reqEma55,
                                bool useSrGuard, bool useInternalSl)
     {
      m_plAllowAdd1     = allowAdd1;
      m_plAllowAdd2     = allowAdd2;
      m_plReqEma55      = reqEma55;
      m_plUseSrGuard    = useSrGuard;
      m_plUseInternalSl = useInternalSl;
     }

   int CloseAddsOnly(ulong oldestTk, string reason)
     {
      int closed = 0;
      long ptype = OwnType();
      string dir = (ptype == POSITION_TYPE_BUY) ? "BUY" : "SELL";
      double px = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                               : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      string entryModeStr = CurrentEntryModeStr();
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk > 0 && tk != oldestTk &&
            PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
           {
            double v = PositionGetDouble(POSITION_VOLUME);
            double legPl = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
            if(m_trade.PositionClose(tk))
              {
               closed++;
               if(m_sink != NULL)
                  m_sink.OnTradeEvent("close", dir, v, px, 0.0, reason, (long)tk, legPl, 0.0,
                                      false, entryModeStr);
              }
           }
        }
      if(closed > 0)
        {
         GlobalVariableSet(Add1TicketKey(), 0);
         GlobalVariableSet(Add2TicketKey(), 0);
         PrintFormat("TradeManager: closed %d pyramid add leg(s) only (%s) — base #%I64u kept open",
                     closed, reason, oldestTk);
        }
      return closed;
     }

   void SetAdaptiveEquitySizing(bool enabled, double maxSpreadAtrRatio = 0.15)
     {
      m_adaptiveEquitySizing = enabled;
      if(maxSpreadAtrRatio >= 0.0) m_maxSpreadAtrRatio = maxSpreadAtrRatio;
     }

   void SetVolumeProfileGuard(bool blockAddsNearPoc, double pocPrice, int vpEnergyLevel = 2)
     {
      m_plVpNoPocAdds = blockAddsNearPoc;
      m_vpPocPrice    = pocPrice;
      m_vpEnergyLevel = vpEnergyLevel;
     }

   // Peels off the newest open pyramid add leg (Add #2 first, then Add #1), leaving the base runner open.
   // Called on M15 bar close when VP energy drops to LOW — one add peeled per LOW bar (LIFO).
   bool PeelNewestAdd(string reason)
     {
      if(CountOwn() <= 1) return false;
      ulong oldestTk = 0;
      for(int i = 0; i < PositionsTotal(); i++)
        {
         ulong tk = PositionGetTicket(i);
         if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
           {
            if(oldestTk == 0 || tk < oldestTk) oldestTk = tk;
           }
        }
      ulong add2Tk = (ulong)(long)GlobalVariableGet(Add2TicketKey());
      ulong add1Tk = (ulong)(long)GlobalVariableGet(Add1TicketKey());
      ulong targetTk = 0;
      string clearKey = "";
      string slotLabel = "";
      if(add2Tk > 0 && add2Tk != oldestTk && PositionSelectByTicket(add2Tk) &&
         PositionGetInteger(POSITION_MAGIC) == m_magic && PositionGetString(POSITION_SYMBOL) == _Symbol)
        {
         targetTk = add2Tk; clearKey = Add2TicketKey(); slotLabel = "Add #2";
        }
      else if(add1Tk > 0 && add1Tk != oldestTk && PositionSelectByTicket(add1Tk) &&
              PositionGetInteger(POSITION_MAGIC) == m_magic && PositionGetString(POSITION_SYMBOL) == _Symbol)
        {
         targetTk = add1Tk; clearKey = Add1TicketKey(); slotLabel = "Add #1";
        }
      if(targetTk == 0) return false;

      long ptype = PositionGetInteger(POSITION_TYPE);
      string dir = (ptype == POSITION_TYPE_BUY) ? "BUY" : "SELL";
      double px  = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double v   = PositionGetDouble(POSITION_VOLUME);
      double pl  = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      if(m_trade.PositionClose(targetTk))
        {
         long dealTk = (long)m_trade.ResultDeal();
         GlobalVariableSet(clearKey, 0);
         PrintFormat("TradeManager: [Stage 7 VP] 🧊 Peeled %s (#%I64u, %.2f lots, P/L $%.2f) on %s — base runner #%I64u kept",
                     slotLabel, targetTk, v, pl, reason, oldestTk);
         if(m_sink != NULL)
            m_sink.OnTradeEvent("close", dir, v, px, 0.0, reason, dealTk, pl, 0.0,
                                false, CurrentEntryModeStr());
         return true;
        }
      return false;
     }

   void SetWaveRetracementParams(double emaArmAtr, double emaRetAtr,
                                 double capArmAtr, double capRetAtr)
     {
      if(emaArmAtr > 0.0) m_waveEmaArmAtr = emaArmAtr;
      if(emaRetAtr > 0.0) m_waveEmaRetAtr = emaRetAtr;
      if(capArmAtr > 0.0) m_waveCapArmAtr = capArmAtr;
      if(capRetAtr > 0.0) m_waveCapRetAtr = capRetAtr;
     }

   void SetExitRidePipelineFlags(bool srWatcher, bool bankerHarvest, bool halfBe, bool trendTrail,
                                 bool srAddsOnly = true, bool srH4Only = true,
                                 bool trailBarClose = true, bool trailWide15 = true,
                                 bool waveEma21 = true, bool waveAtrCap = true,
                                 bool srM15Ext = true)
     {
      m_plExitSrWatcher     = srWatcher;
      m_plExitSrAddsOnly    = srAddsOnly;
      m_plExitSrH4Only      = srH4Only;
      m_plExitSrM15Ext      = srM15Ext;
      m_plExitHalfHarvest   = bankerHarvest;
      m_plExitHalfBe        = halfBe;
      m_plExitTrendTrail    = trendTrail;
      m_plExitTrailBarClose = trailBarClose;
      m_plExitTrailWide15   = trailWide15;
      m_plExitWaveEma21     = waveEma21;
      m_plExitWaveAtrCap    = waveAtrCap;
     }

   void SetSrM15ExtMinAtr(double minAtr)  { if(minAtr > 0.0) m_srM15ExtMinAtr = minAtr; }
   void SetSrM15WaveMinAtr(double minAtr) { if(minAtr > 0.0) m_srM15WaveMinAtr = minAtr; }
   double SrM15WaveMinAtr() const         { return m_srM15WaveMinAtr; }
   void SetWaveEngine(CWaveEngine *wave)  { m_wave = wave; }

   bool OnSignal(ENUM_SIGNAL sig, double atr_value, double stopPrice = 0,
                bool entryModeFixed = false, double fixedLots = 0.0,
                bool newsOverride = false, int entryMode = -1,
                double riskRatioMult = 1.0,
                double probationLots = 0.0,
                string customReason = "",
                bool skipRiskGate = false,
                double lotScale = 1.0)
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
      if(!skipRiskGate && !m_risk.CanEnter(why, newsOverride)) { Print("Entry blocked: ", why); return false; }
      if(!newsOverride && !SpreadWithinAtrBudget(atr_value, why))
        {
         Print("TradeManager: Entry blocked — ", why);
         return false;
        }
      double price = (sig == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                         : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double sl;
      bool validStop = stopPrice > 0 &&
                       ((sig == SIGNAL_BUY  && stopPrice < price) ||
                        (sig == SIGNAL_SELL && stopPrice > price));
      double defStopMult = (m_stopAtrMult > 0.0) ? m_stopAtrMult : ((StringFind(_Symbol, "BTC") >= 0) ? 2.00 : 1.75);
      if(validStop) sl = stopPrice;
      else sl = (sig == SIGNAL_BUY) ? price - defStopMult * atr_value
                                    : price + defStopMult * atr_value;
      double sl_points = MathAbs(price - sl) / _Point;
      int effectiveEntryMode = entryMode;
      if(effectiveEntryMode < 0)
         effectiveEntryMode = (entryModeFixed || m_useFixedLot) ? 1 : 0;

      double effLotScale    = (lotScale > 0.0) ? MathMin(lotScale, 1.5) : 1.0;
      double effectiveRatio = m_ratios[0] * MathMax(riskRatioMult, 0.1) * effLotScale;
      double equityNow = AccountInfoDouble(ACCOUNT_EQUITY);
      double lots = 0.0;
      if(effectiveEntryMode == 2)
        {
         // Hybrid Sizing: Option A adaptive equity ladder when enabled, else FixedLots standard
         double targetLots = m_adaptiveEquitySizing
                             ? AdaptiveBaseLots(equityNow)
                             : ((m_fixedLots > 0.0) ? m_fixedLots : (fixedLots > 0.0 ? fixedLots : 0.03));
         targetLots *= effLotScale;
         double minAllowed = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
         if(minAllowed <= 0) minAllowed = 0.01;
         lots = MathMax(targetLots, minAllowed);
         lots = ClampToVolume(lots);
        }
      else if(effectiveEntryMode == 1)
        {
         // Fixed Entry Mode: Option A adaptive equity ladder when enabled, else strict FixedLots
         double baseTarget = m_adaptiveEquitySizing
                             ? AdaptiveBaseLots(equityNow)
                             : ((m_fixedLots > 0.0) ? m_fixedLots : (fixedLots > 0.0 ? fixedLots : 0.03));
         lots = ClampToVolume(baseTarget * effLotScale);
        }
      else
        {
         lots = m_risk.CalcLots(sl_points, effectiveRatio);
         if(lots <= 0.0) lots = (m_adaptiveEquitySizing ? AdaptiveBaseLots(equityNow) : (m_fixedLots > 0.0 ? m_fixedLots : 0.03)) * effLotScale;
         lots = ClampToVolume(lots);
        }
      if(probationLots > 0.0)
        {
         lots = probationLots;
         double minAllowed = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
         if(minAllowed > 0 && lots < minAllowed) lots = minAllowed;
         lots = ClampToVolume(lots);
         PrintFormat("TradeManager: probation entry lot size set to %.2f", lots);
        }
      // Enforce base/probe lot floor: never open < 0.03 when balance >= $200 (0.02 only allowed when balance < $200)
      double balanceNow = AccountInfoDouble(ACCOUNT_BALANCE);
      double minBaseFloor = (balanceNow >= 200.0) ? 0.03 : ((balanceNow > 100.0) ? 0.02 : 0.01);
      if(lots > 0.0 && lots < minBaseFloor)
         lots = ClampToVolume(minBaseFloor);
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
         // Standard 0.03 lots initial entry with open TP (sub-1.0R pyramids & step-ladder handle profit locks)
         ok = (sig == SIGNAL_BUY) ? m_trade.Buy(lots, _Symbol, 0, sl, 0.0)
                                  : m_trade.Sell(lots, _Symbol, 0, sl, 0.0);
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
         GlobalVariableSet(SrWatcherArmedKey(), 0);
         GlobalVariableSet(TrailBarKey(), 0);
         GlobalVariableSet(BarPeakKey(), 0);
         GlobalVariableSet(RetraceBarKey(), 0);
         GlobalVariableSet(SrWatcherPeakKey(), 0);
         GlobalVariableSet(SrWatcherFarKey(), 0);
         GlobalVariableSet(SrM15WatcherArmedKey(), 0);
         GlobalVariableSet(SrM15WatcherPeakKey(), 0);
         GlobalVariableSet(SrM15WatcherFarKey(), 0);
         GlobalVariableSet(SrReentryArmedKey(), 0);
         GlobalVariableSet(TpAlertKey(), 0);   // fresh basket, alert re-armed
         double initialR = MathAbs(fillPrice - sl);
         if(initialR <= 0.0) initialR = atr_value;
         GlobalVariableSet(InitialRKey(), initialR);
         GlobalVariableSet(BankerHarvestedKey(), 0);
         GlobalVariableSet(RatchetStepKey(), 0);
         GlobalVariableSet(PartialTakenKey(), 0);
         GlobalVariableSet(BreakevenLockedKey(), 0);
         GlobalVariableSet(Add1TicketKey(), 0);
         GlobalVariableSet(Add1EntryKey(), 0);
         GlobalVariableSet(Add1FiredKey(), 0);
         GlobalVariableSet(Add2TicketKey(), 0);
         GlobalVariableSet(Add2EntryKey(), 0);
         GlobalVariableSet(Add2FiredKey(), 0);
         // Basket-open state must survive a hard kill (2026-08-31); the
         // per-tick PeakKey update below stays UNflushed on purpose — a
         // rolled-back peak only locks profit earlier, the safe direction.
         GlobalVariablesFlush();

         if(m_sink != NULL)
           {
            string dir = (sig == SIGNAL_BUY) ? "BUY" : "SELL";
            string openReason = (customReason != "") ? customReason : (wasReversal ? "reversal" : ("signal " + dir));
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

      // Recover Add1 / Add2 tracking if multiple legs are open after restart
      if(CountOwn() > 1 && GlobalVariableGet(Add1TicketKey()) <= 0.0 && GlobalVariableGet(Add1FiredKey()) < 0.5)
        {
         ulong  tks[];
         double pxs[];
         int    cnt = 0;
         for(int i = PositionsTotal() - 1; i >= 0; i--)
           {
            ulong tk = PositionGetTicket(i);
            if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
               PositionGetString(POSITION_SYMBOL) == _Symbol)
              {
               cnt++;
               ArrayResize(tks, cnt);
               ArrayResize(pxs, cnt);
               tks[cnt - 1] = tk;
               pxs[cnt - 1] = PositionGetDouble(POSITION_PRICE_OPEN);
              }
           }
         for(int i = 1; i < cnt; i++)
           {
            ulong tk = tks[i]; double px = pxs[i];
            int j = i - 1;
            while(j >= 0 && tks[j] > tk)
              {
               tks[j + 1] = tks[j]; pxs[j + 1] = pxs[j];
               j--;
              }
            tks[j + 1] = tk; pxs[j + 1] = px;
           }
         if(cnt >= 2)
           {
            GlobalVariableSet(Add1TicketKey(), (double)tks[1]);
            GlobalVariableSet(Add1EntryKey(), pxs[1]);
            GlobalVariableSet(Add1FiredKey(), 1.0);
           }
         if(cnt >= 3)
           {
            GlobalVariableSet(Add2TicketKey(), (double)tks[2]);
            GlobalVariableSet(Add2EntryKey(), pxs[2]);
            GlobalVariableSet(Add2FiredKey(), 1.0);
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

   double CalculateAddTrigger(int n)
     {
      double needTriggerAtr = (n == 1) ? m_firstAddTriggerAtr : m_addTriggerAtr;
      return needTriggerAtr;
     }

   string WaveIdKey()          { return "XAU_WAVE_ID_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   long   ActiveWaveId()       { return (long)GlobalVariableGet(WaveIdKey()); }
   long LastStoppedWave() { return (long)GlobalVariableGet(LastStoppedWaveKey()); }
   datetime LastSlTime() { return (datetime)(long)GlobalVariableGet(LastSlTimeKey()); }
   datetime LastExitTime() { return (datetime)(long)GlobalVariableGet(LastExitTimeKey()); }
   void SetActiveWave(long waveId) { GlobalVariableSet(WaveIdKey(), (double)waveId); }
   void RecordExitTime() { GlobalVariableSet(LastExitTimeKey(), (double)TimeCurrent()); }
   void RecordStoppedWave(long waveId)
     {
      GlobalVariableSet(LastStoppedWaveKey(), (double)waveId);
      GlobalVariableSet(LastSlTimeKey(), (double)TimeCurrent());
      GlobalVariableSet(LastExitTimeKey(), (double)TimeCurrent());
     }

   void Manage(double atr_value, bool conditionStillTrue, double adx_value = 0.0, bool emaConfirmed = false, double ema21_value = 0.0)
     {
      int n = CountOwn();
      if(n == 0) return;
      RecoverBasketStateIfNeeded();

      long ptype = OwnType();
      if(ptype < 0) return;
      bool isBuy = (ptype == POSITION_TYPE_BUY);
      double currentPx = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);

      // Locate the oldest base position
      ulong oldestTk = 0;
      double oldestOpenPx = 0.0;
      double oldestSl = 0.0;
      datetime oldestTime = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
           {
            datetime t = (datetime)PositionGetInteger(POSITION_TIME);
            if(oldestTime == 0 || t < oldestTime)
              {
               oldestTime   = t;
               oldestTk     = tk;
               oldestOpenPx = PositionGetDouble(POSITION_PRICE_OPEN);
               oldestSl     = PositionGetDouble(POSITION_SL);
              }
           }
        }
      if(oldestTk == 0 || oldestOpenPx <= 0.0) return;

      double initR = GlobalVariableGet(InitialRKey());
      if(initR <= 0.0 && oldestSl > 0.0)
         initR = MathAbs(oldestOpenPx - oldestSl);
      if(initR <= 0.0 && atr_value > 0.0)
         initR = atr_value;
      if(initR <= 0.0) return;

      double totalAdv = isBuy ? (currentPx - oldestOpenPx) : (oldestOpenPx - currentPx);
      double advR = totalAdv / initR;

      // =========================================================================
      // Module 4 (Step 0): S/R Wall Watcher & Quick Reversal Exit (CExitRideModule)
      //   - Standard watcher (H4-only / adds-only per Stage 6 config)
      //   - Wave-aware M15 watcher (full basket + breakout re-entry when full wave
      //     traveled >= m_srM15WaveMinAtr (2.0 ATR) from true swing start in profit,
      //     or fallback entry-to-wall >= m_srM15ExtMinAtr)
      // =========================================================================
      if(m_plExitSrWatcher && m_plExitSrM15Ext)
        {
         double waveSwingPx = 0.0;
         if(m_wave != NULL)
           {
            ENUM_SIGNAL wDir = m_wave.State().dir;
            if((isBuy && wDir == SIGNAL_BUY) || (!isBuy && wDir == SIGNAL_SELL))
               waveSwingPx = m_wave.SwingStartPrice();
           }
         string m15ExitReason = "";
         if(CExitRideModule::EvaluateM15ExtendedWallExit(
               m_srZones, isBuy, currentPx, oldestOpenPx, atr_value, BasketProfit(),
               SrM15WatcherArmedKey(), SrM15WatcherPeakKey(), SrM15WatcherFarKey(),
               SrExitPriceKey(), SrReentryArmedKey(), SrReentryDirKey(),
               m15ExitReason, m_srM15ExtMinAtr, waveSwingPx, m_srM15WaveMinAtr))
           {
            CloseAll(m15ExitReason);
            return;
           }
        }

      if(m_plExitSrWatcher && (!m_plExitSrAddsOnly || n > 1))
        {
         string srExitReason = "";
         if(CExitRideModule::EvaluateSrWallWatcherExit(
               m_srZones, m_srTiers, isBuy, currentPx, atr_value, BasketProfit(),
               SrWatcherArmedKey(), SrWatcherPeakKey(), SrWatcherFarKey(),
               SrExitPriceKey(), SrReentryArmedKey(), SrReentryDirKey(),
               srExitReason, m_plExitSrH4Only, m_plExitSrAddsOnly,
               oldestOpenPx, 0.75))
           {
            if(m_plExitSrAddsOnly)
               CloseAddsOnly(oldestTk, srExitReason);
            else
              {
               CloseAll(srExitReason);
               return;
              }
           }
        }

      // =========================================================================
      // Module 3 (Step 1): Tick-Level Internal Stop Loss Ladder (CPyramidModule)
      //    - Add #2 (0.10) uses Add #1 entry (E1) as its internal SL
      //    - Add #1 (0.10) uses Initial 0.03 entry (E0 = oldestOpenPx) as its internal SL
      // =========================================================================
      if(m_plUseInternalSl)
        {
         CPyramidModule::EnforceInternalStops(
            m_trade, m_sink, m_magic, isBuy, currentPx, oldestTk, oldestOpenPx,
            Add1TicketKey(), Add1EntryKey(), Add2TicketKey(), CurrentEntryModeStr());
        }

      // =========================================================================
      // Module 4 (Step 2): Wide Banker Pyramid TP Harvest (+1.75/+1.50 ATR) & +0.50 ATR BE Lock
      // =========================================================================
      bool bankerDone = (GlobalVariableGet(BankerHarvestedKey()) >= 0.5);
      double bankerHarvestAtr = m_plAllowAdd2 ? 1.75 : 1.50;
      if(m_plExitHalfHarvest || m_plExitHalfBe)
        {
         CExitRideModule::CheckPyramidHarvestAtHalfAtr(
            m_trade, m_sink, m_magic, isBuy, currentPx, atr_value, totalAdv,
            oldestTk, oldestOpenPx, bankerDone,
            BankerHarvestedKey(), BreakevenLockedKey(), RatchetStepKey(),
            Add1TicketKey(), Add2TicketKey(), CurrentEntryModeStr(),
            m_plExitHalfHarvest, m_plExitHalfBe, bankerHarvestAtr);
        }

      // =========================================================================
      // Module 3 (Step 3): Wide Banker Pyramid Additions (CPyramidModule)
      //    - Add #1 (+0.50 ATR, SL=E0): 0.05 lots (Option A adaptive ladder)
      //    - Add #2 (+1.00 ATR, SL=E1): 0.10 lots (winners-only Option A adaptive ladder)
      //    - Gated by real-time VP energy (locked in LOW energy, unlocked in MED/HIGH),
      //      POC wall (<0.50 ATR), EMA55, H4/H1 S/R guard, & spread/ATR budget
      // =========================================================================
      if((m_plAllowAdd1 || m_plAllowAdd2) && (m_risk == NULL || m_risk.InTradingWindow()))
        {
         string spWhy = "";
         bool vpAddOk = (m_vpEnergyLevel > 0);
         if(vpAddOk && m_plVpNoPocAdds && m_vpPocPrice > 0.0 && atr_value > 0.0)
           {
            double distPocAtr = (isBuy ? (m_vpPocPrice - currentPx) : (currentPx - m_vpPocPrice)) / atr_value;
            if(distPocAtr > 0.0 && distPocAtr < 0.50)
               vpAddOk = false;
           }
         if(vpAddOk && SpreadWithinAtrBudget(atr_value, spWhy))
           {
            double eqNow   = AccountInfoDouble(ACCOUNT_EQUITY);
            double add1Vol = m_adaptiveEquitySizing ? AdaptivePyramidAddLots(eqNow)  : ClampToVolume(0.05);
            double add2Vol = m_adaptiveEquitySizing ? AdaptivePyramidAdd2Lots(eqNow) : ClampToVolume(0.10);
            if(m_vpEnergyLevel == 1) // MED energy (inside VA): scaled-down adds (0.03 / 0.05)
              {
               add1Vol = ClampToVolume(add1Vol * 0.60);
               add2Vol = ClampToVolume(add2Vol * 0.50);
              }
            CPyramidModule::EvaluatePyramidAdds(
               m_trade, m_sink, isBuy, currentPx, atr_value, totalAdv,
               oldestOpenPx, oldestSl, bankerDone, emaConfirmed,
               m_srZones, m_srPyramidRoomAtr, m_srTiers, add1Vol,
               Add1TicketKey(), Add1EntryKey(), Add1FiredKey(),
               Add2TicketKey(), Add2EntryKey(), Add2FiredKey(),
               LastEntryPriceKey(), m_lastEntryPrice,
               m_plAllowAdd1, m_plAllowAdd2, m_plReqEma55, m_plUseSrGuard, bankerHarvestAtr,
               add2Vol);
           }
        }

      // =========================================================================
      // Module 4 (Step 4): Trend-Ride Trailing Stop (1.0 or 1.5 ATR, tick or bar-close)
      // =========================================================================
      if(m_plExitTrendTrail)
        {
         CExitRideModule::UpdateTrendRideTrailingStop(
            m_trade, m_magic, isBuy, currentPx, oldestOpenPx, atr_value, PeakKey(),
            m_plExitTrailBarClose, m_plExitTrailWide15, TrailBarKey());
        }

      // =========================================================================
      // Module 4 (Step 5): Two-Tier Closed-Bar Wave Retracement Exit (Stage 6)
      //    - Pairs with Stage 4 same_wave re-entry to bank Leg 1 and re-catch Leg 2
      // =========================================================================
      if(m_plExitWaveEma21 || m_plExitWaveAtrCap)
        {
         string waveRetReason = "";
         if(CExitRideModule::EvaluateWaveRetracementExit(
               isBuy, oldestOpenPx, atr_value, ema21_value, BasketProfit(),
               BarPeakKey(), RetraceBarKey(),
               m_plExitWaveEma21, m_plExitWaveAtrCap,
               m_waveEmaArmAtr, m_waveEmaRetAtr,
               m_waveCapArmAtr, m_waveCapRetAtr,
               waveRetReason))
           {
            CloseAll(waveRetReason);
            return;
           }
        }
     }
  };
#endif
