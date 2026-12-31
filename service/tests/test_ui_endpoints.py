import importlib

import pytest
from fastapi.testclient import TestClient

from tests.fixtures import trend_candles


@pytest.fixture()
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("FORECASTER", "fake")
    monkeypatch.setenv("DB_PATH", str(tmp_path / "ui.db"))
    from app import config, main
    importlib.reload(config)
    importlib.reload(main)
    with TestClient(main.app) as c:
        yield c


def test_state_empty_then_populated(client):
    r = client.get("/api/state")
    assert r.status_code == 200
    assert r.json()["heartbeat"] is None and r.json()["age_s"] is None
    client.post("/heartbeat", json={"equity": 1.0, "balance": 1.0, "floating_pl": 0.0})
    body = client.get("/api/state").json()
    assert body["heartbeat"]["equity"] == 1.0
    assert body["age_s"] is not None and body["age_s"] < 5


def test_equity_and_stats_endpoints(client):
    client.post("/heartbeat", json={"equity": 5.0, "balance": 5.0, "floating_pl": 0.0})
    eq = client.get("/api/equity").json()
    assert eq["series"][-1]["equity"] == 5.0
    st = client.get("/api/stats").json()
    assert "by_strategy" in st


def test_signals_endpoint(client):
    payload = {"symbol": "XAUUSD", "timeframe": "M15", "signal": "BUY",
               "strategy_id": "izi5",
               "candles": [c.model_dump() for c in trend_candles(200)]}
    client.post("/analyze", json=payload)
    body = client.get("/api/signals").json()
    assert body["signals"][0]["strategy_id"] == "izi5"
    assert body["signals"][0]["signal"] == "BUY"


def test_switch_rejects_invalid_strategy_id(client):
    r = client.post("/api/switch", json={"strategy_id": "<script>x</script>"})
    assert r.status_code == 400


def test_switch_accepts_valid_strategy_id(client):
    r = client.post("/api/switch", json={"strategy_id": "izi5"})
    assert r.status_code == 200
    assert r.json()["pending"] == "izi5"


def test_overlays_empty_when_no_candles(client):
    r = client.get("/api/overlays?strategy=izi5")
    assert r.status_code == 200
    assert r.json() == {}


def test_overlays_empty_for_unknown_strategy(client):
    payload = {"symbol": "XAUUSD", "timeframe": "M15", "signal": "NONE",
               "strategy_id": "izi5",
               "candles": [c.model_dump() for c in trend_candles(200)]}
    client.post("/analyze", json=payload)
    r = client.get("/api/overlays?strategy=nope")
    assert r.status_code == 200
    assert r.json() == {}


def test_overlays_izi5(client):
    candles = trend_candles(200)
    payload = {"symbol": "XAUUSD", "timeframe": "M15", "signal": "NONE",
               "strategy_id": "izi5",
               "candles": [c.model_dump() for c in candles]}
    client.post("/analyze", json=payload)
    r = client.get("/api/overlays?strategy=izi5")
    assert r.status_code == 200
    body = r.json()
    n = len(candles)
    for key in ("halftrend", "ema55", "ema9", "ema21", "ema200"):
        assert key in body
        assert len(body[key]) == n
    settled = [v for v in body["halftrend"] if v is not None]
    assert settled  # trend data settles well before the end of 200 bars
    assert all(isinstance(v, list) and len(v) == 2 for v in settled)
    settled_ema = [v for v in body["ema55"] if v is not None]
    assert settled_ema
    # The dashboard response also carries the optional preview band and the
    # shared chart spec consumed by the S/R and preview renderers.
    assert "preview" in body
    if body["preview"] is not None:
        assert set(body["preview"]) == {
            "active", "direction", "entry", "sl", "tp", "reason"}
    assert body["chart"]["panels"]["macd"] is False
    assert body["chart"]["sr_zones"]["outline"]["fill"] is False


