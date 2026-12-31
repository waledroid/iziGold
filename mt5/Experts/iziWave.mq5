#property copyright "iziWave"
#property version   "2.00"
#property strict

#include <iziWave/Strategy.mqh>
#include <iziWave/Alerts.mqh>
#include <iziWave/AiApi.mqh>
#include <iziWave/UiApi.mqh>
#include <iziWave/SignalManager.mqh>
#include <iziWave/NewsGuard.mqh>
#include <iziWave/RiskManager.mqh>
#include <iziWave/TradeManager.mqh>
#include <iziWave/TradeBoxes.mqh>
#include <iziWave/SrZones.mqh>
#include <iziWave/SrBoxes.mqh>
#include <iziWave/StrategyRegistry.mqh>
#include <iziWave/Strategies/HalfTrendEma.mqh>
#include <iziWave/ChartPanels.mqh>
#include <iziWave/Reconciler.mqh>
#include <iziWave/UiSink.mqh>
#include <iziWave/VolumeProfile.mqh>
#include <iziWave/ChartHud.mqh>
#include <iziWave/ChartWorkspace.mqh>
#include <iziWave/CommandDispatcher.mqh>
#include <iziWave/EntryPipeline/EntryPipeline.mqh>
// Central Wave Info Hub, Pub/Sub Module Bus & Plug-and-Play Subscriber Modules
#include <iziWave/Core/WaveInfoModule.mqh>
#include <iziWave/Modules/DecisionManager.mqh>
#include <iziWave/Modules/ExitManager.mqh>
#include <iziWave/Modules/PyramidManager.mqh>
#include <iziWave/Modules/RegimeManager.mqh>
#include <iziWave/Modules/VisualsModule.mqh>
#include <iziWave/Modules/FibEngineModule.mqh>

enum ENUM_EXEC_MODE  { EXEC_MANUAL, EXEC_AUTO };
enum ENUM_ENTRY_MODE { ENTRY_ADR = 0, ENTRY_FIXED = 1, ENTRY_HYBRID = 2 };

input ENUM_EXEC_MODE  ExecutionMode          = EXEC_AUTO;
input bool            AllowLiveTrading       = true;
input ENUM_TIMEFRAMES TradeTimeframe         = PERIOD_M15;
input string          ApiUrl                 = "http://127.0.0.1:9000/analyze";
input int             ApiTimeoutMs           = 3000;
input string          UiBaseUrl              = "http://127.0.0.1:9000";
input ENUM_XAU_TRANSPORT TransportMode       = XAU_TRANSPORT_AUTO;
input int             HeartbeatSec           = 1;
input int             UiTimeoutMs            = 1000;
input double          RiskPerTradePct        = 1.0;
input double          MaxDrawdownPct         = 10.0;
input double          MaxDailyLossPct        = 3.0;
input bool            NewsGuardEnabled       = true;
input int             NewsBlackoutMin        = 30;
input bool            EnablePyramiding       = true;
input int             MaxPositions           = 3;
input double          AddTriggerATR          = 1.0;
input double          FirstAddTriggerATR     = 3.0;
input double          ProfitTargetPct        = 2.0;
input double          TrailLockPct           = 50;
input double          TrailActivateR         = 1.0;
input double          StopAtrMult            = 1.75;
input double          MaxSpreadPoints        = 500;
input int             TradingWindowStartHour = 4;
input int             TradingWindowEndHour   = 22;
input int             MaxDailyExposureMin    = 0;
input int             FlattenBeforeBreakMin  = 5;
input double          AdxTrendThreshold      = 10.0;
input bool            DebugFireTestSignal    = false;
input long            MagicNumber            = 20260729;
input bool            ApplyChartTheme        = true;
input bool            EnableAlertPopup       = false;
input ENUM_ENTRY_MODE EntryMode              = ENTRY_HYBRID;
input bool            UseFixedLot            = false;
input double          FixedLots              = 0.03;

input group "Trade Protection & S/R Wall Exit"
input bool            SrPyramidGuard         = true;
input double          SrPyramidRoomAtr       = 0.50;
input bool            EnableSrExit           = true;
input double          SrM15ExtMinAtr         = 2.50; // fallback min trade advance (x ATR) when wave swing start is unavailable
input double          SrM15WaveMinAtr        = 2.0;  // min full-wave ATR travel (from WaveInfo swing start) before M15 S/R wall activates (synced from config/strategy.json)
input double          SrClearanceMaxChaseAtr = 2.00;

input string          ActiveStrategy         = "iziGold15";

input group "Gold M5 (iziGold5)"
input int             HtAmplitude            = 4;
input int             EmaLength              = 50;
input int             ConfirmCloses          = 1;
input double          StopBufferATR          = 0.75;
input bool            CatchupEnabled         = true;
input int             CatchupMaxAgeBars      = 12;
input double          CatchupMaxChaseATR     = 1.0;
input bool            HtfConfirm             = true;
input ENUM_TIMEFRAMES HtfConfirmTf           = PERIOD_M15;
input int             HtfConfirmEma          = 50;
input bool            HtfChopOnly            = false;
input int             HtfChopBars            = 48;
input double          HtfChopEffMax          = 0.08;
input double          HtfConfirmBufferATR    = 2.0;
input bool            Ema200Confirm          = false;

input group "Gold M15 (iziGold15)"
input int             M15Amplitude           = 2;
input int             M15EmaLength           = 50;
input int             M15ConfirmCloses       = 1;
input double          M15ConfirmClearATR     = 0.3;
input double          M15StopBufferATR       = 1.75;
input bool            M15CatchupEnabled      = true;
input int             M15CatchupMaxAgeBars   = 12;
input double          M15CatchupMaxChaseATR  = 1.0;
input bool            M15Ema200Confirm       = false;
input bool            M15RsiConfirm          = true;
input bool            M15EnableAdds          = false;

input group "Bitcoin M5 (iziBit5)"
input int             Btc5Amplitude          = 4;
input int             Btc5EmaLength          = 50;
input int             Btc5ConfirmCloses      = 1;
input double          Btc5StopBufferATR      = 1.0;
input int             Btc5HtfConfirmEma      = 50;
input double          Btc5HtfConfirmBufferATR= 1.5;
input double          Btc5HtfChopEffMax      = 0.08;
input int             Btc5HtfChopBars        = 48;

input group "Bitcoin M15 (iziBit15)"
input int             Btc15Amplitude         = 2;
input int             Btc15EmaLength         = 50;
input int             Btc15ConfirmCloses     = 1;
input double          Btc15ConfirmClearATR   = 0.3;
input double          Btc15StopBufferATR     = 2.00;

input group "Wave Retracement Early Exit (Stage 6)"
input double          WaveRetraceEmaArmAtr   = 3.0;
input double          WaveRetraceEmaRetAtr   = 1.0;
input double          WaveRetraceCapArmAtr   = 5.0;
input double          WaveRetraceCapRetAtr   = 2.5;

input group "Adaptive Equity & Spread Sizing (Option A Ladder)"
input bool            AdaptiveEquitySizing   = true;
input double          MaxSpreadAtrRatio      = 0.15;

input group "Multi-Asset Coexistence & Auto-Spawn"
input bool            AutoSpawnBtcChart      = true;
input string          BtcPreferredSymbol     = "BTCUSD";
input ENUM_TIMEFRAMES BtcTimeframe           = PERIOD_M15;

input group "Chart Design & HUD"
input bool            ShowChartHud           = true;
input bool            ShowChartGrid          = false;
input bool            ShowWindowLines        = true;
input bool            ShowEma9               = false;
input bool            ShowEma21              = true;
input bool            ShowRsiPanel           = false;
input bool            ShowMacdPanel          = false;

input group "S/R Zones"
input bool            ShowSrBoxes            = true;
input bool            SrNearestOnly          = true;
input bool            SrEnforceEntry         = true;
input int             SrMaxSpanBars          = 40;
input double          SrVisualMaxHeightPts   = 250;
input string          SrTiers                = "H4,H1";
input double          SrRoomAtr              = 0.3;
input int             SrPivotWing            = 3;
input double          SrMinHeightAtr         = 0.05;
input double          SrMaxHeightAtr         = 0.20;
input double          SrMergeAtr             = 0.50;
input double          SrBreakAtr             = 0.25;
input int             SrKeepPerRole          = 3;
input int             SrLookbackH4           = 300;
input int             SrLookbackH1           = 400;
input int             SrLookbackM15          = 400;

input group "Volume Profile (VPVR)"
input bool            ShowVolumeProfile      = true;
input bool            ShowVpRails            = true;
input ENUM_VP_ANCHOR  VpAnchor               = VP_ANCHOR_RIGHT_MARGIN;
input ENUM_VP_THEME   VpTheme                = VP_THEME_INSTITUTIONAL;
input bool            VpShowDelta            = false;
input int             VpLookbackBars         = 100;
input int             VpBins                 = 28;
input double          VpValueAreaPct         = 0.70;
input int             VpMaxBarWidth          = 7;

