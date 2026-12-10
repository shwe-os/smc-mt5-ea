# PHASE 2 — FINAL REPORT

**Objective (as authorised):** establish whether the implemented SMC strategy can
identify valid setups on **real** historical market data — not to optimise
parameters, not to force signals, and not to claim profitability.

**Result in one line:** yes for the mechanical sequence — one complete Type 1
setup was identified and approved on real Exness history with a fully
reconstructable evidence chain — and the six-month window produced only one
signal because of **two implementation defects (no strategy re-arm after a
terminal state; a target reference that can sit on the wrong side of the entry)**,
not because of market conditions, data limitations or an over-restrictive
confirmed rule.

**Nothing was optimised, Type 3 stayed disabled, live trading stayed disabled,
and no order was ever sent.**

---

## 1. Deliverables

| Document | Content |
|---|---|
| `Documentation/PHASE2_DATA_READINESS.md` | data provenance, validation, sufficiency |
| `Documentation/PHASE2_REPLAY_PARITY.md` | parity matrix + post-audit remediation addendum |
| `Documentation/PHASE2_METHODOLOGY.md` | how the evidence was produced |
| `Documentation/PHASE2_SIGNAL_ANALYSIS.md` | stage census, evidence chain, defects |
| `Documentation/PHASE2_OUTCOME_ANALYSIS.md` | conservative post-signal outcome layer |
| `Documentation/PHASE2_VISUAL_REVIEW.md` | chart-review records + honesty statement |
| `Documentation/PHASE2_LIMITATIONS.md` | explicit limitations |
| `Documentation/PHASE2_FINAL_REPORT.md` | this document |

| Artefact (`build/phase2/`) | Content |
|---|---|
| `data_manifest.json`, `data_quality_report.txt` | real-data manifest + quality report |
| `signals.tsv` | 1 approved signal, 42-column Phase 2 contract |
| `state_transitions.tsv` | 17 production state transitions |
| `rrejections.tsv` | 2 actionable rejections |
| `counters.tsv` | per-symbol analysis counters |
| `outcomes.tsv`, `outcome_report.txt` | 2F outcome layer output |
| `per_symbol_summary.tsv`, `per_strategy_summary.tsv`, `per_session_summary.tsv`, `rejection_reasons.tsv`, `session_exposure.tsv`, `setup_durations.tsv` | 2D summaries |
| `visual_review_index.tsv` | 2G review index |
| `determinism_report.txt` | byte-for-byte repeat-run comparison |
| `unit_test_report_phase2.txt` | executed assertion report |
| `A_faithful/`, `A2_repeat/`, `A3_determinism/` | raw run folders + run reports |

---

## 2. Acceptance criteria (brief §12)

