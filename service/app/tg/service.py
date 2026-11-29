"""Telegram Bot Background Service Loops & Command Dispatch for XAU Assistant.

Manages the long-polling loop, callback routing, pinned command cheat-sheet,
manual PDF transmission, and chart snapshot replies.
"""
from __future__ import annotations

import asyncio
import logging
import time
from pathlib import Path

from app import config
from app.chart_cmd import merge_forming_bar
from app.render import render_snapshot_chart
from app.sr_zones import sr_zones_from_db
from app.tg.callbacks import handle_callback
from app.tg.client import pinned_tick
from app.tg.commands import BUTTON_COMMAND_MAP, handle_channel_post, handle_command

log = logging.getLogger("uvicorn.error")

_CHART_HB_FRESH_S = 60
_MANUAL_PDF = Path(__file__).resolve().parents[3] / "docs" / "izi_manual.pdf"


def mirror_command_text(text: str, app) -> str | None:
    """Channel rendition of an owner command: '👤 /cmd' + the redacted
    reply. None when the command is unknown or owner-only."""
    if text.split()[0].lower() in ("/channel", "/pipeline"):
        return None  # owner-only housekeeping / password-protected command
    reply = handle_command(text, app, redacted=True)
    if reply is None:
        return None
    body = reply[0] if isinstance(reply, tuple) else reply
    return f"👤 {text}\n\n{body}"


async def send_manual(app) -> None:
    """/manual: send docs/izi_manual.pdf into the owner chat as a document."""
    tg = app.state.telegram
    import sys
    pdf_path = _MANUAL_PDF
    main_mod = sys.modules.get("app.main")
    if main_mod is not None and hasattr(main_mod, "_MANUAL_PDF"):
        pdf_path = getattr(main_mod, "_MANUAL_PDF")
    if not pdf_path.is_file():
        await asyncio.to_thread(
            tg.send_message,
            "manual not found — run scripts/build_manual.py and restart")
        return
    data = pdf_path.read_bytes()
    await asyncio.to_thread(
        tg.send_document, "izi — operator manual", data, "izi_manual.pdf")


