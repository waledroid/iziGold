#!/usr/bin/env python3
"""Head-to-Head Backtest Comparison:
Current Model (main: Fast-Track >=1.0 ATR + 1-Bar Strict Waiting Window)
vs.
New labBot Model (Immediate 0.02 / 0.01 Micro Lot Flip Entry + 3-Past-Candles & 2-Future-Events Trade Model Selector:
  Model A = Pyramiding / Trend Expansion (with Breakeven / Lagging Stop Ratchet on Adds)
  Model B = Non-Pyramiding / Locked Probe + Early Defense on Wrong-Side EMA50
)
Also replays the live Nov 1–2, 2026 BTCUSD M15 candles from /data/xau_assistant.db
to show the exact difference on the 01-11-2026 20:30/20:45 HalfTrend flip!
"""
import datetime
import json
import os
import subprocess
import numpy as np


def calculate_atr(candles, period=14):
    highs = np.array([c["h"] for c in candles], dtype=float)
    lows = np.array([c["l"] for c in candles], dtype=float)
    closes = np.array([c["c"] for c in candles], dtype=float)
    n = len(candles)
    tr = np.zeros(n)
    tr[0] = highs[0] - lows[0]
    for i in range(1, n):
        tr[i] = max(
            highs[i] - lows[i],
            abs(highs[i] - closes[i - 1]),
            abs(lows[i] - closes[i - 1]),
        )
    atr = np.zeros(n)
    atr[period - 1] = np.mean(tr[:period])
    for i in range(period, n):
        atr[i] = (atr[i - 1] * (period - 1) + tr[i]) / period
    return atr


def calculate_ema(values, period):
    n = len(values)
    ema = np.zeros(n)
    alpha = 2.0 / (period + 1)
    ema[0] = values[0]
    for i in range(1, n):
        ema[i] = alpha * values[i] + (1.0 - alpha) * ema[i - 1]
    return ema


def calculate_adx(candles, period=14):
    n = len(candles)
    highs = np.array([c["h"] for c in candles], dtype=float)
    lows = np.array([c["l"] for c in candles], dtype=float)
    closes = np.array([c["c"] for c in candles], dtype=float)
    tr = np.zeros(n)
    plus_dm = np.zeros(n)
    minus_dm = np.zeros(n)
    for i in range(1, n):
        up = highs[i] - highs[i - 1]
        down = lows[i - 1] - lows[i]
        plus_dm[i] = up if (up > down and up > 0) else 0.0
        minus_dm[i] = down if (down > up and down > 0) else 0.0
        tr[i] = max(
            highs[i] - lows[i],
            abs(highs[i] - closes[i - 1]),
            abs(lows[i] - closes[i - 1]),
        )
    atr_s = np.zeros(n)
    pdi_s = np.zeros(n)
    mdi_s = np.zeros(n)
    if n <= period:
        return np.zeros(n)
    atr_s[period] = np.sum(tr[1 : period + 1])
    pdi_s[period] = np.sum(plus_dm[1 : period + 1])
    mdi_s[period] = np.sum(minus_dm[1 : period + 1])
    dx = np.zeros(n)
    for i in range(period + 1, n):
        atr_s[i] = atr_s[i - 1] - (atr_s[i - 1] / period) + tr[i]
        pdi_s[i] = pdi_s[i - 1] - (pdi_s[i - 1] / period) + plus_dm[i]
        mdi_s[i] = mdi_s[i - 1] - (mdi_s[i - 1] / period) + minus_dm[i]
        pdi = 100.0 * (pdi_s[i] / atr_s[i]) if atr_s[i] > 0 else 0.0
        mdi = 100.0 * (mdi_s[i] / atr_s[i]) if atr_s[i] > 0 else 0.0
        dsum = pdi + mdi
        dx[i] = 100.0 * (abs(pdi - mdi) / dsum) if dsum > 0 else 0.0
    adx = np.zeros(n)
    s = 2 * period
    if s < n:
        adx[s] = np.mean(dx[period + 1 : s + 1])
        for i in range(s + 1, n):
            adx[i] = (adx[i - 1] * (period - 1) + dx[i]) / period
    return adx


