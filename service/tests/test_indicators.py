from app.indicators import bollinger, ema, halftrend
from tests.fixtures import trend_candles


def test_ema_of_constant_series_is_constant():
    closes = [100.0] * 30
    result = ema(closes, 9)
    settled = [v for v in result if v is not None]
    assert len(settled) == 30 - 9 + 1
    assert all(abs(v - 100.0) < 1e-9 for v in settled)


def test_ema_warmup_prefix_is_none():
    closes = [float(i) for i in range(20)]
    result = ema(closes, 9)
    assert result[:8] == [None] * 8
    assert result[8] is not None


def test_ema_handles_short_input_without_raising():
    assert ema([], 9) == []
    assert ema([1.0, 2.0], 9) == [None, None]


def test_ema_handles_bad_period_without_raising():
    assert ema([1.0, 2.0, 3.0], 0) == [None, None, None]
    assert ema([1.0, 2.0, 3.0], -5) == [None, None, None]


def test_halftrend_on_rising_data_is_mostly_up_and_below_closes():
    candles = trend_candles(200)
    result = halftrend(candles, amplitude=4)

    settled = [(i, v) for i, v in enumerate(result) if v is not None]
    assert len(settled) > 150

    trends = [trend for _, (line, trend) in settled]
    up_fraction = trends.count(0) / len(trends)
    assert up_fraction > 0.9  # steadily rising data should stay in the up state

    for i, (line, trend) in settled:
        assert line <= candles[i].c + 1e-9


def test_halftrend_handles_short_input_without_raising():
    assert halftrend([], amplitude=4) == []
    short = trend_candles(3)
    result = halftrend(short, amplitude=4)
    assert len(result) == 3
    assert all(v is None for v in result)


def test_halftrend_handles_bad_amplitude_without_raising():
    candles = trend_candles(20)
    result = halftrend(candles, amplitude=0)
    assert result == [None] * 20


def test_bollinger_of_constant_series_has_upper_equal_mid_equal_lower():
    closes = [100.0] * 30
    upper, mid, lower = bollinger(closes, period=20, dev=2.0)
    settled = [(u, m, l) for u, m, l in zip(upper, mid, lower) if m is not None]
    assert len(settled) == 30 - 20 + 1
    assert all(abs(u - 100.0) < 1e-9 and abs(l - 100.0) < 1e-9 and abs(m - 100.0) < 1e-9
               for u, m, l in settled)


def test_bollinger_warmup_prefix_is_none():
    closes = [float(i) for i in range(25)]
    upper, mid, lower = bollinger(closes, period=20, dev=2.0)
    assert upper[:19] == [None] * 19 and mid[:19] == [None] * 19 and lower[:19] == [None] * 19
    assert upper[19] is not None and mid[19] is not None and lower[19] is not None


def test_bollinger_handles_short_input_without_raising():
    assert bollinger([], period=20) == ([], [], [])
    upper, mid, lower = bollinger([1.0, 2.0], period=20)
    assert upper == [None, None] and mid == [None, None] and lower == [None, None]


def test_bollinger_handles_bad_period_without_raising():
    upper, mid, lower = bollinger([1.0, 2.0, 3.0], period=0)
    assert upper == [None] * 3 and mid == [None] * 3 and lower == [None] * 3


