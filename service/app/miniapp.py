"""Read-only mini-app feed service (port MINIAPP_PORT, default 9101) —
the ONLY thing the
Phase 3 tunnel will expose. The Windows bridge POSTs batches to
/feed/push; browsers get history over REST and live deltas over one
WebSocket. This process never writes the trading db: the cockpit's
BUY / SELL / FLAT dock (2026-11-11) is an owner-only (strict initData, no dev
bypass) proxy to the trading service's /api/miniapp/action, which reuses the
Telegram proposal rails (see app.miniapp_actions).

Runs as its own process: uvicorn app.miniapp:app --host 127.0.0.1
--port "$MINIAPP_PORT" (scripts/setup.sh passes it; .env is the single
source of truth — the default moved off 9001 on 2026-08-19 because a
Docker mosquitto owns that port on the owner's machine). State is
in-memory only — a restart just refills from the bridge's next backfill
push (fail-open).
"""
import asyncio
import datetime as _dt
import time
import hmac
import math
import sqlite3
import urllib.parse
from collections import deque
from pathlib import Path

import httpx

from fastapi import (Depends, FastAPI, HTTPException, Request, WebSocket,
                     WebSocketDisconnect)
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles

from app import chart_spec, miniapp_auth, overlays, preview
from app.config import settings
from app.models import Candle
from app.reports import (_empty_report, _fetch_closed_baskets, _group_baskets,
                          _norm_symbol, _report_day, _report_month, _server_date,
                          _server_hhmm, _server_offset_s, _summarize_baskets,
                          _table_cols)
from app.sr_zones import (
    solidified_zones_from_m5,
    solidified_zones_from_m15,
    solidified_zones_from_rings,
    zone_dicts,
    zones_from_m5,
    zones_from_m15,
    zones_from_rings,
)

STATIC_DIR = Path(__file__).parent / "static"

TFS = ["M1", "M5", "M15", "M30", "H1", "H4", "D1"]
MAX_CANDLES = 500
CANDLE_FIELDS = {"t", "o", "h", "l", "c", "v"}


class FeedState:
    """Ring-buffered candles per TF + latest tick/positions. apply_push
    validates loosely and returns the delta messages to broadcast —
    garbage in a batch is dropped, never raised (the bridge is trusted
    but the loop must survive anything)."""

    def __init__(self):
        self.candles = {tf: deque(maxlen=MAX_CANDLES) for tf in TFS}
        self.tick = None
        self.positions = []
        self.account = {"equity": 0.0, "balance": 0.0, "profit": 0.0}

    def apply_push(self, batch: dict) -> list[dict]:
        deltas = []
        if not isinstance(batch, dict):
            return deltas
        tick = batch.get("tick")
        if isinstance(tick, dict) and "bid" in tick and "ask" in tick:
            self.tick = tick
            deltas.append({"type": "tick", "tick": tick})
        account = batch.get("account")
        if isinstance(account, dict):
            self.account = account
            deltas.append({"type": "account", "account": account})
        candles = batch.get("candles")
        if isinstance(candles, dict):
            for tf, rows in candles.items():
                if tf not in TFS or not isinstance(rows, list):
                    continue
                buf = self.candles[tf]
                for row in rows:
                    if not isinstance(row, dict) or not CANDLE_FIELDS <= set(row):
                        continue
                    # Validate numeric types (reject bool, NaN, Infinity)
                    if not all(isinstance(row[k], (int, float)) and not isinstance(row[k], bool)
                               and math.isfinite(row[k])
                               for k in ["t", "o", "h", "l", "c", "v"]):
                        continue
                    if buf and row["t"] == buf[-1]["t"]:
                        buf[-1] = row                     # forming-bar update
                    elif buf and row["t"] < buf[-1]["t"]:
                        continue                          # stale, ignore
                    else:
                        buf.append(row)
                    deltas.append({"type": "candle", "tf": tf, "candle": row})
        positions = batch.get("positions")
        if isinstance(positions, list):
            self.positions = positions
            deltas.append({"type": "positions", "positions": positions})
        return deltas


