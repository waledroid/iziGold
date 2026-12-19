"""Server-side Plug-and-Play 6-Stage Entry & Exit Pipeline configuration & password gate.

Single source of truth for `config/entry_pipeline.json` (nested JSON grouped by
Stage 1..6 mother classes and their child sub-modules). Changes are validated
strictly against the canonical schema, atomically saved to disk, and flattened
into a compact CSV string delivered to `iziWave` on every 1s heartbeat.
"""
from __future__ import annotations

import copy
import hmac
import json
import os
import tempfile
from pathlib import Path
from typing import Any

from app.config import REPO_ROOT, settings

DEFAULT_PIPELINE_PATH = REPO_ROOT / "config" / "entry_pipeline.json"

# Safety-locked nodes: cannot be disabled via JSON/UI/Telegram so live-account
# and drawdown kill-switch rails remain protected.
SAFETY_LOCKED_IDS: frozenset[str] = frozenset({
    "stage1_preflight.trading_chart",
    "stage1_preflight.allow_live_trading",
    "stage2_risk_gates.kill_switch",
})

DEFAULT_PIPELINE: dict[str, Any] = {
    "stage1_preflight": {
        "enabled": True,
        "trading_chart": True,
        "exec_mode": True,
        "governor": True,
        "allow_live_trading": True,
    },
    "stage2_risk_gates": {
        "enabled": True,
        "kill_switch": True,
        "weekend": True,
        "trading_window": True,
        "exposure_budget": True,
        "daily_loss_brake": True,
        "news_blackout": True,
        "spread": True,
        "adx": True,
    },
    "stage3_primary_flip": {
        "enabled": True,
        "flip_detector": True,
        "confluence": {
            "enabled": True,
            "htf_ema": False,
            "ema200": False,
            "rsi": False,
            "sr_wall": True,
        },
        "stretch_defer": True,
        "order_builder": True,
    },
    "stage4_secondary_reentry": {
        "enabled": True,
        "sr_clearance": {
            "enabled": True,
            "wave_guard": True,
            "stop_intact": True,
            "sr_clear": True,
        },
        "same_wave": {
            "enabled": True,
            "cap_limit": True,
            "cooldown": True,
            "ema55_hold": True,
            "dir_ema21": True,
            "triggers": {
                "enabled": True,
                "ema21_pullback": True,
                "sr_bounce": True,
            },
            "h4_wall": True,
        },
        "sr_breakout": {
            "enabled": True,
            "armed": True,
            "condition_valid": True,
            "price_break": True,
        },
        "catchup": {
            "enabled": True,
            "not_stopped": True,
            "max_age": True,
            "stop_intact": True,
        },
    },
    "stage5_pyramid_adds": {
        "enabled": True,
        "ema55_gate": True,
        "sr_pyramid_guard": True,
        "add1": True,
        "add2": True,
        "internal_sl_ladder": False,
    },
    "stage6_exit_ride": {
        "enabled": True,
        "sr_wall_watcher": {
            "enabled": False,
            "adds_only": False,
            "h4_only": False,
            "m15_extended": False,
        },
        "banker_harvest": True,
        "half_atr_breakeven": False,
        "trend_trail": {
            "enabled": False,
            "bar_close_only": True,
            "wide_1_5_atr": False,
        },
        "wave_retracement": {
            "enabled": True,
            "ema21_reversal": False,
            "atr_reversal_cap": True,
        },
        "ht_flip_exit": True,
    },
    "stage7_volume_profile": {
        "enabled": True,
        "outside_va": False,
        "skip_hvn": False,
        "no_poc_adds": False,
        "apply_to_reentries": False,
        "draw_chart": False,
    },
    "stage8_fibonacci": {
        "enabled": True,
        "shadow_log": True,
        "pullback_golden_zone": True,
        "sr_confluence": True,
        "ext_exit_161": False,
        "pyramid_ext_guard": True,
        "flip_retrace_sizing": True,
        "draw_chart": True,
        "fib_trade": {
            "enabled": True,
            "fib_sl": True,
            "fib_pyramids": True,
            "fib_tp": True,
        },
    },
}

# Back-compat export of default named regimes; live presets are loaded from
# config/regimes.json via app.regimes.get_regimes().
from app.regimes import DEFAULT_REGIMES as PIPELINE_PRESETS, get_regimes  # noqa: E402


class PipelineValidationError(ValueError):
    """Raised when an entry_pipeline.json payload fails schema/safety validation."""


def pipeline_path() -> Path:
    custom = (getattr(settings, "entry_pipeline_path", "") or "").strip()
    if custom:
        return Path(custom)
    return DEFAULT_PIPELINE_PATH


def verify_password(candidate: str | None) -> bool:
    """Constant-time password check against settings.pipeline_password (fail-closed)."""
    expected = (getattr(settings, "pipeline_password", "") or "").strip()
    if not expected:
        return False
    supplied = (candidate or "").strip()
    if not supplied:
        return False
    return hmac.compare_digest(supplied.encode("utf-8"), expected.encode("utf-8"))


def flatten_nodes(tree: dict[str, Any], prefix: str = "") -> dict[str, bool]:
    """Flatten nested pipeline JSON into canonical dotted ID -> bool map.

    Container objects map their `"enabled"` key to `prefix` itself (e.g.
    `stage4_secondary_reentry.same_wave.enabled` -> `"stage4_secondary_reentry.same_wave"`).
    Leaf booleans map to `f"{prefix}.{key}"`.
    """
    out: dict[str, bool] = {}
    for key, val in tree.items():
        if isinstance(val, dict):
            child_prefix = f"{prefix}.{key}" if prefix else key
            out.update(flatten_nodes(val, child_prefix))
        elif key == "enabled" and prefix:
            out[prefix] = bool(val)
        else:
            node_id = f"{prefix}.{key}" if prefix else key
            out[node_id] = bool(val)
    return out


