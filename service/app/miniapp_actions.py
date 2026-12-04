"""Mini-app trade actions + per-market live snapshot, executed INSIDE the main
trading service (port 9000), never in the public mini-app process.

The mini-app (`app.miniapp`, tunnelled publicly) only authenticates the owner
(Telegram initData HMAC + owner chat id) and forwards the request here over
the internal network with the shared FEED_KEY (`app.routers.miniapp_bridge`).
Everything that writes goes through the SAME proposal rails the Telegram
buttons use:

* BUY / SELL  -> `tg.callbacks._cb_mtrade` (manual-entry guard, EA freshness
  check, entry proposal approved for the next heartbeat). Lot size is decided
  by the EA's risk model exactly like a Telegram 📥 tap — the mini-app never
  sends a lot size.
* STOP / FLAT -> one approved `exit` proposal for that symbol (same shape as
  `/api/close-all` with a symbol), which the EA executes through its normal
  close path. No order is ever placed from here.
"""
import time

MARKETS = ("XAUUSD", "BTCUSD")
_EA_FRESH_S = 30  # mirrors tg.formatters._EA_CONNECTED_MAX_AGE_S


def normalize_symbol(symbol: str | None) -> str | None:
    sym = str(symbol or "").strip().upper()
    return sym if sym in MARKETS else None


def _fresh_heartbeat(app, sym: str):
    """(age_s, heartbeat) for `sym` when the EA beat within _EA_FRESH_S,
    else (age_s|None, None)."""
    now = time.time()
    latest = getattr(app.state, "latest_heartbeats", {}) or {}
    entry = latest.get(sym)
    if entry is None:
        legacy = getattr(app.state, "latest_heartbeat", None)
        if legacy is not None and str(getattr(legacy[1], "symbol", "XAUUSD")).upper() == sym:
            entry = legacy
    if entry is None:
        return None, None
    age = now - entry[0]
    return round(age, 1), (entry[1] if age <= _EA_FRESH_S else None)


def _positions_for(hb, sym: str) -> list:
    if hb is None:
        return []
    return [p for p in (hb.positions or [])
            if str(getattr(p, "symbol", "") or sym).upper() == sym]


def _notify(app, text: str) -> None:
    """Best-effort audit line in the owner chat; never raises."""
    try:
        tg = getattr(app.state, "telegram", None)
        if tg is not None:
            tg.send_message(text)
    except Exception:
        pass


def perform_action(app, action: str, symbol: str) -> dict:
    sym = normalize_symbol(symbol)
    act = str(action or "").strip().lower()
    if sym is None:
        return {"ok": False, "message": "unknown market"}
    db = app.state.db
    badge = "₿ BTCUSD" if sym == "BTCUSD" else "🥇 XAUUSD"

    if act in ("buy", "sell"):
        from app.tg.callbacks import _cb_mtrade
        direction = act.upper()
        try:
            _text, toast = _cb_mtrade(["mtrade", sym, direction], app, db, None)
        except Exception:
            return {"ok": False, "message": "could not queue the order"}
        ok = str(toast).endswith("queued")
        if ok:
            _notify(app, f"📱 <b>Mini-app</b> · {badge} {direction} queued — "
                         "opening on next heartbeat (EA risk sizing)")
        return {"ok": ok, "message": toast}

    if act in ("stop", "flat"):
        _age, hb = _fresh_heartbeat(app, sym)
        if hb is None:
            return {"ok": False, "message": f"{sym} EA not connected — can't close"}
        positions = _positions_for(hb, sym)
        if not positions:
            return {"ok": False, "message": f"no open {sym} trades"}
        for st in ("pending", "approved", "dispatched"):
            row = db.pending_proposal(kind="exit", status=st)
            if row is not None and str(row.get("symbol") or "").upper() in ("", sym):
                return {"ok": False, "message": f"close already {st}"}
        pid = db.create_proposal("exit", positions[0].direction,
                                 getattr(hb, "active_strategy", "") or "",
                                 float(getattr(hb, "bar_c", 0.0) or 0.0), None,
                                 symbol=sym)
        db.set_proposal_status(pid, "approved", expected="pending")
        n = len(positions)
        _notify(app, f"📱 <b>Mini-app FLAT</b> · {badge} closing {n} trade(s) on next heartbeat")
        return {"ok": True, "message": f"closing {n} {sym} trade(s)…", "proposal_id": pid}

    return {"ok": False, "message": "unknown action"}


def live_snapshot(app, symbol: str) -> dict:
    """Everything the mini-app shows for ONE market, from the EA heartbeat."""
    sym = normalize_symbol(symbol) or "XAUUSD"
    age, hb = _fresh_heartbeat(app, sym)
    if hb is None:
        # stale-but-known heartbeat still gives last price/account for display
        latest = (getattr(app.state, "latest_heartbeats", {}) or {}).get(sym)
        hb_any = latest[1] if latest else None
    else:
        hb_any = hb
    positions = []
    for p in _positions_for(hb_any, sym):
        positions.append({"ticket": p.ticket, "direction": p.direction,
                          "lots": p.lots, "entry": p.open_price, "sl": p.sl,
                          "profit": p.profit, "open_time": p.open_time})
    try:
        mode = app.state.db.exec_mode()
    except Exception:
        mode = None
    try:
        entries_paused = bool(app.state.db.entries_paused(sym))
    except Exception:
        entries_paused = False
    try:
        from app.config import get_market_status
        ms = get_market_status(sym) or {}
        market = {k: v for k, v in ms.items() if isinstance(v, (str, int, float, bool)) or v is None}
    except Exception:
        market = {}
    bar = None
    if hb_any is not None and getattr(hb_any, "bar_t", 0) and getattr(hb_any, "bar_c", 0):
        bar = {
            "t": int(hb_any.bar_t),
            "o": float(hb_any.bar_o or hb_any.bar_c),
            "h": float(hb_any.bar_h or hb_any.bar_c),
            "l": float(hb_any.bar_l or hb_any.bar_c),
            "c": float(hb_any.bar_c),
        }
    return {
        "symbol": sym,
        "ea_connected": hb is not None,
        "age_s": age,
        "price": (float(hb_any.bar_c) if hb_any is not None and hb_any.bar_c else None),
        "bar": bar,
        "spread_points": (float(hb_any.spread_points) if hb_any is not None else None),
        "equity": (float(hb_any.equity) if hb_any is not None else None),
        "balance": (float(hb_any.balance) if hb_any is not None else None),
        "floating_pl": (float(hb_any.floating_pl) if hb_any is not None else None),
        "market_pl": round(sum(p["profit"] or 0.0 for p in positions), 2),
        "positions": positions,
        "active_strategy": (getattr(hb_any, "active_strategy", None) if hb_any is not None else None),
        "window_open": (bool(hb_any.window_open) if hb_any is not None else None),
        "entries_paused": entries_paused,
        "wave_phase": (str(getattr(hb_any, "wave_phase", "") or "") if hb_any is not None else ""),
        "gate_status": (str(getattr(hb_any, "gate_status", "") or "") if hb_any is not None else ""),
        "gate_blocked": (bool(getattr(hb_any, "gate_blocked", False)) if hb_any is not None else False),
        "vp_energy": (str(getattr(hb_any, "vp_energy", "") or "") if hb_any is not None else ""),
        "mode": mode,
        "market": market,
    }
