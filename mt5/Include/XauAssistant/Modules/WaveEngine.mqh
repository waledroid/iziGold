// WaveEngine.mqh — Unified Wave Lifecycle Backbone & Decision Engine (CWaveEngine).
// Single authoritative source of truth for every HalfTrend wave's complete lifecycle:
//   - Boundaries & Timing: waveId, startTime, endTime, swingStartTime, swingStartPrice,
//     originPrice, peakPrice, peakTime, worstPrice, barsAlive, durationSec
//   - Real-Time Volatility & ATR Travel: atrAtStart, atrLive, currentAdvAtr, peakAdvAtr,
//     pullbackAtr, waveTotalTravelAtr (from true swingStartPrice), wavePeakTravelAtr,
//     bar-scanned waveMfeAtr / waveMaeAtr
//   - Live Indicator Values & Agreements: EMA21/55/200, RSI(14), ADX(14), HTF, S/R walls,
//     confluenceScore (0..4)
//   - Real-Time Volume Profile State: vpEnergy, vpDensity, vpPoc, vpVah, vpVal, vpOutsideVa
//   - Lifecycle Phase & Automatic Category:
//       Phase:    NONE -> INCEPTION / WAITING_BREAK -> EXPANSION / PULLBACK -> BROKEN
//       Category: CHOP | IMPULSE | TREND | EXHAUSTED
//   - Rolling Completed-Wave Archive: m_history[5] (0 = most recent completed wave)
//   - Restart-safe GlobalVariable persistence per symbol.
#ifndef XAU_MODULE_WAVE_ENGINE_MQH
#define XAU_MODULE_WAVE_ENGINE_MQH

#include <XauAssistant/Strategy.mqh>
#include <XauAssistant/SrZones.mqh>
#include <XauAssistant/EntryPipeline/Stage7VolumeProfile.mqh>

#define WAVE_HISTORY_CAP 5

enum ENUM_WAVE_PHASE
  {
   WAVE_PHASE_NONE          = 0,  // No active wave yet
   WAVE_PHASE_INCEPTION     = 1,  // Fresh flip (barsAlive <= 2), clean runway -> enter immediately
   WAVE_PHASE_WAITING_BREAK = 2,  // Deferred by H4 wall or HVN >= 2.5x shelf -> wait for breakout
   WAVE_PHASE_EXPANSION     = 3,  // Wave advancing past EMA55 -> ride & pyramid
   WAVE_PHASE_PULLBACK      = 4,  // Flat mid-wave, holding EMA55 -> unified EMA21 pullback re-entry
   WAVE_PHASE_BROKEN        = 5   // Reversed past origin, stopped out, expired, or broken EMA55 -> dead
  };

enum ENUM_WAVE_CATEGORY
  {
   WAVE_CAT_UNKNOWN   = 0,  // Not enough data yet
   WAVE_CAT_CHOP      = 1,  // Low travel (< 1.0 ATR), weak ADX (< 18), or prior 3-wave chop
   WAVE_CAT_IMPULSE   = 2,  // Fast early burst (>= 1.5 ATR full-wave travel within <= 5 bars)
   WAVE_CAT_TREND     = 3,  // Sustained trend (EMA55 aligned, confluence >= 3, >= 1.5 ATR travel)
   WAVE_CAT_EXHAUSTED = 4   // Extended >= 3.5 ATR or aged >= 12 bars with >= 0.8 ATR pullback off peak
  };

struct SWaveRecord
  {
   long               waveId;
   ENUM_SIGNAL        dir;
   datetime           startTime;
   datetime           endTime;
   datetime           swingStartTime;
   double             swingStartPrice;
   double             originPrice;
   double             peakPrice;
   double             endPrice;
   double             highPrice;
   datetime           highTime;
   double             lowPrice;
   datetime           lowTime;
   int                barsTotal;
   double             atrAtStart;
   double             totalTravelAtr;
   double             mfeAtr;
   double             maeAtr;
   int                confluenceScore;
   ENUM_WAVE_CATEGORY category;

   void Reset()
     {
      waveId          = 0;
      dir             = SIGNAL_NONE;
      startTime       = 0;
      endTime         = 0;
      swingStartTime  = 0;
      swingStartPrice = 0.0;
      originPrice     = 0.0;
      peakPrice       = 0.0;
      endPrice        = 0.0;
      highPrice       = 0.0;
      highTime        = 0;
      lowPrice        = 0.0;
      lowTime         = 0;
      barsTotal       = 0;
      atrAtStart      = 0.0;
      totalTravelAtr  = 0.0;
      mfeAtr          = 0.0;
      maeAtr          = 0.0;
      confluenceScore = 0;
      category        = WAVE_CAT_UNKNOWN;
     }
  };

