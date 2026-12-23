// VolumeProfile.mqh — Volume Profile (VPVR) calculation and chart rendering.
// Calculates Point of Control (POC), Value Area (VAH/VAL) ~70% of total volume,
// and renders a collision-free institutional profile in the far-right margin:
//  - Dedicated far-right spatial lane (bars +10..+17, never touches candles or TradeBoxes)
//  - Single-source SVpSnapshot (shift 1..lookback) so visual VAH/POC/VAL match Stage 7 VP 100%
//  - Clean muted graphite/slate histogram with amber POC bar (optional delta split)
//  - Crisp VAH / POC / VAL rails with active-wave trigger highlight and non-clipped labels
// Pure charting: best-effort, never crashes or touches risk/execution state.

#ifndef XAU_VOLUMEPROFILE_MQH
#define XAU_VOLUMEPROFILE_MQH

#include <iziWave/Strategy.mqh>

#define XAU_VP_PREFIX "xau_vp_"

// Headless Volume Profile snapshot computed strictly on prior closed bars (shift 1..lookback).
// Cached per bar[1] timestamp so strategy filters run at ~0 CPU cost on every tick.
struct SVpSnapshot
  {
   bool     valid;
   datetime barTime;
   double   poc;
   double   vah;
   double   val;
   double   minPrice;
   double   binSize;
   double   avgBinVol;
   int      bins;
   int      pocBin;
   int      loBin;
   int      hiBin;
   double   maxBinVol;
   double   binVol[64];
   double   binBuyVol[64];
   double   binSellVol[64];

   void Reset()
     {
      valid     = false;
      barTime   = 0;
      poc       = 0.0;
      vah       = 0.0;
      val       = 0.0;
      minPrice  = 0.0;
      binSize   = 0.0;
      avgBinVol = 0.0;
      bins      = 0;
      pocBin    = 0;
      loBin     = 0;
      hiBin     = 0;
      maxBinVol = 0.0;
      for(int i = 0; i < 64; i++)
        {
         binVol[i]     = 0.0;
         binBuyVol[i]  = 0.0;
         binSellVol[i] = 0.0;
        }
     }

   double BinDensityAt(double price) const
     {
      if(!valid || binSize <= 0.0 || avgBinVol <= 0.0 || bins <= 0) return 1.0;
      int bi = (int)((price - minPrice) / binSize);
      if(bi < 0) bi = 0;
      if(bi >= bins) bi = bins - 1;
      return binVol[bi] / avgBinVol;
     }
  };

enum ENUM_VP_ANCHOR
  {
   VP_ANCHOR_RIGHT_MARGIN = 0, // Far-right margin lane (candles & trade boxes completely unobstructed)
   VP_ANCHOR_RANGE_BG     = 1, // Range background (behind historical candles)
   VP_ANCHOR_ENTRY_BAR    = 2  // Entry bar projection
  };

enum ENUM_VP_THEME
  {
   VP_THEME_INSTITUTIONAL = 0, // Sleek slate / graphite / amber gold (institutional)
   VP_THEME_NEON_CLASSIC  = 1  // Classic blue / gold
  };

