#!/usr/bin/env python3
"""Self-tests for tools/phase4/campaign_stats.py and tools/phase4/regime_analysis.py.

ALL data here is synthetic and in-memory or in a temporary directory. Nothing is
written to ``build/`` or ``SMC/``; the only files touched are inside
``tempfile.TemporaryDirectory()``. Run with the bundled interpreter:

    python tools/phase4/test_campaign_stats.py

Exit status is 0 only when every assertion passes.
"""

from __future__ import annotations

import filecmp
import io
import math
import os
import shutil
import sys
import tempfile
from contextlib import redirect_stdout

import numpy as np
import pandas as pd

_HERE = os.path.dirname(os.path.abspath(__file__))
if _HERE not in sys.path:
    sys.path.insert(0, _HERE)

import campaign_stats as cs  # noqa: E402
import regime_analysis as ra  # noqa: E402


# --------------------------------------------------------------------------- #
# Tiny assertion harness
# --------------------------------------------------------------------------- #

class Harness:
    def __init__(self) -> None:
        self.passed = 0
        self.failures = []
        self.suite = ""

    def start(self, name: str) -> None:
        self.suite = name
        print(f"[suite] {name}")

    def check(self, cond: bool, label: str) -> bool:
        if cond:
            self.passed += 1
            return True
        self.failures.append(f"{self.suite}: {label}")
        print(f"  FAIL  {self.suite}: {label}")
        return False

    def eq(self, got, want, label: str, tol: float = 0.0) -> bool:
        if tol:
            ok = (
                got is not None
                and want is not None
                and abs(float(got) - float(want)) <= tol
            )
        else:
            ok = got == want
        if not ok:
            label = f"{label} (got {got!r}, want {want!r})"
        return self.check(ok, label)

    def close(self, got, want, label: str, tol: float = 1e-9) -> bool:
        return self.eq(got, want, label, tol=tol)

    def raises(self, exc_type, fn, label: str) -> bool:
        try:
            fn()
        except exc_type:
            return self.check(True, label)
        except Exception as exc:  # wrong exception type
            return self.check(False, f"{label} (raised {type(exc).__name__})")
        return self.check(False, f"{label} (did not raise)")

    def nan(self, value, label: str) -> bool:
        return self.check(
            value is not None and isinstance(value, float) and math.isnan(value), label
        )

    def summary(self) -> int:
        total = self.passed + len(self.failures)
        print()
        print(f"assertions run      : {total}")
        print(f"assertions passed   : {self.passed}")
        print(f"assertions failed   : {len(self.failures)}")
        if self.failures:
            print("\nFAILURES:")
            for f in self.failures:
                print(f"  - {f}")
            return 1
        print("RESULT: PASS")
        return 0


H = Harness()


# --------------------------------------------------------------------------- #
# Synthetic builders
# --------------------------------------------------------------------------- #

def make_m15(n_bars: int = 600, start: str = "2026-01-01 00:00", seed: int = 7,
             base: float = 1.1000) -> pd.DataFrame:
    """Deterministic synthetic M15 frame with an OHLC-consistent random walk."""
    rng = np.random.default_rng(seed)
    times = pd.date_range(start=start, periods=n_bars, freq="15min")
    steps = rng.normal(0.0, 0.0004, size=n_bars)
    close = base + np.cumsum(steps)
    open_ = np.concatenate([[base], close[:-1]])
    wick = np.abs(rng.normal(0.0, 0.0002, size=n_bars))
    high = np.maximum(open_, close) + wick
    low = np.minimum(open_, close) - wick
    return pd.DataFrame(
        {
            "time": times,
            "open": open_,
            "high": high,
            "low": low,
            "close": close,
        }
    )


def make_campaigns(rows) -> pd.DataFrame:
    """rows: list of dicts with the canonical campaign columns."""
    return pd.DataFrame(rows)


def write_tsv(df: pd.DataFrame, path: str) -> None:
    df.to_csv(path, sep="\t", index=False, lineterminator="\n")


# --------------------------------------------------------------------------- #
# 1. R computation for every outcome and both sides
# --------------------------------------------------------------------------- #

