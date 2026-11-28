"""Trade-event reporting: turns a raw /trade-event POST from the EA into the
basket-leg lookup, the rendered chart, and the Telegram P/L message. Split
out of app/main.py (which keeps only the /trade-event and /screenshot route
handlers) so main.py stays FastAPI wiring only.

Pure-ish module: no FastAPI app import (that would be circular -- app.main
imports from here). Anything that would otherwise come from `app.state` is
passed in explicitly by the caller instead."""
import asyncio
from pathlib import Path

from app.asset_registry import format_asset_badge
from app.db import SignalDb
from app.models import Candle
from app.render import render_trade_chart
from app.sr_zones import sr_zones_from_db
from app.telegram import TelegramClient

_SCREENSHOT_RETENTION = 500

# The trade screenshot follows the ACTIVE LANE's timeframe (owner 2026-09-02:
# an M15-lane trade was rendered on M5 candles, so flip->entry looked 9 bars
# apart instead of 3, mismatching the owner's MT5 M15 chart). The EA always
# sends M5 candles (AiApi TradeTimeframe), so a lane trading a higher TF has
# its candles resampled up here. Map: strategy_id -> (bucket_seconds, trade
# EMA length) — default M5/55; the M15 lane resamples to 900 s and draws its
# EMA-50 like its live overlay. A new higher-TF lane adds one row.
_LANE_RENDER = {
    "iziGold15": (900, 50),
    "iziGold5": (300, 55),
    "izi15": (900, 50),
    "izi5": (300, 55),
    "iziBit15": (900, 50),
    "iziBit5": (300, 55),
}


def _resample(candles: list, bucket_s: int) -> list:
    """M5 Candle objects -> higher-TF Candle objects aligned to bucket_s
    boundaries (same rule as main._resample_m15; the trailing partial
    bucket is kept). Volume summed. Returns Candle objects so render's
    attribute access (.t/.o/.h/.l/.c) is unchanged."""
    out = []
    for c in candles:
        b = c.t - (c.t % bucket_s)
        if out and out[-1].t == b:
            p = out[-1]
            out[-1] = Candle(t=b, o=p.o, h=max(p.h, c.h), l=min(p.l, c.l),
                             c=c.c, v=(p.v or 0) + (c.v or 0))
        else:
            out.append(Candle(t=b, o=c.o, h=c.h, l=c.l, c=c.c, v=c.v))
    return out


def _basket_legs(db: SignalDb, trade_id: int) -> list:
    """Rows belonging to the current basket, in entry order: every
    'open'/'add' trade row after the last previous FINAL 'close' row (there
    is no dedicated basket/ticket column, so basket boundaries are inferred
    from 'close' rows). A non-final close (a single leg stopping out while
    the rest of the basket survives -- see TradeEventRequest.final) does NOT
    end the basket, so it is excluded from the boundary search: legs from
    before AND after such a row still belong to the same basket and are both
    returned once the basket's eventual final close arrives.

    For a "close" event `trade_id` is the just-inserted close row itself --
    it's excluded automatically since its own event isn't 'open'/'add'. For
    "open"/"add" events, `trade_id`'s row already satisfies id > last_close
    and event IN ('open','add'), so it's included as the newest leg.

    TWIN WARNING: `app/reports.py`'s `_group_baskets` implements this same
    basket-boundary rule independently (it groups a whole fetched window at
    once instead of walking backward from one row id, because the mini-app
    needs every basket in a range, not just the one around a fresh insert).
    Both MUST agree on which rows are legs of a basket, in what order --
    that agreement is pinned by
    `tests/test_basket_twins.py::test_basket_legs_and_group_baskets_agree_
    on_the_same_legs`. They deliberately return different SHAPES: this
    function's legs carry `sl`/`tp` (needed to backfill/redraw the chart
    render) and no `ts`/`htf_agree`/`ema200_agree`; `_group_baskets`' entries
    carry `ts`/`htf_agree`/`ema200_agree` (needed for the report) and no
    `sl`/`tp` (the mini-app query never selects them). If you change the boundary rule here, change
    it there too, and vice versa."""
    cur = db.conn.execute("SELECT symbol FROM trades WHERE id = ?", (trade_id,)).fetchone()
    sym = cur[0] if cur and cur[0] else None
    if sym:
        last_close = db.conn.execute(
            "SELECT MAX(id) FROM trades WHERE event='close' AND final=1 AND symbol = ? AND id < ?",
            (sym, trade_id)).fetchone()[0] or 0
        rows = db.conn.execute(
            "SELECT price, lots, event, sl, tp FROM trades WHERE symbol = ? AND id > ? AND event IN"
            " ('open','add') ORDER BY id ASC", (sym, last_close)).fetchall()
    else:
        last_close = db.conn.execute(
            "SELECT MAX(id) FROM trades WHERE event='close' AND final=1 AND id < ?",
            (trade_id,)).fetchone()[0] or 0
        rows = db.conn.execute(
            "SELECT price, lots, event, sl, tp FROM trades WHERE id > ? AND event IN"
            " ('open','add') ORDER BY id ASC", (last_close,)).fetchall()
    return [{"price": r[0], "lots": r[1], "event": r[2], "sl": r[3], "tp": r[4]}
            for r in rows]


