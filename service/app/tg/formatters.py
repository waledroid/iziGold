"""Telegram message formatting and helpers for iziWave."""

from __future__ import annotations

import json
import sys
import time
from datetime import datetime
from zoneinfo import ZoneInfo

from app.asset_registry import get_asset
from app.tg.keyboards import BTC_STRATEGY_LANES, STRATEGY_LANES, kb

_ICON = {"confirm": "✅", "conflict": "⚠️", "neutral": "➖"}

# Channel privacy filter: account-level figures are replaced with this
# marker in every channel-bound text (spec: members see how trades
# perform, never what the account is worth).
REDACTED = "•••"

_PARIS_TZ = ZoneInfo("Europe/Paris")


def market_session(dt: datetime | None = None) -> str:
    """Label the current market session by Europe/Paris local time (DST-proof
    via zoneinfo). `dt` (aware datetime) is injectable for tests; defaults to
    now."""
    if dt is None:
        dt = datetime.now(_PARIS_TZ)
    else:
        dt = dt.astimezone(_PARIS_TZ)
    minutes = dt.hour * 60 + dt.minute
    bands = [
        (60, 540, "Asian session"),            # 01:00-09:00
        (540, 600, "London open"),              # 09:00-10:00
        (600, 840, "London morning"),            # 10:00-14:00
        (840, 930, "London+NY overlap · US data window"),  # 14:00-15:30
        (930, 1080, "London+NY overlap"),        # 15:30-18:00
        (1080, 1200, "New York afternoon"),      # 18:00-20:00
        (1200, 1320, "Late New York"),           # 20:00-22:00
        (1320, 1380, "NY close / pre-rollover"),  # 22:00-23:00
    ]
    for start, end, label in bands:
        if start <= minutes < end:
            return label
    return "Rollover — thin market"  # 23:00-01:00, wraps midnight


# Short forms for table columns. Kept HERE, beside market_session(), so the
# band definitions have exactly one home -- a second table elsewhere would
# drift the moment the bands change.
SESSION_SHORT = {
    "Asian session": "Asia",
    "London open": "LDN open",
    "London morning": "London",
    "London+NY overlap \u00b7 US data window": "LDN+NY data",
    "London+NY overlap": "LDN+NY",
    "New York afternoon": "NY",
    "Late New York": "Late NY",
    "NY close / pre-rollover": "NY close",
    "Rollover \u2014 thin market": "Rollover",
}


def market_session_short(dt: datetime | None = None) -> str:
    """Column-width label for the same bands market_session() names."""
    return SESSION_SHORT.get(market_session(dt), "\u2014")


# Compact header underline length (15 chars) to prevent line-wrapping on mobile portrait screens
_TABLE_DIVIDER_LEN = 15


def format_kv_table(pairs: list[tuple[str, str]], col1_name: str = "Metric", col2_name: str = "Value") -> str:
    """Format a 2-column key-value table with clean spacing and a compact divider."""
    if not pairs:
        return ""
    c1_w = max(len(col1_name), max(len(str(k)) for k, _ in pairs))
    c2_w = max(len(col2_name), max(len(str(v)) for _, v in pairs))
    divider = "─" * min(c1_w + 3 + c2_w, _TABLE_DIVIDER_LEN)
    lines = [f"{col1_name.ljust(c1_w)}   {col2_name}", divider]
    for k, v in pairs:
        lines.append(f"{str(k).ljust(c1_w)}   {str(v)}")
    return "\n".join(lines)


def format_grid_table(headers: list[str], rows: list[list[str]]) -> str:
    """Format a multi-column table with aligned widths and a compact divider."""
    if not rows:
        return ""
    widths = [len(h) for h in headers]
    for row in rows:
        for i, cell in enumerate(row):
            if i < len(widths):
                widths[i] = max(widths[i], len(str(cell)))
            else:
                widths.append(len(str(cell)))
    header_line = "  ".join(h.ljust(widths[i]) for i, h in enumerate(headers))
    divider = "─" * min(len(header_line), _TABLE_DIVIDER_LEN)
    lines = [header_line, divider]
    for row in rows:
        line = "  ".join(str(cell).ljust(widths[i]) for i, cell in enumerate(row))
        lines.append(line)
    return "\n".join(lines)


def format_report(req, resp) -> str:
    if getattr(resp, "grade_pending", False):
        ai = "grading…"
    else:
        ai = (f"{resp.direction} {resp.confidence:.0%} — {resp.verdict} {_ICON.get(resp.verdict, '')}".strip())
        if not resp.ai_available:
            ai = "AI unavailable ❌"
    sym = getattr(req, "symbol", "XAUUSD")
    badge = get_asset(sym).badge
    head = f"{badge} {sym} {req.timeframe} — {req.signal}"
    pairs = [
        ("Strategy", str(req.signal)),
        ("AI Forecast", ai),
        ("Regime", str(resp.regime)),
        ("Mode", str(resp.mode)),
    ]
    return f"{head}\n\n{format_kv_table(pairs, 'Metric', 'Value')}"


_ENTRY_KIND_LABELS = {
    "flip": "Flip",
    "flip_catchup": "Flip · Catch-up",
    "reentry": "Re-Entry",
    "reentry_pullback": "Re-Entry · Pullback",
    "reentry_sr_clear": "Re-Entry · S/R Clear",
    "reentry_sr_breakout": "Re-Entry · S/R Breakout",
    "reentry_wait_break": "Re-Entry · Wait Break",
}


