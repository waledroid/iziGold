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
PIPELINE_DIR = ROOT / "mt5" / "Include" / "iziWave" / "EntryPipeline"
PIPELINE_JSON = ROOT / "config" / "entry_pipeline.json"


@pytest.fixture()
def client(tmp_path, monkeypatch):
    monkeypatch.setenv("FORECASTER", "fake")
    monkeypatch.setenv("DB_PATH", str(tmp_path / "pipe.db"))
    monkeypatch.setenv("PIPELINE_PASSWORD", "test_secret_pw")
    pipe_file = tmp_path / "entry_pipeline.json"
    pipe_file.write_text(json.dumps(DEFAULT_PIPELINE, indent=2), encoding="utf-8")
    monkeypatch.setenv("ENTRY_PIPELINE_PATH", str(pipe_file))
    from app.regimes import DEFAULT_REGIMES_CONFIG
    reg_file = tmp_path / "regimes.json"
    reg_file.write_text(json.dumps(DEFAULT_REGIMES_CONFIG, indent=2), encoding="utf-8")
    monkeypatch.setenv("REGIMES_PATH", str(reg_file))
    from app import config, entry_pipeline, main, regimes
    importlib.reload(config)
    importlib.reload(regimes)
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
    id_re = re.compile(r'"((?:stage[1-8]_[a-z0-9_]+)(?:\.[a-z0-9_]+)*)"')
    mql_ids = set()
    for mqh in sorted(PIPELINE_DIR.glob("Stage*.mqh")):
        mql_ids.update(id_re.findall(mqh.read_text(encoding="utf-8")))
    assert len(mql_ids) == 83
    assert "stage3_primary_flip.stretch_defer" in mql_ids
    assert "stage8_fibonacci" in mql_ids
    assert "stage8_fibonacci.pullback_golden_zone" in mql_ids
    assert "stage8_fibonacci.fib_trade" in mql_ids
    assert "stage8_fibonacci.fib_trade.fib_sl" in mql_ids
    assert "stage8_fibonacci.fib_trade.fib_pyramids" in mql_ids
    assert "stage8_fibonacci.fib_trade.fib_tp" in mql_ids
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

    # Active hybrid_runner preset & parked iziwave_core preset preserve Stage 1..4 custom toggles
    r_ic = client.put("/api/entry-pipeline", json={"preset": "iziwave_core"}, headers=hdrs)
    assert r_ic.status_code == 200
    assert r_ic.json()["active_preset"] == "iziwave_core"
    assert r_ic.json()["pipeline"]["stage5_pyramid_adds"]["enabled"] is True
    assert r_ic.json()["pipeline"]["stage5_pyramid_adds"]["internal_sl_ladder"] is False
    assert r_ic.json()["pipeline"]["stage6_exit_ride"]["sr_wall_watcher"]["enabled"] is True
    assert r_ic.json()["pipeline"]["stage6_exit_ride"]["sr_wall_watcher"]["h4_only"] is False
    assert r_ic.json()["pipeline"]["stage6_exit_ride"]["banker_harvest"] is True
    assert r_ic.json()["pipeline"]["stage6_exit_ride"]["half_atr_breakeven"] is True
    assert r_ic.json()["pipeline"]["stage6_exit_ride"]["wave_retracement"]["ema21_reversal"] is True
    assert r_ic.json()["pipeline"]["stage6_exit_ride"]["trend_trail"]["enabled"] is False
    assert r_ic.json()["pipeline"]["stage4_secondary_reentry"]["same_wave"]["triggers"]["sr_bounce"] is False

    # Retired/unknown presets rejected with 400
    assert client.put("/api/entry-pipeline", json={"preset": "wave_rider"}, headers=hdrs).status_code == 400
    assert client.put("/api/entry-pipeline", json={"preset": "chop_defense"}, headers=hdrs).status_code == 400
    assert client.put("/api/entry-pipeline", json={"preset": "bogus"}, headers=hdrs).status_code == 400

    # Safety-locked node rejected with 400
    r3 = client.put(
        "/api/entry-pipeline",
        json={"id": "stage2_risk_gates.kill_switch", "enabled": False},
        headers=hdrs,
    )
    assert r3.status_code == 400

    # Reset restores active hybrid_runner defaults (fixed brakes + safe booster)
    r4 = client.put("/api/entry-pipeline", json={"reset": True}, headers=hdrs)
    assert r4.status_code == 200
    assert r4.json()["active_preset"] == "hybrid_runner"
    assert r4.json()["pipeline"]["stage5_pyramid_adds"]["add2"] is True
    assert r4.json()["pipeline"]["stage5_pyramid_adds"]["internal_sl_ladder"] is False
    assert r4.json()["pipeline"]["stage6_exit_ride"]["banker_harvest"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["half_atr_breakeven"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["sr_wall_watcher"]["enabled"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["sr_wall_watcher"]["adds_only"] is False
    assert r4.json()["pipeline"]["stage6_exit_ride"]["sr_wall_watcher"]["h4_only"] is False
    assert r4.json()["pipeline"]["stage6_exit_ride"]["sr_wall_watcher"]["m15_extended"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["trend_trail"]["enabled"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["wave_retracement"]["enabled"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["wave_retracement"]["ema21_reversal"] is True
    assert r4.json()["pipeline"]["stage6_exit_ride"]["wave_retracement"]["atr_reversal_cap"] is True
    assert r4.json()["pipeline"]["stage7_volume_profile"]["enabled"] is True
    assert r4.json()["pipeline"]["stage7_volume_profile"]["outside_va"] is False
    assert r4.json()["pipeline"]["stage7_volume_profile"]["skip_hvn"] is False
    assert r4.json()["pipeline"]["stage7_volume_profile"]["no_poc_adds"] is False
    assert r4.json()["pipeline"]["stage7_volume_profile"]["apply_to_reentries"] is False
    assert r4.json()["pipeline"]["stage7_volume_profile"]["draw_chart"] is False
    assert r4.json()["pipeline"]["stage8_fibonacci"]["ext_exit_161"] is True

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

    # Presets in Telegram (hybrid_runner active + iziwave_core parked)
    plist = handle_command("/pipeline test_secret_pw preset", client.app)
    assert "hybrid_runner" in plist and "iziwave_core" in plist and "chop_defense" not in plist

    papply = handle_command("/pipeline test_secret_pw preset iziwave_core", client.app)
    assert "Applied preset 'iziwave_core'" in papply
    assert detect_preset(load_pipeline()) == "iziwave_core"
    assert load_pipeline()["stage2_risk_gates"]["adx"] is False  # Stage 1..4 preserved

    # Reset in Telegram
    res = handle_command("/pipeline test_secret_pw reset", client.app)
    assert "reset" in res.lower()
    assert detect_preset(load_pipeline()) == "hybrid_runner"
    assert load_pipeline()["stage2_risk_gates"]["adx"] is True

    # Auto-Regime toggle in Telegram (default OFF)
    assert "OFF" in handle_command("/pipeline test_secret_pw auto", client.app)
    assert "ENABLED" in handle_command("/pipeline test_secret_pw auto on", client.app)
    assert "ON" in handle_command("/pipeline test_secret_pw auto", client.app)
    assert "DISABLED" in handle_command("/pipeline test_secret_pw auto off", client.app)


def test_regimes_json_schema_hot_reload_and_heartbeat(client):
    from app.regimes import (
        DEFAULT_REGIMES_CONFIG,
        RegimeValidationError,
        load_regimes_config,
        validate_regimes_config,
    )

    # Repo config/regimes.json matches schema & default profiles
    repo_reg = json.loads((ROOT / "config" / "regimes.json").read_text(encoding="utf-8"))
    assert validate_regimes_config(repo_reg) == DEFAULT_REGIMES_CONFIG

    hdrs = {"X-Pipeline-Password": "test_secret_pw"}
    # /api/regimes password gate
    assert client.get("/api/regimes").status_code == 403
    r = client.get("/api/regimes", headers=hdrs)
    assert r.status_code == 200
    assert r.json()["auto_regime"] is False
    assert "CHOP=hybrid_runner" in r.json()["regime_auto_rules"]
    assert "hybrid_runner:" in r.json()["regime_profiles"]
    assert "iziwave_core:" in r.json()["regime_profiles"]
    assert "chop_defense:" not in r.json()["regime_profiles"]

    # Add a custom 4th modular regime via PUT /api/regimes and toggle auto_regime=true
    cfg = copy.deepcopy(r.json()["regimes_config"])
    cfg["auto_regime"] = True
    cfg["regimes"]["scalp_guard"] = {
        "label": "Scalp Guard",
        "description": "Tight defensive scalp regime",
        "overrides": {
            "stage5_pyramid_adds": False,
            "stage6_exit_ride": True,
            "stage6_exit_ride.half_atr_breakeven": True,
            "stage6_exit_ride.trend_trail": True,
        },
    }
    cfg["auto_rules"]["CHOP"] = "scalp_guard"
    r_put = client.put("/api/regimes", json={"regimes_config": cfg}, headers=hdrs)
    assert r_put.status_code == 200
    assert r_put.json()["auto_regime"] is True
    assert "scalp_guard:" in r_put.json()["regime_profiles"]
    assert "CHOP=scalp_guard" in r_put.json()["regime_auto_rules"]

    # Custom regime is immediately available via /api/entry-pipeline and /heartbeat
    ep = client.get("/api/entry-pipeline", headers=hdrs).json()
    preset_names = [p["name"] for p in ep["presets"]]
    assert "scalp_guard" in preset_names
    assert ep["auto_regime"] is True

    hb = client.post("/heartbeat", json={
        "equity": 1000.0, "balance": 1000.0, "floating_pl": 0.0, "active_regime": "scalp_guard"
    })
    assert hb.status_code == 200
    hbj = hb.json()
    assert hbj["auto_regime"] is True
    assert hbj["regime_switch_flat_only"] is True
    assert "CHOP=scalp_guard" in hbj["regime_auto_rules"]
    assert "scalp_guard:" in hbj["regime_profiles"]

    # Validation rejects safety-locked disable, unknown node, and unknown rule target
    bad = copy.deepcopy(DEFAULT_REGIMES_CONFIG)
    bad["regimes"]["iziwave_core"]["overrides"]["stage2_risk_gates.kill_switch"] = False
    with pytest.raises(RegimeValidationError, match="safety-locked"):
        validate_regimes_config(bad)

    bad2 = copy.deepcopy(DEFAULT_REGIMES_CONFIG)
    bad2["auto_rules"]["CHOP"] = "missing_regime"
    with pytest.raises(RegimeValidationError, match="unknown regime"):
        validate_regimes_config(bad2)

    # Reset /api/regimes back to defaults (auto_regime=False)
    r_res = client.put("/api/regimes", json={"reset": True}, headers=hdrs)
    assert r_res.status_code == 200
    assert load_regimes_config()["auto_regime"] is False


def test_mql5_regime_manager_registered_on_bus():
    ea_src = (ROOT / "mt5" / "Experts" / "iziWave.mq5").read_text(encoding="utf-8")
    mod_types = (ROOT / "mt5" / "Include" / "iziWave" / "Core" / "ModuleTypes.mqh").read_text(encoding="utf-8")
    reg_mqh = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "RegimeManager.mqh").read_text(encoding="utf-8")
    assert "EVT_REGIME_CHANGED" in mod_types
    assert "class CRegimeManager : public IIziModule" in reg_mqh
    assert 'IIziModule("regime_manager"' in reg_mqh
    assert "g_bus.Register(&g_regimeMgr);" in ea_src


def test_stage8_fibonacci_defaults_toggle_and_scorecard(client):
    hdrs = {"X-Pipeline-Password": "test_secret_pw"}
    ep = client.get("/api/entry-pipeline", headers=hdrs).json()
    s8 = ep["pipeline"]["stage8_fibonacci"]
    assert s8["enabled"] is True
    assert s8["shadow_log"] is True
    assert s8["draw_chart"] is True
    assert s8["fib_trade"]["enabled"] is True
    assert s8["fib_trade"]["fib_sl"] is True
    assert s8["fib_trade"]["fib_pyramids"] is True
    assert s8["fib_trade"]["fib_tp"] is True
    assert "stage8_fibonacci=1" in ep["entry_modules"]
    assert "stage8_fibonacci.fib_trade=1" in ep["entry_modules"]

    # Fib Filter & Fib Trade toggle independently while preserving active preset
    r_f_off = client.put("/api/entry-pipeline", json={"id": "stage8_fibonacci", "enabled": False}, headers=hdrs)
    assert r_f_off.status_code == 200
    assert "stage8_fibonacci=0" in r_f_off.json()["entry_modules"]
    assert "stage8_fibonacci.fib_trade=1" in r_f_off.json()["entry_modules"]
    assert r_f_off.json()["active_preset"] == "hybrid_runner"

    r_t_off = client.put("/api/entry-pipeline", json={"id": "stage8_fibonacci.fib_trade", "enabled": False}, headers=hdrs)
    assert r_t_off.status_code == 200
    assert "stage8_fibonacci.fib_trade=0" in r_t_off.json()["entry_modules"]

    # Turn both back ON
    client.put("/api/entry-pipeline", json={"id": "stage8_fibonacci", "enabled": True}, headers=hdrs)
    r_on = client.put("/api/entry-pipeline", json={"id": "stage8_fibonacci.fib_trade", "enabled": True}, headers=hdrs)
    assert r_on.status_code == 200
    assert "stage8_fibonacci=1" in r_on.json()["entry_modules"]
    assert "stage8_fibonacci.fib_trade=1" in r_on.json()["entry_modules"]

    fib_payload = {
        "wave_id": 1797290000, "dir": "BUY", "enabled": True, "draw": True,
        "t_a": 1797288000, "a": 4600.0, "b": 4700.0,
        "r382": 4661.8, "r500": 4650.0, "r618": 4638.2, "r786": 4621.4,
        "e1272": 4727.2, "e1618": 4761.8, "e2000": 4800.0, "e2618": 4861.8,
        "zone": "GOLDEN", "golden_rej": True, "cluster": 2,
    }
    hb = client.post("/heartbeat", json={
        "equity": 5000.0, "balance": 5000.0, "floating_pl": 0.0,
        "symbol": "XAUUSD", "fib_state": "ON GOLDEN ret=50% ext=1.27x *2",
        "fib_levels": fib_payload,
    })
    assert hb.status_code == 200
    assert "stage8_fibonacci=1" in hb.json()["entry_modules"]
    from app.miniapp_actions import live_snapshot
    snap = live_snapshot(client.app, "XAUUSD")
    assert snap["fib_levels"]["zone"] == "GOLDEN"
    assert snap["fib_levels"]["golden_rej"] is True

    # Record baseline (fib_off) & Fib-enabled (fib_on) closed trades and check /api/fib-scorecard
    sample_closes = [
        {"event": "close", "strategy_id": "iziGold15", "direction": "BUY", "symbol": "XAUUSD",
         "lots": 0.03, "price": 4700.0, "profit": 42.5, "reason": "wave retracement",
         "fib_mode": "off", "fib_retrace_pct": 0.35, "fib_ext_pct": 1.40, "fib_confluent": 0},
        {"event": "close", "strategy_id": "iziGold15", "direction": "SELL", "symbol": "XAUUSD",
         "lots": 0.03, "price": 4680.0, "profit": -18.0, "reason": "stop-loss",
         "fib_mode": "off", "fib_retrace_pct": 0.62, "fib_ext_pct": 0.20, "fib_confluent": 0},
        {"event": "close", "strategy_id": "iziGold15", "direction": "BUY", "symbol": "XAUUSD",
         "lots": 0.03, "price": 4750.0, "profit": 55.0, "reason": "Fib 161.8% extension rejection",
         "fib_mode": "on:PCEAS", "fib_retrace_pct": 0.41, "fib_ext_pct": 1.62, "fib_confluent": 1},
        {"event": "close", "strategy_id": "iziGold15", "direction": "BUY", "symbol": "XAUUSD",
         "lots": 0.03, "price": 4760.0, "profit": 35.0, "reason": "Fib Trade [hybrid_runner] TP",
         "fib_mode": "on:PCEAS+T:SPT", "fib_retrace_pct": 0.30, "fib_ext_pct": 1.65, "fib_confluent": 1},
        {"event": "close", "strategy_id": "iziGold15", "direction": "SELL", "symbol": "XAUUSD",
         "lots": 0.03, "price": 4710.0, "profit": 15.0, "reason": "Fib Trade [chop_defense] TP1 @ 127.2%",
         "fib_mode": "trade:SPT", "fib_retrace_pct": 0.55, "fib_ext_pct": 1.27, "fib_confluent": 0},
    ]
    for ev in sample_closes:
        resp = client.post("/trade-event", json=ev)
        assert resp.status_code == 200

    sc = client.get("/api/fib-scorecard").json()
    assert sc["by_mode"]["fib_off"]["trades"] == 2
    assert sc["by_mode"]["fib_off"]["net_pnl"] == pytest.approx(24.5)
    assert sc["by_mode"]["fib_on"]["trades"] == 1
    assert sc["by_mode"]["fib_on"]["net_pnl"] == pytest.approx(55.0)
    assert sc["by_mode"]["fib_full"]["trades"] == 1
    assert sc["by_mode"]["fib_full"]["net_pnl"] == pytest.approx(35.0)
    assert sc["by_mode"]["fib_trade"]["trades"] == 1
    assert sc["by_mode"]["fib_trade"]["net_pnl"] == pytest.approx(15.0)
    assert sc["by_retrace_bucket"]["early_<50"]["trades"] == 3
    assert sc["by_retrace_bucket"]["mid_50_786"]["trades"] == 2


def test_mql5_stage8_fibonacci_wiring():
    ea_src = (ROOT / "mt5" / "Experts" / "iziWave.mq5").read_text(encoding="utf-8")
    fib_mod = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "FibEngineModule.mqh").read_text(encoding="utf-8")
    dec_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")
    exit_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "ExitManager.mqh").read_text(encoding="utf-8")
    pyr_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "PyramidManager.mqh").read_text(encoding="utf-8")
    vis_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "VisualsModule.mqh").read_text(encoding="utf-8")
    sink_src = (ROOT / "mt5" / "Include" / "iziWave" / "UiSink.mqh").read_text(encoding="utf-8")
    shared_js = (ROOT / "service" / "app" / "static" / "chart_shared.js").read_text(encoding="utf-8")
    dash_html = (ROOT / "service" / "app" / "static" / "dashboard.html").read_text(encoding="utf-8")
    mini_html = (ROOT / "service" / "app" / "static" / "miniapp.html").read_text(encoding="utf-8") + "\n" + (ROOT / "service" / "app" / "static" / "miniapp.js").read_text(encoding="utf-8")
    assert "class CFibEngineModule : public IIziModule" in fib_mod
    assert "EVT_FIB_GOLDEN_TOUCH" in fib_mod
    assert "g_bus.Register(&g_fibEngine);" in ea_src
    assert "EvaluateFlipSizing(" in dec_src
    assert "EvaluatePullbackGoldenZone(" in dec_src
    assert "HasGoldenPocketProbeTrigger(" in dec_src
    assert "(h4WallProbe || isFibGoldenProbe || isStretchDeferredWave)" in dec_src
    assert "bool fibGoldenMode =" in dec_src
    assert "maxPullbackBars = fibGoldenMode ? (isBtc ? 36 : 24) : 18" in dec_src
    assert "w.wavePeakTravelAtr >= maxPullbackTravelAtr" in dec_src
    assert "LogPullbackSkip(" in dec_src
    assert "blockedSwSig" not in dec_src
    assert "wGp.vpEnergy != VP_ENERGY_LOW" in dec_src
    assert "bar1AfterPeak" in fib_mod
    assert "ComputeFibShelfStop(" in exit_src
    assert "EvaluateExtensionExit(" in exit_src
    assert "EvaluateFibTradeExit(" in exit_src
    assert "TightenStopsToPrice(" in exit_src
    assert "IsSrWallConfluent(" in exit_src
    assert "AllowPyramidAdd2(" in pyr_src
    assert "EvaluateFibPyramidTrigger(" in pyr_src
    assert "ResolveEntryStop(" in dec_src
    assert "EvaluateFibTradeRegimeEntry(" in dec_src
    assert "DrawChartOverlay(" in vis_src
    assert "SetFibContext(" in sink_src
    assert "g_fibEngine.ClearChartOverlay();" in ea_src
    assert "class IziFibOverlay" in shared_js
    assert 'id="fibCanvas"' in dash_html and 'id="fibBtn"' in dash_html
    assert 'id="fibCanvas"' in mini_html and 'id="btnFib"' in mini_html


def test_fib_engine_daily_ops_hardening_and_tg_command(client):
    """Verify all 5 Fib engine daily-ops upgrades:
    1. Watcher-before-ratchet in wave_rider & hybrid_runner + unified ComputeFibShelfStop
    2. Per-wave locked structural ruler (m_rulerLocked + wave.atrAtStart)
    3. Cached confluence scoring + flicker-free in-place ObjectMove chart rendering
    4. Restart-proof closed-bar backfill (BackfillWaveHistoryFromBars)
    5. F 100% chart ray (MT5 + chart_shared.js), Reports Fib Scorecard, and Telegram /fib
    """
    from types import SimpleNamespace
    from app.main import app
    from app.telegram import handle_command

    stage8 = (ROOT / "mt5" / "Include" / "iziWave" / "EntryPipeline" / "Stage8Fibonacci.mqh").read_text(encoding="utf-8")
    fib_mod = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "FibEngineModule.mqh").read_text(encoding="utf-8")
    exit_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "ExitManager.mqh").read_text(encoding="utf-8")
    shared_js = (ROOT / "service" / "app" / "static" / "chart_shared.js").read_text(encoding="utf-8")
    reports_html = (ROOT / "service" / "app" / "static" / "reports.html").read_text(encoding="utf-8")

    # 1. Active hybrid_runner + parked iziwave_core:
    #    - hybrid_runner: Banker Harvest adds @ 127.2% cluster / 161.8% / +1.75 ATR (+ BE lock)
    #    - parked iziwave_core: Quick-Bank closes ONLY adds (addsProfit > 0) @ Fib >= 100% (+0.65 ATR) or +0.85 ATR
    #    - ExitManager passes AddsProfit(oldestTk) + beLocked and locks BE when targetSl > 0.0 || m_plExitHalfBe
    #    - RegimeManager seeds both hybrid_runner (default) and parked iziwave_core
    exit_fn = stage8.split("int EvaluateFibTradeExit(", 1)[1]
    assert "double addsProfit = 0.0" in exit_fn
    assert "bool beLocked = false" in exit_fn
    assert 'if(activeRegime == "hybrid_runner")' in exit_fn
    assert "Banker Harvest adds @ 161.8%%" in exit_fn
    assert "!bankerDone && openCount > 1 && addsProfit > 0.0" in exit_fn
    assert "f.curExtPct >= 1.00 && totalAdv >= 0.65 * atrVal" in exit_fn
    assert "totalAdv >= 0.85 * atrVal" in exit_fn
    assert "outTargetSl = 0.0;" in exit_fn
    assert "if(UseExtExit161())" in exit_fn
    assert "chop_defense" not in stage8
    assert "AddsProfit(oldestTk)" in exit_src
    assert "bool lockBe = (targetSl > 0.0 || m_plExitHalfBe);" in exit_src
    assert "if(lockBe)\n                  m_trades.LockRunnerAtBreakeven();" in exit_src
    reg_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "RegimeManager.mqh").read_text(encoding="utf-8")
    assert 'm_profileCount <= 1 || (m_ruleExhausted == m_ruleTrend && m_ruleChop == m_ruleTrend)' in reg_src
    assert '"hybrid_runner"' in reg_src and '"iziwave_core"' in reg_src
    assert '"chop_defense"' not in reg_src

    # 2. Per-wave ruler lock
    assert "m_rulerLocked" in fib_mod and "wave.atrAtStart" in fib_mod

    # 3. Confluence cache + flicker-free ObjectMove upsert (no delete-all per tick inside DrawChartOverlay)
    assert "m_confCacheValid" in fib_mod and "m_confTags[7]" in fib_mod
    assert "ObjectMove(0, ln, 0, tLeft, price);" in fib_mod
    draw_block = fib_mod.split("void DrawChartOverlay(", 1)[1].split("void ClearChartOverlay(", 1)[0]
    assert draw_block.count("ObjectsDeleteAll(0, XAU_FIB_OBJ_PREFIX);") == 1  # only when disabling overlay

    # 4. Restart-proof historical bar backfill
    assert "void BackfillWaveHistoryFromBars(" in fib_mod
    assert "BackfillWaveHistoryFromBars(wave, isBuy, atr);" in fib_mod

    # 5. F 100% chart ray + Reports scorecard + Telegram /fib command
    assert 'DrawRay("e1000"' in fib_mod and '"F 100%"' in fib_mod
    assert 'drawLevel(e1000, "F 100%"' in shared_js
    assert 'id="fibScorecard"' in reports_html and "/api/fib-scorecard" in reports_html

    # Seed trade + live heartbeat and verify Telegram /fib (normal & redacted)
    client.post("/trade-event", json={
        "event": "close", "strategy_id": "iziGold15", "direction": "BUY", "symbol": "XAUUSD",
        "lots": 0.03, "price": 4760.0, "profit": 42.5, "reason": "Fib Trade TP",
        "fib_mode": "on:PCEAS+T:SPT", "fib_retrace_pct": 0.35, "fib_ext_pct": 1.62, "fib_confluent": 1,
    })
    import time
    app.state.latest_heartbeats = {
        "XAUUSD": (time.time(), SimpleNamespace(active_regime="iziwave_core", fib_state="ON+T EXT127 ext=1.35x")),
        "BTCUSD": (time.time(), SimpleNamespace(active_regime="iziwave_core", fib_state="ON+T EXT161 ext=1.72x")),
    }
    reply = handle_command("/fib", app, redacted=False)
    assert isinstance(reply, str)
    assert "Fib Engine Status & Scorecard" in reply
    assert "ON+T EXT127" in reply and "ON+T EXT161" in reply
    assert "Fib Full" in reply and "+$42.50" in reply

    redacted_reply = handle_command("fib", app, redacted=True)
    assert isinstance(redacted_reply, str)
    assert "$42.50" not in redacted_reply and "Fib Full" in redacted_reply