class CVolumeProfile
  {
private:
   bool            m_enabled;
   int             m_lookback;
   int             m_bins;
   double          m_valAreaPct;
   ENUM_VP_ANCHOR  m_anchorMode;
   ENUM_VP_THEME   m_theme;
   bool            m_showDelta;
   int             m_maxBarWidth;
   datetime        m_lastDrawBar;
   int             m_lastWaveDir;
   bool            m_lastDrawHist;
   bool            m_lastDrawRails;
   SVpSnapshot     m_lastSnap;
   ENUM_SIGNAL     m_lastWaveDirEnum;
   ulong           m_lastRepositionMs;
   int             m_lastChartW;
   int             m_lastChartH;
   double          m_lastPMin;
   double          m_lastPMax;

   void UpsertRectLabel(string name, int xDist, int yDist, int w, int h, color clr)
     {
      if(w < 1) w = 1;
      if(h < 1) h = 1;
      if(ObjectFind(0, name) < 0)
        {
         if(!ObjectCreate(0, name, OBJ_RECTANGLE_LABEL, 0, 0, 0)) return;
         ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_RIGHT_UPPER);
         ObjectSetInteger(0, name, OBJPROP_BORDER_TYPE, BORDER_FLAT);
         ObjectSetInteger(0, name, OBJPROP_WIDTH, 1);
         ObjectSetInteger(0, name, OBJPROP_BACK, true);
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
        }
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, xDist);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, yDist);
      ObjectSetInteger(0, name, OBJPROP_XSIZE, w);
      ObjectSetInteger(0, name, OBJPROP_YSIZE, h);
      ObjectSetInteger(0, name, OBJPROP_BGCOLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
     }

   void UpsertLabel(string name, int xDist, int yDist, string text, color clr, int fontSize = 7)
     {
      if(ObjectFind(0, name) < 0)
        {
         if(!ObjectCreate(0, name, OBJ_LABEL, 0, 0, 0)) return;
         ObjectSetInteger(0, name, OBJPROP_CORNER, CORNER_RIGHT_UPPER);
         ObjectSetInteger(0, name, OBJPROP_ANCHOR, ANCHOR_RIGHT_LOWER);
         ObjectSetInteger(0, name, OBJPROP_FONTSIZE, fontSize);
         ObjectSetString(0, name, OBJPROP_FONT, "Consolas");
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
         ObjectSetInteger(0, name, OBJPROP_BACK, false);
        }
      ObjectSetInteger(0, name, OBJPROP_XDISTANCE, xDist);
      ObjectSetInteger(0, name, OBJPROP_YDISTANCE, yDist);
      ObjectSetString(0, name, OBJPROP_TEXT, text);
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
     }

   void UpsertRailLine(string name, datetime t1, datetime t2, double price, color clr, ENUM_LINE_STYLE style, int width)
     {
      if(ObjectFind(0, name) < 0)
        {
         if(!ObjectCreate(0, name, OBJ_TREND, 0, t1, price, t2, price)) return;
         ObjectSetInteger(0, name, OBJPROP_RAY_RIGHT, true);
         ObjectSetInteger(0, name, OBJPROP_BACK, true);
         ObjectSetInteger(0, name, OBJPROP_SELECTABLE, false);
         ObjectSetInteger(0, name, OBJPROP_HIDDEN, true);
        }
      else
        {
         ObjectMove(0, name, 0, t1, price);
         ObjectMove(0, name, 1, t2, price);
        }
      ObjectSetInteger(0, name, OBJPROP_COLOR, clr);
      ObjectSetInteger(0, name, OBJPROP_WIDTH, width);
      ObjectSetInteger(0, name, OBJPROP_STYLE, style);
     }

   bool PriceToY(datetime refTime, double price, int &yOut) const
     {
      int xDummy = 0, yVal = 0;
      if(!ChartTimePriceToXY(0, 0, refTime, price, xDummy, yVal))
         return false;
      yOut = yVal;
      return true;
     }

   void RenderPinnedHistogramAndLabels(const SVpSnapshot &snap, ENUM_SIGNAL activeWaveDir,
                                       bool drawRails, bool drawHistogram, datetime now)
     {
      int chartW = (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS);
      int chartH = (int)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS);
      if(chartW <= 80 || chartH <= 40) return;

      int histPx = (int)MathMin(88, MathMax(44, MathRound(chartW * 0.08)));
      int lblX   = histPx + 6;

      color pocClr = (m_theme == VP_THEME_INSTITUTIONAL) ? C'245,158,11' : C'255,191,0';
      color vaClr  = (m_theme == VP_THEME_INSTITUTIONAL) ? C'88,115,152' : C'100,149,237';

      if(drawRails)
        {
         int yPoc = 0, yVah = 0, yVal = 0;
         if(PriceToY(now, snap.poc, yPoc) && yPoc >= 10 && yPoc <= chartH - 4)
            UpsertLabel(XAU_VP_PREFIX + "poc_lbl", lblX, MathMax(12, yPoc - 1), "POC", pocClr, 7);
         else if(ObjectFind(0, XAU_VP_PREFIX + "poc_lbl") >= 0)
            ObjectDelete(0, XAU_VP_PREFIX + "poc_lbl");

         string vahTag = (activeWaveDir == SIGNAL_BUY) ? "VAH > BUY" : "VAH";
         if(PriceToY(now, snap.vah, yVah) && yVah >= 10 && yVah <= chartH - 4)
            UpsertLabel(XAU_VP_PREFIX + "vah_lbl", lblX, MathMax(12, yVah - 1), vahTag, vaClr, 7);
         else if(ObjectFind(0, XAU_VP_PREFIX + "vah_lbl") >= 0)
            ObjectDelete(0, XAU_VP_PREFIX + "vah_lbl");

         string valTag = (activeWaveDir == SIGNAL_SELL) ? "VAL < SELL" : "VAL";
         if(PriceToY(now, snap.val, yVal) && yVal >= 10 && yVal <= chartH - 4)
            UpsertLabel(XAU_VP_PREFIX + "val_lbl", lblX, MathMax(12, yVal - 1), valTag, vaClr, 7);
         else if(ObjectFind(0, XAU_VP_PREFIX + "val_lbl") >= 0)
            ObjectDelete(0, XAU_VP_PREFIX + "val_lbl");
        }
      else
        {
         if(ObjectFind(0, XAU_VP_PREFIX + "poc_lbl") >= 0) ObjectDelete(0, XAU_VP_PREFIX + "poc_lbl");
         if(ObjectFind(0, XAU_VP_PREFIX + "vah_lbl") >= 0) ObjectDelete(0, XAU_VP_PREFIX + "vah_lbl");
         if(ObjectFind(0, XAU_VP_PREFIX + "val_lbl") >= 0) ObjectDelete(0, XAU_VP_PREFIX + "val_lbl");
        }

      if(drawHistogram)
        {
         color clrVaIn  = (m_theme == VP_THEME_INSTITUTIONAL) ? C'36,48,68'  : C'30,100,180';
         color clrVaOut = (m_theme == VP_THEME_INSTITUTIONAL) ? C'24,30,42'  : C'38,50,68';
         color clrPocBg = (m_theme == VP_THEME_INSTITUTIONAL) ? C'115,82,24' : C'150,112,20';
         color clrBuy   = (m_theme == VP_THEME_INSTITUTIONAL) ? C'28,74,58'  : C'34,115,74';
         color clrSell  = (m_theme == VP_THEME_INSTITUTIONAL) ? C'88,34,42'  : C'140,42,50';

         for(int b = 0; b < snap.bins; b++)
           {
            string bName = XAU_VP_PREFIX + "bar_" + (string)b;
            string sName = XAU_VP_PREFIX + "s_" + (string)b;
            string yName = XAU_VP_PREFIX + "b_" + (string)b;
            if(snap.binVol[b] <= 0.0)
              {
               if(ObjectFind(0, bName) >= 0) ObjectDelete(0, bName);
               if(ObjectFind(0, sName) >= 0) ObjectDelete(0, sName);
               if(ObjectFind(0, yName) >= 0) ObjectDelete(0, yName);
               continue;
              }
            double pLo = snap.minPrice + b * snap.binSize;
            double pHi = pLo + snap.binSize;
            int yHi = 0, yLo = 0;
            if(!PriceToY(now, pHi, yHi) || !PriceToY(now, pLo, yLo)) continue;
            int topY = MathMin(yHi, yLo);
            int botY = MathMax(yHi, yLo);
            if(botY < 0 || topY > chartH)
              {
               if(ObjectFind(0, bName) >= 0) ObjectDelete(0, bName);
               if(ObjectFind(0, sName) >= 0) ObjectDelete(0, sName);
               if(ObjectFind(0, yName) >= 0) ObjectDelete(0, yName);
               continue;
              }
            int barH = MathMax(2, (botY - topY) - 1);
            int totW = (int)MathRound((snap.binVol[b] / snap.maxBinVol) * histPx);
            if(totW < 2) totW = 2;
            if(totW > histPx) totW = histPx;
            bool inVA = (b >= snap.loBin && b <= snap.hiBin);

            if(m_showDelta)
              {
               if(ObjectFind(0, bName) >= 0) ObjectDelete(0, bName);
               double buyRatio = snap.binBuyVol[b] / snap.binVol[b];
               int buyW  = (int)MathRound(totW * buyRatio);
               int sellW = totW - buyW;
               if(sellW > 0) UpsertRectLabel(sName, sellW, topY, sellW, barH, clrSell);
               else if(ObjectFind(0, sName) >= 0) ObjectDelete(0, sName);
               if(buyW > 0) UpsertRectLabel(yName, totW, topY, buyW, barH, clrBuy);
               else if(ObjectFind(0, yName) >= 0) ObjectDelete(0, yName);
              }
            else
              {
               if(ObjectFind(0, sName) >= 0) ObjectDelete(0, sName);
               if(ObjectFind(0, yName) >= 0) ObjectDelete(0, yName);
               color barClr = (b == snap.pocBin) ? clrPocBg : (inVA ? clrVaIn : clrVaOut);
               UpsertRectLabel(bName, totW, topY, totW, barH, barClr);
              }
           }
        }
     }

