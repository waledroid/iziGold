"""Trades-report engine for the mini-app's "Trades" tab (`GET /api/report`
in app/miniapp.py) and the basket-grouping it shares with `/api/trades`'
chart markers.

Pure functions only: every function here takes an already-open
`sqlite3.Connection` (read-only, opened by the caller) rather than owning
its own connection or any FastAPI coupling. This mirrors app/miniapp.py's
`_open_trades_db_ro` doc: this module must never write to the trading db
and must not import `app.main`/`app.db` (separate uvicorn processes, no
shared writable SignalDb instance to reuse)."""
import bisect
import calendar
import datetime as _dt
import sqlite3

from app.telegram import market_session_short


BASKETS_MAX = 30


def _norm_symbol(symbol: str | None = None, strategy_id: str | None = None) -> str:
    """Canonical asset symbol ('XAUUSD' or 'BTCUSD', or upper-cased custom symbol)
    so concurrent multi-asset baskets never collide."""
    raw = str(symbol or "").strip().upper()
    if raw:
        if "BTC" in raw:
            return "BTCUSD"
        if "XAU" in raw or "GOLD" in raw:
            return "XAUUSD"
        return raw
    strat = str(strategy_id or "").strip().lower()
    if "bit" in strat or "btc" in strat:
        return "BTCUSD"
    return "XAUUSD"


def _group_baskets(rows: list[dict], cap: int | None = BASKETS_MAX) -> list[dict]:
    """Mirrors `_basket_legs` in app/trade_report.py: a basket is the run of
    'open'/'add' rows for the SAME symbol since that symbol's previous FINAL
    'close' row, closed by that symbol's next FINAL 'close'. Non-final closes
    (a single leg stopping out or partial TP harvest while the rest of the
    basket survives) are ignored for boundary purposes -- they neither end a
    basket nor count as an entry -- but their profit IS part of the basket's
    P/L (`pl` = sum of every close row's profit inside that symbol's basket).
    `rows` must be ordered by id ascending. Trailing still-open baskets (one
    per active symbol) get `exit: None`.
    Capped to the last `cap` baskets (BASKETS_MAX for the chart markers;
    the Trades report passes None for "everything in the window").

    TWIN WARNING: `app/trade_report.py`'s `_basket_legs` implements this same
    per-symbol basket-boundary rule independently (it walks backward in SQL
    from one just-inserted row id instead of grouping a whole fetched window,
    because it only ever needs the ONE basket around a fresh trade-event).
    Both MUST agree on which rows are legs of a basket, in what order -- that
    agreement is pinned by `tests/test_basket_twins.py::
    test_basket_legs_and_group_baskets_agree_on_the_same_legs`. They
    deliberately return different SHAPES: this function's entries carry
    `ts`/`htf_agree`/`ema200_agree` (needed for the report) and no `sl`/`tp`
    (the mini-app's SQL never selects them), plus basket-level `entry_mode`/
    `strategy_id`/`reason`/`direction`/`symbol` that `_basket_legs` has no
    reason to carry. If you change the boundary rule here, change it there
    too, and vice versa."""
    baskets: list[dict] = []
    current_by_sym: dict[str, dict] = {}
    for r in rows:
        event = r.get("event")
        sym = _norm_symbol(r.get("symbol"), r.get("strategy_id"))
        if event in ("open", "add"):
            cur = current_by_sym.get(sym)
            if cur is None:
                cur = {"direction": r.get("direction"), "entries": [], "exit": None,
                       "pl": 0.0, "entry_mode": (r.get("entry_mode") or "adr"),
                       "strategy_id": r.get("strategy_id"), "reason": None,
                       "symbol": sym}
                current_by_sym[sym] = cur
            cur["entries"].append(
                {"ts": r.get("ts"), "price": r.get("price"),
                 "lots": r.get("lots"), "htf_agree": r.get("htf_agree"),
                 "ema200_agree": r.get("ema200_agree"),
                 "news_blackout": r.get("news_blackout"),
                 "rsi_agree": r.get("rsi_agree"),
                 "sr_agree": r.get("sr_agree"), "sr_tier": r.get("sr_tier")})
        elif event == "close":
            cur = current_by_sym.get(sym)
            if cur is None:
                # a close with no open basket for this symbol in the fetched
                # window is a stray boundary marker (the basket it closed
                # started before our window) -- drop it without touching any
                # other symbol's active basket.
                continue
            p = r.get("profit")
            cur["pl"] += p if isinstance(p, (int, float)) else 0.0
            if r.get("final"):
                cur["exit"] = {"ts": r.get("ts"), "price": r.get("price"),
                               "profit": r.get("profit")}
                cur["reason"] = r.get("reason")
                baskets.append(cur)
                del current_by_sym[sym]
    for cur in current_by_sym.values():
        baskets.append(cur)
    return baskets if cap is None else baskets[-cap:]