def format_entry_kind(entry_kind: str = "", refusal_reason: str = "") -> str:
    raw = str(entry_kind or "").strip().lower()
    if raw in _ENTRY_KIND_LABELS:
        return _ENTRY_KIND_LABELS[raw]
    if raw:
        return raw.replace("_", " ").title()
    rl = str(refusal_reason or "").lower()
    if any(k in rl for k in ("re-entry", "reentry", "pullback", "breakout", "clearance", "waiting_break")):
        return "Re-Entry"
    return "Flip"


def format_refused_signal(req, resp, refusal_reason: str) -> str:
    sym = getattr(req, "symbol", "XAUUSD")
    badge = get_asset(sym).badge
    tf = getattr(req, "timeframe", "M15")
    sig = getattr(req, "signal", "BUY")
    price = req.candles[-1].c if req.candles else 0.0

    entry_kind = getattr(req, "entry_kind", "") or ""
    wave_id = int(getattr(req, "wave_id", 0) or 0)
    wave_phase = str(getattr(req, "wave_phase", "") or "").strip()
    kind_lbl = format_entry_kind(entry_kind, refusal_reason)

    refusal_text = refusal_reason
    if "outside trading window" in refusal_reason.lower():
        refusal_text = "Outside trading window (22-04 server)"

    header = f"⛔ Order REFUSED [{kind_lbl}]: {badge} {sym} {tf} {sig} @ {price:.2f}"
    if wave_id > 0:
        phase_sfx = f" ({wave_phase})" if wave_phase else ""
        return f"{header}\n🌊 Wave #{wave_id}{phase_sfx} — {refusal_text}"
    if wave_phase:
        return f"{header}\n🌊 Wave ({wave_phase}) — {refusal_text}"
    return f"{header} — {refusal_text}"


def format_proposal(kind, direction, price, resp, symbol: str = "XAUUSD") -> str:
    if getattr(resp, "grade_pending", False):
        ai = "grading…"
    else:
        ai = (f"{resp.direction} {resp.confidence:.0%} — {resp.verdict} {_ICON.get(resp.verdict, '')}".strip()
              if resp.ai_available else "AI unavailable ❌")
    head = "📥 Entry proposal" if kind == "entry" else "📤 Exit proposal"
    badge = get_asset(symbol).badge
    sym_tag = f" [{badge} {symbol}]" if symbol != "XAUUSD" else ""
    head_line = f"{head}{sym_tag}: {direction} @ {price}"
    pairs = [
        ("AI Forecast", ai),
        ("Regime", str(resp.regime)),
    ]
    table = format_kv_table(pairs, "Metric", "Value")
    if kind == "entry":
        return f"🕒 {market_session()}\n{head_line}\n\n{table}"
    return f"{head_line}\n\n{table}"


_EA_CONNECTED_MAX_AGE_S = 30


def _ea_connection_line(app) -> str:
    """First line of /status: EA connection state derived from
    app.state.latest_heartbeats | app.state.latest_heartbeat."""
    hbs = getattr(app.state, "latest_heartbeats", {})
    if len(hbs) > 1:
        parts = []
        for sym, (ts, _) in sorted(hbs.items()):
            age = time.time() - ts
            badge = f"{get_asset(sym).badge} "
            icon = "🟢" if age <= _EA_CONNECTED_MAX_AGE_S else "🔴"
            parts.append(f"{badge}{sym} {icon} ({int(age)}s ago)" if age <= _EA_CONNECTED_MAX_AGE_S else f"{badge}{sym} {icon} ({int(age // 60)}m ago)")
        return f"EA: 🟢 connected · " + " · ".join(parts)

    latest = getattr(app.state, "latest_heartbeat", None)
    if latest is None:
        return "EA: 🔴 never connected"
    ts, _ = latest
    age = time.time() - ts
    if age <= _EA_CONNECTED_MAX_AGE_S:
        return f"EA: 🟢 connected ({int(age)}s ago)"
    return f"EA: 🔴 disconnected (last seen {int(age // 60)}m ago)"


def _miniapp_healthz_url() -> str:
    from app.config import settings
    return (settings.miniapp_health_url or
            f"http://127.0.0.1:{settings.miniapp_port}/healthz")


_MINIAPP_HEALTHZ_URL = _miniapp_healthz_url()
_MINIAPP_FEED_STALE_S = 90


def _miniapp_healthz():
    """0.5 s hard cap: /status must never wait on the chart service. Plain
    urllib on purpose: an httpx.get()/Client() first call costs ~700 ms of
    SSL-context/env setup even for loopback — enough to delay every /status
    reply — while urllib answers a local HTTP probe in ~1 ms. Never raises;
    None = unreachable."""
    import urllib.request
    try:
        with urllib.request.urlopen(_MINIAPP_HEALTHZ_URL, timeout=0.5) as r:
            if r.status != 200:
                return None
            return json.loads(r.read().decode() or "{}")
    except Exception:
        return None


def _miniapp_line() -> str:
    """Second line of /status, right under the EA line: chart service +
    data feed state in one glance. Infra state, never redacted."""
    tg = sys.modules.get("app.telegram")
    hz_func = getattr(tg, "_miniapp_healthz", _miniapp_healthz) if tg else _miniapp_healthz
    hz = hz_func()
    if not hz or not hz.get("ok"):
        return "Mini app: 🔴 down"
    age = hz.get("feed_age_s")
    if age is None:
        up = hz.get("uptime_s") or 0
        return ("Mini app: 🟡 up, waiting for data" if up < _MINIAPP_FEED_STALE_S
                else "Mini app: 🟡 up, no data (bridge?)")
    if age > _MINIAPP_FEED_STALE_S:
        return f"Mini app: 🟡 up, no data for {int(age // 60)}m (bridge?)"
    return f"Mini app: 🟢 connected (feed {age:.0f}s ago)"