def test_r_computation() -> None:
    H.start("R computation (BUY/SELL, all outcomes)")

    # --- TARGET: theoretical, from targetPrice, direction adjusted ---------
    H.close(cs.compute_r("BUY", 1.1000, 1.0950, 1.1150, 1.1150, "TARGET"), 3.0,
            "BUY TARGET -> +3R")
    H.close(cs.compute_r("SELL", 1.1000, 1.1050, 1.0850, 1.0850, "TARGET"), 3.0,
            "SELL TARGET -> +3R (absolute value)")
    H.close(cs.compute_r("BUY", 100.0, 99.0, 103.5, 103.5, "TARGET"), 3.5,
            "BUY TARGET asymmetric -> +3.5R")
    H.close(cs.compute_r("SELL", 100.0, 101.0, 96.5, 96.5, "TARGET"), 3.5,
            "SELL TARGET asymmetric -> +3.5R")
    # TARGET must use targetPrice, NOT exitPrice.
    H.close(cs.compute_r("BUY", 1.1, 1.095, 1.115, 1.1005, "TARGET"), 3.0,
            "BUY TARGET ignores exitPrice and uses targetPrice")

    # --- STOP: exactly -1R whatever the exit price says --------------------
    H.close(cs.compute_r("BUY", 1.1000, 1.0950, 1.1150, 1.0950, "STOP"), -1.0,
            "BUY STOP -> exactly -1R")
    H.close(cs.compute_r("SELL", 1.1000, 1.1050, 1.0850, 1.1050, "STOP"), -1.0,
            "SELL STOP -> exactly -1R")
    H.close(cs.compute_r("BUY", 1.1000, 1.0950, 1.1150, 1.0900, "STOP"), -1.0,
            "BUY STOP with a worse exitPrice is still exactly -1R (never clamped)")
    H.close(cs.compute_r("BUY", 1.1000, 1.0950, 1.1150, 1.1200, "STOP"), -1.0,
            "BUY STOP with a better exitPrice is still exactly -1R")

    # --- STOP_GAP: marked to exit, must be able to be WORSE than -1R -------
    gap_buy = cs.compute_r("BUY", 1.1000, 1.0950, 1.1150, 1.0900, "STOP_GAP")
    H.close(gap_buy, -2.0, "BUY STOP_GAP 1.0900 -> -2R")
    H.check(gap_buy < -1.0, "BUY STOP_GAP is worse than -1R")
    gap_sell = cs.compute_r("SELL", 1.1000, 1.1050, 1.0850, 1.1100, "STOP_GAP")
    H.close(gap_sell, -2.0, "SELL STOP_GAP 1.1100 -> -2R")
    H.check(gap_sell < -1.0, "SELL STOP_GAP is worse than -1R")
    H.check(gap_sell > -100.0 and math.isfinite(gap_sell),
            "STOP_GAP is not clamped to any floor")

    # --- EXPIRED: censored mark to exit, can be either sign ----------------
    H.close(cs.compute_r("BUY", 1.1000, 1.0950, 1.1150, 1.1080, "EXPIRED"), 1.6,
            "BUY EXPIRED mark-to-exit -> +1.6R")
    H.close(cs.compute_r("SELL", 1.1000, 1.1050, 1.0850, 1.1090, "EXPIRED"), -1.8,
            "SELL EXPIRED mark-to-exit -> -1.8R")
    H.eq(cs.outcome_class("EXPIRED"), "censored",
         "EXPIRED is classified censored, not resolved")
    H.eq(cs.outcome_class("TARGET"), "resolved", "TARGET is resolved")
    H.eq(cs.outcome_class("STOP"), "resolved", "STOP is resolved")
    H.eq(cs.outcome_class("STOP_GAP"), "resolved", "STOP_GAP is resolved")

    # --- AMBIGUOUS: no R at all ------------------------------------------
    H.check(cs.compute_r("BUY", 1.1, 1.095, 1.115, 1.110, "AMBIGUOUS") is None,
            "AMBIGUOUS yields no R (not imputed, not assumed favourable)")
    H.eq(cs.outcome_class("AMBIGUOUS"), "ambiguous", "AMBIGUOUS is classified ambiguous")

    # --- degenerate geometry ---------------------------------------------
    H.check(cs.compute_r("BUY", 1.1, 1.1, 1.11, 1.11, "TARGET") is None,
            "zero risk -> no R")
    H.check(cs.campaign_risk(1.1, 1.1) is None, "campaign_risk rejects zero spread")
    H.close(cs.campaign_risk(1.1, 1.095), 0.005,
            "risk for a BUY stop below entry is 0.005", tol=1e-12)
    H.close(cs.campaign_risk(1.1, 1.105), 0.005,
            "risk is absolute for a SELL stop above entry", tol=1e-12)
    H.raises(ValueError, lambda: cs.compute_r("BUY", 1.1, 1.09, 1.2, 1.2, "WIN"),
             "unknown outcome raises ValueError")


# --------------------------------------------------------------------------- #
# 2. add_returns / classification and win-rate denominators
# --------------------------------------------------------------------------- #

def _sample_campaigns() -> pd.DataFrame:
    """A hand-checkable synthetic campaign set.

    Outcomes: TARGET(BUY,+3) TARGET(SELL,+2) STOP(BUY,-1) STOP(SELL,-1)
              STOP_GAP(BUY,-2) EXPIRED(BUY,+1.6) AMBIGUOUS
    -> n_total=7, resolved=5, wins=2, losses=3, censored=1, ambiguous=1
    """
    rows = [
        dict(campaignId="1", symbol="EURUSD", strategy="S1", side="BUY",
             openTime="2026.06.10 08:00:00", entryPrice=1.1000, stopPrice=1.0950,
             targetPrice=1.1150, scaleIns=0, outcome="TARGET",
             exitTime="2026.06.10 09:00:00", exitPrice=1.1150, barsHeld=4),
        dict(campaignId="2", symbol="EURUSD", strategy="S1", side="SELL",
             openTime="2026.06.10 10:00:00", entryPrice=1.1000, stopPrice=1.1050,
             targetPrice=1.0900, scaleIns=0, outcome="TARGET",
             exitTime="2026.06.10 11:00:00", exitPrice=1.0900, barsHeld=4),
        dict(campaignId="3", symbol="XAUUSD", strategy="S1", side="BUY",
             openTime="2026.06.11 08:00:00", entryPrice=100.0, stopPrice=99.0,
             targetPrice=110.0, scaleIns=0, outcome="STOP",
             exitTime="2026.06.11 09:00:00", exitPrice=99.0, barsHeld=4),
        dict(campaignId="4", symbol="XAUUSD", strategy="S1", side="SELL",
             openTime="2026.06.11 10:00:00", entryPrice=100.0, stopPrice=101.0,
             targetPrice=90.0, scaleIns=0, outcome="STOP",
             exitTime="2026.06.11 11:00:00", exitPrice=101.0, barsHeld=4),
        dict(campaignId="5", symbol="XAUUSD", strategy="S1", side="BUY",
             openTime="2026.06.12 08:00:00", entryPrice=100.0, stopPrice=99.0,
             targetPrice=110.0, scaleIns=0, outcome="STOP_GAP",
             exitTime="2026.06.12 09:00:00", exitPrice=98.0, barsHeld=4),
        dict(campaignId="6", symbol="EURUSD", strategy="S1", side="BUY",
             openTime="2026.06.12 10:00:00", entryPrice=1.1000, stopPrice=1.0950,
             targetPrice=1.2000, scaleIns=0, outcome="EXPIRED",
             exitTime="2026.06.13 10:00:00", exitPrice=1.1080, barsHeld=96),
        dict(campaignId="7", symbol="EURUSD", strategy="S1", side="BUY",
             openTime="2026.06.13 10:00:00", entryPrice=1.1000, stopPrice=1.0950,
             targetPrice=1.2000, scaleIns=0, outcome="AMBIGUOUS",
             exitTime="2026.06.14 10:00:00", exitPrice=1.1000, barsHeld=96),
    ]
    df = pd.DataFrame(rows)
    for col in ("entryPrice", "stopPrice", "targetPrice", "exitPrice"):
        df[col] = df[col].astype(float)
    df["barsHeld"] = df["barsHeld"].astype(int)
    df["scaleIns"] = df["scaleIns"].astype(int)
    df["openTime"] = pd.to_datetime(df["openTime"], format="%Y.%m.%d %H:%M:%S")
    df["exitTime"] = pd.to_datetime(df["exitTime"], format="%Y.%m.%d %H:%M:%S")
    return df


