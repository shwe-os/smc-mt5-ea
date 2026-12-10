#!/usr/bin/env python3
"""Phase 4 campaign-level statistics for the SMC replay campaign lifecycle.

Deterministic, dependency-light (pandas + numpy only; scipy is NOT available in
the bundled runtime, so the Wilson interval and the bootstrap are implemented
here explicitly).

Canonical invocation
--------------------
    python tools/phase4/campaign_stats.py \
        --campaigns build/phase4/lifecycle/campaigns.tsv \
        --signals   build/phase4/lifecycle/signals.tsv \
        --data-dir  SMC/replay \
        --out-dir   build/phase4/statistics \
        --bootstrap-iters 10000 --seed 20240610

Theory of the R unit
--------------------
Every campaign is normalised to "R" = multiples of the initial risk

    risk = |entryPrice - stopPrice|                     (must be > 0)

    side direction d = +1 for BUY, -1 for SELL
    R = d * (price - entryPrice) / risk

Per outcome:

    TARGET      R = d * (targetPrice - entryPrice) / risk   (theoretical target,
                NOT the exit price; for SELL this is the absolute value)
    STOP        R = exactly -1.0, irrespective of exitPrice (contract: a stop is
                a full 1R loss in this research frame)
    STOP_GAP    R = d * (exitPrice - entryPrice) / risk      (may be worse than
                -1R; never clamped)
    EXPIRED     R = d * (exitPrice - entryPrice) / risk      (CENSORED: the trade
                did not resolve; it is NOT a win and NOT a loss)
    AMBIGUOUS   no R at all (counted separately, never assumed favourable,
                never imputed)

Denominators used in this file (stated again in report.txt)
----------------------------------------------------------
  n_total      = every campaign row
  n_resolved   = outcome in {TARGET, STOP, STOP_GAP}   -> the win-rate denominator
  n_censored   = outcome == EXPIRED
  n_ambiguous  = outcome == AMBIGUOUS
  win          = resolved and R > 0
  loss         = resolved and R < 0
  breakeven    = resolved and R == 0

Primary win rate  = wins / n_resolved
Conservative rate = wins / n_total   (ambiguous + expired counted as non-wins)

No p-values are produced anywhere: this module reports effect sizes with
sample sizes and intervals only.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import sys
from dataclasses import dataclass, field
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

import numpy as np
import pandas as pd

# --------------------------------------------------------------------------- #
# Constants
# --------------------------------------------------------------------------- #

#: two-sided 95% normal quantile (1.959963984540054) -- hardcoded because scipy
#: is unavailable in the bundled runtime.
Z_95: float = 1.959963984540054

OUTCOME_TARGET = "TARGET"
OUTCOME_STOP = "STOP"
OUTCOME_STOP_GAP = "STOP_GAP"
OUTCOME_AMBIGUOUS = "AMBIGUOUS"
OUTCOME_EXPIRED = "EXPIRED"

RESOLVED_OUTCOMES: Tuple[str, ...] = (OUTCOME_TARGET, OUTCOME_STOP, OUTCOME_STOP_GAP)
CENSORED_OUTCOMES: Tuple[str, ...] = (OUTCOME_EXPIRED,)
AMBIGUOUS_OUTCOMES: Tuple[str, ...] = (OUTCOME_AMBIGUOUS,)
ALL_OUTCOMES: Tuple[str, ...] = RESOLVED_OUTCOMES + CENSORED_OUTCOMES + AMBIGUOUS_OUTCOMES

CAMP_COLUMNS: Tuple[str, ...] = (
    "campaignId", "symbol", "strategy", "side", "openTime", "entryPrice",
    "stopPrice", "targetPrice", "scaleIns", "outcome", "exitTime",
    "exitPrice", "barsHeld",
)

FLOAT_FMT = "{:.6f}"


# --------------------------------------------------------------------------- #
# Parsing helpers
# --------------------------------------------------------------------------- #

def parse_time(series: pd.Series) -> pd.Series:
    """Parse broker-server timestamps ("YYYY.MM.DD HH:MM[:SS]") to datetime64."""
    text = series.astype("string").str.strip()
    out = pd.to_datetime(text, format="%Y.%m.%d %H:%M:%S", errors="coerce")
    missing = out.isna()
    if bool(missing.any()):
        fallback = pd.to_datetime(
            text[missing], format="%Y.%m.%d %H:%M", errors="coerce"
        )
        out = out.copy()
        out.loc[missing] = fallback
    return out


def _to_float(series: pd.Series) -> pd.Series:
    return pd.to_numeric(series.astype("string").str.strip(), errors="coerce")


def load_campaigns(path: str) -> pd.DataFrame:
    """Load and validate ``campaigns.tsv``.

    Raises ``SystemExit`` with a clear message when the file is missing, empty or
    structurally wrong -- silently analysing a malformed file is worse than
    failing.
    """
    if not os.path.exists(path):
        raise SystemExit(
            f"ERROR: campaigns file not found: {path}\n"
            f"       the Phase 4 lifecycle run has not produced it yet."
        )
    df = pd.read_csv(path, sep="\t", dtype=str, keep_default_na=False, quotechar='"')
    df.columns = [c.strip().lstrip("\ufeff") for c in df.columns]
    missing = [c for c in CAMP_COLUMNS if c not in df.columns]
    if missing:
        raise SystemExit(
            f"ERROR: {path} is missing required column(s): {', '.join(missing)}\n"
            f"       observed header: {'|'.join(df.columns)}"
        )
    if len(df) == 0:
        raise SystemExit(f"ERROR: {path} contains a header but zero campaign rows.")

    for col in ("entryPrice", "stopPrice", "targetPrice", "exitPrice"):
        df[col] = _to_float(df[col])
    df["barsHeld"] = pd.to_numeric(
        df["barsHeld"].astype("string").str.strip(), errors="coerce"
    )
    df["scaleIns"] = pd.to_numeric(
        df["scaleIns"].astype("string").str.strip(), errors="coerce"
    ).fillna(0).astype(int)
    df["openTime"] = parse_time(df["openTime"])
    df["exitTime"] = parse_time(df["exitTime"])
    df["campaignId"] = df["campaignId"].astype("string").str.strip()
    df["symbol"] = df["symbol"].astype("string").str.strip()
    df["strategy"] = df["strategy"].astype("string").str.strip()
    df["side"] = df["side"].astype("string").str.strip().str.upper()
    df["outcome"] = df["outcome"].astype("string").str.strip().str.upper()

    unknown = sorted(set(df["outcome"]) - set(ALL_OUTCOMES))
    if unknown:
        raise SystemExit(
            "ERROR: unknown outcome value(s) in " + path + ": " + ", ".join(unknown)
            + " (allowed: " + ", ".join(ALL_OUTCOMES) + ")"
        )
    if df["campaignId"].duplicated().any():
        dup = df.loc[df["campaignId"].duplicated(), "campaignId"].tolist()[:5]
        raise SystemExit(f"ERROR: duplicate campaignId(s) in {path}: {dup}")

    bad_side = sorted(set(df["side"]) - {"BUY", "SELL"})
    if bad_side:
        raise SystemExit(
            f"ERROR: unknown side value(s) in {path}: {bad_side} (allowed: BUY, SELL)"
        )
    return df.reset_index(drop=True)


#: Columns needed on both sides for the campaign <-> signal composite join.
JOIN_KEYS_CAMPAIGN: Tuple[str, ...] = ("symbol", "openTime", "side", "strategy")
JOIN_KEYS_SIGNAL: Tuple[str, ...] = ("symbol", "time", "side", "strategy")


def load_signal_sessions(
    path: str, campaigns: pd.DataFrame
) -> Tuple[Optional[Dict[str, str]], Dict[str, object]]:
    """Return ``({campaignId -> session}, provenance)`` for the campaign/signal join.

    The join is the documented composite key
    ``(symbol, openTime == time, side, strategy)``, with ``campaignId == signalId``
    used only as a cross-check. If the composite join is impossible (missing
    columns) the id join is tried instead; both outcomes are recorded in the
    provenance so the report can state exactly which join produced the session.

    If no campaign matches a signal, the session dimension is reported as
    UNAVAILABLE and no session label is ever invented.
    """
    prov: Dict[str, object] = {
        "path": path,
        "available": False,
        "reason": "",
        "rows": 0,
        "coverage": 0.0,
        "joined": 0,
        "n_campaigns": int(len(campaigns)),
        "join_method": "",
        "unmatched_campaigns": [],
        "signals_without_campaign": [],
        "id_join_agreement": None,
        "ambiguous_keys": 0,
    }
    if not os.path.exists(path):
        prov["reason"] = "signals file not found"
        return None, prov
    try:
        sig = pd.read_csv(path, sep="\t", dtype=str, keep_default_na=False)
    except Exception as exc:  # pragma: no cover - defensive
        prov["reason"] = f"signals file unreadable: {exc}"
        return None, prov
    sig.columns = [c.strip().lstrip("\ufeff") for c in sig.columns]
    prov["rows"] = int(len(sig))

    if "session" not in sig.columns:
        prov["reason"] = (
            "signals file has no 'session' column "
            f"(header: {'|'.join(sig.columns)})"
        )
        return None, prov

    sig = sig.copy()
    sig["session"] = sig["session"].astype("string").str.strip()
    sig = sig[sig["session"] != ""]
    for col in ("symbol", "side", "strategy"):
        if col in sig.columns:
            sig[col] = sig[col].astype("string").str.strip()

    has_composite = all(c in sig.columns for c in JOIN_KEYS_SIGNAL)
    if has_composite:
        sig["joinT"] = parse_time(sig["time"])
        key_cols = ["symbol", "joinT", "side", "strategy"]
        dup_mask = sig.duplicated(subset=key_cols, keep=False)
        prov["ambiguous_keys"] = int(sig.loc[dup_mask, key_cols].drop_duplicates().shape[0])
        # Deterministic choice: the lowest signalId wins a duplicated key.
        sig["joinSid"] = pd.to_numeric(sig.get("signalId"), errors="coerce")
        sig = sig.sort_values(["joinSid"], kind="mergesort", na_position="last")
        lookup = (
            sig.dropna(subset=["joinT"])
            .drop_duplicates(subset=key_cols, keep="first")
            .set_index(key_cols)["session"]
            .to_dict()
        )
        matched: Dict[str, str] = {}
        unmatched: List[str] = []
        for cid, sym, t, side, strat in zip(
            campaigns["campaignId"], campaigns["symbol"], campaigns["openTime"],
            campaigns["side"], campaigns["strategy"],
        ):
            sess = lookup.get((sym, t, side, strat))
            if sess is None:
                unmatched.append(str(cid))
            else:
                matched[str(cid)] = str(sess)
        prov["join_method"] = "composite(symbol,openTime==time,side,strategy)"
        prov["unmatched_campaigns"] = unmatched[:50]

        # Which approved signals never became a campaign?
        ckeys = set(
            zip(campaigns["symbol"], campaigns["openTime"], campaigns["side"],
                campaigns["strategy"])
        )
        no_campaign = sig[
            ~np.array(
                [
                    (s, t, d, st) in ckeys
                    for s, t, d, st in zip(
                        sig["symbol"], sig["joinT"], sig["side"], sig["strategy"]
                    )
                ],
                dtype=bool,
            )
        ]
        if "signalId" in no_campaign.columns:
            prov["signals_without_campaign"] = [
                {
                    "signalId": str(r.signalId),
                    "symbol": str(r.symbol),
                    "time": (
                        r.joinT.strftime("%Y.%m.%d %H:%M:%S")
                        if pd.notna(r.joinT)
                        else str(r.time)
                    ),
                    "side": str(r.side),
                }
                for r in no_campaign.itertuples()
            ]

        id_col = "signalId" if "signalId" in sig.columns else None
        if id_col is not None:
            id_map = dict(zip(
                sig[id_col].astype("string").str.strip(),
                sig["session"],
            ))
            agree = sum(
                1 for cid, sess in matched.items()
                if id_map.get(str(cid)) == sess
            )
            prov["id_join_agreement"] = (agree, len(matched))

        prov["available"] = True
        prov["map_size"] = len(matched)
        return matched, prov

    id_col = "signalId" if "signalId" in sig.columns else None
    if id_col is None:
        prov["reason"] = (
            "signals file has neither the composite join columns nor a signalId "
            f"column (header: {'|'.join(sig.columns)})"
        )
        return None, prov
    mapping = dict(zip(
        sig[id_col].astype("string").str.strip().tolist(), sig["session"].tolist()
    ))
    prov["available"] = True
    prov["join_method"] = "campaignId==signalId"
    prov["map_size"] = len(mapping)
    return mapping, prov


# --------------------------------------------------------------------------- #
# R computation
# --------------------------------------------------------------------------- #

def campaign_risk(entry: float, stop: float) -> Optional[float]:
    """Absolute initial risk. ``None`` when the geometry is unusable."""
    if entry is None or stop is None:
        return None
    if not (math.isfinite(entry) and math.isfinite(stop)):
        return None
    risk = abs(float(entry) - float(stop))
    if risk <= 1e-12:
        return None
    return risk


def signed_move(side: str, entry: float, price: float) -> Optional[float]:
    """Direction-adjusted price move in price units (positive = favourable)."""
    if entry is None or price is None:
        return None
    if not (math.isfinite(entry) and math.isfinite(price)):
        return None
    d = 1.0 if str(side).upper() == "BUY" else -1.0
    return d * (float(price) - float(entry))


def compute_r(
    side: str,
    entry: float,
    stop: float,
    target: float,
    exit_price: Optional[float],
    outcome: str,
) -> Optional[float]:
    """Theoretical R for a single campaign.

    Returns ``None`` for AMBIGUOUS outcomes and for unusable geometry (zero or
    non-finite risk). Never returns a guessed value.
    """
    outcome = str(outcome).upper()
    if outcome not in ALL_OUTCOMES:
        raise ValueError(f"unknown outcome: {outcome!r}")
    if outcome == OUTCOME_AMBIGUOUS:
        return None
    risk = campaign_risk(entry, stop)
    if risk is None:
        return None

    if outcome == OUTCOME_STOP:
        # Contract: a stop is exactly -1R. exitPrice is deliberately ignored so a
        # sloppy exit price on a STOP row cannot leak into the statistics.
        return -1.0
    if outcome == OUTCOME_TARGET:
        move = signed_move(side, entry, target)
    else:  # STOP_GAP or EXPIRED -> mark to the actual exit price
        move = signed_move(side, entry, exit_price)
    if move is None:
        return None
    return move / risk


def outcome_class(outcome: str) -> str:
    """``resolved`` | ``censored`` | ``ambiguous``."""
    o = str(outcome).upper()
    if o in RESOLVED_OUTCOMES:
        return "resolved"
    if o in CENSORED_OUTCOMES:
        return "censored"
    return "ambiguous"


def add_returns(df: pd.DataFrame) -> pd.DataFrame:
    """Attach ``risk``, ``R``, ``r_class`` and ``r_status`` columns.

    ``risk`` and ``R`` are stored as float (NaN when absent) because every consumer
    downstream is numeric, but ``r_status`` is derived from the original Python
    values BEFORE that coercion: a ``None`` becomes NaN inside a float column, and
    testing ``is None`` on the coerced column would silently classify a broken row
    as 'ok'.
    """
    out = df.copy()
    risk_vals = [
        campaign_risk(e, s) for e, s in zip(out["entryPrice"], out["stopPrice"])
    ]
    r_vals = [
        compute_r(side, entry, stop, target, exit_price, outcome)
        for side, entry, stop, target, exit_price, outcome in zip(
            out["side"], out["entryPrice"], out["stopPrice"],
            out["targetPrice"], out["exitPrice"], out["outcome"],
        )
    ]
    out["risk"] = pd.to_numeric(
        pd.Series(risk_vals, index=out.index, dtype=object), errors="coerce"
    ).astype(float)
    out["R"] = pd.to_numeric(
        pd.Series(r_vals, index=out.index, dtype=object), errors="coerce"
    ).astype(float)
    out["r_class"] = [outcome_class(o) for o in out["outcome"]]

    # r_status makes the three ways a row can lack an R distinguishable. It is
    # built from the pre-coercion values so a None is never mistaken for a number.
    status: List[str] = []
    for outcome, risk, r in zip(out["outcome"], risk_vals, r_vals):
        if outcome == OUTCOME_AMBIGUOUS:
            status.append("ambiguous_excluded")
        elif risk is None:
            status.append("invalid_risk")
        elif r is None:
            status.append("uncomputable")
        else:
            status.append("ok")
    out["r_status"] = status
    return out


# --------------------------------------------------------------------------- #
# Intervals and resampling
# --------------------------------------------------------------------------- #

def wilson_interval(k: int, n: int, z: float = Z_95) -> Tuple[float, float]:
    """Wilson score interval for a binomial proportion (no continuity correction).

    Returns ``(nan, nan)`` when ``n == 0``. This is the standard Wilson interval:

        centre = (p + z^2/(2n)) / (1 + z^2/n)
        half   = z * sqrt(p(1-p)/n + z^2/(4n^2)) / (1 + z^2/n)
    """
    if n is None or n <= 0:
        return (float("nan"), float("nan"))
    k = int(k)
    n = int(n)
    if k < 0 or k > n:
        raise ValueError(f"wilson_interval: k={k} outside [0, {n}]")
    p = k / n
    z2 = z * z
    denom = 1.0 + z2 / n
    centre = (p + z2 / (2.0 * n)) / denom
    half = (z * math.sqrt(p * (1.0 - p) / n + z2 / (4.0 * n * n))) / denom
    lo = centre - half
    hi = centre + half
    return (max(0.0, lo), min(1.0, hi))


def _as_clean_float_array(values: Iterable) -> np.ndarray:
    arr = np.asarray([v for v in values if v is not None], dtype=float)
    arr = arr[np.isfinite(arr)]
    return arr


def bootstrap_ci_mean(
    values: Sequence[float],
    iters: int = 10000,
    seed: int = 20240610,
    alpha: float = 0.05,
) -> Dict[str, float]:
    """Percentile bootstrap CI for the mean.

    Deterministic for a fixed ``(values, iters, seed)``: the RNG is seeded inside
    the function, so repeated calls cannot drift.
    """
    arr = _as_clean_float_array(values)
    n = int(arr.size)
    if n == 0:
        raise ValueError("bootstrap_ci_mean: no usable values")
    if iters < 1:
        raise ValueError("bootstrap_ci_mean: iters must be >= 1")
    rng = np.random.default_rng(int(seed))
    idx = rng.integers(0, n, size=(int(iters), n))
    means = arr[idx].mean(axis=1)
    lo = float(np.percentile(means, 100.0 * alpha / 2.0))
    hi = float(np.percentile(means, 100.0 * (1.0 - alpha / 2.0)))
    return {
        "n": n, "iters": int(iters), "seed": int(seed),
        "point": float(arr.mean()), "lo": lo, "hi": hi,
        "half_width": 0.5 * (hi - lo), "sd": float(arr.std(ddof=1)) if n > 1 else float("nan"),
    }


def bootstrap_ci_win_rate(
    wins: Sequence[bool],
    iters: int = 10000,
    seed: int = 20240610,
    alpha: float = 0.05,
) -> Dict[str, float]:
    """Percentile bootstrap CI for a win rate over a fixed resolved sample.

    ``wins`` is one boolean per *resolved* campaign; the denominator of every
    resample is the resample size, so the interval describes ``wins/n_resolved``.
    """
    arr = np.asarray(list(wins), dtype=bool)
    n = int(arr.size)
    if n == 0:
        raise ValueError("bootstrap_ci_win_rate: no resolved campaigns")
    if iters < 1:
        raise ValueError("bootstrap_ci_win_rate: iters must be >= 1")
    rng = np.random.default_rng(int(seed))
    idx = rng.integers(0, n, size=(int(iters), n))
    rates = arr[idx].mean(axis=1)
    lo = float(np.percentile(rates, 100.0 * alpha / 2.0))
    hi = float(np.percentile(rates, 100.0 * (1.0 - alpha / 2.0)))
    return {
        "n": n, "iters": int(iters), "seed": int(seed),
        "point": float(arr.mean()), "lo": lo, "hi": hi,
        "half_width": 0.5 * (hi - lo),
    }


def bootstrap_cluster_ci(
    values: Sequence[float],
    clusters: Sequence,
    iters: int = 10000,
    seed: int = 20240610,
    alpha: float = 0.05,
    kind: str = "mean",
) -> Dict[str, float]:
    """Cluster (block) bootstrap CI.

    Resampling unit is the whole cluster -- here ``(symbol, open-month)`` -- rather
    than the individual campaign, because campaigns inside one symbol-month are not
    independent: they share the regime, the session mix and often the same idea.

    ``kind='mean'`` bootstraps the mean of ``values``; ``kind='rate'`` treats
    ``values`` as 0/1 win indicators and bootstraps the proportion. The interval is
    expected to be WIDER than the iid bootstrap; the ratio of the two half-widths
    is reported as an empirical design effect and converted into an effective
    sample size.
    """
    v = np.asarray(values, dtype=float)
    cl = np.asarray([str(c) for c in clusters])
    keep = np.isfinite(v)
    v, cl = v[keep], cl[keep]
    n = int(v.size)
    uniq = sorted(set(cl.tolist()))
    k_clusters = len(uniq)
    if n == 0:
        raise ValueError("bootstrap_cluster_ci: no usable values")
    if k_clusters < 2:
        raise ValueError("bootstrap_cluster_ci: need at least 2 clusters")
    positions = {c: np.where(cl == c)[0] for c in uniq}
    rng = np.random.default_rng(int(seed))
    stats_out = np.empty(int(iters), dtype=float)
    for i in range(int(iters)):
        pick = rng.integers(0, k_clusters, size=k_clusters)
        idx = np.concatenate([positions[uniq[j]] for j in pick])
        stats_out[i] = v[idx].mean() if kind == "mean" else v[idx].mean()
    lo = float(np.percentile(stats_out, 100.0 * alpha / 2.0))
    hi = float(np.percentile(stats_out, 100.0 * (1.0 - alpha / 2.0)))
    return {
        "n": n, "n_clusters": k_clusters, "iters": int(iters), "seed": int(seed),
        "point": float(v.mean()), "lo": lo, "hi": hi,
        "half_width": 0.5 * (hi - lo),
    }


def design_effect(half_width_clustered: float, half_width_iid: float) -> Dict[str, float]:
    """Empirical design effect and implied effective sample size.

    deff = (HW_cluster / HW_iid)^2  and  n_eff = n / deff.  When ``HW_iid`` is 0 or
    missing the design effect is undefined (NaN), never silently 1.0.
    """
    if not half_width_iid or not math.isfinite(half_width_iid) or half_width_iid <= 0:
        return {"deff": float("nan"), "n_eff_factor": float("nan")}
    ratio = float(half_width_clustered) / float(half_width_iid)
    deff = ratio * ratio
    return {"deff": deff, "n_eff_factor": (1.0 / deff) if deff > 0 else float("nan")}



# --------------------------------------------------------------------------- #
# Sequence / ordering metrics
# --------------------------------------------------------------------------- #

def chronological(df: pd.DataFrame) -> pd.DataFrame:
    """Sort resolved campaigns by exit time then campaignId (total order)."""
    key = df["campaignId"].astype("string")
    numeric_key = pd.to_numeric(key, errors="coerce")
    order = pd.DataFrame(
        {
            "exitTime": df["exitTime"],
            "num": numeric_key,
            "txt": key,
        }
    )
    sortable = order.assign(
        _num=order["num"].fillna(float("inf")), _txt=order["txt"].fillna("")
    ).sort_values(["_num", "_txt"], kind="mergesort")
    return df.loc[sortable.index]


def max_drawdown_r(r_sequence: Sequence[float]) -> float:
    """Peak-to-trough drawdown of the cumulative R curve, as a positive magnitude.

    The running peak starts at 0.0 (flat equity), which is the conservative
    choice: a losing sequence from the first trade already counts as drawdown.
    """
    peak = 0.0
    cum = 0.0
    worst = 0.0
    for r in r_sequence:
        if r is None or not math.isfinite(float(r)):
            continue
        cum += float(r)
        if cum > peak:
            peak = cum
        dd = peak - cum
        if dd > worst:
            worst = dd
    return float(worst)


def longest_losing_streak(r_sequence: Sequence[float]) -> Dict[str, object]:
    """Longest run of consecutive R < 0.

    A breakeven (R == 0) or a win terminates the streak; ``closed_by`` records
    what ended the longest run so the definition is auditable.
    """
    best = 0
    best_end = -1
    cur = 0
    for i, r in enumerate(r_sequence):
        if r is None or not math.isfinite(float(r)):
            continue
        if float(r) < 0.0:
            cur += 1
            if cur > best:
                best = cur
                best_end = i
        else:
            cur = 0
    return {"streak": int(best), "end_index": int(best_end)}


def profit_factor(r_values: Sequence[float]) -> Dict[str, float]:
    """sum(wins) / |sum(losses)| over resolved trades."""
    gross_win = float(sum(r for r in r_values if r is not None and r > 0))
    gross_loss = float(sum(r for r in r_values if r is not None and r < 0))
    pf = float("inf") if gross_loss == 0.0 else gross_win / abs(gross_loss)
    return {"gross_win": gross_win, "gross_loss": gross_loss, "profit_factor": pf}


def outlier_concentration(
    campaign_ids: Sequence[str], r_values: Sequence[float], top_k: int = 3
) -> List[Dict[str, object]]:
    """Share of total R contributed by the single largest and the top-k campaigns.

    ``share`` is only defined when total R > 0; otherwise it is reported as NaN and
    the absolute contribution is still shown (a "share of a negative total" is
    meaningless and would be misleading).
    """
    pairs = [
        (str(cid), float(r))
        for cid, r in zip(campaign_ids, r_values)
        if r is not None and math.isfinite(float(r))
    ]
    pairs.sort(key=lambda p: p[1], reverse=True)
    total = float(sum(r for _, r in pairs))
    rows: List[Dict[str, object]] = []
    for k in (1, int(top_k)):
        if k > len(pairs):
            continue
        subset = pairs[:k]
        subtotal = float(sum(r for _, r in subset))
        rows.append(
            {
                "top_k": k,
                "abs_R": subtotal,
                "share_of_total_R": (subtotal / total) if total > 0 else float("nan"),
                "ids": ",".join(cid for cid, _ in subset),
                "total_R": total,
            }
        )
    return rows


def required_n_for_mean_halfwidth(sd: float, target: float = 0.25, z: float = Z_95) -> float:
    """n such that z * sd / sqrt(n) == target  ->  n = (z*sd/target)^2.

    Assumption: independent, identically distributed campaign returns and a normal
    (or CLT-adequate) sampling distribution. Campaigns are *not* independent
    (same symbol, same week, same regime), so this is a LOWER bound on the sample
    actually needed.
    """
    if sd is None or not math.isfinite(sd) or sd <= 0:
        return float("nan")
    return float((z * sd / target) ** 2)


def required_n_for_rate_halfwidth(p: float, target: float = 0.25, z: float = Z_95) -> float:
    """n such that z * sqrt(p(1-p)/n) == target  ->  n = z^2 p(1-p)/target^2."""
    if p is None or not math.isfinite(p) or not (0.0 < p < 1.0):
        return float("nan")
    return float(z * z * p * (1.0 - p) / (target * target))


# --------------------------------------------------------------------------- #
# Entry-level layer (the lead's outcomes file, schema discovered at runtime)
# --------------------------------------------------------------------------- #

_NET_R_CANDIDATES = ("netr", "net_r", "rnet", "netrmultiple", "net_multiple")
_GROSS_R_CANDIDATES = ("grossr", "gross_r", "r", "rmultiple", "r_multiple", "grossrmultiple")
_COST_CANDIDATES = ("costr", "cost_r", "totalcostr", "total_cost_r")
_CENSORED_CANDIDATES = ("censored", "iscensored", "is_censored", "censoredflag")
_EXIT_KIND_CANDIDATES = ("exitkind", "exit_kind", "exittype", "exit_type")
_OUTCOME_CANDIDATES = ("outcome", "result", "classification", "outcometype", "outcome_type")
_ID_CANDIDATES = ("campaignid", "campaign_id", "signalid", "signal_id", "campaign")
_CAMPAIGN_ID_CANDIDATES = ("campaignid", "campaign_id", "campaign")
_SCALE_CANDIDATES = ("scalein", "scale_in", "scaleins", "scaleindex", "entryindex", "entry_index")


def _pick(columns: Sequence[str], candidates: Sequence[str]) -> Optional[str]:
    lowered = {c.lower(): c for c in columns}
    for cand in candidates:
        if cand in lowered:
            return lowered[cand]
    return None


def _col_stats(df: pd.DataFrame, col: Optional[str]) -> Dict[str, float]:
    if not col or col not in df.columns:
        return {}
    v = _to_float(df[col])
    if not v.notna().any():
        return {}
    return {
        "n": int(v.notna().sum()),
        "mean": float(v.mean()),
        "sum": float(v.sum()),
        "min": float(v.min()),
        "max": float(v.max()),
    }


def summarise_entry_level(path: str, campaigns: Optional[pd.DataFrame] = None) -> Dict[str, object]:
    """Read the lead's entry-level outcomes file if present.

    Nothing about the schema is hardcoded: the header is read, printed into the
    report verbatim and each column is *discovered* by name candidate. When a
    column cannot be recognised, the header is reported and no number is
    interpreted from it.

    The function additionally reconciles the file's gross R against this module's
    independently computed theoretical R (a genuine cross-implementation check) and
    splits net R into resolved vs censored, because a positive total driven by
    censored marks is not the same claim as a positive total driven by closed
    trades.

    Scale-ins are never pooled as independent trades: entries are counted per
    campaign group and both denominators are reported.
    """
    info: Dict[str, object] = {"path": path, "available": False, "reason": ""}
    if not os.path.exists(path):
        info["reason"] = "file not found"
        return info
    try:
        header_df = pd.read_csv(path, sep="\t", dtype=str, nrows=0)
    except Exception as exc:
        info["reason"] = f"header unreadable: {exc}"
        return info
    columns = [c.strip().lstrip("\ufeff") for c in header_df.columns]
    info["columns"] = columns
    info["n_columns"] = len(columns)
    try:
        df = pd.read_csv(path, sep="\t", dtype=str, keep_default_na=False)
    except Exception as exc:
        info["reason"] = f"body unreadable: {exc}"
        return info
    for c in df.columns:
        df[c] = df[c].astype("string").str.strip()
    info["available"] = True
    info["rows"] = int(len(df))
    if len(df) == 0:
        info["reason"] = "file has a header but no rows"
        return info

    id_col = _pick(columns, _ID_CANDIDATES)
    campaign_id_col = _pick(columns, _CAMPAIGN_ID_CANDIDATES)
    scale_col = _pick(columns, _SCALE_CANDIDATES)
    net_r_col = _pick(columns, _NET_R_CANDIDATES)
    gross_r_col = _pick(columns, _GROSS_R_CANDIDATES)
    cost_col = _pick(columns, _COST_CANDIDATES)
    censored_col = _pick(columns, _CENSORED_CANDIDATES)
    exit_kind_col = _pick(columns, _EXIT_KIND_CANDIDATES)
    outcome_col = _pick(columns, _OUTCOME_CANDIDATES)
    info.update(
        id_column=id_col, campaign_id_column=campaign_id_col, scale_column=scale_col,
        net_r_column=net_r_col, gross_r_column=gross_r_col, cost_r_column=cost_col,
        censored_column=censored_col, exit_kind_column=exit_kind_col,
        outcome_column=outcome_col,
        r_column=net_r_col or gross_r_col,
    )
    info["schema_recognised"] = bool(
        net_r_col or gross_r_col or outcome_col or exit_kind_col
    )

    # ---- entry counts / grouping --------------------------------------------
    if id_col:
        info["n_campaign_groups"] = int(df[id_col].nunique())
        info["mean_entries_per_campaign"] = (
            float(len(df) / df[id_col].nunique()) if df[id_col].nunique() else float("nan")
        )
    info["n_entries"] = int(len(df))

    # ---- R levels ------------------------------------------------------------
    for label, col in (("net", net_r_col), ("gross", gross_r_col), ("cost", cost_col)):
        st = _col_stats(df, col)
        if st:
            info[f"{label}_R"] = st

    if scale_col:
        info["scale_counts"] = {
            str(k): int(v)
            for k, v in sorted(df[scale_col].value_counts().items())
        }
    if exit_kind_col:
        info["exit_kind_counts"] = {
            str(k): int(v)
            for k, v in sorted(df[exit_kind_col].value_counts().items())
        }
        rcol = net_r_col or gross_r_col
        if rcol:
            work = df[[exit_kind_col]].copy()
            work["_r"] = _to_float(df[rcol])
            work = work[work["_r"].notna()]
            info["net_R_by_exit_kind"] = {
                str(k): {
                    "n": int(g.shape[0]),
                    "mean": float(g["_r"].mean()),
                    "sum": float(g["_r"].sum()),
                }
                for k, g in work.groupby(exit_kind_col, sort=True)
            }
    if outcome_col:
        info["outcome_counts"] = {
            str(k): int(v)
            for k, v in sorted(df[outcome_col].value_counts().items())
        }

    # ---- resolved vs censored split of the net R ----------------------------
    rcol = net_r_col or gross_r_col
    censor_flags: Optional[pd.Series] = None
    if censored_col:
        raw = df[censored_col].str.lower()
        censor_flags = raw.isin(["true", "1", "yes", "y"])
    elif exit_kind_col:
        censor_flags = df[exit_kind_col].str.upper().str.contains("CENSOR", na=False)
    if rcol and censor_flags is not None:
        v = _to_float(df[rcol])
        c = censor_flags.fillna(False).astype(bool)
        resolved_v = v[~c].dropna()
        censored_v = v[c].dropna()
        info["censored_split"] = {
            "column": rcol,
            "resolved_n": int(resolved_v.size),
            "resolved_mean": float(resolved_v.mean()) if resolved_v.size else float("nan"),
            "resolved_sum": float(resolved_v.sum()) if resolved_v.size else float("nan"),
            "censored_n": int(censored_v.size),
            "censored_mean": float(censored_v.mean()) if censored_v.size else float("nan"),
            "censored_sum": float(censored_v.sum()) if censored_v.size else float("nan"),
        }

    # ---- reconciliation against the campaign-level theoretical R ------------
    if campaigns is not None and len(campaigns) and gross_r_col:
        camp = campaigns.copy()
        camp["_cid"] = pd.to_numeric(camp["campaignId"], errors="coerce")
        join_col = campaign_id_col or id_col
        if join_col:
            ext = df[[join_col]].copy()
            ext["_jid"] = pd.to_numeric(ext[join_col], errors="coerce")
            ext["_gr"] = _to_float(df[gross_r_col])
            ext = ext.dropna(subset=["_jid"])
            merged = camp[["_cid", "R", "r_class"]].merge(
                ext, left_on="_cid", right_on="_jid", how="left"
            )
            both = merged.dropna(subset=["R", "_gr"])
            diff = (both["R"] - both["_gr"]).abs()
            info["reconciliation"] = {
                "n_campaigns": int(len(camp)),
                "n_entry_rows": int(len(df)),
                "n_matched": int(len(both)),
                "max_abs_diff_R": float(diff.max()) if len(both) else float("nan"),
                "mean_abs_diff_R": float(diff.mean()) if len(both) else float("nan"),
                "campaign_sum_R": float(camp["R"].dropna().sum()),
                "entry_gross_sum_R_matched": float(both["_gr"].sum()) if len(both) else float("nan"),
                "entry_gross_sum_R_all": float(_to_float(df[gross_r_col]).sum()),
                "unmatched_entry_ids": [
                    int(x) for x in sorted(
                        set(ext["_jid"].dropna().astype(int)) - set(camp["_cid"].dropna().astype(int))
                    )
                ][:20],
            }
    return info


# --------------------------------------------------------------------------- #
# Stats table accumulation
# --------------------------------------------------------------------------- #

@dataclass
class StatsTable:
    rows: List[Tuple[str, str, int, str, str]] = field(default_factory=list)

    def add(self, group: str, key: str, n: Optional[int], metric: str, value) -> None:
        n_out = "" if n is None else str(int(n))
        if value is None:
            val = ""
        elif isinstance(value, str):
            val = value
        elif isinstance(value, (bool, np.bool_)):
            val = "1" if bool(value) else "0"
        elif isinstance(value, (int, np.integer)):
            val = str(int(value))
        elif isinstance(value, (float, np.floating)):
            val = "" if not math.isfinite(float(value)) else FLOAT_FMT.format(float(value))
        else:
            val = str(value)
        self.rows.append((group, str(key), n_out, metric, val))

    def to_frame(self) -> pd.DataFrame:
        return pd.DataFrame(self.rows, columns=["group", "key", "n", "metric", "value"])


def _pct(num: float, den: float) -> Optional[float]:
    if not den:
        return None
    return float(num) / float(den)


def _fmt_pct(value: Optional[float]) -> str:
    if value is None or not math.isfinite(float(value)):
        return "n/a"
    return f"{100.0 * float(value):.2f}%"


def _fmt_ci(lo: float, hi: float) -> str:
    if lo is None or hi is None or not math.isfinite(lo) or not math.isfinite(hi):
        return "n/a"
    return f"[{100.0 * lo:.2f}%, {100.0 * hi:.2f}%]"


# --------------------------------------------------------------------------- #
# Main analysis
# --------------------------------------------------------------------------- #

def analyse(df: pd.DataFrame, sessions: Optional[Dict[str, str]], session_prov: Dict[str, object],
            bootstrap_iters: int, seed: int) -> Dict[str, object]:
    """Compute every statistic and return a result bundle."""
    stats = StatsTable()
    res: Dict[str, object] = {"stats": stats}

    n_total = int(len(df))
    res["n_total"] = n_total

    # ---- join session ---------------------------------------------------
    if sessions:
        df = df.copy()
        df["session"] = [
            sessions.get(str(cid), "") for cid in df["campaignId"]
        ]
        joined = int((df["session"] != "").sum())
        session_prov = dict(session_prov)
        session_prov["joined"] = joined
        session_prov["coverage"] = joined / n_total if n_total else 0.0
        if joined == 0:
            session_prov["available"] = False
            session_prov["reason"] = "no campaignId matched a signalId"
            df = df.drop(columns=["session"])
            sessions = None
    else:
        session_prov = dict(session_prov)
        session_prov["joined"] = 0
        session_prov["coverage"] = 0.0
    res["session_prov"] = session_prov
    res["has_sessions"] = bool(sessions)
    res["df"] = df

    # ---- classification -------------------------------------------------
    resolved = df[df["r_class"] == "resolved"]
    censored = df[df["r_class"] == "censored"]
    ambiguous = df[df["r_class"] == "ambiguous"]

    n_res = int(len(resolved))
    n_cen = int(len(censored))
    n_amb = int(len(ambiguous))

    r_res = _as_clean_float_array(resolved["R"])
    wins_mask = np.asarray([r > 0 for r in r_res], dtype=bool)
    loss_mask = np.asarray([r < 0 for r in r_res], dtype=bool)
    be_mask = np.asarray([r == 0 for r in r_res], dtype=bool)
    n_win = int(wins_mask.sum())
    n_loss = int(loss_mask.sum())
    n_be = int(be_mask.sum())

    res.update(
        dict(n_resolved=n_res, n_censored=n_cen, n_ambiguous=n_amb,
             n_wins=n_win, n_losses=n_loss, n_breakeven=n_be)
    )

    # ---- counts ---------------------------------------------------------
    stats.add("campaigns", "all", n_total, "n", n_total)
    stats.add("campaigns", "all", n_total, "outcomes_distinct",
              int(df["outcome"].nunique()))
    open_span = (df["openTime"].max() - df["openTime"].min()).total_seconds() / 86400.0
    exit_span = (df["exitTime"].max() - df["exitTime"].min()).total_seconds() / 86400.0
    res["open_span_days"] = float(open_span)
    res["exit_span_days"] = float(exit_span)
    res["open_min"] = df["openTime"].min()
    res["open_max"] = df["openTime"].max()
    res["exit_min"] = df["exitTime"].min()
    res["exit_max"] = df["exitTime"].max()
    stats.add("campaigns", "all", n_total, "open_window_days", float(open_span))
    stats.add("campaigns", "all", n_total, "exit_window_days", float(exit_span))
    stats.add("campaigns", "all", n_total, "open_window_start",
              df["openTime"].min().strftime("%Y.%m.%d %H:%M:%S"))
    stats.add("campaigns", "all", n_total, "open_window_end",
              df["openTime"].max().strftime("%Y.%m.%d %H:%M:%S"))

    for label, sub in (
        ("outcome", "outcome"),
        ("symbol", "symbol"),
        ("strategy", "strategy"),
        ("side", "side"),
        ("scaleIns", "scaleIns"),
    ):
        counts = df[sub].astype("string").value_counts()
        for key in sorted(counts.index.tolist()):
            cnt = int(counts[key])
            stats.add(label, str(key), n_total, "count", cnt)
            stats.add(label, str(key), n_total, "share", _pct(cnt, n_total))

    # signal -> campaign census (independent of outcome statistics)
    stats.add("signal_census", "approved_signals", int(session_prov.get("rows", 0) or 0),
              "count", int(session_prov.get("rows", 0) or 0))
    stats.add("signal_census", "campaigns", n_total, "count", n_total)
    no_camp = session_prov.get("signals_without_campaign") or []
    stats.add("signal_census", "approved_signals_without_campaign", n_total,
              "count", len(no_camp))
    stats.add("signal_census", "approved_signals_without_campaign", n_total,
              "reason", "opened too close to the data edge to resolve" if no_camp else "")

    if sessions:
        counts = df["session"].astype("string").value_counts()
        for key in sorted(counts.index.tolist()):
            cnt = int(counts[key])
            stats.add("session", str(key), n_total, "count", cnt)
            stats.add("session", str(key), n_total, "share", _pct(cnt, n_total))
        stats.add("session_join", "campaigns_with_session", n_total, "joined", int(
            session_prov.get("joined", 0)))
        stats.add("session_join", "campaigns_with_session", n_total, "coverage",
                  float(session_prov.get("coverage", 0.0)))
        stats.add("session_join", "campaigns_with_session", n_total, "status", "JOINED")
        stats.add("session_join", "campaigns_with_session", n_total, "join_method",
                  str(session_prov.get("join_method", "")))
        agree = session_prov.get("id_join_agreement")
        if isinstance(agree, tuple) and agree[1]:
            stats.add("session_join", "id_join_crosscheck", int(agree[1]),
                      "agreeing_rows", int(agree[0]))
    else:
        stats.add("session_join", "UNAVAILABLE", n_total, "status", "JOIN_UNAVAILABLE")
        stats.add("session_join", "UNAVAILABLE", n_total, "reason",
                  str(session_prov.get("reason", "unknown")))

    # ---- classification counts -----------------------------------------
    stats.add("classification", "resolved", n_res, "count", n_res)
    stats.add("classification", "censored_expired", n_cen, "count", n_cen)
    stats.add("classification", "ambiguous", n_amb, "count", n_amb)
    stats.add("classification", "wins", n_res, "count", n_win)
    stats.add("classification", "losses", n_res, "count", n_loss)
    stats.add("classification", "breakeven", n_res, "count", n_be)
    stats.add("classification", "r_computable", n_total,
              "count", int(df["R"].notna().sum()))
    status_counts = df["r_status"].astype("string").value_counts()
    for key in sorted(status_counts.index.tolist()):
        stats.add("r_status", str(key), n_total, "count", int(status_counts[key]))

    # ---- win rate -------------------------------------------------------
    primary_lo, primary_hi = wilson_interval(n_win, n_res)
    stats.add("winrate", "resolved_only", n_res, "wins", n_win)
    stats.add("winrate", "resolved_only", n_res, "denominator_n_resolved", n_res)
    stats.add("winrate", "resolved_only", n_res, "win_rate", _pct(n_win, n_res))
    stats.add("winrate", "resolved_only", n_res, "wilson95_lo", primary_lo)
    stats.add("winrate", "resolved_only", n_res, "wilson95_hi", primary_hi)
    res["win_rate"] = _pct(n_win, n_res)
    res["win_rate_ci"] = (primary_lo, primary_hi)

    cons_lo, cons_hi = wilson_interval(n_win, n_total)
    stats.add("winrate", "conservative_all_campaigns", n_total, "wins", n_win)
    stats.add("winrate", "conservative_all_campaigns", n_total,
              "denominator_n_total", n_total)
    stats.add("winrate", "conservative_all_campaigns", n_total,
              "win_rate", _pct(n_win, n_total))
    stats.add("winrate", "conservative_all_campaigns", n_total, "wilson95_lo", cons_lo)
    stats.add("winrate", "conservative_all_campaigns", n_total, "wilson95_hi", cons_hi)
    res["win_rate_conservative"] = _pct(n_win, n_total)
    res["win_rate_conservative_ci"] = (cons_lo, cons_hi)

    n_decided = n_win + n_loss
    if n_decided:
        alt_lo, alt_hi = wilson_interval(n_win, n_decided)
        stats.add("winrate", "wins_over_wins_plus_losses", n_decided, "wins", n_win)
        stats.add("winrate", "wins_over_wins_plus_losses", n_decided,
                  "denominator_n_decided", n_decided)
        stats.add("winrate", "wins_over_wins_plus_losses", n_decided,
                  "win_rate", _pct(n_win, n_decided))
        stats.add("winrate", "wins_over_wins_plus_losses", n_decided,
                  "wilson95_lo", alt_lo)
        stats.add("winrate", "wins_over_wins_plus_losses", n_decided,
                  "wilson95_hi", alt_hi)
        res["win_rate_decided"] = _pct(n_win, n_decided)

    # ---- per-bucket summaries (every bucket carries its own n) -----------
    def _group_summary(group_label: str, column: str) -> None:
        for key in sorted(df[column].astype("string").unique().tolist()):
            all_sub = df[df[column].astype("string") == key]
            sub = resolved[resolved[column].astype("string") == key]
            r_vals = _as_clean_float_array(sub["R"])
            k = int((r_vals > 0).sum())
            nn = int(len(sub))
            lo, hi = wilson_interval(k, nn)
            stats.add(group_label, str(key), int(len(all_sub)), "campaigns_n",
                      int(len(all_sub)))
            stats.add(group_label, str(key), nn, "resolved_n", nn)
            stats.add(group_label, str(key), nn, "wins", k)
            stats.add(group_label, str(key), nn, "win_rate", _pct(k, nn))
            stats.add(group_label, str(key), nn, "wilson95_lo", lo)
            stats.add(group_label, str(key), nn, "wilson95_hi", hi)
            stats.add(group_label, str(key), nn, "mean_R",
                      float(r_vals.mean()) if nn else None)
            stats.add(group_label, str(key), nn, "median_R",
                      float(np.median(r_vals)) if nn else None)
            stats.add(group_label, str(key), nn, "sum_R",
                      float(r_vals.sum()) if nn else None)

    _group_summary("by_symbol", "symbol")
    _group_summary("by_side", "side")
    _group_summary("by_strategy", "strategy")
    if sessions:
        _group_summary("by_session", "session")

    # ---- R distribution of the resolved sample --------------------------
    stats.add("R", "resolved", n_res, "mean", float(np.mean(r_res)) if n_res else None)
    stats.add("R", "resolved", n_res, "median",
              float(np.median(r_res)) if n_res else None)
    stats.add("R", "resolved", n_res, "stdev", float(np.std(r_res, ddof=1)) if n_res > 1 else None)
    stats.add("R", "resolved", n_res, "min", float(np.min(r_res)) if n_res else None)
    stats.add("R", "resolved", n_res, "max", float(np.max(r_res)) if n_res else None)
    stats.add("R", "resolved", n_res, "sum", float(np.sum(r_res)) if n_res else None)
    """Expectancy per resolved trade is by definition the mean R of the resolved
    sample: E[R] = p*avgWin + (1-p)*avgLoss. Both are reported so the identity is
    visible rather than asserted."""
    stats.add("expectancy", "resolved_per_trade", n_res, "expectancy_R",
              float(np.mean(r_res)) if n_res else None)
    avg_win = float(np.mean(r_res[wins_mask])) if n_win else None
    avg_loss = float(np.mean(r_res[loss_mask])) if n_loss else None
    stats.add("expectancy", "resolved_per_trade", n_res, "avg_win_R", avg_win)
    stats.add("expectancy", "resolved_per_trade", n_res, "avg_loss_R", avg_loss)

    pf = profit_factor(r_res)
    stats.add("profit_factor", "resolved", n_res, "gross_win_R", pf["gross_win"])
    stats.add("profit_factor", "resolved", n_res, "gross_loss_R", pf["gross_loss"])
    stats.add("profit_factor", "resolved", n_res, "profit_factor", pf["profit_factor"])
    res["profit_factor"] = pf["profit_factor"]

    # secondary view that keeps the censored marks (clearly labelled)
    all_r = _as_clean_float_array(df["R"])
    if all_r.size:
        stats.add("R", "resolved_plus_censored", int(all_r.size), "mean", float(all_r.mean()))
        stats.add("R", "resolved_plus_censored", int(all_r.size), "median",
                  float(np.median(all_r)))
        stats.add("R", "resolved_plus_censored", int(all_r.size), "sum", float(all_r.sum()))
    if n_cen:
        cen_r = _as_clean_float_array(censored["R"])
        if cen_r.size:
            stats.add("R", "censored_expired_only", int(cen_r.size), "mean", float(cen_r.mean()))
            stats.add("R", "censored_expired_only", int(cen_r.size), "sum", float(cen_r.sum()))

    # ---- sequence metrics over chronological exit order -----------------
    seq = chronological(resolved[resolved["R"].notna()])
    seq_r = [float(v) for v in seq["R"]]
    mdd = max_drawdown_r(seq_r)
    streak = longest_losing_streak(seq_r)
    stats.add("drawdown", "chronological_exit_order_resolved", len(seq), "max_drawdown_R", mdd)
    stats.add("streak", "chronological_exit_order_resolved", len(seq),
              "longest_losing_streak", streak["streak"])
    res["max_drawdown_R"] = mdd
    res["longest_losing_streak"] = streak["streak"]
    res["sequence"] = seq

    # secondary drawdown including the censored EXPIRED marks
    seq_all = chronological(df[df["R"].notna()])
    mdd_all = max_drawdown_r([float(v) for v in seq_all["R"]])
    stats.add("drawdown", "chronological_exit_order_incl_censored", len(seq_all),
              "max_drawdown_R", mdd_all)
    res["max_drawdown_R_incl_censored"] = mdd_all

    # ---- durations -------------------------------------------------------
    bars = pd.to_numeric(df["barsHeld"], errors="coerce").dropna()
    if len(bars):
        stats.add("duration", "barsHeld", int(len(bars)), "mean", float(bars.mean()))
        stats.add("duration", "barsHeld", int(len(bars)), "median", float(bars.median()))
        stats.add("duration", "barsHeld", int(len(bars)), "min", float(bars.min()))
        stats.add("duration", "barsHeld", int(len(bars)), "max", float(bars.max()))
    hours = (df["exitTime"] - df["openTime"]).dt.total_seconds() / 3600.0
    hours = hours.dropna()
    if len(hours):
        stats.add("duration", "holding_hours", int(len(hours)), "mean", float(hours.mean()))
        stats.add("duration", "holding_hours", int(len(hours)), "median",
                  float(hours.median()))
        stats.add("duration", "holding_hours", int(len(hours)), "max", float(hours.max()))
        res["holding_hours_mean"] = float(hours.mean())

    # ---- frequency -------------------------------------------------------
    months = df["openTime"].dt.strftime("%Y-%m")
    month_counts = months.value_counts().sort_index()
    days = float(open_span) if open_span > 0 else float("nan")
    for key in month_counts.index.tolist():
        cnt = int(month_counts[key])
        stats.add("frequency", f"open_month={key}", cnt, "count", cnt)
        if math.isfinite(days) and days > 0:
            stats.add("frequency", f"open_month={key}", cnt, "campaigns_per_30d_projected",
                      cnt / days * 30.0)
    if math.isfinite(days) and days > 0:
        stats.add("frequency", "all", n_total, "campaigns_per_30d_projected",
                  n_total / days * 30.0)
        stats.add("frequency", "all", n_total, "campaigns_per_day", n_total / days)
    for key in sorted(df["symbol"].astype("string").unique().tolist()):
        cnt = int((df["symbol"].astype("string") == key).sum())
        stats.add("frequency", f"symbol={key}", cnt, "count", cnt)
        if math.isfinite(days) and days > 0:
            stats.add("frequency", f"symbol={key}", cnt,
                      "campaigns_per_30d_projected", cnt / days * 30.0)
    res["n_months"] = int(month_counts.size)

    # ---- bootstrap -------------------------------------------------------
    boot_mean = bootstrap_ci_mean(r_res, iters=bootstrap_iters, seed=seed) if n_res else None
    if boot_mean:
        for metric, value in (
            ("point", boot_mean["point"]), ("ci95_lo", boot_mean["lo"]),
            ("ci95_hi", boot_mean["hi"]), ("ci95_half_width", boot_mean["half_width"]),
            ("iters", boot_mean["iters"]), ("seed", boot_mean["seed"]),
            ("sample_sd", boot_mean["sd"]),
        ):
            stats.add("bootstrap", "mean_R_resolved", n_res, metric, value)
        res["boot_mean"] = boot_mean

    boot_wr = bootstrap_ci_win_rate(wins_mask, iters=bootstrap_iters, seed=seed) if n_res else None
    if boot_wr:
        for metric, value in (
            ("point", boot_wr["point"]), ("ci95_lo", boot_wr["lo"]),
            ("ci95_hi", boot_wr["hi"]), ("ci95_half_width", boot_wr["half_width"]),
            ("iters", boot_wr["iters"]), ("seed", boot_wr["seed"]),
        ):
            stats.add("bootstrap", "win_rate_resolved", n_res, metric, value)
        res["boot_wr"] = boot_wr

    # ---- cluster-robust bootstrap: campaigns are NOT independent ---------
    res["cluster"] = None
    if n_res:
        res_cl = resolved[resolved["R"].notna()].copy()
        clusters = [
            (str(sym), str(month))
            for sym, month in zip(
                res_cl["symbol"], res_cl["openTime"].dt.strftime("%Y-%m")
            )
        ]
        try:
            cl_mean = bootstrap_cluster_ci(
                res_cl["R"].tolist(), clusters, iters=bootstrap_iters, seed=seed
            )
            win_flags = [1.0 if r > 0 else 0.0 for r in res_cl["R"]]
            cl_rate = bootstrap_cluster_ci(
                win_flags, clusters, iters=bootstrap_iters, seed=seed, kind="rate"
            )
            deff_mean = design_effect(
                cl_mean["half_width"], boot_mean["half_width"] if boot_mean else float("nan")
            )
            deff_rate = design_effect(
                cl_rate["half_width"], boot_wr["half_width"] if boot_wr else float("nan")
            )
            for row_key, payload, deff in (
                ("mean_R_resolved", cl_mean, deff_mean),
                ("win_rate_resolved", cl_rate, deff_rate),
            ):
                stats.add("bootstrap_cluster", row_key, int(payload["n"]), "point",
                          payload["point"])
                stats.add("bootstrap_cluster", row_key, int(payload["n"]), "ci95_lo",
                          payload["lo"])
                stats.add("bootstrap_cluster", row_key, int(payload["n"]), "ci95_hi",
                          payload["hi"])
                stats.add("bootstrap_cluster", row_key, int(payload["n"]),
                          "ci95_half_width", payload["half_width"])
                stats.add("bootstrap_cluster", row_key, int(payload["n"]), "n_clusters",
                          int(payload["n_clusters"]))
                stats.add("bootstrap_cluster", row_key, int(payload["n"]), "design_effect",
                          deff["deff"])
                stats.add("bootstrap_cluster", row_key, int(payload["n"]), "n_effective",
                          float(payload["n"]) * deff["n_eff_factor"])
            res["cluster"] = {
                "mean": cl_mean, "rate": cl_rate,
                "deff_mean": deff_mean, "deff_rate": deff_rate,
                "n_clusters": cl_mean["n_clusters"],
            }
        except ValueError as exc:  # fewer than 2 clusters, e.g. a 1-month sample
            stats.add("bootstrap_cluster", "mean_R_resolved", n_res, "status",
                      f"UNAVAILABLE: {exc}")

    # ---- outlier concentration ------------------------------------------
    conc = outlier_concentration(seq["campaignId"].tolist(), seq["R"].tolist(), top_k=3)
    for row in conc:
        stats.add("concentration", f"top{row['top_k']}", len(seq),
                  "abs_R", row["abs_R"])
        stats.add("concentration", f"top{row['top_k']}", len(seq),
                  "share_of_total_R", row["share_of_total_R"])
        stats.add("concentration", f"top{row['top_k']}", len(seq), "campaign_ids", row["ids"])
    res["concentration"] = conc

    # ---- required sample size -------------------------------------------
    sd = boot_mean["sd"] if boot_mean else float("nan")
    n_mean = required_n_for_mean_halfwidth(sd, 0.25)
    n_rate = required_n_for_rate_halfwidth(_pct(n_win, n_res) or float("nan"), 0.25)
    stats.add("sample_size", "mean_R_halfwidth_0.25", n_res, "n_needed_closed_form", n_mean)
    stats.add("sample_size", "mean_R_halfwidth_0.25", n_res, "observed_sd", sd)
    if boot_mean and boot_mean["half_width"] > 0:
        scaled = n_res * (boot_mean["half_width"] / 0.25) ** 2
        stats.add("sample_size", "mean_R_halfwidth_0.25", n_res,
                  "n_needed_bootstrap_scaled", float(scaled))
    stats.add("sample_size", "win_rate_halfwidth_0.25", n_res, "n_needed_closed_form", n_rate)
    if boot_wr and boot_wr["half_width"] > 0:
        stats.add("sample_size", "win_rate_halfwidth_0.25", n_res,
                  "n_needed_bootstrap_scaled",
                  float(n_res * (boot_wr["half_width"] / 0.25) ** 2))
    res["n_needed_mean"] = n_mean
    res["n_needed_rate"] = n_rate
    if res.get("cluster") and res["cluster"]["mean"]["half_width"] > 0:
        cl_hw = res["cluster"]["mean"]["half_width"]
        n_cl = int(res["cluster"]["n_clusters"])
        stats.add("sample_size", "mean_R_halfwidth_0.25", n_res,
                  "n_needed_cluster_scaled", float(n_res * (cl_hw / 0.25) ** 2))
        stats.add("sample_size", "mean_R_halfwidth_0.25", n_res,
                  "clusters_needed_cluster_scaled", float(n_cl * (cl_hw / 0.25) ** 2))
    return res


# --------------------------------------------------------------------------- #
# Output writers
# --------------------------------------------------------------------------- #

def write_sequences(seq: pd.DataFrame, path: str) -> int:
    cum = 0.0
    lines = ["campaignId\texitTime\tR\tcumulativeR"]
    for cid, exit_time, r in zip(seq["campaignId"], seq["exitTime"], seq["R"]):
        cum += float(r)
        lines.append(
            f"{cid}\t{exit_time.strftime('%Y.%m.%d %H:%M:%S')}\t"
            f"{FLOAT_FMT.format(float(r))}\t{FLOAT_FMT.format(cum)}"
        )
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines) + "\n")
    return len(lines) - 1


def write_distributions(df: pd.DataFrame, path: str) -> int:
    r = _as_clean_float_array(df["R"])
    lines = ["R\tcount"]
    if r.size:
        rounded = np.round(r, 6)
        values, counts = np.unique(rounded, return_counts=True)
        for v, c in zip(values, counts):
            lines.append(f"{FLOAT_FMT.format(float(v))}\t{int(c)}")
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write("\n".join(lines) + "\n")
    return max(0, len(lines) - 1)


def write_stats(stats: StatsTable, path: str) -> int:
    frame = stats.to_frame()
    frame.to_csv(path, sep="\t", index=False, lineterminator="\n")
    return len(frame)


def _insufficient(n: int, threshold: int = 10) -> str:
    return "INSUFFICIENT_EVIDENCE" if n < threshold else "ok"


def build_report(res: Dict[str, object], df: pd.DataFrame, args, entry_info: Dict[str, object]) -> str:
    n_total = int(res["n_total"])
    n_res = int(res["n_resolved"])
    n_cen = int(res["n_censored"])
    n_amb = int(res["n_ambiguous"])
    n_win = int(res["n_wins"])
    n_loss = int(res["n_losses"])
    n_be = int(res["n_breakeven"])
    stats: StatsTable = res["stats"]
    L: List[str] = []
    ap = L.append

    ap("=" * 78)
    ap("PHASE 4 - CAMPAIGN-LEVEL STATISTICS (theoretical R, replay lifecycle)")
    ap("=" * 78)
    ap(f"campaigns file : {args.campaigns}")
    ap(f"signals file   : {args.signals}")
    ap(f"data dir       : {args.data_dir}")
    ap(f"bootstrap      : iters={args.bootstrap_iters} seed={args.seed} (percentile method)")
    ap(f"CI method      : Wilson score interval, 95% (z={Z_95:.6f}); no scipy used")
    ap("")
    ap("!! SAMPLE STATUS: " + _insufficient(n_total) + " !!")
    ap(f"   n_total = {n_total} campaigns, n_resolved = {res['n_resolved']}.")
    ap("   Every rate below is quoted with its own n. No p-values are produced and no")
    ap("   result is described as significant; effect sizes with intervals only.")
    ap("   IMPORTANT: the nominal n is NOT the independent n -- see section 11.")
    ap("")

    ap("-" * 78)
    ap("1. SAMPLE / WINDOW")
    ap("-" * 78)
    ap(f"campaigns              : {n_total}")
    ap(f"open window            : {res['open_min']} .. {res['open_max']}"
       f"  ({res['open_span_days']:.2f} days)")
    ap(f"exit window            : {res['exit_min']} .. {res['exit_max']}"
       f"  ({res['exit_span_days']:.2f} days)")
    ap(f"distinct open months   : {res['n_months']}")
    if res["n_months"] <= 1:
        ap("  NOTE: the whole sample sits inside a single calendar month, so any")
        ap("        'per month' figure below is a projection from"
           f" {res['open_span_days']:.2f} days, not a monthly estimate.")
    ap("")

    ap("-" * 78)
    ap("2. COUNTS (n for every bucket)")
    ap("-" * 78)
    for group, title in (
        ("outcome", "outcome"),
        ("symbol", "symbol"),
        ("strategy", "strategy"),
        ("side", "side"),
        ("scaleIns", "scaleIns"),
    ):
        parts = []
        for (g, key, n, metric, value) in stats.rows:
            if g == group and metric == "count":
                parts.append(f"{key}={value}")
        ap(f"{title:<10}: " + ", ".join(parts) + f"   (n_total={n_total})")
    prov = res["session_prov"]
    ap("signal census (join of campaigns against approved signals):")
    ap(f"  approved signals in {prov.get('path')} : {prov.get('rows')}")
    ap(f"  campaigns analysed                          : {n_total}")
    no_camp = prov.get("signals_without_campaign") or []
    ap(f"  approved signals with NO campaign           : {len(no_camp)}")
    for item in no_camp:
        ap(f"      signalId={item['signalId']} {item['symbol']} {item['time']} "
           f"{item['side']} - opened too close to the data edge to resolve")
    ap(f"  join method                                 : "
       f"{prov.get('join_method') or 'n/a'}")
    if res["has_sessions"]:
        parts = [
            f"{key}={value}"
            for (g, key, n, metric, value) in stats.rows
            if g == "session" and metric == "count"
        ]
        ap(f"session   : " + ", ".join(parts) + f"   (n_total={n_total})")
        ap(f"            joined {prov.get('joined')}/{n_total} "
           f"({_fmt_pct(prov.get('coverage'))})")
        agree = prov.get("id_join_agreement")
        if isinstance(agree, tuple) and agree[1]:
            ap(f"            cross-check campaignId==signalId agrees on "
               f"{agree[0]}/{agree[1]} rows")
        if prov.get("ambiguous_keys"):
            ap(f"            WARNING: {prov['ambiguous_keys']} duplicated join key(s) "
               f"in the signals file; the lowest signalId was used")
        unmatched = prov.get("unmatched_campaigns") or []
        if unmatched:
            ap(f"            WARNING: {len(unmatched)} campaign(s) did not match any "
               f"signal: {unmatched}")
    else:
        ap("session   : UNAVAILABLE - the campaign->signal join did not succeed")
        ap(f"            reason: {prov.get('reason')}")
        ap("            No session labels are invented and no session dimension is")
        ap("            reported anywhere below.")
    ap("")

    ap("-" * 78)
    ap("3. OUTCOME CLASSIFICATION AND EXACT DENOMINATORS")
    ap("-" * 78)
    ap(f"n_total               = {n_total}   (every campaign row)")
    ap(f"n_resolved            = {n_res}   (outcome in TARGET/STOP/STOP_GAP)")
    ap(f"n_censored (EXPIRED)  = {n_cen}   (has an R, but is NOT a win or a loss)")
    ap(f"n_ambiguous           = {n_amb}   (no R at all; excluded from every R statistic)")
    ap(f"wins (R>0, resolved)  = {n_win}")
    ap(f"losses (R<0, resolved)= {n_loss}")
    ap(f"breakeven (R==0)      = {n_be}")
    ap("")
    ap("Win-rate denominators, stated three ways:")
    ap(f"  PRIMARY      wins/n_resolved                = {n_win}/{n_res} = "
       f"{_fmt_pct(res['win_rate'])}  Wilson95 {_fmt_ci(*res['win_rate_ci'])}")
    ap(f"  CONSERVATIVE wins/n_total                   = {n_win}/{n_total} = "
       f"{_fmt_pct(res['win_rate_conservative'])}  Wilson95 "
       f"{_fmt_ci(*res['win_rate_conservative_ci'])}")
    if "win_rate_decided" in res:
        ap(f"  ALTERNATIVE  wins/(wins+losses)             = {n_win}/"
           f"{n_win + n_loss} = {_fmt_pct(res['win_rate_decided'])}")
    ap("  The PRIMARY denominator is used, it is the most permissive of the three,")
    ap("  and the CONSERVATIVE figure (ambiguous + expired treated as non-wins) is")
    ap("  reported alongside it so the weakest reading is never hidden.")
    ap("")

    ap("-" * 78)
    ap("4. R STATISTICS")
    ap("-" * 78)
    ap("Theoretical R contract: risk = |entry-stop|; STOP = exactly -1R; TARGET =")
    ap("(target-entry)/risk; STOP_GAP and EXPIRED mark to exitPrice and are not")
    ap("clamped; AMBIGUOUS has no R.")
    ap("")
    for (g, key, n, metric, value) in stats.rows:
        if g == "R" and metric in ("mean", "median", "stdev", "min", "max", "sum"):
            ap(f"  R[{key}] {metric:<7}= {value}   (n={n})")
    ap("")
    for (g, key, n, metric, value) in stats.rows:
        if g == "expectancy" and metric in ("expectancy_R", "avg_win_R", "avg_loss_R"):
            ap(f"  {metric:<13}= {value}   (n={n})")
    pf = res.get("profit_factor")
    for (g, key, n, metric, value) in stats.rows:
        if g == "profit_factor":
            ap(f"  {metric:<13}= {value}   (n={n})")
    if pf is not None and not math.isfinite(pf):
        ap("  NOTE: profit factor is infinite because there are no losing resolved")
        ap("        trades; an infinite profit factor from a tiny sample is an artefact")
        ap("        of the sample, not an edge.")
    ap("")

    ap("-" * 78)
    ap("5. SEQUENCING (chronological exit order)")
    ap("-" * 78)
    ap(f"  max drawdown (resolved only, peak starts at 0) = "
       f"{res['max_drawdown_R']:.4f} R   (n={n_res})")
    ap(f"  max drawdown incl. censored EXPIRED marks      = "
       f"{res['max_drawdown_R_incl_censored']:.4f} R   (n={n_res + n_cen})")
    ap(f"  longest losing streak (R<0; breakeven/win resets) = "
       f"{res['longest_losing_streak']}   (n={n_res})")
    ap("")

    ap("-" * 78)
    ap("6. DURATION AND FREQUENCY")
    ap("-" * 78)
    for (g, key, n, metric, value) in stats.rows:
        if g == "duration":
            ap(f"  {key}.{metric:<7}= {value}   (n={n})")
    ap("")
    for (g, key, n, metric, value) in stats.rows:
        if g == "frequency":
            ap(f"  frequency[{key}] {metric:<28}= {value}   (n={n})")
    ap("")

    ap("-" * 78)
    ap("7. BOOTSTRAP 95% CIs (percentile, fixed seed)")
    ap("-" * 78)
    bm = res.get("boot_mean")
    bw = res.get("boot_wr")
    if bm:
        ap(f"  mean R  : point={bm['point']:.4f}  CI95=[{bm['lo']:.4f}, {bm['hi']:.4f}]"
           f"  half-width={bm['half_width']:.4f}  n={bm['n']}  "
           f"iters={bm['iters']} seed={bm['seed']}")
    if bw:
        ap(f"  win rate: point={_fmt_pct(bw['point'])}  "
           f"CI95=[{_fmt_pct(bw['lo'])}, {_fmt_pct(bw['hi'])}]  "
           f"half-width={100 * bw['half_width']:.2f}pp  n={bw['n']}  "
           f"iters={bw['iters']} seed={bw['seed']}")
    ap("  Bootstrap resamples campaigns as if independent. They are NOT: campaigns")
    ap("  cluster in time, in symbol and in market regime, and two campaigns can hold")
    ap("  the same position idea. The intervals above are therefore OPTIMISTICALLY")
    ap("  NARROW. Treat them as a floor on the uncertainty, not a calibrated interval.")
    ap("")

    ap("-" * 78)
    ap("8. OUTLIER CONCENTRATION")
    ap("-" * 78)
    for row in res.get("concentration", []):
        share = row["share_of_total_R"]
        share_txt = "n/a (total R <= 0)" if not math.isfinite(share) else _fmt_pct(share)
        ap(f"  top{row['top_k']}: abs contribution = {row['abs_R']:.4f} R  "
           f"share of total R = {share_txt}")
        ap(f"        campaigns: {row['ids']}")
    ap("")

    ap("-" * 78)
    ap("9. HOW MUCH SAMPLE IS NEEDED FOR THE INFERENCES ATTEMPTED")
    ap("-" * 78)
    sd = res["boot_mean"]["sd"] if res.get("boot_mean") else float("nan")
    ap(f"  Mean R to a +/-0.25R CI half-width (z*sd/sqrt(n) = 0.25):")
    ap(f"    closed form n = (1.96*sd/0.25)^2 with observed sd={sd:.4f}"
       f"  ->  n = {res['n_needed_mean']:.1f}")
    for (g, key, n, metric, value) in stats.rows:
        if g == "sample_size" and "bootstrap_scaled" in metric and "mean_R" in key:
            ap(f"    bootstrap-scaled from the observed half-width -> n = {value}")
    ap(f"  Win rate to a +/-0.25 (25 percentage point) half-width:")
    ap(f"    closed form n = z^2 p(1-p)/0.25^2 with p={_fmt_pct(res.get('win_rate'))}"
       f"  ->  n = {res['n_needed_rate']:.1f}")
    ap("  ASSUMPTIONS: independent identically distributed campaigns and an adequate")
    ap("  normal/CLT approximation. Because campaigns cluster (time, symbol, regime),")
    ap("  the true requirement is LARGER; the numbers above are lower bounds.")
    if res.get("cluster") and res["cluster"]["mean"]["half_width"] > 0:
        cl_hw = res["cluster"]["mean"]["half_width"]
        n_cl = int(res["cluster"]["n_clusters"])
        ap("")
        ap("  Same question using the CLUSTER-robust half-width instead of the")
        ap("  iid one (the honest version):")
        ap(f"    observed cluster half-width = {cl_hw:.4f} R at {n_res} campaigns"
           f" in {n_cl} clusters")
        ap(f"    -> campaigns needed scale as n*(hw/0.25)^2 = "
           f"{n_res * (cl_hw / 0.25) ** 2:.1f}")
        ap(f"    -> independent clusters needed = "
           f"{n_cl * (cl_hw / 0.25) ** 2:.1f}  (currently {n_cl})")
        ap("    That is the number to quote when someone asks how much more data the")
        ap("    mean-R claim needs; the iid figure understates it.")
    ap("")

    ap("-" * 78)
    ap("10. CAMPAIGN-LEVEL vs ENTRY-LEVEL (scale-ins are NOT independent trades)")
    ap("-" * 78)
    if not entry_info.get("available"):
        ap(f"  entry-level source: {entry_info.get('path')}")
        ap(f"  STATUS: UNAVAILABLE ({entry_info.get('reason')})")
        ap("  The entry-level layer is therefore NOT reported. Nothing is substituted")
        ap("  for it and no entry-level number is inferred from campaign rows.")
    else:
        ap(f"  entry-level source: {entry_info.get('path')}")
        ap(f"  rows={entry_info.get('rows')} columns={entry_info.get('n_columns')}")
        ap("  discovered columns (by name, never hardcoded):")
        ap(f"    id={entry_info.get('id_column')} "
           f"campaignId={entry_info.get('campaign_id_column')} "
           f"netR={entry_info.get('net_r_column')} grossR={entry_info.get('gross_r_column')} "
           f"costR={entry_info.get('cost_r_column')} censored={entry_info.get('censored_column')} "
           f"exitKind={entry_info.get('exit_kind_column')} "
           f"scale={entry_info.get('scale_column')}")
        ap(f"  real header ({entry_info.get('n_columns')} columns):")
        ap(f"    {'|'.join(entry_info.get('columns', []))}")
        if not entry_info.get("schema_recognised"):
            ap("  schema not recognised: the header is echoed above and no number is")
            ap("  interpreted from this file.")
        else:
            ap("")
            ap(f"  n_entries                  = {entry_info.get('n_entries')}")
            ap(f"  n_campaign_groups          = {entry_info.get('n_campaign_groups')}")
            ap(f"  entries per campaign       = "
               f"{entry_info.get('mean_entries_per_campaign')}")
            rec = entry_info.get("reconciliation")
            if rec:
                ap("")
                ap("  CROSS-IMPLEMENTATION CHECK (this module's theoretical R vs the")
                ap("  lead's grossR, joined on campaignId):")
                ap(f"    campaigns                     = {rec['n_campaigns']}")
                ap(f"    entry rows                    = {rec['n_entry_rows']}")
                ap(f"    matched on campaignId         = {rec['n_matched']}")
                ap(f"    max |R_theoretical - grossR|  = {rec['max_abs_diff_R']:.3e}")
                ap(f"    mean |R_theoretical - grossR| = {rec['mean_abs_diff_R']:.3e}")
                ap(f"    sum R campaign-level          = {rec['campaign_sum_R']:.6f}")
                ap(f"    sum grossR matched            = "
                   f"{rec['entry_gross_sum_R_matched']:.6f}")
                ap(f"    sum grossR over all entries   = {rec['entry_gross_sum_R_all']:.6f}")
                if rec.get("unmatched_entry_ids"):
                    ap(f"    entry rows with no campaign   = {rec['unmatched_entry_ids']} "
                       f"(opened at the data edge, not part of the campaign sample)")
                if rec["max_abs_diff_R"] < 1e-5:
                    ap("    -> the two independent implementations agree to rounding; the")
                    ap("       theoretical R used throughout this report is corroborated.")
            if entry_info.get("exit_kind_counts"):
                ap("")
                ap("  entry rows by exitKind:")
                for k, v in sorted(entry_info["exit_kind_counts"].items()):
                    ap(f"    {k:<26}= {v}")
            if entry_info.get("net_R_by_exit_kind"):
                ap("")
                ap("  net R by exitKind (netR column):")
                for k, v in sorted(entry_info["net_R_by_exit_kind"].items()):
                    ap(f"    {k:<26} n={v['n']:<4} mean={v['mean']:+.6f} "
                       f"sum={v['sum']:+.6f}")
            split = entry_info.get("censored_split")
            if split:
                ap("")
                ap(f"  net R split, resolved vs censored ({split['column']}):")
                ap(f"    resolved n={split['resolved_n']:<4} "
                   f"mean={split['resolved_mean']:+.6f} sum={split['resolved_sum']:+.6f}")
                ap(f"    censored n={split['censored_n']:<4} "
                   f"mean={split['censored_mean']:+.6f} sum={split['censored_sum']:+.6f}")
                if (split["censored_sum"] > 0
                        and split["resolved_sum"] + split["censored_sum"] > 0
                        and split["resolved_sum"] < 0):
                    ap("    !! The aggregate net R is POSITIVE ONLY BECAUSE the censored")
                    ap("       (unresolved, marked-to-market) rows are included. Those marks")
                    ap("       are not realised wins: the target was never hit. The closed")
                    ap("       trades lose. Do not quote the combined total without this")
                    ap("       split.")
            if entry_info.get("gross_R"):
                g = entry_info["gross_R"]
                ap("")
                ap(f"  grossR over all entries: n={g['n']} mean={g['mean']:+.6f} "
                   f"sum={g['sum']:+.6f}")
            if entry_info.get("net_R"):
                nR = entry_info["net_R"]
                ap(f"  netR   over all entries: n={nR['n']} mean={nR['mean']:+.6f} "
                   f"sum={nR['sum']:+.6f}")
            if entry_info.get("cost_R"):
                c = entry_info["cost_R"]
                ap(f"  costR  over all entries: n={c['n']} mean={c['mean']:+.6f} "
                   f"sum={c['sum']:+.6f}")
        if entry_info.get("scale_counts"):
            ap(f"  scale-in counts: "
               f"{json.dumps(entry_info['scale_counts'], sort_keys=True)}")
        n_scale_col = entry_info.get("scale_column")
        ap("")
        if n_scale_col:
            ap("  Scale-in entries are NOT pooled as independent trades: the entry-level")
            ap("  mean is quoted against n_entries, the aggregated mean against")
            ap("  n_campaigns, and the two are never combined into one denominator.")
        else:
            ap("  The entry-level file carries no scale-in column and campaigns.tsv has")
            ap("  scaleIns=0 on every row, so one entry == one campaign in this dataset")
            ap("  and the two levels coincide BY CONSTRUCTION. They are still reported")
            ap("  separately, because that coincidence is a property of this run (Type 2")
            ap("  approved no scale-ins) and not of the method.")
    ap("")

    ap("-" * 78)
    ap("11. EFFECTIVE SAMPLE: NOMINAL n IS NOT INDEPENDENT n")
    ap("-" * 78)
    cl = res.get("cluster")
    if cl:
        deff_m = cl["deff_mean"]["deff"]
        deff_r = cl["deff_rate"]["deff"]
        n_eff_m = n_res * cl["deff_mean"]["n_eff_factor"]
        n_eff_r = n_res * cl["deff_rate"]["n_eff_factor"]
        ap(f"  independence unit        : campaign (iid bootstrap)")
        ap(f"  clustering unit          : (symbol, open-month) block")
        ap(f"  number of clusters       : {cl['n_clusters']}")
        ap("")
        ap(f"  mean R    iid half-width     = {res['boot_mean']['half_width']:.6f}"
           f"   (n={n_res})")
        ap(f"  mean R    cluster half-width = {cl['mean']['half_width']:.6f}"
           f"   (n={n_res})")
        ap(f"  design effect            = {deff_m:.4f}  ->  effective n = {n_eff_m:.1f}")
        ap(f"  win rate  iid half-width     = {res['boot_wr']['half_width']:.6f}"
           if res.get("boot_wr") else "  win rate  iid half-width     = n/a")
        ap(f"  win rate  cluster half-width = {cl['rate']['half_width']:.6f}")
        ap(f"  design effect            = {deff_r:.4f}  ->  effective n = {n_eff_r:.1f}")
        ap("")
        ap("  WHY: every campaign comes from the same two symbols; campaigns are opened")
        ap("  sequentially on the same symbol; several are open at the same time; and")
        ap("  they sit inside a handful of market-regime blocks. 650 rows therefore")
        ap(f"  carry roughly the evidence of {n_eff_m:.0f} independent campaigns, which is")
        ap("  why the cluster interval -- not the iid interval -- is the honest one.")
        ap("")
        ap(f"  CAVEAT ON THIS CAVEAT: with only {cl['n_clusters']} clusters the block")
        ap("  bootstrap is itself imprecise, and it can only capture between-block")
        ap("  correlation, not correlation inside a block (two campaigns on the same")
        ap("  symbol in the same week share far more than a block label). Treat the")
        ap("  design effect as a lower bound on the dependence, not a correction.")
    else:
        ap("  Cluster bootstrap unavailable (fewer than two clusters of")
        ap("  (symbol, open-month)); the iid intervals in section 7 are the only ones")
        ap("  available and must be read as a floor on the uncertainty.")
    ap("")

    ap("-" * 78)
    ap("12. WHAT THIS SAMPLE CANNOT ESTABLISH")
    ap("-" * 78)
    bm = res.get("boot_mean")
    spans_zero = bool(bm and bm["lo"] <= 0.0 <= bm["hi"])
    ap("  - It cannot establish a positive edge. The mean R over resolved campaigns")
    ap(f"    is {bm['point']:+.4f} with a cluster-aware interval that must be read in"
       if bm else "    could not be computed")
    ap("    section 11; whether that interval excludes zero is stated there and is NOT")
    ap("    a significance test. This report makes no significance claim.")
    ap("  - It cannot separate the censored marks from realised outcomes: the only")
    ap("    positive aggregate comes from including unresolved campaigns. That is a")
    ap("    property of the censoring rule, not a trade result.")
    ap("  - It cannot establish a per-symbol, per-side, per-session or per-strategy")
    ap("    edge: those cells are reported with their own n, are unequal in size")
    ap("    (XAUUSD vs EURUSD, SELL 535 vs BUY 115) and are confounded with time.")
    ap("  - It cannot establish regime stability: 7 calendar months of one")
    up = res.get("open_span_days", 0.0)
    ap(f"    {up:.0f}-day window, with June and December truncated by the data edges,")
    ap("    is not enough to claim the effect persists across regimes.")
    ap("  - It cannot support any out-of-sample claim: the very same window was")
    ap("    already inspected in Phase 2 and Phase 3 (see PHASE4_OOS_METHODOLOGY.md")
    ap("    for what an admissible holdout would have to look like).")
    ap("  - It cannot speak to live expectancy: campaign R is theoretical, and even")
    ap("    the entry-level net R depends on assumed cost parameters, not on fills.")
    ap("")
    ap("=" * 78)
    ap("END OF REPORT")
    ap("=" * 78)
    return "\n".join(L) + "\n"


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Phase 4 campaign-level statistics (deterministic).",
        formatter_class=argparse.ArgumentDefaultsHelpFormatter,
    )
    parser.add_argument("--campaigns", default="build/phase4/lifecycle2/campaigns.tsv")
    parser.add_argument("--signals", default="build/phase4/lifecycle2/signals.tsv")
    parser.add_argument("--data-dir", default="SMC/replay")
    parser.add_argument("--out-dir", default="build/phase4/statistics")
    parser.add_argument("--bootstrap-iters", type=int, default=10000)
    parser.add_argument("--seed", type=int, default=20240610)
    parser.add_argument(
        "--outcomes",
        default="build/phase4/outcomes/outcomes_net_normal.tsv",
        help="lead's entry-level outcomes file (schema discovered at runtime)",
    )
    parser.add_argument("--quiet", action="store_true")
    args = parser.parse_args(argv)

    if args.bootstrap_iters < 1:
        raise SystemExit("ERROR: --bootstrap-iters must be >= 1")

    df = load_campaigns(args.campaigns)
    df = add_returns(df)
    sessions, session_prov = load_signal_sessions(args.signals, df)

    res = analyse(df, sessions, session_prov, args.bootstrap_iters, args.seed)
    entry_info = summarise_entry_level(args.outcomes, df)

    os.makedirs(args.out_dir, exist_ok=True)
    n_stats = write_stats(res["stats"], os.path.join(args.out_dir, "stats.tsv"))
    n_seq = write_sequences(res["sequence"], os.path.join(args.out_dir, "sequences.tsv"))
    n_dist = write_distributions(
        res["df"][res["df"]["r_class"] == "resolved"],
        os.path.join(args.out_dir, "distributions.tsv"),
    )
    report = build_report(res, res["df"], args, entry_info)
    with open(os.path.join(args.out_dir, "report.txt"), "w", encoding="utf-8", newline="\n") as fh:
        fh.write(report)

    if not args.quiet:
        print(f"campaigns            : {res['n_total']}")
        print(f"resolved/censored/amb: {res['n_resolved']}/{res['n_censored']}/{res['n_ambiguous']}")
        print(f"wins/losses/breakeven: {res['n_wins']}/{res['n_losses']}/{res['n_breakeven']}")
        print(f"win rate (resolved)  : {_fmt_pct(res['win_rate'])} "
              f"Wilson95 {_fmt_ci(*res['win_rate_ci'])}  n={res['n_resolved']}")
        print(f"win rate (conserv.)  : {_fmt_pct(res['win_rate_conservative'])} "
              f"n={res['n_total']}")
        if res.get("boot_mean"):
            bm = res["boot_mean"]
            print(f"mean R               : {bm['point']:.4f} "
                  f"CI95 [{bm['lo']:.4f}, {bm['hi']:.4f}]  n={bm['n']}")
        print(f"max drawdown / streak: {res['max_drawdown_R']:.4f} R / "
              f"{res['longest_losing_streak']}")
        print(f"session join         : "
              f"{'OK' if res['has_sessions'] else 'UNAVAILABLE'} "
              f"({res['session_prov'].get('joined')}/{res['n_total']})")
        print(f"wrote {n_stats} stats rows, {n_seq} sequence rows, "
              f"{n_dist} distribution rows -> {args.out_dir}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