def _ai_status_line(app) -> str:
    db = getattr(app.state, "db", None)
    ai_on = db.ai_enabled() if db is not None and hasattr(db, "ai_enabled") else False
    if not ai_on:
        return "🤖 AI: OFF (Strategy Sovereign)"
    agent = getattr(app.state, "agent", None)
    from app.config import settings as _cfg
    model = getattr(_cfg, "agent_model", "trading-llm")
    if agent is None or not getattr(_cfg, "agent_api_key", None):
        return f"⚠️ AI: DEGRADED ({model} missing API key)"
    acc_str = ""
    try:
        sc = db.agent_scorecard() if hasattr(db, "agent_scorecard") else {}
        overall = sc.get("overall", {})
        acc = overall.get("accuracy_pct")
        res = overall.get("resolved", 0)
        if acc is not None and res > 0:
            acc_str = f" · Acc: {acc:.1f}% (n={res})"
    except Exception:
        pass
    return f"🤖 AI: Ready · {model}{acc_str}"


def _format_status(app, redacted=False) -> str:
    latest = getattr(app.state, "latest_heartbeat", None)
    hbs = getattr(app.state, "latest_heartbeats", {})
    connection = _ea_connection_line(app)
    session_line = f"🕒 {market_session()}"
    miniapp_line = _miniapp_line()
    ai_line = _ai_status_line(app)

    if latest is None and not hbs:
        return f"{session_line}\n{connection}\n{miniapp_line}\n{ai_line}\nno heartbeat yet"

    lines = [session_line, connection, miniapp_line]
    if len(hbs) > 1:
        if any(getattr(h, "algo_trading", True) is False for _, h in hbs.values()):
            lines.append("⚠️ ALGO TRADING OFF — MT5 cannot execute trades")
    else:
        _, single_hb = latest if latest is not None else next(iter(hbs.values()))
        if getattr(single_hb, "algo_trading", True) is False:
            lines.append("⚠️ ALGO TRADING OFF — MT5 cannot execute trades")
    lines.append(ai_line)
    lines.append("")

    target_hbs = hbs if len(hbs) > 1 else ({"XAUUSD": latest} if latest else {})
    if not target_hbs and hbs:
        target_hbs = hbs

    primary_hb = (latest[1] if latest is not None else next(iter(hbs.values()))[1])
    if not redacted:
        if len(target_hbs) > 1:
            total_floating = sum(getattr(h, "floating_pl", 0.0) for _, h in target_hbs.values())
            m_pairs = [
                ("Balance", f"${primary_hb.balance:g}"),
                ("Equity", f"${primary_hb.equity}"),
                ("Floating", f"{total_floating:+g}"),
            ]
        else:
            m_pairs = [
                ("Balance", f"${primary_hb.balance:g}"),
                ("Equity", f"${primary_hb.equity}"),
                ("Floating", f"{primary_hb.floating_pl:+g}"),
            ]
        lines.append(format_kv_table(m_pairs, "Financials", "Amount"))
        money = _money_line(app)
        if money:
            lines.append(money)
        lines.append("")

    from app.config import is_weekend_market, is_gold_active_window
    lane_headers = ["Asset", "Strategy", "Mode", "State"]
    lane_rows = []
    all_positions = []
    db = getattr(app.state, "db", None)
    mode = db.exec_mode().upper() if db is not None and hasattr(db, "exec_mode") else "?"

    for sym, (_, h) in sorted(target_hbs.items()):
        badge = "₿" if "BTC" in sym.upper() else "🥇"
        st = h.active_strategy
        pending = getattr(app.state, "pending_switch", None)
        if pending and pending != st and (("bit" in pending.lower()) == ("bit" in sym.lower())):
            st = f"{st}→{pending}"
        is_paused = db.entries_paused(sym) if db and hasattr(db, "entries_paused") else False
        if "XAU" in sym.upper() and is_weekend_market():
            state_label = "🌙 Closed (Weekend)"
        elif "XAU" in sym.upper() and not is_gold_active_window():
            state_label = "🌙 Closed (04-22)"
        elif is_paused:
            state_label = "🔴 Stopped"
        elif "BTC" in sym.upper():
            state_label = "⚡ Running (24/7)"
        else:
            state_label = "🟢 Running"
        lane_rows.append([f"[{badge} {sym}]", st, mode, state_label])
        for p in getattr(h, "positions", []):
            all_positions.append((sym, p))

    lines.append(format_grid_table(lane_headers, lane_rows))
    lines.append("")

    for sym, (_, h) in sorted(target_hbs.items()):
        badge = "₿" if "BTC" in sym.upper() else "🥇"
        if getattr(h, "kill_switch", False):
            lines.append(f"⛔ [{badge} {sym}] KILL SWITCH TRIPPED — trading halted")
        else:
            prot = f"🛡 [{badge} {sym}] Protection armed" if len(target_hbs) > 1 else "🛡 Protection armed"
            if getattr(h, "hwm", 0) and not redacted:
                dd = max(0.0, (1 - h.equity / h.hwm) * 100)
                prot += f" · DD {dd:.1f}%" if len(target_hbs) > 1 else f" · drawdown {dd:.1f}%"
            daily_loss_pct = getattr(h, "daily_loss_pct", 0.0) or 0.0
            brake_reset = getattr(h, "brake_reset", False)
            if daily_loss_pct > 0 or brake_reset:
                prot += f" · daily loss {daily_loss_pct:.0f}%"
                if brake_reset:
                    prot += " since reset"
            lines.append(prot)
    lines.append("")

    if all_positions:
        pos_headers = ["Position", "Lots", "Price", "P/L"]
        pos_rows = []
        for sym, p in all_positions:
            badge = "₿" if "BTC" in sym.upper() else "🥇"
            sym_tag = f"[{badge} {sym}]" if len(target_hbs) > 1 else ""
            pos_label = f"#{p.ticket} {p.direction} {sym_tag}".strip()
            pos_rows.append([
                pos_label,
                f"{p.lots:g}",
                f"{p.open_price:g}",
                f"{p.profit:+g}",
            ])
        lines.append(f"📬 Positions ({len(all_positions)}):")
        lines.append(format_grid_table(pos_headers, pos_rows))
    else:
        lines.append("📭 No open positions")

    return "\n".join(lines).strip()


