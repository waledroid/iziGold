// FlipEntryModule.mqh — Strategy Module 1 of 4:
// Primary 0.03 HalfTrend Flip Entry, 1.0 ATR Hard Broker Stop Loss,
// Live Intra-Bar EMA55 Crossover Detection & Confluence Gate Evaluation.
#ifndef XAU_MODULE_FLIP_ENTRY_MQH
#define XAU_MODULE_FLIP_ENTRY_MQH

#include <XauAssistant/Strategy.mqh>
#include <XauAssistant/SrZones.mqh>

class CFlipEntryModule
  {
public:
   // 1. Initial hard broker Stop Loss: 1.75 x ATR(14) on Gold, 2.00 x ATR(14) on Bitcoin.
   static double CalcInitialBrokerStop(ENUM_SIGNAL dir, double atr, double fallbackClose, ENUM_TIMEFRAMES tf, double stopAtrMult = 0.0)
     {
      double curPx = (dir == SIGNAL_BUY) ? SymbolInfoDouble(_Symbol, SYMBOL_ASK)
                                         : SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(curPx <= 0.0)
         curPx = (fallbackClose > 0.0) ? fallbackClose : iClose(_Symbol, tf, 1);
      if(atr > 0.0 && curPx > 0.0)
        {
         double mult = stopAtrMult;
         if(mult <= 0.0)
            mult = (StringFind(_Symbol, "BTC") >= 0) ? 2.00 : 1.75;
         double stop = (dir == SIGNAL_BUY) ? (curPx - mult * atr) : (curPx + mult * atr);
         return NormalizeDouble(stop, _Digits);
        }
      return 0.0;
     }

   // 2. Live intra-bar EMA55 crossover check (latches emaConfirmed = true once crossed).
   static bool CheckLiveEma55Crossover(int trend, ENUM_TIMEFRAMES tf, double ema0, double ema1,
                                       string id, int emaLen, long waveId, bool &emaConfirmed)
     {
      if(emaConfirmed) return true;
      if(trend != 0 && trend != 1) return false;
      double emaVal = (ema0 > 0.0) ? ema0 : ema1;
      if(emaVal <= 0.0) return false;
      double curPx = (trend == 0) ? SymbolInfoDouble(_Symbol, SYMBOL_BID)
                                  : SymbolInfoDouble(_Symbol, SYMBOL_ASK);
      if(curPx <= 0.0) curPx = iClose(_Symbol, tf, 0);
      if(curPx <= 0.0) return false;
      if((trend == 0 && curPx >= emaVal) || (trend == 1 && curPx <= emaVal))
        {
         emaConfirmed = true;
         PrintFormat("%s: [Module 1: FlipEntry] ✅ Live crossover beyond EMA%d (%.2f vs %.2f) — Pyramiding UNLOCKED for wave #%I64d",
                     id, emaLen, curPx, emaVal, waveId);
         return true;
        }
      return false;
     }

   // 3. Evaluate primary 0.03 flip signal after confluence gates.
   static ENUM_SIGNAL EvaluateFlipEntry(bool srClear, int trend, double confirmClose,
                                        long waveId, string id, int emaLen, bool emaConfirmed,
                                        string srTier, double srRoomAtr,
                                        string srBlockedKey, string srBlockedWaveKey, string srBlockedDirKey,
                                        bool &outFired, bool &outSrBlocked, int &outSrBlockedDir,
                                        long &outSrBlockedWave, string &outLastRefusalReason)
     {
      int wanted = (trend == 0) ? SIGNAL_BUY : SIGNAL_SELL;
      if(!srClear)
        {
         outLastRefusalReason = "S/R wall " + srTier;
         outSrBlocked = true;
         outSrBlockedDir = wanted;
         outSrBlockedWave = waveId;
         GlobalVariableSet(srBlockedKey, 1.0);
         GlobalVariableSet(srBlockedWaveKey, (double)waveId);
         GlobalVariableSet(srBlockedDirKey, (double)wanted);
         PrintFormat("%s: [Module 1: FlipEntry] ⏸️ %s DEFERRED — blocked by S/R %s wall (within %.2f ATR). Listening for S/R clearance to enter 0.03",
                     id, (wanted == SIGNAL_BUY ? "BUY" : "SELL"), srTier, srRoomAtr);
         return SIGNAL_NONE;
        }

      outFired = true;
      outSrBlocked = false;
      GlobalVariableSet(srBlockedKey, 0.0);
      outLastRefusalReason = "";
      if(trend == 0)
        {
         PrintFormat("%s: [Module 1: FlipEntry] ⚡ BUY 0.03 entered on HalfTrend flip at %.2f (wave #%I64d) — EMA%d %s",
                     id, confirmClose, waveId, emaLen, (emaConfirmed ? "ALIGNED" : "observing"));
         return SIGNAL_BUY;
        }
      PrintFormat("%s: [Module 1: FlipEntry] ⚡ SELL 0.03 entered on HalfTrend flip at %.2f (wave #%I64d) — EMA%d %s",
                  id, confirmClose, waveId, emaLen, (emaConfirmed ? "ALIGNED" : "observing"));
      return SIGNAL_SELL;
     }
  };

#endif
