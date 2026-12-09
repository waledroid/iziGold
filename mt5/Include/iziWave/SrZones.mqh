// SrZones.mqh — Solidified 6-Wall Support/Resistance ZONE engine across three
// timeframe tiers (M15, H1, H4), guaranteeing all 6 canonical walls around live
// price: H4.S3, H1.S2, M15.S1 (supports) and M15.R1, H1.R2, H4.R3 (resistances).
//
// Twin of service/app/sr_zones.py — shares the exact 4-layer waterfall:
//   Layer 1: Confirmed wing=3 fractal zones (highest authority, multi-touch)
//   Layer 2: S/R polarity flip memory (broken wall flips role) + relaxed wing=2 (>=/<=) swings
//   Layer 3: Real candle structural extremes across lookback
//   Layer 4: Uncharted ATH/ATL volatility-stepped ATR projection (never empty)
// FAIL-OPEN: a tier that cannot read its bars/ATR simply stays empty.
#ifndef XAU_SRZONES_MQH
#define XAU_SRZONES_MQH
#include <iziWave/Strategy.mqh>

#define SR_ROLE_RES 0
#define SR_ROLE_SUP 1
#define SR_MAX_ZONES 64
#define SR_MAX_FLIPPED 24

struct SrZone
  {
   int      role;
   double   lo;
   double   hi;
   int      touches;
   datetime born;
   datetime lastTouch;
   string   label;      // canonical 6-wall tag: H4.S3, H1.S2, M15.S1, M15.R1, H1.R2, H4.R3
   bool     projected;  // true only for Layer 4 uncharted ATH/ATL projection

   void Reset()
     {
      role      = SR_ROLE_RES;
      lo        = 0.0;
      hi        = 0.0;
      touches   = 0;
      born      = 0;
      lastTouch = 0;
      label     = "";
      projected = false;
     }
  };

struct SrParams
  {
   int    wing;
   double minHeightAtr;
   double maxHeightAtr;
   double mergeAtr;
   double breakAtr;
   int    keepPerRole;
  };

string SrWallLabel(string tier, int role)
  {
   if(tier == "H4")  return (role == SR_ROLE_RES) ? "H4.R3"  : "H4.S3";
   if(tier == "H1")  return (role == SR_ROLE_RES) ? "H1.R2"  : "H1.S2";
   if(tier == "M15") return (role == SR_ROLE_RES) ? "M15.R1" : "M15.S1";
   return tier + ((role == SR_ROLE_RES) ? ".R" : ".S");
  }

