"""Chart-overlay indicators for render.py.

Pure functions over candle lists -- no MT5/MQL5 dependency, no I/O. Used to
paint the same HalfTrend + EMA context lines on the rendered trade PNGs that
the EA paints live on the MT5 chart (see
mt5/Include/iziWave/Strategies/HalfTrendEma.mqh). Display-only: nothing
here feeds back into signal logic.
"""

from __future__ import annotations


def ema(closes: list[float], period: int) -> list[float | None]:
    """Standard EMA, seeded with the SMA of the first `period` closes.

    Returns a list the same length as `closes`. The first `period - 1`
    positions are None (not enough data to seed yet); index `period - 1`
    onward holds the EMA value. Handles short/degenerate input by returning
    all-None rather than raising.
    """
    n = len(closes)
    if period <= 0 or n < period:
        return [None] * n

    k = 2.0 / (period + 1.0)
    out: list[float | None] = [None] * (period - 1)
    sma = sum(closes[:period]) / period
    out.append(sma)
    prev = sma
    for i in range(period, n):
        prev = closes[i] * k + prev * (1.0 - k)
        out.append(prev)
    return out


def bollinger(
    closes: list[float], period: int = 20, dev: float = 2.0
) -> tuple[list[float | None], list[float | None], list[float | None]]:
    """Bollinger Bands: SMA basis with +/- `dev` standard deviations.

    Returns `(upper, mid, lower)`, each the same length as `closes`. The
    first `period - 1` positions are None (not enough data to seed yet).
    Uses the population standard deviation (ddof=0) over each rolling
    window, matching the common charting-platform convention. Handles
    short/degenerate input by returning all-None rather than raising.
    """
    n = len(closes)
    if period <= 0 or n < period:
        return [None] * n, [None] * n, [None] * n

    upper: list[float | None] = [None] * (period - 1)
    mid: list[float | None] = [None] * (period - 1)
    lower: list[float | None] = [None] * (period - 1)
    for i in range(period - 1, n):
        window = closes[i - period + 1: i + 1]
        m = sum(window) / period
        variance = sum((x - m) ** 2 for x in window) / period
        sd = variance ** 0.5
        mid.append(m)
        upper.append(m + dev * sd)
        lower.append(m - dev * sd)
    return upper, mid, lower


def halftrend(
    candles,
    amplitude: int = 4,
    ema_gate_period: int = 0,
    ema_gate_max_bars: int = 4,
    bar_weight: float = 0.5,
) -> list[tuple[float, int] | None]:
    """Python port of CHalfTrendEmaStrategy::ProcessClosedBar (see
    mt5/Include/iziWave/Strategies/HalfTrendEma.mqh).

    When ``ema_gate_period > 0`` (Version C), mirrors the EA's EMA50 +
    max-bars safety cap continuous-wave gate: raw HalfTrend counter-flips are
    parked while price closes on the old wave's side of the EMA for at most
    ``ema_gate_max_bars`` closed bars; confirming on EMA cross or bar
    ``ema_gate_max_bars + 1``. Default ``ema_gate_period=0`` keeps raw HalfTrend.
    """
    n = len(candles)
    out: list[tuple[float, int] | None] = [None] * n
    if amplitude <= 0:
        return out

    p_start = amplitude  # first p with a full window AND a valid p-1
    if n <= p_start:
        return out

    ema_vals = ema([c.c for c in candles], ema_gate_period) if ema_gate_period > 0 else None

    raw_trend = -1
    eff_trend = -1  # -1 = not yet seeded, mirrors m_trend
    next_trend = 0
    max_low_price = 0.0
    min_high_price = 0.0
    pending_flip = False
    pending_bars = 0
    pending_touched_ema = False
    eff_ht = 0.0

    for p in range(p_start, n):
        window = candles[p - amplitude + 1: p + 1]
        highs = [c.h for c in window]
        lows = [c.l for c in window]
        high_price = max(highs)
        low_price = min(lows)
        if amplitude == 2 and abs(bar_weight - 0.5) > 1e-6:
            w = max(0.5, min(1.0, float(bar_weight)))
            highma = (1.0 - w) * highs[0] + w * highs[1]
            lowma = (1.0 - w) * lows[0] + w * lows[1]
        else:
            highma = sum(highs) / amplitude
            lowma = sum(lows) / amplitude

        bar_open = getattr(candles[p], "o", candles[p].c)
        bar_high = candles[p].h
        bar_low = candles[p].l
        close = candles[p].c
        prev_low = candles[p - 1].l
        prev_high = candles[p - 1].h

        prev_eff_trend = eff_trend
        if raw_trend < 0:  # seed on the very first processed bar
            raw_trend = 0
            eff_trend = 0
            prev_eff_trend = 0
            next_trend = 0
            max_low_price = prev_low
            min_high_price = prev_high
            eff_ht = max_low_price

        if next_trend == 1:
            max_low_price = max(low_price, max_low_price)
            if highma < max_low_price and close < prev_low:
                raw_trend = 1
                next_trend = 0
                min_high_price = high_price
        else:
            min_high_price = min(high_price, min_high_price)
            if lowma > min_high_price and close > prev_high:
                raw_trend = 0
                next_trend = 1
                max_low_price = low_price

        if ema_vals is not None and raw_trend != eff_trend:
            ev = ema_vals[p]
            full_body_cross = (ev is None) or (
                (raw_trend == 0 and bar_open > ev and close > ev)
                or (raw_trend == 1 and bar_open < ev and close < ev)
            )
            bar_touched_ema = (ev is not None) and (
                (raw_trend == 0 and bar_high >= ev)
                or (raw_trend == 1 and bar_low <= ev)
            )
            if not pending_flip:
                pending_bars = 1
                pending_touched_ema = bar_touched_ema
            else:
                pending_bars += 1
                if bar_touched_ema:
                    pending_touched_ema = True
            if full_body_cross or (pending_bars > ema_gate_max_bars and not pending_touched_ema):
                eff_trend = raw_trend
                pending_flip = False
                pending_bars = 0
                pending_touched_ema = False
            else:
                pending_flip = True
        else:
            pending_flip = False
            pending_bars = 0
            pending_touched_ema = False
            if ema_vals is None:
                eff_trend = raw_trend

        if ema_vals is None:
            eff_ht = max_low_price if eff_trend == 0 else min_high_price
        elif eff_trend != prev_eff_trend:
            eff_ht = low_price if eff_trend == 0 else high_price
        elif eff_trend == 0:
            eff_ht = max(eff_ht, low_price) if eff_ht > 0.0 else low_price
        else:
            eff_ht = min(eff_ht, high_price) if eff_ht > 0.0 else high_price
        out[p] = (eff_ht, eff_trend)

    return out