// --- Core Infrastructure & Plug-and-Play Modules ---
CStrategyRegistry g_registry;
CHalfTrendEmaStrategy *g_m15StratPtr = NULL;
CAlerts           g_alerts;
CAiApi            g_api;
CUiApi            g_ui;
CTransport        g_transport;
CSignalManager    g_sm;
CNewsGuard        g_news;
CEntryPipeline    g_entryPipeline;
CRiskManager      g_risk;
CTradeManager     g_trades;
CTradeBoxes       g_tradeBoxes;
CVolumeProfile    g_volumeProfile;
CChartHud         g_hud;
CChartPanels      g_chartPanels;
CSrZoneSet        g_srZones;
CSrBoxes          g_srBoxes;
CUiSink           g_uiSink;
CReconciler       g_recon;
CChartWorkspace   g_workspace;

// Central Wave Info Hub, Pub/Sub Module Bus & Registered Subscriber Modules
CWaveInfoModule   g_waveInfo;
CModuleBus        g_bus;
CFibEngineModule  g_fibEngine;
CDecisionManager  g_decision;
CExitManager      g_exitMgr;
CPyramidManager   g_pyramidMgr;
CRegimeManager    g_regimeMgr;
CVisualsModule    g_visuals;

int               g_atrHandle         = INVALID_HANDLE;
bool              g_isTradingChart    = true;
ENUM_TIMEFRAMES   g_configuredTradeTf = PERIOD_M15;
datetime          g_lastBar           = 0;
bool              g_startupSynced     = false;
datetime          g_lastFlattenDay    = 0;
bool              g_debugFired        = false;
string            g_pendingSwitch     = "";
ENUM_EXEC_MODE    g_execMode          = EXEC_MANUAL;
ENUM_ENTRY_MODE   g_entryMode         = ENTRY_ADR;
bool              g_agentPaused       = false;
int               g_heartbeatSec      = 0;
ulong             g_lastManageMs      = 0;
ulong             g_lastContEntryMs   = 0;

// Per-bar spread telemetry
int               g_sprSamples = 0;
double            g_sprMin = 0.0, g_sprMax = 0.0, g_sprSum = 0.0;
double            g_barSprMin = 0.0, g_barSprAvg = 0.0, g_barSprMax = 0.0;

// Single-instance guard
double g_instToken = 0.0;
string OwnerKey()  { return "XAU_OWNER_" + _Symbol + "_" + EnumToString(Period()); }
bool   IsOwner()   { return GlobalVariableGet(OwnerKey()) == g_instToken; }
bool HasOtherSameChart()
  {
   long cid = ChartFirst();
   while(cid >= 0)
     {
      if(cid != ChartID() && ChartSymbol(cid) == _Symbol && ChartPeriod(cid) == Period())
         return true;
      cid = ChartNext(cid);
     }
   return false;
  }
void ClaimOwnership()
  {
   MathSrand((int)GetMicrosecondCount() + (int)ChartID());
   g_instToken = (double)((long)GetMicrosecondCount() % 1000000000) * 32768.0
                 + (double)MathRand() + 1.0;
   GlobalVariableSet(OwnerKey(), g_instToken);
  }

void SampleSpread(double pts)
  {
   if(g_sprSamples == 0) { g_sprMin = pts; g_sprMax = pts; g_sprSum = 0.0; }
   if(pts < g_sprMin) g_sprMin = pts;
   if(pts > g_sprMax) g_sprMax = pts;
   g_sprSum += pts;
   g_sprSamples++;
  }

void RollSpreadBar()
  {
   if(g_sprSamples > 0)
     {
      g_barSprMin = g_sprMin;
      g_barSprAvg = g_sprSum / g_sprSamples;
      g_barSprMax = g_sprMax;
     }
   else { g_barSprMin = 0.0; g_barSprAvg = 0.0; g_barSprMax = 0.0; }
   g_sprSamples = 0;
  }

void ResolveTradingRole()
  {
   g_configuredTradeTf = TradeTimeframe;
   if(StringFind(ActiveStrategy, "15") >= 0)      g_configuredTradeTf = PERIOD_M15;
   else if(StringFind(ActiveStrategy, "5") >= 0)  g_configuredTradeTf = PERIOD_M5;
   g_isTradingChart = (Period() == g_configuredTradeTf);
  }

void SyncAtrToActiveLane()
  {
   ENUM_TIMEFRAMES tf = g_isTradingChart ? g_configuredTradeTf : Period();
   CStrategy *active = g_registry.Active();
   if(active != NULL && active.TradeTf() != PERIOD_CURRENT) tf = active.TradeTf();
   g_atrHandle = iATR(_Symbol, tf, 14);
   PrintFormat("iziWave: ATR handle now %s (active lane %s)",
               StringSubstr(EnumToString(tf), 7), (active != NULL ? active.Id() : "none"));
  }

double GetSafeAtr()
  {
   ENUM_TIMEFRAMES tf = g_isTradingChart ? g_configuredTradeTf : Period();
   CStrategy *active = g_registry.Active();
   if(active != NULL && active.TradeTf() != PERIOD_CURRENT) tf = active.TradeTf();
   double atrBuf[];
   if(g_atrHandle == INVALID_HANDLE) g_atrHandle = iATR(_Symbol, tf, 14);
   if(g_atrHandle != INVALID_HANDLE)
     {
      if(CopyBuffer(g_atrHandle, 0, 1, 1, atrBuf) == 1 && atrBuf[0] > 0 && atrBuf[0] != EMPTY_VALUE) return atrBuf[0];
      if(CopyBuffer(g_atrHandle, 0, 2, 1, atrBuf) == 1 && atrBuf[0] > 0 && atrBuf[0] != EMPTY_VALUE) return atrBuf[0];
      g_atrHandle = iATR(_Symbol, tf, 14);
      if(g_atrHandle != INVALID_HANDLE && CopyBuffer(g_atrHandle, 0, 1, 1, atrBuf) == 1 && atrBuf[0] > 0 && atrBuf[0] != EMPTY_VALUE)
         return atrBuf[0];
     }
   double sumRange = 0.0; int cnt = 0;
   for(int k = 1; k <= 5; k++)
     {
      double r = iHigh(_Symbol, tf, k) - iLow(_Symbol, tf, k);
      if(r > 0.0) { sumRange += r; cnt++; }
     }
   return (cnt > 0) ? (sumRange / cnt) : (10 * _Point);
  }

void ApplyDarkTheme()
  {
   ChartSetInteger(0, CHART_MODE, CHART_CANDLES);
   ChartSetInteger(0, CHART_COLOR_BACKGROUND, C'19,23,34');
   ChartSetInteger(0, CHART_COLOR_FOREGROUND, C'168,178,196');
   ChartSetInteger(0, CHART_COLOR_GRID, C'42,46,57');
   ChartSetInteger(0, CHART_COLOR_CHART_UP, C'38,166,154');
   ChartSetInteger(0, CHART_COLOR_CHART_DOWN, C'239,83,80');
   ChartSetInteger(0, CHART_COLOR_CANDLE_BULL, C'38,166,154');
   ChartSetInteger(0, CHART_COLOR_CANDLE_BEAR, C'239,83,80');
   ChartSetInteger(0, CHART_COLOR_CHART_LINE, clrSilver);
   ChartSetInteger(0, CHART_COLOR_VOLUME, C'42,46,57');
   ChartSetInteger(0, CHART_SHOW_GRID, ShowChartGrid);
   ChartSetInteger(0, CHART_SHOW_VOLUMES, CHART_VOLUME_HIDE);
   ChartSetInteger(0, CHART_SHOW_PERIOD_SEP, false);
   ChartSetInteger(0, CHART_SCALE, 4);
   ChartSetInteger(0, CHART_SHIFT, true);
   ChartSetDouble(0, CHART_SHIFT_SIZE, 25.0);
   ChartSetInteger(0, CHART_AUTOSCROLL, false);
   ChartSetInteger(0, CHART_SHOW_TRADE_HISTORY, false);
   ObjectsDeleteAll(0, "autotrade #");
   ChartNavigate(0, CHART_END, 0);
   ChartRedraw();
  }

void SyncPipelineToComponents(bool renderVisuals = true);

void UpdateWaveInfo(double atrVal, bool isNewBar = false)
  {
   CStrategy *active = g_registry.Active();
   long wid = (active != NULL) ? active.WaveId() : 0;
   ENUM_SIGNAL tDir = (active != NULL) ? active.TrendDirection() : SIGNAL_NONE;
   bool hasSameDirPos = (g_trades.OpenCount() > 0 && tDir != SIGNAL_NONE && g_trades.BasketDirection() == tDir);
   g_waveInfo.Update(active, &g_srZones, g_entryPipeline.m_stage7,
                     atrVal, g_risk.GetCurrentAdx(),
                     hasSameDirPos,
                     g_trades.IsWaveStopped(wid), isNewBar);
   if(g_regimeMgr.ConsumePipelineDirty())
      SyncPipelineToComponents(false);
  }