public:
   CVolumeProfile()
     : m_enabled(true),
       m_lookback(100),
       m_bins(28),
       m_valAreaPct(0.70),
       m_anchorMode(VP_ANCHOR_RIGHT_MARGIN),
       m_theme(VP_THEME_INSTITUTIONAL),
       m_showDelta(false),
       m_maxBarWidth(7),
       m_lastDrawBar(0),
       m_lastWaveDir(-1),
       m_lastDrawHist(false),
       m_lastDrawRails(false),
       m_lastWaveDirEnum(SIGNAL_NONE),
       m_lastRepositionMs(0),
       m_lastChartW(0),
       m_lastChartH(0),
       m_lastPMin(0.0),
       m_lastPMax(0.0)
     {
      m_lastSnap.Reset();
     }

   void Init(bool enabled,
             int lookback = 100,
             int bins = 28,
             double valAreaPct = 0.70,
             ENUM_VP_ANCHOR anchorMode = VP_ANCHOR_RIGHT_MARGIN,
             ENUM_VP_THEME theme = VP_THEME_INSTITUTIONAL,
             bool showDelta = false,
             int maxBarWidth = 7)
     {
      m_enabled      = enabled;
      m_lookback     = (lookback >= 20) ? lookback : 100;
      m_bins         = (bins >= 10 && bins <= 60) ? bins : 28;
      m_valAreaPct   = (valAreaPct >= 0.50 && valAreaPct <= 0.95) ? valAreaPct : 0.70;
      m_anchorMode   = anchorMode;
      m_theme        = theme;
      m_showDelta    = showDelta;
      m_maxBarWidth  = (maxBarWidth >= 4 && maxBarWidth <= 14) ? maxBarWidth : 7;
      m_lastDrawBar  = 0;
      m_lastWaveDir  = -1;
     }

   void Clear()
     {
      ObjectsDeleteAll(0, XAU_VP_PREFIX);
      m_lastDrawBar = 0;
     }

   void SetDrawEnabled(bool on)
     {
      if(m_enabled && !on)
         Clear();
      m_enabled = on;
      m_lastDrawBar = 0;
     }

   ENUM_VP_ANCHOR AnchorMode() const { return m_anchorMode; }

   // Computes a zero-lookahead headless Volume Profile snapshot over the prior `lookback` closed bars (shift 1..lookback).
   // Cached by bar[1] timestamp so repeated intra-bar ticks cost near-zero CPU.
   static bool ComputeSnapshot(SVpSnapshot &out, int lookback = 100, int bins = 28, double vaPct = 0.70)
     {
      datetime bar1Time = iTime(_Symbol, _Period, 1);
      if(bar1Time <= 0) return false;
      if(out.valid && out.barTime == bar1Time)
         return true;

      int useLookback = (lookback >= 20) ? lookback : 100;
      int useBins     = (bins >= 10 && bins <= 60) ? bins : 28;
      double useVaPct = (vaPct >= 0.50 && vaPct <= 0.95) ? vaPct : 0.70;

      MqlRates rates[];
      ArraySetAsSeries(rates, true);
      int copied = CopyRates(_Symbol, _Period, 1, useLookback, rates);
      if(copied < 20)
        {
         out.Reset();
         return false;
        }

      double maxPrice = rates[0].high;
      double minPrice = rates[0].low;
      long totalVol   = 0;
      for(int i = 0; i < copied; i++)
        {
         if(rates[i].high > maxPrice) maxPrice = rates[i].high;
         if(rates[i].low  < minPrice) minPrice = rates[i].low;
         totalVol += rates[i].tick_volume;
        }
      if(maxPrice <= minPrice || totalVol <= 0)
        {
         out.Reset();
         return false;
        }

      double binSize = (maxPrice - minPrice) / useBins;
      if(binSize <= 0.0)
        {
         out.Reset();
         return false;
        }

      out.Reset();
      out.bins     = useBins;
      out.minPrice = minPrice;
      out.binSize  = binSize;
      out.barTime  = bar1Time;

      for(int i = 0; i < copied; i++)
        {
         long vol = rates[i].tick_volume;
         if(vol <= 0) continue;
         int sb = (int)((rates[i].low  - minPrice) / binSize);
         int eb = (int)((rates[i].high - minPrice) / binSize);
         if(sb < 0) sb = 0;
         if(eb >= useBins) eb = useBins - 1;
         int span = eb - sb + 1;
         if(span <= 0) span = 1;
         double vpb = (double)vol / span;
         bool isBuy = (rates[i].close >= rates[i].open);
         for(int b = sb; b <= eb; b++)
           {
            out.binVol[b] += vpb;
            if(isBuy) out.binBuyVol[b]  += vpb;
            else      out.binSellVol[b] += vpb;
           }
        }

      int pocBin = 0;
      double maxBinVol = out.binVol[0];
      double sumBins   = out.binVol[0];
      for(int b = 1; b < useBins; b++)
        {
         sumBins += out.binVol[b];
         if(out.binVol[b] > maxBinVol)
           {
            maxBinVol = out.binVol[b];
            pocBin = b;
           }
        }
      out.pocBin    = pocBin;
      out.maxBinVol = maxBinVol;
      out.avgBinVol = (useBins > 0) ? (sumBins / useBins) : 0.0;
      out.poc       = minPrice + (pocBin + 0.5) * binSize;

      double targetVol  = (double)totalVol * useVaPct;
      double currentVol = out.binVol[pocBin];
      int lo = pocBin, hi = pocBin;
      while(currentVol < targetVol && (lo > 0 || hi < useBins - 1))
        {
         double nlo = (lo > 0) ? out.binVol[lo - 1] : -1.0;
         double nhi = (hi < useBins - 1) ? out.binVol[hi + 1] : -1.0;
         if(nhi >= nlo && hi < useBins - 1)
           {
            hi++;
            currentVol += out.binVol[hi];
           }
         else if(lo > 0)
           {
            lo--;
            currentVol += out.binVol[lo];
           }
         else break;
        }
      out.loBin = lo;
      out.hiBin = hi;
      out.val   = minPrice + lo * binSize;
      out.vah   = minPrice + (hi + 1) * binSize;
      out.valid = true;
      return true;
     }

   // Keep VP pinned to the right edge on chart resize / vertical scale changes
   // (throttled to >= 200ms and skipped on horizontal-only pans for low Wine CPU).
   void RepositionOnChartEvent()
     {
      if(!m_lastSnap.valid || (!m_lastDrawRails && !m_lastDrawHist)) return;
      ulong nowMs = GetTickCount64();
      if(nowMs - m_lastRepositionMs < 200) return;

      int chartW = (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS);
      int chartH = (int)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS);
      double pMin = ChartGetDouble(0, CHART_PRICE_MIN);
      double pMax = ChartGetDouble(0, CHART_PRICE_MAX);
      if(chartW == m_lastChartW && chartH == m_lastChartH &&
         MathAbs(pMin - m_lastPMin) <= _Point && MathAbs(pMax - m_lastPMax) <= _Point)
         return;

      datetime now = iTime(_Symbol, _Period, 0);
      if(now <= 0) return;
      m_lastRepositionMs = nowMs;
      m_lastChartW = chartW;
      m_lastChartH = chartH;
      m_lastPMin   = pMin;
      m_lastPMax   = pMax;
      RenderPinnedHistogramAndLabels(m_lastSnap, m_lastWaveDirEnum, m_lastDrawRails, m_lastDrawHist, now);
      ChartRedraw(0);
     }

   // Primary renderer: draws strictly from the exact SVpSnapshot used by Stage 7 VP.
   // Histogram & POC/VAH/VAL labels are pinned to the right edge of the chart screen.
   void DrawFromSnapshot(const SVpSnapshot &snap,
                         ENUM_SIGNAL activeWaveDir = SIGNAL_NONE,
                         bool drawRails = true,
                         bool drawHistogram = true,
                         bool forceRedraw = false)
     {
      if(!drawRails && !drawHistogram)
        {
         Clear();
         m_lastSnap.Reset();
         m_lastDrawRails = false;
         m_lastDrawHist  = false;
         return;
        }
      if(!snap.valid || snap.bins <= 0 || snap.binSize <= 0.0 || snap.maxBinVol <= 0.0)
         return;

      datetime now = iTime(_Symbol, _Period, 0);
      if(now <= 0) return;
      bool pocExists = (ObjectFind(0, XAU_VP_PREFIX + "poc") >= 0);
      if(!forceRedraw && pocExists && now == m_lastDrawBar && (int)activeWaveDir == m_lastWaveDir && drawHistogram == m_lastDrawHist)
         return;

      if(!pocExists || drawHistogram != m_lastDrawHist)
         Clear();

      int barSecs = PeriodSeconds(_Period);
      if(barSecs <= 0) barSecs = 900;
      datetime lineStart = now - 20 * barSecs;
      datetime lineEnd   = now + 2 * barSecs;

      color pocClr = (m_theme == VP_THEME_INSTITUTIONAL) ? C'245,158,11' : C'255,191,0';
      color vaClr  = (m_theme == VP_THEME_INSTITUTIONAL) ? C'88,115,152' : C'100,149,237';

      if(drawRails)
        {
         UpsertRailLine(XAU_VP_PREFIX + "poc", lineStart, lineEnd, snap.poc, pocClr, STYLE_SOLID, 1);
         UpsertRailLine(XAU_VP_PREFIX + "vah", lineStart, lineEnd, snap.vah, vaClr,
                        (activeWaveDir == SIGNAL_BUY ? STYLE_DASH : STYLE_DOT), 1);
         UpsertRailLine(XAU_VP_PREFIX + "val", lineStart, lineEnd, snap.val, vaClr,
                        (activeWaveDir == SIGNAL_SELL ? STYLE_DASH : STYLE_DOT), 1);
        }
      else
        {
         if(ObjectFind(0, XAU_VP_PREFIX + "poc") >= 0) ObjectDelete(0, XAU_VP_PREFIX + "poc");
         if(ObjectFind(0, XAU_VP_PREFIX + "vah") >= 0) ObjectDelete(0, XAU_VP_PREFIX + "vah");
         if(ObjectFind(0, XAU_VP_PREFIX + "val") >= 0) ObjectDelete(0, XAU_VP_PREFIX + "val");
        }

      RenderPinnedHistogramAndLabels(snap, activeWaveDir, drawRails, drawHistogram, now);

      m_lastSnap         = snap;
      m_lastDrawBar      = now;
      m_lastWaveDir      = (int)activeWaveDir;
      m_lastWaveDirEnum  = activeWaveDir;
      m_lastDrawHist     = drawHistogram;
      m_lastDrawRails    = drawRails;
      m_lastChartW       = (int)ChartGetInteger(0, CHART_WIDTH_IN_PIXELS);
      m_lastChartH       = (int)ChartGetInteger(0, CHART_HEIGHT_IN_PIXELS);
      m_lastPMin         = ChartGetDouble(0, CHART_PRICE_MIN);
      m_lastPMax         = ChartGetDouble(0, CHART_PRICE_MAX);
      m_lastRepositionMs = GetTickCount64();
      ChartRedraw(0);
     }

   // Backward-compatible wrapper (computes snapshot and renders using current m_enabled)
   void DrawOnEntry(datetime anchorTime = 0, double entryPrice = 0.0, int lookback = 0,
                    ENUM_SIGNAL activeWaveDir = SIGNAL_NONE)
     {
      int useLookback = (lookback > 0) ? lookback : m_lookback;
      SVpSnapshot snap;
      snap.Reset();
      if(!ComputeSnapshot(snap, useLookback, m_bins, m_valAreaPct)) return;
      DrawFromSnapshot(snap, activeWaveDir, true, m_enabled, true);
     }
  };

#endif
