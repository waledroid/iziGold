// WaveInfoModule.mqh — Central Wave Info Store (Single Authoritative Source of Truth).
// Pure facts & lifecycle tracking ONLY — contains ZERO entry, wait, exit, or order logic.
// Publishes typed wave lifecycle events onto CModuleBus so subscriber modules
// (DecisionManager, ExitManager, PyramidManager, VisualsModule) react automatically.
#ifndef IZIWAVE_CORE_WAVE_INFO_MODULE_MQH
#define IZIWAVE_CORE_WAVE_INFO_MODULE_MQH

#include <iziWave/Core/ModuleBus.mqh>
#include <iziWave/SrZones.mqh>

class CWaveInfoModule
  {
private:
   SWaveState  m_state;
   SWaveRecord m_history[WAVE_HISTORY_CAP]; // 0 = most recent completed wave, 4 = oldest
   int         m_historyCount;
   CModuleBus *m_bus;
   double      m_h4RoomAtr;          // Opposing H4 wall proximity radius (default 0.30 ATR)
   double      m_maxWaveMaeAtr;      // Bar-scanned MAE invalidation threshold (1.75 Gold / 2.00 BTC)
   double      m_chopProbeThresh;    // Prior-3-waves chopRatio < 0.25 -> chop probe regime
   double      m_btcDeadChopThresh;  // BTC prior-3-waves chopRatio < 0.08 -> dead chop box (0.08-0.15 enters 0.65x probe)
   int         m_localChopBars;      // Local bar-window length for efficiency ratio (default 16 M15 bars = 4h)
   double      m_localChopEffThresh; // Local efficiency |C1 - C16| / sum(ranges) < 0.25 -> local chop
   double      m_localChopAdxMax;    // Local chop ADX ceiling (< 20.0)
   long        m_lastHistWaveId;     // Cache key: waveId for prior-wave history replay
   datetime    m_lastScanBar;        // Cache key: latest closed bar scanned
   bool        m_htEmaGateEnabled;   // Parked: set true to restore EMA50 + 4-bar gated HalfTrend wave history

   void PushHistoryNewest(const SWaveRecord &rec)
     {
      int lim = MathMin(m_historyCount, WAVE_HISTORY_CAP - 1);
      for(int i = lim; i >= 1; i--)
         m_history[i] = m_history[i - 1];
      m_history[0] = rec;
      if(m_historyCount < WAVE_HISTORY_CAP) m_historyCount++;
     }

   void ArchiveOutgoingWave(datetime endTime, double endPx)
     {
      if(m_state.waveId <= 0 || (m_state.dir != SIGNAL_BUY && m_state.dir != SIGNAL_SELL))
         return;
      SWaveRecord rec;
      rec.Reset();
      rec.waveId          = m_state.waveId;
      rec.dir             = m_state.dir;
      rec.startTime       = m_state.startTime;
      rec.endTime         = endTime;
      rec.swingStartTime  = m_state.swingStartTime;
      rec.swingStartPrice = m_state.swingStartPrice;
      rec.originPrice     = m_state.originPrice;
      rec.peakPrice       = m_state.peakPrice;
      rec.endPrice        = endPx;
      rec.highPrice       = (m_state.dir == SIGNAL_BUY) ? m_state.peakPrice : m_state.worstPrice;
      rec.lowPrice        = (m_state.dir == SIGNAL_BUY) ? m_state.worstPrice : m_state.peakPrice;
      rec.highTime        = (m_state.dir == SIGNAL_BUY) ? m_state.peakTime : endTime;
      rec.lowTime         = (m_state.dir == SIGNAL_SELL) ? m_state.peakTime : endTime;
      rec.barsTotal       = MathMax(1, m_state.barsAlive);
      rec.atrAtStart      = m_state.atrAtStart;
      rec.totalTravelAtr  = m_state.wavePeakTravelAtr;
      rec.mfeAtr          = m_state.waveMfeAtr;
      rec.maeAtr          = m_state.waveMaeAtr;
      rec.confluenceScore = m_state.confluenceScore;
      rec.category        = m_state.category;
      PushHistoryNewest(rec);

      PrintFormat("WaveInfo: [ARCHIVE] %s #%I64d cat=%s bars=%d swing=%.2f->peak=%.2f (%.2f ATR) MFE=%.2f MAE=%.2f conf=%d/4",
                  SignalToString(rec.dir), rec.waveId, CategoryToString(rec.category), rec.barsTotal,
                  rec.swingStartPrice, rec.peakPrice, rec.totalTravelAtr, rec.mfeAtr, rec.maeAtr, rec.confluenceScore);

      if(m_bus != NULL)
         m_bus.EmitSimple(EVT_WAVE_ARCHIVED, "wave_info", rec.dir, rec.waveId, rec.peakPrice,
                          rec.totalTravelAtr, CategoryToString(rec.category), "wave archived");
     }

   void ScanCurrentWaveBars(ENUM_TIMEFRAMES tf, long wid, ENUM_SIGNAL dir, double originPx, double effAtr)
     {
      if(wid <= 0 || originPx <= 0.0 || effAtr <= 0.0) return;
      int startShift = iBarShift(_Symbol, tf, (datetime)wid, false);
      if(startShift < 1) return;
      if(startShift > 120) startShift = 120;

      double   bestPx   = originPx;
      datetime bestTime = (datetime)wid;
      double   worstPx  = originPx;
      // Exclude the flip bar itself (originPx is its close; pre-close range must not fake MAE)
      for(int s = startShift - 1; s >= 1; s--)
        {
         double h = iHigh(_Symbol, tf, s);
         double l = iLow(_Symbol, tf, s);
         datetime bt = iTime(_Symbol, tf, s);
         if(h <= 0.0 || l <= 0.0) continue;
         if(dir == SIGNAL_BUY)
           {
            if(h > bestPx)  { bestPx  = h; bestTime = bt; }
            if(l < worstPx) { worstPx = l; }
           }
         else
           {
            if(l < bestPx)  { bestPx  = l; bestTime = bt; }
            if(h > worstPx) { worstPx = h; }
           }
        }

      m_state.worstPrice = worstPx;
      if(dir == SIGNAL_BUY)
        {
         m_state.waveMfeAtr = MathMax(0.0, (bestPx - originPx) / effAtr);
         m_state.waveMaeAtr = MathMax(0.0, (originPx - worstPx) / effAtr);
         if(bestPx > m_state.peakPrice)
           {
            m_state.peakPrice = bestPx;
            m_state.peakTime  = bestTime;
           }
        }
      else
        {
         m_state.waveMfeAtr = MathMax(0.0, (originPx - bestPx) / effAtr);
         m_state.waveMaeAtr = MathMax(0.0, (worstPx - originPx) / effAtr);
         if(bestPx > 0.0 && (m_state.peakPrice <= 0.0 || bestPx < m_state.peakPrice))
           {
            m_state.peakPrice = bestPx;
            m_state.peakTime  = bestTime;
           }
        }
      bool wasInvalid = m_state.maeInvalidated;
      m_state.maeInvalidated = (m_state.waveMaeAtr >= m_maxWaveMaeAtr);
      if(!wasInvalid && m_state.maeInvalidated && m_bus != NULL)
         m_bus.EmitSimple(EVT_WAVE_INVALIDATED, "wave_info", dir, wid, worstPx,
                          m_state.waveMaeAtr, "MAE",
                          StringFormat("bar-scanned MAE %.2f >= %.2f ATR", m_state.waveMaeAtr, m_maxWaveMaeAtr));
     }

   void FallbackSwingStart(ENUM_TIMEFRAMES tf, int waveStartShift, ENUM_SIGNAL curDir)
     {
      double best = 0.0;
      datetime bt = (datetime)m_state.waveId;
      for(int s = waveStartShift; s <= waveStartShift + 6; s++)
        {
         if(curDir == SIGNAL_BUY)
           {
            double l = iLow(_Symbol, tf, s);
            if(l > 0.0 && (best <= 0.0 || l < best)) { best = l; bt = iTime(_Symbol, tf, s); }
           }
         else
           {
            double h = iHigh(_Symbol, tf, s);
            if(h > 0.0 && (best <= 0.0 || h > best)) { best = h; bt = iTime(_Symbol, tf, s); }
           }
        }
      if(best > 0.0)
        {
         m_state.swingStartPrice = best;
         m_state.swingStartTime  = bt;
        }
     }

   void ScanPriorWavesHistory(ENUM_TIMEFRAMES tf, int amp, long wid, ENUM_SIGNAL curDir, double effAtr)
     {
      if(wid <= 0 || wid == m_lastHistWaveId) return;
      m_lastHistWaveId = wid;
      m_state.priorChopRatio = 1.0;
      m_state.priorWaveCount = 0;
      m_state.priorChopProbe   = false;
      m_state.priorChopDead    = false;
      m_state.priorChopBoxHigh = 0.0;
      m_state.priorChopBoxLow  = 0.0;

      bool        hasPrevLive = (m_historyCount > 0 && m_history[0].waveId > 0);
      SWaveRecord prevLive    = m_history[0];

      int effAmp = (amp >= 1 && amp <= 20) ? amp : 2;
      int waveStartShift = iBarShift(_Symbol, tf, (datetime)wid, false);
      if(waveStartShift < 1) waveStartShift = 1;
      int avail = Bars(_Symbol, tf) - effAmp - 3;
      int fromShift = MathMin(waveStartShift + 180, avail);
      if(fromShift <= waveStartShift + effAmp + 2)
        {
         FallbackSwingStart(tf, waveStartShift, curDir);
         return;
        }

      int    lTrend = -1, lRawTrend = -1, lNext = 0, lPendBars = 0;
      bool   lPendFlip = false, lPendTouched = false;
      double lMaxLow = 0.0, lMinHigh = 0.0;
      int    lEmaH = m_htEmaGateEnabled ? iMA(_Symbol, tf, 50, 0, MODE_EMA, PRICE_CLOSE) : INVALID_HANDLE;

      SWaveRecord chron[WAVE_HISTORY_CAP];
      for(int z = 0; z < WAVE_HISTORY_CAP; z++) chron[z].Reset();
      int wCount = 0;

      bool        inWave     = false;
      ENUM_SIGNAL curWDir    = SIGNAL_NONE;
      datetime    curStartT  = 0, curEndT = 0, curHiT = 0, curLoT = 0;
      double      curStartC  = 0.0, curEndC = 0.0, curHi = 0.0, curLo = 0.0;
      int         curBars    = 0;

      for(int s = fromShift; s >= waveStartShift + 1; s--)
        {
         double hi[], lo[], cl[];
         if(CopyHigh(_Symbol, tf, s, effAmp, hi) != effAmp) continue;
         if(CopyLow(_Symbol, tf, s, effAmp, lo)  != effAmp) continue;
         if(CopyClose(_Symbol, tf, s, 1, cl) != 1) continue;

         double highPrice = hi[ArrayMaximum(hi)];
         double lowPrice  = lo[ArrayMinimum(lo)];
         double highma = 0.0, lowma = 0.0;
         for(int k = 0; k < effAmp; k++) { highma += hi[k]; lowma += lo[k]; }
         highma /= effAmp;
         lowma  /= effAmp;

         double   barO     = iOpen(_Symbol, tf, s);
         double   close    = cl[0];
         double   barH     = iHigh(_Symbol, tf, s);
         double   barL     = iLow(_Symbol, tf, s);
         datetime barT     = iTime(_Symbol, tf, s);
         double   prevLow  = iLow(_Symbol, tf, s + 1);
         double   prevHigh = iHigh(_Symbol, tf, s + 1);

         if(lRawTrend < 0)
           {
            lRawTrend = 0; lTrend = 0; lNext = 0;
            lPendFlip = false; lPendBars = 0; lPendTouched = false;
            lMaxLow = prevLow; lMinHigh = prevHigh;
            inWave    = true;
            curWDir   = SIGNAL_BUY;
            curStartT = barT; curEndT = barT;
            curStartC = close; curEndC = close;
            curHi     = barH; curHiT = barT;
            curLo     = barL; curLoT = barT;
            curBars   = 1;
            continue;
           }

         int prevT = lTrend;
         if(lNext == 1)
           {
            lMaxLow = MathMax(lowPrice, lMaxLow);
            if(highma < lMaxLow && close < prevLow)
              { lRawTrend = 1; lNext = 0; lMinHigh = highPrice; }
           }
         else
           {
            lMinHigh = MathMin(highPrice, lMinHigh);
            if(lowma > lMinHigh && close > prevHigh)
              { lRawTrend = 0; lNext = 1; lMaxLow = lowPrice; }
           }

         if(m_htEmaGateEnabled && lRawTrend != lTrend)
           {
            double emaBuf[];
            double e50 = (lEmaH != INVALID_HANDLE && CopyBuffer(lEmaH, 0, s, 1, emaBuf) == 1 && emaBuf[0] > 0.0 && emaBuf[0] != EMPTY_VALUE)
                         ? emaBuf[0] : 0.0;
            bool fullBodyCross = (e50 <= 0.0) ||
                                 (lRawTrend == 0 && barO > e50 && close > e50) ||
                                 (lRawTrend == 1 && barO < e50 && close < e50);
            bool barTouchedEma = (e50 > 0.0) &&
                                 ((lRawTrend == 0 && barH >= e50) ||
                                  (lRawTrend == 1 && barL <= e50));
            if(!lPendFlip)
              { lPendBars = 1; lPendTouched = barTouchedEma; }
            else
              { lPendBars++; if(barTouchedEma) lPendTouched = true; }
            if(fullBodyCross || (lPendBars > 4 && !lPendTouched))
              {
               lTrend = lRawTrend; lPendFlip = false; lPendBars = 0; lPendTouched = false;
              }
            else
               lPendFlip = true;
           }
         else
           {
            lPendFlip = false; lPendBars = 0; lPendTouched = false;
            if(!m_htEmaGateEnabled) lTrend = lRawTrend;
           }

         if(lTrend != prevT && inWave)
           {
            SWaveRecord done;
            done.Reset();
            done.waveId      = (long)curStartT;
            done.dir         = curWDir;
            done.startTime   = curStartT;
            done.endTime     = curEndT;
            done.originPrice = curStartC;
            done.endPrice    = curEndC;
            done.highPrice   = curHi;
            done.highTime    = curHiT;
            done.lowPrice    = curLo;
            done.lowTime     = curLoT;
            done.peakPrice   = (curWDir == SIGNAL_BUY) ? curHi : curLo;
            done.barsTotal   = curBars;
            if(effAtr > 0.0)
              {
               done.mfeAtr = (curWDir == SIGNAL_BUY) ? MathMax(0.0, (curHi - curStartC) / effAtr)
                                                     : MathMax(0.0, (curStartC - curLo) / effAtr);
               done.maeAtr = (curWDir == SIGNAL_BUY) ? MathMax(0.0, (curStartC - curLo) / effAtr)
                                                     : MathMax(0.0, (curHi - curStartC) / effAtr);
               done.totalTravelAtr = (curHi - curLo) / effAtr;
              }
            done.category = (done.totalTravelAtr < 1.0) ? WAVE_CAT_CHOP
                          : ((done.barsTotal <= 5 && done.totalTravelAtr >= 1.5) ? WAVE_CAT_IMPULSE : WAVE_CAT_TREND);

            if(wCount < WAVE_HISTORY_CAP)
               chron[wCount++] = done;
            else
              {
               for(int j = 0; j < WAVE_HISTORY_CAP - 1; j++) chron[j] = chron[j + 1];
               chron[WAVE_HISTORY_CAP - 1] = done;
              }

            curWDir   = (lTrend == 0) ? SIGNAL_BUY : SIGNAL_SELL;
            curStartT = barT; curEndT = barT;
            curStartC = close; curEndC = close;
            curHi     = barH; curHiT = barT;
            curLo     = barL; curLoT = barT;
            curBars   = 1;
           }
         else if(inWave)
           {
            curEndC = close;
            curEndT = barT;
            curBars++;
            if(barH > curHi) { curHi = barH; curHiT = barT; }
            if(barL < curLo) { curLo = barL; curLoT = barT; }
           }
        }

      if(inWave && curHi > 0.0 && curLo > 0.0)
        {
         SWaveRecord done;
         done.Reset();
         done.waveId      = (long)curStartT;
         done.dir         = curWDir;
         done.startTime   = curStartT;
         done.endTime     = curEndT;
         done.originPrice = curStartC;
         done.endPrice    = curEndC;
         done.highPrice   = curHi;
         done.highTime    = curHiT;
         done.lowPrice    = curLo;
         done.lowTime     = curLoT;
         done.peakPrice   = (curWDir == SIGNAL_BUY) ? curHi : curLo;
         done.barsTotal   = curBars;
         if(effAtr > 0.0)
           {
            done.mfeAtr = (curWDir == SIGNAL_BUY) ? MathMax(0.0, (curHi - curStartC) / effAtr)
                                                  : MathMax(0.0, (curStartC - curLo) / effAtr);
            done.maeAtr = (curWDir == SIGNAL_BUY) ? MathMax(0.0, (curStartC - curLo) / effAtr)
                                                  : MathMax(0.0, (curHi - curStartC) / effAtr);
            done.totalTravelAtr = (curHi - curLo) / effAtr;
           }
         done.category = (done.totalTravelAtr < 1.0) ? WAVE_CAT_CHOP
                       : ((done.barsTotal <= 5 && done.totalTravelAtr >= 1.5) ? WAVE_CAT_IMPULSE : WAVE_CAT_TREND);

         if(wCount < WAVE_HISTORY_CAP)
            chron[wCount++] = done;
         else
           {
            for(int j = 0; j < WAVE_HISTORY_CAP - 1; j++) chron[j] = chron[j + 1];
            chron[WAVE_HISTORY_CAP - 1] = done;
           }
        }

      m_historyCount = wCount;
      for(int i = 0; i < wCount; i++)
        {
         m_history[i] = chron[wCount - 1 - i];
         if(i + 1 < wCount)
           {
            SWaveRecord older = chron[wCount - 2 - i];
            m_history[i].swingStartPrice = (m_history[i].dir == SIGNAL_BUY) ? older.lowPrice : older.highPrice;
            m_history[i].swingStartTime  = (m_history[i].dir == SIGNAL_BUY) ? older.lowTime  : older.highTime;
            if(effAtr > 0.0 && m_history[i].swingStartPrice > 0.0)
               m_history[i].totalTravelAtr = (m_history[i].dir == SIGNAL_BUY)
                                             ? MathMax(0.0, (m_history[i].highPrice - m_history[i].swingStartPrice) / effAtr)
                                             : MathMax(0.0, (m_history[i].swingStartPrice - m_history[i].lowPrice) / effAtr);
           }
        }
      if(hasPrevLive && m_historyCount > 0 && m_history[0].waveId == prevLive.waveId)
        {
         m_history[0].confluenceScore = prevLive.confluenceScore;
         if(prevLive.atrAtStart > 0.0) m_history[0].atrAtStart = prevLive.atrAtStart;
        }

      if(m_historyCount > 0)
        {
         if(curDir == SIGNAL_BUY && m_history[0].lowPrice > 0.0)
           {
            m_state.swingStartPrice = m_history[0].lowPrice;
            m_state.swingStartTime  = m_history[0].lowTime;
           }
         else if(curDir == SIGNAL_SELL && m_history[0].highPrice > 0.0)
           {
            m_state.swingStartPrice = m_history[0].highPrice;
            m_state.swingStartTime  = m_history[0].highTime;
           }
        }
      if(m_state.swingStartPrice <= 0.0)
         FallbackSwingStart(tf, waveStartShift, curDir);

      double flipL   = iLow(_Symbol, tf, waveStartShift);
      double flipH   = iHigh(_Symbol, tf, waveStartShift);
      datetime flipT = iTime(_Symbol, tf, waveStartShift);
      if(curDir == SIGNAL_BUY && flipL > 0.0 && (m_state.swingStartPrice <= 0.0 || flipL < m_state.swingStartPrice))
        {
         m_state.swingStartPrice = flipL;
         m_state.swingStartTime  = flipT;
        }
      else if(curDir == SIGNAL_SELL && flipH > 0.0 && (m_state.swingStartPrice <= 0.0 || flipH > m_state.swingStartPrice))
        {
         m_state.swingStartPrice = flipH;
         m_state.swingStartTime  = flipT;
        }

      if(m_state.swingStartPrice > 0.0)
        {
         GlobalVariableSet(SwingPxKey(), m_state.swingStartPrice);
         GlobalVariableSet(SwingTmKey(), (double)m_state.swingStartTime);
        }

      m_state.priorWaveCount = m_historyCount;
      if(m_historyCount >= 3)
        {
         double sumRange = (m_history[0].highPrice - m_history[0].lowPrice)
                         + (m_history[1].highPrice - m_history[1].lowPrice)
                         + (m_history[2].highPrice - m_history[2].lowPrice);
         if(sumRange > 0.0)
            m_state.priorChopRatio = MathAbs(m_history[0].endPrice - m_history[2].originPrice) / sumRange;
         m_state.priorChopBoxHigh = MathMax(m_history[0].highPrice,
                                            MathMax(m_history[1].highPrice, m_history[2].highPrice));
         m_state.priorChopBoxLow  = MathMin(m_history[0].lowPrice,
                                            MathMin(m_history[1].lowPrice, m_history[2].lowPrice));
         m_state.priorChopProbe = (m_state.priorChopRatio < m_chopProbeThresh);
         bool isBtc = (StringFind(_Symbol, "BTC") >= 0);
         m_state.priorChopDead  = (isBtc && m_state.priorChopRatio < m_btcDeadChopThresh);
        }
      if(lEmaH != INVALID_HANDLE) IndicatorRelease(lEmaH);
     }

   // Local bar-window Kaufman close-to-close efficiency ratio over the last N closed bars:
   //   ER = |C[1] - C[N]| / sum(|C[i] - C[i+1]|)
   // Uses close-to-close path (unaffected by wick inflation or stale trends 2-3 waves ago)
   // while tracking the local N-bar [low, high] breakout box.
   void ScanLocalChopWindow(ENUM_TIMEFRAMES tf)
     {
      m_state.localChopRatio   = 1.0;
      m_state.localChopBoxHigh = 0.0;
      m_state.localChopBoxLow  = 0.0;
      int n = m_localChopBars;
      if(n < 4) return;
      double cl[], hi[], lo[];
      if(CopyClose(_Symbol, tf, 1, n, cl) != n) return;
      if(CopyHigh(_Symbol, tf, 1, n, hi)  != n) return;
      if(CopyLow(_Symbol, tf, 1, n, lo)   != n) return;
      double sumPath = 0.0;
      double boxHi = hi[0], boxLo = lo[0];
      for(int i = 0; i < n; i++)
        {
         if(i > 0) sumPath += MathAbs(cl[i] - cl[i - 1]);
         if(hi[i] > boxHi) boxHi = hi[i];
         if(lo[i] < boxLo) boxLo = lo[i];
        }
      if(sumPath > 0.0)
         m_state.localChopRatio = MathAbs(cl[n - 1] - cl[0]) / sumPath;
      m_state.localChopBoxHigh = boxHi;
      m_state.localChopBoxLow  = boxLo;
     }

   ENUM_WAVE_CATEGORY ClassifyCategory() const
     {
      if(m_state.waveId <= 0 || m_state.dir == SIGNAL_NONE)
         return WAVE_CAT_UNKNOWN;
      if(m_state.wavePeakTravelAtr >= 3.50 || (m_state.barsAlive >= 12 && m_state.pullbackAtr >= 0.80))
         return WAVE_CAT_EXHAUSTED;
      if(m_state.priorChopProbe || m_state.localChopActive ||
         (m_state.adxVal > 0.0 && m_state.adxVal < 18.0 && m_state.wavePeakTravelAtr < 1.25))
         return WAVE_CAT_CHOP;
      if(m_state.barsAlive <= 5 && m_state.wavePeakTravelAtr >= 1.50)
         return WAVE_CAT_IMPULSE;
      if(m_state.ema55Aligned && m_state.confluenceScore >= 3 && m_state.wavePeakTravelAtr >= 1.50)
         return WAVE_CAT_TREND;
      if(m_state.wavePeakTravelAtr < 1.00)
         return WAVE_CAT_CHOP;
      return WAVE_CAT_TREND;
     }

   string KeyPrefix() const
     {
      return "XAU_WE_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol + "_";
     }
   string WaveIdKey()   const { return KeyPrefix() + "WID"; }
   string PeakPxKey()   const { return KeyPrefix() + "PEAK"; }
   string AtrStartKey() const { return KeyPrefix() + "ATR0"; }
   string SwingPxKey()  const { return KeyPrefix() + "SWPX"; }
   string SwingTmKey()  const { return KeyPrefix() + "SWTM"; }

   void PersistFacts()
     {
      GlobalVariableSet(WaveIdKey(), (double)m_state.waveId);
      GlobalVariableSet(PeakPxKey(), m_state.peakPrice);
      if(m_state.atrAtStart > 0.0)
         GlobalVariableSet(AtrStartKey(), m_state.atrAtStart);
      if(m_state.swingStartPrice > 0.0)
        {
         GlobalVariableSet(SwingPxKey(), m_state.swingStartPrice);
         GlobalVariableSet(SwingTmKey(), (double)m_state.swingStartTime);
        }
     }

   void RestoreFactsIfSameWave(long wid)
     {
      if(wid <= 0) return;
      if((long)GlobalVariableGet(WaveIdKey()) == wid)
        {
         double pk = GlobalVariableGet(PeakPxKey());
         if(pk > 0.0) m_state.peakPrice = pk;
         double a0 = GlobalVariableGet(AtrStartKey());
         if(a0 > 0.0) m_state.atrAtStart = a0;
         double swp = GlobalVariableGet(SwingPxKey());
         if(swp > 0.0) m_state.swingStartPrice = swp;
         datetime swt = (datetime)(long)GlobalVariableGet(SwingTmKey());
         if(swt > 0) m_state.swingStartTime = swt;
        }
     }

   static double DefaultWaveMaeCap()
     {
      return (StringFind(_Symbol, "BTC") >= 0) ? 2.00 : 1.75;
     }

public:
   CWaveInfoModule()
      : m_historyCount(0),
        m_bus(NULL),
        m_h4RoomAtr(0.30),
        m_maxWaveMaeAtr(1.75),
        m_chopProbeThresh(0.25),
        m_btcDeadChopThresh(0.08),
        m_localChopBars(16),
        m_localChopEffThresh(0.25),
        m_localChopAdxMax(20.0),
        m_lastHistWaveId(0),
        m_lastScanBar(0),
        m_htEmaGateEnabled(false)
     {
      m_maxWaveMaeAtr = DefaultWaveMaeCap();
      m_state.Reset();
      for(int i = 0; i < WAVE_HISTORY_CAP; i++) m_history[i].Reset();
     }

   void Init(CModuleBus *bus, double h4RoomAtr = 0.30)
     {
      m_bus               = bus;
      m_h4RoomAtr         = (h4RoomAtr > 0.0) ? h4RoomAtr : 0.30;
      m_maxWaveMaeAtr     = DefaultWaveMaeCap();
      m_chopProbeThresh    = 0.25;
      m_btcDeadChopThresh  = 0.08;
      m_localChopBars      = 16;
      m_localChopEffThresh = 0.25;
      m_localChopAdxMax    = 20.0;
      m_lastHistWaveId     = 0;
      m_lastScanBar       = 0;
      m_historyCount      = 0;
      m_state.Reset();
      for(int i = 0; i < WAVE_HISTORY_CAP; i++) m_history[i].Reset();
     }

   // ---- Read-only Backbone API for ALL subscriber modules ----
   void               SetHtEmaGate(bool enabled) { m_htEmaGateEnabled = enabled; }
   const SWaveState   State() const              { return m_state; }
   ENUM_WAVE_PHASE    Phase() const              { return m_state.phase; }
   ENUM_WAVE_CATEGORY Category() const           { return m_state.category; }
   double             PeakPrice() const          { return m_state.peakPrice; }
   double             OriginPrice() const        { return m_state.originPrice; }
   double             SwingStartPrice() const    { return m_state.swingStartPrice; }
   datetime           SwingStartTime() const     { return m_state.swingStartTime; }
   double             TotalWaveTravelAtr() const { return m_state.waveTotalTravelAtr; }
   double             PeakWaveTravelAtr() const  { return m_state.wavePeakTravelAtr; }
   int                ConfluenceScore() const    { return m_state.confluenceScore; }
   bool               IsPriorChopProbe() const   { return m_state.priorChopProbe; }
   bool               IsPriorChopDead() const    { return m_state.priorChopDead; }
   double             PriorChopBoxHigh() const   { return m_state.priorChopBoxHigh; }
   double             PriorChopBoxLow() const    { return m_state.priorChopBoxLow; }
   bool               IsMaeInvalidated() const   { return m_state.maeInvalidated; }
   double             PriorChopRatio() const     { return m_state.priorChopRatio; }
   double             LocalChopRatio() const     { return m_state.localChopRatio; }
   bool               IsLocalChop() const        { return m_state.localChopActive; }
   double             LocalChopBoxHigh() const   { return m_state.localChopBoxHigh; }
   double             LocalChopBoxLow() const    { return m_state.localChopBoxLow; }
   double             LocalChopEffThresh() const { return m_localChopEffThresh; }
   double             LocalChopAdxMax() const    { return m_localChopAdxMax; }
   // Per-market Stage 4.2 local-chop pullback ceiling: BTC blocks all local chop (ADX < 20),
   // while Gold preserves healthy quiet pullbacks (ADX 16-20) and blocks severe dead chop (ADX < 16).
   double             LocalChopPullbackAdxMax(bool isBtc) const { return isBtc ? m_localChopAdxMax : 16.0; }
   bool               IsLocalChopPullbackBlocked(bool isBtc) const
     {
      return (m_state.localChopActive &&
              m_state.adxVal > 0.0 &&
              m_state.adxVal < LocalChopPullbackAdxMax(isBtc));
     }
   double             MaxWaveMaeAtr() const      { return m_maxWaveMaeAtr; }
   double             ChopProbeThresh() const    { return m_chopProbeThresh; }
   double             BtcDeadChopThresh() const  { return m_btcDeadChopThresh; }
   int                HistoryCount() const       { return m_historyCount; }

   bool GetHistory(int agoIdx, SWaveRecord &outRec) const
     {
      if(agoIdx < 0 || agoIdx >= m_historyCount)
        {
         outRec.Reset();
         return false;
        }
      outRec = m_history[agoIdx];
      return true;
     }

   // Syncs decision-owned WAITING_BREAK overlay so HUD & telemetry read one source
   void SyncWaitOverlay(bool waiting, double breakLvl, string reason)
     {
      m_state.waitingBreak   = waiting;
      m_state.waitBreakLevel = breakLvl;
      m_state.waitReason     = reason;
      if(waiting && m_state.phase != WAVE_PHASE_EXPANSION && m_state.phase != WAVE_PHASE_BROKEN)
         m_state.phase = WAVE_PHASE_WAITING_BREAK;
     }

   static string CategoryToString(ENUM_WAVE_CATEGORY c)
     {
      switch(c)
        {
         case WAVE_CAT_CHOP:      return "CHOP";
         case WAVE_CAT_IMPULSE:   return "IMPULSE";
         case WAVE_CAT_TREND:     return "TREND";
         case WAVE_CAT_EXHAUSTED: return "EXHAUSTED";
         default:                 return "NONE";
        }
     }

   string CategoryTag() const { return CategoryToString(m_state.category); }

   string PhaseTag() const
     {
      switch(m_state.phase)
        {
         case WAVE_PHASE_INCEPTION:     return "INC";
         case WAVE_PHASE_WAITING_BREAK: return (m_state.waitReason != "" ? ("WAIT " + m_state.waitReason) : "WAIT");
         case WAVE_PHASE_EXPANSION:     return "EXP";
         case WAVE_PHASE_PULLBACK:      return "PULLBACK";
         case WAVE_PHASE_BROKEN:        return "BROKEN";
         default:                       return "";
        }
     }

   string SummaryLine() const
     {
      return StringFormat("Wave #%I64d %s [%s/%s] swing=%.2f travel=%.2f ATR (pk=%.2f) bars=%d conf=%d/4 RSI=%.0f ADX=%.0f VP=%s",
                          m_state.waveId, SignalToString(m_state.dir), CategoryTag(), PhaseTag(),
                          m_state.swingStartPrice, m_state.waveTotalTravelAtr, m_state.wavePeakTravelAtr,
                          m_state.barsAlive, m_state.confluenceScore,
                          (m_state.rsiVal >= 0.0 ? m_state.rsiVal : 0.0), m_state.adxVal,
                          CStage7VolumeProfile::EnergyToString(m_state.vpEnergy));
     }

   // Refreshes all live wave facts and publishes updates onto CModuleBus
   void Update(CStrategy *active,
               CSrZoneSet *srZones,
               CStage7VolumeProfile &vp,
               double atrVal,
               double adxVal,
               bool hasOpenPos,
               bool waveStopped,
               bool isNewBar = false)
     {
      if(active == NULL)
        {
         m_state.Reset();
         return;
        }

      long wid        = active.WaveId();
      ENUM_SIGNAL dir = active.TrendDirection();
      if(wid <= 0 || (dir != SIGNAL_BUY && dir != SIGNAL_SELL))
        {
         m_state.Reset();
         return;
        }

      ENUM_TIMEFRAMES tf = (active.TradeTf() != PERIOD_CURRENT) ? active.TradeTf() : Period();
      int barSec = MathMax(PeriodSeconds(tf), 60);
      double origin = active.WaveOriginPrice();
      double c1 = iClose(_Symbol, tf, 1);
      double o1 = iOpen(_Symbol, tf, 1);
      double h1 = iHigh(_Symbol, tf, 1);
      double l1 = iLow(_Symbol, tf, 1);
      datetime bar1Time = iTime(_Symbol, tf, 1);
      double livePx = (dir == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                          : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(origin <= 0.0) origin = c1;
      double effAtr = (atrVal > 0.0) ? atrVal : (10.0 * _Point);

      bool bornNow = false;
      if(wid != m_state.waveId || dir != m_state.dir)
        {
         if(m_state.waveId > 0)
            ArchiveOutgoingWave(bar1Time, c1);
         m_state.Reset();
         m_state.waveId      = wid;
         m_state.dir         = dir;
         m_state.startTime   = (datetime)wid;
         m_state.originPrice = origin;
         m_state.worstPrice  = origin;
         m_state.atrAtStart  = effAtr;
         m_state.peakPrice   = (dir == SIGNAL_BUY) ? MathMax(origin, MathMax(h1, livePx))
                                                   : ((origin > 0.0 && l1 > 0.0) ? MathMin(origin, MathMin(l1, livePx)) : origin);
         m_state.peakTime    = TimeCurrent();
         RestoreFactsIfSameWave(wid);
         if(m_state.atrAtStart <= 0.0) m_state.atrAtStart = effAtr;
         PersistFacts();
         bornNow = true;
        }
      else
        {
         if(origin > 0.0) m_state.originPrice = origin;
         double prevPeak = m_state.peakPrice;
         if(dir == SIGNAL_BUY)
           {
            double cand = MathMax(h1, livePx);
            if(cand > m_state.peakPrice) { m_state.peakPrice = cand; m_state.peakTime = TimeCurrent(); }
            if(livePx > 0.0 && (m_state.worstPrice <= 0.0 || livePx < m_state.worstPrice))
               m_state.worstPrice = livePx;
           }
         else
           {
            double cand = (l1 > 0.0 && livePx > 0.0) ? MathMin(l1, livePx) : livePx;
            if(cand > 0.0 && (m_state.peakPrice <= 0.0 || cand < m_state.peakPrice))
              { m_state.peakPrice = cand; m_state.peakTime = TimeCurrent(); }
            if(livePx > 0.0 && (m_state.worstPrice <= 0.0 || livePx > m_state.worstPrice))
               m_state.worstPrice = livePx;
           }
         if(MathAbs(m_state.peakPrice - prevPeak) > _Point)
            GlobalVariableSet(PeakPxKey(), m_state.peakPrice);
        }

      // 1. Timing & ATR
      m_state.startTime   = (datetime)wid;
      m_state.barsAlive   = (bar1Time >= (datetime)wid) ? (int)((bar1Time - (datetime)wid) / barSec) : 0;
      datetime nowSrv     = TimeCurrent();
      m_state.durationSec = (nowSrv > m_state.startTime) ? (int)(nowSrv - m_state.startTime) : 0;
      m_state.atrLive     = effAtr;

      // 2. Bar-scanned history (cached once per closed bar / waveId)
      if(bar1Time != m_lastScanBar || wid != m_lastHistWaveId)
        {
         m_lastScanBar = bar1Time;
         ScanCurrentWaveBars(tf, wid, dir, m_state.originPrice, effAtr);
         ScanLocalChopWindow(tf);
         ScanPriorWavesHistory(tf, active.HtAmplitude(), wid, dir, effAtr);
        }

      // 3. Excursion metrics (origin & true full-wave swing start)
      if(m_state.originPrice > 0.0 && livePx > 0.0)
        {
         m_state.currentAdvAtr = (dir == SIGNAL_BUY)
                                 ? (livePx - m_state.originPrice) / effAtr
                                 : (m_state.originPrice - livePx) / effAtr;
         m_state.peakAdvAtr    = (dir == SIGNAL_BUY)
                                 ? (m_state.peakPrice - m_state.originPrice) / effAtr
                                 : (m_state.originPrice - m_state.peakPrice) / effAtr;
         m_state.pullbackAtr   = MathMax(0.0, m_state.peakAdvAtr - m_state.currentAdvAtr);
        }
      double swRef = (m_state.swingStartPrice > 0.0) ? m_state.swingStartPrice : m_state.originPrice;
      if(swRef > 0.0 && livePx > 0.0)
        {
         m_state.waveTotalTravelAtr = (dir == SIGNAL_BUY)
                                      ? MathMax(0.0, (livePx - swRef) / effAtr)
                                      : MathMax(0.0, (swRef - livePx) / effAtr);
         m_state.wavePeakTravelAtr  = (dir == SIGNAL_BUY)
                                      ? MathMax(0.0, (m_state.peakPrice - swRef) / effAtr)
                                      : MathMax(0.0, (swRef - m_state.peakPrice) / effAtr);
        }

      // 4. Real-Time Indicator Values & Agreements
      double ema55  = active.GetEma55(1);
      double ema21  = active.GetEma21(1);
      double ema200 = active.GetEma200(1);
      double rsi    = active.GetRsi(1);
      m_state.ema55Val      = ema55;
      m_state.ema21Val      = ema21;
      m_state.ema200Val     = ema200;
      m_state.rsiVal        = rsi;
      m_state.adxVal        = adxVal;
      m_state.localChopActive = (m_state.localChopRatio < m_localChopEffThresh &&
                                 m_state.adxVal > 0.0 && m_state.adxVal < m_localChopAdxMax);
      m_state.ema55Aligned  = (ema55 <= 0.0) || ((dir == SIGNAL_BUY) ? (c1 > ema55) : (c1 < ema55));
      m_state.ema21Side     = (ema21 <= 0.0) || ((dir == SIGNAL_BUY) ? (c1 > ema21) : (c1 < ema21));
      m_state.dirBar        = (dir == SIGNAL_BUY) ? (c1 > o1) : (c1 < o1);
      m_state.ema200Agree   = (ema200 <= 0.0) ? -1 : (((dir == SIGNAL_BUY) ? (c1 > ema200) : (c1 < ema200)) ? 1 : 0);
      m_state.rsiAgree      = (rsi < 0.0) ? -1 : (((dir == SIGNAL_BUY) ? (rsi < 70.0) : (rsi > 30.0)) ? 1 : 0);
      m_state.htfAgree      = active.LastHtfAgree();
      m_state.stoppedOnWave = waveStopped;

      // 5. Real-Time Volume Profile State
      double sc = 1.0; bool allowPyr = true, hb = false; string vpWhy = "";
      double evalPx = (dir == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                          : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(evalPx <= 0.0) evalPx = livePx;
      m_state.vpEnergy    = vp.EvaluateEnergy(dir, evalPx, adxVal, false, sc, allowPyr, hb, vpWhy);
      m_state.vpDensity   = vp.BinDensityAt(evalPx);
      m_state.vpPoc       = vp.CurrentPoc();
      m_state.vpVah       = vp.CurrentVah();
      m_state.vpVal       = vp.CurrentVal();
      m_state.vpOutsideVa = (dir == SIGNAL_BUY)
                            ? (m_state.vpVah > 0.0 && evalPx > m_state.vpVah)
                            : (m_state.vpVal > 0.0 && evalPx < m_state.vpVal);

      // 6. Opposing S/R Walls
      m_state.h4WallAhead   = false;
      m_state.h4WallEdge    = 0.0;
      m_state.h4FarEdge     = 0.0;
      m_state.srAgree       = -1;
      m_state.srNearestTier = "";
      if(srZones != NULL && effAtr > 0.0)
        {
         string wTier = "";
         double wEdge = 0.0, wFar = 0.0;
         if(srZones.VerdictWithEdge(dir, evalPx, m_h4RoomAtr * effAtr, "H4,H1", wTier, wEdge, wFar) == 0)
           {
            m_state.h4WallAhead   = true;
            m_state.h4WallEdge    = wEdge;
            m_state.h4FarEdge     = wFar;
            m_state.srAgree       = 0;
            m_state.srNearestTier = wTier;
           }
         else
           {
            m_state.srAgree = 1;
            string anyTier = "";
            double anyEdge = 0.0, anyFar = 0.0;
            if(srZones.VerdictWithEdge(dir, evalPx, 0.50 * effAtr, "H4,H1,M15", anyTier, anyEdge, anyFar) == 0)
               m_state.srNearestTier = anyTier;
           }
        }

      int conf = 0;
      if(m_state.ema55Aligned)     conf++;
      if(m_state.ema200Agree == 1) conf++;
      if(m_state.rsiAgree == 1)    conf++;
      if(m_state.srAgree == 1)     conf++;
      m_state.confluenceScore = conf;

      // 6b. Pure-Facts Fibonacci Anchors (current wave pullback + prior wave extensions)
      m_state.fibRet382 = 0.0; m_state.fibRet500 = 0.0; m_state.fibRet618 = 0.0; m_state.fibRet786 = 0.0;
      m_state.fibExt1272 = 0.0; m_state.fibExt1618 = 0.0;
      m_state.fibCurRetracePct = -1.0;
      m_state.fibPriorFlipRetracePct = -1.0;
      m_state.fibCurExtPct = -1.0;
      m_state.fibPriorRange = 0.0;

      if(m_state.swingStartPrice > 0.0 && m_state.peakPrice > 0.0)
        {
         double waveSpan = (dir == SIGNAL_BUY)
                           ? (m_state.peakPrice - m_state.swingStartPrice)
                           : (m_state.swingStartPrice - m_state.peakPrice);
         if(waveSpan > 0.25 * effAtr)
           {
            double sgn = (dir == SIGNAL_BUY) ? -1.0 : 1.0;
            m_state.fibRet382 = m_state.peakPrice + sgn * 0.382 * waveSpan;
            m_state.fibRet500 = m_state.peakPrice + sgn * 0.500 * waveSpan;
            m_state.fibRet618 = m_state.peakPrice + sgn * 0.618 * waveSpan;
            m_state.fibRet786 = m_state.peakPrice + sgn * 0.786 * waveSpan;
            double pbDist = (dir == SIGNAL_BUY) ? (m_state.peakPrice - livePx) : (livePx - m_state.peakPrice);
            m_state.fibCurRetracePct = MathMax(0.0, pbDist / waveSpan);
           }
        }
      if(m_historyCount >= 1)
        {
         double pHi = m_history[0].highPrice;
         double pLo = m_history[0].lowPrice;
         double pRng = pHi - pLo;
         if(pRng > 0.25 * effAtr)
           {
            m_state.fibPriorRange = pRng;
            double anchor = (m_state.swingStartPrice > 0.0) ? m_state.swingStartPrice : ((dir == SIGNAL_BUY) ? pLo : pHi);
            if(dir == SIGNAL_BUY)
              {
               m_state.fibExt1272 = anchor + 1.272 * pRng;
               m_state.fibExt1618 = anchor + 1.618 * pRng;
               if(m_state.originPrice > 0.0)
                  m_state.fibPriorFlipRetracePct = MathMax(0.0, (m_state.originPrice - pLo) / pRng);
               m_state.fibCurExtPct = (livePx - anchor) / pRng;
              }
            else
              {
               m_state.fibExt1272 = anchor - 1.272 * pRng;
               m_state.fibExt1618 = anchor - 1.618 * pRng;
               if(m_state.originPrice > 0.0)
                  m_state.fibPriorFlipRetracePct = MathMax(0.0, (pHi - m_state.originPrice) / pRng);
               m_state.fibCurExtPct = (anchor - livePx) / pRng;
              }
           }
        }

      // 7. Category & Structural Phase
      ENUM_WAVE_CATEGORY prevCat = m_state.category;
      m_state.category = ClassifyCategory();

      if(hasOpenPos)
         m_state.phase = WAVE_PHASE_EXPANSION;
      else if(m_state.stoppedOnWave || m_state.maeInvalidated)
         m_state.phase = WAVE_PHASE_BROKEN;
      else if(m_state.waitingBreak)
         m_state.phase = WAVE_PHASE_WAITING_BREAK;
      else if(m_state.barsAlive <= 2)
         m_state.phase = WAVE_PHASE_INCEPTION;
      else if(!m_state.ema55Aligned || (m_state.peakAdvAtr >= 1.00 && m_state.currentAdvAtr < -0.25))
         m_state.phase = WAVE_PHASE_BROKEN;
      else
         m_state.phase = WAVE_PHASE_PULLBACK;

      // 8. Notify all plugged-in subscribers via CModuleBus
      if(m_bus != NULL)
        {
         if(bornNow)
            m_bus.EmitSimple(EVT_WAVE_BORN, "wave_info", dir, wid, m_state.originPrice,
                             m_state.swingStartPrice, CategoryTag(), "new wave born");
         if(!bornNow && prevCat != WAVE_CAT_UNKNOWN && m_state.category != prevCat)
            m_bus.EmitSimple(EVT_WAVE_CATEGORY_CHANGED, "wave_info", dir, wid, livePx,
                             m_state.waveTotalTravelAtr, CategoryTag(),
                             StringFormat("%s -> %s", CategoryToString(prevCat), CategoryTag()));
         m_bus.BroadcastWaveUpdate(m_state, isNewBar);
        }
     }
  };

#endif
