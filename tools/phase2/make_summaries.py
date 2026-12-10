#!/usr/bin/env python
"""Phase 2D/2G - summarise the replay artefacts into the required reports.

Inputs (all produced by the in-terminal replay run, tab separated):
  build/phase2/signals.tsv
  build/phase2/state_transitions.tsv
  build/phase2/rejections.tsv
  build/phase2/counters.tsv

Outputs:
  build/phase2/per_strategy_summary.tsv
  build/phase2/per_symbol_summary.tsv
  build/phase2/per_session_summary.tsv
  build/phase2/rejection_reasons.tsv
  build/phase2/visual_review_index.tsv
  build/phase2/summary_report.txt

Nothing is inferred beyond the artefacts: every number is a count of rows or a
transition timestamp difference. No profitability claim is made anywhere.
"""

import argparse
import os
import sys

import pandas as pd

STAGE_ORDER = [
    ("HTF_CONTEXT_READY", "htf_context_ready"),
    ("POI_IDENTIFIED", "setups_identified"),
    ("WAITING_FOR_PRICE", "waiting_for_price"),
    ("LIQUIDITY_CONFIRMED", "liquidity_sweeps_confirmed"),
    ("ENTRY_CONFIRMATION", "structure_confirmed"),
    ("WAITING_FOR_RETEST", "ob_identified"),
    ("RISK_VALIDATION", "strategy_approved"),
    ("REJECTED", "rejected"),
    ("EXPIRED", "expired"),
]


def read_tsv(path, required=True):
    if not os.path.exists(path):
        if required:
            sys.stderr.write("MISSING INPUT: %s\n" % path)
            raise SystemExit(3)
        return pd.DataFrame()
    try:
        df = pd.read_csv(path, sep="\t", dtype=str, keep_default_na=False)
    except pd.errors.EmptyDataError:
        return pd.DataFrame()
    return df


