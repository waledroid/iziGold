"""Unit, API, Telegram, and MQL5-parity tests for the 6-Stage Entry & Exit Pipeline."""
import copy
import importlib
import json
import pathlib
import re

import pytest
from fastapi.testclient import TestClient

from app.entry_pipeline import (
    ALL_NODE_IDS,
    DEFAULT_PIPELINE,
    PIPELINE_PRESETS,
    SAFETY_LOCKED_IDS,
    PipelineValidationError,
    apply_preset,
    detect_preset,
    flatten_nodes,
    load_pipeline,
    save_pipeline,
    serialize_overrides_csv,
    set_dotted_flag,
    validate_pipeline,
)

ROOT = pathlib.Path(__file__).resolve().parents[2]
PIPELINE_DIR = ROOT / "mt5" / "Include" / "XauAssistant" / "EntryPipeline"
PIPELINE_JSON = ROOT / "config" / "entry_pipeline.json"


@pytest.fixture()
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("FORECASTER", "fake")
    monkeypatch.setenv("DB_PATH", str(tmp_path / "pipe.db"))
    monkeypatch.setenv("PIPELINE_PASSWORD", "test_secret_pw")
    pipe_file = tmp_path / "entry_pipeline.json"
    pipe_file.write_text(json.dumps(DEFAULT_PIPELINE, indent=2), encoding="utf-8")
    monkeypatch.setenv("ENTRY_PIPELINE_PATH", str(pipe_file))
    from app import config, entry_pipeline, main
    importlib.reload(config)
    importlib.reload(entry_pipeline)
    importlib.reload(main)
    with TestClient(main.app) as c:
        yield c


def test_config_file_matches_default_schema():
    raw = json.loads(PIPELINE_JSON.read_text(encoding="utf-8"))
    cleaned = validate_pipeline(raw)
    assert cleaned == DEFAULT_PIPELINE


def test_mql5_node_ids_match_python_schema_exact_parity():
    """Every CEntryNode/Gate/Trigger/Path ID declared in EntryPipeline/*.mqh must
    match ALL_NODE_IDS in config/entry_pipeline.json with zero drift."""
    id_re = re.compile(r'"((?:stage[1-7]_[a-z0-9_]+)(?:\.[a-z0-9_]+)*)"')
    mql_ids = set()
    for mqh in sorted(PIPELINE_DIR.glob("Stage*.mqh")):
        mql_ids.update(id_re.findall(mqh.read_text(encoding="utf-8")))
    assert len(mql_ids) == 70
    assert mql_ids == set(ALL_NODE_IDS), (
        f"MQL5 vs Python pipeline drift: "
        f"only_mql={sorted(mql_ids - set(ALL_NODE_IDS))}, "
        f"only_py={sorted(set(ALL_NODE_IDS) - mql_ids)}"
    )


def test_safety_locked_nodes_cannot_be_disabled():
    for locked in SAFETY_LOCKED_IDS:
        with pytest.raises(PipelineValidationError, match="safety-locked"):
            set_dotted_flag(DEFAULT_PIPELINE, locked, False)


def test_validation_rejects_unknown_and_non_bool():
    bad = copy.deepcopy(DEFAULT_PIPELINE)
    bad["stage2_risk_gates"]["bogus_gate"] = True
    with pytest.raises(PipelineValidationError, match="unknown"):
        validate_pipeline(bad)

    bad2 = copy.deepcopy(DEFAULT_PIPELINE)
    bad2["stage2_risk_gates"]["adx"] = "yes"
    with pytest.raises(PipelineValidationError, match="boolean"):
        validate_pipeline(bad2)


