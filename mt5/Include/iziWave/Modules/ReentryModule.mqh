// ReentryModule.mqh — Strategy Module 2 of 4:
// Always-On Continuous Re-Entry & S/R Recovery:
//   1. S/R Block Clearance (intra-bar 0.03 entry once opposing S/R wall clears)
//   2. Single Same-Wave Re-Entry (at most 1 re-entry per wave, tagged with wave time)
//   3. S/R Breakout Re-Entry (re-entry when price breaks past prior S/R exit level)
//   4. Downtime Catch-Up Guard
#ifndef XAU_MODULE_REENTRY_MQH
#define XAU_MODULE_REENTRY_MQH

#include <iziWave/Strategy.mqh>
#include <iziWave/SrZones.mqh>

class CReentryModule
  {
public:
   // 1. Missed-entry catch-up guards after downtime/restart.
   static bool CheckDowntimeCatchup(string id, bool catchupEnabled, int confirmShift,
                                    double confirmClose, long waveId, int catchupMaxAge,
                                    double atrVal, int trend, double slPx, string lastStoppedWaveKey,
                                    bool checkNotStopped = true, bool checkMaxAge = true, bool checkStopIntact = true)
     {
      if(!catchupEnabled)
        { Print(id + ": [Module 2: Reentry] catch-up disabled — stale entry suppressed"); return false; }
      if(confirmShift == 0 || confirmClose <= 0)
        { Print(id + ": [Module 2: Reentry] catch-up — no confirm bar recorded, suppressed"); return false; }
      if(checkNotStopped)
        {
         long stoppedWave = (long)GlobalVariableGet(lastStoppedWaveKey);
         if(waveId > 0 && waveId == stoppedWave)
           {
            PrintFormat("%s: [Module 2: Reentry] catch-up rejected — wave #%I64d already stopped out (managed by continuous re-entry)",
                        id, waveId);
            return false;
           }
        }
      int ageBars = confirmShift - 1;
      if(checkMaxAge && ageBars > catchupMaxAge)
        {
         PrintFormat("%s: [Module 2: Reentry] catch-up rejected — signal %d bars old (max %d)",
                     id, ageBars, catchupMaxAge);
         return false;
        }
      if(atrVal <= 0.0)
        { Print(id + ": [Module 2: Reentry] catch-up — ATR unavailable, suppressed"); return false; }
      if(checkStopIntact)
        {
         double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
         if(trend == 1)
           {
            if(slPx > 0.0 && bid >= slPx)
              { Print(id + ": [Module 2: Reentry] catch-up rejected — price above wave stop, thesis gone"); return false; }
           }
         else
           {
            if(slPx > 0.0 && bid <= slPx)
              { Print(id + ": [Module 2: Reentry] catch-up rejected — price below wave stop, thesis gone"); return false; }
           }
        }
      PrintFormat("%s: [Module 2: Reentry] catch-up entry — %s confirmed %d bars ago during downtime, guards passed",
                  id, trend == 1 ? "SELL" : "BUY", ageBars);
      return true;
     }

   // 2. Intra-bar S/R & VA block clearance: enters 0.03 immediately when an S/R- or VP-deferred
   //    flip clears the wall/Value Area — NEVER fires for window/EMA200-refused waves, and expires
   //    if price has already moved > maxChaseAtr (2.00 ATR) away from flip inception (confirmClose).
   static ENUM_SIGNAL CheckSrBlockClearance(string id, int trend, long waveId,
                                            double currentPx, double effAtr, double slPx,
                                            CSrZoneSet *srZones, bool srEnforced, double srRoomAtr, string srTiers,
                                            string activeWaveKey, string lastStoppedWaveKey,
                                            string srReentryArmedKey, string srBlockedKey,
                                            string srBlockedWaveKey,
                                            bool &outSrBlocked, int &outSrBlockedDir, long &outSrBlockedWave,
                                            bool &outFired, ENUM_SIGNAL &outLastRawSignal,
                                            string &outLastRefusalReason, double &outSl,
                                            bool checkWaveGuard = true, bool checkStopIntact = true, bool checkSrClear = true,
                                            double confirmClose = 0.0, double maxChaseAtr = 2.00)
     {
      outSl = 0.0;
      if(trend != 0 && trend != 1) return SIGNAL_NONE;

      // Guard 1: Only fire if this wave was genuinely deferred by S/R wall or Stage 7 VP
      // (survives MT5 restarts via persisted SrBlockedKey + SrBlockedWaveKey).
      bool isDeferred = (outSrBlocked && outSrBlockedWave == waveId);
      if(!isDeferred && waveId > 0 &&
         GlobalVariableGet(srBlockedKey) >= 0.5 &&
         (long)GlobalVariableGet(srBlockedWaveKey) == waveId)
        {
         isDeferred = true;
        }
      if(!isDeferred) return SIGNAL_NONE;

      if(checkWaveGuard)
        {
         long activeWave = (long)GlobalVariableGet(activeWaveKey);
         if(waveId > 0 && waveId == activeWave) return SIGNAL_NONE;

         long stoppedWave = (long)GlobalVariableGet(lastStoppedWaveKey);
         if(waveId > 0 && waveId == stoppedWave) return SIGNAL_NONE;

         if(GlobalVariableGet(srReentryArmedKey) > 0.5) return SIGNAL_NONE;
        }

      int wanted = (trend == 0) ? SIGNAL_BUY : SIGNAL_SELL;
      if(checkStopIntact)
        {
         if(wanted == SIGNAL_BUY  && slPx > 0.0 && currentPx <= slPx) return SIGNAL_NONE;
         if(wanted == SIGNAL_SELL && slPx > 0.0 && currentPx >= slPx) return SIGNAL_NONE;
        }

      // Guard 2: Max-chase cap from HalfTrend flip inception (default <= 2.00 ATR).
      if(maxChaseAtr > 0.0 && confirmClose > 0.0 && effAtr > 0.0)
        {
         double chaseDist = (wanted == SIGNAL_BUY) ? (currentPx - confirmClose) : (confirmClose - currentPx);
         if(chaseDist > maxChaseAtr * effAtr)
           {
            outSrBlocked = false;
            outSrBlockedWave = 0;
            GlobalVariableSet(srBlockedKey, 0.0);
            GlobalVariableSet(srBlockedWaveKey, 0.0);
            PrintFormat("%s: [Module 2: Reentry] 🛑 S/R/VA clearance expired — wave #%I64d already moved %.2f ATR > %.2f ATR max chase (flip=%.2f, px=%.2f)",
                        id, waveId, chaseDist / effAtr, maxChaseAtr, confirmClose, currentPx);
            return SIGNAL_NONE;
           }
        }

      if(checkSrClear && srZones != NULL && srEnforced)
        {
         double room = (srRoomAtr > 0 ? srRoomAtr : 0.3) * effAtr;
         string tierOut = "";
         int verdict = srZones.Verdict(wanted, currentPx, room, srTiers, tierOut);
         if(verdict == 0)
           {
            outSrBlocked = true;
            outSrBlockedDir = wanted;
            outSrBlockedWave = waveId;
            return SIGNAL_NONE;
           }
        }

      outSrBlocked = false;
      GlobalVariableSet(srBlockedKey, 0.0);
      GlobalVariableSet(srBlockedWaveKey, 0.0);
      outFired = true;
      outSl = slPx;
      outLastRawSignal = (ENUM_SIGNAL)wanted;
      outLastRefusalReason = "";
      PrintFormat("%s: [Module 2: Reentry] 🚀 S/R CLEAR! Price %.2f is clear on wave #%I64d — entering 0.03 %s (SL=%.2f)",
                  id, currentPx, waveId, (wanted == SIGNAL_BUY ? "BUY" : "SELL"), outSl);
      return (ENUM_SIGNAL)wanted;
     }

   // 3. Same-wave continuous re-entry (capped at 3 re-entries per wave, 2-bar cooldown).
   static ENUM_SIGNAL CheckSameWaveReentry(string id, ENUM_TIMEFRAMES tf, int trend, long waveId,
                                           datetime lastExitTime, double slPx, double emaVal, double ema21Val,
                                           CSrZoneSet *srZones, bool srEnforced, double srRoomAtr,
                                           string srTiers, double atrVal, string reentryCountKey,
                                           int &reentryCount, bool &emaConfirmed, bool &outFired,
                                           ENUM_SIGNAL &outLastRawSignal, string &outLastRefusalReason,
                                           double &outSl,
                                           bool checkCapLimit = true, bool checkCooldown = true,
                                           bool checkEma55Hold = true, bool checkDirEma21 = true,
                                           bool enableEma21Pullback = true, bool enableSrBounce = true,
                                           bool checkH4Wall = true, int maxReentries = 3)
     {
      outSl = 0.0;
      if(waveId <= 0 || (trend != 0 && trend != 1)) return SIGNAL_NONE;
      if(reentryCount == 0 && GlobalVariableCheck(reentryCountKey))
         reentryCount = (int)GlobalVariableGet(reentryCountKey);
      if(checkCapLimit && reentryCount >= maxReentries) return SIGNAL_NONE;

      if(checkCooldown && lastExitTime > 0 && TimeCurrent() - lastExitTime < 2 * PeriodSeconds(tf))
         return SIGNAL_NONE;

      int wanted = (trend == 0) ? SIGNAL_BUY : SIGNAL_SELL;
      double currentPx = (wanted == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                                : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(currentPx <= 0.0) return SIGNAL_NONE;

      if(wanted == SIGNAL_BUY  && slPx > 0.0 && currentPx <= slPx) return SIGNAL_NONE;
      if(wanted == SIGNAL_SELL && slPx > 0.0 && currentPx >= slPx) return SIGNAL_NONE;

      double c1 = iClose(_Symbol, tf, 1);
      double o1 = iOpen(_Symbol, tf, 1);
      double h1 = iHigh(_Symbol, tf, 1);
      double l1 = iLow(_Symbol, tf, 1);
      if(c1 <= 0.0 || o1 <= 0.0) return SIGNAL_NONE;

      if(emaVal > 0.0 && !emaConfirmed)
        {
         if((wanted == SIGNAL_BUY  && (c1 >= emaVal || currentPx >= emaVal)) ||
            (wanted == SIGNAL_SELL && (c1 <= emaVal || currentPx <= emaVal)))
            emaConfirmed = true;
        }

      // Hold structural trend side of EMA50 on the closed bar.
      if(checkEma55Hold && emaVal > 0.0)
        {
         if(wanted == SIGNAL_BUY && c1 <= emaVal)
           {
            outLastRefusalReason = "Waiting EMA50 hold";
            return SIGNAL_NONE;
           }
         if(wanted == SIGNAL_SELL && c1 >= emaVal)
           {
            outLastRefusalReason = "Waiting EMA50 hold";
            return SIGNAL_NONE;
           }
        }

      double effAtr = (atrVal > 0.0) ? atrVal : (10 * _Point);
      bool dirBar = (!checkDirEma21) || ((wanted == SIGNAL_BUY) ? (c1 > o1) : (c1 < o1));
      bool ema21Side = (!checkDirEma21) || (ema21Val <= 0.0) || ((wanted == SIGNAL_BUY) ? (c1 > ema21Val) : (c1 < ema21Val));

      // Trigger A: EMA21 Pullback-Resumption (closed directional bar back across EMA21).
      bool ema21Pullback = false;
      if(enableEma21Pullback && ema21Val > 0.0 && dirBar && ema21Side)
        {
         if(wanted == SIGNAL_BUY)
            ema21Pullback = (l1 <= ema21Val + 0.15 * effAtr);
         else
            ema21Pullback = (h1 >= ema21Val - 0.15 * effAtr);
        }

      // Trigger B: Aligned H1/H4 S/R Wall Rejection (ignore noisy M15 zones, require EMA21 side).
      string alignedTier = "";
      bool srBounce = false;
      if(enableSrBounce && srZones != NULL && dirBar && ema21Side)
        {
         string strongTiers = "";
         if(StringFind(srTiers, "H4") >= 0) strongTiers += "H4,";
         if(StringFind(srTiers, "H1") >= 0) strongTiers += "H1";
         if(StringLen(strongTiers) > 0)
           {
            int alignedRole = (wanted == SIGNAL_BUY) ? SR_ROLE_SUP : SR_ROLE_RES;
            srBounce = srZones.TouchedAlignedZone(alignedRole, l1, h1, 0.15 * effAtr, strongTiers, alignedTier);
           }
        }

      if(!ema21Pullback && !srBounce)
        {
         outLastRefusalReason = "Waiting EMA21 pullback or S/R bounce";
         return SIGNAL_NONE;
        }

      // Option B S/R Modulator: log opposing H4 wall ahead and let caller scale
      // same-wave re-entry down to a 0.65x probe instead of hard-blocking the wave.
      string wallTier = "";
      if(checkH4Wall && srZones != NULL && srEnforced && StringFind(srTiers, "H4") >= 0)
        {
         double room = (srRoomAtr > 0 ? srRoomAtr : 0.3) * atrVal;
         if(srZones.Verdict(wanted, currentPx, room, "H4", wallTier) == 0)
           {
            PrintFormat("%s: [Module 2: Reentry] Opposing %s wall ahead within %.2f ATR — entering 0.65x probe",
                        id, wallTier, (srRoomAtr > 0 ? srRoomAtr : 0.3));
           }
        }

      reentryCount++;
      GlobalVariableSet(reentryCountKey, (double)reentryCount);
      outFired = true;
      outSl = slPx;
      outLastRawSignal = (ENUM_SIGNAL)wanted;
      outLastRefusalReason = "";
      string via = (ema21Pullback && srBounce) ? ("EMA21+" + alignedTier + " bounce")
                 : (ema21Pullback ? "EMA21 pullback" : (alignedTier + " S/R bounce"));
      PrintFormat("%s: [Module 2: Reentry] 🚀 SAME-WAVE RE-ENTRY #%d (%s) for %s on wave #%I64d at %.2f (SL=%.2f)",
                  id, reentryCount, via, (wanted == SIGNAL_BUY ? "BUY" : "SELL"),
                  waveId, currentPx, outSl);
      return (ENUM_SIGNAL)wanted;
     }

   // 4. S/R wall breakout re-entry after an earlier S/R rejection exit.
   //    Requires a NEW bar closing strictly AFTER lastExitTime (never triggers on stale pre-exit bar[1])
   //    AND live price confirming the breakout beyond required clearance level.
   //    Optional escalation params let DecisionManager enforce wall far-edge clearance
   //    and stricter breakout proof (+buffer ATR & solid candle body) on extended waves
   //    without disarming on weak pokes.
   static bool CheckSrBreakoutReentry(double atr_value, bool conditionStillTrue,
                                      string srReentryArmedKey, string srExitPriceKey,
                                      string srReentryDirKey, string initialRKey,
                                      ENUM_SIGNAL &outSig, double &outSl, double &outExitPx,
                                      datetime lastExitTime = 0,
                                      double minBreakBufAtr = 0.0,
                                      double minBodyRatio = 0.0,
                                      double minClearPrice = 0.0)
     {
      outSig = SIGNAL_NONE;
      outSl = 0.0;
      outExitPx = 0.0;
      if(GlobalVariableGet(srReentryArmedKey) < 0.5) return false;

      if(!conditionStillTrue)
        {
         GlobalVariableSet(srReentryArmedKey, 0);
         Print("TradeManager: [Module 2: Reentry] S/R Breakout re-entry cancelled — HalfTrend flipped direction");
         return false;
        }

      // Guard against stale bar[1] firing 1 second after exit
      datetime bar1Open = iTime(_Symbol, _Period, 1);
      int barSecs = PeriodSeconds(_Period);
      if(bar1Open <= 0 || barSecs <= 0) return false;
      if(lastExitTime > 0 && (bar1Open + barSecs) <= lastExitTime)
         return false;

      double exitPx = GlobalVariableGet(srExitPriceKey);
      if(exitPx <= 0.0) { GlobalVariableSet(srReentryArmedKey, 0); return false; }

      long rDir = (long)GlobalVariableGet(srReentryDirKey);
      double o1 = iOpen(_Symbol, _Period, 1);
      double c1 = iClose(_Symbol, _Period, 1);
      double h1 = iHigh(_Symbol, _Period, 1);
      double l1 = iLow(_Symbol, _Period, 1);
      double currentPx = (rDir == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                              : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(currentPx <= 0.0) return false;

      double initR = GlobalVariableGet(initialRKey);
      if(initR <= 0.0 && atr_value > 0) initR = atr_value;

      // Optional solid-body filter (e.g., >= 45% of bar range on extended waves)
      if(minBodyRatio > 0.0)
        {
         double rng1 = h1 - l1;
         double body1 = MathAbs(c1 - o1);
         if(rng1 > 0.0 && (body1 / rng1) < minBodyRatio)
            return false;
        }

      double reqPx = exitPx;
      if(minBreakBufAtr > 0.0 && atr_value > 0.0)
         reqPx = (rDir == SIGNAL_BUY) ? (exitPx + minBreakBufAtr * atr_value)
                                      : (exitPx - minBreakBufAtr * atr_value);
      if(minClearPrice > 0.0)
        {
         if(rDir == SIGNAL_BUY  && minClearPrice > reqPx) reqPx = minClearPrice;
         if(rDir == SIGNAL_SELL && minClearPrice < reqPx) reqPx = minClearPrice;
        }

      // Require the breakout trigger candle bar[1] itself to close IN the direction of the
      // re-entry past reqPx (c1 > o1 && c1 > reqPx for BUY; c1 < o1 && c1 < reqPx for SELL).
      // Weak pokes or opposing candles stay armed without firing or cancelling.
      if(rDir == SIGNAL_BUY)
        {
         if(c1 > o1 && c1 > reqPx && currentPx > reqPx)
           {
            GlobalVariableSet(srReentryArmedKey, 0);
            outSig = SIGNAL_BUY;
            outSl = NormalizeDouble(currentPx - 1.0 * initR, _Digits);
            outExitPx = exitPx;
            PrintFormat("TradeManager: [Module 2: Reentry] 🚀 Breakout Re-Entry triggered for BUY! Bullish bar[1] close %.2f & live %.2f > req %.2f (exit %.2f)", c1, currentPx, reqPx, exitPx);
            return true;
           }
        }
      else if(rDir == SIGNAL_SELL)
        {
         if(c1 < o1 && c1 < reqPx && currentPx < reqPx)
           {
            GlobalVariableSet(srReentryArmedKey, 0);
            outSig = SIGNAL_SELL;
            outSl = NormalizeDouble(currentPx + 1.0 * initR, _Digits);
            outExitPx = exitPx;
            PrintFormat("TradeManager: [Module 2: Reentry] 🚀 Breakout Re-Entry triggered for SELL! Bearish bar[1] close %.2f & live %.2f < req %.2f (exit %.2f)", c1, currentPx, reqPx, exitPx);
            return true;
           }
        }
      return false;
     }
  };

#endif