def numeric(df, cols):
    for c in cols:
        if c in df.columns:
            df[c] = pd.to_numeric(df[c], errors="coerce")
    return df


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dir", default=os.path.join("build", "phase2"))
    args = ap.parse_args()

    d = args.dir
    signals = read_tsv(os.path.join(d, "signals.tsv"))
    transitions = read_tsv(os.path.join(d, "state_transitions.tsv"))
    rejections = read_tsv(os.path.join(d, "rejections.tsv"), required=False)
    counters = read_tsv(os.path.join(d, "counters.tsv"), required=False)

    for df in (signals, transitions, rejections):
        if not df.empty:
            df.columns = [c.lstrip("\ufeff") for c in df.columns]

    lines = []
    lines.append("# REPLAY SUMMARY REPORT (analysis only)")
    lines.append("signals_rows=%d" % len(signals))
    lines.append("transition_rows=%d" % len(transitions))
    lines.append("rejection_rows=%d" % len(rejections))
    lines.append("")

    #--- stage progression per strategy ---------------------------------
    rows = []
    strategies = sorted(transitions["strategy"].unique()) if not transitions.empty else []
    strategies = [s for s in strategies if s not in ("CAMPAIGN", "REARM")]
    for strat in strategies:
        sub = transitions[transitions["strategy"] == strat]
        by_to = sub["toState"].value_counts().to_dict()
        rec = {"strategy": strat, "transition_rows": len(sub)}
        for state, label in STAGE_ORDER:
            rec[label] = int(by_to.get(state, 0))
        rec["approved_signals"] = int((signals["strategy"] == strat).sum()) if not signals.empty else 0
        rec["rejection_rows"] = int((rejections["strategy"] == strat).sum()) if not rejections.empty else 0
        rows.append(rec)
    per_strategy = pd.DataFrame(rows)
    if not per_strategy.empty:
        per_strategy.to_csv(os.path.join(d, "per_strategy_summary.tsv"),
                            sep="\t", index=False)

    #--- per symbol (stage totals + signals) ----------------------------
    rows = []
    symbols = sorted(set(list(transitions["symbol"].unique()) if not transitions.empty else []) |
                     set(list(signals["symbol"].unique()) if not signals.empty else []))
    for sym in symbols:
        rec = {"symbol": sym}
        sub = transitions[transitions["symbol"] == sym] if not transitions.empty else pd.DataFrame()
        for state, label in STAGE_ORDER:
            rec[label] = int((sub["toState"] == state).sum()) if not sub.empty else 0
        sig = signals[signals["symbol"] == sym] if not signals.empty else pd.DataFrame()
        rec["approved_signals"] = len(sig)
        if not sig.empty:
            rec["approved_type1"] = int((sig["strategy"] == "TYPE_1_CONSERVATIVE").sum())
            rec["approved_type2"] = int((sig["strategy"] == "TYPE_2_SCALING").sum())
            rec["approved_type3"] = int((sig["strategy"] == "TYPE_3_LIQUIDITY_HUNT").sum())
            rec["long_signals"] = int((sig["side"] == "BUY").sum())
            rec["short_signals"] = int((sig["side"] == "SELL").sum())
            rec["first_signal"] = sig["time"].min()
            rec["last_signal"] = sig["time"].max()
        else:
            rec["approved_type1"] = rec["approved_type2"] = rec["approved_type3"] = 0
            rec["long_signals"] = rec["short_signals"] = 0
            rec["first_signal"] = ""
            rec["last_signal"] = ""
        if not counters.empty and "symbol" in counters.columns:
            cc = counters[counters["symbol"] == sym]
            for metric in ("liquidity_levels", "liquidity_swept", "m15_obs", "m15_obs_mitigated",
                           "m15_obs_fresh", "m1_obs", "m1_obs_mitigated", "m1_obs_fresh",
                           "pois", "evaluations", "setup_bars", "exec_bars"):
                vals = cc[cc["metric"] == metric]["value"]
                rec[metric] = int(float(vals.iloc[0])) if len(vals) else 0
        rows.append(rec)
    per_symbol = pd.DataFrame(rows)
    if not per_symbol.empty:
        per_symbol.to_csv(os.path.join(d, "per_symbol_summary.tsv"),
                          sep="\t", index=False)

    #--- per session ----------------------------------------------------
    rows = []
    sessions = sorted(signals["session"].unique()) if not signals.empty else []
    for sess in sessions:
        sig = signals[signals["session"] == sess]
        for strat in sorted(sig["strategy"].unique()) if not sig.empty else []:
            ss = sig[sig["strategy"] == strat]
            rows.append({
                "session": sess, "strategy": strat, "approved_signals": len(ss),
                "long": int((ss["side"] == "BUY").sum()),
                "short": int((ss["side"] == "SELL").sum()),
            })
    per_session = pd.DataFrame(rows)
    if not per_session.empty:
        per_session.to_csv(os.path.join(d, "per_session_summary.tsv"),
                           sep="\t", index=False)

    #--- rejection reasons ----------------------------------------------
    if not rejections.empty:
        rr = (rejections.groupby(["strategy", "reason"]).size()
              .reset_index(name="count").sort_values(["strategy", "count"],
                                                     ascending=[True, False]))
        rr.to_csv(os.path.join(d, "rejection_reasons.tsv"), sep="\t", index=False)
        lines.append("# REJECTIONS BY REASON (top 15)")
        for _, r in rr.head(15).iterrows():
            lines.append("%s\t%s\t%d" % (r["strategy"], r["reason"], r["count"]))
        lines.append("")

    #--- setup durations -------------------------------------------------
    if not signals.empty and not transitions.empty:
        trans = transitions.copy()
        trans["ts"] = pd.to_datetime(trans["time"], format="%Y.%m.%d %H:%M:%S", errors="coerce")
        sig = signals.copy()
        sig["ts"] = pd.to_datetime(sig["time"], format="%Y.%m.%d %H:%M:%S", errors="coerce")
        durations = []
        for _, s in sig.iterrows():
            cands = trans[(trans["symbol"] == s["symbol"]) &
                          (trans["strategy"] == s["strategy"]) &
                          (trans["toState"] == "POI_IDENTIFIED") &
                          (trans["ts"] <= s["ts"])]
            if len(cands):
                start = cands["ts"].max()
                dur = (s["ts"] - start).total_seconds() / 60.0
                durations.append((s["signalId"], s["symbol"], s["strategy"], dur))
        if durations:
            ddf = pd.DataFrame(durations, columns=["signalId", "symbol", "strategy", "setupMinutes"])
            ddf.to_csv(os.path.join(d, "setup_durations.tsv"), sep="\t", index=False)
            lines.append("# SETUP DURATION (minutes from POI_IDENTIFIED to approval)")
            for strat, g in ddf.groupby("strategy"):
                lines.append("%s\tn=%d\tmedian=%.1f\tmean=%.1f" %
                             (strat, len(g), g["setupMinutes"].median(), g["setupMinutes"].mean()))
            lines.append("")

    #--- visual review index ---------------------------------------------
    if not signals.empty:
        idx = signals.copy()
        idx.insert(0, "reviewIndex", range(1, len(idx) + 1))
        cols = ["reviewIndex", "signalId", "symbol", "strategy", "side", "session",
                "time", "entryBarTime", "entryPrice", "stopPrice", "targetPrice",
                "htfBias", "poiUpper", "poiLower", "sweepLevel", "sweepTime",
                "obTime", "obHigh", "obLow", "bosTime", "chochTime", "note"]
        cols = [c for c in cols if c in idx.columns]
        idx[cols].to_csv(os.path.join(d, "visual_review_index.tsv"), sep="\t", index=False)

    #--- human summary ----------------------------------------------------
    lines.append("# APPROVED SIGNALS BY STRATEGY")
    if signals.empty:
        lines.append("(none)")
    else:
        for (strat, side), n in signals.groupby(["strategy", "side"]).size().items():
            lines.append("%s\t%s\t%d" % (strat, side, n))
    lines.append("")
    lines.append("# STAGE PROGRESSION (per strategy)")
    if per_strategy.empty:
        lines.append("(no strategy transitions recorded)")
    else:
        for _, r in per_strategy.iterrows():
            lines.append("\t".join("%s=%s" % (c, r[c]) for c in per_strategy.columns))
    lines.append("")
    lines.append("NOTE: counts are mechanical stage counts, not profitability evidence.")

    with open(os.path.join(d, "summary_report.txt"), "w", encoding="utf-8", newline="") as fh:
        fh.write("\r\n".join(lines) + "\r\n")
    print("SUMMARY_EXIT: OK")
    print("approved_signals=%d strategies=%d symbols=%d" %
          (len(signals), len(per_strategy), len(per_symbol)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