def test_market_aware_fib_sl_and_btc_extension_pullback():
    """Verify separate Gold vs BTC Fib SL wick buffers/guardrails and wider BTC extension pullback."""
    stage8 = (ROOT / "mt5" / "Include" / "iziWave" / "EntryPipeline" / "Stage8Fibonacci.mqh").read_text(encoding="utf-8")

    # Symbol detector
    assert "static bool IsBtcSymbol()" in stage8
    assert 'StringFind(sym, "BTC") >= 0' in stage8

    # Market-aware Fib SL guardrails (hybrid_runner & wave_rider)
    assert "bufAtr     = isBtc ? 0.40 : 0.25;" in stage8
    assert "minAtr     = isBtc ? 1.50 : 1.25;" in stage8
    assert "maxAtr     = isBtc ? 2.75 : 2.25;" in stage8
    assert "bufAtr     = isBtc ? 0.35 : 0.20;" in stage8
    assert "minAtr     = isBtc ? 1.25 : 1.00;" in stage8
    assert "maxAtr     = isBtc ? 2.40 : 1.85;" in stage8
    assert 'FibSL[%s/%s/%s]=%.2f (%.2f ATR)' in stage8

    # Confluent vs bare Fib peak-rejection pullback + opposing bar-close confirmation in EvaluateExtensionExit
    assert "bool confluent = (f.ActiveExtensionTargetCluster() >= 2);" in stage8
    assert "? (confluent ? 0.30 : 0.60)" in stage8
    assert ": (confluent ? 0.25 : 0.55);" in stage8
    assert "bool barTouchedTgt = isBuy ? (h1 >= tgtPx - 0.15 * atrVal)" in stage8
    assert "if(barTouchedTgt && opposingClose && closeRetrace >= closeRejAtr * atrVal)" in stage8


