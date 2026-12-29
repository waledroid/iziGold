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
   string         m_lastPyrSkipKey;
   datetime       m_lastPyrSkipTime;
   string         m_lastBoostSkipKey;
   datetime       m_lastBoostSkipTime;

   void LogPyrSkip(string reason, double totalAdv, double atrVal, string category = "")
     {
      if(atrVal <= 0.0 || totalAdv < 0.25 * atrVal) return;
      long wid = (m_waveInfo != NULL) ? m_waveInfo.State().waveId : 0;
      string cat = (category != "") ? category : reason;
      string key = StringFormat("%I64d|%s", wid, cat);
      datetime now = TimeCurrent();
      if(key == m_lastPyrSkipKey && (now - m_lastPyrSkipTime) < 300) return;
      m_lastPyrSkipKey  = key;
      m_lastPyrSkipTime = now;
      PrintFormat("PyramidManager: Add skipped (%s) | adv=+%.2f ATR | wave #%I64d",
                  reason, totalAdv / atrVal, wid);
     }

   void LogBoostSkip(string reason, string category = "")
     {
      long wid = (m_waveInfo != NULL) ? m_waveInfo.State().waveId : 0;
      string cat = (category != "") ? category : reason;
      string key = StringFormat("%I64d|%s", wid, cat);
      datetime now = TimeCurrent();
      if(key == m_lastBoostSkipKey && (now - m_lastBoostSkipTime) < 300) return;
      m_lastBoostSkipKey  = key;
      m_lastBoostSkipTime = now;
      PrintFormat("PyramidManager: ⚡ Booster skipped (%s) | wave #%I64d", reason, wid);
     }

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
        m_vpEnergyLevel(2),
        m_lastPyrSkipKey(""),
        m_lastPyrSkipTime(0),
        m_lastBoostSkipKey(""),
        m_lastBoostSkipTime(0)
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
                     bool emaConfirmed, double bankerHarvestAtr,
                     bool pendingCounterFlip = false)
     {
      if(!m_enabled || pendingCounterFlip || m_trades == NULL || atrVal <= 0.0) return;
      if(!m_plAllowAdd1 && !m_plAllowAdd2) return;
      if(bankerDone) return;
      if(m_risk != NULL && !m_risk.InTradingWindow()) return;

      bool add1Fired = (GlobalVariableGet(m_trades.Add1FiredKeyPub()) >= 0.5);
      bool add2Fired = (GlobalVariableGet(m_trades.Add2FiredKeyPub()) >= 0.5);
      if(add1Fired && (!m_plAllowAdd2 || add2Fired)) return;

      // Never pile pyramid adds onto a runner that has already locked Breakeven
      // (post-BE momentum additions belong exclusively to EvaluateRunnerBooster with its own tight SL).
      bool beLocked = (GlobalVariableGet(m_trades.BreakevenLockedKeyPub()) >= 0.5);
      if(beLocked)
        {
         LogPyrSkip("BE already locked — no late pyramid", totalAdv, atrVal, "be_locked");
         return;
        }
      // Enforce persisted pyramids=LOCKED from DecisionManager (e.g., ext >= 100% stretch probes / chop probes)
      if(m_trades.IsPyramidLocked())
        {
         LogPyrSkip("pyramids locked on probe/chop entry", totalAdv, atrVal, "pyr_locked");
         return;
        }
      // Belt-and-suspenders cap on Add #1 chase so late adds can never fire at +1.8+ ATR even if BE lock is off
      if(!add1Fired && totalAdv > 1.25 * atrVal)
        {
         LogPyrSkip(StringFormat("Add #1 max chase (+%.2f > 1.25 ATR)", totalAdv / atrVal), totalAdv, atrVal, "add1_chase");
         return;
        }

      // Option 1 (Hybrid-Runner Fib Pyramids):
      // - In Fib pyramid mode: do NOT hard-block Add #1 on prior-3-wave chop (chop3 < 0.25) or
      //   wave travel >= 3.50 ATR (EXHAUSTED); real guards are ADX >= 20, Fib < 127.2%, EMA50, and internal SL.
      //   Keep waveExhausted guard for Add #2 when internal SL ladder is active.
      // - When Fib Pyramids is OFF: legacy chop/EXHAUSTED/VP lock remains intact.
      bool fibPyrMode = (m_pipeline != NULL && m_fibEngine != NULL &&
                         m_pipeline.m_stage8.UseFibPyramids() && m_fibEngine.State().valid);
      bool isDeadChop = (m_waveInfo != NULL &&
                         (m_waveInfo.IsPriorChopProbe() || m_waveInfo.Category() == WAVE_CAT_CHOP));
      if(fibPyrMode)
        {
         bool   isBtc      = (StringFind(_Symbol, "BTC") >= 0);
         double pyrCeilExt = isBtc ? 1.618 : 1.272;
         double extPct     = m_fibEngine.State().curExtPct;
         if(extPct >= pyrCeilExt)
           {
            LogPyrSkip(StringFormat("Fib %.0f%% >= %.1f%% ceiling", extPct * 100.0, pyrCeilExt * 100.0), totalAdv, atrVal, "fib_ceiling");
            return;
           }
         if(m_plUseInternalSl)
           {
            bool waveExhausted = (m_waveInfo != NULL && m_waveInfo.Category() == WAVE_CAT_EXHAUSTED);
            if(add1Fired && waveExhausted)
              {
               LogPyrSkip("wave EXHAUSTED (Add #2)", totalAdv, atrVal);
               return;
              }
            if(m_vpEnergyLevel <= 0)
              {
               LogPyrSkip("VP LOW", totalAdv, atrVal);
               return;
              }
           }
         if(m_risk != NULL)
           {
            double adxNow = m_risk.GetCurrentAdx();
            if(adxNow > 0.0 && adxNow < 20.0)
              {
               LogPyrSkip(StringFormat("ADX %.1f < 20", adxNow), totalAdv, atrVal, "adx_low");
               return;
              }
           }
        }
      else
        {
         if(isDeadChop)
           {
            LogPyrSkip("dead chop (legacy)", totalAdv, atrVal);
            return;
           }
         bool waveLocked = (m_waveInfo != NULL && m_waveInfo.Category() == WAVE_CAT_EXHAUSTED);
         if(waveLocked)
           {
            LogPyrSkip("wave EXHAUSTED (legacy)", totalAdv, atrVal);
            return;
           }
         if(m_vpEnergyLevel <= 0)
           {
            LogPyrSkip("VP LOW (legacy)", totalAdv, atrVal);
            return;
           }
        }

      if(m_plVpNoPocAdds && m_vpPocPrice > 0.0)
        {
         double distPocAtr = (isBuy ? (m_vpPocPrice - currentPx) : (currentPx - m_vpPocPrice)) / atrVal;
         if(distPocAtr > 0.0 && distPocAtr < 0.50)
           {
            LogPyrSkip(StringFormat("POC wall %.2f ATR away", distPocAtr), totalAdv, atrVal, "poc_wall");
            return;
           }
        }

      string spWhy = "";
      if(!m_trades.CheckSpreadWithinAtrBudget(atrVal, spWhy))
        {
         LogPyrSkip((spWhy != "") ? ("spread: " + spWhy) : "spread > ATR budget", totalAdv, atrVal, "spread");
         return;
        }

      if(m_plReqEma55 && !emaConfirmed)
        {
         LogPyrSkip("waiting EMA50 confirmation", totalAdv, atrVal);
         return;
        }

      int beforeCount = m_trades.OpenCount();
      bool halfPyr = (!fibPyrMode && m_vpEnergyLevel == 1);
      double add1Vol = m_trades.ComputeAdd1Volume(halfPyr);
      double add2Vol = m_trades.ComputeAdd2Volume(halfPyr);
      double lastEntry = m_trades.LastEntryPrice();

      bool effAllowAdd2 = m_plAllowAdd2;
      if(effAllowAdd2 && m_pipeline != NULL && m_fibEngine != NULL && m_pipeline.m_stage8.UsePyramidExtGuard())
        {
         string fibAddWhy = "";
         if(!m_pipeline.m_stage8.AllowPyramidAdd2(m_fibEngine.State(), isBuy, currentPx, atrVal, fibAddWhy))
            effAllowAdd2 = false;
        }

      // Layer B (Fib Trade): when Fib Pyramids is ON, trigger Add #1 @ 50-100% & Add #2 @ 61.8-127.2%
      // (strictly winners-only, same margin/S/R/EMA50/internal-SL rails).
      if(m_pipeline != NULL && m_fibEngine != NULL && m_pipeline.m_stage8.UseFibPyramids())
        {
         double add1Px    = GlobalVariableGet(m_trades.Add1EntryKeyPub());
         int fibSlot      = 0;
         double fibIntSl  = 0.0;
         string fibAddTag = "";
         if(m_pipeline.m_stage8.EvaluateFibPyramidTrigger(
               isBuy, currentPx, oldestOpenPx, atrVal, totalAdv,
               add1Fired, add2Fired, add1Px, m_plAllowAdd1, effAllowAdd2,
               m_fibEngine.State(), fibSlot, fibIntSl, fibAddTag, m_plUseInternalSl))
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
         else if((!add1Fired && m_plAllowAdd1) || (add1Fired && !add2Fired && effAllowAdd2))
           {
            LogPyrSkip("waiting Fib step / 161.8% room", totalAdv, atrVal);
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

   // Bar-close VP LOW LIFO peel (disabled in Fib-pyramid Option D mode)
   bool MaybePeelOnVpLow(bool isColdStart, bool stage7Enabled, ENUM_VP_ENERGY barVpE)
     {
      if(!m_enabled || isColdStart || !stage7Enabled || m_trades == NULL) return false;
      if(m_pipeline != NULL && m_pipeline.m_stage8.UseFibPyramids()) return false;
      if(m_trades.OpenCount() <= 1 || barVpE != VP_ENERGY_LOW) return false;
      bool peeled = m_trades.PeelNewestAdd("VP LOW energy peel", true);
      if(peeled && m_bus != NULL)
        {
         long wid = (m_waveInfo != NULL) ? m_waveInfo.State().waveId : 0;
         m_bus.EmitSimple(EVT_PYRAMID_PEELED, m_id, m_trades.BasketDirection(), wid, 0.0, 0.0, "VP_LOW", "VP LOW energy peel");
        }
      return peeled;
     }

   // Closed-bar Runner Momentum Booster (+0.03):
   // Applies to any lone runner after initial pyramids are banked (or past Fib 127.2% e.g. H4 re-entries).
   // Opens +0.03 on closed bar beyond EMA21 + directional candle + rising ADX(14) >= 22.
   // Closes ONLY the booster when a closed bar crosses back against EMA21 (or counter-flip probe parks).
   void EvaluateRunnerBooster(bool isColdStart, bool isBuy, double currentPx, double atrVal,
                              ulong oldestTk, double oldestOpenPx, double oldestSl,
                              int openCount, bool bankerDone, double ema21Val,
                              bool pendingCounterFlip = false)
     {
      if(m_trades == NULL || atrVal <= 0.0 || openCount <= 0 || oldestTk == 0) return;

      ENUM_TIMEFRAMES tf = (m_risk != NULL) ? m_risk.Timeframe() : _Period;
      double c1 = iClose(_Symbol, tf, 1);
      double o1 = iOpen(_Symbol, tf, 1);
      if(c1 <= 0.0 || o1 <= 0.0) return;

      string boostTkKey = m_trades.BoosterTicketKeyPub();
      ulong  boostTk    = (ulong)(long)GlobalVariableGet(boostTkKey);
      ENUM_SIGNAL dir   = isBuy ? SIGNAL_BUY : SIGNAL_SELL;
      long        wid   = (m_waveInfo != NULL) ? m_waveInfo.State().waveId : 0;
      CTradeEventSink *sink = m_trades.SinkPtr();

      // 1. Validate & manage active booster ticket (never close oldestTk itself)
      if(boostTk > 0)
        {
         if(boostTk == oldestTk ||
            !PositionSelectByTicket(boostTk) ||
            PositionGetInteger(POSITION_MAGIC) != m_trades.Magic() ||
            PositionGetString(POSITION_SYMBOL) != _Symbol)
           {
            GlobalVariableSet(boostTkKey, 0.0);
            boostTk = 0;
           }
         else
           {
            bool emaCrossed = (ema21Val > 0.0) && (isBuy ? (c1 <= ema21Val) : (c1 >= ema21Val));
            if(pendingCounterFlip || emaCrossed)
              {
               double bVol = PositionGetDouble(POSITION_VOLUME);
               double bPl  = PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
               string why  = pendingCounterFlip ? "runner booster exit (pending counter-flip)"
                                                : "runner booster exit (EMA21 cross)";
               bool ok = m_trade.PositionClose(boostTk);
               uint rc = m_trade.ResultRetcode();
               if(ok && (rc == TRADE_RETCODE_DONE || rc == TRADE_RETCODE_DONE_PARTIAL))
                 {
                  long dealTk = (long)m_trade.ResultDeal();
                  GlobalVariableSet(boostTkKey, 0.0);
                  GlobalVariablesFlush();
                  PrintFormat("PyramidManager: ⚡ Closed Runner Booster #%I64u (%.2f lots, P/L $%.2f) at %.2f (%s | c1=%.2f ema21=%.2f) — runner #%I64u kept",
                              boostTk, bVol, bPl, currentPx, why, c1, ema21Val, oldestTk);
                  if(sink != NULL)
                     sink.OnTradeEvent("close", isBuy ? "BUY" : "SELL", bVol, currentPx, 0.0,
                                       why, dealTk, bPl, 0.0, false, m_trades.EntryModeStr());
                  if(m_bus != NULL)
                     m_bus.EmitSimple(EVT_PYRAMID_PEELED, m_id, dir, wid, currentPx, bPl, "BOOST_OFF", why);
                 }
               else
                 {
                  PrintFormat("PyramidManager: ⚠️ Runner Booster close failed #%I64u (retcode=%u %s)",
                              boostTk, rc, m_trade.ResultRetcodeDescription());
                 }
              }
            return; // max 1 booster open at a time (and wait for next bar after closing)
           }
        }

      // 2. Open fresh +0.03 booster on lone runner when EMA21 + directional bar + rising ADX >= 22 align
      //    SAFETY GATES (prevents doubling late/unprotected trades):
      //      1) Base runner MUST already be locked at Breakeven or better (beFlag || slAtBe)
      //      2) Base runner MUST be >= +0.75 ATR in profit (never boost a fresh late entry)
      //      3) Never boost into dead chop (priorChopProbe / WAVE_CAT_CHOP)
      //      4) Booster gets its own tight capped hard broker SL (max 1.00 ATR / EMA21-0.35 ATR / oldestSl)
      if(!m_enabled || isColdStart || pendingCounterFlip || openCount != 1) return;
      if(m_risk == NULL) return;
      if(!m_risk.InTradingWindow() || m_risk.KillSwitchTripped() ||
         m_risk.DailyLossBreached() || m_risk.NewsBlackout())
         return;

      bool beFlag = (GlobalVariableGet(m_trades.BreakevenLockedKeyPub()) >= 0.5);
      bool slAtBe = (oldestSl > 0.0) &&
                    (isBuy ? (oldestSl >= oldestOpenPx - 0.05 * atrVal)
                           : (oldestSl <= oldestOpenPx + 0.05 * atrVal));
      if(!beFlag && !slAtBe)
        { LogBoostSkip("waiting BE lock", "wait_be"); return; }

      double totalAdv = isBuy ? (currentPx - oldestOpenPx) : (oldestOpenPx - currentPx);
      if(totalAdv < 0.75 * atrVal)
        { LogBoostSkip(StringFormat("profit +%.2f < 0.75 ATR", totalAdv / atrVal), "low_adv"); return; }

      if(m_waveInfo != NULL && (m_waveInfo.IsPriorChopProbe() || m_waveInfo.Category() == WAVE_CAT_CHOP))
        { LogBoostSkip("CHOP PROBE / chop wave", "chop"); return; }

      bool   isBtcBoost    = (StringFind(_Symbol, "BTC") >= 0);
      double boostFibFloor = isBtcBoost ? 1.618 : 1.272;
      bool fibPastCeil = (m_pipeline != NULL && m_fibEngine != NULL &&
                          m_pipeline.m_stage8.IsEnabled() &&
                          m_fibEngine.State().valid &&
                          m_fibEngine.State().curExtPct >= boostFibFloor);
      if(!bankerDone && !fibPastCeil)
        { LogBoostSkip(StringFormat("waiting banker harvest or Fib >= %.1f%%", boostFibFloor * 100.0), "wait_banker"); return; }

      if(ema21Val <= 0.0) return;
      bool onEma21 = isBuy ? (c1 > ema21Val) : (c1 < ema21Val);
      bool dirBar  = isBuy ? (c1 > o1)       : (c1 < o1);
      if(!onEma21 || !dirBar)
        { LogBoostSkip("waiting EMA21 + directional bar", "ema_dir"); return; }

      double adx1 = 0.0, adx2 = 0.0;
      if(!m_risk.GetAdxPair(adx1, adx2))
        { LogBoostSkip("ADX unavailable", "adx_na"); return; }
      if(adx1 < 22.0 || adx2 <= 0.0 || adx1 <= adx2)
        { LogBoostSkip(StringFormat("ADX %.1f (prev %.1f) not rising >= 22", adx1, adx2), "adx"); return; }

      string spWhy = "";
      if(!m_trades.CheckSpreadWithinAtrBudget(atrVal, spWhy))
        { LogBoostSkip((spWhy != "") ? ("spread: " + spWhy) : "spread > ATR budget", "spread"); return; }

      double boostVol = m_trades.ComputeBoosterVolume();
      if(boostVol <= 0.0) return;

      double askOrBid = isBuy ? SymbolInfoDouble(_Symbol, SYMBOL_ASK) : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      ENUM_ORDER_TYPE oType = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;
      double origVol = boostVol;
      boostVol = CPyramidModule::ClampLotsToFreeMargin(oType, boostVol, (askOrBid > 0.0 ? askOrBid : currentPx), 0.85);
      if(boostVol <= 0.0)
        {
         PrintFormat("PyramidManager: ⚡ Runner Booster (%.2f lots) skipped — insufficient free margin ($%.2f)",
                     origVol, AccountInfoDouble(ACCOUNT_MARGIN_FREE));
         return;
        }

      double refPx   = (askOrBid > 0.0) ? askOrBid : currentPx;
      double maxSlPx = isBuy ? (refPx - 1.00 * atrVal) : (refPx + 1.00 * atrVal);
      double boostSl = maxSlPx;
      if(oldestSl > 0.0)
         boostSl = isBuy ? MathMax(boostSl, oldestSl) : MathMin(boostSl, oldestSl);
      if(ema21Val > 0.0)
        {
         double emaSlPx = isBuy ? (ema21Val - 0.35 * atrVal) : (ema21Val + 0.35 * atrVal);
         boostSl = isBuy ? MathMax(boostSl, emaSlPx) : MathMin(boostSl, emaSlPx);
        }
      double minDist = 0.35 * atrVal;
      if(isBuy && boostSl > refPx - minDist)  boostSl = refPx - minDist;
      if(!isBuy && boostSl < refPx + minDist) boostSl = refPx + minDist;
      double brokerSl = NormalizeDouble(boostSl, _Digits);
      bool addOk = isBuy ? m_trade.Buy(boostVol, _Symbol, 0, brokerSl, 0.0)
                         : m_trade.Sell(boostVol, _Symbol, 0, brokerSl, 0.0);
      if(addOk)
        {
         ulong  newTk  = m_trade.ResultOrder();
         double fillPx = m_trade.ResultPrice();
         if(fillPx <= 0.0) fillPx = (askOrBid > 0.0 ? askOrBid : currentPx);
         GlobalVariableSet(boostTkKey, (double)newTk);
         GlobalVariableSet(m_trades.BankerHarvestedKeyPub(), 1.0);
         GlobalVariablesFlush();
         string addWhy = StringFormat("runner booster (EMA21 + ADX %.1f>%.1f)", adx1, adx2);
         PrintFormat("PyramidManager: ⚡ Opened Runner Booster #%I64u (%.2f lots) at %.2f | SL=%.2f | %s",
                     newTk, boostVol, fillPx, brokerSl, addWhy);
         if(sink != NULL)
            sink.OnTradeEvent("add", isBuy ? "BUY" : "SELL", boostVol, fillPx, brokerSl,
                              addWhy, (long)newTk, 0.0, 0.0, true, m_trades.EntryModeStr());
         if(m_bus != NULL)
            m_bus.EmitSimple(EVT_PYRAMID_ADDED, m_id, dir, wid, fillPx, adx1, "BOOST_ON", addWhy);
        }
     }
  };

#endif