def _banked_nonfinal_profit(db: SignalDb, trade_id: int, symbol: str | None = None) -> float:
    """Sum realized profit from any earlier non-final closes (e.g. 0.50 ATR
    pyramid TP harvests or internal SL closes) in the same basket."""
    try:
        sym = symbol
        if not sym:
            cur = db.conn.execute("SELECT symbol FROM trades WHERE id = ?", (trade_id,)).fetchone()
            sym = cur[0] if cur and cur[0] else None
        if sym:
            last_close = db.conn.execute(
                "SELECT MAX(id) FROM trades WHERE event='close' AND final=1 AND symbol = ? AND id < ?",
                (sym, trade_id)).fetchone()[0] or 0
            row = db.conn.execute(
                "SELECT COALESCE(SUM(profit), 0.0) FROM trades WHERE symbol = ? AND id > ? AND id < ? "
                "AND event='close' AND COALESCE(final, 1) = 0",
                (sym, last_close, trade_id)).fetchone()
        else:
            last_close = db.conn.execute(
                "SELECT MAX(id) FROM trades WHERE event='close' AND final=1 AND id < ?",
                (trade_id,)).fetchone()[0] or 0
            row = db.conn.execute(
                "SELECT COALESCE(SUM(profit), 0.0) FROM trades WHERE id > ? AND id < ? "
                "AND event='close' AND COALESCE(final, 1) = 0",
                (last_close, trade_id)).fetchone()
        return float(row[0] or 0.0) if row else 0.0
    except Exception:
        return 0.0


def _wave_type_label(reason: str) -> str:
    r = (reason or "").strip().lower()
    if "re-entry" in r or "reentry" in r:
        return "Re-entry"
    if "breakout" in r or "clearance" in r:
        return "Breakout"
    if "manual" in r or "proposal" in r:
        return "Manual"
    return "Flip"


def _format_wave_text(symbol: str, direction: str, total_lots: float,
                      entry_price: float, wave_type: str, start_str: str,
                      updates: list[str] | None = None) -> str:
    badge = format_asset_badge(symbol)
    lines = [
        f"{badge} · {direction} {total_lots:.2f} @ {entry_price:.2f}",
        f"Wave: {wave_type} · Start: {start_str}",
    ]
    for u in (updates or []):
        lines.append(u)
    return "\n".join(lines)


def _wave_end_caption(profit: float, direction: str, legs: list | None,
                      exit_price: float, symbol: str, reason: str,
                      start_str: str = "", end_str: str = "",
                      wave_type: str = "") -> str:
    badge = format_asset_badge(symbol)
    if profit > 0:
        head = f"💰 {badge} · {direction} Closed (+${profit:.2f})"
    elif profit < 0:
        head = f"🔻 {badge} · {direction} Closed (-${abs(profit):.2f})"
    else:
        head = f"⚖️ {badge} · {direction} Closed ($0.00)"

    n_legs = len(legs) if legs else 1
    tot_lots = sum(float(l.get("lots", 0) or 0) for l in legs) if legs else 0.0
    avg_entry = 0.0
    if legs and tot_lots > 0:
        avg_entry = sum(float(l["price"]) * float(l.get("lots", 0) or 0) for l in legs) / tot_lots

    span = f"{start_str} → {end_str}" if (start_str and end_str) else (end_str or start_str or "—")
    wt = f"{wave_type} · " if wave_type else ""
    lot_str = f" ({tot_lots:.2f}L)" if tot_lots > 0 else ""
    meta = f"Wave: {wt}{span} | Legs: {n_legs}{lot_str}"
    px_str = f"{avg_entry:.2f} → {exit_price:.2f}" if (avg_entry > 0 and exit_price > 0) else (
        f"@ {exit_price:.2f}" if exit_price > 0 else "—"
    )
    return f"{head}\n{meta}\n{px_str} | {_format_exit_reason(reason)}"