async def send_photo_snapshot(
    app,
    with_miniapp_btn: bool = False,
    target_symbol: str | None = None,
    target_tf: str | None = None,
    edit_message_id: int | None = None,
) -> bool:
    """Render closed candles + the heartbeat's forming bar and send as photo.
    Supports switching between XAUUSD and BTCUSD, and M5/M15 timeframes.
    When edit_message_id is provided, updates the existing photo in-place."""
    from app.routers.ea import _mirror
    from app.config import is_gold_active_window
    tg = app.state.telegram
    gold_active = is_gold_active_window()
    weekend = not gold_active

    sym = (target_symbol or "").strip().upper()
    if sym in ("BTC", "BITCOIN", "BTCUSD", "CRYPTO"):
        sym = "BTCUSD"
    elif sym in ("GOLD", "XAU", "XAUUSD"):
        sym = "XAUUSD"
    if not sym:
        sym = "XAUUSD" if gold_active else "BTCUSD"

    tf_specified = bool(target_tf)
    tf_req = (target_tf or "").strip().upper()
    if tf_req in ("5", "M5"):
        tf_req = "M5"
    elif tf_req in ("15", "M15"):
        tf_req = "M15"
    else:
        tf_req = "M15"

    candles = None
    timeframe = tf_req
    cbs = getattr(app.state, "candles_by_series", {})

    if tf_specified:
        # User explicitly requested tf_req
        for (s_name, tf), c_list in cbs.items():
            if s_name.upper() == sym and tf.upper() == tf_req and c_list:
                candles = list(c_list)
                timeframe = tf
                sym = s_name
                break
        if not candles:
            rc = getattr(app.state, "recent_candles", None)
            if rc and rc.get("candles"):
                if not target_symbol or rc.get("symbol", "").upper() == sym:
                    if rc.get("timeframe", "").upper() == tf_req:
                        candles = list(rc["candles"])
                        timeframe = tf_req
                        sym = rc.get("symbol", sym)
        if not candles and hasattr(app.state, "db") and app.state.db:
            try:
                db_candles = await asyncio.to_thread(
                    app.state.db.get_candles, sym, tf_req, limit=100
                )
                if db_candles and len(db_candles) >= 10:
                    from app.models import Candle
                    candles = [Candle(**c) if isinstance(c, dict) else c for c in db_candles]
                    timeframe = tf_req
            except Exception:
                pass
    else:
        # No specific tf requested: try M15 then M5
        for preferred_tf in ("M15", "M5"):
            for (s_name, tf), c_list in cbs.items():
                if s_name.upper() == sym and tf.upper() == preferred_tf and c_list:
                    candles = list(c_list)
                    timeframe = tf
                    sym = s_name
                    break
            if candles:
                break

        if not candles:
            for (s_name, tf), c_list in cbs.items():
                if s_name.upper() == sym and c_list:
                    candles = list(c_list)
                    timeframe = tf
                    sym = s_name
                    break

        rc = getattr(app.state, "recent_candles", None)
        if not candles and rc and rc.get("candles"):
            if not target_symbol or rc.get("symbol", "").upper() == sym:
                candles = list(rc["candles"])
                timeframe = rc.get("timeframe", "M15")
                sym = rc.get("symbol", sym)

        if not candles and hasattr(app.state, "db") and app.state.db:
            for tf in ("M15", "M5"):
                try:
                    db_candles = await asyncio.to_thread(
                        app.state.db.get_candles, sym, tf, limit=100
                    )
                    if db_candles and len(db_candles) >= 10:
                        from app.models import Candle
                        candles = [Candle(**c) if isinstance(c, dict) else c for c in db_candles]
                        timeframe = tf
                        break
                except Exception:
                    pass

    if not candles:
        await asyncio.to_thread(
            tg.send_message, f"no candles yet for {sym} — waiting for the first bar post")
        return False

    hbs = getattr(app.state, "latest_heartbeats", {})
    hb_pair = hbs.get(sym)
    if hb_pair is None:
        single = getattr(app.state, "latest_heartbeat", None)
        if single is not None:
            s_sym = getattr(single[1], "symbol", "").upper()
            if s_sym == sym or (not s_sym and sym == "XAUUSD"):
                hb_pair = single

    hb = hb_pair[1] if hb_pair is not None else None
    stale = (hb_pair is None or (time.time() - hb_pair[0]) > _CHART_HB_FRESH_S
             or not getattr(hb, "bar_t", 0))

    if not stale and hb is not None:
        candles = merge_forming_bar(candles, hb)

    # Fetch M5 candles to render the institutional Dual Cockpit (M15 Strategic Trend + M5 Execution Lane)
    candles_m5 = None
    if not tf_specified or tf_req.upper() == "M15":
        for (s_name, tf), c_list in cbs.items():
            if s_name.upper() == sym and tf.upper() == "M5" and c_list:
                candles_m5 = list(c_list)
                break
        if not candles_m5 and hasattr(app.state, "db") and app.state.db:
            try:
                db_m5 = await asyncio.to_thread(
                    app.state.db.get_candles, sym, "M5", limit=100
                )
                if db_m5 and len(db_m5) >= 10:
                    from app.models import Candle
                    candles_m5 = [Candle(**c) if isinstance(c, dict) else c for c in db_m5]
            except Exception:
                pass
        if candles_m5 and not stale and hb is not None:
            candles_m5 = merge_forming_bar(candles_m5, hb)

    out = str(app.state.screenshot_dir / f"chart_{sym}_{timeframe}.png")
    positions = getattr(hb, "positions", []) if hb is not None else []
    sr_cache = getattr(app.state, "sr_cache", {})
    zones = await asyncio.to_thread(sr_zones_from_db, app.state.db, sr_cache, sym, candles)
    ok = await asyncio.to_thread(render_snapshot_chart, candles, out, positions, zones, sym, timeframe, candles_m5=candles_m5)
    if not ok:
        await asyncio.to_thread(tg.send_message, f"chart render failed for {sym}")
        return False

    if candles_m5:
        caption = (f"📈 {sym} Dual Cockpit (M15 Trend + M5 Execution) — {candles[-1].c:g} "
                   f"(as of {time.strftime('%H:%M:%S')})")
    else:
        caption = (f"📈 {sym} {timeframe} — {candles[-1].c:g} "
                   f"(as of {time.strftime('%H:%M:%S')})")
    if stale:
        caption += " · closed bars only"
    if weekend and "BTC" in sym.upper():
        caption += " · ⚡ Weekend Crypto Active"
    png = await asyncio.to_thread(Path(out).read_bytes)

    public_url = config.settings.miniapp_public_url
    if not public_url and hasattr(app.state, "db") and hasattr(app.state.db, "get_profile"):
        prof = app.state.db.get_profile() or {}
        dom = str(prof.get("ngrok_domain") or "").strip()
        if dom:
            public_url = f"https://{dom.removeprefix('https://').removeprefix('http://').rstrip('/')}"

    from app.tg.keyboards import CHART_INLINE_KB
    kb = CHART_INLINE_KB(symbol=sym, timeframe=timeframe,
                         public_url=public_url if with_miniapp_btn else None)

    edited = False
    if edit_message_id and hasattr(tg, "edit_message_media"):
        try:
            res = await asyncio.to_thread(
                tg.edit_message_media, edit_message_id, caption, png, reply_markup=kb
            )
            edited = bool(res and res.get("ok", True))
        except Exception:
            edited = False

    if not edited:
        await asyncio.to_thread(tg.send_photo, caption, png, reply_markup=kb)

    chan_link = config.settings.miniapp_direct_link or public_url
    mirror_caption = f"👤 /chart\n{caption}"
    if chan_link:
        mirror_caption += f"\n📈 {chan_link}"
    await _mirror(app, photo_bytes=png, caption=mirror_caption)
    return True


