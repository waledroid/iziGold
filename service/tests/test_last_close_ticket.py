# /api/last-close-ticket — the reconciler's replay guard (incident
# 2026-08-31: a hard power cut rolled the EA's MT5-global watermark back a
# week, and the reconciler re-reported all 25 of the prior week's closes; 10
# aggregate-reported legs weren't ticket-dedupable and 4 fired duplicate
# Telegram profit alerts). The EA now asks the service for the newest close
# ticket it has recorded and takes max(local watermark, this) before
# replaying, so a rolled-back watermark can't resurrect closes the service
# already knows about.
import importlib

import pytest
from fastapi.testclient import TestClient


@pytest.fixture()
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("FORECASTER", "fake")
    monkeypatch.setenv("DB_PATH", str(tmp_path / "ui.db"))
    from app import config, main
    importlib.reload(config)
    importlib.reload(main)
    with TestClient(main.app) as c:
        yield c


def _close(client, ticket, profit=1.0):
    return client.post("/trade-event", json={
        "event": "close", "strategy_id": "t", "direction": "BUY",
        "lots": 0.01, "price": 4000.0, "sl": 0.0, "reason": "stop-loss",
        "ticket": ticket, "profit": profit, "tp": 0.0, "final": True})


def test_empty_db_returns_zero(client):
    r = client.get("/api/last-close-ticket")
    assert r.status_code == 200
    assert r.json() == {"ticket": 0}


def test_returns_max_close_ticket_ignoring_aggregates_and_opens(client):
    client.post("/trade-event", json={
        "event": "open", "strategy_id": "t", "direction": "BUY",
        "lots": 0.01, "price": 4000.0, "sl": 0.0, "reason": "signal BUY",
        "ticket": 9_999_999_999, "profit": 0.0, "tp": 0.0, "final": True})
    _close(client, 1516121563)
    _close(client, 0)            # aggregate close (profit lock) — no ticket
    _close(client, 1522440869)
    _close(client, 1520195809)
    assert client.get("/api/last-close-ticket").json() == {"ticket": 1522440869}


def test_per_symbol_isolation_and_ignores_position_ticket_closes(client):
    # Open/add position tickets (2.1B range) must not poison deal-ticket watermark (1.7B range)
    client.post("/trade-event", json={
        "event": "add", "strategy_id": "iziBit15", "symbol": "BTCUSD", "direction": "SELL",
        "lots": 0.05, "price": 59950.0, "sl": 60100.0, "reason": "pyramid add #1",
        "ticket": 2138956768, "profit": 0.0, "tp": 0.0, "final": False})
    # Legacy close that mistakenly passed position ticket 2138956768
    client.post("/trade-event", json={
        "event": "close", "strategy_id": "iziBit15", "symbol": "BTCUSD", "direction": "SELL",
        "lots": 0.05, "price": 59955.0, "sl": 0.0, "reason": "internal SL",
        "ticket": 2138956768, "profit": -6.8, "tp": 0.0, "final": False})
    # Real closing deal tickets per symbol
    client.post("/trade-event", json={
        "event": "close", "strategy_id": "iziBit15", "symbol": "BTCUSD", "direction": "SELL",
        "lots": 0.03, "price": 59604.0, "sl": 0.0, "reason": "stop-loss",
        "ticket": 1720444765, "profit": 14.5, "tp": 0.0, "final": True})
    client.post("/trade-event", json={
        "event": "close", "strategy_id": "iziGold15", "symbol": "XAUUSD", "direction": "SELL",
        "lots": 0.03, "price": 3595.0, "sl": 0.0, "reason": "stop-loss",
        "ticket": 1719854206, "profit": -47.5, "tp": 0.0, "final": True})

    assert client.get("/api/last-close-ticket?symbol=XAUUSD").json() == {"ticket": 1719854206}
    assert client.get("/api/last-close-ticket?symbol=BTCUSD").json() == {"ticket": 1720444765}
    assert client.get("/api/last-close-ticket").json() == {"ticket": 1720444765}
