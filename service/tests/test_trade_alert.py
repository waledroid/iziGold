"""Tests for the always-on 15-minute idle Trade Alert listener."""

from __future__ import annotations

import types

from app.db import SignalDb
from app.models import HeartbeatRequest, Position
from app.telegram import (
    TRADE_ALERT_INTERVAL_S,
    format_idle_trade_alert,
    handle_callback,
    handle_command,
    trade_alert_tick,
)


class _DummyTelegram:
    def __init__(self):
        self.sent: list[tuple[str, dict | None]] = []
        self.channel_sent: list[tuple[str, str]] = []

    def send_message(self, text: str, reply_markup: dict | None = None):
        self.sent.append((text, reply_markup))
        return {"ok": True, "result": {"message_id": len(self.sent)}}

    def send_message_to(self, chat_id: str, text: str):
        self.channel_sent.append((chat_id, text))
        return {"ok": True}


def _make_hb(symbol: str = "XAUUSD", price: float = 4122.88, positions: list | None = None):
    return HeartbeatRequest(
        symbol=symbol,
        equity=4105.0,
        balance=4105.0,
        floating_pl=0.0,
        positions=positions or [],
        kill_switch=False,
        hwm=4105.0,
        exposure_min=0,
        window_open=True,
        spread_points=18.0,
        active_strategy="iziBit15" if "BTC" in symbol else "iziGold15",
        algo_trading=True,
        bar_t=1794296700,
        bar_o=price,
        bar_h=price + 2.0,
        bar_l=price - 2.0,
        bar_c=price,
        entry_mode="fixed",
    )


def _make_app(tmp_path):
    db = SignalDb(str(tmp_path / "alert.db"))
    tg = _DummyTelegram()
    state = types.SimpleNamespace(
        db=db,
        telegram=tg,
        latest_heartbeat=None,
        latest_heartbeats={},
        trade_alert_flat_since=None,
        trade_alert_last_sent=0.0,
    )
    return types.SimpleNamespace(state=state), tg, db


def test_trade_alert_fires_every_15_minutes_when_flat(tmp_path):
    app, tg, _ = _make_app(tmp_path)
    t0 = 1_700_000_000.0
    xau_hb = _make_hb("XAUUSD", 4122.88, positions=[])
    btc_hb = _make_hb("BTCUSD", 74731.2, positions=[])
    app.state.latest_heartbeats = {
        "XAUUSD": (t0, xau_hb),
        "BTCUSD": (t0, btc_hb),
    }
    app.state.latest_heartbeat = (t0, xau_hb)

    # First tick when going flat arms the 15-minute countdown, does not spam immediately
    assert trade_alert_tick(app, tg, now=t0) is False
    assert len(tg.sent) == 0

    # At 14m59s (899s), still waiting
    app.state.latest_heartbeats["XAUUSD"] = (t0 + 899, xau_hb)
    app.state.latest_heartbeats["BTCUSD"] = (t0 + 899, btc_hb)
    assert trade_alert_tick(app, tg, now=t0 + 899) is False
    assert len(tg.sent) == 0

    # At 15m (900s), Trade Alert fires!
    app.state.latest_heartbeats["XAUUSD"] = (t0 + 900, xau_hb)
    app.state.latest_heartbeats["BTCUSD"] = (t0 + 900, btc_hb)
    assert trade_alert_tick(app, tg, now=t0 + 900) is True
    assert len(tg.sent) == 1
    msg, kb = tg.sent[0]
    assert "🔔 Trade Alert — No Active Trade (15m idle)" in msg
    assert "\n\nAsset" in msg
    assert "───" in msg
    assert "XAUUSD" in msg
    assert "BTCUSD" in msg
    assert kb is not None and "inline_keyboard" in kb

    # At 20m (1200s), does not re-fire yet (only 5m since last alert)
    app.state.latest_heartbeats["XAUUSD"] = (t0 + 1200, xau_hb)
    app.state.latest_heartbeats["BTCUSD"] = (t0 + 1200, btc_hb)
    assert trade_alert_tick(app, tg, now=t0 + 1200) is False
    assert len(tg.sent) == 1

    # At 30m (1800s), fires the second 15-minute alert!
    app.state.latest_heartbeats["XAUUSD"] = (t0 + 1800, xau_hb)
    app.state.latest_heartbeats["BTCUSD"] = (t0 + 1800, btc_hb)
    assert trade_alert_tick(app, tg, now=t0 + 1800) is True
    assert len(tg.sent) == 2
    assert "🔔 Trade Alert — No Active Trade (30m idle)" in tg.sent[1][0]