def rsi(closes: list[float], period: int = 14) -> list[float | None]:
    """Wilder's RSI (matches MT5's iRSI): seed with the simple average of
    the first `period` gains/losses, then Wilder-smooth. Same length as
    `closes`; the first `period` positions are None. Flat tape (no gains
    AND no losses) reads 50; all-gains reads 100, all-losses 0. Short or
    degenerate input degrades to all-None. Added 2026-09-02 for the
    replay filter study — reporting/replay only, never in the EA."""
    n = len(closes)
    if period <= 0 or n <= period:
        return [None] * n
    gains = [0.0] * n
    losses = [0.0] * n
    for i in range(1, n):
        d = closes[i] - closes[i - 1]
        if d >= 0:
            gains[i] = d
        else:
            losses[i] = -d
    out: list[float | None] = [None] * period
    ag = sum(gains[1:period + 1]) / period
    al = sum(losses[1:period + 1]) / period

    def _rsi_val(g, l):
        if l == 0.0:
            return 50.0 if g == 0.0 else 100.0
        return 100.0 - 100.0 / (1.0 + g / l)

    out.append(_rsi_val(ag, al))
    for i in range(period + 1, n):
        ag = (ag * (period - 1) + gains[i]) / period
        al = (al * (period - 1) + losses[i]) / period
        out.append(_rsi_val(ag, al))
    return out


def macd(closes: list[float], fast: int = 12, slow: int = 26,
         signal_period: int = 9) -> tuple:
    """Classic MACD: line = EMA(fast) − EMA(slow), signal = EMA(signal_period)
    of the line, histogram = line − signal. Three lists, each the same
    length as `closes`, None during warm-up. NOTE MT5's built-in MACD
    draws an SMA signal line instead of an EMA one — this is the classic
    (TradingView/textbook) form, used only by the replay/reporting side."""
    n = len(closes)
    e_fast, e_slow = ema(closes, fast), ema(closes, slow)
    line: list[float | None] = [
        (e_fast[i] - e_slow[i]) if e_slow[i] is not None else None
        for i in range(n)]
    defined = [v for v in line if v is not None]
    sig_defined = ema(defined, signal_period)
    signal: list[float | None] = [None] * n
    j = 0
    for i in range(n):
        if line[i] is not None:
            signal[i] = sig_defined[j]
            j += 1
    hist: list[float | None] = [
        (line[i] - signal[i]) if signal[i] is not None else None
        for i in range(n)]
    return line, signal, hist


