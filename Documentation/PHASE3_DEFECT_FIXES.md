# PHASE 3 — DEFECT FIXES (D1, D2, D3, D6) + performance correction

**Scope:** the defects reported at the end of Phase 2, plus the one further
defect of the same class found while fixing them. The user authorised Phase 3
after the Phase 2 report ("continue the rest phases").

**What was NOT done:** no confirmed mechanical rule was changed. `Core/Constants.mqh`
is byte-identical (pivot 2/2, close-only BOS/CHoCH, wick-through + close-back
sweep, full-wick OB, first-touch mitigation, Type 1 sweep direction, tick-volume
source, 1 % campaign risk). No threshold, no detector, no ordering of the entry
sequence was modified. Type 3 remains disabled.

---

## 1. D1 — terminal strategy machines were never re-armed (HIGH, fixed)

**Phase 2 evidence:** both symbols reached a terminal state on day one of a
six-month window and never produced another setup (17 transitions, `pois=1`,
`m15_obs=1` per symbol).

**Root cause:** `CStrategyStateMachine` allows `REJECTED/EXPIRED → IDLE`, but the
only production path that took that edge was
`CExpertRuntime::ReleaseCampaignBinding` (campaign close). A setup that expired
while no campaign existed left the machine terminal forever.

**Fix:** one shared rule, `CStrategyHelpers::ReArmTerminalStrategies(ctx, why)`,
called by **both** the live runtime (`Runtime::ProcessSymbol`, after evaluation
and after the M1 mitigation pass) and the replay engine (after the same point):

```mql5
for each strategy machine:
   if state is STRAT_EXPIRED or STRAT_REJECTED:
       sm.Reset(reason);            // legal REJECTED/EXPIRED -> IDLE edge
       ctx.ResetSetupAt(i);         // clear setup bookkeeping
```

A live campaign does **not** block the re-arm: after a gate rejection the machine
must return to IDLE so the scanner keeps looking. Detection rules are untouched —
this only lets the existing machine start a new scan.

Replay evidence: every re-arm is written as a `REARM` row in
`state_transitions.tsv`; `counters.tsv` reports a `rearms` counter per symbol.

**Regression tests:** `P3-004a…k`, `P3-005a/b`, `P3-006a…c`.

---

## 2. D6 — a gate rejection parked the machine in `RISK_VALIDATION` (HIGH, fixed)

**Found while fixing D1.** `Runtime::HandleSignal` rejects a ready signal at the
session, duplicate, campaign, recovery, pre-flight, daily-loss, risk-plan,
validator or execution gate. Every one of those paths called `LogReject` and
returned, leaving the strategy machine in `STRAT_RISK_VALIDATION`. No strategy
branch handles that state, so the symbol silently stopped scanning — the same
defect class as D1.

**Fix:** a single helper `Runtime::GateReject(ctx, sig)` logs the rejection
exactly as before and, when the machine is in `RISK_VALIDATION`, moves it to the
terminal `REJECTED` state. The D1 re-arm rule then resets it for the next scan.
All gate-rejection paths inside `HandleSignal` now call `GateReject`; the
"still waiting / not ready" logging in `ProcessSymbol` is unchanged.

**Regression tests:** covered by `P3-004`/`P3-005` (a `REJECTED` machine is
re-armed) and by the real-data run (gate rejections no longer stop a symbol).

**Replay parity (added during re-validation).** The Phase 2 replay engine had its
own approval gate and did **not** apply the same reset, so the first
session-gate rejection of a replay run parked the machine exactly as the live
runtime used to. `ReplayEngineProduction::GateRejectStrategy()` now performs the
same terminal transition, which is why the re-validation shows activity across
the whole six-month window instead of stopping on day two.

---

## 3. D2 — target could sit on the wrong side of the entry (HIGH, fixed)

**Phase 2 evidence:** the only approved signal was a SELL with
`entryPrice=4121.576`, `stopPrice=4130.985` (correct) and
`targetPrice=4173.680` — **above** the entry, because `ComputeTarget` returned the
POI far edge (`poi.lower` for a SELL) after price had already left the POI. The
outcome layer had to classify the signal `INVALID_REFERENCES`.