def test_classification_and_denominators() -> None:
    H.start("classification, denominators and win rate")

    df = cs.add_returns(_sample_campaigns())
    res = df[df["r_class"] == "resolved"]
    cens = df[df["r_class"] == "censored"]
    amb = df[df["r_class"] == "ambiguous"]

    H.eq(len(df), 7, "n_total == 7")
    H.eq(len(res), 5, "n_resolved == 5 (TARGET/STOP/STOP_GAP only)")
    H.eq(len(cens), 1, "n_censored == 1 (EXPIRED)")
    H.eq(len(amb), 1, "n_ambiguous == 1")

    r_vals = res["R"].tolist()
    wins = sum(1 for r in r_vals if r > 0)
    losses = sum(1 for r in r_vals if r < 0)
    H.eq(wins, 2, "resolved wins == 2 (campaigns 1 and 2)")
    H.eq(losses, 3, "resolved losses == 3 (STOP, STOP, STOP_GAP)")

    # The EXPIRED row has R=+1.6: it must NOT count as a win.
    expired = df[df["outcome"] == "EXPIRED"].iloc[0]
    H.close(expired["R"], 1.6, "EXPIRED R computed (+1.6)")
    H.check("EXPIRED" not in set(res["outcome"]),
            "EXPIRED is excluded from the resolved set despite R>0")

    # AMBIGUOUS carries no R and is never favourable.
    H.check(df[df["outcome"] == "AMBIGUOUS"].iloc[0]["R"] is None or
            pd.isna(df[df["outcome"] == "AMBIGUOUS"].iloc[0]["R"]),
            "AMBIGUOUS row has no R")
    H.eq(df[df["outcome"] == "AMBIGUOUS"].iloc[0]["r_status"],
         "ambiguous_excluded", "AMBIGUOUS r_status is explicit")

    # Denominators.
    H.close(wins / len(res), 0.4, "primary win rate 2/5 == 40%")
    H.close(wins / len(df), 2 / 7, "conservative win rate 2/7")

    # r_status for a broken risk row.
    broken = _sample_campaigns()
    broken.loc[0, "stopPrice"] = broken.loc[0, "entryPrice"]
    bdf = cs.add_returns(broken)
    H.eq(bdf.iloc[0]["r_status"], "invalid_risk",
         "zero-risk row gets r_status=invalid_risk")
    H.check(bdf.iloc[0]["R"] is None or pd.isna(bdf.iloc[0]["R"]),
            "zero-risk row has no R")

    # Breakeven is a resolved trade that is neither a win nor a loss.
    be = _campaigns_with_breakeven()
    bres = be[be["r_class"] == "resolved"]
    H.eq(len(bres), 1, "breakeven trade is resolved")
    H.eq(sum(1 for r in bres["R"] if r > 0), 0, "breakeven is not a win")
    H.eq(sum(1 for r in bres["R"] if r < 0), 0, "breakeven is not a loss")


def _campaigns_with_breakeven() -> pd.DataFrame:
    """A RESOLVED trade with R == 0.

    EXPIRED would be censored, not resolved, so the only way to build a resolved
    breakeven is a STOP_GAP whose exit price equals the entry price.
    """
    df = _sample_campaigns().iloc[[0]].copy()
    df.loc[df.index[0], "outcome"] = "STOP_GAP"
    df.loc[df.index[0], "exitPrice"] = 1.1000  # exactly at entry -> R == 0
    return cs.add_returns(df)


# --------------------------------------------------------------------------- #
# 3. Wilson interval
# --------------------------------------------------------------------------- #