def _format_stats(app) -> str:
    stats = app.state.db.stats()
    by_strategy = stats.get("by_strategy") or {}
    if not by_strategy:
        return "no stats yet"
    pnl = (app.state.db.strategy_pnl()
           if hasattr(app.state.db, "strategy_pnl") else {})
    head = "📈 Strategy Hit Rates"
    headers = ["Strategy", "Signals", "Resolved", "Hit %", "Avg Move", "P/L"]
    rows = []
    for sid, s in by_strategy.items():
        if sid in pnl:
            tot, n = pnl[sid]
            pnl_str = f"{_fmt_money(tot)} ({n} trade{'s' if n != 1 else ''})"
        else:
            pnl_str = "—"
        rows.append([
            sid,
            str(s.get("signals", 0)),
            str(s.get("resolved", 0)),
            f"{s.get('hit_pct', 0)}%",
            str(s.get("avg_move", 0)),
            pnl_str,
        ])
    table = format_grid_table(headers, rows)
    footer = f"\nTotal resolved: {stats.get('resolved', 0)} signals"
    return f"{head}\n\n{table}\n{footer}"


def _format_fib(app, redacted: bool = False) -> str:
    """Fast daily Fib Engine snapshot: live XAU/BTC Fib state + A/B scorecard."""
    sections = ["📐 Fib Engine Status & Scorecard"]

    # 1. Live per-symbol Fib telemetry from latest heartbeats
    latest_hbs = getattr(app.state, "latest_heartbeats", {}) or {}
    live_rows = []
    now = time.time()
    for sym in ("XAUUSD", "BTCUSD"):
        pair = latest_hbs.get(sym)
        if not pair:
            continue
        ts, hb = pair
        age_s = max(0, int(now - ts))
        regime = getattr(hb, "active_regime", "") or "—"
        fib_st = getattr(hb, "fib_state", "") or "—"
        tag = "🥇 XAU" if sym == "XAUUSD" else "₿ BTC"
        live_rows.append([tag, regime, fib_st, f"{age_s}s"])
    if live_rows:
        sections.append(format_grid_table(["Asset", "Regime", "Live Fib", "Age"], live_rows))
    else:
        sections.append("Live Fib: waiting for EA heartbeat")

    # 2. A/B Fib Scorecard from SQLite trades
    db = getattr(app.state, "db", None)
    sc = db.fib_scorecard() if (db is not None and hasattr(db, "fib_scorecard")) else {}
    by_mode = sc.get("by_mode") or {}
    mode_labels = (
        ("fib_full", "Fib Full"),
        ("fib_on", "Fib Filter"),
        ("fib_trade", "Fib Trade"),
        ("fib_off", "Fib OFF"),
        ("legacy", "Legacy"),
    )
    sc_rows = []
    for key, label in mode_labels:
        m = by_mode.get(key)
        if not m or int(m.get("trades", 0)) <= 0:
            continue
        pf = m.get("profit_factor")
        pf_str = f"{pf:.2f}" if pf is not None else "—"
        pnl_str = REDACTED if redacted else _fmt_money(float(m.get("net_pnl", 0.0)))
        sc_rows.append([
            label,
            f"{m['trades']} ({m['wins']}W)",
            f"{m['win_rate_pct']:.1f}%",
            pf_str,
            pnl_str,
        ])
    if sc_rows:
        sections.append(format_grid_table(["Mode", "Trades", "Win %", "PF", "Net P/L"], sc_rows))
    else:
        sections.append("Scorecard: no closed trades recorded yet")

    # 3. Entry retracement buckets
    by_ret = sc.get("by_retrace_bucket") or {}
    ret_parts = []
    for key, lbl in (("early_<50", "<50%"), ("mid_50_786", "50-78.6%"), ("late_>=786", ">=78.6%")):
        b = by_ret.get(key)
        if b and int(b.get("trades", 0)) > 0:
            pnl_s = "" if redacted else f" {_fmt_money(float(b.get('net_pnl', 0.0)))}"
            ret_parts.append(f"{lbl}: {b['win_rate_pct']:.0f}% ({b['trades']}){pnl_s}")
    if ret_parts:
        sections.append("Entry Buckets: " + " | ".join(ret_parts))

    return "\n\n".join(sections)


def _format_report(app) -> tuple:
    """Single-source Daily, Weekly, and Monthly multi-asset performance report."""
    from app.reports import build_periodic_summary
    from app.tg.keyboards import REPORT_INLINE_KB
    db = getattr(app.state, "db", None)
    conn = getattr(db, "conn", None) if db is not None else None
    if conn is None:
        return ("📊 Performance Report\n\nNo database connection.", REPORT_INLINE_KB())
    periods = build_periodic_summary(conn)
    head = "📊 Performance Report"
    headers = ["Period", "P/L", "Win Rate", "Gold", "BTC"]
    rows = []
    for label, key in (("Today", "today"), ("This Week", "week"), ("This Month", "month")):
        p = periods[key]
        if p["trades"] == 0:
            rows.append([label, "$0.00", "0% (0)", "$0.00 (0)", "$0.00 (0)"])
        else:
            pl_str = _fmt_money(p["pl"])
            wr_str = f"{p['win_pct']:.0f}% ({p['wins']}W/{p['losses']}L)"
            g = p["gold"]
            b = p["btc"]
            g_str = f"{_fmt_money(g['pl'])} ({g['trades']})"
            b_str = f"{_fmt_money(b['pl'])} ({b['trades']})"
            rows.append([label, pl_str, wr_str, g_str, b_str])
    table = format_grid_table(headers, rows)
    return (f"{head}\n\n{table}", REPORT_INLINE_KB())


