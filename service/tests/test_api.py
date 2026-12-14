import importlib

import pytest
from fastapi.testclient import TestClient

from tests.fixtures import trend_candles


@pytest.fixture()
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("FORECASTER", "fake")
    monkeypatch.setenv("DB_PATH", str(tmp_path / "api.db"))
    from app import config, main
    importlib.reload(config)
    importlib.reload(main)
    with TestClient(main.app) as c:
        yield c


def _payload(signal="BUY"):
    return {"symbol": "XAUUSD", "timeframe": "M15", "signal": signal,
            "candles": [c.model_dump() for c in trend_candles(200)]}


def test_health(client):
    r = client.get("/health")
    assert r.status_code == 200 and r.json()["status"] == "ok"


def test_analyze_buy_in_uptrend_confirms(client):
    r = client.post("/analyze", json=_payload("BUY"))
    body = r.json()
    assert r.status_code == 200
    assert body["direction"] == "bullish"
    assert body["verdict"] in ("confirm", "neutral")
    assert body["ai_available"] is True


def test_analyze_none_still_returns(client):
    r = client.post("/analyze", json=_payload("NONE"))
    assert r.status_code == 200 and r.json()["verdict"] == "neutral"


def test_fail_open_on_model_error(client):
    from app import main

    class Boom:
        def forecast(self, closes, horizon):
            raise RuntimeError("model exploded")

    main.app.state.forecaster = Boom()
    r = client.post("/analyze", json=_payload("BUY"))
    body = r.json()
    assert r.status_code == 200
    assert body["ai_available"] is False
    assert body["direction"] == "neutral" and body["confidence"] == 0.0


def test_shadows_logged_active_proposed_once(client):
    # This test is ABOUT manual mode -- manual is what turns a signal into a
    # pending proposal instead of an execution. Set it explicitly rather than
    # inheriting the installation default, which became "auto" on 2026-08-20.
    client.app.state.db.set_exec_mode("manual")
    # Updated for the alert-diet contract (Task 4): /analyze no longer sends
    # a per-bar text alert via send_alert. Instead, the active signal alone
    # may raise a pending proposal (default exec_mode is manual); shadow
    # signals are logged but never drive proposals.
    from app import main
    payload = _payload("BUY")
    payload["strategy_id"] = "izi5"
    payload["shadows"] = [{"strategy_id": "stub", "signal": "SELL"},
                          {"strategy_id": "quiet", "signal": "NONE"}]
    r = client.post("/analyze", json=payload)
    assert r.status_code == 200
    rows = main.app.state.db.conn.execute(
        "SELECT strategy_id, signal, is_active FROM signals ORDER BY id").fetchall()
    assert rows == [("izi5", "BUY", 1), ("stub", "SELL", 0)]
    proposals = main.app.state.db.conn.execute(
        "SELECT strategy_id FROM proposals").fetchall()
    assert proposals == [("izi5",)]   # active signal only; shadows never propose


def test_old_style_request_tagged_unknown(client):
    from app import main
    r = client.post("/analyze", json=_payload("BUY"))   # no new fields
    assert r.status_code == 200
    row = main.app.state.db.conn.execute(
        "SELECT strategy_id, is_active FROM signals").fetchone()
    assert row == ("unknown", 1)


def test_analyze_records_timeframe(client):
    payload = _payload("BUY")
    payload["timeframe"] = "M5"
    payload["strategy_id"] = "izi5"
    payload["shadows"] = [{"strategy_id": "stub", "signal": "SELL"}]
    client.post("/analyze", json=payload)
    from app import main
    rows = main.app.state.db.conn.execute(
        "SELECT strategy_id, timeframe FROM signals ORDER BY id").fetchall()
    assert rows == [("izi5", "M5"), ("stub", "M5")]
    assert "izi5 @M5" in main.app.state.db.stats()["by_strategy"]


@pytest.fixture
def analyze_payload():
    return _payload("NONE")


@pytest.fixture
def heartbeat_payload():
    return {"equity": 10000.0, "balance": 10000.0, "floating_pl": 0.0}


def test_ui_candles_empty_before_analyze(client):
    r = client.get("/api/candles")
    assert r.status_code == 200
    body = r.json()
    assert body == {"symbol": "", "timeframe": "", "candles": []}


def test_ui_candles_returns_last_analyze_window(client, analyze_payload):
    # analyze_payload: reuse/extend the file's existing valid /analyze payload
    client.post("/analyze", json=analyze_payload)
    r = client.get("/api/candles")
    body = r.json()
    assert body["symbol"] == analyze_payload["symbol"]
    assert body["timeframe"] == analyze_payload["timeframe"]
    assert len(body["candles"]) == len(analyze_payload["candles"])
    assert body["candles"][-1]["c"] == analyze_payload["candles"][-1]["c"]


