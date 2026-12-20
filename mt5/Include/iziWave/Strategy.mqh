// Strategy.mqh — strategy interface. Concrete strategies live in
// Include/XauAssistant/Strategies/ and register in the EA's OnInit.
#ifndef XAU_STRATEGY_MQH
#define XAU_STRATEGY_MQH

enum ENUM_SIGNAL { SIGNAL_NONE, SIGNAL_BUY, SIGNAL_SELL, SIGNAL_EXIT };

string SignalToString(ENUM_SIGNAL s)
  {
   switch(s)
     {
      case SIGNAL_BUY:  return "BUY";
      case SIGNAL_SELL: return "SELL";
      case SIGNAL_EXIT: return "EXIT";
     }
   return "NONE";
  }

class CStrategy
  {
protected:
   bool m_paint;
public:
   CStrategy() : m_paint(false) {}
   // Painting: the EA enables this on the ACTIVE strategy only. Strategies
   // that support it draw their indicator state per closed bar; default no-op.
   virtual void EnablePaint(bool on) { m_paint = on; if(!on) ClearPaint(); }
   virtual void EnsurePainted() {}

   // The higher-timeframe verdict behind the current signal, for the trade
   // log: 1 agreed, 0 refused, -1 not evaluated / strategy has no HTF gate.
   // Default -1 so strategies without one need not implement it.
   virtual int LastHtfAgree() const { return -1; }

   // Runtime toggle for a strategy's higher-timeframe agreement module.
   // No-op for strategies that have none.
   virtual void SetHtfOverride(string v) {}

   // The EMA-200 (own-timeframe) verdict behind the current signal (owner
   // 2026-08-22): BUY agrees when price is above EMA-200, SELL below --
   // same split as LastHtfAgree/SetHtfOverride above (1 agreed, 0 refused,
   // -1 not evaluated / strategy has no EMA-200 gate).
   virtual int LastEma200Agree() const { return -1; }

   // Runtime toggle for a strategy's EMA-200 agreement module. No-op for
   // strategies that have none.
   virtual void SetEma200Override(string v) {}

   // RSI(14, own-timeframe) verdict behind the current signal (owner
   // 2026-09-02, after the sweep found M15+RSI-70 better in both halves):
   // BUY agrees when RSI < 70, SELL when RSI > 30. REPORT-ONLY — this
   // never blocks anything; it exists so live trades accumulate evidence.
   // 1 agreed, 0 refused, -1 not evaluated / strategy has no RSI module.
   virtual int LastRsiAgree() const { return -1; }
   // Runtime toggle for a strategy's RSI 70/30 enforcement (owner "go"
   // 2026-09-07; sweep: M15+RSI-70 +7% net at -33% dd, both halves; FAILS
   // on M5). "" follow the EA input, "off" report only, "on" enforce. A
   // lane that is not eligible (the M5 lane) ignores it. No-op by default.
   virtual void SetRsiOverride(string v) {}
   // May TradeManager pyramid-add into this lane's basket right now? The
   // EA asks the ACTIVE strategy before every Manage() pass. Default yes;
   // the M15 lane answers from its M15EnableAdds input / service override
   // (every trusted M15 result was a pure ride, no adds).
   virtual bool AllowsAdds() { return true; }
   virtual void SetAddsOverride(string v) {}

   // S/R zone verdict behind the current signal (owner 2026-09-05,
   // spec 2026-09-05-sr-zones-design.md): 1 = clear room ahead, 0 = the
   // entry sits inside or within SrRoomAtr of an opposing zone ("wall"),
   // -1 = not evaluated / no zone engine. REPORT-ONLY in increment 1 —
   // never blocks. LastSrTier() names the strongest wall ("H4"/"H1"/"M15")
   // behind a 0, "" otherwise.
   virtual int    LastSrAgree() const { return -1; }
   virtual string LastSrTier()  const { return ""; }
   // Runtime toggle for S/R Wall gate: "" follow EA input, "off" report only, "on" enforce.
   virtual void SetSrOverride(string v) {}
   virtual void SetSrConfirm(bool confirm) {}
   virtual void ClearPaint() {}
   // Stable identifier — flows through the API into SQLite per-strategy stats.
   virtual string      Id() { return "stub"; }
   // The timeframe this strategy trades. PERIOD_CURRENT = "the EA's
   // TradeTimeframe input" (the default for strategies without their own
   // lane TF). The EA uses this to scale TradeManager's ATR to the ACTIVE
   // lane (2026-09-01: adds were spacing on M5 ATR while the M15 lane
   // traded — modeled at ~80% of the lane's net over 17 months).
   virtual ENUM_TIMEFRAMES TradeTf() { return PERIOD_CURRENT; }
   // Called once per closed bar.
   virtual ENUM_SIGNAL Evaluate() { return SIGNAL_NONE; }
   // True while the entry condition remains valid (pyramiding gate, spec 5b).
   virtual bool        ConditionStillTrue(ENUM_SIGNAL dir) { return false; }
   // Strategy's preferred stop for a new position; 0 = use the ATR default.
   virtual double      StopPrice(ENUM_SIGNAL dir) { return 0.0; }
   // Fired by the EA sink on every basket "close" event (TradeManager closes
   // and Task-5 stop-loss/TP transactions), for the ACTIVE strategy only.
   // closedDir is the direction of the basket that just closed (SIGNAL_BUY/
   // SIGNAL_SELL, or SIGNAL_NONE if the event carried no recognizable
   // direction). Direction-matched so a reversal's close of the OLD basket
   // doesn't clobber a virtual position a strategy already flipped to the
   // NEW direction for the position about to open in the same OnSignal call.
   virtual void        OnBasketClosed(ENUM_SIGNAL closedDir) {}
   // Fired by the EA (AUTO mode only) when a BUY/SELL signal failed to open
   // a position (blocked, no lots, order-send failure) and no basket is
   // open afterward — i.e. the rejection left nothing tracking the signal.
   virtual void        OnEntryRejected(ENUM_SIGNAL dir) {}
   virtual void        MarkVpDeferred(ENUM_SIGNAL dir) {}
   // Last raw un-gated signal and refusal reason (for telemetry/alerts when a setup is refused by a guard)
   virtual ENUM_SIGNAL LastRawSignal() const { return SIGNAL_NONE; }
   virtual string      LastRefusalReason() const { return ""; }
   // Active HalfTrend wave direction (SIGNAL_BUY, SIGNAL_SELL, or SIGNAL_NONE)
   virtual ENUM_SIGNAL TrendDirection() const { return SIGNAL_NONE; }
   // HalfTrend amplitude used by this lane (for WaveEngine bar-scanned prior-wave history)
   virtual int         HtAmplitude() const { return 2; }
   // Adaptive sizing and target multipliers based on Macro EMA-200 alignment
   virtual double      RiskRatioMultiplier() const { return 1.0; }
   virtual double      TargetRatioMultiplier() const { return 0.5; }
   // Probation and fake entry guards for FAST-TRACK / FMAV setups
   virtual bool        InProbation() const { return false; }
   virtual bool        IsFakeEntry() const { return false; }
   virtual bool        IsPyramidModel() const { return false; }
   virtual bool        MandatoryFlipExit() const { return false; }
   virtual void        ResetMandatoryFlipExit() {}
   virtual double      ProbationLotSize() const { return 0.0; }
   // Continuous Trading & EMA-gated pyramiding state
   virtual bool        EmaConfirmed() { return false; }
   virtual double      GetEma21(int shift = 1)  { return 0.0; }
   virtual double      GetEma55(int shift = 1)  { return 0.0; }
   virtual double      GetEma200(int shift = 1) { return 0.0; }
   virtual double      GetRsi(int shift = 1)    { return -1.0; }
   virtual double      WaveOriginPrice() const { return 0.0; }
   virtual long        WaveId() const { return 0; }
   virtual ENUM_SIGNAL CheckWaveReentry(long lastStoppedWave, datetime lastSlTime, double &outSl) { outSl = 0.0; return SIGNAL_NONE; }
   virtual ENUM_SIGNAL CheckTrendContinuousReentry(datetime lastExitTime, double &outSl) { outSl = 0.0; return SIGNAL_NONE; }
   // Continuous trend following: check if an entry blocked by S/R wall has now cleared or broken through
   virtual ENUM_SIGNAL CheckBlockClearance(double currentPx, double atrVal, double &outSl) { outSl = 0.0; return SIGNAL_NONE; }
   // Plug-and-play Stage 4 granular sub-module flags (default no-op for non-HalfTrend strategies)
   virtual void SetSrClearanceFlags(bool waveGuard, bool stopIntact, bool srClear) {}
   virtual void SetReentryFlags(bool capLimit, bool cooldown, bool ema55Hold, bool dirEma21,
                                bool trigEma21Pullback, bool trigSrBounce, bool h4Wall) {}
   virtual void SetCatchupFlags(bool enabled, bool notStopped, bool maxAge, bool stopIntact) {}
   // Version C Continuous-Wave Fake-Flip Gate (EMA50 + 4-bar safety cap)
   virtual bool        PendingCounterFlip() const { return false; }
   virtual int         PendingFlipBars() const { return 0; }
   virtual string      PendingFlipTag() const { return ""; }
   virtual bool        ConsumeFakeFlipRecovery(ENUM_SIGNAL &outDir) { outDir = SIGNAL_NONE; return false; }
  };
#endif