def test_fib_next_step_pyramid_ladder_and_breakout_unlock():
    """Verify Option D fast NO-SL Next-Fib-Step pyramid ladder, ADX>=20 gate, <127.2% cap, and entry fixes."""
    stage8 = (ROOT / "mt5" / "Include" / "iziWave" / "EntryPipeline" / "Stage8Fibonacci.mqh").read_text(encoding="utf-8")
    pyr_mgr = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "PyramidManager.mqh").read_text(encoding="utf-8")
    dec_mgr = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")

    assert "double lvl500  = hasBase ? (f.extAnchorC + esgn * 0.500 * f.extBaseRange) : 0.0;" in stage8
    assert "double lvl618  = hasBase ? (f.extAnchorC + esgn * 0.618 * f.extBaseRange) : 0.0;" in stage8
    assert "double minStep1 = 0.25 * atrVal;" in stage8
    assert "double minStep2 = 0.30 * atrVal;" in stage8
    assert "double minRoom  = 0.30 * atrVal;" in stage8
    assert "double pyrCeilExt = isBtc ? 1.618 : 1.272;" in stage8
    assert "if(f.curExtPct >= pyrCeilExt)" in stage8
    assert 'string lbls1[4]  = { "50%", "61.8%", "78.6%", "100%" };' in stage8
    assert 'string lbls2[4]  = { "61.8%", "78.6%", "100%", "127.2%" };' in stage8
    assert "outInternalSl = useInternalSl ? add1EntryPx : 0.0;" in stage8
    assert "bool useInternalSl = false" in stage8

    assert "double boostFibFloor = isBtcBoost ? 1.618 : 1.272;" in pyr_mgr
    assert "m_fibEngine.State().curExtPct >= boostFibFloor" in pyr_mgr
    assert "m_risk.GetCurrentAdx()" in pyr_mgr and "adxNow < 20.0" in pyr_mgr
    assert "if(add1Fired && waveExhausted)" in pyr_mgr
    assert "if(m_plUseInternalSl)" in pyr_mgr and "m_vpEnergyLevel <= 0" in pyr_mgr
    assert "LogPyrSkip(" in pyr_mgr
    assert 'LogPyrSkip("dead chop (legacy)"' in pyr_mgr
    assert "bool halfPyr = (!fibPyrMode && m_vpEnergyLevel == 1);" in pyr_mgr
    assert "if(m_pipeline != NULL && m_pipeline.m_stage8.UseFibPyramids()) return false;" in pyr_mgr

    trade_mgr = (ROOT / "mt5" / "Include" / "iziWave" / "TradeManager.mqh").read_text(encoding="utf-8")
    be_fn = trade_mgr.split("void LockRunnerAtBreakeven()", 1)[1].split("GlobalVariableSet(BreakevenLockedKey(), 1.0);", 1)[0]
    assert "double openPx = PositionGetDouble(POSITION_PRICE_OPEN);" in be_fn
    assert "m_lastEntryPrice" not in be_fn
    assert "LastEntryPriceKey()" not in be_fn

    assert "double waitMaxFibExt = isBtcWait ? 1.618 : 1.50;" in dec_mgr
    assert "double waitMaxTravelAtr = isBtcWait ? 6.00 : 4.50;" in dec_mgr
    assert "fc.curExtPct >= waitMaxFibExt || w.waveTotalTravelAtr >= waitMaxTravelAtr" in dec_mgr
    assert "double goldHardDeferAtr = MathMax(m_maxInceptionStretchAtr, 4.50);" in dec_mgr
    assert "if(extPct >= 1.272 || w.waveTotalTravelAtr >= goldHardDeferAtr)" in dec_mgr
    assert "else if(extPct >= 1.00 || w.waveTotalTravelAtr >= m_maxInceptionStretchAtr)" in dec_mgr
    assert "if(forceLockPyr)" in dec_mgr


