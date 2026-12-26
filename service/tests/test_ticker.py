"""Live ticker state machine: flat→open posts once, open edits in place
(only on change, throttled), flat again freezes with CLOSED."""
import time
import types

import pytest

from app.telegram import TelegramClient
from app.ticker import TICKER_MIN_EDIT_S, TickerState, format_ticker, ticker_tick


@pytest.fixture(autouse=True)
def _no_miniapp_url_by_default(monkeypatch):
    """MINIAPP_PUBLIC_URL may be set in the developer's real .env (it drives
    the live ngrok tunnel) -- tests must not depend on that machine-local
    state. Default it off; tests that specifically cover the button-present
    path opt back in with their own monkeypatch.setattr."""
    from app.config import settings
    monkeypatch.setattr(settings, "miniapp_public_url", "")


class FakeTransport:
    def __init__(self):
        self.calls = []
        self.next_message_id = 100

    def __call__(self, method, payload, files=None):
        self.calls.append((method, payload, files))
        if method == "sendMessage":
            self.next_message_id += 1
            return {"ok": True, "result": {"message_id": self.next_message_id}}
        return {"ok": True}

    def of(self, method):
        return [c for c in self.calls if c[0] == method]


class _Db:
    def __init__(self, channel_id=""):
        self._channel = channel_id

    def exec_mode(self):
        return "auto"

    def get_kv(self, key):
        return self._channel if key == "channel_id" else None


def _pos(direction="SELL", lots=0.02, price=4391.60, profit=54.02):
    return types.SimpleNamespace(ticket=1, direction=direction, lots=lots,
                                 open_price=price, sl=0.0, profit=profit)


def _hb(positions):
    return types.SimpleNamespace(equity=4785.18, floating_pl=65.40,
                                 positions=positions)


def _app(channel_id=""):
    transport = FakeTransport()
    tg = TelegramClient("tok", "555", transport=transport)
    app = types.SimpleNamespace(state=types.SimpleNamespace(
        telegram=tg, db=_Db(channel_id), ticker=TickerState()))
    return app, transport


def test_flat_heartbeats_send_nothing():
    app, t = _app()
    ticker_tick(app, _hb([]), now=1000.0)
    assert t.calls == []


def test_open_posts_one_live_message_and_remembers_id():
    app, t = _app()
    ticker_tick(app, _hb([_pos()]), now=1000.0)
    sends = t.of("sendMessage")
    assert len(sends) == 1
    assert "LIVE" in sends[0][1]["text"]
    assert "SELL 0.02 @ 4391.6" in sends[0][1]["text"]
    assert "reply_markup" not in sends[0][1]
    assert app.state.ticker.owner_msg_id == 101


def test_open_again_same_text_does_not_edit():
    app, t = _app()
    ticker_tick(app, _hb([_pos()]), now=1000.0)
    ticker_tick(app, _hb([_pos()]), now=1000.0 + TICKER_MIN_EDIT_S + 1)
    assert t.of("editMessageText") == []


def test_open_again_changed_text_edits_in_place():
    app, t = _app()
    ticker_tick(app, _hb([_pos(profit=54.02)]), now=1000.0)
    ticker_tick(app, _hb([_pos(profit=60.00)]),
                now=1000.0 + TICKER_MIN_EDIT_S + 1)
    edits = t.of("editMessageText")
    assert len(edits) == 1
    assert edits[0][1]["message_id"] == 101
    assert "60.00" in edits[0][1]["text"]


def test_edit_throttled_below_min_interval():
    app, t = _app()
    ticker_tick(app, _hb([_pos(profit=54.02)]), now=1000.0)
    ticker_tick(app, _hb([_pos(profit=60.00)]), now=1000.0 + 1)
    assert t.of("editMessageText") == []


def test_close_freezes_message_and_resets_state():
    app, t = _app()
    ticker_tick(app, _hb([_pos()]), now=1000.0)
    ticker_tick(app, _hb([]), now=1000.0 + TICKER_MIN_EDIT_S + 1)
    edits = t.of("editMessageText")
    assert len(edits) == 1
    assert "CLOSED" in edits[0][1]["text"]
    assert app.state.ticker.owner_msg_id is None
    # a fresh cycle later posts a brand-new message
    ticker_tick(app, _hb([_pos()]), now=2000.0)
    assert len(t.of("sendMessage")) == 2


def test_close_edit_is_never_throttled():
    app, t = _app()
    ticker_tick(app, _hb([_pos()]), now=1000.0)
    ticker_tick(app, _hb([]), now=1000.5)     # < TICKER_MIN_EDIT_S later
    assert len(t.of("editMessageText")) == 1