def test_ui_candles_accumulates_overlapping_posts(client, analyze_payload):
    # The EA resends its own rolling window every post -- overlapping ranges
    # must merge into a de-duplicated, time-sorted union rather than the
    # second post's window simply replacing the first's.
    base = analyze_payload["candles"][0]
    first = [{**base, "t": base["t"] + i * 300} for i in range(200)]
    # second post overlaps the last 50 bars of `first` and adds 100 new ones
    second = [{**base, "t": base["t"] + i * 300} for i in range(150, 250)]
    client.post("/analyze", json={**analyze_payload, "candles": first})
    client.post("/analyze", json={**analyze_payload, "candles": second})
    r = client.get("/api/candles")
    ts = [c["t"] for c in r.json()["candles"]]
    assert ts == sorted(ts)
    assert len(ts) == len(set(ts))
    assert len(ts) == 250  # 200 + 100 new - 50 overlap
    assert ts[0] == base["t"]
    assert ts[-1] == base["t"] + 249 * 300


def test_ui_candles_window_capped_at_2000(client, analyze_payload):
    # 2000 bars ~= one full trading week of M5 -- sized for scripts/backtest.py
    base = analyze_payload["candles"][0]
    first = [{**base, "t": base["t"] + i * 300} for i in range(1200)]
    second = [{**base, "t": base["t"] + i * 300} for i in range(1200, 2400)]
    client.post("/analyze", json={**analyze_payload, "candles": first})
    client.post("/analyze", json={**analyze_payload, "candles": second})
    r = client.get("/api/candles")
    body = r.json()["candles"]
    assert len(body) == 2000
    # newest kept: the oldest 400 bars (t indices 0..399) were dropped
    assert body[0]["t"] == base["t"] + 400 * 300
    assert body[-1]["t"] == base["t"] + 2399 * 300


def test_ui_candles_resets_accumulator_on_symbol_change(client, analyze_payload):
    client.post("/analyze", json=analyze_payload)
    other = {**analyze_payload, "symbol": "EURUSD"}
    client.post("/analyze", json=other)
    r = client.get("/api/candles")
    body = r.json()
    assert body["symbol"] == "EURUSD"
    assert len(body["candles"]) == len(other["candles"])


def test_ui_candles_resets_accumulator_on_timeframe_change(client, analyze_payload):
    client.post("/analyze", json=analyze_payload)
    other = {**analyze_payload, "timeframe": "H1"}
    client.post("/analyze", json=other)
    r = client.get("/api/candles")
    body = r.json()
    assert body["timeframe"] == "H1"
    assert len(body["candles"]) == len(other["candles"])


def test_heartbeat_response_carries_mode_and_command(client, heartbeat_payload):
    r = client.post("/heartbeat", json=heartbeat_payload)
    body = r.json()
    assert body["mode"] in ("auto", "manual")
    assert "command" in body


def test_heartbeat_request_algo_trading_defaults_true():
    from app.models import HeartbeatRequest
    hb = HeartbeatRequest(equity=1, balance=1, floating_pl=0)
    assert hb.algo_trading is True


def test_heartbeat_accepts_algo_trading_false(client, heartbeat_payload):
    r = client.post("/heartbeat", json={**heartbeat_payload, "algo_trading": False})
    assert r.status_code == 200


def test_analyze_refused_signal_stores_refusal_and_reports(client, analyze_payload):
    app = client.app
    sent_msgs = []
    class DummyTg:
        def send_message(self, text, reply_markup=None):
            sent_msgs.append(text)
            return {"ok": True, "result": {"message_id": 123}}
        def send_message_to(self, chat_id, text, reply_markup=None):
            sent_msgs.append(text)
            return {"ok": True}
    app.state.telegram = DummyTg()

    payload = {
        **analyze_payload,
        "signal": "BUY",
        "strategy_id": "iziGold15",
        "refusal_reason": "S/R WALL: H4 resistance within 1.00 ATR of 4022.28",
    }
    r = client.post("/analyze", json=payload)
    assert r.status_code == 200

    # Verify signals DB has verdict REFUSED and refusal_reason recorded
    signals_res = client.get("/api/signals").json()["signals"]
    assert len(signals_res) > 0
    latest = signals_res[0]
    assert latest["signal"] == "BUY"
    assert latest["verdict"] == "REFUSED"
    assert "S/R WALL: H4 resistance" in latest["refusal_reason"]

    # Verify Telegram notification was sent with refused notice
    assert len(sent_msgs) >= 1
    assert "Order REFUSED" in sent_msgs[0]
    assert "S/R WALL: H4 resistance" in sent_msgs[0]
    # Refused signal must NOT create a manual proposal
    assert app.state.db.pending_proposal() is None