# ---- Trades report (mini-app "Trades" tab) ----------------------------------
# Broker server clock = UTC+3 (the same "GMT+3 summer" note as
# app/db.py::spread_stats). trades.ts / heartbeats.ts / signals.created_ts
# are UTC epoch seconds (service insert time); signals.bar_time is SERVER
# time (bar open on the broker clock). This constant is what turns a UTC ts
# into a broker-calendar day for the report's day boundaries and what
# aligns bar_time with trades.ts for the signal join. It MUST track the
# broker's DST switch (UTC+2 in winter for most GMT+3-summer brokers) --
# see izi §8 "Trades report" for the caveat.
SERVER_UTC_OFFSET_H = 3
REPORT_LOOKBACK_S = 45 * 86400   # rows fetched before the window start so
                                 # a basket opened earlier still groups
SIGNAL_JOIN_WINDOW_S = 4 * 3600  # signal bar open may precede the trade
                                 # by up to one H4 bar (EA runs on chart TF)
HB_AFTER_WINDOW_S = 600          # first heartbeat within 10 min after the
                                 # close = the account's "balance after"


def _server_offset_s(ts_utc: int | None = None) -> int:
    if ts_utc is not None:
        try:
            from app.config import get_broker_utc_offset_hours
            dt = _dt.datetime.fromtimestamp(ts_utc, _dt.timezone.utc)
            return get_broker_utc_offset_hours(dt) * 3600
        except Exception:
            pass
    return SERVER_UTC_OFFSET_H * 3600


def _server_date(ts_utc: int) -> _dt.date:
    """Broker-calendar date of a UTC epoch second."""
    return _dt.datetime.fromtimestamp(ts_utc + _server_offset_s(ts_utc), _dt.timezone.utc).date()


def _server_hhmm(ts_utc: int) -> str:
    return _dt.datetime.fromtimestamp(ts_utc + _server_offset_s(ts_utc),
                                      _dt.timezone.utc).strftime("%H:%M")


def _server_day_bounds_utc(day: _dt.date) -> tuple[int, int]:
    """[start, end) UTC epoch of one broker-calendar day (DST-aware, matching _server_date)."""
    mid_utc = calendar.timegm((day.year, day.month, day.day, 12, 0, 0))
    start = calendar.timegm((day.year, day.month, day.day, 0, 0, 0)) - _server_offset_s(mid_utc)
    return start, start + 86400


def _server_month_bounds_utc(year: int, month: int) -> tuple[int, int]:
    start_mid = calendar.timegm((year, month, 1, 12, 0, 0))
    start = calendar.timegm((year, month, 1, 0, 0, 0)) - _server_offset_s(start_mid)
    ny, nm = (year + 1, 1) if month == 12 else (year, month + 1)
    end_mid = calendar.timegm((ny, nm, 1, 12, 0, 0))
    end = calendar.timegm((ny, nm, 1, 0, 0, 0)) - _server_offset_s(end_mid)
    return start, end


