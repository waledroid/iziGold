// SrBoxes.mqh — S/R zone outlines on the MT5 chart. Pure charting, like
// TradeBoxes.mqh: reads CSrZoneSet, draws, never touches trading state,
// every path best-effort. Support = LIGHT BLUE outline, resistance =
// LIGHT YELLOW outline (owner 2026-09-05; outline-only since 2026-10-01).
//
// Redesign upgrades:
//  - Right-edge discipline: ends cleanly at bar +3 (never slashes across TradeBoxes or VP)
//  - Visual height cap enforced via m_maxVisualHeightPts anchored to barrier edge
//  - Tier visual hierarchy on front barrier edge: H4 (2px solid), H1 (1px solid), M15 (1px dotted)
//  - Anti-overlap vertical nudge for stacked S/R labels + proximity (!) warning tag
#ifndef XAU_SRBOXES_MQH
#define XAU_SRBOXES_MQH
#include <iziWave/SrZones.mqh>

#define XAU_SR_PREFIX "xau_sr_"

enum ENUM_SR_WALL_STATE
  {
   SR_WALL_IDLE    = 0,
   SR_WALL_TESTING = 1,
   SR_WALL_ARMED   = 2
  };

struct SDrawnSrWall
  {
   string   name;
   string   tier;
   string   label;
   int      role;
   double   boxLo;
   double   boxHi;
   double   edge;
   datetime startT;
   datetime rightT;
   int      touches;
   bool     projected;
  };

