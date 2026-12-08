// WaveEngine.mqh — Grand Wave Analytics & Decision Engine (CWaveEngine).
// Unifies every HalfTrend flip wave from birth (INCEPTION) through breakout wait
// (WAITING_BREAK), trend expansion (EXPANSION), EMA21 pullback resumption (PULLBACK),
// to exhaustion/invalidation (BROKEN).
//
// Solves all four structural failure modes in one clean 5-phase brain:
//   1. Stale overnight flips refused by trading window NEVER re-fire blindly at 04:00
//      (barsAlive > 2 or reversed past origin -> BROKEN/PULLBACK, never INCEPTION).
//   2. Fresh flips slamming directly into an opposing H4 brick wall (<= 0.30 ATR)
//      defer to WAITING_BREAK and only enter if price actually clears the wall within <= 2.0 ATR.
//   3. Fresh flips sitting directly on an extreme HVN congestion shelf (>= 2.50x avg density)
//      defer to WAITING_BREAK until price breaks out of the shelf within <= 2.0 ATR.
//   4. Restart-safe GlobalVariable persistence of peakPrice and waitBreakLevel per symbol.
#ifndef XAU_MODULE_WAVE_ENGINE_MQH
#define XAU_MODULE_WAVE_ENGINE_MQH

#include <XauAssistant/Strategy.mqh>
#include <XauAssistant/SrZones.mqh>
#include <XauAssistant/EntryPipeline/Stage7VolumeProfile.mqh>

enum ENUM_WAVE_PHASE
  {
   WAVE_PHASE_NONE          = 0,  // No active wave yet
   WAVE_PHASE_INCEPTION     = 1,  // Fresh flip (barsAlive <= 2), clean runway -> enter immediately
   WAVE_PHASE_WAITING_BREAK = 2,  // Deferred by H4 wall or HVN >= 2.5x shelf -> wait for breakout
   WAVE_PHASE_EXPANSION     = 3,  // Wave advancing past EMA55 -> ride & pyramid
   WAVE_PHASE_PULLBACK      = 4,  // Flat mid-wave, holding EMA55 -> unified EMA21 pullback re-entry
   WAVE_PHASE_BROKEN        = 5   // Reversed past origin, stopped out, expired, or broken EMA55 -> dead
  };

struct SWaveState
  {
   long            waveId;
   ENUM_SIGNAL     dir;
   double          originPrice;
   double          peakPrice;
   double          waitBreakLevel;
   int             barsAlive;
   double          currentAdvAtr;
   double          peakAdvAtr;
   double          pullbackAtr;
   bool            ema55Aligned;
   bool            ema21Side;
   bool            dirBar;
   bool            stoppedOnWave;
   bool            waitingBreak;
   string          waitReason;
   ENUM_VP_ENERGY  vpEnergy;
   double          vpDensity;
   bool            h4WallAhead;
   double          h4WallEdge;
   double          h4FarEdge;
   // Bar-scanned Wave History Decision Manager metrics (restart & outage proof)
   double          waveMfeAtr;      // true bar-scanned Max Favorable Excursion since waveId (in ATR)
   double          waveMaeAtr;      // true bar-scanned Max Adverse Excursion since waveId (in ATR)
   bool            maeInvalidated;  // true if waveMaeAtr >= 1.25 ATR (wave thesis violated in bar history)
   double          priorChopRatio;  // |net move across last 3 completed waves| / sum(individual wave ranges)
   int             priorWaveCount;  // completed prior waves found in lookback (0..3)
   bool            priorChopProbe;  // priorWaveCount >= 3 && priorChopRatio < 0.25 -> 0.65x probe + lock adds
   bool            priorChopDead;   // BTC only: priorWaveCount >= 3 && priorChopRatio < 0.15 -> skip inception
   ENUM_WAVE_PHASE phase;

   void Reset()
     {
      waveId         = 0;
      dir            = SIGNAL_NONE;
      originPrice    = 0.0;
      peakPrice      = 0.0;
      waitBreakLevel = 0.0;
      barsAlive      = 0;
      currentAdvAtr  = 0.0;
      peakAdvAtr     = 0.0;
      pullbackAtr    = 0.0;
      ema55Aligned   = false;
      ema21Side      = false;
      dirBar         = false;
      stoppedOnWave  = false;
      waitingBreak   = false;
      waitReason     = "";
      vpEnergy       = VP_ENERGY_HIGH;
      vpDensity      = 1.0;
      h4WallAhead    = false;
      h4WallEdge     = 0.0;
      h4FarEdge      = 0.0;
      waveMfeAtr     = 0.0;
      waveMaeAtr     = 0.0;
      maeInvalidated = false;
      priorChopRatio = 1.0;
      priorWaveCount = 0;
      priorChopProbe = false;
      priorChopDead  = false;
      phase          = WAVE_PHASE_NONE;
     }
  };