| # | Criterion | Status | Evidence |
|---|---|---|---|
| 1 | Real data provenance documented | **PASS** | `PHASE2_DATA_READINESS.md`; MetaTrader5 IPC from the user's terminal, Exness-MT5Trial7, account 4346****; exact broker symbols XAUUSDm/EURUSDm, digits/point/tick/contract/spreads, export timestamps, SHA-256 of every file |
| 2 | All input files pass validation | **PASS** | 8/8 files, 0 blocking failures; OHLC/calendar/monotonic/grid/integer checks + exhaustive cross-TF aggregation (36,350 buckets, 0 mismatches); broker halts reported with line numbers and classified |
| 3 | Actual H4/D1 vs derived explicitly distinguished | **PASS** | real broker `*_H4.csv` / `*_D1.csv` loaded and labelled REAL; H1/M5/W1 labelled DERIVED per run in `summary.txt`; derived H4/D1 fallback exists and is labelled but was **not** used |
| 4 | Replay parity audited | **PASS** | 131-row matrix (`PHASE2_REPLAY_PARITY.md`); the High-severity port defects were eliminated by evaluating the **production classes** through a data-provider seam |
| 5 | London/New York session gating implemented and tested | **PASS** | `ReplaySessionGate.mqh` (DST-aware, broker-clock conversion, weekend refusal); 100 exercised assertions (`RPS-001…RPS-006`); gate ON in the reported run |
| 6 | No look-ahead | **PASS** | provider watermark (`bar.time + PeriodSeconds â‰¤ T`); `futureBarReadAttempts=0` in every run; RP2-001 asserts a bar that has not closed is invisible |
| 7 | Deterministic replay | **PASS** | two independent six-month runs byte-identical for `signals.tsv`, `state_transitions.tsv`, `rrejections.tsv` (`determinism_report.txt`) |
| 8 | Type 1 and Type 2 independently evaluated | **PASS (with a structural caveat)** | Type 1: 2 setups, 1 approval. Type 2: armed by the campaign, 0 sweeps found, expired. Type 2 is scaling-only by spec and needs a live campaign, so its full sequence is not reachable in a lifecycle-free replay — documented (D4) |
| 9 | Type 3 remains disabled | **PASS** | `type3=off`; engine not evaluated; no Type 3 row anywhere in the artefacts |
| 10 | Every approved signal has a reconstructable evidence chain | **PASS** | 1/1 signal with HTF bias + bias bar time, POI bounds/time, sweep level/time, breakout time/level, CHoCH time, M1 OB time/range/state/touchCount, entry bar + close, stop, target, session, gates (`PHASE2_SIGNAL_ANALYSIS.md` §3) |
| 11 | Every strategy with zero approvals has a diagnostic report | **PASS** | Type 2 diagnostic (D4) and EURUSD Type 1 (expired in `WAITING_FOR_RETEST`, `PHASE2_SIGNAL_ANALYSIS.md` §2/§4) |
| 12 | Outcome analysis uses conservative assumptions | **PASS** | separate layer; entry = close of reference bar; tracking starts next bar; no costs/fills; gap-through-stop exits at open; ambiguous same-candle handling (`PHASE2_OUTCOME_ANALYSIS.md`) |
| 13 | Ambiguous same-candle SL/TP cases are not misclassified | **PASS** | `AMBIGUOUS` class implemented and covered by 60 self-tests; no favourable-first assumption anywhere |
| 14 | Visual review package produced | **PASS (records only)** | review index + per-signal record; **interactive MT5 inspection NOT performed and NOT claimed** |
| 15 | No confirmed mechanical rule changed | **PASS** | pivot 2/2, close-only BOS/CHoCH, wick-through+close-back sweep, full-wick OB, first-touch mitigation, Type 1 sweep direction, Type 2 restriction, tick-volume source, 1 % risk — all untouched (`Core/Constants.mqh` unmodified) |
| 16 | No live trading enabled | **PASS** | replay imports no execution/risk module; exports/tester configs set `AllowLiveTrading=0`; no order API is referenced in the replay path |
| 17 | No profitability claims without appropriate evidence | **PASS** | no P&L modelling; outcome layer reports gross theoretical R and explicitly states n=1 cannot support any statistical conclusion |

### 2.1 Regression status of the Phase 1 baseline
The full unit suite was re-executed after all Phase 2 changes:

```
# TOTAL=2148 PASSED=2148 FAILED=0
# RESULT: ALL TESTS PASSED
```