def _table_cols(conn: sqlite3.Connection, table: str) -> set[str]:
    try:
        return {r[1] for r in conn.execute(f"PRAGMA table_info({table})").fetchall()}
    except Exception:
        return set()


def _flag(entries, key):
    """The verdict (`key`, e.g. "htf_agree"/"ema200_agree") recorded on a
    basket's FIRST leg. None when unknown (-1, or no entry row carried the
    column)."""
    for e in sorted(entries, key=lambda x: x.get("ts") or 0):
        v = e.get(key)
        if v is None or int(v) < 0:
            continue
        return bool(int(v))
    return None


def _first_str(entries, key):
    """The first non-empty string value of `key` recorded on a basket's
    entries, ordered by ts. "" when no entry carried one."""
    for e in sorted(entries, key=lambda x: x.get("ts") or 0):
        v = e.get(key)
        if v:
            return str(v)
    return ""


def _htf_flag(entries):
    """The higher-timeframe verdict recorded on a basket's FIRST leg.
    None when unknown (-1, or no entry row carried the column)."""
    return _flag(entries, "htf_agree")


def _ema200_flag(entries):
    """The EMA-200 (own-timeframe) verdict recorded on a basket's FIRST leg.
    None when unknown (-1, or no entry row carried the column)."""
    return _flag(entries, "ema200_agree")


