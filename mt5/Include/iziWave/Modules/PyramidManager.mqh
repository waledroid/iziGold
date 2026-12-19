// PyramidManager.mqh — Plug-and-Play Stage 5 Pyramid & Internal SL Subscriber Module.
// Subscribes to CWaveInfoModule (Central Wave Info) via CModuleBus:
//   - Tick-level Internal SL Ladder (Add #2 SL = E1, Add #1 SL = E0)
//   - Wide Banker Pyramid Additions (Add #1 @ +0.50 ATR, Add #2 @ +1.00 ATR)
//     gated by Wave Info VP Energy, POC wall, EMA55, S/R room, and prior-3-wave chop probe
//   - Bar-Close VP LOW LIFO Peel (peels newest add leg when VP drops to LOW)
//   - Emits EVT_PYRAMID_ADDED & EVT_PYRAMID_PEELED onto CModuleBus
#ifndef IZIWAVE_MODULE_PYRAMID_MANAGER_MQH
#define IZIWAVE_MODULE_PYRAMID_MANAGER_MQH

#include <iziWave/Core/WaveInfoModule.mqh>
#include <iziWave/Modules/FibEngineModule.mqh>
#include <iziWave/TradeManager.mqh>
#include <iziWave/Modules/PyramidModule.mqh>
#include <iziWave/EntryPipeline/EntryPipeline.mqh>