_STARTED = time.time()
app = FastAPI(title="xau-miniapp", docs_url=None, redoc_url=None, openapi_url=None)
# docs_url/redoc_url/openapi_url off: Swagger UI pulls a CDN script and
# /docs, /redoc, /openapi.json are otherwise auth-free by FastAPI default
# (docs_url=None alone leaves /openapi.json registered) -- harmless on
# 127.0.0.1 but not once this process sits behind the public tunnel.
# Mount ONLY the vendor subdirectory, not the whole shared static/ dir —
# this process is the one Phase 3 tunnels publicly, and static/ also holds
# main.py's dashboard.html/onboarding.html (trading controls), which must
# never be reachable from here. The page itself is served by GET / below.
app.mount("/static/vendor", StaticFiles(directory=STATIC_DIR / "vendor"),
          name="static-vendor")


_NO_CACHE_HEADERS = {
    "Cache-Control": "no-store, no-cache, must-revalidate",
    "Pragma": "no-cache",
}


@app.get("/static/chart_shared.js")
def serve_chart_shared_js():
    """Explicit single-file static route for shared chart classes (never mounts full static/)."""
    return FileResponse(STATIC_DIR / "chart_shared.js", media_type="application/javascript",
                        headers=_NO_CACHE_HEADERS)


@app.get("/static/miniapp.css")
def serve_miniapp_css():
    """Explicit single-file static route for miniapp styles (never mounts full static/)."""
    return FileResponse(STATIC_DIR / "miniapp.css", media_type="text/css",
                        headers=_NO_CACHE_HEADERS)


@app.get("/static/miniapp.js")
def serve_miniapp_js():
    """Explicit single-file static route for miniapp script (never mounts full static/)."""
    return FileResponse(STATIC_DIR / "miniapp.js", media_type="application/javascript",
                        headers=_NO_CACHE_HEADERS)


class _Hub:
    """WS clients + broadcast. Slow/dead clients are dropped, never
    awaited to death (send failures disconnect that client only)."""

    def __init__(self):
        self.clients: set[WebSocket] = set()

    async def broadcast(self, msg: dict):
        dead = []
        for ws in list(self.clients):
            try:
                await asyncio.wait_for(ws.send_json(msg), timeout=1.0)
            except Exception:
                dead.append(ws)
        for ws in dead:
            self.clients.discard(ws)


state = FeedState()
hub = _Hub()


def viewer_allowed(init_data: str | None) -> bool:
    """Check if viewer is allowed. Shared by REST and WS. Dev bypass is
    the first check, unchanged from Phase 1 (`settings.miniapp_dev_bypass`,
    short-circuits before `init_data` is even looked at). Past that,
    Phase 3's real Telegram initData validation + owner/channel-membership
    authorization lives in `app.miniapp_auth.viewer_ok`."""
    if settings.miniapp_dev_bypass:
        return True
    return miniapp_auth.viewer_ok(init_data)


def require_viewer(request: Request):
    """REST dependency (`GET /api/history`): initData comes from the
    `X-Telegram-Init-Data` header first (so it never lands in a reverse
    proxy's/tunnel's URL access log), falling back to the `?initData=`
    query param for parity with the WS path and manual testing."""
    init_data = request.headers.get("X-Telegram-Init-Data") \
        or request.query_params.get("initData")
    if viewer_allowed(init_data):
        return True
    raise HTTPException(status_code=403, detail="viewer auth required")