async def _report_trade_event(ev, trade_id: int, legs: list, *,
                               last_candles, screenshot_dir: Path,
                               db: SignalDb, telegram: TelegramClient | None,
                               mirror, sr_cache: dict | None = None,
                               wave_alerts: dict | None = None) -> None:
    """Option A 1-message-per-wave trade reporting (OFF the response path):
    - open: sends a simple text message (no chart) with wave type & START time.
    - add: edits that same message in-place with '[2] pyramid added ...'.
    - final close: renders the wave chart, sends 1 final photo+summary message,
      and deletes the temporary in-progress text message.
    Fail-open: every failure is swallowed."""
    sym = (getattr(ev, "symbol", "XAUUSD") or "XAUUSD").upper()
    render_path = screenshot_dir / f"render_{trade_id}.png"
    should_render = ev.event == "open" or (ev.event == "close" and ev.final)
    if should_render and last_candles:
        try:
            trade_dict = ev.model_dump()
            trade_dict["legs"] = legs
            if ev.event == "close":
                # Real close events (broker-side SL/TP touches) carry
                # sl=0/tp=0 -- the EA has no per-position SL/TP snapshot to
                # resend at close time. Backfill from the basket's own
                # stored legs instead of relying on the EA: sl from the
                # basket's first ('open') leg (the original protective
                # stop), tp from the latest non-zero tp seen across the
                # basket's legs (a pyramided add can move the target).
                if not trade_dict.get("sl") and legs:
                    trade_dict["sl"] = legs[0]["sl"]
                if not trade_dict.get("tp"):
                    for leg in reversed(legs):
                        if leg.get("tp"):
                            trade_dict["tp"] = leg["tp"]
                            break
            # Resample to the active lane's timeframe so the chart matches
            # the lane the owner actually watches (see _LANE_RENDER).
            bucket_s, ema_len = _LANE_RENDER.get(ev.strategy_id, (0, 55))
            render_candles = _resample(last_candles, bucket_s) if bucket_s \
                else last_candles
            zones = []
            if sr_cache is not None:
                try:
                    zones = await asyncio.to_thread(
                        sr_zones_from_db, db, sr_cache,
                        getattr(ev, "symbol", "XAUUSD") or "XAUUSD",
                        render_candles,
                    )
                except Exception:
                    zones = []
            ok = await asyncio.to_thread(
                render_trade_chart, render_candles, trade_dict,
                str(render_path), ema_len, zones)
            if ok:
                db.set_render(trade_id, str(render_path))
                await asyncio.to_thread(_prune_screenshots, screenshot_dir)
                # The PNG is kept ON DISK for the dashboard's trade list; it
                # is no longer sent to Telegram (owner request 2026-08-17 —
                # the live ticker + [📈 Live Chart] mini app cover the
                # visual, and the extra "render:" photos were noise).
        except Exception:
            pass

    if telegram is None:
        return

    import datetime as _dt
    ts_val = int(getattr(ev, "ts", 0) or 0)
    hm_str = (_dt.datetime.fromtimestamp(ts_val).strftime("%H:%M")
              if ts_val > 0 else _dt.datetime.now().strftime("%H:%M"))

    if ev.event == "open":
        wave_type = _wave_type_label(getattr(ev, "reason", ""))
        text = _format_wave_text(
            sym, ev.direction, float(ev.lots or 0.0), float(ev.price or 0.0),
            wave_type, hm_str, [],
        )
        msg_id = None
        try:
            res = await asyncio.to_thread(telegram.send_message, text)
            msg_id = (res or {}).get("result", {}).get("message_id")
        except Exception:
            pass
        if wave_alerts is not None:
            wave_alerts[sym] = {
                "message_id": msg_id,
                "start_str": hm_str,
                "wave_type": wave_type,
                "direction": ev.direction,
                "entry_price": float(ev.price or 0.0),
                "total_lots": float(ev.lots or 0.0),
                "updates": [],
            }
        return

    if ev.event == "add":
        st = wave_alerts.get(sym) if wave_alerts is not None else None
        if st is None:
            st = {
                "message_id": None,
                "start_str": hm_str,
                "wave_type": "Flip",
                "direction": ev.direction,
                "entry_price": float(legs[0]["price"] if legs else (ev.price or 0.0)),
                "total_lots": float(ev.lots or 0.0),
                "updates": [],
            }
            if wave_alerts is not None:
                wave_alerts[sym] = st
        else:
            st["total_lots"] = float(st.get("total_lots", 0.0)) + float(ev.lots or 0.0)
        leg_num = len(st["updates"]) + 2
        st["updates"].append(
            f"[{leg_num}] pyramid added @ {float(ev.price or 0.0):.2f} (+{float(ev.lots or 0.0):.2f}L)"
        )
        text = _format_wave_text(
            sym, st["direction"], st["total_lots"], st["entry_price"],
            st["wave_type"], st["start_str"], st["updates"],
        )
        try:
            if st.get("message_id") and hasattr(telegram, "edit_message"):
                await asyncio.to_thread(telegram.edit_message, st["message_id"], text)
            else:
                res = await asyncio.to_thread(telegram.send_message, text)
                st["message_id"] = (res or {}).get("result", {}).get("message_id")
        except Exception:
            pass
        return

    if ev.event == "close" and ev.final:
        st = wave_alerts.pop(sym, None) if wave_alerts is not None else None
        start_str = (st or {}).get("start_str", "")
        wave_type = (st or {}).get("wave_type", "")
        total_profit = float(getattr(ev, "profit", 0.0) or 0.0) + _banked_nonfinal_profit(db, trade_id, sym)
        caption = _wave_end_caption(
            total_profit, ev.direction, legs, float(ev.price or 0.0),
            sym, getattr(ev, "reason", ""), start_str, hm_str, wave_type,
        )
        png_bytes = None
        try:
            if render_path.is_file():
                png_bytes = await asyncio.to_thread(render_path.read_bytes)
        except Exception:
            png_bytes = None
        try:
            if png_bytes and hasattr(telegram, "send_photo"):
                await asyncio.to_thread(telegram.send_photo, caption[:1024], png_bytes)
            else:
                await asyncio.to_thread(telegram.send_message, caption)
        except Exception:
            pass
        old_id = (st or {}).get("message_id")
        if old_id and hasattr(telegram, "delete_message"):
            try:
                await asyncio.to_thread(telegram.delete_message, old_id)
            except Exception:
                pass
        if png_bytes:
            await mirror(photo_bytes=png_bytes, caption=caption)
        else:
            await mirror(text=caption)