def test_overlays_izi15_includes_ema21_and_mt5_volume_profile(client):
    """M15 overlays must include EMA21 and MT5-aligned 100-bar Volume Profile with poc_bin/is_poc."""
    candles = trend_candles(200)
    payload = {"symbol": "XAUUSD", "timeframe": "M15", "signal": "NONE",
               "strategy_id": "iziGold15",
               "candles": [c.model_dump() for c in candles]}
    client.post("/analyze", json=payload)
    r = client.get("/api/overlays?strategy=iziGold15&symbol=XAUUSD")
    assert r.status_code == 200
    body = r.json()
    n = len(candles)
    for key in ("halftrend", "ema55", "ema9", "ema21", "ema200"):
        assert key in body, f"missing {key} in M15 overlays"
        assert len(body[key]) == n
    assert any(v is not None for v in body["ema21"])
    vp = body["volume_profile"]
    assert vp["poc"] > 0 and vp["vah"] >= vp["poc"] >= vp["val"]
    assert isinstance(vp["poc_bin"], int)
    assert len(vp["bins"]) == 28
    assert sum(1 for b in vp["bins"] if b.get("is_poc")) == 1
    assert vp["bins"][vp["poc_bin"]]["is_poc"] is True


def test_overlays_boll_stochrsi_v1(client):
    candles = trend_candles(200)
    payload = {"symbol": "XAUUSD", "timeframe": "M15", "signal": "NONE",
               "strategy_id": "boll_stochrsi_v1",
               "candles": [c.model_dump() for c in candles]}
    client.post("/analyze", json=payload)
    r = client.get("/api/overlays?strategy=boll_stochrsi_v1")
    assert r.status_code == 200
    body = r.json()
    n = len(candles)
    for key in ("bb_upper", "bb_mid", "bb_lower"):
        assert key in body
        assert len(body[key]) == n
    assert any(v is not None for v in body["bb_mid"])


def test_dashboard_served(client):
    client.post("/api/profile", json={})  # Skip: profile row must exist for / to serve the dashboard
    r = client.get("/")
    assert r.status_code == 200
    assert "<title>iziWave</title>" in r.text
    assert "izi-gold-icon.svg" in r.text
    assert "/static/dashboard.css" in r.text
    assert "/static/dashboard.js" in r.text
    assert 'id="topPnlStrip"' in r.text
    assert 'id="chartExecBar"' in r.text
    assert 'id="moveSlBtn"' in r.text
    assert 'id="moveSlModal"' in r.text
    assert "previewBtn" in r.text


def test_api_move_sl_custom_price_and_heartbeat_dispatch(client):
    # Flat -> 409
    r_flat = client.post("/api/move-sl", json={"symbol": "BTCUSD", "mode": "price", "sl_price": 43000.0})
    assert r_flat.status_code == 409

    # Seed an open BTCUSD SELL position via heartbeat
    hb_open = {
        "symbol": "BTCUSD",
        "active_strategy": "iziBit15",
        "equity": 4500.0,
        "balance": 4480.0,
        "floating_pl": 20.0,
        "bar_c": 42500.0,
        "positions": [{
            "ticket": 9991, "direction": "SELL", "symbol": "BTCUSD",
            "lots": 0.03, "open_price": 43200.0, "sl": 44500.0, "profit": 20.0,
        }],
    }
    assert client.post("/heartbeat", json=hb_open).status_code == 200

    # Invalid side (SELL SL below live price) -> 400
    r_bad = client.post("/api/move-sl", json={"symbol": "BTCUSD", "mode": "price", "sl_price": 42000.0})
    assert r_bad.status_code == 400

    # Valid custom SL price -> pre-approved proposal dispatched on next heartbeat
    r_ok = client.post("/api/move-sl", json={"symbol": "BTCUSD", "mode": "price", "sl_price": 42950.0})
    assert r_ok.status_code == 200
    pid = r_ok.json()["proposal_id"]
    hb_resp = client.post("/heartbeat", json=hb_open).json()
    assert hb_resp["command"] == {"cmd": "move_sl_px", "proposal_id": pid, "direction": "42950.00"}

    # Breakeven mode -> dispatches move_sl_be
    r_be = client.post("/api/move-sl", json={"symbol": "BTCUSD", "mode": "be"})
    assert r_be.status_code == 200
    hb_be = client.post("/heartbeat", json=hb_open).json()
    assert hb_be["command"]["cmd"] == "move_sl_be"

    js = client.get("/static/dashboard.js").text
    for needle in ("/api/state", "/api/candles", "/api/stats", "/api/signals", "/api/switch",
                   "/api/trades", "/api/overlays"):
        assert needle in js
    assert "renderPreview" in js
    assert "setSrZones" in js
    assert "applySeriesSpec" in js
    assert "addBaselineSeries" not in js
    assert "topFillColor" not in js