@app.post("/feed/push")
async def feed_push(request: Request):
    # Constant-time comparison (security-review fix, 2026-08-15): a plain
    # `!=` leaks timing proportional to the matching-prefix length, which
    # is a real side channel for a bearer-shaped secret sent over the
    # network. `not settings.feed_key` still guards first -- an
    # unconfigured key must fail closed even though
    # `hmac.compare_digest(b"", b"")` alone would return True.
    provided_key = request.headers.get("X-Feed-Key", "")
    if not settings.feed_key or not hmac.compare_digest(
            provided_key.encode("utf-8"), settings.feed_key.encode("utf-8")):
        raise HTTPException(status_code=403, detail="bad feed key")
    try:
        batch = await request.json()
    except Exception:
        return {"ok": False}
    try:
        deltas = state.apply_push(batch)
        # Only a push that actually carried data counts as feed liveness: a
        # bridge whose MT5 session went stale keeps POSTing empty batches,
        # and those must not make /healthz report a healthy feed (2026-11-11).
        if deltas:
            state.last_push_ts = time.time()
    except Exception:
        return {"ok": False}
    for d in deltas:
        await hub.broadcast(d)
    # `depth` = the shallowest TF ring buffer. The bridge uses it to detect a
    # service that came back EMPTY (watchdog/deploy restart) and re-send its
    # 500-bar backfill — a restart faster than one push cycle would otherwise
    # leave the chart with 1-2 candles and no indicators (2026-08-17).
    depth = min((len(state.candles[tf]) for tf in TFS), default=0)
    return {"ok": True, "deltas": len(deltas), "depth": depth}


@app.get("/healthz")
def healthz():
    """Auth-free liveness probe (setup.sh's start/restart check uses this,
    not /openapi.json -- that route is gone now that docs are disabled)."""
    # feed_age_s: seconds since the last bridge push (None = never). The
    # watchdog reads this to decide the Windows bridge is dead — the earlier
    # "miniapp.log mtime" proxy was fooled by the watchdog's OWN probes.
    lp = getattr(state, "last_push_ts", None)
    return {"ok": True,
            "feed_age_s": (None if lp is None else round(time.time() - lp, 1)),
            "uptime_s": round(time.time() - _STARTED, 1)}


@app.get("/")
def page():
    """The live chart page itself. Deliberately NOT behind require_viewer —
    Telegram loads this URL directly inside the WebApp webview before any
    initData is available to check; the data endpoints (/api/history, /ws)
    stay gated. Matches Phase 1's auth seam."""
    return FileResponse(STATIC_DIR / "miniapp.html", media_type="text/html",
                        headers=_NO_CACHE_HEADERS)


def _sr_zone_payload(state_candles: dict) -> list:
    """S/R boxes for every tab (2026-09-05): built from the H4/H1/M15 ring
    buffers the bridge already pushes (500 bars each >= the tier
    lookbacks), never from the tab's own TF. Fail-open: [] on any error."""
    try:
        return zone_dicts(solidified_zones_from_rings(state_candles))
    except Exception:
        return []


MARKETS = ("XAUUSD", "BTCUSD")
TF_SECONDS = {"M1": 60, "M5": 300, "M15": 900, "M30": 1800,
              "H1": 3600, "H4": 14400, "D1": 86400}
# Below this many in-memory bars the live feed is considered "cold" (fresh
# restart, or a bridge whose MT5 session is stale) and the persistent
# candles table is used instead, so the chart is never 2 lonely candles.
FEED_MIN_ROWS = 60


def _db_candles(symbol: str, tf: str, limit: int = MAX_CANDLES) -> list[dict]:
    """Closed bars the EA persisted to SQLite (read-only). Same broker
    server-time `t` as the bridge feed. Fail-open: [] on any error."""
    try:
        conn = _open_trades_db_ro()
        try:
            raw = conn.execute(
                "SELECT bar_time, o, h, l, c, v FROM candles WHERE symbol=? AND timeframe=?"
                " ORDER BY bar_time DESC LIMIT ?", (symbol, tf, int(limit))).fetchall()
        finally:
            conn.close()
    except Exception:
        return []
    return [{"t": int(r[0]), "o": float(r[1]), "h": float(r[2]), "l": float(r[3]),
             "c": float(r[4]), "v": float(r[5] or 0)} for r in reversed(raw)]


def _db_ht_weight(symbol: str) -> float:
    sym = (symbol or "XAUUSD").upper()
    key, default = ("ht_weight_btc", 0.50) if "BTC" in sym else ("ht_weight_gold", 0.75)
    try:
        conn = sqlite3.connect(_db_path(), timeout=1.0)
        try:
            row = conn.execute("SELECT value FROM kv WHERE key=?", (key,)).fetchone()
        finally:
            conn.close()
        if row and row[0] not in (None, ""):
            return round(max(0.50, min(1.00, float(row[0]))), 2)
    except Exception:
        pass
    return default