def test_channel_gets_redacted_variant():
    app, t = _app(channel_id="-1001234")
    ticker_tick(app, _hb([_pos()]), now=1000.0)
    sends = t.of("sendMessage")
    assert len(sends) == 2
    assert sends[0][1]["chat_id"] == "555"        # owner first
    assert sends[1][1]["chat_id"] == "-1001234"
    assert "Equity" in sends[0][1]["text"]
    assert "Equity" not in sends[1][1]["text"]    # privacy filter
    assert "4785.18" not in sends[1][1]["text"]
    assert "+$65.40" in sends[1][1]["text"]       # floating stays


def test_telegram_none_is_safe():
    app, _ = _app()
    app.state.telegram = None
    ticker_tick(app, _hb([_pos()]), now=1000.0)   # must not raise


def test_send_failure_keeps_state_clean_for_retry():
    app, t = _app()
    t.__call__ = None  # not used; replace transport wholesale below
    app.state.telegram = TelegramClient(
        "tok", "555", transport=lambda m, p, f=None: None)
    ticker_tick(app, _hb([_pos()]), now=1000.0)
    assert app.state.ticker.owner_msg_id is None  # next tick retries open


def test_format_ticker_closed_footer():
    text = format_ticker(_hb([_pos()]), "auto", "14:32:05", closed=True)
    assert text.startswith("📊 SELL - CLOSED @ 14:32:05")
    assert "Entry" in text
    assert "base    " in text
    assert "Equity" not in text
    assert "basket" not in text

    text2 = format_ticker(
        _hb([_pos()]), "auto", "14:32:05", closed=True,
        exit_reason="Manual Close", exit_price=42153.48, final_pl=107.32,
    )
    assert "+$107.32" in text2
    assert "Reason" in text2
    assert "Manual Close" in text2
    assert "Exit" not in text2


def test_close_with_previous_parameter_snapshots_prior_open():
    """Close branch must use prior open snapshot when previous parameter provided."""
    app, t = _app()
    prior_pos = _pos(profit=100.00)
    prior_hb = _hb([prior_pos])
    prior_ts = 1000.0

    # Open the trade with initial state
    ticker_tick(app, prior_hb, now=prior_ts)
    assert app.state.ticker.owner_msg_id == 101

    # Close the trade, passing the prior state via previous parameter
    flat_hb = _hb([])  # now flat
    ticker_tick(app, flat_hb, now=prior_ts + 100,
                previous=(prior_ts, prior_hb))

    # Verify the frozen CLOSED message contains the prior position data
    edits = t.of("editMessageText")
    assert len(edits) == 1
    closed_text = edits[0][1]["text"]
    assert "CLOSED" in closed_text
    assert "Entry" in closed_text
    assert "4391.6" in closed_text
    assert "base    0.02" in closed_text  # prior position visible
    assert "100.00" in closed_text  # prior profit visible


def test_open_to_open_edit_failure_retries():
    """Open→open: failed edit leaves state unchanged so next tick retries."""
    app, t = _app()

    # First open posts successfully
    ticker_tick(app, _hb([_pos(profit=54.02)]), now=1000.0)
    assert app.state.ticker.owner_msg_id == 101
    initial_text = app.state.ticker.owner_text

    # Second call: change data but make edit fail (transport returns None/falsy ok)
    class FailingTransport:
        def __init__(self):
            self.calls = []
            self.next_message_id = 101

        def __call__(self, method, payload, files=None):
            self.calls.append((method, payload, files))
            if method == "sendMessage":
                self.next_message_id += 1
                return {"ok": True, "result": {"message_id": self.next_message_id}}
            elif method == "editMessageText":
                # Simulate failure: return None or {"ok": False}
                return None
            return {"ok": True}

    failing_transport = FailingTransport()
    app.state.telegram = TelegramClient("tok", "555", transport=failing_transport)

    ticker_tick(app, _hb([_pos(profit=60.00)]), now=1000.0 + TICKER_MIN_EDIT_S + 1)

    # State should be unchanged after failed edit
    assert app.state.ticker.owner_text == initial_text
    # Try again: this time edit succeeds (new app/transport)
    success_transport = FakeTransport()
    app.state.telegram = TelegramClient("tok", "555", transport=success_transport)
    ticker_tick(app, _hb([_pos(profit=60.00)]), now=1000.0 + TICKER_MIN_EDIT_S * 2 + 2)

    # Now the edit should have succeeded and text updated
    assert "60.00" in app.state.ticker.owner_text


