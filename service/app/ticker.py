"""Live trade ticker: one self-editing Telegram message per trade cycle.

Driven from /heartbeat (positions/equity/floating arrive every ~5 s).
State is in-memory only (app.state.ticker) — after a service restart the
first open-position heartbeat simply starts a fresh LIVE message and the
old one stops updating. Every Telegram call is fail-open: a failed send
or edit is dropped and the next heartbeat retries naturally.
"""
import sqlite3
import threading
import time
from dataclasses import dataclass

TICKER_MIN_EDIT_S = 5
_LOCKS_GUARD = threading.Lock()


def _symbol_lock(app, symbol: str) -> threading.RLock:
    """Return a per-(app, symbol) re-entrant lock so concurrent worker threads
    (/trade-event open vs /heartbeat) can never race to send duplicate LIVE cards."""
    sym = (symbol or "XAUUSD").upper()
    with _LOCKS_GUARD:
        locks = getattr(app.state, "ticker_locks", None)
        if not isinstance(locks, dict):
            locks = {}
            app.state.ticker_locks = locks
        lock = locks.get(sym)
        if lock is None:
            lock = threading.RLock()
            locks[sym] = lock
        return lock


def _live_chart_kb() -> dict | None:
    """Inline web_app button opening the mini app, or None when no public
    URL is configured. Owner-only (see ticker_tick) -- the channel ticker
    copy must stay markup-free (structural no-markup rule).

    Imports settings lazily (not at module level) so tests that
    importlib.reload(app.config) without also reloading this module still
    see the current value -- same convention as telegram.py's /config
    handler."""
    from app.config import settings
    if not settings.miniapp_public_url:
        return None
    return {"inline_keyboard": [[
        {"text": "Live", "web_app": {"url": settings.miniapp_public_url}}
    ]]}


@dataclass
class TickerState:
    owner_msg_id: int | None = None
    owner_text: str = ""
    channel_msg_id: int | None = None
    channel_text: str = ""
    last_edit_ts: float = 0.0
    is_photo: bool = False
    trade_id: int = 0
    base_caption: str = ""


def _money(x: float) -> str:
    return f"{'+' if x >= 0 else '-'}${abs(x):,.2f}"


def _channel_chart_link() -> str:
    """Tap-to-open link for channel copies (web_app buttons are private-chat
    only). Prefers the BotFather direct link; empty when nothing configured."""
    from app.config import settings
    return settings.miniapp_direct_link or settings.miniapp_public_url or ""


def format_ticker(hb, mode: str, ts_str: str, closed=False,
                  redacted=False, *, exit_reason: str = "",
                  exit_price: float = 0.0,
                  final_pl: float | None = None) -> str:
    from app.tg.formatters import format_kv_table
    pos_list = list(getattr(hb, "positions", None) or [])
    direction = (
        pos_list[0].direction if pos_list
        else getattr(hb, "direction", "?") or "?"
    )
    sym = getattr(hb, "symbol", "") or ""
    logo = "₿" if "BTC" in sym.upper() else "🥇"
    if closed:
        head_line = f"{logo} 📊 {direction} - CLOSED @ {ts_str}" if sym else f"📊 {direction} - CLOSED @ {ts_str}"
        shown_pl = final_pl if final_pl is not None else getattr(hb, "floating_pl", 0.0)
        pairs = []
        if pos_list:
            p0 = pos_list[0]
            pairs.append(("Entry", f"{p0.open_price:g}"))
            if len(pos_list) == 1:
                leg_pl = final_pl if final_pl is not None else p0.profit
                pairs.append((f"base    {p0.lots:g}", _money(leg_pl)))
            else:
                pairs.append((f"base    {p0.lots:g}", _money(p0.profit)))
                for idx, p in enumerate(pos_list[1:], start=1):
                    pairs.append((f"add #{idx}  {p.lots:g}", _money(p.profit)))
                if final_pl is not None:
                    pairs.append(("Total P/L", _money(shown_pl)))
        else:
            pairs.append(("Total P/L", _money(shown_pl)))
        if exit_reason:
            pairs.append(("Reason", exit_reason))
        return "\n".join([head_line, "", format_kv_table(pairs, "Metric", "Value")]).strip()

    head = f"{logo} LIVE"
    head_line = f"{head} — {direction} basket ({mode})"

    pairs = []
    if not redacted and float(getattr(hb, "equity", 0.0) or 0.0) > 0:
        pairs.append(("Equity", f"${hb.equity:,.2f}"))

    shown_pl = getattr(hb, "floating_pl", 0.0)
    if len(pos_list) == 1:
        p = pos_list[0]
        leg_pl = p.profit
        if redacted and abs(float(getattr(hb, "floating_pl", 0.0) or 0.0) - float(getattr(p, "profit", 0.0) or 0.0)) >= 0.005:
            pairs.append(("Floating", _money(hb.floating_pl)))
        pairs.append((f"{p.direction} {p.lots:g} @ {p.open_price:g}", _money(leg_pl)))
    elif len(pos_list) > 1:
        p0 = pos_list[0]
        pairs.append((f"{p0.direction} {p0.lots:g} @ {p0.open_price:g}", _money(p0.profit)))
        for idx, p in enumerate(pos_list[1:], start=1):
            pairs.append((f"🔺 ADD #{idx} {p.lots:g} @ {p.open_price:g}", _money(p.profit)))
        pairs.append(("Total P/L", _money(shown_pl)))
    else:
        pairs.append(("Floating", _money(shown_pl)))

    lines = [head_line, "", format_kv_table(pairs, "Metric", "Value"), ""]
    if redacted:
        # channel copies can't carry buttons — give members a tap link;
        # placed ABOVE the timestamp so _body()'s last-line strip still works
        link = _channel_chart_link()
        if link:
            lines.append(f"📈 Live chart: {link}")
    lines.append(f"updated {ts_str}")
    return "\n".join(lines).strip()