def _db_sr_zones(symbol: str) -> list:
    try:
        m15 = _db_candles(symbol, "M15", 4900)
        if len(m15) >= 30:
            return zone_dicts(solidified_zones_from_m15(m15))
        m5 = _db_candles(symbol, "M5", 14500)
        return zone_dicts(solidified_zones_from_m5(m5)) if m5 else []
    except Exception:
        return []


@app.get("/api/history")
def history(tf: str, symbol: str = "XAUUSD", fallback: bool = False, _=Depends(require_viewer)):
    if tf not in TFS:
        raise HTTPException(status_code=400, detail=f"unknown tf {tf}")
    sym = str(symbol or "XAUUSD").upper()
    if sym not in MARKETS:
        raise HTTPException(status_code=400, detail=f"unknown symbol {symbol}")
    # The bridge feeds XAUUSD only; BTCUSD (and cold gold feed when fallback=True)
    # come from the candles table the EA writes on every closed bar.
    feed_rows = list(state.candles[tf]) if sym == "XAUUSD" else []
    rows, source = feed_rows, "feed"
    if sym == "BTCUSD" or (fallback and len(feed_rows) < FEED_MIN_ROWS):
        db_rows = _db_candles(sym, tf)
        if len(db_rows) > len(feed_rows):
            tail = db_rows[-1]["t"] if db_rows else 0
            rows = db_rows + [r for r in feed_rows if r["t"] > tail]
            source = "db"
    if source == "feed" and sym == "XAUUSD":
        zones = _sr_zone_payload(state.candles)
    else:
        zones = _db_sr_zones(sym)
    # Pre-entry preview (2026-09-24): the lane that trades this TF. Fail-open
    # (None when there's no candle data or no visible setup).
    lane = ("iziBit" if sym == "BTCUSD" else "iziGold") + ("15" if tf == "M15" else "5")
    candle_objs = [Candle(**r) for r in rows]
    last_age = None
    if rows:
        server_now = time.time() + _server_offset_s()
        last_age = max(0, int(server_now - (rows[-1]["t"] + TF_SECONDS.get(tf, 0))))
    return {"tf": tf, "symbol": sym, "source": source, "last_bar_age_s": last_age,
            "candles": rows, **overlays.indicator_series(rows, tf, ht_weight=_db_ht_weight(sym)),
            "sr_zones": zones,
            "preview": preview.build_preview(candle_objs, lane),
            "positions": state.positions if sym == "XAUUSD" else [],
            "account": state.account,
            "chart": chart_spec.spec_payload()}


TRADES_DEFAULT_LIMIT = 50
TRADES_MAX_LIMIT = 500   # server-side ceiling: a viewer can never force a full-table scan


def _open_trades_db_ro() -> sqlite3.Connection:
    """Same read-only open pattern as `miniapp_auth._resolve_credentials`:
    a `file:...?mode=ro` URI against `settings.db_path` with `timeout=1.0`
    so lock contention fails fast. This module must never write to the
    trading db (see miniapp_auth's module docstring) and must not import
    `app.main`/`app.db` (separate uvicorn processes, no shared writable
    SignalDb instance to reuse)."""
    uri = f"file:{urllib.parse.quote(settings.db_path, safe='/:')}?mode=ro"
    return sqlite3.connect(uri, uri=True, timeout=1.0)