def test_ema50_4bar_continuous_wave_gate():
    """Verify Version C (EMA50 Gate + 4-Bar Safety Cap + Continuous Wave) across MQL5 & Python."""
    ht_src = (ROOT / "mt5" / "Include" / "iziWave" / "Strategies" / "HalfTrendEma.mqh").read_text(encoding="utf-8")
    strat_src = (ROOT / "mt5" / "Include" / "iziWave" / "Strategy.mqh").read_text(encoding="utf-8")
    wave_src = (ROOT / "mt5" / "Include" / "iziWave" / "Core" / "WaveInfoModule.mqh").read_text(encoding="utf-8")
    pyr_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "PyramidManager.mqh").read_text(encoding="utf-8")
    dec_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")
    ea_src = (ROOT / "mt5" / "Experts" / "iziWave.mq5").read_text(encoding="utf-8")
    ov_src = (ROOT / "service" / "app" / "overlays.py").read_text(encoding="utf-8")

    assert "m_emaGateEnabled(false), m_emaGateMaxBars(4)" in ht_src
    assert "void           SetEmaGate(bool enabled, int maxBars = 4)" in ht_src
    assert "StepHalfTrendBar(" in ht_src and "pendBars > m_emaGateMaxBars && !pendTouchedEma" in ht_src
    assert "effTrend != prevEffTrend" in ht_src
    assert "MathMax(effHt, lowPrice)" in ht_src and "MathMin(effHt, highPrice)" in ht_src
    assert "ComputeDirectEmaSeries(" in ht_src and "if(s > 100) continue;" in ht_src
    assert "openPx > emaVal && close > emaVal" in ht_src and "lPendTouched" in wave_src
    assert 'DrawSeg("xau_ht_raw_"' not in ht_src and 'ObjectsDeleteAll(0, "xau_ht_raw_");' in ht_src and "ShowEma34" not in ea_src
    assert "PendingCounterFlip()" in strat_src and "ConsumeFakeFlipRecovery(" in strat_src
    assert "IndicatorRelease(lEmaH)" in wave_src and "lPendBars > 4" in wave_src
    assert "m_htEmaGateEnabled(false)" in wave_src
    assert "bool pendingCounterFlip = false" in pyr_src
    assert "TryFakeFlipRecoveryEntry(" in dec_src
    assert "pending counter-flip probe" in ea_src and "CloseAddsOnly(" in ea_src
    assert "HT_EMA_GATE_ENABLED = False" in ov_src
    assert ov_src.count("ema_gate_period=(ema_len if HT_EMA_GATE_ENABLED else 0)") == 3
    prev_src = (ROOT / "service" / "app" / "preview.py").read_text(encoding="utf-8")
    assert "ema_gate_period=(ema_len if HT_EMA_GATE_ENABLED else 0)" in prev_src