def test_open_posts_live_chart_button_when_url_set(monkeypatch):
    from app.config import settings
    monkeypatch.setattr(settings, "miniapp_public_url",
                        "https://tribute-obscurity-monday.ngrok-free.dev")
    app, t = _app()
    ticker_tick(app, _hb([_pos()]), now=1000.0)
    sends = t.of("sendMessage")
    assert len(sends) == 1
    markup = sends[0][1]["reply_markup"]
    assert markup == {"inline_keyboard": [[
        {"text": "Live",
         "web_app": {"url": "https://tribute-obscurity-monday.ngrok-free.dev"}}
    ]]}


def test_open_posts_no_button_when_url_unset(monkeypatch):
    from app.config import settings
    monkeypatch.setattr(settings, "miniapp_public_url", "")
    app, t = _app()
    ticker_tick(app, _hb([_pos()]), now=1000.0)
    sends = t.of("sendMessage")
    assert "reply_markup" not in sends[0][1]


def test_channel_ticker_copy_never_has_markup_even_when_url_set(monkeypatch):
    from app.config import settings
    monkeypatch.setattr(settings, "miniapp_public_url",
                        "https://tribute-obscurity-monday.ngrok-free.dev")
    app, t = _app(channel_id="-1001234")
    ticker_tick(app, _hb([_pos()]), now=1000.0)
    sends = t.of("sendMessage")
    assert len(sends) == 2
    assert sends[0][1]["chat_id"] == "555"        # owner: has the button
    assert "reply_markup" in sends[0][1]
    assert sends[1][1]["chat_id"] == "-1001234"   # channel: never a button
    assert "reply_markup" not in sends[1][1]


def test_heartbeat_endpoint_triggers_ticker(tmp_path, monkeypatch):
    """Integration: /heartbeat with positions posts a LIVE message without
    delaying the response; flat heartbeats post nothing."""
    import importlib

    monkeypatch.setenv("FORECASTER", "fake")
    monkeypatch.setenv("DB_PATH", str(tmp_path / "tick.db"))
    from fastapi.testclient import TestClient

    from app import config, main
    importlib.reload(config)
    importlib.reload(main)
    with TestClient(main.app) as client:
        transport = FakeTransport()
        main.app.state.telegram = TelegramClient("tok", "555",
                                                 transport=transport)
        hb = {"equity": 4785.18, "balance": 4719.78, "floating_pl": 65.40,
              "positions": [{"ticket": 1, "direction": "SELL", "lots": 0.02,
                             "open_price": 4391.60, "sl": 4400.0,
                             "profit": 54.02}],
              "kill_switch": False, "hwm": 4800.0, "exposure_min": 5,
              "window_open": True, "spread_points": 25.0,
              "active_strategy": "izi5"}
        r = client.post("/heartbeat", json=hb)
        assert r.status_code == 200
        assert r.json()["command"] is None      # response shape unchanged
        for _ in range(40):                      # ticker runs in background
            if transport.of("sendMessage"):
                break
            time.sleep(0.05)
        sends = transport.of("sendMessage")
        assert len(sends) == 1 and "LIVE" in sends[0][1]["text"]


def test_channel_ticker_carries_direct_link_line_when_configured(monkeypatch):
    """Channel copies can't carry web_app buttons — they get a tap link line
    (BotFather direct link preferred), placed above the timestamp so the
    unchanged-body check keeps working; owner text does not get the line."""
    from app import config
    monkeypatch.setattr(config.settings, "miniapp_direct_link",
                        "https://t.me/bot/chart", raising=False)
    monkeypatch.setattr(config.settings, "miniapp_public_url",
                        "https://x.example", raising=False)
    from app.ticker import format_ticker
    hb = types.SimpleNamespace(equity=1.0, floating_pl=0.0, positions=[
        types.SimpleNamespace(direction="SELL", lots=0.05, open_price=4000.0,
                              profit=1.0)])
    chan = format_ticker(hb, "auto", "10:00:00", redacted=True)
    owner = format_ticker(hb, "auto", "10:00:00")
    assert "📈 Live chart: https://t.me/bot/chart" in chan
    assert chan.rstrip().endswith("updated 10:00:00")     # link above timestamp
    assert "Live chart" not in owner
    closed = format_ticker(hb, "auto", "10:00:00", closed=True, redacted=True)
    assert "Live chart" not in closed