def _fetch_closed_baskets(conn: sqlite3.Connection, start_utc: int, end_utc: int) -> list[dict]:
    """All baskets whose FINAL close falls in [start_utc, end_utc), with
    the entry-signal join (regime / AI direction) and balance-after
    already resolved. Rows are read from `start_utc - REPORT_LOOKBACK_S`
    so a basket opened before the window still groups (its close is what
    places it in the window)."""
    cols = _table_cols(conn, "trades")
    has_mode = "entry_mode" in cols
    has_reason = "reason" in cols
    has_strat = "strategy_id" in cols
    has_htf = "htf_agree" in cols
    has_e200 = "ema200_agree" in cols
    has_news = "news_blackout" in cols
    has_rsi = "rsi_agree" in cols
    has_sr = "sr_agree" in cols
    has_sym = "symbol" in cols
    has_sl = "sl" in cols
    sel = ("SELECT id, ts, event, direction, lots, price, profit, final, "
           + ("entry_mode" if has_mode else "''") + ", "
           + ("reason" if has_reason else "''") + ", "
           + ("strategy_id" if has_strat else "''") + ", "
           + ("htf_agree" if has_htf else "-1") + ", "
           + ("ema200_agree" if has_e200 else "-1") + ", "
           + ("news_blackout" if has_news else "-1") + ", "
           + ("rsi_agree" if has_rsi else "-1") + ", "
           + ("sr_agree" if has_sr else "-1") + ", "
           + ("sr_tier" if has_sr else "''") + ", "
           + ("symbol" if has_sym else "'XAUUSD'") + ", "
           + ("sl" if has_sl else "0.0")
           + " FROM trades WHERE ts >= ? AND ts < ? ORDER BY id ASC")
    raw = conn.execute(sel, (start_utc - REPORT_LOOKBACK_S, end_utc)).fetchall()
    rows = [{"id": r[0], "ts": r[1], "event": r[2], "direction": r[3], "lots": r[4],
             "price": r[5], "profit": r[6], "final": r[7], "entry_mode": r[8],
             "reason": r[9], "strategy_id": r[10], "htf_agree": r[11],
             "ema200_agree": r[12], "news_blackout": r[13], "rsi_agree": r[14],
             "sr_agree": r[15], "sr_tier": r[16],
             "symbol": _norm_symbol(r[17], r[10]),
             "sl": float(r[18] or 0.0)}
            for r in raw]
    baskets = [b for b in _group_baskets(rows, cap=None)
               if b.get("exit") and isinstance(b["exit"].get("ts"), (int, float))
               and start_utc <= b["exit"]["ts"] < end_utc]
    # Map (symbol, ts) -> recorded initial SL on open/add rows without mutating _group_baskets entry shape
    sl_by_sym_ts: dict[tuple[str, int], float] = {}
    for r in rows:
        if r.get("event") in ("open", "add") and float(r.get("sl") or 0.0) > 0.0:
            key = (r["symbol"], int(r["ts"]))
            if key not in sl_by_sym_ts:
                sl_by_sym_ts[key] = float(r["sl"])
    if not baskets:
        return []
    first_open = min((e["ts"] for b in baskets for e in b["entries"]
                      if isinstance(e.get("ts"), (int, float))), default=start_utc)

    # -- entry-signal join: nearest active BUY/SELL signal (same symbol & direction)
    #    whose bar open (bar_time is server time -> minus offset) sits at or
    #    just before the basket's first entry.
    signals: list[tuple] = []
    try:
        scols = _table_cols(conn, "signals")
        active_expr = "COALESCE(is_active, 1)" if "is_active" in scols else "1"
        sym_expr = "symbol" if "symbol" in scols else "'XAUUSD'"
        strat_expr = "strategy_id" if "strategy_id" in scols else "''"
        signals = conn.execute(
            "SELECT bar_time, signal, direction, confidence, regime, verdict, ai_available, "
            + sym_expr + ", " + strat_expr
            + " FROM signals WHERE signal IN ('BUY','SELL') AND " + active_expr + " = 1"
            + " AND bar_time >= ? AND bar_time < ? ORDER BY bar_time ASC",
            (first_open - SIGNAL_JOIN_WINDOW_S + _server_offset_s(),
             end_utc + _server_offset_s() + 60)).fetchall()
    except Exception:
        signals = []
    sig_utc = [
        (int(s[0]) - _server_offset_s(), s[1], s[2], s[3], s[4], s[5], s[6],
         _norm_symbol(s[7], s[8]))
        for s in signals
    ]

    # -- heartbeats for balance-after
    hbs: list[tuple] = []
    try:
        hbs = conn.execute(
            "SELECT ts, balance FROM heartbeats WHERE ts >= ? AND ts < ?"
            " AND balance IS NOT NULL ORDER BY ts ASC",
            (start_utc - REPORT_LOOKBACK_S, end_utc + HB_AFTER_WINDOW_S)).fetchall()
    except Exception:
        hbs = []

    hb_ts = [h[0] for h in hbs]

    out = []
    # Running carry for the balance-after fallback: when several baskets
    # close inside ONE heartbeat gap (bridge/PC offline through consecutive
    # trades) each of them must add the CUMULATIVE pl since that heartbeat,
    # not just its own -- otherwise every basket after the first shows a
    # confidently wrong balance. Reset whenever a real post-close heartbeat
    # anchors again. Baskets are walked in close_ts order for this reason.
    carry_hb_idx = None      # index into hbs of the stale heartbeat in use
    carry_pl = 0.0           # cumulative pl of baskets closed since it
    for b in sorted(baskets, key=lambda x: x["exit"]["ts"]):
        entries = [e for e in b["entries"] if isinstance(e.get("ts"), (int, float))]
        open_ts = min((e["ts"] for e in entries), default=b["exit"]["ts"])
        close_ts = b["exit"]["ts"]
        direction = (b.get("direction") or "").upper()
        # lot-weighted average entry
        tot_l = sum(e["lots"] for e in entries if isinstance(e.get("lots"), (int, float)))
        if tot_l > 0:
            entry_px = sum(e["price"] * e["lots"] for e in entries
                           if isinstance(e.get("lots"), (int, float))
                           and isinstance(e.get("price"), (int, float))) / tot_l
        else:
            pxs = [e["price"] for e in entries if isinstance(e.get("price"), (int, float))]
            entry_px = (sum(pxs) / len(pxs)) if pxs else None
        # Initial stop-loss recorded on the basket's opening leg (for historical R:R boxes)
        b_sym_key = _norm_symbol(b.get("symbol"), b.get("strategy_id"))
        sl_vals = [sl_by_sym_ts[(b_sym_key, int(e["ts"]))]
                   for e in sorted(entries, key=lambda x: x.get("ts") or 0)
                   if (b_sym_key, int(e["ts"])) in sl_by_sym_ts]
        first_sl = round(sl_vals[0], 2) if sl_vals else None
        # signal join (must match both symbol and direction)
        b_sym = _norm_symbol(b.get("symbol"), b.get("strategy_id"))
        sig = None
        for s in reversed(sig_utc):
            if s[0] > open_ts + 60:
                continue
            if s[0] < open_ts - SIGNAL_JOIN_WINDOW_S:
                break
            if s[1] == direction and s[7] == b_sym:
                sig = s
                break
        regime = sig[4] if sig else None
        ai_dir = sig[2] if sig else None
        ai_avail = bool(sig[6]) if (sig and sig[6] is not None) else bool(sig)
        ai = None
        if sig and ai_avail and ai_dir in ("bullish", "bearish"):
            want = "bullish" if direction == "BUY" else "bearish"
            ai = "agree" if ai_dir == want else "disagree"
        # balance after: first heartbeat within HB_AFTER_WINDOW_S after the
        # close (the account already reflects the deal); else the last one
        # before it plus this basket's P/L; else unknown.
        bal = None
        bal_src = None
        if hb_ts:
            i = bisect.bisect_left(hb_ts, close_ts)
            if i < len(hb_ts) and hb_ts[i] <= close_ts + HB_AFTER_WINDOW_S:
                bal, bal_src = hbs[i][1], "hb_after"
                carry_hb_idx, carry_pl = None, 0.0
            elif i > 0:
                if carry_hb_idx != i - 1:
                    carry_hb_idx, carry_pl = i - 1, 0.0
                carry_pl += (b.get("pl") or 0.0)
                bal, bal_src = hbs[i - 1][1] + carry_pl, "hb_before+pl"
        out.append({
            "open_ts": open_ts, "close_ts": close_ts,
            "day": _server_date(close_ts).isoformat(),
            "time": _server_hhmm(close_ts),
            "symbol": b.get("symbol") or "XAUUSD",
            "direction": direction or None,
            "mode": (b.get("entry_mode") or "adr").lower(),
            "entries": len(entries),
            "lots": round(tot_l, 2),
            "entry": (round(entry_px, 2) if isinstance(entry_px, (int, float)) else None),
            "sl": first_sl,
            "exit": b["exit"].get("price"),
            "reason": b.get("reason") or "",
            "pl": round(b.get("pl") or 0.0, 2),
            "balance_after": bal, "balance_src": bal_src,
            "regime": regime,
            # M15 agreement as the EA judged it at ENTRY (the first leg):
            # True / False / None when unknown. Older rows are backfilled by
            # scripts/backfill_htf_agree.py.
            "m15": _htf_flag(entries),
            # EMA-200 (own-timeframe) agreement, same shape, backfilled by
            # scripts/backfill_ema200_agree.py.
            "e200": _ema200_flag(entries),
            # Entered inside a news blackout window (owner 2026-09-01:
            # blackout raises a proposal instead of blocking) — first leg's
            # verdict; True / False / None when unknown.
            "news": _flag(entries, "news_blackout"),
            # RSI(14, lane TF) verdict at entry (2026-09-02, report-only):
            # True = agreed (BUY<70 / SELL>30), False = disagreed, None
            # when unknown (older rows).
            "rsi": _flag(entries, "rsi_agree"),
            # S/R zone verdict at entry (2026-09-05, report-only): True =
            # clear, False = wall, None unknown; sr_tier = the wall's tier.
            "sr": _flag(entries, "sr_agree"),
            "sr_tier": _first_str(entries, "sr_tier"),
            # Which market session the trade was OPENED in -- entry time is
            # what the session describes, not the exit.
            "session": market_session_short(
                _dt.datetime.fromtimestamp(open_ts, _dt.UTC)),
            "ai": ai, "ai_direction": ai_dir,
            "ai_confidence": sig[3] if sig else None,
            "ai_verdict": sig[5] if sig else None,
            "strategy_id": b.get("strategy_id"),
        })
    return out