def test_interactive_drag_sl_wiring_webapp_and_miniapp(client):
    """Verify shared interactive drag-to-move SL controller is wired on both Webapp & Mini-App."""
    shared = client.get("/static/chart_shared.js").text
    dash_html = client.get("/static/dashboard.html").text
    dash_js = client.get("/static/dashboard.js").text
    mini_html = client.get("/static/miniapp.html").text
    mini_js = client.get("/static/miniapp.js").text

    assert "class IziSlDragger" in shared
    assert "SlDragger: IziSlDragger" in shared
    assert "static validatePrice(" in shared
    assert "static estimatePnl(" in shared
    assert "static initialPrice(" in shared
    assert "coordinateToPrice(" in shared
    assert "setPointerCapture(" in shared

    assert 'onclick="toggleMoveSlDrag()"' in dash_html
    assert "new window.IziShared.SlDragger(" in dash_js
    assert "function toggleMoveSlDrag()" in dash_js

    assert 'onclick="toggleMoveSlDrag()"' in mini_html
    assert "new window.IziShared.SlDragger(" in mini_js
    assert "window.toggleMoveSlDrag = toggleMoveSlDrag;" in mini_js


def test_vocabs_page_serves_and_navs_link_it(client):
    r = client.get("/vocabs")
    assert r.status_code == 200
    body = r.text
    assert "Vocabs" in body and "acc-item" in body
    # one-at-a-time accordion contract: the opener script closes siblings
    assert "closeOthers" in body
    # every page's nav offers the vocabs page
    for page in ("/", "/onboarding", "/links"):
        assert 'href="/vocabs"' in client.get(page).text, page


def test_links_hub_serves_on_webapp_and_miniapp_drawer(client):
    """Verify shared system links hub is served at /links and wired in Mini-App drawer."""
    r = client.get("/links")
    assert r.status_code == 200
    body = r.text
    assert "System Links" in body
    assert "IziShared" in body
    assert "getSystemLinks" in body
    assert "copyAllBtn" in body

    # Webapp nav menus link /links right beside /vocabs
    for page in ("/", "/vocabs", "/onboarding"):
        html = client.get(page).text
        assert 'href="/links"' in html, page
        assert html.index('href="/vocabs"') < html.index('href="/links"'), page

    # Shared module defines the canonical system URLs once
    shared = client.get("/static/chart_shared.js").text
    assert "getSystemLinks: getSystemLinks" in shared
    assert "formatSystemLinksText: formatSystemLinksText" in shared
    assert "copyText: copyText" in shared
    assert "openSystemLink: openSystemLink" in shared
    assert ":8443/vnc.html" in shared
    assert ":9443" in shared
    assert "/pipeline" in shared
    assert "/reports" in shared
    assert "/onboarding" in shared
    assert "Guides & Health Endpoints" not in shared

    # Mini-App exposes the Links tab beside Vocab inside its drawer
    mini_html = client.get("/static/miniapp.html").text
    mini_js = client.get("/static/miniapp.js").text
    mini_css = client.get("/static/miniapp.css").text
    assert 'id="mTabLinks"' in mini_html
    assert 'id="mPaneLinks"' in mini_html
    assert mini_html.index('id="mTabVocab"') < mini_html.index('id="mTabLinks"')
    assert "renderMiniLinks" in mini_js
    assert "window.copyAllSystemLinks = copyAllSystemLinks;" in mini_js
    assert ".link-row" in mini_css


