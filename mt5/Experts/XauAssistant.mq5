#property copyright "xau-assistant"
#property version   "1.00"
#property strict

#include <XauAssistant/Strategy.mqh>
#include <XauAssistant/Alerts.mqh>
#include <XauAssistant/AiApi.mqh>
#include <XauAssistant/UiApi.mqh>
#include <XauAssistant/SignalManager.mqh>
#include <XauAssistant/NewsGuard.mqh>
#include <XauAssistant/RiskManager.mqh>
#include <XauAssistant/TradeManager.mqh>
#include <XauAssistant/TradeBoxes.mqh>
#include <XauAssistant/SrZones.mqh>
#include <XauAssistant/SrBoxes.mqh>
#include <XauAssistant/StrategyRegistry.mqh>
#include <XauAssistant/Strategies/HalfTrendEma.mqh>
#include <XauAssistant/Strategies/BollStochRsi.mqh>
#include <XauAssistant/Strategies/SessionStructure.mqh>
#include <XauAssistant/ChartPanels.mqh>
#include <XauAssistant/Reconciler.mqh>
#include <XauAssistant/UiSink.mqh>
#include <XauAssistant/VolumeProfile.mqh>
#include <XauAssistant/ChartHud.mqh>
#include <XauAssistant/EntryPipeline/EntryPipeline.mqh>
#include <XauAssistant/Modules/WaveEngine.mqh>

enum ENUM_EXEC_MODE { EXEC_MANUAL, EXEC_AUTO };

input ENUM_EXEC_MODE ExecutionMode          = EXEC_AUTO;   // AUTO on attach (owner 2026-08-20). NOTE: the SERVICE is the authority — it sends `mode` every heartbeat and the EA obeys; this input only sets the mode until the first heartbeat lands.
input bool           AllowLiveTrading       = true;    // owner 2026-08-20: drag-and-go. WARNING: this is the ONLY gate stopping AUTO from trading a REAL account on attach. Set false to restore it.
input ENUM_TIMEFRAMES TradeTimeframe        = PERIOD_M15; // trading TF — chart TF is visual only
input string         ApiUrl                 = "http://127.0.0.1:9000/analyze";
input int            ApiTimeoutMs           = 3000;
input string         UiBaseUrl              = "http://127.0.0.1:9000";
// How the EA reaches the service. AUTO probes /health once and picks the
// working path, falling back to the file relay if WebRequest is refused (4014).
// On Linux/Wine the WebRequest allowlist does not persist across restarts, so
// the relay is what keeps the EA connected with no GUI work; on native Windows
// HTTP wins and nothing changes.
input ENUM_XAU_TRANSPORT TransportMode      = XAU_TRANSPORT_AUTO;
input int            HeartbeatSec           = 1;       // live service/UI heartbeat; DB persistence is downsampled
input int            UiTimeoutMs            = 1000;
input double         RiskPerTradePct        = 1.0; // raised 0.5→1.0 on 2026-08-09: week sweep +$610 vs +$421 at DD 7.2% vs 3.8%; 1.5%+ trips the kill switch
input double         MaxDrawdownPct         = 10.0;
input double         MaxDailyLossPct        = 3.0; // daily realized-loss brake (symbol+magic deals since server midnight); 0 = off
input bool           NewsGuardEnabled       = true; // block new exposure around high-importance USD calendar events (fail-open if no calendar data)
input int            NewsBlackoutMin        = 30;  // blackout radius: minutes before AND after the event
input bool           EnablePyramiding       = true;
input int            MaxPositions           = 3;
input double         AddTriggerATR          = 1.0;
input double         FirstAddTriggerATR     = 3.0;  // first pyramid add needs 3.0x ATR from entry; later adds keep AddTriggerATR
input double         ProfitTargetPct        = 2.0;  // basket banks at +2% of cycle balance; 0 = off
input double         TrailLockPct           = 50;  // keep this % of peak basket profit once armed; 0 = off
input double         TrailActivateR         = 1.0; // arm lock when peak profit >= this multiple of the per-trade risk budget
input double         StopAtrMult            = 1.75; // hard broker stop loss fallback: 1.75 ATR on Gold (2.00 on BTC)
input double         MaxSpreadPoints        = 500;
input int            TradingWindowStartHour = 4;   // server time; skips rollover (23-01) + thin Tokyo open (01-04)
input int            TradingWindowEndHour   = 22;  // pre-rollover hour (22-23 server) cut: backtest 17mo showed it is the single worst hour (-$1.3k); window 4-22 nets +133% vs +90% at 4-23
input int            MaxDailyExposureMin    = 0;   // daily open-position minutes budget; 0 = off / unlimited
input int            FlattenBeforeBreakMin  = 5;   // close ALL positions this many min before the 23:59 break; 0 = off
input double         AdxTrendThreshold      = 10.0; // institutional momentum gate: filter dead tape and chop
input bool           DebugFireTestSignal    = false;
input long           MagicNumber            = 20260729;
input bool           ApplyChartTheme        = true;
input bool           EnableAlertPopup       = false; // Popup dialog box on alerts (false = silent / log to Experts tab only)

enum ENUM_ENTRY_MODE { ENTRY_ADR = 0, ENTRY_FIXED = 1, ENTRY_HYBRID = 2 };
input ENUM_ENTRY_MODE EntryMode  = ENTRY_HYBRID; // ADR = 1% risk; FIXED = 0.03; HYBRID = risk-calibrated 0.03 + Multi-Stage TP
input bool           UseFixedLot = false;        // force fixed lot sizing (false lets EntryMode rule)
input double         FixedLots   = 0.03;         // fixed trade size (broker-clamped, default 0.03)

input group "Trade Protection & Multi-Stage TP (1:1 Ratio)"
input bool           SrPyramidGuard            = true; // lock out pyramid adds near opposing S/R walls
input double         SrPyramidRoomAtr          = 0.50; // block pyramid add if opposing H4 wall is within this ATR
input bool           EnableMultiStageTp        = true; // enable 1:1 TP1 + TP2 + TP3 runner management
input double         Tp1RatioR                 = 0.75; // TP1 at 0.75R: bank 33% profit & move SL to BE
input double         Tp1LotsPct                = 0.33; // 33% scale-out at TP1 (0.01 of 0.03 lots)
input double         Tp2RatioR                 = 0.0;  // TP2 disabled (0 = let 67% runner ride to HT flip)
input double         Tp2LotsPct                = 0.0;  // TP2 scale-out disabled
input double         Tp3RatioR                 = 0.0;  // TP3 full target in R (0 = let runner ride until HT flip)
input double         Tp3LotsPct                = 0.0;
input bool           EnableTwinOrders          = true; // Option 2 Twin Orders: Leg 1 Banker with Hard Broker TP + Leg 2 Trend Runner
input double         BankerTpRatioR            = 1.0;  // Banker Hard Broker TP ratio in R (default 1.0R)
input double         BreakevenTriggerR         = 1.0;  // Lock Stop Loss at Breakeven when advance reaches +R (default 1.0R)
input bool           EnableReversalExit        = true; // exit basket on heavy pullback from profit peak
input double         ReversalMinPeakAtr        = 1.5;  // minimum peak ATR advance required before reversal exit arms
input double         ReversalThresholdAtr      = 1.0;  // pullback ATR from peak that triggers reversal exit
input bool           EnableContinuationReentry = true; // re-enter when trend resumes after heavy reversal exit
input bool           EnableSrExit              = true; // exit trade when approaching/touching opposing S/R wall in profit
input double         SrExitRoomAtr             = 0.3;  // exit distance to opposing S/R wall (x ATR)
input double         SrExitMinProfitR          = 0.3;  // min profit advance in R before S/R exit activates (requires 0.3R profit before wall exit fires)
input double         SrM15ExtMinAtr            = 2.50; // min trade advance (x ATR) before entering 0.30 ATR of M15 S/R wall to arm rejection exit
input double         SrClearanceMaxChaseAtr    = 2.00; // Stage 4.1 S/R & VA clearance max chase (x ATR) from HalfTrend flip price (0 = off)

input string ActiveStrategy = "iziGold15"; // which registered strategy trades

input group "Gold M5 (iziGold5)"
input int    HtAmplitude    = 4;                  // Half Trend amplitude
input int    EmaLength      = 55;                 // confirmation EMA
input int    ConfirmCloses  = 1;                  // waiting bars after the HT arrow; entry bar (next) must OPEN beyond EMA, else signal dead until next flip
input double StopBufferATR  = 0.75;               // pad wick stop by k*ATR(14); 0 = exact wick (old behavior)
input bool   CatchupEnabled     = true;  // take a missed entry after downtime if still valid
input int    CatchupMaxAgeBars  = 12;    // signal at most this many trade-TF bars old
input double CatchupMaxChaseATR = 1.0;   // max adverse run beyond the signal close, in ATR(14)
input bool   HtfConfirm     = true;       // require higher-TF agreement before an entry: BUY needs price ABOVE the HTF EMA, SELL below (2026-08-20)
input ENUM_TIMEFRAMES HtfConfirmTf = PERIOD_M15;  // the agreeing timeframe (M15 while trading M5)
input int    HtfConfirmEma  = 55;        // EMA length on HtfConfirmTf, read at shift 1 (last CLOSED HTF bar)
input bool   HtfChopOnly    = false;     // strengthened HTF filter: gate ALWAYS on higher-TF EMA (false = gate all day, true = in chop only)
input int    HtfChopBars    = 48;        // path-efficiency window, trade-TF bars (48 = 4h of M5)
input double HtfChopEffMax  = 0.08;      // below this efficiency the tape counts as choppy; 0.06-0.10 measured as one plateau
input double HtfConfirmBufferATR = 2.0;  // price must CLEAR that EMA by this x ATR(14); 0 = side-only (pre-2026-08-20). 2.0 = middle of the 1.0-5.0 plateau that is profitable in BOTH backtest halves
input bool   Ema200Confirm  = false;     // EMA-200 (own timeframe) agreement: BUY needs price above EMA200, SELL below (2026-08-22). ALWAYS evaluated/reported (M15 column's E200); this only controls whether it may BLOCK an entry -- default off, per owner "switch off by default ... we get them in reporting"

input group "Gold M15 (iziGold15) — second lane, owner runs ONE at a time via ActiveStrategy"
input int    M15Amplitude    = 4;                  // Half Trend amplitude (same as M5 default)
input int    M15EmaLength    = 55;                 // confirmation EMA55
input int    M15ConfirmCloses = 1;                 // waiting bars after the HT arrow (M5 uses 2). 2026-08-25 trend-rider sweep (FIXED ride, 30 configs x 3 windows): confirm 1 + 1.5 ATR stop = +$9,674/17mo, BOTH halves positive, lowest dd ($1,365) — old 3 was tuned for ADR/target style and loses H1 in ride mode
input double M15ConfirmClearATR = 0.3;             // confirm close must CLEAR EMA by this x ATR(14), else the signal dies — a confirm hanging on the line is treated like a wrong-side one (owner 2026-09-01; sweep: net -0.9%, max dd -10%, dd lower in BOTH halves). 0 = plain side test
input double M15StopBufferATR = 1.75;              // pad wick stop by k*ATR(14) (M5 uses 0.75). 1.5→1.75 on 2026-08-27: MAE study over 17mo (293 trades, near-infinite stop) — 1.75 survives 95.1% of eventual winners' reversals vs 93.5%, net identical (+$9,670 vs +$9,674), win% 40.1 vs 39.4, same dd. Past 1.75 the net falls off — do not widen further without new evidence
input bool   M15CatchupEnabled     = true;  // take a missed entry after downtime if still valid (same as M5 default)
input int    M15CatchupMaxAgeBars  = 12;    // signal at most this many trade-TF bars old (same as M5 default)
input double M15CatchupMaxChaseATR = 1.0;   // max adverse run beyond the signal close, in ATR(14) (same as M5 default)
// No higher-timeframe agreement on this lane (owner 2026-08-22): the M15
// lane's only confirmation is its own EMA200 below -- the M15Htf* inputs
// that used to sit here are gone rather than left wired to nothing.
input bool   M15Ema200Confirm = true;    // EMA-200 (own timeframe) agreement: BUY needs price above EMA200, SELL below
input bool   M15RsiConfirm    = true;    // RSI(14) 70/30 agreement may BLOCK an M15 entry (owner "go" 2026-09-07). Sweep 2026-09-02: +7% net at -33% max dd, better in BOTH halves; the 2026-09-07 oversold SELL (RSI 26) that lost the day would have been refused. The M5 lane is NOT eligible (fails both halves) and only reports. Service /agree override wins over this input.
input bool   M15EnableAdds    = false;   // pyramid adds on the M15 lane (owner "go" 2026-09-07). false = pure ride, the recipe every trusted M15 number was measured on; the live ADR add + halfway ratchet turned a -$16 ride exit into -$56 on 2026-09-07. Global EnablePyramiding still applies. Service /agree override wins.