def calculate_halftrend(candles, amplitude=4):
    """Exact match to CHalfTrendEmaStrategy::ProcessClosedBar in HalfTrendEma.mqh."""
    n = len(candles)
    highs = np.array([c["h"] for c in candles], dtype=float)
    lows = np.array([c["l"] for c in candles], dtype=float)
    closes = np.array([c["c"] for c in candles], dtype=float)
    trend = np.zeros(n, dtype=int)
    cur_trend = 0
    next_trend = 0
    max_low_price = lows[amplitude - 1] if n > amplitude else 0.0
    min_high_price = highs[amplitude - 1] if n > amplitude else 0.0
    for i in range(amplitude, n):
        hi_win = highs[i - amplitude + 1 : i + 1]
        lo_win = lows[i - amplitude + 1 : i + 1]
        high_price = float(np.max(hi_win))
        low_price = float(np.min(lo_win))
        highma = float(np.mean(hi_win))
        lowma = float(np.mean(lo_win))
        if next_trend == 1:
            max_low_price = max(low_price, max_low_price)
            if highma < max_low_price and closes[i] < lows[i - 1]:
                cur_trend = 1
                next_trend = 0
                min_high_price = high_price
        else:
            min_high_price = min(high_price, min_high_price)
            if lowma > min_high_price and closes[i] > highs[i - 1]:
                cur_trend = 0
                next_trend = 1
                max_low_price = low_price
        trend[i] = cur_trend
    return trend