def test_password_gate_fail_closed_and_roundtrip(client):
    # Page HTML serves cleanly (locked until password submitted)
    assert client.get("/pipeline").status_code == 200
    client.post("/api/profile", json={"name": "ops"})
    assert 'href="/pipeline"' in client.get("/").text

    # Missing or wrong password -> 403
    assert client.get("/api/entry-pipeline").status_code == 403
    assert client.get("/api/entry-pipeline", headers={"X-Pipeline-Password": "wrong"}).status_code == 403
    assert client.put("/api/entry-pipeline", json={"reset": True},
                      headers={"X-Pipeline-Password": "wrong"}).status_code == 403

    # Correct password -> 200
    hdrs = {"X-Pipeline-Password": "test_secret_pw"}
    r = client.get("/api/entry-pipeline", headers=hdrs)
    assert r.status_code == 200
    body = r.json()
    assert body["node_count"] == len(ALL_NODE_IDS)
    assert body["pipeline"]["stage4_secondary_reentry"]["same_wave"]["triggers"]["sr_bounce"] is True

    # Edit nested JSON & save
    updated = copy.deepcopy(body["pipeline"])
    updated["stage4_secondary_reentry"]["same_wave"]["triggers"]["sr_bounce"] = False
    updated["stage5_pyramid_adds"]["add2"] = False
    updated["stage6_exit_ride"]["sr_wall_watcher"]["enabled"] = False
    updated["stage6_exit_ride"]["sr_wall_watcher"]["adds_only"] = False
    updated["stage6_exit_ride"]["trend_trail"]["enabled"] = False
    updated["stage6_exit_ride"]["trend_trail"]["wide_1_5_atr"] = False
    r2 = client.put("/api/entry-pipeline", json={"pipeline": updated}, headers=hdrs)
    assert r2.status_code == 200
    assert r2.json()["active_preset"] == "custom"
    csv = r2.json()["entry_modules"]
    assert "stage4_secondary_reentry.same_wave.triggers.sr_bounce=0" in csv
    assert "stage5_pyramid_adds.add2=0" in csv
    assert "stage6_exit_ride.sr_wall_watcher=0" in csv
    assert "stage6_exit_ride.sr_wall_watcher.adds_only=0" in csv
    assert "stage6_exit_ride.trend_trail=0" in csv
    assert "stage6_exit_ride.trend_trail.wide_1_5_atr=0" in csv

    # Heartbeat carries the updated entry_modules CSV immediately
    hb = client.post("/heartbeat", json={"equity": 1000.0, "balance": 1000.0, "floating_pl": 0.0})
    assert hb.status_code == 200
    assert "stage4_secondary_reentry.same_wave.triggers.sr_bounce=0" in hb.json()["entry_modules"]
    assert "stage5_pyramid_adds.add2=0" in hb.json()["entry_modules"]
    assert "stage6_exit_ride.sr_wall_watcher=0" in hb.json()["entry_modules"]
    assert "stage6_exit_ride.trend_trail=0" in hb.json()["entry_modules"]

    # Named presets via API preserve Stage 1..4 custom toggles
    r_wr = client.put("/api/entry-pipeline", json={"preset": "wave_rider"}, headers=hdrs)
    assert r_wr.status_code == 200
    assert r_wr.json()["active_preset"] == "wave_rider"
    assert r_wr.json()["pipeline"]["stage5_pyramid_adds"]["enabled"] is False
    assert r_wr.json()["pipeline"]["stage6_exit_ride"]["trend_trail"]["enabled"] is False
    assert r_wr.json()["pipeline"]["stage4_secondary_reentry"]["same_wave"]["triggers"]["sr_bounce"] is False

    r_cd = client.put("/api/entry-pipeline", json={"preset": "chop_defense"}, headers=hdrs)
    assert r_cd.status_code == 200
    assert r_cd.json()["active_preset"] == "chop_defense"
    assert r_cd.json()["pipeline"]["stage6_exit_ride"]["sr_wall_watcher"]["adds_only"] is False
    assert r_cd.json()["pipeline"]["stage6_exit_ride"]["sr_wall_watcher"]["h4_only"] is False
    assert r_cd.json()["pipeline"]["stage6_exit_ride"]["half_atr_breakeven"] is True
    assert r_cd.json()["pipeline"]["stage6_exit_ride"]["trend_trail"]["bar_close_only"] is False
    assert r_cd.json()["pipeline"]["stage6_exit_ride"]["trend_trail"]["wide_1_5_atr"] is False

    # Unknown preset rejected with 400
    assert client.put("/api/entry-pipeline", json={"preset": "bogus"}, headers=hdrs).status_code == 400

    # Safety-locked node rejected with 400
    r3 = client.put(
        "/api/entry-pipeline",
        json={"id": "stage2_risk_gates.kill_switch", "enabled": False},
        headers=hdrs,
    )
    assert r3.status_code == 400

    # Reset restores defaults (hybrid_runner)
    r4 = client.put("/api/entry-pipeline", json={"reset": True}, headers=hdrs)
    assert r4.status_code == 200
    assert r4.json()["active_preset"] == "hybrid_runner"
    assert r4.json()["pipeline"]["stage5_pyramid_adds"]["add2"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["banker_harvest"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["half_atr_breakeven"] is False
    assert r4.json()["pipeline"]["stage6_exit_ride"]["sr_wall_watcher"]["adds_only"] is False
    assert r4.json()["pipeline"]["stage6_exit_ride"]["sr_wall_watcher"]["h4_only"] is False
    assert r4.json()["pipeline"]["stage6_exit_ride"]["sr_wall_watcher"]["m15_extended"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["trend_trail"]["enabled"] is False
    assert r4.json()["pipeline"]["stage6_exit_ride"]["wave_retracement"]["enabled"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["wave_retracement"]["ema21_reversal"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["wave_retracement"]["atr_reversal_cap"] is True
    assert r4.json()["pipeline"]["stage7_volume_profile"]["enabled"] is True
    assert r4.json()["pipeline"]["stage7_volume_profile"]["outside_va"] is True
    assert r4.json()["pipeline"]["stage7_volume_profile"]["skip_hvn"] is True
    assert r4.json()["pipeline"]["stage7_volume_profile"]["no_poc_adds"] is True
    assert r4.json()["pipeline"]["stage7_volume_profile"]["draw_chart"] is False

    # Stage 7 master toggle works independently via API and preserves active preset
    r5 = client.put(
        "/api/entry-pipeline",
        json={"id": "stage7_volume_profile", "enabled": False},
        headers=hdrs,
    )
    assert r5.status_code == 200
    assert "stage7_volume_profile=0" in r5.json()["entry_modules"]
    assert r5.json()["active_preset"] == "hybrid_runner"


def test_blank_password_fails_closed(tmp_path, monkeypatch):
    monkeypatch.setenv("FORECASTER", "fake")
    monkeypatch.setenv("DB_PATH", str(tmp_path / "blank.db"))
    monkeypatch.setenv("PIPELINE_PASSWORD", "")
    from app import config, entry_pipeline, main
    importlib.reload(config)
    importlib.reload(entry_pipeline)
    importlib.reload(main)
    with TestClient(main.app) as c:
        assert c.get("/api/entry-pipeline", headers={"X-Pipeline-Password": ""}).status_code == 403


def test_telegram_pipeline_command_and_no_channel_mirror(client):
    from app.telegram import handle_command, mirror_command_text

    # Never mirror /pipeline (protects password from broadcast channels)
    assert mirror_command_text("/pipeline test_secret_pw", client.app) is None

    # Wrong password rejected
    assert "Invalid" in handle_command("/pipeline badpw", client.app)

    # View JSON with right password
    view = handle_command("/pipeline test_secret_pw", client.app)
    assert "stage5_pyramid_adds" in view

    # Set individual dotted keys
    reply = handle_command(
        "/pipeline test_secret_pw set stage2_risk_gates.adx=false stage5_pyramid_adds.add2=off",
        client.app,
    )
    assert "Saved entry_pipeline.json" in reply
    data = load_pipeline()
    assert data["stage2_risk_gates"]["adx"] is False
    assert data["stage5_pyramid_adds"]["add2"] is False

    # Safety-locked rejected in Telegram too
    refused = handle_command(
        "/pipeline test_secret_pw set stage1_preflight.allow_live_trading=false",
        client.app,
    )
    assert "Validation failed" in refused

    # Presets in Telegram
    plist = handle_command("/pipeline test_secret_pw preset", client.app)
    assert "wave_rider" in plist and "hybrid_runner" in plist and "chop_defense" in plist

    papply = handle_command("/pipeline test_secret_pw preset wave_rider", client.app)
    assert "Applied preset 'wave_rider'" in papply
    assert detect_preset(load_pipeline()) == "wave_rider"
    assert load_pipeline()["stage2_risk_gates"]["adx"] is False  # Stage 1..4 preserved

    # Reset in Telegram
    res = handle_command("/pipeline test_secret_pw reset", client.app)
    assert "reset" in res.lower()
    assert detect_preset(load_pipeline()) == "hybrid_runner"
    assert load_pipeline()["stage2_risk_gates"]["adx"] is True