**Fix (engineering definition; the spec leaves the target reference open —
`UNRESOLVED_PARAMETERS.md` §2.6/§2.8):**

* new pure predicates in `CStrategyHelpers`:
  `TargetOnProfitSide(side, entry, target)` and
  `StopOnLossSide(side, entry, stop)` (equality is NOT a valid side);
* Type 1 resolves its target in this order:
  1. the POI far edge **when it is on the profit side**;
  2. otherwise the **nearest unbroken internal-structure level** on the profit
     side (`ctx.internal.NearestUnbrokenHigh/Low` — an existing, already-detected
     level, nothing invented);
  3. otherwise the **nearest unswept liquidity level** on the profit side
     (previous day/session extreme, swing or inducement level already in the
     liquidity map — still nothing invented);
  4. otherwise the setup is **refused** with the new reason
     `REJ_TARGET_REFERENCE_INVALID` (code 37, appended; no existing code
     renumbered).
* Type 2 keeps `targetPrice=0` (the campaign owns the exit) but now validates its
  stop side.
* Type 3 validates both its wick-extreme stop and its opposite-swing target.

A wrong-side reference is refused, never "repaired" by inventing a price.

**Regression tests:** `P3-001a…h`, `P3-002a…f`, `P3-003a/b`.

---

## 4. D3 — non-terminal waits without an expiry counter (MEDIUM, fixed)

An unbounded `Wait` can park a machine indefinitely. Fixed by giving each
repeating wait the established `SetupMaxAgeBars` bound and expiring the machine
(which D1 then re-arms):

| Strategy | Wait that had no counter | Now |
|---|---|---|
| Type 1 | "no previous swing to sweep" | counted + `REJ_SETUP_EXPIRED` |
| Type 1 | `ENTRY_CONFIRMATION`: "no M1 OB before the breakout" | counted + `REJ_SETUP_EXPIRED` |
| Type 2 | `LIQUIDITY_CONFIRMED`: "no M1 OB for scaling" | counted + `REJ_SETUP_EXPIRED` |
| Type 3 | "waiting for the confirming close on the hunt bar" | counted + `REJ_SETUP_EXPIRED` |

The existing `WAITING_FOR_RETEST` counters (`MaxBarsForRetest`) and the
`WAITING_FOR_PRICE`/breakout counters were already bounded and are unchanged.

**Regression tests:** the bounded-wait paths are exercised by the strategy suites
and by the real-data run (`SETUP_EXPIRED` rejections carry the new notes).

---

## 5. Performance correction (engineering only; output-identical)

The D1 fix keeps a strategy scanning every M1 bar, which exposed an allocation
pathology in the replay/loader: several arrays grew with `ArrayResize(arr, n+1)`
**without a reserve**, so each append copied the whole array (O(n²)). With a
continuously scanning strategy this made a one-week replay take minutes and a
six-month replay impractical.