class CSrZoneTier
  {
private:
   string          m_name;
   ENUM_TIMEFRAMES m_tf;
   int             m_lookback;
   SrParams        m_p;
   int             m_atrHandle;
   datetime        m_lastBar;    // newest CLOSED tier bar already processed
   bool            m_seeded;
   double          m_lastAtr;
   SrZone          m_zones[SR_MAX_ZONES];
   int             m_count;
   SrZone          m_flipped[SR_MAX_FLIPPED];
   int             m_flippedCount;
   SrZone          m_canonRes;
   bool            m_hasCanonRes;
   SrZone          m_canonSup;
   bool            m_hasCanonSup;

   double Distance(const SrZone &z, double price) const
     {
      if(price >= z.lo && price <= z.hi) return 0.0;
      return MathMin(MathAbs(price - z.lo), MathAbs(price - z.hi));
     }

   bool ValidEdgeDistance(const SrZone &z, int role, double curPrice, double &distOut) const
     {
      if(role == SR_ROLE_RES)
        {
         if(curPrice <= z.hi) { distOut = MathMax(0.0, z.lo - curPrice); return true; }
         return false;
        }
      if(curPrice >= z.lo) { distOut = MathMax(0.0, curPrice - z.hi); return true; }
      return false;
     }

   void Clamp(int role, double &lo, double &hi, double pivot, double atr) const
     {
      double minH = m_p.minHeightAtr * atr, maxH = m_p.maxHeightAtr * atr;
      if(hi - lo < minH) { lo = pivot - minH / 2.0; hi = pivot + minH / 2.0; }
      if(hi - lo > maxH)
        {
         if(role == SR_ROLE_RES) lo = hi - maxH;
         else                    hi = lo + maxH;
        }
     }

   void Remove(int idx)
     {
      for(int k = idx; k < m_count - 1; k++) m_zones[k] = m_zones[k + 1];
      m_count--;
     }

   void RemoveFlipped(int idx)
     {
      for(int k = idx; k < m_flippedCount - 1; k++) m_flipped[k] = m_flipped[k + 1];
      m_flippedCount--;
     }

   void PushFlipped(const SrZone &src, int newRole, datetime flipTime)
     {
      if(m_flippedCount >= SR_MAX_FLIPPED)
         RemoveFlipped(0);
      m_flipped[m_flippedCount].Reset();
      m_flipped[m_flippedCount].role      = newRole;
      m_flipped[m_flippedCount].lo        = src.lo;
      m_flipped[m_flippedCount].hi        = src.hi;
      m_flipped[m_flippedCount].touches   = MathMax(1, src.touches);
      m_flipped[m_flippedCount].born      = src.born;
      m_flipped[m_flippedCount].lastTouch = flipTime;
      m_flipped[m_flippedCount].label     = "";
      m_flipped[m_flippedCount].projected = false;
      m_flippedCount++;
     }

   void BirthOrMerge(int role, double lo, double hi, double pivot, datetime t, double atr)
     {
      Clamp(role, lo, hi, pivot, atr);
      double mergePx = m_p.mergeAtr * atr;
      int best = -1; double bestD = 0.0;
      for(int k = 0; k < m_count; k++)          // sorted by born: ties -> oldest
        {
         if(m_zones[k].role != role) continue;
         double d = Distance(m_zones[k], pivot);
         if(d <= mergePx && (best < 0 || d < bestD)) { best = k; bestD = d; }
        }
      if(best < 0)
        {
         if(m_count >= SR_MAX_ZONES) return;     // cannot happen after Bound(), guard anyway
         m_zones[m_count].Reset();
         m_zones[m_count].role = role; m_zones[m_count].lo = lo; m_zones[m_count].hi = hi;
         m_zones[m_count].touches = 1; m_zones[m_count].born = t; m_zones[m_count].lastTouch = t;
         m_count++;
         return;
        }
      double nlo = MathMin(m_zones[best].lo, lo), nhi = MathMax(m_zones[best].hi, hi);
      double maxH = m_p.maxHeightAtr * atr;
      if(nhi - nlo > maxH)
        {
         if(role == SR_ROLE_RES) nlo = nhi - maxH;
         else                    nhi = nlo + maxH;
        }
      m_zones[best].lo = nlo; m_zones[best].hi = nhi;
      m_zones[best].touches++; m_zones[best].lastTouch = t;
     }

   // Strict fractal at shift p: higher than every high within wing bars
   // on BOTH sides (the right side p-1 .. p-wing must all be closed, i.e.
   // p - wing >= 1 -- the caller guarantees it).
   bool IsSwingHigh(int p) const
     {
      double h = iHigh(_Symbol, m_tf, p);
      for(int k = p - m_p.wing; k <= p + m_p.wing; k++)
        {
         if(k == p) continue;
         if(!(h > iHigh(_Symbol, m_tf, k))) return false;
        }
      return true;
     }

   bool IsSwingLow(int p) const
     {
      double l = iLow(_Symbol, m_tf, p);
      for(int k = p - m_p.wing; k <= p + m_p.wing; k++)
        {
         if(k == p) continue;
         if(!(l < iLow(_Symbol, m_tf, k))) return false;
        }
      return true;
     }

   // Keep the keepPerRole nearest per role: distance to close asc, touches
   // desc, born asc. Selection by repeated extraction keeps it simple.
   void Bound(double close)
     {
      SrZone kept[SR_MAX_ZONES]; int nk = 0;
      for(int role = SR_ROLE_RES; role <= SR_ROLE_SUP; role++)
        {
         bool used[SR_MAX_ZONES];
         for(int u = 0; u < SR_MAX_ZONES; u++) used[u] = false;
         for(int pick = 0; pick < m_p.keepPerRole; pick++)
           {
            int best = -1;
            for(int k = 0; k < m_count; k++)
              {
               if(used[k] || m_zones[k].role != role) continue;
               if(best < 0) { best = k; continue; }
               double dk = Distance(m_zones[k], close), db = Distance(m_zones[best], close);
               if(dk < db || (dk == db && (m_zones[k].touches > m_zones[best].touches
                  || (m_zones[k].touches == m_zones[best].touches && m_zones[k].born < m_zones[best].born))))
                  best = k;
              }
            if(best < 0) break;
            used[best] = true;
            kept[nk++] = m_zones[best];
           }
        }
      for(int k = 0; k < nk; k++) m_zones[k] = kept[k];
      m_count = nk;
      SortByBorn();
     }

   void SortByBorn()
     {
      for(int a = 1; a < m_count; a++)          // insertion sort, n <= 6
        {
         SrZone v = m_zones[a]; int b = a - 1;
         while(b >= 0 && (m_zones[b].born > v.born
               || (m_zones[b].born == v.born && m_zones[b].lo > v.lo)))
           { m_zones[b + 1] = m_zones[b]; b--; }
         m_zones[b + 1] = v;
        }
     }

   // One CLOSED bar at shift s (the confirming bar). Pivot candidate at
   // s + wing; its left wing reaches s + 2*wing.
   void ProcessBar(int s)
     {
      double ab[];
      if(CopyBuffer(m_atrHandle, 0, s, 1, ab) != 1) return;
      double atr = ab[0];
      if(atr <= 0 || atr == EMPTY_VALUE) return;
      m_lastAtr = atr;
      double close = iClose(_Symbol, m_tf, s);
      datetime barT = iTime(_Symbol, m_tf, s);

      // Prune flipped candidates broken in their new role
      for(int f = m_flippedCount - 1; f >= 0; f--)
        {
         bool fDead = (m_flipped[f].role == SR_ROLE_RES && close > m_flipped[f].hi + m_p.breakAtr * atr)
                   || (m_flipped[f].role == SR_ROLE_SUP && close < m_flipped[f].lo - m_p.breakAtr * atr);
         if(fDead) RemoveFlipped(f);
        }

      // Close-through on active zones: record polarity flip before removing
      for(int k = m_count - 1; k >= 0; k--)
        {
         bool brokenRes = (m_zones[k].role == SR_ROLE_RES && close > m_zones[k].hi + m_p.breakAtr * atr);
         bool brokenSup = (m_zones[k].role == SR_ROLE_SUP && close < m_zones[k].lo - m_p.breakAtr * atr);
         if(brokenRes)
           {
            PushFlipped(m_zones[k], SR_ROLE_SUP, barT);
            Remove(k);
           }
         else if(brokenSup)
           {
            PushFlipped(m_zones[k], SR_ROLE_RES, barT);
            Remove(k);
           }
        }
      int p = s + m_p.wing;
      datetime t = iTime(_Symbol, m_tf, p);
      double o = iOpen(_Symbol, m_tf, p), c = iClose(_Symbol, m_tf, p);
      double h = iHigh(_Symbol, m_tf, p), l = iLow(_Symbol, m_tf, p);
      if(IsSwingHigh(p)) BirthOrMerge(SR_ROLE_RES, MathMax(o, c), h, h, t, atr);
      if(IsSwingLow(p))  BirthOrMerge(SR_ROLE_SUP, l, MathMin(o, c), l, t, atr);
      Bound(close);
     }

   // Layer 2: relaxed wing=2 non-strict (>= / <=) swing pivot scan
   bool FindRelaxedSwing(int role, double curPrice, double atr, SrZone &outZone) const
     {
      int avail = Bars(_Symbol, m_tf);
      int maxS  = MathMin(m_lookback, avail - 4);
      if(maxS < 5 || atr <= 0.0) return false;
      int w = 2;
      bool found = false;
      double bestDist = 1e18;
      SrZone bestZ;
      bestZ.Reset();

      for(int p = w + 1; p <= maxS - w; p++)
        {
         if(role == SR_ROLE_RES)
           {
            double h = iHigh(_Symbol, m_tf, p);
            if(h < curPrice) continue;
            bool ok = true, strictlyAbove = false;
            for(int k = p - w; k <= p + w; k++)
              {
               if(k == p) continue;
               double hk = iHigh(_Symbol, m_tf, k);
               if(h < hk) { ok = false; break; }
               if(h > hk) strictlyAbove = true;
              }
            if(!ok || !strictlyAbove) continue;
            double lo = MathMax(iOpen(_Symbol, m_tf, p), iClose(_Symbol, m_tf, p));
            double hi = h;
            Clamp(SR_ROLE_RES, lo, hi, h, atr);
            double d = MathMax(0.0, lo - curPrice);
            if(d < bestDist)
              {
               bestDist = d;
               bestZ.Reset();
               bestZ.role = SR_ROLE_RES; bestZ.lo = lo; bestZ.hi = hi;
               bestZ.touches = 1;
               bestZ.born = iTime(_Symbol, m_tf, p);
               bestZ.lastTouch = bestZ.born;
               found = true;
              }
           }
         else
           {
            double l = iLow(_Symbol, m_tf, p);
            if(l > curPrice) continue;
            bool ok = true, strictlyBelow = false;
            for(int k = p - w; k <= p + w; k++)
              {
               if(k == p) continue;
               double lk = iLow(_Symbol, m_tf, k);
               if(l > lk) { ok = false; break; }
               if(l < lk) strictlyBelow = true;
              }
            if(!ok || !strictlyBelow) continue;
            double lo = l;
            double hi = MathMin(iOpen(_Symbol, m_tf, p), iClose(_Symbol, m_tf, p));
            Clamp(SR_ROLE_SUP, lo, hi, l, atr);
            double d = MathMax(0.0, curPrice - hi);
            if(d < bestDist)
              {
               bestDist = d;
               bestZ.Reset();
               bestZ.role = SR_ROLE_SUP; bestZ.lo = lo; bestZ.hi = hi;
               bestZ.touches = 1;
               bestZ.born = iTime(_Symbol, m_tf, p);
               bestZ.lastTouch = bestZ.born;
               found = true;
              }
           }
        }
      if(found) outZone = bestZ;
      return found;
     }

   // Layer 3: nearest real candle structural wick extreme at least 0.25 ATR beyond curPrice
   bool FindExtremeZone(int role, double curPrice, double atr, SrZone &outZone) const
     {
      int avail = Bars(_Symbol, m_tf);
      int maxS  = MathMin(m_lookback, avail - 2);
      if(maxS < 2 || atr <= 0.0) return false;
      double minSep = 0.25 * atr;
      int bestSepShift = -1; double bestSepDist = 1e18;

      for(int s = 1; s <= maxS; s++)
        {
         double px = (role == SR_ROLE_RES) ? iHigh(_Symbol, m_tf, s) : iLow(_Symbol, m_tf, s);
         if(role == SR_ROLE_RES && px <= curPrice) continue;
         if(role == SR_ROLE_SUP && px >= curPrice) continue;
         double d = (role == SR_ROLE_RES) ? (px - curPrice) : (curPrice - px);
         if(d >= minSep && d < bestSepDist) { bestSepDist = d; bestSepShift = s; }
        }
      int sh = bestSepShift;
      if(sh < 0) return false;
      outZone.Reset();
      outZone.role = role;
      if(role == SR_ROLE_RES)
        {
         double hi = iHigh(_Symbol, m_tf, sh);
         double lo = MathMax(iOpen(_Symbol, m_tf, sh), iClose(_Symbol, m_tf, sh));
         Clamp(SR_ROLE_RES, lo, hi, hi, atr);
         outZone.lo = lo; outZone.hi = hi;
        }
      else
        {
         double lo = iLow(_Symbol, m_tf, sh);
         double hi = MathMin(iOpen(_Symbol, m_tf, sh), iClose(_Symbol, m_tf, sh));
         Clamp(SR_ROLE_SUP, lo, hi, lo, atr);
         outZone.lo = lo; outZone.hi = hi;
        }
      outZone.touches   = 1;
      outZone.born      = iTime(_Symbol, m_tf, sh);
      outZone.lastTouch = outZone.born;
      return true;
     }

public:
   CSrZoneTier() : m_name(""), m_tf(PERIOD_CURRENT), m_lookback(0),
                   m_atrHandle(INVALID_HANDLE), m_lastBar(0), m_seeded(false),
                   m_lastAtr(0.0), m_count(0), m_flippedCount(0),
                   m_hasCanonRes(false), m_hasCanonSup(false)
     {
      m_canonRes.Reset();
      m_canonSup.Reset();
     }

   void Init(string name, ENUM_TIMEFRAMES tf, int lookback, const SrParams &p)
     {
      m_name = name; m_tf = tf; m_lookback = lookback; m_p = p;
      m_atrHandle = iATR(_Symbol, m_tf, 14);
      m_lastBar = 0; m_seeded = false; m_lastAtr = 0.0;
      m_count = 0; m_flippedCount = 0;
      m_hasCanonRes = false; m_hasCanonSup = false;
      m_canonRes.Reset(); m_canonSup.Reset();
     }

   double EstimateAtr() const
     {
      if(m_lastAtr > 0.0) return m_lastAtr;
      if(m_atrHandle != INVALID_HANDLE)
        {
         double ab[];
         if(CopyBuffer(m_atrHandle, 0, 1, 1, ab) == 1 && ab[0] > 0.0 && ab[0] != EMPTY_VALUE)
            return ab[0];
        }
      double sum = 0.0; int n = 0;
      for(int k = 1; k <= 14; k++)
        {
         double r = iHigh(_Symbol, m_tf, k) - iLow(_Symbol, m_tf, k);
         if(r > 0.0) { sum += r; n++; }
        }
      return (n > 0) ? (sum / n) : 0.0;
     }

   // Processes every tier bar closed since the last call (all of the
   // lookback on the first call). True when the zone list may have changed.
   bool Update()
     {
      if(m_atrHandle == INVALID_HANDLE || m_p.wing < 1) return false;
      datetime closed = iTime(_Symbol, m_tf, 1);
      if(closed == 0 || closed == m_lastBar) return false;
      bool changed = false;
      if(!m_seeded)
        {
         if(BarsCalculated(m_atrHandle) < 1) return false;
         int avail = Bars(_Symbol, m_tf) - 2 * m_p.wing - 2;
         if(avail < 1) return false;
         int from = MathMin(m_lookback, avail);
         if(avail < m_lookback)
            PrintFormat("SrZones %s: seeding from %d bars (wanted %d)", m_name, avail, m_lookback);
         for(int s = from; s >= 1; s--) ProcessBar(s);
         m_seeded = true; changed = true;
        }
      else
        {
         int last = iBarShift(_Symbol, m_tf, m_lastBar, true);
         if(last < 1) last = 2;
         for(int s = last - 1; s >= 1; s--) { ProcessBar(s); changed = true; }
        }
      m_lastBar = closed;
      return changed;
     }

   // Guarantees a canonical wall for `role` (H4.R3/H1.R2/M15.R1 or H4.S3/H1.S2/M15.S1)
   // via the 4-layer waterfall matching service/app/sr_zones.py::solidify_six_walls.
   void SolidifyCanonicalRole(int role, double curPrice, double tierAtr, double prevEdge, datetime refTime)
     {
      if(curPrice <= 0.0 || tierAtr <= 0.0) return;

      // Layer 1: nearest valid confirmed wing=3 fractal
      bool hasL1 = false;
      double l1Dist = 1e18;
      SrZone chosen;
      chosen.Reset();

      for(int k = 0; k < m_count; k++)
        {
         if(m_zones[k].role != role) continue;
         double d = 0.0;
         if(!ValidEdgeDistance(m_zones[k], role, curPrice, d)) continue;
         if(!hasL1 || d < l1Dist || (d == l1Dist && m_zones[k].touches > chosen.touches))
           {
            hasL1  = true;
            l1Dist = d;
            chosen = m_zones[k];
           }
        }

      // Layer 2: polarity flip + relaxed wing=2 (>=/<=) swing when missing
      // (or when inner M15's nearest L1 fractal is far away > 2.0 ATR)
      if(!hasL1 || (m_name == "M15" && l1Dist > 2.0 * tierAtr))
        {
         bool hasL2 = false;
         double l2Dist = 1e18;
         SrZone l2Best;
         l2Best.Reset();

         for(int f = 0; f < m_flippedCount; f++)
           {
            if(m_flipped[f].role != role) continue;
            double d = 0.0;
            if(ValidEdgeDistance(m_flipped[f], role, curPrice, d) && d < l2Dist)
              {
               hasL2  = true;
               l2Dist = d;
               l2Best = m_flipped[f];
              }
           }
         SrZone sw;
         if(FindRelaxedSwing(role, curPrice, tierAtr, sw))
           {
            double dSw = 0.0;
            if(ValidEdgeDistance(sw, role, curPrice, dSw) && dSw < l2Dist)
              {
               hasL2  = true;
               l2Dist = dSw;
               l2Best = sw;
              }
           }
         if(hasL2 && (!hasL1 || l2Dist < l1Dist))
           {
            chosen = l2Best;
            hasL1  = true;
           }
        }

      // Layer 3: nearest real candle extreme across lookback
      if(!hasL1)
        {
         SrZone extZ;
         if(FindExtremeZone(role, curPrice, tierAtr, extZ))
           {
            chosen = extZ;
            hasL1  = true;
           }
        }

      // Layer 4: uncharted ATH/ATL volatility-stepped projection (never empty)
      if(!hasL1)
        {
         double anchor = (role == SR_ROLE_RES) ? MathMax(curPrice, prevEdge) : MathMin(curPrice, prevEdge);
         double step   = 1.50 * tierAtr;
         double thick  = MathMax(m_p.minHeightAtr * tierAtr, 0.20 * tierAtr);
         chosen.Reset();
         chosen.role = role;
         if(role == SR_ROLE_RES) { chosen.hi = anchor + step; chosen.lo = chosen.hi - thick; }
         else                    { chosen.lo = anchor - step; chosen.hi = chosen.lo + thick; }
         chosen.touches   = 0;
         chosen.born      = refTime;
         chosen.lastTouch = refTime;
         chosen.projected = true;
         hasL1            = true;
        }

      chosen.label = SrWallLabel(m_name, role);
      if(role == SR_ROLE_RES) { m_canonRes = chosen; m_hasCanonRes = hasL1; }
      else                    { m_canonSup = chosen; m_hasCanonSup = hasL1; }
     }

   string Name() const   { return m_name; }
   bool   Seeded() const { return m_seeded; }
   int    Count() const  { return m_count; }
   void   Get(int i, SrZone &out) { if(i >= 0 && i < m_count) out = m_zones[i]; }
   bool   GetCanonical(int role, SrZone &out) const
     {
      if(role == SR_ROLE_RES) { if(!m_hasCanonRes) return false; out = m_canonRes; return true; }
      if(!m_hasCanonSup) return false;
      out = m_canonSup;
      return true;
     }
  };

