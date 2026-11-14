// SrBoxes.mqh — S/R zone outlines on the MT5 chart. Pure charting, like
// TradeBoxes.mqh: reads CSrZoneSet, draws, never touches trading state,
// every path best-effort. Support = LIGHT BLUE outline, resistance =
// LIGHT YELLOW outline (owner 2026-09-05; outline-only since 2026-10-01).
// One prefix,
// "xau_sr_", so ObjectsDeleteAll clears everything; the whole set is
// rebuilt only when the engine's version changes or a new chart bar opens
// (right edge tracks the forming bar). Dead zones are DELETED, not kept as
// history — a stale S/R box is misinformation.
#ifndef XAU_SRBOXES_MQH
#define XAU_SRBOXES_MQH
#include <XauAssistant/SrZones.mqh>

#define XAU_SR_PREFIX "xau_sr_"

class CSrBoxes
  {
private:
   CSrZoneSet *m_zones;
   bool        m_show;
   bool        m_nearestOnly;
   int         m_maxSpanBars;
   double      m_maxVisualHeightPts;
   int         m_drawnVersion;
   datetime    m_rightEdge;

   color Outline(int role) const
     {
      // Unblended border colours pinned to config/chart_spec.json sr_zones --
      // enforced by test_chart_spec.py. Support #add8e6, resistance #fff59d.
      // Outline-only zones use one border colour per role, with no fill.
      return (role == SR_ROLE_SUP) ? C'173,216,230' : C'255,245,157';
     }

   string Name(string tier, int role, datetime born) const
     {
      return XAU_SR_PREFIX + tier + "_" + (role == SR_ROLE_RES ? "R" : "S") + "_" + (string)(long)born;
     }

   void DrawOne(string tier, const SrZone &z, datetime now)
     {
      string name = Name(tier, z.role, z.born);
      datetime startT = z.born;
      int barSecs = PeriodSeconds(_Period);
      if(m_maxSpanBars > 0)
        {
         datetime spanLimit = now - m_maxSpanBars * barSecs;
         if(startT < spanLimit) startT = spanLimit;
        }

      // Barrier edge facing current price (Resistance floor = z.lo, Support ceiling = z.hi)
      double edge = (z.role == SR_ROLE_RES) ? z.lo : z.hi;
      datetime rightT = now + 24 * barSecs; // extends past forming bar into right margin

      color clr = Outline(z.role);

      // 1. Crisp 3px height solid rectangle ribbon (OBJ_TREND with width=3)
      string lineName = name + "_ribbon";
      ObjectDelete(0, lineName);
      if(ObjectCreate(0, lineName, OBJ_TREND, 0, startT, edge, rightT, edge))
        {
         ObjectSetInteger(0, lineName, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, lineName, OBJPROP_WIDTH, 3);          // EXACT 3 PIXELS THICK
         ObjectSetInteger(0, lineName, OBJPROP_STYLE, STYLE_SOLID);
         ObjectSetInteger(0, lineName, OBJPROP_RAY_RIGHT, false);
         ObjectSetInteger(0, lineName, OBJPROP_BACK, false);        // Cleanly in front
         ObjectSetInteger(0, lineName, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, lineName, OBJPROP_HIDDEN, true);
        }

      // 2. Zone body box showing the institutional zone depth
      string boxName = name + "_box";
      ObjectDelete(0, boxName);
      if(z.hi > z.lo && ObjectCreate(0, boxName, OBJ_RECTANGLE, 0, startT, z.hi, rightT, z.lo))
        {
         ObjectSetInteger(0, boxName, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, boxName, OBJPROP_FILL, false);
         ObjectSetInteger(0, boxName, OBJPROP_STYLE, STYLE_DASH);
         ObjectSetInteger(0, boxName, OBJPROP_BACK, true);
         ObjectSetInteger(0, boxName, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, boxName, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, boxName, OBJPROP_WIDTH, 1);
        }

      // 3. Crisp text label pinned right at the live candle so it's always in view
      string lbl = name + "_lbl";
      ObjectDelete(0, lbl);
      if(ObjectCreate(0, lbl, OBJ_TEXT, 0, now, edge))
        {
         ObjectSetString(0, lbl, OBJPROP_TEXT,
                         (z.role == SR_ROLE_RES ? "  R " : "  S ") + tier + " x" + (string)z.touches);
         ObjectSetInteger(0, lbl, OBJPROP_COLOR, clr);
         ObjectSetInteger(0, lbl, OBJPROP_FONTSIZE, 8);
         ObjectSetInteger(0, lbl, OBJPROP_ANCHOR, (z.role == SR_ROLE_RES ? ANCHOR_LEFT_LOWER : ANCHOR_LEFT_UPPER));
         ObjectSetInteger(0, lbl, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, lbl, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, lbl, OBJPROP_BACK, false);
        }
     }

public:
   CSrBoxes()
     : m_zones(NULL),
       m_show(false),
       m_nearestOnly(true),
       m_maxSpanBars(160),
       m_maxVisualHeightPts(3.0),
       m_drawnVersion(-1),
       m_rightEdge(0)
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
      if(!m_show) Clear();
     }

   // Call once per closed TRADE-TF bar (after CSrZoneSet.Update()).
   void Redraw()
     {
      if(!m_show || m_zones == NULL || !m_zones.Seeded()) return;
      datetime now = iTime(_Symbol, PERIOD_CURRENT, 0);
      if(now == 0) return;
      if(m_zones.Version() == m_drawnVersion && now == m_rightEdge) return;
      ObjectsDeleteAll(0, XAU_SR_PREFIX);

      double curPrice = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(curPrice <= 0) curPrice = iClose(_Symbol, PERIOD_CURRENT, 0);

      if(!m_nearestOnly)
        {
         // Full legacy display: all zones
         for(int i = 0; i < m_zones.TierCount(); i++)
           {
            CSrZoneTier *t = m_zones.Tier(i);
            if(t == NULL) continue;
            for(int k = 0; k < t.Count(); k++)
              {
               SrZone z; t.Get(k, z);
               DrawOne(t.Name(), z, now);
              }
           }
        }
      else
        {
         // SOTA Clean display: only nearest active Resistance & Support per tier
         for(int i = 0; i < m_zones.TierCount(); i++)
           {
            CSrZoneTier *t = m_zones.Tier(i);
            if(t == NULL) continue;

            int bestResIdx = -1;
            int bestSupIdx = -1;
            double minResDist = 1e9;
            double minSupDist = 1e9;

            for(int k = 0; k < t.Count(); k++)
              {
               SrZone z; t.Get(k, z);
               if(z.role == SR_ROLE_RES)
                 {
                  // Resistance: above or containing price
                  double dist = (curPrice <= z.hi) ? MathMax(0.0, z.lo - curPrice) : (curPrice - z.hi + 1000.0);
                  if(dist < minResDist)
                    {
                     minResDist = dist;
                     bestResIdx = k;
                    }
                 }
               else if(z.role == SR_ROLE_SUP)
                 {
                  // Support: below or containing price
                  double dist = (curPrice >= z.lo) ? MathMax(0.0, curPrice - z.hi) : (z.lo - curPrice + 1000.0);
                  if(dist < minSupDist)
                    {
                     minSupDist = dist;
                     bestSupIdx = k;
                    }
                 }
              }

            if(bestResIdx >= 0)
              {
               SrZone zRes; t.Get(bestResIdx, zRes);
               DrawOne(t.Name(), zRes, now);
              }
            if(bestSupIdx >= 0)
              {
               SrZone zSup; t.Get(bestSupIdx, zSup);
               DrawOne(t.Name(), zSup, now);
              }
           }
        }

      m_drawnVersion = m_zones.Version();
      m_rightEdge = now;
      ChartRedraw();
     }

   void Clear()
     {
      ObjectsDeleteAll(0, XAU_SR_PREFIX);
      m_drawnVersion = -1;
      m_rightEdge = 0;
     }
  };
#endif
