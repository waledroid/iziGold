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

   void SetActiveRegime(string reg)
     {
      if(reg == "") return;
      string k = reg;
      StringTrimLeft(k);
      StringTrimRight(k);
      StringToLower(k);
      if(k == "wave_rider" || k == "hybrid_runner" || k == "iziwave_core")
         m_activeRegime = k;
      else
         m_activeRegime = "hybrid_runner";
      m_chopDefense = false;
     }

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

      // 1a. Wave-Aware M15 S/R Wall Exit (Clean 2-Regime + Chop-Adaptive Hybrid Runner):
      //     - hybrid_runner (choppy wave: priorChopProbe / WAVE_CAT_CHOP / VP_ENERGY_LOW):
      //         Fib >= 78.6%, >= +0.40R (+0.25R M15xFib), 23.6% dip | ATR fallback 1.00/0.50/1.25/0.25
      //     - hybrid_runner (normal breakout):
      //         Fib >= 100%,  >= +0.65R (+0.40R M15xFib), 23.6% dip | ATR fallback 2.00/1.00/2.50/0.40
      //     - wave_rider (extended trend):
      //         Fib >= 127.2%,>= +0.85R (+0.60R M15xFib), 38.2% dip | ATR fallback 3.00/1.50/3.50/0.50
      if(m_plExitSrWatcher && m_plExitSrM15Ext)
        {
         double waveOriginPx = 0.0;
         bool isChopWave = false;
         if(m_waveInfo != NULL)
           {
            SWaveState ws = m_waveInfo.State();
            if((isBuy && ws.dir == SIGNAL_BUY) || (!isBuy && ws.dir == SIGNAL_SELL))
              {
               waveOriginPx = m_waveInfo.SwingStartPrice();
               if(waveOriginPx <= 0.0)
                  waveOriginPx = m_waveInfo.OriginPrice();
              }
            isChopWave = (ws.priorChopProbe || ws.category == WAVE_CAT_CHOP || ws.vpEnergy == VP_ENERGY_LOW);
           }
         bool isWaveRider = (m_activeRegime == "wave_rider");
         bool chopAdapt   = (!isWaveRider && isChopWave);
         double effM15ExtMinAtr   = chopAdapt ? 1.25 : (isWaveRider ? 3.50 : m_srM15ExtMinAtr);
         double effM15WaveMinAtr  = chopAdapt ? 1.00 : (isWaveRider ? 3.00 : m_srM15WaveMinAtr);
         double effM15EntryMinAtr = chopAdapt ? 0.50 : (isWaveRider ? 1.50 : 1.00);
         double effM15RetAtr      = chopAdapt ? 0.25 : (isWaveRider ? 0.50 : 0.40);
         double effM15RetRejAtr   = chopAdapt ? 0.20 : (isWaveRider ? 0.45 : 0.35);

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
               if(chopAdapt)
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
         SSrWallWatchCfg m15Cfg;
         m15Cfg.Reset();
         m15Cfg.tiers             = "M15";
         m15Cfg.isM15Mode         = true;
         m15Cfg.addsOnly          = false;
         m15Cfg.armedKey          = m_trades.SrM15WatcherArmedKeyPub();
         m15Cfg.peakKey           = m_trades.SrM15WatcherPeakKeyPub();
         m15Cfg.farKey            = m_trades.SrM15WatcherFarKeyPub();
         m15Cfg.m15StallBars      = 2; // Wait 2 completed M15 bars (NO BE now) before exiting on a stalled M15 wall
         m15Cfg.m15HardRejectAtr  = 0.55; // Profit-protection cap during 2-bar wait (exit immediately on >=0.55 ATR rejection off peakPx)
         m15Cfg.armBarKey         = m_trades.SrM15WatcherArmBarKeyPub();
         m15Cfg.stallBarsKey      = m_trades.SrM15WatcherStallKeyPub();
         m15Cfg.evalBarKey        = m_trades.SrM15WatcherEvalBarKeyPub();
         m15Cfg.wallPxKey         = m_trades.SrM15WatcherWallPxKeyPub();
         m15Cfg.srExitPriceKey    = m_trades.SrExitPriceKeyPub();
         m15Cfg.srReentryArmedKey = m_trades.SrReentryArmedKeyPub();
         m15Cfg.srReentryDirKey   = m_trades.SrReentryDirKeyPub();
         m15Cfg.minAdvAtr         = effM15ExtMinAtr;
         m15Cfg.waveOriginPx      = waveOriginPx;
         m15Cfg.minWaveTravelAtr  = effM15WaveMinAtr;
         m15Cfg.minEntryAdvAtr    = effM15EntryMinAtr;
         m15Cfg.retraceAtr        = effM15RetAtr;
         m15Cfg.retraceRejectAtr  = effM15RetRejAtr;
         m15Cfg.useFibArm         = useFibM15;
         m15Cfg.fibExtPct         = fibExtNow;
         m15Cfg.minFibExtPct      = minFibExt;
         m15Cfg.minProfitPrice    = minProfitPx;
         m15Cfg.fibRetracePct     = fibRetNow;
         m15Cfg.minFibRetrace     = minFibRet;
         m15Cfg.fibConfTag        = fibConfTag;
         if(CExitRideModule::EvaluateUnifiedSrWallExit(
               m_srZones, m15Cfg, isBuy, currentPx, oldestOpenPx, atrVal, basketPnl, m15ExitReason))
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

      // 1b. H4 / H1 S/R Wall Watcher Exit (2-Regime + Chop-Adaptive InitialR + H1xFib confluence)
      if(m_plExitSrWatcher && (!m_plExitSrAddsOnly || openCount > 1))
        {
         string srExitReason = "";
         bool isWaveRiderH1 = (m_activeRegime == "wave_rider");
         bool chopAdaptH1 = (!isWaveRiderH1 && m_waveInfo != NULL &&
                             (m_waveInfo.State().priorChopProbe ||
                              m_waveInfo.State().category == WAVE_CAT_CHOP ||
                              m_waveInfo.State().vpEnergy == VP_ENERGY_LOW));
         double effH1MinProfitAtr = chopAdaptH1 ? 0.50 : 0.75;
         double effH1MinProfitPx  = 0.0;
         // Stage 8 Fibonacci: 2-regime (+ chop-adaptive) InitialR floor + H1xFib confluence easing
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
            if(chopAdaptH1)
               effH1MinProfitPx = (hasH1Conf ? 0.25 : 0.40) * initRH1;
            else if(isWaveRiderH1)
               effH1MinProfitPx = (hasH1Conf ? 0.60 : 0.85) * initRH1;
            else
               effH1MinProfitPx = (hasH1Conf ? 0.40 : 0.65) * initRH1;
           }
         SSrWallWatchCfg srCfg;
         srCfg.Reset();
         srCfg.tiers             = m_plExitSrH4Only ? "H4" : m_srTiers;
         srCfg.isM15Mode         = false;
         srCfg.addsOnly          = m_plExitSrAddsOnly;
         srCfg.armedKey          = m_trades.SrWatcherArmedKeyPub();
         srCfg.peakKey           = m_trades.SrWatcherPeakKeyPub();
         srCfg.farKey            = m_trades.SrWatcherFarKeyPub();
         srCfg.srExitPriceKey    = m_trades.SrExitPriceKeyPub();
         srCfg.srReentryArmedKey = m_trades.SrReentryArmedKeyPub();
         srCfg.srReentryDirKey   = m_trades.SrReentryDirKeyPub();
         srCfg.h1MinProfitAtr    = effH1MinProfitAtr;
         srCfg.h1MinProfitPrice  = effH1MinProfitPx;
         if(CExitRideModule::EvaluateUnifiedSrWallExit(
               m_srZones, srCfg, isBuy, currentPx, oldestOpenPx, atrVal, basketPnl, srExitReason))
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
            bool   bankerDone = (GlobalVariableGet(m_trades.BankerHarvestedKeyPub()) >= 0.5) ||
                                (GlobalVariableGet(m_trades.BoosterTicketKeyPub()) > 0.5);
            double targetSl   = 0.0;
            string ftReason   = "";
            bool   beLocked   = (GlobalVariableGet(m_trades.BreakevenLockedKeyPub()) >= 0.5);
            double addsPnl    = (openCount > 1) ? m_trades.AddsProfit(oldestTk) : 0.0;
            int action = m_pipeline.m_stage8.EvaluateFibTradeExit(
               isBuy, currentPx, oldestOpenPx, atrVal, totalAdv, basketPnl, openCount, bankerDone,
               m_activeRegime, m_waveInfo.State(), fs,
               m_trades.FibExtArmedKeyPub(), m_trades.FibExtPeakKeyPub(), targetSl, ftReason, addsPnl, beLocked);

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
               bool lockBe = (targetSl > 0.0 || m_plExitHalfBe);
               if(lockBe)
                  m_trades.LockRunnerAtBreakeven();
               GlobalVariableSet(m_trades.BankerHarvestedKeyPub(), 1.0);
               PrintFormat("ExitManager: 💰 %s (closed %d add legs, %s)",
                           ftReason, closedAdds, (lockBe ? "runner locked BE" : "runner original Fib SL kept"));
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
            // Base runner SL stays untouched in 2-regime mode (only extension rejection closes)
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
      // Fixed 1-leg +0.85 ATR Breakeven Brake (protects single runners, probes & re-entries before Fib TP)
      if(m_plExitHalfBe && m_trades.OpenCount() == 1 && totalAdv >= 0.85 * atrVal &&
         GlobalVariableGet(m_trades.BreakevenLockedKeyPub()) < 0.5)
        {
         m_trades.LockRunnerAtBreakeven();
         PrintFormat("ExitManager: 🔒 Fixed BE Brake (+%.2f ATR >= 0.85) — runner #%I64u locked at Breakeven %.2f",
                     totalAdv / atrVal, oldestTk, oldestOpenPx);
        }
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
         bool   bankerDone = (GlobalVariableGet(m_trades.BankerHarvestedKeyPub()) >= 0.5);
         bool   beLocked   = (GlobalVariableGet(m_trades.BreakevenLockedKeyPub()) >= 0.5);
         // Per-symbol trail width: 2.0 ATR BTC (wider noise floor) / 1.5 ATR Gold (or 1.0 ATR if wide_1_5_atr is off)
         double trailMult  = (StringFind(_Symbol, "BTC") >= 0) ? 2.0 : (m_plExitTrailWide15 ? 1.5 : 1.0);
         // Unified single-source regime-aware Fib Shelf Trail (runs alongside ATR trail; tightens only)
         bool fibShelfTrailOn = (m_pipeline != NULL && m_fibEngine != NULL &&
                                 m_pipeline.m_stage8.UseFibTp() && m_fibEngine.State().valid);
         if(fibShelfTrailOn)
           {
            double totalAdv   = isBuy ? (currentPx - oldestOpenPx) : (oldestOpenPx - currentPx);
            double shelfSl = 0.0; string shelfLbl = "";
            if(m_pipeline.m_stage8.ComputeFibShelfStop(
                  isBuy, currentPx, oldestOpenPx, atrVal, totalAdv, m_activeRegime, m_fibEngine.State(),
                  shelfSl, shelfLbl, bankerDone, beLocked) && shelfSl > 0.0)
              {
               string shDet = "";
               if(m_trades.TightenStopsToPrice(shelfSl, shDet))
                 {
                  if(MathAbs(shelfSl - oldestOpenPx) <= 0.10 * atrVal)
                     GlobalVariableSet(m_trades.BreakevenLockedKeyPub(), 1.0);
                  PrintFormat("ExitManager: 🛡️ [FibShelfTrail] %s -> %.2f (%s)", shelfLbl, shelfSl, shDet);
                 }
              }
           }
         // Engage ATR Trend-Ride Trailing Stop once BE lock (+0.85 ATR) or banker harvest is active
         // (matches NO-BE-now Wait-2-bar backtest: never chokes trades before BE lock)
         if(!fibShelfTrailOn || beLocked || bankerDone)
           {
            CExitRideModule::UpdateTrendRideTrailingStop(
               m_trade, m_trades.Magic(), isBuy, currentPx, oldestOpenPx, atrVal,
               m_trades.PeakKeyPub(), m_plExitTrailBarClose, m_plExitTrailWide15, m_trades.TrailBarKeyPub(),
               trailMult);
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
