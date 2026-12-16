"""Trades and Heartbeats repository mixin for SignalDb."""

from __future__ import annotations

import time


class TradeRepoMixin:
    def insert_heartbeat(self, hb: dict) -> bool:
        with self._lock:
            now = int(time.time())
            last = self._last_hb_ts
            if last is not None and now - last < 60:
                return False
            self.conn.execute(
                "INSERT INTO heartbeats (ts, equity, balance, floating_pl, open_count,"
                " kill_switch, exposure_min, active_strategy) VALUES (?,?,?,?,?,?,?,?)",
                (now, hb["equity"], hb["balance"], hb["floating_pl"], hb["open_count"],
                 int(hb["kill_switch"]), hb["exposure_min"], hb["active_strategy"]))
            self.conn.commit()
            self._last_hb_ts = now
            return True

    def equity_series(self, limit: int = 1440) -> list:
        rows = self.conn.execute(
            "SELECT ts, equity, balance, floating_pl FROM heartbeats"
            " ORDER BY ts DESC LIMIT ?", (limit,)).fetchall()
        return [{"ts": t, "equity": e, "balance": b, "floating_pl": f}
                for t, e, b, f in reversed(rows)]

    def insert_trade(self, ev: dict) -> int:
        with self._lock:
            cur = self.conn.execute(
                "INSERT INTO trades (ts, event, symbol, strategy_id, direction, lots, price,"
                " sl, reason, ticket, profit, tp, final, entry_mode, htf_agree,"
                " ema200_agree, news_blackout, rsi_agree, sr_agree, sr_tier,"
                " slippage_pts, exec_ms, req_price,"
                " fib_mode, fib_retrace_pct, fib_ext_pct, fib_confluent)"
                " VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
                (int(time.time()), ev["event"], ev.get("symbol", "XAUUSD"), ev.get("strategy_id", "unknown"),
                 ev["direction"], ev["lots"], ev["price"], ev.get("sl", 0.0),
                 ev.get("reason", ""), ev.get("ticket", 0), ev.get("profit", 0.0),
                 ev.get("tp", 0.0), int(ev.get("final", True)),
                 ev.get("entry_mode", ""), int(ev.get("htf_agree", -1)),
                 int(ev.get("ema200_agree", -1)), int(ev.get("news_blackout", -1)),
                 int(ev.get("rsi_agree", -1)),
                 int(ev.get("sr_agree", -1)), str(ev.get("sr_tier", "") or ""),
                 float(ev.get("slippage_pts", 0.0)), int(ev.get("exec_ms", 0)),
                 float(ev.get("req_price", 0.0)),
                 str(ev.get("fib_mode", "") or ""),
                 float(ev.get("fib_retrace_pct", -1.0)),
                 float(ev.get("fib_ext_pct", -1.0)),
                 int(ev.get("fib_confluent", -1))))
            self.conn.commit()
            return cur.lastrowid

    def get_open_trade_ts(self, ticket: int) -> int | None:
        try:
            row = self.conn.execute(
                "SELECT ts FROM trades WHERE ticket=? AND event IN ('open', 'add') ORDER BY id DESC LIMIT 1",
                (int(ticket),)
            ).fetchone()
            return row[0] if row else None
        except Exception:
            return None

    def recent_trades(self, limit: int = 50, symbol: str | None = None) -> list:
        cols = ["id", "ts", "event", "symbol", "strategy_id", "direction", "lots", "price",
                "sl", "reason", "ticket", "screenshot_path", "profit", "render_path",
                "tp", "final", "entry_mode", "htf_agree", "ema200_agree",
                "news_blackout", "rsi_agree", "sr_agree", "sr_tier",
                "slippage_pts", "exec_ms", "req_price",
                "fib_mode", "fib_retrace_pct", "fib_ext_pct", "fib_confluent"]
        if symbol:
            rows = self.conn.execute(
                f"SELECT {', '.join(cols)} FROM trades WHERE symbol = ? ORDER BY id DESC LIMIT ?",
                (symbol, limit)).fetchall()
        else:
            rows = self.conn.execute(
                f"SELECT {', '.join(cols)} FROM trades ORDER BY id DESC LIMIT ?",
                (limit,)).fetchall()
        return [dict(zip(cols, r)) for r in rows]

    def slippage_stats(self) -> dict:
        """Aggregate slippage and execution latency stats."""
        row = self.conn.execute(
            "SELECT COUNT(*), AVG(slippage_pts), MAX(slippage_pts), AVG(exec_ms), MAX(exec_ms)"
            " FROM trades WHERE event IN ('open', 'add') AND (slippage_pts != 0 OR exec_ms > 0)"
        ).fetchone()
        if not row or not row[0]:
            return {"count": 0, "avg_slippage_pts": 0.0, "max_slippage_pts": 0.0,
                    "avg_exec_ms": 0, "max_exec_ms": 0}
        return {
            "count": row[0],
            "avg_slippage_pts": round(row[1] or 0.0, 2),
            "max_slippage_pts": round(row[2] or 0.0, 2),
            "avg_exec_ms": round(row[3] or 0, 1),
            "max_exec_ms": round(row[4] or 0, 1),
        }

    def realized_pnl(self, since_ts: int) -> tuple:
        row = self.conn.execute(
            "SELECT COALESCE(SUM(profit), 0), COUNT(*) FROM trades"
            " WHERE event='close' AND ts >= ?", (int(since_ts),)).fetchone()
        return (row[0] or 0.0, row[1] or 0)

    def strategy_pnl(self) -> dict:
        out = {}
        for sid, total, count in self.conn.execute(
                "SELECT strategy_id, COALESCE(SUM(profit), 0), COUNT(*)"
                " FROM trades WHERE event='close' GROUP BY strategy_id"):
            out[sid or "unknown"] = (total or 0.0, count)
        return out

    def set_screenshot(self, trade_id: int, path: str) -> None:
        with self._lock:
            self.conn.execute(
                "UPDATE trades SET screenshot_path=? WHERE id=?", (path, trade_id))
            self.conn.commit()

    def set_render(self, trade_id: int, path: str) -> None:
        with self._lock:
            self.conn.execute(
                "UPDATE trades SET render_path=? WHERE id=?", (path, trade_id))
            self.conn.commit()

    def fib_scorecard(self) -> dict:
        """Compare live/shadow trade outcomes across Stage 8 Fib mode (off vs on)
        and entry retracement buckets (<50%, 50-78.6%, >=78.6%)."""
        def _agg(rows):
            out = {}
            for key, n, wins, pnl, gross_win, gross_loss in rows:
                n = int(n or 0)
                wins = int(wins or 0)
                pnl = round(float(pnl or 0.0), 2)
                gw = float(gross_win or 0.0)
                gl = abs(float(gross_loss or 0.0))
                pf = round(gw / gl, 2) if gl > 0 else (None if gw == 0 else 99.0)
                out[str(key)] = {
                    "trades": n,
                    "wins": wins,
                    "win_rate_pct": round(100.0 * wins / n, 1) if n else 0.0,
                    "net_pnl": pnl,
                    "profit_factor": pf,
                }
            return out

        mode_rows = self.conn.execute(
            "SELECT CASE WHEN fib_mode LIKE '%+T:%' THEN 'fib_full'"
            "            WHEN fib_mode LIKE 'trade:%' THEN 'fib_trade'"
            "            WHEN fib_mode LIKE 'on%' THEN 'fib_on'"
            "            WHEN fib_mode != '' THEN 'fib_off'"
            "            ELSE 'legacy' END AS grp,"
            " COUNT(*), SUM(CASE WHEN profit > 0 THEN 1 ELSE 0 END),"
            " SUM(profit),"
            " SUM(CASE WHEN profit > 0 THEN profit ELSE 0 END),"
            " SUM(CASE WHEN profit < 0 THEN profit ELSE 0 END)"
            " FROM trades WHERE event='close' GROUP BY grp"
        ).fetchall()

        bucket_rows = self.conn.execute(
            "SELECT CASE WHEN fib_retrace_pct < 0 THEN 'unknown'"
            "            WHEN fib_retrace_pct < 0.50 THEN 'early_<50'"
            "            WHEN fib_retrace_pct < 0.786 THEN 'mid_50_786'"
            "            ELSE 'late_>=786' END AS grp,"
            " COUNT(*), SUM(CASE WHEN profit > 0 THEN 1 ELSE 0 END),"
            " SUM(profit),"
            " SUM(CASE WHEN profit > 0 THEN profit ELSE 0 END),"
            " SUM(CASE WHEN profit < 0 THEN profit ELSE 0 END)"
            " FROM trades WHERE event='close' AND fib_retrace_pct >= 0 GROUP BY grp"
        ).fetchall()

        return {
            "by_mode": _agg(mode_rows),
            "by_retrace_bucket": _agg(bucket_rows),
        }