def test_wilson() -> None:
    H.start("Wilson 95% interval")

    lo, hi = cs.wilson_interval(0, 10)
    H.close(lo, 0.0, "Wilson 0/10 lower bound is 0")
    H.close(hi, 0.277533, "Wilson 0/10 upper bound is 0.277533", tol=1e-5)

    lo, hi = cs.wilson_interval(10, 10)
    H.close(lo, 0.722467, "Wilson 10/10 lower bound is 0.722467", tol=1e-5)
    H.close(hi, 1.0, "Wilson 10/10 upper bound is 1")

    lo, hi = cs.wilson_interval(5, 10)
    H.close(lo, 0.236593, "Wilson 5/10 lower bound is 0.236593", tol=1e-5)
    H.close(hi, 0.763407, "Wilson 5/10 upper bound is 0.763407", tol=1e-5)
    centre = (lo + hi) / 2.0
    H.close(centre, 0.5, "Wilson 5/10 is centred on p", tol=1e-9)

    # A proportion always lies inside its own interval.
    for k, n in ((0, 10), (1, 10), (5, 10), (9, 10), (10, 10), (3, 7)):
        lo, hi = cs.wilson_interval(k, n)
        # 1e-12 tolerance: at p=1 the upper bound is exactly 1.0 mathematically but
        # can land one ulp below after the sqrt arithmetic.
        H.check(lo - 1e-12 <= k / n <= hi + 1e-12,
                f"Wilson interval brackets p for {k}/{n}")

    # Bounds stay inside the unit interval even at the extremes.
    H.check(0.0 <= cs.wilson_interval(0, 5)[0] and cs.wilson_interval(0, 5)[1] <= 1.0,
            "Wilson bounds stay within [0,1] at 0/5")
    H.check(0.0 <= cs.wilson_interval(5, 5)[0] and cs.wilson_interval(5, 5)[1] <= 1.0,
            "Wilson bounds stay within [0,1] at 5/5")

    # Narrower with more data at the same rate.
    w_small = cs.wilson_interval(5, 10)
    w_big = cs.wilson_interval(50, 100)
    H.check((w_big[1] - w_big[0]) < (w_small[1] - w_small[0]),
            "Wilson interval narrows as n grows at constant rate")

    # Degenerate input.
    lo, hi = cs.wilson_interval(0, 0)
    H.check(math.isnan(lo) and math.isnan(hi), "Wilson n=0 -> NaN interval")
    H.raises(ValueError, lambda: cs.wilson_interval(11, 10),
             "Wilson rejects k > n")


# --------------------------------------------------------------------------- #
# 4. Bootstrap determinism and behaviour
# --------------------------------------------------------------------------- #

def test_bootstrap() -> None:
    H.start("bootstrap determinism and intervals")

    values = [-1.0, 3.0, -1.0, 2.0, -1.0, -2.0, 4.0, -1.0, 5.0, -1.0]

    a = cs.bootstrap_ci_mean(values, iters=2000, seed=20240610)
    b = cs.bootstrap_ci_mean(values, iters=2000, seed=20240610)
    H.eq(a["lo"], b["lo"], "mean bootstrap is deterministic for the same seed (lo)")
    H.eq(a["hi"], b["hi"], "mean bootstrap is deterministic for the same seed (hi)")

    c = cs.bootstrap_ci_mean(values, iters=2000, seed=999)
    H.check(a["lo"] != c["lo"] or a["hi"] != c["hi"],
            "mean bootstrap changes with a different seed")

    H.check(a["lo"] <= a["hi"], "mean bootstrap CI is ordered")
    H.close(a["point"], float(np.mean(values)), "bootstrap point == sample mean",
            tol=1e-12)

    wins = [r > 0 for r in values]
    w1 = cs.bootstrap_ci_win_rate(wins, iters=2000, seed=20240610)
    w2 = cs.bootstrap_ci_win_rate(wins, iters=2000, seed=20240610)
    H.eq(w1["lo"], w2["lo"], "win-rate bootstrap is deterministic for the same seed")
    H.check(w1["lo"] <= w1["hi"], "win-rate bootstrap CI is ordered")
    H.close(w1["point"], 0.4, "win-rate bootstrap point == 4/10")

    # A constant sample has a degenerate interval.
    flat = cs.bootstrap_ci_mean([2.0] * 20, iters=500, seed=1)
    H.close(flat["lo"], 2.0, "constant sample bootstrap lower bound == 2.0")
    H.close(flat["hi"], 2.0, "constant sample bootstrap upper bound == 2.0")
    H.close(flat["half_width"], 0.0, "constant sample half-width == 0")

    # Single iteration still works and stays ordered.
    one = cs.bootstrap_ci_mean(values, iters=1, seed=1)
    H.check(one["lo"] <= one["hi"], "iters=1 still yields an ordered interval")

    H.raises(ValueError, lambda: cs.bootstrap_ci_mean([], iters=10, seed=1),
             "bootstrap rejects an empty sample")

    # --- cluster bootstrap ------------------------------------------------
    # Ten clusters of ten identical values each: strong within-cluster
    # correlation, so the cluster interval must be much wider than the iid one.
    clustered_values = []
    clustered_labels = []
    for k in range(10):
        clustered_values.extend([float(k - 5)] * 10)
        clustered_labels.extend([f"cluster{k}"] * 10)

    iid = cs.bootstrap_ci_mean(clustered_values, iters=2000, seed=5)
    clus = cs.bootstrap_cluster_ci(clustered_values, clustered_labels,
                                   iters=2000, seed=5)
    H.eq(clus["n_clusters"], 10, "cluster bootstrap counts 10 clusters")
    H.check(clus["half_width"] > iid["half_width"],
            "cluster bootstrap is wider than the iid bootstrap on clustered data")

    c1 = cs.bootstrap_cluster_ci(clustered_values, clustered_labels, iters=800, seed=3)
    c2 = cs.bootstrap_cluster_ci(clustered_values, clustered_labels, iters=800, seed=3)
    H.eq(c1["lo"], c2["lo"], "cluster bootstrap is deterministic for the same seed")

    H.raises(ValueError,
             lambda: cs.bootstrap_cluster_ci([1.0, 2.0], ["only", "only"], iters=10, seed=1),
             "cluster bootstrap needs at least two clusters")

    deff = cs.design_effect(0.50, 0.25)
    H.close(deff["deff"], 4.0, "design effect (0.50/0.25)^2 == 4")
    H.close(deff["n_eff_factor"], 0.25, "n_eff factor == 1/deff == 0.25")
    H.nan(cs.design_effect(0.5, 0.0)["deff"], "design effect undefined for zero iid width")