# ---------------------------------------------------------------------------
# restart persistence: a mid-trade restart must RESUME the LIVE message
# (2026-08-17: three deploys during one BUY produced three LIVE messages)
# ---------------------------------------------------------------------------

def _persist_app(db):
    """App with a REAL kv-backed db so persistence round-trips."""
    transport = FakeTransport()
    tg = TelegramClient("tok", "555", transport=transport)
    from app.ticker import load_ticker_state
    app = types.SimpleNamespace(state=types.SimpleNamespace(
        telegram=tg, db=db, ticker=None))
    app.state.ticker = load_ticker_state(app)
    return app, transport


def test_restart_mid_trade_resumes_same_live_message(tmp_path):
    from app.db import SignalDb
    from app.ticker import load_ticker_state
    db = SignalDb(str(tmp_path / "persist.db"))
    app, t = _persist_app(db)
    ticker_tick(app, _hb([_pos(profit=10.0)]), now=1000.0)
    assert len(t.of("sendMessage")) == 1
    live_id = app.state.ticker.owner_msg_id

    # --- simulate a service restart: fresh process, same db ---
    app2, t2 = _persist_app(db)
    assert app2.state.ticker.owner_msg_id == live_id      # resumed, not None
    ticker_tick(app2, _hb([_pos(profit=25.0)]),
                now=1000.0 + TICKER_MIN_EDIT_S + 1)
    assert t2.of("sendMessage") == []                     # NO second LIVE post
    edits = t2.of("editMessageText")
    assert len(edits) == 1 and edits[0][1]["message_id"] == live_id


def test_close_clears_persisted_state_so_next_trade_posts_fresh(tmp_path):
    from app.db import SignalDb
    db = SignalDb(str(tmp_path / "persist2.db"))
    app, t = _persist_app(db)
    ticker_tick(app, _hb([_pos()]), now=1000.0)
    ticker_tick(app, _hb([]), now=1000.0 + TICKER_MIN_EDIT_S + 1)   # close
    app2, t2 = _persist_app(db)                       # restart after close
    assert app2.state.ticker.owner_msg_id is None
    ticker_tick(app2, _hb([_pos()]), now=3000.0)
    assert len(t2.of("sendMessage")) == 1             # a NEW cycle posts fresh


def test_deleted_live_message_is_forgotten_and_reposted(tmp_path):
    """If the persisted message was deleted server-side, the edit fails with
    'message to edit not found' -> forget it and post a fresh LIVE next
    tick instead of editing a ghost forever."""
    from app.db import SignalDb
    db = SignalDb(str(tmp_path / "persist3.db"))
    app, t = _persist_app(db)
    ticker_tick(app, _hb([_pos(profit=10.0)]), now=1000.0)

    class GhostTransport(FakeTransport):
        def __call__(self, method, payload, files=None):
            self.calls.append((method, payload, files))
            if method == "editMessageText":
                return {"ok": False, "description": "Bad Request: message to edit not found"}
            self.next_message_id += 1
            return {"ok": True, "result": {"message_id": self.next_message_id}}

    gt = GhostTransport()
    app.state.telegram = TelegramClient("tok", "555", transport=gt)
    ticker_tick(app, _hb([_pos(profit=30.0)]), now=1000.0 + TICKER_MIN_EDIT_S + 1)
    assert app.state.ticker.owner_msg_id is None          # forgotten
    ticker_tick(app, _hb([_pos(profit=30.0)]), now=1000.0 + 2 * TICKER_MIN_EDIT_S + 2)
    assert len(gt.of("sendMessage")) == 1                 # reposted fresh


def test_format_ticker_no_duplicate_floating_and_market_logo():
    hb_xau = types.SimpleNamespace(
        symbol="XAUUSD",
        equity=4108.65,
        floating_pl=7.20,
        positions=[_pos(direction="SELL", lots=0.03, price=4125.19, profit=7.20)],
    )
    txt_xau = format_ticker(hb_xau, "auto", "07:45:00")
    assert txt_xau.startswith("🥇 LIVE — SELL basket (auto)")
    assert "Floating" not in txt_xau
    assert txt_xau.count("+$7.20") == 1
    assert "SELL 0.03 @ 4125.19" in txt_xau

    hb_btc_pyr = types.SimpleNamespace(
        symbol="BTCUSD",
        equity=4120.00,
        floating_pl=10.50,
        positions=[
            _pos(direction="BUY", lots=0.03, price=74500.0, profit=8.00),
            _pos(direction="BUY", lots=0.01, price=74800.0, profit=2.50),
        ],
    )
    txt_btc = format_ticker(hb_btc_pyr, "auto", "07:46:00")
    assert txt_btc.startswith("₿ LIVE — BUY basket (auto)")
    assert "🔺 ADD #1 0.01 @ 74800" in txt_btc
    assert "Total P/L" in txt_btc
    assert "+$10.50" in txt_btc