This includes every Phase 1 assertion (2,000) plus **148 new Phase 2 assertions**
(100 session-gate/`RPS-*` and 48 production-engine/provider/contract/`RP2-*`).
No Phase 1 test was removed or weakened. Report:
`b`build/phase2/unit_test_report_phase2.txt`.

---

## 3. Key results

### 3.1 Data (2A)
8/8 real broker series, 536,578 bars, 31.4 MB, validated; simulated window
2026.06.10–2026.12.10 with 18 months of M15/H4/D1 warm-up and 45 days of M1
warm-up. Broker symbol identity (`XAUUSDm`, `EURUSDm`) preserved. Data is
**SUFFICIENT**.

### 3.2 Parity (2B)
The Phase 1C replay port was audited (131 rows: 97 IDENTICAL, 13 INTENTIONAL,
20 UNINTENTIONAL DRIFT, 1 NOT IMPLEMENTED) and then **removed from the evidence
path**: the replay now evaluates the production strategy classes themselves
through a market-data provider seam, on the live evaluation cadence, with a
shared analysis pipeline. Two High-severity port defects (dead Type 2/3 legal
paths) and the cadence/expiry drift are gone by construction.

### 3.3 Session fidelity (2C)
DST-aware London/NY gating with the authoritative windows, correct handling of
the US/EU divergence weeks, a measured broker-clock mapping (server = UTC;
`brokerDstPolicy=NONE`), and `SESSION_CLOSED` rejection logging. 100 assertions.

### 3.4 Signals (2D/2E)
* 367,708 strategy evaluations over 24,559 M15 bars and 367,577 M1 bars.
* Stage census: 2 set-ups identified, 2 sweeps confirmed, 2 breakouts, 2 M1 OBs,
  **1 approval**, 1 Type-1 expiry, 1 Type-2 expiry.
* Approved signal: XAUUSD SELL, 2026.06.10 15:48 server, New York session,
  entry 4121.576, stop 4130.985, target 4173.680 (wrong side — D2), OB fresh with
  touchCount 0 at approval (the P1-07 mitigation ordering holds on real data).
* Zero look-ahead reads, zero duplicate bars, zero session rejections.

### 3.5 Outcome study (2F)
1 signal â†’ `INVALID_REFERENCES` because the emitted SELL target is above the
entry; **no R statistic is reported for it** and no statistic is invented. The
next 1,440 M1 bars moved ~97 points in the SELL's favour (context only — not a
result, because the emitted target defines no defensible exit).

### 3.6 Visual review (2G)
Records and index produced; interactive inspection explicitly **not claimed**.

---

## 4. Findings that need the user's decision (no rule changed)

| ID | Severity | Finding | Recommendation |
|---|---|---|---|
| **D1** | High | A strategy that reaches `REJECTED`/`EXPIRED` while no campaign is active is **never re-armed** (production resets strategies only on campaign close). One expired setup silences that strategy on that symbol for the rest of the run. | Authorise a Phase 3 defect fix: re-arm terminal strategy states when no campaign is active (state machine already permits `REJECTED/EXPIRED â†’ IDLE`). Regression tests required. |
| **D2** | High | Type 1's target reference (`poi.lower` for SELL / `poi.upper` for BUY) can be on the **wrong side of the entry** after price has left the POI. | Authorise a target-reference definition review (structural target below entry for SELL / above for BUY, or next unbroken liquidity). This is a strategy-definition decision, not an engineering default. |
| **D3** | Medium | `ENTRY_CONFIRMATION` has no expiry counter; a symbol that never finds a preceding OB waits there indefinitely, re-evaluating every M1 bar. | Fix together with D1. |
| **D4** | Medium | Type 2 (scaling) cannot be fully exercised without a campaign lifecycle; `CAMP_SCALING_BLOCKED` is a risk-engine state replay does not model. | Accept as a structural limitation, or authorise a campaign-lifecycle model in Phase 3. |
| **D5** | Info | Replay can approve at most one campaign per symbol per run (no close event). | Report counts as stage counts, never as opportunity counts (already done). |

The default-off diagnostic re-arm switch (`r`rearmAfterTerminalState`) exists in
the replay config but **no reported number depends on it** — the six-month
diagnostic run did not complete inside the test budget and is not used.

---

## 5. What is explicitly NOT claimed

* No profitability, expectancy, win-rate, drawdown or equity statement.
* No claim that one signal is representative, or that the strategy "works".
* No claim that the six-month result reflects market conditions.
* No visual validation (interactive chart inspection was not performed).
* No broker-fill behaviour, spread/slippage/commission/swap modelling.
* No multi-broker or out-of-sample generalisation.
* No parameter optimisation of any kind.

---

## 6. Phase 3 gate (superseded — see PHASE3_FINAL_REPORT.md)

Phase 3 was **not** started during Phase 2. The user subsequently authorised it
('continue the rest phases'); the defects D1/D2 (and D3/D6/D7/D8/D9 found while
fixing them) were repaired and the real-data validation was re-run — see
Documentation/PHASE3_FINAL_REPORT.md and PHASE3_REVALIDATION.md.

**Nothing was committed, pushed, published, deployed or enabled for live
trading in Phase 2.**


---

## 7. Post-run verification notes

* **Determinism.** Two independent six-month runs (build/phase2/A_faithful and
  build/phase2/A3_determinism) produced **byte-identical** signals.tsv,
  state_transitions.tsv, 
rejections.tsv and counters.tsv (SHA-256 in
  uild/phase2/determinism_report.txt); summary.txt is identical after
  normalising the run-folder label it echoes. Verdict: **DETERMINISTIC**.
* uild/phase2/A2_repeat is an auxiliary experiment kept for transparency: a
  repeat run whose persisted Strategy-Tester inputs reduced the window to one
  week. It reproduced the same decision artefacts, which is additional evidence
  that the exercised decisions are window-invariant; it is not used as a result.
* **Final sources recompile clean.** After closing out the unused diagnostic
  re-arm path, SMC_Phase2_ReplayEA.mq5, SMC_ReplayRunner.mq5 and
  SMC_UnitTestRunner.mq5 all compile with **0 errors / 0 warnings**. The
  reported runs used `rearmAfterTerminalState=false`, so disabling that unused
  path cannot change any reported artefact (and the determinism check above was
  taken before the disable).
* **Unit suite.** 2,148 executed assertions, 2,148 passed, 0 failed
  (`build/phase2/unit_test_report_phase2.txt`).
* **Safety.** No execution/risk module is imported by the replay path, every
  tester configuration sets AllowLiveTrading=0, and no order-sending call is
  reachable from the Phase 2 code.
* **No git commit, push, publish or deployment was performed.**
