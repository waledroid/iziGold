// ExitManager.mqh — Plug-and-Play Stage 6 Exit & Ride Subscriber Module.
// Subscribes to CWaveInfoModule (Central Wave Info) via CModuleBus:
//   - Reads live wave SwingStartPrice() for the 2.0 ATR wave-aware M15 S/R Wall Exit
//     (live-configurable via config/strategy.json shared.sr_m15_wave_min_atr)
//   - Manages H4/H1 S/R Wall Watcher, Wide Banker Pyramid Harvest, Trend Trail,
//     Two-Tier Closed-Bar Wave Retracement Exit, and HalfTrend Flip Exit
//   - Emits EVT_EXIT_TRIGGERED & EVT_EXIT_BREAKOUT_REARMED onto CModuleBus
#ifndef IZIWAVE_MODULE_EXIT_MANAGER_MQH
#define IZIWAVE_MODULE_EXIT_MANAGER_MQH

#include <iziWave/Core/WaveInfoModule.mqh>
#include <iziWave/Modules/FibEngineModule.mqh>
#include <iziWave/TradeManager.mqh>
#include <iziWave/Modules/ExitRideModule.mqh>
#include <iziWave/EntryPipeline/EntryPipeline.mqh>

class CExitManager : public IIziModule
  {
private:
   CTrade         m_trade;
   CTradeManager *m_trades;
   CSrZoneSet    *m_srZones;
   CEntryPipeline *m_pipeline;
   CFibEngineModule *m_fibEngine;
   string         m_srTiers;
   bool           m_plExitSrWatcher;
   bool           m_plExitSrAddsOnly;
   bool           m_plExitSrH4Only;
   bool           m_plExitSrM15Ext;
   double         m_srM15ExtMinAtr;
   double         m_srM15WaveMinAtr;
   bool           m_plExitHalfHarvest;
   bool           m_plExitHalfBe;
   bool           m_plExitTrendTrail;
   bool           m_plExitTrailBarClose;
   bool           m_plExitTrailWide15;
   bool           m_plExitWaveEma21;
   bool           m_plExitWaveAtrCap;
   bool           m_plAllowAdd2;
   bool           m_chopDefense;
   string         m_activeRegime;
   double         m_waveEmaArmAtr;
   double         m_waveEmaRetAtr;
   double         m_waveCapArmAtr;
   double         m_waveCapRetAtr;

public:
   CExitManager()
      : IIziModule("exit_manager", true),
        m_trades(NULL),
        m_srZones(NULL),
        m_pipeline(NULL),
        m_fibEngine(NULL),
        m_srTiers("H4,H1"),
        m_plExitSrWatcher(true),
        m_plExitSrAddsOnly(false),
        m_plExitSrH4Only(false),
        m_plExitSrM15Ext(true),
        m_srM15ExtMinAtr(2.50),
        m_srM15WaveMinAtr(2.00),
        m_plExitHalfHarvest(true),
        m_plExitHalfBe(false),
        m_plExitTrendTrail(false),
        m_plExitTrailBarClose(true),
        m_plExitTrailWide15(true),
        m_plExitWaveEma21(true),
        m_plExitWaveAtrCap(true),
        m_plAllowAdd2(true),
        m_chopDefense(false),
        m_activeRegime("hybrid_runner"),
        m_waveEmaArmAtr(3.0),
        m_waveEmaRetAtr(1.0),
        m_waveCapArmAtr(5.0),
        m_waveCapRetAtr(2.5)
     {}

   void Configure(CTradeManager *trades, CSrZoneSet *srZones, string srTiers,
                  double srM15ExtMinAtr, double srM15WaveMinAtr,
                  double emaArmAtr, double emaRetAtr,
                  double capArmAtr, double capRetAtr,
                  CEntryPipeline *pipeline = NULL, CFibEngineModule *fibEngine = NULL)
     {
      m_trades          = trades;
      if(m_trades != NULL) m_trades.ConfigureTrade(m_trade);
      m_srZones         = srZones;
      m_pipeline        = pipeline;
      m_fibEngine       = fibEngine;
      m_srTiers         = srTiers;
      if(srM15ExtMinAtr  > 0.0) m_srM15ExtMinAtr  = srM15ExtMinAtr;
      if(srM15WaveMinAtr > 0.0) m_srM15WaveMinAtr = srM15WaveMinAtr;
      if(emaArmAtr       > 0.0) m_waveEmaArmAtr   = emaArmAtr;
      if(emaRetAtr       > 0.0) m_waveEmaRetAtr   = emaRetAtr;
      if(capArmAtr       > 0.0) m_waveCapArmAtr   = capArmAtr;
      if(capRetAtr       > 0.0) m_waveCapRetAtr   = capRetAtr;
     }

   void SetPipelineFlags(bool srWatcher, bool bankerHarvest, bool halfBe, bool trendTrail,
                         bool srAddsOnly, bool srH4Only,
                         bool trailBarClose, bool trailWide15,
                         bool waveEma21, bool waveAtrCap,
                         bool srM15Ext, bool allowAdd2,
                         bool chopDefense = false, string activeRegime = "")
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
      m_plAllowAdd2         = allowAdd2;
      m_chopDefense         = chopDefense;
      if(activeRegime != "") m_activeRegime = activeRegime;
     }

   void SetActiveRegime(string reg) { if(reg != "") { m_activeRegime = reg; m_chopDefense = (reg == "chop_defense"); } }

   virtual void OnEvent(const SModuleEvent &evt) override
     {
      if(!m_enabled) return;
      if(evt.type == EVT_REGIME_CHANGED && evt.tag != "")
         SetActiveRegime(evt.tag);
     }

   void   SetSrM15WaveMinAtr(double v) { if(v > 0.0) m_srM15WaveMinAtr = v; }
   double SrM15WaveMinAtr() const      { return m_srM15WaveMinAtr; }
   double BankerHarvestAtr() const     { return m_plAllowAdd2 ? 1.75 : 1.50; }

   // Evaluates Stage 6 exits for the active open basket.
   // Returns true if the entire basket was closed (caller stops remaining manage steps).
   bool EvaluatePrePyramidExits(bool isBuy, double currentPx, ulong oldestTk, double oldestOpenPx,
                                double atrVal, int openCount)
     {
      if(!m_enabled || m_trades == NULL || atrVal <= 0.0 || openCount <= 0) return false;
      double basketPnl = m_trades.BasketProfit();
      ENUM_SIGNAL dir  = isBuy ? SIGNAL_BUY : SIGNAL_SELL;
      long wid         = (m_waveInfo != NULL) ? m_waveInfo.State().waveId : 0;

      // 1a. Wave-Aware M15 S/R Wall Exit (distinct 3-regime profiles):
      //     - chop_defense (sideways range): wave >= 1.00 ATR, entry >= 0.50 ATR, fallback 1.25 ATR, retrace 0.25 / 0.20 ATR.
      //     - hybrid_runner (balanced/pyramids): wave >= 2.00 ATR, entry >= 1.00 ATR, fallback 2.50 ATR, retrace 0.40 / 0.35 ATR.
      //     - wave_rider (trend runner): wave >= 3.00 ATR, entry >= 1.50 ATR, fallback 3.50 ATR, retrace 0.50 / 0.45 ATR.
      if(m_plExitSrWatcher && m_plExitSrM15Ext)
        {
         double waveOriginPx = 0.0;
         if(m_waveInfo != NULL)
           {
            ENUM_SIGNAL wDir = m_waveInfo.State().dir;
            if((isBuy && wDir == SIGNAL_BUY) || (!isBuy && wDir == SIGNAL_SELL))
              {
               waveOriginPx = m_waveInfo.SwingStartPrice();
               if(waveOriginPx <= 0.0)
                  waveOriginPx = m_waveInfo.OriginPrice();
              }
           }
         bool isWaveRider = (m_activeRegime == "wave_rider");
         double effM15ExtMinAtr   = m_chopDefense ? 1.25 : (isWaveRider ? 3.50 : m_srM15ExtMinAtr);
         double effM15WaveMinAtr  = m_chopDefense ? 1.00 : (isWaveRider ? 3.00 : m_srM15WaveMinAtr);
         double effM15EntryMinAtr = m_chopDefense ? 0.50 : (isWaveRider ? 1.50 : 1.00);
         double effM15RetAtr      = m_chopDefense ? 0.25 : (isWaveRider ? 0.50 : 0.40);
         double effM15RetRejAtr   = m_chopDefense ? 0.20 : (isWaveRider ? 0.45 : 0.35);

         // Fib-guided 3-regime M15 wall arming (replaces fixed ATR thresholds when Stage 8 Fib Filter is ON):
         //   chop_defense  : Fib >= 78.6%, >= +0.40R (+0.25R if M15xFib cluster), 23.6% Fib dip
         //   hybrid_runner : Fib >= 100%,  >= +0.65R (+0.40R if M15xFib cluster), 23.6% Fib dip
         //   wave_rider    : Fib >= 127.2%,>= +0.85R (+0.60R if M15xFib cluster), 38.2% Fib dip
         bool   useFibM15   = false;
         double fibExtNow   = -1.0, minFibExt = 1.00, minProfitPx = 0.0;
         double fibRetNow   = -1.0, minFibRet = 0.0;
         string fibConfTag  = "";
         if(m_pipeline != NULL && m_fibEngine != NULL && m_pipeline.m_stage8.IsEnabled())
           {
            SFibState fm = m_fibEngine.State();
            if(fm.valid && fm.curExtPct >= 0.0)
              {
               useFibM15 = true;
               fibExtNow = fm.curExtPct;
               fibRetNow = fm.curRetracePct;
               bool hasM15Conf = false;
               if(m_srZones != NULL && m_pipeline.m_stage8.UseSrConfluence())
                 {
                  string mTier = ""; double mEdge = 0.0, mFar = 0.0;
                  if(m_srZones.VerdictWithEdge(dir, currentPx, 0.30 * atrVal, "M15", mTier, mEdge, mFar) == 0)
                    {
                     double mLo = MathMin(mEdge, mFar), mHi = MathMax(mEdge, mFar);
                     if(m_pipeline.m_stage8.IsSrWallConfluent(mLo, mHi, atrVal, fm, fibConfTag))
                        hasM15Conf = true;
                    }
                 }
               double initR = m_trades.InitialR();
               if(initR <= 0.0) initR = atrVal;
               if(m_chopDefense)
                 {
                  minFibExt   = 0.786;
                  minProfitPx = (hasM15Conf ? 0.25 : 0.40) * initR;
                  minFibRet   = 0.236;
                 }
               else if(isWaveRider)
                 {
                  minFibExt   = 1.272;
                  minProfitPx = (hasM15Conf ? 0.60 : 0.85) * initR;
                  minFibRet   = 0.382;
                 }
               else
                 {
                  minFibExt   = 1.000;
                  minProfitPx = (hasM15Conf ? 0.40 : 0.65) * initR;
                  minFibRet   = 0.236;
                 }
              }
           }

         string m15ExitReason = "";
         if(CExitRideModule::EvaluateM15ExtendedWallExit(
               m_srZones, isBuy, currentPx, oldestOpenPx, atrVal, basketPnl,
               m_trades.SrM15WatcherArmedKeyPub(), m_trades.SrM15WatcherPeakKeyPub(), m_trades.SrM15WatcherFarKeyPub(),
               m_trades.SrExitPriceKeyPub(), m_trades.SrReentryArmedKeyPub(), m_trades.SrReentryDirKeyPub(),
               m15ExitReason, effM15ExtMinAtr, waveOriginPx, effM15WaveMinAtr,
               effM15EntryMinAtr, effM15RetAtr, effM15RetRejAtr,
               useFibM15, fibExtNow, minFibExt, minProfitPx, fibRetNow, minFibRet, fibConfTag))
           {
            m15ExitReason = "[" + m_activeRegime + "] " + m15ExitReason;
            m_trades.CloseAll(m15ExitReason);
            if(m_bus != NULL)
              {
               m_bus.EmitSimple(EVT_EXIT_TRIGGERED, m_id, dir, wid, currentPx, basketPnl, "M15", m15ExitReason);
               m_bus.EmitSimple(EVT_EXIT_BREAKOUT_REARMED, m_id, dir, wid,
                                GlobalVariableGet(m_trades.SrExitPriceKeyPub()), 0.0, "M15", m15ExitReason);
              }
            return true;
           }
        }

      // 1b. H4 / H1 S/R Wall Watcher Exit (Upgrade #4: 3-regime InitialR + H1xFib confluence when Fib ON)
      if(m_plExitSrWatcher && (!m_plExitSrAddsOnly || openCount > 1))
        {
         string srExitReason = "";
         double effH1MinProfitAtr = m_chopDefense ? 0.50 : 0.75;
         double effH1MinProfitPx  = 0.0;
         bool isWaveRiderH1 = (m_activeRegime == "wave_rider");
         // Stage 8 Fibonacci: 3-regime InitialR floor + H1xFib confluence easing (falls back to ATR when disabled)
         if(m_pipeline != NULL && m_fibEngine != NULL && m_pipeline.m_stage8.IsEnabled() && m_fibEngine.State().valid)
           {
            bool hasH1Conf = false;
            if(m_srZones != NULL && m_pipeline.m_stage8.UseSrConfluence())
              {
               string wTier = "", fibLvl = "";
               double wEdge = 0.0, wFar = 0.0;
               if(m_srZones.VerdictWithEdge(dir, currentPx, 0.30 * atrVal, "H1", wTier, wEdge, wFar) == 0)
                 {
                  double wLo = MathMin(wEdge, wFar), wHi = MathMax(wEdge, wFar);
                  if(m_pipeline.m_stage8.IsSrWallConfluent(wLo, wHi, atrVal, m_fibEngine.State(), fibLvl))
                    {
                     hasH1Conf = true;
                     effH1MinProfitAtr = 0.50;
                    }
                 }
              }
            double initRH1 = m_trades.InitialR();
            if(initRH1 <= 0.0) initRH1 = atrVal;
            if(m_chopDefense)
               effH1MinProfitPx = (hasH1Conf ? 0.25 : 0.40) * initRH1;
            else if(isWaveRiderH1)
               effH1MinProfitPx = (hasH1Conf ? 0.60 : 0.85) * initRH1;
            else
               effH1MinProfitPx = (hasH1Conf ? 0.40 : 0.65) * initRH1;
           }
         if(CExitRideModule::EvaluateSrWallWatcherExit(
               m_srZones, m_srTiers, isBuy, currentPx, atrVal, basketPnl,
               m_trades.SrWatcherArmedKeyPub(), m_trades.SrWatcherPeakKeyPub(), m_trades.SrWatcherFarKeyPub(),
               m_trades.SrExitPriceKeyPub(), m_trades.SrReentryArmedKeyPub(), m_trades.SrReentryDirKeyPub(),
               srExitReason, m_plExitSrH4Only, m_plExitSrAddsOnly,
               oldestOpenPx, effH1MinProfitAtr, effH1MinProfitPx))
           {
            if(m_plExitSrAddsOnly)
              {
               m_trades.CloseAddsOnly(oldestTk, srExitReason);
               if(m_bus != NULL)
                  m_bus.EmitSimple(EVT_EXIT_TRIGGERED, m_id, dir, wid, currentPx, basketPnl, "SR_ADDS", srExitReason);
              }
            else
              {
               m_trades.CloseAll(srExitReason);
               if(m_bus != NULL)
                 {
                  m_bus.EmitSimple(EVT_EXIT_TRIGGERED, m_id, dir, wid, currentPx, basketPnl, "SR_FULL", srExitReason);
                  m_bus.EmitSimple(EVT_EXIT_BREAKOUT_REARMED, m_id, dir, wid,
                                   GlobalVariableGet(m_trades.SrExitPriceKeyPub()), 0.0, "SR_FULL", srExitReason);
                 }
               return true;
              }
           }
        }

      // 1c. Stage 8 Fib Trade (3-Regime Fib TP / Banker Harvest / Structural SL Ratchet)
      //     OR Layer A Fib Filter Extension Watcher when Fib Trade TP is OFF.
      if(m_pipeline != NULL && m_waveInfo != NULL && m_fibEngine != NULL)
        {
         SFibState fs = m_fibEngine.State();
         if(m_pipeline.m_stage8.UseFibTp())
           {
            double totalAdv   = isBuy ? (currentPx - oldestOpenPx) : (oldestOpenPx - currentPx);
            bool   bankerDone = (GlobalVariableGet(m_trades.BankerHarvestedKeyPub()) >= 0.5);
            double targetSl   = 0.0;
            string ftReason   = "";
            int action = m_pipeline.m_stage8.EvaluateFibTradeExit(
               isBuy, currentPx, oldestOpenPx, atrVal, totalAdv, basketPnl, openCount, bankerDone,
               m_activeRegime, m_waveInfo.State(), fs,
               m_trades.FibExtArmedKeyPub(), m_trades.FibExtPeakKeyPub(), targetSl, ftReason);

            if(action == FIB_ACTION_CLOSE_ALL)
              {
               m_trades.CloseAll(ftReason);
               if(m_bus != NULL)
                  m_bus.EmitSimple(EVT_EXIT_TRIGGERED, m_id, dir, wid, currentPx, basketPnl, "FIB_TP", ftReason);
               return true;
              }
            else if(action == FIB_ACTION_HARVEST_ADDS)
              {
               int closedAdds = m_trades.CloseAddsOnly(oldestTk, ftReason);
               m_trades.LockRunnerAtBreakeven();
               GlobalVariableSet(m_trades.BankerHarvestedKeyPub(), 1.0);
               PrintFormat("ExitManager: 💰 %s (closed %d add legs, runner locked BE)", ftReason, closedAdds);
               if(m_bus != NULL)
                  m_bus.EmitSimple(EVT_EXIT_TRIGGERED, m_id, dir, wid, currentPx, basketPnl, "FIB_HARVEST", ftReason);
              }
            else if(action == FIB_ACTION_TIGHTEN_SL && targetSl > 0.0)
              {
               string slDet = "";
               if(m_trades.TightenStopsToPrice(targetSl, slDet))
                 {
                  if(MathAbs(targetSl - oldestOpenPx) <= 0.10 * atrVal)
                     GlobalVariableSet(m_trades.BreakevenLockedKeyPub(), 1.0);
                  PrintFormat("ExitManager: 🛡️ %s (%s)", ftReason, slDet);
                 }
              }
           }
         else if(m_pipeline.m_stage8.UseExtExit161())
           {
            if(GlobalVariableGet(m_trades.BreakevenLockedKeyPub()) < 0.5 &&
               m_pipeline.m_stage8.ShouldLockBeAt127(fs, isBuy, currentPx, atrVal, basketPnl))
              {
               m_trades.LockRunnerAtBreakeven();
               PrintFormat("ExitManager: 🛡️ [Stage8Fib] Confluent 127.2%% Cluster *%d reached — runner SL locked at BE",
                           fs.ext1272Cluster);
              }
            string fibExitReason = "";
            if(m_pipeline.m_stage8.EvaluateExtensionExit(
                  isBuy, currentPx, oldestOpenPx, atrVal, basketPnl, m_waveInfo.State(), fs,
                  m_trades.FibExtArmedKeyPub(), m_trades.FibExtPeakKeyPub(), fibExitReason))
              {
               m_trades.CloseAll(fibExitReason);
               if(m_bus != NULL)
                  m_bus.EmitSimple(EVT_EXIT_TRIGGERED, m_id, dir, wid, currentPx, basketPnl, "FIB_EXT", fibExitReason);
               return true;
              }
           }
        }
      return false;
     }

   // Wide Banker Pyramid TP Harvest & Optional +0.50 ATR Breakeven Lock
   void EvaluateBankerHarvest(bool isBuy, double currentPx, double atrVal, double totalAdv,
                              ulong oldestTk, double oldestOpenPx, bool &bankerDone)
     {
      if(!m_enabled || m_trades == NULL || atrVal <= 0.0) return;
      // When Fib Trade TP is ON, Fib Banker Harvest (161.8% / 127.2% Cluster) replaces fixed +1.75 ATR
      if(m_pipeline != NULL && m_fibEngine != NULL && m_pipeline.m_stage8.UseFibTp() && m_fibEngine.State().valid)
         return;
      if(!m_plExitHalfHarvest && !m_plExitHalfBe) return;
      CExitRideModule::CheckPyramidHarvestAtHalfAtr(
         m_trade, m_trades.SinkPtr(), m_trades.Magic(),
         isBuy, currentPx, atrVal, totalAdv,
         oldestTk, oldestOpenPx, bankerDone,
         m_trades.BankerHarvestedKeyPub(), m_trades.BreakevenLockedKeyPub(), m_trades.RatchetStepKeyPub(),
         m_trades.Add1TicketKeyPub(), m_trades.Add2TicketKeyPub(), m_trades.EntryModeStr(),
         m_plExitHalfHarvest, m_plExitHalfBe, BankerHarvestAtr());
     }

   // Post-pyramid ride exits: Trend-Ride Trailing Stop & Two-Tier Closed-Bar Wave Retracement Exit
   bool EvaluatePostPyramidExits(bool isBuy, double currentPx, double oldestOpenPx,
                                 double atrVal, double ema21Val)
     {
      if(!m_enabled || m_trades == NULL || atrVal <= 0.0) return false;
      ENUM_SIGNAL dir = isBuy ? SIGNAL_BUY : SIGNAL_SELL;
      long wid        = (m_waveInfo != NULL) ? m_waveInfo.State().waveId : 0;

      if(m_plExitTrendTrail)
        {
         // Upgrade #5: When Fib Trade TP is ON, trail structurally behind cleared Fib shelves
         // (100% -> BE, 127.2% -> 100%, 161.8% -> 127.2%, 200% -> 161.8%) instead of fixed 1.0/1.5 ATR
         bool fibShelfTrailOn = (m_pipeline != NULL && m_fibEngine != NULL &&
                                 m_pipeline.m_stage8.UseFibTp() && m_fibEngine.State().valid);
         if(fibShelfTrailOn)
           {
            SFibState ft = m_fibEngine.State();
            double shelfSl = 0.0; string shelfLbl = "";
            if(ft.ext2000 > 0.0 && ft.ext1618 > 0.0 &&
               (isBuy ? (currentPx >= ft.ext2000 + 0.15 * atrVal) : (currentPx <= ft.ext2000 - 0.15 * atrVal)))
              { shelfSl = ft.ext1618; shelfLbl = "Fib shelf 161.8%"; }
            else if(ft.ext1618 > 0.0 && ft.ext1272 > 0.0 &&
                    (isBuy ? (currentPx >= ft.ext1618 + 0.15 * atrVal) : (currentPx <= ft.ext1618 - 0.15 * atrVal)))
              { shelfSl = ft.ext1272; shelfLbl = "Fib shelf 127.2%"; }
            else if(ft.ext1272 > 0.0 && ft.ext1000 > 0.0 &&
                    (isBuy ? (currentPx >= ft.ext1272 + 0.15 * atrVal) : (currentPx <= ft.ext1272 - 0.15 * atrVal)))
              { shelfSl = ft.ext1000; shelfLbl = "Fib shelf 100%"; }
            else if(ft.ext1000 > 0.0 &&
                    (isBuy ? (currentPx >= ft.ext1000 + 0.15 * atrVal) : (currentPx <= ft.ext1000 - 0.15 * atrVal)))
              { shelfSl = oldestOpenPx; shelfLbl = "Fib shelf BE (cleared 100%)"; }
            if(shelfSl > 0.0)
              {
               string shDet = "";
               if(m_trades.TightenStopsToPrice(shelfSl, shDet))
                  PrintFormat("ExitManager: 🛡️ [FibShelfTrail] %s -> %.2f (%s)", shelfLbl, shelfSl, shDet);
              }
           }
         else
           {
            CExitRideModule::UpdateTrendRideTrailingStop(
               m_trade, m_trades.Magic(), isBuy, currentPx, oldestOpenPx, atrVal,
               m_trades.PeakKeyPub(), m_plExitTrailBarClose, m_plExitTrailWide15, m_trades.TrailBarKeyPub());
           }
        }

      if(m_plExitWaveEma21 || m_plExitWaveAtrCap)
        {
         string waveRetReason = "";
         double basketPnl = m_trades.BasketProfit();
         bool   useFibWaveRet = false;
         double fibExtA = 0.0, fibExtRng = 0.0, fibRetNow = -1.0;
         if(m_pipeline != NULL && m_fibEngine != NULL &&
            (m_pipeline.m_stage8.IsEnabled() || m_pipeline.m_stage8.UseFibTp()) && m_fibEngine.State().valid)
           {
            SFibState fwr = m_fibEngine.State();
            if(fwr.extBaseRange > 0.0 && fwr.extAnchorC > 0.0 && fwr.curRetracePct >= 0.0)
              {
               useFibWaveRet = true;
               fibExtA       = fwr.extAnchorC;
               fibExtRng     = fwr.extBaseRange;
               fibRetNow     = fwr.curRetracePct;
              }
           }
         if(CExitRideModule::EvaluateWaveRetracementExit(
               isBuy, oldestOpenPx, atrVal, ema21Val, basketPnl,
               m_trades.BarPeakKeyPub(), m_trades.RetraceBarKeyPub(),
               m_plExitWaveEma21, m_plExitWaveAtrCap,
               m_waveEmaArmAtr, m_waveEmaRetAtr,
               m_waveCapArmAtr, m_waveCapRetAtr,
               waveRetReason,
               useFibWaveRet, fibExtA, fibExtRng, fibRetNow))
           {
            m_trades.CloseAll(waveRetReason);
            if(m_bus != NULL)
               m_bus.EmitSimple(EVT_EXIT_TRIGGERED, m_id, dir, wid, currentPx, basketPnl, "WAVE_RET", waveRetReason);
            return true;
           }
        }
      return false;
     }
  };

#endif