input group "Bitcoin M5 (iziBit5) — BTC/USDT M5 lane"
input int    Btc5Amplitude          = 4;                  // Half Trend amplitude
input int    Btc5EmaLength          = 55;                 // confirmation EMA
input int    Btc5ConfirmCloses      = 1;                  // waiting bars after HT arrow
input double Btc5StopBufferATR      = 1.0;                // pad wick stop by k*ATR
input int    Btc5HtfConfirmEma      = 55;                 // higher-TF bias EMA
input double Btc5HtfConfirmBufferATR= 1.5;                // price must clear higher-TF EMA by this x ATR
input double Btc5HtfChopEffMax      = 0.08;               // chop threshold
input int    Btc5HtfChopBars        = 48;                 // chop path window

input group "Bitcoin M15 (iziBit15) — BTC/USDT M15 lane"
input int    Btc15Amplitude         = 4;                  // Half Trend amplitude
input int    Btc15EmaLength         = 55;                 // confirmation EMA55
input int    Btc15ConfirmCloses     = 1;                  // waiting bars after HT arrow
input double Btc15ConfirmClearATR   = 0.3;                // confirm close must clear EMA by k*ATR
input double Btc15StopBufferATR     = 2.00;               // pad wick stop by k*ATR (2.00 for crypto wicks)

input group "Wave Retracement Early Exit (Stage 6: stage6_exit_ride.wave_retracement)"
input double WaveRetraceEmaArmAtr = 3.0;  // Tier 1 arm peak advance in ATR before bar[1] EMA21 reversal exit
input double WaveRetraceEmaRetAtr = 1.0;  // Tier 1 minimum retracement from peak in ATR for EMA21 reversal exit
input double WaveRetraceCapArmAtr = 5.0;  // Tier 2 arm peak advance in ATR for parabolic snap-back cap
input double WaveRetraceCapRetAtr = 2.5;  // Tier 2 minimum retracement from peak in ATR for parabolic snap-back cap

input group "Adaptive Equity & Spread Sizing (Option A Ladder)"
input bool   AdaptiveEquitySizing = true; // <=$100: 0.01 | $101-199: 0.02 | $200-3999: 0.03 base (floor >=0.03 if bal>=$200) | >=$4k scales
input double MaxSpreadAtrRatio    = 0.15; // Block entries & adds if live spread exceeds this fraction of ATR(14) (0=off)

input group "Multi-Asset Coexistence & Auto-Spawn"
input bool            AutoSpawnBtcChart      = true;     // Auto-spawn BTC chart if not open (runs once on Gold instance)
input string          BtcPreferredSymbol     = "BTCUSD"; // Preferred Bitcoin symbol name
input ENUM_TIMEFRAMES BtcTimeframe           = PERIOD_M15; // Timeframe for spawned Bitcoin chart (M15 default)

input group "BollStochRsi (boll_stochrsi)"
input int    BbPeriod        = 20;   // boll_stochrsi: Bollinger period
input double BbDev           = 2.0;  // boll_stochrsi: Bollinger deviation
input int    TrendCloses     = 2;    // boll_stochrsi: closes in trend zone
input int    SqueezeLookback = 100;  // boll_stochrsi: bandwidth history bars
input double SqueezePctile   = 25;   // boll_stochrsi: squeeze percentile
input int    ExpansionBars   = 2;    // boll_stochrsi: rising bars to confirm expansion
input int    RsiPeriod       = 14;   // boll_stochrsi: RSI period
input int    StochPeriod     = 14;   // boll_stochrsi: stochastic window over RSI
input int    KSmooth         = 3;    // boll_stochrsi: %K smoothing
input int    DSmooth         = 3;    // boll_stochrsi: %D smoothing

input group "SessionStructure (session_structure_v1) — shadow-only session drift lanes, SERVER hours"
input int    SsWin1StartHour = 1;    // Asia-drift LONG: documented 30y anomaly; hours 01-03 = +23.1% over this broker's own 17mo (bars_max.json study 2026-08-30)
input int    SsWin1EndHour   = 4;    // exit hour: drift measured negative from 04 (also where the live trading window starts — 01-04 was excluded for spreads)
input int    SsWin2StartHour = -1;   // optional 2nd LONG window, -1 = off. Best data-mined candidate is hour 09 (t=+2.24) but it has no academic prior — enable only after shadow stats earn it
input int    SsWin2EndHour   = -1;
input int    SsShortStartHour = -1;  // PM-fix fade SHORT, -1 = off. The academic prior says 16-17 server, but this broker's 17mo shows NO edge there (t=-0.67, bull regime) — ships disabled
input int    SsShortEndHour  = -1;

input group "Chart Design & HUD"
input bool   ShowChartHud    = true;  // Top-left institutional live Strategy & Gate HUD card
input bool   ShowChartGrid   = false; // Hide noisy MT5 background grid (clean TradingView look)
input bool   ShowWindowLines = true;  // Subtle vertical markers for 04:00 & 22:00 server trading window
input bool   ShowEma9        = false; // Context EMA 9 (off by default — unused by strategy)
input bool   ShowEma21       = true;  // Subtle dotted EMA 21 (Stage 6 wave_retracement reference)

input group "Chart panels — plugin indicators below the candles (display only)"
input bool   ShowRsiPanel  = false;  // RSI removed from charts; true re-attaches RSI(14) in its own subwindow (chart TF)
input bool   ShowMacdPanel = false;  // MACD removed from charts; true re-attaches MACD(12,26,9) in its own subwindow (chart TF)

input group "S/R zones — three timeframe tiers drawn as outlines (spec 2026-09-05)"
input bool   ShowSrBoxes          = true;          // draw the zone outlines on the chart (light blue support / light yellow resistance; no fill)
input bool   SrNearestOnly        = true;          // battleground filter: draw only nearest active Resistance & Support (eliminates screen clutter)
input bool   SrEnforceEntry       = true;          // block new entries approaching or inside opposing S/R wall (true = enforce entry/re-entry block & wait for 0.3 ATR clearance)
input int    SrMaxSpanBars        = 40;            // max historical bars to span backwards (0 = full history; 40 keeps chart clean)
input double SrVisualMaxHeightPts = 250;           // max visual box height in points (250 pts = $2.50 / 25 pips; 0 = uncapped)
input string SrTiers              = "H4,H1";       // tiers the entry/pyramid verdict honours (drawing always shows all three; M15 extended exit queries M15 directly)
input double SrRoomAtr            = 0.3;           // "wall" = opposing box within this x ATR(14, lane TF) of the entry, or containing it (tightened to 0.3 ATR so only walls directly touching price block)
input int    SrPivotWing          = 3;             // fractal wing: bars each side a swing must dominate
input double SrMinHeightAtr       = 0.05;          // box height floor, x tier ATR(14) (reduced from 0.15 for precision)
input double SrMaxHeightAtr       = 0.20;          // box height cap, x tier ATR(14) (reduced from 0.60 for precision)
input double SrMergeAtr      = 0.50;          // a pivot within this of a box merges into it (adds a touch)
input double SrBreakAtr      = 0.25;          // a CLOSE beyond a box by this kills it (0.25 ATR cleans broken walls faster)
input int    SrKeepPerRole   = 3;             // nearest boxes kept per role per tier (3 -> at most 18 boxes)
input int    SrLookbackH4    = 300;           // seeding depth per tier, tier bars
input int    SrLookbackH1    = 400;
input int    SrLookbackM15   = 400;

input group "Volume Profile (VPVR)"
input bool            ShowVolumeProfile = true;   // Draw compact right-docked Volume Profile histogram
input bool            ShowVpRails       = true;   // Always draw Stage 7 VAH / POC / VAL rails & trigger tags
input ENUM_VP_ANCHOR  VpAnchor          = VP_ANCHOR_RIGHT_MARGIN; // Alignment: RIGHT_MARGIN (unobstructed far-right lane)
input ENUM_VP_THEME   VpTheme           = VP_THEME_INSTITUTIONAL; // Palette: INSTITUTIONAL (muted slate/graphite + amber POC)
input bool            VpShowDelta       = false;  // Buy vs sell delta split (false = clean muted monochrome slate)
input int             VpLookbackBars    = 100;    // Lookback bars for Volume Profile calculation
input int             VpBins            = 28;     // Price bucket count
input double          VpValueAreaPct    = 0.70;   // Value Area volume percentage (0.70 = 70%)
input int             VpMaxBarWidth     = 7;      // Max histogram bar width in chart bars (fits dedicated +10..+17 lane)

CStrategyRegistry g_registry;
CAlerts        g_alerts;
CAiApi         g_api;
CUiApi         g_ui;
CTransport     g_transport;
CSignalManager g_sm;
CNewsGuard     g_news;
CEntryPipeline g_entryPipeline;
CRiskManager   g_risk;
CTradeManager  g_trades;
CTradeBoxes    g_tradeBoxes;
CVolumeProfile g_volumeProfile;
CChartHud      g_hud;
CWaveEngine    g_wave;
int            g_atrHandle = INVALID_HANDLE;
CChartPanels   g_chartPanels;
CSrZoneSet     g_srZones;   // shared by every lane: zones are not lane-specific
CSrBoxes       g_srBoxes;
string         g_lastGateStatus  = "";
bool           g_lastGateBlocked = false;
string         g_lastVpEnergyTag = "";
datetime       g_lastWinDrawBar  = 0;
datetime       g_lastVpDrawnBar  = 0;
ulong          g_lastManageMs    = 0;
ulong          g_lastContEntryMs = 0;
ulong          g_lastVisualMs    = 0;

// TradeManager's ATR must be the ACTIVE LANE's trade-TF ATR, not the EA's
// TradeTimeframe (2026-09-01, owner: "the adds are too quick for m15"): with
// the M15 lane active, adds were spacing on 1.0 x M5 ATR (~$5) instead of
// M15 ATR (~$9) — modeled over 17 months that costs ~80% of the lane's net
// (+$458/dd $817 vs +$2,407/dd $586) AND raises drawdown. Every backtest
// always used the trading TF's own ATR, so this also closes a live-vs-replay
// divergence. Called at init and after every successful lane switch.
bool              g_isTradingChart    = true;
ENUM_TIMEFRAMES   g_configuredTradeTf = PERIOD_M15;

void ResolveTradingRole()
  {
   g_configuredTradeTf = TradeTimeframe;
   string stratPref = ActiveStrategy;
   if(StringFind(stratPref, "15") >= 0)
      g_configuredTradeTf = PERIOD_M15;
   else if(StringFind(stratPref, "5") >= 0)
      g_configuredTradeTf = PERIOD_M5;

   g_isTradingChart = (Period() == g_configuredTradeTf);
  }

void SyncAtrToActiveLane()
  {
   ENUM_TIMEFRAMES tf = g_isTradingChart ? g_configuredTradeTf : Period();
   CStrategy *active = g_registry.Active();
   if(active != NULL && active.TradeTf() != PERIOD_CURRENT)
      tf = active.TradeTf();
   // Never call IndicatorRelease(g_atrHandle) here because MQL5 shares indicator handles
   // with the active strategy's m_atrHandle when (_Symbol, tf, 14) match!
   g_atrHandle = iATR(_Symbol, tf, 14);
   PrintFormat("XauAssistant: ATR handle now %s (active lane %s)",
               StringSubstr(EnumToString(tf), 7),
               (active != NULL ? active.Id() : "none"));
  }

double GetSafeAtr()
  {
   ENUM_TIMEFRAMES tf = g_isTradingChart ? g_configuredTradeTf : Period();
   CStrategy *active = g_registry.Active();
   if(active != NULL && active.TradeTf() != PERIOD_CURRENT)
      tf = active.TradeTf();
   double atrBuf[];
   if(g_atrHandle == INVALID_HANDLE)
      g_atrHandle = iATR(_Symbol, tf, 14);
   if(g_atrHandle != INVALID_HANDLE)
     {
      if(CopyBuffer(g_atrHandle, 0, 1, 1, atrBuf) == 1 && atrBuf[0] > 0 && atrBuf[0] != EMPTY_VALUE)
         return atrBuf[0];
      if(CopyBuffer(g_atrHandle, 0, 2, 1, atrBuf) == 1 && atrBuf[0] > 0 && atrBuf[0] != EMPTY_VALUE)
         return atrBuf[0];
      g_atrHandle = iATR(_Symbol, tf, 14);
      if(g_atrHandle != INVALID_HANDLE && CopyBuffer(g_atrHandle, 0, 1, 1, atrBuf) == 1 && atrBuf[0] > 0 && atrBuf[0] != EMPTY_VALUE)
         return atrBuf[0];
     }
   double sumRange = 0.0;
   int cnt = 0;
   for(int k = 1; k <= 5; k++)
     {
      double r = iHigh(_Symbol, tf, k) - iLow(_Symbol, tf, k);
      if(r > 0.0) { sumRange += r; cnt++; }
     }
   if(cnt > 0) return sumRange / cnt;
   return 10 * _Point;
  }
datetime       g_lastBar = 0;
bool           g_debugFired = false;
string         g_pendingSwitch = "";
ENUM_EXEC_MODE g_execMode = EXEC_MANUAL;
// Supervisory-agent governor: when true, NEW auto entries are refused while
// open-basket management, exits and every risk gate keep working. Distinct
// from MANUAL mode on purpose (the owner's mode is not overwritten).
bool g_agentPaused = false;
// Effective heartbeat interval. MT5 keeps a chart EA's SAVED input values
// across recompiles, so a changed source default never reaches a running
// instance; the service is authoritative and the EA re-arms its timer.
int g_heartbeatSec = 0;
ENUM_ENTRY_MODE g_entryMode = ENTRY_ADR;