struct SWaveState
  {
   // 1. Identity & Boundaries
   long               waveId;
   ENUM_SIGNAL        dir;
   datetime           startTime;
   datetime           endTime;
   datetime           swingStartTime;   // true swing bottom/top timestamp from prior wave
   double             swingStartPrice;  // true swing bottom (BUY) / top (SELL) where wave began
   double             originPrice;      // HalfTrend flip confirmation close
   double             peakPrice;        // best price reached in wave direction
   datetime           peakTime;
   double             worstPrice;       // worst adverse price since flip
   double             waitBreakLevel;
   int                barsAlive;
   int                durationSec;

   // 2. Real-Time Volatility & Excursion (in ATR)
   double             atrAtStart;
   double             atrLive;
   double             currentAdvAtr;       // (livePx - originPrice) / ATR
   double             peakAdvAtr;          // (peakPrice - originPrice) / ATR
   double             pullbackAtr;         // peakAdvAtr - currentAdvAtr
   double             waveTotalTravelAtr;  // full-wave travel from swingStartPrice to livePx (in ATR)
   double             wavePeakTravelAtr;   // peak full-wave travel from swingStartPrice to peakPrice (in ATR)

   // 3. Real-Time Indicator Values & Agreements (single source of truth)
   double             ema21Val;
   double             ema55Val;
   double             ema200Val;
   double             rsiVal;
   double             adxVal;
   bool               ema55Aligned;
   bool               ema21Side;
   bool               dirBar;
   int                ema200Agree;      // 1 agree / 0 counter / -1 unknown
   int                rsiAgree;         // 1 agree (BUY <70, SELL >30) / 0 extreme / -1 unknown
   int                htfAgree;         // 1 agree / 0 counter / -1 unknown
   int                srAgree;          // 1 clear / 0 wall ahead / -1 unknown
   string             srNearestTier;    // "H4" / "H1" / "M15" / ""
   int                confluenceScore;  // 0..4 (EMA55 + EMA200 + RSI + S/R)

   // 4. Real-Time Volume Profile State
   ENUM_VP_ENERGY     vpEnergy;
   double             vpDensity;
   double             vpPoc;
   double             vpVah;
   double             vpVal;
   bool               vpOutsideVa;

   // 5. Wall & Wait State
   bool               stoppedOnWave;
   bool               waitingBreak;
   string             waitReason;
   bool               h4WallAhead;
   double             h4WallEdge;
   double             h4FarEdge;

   // 6. Bar-Scanned Wave History Decision Metrics (restart & outage proof)
   double             waveMfeAtr;       // bar-scanned Max Favorable Excursion since flip (in ATR)
   double             waveMaeAtr;       // bar-scanned Max Adverse Excursion since flip (in ATR)
   bool               maeInvalidated;   // true if waveMaeAtr >= m_maxWaveMaeAtr
   double             priorChopRatio;   // |net move across last 3 completed waves| / sum(wave ranges)
   int                priorWaveCount;   // completed prior waves found in lookback (0..5)
   bool               priorChopProbe;   // priorWaveCount >= 3 && priorChopRatio < 0.25 -> 0.65x probe + lock adds
   bool               priorChopDead;    // BTC only: priorWaveCount >= 3 && priorChopRatio < 0.15 -> skip inception

   // 7. Authoritative Phase & Category
   ENUM_WAVE_PHASE    phase;
   ENUM_WAVE_CATEGORY category;

   void Reset()
     {
      waveId             = 0;
      dir                = SIGNAL_NONE;
      startTime          = 0;
      endTime            = 0;
      swingStartTime     = 0;
      swingStartPrice    = 0.0;
      originPrice        = 0.0;
      peakPrice          = 0.0;
      peakTime           = 0;
      worstPrice         = 0.0;
      waitBreakLevel     = 0.0;
      barsAlive          = 0;
      durationSec        = 0;
      atrAtStart         = 0.0;
      atrLive            = 0.0;
      currentAdvAtr      = 0.0;
      peakAdvAtr         = 0.0;
      pullbackAtr        = 0.0;
      waveTotalTravelAtr = 0.0;
      wavePeakTravelAtr  = 0.0;
      ema21Val           = 0.0;
      ema55Val           = 0.0;
      ema200Val          = 0.0;
      rsiVal             = -1.0;
      adxVal             = 0.0;
      ema55Aligned       = false;
      ema21Side          = false;
      dirBar             = false;
      ema200Agree        = -1;
      rsiAgree           = -1;
      htfAgree           = -1;
      srAgree            = -1;
      srNearestTier      = "";
      confluenceScore    = 0;
      vpEnergy           = VP_ENERGY_HIGH;
      vpDensity          = 1.0;
      vpPoc              = 0.0;
      vpVah              = 0.0;
      vpVal              = 0.0;
      vpOutsideVa        = false;
      stoppedOnWave      = false;
      waitingBreak       = false;
      waitReason         = "";
      h4WallAhead        = false;
      h4WallEdge         = 0.0;
      h4FarEdge          = 0.0;
      waveMfeAtr         = 0.0;
      waveMaeAtr         = 0.0;
      maeInvalidated     = false;
      priorChopRatio     = 1.0;
      priorWaveCount     = 0;
      priorChopProbe     = false;
      priorChopDead      = false;
      phase              = WAVE_PHASE_NONE;
      category           = WAVE_CAT_UNKNOWN;
     }
  };