def test_runner_momentum_booster_ema21_adx22():
    """Verify Runner Momentum Booster (+0.03, EMA 21 + Rising ADX >= 22) wiring across MQL5."""
    risk_src = (ROOT / "mt5" / "Include" / "iziWave" / "RiskManager.mqh").read_text(encoding="utf-8")
    tm_src = (ROOT / "mt5" / "Include" / "iziWave" / "TradeManager.mqh").read_text(encoding="utf-8")
    exit_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "ExitManager.mqh").read_text(encoding="utf-8")
    pyr_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "PyramidManager.mqh").read_text(encoding="utf-8")
    ea_src = (ROOT / "mt5" / "Experts" / "iziWave.mq5").read_text(encoding="utf-8")

    assert "ENUM_TIMEFRAMES Timeframe() const" in risk_src
    assert "bool GetAdxPair(double &adx1, double &adx2)" in risk_src

    assert "string BoosterTicketKey()" in tm_src
    assert "string BoosterTicketKeyPub()" in tm_src
    assert "double ComputeBoosterVolume()" in tm_src
    assert "GlobalVariableGet(BoosterTicketKey()) <= 0.5" in tm_src
    assert tm_src.count("GlobalVariableSet(BoosterTicketKey(), 0);") >= 3

    assert "(GlobalVariableGet(m_trades.BoosterTicketKeyPub()) > 0.5)" in exit_src

    assert "void EvaluateRunnerBooster(" in pyr_src
    assert "if(!beFlag && !slAtBe)" in pyr_src and 'LogBoostSkip("waiting BE lock", "wait_be")' in pyr_src
    assert "if(totalAdv < 0.75 * atrVal)" in pyr_src and '"low_adv"' in pyr_src
    assert "m_waveInfo.IsPriorChopProbe() || m_waveInfo.Category() == WAVE_CAT_CHOP" in pyr_src
    assert "refPx - 1.00 * atrVal" in pyr_src and "ema21Val - 0.35 * atrVal" in pyr_src
    assert "adx1 < 22.0 || adx2 <= 0.0 || adx1 <= adx2" in pyr_src
    assert "GlobalVariableSet(m_trades.BankerHarvestedKeyPub(), 1.0);" in pyr_src
    assert "POSITION_COMMISSION" not in pyr_src

    assert "Fixed BE Brake (+%.2f ATR >= 0.85)" in exit_src
    assert "if(!bankerDone && !beLocked)" in (ROOT / "mt5" / "Include" / "iziWave" / "EntryPipeline" / "Stage8Fibonacci.mqh").read_text(encoding="utf-8")

    assert "EvaluateBarCloseRunnerBooster(" in ea_src
    assert ea_src.count("EvaluateBarCloseRunnerBooster(") >= 3
    assert "GlobalVariableSet(g_trades.BoosterTicketKeyPub(), 0.0);" in ea_src