def test_entry_photo_ticker_edits_caption_in_place_with_pyramid_adds():
    from app.ticker import bind_entry_photo_ticker
    from app.trade_report import _trade_caption

    app, t = _app()
    base_cap = _trade_caption(
        "open", "SELL", 0.03, 4125.19, "same SELL wave of 09:15 re-entry", 0.0,
        symbol="XAUUSD", strategy_id="iziGold15", sl=4139.94,
    )
    assert base_cap.startswith("🥇 🔴 Same SELL wave of 09:15 re-entry")

    hb1 = types.SimpleNamespace(
        symbol="XAUUSD",
        equity=4102.18,
        floating_pl=0.45,
        positions=[_pos(direction="SELL", lots=0.03, price=4125.19, profit=0.45)],
    )
    initial_full = f"{base_cap}\n\n{format_ticker(hb1, 'auto', '09:15:05')}"
    bind_entry_photo_ticker(app, "XAUUSD", msg_id=501, trade_id=42,
                            base_caption=base_cap, full_caption=initial_full)

    # Next heartbeat with pyramid add edits the photo caption in-place (no new sendMessage!)
    hb2 = types.SimpleNamespace(
        symbol="XAUUSD",
        equity=4112.00,
        floating_pl=9.50,
        positions=[
            _pos(direction="SELL", lots=0.03, price=4125.19, profit=7.50),
            _pos(direction="SELL", lots=0.01, price=4120.00, profit=2.00),
        ],
    )
    ticker_tick(app, hb2, now=time.time() + TICKER_MIN_EDIT_S + 2)
    assert t.of("sendMessage") == []
    cap_edits = t.of("editMessageCaption")
    assert len(cap_edits) == 1
    edited_caption = cap_edits[0][1]["caption"]
    assert "🥇 🔴 Same SELL wave of 09:15 re-entry" in edited_caption
    assert "🥇 LIVE — SELL basket (auto)" in edited_caption
    assert "🔺 ADD #1 0.01 @ 4120" in edited_caption
    assert "Total P/L" in edited_caption


def test_refresh_ticker_on_add_and_leg_close_zero_delay():
    from app.ticker import bind_entry_photo_ticker, refresh_ticker_on_add, refresh_ticker_on_leg_close
    from app.trade_report import _trade_caption

    app, t = _app()
    base_cap = _trade_caption(
        "open", "SELL", 0.03, 4125.19, "signal SELL", 0.0,
        symbol="XAUUSD", strategy_id="iziGold15", sl=4135.19,
    )
    p0 = types.SimpleNamespace(ticket=100, direction="SELL", lots=0.03, open_price=4125.19, sl=4135.19, profit=2.0, symbol="XAUUSD")
    hb0 = types.SimpleNamespace(symbol="XAUUSD", equity=4105.0, floating_pl=2.0, positions=[p0])
    app.state.latest_heartbeats = {"XAUUSD": (time.time(), hb0)}
    initial_full = f"{base_cap}\n\n{format_ticker(hb0, 'auto', '09:15:05')}"
    bind_entry_photo_ticker(app, "XAUUSD", msg_id=601, trade_id=50,
                            base_caption=base_cap, full_caption=initial_full)

    # 1. Pyramid Add #1 (0.10 lots) arrives immediately (<1s later)
    ev_add1 = types.SimpleNamespace(
        symbol="XAUUSD", event="add", direction="SELL", lots=0.10,
        price=4123.50, sl=4125.19, ticket=101,
    )
    refresh_ticker_on_add(app, ev_add1, now=time.time() + 0.5)
    cap_edits = t.of("editMessageCaption")
    assert len(cap_edits) == 1
    assert "🔺 ADD #1 0.1 @ 4123.5" in cap_edits[-1][1]["caption"]

    # 2. Pyramid Add #2 (0.10 lots) arrives immediately
    ev_add2 = types.SimpleNamespace(
        symbol="XAUUSD", event="add", direction="SELL", lots=0.10,
        price=4121.80, sl=4123.50, ticket=102,
    )
    refresh_ticker_on_add(app, ev_add2, now=time.time() + 1.0)
    cap_edits = t.of("editMessageCaption")
    assert len(cap_edits) == 2
    assert "🔺 ADD #1 0.1 @ 4123.5" in cap_edits[-1][1]["caption"]
    assert "🔺 ADD #2 0.1 @ 4121.8" in cap_edits[-1][1]["caption"]

    # 3. 0.50 ATR harvest (or internal SL) closes Add #2 and Add #1 (final=False), retaining 0.03
    ev_close2 = types.SimpleNamespace(symbol="XAUUSD", event="close", ticket=102, final=False)
    refresh_ticker_on_leg_close(app, ev_close2, now=time.time() + 1.2)
    ev_close1 = types.SimpleNamespace(symbol="XAUUSD", event="close", ticket=101, final=False)
    refresh_ticker_on_leg_close(app, ev_close1, now=time.time() + 1.3)
    cap_edits = t.of("editMessageCaption")
    assert len(cap_edits) == 4
    final_live_cap = cap_edits[-1][1]["caption"]
    assert "🔺 ADD #" not in final_live_cap
    assert "SELL 0.03 @ 4125.19" in final_live_cap