class CSrBoxes
  {
private:
   CSrZoneSet  *m_zones;
   bool         m_show;
   bool         m_nearestOnly;
   int          m_maxSpanBars;
   double       m_maxVisualHeightPts;
   int          m_drawnVersion;
   datetime     m_rightEdge;
   double       m_placedLblPrices[16];
   int          m_placedLblCount;
   SDrawnSrWall m_drawnWalls[16];
   int          m_drawnWallCount;
   string       m_lastStateKey;
   string       m_lastArmedLabel;

   color Outline(int role) const
     {
      // Unblended border colours pinned to config/chart_spec.json sr_zones --
      // enforced by test_chart_spec.py. Support #add8e6, resistance #fff59d.
      // Outline-only zones use one border colour per role, with no fill.
      return (role == SR_ROLE_SUP) ? C'173,216,230' : C'255,245,157';
     }

   color TestingOutline() const
     {
      // Pinned to config/chart_spec.json sr_zones.states.testing.color (#f59e0b)
      return C'245,158,11';
     }

   color TestingFill() const
     {
      // Pre-blended blend_mt5(#f59e0b, 0.14) against #131722
      return C'51,42,31';
     }

   color ArmedOutline(int role) const
     {
      // Pinned to config/chart_spec.json sr_zones.states.armed_support (#00e5ff) / armed_resistance (#ff5722)
      return (role == SR_ROLE_SUP) ? C'0,229,255' : C'255,87,34';
     }

   color ArmedFill(int role) const
     {
      // Pre-blended blend_mt5(color, 0.24) against #131722
      return (role == SR_ROLE_SUP) ? C'14,72,87' : C'76,38,34';
     }

   string Name(string tier, int role, datetime born) const
     {
      return XAU_SR_PREFIX + tier + "_" + (role == SR_ROLE_RES ? "R" : "S") + "_" + (string)(long)born;
     }

   double ResolveLabelPrice(double desiredPrice, int role, double minGap)
     {
      double p = desiredPrice;
      if(minGap <= 0.0) return p;
      for(int attempt = 0; attempt < 6; attempt++)
        {
         bool clash = false;
         for(int i = 0; i < m_placedLblCount; i++)
           {
            if(MathAbs(p - m_placedLblPrices[i]) < minGap)
              {
               clash = true;
               break;
              }
           }
         if(!clash) break;
         p += (role == SR_ROLE_RES) ? minGap : -minGap;
        }
      if(m_placedLblCount < 16)
         m_placedLblPrices[m_placedLblCount++] = p;
      return p;
     }

   void DrawOne(string tier, const SrZone &z, datetime now, double curPrice, double approxAtr)
     {
      string name = Name(tier, z.role, z.born);
      datetime startT = z.born;
      int barSecs = PeriodSeconds(_Period);
      if(barSecs <= 0) barSecs = 900;
      if(m_maxSpanBars > 0)
        {
         datetime spanLimit = now - m_maxSpanBars * barSecs;
         if(startT < spanLimit) startT = spanLimit;
        }

      // Extra-slim uniform visual height across ALL S/R walls (H4, H1, M15) anchored to the active
      // barrier edge facing live price (keeps MT5 charts clean alongside live Fib levels).
      double uniformH = (approxAtr > 0.0) ? (0.07 * approxAtr) : (60.0 * _Point);
      if(m_maxVisualHeightPts > 0.0 && _Point > 0.0)
        {
         double capH = m_maxVisualHeightPts * _Point;
         if(approxAtr <= 0.0 && uniformH > capH) uniformH = capH;
        }
      if(uniformH <= 0.0) uniformH = 50.0 * _Point;

      double boxLo = z.lo;
      double boxHi = z.hi;
      if(z.role == SR_ROLE_RES)
        {
         boxLo = z.lo;
         boxHi = z.lo + uniformH;
        }
      else
        {
         boxHi = z.hi;
         boxLo = z.hi - uniformH;
        }

      // Barrier edge facing current price (Resistance floor = z.lo, Support ceiling = z.hi)
      double edge = (z.role == SR_ROLE_RES) ? boxLo : boxHi;
      // Right -> Left lane order: VP (bars+lbl) | space | Fib numbers | space | S/R wall numbers
      int visBars = (int)ChartGetInteger(0, CHART_VISIBLE_BARS);
      double shiftPct = ChartGetDouble(0, CHART_SHIFT_SIZE);
      if(visBars <= 10) visBars = 52;
      if(shiftPct <= 5.0) shiftPct = 32.0;
      int marginBars = (int)MathFloor(visBars * (shiftPct / 100.0)) - 1;
      if(marginBars < 8) marginBars = 8;
      if(marginBars > 24) marginBars = 24;
      int vpHistW = MathMin(6, MathMax(4, marginBars / 3));
      int fibEndBars = MathMax(3, marginBars - vpHistW - 6);
      int srEndBars = MathMin(0, fibEndBars - 6);
      datetime rightT = now + srEndBars * barSecs;

      color clr = Outline(z.role);

      // 1. Tier-weighted barrier edge (H4 = 2px solid, H1 = 1px solid, M15 = 1px dotted)
      int ribbonW = 1;
      ENUM_LINE_STYLE ribbonStyle = STYLE_SOLID;
      if(tier == "H4")      { ribbonW = 2; ribbonStyle = STYLE_SOLID; }
      else if(tier == "H1") { ribbonW = 1; ribbonStyle = STYLE_SOLID; }
      else                  { ribbonW = 1; ribbonStyle = STYLE_DOT;   }

      string lineName = name + "_ribbon";
      ObjectDelete(0, lineName);
      if(ObjectCreate(0, lineName, OBJ_TREND, 0, startT, edge, rightT, edge))
        {
         ObjectSetInteger(0, lineName, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, lineName, OBJPROP_WIDTH, ribbonW);
         ObjectSetInteger(0, lineName, OBJPROP_STYLE, ribbonStyle);
         ObjectSetInteger(0, lineName, OBJPROP_RAY_RIGHT, false);
         ObjectSetInteger(0, lineName, OBJPROP_BACK, true);
         ObjectSetInteger(0, lineName, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, lineName, OBJPROP_HIDDEN, true);
        }

      // 2. Zone body outline box (outline-only, dashed 1px — pinned to config/chart_spec.json)
      string boxName = name + "_box";
      ObjectDelete(0, boxName);
      if(boxHi > boxLo && ObjectCreate(0, boxName, OBJ_RECTANGLE, 0, startT, boxHi, rightT, boxLo))
        {
         ObjectSetInteger(0, boxName, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, boxName, OBJPROP_FILL, false);
         ObjectSetInteger(0, boxName, OBJPROP_STYLE, STYLE_DASH);
         ObjectSetInteger(0, boxName, OBJPROP_BACK, true);
         ObjectSetInteger(0, boxName, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, boxName, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, boxName, OBJPROP_WIDTH, 1);
        }

      // 3. Compact anti-overlap canonical 6-wall tag (H4.R3, H1.R2, M15.R1, M15.S1, H1.S2, H4.S3)
      string baseLbl = (z.label != "") ? z.label : SrWallLabel(tier, z.role);
      string touchSfx = z.projected ? "*" : StringFormat("·%d", z.touches);
      string tag = StringFormat(" %s%s", baseLbl, touchSfx);

      double minGap = (approxAtr > 0.0) ? (0.35 * approxAtr) : 0.0;
      double lblPrice = ResolveLabelPrice(edge, z.role, minGap);

      string lbl = name + "_lbl";
      ObjectDelete(0, lbl);
      if(ObjectCreate(0, lbl, OBJ_TEXT, 0, rightT, lblPrice))
        {
         ObjectSetString(0, lbl, OBJPROP_TEXT, tag);
         ObjectSetInteger(0, lbl, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, lbl, OBJPROP_FONTSIZE, 7);
         ObjectSetString(0, lbl, OBJPROP_FONT, "Consolas");
         ObjectSetInteger(0, lbl, OBJPROP_ANCHOR, (z.role == SR_ROLE_RES ? ANCHOR_RIGHT_LOWER : ANCHOR_RIGHT_UPPER));
         ObjectSetInteger(0, lbl, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, lbl, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, lbl, OBJPROP_BACK, false);
        }

      if(m_drawnWallCount < 16)
        {
         m_drawnWalls[m_drawnWallCount].name      = name;
         m_drawnWalls[m_drawnWallCount].tier      = tier;
         m_drawnWalls[m_drawnWallCount].label     = baseLbl;
         m_drawnWalls[m_drawnWallCount].role      = z.role;
         m_drawnWalls[m_drawnWallCount].boxLo     = boxLo;
         m_drawnWalls[m_drawnWallCount].boxHi     = boxHi;
         m_drawnWalls[m_drawnWallCount].edge      = edge;
         m_drawnWalls[m_drawnWallCount].startT    = startT;
         m_drawnWalls[m_drawnWallCount].rightT    = rightT;
         m_drawnWalls[m_drawnWallCount].touches   = z.touches;
         m_drawnWalls[m_drawnWallCount].projected = z.projected;
         m_drawnWallCount++;
        }
     }

   void ApplyWallState(const SDrawnSrWall &w, ENUM_SR_WALL_STATE st)
     {
      color idleClr = Outline(w.role);
      int idleW = (w.tier == "H4") ? 2 : 1;
      ENUM_LINE_STYLE idleStyle = (w.tier == "M15") ? STYLE_DOT : STYLE_SOLID;

      string lineName   = w.name + "_ribbon";
      string boxName    = w.name + "_box";
      string borderName = w.name + "_border";
      string lblName    = w.name + "_lbl";
      string touchSfx   = w.projected ? "*" : StringFormat("·%d", w.touches);

      if(st == SR_WALL_IDLE)
        {
         ObjectDelete(0, borderName);
         if(ObjectFind(0, lineName) >= 0)
           {
            ObjectSetInteger(0, lineName, OBJPROP_COLOR, idleClr);
            ObjectSetInteger(0, lineName, OBJPROP_WIDTH, idleW);
            ObjectSetInteger(0, lineName, OBJPROP_STYLE, idleStyle);
           }
         if(ObjectFind(0, boxName) >= 0)
           {
            ObjectSetInteger(0, boxName, OBJPROP_COLOR, idleClr);
            ObjectSetInteger(0, boxName, OBJPROP_FILL, false);
            ObjectSetInteger(0, boxName, OBJPROP_STYLE, STYLE_DASH);
            ObjectSetInteger(0, boxName, OBJPROP_WIDTH, 1);
           }
         if(ObjectFind(0, lblName) >= 0)
           {
            ObjectSetString(0, lblName, OBJPROP_TEXT, StringFormat(" %s%s", w.label, touchSfx));
            ObjectSetInteger(0, lblName, OBJPROP_COLOR, idleClr);
            ObjectSetInteger(0, lblName, OBJPROP_FONTSIZE, 7);
           }
         return;
        }

      color accentClr = (st == SR_WALL_ARMED) ? ArmedOutline(w.role) : TestingOutline();
      color fillClr   = (st == SR_WALL_ARMED) ? ArmedFill(w.role)    : TestingFill();
      string suffix   = (st == SR_WALL_ARMED) ? " *ARMED"            : " ~";

      if(ObjectFind(0, lineName) >= 0)
        {
         ObjectSetInteger(0, lineName, OBJPROP_COLOR, accentClr);
         ObjectSetInteger(0, lineName, OBJPROP_WIDTH, 2);
         ObjectSetInteger(0, lineName, OBJPROP_STYLE, STYLE_SOLID);
        }
      if(ObjectFind(0, boxName) >= 0)
        {
         ObjectSetInteger(0, boxName, OBJPROP_COLOR, fillClr);
         ObjectSetInteger(0, boxName, OBJPROP_FILL, true);
         ObjectSetInteger(0, boxName, OBJPROP_STYLE, STYLE_SOLID);
         ObjectSetInteger(0, boxName, OBJPROP_WIDTH, 1);
         ObjectSetInteger(0, boxName, OBJPROP_BACK, true);
        }
      if(w.boxHi > w.boxLo)
        {
         if(ObjectFind(0, borderName) < 0)
           {
            ObjectCreate(0, borderName, OBJ_RECTANGLE, 0, w.startT, w.boxHi, w.rightT, w.boxLo);
            ObjectSetInteger(0, borderName, OBJPROP_SELECTABLE, false);
            ObjectSetInteger(0, borderName, OBJPROP_HIDDEN, true);
            ObjectSetInteger(0, borderName, OBJPROP_BACK, true);
           }
         ObjectSetInteger(0, borderName, OBJPROP_COLOR, accentClr);
         ObjectSetInteger(0, borderName, OBJPROP_FILL, false);
         ObjectSetInteger(0, borderName, OBJPROP_STYLE, STYLE_SOLID);
         ObjectSetInteger(0, borderName, OBJPROP_WIDTH, 2);
        }
      if(ObjectFind(0, lblName) >= 0)
        {
         ObjectSetString(0, lblName, OBJPROP_TEXT, StringFormat(" %s%s%s", w.label, touchSfx, suffix));
         ObjectSetInteger(0, lblName, OBJPROP_COLOR, accentClr);
         ObjectSetInteger(0, lblName, OBJPROP_FONTSIZE, 8);
        }
     }

   double EstimateChartAtr() const
     {
      double sum = 0.0;
      int n = 0;
      for(int i = 1; i <= 14; i++)
        {
         double hi = iHigh(_Symbol, PERIOD_CURRENT, i);
         double lo = iLow(_Symbol, PERIOD_CURRENT, i);
         if(hi > lo) { sum += (hi - lo); n++; }
        }
      return (n > 0) ? (sum / n) : 0.0;
     }

public:
   CSrBoxes()
     : m_zones(NULL),
       m_show(false),
       m_nearestOnly(true),
       m_maxSpanBars(160),
       m_maxVisualHeightPts(3.0),
       m_drawnVersion(-1),
       m_rightEdge(0),
       m_placedLblCount(0),
       m_drawnWallCount(0),
       m_lastStateKey(""),
       m_lastArmedLabel("")
     {}

   void Init(CSrZoneSet *zones, bool show, bool nearestOnly = true, int maxSpanBars = 160, double maxVisualHeightPts = 3.0)
     {
      m_zones              = zones;
      m_show               = show;
      m_nearestOnly        = nearestOnly;
      m_maxSpanBars        = maxSpanBars;
      m_maxVisualHeightPts = maxVisualHeightPts;
      m_drawnVersion       = -1;
      m_rightEdge          = 0;
      m_placedLblCount     = 0;
      m_drawnWallCount     = 0;
      m_lastStateKey       = "";
      m_lastArmedLabel     = "";
      if(!m_show) Clear();
     }

   // Fast zero-flicker mid-bar state refresh (called every ~1s by VisualsModule).
   // Highlights the closest support/resistance wall when price enters <= 0.30 ATR (TESTING)
   // and elevates any wall actively armed by the EA's S/R watcher or H4 WAITING_BREAK (ARMED).
   void RefreshLiveState(double curPrice, double atrVal, string armedLabel = "")
     {
      if(!m_show || m_drawnWallCount <= 0) return;
      if(curPrice <= 0.0) curPrice = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(curPrice <= 0.0) curPrice = iClose(_Symbol, PERIOD_CURRENT, 0);
      double effAtr = (atrVal > 0.0) ? atrVal : EstimateChartAtr();
      m_lastArmedLabel = armedLabel;

      int closestRes = -1, closestSup = -1;
      double bestResDist = 1e18, bestSupDist = 1e18;
      double dists[16];
      for(int i = 0; i < m_drawnWallCount; i++)
        {
         double lo = m_drawnWalls[i].boxLo;
         double hi = m_drawnWalls[i].boxHi;
         double d = 0.0;
         if(curPrice < lo)      d = lo - curPrice;
         else if(curPrice > hi) d = curPrice - hi;
         dists[i] = d;
         if(m_drawnWalls[i].role == SR_ROLE_RES)
           {
            bool eligible = (curPrice <= hi + 0.30 * effAtr);
            if(eligible && d < bestResDist) { bestResDist = d; closestRes = i; }
           }
         else
           {
            bool eligible = (curPrice >= lo - 0.30 * effAtr);
            if(eligible && d < bestSupDist) { bestSupDist = d; closestSup = i; }
           }
        }

      ENUM_SR_WALL_STATE states[16];
      string key = armedLabel + "|";
      for(int i = 0; i < m_drawnWallCount; i++)
        {
         ENUM_SR_WALL_STATE st = SR_WALL_IDLE;
         if(armedLabel != "" && m_drawnWalls[i].label == armedLabel)
            st = SR_WALL_ARMED;
         else if(effAtr > 0.0 && (i == closestRes || i == closestSup) && dists[i] <= 0.30 * effAtr)
            st = SR_WALL_TESTING;
         states[i] = st;
         key += (string)(int)st;
        }

      if(key == m_lastStateKey) return;
      m_lastStateKey = key;

      for(int i = 0; i < m_drawnWallCount; i++)
         ApplyWallState(m_drawnWalls[i], states[i]);
      ChartRedraw();
     }

   // Call once per closed TRADE-TF bar (after CSrZoneSet.Update()).
   void Redraw()
     {
      if(!m_show || m_zones == NULL || !m_zones.Seeded()) return;
      datetime now = iTime(_Symbol, PERIOD_CURRENT, 0);
      if(now == 0) return;
      if(m_zones.Version() == m_drawnVersion && now == m_rightEdge) return;
      ObjectsDeleteAll(0, XAU_SR_PREFIX);
      m_placedLblCount = 0;
      m_drawnWallCount = 0;
      m_lastStateKey   = "";

      double curPrice = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(curPrice <= 0) curPrice = iClose(_Symbol, PERIOD_CURRENT, 0);
      double approxAtr = EstimateChartAtr();
      m_zones.EnsureSixWalls(curPrice);

      if(!m_nearestOnly)
        {
         for(int i = 0; i < m_zones.TierCount(); i++)
           {
            CSrZoneTier *t = m_zones.Tier(i);
            if(t == NULL) continue;
            for(int k = 0; k < t.Count(); k++)
              {
               SrZone z; t.Get(k, z);
               DrawOne(t.Name(), z, now, curPrice, approxAtr);
              }
           }
        }
      else
        {
         // Always render all 6 canonical walls: H4.S3, H1.S2, M15.S1, M15.R1, H1.R2, H4.R3
         for(int i = 0; i < m_zones.TierCount(); i++)
           {
            CSrZoneTier *t = m_zones.Tier(i);
            if(t == NULL) continue;
            SrZone zRes, zSup;
            if(t.GetCanonical(SR_ROLE_RES, zRes))
               DrawOne(t.Name(), zRes, now, curPrice, approxAtr);
            if(t.GetCanonical(SR_ROLE_SUP, zSup))
               DrawOne(t.Name(), zSup, now, curPrice, approxAtr);
           }
        }

      m_drawnVersion = m_zones.Version();
      m_rightEdge = now;
      RefreshLiveState(curPrice, approxAtr, m_lastArmedLabel);
      ChartRedraw();
     }

   void Clear()
     {
      ObjectsDeleteAll(0, XAU_SR_PREFIX);
      m_drawnVersion = -1;
      m_rightEdge = 0;
      m_placedLblCount = 0;
      m_drawnWallCount = 0;
      m_lastStateKey = "";
     }

   // Serialize the exact S/R walls currently drawn on MT5 so Webapp & Mini-App
   // render the exact same wall count, prices, labels, and touch counts.
   string WallsJson() const
     {
      if(!m_show || m_drawnWallCount <= 0) return "";
      string out = "[";
      int added = 0;
      for(int i = 0; i < m_drawnWallCount; i++)
        {
         SDrawnSrWall w = m_drawnWalls[i];
         if(w.boxHi <= w.boxLo) continue;
         if(added > 0) out += ",";
         string roleStr = (w.role == SR_ROLE_RES) ? "resistance" : "support";
         string srcStr  = w.projected ? "projected" : "fractal";
         out += StringFormat(
            "{\"label\":\"%s\",\"tier\":\"%s\",\"role\":\"%s\",\"lo\":%s,\"hi\":%s,\"born\":%I64d,\"touches\":%d,\"source\":\"%s\"}",
            w.label, w.tier, roleStr,
            DoubleToString(w.boxLo, _Digits),
            DoubleToString(w.boxHi, _Digits),
            (long)w.startT, w.touches, srcStr
         );
         added++;
        }
      out += "]";
      return (added > 0) ? out : "";
     }
  };
#endif