def _fmt_money(amount: float) -> str:
    """-3.2 -> '-$3.20', 12.5 -> '+$12.50' — signed, dollar, 2 decimals."""
    sign = "+" if amount >= 0 else "-"
    return f"{sign}${abs(amount):.2f}"


def _period_starts() -> tuple:
    """(today_start, week_start) as epoch seconds, LOCAL time: today =
    local midnight, week = the most recent local Monday midnight."""
    now = time.localtime()
    today = time.mktime((now.tm_year, now.tm_mon, now.tm_mday, 0, 0, 0,
                         0, 0, -1))
    return today, today - now.tm_wday * 86400


def _money_line(app) -> str | None:
    """'📅 Today: +$X (N trades) · Week: +$Y' from close events in the
    trades table, or None when the db can't answer."""
    db = getattr(app.state, "db", None)
    if db is None or not hasattr(db, "realized_pnl"):
        return None
    today_start, week_start = _period_starts()
    today, n = db.realized_pnl(today_start)
    week, _ = db.realized_pnl(week_start)
    return (f"📅 Today: {_fmt_money(today)} ({n} trade{'s' if n != 1 else ''})"
            f" · Week: {_fmt_money(week)}")


def _format_history(app) -> str:
    trades = app.state.db.recent_trades(10)
    if not trades:
        return "no trade history yet"
    head = "🕘 Last trades:"
    headers = ["Time", "Event", "Strategy", "Side", "Lots@Price", "Detail"]
    rows = []
    closed_total, closed_n = 0.0, 0
    for t in trades:
        when = time.strftime("%H:%M:%S", time.localtime(t["ts"]))
        event = t.get("event") or ""
        strat = t.get("strategy_id") or ""
        side_val = t.get("direction") or ""
        dot = {"BUY": "🟢", "SELL": "🔴"}.get(side_val, "▫️")
        side = f"{dot} {side_val}".strip() if side_val else "—"
        lots_price = f"{t.get('lots')}@{t.get('price')}"
        reason = t.get("reason")
        if event == "close":
            profit = t.get("profit") or 0.0
            pnl_part = f"P/L {profit:+.2f}"
            detail = f"{pnl_part} ({reason})" if reason else pnl_part
            closed_total += profit
            closed_n += 1
        else:
            detail = f"({reason})" if reason else "—"
        rows.append([when, event, strat, side, lots_price, detail])
    table = format_grid_table(headers, rows)
    footer = f"\n\nΣ closed shown: {_fmt_money(closed_total)} ({closed_n})" if closed_n else ""
    return f"{head}\n\n{table}{footer}"


def _format_balance(app, redacted=False) -> str:
    """/bal reply: balance, equity, floating P/L from latest heartbeat."""
    latest = getattr(app.state, "latest_heartbeat", None)
    if latest is None:
        return "no EA heartbeat yet"
    _, hb = latest
    sign = "+" if hb.floating_pl >= 0 else "-"
    floating = f"{sign}${abs(hb.floating_pl):.2f}"
    head = "💰 Balance & Equity"
    pairs = [
        ("Balance", REDACTED if redacted else f"${hb.balance:.2f}"),
        ("Equity", REDACTED if redacted else f"${hb.equity:.2f}"),
        ("Floating", floating),
    ]
    table = format_kv_table(pairs, 'Metric', 'Value')
    money = _money_line(app) if not redacted else None
    return f"{head}\n\n{table}\n\n{money}" if money else f"{head}\n\n{table}"