void RenderVisuals(bool forceVp = false)
  {
   double atrVal = GetSafeAtr();
   UpdateWaveInfo(atrVal, false);
   string execStr  = (g_execMode == EXEC_AUTO) ? "AUTO" : "MANUAL";
   string entryStr = (g_entryMode == ENTRY_FIXED) ? StringFormat("FIXED %.2f", FixedLots)
                   : ((g_entryMode == ENTRY_HYBRID) ? "HYBRID" : "ADR");
   g_visuals.Render(g_registry.Active(), ActiveStrategy, execStr, entryStr,
                    g_isTradingChart, g_agentPaused, atrVal, forceVp);
  }

void BuildEntryContext(SEntryContext &ctx, CStrategy *active, double atrVal, bool newsOverride = false)
  {
   ctx.ResetOutputs();
   ctx.symbol           = _Symbol;
   ctx.tf               = (active != NULL && active.TradeTf() != PERIOD_CURRENT) ? active.TradeTf() : TradeTimeframe;
   ctx.isTradingChart   = g_isTradingChart;
   ctx.isAutoMode       = (g_execMode == EXEC_AUTO);
   ctx.agentPaused      = g_agentPaused;
   ctx.allowLiveTrading = AllowLiveTrading;
   ctx.newsOverride     = newsOverride;
   ctx.openCount        = g_trades.OpenCount();
   ctx.atrVal           = atrVal;
   ctx.currentBid       = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   ctx.currentAsk       = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   ctx.entryMode        = (int)g_entryMode;
   ctx.fixedLots        = FixedLots;
   ctx.strategy         = active;
   ctx.risk             = &g_risk;
   ctx.srZones          = &g_srZones;
   ctx.srTiers          = SrTiers;
   ctx.srRoomAtr        = SrRoomAtr;
  }