async def send_chart_snapshot(app, target_symbol: str | None = None, target_tf: str | None = None) -> None:
    """/chart: render closed candles + the heartbeat's forming bar and send as photo,
    with an inline button to launch the live MiniApp and toggles to switch between Gold and BTC.
    """
    await send_photo_snapshot(app, with_miniapp_btn=True, target_symbol=target_symbol, target_tf=target_tf)


async def telegram_poller(app):
    """Long-poll Telegram for commands and reply. Fail-open: any exception
    just backs off and continues.
    """
    from app.routers.ea import _mirror
    offset = 0
    chat_id = str(getattr(app.state.telegram, "chat_id", "") or config.settings.telegram_chat_id)
    while True:
        try:
            updates = await asyncio.to_thread(app.state.telegram.get_updates, offset)
            for upd in updates:
                offset = upd.get("update_id", offset - 1) + 1
                cq = upd.get("callback_query")
                if cq is not None:
                    from_id = str((cq.get("from") or {}).get("id"))
                    if from_id == chat_id:
                        msg = cq.get("message") or {}
                        data = cq.get("data", "")
                        if data.startswith("chart:"):
                            parts = data.split(":")
                            target_sym = "XAUUSD"
                            target_tf = "M15"
                            if len(parts) >= 4:
                                target_sym = parts[2]
                                target_tf = parts[3]
                            elif len(parts) == 3:
                                target_sym = parts[1]
                                target_tf = parts[2]
                            elif len(parts) == 2:
                                target_sym = parts[1]

                            asset_name = "Gold" if "BTC" not in target_sym.upper() else "Bitcoin"
                            await asyncio.to_thread(
                                app.state.telegram.answer_callback,
                                cq.get("id", ""), f"📊 Switching to {asset_name} ({target_tf})..."
                            )
                            try:
                                await send_photo_snapshot(
                                    app,
                                    with_miniapp_btn=True,
                                    target_symbol=target_sym,
                                    target_tf=target_tf,
                                    edit_message_id=msg.get("message_id")
                                )
                            except Exception:
                                log.exception("chart callback switch failed")
                            continue

                        edit_text, toast = handle_callback(
                            cq.get("data", ""), app,
                            message_id=msg.get("message_id"))
                        await asyncio.to_thread(app.state.telegram.answer_callback,
                                                cq.get("id", ""), toast)
                        if edit_text and msg.get("message_id"):
                            nav_kb = None
                            data = cq.get("data", "")
                            if data.startswith("nav:"):
                                target = data.split(":")[1] if len(data.split(":")) > 1 else ""
                                if target == "status":
                                    from app.tg.keyboards import STATUS_INLINE_KB
                                    nav_kb = STATUS_INLINE_KB()
                                elif target == "trade":
                                    from app.tg.keyboards import TRADE_KB
                                    nav_kb = TRADE_KB()
                                elif target == "ai":
                                    from app.tg.formatters import _format_ai
                                    nav_kb = _format_ai(app)[1]
                                elif target == "mode":
                                    from app.tg.formatters import _format_mode
                                    nav_kb = _format_mode(app)[1]
                                elif target == "rules":
                                    from app.tg.formatters import _format_agree
                                    nav_kb = _format_agree(app)[1]
                                elif target == "stats":
                                    from app.tg.keyboards import PERF_INLINE_KB
                                    nav_kb = PERF_INLINE_KB()
                                elif target == "news":
                                    from app.tg.keyboards import NEWS_INLINE_KB
                                    nav_kb = NEWS_INLINE_KB()
                                elif target == "history":
                                    from app.tg.keyboards import HISTORY_INLINE_KB
                                    nav_kb = HISTORY_INLINE_KB()
                            elif data.startswith("alert:"):
                                from app.tg.keyboards import TRADE_ALERT_INLINE_KB
                                db = getattr(app.state, "db", None)
                                enabled = (db.get_kv("trade_alert_enabled") or "on").lower() != "off" if db else True
                                nav_kb = TRADE_ALERT_INLINE_KB(enabled=enabled)
                            try:
                                if nav_kb is not None:
                                    await asyncio.to_thread(app.state.telegram.edit_message,
                                                            msg["message_id"], edit_text, reply_markup=nav_kb)
                                else:
                                    await asyncio.to_thread(app.state.telegram.edit_message,
                                                            msg["message_id"], edit_text)
                            except TypeError:
                                await asyncio.to_thread(app.state.telegram.edit_message,
                                                        msg["message_id"], edit_text)
                            if not cq.get("data", "").startswith("chan:"):
                                await _mirror(app, text=edit_text)
                    continue
                ch_post = upd.get("channel_post")
                if ch_post is not None:
                    offer = handle_channel_post(ch_post, app)
                    if offer is not None:
                        await asyncio.to_thread(
                            app.state.telegram.send_message,
                            offer[0], offer[1])
                    continue
                message = upd.get("message") or {}
                msg_chat_id = str(message.get("chat", {}).get("id"))
                web_app_data = message.get("web_app_data")
                if web_app_data and msg_chat_id == chat_id:
                    # Only reachable when the mini-app was opened from a
                    # reply-keyboard button (Telegram limits sendData to
                    # that launch mode). Same rails as the HTTP dock:
                    # app.miniapp_actions.perform_action (2026-11-11 fix —
                    # the previous inline handler called create_proposal
                    # with a non-existent signature and never worked).
                    try:
                        import json
                        from app.miniapp_actions import perform_action
                        raw_data = web_app_data.get("data", "")
                        payload = json.loads(raw_data) if isinstance(raw_data, str) else raw_data
                        act = str(payload.get("action", "")).lower()
                        sym = str(payload.get("symbol", "XAUUSD")).upper()
                        if act == "quick_trade":
                            act = str(payload.get("direction", "")).lower()
                        elif act == "close_all":
                            act = "stop"
                        if act in ("buy", "sell", "stop"):
                            await asyncio.to_thread(perform_action, app, act, sym)
                    except Exception:
                        log.exception("MiniApp web_app_data action failed")
                    continue

                raw_text = (message.get("text") or "").strip()
                is_cmd = raw_text.startswith("/") or raw_text.lower() in BUTTON_COMMAND_MAP
                if is_cmd and msg_chat_id == chat_id:
                    norm_text = BUTTON_COMMAND_MAP.get(raw_text.lower(), raw_text)
                    tokens = norm_text.split()
                    first_token = tokens[0].lower()
                    target_arg = tokens[1] if len(tokens) > 1 else None
                    if first_token in ("/snap", "/snapshot", "/photo"):
                        try:
                            await send_photo_snapshot(app, target_symbol=target_arg)
                        except Exception:
                            log.exception("send_photo_snapshot failed")
                        continue
                    if first_token == "/chart":
                        try:
                            target_sym = None
                            target_tf = None
                            for tok in tokens[1:]:
                                tok_u = tok.upper()
                                if tok_u in ("BTC", "BITCOIN", "BTCUSD", "CRYPTO"):
                                    target_sym = "BTCUSD"
                                elif tok_u in ("GOLD", "XAU", "XAUUSD"):
                                    target_sym = "XAUUSD"
                                elif tok_u in ("5", "M5"):
                                    target_tf = "M5"
                                elif tok_u in ("15", "M15"):
                                    target_tf = "M15"
                            await send_chart_snapshot(app, target_symbol=target_sym, target_tf=target_tf)
                        except Exception:
                            log.exception("send_chart_snapshot failed")
                        continue
                    if first_token == "/manual":
                        try:
                            await send_manual(app)
                        except Exception:
                            log.exception("send_manual failed")
                        continue
                    reply = handle_command(norm_text, app)
                    if isinstance(reply, tuple):
                        await asyncio.to_thread(app.state.telegram.send_message,
                                                reply[0], reply[1])
                    elif reply is not None:
                        kb_to_attach = None
                        if first_token == "/status":
                            from app.tg.keyboards import STATUS_INLINE_KB
                            kb_to_attach = STATUS_INLINE_KB()
                        elif first_token == "/trade":
                            from app.tg.keyboards import TRADE_KB
                            kb_to_attach = TRADE_KB()
                        elif first_token == "/perf":
                            from app.tg.keyboards import PERF_INLINE_KB
                            kb_to_attach = PERF_INLINE_KB()
                        elif first_token in ("/rules", "/agree"):
                            from app.tg.formatters import _format_agree
                            kb_to_attach = _format_agree(app)[1]
                        elif first_token == "/ai":
                            from app.tg.formatters import _format_ai
                            kb_to_attach = _format_ai(app)[1]
                        elif first_token == "/news":
                            from app.tg.keyboards import NEWS_INLINE_KB
                            kb_to_attach = NEWS_INLINE_KB()
                        elif first_token == "/mode":
                            from app.tg.formatters import _format_mode
                            kb_to_attach = _format_mode(app)[1]
                        elif first_token in ("/history", "/deals"):
                            from app.tg.keyboards import HISTORY_INLINE_KB
                            kb_to_attach = HISTORY_INLINE_KB()
                        if kb_to_attach is not None:
                            try:
                                await asyncio.to_thread(app.state.telegram.send_message,
                                                        reply, reply_markup=kb_to_attach)
                            except TypeError:
                                await asyncio.to_thread(app.state.telegram.send_message, reply)
                        else:
                            await asyncio.to_thread(app.state.telegram.send_message, reply)
                    chan_text = mirror_command_text(norm_text, app)
                    if chan_text is not None:
                        await _mirror(app, text=chan_text)
            await asyncio.sleep(1)
        except asyncio.CancelledError:
            raise
        except Exception:
            await asyncio.sleep(5)