// --- Per-bar spread telemetry (ea-scope spec §3) ---------------------------
// OnTimer samples SYMBOL_SPREAD every HeartbeatSec (1 s) into an
// accumulator; when OnTick sees a new bar it snapshots the accumulator as
// the CLOSED bar's min/avg/max (posted with /analyze) and resets it for the
// forming bar. All zeros when no samples landed (fresh attach, weekend).
int    g_sprSamples = 0;
double g_sprMin = 0.0, g_sprMax = 0.0, g_sprSum = 0.0;
double g_barSprMin = 0.0, g_barSprAvg = 0.0, g_barSprMax = 0.0;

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
   else
     {
      g_barSprMin = 0.0;
      g_barSprAvg = 0.0;
      g_barSprMax = 0.0;
     }
   g_sprSamples = 0;
  }

// CUiSink (bridges TradeManager to the UI service) lives in UiSink.mqh; wired
// up (Init) in OnInit once its dependencies (registry/UI/boxes/reconciler)
// exist.
CUiSink     g_uiSink;
CReconciler g_recon;

// --- Single-instance guard (2026-08-24) ------------------------------------
// mt5-start.ini [StartUp] auto-attaches this EA to a fresh XAUUSD M5 chart on
// EVERY terminal boot, while the restored profile may still carry its own
// copy — without a guard both would trade the same magic. Rule: the NEWEST
// attachment wins. Every instance writes a random token into a per-symbol
// terminal global at init; an instance whose token no longer matches knows it
// was superseded and removes itself (ExpertRemove) on its next timer tick,
// and OnTick refuses to trade in the ≤5 s window before that tick lands.
// Tokens, not chart IDs: globals hold doubles, and chart IDs (~1.3e17) exceed
// double's exact-integer range, so two near-consecutive IDs could round to
// the same value. The global is never deleted — a stale token after a crash
// or manual removal is simply overwritten by the next attachment's claim.
// Side effect the owner relies on: attaching the EA to ANY chart "moves" it
// there — the previous instance steps down by itself.
double g_instToken = 0.0;
string OwnerKey()  { return "XAU_OWNER_" + _Symbol + "_" + EnumToString(Period()); }
bool   IsOwner()   { return GlobalVariableGet(OwnerKey()) == g_instToken; }
void ClaimOwnership()
  {
   MathSrand((int)GetMicrosecondCount() + (int)ChartID());
   // integer-valued, < 2^45 — exactly representable in the global's double
   g_instToken = (double)((long)GetMicrosecondCount() % 1000000000) * 32768.0
                 + (double)MathRand() + 1.0;
   GlobalVariableSet(OwnerKey(), g_instToken);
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
   ChartSetInteger(0, CHART_AUTOSCROLL, true);
   ChartNavigate(0, CHART_END, 0);
   ChartRedraw();
  }

void EnsureChartView()
  {
   static bool s_done = false;
   if(!s_done)
     {
      ChartSetInteger(0, CHART_SCALE, 4);
      ChartSetInteger(0, CHART_SHIFT, true);
      ChartSetDouble(0, CHART_SHIFT_SIZE, 25.0);
      ChartSetInteger(0, CHART_AUTOSCROLL, true);
      ChartNavigate(0, CHART_END, 0);
      ChartRedraw(0);
      s_done = true;
     }
  }

void DrawTradingWindowMarkers()
  {
   if(!ShowWindowLines)
     {
      ObjectsDeleteAll(0, "xau_win_");
      return;
     }
   datetime bar0 = iTime(_Symbol, PERIOD_CURRENT, 0);
   if(bar0 <= 0 || bar0 == g_lastWinDrawBar) return;
   g_lastWinDrawBar = bar0;

   ObjectsDeleteAll(0, "xau_win_");
   int winStart = g_risk.WinStartHour();
   int winEnd   = g_risk.WinEndHour();

   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   dt.hour = 0; dt.min = 0; dt.sec = 0;
   datetime todayMidnight = StructToTime(dt);

   for(int d = 0; d < 3; d++)
     {
      datetime dayBase = todayMidnight - d * 86400;
      datetime tOpen   = dayBase + winStart * 3600;
      datetime tClose  = dayBase + winEnd   * 3600;

      string nOpen = "xau_win_open_" + (string)d;
      if(ObjectCreate(0, nOpen, OBJ_VLINE, 0, tOpen, 0))
        {
         ObjectSetInteger(0, nOpen, OBJPROP_COLOR, C'42,56,74');
         ObjectSetInteger(0, nOpen, OBJPROP_STYLE, STYLE_DOT);
         ObjectSetInteger(0, nOpen, OBJPROP_WIDTH, 1);
         ObjectSetInteger(0, nOpen, OBJPROP_BACK, true);
         ObjectSetInteger(0, nOpen, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, nOpen, OBJPROP_HIDDEN, true);
         ObjectSetString(0, nOpen, OBJPROP_TOOLTIP, StringFormat("Trading window OPEN (%02d:00 srv)", winStart));
        }

      string nClose = "xau_win_close_" + (string)d;
      if(ObjectCreate(0, nClose, OBJ_VLINE, 0, tClose, 0))
        {
         ObjectSetInteger(0, nClose, OBJPROP_COLOR, C'66,46,56');
         ObjectSetInteger(0, nClose, OBJPROP_STYLE, STYLE_DOT);
         ObjectSetInteger(0, nClose, OBJPROP_WIDTH, 1);
         ObjectSetInteger(0, nClose, OBJPROP_BACK, true);
         ObjectSetInteger(0, nClose, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, nClose, OBJPROP_HIDDEN, true);
         ObjectSetString(0, nClose, OBJPROP_TOOLTIP, StringFormat("Trading window CLOSE (%02d:00 srv)", winEnd));
        }
     }
  }

void UpdateWaveEngine(double atrVal)
  {
   CStrategy *active = g_registry.Active();
   long wid = (active != NULL) ? active.WaveId() : 0;
   g_wave.Update(active, &g_srZones, g_entryPipeline.m_stage7,
                 atrVal, g_risk.GetCurrentAdx(),
                 (g_trades.OpenCount() > 0),
                 g_trades.IsWaveStopped(wid));
  }

void SetGateStatus(string status, bool blocked)
  {
   g_lastGateStatus  = status;
   g_lastGateBlocked = blocked;
  }

