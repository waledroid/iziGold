"""Support/resistance ZONES, three timeframe tiers, drawn as boxes
(docs/superpowers/specs/2026-09-05-sr-zones-design.md).

Pure functions: candles in, zones out. This module is the SINGLE Python
implementation -- the mini-app, the dashboard, the screenshot renders and
(increment 2) the replay all call it. Its twin is
mt5/Include/iziWave/SrZones.mqh; the two must produce the same boxes
from the same bars, so the processing order below is a contract, not a
convenience. Change one, change both.
"""
from dataclasses import asdict, dataclass

TIER_SEC = {"M15": 900, "H1": 3600, "H4": 14400}
TIER_ORDER = ("H4", "H1", "M15")          # strongest first
TIER_INNER_TO_OUTER = ("M15", "H1", "H4")
LOOKBACK = {"M15": 400, "H1": 400, "H4": 300}
SRC_SEC = 300                             # the M5 source feed
# Enough M5 rows to seed the H4 tier (+2 buckets of slack for the partial
# trailing bucket resample() drops and an off-by-one at the head).
M5_ROWS_FOR_ZONES = (LOOKBACK["H4"] + 2) * (TIER_SEC["H4"] // SRC_SEC)

PIVOT_WING = 3
MIN_HEIGHT_ATR = 0.15
MAX_HEIGHT_ATR = 0.60
MERGE_ATR = 0.50
BREAK_ATR = 0.25
KEEP_PER_ROLE = 3
ATR_PERIOD = 14

SIX_WALL_LABELS = {
    ("H4", "support"): "H4.S3",
    ("H1", "support"): "H1.S2",
    ("M15", "support"): "M15.S1",
    ("M15", "resistance"): "M15.R1",
    ("H1", "resistance"): "H1.R2",
    ("H4", "resistance"): "H4.R3",
}


def wall_label(tier: str, role: str) -> str:
    return SIX_WALL_LABELS.get((str(tier).upper(), str(role).lower()), "")


@dataclass
class Zone:
    tier: str
    role: str          # "support" | "resistance"
    lo: float
    hi: float
    touches: int
    born: int          # bar time of the first pivot
    last_touch: int    # bar time of the latest merged pivot
    label: str = ""    # canonical 6-wall tag: H4.S3, H1.S2, M15.S1, M15.R1, H1.R2, H4.R3
    source: str = "fractal"  # fractal | flipped | swing | extreme | projected


def sma_atr(candles: list, period: int = ATR_PERIOD) -> list:
    """MT5's built-in iATR: a SIMPLE moving average of True Range (the
    terminal's ATR.mq5 seeds with mean(TR[1..period]) and then slides the
    window -- it is NOT Wilder smoothing). TR[0] = 0 like the terminal.
    None before index `period`. Exact reproducibility is the point: the EA
    reads iATR at a shift, this reads the same window over the same bars."""
    n = len(candles)
    out = [None] * n
    if period <= 0 or n <= period:
        return out
    tr = [0.0] * n
    for i in range(1, n):
        c, p = candles[i], candles[i - 1]
        tr[i] = max(c["h"], p["c"]) - min(c["l"], p["c"])
    s = sum(tr[1:period + 1])
    out[period] = s / period
    for i in range(period + 1, n):
        s += tr[i] - tr[i - period]
        out[i] = s / period
    return out


def resample(candles: list, sec: int, src_sec: int = SRC_SEC) -> list:
    """The replay engine's bucket rule (scripts/backtest.py::resample),
    re-implemented here so app code never imports the engine module:
    buckets are t // sec; open = first, h/l = extremes, close = last,
    volume summed; ONLY a trailing incomplete bucket is dropped. Pinned
    equal to the engine by test_resample_matches_the_replay_engine_rule."""
    if sec == src_sec:
        return list(candles)
    out, cur_b, off = [], None, None
    for x in candles:
        b = x["t"] // sec
        off = x["t"] % sec
        if b != cur_b:
            cur_b = b
            out.append({"t": b * sec, "o": x["o"], "h": x["h"], "l": x["l"],
                        "c": x["c"], "v": x["v"]})
        else:
            cur = out[-1]
            cur["h"] = max(cur["h"], x["h"])
            cur["l"] = min(cur["l"], x["l"])
            cur["c"] = x["c"]
            cur["v"] += x["v"]
    if out and off != sec - src_sec:
        out.pop()
    return out


def _distance(z: Zone, price: float) -> float:
    if z.lo <= price <= z.hi:
        return 0.0
    return min(abs(price - z.lo), abs(price - z.hi))


def _clamp(role: str, lo: float, hi: float, pivot: float, atr: float,
           min_height_atr: float, max_height_atr: float) -> tuple:
    min_h, max_h = min_height_atr * atr, max_height_atr * atr
    if hi - lo < min_h:
        lo, hi = pivot - min_h / 2, pivot + min_h / 2
    if hi - lo > max_h:
        if role == "resistance":
            lo = hi - max_h
        else:
            hi = lo + max_h
    return lo, hi


def _birth_or_merge(zones: list, tier: str, role: str, lo: float, hi: float,
                    pivot: float, t: int, atr: float, merge_atr: float,
                    min_height_atr: float, max_height_atr: float) -> None:
    lo, hi = _clamp(role, lo, hi, pivot, atr, min_height_atr, max_height_atr)
    merge_px = merge_atr * atr
    best, best_d = None, None
    for z in zones:                       # zones are sorted by born: ties -> oldest
        if z.role != role:
            continue
        d = _distance(z, pivot)
        if d <= merge_px and (best is None or d < best_d):
            best, best_d = z, d
    if best is None:
        zones.append(Zone(tier, role, lo, hi, 1, t, t))
        return
    nlo, nhi = min(best.lo, lo), max(best.hi, hi)
    max_h = max_height_atr * atr
    if nhi - nlo > max_h:
        if role == "resistance":
            nlo = nhi - max_h
        else:
            nhi = nlo + max_h
    best.lo, best.hi = nlo, nhi
    best.touches += 1
    best.last_touch = t


def _build_zones_core(candles: list, tier: str, *, wing: int = PIVOT_WING,
                      min_height_atr: float = MIN_HEIGHT_ATR,
                      max_height_atr: float = MAX_HEIGHT_ATR,
                      merge_atr: float = MERGE_ATR, break_atr: float = BREAK_ATR,
                      keep_per_role: int = KEEP_PER_ROLE,
                      atr_period: int = ATR_PERIOD) -> tuple[list, list, float]:
    """Core fractal state machine returning `(active_zones, flipped_zones, last_atr)`.

    In addition to active zones, records S/R polarity flips (broken resistance
    becomes candidate support; broken support becomes candidate resistance) so
    the 6-wall solidifier can retain real broken structure without disturbing
    the strict `build_zones()` contract.
    """
    n = len(candles)
    zones: list = []
    flipped: list = []
    last_atr = 0.0
    if wing < 1 or n < 2 * wing + 1:
        return zones, flipped, last_atr
    atr = sma_atr(candles, atr_period)
    highs = [c["h"] for c in candles]
    lows = [c["l"] for c in candles]
    for i in range(2 * wing, n):
        a = atr[i]
        if a is None or a <= 0:
            continue
        last_atr = a
        close = candles[i]["c"]
        # Prune flipped candidates invalidated in their new role
        flipped = [fz for fz in flipped if not (
            (fz.role == "resistance" and close > fz.hi + break_atr * a)
            or (fz.role == "support" and close < fz.lo - break_atr * a))]
        survivors = []
        for z in zones:
            broken_res = (z.role == "resistance" and close > z.hi + break_atr * a)
            broken_sup = (z.role == "support" and close < z.lo - break_atr * a)
            if broken_res:
                flipped.append(Zone(tier, "support", z.lo, z.hi, max(1, z.touches),
                                    z.born, candles[i]["t"], source="flipped"))
            elif broken_sup:
                flipped.append(Zone(tier, "resistance", z.lo, z.hi, max(1, z.touches),
                                    z.born, candles[i]["t"], source="flipped"))
            else:
                survivors.append(z)
        zones = survivors
        if len(flipped) > 24:
            flipped = flipped[-24:]
        j = i - wing
        bar = candles[j]
        wing_idx = [k for k in range(j - wing, j + wing + 1) if k != j]
        if all(highs[j] > highs[k] for k in wing_idx):
            _birth_or_merge(zones, tier, "resistance", max(bar["o"], bar["c"]),
                            bar["h"], bar["h"], bar["t"], a, merge_atr,
                            min_height_atr, max_height_atr)
        if all(lows[j] < lows[k] for k in wing_idx):
            _birth_or_merge(zones, tier, "support", bar["l"],
                            min(bar["o"], bar["c"]), bar["l"], bar["t"], a,
                            merge_atr, min_height_atr, max_height_atr)
        kept = []
        for role in ("resistance", "support"):
            same = [z for z in zones if z.role == role]
            same.sort(key=lambda z: (_distance(z, close), -z.touches, z.born))
            kept.extend(same[:keep_per_role])
        zones = sorted(kept, key=lambda z: (z.born, z.lo))
    return zones, flipped, last_atr


def build_zones(candles: list, tier: str, *, wing: int = PIVOT_WING,
                min_height_atr: float = MIN_HEIGHT_ATR,
                max_height_atr: float = MAX_HEIGHT_ATR,
                merge_atr: float = MERGE_ATR, break_atr: float = BREAK_ATR,
                keep_per_role: int = KEEP_PER_ROLE,
                atr_period: int = ATR_PERIOD) -> list:
    """Zones alive after the LAST candle in `candles` (all treated as
    closed bars -- callers drop a still-forming bar first). Per closed bar
    i, in this order: (1) death by close-through, (2) the pivot confirmed
    at i - wing births or merges, (3) keep the nearest `keep_per_role`
    zones per role, (4) sort by (born, lo). Same order in SrZones.mqh."""
    zones, _flipped, _atr = _build_zones_core(
        candles, tier, wing=wing, min_height_atr=min_height_atr,
        max_height_atr=max_height_atr, merge_atr=merge_atr,
        break_atr=break_atr, keep_per_role=keep_per_role, atr_period=atr_period,
    )
    return zones


def _estimate_tier_atr(rows: list, atr_val: float) -> float:
    if atr_val > 0:
        return atr_val
    if not rows:
        return 0.0
    atr_list = sma_atr(rows, ATR_PERIOD)
    for v in reversed(atr_list):
        if v is not None and v > 0:
            return float(v)
    sample = rows[-min(14, len(rows)):]
    ranges = [float(c["h"]) - float(c["l"]) for c in sample if float(c["h"]) > float(c["l"])]
    return (sum(ranges) / len(ranges)) if ranges else 0.0


def _edge_distance_valid(z: Zone, role: str, cur_price: float) -> float | None:
    """Return distance to live price if zone sits on the valid side (or contains price), else None."""
    if role == "resistance":
        if cur_price <= z.hi:
            return max(0.0, z.lo - cur_price)
        return None
    if cur_price >= z.lo:
        return max(0.0, cur_price - z.hi)
    return None


def _find_relaxed_swing_zone(rows: list, tier: str, role: str, cur_price: float,
                             atr: float, min_height_atr: float = MIN_HEIGHT_ATR,
                             max_height_atr: float = MAX_HEIGHT_ATR) -> Zone | None:
    """Layer 2: wing=2 non-strict (>= / <=) swing pivot scan catching double tops/bottoms
    and fresher turns strictly on the valid side of `cur_price`."""
    n = len(rows)
    w = 2
    if n < 2 * w + 1 or atr <= 0:
        return None
    best: Zone | None = None
    best_dist = float("inf")
    for j in range(n - w - 1, w - 1, -1):
        bar = rows[j]
        if role == "resistance":
            hi = float(bar["h"])
            if hi < cur_price:
                continue
            wing_vals = [float(rows[k]["h"]) for k in range(j - w, j + w + 1) if k != j]
            if not (all(hi >= v for v in wing_vals) and any(hi > v for v in wing_vals)):
                continue
            lo, hi_c = _clamp("resistance", max(float(bar["o"]), float(bar["c"])),
                              hi, hi, atr, min_height_atr, max_height_atr)
            cand = Zone(tier, "resistance", lo, hi_c, 1, int(bar["t"]), int(bar["t"]), source="swing")
            dist = max(0.0, lo - cur_price)
        else:
            lo = float(bar["l"])
            if lo > cur_price:
                continue
            wing_vals = [float(rows[k]["l"]) for k in range(j - w, j + w + 1) if k != j]
            if not (all(lo <= v for v in wing_vals) and any(lo < v for v in wing_vals)):
                continue
            lo_c, hi = _clamp("support", lo, min(float(bar["o"]), float(bar["c"])),
                              lo, atr, min_height_atr, max_height_atr)
            cand = Zone(tier, "support", lo_c, hi, 1, int(bar["t"]), int(bar["t"]), source="swing")
            dist = max(0.0, cur_price - hi)
        if dist < best_dist:
            best_dist = dist
            best = cand
    return best


def _find_extreme_zone(rows: list, tier: str, role: str, cur_price: float,
                       atr: float, min_height_atr: float = MIN_HEIGHT_ATR,
                       max_height_atr: float = MAX_HEIGHT_ATR) -> Zone | None:
    """Layer 3: nearest real candle wick extreme at least 0.25 ATR beyond `cur_price`."""
    if not rows or atr <= 0:
        return None
    min_sep = 0.25 * atr
    best_sep_bar = None
    best_sep_dist = float("inf")
    for bar in reversed(rows):
        if role == "resistance":
            px = float(bar["h"])
            if px <= cur_price:
                continue
            d = px - cur_price
        else:
            px = float(bar["l"])
            if px >= cur_price:
                continue
            d = cur_price - px
        if d >= min_sep and d < best_sep_dist:
            best_sep_dist = d
            best_sep_bar = bar
    chosen = best_sep_bar
    if chosen is None:
        return None
    if role == "resistance":
        hi = float(chosen["h"])
        lo, hi_c = _clamp("resistance", max(float(chosen["o"]), float(chosen["c"])),
                          hi, hi, atr, min_height_atr, max_height_atr)
        return Zone(tier, "resistance", lo, hi_c, 1, int(chosen["t"]), int(chosen["t"]), source="extreme")
    lo = float(chosen["l"])
    lo_c, hi = _clamp("support", lo, min(float(chosen["o"]), float(chosen["c"])),
                      lo, atr, min_height_atr, max_height_atr)
    return Zone(tier, "support", lo_c, hi, 1, int(chosen["t"]), int(chosen["t"]), source="extreme")


def _build_projected_zone(tier: str, role: str, anchor: float, atr: float,
                          ref_time: int) -> Zone:
    """Layer 4: guaranteed volatility-stepped wall in uncharted ATH/ATL territory."""
    step = 1.50 * atr
    thick = max(MIN_HEIGHT_ATR * atr, 0.20 * atr)
    if role == "resistance":
        hi = anchor + step
        lo = hi - thick
    else:
        lo = anchor - step
        hi = lo + thick
    return Zone(tier, role, lo, hi, 0, ref_time, ref_time, source="projected")


def solidify_six_walls(tier_candles: dict, cur_price: float | None = None, *,
                       min_height_atr: float = MIN_HEIGHT_ATR,
                       max_height_atr: float = MAX_HEIGHT_ATR) -> list:
    """Guarantee all 6 canonical walls (`H4.S3`, `H1.S2`, `M15.S1`, `M15.R1`,
    `H1.R2`, `H4.R3`) around `cur_price` via a 4-layer waterfall:
      1. Confirmed wing=3 fractal zones
      2. S/R polarity flips + relaxed wing=2 (>=/<=) swings
      3. Real candle structural extremes across lookback
      4. Volatility-stepped ATR projection (only in uncharted ATH/ATL)
    Twin of `CSrZoneSet::EnsureSixWalls` in `mt5/Include/iziWave/SrZones.mqh`.
    """
    per_tier_active: dict[str, list] = {}
    per_tier_flipped: dict[str, list] = {}
    per_tier_atr: dict[str, float] = {}
    ref_time = 0

    for tier in TIER_INNER_TO_OUTER:
        rows = list(tier_candles.get(tier) or [])[-LOOKBACK[tier]:]
        active, flipped, atr_val = _build_zones_core(
            rows, tier, min_height_atr=min_height_atr, max_height_atr=max_height_atr,
        )
        per_tier_active[tier] = active
        per_tier_flipped[tier] = flipped
        per_tier_atr[tier] = _estimate_tier_atr(rows, atr_val)
        if rows:
            ref_time = max(ref_time, int(rows[-1]["t"]))
            if cur_price is None or cur_price <= 0:
                cur_price = float(rows[-1]["c"])

    if cur_price is None or cur_price <= 0:
        return []

    # Fill missing tier ATR from neighboring tiers if a higher tier has < 15 bars
    if per_tier_atr["M15"] <= 0 and per_tier_atr["H1"] > 0:
        per_tier_atr["M15"] = per_tier_atr["H1"] / 2.0
    if per_tier_atr["H1"] <= 0 and per_tier_atr["M15"] > 0:
        per_tier_atr["H1"] = per_tier_atr["M15"] * 2.0
    if per_tier_atr["H4"] <= 0 and per_tier_atr["H1"] > 0:
        per_tier_atr["H4"] = per_tier_atr["H1"] * 2.0
    if per_tier_atr["M15"] <= 0 and per_tier_atr["H4"] > 0:
        per_tier_atr["M15"] = per_tier_atr["H4"] / 4.0
        per_tier_atr["H1"] = per_tier_atr["H4"] / 2.0

    if all(v <= 0 for v in per_tier_atr.values()):
        return []

    picked: dict[tuple[str, str], Zone] = {}
    for role in ("resistance", "support"):
        prev_edge = cur_price
        for tier in TIER_INNER_TO_OUTER:
            rows = list(tier_candles.get(tier) or [])[-LOOKBACK[tier]:]
            atr = per_tier_atr[tier]
            if atr <= 0:
                continue

            # Layer 1: nearest valid confirmed fractal zone
            l1_best = None
            l1_dist = float("inf")
            for z in per_tier_active[tier]:
                if z.role != role:
                    continue
                d = _edge_distance_valid(z, role, cur_price)
                if d is not None and (d < l1_dist or (d == l1_dist and l1_best is not None and z.touches > l1_best.touches)):
                    l1_dist = d
                    l1_best = z

            chosen = l1_best

            # Layer 2: Polarity flip + relaxed wing=2 (>=/<=) swing when missing
            # (or when an inner tier like M15 has its only L1 wall far away > 2.0 ATR)
            if chosen is None or (tier == "M15" and l1_dist > 2.0 * atr):
                l2_best = None
                l2_dist = float("inf")
                for fz in per_tier_flipped[tier]:
                    if fz.role != role:
                        continue
                    d = _edge_distance_valid(fz, role, cur_price)
                    if d is not None and d < l2_dist:
                        l2_dist = d
                        l2_best = fz
                sw = _find_relaxed_swing_zone(rows, tier, role, cur_price, atr,
                                              min_height_atr, max_height_atr)
                if sw is not None:
                    d_sw = _edge_distance_valid(sw, role, cur_price)
                    if d_sw is not None and d_sw < l2_dist:
                        l2_dist = d_sw
                        l2_best = sw
                if l2_best is not None and (chosen is None or l2_dist < l1_dist):
                    chosen = l2_best

            # Layer 3: Real candle structural extreme across lookback
            if chosen is None:
                chosen = _find_extreme_zone(rows, tier, role, cur_price, atr,
                                            min_height_atr, max_height_atr)

            # Layer 4: Uncharted ATH/ATL ATR projection (never empty)
            if chosen is None:
                anchor = max(cur_price, prev_edge) if role == "resistance" else min(cur_price, prev_edge)
                chosen = _build_projected_zone(tier, role, anchor, atr, ref_time)

            chosen.label = wall_label(tier, role)
            picked[(tier, role)] = chosen
            if chosen not in per_tier_active[tier]:
                per_tier_active[tier].append(chosen)
            prev_edge = chosen.hi if role == "resistance" else chosen.lo

    out: list = []
    for tier in TIER_ORDER:
        out.extend(per_tier_active[tier])
    return out


def zone_dicts(zones: list) -> list:
    return [asdict(z) for z in zones]


def sr_verdict(zones: list, direction: str, entry: float, room: float,
               tiers=TIER_ORDER) -> tuple:
    """Report-only verdict behind an entry (spec 'Strategy hook'):
    1 = clear, 0 = a wall -- the entry sits INSIDE an opposing zone, or the
    nearest opposing zone's near edge is within `room` (absolute price)
    ahead of it. BUY looks at resistance above, SELL at support below.
    The tier returned is the STRONGEST wall (H4 > H1 > M15), '' when clear."""
    walls = set()
    for zn in zones:
        if zn.tier not in tiers:
            continue
        if direction == "BUY" and zn.role == "resistance":
            if zn.lo - room <= entry <= zn.hi + room:
                walls.add(zn.tier)
        elif direction == "SELL" and zn.role == "support":
            if zn.lo - room <= entry <= zn.hi + room:
                walls.add(zn.tier)
    if not walls:
        return 1, ""
    for t in TIER_ORDER:
        if t in walls:
            return 0, t
    return 0, sorted(walls)[0]


def zones_from_m5(m5_rows: list) -> list:
    """All three tiers from one M5 history (the candles table / the replay
    feed). Each tier sees at most its LOOKBACK bars of resampled history."""
    zones: list = []
    for tier in TIER_ORDER:
        rows = resample(m5_rows, TIER_SEC[tier])[-LOOKBACK[tier]:]
        zones.extend(build_zones(rows, tier))
    return zones


def zones_from_m15(m15_rows: list) -> list:
    """All three tiers from one M15 history (for M15 lanes like iziGold15
    and iziBit15 when M15 is the active series)."""
    zones: list = []
    for tier in TIER_ORDER:
        rows = resample(m15_rows, TIER_SEC[tier], src_sec=900)[-LOOKBACK[tier]:]
        zones.extend(build_zones(rows, tier))
    return zones


def solidified_zones_from_m5(m5_rows: list) -> list:
    """All three tiers with guaranteed 6 canonical walls from M5 history."""
    if len(m5_rows) < ATR_PERIOD + 2 * PIVOT_WING + 1:
        return []
    tier_candles = {
        tier: resample(m5_rows, TIER_SEC[tier])[-LOOKBACK[tier]:]
        for tier in TIER_ORDER
    }
    return solidify_six_walls(tier_candles, cur_price=float(m5_rows[-1]["c"]))


def solidified_zones_from_m15(m15_rows: list) -> list:
    """All three tiers with guaranteed 6 canonical walls from M15 history."""
    if len(m15_rows) < ATR_PERIOD + 2 * PIVOT_WING + 1:
        return []
    tier_candles = {
        tier: resample(m15_rows, TIER_SEC[tier], src_sec=900)[-LOOKBACK[tier]:]
        for tier in TIER_ORDER
    }
    return solidify_six_walls(tier_candles, cur_price=float(m15_rows[-1]["c"]))


def solidified_zones_from_rings(candles_by_tf: dict) -> list:
    """All three tiers with guaranteed 6 canonical walls from mini-app rings."""
    tier_candles = {
        tier: list(candles_by_tf.get(tier) or [])[:-1][-LOOKBACK[tier]:]
        for tier in TIER_ORDER
    }
    if all(len(v) < ATR_PERIOD + 2 * PIVOT_WING + 1 for v in tier_candles.values()):
        return []
    cur_price = None
    for tf in ("M15", "H1", "H4"):
        raw = candles_by_tf.get(tf) or []
        if raw:
            cur_price = float(raw[-1]["c"])
            break
    return solidify_six_walls(tier_candles, cur_price=cur_price)


def zones_from_rings(candles_by_tf: dict) -> list:
    """All three tiers from the mini-app's per-TF ring buffers. The LAST
    row of each ring is the still-forming bar (the bridge re-sends it on
    every tick), so it is dropped before building."""
    zones: list = []
    for tier in TIER_ORDER:
        rows = list(candles_by_tf.get(tier) or [])[:-1][-LOOKBACK[tier]:]
        zones.extend(build_zones(rows, tier))
    return zones


def _normalize_rows(candles: list) -> list:
    out = []
    for c in candles:
        if isinstance(c, dict):
            out.append(c)
        else:
            out.append({"t": int(c.t), "o": float(c.o), "h": float(c.h),
                        "l": float(c.l), "c": float(c.c),
                        "v": float(getattr(c, "v", 0.0))})
    return out


def sr_zones_from_db(db, cache: dict, symbol: str | None = None,
                     candles: list | None = None) -> list:
    """Zones (as dicts) from the persistent candles table. When `symbol` is
    omitted, preserves the original M5-only contract over `latest_candle_series()`.
    When `symbol` is provided (e.g. 'XAUUSD' or 'BTCUSD' on the dashboard or
    Telegram snapshots), resolves M5 or M15 rows for that symbol so both
    iziGold and iziBit render full H4/H1/M15 S/R walls."""
    try:
        if symbol is None and candles is None:
            series = db.latest_candle_series()
            if not series or series[1] != "M5":
                return []
            rows = db.get_candles(series[0], "M5", limit=M5_ROWS_FOR_ZONES)
            if not rows:
                return []
            newest = rows[-1]["t"]
            if cache.get("t") == newest and "zones" in cache:
                return cache["zones"]
            zones = zone_dicts(solidified_zones_from_m5(rows))
            cache["t"], cache["zones"] = newest, zones
            return zones

        sym = (symbol or "XAUUSD").upper()
        m5_rows = db.get_candles(sym, "M5", limit=M5_ROWS_FOR_ZONES) or []
        m15_rows = db.get_candles(sym, "M15", limit=max(4900, M5_ROWS_FOR_ZONES // 3)) or []
        if candles:
            norm = _normalize_rows(candles)
            if len(norm) >= 2:
                dt = norm[1]["t"] - norm[0]["t"]
                if dt == 300 and len(norm) > len(m5_rows):
                    m5_rows = norm
                elif dt == 900 and len(norm) > len(m15_rows):
                    m15_rows = norm

        m5_last = m5_rows[-1]["t"] if m5_rows else 0
        m15_last = m15_rows[-1]["t"] if m15_rows else 0
        use_m15 = (len(m15_rows) >= 30 and (m15_last >= m5_last or len(m5_rows) < 60))
        rows = m15_rows if use_m15 else m5_rows
        tf_key = "M15" if use_m15 else "M5"
        if not rows:
            return []
        newest = rows[-1]["t"]
        ckey = f"{sym}_{tf_key}"
        cached = cache.get(ckey)
        if isinstance(cached, dict) and cached.get("t") == newest and "zones" in cached:
            return cached["zones"]
        zones = zone_dicts(solidified_zones_from_m15(rows) if use_m15 else solidified_zones_from_m5(rows))
        cache[ckey] = {"t": newest, "zones": zones}
        return zones
    except Exception:
        return []