@app.get("/api/trades")
def trades(limit: int = TRADES_DEFAULT_LIMIT, symbol: str | None = None,
           _=Depends(require_viewer)):
    """Last `limit` trade-log rows + server-grouped baskets for the
    mini-app's past-trade markers. Fail-open like every other read here:
    ANY error (db missing, table missing, locked, garbage row) returns
    200 with empty lists rather than a 500 -- the chart must still render
    with no markers."""
    try:
        conn = _open_trades_db_ro()
        try:
            cols = _table_cols(conn, "trades")
            sym_expr = "symbol" if "symbol" in cols else "''"
            strat_expr = "strategy_id" if "strategy_id" in cols else "''"
            cur = conn.execute(
                "SELECT id, ts, event, direction, lots, price, profit, final, "
                + sym_expr + ", " + strat_expr
                + " FROM trades ORDER BY id DESC LIMIT ?",
                (min(max(int(limit), 0), TRADES_MAX_LIMIT),))
            raw = cur.fetchall()
        finally:
            conn.close()
        raw.reverse()  # ascending id order for basket grouping
        rows = [
            {"id": r[0], "ts": r[1], "event": r[2], "direction": r[3],
             "lots": r[4], "price": r[5], "profit": r[6], "final": r[7],
             "symbol": _norm_symbol(r[8], r[9]), "strategy_id": r[9] or ""}
            for r in raw
        ]
        if symbol and str(symbol).upper() != "ALL":
            want = _norm_symbol(symbol)
            rows = [r for r in rows if r["symbol"] == want]
        baskets = _group_baskets(rows)
        return {"trades": rows, "baskets": baskets}
    except Exception:
        return {"trades": [], "baskets": []}


@app.get("/api/report")
def report(view: str = "month", month: str | None = None, date: str | None = None,
           _=Depends(require_viewer)):
    """Trades report for the mini-app's Trades tab. `view=month&month=YYYY-MM`
    (default: the current broker-calendar month) -> one row per trading
    day; `view=day&date=YYYY-MM-DD` -> one row per CLOSED basket that day.
    Day boundaries are broker server days (SERVER_UTC_OFFSET_H). Malformed
    params -> 400; every db-side failure (missing db/table, lock, garbage)
    is fail-open: 200 with empty rows, never a 500."""
    if view not in ("month", "day"):
        raise HTTPException(status_code=400, detail="view must be month|day")
    now_server = _server_date(int(time.time()))
    if view == "month":
        key = month or now_server.strftime("%Y-%m")
        try:
            y, m = key.split("-")
            y, m = int(y), int(m)
            if not (1 <= m <= 12 and 2000 <= y <= 2100):
                raise ValueError
        except Exception:
            raise HTTPException(status_code=400, detail="month must be YYYY-MM")
        key = f"{y:04d}-{m:02d}"
    else:
        key = date or now_server.isoformat()
        try:
            d = _dt.date.fromisoformat(key)
        except Exception:
            raise HTTPException(status_code=400, detail="date must be YYYY-MM-DD")
        key = d.isoformat()
    try:
        conn = _open_trades_db_ro()
        try:
            return _report_month(conn, y, m) if view == "month" else _report_day(conn, d)
        finally:
            conn.close()
    except Exception:
        return _empty_report(view, key)


# ---- Per-market cockpit endpoints (2026-11-11) --------------------------
# /api/live and /api/action are thin proxies to the TRADING service
# (settings.main_internal_url), authenticated there with the shared FEED_KEY.
# This process still never writes the trading db; actions are additionally
# gated here by a strict owner-only initData check (no dev bypass).

def _init_data(request: Request) -> str:
    return (request.headers.get("X-Telegram-Init-Data")
            or request.query_params.get("initData") or "")


def _main_headers() -> dict:
    return {"X-Feed-Key": settings.feed_key or ""}


@app.get("/api/live")
async def live(request: Request, symbol: str = "XAUUSD", _=Depends(require_viewer)):
    sym = str(symbol or "").upper()
    if sym not in MARKETS:
        raise HTTPException(status_code=400, detail=f"unknown symbol {symbol}")
    try:
        async with httpx.AsyncClient(timeout=3.0) as client:
            r = await client.get(f"{settings.main_internal_url.rstrip('/')}/api/miniapp/live",
                                 params={"symbol": sym}, headers=_main_headers())
        body = r.json() if r.status_code == 200 else None
    except Exception:
        body = None
    if not isinstance(body, dict):
        return {"symbol": sym, "ea_connected": False, "unavailable": True, "positions": []}
    is_owner = settings.miniapp_dev_bypass or miniapp_auth.owner_ok(_init_data(request))
    if not is_owner:
        for k in ("equity", "balance", "floating_pl", "pnl_total", "pnl_gold", "pnl_btc"):
            body[k] = None
    body["is_owner"] = bool(is_owner)
    return body


