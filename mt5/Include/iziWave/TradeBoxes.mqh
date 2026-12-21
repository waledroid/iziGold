// TradeBoxes.mqh — Strategy-accurate risk/reward & live management boxes on MT5.
// Pure charting: reads trade state passed in by the caller, never touches trading/risk state.
//
// Spatial contract (zero-collision layout inside 25% right shift):
//  - Candles <= bar 0 | S/R <= +3 | Active TradeBox: openBar .. bar 0 + 8 | VP: +10..+17
//
// Features:
//  - Pre-blended Risk/Profit zones synced to config/chart_spec.json (alpha 0.14)
//  - Live dynamic SL line & tag: SL (coral) -> BE (gold) -> TRAIL (cyan)
//  - Real strategy milestones: +0.50 ATR (ADD1/TP) & +1.00 ATR (ADD2)
//  - Live P&L / R-multiple badge pinned at right edge of Entry line
//  - Clean closed-trade footprint: strips intermediate labels, leaves compact ±R outcome pill
//  - Refined directional Entry arrows + compact Pyramid Add markers (+1 / +2)
#ifndef XAU_TRADEBOXES_MQH
#define XAU_TRADEBOXES_MQH

#define XAU_TR_PREFIX       "xau_tr_"
#define XAU_TR_RETAIN_COUNT 30