ENUM_VP_ENERGY SyncLiveVpState(ENUM_SIGNAL dir)
  {
   g_entryPipeline.m_stage7.RefreshSnapshot();
   ENUM_VP_ENERGY vpE = VP_ENERGY_HIGH;
   if(dir == SIGNAL_BUY || dir == SIGNAL_SELL)
     {
      double livePx = (dir == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                          : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      double sc = 1.0; bool allowPyr = true, hb = false; string w = "";
      vpE = g_entryPipeline.m_stage7.EvaluateEnergy(dir, livePx, g_risk.GetCurrentAdx(), false, sc, allowPyr, hb, w);
     }
   g_pyramidMgr.SetVolumeProfileState(
      g_entryPipeline.m_stage7.UseNoPocAdds(),
      g_entryPipeline.m_stage7.CurrentPoc(),
      (int)vpE);
   return vpE;
  }

void SyncPipelineToComponents(bool renderVisuals)
  {
   bool hasOverrides = (g_ui.LastEntryModules() != "");
   for(int i = 0; i < g_registry.Count(); i++)
     {
      CStrategy *st = g_registry.Get(i);
      if(st == NULL) continue;
      if(hasOverrides) g_entryPipeline.m_stage3.SyncStrategyOverrides(st);
      st.SetSrClearanceFlags(
         g_entryPipeline.m_stage4.m_srClearance.m_waveGuard.IsEnabled(),
         g_entryPipeline.m_stage4.m_srClearance.m_stopIntact.IsEnabled(),
         g_entryPipeline.m_stage4.m_srClearance.m_srClear.IsEnabled());
      st.SetCatchupFlags(
         g_entryPipeline.m_stage4.IsEnabled() && g_entryPipeline.m_stage4.m_catchup.IsEnabled(),
         g_entryPipeline.m_stage4.m_catchup.m_notStopped.IsEnabled(),
         g_entryPipeline.m_stage4.m_catchup.m_maxAge.IsEnabled(),
         g_entryPipeline.m_stage4.m_catchup.m_stopIntact.IsEnabled());
     }
   g_pyramidMgr.SetPipelineFlags(
      g_entryPipeline.m_stage5.AllowAdd1(),
      g_entryPipeline.m_stage5.AllowAdd2(),
      g_entryPipeline.m_stage5.RequireEma55(),
      g_entryPipeline.m_stage5.UseSrGuard(),
      g_entryPipeline.m_stage5.UseInternalSl());
   g_decision.SetActiveRegime(g_regimeMgr.ActiveRegime());
   g_exitMgr.SetPipelineFlags(
      g_entryPipeline.m_stage6.UseSrWallWatcher(),
      g_entryPipeline.m_stage6.UseBankerHarvest(),
      g_entryPipeline.m_stage6.UseHalfAtrBreakeven(),
      g_entryPipeline.m_stage6.UseTrendTrail(),
      g_entryPipeline.m_stage6.SrWallAddsOnly(),
      g_entryPipeline.m_stage6.SrWallH4Only(),
      g_entryPipeline.m_stage6.TrendTrailBarCloseOnly(),
      g_entryPipeline.m_stage6.TrendTrailWide15Atr(),
      g_entryPipeline.m_stage6.UseWaveEma21Reversal(),
      g_entryPipeline.m_stage6.UseWaveAtrCap(),
      g_entryPipeline.m_stage6.SrWallM15Extended(),
      g_entryPipeline.m_stage5.AllowAdd2(),
      false,
      g_regimeMgr.ActiveRegime());
   SyncLiveVpState(g_trades.BasketDirection());
   g_uiSink.SetVolumeProfileDraw(ShowVolumeProfile);
   if(renderVisuals) RenderVisuals(false);
  }

// Orchestrates Stage 5 & Stage 6 open-basket management via plugged-in ExitManager & PyramidManager
void ManageOpenBasket(double atrVal, CStrategy *active)
  {
   if(atrVal <= 0.0 || active == NULL || g_trades.OpenCount() == 0) return;
   UpdateWaveInfo(atrVal, false);
   ENUM_SIGNAL bDir = g_trades.BasketDirection();
   SyncLiveVpState(bDir);
   g_trades.SetAddsAllowed(active.AllowsAdds() && g_entryPipeline.m_stage5.IsEnabled());

   bool   isBuy = false;
   double currentPx = 0.0, oldestOpenPx = 0.0, oldestSl = 0.0, totalAdv = 0.0;
   ulong  oldestTk = 0;
   int    openCount = 0;
   if(!g_trades.PrepareBasketSnapshot(atrVal, isBuy, currentPx, oldestTk, oldestOpenPx, oldestSl, totalAdv, openCount))
      return;

   // Stage 6 (Pre-Pyramid): Wave-aware M15 S/R Wall (2.0 ATR) & H4/H1 S/R Wall Watcher
   if(g_exitMgr.EvaluatePrePyramidExits(isBuy, currentPx, oldestTk, oldestOpenPx, atrVal, openCount))
      return;

   // Stage 5 (Step 1): Tick-Level Internal Stop Loss Ladder
   g_pyramidMgr.EnforceInternalStops(isBuy, currentPx, oldestTk, oldestOpenPx);

   // Stage 6 (Step 2): Wide Banker Pyramid TP Harvest & Optional +0.50 ATR BE Lock
   bool bankerDone = (GlobalVariableGet(g_trades.BankerHarvestedKeyPub()) >= 0.5);
   g_exitMgr.EvaluateBankerHarvest(isBuy, currentPx, atrVal, totalAdv, oldestTk, oldestOpenPx, bankerDone);

   // Stage 5 (Step 3): Wide Banker Pyramid Additions (Add #1 & Add #2; blocked while counter-flip probe pending)
   if(g_entryPipeline.m_stage5.IsEnabled())
      g_pyramidMgr.EvaluateAdds(isBuy, currentPx, atrVal, totalAdv, oldestOpenPx, oldestSl,
                                bankerDone, active.EmaConfirmed(), g_exitMgr.BankerHarvestAtr(),
                                active.PendingCounterFlip());

   // Stage 6 (Step 4-5): Trend-Ride Trailing Stop & Two-Tier Closed-Bar Wave Retracement Exit
   g_exitMgr.EvaluatePostPyramidExits(isBuy, currentPx, oldestOpenPx, atrVal, active.GetEma21(1));
  }

void EvaluateBarCloseRunnerBooster(bool isColdStart, double atrVal, CStrategy *active)
  {
   if(atrVal <= 0.0 || active == NULL || g_trades.OpenCount() == 0) return;
   if(!g_entryPipeline.m_stage5.IsEnabled()) return;
   bool   isBuy = false;
   double currentPx = 0.0, oldestOpenPx = 0.0, oldestSl = 0.0, totalAdv = 0.0;
   ulong  oldestTk = 0;
   int    openCount = 0;
   if(!g_trades.PrepareBasketSnapshot(atrVal, isBuy, currentPx, oldestTk, oldestOpenPx, oldestSl, totalAdv, openCount))
      return;
   bool bankerDone = (GlobalVariableGet(g_trades.BankerHarvestedKeyPub()) >= 0.5);
   g_pyramidMgr.EvaluateRunnerBooster(isColdStart, isBuy, currentPx, atrVal,
                                      oldestTk, oldestOpenPx, oldestSl,
                                      openCount, bankerDone, active.GetEma21(1),
                                      active.PendingCounterFlip());
  }

void CheckContinuousEntry()
  {
   if(!g_startupSynced || g_lastBar == 0) return;
   if(g_trades.OpenCount() > 0) return;
   CStrategy *active = g_registry.Active();
   if(active == NULL || !g_entryPipeline.m_stage4.IsEnabled()) return;

   double atrVal = GetSafeAtr();
   if(atrVal <= 0.0) return;

   SEntryContext ctx;
   BuildEntryContext(ctx, active, atrVal, false);
   if(ctx.currentBid <= 0.0) return;

   string why = "";
   if(!g_entryPipeline.CheckPreEntryGates(ctx, why))
     {
      if(why != "") g_visuals.SetGateStatus(why, true);
      return;
     }
   if(g_visuals.GateBlocked()) g_visuals.SetGateStatus("", false);

   UpdateWaveInfo(atrVal, false);
   g_decision.TryContinuousEntries(ctx, active, atrVal, FixedLots, (int)g_entryMode);

   ENUM_SIGNAL reSig = SIGNAL_NONE;
   string reKind = "", reReason = "";
   long reWaveId = 0;
   if(g_decision.ConsumeReentryRefusal(reSig, reKind, reWaveId, reReason))
     {
      g_visuals.SetGateStatus(reReason, true);
      RenderVisuals(false);
      string emptyIds[]; ENUM_SIGNAL emptySigs[];
      AiResponse reResp;
      g_api.Analyze(reSig, active.Id(), emptyIds, emptySigs, reResp,
                    g_barSprMin, g_barSprAvg, g_barSprMax, g_risk.NewsBlackout(),
                    reReason, reKind, reWaveId, g_waveInfo.PhaseTag());
     }
  }

void FlattenBeforeBreak()
  {
   if(CChartWorkspace::IsBtcSymbol(_Symbol)) return;
   if(FlattenBeforeBreakMin <= 0 || g_trades.OpenCount() == 0) return;
   MqlDateTime dt; TimeToStruct(g_risk.ReferenceServerNow(), dt);
   if(dt.hour != 23 || dt.min < 59 - FlattenBeforeBreakMin) return;
   datetime day = TimeCurrent() - (TimeCurrent() % 86400);
   if(day == g_lastFlattenDay) return;
   g_trades.CloseAll("pre-break flatten");
   if(g_trades.OpenCount() == 0)
     {
      g_lastFlattenDay = day;
      g_ui.PostNotify("🌙 Pre-break flatten: all positions closed before the market break");
     }
  }

bool ApplyIziTemplate(long chartId)
  {
   if(chartId <= 0) return false;
   if(ChartApplyTemplate(chartId, "iziWave.tpl")) return true;
   if(ChartApplyTemplate(chartId, "\\Files\\iziWave.tpl")) return true;
   if(ChartApplyTemplate(chartId, "default.tpl")) return true;
   if(ChartApplyTemplate(chartId, "\\Files\\default.tpl")) return true;
   return false;
  }

int OnInit()
  {
   g_alerts.SetPopupEnabled(EnableAlertPopup);
   if(ExecutionMode == EXEC_AUTO && !AllowLiveTrading &&
      AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL)
     {
      g_alerts.Notify("iziWave: AUTO on LIVE account blocked (AllowLiveTrading=false)");
      return INIT_FAILED;
     }
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("iziWave: ⚠️ WARNING — Account is NOT in Hedging mode! Wide Banker pyramiding requires a Hedging MT5 account.");

   ClaimOwnership();
   g_execMode  = ExecutionMode;
   g_entryMode = EntryMode;

   // S/R zone engine
   SrParams srp;
   srp.wing = SrPivotWing; srp.minHeightAtr = SrMinHeightAtr; srp.maxHeightAtr = SrMaxHeightAtr;
   srp.mergeAtr = SrMergeAtr; srp.breakAtr = SrBreakAtr; srp.keepPerRole = SrKeepPerRole;
   g_srZones.Init(srp, SrLookbackH4, SrLookbackH1, SrLookbackM15);
   g_srBoxes.Init(&g_srZones, ShowSrBoxes, SrNearestOnly, SrMaxSpanBars, SrVisualMaxHeightPts);

   // Register strategy lanes (iziGold5/15 for Gold, iziBit5/15 for Bitcoin)
   g_registry.Register(new CStrategy());
   if(CChartWorkspace::IsBtcSymbol(_Symbol))
     {
      CHalfTrendEmaStrategy *laneBtc5 = new CHalfTrendEmaStrategy("iziBit5", PERIOD_M5, Btc5Amplitude, Btc5EmaLength,
                          Btc5ConfirmCloses, Btc5StopBufferATR,
                          CatchupEnabled, CatchupMaxAgeBars, CatchupMaxChaseATR,
                          HtfConfirm, HtfConfirmTf, Btc5HtfConfirmEma, Btc5HtfConfirmBufferATR,
                          HtfChopOnly, Btc5HtfChopBars, Btc5HtfChopEffMax, Ema200Confirm);
      laneBtc5.SetSrZones(&g_srZones, SrTiers, SrRoomAtr);
      laneBtc5.SetSrConfirm(SrEnforceEntry);
      laneBtc5.SetShowContextEmas(ShowEma9, ShowEma21);
      laneBtc5.SetSrClearanceMaxChase(SrClearanceMaxChaseAtr);
      g_registry.Register(laneBtc5);

      CHalfTrendEmaStrategy *laneBtc15 = new CHalfTrendEmaStrategy("iziBit15", PERIOD_M15, Btc15Amplitude, Btc15EmaLength,
                          Btc15ConfirmCloses, Btc15StopBufferATR,
                          M15CatchupEnabled, M15CatchupMaxAgeBars, M15CatchupMaxChaseATR,
                          false, PERIOD_H1, 50, 0.0, false, 48, 0.08, M15Ema200Confirm,
                          Btc15ConfirmClearATR, M15RsiConfirm, true, M15EnableAdds, true);
      laneBtc15.SetSrZones(&g_srZones, SrTiers, SrRoomAtr);
      laneBtc15.SetSrConfirm(SrEnforceEntry);
      laneBtc15.SetShowContextEmas(ShowEma9, ShowEma21);
      laneBtc15.SetSrClearanceMaxChase(SrClearanceMaxChaseAtr);
      laneBtc15.SetBarWeight(0.50);
      g_m15StratPtr = laneBtc15;
      g_registry.Register(laneBtc15);
     }
   else
     {
      CHalfTrendEmaStrategy *laneM5 = new CHalfTrendEmaStrategy("iziGold5", PERIOD_M5, HtAmplitude, EmaLength,
                          ConfirmCloses, StopBufferATR,
                          CatchupEnabled, CatchupMaxAgeBars, CatchupMaxChaseATR,
                          HtfConfirm, HtfConfirmTf, HtfConfirmEma, HtfConfirmBufferATR,
                          HtfChopOnly, HtfChopBars, HtfChopEffMax, Ema200Confirm);
      laneM5.SetSrZones(&g_srZones, SrTiers, SrRoomAtr);
      laneM5.SetSrConfirm(SrEnforceEntry);
      laneM5.SetShowContextEmas(ShowEma9, ShowEma21);
      laneM5.SetSrClearanceMaxChase(SrClearanceMaxChaseAtr);
      g_registry.Register(laneM5);

      CHalfTrendEmaStrategy *laneM15 = new CHalfTrendEmaStrategy("iziGold15", PERIOD_M15, M15Amplitude, M15EmaLength,
                          M15ConfirmCloses, M15StopBufferATR,
                          M15CatchupEnabled, M15CatchupMaxAgeBars, M15CatchupMaxChaseATR,
                          false, PERIOD_H1, 50, 0.0, false, 48, 0.08, M15Ema200Confirm,
                          M15ConfirmClearATR, M15RsiConfirm, true, M15EnableAdds, true);
      laneM15.SetSrZones(&g_srZones, SrTiers, SrRoomAtr);
      laneM15.SetSrConfirm(SrEnforceEntry);
      laneM15.SetShowContextEmas(ShowEma9, ShowEma21);
      laneM15.SetSrClearanceMaxChase(SrClearanceMaxChaseAtr);
      laneM15.SetBarWeight(0.75);
      g_m15StratPtr = laneM15;
      g_registry.Register(laneM15);
     }

   ResolveTradingRole();
   string effectiveStrat = ActiveStrategy;
   long   effectiveMagic = MagicNumber;
   if(CChartWorkspace::IsBtcSymbol(_Symbol))
     {
      if(effectiveMagic == 20260729) effectiveMagic = 20260730;
      effectiveStrat = g_isTradingChart
                       ? ((g_configuredTradeTf == PERIOD_M15) ? "iziBit15" : "iziBit5")
                       : ((Period() == PERIOD_M15) ? "iziBit15" : "iziBit5");
     }
   else
     {
      if(effectiveStrat == "izi5")       effectiveStrat = "iziGold5";
      else if(effectiveStrat == "izi15") effectiveStrat = "iziGold15";
      effectiveStrat = g_isTradingChart
                       ? ((g_configuredTradeTf == PERIOD_M15) ? "iziGold15" : "iziGold5")
                       : ((Period() == PERIOD_M15) ? "iziGold15" : "iziGold5");
     }

   if(!g_registry.SetActive(effectiveStrat))
     {
      g_alerts.Notify("iziWave: unknown ActiveStrategy '" + effectiveStrat + "'");
      return INIT_FAILED;
     }

   g_recon.MigrateGlobalKeys();
   if(ApplyChartTheme) ApplyDarkTheme();
   g_registry.Active().EnablePaint(true);

   ENUM_TIMEFRAMES activeTf = TradeTimeframe;
   if(g_registry.Active() != NULL && g_registry.Active().TradeTf() != PERIOD_CURRENT)
      activeTf = g_registry.Active().TradeTf();

   g_transport.Init(UiBaseUrl, MathMax(ApiTimeoutMs, UiTimeoutMs), TransportMode);
   g_api.Init(GetPointer(g_transport), ApiTimeoutMs, activeTf);
   g_ui.Init(GetPointer(g_transport), UiTimeoutMs, effectiveMagic, activeTf);
   g_recon.Init(effectiveMagic, &g_ui, effectiveStrat);
   g_volumeProfile.Init(ShowVolumeProfile, VpLookbackBars, VpBins, VpValueAreaPct, VpAnchor, VpTheme, VpShowDelta, VpMaxBarWidth);
   g_hud.Init(ShowChartHud);
   g_entryPipeline.Init();
   g_entryPipeline.m_stage7.Init(VpLookbackBars, VpBins, VpValueAreaPct);
   g_uiSink.Init(&g_registry, &g_ui, &g_tradeBoxes, &g_recon, &g_news, &g_volumeProfile);
   g_uiSink.SetFibContext(&g_waveInfo, &g_entryPipeline, &g_srZones, &g_fibEngine);
   g_recon.ReconcileOfflineCloses();
   g_news.Init(NewsGuardEnabled, NewsBlackoutMin);
   g_risk.Init(RiskPerTradePct, MaxDrawdownPct, MaxSpreadPoints, AdxTrendThreshold,
               TradingWindowStartHour, TradingWindowEndHour, MaxDailyExposureMin,
               MaxDailyLossPct, effectiveMagic, TradeTimeframe, &g_news);
   g_trades.Init(&g_risk, effectiveMagic, EnablePyramiding, MaxPositions,
                 AddTriggerATR, FirstAddTriggerATR, ProfitTargetPct, StopAtrMult,
                 TrailLockPct, TrailActivateR, &g_uiSink);
   g_trades.SetFixedSizing(UseFixedLot || (g_entryMode == ENTRY_FIXED), FixedLots);
   g_trades.SetAdaptiveEquitySizing(AdaptiveEquitySizing, MaxSpreadAtrRatio);
   g_trades.SetSrExit(EnableSrExit);

   // --- Wire Central Wave Info Hub + Module Bus + Plug-and-Play Subscriber Modules ---
   g_bus.Init(&g_waveInfo);
   g_waveInfo.Init(&g_bus, SrRoomAtr);
   g_trades.SetModuleBus(&g_bus);

   g_fibEngine.Configure(&g_srZones);
   g_decision.Configure(&g_waveInfo, &g_trades, &g_risk, &g_srZones, &g_entryPipeline,
                        2.50, SrClearanceMaxChaseAtr, SrRoomAtr, SrTiers, SrEnforceEntry, &g_fibEngine);
   g_exitMgr.Configure(&g_trades, &g_srZones, SrTiers, SrM15ExtMinAtr, SrM15WaveMinAtr,
                       WaveRetraceEmaArmAtr, WaveRetraceEmaRetAtr,
                       WaveRetraceCapArmAtr, WaveRetraceCapRetAtr, &g_entryPipeline, &g_fibEngine);
   g_pyramidMgr.Configure(&g_trades, &g_risk, &g_srZones, SrTiers, SrPyramidRoomAtr, &g_entryPipeline, &g_fibEngine);
   g_regimeMgr.Configure(&g_trades, &g_entryPipeline, &g_fibEngine);
   g_visuals.Configure(&g_trades, &g_risk, &g_hud, &g_tradeBoxes, &g_volumeProfile, &g_entryPipeline,
                       ShowWindowLines, ShowVolumeProfile, ShowVpRails, MaxSpreadAtrRatio, &g_srBoxes, &g_fibEngine);

   // Register FibEngine FIRST so every BroadcastWaveUpdate refreshes live Fib state before decision/exit/visuals
   g_bus.Register(&g_fibEngine);
   g_bus.Register(&g_decision);
   g_bus.Register(&g_exitMgr);
   g_bus.Register(&g_pyramidMgr);
   g_bus.Register(&g_regimeMgr);
   g_bus.Register(&g_visuals);

   g_tradeBoxes.RecoverFromPositions(effectiveMagic);
   g_lastBar = 0;
   g_startupSynced = !g_isTradingChart;
   SyncAtrToActiveLane();
   g_srZones.Update();
   g_srBoxes.Redraw();
   if(g_registry.Active() != NULL) g_registry.Active().EnsurePainted();
   RenderVisuals(true);
   g_chartPanels.Init(ShowRsiPanel, ShowMacdPanel);
   g_heartbeatSec = (HeartbeatSec >= 1 && HeartbeatSec <= 60) ? HeartbeatSec : 1;
   EventSetTimer(g_heartbeatSec);
   ChartSetString(0, CHART_COMMENT, "");

   if(g_isTradingChart)
     {
      int activeAmp = CChartWorkspace::IsBtcSymbol(_Symbol)
                        ? ((effectiveStrat == "iziBit15") ? Btc15Amplitude : Btc5Amplitude)
                        : ((effectiveStrat == "iziGold15") ? M15Amplitude : HtAmplitude);
      PrintFormat("iziWave: [TRADING ACTIVE] Symbol: %s | TF: %s | Lane: %s | HT Amp: %d | M15 Wave Wall: %.2f ATR | Modules: [%s] | Magic: %d",
                  _Symbol, EnumToString(Period()), effectiveStrat, activeAmp,
                  g_exitMgr.SrM15WaveMinAtr(), g_bus.RegisteredList(), effectiveMagic);
     }
   else
     {
      PrintFormat("iziWave: [MONITOR ONLY] Symbol: %s (%s) — trading locked to %s.",
                  _Symbol, EnumToString(Period()), EnumToString(g_configuredTradeTf));
     }
   return INIT_SUCCEEDED;
  }

void OnTick()
  {
   g_workspace.EnsureChartView();
   if(!IsOwner()) return;
   ENUM_TIMEFRAMES barTf = g_isTradingChart ? g_configuredTradeTf : Period();
   CStrategy *active = g_registry.Active();
   if(g_isTradingChart && active != NULL && active.TradeTf() != PERIOD_CURRENT)
      barTf = active.TradeTf();
   else if(!g_isTradingChart)
      barTf = Period();

   datetime bar = iTime(_Symbol, barTf, 0);
   if(bar == 0 || bar == g_lastBar || !g_startupSynced)
     {
      ulong tickMs = GetTickCount64();
      if(g_isTradingChart && g_trades.DetectExternalCloseTransition())
         return;
      if(g_isTradingChart && g_trades.OpenCount() > 0 && active != NULL)
        {
         if(g_visuals.GateBlocked()) g_visuals.SetGateStatus("", false);
         if(g_lastManageMs == 0 || (tickMs - g_lastManageMs) >= 1000)
           {
            g_lastManageMs = tickMs;
            ManageOpenBasket(GetSafeAtr(), active);
           }
        }
      if(g_isTradingChart && g_execMode == EXEC_AUTO && !g_agentPaused && g_trades.OpenCount() == 0)
        {
         if(g_lastContEntryMs == 0 || (tickMs - g_lastContEntryMs) >= 2000)
           {
            g_lastContEntryMs = tickMs;
            CheckContinuousEntry();
           }
        }
      return;
     }
   g_lastBar = bar;
   RollSpreadBar();
   ProcessBar();
  }

void OnTimer()
  {
   g_workspace.EnsureChartView();
   if(!g_isTradingChart && g_lastBar == 0)
     {
      datetime bar0 = iTime(_Symbol, Period(), 0);
      if(bar0 != 0) { g_lastBar = bar0; ProcessBar(true); }
     }

   if(!IsOwner())
     {
      // Never close the sole remaining chart for (_Symbol, Period()): if a transient
      // duplicate already exited after writing OwnerKey, reclaim ownership instead of
      // leaving MT5 with 0 charts (which saves an empty Default profile and triggers
      // endless watchdog restarts).
      if(!HasOtherSameChart())
        {
         PrintFormat("iziWave: owner token stale on sole remaining %s %s chart (id %I64d) — reclaiming ownership",
                     _Symbol, EnumToString(Period()), ChartID());
         ClaimOwnership();
        }
      else
        {
         PrintFormat("iziWave: superseded by a newer instance on %s %s — closing duplicate chart (id %I64d)",
                     _Symbol, EnumToString(Period()), ChartID());
         ChartClose(ChartID());
         return;
        }
     }

   // Periodic housekeeping (10s)
   static datetime g_lastHousekeepingTime = 0;
   static datetime g_lastEnsurePaintTime  = 0;
   datetime nowHb = TimeCurrent();
   if(nowHb - g_lastHousekeepingTime >= 10)
     {
      g_lastHousekeepingTime = nowHb;
      if(nowHb - g_lastEnsurePaintTime >= 120)
        {
         g_lastEnsurePaintTime = nowHb;
         if(g_registry.Active() != NULL) g_registry.Active().EnsurePainted();
        }
      if(g_isTradingChart && g_execMode == EXEC_AUTO && g_registry.Active() != NULL)
        {
         ENUM_SIGNAL cDir = g_trades.BasketDirection();
         ENUM_SIGNAL tDir = g_registry.Active().TrendDirection();
         if(cDir != SIGNAL_NONE && tDir != SIGNAL_NONE && cDir != tDir)
           {
            PrintFormat("iziWave: 🛡️ Housekeeping check: basket (%s) opposes trend (%s) — closing to go flat",
                        SignalToString(cDir), SignalToString(tDir));
            g_trades.CloseAll("reversal exit (basket opposes trend)");
           }
         if(g_trades.OpenCount() == 0 && !g_agentPaused)
            CheckContinuousEntry();
        }
      if(IsOwner())
         CChartWorkspace::PruneDuplicateAndForeignCharts();
     }

   if(!g_isTradingChart) { RenderVisuals(false); return; }

   long companionCid = g_workspace.CheckCompanionChart(AutoSpawnBtcChart, BtcPreferredSymbol, BtcTimeframe);
   if(companionCid > 0 && !ApplyIziTemplate(companionCid))
      PrintFormat("iziWave: ApplyIziTemplate failed on chart %I64d (err=%d)", companionCid, GetLastError());

   static datetime g_lastRecon = 0;
   if(TimeCurrent() - g_lastRecon >= 60)
     {
      g_recon.ReconcileOfflineCloses();
      g_lastRecon = TimeCurrent();
     }
   FlattenBeforeBreak();

   double equity      = AccountInfoDouble(ACCOUNT_EQUITY);
   double balance     = AccountInfoDouble(ACCOUNT_BALANCE);
   double floating_pl = (g_trades.OpenCount() > 0) ? g_trades.BasketProfit() : 0.0;
   CStrategy *active  = g_registry.Active();
   string activeId    = (active != NULL) ? active.Id() : "unknown";
   double spreadPts   = (double)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   SampleSpread(spreadPts);

   string mode = "", entryModeResp = "", cmd = "", cmdDir = "", htfEnforce = "", ema200Enforce = "";
   string rsiEnforce = "", m15Adds = "", srEnforce = "";
   bool   entriesPausedResp = g_agentPaused;
   int    heartbeatSecResp = 0;
   double runtimeRiskPct = -1.0, runtimeMaxDdPct = -1.0, runtimeProfitTargetPct = -1.0;
   int    runtimeWinStart = -1, runtimeWinEnd = -1, runtimeMaxExpoMin = -1;
   long   cmdId = 0;
   bool   algoTrading = TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) != 0;
   string entryModeStr = (g_entryMode == ENTRY_HYBRID) ? "hybrid" : ((g_entryMode == ENTRY_FIXED) ? "fixed" : "adr");

   string sw = g_ui.PostHeartbeat(equity, balance, floating_pl,
                                  g_risk.KillSwitchTripped(), g_risk.HighWaterMark(),
                                  g_risk.ExposureMinutesUsed(), g_risk.InTradingWindow(),
                                  spreadPts, activeId, algoTrading, entryModeStr,
                                  g_heartbeatSec,
                                  mode, entryModeResp, cmd, cmdId, cmdDir, htfEnforce, ema200Enforce,
                                  rsiEnforce, m15Adds, srEnforce,
                                  entriesPausedResp, heartbeatSecResp,
                                  runtimeRiskPct, runtimeMaxDdPct,
                                  runtimeProfitTargetPct, runtimeWinStart,
                                  runtimeWinEnd, runtimeMaxExpoMin,
                                  g_risk.DailyLossUsedPct(), g_risk.BrakeResetToday(),
                                  g_news.UpcomingJson(), NewsBlackoutMin,
                                  g_waveInfo.PhaseTag(), g_visuals.GateStatus(),
                                  g_visuals.GateBlocked(), g_visuals.VpEnergyTag(),
                                  g_regimeMgr.ActiveRegime(), g_visuals.SrArmedWall(),
                                  g_visuals.FibState(), g_visuals.FibJson(),
                                  g_srBoxes.WallsJson());

   g_risk.ApplyRuntimeConfig(runtimeRiskPct, runtimeMaxDdPct,
                             runtimeWinStart, runtimeWinEnd, runtimeMaxExpoMin);
   g_trades.SetProfitTargetPct(runtimeProfitTargetPct);

   double srvM15WaveMinAtr = g_ui.LastSrM15WaveMinAtr();
   if(srvM15WaveMinAtr > 0.0 && MathAbs(srvM15WaveMinAtr - g_exitMgr.SrM15WaveMinAtr()) > 0.001)
     {
      g_exitMgr.SetSrM15WaveMinAtr(srvM15WaveMinAtr);
      PrintFormat("iziWave: M15 wave S/R wall threshold -> %.2f ATR (from strategy.json)", srvM15WaveMinAtr);
     }

   if(g_m15StratPtr != NULL)
     {
      double srvHtW = CChartWorkspace::IsBtcSymbol(_Symbol) ? g_ui.LastHtWeightBtc() : g_ui.LastHtWeightGold();
      if(srvHtW >= 0.50 && srvHtW <= 1.00 && g_m15StratPtr.SetBarWeight(srvHtW))
        {
         PrintFormat("iziWave: %s M15 HalfTrend bar weight -> %.2f/%.0f (from Settings)",
                     _Symbol, srvHtW, (1.0 - srvHtW) * 100.0);
         g_m15StratPtr.ClearPaint();
         g_m15StratPtr.EnsurePainted();
        }
     }

   if(mode != "" && entriesPausedResp != g_agentPaused)
     {
      g_agentPaused = entriesPausedResp;
      Print("iziWave: agent governor -> ", (g_agentPaused ? "new entries PAUSED" : "new entries ACTIVE"));
      if(!g_agentPaused && g_visuals.GateBlocked()) { g_visuals.SetGateStatus("", false); RenderVisuals(false); }
     }
   if(heartbeatSecResp >= 1 && heartbeatSecResp <= 60 && heartbeatSecResp != g_heartbeatSec)
     {
      g_heartbeatSec = heartbeatSecResp;
      EventKillTimer();
      EventSetTimer(g_heartbeatSec);
      Print("iziWave: heartbeat interval -> ", g_heartbeatSec, "s (from service)");
     }

   for(int si = 0; si < g_registry.Count(); si++)
     {
      CStrategy *st = g_registry.Get(si);
      if(st == NULL) continue;
      if(htfEnforce    != "") st.SetHtfOverride(htfEnforce);
      if(ema200Enforce != "") st.SetEma200Override(ema200Enforce);
      if(rsiEnforce    != "") st.SetRsiOverride(rsiEnforce);
      if(m15Adds       != "") st.SetAddsOverride(m15Adds);
      if(srEnforce     != "") st.SetSrOverride(srEnforce);
     }
   if(srEnforce != "") g_trades.SetSrExitOverride(srEnforce);

   bool plChanged = false;
   if(g_ui.LastEntryModules() != "")
      plChanged = g_entryPipeline.ApplyOverridesCsv(g_ui.LastEntryModules());
   bool restoredManualRegime = false;
   g_regimeMgr.SyncConfig(g_ui.LastActiveRegime(), g_ui.LastAutoRegime(),
                          g_ui.LastRegimeSwitchFlatOnly(),
                          g_ui.LastRegimeAutoRules(), g_ui.LastRegimeProfiles(),
                          restoredManualRegime);
   if(restoredManualRegime)
      g_entryPipeline.ForceReapplyLastCsv();
   else
      g_regimeMgr.ReapplyActiveProfileIfAuto();
   bool regDirty = g_regimeMgr.ConsumePipelineDirty();
   static bool s_pipelineSyncedOnce = false;
   if(!s_pipelineSyncedOnce || plChanged || restoredManualRegime || regDirty)
     {
      SyncPipelineToComponents(false);
      s_pipelineSyncedOnce = true;
     }
   if(sw != "") g_pendingSwitch = sw;

   string awText = "", awButton = "";
   for(int aw = 0; aw < 4 && g_risk.PollAwareness(awText, awButton); aw++)
      g_ui.PostNotify(awText, awButton);

   if(mode == "auto" || mode == "manual")
     {
      ENUM_EXEC_MODE want = (mode == "auto") ? EXEC_AUTO : EXEC_MANUAL;
      if(want == EXEC_AUTO && !AllowLiveTrading &&
         AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL)
        {
         if(g_execMode != EXEC_MANUAL) g_alerts.Notify("AUTO refused on live account (AllowLiveTrading=false)");
         g_execMode = EXEC_MANUAL;
        }
      else if(want != g_execMode)
        {
         g_execMode = want;
         Print("iziWave: execution mode -> ", mode);
        }
     }

   if(entryModeResp == "adr" || entryModeResp == "fixed" || entryModeResp == "hybrid")
     {
      ENUM_ENTRY_MODE want = (entryModeResp == "hybrid") ? ENTRY_HYBRID : ((entryModeResp == "fixed") ? ENTRY_FIXED : ENTRY_ADR);
      if(want != g_entryMode)
        {
         g_entryMode = want;
         Print("iziWave: entry mode -> ", entryModeResp, " — applies to the next trade");
        }
     }

   // Run initial cold-start warmup AFTER the first heartbeat sync (fail-open if service unreachable)
   // so live server overrides (ema200_enforce, entry_modules, regimes) are active before Evaluate().
   if(!g_startupSynced || g_lastBar == 0)
     {
      g_startupSynced = true;
      ENUM_TIMEFRAMES curBarTf = g_configuredTradeTf;
      if(g_registry.Active() != NULL && g_registry.Active().TradeTf() != PERIOD_CURRENT)
         curBarTf = g_registry.Active().TradeTf();
      datetime bar0 = iTime(_Symbol, curBarTf, 0);
      if(bar0 != 0 && g_lastBar == 0) { g_lastBar = bar0; ProcessBar(true); }
     }

   if(cmd != "")
     {
      bool wasExec = CCommandDispatcher::Dispatch(
         cmd, cmdId, cmdDir, AllowLiveTrading, FixedLots,
         (int)g_entryMode, GetSafeAtr(),
         g_risk, g_registry, g_trades, g_ui);
      if(wasExec && g_trades.OpenCount() == 0 && !g_agentPaused)
         CheckContinuousEntry();
     }

   RenderVisuals(false);
  }