def _format_mode(app) -> tuple:
    mode = app.state.db.exec_mode()
    emode = app.state.db.entry_mode()
    latest_hbs = getattr(app.state, "latest_heartbeats", {})
    has_btc = ("BTCUSD" in latest_hbs) or (app.state.latest_heartbeat and "bit" in getattr(app.state.latest_heartbeat[1], "active_strategy", "").lower())

    gold_active = "iziGold15"
    btc_active = "iziBit15"
    if "XAUUSD" in latest_hbs:
        gold_active = latest_hbs["XAUUSD"][1].active_strategy
    elif app.state.latest_heartbeat and "bit" not in app.state.latest_heartbeat[1].active_strategy.lower():
        gold_active = app.state.latest_heartbeat[1].active_strategy

    if "BTCUSD" in latest_hbs:
        btc_active = latest_hbs["BTCUSD"][1].active_strategy
    elif app.state.latest_heartbeat and "bit" in app.state.latest_heartbeat[1].active_strategy.lower():
        btc_active = app.state.latest_heartbeat[1].active_strategy

    pending = getattr(app.state, "pending_switch", None)

    from app.config import STRATEGY_ALIASES, calculate_adaptive_tier
    norm_gold = STRATEGY_ALIASES.get(gold_active, gold_active)
    norm_btc = STRATEGY_ALIASES.get(btc_active, btc_active)

    curr_eq = (app.state.latest_heartbeat[1].equity if app.state.latest_heartbeat else 1000.0)
    at_info = calculate_adaptive_tier(curr_eq)
    tier_note = f" · {at_info['tier'].upper()} (≤{at_info['max_lots']:.2f}L)" if emode == "hybrid" else ""

    def mark(label, is_active):
        return ("● " + label) if is_active else label

    head = "⚙️ Settings"
    if has_btc:
        headers = ["Setting", "Value"]
        rows = [
            ["Execution mode", f"{mode.upper()} (AUTO / MANUAL)"],
            ["Entry mode", f"{emode.upper()}{tier_note}"],
            ["Lanes", f"🥇 {gold_active} · ₿ {btc_active}"],
        ]
        kb_rows = [
            [(mark("🤖 AUTO", mode == "auto"), "mode:auto"),
             (mark("👤 MANUAL", mode == "manual"), "mode:manual")],
            [(mark("📊 ADR", emode == "adr"), "tmode:adr"),
             (mark("🎯 FIXED", emode == "fixed"), "tmode:fixed"),
             (mark("⚡ HYBRID", emode == "hybrid"), "tmode:hybrid")],
            [(mark(f"🥇 {label}", sid == norm_gold or sid == gold_active), f"strat:{sid}")
             for label, sid in STRATEGY_LANES],
            [(mark(label, sid == norm_btc or sid == btc_active), f"strat:{sid}")
             for label, sid in BTC_STRATEGY_LANES],
        ]
    else:
        active_label = (app.state.latest_heartbeat[1].active_strategy if app.state.latest_heartbeat else "")
        norm_active = STRATEGY_ALIASES.get(active_label, active_label)
        headers = ["Setting", "Value"]
        rows = [
            ["Execution mode", f"{mode.upper()} (AUTO / MANUAL)"],
            ["Entry mode", f"{emode.upper()}{tier_note}"],
            ["Strategy", active_label or "?"],
        ]
        kb_rows = [
            [(mark("🤖 AUTO", mode == "auto"), "mode:auto"),
             (mark("👤 MANUAL", mode == "manual"), "mode:manual")],
            [(mark("📊 ADR", emode == "adr"), "tmode:adr"),
             (mark("🎯 FIXED", emode == "fixed"), "tmode:fixed"),
             (mark("⚡ HYBRID", emode == "hybrid"), "tmode:hybrid")],
            [(mark(label, sid == norm_active or sid == active_label), f"strat:{sid}")
             for label, sid in STRATEGY_LANES],
        ]

    text = f"{head}\n\n{format_grid_table(headers, rows)}"
    if pending and (has_btc or pending != (app.state.latest_heartbeat[1].active_strategy if app.state.latest_heartbeat else "")):
        text += f"\n\npending: {pending} (applies on next heartbeat)"
    return (text, kb(kb_rows))


def _format_agree(app) -> tuple:
    db = app.state.db
    cur = db.htf_enforce()
    on = cur != "off"
    e200 = db.ema200_enforce()
    e200_on = e200 == "on"
    rsi = db.rsi_enforce()
    rsi_on = rsi == "on"
    sr = db.sr_enforce()
    sr_on = sr == "on"
    adds = db.m15_adds()
    adds_on = adds == "on"
    head = "🎛️ Strategy Confirmation Gates & Filters"
    pairs = [
        ("HTF Bias (M5)", f"ENFORCING on {cur} (choppy)" if on else "CHECK ONLY (off, reported)"),
        ("EMA-200 (M5/M15)", "ENFORCING" if e200_on else "CHECK ONLY (off, reported)"),
        ("RSI 70/30 (M15 lane only)", "ENFORCING" if rsi_on else "CHECK ONLY (off)"),
        ("S/R Wall Guard & Exit", "ENFORCING" if sr_on else "CHECK ONLY (off)"),
        ("Pyramid adds on the M15 lane", "ON (ADR adds)" if adds_on else "OFF (pure ride)"),
    ]
    body = f"{head}\n\n{format_kv_table(pairs, 'Gate / Filter', 'Enforcement')}"
    row = [(("● " if cur == c else "") + ("Off (report only)" if c == "off" else c),
            f"agree:{c}") for c in db.HTF_CHOICES]
    e200_row = [(("● " if e200 == c else "")
                + ("Off (report only)" if c == "off" else "Enforcing"),
                f"e200:{c}") for c in db.EMA200_CHOICES]
    rsi_row = [(("● " if rsi == c else "")
               + ("RSI off (report only)" if c == "off" else "RSI enforcing"),
               f"rsi:{c}") for c in db.RSI_CHOICES]
    sr_row = [(("● " if sr == c else "")
              + ("S/R off (report only)" if c == "off" else "S/R enforcing"),
              f"sr:{c}") for c in db.SR_CHOICES]
    adds_row = [(("● " if adds == c else "")
                + ("M15 adds off (ride)" if c == "off" else "M15 adds on"),
                f"adds:{c}") for c in db.ADDS_CHOICES]
    return (body, kb([row[:2], row[2:], e200_row, rsi_row, sr_row, adds_row]))


def _format_ai(app) -> tuple:
    db = app.state.db
    ai_on = db.ai_enabled() if db is not None and hasattr(db, "ai_enabled") else False
    st_text = "ENABLED (Ready)" if ai_on else "DISABLED (Off)"
    from app.config import settings as _cfg
    model = getattr(_cfg, "agent_model", "trading-llm")

    acc_text = ""
    try:
        sc = db.agent_scorecard() if hasattr(db, "agent_scorecard") else {}
        overall = sc.get("overall", {})
        acc = overall.get("accuracy_pct")
        resolved = overall.get("resolved", 0)
        if acc is not None and resolved > 0:
            acc_text = f"{acc:.1f}% ({resolved} resolved)"
    except Exception:
        pass

    head = "🤖 AI Supervisor"
    pairs = [
        ("Status", st_text),
        ("Model", model),
        ("Role", "Risk & Context Supervision"),
    ]
    if acc_text:
        pairs.append(("Accuracy", acc_text))
    body = (
        f"{head}\n\n"
        f"{format_kv_table(pairs, 'Property', 'Value')}\n\n"
        "Use /ai on or /ai off to toggle."
    )
    btn_text = "🔴 Turn AI OFF" if ai_on else "🟢 Turn AI ON"
    btn_val = "ai:off" if ai_on else "ai:on"
    return (body, kb([[ (btn_text, btn_val) ]]))


