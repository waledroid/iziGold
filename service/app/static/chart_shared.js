/* Shared chart, Volume Profile, viewport, and Move-SL math classes used by
 * both the local Webapp (:9000 dashboard.js) and Telegram Mini-App (:9101 miniapp.html).
 * Single source of truth for MT5 institutional styling & interaction math.
 */
(function (global) {
  "use strict";

  function isFiniteNum(v) {
    return typeof v === "number" && Number.isFinite(v);
  }

  class IziVolumeProfile {
    /**
     * Compute closed-bar Volume Profile matching MT5 CStage7VolumeProfile (shift 1..lookback).
     */
    static compute(rawCandles, lookback = 100, bins = 28, vaPct = 0.70) {
      if (!Array.isArray(rawCandles) || rawCandles.length < 22) return null;
      const end = rawCandles.length - 1;
      const start = Math.max(0, end - lookback);
      const sl = rawCandles.slice(start, end);
      if (sl.length < 20) return null;

      let maxP = -Infinity;
      let minP = Infinity;
      let totalVol = 0;
      for (let i = 0; i < sl.length; i++) {
        const b = sl[i];
        if (!b || !isFiniteNum(b.h) || !isFiniteNum(b.l)) continue;
        if (b.h > maxP) maxP = b.h;
        if (b.l < minP) minP = b.l;
        totalVol += (isFiniteNum(b.v) && b.v > 0) ? b.v : 1;
      }
      if (!Number.isFinite(maxP) || !Number.isFinite(minP) || maxP <= minP || totalVol <= 0) return null;

      const binSize = (maxP - minP) / bins;
      if (binSize <= 0) return null;

      const binVol = new Array(bins).fill(0);
      for (let j = 0; j < sl.length; j++) {
        const c = sl[j];
        const vol = (isFiniteNum(c.v) && c.v > 0) ? c.v : 1;
        const sb = Math.max(0, Math.min(bins - 1, Math.floor((c.l - minP) / binSize)));
        const eb = Math.max(0, Math.min(bins - 1, Math.floor((c.h - minP) / binSize)));
        const span = Math.max(1, eb - sb + 1);
        const vpb = vol / span;
        for (let bi = sb; bi <= eb; bi++) binVol[bi] += vpb;
      }

      let pocBin = 0;
      let maxBinVol = binVol[0];
      let sumBins = binVol[0];
      for (let m = 1; m < bins; m++) {
        sumBins += binVol[m];
        if (binVol[m] > maxBinVol) {
          maxBinVol = binVol[m];
          pocBin = m;
        }
      }
      const avgBinVol = sumBins / bins;
      const poc = minP + (pocBin + 0.5) * binSize;

      const targetVol = totalVol * vaPct;
      let curVol = binVol[pocBin];
      let lo = pocBin;
      let hi = pocBin;
      while (curVol < targetVol && (lo > 0 || hi < bins - 1)) {
        const nlo = lo > 0 ? binVol[lo - 1] : -1;
        const nhi = hi < bins - 1 ? binVol[hi + 1] : -1;
        if (nhi >= nlo && hi < bins - 1) { hi++; curVol += binVol[hi]; }
        else if (lo > 0) { lo--; curVol += binVol[lo]; }
        else break;
      }

      return {
        minP, maxP, binSize, bins,
        binVol, maxBinVol, avgBinVol,
        pocBin, loBin: lo, hiBin: hi,
        poc,
        val: minP + lo * binSize,
        vah: minP + (hi + 1) * binSize,
      };
    }

    /**
     * Evaluate Stage 7 VP energy ("HIGH" | "MED" | "LOW") from either a full
     * client-computed snapshot or a server `/api/overlays` volume_profile object.
     */
    static evalEnergy(vp, dir, px) {
      if (!vp || !isFiniteNum(px) || px <= 0) return "";
      if (Array.isArray(vp.binVol) && vp.binSize > 0 && (dir === "BUY" || dir === "SELL")) {
        const bi = Math.max(0, Math.min(vp.bins - 1, Math.floor((px - vp.minP) / vp.binSize)));
        const dens = vp.avgBinVol > 0 ? (vp.binVol[bi] / vp.avgBinVol) : 1.0;
        const outside = (dir === "BUY") ? (px > vp.vah) : (px < vp.val);
        const onTrendPoc = (dir === "BUY") ? (px >= vp.poc) : (px <= vp.poc);
        if (dens > 1.50) return "LOW";
        if (!outside && !onTrendPoc) return "LOW";
        if (outside || dens <= 0.85) return "HIGH";
        return "MED";
      }
      const val = Number(vp.val || 0);
      const poc = Number(vp.poc || 0);
      const vah = Number(vp.vah || 0);
      if (!(val > 0 && poc > 0 && vah > 0)) return "";
      if (dir === "BUY") return px > vah ? "HIGH" : (px >= poc ? "MED" : "LOW");
      if (dir === "SELL") return px < val ? "HIGH" : (px <= poc ? "MED" : "LOW");
      return (px >= val && px <= vah) ? "MED" : "HIGH";
    }

    /**
     * Render MT5 institutional right-margin Volume Profile histogram + POC/VAH/VAL rails.
     * Accepts either server format (`vp.bins = [{low,high,pct,in_va,is_poc}]`)
     * or client format (`vp.binVol = [...]`).
     */
    static render(canvas, chart, series, vp, opts = {}) {
      if (!canvas) return;
      const ctx = canvas.getContext("2d");
      const dpr = window.devicePixelRatio || 1;
      const rect = canvas.getBoundingClientRect();
      canvas.width = Math.max(1, Math.round(rect.width * dpr));
      canvas.height = Math.max(1, Math.round(rect.height * dpr));
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
      ctx.clearRect(0, 0, rect.width, rect.height);

      if (opts.enabled === false || !vp || !series || !chart) return;

      const w = rect.width;
      const h = rect.height;
      const compact = !!opts.compact;

      const layout = computeRightMarginLayout(chart, w, compact, true);
      const xRight = layout.vpRight;
      const histMaxW = layout.histMaxW;

      // Rail start: 20 bars left of latest candle (matches MT5 lineStart = now - 20 * barSecs)
      let railStartX = Math.max(8, xRight - histMaxW - (compact ? 180 : 220));
      const candles = Array.isArray(opts.candles) ? opts.candles : null;
      try {
        if (candles && candles.length >= 2) {
          const idx20 = Math.max(0, candles.length - 21);
          const cItem = candles[idx20];
          const tVal = (cItem && cItem.t != null) ? cItem.t : (cItem ? cItem.time : null);
          if (tVal != null) {
            const cx = chart.timeScale().timeToCoordinate(tVal);
            if (isFiniteNum(cx)) {
              railStartX = Math.max(0, Math.min(cx, xRight - histMaxW - 32));
            }
          }
        }
      } catch (e) {}

      // Normalize bins into unified [{low, high, pct, inVa, isPoc}]
      let normBins = [];
      if (Array.isArray(vp.bins) && vp.bins.length) {
        normBins = vp.bins.map((b, idx) => ({
          low: b.low,
          high: b.high,
          pct: b.pct || 0,
          inVa: !!b.in_va,
          isPoc: !!b.is_poc || (vp.poc_bin != null && idx === vp.poc_bin),
        }));
      } else if (Array.isArray(vp.binVol) && vp.maxBinVol > 0) {
        for (let b = 0; b < vp.bins; b++) {
          if (vp.binVol[b] <= 0) continue;
          const pLo = vp.minP + b * vp.binSize;
          normBins.push({
            low: pLo,
            high: pLo + vp.binSize,
            pct: vp.binVol[b] / vp.maxBinVol,
            inVa: b >= vp.loBin && b <= vp.hiBin,
            isPoc: b === vp.pocBin,
          });
        }
      }
      if (!normBins.length) return;

      // 1. Monochrome institutional slate/graphite histogram + amber POC bar
      for (let i = 0; i < normBins.length; i++) {
        const b = normBins[i];
        if (!isFiniteNum(b.low) || !isFiniteNum(b.high)) continue;
        try {
          const yHigh = series.priceToCoordinate(b.high);
          const yLow = series.priceToCoordinate(b.low);
          if (yHigh == null || yLow == null) continue;
          const top = Math.min(yHigh, yLow);
          const barH = Math.max(1.6, Math.abs(yLow - yHigh) - 0.5);
          if (top + barH < 0 || top > h) continue;
          const totW = Math.max(2, Math.round(b.pct * histMaxW));
          ctx.fillStyle = b.isPoc
            ? "rgba(115, 82, 24, 0.94)"
            : (b.inVa ? "rgba(36, 48, 68, 0.92)" : "rgba(24, 30, 42, 0.88)");
          ctx.fillRect(xRight - totW, top, totW, barH);
        } catch (err) {}
      }

      // 2. POC (#f59e0b) + VAH/VAL (#587398) trigger rails
      const waveDir = opts.waveDir || null;
      const lblX = layout.vpLblX;
      const rails = [
        { price: vp.poc, color: "#f59e0b", dash: [], label: "POC" },
        { price: vp.vah, color: "#587398", dash: waveDir === "BUY" ? [5, 3] : [2, 3], label: waveDir === "BUY" ? "VAH > BUY" : "VAH" },
        { price: vp.val, color: "#587398", dash: waveDir === "SELL" ? [5, 3] : [2, 3], label: waveDir === "SELL" ? "VAL < SELL" : "VAL" },
      ];
      ctx.font = (compact ? '600 9px' : '600 9.5px') + ' "JetBrains Mono", Consolas, monospace';
      ctx.textAlign = "right";
      ctx.textBaseline = "bottom";

      for (let r = 0; r < rails.length; r++) {
        const rl = rails[r];
        if (!isFiniteNum(rl.price) || rl.price <= 0) continue;
        try {
          const y = series.priceToCoordinate(rl.price);
          if (y == null || y < 0 || y > h) continue;
          const yCrisp = Math.round(y) + 0.5;
          ctx.save();
          ctx.strokeStyle = rl.color;
          ctx.lineWidth = 1;
          if (ctx.setLineDash) ctx.setLineDash(rl.dash);
          ctx.beginPath();
          ctx.moveTo(railStartX, yCrisp);
          ctx.lineTo(xRight, yCrisp);
          ctx.stroke();
          if (ctx.setLineDash) ctx.setLineDash([]);
          ctx.fillStyle = rl.color;
          ctx.fillText(rl.label, lblX, Math.max(11, yCrisp - 2));
          ctx.restore();
        } catch (err) {}
      }
    }
  }

  class IziChartViewport {
    static defaultZoomBars(mobileBreakpoint = 768, mobileBars = 26, desktopBars = 38) {
      return (window.innerWidth < mobileBreakpoint) ? mobileBars : desktopBars;
    }

    static zoomToCurrent(chart, candles, opts = {}) {
      if (!chart || !Array.isArray(candles) || !candles.length) return;
      const numBars = opts.numBars || IziChartViewport.defaultZoomBars(
        opts.mobileBreakpoint || 768,
        opts.mobileBars || 26,
        opts.desktopBars || 38
      );
      const rightOffset = (opts.rightOffset != null) ? opts.rightOffset : 14;
      const lastIdx = candles.length - 1;
      try { chart.priceScale("right").applyOptions({ autoScale: true }); } catch (e) {}
      try {
        chart.timeScale().setVisibleLogicalRange({
          from: Math.max(0, lastIdx - numBars + 1),
          to: lastIdx + rightOffset,
        });
      } catch (e) {
        try {
          const lastC = candles[lastIdx];
          const lastT = (lastC.t != null) ? lastC.t : lastC.time;
          const bSec = opts.barSec || 900;
          chart.timeScale().setVisibleRange({
            from: lastT - numBars * bSec,
            to: lastT + rightOffset * bSec,
          });
        } catch (err) {}
      }
    }
  }

  class IziMoveSlMath {
    /**
     * Compute target SL price for 'be' (Breakeven) or 'half' (Lock +50% profit).
     * Returns { ok: boolean, price?: number, error?: string, label?: string }.
     */
    static computePreset(preset, meta) {
      if (!meta || !isFiniteNum(meta.avgEntry)) {
        return { ok: false, error: "No active trade." };
      }
      if (preset === "half") {
        if (!isFiniteNum(meta.livePx) || meta.livePx <= 0) {
          return { ok: false, error: "Live price unavailable." };
        }
        const inProfit = meta.dir === "BUY"
          ? (meta.livePx > meta.avgEntry)
          : (meta.livePx < meta.avgEntry);
        if (!inProfit) {
          return { ok: false, error: "Trade is not in profit yet for +50% lock." };
        }
        return {
          ok: true,
          price: (meta.avgEntry + meta.livePx) / 2,
          label: "+50% Profit Lock",
        };
      }
      return {
        ok: true,
        price: meta.avgEntry,
        label: "Breakeven",
      };
    }

    /**
     * Validate a candidate SL price against side-of-market live price.
     * Returns { ok: boolean, error: string }.
     */
    static validatePrice(slPx, meta) {
      if (!meta) return { ok: false, error: "No active trade." };
      if (!isFiniteNum(slPx) || slPx <= 0) {
        return { ok: false, error: "Invalid SL price." };
      }
      const livePx = Number(meta.livePx || 0);
      if (isFiniteNum(livePx) && livePx > 0) {
        if (meta.dir === "BUY" && slPx >= livePx) {
          return { ok: false, error: "BUY SL must be below " + livePx.toFixed(2) };
        }
        if (meta.dir === "SELL" && slPx <= livePx) {
          return { ok: false, error: "SELL SL must be above " + livePx.toFixed(2) };
        }
      }
      return { ok: true, error: "" };
    }

    /**
     * Estimate basket USD P/L if stopped at slPx.
     * XAUUSD = 100 oz/lot, BTCUSD = 1 BTC/lot.
     */
    static estimatePnl(slPx, meta) {
      if (!meta || !isFiniteNum(slPx) || !isFiniteNum(meta.avgEntry) || !isFiniteNum(meta.totLots)) {
        return null;
      }
      const sym = String(meta.sym || "XAUUSD").toUpperCase();
      const contractSize = sym.indexOf("BTC") >= 0 ? 1 : 100;
      const delta = meta.dir === "BUY" ? (slPx - meta.avgEntry) : (meta.avgEntry - slPx);
      return delta * meta.totLots * contractSize;
    }

    /**
     * Pick initial SL line placement when opening interactive drag mode:
     * current broker SL if set, otherwise avgEntry (if valid side) or slight offset from livePx.
     */
    static initialPrice(meta) {
      if (!meta) return 0;
      const curSl = Number(meta.curSl || 0);
      if (isFiniteNum(curSl) && curSl > 0 && IziMoveSlMath.validatePrice(curSl, meta).ok) {
        return curSl;
      }
      const avgEntry = Number(meta.avgEntry || 0);
      if (isFiniteNum(avgEntry) && avgEntry > 0 && IziMoveSlMath.validatePrice(avgEntry, meta).ok) {
        return avgEntry;
      }
      const livePx = Number(meta.livePx || 0);
      if (isFiniteNum(livePx) && livePx > 0) {
        const step = String(meta.sym || "").toUpperCase().indexOf("BTC") >= 0 ? 150 : 3.0;
        return meta.dir === "BUY" ? (livePx - step) : (livePx + step);
      }
      return avgEntry > 0 ? avgEntry : 0;
    }
  }

  function formatRegimeLabel(raw) {
    const k = String(raw || "").trim().toLowerCase();
    if (!k) return "";
    if (k === "iziwave_core") return "iziWave Core";
    if (k === "hybrid_runner") return "Hybrid Runner";
    if (k === "wave_rider") return "Wave-Rider";
    if (k === "chop_defense") return "Chop Defense";
    return k.replace(/_/g, " ");
  }

  function formatWallLabel(z) {
    if (z && z.label) return String(z.label);
    const tier = String((z && z.tier) || "").toUpperCase();
    const isRes = (z && z.role === "resistance");
    if (tier === "H4") return isRes ? "H4.R3" : "H4.S3";
    if (tier === "H1") return isRes ? "H1.R2" : "H1.S2";
    if (tier === "M15") return isRes ? "M15.R1" : "M15.S1";
    return tier + (isRes ? ".R" : ".S");
  }

  /**
   * Select all 6 canonical walls (H4.R3, H1.R2, M15.R1, M15.S1, H1.S2, H4.S3)
   * with zero tier pruning or arbitrary 2-per-side caps.
   */
  function selectSixWalls(zones, curPrice) {
    const list = Array.isArray(zones) ? zones : [];
    const order = ["H4.R3", "H1.R2", "M15.R1", "M15.S1", "H1.S2", "H4.S3"];
    const byLbl = {};

    for (let i = 0; i < list.length; i++) {
      const z = list[i];
      if (!z || (z.role !== "support" && z.role !== "resistance")) continue;
      if (!isFiniteNum(Number(z.lo)) || !isFiniteNum(Number(z.hi)) || !(Number(z.hi) > Number(z.lo))) continue;
      if (z.label && order.indexOf(z.label) >= 0) {
        byLbl[z.label] = z;
      }
    }

    // Fallback for any slot missing an explicit label
    const tiers = ["H4", "H1", "M15"];
    for (let ti = 0; ti < tiers.length; ti++) {
      const tier = tiers[ti];
      const roles = ["resistance", "support"];
      for (let ri = 0; ri < roles.length; ri++) {
        const role = roles[ri];
        const lbl = formatWallLabel({ tier: tier, role: role });
        if (byLbl[lbl]) continue;
        let best = null;
        let bestDist = Infinity;
        for (let k = 0; k < list.length; k++) {
          const z = list[k];
          if (!z || String(z.tier || "").toUpperCase() !== tier || z.role !== role) continue;
          if (!isFiniteNum(Number(z.lo)) || !isFiniteNum(Number(z.hi)) || !(Number(z.hi) > Number(z.lo))) continue;
          const d = (role === "resistance")
            ? (curPrice <= z.hi ? Math.max(0, z.lo - curPrice) : (curPrice - z.hi + 1e6))
            : (curPrice >= z.lo ? Math.max(0, curPrice - z.hi) : (z.lo - curPrice + 1e6));
          if (d < bestDist) {
            bestDist = d;
            best = z;
          }
        }
        if (best) byLbl[lbl] = Object.assign({}, best, { label: lbl });
      }
    }

    const out = [];
    for (let o = 0; o < order.length; o++) {
      if (byLbl[order[o]]) out.push(byLbl[order[o]]);
    }
    return out;
  }

  function hexToRgba(hex, alpha) {
    const clean = String(hex || "").replace("#", "").trim();
    if (clean.length !== 6) return "rgba(245, 158, 11, " + alpha + ")";
    const r = parseInt(clean.slice(0, 2), 16);
    const g = parseInt(clean.slice(2, 4), 16);
    const b = parseInt(clean.slice(4, 6), 16);
    return "rgba(" + r + ", " + g + ", " + b + ", " + alpha + ")";
  }

  /**
   * Estimate SMA(period) ATR from either {h,l,c} or {high,low,close} candle arrays.
   */
  function estimateAtr(candles, period = 14) {
    if (!Array.isArray(candles) || candles.length < 2) return 0;
    const end = candles.length - 1;
    const start = Math.max(1, end - period + 1);
    let sum = 0;
    let count = 0;
    for (let i = start; i <= end; i++) {
      const c = candles[i];
      const p = candles[i - 1];
      if (!c || !p) continue;
      const h = isFiniteNum(c.h) ? c.h : c.high;
      const l = isFiniteNum(c.l) ? c.l : c.low;
      const pc = isFiniteNum(p.c) ? p.c : p.close;
      if (!isFiniteNum(h) || !isFiniteNum(l) || !isFiniteNum(pc)) continue;
      const tr = Math.max(h - l, Math.abs(h - pc), Math.abs(l - pc));
      if (tr > 0) { sum += tr; count++; }
    }
    return count > 0 ? (sum / count) : 0;
  }

  /**
   * Classify the 6 canonical S/R walls into live visual states:
   *   - "armed"   : EA S/R watcher or H4 WAITING_BREAK is actively armed on this wall
   *   - "testing" : Closest support/resistance wall within proximityAtr (0.30 ATR) or touched by live price
   *   - "idle"    : Passive reference wall
   */
  function classifyWallStates(sixWalls, curPrice, atr, armedWallLabel, chartSpec) {
    const walls = Array.isArray(sixWalls) ? sixWalls : [];
    const srSpec = (chartSpec && chartSpec.sr_zones) || {};
    const stSpec = srSpec.states || {};
    const proxAtr = isFiniteNum(Number(stSpec.proximity_atr)) ? Number(stSpec.proximity_atr) : 0.30;

    const supIdle = (srSpec.support && srSpec.support.color) || "#add8e6";
    const resIdle = (srSpec.resistance && srSpec.resistance.color) || "#fff59d";

    const testCfg = stSpec.testing || {};
    const testClr = testCfg.color || "#f59e0b";
    const testAlpha = isFiniteNum(Number(testCfg.fill_alpha)) ? Number(testCfg.fill_alpha) : 0.14;

    const armedResCfg = stSpec.armed_resistance || {};
    const armedResClr = armedResCfg.color || "#ff5722";
    const armedResAlpha = isFiniteNum(Number(armedResCfg.fill_alpha)) ? Number(armedResCfg.fill_alpha) : 0.24;

    const armedSupCfg = stSpec.armed_support || {};
    const armedSupClr = armedSupCfg.color || "#00e5ff";
    const armedSupAlpha = isFiniteNum(Number(armedSupCfg.fill_alpha)) ? Number(armedSupCfg.fill_alpha) : 0.24;

    const armedNorm = String(armedWallLabel || "").trim().toUpperCase();
    const effAtr = isFiniteNum(atr) && atr > 0 ? atr : 0;
    const pxOk = isFiniteNum(curPrice) && curPrice > 0;

    let closestRes = -1;
    let closestSup = -1;
    let bestResDist = Infinity;
    let bestSupDist = Infinity;
    const dists = new Array(walls.length).fill(Infinity);

    for (let i = 0; i < walls.length; i++) {
      const z = walls[i];
      if (!z || !pxOk) continue;
      const lo = Number(z.lo);
      const hi = Number(z.hi);
      if (!isFiniteNum(lo) || !isFiniteNum(hi)) continue;
      let d = 0;
      if (curPrice < lo) d = lo - curPrice;
      else if (curPrice > hi) d = curPrice - hi;
      dists[i] = d;
      if (z.role === "resistance") {
        const eligible = curPrice <= hi + proxAtr * effAtr;
        if (eligible && d < bestResDist) { bestResDist = d; closestRes = i; }
      } else if (z.role === "support") {
        const eligible = curPrice >= lo - proxAtr * effAtr;
        if (eligible && d < bestSupDist) { bestSupDist = d; closestSup = i; }
      }
    }

    const out = [];
    for (let i = 0; i < walls.length; i++) {
      const z = walls[i];
      const isRes = z.role === "resistance";
      const tier = String(z.tier || "M15").toUpperCase();
      const label = formatWallLabel(z);
      const labelUp = label.toUpperCase();

      let state = "idle";
      if (armedNorm && labelUp === armedNorm) {
        state = "armed";
      } else if (effAtr > 0 && pxOk && (i === closestRes || i === closestSup) && dists[i] <= proxAtr * effAtr) {
        state = "testing";
      }

      let color = isRes ? resIdle : supIdle;
      let fillRgba = isRes ? "rgba(255, 245, 157, 0.40)" : "rgba(173, 216, 230, 0.40)";
      let lineWidth = (tier === "H4") ? 2 : 1;
      let lineStyle = (tier === "M15") ? "dotted" : "solid";
      let badge = "";

      if (state === "testing") {
        color = testClr;
        fillRgba = hexToRgba(testClr, testAlpha);
        lineWidth = 2;
        lineStyle = "solid";
        badge = " ~";
      } else if (state === "armed") {
        color = isRes ? armedResClr : armedSupClr;
        fillRgba = hexToRgba(color, isRes ? armedResAlpha : armedSupAlpha);
        lineWidth = 2;
        lineStyle = "solid";
        badge = " ⚡ARMED";
      }

      out.push({
        zone: z,
        label: label,
        tier: tier,
        isRes: isRes,
        state: state,
        color: color,
        fillRgba: fillRgba,
        lineWidth: lineWidth,
        lineStyle: lineStyle,
        badge: badge,
      });
    }
    return out;
  }

  function wallStateSignature(classified) {
    if (!Array.isArray(classified) || !classified.length) return "";
    return classified.map(function (c) { return c.label + ":" + c.state; }).join("|");
  }

  /**
   * Shared right-margin lane geometry ordered strictly RIGHT -> LEFT:
   *   Price Scale | VP (bars + labels) | space | Fib numbers | space | S/R wall numbers
   */
  function computeRightMarginLayout(chart, w, compact, vpVisible = true) {
    let priceScaleW = compact ? 62 : 66;
    try {
      const psW = chart && chart.priceScale && chart.priceScale("right") && chart.priceScale("right").width();
      if (isFiniteNum(psW) && psW > 20) priceScaleW = psW;
    } catch (e) {}
    const vpRight = Math.max(compact ? 70 : 80, w - priceScaleW - 4);
    const histMaxW = compact
      ? Math.min(64, Math.max(32, Math.round(w * 0.10)))
      : Math.min(72, Math.max(38, Math.round(w * 0.075)));
    const vpLblX = vpRight - histMaxW - (compact ? 5 : 6);
    const fibRight = vpVisible
      ? Math.max(compact ? 110 : 200, vpRight - histMaxW - (compact ? 64 : 92))
      : Math.max(compact ? 80 : 120, vpRight - 8);
    const srRight = Math.max(compact ? 60 : 100, fibRight - (compact ? 72 : 96));
    return { priceScaleW, vpRight, histMaxW, vpLblX, fibRight, srRight, contentRight: fibRight };
  }

  /**
   * Unified Real-Time Per-Wave Fibonacci Overlay Renderer shared by Webapp (:9000)
   * and Telegram Mini-App (:9101), consuming live `fib_levels` streamed from MT5 CFibEngineModule.
   */
  class IziFibOverlay {
    static render(canvas, chart, series, fib, opts = {}) {
      if (!canvas) return;
      const ctx = canvas.getContext("2d");
      const dpr = window.devicePixelRatio || 1;
      const rect = canvas.getBoundingClientRect();
      if (!rect || rect.width <= 0 || rect.height <= 0) return;

      canvas.width = rect.width * dpr;
      canvas.height = rect.height * dpr;
      ctx.scale(dpr, dpr);
      ctx.clearRect(0, 0, rect.width, rect.height);

      const enabled = opts.enabled !== false;
      if (!enabled || !chart || !series || !fib || typeof fib !== "object") return;

      const w = rect.width;
      const h = rect.height;
      const compact = !!opts.compact;
      const vpVisible = opts.vpVisible !== false;
      const layout = computeRightMarginLayout(chart, w, compact, vpVisible);
      // Stop Fib cleanly to the left of Volume Profile labels + histogram with an empty gap
      const xRight = layout.fibRight;

      // Anchor visual Fib box strictly at the current HalfTrend wave flip (wave_id),
      // never stretching back into the previous wave (fallback t_a if wave_id missing).
      const anchorTs = (isFiniteNum(Number(fib.wave_id)) && Number(fib.wave_id) > 0)
        ? Number(fib.wave_id)
        : Number(fib.t_a);
      let xLeft = Math.max(8, xRight - (compact ? 80 : 120));
      if (isFiniteNum(anchorTs) && anchorTs > 0) {
        try {
          let tA = anchorTs;
          const candles = Array.isArray(opts.candles) ? opts.candles : null;
          if (candles && candles.length) {
            // Snap tA to nearest candle time <= tA
            const firstT = candles[0].time != null ? candles[0].time : candles[0].t;
            const lastT = candles[candles.length - 1].time != null ? candles[candles.length - 1].time : candles[candles.length - 1].t;
            if (tA <= firstT) {
              tA = firstT;
            } else if (tA < lastT) {
              for (let i = candles.length - 1; i >= 0; i--) {
                const ct = candles[i].time != null ? candles[i].time : candles[i].t;
                if (ct <= tA) { tA = ct; break; }
              }
            }
          }
          const cx = chart.timeScale().timeToCoordinate(tA);
          if (isFiniteNum(cx)) {
            xLeft = Math.max(8, Math.min(cx, xRight - 28));
          }
        } catch (e) {}
      }
      if (xRight <= xLeft + 24) return;

      const activeLvl = String(fib.active_lvl || "");
      const zone = String(fib.zone || "").toUpperCase();
      const gpActive = (zone === "GOLDEN" || !!fib.golden_rej);
      const extBreaks = Number(fib.ext_breaks || 0);
      const extPct = Number(fib.ext_pct || 0);

      function clusterBadge(sc) {
        const n = Number(sc || 0);
        if (n >= 3) return " ★3";
        if (n === 2) return " ★2";
        return "";
      }

      // 1. Shaded Golden Pocket Band (38.2% - 61.8%)
      const r382 = Number(fib.r382 || 0);
      const r618 = Number(fib.r618 || 0);
      if (r382 > 0 && r618 > 0) {
        const y382 = series.priceToCoordinate(r382);
        const y618 = series.priceToCoordinate(r618);
        if (y382 != null && y618 != null) {
          const topY = Math.min(y382, y618);
          const boxH = Math.max(2, Math.abs(y618 - y382));
          ctx.save();
          ctx.fillStyle = gpActive ? "rgba(217, 70, 239, 0.18)" : "rgba(168, 85, 247, 0.08)";
          ctx.fillRect(xLeft, topY, xRight - xLeft, boxH);
          ctx.restore();
        }
      }

      // 2. Helper to draw a Fib ray + right-aligned label in the Fib lane (between S/R and VP)
      function drawLevel(price, label, color, lineWidth, dash, bold) {
        if (!isFiniteNum(price) || price <= 0) return;
        const y = series.priceToCoordinate(price);
        if (y == null || y < 6 || y > h - 6) return;
        ctx.save();
        ctx.strokeStyle = color;
        ctx.lineWidth = lineWidth;
        if (ctx.setLineDash && dash && dash.length) ctx.setLineDash(dash);
        ctx.beginPath();
        ctx.moveTo(xLeft, y);
        ctx.lineTo(xRight, y);
        ctx.stroke();
        if (ctx.setLineDash) ctx.setLineDash([]);

        ctx.font = (bold ? "700 " : "500 ") + (compact ? "9px" : "10px") + ' "JetBrains Mono", monospace';
        const tw = ctx.measureText(label).width;
        const tx = Math.max(xLeft + 4, xRight - tw - 4);
        const ty = Math.max(11, Math.min(h - 4, y - 3));
        const padX = 3;
        const lblH = compact ? 11 : 12;
        ctx.fillStyle = "rgba(7, 11, 19, 0.72)";
        ctx.fillRect(tx - padX, ty - lblH + 2, tw + padX * 2, lblH);
        ctx.fillStyle = color;
        ctx.fillText(label, tx, ty);
        ctx.restore();
      }

      // Retracement Grid (38.2 / 50.0 / 61.8 / 78.6)
      const r500 = Number(fib.r500 || 0);
      const r786 = Number(fib.r786 || 0);
      if (r382 > 0) {
        const hit = activeLvl === "38.2%";
        drawLevel(r382, "F 38.2%" + clusterBadge(fib.c382), hit ? "#f59e0b" : "rgba(167, 139, 250, 0.85)", hit ? 1.8 : 1, [3, 3], hit);
      }
      if (r500 > 0) {
        const hit = activeLvl === "50.0%";
        drawLevel(r500, "F 50.0%" + clusterBadge(fib.c500), hit ? "#f59e0b" : "rgba(192, 132, 252, 0.85)", hit ? 1.8 : 1, [5, 3], hit);
      }
      if (r618 > 0) {
        const hit = !!fib.golden_rej || activeLvl === "61.8%";
        const lbl618 = (fib.golden_rej ? "F 61.8% ⚡REJ" : "F 61.8%") + clusterBadge(fib.c618);
        drawLevel(r618, lbl618, hit ? "#f472b6" : "rgba(217, 70, 239, 0.92)", (gpActive || hit) ? 2 : 1.2, [], gpActive || hit);
      }
      if (r786 > 0) {
        drawLevel(r786, "F 78.6%", "rgba(148, 163, 184, 0.60)", 1, [2, 3], false);
      }

      // Structural Extension Ladder (100.0 / 127.2 / 161.8 / 200.0 / 261.8)
      const e1000 = Number(fib.e1000 || 0);
      const e1272 = Number(fib.e1272 || 0);
      const e1618 = Number(fib.e1618 || 0);
      const e2000 = Number(fib.e2000 || 0);
      const e2618 = Number(fib.e2618 || 0);
      if (e1000 > 0) {
        const hit = zone === "EXT100";
        drawLevel(e1000, "F 100%", hit ? "#2dd4bf" : "rgba(45, 212, 191, 0.58)", hit ? 1.6 : 1, [2, 3], hit);
      }
      if (e1272 > 0) {
        const hit = activeLvl === "127.2%";
        drawLevel(e1272, "127.2%" + clusterBadge(fib.c1272), hit ? "#38bdf8" : "rgba(56, 189, 248, 0.65)", hit ? 1.8 : 1, [3, 3], hit);
      }
      if (e1618 > 0) {
        const hit = Number(fib.ext_tier || 0) === 2 || activeLvl === "161.8%";
        drawLevel(e1618, (hit ? "161.8% !" : "161.8%") + clusterBadge(fib.c1618), hit ? "#ff5722" : "rgba(251, 146, 60, 0.90)", hit ? 2 : 1.2, [], hit);
      }
      if (e2000 > 0 && (extBreaks >= 1 || extPct >= 1.45)) {
        const hit = Number(fib.ext_tier || 0) === 3 || activeLvl === "200.0%";
        drawLevel(e2000, "200%" + clusterBadge(fib.c2000), hit ? "#ff5722" : "rgba(245, 158, 11, 0.85)", hit ? 2 : 1.1, [5, 3], hit);
      }
      if (e2618 > 0 && (extBreaks >= 2 || extPct >= 1.90)) {
        const hit = Number(fib.ext_tier || 0) === 4 || activeLvl === "261.8%";
        drawLevel(e2618, "261.8%" + clusterBadge(fib.c2618), "#ef4444", hit ? 2 : 1.2, [], hit);
      }
    }
  }

  /**
   * Shared Interactive Drag-to-Move SL Controller for Webapp (:9000) & Telegram Mini-App (:9101).
   * Lets users drag the SL line directly on Lightweight Charts (mouse + touch) or tap anywhere
   * on the chart to reposition SL, with live price + estimated USD P/L, BE/+50% snap chips,
   * side-of-market guard, and one-tap Apply / Cancel.
   */
  class IziSlDragger {
    constructor(opts) {
      this.opts = opts || {};
      this.container = this.opts.container || null;
      this.chart = this.opts.chart || null;
      this.series = this.opts.series || null;
      this.compact = !!this.opts.compact;
      this.active = false;
      this.dragging = false;
      this.submitting = false;
      this.meta = null;
      this.targetPx = 0;
      this._pointerId = null;
      this._clickHandler = null;
      this._rangeHandler = null;
      this._keyHandler = null;
      this._resizeHandler = null;
      this._els = null;
      IziSlDragger._ensureStyles();
    }

    static _ensureStyles() {
      if (typeof document === "undefined" || document.getElementById("izi-sl-dragger-styles")) return;
      const st = document.createElement("style");
      st.id = "izi-sl-dragger-styles";
      st.textContent = [
        ".izi-sld-root{position:absolute;inset:0;pointer-events:none;z-index:12;user-select:none;-webkit-user-select:none;overflow:hidden;}",
        ".izi-sld-old{position:absolute;left:0;right:56px;height:0;border-top:1px dashed rgba(251,113,133,0.45);pointer-events:none;display:none;}",
        ".izi-sld-old-lbl{position:absolute;left:8px;top:-15px;font:600 9px 'JetBrains Mono',monospace;color:rgba(251,113,133,0.75);background:rgba(13,17,26,0.72);padding:1px 4px;border-radius:3px;}",
        ".izi-sld-hit{position:absolute;left:0;right:0;height:44px;margin-top:-22px;pointer-events:auto;cursor:ns-resize;touch-action:none;display:flex;align-items:center;}",
        ".izi-sld-line{position:absolute;left:0;right:0;top:50%;height:2px;background:#f59e0b;box-shadow:0 0 10px rgba(245,158,11,0.65);pointer-events:none;transition:background 0.1s;}",
        ".izi-sld-hit.is-profit .izi-sld-line{background:#10b981;box-shadow:0 0 10px rgba(16,185,129,0.65);}",
        ".izi-sld-hit.is-risk .izi-sld-line{background:#fb7185;box-shadow:0 0 10px rgba(251,113,133,0.65);}",
        ".izi-sld-hit.is-invalid .izi-sld-line{background:#ef4444;box-shadow:0 0 12px rgba(239,68,68,0.85);height:2px;}",
        ".izi-sld-grip{position:relative;margin-left:8px;z-index:2;padding:3px 8px;border-radius:999px;font:700 10px 'JetBrains Mono',monospace;letter-spacing:0.03em;color:#0b0f19;background:#f59e0b;box-shadow:0 2px 8px rgba(0,0,0,0.55);white-space:nowrap;}",
        ".izi-sld-hit.is-profit .izi-sld-grip{background:#10b981;color:#041a12;}",
        ".izi-sld-hit.is-risk .izi-sld-grip{background:#fb7185;color:#1f070c;}",
        ".izi-sld-hit.is-invalid .izi-sld-grip{background:#ef4444;color:#fff;}",
        ".izi-sld-tag{position:relative;margin-left:auto;margin-right:6px;z-index:2;padding:3px 8px;border-radius:6px;font:700 11px 'JetBrains Mono',monospace;color:#fff;background:rgba(13,17,26,0.92);border:1.5px solid #f59e0b;box-shadow:0 2px 10px rgba(0,0,0,0.6);white-space:nowrap;}",
        ".izi-sld-hit.is-profit .izi-sld-tag{border-color:#10b981;color:#6ee7b7;}",
        ".izi-sld-hit.is-risk .izi-sld-tag{border-color:#fb7185;color:#fda4af;}",
        ".izi-sld-hit.is-invalid .izi-sld-tag{border-color:#ef4444;color:#fecaca;background:rgba(127,29,29,0.92);}",
        ".izi-sld-bar{position:absolute;top:8px;left:50%;transform:translateX(-50%);pointer-events:auto;display:flex;align-items:center;gap:5px;padding:5px 7px;border-radius:10px;background:rgba(13,17,26,0.94);border:1px solid rgba(245,197,66,0.45);box-shadow:0 6px 20px rgba(0,0,0,0.65);backdrop-filter:blur(10px);-webkit-backdrop-filter:blur(10px);max-width:calc(100% - 16px);flex-wrap:wrap;justify-content:center;}",
        ".izi-sld-bar.compact{top:6px;padding:4px 6px;gap:4px;}",
        ".izi-sld-msg{font:600 10px 'JetBrains Mono',monospace;color:#cbd5e1;padding:0 4px;white-space:nowrap;}",
        ".izi-sld-msg.err{color:#fb7185;}",
        ".izi-sld-btn{border:1px solid rgba(255,255,255,0.14);background:rgba(255,255,255,0.06);color:#f8fafc;border-radius:6px;padding:4px 8px;font:700 11px 'Plus Jakarta Sans',system-ui,sans-serif;cursor:pointer;line-height:1.2;white-space:nowrap;transition:all 0.12s;}",
        ".izi-sld-bar.compact .izi-sld-btn{padding:4px 7px;font-size:10px;}",
        ".izi-sld-btn:hover:not(:disabled){background:rgba(255,255,255,0.14);}",
        ".izi-sld-btn:disabled{opacity:0.4;cursor:not-allowed;}",
        ".izi-sld-btn-apply{background:#10b981;border-color:#10b981;color:#041a12;font-weight:800;}",
        ".izi-sld-btn-apply:hover:not(:disabled){background:#34d399;border-color:#34d399;}",
        ".izi-sld-btn-cancel{background:rgba(244,63,94,0.15);border-color:rgba(244,63,94,0.4);color:#fda4af;}",
        ".izi-sld-btn-cancel:hover:not(:disabled){background:rgba(244,63,94,0.28);}"
      ].join("\n");
      document.head.appendChild(st);
    }

    _haptic(kind) {
      try {
        const hf = window.Telegram && window.Telegram.WebApp && window.Telegram.WebApp.HapticFeedback;
        if (!hf) return;
        if (kind === "select" && hf.selectionChanged) hf.selectionChanged();
        else if (hf.impactOccurred) hf.impactOccurred(kind || "light");
      } catch (e) {}
    }

    isActive() {
      return !!this.active;
    }

    setChart(chart, series, container) {
      if (chart) this.chart = chart;
      if (series) this.series = series;
      if (container) this.container = container;
    }

    _buildDom() {
      if (this._els || !this.container) return;
      const root = document.createElement("div");
      root.className = "izi-sld-root";

      const oldLine = document.createElement("div");
      oldLine.className = "izi-sld-old";
      const oldLbl = document.createElement("span");
      oldLbl.className = "izi-sld-old-lbl";
      oldLbl.textContent = "OLD SL";
      oldLine.appendChild(oldLbl);
      root.appendChild(oldLine);

      const hit = document.createElement("div");
      hit.className = "izi-sld-hit";
      const line = document.createElement("div");
      line.className = "izi-sld-line";
      const grip = document.createElement("span");
      grip.className = "izi-sld-grip";
      grip.textContent = "⇅ DRAG SL";
      const tag = document.createElement("span");
      tag.className = "izi-sld-tag";
      hit.appendChild(line);
      hit.appendChild(grip);
      hit.appendChild(tag);
      root.appendChild(hit);

      const bar = document.createElement("div");
      bar.className = "izi-sld-bar" + (this.compact ? " compact" : "");
      const msg = document.createElement("span");
      msg.className = "izi-sld-msg";
      const btnBe = document.createElement("button");
      btnBe.type = "button";
      btnBe.className = "izi-sld-btn";
      btnBe.textContent = "BE";
      btnBe.title = "Snap SL to Breakeven";
      const btnHalf = document.createElement("button");
      btnHalf.type = "button";
      btnHalf.className = "izi-sld-btn";
      btnHalf.textContent = "+50%";
      btnHalf.title = "Snap SL to +50% profit";
      const btnApply = document.createElement("button");
      btnApply.type = "button";
      btnApply.className = "izi-sld-btn izi-sld-btn-apply";
      btnApply.textContent = "✓ Apply";
      const btnType = document.createElement("button");
      btnType.type = "button";
      btnType.className = "izi-sld-btn";
      btnType.textContent = "⌨";
      btnType.title = "Type exact SL price";
      if (typeof this.opts.onOpenModal !== "function") btnType.style.display = "none";
      const btnCancel = document.createElement("button");
      btnCancel.type = "button";
      btnCancel.className = "izi-sld-btn izi-sld-btn-cancel";
      btnCancel.textContent = "✕";
      btnCancel.title = "Cancel (Esc)";

      bar.appendChild(msg);
      bar.appendChild(btnBe);
      bar.appendChild(btnHalf);
      bar.appendChild(btnApply);
      bar.appendChild(btnType);
      bar.appendChild(btnCancel);
      root.appendChild(bar);

      this.container.appendChild(root);

      const self = this;
      btnBe.addEventListener("click", function (e) { e.stopPropagation(); self._snapPreset("be"); });
      btnHalf.addEventListener("click", function (e) { e.stopPropagation(); self._snapPreset("half"); });
      btnApply.addEventListener("click", function (e) { e.stopPropagation(); self._apply(); });
      btnCancel.addEventListener("click", function (e) { e.stopPropagation(); self.close(); });
      btnType.addEventListener("click", function (e) {
        e.stopPropagation();
        const px = self.targetPx;
        self.close();
        if (typeof self.opts.onOpenModal === "function") self.opts.onOpenModal(px);
      });

      const onDown = function (e) {
        if (!self.active || self.submitting) return;
        e.preventDefault();
        e.stopPropagation();
        self.dragging = true;
        self._pointerId = e.pointerId;
        try { hit.setPointerCapture(e.pointerId); } catch (err) {}
        self._setChartInteract(false);
        self._updateFromClientY(e.clientY);
      };
      const onMove = function (e) {
        if (!self.dragging || (self._pointerId != null && e.pointerId !== self._pointerId)) return;
        e.preventDefault();
        self._updateFromClientY(e.clientY);
      };
      const onUp = function (e) {
        if (!self.dragging) return;
        self.dragging = false;
        try { if (self._pointerId != null) hit.releasePointerCapture(self._pointerId); } catch (err) {}
        self._pointerId = null;
        self._setChartInteract(true);
        self._haptic("select");
      };
      hit.addEventListener("pointerdown", onDown);
      hit.addEventListener("pointermove", onMove);
      hit.addEventListener("pointerup", onUp);
      hit.addEventListener("pointercancel", onUp);

      this._els = { root, oldLine, oldLbl, hit, line, grip, tag, bar, msg, btnBe, btnHalf, btnApply, btnType, btnCancel };
    }

    _setChartInteract(enabled) {
      if (!this.chart || typeof this.chart.applyOptions !== "function") return;
      try {
        this.chart.applyOptions({
          handleScroll: enabled ? { mouseWheel: true, pressedMouseMove: true, horzTouchDrag: true, vertTouchDrag: true } : false,
          handleScale: enabled ? { axisPressedMouseMove: true, mouseWheel: true, pinch: true } : false,
        });
      } catch (e) {}
    }

    _updateFromClientY(clientY) {
      if (!this.container || !this.series || typeof this.series.coordinateToPrice !== "function") return;
      const rect = this.container.getBoundingClientRect();
      const y = Math.max(8, Math.min(rect.height - 8, clientY - rect.top));
      const px = this.series.coordinateToPrice(y);
      if (isFiniteNum(px) && px > 0) {
        this.targetPx = Math.round(px * 100) / 100;
        this._render();
      }
    }

    _snapPreset(preset) {
      if (!this.meta) return;
      const res = IziMoveSlMath.computePreset(preset, this.meta);
      if (!res.ok) {
        this._setError(res.error);
        return;
      }
      this.targetPx = Math.round(res.price * 100) / 100;
      this._haptic("select");
      this._render();
    }

    _setError(text) {
      if (!this._els) return;
      this._els.msg.textContent = text;
      this._els.msg.classList.add("err");
    }

    _render() {
      if (!this.active || !this._els || !this.series || !this.container) return;
      const meta = this.meta;
      if (!meta) { this.close(); return; }

      const rect = this.container.getBoundingClientRect();
      const h = rect.height || 300;
      const els = this._els;

      // 1. Old SL ghost line
      const curSl = Number(meta.curSl || 0);
      if (isFiniteNum(curSl) && curSl > 0) {
        const yOld = this.series.priceToCoordinate(curSl);
        if (yOld != null && yOld >= 4 && yOld <= h - 4) {
          els.oldLine.style.display = "block";
          els.oldLine.style.top = yOld.toFixed(1) + "px";
          els.oldLbl.textContent = "OLD SL " + curSl.toFixed(2);
        } else {
          els.oldLine.style.display = "none";
        }
      } else {
        els.oldLine.style.display = "none";
      }

      // 2. Draggable New SL line position (clamped to chart viewport so handle stays grabbable)
      let yNew = this.series.priceToCoordinate(this.targetPx);
      let offEdge = false;
      if (yNew == null || !isFiniteNum(yNew)) {
        yNew = h * 0.5;
        offEdge = true;
      } else if (yNew < 44) {
        yNew = 44;
        offEdge = true;
      } else if (yNew > h - 24) {
        yNew = h - 24;
        offEdge = true;
      }
      els.hit.style.top = yNew.toFixed(1) + "px";

      // 3. Validity + estimated USD P/L readout
      const val = IziMoveSlMath.validatePrice(this.targetPx, meta);
      const est = IziMoveSlMath.estimatePnl(this.targetPx, meta);
      const estStr = (est != null && isFiniteNum(est))
        ? ((est >= 0 ? "+$" : "-$") + Math.abs(est).toFixed(2))
        : "";

      els.hit.classList.remove("is-profit", "is-risk", "is-invalid");
      if (!val.ok) {
        els.hit.classList.add("is-invalid");
        els.grip.textContent = "⚠ INVALID";
        els.tag.textContent = "SL " + this.targetPx.toFixed(2);
        els.msg.textContent = val.error;
        els.msg.classList.add("err");
      } else {
        const tol = String(meta.sym || "").toUpperCase().indexOf("BTC") >= 0 ? 5 : 0.15;
        const isBe = Math.abs(this.targetPx - Number(meta.avgEntry || 0)) <= tol;
        if (est != null && est > 0.05) {
          els.hit.classList.add("is-profit");
        } else if (!isBe && est != null && est < -0.05) {
          els.hit.classList.add("is-risk");
        }
        els.grip.textContent = offEdge ? "⇅ DRAG SL" : (isBe ? "⇅ BE SL" : "⇅ DRAG SL");
        els.tag.textContent = "NEW SL " + this.targetPx.toFixed(2) + (estStr ? " · " + estStr : "");
        els.msg.classList.remove("err");
        els.msg.textContent = this.submitting
          ? "Sending…"
          : (this.compact ? (meta.dir + " · Drag or tap") : (meta.sym + " " + meta.dir + " · Drag line or tap chart"));
      }

      // Enable/disable +50% button based on profit
      const halfRes = IziMoveSlMath.computePreset("half", meta);
      els.btnHalf.disabled = this.submitting || !halfRes.ok;
      els.btnBe.disabled = this.submitting || !IziMoveSlMath.validatePrice(Number(meta.avgEntry || 0), meta).ok;
      els.btnApply.disabled = this.submitting || !val.ok;
    }

    async _apply() {
      if (!this.active || this.submitting || !this.meta) return;
      const val = IziMoveSlMath.validatePrice(this.targetPx, this.meta);
      if (!val.ok) {
        this._setError(val.error);
        return;
      }
      if (typeof this.opts.onApply !== "function") return;
      this.submitting = true;
      this._haptic("medium");
      this._render();
      try {
        const res = await this.opts.onApply(this.targetPx, this.meta);
        if (res && res.ok === false) {
          this.submitting = false;
          this._render();
          this._setError(res.error || "Move SL failed");
          return;
        }
        this.close();
      } catch (err) {
        this.submitting = false;
        this._render();
        this._setError("Network error");
      }
    }

    open(meta) {
      if (!meta || !this.container || !this.chart || !this.series) return false;
      this.meta = Object.assign({}, meta);
      this.targetPx = Math.round(IziMoveSlMath.initialPrice(this.meta) * 100) / 100;
      this.submitting = false;
      this.active = true;
      this._buildDom();
      this._els.root.style.display = "block";

      const self = this;
      if (!this._clickHandler && typeof this.chart.subscribeClick === "function") {
        this._clickHandler = function (param) {
          if (!self.active || self.dragging || self.submitting) return;
          if (!param || !param.point || !isFiniteNum(param.point.y)) return;
          const px = self.series.coordinateToPrice(param.point.y);
          if (isFiniteNum(px) && px > 0) {
            self.targetPx = Math.round(px * 100) / 100;
            self._haptic("select");
            self._render();
          }
        };
        try { this.chart.subscribeClick(this._clickHandler); } catch (e) {}
      }
      if (!this._rangeHandler && this.chart.timeScale) {
        this._rangeHandler = function () {
          if (self.active) requestAnimationFrame(function () { self._render(); });
        };
        try { this.chart.timeScale().subscribeVisibleLogicalRangeChange(this._rangeHandler); } catch (e) {}
      }
      if (!this._keyHandler) {
        this._keyHandler = function (e) {
          if (!self.active) return;
          if (e.key === "Escape") { e.preventDefault(); self.close(); }
          else if (e.key === "Enter") { e.preventDefault(); self._apply(); }
        };
        window.addEventListener("keydown", this._keyHandler);
      }
      if (!this._resizeHandler) {
        this._resizeHandler = function () {
          if (self.active) requestAnimationFrame(function () { self._render(); });
        };
        window.addEventListener("resize", this._resizeHandler);
      }

      this._render();
      if (typeof this.opts.onStateChange === "function") this.opts.onStateChange(true);
      return true;
    }

    syncMeta(meta) {
      if (!this.active) return;
      if (!meta || (this.meta && meta.sym !== this.meta.sym)) {
        this.close();
        return;
      }
      this.meta = Object.assign({}, meta);
      if (!this.dragging) this._render();
    }

    close() {
      if (!this.active && !this._els) return;
      this.active = false;
      this.dragging = false;
      this.submitting = false;
      this._pointerId = null;
      this._setChartInteract(true);
      if (this._els && this._els.root) {
        this._els.root.style.display = "none";
      }
      if (this._clickHandler && this.chart && typeof this.chart.unsubscribeClick === "function") {
        try { this.chart.unsubscribeClick(this._clickHandler); } catch (e) {}
      }
      this._clickHandler = null;
      if (this._rangeHandler && this.chart && this.chart.timeScale) {
        try { this.chart.timeScale().unsubscribeVisibleLogicalRangeChange(this._rangeHandler); } catch (e) {}
      }
      this._rangeHandler = null;
      if (this._keyHandler) {
        window.removeEventListener("keydown", this._keyHandler);
        this._keyHandler = null;
      }
      if (this._resizeHandler) {
        window.removeEventListener("resize", this._resizeHandler);
        this._resizeHandler = null;
      }
      if (typeof this.opts.onStateChange === "function") this.opts.onStateChange(false);
    }
  }

  var DEFAULT_TAILSCALE_HOST = "iziwave-vps.tail2698ec.ts.net";

  function resolveSystemHost(opts) {
    if (opts && opts.host) return String(opts.host).trim();
    try {
      var h = (typeof window !== "undefined" && window.location && window.location.hostname) || "";
      if (/\.ts\.net$/i.test(h)) return h;
    } catch (e) {}
    return DEFAULT_TAILSCALE_HOST;
  }

  function getSystemLinks(opts) {
    var host = resolveSystemHost(opts);
    var webBase = "https://" + host + ":9443";
    var miniBase = "https://" + host;
    var vncUrl = "https://" + host + ":8443/vnc.html";
    return [
      {
        id: "surfaces",
        title: "Trading Surfaces",
        items: [
          {
            id: "mt5_novnc",
            icon: "🖥️",
            label: "MT5 Terminal (noVNC)",
            url: vncUrl,
            badge: "Tailnet",
            desc: "Remote MetaTrader 5 desktop in browser (:6080)"
          },
          {
            id: "webapp",
            icon: "⚡",
            label: "Webapp Dashboard",
            url: webBase + "/",
            badge: "Tailnet",
            desc: "Full desktop trading cockpit & chart (:9000)"
          },
          {
            id: "miniapp",
            icon: "📱",
            label: "Telegram Mini-App",
            url: miniBase + "/",
            badge: "Public",
            desc: "Mobile live chart & execution cockpit (:9101)"
          }
        ]
      },
      {
        id: "config",
        title: "Pipeline, Reports & Settings",
        items: [
          {
            id: "pipeline",
            icon: "🧩",
            label: "Pipeline & Regimes",
            url: webBase + "/pipeline",
            badge: "Tailnet",
            desc: "Stages 1–8 toggles, presets & regimes JSON"
          },
          {
            id: "reports",
            icon: "📊",
            label: "Reports & Scorecard",
            url: webBase + "/reports",
            badge: "Tailnet",
            desc: "Today / Week / Month P/L & Fib breakdown"
          },
          {
            id: "onboarding",
            icon: "⚙️",
            label: "Settings & Onboarding",
            url: webBase + "/onboarding",
            badge: "Tailnet",
            desc: "Risk %, lanes, Telegram & profile settings"
          },
          {
            id: "vocabs",
            icon: "📖",
            label: "Trading Vocabs",
            url: webBase + "/vocabs",
            badge: "Tailnet",
            desc: "Gold & BTC glossary and system guardrails"
          }
        ]
      },
      {
        id: "tools",
        title: "Guides & Health Endpoints",
        items: [
          {
            id: "fib_guide",
            icon: "📐",
            label: "Fib Engine Guide",
            url: webBase + "/static/fib_guide.html",
            badge: "Tailnet",
            desc: "Fibonacci retracements, extensions & sizing"
          },
          {
            id: "ht_compare",
            icon: "〰️",
            label: "HalfTrend Compare Lab",
            url: webBase + "/static/ht_compare.html",
            badge: "Tailnet",
            desc: "Original vs Weighted HalfTrend comparison"
          },
          {
            id: "health_main",
            icon: "💚",
            label: "Main Service Health",
            url: webBase + "/health",
            badge: "API",
            desc: "FastAPI cockpit & EA bridge health check"
          },
          {
            id: "health_mini",
            icon: "📡",
            label: "Mini-App Health",
            url: miniBase + "/healthz",
            badge: "API",
            desc: "Live feed & WebSocket health check"
          }
        ]
      }
    ];
  }

  function formatSystemLinksText(groups) {
    var list = groups || getSystemLinks();
    var lines = ["iziWave System Links"];
    for (var i = 0; i < list.length; i++) {
      lines.push("");
      lines.push("[" + list[i].title + "]");
      var items = list[i].items || [];
      for (var j = 0; j < items.length; j++) {
        lines.push(items[j].label + ": " + items[j].url);
      }
    }
    return lines.join("\n");
  }

  function fallbackCopyText(text) {
    try {
      var ta = document.createElement("textarea");
      ta.value = text;
      ta.setAttribute("readonly", "");
      ta.style.position = "fixed";
      ta.style.top = "-9999px";
      ta.style.opacity = "0";
      document.body.appendChild(ta);
      ta.focus();
      ta.select();
      var ok = document.execCommand("copy");
      document.body.removeChild(ta);
      return !!ok;
    } catch (e) {
      return false;
    }
  }

  function copyText(text) {
    var val = String(text == null ? "" : text);
    if (typeof navigator !== "undefined" && navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
      return navigator.clipboard.writeText(val).then(
        function () { return true; },
        function () { return fallbackCopyText(val); }
      );
    }
    return Promise.resolve(fallbackCopyText(val));
  }

  function openSystemLink(url) {
    if (!url) return;
    try {
      var tg = window.Telegram && window.Telegram.WebApp;
      if (tg && typeof tg.openLink === "function") {
        tg.openLink(url);
        return;
      }
    } catch (e) {}
    window.open(url, "_blank", "noopener,noreferrer");
  }

  global.IziShared = {
    VolumeProfile: IziVolumeProfile,
    FibOverlay: IziFibOverlay,
    rightMarginLayout: computeRightMarginLayout,
    Viewport: IziChartViewport,
    MoveSlMath: IziMoveSlMath,
    SlDragger: IziSlDragger,
    formatRegimeLabel: formatRegimeLabel,
    formatWallLabel: formatWallLabel,
    selectSixWalls: selectSixWalls,
    estimateAtr: estimateAtr,
    classifyWallStates: classifyWallStates,
    wallStateSignature: wallStateSignature,
    resolveSystemHost: resolveSystemHost,
    getSystemLinks: getSystemLinks,
    formatSystemLinksText: formatSystemLinksText,
    copyText: copyText,
    openSystemLink: openSystemLink,
  };
})(window);