async def pinned_editor(app):
    """Every 300 s, create-pin-once the static command-reference message."""
    while True:
        try:
            await asyncio.to_thread(pinned_tick, app, app.state.telegram)
        except asyncio.CancelledError:
            raise
        except Exception:
            pass
        await asyncio.sleep(300)


# ---------------------------------------------------------------------------
# Always-On Trade Alert Listener (fires every 15m when flat, stops when active)
# ---------------------------------------------------------------------------
TRADE_ALERT_INTERVAL_S = 900
TRADE_ALERT_POLL_S = 15


def is_trade_alert_enabled(db) -> bool:
    """Return True unless the user explicitly muted the listener ('off')."""
    if db is None or not hasattr(db, "get_kv"):
        return True
    val = (db.get_kv("trade_alert_enabled") or "on").strip().lower()
    return val not in ("off", "0", "false", "muted")


def active_open_positions_count(app, now: float | None = None) -> int:
    """Count open positions across all fresh symbol heartbeats."""
    from app.tg.formatters import _EA_CONNECTED_MAX_AGE_S
    now_ts = time.time() if now is None else float(now)
    hbs = getattr(app.state, "latest_heartbeats", {}) or {}
    if hbs:
        total = 0
        for ts, hb in hbs.values():
            if now_ts - ts <= _EA_CONNECTED_MAX_AGE_S:
                total += len(getattr(hb, "positions", None) or [])
        return total
    latest = getattr(app.state, "latest_heartbeat", None)
    if latest is not None and (now_ts - latest[0]) <= _EA_CONNECTED_MAX_AGE_S:
        return len(getattr(latest[1], "positions", None) or [])
    return 0