def test_halftrend_ema50_gate_and_4bar_cap():
    """Verify Version C gate:
    1. A fake counter-flip lasting <= 4 bars below EMA50 keeps eff_trend unchanged.
    2. A counter-flip closing across EMA50 confirms immediately.
    3. A counter-flip lasting 5 bars (> 4) confirms on bar 5 via safety cap.
    """
    from types import SimpleNamespace

    def bar(o, h, l, c):
        return SimpleNamespace(o=o, h=h, l=l, c=c)

    # Start flat around 200, arm HalfTrend UP cleanly, then fall well below EMA50 (~200 -> ~111)
    candles = [bar(200.0, 201.0, 199.0, 200.0) for _ in range(52)]
    candles += [
        bar(201.0, 203.0, 200.5, 202.5),
        bar(202.5, 205.0, 202.0, 204.5),
        bar(204.5, 207.0, 204.0, 206.5),
    ]
    for k in range(25):
        px = 195.0 - k * 3.5  # ends near 111 while EMA50 stays ~166
        candles.append(bar(px + 1.0, px + 1.5, px - 0.5, px))

    raw_down = halftrend(candles, amplitude=2, ema_gate_period=0)
    assert raw_down[-1][1] == 1  # downtrend active

    # Case 1: 3-bar fake flip well below EMA50 (~166) that drops back down -> bypassed!
    fake_bounce = candles + [
        bar(111.0, 120.0, 111.0, 119.5),
        bar(119.5, 126.0, 119.0, 125.0),
        bar(125.0, 128.0, 124.0, 127.0),  # raw flips UP (pending 1/4)
        bar(127.0, 127.5, 124.0, 125.0),  # pending 2/4
        bar(125.0, 125.0, 110.0, 111.0),  # pending 3/4, then drops back down
        bar(111.0, 112.0, 105.0, 106.0),  # raw snaps back DOWN -> bypassed
    ]
    raw_fb = halftrend(fake_bounce, amplitude=2, ema_gate_period=0)
    gated_fb = halftrend(fake_bounce, amplitude=2, ema_gate_period=50, ema_gate_max_bars=4)
    assert any(x[1] == 0 for x in raw_fb[-6:] if x is not None), "raw HalfTrend should flip UP on bounce"
    assert all(x[1] == 1 for x in gated_fb[-6:] if x is not None), "EMA50 gate must stay continuously DOWN"

    # Case 2: 5-bar sustained move still below EMA50 confirms on bar 5 (> 4) via safety cap
    sustained = candles + [
        bar(111.0, 120.0, 111.0, 119.5),
        bar(119.5, 126.0, 119.0, 125.0),
        bar(125.0, 128.0, 124.0, 127.0),  # pending 1/4
        bar(127.0, 130.0, 126.0, 129.0),  # pending 2/4
        bar(129.0, 132.0, 128.0, 131.0),  # pending 3/4
        bar(131.0, 134.0, 130.0, 133.0),  # pending 4/4
        bar(133.0, 136.0, 132.0, 135.0),  # bar 5 -> confirmed UP
    ]
    gated_cap = halftrend(sustained, amplitude=2, ema_gate_period=50, ema_gate_max_bars=4)
    assert [x[1] for x in gated_cap[-5:]] == [1, 1, 1, 1, 0], "5th counter bar must confirm via 4-bar safety cap"

    # Case 3: Crossover bar straddling EMA50 waits; full-body candle (open & close > EMA50) confirms immediately
    spike = candles + [
        bar(111.0, 120.0, 111.0, 119.5),
        bar(119.5, 126.0, 119.0, 125.0),
        bar(125.0, 195.0, 124.0, 190.0),  # opened below EMA50 (~166) -> stays parked (no wick/crossover flip)
        bar(190.0, 196.0, 189.0, 194.0),  # full candle above EMA50 -> confirms BUY
    ]
    gated_cross = halftrend(spike, amplitude=2, ema_gate_period=50, ema_gate_max_bars=4)
    assert gated_cross[-2][1] == 1, "Crossover candle straddling EMA50 must remain parked"
    assert gated_cross[-1][1] == 0, "Full-body candle above EMA50 must confirm BUY immediately"

    # Case 4: EMA50 wick rejection blocks the 4-bar cap (stays continuously DOWN on bar 5+)
    wick_reject = candles + [
        bar(111.0, 120.0, 111.0, 119.5),
        bar(119.5, 126.0, 119.0, 125.0),
        bar(125.0, 128.0, 124.0, 127.0),  # bar 1 (raw UP)
        bar(127.0, 175.0, 126.0, 130.0),  # bar 2 wicks above EMA50 (~166) and fails back below!
        bar(130.0, 133.0, 129.0, 132.0),  # bar 3
        bar(132.0, 135.0, 131.0, 134.0),  # bar 4
        bar(134.0, 137.0, 133.0, 136.0),  # bar 5 -> 4-bar cap locked because EMA50 was wicked!
    ]
    gated_wick = halftrend(wick_reject, amplitude=2, ema_gate_period=50, ema_gate_max_bars=4)
    assert all(x[1] == 1 for x in gated_wick[-5:] if x is not None), "EMA50 wick rejection must lock 4-bar cap"

    # Case 5: Spike-free monotonic staircase invariant across all 4 gated series
    for label, series, ht in (
        ("fake_bounce", fake_bounce, gated_fb),
        ("sustained", sustained, gated_cap),
        ("spike", spike, gated_cross),
        ("wick_reject", wick_reject, gated_wick),
    ):
        for i in range(1, len(ht)):
            if ht[i] is None or ht[i - 1] is None:
                continue
            v_prev, t_prev = ht[i - 1]
            v_cur, t_cur = ht[i]
            if t_cur != t_prev:
                if t_cur == 0:
                    assert v_cur <= series[i].l + 1e-9, f"{label}[{i}] BLUE flip must start <= low"
                else:
                    assert v_cur >= series[i].h - 1e-9, f"{label}[{i}] RED flip must start >= high"
            elif t_cur == 0:
                assert v_cur >= v_prev - 1e-9, f"{label}[{i}] BLUE must never step down (spike)"
            else:
                assert v_cur <= v_prev + 1e-9, f"{label}[{i}] RED must never step up (spike)"
