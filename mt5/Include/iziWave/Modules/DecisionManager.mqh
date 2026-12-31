// DecisionManager.mqh — Plug-and-Play Entry & Wave Decision Subscriber Module.
// Subscribes to CWaveInfoModule (Central Wave Info) via CModuleBus and owns ALL
// entry decision policy in one authoritative place:
//   - Stage 3 Primary Flip Inception Gate (stale-flip guard, BTC dead-chop box,
//     H4 brick wall / extreme HVN >= 2.50x deferral into WAITING_BREAK)
//   - WAITING_BREAK Breakout Monitor & Restart-Safe GV Persistence
//   - Stage 4.1 S/R & VA Clearance, Stage 4.3 S/R Breakout Re-Entry, Stage 4.2 Pullback
//   - Unified Chop-Probe (0.65x + lock adds) & Stage 7 VP Energy Sizing Helper
//   - Emits EVT_DECISION_ENTER / EVT_DECISION_DEFER / EVT_DECISION_BLOCK onto CModuleBus
#ifndef IZIWAVE_MODULE_DECISION_MANAGER_MQH
#define IZIWAVE_MODULE_DECISION_MANAGER_MQH

#include <iziWave/Core/WaveInfoModule.mqh>
#include <iziWave/Modules/FibEngineModule.mqh>
#include <iziWave/TradeManager.mqh>
#include <iziWave/RiskManager.mqh>
#include <iziWave/SrZones.mqh>
#include <iziWave/EntryPipeline/EntryPipeline.mqh>

