"""Tests for the MT5 heartbeat-stale Telegram watchdog & VPS script guardrails."""
from pathlib import Path
from types import SimpleNamespace

from app.tg.service import mt5_heartbeat_watchdog_tick


class _FakeTg:
    def __init__(self):
        self.messages: list[str] = []

    def send_message(self, text: str, *args, **kwargs):
        self.messages.append(text)
        return {"ok": True}


def _make_app():
    return SimpleNamespace(
        state=SimpleNamespace(
            latest_heartbeat=None,
            latest_heartbeats={},
            mt5_watchdog_started_at=None,
            mt5_stale_alert_active=False,
            mt5_stale_since=None,
            telegram=None,
        )
    )


def test_watchdog_startup_grace_and_single_missing_alert():
    app = _make_app()
    tg = _FakeTg()

    # t=1000: service starts, no heartbeats yet -> within grace
    assert mt5_heartbeat_watchdog_tick(app, tg=tg, now=1000.0, threshold_s=120, include_log_hint=False) is False
    assert tg.messages == []

    # t=1119: still within grace
    assert mt5_heartbeat_watchdog_tick(app, tg=tg, now=1119.0, threshold_s=120, include_log_hint=False) is False
    assert tg.messages == []

    # t=1120: threshold hit -> exactly 1 alert
    assert mt5_heartbeat_watchdog_tick(app, tg=tg, now=1120.0, threshold_s=120, include_log_hint=False) is True
    assert len(tg.messages) == 1
    assert "MT5 Heartbeat Missing" in tg.messages[0]

    # t=1300: still missing -> no duplicate spam
    assert mt5_heartbeat_watchdog_tick(app, tg=tg, now=1300.0, threshold_s=120, include_log_hint=False) is False
    assert len(tg.messages) == 1


def test_watchdog_ignores_single_stale_symbol_when_other_is_fresh():
    app = _make_app()
    tg = _FakeTg()
    app.state.latest_heartbeats = {
        "XAUUSD": (1000.0, SimpleNamespace(symbol="XAUUSD")),
        "BTCUSD": (1295.0, SimpleNamespace(symbol="BTCUSD")),
    }
    assert mt5_heartbeat_watchdog_tick(app, tg=tg, now=1300.0, threshold_s=120, include_log_hint=False) is False
    assert tg.messages == []


def test_watchdog_alerts_once_on_total_silence_and_once_on_recovery():
    app = _make_app()
    tg = _FakeTg()
    app.state.mt5_watchdog_started_at = 1000.0
    app.state.latest_heartbeats = {
        "BTCUSD": (1050.0, SimpleNamespace(symbol="BTCUSD")),
    }

    # Fresh at t=1100
    assert mt5_heartbeat_watchdog_tick(app, tg=tg, now=1100.0, threshold_s=120, include_log_hint=False) is False
    assert tg.messages == []

    # Stale at t=1175 (125s silent) -> 1 alert
    assert mt5_heartbeat_watchdog_tick(app, tg=tg, now=1175.0, threshold_s=120, include_log_hint=False) is True
    assert len(tg.messages) == 1
    assert "MT5 Heartbeat Stale" in tg.messages[0]
    assert "BTCUSD" in tg.messages[0]
    assert "2m 05s" in tg.messages[0]

    # Still stale at t=1500 -> no spam
    assert mt5_heartbeat_watchdog_tick(app, tg=tg, now=1500.0, threshold_s=120, include_log_hint=False) is False
    assert len(tg.messages) == 1

    # Heartbeat resumes at t=1510 -> 1 recovery alert
    app.state.latest_heartbeats["BTCUSD"] = (1510.0, SimpleNamespace(symbol="BTCUSD"))
    assert mt5_heartbeat_watchdog_tick(app, tg=tg, now=1512.0, threshold_s=120, include_log_hint=False) is True
    assert len(tg.messages) == 2
    assert "MT5 Heartbeat Restored" in tg.messages[1]
    assert "BTCUSD" in tg.messages[1]

    # Subsequent fresh ticks stay silent
    app.state.latest_heartbeats["BTCUSD"] = (1525.0, SimpleNamespace(symbol="BTCUSD"))
    assert mt5_heartbeat_watchdog_tick(app, tg=tg, now=1527.0, threshold_s=120, include_log_hint=False) is False
    assert len(tg.messages) == 2


def test_watchdog_disabled_when_threshold_zero():
    app = _make_app()
    tg = _FakeTg()
    app.state.mt5_watchdog_started_at = 1000.0
    assert mt5_heartbeat_watchdog_tick(app, tg=tg, now=2000.0, threshold_s=0, include_log_hint=False) is False
    assert tg.messages == []


def test_vps_launch_script_contains_wine_and_mt5_guardrails():
    repo_root = Path(__file__).resolve().parents[2]
    script = (repo_root / "scripts" / "vps-launch.sh").read_text(encoding="utf-8")
    assert "/skipupdate" in script
    assert "ensure_clean_wineserver" in script
    assert "cmd_snapshot_mt5" in script
    assert "cmd_rollback_mt5" in script
    backup_script = (repo_root / "scripts" / "backup-data.sh").read_text(encoding="utf-8")
    assert "snapshot-mt5 --only-if-healthy" in backup_script
    for unit_name, subcmd in (
        ("iziwave-mt5.service", "_run-mt5"),
        ("iziwave-feed.service", "_run-feed"),
    ):
        unit = (repo_root / "deploy" / "systemd" / unit_name).read_text(encoding="utf-8")
        assert "/usr/bin/wine" not in unit
        assert f"vps-launch.sh {subcmd}" in unit
    install_script = (repo_root / "scripts" / "vps-install.sh").read_text(encoding="utf-8")
    assert "apt-mark hold" in install_script
    assert "99-iziwave-hold-wine" in install_script
    assert "snapshot-mt5" in install_script
    assert "tailscale funnel --bg" in install_script
    assert "render_bar" in install_script
    assert "stage01_check" in install_script
    assert "stage09_check" in install_script
    assert "stage10_check" in install_script
    assert (repo_root / "deploy" / "systemd" / "iziwave-backup.timer").is_file()
    assert (repo_root / "deploy" / "systemd" / "iziwave-backup.service").is_file()