def test_trade_alert_stops_immediately_when_active_trade_opens(tmp_path):
    app, tg, _ = _make_app(tmp_path)
    t0 = 1_700_000_000.0
    xau_flat = _make_hb("XAUUSD", 4122.88, positions=[])
    btc_flat = _make_hb("BTCUSD", 74731.2, positions=[])
    app.state.latest_heartbeats = {
        "XAUUSD": (t0, xau_flat),
        "BTCUSD": (t0, btc_flat),
    }

    # Arm flat timer at t0
    assert trade_alert_tick(app, tg, now=t0) is False
    assert app.state.trade_alert_flat_since == t0

    # At t0 + 600s, a trade opens on BTCUSD
    open_pos = [
        Position(
            ticket=2075998574,
            direction="BUY",
            symbol="BTCUSD",
            lots=0.03,
            open_price=74731.16,
            sl=74232.54,
            profit=4.20,
            open_time=int(t0 + 600),
        )
    ]
    btc_active = _make_hb("BTCUSD", 74750.0, positions=open_pos)
    app.state.latest_heartbeats["XAUUSD"] = (t0 + 600, xau_flat)
    app.state.latest_heartbeats["BTCUSD"] = (t0 + 600, btc_active)

    # Tick while trade is open -> stops alert and clears flat timer
    assert trade_alert_tick(app, tg, now=t0 + 600) is False
    assert app.state.trade_alert_flat_since is None
    assert app.state.trade_alert_last_sent == 0.0

    # Even at t0 + 900s and t0 + 1800s, no alert is sent while trade is active
    app.state.latest_heartbeats["XAUUSD"] = (t0 + 1800, xau_flat)
    app.state.latest_heartbeats["BTCUSD"] = (t0 + 1800, btc_active)
    assert trade_alert_tick(app, tg, now=t0 + 1800) is False
    assert len(tg.sent) == 0

    # When the trade closes at t0 + 2000s, a fresh 15-minute countdown starts
    app.state.latest_heartbeats["XAUUSD"] = (t0 + 2000, xau_flat)
    app.state.latest_heartbeats["BTCUSD"] = (t0 + 2000, btc_flat)
    assert trade_alert_tick(app, tg, now=t0 + 2000) is False
    assert app.state.trade_alert_flat_since == t0 + 2000

    # 15 minutes after the close (t0 + 2000 + 900), the alert fires again
    app.state.latest_heartbeats["XAUUSD"] = (t0 + 2000 + TRADE_ALERT_INTERVAL_S, xau_flat)
    app.state.latest_heartbeats["BTCUSD"] = (t0 + 2000 + TRADE_ALERT_INTERVAL_S, btc_flat)
    assert trade_alert_tick(app, tg, now=t0 + 2000 + TRADE_ALERT_INTERVAL_S) is True
    assert len(tg.sent) == 1


def test_alert_command_and_callback_toggle(tmp_path):
    app, tg, db = _make_app(tmp_path)
    t0 = 1_700_000_000.0
    app.state.latest_heartbeats = {
        "XAUUSD": (t0, _make_hb("XAUUSD", 4122.88)),
        "BTCUSD": (t0, _make_hb("BTCUSD", 74731.2)),
    }

    reply = handle_command("/alert", app)
    assert isinstance(reply, tuple)
    text, kb = reply
    assert "🔔 Trade Alert Listener" in text
    assert "\n\nSetting" in text
    assert "───" in text
    assert "🟢 ON (every 15m when flat)" in text
    assert kb is not None

    # Mute via callback
    edit_text, toast = handle_callback("alert:off", app, message_id=10)
    assert "🔴 OFF (muted)" in edit_text
    assert "muted" in toast.lower()
    assert db.get_kv("trade_alert_enabled") == "off"

    # While muted, 15m tick does not send
    app.state.trade_alert_flat_since = t0
    app.state.latest_heartbeats["XAUUSD"] = (t0 + 900, _make_hb("XAUUSD", 4122.88))
    app.state.latest_heartbeats["BTCUSD"] = (t0 + 900, _make_hb("BTCUSD", 74731.2))
    assert trade_alert_tick(app, tg, now=t0 + 900) is False
    assert len(tg.sent) == 0

    # Re-enable via /alert on
    reply_on = handle_command("/alert on", app)
    assert "🟢 ON (every 15m when flat)" in reply_on[0]
    assert db.get_kv("trade_alert_enabled") == "on"


def test_format_idle_trade_alert_layout_rules(tmp_path):
    app, _, _ = _make_app(tmp_path)
    t0 = 1_700_000_000.0
    app.state.latest_heartbeats = {
        "XAUUSD": (t0, _make_hb("XAUUSD", 4122.88)),
        "BTCUSD": (t0, _make_hb("BTCUSD", 74731.2)),
    }
    text, _ = format_idle_trade_alert(app, idle_seconds=900, now=t0)
    parts = text.split("\n\n", 1)
    assert len(parts) == 2
    assert parts[0].startswith("🔔 Trade Alert — No Active Trade")
    assert "Asset" in parts[1] and "───" in parts[1]