def trade_alert_tick(app, tg=None, now: float | None = None) -> bool:
    """Evaluate one tick of the Trade Alert listener.

    - Whenever any position is open (active trading), resets the idle timer and
      returns False immediately (trade alert stops when there is an active trade).
    - When there are no open positions, sends a table-formatted Telegram alert
      every 15 minutes (900 seconds).
    """
    from app.tg.formatters import format_idle_trade_alert
    client = tg if tg is not None else getattr(app.state, "telegram", None)
    if client is None:
        return False

    now_ts = time.time() if now is None else float(now)
    open_count = active_open_positions_count(app, now=now_ts)
    if open_count > 0:
        app.state.trade_alert_flat_since = None
        app.state.trade_alert_last_sent = 0.0
        return False

    flat_since = getattr(app.state, "trade_alert_flat_since", None)
    if flat_since is None:
        app.state.trade_alert_flat_since = now_ts
        flat_since = now_ts

    db = getattr(app.state, "db", None)
    if not is_trade_alert_enabled(db):
        return False

    last_sent = float(getattr(app.state, "trade_alert_last_sent", 0.0) or 0.0)
    ref_ts = last_sent if last_sent > 0 else flat_since
    if (now_ts - ref_ts) < TRADE_ALERT_INTERVAL_S:
        return False

    idle_s = max(TRADE_ALERT_INTERVAL_S, now_ts - flat_since)
    text, markup = format_idle_trade_alert(app, idle_seconds=idle_s, now=now_ts)
    try:
        client.send_message(text, markup)
    except TypeError:
        client.send_message(text)
    app.state.trade_alert_last_sent = now_ts

    cid = db.get_kv("channel_id") if db is not None and hasattr(db, "get_kv") else None
    if cid and hasattr(client, "send_message_to"):
        try:
            client.send_message_to(cid, text)
        except Exception:
            pass
    return True


async def trade_alert_listener(app):
    """Always-on background task that checks every 15s and emits a Telegram
    alert every 15 minutes when no trade is active, stopping automatically
    whenever an active trade is open."""
    while True:
        try:
            await asyncio.to_thread(trade_alert_tick, app, getattr(app.state, "telegram", None))
        except asyncio.CancelledError:
            raise
        except Exception:
            log.exception("trade_alert_listener error")
        await asyncio.sleep(TRADE_ALERT_POLL_S)