class CTradeBoxes
  {
private:
   bool     m_active;     // a basket is currently open and being tracked
   long     m_ticket;     // naming key, taken from the "open" event
   string   m_dir;        // "BUY" / "SELL"
   double   m_entry;
   double   m_sl;         // current live SL
   double   m_initialSl;  // initial SL (for R-multiple denominator & original risk box)
   double   m_atrVal;     // entry ATR snapshot for milestone lines
   datetime m_openTime;
   string   m_lastBadgeKey;

   // Pre-blended against #131722 at alpha=0.14 (pinned to config/chart_spec.json, enforced by test_chart_spec.py)
   color RiskColor()   { return C'49,30,38'; }
   color ProfitColor() { return C'23,48,45'; }

   string RiskName()      { return RiskNameFor(m_ticket); }
   string ProfitName()    { return ProfitNameFor(m_ticket); }
   string TpName()        { return TpNameFor(m_ticket); }
   string Tp2Name()       { return Tp2NameFor(m_ticket); }
   string SlName()        { return SlNameFor(m_ticket); }
   string EntryName()     { return EntryNameFor(m_ticket); }
   string TpLabelName()   { return TpLabelNameFor(m_ticket); }
   string Tp2LabelName()  { return Tp2LabelNameFor(m_ticket); }
   string SlLabelName()   { return SlLabelNameFor(m_ticket); }
   string BadgeName()     { return BadgeNameFor(m_ticket); }
   string ArrowName()     { return ArrowNameFor(m_ticket); }

   static string RiskNameFor(long ticket)      { return XAU_TR_PREFIX + (string)ticket + "_r"; }
   static string ProfitNameFor(long ticket)    { return XAU_TR_PREFIX + (string)ticket + "_g"; }
   static string TpNameFor(long ticket)        { return XAU_TR_PREFIX + (string)ticket + "_tp"; }
   static string Tp2NameFor(long ticket)       { return XAU_TR_PREFIX + (string)ticket + "_tp2"; }
   static string SlNameFor(long ticket)        { return XAU_TR_PREFIX + (string)ticket + "_sl"; }
   static string EntryNameFor(long ticket)     { return XAU_TR_PREFIX + (string)ticket + "_en"; }
   static string TpLabelNameFor(long ticket)   { return XAU_TR_PREFIX + (string)ticket + "_tplbl"; }
   static string Tp2LabelNameFor(long ticket)  { return XAU_TR_PREFIX + (string)ticket + "_tp2lbl"; }
   static string SlLabelNameFor(long ticket)   { return XAU_TR_PREFIX + (string)ticket + "_sllbl"; }
   static string EntryLabelNameFor(long ticket){ return XAU_TR_PREFIX + (string)ticket + "_enlbl"; }
   static string BadgeNameFor(long ticket)     { return XAU_TR_PREFIX + (string)ticket + "_b"; }
   static string ArrowNameFor(long ticket)     { return XAU_TR_PREFIX + (string)ticket + "_arr"; }
   static string AddMarkerFor(long ticket, int n) { return XAU_TR_PREFIX + (string)ticket + "_add" + (string)n; }

   void DrawRect(string name, datetime t1, double p1, datetime t2, double p2, color clr)
     {
      if(ObjectFind(0, name) < 0)
        {
         if(!ObjectCreate(0, name, OBJ_RECTANGLE, 0, t1, p1, t2, p2)) return;
         ObjectSetInteger(0, name, OBJPROP_FILL, true);
         ObjectSetInteger(0, name, OBJPROP_BACK, true);
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
        }
      else
        {
         ObjectSetInteger(0, name, OBJPROP_TIME, 0, t1);
         ObjectSetDouble(0, name, OBJPROP_PRICE, 0, p1);
         ObjectSetInteger(0, name, OBJPROP_TIME, 1, t2);
         ObjectSetDouble(0, name, OBJPROP_PRICE, 1, p2);
         ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, name, OBJPROP_FILL, true);
         ObjectSetInteger(0, name, OBJPROP_BACK, true);
        }
     }

   void DrawTrendLine(string name, datetime t1, double p1, datetime t2, double p2, color clr, ENUM_LINE_STYLE style, int width=1)
     {
      if(ObjectFind(0, name) < 0)
        {
         if(!ObjectCreate(0, name, OBJ_TREND, 0, t1, p1, t2, p2)) return;
         ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, false);
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, name, OBJPROP_BACK, false);
         ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, name, OBJPROP_WIDTH, width);
         ObjectSetInteger(0, name, OBJPROP_STYLE, style);
        }
      else
        {
         ObjectSetInteger(0, name, OBJPROP_TIME, 0, t1);
         ObjectSetDouble(0, name, OBJPROP_PRICE, 0, p1);
         ObjectSetInteger(0, name, OBJPROP_TIME, 1, t2);
         ObjectSetDouble(0, name, OBJPROP_PRICE, 1, p2);
         ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, name, OBJPROP_WIDTH, width);
         ObjectSetInteger(0, name, OBJPROP_STYLE, style);
        }
     }

   void DrawTextLabel(string name, datetime t, double p, string txt, color clr, int fontSize = 7)
     {
      if(ObjectFind(0, name) < 0)
        {
         if(!ObjectCreate(0, name, OBJ_TEXT, 0, t, p)) return;
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, name, OBJPROP_BACK, false);
         ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fontSize);
         ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
         ObjectSetString(0, name, OBJPROP_TEXT, txt);
         ObjectSetInteger(0, name, OBJPROP_ANCHOR, ANCHOR_LEFT);
        }
      else
        {
         ObjectSetInteger(0, name, OBJPROP_TIME, 0, t);
         ObjectSetDouble(0, name, OBJPROP_PRICE, 0, p);
         ObjectSetString(0, name, OBJPROP_TEXT, txt);
         ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fontSize);
        }
     }

   void ExtendRightEdge(string name, datetime t2)
     {
      if(ObjectFind(0, name) < 0) return;
      ObjectSetInteger(0, name, OBJPROP_TIME, 1, t2);
     }

   void MoveLabel(string name, datetime t2, double p=0.0)
     {
      if(ObjectFind(0, name) < 0) return;
      ObjectSetInteger(0, name, OBJPROP_TIME, 0, t2);
      if(p > 0.0) ObjectSetDouble(0, name, OBJPROP_PRICE, 0, p);
     }

   static long ParseTicket(string name)
     {
      int start = StringLen(XAU_TR_PREFIX);
      int end   = StringLen(name) - 2;   // trailing "_r" / "_g"
      if(end <= start) return -1;
      return StringToInteger(StringSubstr(name, start, end - start));
     }

   void Prune()
     {
      long tickets[];
      int total = ObjectsTotal(0, 0, OBJ_RECTANGLE);
      for(int i = 0; i < total; i++)
        {
         string name = ObjectName(0, i, 0, OBJ_RECTANGLE);
         if(StringFind(name, XAU_TR_PREFIX) != 0) continue;
         long tk = ParseTicket(name);
         if(tk <= 0) continue;
         bool seen = false;
         for(int j = 0; j < ArraySize(tickets); j++)
            if(tickets[j] == tk) { seen = true; break; }
         if(!seen)
           {
            int n = ArraySize(tickets);
            ArrayResize(tickets, n + 1);
            tickets[n] = tk;
           }
        }
      int n = ArraySize(tickets);
      if(n <= XAU_TR_RETAIN_COUNT) return;
      ArraySort(tickets);   // ascending -> oldest first
      int excess = n - XAU_TR_RETAIN_COUNT;
      for(int i = 0; i < excess; i++)
        {
         ObjectDelete(0, RiskNameFor(tickets[i]));
         ObjectDelete(0, ProfitNameFor(tickets[i]));
         ObjectDelete(0, TpNameFor(tickets[i]));
         ObjectDelete(0, Tp2NameFor(tickets[i]));
         ObjectDelete(0, SlNameFor(tickets[i]));
         ObjectDelete(0, EntryNameFor(tickets[i]));
         ObjectDelete(0, TpLabelNameFor(tickets[i]));
         ObjectDelete(0, Tp2LabelNameFor(tickets[i]));
         ObjectDelete(0, SlLabelNameFor(tickets[i]));
         ObjectDelete(0, EntryLabelNameFor(tickets[i]));
         ObjectDelete(0, BadgeNameFor(tickets[i]));
         ObjectDelete(0, ArrowNameFor(tickets[i]));
         for(int a = 1; a <= 4; a++)
            ObjectDelete(0, AddMarkerFor(tickets[i], a));
        }
     }

   void RenderActiveLayout(datetime t2)
     {
      if(m_sl <= 0.0 || m_entry <= 0.0) return;

      double refSl = (m_initialSl > 0.0) ? m_initialSl : m_sl;
      double rDist = MathAbs(m_entry - refSl);
      if(rDist <= 0.0) return;

      bool isBtc = (StringFind(_Symbol, "BTC") >= 0);
      double slMult = isBtc ? 2.0 : 1.75;
      double atrVal = (m_atrVal > 0.0) ? m_atrVal : (rDist / slMult);
      double add1Price = (m_dir == "BUY") ? m_entry + 0.50 * atrVal : m_entry - 0.50 * atrVal;
      double add2Price = (m_dir == "BUY") ? m_entry + 1.00 * atrVal : m_entry - 1.00 * atrVal;

      // Subtle pre-blended Risk and Target zones bounded strictly within the TradeBox lane (bar 0..+8)
      DrawRect(RiskName(),   m_openTime, MathMax(m_entry, m_sl),      t2, MathMin(m_entry, m_sl),      RiskColor());
      DrawRect(ProfitName(), m_openTime, MathMax(m_entry, add2Price), t2, MathMin(m_entry, add2Price), ProfitColor());

      // Milestone & management rails
      DrawTrendLine(TpName(),    m_openTime, add2Price, t2, add2Price, C'38,166,154',  STYLE_DOT,  1);
      DrawTrendLine(Tp2Name(),   m_openTime, add1Price, t2, add1Price, C'245,197,66',  STYLE_DOT,  1);
      DrawTrendLine(EntryName(), m_openTime, m_entry,   t2, m_entry,   C'148,163,184', STYLE_DOT,  1);

      // Dynamic SL styling: SL (coral) -> BE (gold) -> TRAIL (cyan)
      color  slClr = C'239,83,80';
      string slTag = " SL";
      bool isBe = (MathAbs(m_sl - m_entry) <= 0.08 * atrVal);
      bool isTrail = ((m_dir == "BUY" && m_sl > m_entry + 0.08 * atrVal) ||
                      (m_dir == "SELL" && m_sl < m_entry - 0.08 * atrVal));
      if(isTrail)
        {
         slClr = C'56,189,248';
         slTag = " TRAIL";
        }
      else if(isBe)
        {
         slClr = C'245,197,66';
         slTag = " BE";
        }
      DrawTrendLine(SlName(), m_openTime, m_sl, t2, m_sl, slClr, STYLE_DASH, 2);

      // Compact labels docked neatly at right edge of TradeBox (never reaching VP lane at +10..+17)
      datetime lblT = t2 - 2 * PeriodSeconds(PERIOD_CURRENT);
      if(lblT < m_openTime) lblT = m_openTime;
      DrawTextLabel(TpLabelName(),  lblT, add2Price, " +1.0A", C'38,166,154', 7);
      DrawTextLabel(Tp2LabelName(), lblT, add1Price, " +0.5A", C'245,197,66', 7);
      DrawTextLabel(SlLabelName(),  lblT, m_sl,      slTag,    slClr,         7);
     }

