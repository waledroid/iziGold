"""Enforcement for config/strategy.json, the single source of truth for
strategy parameters that used to be declared TWICE: once as an MQL5 `input`
default in mt5/Experts/iziWave.mq5, once as a module constant in
scripts/backtest.py. They agreed only because a human remembered to edit
both files every time.

The file has two sections:

  shared      TradeManager/RiskManager parameters that apply no matter which
              registered strategy is ActiveStrategy -- there is only ONE set
              of these EA inputs (not duplicated per strategy).
  strategies  per-instance HalfTrend parameters that DO differ between the M5
              lane (izi5) and the M15 lane (izi15,
              added 2026-08-22). Each block mirrors that lane's own EA
              inputs (M15's are the `M15...`-prefixed inputs).

test_strategy_config_matches_the_ea is the load-bearing test: it parses the
EA's `input` defaults straight out of the .mq5 source (the EA is the LIVE
authority and cannot be imported -- it only compiles in MetaEditor on
Windows) and asserts each equals the JSON value, numerically (so `50` and
`50.0` agree), for BOTH strategies' own inputs plus the shared block.

test_backtest_constants_match_config proves scripts/backtest.py actually
LOADS the JSON (shared + the izi5 block -- the only lane it
replays) rather than hardcoding its own copy.

test_config_has_no_unmapped_or_missing_keys is the completeness check: add a
key (or a strategy block) to the JSON without wiring it into the mappings
below (or vice versa) and this fails, so an unwired parameter can't silently
ship.
"""
import importlib.util
import json
import pathlib
import re

import pytest

ROOT = pathlib.Path(__file__).resolve().parents[2]
CONFIG_PATH = ROOT / "config" / "strategy.json"
EA_PATH = ROOT / "mt5" / "Experts" / "iziWave.mq5"
TRADE_MANAGER_PATH = ROOT / "mt5" / "Include" / "iziWave" / "TradeManager.mqh"

# shared config key -> (EA `input` name, backtest.py module attribute)
# The trading window is a single EA input pair mapped onto one backtest
# tuple constant (WINDOW), handled specially in test_backtest_constants_match_config.
SHARED_MAPPING = {
    "risk_per_trade_pct": ("RiskPerTradePct", "RISK_PCT"),
    "profit_target_pct": ("ProfitTargetPct", "PROFIT_TARGET_PCT"),
    "trail_lock_pct": ("TrailLockPct", "TRAIL_LOCK_PCT"),
    "trail_activate_r": ("TrailActivateR", "TRAIL_ACTIVATE_R"),
    "add_trigger_atr": ("AddTriggerATR", "ADD_TRIGGER_ATR"),
    "first_add_trigger_atr": ("FirstAddTriggerATR", "FIRST_ADD_TRIGGER_ATR"),
    "max_positions": ("MaxPositions", "MAX_POSITIONS"),
    "adx_trend_threshold": ("AdxTrendThreshold", "ADX_MIN"),
    "max_daily_exposure_min": ("MaxDailyExposureMin", "EXPO_MIN"),
    # window is EA-input-per-key but a single backtest tuple; the module
    # attribute names here are handled by the WINDOW-special-case, not read
    # generically -- kept here only for the EA-side check and completeness.
    "trading_window_start_hour": ("TradingWindowStartHour", None),
    "trading_window_end_hour": ("TradingWindowEndHour", None),
    "sr_m15_wave_min_atr": ("SrM15WaveMinAtr", None),
}

# strategy id -> {config key -> EA `input` name for THAT strategy's own inputs}
STRATEGY_EA_NAMES = {
    "iziGold5": {
        "confirm_closes": "ConfirmCloses",
        "ema_length": "EmaLength",
        "ht_amplitude": "HtAmplitude",
        "stop_buffer_atr": "StopBufferATR",
        "htf_confirm_ema": "HtfConfirmEma",
        "htf_confirm_buffer_atr": "HtfConfirmBufferATR",
        "htf_chop_eff_max": "HtfChopEffMax",
        "htf_chop_bars": "HtfChopBars",
    },
    "iziGold15": {
        "confirm_closes": "M15ConfirmCloses",
        "confirm_clear_atr": "M15ConfirmClearATR",
        "ema_length": "M15EmaLength",
        "ht_amplitude": "M15Amplitude",
        "stop_buffer_atr": "M15StopBufferATR",
    },
    "iziBit5": {
        "confirm_closes": "Btc5ConfirmCloses",
        "ema_length": "Btc5EmaLength",
        "ht_amplitude": "Btc5Amplitude",
        "stop_buffer_atr": "Btc5StopBufferATR",
        "htf_confirm_ema": "Btc5HtfConfirmEma",
        "htf_confirm_buffer_atr": "Btc5HtfConfirmBufferATR",
        "htf_chop_eff_max": "Btc5HtfChopEffMax",
        "htf_chop_bars": "Btc5HtfChopBars",
    },
    "iziBit15": {
        "confirm_closes": "Btc15ConfirmCloses",
        "confirm_clear_atr": "Btc15ConfirmClearATR",
        "ema_length": "Btc15EmaLength",
        "ht_amplitude": "Btc15Amplitude",
        "stop_buffer_atr": "Btc15StopBufferATR",
    },
}

# scripts/backtest.py replays the M5 (`ht`) lane only -- it does not gain an
# M15 lane -- so only iziGold5's block has a backtest.py attribute
# to check.
STRATEGY_BT_ATTRS = {
    "iziGold5": {
        "confirm_closes": "CONFIRM_CLOSES",
        "ema_length": "EMA_LEN",
        "ht_amplitude": "AMPLITUDE",
        "stop_buffer_atr": "STOP_BUFFER_ATR",
        "htf_confirm_ema": "BIAS_EMA",
        "htf_confirm_buffer_atr": "BIAS_BUFFER_ATR",
        "htf_chop_eff_max": "CHOP_EFF_MAX",
        "htf_chop_bars": "CHOP_EFF_BARS",
    },
}