def _channel_id(app) -> str | None:
    try:
        return app.state.db.get_kv("channel_id") or None
    except Exception:
        return None


# --- restart persistence -----------------------------------------------
# The LIVE message ids live in the db kv store so a service restart
# mid-trade RESUMES editing the same Telegram message instead of posting a
# second one (2026-08-17: three deploys during one BUY produced three LIVE
# messages). Only the ids + last text are persisted; the edit throttle
# clock is per-process and simply restarts.
_KV_OWNER = "ticker_owner_msg_id"
_KV_OWNER_TEXT = "ticker_owner_text"
_KV_CHANNEL = "ticker_channel_msg_id"
_KV_CHANNEL_TEXT = "ticker_channel_text"


def _kv_keys(symbol: str = "XAUUSD"):
    sym = (symbol or "XAUUSD").upper()
    if sym == "XAUUSD":
        return (
            _KV_OWNER,
            _KV_OWNER_TEXT,
            _KV_CHANNEL,
            _KV_CHANNEL_TEXT,
            "ticker_is_photo",
            "ticker_trade_id",
            "ticker_base_caption",
        )
    prefix = f"ticker_{sym.lower()}_"
    return (
        f"{prefix}owner_msg_id",
        f"{prefix}owner_text",
        f"{prefix}channel_msg_id",
        f"{prefix}channel_text",
        f"{prefix}is_photo",
        f"{prefix}trade_id",
        f"{prefix}base_caption",
    )


def _kv_write(app, pairs) -> None:
    """Write kv pairs on a SHORT-LIVED PRIVATE connection. ticker_tick runs
    in a worker thread (asyncio.to_thread) concurrently with request
    handlers using app.state.db's single shared sqlite connection; the
    sqlite3 module forbids simultaneous calls on one connection
    (`InterfaceError: bad parameter or other API misuse`), and SignalDb has
    no statement lock. A private connection sidesteps that entirely —
    SQLite's own file locking serializes the two connections. Writes are
    ≥5 s apart, so the open/close cost is irrelevant. Fail-open."""
    path = getattr(app.state, "ticker_db_path", None)   # resolved once at startup
    if not path:
        return
    try:
        conn = sqlite3.connect(path, timeout=2.0)
        try:
            for k, v in pairs:
                conn.execute(
                    "INSERT INTO kv (key, value) VALUES (?,?)"
                    " ON CONFLICT(key) DO UPDATE SET value=excluded.value", (k, v))
            conn.commit()
        finally:
            conn.close()
    except Exception:
        pass  # fail-open: persistence is a nicety, never a blocker