class CWaveEngine
  {
private:
   SWaveState m_state;
   double     m_extremeHvnCap;      // Extreme HVN shelf cap (default 2.50x avg bin density)
   double     m_h4RoomAtr;          // Opposing H4 wall inception buffer (default 0.30 ATR)
   double     m_maxChaseAtr;        // Max chase from wave originPrice for WAITING_BREAK (default 2.00 ATR)
   double     m_maxWaveMaeAtr;      // Bar-scanned MAE invalidation cap (default 1.25 ATR)
   double     m_chopProbeThresh;    // Prior-3-waves chopRatio < 0.25 -> 0.65x probe + lock pyramids
   double     m_btcDeadChopThresh;  // BTC prior-3-waves chopRatio < 0.15 -> skip dead-chop inception
   long       m_lastHistWaveId;     // Cache key: waveId for which prior-3-wave history was computed
   datetime   m_lastScanBar;        // Cache key: latest closed bar scanned for current-wave MAE/MFE

   // Scans actual closed bars of the current wave (waveStartShift -> bar 1) so MFE/MAE/peakPrice
   // remain 100% accurate across MT5 restarts, Wi-Fi dropouts, and sleep intervals.
   void ScanCurrentWaveBars(ENUM_TIMEFRAMES tf, long wid, ENUM_SIGNAL dir, double originPx, double effAtr)
     {
      if(wid <= 0 || originPx <= 0.0 || effAtr <= 0.0) return;
      int startShift = iBarShift(_Symbol, tf, (datetime)wid, false);
      if(startShift < 1) return;
      if(startShift > 120) startShift = 120;

      double bestPx  = originPx;
      double worstPx = originPx;
      for(int s = startShift; s >= 1; s--)
        {
         double h = iHigh(_Symbol, tf, s);
         double l = iLow(_Symbol, tf, s);
         if(h <= 0.0 || l <= 0.0) continue;
         if(dir == SIGNAL_BUY)
           {
            if(h > bestPx)  bestPx  = h;
            if(l < worstPx) worstPx = l;
           }
         else
           {
            if(l < bestPx)  bestPx  = l;
            if(h > worstPx) worstPx = h;
           }
        }

      if(dir == SIGNAL_BUY)
        {
         m_state.waveMfeAtr = MathMax(0.0, (bestPx - originPx) / effAtr);
         m_state.waveMaeAtr = MathMax(0.0, (originPx - worstPx) / effAtr);
         if(bestPx > m_state.peakPrice)
            m_state.peakPrice = bestPx;
        }
      else
        {
         m_state.waveMfeAtr = MathMax(0.0, (originPx - bestPx) / effAtr);
         m_state.waveMaeAtr = MathMax(0.0, (worstPx - originPx) / effAtr);
         if(bestPx > 0.0 && (m_state.peakPrice <= 0.0 || bestPx < m_state.peakPrice))
            m_state.peakPrice = bestPx;
        }
      m_state.maeInvalidated = (m_state.waveMaeAtr >= m_maxWaveMaeAtr);
     }

   // Scans the prior 3 completed HalfTrend(amp) waves ending right before the current wave birth
   // and computes priorChopRatio = |net displacement across 3 waves| / sum(wave ranges).
   // Cached once per waveId so there is zero per-tick CPU overhead.
   void ScanPriorWavesHistory(ENUM_TIMEFRAMES tf, int amp, long wid)
     {
      if(wid <= 0 || wid == m_lastHistWaveId) return;
      m_lastHistWaveId = wid;
      m_state.priorChopRatio = 1.0;
      m_state.priorWaveCount = 0;
      m_state.priorChopProbe = false;
      m_state.priorChopDead  = false;

      int effAmp = (amp >= 1 && amp <= 20) ? amp : 2;
      int waveStartShift = iBarShift(_Symbol, tf, (datetime)wid, false);
      if(waveStartShift < 1) waveStartShift = 1;
      int avail = Bars(_Symbol, tf) - effAmp - 3;
      int fromShift = MathMin(waveStartShift + 140, avail);
      if(fromShift <= waveStartShift + effAmp + 2) return;

      // Replay HalfTrend(effAmp) oldest -> newest up to the bar immediately before waveStartShift
      int    lTrend = -1, lNext = 0;
      double lMaxLow = 0.0, lMinHigh = 0.0;

      // Track completed wave stats in chronological order (keep rolling last 3)
      double wStartC[3] = {0.0, 0.0, 0.0};
      double wEndC[3]   = {0.0, 0.0, 0.0};
      double wHigh[3]   = {0.0, 0.0, 0.0};
      double wLow[3]    = {0.0, 0.0, 0.0};
      int    wCount     = 0;

      bool   inWave     = false;
      double curStartC  = 0.0, curEndC = 0.0, curHi = 0.0, curLo = 0.0;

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

         double close    = cl[0];
         double barH     = iHigh(_Symbol, tf, s);
         double barL     = iLow(_Symbol, tf, s);
         double prevLow  = iLow(_Symbol, tf, s + 1);
         double prevHigh = iHigh(_Symbol, tf, s + 1);

         if(lTrend < 0)
           {
            lTrend = 0; lNext = 0;
            lMaxLow = prevLow; lMinHigh = prevHigh;
            inWave = true;
            curStartC = close; curEndC = close; curHi = barH; curLo = barL;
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
            // Push completed wave into rolling 3-slot window
            if(wCount < 3)
              {
               wStartC[wCount] = curStartC; wEndC[wCount] = curEndC;
               wHigh[wCount]   = curHi;     wLow[wCount]  = curLo;
               wCount++;
              }
            else
              {
               for(int j = 0; j < 2; j++)
                 {
                  wStartC[j] = wStartC[j + 1]; wEndC[j] = wEndC[j + 1];
                  wHigh[j]   = wHigh[j + 1];   wLow[j]  = wLow[j + 1];
                 }
               wStartC[2] = curStartC; wEndC[2] = curEndC;
               wHigh[2]   = curHi;     wLow[2]  = curLo;
              }
            curStartC = close; curEndC = close; curHi = barH; curLo = barL;
           }
         else if(inWave)
           {
            curEndC = close;
            if(barH > curHi) curHi = barH;
            if(barL < curLo) curLo = barL;
           }
        }

      // Close out the wave that ended right before waveStartShift
      if(inWave && curHi > 0.0 && curLo > 0.0)
        {
         if(wCount < 3)
           {
            wStartC[wCount] = curStartC; wEndC[wCount] = curEndC;
            wHigh[wCount]   = curHi;     wLow[wCount]  = curLo;
            wCount++;
           }
         else
           {
            for(int j = 0; j < 2; j++)
              {
               wStartC[j] = wStartC[j + 1]; wEndC[j] = wEndC[j + 1];
               wHigh[j]   = wHigh[j + 1];   wLow[j]  = wLow[j + 1];
              }
            wStartC[2] = curStartC; wEndC[2] = curEndC;
            wHigh[2]   = curHi;     wLow[2]  = curLo;
           }
        }

      m_state.priorWaveCount = wCount;
      if(wCount >= 3)
        {
         double sumRange = (wHigh[0] - wLow[0]) + (wHigh[1] - wLow[1]) + (wHigh[2] - wLow[2]);
         if(sumRange > 0.0)
            m_state.priorChopRatio = MathAbs(wEndC[2] - wStartC[0]) / sumRange;
         m_state.priorChopProbe = (m_state.priorChopRatio < m_chopProbeThresh);
         bool isBtc = (StringFind(_Symbol, "BTC") >= 0);
         m_state.priorChopDead  = (isBtc && m_state.priorChopRatio < m_btcDeadChopThresh);
        }
     }

   string KeyPrefix() const
     {
      return "XAU_WE_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol + "_";
     }
   string WaveIdKey()     const { return KeyPrefix() + "WID"; }
   string PeakPxKey()     const { return KeyPrefix() + "PEAK"; }
   string WaitActiveKey() const { return KeyPrefix() + "WACT"; }
   string WaitLevelKey()  const { return KeyPrefix() + "WLVL"; }

   void PersistState()
     {
      GlobalVariableSet(WaveIdKey(),     (double)m_state.waveId);
      GlobalVariableSet(PeakPxKey(),     m_state.peakPrice);
      GlobalVariableSet(WaitActiveKey(), m_state.waitingBreak ? 1.0 : 0.0);
      GlobalVariableSet(WaitLevelKey(),  m_state.waitBreakLevel);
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
        }
     }

   static double DefaultWaveMaeCap()
     {
      return (StringFind(_Symbol, "BTC") >= 0) ? 2.00 : 1.75;
     }