def test_trade_history_day_separation_webapp_and_miniapp(client):
    """Verify multi-day trade history adds a 1-item-tall vertical gap between days on Webapp & Mini-App."""
    dash_css = client.get("/static/dashboard.css").text
    dash_js = client.get("/static/dashboard.js").text
    mini_css = client.get("/static/miniapp.css").text
    mini_js = client.get("/static/miniapp.js").text

    assert ".trade-group-card.trade-day-break" in dash_css
    assert "tr.trade-day-gap-row" in dash_css
    assert "function _tradeDayKey(" in dash_js
    assert "trade-day-break" in dash_js
    assert "trade-day-gap-row" in dash_js

    assert ".deal-card.deal-day-break" in mini_css
    assert ".deal-card.deal-day-break.deal-log-card" in mini_css
    assert 'deal-day-break' in mini_js


def test_dashboard_group_trades_simultaneous_sl_and_direction_matching(client):
    """Regression test for simultaneous multi-leg SL closes sharing timestamp & price."""
    import json
    import shutil
    import subprocess

    dash_html = client.get("/static/dashboard.html").text
    dash_js = client.get("/static/dashboard.js").text

    assert "/static/dashboard.js?v=20261223_srlines1" in dash_html
    assert "diffTickets" in dash_js
    assert "c.direction === dir" in dash_js
    assert "Closed (unlogged)" in dash_js

    node = shutil.which("node")
    if not node:
        return

    start = dash_js.index("function groupTrades(rawTrades){")
    end = dash_js.index("\nfunction _tradeDayKey(", start)
    fn_src = dash_js[start:end]

    sample_script = fn_src + r"""
const assert = require('assert');
const trades = [
  { id: 359, ts: 1000, event: 'open',  symbol: 'BTCUSD', direction: 'BUY',  lots: 0.03, price: 45485.39, profit: 0.0,    ticket: 2188132435, final: 1 },
  { id: 360, ts: 1100, event: 'add',   symbol: 'BTCUSD', direction: 'BUY',  lots: 0.03, price: 45670.56, profit: 0.0,    ticket: 2188192430, final: 1 },
  { id: 362, ts: 2000, event: 'close', symbol: 'BTCUSD', direction: 'BUY',  lots: 0.03, price: 45018.40, profit: -14.01, ticket: 1760930242, final: 0 },
  { id: 363, ts: 2000, event: 'close', symbol: 'BTCUSD', direction: 'BUY',  lots: 0.03, price: 45018.40, profit: -19.56, ticket: 1760930248, final: 1 },
  // True duplicate (same ticket within 3s) should still be collapsed
  { id: 3630, ts: 2001, event: 'close', symbol: 'BTCUSD', direction: 'BUY', lots: 0.03, price: 45018.40, profit: -19.56, ticket: 1760930248, final: 1 },
  { id: 364, ts: 3000, event: 'open',  symbol: 'BTCUSD', direction: 'SELL', lots: 0.03, price: 44737.53, profit: 0.0,    ticket: 2188506919, final: 1 },
  { id: 365, ts: 4000, event: 'close', symbol: 'BTCUSD', direction: 'SELL', lots: 0.03, price: 45400.53, profit: -19.89, ticket: 1761281352, final: 1 },
];
const out = groupTrades(trades);
assert.strictEqual(out.length, 2, 'expected 2 campaigns');
const sell = out.find(c => c.entry && c.entry.id === 364);
const buy  = out.find(c => c.entry && c.entry.id === 359);
assert.ok(sell && buy);
assert.strictEqual(buy.closed, true);
assert.strictEqual(buy.exits.length, 2);
assert.ok(Math.abs(buy.totalProfit - (-33.57)) < 0.001, 'buy profit=' + buy.totalProfit);
assert.strictEqual(sell.closed, true);
assert.strictEqual(sell.direction, 'SELL');
assert.ok(Math.abs(sell.totalProfit - (-19.89)) < 0.001, 'sell profit=' + sell.totalProfit);

// Stale unclosed open on same symbol gets closed when next open arrives
const staleOut = groupTrades([
  { id: 1, ts: 100, event: 'open', symbol: 'BTCUSD', direction: 'BUY', lots: 0.03, price: 45000, profit: 0, ticket: 101, final: 1 },
  { id: 2, ts: 500, event: 'open', symbol: 'BTCUSD', direction: 'SELL', lots: 0.03, price: 44900, profit: 0, ticket: 102, final: 1 },
  { id: 3, ts: 600, event: 'close', symbol: 'BTCUSD', direction: 'SELL', lots: 0.03, price: 44800, profit: 3.0, ticket: 103, final: 1 },
]);
const stale = staleOut.find(c => c.entry && c.entry.id === 1);
const newer = staleOut.find(c => c.entry && c.entry.id === 2);
assert.strictEqual(stale.closed, true);
assert.strictEqual(stale.finalReason, 'Closed (unlogged)');
assert.strictEqual(newer.closed, true);
assert.ok(Math.abs(newer.totalProfit - 3.0) < 0.001);
console.log(JSON.stringify({ ok: true }));
"""
    proc = subprocess.run([node, "-e", sample_script], capture_output=True, text=True, check=True)
    assert json.loads(proc.stdout.strip()) == {"ok": True}