void UpdateChartVisuals(bool forceVp = false)
  {
   ulong nowMs = GetTickCount64();
   if(!forceVp && g_lastVisualMs > 0 && (nowMs - g_lastVisualMs) < 900)
      return;
   g_lastVisualMs = nowMs;

   CStrategy *active = g_registry.Active();
   ENUM_SIGNAL waveDir = (active != NULL) ? active.TrendDirection() : SIGNAL_NONE;

   // 1. Subtle 04:00 / 22:00 trading window vertical lines (redraws only on new bar)
   DrawTradingWindowMarkers();

   // 2. Snapshot-synced Volume Profile — only redraw chart objects on new closed bar or explicit force
   g_entryPipeline.m_stage7.RefreshSnapshot();
   SVpSnapshot vpSnap;
   vpSnap.Reset();
   bool hasVp = g_entryPipeline.m_stage7.GetSnapshot(vpSnap);
   bool vpStageOn = g_entryPipeline.m_stage7.IsEnabled();
   bool drawRails = ShowVpRails && vpStageOn && hasVp;
   bool drawHist  = ShowVolumeProfile && hasVp && (vpStageOn || g_entryPipeline.m_stage7.ShouldDrawChart());
   datetime vpBar = iTime(_Symbol, PERIOD_M15, 1);
   if(drawRails || drawHist)
     {
      if(forceVp || vpBar != g_lastVpDrawnBar)
        {
         g_volumeProfile.DrawFromSnapshot(vpSnap, waveDir, drawRails, drawHist, forceVp);
         g_lastVpDrawnBar = vpBar;
        }
     }
   else if(g_lastVpDrawnBar != 0 || forceVp)
     {
      g_volumeProfile.Clear();
      g_lastVpDrawnBar = 0;
     }

   // 3. Live basket telemetry -> dynamic TradeBox SL/BE/TRAIL + live ±R/$ badge + HUD
   int openCount = g_trades.OpenCount();
   double basketLots = 0.0, basketPnl = 0.0, liveSl = 0.0, basketR = 0.0;
   string basketDir = "", slState = "SL";
   double atrVal = GetSafeAtr();
   if(openCount > 0)
     {
      long magic = g_trades.Magic();
      double oldestEntry = 0.0;
      long oldestTk = -1;
      for(int i = 0; i < PositionsTotal(); i++)
        {
         ulong tk = PositionGetTicket(i);
         if(tk == 0) continue;
         if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         if(PositionGetInteger(POSITION_MAGIC) != magic) continue;
         basketLots += PositionGetDouble(POSITION_VOLUME);
         basketPnl  += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
         long thisTk = (long)PositionGetInteger(POSITION_TICKET);
         if(oldestTk < 0 || thisTk < oldestTk)
           {
            oldestTk    = thisTk;
            oldestEntry = PositionGetDouble(POSITION_PRICE_OPEN);
            liveSl      = PositionGetDouble(POSITION_SL);
            basketDir   = (PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY) ? "BUY" : "SELL";
           }
        }
      double rDist = g_tradeBoxes.InitialRiskDist();
      if(rDist <= 0.0 && oldestEntry > 0.0 && liveSl > 0.0)
         rDist = MathAbs(oldestEntry - liveSl);
      double curPx = (basketDir == "BUY") ? SymbolInfoDouble(_Symbol, SYMBOL_BID) : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(rDist > 0.0 && oldestEntry > 0.0 && curPx > 0.0)
         basketR = ((basketDir == "BUY") ? (curPx - oldestEntry) : (oldestEntry - curPx)) / rDist;

      if(liveSl > 0.0 && oldestEntry > 0.0)
        {
         double tol = (atrVal > 0.0) ? (0.08 * atrVal) : (15.0 * _Point);
         if((basketDir == "BUY" && liveSl > oldestEntry + tol) ||
            (basketDir == "SELL" && liveSl < oldestEntry - tol))
            slState = "TRAIL";
         else if(MathAbs(liveSl - oldestEntry) <= tol)
            slState = "BE";
        }
      g_tradeBoxes.OnTickUpdate(liveSl, basketPnl, basketR);
     }

   // 4. Compact institutional top-left HUD
   double spreadPts = (double)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
   double spreadPrice = spreadPts * _Point;
   double spreadAtrRatio = (atrVal > 0.0) ? (spreadPrice / atrVal) : 0.0;
   string laneId    = (active != NULL) ? active.Id() : ActiveStrategy;
   string execStr   = (g_execMode == EXEC_AUTO) ? "AUTO" : "MANUAL";
   string entryStr  = (g_entryMode == ENTRY_FIXED) ? StringFormat("FIXED %.2f", FixedLots)
                    : ((g_entryMode == ENTRY_HYBRID) ? "HYBRID" : "ADR");
   string waveStr   = SignalToString(waveDir);

   UpdateWaveEngine(atrVal);
   string vpEnergyTag = "";
   if(vpStageOn && hasVp)
     {
      ENUM_SIGNAL vpDir = (openCount > 0) ? ((basketDir == "BUY") ? SIGNAL_BUY : SIGNAL_SELL) : waveDir;
      if(vpDir == SIGNAL_BUY || vpDir == SIGNAL_SELL)
        {
         double vpPx = (vpDir == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
         double vpSc = 1.0; bool vpPyr = true, vpHb = false; string vpW = "";
         ENUM_VP_ENERGY vpE = g_entryPipeline.m_stage7.EvaluateEnergy(vpDir, vpPx, g_risk.GetCurrentAdx(), false, vpSc, vpPyr, vpHb, vpW);
         vpEnergyTag = vpHb ? "EXTREME" : CStage7VolumeProfile::EnergyToString(vpE);
        }
     }
   g_lastVpEnergyTag = vpEnergyTag;

   g_hud.Render(laneId, execStr, entryStr, g_isTradingChart, g_agentPaused,
                g_risk.InTradingWindow(), g_risk.WinStartHour(), g_risk.WinEndHour(),
                spreadPts, spreadAtrRatio, MaxSpreadAtrRatio,
                openCount, basketDir, basketLots, basketPnl, basketR, slState,
                waveStr, g_lastGateStatus, g_lastGateBlocked,
                vpStageOn && hasVp, vpSnap.val, vpSnap.poc, vpSnap.vah,
                g_risk.DrawdownPct(), g_risk.MaxDdPct(),
                g_risk.DailyLossUsedPct(), g_risk.MaxDailyLossPct(),
                g_risk.NewsBlackout(), vpEnergyTag, g_wave.PhaseTag(),
                g_risk.IsWeekendClosed(), (TerminalInfoInteger(TERMINAL_CONNECTED) != 0));
  }

// Global-variable-key migration and reconcile-on-reconnect (g_recon) live in
// Reconciler.mqh; wired up (Init) in OnInit before ReconcileOfflineCloses runs.

int OnInit()
  {
   g_alerts.SetPopupEnabled(EnableAlertPopup);
   if(ExecutionMode == EXEC_AUTO && !AllowLiveTrading &&
      AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL)
     {
      g_alerts.Notify("XauAssistant: AUTO on LIVE account blocked (AllowLiveTrading=false)");
      return INIT_FAILED;
     }
   if(AccountInfoInteger(ACCOUNT_MARGIN_MODE) != ACCOUNT_MARGIN_MODE_RETAIL_HEDGING)
      Print("XauAssistant: ⚠️ WARNING — Account is NOT in Hedging mode! Wide Banker pyramiding requires a Hedging MT5 account.");
   ClaimOwnership();   // newest attachment wins; any older instance steps down
   g_execMode = ExecutionMode;
   g_entryMode = EntryMode;
   // S/R zone engine (spec 2026-09-05): built before the lanes so both
   // HalfTrend instances can be handed the shared pointer. Fail-open by
   // construction — an unreadable tier stays empty and the verdict is -1.
   SrParams srp;
   srp.wing = SrPivotWing; srp.minHeightAtr = SrMinHeightAtr; srp.maxHeightAtr = SrMaxHeightAtr;
   srp.mergeAtr = SrMergeAtr; srp.breakAtr = SrBreakAtr; srp.keepPerRole = SrKeepPerRole;
   g_srZones.Init(srp, SrLookbackH4, SrLookbackH1, SrLookbackM15);
   g_srBoxes.Init(&g_srZones, ShowSrBoxes, SrNearestOnly, SrMaxSpanBars, SrVisualMaxHeightPts);
   g_wave.Init(2.50, SrRoomAtr, SrClearanceMaxChaseAtr);
   g_registry.Register(new CStrategy());   // "stub" — kept as a shadow baseline
   if(IsBtcSymbol(_Symbol))
     {
      // Bitcoin M5 lane (iziBit5)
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

      // Bitcoin M15 lane (iziBit15)
      CHalfTrendEmaStrategy *laneBtc15 = new CHalfTrendEmaStrategy("iziBit15", PERIOD_M15, Btc15Amplitude, Btc15EmaLength,
                          Btc15ConfirmCloses, Btc15StopBufferATR,
                          M15CatchupEnabled, M15CatchupMaxAgeBars, M15CatchupMaxChaseATR,
                          false, PERIOD_H1, 55, 0.0, false, 48, 0.08, M15Ema200Confirm,
                          Btc15ConfirmClearATR,
                          M15RsiConfirm, true,
                          M15EnableAdds, true);
      laneBtc15.SetSrZones(&g_srZones, SrTiers, SrRoomAtr);
      laneBtc15.SetSrConfirm(SrEnforceEntry);
      laneBtc15.SetShowContextEmas(ShowEma9, ShowEma21);
      laneBtc15.SetSrClearanceMaxChase(SrClearanceMaxChaseAtr);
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
                          false, PERIOD_H1, 55, 0.0, false, 48, 0.08, M15Ema200Confirm,
                          M15ConfirmClearATR,
                          M15RsiConfirm, true,      // RSI 70/30: eligible to enforce (sweep-earned)
                          M15EnableAdds, true);     // adds switchable on this lane only
      laneM15.SetSrZones(&g_srZones, SrTiers, SrRoomAtr);
      laneM15.SetSrConfirm(SrEnforceEntry);
      laneM15.SetShowContextEmas(ShowEma9, ShowEma21);
      laneM15.SetSrClearanceMaxChase(SrClearanceMaxChaseAtr);
      g_registry.Register(laneM15);
     }

   ResolveTradingRole();

   string effectiveStrat = ActiveStrategy;
   long   effectiveMagic = MagicNumber;

   // Multi-Asset smart defaults (Gold vs Bitcoin):
   // Resolve effective strategy based on trading chart vs monitor chart role.
   // Offset MagicNumber so both Gold and BTC instances operate concurrently.
   if(IsBtcSymbol(_Symbol))
     {
      if(effectiveMagic == 20260729)
         effectiveMagic = 20260730;

      if(g_isTradingChart)
         effectiveStrat = (g_configuredTradeTf == PERIOD_M15) ? "iziBit15" : "iziBit5";
      else
         effectiveStrat = (Period() == PERIOD_M15) ? "iziBit15" : "iziBit5";
     }
   else
     {
      // Gold chart: map legacy aliases or select default based on configured trade timeframe
      if(effectiveStrat == "izi5") effectiveStrat = "iziGold5";
      else if(effectiveStrat == "izi15") effectiveStrat = "iziGold15";

      if(g_isTradingChart)
         effectiveStrat = (g_configuredTradeTf == PERIOD_M15) ? "iziGold15" : "iziGold5";
      else
         effectiveStrat = (Period() == PERIOD_M15) ? "iziGold15" : "iziGold5";
     }

   if(!g_registry.SetActive(effectiveStrat))
     {
      g_alerts.Notify("iziBot: unknown ActiveStrategy '" + effectiveStrat + "'");
      return INIT_FAILED;
     }
   g_recon.MigrateGlobalKeys();
   if(ApplyChartTheme) ApplyDarkTheme();

   // Chart view configuration: zoom in, shift end of chart from right border (25% margin) + autoscroll
   ChartSetInteger(0, CHART_SCALE, 4);
   ChartSetInteger(0, CHART_SHIFT, true);
   ChartSetDouble(0, CHART_SHIFT_SIZE, 25.0);
   ChartSetInteger(0, CHART_AUTOSCROLL, true);
   ChartNavigate(0, CHART_END, 0);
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
   g_entryPipeline.m_stage7.Init(VpLookbackBars, VpBins, VpValueAreaPct);
   g_uiSink.Init(&g_registry, &g_ui, &g_tradeBoxes, &g_recon, &g_news, &g_volumeProfile);
   // Key shapes are settled (MigrateGlobalKeys) and g_ui is initialized
   // (base URL/timeout) — safe to back-fill any offline closes now.
   g_recon.ReconcileOfflineCloses();
   g_news.Init(NewsGuardEnabled, NewsBlackoutMin);
   g_entryPipeline.Init();
   g_risk.Init(RiskPerTradePct, MaxDrawdownPct, MaxSpreadPoints, AdxTrendThreshold,
               TradingWindowStartHour, TradingWindowEndHour, MaxDailyExposureMin,
               MaxDailyLossPct, effectiveMagic, TradeTimeframe, &g_news);
   g_trades.Init(&g_risk, effectiveMagic, EnablePyramiding, MaxPositions,
                 AddTriggerATR, FirstAddTriggerATR, ProfitTargetPct, StopAtrMult,
                 TrailLockPct, TrailActivateR, &g_uiSink);
   g_trades.SetSrZones(&g_srZones, SrTiers, SrPyramidRoomAtr, SrPyramidGuard);
   g_trades.SetFixedSizing(UseFixedLot || (g_entryMode == ENTRY_FIXED), FixedLots);
   g_trades.SetTwinOrders(EnableTwinOrders, BankerTpRatioR, BreakevenTriggerR);
   g_trades.SetWaveRetracementParams(WaveRetraceEmaArmAtr, WaveRetraceEmaRetAtr,
                                     WaveRetraceCapArmAtr, WaveRetraceCapRetAtr);
   g_trades.SetAdaptiveEquitySizing(AdaptiveEquitySizing, MaxSpreadAtrRatio);
   g_trades.SetPartialScaleOut(EnableMultiStageTp, Tp1RatioR, Tp1LotsPct, Tp2RatioR, Tp2LotsPct, Tp3RatioR, Tp3LotsPct);
   g_trades.SetReversalExit(EnableReversalExit, ReversalMinPeakAtr, ReversalThresholdAtr, EnableContinuationReentry);
   g_trades.SetSrExit(EnableSrExit, SrExitRoomAtr, SrExitMinProfitR);
   g_trades.SetSrM15ExtMinAtr(SrM15ExtMinAtr);
   // Re-arm chart box tracking if a basket was already open before this
   // OnInit (recompile auto-reload, terminal restart, chart re-attach) —
   // otherwise the live box would never receive its final OnClose.
   g_tradeBoxes.RecoverFromPositions(effectiveMagic);
   // Repaint fix (2026-08-26): g_lastBar survives a chart-timeframe switch
   // (MQL5 keeps module globals on REASON_CHARTCHANGE), so after OnDeinit
   // wiped the painted lines, OnTick's new-bar gate would defer the
   // warm-up repaint until the NEXT trading-TF bar — up to minutes of
   // blank chart. Resetting the latch makes the first tick after ANY
   // re-init run ProcessBar (warm-up replay -> full repaint), identical to
   // the already-guarded recompile/restart path.
   g_lastBar = 0;
   SyncAtrToActiveLane();
   g_srZones.Update();
   g_srBoxes.Redraw();
   if(g_registry.Active() != NULL) g_registry.Active().EnsurePainted();
   UpdateChartVisuals(true);
   g_chartPanels.Init(ShowRsiPanel, ShowMacdPanel);
   g_heartbeatSec = (HeartbeatSec >= 1 && HeartbeatSec <= 60) ? HeartbeatSec : 1;
   EventSetTimer(g_heartbeatSec);
   ChartSetString(0, CHART_COMMENT, "");
   if(g_isTradingChart)
     {
      PrintFormat("iziBot: [TRADING ACTIVE] Symbol: %s | Timeframe: %s | Active Lane: %s | Magic: %d",
                  _Symbol, EnumToString(Period()), effectiveStrat, effectiveMagic);
     }
   else
     {
      string targetTfStr = (g_configuredTradeTf == PERIOD_M15) ? "M15" : "M5";
      string chartTfStr  = (Period() == PERIOD_M15) ? "M15" : (Period() == PERIOD_M5 ? "M5" : EnumToString(Period()));
      PrintFormat("iziBot: [CHART SECURITY: MONITOR ONLY] Symbol: %s (%s) — trading is locked to %s. All %s signals & entries are DISABLED.",
                  _Symbol, chartTfStr, targetTfStr, chartTfStr);
     }
   return INIT_SUCCEEDED;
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

ENUM_VP_ENERGY SyncLiveVpGuard(ENUM_SIGNAL dir)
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
   g_trades.SetVolumeProfileGuard(
      g_entryPipeline.m_stage7.UseNoPocAdds(),
      g_entryPipeline.m_stage7.CurrentPoc(),
      (int)vpE);
   return vpE;
  }

