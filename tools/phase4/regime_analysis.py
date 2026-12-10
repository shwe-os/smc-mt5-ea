#!/usr/bin/env python3
"""Phase 4 regime classification of campaign OPEN times (no look-ahead).

For every campaign this module classifies the market regime that was observable at
the moment the campaign opened, using ONLY information that was already fixed at
that instant:

    * volatility regime : percentile of ATR(14) inside a trailing six-month window
    * trend regime      : sign of the change of EMA(50) over the prior 20 bars
    * session           : the project's DST-aware London / New York windows

THE NO-LOOK-AHEAD RULE
----------------------
A campaign opens at ``openTime``. The M15 bar whose ``time`` label equals
``floor(openTime, 15min)`` is still FORMING at that instant, so it is not usable.
Only bars whose CLOSE is at or before ``openTime`` are used:

    bar_close(t) = t + 15 minutes
    usable       : bar_close(t) <= openTime

The reference bar is therefore the last CLOSED M15 bar at the open instant. ATR and
EMA are computed on the closed-bar series, and the trailing percentile window never
extends beyond the reference bar. ``tools/phase4/test_campaign_stats.py`` proves the
property by mutating future bars and asserting the classification does not move.

Usage
-----
    python tools/phase4/regime_analysis.py \
        --campaigns build/phase4/lifecycle2/campaigns.tsv \
        --signals   build/phase4/lifecycle2/signals.tsv \
        --data-dir  SMC/replay \
        --out-dir   build/phase4/regimes
"""

from __future__ import annotations

import argparse
import math
import os
import sys
from typing import Dict, List, Optional, Sequence, Tuple

import numpy as np
import pandas as pd

_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

import campaign_stats as cs  # noqa: E402  (same-directory module)

# --------------------------------------------------------------------------- #
# Configuration
# --------------------------------------------------------------------------- #

TF_MINUTES = 15
ATR_PERIOD = 14
EMA_PERIOD = 50
EMA_SLOPE_LOOKBACK = 20
TRAILING_WINDOW_DAYS = 182  # six months
INSUFFICIENT_BELOW = 10

#: Volatility terciles are FIXED dimensionless cut points on the percentile rank,
#: never fitted on the sample, so they cannot leak information.
VOL_BUCKETS: Tuple[Tuple[float, str], ...] = (
    (1.0 / 3.0, "LOW"),
    (2.0 / 3.0, "MID"),
)

LONDON_START = 8 * 60
LONDON_END = 16 * 60 + 30
NY_START = 8 * 60 + 30
NY_END = 17 * 60


# --------------------------------------------------------------------------- #
# DST-aware session classification (mirrors SMC/Market/SessionManager.mqh)
# --------------------------------------------------------------------------- #

def nth_sunday(year: int, month: int, n: int) -> pd.Timestamp:
    """``n``-th Sunday of a month; ``n == -1`` means the last one."""
    if n == -1:
        d = pd.Timestamp(year=year, month=month, day=1) + pd.offsets.MonthEnd(0)
        while d.dayofweek != 6:
            d -= pd.Timedelta(days=1)
        return d.normalize()
    first = pd.Timestamp(year=year, month=month, day=1)
    offset = (6 - first.dayofweek) % 7
    return (first + pd.Timedelta(days=offset + 7 * (n - 1))).normalize()


def is_london_dst(ts: pd.Timestamp) -> bool:
    """BST: last Sunday of March 01:00 UTC .. last Sunday of October 01:00 UTC."""
    start = nth_sunday(ts.year, 3, -1) + pd.Timedelta(hours=1)
    end = nth_sunday(ts.year, 10, -1) + pd.Timedelta(hours=1)
    return bool(start <= ts < end)


def is_new_york_dst(ts: pd.Timestamp) -> bool:
    """EDT: 2nd Sunday of March 07:00 UTC .. 1st Sunday of November 06:00 UTC."""
    start = nth_sunday(ts.year, 3, 2) + pd.Timedelta(hours=7)
    end = nth_sunday(ts.year, 11, 1) + pd.Timedelta(hours=6)
    return bool(start <= ts < end)


def _minutes_of_day(ts: pd.Timestamp) -> int:
    return int(ts.hour) * 60 + int(ts.minute)


def _in_window(minutes: int, start: int, end: int) -> bool:
    if start == end:
        return False
    if start < end:
        return start <= minutes < end
    return minutes >= start or minutes < end


