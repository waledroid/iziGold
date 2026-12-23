// HalfTrendEma.mqh — Half Trend (amplitude 4) + EMA 55 dual confirmation.
// Adapted from the Crypto9ite TradingView strategy for XAUUSD M15.
// Entry (STRICT WINDOW, 2026-08-17): Half Trend arrow bar, then ConfirmCloses
// waiting bar(s); the NEXT bar is the entry bar and it must OPEN on the
// trend's side of the EMA (== the last waiting bar CLOSED there). Decided
// exactly once; a miss kills the signal until the next flip — a later drift
// across the EMA never fires. Fired once per flip. Stop: wick extreme since
// the flip.
// Paints the trading 55 EMA (green) plus context EMAs 9/21/200 — the context
// lines are display-only and never touch signal logic.
#ifndef XAU_STRAT_HALFTREND_EMA_MQH
#define XAU_STRAT_HALFTREND_EMA_MQH
#include <iziWave/Strategy.mqh>
#include <iziWave/SrZones.mqh>
#include <iziWave/Modules/FlipEntryModule.mqh>
#include <iziWave/Modules/ReentryModule.mqh>

class CHalfTrendEmaStrategy : public CStrategy
  {
private:
   string   m_id;             // registry id -- distinct per instance so two
                               // HalfTrend lanes (e.g. M5 + M15) don't collide
                               // and SQLite rows stay tagged correctly
   ENUM_TIMEFRAMES m_tf;
   int      m_amplitude;
   int      m_emaLen;
   int      m_confirm;
   double   m_confirmClearAtr;  // confirm close must clear the EMA by this
                                // x ATR(14); 0 = plain side test (M5 lane)
   int      m_emaHandle;
   int      m_warmupBars;
   double   m_stopBufferAtr;
   int      m_atrHandle;

   int      m_trend;         // 0 = blue/up, 1 = red/down, -1 = not yet seeded (EMA-gated effective wave)
   int      m_rawTrend;      // raw HalfTrend direction before EMA50 + 4-bar safety cap gate
   int      m_nextTrend;
   bool     m_emaGateEnabled;
   int      m_emaGateMaxBars;
   double   m_barWeight;     // Current-bar weight for amp==2 (0.50 = classic 50/50, 0.75 = weighted 75/25)
   bool     m_pendingFlip;
   int      m_pendingBars;
   bool     m_pendingTouchedEma;
   double   m_effHt;
   datetime m_fakeFlipRecoveredBar;
   bool     m_fakeFlipRecoveryConsumed;
   double   m_maxLowPrice;
   double   m_minHighPrice;
   double   m_extreme;       // lowest low since flip to blue / highest high since flip to red
   int      m_consecAbove;
   int      m_consecBelow;
   int      m_barsSinceFlip; // 0 = the flip (arrow) bar itself
   bool     m_signalDead;    // strict window missed -> ignore until next flip
   bool     m_fired;         // one entry per Half Trend flip
   bool     m_srBlocked;     // entry deferred by opposing S/R wall or Stage 7 VP; waiting for clearance
   int      m_srBlockedDir;
   long     m_srBlockedWave;
   double   m_srClearanceMaxChaseAtr;
   datetime m_lastProcessed;

   bool     m_catchupEnabled;
   int      m_catchupMaxAge;
   double   m_catchupMaxChaseAtr;
   int      m_confirmShift;    // shift where the CURRENT trend's entry first
   double   m_confirmClose;    // confirmed during processing; 0 = none yet
   datetime m_confirmTime;     // bar time of the confirm bar; 0 = none yet

   // Higher-timeframe agreement (owner request 2026-08-20, after the M5
   // replay showed the worst chop quarter losing -$4,256): an M5 entry is
   // refused unless the HIGHER timeframe agrees -- BUY needs price above the
   // HTF EMA, SELL below it. Measured over 516 days it cut that quarter's
   // loss by 59% (-4,255.64 -> -1,723.72) and was near-neutral elsewhere.
   bool     m_htfConfirm;
   ENUM_TIMEFRAMES m_htfTf;
   int      m_htfEmaLen;
   int      m_htfEmaHandle;
   // Price must CLEAR the HTF EMA by this x ATR(14), not merely sit on the
   // right side. Autopsy 2026-08-20: two losing sells passed the side-only
   // test by $0.46 and $1.85 -- in chop the M15 EMA sits where price is.
   double   m_htfBufferAtr;
   // The buffer applies ONLY in chop (owner 2026-08-20). efficiency =
   // |net move| / total path over m_chopBars closed bars; 1.0 = a straight
   // line, under ~0.10 is textbook chop. Above m_chopEffMax the HTF test
   // degrades to side-only, so trends are not filtered.
   int      m_lastHtfAgree;   // 1 agreed / 0 refused / -1 not evaluated
   // Runtime override from the service (/agree), which WINS over the EA
   // input: "" = follow the input, "off" = check and report but never block,
   // "M15"/"M30"/"H1" = enforce on that timeframe. Pushed every heartbeat so
   // the module can be toggled from Telegram without a recompile.
   string   m_htfOverride;
   bool     m_chopOnly;
   int      m_chopBars;
   double   m_chopEffMax;

   // EMA-200 (OWN-timeframe) agreement (owner request 2026-08-22, after HTF
   // was dropped from the M15 lane entirely): BUY needs price ABOVE the
   // strategy's own EMA200, SELL below. Unlike HtfAgrees/HtfEnforced above,
   // there is no higher timeframe and no chop-only buffer -- this is the
   // plain side test, read at the SAME bar/close the strict-window
   // confirmation used, so both verdicts describe the same instant. Same
   // verdict/enforcement split, same /agree-style runtime override, reused
   // on BOTH the M5 and M15 lanes (M5's own behaviour/handle is otherwise
   // untouched -- m_ema200Handle already existed for painting).
   bool     m_ema200Confirm;   // EA input: default false (report only)
   int      m_lastEma200Agree; // 1 agreed / 0 refused / -1 not evaluated
   double   m_confirmEma200;   // EMA-200 value at the confirm bar; 0 = none yet
   string   m_ema200Override;  // "" follow EA input, "off" report-only, "on" enforce

   // RSI(14, own-timeframe) report-only verdict (owner 2026-09-02; sweep:
   // M15+RSI-70 beat baseline in BOTH halves, +7% net at -33% dd). Read at
   // the SAME confirm shift as m_confirmEma200 so the verdict describes
   // the bar that decided. NEVER blocks — evidence collection only.
   int      m_rsiHandle;
   double   m_confirmRsi;      // RSI at the confirm bar; -1 = none yet
   int      m_lastRsiAgree;    // 1 agreed / 0 refused / -1 not evaluated
   // RSI 70/30 ENFORCEMENT (owner "go" 2026-09-07, after the 09-07 loss:
   // the day's SELL confirmed at RSI 26 and lost; the 09-02 sweep had
   // already shown M15+RSI-70 nets +7% at -33% dd, both halves). Same
   // input/override split as EMA-200. m_rsiEligible is false on the M5
   // lane, where the same filter FAILS both halves -- that lane keeps
   // reporting only, whatever the service override says.
   bool     m_rsiConfirm;      // EA input: may the RSI verdict block?
   bool     m_rsiEligible;     // lane may enforce at all (M15 yes, M5 no)
   string   m_rsiOverride;     // "" follow input, "off", "on"
   // Pyramid adds for this lane (owner "go" 2026-09-07). Every trusted M15
   // number was a pure ride; the live ADR add + halfway ratchet turned a
   // -$16 ride exit into -$56 on 09-07. m_addsEligible false on the M5
   // lane (its adds are part of its validated recipe): the override is a
   // no-op there.
   bool     m_allowAdds;       // EA input
   bool     m_addsEligible;
   string   m_addsOverride;    // "" follow input, "off", "on"

   // S/R zone verdict (owner 2026-09-05) — report-only. The engine is the
   // EA-owned CSrZoneSet shared by every lane (zones are not lane-specific);
   // this lane only holds the pointer, the tiers it honours and its room
   // distance. Judged at Evaluate time (the confirm bar's close for a live
   // confirm; for a catch-up entry, the zones/ATR as they stand now).
   CSrZoneSet *m_srZones;
   string      m_srTiers;
   double      m_srRoomAtr;
   bool        m_srConfirm;
   string      m_srOverride;
   int         m_lastSrAgree;   // 1 clear / 0 wall / -1 not evaluated
   string      m_lastSrTier;    // strongest wall's tier behind a 0
   ENUM_SIGNAL m_lastRawSignal;
   string      m_lastRefusalReason;

   // Continuous Trading & EMA55 Pyramiding Gate
   long     m_waveId;
   bool     m_emaConfirmed;
   int      m_reentryCount;

   // Plug-and-play Stage 4 granular sub-module flags
   bool     m_plSrWaveGuard, m_plSrStopIntact, m_plSrClear;
   bool     m_plReCap, m_plReCooldown, m_plReEma55Hold, m_plReDirEma21;
   bool     m_plReTrigEma21, m_plReTrigSrBounce, m_plReH4Wall;
   bool     m_plCatchupEnabled, m_plCatchupNotStopped, m_plCatchupMaxAge, m_plCatchupStopIntact;

   // Immediate 0.02 Flip Entry + FMAV (Flip-Midpoint + Asymmetric Exit Verifier)
   bool        m_inProbation;
   int         m_probationBars;
   bool        m_isFakeEntry;
   bool        m_pyramidModel;
   bool        m_pastImpulseOk;
   bool        m_pastEmaAligned;
   bool        m_pastAdxOk;
   int         m_pastDirCount;
   double      m_flipMid;
   bool        m_mandatoryFlipExit;
   double      m_probationLots;
   int         m_adxHandle;

   int      m_ema9Handle;
   int      m_ema21Handle;
   int      m_ema200Handle;
   bool     m_showEma9;
   bool     m_showEma21;
   bool     m_didInitialRepaint;

   datetime m_prevPaintBar;
   double   m_prevHt;
   double   m_prevEma;
   double   m_prevEma9;
   double   m_prevEma21;
   double   m_prevEma200;

   void DrawSeg(string prefix, datetime t1, double v1, datetime t2, double v2,
                color clr, int width, ENUM_LINE_STYLE style = STYLE_SOLID, bool back = true)
     {
      if(t1 == 0 || v1 == 0 || v2 == 0) return;
      // CRITICAL GUARD: strictly require forward chronological progression (t1 < t2).
      // Never allow a line to be drawn backwards or span a giant loop across the chart!
      if(t1 >= t2) return;
      int maxGapSec = PeriodSeconds(m_tf) * 4;
      if(t2 - t1 > maxGapSec) return;

      string name = prefix + (string)(long)t2;
      if(ObjectFind(0, name) >= 0)
        {
         // If an object with this name already exists, verify its t1/t2 points.
         // If it was a corrupt loop line (t1 >= t2 or giant gap), delete it immediately!
         datetime exT1 = (datetime)ObjectGetInteger(0, name, OBJPROP_TIME, 0);
         datetime exT2 = (datetime)ObjectGetInteger(0, name, OBJPROP_TIME, 1);
         if(exT1 >= exT2 || (exT2 - exT1) > maxGapSec)
            ObjectDelete(0, name);
         else
            return;
        }
      if(!ObjectCreate(0, name, OBJ_TREND, 0, t1, v1, t2, v2)) return;
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, width);
      ObjectSetInteger(0, name, OBJPROP_STYLE, style);
      ObjectSetInteger(0, name, OBJPROP_RAY_LEFT, false);
      ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, false);
      ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
      ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
      ObjectSetInteger(0, name, OBJPROP_BACK, back);
      // rolling window: drop the segment that just left the 100-bar paint window
      // (keeps chart objects low and Wine GDI fast while showing ~1 day on M15)
      datetime old = t2 - 100 * PeriodSeconds(m_tf);
      ObjectDelete(0, prefix + (string)(long)old);
     }

   void PaintContextEma(int handle, string prefix, color clr, int shift,
                        datetime bt, double &prevVal, ENUM_LINE_STYLE style = STYLE_SOLID,
                        int width = 1)
     {
      double buf[];
      if(CopyBuffer(handle, 0, shift, 1, buf) != 1) return;
      if(buf[0] <= 0 || buf[0] == EMPTY_VALUE) return;   // MA not yet formed
      DrawSeg(prefix, m_prevPaintBar, prevVal, bt, buf[0], clr, width, style);
      prevVal = buf[0];
     }

   // Compute EMA series synchronously from closed bars so chart history painting
   // and initial warmup work immediately even before MT5 iMA indicator buffers warm up.
   bool ComputeDirectEmaSeries(int fromShift, double &outEma[])
     {
      ArrayResize(outEma, 0);
      if(m_emaLen <= 0 || fromShift < 1) return false;
      int extra = MathMax(m_emaLen + 50, m_emaLen * 2);
      int total = fromShift + extra;
      int avail = Bars(_Symbol, m_tf);
      if(avail < m_emaLen + 2) return false;
      if(total > avail) total = avail;
      double cl[];
      ArraySetAsSeries(cl, true);
      int got = CopyClose(_Symbol, m_tf, 0, total, cl);
      if(got <= fromShift || got < m_emaLen + 1) return false;
      ArrayResize(outEma, fromShift + 1);
      ArrayInitialize(outEma, 0.0);
      int seedEnd   = got - 1;
      int seedStart = got - m_emaLen;
      double emaVal = 0.0;
      for(int j = seedEnd; j >= seedStart; j--)
         emaVal += cl[j];
      emaVal /= (double)m_emaLen;
      double k = 2.0 / ((double)m_emaLen + 1.0);
      if(seedStart <= fromShift && seedStart >= 1)
         outEma[seedStart] = emaVal;
      for(int j = seedStart - 1; j >= 1; j--)
        {
         emaVal = cl[j] * k + emaVal * (1.0 - k);
         if(j <= fromShift)
            outEma[j] = emaVal;
        }
      return true;
     }

   // Unified HalfTrend step: advances raw HalfTrend AND applies the built-in Full-Body EMA50 +
   // no-EMA-touch 4-bar safety cap + continuous-wave gate directly into effTrend and effHt.
   void StepHalfTrendBar(double highPrice, double lowPrice, double highma, double lowma,
                         double openPx, double barHigh, double barLow, double close,
                         double prevLow, double prevHigh, double emaVal, bool haveEma,
                         int &rawTrend, int &effTrend, int &nextTrend,
                         double &maxLow, double &minHigh, double &effHt,
                         bool &pendFlip, int &pendBars, bool &pendTouchedEma,
                         bool &outSeeded, bool &outConfirmed, bool &outCrossedEma,
                         int &outConfBars, bool &outBypassed)
     {
      outSeeded = false; outConfirmed = false; outCrossedEma = false; outConfBars = 0; outBypassed = false;
      int prevEffTrend = effTrend;
      if(rawTrend < 0)
        {
         rawTrend = 0; effTrend = 0; prevEffTrend = 0; nextTrend = 0;
         pendFlip = false; pendBars = 0; pendTouchedEma = false;
         maxLow = prevLow; minHigh = prevHigh;
         effHt = maxLow;
         outSeeded = true;
        }
      if(nextTrend == 1)
        {
         maxLow = MathMax(lowPrice, maxLow);
         if(highma < maxLow && close < prevLow)
           { rawTrend = 1; nextTrend = 0; minHigh = highPrice; }
        }
      else
        {
         minHigh = MathMin(highPrice, minHigh);
         if(lowma > minHigh && close > prevHigh)
           { rawTrend = 0; nextTrend = 1; maxLow = lowPrice; }
        }

      if(m_emaGateEnabled && rawTrend != effTrend)
        {
         bool fullBodyCross = (!haveEma) ||
                              (rawTrend == 0 && openPx > emaVal && close > emaVal) ||
                              (rawTrend == 1 && openPx < emaVal && close < emaVal);
         bool barTouchedEma = haveEma &&
                              ((rawTrend == 0 && barHigh >= emaVal) ||
                               (rawTrend == 1 && barLow  <= emaVal));
         if(!pendFlip)
           { pendBars = 1; pendTouchedEma = barTouchedEma; }
         else
           { pendBars++; if(barTouchedEma) pendTouchedEma = true; }

         bool deepCapOk = (pendBars > m_emaGateMaxBars && !pendTouchedEma);
         if(fullBodyCross || deepCapOk)
           {
            if(pendFlip)
              { outConfirmed = true; outCrossedEma = fullBodyCross; outConfBars = pendBars; }
            effTrend = rawTrend;
            pendFlip = false;
            pendBars = 0;
            pendTouchedEma = false;
           }
         else
            pendFlip = true;
        }
      else
        {
         if(pendFlip && rawTrend == effTrend)
            outBypassed = true;
         pendFlip = false;
         pendBars = 0;
         pendTouchedEma = false;
         if(!m_emaGateEnabled) effTrend = rawTrend;
        }

      // Draw the new HalfTrend strictly like the original HalfTrend staircase:
      //   - On confirmed flip: BLUE resets to lowPrice (below candles), RED to highPrice (above candles).
      //   - Within a wave (normal, WAIT, or bypassed): BLUE only steps UP/flat, RED only steps DOWN/flat.
      if(!m_emaGateEnabled)
         effHt = (effTrend == 0) ? maxLow : minHigh;
      else if(effTrend != prevEffTrend)
         effHt = (effTrend == 0) ? lowPrice : highPrice;
      else if(effTrend == 0)
         effHt = (effHt > 0.0) ? MathMax(effHt, lowPrice)  : lowPrice;
      else
         effHt = (effHt > 0.0) ? MathMin(effHt, highPrice) : highPrice;
     }

   void PaintBar(int shift, double emaVal)
     {
      if(!m_paint) return;
      datetime bt = iTime(_Symbol, m_tf, shift);
      if(bt == 0) return;

      // If m_prevPaintBar is ahead of bt (going backwards) or gap is too large, reset anchor!
      int maxGapSec = PeriodSeconds(m_tf) * 4;
      if(m_prevPaintBar != 0 && (m_prevPaintBar >= bt || (bt - m_prevPaintBar) > maxGapSec))
        {
         m_prevPaintBar = 0;
         m_prevHt = 0;
         m_prevEma = 0;
         m_prevEma9 = 0;
         m_prevEma21 = 0;
         m_prevEma200 = 0;
        }

      double ht = (m_effHt > 0.0) ? m_effHt : ((m_trend == 0) ? m_maxLowPrice : m_minHighPrice);
      // Colours are pinned to config/chart_spec.json (single source of truth
      // for every chart surface) -- test_chart_spec.py enforces the match.
      color htClr = (m_trend == 0) ? C'30,144,255' : C'255,69,0';
      DrawSeg("xau_ht_", m_prevPaintBar, m_prevHt, bt, ht, htClr, 2, STYLE_SOLID, false);
      if(emaVal > 0)
         DrawSeg("xau_ema_", m_prevPaintBar, m_prevEma, bt, emaVal, C'245,197,66', 2);
      // Context EMAs: EMA9 off by default (unused by strategy); EMA21 muted cyan solid width 1 (core wave pullback/exit line)
      if(m_showEma9)
         PaintContextEma(m_ema9Handle,   "xau_ema9_",   C'136,136,136', shift, bt, m_prevEma9,   STYLE_DOT, 1);
      if(m_showEma21)
         PaintContextEma(m_ema21Handle,  "xau_ema21_",  C'61,141,161',  shift, bt, m_prevEma21,  STYLE_SOLID, 1);
      PaintContextEma(m_ema200Handle, "xau_ema200_", C'167,139,250', shift, bt, m_prevEma200, STYLE_SOLID, 1);
      m_prevPaintBar = bt; m_prevHt = ht;
      if(emaVal > 0) m_prevEma = emaVal;
     }

   void ProcessFlipBar(int shift, double close, double barLow, double barHigh)
     {
      // Reset cycle tracking on HalfTrend flip
      m_fired = false;   // a flip re-arms the once-per-trend entry
      m_signalDead = false;
      m_barsSinceFlip = 0;                   // this IS the arrow bar
      m_extreme = (m_trend == 0) ? barLow : barHigh;
      m_consecAbove = 0; m_consecBelow = 0;  // restart EMA count after flip

      m_waveId = (long)iTime(_Symbol, m_tf, shift);
      m_reentryCount = 0;
      GlobalVariableSet(ReentryCountKey(), 0.0);
      m_srBlocked = false;
      m_srBlockedDir = SIGNAL_NONE;
      m_srBlockedWave = 0;
      GlobalVariableSet(SrBlockedKey(), 0.0);

      // Arm immediate entry on the flip candle
      m_confirmShift = shift;
      m_confirmClose = close;
      m_confirmTime  = iTime(_Symbol, m_tf, shift);

      // Check if flip candle immediately closes on trend side of EMA55
      double emaVal = GetSafeEma(shift);
      if(emaVal > 0.0)
         m_emaConfirmed = (m_trend == 0) ? (close >= emaVal) : (close <= emaVal);
      else
         m_emaConfirmed = false;

      double e200Buf[];
      m_confirmEma200 = (CopyBuffer(m_ema200Handle, 0, shift, 1, e200Buf) == 1) ? e200Buf[0] : 0.0;
      double rsiBuf[];
      m_confirmRsi = (m_rsiHandle != INVALID_HANDLE && CopyBuffer(m_rsiHandle, 0, shift, 1, rsiBuf) == 1) ? rsiBuf[0] : -1.0;
     }

   double GetSafeAtr(int shift = 1)
     {
      double ab[];
      if(m_atrHandle == INVALID_HANDLE)
         m_atrHandle = iATR(_Symbol, m_tf, 14);
      if(m_atrHandle != INVALID_HANDLE)
        {
         if(CopyBuffer(m_atrHandle, 0, shift, 1, ab) == 1 && ab[0] > 0 && ab[0] != EMPTY_VALUE)
            return ab[0];
         if(CopyBuffer(m_atrHandle, 0, shift + 1, 1, ab) == 1 && ab[0] > 0 && ab[0] != EMPTY_VALUE)
            return ab[0];
         m_atrHandle = iATR(_Symbol, m_tf, 14);
         if(m_atrHandle != INVALID_HANDLE && CopyBuffer(m_atrHandle, 0, shift, 1, ab) == 1 && ab[0] > 0 && ab[0] != EMPTY_VALUE)
            return ab[0];
        }
      double sumRange = 0.0;
      int cnt = 0;
      for(int k = shift; k < shift + 5; k++)
        {
         double r = iHigh(_Symbol, m_tf, k) - iLow(_Symbol, m_tf, k);
         if(r > 0.0) { sumRange += r; cnt++; }
        }
      if(cnt > 0) return sumRange / cnt;
      return 10 * _Point;
     }

   double GetSafeEma(int shift = 1)
     {
      double eb[];
      if(m_emaHandle == INVALID_HANDLE)
         m_emaHandle = iMA(_Symbol, m_tf, m_emaLen, 0, MODE_EMA, PRICE_CLOSE);
      if(m_emaHandle != INVALID_HANDLE && CopyBuffer(m_emaHandle, 0, shift, 1, eb) == 1 && eb[0] > 0 && eb[0] != EMPTY_VALUE)
         return eb[0];
      double fallback[];
      if(ComputeDirectEmaSeries(shift, fallback) && shift < ArraySize(fallback) && fallback[shift] > 0.0)
         return fallback[shift];
      return 0.0;
     }

   double GetSafeEma21(int shift = 1)
     {
      double eb[];
      if(m_ema21Handle == INVALID_HANDLE)
         m_ema21Handle = iMA(_Symbol, m_tf, 21, 0, MODE_EMA, PRICE_CLOSE);
      if(m_ema21Handle != INVALID_HANDLE)
        {
         if(CopyBuffer(m_ema21Handle, 0, shift, 1, eb) == 1 && eb[0] > 0 && eb[0] != EMPTY_VALUE)
            return eb[0];
         m_ema21Handle = iMA(_Symbol, m_tf, 21, 0, MODE_EMA, PRICE_CLOSE);
         if(m_ema21Handle != INVALID_HANDLE && CopyBuffer(m_ema21Handle, 0, shift, 1, eb) == 1 && eb[0] > 0 && eb[0] != EMPTY_VALUE)
            return eb[0];
        }
      return 0.0;
     }

   double GetSafeEma200(int shift = 1)
     {
      double eb[];
      if(m_ema200Handle == INVALID_HANDLE)
         m_ema200Handle = iMA(_Symbol, m_tf, 200, 0, MODE_EMA, PRICE_CLOSE);
      if(m_ema200Handle != INVALID_HANDLE)
        {
         if(CopyBuffer(m_ema200Handle, 0, shift, 1, eb) == 1 && eb[0] > 0 && eb[0] != EMPTY_VALUE)
            return eb[0];
         m_ema200Handle = iMA(_Symbol, m_tf, 200, 0, MODE_EMA, PRICE_CLOSE);
         if(m_ema200Handle != INVALID_HANDLE && CopyBuffer(m_ema200Handle, 0, shift, 1, eb) == 1 && eb[0] > 0 && eb[0] != EMPTY_VALUE)
            return eb[0];
        }
      return 0.0;
     }

   double GetSafeRsi(int shift = 1)
     {
      double rb[];
      if(m_rsiHandle == INVALID_HANDLE)
         m_rsiHandle = iRSI(_Symbol, m_tf, 14, PRICE_CLOSE);
      if(m_rsiHandle != INVALID_HANDLE)
        {
         if(CopyBuffer(m_rsiHandle, 0, shift, 1, rb) == 1 && rb[0] >= 0.0 && rb[0] <= 100.0 && rb[0] != EMPTY_VALUE)
            return rb[0];
         m_rsiHandle = iRSI(_Symbol, m_tf, 14, PRICE_CLOSE);
         if(m_rsiHandle != INVALID_HANDLE && CopyBuffer(m_rsiHandle, 0, shift, 1, rb) == 1 && rb[0] >= 0.0 && rb[0] <= 100.0 && rb[0] != EMPTY_VALUE)
            return rb[0];
        }
      return -1.0;
     }

   void ProcessClosedBar(int shift, double overrideEma = 0.0)
     {
      double hi[], lo[], cl[];
      if(CopyHigh(_Symbol, m_tf, shift, m_amplitude, hi) != m_amplitude) return;
      if(CopyLow(_Symbol, m_tf, shift, m_amplitude, lo)  != m_amplitude) return;
      if(CopyClose(_Symbol, m_tf, shift, 1, cl) != 1) return;
      double highPrice = hi[ArrayMaximum(hi)];
      double lowPrice  = lo[ArrayMinimum(lo)];
      double highma = 0, lowma = 0;
      if(m_amplitude == 2 && MathAbs(m_barWeight - 0.50) > 0.0001)
        {
         highma = (1.0 - m_barWeight) * hi[0] + m_barWeight * hi[1];
         lowma  = (1.0 - m_barWeight) * lo[0] + m_barWeight * lo[1];
        }
      else
        {
         for(int i = 0; i < m_amplitude; i++) { highma += hi[i]; lowma += lo[i]; }
         highma /= m_amplitude;
         lowma  /= m_amplitude;
        }
      double barOpen  = iOpen(_Symbol, m_tf, shift);
      double barHigh  = iHigh(_Symbol, m_tf, shift);
      double barLow   = iLow(_Symbol, m_tf, shift);
      double close    = cl[0];
      double prevLow  = iLow(_Symbol, m_tf, shift + 1);
      double prevHigh = iHigh(_Symbol, m_tf, shift + 1);
      double emaVal   = (overrideEma > 0.0) ? overrideEma : GetSafeEma(shift);
      bool   haveEma  = (emaVal > 0.0);

      int  prevTrend = (m_rawTrend < 0) ? 0 : m_trend;
      bool seeded = false, confirmed = false, crossedEma = false, bypassed = false;
      int  confBars = 0;
      StepHalfTrendBar(highPrice, lowPrice, highma, lowma, barOpen, barHigh, barLow, close,
                       prevLow, prevHigh, emaVal, haveEma, m_rawTrend, m_trend, m_nextTrend,
                       m_maxLowPrice, m_minHighPrice, m_effHt,
                       m_pendingFlip, m_pendingBars, m_pendingTouchedEma,
                       seeded, confirmed, crossedEma, confBars, bypassed);
      if(seeded)
        {
         m_extreme = lowPrice;
         m_waveId = (long)iTime(_Symbol, m_tf, shift);
         m_signalDead = true;   // a synthetic seed is not an arrow: never a confirm
        }
      if(confirmed && shift == 1)
         PrintFormat("%s: ✅ Pending %s probe CONFIRMED (%s, bars=%d)",
                     m_id, (m_trend == 0 ? "BUY" : "SELL"),
                     crossedEma ? "full-body EMA50" : "deep 4-bar cap", confBars);
      if(m_pendingFlip && shift == 1)
         PrintFormat("%s: 🟡 Fake %s flip parked as PROBE (%s) — staying in continuous %s wave (open=%.2f close=%.2f vs EMA%d=%.2f)",
                     m_id, (m_rawTrend == 0 ? "BUY" : "SELL"),
                     m_pendingTouchedEma ? "EMA-WAIT" : StringFormat("%d/%d", m_pendingBars, m_emaGateMaxBars),
                     (m_trend == 0 ? "BUY" : "SELL"), barOpen, close, m_emaLen, emaVal);
      if(bypassed)
        {
         m_fakeFlipRecoveredBar = iTime(_Symbol, m_tf, shift);
         m_fakeFlipRecoveryConsumed = (shift > 1);
         if(shift == 1)
            PrintFormat("%s: 🛡️ Fake counter-flip BYPASSED — continuing %s wave uninterrupted",
                        m_id, (m_trend == 0 ? "BUY" : "SELL"));
        }

      if(m_trend != prevTrend)
        {
         ProcessFlipBar(shift, close, barLow, barHigh);
        }
      else
        {
         m_extreme = (m_trend == 0) ? MathMin(m_extreme, barLow)
                                    : MathMax(m_extreme, barHigh);
         m_barsSinceFlip++;

         // Track EMA confirmation to unlock pyramiding
         if(!m_emaConfirmed && haveEma)
           {
            if((m_trend == 0 && close >= emaVal) || (m_trend == 1 && close <= emaVal))
              {
               m_emaConfirmed = true;
               PrintFormat("%s: ✅ Closed beyond EMA%d (%.2f vs %.2f) — Pyramiding UNLOCKED for wave #%I64d",
                           m_id, m_emaLen, close, emaVal, m_waveId);
              }
           }
        }

      if(haveEma)
        {
         if(close > emaVal)      { m_consecAbove++; m_consecBelow = 0; }
         else if(close < emaVal) { m_consecBelow++; m_consecAbove = 0; }
        }
      PaintBar(shift, haveEma ? emaVal : 0);
     }





   // Per-symbol + per-lane MT5 globals so M5 and M15 shadow instances never
   // overwrite each other's state.
   string LastLiveKey()
     {
      return "XAU_LASTLIVE_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol + "_" + m_id;
     }

   string SrBlockedKey()       { return "XAU_SR_BLOCKED_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol + "_" + m_id; }
   string SrBlockedWaveKey()   { return "XAU_SR_BLOCKED_W_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol + "_" + m_id; }
   string SrBlockedDirKey()    { return "XAU_SR_BLOCKED_D_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol + "_" + m_id; }
   string LastStoppedWaveKey() { return "XAU_STOPPED_WAVE_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ActiveWaveKey()      { return "XAU_WAVE_ID_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string SrReentryArmedKey()  { return "XAU_SR_REENTRY_ARM_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol; }
   string ReentryCountKey()    { return "XAU_REENTRY_CNT_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol + "_" + m_id; }

   // Missed-entry catch-up guards, evaluated on CURRENT data. True = the
   // outage-spanning signal is still tradeable now. Delegated to Module 2 (CReentryModule).
   bool CatchupOk()
     {
      ENUM_SIGNAL wanted = (m_trend == 1) ? SIGNAL_SELL : SIGNAL_BUY;
      double slPx = StopPrice(wanted);
      return CReentryModule::CheckDowntimeCatchup(
         m_id, (m_catchupEnabled && m_plCatchupEnabled), m_confirmShift, m_confirmClose, m_waveId,
         m_catchupMaxAge, GetSafeAtr(1), m_trend, slPx, LastStoppedWaveKey(),
         m_plCatchupNotStopped, m_plCatchupMaxAge, m_plCatchupStopIntact);
     }

public:
   CHalfTrendEmaStrategy(string id, ENUM_TIMEFRAMES tf, int amplitude, int emaLen, int confirmCloses, double stopBufferAtr,
                         bool catchupEnabled, int catchupMaxAgeBars, double catchupMaxChaseAtr,
                         bool htfConfirm, ENUM_TIMEFRAMES htfTf, int htfEmaLen,
                         double htfBufferAtr, bool chopOnly, int chopBars,
                         double chopEffMax, bool ema200Confirm,
                         double confirmClearAtr = 0.0,
                         bool rsiConfirm = false, bool rsiEligible = false,
                         bool allowAdds = true, bool addsEligible = false)
      : m_id(id), m_amplitude(amplitude), m_emaLen(emaLen), m_confirm(confirmCloses),
        m_confirmClearAtr(confirmClearAtr),
        m_warmupBars(600), m_stopBufferAtr(stopBufferAtr), m_trend(-1), m_rawTrend(-1), m_nextTrend(0),
        m_emaGateEnabled(false), m_emaGateMaxBars(4), m_barWeight(0.50), m_pendingFlip(false), m_pendingBars(0),
        m_pendingTouchedEma(false), m_effHt(0.0), m_fakeFlipRecoveredBar(0), m_fakeFlipRecoveryConsumed(true),
        m_maxLowPrice(0), m_minHighPrice(0), m_extreme(0),
        m_consecAbove(0), m_consecBelow(0), m_barsSinceFlip(0), m_signalDead(false), m_fired(false), m_lastProcessed(0),
        m_catchupEnabled(catchupEnabled), m_catchupMaxAge(catchupMaxAgeBars),
        m_catchupMaxChaseAtr(catchupMaxChaseAtr), m_confirmShift(0), m_confirmClose(0), m_confirmTime(0),
        m_htfConfirm(htfConfirm), m_htfEmaLen(htfEmaLen), m_htfEmaHandle(INVALID_HANDLE),
        m_htfBufferAtr(htfBufferAtr), m_lastHtfAgree(-1),
        m_htfOverride(""), m_chopOnly(chopOnly),
        m_chopBars(chopBars), m_chopEffMax(chopEffMax),
        m_ema200Confirm(ema200Confirm), m_lastEma200Agree(-1),
        m_confirmEma200(0), m_ema200Override(""),
        m_rsiHandle(INVALID_HANDLE), m_confirmRsi(-1), m_lastRsiAgree(-1),
        m_rsiConfirm(rsiConfirm), m_rsiEligible(rsiEligible), m_rsiOverride(""),
        m_allowAdds(allowAdds), m_addsEligible(addsEligible), m_addsOverride(""),
        m_srZones(NULL), m_srTiers(""), m_srRoomAtr(0.0), m_srConfirm(true), m_srOverride(""),
        m_lastSrAgree(-1), m_lastSrTier(""),
        m_waveId(0), m_emaConfirmed(false), m_reentryCount(0),
        m_srBlocked(false), m_srBlockedDir(SIGNAL_NONE), m_srBlockedWave(0),
        m_srClearanceMaxChaseAtr(2.00),
        m_inProbation(false), m_probationBars(0), m_isFakeEntry(false),
        m_pyramidModel(false), m_pastImpulseOk(false), m_pastEmaAligned(false), m_pastAdxOk(false),
        m_pastDirCount(0), m_flipMid(0.0),
        m_mandatoryFlipExit(false), m_probationLots(0.0), m_adxHandle(INVALID_HANDLE),
        m_showEma9(false), m_showEma21(true), m_didInitialRepaint(false),
        m_prevPaintBar(0), m_prevHt(0), m_prevEma(0),
        m_prevEma9(0), m_prevEma21(0), m_prevEma200(0),
        m_plSrWaveGuard(true), m_plSrStopIntact(true), m_plSrClear(true),
        m_plReCap(true), m_plReCooldown(true), m_plReEma55Hold(true), m_plReDirEma21(true),
        m_plReTrigEma21(true), m_plReTrigSrBounce(true), m_plReH4Wall(true),
        m_plCatchupEnabled(true), m_plCatchupNotStopped(true), m_plCatchupMaxAge(true), m_plCatchupStopIntact(true)
     {
      m_tf = tf;   // must be set before the handle-creating calls below
      m_emaHandle    = iMA(_Symbol, m_tf, m_emaLen, 0, MODE_EMA, PRICE_CLOSE);
      m_ema9Handle   = iMA(_Symbol, m_tf, 9,   0, MODE_EMA, PRICE_CLOSE);
      m_ema21Handle  = iMA(_Symbol, m_tf, 21,  0, MODE_EMA, PRICE_CLOSE);
      m_ema200Handle = iMA(_Symbol, m_tf, 200, 0, MODE_EMA, PRICE_CLOSE);
      m_rsiHandle    = iRSI(_Symbol, m_tf, 14, PRICE_CLOSE);
      m_atrHandle    = iATR(_Symbol, m_tf, 14);
      m_adxHandle    = iADX(_Symbol, m_tf, 14);
      m_htfTf        = htfTf;
      if(m_htfConfirm)
         m_htfEmaHandle = iMA(_Symbol, m_htfTf, m_htfEmaLen, 0, MODE_EMA, PRICE_CLOSE);
     }

   void SetShowContextEmas(bool show9, bool show21) { m_showEma9 = show9; m_showEma21 = show21; }

   // True when the higher timeframe agrees with `dir` (or when the check is
   // off / unavailable). Reads shift 1 -- the last COMPLETED HTF bar -- so a
   // still-forming M15 candle can never flip the answer mid-bar, which is
   // also exactly what the replay models.
   // FAIL-OPEN by house rule: a missing handle or a failed CopyBuffer lets
   // the strategy's own signal stand rather than silently suppressing trades.
   // |net move| / total path over the last m_chopBars CLOSED bars.
   // Returns 0.0 (= "choppy", buffer stays on) if the data cannot be read.
   double ChopEfficiency()
     {
      if(m_chopBars < 2) return 0.0;
      double cl[];
      if(CopyClose(_Symbol, m_tf, 1, m_chopBars + 1, cl) != m_chopBars + 1)
         return 0.0;
      double path = 0.0;
      for(int q = 1; q <= m_chopBars; q++)
         path += MathAbs(cl[q] - cl[q - 1]);
      if(path <= 0.0) return 0.0;
      return MathAbs(cl[m_chopBars] - cl[0]) / path;
     }

   // The higher-timeframe verdict behind the CURRENT signal, for the trade
   // log: 1 agreed, 0 refused, -1 not evaluated yet.
   virtual int LastHtfAgree() const override { return m_lastHtfAgree; }

   // Is the tape choppy enough for the M15 verdict to BLOCK an entry?
   // ChopEfficiency() returns 0.0 (= choppy) when the data cannot be read,
   // so a failed read never silently opens the gate.
   bool HtfEnforced()
     {
      // The service's setting wins: "off" means the verdict is still
      // computed and reported, it simply may not touch the trade decision.
      if(m_htfOverride == "off") return false;
      if(m_htfOverride == "" && !m_htfConfirm) return false;
      if(!m_chopOnly)   return true;          // gate all day
      return ChopEfficiency() <= m_chopEffMax;
     }

   // Called from the heartbeat. An empty string leaves the EA input in
   // charge, so a service that never sends the field changes nothing.
   void SetHtfOverride(string v)
     {
      if(v == "off" || v == "M15" || v == "M30" || v == "H1" || v == "")
        {
         if(v != m_htfOverride && v != "")
            Print(m_id + ": higher-timeframe agreement -> ",
                  v == "off" ? "CHECK ONLY (will not block)" : "ENFORCING on " + v);
         m_htfOverride = v;
         // Enforcing on a different timeframe than the handle was built for
         // means rebuilding it; the verdict must come from the timeframe the
         // owner actually chose.
         if(v != "" && v != "off")
           {
            ENUM_TIMEFRAMES want = (v == "M30") ? PERIOD_M30
                                 : (v == "H1")  ? PERIOD_H1 : PERIOD_M15;
            if(want != m_htfTf)
              {
               m_htfTf = want;
               m_htfEmaHandle = iMA(_Symbol, m_htfTf, m_htfEmaLen, 0,
                                    MODE_EMA, PRICE_CLOSE);
              }
           }
        }
     }

   // Does M15 agree with `dir` at `price`? ALWAYS evaluated, in every
   // session, so the answer can be reported on the entry alert and stored on
   // the trade even when it is not allowed to block (owner 2026-08-21:
   // "always check and report ... regardless the market session").
   // The clearance buffer is a CHOP tool, so in a trend the verdict is the
   // plain side test; in chop it also requires m_htfBufferAtr x ATR(14).
   bool HtfAgrees(int dir, double price)
     {
      if(!m_htfConfirm || m_htfEmaHandle == INVALID_HANDLE) return true;
      double buf[];
      if(CopyBuffer(m_htfEmaHandle, 0, 1, 1, buf) != 1) return true;
      double pad = 0.0;
      if(m_htfBufferAtr > 0 && m_atrHandle != INVALID_HANDLE
         && HtfEnforced())
        {
         double atrBuf[];
         if(CopyBuffer(m_atrHandle, 0, 1, 1, atrBuf) == 1)
            pad = m_htfBufferAtr * atrBuf[0];
        }
      if(dir == SIGNAL_BUY)  return price > buf[0] + pad;
      if(dir == SIGNAL_SELL) return price < buf[0] - pad;
      return true;
     }

   // Does price agree with the strategy's OWN EMA200 at `dir`? ALWAYS
   // evaluated -- reported on the entry alert/trade log whether or not it is
   // allowed to block (owner 2026-08-22, same "always check and report"
   // rule as HtfAgrees above). Reads m_confirmEma200/m_confirmClose -- the
   // SAME instant the strict-window confirmation decided on -- not a fresh
   // "now" read, so a catch-up entry firing bars later still judges the bar
   // that actually confirmed. FAIL-OPEN: no confirm EMA200 recorded yet
   // (warm-up too short) lets the strategy's own signal stand.
   bool Ema200Agrees(int dir)
     {
      if(m_confirmEma200 <= 0) return true;
      if(dir == SIGNAL_BUY)  return m_confirmClose > m_confirmEma200;
      if(dir == SIGNAL_SELL) return m_confirmClose < m_confirmEma200;
      return true;
     }

   // May the EMA200 verdict BLOCK an entry? Same override shape as
   // HtfEnforced -- "off"/"on" from the service (/agree) wins over the EA
   // input; "" follows the EA input, which defaults to false (report only).
   // Unlike HtfEnforced there is no chop-only gate: this check is either
   // fully on or fully off, all day, whenever it's enforcing.
   bool Ema200Enforced()
     {
      if(m_ema200Override == "off") return false;
      if(m_ema200Override == "on")  return true;
      return m_ema200Confirm;
     }

   // Called from the heartbeat, same shape as SetHtfOverride. An empty
   // string leaves the EA input in charge.
   void SetEma200Override(string v)
     {
      if(v == "off" || v == "on" || v == "")
        {
         if(v != m_ema200Override && v != "")
            Print(m_id + ": EMA-200 agreement -> ",
                  v == "off" ? "CHECK ONLY (will not block)" : "ENFORCING");
         m_ema200Override = v;
        }
     }

   virtual int LastEma200Agree() const override { return m_lastEma200Agree; }
   virtual double RiskRatioMultiplier() const override
     {
      // 1.0x full risk when macro EMA-200 agrees; 0.5x scaled risk when counter-trend
      return (m_lastEma200Agree == 1) ? 1.0 : 0.5;
     }
   virtual double TargetRatioMultiplier() const override
     {
      // 0.5R first TP target (0.50 ATR pyramid harvest)
      return 0.5;
     }

   // May the RSI 70/30 verdict BLOCK an entry? Service override wins over
   // the EA input; an ineligible lane (M5) never enforces.
   bool RsiEnforced()
     {
      if(!m_rsiEligible) return false;
      if(m_rsiOverride == "off") return false;
      if(m_rsiOverride == "on")  return true;
      return m_rsiConfirm;
     }

   virtual void SetRsiOverride(string v) override
     {
      if(v == "off" || v == "on" || v == "")
        {
         if(v != m_rsiOverride && v != "")
            Print(m_id + ": RSI 70/30 agreement -> ",
                  !m_rsiEligible ? "CHECK ONLY (this lane is not eligible to enforce)"
                  : (v == "off" ? "CHECK ONLY (will not block)" : "ENFORCING"));
         m_rsiOverride = v;
        }
     }

   // Pyramid adds: controlled by the 3-past + 2-future Trade Model Selector
   // (Model A = m_pyramidModel true -> pyramiding unlocked; Model B = m_isFakeEntry -> locked 0.02, no adds).
   virtual bool AllowsAdds() override
     {
      if(m_inProbation || m_isFakeEntry) return false;
      if(m_pyramidModel) return true;
      if(!m_addsEligible) return m_allowAdds;
      if(m_addsOverride == "off") return false;
      if(m_addsOverride == "on")  return true;
      return m_allowAdds;
     }

   virtual bool InProbation() const override { return m_inProbation; }
   virtual bool IsFakeEntry() const override { return m_isFakeEntry; }
   virtual bool IsPyramidModel() const override { return m_pyramidModel; }
   virtual bool MandatoryFlipExit() const override { return m_mandatoryFlipExit; }
   virtual void ResetMandatoryFlipExit() override { m_mandatoryFlipExit = false; }
   virtual double ProbationLotSize() const override { return (m_inProbation || m_isFakeEntry) ? m_probationLots : 0.0; }

   virtual void OnBasketClosed(ENUM_SIGNAL closedDir) override
     {
      m_inProbation = false;
      m_probationBars = 0;
      m_isFakeEntry = false;
      m_pyramidModel = false;
      m_pastImpulseOk = false;
      m_pastEmaAligned = false;
      m_pastAdxOk = false;
      m_pastDirCount = 0;
      m_flipMid = 0.0;
      m_probationLots = 0.0;
      m_mandatoryFlipExit = false;
     }

   virtual void SetAddsOverride(string v) override
     {
      if(v == "off" || v == "on" || v == "")
        {
         if(v != m_addsOverride && v != "" && m_addsEligible)
            Print(m_id + ": pyramid adds -> ", v == "off" ? "OFF (pure ride)" : "ON");
         m_addsOverride = v;
        }
     }

   bool SrEnforced()
     {
      if(m_srOverride == "off") return false;
      if(m_srOverride == "on")  return true;
      return m_srConfirm;
     }

   virtual void SetSrOverride(string v) override
     {
      if(v == "off" || v == "on" || v == "")
        {
         if(v != m_srOverride && v != "")
            Print(m_id + ": S/R Wall agreement -> ",
                  v == "off" ? "CHECK ONLY (will not block)" : "ENFORCING");
         m_srOverride = v;
        }
     }

   virtual void SetSrConfirm(bool confirm) override
     {
      m_srConfirm = confirm;
     }

   virtual string Id() { return m_id; }
   virtual ENUM_TIMEFRAMES TradeTf() { return m_tf; }
   virtual int LastRsiAgree() const { return m_lastRsiAgree; }
   virtual int    LastSrAgree() const { return m_lastSrAgree; }
   virtual string LastSrTier()  const { return m_lastSrTier; }
   virtual ENUM_SIGNAL LastRawSignal() const override { return m_lastRawSignal; }
   virtual string      LastRefusalReason() const override { return m_lastRefusalReason; }
   virtual ENUM_SIGNAL TrendDirection() const override
     {
      if(m_trend == 0) return SIGNAL_BUY;
      if(m_trend == 1) return SIGNAL_SELL;
      return SIGNAL_NONE;
     }
   // Hand this lane the EA's shared zone engine. Called once from OnInit.
   void SetSrZones(CSrZoneSet *zones, string tiers, double roomAtr)
     { m_srZones = zones; m_srTiers = tiers; m_srRoomAtr = roomAtr; }

   bool EvaluateHtfGate(int wanted, double px)
     {
      bool htfOk = HtfAgrees(wanted, px);
      m_lastHtfAgree = htfOk ? 1 : 0;
      if(!htfOk && !HtfEnforced())
         Print(m_id + ": ", (wanted == SIGNAL_BUY ? "BUY" : "SELL"),
               " — ", EnumToString(m_htfTf), " DISAGREES but the tape is trending, so the check does not block; entering anyway");
      else if(!htfOk && HtfEnforced())
         Print(m_id + ": ", (wanted == SIGNAL_BUY ? "BUY" : "SELL"),
               " — ", EnumToString(m_htfTf), " DISAGREES -> entering 0.02 probe anyway (2-bar Trade Model Selector will decide graduation)");
      return htfOk;
     }

   bool EvaluateEma200Gate(int wanted)
     {
      bool e200Ok = Ema200Agrees(wanted);
      m_lastEma200Agree = e200Ok ? 1 : 0;
      if(!e200Ok)
         PrintFormat("%s: %s — EMA200 DISAGREES (price %s vs EMA200 %s) -> taking trade with MINIMIZED ratio (0.5x risk, 1.0R target)",
                     m_id, (wanted == SIGNAL_BUY ? "BUY" : "SELL"),
                     DoubleToString(m_confirmClose, 2),
                     DoubleToString(m_confirmEma200, 2));
      else
         PrintFormat("%s: %s — EMA200 AGREES (price %s vs EMA200 %s) -> normal ratio (1.0x risk, 1.0R target)",
                     m_id, (wanted == SIGNAL_BUY ? "BUY" : "SELL"),
                     DoubleToString(m_confirmClose, 2),
                     DoubleToString(m_confirmEma200, 2));
      return e200Ok;
     }

   bool EvaluateRsiGate(int wanted)
     {
      if(m_confirmRsi < 0)
        {
         m_lastRsiAgree = -1;
         return true;
        }
      m_lastRsiAgree = (wanted == SIGNAL_BUY) ? (m_confirmRsi < 70.0 ? 1 : 0) : (m_confirmRsi > 30.0 ? 1 : 0);
      if(m_lastRsiAgree == 0 && !RsiEnforced())
         Print(m_id + ": ", (wanted == SIGNAL_BUY ? "BUY" : "SELL"),
               " — RSI(14) at ", DoubleToString(m_confirmRsi, 1),
               " DISAGREES (", (wanted == SIGNAL_BUY ? ">=70 overbought" : "<=30 oversold"),
               ") but the check is report-only; entering anyway");
      else if(m_lastRsiAgree == 0 && RsiEnforced())
         Print(m_id + ": ", (wanted == SIGNAL_BUY ? "BUY" : "SELL"),
               " — RSI(14) at ", DoubleToString(m_confirmRsi, 1),
               " DISAGREES -> entering 0.02 probe anyway (2-bar Trade Model Selector will decide graduation)");
      return (m_lastRsiAgree == 1);
     }

   bool EvaluateSrGate(int wanted, double px)
     {
      m_lastSrAgree = -1;
      m_lastSrTier = "";
      if(m_srZones == NULL) return true;
      double atrVal = GetSafeAtr(1);
      double room = (atrVal > 0.0) ? m_srRoomAtr * atrVal : 0.0;
      m_lastSrAgree = m_srZones.Verdict(wanted, px, room, m_srTiers, m_lastSrTier);
      if(m_lastSrAgree == 0)
        {
         // Option B S/R Modulator: never hard-block fresh HalfTrend flips;
         // enter at 0.65x probe size (0.02 on 0.03) when SrEnforced(), and let
         // Stage 5 H4 pyramid guard protect heavy adds until price clears the wall.
         PrintFormat("%s: %s near S/R wall (%s within %.2f ATR) — %s",
                     m_id, (wanted == SIGNAL_BUY ? "BUY" : "SELL"), m_lastSrTier, m_srRoomAtr,
                     SrEnforced() ? "entering 0.65x probe" : "entering full size");
        }
      return true;
     }

   virtual void OnEntryRejected(ENUM_SIGNAL dir) override
     {
      m_fired = false;
      if(m_reentryCount > 0)
        {
         m_reentryCount--;
         GlobalVariableSet(ReentryCountKey(), (double)m_reentryCount);
        }
     }

   // Marks the current wave as deferred by Stage 7 VP (inside VA / HVN) so Stage 4.1
   // CheckSrBlockClearance stays armed to enter once price clears the VA (within max chase).
   virtual void MarkVpDeferred(ENUM_SIGNAL dir) override
     {
      if(m_waveId <= 0 || (dir != SIGNAL_BUY && dir != SIGNAL_SELL)) return;
      m_srBlocked     = true;
      m_srBlockedDir  = dir;
      m_srBlockedWave = m_waveId;
      m_fired         = true;
      GlobalVariableSet(SrBlockedKey(),     1.0);
      GlobalVariableSet(SrBlockedWaveKey(), (double)m_waveId);
      GlobalVariableSet(SrBlockedDirKey(),  (double)dir);
     }

   void SetSrClearanceMaxChase(double maxChaseAtr) { m_srClearanceMaxChaseAtr = maxChaseAtr; }

   // Module 1: Primary 0.03 Flip Entry & EMA55 Crossover Latch (CFlipEntryModule)
   ENUM_SIGNAL EvaluateFlipSignal()
     {
      if(m_fired || m_confirmShift == 0) return SIGNAL_NONE;
      m_lastRawSignal = (m_trend == 0) ? SIGNAL_BUY : SIGNAL_SELL;
      int wanted = m_lastRawSignal;

      // Confluence Gate Checks
      EvaluateHtfGate(wanted, m_confirmClose);
      bool ema200Ok = EvaluateEma200Gate(wanted);
      if(!ema200Ok && Ema200Enforced())
        {
         m_lastRefusalReason = "EMA200 counter-trend";
         PrintFormat("%s: [Module 1: FlipEntry] ⛔ %s BLOCKED by EMA200 (price %.2f vs EMA200 %.2f)",
                     m_id, (wanted == SIGNAL_BUY ? "BUY" : "SELL"), m_confirmClose, m_confirmEma200);
         return SIGNAL_NONE;
        }
      EvaluateRsiGate(wanted);
      bool srGateOk = EvaluateSrGate(wanted, m_confirmClose);

      return CFlipEntryModule::EvaluateFlipEntry(
         srGateOk, m_trend, m_confirmClose, m_waveId, m_id, m_emaLen, m_emaConfirmed,
         m_lastSrTier, m_srRoomAtr,
         SrBlockedKey(), SrBlockedWaveKey(), SrBlockedDirKey(),
         m_fired, m_srBlocked, m_srBlockedDir, m_srBlockedWave, m_lastRefusalReason);
     }

   virtual bool EmaConfirmed() override
     {
      return CFlipEntryModule::CheckLiveEma55Crossover(
         m_trend, m_tf, GetSafeEma(0), GetSafeEma(1), m_id, m_emaLen, m_waveId, m_emaConfirmed);
     }
   virtual long   WaveId() const override          { return m_waveId; }
   virtual double WaveOriginPrice() const override { return m_confirmClose; }
   virtual int    HtAmplitude() const override     { return m_amplitude; }
   void           SetEmaGate(bool enabled, int maxBars = 4) { m_emaGateEnabled = enabled; if(maxBars > 0) m_emaGateMaxBars = maxBars; }
   double         BarWeight() const { return m_barWeight; }
   bool           SetBarWeight(double w)
     {
      double cw = MathMax(0.50, MathMin(1.00, w));
      if(MathAbs(m_barWeight - cw) < 0.0001) return false;
      m_barWeight = cw;
      m_trend = -1;
      m_rawTrend = -1;
      m_lastProcessed = 0;
      return true;
     }
   virtual double GetEma55(int shift = 1) override { return GetSafeEma(shift); }
   virtual bool   PendingCounterFlip() const override { return m_pendingFlip; }
   virtual int    PendingFlipBars() const override    { return m_pendingBars; }
   virtual string PendingFlipTag() const override
     {
      if(!m_pendingFlip) return "";
      string pdir = (m_rawTrend == 0) ? "BUY" : "SELL";
      if(m_pendingTouchedEma)
         return StringFormat("PROBE %s EMA-WAIT", pdir);
      return StringFormat("PROBE %s %d/%d", pdir, m_pendingBars, m_emaGateMaxBars);
     }
   virtual bool   ConsumeFakeFlipRecovery(ENUM_SIGNAL &outDir) override
     {
      outDir = SIGNAL_NONE;
      if(m_fakeFlipRecoveryConsumed || m_fakeFlipRecoveredBar == 0) return false;
      m_fakeFlipRecoveryConsumed = true;
      if(m_trend != 0 && m_trend != 1) return false;
      outDir = (m_trend == 0) ? SIGNAL_BUY : SIGNAL_SELL;
      return true;
     }

   virtual void SetSrClearanceFlags(bool waveGuard, bool stopIntact, bool srClear) override
     {
      m_plSrWaveGuard  = waveGuard;
      m_plSrStopIntact = stopIntact;
      m_plSrClear      = srClear;
     }

   virtual void SetReentryFlags(bool capLimit, bool cooldown, bool ema55Hold, bool dirEma21,
                                bool trigEma21Pullback, bool trigSrBounce, bool h4Wall) override
     {
      m_plReCap          = capLimit;
      m_plReCooldown     = cooldown;
      m_plReEma55Hold    = ema55Hold;
      m_plReDirEma21     = dirEma21;
      m_plReTrigEma21    = trigEma21Pullback;
      m_plReTrigSrBounce = trigSrBounce;
      m_plReH4Wall       = h4Wall;
     }

   virtual void SetCatchupFlags(bool enabled, bool notStopped, bool maxAge, bool stopIntact) override
     {
      m_plCatchupEnabled    = enabled;
      m_plCatchupNotStopped = notStopped;
      m_plCatchupMaxAge     = maxAge;
      m_plCatchupStopIntact = stopIntact;
     }

   virtual double GetEma21(int shift = 1) override  { return GetSafeEma21(shift); }
   virtual double GetEma200(int shift = 1) override { return GetSafeEma200(shift); }
   virtual double GetRsi(int shift = 1) override    { return GetSafeRsi(shift); }

   // Module 2: Continuous Same-Wave & S/R Re-Entry (CReentryModule)
   virtual ENUM_SIGNAL CheckBlockClearance(double currentPx, double atrVal, double &outSl) override
     {
      if(m_trend != 0 && m_trend != 1) { outSl = 0.0; return SIGNAL_NONE; }
      ENUM_SIGNAL wanted = (m_trend == 0) ? SIGNAL_BUY : SIGNAL_SELL;
      double waveStopPx = StopPrice(wanted);
      double effAtr = (atrVal > 0.0) ? atrVal : GetSafeAtr(1);
      return CReentryModule::CheckSrBlockClearance(
         m_id, m_trend, m_waveId, currentPx, effAtr, waveStopPx,
         m_srZones, SrEnforced(), m_srRoomAtr, m_srTiers,
         ActiveWaveKey(), LastStoppedWaveKey(), SrReentryArmedKey(), SrBlockedKey(),
         SrBlockedWaveKey(),
         m_srBlocked, m_srBlockedDir, m_srBlockedWave,
         m_fired, m_lastRawSignal, m_lastRefusalReason, outSl,
         m_plSrWaveGuard, m_plSrStopIntact, m_plSrClear,
         m_confirmClose, m_srClearanceMaxChaseAtr);
     }

   virtual ENUM_SIGNAL CheckTrendContinuousReentry(datetime lastExitTime, double &outSl) override
     {
      if(m_waveId <= 0 || (m_trend != 0 && m_trend != 1)) { outSl = 0.0; return SIGNAL_NONE; }
      ENUM_SIGNAL wanted = (m_trend == 0) ? SIGNAL_BUY : SIGNAL_SELL;
      double waveStopPx = StopPrice(wanted);
      return CReentryModule::CheckSameWaveReentry(
         m_id, m_tf, m_trend, m_waveId, lastExitTime, waveStopPx, GetSafeEma(1), GetSafeEma21(1),
         m_srZones, SrEnforced(), m_srRoomAtr, m_srTiers, GetSafeAtr(1), ReentryCountKey(),
         m_reentryCount, m_emaConfirmed, m_fired,
         m_lastRawSignal, m_lastRefusalReason, outSl,
         m_plReCap, m_plReCooldown, m_plReEma55Hold, m_plReDirEma21,
         m_plReTrigEma21, m_plReTrigSrBounce, m_plReH4Wall);
     }

   virtual ENUM_SIGNAL CheckWaveReentry(long lastStoppedWave, datetime lastSlTime, double &outSl) override
     {
      return CheckTrendContinuousReentry(lastSlTime, outSl);
     }

   virtual ENUM_SIGNAL Evaluate()
     {
      m_lastRawSignal = SIGNAL_NONE;
      m_lastRefusalReason = "";
      datetime closed = iTime(_Symbol, m_tf, 1);
      if(closed == 0 || closed == m_lastProcessed) return SIGNAL_NONE;
      if(m_lastProcessed == 0)
        {
         int avail = Bars(_Symbol, m_tf) - m_amplitude - 2;
         int from = MathMin(m_warmupBars, MathMax(avail, 1));
         m_prevPaintBar = 0; m_prevHt = 0; m_prevEma = 0;
         m_prevEma9 = 0; m_prevEma21 = 0; m_prevEma200 = 0;
         double warmEma[];
         bool haveWarmEma = ComputeDirectEmaSeries(from, warmEma);
         int warmSz = ArraySize(warmEma);
         for(int s = from; s >= 1; s--)
            ProcessClosedBar(s, (haveWarmEma && s < warmSz) ? warmEma[s] : 0.0);   // oldest -> newest

         // this trend's entry already confirmed during the gap: normally a
         // stale entry (suppress, wait for the next flip) — unless the
         // catch-up guards say the thesis is still intact right now, in
         // which case m_fired stays false and the first Evaluate() below
         // emits the signal through the normal gate path.
         if(m_confirmShift != 0)
           {
            if(!CatchupOk())
               m_fired = true;
           }
         else if(m_signalDead || m_barsSinceFlip >= m_confirm)
            m_fired = true;   // decided (dead) or past the window -> nothing to enter
        }
      else
        {
         int tfSec = PeriodSeconds(m_tf);
         int lastIdx = iBarShift(_Symbol, m_tf, m_lastProcessed, false);
         // If bars were missed mid-session (e.g. internet outage / terminal freeze),
         // replay the missed closed bars oldest -> newest and run CatchupOk() if
         // a signal confirmed during the gap, matching OnInit() recovery.
         if(tfSec > 0 && (long)(closed - m_lastProcessed) > (long)tfSec && lastIdx > 2)
           {
            int replayFrom = MathMin(lastIdx - 1, m_warmupBars);
            for(int s = replayFrom; s >= 1; s--) ProcessClosedBar(s);
            if(m_confirmShift != 0 && !m_fired)
              {
               if(!CatchupOk())
                  m_fired = true;
              }
            else if(m_signalDead || m_barsSinceFlip >= m_confirm)
               m_fired = true;
           }
         else
           {
            ProcessClosedBar(1);
           }
         GlobalVariableSet(LastLiveKey(), (double)(long)closed);
        }
      m_lastProcessed = closed;

      // Sole Entry Module: Primary HalfTrend Flip + Candle Close on trend side of EMA
      return EvaluateFlipSignal();
     }

   virtual bool ConditionStillTrue(ENUM_SIGNAL dir)
     {
      double emaVal = GetSafeEma(1);
      if(emaVal <= 0.0) return false;
      double close = iClose(_Symbol, m_tf, 1);
      double open1 = iOpen(_Symbol, m_tf, 1);
      double high1 = iHigh(_Symbol, m_tf, 1);
      double low1  = iLow(_Symbol, m_tf, 1);
      double atr   = GetSafeAtr(1);
      double oppWick = (dir == SIGNAL_BUY) ? (high1 - close) : (close - low1);
      bool dirCandle = (dir == SIGNAL_BUY) ? (close > open1) : (close < open1);
      bool wickOk = (atr <= 0.0) || (oppWick < 0.75 * atr);
      if(dir == SIGNAL_BUY)  return m_trend == 0 && close > emaVal && dirCandle && wickOk;
      if(dir == SIGNAL_SELL) return m_trend == 1 && close < emaVal && dirCandle && wickOk;
      return false;
     }

   // Initial hard broker Stop Loss: 1.75 x ATR(14) on Gold, 2.00 x ATR(14) on Bitcoin (Module 1: CFlipEntryModule).
   virtual double StopPrice(ENUM_SIGNAL dir)
     {
      double mult = (m_stopBufferAtr > 0.0) ? m_stopBufferAtr
                  : ((StringFind(_Symbol, "BTC") >= 0) ? 2.00 : 1.75);
      return CFlipEntryModule::CalcInitialBrokerStop(dir, GetSafeAtr(1), m_confirmClose, m_tf, mult);
     }

   virtual void ClearPaint()
     {
      ObjectsDeleteAll(0, "xau_ht_");
      ObjectsDeleteAll(0, "xau_ht_raw_");
      ObjectsDeleteAll(0, "xau_ht4_");
      ObjectsDeleteAll(0, "xau_ema_");
      ObjectsDeleteAll(0, "xau_ema9_");
      ObjectsDeleteAll(0, "xau_ema21_");
      ObjectsDeleteAll(0, "xau_ema34_");
      ObjectsDeleteAll(0, "xau_ema200_");
      ChartRedraw();
     }

   static bool IsIndicatorSegName(string name)
     {
      return (StringFind(name, "xau_ht_") == 0 ||
              StringFind(name, "xau_ht_raw_") == 0 ||
              StringFind(name, "xau_ema_") == 0 ||
              StringFind(name, "xau_ema9_") == 0 ||
              StringFind(name, "xau_ema21_") == 0 ||
              StringFind(name, "xau_ema34_") == 0 ||
              StringFind(name, "xau_ema200_") == 0);
     }

   void PurgeCorruptLines()
     {
      int maxGapSec = PeriodSeconds(m_tf) * 4;
      int total = ObjectsTotal(0, 0, OBJ_TREND);
      for(int i = total - 1; i >= 0; i--)
        {
         string name = ObjectName(0, i, 0, OBJ_TREND);
         if(IsIndicatorSegName(name))
           {
            datetime t1 = (datetime)ObjectGetInteger(0, name, OBJPROP_TIME, 0);
            datetime t2 = (datetime)ObjectGetInteger(0, name, OBJPROP_TIME, 1);
            if(t1 >= t2 || (t2 - t1) > maxGapSec)
              {
               ObjectDelete(0, name);
              }
           }
        }
     }

   // Pure paint-only history replay using strictly LOCAL state variables.
   // NEVER mutates live strategy members (m_trend, m_fired, m_waveId, m_reentryCount, etc.)
   // so EnsurePainted()/EnablePaint() can never reset m_fired or re-fire a stale HalfTrend flip.
   void RepaintHistory()
     {
      if(!m_paint) return;
      ClearPaint(); // Always wipe all existing segments before replaying history!
      int avail = Bars(_Symbol, m_tf) - m_amplitude - 2;
      int from = MathMin(m_warmupBars, MathMax(avail, 1));
      int maxGapSec = PeriodSeconds(m_tf) * 4;

      int      lTrend = -1, lRawTrend = -1, lNextTrend = 0, lPendBars = 0;
      bool     lPendFlip = false, lPendTouched = false;
      double   lMaxLow = 0.0, lMinHigh = 0.0, lEffHt = 0.0;
      datetime lPrevBar = 0;
      double   lPrevHt = 0.0, lPrevEma = 0.0, lPrevEma9 = 0.0, lPrevEma21 = 0.0, lPrevEma200 = 0.0;

      double emaSeries[];
      bool   haveEmaSeries = ComputeDirectEmaSeries(from, emaSeries);
      int    emaSz = ArraySize(emaSeries);

      for(int s = from; s >= 1; s--)
        {
         double hi[], lo[], cl[];
         if(CopyHigh(_Symbol, m_tf, s, m_amplitude, hi) != m_amplitude) continue;
         if(CopyLow(_Symbol, m_tf, s, m_amplitude, lo)  != m_amplitude) continue;
         if(CopyClose(_Symbol, m_tf, s, 1, cl) != 1) continue;

         double highPrice = hi[ArrayMaximum(hi)];
         double lowPrice  = lo[ArrayMinimum(lo)];
         double highma = 0.0, lowma = 0.0;
         if(m_amplitude == 2 && MathAbs(m_barWeight - 0.50) > 0.0001)
           {
            highma = (1.0 - m_barWeight) * hi[0] + m_barWeight * hi[1];
            lowma  = (1.0 - m_barWeight) * lo[0] + m_barWeight * lo[1];
           }
         else
           {
            for(int i = 0; i < m_amplitude; i++) { highma += hi[i]; lowma += lo[i]; }
            highma /= m_amplitude;
            lowma  /= m_amplitude;
           }
         double barOpen  = iOpen(_Symbol, m_tf, s);
         double barHigh  = iHigh(_Symbol, m_tf, s);
         double barLow   = iLow(_Symbol, m_tf, s);
         double close    = cl[0];
         double prevLow  = iLow(_Symbol, m_tf, s + 1);
         double prevHigh = iHigh(_Symbol, m_tf, s + 1);
         double emaVal   = (haveEmaSeries && s < emaSz && emaSeries[s] > 0.0) ? emaSeries[s] : GetSafeEma(s);

         bool lSeeded = false, lConf = false, lCrossed = false, lBypassed = false;
         int  lConfBars = 0;
         StepHalfTrendBar(highPrice, lowPrice, highma, lowma, barOpen, barHigh, barLow, close,
                          prevLow, prevHigh, emaVal, (emaVal > 0.0), lRawTrend, lTrend, lNextTrend,
                          lMaxLow, lMinHigh, lEffHt, lPendFlip, lPendBars, lPendTouched,
                          lSeeded, lConf, lCrossed, lConfBars, lBypassed);

         datetime bt = iTime(_Symbol, m_tf, s);
         if(bt == 0) continue;
         // Compute full HalfTrend warmup for bit-identical trend state, but create
         // chart objects for the most recent 100 bars (~1 day on M15) to keep Wine CPU low.
         if(s > 100) continue;
         if(lPrevBar != 0 && (lPrevBar >= bt || (bt - lPrevBar) > maxGapSec))
           {
            lPrevBar = 0; lPrevHt = 0.0; lPrevEma = 0.0;
            lPrevEma9 = 0.0; lPrevEma21 = 0.0; lPrevEma200 = 0.0;
           }

         double ht = (lEffHt > 0.0) ? lEffHt : ((lTrend == 0) ? lMaxLow : lMinHigh);
         color htClr = (lTrend == 0) ? C'30,144,255' : C'255,69,0';
         DrawSeg("xau_ht_", lPrevBar, lPrevHt, bt, ht, htClr, 2, STYLE_SOLID, false);

         if(emaVal > 0.0)
            DrawSeg("xau_ema_", lPrevBar, lPrevEma, bt, emaVal, C'245,197,66', 2);

         double buf[];
         if(m_showEma9 && CopyBuffer(m_ema9Handle, 0, s, 1, buf) == 1 && buf[0] > 0.0 && buf[0] != EMPTY_VALUE)
           {
            DrawSeg("xau_ema9_", lPrevBar, lPrevEma9, bt, buf[0], C'136,136,136', 1, STYLE_DOT);
            lPrevEma9 = buf[0];
           }
         if(m_showEma21 && CopyBuffer(m_ema21Handle, 0, s, 1, buf) == 1 && buf[0] > 0.0 && buf[0] != EMPTY_VALUE)
           {
            DrawSeg("xau_ema21_", lPrevBar, lPrevEma21, bt, buf[0], C'61,141,161', 1, STYLE_SOLID);
            lPrevEma21 = buf[0];
           }
         if(CopyBuffer(m_ema200Handle, 0, s, 1, buf) == 1 && buf[0] > 0.0 && buf[0] != EMPTY_VALUE)
           {
            DrawSeg("xau_ema200_", lPrevBar, lPrevEma200, bt, buf[0], C'167,139,250', 1, STYLE_SOLID);
            lPrevEma200 = buf[0];
           }

         lPrevBar   = bt;
         lPrevHt    = ht;
         if(emaVal > 0.0) lPrevEma = emaVal;
        }

      // Sync paint chain anchor to the latest painted closed bar so live PaintBar() continues seamlessly
      m_prevPaintBar = lPrevBar;
      m_prevHt       = lPrevHt;
      m_prevEma      = lPrevEma;
      m_prevEma9     = lPrevEma9;
      m_prevEma21    = lPrevEma21;
      m_prevEma200   = lPrevEma200;
      if(lPrevBar > 0) m_didInitialRepaint = true;
      ChartRedraw(0);
     }

   virtual void EnsurePainted() override
     {
      if(!m_paint) return;
      // Check bar 2 (or bar 1 once processed) so we don't repaint redundantly in the split-second before Evaluate()
      datetime checkBar = (m_lastProcessed > 0) ? m_lastProcessed : iTime(_Symbol, m_tf, 1);
      if(checkBar <= 0) return;
      string htName    = "xau_ht_"     + (string)(long)checkBar;
      string emaName   = "xau_ema_"    + (string)(long)checkBar;
      bool hasRecentHt    = (ObjectFind(0, htName) >= 0);
      bool hasRecentEma   = (ObjectFind(0, emaName) >= 0);
      if(!m_didInitialRepaint || !hasRecentHt || !hasRecentEma)
        {
         RepaintHistory();
        }
     }

   // Reset the paint-chain start point and immediately paint historical bars
   // whenever painting is (re)enabled, so chart indicators appear instantly.
   virtual void EnablePaint(bool on) override
     {
      CStrategy::EnablePaint(on);
      if(on)
        {
         m_prevPaintBar = 0; m_prevHt = 0; m_prevEma = 0;
         m_prevEma9 = 0; m_prevEma21 = 0; m_prevEma200 = 0;
         RepaintHistory();
        }
     }
  };
#endif