def test_wave_based_refusal_flip_vs_reentry_and_dedup(client, analyze_payload):
    """Wave-based refusals distinguish Flip vs Re-Entry with Wave #id + phase
    and deduplicate identical per-wave Telegram alerts."""
    app = client.app
    sent_msgs = []

    class DummyTg:
        def send_message(self, text, reply_markup=None):
            sent_msgs.append(text)
            return 100 + len(sent_msgs)
        def send_message_to(self, chat_id, text, reply_markup=None):
            return 200

    app.state.telegram = DummyTg()

    flip_payload = {
        **analyze_payload,
        "symbol": "BTCUSD",
        "timeframe": "M15",
        "signal": "SELL",
        "strategy_id": "iziBit15",
        "refusal_reason": "BTC dead 3-wave chop box (chopRatio=0.04 < 0.15)",
        "entry_kind": "flip",
        "wave_id": 1797205500,
        "wave_phase": "INC",
    }
    assert client.post("/analyze", json=flip_payload).status_code == 200
    # Identical retry on the same wave must be deduplicated on Telegram
    assert client.post("/analyze", json=flip_payload).status_code == 200
    assert len(sent_msgs) == 1
    assert "Order REFUSED [Flip]" in sent_msgs[0]
    assert "Wave #1797205500 (INC)" in sent_msgs[0]

    # A Re-Entry refusal on the SAME wave is a distinct entry_kind -> must notify
    reentry_payload = {
        **flip_payload,
        "entry_kind": "reentry_pullback",
        "wave_phase": "PULLBACK",
        "refusal_reason": "Stage 7 VP (LOW energy)",
    }
    assert client.post("/analyze", json=reentry_payload).status_code == 200
    assert len(sent_msgs) == 2
    assert "Order REFUSED [Re-Entry · Pullback]" in sent_msgs[1]
    assert "Wave #1797205500 (PULLBACK)" in sent_msgs[1]

    # DB signals row carries the [Re-Entry · Pullback | Wave #...] prefix
    latest = client.get("/api/signals").json()["signals"][0]
    assert "[Re-Entry · Pullback | Wave #1797205500]" in latest["refusal_reason"]


def test_api_state_exposes_per_asset_pause_and_handles_namespace_positions(client):
    """Regression: /api/state must expose entries_paused_xau/btc and never 500
    if a SimpleNamespace position lands in latest_heartbeats."""
    import time, types
    app = client.app
    app.state.db.set_entries_paused(True, symbol="XAUUSD")
    app.state.db.set_entries_paused(False, symbol="BTCUSD")
    fake_pos = types.SimpleNamespace(
        ticket=999, direction="SELL", lots=0.03,
        open_price=50500.0, sl=51000.0, profit=12.5, symbol="BTCUSD",
    )
    fake_hb = types.SimpleNamespace(
        symbol="BTCUSD", equity=4400.0, balance=4400.0,
        floating_pl=12.5, positions=[fake_pos],
    )
    app.state.latest_heartbeats = {"BTCUSD": (time.time(), fake_hb)}
    app.state.latest_heartbeat = (time.time(), fake_hb)

    r = client.get("/api/state")
    assert r.status_code == 200
    body = r.json()
    assert body["entries_paused"] is False
    assert body["entries_paused_xau"] is True
    assert body["entries_paused_btc"] is False
    assert any(p.get("ticket") == 999 for p in body["all_positions"])


def test_api_pause_and_heartbeat_hud_telemetry(client):
    """POST /api/pause toggles per-asset pause flags; /heartbeat propagates
    wave_phase/gate_status/vp_energy into /api/state and miniapp live_snapshot."""
    from app.miniapp_actions import live_snapshot

    r1 = client.post("/api/pause", json={"symbol": "XAUUSD", "paused": True})
    assert r1.status_code == 200
    assert r1.json()["entries_paused_xau"] is True
    assert r1.json()["entries_paused_btc"] is False

    r2 = client.post("/api/pause", json={"symbol": "XAUUSD", "paused": False})
    assert r2.status_code == 200
    assert r2.json()["entries_paused_xau"] is False

    hb = client.post("/heartbeat", json={
        "symbol": "BTCUSD", "equity": 4500.0, "balance": 4500.0,
        "floating_pl": 0.0, "active_strategy": "iziBit15",
        "wave_phase": "EXPANSION", "gate_status": "",
        "gate_blocked": False, "vp_energy": "HIGH",
    })
    assert hb.status_code == 200
    st = client.get("/api/state").json()
    btc_hb = st["heartbeats"]["BTCUSD"]["heartbeat"]
    assert btc_hb["wave_phase"] == "EXPANSION"
    assert btc_hb["vp_energy"] == "HIGH"
    assert btc_hb["gate_blocked"] is False

    snap = live_snapshot(client.app, "BTCUSD")
    assert snap["wave_phase"] == "EXPANSION"
    assert snap["vp_energy"] == "HIGH"
    assert snap["entries_paused"] is False