def _persist(app, st, symbol: str = "XAUUSD") -> None:
    k_owner, k_owner_text, k_chan, k_chan_text, k_photo, k_tid, k_base = _kv_keys(symbol)
    _kv_write(app, [(k_owner, str(st.owner_msg_id or "")),
                    (k_owner_text, st.owner_text or ""),
                    (k_chan, str(st.channel_msg_id or "")),
                    (k_chan_text, st.channel_text or ""),
                    (k_photo, "1" if getattr(st, "is_photo", False) else ""),
                    (k_tid, str(getattr(st, "trade_id", 0) or "")),
                    (k_base, getattr(st, "base_caption", "") or "")])


def _clear_persisted(app, symbol: str = "XAUUSD") -> None:
    _kv_write(app, [(k, "") for k in _kv_keys(symbol)])


def load_ticker_state(app, symbol: str = "XAUUSD") -> "TickerState":
    """Rebuild TickerState from the kv store at startup. Empty/absent → a
    fresh state (nothing to resume). Never raises."""
    st = TickerState()
    try:
        db = app.state.db
        # Capture the db file path ONCE, on the startup thread, for the
        # worker-thread writer (_kv_write) — it must never touch db.conn.
        try:
            app.state.ticker_db_path = db.conn.execute(
                "PRAGMA database_list").fetchone()[2]
        except Exception:
            app.state.ticker_db_path = None
        k_owner, k_owner_text, k_chan, k_chan_text, k_photo, k_tid, k_base = _kv_keys(symbol)
        owner = db.get_kv(k_owner)
        if owner:
            st.owner_msg_id = int(owner)
            st.owner_text = db.get_kv(k_owner_text) or ""
            st.is_photo = (db.get_kv(k_photo) == "1")
            tid_raw = db.get_kv(k_tid)
            st.trade_id = int(tid_raw) if tid_raw and tid_raw.isdigit() else 0
            st.base_caption = db.get_kv(k_base) or ""
            chan = db.get_kv(k_chan)
            if chan:
                st.channel_msg_id = int(chan)
                st.channel_text = db.get_kv(k_chan_text) or ""
    except Exception:
        return TickerState()
    return st


def _get_ticker_state(app, symbol: str) -> TickerState:
    sym = (symbol or "XAUUSD").upper()
    if not hasattr(app.state, "tickers") or not isinstance(app.state.tickers, dict):
        app.state.tickers = {}
    legacy_st = getattr(app.state, "ticker", None)
    if sym not in app.state.tickers:
        if (sym == "XAUUSD" or not app.state.tickers) and isinstance(legacy_st, TickerState):
            app.state.tickers[sym] = legacy_st
        else:
            app.state.tickers[sym] = load_ticker_state(app, sym)
    # Sync with legacy app.state.ticker if replaced directly in tests
    if sym == "XAUUSD" and isinstance(legacy_st, TickerState) and app.state.tickers[sym] is not legacy_st:
        app.state.tickers[sym] = legacy_st
    return app.state.tickers[sym]


def bind_entry_photo_ticker(app, symbol: str, msg_id: int, trade_id: int,
                            base_caption: str, full_caption: str) -> None:
    """Bind the Entry chart photo message as the live basket ticker so all
    subsequent basket updates and pyramid adds edit the Entry photo caption
    in-place instead of sending a second notification."""
    sym = (symbol or "XAUUSD").upper()
    with _symbol_lock(app, sym):
        st = _get_ticker_state(app, sym)
        tg = getattr(app.state, "telegram", None)
        if st.owner_msg_id is not None and st.owner_msg_id != msg_id and not st.is_photo and tg is not None:
            try:
                tg.delete_message(st.owner_msg_id)
            except Exception:
                pass
        st.owner_msg_id = msg_id
        st.owner_text = full_caption
        st.is_photo = True
        st.trade_id = trade_id
        st.base_caption = base_caption
        st.last_edit_ts = time.time()
        _persist(app, st, sym)


def _combine_photo_caption(base_caption: str, ticker_block: str) -> str:
    base = (base_caption or "").strip()
    if not base:
        return ticker_block
    combined = f"{base}\n\n{ticker_block}"
    return combined[:1024]