class CPyramidManager : public IIziModule
  {
private:
   CTrade         m_trade;
   CTradeManager *m_trades;
   CRiskManager  *m_risk;
   CSrZoneSet    *m_srZones;
   CEntryPipeline *m_pipeline;
   CFibEngineModule *m_fibEngine;
   string         m_srTiers;
   double         m_srPyramidRoomAtr;
   bool           m_plAllowAdd1;
   bool           m_plAllowAdd2;
   bool           m_plReqEma55;
   bool           m_plUseSrGuard;
   bool           m_plUseInternalSl;
   bool           m_plVpNoPocAdds;
   double         m_vpPocPrice;
   int            m_vpEnergyLevel;

public:
   CPyramidManager()
      : IIziModule("pyramid_manager", true),
        m_trades(NULL),
        m_risk(NULL),
        m_srZones(NULL),
        m_pipeline(NULL),
        m_fibEngine(NULL),
        m_srTiers("H4,H1"),
        m_srPyramidRoomAtr(0.50),
        m_plAllowAdd1(true),
        m_plAllowAdd2(true),
        m_plReqEma55(true),
        m_plUseSrGuard(true),
        m_plUseInternalSl(true),
        m_plVpNoPocAdds(false),
        m_vpPocPrice(0.0),
        m_vpEnergyLevel(2)
     {}

   void Configure(CTradeManager *trades, CRiskManager *risk, CSrZoneSet *srZones,
                  string srTiers, double srPyramidRoomAtr, CEntryPipeline *pipeline = NULL,
                  CFibEngineModule *fibEngine = NULL)
     {
      m_trades           = trades;
      if(m_trades != NULL) m_trades.ConfigureTrade(m_trade);
      m_risk             = risk;
      m_srZones          = srZones;
      m_pipeline         = pipeline;
      m_fibEngine        = fibEngine;
      m_srTiers          = srTiers;
      m_srPyramidRoomAtr = (srPyramidRoomAtr > 0.0) ? srPyramidRoomAtr : 0.50;
     }

   void SetPipelineFlags(bool allowAdd1, bool allowAdd2, bool reqEma55, bool useSrGuard, bool useInternalSl)
     {
      m_plAllowAdd1     = allowAdd1;
      m_plAllowAdd2     = allowAdd2;
      m_plReqEma55      = reqEma55;
      m_plUseSrGuard    = useSrGuard;
      m_plUseInternalSl = useInternalSl;
     }

   void SetVolumeProfileState(bool blockNearPoc, double pocPrice, int vpEnergyLevel)
     {
      m_plVpNoPocAdds = blockNearPoc;
      m_vpPocPrice    = pocPrice;
      m_vpEnergyLevel = vpEnergyLevel;
     }

   // Tick-level Internal SL Ladder (runs before adds so hit adds close immediately)
   void EnforceInternalStops(bool isBuy, double currentPx, ulong oldestTk, double oldestOpenPx)
     {
      if(!m_enabled || !m_plUseInternalSl || m_trades == NULL) return;
      CPyramidModule::EnforceInternalStops(
         m_trade, m_trades.SinkPtr(), m_trades.Magic(),
         isBuy, currentPx, oldestTk, oldestOpenPx,
         m_trades.Add1TicketKeyPub(), m_trades.Add1EntryKeyPub(), m_trades.Add2TicketKeyPub(),
         m_trades.EntryModeStr());
     }

   // Wide Banker Pyramid Additions (Add #1 & Add #2)
   void EvaluateAdds(bool isBuy, double currentPx, double atrVal, double totalAdv,
                     double oldestOpenPx, double oldestSl, bool bankerDone,
                     bool emaConfirmed, double bankerHarvestAtr)
     {
      if(!m_enabled || m_trades == NULL || atrVal <= 0.0) return;
      if(!m_plAllowAdd1 && !m_plAllowAdd2) return;
      if(m_risk != NULL && !m_risk.InTradingWindow()) return;

      // Pyramid wave lock:
      // - When Fib Pyramids is ON: exhaustion is governed by Fib >= 161.8% (not fixed 3.5 ATR Bar-0 EXHAUSTED),
      //   and stale Bar-0 chop/priorChopProbe unlocks once a winning breakout clears Fib 61.8% (+0.40 ATR).
      // - When Fib Pyramids is OFF: legacy chop/EXHAUSTED lock remains intact.
      bool fibPyrMode = (m_pipeline != NULL && m_fibEngine != NULL &&
                         m_pipeline.m_stage8.UseFibPyramids() && m_fibEngine.State().valid);
      bool waveLocked = false;
      if(m_waveInfo != NULL)
        {
         if(fibPyrMode)
           {
            SFibState fp = m_fibEngine.State();
            bool fibExhausted    = (fp.curExtPct >= 1.618);
            bool breakoutCleared = (totalAdv >= 0.40 * atrVal && fp.curExtPct >= 0.618 && fp.curExtPct < 1.618);
            bool chopStillLocked = (m_waveInfo.IsPriorChopProbe() || m_waveInfo.Category() == WAVE_CAT_CHOP) &&
                                   !breakoutCleared;
            waveLocked = (fibExhausted || chopStillLocked);
           }
         else
           {
            waveLocked = (m_waveInfo.IsPriorChopProbe() ||
                          m_waveInfo.Category() == WAVE_CAT_EXHAUSTED ||
                          m_waveInfo.Category() == WAVE_CAT_CHOP);
           }
        }
      if(waveLocked || m_vpEnergyLevel <= 0) return;

      if(m_plVpNoPocAdds && m_vpPocPrice > 0.0)
        {
         double distPocAtr = (isBuy ? (m_vpPocPrice - currentPx) : (currentPx - m_vpPocPrice)) / atrVal;
         if(distPocAtr > 0.0 && distPocAtr < 0.50) return;
        }

      string spWhy = "";
      if(!m_trades.CheckSpreadWithinAtrBudget(atrVal, spWhy)) return;

      int beforeCount = m_trades.OpenCount();
      double add1Vol = m_trades.ComputeAdd1Volume(m_vpEnergyLevel == 1);
      double add2Vol = m_trades.ComputeAdd2Volume(m_vpEnergyLevel == 1);
      double lastEntry = m_trades.LastEntryPrice();

      bool effAllowAdd2 = m_plAllowAdd2;
      if(effAllowAdd2 && m_pipeline != NULL && m_fibEngine != NULL && m_pipeline.m_stage8.UsePyramidExtGuard())
        {
         string fibAddWhy = "";
         if(!m_pipeline.m_stage8.AllowPyramidAdd2(m_fibEngine.State(), isBuy, currentPx, atrVal, fibAddWhy))
            effAllowAdd2 = false;
        }

      // Layer B (Fib Trade): when Fib Pyramids is ON, trigger Add #1 @ 100% & Add #2 @ 127.2%
      // instead of fixed +0.75 / +1.25 ATR (strictly winners-only, same margin/S/R/EMA50 rails).
      if(m_pipeline != NULL && m_fibEngine != NULL && m_pipeline.m_stage8.UseFibPyramids())
        {
         bool add1Fired   = (GlobalVariableGet(m_trades.Add1FiredKeyPub()) >= 0.5);
         bool add2Fired   = (GlobalVariableGet(m_trades.Add2FiredKeyPub()) >= 0.5);
         double add1Px    = GlobalVariableGet(m_trades.Add1EntryKeyPub());
         int fibSlot      = 0;
         double fibIntSl  = 0.0;
         string fibAddTag = "";
         if(m_pipeline.m_stage8.EvaluateFibPyramidTrigger(
               isBuy, currentPx, oldestOpenPx, atrVal, totalAdv,
               add1Fired, add2Fired, add1Px, m_plAllowAdd1, effAllowAdd2,
               m_fibEngine.State(), fibSlot, fibIntSl, fibAddTag))
           {
            CPyramidModule::EvaluatePyramidAdds(
               m_trade, m_trades.SinkPtr(), isBuy, currentPx, atrVal, totalAdv,
               oldestOpenPx, oldestSl, bankerDone, emaConfirmed,
               m_srZones, m_srPyramidRoomAtr, m_srTiers, add1Vol,
               m_trades.Add1TicketKeyPub(), m_trades.Add1EntryKeyPub(), m_trades.Add1FiredKeyPub(),
               m_trades.Add2TicketKeyPub(), m_trades.Add2EntryKeyPub(), m_trades.Add2FiredKeyPub(),
               m_trades.LastEntryPriceKeyPub(), lastEntry,
               m_plAllowAdd1, effAllowAdd2, m_plReqEma55, m_plUseSrGuard, bankerHarvestAtr,
               add2Vol, fibSlot, fibIntSl, fibAddTag);
            m_trades.SetLastEntryPrice(lastEntry);
           }
        }
      else
        {
         CPyramidModule::EvaluatePyramidAdds(
            m_trade, m_trades.SinkPtr(), isBuy, currentPx, atrVal, totalAdv,
            oldestOpenPx, oldestSl, bankerDone, emaConfirmed,
            m_srZones, m_srPyramidRoomAtr, m_srTiers, add1Vol,
            m_trades.Add1TicketKeyPub(), m_trades.Add1EntryKeyPub(), m_trades.Add1FiredKeyPub(),
            m_trades.Add2TicketKeyPub(), m_trades.Add2EntryKeyPub(), m_trades.Add2FiredKeyPub(),
            m_trades.LastEntryPriceKeyPub(), lastEntry,
            m_plAllowAdd1, effAllowAdd2, m_plReqEma55, m_plUseSrGuard, bankerHarvestAtr,
            add2Vol);
         m_trades.SetLastEntryPrice(lastEntry);
        }

      if(m_trades.OpenCount() > beforeCount && m_bus != NULL)
        {
         ENUM_SIGNAL dir = isBuy ? SIGNAL_BUY : SIGNAL_SELL;
         long wid = (m_waveInfo != NULL) ? m_waveInfo.State().waveId : 0;
         m_bus.EmitSimple(EVT_PYRAMID_ADDED, m_id, dir, wid, currentPx, totalAdv / atrVal, "PYR", "pyramid add opened");
        }
     }

   // Bar-close VP LOW LIFO peel (profit-only: never locks in a loss during a VA dip)
   bool MaybePeelOnVpLow(bool isColdStart, bool stage7Enabled, ENUM_VP_ENERGY barVpE)
     {
      if(!m_enabled || isColdStart || !stage7Enabled || m_trades == NULL) return false;
      if(m_trades.OpenCount() <= 1 || barVpE != VP_ENERGY_LOW) return false;
      bool peeled = m_trades.PeelNewestAdd("VP LOW energy peel", true);
      if(peeled && m_bus != NULL)
        {
         long wid = (m_waveInfo != NULL) ? m_waveInfo.State().waveId : 0;
         m_bus.EmitSimple(EVT_PYRAMID_PEELED, m_id, m_trades.BasketDirection(), wid, 0.0, 0.0, "VP_LOW", "VP LOW energy peel");
        }
      return peeled;
     }
  };

#endif