def _fmt_day_label(day: _dt.date) -> str:
    return day.strftime("%b %d").replace(" 0", " ")


def _summarize_baskets(baskets: list[dict]) -> dict:
    n = len(baskets)
    wins = sum(1 for b in baskets if b["pl"] > 0)
    losses = sum(1 for b in baskets if b["pl"] < 0)
    pl = round(sum(b["pl"] for b in baskets), 2)
    win_pct = round(100.0 * wins / n, 1) if n else 0.0
    gold_b = [b for b in baskets if "BTC" not in (b.get("symbol") or "XAUUSD").upper()]
    btc_b = [b for b in baskets if "BTC" in (b.get("symbol") or "XAUUSD").upper()]
    return {
        "pl": pl,
        "trades": n,
        "wins": wins,
        "losses": losses,
        "win_pct": win_pct,
        "gold": {
            "pl": round(sum(b["pl"] for b in gold_b), 2),
            "trades": len(gold_b),
            "wins": sum(1 for b in gold_b if b["pl"] > 0),
            "losses": sum(1 for b in gold_b if b["pl"] < 0),
        },
        "btc": {
            "pl": round(sum(b["pl"] for b in btc_b), 2),
            "trades": len(btc_b),
            "wins": sum(1 for b in btc_b if b["pl"] > 0),
            "losses": sum(1 for b in btc_b if b["pl"] < 0),
        },
    }


