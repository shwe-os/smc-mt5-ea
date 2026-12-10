# PHASE 3 — FINAL REPORT

**Authorisation:** the user asked to continue the remaining phases after the
Phase 2 report, which explicitly requested authorisation to fix defects **D1**
(no re-arm after a terminal state) and **D2** (target on the wrong side of the
entry).

**Outcome in one line:** five implementation defects were found and fixed
(D1, D2, D3, D6, D7, D8, D9 — the last four surfaced only while re-validating),
the confirmed mechanical rules are untouched, the strategy now keeps scanning the
whole six-month window and approves **2 geometrically valid Type 1 signals** (one
London BUY on EURUSD, one New York SELL on XAUUSD), with the full suite at
**2,204/2,204 assertions** and byte-identical determinism across two runs.

---

## 1. Deliverables

| Document | Content |
|---|---|
| `Documentation/PHASE3_DEFECT_FIXES.md` | every defect, root cause, fix, tests |
| `Documentation/PHASE3_REVALIDATION.md` | the six-month re-validation result |
| `Documentation/PHASE3_FINAL_REPORT.md` | this document |
| `Documentation/PHASE2_*.md` | Phase 2 evidence (retained unchanged) |

| Artefact (`build/phase3/`) | Content |
|---|---|
| `signals.tsv` | 2 approved signals, 42-column evidence chain |
| `state_transitions.tsv` | 249,897 production transitions (incl. 34,354 `REARM` rows) |
| `rejections.tsv` | 34,354 actionable rejections |
| `counters.tsv`, `summary.txt` | per-symbol counters and config/provenance summary |
| `per_strategy_summary.tsv`, `per_symbol_summary.tsv`, `rejection_reasons.tsv`, `setup_durations.tsv` | stage census |
| `outcomes.tsv`, `outcome_report.txt` | conservative post-signal outcome layer |
| `visual_review_index.tsv` | chart-review index |
| `determinism_report.txt` | byte-for-byte repeat-run comparison |
| `unit_test_report_phase3.txt` | executed assertion report |
| `raw_validation/`, `determinism_run/`, `run_report.txt` | raw run folders |

Phase 2's artefacts under `build/phase2/` are **not overwritten**.

---

## 2. Defects fixed in Phase 3