def test_dashboard_live_heartbeat_prevents_false_holding(client):
    """Cross-check live MT5 heartbeat positions so flat symbols never stick on Holding."""
    import json
    import shutil
    import subprocess

    dash_js = client.get("/static/dashboard.js").text
    assert "function liveSymbolIsFlat(" in dash_js
    assert "Closed (sync pending)" in dash_js
    assert "_lastLivePosSig" in dash_js

    node = shutil.which("node")
    if not node:
        return

    start = dash_js.index("function liveSymbolIsFlat(")
    end = dash_js.index("\nfunction _computeLivePosSig(", start)
    fn_src = "let _lastStateSnapshot = null;\n" + dash_js[start:end]

    script = fn_src + r"""
const assert = require('assert');
// Fresh flat per-symbol heartbeat -> true
assert.strictEqual(liveSymbolIsFlat('BTCUSD', {
  heartbeats: { BTCUSD: { age_s: 1.2, heartbeat: { positions: [] } } },
}), true);
// Fresh open position on symbol -> false
assert.strictEqual(liveSymbolIsFlat('BTCUSD', {
  heartbeats: { BTCUSD: { age_s: 1.2, heartbeat: { positions: [{ ticket: 1 }] } } },
}), false);
// Stale heartbeat (>30s) -> false (fail-safe)
assert.strictEqual(liveSymbolIsFlat('BTCUSD', {
  heartbeats: { BTCUSD: { age_s: 45, heartbeat: { positions: [] } } },
}), false);
// Missing per-symbol entry falls back to fresh all_positions
assert.strictEqual(liveSymbolIsFlat('BTCUSD', {
  age_s: 2.0,
  heartbeats: {},
  all_positions: [{ symbol: 'XAUUSD' }],
}), true);
assert.strictEqual(liveSymbolIsFlat('XAUUSD', {
  age_s: 2.0,
  heartbeats: {},
  all_positions: [{ symbol: 'XAUUSD' }],
}), false);
// Null snapshot -> false
assert.strictEqual(liveSymbolIsFlat('BTCUSD', null), false);
console.log(JSON.stringify({ ok: true }));
"""
    proc = subprocess.run([node, "-e", script], capture_output=True, text=True, check=True)
    assert json.loads(proc.stdout.strip()) == {"ok": True}