def _empty_period_summary() -> dict:
    zero_asset = {"pl": 0.0, "trades": 0, "wins": 0, "losses": 0}
    zero = {"pl": 0.0, "trades": 0, "wins": 0, "losses": 0, "win_pct": 0.0,
            "gold": dict(zero_asset), "btc": dict(zero_asset)}
    return {"today": dict(zero), "week": dict(zero), "month": dict(zero)}


def build_periodic_summary(conn: sqlite3.Connection, now_utc: int | None = None) -> dict:
    """Single-source Daily (Today), Weekly (This Week), and Monthly (This Month)
    performance summary with Gold vs Bitcoin breakdown."""
    import time as _time
    now_s = int(_time.time()) if now_utc is None else int(now_utc)
    today_day = _server_date(now_s)
    today_start, today_end = _server_day_bounds_utc(today_day)
    monday = today_day - _dt.timedelta(days=today_day.weekday())
    week_start, _ = _server_day_bounds_utc(monday)
    week_end = week_start + 7 * 86400
    month_start, month_end = _server_month_bounds_utc(today_day.year, today_day.month)

    span_start = min(today_start, week_start, month_start)
    span_end = max(today_end, week_end, month_end)
    try:
        all_baskets = _fetch_closed_baskets(conn, span_start, span_end)
    except Exception:
        return _empty_period_summary()

    today_b = [b for b in all_baskets if today_start <= b["close_ts"] < today_end]
    week_b = [b for b in all_baskets if week_start <= b["close_ts"] < week_end]
    month_b = [b for b in all_baskets if month_start <= b["close_ts"] < month_end]
    return {
        "today": _summarize_baskets(today_b),
        "week": _summarize_baskets(week_b),
        "month": _summarize_baskets(month_b),
    }


