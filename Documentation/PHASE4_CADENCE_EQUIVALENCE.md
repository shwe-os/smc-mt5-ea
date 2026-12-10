# PHASE 4 — CADENCE EQUIVALENCE TEST (closes audit item A-2)

**Context.** `ReplayEngineProduction` skips a provably-pure M15 re-scan on M1-only
sub-steps while Type 1 is in `HTF_CONTEXT_READY` (`fullCadence=false`). The Phase 2
documentation cited an `RP2-CADENCE` regression test that **did not exist**; the
Phase 4 repository audit flagged this as a HIGH evidence gap (A-2). This document
closes it with a real-data equivalence run instead of a synthetic fixture.

## 1. Method

One month of real broker data (2026.06.10 → 2026.07.10, XAUUSD + EURUSD), frozen
configuration identical in both runs except the cadence switch:

```text
run A: InpFullCadenceRun=false   (optimised: skip pure M15 re-scans on M1-only steps)
run B: InpFullCadenceRun=true    (evaluate every state on every closed M1 bar)
both : lifecycle on (so both runs have real activity), Type 2 diagnostics off,
       Type 3 off, session gate on, rearm on
```

Artefacts: `build/phase4/cadence/gated/`, `build/phase4/cadence/full/`,
`build/phase4/cadence/equivalence_report.txt`.

## 2. Result — decisions are identical

| Artefact | Result | SHA-256 (both runs) |
|---|---|---|
| `signals.tsv` (110 approvals) | **IDENTICAL** | `58ff41ad…c340f5fd` |
| `state_transitions.tsv` (13,596 rows) | **IDENTICAL** | `95171da2…c1362fa8` |
| `rejections.tsv` | **IDENTICAL** | `5b0834e6…798a78f6` |
| `counters.tsv` | differs **only** in `pure_skips` | gated: 9,445 + 7,921 skipped pure scans; full: 0 |
| `summary.txt` | identical after normalising the run-folder label (the only content difference is the `pureSkipped` counter line) | — |

The `pure_skips` counter is, by definition, the number of evaluations the
optimisation saved. It is a diagnostic counter; it cannot influence any decision
and does not appear in `signals.tsv`/`state_transitions.tsv`/`rejections.tsv`,
which are byte-identical.

## 3. Verdict

* **The cadence optimisation is decision-neutral on real data** over a one-month
  window that produced 110 campaigns — this is now measured evidence, not an
  assertion.
* **A-2 is resolved.** The documentation claim is now backed by
  `build/phase4/cadence/equivalence_report.txt`; the earlier missing-test claim is
  corrected in `PHASE4_FINAL_REPORT.md`.
* Residual limitation: the equivalence was demonstrated on one month of one data
  set. A stricter proof would run the same comparison on the holdout window; that
  remains a recommended (cheap) verification, not a blocker, because the skipped
  code path is a pure function of unchanged inputs and was verified non-mutating
  by inspection.

## 4. What this does not establish

It does not make the strategy profitable, nor does it validate the *content* of
the decisions — only that the optimisation does not change them.