def ticker_tick(app, hb, now: float, previous=None) -> None:
    """One heartbeat's worth of ticker work. Sync (call via to_thread or
    directly in tests); never raises."""
    tg = getattr(app.state, "telegram", None)
    if tg is None:
        return
    sym = (getattr(hb, "symbol", "") or "XAUUSD").upper()
    with _symbol_lock(app, sym):
        _ticker_tick_locked(app, tg, sym, hb, now, previous)


def _ticker_tick_locked(app, tg, sym: str, hb, now: float, previous=None) -> None:
    st = _get_ticker_state(app, sym)
    ts_str = time.strftime("%H:%M:%S", time.localtime(now))
    try:
        mode = app.state.db.exec_mode()
    except Exception:
        mode = "?"
    cid = _channel_id(app)

    if hb.positions and st.owner_msg_id is None:
        # flat -> open: post the single interactive LIVE wave message immediately
        text = format_ticker(hb, mode, ts_str)
        try:
            sent = tg.send_message(text, reply_markup=_live_chart_kb())
        except Exception:
            sent = None
        msg_id = (sent or {}).get("result", {}).get("message_id")
        if msg_id is None:
            return  # retry the open on the next heartbeat
        st.owner_msg_id, st.owner_text = msg_id, text
        st.is_photo = False
        st.last_edit_ts = now
        if cid:
            ch_text = format_ticker(hb, mode, ts_str, redacted=True)
            try:
                ch_sent = tg.send_message_to(cid, ch_text)
            except Exception:
                ch_sent = None
            ch_id = (ch_sent or {}).get("result", {}).get("message_id")
            if ch_id is not None:
                st.channel_msg_id, st.channel_text = ch_id, ch_text
        _persist(app, st, sym)
        return

    if hb.positions and st.owner_msg_id is not None:
        # open -> open: silent in-place edit, throttled, only on change.
        # Bypass the throttle immediately whenever a pyramid add leg is added
        # so the Entry caption shows new pyramid adds with zero delay.
        ticker_block = format_ticker(hb, mode, ts_str)
        text = (_combine_photo_caption(st.base_caption, ticker_block)
                if getattr(st, "is_photo", False) else ticker_block)
        leg_changed = (text.count("🔺 ADD #") != (st.owner_text or "").count("🔺 ADD #"))
        if not leg_changed and (now - st.last_edit_ts < TICKER_MIN_EDIT_S):
            return
        if _body(text) == _body(st.owner_text):
            return
        try:
            if getattr(st, "is_photo", False) and hasattr(tg, "edit_caption"):
                from app.tg.keyboards import EXIT_NOW_KB
                kb_markup = EXIT_NOW_KB(getattr(st, "trade_id", 0) or 0)
                edit_result = tg.edit_caption(st.owner_msg_id, text, reply_markup=kb_markup)
            else:
                edit_result = tg.edit_message(st.owner_msg_id, text)
        except Exception:
            edit_result = None
        if (edit_result or {}).get("ok", False):
            st.owner_text = text
            st.last_edit_ts = now
        elif (edit_result or {}).get("ok") is False and \
                "message to edit not found" in str(edit_result).lower():
            # The persisted message was deleted (or the id is stale from a
            # different chat): forget it so the next tick posts a fresh
            # LIVE instead of editing a ghost forever.
            new_st = TickerState()
            app.state.tickers[sym] = new_st
            if sym == "XAUUSD" or not hasattr(app.state, "ticker"):
                app.state.ticker = new_st
            _clear_persisted(app, sym)
            return
        else:
            return  # retry on next tick if edit failed
        if cid and st.channel_msg_id is not None:
            ch_text = format_ticker(hb, mode, ts_str, redacted=True)
            try:
                ch_edit_result = tg.edit_message_to(cid, st.channel_msg_id, ch_text)
            except Exception:
                ch_edit_result = None
            if (ch_edit_result or {}).get("ok", False):
                st.channel_text = ch_text
        _persist(app, st, sym)
        return

    if not hb.positions and st.owner_msg_id is not None:
        # open -> flat: freeze with CLOSED (never throttled), stash ids briefly so
        # /trade-event final close can edit this exact same message with the
        # authoritative realized P/L & exit reason (strictly 1 message per wave).
        snapshot = (previous[1] if previous is not None and previous[1].positions else hb)
        ticker_block = format_ticker(snapshot, mode, ts_str, closed=True)
        text = (_combine_photo_caption(st.base_caption, ticker_block)
                if getattr(st, "is_photo", False) else ticker_block)
        try:
            if getattr(st, "is_photo", False) and hasattr(tg, "edit_caption"):
                tg.edit_caption(st.owner_msg_id, text)
            else:
                tg.edit_message(st.owner_msg_id, text)
        except Exception:
            pass
        if cid and st.channel_msg_id is not None:
            try:
                tg.edit_message_to(
                    cid, st.channel_msg_id,
                    format_ticker(snapshot, mode, ts_str, closed=True,
                                  redacted=True))
            except Exception:
                pass
        if not hasattr(app.state, "last_closed_tickers") or not isinstance(app.state.last_closed_tickers, dict):
            app.state.last_closed_tickers = {}
        app.state.last_closed_tickers[sym] = {
            "owner_msg_id": st.owner_msg_id,
            "channel_msg_id": st.channel_msg_id,
            "snapshot": snapshot,
            "closed_at": now,
            "is_photo": getattr(st, "is_photo", False),
            "base_caption": getattr(st, "base_caption", "") or "",
        }
        new_st = TickerState()
        app.state.tickers[sym] = new_st
        if sym == "XAUUSD" or not hasattr(app.state, "ticker"):
            app.state.ticker = new_st
        _clear_persisted(app, sym)