public:
   CTradeBoxes() : m_active(false), m_ticket(0), m_dir(""), m_entry(0), m_sl(0), m_initialSl(0), m_atrVal(0), m_openTime(0), m_lastBadgeKey("") {}

   double InitialRiskDist() const
     {
      if(!m_active || m_entry <= 0.0 || m_initialSl <= 0.0) return 0.0;
      return MathAbs(m_entry - m_initialSl);
     }

   double EntryPrice() const { return m_entry; }
   bool   IsActive()   const { return m_active; }

   void OnOpen(long ticket, string dir, double entry, double sl, double targetR = 0.5)
     {
      m_active       = true;
      m_ticket       = (ticket > 0) ? ticket : (long)TimeCurrent();
      m_lastBadgeKey = "";
      m_dir      = dir;
      m_entry    = entry;
      m_openTime = iTime(_Symbol, PERIOD_CURRENT, 0);

      bool isBtc = (StringFind(_Symbol, "BTC") >= 0);
      double slMult = isBtc ? 2.0 : 1.75;
      string initialRKey = "XAU_INITIAL_R_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol;
      double initR = GlobalVariableGet(initialRKey);
      if(initR > 0.0 && (sl <= 0.0 || MathAbs(entry - sl) < 0.5 * initR))
         sl = (dir == "BUY") ? entry - initR : entry + initR;

      m_sl        = sl;
      m_initialSl = sl;
      m_atrVal    = (initR > 0.0) ? (initR / slMult) : ((sl > 0.0) ? (MathAbs(entry - sl) / slMult) : 0.0);

      datetime t2 = m_openTime + 7 * PeriodSeconds(PERIOD_CURRENT);
      RenderActiveLayout(t2);

      // Refined entry arrow: clean teal (BUY) / coral (SELL), proportioned outside wick
      string arrowName = ArrowName();
      int arrowCode    = (dir == "BUY") ? 233 : 234;
      color arrowColor = (dir == "BUY") ? C'38,166,154' : C'239,83,80';
      double barRange  = iHigh(_Symbol, PERIOD_CURRENT, 0) - iLow(_Symbol, PERIOD_CURRENT, 0);
      if(barRange <= 0.0)
         barRange = iHigh(_Symbol, PERIOD_CURRENT, 1) - iLow(_Symbol, PERIOD_CURRENT, 1);
      double pad = (m_atrVal > 0.0) ? 0.35 * m_atrVal : ((barRange > 0.0) ? 0.5 * barRange : 15 * _Point);
      double arrowPrice = (dir == "BUY") ? (iLow(_Symbol, PERIOD_CURRENT, 0) - pad)
                                         : (iHigh(_Symbol, PERIOD_CURRENT, 0) + pad);

      ObjectDelete(0, arrowName);
      if(ObjectCreate(0, arrowName, OBJ_ARROW, 0, m_openTime, arrowPrice))
        {
         ObjectSetInteger(0, arrowName, OBJPROP_ARROWCODE, arrowCode);
         ObjectSetInteger(0, arrowName, OBJPROP_COLOR, arrowColor);
         ObjectSetInteger(0, arrowName, OBJPROP_WIDTH, 2);
         ObjectSetInteger(0, arrowName, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, arrowName, OBJPROP_HIDDEN, true);
         ObjectSetString(0, arrowName, OBJPROP_TOOLTIP, StringFormat("Entry %s @ %.2f", dir, entry));
        }

      Prune();
      ChartRedraw(0);
     }

   // Marks a pyramid add leg cleanly on the chart without spawning a new box
   void OnPyramidAdd(double addPrice, string dir, int legNum)
     {
      if(!m_active || m_ticket <= 0) return;
      datetime tNow = iTime(_Symbol, PERIOD_CURRENT, 0);
      if(tNow <= 0) return;
      string name = AddMarkerFor(m_ticket, legNum);
      double pad = (m_atrVal > 0.0) ? 0.25 * m_atrVal : 12 * _Point;
      double py  = (dir == "BUY") ? (iLow(_Symbol, PERIOD_CURRENT, 0) - pad)
                                  : (iHigh(_Symbol, PERIOD_CURRENT, 0) + pad);
      color clr  = (dir == "BUY") ? C'56,189,248' : C'251,146,60';
      DrawTextLabel(name, tNow, py, StringFormat("+%d", legNum), clr, 8);
      ChartRedraw(0);
     }

   // Live dynamic update: ratchets SL line/tag (SL -> BE -> TRAIL) and updates live ±R/$ badge
   void OnTickUpdate(double liveSl, double basketPnl, double rMultiple)
     {
      if(!m_active || m_ticket <= 0) return;
      datetime barTime = iTime(_Symbol, PERIOD_CURRENT, 0);
      if(barTime <= 0) return;
      datetime t2 = barTime + 7 * PeriodSeconds(PERIOD_CURRENT);

      bool slChanged = (liveSl > 0.0 && MathAbs(liveSl - m_sl) >= _Point);
      if(slChanged)
        {
         m_sl = liveSl;
         RenderActiveLayout(t2);
        }

      string signR = (rMultiple >= 0.0) ? "+" : "";
      string signP = (basketPnl >= 0.0) ? "+" : "-";
      string badge = StringFormat(" %s%.2fR (%s$%.2f)", signR, rMultiple, signP, MathAbs(basketPnl));
      color bClr   = (basketPnl >= 0.0) ? C'52,211,153' : C'248,113,113';
      datetime lblT = t2 - 2 * PeriodSeconds(PERIOD_CURRENT);
      if(lblT < m_openTime) lblT = m_openTime;
      string bKey = badge + "|" + (string)(long)lblT + "|" + (string)(int)bClr;
      if(slChanged || bKey != m_lastBadgeKey)
        {
         m_lastBadgeKey = bKey;
         DrawTextLabel(BadgeName(), lblT, m_entry, badge, bClr, 8);
        }
     }

   void RecoverLastTradeFromHistory(long magic)
     {
      datetime fromTime = TimeCurrent() - 7 * 86400;
      datetime toTime = TimeCurrent() + 60;
      if(!HistorySelect(fromTime, toTime)) return;

      int totalDeals = HistoryDealsTotal();
      long lastPosId = -1;
      datetime exitTime = 0;
      double exitPrice = 0;
      double exitProfit = 0;

      for(int i = totalDeals - 1; i >= 0; i--)
        {
         ulong dealTicket = HistoryDealGetTicket(i);
         if(dealTicket <= 0) continue;
         if(HistoryDealGetString(dealTicket, DEAL_SYMBOL) != _Symbol) continue;
         if(HistoryDealGetInteger(dealTicket, DEAL_MAGIC) != magic) continue;
         long entryType = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
         if(entryType == DEAL_ENTRY_OUT)
           {
            lastPosId  = (long)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID);
            exitTime   = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
            exitPrice  = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
            exitProfit = HistoryDealGetDouble(dealTicket, DEAL_PROFIT);
            break;
           }
        }
      if(lastPosId <= 0) return;

      datetime entryTime = 0;
      double entryPrice = 0;
      string dir = "";
      for(int i = 0; i < totalDeals; i++)
        {
         ulong dealTicket = HistoryDealGetTicket(i);
         if(dealTicket <= 0) continue;
         if(HistoryDealGetString(dealTicket, DEAL_SYMBOL) != _Symbol) continue;
         if(HistoryDealGetInteger(dealTicket, DEAL_MAGIC) != magic) continue;
         if((long)HistoryDealGetInteger(dealTicket, DEAL_POSITION_ID) == lastPosId)
           {
            long entryType = HistoryDealGetInteger(dealTicket, DEAL_ENTRY);
            if(entryType == DEAL_ENTRY_IN)
              {
               entryTime = (datetime)HistoryDealGetInteger(dealTicket, DEAL_TIME);
               entryPrice = HistoryDealGetDouble(dealTicket, DEAL_PRICE);
               long ptype = HistoryDealGetInteger(dealTicket, DEAL_TYPE);
               dir = (ptype == DEAL_TYPE_BUY) ? "BUY" : "SELL";
               break;
              }
           }
        }
      if(entryTime <= 0 || entryPrice <= 0) return;

      string initialRKey = "XAU_INITIAL_R_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol;
      double initR = GlobalVariableGet(initialRKey);
      double sl = 0;
      for(int i = 0; i < HistoryOrdersTotal(); i++)
        {
         ulong ordTicket = HistoryOrderGetTicket(i);
         if(ordTicket <= 0) continue;
         if((long)HistoryOrderGetInteger(ordTicket, ORDER_POSITION_ID) == lastPosId)
           {
            double ordSl = HistoryOrderGetDouble(ordTicket, ORDER_SL);
            if(ordSl > 0) { sl = ordSl; break; }
           }
        }

      bool isBtc = (StringFind(_Symbol, "BTC") >= 0);
      double slMult = isBtc ? 2.0 : 1.75;
      if(initR > 0.0 && (sl <= 0 || MathAbs(entryPrice - sl) < 0.5 * initR))
         sl = (dir == "BUY") ? entryPrice - initR : entryPrice + initR;
      if(sl <= 0) return;

      int inShift = iBarShift(_Symbol, PERIOD_CURRENT, entryTime, false);
      datetime openBar = (inShift >= 0) ? iTime(_Symbol, PERIOD_CURRENT, inShift) : entryTime;
      int outShift = iBarShift(_Symbol, PERIOD_CURRENT, exitTime, false);
      datetime exitBar = (outShift >= 0) ? iTime(_Symbol, PERIOD_CURRENT, outShift) + PeriodSeconds(PERIOD_CURRENT) : exitTime;
      datetime minExit = openBar + 3 * PeriodSeconds(PERIOD_CURRENT);
      if(exitBar < minExit) exitBar = minExit;

      double rDist = MathAbs(entryPrice - sl);
      if(rDist <= 0) return;
      double atrVal = (initR > 0.0) ? (initR / slMult) : (rDist / slMult);
      double targetPrice = (dir == "BUY") ? entryPrice + 1.0 * atrVal : entryPrice - 1.0 * atrVal;

      long tk = lastPosId;
      DrawRect(RiskNameFor(tk),   openBar, MathMax(entryPrice, sl),          exitBar, MathMin(entryPrice, sl),          RiskColor());
      DrawRect(ProfitNameFor(tk), openBar, MathMax(entryPrice, targetPrice), exitBar, MathMin(entryPrice, targetPrice), ProfitColor());
      DrawTrendLine(EntryNameFor(tk), openBar, entryPrice, exitBar, entryPrice, C'148,163,184', STYLE_DOT, 1);

      double moveR = ((dir == "BUY") ? (exitPrice - entryPrice) : (entryPrice - exitPrice)) / rDist;
      string outTxt = StringFormat(" %s%.2fR", (moveR >= 0.0 ? "+" : ""), moveR);
      color  outClr = (exitProfit >= 0.0) ? C'52,211,153' : C'248,113,113';
      DrawTextLabel(BadgeNameFor(tk), exitBar, exitPrice, outTxt, outClr, 7);

      Prune();
      ChartRedraw(0);
     }

   void RecoverFromPositions(long magic)
     {
      long     oldestTicket = -1;
      double   entry = 0, sl = 0;
      long     ptype = -1;
      datetime openTime = 0;
      for(int i = 0; i < PositionsTotal(); i++)
        {
         ulong tk = PositionGetTicket(i);
         if(tk == 0) continue;
         if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
         if(PositionGetInteger(POSITION_MAGIC) != magic) continue;
         long thisTicket = (long)PositionGetInteger(POSITION_TICKET);
         if(oldestTicket < 0 || thisTicket < oldestTicket)
           {
            oldestTicket = thisTicket;
            entry        = PositionGetDouble(POSITION_PRICE_OPEN);
            sl           = PositionGetDouble(POSITION_SL);
            ptype        = PositionGetInteger(POSITION_TYPE);
            openTime     = (datetime)PositionGetInteger(POSITION_TIME);
           }
        }
      if(oldestTicket <= 0)
        {
         RecoverLastTradeFromHistory(magic);
         return;
        }

      m_active       = true;
      m_ticket       = oldestTicket;
      m_lastBadgeKey = "";
      m_dir      = (ptype == POSITION_TYPE_BUY) ? "BUY" : "SELL";
      m_entry    = entry;
      m_sl       = sl;

      bool isBtc = (StringFind(_Symbol, "BTC") >= 0);
      double slMult = isBtc ? 2.0 : 1.75;
      string initialRKey = "XAU_INITIAL_R_" + (string)AccountInfoInteger(ACCOUNT_LOGIN) + "_" + _Symbol;
      double initR = GlobalVariableGet(initialRKey);
      m_initialSl = (initR > 0.0) ? ((m_dir == "BUY") ? entry - initR : entry + initR) : sl;
      if(m_sl <= 0.0) m_sl = m_initialSl;
      m_atrVal = (initR > 0.0) ? (initR / slMult) : ((m_initialSl > 0.0) ? (MathAbs(entry - m_initialSl) / slMult) : 0.0);

      int shift = (openTime > 0) ? iBarShift(_Symbol, PERIOD_CURRENT, openTime, false) : 0;
      m_openTime = (shift >= 0) ? iTime(_Symbol, PERIOD_CURRENT, shift) : iTime(_Symbol, PERIOD_CURRENT, 0);
      datetime tNow = iTime(_Symbol, PERIOD_CURRENT, 0);
      datetime t2   = tNow + 7 * PeriodSeconds(PERIOD_CURRENT);
      RenderActiveLayout(t2);
      Prune();
      ChartRedraw(0);
     }

   // Runs once per closed TRADE-TF bar (caller gates on OpenCount() > 0)
   void OnBarUpdate()
     {
      if(!m_active) return;
      datetime barTime = iTime(_Symbol, PERIOD_CURRENT, 0);
      if(barTime <= 0) return;
      datetime t2 = barTime + 7 * PeriodSeconds(PERIOD_CURRENT);
      datetime lblT = t2 - 2 * PeriodSeconds(PERIOD_CURRENT);
      if(lblT < m_openTime) lblT = m_openTime;

      if(m_sl > 0)
        {
         ExtendRightEdge(RiskName(), t2);
         ExtendRightEdge(ProfitName(), t2);
         ExtendRightEdge(TpName(), t2);
         ExtendRightEdge(Tp2Name(), t2);
         ExtendRightEdge(SlName(), t2);
         ExtendRightEdge(EntryName(), t2);

         MoveLabel(TpLabelName(),  lblT, 0.0);
         MoveLabel(Tp2LabelName(), lblT, 0.0);
         MoveLabel(SlLabelName(),  lblT, 0.0);
         MoveLabel(BadgeName(),    lblT, 0.0);
        }
      ChartRedraw(0);
     }

   // Fires once, on the basket-FINAL close — leaves a clean bounded box + compact ±R tag
   void OnClose(double exitPrice, double realizedPnl = 0.0)
     {
      if(!m_active) return;
      datetime closeTime = TimeCurrent();
      int exitShift = iBarShift(_Symbol, PERIOD_CURRENT, closeTime, false);
      datetime exitBar = (exitShift >= 0) ? iTime(_Symbol, PERIOD_CURRENT, exitShift) + PeriodSeconds(PERIOD_CURRENT) : closeTime;
      datetime minExit = m_openTime + 3 * PeriodSeconds(PERIOD_CURRENT);
      if(exitBar < minExit) exitBar = minExit;

      if(m_sl > 0)
        {
         ExtendRightEdge(RiskName(), exitBar);
         ExtendRightEdge(ProfitName(), exitBar);
         ExtendRightEdge(EntryName(), exitBar);
         // Strip noisy active milestone lines/labels from archived trade
         ObjectDelete(0, TpName());
         ObjectDelete(0, Tp2Name());
         ObjectDelete(0, SlName());
         ObjectDelete(0, TpLabelName());
         ObjectDelete(0, Tp2LabelName());
         ObjectDelete(0, SlLabelName());

         double rDist = MathAbs(m_entry - ((m_initialSl > 0.0) ? m_initialSl : m_sl));
         double moveR = (rDist > 0.0 && exitPrice > 0.0)
                          ? (((m_dir == "BUY") ? (exitPrice - m_entry) : (m_entry - exitPrice)) / rDist)
                          : 0.0;
         string outTxt = (MathAbs(realizedPnl) > 0.005)
                           ? StringFormat(" %s%.2fR (%s$%.2f)", (moveR >= 0.0 ? "+" : ""), moveR, (realizedPnl >= 0.0 ? "+" : "-"), MathAbs(realizedPnl))
                           : StringFormat(" %s%.2fR", (moveR >= 0.0 ? "+" : ""), moveR);
         color  outClr = (moveR >= 0.0) ? C'52,211,153' : C'248,113,113';
         DrawTextLabel(BadgeName(), exitBar, (exitPrice > 0.0 ? exitPrice : m_entry), outTxt, outClr, 7);
        }

      m_active = false;
      m_lastBadgeKey = "";
      ChartRedraw(0);
     }

   void Clear()
     {
      m_active = false;
      m_lastBadgeKey = "";
     }
  };
#endif