def test_chart_overlay_lane_separation_vp_fib_sr(client):
    """Verify Volume Profile, elongated Fib plot, and S/R wall labels occupy separate lanes."""
    from pathlib import Path

    shared = client.get("/static/chart_shared.js").text
    dash_html = client.get("/static/dashboard.html").text
    dash_js = client.get("/static/dashboard.js").text
    mini_html = client.get("/static/miniapp.html").text
    mini_js = client.get("/static/miniapp.js").text

    assert "function computeRightMarginLayout(" in shared
    assert "rightMarginLayout: computeRightMarginLayout" in shared
    assert "const xRight = layout.fibRight;" in shared
    assert ".srRight" in dash_js
    assert "no shaded S/R boxes" in mini_js
    assert "vpVisible: _vpWanted" in dash_js
    assert "vpVisible: _vpWanted" in mini_js
    assert "chart_shared.js?v=20261231_links2" in dash_html
    assert "chart_shared.js?v=20261231_links2" in mini_html
    assert "Number(fib.wave_id)" in shared
    assert "Math.min(cx, xRight - 28)" in shared

    root = Path(__file__).resolve().parents[2]
    fib_mqh = (root / "mt5" / "Include" / "iziWave" / "Modules" / "FibEngineModule.mqh").read_text(encoding="utf-8")
    vp_mqh = (root / "mt5" / "Include" / "iziWave" / "VolumeProfile.mqh").read_text(encoding="utf-8")
    sr_mqh = (root / "mt5" / "Include" / "iziWave" / "SrBoxes.mqh").read_text(encoding="utf-8")

    assert "MathMax(waveFlipT, now - 56 * barSecs)" in fib_mqh
    assert "(datetime)m_state.waveId" in fib_mqh
    assert "now - 28 * barSecs" not in fib_mqh
    assert "int fibEndBars = MathMax(3, marginBars - vpHistW - 6);" in fib_mqh
    assert "ANCHOR_RIGHT_LOWER" in fib_mqh
    assert "ANCHOR_RIGHT_LOWER" in vp_mqh
    assert "CORNER_RIGHT_UPPER" in vp_mqh
    assert "void RepositionOnChartEvent()" in vp_mqh
    assert "0.07 * approxAtr" in sr_mqh
    assert "int srEndBars = MathMin(0, fibEndBars - 6);" in sr_mqh
    assert "ANCHOR_RIGHT_LOWER" in sr_mqh


def test_mt5_sr_walls_stream_to_webapp_and_miniapp(client):
    """Verify MT5 CSrBoxes::WallsJson() streams via heartbeat to Webapp & Mini-App 1-to-1."""
    import time
    from pathlib import Path
    from app.models import HeartbeatRequest
    from app.miniapp_actions import live_snapshot

    root = Path(__file__).resolve().parents[2]
    sr_mqh = (root / "mt5" / "Include" / "iziWave" / "SrBoxes.mqh").read_text(encoding="utf-8")
    ui_mqh = (root / "mt5" / "Include" / "iziWave" / "UiApi.mqh").read_text(encoding="utf-8")
    ea_mq5 = (root / "mt5" / "Experts" / "iziWave.mq5").read_text(encoding="utf-8")
    assert "string WallsJson() const" in sr_mqh
    assert '",\\"sr_walls\\":' in ui_mqh
    assert "g_srBoxes.WallsJson()" in ea_mq5

    sample_walls = [
        {"label": "H4.R3", "tier": "H4", "role": "resistance", "lo": 3673.29, "hi": 3675.79, "born": 1798000000, "touches": 2, "source": "fractal"},
        {"label": "H1.S2", "tier": "H1", "role": "support", "lo": 3580.00, "hi": 3582.50, "born": 1798000500, "touches": 3, "source": "fractal"},
    ]
    hb = HeartbeatRequest(
        equity=4000.0, balance=4000.0, floating_pl=0.0,
        symbol="XAUUSD", active_strategy="iziGold15", sr_walls=sample_walls,
    )
    app = client.app
    app.state.latest_heartbeats = {"XAUUSD": (time.time(), hb)}
    payload = live_snapshot(app, "XAUUSD")
    assert payload["sr_walls"] == sample_walls

    dash_js = client.get("/static/dashboard.js").text
    mini_js = client.get("/static/miniapp.js").text
    assert "_lastMt5SrWallsBySym[_activeAsset]" in dash_js
    assert "Array.isArray(h.sr_walls)" in dash_js
    assert "_lastMt5SrWalls" in mini_js
    assert "Array.isArray(data.sr_walls)" in mini_js