def _cmd_ai(app, parts, redacted):
    db = app.state.db
    if len(parts) >= 2:
        arg = parts[1].strip().lower()
        if arg in ("on", "1", "true", "enable", "start"):
            db.set_ai_enabled(True)
            return "🤖 AI Supervisor turned ON.\nModel will grade signals and supervise risk."
        elif arg in ("off", "0", "false", "disable", "stop"):
            db.set_ai_enabled(False)
            return "🤖 AI Supervisor turned OFF.\nSystem is running on 100% deterministic strategy rules."
    return _format_ai(app)


def _format_config(app, redacted=False) -> str:
    db = getattr(app.state, "db", None)
    latest = getattr(app.state, "latest_heartbeat", None)
    hb = latest[1] if latest else None
    bal = REDACTED if redacted else (f"${hb.balance:.2f}" if hb else "?")
    eq = REDACTED if redacted else (f"${hb.equity:.2f}" if hb else "?")
    head = "⚙️ System Configuration"
    mode_str = f"{db.exec_mode()} | entry mode: {db.entry_mode()}" if db else "?"
    pairs = [
        ("Mode", mode_str),
        ("Strategy", hb.active_strategy if hb else "?"),
        ("Balance", bal),
        ("Equity", eq),
        ("Window", "OPEN" if hb and hb.window_open else "CLOSED"),
        ("Guard", "TRIPPED" if hb and hb.kill_switch else "OK"),
        ("Gates", f"HTF: {db.htf_enforce() if db else '?'} | EMA200: {db.ema200_enforce() if db else '?'} | RSI: {db.rsi_enforce() if db else '?'} | S/R: {db.sr_enforce() if db else '?'} | Adds: {db.m15_adds() if db else '?'}"),
    ]
    return f"{head}\n\n{format_kv_table(pairs, 'Setting', 'Value')}"


def _format_channel(app, args: list) -> str:
    if args and args[0].lower() == "unlink":
        app.state.db.set_kv("channel_id", "")
        return "🔗 channel unlinked — mirroring off"
    cid = app.state.db.get_kv("channel_id")
    head = "🔗 Broadcast Channel"
    if cid:
        pairs = [
            ("Linked Channel", str(cid)),
            ("Mirroring", "ACTIVE (/channel unlink to stop)"),
        ]
        return f"{head}\n\n{format_kv_table(pairs, 'Property', 'Status')}"
    return (f"{head}\n\nno channel linked — add the bot as admin to your channel, "
            "post any message there, then approve the prompt that appears here.")


def _fmt_countdown(in_s: int) -> str:
    h, m = in_s // 3600, (in_s % 3600) // 60
    return f"{h}h {m:02d}m" if h else f"{m}m"


def _idle_asset_row(app, sym: str, hb_tuple: tuple | None, now: float) -> list[str]:
    """Build a single [Asset, State, Price, Detail] row for the Trade Alert table."""
    from app.config import is_weekend_market, is_gold_active_window
    sym_u = sym.upper()
    badge = "₿" if "BTC" in sym_u else "🥇"
    label = f"{badge} {sym_u}"
    db = getattr(app.state, "db", None)
    is_paused = db.entries_paused(sym_u) if db and hasattr(db, "entries_paused") else False

    if hb_tuple is None or (now - hb_tuple[0]) > _EA_CONNECTED_MAX_AGE_S:
        return [label, "OFFLINE", "—", "EA disconnected"]

    hb = hb_tuple[1]
    raw_px = float(getattr(hb, "bar_c", 0.0) or 0.0)
    if raw_px > 0:
        price_str = f"${raw_px:,.1f}" if "BTC" in sym_u else f"${raw_px:.2f}"
    else:
        price_str = "—"

    positions = getattr(hb, "positions", None) or []
    if positions:
        p = positions[0]
        return [label, "ACTIVE", price_str, f"{p.direction} {p.lots:g} (#{p.ticket})"]

    if is_paused:
        return [label, "PAUSED", price_str, "Auto-entries paused"]
    if getattr(hb, "algo_trading", True) is False:
        return [label, "BLOCKED", price_str, "MT5 Algo Trading OFF"]
    if getattr(hb, "kill_switch", False):
        return [label, "HALTED", price_str, "Kill switch tripped"]
    if "XAU" in sym_u and is_weekend_market():
        return [label, "CLOSED", price_str, "Weekend market closed"]
    if "XAU" in sym_u and not getattr(hb, "window_open", is_gold_active_window()):
        return [label, "CLOSED", price_str, "Outside trading window"]
    if float(getattr(hb, "daily_loss_pct", 0.0) or 0.0) >= 100.0:
        return [label, "BRAKE", price_str, "Daily loss brake tripped"]

    strat = getattr(hb, "active_strategy", "") or ("iziBit15" if "BTC" in sym_u else "iziGold15")
    detail = f"Scanning ({strat})"
    if db is not None and hasattr(db, "conn"):
        try:
            row = db.conn.execute(
                "SELECT refusal_reason FROM signals WHERE strategy_id=? ORDER BY id DESC LIMIT 1",
                (strat,),
            ).fetchone()
            if row and row[0]:
                detail = str(row[0])
        except Exception:
            pass
    return [label, "FLAT", price_str, detail]