ALL_NODE_IDS: frozenset[str] = frozenset(flatten_nodes(DEFAULT_PIPELINE).keys())


def _validate_node(data: Any, schema: dict[str, Any], prefix: str = "") -> dict[str, Any]:
    if not isinstance(data, dict):
        raise PipelineValidationError(f"{prefix or 'root'} must be a JSON object")
    unknown = sorted(set(data.keys()) - set(schema.keys()))
    if unknown:
        raise PipelineValidationError(f"unknown key(s) in {prefix or 'root'}: {', '.join(unknown)}")
    missing = sorted(set(schema.keys()) - set(data.keys()))
    if missing:
        raise PipelineValidationError(f"missing required key(s) in {prefix or 'root'}: {', '.join(missing)}")

    cleaned: dict[str, Any] = {}
    for key, expected in schema.items():
        val = data[key]
        child_path = f"{prefix}.{key}" if prefix else key
        if isinstance(expected, dict):
            cleaned[key] = _validate_node(val, expected, child_path)
        else:
            if not isinstance(val, bool):
                raise PipelineValidationError(f"{child_path} must be a boolean (true/false)")
            node_id = prefix if (key == "enabled" and prefix) else child_path
            if not val and node_id in SAFETY_LOCKED_IDS:
                raise PipelineValidationError(
                    f"{node_id} is safety-locked and cannot be disabled"
                )
            cleaned[key] = val
    return cleaned


def validate_pipeline(data: Any) -> dict[str, Any]:
    """Validate and normalize a full nested pipeline JSON dictionary."""
    return _validate_node(data, DEFAULT_PIPELINE)


def load_pipeline(path: Path | None = None) -> dict[str, Any]:
    """Load entry_pipeline.json from disk, falling back cleanly to DEFAULT_PIPELINE."""
    p = path or pipeline_path()
    if not p.is_file():
        return copy.deepcopy(DEFAULT_PIPELINE)
    try:
        raw = json.loads(p.read_text(encoding="utf-8"))
        return validate_pipeline(raw)
    except Exception:
        return copy.deepcopy(DEFAULT_PIPELINE)


def save_pipeline(data: Any, path: Path | None = None) -> dict[str, Any]:
    """Validate and atomically write entry_pipeline.json to disk."""
    cleaned = validate_pipeline(data)
    p = path or pipeline_path()
    p.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(cleaned, indent=2) + "\n"
    fd, tmp_name = tempfile.mkstemp(prefix=".entry_pipeline_", suffix=".tmp", dir=str(p.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(text)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_name, p)
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise
    return cleaned


def set_dotted_flag(data: dict[str, Any], dotted_id: str, enabled: bool) -> dict[str, Any]:
    """Return a validated copy of `data` with one dotted node ID updated.

    Accepts either container IDs (`stage4_secondary_reentry.same_wave` -> sets its
    `"enabled"` field) or leaf IDs (`stage4_secondary_reentry.same_wave.h4_wall`).
    """
    node_id = (dotted_id or "").strip()
    if not node_id:
        raise PipelineValidationError("empty node id")
    updated = copy.deepcopy(data)
    parts = node_id.split(".")
    cur: Any = updated
    for part in parts[:-1]:
        if not isinstance(cur, dict) or part not in cur:
            raise PipelineValidationError(f"unknown pipeline node: {node_id}")
        cur = cur[part]
    leaf = parts[-1]
    if not isinstance(cur, dict) or leaf not in cur:
        raise PipelineValidationError(f"unknown pipeline node: {node_id}")
    if isinstance(cur[leaf], dict):
        if "enabled" not in cur[leaf]:
            raise PipelineValidationError(f"node {node_id} has no 'enabled' flag")
        cur[leaf]["enabled"] = bool(enabled)
    else:
        cur[leaf] = bool(enabled)
    return validate_pipeline(updated)


def serialize_overrides_csv(data: dict[str, Any] | None = None) -> str:
    """Flatten pipeline state to deterministic CSV for HeartbeatResponse.entry_modules."""
    tree = data if data is not None else load_pipeline()
    flat = flatten_nodes(tree)
    return ",".join(f"{k}={'1' if flat[k] else '0'}" for k in sorted(flat.keys()))


def list_presets() -> list[dict[str, str]]:
    """Return metadata for all named Stage 5/6 exit presets (live from config/regimes.json)."""
    regimes = get_regimes()
    return [
        {"name": key, "label": meta["label"], "description": meta["description"]}
        for key, meta in regimes.items()
    ]


def apply_preset(data: dict[str, Any], preset_name: str) -> dict[str, Any]:
    """Apply a named Stage 5/6 exit preset non-destructively (Stages 1..4 preserved)."""
    regimes = get_regimes()
    key = (preset_name or "").strip().lower()
    if key not in regimes:
        valid = ", ".join(regimes.keys())
        raise PipelineValidationError(f"unknown preset {preset_name!r} (valid: {valid})")
    updated = copy.deepcopy(data)
    for dotted_id, flag in regimes[key]["overrides"].items():
        updated = set_dotted_flag(updated, dotted_id, bool(flag))
    return validate_pipeline(updated)


def detect_preset(data: dict[str, Any]) -> str:
    """Identify which named preset matches the Stage 5/6 flags, or 'custom'."""
    flat = flatten_nodes(data)
    regimes = get_regimes()
    for key, meta in regimes.items():
        if all(flat.get(node_id) is bool(val) for node_id, val in meta["overrides"].items()):
            return key
    return "custom"
