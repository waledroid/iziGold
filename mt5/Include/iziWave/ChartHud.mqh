// ChartHud.mqh — Ultra-compact 1-line dark-glass status pill anchored to top-left.
// Pure charting: displays active lane + live trade telemetry (±R, $, SL/BE/TRAIL)
// OR a clean, human-readable one-line gate/wait summary (no raw stage jargon).
// Never touches trading/risk state; updates on state change or 1s cadence.
#ifndef XAU_CHARTHUD_MQH
#define XAU_CHARTHUD_MQH

#define XAU_HUD_PREFIX "xau_hud_"

class CChartHud
  {
private:
   bool     m_enabled;
   string   m_lastHash;
   int      m_x;
   int      m_y;
   int      m_w;
   int      m_h;

   void DrawPanel(string name, int x, int y, int w, int h, color bg, color border)
     {
      if(ObjectFind(0, name) < 0)
        {
         if(!ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0)) return;
         ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
         ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, BORDER_FLAT);
         ObjectSetInteger(0, name, OBJPROP_BACK, false);
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, name, OBJPROP_ZORDER, 10);
        }
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
      ObjectSetInteger(0, name, OBJPROP_XSIZE, w);
      ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, bg);
      ObjectSetInteger(0, name, OBJPROP_COLOR, border);
     }

   void DrawText(string name, int x, int y, string text, color clr, int fontSize = 8, string font = "Consolas")
     {
      if(ObjectFind(0, name) < 0)
        {
         if(!ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0)) return;
         ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_LEFT_UPPER);
         ObjectSetInteger(0, name, OBJPROP_ANCHOR, ANCHOR_LEFT_UPPER);
         ObjectSetInteger(0, name, OBJPROP_BACK, false);
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, name, OBJPROP_ZORDER, 11);
        }
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, x);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, y);
      ObjectSetString(0, name, OBJPROP_TEXT, text);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fontSize);
      ObjectSetString(0, name, OBJPROP_FONT, font);
     }

   static string Shorten(string s, int maxLen)
     {
      if(StringLen(s) <= maxLen) return s;
      return StringSubstr(s, 0, maxLen - 3) + "...";
     }

   static string FormatRegimeLabel(string raw)
     {
      string k = raw;
      StringTrimLeft(k);
      StringTrimRight(k);
      StringToLower(k);
      if(k == "") return "";
      if(k == "iziwave_core")  return "iziWave Core";
      if(k == "hybrid_runner") return "Hybrid Runner";
      if(k == "wave_rider")    return "Wave-Rider";
      if(k == "chop_defense")  return "Chop Defense";
      StringReplace(k, "_", " ");
      return k;
     }

   static string SummarizeReason(string raw, string waveDir, double vpVal, double vpVah)
     {
      string lo = raw;
      StringToLower(lo);

      if(StringFind(lo, "value area") >= 0)
        {
         if(waveDir == "SELL" && vpVal > 0.0)
            return "inside VA (need < " + DoubleToString(vpVal, _Digits) + ")";
         if(waveDir == "BUY" && vpVah > 0.0)
            return "inside VA (need > " + DoubleToString(vpVah, _Digits) + ")";
         return "inside value area";
        }
      if(StringFind(lo, "hvn") >= 0)            return "heavy volume chop";
      if(StringFind(lo, "s/r") >= 0 || StringFind(lo, "wall") >= 0) return "opposing S/R wall";
      if(StringFind(lo, "ema200") >= 0)         return "against EMA200";
      if(StringFind(lo, "htf") >= 0)            return "against HTF trend";
      if(StringFind(lo, "rsi") >= 0)            return "RSI extreme";
      if(StringFind(lo, "spread") >= 0)         return "spread too wide";
      if(StringFind(lo, "adx") >= 0 || StringFind(lo, "chop") >= 0) return "weak trend / chop";
      if(StringFind(lo, "news") >= 0)           return "USD news blackout";
      if(StringFind(lo, "window") >= 0)         return "outside trading window";
      if(StringFind(lo, "daily loss") >= 0)     return "daily loss limit";
      if(StringFind(lo, "kill") >= 0 || StringFind(lo, "drawdown") >= 0) return "drawdown limit";
      if(StringFind(lo, "exposure") >= 0)       return "daily exposure cap";
      return Shorten(raw, 34);
     }