def classify_session(ts: pd.Timestamp) -> str:
    """LONDON | NEWYORK | OFF for a UTC (broker server) instant.

    London is checked first, matching the project's documented precedence when the
    two windows overlap.
    """
    london_off = 1 if is_london_dst(ts) else 0
    ny_off = -4 if is_new_york_dst(ts) else -5
    if _in_window(_minutes_of_day(ts + pd.Timedelta(hours=london_off)),
                  LONDON_START, LONDON_END):
        return "LONDON"
    if _in_window(_minutes_of_day(ts + pd.Timedelta(hours=ny_off)), NY_START, NY_END):
        return "NEWYORK"
    return "OFF"


# --------------------------------------------------------------------------- #
# Indicators (closed bars only)
# --------------------------------------------------------------------------- #

def true_range(high: np.ndarray, low: np.ndarray, close: np.ndarray) -> np.ndarray:
    """True range with the previous close; the first bar uses high-low."""
    n = len(high)
    tr = np.empty(n, dtype=float)
    tr[0] = high[0] - low[0]
    for i in range(1, n):
        tr[i] = max(
            high[i] - low[i],
            abs(high[i] - close[i - 1]),
            abs(low[i] - close[i - 1]),
        )
    return tr


def wilder_atr(high, low, close, period: int = ATR_PERIOD) -> np.ndarray:
    """Wilder's ATR. First ``period`` values are NaN (the seed needs ``period`` TRs)."""
    high = np.asarray(high, dtype=float)
    low = np.asarray(low, dtype=float)
    close = np.asarray(close, dtype=float)
    n = len(high)
    atr = np.full(n, np.nan, dtype=float)
    if n <= period:
        return atr
    tr = true_range(high, low, close)
    # Seed at index ``period`` with the simple mean of TR[1..period].
    atr[period] = tr[1:period + 1].mean()
    for i in range(period + 1, n):
        atr[i] = (atr[i - 1] * (period - 1) + tr[i]) / period
    return atr


def ema(values, period: int = EMA_PERIOD) -> np.ndarray:
    """EMA seeded with the SMA of the first ``period`` values."""
    v = np.asarray(values, dtype=float)
    n = v.size
    out = np.full(n, np.nan, dtype=float)
    if n < period:
        return out
    alpha = 2.0 / (period + 1.0)
    out[period - 1] = v[:period].mean()
    for i in range(period, n):
        out[i] = alpha * v[i] + (1.0 - alpha) * out[i - 1]
    return out


def last_closed_bar_index(bar_times, open_time: pd.Timestamp,
                          tf_minutes: int = TF_MINUTES) -> int:
    """Index of the last bar whose CLOSE is at or before ``open_time`` (-1 if none).

    ``bar_times`` is the bar OPEN time series. A bar labelled t closes at t+tf.
    """
    closes = pd.DatetimeIndex(pd.to_datetime(bar_times)) + pd.Timedelta(minutes=tf_minutes)
    pos = closes.searchsorted(pd.Timestamp(open_time), side="right") - 1
    return int(pos)


def trailing_percentile_rank(values: np.ndarray, times: pd.DatetimeIndex,
                             idx: int, window_days: int = TRAILING_WINDOW_DAYS) -> float:
    """Percentile rank of ``values[idx]`` inside the trailing window ending at idx.

    The window is ``[bar_close(idx) - window_days, bar_close(idx)]``; nothing after
    ``idx`` is ever touched. Returns NaN when the reference value is NaN.
    """
    if idx < 0 or idx >= len(values):
        return float("nan")
    current = values[idx]
    if current is None or not np.isfinite(current):
        return float("nan")
    end = times[idx] + pd.Timedelta(minutes=TF_MINUTES)
    start = end - pd.Timedelta(days=int(window_days))
    lo = int(np.searchsorted(times.values, np.datetime64(start), side="left"))
    hi = idx + 1  # inclusive of the reference bar, exclusive of anything later
    window = values[lo:hi]
    window = window[np.isfinite(window)]
    if window.size == 0:
        return float("nan")
    return float(np.mean(window <= current))


def vol_bucket(pct: float) -> str:
    """LOW / MID / HIGH from the percentile rank using fixed terciles."""
    if pct is None or not np.isfinite(pct):
        return "UNKNOWN"
    if pct < VOL_BUCKETS[0][0]:
        return "LOW"
    if pct < VOL_BUCKETS[1][0]:
        return "MID"
    return "HIGH"


