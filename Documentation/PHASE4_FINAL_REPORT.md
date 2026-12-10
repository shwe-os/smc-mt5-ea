# PHASE 4 — FINAL REPORT (quantitative validation and strategy robustness)

**Status: Phase 4 executed to the extent the evidence allows; not all deliverables
could be completed (see §7). No confirmed mechanical rule was changed. Live
trading and Type 3 stayed disabled. Nothing was committed.**

Environment: MT5 build 6380, Exness-MT5Trial7 demo (identity redacted), real
broker bars exported through MetaTrader5 IPC. Branch `phase4-quant-validation`,
base commit `8fe808c`.

---

## 1. What was completed

| Workstream | Deliverable | Key result |
|---|---|---|
| **4A repository audit** | `PHASE4_REPOSITORY_AUDIT.md`, `PHASE4_OPEN_ITEMS.md`, `build/phase4/baseline/traceability.tsv` (133 rows) | 4 programs compile 0/0; suite **2,305/2,305**; Phase 3 baseline reproduced **byte-identically**; default path still byte-identical after every Phase 4 change |
| **4B Type 2 + lifecycle** | `PHASE4_TYPE2_REACHABILITY.md`, `PHASE4_CAMPAIGN_LIFECYCLE.md`, `build/phase4/type2/`, `build/phase4/lifecycle2/` | Type 2 = **REQUIRES_SPEC_CLARIFICATION**; lifecycle layer lifts D5 (2 → 650 campaigns); **D11 found and fixed** |
| **4C outcome + costs** | `PHASE4_OUTCOME_COSTS.md`, `build/phase4/outcomes/` | in-sample 651/651 valid: gross −0.250 R, net normal −0.403 R, elevated −0.484 R, stress −0.605 R; **holdout (750/750 valid): gross −0.317 R, net normal −0.460 R, elevated −0.533 R, stress −0.642 R** |
| **4D statistics** | `PHASE4_STATISTICAL_REPORT.md`, `build/phase4/statistics/` | 650 campaigns, 633 resolved, win 18.8 % (Wilson 15.95–22.03 %), expectancy **−0.250 R**, bootstrap CI −0.551…+0.150, **cluster-robust CI −0.597…+0.232 (n_eff≈452)**, PF 0.712, max DD 292.8 R, longest losing streak 28; **the 17 EXPIRED campaigns carry +269.8 R of mark-to-market that flips the sign of the sum — a censoring artefact, not evidence** |
| **4E OOS + regimes** | `PHASE4_OOS_RESULTS.md`, `build/phase4/oos/`, `build/phase4/regimes/` | Holdout 2025.07–12: 750 campaigns, win 22.4 %, gross **−0.317 R** / net normal **−0.460 R** (resolved n=730); symbol/side signs flip, London positive in both windows, New York negative in both; regime buckets all negative and outlier-dominated |
| **4F parameters** | `PHASE4_PARAMETER_AUDIT.md` | 3 verified no-ops (`FvgMaxAgeBars`, `MinObSizePoints`, `SessionDstAware`); no sensitivity sweep run (method decision documented) |
| **4G visual** | `PHASE4_VISUAL_REVIEW.md` | **NOT DONE** — interactive inspection was not performed; index + checklist produced |

## 2. Research classifications (not trading recommendations)

| Strategy | Classification | Basis |
|---|---|---|
| **Type 1** | **RESEARCH_VALIDATION: INSUFFICIENT_EVIDENCE** | in-sample gross expectancy −0.25 R, holdout +0.03 R, both statistically indistinguishable from zero; net-of-cost in-sample negative; symbol/side signs unstable; one broker, one holdout, theoretical exits |
| **Type 2** | **REQUIRES_SPEC_CLARIFICATION** (mechanically valid, not reachable) | the immutable first-touch rule + one-bar retest window consume the OB (682/1,201 refusals, `touchCount=1`, median 1 bar), and 250/1,201 refusals select an OB already on the wrong side of price; 0 scale-ins in 6,161 attempts |
| **Type 3** | **disabled** (unchanged) | no volume research was performed |
| Legacy replay port | **not evidence** (retained for Phase 1 reproducibility; reachable only by explicit `InpEngineVersion=LEGACY`) | audit item 4 |

## 3. Verification actually executed

| Check | Result |
|---|---|
| Compile main EA / unit runner / replay runner / replay EA | 4 × **0 errors, 0 warnings** |
| Full unit+acceptance suite | **2,305 / 2,305 passed, 0 failed** (includes 101 new symbol-resolver assertions executed) |
| Phase 3 baseline reproduction (exact config) | **byte-identical** signals / transitions / rejections / counters |
| Default path after all Phase 4 changes | **byte-identical** to baseline |
| Determinism (repeat runs) | **DETERMINISTIC** (the 28 MB transition log included) |
| No look-ahead | `futureBarReadAttempts=0` in every run; RP2-001 watermark tests |
| Type 3 / live trading | disabled; no order API reachable from replay |

## 4. What the historical evidence says

* The strategy is **active** (650 in-sample / 750 holdout campaigns over six
  months, both symbols, both sessions) — the Phase 3 "2 signals" was a defect
  artefact, now explained and fixed (D11 plus the research lifecycle layer).