def _body(text: str) -> str:
    """Ticker text minus its trailing 'updated HH:MM:SS' line."""
    return text.rsplit("\n", 1)[0]


def refresh_ticker_on_open(app, ev, now: float | None = None) -> None:
    """Immediately open the single interactive LIVE wave message when a
    trade 'open' event arrives (no waiting for the next heartbeat)."""
    import types as _types
    from app.models import Position
    now_ts = time.time() if now is None else float(now)
    sym = (getattr(ev, "symbol", "") or "XAUUSD").upper()
    with _symbol_lock(app, sym):
        st = _get_ticker_state(app, sym)
        if st.owner_msg_id is not None:
            return  # already tracking this wave
        latest_hbs = getattr(app.state, "latest_heartbeats", {}) or {}
        hb_tuple = latest_hbs.get(sym)
        if hb_tuple is None and sym == "XAUUSD":
            hb_tuple = getattr(app.state, "latest_heartbeat", None)
        hb_obj = hb_tuple[1] if hb_tuple is not None else None
        pos = Position(
            ticket=int(getattr(ev, "ticket", 0) or 0),
            direction=str(getattr(ev, "direction", "BUY") or "BUY"),
            lots=float(getattr(ev, "lots", 0.01) or 0.01),
            open_price=float(getattr(ev, "price", 0.0) or 0.0),
            sl=float(getattr(ev, "sl", 0.0) or 0.0),
            profit=0.0,
            symbol=sym,
        )
        hb_snap = _types.SimpleNamespace(
            symbol=sym,
            equity=float(getattr(hb_obj, "equity", 0.0) or 0.0),
            floating_pl=0.0,
            positions=[pos],
        )
        ticker_tick(app, hb_snap, now_ts)


def close_ticker_on_trade_close(app, ev, *, total_profit: float,
                                exit_reason: str = "",
                                legs: list | None = None,
                                now: float | None = None) -> None:
    """Finalize the single interactive wave message in-place when a final
    /trade-event close arrives, carrying the authoritative realized P/L,
    exit price, and exit reason. Strictly 1 Telegram message per wave."""
    tg = getattr(app.state, "telegram", None)
    if tg is None:
        return
    sym = (getattr(ev, "symbol", "") or "XAUUSD").upper()
    with _symbol_lock(app, sym):
        _close_ticker_on_trade_close_locked(
            app, tg, sym, ev, total_profit=total_profit,
            exit_reason=exit_reason, legs=legs, now=now,
        )