def _round_val(value, digits: int = 2):
    try:
        if value is None:
            return None
        return round(float(value), digits)
    except (TypeError, ValueError):
        return None


def compute_volume_profile(candles, num_bins: int = 28, value_area_pct: float = 0.70) -> dict:
    """Computes Volume Profile: Point of Control (POC), Value Area (VAH, VAL),
    and relative positioning for the current price."""
    try:
        if not candles or len(candles) < 20:
            return {}
        highs = [float(c.h) for c in candles]
        lows = [float(c.l) for c in candles]

        min_p = min(lows)
        max_p = max(highs)
        if max_p <= min_p:
            return {}

        bin_size = (max_p - min_p) / num_bins
        if bin_size <= 0:
            return {}

        bins = [0.0] * num_bins
        buy_bins = [0.0] * num_bins
        sell_bins = [0.0] * num_bins
        total_vol = 0.0

        for c in candles:
            h = float(c.h)
            l = float(c.l)
            o = float(c.o)
            cl = float(c.c)
            v = float(getattr(c, "v", 1.0) or 1.0)
            if v <= 0:
                v = 1.0
            total_vol += v
            is_buy = (cl >= o)
            start_b = max(0, min(num_bins - 1, int((l - min_p) / bin_size)))
            end_b = max(0, min(num_bins - 1, int((h - min_p) / bin_size)))
            span = max(1, end_b - start_b + 1)
            vol_per_b = v / span
            for b in range(start_b, end_b + 1):
                bins[b] += vol_per_b
                if is_buy:
                    buy_bins[b] += vol_per_b
                else:
                    sell_bins[b] += vol_per_b

        if total_vol <= 0:
            return {}

        poc_idx = max(range(num_bins), key=lambda i: bins[i])
        poc_price = min_p + (poc_idx + 0.5) * bin_size

        target_vol = total_vol * value_area_pct
        cur_vol = bins[poc_idx]
        low_idx, high_idx = poc_idx, poc_idx

        while cur_vol < target_vol and (low_idx > 0 or high_idx < num_bins - 1):
            next_low_vol = bins[low_idx - 1] if low_idx > 0 else -1.0
            next_high_vol = bins[high_idx + 1] if high_idx < num_bins - 1 else -1.0

            if next_high_vol >= next_low_vol and high_idx < num_bins - 1:
                high_idx += 1
                cur_vol += bins[high_idx]
            elif low_idx > 0:
                low_idx -= 1
                cur_vol += bins[low_idx]
            else:
                break

        val_price = min_p + low_idx * bin_size
        vah_price = min_p + (high_idx + 1) * bin_size

        curr_price = float(candles[-1].c)
        if curr_price > vah_price:
            location = "above_vah"
        elif curr_price < val_price:
            location = "below_val"
        elif abs(curr_price - poc_price) <= bin_size * 1.5:
            location = "at_poc"
        else:
            location = "inside_value_area"

        bin_list = []
        max_b_vol = max(bins) if bins else 1.0
        for b_i in range(num_bins):
            b_low = min_p + b_i * bin_size
            b_high = b_low + bin_size
            b_tot = bins[b_i]
            b_buy = buy_bins[b_i]
            b_sell = sell_bins[b_i]
            tot_ratio = (b_tot / max_b_vol) if max_b_vol > 0 else 0.0
            buy_ratio = (b_buy / b_tot) if b_tot > 0 else 0.5
            bin_list.append({
                "price": _round_val(b_low + bin_size * 0.5),
                "low": _round_val(b_low),
                "high": _round_val(b_high),
                "vol": _round_val(b_tot, 1),
                "buy_vol": _round_val(b_buy, 1),
                "sell_vol": _round_val(b_sell, 1),
                "pct": _round_val(tot_ratio, 3),
                "buy_pct": _round_val(tot_ratio * buy_ratio, 3),
                "sell_pct": _round_val(tot_ratio * (1.0 - buy_ratio), 3),
                "in_va": (low_idx <= b_i <= high_idx),
                "is_poc": (b_i == poc_idx),
            })

        return {
            "poc": _round_val(poc_price),
            "vah": _round_val(vah_price),
            "val": _round_val(val_price),
            "poc_bin": poc_idx,
            "price_vs_poc": _round_val(curr_price - poc_price),
            "location": location,
            "bins": bin_list,
        }
    except Exception:
        return {}