void SyncPipelineToComponents()
  {
   bool hasOverrides = (g_ui.LastEntryModules() != "");
   for(int i = 0; i < g_registry.Count(); i++)
     {
      CStrategy *st = g_registry.Get(i);
      if(st == NULL) continue;
      if(hasOverrides)
         g_entryPipeline.m_stage3.SyncStrategyOverrides(st);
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
   g_trades.SetPyramidPipelineFlags(
      g_entryPipeline.m_stage5.AllowAdd1(),
      g_entryPipeline.m_stage5.AllowAdd2(),
      g_entryPipeline.m_stage5.RequireEma55(),
      g_entryPipeline.m_stage5.UseSrGuard(),
      g_entryPipeline.m_stage5.UseInternalSl());
   g_trades.SetExitRidePipelineFlags(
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
      g_entryPipeline.m_stage6.SrWallM15Extended());
   SyncLiveVpGuard(g_trades.BasketDirection());
   g_uiSink.SetVolumeProfileDraw(ShowVolumeProfile);
   UpdateChartVisuals(false);
  }

void CheckContinuousEntry()
  {
   if(g_trades.OpenCount() > 0) return;
   CStrategy *active = g_registry.Active();
   if(active == NULL) return;
   if(!g_entryPipeline.m_stage4.IsEnabled()) return;

   double atrVal = GetSafeAtr();
   if(atrVal <= 0.0) return;

   SEntryContext ctx;
   BuildEntryContext(ctx, active, atrVal, false);
   if(ctx.currentBid <= 0.0) return;

   string why = "";
   if(!g_entryPipeline.CheckPreEntryGates(ctx, why))
     {
      if(why != "") SetGateStatus(why, true);
      return;
     }
   // Pre-entry gates are now clear — drop any stale paused/spread/window block from the HUD.
   if(g_lastGateBlocked) SetGateStatus("", false);

   double adxNow = g_risk.GetCurrentAdx();
   UpdateWaveEngine(atrVal);

   // WaveEngine WAITING_BREAK clearance (H4 wall or extreme HVN >= 2.50x shelf breakout within <= 2.00 ATR chase)
   if(g_wave.IsWaitingBreak())
     {
      ENUM_SIGNAL wDir = g_wave.State().dir;
      double livePx = (wDir == SIGNAL_BUY) ? ctx.currentAsk : ctx.currentBid;
      string wbReason = "";
      ENUM_SIGNAL wbSig = g_wave.CheckWaitingBreakout(livePx, atrVal, wbReason);
      if(wbSig == SIGNAL_BUY || wbSig == SIGNAL_SELL)
        {
         double vpScale = 1.0; bool vpAllowPyr = true, vpHardBlock = false; string vpWhy = "";
         ENUM_VP_ENERGY vpE = g_entryPipeline.m_stage7.EvaluateEnergy(wbSig, livePx, adxNow, true, vpScale, vpAllowPyr, vpHardBlock, vpWhy);
         if(!vpHardBlock)
           {
            g_trades.SetVolumeProfileGuard(g_entryPipeline.m_stage7.UseNoPocAdds(), g_entryPipeline.m_stage7.CurrentPoc(), (int)vpE);
            double slPx = active.StopPrice(wbSig);
            bool opened = g_trades.OnSignal(wbSig, atrVal, slPx, true, FixedLots,
                                            false, (int)g_entryMode, 1.0, 0.0, wbReason, true, vpScale);
            if(opened)
              {
               SetGateStatus("", false);
               g_trades.SetActiveWave(active.WaveId());
               PrintFormat("XauAssistant: 🚀 [WaveEngine] %s opened at %.2f (%s | VP %s)",
                           SignalToString(wbSig), livePx, wbReason, CStage7VolumeProfile::EnergyToString(vpE));
               return;
              }
           }
        }
     }

   // Stage 4.1: S/R & VA block clearance
   ENUM_SIGNAL sig = g_entryPipeline.m_stage4.m_srClearance.TrySignal(ctx);
   if(sig == SIGNAL_BUY || sig == SIGNAL_SELL)
     {
      double vpPx = (sig == SIGNAL_BUY) ? ctx.currentAsk : ctx.currentBid;
      double vpScale = 1.0; bool vpAllowPyr = true, vpHardBlock = false; string vpWhy = "";
      ENUM_VP_ENERGY vpE = g_entryPipeline.m_stage7.EvaluateEnergy(sig, vpPx, adxNow, true, vpScale, vpAllowPyr, vpHardBlock, vpWhy);
      if(vpHardBlock)
        {
         active.MarkVpDeferred(sig);
         SetGateStatus("Stage 7 VP (" + vpWhy + ")", true);
         PrintFormat("XauAssistant: 🚫 S/R clearance %s hard-blocked by Stage 7 VP: %s", SignalToString(sig), vpWhy);
         return;
        }
      g_trades.SetVolumeProfileGuard(g_entryPipeline.m_stage7.UseNoPocAdds(), g_entryPipeline.m_stage7.CurrentPoc(), (int)vpE);
      bool opened = g_trades.OnSignal(sig, atrVal, ctx.stopPrice, true, FixedLots,
                                      false, (int)g_entryMode, 1.0, 0.0, ctx.entryReason, true, vpScale);
      if(opened)
        {
         SetGateStatus("", false);
         g_trades.SetActiveWave(active.WaveId());
         PrintFormat("XauAssistant: ⚡ Opened %s (scale=%.2fx, %s) on S/R clearance / breakout (wave #%I64d) at %.2f",
                     SignalToString(sig), vpScale, CStage7VolumeProfile::EnergyToString(vpE), active.WaveId(), vpPx);
         return;
        }
     }

   // Stage 4.3: S/R breakout re-entry
   if(g_entryPipeline.m_stage4.m_srBreakout.EnabledForExecution())
     {
      ENUM_SIGNAL reSig = SIGNAL_NONE;
      double reSl = 0.0, exitPx = 0.0;
      // Cancel breakout re-entry ONLY when HalfTrend actually flips direction away from the armed
      // direction — never via ConditionStillTrue(), which requires a green/red directional bar[1]
      // and therefore immediately self-cancelled right after an S/R wall rejection pullback.
      ENUM_SIGNAL armedDir = (ENUM_SIGNAL)(long)GlobalVariableGet(g_trades.SrReentryDirKeyPub());
      ENUM_SIGNAL htDir    = active.TrendDirection();
      bool condOk = (!g_entryPipeline.m_stage4.m_srBreakout.m_conditionValid.IsEnabled())
                    || (htDir != SIGNAL_NONE && armedDir != SIGNAL_NONE && htDir == armedDir);
      if(g_trades.CheckSrBreakoutReentry(atrVal, condOk, reSig, reSl, exitPx))
        {
         double vpPx = (reSig == SIGNAL_BUY) ? ctx.currentAsk : ctx.currentBid;
         double vpScale = 1.0; bool vpAllowPyr = true, vpHardBlock = false; string vpWhy = "";
         ENUM_VP_ENERGY vpE = g_entryPipeline.m_stage7.EvaluateEnergy(reSig, vpPx, adxNow, true, vpScale, vpAllowPyr, vpHardBlock, vpWhy);
         if(vpHardBlock)
           {
            SetGateStatus("Stage 7 VP (" + vpWhy + ")", true);
            PrintFormat("XauAssistant: 🚫 S/R breakout re-entry %s hard-blocked by Stage 7 VP: %s", SignalToString(reSig), vpWhy);
            return;
           }
         g_trades.SetVolumeProfileGuard(g_entryPipeline.m_stage7.UseNoPocAdds(), g_entryPipeline.m_stage7.CurrentPoc(), (int)vpE);
         bool reOpened = g_trades.OnSignal(reSig, atrVal, reSl, true, FixedLots,
                                           false, (int)g_entryMode, 1.0, 0.0, "S/R breakout re-entry", true, vpScale);
         if(reOpened)
           {
            SetGateStatus("", false);
            g_trades.SetActiveWave(active.WaveId());
            PrintFormat("XauAssistant: ⚡ Opened S/R Breakout Re-Entry %s (scale=%.2fx, %s) at %.2f (wave #%I64d)",
                        SignalToString(reSig), vpScale, CStage7VolumeProfile::EnergyToString(vpE), vpPx, active.WaveId());
            return;
           }
        }
     }

   // Stage 4.2: Same-wave continuous re-entry (gated by CWaveEngine: blocks BROKEN/stopped waves, H4 wall, HVN >= 2.5x)
   string swGateWhy = "";
   bool allowPullback = g_wave.AllowPullbackReentry(
      g_entryPipeline.m_stage4.m_sameWave.m_h4Wall.IsEnabled() && SrEnforceEntry,
      g_entryPipeline.m_stage7.UseSkipHvn(),
      swGateWhy);
   ENUM_SIGNAL trendSig = allowPullback
                          ? g_entryPipeline.m_stage4.m_sameWave.TrySameWave(ctx, g_trades.LastExitTime())
                          : SIGNAL_NONE;
   if(trendSig == SIGNAL_BUY || trendSig == SIGNAL_SELL)
     {
      double vpPx = (trendSig == SIGNAL_BUY) ? ctx.currentAsk : ctx.currentBid;
      double vpScale = 1.0; bool vpAllowPyr = true, vpHardBlock = false; string vpWhy = "";
      ENUM_VP_ENERGY vpE = g_entryPipeline.m_stage7.EvaluateEnergy(trendSig, vpPx, adxNow, true, vpScale, vpAllowPyr, vpHardBlock, vpWhy);
      if(vpHardBlock)
        {
         SetGateStatus("Stage 7 VP (" + vpWhy + ")", true);
         PrintFormat("XauAssistant: 🚫 Same-wave re-entry %s hard-blocked by Stage 7 VP: %s", SignalToString(trendSig), vpWhy);
         return;
        }
      g_trades.SetVolumeProfileGuard(g_entryPipeline.m_stage7.UseNoPocAdds(), g_entryPipeline.m_stage7.CurrentPoc(), (int)vpE);
      bool h4WallProbe = false;
      if(g_entryPipeline.m_stage4.m_sameWave.m_h4Wall.IsEnabled() && SrEnforceEntry && atrVal > 0.0 && StringFind(SrTiers, "H4") >= 0)
        {
         string wTier = "";
         double wRoom = (SrRoomAtr > 0.0 ? SrRoomAtr : 0.30) * atrVal;
         if(g_srZones.Verdict(trendSig, vpPx, wRoom, "H4", wTier) == 0)
            h4WallProbe = true;
        }
      double reScale = h4WallProbe ? MathMin(vpScale, 0.65) : vpScale;
      bool trendOpened = g_trades.OnSignal(trendSig, atrVal, ctx.stopPrice, (g_entryMode == ENTRY_FIXED), FixedLots,
                                           false, (int)g_entryMode, 1.0, 0.0, ctx.entryReason, true, reScale);
      if(trendOpened)
        {
         SetGateStatus("", false);
         g_trades.SetActiveWave(active.WaveId());
         PrintFormat("XauAssistant: 🚀 SAME-WAVE RE-ENTRY: Opened %s (scale=%.2fx, VP=%s%s) on wave #%I64d at %.2f (SL=%.2f)",
                     SignalToString(trendSig), reScale, CStage7VolumeProfile::EnergyToString(vpE),
                     h4WallProbe ? ", H4 wall probe" : "", active.WaveId(), vpPx, ctx.stopPrice);
         return;
        }
      else
        {
         active.OnEntryRejected(trendSig);
        }
     }
  }

void OnTick()
  {
   EnsureChartView();
   if(!IsOwner()) return;   // superseded — OnTimer will remove this instance
   ENUM_TIMEFRAMES barTf = g_isTradingChart ? g_configuredTradeTf : Period();
   CStrategy *active = g_registry.Active();
   if(g_isTradingChart && active != NULL && active.TradeTf() != PERIOD_CURRENT)
      barTf = active.TradeTf();
   else if(!g_isTradingChart)
      barTf = Period();
   datetime bar = iTime(_Symbol, barTf, 0);
   if(bar == 0 || bar == g_lastBar)
     {
      // Intra-bar tick: manage open positions (throttled to <= 4 Hz to prevent tick-storm CPU burn)
      ulong tickMs = GetTickCount64();
      if(g_isTradingChart && g_trades.OpenCount() > 0 && active != NULL)
        {
         if(g_lastGateBlocked) SetGateStatus("", false);
         if(g_lastManageMs == 0 || (tickMs - g_lastManageMs) >= 250)
           {
            g_lastManageMs = tickMs;
            double atrVal = GetSafeAtr();
            if(atrVal > 0.0)
              {
               ENUM_SIGNAL bDir = g_trades.BasketDirection();
               SyncLiveVpGuard(bDir);
               g_trades.SetAddsAllowed(active.AllowsAdds());
               g_trades.SetTradeModel(active.IsPyramidModel(), active.IsFakeEntry());
               g_trades.Manage(atrVal, active.ConditionStillTrue(bDir), g_risk.GetCurrentAdx(), active.EmaConfirmed(), active.GetEma21(1));
              }
           }
        }
      // Intra-bar tick: evaluate continuous entry / S/R block clearance (throttled to <= 2 Hz)
      if(g_isTradingChart && g_execMode == EXEC_AUTO && !g_agentPaused && g_trades.OpenCount() == 0)
        {
         if(g_lastContEntryMs == 0 || (tickMs - g_lastContEntryMs) >= 500)
           {
            g_lastContEntryMs = tickMs;
            CheckContinuousEntry();
           }
        }
      return;
     }
   g_lastBar = bar;
   RollSpreadBar();               // freeze the closed bar's spread aggregates
   ProcessBar();
  }

// Fires every HeartbeatSec seconds regardless of bar boundaries: posts
// state, stashes a pending switch id, and — when the service hands back a
// MANUAL-mode command approved over Telegram ("execute"/"close_all"/
// "reset_brake") — executes it (guarded by the same live-account check OnInit enforces for
// AUTO) and reports the outcome back via PostProposalResult.
// Server-day of the last pre-break flatten, so it fires at most once per day.
datetime g_lastFlattenDay = 0;

// Close everything shortly BEFORE the daily 23:59-01:00 maintenance break
// (covers Friday close too — same wall-clock). Positions left open into the
// break cannot be closed ([market closed]) and sit exposed through the gap;
// the user mandate is: never hold through a break.
void FlattenBeforeBreak()
  {
   if(FlattenBeforeBreakMin <= 0) return;
   if(g_trades.OpenCount() == 0) return;
   MqlDateTime dt; TimeToStruct(g_risk.ReferenceServerNow(), dt);
   if(dt.hour != 23 || dt.min < 59 - FlattenBeforeBreakMin) return;
   datetime day = TimeCurrent() - (TimeCurrent() % 86400);
   if(day == g_lastFlattenDay) return;
   g_trades.CloseAll("pre-break flatten");
   // Mark done only when truly flat — otherwise retry on the next 5s tick
   // while the market is still open.
   if(g_trades.OpenCount() == 0)
     {
      g_lastFlattenDay = day;
      g_ui.PostNotify("🌙 Pre-break flatten: all positions closed before the market break");
     }
  }

bool ApplyIziTemplate(long chartId)
  {
   if(chartId <= 0) return false;
   // Always prefer XauAssistant.tpl so auto-spawned Gold/BTC charts attach the
   // unified XauAssistant.ex5 binary and dark theme, never legacy iziBot.tpl.
   if(ChartApplyTemplate(chartId, "XauAssistant.tpl")) return true;
   if(ChartApplyTemplate(chartId, "\\Files\\XauAssistant.tpl")) return true;
   if(ChartApplyTemplate(chartId, "default.tpl")) return true;
   if(ChartApplyTemplate(chartId, "\\Files\\default.tpl")) return true;
   return false;
  }

bool IsGoldSymbol(const string sym)
  {
   return (StringFind(sym, "XAU") >= 0 || StringFind(sym, "xau") >= 0 ||
           StringFind(sym, "GOLD") >= 0 || StringFind(sym, "gold") >= 0);
  }

bool IsBtcSymbol(const string sym)
  {
   return (StringFind(sym, "BTC") >= 0 || StringFind(sym, "btc") >= 0);
  }

void OnTimer()
  {
   EnsureChartView();
   // Cold-market startup guard: if market is closed (e.g. rollover break or weekend),
   // ticks do not arrive. Run ProcessBar once to ensure indicators and S/R zones paint.
   if(g_lastBar == 0)
     {
      ENUM_TIMEFRAMES curBarTf = g_isTradingChart ? g_configuredTradeTf : Period();
      if(g_isTradingChart && g_registry.Active() != NULL && g_registry.Active().TradeTf() != PERIOD_CURRENT)
         curBarTf = g_registry.Active().TradeTf();
      else if(!g_isTradingChart)
         curBarTf = Period();
      datetime bar0 = iTime(_Symbol, curBarTf, 0);
      if(bar0 != 0)
        {
         g_lastBar = bar0;
         ProcessBar(true); // cold-start boot: skip mid-bar VP LOW peel
        }
     }

   // Single-instance guard: a newer attachment claimed ownership — step down and close duplicate chart.
   if(!IsOwner())
     {
      PrintFormat("iziBot: superseded by a newer instance on %s %s — closing duplicate chart (id %I64d)",
                  _Symbol, EnumToString(Period()), ChartID());
      ChartClose(ChartID());
      return;
     }

   // Live 1s HUD, dynamic TradeBox SL/BE/TRAIL & ±R/$ badge, and VP rail refresh
   UpdateChartVisuals(false);

   // Continuous housekeeping (every 10s; S/R boxes already redraw on new M15 bars in ProcessBar):
   static datetime g_lastHousekeepingTime = 0;
   static datetime g_lastEnsurePaintTime  = 0;
   datetime nowHb = TimeCurrent();
   if(nowHb - g_lastHousekeepingTime >= 10)
     {
      g_lastHousekeepingTime = nowHb;
      if(nowHb - g_lastEnsurePaintTime >= 30)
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
            PrintFormat("iziBot: 🛡️ Housekeeping check: basket (%s) opposes trend (%s) — closing to go flat",
                        SignalToString(cDir), SignalToString(tDir));
            g_trades.CloseAll("reversal exit (basket opposes trend)");
           }
         if(g_trades.OpenCount() == 0 && !g_agentPaused)
           {
            CheckContinuousEntry();
           }
        }
      long cid = ChartFirst();
      while(cid >= 0)
        {
         long nextCid = ChartNext(cid);
         if(cid != ChartID())
           {
            string cSym = ChartSymbol(cid);
            if(StringLen(cSym) == 0) { cid = nextCid; continue; }
            ENUM_TIMEFRAMES cTf = ChartPeriod(cid);
            bool isGold = IsGoldSymbol(cSym);
            bool isBtc  = IsBtcSymbol(cSym);

            if(IsGoldSymbol(_Symbol) && isGold && cTf == Period())
              {
               PrintFormat("iziBot: closing duplicate Gold %s chart (sym=%s, id=%I64d)", EnumToString(cTf), cSym, cid);
               ChartClose(cid);
              }
            else if(IsBtcSymbol(_Symbol) && isBtc && cTf == Period())
              {
               PrintFormat("iziBot: closing duplicate Bitcoin %s chart (sym=%s, id=%I64d)", EnumToString(cTf), cSym, cid);
               ChartClose(cid);
              }
            else if(!isGold && !isBtc)
              {
               PrintFormat("iziBot: closing non-whitelisted chart (sym=%s, id=%I64d)", cSym, cid);
               ChartClose(cid);
              }
           }
         cid = nextCid;
        }
     }

   // Multi-chart trade security: monitor chart DOES NOT manage trades, post heartbeats or auto-spawn!
   if(!g_isTradingChart)
     {
      return;
     }

   // Periodic auto-spawn / template re-attachment of Bitcoin chart from the Gold instance
   static datetime g_lastBtcSpawnCheck = 0;
   if(AutoSpawnBtcChart && IsGoldSymbol(_Symbol))
     {
      datetime now = TimeCurrent();
      if(now - g_lastBtcSpawnCheck >= 15)
        {
         g_lastBtcSpawnCheck = now;
         bool btcRunning = false;
         for(long cid = ChartFirst(); cid >= 0; cid = ChartNext(cid))
           {
            string sym = ChartSymbol(cid);
            if(IsBtcSymbol(sym))
              {
               string ea = ChartGetString(cid, CHART_EXPERT_NAME);
               if(ea != "")
                 {
                  btcRunning = true;
                  break;
                 }
               else
                 {
                  PrintFormat("iziBot: found %s chart (id %I64d) without EA, applying template...", sym, cid);
                  if(ApplyIziTemplate(cid))
                    {
                     btcRunning = true;
                     break;
                    }
                  else
                    {
                     PrintFormat("iziBot: ApplyIziTemplate failed on chart %I64d (err=%d)", cid, GetLastError());
                    }
                 }
              }
           }
         if(!btcRunning)
           {
            string btcCandidates[] = {BtcPreferredSymbol, "BTCUSD", "BTCUSDm", "BTCUSDc", "BTCUSD.raw", "BTCUSD.r", "BTCUSDT", "BTCUSD.a", "BTCUSDto"};
            string btcSym = "";
            bool is_custom = false;
            for(int i = 0; i < ArraySize(btcCandidates); i++)
              {
               if(SymbolExist(btcCandidates[i], is_custom))
                 {
                  btcSym = btcCandidates[i];
                  break;
                 }
              }
            if(btcSym != "")
              {
               SymbolSelect(btcSym, true);
               long btcCid = ChartOpen(btcSym, BtcTimeframe);
               if(btcCid > 0)
                 {
                  PrintFormat("iziBot: auto-spawned %s %s chart (id %I64d)",
                              btcSym, EnumToString(BtcTimeframe), btcCid);
                  if(!ApplyIziTemplate(btcCid))
                     PrintFormat("iziBot: ApplyIziTemplate failed on %I64d (err=%d)", btcCid, GetLastError());
                 }
              }
            else
              {
               Print("iziBot: auto-spawn BTC skipped (no matching Bitcoin symbol found in Market Watch)");
              }
           }
        }
       if(g_trades.OpenCount() == 0 && !g_agentPaused)
         {
          CheckContinuousEntry();
         }
     }

   // Periodic auto-spawn of Gold M15 chart from the Bitcoin instance
   static datetime g_lastXauSpawnCheck = 0;
   if(AutoSpawnBtcChart && IsBtcSymbol(_Symbol))
     {
      datetime now = TimeCurrent();
      if(now - g_lastXauSpawnCheck >= 15)
        {
         g_lastXauSpawnCheck = now;
         bool xauRunning = false;
         for(long cid = ChartFirst(); cid >= 0; cid = ChartNext(cid))
           {
            string sym = ChartSymbol(cid);
            if(IsGoldSymbol(sym))
              {
               string ea = ChartGetString(cid, CHART_EXPERT_NAME);
               if(ea != "")
                 {
                  xauRunning = true;
                  break;
                 }
               else
                 {
                  PrintFormat("iziBot: found %s chart (id %I64d) without EA, applying template...", sym, cid);
                  if(ApplyIziTemplate(cid))
                    {
                     xauRunning = true;
                     break;
                    }
                  else
                    {
                     PrintFormat("iziBot: ApplyIziTemplate failed on chart %I64d (err=%d)", cid, GetLastError());
                    }
                 }
              }
           }
         if(!xauRunning)
           {
            string xauCandidates[] = {"XAUUSD", "XAUUSDm", "XAUUSDc", "XAUUSD.raw", "XAUUSD.r", "GOLD", "XAUUSD.a", "XAUUSDto"};
            string xauSym = "";
            bool is_custom = false;
            for(int i = 0; i < ArraySize(xauCandidates); i++)
              {
               if(SymbolExist(xauCandidates[i], is_custom))
                 {
                  xauSym = xauCandidates[i];
                  break;
                 }
              }
            if(xauSym != "")
              {
               SymbolSelect(xauSym, true);
               long xauCid = ChartOpen(xauSym, PERIOD_M15);
               if(xauCid > 0)
                 {
                  PrintFormat("iziBot: auto-spawned %s M15 chart (id %I64d)", xauSym, xauCid);
                  if(!ApplyIziTemplate(xauCid))
                     PrintFormat("iziBot: ApplyIziTemplate failed on %I64d (err=%d)", xauCid, GetLastError());
                 }
              }
            else
              {
               Print("iziBot: auto-spawn Gold skipped (no matching Gold symbol found in Market Watch)");
              }
           }
        }
       if(g_trades.OpenCount() == 0 && !g_agentPaused)
         {
          CheckContinuousEntry();
         }
     }
   // At most once per 60s: back-fill any close reports missed while MT5 or
   // the service was down (fail-open, throttled — see ReconcileOfflineCloses).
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
    double runtimeRiskPct = -1.0, runtimeMaxDdPct = -1.0;
    double runtimeProfitTargetPct = -1.0;
    int runtimeWinStart = -1, runtimeWinEnd = -1, runtimeMaxExpoMin = -1;
   long cmdId = 0;
   bool algoTrading = TerminalInfoInteger(TERMINAL_TRADE_ALLOWED) != 0;
   string entryModeStr = (g_entryMode == ENTRY_HYBRID) ? "hybrid" : ((g_entryMode == ENTRY_FIXED) ? "fixed" : "adr");
   string sw = g_ui.PostHeartbeat(equity, balance, floating_pl,
                                  g_risk.KillSwitchTripped(), g_risk.HighWaterMark(),
                                  g_risk.ExposureMinutesUsed(), g_risk.InTradingWindow(),
                                  spreadPts, activeId, algoTrading, entryModeStr,
                                  g_heartbeatSec,
                                  mode, entryModeResp, cmd, cmdId, cmdDir, htfEnforce, ema200Enforce,
                                   rsiEnforce, m15Adds,
                                   srEnforce,
                                   entriesPausedResp,
                                   heartbeatSecResp,
                                   runtimeRiskPct, runtimeMaxDdPct,
                                   runtimeProfitTargetPct, runtimeWinStart,
                                   runtimeWinEnd, runtimeMaxExpoMin,
                                   g_risk.DailyLossUsedPct(), g_risk.BrakeResetToday(),
                                   g_news.UpcomingJson(), NewsBlackoutMin,
                                   g_wave.PhaseTag(), g_lastGateStatus,
                                   g_lastGateBlocked, g_lastVpEnergyTag);
    g_risk.ApplyRuntimeConfig(runtimeRiskPct, runtimeMaxDdPct,
                              runtimeWinStart, runtimeWinEnd, runtimeMaxExpoMin);
    g_trades.SetProfitTargetPct(runtimeProfitTargetPct);
    // Supervisory-agent governor: update only on valid heartbeat responses and real changes
    if(mode != "" && entriesPausedResp != g_agentPaused)
      {
       g_agentPaused = entriesPausedResp;
       Print("XauAssistant: agent governor -> ",
             (g_agentPaused ? "new entries PAUSED" : "new entries ACTIVE"));
       if(!g_agentPaused && g_lastGateBlocked)
         {
          SetGateStatus("", false);
          UpdateChartVisuals(false);
         }
      }
    // Service-authoritative heartbeat interval: re-arm only on a real change
    // so a 1 s beat does not churn the timer every tick.
    if(heartbeatSecResp >= 1 && heartbeatSecResp <= 60 && heartbeatSecResp != g_heartbeatSec)
      {
       g_heartbeatSec = heartbeatSecResp;
       EventKillTimer();
       EventSetTimer(g_heartbeatSec);
       Print("XauAssistant: heartbeat interval -> ", g_heartbeatSec, "s (from service)");
      }
   // Push the /agree settings to every strategy (shadows included, so their
   // logged verdicts match what the active one would do).
   if(htfEnforce != "")
      for(int si = 0; si < g_registry.Count(); si++)
        {
         CStrategy *st = g_registry.Get(si);
         if(st != NULL) st.SetHtfOverride(htfEnforce);
        }
   if(ema200Enforce != "")
      for(int si2 = 0; si2 < g_registry.Count(); si2++)
        {
         CStrategy *st2 = g_registry.Get(si2);
         if(st2 != NULL) st2.SetEma200Override(ema200Enforce);
        }
   // RSI 70/30 enforcement + M15 adds switch (2026-09-07): pushed to every
   // lane; ineligible lanes (M5) ignore them by construction.
   if(rsiEnforce != "")
      for(int si3 = 0; si3 < g_registry.Count(); si3++)
        {
         CStrategy *st3 = g_registry.Get(si3);
         if(st3 != NULL) st3.SetRsiOverride(rsiEnforce);
        }
   if(m15Adds != "")
      for(int si4 = 0; si4 < g_registry.Count(); si4++)
        {
         CStrategy *st4 = g_registry.Get(si4);
         if(st4 != NULL) st4.SetAddsOverride(m15Adds);
        }
   if(srEnforce != "")
     {
      for(int si5 = 0; si5 < g_registry.Count(); si5++)
        {
         CStrategy *st5 = g_registry.Get(si5);
         if(st5 != NULL) st5.SetSrOverride(srEnforce);
        }
      g_trades.SetSrExitOverride(srEnforce);
     }
   // Plug-and-play 5-Stage Entry Pipeline overrides from server entry_pipeline.json
   if(g_ui.LastEntryModules() != "")
      g_entryPipeline.ApplyOverridesCsv(g_ui.LastEntryModules());
   SyncPipelineToComponents();
   if(sw != "") g_pendingSwitch = sw;

   // Brake & kill-switch awareness (2026-08-18): once-per-crossing Telegram
   // notices (70% of the daily brake / brake tripped — with [Reset brake for
   // today]; 80% of the kill drawdown / kill tripped — no button). Latches
   // live in per-symbol globals (see RiskManager.PollAwareness); pure
   // notify path, fail-open, never touches a trading decision.
   string awText = "", awButton = "";
   for(int aw = 0; aw < 4 && g_risk.PollAwareness(awText, awButton); aw++)
      g_ui.PostNotify(awText, awButton);

   if(mode == "auto" || mode == "manual")
     {
      ENUM_EXEC_MODE want = (mode == "auto") ? EXEC_AUTO : EXEC_MANUAL;
      if(want == EXEC_AUTO && !AllowLiveTrading &&
         AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL)
        {
         if(g_execMode != EXEC_MANUAL)
            g_alerts.Notify("AUTO refused on live account (AllowLiveTrading=false)");
         g_execMode = EXEC_MANUAL;
        }
      else if(want != g_execMode)
        {
         g_execMode = want;
         Print("XauAssistant: execution mode -> ", mode);
        }
     }

   // Runtime entry-mode switch (Telegram tmode:adr/tmode:fixed). Applies to
   // the NEXT entry only — any already-open basket keeps running under the
   // mode captured in its sticky global (TradeManager.BasketModeKey) at
   // open, untouched here.
   if(entryModeResp == "adr" || entryModeResp == "fixed" || entryModeResp == "hybrid")
     {
      ENUM_ENTRY_MODE want = (entryModeResp == "hybrid") ? ENTRY_HYBRID : ((entryModeResp == "fixed") ? ENTRY_FIXED : ENTRY_ADR);
      if(want != g_entryMode)
        {
         g_entryMode = want;
         string mstr = (want == ENTRY_HYBRID ? "HYBRID" : (want == ENTRY_FIXED ? "FIXED" : "ADR"));
         Print("iziBot: entry mode -> ", mstr, " — applies to the next trade");
        }
     }

   if(cmd == "execute" && (cmdDir == "BUY" || cmdDir == "SELL"))
     {
      // Mirrors the OnInit/OnTimer-mode-switch live-account guard: a
      // Telegram-approved MANUAL command must not be able to open a
      // real-money order when the account is real and AllowLiveTrading is
      // off, regardless of what the service side thinks the exec mode is.
      if(!AllowLiveTrading && AccountInfoInteger(ACCOUNT_TRADE_MODE) == ACCOUNT_TRADE_MODE_REAL)
        {
         g_ui.PostProposalResult(cmdId, false, "live trading not allowed");
        }
      else
        {
         string why = "";
         // newsOverride=true: an approved execute during a blackout is the
         // owner's explicit decision (2026-09-01 blackout-goes-manual flow).
         if(!g_risk.CanEnter(why, true))
           {
            g_ui.PostProposalResult(cmdId, false, why);
           }
         else
           {
            ENUM_SIGNAL dir = (cmdDir == "BUY") ? SIGNAL_BUY : SIGNAL_SELL;
            double atrVal = GetSafeAtr();
            CStrategy *act = g_registry.Active();
            bool opened = false;
            if(atrVal > 0 && act != NULL)
               opened = g_trades.OnSignal(dir, atrVal, act.StopPrice(dir),
                                          (g_entryMode == ENTRY_FIXED), FixedLots,
                                          true, (int)g_entryMode,
                                          act.RiskRatioMultiplier());   // owner-approved
            bool ok = opened || g_trades.BasketDirection() == dir;
            g_ui.PostProposalResult(cmdId, ok,
                                    ok ? "opened" : "blocked by risk checks");
           }
        }
       if(g_trades.OpenCount() == 0 && !g_agentPaused)
         {
          CheckContinuousEntry();
         }
     }
   else if(cmd == "reset_brake")
     {
      // Owner tapped [Reset brake for today] (Telegram brakereset: →
      // pre-approved proposal → this command). Re-bases the daily loss
      // brake at the realized P/L of this instant (it re-arms after ANOTHER
      // MaxDailyLossPct% loss); never touches the kill switch. Same guard
      // level as close_all: no live-account check — a reset opens no order
      // by itself, and every entry path still runs the AllowLiveTrading and
      // CanEnter gates.
      // Authoritative guard: the [Reset] button on an old notice (yesterday's,
      // or the 70% notice after a reset already happened) stays tappable
      // forever — refuse unless the brake is actually ≥70% spent right now,
      // so a stale tap can't silently re-base today's measure.
      double brakePct = g_risk.DailyLossUsedPct();
      if(brakePct < 70.0)
         g_ui.PostProposalResult(cmdId, false,
            StringFormat("brake at %.0f%% — nothing to reset", brakePct));
      else
        {
         g_risk.ResetDailyBrake();
         g_ui.PostProposalResult(cmdId, true,
            StringFormat("Brake reset for today — re-arms after another %.1f%%",
                         g_risk.MaxDailyLossPct()));
        }
     }
   else if(cmd == "move_sl")
     {
      // Owner tapped [🔒 Move SL to here] on the target alert. Same guard
      // level as close_all: no live-account check — a stop move opens no
      // order, only tightens protection on an existing basket. Tighten-only
      // and stops-level handling live in TradeManager.MoveStopsTight; a
      // stale tap on a flat account reports "nothing open" honestly.
      string detail = "";
      bool ok = g_trades.MoveStopsTight(detail);
      g_ui.PostProposalResult(cmdId, ok, detail);
     }
   else if(cmd == "move_sl_be")
     {
      string detail = "";
      bool ok = g_trades.MoveStopsBreakeven(detail);
      g_ui.PostProposalResult(cmdId, ok, detail);
     }
   else if(cmd == "move_sl_px")
     {
      string detail = "";
      double targetSl = StringToDouble(cmdDir);
      bool ok = g_trades.MoveStopsToPrice(targetSl, detail);
      g_ui.PostProposalResult(cmdId, ok, detail);
     }
   else if(cmd == "close_half")
     {
      string detail = "";
      bool ok = g_trades.CloseHalf(detail);
      g_ui.PostProposalResult(cmdId, ok, detail);
     }

   else if(cmd == "close_ticket")
     {
      ulong tk = (ulong)StringToInteger(cmdDir);
      bool ok = false;
      if(tk > 0)
        {
         ok = g_trades.CloseTicket(tk);
         if(!ok)
           {
            for(int pi = PositionsTotal() - 1; pi >= 0; pi--)
              {
               if(PositionGetTicket(pi) == tk)
                 {
                  ok = g_trades.CloseTicket(tk);
                  break;
                 }
              }
           }
        }
      if(!ok && g_trades.OpenCount() == 1)
        {
         g_trades.CloseAll("remote exit fallback");
         ok = (g_trades.OpenCount() == 0);
        }
      g_ui.PostProposalResult(cmdId, ok, ok ? "position closed" : "position close failed");
     }

   else if(cmd == "close_all")
     {
      int before = g_trades.OpenCount();
      g_trades.CloseAll("remote exit");
      int left = g_trades.OpenCount();
      // Honest partial-close reporting: during the daily maintenance break
      // (or off quotes) some legs can be rejected [market closed]; the user
      // must see that legs remain rather than a false "closed".
      if(left == 0)
         g_ui.PostProposalResult(cmdId, true, "basket closed");
      else
         g_ui.PostProposalResult(cmdId, false,
            StringFormat("partial close - %d of %d legs still open (market closed?), retry shortly",
                         left, before));
     }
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
   CStrategy *a = g_registry.Active();
   if(a != NULL) a.ClearPaint();
   g_registry.Clear();
  }

