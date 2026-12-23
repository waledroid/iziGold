// ChartWorkspace.mqh — Chart layout, duplicate-chart pruning, and companion
// Gold/BTC auto-spawn orchestration extracted from XauAssistant.mq5.
#ifndef XAU_CHART_WORKSPACE_MQH
#define XAU_CHART_WORKSPACE_MQH

class CChartWorkspace
  {
private:
   bool     m_viewApplied;
   datetime m_lastCompanionCheck;

   static bool FindSymbolCandidate(const string &candidates[], string &outSym)
     {
      outSym = "";
      bool isCustom = false;
      for(int i = 0; i < ArraySize(candidates); i++)
        {
         if(candidates[i] != "" && SymbolExist(candidates[i], isCustom))
           {
            outSym = candidates[i];
            return true;
           }
        }
      return false;
     }

public:
   CChartWorkspace() : m_viewApplied(false), m_lastCompanionCheck(0) {}

   static bool IsGoldSymbol(const string sym)
     {
      return (StringFind(sym, "XAU") >= 0 || StringFind(sym, "xau") >= 0 ||
              StringFind(sym, "GOLD") >= 0 || StringFind(sym, "gold") >= 0);
     }

   static bool IsBtcSymbol(const string sym)
     {
      return (StringFind(sym, "BTC") >= 0 || StringFind(sym, "btc") >= 0);
     }

   void EnsureChartView()
     {
      if(m_viewApplied) return;
      ChartSetInteger(0, CHART_SCALE, 4);
      ChartSetInteger(0, CHART_SHIFT, true);
      ChartSetDouble(0, CHART_SHIFT_SIZE, 32.0);
      ChartSetInteger(0, CHART_AUTOSCROLL, false);
      ChartSetInteger(0, CHART_SHOW_TRADE_HISTORY, false);
      ObjectsDeleteAll(0, "autotrade #");
      ChartNavigate(0, CHART_END, 0);
      ChartRedraw(0);
      m_viewApplied = true;
     }

   static void PruneDuplicateAndForeignCharts()
     {
      long cid = ChartFirst();
      while(cid >= 0)
        {
         long nextCid = ChartNext(cid);
         if(cid != ChartID())
           {
            string cSym = ChartSymbol(cid);
            if(StringLen(cSym) == 0) { cid = nextCid; continue; }
            ENUM_TIMEFRAMES cTf = ChartPeriod(cid);
            bool isGold = IsGoldSymbol(cSym);
            bool isBtc  = IsBtcSymbol(cSym);

            if(IsGoldSymbol(_Symbol) && isGold && cTf == Period())
              {
               PrintFormat("iziWave: closing duplicate Gold %s chart (sym=%s, id=%I64d)", EnumToString(cTf), cSym, cid);
               ChartClose(cid);
              }
            else if(IsBtcSymbol(_Symbol) && isBtc && cTf == Period())
              {
               PrintFormat("iziWave: closing duplicate Bitcoin %s chart (sym=%s, id=%I64d)", EnumToString(cTf), cSym, cid);
               ChartClose(cid);
              }
            else if(!isGold && !isBtc)
              {
               PrintFormat("iziWave: closing non-whitelisted chart (sym=%s, id=%I64d)", cSym, cid);
               ChartClose(cid);
              }
           }
         cid = nextCid;
        }
     }

   // Ensures the companion chart (BTC when running on Gold, Gold when running on BTC)
   // is open and has an EA attached. Returns a chart ID needing ApplyIziTemplate() or 0.
   long CheckCompanionChart(bool autoSpawn, string btcPreferred, ENUM_TIMEFRAMES btcTf)
     {
      if(!autoSpawn) return 0;
      bool wantBtc = IsGoldSymbol(_Symbol);
      bool wantXau = IsBtcSymbol(_Symbol);
      if(!wantBtc && !wantXau) return 0;

      datetime now = TimeCurrent();
      if(now - m_lastCompanionCheck < 15) return 0;
      m_lastCompanionCheck = now;

      for(long cid = ChartFirst(); cid >= 0; cid = ChartNext(cid))
        {
         string sym = ChartSymbol(cid);
         bool match = wantBtc ? IsBtcSymbol(sym) : IsGoldSymbol(sym);
         if(!match) continue;
         if(ChartGetString(cid, CHART_EXPERT_NAME) != "")
            return 0; // Companion already running with EA attached
         PrintFormat("iziWave: found %s chart (id %I64d) without EA, applying template...", sym, cid);
         return cid;
        }

      string targetSym = "";
      ENUM_TIMEFRAMES targetTf = wantBtc ? btcTf : PERIOD_M15;
      if(wantBtc)
        {
         string cands[] = {btcPreferred, "BTCUSD", "BTCUSDm", "BTCUSDc", "BTCUSD.raw", "BTCUSD.r", "BTCUSDT", "BTCUSD.a", "BTCUSDto"};
         if(!FindSymbolCandidate(cands, targetSym))
           {
            Print("iziWave: auto-spawn BTC skipped (no matching Bitcoin symbol found in Market Watch)");
            return 0;
           }
        }
      else
        {
         string cands[] = {"XAUUSD", "XAUUSDm", "XAUUSDc", "XAUUSD.raw", "XAUUSD.r", "GOLD", "XAUUSD.a", "XAUUSDto"};
         if(!FindSymbolCandidate(cands, targetSym))
           {
            Print("iziWave: auto-spawn Gold skipped (no matching Gold symbol found in Market Watch)");
            return 0;
           }
        }

      SymbolSelect(targetSym, true);
      long newCid = ChartOpen(targetSym, targetTf);
      if(newCid > 0)
         PrintFormat("iziWave: auto-spawned %s %s chart (id %I64d)", targetSym, EnumToString(targetTf), newCid);
      return newCid;
     }
  };

#endif
