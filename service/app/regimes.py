"""Modular Trade Regimes configuration loader, validator, and serializer.

Single source of truth for editable trade regimes (`config/regimes.json`):
- Defines named Stage 5/6 regime profiles (`wave_rider`, `hybrid_runner`,
  `chop_defense`, plus any custom regimes added to JSON).
- Controls optional Wave-Info-driven automatic regime switching (`auto_regime`,
  `switch_only_when_flat`, `auto_rules`) consumed by the MT5 `CRegimeManager`
  plug-and-play module over `/heartbeat`.
- Uses mtime-based hot reload so edits to `config/regimes.json` apply live
  without restarting the service or recompiling the EA.
"""

from __future__ import annotations

import copy
import json
import os
import re
import tempfile
from pathlib import Path
from typing import Any

from app.config import REPO_ROOT, settings

DEFAULT_REGIMES_PATH = REPO_ROOT / "config" / "regimes.json"

_REGIME_NAME_RE = re.compile(r"^[a-z][a-z0-9_]{0,31}$")

VALID_AUTO_RULE_KEYS: frozenset[str] = frozenset({
    "CHOP",
    "IMPULSE",
    "TREND",
    "EXHAUSTED",
    "UNKNOWN",
    "prior_chop_probe",
})

DEFAULT_REGIMES: dict[str, dict[str, Any]] = {
    "wave_rider": {
        "label": "Wave-Rider (Clean Single-Leg Runner)",
        "description": (
            "Ride HalfTrend waves on 0.03 base only (no pyramid adds) with full-basket "
            "H4/H1 & wave-origin M15 S/R wall exits + breakout re-entry and 3.0/5.0 "
            "bar-close retracement guard."
        ),
        "overrides": {
            "stage5_pyramid_adds": False,
            "stage6_exit_ride": True,
            "stage6_exit_ride.sr_wall_watcher": True,
            "stage6_exit_ride.sr_wall_watcher.adds_only": False,
            "stage6_exit_ride.sr_wall_watcher.h4_only": False,
            "stage6_exit_ride.sr_wall_watcher.m15_extended": True,
            "stage6_exit_ride.banker_harvest": False,
            "stage6_exit_ride.half_atr_breakeven": False,
            "stage6_exit_ride.trend_trail": False,
            "stage6_exit_ride.trend_trail.bar_close_only": True,
            "stage6_exit_ride.trend_trail.wide_1_5_atr": True,
            "stage6_exit_ride.wave_retracement": True,
            "stage6_exit_ride.wave_retracement.ema21_reversal": True,
            "stage6_exit_ride.wave_retracement.atr_reversal_cap": True,
            "stage6_exit_ride.ht_flip_exit": True,
        },
    },
    "hybrid_runner": {
        "label": "Hybrid Runner (Tapered Banker — Recommended)",
        "description": (
            "Tapered Banker 0.03 base + 0.04@+0.75 & 0.03@+1.25 ATR adds (0.10 total) "
            "harvested at +1.75 ATR (or +1.50 if add2=false), full-basket H4/H1 & "
            "wave-origin M15 S/R wall exits + breakout re-entry, 0.03 runner rides with "
            "3.0/5.0 retracement guard."
        ),
        "overrides": {
            "stage5_pyramid_adds": True,
            "stage5_pyramid_adds.ema55_gate": True,
            "stage5_pyramid_adds.sr_pyramid_guard": True,
            "stage5_pyramid_adds.add1": True,
            "stage5_pyramid_adds.add2": True,
            "stage5_pyramid_adds.internal_sl_ladder": True,
            "stage6_exit_ride": True,
            "stage6_exit_ride.sr_wall_watcher": True,
            "stage6_exit_ride.sr_wall_watcher.adds_only": False,
            "stage6_exit_ride.sr_wall_watcher.h4_only": False,
            "stage6_exit_ride.sr_wall_watcher.m15_extended": True,
            "stage6_exit_ride.banker_harvest": True,
            "stage6_exit_ride.half_atr_breakeven": False,
            "stage6_exit_ride.trend_trail": False,
            "stage6_exit_ride.trend_trail.bar_close_only": True,
            "stage6_exit_ride.trend_trail.wide_1_5_atr": True,
            "stage6_exit_ride.wave_retracement": True,
            "stage6_exit_ride.wave_retracement.ema21_reversal": True,
            "stage6_exit_ride.wave_retracement.atr_reversal_cap": True,
            "stage6_exit_ride.ht_flip_exit": True,
        },
    },
    "chop_defense": {
        "label": "Chop / Defense Mode",
        "description": (
            "Capital-preservation mode for sideways markets: 0.03 base only (no pyramid "
            "stacking), tight range-defense M15 S/R wall exit (>=1.0 ATR wave / >=0.5 ATR "
            "profit, 0.25/0.20 ATR rejection) + H4/H1 walls, +0.85 ATR BE lock, "
            "1.0 ATR bar-close trail."
        ),
        "overrides": {
            "stage5_pyramid_adds": False,
            "stage6_exit_ride": True,
            "stage6_exit_ride.sr_wall_watcher": True,
            "stage6_exit_ride.sr_wall_watcher.adds_only": False,
            "stage6_exit_ride.sr_wall_watcher.h4_only": False,
            "stage6_exit_ride.sr_wall_watcher.m15_extended": True,
            "stage6_exit_ride.banker_harvest": False,
            "stage6_exit_ride.half_atr_breakeven": True,
            "stage6_exit_ride.trend_trail": True,
            "stage6_exit_ride.trend_trail.bar_close_only": True,
            "stage6_exit_ride.trend_trail.wide_1_5_atr": False,
            "stage6_exit_ride.wave_retracement": False,
            "stage6_exit_ride.wave_retracement.ema21_reversal": True,
            "stage6_exit_ride.wave_retracement.atr_reversal_cap": True,
            "stage6_exit_ride.ht_flip_exit": True,
        },
    },
}

