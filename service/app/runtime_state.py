"""Shared runtime state accessors and per-symbol overlay cache classes.

Centralizes heartbeat freshness lookups, per-symbol heartbeat resolution, and
cross-symbol overlay caching so routers, Telegram background loops, and tickers
never duplicate state inspection logic or evict each other's cached overlays.
"""
from __future__ import annotations

import time
from typing import Any


class RuntimeState:
    """Typed helper methods over FastAPI's `app.state` runtime containers."""

    @staticmethod
    def dump_obj(obj: Any) -> dict[str, Any]:
        """Serialize a Pydantic model, dict, or SimpleNamespace safely."""
        if obj is None:
            return {}
        if hasattr(obj, "model_dump"):
            return obj.model_dump()
        if isinstance(obj, dict):
            return dict(obj)
        return dict(vars(obj))

    @staticmethod
    def freshest_heartbeat(app) -> tuple[float | None, Any, str]:
        """Return `(ts, hb, symbol)` for the freshest EA heartbeat across all symbols."""
        best_ts: float | None = None
        best_hb: Any = None
        best_sym = "MT5"

        hbs = getattr(app.state, "latest_heartbeats", None) or {}
        for sym_key, pair in hbs.items():
            if not pair or not isinstance(pair, tuple) or len(pair) < 2:
                continue
            ts, hb = float(pair[0]), pair[1]
            if best_ts is None or ts > best_ts:
                best_ts = ts
                best_hb = hb
                best_sym = str(getattr(hb, "symbol", None) or sym_key or "MT5").upper()

        single = getattr(app.state, "latest_heartbeat", None)
        if single and isinstance(single, tuple) and len(single) >= 2:
            ts, hb = float(single[0]), single[1]
            if best_ts is None or ts > best_ts:
                best_ts = ts
                best_hb = hb
                best_sym = str(getattr(hb, "symbol", None) or "MT5").upper()

        return best_ts, best_hb, best_sym

    @staticmethod
    def heartbeat_for(app, symbol: str) -> tuple[float, Any] | None:
        """Return `(ts, hb)` for a canonical symbol (or matching single fallback)."""
        sym = (symbol or "XAUUSD").strip().upper()
        hbs = getattr(app.state, "latest_heartbeats", None) or {}
        if sym in hbs:
            return hbs[sym]
        single = getattr(app.state, "latest_heartbeat", None)
        if single is not None and isinstance(single, tuple) and len(single) >= 2:
            s_sym = str(getattr(single[1], "symbol", "") or "").upper()
            if s_sym == sym or (not s_sym and sym == "XAUUSD"):
                return single
        return None

    @staticmethod
    def open_positions_count(app, max_age_s: float, now: float | None = None) -> int:
        """Count open positions across all fresh symbol heartbeats."""
        now_ts = time.time() if now is None else float(now)
        hbs = getattr(app.state, "latest_heartbeats", None) or {}
        if hbs:
            total = 0
            for pair in hbs.values():
                if not pair or not isinstance(pair, tuple) or len(pair) < 2:
                    continue
                ts, hb = float(pair[0]), pair[1]
                if now_ts - ts <= max_age_s:
                    total += len(getattr(hb, "positions", None) or [])
            return total
        latest = getattr(app.state, "latest_heartbeat", None)
        if latest is not None and (now_ts - float(latest[0])) <= max_age_s:
            return len(getattr(latest[1], "positions", None) or [])
        return 0


class OverlayCache:
    """Per-(symbol, strategy) overlay memoization cache.

    Unlike a global single-slot dict that evicts XAUUSD whenever BTCUSD polls
    (and vice versa), each `(symbol, strategy)` slot keeps its own latest
    `(fingerprint, payload)` pair, bounded by `max_entries`.
    """

    def __init__(self, max_entries: int = 16):
        self._max_entries = max(4, int(max_entries))
        self._slots: dict[tuple[str, str], tuple[tuple[Any, ...], dict[str, Any]]] = {}

    def get(self, symbol: str, strategy: str, fingerprint: tuple[Any, ...]) -> dict[str, Any] | None:
        entry = self._slots.get((symbol, strategy))
        if entry is not None and entry[0] == fingerprint:
            return entry[1]
        return None

    def set(self, symbol: str, strategy: str, fingerprint: tuple[Any, ...], payload: dict[str, Any]) -> None:
        slot_key = (symbol, strategy)
        if slot_key not in self._slots and len(self._slots) >= self._max_entries:
            oldest = next(iter(self._slots))
            self._slots.pop(oldest, None)
        self._slots[slot_key] = (fingerprint, payload)

    def clear(self) -> None:
        self._slots.clear()

    def __len__(self) -> int:
        return len(self._slots)