def _close_ticker_on_trade_close_locked(app, tg, sym: str, ev, *,
                                        total_profit: float,
                                        exit_reason: str = "",
                                        legs: list | None = None,
                                        now: float | None = None) -> None:
    import types as _types
    from app.models import Position
    now_ts = time.time() if now is None else float(now)
    ts_str = time.strftime("%H:%M:%S", time.localtime(now_ts))
    try:
        mode = app.state.db.exec_mode()
    except Exception:
        mode = "?"
    cid = _channel_id(app)

    st = _get_ticker_state(app, sym)
    last_closed_map = getattr(app.state, "last_closed_tickers", None)
    recent_closed = None
    if st.owner_msg_id is None and isinstance(last_closed_map, dict):
        cand = last_closed_map.pop(sym, None)
        if cand and (now_ts - float(cand.get("closed_at", 0.0))) <= 120.0:
            recent_closed = cand

    target_owner_id = st.owner_msg_id if st.owner_msg_id is not None else (
        recent_closed["owner_msg_id"] if recent_closed else None
    )
    target_chan_id = st.channel_msg_id if st.owner_msg_id is not None else (
        recent_closed["channel_msg_id"] if recent_closed else None
    )
    is_photo = getattr(st, "is_photo", False) if st.owner_msg_id is not None else (
        bool(recent_closed["is_photo"]) if recent_closed else False
    )
    base_caption = (getattr(st, "base_caption", "") or "") if st.owner_msg_id is not None else (
        (recent_closed["base_caption"] or "") if recent_closed else ""
    )

    latest_hbs = getattr(app.state, "latest_heartbeats", {}) or {}
    hb_tuple = latest_hbs.get(sym)
    if hb_tuple is None and sym == "XAUUSD":
        hb_tuple = getattr(app.state, "latest_heartbeat", None)
    hb_obj = hb_tuple[1] if hb_tuple is not None else None
    snap_src = recent_closed["snapshot"] if recent_closed else hb_obj

    pos_list = list(getattr(snap_src, "positions", None) or [])
    if not pos_list and legs:
        direction = str(getattr(ev, "direction", "BUY") or "BUY")
        pos_list = [
            Position(
                ticket=0,
                direction=direction,
                lots=float(l.get("lots", 0.0) or 0.0),
                open_price=float(l.get("price", 0.0) or 0.0),
                sl=float(l.get("sl", 0.0) or 0.0),
                profit=0.0,
                symbol=sym,
            )
            for l in legs
        ]
    equity = float(getattr(hb_obj, "equity", 0.0) or getattr(snap_src, "equity", 0.0) or 0.0)
    hb_final = _types.SimpleNamespace(
        symbol=sym,
        direction=str(getattr(ev, "direction", "?") or "?"),
        equity=equity,
        floating_pl=float(total_profit),
        positions=pos_list,
    )
    exit_px = float(getattr(ev, "price", 0.0) or 0.0)
    ticker_block = format_ticker(
        hb_final, mode, ts_str, closed=True,
        exit_reason=exit_reason, exit_price=exit_px, final_pl=float(total_profit),
    )
    text = _combine_photo_caption(base_caption, ticker_block) if is_photo else ticker_block

    if target_owner_id is not None:
        try:
            if is_photo and hasattr(tg, "edit_caption"):
                tg.edit_caption(target_owner_id, text)
            else:
                tg.edit_message(target_owner_id, text)
        except Exception:
            pass
    else:
        # Edge case: close arrived with no prior LIVE card — post 1 single CLOSED card
        try:
            tg.send_message(text)
        except Exception:
            pass

    if cid:
        ch_text = format_ticker(
            hb_final, mode, ts_str, closed=True, redacted=True,
            exit_reason=exit_reason, exit_price=exit_px, final_pl=float(total_profit),
        )
        try:
            if target_chan_id is not None:
                tg.edit_message_to(cid, target_chan_id, ch_text)
            elif target_owner_id is None:
                tg.send_message_to(cid, ch_text)
        except Exception:
            pass

    if st.owner_msg_id is not None:
        new_st = TickerState()
        app.state.tickers[sym] = new_st
        if sym == "XAUUSD" or not hasattr(app.state, "ticker"):
            app.state.ticker = new_st
        _clear_persisted(app, sym)
    if isinstance(last_closed_map, dict):
        last_closed_map.pop(sym, None)


def refresh_ticker_on_add(app, ev, now: float | None = None,
                          legs: list | None = None) -> None:
    """Immediately update the live basket ticker / Entry photo caption the
    instant a pyramid 'add' trade event arrives, without waiting for the next
    heartbeat or edit throttle."""
    sym = (getattr(ev, "symbol", "") or "XAUUSD").upper()
    with _symbol_lock(app, sym):
        _refresh_ticker_on_add_locked(app, sym, ev, now=now, legs=legs)