void OnDeinit(const int reason)
  {
   ChartSetString(0, CHART_COMMENT, "");
   EventKillTimer();
   g_chartPanels.Deinit();
   g_hud.Clear();
   ObjectsDeleteAll(0, "xau_win_");
   g_srBoxes.Clear();
   g_volumeProfile.Clear();
   g_tradeBoxes.Clear();
   g_fibEngine.ClearChartOverlay();
   CStrategy *a = g_registry.Active();
   if(a != NULL) a.ClearPaint();
   g_registry.Clear();
  }

void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
  {
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD || trans.deal == 0) return;
   if(!HistoryDealSelect(trans.deal)) return;
   if(HistoryDealGetString(trans.deal, DEAL_SYMBOL) != _Symbol) return;
   if((long)HistoryDealGetInteger(trans.deal, DEAL_MAGIC) != g_trades.Magic()) return;
   if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal, DEAL_ENTRY) != DEAL_ENTRY_OUT) return;

   g_risk.InvalidateDailyCache();
   if(g_trades.OpenCount() == 0) g_trades.RecordExitTime();

   long dealType = HistoryDealGetInteger(trans.deal, DEAL_TYPE);
   string dir    = (dealType == DEAL_TYPE_SELL) ? "BUY" : "SELL";
   double price  = HistoryDealGetDouble(trans.deal, DEAL_PRICE);
   double lots   = HistoryDealGetDouble(trans.deal, DEAL_VOLUME);
   double profit = HistoryDealGetDouble(trans.deal, DEAL_PROFIT);

   ENUM_DEAL_REASON dealReason = (ENUM_DEAL_REASON)HistoryDealGetInteger(trans.deal, DEAL_REASON);
   string reason;
   bool armBeBreakout = false;
   if(dealReason == DEAL_REASON_SL)
     {
      bool beLocked = (GlobalVariableGet(g_trades.BreakevenLockedKeyPub()) >= 0.5) ||
                      g_trades.ConsumeLastExternalCloseWasBe();
      // Only a true structural SL invalidates the wave as BROKEN; a breakeven or
      // profit-trailed stop tap protects capital without killing same-wave re-entry.
      if(beLocked || profit >= 0.0)
        {
         reason = (profit > 0.0) ? "trailed stop-loss (profit)" : "breakeven stop";
         armBeBreakout = true;
        }
      else
        {
         reason = "stop-loss";
         g_trades.ClearBreakoutReentry();
         long waveId = (long)GlobalVariableGet(g_trades.WaveIdKey());
         if(waveId > 0) g_trades.RecordStoppedWave(waveId);
        }
     }
   else if(dealReason == DEAL_REASON_TP)
     {
      reason = "profit target (banker TP)";
      g_trades.LockRunnerAtBreakeven();
     }
   else return;

   bool isFinal  = (g_trades.OpenCount() == 0);
   if(isFinal)
     {
      g_trades.RecordExitTime();
      GlobalVariableSet(g_trades.BreakevenLockedKeyPub(), 0.0);
      GlobalVariableSet(g_trades.PyramidLockedKeyPub(), 0.0);
      GlobalVariableSet(g_trades.FibExtArmedKeyPub(), 0.0);
      GlobalVariableSet(g_trades.FibExtPeakKeyPub(), 0.0);
      GlobalVariableSet(g_trades.BoosterTicketKeyPub(), 0.0);
      if(armBeBreakout && g_entryPipeline.m_stage4.m_srBreakout.EnabledForExecution())
        {
         ENUM_SIGNAL beDir = (dealType == DEAL_TYPE_SELL) ? SIGNAL_BUY : SIGNAL_SELL;
         SWaveState wBe = g_waveInfo.State();
         double armPx = (wBe.waveId > 0 && wBe.peakPrice > 0.0) ? wBe.peakPrice : price;
         if(beDir == SIGNAL_BUY  && price > armPx) armPx = price;
         if(beDir == SIGNAL_SELL && price > 0.0 && (armPx <= 0.0 || price < armPx)) armPx = price;
         g_trades.ArmBeBreakoutReentry(beDir, armPx);
        }
     }
   g_uiSink.OnTradeEvent("close", dir, lots, price, 0.0, reason, (long)trans.deal, profit, 0.0,
                         isFinal, g_trades.EntryModeStr());
  }