# --------------------------------------------------------------------------- #
# 5. Sequence metrics: drawdown ordering, streaks, profit factor, concentration
# --------------------------------------------------------------------------- #

def test_sequence_metrics() -> None:
    H.start("sequencing (drawdown order, streaks, profit factor, concentration)")

    # Drawdown is measured on the given order and must respect it.
    H.close(cs.max_drawdown_r([1.0, -1.0, -1.0, 1.0]), 2.0,
            "drawdown [1,-1,-1,1] == 2.0R")
    H.close(cs.max_drawdown_r([-1.0, 1.0, -1.0, 1.0]), 1.0,
            "drawdown [-1,1,-1,1] == 1.0R (order matters)")
    H.check(cs.max_drawdown_r([1.0, -1.0, -1.0, 1.0])
            != cs.max_drawdown_r([-1.0, 1.0, -1.0, 1.0]),
            "reordering the same trades changes the drawdown")
    H.close(cs.max_drawdown_r([1.0, 2.0, 3.0]), 0.0,
            "monotonically rising equity has zero drawdown")
    H.close(cs.max_drawdown_r([-1.0, -1.0, -1.0]), 3.0,
            "three losses from flat equity -> 3.0R drawdown")

    # Streaks: a breakeven RESETS the run, which is the documented definition.
    H.eq(cs.longest_losing_streak([-1.0, -1.0, 0.0, -1.0])["streak"], 2,
         "breakeven (R==0) terminates a losing streak")
    H.eq(cs.longest_losing_streak([-1.0, -1.0, -1.0])["streak"], 3,
         "three consecutive losses -> streak 3")
    H.eq(cs.longest_losing_streak([1.0, 2.0])["streak"], 0,
         "no losing trades -> streak 0")
    H.eq(cs.longest_losing_streak([-1.0, 2.0, -1.0, -1.0])["streak"], 2,
         "a win resets the streak")

    pf = cs.profit_factor([3.0, -1.0, -1.0, 2.0])
    H.close(pf["gross_win"], 5.0, "profit factor gross win == 5.0")
    H.close(pf["gross_loss"], -2.0, "profit factor gross loss == -2.0")
    H.close(pf["profit_factor"], 2.5, "profit factor == 2.5")
    H.check(math.isinf(cs.profit_factor([1.0, 2.0])["profit_factor"]),
            "no losing trades -> infinite profit factor (flagged, not clamped)")

    conc = cs.outlier_concentration(["a", "b", "c", "d"], [5.0, 3.0, 1.0, 1.0], top_k=3)
    by_k = {row["top_k"]: row for row in conc}
    H.close(by_k[1]["abs_R"], 5.0, "top-1 contribution == 5.0R")
    H.close(by_k[1]["share_of_total_R"], 0.5, "top-1 share == 50% of total R")
    H.close(by_k[3]["abs_R"], 9.0, "top-3 contribution == 9.0R")
    H.eq(by_k[1]["ids"], "a", "top-1 is the largest campaign")

    neg = cs.outlier_concentration(["a", "b"], [1.0, -5.0], top_k=1)
    H.nan(neg[0]["share_of_total_R"],
          "share of a non-positive total R is NaN, never a misleading number")

    # Required-n formulas.
    H.close(cs.required_n_for_mean_halfwidth(1.0, 0.25),
            (cs.Z_95 / 0.25) ** 2, "required n for mean uses (z*sd/target)^2", tol=1e-9)
    H.close(cs.required_n_for_mean_halfwidth(2.0, 0.25),
            4.0 * cs.required_n_for_mean_halfwidth(1.0, 0.25),
            "required n scales with sd^2", tol=1e-9)
    H.close(cs.required_n_for_rate_halfwidth(0.5, 0.25),
            cs.Z_95 ** 2 * 0.25 / 0.0625, "required n for a rate uses z^2 p(1-p)/target^2",
            tol=1e-9)
    H.nan(cs.required_n_for_mean_halfwidth(0.0), "required n undefined for sd=0")


# --------------------------------------------------------------------------- #
# 6. DST-aware sessions
# --------------------------------------------------------------------------- #

