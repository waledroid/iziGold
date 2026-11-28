"""Forming-bar merge + lightweight text /chart reply (no matplotlib PNGs on VPS)."""
import asyncio
import types

import pytest

from app.chart_cmd import merge_forming_bar
from app.models import Candle
from app.telegram import TelegramClient


def _candles(n=120, start_t=1000, step=300, base=4000.0):
    out = []
    for i in range(n):
        o = base + i
        out.append(Candle(t=start_t + i * step, o=o, h=o + 2, l=o - 2,
                          c=o + 1, v=10))
    return out


def _hb(bar_t, o=5000.0, h=5002.0, l=4998.0, c=5001.0):
    return types.SimpleNamespace(bar_t=bar_t, bar_o=o, bar_h=h, bar_l=l,
                                 bar_c=c, symbol="XAUUSD", positions=[])


def test_merge_appends_newer_forming_bar():
    candles = _candles(5)
    merged = merge_forming_bar(candles, _hb(candles[-1].t + 300))
    assert len(merged) == 6
    assert merged[-1].c == 5001.0
    assert len(candles) == 5


def test_merge_replaces_same_bar():
    candles = _candles(5)
    merged = merge_forming_bar(candles, _hb(candles[-1].t))
    assert len(merged) == 5
    assert merged[-1].c == 5001.0


def test_merge_noop_when_bar_t_zero_or_missing():
    candles = _candles(5)
    assert merge_forming_bar(candles, _hb(0)) is candles
    assert merge_forming_bar(candles, types.SimpleNamespace()) is candles


def test_merge_noop_when_older_than_last_closed():
    candles = _candles(5)
    assert merge_forming_bar(candles, _hb(candles[-1].t - 300)) is candles


def test_merge_noop_when_prices_zero():
    candles = _candles(5)
    assert merge_forming_bar(
        candles, _hb(candles[-1].t + 300, o=0.0, h=0.0, l=0.0, c=0.0)) is candles


def test_merge_noop_on_empty_candles():
    assert merge_forming_bar([], _hb(1000)) == []


def test_heartbeat_model_accepts_old_and_new_payloads():
    from app.models import HeartbeatRequest
    old = HeartbeatRequest(equity=1.0, balance=1.0, floating_pl=0.0)
    assert old.bar_t == 0 and old.bar_o == 0.0
    new = HeartbeatRequest(equity=1.0, balance=1.0, floating_pl=0.0,
                           bar_t=123, bar_o=1.0, bar_h=2.0, bar_l=0.5,
                           bar_c=1.5)
    assert new.bar_t == 123 and new.bar_c == 1.5


def test_send_chart_snapshot_sends_text_with_miniapp_button(monkeypatch):
    from app.config import settings
    from app.tg.service import send_chart_snapshot

    monkeypatch.setattr(settings, "miniapp_public_url", "https://charts.example.com")
    sent = []

    def transport(method, payload, files=None):
        sent.append((method, payload, files))
        return {"ok": True, "result": {"message_id": 1}}

    candles = _candles(10)
    app = types.SimpleNamespace(
        state=types.SimpleNamespace(
            telegram=TelegramClient("tok", "555", transport=transport),
            candles_by_series={("XAUUSD", "M15"): candles},
            recent_candles={"symbol": "XAUUSD", "timeframe": "M15", "candles": candles},
            latest_heartbeats={},
            latest_heartbeat=None,
            db=types.SimpleNamespace(get_kv=lambda k: "", get_profile=lambda: {}),
        )
    )
    asyncio.run(send_chart_snapshot(app, target_symbol="XAUUSD", target_tf="M15"))
    assert len(sent) == 1
    method, payload, files = sent[0]
    assert method == "sendMessage"
    assert files is None
    assert "XAUUSD" in payload["text"]
    assert "charts.example.com" in str(payload.get("reply_markup", ""))