def test_mt5_cpu_and_gdi_throttles():
    """Verify Wine/VPS CPU optimizations across MQL5 & template."""
    ht_src = (ROOT / "mt5" / "Include" / "iziWave" / "Strategies" / "HalfTrendEma.mqh").read_text(encoding="utf-8")
    vis_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "VisualsModule.mqh").read_text(encoding="utf-8")
    tb_src = (ROOT / "mt5" / "Include" / "iziWave" / "TradeBoxes.mqh").read_text(encoding="utf-8")
    ep_src = (ROOT / "mt5" / "Include" / "iziWave" / "EntryPipeline" / "EntryPipeline.mqh").read_text(encoding="utf-8")
    cw_src = (ROOT / "mt5" / "Include" / "iziWave" / "ChartWorkspace.mqh").read_text(encoding="utf-8")
    ea_src = (ROOT / "mt5" / "Experts" / "iziWave.mq5").read_text(encoding="utf-8")
    tpl_txt = (ROOT / "mt5" / "Templates" / "iziWave.tpl").read_bytes().decode("utf-16")

    assert "t2 - 100 * PeriodSeconds(m_tf)" in ht_src
    ensure_block = ht_src.split("virtual void EnsurePainted()")[1].split("virtual void EnablePaint")[0]
    assert "PurgeCorruptLines();" not in ensure_block
    assert "(nowMs - m_lastVisualMs) < 3000" in vis_src
    assert "m_lastBadgeKey" in tb_src and "bKey != m_lastBadgeKey" in tb_src
    assert "bool ApplyOverridesCsv(string csv)" in ep_src
    assert "CHART_SHOW_TRADE_HISTORY" in cw_src and "CHART_SHOW_TRADE_HISTORY" in ea_src
    assert "(tickMs - g_lastManageMs) >= 1000" in ea_src
    assert "(tickMs - g_lastContEntryMs) >= 2000" in ea_src
    assert "g_lastEnsurePaintTime >= 120" in ea_src
    assert "s_pipelineSyncedOnce" in ea_src and "SyncPipelineToComponents(false);" in ea_src
    assert "tradehistory=0" in tpl_txt