def _is_owner(request: Request) -> bool:
    return bool(settings.miniapp_dev_bypass or miniapp_auth.owner_ok(_init_data(request)))


@app.post("/api/action")
async def action(request: Request):
    if not await asyncio.to_thread(_is_owner, request):
        raise HTTPException(status_code=403,
                            detail="owner only — reopen the mini-app from your bot chat")
    try:
        payload = await request.json()
    except Exception:
        payload = {}
    act = str((payload or {}).get("action", "")).lower()
    sym = str((payload or {}).get("symbol", "")).upper()
    if act not in ("buy", "sell", "stop", "move_sl", "pause") or sym not in MARKETS:
        raise HTTPException(status_code=400, detail="bad action")
    fwd = {"action": act, "symbol": sym}
    if act == "move_sl":
        fwd["mode"] = str((payload or {}).get("mode", "price"))
        fwd["sl_price"] = float((payload or {}).get("sl_price", 0.0) or 0.0)
    elif act == "pause" and "paused" in (payload or {}):
        fwd["paused"] = bool(payload["paused"])
    try:
        async with httpx.AsyncClient(timeout=5.0) as client:
            r = await client.post(f"{settings.main_internal_url.rstrip('/')}/api/miniapp/action",
                                  json=fwd, headers=_main_headers())
        if r.status_code == 200:
            return r.json()
        return {"ok": False, "message": f"trading service refused ({r.status_code})"}
    except Exception:
        return {"ok": False, "message": "trading service unreachable"}


@app.get("/api/profile")
async def miniapp_get_profile(request: Request):
    if not await asyncio.to_thread(_is_owner, request):
        raise HTTPException(status_code=403, detail="owner only")
    try:
        async with httpx.AsyncClient(timeout=4.0) as client:
            r = await client.get(f"{settings.main_internal_url.rstrip('/')}/api/miniapp/profile",
                                 headers=_main_headers())
        if r.status_code == 200:
            return r.json()
        raise HTTPException(status_code=r.status_code, detail="profile unavailable")
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(status_code=502, detail="trading service unreachable")


@app.post("/api/profile")
async def miniapp_save_profile(request: Request):
    if not await asyncio.to_thread(_is_owner, request):
        raise HTTPException(status_code=403, detail="owner only")
    try:
        payload = await request.json()
    except Exception:
        payload = {}
    try:
        async with httpx.AsyncClient(timeout=6.0) as client:
            r = await client.post(f"{settings.main_internal_url.rstrip('/')}/api/miniapp/profile",
                                  json=payload, headers=_main_headers())
        if r.status_code == 200:
            return r.json()
        raise HTTPException(status_code=r.status_code, detail="save failed")
    except HTTPException:
        raise
    except Exception:
        raise HTTPException(status_code=502, detail="trading service unreachable")


DEALS_LOOKBACK_DAYS = 35
DEALS_MAX = 60


