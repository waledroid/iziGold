"""Unit tests for RuntimeState, OverlayCache, TelegramBotService, and DB heartbeat pruning."""
import time
from types import SimpleNamespace

from app.db import SignalDb
from app.runtime_state import OverlayCache, RuntimeState


def test_overlay_cache_keeps_concurrent_symbols_without_eviction():
    cache = OverlayCache(max_entries=8)
    fp_xau = ("M15", 200, 1700000000, 3800.5)
    fp_btc = ("M15", 200, 1700000000, 46000.0)
    xau_payload = {"symbol": "XAUUSD", "ema21": [1, 2]}
    btc_payload = {"symbol": "BTCUSD", "ema21": [3, 4]}

    cache.set("XAUUSD", "iziGold15", fp_xau, xau_payload)
    cache.set("BTCUSD", "iziBit15", fp_btc, btc_payload)

    # Both symbols stay cached simultaneously (no cross-symbol thrashing)
    assert cache.get("XAUUSD", "iziGold15", fp_xau) is xau_payload
    assert cache.get("BTCUSD", "iziBit15", fp_btc) is btc_payload

    # New candle fingerprint misses cleanly
    assert cache.get("BTCUSD", "iziBit15", ("M15", 200, 1700000900, 46100.0)) is None


def test_runtime_state_freshest_and_open_positions():
    app = SimpleNamespace(
        state=SimpleNamespace(
            latest_heartbeat=(1000.0, SimpleNamespace(symbol="XAUUSD", positions=[{"ticket": 1}])),
            latest_heartbeats={
                "XAUUSD": (1000.0, SimpleNamespace(symbol="XAUUSD", positions=[{"ticket": 1}])),
                "BTCUSD": (1050.0, SimpleNamespace(symbol="BTCUSD", positions=[{"ticket": 2}, {"ticket": 3}])),
            },
        )
    )
    ts, hb, sym = RuntimeState.freshest_heartbeat(app)
    assert ts == 1050.0
    assert sym == "BTCUSD"
    assert len(hb.positions) == 2

    # At now=1080 with max_age=60: BTCUSD is fresh (age 30s, 2 pos), XAUUSD is stale (age 80s)
    assert RuntimeState.open_positions_count(app, max_age_s=60.0, now=1080.0) == 2
    # At now=1055: both fresh -> 3 positions total
    assert RuntimeState.open_positions_count(app, max_age_s=60.0, now=1055.0) == 3


def test_db_prune_old_heartbeats(tmp_path):
    db = SignalDb(str(tmp_path / "prune.db"))
    now = int(time.time())
    old_ts = now - 45 * 86400
    recent_ts = now - 2 * 86400
    db.conn.execute(
        "INSERT INTO heartbeats (ts, equity, balance, floating_pl, open_count, kill_switch) "
        "VALUES (?, 1000, 1000, 0, 0, 0)",
        (old_ts,),
    )
    db.conn.execute(
        "INSERT INTO heartbeats (ts, equity, balance, floating_pl, open_count, kill_switch) "
        "VALUES (?, 1050, 1050, 0, 0, 0)",
        (recent_ts,),
    )
    db.conn.commit()

    deleted = db.prune_old_heartbeats(keep_days=30)
    assert deleted == 1
    remaining = db.conn.execute("SELECT COUNT(*) FROM heartbeats").fetchone()[0]
    assert remaining == 1