def test_flat_heartbeat_before_trade_close_still_sends_one_message():
    """Even if a flat heartbeat freezes the LIVE card before /trade-event close arrives,
    close_ticker_on_trade_close edits that exact same message in-place (strictly 1 message)."""
    import types
    from app.ticker import close_ticker_on_trade_close

    app, t = _app()
    open_hb = _hb([_pos(direction="SELL", lots=0.03, price=43399.4, profit=95.0)])
    open_hb.symbol = "BTCUSD"
    ticker_tick(app, open_hb, now=2000.0)
    assert len(t.of("sendMessage")) == 1

    # Flat heartbeat arrives BEFORE /trade-event close
    flat_hb = _hb([])
    flat_hb.symbol = "BTCUSD"
    ticker_tick(app, flat_hb, now=2010.0, previous=(2000.0, open_hb))
    assert len(t.of("sendMessage")) == 1
    assert len(t.of("editMessageText")) == 1

    # 0.5s later /trade-event close arrives with exact realized P/L & exit reason
    ev_close = types.SimpleNamespace(
        symbol="BTCUSD", event="close", direction="SELL",
        lots=0.03, price=42153.48, profit=107.32, reason="remote exit", final=True,
    )
    close_ticker_on_trade_close(
        app, ev_close, total_profit=107.32, exit_reason="Manual Close", now=2010.5
    )

    # Strictly 1 sendMessage total; second edit updated the exact same message with final P/L & reason
    assert len(t.of("sendMessage")) == 1
    edits = t.of("editMessageText")
    assert len(edits) == 2
    assert edits[0][1]["message_id"] == edits[1][1]["message_id"]
    final_txt = edits[1][1]["text"]
    assert "₿ 📊 SELL - CLOSED @" in final_txt
    assert "Entry" in final_txt
    assert "base    0.03" in final_txt
    assert "+$107.32" in final_txt
    assert "Reason" in final_txt
    assert "Manual Close" in final_txt
    assert "Equity" not in final_txt


def test_concurrent_open_and_heartbeat_never_sends_duplicate_live_card():
    """Simultaneous /trade-event open and /heartbeat worker threads must serialize
    via _symbol_lock so strictly 1 LIVE Telegram message is ever sent."""
    import threading
    import time
    import types
    from app.ticker import refresh_ticker_on_open

    app, t = _app()
    orig_send = app.state.telegram.send_message

    def slow_send(*args, **kwargs):
        time.sleep(0.15)
        return orig_send(*args, **kwargs)

    app.state.telegram.send_message = slow_send

    ev_open = types.SimpleNamespace(
        symbol="XAUUSD", event="open", direction="SELL",
        lots=0.03, price=3771.29, sl=3782.78, ticket=2158469553,
    )
    hb = _hb([_pos(direction="SELL", lots=0.03, price=3771.29, profit=-1.41)])
    hb.symbol = "XAUUSD"

    barrier = threading.Barrier(2)

    def run_open():
        barrier.wait()
        refresh_ticker_on_open(app, ev_open, now=3000.0)

    def run_hb():
        barrier.wait()
        ticker_tick(app, hb, now=3000.05)

    th1 = threading.Thread(target=run_open)
    th2 = threading.Thread(target=run_hb)
    th1.start()
    th2.start()
    th1.join(timeout=5.0)
    th2.join(timeout=5.0)

    assert len(t.of("sendMessage")) == 1




