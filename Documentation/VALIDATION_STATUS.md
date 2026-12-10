# Validation Status — what was actually verified

**Report generated:** 2026-12-10 (Phase 1 final)
**Build under test:** MT5 build 6380 (Wine 11.7 on macOS)
**Rule:** no test result is claimed unless it was produced by actually executing the code.

> **Single source of truth for numbers.** The Phase 1 *baseline* (independently reproduced
> before any edit) is frozen in `Documentation/PHASE1_BASELINE.md` and
> `build/phase1/baseline_test_report_1018.txt`. The *current* result after the Phase 1 fixes is
> recorded below and frozen in `build/phase1/phase1_final_test_report_2000.txt`
> (sha256 `be90f09b1461bed37458eeb3160435f38a603cb768c5ddab18422a4fcae70dee`).
> This section supersedes the mid-project figure of 611 that earlier drafts carried.

---

## Phase 1 summary

| | Baseline (Phase 1A) | After Phase 1 fixes |
|---|---|---|
| Compiler errors / warnings | 0 / 0 | **0 / 0** |
| Include modules | 47 | **52** (replay engine added) |
| Experts | 2 | **3** (replay runner added) |
| Test suites | 8 | **13** |
| Executed assertions | 1018 | **2000** |
| Failures | 0 | **0** |
| MQL5 lines | 18,904 | **30,064** |

The baseline 1018 assertions are **all still present and passing**; every original suite kept its
assertion count. The additional 982 assertions are Phase 1 coverage (strategy-gap audit, risk/exit,
runtime multi-symbol, visual, replay) plus regressions for the defects fixed in
`Documentation/PHASE1_FINDINGS.md`.

### Phase 1 defect fixes (13 high/critical, all recompiled and re-tested)

Session single-timezone defect · §2.3 experimental-evidence violation · Type 1 sweep window ignoring
pivot confirmation · OB mitigation not persisting across restart · campaigns not rebuilt on restart ·
`campaignId` never released on close · Type 1/2 approval unreachable (mitigation ordering) ·
Type 3 approval unreachable (impossible zone test) · Type 2/3 illegal state transition blocking both
engines · daily-loss limit dead code · campaign cap enforced only post-fill · Type 2 direction
mismatch · campaign transitions unvalidated · renderer dead code.

Full register with evidence: `Documentation/PHASE1_FINDINGS.md`.

### A note on the 9 failures found mid-Phase-1

The first Phase 1 execution produced **9 failures out of 1998**. They were investigated
individually, not dismissed:

* **3 were a real production bug** — Type 2 and Type 3 jumped `HTF_CONTEXT_READY → LIQUIDITY_CONFIRMED`,
  which the strategy state machine declares illegal, so both engines could never advance. Production
  was fixed to walk the legal path (`POI_IDENTIFIED → WAITING_FOR_PRICE → LIQUIDITY_CONFIRMED`).
* **6 were stale expectations** that encoded pre-fix behaviour (the single-clock session model and the
  old risk-percent "clamp up"). They were corrected to the authoritative behaviour, with the change
  documented in-file, not bypassed.

After the fixes the suite is 2000/2000.

---

## 1. Compilation — VERIFIED

| Target | Result |
|---|---|
| `MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5` | **0 errors, 0 warnings** |
| `MQL5/Experts/SMC/Tests/SMC_UnitTestRunner.mq5` | **0 errors, 0 warnings** |
| All 47 `MQL5/Include/SMC/**` modules | **0 errors, 0 warnings** (each compiled in isolation and together) |
| All 8 test suites | **0 errors, 0 warnings** |

Compilation was performed headlessly with `tools/mql_compile.sh`, which surfaces every compiler
diagnostic (`path(line,col) : error N: …`) and exits non-zero on any error. Warnings are reported,
not hidden — the final state has none.

## 2. Executable unit / acceptance tests — EXECUTED, ALL PASSED

The suites are **executed** (not merely compiled) inside the MT5 Strategy Tester in
*Math calculations* mode via `tools/mql_run_tester.sh`. The EA runs every suite in `OnInit`, writes
the report to the terminal's `Common/Files` folder and stops the tester.

Current result (post-Phase-1):

```
# TOTAL=2000 PASSED=2000 FAILED=0
# RESULT: ALL TESTS PASSED
```

Reports:
* current — [`build/phase1/phase1_final_test_report_2000.txt`](../build/phase1/phase1_final_test_report_2000.txt) (2242 lines, 104 suite groups, sha256 `be90f09b…`)
* baseline — [`build/phase1/baseline_test_report_1018.txt`](../build/phase1/baseline_test_report_1018.txt) (1139 lines, 56 suite groups, sha256 `850b4ca0…`)