def format_idle_trade_alert(app, idle_seconds: float = 900.0, now: float | None = None) -> tuple[str, dict]:
    """Format the 15-minute 'No Active Trade' alert with a headline, blank newline, and table."""
    from app.tg.keyboards import TRADE_ALERT_INLINE_KB
    now_ts = time.time() if now is None else float(now)
    idle_min = max(15, int(round(max(0.0, idle_seconds) / 60.0)))
    head = f"🔔 Trade Alert — No Active Trade ({idle_min}m idle)"

    hbs = getattr(app.state, "latest_heartbeats", {}) or {}
    latest = getattr(app.state, "latest_heartbeat", None)
    xau_hb = hbs.get("XAUUSD")
    btc_hb = hbs.get("BTCUSD")
    if xau_hb is None and latest is not None:
        sym_l = (getattr(latest[1], "symbol", "") or "XAUUSD").upper()
        if "BTC" in sym_l:
            btc_hb = btc_hb or latest
        else:
            xau_hb = latest

    rows = [_idle_asset_row(app, "XAUUSD", xau_hb, now_ts)]
    db = getattr(app.state, "db", None)
    btc_on = True
    if db is not None and hasattr(db, "get_kv"):
        btc_on = (db.get_kv("btc_enabled") or "true").lower() not in ("false", "0", "off")
    if btc_hb is not None or btc_on:
        rows.append(_idle_asset_row(app, "BTCUSD", btc_hb, now_ts))

    table = format_grid_table(["Asset", "State", "Price", "Detail"], rows)
    enabled = True
    if db is not None and hasattr(db, "get_kv"):
        enabled = (db.get_kv("trade_alert_enabled") or "on").lower() != "off"
    return (f"{head}\n\n{table}", TRADE_ALERT_INLINE_KB(enabled=enabled))


def _format_trade_alert(app, now: float | None = None) -> tuple[str, dict]:
    """Format the /alert status screen showing listener state and current market table."""
    from app.tg.keyboards import TRADE_ALERT_INLINE_KB
    now_ts = time.time() if now is None else float(now)
    db = getattr(app.state, "db", None)
    enabled = True
    if db is not None and hasattr(db, "get_kv"):
        enabled = (db.get_kv("trade_alert_enabled") or "on").lower() != "off"

    hbs = getattr(app.state, "latest_heartbeats", {}) or {}
    latest = getattr(app.state, "latest_heartbeat", None)
    xau_hb = hbs.get("XAUUSD")
    btc_hb = hbs.get("BTCUSD")
    if xau_hb is None and latest is not None:
        sym_l = (getattr(latest[1], "symbol", "") or "XAUUSD").upper()
        if "BTC" in sym_l:
            btc_hb = btc_hb or latest
        else:
            xau_hb = latest

    open_count = 0
    for tup in (xau_hb, btc_hb):
        if tup is not None and (now_ts - tup[0]) <= _EA_CONNECTED_MAX_AGE_S:
            open_count += len(getattr(tup[1], "positions", None) or [])

    if open_count > 0:
        timer_str = f"Paused ({open_count} active trade{'s' if open_count != 1 else ''})"
    elif not enabled:
        timer_str = "Muted by user"
    else:
        flat_since = getattr(app.state, "trade_alert_flat_since", None) or now_ts
        last_sent = float(getattr(app.state, "trade_alert_last_sent", 0.0) or 0.0)
        ref_ts = last_sent if last_sent > 0 else flat_since
        rem_s = max(0, int(900 - (now_ts - ref_ts)))
        timer_str = f"Next alert in {rem_s // 60}m {rem_s % 60:02d}s (15m cadence)"

    head = "🔔 Trade Alert Listener"
    kv_pairs = [
        ("Listener", "🟢 ON (every 15m when flat)" if enabled else "🔴 OFF (muted)"),
        ("Cadence", "Stops automatically when trade is active"),
        ("Timer", timer_str),
    ]
    kv_block = format_kv_table(kv_pairs, "Setting", "Status")
    asset_rows = [
        _idle_asset_row(app, "XAUUSD", xau_hb, now_ts),
        _idle_asset_row(app, "BTCUSD", btc_hb, now_ts),
    ]
    asset_block = format_grid_table(["Asset", "State", "Price", "Detail"], asset_rows)
    return (f"{head}\n\n{kv_block}\n\n{asset_block}", TRADE_ALERT_INLINE_KB(enabled=enabled))


# Bumped whenever format_pinned_help()'s text changes.
PINNED_HELP_VERSION = "17"


def format_pinned_help() -> str:
    """Static command reference pinned in the chat."""
    from app.tg.commands import COMMANDS, _PINNED_EXTRA
    tg = sys.modules.get("app.telegram")
    cmds = getattr(tg, "COMMANDS", COMMANDS) if tg else COMMANDS
    pinned_extra = getattr(tg, "_PINNED_EXTRA", _PINNED_EXTRA) if tg else _PINNED_EXTRA

    head = "📌 Command reference"
    headers = ["Command", "Description"]
    rows = []
    for cmd, spec in cmds.items():
        cmd_label = f"{cmd}{spec.arg_hint}".strip()
        rows.append([cmd_label, spec.help])
        for extra in pinned_extra.get(cmd, []):
            if " — " in extra:
                e_cmd, e_help = extra.split(" — ", 1)
                rows.append([e_cmd.strip(), e_help.strip()])
            else:
                rows.append([extra.strip(), ""])
    table = format_grid_table(headers, rows)
    footer = (
        "\n\n🟢 Take / 🔴 Skip on a proposal to act on it.\n"
        "Valid while the strategy holds this stance."
    )
    return f"{head}\n\n{table}{footer}"