class CDecisionManager : public IIziModule
  {
private:
   CWaveInfoModule *m_waveMut;       // Non-const handle strictly for SyncWaitOverlay()
   CFibEngineModule *m_fibEngine;
   CTradeManager   *m_trades;
   CRiskManager    *m_risk;
   CSrZoneSet      *m_srZones;
   CEntryPipeline  *m_pipeline;

   double           m_extremeHvnCap;
   double           m_maxChaseAtr;
   double           m_pullbackMaxWaveAtr;
   double           m_maxInceptionStretchAtr;
   double           m_srRoomAtr;
   string           m_srTiers;
   bool             m_srEnforceEntry;
   string           m_activeRegime;

   // Restart-safe WAITING_BREAK state (owned by DecisionManager, synced to WaveInfo overlay)
   long             m_waitWaveId;
   bool             m_waitingBreak;
   double           m_waitBreakLevel;
   string           m_waitReason;

   // Restart-safe stretched-flip deferral state: when a fresh flip is already stretched
   // >= m_maxInceptionStretchAtr from the prior wave's turning point (swingStartPrice),
   // Stage 3 defers the market fill and Stage 4.2 anchors its 2.0 ATR pullback chase cap
   // to the rejected flip entry price (originPrice) instead of swingStartPrice.
   long             m_stretchDeferWaveId;
   long             m_fibProbeWaveId;

   // Deduplicated per-wave Stage 4 re-entry refusal queue (prevents tick-by-tick Telegram spam)
   ENUM_SIGNAL      m_pendReSig;
   string           m_pendReKind;
   long             m_pendReWaveId;
   string           m_pendReReason;
   string           m_lastReRefusalKey;
   string           m_lastPbSkipKey;
   datetime         m_lastPbSkipTime;

   static string NormalizeRefusalCategory(string reason)
     {
      if(StringFind(reason, "Fib shallow pullback") >= 0) return "fib_shallow";
      if(StringFind(reason, "Fib deep pullback") >= 0)    return "fib_deep";
      if(StringFind(reason, "Fib structural breakdown") >= 0) return "fib_broken";
      if(StringFind(reason, "Fib climax") >= 0)           return "fib_climax";
      if(StringFind(reason, "wave travel") >= 0)          return "wave_travel";
      if(StringFind(reason, "wave aged") >= 0)            return "wave_age";
      if(StringFind(reason, "MAE invalidated") >= 0)      return "wave_mae";
      if(StringFind(reason, "BROKEN / stopped") >= 0)     return "wave_broken";
      if(StringFind(reason, "WAITING_BREAK") >= 0)        return "waiting_break";
      if(StringFind(reason, "wall ahead") >= 0)           return "h1_h4_wall";
      if(StringFind(reason, "extreme HVN") >= 0)          return "hvn_shelf";
      return reason;
     }

   void LogPullbackSkip(string reason, long waveId)
     {
      if(reason == "") return;
      string key = StringFormat("%I64d|%s", waveId, NormalizeRefusalCategory(reason));
      datetime now = TimeCurrent();
      if(key == m_lastPbSkipKey && (now - m_lastPbSkipTime) < 300) return;
      m_lastPbSkipKey  = key;
      m_lastPbSkipTime = now;
      PrintFormat("DecisionManager: Pullback re-entry skipped (%s) | wave #%I64d", reason, waveId);
     }

   void RecordReentryRefusal(ENUM_SIGNAL sig, string kind, long waveId, string reason)
     {
      if(sig != SIGNAL_BUY && sig != SIGNAL_SELL) return;
      if(reason == "") return;
      string key = StringFormat("%I64d|%s|%s", waveId, kind, NormalizeRefusalCategory(reason));
      if(key == m_lastReRefusalKey) return;
      m_lastReRefusalKey = key;
      m_pendReSig    = sig;
      m_pendReKind   = kind;
      m_pendReWaveId = waveId;
      m_pendReReason = reason;
     }

   string KeyPrefix() const
     {
      return "XAU_WE_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol + "_";
     }
   string WaveIdKey()           const { return KeyPrefix() + "WID"; }
   string WaitActiveKey()       const { return KeyPrefix() + "WACT"; }
   string WaitLevelKey()        const { return KeyPrefix() + "WLVL"; }
   string StretchDeferWaveKey() const { return KeyPrefix() + "SDWID"; }
   string FibProbeWaveKey()     const { return KeyPrefix() + "FPWID"; }

   void PersistStretchDefer()
     {
      GlobalVariableSet(StretchDeferWaveKey(), (double)m_stretchDeferWaveId);
     }

   void ClearStretchDeferInternal()
     {
      if(m_stretchDeferWaveId != 0)
        {
         m_stretchDeferWaveId = 0;
         PersistStretchDefer();
        }
     }

   void PersistWait()
     {
      GlobalVariableSet(WaitActiveKey(), m_waitingBreak ? 1.0 : 0.0);
      GlobalVariableSet(WaitLevelKey(),  m_waitBreakLevel);
      if(m_waveMut != NULL)
         m_waveMut.SyncWaitOverlay(m_waitingBreak, m_waitBreakLevel, m_waitReason);
     }

   void RestoreWaitIfSameWave(long wid)
     {
      if(wid <= 0) return;
      if((long)GlobalVariableGet(WaveIdKey()) == wid)
        {
         m_waitWaveId     = wid;
         m_waitingBreak   = (GlobalVariableGet(WaitActiveKey()) >= 0.5);
         m_waitBreakLevel = GlobalVariableGet(WaitLevelKey());
         if(m_waveMut != NULL)
            m_waveMut.SyncWaitOverlay(m_waitingBreak, m_waitBreakLevel, m_waitReason);
        }
      if((long)GlobalVariableGet(StretchDeferWaveKey()) == wid)
         m_stretchDeferWaveId = wid;
      if((long)GlobalVariableGet(FibProbeWaveKey()) == wid)
         m_fibProbeWaveId = wid;
     }

   void ClearWaitInternal()
     {
      m_waitingBreak   = false;
      m_waitBreakLevel = 0.0;
      m_waitReason     = "";
      PersistWait();
     }

   // Unified VP Energy + Prior-3-Wave Chop Probe sizing helper (replaces 4 copy-pasted blocks)
   bool EvaluateSizingAndVpGuard(ENUM_SIGNAL sig, double px, double adxNow, bool isReentry,
                                 bool extraProbe, ENUM_VP_ENERGY &outEffVpE,
                                 double &outScale, bool &outAllowPyr, string &outVpWhy)
     {
      outEffVpE   = VP_ENERGY_HIGH;
      outScale    = 1.0;
      outAllowPyr = true;
      outVpWhy    = "";
      if(m_pipeline == NULL) return true;

      double vpScale = 1.0; bool vpAllowPyr = true, vpHardBlock = false;
      ENUM_VP_ENERGY vpE = m_pipeline.m_stage7.EvaluateEnergy(
         sig, px, adxNow, isReentry, vpScale, vpAllowPyr, vpHardBlock, outVpWhy);
      if(vpHardBlock)
         return false;

      bool chopProbe = (m_waveInfo != NULL && (m_waveInfo.IsPriorChopProbe() || m_waveInfo.IsLocalChop()));
      outEffVpE   = chopProbe ? VP_ENERGY_LOW : vpE;
      outAllowPyr = chopProbe ? false : vpAllowPyr;
      outScale    = (chopProbe || extraProbe) ? MathMin(vpScale, 0.65) : vpScale;

      if(!isReentry && m_fibEngine != NULL && m_pipeline.m_stage8.UseFlipRetraceSizing())
        {
         double fibSc = 1.0; bool fibLockPyr = false; string fibTag = "";
         m_pipeline.m_stage8.EvaluateFlipSizing(m_fibEngine.State(), fibSc, fibLockPyr, fibTag);
         if(fibSc < outScale) outScale = fibSc;
         if(fibLockPyr)       outAllowPyr = false;
         if(fibTag != "")
            PrintFormat("DecisionManager: 📐 [Stage8Fib] %s -> scale=%.2fx, pyr=%s",
                        fibTag, outScale, (outAllowPyr ? "ON" : "LOCKED"));
        }

      // Layer B (Fib Trade): distinct 3-regime entry sizing & no-chase policy
      if(m_fibEngine != NULL && m_pipeline.m_stage8.UseFibTrade())
        {
         double ftSc = 1.0; bool ftLockPyr = false; string ftWhy = "";
         if(!m_pipeline.m_stage8.EvaluateFibTradeRegimeEntry(m_activeRegime, m_fibEngine.State(), ftSc, ftLockPyr, ftWhy))
           {
            outVpWhy = ftWhy;
            return false;
           }
         if(ftSc < outScale) outScale = ftSc;
         if(ftLockPyr)       outAllowPyr = false;
        }

      return true;
     }

   // Computes regime-aware Fib Stop-Loss when Fib Trade SL is ON; otherwise returns baseSl unchanged.
   double ResolveEntryStop(ENUM_SIGNAL sig, double entryPx, double baseSl, double atrVal) const
     {
      if(m_pipeline == NULL || m_fibEngine == NULL || !m_pipeline.m_stage8.UseFibSl())
         return baseSl;
      string slTag = "";
      double fibSl = m_pipeline.m_stage8.ComputeFibStopLoss(
         (sig == SIGNAL_BUY), entryPx, baseSl, atrVal, m_activeRegime, m_fibEngine.State(), slTag);
      if(slTag != "")
         PrintFormat("DecisionManager: 🛡️ [FibTrade SL] %s (base=%.2f)", slTag, baseSl);
      return fibSl;
     }

public:
   CDecisionManager()
      : IIziModule("decision_manager", true),
        m_waveMut(NULL),
        m_fibEngine(NULL),
        m_trades(NULL),
        m_risk(NULL),
        m_srZones(NULL),
        m_pipeline(NULL),
        m_extremeHvnCap(2.50),
        m_maxChaseAtr(2.00),
        m_pullbackMaxWaveAtr(2.00),
        m_maxInceptionStretchAtr(3.20),
        m_srRoomAtr(0.30),
        m_srTiers("H4,H1"),
        m_srEnforceEntry(true),
        m_activeRegime("hybrid_runner"),
        m_waitWaveId(0),
        m_waitingBreak(false),
        m_waitBreakLevel(0.0),
        m_waitReason(""),
        m_stretchDeferWaveId(0),
        m_fibProbeWaveId(0),
        m_pendReSig(SIGNAL_NONE),
        m_pendReKind(""),
        m_lastPbSkipKey(""),
        m_lastPbSkipTime(0),
        m_pendReWaveId(0),
        m_pendReReason(""),
        m_lastReRefusalKey("")
     {}

   void Configure(CWaveInfoModule *waveMut, CTradeManager *trades, CRiskManager *risk,
                  CSrZoneSet *srZones, CEntryPipeline *pipeline,
                  double extremeHvnCap = 2.50, double maxChaseAtr = 2.00,
                  double srRoomAtr = 0.30, string srTiers = "H4,H1", bool srEnforceEntry = true,
                  CFibEngineModule *fibEngine = NULL)
     {
      m_waveMut        = waveMut;
      m_fibEngine      = fibEngine;
      m_trades         = trades;
      m_risk           = risk;
      m_srZones        = srZones;
      m_pipeline       = pipeline;
      m_extremeHvnCap  = (extremeHvnCap >= 1.80) ? extremeHvnCap : 2.50;
      m_maxChaseAtr    = (maxChaseAtr > 0.0)     ? maxChaseAtr   : 2.00;
      m_srRoomAtr      = (srRoomAtr > 0.0)       ? srRoomAtr     : 0.30;
      m_srTiers        = srTiers;
      m_srEnforceEntry = srEnforceEntry;
     }

   bool   IsWaitingBreak() const        { return m_waitingBreak; }
   double WaitBreakLevel() const        { return m_waitBreakLevel; }
   string WaitReason() const            { return m_waitReason; }
   void   SetActiveRegime(string reg)   { if(reg != "") m_activeRegime = reg; }

   bool ConsumeReentryRefusal(ENUM_SIGNAL &outSig, string &outKind, long &outWaveId, string &outReason)
     {
      if(m_pendReSig == SIGNAL_NONE || m_pendReReason == "") return false;
      outSig    = m_pendReSig;
      outKind   = m_pendReKind;
      outWaveId = m_pendReWaveId;
      outReason = m_pendReReason;
      m_pendReSig    = SIGNAL_NONE;
      m_pendReKind   = "";
      m_pendReWaveId = 0;
      m_pendReReason = "";
      return true;
     }
   void   ClearWait()                   { ClearWaitInternal(); }
   bool   IsStretchDeferred(long wid) const { return (wid > 0 && m_stretchDeferWaveId == wid); }
   double MaxInceptionStretchAtr() const    { return m_maxInceptionStretchAtr; }

   // Subscribed automatically to Central Wave Info refreshes via CModuleBus
   virtual void OnWaveUpdate(const SWaveState &wave, bool isNewBar) override
     {
      if(!m_enabled) return;
      if(wave.waveId <= 0)
        {
         if(m_waitingBreak) ClearWaitInternal();
         ClearStretchDeferInternal();
         return;
        }
      // On first wave update after restart, restore persisted WAITING_BREAK / stretch defer if same wave
      if(m_waitWaveId == 0)
         RestoreWaitIfSameWave(wave.waveId);

      // New wave clears any stale wait or stretch-defer from prior wave
      if(m_waitWaveId != 0 && wave.waveId != m_waitWaveId)
        {
         m_waitWaveId = wave.waveId;
         if(m_waitingBreak) ClearWaitInternal();
         if(m_stretchDeferWaveId != wave.waveId) ClearStretchDeferInternal();
        }

      // Open position, stop-out, or MAE invalidation clears stretch-defer on this wave
      if(m_stretchDeferWaveId > 0 && m_stretchDeferWaveId == wave.waveId)
        {
         if(wave.phase == WAVE_PHASE_EXPANSION || wave.stoppedOnWave || wave.maeInvalidated)
            ClearStretchDeferInternal();
        }

      // Open position, stop-out, MAE invalidation, or Fib structural break clears active WAITING_BREAK
      if(m_waitingBreak)
        {
         double maxMae = (m_waveInfo != NULL) ? m_waveInfo.MaxWaveMaeAtr() : 1.75;
         if(wave.phase == WAVE_PHASE_EXPANSION || wave.stoppedOnWave || wave.maeInvalidated)
           {
            ClearWaitInternal();
            return;
           }
         bool fibWaitMode = (m_pipeline != NULL && m_fibEngine != NULL &&
                             m_pipeline.m_stage8.IsEnabled() && m_fibEngine.State().valid);
         if(fibWaitMode)
           {
            SFibState fw = m_fibEngine.State();
            if(fw.structureBroken)
              {
               PrintFormat("DecisionManager: 🛑 WAITING_BREAK invalidated on wave #%I64d — Fib structure broken (>78.6%%)",
                           wave.waveId);
               ClearWaitInternal();
               return;
              }
            bool isBtcWait = (StringFind(_Symbol, "BTC") >= 0);
            double waitMaxFibExt = isBtcWait ? 1.618 : 1.50;
            if(fw.curExtPct >= waitMaxFibExt)
              {
               PrintFormat("DecisionManager: 🛑 WAITING_BREAK expired on wave #%I64d — Fib %.0f%% >= %.1f%% ran without trigger",
                           wave.waveId, fw.curExtPct * 100.0, waitMaxFibExt * 100.0);
               ClearWaitInternal();
               return;
              }
           }
         else if(wave.currentAdvAtr > m_maxChaseAtr || wave.currentAdvAtr < -maxMae)
           {
            PrintFormat("DecisionManager: 🛑 WAITING_BREAK expired on wave #%I64d (adv=%.2f ATR, bounds=[-%.2f, +%.2f])",
                        wave.waveId, wave.currentAdvAtr, maxMae, m_maxChaseAtr);
            ClearWaitInternal();
            return;
           }
         if(m_waveMut != NULL)
            m_waveMut.SyncWaitOverlay(m_waitingBreak, m_waitBreakLevel, m_waitReason);
        }
     }

   // Subscribed to sibling module events (trade opens, stop-outs, wave births, exit wall rearms)
   virtual void OnEvent(const SModuleEvent &evt) override
     {
      if(!m_enabled) return;
      if(evt.type == EVT_WAVE_BORN)
        {
         m_waitWaveId = evt.waveId;
         m_lastReRefusalKey = "";
         if(m_waitingBreak) ClearWaitInternal();
         if(m_stretchDeferWaveId != evt.waveId) ClearStretchDeferInternal();
        }
      else if(evt.type == EVT_TRADE_OPENED || evt.type == EVT_TRADE_SL_HIT || evt.type == EVT_WAVE_INVALIDATED)
        {
         if(evt.waveId <= 0 || m_waitWaveId <= 0 || evt.waveId == m_waitWaveId)
           {
            if(m_waitingBreak) ClearWaitInternal();
            ClearStretchDeferInternal();
           }
        }
      else if(evt.type == EVT_FIB_STRUCTURE_BROKEN)
        {
         if(m_pipeline != NULL && m_pipeline.m_stage8.IsEnabled() &&
            (evt.waveId <= 0 || m_waitWaveId <= 0 || evt.waveId == m_waitWaveId))
           {
            if(m_waitingBreak) ClearWaitInternal();
            ClearStretchDeferInternal();
           }
        }
      else if(evt.type == EVT_REGIME_CHANGED && evt.tag != "")
        {
         m_activeRegime = evt.tag;
        }
     }

   // Evaluates a fresh Stage 3 Primary Flip against Wave Info + Fib facts
   bool EvaluateInceptionEntry(ENUM_SIGNAL sig, double entryPx, double atrVal,
                               bool enforceH4Wall, bool enforceExtremeHvn,
                               bool enforceStretchDefer, bool &outStretchProbe, string &outWhy)
     {
      outStretchProbe = false;
      outWhy = "";
      if(!m_enabled || m_waveInfo == NULL) return true;
      if(sig != SIGNAL_BUY && sig != SIGNAL_SELL) return false;
      SWaveState w = m_waveInfo.State();

      if(w.stoppedOnWave)
        {
         outWhy = "wave already stopped out";
         return false;
        }
      if(w.maeInvalidated)
        {
         outWhy = StringFormat("wave MAE invalidated (%.2f ATR >= %.2f ATR)",
                               w.waveMaeAtr, m_waveInfo.MaxWaveMaeAtr());
         return false;
        }
      if(w.localChopActive)
        {
         double breakLvl = (sig == SIGNAL_BUY) ? w.localChopBoxHigh : w.localChopBoxLow;
         bool alreadyBroke = (breakLvl > 0.0) &&
                             ((sig == SIGNAL_BUY) ? (entryPx > breakLvl) : (entryPx < breakLvl));
         if(!alreadyBroke)
           {
            if(breakLvl <= 0.0)
              {
               double buf = (atrVal > 0.0) ? (0.30 * atrVal) : (10.0 * _Point);
               breakLvl = (sig == SIGNAL_BUY) ? (entryPx + buf) : (entryPx - buf);
              }
            m_waitWaveId     = w.waveId;
            m_waitingBreak   = true;
            m_waitBreakLevel = breakLvl;
            m_waitReason     = "LOCAL_CHOP";
            PersistWait();
            if(m_waveMut != NULL)
               m_waveMut.SyncWaitOverlay(m_waitingBreak, m_waitBreakLevel, m_waitReason);
            outWhy = StringFormat("Local 16-bar chop box (ER16=%.2f < %.2f, ADX=%.1f < %.0f) — WAITING_BREAK %s %.2f",
                                  w.localChopRatio, m_waveInfo.LocalChopEffThresh(),
                                  w.adxVal, m_waveInfo.LocalChopAdxMax(),
                                  (sig == SIGNAL_BUY ? ">" : "<"), breakLvl);
            if(m_bus != NULL)
               m_bus.EmitSimple(EVT_DECISION_DEFER, m_id, sig, w.waveId, entryPx, breakLvl, "LOCAL_CHOP", outWhy);
            return false;
           }
        }
      if(w.priorChopDead)
        {
         double breakLvl = (sig == SIGNAL_BUY) ? w.priorChopBoxHigh : w.priorChopBoxLow;
         bool alreadyBroke = (breakLvl > 0.0) &&
                             ((sig == SIGNAL_BUY) ? (entryPx > breakLvl) : (entryPx < breakLvl));
         if(!alreadyBroke)
           {
            if(breakLvl <= 0.0)
              {
               double buf = (atrVal > 0.0) ? (0.30 * atrVal) : (10.0 * _Point);
               breakLvl = (sig == SIGNAL_BUY) ? (entryPx + buf) : (entryPx - buf);
              }
            m_waitWaveId     = w.waveId;
            m_waitingBreak   = true;
            m_waitBreakLevel = breakLvl;
            m_waitReason     = "CHOP_BOX";
            PersistWait();
            if(m_waveMut != NULL)
               m_waveMut.SyncWaitOverlay(m_waitingBreak, m_waitBreakLevel, m_waitReason);
            outWhy = StringFormat("BTC dead 3-wave chop box (chopRatio=%.2f < %.2f) — WAITING_BREAK %s %.2f",
                                  w.priorChopRatio, m_waveInfo.BtcDeadChopThresh(),
                                  (sig == SIGNAL_BUY ? ">" : "<"), breakLvl);
            if(m_bus != NULL)
               m_bus.EmitSimple(EVT_DECISION_DEFER, m_id, sig, w.waveId, entryPx, breakLvl, "CHOP_BOX", outWhy);
            return false;
           }
        }
      if(w.barsAlive > 2)
        {
         outWhy = StringFormat("stale wave flip (%d bars old) — requires Pullback confirmation", w.barsAlive);
         return false;
        }
      bool isBtc = (StringFind(_Symbol, "BTC") >= 0);
      // BTC soft chop band (0.08 <= chopRatio < 0.15): enter immediately as 0.65x probe instead of hard block
      if(isBtc && w.priorChopRatio >= 0.08 && w.priorChopRatio < 0.15)
        {
         outStretchProbe = true;
         PrintFormat("DecisionManager: 🌊 BTC soft chop band (chopRatio=%.2f in 0.08-0.15) -> 0.65x PROBE first",
                     w.priorChopRatio);
        }
      if(enforceStretchDefer)
        {
         // Defer oversized single flip candles (>= 2.00 ATR Gold / >= 2.50 ATR BTC) to pullback
         // instead of chasing the extreme or permanently killing the wave via MAE invalidation.
         double bigFlipAtr = isBtc ? 2.50 : 2.00;
         double flipRngAtr = 0.0;
         if(atrVal > 0.0)
           {
            ENUM_TIMEFRAMES dTf = (m_risk != NULL) ? m_risk.Timeframe() : _Period;
            int wShift = (w.waveId > 0) ? iBarShift(_Symbol, dTf, (datetime)w.waveId, false) : 1;
            if(wShift >= 1)
              {
               double fh = iHigh(_Symbol, dTf, wShift);
               double fl = iLow(_Symbol, dTf, wShift);
               if(fh > fl && fl > 0.0)
                  flipRngAtr = (fh - fl) / atrVal;
              }
           }
         if(flipRngAtr >= bigFlipAtr)
           {
            m_stretchDeferWaveId = w.waveId;
            PersistStretchDefer();
            outWhy = StringFormat("Wave INCEPTION deferred — big flip candle (%.2f ATR >= %.2f ATR) — waiting pullback",
                                  flipRngAtr, bigFlipAtr);
            if(m_bus != NULL)
               m_bus.EmitSimple(EVT_DECISION_DEFER, m_id, sig, w.waveId, entryPx, flipRngAtr, "BIG_FLIP_BAR", outWhy);
            return false;
           }

         bool fibStretchMode = (m_pipeline != NULL && m_fibEngine != NULL &&
                                m_pipeline.m_stage8.IsEnabled() && m_fibEngine.State().valid);
         if(fibStretchMode)
           {
            double extPct = m_fibEngine.State().curExtPct;
            if(isBtc)
              {
               // BTC Fib-first: only defer true climax flips (>= 161.8% Fib).
               // Extended flips (100%-161.8% Fib OR >= 3.20 ATR travel) enter immediately as 0.65x probe.
               if(extPct >= 1.618)
                 {
                  m_stretchDeferWaveId = w.waveId;
                  PersistStretchDefer();
                  outWhy = StringFormat("Wave INCEPTION deferred — BTC climax flip (Fib %.0f%% >= 161.8%%) — waiting pullback",
                                        extPct * 100.0);
                  if(m_bus != NULL)
                     m_bus.EmitSimple(EVT_DECISION_DEFER, m_id, sig, w.waveId, entryPx, extPct, "STRETCH_FIB", outWhy);
                  return false;
                 }
               else if(extPct >= 1.00 || w.waveTotalTravelAtr >= m_maxInceptionStretchAtr)
                 {
                  outStretchProbe = true;
                  PrintFormat("DecisionManager: 📐 [BTC Fib-first] Extended flip (Fib %.0f%%, travel=%.2f ATR) -> 0.65x PROBE first",
                              extPct * 100.0, w.waveTotalTravelAtr);
                 }
              }
            else
              {
               // Gold Fib-first: hard-defer only on exhausted Fib (>= 127.2%) or extreme travel (>= 4.50 ATR).
               // Extended flips (100%-127.2% Fib OR >= 3.20 ATR travel while Fib < 127.2%) enter as 0.65x probe.
               double goldHardDeferAtr = MathMax(m_maxInceptionStretchAtr, 4.50);
               if(extPct >= 1.272 || w.waveTotalTravelAtr >= goldHardDeferAtr)
                 {
                  m_stretchDeferWaveId = w.waveId;
                  PersistStretchDefer();
                  outWhy = StringFormat("Wave INCEPTION deferred — late/exhausted flip (Fib %.0f%%, travel=%.2f ATR >= %.2f ATR) — waiting pullback",
                                        extPct * 100.0, w.waveTotalTravelAtr, goldHardDeferAtr);
                  if(m_bus != NULL)
                     m_bus.EmitSimple(EVT_DECISION_DEFER, m_id, sig, w.waveId, entryPx, extPct, "STRETCH_FIB", outWhy);
                  return false;
                 }
               else if(extPct >= 1.00 || w.waveTotalTravelAtr >= m_maxInceptionStretchAtr)
                 {
                  outStretchProbe = true;
                  PrintFormat("DecisionManager: 📐 [Gold Fib-first] Extended flip (Fib %.0f%%, travel=%.2f ATR) -> 0.65x PROBE first",
                              extPct * 100.0, w.waveTotalTravelAtr);
                 }
              }
           }
         else
           {
            // Fib Filter OFF: ATR fallback (2.50-3.50 ATR -> 0.65x probe, >= 3.50 ATR -> defer to pullback)
            double deferAtr = MathMax(m_maxInceptionStretchAtr, 3.50);
            if(w.waveTotalTravelAtr >= deferAtr && w.waveTotalTravelAtr >= m_maxInceptionStretchAtr)
              {
               m_stretchDeferWaveId = w.waveId;
               PersistStretchDefer();
               outWhy = StringFormat("Wave INCEPTION deferred — stretched %.2f ATR >= %.2f ATR from swing %.2f (waiting Stage 4.2 pullback, max +%.2f ATR from %.2f)",
                                     w.waveTotalTravelAtr, deferAtr, w.swingStartPrice,
                                     m_pullbackMaxWaveAtr, w.originPrice);
               if(m_bus != NULL)
                  m_bus.EmitSimple(EVT_DECISION_DEFER, m_id, sig, w.waveId, entryPx, w.waveTotalTravelAtr, "STRETCH", outWhy);
               return false;
              }
            else if(w.waveTotalTravelAtr >= 2.50)
              {
               outStretchProbe = true;
               PrintFormat("DecisionManager: 🌊 Stretched flip (%.2f ATR in 2.50-%.2f ATR) -> 0.65x PROBE first",
                           w.waveTotalTravelAtr, deferAtr);
              }
           }
        }
      if(enforceH4Wall && w.h4WallAhead)
        {
         double breakLvl = w.h4FarEdge;
         if(breakLvl <= 0.0) breakLvl = w.peakPrice;
         if(sig == SIGNAL_BUY  && w.peakPrice > breakLvl) breakLvl = w.peakPrice;
         if(sig == SIGNAL_SELL && w.peakPrice > 0.0 && w.peakPrice < breakLvl) breakLvl = w.peakPrice;

         string wallTier  = (w.srNearestTier == "H1") ? "H1" : "H4";
         m_waitWaveId     = w.waveId;
         m_waitingBreak   = true;
         m_waitBreakLevel = breakLvl;
         m_waitReason     = wallTier;
         PersistWait();
         if(m_waveMut != NULL)
            m_waveMut.SyncWaitOverlay(m_waitingBreak, m_waitBreakLevel, m_waitReason);
         outWhy = StringFormat("Wave INCEPTION deferred — opposing %s wall (break %s %.2f)",
                               wallTier, (sig == SIGNAL_BUY ? ">" : "<"), breakLvl);
         if(m_bus != NULL)
            m_bus.EmitSimple(EVT_DECISION_DEFER, m_id, sig, w.waveId, entryPx, breakLvl, wallTier, outWhy);
         return false;
        }
      if(enforceExtremeHvn && w.vpDensity >= m_extremeHvnCap)
        {
         double buf = (atrVal > 0.0) ? (0.20 * atrVal) : (10.0 * _Point);
         double breakLvl = (sig == SIGNAL_BUY)
                           ? (MathMax(entryPx, w.peakPrice) + buf)
                           : (MathMin(entryPx, (w.peakPrice > 0.0 ? w.peakPrice : entryPx)) - buf);
         m_waitWaveId     = w.waveId;
         m_waitingBreak   = true;
         m_waitBreakLevel = breakLvl;
         m_waitReason     = "HVN";
         PersistWait();
         if(m_waveMut != NULL)
            m_waveMut.SyncWaitOverlay(m_waitingBreak, m_waitBreakLevel, m_waitReason);
         outWhy = StringFormat("Wave INCEPTION deferred — extreme HVN shelf (%.2fx >= %.2fx, break %s %.2f)",
                               w.vpDensity, m_extremeHvnCap,
                               (sig == SIGNAL_BUY ? ">" : "<"), breakLvl);
         if(m_bus != NULL)
            m_bus.EmitSimple(EVT_DECISION_DEFER, m_id, sig, w.waveId, entryPx, breakLvl, "HVN", outWhy);
         return false;
        }

      ClearWaitInternal();
      return true;
     }

   // Checks whether a deferred WAITING_BREAK wave has genuinely cleared waitBreakLevel
   ENUM_SIGNAL CheckWaitingBreakout(double livePx, double atrVal, string &outReason)
     {
      outReason = "";
      if(!m_enabled || !m_waitingBreak || m_waveInfo == NULL) return SIGNAL_NONE;
      SWaveState w = m_waveInfo.State();
      if(w.waveId <= 0 || w.stoppedOnWave) return SIGNAL_NONE;
      if(w.maeInvalidated)
        {
         PrintFormat("DecisionManager: 🛑 WAITING_BREAK invalidated on wave #%I64d — bar-scanned MAE %.2f ATR >= %.2f ATR",
                     w.waveId, w.waveMaeAtr, m_waveInfo.MaxWaveMaeAtr());
         ClearWaitInternal();
         return SIGNAL_NONE;
        }
      if(w.dir != SIGNAL_BUY && w.dir != SIGNAL_SELL) return SIGNAL_NONE;
      if(livePx <= 0.0 || atrVal <= 0.0) return SIGNAL_NONE;

      bool fibChkMode = (m_pipeline != NULL && m_fibEngine != NULL &&
                         m_pipeline.m_stage8.IsEnabled() && m_fibEngine.State().valid);
      if(fibChkMode)
        {
         SFibState fc = m_fibEngine.State();
         if(fc.structureBroken)
           {
            PrintFormat("DecisionManager: 🛑 WAITING_BREAK invalidated on wave #%I64d — Fib structure broken (>78.6%%)",
                        w.waveId);
            ClearWaitInternal();
            return SIGNAL_NONE;
           }
         bool isBtcWait = (StringFind(_Symbol, "BTC") >= 0);
         double waitMaxFibExt = isBtcWait ? 1.618 : 1.50;
         double waitMaxTravelAtr = isBtcWait ? 6.00 : 4.50;
         if(fc.curExtPct >= waitMaxFibExt || w.waveTotalTravelAtr >= waitMaxTravelAtr)
           {
            PrintFormat("DecisionManager: 🛑 WAITING_BREAK expired on wave #%I64d — exhausted (Fib %.0f%% >= %.1f%% or travel=%.2f ATR >= %.2f ATR)",
                        w.waveId, fc.curExtPct * 100.0, waitMaxFibExt * 100.0, w.waveTotalTravelAtr, waitMaxTravelAtr);
            ClearWaitInternal();
            return SIGNAL_NONE;
           }
        }
      else if(w.currentAdvAtr > m_maxChaseAtr)
        {
         PrintFormat("DecisionManager: 🛑 WAITING_BREAK expired on wave #%I64d — chased +%.2f ATR > %.2f ATR max",
                     w.waveId, w.currentAdvAtr, m_maxChaseAtr);
         ClearWaitInternal();
         return SIGNAL_NONE;
        }

      bool clearedLevel = (m_waitBreakLevel <= 0.0) ||
                          ((w.dir == SIGNAL_BUY) ? (livePx > m_waitBreakLevel)
                                                 : (livePx < m_waitBreakLevel));
      if(!clearedLevel) return SIGNAL_NONE;
      if(w.h4WallAhead) return SIGNAL_NONE;

      string via = (m_waitReason != "") ? m_waitReason : "wall";
      outReason = StringFormat("Wave WAITING_BREAK cleared (%s @ %.2f)", via, m_waitBreakLevel);
      ClearWaitInternal();
      return w.dir;
     }

   // Gate for Stage 4.2 Same-Wave Pullback Re-Entry
   bool AllowPullbackReentry(bool enforceH4Wall, bool enforceExtremeHvn, string &outWhy) const
     {
      outWhy = "";
      if(!m_enabled || m_waveInfo == NULL) return true;
      SWaveState w = m_waveInfo.State();
      if(w.stoppedOnWave || w.maeInvalidated || w.phase == WAVE_PHASE_BROKEN)
        {
         outWhy = w.maeInvalidated
                  ? StringFormat("wave MAE invalidated (%.2f ATR >= %.2f ATR)", w.waveMaeAtr, m_waveInfo.MaxWaveMaeAtr())
                  : "wave BROKEN / stopped out";
         return false;
        }
      bool isBtc = (StringFind(_Symbol, "BTC") >= 0);
      if(m_waveInfo.IsLocalChopPullbackBlocked(isBtc))
        {
         outWhy = StringFormat("local chop gate (ER16=%.2f < %.2f, ADX=%.1f < %.0f)",
                               w.localChopRatio, m_waveInfo.LocalChopEffThresh(),
                               w.adxVal, m_waveInfo.LocalChopPullbackAdxMax(isBtc));
         return false;
        }
      bool fibGoldenMode = (m_pipeline != NULL && m_fibEngine != NULL && m_pipeline.m_stage8.UsePullbackGolden());
      bool isStretchDeferred = (m_stretchDeferWaveId > 0 && w.waveId == m_stretchDeferWaveId);
      // Exempt a stretch/climax-deferred wave (no entry taken yet) so its promised
      // Golden Pocket pullback probe can actually fire without deadlocking.
      double maxPullbackTravelAtr = isBtc ? 7.50 : 5.00;
      if(fibGoldenMode && !isStretchDeferred && w.wavePeakTravelAtr >= maxPullbackTravelAtr)
        {
         outWhy = StringFormat("wave travel %.2f ATR >= %.2f ATR cap — no late pullback", w.wavePeakTravelAtr, maxPullbackTravelAtr);
         return false;
        }
      if(isStretchDeferred)
        {
         // Require at least one closed bar after the deferred flip bar so Stage 4.2
         // never immediately enters on the exact bar Stage 3 just deferred.
         if(w.barsAlive < 1)
           {
            outWhy = "waiting next closed bar after stretched flip defer";
            return false;
           }
         // In fixed-ATR mode anchor the 2.0 ATR max-chase cap to originPrice;
         // in Fib mode EvaluatePullbackGoldenZone enforces 30%-61.8% & <1.618x climax.
         if(!fibGoldenMode && (w.peakAdvAtr > m_pullbackMaxWaveAtr || w.currentAdvAtr > m_pullbackMaxWaveAtr))
           {
            outWhy = StringFormat("stretched wave exceeded %.2f ATR past rejected flip %.2f (peak=+%.2f ATR, now=+%.2f ATR)",
                                  m_pullbackMaxWaveAtr, w.originPrice, w.peakAdvAtr, w.currentAdvAtr);
            return false;
           }
        }
      else if(!fibGoldenMode && (w.wavePeakTravelAtr > m_pullbackMaxWaveAtr || w.waveTotalTravelAtr > m_pullbackMaxWaveAtr))
        {
         outWhy = StringFormat("wave exceeded %.2f ATR since start (peak=%.2f ATR, now=%.2f ATR)",
                               m_pullbackMaxWaveAtr, w.wavePeakTravelAtr, w.waveTotalTravelAtr);
         return false;
        }
      int maxPullbackBars = fibGoldenMode ? (isBtc ? 36 : 24) : 18;
      if(w.barsAlive > maxPullbackBars)
        {
         outWhy = StringFormat("wave aged (bars=%d > %d)", w.barsAlive, maxPullbackBars);
         return false;
        }
      if(m_waitingBreak || w.phase == WAVE_PHASE_WAITING_BREAK)
        {
         outWhy = StringFormat("wave WAITING_BREAK (%s @ %.2f)",
                               (m_waitReason != "" ? m_waitReason : "wall/HVN"), m_waitBreakLevel);
         return false;
        }
      if(enforceH4Wall && w.h4WallAhead)
        {
         string blkTier = (w.srNearestTier == "H1") ? "H1" : "H4";
         outWhy = "opposing " + blkTier + " wall ahead";
         return false;
        }
      if(enforceExtremeHvn && w.vpDensity >= m_extremeHvnCap)
        {
         outWhy = StringFormat("extreme HVN shelf (%.2fx)", w.vpDensity);
         return false;
        }
      if(m_pipeline != NULL && m_fibEngine != NULL && m_pipeline.m_stage8.UsePullbackGolden())
        {
         string fibWhy = "";
         if(!m_pipeline.m_stage8.EvaluatePullbackGoldenZone(m_fibEngine.State(), fibWhy, isStretchDeferred))
           {
            outWhy = fibWhy;
            return false;
           }
        }
      return true;
     }

   // Single unified entry execution rail shared by BOTH Wave Flip & Wave Continuation paths:
   //   EvaluateSizingAndVpGuard -> Refusal/Block telemetry -> ResolveEntryStop (Fib SL)
   //   -> OnSignal -> SetActiveWave -> EVT_DECISION_ENTER
   bool ExecuteManagedEntry(CStrategy *active, ENUM_SIGNAL sig, double entryPx, double baseSl,
                            double atrVal, bool isReentry, bool forceProbe, bool forceLockPyr,
                            bool useFixedLots, double fixedLots, int entryMode,
                            double riskMult, double lotsOverride,
                            string entryReason, string busTag, string refusalKind,
                            string &outRefusal, double &outEffScale, ENUM_VP_ENERGY &outVpE,
                            bool &outAllowPyr, string &outVpWhy)
     {
      outRefusal  = "";
      outEffScale = 1.0;
      outVpE      = VP_ENERGY_HIGH;
      outAllowPyr = true;
      outVpWhy    = "";
      double adxNow = (m_risk != NULL) ? m_risk.GetCurrentAdx() : 0.0;

      if(!EvaluateSizingAndVpGuard(sig, entryPx, adxNow, isReentry, forceProbe, outVpE, outEffScale, outAllowPyr, outVpWhy))
        {
         outRefusal = outVpWhy;
         string blkMsg = "Stage 7 VP (" + outVpWhy + ")";
         if(refusalKind != "")
            RecordReentryRefusal(sig, refusalKind, active.WaveId(), blkMsg);
         PrintFormat("iziWave: 🚫 [%s] %s hard-blocked by Stage 7 VP: %s", busTag, SignalToString(sig), outVpWhy);
         if(m_bus != NULL)
            m_bus.EmitSimple(EVT_DECISION_BLOCK, m_id, sig, active.WaveId(), entryPx, 0.0, "VP", blkMsg);
         return false;
        }
      if(forceLockPyr)
        {
         outEffScale = MathMin(outEffScale, 0.65);
         outAllowPyr = false;
        }
      double effSl = ResolveEntryStop(sig, entryPx, baseSl, atrVal);
      if(!m_trades.OnSignal(sig, atrVal, effSl, useFixedLots, fixedLots,
                            false, entryMode, riskMult, lotsOverride, entryReason, true, outEffScale))
         return false;

      m_trades.SetActiveWave(active.WaveId());
      m_trades.SetPyramidLocked(!outAllowPyr);
      if(m_bus != NULL)
         m_bus.EmitSimple(EVT_DECISION_ENTER, m_id, sig, active.WaveId(), entryPx, outEffScale, busTag, entryReason);
      return true;
     }

   // =========================================================================
   // ENTRY PATH 1: WAVE FLIP (Fresh Inception + Single WAITING_BREAK Clearance)
   // =========================================================================
   bool TryPrimaryFlip(SEntryContext &ctx, CStrategy *active, ENUM_SIGNAL rawSig,
                       double atrVal, double fixedLots, int entryMode, string &outRefusal)
     {
      outRefusal = "";
      if(!m_enabled || m_pipeline == NULL || m_trades == NULL || active == NULL) return false;

      ENUM_SIGNAL flipSig = m_pipeline.m_stage3.EvaluateFlip(ctx, rawSig);
      if(flipSig != SIGNAL_BUY && flipSig != SIGNAL_SELL)
        {
         if(ctx.refusalReason != "" && (rawSig == SIGNAL_BUY || rawSig == SIGNAL_SELL))
            outRefusal = ctx.refusalReason;
         return false;
        }

      double px = (flipSig == SIGNAL_BUY) ? ctx.currentAsk : ctx.currentBid;
      bool enforceH4      = m_pipeline.m_stage3.m_confluence.IsEnabled() &&
                            m_pipeline.m_stage3.m_confluence.m_srWall.IsEnabled() &&
                            m_srEnforceEntry;
      bool enforceHvn     = m_pipeline.m_stage7.UseSkipHvn();
      bool enforceStretch = m_pipeline.m_stage3.m_stretchDefer.IsEnabled();

      bool stretchProbe = false;
      string waveWhy = "";
      if(!EvaluateInceptionEntry(flipSig, px, atrVal, enforceH4, enforceHvn, enforceStretch, stretchProbe, waveWhy))
        {
         outRefusal = waveWhy;
         PrintFormat("iziWave: 🌊 [DecisionManager] Primary %s deferred/skipped: %s",
                     SignalToString(flipSig), waveWhy);
         return false;
        }

      bool srWallProbe = (enforceH4 && active.LastSrAgree() == 0);
      bool isBtcFlip   = (StringFind(_Symbol, "BTC") >= 0);
      double flipExt   = (m_fibEngine != NULL && m_fibEngine.State().valid) ? m_fibEngine.State().curExtPct : 1.0;
      bool lockPyrOnStretch = (stretchProbe && (!isBtcFlip || flipExt >= 1.00));
      string reason = stretchProbe ? (ctx.entryReason + " [fib stretch probe]") : ctx.entryReason;
      double effScale = 1.0; ENUM_VP_ENERGY effVpE = VP_ENERGY_HIGH; bool effAllowPyr = true; string vpWhy = "";
      if(!ExecuteManagedEntry(active, flipSig, px, ctx.stopPrice, atrVal,
                              false, (srWallProbe || stretchProbe), lockPyrOnStretch,
                              ctx.useFixedLots, fixedLots, entryMode,
                              active.RiskRatioMultiplier(), ctx.lotsOverride,
                              reason, "INCEPTION", "",
                              outRefusal, effScale, effVpE, effAllowPyr, vpWhy))
        {
         // If VP hard-blocked a fresh flip, route it through the single WAITING_BREAK rail
         if(outRefusal != "")
           {
            m_waitWaveId     = active.WaveId();
            m_waitingBreak   = true;
            m_waitBreakLevel = px;
            m_waitReason     = "VP";
            PersistWait();
            if(m_waveMut != NULL)
               m_waveMut.SyncWaitOverlay(m_waitingBreak, m_waitBreakLevel, m_waitReason);
           }
         return false;
        }

      bool chopProbe = (m_waveInfo != NULL && (m_waveInfo.IsPriorChopProbe() || m_waveInfo.IsLocalChop()));
      double chop3   = (m_waveInfo != NULL) ? m_waveInfo.PriorChopRatio() : 1.0;
      double er16    = (m_waveInfo != NULL) ? m_waveInfo.LocalChopRatio() : 1.0;
      string summary = (m_waveInfo != NULL) ? m_waveInfo.SummaryLine() : "";
      PrintFormat("iziWave: ⚡ [DecisionManager INCEPTION] Primary %s opened (VP %s, chop3=%.2f, er16=%.2f%s, scale=%.2fx, pyramids=%s, %s) | %s",
                  SignalToString(flipSig), CStage7VolumeProfile::EnergyToString(effVpE),
                  chop3, er16, chopProbe ? " [PROBE]" : "",
                  effScale, effAllowPyr ? "ON" : "LOCKED", vpWhy, summary);
      return true;
     }

   bool TryWaitingBreakout(SEntryContext &ctx, CStrategy *active, double atrVal,
                           double fixedLots, int entryMode, bool chopProbe)
     {
      if(!m_waitingBreak || m_waveInfo == NULL) return false;
      ENUM_SIGNAL wDir = m_waveInfo.State().dir;
      double livePx = (wDir == SIGNAL_BUY) ? ctx.currentAsk : ctx.currentBid;
      string wbReason = "";
      ENUM_SIGNAL wbSig = CheckWaitingBreakout(livePx, atrVal, wbReason);
      if(wbSig != SIGNAL_BUY && wbSig != SIGNAL_SELL) return false;

      string dummyRef = "", vpWhy = "";
      double effScale = 1.0; ENUM_VP_ENERGY effVpE = VP_ENERGY_HIGH; bool effAllowPyr = true;
      if(ExecuteManagedEntry(active, wbSig, livePx, active.StopPrice(wbSig), atrVal,
                             true, false, false, true, fixedLots, entryMode, 1.0, 0.0,
                             wbReason, "WAITING_BREAK", "reentry_wait_break",
                             dummyRef, effScale, effVpE, effAllowPyr, vpWhy))
        {
         PrintFormat("iziWave: 🚀 [DecisionManager] %s opened at %.2f (%s | VP %s, scale=%.2fx%s) | %s",
                     SignalToString(wbSig), livePx, wbReason, CStage7VolumeProfile::EnergyToString(effVpE),
                     effScale, chopProbe ? " [CHOP PROBE]" : "", m_waveInfo.SummaryLine());
         return true;
        }
      return false;
     }

   // =========================================================================
   // ENTRY PATH 2: WAVE CONTINUATION (S/R Breakout OR Golden Pocket / Pullback)
   // =========================================================================
   bool TryWaveContinuation(SEntryContext &ctx, CStrategy *active, double atrVal,
                            double fixedLots, int entryMode, bool chopProbe)
     {
      bool fibBroken = (m_fibEngine != NULL && m_pipeline.m_stage8.IsEnabled() &&
                        m_fibEngine.State().valid && m_fibEngine.State().structureBroken);
      bool maeInv = (m_waveInfo != NULL && m_waveInfo.IsMaeInvalidated()) || fibBroken;

      // 2a. S/R & BE Breakout Continuation (wave-guided escalation after wall exit or breakeven stop)
      if(m_pipeline.m_stage4.m_srBreakout.EnabledForExecution())
        {
         ENUM_SIGNAL reSig = SIGNAL_NONE;
         double reSl = 0.0, exitPx = 0.0;
         bool isBeBreakout    = m_trades.IsBeBreakoutArmed();
         ENUM_SIGNAL armedDir = (ENUM_SIGNAL)(long)GlobalVariableGet(m_trades.SrReentryDirKeyPub());
         ENUM_SIGNAL htDir    = active.TrendDirection();
         // BE breakout only triggers on a fresh candle closing +0.15 ATR past the wave's prior peak;
         // cancel on HalfTrend flip or Fib structural break (>78.6%), without letting an earlier
         // pre-BE wick block recovery once price proves itself at a new wave extreme.
         bool waveGuardOk = isBeBreakout ? !fibBroken : !maeInv;
         bool condOk = (!m_pipeline.m_stage4.m_srBreakout.m_conditionValid.IsEnabled())
                       || (htDir != SIGNAL_NONE && armedDir != SIGNAL_NONE && htDir == armedDir && waveGuardOk);

         bool waveExtended = false;
         string extTag = "";
         bool fibFilterOn = (m_fibEngine != NULL && m_pipeline.m_stage8.IsEnabled() && m_fibEngine.State().valid);
         if(m_waveInfo != NULL)
           {
            SWaveState wBrk = m_waveInfo.State();
            if(fibFilterOn && m_fibEngine.State().curExtPct >= 1.618)
              { waveExtended = true; extTag = StringFormat("Fib %.1f%%", m_fibEngine.State().curExtPct * 100.0); }
            else if(wBrk.category == WAVE_CAT_EXHAUSTED || wBrk.wavePeakTravelAtr >= 3.50)
              { waveExtended = true; extTag = StringFormat("wave %.2f ATR", wBrk.wavePeakTravelAtr); }
           }

         bool wallAhead = false;
         string wallTier = "";
         double wallEdge = 0.0, wallFar = 0.0;
         if((armedDir == SIGNAL_BUY || armedDir == SIGNAL_SELL) && m_srZones != NULL && atrVal > 0.0)
           {
            double checkPx = (armedDir == SIGNAL_BUY) ? ctx.currentAsk : ctx.currentBid;
            if(checkPx > 0.0 &&
               m_srZones.VerdictWithEdge(armedDir, checkPx, m_srRoomAtr * atrVal, "H4,H1,M15", wallTier, wallEdge, wallFar) == 0)
               wallAhead = true;
           }

         double reqBufAtr  = waveExtended ? 0.35 : (wallAhead ? 0.10 : 0.0);
         if(isBeBreakout && reqBufAtr < 0.15) reqBufAtr = 0.15;
         double reqBodyRat = waveExtended ? 0.45 : 0.0;
         double reqClearPx = wallAhead ? wallFar : 0.0;
         bool   brkProbe   = (waveExtended || wallAhead);

         if(m_trades.CheckSrBreakoutReentry(atrVal, condOk, reSig, reSl, exitPx, reqBufAtr, reqBodyRat, reqClearPx))
           {
            double vpPx = (reSig == SIGNAL_BUY) ? ctx.currentAsk : ctx.currentBid;
            string brkBase  = isBeBreakout ? "BE breakout re-entry" : "S/R breakout re-entry";
            string brkLabel = waveExtended
                              ? StringFormat("%s [extended probe: %s]", brkBase, extTag)
                              : (wallAhead ? StringFormat("%s [%s wall probe]", brkBase, wallTier)
                                           : brkBase);
            string dummyRef = "", vpWhy = "";
            double effScale = 1.0; ENUM_VP_ENERGY effVpE = VP_ENERGY_HIGH; bool effAllowPyr = true;
            if(ExecuteManagedEntry(active, reSig, vpPx, reSl, atrVal,
                                   true, brkProbe, waveExtended, true, fixedLots, entryMode, 1.0, 0.0,
                                   brkLabel, (isBeBreakout ? "BE_BREAKOUT" : "SR_BREAKOUT"),
                                   (isBeBreakout ? "reentry_be_breakout" : "reentry_sr_breakout"),
                                   dummyRef, effScale, effVpE, effAllowPyr, vpWhy))
              {
               PrintFormat("iziWave: ⚡ Opened %s %s (scale=%.2fx, %s%s%s) at %.2f (wave #%I64d)",
                           brkLabel, SignalToString(reSig), effScale, CStage7VolumeProfile::EnergyToString(effVpE),
                           chopProbe ? ", CHOP PROBE" : "",
                           waveExtended ? ", PYR LOCKED" : "", vpPx, active.WaveId());
               return true;
              }
            return false;
           }
        }

      // 2b. Pullback / Golden Pocket Continuation (also handles stretch-deferred inception pullbacks)
      string swGateWhy = "";
      bool isStretchDeferredWave = (m_stretchDeferWaveId > 0 && m_stretchDeferWaveId == active.WaveId());
      bool allowPullback = AllowPullbackReentry(
         m_pipeline.m_stage4.m_sameWave.m_h4Wall.IsEnabled() && m_srEnforceEntry,
         m_pipeline.m_stage7.UseSkipHvn(),
         swGateWhy);
      datetime effLastExit = isStretchDeferredWave ? 0 : m_trades.LastExitTime();
      ENUM_SIGNAL trendSig = SIGNAL_NONE;
      bool isFibGoldenProbe = false;
      if(allowPullback)
        {
         // Stretch-deferred waves already skipped an extended flip: require a genuine Fib Golden Pocket
         // rejection trigger (when Stage 8 Fib Golden is ON) instead of a bare EMA21 tap near range highs.
         bool requireGoldenOnly = (isStretchDeferredWave && m_fibEngine != NULL &&
                                   m_pipeline.m_stage8.UsePullbackGolden() && m_fibEngine.State().valid);
         if(!requireGoldenOnly)
            trendSig = m_pipeline.m_stage4.m_sameWave.TrySameWave(ctx, effLastExit);
         if(trendSig == SIGNAL_NONE && m_fibEngine != NULL && m_waveInfo != NULL &&
            m_pipeline.m_stage4.m_sameWave.IsEnabled() && m_pipeline.m_stage8.UsePullbackGolden())
           {
            SWaveState wGp = m_waveInfo.State();
            bool capOk = (!m_pipeline.m_stage4.m_sameWave.m_capLimit.IsEnabled()) ||
                         (wGp.waveId > 0 && m_fibProbeWaveId != wGp.waveId);
            bool emaOk = (!m_pipeline.m_stage4.m_sameWave.m_ema55Hold.IsEnabled()) || wGp.ema55Aligned;
            int barSec = PeriodSeconds(_Period);
            if(barSec <= 0) barSec = 900;
            bool coolOk = (!m_pipeline.m_stage4.m_sameWave.m_cooldown.IsEnabled()) ||
                          (effLastExit <= 0) || ((TimeCurrent() - effLastExit) >= barSec);
            string fibTrigReason = "";
            bool vpOk = (!m_pipeline.m_stage7.IsEnabled()) || (wGp.vpEnergy != VP_ENERGY_LOW);
            if(capOk && emaOk && coolOk && vpOk && wGp.barsAlive >= 2 &&
               (wGp.dir == SIGNAL_BUY || wGp.dir == SIGNAL_SELL) &&
               m_pipeline.m_stage8.HasGoldenPocketProbeTrigger(m_fibEngine.State(), fibTrigReason))
              {
               trendSig         = wGp.dir;
               isFibGoldenProbe = true;
               ctx.signal       = trendSig;
               ctx.stopPrice    = active.StopPrice(trendSig);
               ctx.useFixedLots = (ctx.entryMode == 1);
               ctx.entryReason  = fibTrigReason;
              }
           }
        }
      else if(swGateWhy != "" && StringFind(swGateWhy, "waiting next closed bar") < 0)
        {
         // Passive waiting state: log throttled in MT5 only (never spam Telegram with Order REFUSED!).
         // Never call TrySameWave() while blocked — it mutates reentryCount and burns the wave's re-entry slot!
         LogPullbackSkip(swGateWhy, active.WaveId());
        }

      if(trendSig == SIGNAL_BUY || trendSig == SIGNAL_SELL)
        {
         double vpPx = (trendSig == SIGNAL_BUY) ? ctx.currentAsk : ctx.currentBid;
         bool h4WallProbe = false;
         if(m_pipeline.m_stage4.m_sameWave.m_h4Wall.IsEnabled() && m_srEnforceEntry &&
            m_srZones != NULL && atrVal > 0.0 && StringFind(m_srTiers, "H4") >= 0)
           {
            string wTier = "";
            if(m_srZones.Verdict(trendSig, vpPx, m_srRoomAtr * atrVal, "H4", wTier) == 0)
               h4WallProbe = true;
           }
         if(isStretchDeferredWave)
            ctx.entryReason = "stretch-deferred " + ctx.entryReason;
         string dummyRef = "", vpWhy = "";
         double reScale = 1.0; ENUM_VP_ENERGY effVpE = VP_ENERGY_HIGH; bool effAllowPyr = true;
         if(ExecuteManagedEntry(active, trendSig, vpPx, ctx.stopPrice, atrVal,
                                true, (h4WallProbe || isFibGoldenProbe || isStretchDeferredWave), false,
                                (entryMode == 1), fixedLots, entryMode, 1.0, 0.0,
                                ctx.entryReason,
                                isStretchDeferredWave ? "STRETCH_PULLBACK" : "PULLBACK",
                                "reentry_pullback",
                                dummyRef, reScale, effVpE, effAllowPyr, vpWhy))
           {
            if(isFibGoldenProbe)
              {
               m_fibProbeWaveId = active.WaveId();
               GlobalVariableSet(FibProbeWaveKey(), (double)m_fibProbeWaveId);
              }
            ClearStretchDeferInternal();
            PrintFormat("iziWave: 🚀 %s: Opened %s (scale=%.2fx, VP=%s%s) on wave #%I64d at %.2f (SL=%.2f)",
                        isStretchDeferredWave ? "STRETCH-DEFERRED PULLBACK" : "SAME-WAVE RE-ENTRY",
                        SignalToString(trendSig), reScale, CStage7VolumeProfile::EnergyToString(effVpE),
                        h4WallProbe ? ", H4 wall probe" : "", active.WaveId(), vpPx, ctx.stopPrice);
            return true;
           }
         else
            active.OnEntryRejected(trendSig);
        }
      return false;
     }

   // Unified Continuous Entry Orchestrator (2 Clean Paths: Deferred Flip WAITING_BREAK -> Wave Continuation)
   bool TryFakeFlipRecoveryEntry(SEntryContext &ctx, CStrategy *active, ENUM_SIGNAL recDir,
                                 double atrVal, double fixedLots, int entryMode)
     {
      if(!m_enabled || m_pipeline == NULL || m_trades == NULL || active == NULL) return false;
      if(m_trades.OpenCount() > 0 || (recDir != SIGNAL_BUY && recDir != SIGNAL_SELL)) return false;

      double px = (recDir == SIGNAL_BUY) ? ctx.currentAsk : ctx.currentBid;
      string dummyRef = "", vpWhy = "";
      double effScale = 1.0; ENUM_VP_ENERGY effVpE = VP_ENERGY_HIGH; bool effAllowPyr = true;
      if(ExecuteManagedEntry(active, recDir, px, active.StopPrice(recDir), atrVal,
                             true, false, false, ctx.useFixedLots, fixedLots, entryMode,
                             active.RiskRatioMultiplier(), 0.0,
                             "continuous wave re-entry (fake counter-flip bypassed)",
                             "CONT_WAVE", "reentry_fake_flip_bypass",
                             dummyRef, effScale, effVpE, effAllowPyr, vpWhy))
        {
         PrintFormat("iziWave: 🛡️⚡ [CONT_WAVE] Re-entered continuous %s wave at %.2f after fake counter-flip bypassed (wave #%I64d)",
                     SignalToString(recDir), px, active.WaveId());
         return true;
        }
      return false;
     }

   bool TryContinuousEntries(SEntryContext &ctx, CStrategy *active, double atrVal,
                             double fixedLots, int entryMode)
     {
      if(!m_enabled || m_pipeline == NULL || m_trades == NULL || active == NULL) return false;
      if(m_trades.OpenCount() > 0 || !m_pipeline.m_stage4.IsEnabled()) return false;
      bool chopProbe = (m_waveInfo != NULL && (m_waveInfo.IsPriorChopProbe() || m_waveInfo.IsLocalChop()));
      if(TryWaitingBreakout(ctx, active, atrVal, fixedLots, entryMode, chopProbe))
         return true;
      return TryWaveContinuation(ctx, active, atrVal, fixedLots, entryMode, chopProbe);
     }
  };

#endif