@app.get("/api/deals")
def deals(symbol: str = "XAUUSD", _=Depends(require_viewer)):
    """Closed baskets + raw trade events (newest first) + Today/Week/Month
    summary. Supports XAUUSD, BTCUSD, or ALL. Fail-open: empty payload."""
    sym = str(symbol or "").upper()
    if sym not in (*MARKETS, "ALL"):
        raise HTTPException(status_code=400, detail=f"unknown symbol {symbol}")
    empty_p = {"pl": 0.0, "trades": 0, "wins": 0, "losses": 0, "win_pct": 0.0}
    out = {"symbol": sym, "deals": [], "events": [],
           "periods": {"today": dict(empty_p), "week": dict(empty_p), "month": dict(empty_p)}}
    try:
        now = int(time.time())
        conn = _open_trades_db_ro()
        try:
            baskets = _fetch_closed_baskets(conn, now - DEALS_LOOKBACK_DAYS * 86400, now + 3600)
            raw_events = conn.execute(
                "SELECT id, ts, event, symbol, strategy_id, direction, lots, price, profit, reason, ticket "
                "FROM trades WHERE ts >= ? ORDER BY id DESC LIMIT 150",
                (now - DEALS_LOOKBACK_DAYS * 86400,),
            ).fetchall()
        finally:
            conn.close()
    except Exception:
        return out

    def _matches_sym(s_val: str, strat_val: str = "") -> bool:
        if sym == "ALL":
            return True
        return _norm_symbol(s_val, strat_val) == sym

    mine = [b for b in baskets if _matches_sym(b.get("symbol") or "", b.get("strategy_id") or "")]
    today = _server_date(now)
    monday = today - _dt.timedelta(days=today.weekday())
    def _period(pred):
        s = _summarize_baskets([b for b in mine if pred(_dt.date.fromisoformat(b["day"]))])
        return {k: s[k] for k in ("pl", "trades", "wins", "losses", "win_pct")}
    out["periods"] = {
        "today": _period(lambda d: d == today),
        "week": _period(lambda d: d >= monday),
        "month": _period(lambda d: (d.year, d.month) == (today.year, today.month)),
    }
    keep = ("open_ts", "close_ts", "day", "time", "symbol", "direction", "entries", "lots",
            "entry", "sl", "exit", "reason", "pl", "session", "strategy_id")
    deals_out = []
    for b in sorted(mine, key=lambda b: b["close_ts"], reverse=True)[:DEALS_MAX]:
        row = {k: b.get(k) for k in keep}
        ots = b.get("open_ts")
        cts = b.get("close_ts")
        row["open_time"] = _server_hhmm(int(ots)) if ots else ""
        row["open_srv_ts"] = (int(ots) + _server_offset_s(int(ots))) if ots else None
        row["close_srv_ts"] = (int(cts) + _server_offset_s(int(cts))) if cts else None
        deals_out.append(row)
    out["deals"] = deals_out
    out["server_offset_s"] = _server_offset_s(now)

    ev_out = []
    for r in raw_events:
        if not _matches_sym(r[3], r[4]):
            continue
        ts_v = int(r[1] or 0)
        ev_out.append({
            "id": int(r[0]),
            "ts": ts_v,
            "srv_ts": ts_v + _server_offset_s(ts_v),
            "day": _server_date(ts_v).isoformat(),
            "time": _server_hhmm(ts_v),
            "event": str(r[2] or ""),
            "symbol": _norm_symbol(r[3], r[4]),
            "strategy_id": str(r[4] or ""),
            "direction": str(r[5] or ""),
            "lots": float(r[6] or 0.0),
            "price": float(r[7] or 0.0),
            "profit": float(r[8] or 0.0),
            "reason": str(r[9] or ""),
            "ticket": int(r[10] or 0),
        })
        if len(ev_out) >= 100:
            break
    out["events"] = ev_out
    return out


@app.websocket("/ws")
async def ws_feed(ws: WebSocket):
    # Browsers can't set custom headers on a WS handshake, so initData
    # rides the connection URL's query string here -- no header option
    # exists for this call site (see require_viewer for the REST path).
    # viewer_allowed() is sync and can do real blocking work on a
    # membership-cache miss (sqlite open + a 5 s httpx.get) -- run it off
    # the event loop so it can't freeze every other client's broadcasts
    # and handshakes while it waits. Also defensively caught: an
    # unhandled exception here must still produce the mandated 4403
    # close, never a bare crash of the handshake.
    try:
        allowed = await asyncio.to_thread(viewer_allowed, ws.query_params.get("initData"))
    except Exception:
        allowed = False
    if not allowed:
        await ws.close(code=4403)
        return
    await ws.accept()
    hub.clients.add(ws)
    try:
        await ws.send_json({"type": "snapshot", "tick": state.tick,
                            "positions": state.positions, "tfs": TFS})
        while True:
            # Keep the socket open; inbound messages are ignored (read-only
            # feed). Disconnect surfaces here.
            await ws.receive_text()
    except WebSocketDisconnect:
        pass
    except Exception:
        pass
    finally:
        hub.clients.discard(ws)
