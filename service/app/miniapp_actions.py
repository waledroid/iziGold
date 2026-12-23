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


def perform_action(app, action: str, symbol: str, *,
                   mode: str = "price", sl_price: float = 0.0,
                   paused: bool | None = None) -> dict:
    sym = normalize_symbol(symbol)
    act = str(action or "").strip().lower()
    if sym is None:
        return {"ok": False, "message": "unknown market"}
    db = app.state.db
    badge = "₿ BTCUSD" if sym == "BTCUSD" else "🥇 XAUUSD"

    if act == "pause":
        want = bool(paused) if paused is not None else (not bool(db.entries_paused(sym)))
        db.set_entries_paused(want, symbol=sym)
        state_lbl = "PAUSED" if want else "RESUMED"
        return {"ok": True, "message": f"{sym} {state_lbl}", "paused": want}

    if act == "move_sl":
        _age, hb = _fresh_heartbeat(app, sym)
        if hb is None:
            return {"ok": False, "message": f"{sym} EA not connected"}
        positions = _positions_for(hb, sym)
        if not positions:
            return {"ok": False, "message": f"no open {sym} trades"}
        m = str(mode or "price").strip().lower()
        if m not in ("price", "be", "tight"):
            return {"ok": False, "message": "invalid SL mode"}
        pos_dir = str(positions[0].direction or "BUY").upper()
        cur_px = float(getattr(hb, "bar_c", 0.0) or 0.0)
        strat = getattr(hb, "active_strategy", "") or ("iziBit15" if sym == "BTCUSD" else "iziGold15")
        if m == "price":
            px = float(sl_price or 0.0)
            if px <= 0.0:
                return {"ok": False, "message": "sl_price must be > 0"}
            if cur_px > 0.0:
                if pos_dir == "BUY" and px >= cur_px:
                    return {"ok": False, "message": f"BUY SL ({px:.2f}) must be below {cur_px:.2f}"}
                if pos_dir == "SELL" and px <= cur_px:
                    return {"ok": False, "message": f"SELL SL ({px:.2f}) must be above {cur_px:.2f}"}
            kind = "move_sl_px"
            dir_payload = f"{px:.2f}"
            msg = f"{sym} SL → {px:.2f}"
        elif m == "be":
            kind = "move_sl_be"
            dir_payload = pos_dir
            msg = f"{sym} SL → Breakeven"
        else:
            kind = "move_sl"
            dir_payload = pos_dir
            msg = f"{sym} SL tightened"
        pid = db.create_proposal(kind, dir_payload, strat, cur_px, None, symbol=sym)
        db.set_proposal_status(pid, "approved", expected="pending")
        return {"ok": True, "message": msg, "proposal_id": pid}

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
    # Cross-market live telemetry for the unified header (XAU/BTC tabs + Total/Gold/BTC PNL)
    latest_map = getattr(app.state, "latest_heartbeats", {}) or {}
    xau_entry = latest_map.get("XAUUSD")
    btc_entry = latest_map.get("BTCUSD")
    xau_hb = xau_entry[1] if xau_entry else (hb_any if sym == "XAUUSD" else None)
    btc_hb = btc_entry[1] if btc_entry else (hb_any if sym == "BTCUSD" else None)
    xau_pos = _positions_for(xau_hb, "XAUUSD")
    btc_pos = _positions_for(btc_hb, "BTCUSD")
    pnl_gold = round(sum(float(getattr(p, "profit", 0.0) or 0.0) for p in xau_pos), 2)
    pnl_btc = round(sum(float(getattr(p, "profit", 0.0) or 0.0) for p in btc_pos), 2)
    pnl_total = round(pnl_gold + pnl_btc, 2)
    try:
        gold_paused = bool(app.state.db.entries_paused("XAUUSD"))
        btc_paused = bool(app.state.db.entries_paused("BTCUSD"))
    except Exception:
        gold_paused = False
        btc_paused = False
    try:
        from app.config import is_weekend_market
        is_weekend = bool(is_weekend_market())
    except Exception:
        is_weekend = False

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
        "pnl_total": pnl_total,
        "pnl_gold": pnl_gold,
        "pnl_btc": pnl_btc,
        "gold_price": (float(xau_hb.bar_c) if xau_hb is not None and getattr(xau_hb, "bar_c", 0) else None),
        "btc_price": (float(btc_hb.bar_c) if btc_hb is not None and getattr(btc_hb, "bar_c", 0) else None),
        "gold_deals": len(xau_pos),
        "btc_deals": len(btc_pos),
        "gold_paused": gold_paused,
        "btc_paused": btc_paused,
        "is_weekend": is_weekend,
        "positions": positions,
        "active_strategy": (getattr(hb_any, "active_strategy", None) if hb_any is not None else None),
        "window_open": (bool(hb_any.window_open) if hb_any is not None else None),
        "entries_paused": entries_paused,
        "wave_phase": (str(getattr(hb_any, "wave_phase", "") or "") if hb_any is not None else ""),
        "gate_status": (str(getattr(hb_any, "gate_status", "") or "") if hb_any is not None else ""),
        "gate_blocked": (bool(getattr(hb_any, "gate_blocked", False)) if hb_any is not None else False),
        "vp_energy": (str(getattr(hb_any, "vp_energy", "") or "") if hb_any is not None else ""),
        "active_regime": (str(getattr(hb_any, "active_regime", "") or "") if hb_any is not None else ""),
        "sr_armed_wall": (str(getattr(hb_any, "sr_armed_wall", "") or "") if hb_any is not None else ""),
        "sr_walls": (getattr(hb_any, "sr_walls", None) if hb_any is not None else None),
        "fib_state": (str(getattr(hb_any, "fib_state", "") or "") if hb_any is not None else ""),
        "fib_levels": (getattr(hb_any, "fib_levels", None) if hb_any is not None else None),
        "mode": mode,
        "market": market,
    }