DEFAULT_REGIMES_CONFIG: dict[str, Any] = {
    "auto_regime": True,
    "default_regime": "hybrid_runner",
    "switch_only_when_flat": True,
    "auto_rules": {
        "CHOP": "chop_defense",
        "IMPULSE": "hybrid_runner",
        "TREND": "hybrid_runner",
        "EXHAUSTED": "wave_rider",
        "UNKNOWN": "hybrid_runner",
        "prior_chop_probe": "chop_defense",
    },
    "regimes": copy.deepcopy(DEFAULT_REGIMES),
}

_CACHE_PATH: Path | None = None
_CACHE_MTIME_NS: int = -1
_CACHE_DATA: dict[str, Any] | None = None


class RegimeValidationError(ValueError):
    """Raised when a regimes.json payload fails schema/safety validation."""


def regimes_path() -> Path:
    custom = (getattr(settings, "regimes_path", "") or "").strip()
    if custom:
        return Path(custom)
    return DEFAULT_REGIMES_PATH


def clear_regimes_cache() -> None:
    global _CACHE_PATH, _CACHE_MTIME_NS, _CACHE_DATA
    _CACHE_PATH = None
    _CACHE_MTIME_NS = -1
    _CACHE_DATA = None


def validate_regimes_config(
    data: Any,
    all_node_ids: frozenset[str] | None = None,
    safety_locked_ids: frozenset[str] | None = None,
) -> dict[str, Any]:
    """Validate and normalize a full config/regimes.json dictionary."""
    if not isinstance(data, dict):
        raise RegimeValidationError("regimes config must be a JSON object")

    if all_node_ids is None or safety_locked_ids is None:
        from app.entry_pipeline import ALL_NODE_IDS, SAFETY_LOCKED_IDS
        all_node_ids = all_node_ids if all_node_ids is not None else ALL_NODE_IDS
        safety_locked_ids = safety_locked_ids if safety_locked_ids is not None else SAFETY_LOCKED_IDS

    auto_regime = data.get("auto_regime", False)
    if not isinstance(auto_regime, bool):
        raise RegimeValidationError("auto_regime must be a boolean")

    switch_only_when_flat = data.get("switch_only_when_flat", True)
    if not isinstance(switch_only_when_flat, bool):
        raise RegimeValidationError("switch_only_when_flat must be a boolean")

    raw_regimes = data.get("regimes")
    if not isinstance(raw_regimes, dict) or not raw_regimes:
        raise RegimeValidationError("regimes must be a non-empty JSON object")

    cleaned_regimes: dict[str, dict[str, Any]] = {}
    for raw_name, meta in raw_regimes.items():
        name = str(raw_name).strip().lower()
        if not _REGIME_NAME_RE.match(name):
            raise RegimeValidationError(
                f"invalid regime id {raw_name!r} (must match ^[a-z][a-z0-9_]{{0,31}}$)"
            )
        if not isinstance(meta, dict):
            raise RegimeValidationError(f"regime {name!r} must be a JSON object")
        label = str(meta.get("label") or name).strip()
        description = str(meta.get("description") or "").strip()
        raw_overrides = meta.get("overrides")
        if not isinstance(raw_overrides, dict) or not raw_overrides:
            raise RegimeValidationError(f"regime {name!r} must define a non-empty overrides map")
        cleaned_overrides: dict[str, bool] = {}
        for dotted_id, flag in raw_overrides.items():
            node_id = str(dotted_id).strip()
            if node_id not in all_node_ids:
                raise RegimeValidationError(
                    f"regime {name!r} references unknown pipeline node {node_id!r}"
                )
            if not isinstance(flag, bool):
                raise RegimeValidationError(
                    f"regime {name!r} override {node_id!r} must be a boolean"
                )
            if not flag and node_id in safety_locked_ids:
                raise RegimeValidationError(
                    f"regime {name!r} cannot disable safety-locked node {node_id!r}"
                )
            cleaned_overrides[node_id] = flag
        cleaned_regimes[name] = {
            "label": label,
            "description": description,
            "overrides": cleaned_overrides,
        }

    default_regime = str(data.get("default_regime") or "").strip().lower()
    if not default_regime:
        default_regime = "hybrid_runner" if "hybrid_runner" in cleaned_regimes else next(iter(cleaned_regimes))
    if default_regime not in cleaned_regimes:
        raise RegimeValidationError(
            f"default_regime {default_regime!r} is not defined in regimes"
        )

    raw_rules = data.get("auto_rules", {})
    if not isinstance(raw_rules, dict):
        raise RegimeValidationError("auto_rules must be a JSON object")
    cleaned_rules: dict[str, str] = {}
    for k, target in raw_rules.items():
        rk = str(k).strip()
        if rk not in VALID_AUTO_RULE_KEYS:
            raise RegimeValidationError(
                f"unknown auto_rules key {rk!r} (valid: {', '.join(sorted(VALID_AUTO_RULE_KEYS))})"
            )
        tname = str(target).strip().lower()
        if tname not in cleaned_regimes:
            raise RegimeValidationError(
                f"auto_rules[{rk!r}] targets unknown regime {tname!r}"
            )
        cleaned_rules[rk] = tname

    return {
        "auto_regime": auto_regime,
        "default_regime": default_regime,
        "switch_only_when_flat": switch_only_when_flat,
        "auto_rules": cleaned_rules,
        "regimes": cleaned_regimes,
    }


