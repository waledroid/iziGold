// WaveTypes.mqh — Shared data structures for the Central Wave Info Module
// and all plug-and-play subscriber modules on CModuleBus.
#ifndef IZIWAVE_CORE_WAVE_TYPES_MQH
#define IZIWAVE_CORE_WAVE_TYPES_MQH

#include <iziWave/Strategy.mqh>
#include <iziWave/EntryPipeline/Stage7VolumeProfile.mqh>

#define WAVE_HISTORY_CAP 5

enum ENUM_WAVE_PHASE
  {
   WAVE_PHASE_NONE          = 0,  // No active wave yet
   WAVE_PHASE_INCEPTION     = 1,  // Fresh flip (barsAlive <= 2), clean runway
   WAVE_PHASE_WAITING_BREAK = 2,  // Deferred by H4 wall or HVN >= 2.5x shelf
   WAVE_PHASE_EXPANSION     = 3,  // Open basket riding wave
   WAVE_PHASE_PULLBACK      = 4,  // Flat mid-wave, holding EMA55
   WAVE_PHASE_BROKEN        = 5   // Reversed past origin, stopped out, expired, or broken EMA55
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

   // 5. Wall & Wait State Overlay
   bool               stoppedOnWave;
   bool               waitingBreak;
   string             waitReason;
   bool               h4WallAhead;
   double             h4WallEdge;
   double             h4FarEdge;

   // 6. Bar-Scanned Wave History Metrics (restart & outage proof)
   double             waveMfeAtr;       // bar-scanned Max Favorable Excursion since flip (in ATR)
   double             waveMaeAtr;       // bar-scanned Max Adverse Excursion since flip (in ATR)
   bool               maeInvalidated;   // true if waveMaeAtr >= m_maxWaveMaeAtr
   double             priorChopRatio;   // |net move across last 3 completed waves| / sum(wave ranges)
   int                priorWaveCount;   // completed prior waves found in lookback (0..5)
   bool               priorChopProbe;   // priorWaveCount >= 3 && priorChopRatio < 0.25 -> 0.65x probe + lock adds
   bool               priorChopDead;    // BTC only: priorWaveCount >= 3 && priorChopRatio < 0.15 -> defer into WAITING_BREAK on 3-wave box
   double             priorChopBoxHigh; // highest high across the last 3 completed waves
   double             priorChopBoxLow;  // lowest low across the last 3 completed waves
   double             localChopRatio;   // local bar-window efficiency |C[1] - C[N]| / sum(ranges) over last 16 closed bars
   bool               localChopActive;  // localChopRatio < 0.25 && adxVal < 20.0 -> local sideways chop gate
   double             localChopBoxHigh; // highest high across the local 16-bar window
   double             localChopBoxLow;  // lowest low across the local 16-bar window

   // 6b. Pure-Facts Fibonacci Anchors (derived from swingStartPrice -> peakPrice & m_history[0])
   double             fibRet382;             // 38.2% pullback level of current wave
   double             fibRet500;             // 50.0% pullback level of current wave
   double             fibRet618;             // 61.8% pullback level of current wave
   double             fibRet786;             // 78.6% pullback level of current wave
   double             fibExt1272;            // 127.2% extension of prior completed wave range
   double             fibExt1618;            // 161.8% extension of prior completed wave range
   double             fibCurRetracePct;      // live pullback fraction of current wave (0.0 at peak, 0.382..0.618 golden pocket; -1 if n/a)
   double             fibPriorFlipRetracePct;// fraction of prior wave range retraced at current flip originPrice (-1 if n/a)
   double             fibCurExtPct;          // current wave advance / prior wave range (e.g. 1.272, 1.618; -1 if n/a)
   double             fibPriorRange;         // high - low of m_history[0] (0 if n/a)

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
      priorChopBoxHigh   = 0.0;
      priorChopBoxLow    = 0.0;
      localChopRatio     = 1.0;
      localChopActive    = false;
      localChopBoxHigh   = 0.0;
      localChopBoxLow    = 0.0;
      fibRet382          = 0.0;
      fibRet500          = 0.0;
      fibRet618          = 0.0;
      fibRet786          = 0.0;
      fibExt1272         = 0.0;
      fibExt1618         = 0.0;
      fibCurRetracePct   = -1.0;
      fibPriorFlipRetracePct = -1.0;
      fibCurExtPct       = -1.0;
      fibPriorRange      = 0.0;
      phase              = WAVE_PHASE_NONE;
      category           = WAVE_CAT_UNKNOWN;
     }
  };

#endif