// Reports broker-side stop-loss / take-profit closes that never pass through
// TradeManager (e.g. the price touches SL/TP while nothing here calls
// CloseAll). Every other close reason is already reported by CTradeManager
// via the sink, so anything not DEAL_REASON_SL/TP is skipped here to avoid
// double-reporting. Pure telemetry: every path either returns early or ends
// in a best-effort sink call, never touches trading state or blocks OnTick
// (sole side effect: dropping the daily-loss brake's read cache on own
// closing deals so the next CanEnter rescans — see below).
// Scope: this handler only recognizes DEAL_ENTRY_OUT (hedging-mode closing
// deals, one per own position). DEAL_ENTRY_OUT_BY (netting-mode offsetting
// deals) is out of scope — this EA's own positions are opened/managed under
// hedging accounting, so OUT_BY deals should not occur here; if netting
// support is ever added, this handler needs a matching branch for it.
void OnTradeTransaction(const MqlTradeTransaction &trans,
                        const MqlTradeRequest &request,
                        const MqlTradeResult &result)
  {
   if(trans.type != TRADE_TRANSACTION_DEAL_ADD || trans.deal == 0) return;
   if(!HistoryDealSelect(trans.deal)) return;

   if(HistoryDealGetString(trans.deal, DEAL_SYMBOL) != _Symbol) return;
   if((long)HistoryDealGetInteger(trans.deal, DEAL_MAGIC) != g_trades.Magic()) return;
   if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(trans.deal, DEAL_ENTRY) != DEAL_ENTRY_OUT) return;

   // Every own closing deal changes today's realized P/L — drop the daily
   // loss brake's per-bar cache BEFORE the reason filter below, so mid-bar
   // broker-side stop-outs (and any other close) are seen by the next
   // CanEnter even within the same bar (e.g. a Telegram-approved execute
   // arriving via OnTimer seconds after the stop-out).
   g_risk.InvalidateDailyCache();
   if(g_trades.OpenCount() == 0)
      g_trades.RecordExitTime();

   ENUM_DEAL_REASON dealReason = (ENUM_DEAL_REASON)HistoryDealGetInteger(trans.deal, DEAL_REASON);
   string reason;
   if(dealReason == DEAL_REASON_SL)
     {
      reason = "stop-loss";
      long waveId = (long)GlobalVariableGet(g_trades.WaveIdKey());
      if(waveId > 0) g_trades.RecordStoppedWave(waveId);
     }
   else if(dealReason == DEAL_REASON_TP)
     {
      reason = "profit target (banker TP)";
      g_trades.LockRunnerAtBreakeven();
     }
   else return;   // every other reason is TradeManager-initiated and already reported

   // The deal that closes a position carries the opposite type of the
   // position itself — a SELL deal closes a BUY position — so invert it to
   // report the position's own direction, matching every other trade event.
   long dealType = HistoryDealGetInteger(trans.deal, DEAL_TYPE);
   string dir = (dealType == DEAL_TYPE_SELL) ? "BUY" : "SELL";
   double price  = HistoryDealGetDouble(trans.deal, DEAL_PRICE);
   double lots   = HistoryDealGetDouble(trans.deal, DEAL_VOLUME);
   double profit = HistoryDealGetDouble(trans.deal, DEAL_PROFIT);

   // A leg stop-out with survivors still in the basket is NOT the basket's
   // final close -- OpenCount() reflects live state right after this deal
   // landed, so it tells us whether any own positions remain.
   bool isFinal = (g_trades.OpenCount() == 0);
   if(isFinal) g_trades.RecordExitTime();
   g_uiSink.OnTradeEvent("close", dir, lots, price, 0.0, reason, (long)trans.deal, profit, 0.0,
                         isFinal, g_trades.EntryModeStr());
  }