def _format_exit_reason(reason: str) -> str:
    r = (reason or "").strip().lower()
    if "reversal" in r:
        return "Reversal Exit"
    if "stop-loss" in r or "sl" in r:
        return "Stop Loss Hit"
    if "profit target" in r or "tp" in r:
        return "Take Profit Hit"
    if "profit lock" in r or "trailing" in r:
        return "Trailing Stop"
    if "stagnation" in r:
        return "Stagnation Exit"
    if "pre-break" in r or "flatten" in r:
        return "Session Flatten"
    if "remote exit" in r or "exit" in r:
        return "Manual Close"
    return reason or "Exit"


def _pl_message(profit: float, direction: str = "", legs: list | None = None,
                exit_price: float = 0.0, symbol: str = "XAUUSD",
                reason: str = "") -> str:
    from app.tg.formatters import format_kv_table
    badge = format_asset_badge(symbol)
    if profit > 0:
        head = f"💰 {badge} Trade closed: +${profit:.2f} profit"
    elif profit < 0:
        head = f"🔻 {badge} Trade closed: -${abs(profit):.2f} loss"
    else:
        head = f"⚖️ {badge} Trade closed: breakeven"

    exec_str = "—"
    if legs and exit_price:
        tot = sum(l.get("lots", 0) for l in legs)
        if tot > 0:
            avg = sum(l["price"] * l.get("lots", 0) for l in legs) / tot
            exec_str = f"{direction} {avg:.2f} → {exit_price:.2f}"
    elif direction and exit_price:
        exec_str = f"{direction} {exit_price:.2f}"

    import datetime
    pairs = [
        ("Execution", exec_str),
        ("Exit Reason", _format_exit_reason(reason)),
        ("Timestamp", datetime.datetime.now().strftime("%b %d, %Y %I:%M:%S %p")),
    ]
    return f"{head}\n\n{format_kv_table(pairs, 'Detail', 'Value')}"


