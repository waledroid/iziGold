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

      let priceScaleW = compact ? 62 : 66;
      try {
        const psW = chart.priceScale("right") && chart.priceScale("right").width();
        if (isFiniteNum(psW) && psW > 20) priceScaleW = psW;
      } catch (e) {}

      const xRight = Math.max(compact ? 70 : 80, w - priceScaleW - 4);
      const histMaxW = compact
        ? Math.min(76, Math.max(36, Math.round(w * 0.11)))
        : Math.min(84, Math.max(42, Math.round(w * 0.085)));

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
      const lblX = xRight - histMaxW - (compact ? 5 : 6);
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
  }

  function formatRegimeLabel(raw) {
    const k = String(raw || "").trim().toLowerCase();
    if (!k) return "";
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
      const xRight = w - (compact ? 42 : 52);

      // Anchor left edge at wave swing start t_a (fallback to last 35% of canvas)
      let xLeft = Math.max(12, xRight - Math.min(w * 0.45, compact ? 170 : 280));
      if (isFiniteNum(Number(fib.t_a)) && Number(fib.t_a) > 0) {
        try {
          let tA = Number(fib.t_a);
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
            xLeft = Math.max(8, Math.min(xRight - 60, cx));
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

      // 2. Helper to draw a Fib ray + right-aligned label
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
        ctx.fillStyle = color;
        const tw = ctx.measureText(label).width;
        const tx = Math.max(xLeft + 4, xRight - tw - 4);
        const ty = Math.max(11, Math.min(h - 4, y - 3));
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

  global.IziShared = {
    VolumeProfile: IziVolumeProfile,
    FibOverlay: IziFibOverlay,
    Viewport: IziChartViewport,
    MoveSlMath: IziMoveSlMath,
    formatRegimeLabel: formatRegimeLabel,
    formatWallLabel: formatWallLabel,
    selectSixWalls: selectSixWalls,
    estimateAtr: estimateAtr,
    classifyWallStates: classifyWallStates,
    wallStateSignature: wallStateSignature,
  };
})(window);