void ProcessBar(bool isColdStart = false)
  {
   // Advance the S/R zone tiers that closed a bar with this one, then
   // repaint the boxes (cheap: nothing is redrawn unless a tier changed or
   // the chart opened a new bar). Runs BEFORE the strategies evaluate so a
   // confirm on this bar is judged against zones that include it.
   g_srZones.Update();
   g_srBoxes.Redraw();
   UpdateChartVisuals(true);

   // Apply any pending remote strategy switch only at the bar boundary.
   if(g_pendingSwitch != "")
     {
      string sw = g_pendingSwitch;
      g_pendingSwitch = "";
      if(StringFind(sw, "15") >= 0) g_configuredTradeTf = PERIOD_M15;
      else if(StringFind(sw, "5") >= 0) g_configuredTradeTf = PERIOD_M5;
      g_isTradingChart = (Period() == g_configuredTradeTf);

      // Capture the OLD active strategy before SetActive runs — once SetActive
      // succeeds, g_registry.Active() returns the NEW strategy, so calling
      // EnablePaint(false) via a post-switch Active() lookup would wrongly
      // target the new strategy instead of clearing the old one's paint.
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
         Print("XauAssistant: switched active strategy to '", sw, "' — trading active on this chart: ", (g_isTradingChart ? "YES" : "NO (monitor only)"));
        }
      else
         Print("XauAssistant: remote switch requested unknown strategy id '", sw, "'");
     }

   CStrategy *active = g_registry.Active();

   // --- STRICT CHART TRADE SECURITY GATE ---
   // When M15 is selected, M5 chart is 100% IDLE from trading: NO signals, NO entries, NO exits, NO trade actions.
   // When M5 is selected, M15 chart is 100% IDLE from trading: NO signals, NO entries, NO exits, NO trade actions.
   // The idle/monitor chart draws all indicators (HalfTrend, EMAs, S/R zones, Volume Profile) only.
   if(!g_isTradingChart)
     {
      if(active != NULL)
        {
         active.Evaluate();
         active.EnsurePainted();
        }
      return; // Absolute trade lockdown: NO orders, NO trade management, NO alerts, NO exits!
     }
   ENUM_SIGNAL sig = SIGNAL_NONE;
   string shadowIds[];
   ENUM_SIGNAL shadowSigs[];
   for(int i = 0; i < g_registry.Count(); i++)
     {
      CStrategy *st = g_registry.Get(i);
      ENUM_SIGNAL s = st.Evaluate();     // every strategy evaluates every bar
      if(st == active) { sig = s; continue; }
      if(s == SIGNAL_NONE) continue;
      int n = ArraySize(shadowIds);
      ArrayResize(shadowIds, n + 1);
      ArrayResize(shadowSigs, n + 1);
      shadowIds[n] = st.Id();
      shadowSigs[n] = s;
     }
   if(DebugFireTestSignal && !g_debugFired) { sig = SIGNAL_BUY; g_debugFired = true; }

   string refusalReason = "";
   ENUM_SIGNAL reportSig = sig;
   if(sig == SIGNAL_NONE && active != NULL && active.LastRefusalReason() != "")
     {
      reportSig = active.LastRawSignal();
      refusalReason = active.LastRefusalReason();
     }

   g_risk.OnBarUpdate();
   double atrVal = GetSafeAtr();

   if(g_trades.OpenCount() > 0) g_tradeBoxes.OnBarUpdate();

   // Mandatory exit on flip for fake counter-trend impulse entries
   if(active != NULL && active.MandatoryFlipExit())
     {
      if(g_trades.OpenCount() > 0)
        {
         g_trades.CloseAll("fake entry flip exit");
         Print("iziBot: closed open position on HalfTrend flip (fake impulse entry)");
        }
      active.ResetMandatoryFlipExit();
     }

   // AUTO mode executes FIRST — the AI is never in the trade path (spec 2.2)
   if(g_execMode == EXEC_AUTO && atrVal > 0)
     {
      // Trend reversal exit guard (Stage 6: stage6_exit_ride.ht_flip_exit):
      // if the active wave flipped opposite to our open basket,
      // but the new entry was refused (sig == SIGNAL_NONE) or auto-entries are paused,
      // close the opposing basket immediately to go flat rather than holding a losing position.
      ENUM_SIGNAL currentBasketDir = g_trades.BasketDirection();
      ENUM_SIGNAL trendDir = (active != NULL) ? active.TrendDirection() : SIGNAL_NONE;
      if(g_entryPipeline.m_stage6.UseHtFlipExit() &&
         currentBasketDir != SIGNAL_NONE && trendDir != SIGNAL_NONE && currentBasketDir != trendDir)
        {
         if(sig == SIGNAL_NONE || g_agentPaused)
           {
            string exitReason = "reversal exit (trend flipped to " + SignalToString(trendDir) +
                                ", new entry refused: " + (refusalReason != "" ? refusalReason : "blocked") + ")";
            PrintFormat("iziBot: 🔄 HalfTrend flipped to %s — closing opposing %s basket to go flat (%s)",
                        SignalToString(trendDir), SignalToString(currentBasketDir), exitReason);
            g_trades.CloseAll(exitReason);
           }
        }

      // Modular Wave-Based Entry & Exit Pipeline (CWaveEngine + Stages 1 -> 7)
      UpdateWaveEngine(atrVal);
      SEntryContext ctx;
      BuildEntryContext(ctx, active, atrVal, false);
      string gateWhy = "";
      bool preGatesOk = g_entryPipeline.CheckPreEntryGates(ctx, gateWhy);

      bool opened = false;
      if(preGatesOk)
        {
         ENUM_SIGNAL flipSig = g_entryPipeline.m_stage3.EvaluateFlip(ctx, sig);
         if(flipSig == SIGNAL_BUY || flipSig == SIGNAL_SELL)
           {
            double vpPx = (flipSig == SIGNAL_BUY) ? ctx.currentAsk : ctx.currentBid;
            double vpScale = 1.0; bool vpAllowPyr = true, vpHardBlock = false; string vpWhy = "";
            ENUM_VP_ENERGY vpE = g_entryPipeline.m_stage7.EvaluateEnergy(
               flipSig, vpPx, g_risk.GetCurrentAdx(), false, vpScale, vpAllowPyr, vpHardBlock, vpWhy);

            // WaveEngine INCEPTION Gate: blocks stale overnight flips, H4 brick walls, and >= 2.50x HVN shelves
            string waveWhy = "";
            bool enforceH4 = g_entryPipeline.m_stage3.m_confluence.IsEnabled() &&
                             g_entryPipeline.m_stage3.m_confluence.m_srWall.IsEnabled() &&
                             SrEnforceEntry;
            bool enforceHvn = g_entryPipeline.m_stage7.UseSkipHvn();
            bool waveOk = g_wave.EvaluateInceptionEntry(flipSig, vpPx, atrVal, enforceH4, enforceHvn, waveWhy);

            if(!waveOk)
              {
               refusalReason = waveWhy;
               PrintFormat("XauAssistant: 🌊 [WaveEngine] Primary %s deferred/skipped: %s",
                           SignalToString(flipSig), waveWhy);
              }
            else if(vpHardBlock)
              {
               // Extreme HVN + dead ADX hard block
               active.MarkVpDeferred(flipSig);
               refusalReason = vpWhy;
               PrintFormat("XauAssistant: 🚫 Primary %s hard-blocked by Stage 7 VP: %s", SignalToString(flipSig), vpWhy);
              }
            else
              {
               g_trades.SetVolumeProfileGuard(g_entryPipeline.m_stage7.UseNoPocAdds(), g_entryPipeline.m_stage7.CurrentPoc(), (int)vpE);
               bool srWallProbe = (enforceH4 && active != NULL && active.LastSrAgree() == 0);
               double flipScale = srWallProbe ? MathMin(vpScale, 0.65) : vpScale;
               opened = g_trades.OnSignal(flipSig, atrVal, ctx.stopPrice,
                                          ctx.useFixedLots, FixedLots,
                                          false, (int)g_entryMode,
                                          active.RiskRatioMultiplier(),
                                          ctx.lotsOverride, ctx.entryReason, true, flipScale);
               if(opened && active != NULL)
                 {
                  g_trades.SetActiveWave(active.WaveId());
                  PrintFormat("XauAssistant: ⚡ [WaveEngine INCEPTION] Primary %s opened (VP %s, scale=%.2fx, pyramids=%s, %s)",
                              SignalToString(flipSig), CStage7VolumeProfile::EnergyToString(vpE),
                              flipScale, vpAllowPyr ? "ON" : "LOCKED", vpWhy);
                 }
              }
           }
         else if(ctx.refusalReason != "" && (sig == SIGNAL_BUY || sig == SIGNAL_SELL))
           {
            refusalReason = ctx.refusalReason;
           }
        }
      else if(sig == SIGNAL_BUY || sig == SIGNAL_SELL)
        {
         // Do NOT call active.OnEntryRejected(sig) here: keeping m_fired=true prevents a flip
         // refused during a closed window (e.g. 01:15) from firing blindly hours later at 04:00.
         // Exception: a transient spread spike (e.g. 15:30 news tick) defers into Stage 4.1
         // so the EA retries as soon as spread normalizes (bounded by SrClearanceMaxChaseAtr).
         if(StringFind(gateWhy, "spread too wide") >= 0 && active != NULL)
            active.MarkVpDeferred(sig);
         refusalReason = gateWhy;
        }
      if(preGatesOk && !opened && (sig == SIGNAL_BUY || sig == SIGNAL_SELL) && g_trades.BasketDirection() != sig && refusalReason == "")
        {
         active.OnEntryRejected(sig);
         refusalReason = "order send failed (check Algo Trading button / broker)";
        }
      ENUM_SIGNAL basketDir = g_trades.BasketDirection();
      // Stage 5 + open-basket management (exits always run even if entry stages are stopped)
      // Rule 2 (Stage 7 VP): on genuine closed M15 bar (never cold-start boot), peel 1 add LIFO if VP drops to LOW
      ENUM_VP_ENERGY barVpE = SyncLiveVpGuard(basketDir);
      if(!isColdStart && g_entryPipeline.m_stage7.IsEnabled() && g_trades.OpenCount() > 1 && barVpE == VP_ENERGY_LOW)
         g_trades.PeelNewestAdd("VP LOW energy peel");
      g_trades.SetAddsAllowed(active.AllowsAdds() && g_entryPipeline.m_stage5.IsEnabled());
      g_trades.SetTradeModel(active.IsPyramidModel(), active.IsFakeEntry());
      g_trades.Manage(atrVal, active.ConditionStillTrue(basketDir == SIGNAL_NONE ? sig : basketDir), g_risk.GetCurrentAdx(), (active != NULL && active.EmaConfirmed()), (active != NULL ? active.GetEma21(1) : 0.0));

      // Stage 4: WaveEngine WAITING_BREAK / PULLBACK / Breakout re-entry when flat
      if(g_trades.OpenCount() == 0 && preGatesOk && active != NULL && g_entryPipeline.m_stage4.IsEnabled())
        {
         CheckContinuousEntry();
        }
     }
   // MANUAL-mode baskets (opened via a Telegram-approved "execute" command
   // in OnTimer) never pass through the AUTO branch above, so without this
   // they'd get no profit-target close, no breakeven-on-add, and no
   // pyramiding — Manage() must still run for them every bar. Note this can
   // pyramid-add into a winning MANUAL basket just like AUTO does; that's
   // existing, accepted Manage() behavior, not new risk introduced here.
   else if(g_execMode == EXEC_MANUAL && g_trades.OpenCount() > 0 && atrVal > 0)
     {
      ENUM_VP_ENERGY manVpE = SyncLiveVpGuard(g_trades.BasketDirection());
      if(!isColdStart && g_entryPipeline.m_stage7.IsEnabled() && g_trades.OpenCount() > 1 && manVpE == VP_ENERGY_LOW)
         g_trades.PeelNewestAdd("VP LOW energy peel");
      g_trades.SetAddsAllowed(active.AllowsAdds());
      g_trades.SetTradeModel(active.IsPyramidModel(), active.IsFakeEntry());
      g_trades.Manage(atrVal, active.ConditionStillTrue(g_trades.BasketDirection()), g_risk.GetCurrentAdx(), (active != NULL && active.EmaConfirmed()), (active != NULL ? active.GetEma21(1) : 0.0));
     }
   else if(g_execMode == EXEC_MANUAL && (sig == SIGNAL_BUY || sig == SIGNAL_SELL))
     {
      string why = "";
      if(!g_risk.CanEnter(why, true))
        {
         refusalReason = why;
        }
     }

   if(sig == SIGNAL_NONE && refusalReason == "" && ArraySize(shadowIds) == 0)
     {
      AiResponse quiet;
      g_api.Analyze(sig, active.Id(), shadowIds, shadowSigs, quiet,
                    g_barSprMin, g_barSprAvg, g_barSprMax, g_risk.NewsBlackout());
      return;   // keeps outcome-resolution data flowing (spec 6.3)
     }
   AiResponse r;
   bool ok = g_api.Analyze(reportSig, active.Id(), shadowIds, shadowSigs, r,
                           g_barSprMin, g_barSprAvg, g_barSprMax, g_risk.NewsBlackout(), refusalReason);
   if(sig == SIGNAL_NONE && refusalReason == "") return;        // shadows logged; nothing to alert
   if(refusalReason != "")
     {
      SetGateStatus(refusalReason, true);
      UpdateChartVisuals(false);
      string refReport = StringFormat("🚫 %s %s REFUSED: %s\n%s",
                                      _Symbol, SignalToString(reportSig), refusalReason,
                                      g_sm.BuildReport(reportSig, r, ok));
      Print("iziBot: " + refReport);
      g_alerts.Draw(reportSig, refReport, true);
      g_alerts.Notify(refReport);
      return;
     }
   SetGateStatus("", false);
   UpdateChartVisuals(true);
   string report = g_sm.BuildReport(sig, r, ok) + "\n" + g_risk.Status();
   if(g_trades.OpenCount() == 0)
      g_alerts.Draw(sig, report, false);
   g_alerts.Notify(report);
  }