class CWaveEngine
  {
private:
   SWaveState  m_state;
   SWaveRecord m_history[WAVE_HISTORY_CAP]; // 0 = most recent completed wave, 4 = oldest
   int         m_historyCount;
   double      m_extremeHvnCap;      // Extreme HVN shelf cap (default 2.50x avg bin density)
   double      m_h4RoomAtr;          // Opposing H4 wall inception buffer (default 0.30 ATR)
   double      m_maxChaseAtr;        // Max chase from wave originPrice for WAITING_BREAK (default 2.00 ATR)
   double      m_maxWaveMaeAtr;      // Bar-scanned MAE invalidation cap (1.75 ATR Gold / 2.00 ATR BTC)
   double      m_chopProbeThresh;    // Prior-3-waves chopRatio < 0.25 -> 0.65x probe + lock pyramids
   double      m_btcDeadChopThresh;  // BTC prior-3-waves chopRatio < 0.15 -> skip dead-chop inception
   long        m_lastHistWaveId;     // Cache key: waveId for which prior-wave history was computed
   datetime    m_lastScanBar;        // Cache key: latest closed bar scanned for current-wave MAE/MFE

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

      PrintFormat("WaveEngine: [ARCHIVE] %s #%I64d cat=%s bars=%d swing=%.2f->peak=%.2f (%.2f ATR) MFE=%.2f MAE=%.2f conf=%d/4",
                  SignalToString(rec.dir), rec.waveId, CategoryToString(rec.category), rec.barsTotal,
                  rec.swingStartPrice, rec.peakPrice, rec.totalTravelAtr, rec.mfeAtr, rec.maeAtr, rec.confluenceScore);
     }

   // Scans actual closed bars of the current wave (waveStartShift -> bar 1) so MFE/MAE/peak/worst
   // remain 100% accurate across MT5 restarts, Wi-Fi dropouts, and sleep intervals.
   void ScanCurrentWaveBars(ENUM_TIMEFRAMES tf, long wid, ENUM_SIGNAL dir, double originPx, double effAtr)
     {
      if(wid <= 0 || originPx <= 0.0 || effAtr <= 0.0) return;
      int startShift = iBarShift(_Symbol, tf, (datetime)wid, false);
      if(startShift < 1) return;
      if(startShift > 120) startShift = 120;

      double   bestPx   = originPx;
      datetime bestTime = (datetime)wid;
      double   worstPx  = originPx;
      for(int s = startShift; s >= 1; s--)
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
      m_state.maeInvalidated = (m_state.waveMaeAtr >= m_maxWaveMaeAtr);
     }

   // Replays HalfTrend(amp) oldest -> newest up to the bar immediately before waveStartShift.
   // Populates:
   //   - m_history[0..4] (rolling last 5 completed waves, newest first at [0])
   //   - m_state.swingStartPrice / m_state.swingStartTime (true swing extreme where current wave began)
   //   - m_state.priorChopRatio / priorChopProbe / priorChopDead (over last 3 completed waves)
   // Cached once per waveId so there is zero per-tick CPU overhead.
   void ScanPriorWavesHistory(ENUM_TIMEFRAMES tf, int amp, long wid, ENUM_SIGNAL curDir, double effAtr)
     {
      if(wid <= 0 || wid == m_lastHistWaveId) return;
      m_lastHistWaveId = wid;
      m_state.priorChopRatio = 1.0;
      m_state.priorWaveCount = 0;
      m_state.priorChopProbe = false;
      m_state.priorChopDead  = false;

      // Preserve live-archived metadata for the immediately preceding wave if it matches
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

      int    lTrend = -1, lNext = 0;
      double lMaxLow = 0.0, lMinHigh = 0.0;

      // Chronological buffer of last WAVE_HISTORY_CAP completed waves (oldest at [0], newest at [wCount-1])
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

         double   close    = cl[0];
         double   barH     = iHigh(_Symbol, tf, s);
         double   barL     = iLow(_Symbol, tf, s);
         datetime barT     = iTime(_Symbol, tf, s);
         double   prevLow  = iLow(_Symbol, tf, s + 1);
         double   prevHigh = iHigh(_Symbol, tf, s + 1);

         if(lTrend < 0)
           {
            lTrend = 0; lNext = 0;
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
              { lTrend = 1; lNext = 0; lMinHigh = highPrice; }
           }
         else
           {
            lMinHigh = MathMin(highPrice, lMinHigh);
            if(lowma > lMinHigh && close > prevHigh)
              { lTrend = 0; lNext = 1; lMaxLow = lowPrice; }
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
              {
               chron[wCount] = done;
               wCount++;
              }
            else
              {
               for(int j = 0; j < WAVE_HISTORY_CAP - 1; j++)
                  chron[j] = chron[j + 1];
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

      // Close out the wave that ended right before waveStartShift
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
           {
            chron[wCount] = done;
            wCount++;
           }
         else
           {
            for(int j = 0; j < WAVE_HISTORY_CAP - 1; j++)
               chron[j] = chron[j + 1];
            chron[WAVE_HISTORY_CAP - 1] = done;
           }
        }

      // Populate m_history newest-first (0 = immediately preceding completed wave)
      m_historyCount = wCount;
      for(int i = 0; i < wCount; i++)
        {
         m_history[i] = chron[wCount - 1 - i];
         // Fill swingStartPrice for historical wave i from wave i+1 if available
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
      // Restore live-tracked confluence/atrAtStart if m_history[0] matches the live-archived wave
      if(hasPrevLive && m_historyCount > 0 && m_history[0].waveId == prevLive.waveId)
        {
         m_history[0].confluenceScore = prevLive.confluenceScore;
         if(prevLive.atrAtStart > 0.0) m_history[0].atrAtStart = prevLive.atrAtStart;
        }

      // Compute true swingStartPrice & swingStartTime for the CURRENT live wave:
      // For BUY wave -> lowest low of the immediately preceding wave (and flip bar if even lower).
      // For SELL wave -> highest high of the immediately preceding wave (and flip bar if even higher).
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

      // Refine swing start if the flip bar itself printed an even deeper wick extreme
      double flipL = iLow(_Symbol, tf, waveStartShift);
      double flipH = iHigh(_Symbol, tf, waveStartShift);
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

      // Prior 3-wave chop efficiency ratio (last 3 completed waves = m_history[0], [1], [2])
      m_state.priorWaveCount = m_historyCount;
      if(m_historyCount >= 3)
        {
         double sumRange = (m_history[0].highPrice - m_history[0].lowPrice)
                         + (m_history[1].highPrice - m_history[1].lowPrice)
                         + (m_history[2].highPrice - m_history[2].lowPrice);
         if(sumRange > 0.0)
            m_state.priorChopRatio = MathAbs(m_history[0].endPrice - m_history[2].originPrice) / sumRange;
         m_state.priorChopProbe = (m_state.priorChopRatio < m_chopProbeThresh);
         bool isBtc = (StringFind(_Symbol, "BTC") >= 0);
         m_state.priorChopDead  = (isBtc && m_state.priorChopRatio < m_btcDeadChopThresh);
        }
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

   ENUM_WAVE_CATEGORY ClassifyCategory() const
     {
      if(m_state.waveId <= 0 || m_state.dir == SIGNAL_NONE)
         return WAVE_CAT_UNKNOWN;
      if(m_state.wavePeakTravelAtr >= 3.50 || (m_state.barsAlive >= 12 && m_state.pullbackAtr >= 0.80))
         return WAVE_CAT_EXHAUSTED;
      if(m_state.priorChopProbe || (m_state.adxVal > 0.0 && m_state.adxVal < 18.0 && m_state.wavePeakTravelAtr < 1.25))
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
   string WaveIdKey()     const { return KeyPrefix() + "WID"; }
   string PeakPxKey()     const { return KeyPrefix() + "PEAK"; }
   string WaitActiveKey() const { return KeyPrefix() + "WACT"; }
   string WaitLevelKey()  const { return KeyPrefix() + "WLVL"; }
   string AtrStartKey()   const { return KeyPrefix() + "ATR0"; }
   string SwingPxKey()    const { return KeyPrefix() + "SWPX"; }
   string SwingTmKey()    const { return KeyPrefix() + "SWTM"; }

   void PersistState()
     {
      GlobalVariableSet(WaveIdKey(),     (double)m_state.waveId);
      GlobalVariableSet(PeakPxKey(),     m_state.peakPrice);
      GlobalVariableSet(WaitActiveKey(), m_state.waitingBreak ? 1.0 : 0.0);
      GlobalVariableSet(WaitLevelKey(),  m_state.waitBreakLevel);
      if(m_state.atrAtStart > 0.0)
         GlobalVariableSet(AtrStartKey(), m_state.atrAtStart);
      if(m_state.swingStartPrice > 0.0)
        {
         GlobalVariableSet(SwingPxKey(), m_state.swingStartPrice);
         GlobalVariableSet(SwingTmKey(), (double)m_state.swingStartTime);
        }
     }

   void RestoreIfSameWave(long wid)
     {
      if(wid <= 0) return;
      if((long)GlobalVariableGet(WaveIdKey()) == wid)
        {
         double pk = GlobalVariableGet(PeakPxKey());
         if(pk > 0.0) m_state.peakPrice = pk;
         m_state.waitingBreak   = (GlobalVariableGet(WaitActiveKey()) >= 0.5);
         m_state.waitBreakLevel = GlobalVariableGet(WaitLevelKey());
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
   CWaveEngine()
      : m_historyCount(0),
        m_extremeHvnCap(2.50),
        m_h4RoomAtr(0.30),
        m_maxChaseAtr(2.00),
        m_maxWaveMaeAtr(1.75),
        m_chopProbeThresh(0.25),
        m_btcDeadChopThresh(0.15),
        m_lastHistWaveId(0),
        m_lastScanBar(0)
     {
      m_maxWaveMaeAtr = DefaultWaveMaeCap();
      m_state.Reset();
      for(int i = 0; i < WAVE_HISTORY_CAP; i++) m_history[i].Reset();
     }

   void Init(double extremeHvnCap = 2.50, double h4RoomAtr = 0.30, double maxChaseAtr = 2.00)
     {
      m_extremeHvnCap     = (extremeHvnCap >= 1.80) ? extremeHvnCap : 2.50;
      m_h4RoomAtr         = (h4RoomAtr > 0.0)       ? h4RoomAtr     : 0.30;
      m_maxChaseAtr       = (maxChaseAtr > 0.0)     ? maxChaseAtr   : 2.00;
      m_maxWaveMaeAtr     = DefaultWaveMaeCap();
      m_chopProbeThresh   = 0.25;
      m_btcDeadChopThresh = 0.15;
      m_lastHistWaveId    = 0;
      m_lastScanBar       = 0;
      m_historyCount      = 0;
      m_state.Reset();
      for(int i = 0; i < WAVE_HISTORY_CAP; i++) m_history[i].Reset();
     }

   // ---- Backbone Query API (accessible by TradeManager, ExitRideModule, HUD, EA, etc.) ----
   const SWaveState   State() const               { return m_state; }
   ENUM_WAVE_PHASE    Phase() const               { return m_state.phase; }
   ENUM_WAVE_CATEGORY Category() const            { return m_state.category; }
   bool               IsWaitingBreak() const      { return m_state.waitingBreak; }
   double             PeakPrice() const           { return m_state.peakPrice; }
   double             SwingStartPrice() const     { return m_state.swingStartPrice; }
   datetime           SwingStartTime() const      { return m_state.swingStartTime; }
   double             TotalWaveTravelAtr() const  { return m_state.waveTotalTravelAtr; }
   double             PeakWaveTravelAtr() const   { return m_state.wavePeakTravelAtr; }
   int                ConfluenceScore() const     { return m_state.confluenceScore; }
   bool               IsPriorChopProbe() const    { return m_state.priorChopProbe; }
   bool               IsPriorChopDead() const     { return m_state.priorChopDead; }
   bool               IsMaeInvalidated() const    { return m_state.maeInvalidated; }
   double             PriorChopRatio() const      { return m_state.priorChopRatio; }
   int                HistoryCount() const        { return m_historyCount; }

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

   // Continuously updates SWaveState on every bar & tick from live market, strategy, S/R, and VP.
   void Update(CStrategy *active,
               CSrZoneSet *srZones,
               CStage7VolumeProfile &vp,
               double atrVal,
               double adxVal,
               bool hasOpenPos,
               bool waveStopped)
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

      // New HalfTrend wave birth -> archive outgoing wave & reset live wave cleanly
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
         RestoreIfSameWave(wid);
         if(m_state.atrAtStart <= 0.0) m_state.atrAtStart = effAtr;
         PersistState();
        }
      else
        {
         if(origin > 0.0) m_state.originPrice = origin;
         // Update wave high-water mark (peakPrice)
         double prevPeak = m_state.peakPrice;
         if(dir == SIGNAL_BUY)
           {
            double cand = MathMax(h1, livePx);
            if(cand > m_state.peakPrice)
              {
               m_state.peakPrice = cand;
               m_state.peakTime  = TimeCurrent();
              }
            if(livePx > 0.0 && (m_state.worstPrice <= 0.0 || livePx < m_state.worstPrice))
               m_state.worstPrice = livePx;
           }
         else
           {
            double cand = (l1 > 0.0 && livePx > 0.0) ? MathMin(l1, livePx) : livePx;
            if(cand > 0.0 && (m_state.peakPrice <= 0.0 || cand < m_state.peakPrice))
              {
               m_state.peakPrice = cand;
               m_state.peakTime  = TimeCurrent();
              }
            if(livePx > 0.0 && (m_state.worstPrice <= 0.0 || livePx > m_state.worstPrice))
               m_state.worstPrice = livePx;
           }
         if(MathAbs(m_state.peakPrice - prevPeak) > _Point)
            GlobalVariableSet(PeakPxKey(), m_state.peakPrice);
        }

      // 1. Wave age & timing
      m_state.startTime   = (datetime)wid;
      m_state.barsAlive   = (bar1Time >= (datetime)wid) ? (int)((bar1Time - (datetime)wid) / barSec) : 0;
      datetime nowSrv     = TimeCurrent();
      m_state.durationSec = (nowSrv > m_state.startTime) ? (int)(nowSrv - m_state.startTime) : 0;
      m_state.atrLive     = effAtr;

      // 2. Bar-scanned Wave History (current wave MFE/MAE + prior 5 completed waves + true swingStartPrice)
      //    Runs once per closed bar (or immediately on new wave birth) — 100% restart/Wi-Fi-outage proof.
      if(bar1Time != m_lastScanBar || wid != m_lastHistWaveId)
        {
         m_lastScanBar = bar1Time;
         ScanCurrentWaveBars(tf, wid, dir, m_state.originPrice, effAtr);
         ScanPriorWavesHistory(tf, active.HtAmplitude(), wid, dir, effAtr);
        }

      // 3. Wave excursion metrics (both flip-origin AND full-wave swingStartPrice, in ATR)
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
      m_state.ema55Val     = ema55;
      m_state.ema21Val     = ema21;
      m_state.ema200Val    = ema200;
      m_state.rsiVal       = rsi;
      m_state.adxVal       = adxVal;
      m_state.ema55Aligned = (ema55 <= 0.0) || ((dir == SIGNAL_BUY) ? (c1 > ema55) : (c1 < ema55));
      m_state.ema21Side    = (ema21 <= 0.0) || ((dir == SIGNAL_BUY) ? (c1 > ema21) : (c1 < ema21));
      m_state.dirBar       = (dir == SIGNAL_BUY) ? (c1 > o1) : (c1 < o1);
      m_state.ema200Agree  = (ema200 <= 0.0) ? -1 : (((dir == SIGNAL_BUY) ? (c1 > ema200) : (c1 < ema200)) ? 1 : 0);
      m_state.rsiAgree     = (rsi < 0.0) ? -1 : (((dir == SIGNAL_BUY) ? (rsi < 70.0) : (rsi > 30.0)) ? 1 : 0);
      m_state.htfAgree     = active.LastHtfAgree();
      m_state.stoppedOnWave = waveStopped;

      // 5. Live VP Energy, Density & Value Area Rails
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

      // 6. Opposing S/R Walls (H4 brick wall + nearest H4/H1/M15 tier)
      m_state.h4WallAhead   = false;
      m_state.h4WallEdge    = 0.0;
      m_state.h4FarEdge     = 0.0;
      m_state.srAgree       = -1;
      m_state.srNearestTier = "";
      if(srZones != NULL && effAtr > 0.0)
        {
         string wTier = "";
         double wEdge = 0.0, wFar = 0.0;
         if(srZones.VerdictWithEdge(dir, evalPx, m_h4RoomAtr * effAtr, "H4", wTier, wEdge, wFar) == 0)
           {
            m_state.h4WallAhead = true;
            m_state.h4WallEdge  = wEdge;
            m_state.h4FarEdge   = wFar;
           }
         string anyTier = "";
         double anyEdge = 0.0, anyFar = 0.0;
         int srV = srZones.VerdictWithEdge(dir, evalPx, m_h4RoomAtr * effAtr, "H4,H1", anyTier, anyEdge, anyFar);
         m_state.srAgree = (srV == 0) ? 0 : 1;
         if(srV == 0)
            m_state.srNearestTier = anyTier;
         else if(srZones.VerdictWithEdge(dir, evalPx, 0.50 * effAtr, "H4,H1,M15", anyTier, anyEdge, anyFar) == 0)
            m_state.srNearestTier = anyTier;
        }

      // Confluence score (0..4): EMA55 + EMA200 + RSI + S/R clear
      int conf = 0;
      if(m_state.ema55Aligned)    conf++;
      if(m_state.ema200Agree == 1) conf++;
      if(m_state.rsiAgree == 1)    conf++;
      if(m_state.srAgree == 1)     conf++;
      m_state.confluenceScore = conf;

      // 7. Classify Wave Category (CHOP / IMPULSE / TREND / EXHAUSTED)
      m_state.category = ClassifyCategory();

      // 8. Classify Single Authoritative Wave Phase
      if(hasOpenPos)
        {
         m_state.waitingBreak = false;
         m_state.waitReason   = "";
         m_state.phase        = WAVE_PHASE_EXPANSION;
         return;
        }

      if(m_state.stoppedOnWave || m_state.maeInvalidated)
        {
         m_state.waitingBreak = false;
         m_state.waitReason   = "";
         m_state.phase        = WAVE_PHASE_BROKEN;
         return;
        }

      if(m_state.waitingBreak)
        {
         // Expire waiting-break ONLY if wave chased > maxChaseAtr or reversed past the real
         // stop-loss distance (1.75 ATR Gold / 2.00 ATR BTC) — never on a normal pullback wick.
         if(m_state.currentAdvAtr > m_maxChaseAtr || m_state.currentAdvAtr < -m_maxWaveMaeAtr)
           {
            PrintFormat("WaveEngine: 🛑 WAITING_BREAK expired on wave #%I64d (adv=%.2f ATR, bounds=[-%.2f, +%.2f])",
                        m_state.waveId, m_state.currentAdvAtr, m_maxWaveMaeAtr, m_maxChaseAtr);
            m_state.waitingBreak = false;
            m_state.waitReason   = "";
            PersistState();
            m_state.phase = WAVE_PHASE_BROKEN;
           }
         else
           {
            m_state.phase = WAVE_PHASE_WAITING_BREAK;
           }
         return;
        }

      // Fresh flip window (<= 2 closed bars old)
      if(m_state.barsAlive <= 2)
        {
         m_state.phase = WAVE_PHASE_INCEPTION;
         return;
        }

      // Mid-wave while flat: if wave already ran and reversed past origin or lost EMA55 -> BROKEN
      if(!m_state.ema55Aligned || (m_state.peakAdvAtr >= 1.00 && m_state.currentAdvAtr < -0.25))
        {
         m_state.phase = WAVE_PHASE_BROKEN;
         return;
        }

      // Healthy mid-wave holding EMA55 while flat -> PULLBACK (ready for unified Stage 4.2 resumption)
      m_state.phase = WAVE_PHASE_PULLBACK;
     }

   // Evaluates a fresh Stage 3 Primary Flip through the Wave Brain.
   // Returns true if clean INCEPTION (enter now); returns false if stale, broken, or
   // deferred into WAITING_BREAK (H4 brick wall or extreme >= 2.50x HVN congestion shelf).
   bool EvaluateInceptionEntry(ENUM_SIGNAL sig,
                               double entryPx,
                               double atrVal,
                               bool enforceH4Wall,
                               bool enforceExtremeHvn,
                               string &outWhy)
     {
      outWhy = "";
      if(sig != SIGNAL_BUY && sig != SIGNAL_SELL) return false;
      if(m_state.stoppedOnWave)
        {
         outWhy = "wave already stopped out";
         m_state.phase = WAVE_PHASE_BROKEN;
         return false;
        }

      if(m_state.maeInvalidated)
        {
         outWhy = StringFormat("wave MAE invalidated (%.2f ATR >= %.2f ATR)", m_state.waveMaeAtr, m_maxWaveMaeAtr);
         m_state.phase = WAVE_PHASE_BROKEN;
         return false;
        }

      // 0. Prior-3-waves dead chop filter (BTC only: chopRatio < 0.15 doubled net & cut DD 43% in both halves)
      if(m_state.priorChopDead)
        {
         outWhy = StringFormat("BTC dead 3-wave chop box (chopRatio=%.2f < %.2f)",
                               m_state.priorChopRatio, m_btcDeadChopThresh);
         m_state.phase = WAVE_PHASE_BROKEN;
         return false;
        }

      // 1. Stale-flip guard (fixes overnight 01:15 flip firing blindly at 04:00!)
      if(m_state.barsAlive > 2)
        {
         outWhy = StringFormat("stale wave flip (%d bars old) — requires Pullback confirmation", m_state.barsAlive);
         m_state.phase = m_state.ema55Aligned ? WAVE_PHASE_PULLBACK : WAVE_PHASE_BROKEN;
         return false;
        }

      // 2. Opposing H4 brick wall directly ahead (<= 0.30 ATR) -> defer to WAITING_BREAK
      if(enforceH4Wall && m_state.h4WallAhead)
        {
         double breakLvl = m_state.h4FarEdge;
         if(breakLvl <= 0.0) breakLvl = m_state.peakPrice;
         if(sig == SIGNAL_BUY  && m_state.peakPrice > breakLvl) breakLvl = m_state.peakPrice;
         if(sig == SIGNAL_SELL && m_state.peakPrice > 0.0 && m_state.peakPrice < breakLvl) breakLvl = m_state.peakPrice;

         m_state.waitingBreak   = true;
         m_state.waitBreakLevel = breakLvl;
         m_state.waitReason     = "H4";
         m_state.phase          = WAVE_PHASE_WAITING_BREAK;
         PersistState();
         outWhy = StringFormat("Wave INCEPTION deferred — opposing H4 wall (break > %.2f)", breakLvl);
         return false;
        }

      // 3. Extreme HVN congestion shelf (>= 2.50x avg bin density, e.g. 3.07x floor) -> defer to WAITING_BREAK
      if(enforceExtremeHvn && m_state.vpDensity >= m_extremeHvnCap)
        {
         double buf = (atrVal > 0.0) ? (0.20 * atrVal) : (10.0 * _Point);
         double breakLvl = (sig == SIGNAL_BUY) ? (MathMax(entryPx, m_state.peakPrice) + buf)
                                               : (MathMin(entryPx, (m_state.peakPrice > 0.0 ? m_state.peakPrice : entryPx)) - buf);
         m_state.waitingBreak   = true;
         m_state.waitBreakLevel = breakLvl;
         m_state.waitReason     = "HVN";
         m_state.phase          = WAVE_PHASE_WAITING_BREAK;
         PersistState();
         outWhy = StringFormat("Wave INCEPTION deferred — extreme HVN shelf (%.2fx >= %.2fx, break %.2f)",
                               m_state.vpDensity, m_extremeHvnCap, breakLvl);
         return false;
        }

      // Clean INCEPTION -> enter immediately
      m_state.waitingBreak = false;
      m_state.waitReason   = "";
      m_state.phase        = WAVE_PHASE_INCEPTION;
      PersistState();
      return true;
     }

   // Checks whether a deferred WAITING_BREAK wave has genuinely broken out past waitBreakLevel
   // within maxChaseAtr (<= 2.00 ATR) and cleared the blocking H4 wall / HVN shelf.
   ENUM_SIGNAL CheckWaitingBreakout(double livePx, double atrVal, string &outReason)
     {
      outReason = "";
      if(!m_state.waitingBreak || m_state.waveId <= 0 || m_state.stoppedOnWave) return SIGNAL_NONE;
      if(m_state.maeInvalidated)
        {
         m_state.waitingBreak = false;
         m_state.waitReason   = "";
         m_state.phase        = WAVE_PHASE_BROKEN;
         PersistState();
         PrintFormat("WaveEngine: 🛑 WAITING_BREAK invalidated on wave #%I64d — bar-scanned MAE %.2f ATR >= %.2f ATR",
                     m_state.waveId, m_state.waveMaeAtr, m_maxWaveMaeAtr);
         return SIGNAL_NONE;
        }
      if(m_state.dir != SIGNAL_BUY && m_state.dir != SIGNAL_SELL) return SIGNAL_NONE;
      if(livePx <= 0.0 || atrVal <= 0.0) return SIGNAL_NONE;

      // Expire if wave already ran too far from flip origin
      if(m_state.currentAdvAtr > m_maxChaseAtr)
        {
         m_state.waitingBreak = false;
         m_state.waitReason   = "";
         m_state.phase        = WAVE_PHASE_BROKEN;
         PersistState();
         PrintFormat("WaveEngine: 🛑 WAITING_BREAK expired on wave #%I64d — chased +%.2f ATR > %.2f ATR max",
                     m_state.waveId, m_state.currentAdvAtr, m_maxChaseAtr);
         return SIGNAL_NONE;
        }

      // Must actually break past the recorded wall/shelf breakout level
      bool clearedLevel = (m_state.waitBreakLevel <= 0.0) ||
                          ((m_state.dir == SIGNAL_BUY) ? (livePx > m_state.waitBreakLevel)
                                                       : (livePx < m_state.waitBreakLevel));
      if(!clearedLevel) return SIGNAL_NONE;

      // Must still be clear of an opposing H4 brick wall; once waitBreakLevel is genuinely
      // broken on an HVN deferral, do not double-block on the edge of the same HVN bin.
      if(m_state.h4WallAhead)
         return SIGNAL_NONE;

      string via = (m_state.waitReason != "") ? m_state.waitReason : "wall";
      outReason = StringFormat("Wave WAITING_BREAK cleared (%s @ %.2f)", via, m_state.waitBreakLevel);
      m_state.waitingBreak = false;
      m_state.waitReason   = "";
      m_state.phase        = WAVE_PHASE_EXPANSION;
      PersistState();
      return m_state.dir;
     }

   // Gate for Stage 4.2 Same-Wave Pullback Re-Entry: blocks broken/stopped waves,
   // active WAITING_BREAK deferrals (H4 wall / extreme HVN shelf), or brick walls.
   bool AllowPullbackReentry(bool enforceH4Wall, bool enforceExtremeHvn, string &outWhy)
     {
      outWhy = "";
      if(m_state.stoppedOnWave || m_state.maeInvalidated || m_state.phase == WAVE_PHASE_BROKEN)
        {
         outWhy = m_state.maeInvalidated
                  ? StringFormat("wave MAE invalidated (%.2f ATR >= %.2f ATR)", m_state.waveMaeAtr, m_maxWaveMaeAtr)
                  : "wave BROKEN / stopped out";
         return false;
        }
      if(m_state.barsAlive > 10 || m_state.waveMfeAtr > 2.50)
        {
         outWhy = StringFormat("wave aged/exhausted (bars=%d, MFE=%.2f ATR)", m_state.barsAlive, m_state.waveMfeAtr);
         return false;
        }
      if(m_state.priorChopProbe)
        {
         outWhy = StringFormat("prior 3-wave chop regime (chopRatio=%.2f < %.2f)", m_state.priorChopRatio, m_chopProbeThresh);
         return false;
        }
      if(m_state.waitingBreak || m_state.phase == WAVE_PHASE_WAITING_BREAK)
        {
         outWhy = StringFormat("wave WAITING_BREAK (%s @ %.2f)",
                               (m_state.waitReason != "" ? m_state.waitReason : "wall/HVN"),
                               m_state.waitBreakLevel);
         return false;
        }
      if(enforceH4Wall && m_state.h4WallAhead)
        {
         outWhy = "opposing H4 wall ahead";
         return false;
        }
      if(enforceExtremeHvn && m_state.vpDensity >= m_extremeHvnCap)
        {
         outWhy = StringFormat("extreme HVN shelf (%.2fx)", m_state.vpDensity);
         return false;
        }
      return true;
     }

   void ClearWait()
     {
      m_state.waitingBreak = false;
      m_state.waitReason   = "";
      PersistState();
     }
  };

#endif