def _report_month(conn: sqlite3.Connection, year: int, month: int) -> dict:
    start, end = _server_month_bounds_utc(year, month)
    baskets = _fetch_closed_baskets(conn, start, end)
    by_day: dict[str, list[dict]] = {}
    for b in baskets:
        by_day.setdefault(b["day"], []).append(b)
    days = []
    for day in sorted(by_day):
        rows = by_day[day]
        wins = sum(1 for r in rows if r["pl"] > 0)
        losses = sum(1 for r in rows if r["pl"] < 0)
        regimes: dict[str, int] = {}
        for r in rows:
            regimes[r["regime"] or "unknown"] = regimes.get(r["regime"] or "unknown", 0) + 1
        last = max(rows, key=lambda r: r["close_ts"])
        gold_pl = round(sum(r["pl"] for r in rows if "BTC" not in (r.get("symbol") or "XAUUSD").upper()), 2)
        btc_pl = round(sum(r["pl"] for r in rows if "BTC" in (r.get("symbol") or "XAUUSD").upper()), 2)
        days.append({
            "date": day,
            "label": _fmt_day_label(_dt.date.fromisoformat(day)),
            "trades": len(rows), "wins": wins, "losses": losses,
            "pl": round(sum(r["pl"] for r in rows), 2),
            "gold_pl": gold_pl, "btc_pl": btc_pl,
            "balance_end": last["balance_after"],
            "regimes": regimes,
        })
    n = len(baskets)
    wins = sum(1 for b in baskets if b["pl"] > 0)
    rw: dict[str, dict] = {}
    for b in baskets:
        k = b["regime"] or "unknown"
        d = rw.setdefault(k, {"trades": 0, "wins": 0})
        d["trades"] += 1
        d["wins"] += 1 if b["pl"] > 0 else 0
    for d in rw.values():
        d["win_pct"] = round(100.0 * d["wins"] / d["trades"], 1) if d["trades"] else None
    best = max(days, key=lambda d: d["pl"]) if days else None
    worst = min(days, key=lambda d: d["pl"]) if days else None
    return {
        "view": "month", "month": f"{year:04d}-{month:02d}",
        "server_utc_offset_h": SERVER_UTC_OFFSET_H,
        "days": days,
        "periods": build_periodic_summary(conn),
        "footer": {
            "pl": round(sum(b["pl"] for b in baskets), 2),
            "trades": n, "wins": wins,
            "win_pct": round(100.0 * wins / n, 1) if n else None,
            "best_day": ({"date": best["date"], "label": best["label"], "pl": best["pl"]}
                         if best else None),
            "worst_day": ({"date": worst["date"], "label": worst["label"], "pl": worst["pl"]}
                          if worst else None),
        },
        "regime_winrates": rw,
        "equity": [d["balance_end"] for d in days],
    }


def _report_day(conn: sqlite3.Connection, day: _dt.date) -> dict:
    start, end = _server_day_bounds_utc(day)
    # today: up to now (rows can't be in the future anyway; the bound is
    # documented rather than enforced)
    rows = _fetch_closed_baskets(conn, start, end)
    n = len(rows)
    wins = sum(1 for r in rows if r["pl"] > 0)
    return {
        "view": "day", "date": day.isoformat(),
        "label": _fmt_day_label(day),
        "server_utc_offset_h": SERVER_UTC_OFFSET_H,
        "rows": rows,
        "periods": build_periodic_summary(conn),
        "footer": {
            "pl": round(sum(r["pl"] for r in rows), 2),
            "trades": n, "wins": wins,
            "losses": sum(1 for r in rows if r["pl"] < 0),
        },
    }


def _empty_report(view: str, key: str) -> dict:
    if view == "day":
        return {"view": "day", "date": key, "label": "", "rows": [],
                "server_utc_offset_h": SERVER_UTC_OFFSET_H,
                "periods": _empty_period_summary(),
                "footer": {"pl": 0.0, "trades": 0, "wins": 0, "losses": 0}}
    return {"view": "month", "month": key, "days": [],
            "server_utc_offset_h": SERVER_UTC_OFFSET_H,
            "periods": _empty_period_summary(),
            "footer": {"pl": 0.0, "trades": 0, "wins": 0, "win_pct": None,
                       "best_day": None, "worst_day": None},
            "regime_winrates": {}, "equity": []}