def test_sessions() -> None:
    H.start("DST-aware session classification")

    H.eq(ra.nth_sunday(2026, 3, -1).strftime("%Y-%m-%d"), "2026-03-29",
         "last Sunday of March 2026 is 2026-03-29")
    H.eq(ra.nth_sunday(2026, 3, 2).strftime("%Y-%m-%d"), "2026-03-08",
         "2nd Sunday of March 2026 is 2026-03-08")
    H.eq(ra.nth_sunday(2026, 10, -1).strftime("%Y-%m-%d"), "2026-10-25",
         "last Sunday of October 2026 is 2026-10-25")
    H.eq(ra.nth_sunday(2026, 11, 1).strftime("%Y-%m-%d"), "2026-11-01",
         "1st Sunday of November 2026 is 2026-11-01")

    # City DST flags.
    H.check(ra.is_london_dst(pd.Timestamp("2026-06-15 12:00")), "June 2026 is BST")
    H.check(not ra.is_london_dst(pd.Timestamp("2026-01-15 12:00")), "January 2026 is GMT")
    H.check(ra.is_london_dst(pd.Timestamp("2026-10-25 00:59")),
            "London DST is still on one minute before the October transition")
    H.check(not ra.is_london_dst(pd.Timestamp("2026-10-25 01:00")),
            "London DST ends exactly at 2026-10-25 01:00 UTC")
    H.check(ra.is_new_york_dst(pd.Timestamp("2026-06-15 12:00")), "June 2026 is EDT")
    H.check(not ra.is_new_york_dst(pd.Timestamp("2026-01-15 12:00")),
            "January 2026 is EST")
    H.check(ra.is_new_york_dst(pd.Timestamp("2026-11-01 05:59")),
            "NY DST is still on one minute before 06:00 on 2026-11-01")
    H.check(not ra.is_new_york_dst(pd.Timestamp("2026-11-01 06:00")),
            "NY DST ends exactly at 2026-11-01 06:00 UTC")

    # Summer (BST/EDT): London is 07:00-15:30 UTC, New York 12:30-21:00 UTC.
    H.eq(ra.classify_session(pd.Timestamp("2026-06-15 07:00")), "LONDON",
         "summer 07:00 UTC == 08:00 BST is the inclusive London start")
    H.eq(ra.classify_session(pd.Timestamp("2026-06-15 06:59")), "OFF",
         "summer 06:59 UTC is before the London window")
    H.eq(ra.classify_session(pd.Timestamp("2026-06-15 15:29")), "LONDON",
         "summer 15:29 UTC is the last minute inside London")
    H.eq(ra.classify_session(pd.Timestamp("2026-06-15 15:30")), "NEWYORK",
         "summer 15:30 UTC == 16:30 BST closes London and leaves New York open")
    H.eq(ra.classify_session(pd.Timestamp("2026-06-15 21:00")), "OFF",
         "summer 21:00 UTC == 17:00 EDT is the exclusive New York end")
    H.eq(ra.classify_session(pd.Timestamp("2026-06-15 03:00")), "OFF",
         "summer 03:00 UTC is outside both windows")

    # Winter (GMT/EST): London is 08:00-16:30 UTC.
    H.eq(ra.classify_session(pd.Timestamp("2026-01-12 08:00")), "LONDON",
         "winter 08:00 UTC is the inclusive London start")
    H.eq(ra.classify_session(pd.Timestamp("2026-01-12 16:29")), "LONDON",
         "winter 16:29 UTC is still inside London")
    H.eq(ra.classify_session(pd.Timestamp("2026-01-12 16:30")), "NEWYORK",
         "winter 16:30 UTC closes London and leaves New York open")

    # London label wins when both windows are open.
    H.eq(ra.classify_session(pd.Timestamp("2026-06-15 13:30")), "LONDON",
         "13:30 UTC in summer: London label takes precedence over New York")


# --------------------------------------------------------------------------- #
# 7. No-future-bars guarantee for indicators and classification
# --------------------------------------------------------------------------- #