def _trade_caption(event, direction, lots, price, reason, profit,
                   htf_agree: int = -1, ema200_agree: int = -1,
                   news_blackout: int = -1, rsi_agree: int = -1,
                   sr_agree: int = -1, sr_tier: str = "",
                   symbol: str = "XAUUSD", strategy_id: str = "",
                   sl: float = 0.0, tp: float = 0.0) -> str:
    from app.tg.formatters import format_kv_table
    badge = format_asset_badge(symbol)
    import datetime
    now_str = datetime.datetime.now().strftime("%b %d, %Y %I:%M:%S %p")
    clean_reason = _format_exit_reason(reason)

    if event == "close":
        if profit > 0:
            head = f"💰 {badge} Closed: +${profit:.2f} profit"
        elif profit < 0:
            head = f"🔻 {badge} Closed: -${abs(profit):.2f} loss"
        else:
            head = f"⚖️ {badge} Closed: breakeven"
        pairs = [
            ("Execution", f"{direction} {lots} @ {price:.2f}"),
            ("Exit Reason", clean_reason),
            ("Timestamp", now_str),
        ]
        return f"{head}\n\n{format_kv_table(pairs, 'Detail', 'Value')}"

    # For open / add:
    logo = "₿" if "BTC" in (symbol or "").upper() else "🥇"
    dir_icon = "🟢" if (direction or "").upper() == "BUY" else "🔴"
    r_raw = (reason or "").strip().lstrip("?").strip()
    r_low = r_raw.lower()
    if "same" in r_low and "wave" in r_low:
        wave_label = r_raw[0].upper() + r_raw[1:] if r_raw else f"Same {(direction or '').upper()} wave re-entry"
        head = f"{logo} {dir_icon} {wave_label} — {(direction or '').upper()} {lots:g} @ {price:.2f}"
    elif "re-entry" in r_low or "reentry" in r_low:
        t_hm = datetime.datetime.now().strftime("%H:%M")
        wave_label = f"Same {(direction or '').upper()} wave of {t_hm} re-entry"
        head = f"{logo} {dir_icon} {wave_label} — {(direction or '').upper()} {lots:g} @ {price:.2f}"
    else:
        head = f"{logo} {dir_icon} {(direction or '').upper()} {lots:g} @ {price:.2f}"

    rr_str = ""
    if sl > 0 and tp > 0:
        risk = abs(price - sl)
        reward = abs(tp - price)
        rr_str = f" (1:{reward / risk:.2f} RR)" if risk > 0 else ""

    tf = "M15" if "15" in strategy_id else ("M5" if "5" in strategy_id else "")
    strat_label = f"{tf} ({strategy_id})" if tf else (strategy_id or "—")

    pairs = [
        ("Stop Loss", f"{sl:.2f}" if sl > 0 else "—"),
        ("Take Profit", f"{tp:.2f}{rr_str}" if tp > 0 else "—"),
        ("Strategy", strat_label),
        ("Timestamp", now_str),
    ]

    warnings = []
    if news_blackout == 1:
        warnings.append("⚠️ News Blackout at entry")
    if sr_agree == 0:
        warnings.append(f"⚠️ Opposing S/R Wall ({sr_tier or '?'})")
    if htf_agree == 0:
        warnings.append("⚠️ M15 Disagrees")
    if ema200_agree == 0:
        warnings.append("⚠️ E200 Disagrees")
    if rsi_agree == 0:
        warnings.append("⚠️ RSI Disagrees")

    table = format_kv_table(pairs, "Parameter", "Value")
    if warnings:
        warn_block = "\n".join(warnings)
        return f"{head}\n\n{table}\n\n{warn_block}"
    return f"{head}\n\n{table}"


def _prune_screenshots(dir_path: Path, keep: int = _SCREENSHOT_RETENTION) -> None:
    files = sorted(dir_path.glob("*.png"), key=lambda p: p.stat().st_mtime,
                   reverse=True)
    for stale in files[keep:]:
        stale.unlink()