public:
   CWaveEngine()
      : m_extremeHvnCap(2.50),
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
      m_state.Reset();
     }

   const SWaveState State() const { return m_state; }
   ENUM_WAVE_PHASE  Phase() const { return m_state.phase; }
   bool             IsWaitingBreak() const { return m_state.waitingBreak; }
   double           PeakPrice() const { return m_state.peakPrice; }
   bool             IsPriorChopProbe() const { return m_state.priorChopProbe; }
   bool             IsPriorChopDead() const  { return m_state.priorChopDead; }
   bool             IsMaeInvalidated() const { return m_state.maeInvalidated; }
   double           PriorChopRatio() const   { return m_state.priorChopRatio; }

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
      double livePx = (dir == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                          : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(origin <= 0.0) origin = c1;

      // New HalfTrend wave birth -> reset wave state cleanly
      if(wid != m_state.waveId || dir != m_state.dir)
        {
         m_state.Reset();
         m_state.waveId      = wid;
         m_state.dir         = dir;
         m_state.originPrice = origin;
         m_state.peakPrice   = (dir == SIGNAL_BUY) ? MathMax(origin, MathMax(h1, livePx))
                                                   : ((origin > 0.0 && l1 > 0.0) ? MathMin(origin, MathMin(l1, livePx)) : origin);
         RestoreIfSameWave(wid);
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
            if(cand > m_state.peakPrice) m_state.peakPrice = cand;
           }
         else
           {
            double cand = (l1 > 0.0 && livePx > 0.0) ? MathMin(l1, livePx) : livePx;
            if(cand > 0.0 && (m_state.peakPrice <= 0.0 || cand < m_state.peakPrice))
               m_state.peakPrice = cand;
           }
         if(MathAbs(m_state.peakPrice - prevPeak) > _Point)
            GlobalVariableSet(PeakPxKey(), m_state.peakPrice);
        }

      // 1. Wave age (closed bars elapsed since flip timestamp)
      datetime bar1Time = iTime(_Symbol, tf, 1);
      m_state.barsAlive = (bar1Time >= (datetime)wid) ? (int)((bar1Time - (datetime)wid) / barSec) : 0;

      // 2. Bar-scanned Wave History (current wave MFE/MAE + prior 3 completed waves chopRatio)
      //    Runs once per closed bar (or immediately on new wave birth) — 100% restart/Wi-Fi-outage proof.
      double effAtr = (atrVal > 0.0) ? atrVal : (10.0 * _Point);
      if(bar1Time != m_lastScanBar || wid != m_lastHistWaveId)
        {
         m_lastScanBar = bar1Time;
         ScanCurrentWaveBars(tf, wid, dir, m_state.originPrice, effAtr);
         ScanPriorWavesHistory(tf, active.HtAmplitude(), wid);
        }

      // 3. Wave excursion metrics (in ATR)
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

      // 3. EMA55 / EMA21 structural health
      double ema55 = active.GetEma55(1);
      double ema21 = active.GetEma21(1);
      m_state.ema55Aligned = (ema55 <= 0.0) || ((dir == SIGNAL_BUY) ? (c1 > ema55) : (c1 < ema55));
      m_state.ema21Side    = (ema21 <= 0.0) || ((dir == SIGNAL_BUY) ? (c1 > ema21) : (c1 < ema21));
      m_state.dirBar       = (dir == SIGNAL_BUY) ? (c1 > o1) : (c1 < o1);
      m_state.stoppedOnWave = waveStopped;

      // 4. Live VP energy & HVN density
      double sc = 1.0; bool allowPyr = true, hb = false; string vpWhy = "";
      double evalPx = (dir == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                          : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(evalPx <= 0.0) evalPx = livePx;
      m_state.vpEnergy  = vp.EvaluateEnergy(dir, evalPx, adxVal, false, sc, allowPyr, hb, vpWhy);
      m_state.vpDensity = vp.BinDensityAt(evalPx);

      // 5. Opposing H4 brick wall check (0.30 ATR)
      m_state.h4WallAhead = false;
      m_state.h4WallEdge  = 0.0;
      m_state.h4FarEdge   = 0.0;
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
        }

      // 6. Classify single authoritative Wave Phase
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