def load_regimes_config(path: Path | None = None) -> dict[str, Any]:
    """Load config/regimes.json with mtime hot-reload, falling back cleanly to defaults."""
    global _CACHE_PATH, _CACHE_MTIME_NS, _CACHE_DATA
    p = path or regimes_path()
    try:
        st = p.stat()
    except OSError:
        return copy.deepcopy(DEFAULT_REGIMES_CONFIG)

    if _CACHE_DATA is not None and _CACHE_PATH == p and _CACHE_MTIME_NS == st.st_mtime_ns:
        return copy.deepcopy(_CACHE_DATA)

    try:
        raw = json.loads(p.read_text(encoding="utf-8"))
        cleaned = validate_regimes_config(raw)
        _CACHE_PATH = p
        _CACHE_MTIME_NS = st.st_mtime_ns
        _CACHE_DATA = cleaned
        return copy.deepcopy(cleaned)
    except Exception:
        return copy.deepcopy(DEFAULT_REGIMES_CONFIG)


def save_regimes_config(data: Any, path: Path | None = None) -> dict[str, Any]:
    """Validate and atomically write config/regimes.json to disk."""
    cleaned = validate_regimes_config(data)
    p = path or regimes_path()
    p.parent.mkdir(parents=True, exist_ok=True)
    text = json.dumps(cleaned, indent=2) + "\n"
    fd, tmp_name = tempfile.mkstemp(prefix=".regimes_", suffix=".tmp", dir=str(p.parent))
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
    clear_regimes_cache()
    return cleaned


def set_auto_regime(enabled: bool, path: Path | None = None) -> dict[str, Any]:
    """Toggle auto_regime on/off in config/regimes.json and return updated config."""
    cfg = load_regimes_config(path)
    cfg["auto_regime"] = bool(enabled)
    return save_regimes_config(cfg, path)


def get_regimes(path: Path | None = None) -> dict[str, dict[str, Any]]:
    """Return the active regimes map (live-reloaded from config/regimes.json)."""
    return load_regimes_config(path)["regimes"]


def serialize_auto_rules_csv(cfg: dict[str, Any] | None = None) -> str:
    """Compact deterministic CSV of Wave-Info -> Regime auto rules for /heartbeat."""
    c = cfg if cfg is not None else load_regimes_config()
    rules = c.get("auto_rules") or {}
    return ",".join(f"{k}={rules[k]}" for k in sorted(rules.keys()))


def serialize_regime_profiles_csv(cfg: dict[str, Any] | None = None) -> str:
    """Compact serialized regime override profiles for MT5 CRegimeManager.

    Format: `name1:k1=1,k2=0;name2:k1=0,k2=1` (sorted deterministically).
    """
    c = cfg if cfg is not None else load_regimes_config()
    regimes = c.get("regimes") or {}
    blocks: list[str] = []
    for name in sorted(regimes.keys()):
        ov = regimes[name].get("overrides") or {}
        pairs = ",".join(f"{k}={'1' if ov[k] else '0'}" for k in sorted(ov.keys()))
        blocks.append(f"{name}:{pairs}")
    return ";".join(blocks)