def trend_bucket(ema_values: np.ndarray, idx: int,
                 lookback: int = EMA_SLOPE_LOOKBACK) -> str:
    """UP / DOWN / FLAT from the sign of EMA[idx] - EMA[idx-lookback].

    FLAT is reserved for an exactly zero slope (it does not occur with real floats);
    there is deliberately no arbitrary epsilon threshold.
    """
    if idx - lookback < 0:
        return "UNKNOWN"
    now, then = ema_values[idx], ema_values[idx - lookback]
    if not (np.isfinite(now) and np.isfinite(then)):
        return "UNKNOWN"
    if now > then:
        return "UP"
    if now < then:
        return "DOWN"
    return "FLAT"


# --------------------------------------------------------------------------- #
# Data
# --------------------------------------------------------------------------- #

def load_m15(data_dir: str, symbol: str) -> pd.DataFrame:
    """Load a replay M15 CSV and validate it (sorted, unique, OHLC-consistent)."""
    path = os.path.join(data_dir, f"{symbol}_M15.csv")
    if not os.path.exists(path):
        raise SystemExit(f"ERROR: M15 data not found: {path}")
    df = pd.read_csv(path)
    need = {"time", "open", "high", "low", "close"}
    missing = need - set(df.columns)
    if missing:
        raise SystemExit(f"ERROR: {path} missing columns: {sorted(missing)}")
    df["time"] = pd.to_datetime(df["time"], format="%Y.%m.%d %H:%M", errors="coerce")
    if df["time"].isna().any():
        raise SystemExit(f"ERROR: {path} has unparseable time values")
    df = df.sort_values("time", kind="mergesort").reset_index(drop=True)
    if df["time"].duplicated().any():
        raise SystemExit(f"ERROR: {path} has duplicate timestamps")
    return df


def prepare_symbol(df: pd.DataFrame) -> Dict[str, object]:
    """Indicators for one symbol, all computed on CLOSED bars."""
    return {
        "times": pd.DatetimeIndex(df["time"]),
        "atr": wilder_atr(df["high"], df["low"], df["close"], ATR_PERIOD),
        "ema": ema(df["close"], EMA_PERIOD),
        "bars": int(len(df)),
        "first": df["time"].iloc[0] if len(df) else None,
        "last": df["time"].iloc[-1] if len(df) else None,
    }


def classify_campaign(open_time: pd.Timestamp, prep: Dict[str, object],
                     tf_minutes: int = TF_MINUTES) -> Dict[str, object]:
    """Classify one campaign open instant against one symbol's closed-bar history."""
    times: pd.DatetimeIndex = prep["times"]  # type: ignore[assignment]
    atr: np.ndarray = prep["atr"]  # type: ignore[assignment]
    ema_vals: np.ndarray = prep["ema"]  # type: ignore[assignment]
    idx = last_closed_bar_index(times, open_time, tf_minutes)
    out = {
        "barIndex": idx,
        "refBarTime": None if idx < 0 else times[idx],
        "atr": float("nan"),
        "atrPct": float("nan"),
        "volBucket": "UNKNOWN",
        "emaSlope": float("nan"),
        "trendBucket": "UNKNOWN",
        "session": classify_session(open_time),
    }
    if idx < 0 or idx >= len(times):
        return out
    out["atr"] = float(atr[idx]) if np.isfinite(atr[idx]) else float("nan")
    out["atrPct"] = trailing_percentile_rank(atr, times, idx)
    out["volBucket"] = vol_bucket(out["atrPct"])
    if idx - EMA_SLOPE_LOOKBACK >= 0:
        now, then = ema_vals[idx], ema_vals[idx - EMA_SLOPE_LOOKBACK]
        if np.isfinite(now) and np.isfinite(then):
            out["emaSlope"] = float(now - then)
    out["trendBucket"] = trend_bucket(ema_vals, idx)
    return out


# --------------------------------------------------------------------------- #
# Aggregation
# --------------------------------------------------------------------------- #

def _wilson(k: int, n: int) -> Tuple[float, float]:
    return cs.wilson_interval(k, n)


