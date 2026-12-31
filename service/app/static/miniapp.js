(function () {
  "use strict";

  // ---- State variables ----
  var currentSymbol = "XAUUSD";
  var currentTf = "M15";
  var currentLots = 0.03;
  var currentTab = "chart";
  var _histSeq = 0;

  var _vpWanted = false;
  var _srWanted = false;
  var _fibWanted = false;
  var _lastFibLevels = null;
  var _rrWanted = true;
  var _historyMode = "line"; // "line" (Entry->Exit Lines) -> "rr" (R/R Tool Boxes) -> "off"
  var _isWeekend = false;
  var _goldPaused = false;
  var _btcPaused = false;
  var _lastBasketData = null;
  var _lastCandles = [];
  var _lastRawCandles = [];
  var _lastIndByTime = {};
  var _lastSpreadPts = null;
  var _lastVpSnap = null;
  var _lastWaveDir = "NONE";
  var _lastActiveLane = "iziGold15";
  var _lastLivePrice = 0;
  var _lastSrZones = null;
  var _cachedDeals = [];
  var _chartDeals = [];
  var _dealsServerOffsetS = 7200;
  var _hoveredTime = null;
  var _highlightedDealTs = 0;

  var DEFAULT_TFS = ["M5", "M15"];
  var OFFLINE_TIMEOUT_MS = 10000;
  var RECONNECT_STEPS_MS = [1000, 2000, 5000];

  function tg() {
    return (window.Telegram && window.Telegram.WebApp) || null;
  }

  function initHeaders() {
    var t = tg();
    return { "X-Telegram-Init-Data": t ? (t.initData || "") : "" };
  }

  function isNumeric(x) {
    return typeof x === "number" && isFinite(x);
  }

  function fmtMoney(v) {
    if (!isNumeric(v)) return "$0.00";
    return (v >= 0 ? "+$" : "-$") + Math.abs(v).toFixed(2);
  }

  function showToast(text) {
    var el = document.getElementById("toast");
    if (!el) return;
    el.textContent = text;
    el.classList.add("visible");
    clearTimeout(el._t);
    el._t = setTimeout(function () { el.classList.remove("visible"); }, 2000);
  }

  // ---- Chart setup & Overlays ----
  var chartWrap, chartEl, chart, series;
  var bidEl, askEl, spreadEl, dot, offlineBanner;
  var ema9Series, ema21Series, ema55Series, ema200Series, htSeries;
  var activeLines = [];
  var srLines = [];
  var currentChart = null;

  var HT_UP_COLOR = "#1e90ff";
  var HT_DOWN_COLOR = "#ff4500";

  function toLwCandle(c) {
    return { time: c.t, open: c.o, high: c.h, low: c.l, close: c.c };
  }

  function isValidCandle(c) {
    return c && isNumeric(c.t) && isNumeric(c.o) && isNumeric(c.h) && isNumeric(c.l) && isNumeric(c.c);
  }

  function arrAt(arr, i) {
    return (Array.isArray(arr) && i >= 0 && i < arr.length) ? arr[i] : null;
  }

  function setIndicatorSeriesData(body, idxMap, times) {
    var e9 = [], e21 = [], e55 = [], e200 = [], ht = [];
    var indMap = {};
    var lastHtTrend = -1;
    for (var i = 0; i < idxMap.length; i++) {
      var orig = idxMap[i], t = times[i];
      var v9 = arrAt(body.ema9, orig);
      if (isNumeric(v9)) e9.push({ time: t, value: v9 });
      var v21 = arrAt(body.ema21, orig);
      if (isNumeric(v21)) e21.push({ time: t, value: v21 });
      var v55 = arrAt(body.ema55, orig);
      if (isNumeric(v55)) e55.push({ time: t, value: v55 });
      var v200 = arrAt(body.ema200, orig);
      if (isNumeric(v200)) e200.push({ time: t, value: v200 });
      var vRsi = arrAt(body.rsi, orig);
      var vAtr = arrAt(body.atr, orig);
      var htPt = arrAt(body.halftrend, orig);
      if (htPt && isNumeric(htPt.v) && (htPt.trend === 0 || htPt.trend === 1)) {
        ht.push({ time: t, value: htPt.v, color: htPt.trend === 0 ? HT_UP_COLOR : HT_DOWN_COLOR });
        lastHtTrend = htPt.trend;
      } else {
        ht.push({ time: t });
      }
      indMap[t] = {
        e21: isNumeric(v21) ? v21 : null,
        e50: isNumeric(v55) ? v55 : null,
        e200: isNumeric(v200) ? v200 : null,
        rsi: isNumeric(vRsi) ? vRsi : null,
        atr: isNumeric(vAtr) ? vAtr : null,
        htV: (htPt && isNumeric(htPt.v)) ? htPt.v : null,
        htT: (htPt && (htPt.trend === 0 || htPt.trend === 1)) ? htPt.trend : -1
      };
    }
    _lastIndByTime = indMap;
    _lastWaveDir = (lastHtTrend === 0) ? "BUY" : ((lastHtTrend === 1) ? "SELL" : "NONE");
    try { if (ema21Series) ema21Series.setData(e21); } catch (e) {}
    try { if (ema55Series) ema55Series.setData(e55); } catch (e) {}
    try { if (ema200Series) ema200Series.setData(e200); } catch (e) {}
    try { if (htSeries) htSeries.setData(ht); } catch (e) {}
    renderChartTelemetry(_hoveredTime);
  }

  function _pxDec() {
    return (String(currentSymbol || "").toUpperCase().indexOf("BTC") >= 0) ? 1 : 2;
  }

  function _dealSrvTimes(d) {
    var off = isNumeric(_dealsServerOffsetS) ? _dealsServerOffsetS : 7200;
    var oTs = isNumeric(d.open_srv_ts) ? d.open_srv_ts : (isNumeric(d.open_ts) ? (d.open_ts + off) : null);
    var cTs = isNumeric(d.close_srv_ts) ? d.close_srv_ts : (isNumeric(d.close_ts) ? (d.close_ts + off) : null);
    return { open: oTs, close: cTs };
  }

  function _snapToBarTime(srvTs) {
    if (!isNumeric(srvTs) || !_lastCandles.length) return null;
    var first = _lastCandles[0].time;
    var last = _lastCandles[_lastCandles.length - 1].time;
    var barSec = (currentTf === "M5") ? 300 : 900;
    if (srvTs < first - barSec || srvTs > last + barSec * 2) return null;
    // Binary search nearest candle bar open <= srvTs
    var lo = 0, hi = _lastCandles.length - 1, ans = 0;
    while (lo <= hi) {
      var mid = (lo + hi) >> 1;
      if (_lastCandles[mid].time <= srvTs) { ans = mid; lo = mid + 1; }
      else hi = mid - 1;
    }
    return _lastCandles[ans].time;
  }

  function _visibleChartDeals() {
    var sym = String(currentSymbol || "XAUUSD").toUpperCase();
    var src = (_chartDeals && _chartDeals.length) ? _chartDeals : _cachedDeals;
    if (!Array.isArray(src) || !src.length || !_lastCandles.length) return [];
    var firstT = _lastCandles[0].time;
    var lastT = _lastCandles[_lastCandles.length - 1].time;
    var barSec = (currentTf === "M5") ? 300 : 900;
    var out = [];
    for (var i = 0; i < src.length; i++) {
      var d = src[i];
      if (!d || !isNumeric(d.entry) || !isNumeric(d.exit)) continue;
      if (d.symbol && String(d.symbol).toUpperCase() !== sym) continue;
      var ts = _dealSrvTimes(d);
      if (!isNumeric(ts.open) || !isNumeric(ts.close)) continue;
      if (ts.close < firstT - barSec || ts.open > lastT + barSec) continue;
      out.push({ deal: d, openT: ts.open, closeT: ts.close });
    }
    return out;
  }

  function renderChartTelemetry(targetTime) {
    var dealTip = document.getElementById("ctDealTip");
    var l1 = document.getElementById("ctDealL1");
    var l2 = document.getElementById("ctDealL2");
    if (!dealTip || !l1 || !l2) return;
    if (!_lastCandles.length || _historyMode === "off" || !isNumeric(targetTime)) {
      dealTip.style.display = "none";
      return;
    }

    var visDeals = _visibleChartDeals();
    var hit = null;
    var hitOpenT = null;
    var barSec = (currentTf === "M5") ? 300 : 900;
    for (var j = 0; j < visDeals.length; j++) {
      var vd = visDeals[j];
      if (targetTime >= vd.openT - barSec && targetTime <= vd.closeT + barSec) {
        hit = vd.deal;
        hitOpenT = vd.openT;
        break;
      }
    }

    if (!hit) {
      dealTip.style.display = "none";
      return;
    }

    var dec = _pxDec();
    var dDir = String(hit.direction || "").toUpperCase();
    var isBuy = dDir === "BUY";
    var dPl = isNumeric(hit.pl) ? hit.pl : 0;
    var isWin = dPl >= 0;

    // Match R-multiple with the drawn R:R box (real SL or ATR fallback)
    var slPx = (isNumeric(hit.sl) && hit.sl > 0) ? Number(hit.sl) : null;
    if (slPx == null && isNumeric(hit.entry)) {
      var isBtc = String(currentSymbol || "").toUpperCase().indexOf("BTC") >= 0;
      var slMult = isBtc ? 2.0 : 1.75;
      var snapT = _snapToBarTime(hitOpenT);
      var barInd = (snapT != null && _lastIndByTime[snapT]) ? _lastIndByTime[snapT] : {};
      var lastInd = _lastIndByTime[_lastCandles[_lastCandles.length - 1].time] || {};
      var atrRef = (isNumeric(barInd.atr) && barInd.atr > 0)
        ? barInd.atr
        : ((isNumeric(lastInd.atr) && lastInd.atr > 0) ? lastInd.atr : (isBtc ? 350 : 16));
      slPx = isBuy ? (hit.entry - slMult * atrRef) : (hit.entry + slMult * atrRef);
    }
    var rTxt = "";
    if (isNumeric(slPx) && isNumeric(hit.entry) && isNumeric(hit.exit) && Math.abs(hit.entry - slPx) > 0) {
      var rMult = (isBuy ? (hit.exit - hit.entry) : (hit.entry - hit.exit)) / Math.abs(hit.entry - slPx);
      rTxt = " (" + (rMult >= 0 ? "+" : "") + rMult.toFixed(1) + "R)";
    }

    var lotsTxt = (isNumeric(hit.lots) && hit.lots > 0) ? hit.lots.toFixed(2) : "0.03";
    var legTxt = (isNumeric(hit.entries) && hit.entries > 1) ? (" (" + hit.entries + "x)") : "";
    l1.textContent = (isBuy ? "▲ " : "▼ ") + dDir + " " + lotsTxt + legTxt + " · " +
      Number(hit.entry).toFixed(dec) + " → " + Number(hit.exit).toFixed(dec) + " · " +
      fmtMoney(dPl) + rTxt;

    var l2Parts = [];
    if (hit.reason) {
      l2Parts.push(String(hit.reason));
    } else {
      if (hit.strategy_id) l2Parts.push(String(hit.strategy_id));
      if (hit.session) l2Parts.push(String(hit.session));
    }
    var tSpan = "";
    if (hit.open_time && hit.time) {
      tSpan = hit.open_time + " → " + hit.time;
    } else if (hit.time) {
      tSpan = String(hit.time);
    }
    if (hit.day) {
      tSpan = tSpan ? (hit.day + " " + tSpan) : String(hit.day);
    }
    if (tSpan) l2Parts.push(tSpan);
    l2.textContent = l2Parts.join(" · ");

    dealTip.classList.toggle("is-win", isWin);
    dealTip.classList.toggle("is-loss", !isWin);
    dealTip.style.display = "block";
  }

  function renderHistoryMarkers() {
    if (!series || typeof series.setMarkers !== "function") return;
    if (_historyMode === "off" || !_lastCandles.length) {
      try { series.setMarkers([]); } catch (e) {}
      return;
    }
    var vis = _visibleChartDeals();
    var markers = [];
    for (var i = 0; i < vis.length; i++) {
      var d = vis[i].deal;
      var tOpen = _snapToBarTime(vis[i].openT);
      var tClose = _snapToBarTime(vis[i].closeT);
      var isBuy = String(d.direction || "").toUpperCase() === "BUY";
      var pl = isNumeric(d.pl) ? d.pl : 0;
      if (tOpen != null) {
        markers.push({
          time: tOpen,
          position: isBuy ? "belowBar" : "aboveBar",
          color: isBuy ? "#26a69a" : "#ef5350",
          shape: isBuy ? "arrowUp" : "arrowDown",
          text: isBuy ? "B" : "S"
        });
      }
      if (tClose != null && tClose !== tOpen) {
        markers.push({
          time: tClose,
          position: isBuy ? "aboveBar" : "belowBar",
          color: pl >= 0 ? "#10b981" : "#f43f5e",
          shape: "circle",
          text: pl >= 0 ? "✓" : "✕"
        });
      }
    }
    markers.sort(function (a, b) { return a.time - b.time; });
    try { series.setMarkers(markers); } catch (e) {}
  }

  // ---- MT5-Matched Volume Profile (100 closed bars, 28 bins, 70% VA) & Real-Time Energy ----
  function computeVolumeProfile(rawCandles, lookback, bins, vaPct) {
    return window.IziShared
      ? window.IziShared.VolumeProfile.compute(rawCandles, lookback || 100, bins || 28, vaPct || 0.70)
      : null;
  }

  function evalVpEnergy(snap, dir, px) {
    return window.IziShared
      ? window.IziShared.VolumeProfile.evalEnergy(snap, dir, px)
      : "";
  }

  function renderVolumeProfile() {
    if (!window.IziShared) return;
    window.IziShared.VolumeProfile.render(
      document.getElementById("vpCanvas"),
      chart,
      series,
      _lastVpSnap,
      {
        enabled: _vpWanted,
        compact: true,
        waveDir: _lastWaveDir,
        candles: _lastCandles
      }
    );
  }

  function renderFibOverlay() {
    if (!window.IziShared || !window.IziShared.FibOverlay) return;
    window.IziShared.FibOverlay.render(
      document.getElementById("fibCanvas"),
      chart,
      series,
      _lastFibLevels,
      {
        enabled: _fibWanted,
        compact: true,
        vpVisible: _vpWanted,
        candles: _lastCandles
      }
    );
  }

  var _lastLiveHud = { paused: false, wavePhase: "", gateStatus: "", gateBlocked: false, vpEnergy: "", activeRegime: "", windowOpen: true };

  function updateMt5Hud() {
    var hud = document.getElementById("mt5Hud");
    var hudLine = document.getElementById("mt5HudLine") || hud;
    var hudRegime = document.getElementById("mt5HudRegime");
    var stripVp = document.getElementById("vpStripBadge");
    var px = _lastLivePrice;
    if (!px && _lastCandles.length) px = _lastCandles[_lastCandles.length - 1].close;
    var lane = _lastActiveLane || (currentSymbol === "BTCUSD" ? (currentTf === "M5" ? "iziBit5" : "iziBit15") : (currentTf === "M5" ? "iziGold5" : "iziGold15"));

    var dirForVp = _lastWaveDir;
    var openCount = Array.isArray(_livePositions) ? _livePositions.length : 0;
    if (openCount > 0) {
      dirForVp = String(_livePositions[0].direction || _lastWaveDir).toUpperCase();
    }
    var vpE = _lastLiveHud.vpEnergy || evalVpEnergy(_lastVpSnap, dirForVp, px);

    if (stripVp) {
      stripVp.textContent = vpE ? ("VP " + vpE) : "VP —";
      stripVp.className = "vp-badge" + (vpE ? (" " + vpE.toLowerCase()) : "");
    }
    if (!hud) return;

    hud.className = "";
    if (openCount > 0) {
      var totalLots = 0, totalPl = 0;
      var oldest = _livePositions[0];
      for (var i = 0; i < _livePositions.length; i++) {
        var p = _livePositions[i];
        totalLots += Number(p.lots || 0);
        totalPl += Number(p.profit || 0);
      }
      var dir = String(oldest.direction || "BUY").toUpperCase();
      var entry = Number(oldest.entry || oldest.open_price || 0);
      var sl = Number(oldest.sl || 0);
      var slState = "SL";
      if (entry > 0 && sl > 0) {
        var tol = (currentSymbol === "BTCUSD") ? 18 : 0.6;
        if ((dir === "BUY" && sl > entry + tol) || (dir === "SELL" && sl < entry - tol)) slState = "TRAIL";
        else if (Math.abs(sl - entry) <= tol) slState = "BE";
      }
      var rStr = "";
      if (entry > 0 && sl > 0 && px > 0 && Math.abs(entry - sl) > 0) {
        var rVal = ((dir === "BUY") ? (px - entry) : (entry - px)) / Math.abs(entry - sl);
        rStr = "  " + (rVal >= 0 ? "+" : "") + rVal.toFixed(2) + "R";
      }
      var vpSfx = vpE ? ("  VP:" + vpE) : "";
      hudLine.textContent = lane + " · " + dir + " " + totalLots.toFixed(2) + " (" + openCount + ")" + rStr + "  " + fmtMoney(totalPl) + "  [" + slState + "]" + vpSfx;
      hud.classList.add(totalPl >= 0 ? "is-pos" : "is-neg");
    } else if (_lastLiveHud.paused) {
      hudLine.textContent = lane + " · PAUSED";
    } else if (_lastLiveHud.windowOpen === false) {
      hudLine.textContent = lane + " · SLEEP (04-22 srv)";
    } else if (_lastLiveHud.gateBlocked && _lastLiveHud.gateStatus) {
      var dLbl = (_lastWaveDir === "BUY" || _lastWaveDir === "SELL") ? (_lastWaveDir + " ") : "";
      hudLine.textContent = lane + " · " + dLbl + "blocked: " + _lastLiveHud.gateStatus;
    } else if (_lastWaveDir === "BUY" || _lastWaveDir === "SELL") {
      var phSfx = _lastLiveHud.wavePhase ? (" [" + _lastLiveHud.wavePhase + "]") : "";
      hudLine.textContent = lane + " · " + _lastWaveDir + phSfx + (vpE ? (" · VP " + vpE) : "");
      hud.classList.add(_lastWaveDir === "BUY" ? "is-buy" : "is-sell");
    } else {
      hudLine.textContent = lane + " · FLAT — waiting for flip";
    }
    if (hudRegime) {
      var rawReg = String(_lastLiveHud.activeRegime || "");
      var fmtReg = (window.IziShared && window.IziShared.formatRegimeLabel)
        ? window.IziShared.formatRegimeLabel(rawReg)
        : rawReg.replace(/_/g, " ");
      if (fmtReg) {
        hudRegime.textContent = "Regime: " + fmtReg;
        hudRegime.style.display = "block";
      } else {
        hudRegime.textContent = "";
        hudRegime.style.display = "none";
      }
    }
  }

  function clearSrOutlines() {
    srLines.forEach(function (line) {
      try { series.removePriceLine(line); } catch (e) {}
    });
    srLines = [];
  }

  var _lastSrArmedWall = "";
  var _lastMt5SrWalls = null;
  var _lastMt5SrWallsSig = "";
  var _srStateSig = "";
  var _activeSixWalls = [];
  var _activeSrWallStates = [];

  function _srWallsSig(list) {
    if (!Array.isArray(list) || !list.length) return "";
    return list.map(function (z) {
      return (z.label || "") + ":" + (z.tier || "") + ":" + (z.role || "") + ":" +
             Number(z.lo || 0).toFixed(2) + ":" + Number(z.hi || 0).toFixed(2) + ":" +
             (z.touches || 0) + ":" + (z.source || "");
    }).join("|");
  }

  function _applySrPriceLines(classified) {
    clearSrOutlines();
    classified.forEach(function (item) {
      var z = item.zone;
      var edgePrice = item.isRes ? z.lo : z.hi;
      var isProj = (z.source === "projected" || z.touches === 0);
      var touches = isNumeric(Number(z.touches)) ? Number(z.touches) : 1;
      var tag = (isProj ? (item.label + "*") : (item.label + "·" + touches)) + item.badge;
      var lStyle = (item.lineStyle === "dotted")
        ? LightweightCharts.LineStyle.Dotted
        : LightweightCharts.LineStyle.Solid;
      try {
        srLines.push(series.createPriceLine({
          price: edgePrice,
          color: item.color,
          lineWidth: item.lineWidth,
          lineStyle: lStyle,
          axisLabelVisible: true,
          title: tag
        }));
      } catch (e) {}
    });
  }

  function _getLiveAtr(rows) {
    if (Array.isArray(rows) && rows.length) {
      var lastB = rows[rows.length - 1];
      var ind = lastB && _lastIndByTime ? _lastIndByTime[lastB.time] : null;
      if (ind && isNumeric(ind.atr) && ind.atr > 0) return ind.atr;
    }
    return (window.IziShared && window.IziShared.estimateAtr)
      ? window.IziShared.estimateAtr(rows || _lastCandles)
      : 0;
  }

  function refreshSrActiveStates(livePrice) {
    if (!_srWanted || !series || !_activeSixWalls.length) return;
    var rows = _lastCandles || [];
    var px = isNumeric(livePrice) && livePrice > 0
      ? livePrice
      : (rows.length && isNumeric(rows[rows.length - 1].close) ? rows[rows.length - 1].close : null);
    if (!isNumeric(px) || px <= 0) return;
    if (!(window.IziShared && window.IziShared.classifyWallStates)) return;
    var atr = _getLiveAtr(rows);
    var classified = window.IziShared.classifyWallStates(
      _activeSixWalls, px, atr, _lastSrArmedWall, currentChart
    );
    var sig = window.IziShared.wallStateSignature ? window.IziShared.wallStateSignature(classified) : "";
    if (sig === _srStateSig) return;
    _srStateSig = sig;
    _activeSrWallStates = classified;
    _applySrPriceLines(classified);
    try { renderRiskRewardTool(); } catch (e) {}
  }

  function setSrZones(zones, rows, chartSpec) {
    _lastSrZones = zones;
    clearSrOutlines();
    _activeSixWalls = [];
    _activeSrWallStates = [];
    _srStateSig = "";
    if (!_srWanted || !series || !Array.isArray(rows) || !rows.length) {
      try { renderRiskRewardTool(); } catch (e) {}
      return;
    }
    var lo = Infinity, hi = -Infinity;
    for (var i = 0; i < rows.length; i++) {
      if (!rows[i] || !isNumeric(rows[i].low) || !isNumeric(rows[i].high)) continue;
      if (rows[i].low < lo) lo = rows[i].low;
      if (rows[i].high > hi) hi = rows[i].high;
    }
    if (!isFinite(lo) || !isFinite(hi) || hi <= lo) return;
    var curPrice = isNumeric(rows[rows.length - 1].close) ? rows[rows.length - 1].close : (lo + hi) / 2;

    // MT5 is the S/R reference: render MT5's exact drawn walls 1-to-1 when streamed,
    // falling back to Python DB zones only if MT5 hasn't published sr_walls yet.
    var sixWalls = [];
    if (Array.isArray(_lastMt5SrWalls) && _lastMt5SrWalls.length > 0) {
      sixWalls = _lastMt5SrWalls.filter(function (z) {
        return z && (z.role === "support" || z.role === "resistance") && Number(z.hi) > Number(z.lo);
      });
    } else {
      sixWalls = (window.IziShared && window.IziShared.selectSixWalls)
        ? window.IziShared.selectSixWalls(zones, curPrice)
        : [];
    }
    _activeSixWalls = sixWalls;

    var atr = _getLiveAtr(rows);
    var classified = (window.IziShared && window.IziShared.classifyWallStates)
      ? window.IziShared.classifyWallStates(sixWalls, curPrice, atr, _lastSrArmedWall, chartSpec || currentChart)
      : sixWalls.map(function (z) {
          var isRes = z.role === "resistance";
          var tier = String(z.tier || "M15").toUpperCase();
          return {
            zone: z,
            label: (z.label || ((isRes ? "R " : "S ") + tier)),
            tier: tier,
            isRes: isRes,
            state: "idle",
            color: isRes ? "#fff59d" : "#add8e6",
            fillRgba: isRes ? "rgba(255, 245, 157, 0.20)" : "rgba(173, 216, 230, 0.20)",
            lineWidth: (tier === "H4") ? 2 : 1,
            lineStyle: (tier === "M15") ? "dotted" : "solid",
            badge: ""
          };
        });
    _activeSrWallStates = classified;
    _srStateSig = (window.IziShared && window.IziShared.wallStateSignature)
      ? window.IziShared.wallStateSignature(classified)
      : "";
    _applySrPriceLines(classified);
    try { renderRiskRewardTool(); } catch (e) {}
  }

  function _drawActiveSrZones(ctx, w, h) {
    // Stick to clean price lines on Mini-App (no shaded S/R boxes).
    return;
  }

  function clearLines() {
    activeLines.forEach(function (line) {
      try { series.removePriceLine(line); } catch (e) {}
    });
    activeLines = [];
  }

  function addLine(price, opts) {
    if (!series) return;
    activeLines.push(series.createPriceLine(Object.assign({ price: price }, opts)));
  }

  // ---- Historical Trade History (R/R Tool & Line Modes) + Live Risk / Reward Overlay ----
  function _drawPill(ctx, x, y, text, borderCol, textCol, bgCol) {
    ctx.font = '700 9.5px "JetBrains Mono", -apple-system, BlinkMacSystemFont, monospace';
    var tw = ctx.measureText(text).width;
    var bw = tw + 10;
    var bh = 15;
    var bx = x - bw / 2;
    var by = y - bh / 2;
    ctx.fillStyle = bgCol || "rgba(11, 15, 25, 0.92)";
    ctx.strokeStyle = borderCol;
    ctx.lineWidth = 1;
    ctx.beginPath();
    if (ctx.roundRect) ctx.roundRect(bx, by, bw, bh, 4);
    else ctx.rect(bx, by, bw, bh);
    ctx.fill();
    ctx.stroke();
    ctx.fillStyle = textCol || "#f8fafc";
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    ctx.fillText(text, bx + bw / 2, by + bh / 2);
  }

  function _drawHistoricalDeals(ctx, w, h) {
    if (_historyMode === "off" || !series || !chart || !_lastCandles.length) return;
    var vis = _visibleChartDeals();
    if (!vis.length) return;

    var tsApi = chart.timeScale();
    var isBtc = String(currentSymbol || "").toUpperCase().indexOf("BTC") >= 0;
    var slMult = isBtc ? 2.0 : 1.75;
    var lastBar = _lastCandles[_lastCandles.length - 1];
    var lastInd = _lastIndByTime[lastBar.time] || {};
    var fallbackAtr = isNumeric(lastInd.atr) && lastInd.atr > 0 ? lastInd.atr : (isBtc ? 350 : 16);

    for (var i = 0; i < vis.length; i++) {
      var d = vis[i].deal;
      var tOpen = _snapToBarTime(vis[i].openT);
      var tClose = _snapToBarTime(vis[i].closeT);
      if (tOpen == null && tClose == null) continue;
      if (tOpen == null) tOpen = _lastCandles[0].time;
      if (tClose == null) tClose = _lastCandles[_lastCandles.length - 1].time;

      var x1 = tsApi.timeToCoordinate(tOpen);
      var x2 = tsApi.timeToCoordinate(tClose);
      if (x1 == null && x2 == null) continue;
      if (x1 == null) x1 = 4;
      if (x2 == null) x2 = w - 62;
      if (x2 < 0 || x1 > w - 50) continue;

      var entry = Number(d.entry);
      var exitPx = Number(d.exit);
      var yEntry = series.priceToCoordinate(entry);
      var yExit = series.priceToCoordinate(exitPx);
      if (yEntry == null || yExit == null) continue;

      var isBuy = String(d.direction || "BUY").toUpperCase() === "BUY";
      var pl = isNumeric(d.pl) ? d.pl : 0;
      var isWin = pl >= 0;
      var isHi = (_highlightedDealTs > 0 && d.open_ts === _highlightedDealTs);

      // Determine SL for R:R box: real recorded SL from DB, or strategy ATR fallback
      var barInd = _lastIndByTime[tOpen] || {};
      var atrAtOpen = (isNumeric(barInd.atr) && barInd.atr > 0) ? barInd.atr : fallbackAtr;
      var slPx = (isNumeric(d.sl) && d.sl > 0)
        ? Number(d.sl)
        : (isBuy ? (entry - slMult * atrAtOpen) : (entry + slMult * atrAtOpen));
      var ySl = series.priceToCoordinate(slPx);

      var rDist = Math.abs(entry - slPx);
      var rMult = (rDist > 0) ? ((isBuy ? (exitPx - entry) : (entry - exitPx)) / rDist) : null;
      var spanW = Math.max(18, x2 - x1);
      var xRight = Math.min(w - 58, x1 + spanW);
      var xLeft = Math.max(2, x1);
      var boxW = Math.max(14, xRight - xLeft);

      if (_historyMode === "rr") {
        // 1. Risk Box (entry -> SL, red shaded)
        if (ySl != null) {
          var topR = Math.min(yEntry, ySl);
          var hR = Math.max(2, Math.abs(ySl - yEntry));
          ctx.fillStyle = isHi ? "rgba(244, 63, 94, 0.24)" : "rgba(244, 63, 94, 0.13)";
          ctx.fillRect(xLeft, topR, boxW, hR);
          ctx.strokeStyle = isHi ? "rgba(244, 63, 94, 0.95)" : "rgba(244, 63, 94, 0.55)";
          ctx.lineWidth = isHi ? 1.8 : 1;
          ctx.beginPath();
          ctx.moveTo(xLeft, ySl); ctx.lineTo(xLeft + boxW, ySl);
          ctx.stroke();
        }

        // 2. Outcome / Reward Box (entry -> exit, green if profit, crimson if loss)
        var topP = Math.min(yEntry, yExit);
        var hP = Math.max(2, Math.abs(yExit - yEntry));
        ctx.fillStyle = isWin
          ? (isHi ? "rgba(16, 185, 129, 0.30)" : "rgba(16, 185, 129, 0.20)")
          : (isHi ? "rgba(239, 68, 68, 0.30)" : "rgba(239, 68, 68, 0.20)");
        ctx.fillRect(xLeft, topP, boxW, hP);
        ctx.strokeStyle = isWin ? "rgba(16, 185, 129, 0.9)" : "rgba(244, 63, 94, 0.9)";
        ctx.lineWidth = isHi ? 2 : 1.25;
        ctx.beginPath();
        ctx.moveTo(xLeft, yExit); ctx.lineTo(xLeft + boxW, yExit);
        ctx.stroke();

        // Highlight outline if clicked from Trades tab
        if (isHi) {
          var hiTop = ySl != null ? Math.min(topP, Math.min(yEntry, ySl)) : topP;
          var hiBot = ySl != null ? Math.max(topP + hP, Math.max(yEntry, ySl)) : (topP + hP);
          ctx.strokeStyle = "#facc15";
          ctx.lineWidth = 1.6;
          ctx.strokeRect(xLeft - 1, hiTop - 1, boxW + 2, Math.max(4, hiBot - hiTop) + 2);
        }

        // 3. Entry horizontal dashed line
        ctx.strokeStyle = "rgba(226, 232, 240, 0.65)";
        ctx.lineWidth = 1;
        if (ctx.setLineDash) ctx.setLineDash([3, 3]);
        ctx.beginPath();
        ctx.moveTo(xLeft, yEntry); ctx.lineTo(xLeft + boxW, yEntry);
        ctx.stroke();
        if (ctx.setLineDash) ctx.setLineDash([]);

        // 4. Subtle diagonal entry -> exit connector
        ctx.strokeStyle = isWin ? "rgba(52, 211, 153, 0.78)" : "rgba(251, 113, 133, 0.78)";
        ctx.lineWidth = 1.4;
        if (ctx.setLineDash) ctx.setLineDash([4, 3]);
        ctx.beginPath();
        ctx.moveTo(xLeft, yEntry); ctx.lineTo(xLeft + boxW, yExit);
        ctx.stroke();
        if (ctx.setLineDash) ctx.setLineDash([]);
      } else {
        // "line" mode: Crisp Entry -> Exit trajectory line + SL reference tick
        if (ySl != null) {
          ctx.strokeStyle = "rgba(244, 63, 94, 0.55)";
          ctx.lineWidth = 1;
          if (ctx.setLineDash) ctx.setLineDash([2, 2]);
          ctx.beginPath();
          ctx.moveTo(xLeft, yEntry); ctx.lineTo(xLeft, ySl);
          ctx.moveTo(xLeft - 5, ySl); ctx.lineTo(xLeft + 5, ySl);
          ctx.stroke();
          if (ctx.setLineDash) ctx.setLineDash([]);
        }
        ctx.strokeStyle = isWin ? "#10b981" : "#f43f5e";
        ctx.lineWidth = isHi ? 3.2 : 2.2;
        ctx.beginPath();
        ctx.moveTo(xLeft, yEntry); ctx.lineTo(xLeft + boxW, yExit);
        ctx.stroke();
      }

      // Entry circle & Exit diamond pins
      ctx.fillStyle = isBuy ? "#26a69a" : "#ef5350";
      ctx.beginPath();
      ctx.arc(xLeft, yEntry, isHi ? 4 : 3, 0, Math.PI * 2);
      ctx.fill();

      var exX = xLeft + boxW;
      ctx.fillStyle = isWin ? "#10b981" : "#f43f5e";
      ctx.beginPath();
      ctx.moveTo(exX, yExit - 4);
      ctx.lineTo(exX + 4, yExit);
      ctx.lineTo(exX, yExit + 4);
      ctx.lineTo(exX - 4, yExit);
      ctx.closePath();
      ctx.fill();

      // Compact P/L + R badge (when box is wide enough or highlighted)
      if (boxW >= 20 || isHi) {
        var rLbl = (rMult != null && boxW >= 54) ? (" " + (rMult >= 0 ? "+" : "") + rMult.toFixed(1) + "R") : "";
        var plShort = (pl >= 0 ? "+$" : "-$") + Math.abs(pl).toFixed(boxW >= 42 ? 2 : 0);
        var pillX = Math.max(30, Math.min(w - 86, xLeft + boxW / 2));
        var pillY = Math.max(44, Math.min(h - 24, (yExit < yEntry ? yExit - 11 : yExit + 11)));
        _drawPill(
          ctx, pillX, pillY,
          plShort + rLbl,
          isHi ? "#facc15" : (isWin ? "rgba(16, 185, 129, 0.85)" : "rgba(244, 63, 94, 0.85)"),
          isWin ? "#34d399" : "#fb7185"
        );
      }
    }
  }

  function renderRiskRewardTool(basket) {
    if (basket !== undefined) _lastBasketData = basket;
    var canvas = document.getElementById("rrCanvas");
    if (!canvas) return;
    var ctx = canvas.getContext("2d");
    var dpr = window.devicePixelRatio || 1;
    var rect = canvas.getBoundingClientRect();

    canvas.width = rect.width * dpr;
    canvas.height = rect.height * dpr;
    ctx.scale(dpr, dpr);
    ctx.clearRect(0, 0, rect.width, rect.height);

    if (!series || !chart) return;

    var w = rect.width;
    var h = rect.height;

    // 0. Always paint active/triggered S/R wall zone highlights even if R/R boxes are off
    _drawActiveSrZones(ctx, w, h);

    if (!_rrWanted || _historyMode === "off") return;

    // 1. Always render historical deals first (R/R Tool or Line mode)
    _drawHistoricalDeals(ctx, w, h);

    // 2. Render live open position R/R box on top (only when there is an active trade)
    var bk = _lastBasketData;
    if (!bk) return;

    var entry = Number(bk.entry);
    var sl = Number(bk.sl);
    var tp = Number(bk.tp);
    var isBuy = (bk.direction || "BUY").toUpperCase() === "BUY";

    if (!isNumeric(entry) || entry <= 0 || !isNumeric(sl) || sl <= 0) return;

    var yEntry = series.priceToCoordinate(entry);
    var ySl = series.priceToCoordinate(sl);
    var yTp = (isNumeric(tp) && tp > 0) ? series.priceToCoordinate(tp) : null;

    if (yEntry == null || ySl == null) return;
    if (!_lastCandles || !_lastCandles.length) return;

    var candles = _lastCandles;
    var lastCandle = candles[candles.length - 1];
    var defaultX = chart.timeScale().timeToCoordinate(lastCandle.time);
    var openStart = null;
    if (bk.open_time && isNumeric(bk.open_time)) {
      var off = isNumeric(_dealsServerOffsetS) ? _dealsServerOffsetS : 7200;
      var snappedOpen = _snapToBarTime(Number(bk.open_time) + off);
      if (snappedOpen != null) openStart = chart.timeScale().timeToCoordinate(snappedOpen);
    }
    var xStart = (openStart != null) ? Math.max(4, openStart) : ((defaultX != null) ? Math.max(0, defaultX - 110) : w * 0.65);
    var xEnd = (defaultX != null) ? Math.min(w - 58, defaultX + 18) : w - 58;
    if (xEnd <= xStart + 24) xEnd = Math.min(w - 58, xStart + 44);

    var boxW = xEnd - xStart;
    var rDist = Math.abs(entry - sl);
    var bSymStr = (currentSymbol || "XAUUSD").toUpperCase();
    var isBtc = bSymStr.indexOf("BTC") >= 0;
    var slMult = isBtc ? 2.0 : 1.75;
    var lastInd = _lastIndByTime[lastCandle.time] || {};
    var atrVal = (bk && bk.atr && Number(bk.atr) > 0) ? Number(bk.atr)
               : ((isNumeric(lastInd.atr) && lastInd.atr > 0) ? lastInd.atr : (rDist > 0 ? rDist / slMult : 0));

    // Tapered Banker Milestones:
    // A1 = +0.75 ATR (Add #1), A2 = +1.25 ATR (Add #2), TP = +1.75 ATR (Banker Harvest)
    var calcA1 = atrVal > 0 ? (isBuy ? (entry + 0.75 * atrVal) : (entry - 0.75 * atrVal)) : null;
    var calcA2 = atrVal > 0 ? (isBuy ? (entry + 1.25 * atrVal) : (entry - 1.25 * atrVal)) : null;
    var calcTp = (tp > 0) ? tp : (atrVal > 0 ? (isBuy ? (entry + 1.75 * atrVal) : (entry - 1.75 * atrVal)) : null);

    var targetDist = calcTp != null ? Math.abs(calcTp - entry) : rDist;
    var rrRatio = (rDist > 0) ? (targetDist / rDist).toFixed(2) : "1.00";
    var effectiveYTp = (yTp != null) ? yTp : (calcTp != null ? series.priceToCoordinate(calcTp) : null);
    var yA1 = calcA1 != null ? series.priceToCoordinate(calcA1) : null;
    var yA2 = calcA2 != null ? series.priceToCoordinate(calcA2) : null;

    if (effectiveYTp == null) return;

    // 1. Target / Profit Box (Green shaded rectangle up to +1.75 ATR Banker TP)
    var topG = Math.min(yEntry, effectiveYTp);
    var botG = Math.max(yEntry, effectiveYTp);
    var hG = Math.max(1, botG - topG);

    ctx.fillStyle = "rgba(16, 185, 129, 0.18)";
    ctx.fillRect(xStart, topG, boxW, hG);
    ctx.strokeStyle = "rgba(16, 185, 129, 0.90)";
    ctx.lineWidth = 1.5;
    ctx.beginPath();
    ctx.moveTo(xStart, effectiveYTp); ctx.lineTo(xEnd, effectiveYTp);
    ctx.stroke();

    // 2. Dashed Yellow (+0.75 ATR Add #1) & Cyan (+1.25 ATR Add #2) lines
    if (yA1 != null) {
      ctx.strokeStyle = "#facc15";
      ctx.lineWidth = 1.2;
      if (ctx.setLineDash) ctx.setLineDash([4, 4]);
      ctx.beginPath();
      ctx.moveTo(xStart, yA1); ctx.lineTo(xEnd, yA1);
      ctx.stroke();
      if (ctx.setLineDash) ctx.setLineDash([]);
    }
    if (yA2 != null) {
      ctx.strokeStyle = "#38bdf8";
      ctx.lineWidth = 1.2;
      if (ctx.setLineDash) ctx.setLineDash([4, 4]);
      ctx.beginPath();
      ctx.moveTo(xStart, yA2); ctx.lineTo(xEnd, yA2);
      ctx.stroke();
      if (ctx.setLineDash) ctx.setLineDash([]);
    }

    // 3. Risk / Stop Box (Red shaded rectangle)
    var topR = Math.min(yEntry, ySl);
    var botR = Math.max(yEntry, ySl);
    var hR = Math.max(1, botR - topR);

    ctx.fillStyle = "rgba(244, 63, 94, 0.18)";
    ctx.fillRect(xStart, topR, boxW, hR);
    ctx.strokeStyle = "rgba(244, 63, 94, 0.90)";
    ctx.lineWidth = 1.5;
    ctx.beginPath();
    ctx.moveTo(xStart, ySl); ctx.lineTo(xEnd, ySl);
    ctx.stroke();

    // 4. Central Entry Line
    ctx.strokeStyle = "rgba(241, 245, 249, 0.85)";
    ctx.lineWidth = 1.5;
    if (ctx.setLineDash) ctx.setLineDash([4, 3]);
    ctx.beginPath();
    ctx.moveTo(xStart, yEntry); ctx.lineTo(xEnd, yEntry);
    ctx.stroke();
    if (ctx.setLineDash) ctx.setLineDash([]);

    // 5. Center Pill Badge
    var badgeText = "LIVE R/R " + rrRatio;
    _drawPill(ctx, xStart + boxW / 2, yEntry, badgeText, "rgba(255, 255, 255, 0.25)", "#f8fafc", "rgba(15, 23, 42, 0.92)");

    // 6. In-box Milestone labels (A1 +0.75, A2 +1.25, TP +1.75, SL)
    if (boxW >= 40) {
      ctx.font = '600 9.5px "JetBrains Mono", monospace';
      ctx.textAlign = "left";
      if (hG >= 12) {
        ctx.fillStyle = "#10b981";
        ctx.fillText("TP 1.75", xStart + 5, isBuy ? (effectiveYTp + 10) : (effectiveYTp - 4));
        if (yA2 != null) {
          ctx.fillStyle = "#38bdf8";
          ctx.fillText("A2 1.25", xStart + 5, isBuy ? (yA2 + 10) : (yA2 - 4));
        }
        if (yA1 != null) {
          ctx.fillStyle = "#facc15";
          ctx.fillText("A1 0.75", xStart + 5, isBuy ? (yA1 + 10) : (yA1 - 4));
        }
      }
      if (hR >= 12) {
        ctx.fillStyle = "#f43f5e";
        ctx.fillText("SL", xStart + 5, isBuy ? (ySl - 4) : (ySl + 10));
      }
    }
  }

  // ---- Active Positions Rendering ----
  function renderPositions(positions) {
    clearLines();
    var valid = Array.isArray(positions) ? positions.filter(function (p) {
      return p && isNumeric(p.entry || p.open_price) && isNumeric(p.lots);
    }) : [];
    _livePositions = valid;

    var posListEl = document.getElementById("posList");
    var closeAllBtn = document.getElementById("closeAllBtn");
    var titleEl = document.getElementById("posSectionTitle");
    if (titleEl) titleEl.textContent = "POSITIONS";

    valid.forEach(function (p) {
      var entry = p.entry || p.open_price;
      addLine(entry, {
        color: "#9aa5b8", lineWidth: 1,
        lineStyle: LightweightCharts.LineStyle.Dashed,
        axisLabelVisible: true, title: "E " + p.lots.toFixed(2)
      });
      if (isNumeric(p.sl) && p.sl > 0) {
        addLine(p.sl, {
          color: "#ef5350", lineWidth: 1,
          lineStyle: LightweightCharts.LineStyle.Solid,
          axisLabelVisible: true, title: "SL"
        });
      }
      if (isNumeric(p.tp) && p.tp > 0) {
        addLine(p.tp, {
          color: "#26a69a", lineWidth: 1,
          lineStyle: LightweightCharts.LineStyle.Solid,
          axisLabelVisible: true, title: "TP"
        });
      }
    });

    var posSection = document.getElementById("posSection");
    var tabOpenBadge = document.getElementById("tabOpenBadge");
    var moveSlBtn = document.getElementById("moveSlBtn");
    var flatBtn = document.getElementById("btnFlat");
    if (posSection) posSection.classList.toggle("is-flat", valid.length === 0);
    if (moveSlBtn) moveSlBtn.disabled = (valid.length === 0);
    if (flatBtn) flatBtn.disabled = (valid.length === 0);
    if (_slDragger && _slDragger.isActive()) _slDragger.syncMeta(_activeBasketMeta());
    if (tabOpenBadge) {
      tabOpenBadge.textContent = valid.length;
      tabOpenBadge.classList.toggle("has-open", valid.length > 0);
    }
    if (valid.length === 0) {
      if (closeAllBtn) closeAllBtn.style.display = "none";
      if (posListEl) {
        posListEl.innerHTML = '<div class="flat-state">FLAT</div>';
      }
      _lastBasketData = null;
      renderRiskRewardTool();
      updateMt5Hud();
      resizeChart();
      return;
    }

    if (closeAllBtn) closeAllBtn.style.display = "block";
    if (posListEl) {
      posListEl.innerHTML = "";
      valid.forEach(function (p) {
        var card = document.createElement("div");
        card.className = "pos-card";
        var pDir = (p.direction || "").toString().toUpperCase();
        var pDirCls = pDir === "BUY" ? "buy" : "sell";
        var pl = isNumeric(p.profit) ? p.profit : 0;
        var pPlCls = pl >= 0 ? "profit-pos" : "profit-neg";
        var tkt = p.ticket || 0;
        var entry = isNumeric(p.entry) ? p.entry : (p.open_price || 0);

        card.innerHTML =
          '<div class="pos-top">' +
            '<div class="pos-dir-pill ' + pDirCls + '">' + (pDir === "BUY" ? "▲ BUY" : "▼ SELL") + ' ' + p.lots.toFixed(2) + '</div>' +
            '<div class="pos-details"><span>@ ' + entry.toFixed(2) + '</span></div>' +
          '</div>' +
          '<div style="display:flex;align-items:center;">' +
            '<div class="pos-pl ' + pPlCls + '">' + fmtMoney(pl) + '</div>' +
            (tkt ? '<button type="button" class="close-leg-btn" onclick="executeTrade(\'STOP\')">✕</button>' : '') +
          '</div>';
        posListEl.appendChild(card);
      });
    }

    var firstPos = valid[0];
    var avgEntry = firstPos.entry || firstPos.open_price;
    _lastBasketData = {
      state: "open",
      direction: firstPos.direction,
      entry: avgEntry,
      sl: firstPos.sl,
      tp: firstPos.tp,
      tp_ratio: 0.5
    };
    renderRiskRewardTool();
    updateMt5Hud();
    resizeChart();
  }

  // ---- Deals & History Rendering (Baskets + Raw Log + Open) ----
  var _dealsView = "baskets";
  var _dealsAllMarkets = false;
  var _cachedEvents = [];
  var _livePositions = [];

  function setDealsView(v) {
    _dealsView = v === "log" ? "log" : "baskets";
    var b1 = document.getElementById("dvBaskets");
    var b2 = document.getElementById("dvLog");
    if (b1) b1.classList.toggle("active", _dealsView === "baskets");
    if (b2) b2.classList.toggle("active", _dealsView === "log");
    renderDealsFeed();
  }

  function toggleDealsAll() {
    _dealsAllMarkets = !_dealsAllMarkets;
    var b = document.getElementById("dvAll");
    if (b) b.classList.toggle("active", _dealsAllMarkets);
    loadDeals(currentSymbol);
  }

  function _localHm(tsSec) {
    if (!isNumeric(tsSec) || tsSec <= 0) return "";
    var d = new Date(tsSec * 1000);
    var hh = String(d.getHours()).padStart(2, "0");
    var mm = String(d.getMinutes()).padStart(2, "0");
    return hh + ":" + mm;
  }

  function renderDealsFeed() {
    var feed = document.getElementById("dealsFeed");
    if (!feed) return;
    feed.innerHTML = "";

    // 1. Always show live open positions at top if any
    if (Array.isArray(_livePositions) && _livePositions.length) {
      _livePositions.forEach(function (p) {
        var card = document.createElement("div");
        card.className = "deal-card";
        card.style.borderColor = "rgba(245, 197, 66, 0.45)";
        var dir = String(p.direction || "").toUpperCase();
        var dirCls = dir === "BUY" ? "buy" : "sell";
        var pl = isNumeric(p.profit) ? p.profit : 0;
        var plCls = pl >= 0 ? "profit-pos" : "profit-neg";
        var entry = isNumeric(p.entry) ? p.entry : (p.open_price || 0);
        card.innerHTML =
          '<div class="deal-head">' +
            '<div style="display:flex;align-items:center;">' +
              '<span class="deal-dir-badge ' + dirCls + '">OPEN ' + dir + ' ' + Number(p.lots || 0).toFixed(2) + '</span>' +
              '<span class="deal-time">' + (p.symbol || currentSymbol) + ' · ' + _localHm(p.open_time) + '</span>' +
            '</div>' +
            '<div class="deal-pl ' + plCls + '">' + fmtMoney(pl) + '</div>' +
          '</div>' +
          '<div class="deal-route">' +
            '<span>Entry ' + Number(entry).toFixed(2) + '</span>' +
            '<span class="deal-arrow">➔</span>' +
            '<span>SL ' + (isNumeric(p.sl) && p.sl > 0 ? p.sl.toFixed(2) : "—") + '</span>' +
          '</div>';
        feed.appendChild(card);
      });
    }

    if (_dealsView === "log") {
      if (!_cachedEvents.length) {
        if (!feed.children.length) feed.innerHTML = '<div class="flat-state" style="padding: 30px 0;">Empty</div>';
        return;
      }
      var prevEvDay = "";
      _cachedEvents.forEach(function (ev) {
        var evDay = ev.day || (ev.ts ? new Date(ev.ts * 1000).toISOString().slice(0, 10) : "");
        var isDayBreak = Boolean(prevEvDay && evDay && evDay !== prevEvDay);
        if (evDay) prevEvDay = evDay;
        var card = document.createElement("div");
        card.className = "deal-card deal-log-card" + (isDayBreak ? " deal-day-break" : "");
        var dir = (ev.direction || "").toUpperCase();
        var dirCls = dir === "BUY" ? "buy" : "sell";
        var pl = isNumeric(ev.profit) ? ev.profit : 0;
        var plCls = pl >= 0 ? "profit-pos" : "profit-neg";
        var timeStr = (ev.day ? ev.day.slice(5) : "") + " " + (ev.time || "") + " (" + _localHm(ev.ts) + ")";
        card.innerHTML =
          '<div class="deal-head">' +
            '<div style="display:flex;align-items:center;">' +
              '<span class="deal-dir-badge ' + dirCls + '">' + String(ev.event || "").toUpperCase() + ' ' + dir + ' ' + Number(ev.lots || 0).toFixed(2) + '</span>' +
              '<span class="deal-time">' + timeStr + '</span>' +
            '</div>' +
            '<div class="deal-pl ' + plCls + '">' + (ev.event === "close" ? fmtMoney(pl) : "@" + Number(ev.price || 0).toFixed(2)) + '</div>' +
          '</div>' +
          '<div class="deal-meta">' +
            (ev.symbol ? '<span class="deal-tag">' + ev.symbol + '</span>' : '') +
            (ev.strategy_id ? '<span class="deal-tag">' + ev.strategy_id + '</span>' : '') +
            (ev.reason ? '<span class="deal-tag">' + ev.reason + '</span>' : '') +
          '</div>';
        feed.appendChild(card);
      });
      return;
    }

    if (!_cachedDeals.length) {
      if (!feed.children.length) feed.innerHTML = '<div class="flat-state" style="padding: 30px 0;">Empty</div>';
      return;
    }

    var prevDealDay = "";
    _cachedDeals.forEach(function (d, idx) {
      var dealDay = d.day || ((d.close_ts || d.open_ts) ? new Date((d.close_ts || d.open_ts) * 1000).toISOString().slice(0, 10) : "");
      var isDayBreak = Boolean(prevDealDay && dealDay && dealDay !== prevDealDay);
      if (dealDay) prevDealDay = dealDay;
      var card = document.createElement("div");
      card.className = "deal-card" + (isDayBreak ? " deal-day-break" : "");
      card.onclick = function () { focusDealOnChart(idx); };
      var dir = (d.direction || "").toUpperCase();
      var dirCls = dir === "BUY" ? "buy" : "sell";
      var pl = isNumeric(d.pl) ? d.pl : 0;
      var plCls = pl >= 0 ? "profit-pos" : "profit-neg";
      var spanSrv = (d.open_time ? (d.open_time + "→") : "") + (d.time || "");
      var spanLoc = (d.open_ts ? (_localHm(d.open_ts) + "→") : "") + _localHm(d.close_ts);
      var timeStr = (d.day ? d.day.slice(5) : "") + " " + spanSrv + (spanLoc ? " (" + spanLoc + ")" : "");

      card.innerHTML =
        '<div class="deal-head">' +
          '<div style="display:flex;align-items:center;">' +
            '<span class="deal-dir-badge ' + dirCls + '">' + (dir === "BUY" ? "▲ " : "▼ ") + dir + ' ' + (d.lots ? d.lots.toFixed(2) : "0.03") + '</span>' +
            '<span class="deal-time">' + timeStr + '</span>' +
          '</div>' +
          '<div class="deal-pl ' + plCls + '">' + fmtMoney(pl) + '</div>' +
        '</div>' +
        '<div class="deal-route">' +
          '<span>' + (isNumeric(d.entry) ? d.entry.toFixed(2) : "—") + '</span>' +
          '<span class="deal-arrow">➔</span>' +
          '<span>' + (isNumeric(d.exit) ? d.exit.toFixed(2) : "—") + '</span>' +
        '</div>' +
        '<div class="deal-meta">' +
          '<span class="deal-tag deal-chart-hint">📍 Chart</span>' +
          (d.symbol ? '<span class="deal-tag">' + d.symbol + '</span>' : '') +
          (d.session ? '<span class="deal-tag">' + d.session + '</span>' : '') +
          (d.reason ? '<span class="deal-tag">' + d.reason + '</span>' : '') +
          (d.strategy_id ? '<span class="deal-tag">' + d.strategy_id + '</span>' : '') +
        '</div>';
      feed.appendChild(card);
    });
  }

  function focusDealOnChart(idx) {
    var d = _cachedDeals[idx];
    if (!d) return;
    if (d.symbol && String(d.symbol).toUpperCase() !== currentSymbol) {
      switchAsset(String(d.symbol).toUpperCase());
    }
    if (_historyMode === "off") {
      _historyMode = "line";
      _rrWanted = true;
      var btn = document.getElementById("btnRr");
      if (btn) { btn.classList.add("active"); btn.textContent = "LN"; }
    }
    _highlightedDealTs = d.open_ts || 0;
    selectTab("chart");
    setTimeout(function () {
      var ts = _dealSrvTimes(d);
      var barSec = (currentTf === "M5") ? 300 : 900;
      if (chart && isNumeric(ts.open) && isNumeric(ts.close)) {
        try {
          chart.timeScale().setVisibleRange({
            from: ts.open - barSec * 12,
            to: ts.close + barSec * 12
          });
        } catch (e) {}
      }
      renderHistoryMarkers();
      renderRiskRewardTool();
      renderChartTelemetry(_snapToBarTime(ts.open));
    }, 120);
    setTimeout(function () {
      if (_highlightedDealTs === (d.open_ts || 0)) {
        _highlightedDealTs = 0;
        renderRiskRewardTool();
      }
    }, 5000);
  }

  function loadDeals(symbol) {
    var sym = _dealsAllMarkets ? "ALL" : (symbol || currentSymbol);
    fetch("/api/deals?symbol=" + encodeURIComponent(sym), { headers: initHeaders() })
      .then(function (r) {
        if (!r.ok) throw new Error("deals http " + r.status);
        return r.json();
      })
      .then(function (data) {
        if (!data) return;
        if (!_dealsAllMarkets && data.symbol !== currentSymbol) return;
        _cachedDeals = data.deals || [];
        _cachedEvents = data.events || [];
        if (isNumeric(data.server_offset_s)) _dealsServerOffsetS = data.server_offset_s;
        _chartDeals = _cachedDeals.filter(function (d) {
          return !d.symbol || String(d.symbol).toUpperCase() === currentSymbol;
        });

        // 1. Update 3-period summary row
        var p = data.periods || {};
        var today = p.today || {};
        var week = p.week || {};
        var month = p.month || {};

        var tPl = document.getElementById("sumTodayPl");
        if (tPl) {
          tPl.textContent = fmtMoney(today.pl);
          tPl.className = "sum-val " + (today.pl >= 0 ? "profit-pos" : "profit-neg");
        }
        var tSub = document.getElementById("sumTodaySub");
        if (tSub) tSub.textContent = (today.trades || 0) + " · " + (isNumeric(today.win_pct) ? today.win_pct.toFixed(0) : 0) + "%";

        var wPl = document.getElementById("sumWeekPl");
        if (wPl) {
          wPl.textContent = fmtMoney(week.pl);
          wPl.className = "sum-val " + (week.pl >= 0 ? "profit-pos" : "profit-neg");
        }
        var wSub = document.getElementById("sumWeekSub");
        if (wSub) wSub.textContent = (week.trades || 0) + " · " + (isNumeric(week.win_pct) ? week.win_pct.toFixed(0) : 0) + "%";

        var mPl = document.getElementById("sumMonthPl");
        if (mPl) {
          mPl.textContent = fmtMoney(month.pl);
          mPl.className = "sum-val " + (month.pl >= 0 ? "profit-pos" : "profit-neg");
        }
        var mSub = document.getElementById("sumMonthSub");
        if (mSub) mSub.textContent = (month.trades || 0) + " · " + (isNumeric(month.win_pct) ? month.win_pct.toFixed(0) : 0) + "%";

        renderDealsFeed();
        renderHistoryMarkers();
        renderRiskRewardTool();
        renderChartTelemetry(_hoveredTime);
      })
      .catch(function () {});
  }

  function exportDealsCsv() {
    if (!_cachedDeals.length) {
      showToast("No deals to export");
      return;
    }
    var lines = ["symbol,day,time,direction,lots,entry,exit,pl,session,reason,strategy_id"];
    _cachedDeals.forEach(function (d) {
      lines.push([
        d.symbol || currentSymbol,
        d.day || "",
        d.time || "",
        d.direction || "",
        d.lots || "",
        d.entry || "",
        d.exit || "",
        d.pl || 0,
        d.session || "",
        '"' + (d.reason || "").replace(/"/g, '""') + '"',
        d.strategy_id || ""
      ].join(","));
    });
    var blob = new Blob([lines.join("\r\n")], { type: "text/csv;charset=utf-8" });
    var url = URL.createObjectURL(blob);
    var a = document.createElement("a");
    a.href = url;
    a.download = currentSymbol + "-deals.csv";
    a.click();
    showToast("CSV exported");
  }

  function _updateFormingCandle(bar, livePrice) {
    if (!series || !_lastCandles || !_lastCandles.length) return;
    var bSec = currentTf === "M5" ? 300 : 900;
    var last = _lastCandles[_lastCandles.length - 1];
    if (bar && isNumeric(bar.t) && isNumeric(bar.c) && bar.c > 0) {
      var bucket = Math.floor(bar.t / bSec) * bSec;
      if (bucket < last.time) return;
      var cdl;
      if (bucket === last.time) {
        cdl = {
          time: last.time,
          open: last.open,
          high: Math.max(last.high, isNumeric(bar.h) ? bar.h : bar.c, isNumeric(livePrice) ? livePrice : bar.c),
          low: Math.min(last.low, isNumeric(bar.l) ? bar.l : bar.c, isNumeric(livePrice) ? livePrice : bar.c),
          close: isNumeric(livePrice) ? livePrice : bar.c
        };
        _lastCandles[_lastCandles.length - 1] = cdl;
      } else {
        cdl = {
          time: bucket,
          open: isNumeric(bar.o) ? bar.o : bar.c,
          high: Math.max(isNumeric(bar.h) ? bar.h : bar.c, isNumeric(livePrice) ? livePrice : bar.c),
          low: Math.min(isNumeric(bar.l) ? bar.l : bar.c, isNumeric(livePrice) ? livePrice : bar.c),
          close: isNumeric(livePrice) ? livePrice : bar.c
        };
        _lastCandles.push(cdl);
      }
      try { series.update(cdl); } catch (e) {}
    } else if (isNumeric(livePrice) && livePrice > 0) {
      var upd = {
        time: last.time,
        open: last.open,
        high: Math.max(last.high, livePrice),
        low: Math.min(last.low, livePrice),
        close: livePrice
      };
      _lastCandles[_lastCandles.length - 1] = upd;
      try { series.update(upd); } catch (e) {}
    }
  }

  function updateWeekendBanner() {
    var b = document.getElementById("marketClosedBanner");
    if (!b) return;
    b.style.display = (currentSymbol === "XAUUSD" && _isWeekend) ? "flex" : "none";
  }

  function updatePauseButtons() {
    var g = document.getElementById("tabGoldPause");
    var b = document.getElementById("tabBtcPause");
    if (g) { g.textContent = _goldPaused ? "⏸" : "▶"; g.classList.toggle("paused", _goldPaused); }
    if (b) { b.textContent = _btcPaused ? "⏸" : "▶"; b.classList.toggle("paused", _btcPaused); }
  }

  // ---- Live Rates & Account Fetcher ----
  function loadLive() {
    fetch("/api/live?symbol=" + encodeURIComponent(currentSymbol), { headers: initHeaders() })
      .then(function (r) {
        if (!r.ok) throw new Error("live http " + r.status);
        return r.json();
      })
      .then(function (data) {
        if (!data || data.symbol !== currentSymbol) return;
        if (isNumeric(data.price)) {
          _lastLivePrice = data.price;
        }
        if (isNumeric(data.spread_points)) {
          _lastSpreadPts = data.spread_points;
        }
        if (data.active_strategy) _lastActiveLane = data.active_strategy;
        _isWeekend = !!data.is_weekend;
        _goldPaused = !!data.gold_paused;
        _btcPaused = !!data.btc_paused;
        updatePauseButtons();
        updateWeekendBanner();

        var gp = document.getElementById("tabGoldPrice");
        var bp = document.getElementById("tabBtcPrice");
        if (gp && isNumeric(data.gold_price)) gp.textContent = data.gold_price.toFixed(1);
        if (bp && isNumeric(data.btc_price)) bp.textContent = data.btc_price.toFixed(0);

        var gd = document.getElementById("tabGoldDeals");
        var bd = document.getElementById("tabBtcDeals");
        if (gd) { gd.style.display = (data.gold_deals > 0) ? "inline-flex" : "none"; gd.textContent = data.gold_deals || 0; }
        if (bd) { bd.style.display = (data.btc_deals > 0) ? "inline-flex" : "none"; bd.textContent = data.btc_deals || 0; }

        function setPnl(id, v) {
          var el = document.getElementById(id);
          if (!el || !isNumeric(v)) return;
          el.textContent = fmtMoney(v);
          el.className = "pnl-val " + (v >= 0 ? "profit-pos" : "profit-neg");
        }
        setPnl("pnlTotalVal", data.pnl_total);
        setPnl("pnlGoldVal", data.pnl_gold);
        setPnl("pnlBtcVal", data.pnl_btc);

        _lastLiveHud = {
          paused: !!data.entries_paused,
          wavePhase: String(data.wave_phase || ""),
          gateStatus: String(data.gate_status || ""),
          gateBlocked: !!data.gate_blocked,
          vpEnergy: String(data.vp_energy || ""),
          activeRegime: String(data.active_regime || ""),
          windowOpen: data.window_open
        };
        _lastSrArmedWall = String(data.sr_armed_wall || "");
        _lastFibLevels = data.fib_levels || null;
        if (Array.isArray(data.sr_walls) && data.sr_walls.length > 0) {
          var wSig = _srWallsSig(data.sr_walls);
          if (wSig !== _lastMt5SrWallsSig) {
            _lastMt5SrWalls = data.sr_walls;
            _lastMt5SrWallsSig = wSig;
            if (_lastCandles && _lastCandles.length) {
              setSrZones(_lastSrZones, _lastCandles, currentChart);
            }
          }
        }
        _updateFormingCandle(data.bar || null, data.price);
        refreshSrActiveStates(data.price);
        renderFibOverlay();
        renderPositions(data.positions || []);
        updateMt5Hud();
        renderChartTelemetry(_hoveredTime);
      })
      .catch(function () {});
  }

  // ---- Chart Data Fetcher ----
  function loadHistory(tf, opts) {
    var seq = ++_histSeq;
    var reqSym = currentSymbol;
    var reqTf = tf;
    var keepZoom = !!(opts && opts.keepZoom);
    var t = tg();
    return fetch("/api/history?tf=" + encodeURIComponent(reqTf) + "&symbol=" + encodeURIComponent(reqSym) + "&fallback=true", {
        headers: { "X-Telegram-Init-Data": t ? (t.initData || "") : "" }
      })
      .then(function (r) {
        if (!r.ok) throw new Error("history http " + r.status);
        return r.json();
      })
      .then(function (body) {
        if (seq !== _histSeq || reqSym !== currentSymbol || reqTf !== currentTf) return;
        if (!body || !Array.isArray(body.candles)) return;
        var rows = [], rawRows = [], times = [], idxMap = [];
        for (var i = 0; i < body.candles.length; i++) {
          if (!isValidCandle(body.candles[i])) continue;
          var lw = toLwCandle(body.candles[i]);
          rows.push(lw);
          rawRows.push(body.candles[i]);
          times.push(lw.time);
          idxMap.push(i);
        }
        _lastCandles = rows;
        _lastRawCandles = rawRows;
        _lastVpSnap = computeVolumeProfile(rawRows, 100, 28, 0.70);
        currentChart = body.chart || currentChart;

        series.setData(rows);
        setIndicatorSeriesData(body, idxMap, times);
        setSrZones(body.sr_zones, rows, currentChart);
        renderHistoryMarkers();

        var leg = document.getElementById("legend-trade-ema");
        if (leg) leg.textContent = "E50";

        if (!keepZoom) {
          try { chart.priceScale("right").applyOptions({ autoScale: true }); } catch (e) {}
          resizeChart();
          zoomToRecentCandles();
          requestAnimationFrame(function () {
            setTimeout(function () {
              zoomToRecentCandles();
              renderVolumeProfile();
              renderRiskRewardTool();
              updateMt5Hud();
            }, 60);
            setTimeout(function () {
              zoomToRecentCandles();
              renderVolumeProfile();
              renderRiskRewardTool();
              updateMt5Hud();
            }, 220);
          });
        } else {
          renderVolumeProfile();
          renderRiskRewardTool();
          updateMt5Hud();
        }
      })
      .catch(function () {});
  }

  function defaultZoomBars() {
    return window.IziShared ? window.IziShared.Viewport.defaultZoomBars(600, 24, 36) : 36;
  }

  function zoomToRecentCandles(numBars, rightOffset) {
    if (!window.IziShared) return;
    window.IziShared.Viewport.zoomToCurrent(chart, _lastCandles, {
      numBars: numBars || defaultZoomBars(),
      rightOffset: rightOffset != null ? rightOffset : 12,
      barSec: (currentTf === "M5" ? 300 : 900)
    });
  }

  // ---- Market Switcher (Gold vs Bitcoin) ----
  function switchAsset(sym) {
    if (sym === currentSymbol) return;
    if (_slDragger && _slDragger.isActive()) _slDragger.close();
    currentSymbol = sym;

    var btnGold = document.getElementById("btnGold");
    var btnBtc = document.getElementById("btnBtc");
    if (btnGold) btnGold.classList.toggle("active", sym === "XAUUSD");
    if (btnBtc) btnBtc.classList.toggle("active", sym === "BTCUSD");
    updateWeekendBanner();

    var titleEl = document.getElementById("posSectionTitle");
    if (titleEl) titleEl.textContent = "POSITIONS";

    if (bidEl) bidEl.textContent = "—";
    if (askEl) askEl.textContent = "—";
    if (spreadEl) spreadEl.textContent = "—";

    _lastCandles = [];
    _lastRawCandles = [];
    _lastIndByTime = {};
    _lastSpreadPts = null;
    _hoveredTime = null;
    _highlightedDealTs = 0;
    _chartDeals = [];
    _lastVpSnap = null;
    _lastWaveDir = "NONE";
    _lastLivePrice = 0;
    _lastActiveLane = (sym === "BTCUSD") ? (currentTf === "M5" ? "iziBit5" : "iziBit15") : (currentTf === "M5" ? "iziGold5" : "iziGold15");
    _lastBasketData = null;
    _lastMt5SrWalls = null;
    _lastMt5SrWallsSig = "";
    _activeSixWalls = [];
    _activeSrWallStates = [];
    _srStateSig = "";
    clearLines();
    clearSrOutlines();
    try { if (series) series.setData([]); } catch (e) {}
    try { if (ema21Series) ema21Series.setData([]); } catch (e) {}
    try { if (ema55Series) ema55Series.setData([]); } catch (e) {}
    try { if (ema200Series) ema200Series.setData([]); } catch (e) {}
    try { if (htSeries) htSeries.setData([]); } catch (e) {}
    try { if (chart) chart.priceScale("right").applyOptions({ autoScale: true }); } catch (e) {}
    renderVolumeProfile();
    renderRiskRewardTool();
    updateMt5Hud();

    showToast(sym === "BTCUSD" ? "₿ Bitcoin" : "🥇 Gold");

    loadLive();
    loadHistory(currentTf);
    loadDeals(currentSymbol);
  }

  // ---- Timeframe Switcher (M5 & M15 ONLY) ----
  function selectTf(tf) {
    if (tf !== "M5" && tf !== "M15") tf = "M5";
    currentTf = tf;
    var btnM5 = document.getElementById("tfM5");
    var btnM15 = document.getElementById("tfM15");
    if (btnM5) btnM5.classList.toggle("active", tf === "M5");
    if (btnM15) btnM15.classList.toggle("active", tf === "M15");
    loadHistory(currentTf);
  }

  // ---- Execution Sizing ----
  function selectLot(lots) {
    currentLots = lots;
    var pills = document.querySelectorAll(".lot-btn");
    pills.forEach(function (btn) {
      var val = parseFloat(btn.textContent);
      btn.classList.toggle("active", Math.abs(val - lots) < 0.001);
    });
    var actionLotEls = document.querySelectorAll(".action-lot");
    actionLotEls.forEach(function (el) {
      el.textContent = lots.toFixed(2);
    });
  }

  // ---- Inline Asset Pause Toggle (Matches localhost:9000) ----
  function togglePause(sym) {
    var nextPaused = (sym === "BTCUSD") ? !_btcPaused : !_goldPaused;
    fetch("/api/action", {
      method: "POST",
      headers: Object.assign({ "Content-Type": "application/json" }, initHeaders()),
      body: JSON.stringify({ action: "pause", symbol: sym, paused: nextPaused })
    })
      .then(function (r) { return r.json().catch(function () { return {}; }); })
      .then(function (res) {
        if (res && res.ok) {
          if (sym === "BTCUSD") _btcPaused = !!res.paused;
          else _goldPaused = !!res.paused;
          updatePauseButtons();
        }
        if (res && res.message) showToast(res.message);
        setTimeout(loadLive, 350);
      })
      .catch(function () { showToast("Offline"); });
  }

  // ---- Interactive Chart Drag-to-Move SL (Shared IziSlDragger) + Modal Fallback ----
  var _slDragger = null;

  function _ensureSlDragger() {
    if (!window.IziShared || !window.IziShared.SlDragger) return null;
    var wrap = document.getElementById("chartWrap");
    if (!_slDragger) {
      _slDragger = new window.IziShared.SlDragger({
        container: wrap,
        chart: chart,
        series: series,
        compact: true,
        onOpenModal: function (prefillPx) {
          openMoveSlModal(prefillPx);
        },
        onStateChange: function (active) {
          var btn = document.getElementById("moveSlBtn");
          if (btn) {
            btn.classList.toggle("active", !!active);
            btn.textContent = active ? "Cancel SL" : "Move SL";
          }
        },
        onApply: function (slPx, meta) {
          return fetch("/api/action", {
            method: "POST",
            headers: Object.assign({ "Content-Type": "application/json" }, initHeaders()),
            body: JSON.stringify({ action: "move_sl", symbol: meta.sym, mode: "price", sl_price: slPx })
          })
            .then(function (r) { return r.json().catch(function () { return {}; }); })
            .then(function (res) {
              if (res && res.ok) {
                showToast(res.message || ("SL → " + slPx.toFixed(2)));
                setTimeout(loadLive, 800);
                return { ok: true };
              }
              return { ok: false, error: (res && (res.message || res.detail)) || "Failed" };
            });
        }
      });
    } else {
      _slDragger.setChart(chart, series, wrap);
    }
    return _slDragger;
  }

  function toggleMoveSlDrag() {
    var dragger = _ensureSlDragger();
    if (!dragger) {
      openMoveSlModal();
      return;
    }
    if (dragger.isActive()) {
      dragger.close();
      return;
    }
    var meta = _activeBasketMeta();
    if (!meta) return;
    try { selectTab("chart"); } catch (e) {}
    dragger.open(meta);
  }

  function _activeBasketMeta() {
    if (!Array.isArray(_livePositions) || !_livePositions.length) return null;
    var dir = String(_livePositions[0].direction || "BUY").toUpperCase();
    var totLots = 0, wSum = 0;
    for (var i = 0; i < _livePositions.length; i++) {
      var l = Number(_livePositions[i].lots || 0);
      var px = Number(_livePositions[i].entry || _livePositions[i].open_price || 0);
      totLots += l;
      wSum += l * px;
    }
    var avgEntry = totLots > 0 ? (wSum / totLots) : Number(_livePositions[0].entry || 0);
    var livePx = _lastLivePrice || (_lastCandles.length ? _lastCandles[_lastCandles.length - 1].close : 0);
    var curSl = Number(_livePositions[0].sl || 0);
    return { sym: currentSymbol, dir: dir, count: _livePositions.length, totLots: totLots, avgEntry: avgEntry, livePx: livePx, curSl: curSl };
  }

  function openMoveSlModal(prefillPx) {
    var meta = _activeBasketMeta();
    if (!meta) return;
    var modal = document.getElementById("moveSlModal");
    if (!modal) return;
    var elB = document.getElementById("mslBasket");
    var elE = document.getElementById("mslEntry");
    var elL = document.getElementById("mslLive");
    var elC = document.getElementById("mslCur");
    var inp = document.getElementById("mslPriceInput");
    var hint = document.getElementById("mslHint");
    if (elB) elB.textContent = meta.sym + " · " + meta.dir + " " + meta.totLots.toFixed(2) + " (" + meta.count + ")";
    if (elE) elE.textContent = meta.avgEntry.toFixed(2);
    if (elL) elL.textContent = meta.livePx > 0 ? meta.livePx.toFixed(2) : "—";
    if (elC) elC.textContent = meta.curSl > 0 ? meta.curSl.toFixed(2) : "None";
    if (inp) {
      var inProfit = meta.livePx > 0 && (meta.dir === "BUY" ? meta.livePx > meta.avgEntry : meta.livePx < meta.avgEntry);
      var sug = (Number.isFinite(Number(prefillPx)) && Number(prefillPx) > 0)
        ? Number(prefillPx)
        : (inProfit ? ((meta.avgEntry + meta.livePx) / 2) : meta.avgEntry);
      inp.value = sug > 0 ? sug.toFixed(2) : "";
    }
    if (hint) {
      hint.style.color = "var(--text-muted)";
      hint.textContent = meta.dir === "BUY" ? ("Below live " + meta.livePx.toFixed(2)) : ("Above live " + meta.livePx.toFixed(2));
    }
    modal.classList.add("open");
    if (inp) setTimeout(function () { inp.focus(); inp.select(); }, 30);
  }

  function closeMoveSlModal() {
    var modal = document.getElementById("moveSlModal");
    if (modal) modal.classList.remove("open");
  }

  function fillMoveSlPreset(preset) {
    var meta = _activeBasketMeta();
    if (!meta || !window.IziShared) return;
    var inp = document.getElementById("mslPriceInput");
    var hint = document.getElementById("mslHint");
    var res = window.IziShared.MoveSlMath.computePreset(preset, meta);
    if (!res.ok) {
      if (hint) { hint.style.color = "#fb7185"; hint.textContent = res.error; }
      return;
    }
    if (inp) inp.value = res.price.toFixed(2);
    if (hint) {
      hint.style.color = "#34d399";
      hint.textContent = res.label + " " + res.price.toFixed(2);
    }
  }

  function submitMoveSlQuick(mode) {
    var meta = _activeBasketMeta();
    if (!meta) return;
    fetch("/api/action", {
      method: "POST",
      headers: Object.assign({ "Content-Type": "application/json" }, initHeaders()),
      body: JSON.stringify({ action: "move_sl", symbol: meta.sym, mode: mode, sl_price: 0 })
    })
      .then(function (r) { return r.json().catch(function () { return {}; }); })
      .then(function (res) {
        if (res && res.ok) {
          closeMoveSlModal();
          showToast(res.message || "SL updated");
          setTimeout(loadLive, 800);
        } else {
          var hint = document.getElementById("mslHint");
          if (hint) { hint.style.color = "#fb7185"; hint.textContent = (res && (res.message || res.detail)) || "Failed"; }
        }
      })
      .catch(function () { showToast("Offline"); });
  }

  function submitMoveSl() {
    var meta = _activeBasketMeta();
    if (!meta) return;
    var inp = document.getElementById("mslPriceInput");
    var hint = document.getElementById("mslHint");
    var slPx = parseFloat(inp ? inp.value : "");
    if (!isNumeric(slPx) || slPx <= 0) {
      if (hint) { hint.style.color = "#fb7185"; hint.textContent = "Enter valid SL price > 0"; }
      return;
    }
    if (meta.livePx > 0) {
      if (meta.dir === "BUY" && slPx >= meta.livePx) {
        if (hint) { hint.style.color = "#fb7185"; hint.textContent = "BUY SL must be below " + meta.livePx.toFixed(2); }
        return;
      }
      if (meta.dir === "SELL" && slPx <= meta.livePx) {
        if (hint) { hint.style.color = "#fb7185"; hint.textContent = "SELL SL must be above " + meta.livePx.toFixed(2); }
        return;
      }
    }
    fetch("/api/action", {
      method: "POST",
      headers: Object.assign({ "Content-Type": "application/json" }, initHeaders()),
      body: JSON.stringify({ action: "move_sl", symbol: meta.sym, mode: "price", sl_price: slPx })
    })
      .then(function (r) { return r.json().catch(function () { return {}; }); })
      .then(function (res) {
        if (res && res.ok) {
          closeMoveSlModal();
          showToast(res.message || ("SL → " + slPx.toFixed(2)));
          setTimeout(loadLive, 800);
        } else {
          if (hint) { hint.style.color = "#fb7185"; hint.textContent = (res && (res.message || res.detail)) || "Failed"; }
        }
      })
      .catch(function () { showToast("Offline"); });
  }

  // ---- Immediate 1-Click Actions (BUY, SELL, FLAT/STOP — zero confirmation modal) ----
  function executeTrade(actionType) {
    var t = tg();
    var act = String(actionType).toUpperCase();
    var btnId = act === "BUY" ? "btnBuy" : (act === "SELL" ? "btnSell" : "btnFlat");
    var btn = document.getElementById(btnId);
    var origLbl = act === "BUY" ? "Buy" : (act === "SELL" ? "Sell" : "Flat");
    if (btn && btn.disabled) return;
    if (act !== "STOP" && currentSymbol === "XAUUSD" && _isWeekend) {
      if (btn) {
        btn.textContent = "Closed";
        setTimeout(function () { btn.textContent = origLbl; }, 1100);
      }
      return;
    }
    if (btn) {
      btn.disabled = true;
      btn.textContent = act === "BUY" ? "Buying…" : (act === "SELL" ? "Selling…" : "Closing…");
    }

    var payload = {
      symbol: currentSymbol,
      action: act === "STOP" ? "stop" : act.toLowerCase()
    };

    if (t && t.HapticFeedback) {
      try {
        if (act === "STOP") t.HapticFeedback.notificationOccurred("warning");
        else t.HapticFeedback.impactOccurred("medium");
      } catch (e) {}
    }

    fetch("/api/action", {
      method: "POST",
      headers: Object.assign({ "Content-Type": "application/json" }, initHeaders()),
      body: JSON.stringify(payload)
    })
    .then(function (r) {
      return r.json().catch(function () { return {}; }).then(function (res) {
        if (btn) btn.textContent = (r.ok && res && res.ok) ? (origLbl + " ✓") : "Error";
        var msg = (res && (res.message || res.detail)) || ("HTTP " + r.status);
        showToast(msg);
        if (r.ok) setTimeout(loadLive, 700);
      });
    })
    .catch(function () {
      if (btn) btn.textContent = "Error";
      showToast("Offline");
    })
    .finally(function () {
      setTimeout(function () {
        if (btn) {
          btn.textContent = origLbl;
          if (act !== "STOP") btn.disabled = false;
        }
        loadLive();
      }, 850);
    });
  }

  // ---- Tab Switching (Cockpit vs Deals) ----
  function selectTab(tab) {
    currentTab = tab;
    var chartPanel = document.getElementById("chartPanel");
    var tradesPanel = document.getElementById("tradesPanel");
    var tabChartBtn = document.getElementById("tabChart");
    var tabTradesBtn = document.getElementById("tabTrades");

    if (chartPanel) chartPanel.classList.toggle("active", tab === "chart");
    if (tradesPanel) tradesPanel.classList.toggle("active", tab === "trades");
    if (tabChartBtn) tabChartBtn.classList.toggle("active", tab === "chart");
    if (tabTradesBtn) tabTradesBtn.classList.toggle("active", tab === "trades");

    if (tab === "chart") {
      setTimeout(function () {
        resizeChart();
        zoomToRecentCandles();
        renderVolumeProfile();
        renderRiskRewardTool();
      }, 60);
    } else {
      loadDeals(currentSymbol);
    }
  }

  // ---- Overlay Toggles ----
  function toggleVp() {
    _vpWanted = !_vpWanted;
    var btn = document.getElementById("btnVp");
    if (btn) btn.classList.toggle("active", _vpWanted);
    renderVolumeProfile();
    renderFibOverlay();
    try { renderRiskRewardTool(); } catch (e) {}
  }

  function toggleSr() {
    _srWanted = !_srWanted;
    var btn = document.getElementById("btnSr");
    if (btn) btn.classList.toggle("active", _srWanted);
    if (!_srWanted) clearSrOutlines();
    else if (_lastSrZones && _lastCandles) setSrZones(_lastSrZones, _lastCandles, currentChart);
  }

  function toggleFib() {
    _fibWanted = !_fibWanted;
    var btn = document.getElementById("btnFib");
    if (btn) btn.classList.toggle("active", _fibWanted);
    renderFibOverlay();
  }

  function toggleRr() {
    // 3-state cycle: LN (Entry->Exit Lines) -> RR (Risk/Reward Boxes) -> Off
    if (_historyMode === "line") {
      _historyMode = "rr";
      _rrWanted = true;
    } else if (_historyMode === "rr") {
      _historyMode = "off";
      _rrWanted = false;
    } else {
      _historyMode = "line";
      _rrWanted = true;
    }
    var btn = document.getElementById("btnRr");
    if (btn) {
      btn.classList.toggle("active", _historyMode !== "off");
      btn.textContent = (_historyMode === "line") ? "LN" : "RR";
    }
    renderHistoryMarkers();
    renderRiskRewardTool();
    showToast(_historyMode === "rr" ? "Trades: R/R Boxes" : (_historyMode === "line" ? "Trades: Entry→Exit Lines" : "Trades: Hidden"));
  }

  function copyShareLink() {
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(window.location.href);
      showToast("Link copied to clipboard");
    }
  }

  function renderPreview() {
    renderRiskRewardTool();
  }

  function configurePanels(chartSpec) {
    // Compatibility stub for legacy chart test hooks
  }

  function applyChartSeries(chartSpec) {
    if (!chartSpec || !chartSpec.series) return;
    var s = chartSpec.series;
    try {
      if (ema21Series && s.ema21 && s.ema21.color) {
        ema21Series.applyOptions({ color: s.ema21.color, lineWidth: s.ema21.width || 1 });
      }
      if (ema55Series && s.ema_trade && s.ema_trade.color) {
        ema55Series.applyOptions({ color: s.ema_trade.color, lineWidth: s.ema_trade.width || 2 });
      }
      if (s.halftrend && s.halftrend.up && s.halftrend.down) {
        HT_UP_COLOR = s.halftrend.up;
        HT_DOWN_COLOR = s.halftrend.down;
        if (htSeries) htSeries.applyOptions({ color: HT_UP_COLOR, lineWidth: s.halftrend.width || 2 });
      }
    } catch (e) {}
  }

  function toggleFullscreen() {
    var t = tg();
    if (t && typeof t.expand === "function") {
      try { t.expand(); } catch (e) {}
    }
    if (!chartWrap) return;
    var isExp = chartWrap.classList.toggle("expanded");
    var btn = document.getElementById("btnExpand");
    if (btn) btn.classList.toggle("active", isExp);
    setTimeout(function () {
      resizeChart();
      zoomToRecentCandles();
      renderVolumeProfile();
      renderRiskRewardTool();
    }, 30);
  }

  function toggleMenu(open) {
    var ov = document.getElementById("menuOverlay");
    if (!ov) return;
    var shouldOpen = open !== undefined ? !!open : !ov.classList.contains("open");
    ov.classList.toggle("open", shouldOpen);
    if (shouldOpen) {
      loadMiniProfile();
      renderMiniLinks();
    }
  }

  function selectMenuTab(tab) {
    var activeTab = (tab === "vocab" || tab === "links") ? tab : "settings";
    var tabs = [
      { key: "settings", btn: "mTabSettings", pane: "mPaneSettings" },
      { key: "vocab", btn: "mTabVocab", pane: "mPaneVocab" },
      { key: "links", btn: "mTabLinks", pane: "mPaneLinks" }
    ];
    for (var i = 0; i < tabs.length; i++) {
      var isOn = tabs[i].key === activeTab;
      var btnEl = document.getElementById(tabs[i].btn);
      var paneEl = document.getElementById(tabs[i].pane);
      if (btnEl) btnEl.classList.toggle("active", isOn);
      if (paneEl) paneEl.classList.toggle("active", isOn);
    }
    if (activeTab === "links") renderMiniLinks();
  }

  var miniLinksRendered = false;
  function renderMiniLinks() {
    if (miniLinksRendered) return;
    var shared = window.IziShared;
    var container = document.getElementById("miniLinksList");
    if (!shared || typeof shared.getSystemLinks !== "function" || !container) return;

    var hostEl = document.getElementById("miniLinksHost");
    if (hostEl && typeof shared.resolveSystemHost === "function") {
      hostEl.textContent = shared.resolveSystemHost();
    }

    var groups = shared.getSystemLinks();
    container.innerHTML = "";
    groups.forEach(function (group) {
      var grpEl = document.createElement("div");
      grpEl.className = "links-group";

      var titleEl = document.createElement("div");
      titleEl.className = "links-group-title";
      titleEl.textContent = group.title;
      grpEl.appendChild(titleEl);

      (group.items || []).forEach(function (item) {
        var row = document.createElement("div");
        row.className = "link-row";

        var meta = document.createElement("div");
        meta.className = "link-meta";

        var top = document.createElement("div");
        top.className = "link-top";

        var lbl = document.createElement("span");
        lbl.className = "link-label";
        lbl.textContent = (item.icon ? item.icon + " " : "") + item.label;
        top.appendChild(lbl);

        if (item.badge) {
          var badge = document.createElement("span");
          var bLow = String(item.badge).toLowerCase();
          badge.className = "link-badge" + (bLow.indexOf("public") !== -1 ? " public" : (bLow === "api" ? " api" : ""));
          badge.textContent = item.badge;
          top.appendChild(badge);
        }
        meta.appendChild(top);

        var urlEl = document.createElement("div");
        urlEl.className = "link-url";
        urlEl.textContent = item.url;
        meta.appendChild(urlEl);

        var acts = document.createElement("div");
        acts.className = "link-actions";

        var copyBtn = document.createElement("button");
        copyBtn.type = "button";
        copyBtn.className = "link-btn";
        copyBtn.textContent = "Copy";
        copyBtn.addEventListener("click", function () {
          shared.copyText(item.url).then(function (ok) {
            showToast(ok ? ("Copied " + item.label) : "Copy failed");
          });
        });

        var openBtn = document.createElement("button");
        openBtn.type = "button";
        openBtn.className = "link-btn primary";
        openBtn.textContent = "Open ↗";
        openBtn.addEventListener("click", function () {
          shared.openSystemLink(item.url);
        });

        acts.appendChild(copyBtn);
        acts.appendChild(openBtn);
        row.appendChild(meta);
        row.appendChild(acts);
        grpEl.appendChild(row);
      });

      container.appendChild(grpEl);
    });
    miniLinksRendered = true;
  }

  function copyAllSystemLinks() {
    var shared = window.IziShared;
    if (!shared || typeof shared.formatSystemLinksText !== "function") return;
    shared.copyText(shared.formatSystemLinksText()).then(function (ok) {
      showToast(ok ? "Copied all system links" : "Copy failed");
    });
  }

  function loadMiniProfile() {
    fetch("/api/profile", { headers: initHeaders() })
      .then(function (r) { return r.ok ? r.json() : null; })
      .then(function (data) {
        var p = (data && data.profile) || {};
        var map = {
          pfName: p.name || "",
          pfEmail: p.email || "",
          pfPhone: p.phone || "",
          pfToken: p.telegram_bot_token || "",
          pfChat: p.telegram_chat_id || "",
          pfNgrokToken: p.ngrok_authtoken || "",
          pfNgrokDomain: p.ngrok_domain || "",
          pfLink: p.miniapp_direct_link || "",
          pfRisk: p.risk_per_trade_pct != null ? p.risk_per_trade_pct : 0.5,
          pfDd: p.max_drawdown_pct != null ? p.max_drawdown_pct : 10,
          pfTarget: p.profit_target_pct != null ? p.profit_target_pct : 2,
          pfGold: p.gold_lane || "iziGold15",
          pfBtc: p.btc_lane || "iziBit15",
          pfBtcSym: p.btc_symbol || "BTCUSD"
        };
        Object.keys(map).forEach(function (id) {
          var el = document.getElementById(id);
          if (el) el.value = map[id];
        });
      })
      .catch(function () {});
  }

  function saveMiniProfile(evt) {
    if (evt && evt.preventDefault) evt.preventDefault();
    var form = document.getElementById("miniProfileForm");
    if (!form) return;
    var body = {};
    var els = form.querySelectorAll("input, select");
    els.forEach(function (el) {
      if (!el.name) return;
      if (el.type === "number") body[el.name] = parseFloat(el.value);
      else body[el.name] = el.value;
    });
    fetch("/api/profile", {
      method: "POST",
      headers: Object.assign({ "Content-Type": "application/json" }, initHeaders()),
      body: JSON.stringify(body)
    })
      .then(function (r) {
        if (!r.ok) throw new Error("http " + r.status);
        return r.json();
      })
      .then(function () {
        showToast("Saved");
        toggleMenu(false);
      })
      .catch(function () {
        showToast("Error");
      });
  }

  function resizeChart() {
    if (!chart || !chartWrap) return;
    chart.resize(chartWrap.clientWidth, chartWrap.clientHeight);
    renderVolumeProfile();
    renderFibOverlay();
    renderRiskRewardTool();
  }

  // ---- WebSocket connection for live deltas ----
  var ws = null;
  var lastMsgAt = Date.now();

  function setOnline(isOnline) {
    if (dot) dot.classList.toggle("online", isOnline);
    if (offlineBanner) offlineBanner.classList.toggle("visible", !isOnline);
  }

  function connectWs() {
    var proto = window.location.protocol === "https:" ? "wss:" : "ws:";
    var t = tg();
    var qs = t && t.initData ? "?initData=" + encodeURIComponent(t.initData) : "";
    var url = proto + "//" + window.location.host + "/ws" + qs;

    try {
      ws = new WebSocket(url);
    } catch (e) {
      setTimeout(connectWs, 3000);
      return;
    }

    ws.onopen = function () {
      lastMsgAt = Date.now();
      setOnline(true);
    };

    ws.onmessage = function (evt) {
      var msg;
      try { msg = JSON.parse(evt.data); } catch (e) { return; }
      lastMsgAt = Date.now();
      setOnline(true);

      if (msg.type === "tick" && msg.tick && currentSymbol === "XAUUSD") {
        if (bidEl && isNumeric(msg.tick.bid)) {
          _lastLivePrice = msg.tick.bid;
          bidEl.textContent = msg.tick.bid.toFixed(2);
        }
        if (askEl && isNumeric(msg.tick.ask)) askEl.textContent = msg.tick.ask.toFixed(2);
        if (spreadEl && isNumeric(msg.tick.spread)) spreadEl.textContent = (msg.tick.spread * 100).toFixed(1);
        if (isNumeric(msg.tick.bid)) {
          _updateFormingCandle(null, msg.tick.bid);
          updateMt5Hud();
        }
      } else if (msg.type === "candle" && msg.candle && currentSymbol === "XAUUSD" && msg.tf === currentTf) {
        if (isValidCandle(msg.candle)) {
          _updateFormingCandle(msg.candle, msg.candle.c);
        }
      } else if (msg.type === "positions" && currentSymbol === "XAUUSD") {
        renderPositions(msg.positions);
      } else if (msg.type === "account") {
        loadLive();
      }
    };

    ws.onclose = function () {
      setOnline(false);
      setTimeout(connectWs, 2000);
    };

    ws.onerror = function () {
      try { ws.close(); } catch (e) {}
    };
  }

  // ---- Boot ----
  function boot() {
    chartWrap = document.getElementById("chartWrap");
    chartEl = document.getElementById("chart");
    bidEl = document.getElementById("bidVal");
    askEl = document.getElementById("askVal");
    spreadEl = document.getElementById("spreadVal");
    dot = document.getElementById("dot");
    offlineBanner = document.getElementById("offlineBanner");

    var t = tg();
    if (t) {
      try { t.ready(); } catch (e) {}
      try { t.expand(); } catch (e) {}
    }

    chart = LightweightCharts.createChart(chartEl, {
      layout: { background: { type: "solid", color: "#131722" }, textColor: "#a8b2c4" },
      grid: { vertLines: { visible: false }, horzLines: { visible: false } },
      rightPriceScale: { borderColor: "#2a2e39" },
      timeScale: { borderColor: "#2a2e39", timeVisible: true, secondsVisible: false, rightOffset: 12, barSpacing: 14 },
      crosshair: { mode: LightweightCharts.CrosshairMode.Normal },
      autoSize: true
    });

    var noLabel = { priceLineVisible: false, lastValueVisible: false };
    // Exact MT5 HalfTrendEma.mqh overlays: muted cyan EMA21, gold EMA50/55, solid purple EMA200, HalfTrend (EMA9 hidden)
    ema21Series = chart.addLineSeries(Object.assign({ color: "#3d8da1", lineWidth: 1, lineStyle: LightweightCharts.LineStyle.Solid }, noLabel));
    ema55Series = chart.addLineSeries(Object.assign({ color: "#f5c542", lineWidth: 2 }, noLabel));
    ema200Series = chart.addLineSeries(Object.assign({ color: "#a78bfa", lineWidth: 1, lineStyle: LightweightCharts.LineStyle.Solid }, noLabel));
    htSeries = chart.addLineSeries(Object.assign({ color: HT_UP_COLOR, lineWidth: 2 }, noLabel));

    series = chart.addCandlestickSeries({
      upColor: "#26a69a", downColor: "#ef5350",
      borderUpColor: "#26a69a", borderDownColor: "#ef5350",
      wickUpColor: "#26a69a", wickDownColor: "#ef5350"
    });

    chart.timeScale().subscribeVisibleLogicalRangeChange(function () {
      requestAnimationFrame(function () {
        renderVolumeProfile();
        renderFibOverlay();
        renderRiskRewardTool();
      });
    });
    chart.subscribeCrosshairMove(function (param) {
      if (!param || !param.time) {
        _hoveredTime = null;
        renderChartTelemetry(null);
        return;
      }
      var tVal = (typeof param.time === "number") ? param.time : null;
      _hoveredTime = tVal;
      renderChartTelemetry(tVal);
    });

    window.addEventListener("resize", resizeChart);
    if (typeof ResizeObserver !== "undefined" && chartWrap) {
      new ResizeObserver(function () {
        requestAnimationFrame(function () {
          renderVolumeProfile();
          renderFibOverlay();
          renderRiskRewardTool();
        });
      }).observe(chartWrap);
    }
    if (t && t.onEvent) {
      try { t.onEvent("viewportChanged", resizeChart); } catch (e) {}
    }

    setInterval(function () {
      if (Date.now() - lastMsgAt > OFFLINE_TIMEOUT_MS) setOnline(false);
    }, 1000);

    // Initial load
    loadLive();
    loadHistory(currentTf);
    loadDeals(currentSymbol);
    connectWs();
    setInterval(loadLive, 3000);
    setInterval(function () { loadHistory(currentTf, { keepZoom: true }); }, 15000);
    setInterval(function () { loadDeals(currentSymbol); }, 20000);
  }

  // Window exports for HTML inline handlers
  window.switchAsset = switchAsset;
  window.focusDealOnChart = focusDealOnChart;
  window.togglePause = togglePause;
  window.toggleMoveSlDrag = toggleMoveSlDrag;
  window.openMoveSlModal = openMoveSlModal;
  window.closeMoveSlModal = closeMoveSlModal;
  window.fillMoveSlPreset = fillMoveSlPreset;
  window.submitMoveSlQuick = submitMoveSlQuick;
  window.submitMoveSl = submitMoveSl;
  window.selectTf = selectTf;
  window.selectLot = selectLot;
  window.executeTrade = executeTrade;
  window.selectTab = selectTab;
  window.toggleVp = toggleVp;
  window.toggleSr = toggleSr;
  window.toggleFib = toggleFib;
  window.toggleRr = toggleRr;
  window.toggleFullscreen = toggleFullscreen;
  window.toggleMenu = toggleMenu;
  window.selectMenuTab = selectMenuTab;
  window.copyAllSystemLinks = copyAllSystemLinks;
  window.saveMiniProfile = saveMiniProfile;
  window.setDealsView = setDealsView;
  window.toggleDealsAll = toggleDealsAll;
  window.exportDealsCsv = exportDealsCsv;

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot);
  } else {
    boot();
  }
})();