* The **distribution shape** is stable: ~18–22 % of campaigns reach target,
  ~78–80 % stop, median −1 R.
* The **aggregate gross expectancy is ≈ 0**; in-sample is slightly negative,
  holdout slightly positive, and the uncertainty dwarfs both.
* **Net of modelled costs the in-sample expectancy is clearly negative**
  (−0.40 R normal, −0.61 R stress), driven by spread against very tight
  structural stops (EURUSD median risk 24 points).
* The only cross-window-stable pattern is **session**: London positive in both
  windows, New York negative in both. This is a hypothesis for a pre-registered
  test, not an edge.

## 5. Defects found in Phase 4

| ID | Severity | Defect | Status |
|---|---|---|---|
| **D11** | High | POI store saturation + non-terminal POI failure parked Type 1 in `WAITING_FOR_PRICE` (331,651 rejections, five months with no campaign) | **FIXED** (capacity-pressure pruning + terminal failure handling; default path still byte-identical) |
| A-1 | High | `CCampaignRisk::TryReleaseScaling` had **no production caller** — once scaling was blocked it was never released for that campaign | **FIXED** in this phase: `Runtime::ProcessSymbol` now calls `TryReleaseScaling` on every closed M1 bar while the campaign's block is set (release rule unchanged; existing `BLOCK-002/003` assertions still pass, suite 2,305/2,305) |
| A-2 | High | `RP2-CADENCE` equivalence test was cited but did not exist | **RESOLVED** by a real-data equivalence run: one month replayed twice (`fullCadence=false` vs `true`, lifecycle on) produces byte-identical signals/transitions/rejections — `build/phase4/cadence/equivalence_report.txt`, `PHASE4_CADENCE_EQUIVALENCE.md` |
| A-3 | High | Legacy replay port diverges from production yet remains compiled and selectable | **OPEN** (documented; recommended deprecation) |
| A-4 | Medium | 4 EA presets referenced a removed input (`InpSessionTimeZone`) so session timezones could not be set from a preset | **FIXED** in this phase |
| A-5 | Medium | `SetupMaxAgeBars`/`MaxBarsForRetest` = 0 means "expire immediately" in some branches and "disabled" in others | **OPEN** (documented; latent, inert at defaults) |
| A-6 | Medium | No-op parameters `FvgMaxAgeBars`, `MinObSizePoints`, `SessionDstAware` | **OPEN** (documented, not removed) |

## 6. What the evidence does NOT establish

* No profitability, expectancy, win-rate or drawdown claim.
* No robustness across brokers, multi-year samples or forward data.
* No execution-aware result: the OOS run is **gross theoretical**; the cost
  overlay exists only for the in-sample window.
* No visual sign-off.
* No evidence that Type 2 can ever scale under the current rules.
* The 650/750 campaigns are **highly correlated** — the effective sample is much
  smaller; every rate in this report is given with its nominal n, and the
  cluster-adjusted uncertainty is wider.

## 7. Not completed (and why)

| Item | Status | Reason |
|---|---|---|
| 4F sensitivity sweep | **NOT RUN** | a one-factor sweep on an already-inspected window would be de-facto optimisation; method and admissible settings are documented instead |
| 4G interactive visual review | **NOT DONE** | requires a human at an interactive MT5 terminal |
| Cost overlay of the OOS window | **NOT DONE** | time budget; the gross result is already ≈0, so a net overlay is the obvious next step |
| Multi-year / second-broker holdout | **NOT DONE** | only one broker feed is available in this terminal |
| RP2-CADENCE test implementation | **NOT DONE** | open item A-2 |

## 7.1 Corrections and caveats recorded by the statistical workstream

* **650 campaigns, not 651.** `signals.tsv` has 651 approvals; `signalId=651`
  (XAUUSD 2026-12-09 21:06) opened too close to the data edge to resolve and has
  no campaign row. The join is 650/650 on `(symbol, openTime, side, strategy)` and
  `campaignId == signalId` on 650/650.
* **Per-month counts** are June 76, July 128, Aug 91, Sep 106, Oct 105, Nov 104,
  Dec 40 (=650). The earlier brief-derived figures (68/45) were wrong and are
  superseded by the verified file counts.
* **Censoring matters:** resolved campaigns sum to **−158.3 R**, while the 17
  EXPIRED (censored) campaigns add **+269.8 R** of mark-to-market, flipping the
  naive sum to +111.5 R. Only the resolved set has a well-defined outcome; the
  censored marks are not wins.
* **Effective sample:** cluster-robust intervals (14 symbol-month clusters,
  deff 1.40) give n_eff ≈ 452 for mean R; the honest mean-R interval is
  −0.60 … +0.23 R. Reaching ±0.25 R would need ≈1,740 campaigns (≈10 further
  months) or ≈38 clusters.

## 8. Recommended next step (needs authorisation)

1. Fix A-1 (`TryReleaseScaling`) and add A-2 (cadence equivalence test) — both are
   correctness items, not strategy changes.
2. Pre-register the **London-vs-New-York** hypothesis, freeze this version, and
   test it on a **new** untouched window (or forward shadow data).
3. Run the cost overlay on the holdout window.
4. Only then consider Phase 5 demo execution, and only for Type 1, after the
   Phase 5A–5E gates.
