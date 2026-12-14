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
                         bool chopDefense = false)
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

      // 1a. Wave-Aware M15 S/R Wall Exit:
      //     - Normal regimes (hybrid_runner / wave_rider): >= 2.00 ATR wave travel (SwingStartPrice,
      //       fallback OriginPrice), >= 0.75 ATR entry profit, 2.50 ATR fallback, 0.35 / 0.30 ATR retrace.
      //     - chop_defense (sideways range defense): >= 1.00 ATR wave travel, >= 0.50 ATR entry
      //       profit, 1.25 ATR fallback, 0.25 / 0.20 ATR rejection retrace.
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
         double effM15ExtMinAtr   = m_chopDefense ? 1.25 : m_srM15ExtMinAtr;
         double effM15WaveMinAtr  = m_chopDefense ? 1.00 : m_srM15WaveMinAtr;
         double effM15EntryMinAtr = m_chopDefense ? 0.50 : 0.75;
         double effM15RetAtr      = m_chopDefense ? 0.25 : 0.35;
         double effM15RetRejAtr   = m_chopDefense ? 0.20 : 0.30;
         string m15ExitReason = "";
         if(CExitRideModule::EvaluateM15ExtendedWallExit(
               m_srZones, isBuy, currentPx, oldestOpenPx, atrVal, basketPnl,
               m_trades.SrM15WatcherArmedKeyPub(), m_trades.SrM15WatcherPeakKeyPub(), m_trades.SrM15WatcherFarKeyPub(),
               m_trades.SrExitPriceKeyPub(), m_trades.SrReentryArmedKeyPub(), m_trades.SrReentryDirKeyPub(),
               m15ExitReason, effM15ExtMinAtr, waveOriginPx, effM15WaveMinAtr,
               effM15EntryMinAtr, effM15RetAtr, effM15RetRejAtr))
           {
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

      // 1b. H4 / H1 S/R Wall Watcher Exit
      if(m_plExitSrWatcher && (!m_plExitSrAddsOnly || openCount > 1))
        {
         string srExitReason = "";
         double effH1MinProfitAtr = m_chopDefense ? 0.50 : 0.75;
         // Stage 8 Fibonacci: S/R + Fib confluence tightens H1 profit floor to 0.50 ATR (no-op when disabled)
         if(effH1MinProfitAtr > 0.50 && m_pipeline != NULL && m_fibEngine != NULL &&
            m_srZones != NULL && m_pipeline.m_stage8.UseSrConfluence())
           {
            string wTier = "", fibLvl = "";
            double wEdge = 0.0, wFar = 0.0;
            if(m_srZones.VerdictWithEdge(dir, currentPx, 0.30 * atrVal, "H1", wTier, wEdge, wFar) == 0)
              {
               double wLo = MathMin(wEdge, wFar), wHi = MathMax(wEdge, wFar);
               if(m_pipeline.m_stage8.IsSrWallConfluent(wLo, wHi, atrVal, m_fibEngine.State(), fibLvl))
                  effH1MinProfitAtr = 0.50;
              }
           }
         if(CExitRideModule::EvaluateSrWallWatcherExit(
               m_srZones, m_srTiers, isBuy, currentPx, atrVal, basketPnl,
               m_trades.SrWatcherArmedKeyPub(), m_trades.SrWatcherPeakKeyPub(), m_trades.SrWatcherFarKeyPub(),
               m_trades.SrExitPriceKeyPub(), m_trades.SrReentryArmedKeyPub(), m_trades.SrReentryDirKeyPub(),
               srExitReason, m_plExitSrH4Only, m_plExitSrAddsOnly,
               oldestOpenPx, effH1MinProfitAtr))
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

      // 1c. Stage 8 Fibonacci: Confluent 127.2% BE lock + progressive 161.8%->200%->261.8%
      //     rejection watcher & 38.2% runner giveback (no-op when stage8_fibonacci is disabled)
      if(m_pipeline != NULL && m_waveInfo != NULL && m_fibEngine != NULL && m_pipeline.m_stage8.UseExtExit161())
        {
         SFibState fs = m_fibEngine.State();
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
      return false;
     }

   // Wide Banker Pyramid TP Harvest & Optional +0.50 ATR Breakeven Lock
   void EvaluateBankerHarvest(bool isBuy, double currentPx, double atrVal, double totalAdv,
                              ulong oldestTk, double oldestOpenPx, bool &bankerDone)
     {
      if(!m_enabled || m_trades == NULL || atrVal <= 0.0) return;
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
         CExitRideModule::UpdateTrendRideTrailingStop(
            m_trade, m_trades.Magic(), isBuy, currentPx, oldestOpenPx, atrVal,
            m_trades.PeakKeyPub(), m_plExitTrailBarClose, m_plExitTrailWide15, m_trades.TrailBarKeyPub());
        }

      if(m_plExitWaveEma21 || m_plExitWaveAtrCap)
        {
         string waveRetReason = "";
         double basketPnl = m_trades.BasketProfit();
         if(CExitRideModule::EvaluateWaveRetracementExit(
               isBuy, oldestOpenPx, atrVal, ema21Val, basketPnl,
               m_trades.BarPeakKeyPub(), m_trades.RetraceBarKeyPub(),
               m_plExitWaveEma21, m_plExitWaveAtrCap,
               m_waveEmaArmAtr, m_waveEmaRetAtr,
               m_waveCapArmAtr, m_waveCapRetAtr,
               waveRetReason))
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