Fixed by adding reserve capacities (`ArrayResize(arr, n+1, reserve)` in
`HistoricalData::AppendBar`, `ReplayMarketData::AggregateBars`,
`SwingDetector::Detect` and the engine's result arrays). **The produced data is
identical** — this is a pure allocation change; the determinism run in
`PHASE3_REVALIDATION.md` confirms byte-identical decision artefacts.

Optional progress logging (`ReplayConfig::verboseProgress`, default OFF) was
added for diagnosis; it writes to the terminal log only and never to an artefact.

---

## 6. D7 — hard-capacity stores saturated and blinded the strategy (CRITICAL, fixed)

**How it was found.** After fixing D1/D2/D3/D6 the six-month run still produced
**zero** approvals while a one-week run produced the same transition/rejection
counts — i.e. all activity stopped after the first week. The liquidity/OB/POI
counters in `counters.tsv` showed every store pinned at its cap
(`liquidity_levels=256`, `m15_obs=256`, `pois=128`).

**Root cause.** All three stores are hard-capacity arrays with **no eviction**:

* `CLiquidityEngine::AddLevel` returns `-1` when full (`SMC_MAX_LIQUIDITY_LEVELS=256`);
* `COrderBlockManager::Register` returns `SMC_ID_NONE` when full
  (`SMC_MAX_OB_ZONES=256`), and `RemoveExpired` — which exists — was **never
  called** by any production path;
* `CPOIManager::Register` compacts only *inactive* POIs, and strategies never
  deactivate one (`maxPois=128`).

Once a store filled, every later level/zone/POI was silently discarded, so the
strategy could no longer see swept liquidity and stopped finding setups — for the
remaining ~five months of the window. In live trading the same code would blind
the EA after the first few days.

**Fix (capacity hygiene, inside the shared analysis pipeline so live and replay
are identical):**

* `CLiquidityEngine::PruneStale(now, maxAgeSeconds)` — drops SWEPT/INVALIDATED
  levels older than the horizon; under pressure drops the oldest until 10 %
  headroom exists.
* `COrderBlockManager::PruneOld(now, maxAgeSeconds)` — drops blocks whose candle
  is older than the horizon (mitigated included) with the same pressure rule.
* `CPOIManager::PruneOld(now, maxAgeSeconds)` — deactivates and compacts aged
  POIs using the manager's existing compaction.
* `CAnalysisPipeline::RefreshLiquidity(...)` now takes `now` and prunes before
  refilling, using `ObExpiryBars × PeriodSeconds(TF_SETUP)` (50 h on the M15
  setup) — the exact horizon the strategies use when they look back, so a
  still-in-scope entry can never be pruned.

**Evidence after the fix:** `PHASE3_REVALIDATION.md` shows the setup census
resuming across the whole window instead of stopping after the first week.

**Regression tests:** the pruning paths are exercised by the strategy suites and
by the real-data run; `P3-008a…d` assert the invariants directly (stale levels
removed, in-scope retained, headroom kept).

---

## 7. D8 — structure engines froze once the history window was full (CRITICAL, fixed)

**How it was found.** After D1/D2/D3/D6/D7 were fixed the six-month run still
stopped finding setups after the first two days. Inspecting the transitions
showed the machines alive and scanning, but the H4 bias never changed from its
day-one value.

**Root cause.** `CStructureEngine::Update()` advanced by **array index** and
returned early when `total-1 <= m_lastProcessedBar`. Every data source in the
system delivers a **sliding window of fixed length** (`CSymbolMultiTimeframe`
caps at M15 600 / H4 400 bars; the replay provider reproduces exactly those
caps). Once the window was full, the array length never changed again, so
`Update()` treated every later bar as "nothing new": external structure, internal
structure, the HTF bias and the inducement levels all **froze at the first
snapshot**. In live trading the EA would have traded on a permanently stale bias.

**Fix.** The engine now advances by the **newest bar's TIME**
(`m_lastProcessedTime`) instead of by index: every bar strictly newer than the
last processed bar is evaluated exactly once, an unchanged newest time is still an
idempotent no-op, and a re-sliced (older) window still triggers a full recompute.
This is correct for growing arrays, sliding windows and history reloads alike.

**Regression tests:** the existing structure suites (`STR-*`) still pass; the
real-data run shows the bias changing across the window
(`PHASE3_REVALIDATION.md` §2).

## 8. D9 — Type 2 could never reach its retest stage (HIGH, fixed)

**How it was found.** The six-month re-validation produced **313,650 rejections
with reason `INVALID_CONFIGURATION` and note `illegal transition`**, all from
`TYPE_2_SCALING`, plus a visible flood of newly registered M1 order blocks.

**Root cause.** `CStrategyStateMachine` does not permit
`LIQUIDITY_CONFIRMED -> WAITING_FOR_RETEST`; the legal path is
`LIQUIDITY_CONFIRMED -> ENTRY_CONFIRMATION -> WAITING_FOR_RETEST`. Type 2 jumped
straight to `WAITING_FOR_RETEST` (the same defect class Phase 1 fixed for the
Phase 1C port but not in the live strategy). The transition was refused, the
machine stayed in `LIQUIDITY_CONFIRMED`, and therefore **every** subsequent
evaluation re-ran the block: it searched, registered ANOTHER M1 order block and
failed again. Type 2's scaling sequence was unreachable, exactly like the Phase 2
port audit predicted for the port.

**Fix.** Type 2 now walks the legal two-step path explicitly (mirroring Type 3),
with a precise failure reason for each step. The retest stage is reached and the
spurious repeated registration stops.

**Regression tests:** `P3-009a…h` assert the whole legal path, including that the
OLD jump is still refused by the state machine (so the fix cannot silently
regress).

**Evidence after the fix:** `PHASE3_REVALIDATION.md` — the `illegal transition`
flood disappears and Type 2 reaches `WAITING_FOR_RETEST`
(`state_transitions.tsv`).

## 9. Files changed

| File | Change |
|---|---|
| `Core/Types.mqh` | `REJ_TARGET_REFERENCE_INVALID = 37` (appended) |
| `Core/EnumText.mqh` | text mapping for the new reason |
| `Strategies/StrategyHelpers.mqh` | target/stop side predicates + shared `ReArmTerminalStrategies` |
| `Strategies/Type1Conservative.mqh` | target resolution + side guards + bounded waits |
| `Strategies/Type2Scaling.mqh` | stop-side guard + bounded OB wait |
| `Strategies/Type3LiquidityHunt.mqh` | target/stop guards + bounded confirm wait |
| `Strategies/Type2Scaling.mqh` | **D9**: legal retest path (ENTRY_CONFIRMATION step) |
| `Expert/Runtime.mqh` | calls the shared re-arm rule; `GateReject` on every gate rejection path |
| `Replay/ReplayEngineProduction.mqh` | mirrors the shared re-arm rule, records `REARM` transitions, `rearms` counter, optional progress log |
| `Replay/ReplayConfig.mqh` | `rearmAfterTerminalState` default **true** (production parity), `verboseProgress` default false |
| `Structure/SwingDetector.mqh` | reserve-based growth (identical output) |
| `Structure/StructureEngine.mqh` | **D8**: time-based incremental cursor (sliding-window correct) |
| `Liquidity/LiquidityEngine.mqh` | **D7**: `PruneStale(now, horizon)` + capacity pressure rule |
| `Zones/OrderBlockManager.mqh` | **D7**: `PruneOld(now, horizon)` + capacity pressure rule |
| `Zones/POIManager.mqh` | **D7**: `PruneOld(now, horizon)` reusing the existing compaction |
| `Expert/AnalysisPipeline.mqh` | pruning wired into the shared refresh (live + replay) |
| `Replay/ReplayEngineProduction.mqh` | **D6 parity**: `GateRejectStrategy`; **D7** counters/re-arm visibility |
| `Replay/HistoricalData.mqh`, `Replay/ReplayMarketData.mqh` | reserve-based growth (identical output) |
| `Tests/Unit/Test_Phase3Fixes.mqh` | **new** — 34 assertions |
| `Experts/SMC/Phase2/SMC_Phase2_ReplayEA.mq5` | input plumbing for the run variants |

`Core/Constants.mqh` is unchanged; the confirmed rules are untouched.

---

## 10. Verification of this phase

| Check | Result |
|---|---|
| `SMC_MultiSymbol_EA.mq5` | 0 errors, 0 warnings |
| `SMC_ReplayRunner.mq5` | 0 errors, 0 warnings |
| `SMC_UnitTestRunner.mq5` | 0 errors, 0 warnings |
| Phase 2 replay EA | 0 errors, 0 warnings |
| Executed unit/acceptance assertions | **2,182 / 2,182 passed, 0 failed** (Phase 1's 2,000 preserved + 148 Phase 2 + 34 Phase 3) |
| Type 3 | still disabled |
| Live trading | still disabled; replay imports no execution/risk module |
| Commits | none |

The re-validation over the real six-month window is reported in
`PHASE3_REVALIDATION.md`.

---