| # | Severity | Defect | Fix |
|---|---|---|---|
| D1 | High | A strategy that reached `REJECTED`/`EXPIRED` with no campaign was never re-armed → one expiry silenced the strategy for the rest of the run | shared `CStrategyHelpers::ReArmTerminalStrategies`, called by the live runtime **and** replay |
| D2 | High | Type 1 target could sit on the **wrong side** of the entry (Phase 2's only signal had a SELL target above entry) | target resolution order: POI far edge → nearest unbroken internal level → nearest unswept liquidity level → **refuse** with `REJ_TARGET_REFERENCE_INVALID`; stop-side guard as well |
| D3 | Medium | several repeating `Wait` paths had no expiry counter (`ENTRY_CONFIRMATION`, Type 2 OB search, Type 3 confirm, Type 1 no-swing) | `SetupMaxAgeBars` bound + expiry on every such path |
| D6 | High | a gate rejection left the machine in `RISK_VALIDATION` (a state no strategy branch handles) → symbol silently stopped scanning | `Runtime::GateReject` + replay-parity `GateRejectStrategy` move the machine to `REJECTED`, which D1 re-arms |
| D7 | **Critical** | liquidity/OB/POI stores are hard-capacity arrays with no eviction: they saturated and the strategy stopped seeing new levels (the Phase 2 "one signal in six months" root cause) | `PruneStale` / `PruneOld` on all three stores, wired into the shared analysis pipeline with the strategy's own `ObExpiryBars` horizon |
| D8 | **Critical** | structure engines advanced by **array index** and froze once the fixed-length history window filled → H4 bias and structure never updated again (live too) | time-based incremental cursor (correct for growing, sliding and reloaded windows) |
| D9 | High | Type 2 jumped `LIQUIDITY_CONFIRMED → WAITING_FOR_RETEST`, which the state machine forbids → its scaling sequence was unreachable and every evaluation re-registered an OB (313,650 spurious rejections) | walk the legal `ENTRY_CONFIRMATION` step (mirrors Type 3) |

Plus one **engineering** correction (no output change): array growth with reserve
capacities in the loader/detectors/engine, which turned a pathological
allocation cost into a normal one and made the six-month re-validation practical.

---

## 3. Re-validation result (details in `PHASE3_REVALIDATION.md`)

* 367,708 evaluations over 24,559 M15 bars and 367,577 M1 bars.
* **Type 1:** 9 setups → 7 sweeps → 7 breakouts → 7 M1 OBs → 5 risk-validation →
  **2 approved** (after session/campaign/duplicate gates); 4 rejected
  (3 session, 1 target-geometry), 3 expired.
* **Type 2:** 29,357 setups now reach the retest stage (D9 works); 0 approvals —
  structurally blocked by the campaign lifecycle (D5/D4) and the OB freshness
  race; **not** relaxed to force a signal.
* Approved signals (both `FRESH` OB at approval, valid geometry):
  * EURUSD BUY, **2026.06.10 07:48 server, London**, entry 1.155440,
    stop 1.155310, target 1.165530.
  * XAUUSD SELL, 2026.06.10 **16:31 server, New York**, entry 4125.901,
    stop 4132.340, target 4106.728.
* Conservative outcome layer: both hit the structural stop within 24 h
  (2 min and 33 min), 0 target hits, 0 ambiguous, 0 invalid references.
  **n = 2 — no profitability conclusion is drawn.**

---

## 4. Acceptance criteria for Phase 3

| Criterion | Status |
|---|---|
| Phase 2 D1 fixed with regression tests | **PASS** (`P3-004…P3-006`, real-data re-arm rows) |
| Phase 2 D2 fixed with regression tests | **PASS** (`P3-001…P3-003`; both new signals have valid geometry) |
| Phase 2 D3 fixed | **PASS** (bounded waits + expiry, exercised by the run) |
| New defects found during re-validation fixed | **PASS** (D6, D7, D8, D9) with tests (`P3-008`, `P3-009`) |
| No confirmed mechanical rule changed | **PASS** — `Core/Constants.mqh` unchanged; no threshold/detector/ordering change |
| Confirmed engineering parameters unchanged | **PASS** (`obExpiryBars=200`, `setupMaxAgeBars=50`, `maxBarsForRetest=10`, `fvgMaxAgeBars=200`, 1 % risk) |
| Type 3 remains disabled | **PASS** |
| Live trading remains disabled | **PASS** — no execution/risk import in the replay path, `AllowLiveTrading=0` in every tester config |
| Deterministic replay | **PASS** — byte-identical decision artefacts across two six-month runs |
| No look-ahead | **PASS** — 0 future-bar read attempts; provider watermark tests |
| Full test suite green | **PASS** — 2,204/2,204 executed assertions |
| Real-data evidence regenerated after the fixes | **PASS** — `build/phase3/` |
| No commit / push / deploy | **PASS** |

---

## 5. Open items (not fixed in Phase 3 — each needs a decision, not a patch)

| ID | Item | Why it matters |
|---|---|---|
| D4 | Type 2 reaches retest 29,357 times but is refused by `OB_ALREADY_MITIGATED` (19,080) / `INVALID_STOP_LOSS` (7,297) / campaign lifecycle | Type 2 scaling is still **unvalidated as an entry engine**; a dedicated study of the OB freshness race and the campaign release target is needed |
| D5 | Replay cannot close a campaign ⇒ at most one campaign per symbol per run | caps approved signals at one per symbol; a campaign-lifecycle model (or live demo forward test) is required to measure more |
| D10 | re-arm churn (~34k re-arm events, 250k transitions over six months) | correct but verbose; a "one re-arm per M15 bar" policy would cut artefact volume without changing decisions |
| — | Very tight structural stops (EURUSD signal: 13 points) | structural by spec; widening it would be a rule change and was **not** done |
| — | Phase 3 validation is a single six-month in-sample window on one broker | no out-of-sample, no second broker, no statistical inference |

---

## 6. Recommended next step (needs authorisation)

Phase 4 candidates, in order of value:

1. **Type 2 reachability study** (D4/D5): model or forward-test the campaign
   lifecycle so scaling can be exercised, and analyse the OB-freshness race that
   refuses 65 % of scale-in attempts.
2. **Out-of-sample validation** on a different six-month window and/or a second
   broker feed, using the same fixed configuration.
3. **Live demo forward test** of the fixed EA (still with Type 3 disabled and
   trading off until explicitly armed) to validate execution-side behaviour that
   bar replay cannot model.

None of these is started. **No live trading was enabled, no order was sent, and
nothing was committed, pushed or deployed in Phase 3.**