def test_refusal_dedup_normalizes_numbers_and_stops_pullback_spam(client):
    """Fluctuating %/ATR numbers in refusal reasons must only alert Telegram once per wave."""
    dec_src = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")
    assert "NormalizeRefusalCategory(" in dec_src
    assert 'RecordReentryRefusal(active.TrendDirection(), "reentry_pullback"' not in dec_src

    sent = []
    class _FakeTg:
        def send_message(self, msg):
            sent.append(msg)
        def send_message_to(self, cid, msg):
            pass

    client.app.state.telegram = _FakeTg()
    client.app.state._refusal_dedup_seen = {}
    candles = [{"t": 1798241400 + i * 900, "o": 49880.0, "h": 49900.0, "l": 49870.0, "c": 49892.55, "v": 100} for i in range(60)]
    for pct in ("4.3%", "5.0%", "4.7%", "3.3%", "5.8%"):
        r = client.post("/analyze", json={
            "symbol": "BTCUSD",
            "strategy_id": "iziBit15",
            "timeframe": "M15",
            "signal": "BUY",
            "entry_kind": "reentry_pullback",
            "wave_id": 1798241400,
            "refusal_reason": f"Fib shallow pullback {pct} < 25.0% (waiting 25%+)",
            "candles": candles,
        })
        assert r.status_code == 200
    assert len(sent) == 1
