// TradeManager.mqh — Focused Broker Execution, Sizing & Basket State Rail.
// Handles order execution (OnSignal/CloseAll/CloseAddsOnly/PeelNewestAdd/MoveStops*),
// adaptive equity sizing, spread-to-ATR efficiency guard, restart-safe GlobalVariables,
// and emits EVT_TRADE_OPENED / EVT_TRADE_CLOSED / EVT_TRADE_SL_HIT onto CModuleBus.
// Strategy decisions, exits, and pyramiding live in plug-and-play subscriber modules
// (DecisionManager, ExitManager, PyramidManager).
#ifndef XAU_TRADEMANAGER_MQH
#define XAU_TRADEMANAGER_MQH
#include <Trade/Trade.mqh>
#include <iziWave/Strategy.mqh>
#include <iziWave/RiskManager.mqh>
#include <iziWave/UiApi.mqh>
#include <iziWave/Core/ModuleBus.mqh>
#include <iziWave/Modules/ReentryModule.mqh>

class CTradeManager
  {
private:
   CTrade            m_trade;
   CRiskManager     *m_risk;
   CTradeEventSink  *m_sink;
   CModuleBus       *m_bus;
   long              m_magic;
   bool              m_pyramid;
   bool              m_addsAllowed;
   int               m_maxPos;
   double            m_addTriggerAtr, m_firstAddTriggerAtr, m_targetPct, m_stopAtrMult;
   double            m_trailLockPct, m_trailActivateR;
   int               m_prevOpenCount;
   bool              m_lastExternalCloseWasBe;
   double            m_lastEntryPrice;
   double            m_ratios[3];
   bool              m_useFixedLot;
   double            m_fixedLots;
   bool              m_adaptiveEquitySizing;
   double            m_maxSpreadAtrRatio;
   bool              m_enableSrExit;
   string            m_srExitOverride;
   datetime          m_lastCloseFailLog;

   bool CloseFilled(bool ok)
     {
      if(!ok) return false;
      uint rc = m_trade.ResultRetcode();
      return (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL);
     }

   string CycleKey()             { return "XAU_CYCLE_BAL_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string PeakKey()              { return "XAU_PEAK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string TrailBarKey()          { return "XAU_TRAIL_BAR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string BarPeakKey()           { return "XAU_BAR_PEAK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string RetraceBarKey()        { return "XAU_RETRACE_BAR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string BasketModeKey()        { return "XAU_BASKET_MODE_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string TpAlertKey()           { return "XAU_TP_ALERTED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string PartialTakenKey()      { return "XAU_PARTIAL_TAKEN_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string InitialRKey()          { return "XAU_INITIAL_R_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string LastEntryPriceKey()    { return "XAU_LAST_ENTRY_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string BreakevenLockedKey()   { return "XAU_BE_LOCKED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string PyramidLockedKey()     { return "XAU_PYR_LOCKED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string LastStoppedWaveKey()   { return "XAU_STOPPED_WAVE_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string LastSlTimeKey()        { return "XAU_LAST_SL_TIME_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string LastExitTimeKey()      { return "XAU_LAST_EXIT_TIME_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string BankerHarvestedKey()   { return "XAU_BANKER_HARVEST_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string RatchetStepKey()       { return "XAU_RATCHET_STEP_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add1TicketKey()        { return "XAU_ADD1_TK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add1EntryKey()         { return "XAU_ADD1_PX_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add1FiredKey()         { return "XAU_ADD1_FIRED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add2TicketKey()        { return "XAU_ADD2_TK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add2EntryKey()         { return "XAU_ADD2_PX_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string Add2FiredKey()         { return "XAU_ADD2_FIRED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string BoosterTicketKey()     { return "XAU_BOOST_TK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string PeakAdvanceKey()       { return "XAU_PEAK_ADV_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ReentryArmedKey()      { return "XAU_REENTRY_ARMED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ReentrySrWallKey()     { return "XAU_REENTRY_SR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrRakedKey()           { return "XAU_SR_RAKED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrWatcherArmedKey()    { return "XAU_SR_WATCH_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrWatcherPeakKey()     { return "XAU_SR_PEAK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrWatcherFarKey()      { return "XAU_SR_FAR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrM15WatcherArmedKey() { return "XAU_SR_M15_WATCH_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrM15WatcherPeakKey()  { return "XAU_SR_M15_PEAK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrM15WatcherFarKey()   { return "XAU_SR_M15_FAR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrM15WatcherArmBarKey(){ return "XAU_SR_M15_ARM_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrM15WatcherStallKey() { return "XAU_SR_M15_STB_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrM15WatcherEvalBarKey(){ return "XAU_SR_M15_EVB_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrM15WatcherWallPxKey(){ return "XAU_SR_M15_WPX_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrExitPriceKey()       { return "XAU_SR_EXIT_PX_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrReentryArmedKey()    { return "XAU_SR_REENTRY_ARM_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrReentryDirKey()      { return "XAU_SR_REENTRY_DIR_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string FibExtArmedKey()       { return "XAU_FIB_EXT_ARM_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string FibExtPeakKey()        { return "XAU_FIB_EXT_PEAK_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }

   string CurrentEntryModeStr()
     {
      double m = GlobalVariableGet(BasketModeKey());
      if(m > 1.5) return "hybrid";
      if(m > 0.5) return "fixed";
      return "adr";
     }

   double ClampToVolume(double raw)
     {
      if(raw <= 0) return 0.0;
      double step = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
      double vmin = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
      double vmax = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
      double lots = raw;
      if(step > 0) lots = MathRound(lots / step) * step;
      return MathMin(MathMax(lots, vmin), vmax);
     }

   // Option A Adaptive Equity Sizing Ladder (base entry lots)
   double AdaptiveBaseLots(double equity)
     {
      double raw = 0.03;
      if(equity <= 100.0)       raw = 0.01;
      else if(equity < 200.0)   raw = 0.02;
      else if(equity < 4000.0)  raw = 0.03;
      else                      raw = MathMin(0.15, MathMax(0.03, 0.03 * (equity / 4000.0)));
      return ClampToVolume(raw);
     }

   // Option A Adaptive Equity Sizing Ladder (Tapered pyramid Add #1 lots: 0.04 at $500-$4k)
   double AdaptivePyramidAddLots(double equity)
     {
      double raw = 0.04;
      if(equity <= 100.0)       raw = 0.01;
      else if(equity < 500.0)   raw = 0.02;
      else if(equity < 4000.0)  raw = 0.04;
      else                      raw = MathMin(0.20, MathMax(0.04, AdaptiveBaseLots(equity) * (4.0 / 3.0)));
      return ClampToVolume(raw);
     }

   // Option A Adaptive Equity Sizing Ladder (Tapered pyramid Add #2 lots: 0.03 at $500-$4k — winners-only, SL=E1)
   double AdaptivePyramidAdd2Lots(double equity)
     {
      double raw = 0.03;
      if(equity <= 100.0)       raw = 0.01;
      else if(equity < 500.0)   raw = 0.02;
      else if(equity < 4000.0)  raw = 0.03;
      else                      raw = MathMin(0.15, MathMax(0.03, AdaptiveBaseLots(equity)));
      return ClampToVolume(raw);
     }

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
      double perPriceUnit = sumLots * tick_val / tick_size;
      if(perPriceUnit <= 0) return 0.0;

      double remaining = cycleBal * m_targetPct / 100.0 - BasketProfit();
      if(remaining <= 0) return 0.0;

      double delta = remaining / perPriceUnit;
      double current = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                    : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      return (ptype == POSITION_TYPE_BUY) ? current + delta : current - delta;
     }

public:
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
      m_bus = NULL;
      m_addsAllowed = true;
      m_lastEntryPrice = 0.0;
      m_prevOpenCount = CountOwn();
      m_lastExternalCloseWasBe = false;
      m_trade.SetExpertMagicNumber(magic);
      ConfigureBrokerFillingMode();
      m_ratios[0] = 1.0; m_ratios[1] = 0.7; m_ratios[2] = 0.4;
      m_useFixedLot = true;
      m_fixedLots = 0.03;
      m_adaptiveEquitySizing = true;
      m_maxSpreadAtrRatio = 0.15;
      m_enableSrExit = true;
      m_srExitOverride = "";
      m_lastCloseFailLog = 0;
     }

   void SetModuleBus(CModuleBus *bus) { m_bus = bus; }

   void ConfigureBrokerFillingMode()
     {
      ConfigureTrade(m_trade);
     }

   void ConfigureTrade(CTrade &t)
     {
      t.SetExpertMagicNumber(m_magic);
      long filling = SymbolInfoInteger(_Symbol, SYMBOL_FILLING_MODE);
      if((filling & SYMBOL_FILLING_FOK) != 0)
         t.SetTypeFilling(ORDER_FILLING_FOK);
      else if((filling & SYMBOL_FILLING_IOC) != 0)
         t.SetTypeFilling(ORDER_FILLING_IOC);
      else
         t.SetTypeFilling(ORDER_FILLING_RETURN);
     }

   // Public accessors & sizing helpers for plug-and-play ExitManager / PyramidManager
   CTradeEventSink *SinkPtr() const             { return m_sink; }
   long             Magic() const               { return m_magic; }
   int              OpenCount()                 { return CountOwn(); }
   string           EntryModeStr()              { return CurrentEntryModeStr(); }
   double           LastEntryPrice() const      { return m_lastEntryPrice; }
   void             SetLastEntryPrice(double v) { m_lastEntryPrice = v; }
   void             SetAddsAllowed(bool v)      { m_addsAllowed = v; }
   void             SetProfitTargetPct(double v){ if(v >= 0.0) m_targetPct = v; }
   void             SetFixedSizing(bool useFixed, double lots = 0.03) { m_useFixedLot = useFixed; m_fixedLots = lots; }
   void             SetAdaptiveEquitySizing(bool enabled, double maxSpreadAtrRatio = 0.15)
     {
      m_adaptiveEquitySizing = enabled;
      if(maxSpreadAtrRatio >= 0.0) m_maxSpreadAtrRatio = maxSpreadAtrRatio;
     }
   void             SetSrExit(bool enable)            { m_enableSrExit = enable; }
   void             SetSrExitOverride(string v)       { if(v == "off" || v == "on" || v == "") m_srExitOverride = v; }
   bool             SrExitEnforced() const
     {
      if(m_srExitOverride == "off") return false;
      if(m_srExitOverride == "on")  return true;
      return m_enableSrExit;
     }

   bool CheckSpreadWithinAtrBudget(double atr_value, string &why)
     {
      return SpreadWithinAtrBudget(atr_value, why);
     }

   double ComputeAdd1Volume(bool medVpScale)
     {
      double eqNow = AccountInfoDouble(ACCOUNT_EQUITY);
      double vol = m_adaptiveEquitySizing ? AdaptivePyramidAddLots(eqNow) : ClampToVolume(0.04);
      return medVpScale ? ClampToVolume(vol * 0.75) : vol;
     }

   double ComputeAdd2Volume(bool medVpScale)
     {
      double eqNow = AccountInfoDouble(ACCOUNT_EQUITY);
      double vol = m_adaptiveEquitySizing ? AdaptivePyramidAdd2Lots(eqNow) : ClampToVolume(0.03);
      return medVpScale ? ClampToVolume(vol * 0.67) : vol;
     }

   double ComputeBoosterVolume()
     {
      double eqNow = AccountInfoDouble(ACCOUNT_EQUITY);
      double vol = m_adaptiveEquitySizing
                   ? AdaptiveBaseLots(eqNow)
                   : ClampToVolume((m_fixedLots > 0.0) ? m_fixedLots : 0.03);
      double balNow = AccountInfoDouble(ACCOUNT_BALANCE);
      double minFloor = (balNow >= 200.0) ? 0.03 : ((balNow > 100.0) ? 0.02 : 0.01);
      if(vol > 0.0 && vol < minFloor)
         vol = ClampToVolume(minFloor);
      return vol;
     }

   // Public GV key accessors shared with ExitManager & PyramidManager (100% restart-safe)
   string PeakKeyPub()              { return PeakKey(); }
   string TrailBarKeyPub()          { return TrailBarKey(); }
   string BarPeakKeyPub()           { return BarPeakKey(); }
   string RetraceBarKeyPub()        { return RetraceBarKey(); }
   string LastEntryPriceKeyPub()    { return LastEntryPriceKey(); }
   string BreakevenLockedKeyPub()   { return BreakevenLockedKey(); }
   string PyramidLockedKeyPub()     { return PyramidLockedKey(); }
   void   SetPyramidLocked(bool locked) { GlobalVariableSet(PyramidLockedKey(), locked ? 1.0 : 0.0); }
   bool   IsPyramidLocked()         { return (GlobalVariableGet(PyramidLockedKey()) >= 0.5); }

   // Detects broker SL/BE/TP closes on a tick BEFORE OnTradeTransaction fires:
   // stamps LastExitTime() immediately and clears stale BE/pyramid-lock GVs so
   // CheckContinuousEntry() cannot bypass cooldown or re-enter on the exit tick.
   bool DetectExternalCloseTransition()
     {
      int cur = CountOwn();
      bool justClosed = (m_prevOpenCount > 0 && cur == 0);
      m_prevOpenCount = cur;
      if(justClosed)
        {
         m_lastExternalCloseWasBe = (GlobalVariableGet(BreakevenLockedKey()) >= 0.5);
         RecordExitTime();
         GlobalVariableSet(BreakevenLockedKey(), 0.0);
         GlobalVariableSet(PyramidLockedKey(), 0.0);
         GlobalVariableSet(FibExtArmedKey(), 0.0);
         GlobalVariableSet(FibExtPeakKey(), 0.0);
         GlobalVariableSet(BoosterTicketKey(), 0.0);
         return true;
        }
      return false;
     }
   bool ConsumeLastExternalCloseWasBe()
     {
      bool v = m_lastExternalCloseWasBe;
      m_lastExternalCloseWasBe = false;
      return v;
     }
   void ArmBeBreakoutReentry(ENUM_SIGNAL dir, double peakPrice)
     {
      if((dir != SIGNAL_BUY && dir != SIGNAL_SELL) || peakPrice <= 0.0) return;
      GlobalVariableSet(SrReentryArmedKey(), 2.0);
      GlobalVariableSet(SrExitPriceKey(), peakPrice);
      GlobalVariableSet(SrReentryDirKey(), (double)dir);
      PrintFormat("TradeManager: [Module 2: Reentry] 🎯 BE Breakout Re-Entry ARMED for %s past peak %.2f",
                  SignalToString(dir), peakPrice);
     }
   bool IsBeBreakoutArmed()         { return (GlobalVariableGet(SrReentryArmedKey()) >= 1.5); }
   void ClearBreakoutReentry()      { GlobalVariableSet(SrReentryArmedKey(), 0.0); }
   string BankerHarvestedKeyPub()   { return BankerHarvestedKey(); }
   string RatchetStepKeyPub()       { return RatchetStepKey(); }
   string Add1TicketKeyPub()        { return Add1TicketKey(); }
   string Add1EntryKeyPub()         { return Add1EntryKey(); }
   string Add1FiredKeyPub()         { return Add1FiredKey(); }
   string Add2TicketKeyPub()        { return Add2TicketKey(); }
   string Add2EntryKeyPub()         { return Add2EntryKey(); }
   string Add2FiredKeyPub()         { return Add2FiredKey(); }
   string BoosterTicketKeyPub()     { return BoosterTicketKey(); }
   string SrWatcherArmedKeyPub()    { return SrWatcherArmedKey(); }
   string SrWatcherPeakKeyPub()     { return SrWatcherPeakKey(); }
   string SrWatcherFarKeyPub()      { return SrWatcherFarKey(); }
   string SrM15WatcherArmedKeyPub() { return SrM15WatcherArmedKey(); }
   string SrM15WatcherPeakKeyPub()  { return SrM15WatcherPeakKey(); }
   string SrM15WatcherFarKeyPub()    { return SrM15WatcherFarKey(); }
   string SrM15WatcherArmBarKeyPub() { return SrM15WatcherArmBarKey(); }
   string SrM15WatcherStallKeyPub()  { return SrM15WatcherStallKey(); }
   string SrM15WatcherEvalBarKeyPub(){ return SrM15WatcherEvalBarKey(); }
   string SrM15WatcherWallPxKeyPub() { return SrM15WatcherWallPxKey(); }
   double InitialR()                { return GlobalVariableGet(InitialRKey()); }
   string SrExitPriceKeyPub()       { return SrExitPriceKey(); }
   string SrReentryArmedKeyPub()    { return SrReentryArmedKey(); }
   string SrReentryDirKeyPub()      { return SrReentryDirKey(); }
   string FibExtArmedKeyPub()       { return FibExtArmedKey(); }
   string FibExtPeakKeyPub()        { return FibExtPeakKey(); }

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

   ENUM_SIGNAL BasketDirection()
     {
      long t = OwnType();
      if(t == POSITION_TYPE_BUY)  return SIGNAL_BUY;
      if(t == POSITION_TYPE_SELL) return SIGNAL_SELL;
      return SIGNAL_NONE;
     }

   bool CloseTicket(ulong tk)
     {
      if(tk <= 0) return false;
      bool ok = CloseFilled(m_trade.PositionClose(tk));
      if(ok && CountOwn() == 0)
         RecordExitTime();
      return ok;
     }

   bool CheckSrBreakoutReentry(double atr_value, bool conditionStillTrue, ENUM_SIGNAL &outSig, double &outSl, double &outExitPx,
                               double minBreakBufAtr = 0.0, double minBodyRatio = 0.0, double minClearPrice = 0.0)
     {
      return CReentryModule::CheckSrBreakoutReentry(
         atr_value, conditionStillTrue,
         SrReentryArmedKey(), SrExitPriceKey(), SrReentryDirKey(), InitialRKey(),
         outSig, outSl, outExitPx, LastExitTime(),
         minBreakBufAtr, minBodyRatio, minClearPrice);
     }

   bool IsWaveStopped(long waveId)
     {
      if(waveId <= 0) return false;
      return ((long)GlobalVariableGet(LastStoppedWaveKey()) == waveId);
     }

   // Returns the canonical 6-wall label (e.g. "H4.R3", "H1.R2", "M15.S1") currently armed
   // by the live ExitRide S/R watcher for an open basket, or "" when no watcher is armed.
   string ActiveSrWatcherLabel()
     {
      long ptype = OwnType();
      if(ptype < 0) return "";
      bool isBuy = (ptype == POSITION_TYPE_BUY);
      double srArmed = GlobalVariableGet(SrWatcherArmedKey());
      if(srArmed >= 3.5) return isBuy ? "H4.R3" : "H4.S3";
      if(srArmed >= 2.5) return isBuy ? "H1.R2" : "H1.S2";
      double m15Armed = GlobalVariableGet(SrM15WatcherArmedKey());
      if(m15Armed >= 0.5) return isBuy ? "M15.R1" : "M15.S1";
      return "";
     }

   bool MoveStopsTight(string &detail)
     {
      long ptype = OwnType();
      if(ptype < 0) { detail = "nothing open"; return false; }
      bool isBuy = (ptype == POSITION_TYPE_BUY);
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
            Print("TradeManager: move_sl failed #", tk, " sl ", DoubleToString(newSl, _Digits),
                  " retcode ", m_trade.ResultRetcode());
        }
      if(moved > 0)
        {
         detail = StringFormat("SL → %s (%d of %d legs)", DoubleToString(newSl, _Digits), moved, total);
         return true;
        }
      detail = (total > 0) ? "SL already tighter than current price" : "nothing open";
      return false;
     }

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
         if(MathAbs(curSl - newSl) < _Point * 0.5) { moved++; continue; }
         if(m_trade.PositionModify(tk, newSl, PositionGetDouble(POSITION_TP)))
            moved++;
         else
            Print("TradeManager: move_sl_px failed #", tk, " sl ", DoubleToString(newSl, _Digits),
                  " retcode ", m_trade.ResultRetcode());
        }
      if(moved > 0)
        {
         detail = StringFormat("SL → %s (%d of %d legs)", DoubleToString(newSl, _Digits), moved, total);
         return true;
        }
      detail = (total > 0) ? "broker rejected SL modify" : "nothing open";
      return false;
     }

   // Profit-direction-only stop tightener for progressive Fib SL ratchets (never widens an existing SL).
   bool TightenStopsToPrice(double targetSl, string &detail)
     {
      long ptype = OwnType();
      if(ptype < 0 || targetSl <= 0.0) { detail = "nothing open"; return false; }

      bool isBuy = (ptype == POSITION_TYPE_BUY);
      double minPts = MathMax((double)SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL), 10.0);
      double px = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                        : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double newSl = NormalizeDouble(targetSl, _Digits);
      if(isBuy && newSl >= px - minPts * _Point) return false;
      if(!isBuy && newSl <= px + minPts * _Point) return false;

      int moved = 0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk == 0 || PositionGetInteger(POSITION_MAGIC) != m_magic ||
            PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         double curSl = PositionGetDouble(POSITION_SL);
         bool improves = isBuy ? (newSl > curSl + _Point * 1.5)
                               : (curSl <= 0.0 || newSl < curSl - _Point * 1.5);
         if(!improves) continue;
         if(m_trade.PositionModify(tk, newSl, PositionGetDouble(POSITION_TP)))
            moved++;
        }
      if(moved > 0)
        {
         detail = StringFormat("Fib SL tightened -> %s (%d legs)", DoubleToString(newSl, _Digits), moved);
         return true;
        }
      return false;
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
           { if(CloseFilled(m_trade.PositionClosePartial(tk, halfVol))) closed++; }
         else if(vol > 0)
           { if(CloseFilled(m_trade.PositionClose(tk))) closed++; }
        }
      if(closed > 0) { detail = StringFormat("closed 50%% on %d legs", closed); return true; }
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
      if(moved > 0) { detail = StringFormat("SL moved to Breakeven (%d of %d legs)", moved, total); return true; }
      detail = (total > 0) ? "SL already at or past breakeven" : "nothing open";
      return false;
     }

   void CloseAll(string reason)
     {
      long ptype = OwnType();
      string entryModeStr = CurrentEntryModeStr();
      int attempted = 0;
      int closedCount = 0;
      double closedLots = 0.0;
      double closedProfit = 0.0;
      uint lastRetcode = 0;
      string lastRetDesc = "";

      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
            PositionGetString(POSITION_SYMBOL) == _Symbol)
           {
            attempted++;
            double vol   = PositionGetDouble(POSITION_VOLUME);
            double legPl = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
            if(CloseFilled(m_trade.PositionClose(tk)))
              {
               closedCount++;
               closedLots   += vol;
               closedProfit += legPl;
              }
            else
              {
               lastRetcode = m_trade.ResultRetcode();
               lastRetDesc = m_trade.ResultRetcodeDescription();
              }
           }
        }

      int remaining = CountOwn();
      if(attempted > 0 && closedCount == 0 && remaining > 0)
        {
         datetime nowT = TimeCurrent();
         if(lastRetcode != TRADE_RETCODE_MARKET_CLOSED || (nowT - m_lastCloseFailLog) >= 60)
           {
            m_lastCloseFailLog = nowT;
            PrintFormat("TradeManager: CloseAll failed (0/%d closed, retcode=%u %s) — keeping basket state (%s)",
                        attempted, lastRetcode, lastRetDesc, reason);
           }
         return;
        }

      if(remaining == 0)
        {
         GlobalVariableSet(PeakKey(), 0);
         GlobalVariableSet(TrailBarKey(), 0);
         GlobalVariableSet(BarPeakKey(), 0);
         GlobalVariableSet(RetraceBarKey(), 0);
         GlobalVariableSet(PeakAdvanceKey(), 0);
         GlobalVariableSet(LastEntryPriceKey(), 0);
         GlobalVariableSet(BreakevenLockedKey(), 0);
         GlobalVariableSet(PyramidLockedKey(), 0);
         m_prevOpenCount = 0;
         GlobalVariableSet(Add1TicketKey(), 0);
         GlobalVariableSet(Add1EntryKey(), 0);
         GlobalVariableSet(Add1FiredKey(), 0);
         GlobalVariableSet(Add2TicketKey(), 0);
         GlobalVariableSet(Add2EntryKey(), 0);
         GlobalVariableSet(Add2FiredKey(), 0);
         GlobalVariableSet(BoosterTicketKey(), 0);
         GlobalVariableSet(FibExtArmedKey(), 0);
         GlobalVariableSet(FibExtPeakKey(), 0);
         m_lastEntryPrice = 0.0;
         m_lastCloseFailLog = 0;
         if(closedCount > 0)
           {
            RecordExitTime();
            Print("TradeManager: closed all (", reason, ")");
           }
        }
      else
        {
         PrintFormat("TradeManager: partial CloseAll (%d/%d closed, %d remaining, retcode=%u %s) — (%s)",
                     closedCount, attempted, remaining, lastRetcode, lastRetDesc, reason);
        }

      if(ptype != -1 && closedCount > 0)
        {
         ENUM_SIGNAL sdir = (ptype == POSITION_TYPE_BUY) ? SIGNAL_BUY : SIGNAL_SELL;
         string dir = (ptype == POSITION_TYPE_BUY) ? "BUY" : "SELL";
         double price = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                     : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
         bool isFinal = (remaining == 0);
         if(m_sink != NULL)
            m_sink.OnTradeEvent("close", dir, closedLots, price, 0.0, reason, 0, closedProfit, 0.0,
                                isFinal, entryModeStr);
         if(isFinal && m_bus != NULL)
            m_bus.EmitSimple(EVT_TRADE_CLOSED, "trade_manager", sdir, ActiveWaveId(), price, closedProfit, "CLOSE_ALL", reason);
        }
     }

   double AddsProfit(ulong oldestTk)
     {
      double total = 0.0;
      for(int i = PositionsTotal() - 1; i >= 0; i--)
        {
         ulong tk = PositionGetTicket(i);
         if(tk == 0 || tk == oldestTk) continue;
         if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         if(PositionGetInteger(POSITION_MAGIC) != m_magic) continue;
         total += PositionGetDouble(POSITION_PROFIT)
                + PositionGetDouble(POSITION_SWAP);
        }
      return total;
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
            if(CloseFilled(m_trade.PositionClose(tk)))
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
         GlobalVariableSet(BoosterTicketKey(), 0);
         PrintFormat("TradeManager: closed %d pyramid add leg(s) only (%s) — base #%I64u kept open",
                     closed, reason, oldestTk);
        }
      return closed;
     }

   bool PeelNewestAdd(string reason, bool onlyIfProfitable = false)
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
      string clearKey = "", slotLabel = "";
      if(add2Tk > 0 && add2Tk != oldestTk && PositionSelectByTicket(add2Tk) &&
         PositionGetInteger(POSITION_MAGIC) == m_magic && PositionGetString(POSITION_SYMBOL) == _Symbol)
        { targetTk = add2Tk; clearKey = Add2TicketKey(); slotLabel = "Add #2"; }
      else if(add1Tk > 0 && add1Tk != oldestTk && PositionSelectByTicket(add1Tk) &&
              PositionGetInteger(POSITION_MAGIC) == m_magic && PositionGetString(POSITION_SYMBOL) == _Symbol)
        { targetTk = add1Tk; clearKey = Add1TicketKey(); slotLabel = "Add #1"; }
      if(targetTk == 0) return false;

      long ptype = PositionGetInteger(POSITION_TYPE);
      string dir = (ptype == POSITION_TYPE_BUY) ? "BUY" : "SELL";
      double px  = (ptype == POSITION_TYPE_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                                : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double v   = PositionGetDouble(POSITION_VOLUME);
      double pl  = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
      if(onlyIfProfitable && pl <= 0.0)
         return false;
      if(CloseFilled(m_trade.PositionClose(targetTk)))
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
         if(!opposite) return false;
         CloseAll("reversal");
         if(CountOwn() > 0)
           { Print("TradeManager: reversal aborted — close incomplete, still ", CountOwn(), " open"); return false; }
         wasReversal = true;
        }
      string why;
      if(!skipRiskGate && !m_risk.CanEnter(why, newsOverride)) { Print("Entry blocked: ", why); return false; }
      if(!newsOverride && !SpreadWithinAtrBudget(atr_value, why))
        { Print("TradeManager: Entry blocked — ", why); return false; }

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
      double equityNow      = AccountInfoDouble(ACCOUNT_EQUITY);
      double lots = 0.0;
      if(effectiveEntryMode == 2)
        {
         double targetLots = m_adaptiveEquitySizing
                             ? AdaptiveBaseLots(equityNow)
                             : ((m_fixedLots > 0.0) ? m_fixedLots : (fixedLots > 0.0 ? fixedLots : 0.03));
         targetLots *= effLotScale;
         double minAllowed = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
         if(minAllowed <= 0) minAllowed = 0.01;
         lots = ClampToVolume(MathMax(targetLots, minAllowed));
        }
      else if(effectiveEntryMode == 1)
        {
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
        }
      double balanceNow   = AccountInfoDouble(ACCOUNT_BALANCE);
      double minBaseFloor = (balanceNow >= 200.0) ? 0.03 : ((balanceNow > 100.0) ? 0.02 : 0.01);
      if(lots > 0.0 && lots < minBaseFloor)
         lots = ClampToVolume(minBaseFloor);
      if(lots <= 0) return false;

      ulong t0 = GetTickCount64();
      bool ok = (sig == SIGNAL_BUY) ? m_trade.Buy(lots, _Symbol, 0, sl, 0.0)
                                    : m_trade.Sell(lots, _Symbol, 0, sl, 0.0);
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
         GlobalVariableSet(SrM15WatcherArmBarKey(), 0);
         GlobalVariableSet(SrM15WatcherStallKey(), 0);
         GlobalVariableSet(SrM15WatcherEvalBarKey(), 0);
         GlobalVariableSet(SrM15WatcherWallPxKey(), 0);
         GlobalVariableSet(SrReentryArmedKey(), 0);
         GlobalVariableSet(FibExtArmedKey(), 0);
         GlobalVariableSet(FibExtPeakKey(), 0);
         GlobalVariableSet(TpAlertKey(), 0);
         double initialR = MathAbs(fillPrice - sl);
         if(initialR <= 0.0) initialR = atr_value;
         GlobalVariableSet(InitialRKey(), initialR);
         GlobalVariableSet(BankerHarvestedKey(), 0);
         GlobalVariableSet(RatchetStepKey(), 0);
         GlobalVariableSet(PartialTakenKey(), 0);
         GlobalVariableSet(BreakevenLockedKey(), 0);
         GlobalVariableSet(PyramidLockedKey(), 0);
         m_prevOpenCount = CountOwn();
         GlobalVariableSet(Add1TicketKey(), 0);
         GlobalVariableSet(Add1EntryKey(), 0);
         GlobalVariableSet(Add1FiredKey(), 0);
         GlobalVariableSet(Add2TicketKey(), 0);
         GlobalVariableSet(Add2EntryKey(), 0);
         GlobalVariableSet(Add2FiredKey(), 0);
         GlobalVariableSet(BoosterTicketKey(), 0);
         GlobalVariablesFlush();

         string dir = (sig == SIGNAL_BUY) ? "BUY" : "SELL";
         string openReason = (customReason != "") ? customReason : (wasReversal ? "reversal" : ("signal " + dir));
         if(probationLots > 0.0) openReason += " [probation 0.02]";
         if(m_sink != NULL)
           {
            m_sink.OnTradeEvent("open", dir, lots, fillPrice, sl, openReason,
                                (long)m_trade.ResultOrder(), 0.0,
                                (effectiveEntryMode == 0) ? BasketTargetPrice() : 0.0,
                                true, CurrentEntryModeStr(),
                                slippagePts, (int)execMs, price);
           }
         if(m_bus != NULL)
            m_bus.EmitSimple(EVT_TRADE_OPENED, "trade_manager", sig, ActiveWaveId(), fillPrice, lots, "OPEN", openReason);
        }
      return ok;
     }

   void RecoverBasketStateIfNeeded()
     {
      if(m_lastEntryPrice <= 0.0)
        {
         double gvPx = GlobalVariableGet(LastEntryPriceKey());
         if(gvPx > 0.0)
            m_lastEntryPrice = gvPx;
         else
           {
            datetime newestTime = 0; double newestPx = 0.0;
            for(int i = PositionsTotal() - 1; i >= 0; i--)
              {
               ulong tk = PositionGetTicket(i);
               if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
                  PositionGetString(POSITION_SYMBOL) == _Symbol)
                 {
                  datetime t = (datetime)PositionGetInteger(POSITION_TIME);
                  if(newestTime == 0 || t > newestTime)
                    { newestTime = t; newestPx = PositionGetDouble(POSITION_PRICE_OPEN); }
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
         datetime oldestTime = 0; double oldestPx = 0.0, oldestSl = 0.0;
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
                  oldestPx   = PositionGetDouble(POSITION_PRICE_OPEN);
                  oldestSl   = PositionGetDouble(POSITION_SL);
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

      if(CountOwn() > 1 && GlobalVariableGet(Add1TicketKey()) <= 0.0 && GlobalVariableGet(Add1FiredKey()) < 0.5 && GlobalVariableGet(BoosterTicketKey()) <= 0.5)
        {
         ulong tks[]; double pxs[]; int cnt = 0;
         for(int i = PositionsTotal() - 1; i >= 0; i--)
           {
            ulong tk = PositionGetTicket(i);
            if(tk > 0 && PositionGetInteger(POSITION_MAGIC) == m_magic &&
               PositionGetString(POSITION_SYMBOL) == _Symbol)
              {
               cnt++;
               ArrayResize(tks, cnt); ArrayResize(pxs, cnt);
               tks[cnt - 1] = tk;
               pxs[cnt - 1] = PositionGetDouble(POSITION_PRICE_OPEN);
              }
           }
         for(int i = 1; i < cnt; i++)
           {
            ulong tk = tks[i]; double px = pxs[i];
            int j = i - 1;
            while(j >= 0 && tks[j] > tk) { tks[j + 1] = tks[j]; pxs[j + 1] = pxs[j]; j--; }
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

   // Extracts active basket telemetry (recovers state after restarts) for ExitManager & PyramidManager
   bool PrepareBasketSnapshot(double atr_value, bool &outIsBuy, double &outCurrentPx,
                              ulong &outOldestTk, double &outOldestOpenPx, double &outOldestSl,
                              double &outTotalAdv, int &outOpenCount)
     {
      outOpenCount = CountOwn();
      if(outOpenCount == 0) return false;
      RecoverBasketStateIfNeeded();

      long ptype = OwnType();
      if(ptype < 0) return false;
      outIsBuy     = (ptype == POSITION_TYPE_BUY);
      outCurrentPx = outIsBuy ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);

      outOldestTk = 0; outOldestOpenPx = 0.0; outOldestSl = 0.0;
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
               oldestTime      = t;
               outOldestTk     = tk;
               outOldestOpenPx = PositionGetDouble(POSITION_PRICE_OPEN);
               outOldestSl     = PositionGetDouble(POSITION_SL);
              }
           }
        }
      if(outOldestTk == 0 || outOldestOpenPx <= 0.0) return false;
      double initR = GlobalVariableGet(InitialRKey());
      if(initR <= 0.0 && outOldestSl > 0.0) initR = MathAbs(outOldestOpenPx - outOldestSl);
      if(initR <= 0.0 && atr_value > 0.0)   initR = atr_value;
      if(initR <= 0.0) return false;

      outTotalAdv = outIsBuy ? (outCurrentPx - outOldestOpenPx) : (outOldestOpenPx - outCurrentPx);
      return true;
     }

   void LockRunnerAtBreakeven()
     {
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
            double openPx = PositionGetDouble(POSITION_PRICE_OPEN);
            if(openPx <= 0.0) continue;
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

   string   WaveIdKey()       { return "XAU_WAVE_ID_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   long     ActiveWaveId()    { return (long)GlobalVariableGet(WaveIdKey()); }
   long     LastStoppedWave() { return (long)GlobalVariableGet(LastStoppedWaveKey()); }
   datetime LastSlTime()      { return (datetime)(long)GlobalVariableGet(LastSlTimeKey()); }
   datetime LastExitTime()    { return (datetime)(long)GlobalVariableGet(LastExitTimeKey()); }
   void     SetActiveWave(long waveId) { GlobalVariableSet(WaveIdKey(), (double)waveId); }
   void     RecordExitTime()  { GlobalVariableSet(LastExitTimeKey(), (double)TimeCurrent()); }
   void     RecordStoppedWave(long waveId)
     {
      GlobalVariableSet(LastStoppedWaveKey(), (double)waveId);
      GlobalVariableSet(LastSlTimeKey(), (double)TimeCurrent());
      GlobalVariableSet(LastExitTimeKey(), (double)TimeCurrent());
      if(m_bus != NULL)
         m_bus.EmitSimple(EVT_TRADE_SL_HIT, "trade_manager", BasketDirection(), waveId, 0.0, 0.0, "SL", "stop-loss hit");
     }
  };
#endif