| Suite group | Assertions |
|---|---|
| Structure | 88 |
| Liquidity | 90 |
| Zones (FVG + OB + POI + mitigation + restart) | 134 |
| Execution (EXE-004/009/012, stops, volume, dedupe, filling, fail-closed, recovery, in-flight) | 157 |
| Analytics (journal, signal logger, metrics, UI gates) | 133 |
| Risk (RISK-001…012 + rounding) | 123 |
| Sessions (SES-001…008, bounds) | 118 |
| Sessions — per-session timezone regression (SES-PERTZ) | 20 |
| Entry strategies (Type 1 sequence, campaign state, Type 2 restriction, Type 3 gate, direction) | 175 |
| Strategy-gap audit (M1 swing, evidence split, Type 3 refusal, restart/stage) | 273 |
| Risk & exit configuration (RE-001…012) | 224 |
| Multi-symbol runtime (RT-001…010) | 204 |
| Visual rendering logic (VIS-001…009) | 129 |
| Replay determinism (RP-001…010) | 128 |
| **Total** | **2000** |

Specific acceptance IDs that executed and passed include:
`STR-001…STR-020`, `FVG-*`, `OBX-*`, `POI-*`, `EXE-*`,
`RISK-001…RISK-012`, `RISK-ROUND`, `SES-001…SES-008`, `SES-BOUND`, `SES-PERTZ-001…019`,
`T1-SEQ`, `T1-NOSWEEP`, `T1-M1SWING-001…004`, `CAMP-SEQ`, `BLOCK-001…005`,
`VOL-001…004`, `T2-EXPERIMENTAL-001`, `T2-INDUCEMENT-001`, `T3-DISABLED-001`,
`RE-001…RE-012`, `RT-001…RT-010`, `VIS-001…VIS-009`, `RP-001…RP-010`.

### How to reproduce

```bash
cd /Users/aungkyaw/workspace/trade
./tools/mql_sync.sh
./tools/mql_compile.sh \
  "$HOME/Library/Application Support/net.metaquotes.wine.metatrader5/drive_c/Program Files/MetaTrader 5/MQL5/Experts/SMC/Tests/SMC_UnitTestRunner.mq5"
./tools/mql_run_tester.sh 'SMC\Tests\SMC_UnitTestRunner' smc_unit_test_report.txt 360 EURUSD M15 3
grep -E '^# TOTAL|^# RESULT' build/tester/smc_unit_test_report.txt
```

---

## 3. NOT verified — and why

These items from the definition of done are **not** satisfied in this delivery. They are listed
explicitly so nothing is over-claimed.

| DoD item | Status | Reason |
|---|---|---|
| #12 Restart recovery *against a live broker* | **PARTIAL** | Persistence round-trip and OB-mitigation restore are executed (STR-018, EXE-REC). A real terminal restart with live positions requires a connected account. |
| #14 Integration tests | **PARTIAL** | Broker-dependent cases (partial fills, real rejections, SL-modify failures, live reconcile) cannot execute offline. Listed with procedures in `MQL5/Tests/Integration/README.md`. |
| #15 Strategy Tester strategy backtest | **NOT DONE** | The MetaQuotes-Demo connection drops immediately on this machine (`'…': connection to MetaQuotes-Demo lost`), so a market-data strategy backtest could not be run. The *test harness* runs fine because it needs no history. |
| #16 Visual chart validation | **NOT DONE** | Requires an interactive MetaTrader session with a chart; this workstation is driven headlessly. |
| Gate C multi-symbol simultaneity | **NOT DONE** | Needs a multi-symbol tester run with independently advancing symbol ticks. |
| Gate E (real ticks, out-of-sample, demo forward test) | **NOT DONE** | Requires broker history and a demo account connection. |

**No performance, profitability or "it trades well" claim is made anywhere in this repository.**

---

## 4. What the tests do and do not prove

**Proven by execution**

* Pivot strictness and confirmation timing (including that a pivot with only one closed right candle
  is not confirmed) — the no-look-ahead boundary.
* BOS/CHoCH require a close; wick-only penetration never qualifies.
* Sweep semantics including the equality case.
* OB full-wick zone, first-wick-touch mitigation, one-way mitigation, mitigation surviving a restore.
* OB qualification gates (BOS + FVG + liquidity + HTF bias + displacement).
* Campaign budget arithmetic: 1% budget, scale-in accounting, rejection when the total would exceed
  the budget, minimum-lot-above-budget rejection, volume rounding down, per-symbol property effects.
* Session windows, London and New York DST transition instants, broker clock shift, invalid config
  blocking entries.
* Type 2 scaling restriction: blocked after entry, released only when the target is reached,
  persisted across a restore, fail-closed on unknown campaign.
* Type 3 volume-configuration gate rejecting with `VOLUME_CONFIGURATION_INVALID`.
* Duplicate-signal prevention, magic-number ownership (foreign positions ignored).
* Strategy and campaign state machines refusing illegal transitions.
* Persistence round-trip and crash tolerance for the recovery journal.

**Not proven (requires a live terminal)**

* That an order is actually accepted by a broker and produces the expected position.
* Real spread/margin/stop-level broker behaviour.
* A full bar-driven end-to-end Type 1/2/3 trade on real market data.
* Multi-symbol simultaneous operation in the tester.
* Profitability of any kind.

---

## 5. Honest summary

* The mechanical core is implemented exactly as specified and is **covered by 2000 executed
  assertions with zero failures** (1018 baseline preserved + 982 Phase 1 additions).
* The system compiles cleanly with no warnings.
* Everything that depends on a connected broker or an interactive chart remains **unverified** and
  is documented as such rather than assumed.