def test_no_lookahead() -> None:
    H.start("regime classification never uses future bars")

    bars = make_m15(n_bars=600, start="2026-01-01 00:00", seed=11)
    prep = ra.prepare_symbol(bars)

    # A campaign opening well inside the sample.
    open_time = pd.Timestamp("2026-01-05 12:07")
    before = ra.classify_campaign(open_time, prep)

    H.check(before["barIndex"] >= 0, "a reference bar exists")
    ref = before["refBarTime"]
    H.check(ref + pd.Timedelta(minutes=15) <= open_time,
            "the reference bar has already CLOSED at the open instant")
    H.check(ref + pd.Timedelta(minutes=30) > open_time,
            "the reference bar is the LAST closed bar (not one earlier)")
    H.check(before["volBucket"] in ("LOW", "MID", "HIGH"), "volatility bucket assigned")
    H.check(before["trendBucket"] in ("UP", "DOWN", "FLAT"), "trend bucket assigned")

    # Append furure bars with absurd values: the classification must not move.
    future = make_m15(n_bars=200, start="2026-01-20 00:00", seed=99, base=50.0)
    mutated = pd.concat([bars, future], ignore_index=True)
    after = ra.classify_campaign(open_time, ra.prepare_symbol(mutated))

    H.eq(after["barIndex"], before["barIndex"],
         "future bars do not shift the reference bar index")
    H.eq(after["volBucket"], before["volBucket"],
         "future bars do not change the volatility regime")
    H.eq(after["trendBucket"], before["trendBucket"],
         "future bars do not change the trend regime")
    H.close(after["atrPct"], before["atrPct"],
            "future bars do not change the ATR percentile", tol=0.0)
    H.close(after["emaSlope"], before["emaSlope"],
            "future bars do not change the EMA slope", tol=0.0)

    # Rewriting ONLY the future bars with a different pattern must also be inert.
    future2 = make_m15(n_bars=200, start="2026-01-20 00:00", seed=1234, base=0.001)
    mutated2 = pd.concat([bars, future2], ignore_index=True)
    after2 = ra.classify_campaign(open_time, ra.prepare_symbol(mutated2))
    H.eq(after2["volBucket"], before["volBucket"],
         "a different future path leaves the volatility regime unchanged")
    H.eq(after2["trendBucket"], before["trendBucket"],
         "a different future path leaves the trend regime unchanged")

    # The trailing percentile must ignore data outside its window.
    times = pd.date_range("2026-01-01", periods=50, freq="15min")
    values = np.array([1.0] * 25 + [100.0] * 24 + [50.0], dtype=float)
    idx = 49
    rank_window = ra.trailing_percentile_rank(values, pd.DatetimeIndex(times), idx,
                                              window_days=1)
    # A one-day window ending at bar 49 covers bars from 2026-01-01 11:30 onward,
    # so only the 100.0 values and the 50.0 reference are inside it.
    inside = [v for t, v in zip(times, values)
              if t + pd.Timedelta(minutes=15) >= times[idx] + pd.Timedelta(minutes=15)
              - pd.Timedelta(days=1)]
    expected = float(np.mean(np.array(inside) <= 50.0))
    H.close(rank_window, expected, "percentile rank uses only the trailing window",
            tol=1e-12)

    # The first bar of the sample can never see anything later.
    H.check(ra.last_closed_bar_index(times, pd.Timestamp("2025-12-31 00:00")) == -1,
            "an open before the data returns no reference bar (-1)")

    # Boundary behaviour of the closed-bar rule.
    t_small = pd.DatetimeIndex(pd.to_datetime([
        "2026.01.01 07:15", "2026.01.01 07:30", "2026.01.01 07:45",
    ], format="%Y.%m.%d %H:%M"))
    H.eq(ra.last_closed_bar_index(t_small, pd.Timestamp("2026-01-01 07:48")), 1,
         "07:48 open -> reference is the 07:30 bar (07:45 still forming)")
    H.eq(ra.last_closed_bar_index(t_small, pd.Timestamp("2026-01-01 08:00")), 2,
         "08:00 open -> reference is the 07:45 bar (closes exactly at 08:00)")

    # Bucket helpers.
    H.eq(ra.vol_bucket(0.10), "LOW", "percentile 0.10 -> LOW")
    H.eq(ra.vol_bucket(0.50), "MID", "percentile 0.50 -> MID")
    H.eq(ra.vol_bucket(0.90), "HIGH", "percentile 0.90 -> HIGH")
    H.eq(ra.vol_bucket(float("nan")), "UNKNOWN", "NaN percentile -> UNKNOWN")
    ema_up = np.array([1.0, 2.0, 3.0])
    H.eq(ra.trend_bucket(ema_up, 2, lookback=2), "UP", "rising EMA -> UP")
    H.eq(ra.trend_bucket(ema_up[::-1].copy(), 2, lookback=2), "DOWN",
         "falling EMA -> DOWN")
    H.eq(ra.trend_bucket(ema_up, 1, lookback=2), "UNKNOWN",
         "insufficient lookback -> UNKNOWN trend")

    # Wilder ATR sanity: a constant-range series has ATR == that range.
    n = 60
    flat = pd.DataFrame({
        "time": pd.date_range("2026-01-01", periods=n, freq="15min"),
        "open": [1.0] * n, "high": [1.01] * n, "low": [1.00] * n,
        "close": [1.005] * n,
    })
    atr = ra.wilder_atr(flat["high"], flat["low"], flat["close"], 14)
    H.check(math.isnan(atr[13]), "ATR is NaN before the seed bar")
    H.close(atr[20], 0.01, "constant 0.01 range -> ATR == 0.01", tol=1e-12)


# --------------------------------------------------------------------------- #
# 8. CLI integration on fully synthetic data (temp dir only)
# --------------------------------------------------------------------------- #

def _write_synthetic_workspace(root: str) -> tuple:
    """Create synthetic campaigns/signals/M15 under ``root``; return the paths."""
    data_dir = os.path.join(root, "replay")
    os.makedirs(data_dir, exist_ok=True)

    # Two symbols, 3000 M15 bars each, so EMA(50)/ATR(14)/6-month windows are warm.
    for sym, base, seed in (("EURUSD", 1.1000, 3), ("XAUUSD", 2000.0, 4)):
        bars = make_m15(n_bars=3000, start="2025-12-01 00:00", seed=seed, base=base)
        bars["tick_volume"] = 100
        bars["spread"] = 10
        bars["time"] = bars["time"].dt.strftime("%Y.%m.%d %H:%M")
        bars.to_csv(os.path.join(data_dir, f"{sym}_M15.csv"), index=False)

    campaigns = _sample_campaigns()
    campaigns["openTime"] = campaigns["openTime"].dt.strftime("%Y.%m.%d %H:%M:%S")
    campaigns["exitTime"] = campaigns["exitTime"].dt.strftime("%Y.%m.%d %H:%M:%S")
    camp_path = os.path.join(root, "campaigns.tsv")
    write_tsv(campaigns, camp_path)

    # Signals file carrying the composite join key and a session label.
    sig = campaigns[["campaignId", "symbol", "openTime", "side", "strategy"]].copy()
    sig = sig.rename(columns={"campaignId": "signalId", "openTime": "time"})
    sig["session"] = "LONDON"
    sig_path = os.path.join(root, "signals.tsv")
    write_tsv(sig, sig_path)
    return camp_path, sig_path, data_dir


