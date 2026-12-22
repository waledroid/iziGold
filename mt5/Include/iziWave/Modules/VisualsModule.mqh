// VisualsModule.mqh — Plug-and-Play Chart HUD, VP Rails, TradeBoxes & Window Markers Module.
// Subscribes to Central Wave Info & Decision/Trade events via CModuleBus so chart
// rendering stays cleanly decoupled from iziWave.mq5 trading orchestration.
#ifndef IZIWAVE_MODULE_VISUALS_MQH
#define IZIWAVE_MODULE_VISUALS_MQH

#include <iziWave/Core/WaveInfoModule.mqh>
#include <iziWave/Modules/FibEngineModule.mqh>
#include <iziWave/TradeManager.mqh>
#include <iziWave/RiskManager.mqh>
#include <iziWave/ChartHud.mqh>
#include <iziWave/TradeBoxes.mqh>
#include <iziWave/SrBoxes.mqh>
#include <iziWave/VolumeProfile.mqh>
#include <iziWave/EntryPipeline/EntryPipeline.mqh>

class CVisualsModule : public IIziModule
  {
private:
   CTradeManager  *m_trades;
   CRiskManager   *m_risk;
   CChartHud      *m_hud;
   CTradeBoxes    *m_tradeBoxes;
   CSrBoxes       *m_srBoxes;
   CVolumeProfile *m_vp;
   CEntryPipeline *m_pipeline;
   CFibEngineModule *m_fibEngine;

   bool            m_showWindowLines;
   bool            m_showVolumeProfile;
   bool            m_showVpRails;
   double          m_maxSpreadAtrRatio;

   string          m_gateStatus;
   bool            m_gateBlocked;
   string          m_vpEnergyTag;
   string          m_activeRegime;
   string          m_srArmedWall;
   string          m_fibState;
   string          m_fibJson;
   datetime        m_lastWinDrawBar;
   datetime        m_lastVpDrawnBar;
   ulong           m_lastVisualMs;

   void DrawTradingWindowMarkers()
     {
      if(!m_showWindowLines || m_risk == NULL)
        {
         ObjectsDeleteAll(0, "xau_win_");
         return;
        }
      datetime curBar = iTime(_Symbol, PERIOD_CURRENT, 0);
      if(curBar == 0 || curBar == m_lastWinDrawBar) return;
      m_lastWinDrawBar = curBar;

      int winStart = m_risk.WinStartHour();
      int winEnd   = m_risk.WinEndHour();
      if(winStart == winEnd)
        {
         ObjectsDeleteAll(0, "xau_win_");
         return;
        }
      ObjectsDeleteAll(0, "xau_win_");
      datetime nowSrv = TimeCurrent();
      datetime today0 = nowSrv - (nowSrv % 86400);
      for(int d = 0; d < 2; d++)
        {
         datetime dayBase = today0 - d * 86400;
         datetime tOpen   = dayBase + winStart * 3600;
         datetime tClose  = dayBase + winEnd   * 3600;

         string nOpen = "xau_win_open_" + (string)d;
         ObjectCreate(0, nOpen, OBJ_VLINE, 0, tOpen, 0);
         ObjectSetInteger(0, nOpen, OBJPROP_COLOR, C'34,76,66');
         ObjectSetInteger(0, nOpen, OBJPROP_STYLE, STYLE_DOT);
         ObjectSetInteger(0, nOpen, OBJPROP_WIDTH, 1);
         ObjectSetInteger(0, nOpen, OBJPROP_BACK, true);
         ObjectSetInteger(0, nOpen, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, nOpen, OBJPROP_HIDDEN, true);
         ObjectSetString(0, nOpen, OBJPROP_TOOLTIP, StringFormat("Trading window OPEN (%02d:00 srv)", winStart));

         string nClose = "xau_win_close_" + (string)d;
         ObjectCreate(0, nClose, OBJ_VLINE, 0, tClose, 0);
         ObjectSetInteger(0, nClose, OBJPROP_COLOR, C'74,42,46');
         ObjectSetInteger(0, nClose, OBJPROP_STYLE, STYLE_DOT);
         ObjectSetInteger(0, nClose, OBJPROP_WIDTH, 1);
         ObjectSetInteger(0, nClose, OBJPROP_BACK, true);
         ObjectSetInteger(0, nClose, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, nClose, OBJPROP_HIDDEN, true);
         ObjectSetString(0, nClose, OBJPROP_TOOLTIP, StringFormat("Trading window CLOSE (%02d:00 srv)", winEnd));
        }
     }

public:
   CVisualsModule()
      : IIziModule("visuals_module", true),
        m_trades(NULL),
        m_risk(NULL),
        m_hud(NULL),
        m_tradeBoxes(NULL),
        m_srBoxes(NULL),
        m_vp(NULL),
        m_pipeline(NULL),
        m_fibEngine(NULL),
        m_showWindowLines(true),
        m_showVolumeProfile(true),
        m_showVpRails(true),
        m_maxSpreadAtrRatio(0.15),
        m_gateStatus(""),
        m_gateBlocked(false),
        m_vpEnergyTag(""),
        m_activeRegime("iziwave_core"),
        m_srArmedWall(""),
        m_fibState(""),
        m_fibJson(""),
        m_lastWinDrawBar(0),
        m_lastVpDrawnBar(0),
        m_lastVisualMs(0)
     {}

   void Configure(CTradeManager *trades, CRiskManager *risk, CChartHud *hud,
                  CTradeBoxes *tradeBoxes, CVolumeProfile *vp, CEntryPipeline *pipeline,
                  bool showWindowLines, bool showVolumeProfile, bool showVpRails,
                  double maxSpreadAtrRatio, CSrBoxes *srBoxes = NULL,
                  CFibEngineModule *fibEngine = NULL)
     {
      m_trades            = trades;
      m_risk              = risk;
      m_hud               = hud;
      m_tradeBoxes        = tradeBoxes;
      m_srBoxes           = srBoxes;
      m_vp                = vp;
      m_pipeline          = pipeline;
      m_fibEngine         = fibEngine;
      m_showWindowLines   = showWindowLines;
      m_showVolumeProfile = showVolumeProfile;
      m_showVpRails       = showVpRails;
      m_maxSpreadAtrRatio = maxSpreadAtrRatio;
     }

   void   SetGateStatus(string status, bool blocked) { m_gateStatus = status; m_gateBlocked = blocked; }
   string GateStatus() const                         { return m_gateStatus; }
   bool   GateBlocked() const                        { return m_gateBlocked; }
   string VpEnergyTag() const                        { return m_vpEnergyTag; }
   string ActiveRegime() const                       { return m_activeRegime; }
   string SrArmedWall() const                        { return m_srArmedWall; }
   string FibState() const                           { return m_fibState; }
   string FibJson() const                            { return m_fibJson; }

   // Subscribed to sibling module events (automatically syncs HUD gate status & regime!)
   virtual void OnEvent(const SModuleEvent &evt) override
     {
      if(!m_enabled) return;
      if(evt.type == EVT_DECISION_BLOCK || evt.type == EVT_DECISION_DEFER)
        {
         if(evt.reason != "") SetGateStatus(evt.reason, true);
        }
      else if(evt.type == EVT_DECISION_ENTER || evt.type == EVT_TRADE_OPENED)
        {
         SetGateStatus("", false);
        }
      else if(evt.type == EVT_REGIME_CHANGED && evt.tag != "")
        {
         m_activeRegime = evt.tag;
        }
     }

   void Render(CStrategy *active, string fallbackLane, string execStr, string entryStr,
               bool isTradingChart, bool agentPaused, double atrVal, bool forceVp = false)
     {
      if(!m_enabled || m_trades == NULL || m_risk == NULL || m_hud == NULL || m_pipeline == NULL)
         return;
      ulong nowMs = GetTickCount64();
      if(!forceVp && m_lastVisualMs > 0 && (nowMs - m_lastVisualMs) < 3000)
         return;
      m_lastVisualMs = nowMs;

      ENUM_SIGNAL waveDir = (active != NULL) ? active.TrendDirection() : SIGNAL_NONE;

      // 1. Subtle 04:00 / 22:00 trading window vertical lines
      DrawTradingWindowMarkers();

      // 2. Snapshot-synced Volume Profile (redraws only on new M15 bar or force)
      m_pipeline.m_stage7.RefreshSnapshot();
      SVpSnapshot vpSnap;
      vpSnap.Reset();
      bool hasVp     = m_pipeline.m_stage7.GetSnapshot(vpSnap);
      bool vpStageOn = m_pipeline.m_stage7.IsEnabled();
      bool drawRails = m_showVpRails && vpStageOn && hasVp;
      bool drawHist  = m_showVolumeProfile && hasVp && (vpStageOn || m_pipeline.m_stage7.ShouldDrawChart());
      datetime vpBar = iTime(_Symbol, PERIOD_M15, 1);
      if(m_vp != NULL)
        {
         if(drawRails || drawHist)
           {
            if(forceVp || vpBar != m_lastVpDrawnBar)
              {
               m_vp.DrawFromSnapshot(vpSnap, waveDir, drawRails, drawHist, forceVp);
               m_lastVpDrawnBar = vpBar;
              }
           }
         else if(m_lastVpDrawnBar != 0 || forceVp)
           {
            m_vp.Clear();
            m_lastVpDrawnBar = 0;
           }
        }

      // 3. Live basket telemetry -> dynamic TradeBox SL/BE/TRAIL + HUD
      int openCount = m_trades.OpenCount();
      double basketLots = 0.0, basketPnl = 0.0, liveSl = 0.0, basketR = 0.0;
      string basketDir = "", slState = "SL";
      if(openCount > 0)
        {
         long magic = m_trades.Magic();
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
         if(m_tradeBoxes != NULL)
           {
            double rDist = m_tradeBoxes.InitialRiskDist();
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
            m_tradeBoxes.OnTickUpdate(liveSl, basketPnl, basketR);
           }
        }

      // 3b. Live S/R wall active/triggered highlighting (mid-bar, zero flicker)
      string srArmed = m_trades.ActiveSrWatcherLabel();
      if(srArmed == "" && openCount == 0 && m_waveInfo != NULL)
        {
         SWaveState ws = m_waveInfo.State();
         if(ws.waitingBreak && (ws.waitReason == "H4" || ws.waitReason == "H1"))
           {
            if(ws.waitReason == "H1")
               srArmed = (ws.dir == SIGNAL_BUY) ? "H1.R2" : ((ws.dir == SIGNAL_SELL) ? "H1.S2" : "");
            else
               srArmed = (ws.dir == SIGNAL_BUY) ? "H4.R3" : ((ws.dir == SIGNAL_SELL) ? "H4.S3" : "");
           }
        }
      m_srArmedWall = srArmed;
      if(m_srBoxes != NULL)
        {
         double livePx = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         if(livePx <= 0.0) livePx = iClose(_Symbol, PERIOD_CURRENT, 0);
         m_srBoxes.RefreshLiveState(livePx, atrVal, srArmed);
        }

      // 3c. Stage 8 Real-Time Per-Wave Fibonacci telemetry + chart visuals
      if(m_fibEngine != NULL)
        {
         bool fibFilterOn = m_pipeline.m_stage8.IsEnabled();
         bool fibTradeOn  = m_pipeline.m_stage8.UseFibTrade();
         bool drawFib     = m_pipeline.m_stage8.ShouldDrawChart();
         m_fibState = m_fibEngine.StateSummary(fibFilterOn, fibTradeOn);
         m_fibJson  = m_fibEngine.BuildFibJson(fibFilterOn, drawFib, fibTradeOn);
         m_fibEngine.DrawChartOverlay(drawFib, (openCount > 0));
        }
      else
        {
         m_fibState = "";
         m_fibJson  = "";
        }

      // 4. Compact institutional top-left HUD
      double spreadPts      = (double)SymbolInfoInteger(_Symbol, SYMBOL_SPREAD);
      double spreadAtrRatio = (atrVal > 0.0) ? ((spreadPts * _Point) / atrVal) : 0.0;
      string laneId         = (active != NULL) ? active.Id() : fallbackLane;
      string waveStr        = SignalToString(waveDir);

      string vpEnergyTag = "";
      if(vpStageOn && hasVp)
        {
         ENUM_SIGNAL vpDir = (openCount > 0) ? ((basketDir == "BUY") ? SIGNAL_BUY : SIGNAL_SELL) : waveDir;
         if(vpDir == SIGNAL_BUY || vpDir == SIGNAL_SELL)
           {
            double vpPx = (vpDir == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
            double vpSc = 1.0; bool vpPyr = true, vpHb = false; string vpW = "";
            ENUM_VP_ENERGY vpE = m_pipeline.m_stage7.EvaluateEnergy(vpDir, vpPx, m_risk.GetCurrentAdx(), false, vpSc, vpPyr, vpHb, vpW);
            vpEnergyTag = vpHb ? "EXTREME" : CStage7VolumeProfile::EnergyToString(vpE);
           }
        }
      m_vpEnergyTag = vpEnergyTag;

      string phaseTag = (m_waveInfo != NULL) ? m_waveInfo.PhaseTag() : "";
      if(active != NULL && active.PendingCounterFlip())
        {
         string pTag = active.PendingFlipTag();
         if(pTag != "")
            phaseTag = (phaseTag != "") ? (phaseTag + " | " + pTag) : pTag;
        }
      m_hud.Render(laneId, execStr, entryStr, isTradingChart, agentPaused,
                   m_risk.InTradingWindow(), m_risk.WinStartHour(), m_risk.WinEndHour(),
                   spreadPts, spreadAtrRatio, m_maxSpreadAtrRatio,
                   openCount, basketDir, basketLots, basketPnl, basketR, slState,
                   waveStr, m_gateStatus, m_gateBlocked,
                   vpStageOn && hasVp, vpSnap.val, vpSnap.poc, vpSnap.vah,
                   m_risk.DrawdownPct(), m_risk.MaxDdPct(),
                   m_risk.DailyLossUsedPct(), m_risk.MaxDailyLossPct(),
                   m_risk.NewsBlackout(), vpEnergyTag, phaseTag,
                   m_risk.IsWeekendClosed(), (TerminalInfoInteger(TERMINAL_CONNECTED) != 0),
                   m_activeRegime);
     }
  };

#endif