def _refresh_ticker_on_add_locked(app, sym: str, ev, now: float | None = None,
                                  legs: list | None = None) -> None:
    import types as _types
    from app.models import Position
    now_ts = time.time() if now is None else float(now)
    st = _get_ticker_state(app, sym)
    if st.owner_msg_id is None:
        return
    latest_hbs = getattr(app.state, "latest_heartbeats", {}) or {}
    hb_tuple = latest_hbs.get(sym)
    if hb_tuple is None and sym == "XAUUSD":
        hb_tuple = getattr(app.state, "latest_heartbeat", None)
    hb_obj = hb_tuple[1] if hb_tuple is not None else None
    pos_list = list(getattr(hb_obj, "positions", None) or [])
    if not pos_list and legs:
        direction = str(getattr(ev, "direction", "BUY") or "BUY")
        pos_list = [
            Position(
                ticket=0,
                direction=direction,
                lots=float(l.get("lots", 0.01) or 0.01),
                open_price=float(l.get("price", 0.0) or 0.0),
                sl=float(l.get("sl", 0.0) or 0.0),
                profit=0.0,
                symbol=sym,
            )
            for l in legs
        ]
    else:
        ev_tk = int(getattr(ev, "ticket", 0) or 0)
        if not any(int(getattr(p, "ticket", -1) or -1) == ev_tk and ev_tk > 0 for p in pos_list):
            pos_list.append(Position(
                ticket=ev_tk,
                direction=str(getattr(ev, "direction", "BUY") or "BUY"),
                lots=float(getattr(ev, "lots", 0.01) or 0.01),
                open_price=float(getattr(ev, "price", 0.0) or 0.0),
                sl=float(getattr(ev, "sl", 0.0) or 0.0),
                profit=0.0,
                symbol=sym,
            ))
    hb_snap = _types.SimpleNamespace(
        symbol=sym,
        equity=float(getattr(hb_obj, "equity", 0.0) or 0.0),
        floating_pl=round(sum(float(getattr(p, "profit", 0.0) or 0.0) for p in pos_list), 2),
        positions=pos_list,
    )
    if hb_obj is not None:
        try:
            hb_obj.positions = pos_list
        except Exception:
            pass
    st.last_edit_ts = 0.0
    ticker_tick(app, hb_snap, now_ts)


def refresh_ticker_on_leg_close(app, ev, now: float | None = None) -> None:
    """Immediately update the live basket ticker / Entry photo caption when a
    non-final pyramid leg closes (e.g. 0.50 ATR TP harvest or internal SL hit)
    while the base 0.03 runner remains open."""
    if getattr(ev, "final", True):
        return
    sym = (getattr(ev, "symbol", "") or "XAUUSD").upper()
    with _symbol_lock(app, sym):
        _refresh_ticker_on_leg_close_locked(app, sym, ev, now=now)


def _refresh_ticker_on_leg_close_locked(app, sym: str, ev, now: float | None = None) -> None:
    import types as _types
    now_ts = time.time() if now is None else float(now)
    st = _get_ticker_state(app, sym)
    if st.owner_msg_id is None:
        return
    latest_hbs = getattr(app.state, "latest_heartbeats", {}) or {}
    hb_tuple = latest_hbs.get(sym)
    if hb_tuple is None and sym == "XAUUSD":
        hb_tuple = getattr(app.state, "latest_heartbeat", None)
    hb_obj = hb_tuple[1] if hb_tuple is not None else None
    pos_list = list(getattr(hb_obj, "positions", None) or [])
    ev_tk = int(getattr(ev, "ticket", 0) or 0)
    if ev_tk > 0:
        pos_list = [p for p in pos_list if int(getattr(p, "ticket", -1) or -1) != ev_tk]
    elif len(pos_list) > 1:
        pos_list = pos_list[:-1]
    if not pos_list:
        return
    if hb_obj is not None:
        try:
            hb_obj.positions = pos_list
        except Exception:
            pass
    hb_snap = _types.SimpleNamespace(
        symbol=sym,
        equity=float(getattr(hb_obj, "equity", 0.0) or 0.0),
        floating_pl=round(sum(float(getattr(p, "profit", 0.0) or 0.0) for p in pos_list), 2),
        positions=pos_list,
    )
    st.last_edit_ts = 0.0
    ticker_tick(app, hb_snap, now_ts)