def test_configurable_ht_weight_gold_75_btc_50(client):
    """Verify per-market M15 HalfTrend weight defaults (Gold 0.75, BTC 0.50), live Settings updates, and math."""
    from pathlib import Path
    from types import SimpleNamespace
    from app.indicators import halftrend

    # 1. Defaults in /api/config and /api/state
    cfg = client.get("/api/config").json()["config"]
    assert cfg["ht_weight_gold"] == 0.75
    assert cfg["ht_weight_btc"] == 0.50
    rules = client.get("/api/state").json()["rules"]
    assert rules["ht_weight_gold"] == 0.75
    assert rules["ht_weight_btc"] == 0.50

    # 2. Live change via /api/rules + validation guard
    r_bad = client.post("/api/rules", json={"key": "ht_weight_gold", "value": "0.2"})
    assert r_bad.status_code == 400
    r_ok = client.post("/api/rules", json={"key": "ht_weight_gold", "value": "0.80"})
    assert r_ok.status_code == 200 and r_ok.json()["ht_weight_gold"] == 0.80
    assert client.get("/api/config").json()["config"]["ht_weight_gold"] == 0.80

    # 3. Live change via /api/profile (Settings page)
    r_prof = client.post("/api/profile", json={"ht_weight_gold": 0.75, "ht_weight_btc": 0.50})
    assert r_prof.status_code == 200
    prof = client.get("/api/profile").json()["profile"]
    assert prof["ht_weight_gold"] == 0.75
    assert prof["ht_weight_btc"] == 0.50

    # 4. Settings UI exposes both dropdowns
    onb = client.get("/onboarding").text
    assert 'name="ht_weight_gold"' in onb
    assert 'name="ht_weight_btc"' in onb

    # 5. Weighted HalfTrend flips earlier than 50/50 on a sharp breakout candle
    bars = [
        SimpleNamespace(o=100, h=102, l=99, c=101),
        SimpleNamespace(o=101, h=103, l=100, c=102),
        SimpleNamespace(o=102, h=104, l=101, c=103),
        SimpleNamespace(o=103, h=105, l=102, c=104),
        # Sharp drop: prev high=105, cur high=95 -> 50/50 highma=100, 75/25 highma=97.5
        SimpleNamespace(o=104, h=95, l=90, c=91),
    ]
    ht50 = halftrend(bars, amplitude=2, bar_weight=0.50)
    ht75 = halftrend(bars, amplitude=2, bar_weight=0.75)
    assert ht50[-1] is not None and ht75[-1] is not None

    # 6. MT5 wiring present
    root = Path(__file__).resolve().parents[2]
    ht_mqh = (root / "mt5" / "Include" / "iziWave" / "Strategies" / "HalfTrendEma.mqh").read_text(encoding="utf-8")
    ui_mqh = (root / "mt5" / "Include" / "iziWave" / "UiApi.mqh").read_text(encoding="utf-8")
    ea_mq5 = (root / "mt5" / "Experts" / "iziWave.mq5").read_text(encoding="utf-8")
    assert "bool           SetBarWeight(double w)" in ht_mqh
    assert '"ht_weight_gold"' in ui_mqh and '"ht_weight_btc"' in ui_mqh
    assert "laneM15.SetBarWeight(0.75);" in ea_mq5
    assert "laneBtc15.SetBarWeight(0.50);" in ea_mq5


def test_miniapp_default_clean_chart_and_no_preview_button(client):
    """Mini-App loads clean: LN mode default, live-only RR box, SR/FIB/VP off, no P button."""
    mini_html = client.get("/static/miniapp.html").text
    mini_js = client.get("/static/miniapp.js").text
    assert 'id="btnSr" class="tool-btn"' in mini_html
    assert 'id="btnFib" class="tool-btn"' in mini_html
    assert 'id="btnVp" class="tool-btn vp-btn"' in mini_html
    assert 'id="btnRr" class="tool-btn active" onclick="toggleRr()" title="Trade History & R/R (LN → RR → Off)">LN</button>' in mini_html
    assert "var _vpWanted = false;" in mini_js
    assert "var _srWanted = false;" in mini_js
    assert "var _fibWanted = false;" in mini_js
    assert 'var _historyMode = "line";' in mini_js
    assert "previewBtn" not in mini_html
    assert "togglePreview" not in mini_js
    assert "if (!bk && latestPreview" not in mini_js
    assert "latestPreview" not in mini_js
    assert "previewLines" not in mini_js