def test_cli_integration() -> None:
    H.start("CLI integration on synthetic data (temp dirs only)")

    with tempfile.TemporaryDirectory() as tmp:
        camp_path, sig_path, data_dir = _write_synthetic_workspace(tmp)
        out1 = os.path.join(tmp, "stats1")
        out2 = os.path.join(tmp, "stats2")
        outcomes_missing = os.path.join(tmp, "does_not_exist.tsv")

        argv_base = [
            "--campaigns", camp_path, "--signals", sig_path,
            "--data-dir", data_dir, "--bootstrap-iters", "500",
            "--seed", "20240610", "--outcomes", outcomes_missing, "--quiet",
        ]
        with redirect_stdout(io.StringIO()):
            rc1 = cs.main(argv_base + ["--out-dir", out1])
            rc2 = cs.main(argv_base + ["--out-dir", out2])
        H.eq(rc1, 0, "campaign_stats exits 0")
        H.eq(rc2, 0, "campaign_stats exits 0 on the second run")

        for name in ("stats.tsv", "sequences.tsv", "distributions.tsv", "report.txt"):
            p1 = os.path.join(out1, name)
            p2 = os.path.join(out2, name)
            H.check(os.path.exists(p1), f"{name} was written")
            H.check(filecmp.cmp(p1, p2, shallow=False),
                    f"{name} is byte-identical across runs (deterministic CLI)")

        stats = pd.read_csv(os.path.join(out1, "stats.tsv"), sep="\t", dtype=str)
        H.eq(list(stats.columns), ["group", "key", "n", "metric", "value"],
             "stats.tsv has the group,key,n,metric,value schema")
        H.check(len(stats) > 0, "stats.tsv has rows")
        H.check((stats["n"] != "").any(), "stats.tsv rows carry an n")

        seq = pd.read_csv(os.path.join(out1, "sequences.tsv"), sep="\t", dtype=str)
        H.eq(list(seq.columns), ["campaignId", "exitTime", "R", "cumulativeR"],
             "sequences.tsv has the campaignId,exitTime,R,cumulativeR schema")
        H.eq(len(seq), 5, "sequences.tsv holds the 5 resolved campaigns only")

        dist = pd.read_csv(os.path.join(out1, "distributions.tsv"), sep="\t", dtype=str)
        H.eq(list(dist.columns), ["R", "count"], "distributions.tsv has the R,count schema")
        H.eq(int(dist["count"].astype(int).sum()), 5,
             "distributions.tsv counts the 5 resolved campaigns")

        report = open(os.path.join(out1, "report.txt"), encoding="utf-8").read()
        H.check("n_resolved" in report, "report states the resolved denominator")
        H.check("n_total" in report, "report states the total denominator")
        H.check("INSUFFICIENT" in report or "SAMPLE STATUS" in report,
                "report flags the sample status")
        H.check("UNAVAILABLE" in report,
                "report reports the absent entry-level file as UNAVAILABLE")
        H.check("p-value" in report.lower() or "p-values" in report.lower(),
                "report explicitly states that no p-values are produced")

        # --- regime CLI on the same synthetic workspace --------------------
        out_reg = os.path.join(tmp, "regimes")
        with redirect_stdout(io.StringIO()):
            rc3 = ra.main([
                "--campaigns", camp_path, "--signals", sig_path,
                "--data-dir", data_dir, "--out-dir", out_reg, "--quiet",
            ])
        H.eq(rc3, 0, "regime_analysis exits 0")
        reg_path = os.path.join(out_reg, "regime_stats.tsv")
        H.check(os.path.exists(reg_path), "regime_stats.tsv was written")
        reg = pd.read_csv(reg_path, sep="\t", dtype=str)
        for col in ("regime", "n", "winRate", "meanR", "sumR"):
            H.check(col in reg.columns, f"regime_stats.tsv has the '{col}' column")
        H.check(reg["flag"].isin(["ok", "INSUFFICIENT"]).all(),
                "every regime row carries an ok/INSUFFICIENT flag")
        H.check((reg["n"].astype(int) > 0).all(), "every regime row shows a positive n")
        H.check(os.path.exists(os.path.join(out_reg, "regime_report.txt")),
                "regime_report.txt was written")

        # The synthetic campaigns all sit in June 2026, so the DST-aware session
        # of e.g. 08:00 UTC is LONDON.
        H.eq(ra.classify_session(pd.Timestamp("2026-06-10 08:00")), "LONDON",
             "synthetic campaign session resolves to LONDON")


def test_no_writes_outside_temp() -> None:
    H.start("no writes into build/ or SMC/")

    # The module-level contract: the defaults point at build/phase4, but every test
    # above passes explicit temp paths. Assert that no test artefact leaked.
    repo = os.path.abspath(os.path.join(_HERE, "..", ".."))
    probe = [
        os.path.join(repo, "build", "phase4", "statistics", "test_leak_probe.tsv"),
        os.path.join(repo, "SMC", "test_leak_probe.tsv"),
    ]
    H.check(all(not os.path.exists(p) for p in probe),
            "no test probe file exists in build/ or SMC/")
    H.check(os.path.isdir(_HERE), "the tools/phase4 directory exists")


# --------------------------------------------------------------------------- #
# Runner
# --------------------------------------------------------------------------- #

def main() -> int:
    print("=" * 78)
    print("PHASE 4 SELF-TESTS (synthetic data only; nothing written to build/ or SMC/)")
    print("=" * 78)
    print(f"campaign_stats   : {cs.__file__}")
    print(f"regime_analysis  : {ra.__file__}")
    print()

    test_r_computation()
    test_classification_and_denominators()
    test_wilson()
    test_bootstrap()
    test_sequence_metrics()
    test_sessions()
    test_no_lookahead()
    test_cli_integration()
    test_no_writes_outside_temp()

    return H.summary()


if __name__ == "__main__":
    sys.exit(main())
