"""Broker portability contract tests (Exness XAUUSDm/BTCUSDm, UTC+0, 3-digit spread,
filling mode auto-detection, hedging guard, and feed bridge symbol discovery)."""
import datetime as dt
import importlib
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

ROOT = Path(__file__).resolve().parents[2]


@pytest.fixture()
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("FORECASTER", "fake")
    monkeypatch.setenv("DB_PATH", str(tmp_path / "port.db"))
    monkeypatch.setenv("SCREENSHOT_DIR", str(tmp_path / "screenshots"))
    from app import config, main
    importlib.reload(config)
    importlib.reload(main)
    with TestClient(main.app) as c:
        yield c


def test_canonical_symbol_normalizes_broker_suffixes():
    from app.config import canonical_symbol

    for raw in ("XAUUSD", "XAUUSDm", "XAUUSDc", "XAUUSD.raw", "XAUUSD.r", "GOLD", "gold"):
        assert canonical_symbol(raw) == "XAUUSD"
    for raw in ("BTCUSD", "BTCUSDm", "BTCUSDc", "BTCUSD.raw", "BTCUSDT", "btc_usd"):
        assert canonical_symbol(raw) == "BTCUSD"
    assert canonical_symbol("", "iziBit15") == "BTCUSD"
    assert canonical_symbol("", "iziGold15") == "XAUUSD"
    assert canonical_symbol("EURUSD") == "EURUSD"


def test_exness_suffixed_ea_payloads_canonicalize_end_to_end(client):
    """An EA attached to Exness XAUUSDm / BTCUSDm must seamlessly populate
    XAUUSD / BTCUSD across /heartbeat, /api/state, /trade-event,
    /api/last-close-ticket, and miniapp live_snapshot."""
    from app.miniapp_actions import live_snapshot

    r_xau = client.post("/heartbeat", json={
        "symbol": "XAUUSDm", "equity": 5000.0, "balance": 5000.0,
        "floating_pl": 25.0, "active_strategy": "iziGold15",
        "positions": [{
            "ticket": 1111, "direction": "BUY", "lots": 0.03,
            "open_price": 3700.0, "sl": 3680.0, "profit": 25.0, "symbol": "XAUUSDm",
        }],
    })
    assert r_xau.status_code == 200

    r_btc = client.post("/heartbeat", json={
        "symbol": "BTCUSDm", "equity": 5000.0, "balance": 5000.0,
        "floating_pl": 0.0, "active_strategy": "iziBit15",
        "positions": [],
    })
    assert r_btc.status_code == 200

    st = client.get("/api/state").json()
    assert "XAUUSD" in st["heartbeats"]
    assert "BTCUSD" in st["heartbeats"]
    assert "XAUUSDm" not in st["heartbeats"]
    assert st["all_positions"][0]["symbol"] == "XAUUSD"

    snap_xau = live_snapshot(client.app, "XAUUSD")
    assert snap_xau["ea_connected"] is True
    assert len(snap_xau["positions"]) == 1

    # Trade event & reconciler watermark with Exness suffix
    ev_open = client.post("/trade-event", json={
        "event": "open", "symbol": "XAUUSDm", "strategy_id": "iziGold15",
        "direction": "BUY", "lots": 0.03, "price": 3700.0, "sl": 3680.0, "ticket": 2001,
    })
    assert ev_open.status_code == 200
    ev_close = client.post("/trade-event", json={
        "event": "close", "symbol": "XAUUSDm", "strategy_id": "iziGold15",
        "direction": "BUY", "lots": 0.03, "price": 3720.0, "profit": 60.0,
        "final": True, "ticket": 2002,
    })
    assert ev_close.status_code == 200

    wm = client.get("/api/last-close-ticket?symbol=XAUUSDm").json()
    assert wm["ticket"] == 2002


def test_broker_utc_offset_env_override_for_exness(monkeypatch):
    from app.config import get_broker_utc_offset_hours

    winter = dt.datetime(2026, 12, 4, 12, 0, tzinfo=dt.timezone.utc)
    summer = dt.datetime(2026, 7, 15, 12, 0, tzinfo=dt.timezone.utc)

    monkeypatch.delenv("BROKER_UTC_OFFSET_H", raising=False)
    assert get_broker_utc_offset_hours(winter) == 2
    assert get_broker_utc_offset_hours(summer) == 3

    monkeypatch.setenv("BROKER_UTC_OFFSET_H", "0")
    assert get_broker_utc_offset_hours(winter) == 0
    assert get_broker_utc_offset_hours(summer) == 0


def test_mql5_broker_portability_guards_present():
    ea = (ROOT / "mt5" / "Experts" / "XauAssistant.mq5").read_text(encoding="utf-8")
    cw = (ROOT / "mt5" / "Include" / "XauAssistant" / "ChartWorkspace.mqh").read_text(encoding="utf-8")
    tm = (ROOT / "mt5" / "Include" / "XauAssistant" / "TradeManager.mqh").read_text(encoding="utf-8")
    rm = (ROOT / "mt5" / "Include" / "XauAssistant" / "RiskManager.mqh").read_text(encoding="utf-8")
    pm = (ROOT / "mt5" / "Include" / "XauAssistant" / "Modules" / "PyramidModule.mqh").read_text(encoding="utf-8")

    # 1. Auto-detected filling mode (FOK / IOC / RETURN)
    assert "ConfigureBrokerFillingMode()" in tm
    assert "SYMBOL_FILLING_FOK" in tm and "SYMBOL_FILLING_IOC" in tm and "ORDER_FILLING_RETURN" in tm

    # 2. Hedging account check & Exness symbol candidates (in EA + CChartWorkspace)
    assert "ACCOUNT_MARGIN_MODE_RETAIL_HEDGING" in ea
    assert '"XAUUSDm"' in (ea + cw) and '"BTCUSDm"' in (ea + cw)
    assert '"XAUUSDc"' in (ea + cw) and '"BTCUSDc"' in (ea + cw)

    # 3. Digit-normalized spread cap & UTC-aligned ReferenceServerNow()
    assert "ReferenceServerNow()" in rm and "ReferenceServerNow()" in ea
    assert "digitScale" in rm and "_Digits >= 3" in rm

    # 4. Pyramid free-margin guard
    assert "ClampLotsToFreeMargin" in pm and "OrderCalcMargin" in pm
