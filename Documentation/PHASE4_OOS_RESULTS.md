# PHASE 4E — OUT-OF-SAMPLE RESULTS (frozen configuration, untouched window)

**What this is.** An independent holdout run of the **frozen** Phase 3/4
configuration on a window that was never used for rule selection, parameter
choice or visual inspection.

| Item | Value |
|---|---|
| Holdout window | **2025-07-01 00:00 – 2026-01-01 00:00** (broker server clock, 6 months) |
| In-sample window | 2026-06-10 – 2026-12-10 (the Phase 2/3 window, never reused here) |
| Broker / source | Exness-MT5Trial7 demo, terminal build 6380, MetaTrader5 IPC export (real broker bars) |
| Data | `SMC/replay_oos/` — **real broker series**: M1 224,151 / 235,632 bars, M15 37,425 / 39,355, H4 2,535 / 2,546, D1 495 / 496 (XAUUSD / EURUSD) |
| Warm-up | M15/H4/D1 from 2024-06-01 (12 months) so the derived W1 slot satisfies the production history-depth gate at the window start; M1 from 2025-05-15 |
| Frozen config | production-path replay, M15/M1/H4 real, London/NY session gate (offset 0 / DST NONE), Type 1 + Type 2 enabled, **Type 3 disabled**, re-arm on, research campaign-lifecycle layer on (24 h horizon), identical engineering defaults |
| Artefacts | `build/phase4/oos/` (signals.tsv, campaigns.tsv, transitions, rejections, counters, summary) |
| Run | `RUN_OK`, 367,430 evaluations, 750 approved signals, 750 campaigns |

**Contamination statement.** The holdout was not inspected before this run; no
rule, threshold, parameter or code change was made after seeing it. The Phase 4
research layer (campaign lifecycle) is post-approval bookkeeping and was written
before the holdout was exported. The one configuration change made *before* this
run was a **defect fix (D11: POI-store saturation)** found on the in-sample data;
it does not alter any detection rule and is documented in
`PHASE4_CAMPAIGN_LIFECYCLE.md`. If one insists on strict freezing, the holdout
result should be treated as *post-fix*, not *pre-registered*.

## 1. Headline comparison (theoretical, gross of costs)

Campaign-level R (risk = |entry − stop|; TARGET = |target − entry|/risk;
STOP/STOP_GAP at the stop/gap; EXPIRED marked but not a win/loss; AMBIGUOUS
excluded):

| Metric | In-sample 2026.06–12 | **Out-of-sample 2025.07–12** |
|---|---|---|
| Campaigns | 650 | **750** |
| Resolved (excluding AMBIGUOUS) | 650 | 747 |
| TARGET | 119 | **151** |
| STOP / STOP_GAP | 509 / 5 | 578 / 1 |
| EXPIRED (24 h) | 17 | 17 |
| AMBIGUOUS | 0 | **2** |
| Win rate (resolved) | 18.8 % (119/633) | **22.4 %** (167/747) |
| Mean R | −0.250 | **+0.030** |
| Median R | −1.000 | −1.000 |
| Sum R | −158 R | +22 R |

Cost overlay (same tool, same cost assumptions, `build/phase4/oos/outcomes/`):

| Scenario | n (resolved) | mean net R | median net R | sum net R |
|---|---|---|---|---|
| gross | 730 | **−0.317** | −1.000 | −231.05 |
| net normal | 730 | **−0.460** | −1.067 | −335.78 |
| net elevated | 730 | **−0.533** | −1.070 | −388.84 |
| net stress | 730 | **−0.642** | −1.077 | −468.43 |

| In-sample (for comparison) | n | mean R |
|---|---|---|
| gross | 633 | −0.250 |
| net normal | 633 | −0.403 |

750/750 holdout signals passed every integrity check (0 invalid references).
Entry spread dominates the cost (mean entry cost 0.127 R normal; median 0.087 R);
commission is UNKNOWN and modelled as 0; swap is not modelled.

## 2. Robustness by bucket (the brief requires this separation)

| Bucket | In-sample n / win% / mean R | Out-of-sample n / win% / mean R |
|---|---|---|
| EURUSD | 296 / 24.0 % / **+0.264** | 345 / 14.2 % / **−0.201** |
| XAUUSD | 354 / 18.4 % / +0.095 | 402 / 29.4 % / **+0.228** |
| BUY | 115 / 15.7 % / −0.498 | 669 / 23.5 % / +0.097 |
| SELL | 535 / 22.1 % / **+0.316** | 78 / 12.8 % / **−0.547** |
| LONDON | 459 / 23.7 % / **+0.360** | 523 / 24.3 % / **+0.101** |
| NEWYORK | 191 / 14.1 % / **−0.282** | 224 / 17.9 % / **−0.135** |

Only **one** bucket keeps its sign and magnitude across both windows: the
**London session is positive in both** (+0.36 R / +0.10 R) while **New York is
negative in both**. Symbol and side results **flip sign** (EURUSD +0.26 → −0.20;
SELL +0.32 → −0.55), which is exactly what a regime-dependent, small-effective-
sample result looks like. That is a hypothesis for the next phase, **not** an
edge claim.

## 3. Regime analysis (in-sample, no look-ahead)

`build/phase4/regimes/regime_report.txt` classifies each campaign's **open
time** using only closed bars available at that time (trailing ATR(14)
percentile in a 182-day trailing window, EMA(50) trend sign, session). Every
regime row carries its own n; categories with n<10 are labelled
INSUFFICIENT. The full tables are in that file; no regime is claimed to be
statistically distinguishable.

## 4. Verdict

* The frozen strategy does **not** show a defensible positive edge: the
  in-sample campaign expectancy is **−0.25 R** gross / **−0.40 R** net and the
  holdout is **−0.32 R** gross / **−0.46 R** net (bootstrap CI on the in-sample
  mean: −0.55 … +0.15 R; cluster-robust −0.60 … +0.23 R). Both are compatible
  with zero, and both are negative after modelled costs.
* The holdout confirms activity (750 campaigns) and reproduces the *shape* of the
  distribution (median −1 R, ~80 % stops) but not the sign of the aggregate.
* **RESEARCH_VALIDATION: INSUFFICIENT_EVIDENCE** for an edge claim. The correct
  next step is not more parameter search but a pre-registered, longer/forward
  sample with the London-vs-New-York hypothesis tested independently.

## 5. What this does NOT establish

* No profitability, expectancy, win-rate or drawdown claim for live trading.
* No claim that London is profitable — one positive bucket over two windows is a
  hypothesis, not evidence.
* Costs/slippage/commission on the holdout are not measured (only modelled on the
  in-sample window).
* The lifecycle exits are theoretical; a live campaign can end differently.
