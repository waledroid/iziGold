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
    assert "new window.IziShared.SlDragger(" in mini_html
    assert "window.toggleMoveSlDrag = toggleMoveSlDrag;" in mini_html


def test_vocabs_page_serves_and_navs_link_it(client):
    r = client.get("/vocabs")
    assert r.status_code == 200
    body = r.text
    assert "Vocabs" in body and "acc-item" in body
    # one-at-a-time accordion contract: the opener script closes siblings
    assert "closeOthers" in body
    # every page's nav offers the vocabs page
    for page in ("/", "/onboarding"):
        assert 'href="/vocabs"' in client.get(page).text, page


def test_trade_history_day_separation_webapp_and_miniapp(client):
    """Verify multi-day trade history adds a 1-item-tall vertical gap between days on Webapp & Mini-App."""
    dash_css = client.get("/static/dashboard.css").text
    dash_js = client.get("/static/dashboard.js").text
    mini_html = client.get("/static/miniapp.html").text

    assert ".trade-group-card.trade-day-break" in dash_css
    assert "tr.trade-day-gap-row" in dash_css
    assert "function _tradeDayKey(" in dash_js
    assert "trade-day-break" in dash_js
    assert "trade-day-gap-row" in dash_js

    assert ".deal-card.deal-day-break" in mini_html
    assert ".deal-card.deal-day-break.deal-log-card" in mini_html
    assert 'deal-day-break' in mini_html