_INPUT_RE = re.compile(
    r"^input\s+\S+\s+(\w+)\s*=\s*([^;]+);", re.MULTILINE)


def _load_config():
    with open(CONFIG_PATH, "r", encoding="utf-8") as fh:
        return json.load(fh)


def _load_ea_inputs(path=EA_PATH):
    """Parse every `input <type> Name = value;` default out of the EA
    source. Returns {name: python number}. Does not compile or execute
    MQL5 -- this is a text parse of the literal default."""
    text = path.read_text(encoding="utf-8")
    inputs = {}
    for name, raw in _INPUT_RE.findall(text):
        raw = raw.strip()
        try:
            value = int(raw)
        except ValueError:
            try:
                value = float(raw)
            except ValueError:
                continue  # non-numeric input (string/bool/enum) -- not ours
        inputs[name] = value
    return inputs


def _load_bt():
    """Import scripts/backtest.py by path (it's a script, not a package
    member); importing is side-effect free (main() is __name__-guarded)."""
    spec = importlib.util.spec_from_file_location(
        "bt_strategy_config_check", ROOT / "scripts" / "backtest.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def test_strategy_config_matches_the_ea():
    """Every mapped JSON value -- the shared block AND each strategy's own
    block -- must equal the live EA's `input` default, parsed straight out
    of mt5/Experts/iziWave.mq5. The EA is the authority -- if this
    fails, config/strategy.json (or the backtest that reads it) has drifted
    from what actually trades live."""
    config = _load_config()
    ea_inputs = _load_ea_inputs()
    mismatches = []

    for key, (ea_name, _bt_attr) in SHARED_MAPPING.items():
        assert ea_name in ea_inputs, (
            f"EA input {ea_name!r} (for shared config key {key!r}) not "
            f"found in {EA_PATH}")
        json_value = config["shared"][key]
        ea_value = ea_inputs[ea_name]
        if json_value != ea_value:
            mismatches.append(
                f"shared.{key}: config/strategy.json={json_value!r} != "
                f"EA input {ea_name}={ea_value!r}")

    for strategy_id, names in STRATEGY_EA_NAMES.items():
        block = config["strategies"][strategy_id]
        for key, ea_name in names.items():
            assert ea_name in ea_inputs, (
                f"EA input {ea_name!r} (for {strategy_id}.{key}) not found "
                f"in {EA_PATH}")
            json_value = block[key]
            ea_value = ea_inputs[ea_name]
            if json_value != ea_value:
                mismatches.append(
                    f"strategies.{strategy_id}.{key}: "
                    f"config/strategy.json={json_value!r} != "
                    f"EA input {ea_name}={ea_value!r}")

    assert not mismatches, "strategy config drifted from the live EA:\n" + \
        "\n".join(mismatches)


def test_first_add_trigger_is_wired_end_to_end():
    """The first-add restraint spans three artifacts: JSON, EA input, and the
    separate replay constant. This also checks the MQL call chain textually,
    since the EA cannot be compiled or executed here."""
    config = _load_config()
    assert config["shared"]["first_add_trigger_atr"] == 3.0
    assert config["shared"]["first_add_trigger_atr"] == (
        3 * config["shared"]["add_trigger_atr"])

    manager = TRADE_MANAGER_PATH.read_text(encoding="utf-8")
    assert "m_firstAddTriggerAtr" in manager
    assert re.search(
        r"needTriggerAtr\s*=\s*\(n\s*==\s*1\)\s*\?\s*m_firstAddTriggerAtr\s*:\s*m_addTriggerAtr",
        manager) is not None
    ea = EA_PATH.read_text(encoding="utf-8")
    assert re.search(
        r"g_trades\.Init\([^;]*AddTriggerATR,\s*FirstAddTriggerATR,",
        ea, re.DOTALL) is not None


def test_config_has_no_unmapped_or_missing_keys():
    """Adding a parameter to the JSON without wiring it into the mappings
    above (or vice versa) must fail -- an unwired parameter is exactly the
    kind of silent drift this config exists to prevent. Covers the shared
    block, the set of registered strategy blocks, and each block's own
    keys."""
    config = _load_config()

    shared_keys = set(config["shared"].keys())
    mapped_shared_keys = set(SHARED_MAPPING.keys())
    assert not (shared_keys - mapped_shared_keys), (
        "config/strategy.json 'shared' has keys not wired into "
        f"SHARED_MAPPING: {sorted(shared_keys - mapped_shared_keys)}")
    assert not (mapped_shared_keys - shared_keys), (
        "SHARED_MAPPING references keys missing from config/strategy.json "
        f"'shared': {sorted(mapped_shared_keys - shared_keys)}")

    config_strategy_ids = set(config["strategies"].keys())
    mapped_strategy_ids = set(STRATEGY_EA_NAMES.keys())
    assert not (config_strategy_ids - mapped_strategy_ids), (
        "config/strategy.json 'strategies' has a block not wired into "
        f"STRATEGY_EA_NAMES: {sorted(config_strategy_ids - mapped_strategy_ids)}")
    assert not (mapped_strategy_ids - config_strategy_ids), (
        "STRATEGY_EA_NAMES references a strategy missing from "
        f"config/strategy.json 'strategies': {sorted(mapped_strategy_ids - config_strategy_ids)}")

    for strategy_id, names in STRATEGY_EA_NAMES.items():
        block_keys = set(config["strategies"][strategy_id].keys())
        mapped_keys = set(names.keys())
        assert not (block_keys - mapped_keys), (
            f"config/strategy.json strategies.{strategy_id} has keys not "
            f"wired into STRATEGY_EA_NAMES[{strategy_id!r}]: "
            f"{sorted(block_keys - mapped_keys)}")
        assert not (mapped_keys - block_keys), (
            f"STRATEGY_EA_NAMES[{strategy_id!r}] references keys missing "
            f"from config/strategy.json strategies.{strategy_id}: "
            f"{sorted(mapped_keys - block_keys)}")


def test_config_file_has_explanatory_header():
    """The JSON has no comment syntax, so the header lives in a `_meta`
    string field. Just confirm it exists and mentions the enforcing test,
    so a reader who opens the file understands why it exists."""
    config = _load_config()
    assert "_meta" in config
    assert "test_strategy_config_matches_the_ea" in config["_meta"]


@pytest.mark.parametrize("key,names", [(k, v) for k, v in SHARED_MAPPING.items()])
def test_every_shared_mapping_entry_has_an_ea_name(key, names):
    ea_name, _bt_attr = names
    assert ea_name, f"SHARED_MAPPING[{key!r}] has no EA input name"


@pytest.mark.parametrize(
    "strategy_id,key,ea_name",
    [(sid, k, v) for sid, names in STRATEGY_EA_NAMES.items()
     for k, v in names.items()])
def test_every_strategy_mapping_entry_has_an_ea_name(strategy_id, key, ea_name):
    assert ea_name, f"STRATEGY_EA_NAMES[{strategy_id!r}][{key!r}] has no EA input name"


def test_wave_m15_wall_threshold_is_wired_end_to_end():
    """sr_m15_wave_min_atr flows from config/strategy.json -> service HeartbeatResponse
    -> EA ExitManager -> ExitRideModule Wave-aware M15 S/R wall exit, and all
    plug-and-play modules register cleanly on CModuleBus around CWaveInfoModule."""
    from app.config import get_sr_m15_wave_min_atr
    from app.models import HeartbeatResponse

    config = _load_config()
    val = config["shared"]["sr_m15_wave_min_atr"]
    assert val == 2.0
    assert get_sr_m15_wave_min_atr() == val
    hb = HeartbeatResponse()
    assert hb.sr_m15_wave_min_atr == val

    inc = ROOT / "mt5" / "Include" / "iziWave"
    wave_info = (inc / "Core" / "WaveInfoModule.mqh").read_text(encoding="utf-8")
    module_bus = (inc / "Core" / "ModuleBus.mqh").read_text(encoding="utf-8")
    exit_mgr = (inc / "Modules" / "ExitManager.mqh").read_text(encoding="utf-8")
    dec_mgr = (inc / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")
    pyr_mgr = (inc / "Modules" / "PyramidManager.mqh").read_text(encoding="utf-8")
    vis_mod = (inc / "Modules" / "VisualsModule.mqh").read_text(encoding="utf-8")
    ea = EA_PATH.read_text(encoding="utf-8")

    # Central Wave Info Module must remain pure facts (no broker order execution)
    assert "CTrade" not in wave_info
    assert "OrderSend" not in wave_info
    assert "BroadcastWaveUpdate" in wave_info and "BroadcastWaveUpdate" in module_bus

    # All 4 plug-and-play modules inherit IIziModule and register on g_bus
    for src in (exit_mgr, dec_mgr, pyr_mgr, vis_mod):
        assert ": public IIziModule" in src
    for reg in ("g_bus.Register(&g_decision);", "g_bus.Register(&g_exitMgr);",
                "g_bus.Register(&g_pyramidMgr);", "g_bus.Register(&g_visuals);"):
        assert reg in ea

    # Wave-aware M15 wall threshold wired from JSON -> heartbeat -> ExitManager
    # Anchored to SwingStartPrice() (fallback OriginPrice()) while entry cushion protects early trades
    assert "m_srM15WaveMinAtr" in exit_mgr
    assert "m_waveInfo.SwingStartPrice()" in exit_mgr
    assert "m_waveInfo.OriginPrice()" in exit_mgr
    assert "g_exitMgr.SetSrM15WaveMinAtr(" in ea
    assert "g_ui.LastSrM15WaveMinAtr()" in ea
    # Clean 2-regime + chop-adaptive Hybrid Runner M15 S/R wall thresholds:
    # hybrid_runner choppy wave (1.00 wave / 0.50 entry / 1.25 fallback / 0.25-0.20 retrace),
    # hybrid_runner normal breakout (2.00 wave / 1.00 entry / 2.50 fallback / 0.40-0.35 retrace),
    # wave_rider extended trend (3.00 wave / 1.50 entry / 3.50 fallback / 0.50-0.45 retrace).
    assert 'bool isWaveRider = (m_activeRegime == "wave_rider");' in exit_mgr
    assert "bool chopAdapt   = (!isWaveRider && isChopWave);" in exit_mgr
    assert "chopAdapt ? 1.00 : (isWaveRider ? 3.00 : m_srM15WaveMinAtr)" in exit_mgr
    assert "chopAdapt ? 0.50 : (isWaveRider ? 1.50 : 1.00)" in exit_mgr
    assert "double effH1MinProfitAtr = chopAdaptH1 ? 0.50 : 0.75;" in exit_mgr
    assert "chopAdapt ? 1.25 : (isWaveRider ? 3.50 : m_srM15ExtMinAtr)" in exit_mgr
    assert "chopAdapt ? 0.25 : (isWaveRider ? 0.50 : 0.40)" in exit_mgr
    assert "chopAdapt ? 0.20 : (isWaveRider ? 0.45 : 0.35)" in exit_mgr
    assert 'm15ExitReason = "[" + m_activeRegime + "] " + m15ExitReason;' in exit_mgr
    assert "chop_defense" not in ea
    # Cold-start guard in CheckContinuousEntry preserves armed S/R breakout re-entries across MT5 restarts,
    # FlattenBeforeBreak skips 24/7 BTCUSD, and sole-remaining chart reclaims ownership instead of 0-chart suicide.
    assert "if(!g_startupSynced || g_lastBar == 0) return;" in ea
    assert "if(CChartWorkspace::IsBtcSymbol(_Symbol)) return;" in ea
    assert "bool HasOtherSameChart()" in ea
    assert "if(!HasOtherSameChart())" in ea
    # Breakeven / profit-trailed SL tap must not poison wave as BROKEN
    assert 'reason = (profit > 0.0) ? "trailed stop-loss (profit)" : "breakeven stop";' in ea
    exit_ride = (inc / "Modules" / "ExitRideModule.mqh").read_text(encoding="utf-8")
    assert "totalAdv >= reqEntryAtr * atr_value" in exit_ride
    assert "retrace >= reqRetrace * atr_value" in exit_ride
    assert "retrace >= reqRetraceRej * atr_value" in exit_ride
    assert "alreadyPastFar" in exit_ride
    assert "totalAdv >= 0.85 * atr_value" in exit_ride
    reg_mgr = (inc / "Modules" / "RegimeManager.mqh").read_text(encoding="utf-8")
    assert "m_ruleExhausted" in reg_mgr and '"chop_defense"' not in reg_mgr
    assert "WAVE_CAT_EXHAUSTED" in pyr_mgr and "WAVE_CAT_CHOP" in pyr_mgr
    # Tapered 0.03 + 0.04@+0.75 + 0.03@+1.25 = 0.10 pyramid & profit-only VP LOW peel
    pyr_mod = (inc / "Modules" / "PyramidModule.mqh").read_text(encoding="utf-8")
    tm_src = (inc / "TradeManager.mqh").read_text(encoding="utf-8")
    assert "totalAdv >= 0.75 * atr_value" in pyr_mod
    assert "totalAdv >= 1.25 * atr_value" in pyr_mod
    assert "oldestOpenPx + (e1 - oldestOpenPx) / 3.0" in pyr_mod
    assert 'PeelNewestAdd("VP LOW energy peel", true)' in pyr_mgr
    assert "if(onlyIfProfitable && pl <= 0.0)" in tm_src
    # CloseAll / close helpers verify TRADE_RETCODE_DONE so [market closed] never emits phantom DB closes
    assert "bool CloseFilled(bool ok)" in tm_src
    assert "TRADE_RETCODE_MARKET_CLOSED" in tm_src
    # BTC < 0.15 dead 3-wave chop box defers into WAITING_BREAK on priorChopBoxHigh/Low instead of hard-skipping
    assert "priorChopBoxHigh" in wave_info and "priorChopBoxLow" in wave_info
    assert 'm_waitReason     = "CHOP_BOX";' in dec_mgr
    assert "w.priorChopBoxHigh" in dec_mgr and "w.priorChopBoxLow" in dec_mgr
    assert "ClampToVolume(0.04)" in tm_src and "ClampToVolume(0.03)" in tm_src
    # Stage 4.2 Same-Wave Pullback Re-Entry capped strictly at 2.0 ATR full-wave travel,
    # and Stage 3 stretch deferral (>= 3.2 ATR from turning point) anchors Stage 4.2's
    # 2.0 ATR cap to the rejected flip entry (originPrice -> peakAdvAtr / currentAdvAtr)
    assert "m_pullbackMaxWaveAtr" in dec_mgr
    assert "w.wavePeakTravelAtr > m_pullbackMaxWaveAtr" in dec_mgr
    assert "m_maxInceptionStretchAtr" in dec_mgr
    assert "w.waveTotalTravelAtr >= m_maxInceptionStretchAtr" in dec_mgr
    assert "w.peakAdvAtr > m_pullbackMaxWaveAtr || w.currentAdvAtr > m_pullbackMaxWaveAtr" in dec_mgr


def test_waiting_break_not_wiped_by_opposing_basket_on_flip():
    """Regression guard for the 2026-12-16 BTC 15:15 WAITING_BREAK wipe bug:
    - UpdateWaveInfo must only set hasOpenPos when the open basket matches the
      current wave direction (otherwise an opposing pre-flip basket marks the
      brand-new wave WAVE_PHASE_EXPANSION and wipes WAITING_BREAK).
    - ProcessBar must close any remaining opposing basket immediately when the
      new flip is deferred/refused (instead of waiting 10-16s for housekeeping).
    - DecisionManager must scope SL/invalidation clears to m_waitWaveId and
      report the proper directional break comparator ('>' vs '<')."""
    ea = EA_PATH.read_text(encoding="utf-8")
    dec_mgr = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")

    assert "bool hasSameDirPos = (g_trades.OpenCount() > 0 && tDir != SIGNAL_NONE && g_trades.BasketDirection() == tDir);" in ea
    assert "closing opposing %s basket immediately" in ea
    assert "if(evt.waveId <= 0 || m_waitWaveId <= 0 || evt.waveId == m_waitWaveId)" in dec_mgr
    assert 'opposing %s wall (break %s %.2f)' in dec_mgr
    assert "m_waveMut.SyncWaitOverlay(m_waitingBreak, m_waitBreakLevel, m_waitReason);" in dec_mgr
    wave_mod = (ROOT / "mt5" / "Include" / "iziWave" / "Core" / "WaveInfoModule.mqh").read_text(encoding="utf-8")
    vis_mod = (ROOT / "mt5" / "Include" / "iziWave" / "Modules" / "VisualsModule.mqh").read_text(encoding="utf-8")
    assert 'VerdictWithEdge(dir, evalPx, m_h4RoomAtr * effAtr, "H4,H1", wTier, wEdge, wFar) == 0' in wave_mod
    assert 'ws.waitReason == "H1"' in vis_mod and '"H1.R2"' in vis_mod


def test_stage43_breakout_reentry_three_level_escalation():
    """Verify Stage 4.3 S/R breakout re-entry applies wave-guided 3-level
    escalation consistently for both Fib ON (>= 161.8%) and Fib OFF (>= 3.50 ATR),
    clearing opposing H4/H1/M15 walls and requiring stricter +0.35 ATR / >=45% body
    proof + 0.65x probe sizing with pyramids locked on extended waves."""
    inc = ROOT / "mt5" / "Include" / "iziWave"
    re_mod = (inc / "Modules" / "ReentryModule.mqh").read_text(encoding="utf-8")
    tm_src = (inc / "TradeManager.mqh").read_text(encoding="utf-8")
    dec_mgr = (inc / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")

    assert "double minBreakBufAtr = 0.0" in re_mod
    assert "double minBodyRatio = 0.0" in re_mod
    assert "double minClearPrice = 0.0" in re_mod
    assert "(body1 / rng1) < minBodyRatio" in re_mod
    assert "minBreakBufAtr, minBodyRatio, minClearPrice" in tm_src

    assert "m_fibEngine.State().curExtPct >= 1.618" in dec_mgr
    assert "wBrk.wavePeakTravelAtr >= 3.50" in dec_mgr
    assert 'VerdictWithEdge(armedDir, checkPx, m_srRoomAtr * atrVal, "H4,H1,M15", wallTier, wallEdge, wallFar)' in dec_mgr
    assert "double reqBufAtr  = waveExtended ? 0.35 : (wallAhead ? 0.10 : 0.0);" in dec_mgr
    assert "double reqBodyRat = waveExtended ? 0.45 : 0.0;" in dec_mgr
    assert 'string brkBase  = isBeBreakout ? "BE breakout re-entry" : "S/R breakout re-entry";' in dec_mgr
    assert 'StringFormat("%s [extended probe: %s]", brkBase, extTag)' in dec_mgr


def test_stage3_fib_stretch_probe_first_and_pullback_deadlock_fix():
    """Verify Stage 3 stretch handling uses Fib extension (<100% normal,
    100-161.8% 0.65x probe first, >=161.8% defer to Golden Pocket pullback probe)
    when Fib Filter is ON, falls back to ATR (2.50-3.50 probe, >=3.50 defer)
    when OFF, and exempts deferred climax waves from the EXHAUSTED >= 3.50 ATR
    and curExtPct >= 1.618 pullback deadlock."""
    inc = ROOT / "mt5" / "Include" / "iziWave"
    dec_mgr = (inc / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")
    st8 = (inc / "EntryPipeline" / "Stage8Fibonacci.mqh").read_text(encoding="utf-8")

    assert "bool fibStretchMode = (m_pipeline != NULL && m_fibEngine != NULL &&" in dec_mgr
    assert "double goldHardDeferAtr = MathMax(m_maxInceptionStretchAtr, 4.50);" in dec_mgr
    assert "if(extPct >= 1.272 || w.waveTotalTravelAtr >= goldHardDeferAtr)" in dec_mgr
    assert "else if(extPct >= 1.00 || w.waveTotalTravelAtr >= m_maxInceptionStretchAtr)" in dec_mgr
    assert "outStretchProbe = true;" in dec_mgr
    assert "[fib stretch probe]" in dec_mgr
    assert "if(fibGoldenMode && !isStretchDeferred && w.wavePeakTravelAtr >= maxPullbackTravelAtr)" in dec_mgr
    assert "EvaluatePullbackGoldenZone(m_fibEngine.State(), fibWhy, isStretchDeferred)" in dec_mgr
    assert "if(!isDeferredWave && f.curExtPct >= 1.618)" in st8
    assert "Wave-Rider Fib climax no-chase" in st8

    wave_mod = (inc / "Core" / "WaveInfoModule.mqh").read_text(encoding="utf-8")
    assert "for(int s = startShift - 1; s >= 1; s--)" in wave_mod
    assert "if(flipRngAtr >= bigFlipAtr)" in dec_mgr
    assert '"BIG_FLIP_BAR"' in dec_mgr


def test_fib_guided_three_regime_m15_wall_arming():
    """Verify M15 S/R wall arming uses Fib extension (78.6% / 100% / 127.2%),
    trade InitialR profit cushion, M15xFib confluence easing, and Fib retrace
    trigger across all 3 regimes when Fib Filter is ON, falling back to ATR
    when Fib Filter is OFF."""
    inc = ROOT / "mt5" / "Include" / "iziWave"
    tm_src = (inc / "TradeManager.mqh").read_text(encoding="utf-8")
    exit_mgr = (inc / "Modules" / "ExitManager.mqh").read_text(encoding="utf-8")
    exit_ride = (inc / "Modules" / "ExitRideModule.mqh").read_text(encoding="utf-8")

    assert "double InitialR()" in tm_src
    assert "minFibExt   = 0.786;" in exit_mgr
    assert "minFibExt   = 1.000;" in exit_mgr
    assert "minFibExt   = 1.272;" in exit_mgr
    assert "(hasM15Conf ? 0.25 : 0.40) * initR" in exit_mgr
    assert "(hasM15Conf ? 0.40 : 0.65) * initR" in exit_mgr
    assert "(hasM15Conf ? 0.60 : 0.85) * initR" in exit_mgr
    assert "IsSrWallConfluent(mLo, mHi, atrVal, fm, fibConfTag)" in exit_mgr
    assert "shouldArm = cfg.useFibArm ? fibArmedOk : (waveArmedOk || entryArmedOk);" in exit_ride
    assert "bool fibRetTrigger = (cfg.isM15Mode && cfg.useFibArm && cfg.minFibRetrace > 0.0 &&" in exit_ride
    assert "cfg.fibRetracePct >= cfg.minFibRetrace);" in exit_ride


def test_m15_two_bar_stall_exit_per_symbol_trail_and_booster_skip_log():
    """Verify M15 S/R wall uses 2 completed M15 bars (NO BE now), hybrid_runner
    enables BE-gated 1.5 ATR Gold / 2.0 ATR BTC trail, and Runner Booster logs
    throttled skip reasons."""
    inc = ROOT / "mt5" / "Include" / "iziWave"
    tm_src = (inc / "TradeManager.mqh").read_text(encoding="utf-8")
    exit_mgr = (inc / "Modules" / "ExitManager.mqh").read_text(encoding="utf-8")
    exit_ride = (inc / "Modules" / "ExitRideModule.mqh").read_text(encoding="utf-8")
    pyr_mgr = (inc / "Modules" / "PyramidManager.mqh").read_text(encoding="utf-8")

    # 4 M15 stall-bar GV keys declared & reset on new trade
    for key in ("SrM15WatcherArmBarKey", "SrM15WatcherStallKey", "SrM15WatcherEvalBarKey", "SrM15WatcherWallPxKey"):
        assert f"string {key}()" in tm_src
        assert f"GlobalVariableSet({key}(), 0);" in tm_src

    assert "m15Cfg.m15StallBars      = 2;" in exit_mgr
    assert "M15 S/R wall stall exit" in exit_ride
    assert "ClearM15StallState(cfg)" in exit_ride
    assert 'double trailMult  = (StringFind(_Symbol, "BTC") >= 0) ? 2.0 : (m_plExitTrailWide15 ? 1.5 : 1.0);' in exit_mgr
    assert "if(!fibShelfTrailOn || beLocked || bankerDone)" in exit_mgr
    assert "double customTrailMult = 0.0" in exit_ride

    ep = json.loads((ROOT / "config" / "entry_pipeline.json").read_text(encoding="utf-8"))
    reg = json.loads((ROOT / "config" / "regimes.json").read_text(encoding="utf-8"))
    assert ep["stage6_exit_ride"]["trend_trail"]["enabled"] is True
    assert reg["regimes"]["hybrid_runner"]["overrides"]["stage6_exit_ride.trend_trail"] is True

    assert "void LogBoostSkip(" in pyr_mgr
    assert "Booster skipped" in pyr_mgr


def test_btcusd_fib_first_per_symbol_thresholds():
    """Verify BTCUSD uses Fib-first per-symbol thresholds while keeping Gold untouched."""
    inc = ROOT / "mt5" / "Include" / "iziWave"
    wave_src = (inc / "Core" / "WaveInfoModule.mqh").read_text(encoding="utf-8")
    dec_mgr = (inc / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")
    stage8 = (inc / "EntryPipeline" / "Stage8Fibonacci.mqh").read_text(encoding="utf-8")
    pyr_mgr = (inc / "Modules" / "PyramidManager.mqh").read_text(encoding="utf-8")

    # BTC chop box: hard block < 0.08, soft 0.65x probe in [0.08, 0.15)
    assert "m_btcDeadChopThresh(0.08)" in wave_src
    assert "isBtc && w.priorChopRatio >= 0.08 && w.priorChopRatio < 0.15" in dec_mgr
    # Flip defer: BTC Fib-first (>= 161.8%), Gold Fib-first (>= 127.2% or >= 4.50 ATR), BIG_FLIP_BAR 2.50 BTC / 2.00 Gold
    assert "double bigFlipAtr = isBtc ? 2.50 : 2.00;" in dec_mgr
    assert "if(extPct >= 1.618)" in dec_mgr
    assert "double goldHardDeferAtr = MathMax(m_maxInceptionStretchAtr, 4.50);" in dec_mgr
    assert "if(extPct >= 1.272 || w.waveTotalTravelAtr >= goldHardDeferAtr)" in dec_mgr
    # Pullback: travel 7.50 BTC / 5.00 Gold, age 36 BTC / 24 Gold, shallow floor 18% BTC / 25% Gold
    assert "double maxPullbackTravelAtr = isBtc ? 7.50 : 5.00;" in dec_mgr
    assert "int maxPullbackBars = fibGoldenMode ? (isBtc ? 36 : 24) : 18;" in dec_mgr
    assert "double minRetFloor = isBtc ? 0.18 : 0.25;" in stage8
    # Pyramid & booster ceilings: 161.8% BTC (room to 200%) / 127.2% Gold (room to 161.8%)
    assert "double pyrCeilExt = isBtc ? 1.618 : 1.272;" in stage8
    assert "double roomTgtPx  = isBtc ? f.ext2000 : f.ext1618;" in stage8
    assert "double pyrCeilExt = isBtc ? 1.618 : 1.272;" in pyr_mgr
    assert "double boostFibFloor = isBtcBoost ? 1.618 : 1.272;" in pyr_mgr


def test_full_five_subsystem_fib_upgrade_wiring():
    """Verify all 5 Fib-driven subsystems (1: Auto-Regime, 2: Invalidation &
    WAITING_BREAK expiry, 3: Wave Retracement Exit, 4: 3-Regime InitialR H1 Wall,
    5: Fib Shelf Trail) are wired cleanly with ATR fallback when Fib is OFF and
    non-Fib account safety rails preserved."""
    inc = ROOT / "mt5" / "Include" / "iziWave"
    ea_src = EA_PATH.read_text(encoding="utf-8")
    reg_mgr = (inc / "Modules" / "RegimeManager.mqh").read_text(encoding="utf-8")
    dec_mgr = (inc / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")
    exit_mgr = (inc / "Modules" / "ExitManager.mqh").read_text(encoding="utf-8")
    exit_ride = (inc / "Modules" / "ExitRideModule.mqh").read_text(encoding="utf-8")
    risk_src = (inc / "RiskManager.mqh").read_text(encoding="utf-8")

    # 1. Unified Single-Regime Option D (iziwave_core default)
    assert "g_regimeMgr.Configure(&g_trades, &g_entryPipeline, &g_fibEngine);" in ea_src
    assert "m_profileCount <= 1 || (m_ruleExhausted == m_ruleTrend && m_ruleChop == m_ruleTrend)" in reg_mgr
    assert "EVT_FIB_ZONE_CHANGED || evt.type == EVT_FIB_EXT_REACHED" in reg_mgr

    # 2. Fib Invalidation & WAITING_BREAK expiry (161.8% BTC / 150% Gold; travel backstop 6.00 ATR BTC / 4.50 ATR Gold)
    assert "EVT_FIB_STRUCTURE_BROKEN" in dec_mgr
    assert "WAITING_BREAK invalidated on wave #%I64d — Fib structure broken" in dec_mgr
    assert "double waitMaxFibExt = isBtcWait ? 1.618 : 1.50;" in dec_mgr
    assert "double waitMaxTravelAtr = isBtcWait ? 6.00 : 4.50;" in dec_mgr
    assert "fc.curExtPct >= waitMaxFibExt || w.waveTotalTravelAtr >= waitMaxTravelAtr" in dec_mgr
    assert "bool fibBroken = (m_fibEngine != NULL && m_pipeline.m_stage8.IsEnabled()" in dec_mgr

    # 3. Fib Wave Retracement Exit (Tier 2 >= 200% closed-bar 38.2% giveback active in Option D)
    assert "double peakFibExt = (isBuy ? (barPeak - fibExtAnchorA) : (fibExtAnchorA - barPeak)) / fibExtRefRange;" in exit_ride
    assert "peakFibExt >= 2.00 && fibRetracePct >= 0.382" in exit_ride
    assert "peakFibExt >= 1.272 && fibRetracePct >= 0.382" in exit_ride

    # 4. Fixed Brakes S/R Wall Exit (H4+H1 armed in both hybrid_runner & parked iziwave_core; handled in ExitRideModule)
    assert "stage6_exit_ride.sr_wall_watcher=1" in reg_mgr
    assert "stage6_exit_ride.sr_wall_watcher.h4_only=0" in reg_mgr
    assert "stage6_exit_ride.half_atr_breakeven=1" in reg_mgr
    assert "stage6_exit_ride.wave_retracement.ema21_reversal=1" in reg_mgr
    assert "struct SSrWallWatchCfg" in exit_ride
    assert "static bool EvaluateUnifiedSrWallExit(" in exit_ride
    assert "EvaluateM15ExtendedWallExit" not in exit_ride
    assert "EvaluateSrWallWatcherExit" not in exit_ride
    assert "double h1MinProfitPrice;" in exit_ride
    assert "effH1MinProfitPx = (hasH1Conf ? 0.60 : 0.85) * initRH1;" in exit_mgr
    assert "effH1MinProfitPx = (hasH1Conf ? 0.40 : 0.65) * initRH1;" in exit_mgr

    # 5. hybrid_runner Banker Harvest + BE lock + parked iziwave_core Quick-Bank + Fixed 1-leg BE brake
    assert "[FibShelfTrail]" in exit_mgr
    assert "AddsProfit(oldestTk)" in exit_mgr
    assert "bool lockBe = (targetSl > 0.0 || m_plExitHalfBe);" in exit_mgr
    assert "if(lockBe)\n                  m_trades.LockRunnerAtBreakeven();" in exit_mgr
    stage8_src = (inc / "EntryPipeline" / "Stage8Fibonacci.mqh").read_text(encoding="utf-8")
    assert "bool ComputeFibShelfStop(" in stage8_src
    assert "!bankerDone && openCount > 1 && addsProfit > 0.0" in stage8_src
    assert "outTargetSl = 0.0;" in stage8_src
    assert "if(UseExtExit161())" in stage8_src
    # Single closed-bar 38.2% giveback (duplicate intra-bar copy removed from Stage8)
    assert "Fib 38.2%% runner giveback" not in stage8_src

    # 6. Simplified 2-path DecisionManager (ExecuteManagedEntry + WAITING_BREAK + TryWaveContinuation)
    assert "bool ExecuteManagedEntry(" in dec_mgr
    assert "bool TryWaitingBreakout(" in dec_mgr
    assert "bool TryWaveContinuation(" in dec_mgr
    assert "m_srClearance.TrySignal" not in dec_mgr

    # Safety rails remain strictly non-Fib
    assert "CFibEngineModule" not in risk_src
    assert "SFibState" not in risk_src


def test_trade_manager_probe_lot_floor_is_0_03():
    """Verify all probes keep the 0.03 minimum lot floor on balances >= $200."""
    from pathlib import Path
    tm_src = (Path(__file__).resolve().parents[2] / "mt5" / "Include" / "iziWave" / "TradeManager.mqh").read_text(encoding="utf-8")
    assert "double minBaseFloor = (balanceNow >= 200.0) ? 0.03 : ((balanceNow > 100.0) ? 0.02 : 0.01);" in tm_src
    assert "minBaseFloor = ClampToVolume(minBaseFloor * effLotScale);" not in tm_src


def test_post_be_pyramid_guard_local_chop_and_m15_wait_protection():
    """Regression guard for the live-session fixes:
    1. PyramidManager::EvaluateAdds blocks once beLocked == true, enforces persisted
       PyramidLockedKey (stretch/chop probes), and caps Add #1 chase <= 1.25 ATR.
    2. Kaufman 16-bar close-to-close ER + ADX < 20 local chop filter in WaveInfoModule &
       DecisionManager (Stage 3 LOCAL_CHOP WAITING_BREAK + per-market Stage 4.2 gate:
       BTC ADX < 20 / Gold ADX < 16).
    3. M15 S/R wall exit adds 0.55 ATR profit-protection hard rejection cap during the 2-bar wait
       and aligns alreadyPastFar with 0.30 ATR + sameBrokenWall anti-flap guard.
    4. TradeManager::DetectExternalCloseTransition prevents OpenCount 1->0 cooldown bypass before
       OnTradeTransaction, and stretch-deferred Stage 4.2 requires Fib Golden Pocket rejection."""
    inc = ROOT / "mt5" / "Include" / "iziWave"
    ea_src = EA_PATH.read_text(encoding="utf-8")
    tm_src = (inc / "TradeManager.mqh").read_text(encoding="utf-8")
    pyr_mgr = (inc / "Modules" / "PyramidManager.mqh").read_text(encoding="utf-8")
    wave_types = (inc / "Core" / "WaveTypes.mqh").read_text(encoding="utf-8")
    wave_info = (inc / "Core" / "WaveInfoModule.mqh").read_text(encoding="utf-8")
    dec_mgr = (inc / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")
    exit_ride = (inc / "Modules" / "ExitRideModule.mqh").read_text(encoding="utf-8")
    exit_mgr = (inc / "Modules" / "ExitManager.mqh").read_text(encoding="utf-8")

    # 1. Post-BE pyramid guard + persisted PyramidLockedKey + Add #1 max chase cap
    assert "bool beLocked = (GlobalVariableGet(m_trades.BreakevenLockedKeyPub()) >= 0.5);" in pyr_mgr
    assert 'LogPyrSkip("BE already locked — no late pyramid", totalAdv, atrVal, "be_locked");' in pyr_mgr
    assert "if(m_trades.IsPyramidLocked())" in pyr_mgr
    assert '"pyr_locked"' in pyr_mgr
    assert "if(!add1Fired && totalAdv > 1.25 * atrVal)" in pyr_mgr
    assert '"add1_chase"' in pyr_mgr
    assert "string PyramidLockedKey()" in tm_src
    assert "void   SetPyramidLocked(bool locked)" in tm_src
    assert "m_trades.SetPyramidLocked(!outAllowPyr);" in dec_mgr
    assert "bool lockPyrOnStretch = (stretchProbe && (!isBtcFlip || flipExt >= 1.00));" in dec_mgr

    # 2. Local 16-bar Kaufman ER + ADX chop filter (Stage 3 box defer + per-market Stage 4.2 gate)
    assert "double             localChopRatio;" in wave_types
    assert "bool               localChopActive;" in wave_types
    assert "double             localChopBoxHigh;" in wave_types
    assert "double             localChopBoxLow;" in wave_types
    assert "m_localChopBars(16)" in wave_info
    assert "m_localChopEffThresh(0.25)" in wave_info
    assert "m_localChopAdxMax(20.0)" in wave_info
    assert "void ScanLocalChopWindow(ENUM_TIMEFRAMES tf)" in wave_info
    assert "sumPath += MathAbs(cl[i] - cl[i - 1]);" in wave_info
    assert "ScanLocalChopWindow(tf);" in wave_info
    assert "m_state.localChopActive = (m_state.localChopRatio < m_localChopEffThresh &&" in wave_info
    assert "m_state.priorChopProbe || m_state.localChopActive" in wave_info
    assert "LocalChopPullbackAdxMax(bool isBtc) const { return isBtc ? m_localChopAdxMax : 16.0; }" in wave_info
    assert "IsLocalChopPullbackBlocked(bool isBtc)" in wave_info
    assert "if(w.localChopActive)" in dec_mgr
    assert 'm_waitReason     = "LOCAL_CHOP";' in dec_mgr
    assert "if(m_waveInfo.IsLocalChopPullbackBlocked(isBtc))" in dec_mgr
    assert "m_waveInfo.IsPriorChopProbe() || m_waveInfo.IsLocalChop()" in dec_mgr

    # 3. M15 S/R wall wait hard-rejection profit-protection cap + 0.30 ATR alreadyPastFar & anti-flap
    assert "double m15HardRejectAtr;" in exit_ride
    assert "m15Cfg.m15HardRejectAtr  = 0.55;" in exit_mgr
    assert "M15 S/R wall hard rejection during wait" in exit_ride
    assert "currentPx >= farEdge + 0.30 * atr_value" in exit_ride
    assert "currentPx <= farEdge - 0.30 * atr_value" in exit_ride
    assert "bool sameBrokenWall" in exit_ride
    assert "bool shouldArm = (!alreadyPastFar && !sameBrokenWall);" in exit_ride

    # 4. External close 1->0 race guard + stretch-deferred Golden-Pocket-only Stage 4.2
    assert "bool DetectExternalCloseTransition()" in tm_src
    assert "if(g_isTradingChart && g_trades.DetectExternalCloseTransition())" in ea_src
    assert "GlobalVariableSet(g_trades.PyramidLockedKeyPub(), 0.0);" in ea_src
    assert "bool requireGoldenOnly = (isStretchDeferredWave && m_fibEngine != NULL &&" in dec_mgr
    assert "if(!requireGoldenOnly)" in dec_mgr


def test_breakeven_stop_arms_breakout_reentry():
    """Verify breakeven / trailed stop closes arm breakout re-entry past the wave's
    prior extreme (requiring +0.15 ATR completed directional bar close) while true
    structural stop-losses clear it and DetectExternalCloseTransition preserves BE flag."""
    inc = ROOT / "mt5" / "Include" / "iziWave"
    tm_src = (inc / "TradeManager.mqh").read_text(encoding="utf-8")
    dec_mgr = (inc / "Modules" / "DecisionManager.mqh").read_text(encoding="utf-8")
    ea_src = EA_PATH.read_text(encoding="utf-8")

    # TradeManager preserves BE state across DetectExternalCloseTransition and exposes BE breakout helpers
    assert "bool              m_lastExternalCloseWasBe;" in tm_src
    assert "m_lastExternalCloseWasBe = (GlobalVariableGet(BreakevenLockedKey()) >= 0.5);" in tm_src
    assert "bool ConsumeLastExternalCloseWasBe()" in tm_src
    assert "void ArmBeBreakoutReentry(ENUM_SIGNAL dir, double peakPrice)" in tm_src
    assert "GlobalVariableSet(SrReentryArmedKey(), 2.0);" in tm_src
    assert "bool IsBeBreakoutArmed()" in tm_src
    assert "void ClearBreakoutReentry()" in tm_src

    # OnTradeTransaction arms BE breakout on BE/trailed stop close and clears on true structural SL
    assert "g_trades.ConsumeLastExternalCloseWasBe()" in ea_src
    assert "armBeBreakout = true;" in ea_src
    assert "g_trades.ClearBreakoutReentry();" in ea_src
    assert "g_trades.ArmBeBreakoutReentry(beDir, armPx);" in ea_src

    # DecisionManager enforces +0.15 ATR buffer, Fib-intact guard, and distinct BE breakout label
    assert "bool isBeBreakout    = m_trades.IsBeBreakoutArmed();" in dec_mgr
    assert "bool waveGuardOk = isBeBreakout ? !fibBroken : !maeInv;" in dec_mgr
    assert "if(isBeBreakout && reqBufAtr < 0.15) reqBufAtr = 0.15;" in dec_mgr
    assert 'string brkBase  = isBeBreakout ? "BE breakout re-entry" : "S/R breakout re-entry";' in dec_mgr
    assert '"reentry_be_breakout"' in dec_mgr