def aggregate(rows: Sequence[Dict[str, object]], label: str, subset_key: str) -> List[Dict[str, object]]:
    """Aggregate one regime family into output rows."""
    out: List[Dict[str, object]] = []
    keys = sorted({str(r[subset_key]) for r in rows})
    for key in keys:
        bucket = [r for r in rows if str(r[subset_key]) == key]
        n_all = len(bucket)
        resolved = [r for r in bucket if r["r_class"] == "resolved" and r.get("R") is not None]
        n_res = len(resolved)
        wins = sum(1 for r in resolved if float(r["R"]) > 0)
        lo, hi = _wilson(wins, n_res)
        r_vals = np.array([float(r["R"]) for r in resolved], dtype=float)
        flag = "INSUFFICIENT" if min(n_all, n_res) < INSUFFICIENT_BELOW else "ok"
        # Robustness: drop the single largest |R| campaign of the bucket.
        # A handful of gap trades carry tens of R, so a bucket mean that survives
        # removing the worst observation is materially more trustworthy than one
        # that does not.
        trimmed_mean = float("nan")
        dropped_id = ""
        if n_res > 1:
            worst = int(np.argmax(np.abs(r_vals)))
            dropped_id = str(resolved[worst]["campaignId"])
            trimmed_mean = float(np.delete(r_vals, worst).mean())
        out.append(
            {
                "regime": f"{label}={key}",
                "n": n_all,
                "winRate": (wins / n_res) if n_res else float("nan"),
                "meanR": float(r_vals.mean()) if n_res else float("nan"),
                "sumR": float(r_vals.sum()) if n_res else float("nan"),
                "flag": flag,
                "winRateDenominator": n_res,
                "wins": wins,
                "wilson95Lo": lo,
                "wilson95Hi": hi,
                "medianR": float(np.median(r_vals)) if n_res else float("nan"),
                "meanR_trimmed_1": trimmed_mean,
                "droppedCampaignId": dropped_id,
            }
        )
    return out


def _fmt_rate(v: float) -> str:
    if v is None or not math.isfinite(v):
        return "n/a"
    return f"{100.0 * v:.2f}%"


def _fmt_num(v: float, digits: int = 4) -> str:
    if v is None or not math.isfinite(v):
        return "n/a"
    return f"{v:.{digits}f}"


# --------------------------------------------------------------------------- #
# Main
# --------------------------------------------------------------------------- #