def resample(candles, sec=900):
    res = []
    bucket = []
    for c in candles:
        t = c.get("t", c.get("bar_time"))
        bucket.append(c)
        if (t + 300) % sec == 0 or len(bucket) == (sec // 300):
            res.append(
                {
                    "t": bucket[-1].get("t", bucket[-1].get("bar_time")),
                    "o": bucket[0]["o"],
                    "h": max(b["h"] for b in bucket),
                    "l": min(b["l"] for b in bucket),
                    "c": bucket[-1]["c"],
                    "v": sum(b.get("v", 0) for b in bucket),
                }
            )
            bucket = []
    return res


def run_model(
    candles,
    symbol="XAUUSD",
    mode="current_wait",
    probe_lots=0.02,
    base_lots=0.03,
    stop_buffer_atr=1.75,
    use_multistage_tp=True,
    use_adx=True,
    adx_thr=20.0,
    pyramid_enabled=True,
    early_cut_model_b=False,
    ratchet_on_add=True,
    start_idx=200,
):
    is_btc = "BTC" in symbol.upper()
    dollar_per_lot_pt = 1.0 if is_btc else 100.0
    spread_pts = 5.0 if is_btc else 0.20

    n = len(candles)
    opens = np.array([c["o"] for c in candles], dtype=float)
    highs = np.array([c["h"] for c in candles], dtype=float)
    lows = np.array([c["l"] for c in candles], dtype=float)
    closes = np.array([c["c"] for c in candles], dtype=float)
    times = [c.get("t", c.get("bar_time")) for c in candles]

    atr = calculate_atr(candles, 14)
    ema50 = calculate_ema(closes, 50)
    ema200 = calculate_ema(closes, 200)
    adx = calculate_adx(candles, 14)
    trend = calculate_halftrend(candles, 4)

    balance = 10000.0
    peak_bal = 10000.0
    max_dd = 0.0
    positions = []
    pos = None

    pending_flip_bar = -1
    pending_dir = None

    for i in range(start_idx, n):
        c = candles[i]
        t = times[i]
        cur_px = closes[i]
        cur_atr = atr[i]
        dt = datetime.datetime.fromtimestamp(t, datetime.timezone.utc)
        h = dt.hour
        in_window = (4 <= h < 22) if not is_btc else True
        is_flatten = (h == 23 and dt.minute >= 45) if not is_btc else False
        flipped = trend[i] != trend[i - 1]

        # 1. Manage open position
        if pos is not None:
            is_buy = pos["dir"] == "BUY"
            bars_held = i - pos["entry_i"]

            # 2-Future-Bar Trade Model Evaluation (at bar +1 and bar +2 after flip entry)
            if pos["model"] == "PROBE" and bars_held in (1, 2):
                ema_ok = (cur_px > ema50[i]) if is_buy else (cur_px < ema50[i])
                holds_mid = (cur_px >= pos["flip_mid"]) if is_buy else (cur_px <= pos["flip_mid"])
                e200_ok = (cur_px > ema200[i]) if is_buy else (cur_px < ema200[i])
                adx_ok = (adx[i] >= 20.0) or (adx[i] > adx[i - 1])
                adv = (
                    (cur_px - pos["entry_px"])
                    if is_buy
                    else (pos["entry_px"] - cur_px)
                )
                dir_bar = (closes[i] > opens[i]) if is_buy else (closes[i] < opens[i])
                progressed = (adv > 0) or dir_bar
                strong_exp = adv >= 0.35 * cur_atr

                graduate = False
                if bars_held == 1:
                    if ema_ok and holds_mid and (
                        strong_exp
                        or (pos["past_ok"] and pos["past_ema"] and progressed)
                    ):
                        graduate = True
                elif bars_held == 2:
                    if ema_ok and holds_mid and adv > 0 and (pos["past_ok"] or (e200_ok and (dir_bar or adx_ok))):
                        graduate = True

                if graduate:
                    pos["model"] = "MODEL_A_PYRAMID"
                elif bars_held == 2:
                    pos["model"] = "MODEL_B_LOCKED"
                    if early_cut_model_b and (not ema_ok or not holds_mid):
                        pnl = 0.0
                        for leg in pos["legs"]:
                            d = (
                                (cur_px - leg["px"])
                                if is_buy
                                else (leg["px"] - cur_px)
                            )
                            pnl += (d - spread_pts) * leg["lots"] * dollar_per_lot_pt
                        balance += pnl
                        pos["pnl"] += pnl
                        pos["close_ts"] = t
                        pos["exit_px"] = cur_px
                        pos["exit_reason"] = "model_b_fmav_cut"
                        positions.append(pos)
                        pos = None

            if pos is not None and is_flatten:
                pnl = 0.0
                for leg in pos["legs"]:
                    d = (cur_px - leg["px"]) if is_buy else (leg["px"] - cur_px)
                    pnl += (d - spread_pts) * leg["lots"] * dollar_per_lot_pt
                balance += pnl
                pos["pnl"] += pnl
                pos["close_ts"] = t
                pos["exit_px"] = cur_px
                pos["exit_reason"] = "flatten"
                positions.append(pos)
                pos = None
                continue

            if pos is not None:
                sl_hit = (is_buy and lows[i] <= pos["sl"]) or (
                    not is_buy and highs[i] >= pos["sl"]
                )
                if sl_hit:
                    exit_px = (
                        min(opens[i], pos["sl"])
                        if is_buy
                        else max(opens[i], pos["sl"])
                    )
                    pnl = 0.0
                    for leg in pos["legs"]:
                        d = (
                            (exit_px - leg["px"])
                            if is_buy
                            else (leg["px"] - exit_px)
                        )
                        pnl += (d - spread_pts) * leg["lots"] * dollar_per_lot_pt
                    balance += pnl
                    pos["pnl"] += pnl
                    pos["close_ts"] = t
                    pos["exit_px"] = exit_px
                    pos["exit_reason"] = "sl"
                    positions.append(pos)
                    pos = None
                else:
                    fav = (
                        (highs[i] - pos["entry_px"])
                        if is_buy
                        else (pos["entry_px"] - lows[i])
                    )
                    r_mult = fav / pos["r"] if pos["r"] > 0 else 0.0

                    if use_multistage_tp:
                        if not pos["tp1"] and r_mult >= 1.0:
                            if pos["model"] == "MODEL_B_LOCKED":
                                # FMAV Model B Asymmetric Exit: Bank 100% of non-trending scalp at 1.0R
                                pnl = sum((pos["r"] * 1.0 - spread_pts) * leg["lots"] * dollar_per_lot_pt for leg in pos["legs"])
                                balance += pnl
                                pos["pnl"] += pnl
                                pos["close_ts"] = t
                                pos["exit_px"] = (pos["entry_px"] + pos["r"]) if is_buy else (pos["entry_px"] - pos["r"])
                                pos["exit_reason"] = "fmav_model_b_1r_full_bank"
                                positions.append(pos)
                                pos = None
                                continue
                            elif pos["model"] == "MODEL_A_PYRAMID":
                                # FMAV Model A Asymmetric Exit: Keep 100% of trend runner, lock SL at Breakeven
                                pos["tp1"] = True
                                pos["sl"] = pos["entry_px"]
                            else:
                                leg0 = pos["legs"][0]
                                close_lots = round(leg0["lots"] * 0.50, 2)
                                if close_lots >= 0.01 and leg0["lots"] - close_lots >= 0.01:
                                    leg0["lots"] = round(leg0["lots"] - close_lots, 2)
                                    pnl = (
                                        (pos["r"] * 1.0 - spread_pts)
                                        * close_lots
                                        * dollar_per_lot_pt
                                    )
                                    balance += pnl
                                    pos["pnl"] += pnl
                                pos["tp1"] = True
                                pos["sl"] = pos["entry_px"]

                        if pos is not None and pos["tp1"] and not pos["tp2"] and r_mult >= 2.0:
                            if pos["model"] == "MODEL_A_PYRAMID":
                                pos["tp2"] = True
                                pos["sl"] = (
                                    (pos["entry_px"] + pos["r"])
                                    if is_buy
                                    else (pos["entry_px"] - pos["r"])
                                )
                            else:
                                leg0 = pos["legs"][0]
                                close_lots = round(leg0["lots"] * 0.50, 2)
                                if close_lots >= 0.01 and leg0["lots"] - close_lots >= 0.01:
                                    leg0["lots"] = round(leg0["lots"] - close_lots, 2)
                                    pnl = (
                                        (pos["r"] * 2.0 - spread_pts)
                                        * close_lots
                                        * dollar_per_lot_pt
                                    )
                                    balance += pnl
                                    pos["pnl"] += pnl
                                pos["tp2"] = True
                                pos["sl"] = (
                                    (pos["entry_px"] + pos["r"])
                                    if is_buy
                                    else (pos["entry_px"] - pos["r"])
                                )

                    # Pyramid add in profit if Model A (Pyramiding)
                    if (
                        pyramid_enabled
                        and pos["model"] == "MODEL_A_PYRAMID"
                        and len(pos["legs"]) < 3
                    ):
                        opp_wick = (
                            (highs[i] - cur_px)
                            if is_buy
                            else (cur_px - lows[i])
                        )
                        dir_candle = (
                            (cur_px > opens[i]) if is_buy else (cur_px < opens[i])
                        )
                        cond_ok = (
                            (trend[i] == 0 and cur_px > ema50[i] and cur_px > ema200[i])
                            if is_buy
                            else (trend[i] == 1 and cur_px < ema50[i] and cur_px < ema200[i])
                        ) and dir_candle and (opp_wick < 0.75 * cur_atr)
                        adv_last = (
                            (cur_px - pos["last_px"])
                            if is_buy
                            else (pos["last_px"] - cur_px)
                        )
                        if cond_ok and adv_last >= 1.0 * cur_atr:
                            add_lots = max(0.01, round(probe_lots * 0.5, 2))
                            prev_px = pos["last_px"]
                            pos["legs"].append({"px": cur_px, "lots": add_lots})
                            pos["last_px"] = cur_px
                            pos["adds"] += 1
                            if ratchet_on_add == "halfway":
                                # Exact TradeManager.mqh ladder: Add #1 moves SL halfway to entry; Add #2 moves SL to entry_px
                                target_sl = (
                                    (pos["sl"] + 0.5 * (pos["entry_px"] - pos["sl"]))
                                    if is_buy
                                    else (pos["sl"] - 0.5 * (pos["sl"] - pos["entry_px"]))
                                ) if len(pos["legs"]) == 2 else pos["entry_px"]
                                if is_buy and target_sl > pos["sl"]:
                                    pos["sl"] = target_sl
                                elif not is_buy and target_sl < pos["sl"]:
                                    pos["sl"] = target_sl
                            elif ratchet_on_add:
                                target_sl = (
                                    pos["entry_px"]
                                    if len(pos["legs"]) == 2
                                    else prev_px
                                )
                                if is_buy and target_sl > pos["sl"]:
                                    pos["sl"] = target_sl
                                elif not is_buy and target_sl < pos["sl"]:
                                    pos["sl"] = target_sl

                    # Reversal flip exit
                    opp_flip = (is_buy and trend[i] == 1) or (
                        not is_buy and trend[i] == 0
                    )
                    if opp_flip and pos is not None:
                        pnl = 0.0
                        for leg in pos["legs"]:
                            d = (
                                (cur_px - leg["px"])
                                if is_buy
                                else (leg["px"] - cur_px)
                            )
                            pnl += (d - spread_pts) * leg["lots"] * dollar_per_lot_pt
                        balance += pnl
                        pos["pnl"] += pnl
                        pos["close_ts"] = t
                        pos["exit_px"] = cur_px
                        pos["exit_reason"] = "flip_reversal"
                        positions.append(pos)
                        pos = None

        if balance > peak_bal:
            peak_bal = balance
        if peak_bal - balance > max_dd:
            max_dd = peak_bal - balance

        # 2. Check Entries
        if flipped:
            pending_flip_bar = i
            pending_dir = "BUY" if trend[i] == 0 else "SELL"

        if pos is None and in_window and pending_dir is not None:
            is_buy_s = pending_dir == "BUY"
            bars_after = i - pending_flip_bar

            enter_now = False
            entry_lots = probe_lots
            past_ok = False
            past_ema = False

            # 3 past candles metrics at flip bar
            db0 = (closes[i] - opens[i]) if is_buy_s else (opens[i] - closes[i])
            dm1 = (
                (closes[i] - closes[i - 1])
                if is_buy_s
                else (closes[i - 1] - closes[i])
            )
            db_prev = (
                (closes[i - 1] - opens[i - 1])
                if is_buy_s
                else (opens[i - 1] - closes[i - 1])
            )
            dm2 = (
                (closes[i] - closes[i - 2])
                if is_buy_s
                else (closes[i - 2] - closes[i])
            )
            dm3 = (
                (closes[i] - opens[i - 2])
                if is_buy_s
                else (opens[i - 2] - closes[i])
            )

            if mode == "current_wait":
                if bars_after == 0:
                    sharp = (
                        db0 >= 1.0 * cur_atr
                        or dm1 >= 1.0 * cur_atr
                        or db_prev >= 1.0 * cur_atr
                        or dm2 >= 1.2 * cur_atr
                    )
                    if sharp:
                        enter_now = True
                        wrong_ema = (
                            (cur_px < ema50[i]) if is_buy_s else (cur_px > ema50[i])
                        )
                        e200_ok = (
                            (cur_px > ema200[i]) if is_buy_s else (cur_px < ema200[i])
                        )
                        entry_lots = (
                            probe_lots
                            if wrong_ema
                            else (base_lots if e200_ok else probe_lots)
                        )
                elif bars_after == 1:
                    clr = 0.3 * cur_atr
                    ema_clear = (
                        (cur_px > ema50[i] + clr)
                        if is_buy_s
                        else (cur_px < ema50[i] - clr)
                    )
                    if ema_clear:
                        enter_now = True
                        e200_ok = (
                            (cur_px > ema200[i]) if is_buy_s else (cur_px < ema200[i])
                        )
                        entry_lots = base_lots if e200_ok else probe_lots
                    pending_dir = None
                else:
                    pending_dir = None
            elif mode == "labbot_immediate":
                if bars_after == 0:
                    enter_now = True
                    entry_lots = probe_lots
                    dc = sum(
                        [
                            1
                            if (
                                (is_buy_s and closes[i - k] > opens[i - k])
                                or (not is_buy_s and closes[i - k] < opens[i - k])
                            )
                            else 0
                            for k in range(3)
                        ]
                    )
                    past_ok = (
                        db0 >= 0.6 * cur_atr
                        or dm1 >= 0.6 * cur_atr
                        or dm3 >= 1.0 * cur_atr
                        or (dc >= 2 and dm2 > 0)
                    )
                    past_ema = (
                        (cur_px >= ema50[i]) if is_buy_s else (cur_px <= ema50[i])
                    )
                    pending_dir = None

            if enter_now:
                if use_adx and adx[i] < adx_thr:
                    if mode == "current_wait" and bars_after == 0:
                        pass
                    else:
                        pending_dir = None
                    continue
                pending_dir = None
                s_dist = stop_buffer_atr * cur_atr
                pos = {
                    "open_ts": t,
                    "dir": "BUY" if is_buy_s else "SELL",
                    "entry_px": cur_px,
                    "last_px": cur_px,
                    "entry_i": i,
                    "flip_mid": 0.5 * (opens[i] + closes[i]),
                    "legs": [{"px": cur_px, "lots": entry_lots}],
                    "sl": (cur_px - s_dist) if is_buy_s else (cur_px + s_dist),
                    "r": s_dist,
                    "tp1": False,
                    "tp2": False,
                    "pnl": 0.0,
                    "adds": 0,
                    "model": "PROBE" if mode == "labbot_immediate" else "MAIN",
                    "past_ok": past_ok,
                    "past_ema": past_ema,
                }

    wins = [p for p in positions if p["pnl"] > 0]
    losses = [p for p in positions if p["pnl"] <= 0]
    gw = sum(p["pnl"] for p in wins)
    gl = abs(sum(p["pnl"] for p in losses))
    pf = gw / gl if gl > 0 else 0.0
    wr = len(wins) / len(positions) * 100 if positions else 0.0
    adds = sum(p["adds"] for p in positions)
    mod_a = sum(1 for p in positions if p["model"] == "MODEL_A_PYRAMID")
    mod_b = sum(1 for p in positions if p["model"] == "MODEL_B_LOCKED")
    return {
        "pnl": balance - 10000.0,
        "pf": pf,
        "wr": wr,
        "dd": max_dd,
        "trades": len(positions),
        "adds": adds,
        "mod_a": mod_a,
        "mod_b": mod_b,
        "positions": positions,
    }


def load_live_btc_m15():
    try:
        import urllib.request
        url = "http://127.0.0.1:9000/ui/candles?symbol=BTCUSD&tf=M15&limit=2000"
        data = json.loads(urllib.request.urlopen(url, timeout=5).read().decode())
        return data.get("candles", data) if isinstance(data, dict) else data
    except Exception as e:
        print("Could not load live BTCUSD M15 from service API:", e)
        return []


def main():
    root = "/home/waledroid/Desktop/izigold"
    with open(os.path.join(root, "bars_max.json")) as f:
        gold_m15 = resample(json.load(f)["candles"], 900)
    btc_path = "/home/waledroid/.gemini/antigravity/brain/887516b6-38a8-49a8-8330-a7d79b83ed8c/scratch/btcusd_bars_60k.json"
    with open(btc_path) as f:
        btc_m15 = resample(json.load(f)["candles"], 900)

    for sym, candles, buf in [
        ("XAUUSD (Gold M15 — 17 Months, 33,694 Bars)", gold_m15, 1.75),
        ("BTCUSD (Bitcoin M15 — 7 Months, 20,025 Bars)", btc_m15, 2.00),
    ]:
        print("\n" + "=" * 118)
        print(f"📊 {sym}")
        print("=" * 118)
        for mst in [False, True]:
            for use_adx in [False, True]:
                print(
                    f"\n--- Exit Mode: {'Multi-Stage TP (1R/2R + Runner)' if mst else 'Pure Trend Ride (Flip Reversal)'} | ADX>=20 Filter: {use_adx} ---"
                )
                print(
                    f"{'Model Variant':<46} | {'Net PnL':>10} | {'PF':>5} | {'Win%':>6} | {'Max DD':>9} | {'Trades':>6} | {'ModA/ModB/Adds'}"
                )
                print("-" * 118)
                r_main = run_model(
                    candles, sym, "current_wait", 0.02, 0.03, buf, mst, use_adx
                )
                r_lab_pyr = run_model(
                    candles,
                    sym,
                    "labbot_immediate",
                    0.02,
                    0.02,
                    buf,
                    mst,
                    use_adx,
                    pyramid_enabled=True,
                    early_cut_model_b=False,
                    ratchet_on_add="halfway",
                )
                r_lab_nopyr = run_model(
                    candles,
                    sym,
                    "labbot_immediate",
                    0.02,
                    0.02,
                    buf,
                    mst,
                    use_adx,
                    pyramid_enabled=False,
                    early_cut_model_b=False,
                    ratchet_on_add="halfway",
                )
                r_lab_cut = run_model(
                    candles,
                    sym,
                    "labbot_immediate",
                    0.02,
                    0.02,
                    buf,
                    mst,
                    use_adx,
                    pyramid_enabled=True,
                    early_cut_model_b=True,
                    ratchet_on_add="halfway",
                )
                r_lab_mic = run_model(
                    candles,
                    sym,
                    "labbot_immediate",
                    0.01,
                    0.01,
                    buf,
                    mst,
                    use_adx,
                    pyramid_enabled=True,
                    early_cut_model_b=True,
                    ratchet_on_add="halfway",
                )
                for lbl, r in [
                    ("1. Current Model (main: Wait / Fast-Track)", r_main),
                    ("2. labBot Immediate Flip (0.02 + Pyramid)", r_lab_pyr),
                    ("3. labBot Immediate Flip (0.02, No Adds)", r_lab_nopyr),
                    ("4. labBot Immediate Flip (0.02 + Pyr + CutB)", r_lab_cut),
                    ("5. labBot Micro Flip (0.01 + Pyr + CutB)", r_lab_mic),
                ]:
                    ab = f"{r['mod_a']}/{r['mod_b']}/{r['adds']}"
                    print(
                        f"{lbl:<46} | ${r['pnl']:>9.2f} | {r['pf']:>5.2f} | {r['wr']:>5.1f}% | ${r['dd']:>8.2f} | {r['trades']:>6} | {ab}"
                    )

    # Replay live BTCUSD M15 candles including 01-11-2026 20:30/20:45 flip
    live_btc = load_live_btc_m15()
    if len(live_btc) > 210:
        print("\n" + "=" * 118)
        print(
            f"⚡ LIVE BTCUSD M15 REPLAY ({len(live_btc)} Bars — Includes 01-11-2026 20:30/20:45 Flip)"
        )
        print("=" * 118)
        for lbl, mode, probe, base, pyr, cut in [
            ("1. Current Model (main: 1-Bar Wait + Fast-Track)", "current_wait", 0.02, 0.03, False, False),
            ("2. labBot Immediate Flip (0.02 + 3-Past/2-Future Pyramid)", "labbot_immediate", 0.02, 0.02, True, True),
            ("3. labBot Micro Flip (0.01 + 3-Past/2-Future Pyramid)", "labbot_immediate", 0.01, 0.01, True, True),
        ]:
            r = run_model(
                live_btc,
                "BTCUSD",
                mode,
                probe,
                base,
                2.00,
                use_multistage_tp=True,
                use_adx=False,
                pyramid_enabled=pyr,
                early_cut_model_b=cut,
                ratchet_on_add=True,
                start_idx=50,
            )
            # Find the trade opened between 2026-11-01 20:30 and 21:30 UTC
            nov1_tr = [
                p
                for p in r["positions"]
                if 1793565000 <= p["open_ts"] <= 1793568600
            ]
            t_info = "None"
            if nov1_tr:
                tr = nov1_tr[0]
                dt_str = datetime.datetime.fromtimestamp(
                    tr["open_ts"], datetime.timezone.utc
                ).strftime("%Y-%m-%d %H:%M")
                t_info = f"{tr['dir']} @ {tr['entry_px']:.2f} ({dt_str}) | Model={tr['model']} | Adds={tr['adds']} | PnL=${tr['pnl']:+.2f}"
            print(
                f"{lbl:<55} | Total PnL=${r['pnl']:>6.2f} (PF {r['pf']:.2f}, Win {r['wr']:.1f}%) | Nov-01 20:45 Flip: {t_info}"
            )


if __name__ == "__main__":
    main()