public:
   CChartHud()
     : m_enabled(true),
       m_lastHash(""),
       m_x(10),
       m_y(24),
       m_w(300),
       m_h(26)
     {}

   void Init(bool enabled = true)
     {
      m_enabled  = enabled;
      m_lastHash = "";
      if(!m_enabled) Clear();
     }

   void Clear()
     {
      ObjectsDeleteAll(0, XAU_HUD_PREFIX);
      m_lastHash = "";
     }

   void Render(string lane,
               string execMode,
               string entryMode,
               bool   isTradingChart,
               bool   paused,
               bool   windowOpen,
               int    winStart,
               int    winEnd,
               double spreadPts,
               double spreadAtrRatio,
               double maxSpreadAtrRatio,
               int    openCount,
               string basketDir,
               double basketLots,
               double basketPnl,
               double basketR,
               string slState,
               string waveDir,
               string gateStatus,
               bool   gateBlocked,
               bool   vpEnabled,
               double vpVal,
               double vpPoc,
               double vpVah,
               double ddPct,
               double maxDdPct,
               double dailyLossPct,
               double maxDailyLossPct,
               bool   newsBlackout,
               string vpEnergyTag = "",
               string wavePhaseTag = "",
               bool   weekendClosed = false,
               bool   connected = true,
               string activeRegime = "")
     {
      if(!m_enabled) return;

      string line = "";
      color  clr  = C'180,192,210';
      color  accent = C'56,189,248';

      if(!isTradingChart)
        {
         line   = StringFormat("%s · MONITOR ONLY", lane);
         clr    = C'148,163,184';
         accent = C'100,116,139';
        }
      else if(!connected)
        {
         line   = StringFormat("%s · OFFLINE", lane);
         clr    = C'248,113,113';
         accent = C'239,83,80';
        }
      else if(openCount > 0)
        {
         string signR = (basketR >= 0.0) ? "+" : "";
         string signP = (basketPnl >= 0.0) ? "+" : "-";
         string vpSfx = (vpEnergyTag != "") ? ("  VP:" + vpEnergyTag) : "";
         line   = StringFormat("%s · %s %.2f (%d)  %s%.2fR  %s$%.2f  [%s]%s",
                               lane, basketDir, basketLots, openCount,
                               signR, basketR, signP, MathAbs(basketPnl), slState, vpSfx);
         clr    = (basketPnl >= 0.0) ? C'52,211,153' : C'248,113,113';
         accent = (basketPnl >= 0.0) ? C'38,166,154' : C'239,83,80';
        }
      else if(weekendClosed)
        {
         line   = StringFormat("%s · WEEKEND CLOSED", lane);
         clr    = C'148,163,184';
         accent = C'100,116,139';
        }
      else if(paused)
        {
         line   = StringFormat("%s · PAUSED", lane);
         clr    = C'245,197,66';
         accent = C'245,197,66';
        }
      else if(newsBlackout)
        {
         line   = StringFormat("%s · BLOCKED: USD news blackout", lane);
         clr    = C'245,158,11';
         accent = C'245,158,11';
        }
      else if(!windowOpen)
        {
         line   = StringFormat("%s · SLEEP (%02d-%02d srv)", lane, winStart, winEnd);
         clr    = C'148,163,184';
         accent = C'100,116,139';
        }
      else if(gateBlocked && gateStatus != "")
        {
         string why = SummarizeReason(gateStatus, waveDir, vpVal, vpVah);
         line   = StringFormat("%s · %s blocked: %s", lane, waveDir, why);
         clr    = C'251,191,36';
         accent = C'245,158,11';
        }
      else if(waveDir != "" && waveDir != "NONE")
        {
         string phSfx = (wavePhaseTag != "") ? (" [" + wavePhaseTag + "]") : "";
         string vpSfx = (vpEnergyTag != "") ? (" · VP " + vpEnergyTag) : "";
         line   = StringFormat("%s · %s%s%s", lane, waveDir, phSfx, vpSfx);
         clr    = (waveDir == "BUY") ? C'56,189,248' : C'251,146,60';
         accent = (waveDir == "BUY") ? C'30,144,255' : C'255,69,0';
        }
      else
        {
         line   = StringFormat("%s · FLAT — waiting for flip", lane);
         clr    = C'148,163,184';
         accent = C'71,85,105';
        }

      string regLbl = FormatRegimeLabel(activeRegime);
      string line2  = (isTradingChart && connected && regLbl != "") ? ("Regime: " + regLbl) : "";

      string hash = line + "|" + line2 + "|" + (string)(int)accent;
      if(hash == m_lastHash) return;
      m_lastHash = hash;

      // Remove unused legacy lines
      ObjectDelete(0, XAU_HUD_PREFIX + "l2");
      ObjectDelete(0, XAU_HUD_PREFIX + "l3");

      int maxChars = MathMax(StringLen(line), StringLen(line2));
      int cardW    = MathMax(220, MathMin(480, maxChars * 7 + 24));
      int cardH    = (line2 != "") ? 40 : m_h;
      m_w = cardW;

      DrawPanel(XAU_HUD_PREFIX + "bg",     m_x, m_y, m_w, cardH, C'15,19,29', C'42,49,66');
      DrawPanel(XAU_HUD_PREFIX + "accent", m_x, m_y, 3,   cardH, accent,      accent);
      DrawText(XAU_HUD_PREFIX + "l0",      m_x + 11, m_y + 5, line, clr, 8, "Consolas");
      if(line2 != "")
         DrawText(XAU_HUD_PREFIX + "l1", m_x + 11, m_y + 21, line2, C'148,163,184', 8, "Consolas");
      else
         ObjectDelete(0, XAU_HUD_PREFIX + "l1");
     }
  };
#endif