def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Phase 4 regime classification of campaign open times (no look-ahead).",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--campaigns", default="build/phase4/lifecycle2/campaigns.tsv")
    parser.add_argument("--signals", default="build/phase4/lifecycle2/signals.tsv")
    parser.add_argument("--data-dir", default="SMC/replay")
    parser.add_argument("--out-dir", default="build/phase4/regimes")
    parser.add_argument("--quiet", action="store_true")
    args = parser.parse_args(argv)

    camps = cs.add_returns(cs.load_campaigns(args.campaigns))
    sessions, session_prov = cs.load_signal_sessions(args.signals, camps)

    symbols = sorted(camps["symbol"].astype(str).unique().tolist())
    preps: Dict[str, Dict[str, object]] = {}
    for sym in symbols:
        preps[sym] = prepare_symbol(load_m15(args.data_dir, sym))

    # ---- classify every campaign ---------------------------------------
    rows: List[Dict[str, object]] = []
    for rec in camps.to_dict("records"):
        sym = str(rec["symbol"])
        cls = classify_campaign(rec["openTime"], preps[sym])
        row = dict(rec)
        row.update(cls)
        row["volTrend"] = (
            f"{cls['volBucket']}|{cls['trendBucket']}"
            if cls["volBucket"] != "UNKNOWN" and cls["trendBucket"] != "UNKNOWN"
            else "UNKNOWN"
        )
        if sessions:
            engine = sessions.get(str(rec["campaignId"]), "")
            row["engineSession"] = engine
        rows.append(row)

    ds = pd.DataFrame(rows)

    # ---- session cross-check against the engine's own labels ------------
    session_check = None
    if sessions and "engineSession" in ds.columns:
        comparable = ds[ds["engineSession"].astype(str) != ""]
        agree = int((comparable["session"].astype(str)
                     == comparable["engineSession"].astype(str)).sum())
        session_check = {
            "n": int(len(comparable)),
            "agree": agree,
            "disagree": int(len(comparable) - agree),
            "off_label": int((ds["session"].astype(str) == "OFF").sum()),
            "examples": comparable[
                comparable["session"].astype(str)
                != comparable["engineSession"].astype(str)
            ][["campaignId", "openTime", "session", "engineSession"]].head(10).to_dict("records"),
        }

    # ---- aggregate ------------------------------------------------------
    fam_vol = aggregate(rows, "VOLATILITY_TERCILE", "volBucket")
    fam_trend = aggregate(rows, "TREND", "trendBucket")
    fam_voltrend = aggregate(rows, "VOLATILITY_TERCILE|TREND", "volTrend")
    fam_session = aggregate(rows, "SESSION", "session")
    all_row = aggregate([dict(r, _all="ALL") for r in rows], "SCOPE", "_all")

    table = fam_vol + fam_trend + fam_voltrend + fam_session + all_row

    os.makedirs(args.out_dir, exist_ok=True)
    out_df = pd.DataFrame(
        table,
        columns=[
            "regime", "n", "winRate", "meanR", "sumR", "flag",
            "winRateDenominator", "wins", "wilson95Lo", "wilson95Hi", "medianR",
            "meanR_trimmed_1", "droppedCampaignId",
        ],
    )
    out_df["winRate"] = out_df["winRate"].map(
        lambda v: "" if not math.isfinite(v) else f"{v:.6f}"
    )
    out_df["meanR"] = out_df["meanR"].map(
        lambda v: "" if not math.isfinite(v) else f"{v:.6f}"
    )
    out_df["sumR"] = out_df["sumR"].map(
        lambda v: "" if not math.isfinite(v) else f"{v:.6f}"
    )
    out_df["medianR"] = out_df["medianR"].map(
        lambda v: "" if not math.isfinite(v) else f"{v:.6f}"
    )
    out_df["wilson95Lo"] = out_df["wilson95Lo"].map(
        lambda v: "" if not math.isfinite(v) else f"{v:.6f}"
    )
    out_df["wilson95Hi"] = out_df["wilson95Hi"].map(
        lambda v: "" if not math.isfinite(v) else f"{v:.6f}"
    )
    out_df["meanR_trimmed_1"] = out_df["meanR_trimmed_1"].map(
        lambda v: "" if not math.isfinite(v) else f"{v:.6f}"
    )
    stats_path = os.path.join(args.out_dir, "regime_stats.tsv")
    out_df.to_csv(stats_path, sep="\t", index=False, lineterminator="\n")

    # ---- report ---------------------------------------------------------
    L: List[str] = []
    ap = L.append
    ap("=" * 78)
    ap("PHASE 4 - REGIME ANALYSIS OF CAMPAIGN OPEN TIMES (no look-ahead)")
    ap("=" * 78)
    ap(f"campaigns : {args.campaigns}")
    ap(f"M15 data  : {args.data_dir}")
    ap(f"campaigns classified : {len(ds)}")
    ap("")
    ap("DATA PER SYMBOL (M15):")
    for sym in symbols:
        p = preps[sym]
        ap(f"  {sym:<8} bars={p['bars']}  {p['first']} .. {p['last']}")
    ap("")
    ap("-" * 78)
    ap("1. NO-LOOK-AHEAD RULE (the only defensible way to classify an open)")
    ap("-" * 78)
    ap("  bar_close(t) = t + 15 minutes")
    ap("  usable bars for a campaign opening at T:  bar_close(t) <= T")
    ap("  The M15 bar containing T is still forming at T and is NOT used.")
    ap("  ATR(14) and EMA(50) are computed on closed bars; the trailing percentile")
    ap(f"  window is the {TRAILING_WINDOW_DAYS} days ending at the reference bar and")
    ap("  never contains a later bar. Terciles are fixed dimensionless cut points on")
    ap("  the percentile rank, so they cannot be fitted to the sample.")
    ap("")
    ap("  DEFINITIONS:")
    ap("    volatility : percentile rank of ATR(14) among ATR(14) values in the")
    ap(f"                 trailing {TRAILING_WINDOW_DAYS} days; LOW <33.33%, "
       "MID <66.67%, else HIGH")
    ap(f"    trend      : sign of EMA(50)[ref] - EMA(50)[ref-{EMA_SLOPE_LOOKBACK}]")
    ap("    session    : London 08:00-16:30 Europe/London, New York 08:30-17:00")
    ap("                 America/New_York, London first; campaign times are UTC")
    ap("                 (broker server clock offset 0 for this broker)")
    ap("")
    ap("-" * 78)
    ap("2. SESSION CROSS-CHECK AGAINST THE ENGINE'S OWN LABELS")
    ap("-" * 78)
    if session_check:
        ap(f"  comparable rows          : {session_check['n']}")
        ap(f"  agree with engine label  : {session_check['agree']}")
        ap(f"  disagree                 : {session_check['disagree']}")
        ap(f"  classified OFF (no session): {session_check['off_label']}")
        if session_check["disagree"]:
            ap("  DISAGREEMENTS (first 10):")
            for ex in session_check["examples"]:
                ap(f"    campaignId={ex['campaignId']} {ex['openTime']} "
                   f"derived={ex['session']} engine={ex['engineSession']}")
        else:
            ap("  -> the DST-aware implementation in this tool reproduces the engine's")
            ap("     session label on every campaign, so the session dimension is")
            ap("     consistent with the project's rules.")
    else:
        ap("  UNAVAILABLE: no campaign->signal join, so the derived session labels")
        ap("  cannot be cross-checked. The derived labels are still reported but they")
        ap("  are NOT verified against the engine.")
    ap("")
    ap("-" * 78)
    ap("3. REGIME RESULTS  (n is ALWAYS shown; INSUFFICIENT when n<10)")
    ap("-" * 78)
    ap(f"  {'regime':<34}{'n':>5}{'resolved':>10}{'wins':>7}{'winRate':>10}"
       f"{'meanR':>10}{'sumR':>11}{'meanR-1max':>12}  flag")
    for row in table:
        ap(f"  {row['regime']:<34}{row['n']:>5}{row['winRateDenominator']:>10}"
           f"{row['wins']:>7}{_fmt_rate(row['winRate']):>10}"
           f"{_fmt_num(row['meanR']):>10}{_fmt_num(row['sumR'], 2):>11}"
           f"{_fmt_num(row['meanR_trimmed_1']):>12}  {row['flag']}")
    ap("")
    ap("  winRate = wins / resolved campaigns inside that regime (denominator shown")
    ap("  as 'resolved'). Censored campaigns (EXPIRED) are excluded from winRate/meanR.")
    ap("")
    ap("  'meanR-1max' recomputes the bucket mean after dropping that bucket's single")
    ap("  largest |R| campaign (id listed in the TSV as droppedCampaignId). It is the")
    ap("  robustness check that matters here: a few gap-stop trades carry -7R to")
    ap("  -23R, so any bucket mean that swings wildly between 'meanR' and")
    ap("  'meanR-1max' is being set by one observation, not by the regime.")
    ap("")
    worst_trim = max(
        (r for r in table if math.isfinite(r["meanR"]) and math.isfinite(r["meanR_trimmed_1"])),
        key=lambda r: abs(r["meanR"] - r["meanR_trimmed_1"]),
        default=None,
    )
    if worst_trim is not None:
        ap(f"  Largest such swing: {worst_trim['regime']} moves from meanR="
           f"{_fmt_num(worst_trim['meanR'])} to {_fmt_num(worst_trim['meanR_trimmed_1'])}")
        ap(f"  when campaign {worst_trim['droppedCampaignId']} is removed.")
    ap("")
    ap("-" * 78)
    ap("4. WHAT THIS ANALYSIS CANNOT ESTABLISH")
    ap("-" * 78)
    ap("  - Regime buckets inherit all the dependence of the campaign sample: the")
    ap("    same trades are counted once per family, and the families are not")
    ap("    independent of each other (they are the same rows re-cut).")
    ap("  - Buckets are unbalanced by symbol and side: XAUUSD and SELL dominate, so a")
    ap("    'volatility' effect can be a symbol effect in disguise.")
    ap("  - The regime label is a single snapshot at entry; it says nothing about the")
    ap("    regime during the hold, which is what actually sets the outcome.")
    ap("  - Nothing here is a significance claim and no p-value is computed. Rows")
    ap("    marked INSUFFICIENT are reported for completeness only and support no")
    ap("    inference whatsoever.")
    ap("  - Any regime-conditioned parameter choice made after reading this report")
    ap("    consumes the sample and is not out-of-sample (see PHASE4_OOS_METHODOLOGY.md).")
    ap("")
    ap("=" * 78)
    ap("END OF REGIME REPORT")
    ap("=" * 78)
    report_path = os.path.join(args.out_dir, "regime_report.txt")
    with open(report_path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(L) + "\n")

    if not args.quiet:
        print(f"classified campaigns : {len(ds)}")
        if session_check:
            print(f"session cross-check  : {session_check['agree']}/{session_check['n']} "
                  f"agree, OFF={session_check['off_label']}")
        print(f"regime rows          : {len(table)} "
              f"({sum(1 for r in table if r['flag'] == 'INSUFFICIENT')} INSUFFICIENT)")
        for row in fam_voltrend:
            print(f"  {row['regime']:<32} n={row['n']:<4} "
                  f"winRate={_fmt_rate(row['winRate']):>7} "
                  f"meanR={_fmt_num(row['meanR']):>8} {row['flag']}")
        print(f"wrote {stats_path}")
        print(f"wrote {report_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