void ProcessBar(bool isColdStart = false)
  {
   g_srZones.Update();
   g_srBoxes.Redraw();
   RenderVisuals(true);

   if(g_pendingSwitch != "")
     {
      string sw = g_pendingSwitch;
      g_pendingSwitch = "";
      if(StringFind(sw, "15") >= 0)      g_configuredTradeTf = PERIOD_M15;
      else if(StringFind(sw, "5") >= 0)  g_configuredTradeTf = PERIOD_M5;
      g_isTradingChart = (Period() == g_configuredTradeTf);

      CStrategy *oldActive = g_registry.Active();
      if(g_registry.SetActive(sw))
        {
         if(oldActive != NULL) oldActive.EnablePaint(false);
         g_registry.Active().EnablePaint(true);
         SyncAtrToActiveLane();
         if(g_registry.Active().TradeTf() != PERIOD_CURRENT)
           {
            g_api.SetTimeframe(g_registry.Active().TradeTf());
            g_ui.SetTimeframe(g_registry.Active().TradeTf());
           }
         Print("iziWave: switched active strategy to '", sw, "' — trading active: ", (g_isTradingChart ? "YES" : "NO"));
        }
      else
         Print("iziWave: remote switch requested unknown strategy id '", sw, "'");
     }

   CStrategy *active = g_registry.Active();
   if(!g_isTradingChart)
     {
      if(active != NULL) { active.Evaluate(); active.EnsurePainted(); }
      return;
     }

   ENUM_SIGNAL sig = SIGNAL_NONE;
   string shadowIds[]; ENUM_SIGNAL shadowSigs[];
   for(int i = 0; i < g_registry.Count(); i++)
     {
      CStrategy *st = g_registry.Get(i);
      ENUM_SIGNAL s = st.Evaluate();
      if(st == active) { sig = s; continue; }
      if(s == SIGNAL_NONE) continue;
      int n = ArraySize(shadowIds);
      ArrayResize(shadowIds, n + 1); ArrayResize(shadowSigs, n + 1);
      shadowIds[n] = st.Id(); shadowSigs[n] = s;
     }
   if(DebugFireTestSignal && !g_debugFired) { sig = SIGNAL_BUY; g_debugFired = true; }

   string refusalReason = "";
   ENUM_SIGNAL reportSig = sig;
   if(sig == SIGNAL_NONE && active != NULL && active.LastRefusalReason() != "")
     {
      reportSig = active.LastRawSignal();
      refusalReason = active.LastRefusalReason();
      // Never report a refused entry when we already hold an open basket in that same direction
      if(reportSig != SIGNAL_NONE && g_trades.BasketDirection() == reportSig)
        {
         reportSig = SIGNAL_NONE;
         refusalReason = "";
        }
     }

   g_risk.OnBarUpdate();
   double atrVal = GetSafeAtr();
   if(g_trades.OpenCount() > 0) g_tradeBoxes.OnBarUpdate();

   if(active != NULL && active.MandatoryFlipExit())
     {
      if(g_trades.OpenCount() > 0) g_trades.CloseAll("fake entry flip exit");
      active.ResetMandatoryFlipExit();
     }

   if(g_execMode == EXEC_AUTO && atrVal > 0)
     {
      // Stage 6: Opposing HalfTrend flip exit when new entry is refused or paused
      ENUM_SIGNAL currentBasketDir = g_trades.BasketDirection();
      ENUM_SIGNAL trendDir = (active != NULL) ? active.TrendDirection() : SIGNAL_NONE;
      if(g_entryPipeline.m_stage6.UseHtFlipExit() &&
         currentBasketDir != SIGNAL_NONE && trendDir != SIGNAL_NONE && currentBasketDir != trendDir)
        {
         if(sig == SIGNAL_NONE || g_agentPaused)
           {
            string exitReason = "reversal exit (trend flipped to " + SignalToString(trendDir) +
                                ", new entry refused: " + (refusalReason != "" ? refusalReason : "blocked") + ")";
            PrintFormat("iziWave: 🔄 HalfTrend flipped to %s — closing opposing %s basket (%s)",
                        SignalToString(trendDir), SignalToString(currentBasketDir), exitReason);
            g_trades.CloseAll(exitReason);
           }
        }

      // Refresh Central Wave Info Hub & broadcast to all subscribers on CModuleBus
      UpdateWaveInfo(atrVal, true);

      SEntryContext ctx;
      BuildEntryContext(ctx, active, atrVal, false);
      string gateWhy = "";
      bool preGatesOk = g_entryPipeline.CheckPreEntryGates(ctx, gateWhy);

      bool opened = false;
      if(preGatesOk)
        {
         string decRefusal = "";
         opened = g_decision.TryPrimaryFlip(ctx, active, sig, atrVal, FixedLots, (int)g_entryMode, decRefusal);
         if(decRefusal != "") refusalReason = decRefusal;
        }
      else if(sig == SIGNAL_BUY || sig == SIGNAL_SELL)
        {
         if(StringFind(gateWhy, "spread too wide") >= 0 && active != NULL)
            active.MarkVpDeferred(sig);
         refusalReason = gateWhy;
        }
      if(preGatesOk && !opened && (sig == SIGNAL_BUY || sig == SIGNAL_SELL) &&
         g_trades.BasketDirection() != sig && refusalReason == "")
        {
         active.OnEntryRejected(sig);
         refusalReason = "order send failed (check Algo Trading button / broker)";
        }

      // Stage 6: Close any remaining opposing basket immediately when the new flip was deferred or refused
      if(g_entryPipeline.m_stage6.UseHtFlipExit() && !opened &&
         trendDir != SIGNAL_NONE && g_trades.OpenCount() > 0 &&
         g_trades.BasketDirection() != SIGNAL_NONE && g_trades.BasketDirection() != trendDir)
        {
         string oppDirStr = SignalToString(g_trades.BasketDirection());
         string exitReason = "reversal exit (trend flipped to " + SignalToString(trendDir) +
                             ", new entry deferred/refused: " + (refusalReason != "" ? refusalReason : "blocked") + ")";
         PrintFormat("iziWave: 🔄 HalfTrend flipped to %s — closing opposing %s basket immediately (%s)",
                     SignalToString(trendDir), oppDirStr, exitReason);
         g_trades.CloseAll(exitReason);
        }

      // Version C Continuous-Wave Fake-Flip Protection:
      // 1) Consume one-shot fake-flip recovery flag on every bar so if flat we re-enter immediately at Bar 2 open
      ENUM_SIGNAL fakeRecDir = SIGNAL_NONE;
      bool fakeRecovered = (active != NULL) ? active.ConsumeFakeFlipRecovery(fakeRecDir) : false;

      // 2) While a counter-flip probe is parked (<4 bars, pre-EMA50 cross), protect unbanked adds
      //    by peeling adds ONLY while keeping the base 0.03 runner alive in the continuous wave.
      if(active != NULL && active.PendingCounterFlip() && g_trades.OpenCount() > 1)
        {
         bool pBuy = false; double pCur = 0.0, pOpen = 0.0, pSl = 0.0, pAdv = 0.0; ulong pOldTk = 0; int pCnt = 0;
         if(g_trades.PrepareBasketSnapshot(atrVal, pBuy, pCur, pOldTk, pOpen, pSl, pAdv, pCnt) && pCnt > 1 && pOldTk > 0)
            g_trades.CloseAddsOnly(pOldTk, "pending counter-flip probe (" + active.PendingFlipTag() + ") — protect adds, runner stays open");
        }

      // 3) Bar-close VP LOW LIFO peel + Stage 5/6 open-basket management + closed-bar Runner Booster
      ENUM_VP_ENERGY barVpE = SyncLiveVpState(g_trades.BasketDirection());
      g_pyramidMgr.MaybePeelOnVpLow(isColdStart, g_entryPipeline.m_stage7.IsEnabled(), barVpE);
      ManageOpenBasket(atrVal, active);
      EvaluateBarCloseRunnerBooster(isColdStart, atrVal, active);

      // 4) Continuous wave re-entry if flat when a fake counter-flip was bypassed
      if(fakeRecovered && !opened && g_trades.OpenCount() == 0 && preGatesOk && active != NULL && !g_agentPaused)
        {
         opened = g_decision.TryFakeFlipRecoveryEntry(ctx, active, fakeRecDir, atrVal, FixedLots, (int)g_entryMode);
         if(opened && sig == SIGNAL_NONE)
           {
            sig = fakeRecDir;
            reportSig = fakeRecDir;
           }
        }

      // Stage 4 continuous entries when flat (guard against same-tick external SL/BE close race)
      if(g_trades.DetectExternalCloseTransition())
        {}
      else if(g_trades.OpenCount() == 0 && preGatesOk && active != NULL && g_entryPipeline.m_stage4.IsEnabled())
         CheckContinuousEntry();
     }
   else if(g_execMode == EXEC_MANUAL && g_trades.OpenCount() > 0 && atrVal > 0)
     {
      ENUM_VP_ENERGY manVpE = SyncLiveVpState(g_trades.BasketDirection());
      g_pyramidMgr.MaybePeelOnVpLow(isColdStart, g_entryPipeline.m_stage7.IsEnabled(), manVpE);
      ManageOpenBasket(atrVal, active);
      EvaluateBarCloseRunnerBooster(isColdStart, atrVal, active);
     }
   else if(g_execMode == EXEC_MANUAL && (sig == SIGNAL_BUY || sig == SIGNAL_SELL))
     {
      string why = "";
      if(!g_risk.CanEnter(why, true)) refusalReason = why;
     }

   if(sig == SIGNAL_NONE && refusalReason == "" && ArraySize(shadowIds) == 0)
     {
      AiResponse quiet;
      g_api.Analyze(sig, active.Id(), shadowIds, shadowSigs, quiet,
                    g_barSprMin, g_barSprAvg, g_barSprMax, g_risk.NewsBlackout());
      return;
     }
   AiResponse r;
   long curWaveId = (active != NULL) ? active.WaveId() : 0;
   string curPhase = g_waveInfo.PhaseTag();
   string curKind  = (refusalReason != "") ? "flip" : "";
   bool ok = g_api.Analyze(reportSig, active.Id(), shadowIds, shadowSigs, r,
                           g_barSprMin, g_barSprAvg, g_barSprMax, g_risk.NewsBlackout(),
                           refusalReason, curKind, curWaveId, curPhase);
   if(sig == SIGNAL_NONE && refusalReason == "") return;
   if(refusalReason != "")
     {
      g_visuals.SetGateStatus(refusalReason, true);
      RenderVisuals(false);
      string refReport = StringFormat("🚫 %s %s REFUSED [Flip | Wave #%I64d]: %s\n%s",
                                      _Symbol, SignalToString(reportSig), curWaveId, refusalReason,
                                      g_sm.BuildReport(reportSig, r, ok));
      Print("iziWave: " + refReport);
      g_alerts.Draw(reportSig, refReport, true);
      g_alerts.Notify(refReport);
      return;
     }
   g_visuals.SetGateStatus("", false);
   RenderVisuals(true);
   string report = g_sm.BuildReport(sig, r, ok) + "\n" + g_risk.Status();
   if(g_trades.OpenCount() == 0) g_alerts.Draw(sig, report, false);
   g_alerts.Notify(report);
  }

void OnChartEvent(const int id, const long &lparam, const double &dparam, const string &sparam)
  {
   if(id == CHARTEVENT_CHART_CHANGE)
      g_volumeProfile.RepositionOnChartEvent();
  }