class CSrZoneSet
  {
private:
   CSrZoneTier m_tiers[3];      // 0 = M15, 1 = H1, 2 = H4 (weakest first)
   int         m_version;

   bool ZoneBlocks(const SrZone &z, int dir, double entry, double room, bool allowProjected) const
     {
      if(z.projected && !allowProjected) return false;
      if(dir == SIGNAL_BUY && z.role == SR_ROLE_RES)
         return (entry >= z.lo - room && entry <= z.hi + room);
      if(dir == SIGNAL_SELL && z.role == SR_ROLE_SUP)
         return (entry >= z.lo - room && entry <= z.hi + room);
      return false;
     }

public:
   CSrZoneSet() : m_version(0) {}

   void Init(const SrParams &p, int lookbackH4, int lookbackH1, int lookbackM15)
     {
      m_tiers[0].Init("M15", PERIOD_M15, lookbackM15, p);
      m_tiers[1].Init("H1",  PERIOD_H1,  lookbackH1,  p);
      m_tiers[2].Init("H4",  PERIOD_H4,  lookbackH4,  p);
      m_version = 0;
     }

   // Ensures all 6 canonical walls (H4.S3, H1.S2, M15.S1, M15.R1, H1.R2, H4.R3)
   // are populated around `curPrice` (called automatically by Update()).
   void EnsureSixWalls(double curPrice = 0.0)
     {
      if(!Seeded()) return;
      if(curPrice <= 0.0) curPrice = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      if(curPrice <= 0.0) curPrice = iClose(_Symbol, PERIOD_M15, 1);
      if(curPrice <= 0.0) return;

      double atrs[3];
      for(int i = 0; i < 3; i++) atrs[i] = m_tiers[i].EstimateAtr();
      if(atrs[0] <= 0.0 && atrs[1] > 0.0) atrs[0] = atrs[1] / 2.0;
      if(atrs[1] <= 0.0 && atrs[0] > 0.0) atrs[1] = atrs[0] * 2.0;
      if(atrs[2] <= 0.0 && atrs[1] > 0.0) atrs[2] = atrs[1] * 2.0;
      if(atrs[0] <= 0.0 && atrs[2] > 0.0) { atrs[0] = atrs[2] / 4.0; atrs[1] = atrs[2] / 2.0; }
      if(atrs[0] <= 0.0 && atrs[1] <= 0.0 && atrs[2] <= 0.0) return;

      datetime refTime = iTime(_Symbol, PERIOD_M15, 1);
      if(refTime == 0) refTime = TimeCurrent();

      for(int role = SR_ROLE_RES; role <= SR_ROLE_SUP; role++)
        {
         double prevEdge = curPrice;
         for(int i = 0; i < 3; i++) // M15 -> H1 -> H4 (inner to outer)
           {
            m_tiers[i].SolidifyCanonicalRole(role, curPrice, atrs[i], prevEdge, refTime);
            SrZone cz;
            if(m_tiers[i].GetCanonical(role, cz))
               prevEdge = (role == SR_ROLE_RES) ? cz.hi : cz.lo;
           }
        }
     }

   bool Update()
     {
      bool changed = false;
      for(int i = 0; i < 3; i++) if(m_tiers[i].Update()) changed = true;
      if(Seeded()) EnsureSixWalls();
      if(changed) m_version++;
      return changed;
     }

   int  Version() const   { return m_version; }
   int  TierCount() const { return 3; }
   CSrZoneTier *Tier(int i)
     {
      if(i < 0 || i >= 3) return NULL;
      return GetPointer(m_tiers[i]);
     }
   bool Seeded() const
     {
      for(int i = 0; i < 3; i++) if(m_tiers[i].Seeded()) return true;
      return false;
     }

   // 1 clear / 0 wall / -1 not evaluated (no tier seeded yet).
   // Checks both confirmed Layer 1 zones and real (non-projected) canonical walls.
   int Verdict(int dir, double entry, double room, string tiers, string &tierOut)
     {
      tierOut = "";
      if(StringLen(tiers) == 0) return -1;
      if(!Seeded()) return -1;
      int wantRole = (dir == SIGNAL_BUY) ? SR_ROLE_RES : SR_ROLE_SUP;
      for(int i = 2; i >= 0; i--)               // strongest first
        {
         if(StringFind(tiers, m_tiers[i].Name()) < 0) continue;
         for(int k = 0; k < m_tiers[i].Count(); k++)
           {
            SrZone z; m_tiers[i].Get(k, z);
            if(ZoneBlocks(z, dir, entry, room, false))
              { tierOut = m_tiers[i].Name(); return 0; }
           }
         SrZone cz;
         if(m_tiers[i].GetCanonical(wantRole, cz) && ZoneBlocks(cz, dir, entry, room, false))
           { tierOut = m_tiers[i].Name(); return 0; }
        }
      return 1;
     }

   // True when a closed bar [barLow, barHigh] touched or dipped into an aligned
   // zone (SR_ROLE_SUP for BUY, SR_ROLE_RES for SELL) within `pad`.
   bool TouchedAlignedZone(int alignedRole, double barLow, double barHigh, double pad, string tiers, string &tierOut)
     {
      tierOut = "";
      if(StringLen(tiers) == 0 || !Seeded()) return false;
      for(int i = 2; i >= 0; i--)
        {
         if(StringFind(tiers, m_tiers[i].Name()) < 0) continue;
         for(int k = 0; k < m_tiers[i].Count(); k++)
           {
            SrZone z; m_tiers[i].Get(k, z);
            if(z.role != alignedRole) continue;
            if(barHigh + pad >= z.lo && barLow - pad <= z.hi)
              {
               tierOut = m_tiers[i].Name();
               return true;
              }
           }
         SrZone cz;
         if(m_tiers[i].GetCanonical(alignedRole, cz) && !cz.projected)
           {
            if(barHigh + pad >= cz.lo && barLow - pad <= cz.hi)
              {
               tierOut = m_tiers[i].Name();
               return true;
              }
           }
        }
      return false;
     }

   int VerdictWithEdge(int dir, double entry, double room, string tiers, string &tierOut, double &wallEdge, double &farEdge)
     {
      tierOut = "";
      wallEdge = 0.0;
      farEdge = 0.0;
      if(StringLen(tiers) == 0) return -1;
      if(!Seeded()) return -1;
      int wantRole = (dir == SIGNAL_BUY) ? SR_ROLE_RES : SR_ROLE_SUP;
      for(int i = 2; i >= 0; i--)               // strongest first
        {
         if(StringFind(tiers, m_tiers[i].Name()) < 0) continue;
         for(int k = 0; k < m_tiers[i].Count(); k++)
           {
            SrZone z; m_tiers[i].Get(k, z);
            if(ZoneBlocks(z, dir, entry, room, false))
              {
               wallEdge = (dir == SIGNAL_BUY) ? z.lo : z.hi;
               farEdge  = (dir == SIGNAL_BUY) ? z.hi : z.lo;
               tierOut  = m_tiers[i].Name();
               return 0;
              }
           }
         SrZone cz;
         if(m_tiers[i].GetCanonical(wantRole, cz) && ZoneBlocks(cz, dir, entry, room, true))
           {
            wallEdge = (dir == SIGNAL_BUY) ? cz.lo : cz.hi;
            farEdge  = (dir == SIGNAL_BUY) ? cz.hi : cz.lo;
            tierOut  = m_tiers[i].Name();
            return 0;
           }
        }
      return 1;
     }
  };
#endif
