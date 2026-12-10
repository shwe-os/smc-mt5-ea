# PHASE 4 — OPEN ITEMS

**Scope:** every open defect, limitation and newly-found issue that Phase 4 work must
either close, quantify or explicitly accept. Read-only audit output: nothing here
proposes a change to a confirmed mechanical rule, and no source file was modified.

**Snapshot:** commit `8fe808c` (`phase4-quant-validation`). All `file:line`
citations refer to that commit. The working tree was being edited **during** this
audit (see `PHASE4_REPOSITORY_AUDIT.md` §0.2); uncommitted work is marked
`[WORKTREE — not evidence]` and is never treated as established.

**ID convention:** `D4/D5/D10` are the Phase 2/3 defect IDs carried forward.
`N1…N20` are new Phase 4 findings. The audit document's §4.2 no-op-statement rows
`N-1…N-5` are a local enumeration, not these IDs: `N-3 → N1`, `N-1 → N16`,
`N-2 → N17`, `N-4`/`N-5` are intentional and have no open item.

Status legend: **OPEN** · **OPEN (design limitation)** · **EVIDENCE NEEDED** ·
**ACCEPTED (documented)** · **NEW**.

---

## 1. D4 — Type 2 "OB freshness race" (19,080 `OB_ALREADY_MITIGATED`)

**Status: OPEN — mechanism identified in code; bug-vs-legitimate not decidable from
the existing artefacts. EVIDENCE NEEDED.**

### 1.1 What the evidence says

| Fact | Source |
|---|---|
| `TYPE_2_SCALING / OB_ALREADY_MITIGATED = 19,080` | `build/phase3/rejection_reasons.tsv` |
| Type 2 reached the retest stage `29,357` times and produced `0` approved scale-ins | `build/phase3/per_strategy_summary.tsv` (`setups_identified=29357`, `strategy_approved=0`) |
| Both approved signals in the whole window are Type 1 | `build/phase3/signals.tsv` (2 rows) |

### 1.2 What the code actually does (mechanism)

Order inside one evaluation instant — `CReplayProductionEngine::EvaluateAt`
(`MQL5/Include/SMC/Replay/ReplayEngineProduction.mqh:404-465`):

1. `MaybeRearm` (`:412`);
2. Type 1 (`:421-444`), Type 3 (`:446-453`), Type 2 (`:455-461`) evaluate — Type 2
   only when a campaign exists (`:456`);
3. **then** `ConsumeM1Mitigation` (`:464` → `:347-360`) feeds the newest closed M1
   bar into `ctx.m1Blocks.UpdateOnBar`, which applies the immutable **first-wick-touch
   latch** (`MQL5/Include/SMC/Zones/OrderBlockManager.mqh:279-295`).

Type 2's retest stage (`MQL5/Include/SMC/Strategies/Type2Scaling.mqh:273-327`):

* `:282-287` — if `m1Blocks.IsFresh(obId)` is false → `sm.Reject(REJ_OB_ALREADY_MITIGATED)`
  and return. **This check runs before the retest predicate.**
* `:290` — otherwise `OrderBlockRetested(m1, n1-1, ob, side)`, whose pre-condition is
  that the bar *entered the zone* **and** closed back outside
  (`MQL5/Include/SMC/Strategies/StrategyHelpers.mqh:189-202`: `entered = low<=ob.high && high>=ob.low`).

That "entered the zone" condition is **the same predicate** that permanently
mitigates the block (`OrderBlockManager.mqh:279`, "`touched`") with no way back
(`OrderBlockManager.mqh:18-24,282-295` — one-way latch, no resurrection API).

Two independent ways the 19,080 arise, and they cannot be told apart from the
existing evidence:

* **(a) Ordering within a pass.** A retest bar is processed by the strategy first
  and by the mitigation pass second, so *that* bar can still approve. But any
  **earlier** wick that touched the zone has already latched the block, so the
  setup dies before the reclaim bar exists. Because the OB is selected as the last
  opposite candle before `n1-1` (`Type2Scaling.mqh:227`), the zone is at most one
  bar behind the reference bar — i.e. price is usually inside/next to it and a
  first touch is likely to precede the reclaim.
* **(b) Re-registration churn.** `COrderBlockManager::Register`
  (`OrderBlockManager.mqh:188-234`) has **no zone de-duplication**, and replay
  never attaches an `IObMitigationHistory` (the seam is only wired in live:
  `MQL5/Include/SMC/Expert/Runtime.mqh:976-983`; replay sets `m_history=NULL`
  because `SetMitigationHistory` is never called on the replay path). So after each
  D1 re-arm the same physical candle can be registered again as a brand-new
  `OB_FRESH` record (`OrderBlockManager.mqh:219-227`), be touched again, and be
  rejected again. This can repeat many times per zone, which is a plausible
  generator of a five-figure count for a 6-month, 2-symbol window.

Neither mechanism is established as the dominant one. Both are consistent with
`strategy_approved=0` while `setups_identified=29,357`.

### 1.3 Why the artefacts cannot settle it

`build/phase3/rejections.tsv` has only 7 columns
(`symbol, time, strategy, side, reason, note, session` — `:1`). It records **no**
OB id, OB time, OB range, OB state, touch count, or the triggering M1 bar. The
Phase-2/3 engine records OB evidence only for **approved** signals
(`ReplayEngineProduction.mqh:560-573`, in `RecordSignal`, not `RecordRejection`).

### 1.4 Evidence required to decide bug vs legitimate

| # | Evidence | How |
|---|---|---|
| E1 | Per-rejection Type-2 diagnostic row: `symbol, time, obTime, obHigh, obLow, obState, obTouchCount, obMitigatedTime, entryRef, stopRef, triggering M1 time/OHLC` | a new diagnostic channel in the replay engine |
| E2 | For each of the 19,080 rows, compare the **mitigation bar time** with the **reclaim bar time** | from E1 |
| E3 | Re-run with an instrumented copy that records, at the moment of the freshness failure, whether the *current* bar would have satisfied `OrderBlockRetested` | counterfactual measurement |
| E4 | Count how many **distinct OB candle times** account for the 19,080 rows | decides mechanism (a) vs (b) |

**Decision rule (for a later phase, not this audit):**

* if E2 shows the OB was latched on a bar **strictly before** the reclaim bar →
  **legitimate** under the immutable §1.4 first-touch rule; the finding is a
  *strategy-reachability* limitation, and any remedy is a Type-2 sequencing
  decision, never a mitigation change;
* if E2 shows many rows where the freshness failure happened on the **same** bar
  that was a valid reclaim → **ordering bug** in the Type-2 path;
* if E4 shows a small number of OB candle times dominating → mechanism (b),
  i.e. an OB-identity/registration defect, not a freshness race at all.

> `[WORKTREE — not evidence]` The uncommitted Phase-4 research layer adds exactly
> E1: `type2Diagnostics` rows with `obTime/obHigh/obLow/state/touchCount/entry/stop/barClose`
> (`git diff` of `ReplayEngineProduction.mqh`, `DiagnoseType2`). Until that code is
> committed and re-run, D4 remains **UNVERIFIED**.

---

## 2. D5 — campaign lifecycle cap in replay (≤ 1 campaign per symbol per run)

**Status: OPEN (design limitation) at `8fe808c`; actively being addressed in the
uncommitted working tree.**

### 2.1 Where the code caps it

`CReplayProductionEngine::HandleSignal`
(`MQL5/Include/SMC/Replay/ReplayEngineProduction.mqh:634-688`):

* `:664` — `bool startsCampaign=(st.ctx.campaignId==0);`
* `:665-673` — once a campaign exists, **any further Type-1 signal** is refused with
  `REJ_DUPLICATE_SIGNAL` / note `campaign already active on symbol`;
* `:680-687` — on the first approval the campaign is created
  (`st.ctx.campaignId=m_nextCampaignId; st.campaign.Init(...)`) and walked to
  `CAMP_INITIAL_ENTRY` only.

There is **no** statement anywhere in the engine that clears `ctx.campaignId`, and
no `CAMP_CLOSING/CLOSED/NONE` transition exists on the replay path: grep over
`ReplayEngineProduction.mqh` finds `CAMP_INITIAL_ENTRY` (`:686`) as the only
campaign-state transition. Consequence:

* at most **one** campaign per symbol per run ⇒ at most one Type-1 approval per symbol;
* Type 2 is gated on `st.ctx.campaignId!=0` (`:456`) so it can only ever run inside
  that single campaign;
* no campaign can be closed, so `SetState`/`ReleaseCampaignBinding` semantics of the
  live runtime (`MQL5/Include/SMC/Expert/Runtime.mqh:754-776`) have no replay analogue.

The **legacy** engine has the identical cap
(`MQL5/Include/SMC/Replay/ReplayEngine.mqh:1279-1300`: campaign id assigned once,
never released).

### 2.2 Evidence

| Fact | Source |
|---|---|
| 2 approved signals total, one per symbol, both on the first day of the window | `build/phase3/signals.tsv`; `Documentation/PHASE3_REVALIDATION.md:32,94-95` |
| "at most one campaign per symbol per run" already documented | `Documentation/PHASE2_LIMITATIONS.md:59`; `Documentation/PHASE2_FINAL_REPORT.md:135`; `Documentation/PHASE3_REVALIDATION.md:162`; `PHASE2_REPLAY_PARITY.md:263` |
| Live runtime does release the binding | `Runtime.mqh:716-718` (state `CAMP_CLOSED` ⇒ `ReleaseCampaignBinding`), `:754-776` |

### 2.3 What is needed

A replay campaign-lifecycle model with an explicit, documented exit rule (and no
broker fill assumption), or a live-demo forward test. The committed evidence cannot
support any per-symbol multi-campaign statement.

> `[WORKTREE — not evidence]` The uncommitted change adds
> `simulateCampaignLifecycle` + `UpdateCampaign` + `ReleaseCampaignBinding`, which
> resolves campaigns conservatively (`STOP`/`TARGET`/`STOP_GAP`/`AMBIGUOUS`/`EXPIRED`)
> and releases the symbol so further campaigns can open. **This changes the meaning
> of the Phase 2/3 numbers** and must be a new, separately-labelled evidence set —
> not a silent replacement.

---

## 3. D10 — re-arm churn (34,354 re-arm events)

**Status: OPEN (accepted as correct-but-verbose in Phase 3); Phase 4 should record
why the number exists, not "fix" it.**

### 3.1 Where it comes from

* `MaybeRearm` is called at the top of **every** evaluation that has a valid analysis
  snapshot: `ReplayEngineProduction.mqh:412`, i.e. on every closed M1 bar
  (367,708 evaluations in the run — `build/phase3/summary.txt:9`).
* It loops all three machines, counts those in `STRAT_EXPIRED`/`STRAT_REJECTED`
  (`:382-391`), then calls the **shared** rule
  `CStrategyHelpers::ReArmTerminalStrategies` (`:392-393` →
  `MQL5/Include/SMC/Strategies/StrategyHelpers.mqh:248-266`), pushes a synthetic
  `REARM` transition row (`:395-397`) and increments the per-symbol counter (`:398`).

### 3.2 Exact provenance of 34,354

| Source | Value |
|---|---|
| `build/phase3/counters.tsv` — `rearms` | XAUUSD **17,658** + EURUSD **16,696** = **34,354** |
| `build/phase3/rejections.tsv` — rows per symbol | XAUUSD **17,658**, EURUSD **16,696** = **34,354** |
| `build/phase3/state_transitions.tsv` — rows containing `REARM` | **34,354** |

The three independently agree, and they agree **per symbol**. That is not a
coincidence: every recorded rejection leaves a machine terminal (the strategy calls
`sm.Reject(...)`, e.g. `Type2Scaling.mqh:285,307`; `Type1Conservative.mqh:371,397,403`),
and the next evaluation re-arms exactly that machine. So re-arm churn is **1:1 with
actionable rejections**, which is the correct behaviour after the D1 fix — the number
is a *consequence* of 34,354 terminal rejections, not a separate defect.

Documented already: `Documentation/PHASE3_REVALIDATION.md:29,163`.

### 3.3 Two secondary observations (feed into N10)

1. `CStrategyStateMachine::Reset` (`MQL5/Include/SMC/Core/StateMachine.mqh:144-153`)
   assigns `m_state=STRAT_IDLE` **directly**: it does not go through `Transition()`
   (`:107-132`), does not check `IsAllowed()` (although `REJECTED/EXPIRED→IDLE` is
   legal, `:85`), does not increment `m_transitionCount` and does **not** notify the
   observer (`:128-130`). Re-arm events are therefore *outside* the state-machine
   contract and are only visible because the replay engine writes a synthetic
   `REARM` row. Live re-arm is logged only as `m_log.Info` (`Runtime.mqh:324-327`).
2. A "re-arm once per M15 bar" policy (suggested in
   `PHASE3_REVALIDATION.md:163`) would cut log volume only; it changes no decision.

---

## 4. Type 2 `INVALID_STOP_LOSS` (7,297 cases)

**Status: ACCEPTED — the guard is doing what Phase 3 D2 designed it to do; the
*frequency* is a separate, open question about OB selection.**

### 4.1 Mechanism

`MQL5/Include/SMC/Strategies/Type2Scaling.mqh:300-310`:

```
entryRef2 = m1[n1-1].close                       // reference entry
stopRef2  = StopForSide(side, ob.low, ob.high)   // ob.low (BUY) / ob.high (SELL)
if(!StopOnLossSide(side, entryRef2, stopRef2))   // StrategyHelpers.mqh:224-230
    reject REJ_INVALID_STOP_LOSS "scale-in stop not on the loss side of the entry"
```

`StopForSide` is `zoneLow` for BUY / `zoneHigh` for SELL
(`StrategyHelpers.mqh:205-208`). The rejection therefore fires exactly when the
reference close has already moved **through** the M1 OB zone (below `ob.low` for a
BUY, above `ob.high` for a SELL). Because the OB is picked by
`FindPrecedingOrderBlock(m1,n1,n1-1,side,8,ob)` (`Type2Scaling.mqh:227`) — "the last
opposite-direction candle in the previous 8 M1 bars" — a zone price has already
travelled past is a normal, not exceptional, selection.

### 4.2 Interpretation

* The refusal itself is **correct** (Phase 3 D2: never emit a stop on the profit
  side). Nothing to fix in the guard.
* 7,297 / 29,357 = **24.9 %** of all Type-2 setups reach the retest and are then
  discarded because the selected OB is already behind price. Together with D4
  (64.9 %) and `SETUP_EXPIRED` (27.1 %), **100 %** of Type-2 setups are explained by
  three structural causes; zero reach approval.

### 4.3 What is needed

Not a guard change. A separate, explicitly-labelled study of Type-2 **OB
selection** (which candle the strategy treats as "the resulting M1 OB") — that would
be a strategy-definition question, outside this audit's remit. Evidence required:
the same per-rejection OB diagnostic as D4/E1, which would also give the OB-vs-entry
geometry distribution.

---

## 5. Very tight structural stops

**Status: OPEN (accepted as spec-derived); Phase 4 should quantify, not widen.**

### 5.1 Evidence

| Signal | Symbol | Side | Entry | Stop | Distance | Outcome |
|---|---|---|---|---|---|---|
| 1 | EURUSD | BUY | 1.155440 | 1.155310 | **13 points** (1.3 pip) | `STOP` after 2 minutes, MFE 0.077 R — `build/phase3/outcomes.tsv`; `Documentation/PHASE3_REVALIDATION.md:118-127` |
| 2 | XAUUSD | SELL | 4125.901 | 4132.340 | 643.9 points (USD 6.439) | `STOP` after 33 bars, MFE 1.564 R |

Source values: `build/phase3/signals.tsv` (`entryPrice`, `stopPrice`), reproduced in
`PHASE3_REVALIDATION.md:96-98`.

### 5.2 Why it happens (code)

The stop is pure structure: `StopForSide` returns the OB edge
(`StrategyHelpers.mqh:205-208`), used by Type 1 at
`Type1Conservative.mqh:393` (`stopRef = StopForSide(side, ob.low, ob.high)` where
`ob` is the **M1** entry OB). Nothing in the strategy enforces a minimum stop
distance. The only lower bounds are:

* `RiskManager::BufferPriceFor` = `(StopLossBufferPoints + SpreadBufferPoints) * point`
  = 12 points on a 5-digit FX symbol (`MQL5/Include/SMC/Risk/RiskManager.mqh:55-61`),
  **applied in the live path only** — replay emits the raw structural stop;
* broker minimum stop distance: `RiskManager.mqh:184-193` (`specs.stopsLevelPoints`)
  and `OrderValidator.mqh:470-487` (stop distance + freeze level).

### 5.3 Consequence to state honestly

* In replay the approved stop is **13 points**; in live the same signal would be
  planned at **25 points** (13 + 12 buffer) *if* the plan survives the broker
  minimum-distance and freeze-level gates — which 13-point EURUSD stops may not.
* Therefore the Phase 3 "2 of 2 stopped" outcome study is a statement about
  **raw structural stops**, not about what live would have placed. This distinction
  is not currently made in `PHASE3_REVALIDATION.md:113-129`.
* Widening the stop would be a rule change (explicitly refused in
  `PHASE3_REVALIDATION.md:164`). **Not proposed here.**

**What is needed:** a distribution of `stopDistance` (in points and in ATR/R terms)
over every setup that reached `RISK_VALIDATION` (5 Type-1 setups, only 2 approved),
plus what the live buffer + broker minimum would have done to each. `outcomes.tsv`
today has 2 rows only.

---

## 6. Validation-coverage gaps

**Status: OPEN — all five are declared in the documentation and none is closed by
the Phase 2/3 evidence.**

| # | Gap | Current evidence | What would close it |
|---|---|---|---|
| V1 | **Single in-sample window.** One six-month window, `2026.06.10 00:00 – 2026.12.10 00:00` broker-server time, with no hold-out split. | `SMC_Phase2_ReplayEA.mq5:27-28` (`P2_FROM`/`P2_TO` are compile-time defaults); `build/phase3/run_report.txt:3` (`InpFrom/InpTo`); `Documentation/PHASE3_REVALIDATION.md:3-8` | a pre-registered OOS window (or walk-forward split) run with the same configuration and reported separately |
| V2 | **No out-of-sample / no statistical inference.** n = 2 approved signals over 175,397 M15 bars; no CI, no Monte Carlo, no significance test. | `build/phase3/signals.tsv`; `Documentation/PHASE2_LIMITATIONS.md:123`; `PHASE3_REVALIDATION.md:128,173` | more campaigns (needs D5), OOS, and an explicitly pre-declared statistic |
| V3 | **One broker / one data set.** Data provenance is a single Exness-MT5Trial7 export; H1/M5/W1 are *derived* from M15/M1/D1 (`build/phase3/summary.txt:13-19,36-42`), not real. | same artefact; `Documentation/PHASE2_DATA_READINESS.md` | a second broker's history, plus a spot-check that the derived HTFs match broker-native HTFs |
| V4 | **No real execution validation.** No fills, no spread/slippage beyond the CSV spread column, no margin/stop-level/rejection behaviour, no partial fills. | `ReplayEngineProduction.mqh:5-7,20-30,1249-1251`; `Documentation/VALIDATION_STATUS.md:128-141,167-173` | demo forward test / real-tick tester run with the live EA |
| V5 | **Visual sign-off not done.** No interactive chart review of zones/sweeps/OBs/POIs. | `Documentation/VALIDATION_STATUS.md:138` (DoD #16 NOT DONE); `build/phase2/visual_review_index.tsv` and `build/phase3/visual_review_index.tsv` are *indexes for review*, not reviews | an interactive session with the shipped chart objects, signed off per item in `visual_review_index.tsv` |

---

## 7. New findings (Phase 4)

### N1 — `RP2-CADENCE` regression test is cited but does not exist · **HIGH (integrity)**

`MQL5/Include/SMC/Replay/ReplayEngineProduction.mqh:426-437` justifies the
"pure-skip" optimisation (Type 1 is not re-evaluated on sub-M15 instants when the
machine is in `STRAT_HTF_CONTEXT_READY`) with the sentence
"`--fullCadence` disables it and the equivalence is regression-tested (RP2-CADENCE)".

* `grep -r CADENCE` over the entire repository returns **exactly one** hit: that
  comment.
* The executed suite list (`build/phase4/baseline/unit_test_report.txt`) contains
  `RP2-001…RP2-006` — none of which exercises cadence equivalence; the closest,
  `RP2-004`, is run-to-run determinism.
* `InpFullCadenceRun` is plumbed (`SMC_Phase2_ReplayEA.mq5:31,114`) but **no Phase 3
  artefact was produced with it** — `build/phase3/run_report.txt:4` says
  `fullCadence=false`, and no full-cadence run exists under `build/`.

**Impact:** a documented equivalence claim for a replay optimisation is unverified.
If it is wrong, replay's Type-1 evaluation cadence differs from live and the whole
Phase 2/3 census is affected. Nothing proves it is wrong — but nothing proves it is
right either.

**What is needed:** either the missing test, or a full-cadence vs default run
comparison on the Phase 3 window (fingerprints should match), or the comment
corrected to say "asserted, not tested".

### N2 — Re-arm default is documented as `false` but implemented as `true` · **MEDIUM (documentation integrity)**

| Place | Says |
|---|---|
| `MQL5/Include/SMC/Replay/ReplayConfig.mqh:246-249` | field comment: "Default false = production behaviour." |
| `MQL5/Include/SMC/Replay/ReplayConfig.mqh:304` | `cfg.rearmAfterTerminalState=true;   // PHASE 3 D1 fix: production parity` |
| `MQL5/Include/SMC/Replay/ReplayEngineProduction.mqh:363-373` | "This switch is OFF by default; when ON it lets a 6-month run measure repeated setup opportunities" |

The *implementation* is right after Phase 3 (production re-arms too —
`Runtime.mqh:324-327`), so `true` is the correct default. Both comments are stale
from Phase 2. Low functional risk, real audit risk: a reader would conclude the
Phase 2/3 runs used production-neutral behaviour when they did not.

### N3 — the legacy replay port has diverged from production · **HIGH (duplicate risk)**

See `PHASE4_REPOSITORY_AUDIT.md` §2.3. `MQL5/Include/SMC/Replay/ReplayEngine.mqh`
contains its own port of the three strategies (header `:32-44` says it "must be
re-checked whenever those files change") and that re-check did not happen in
Phase 3:

* no `ReArmTerminalStrategies` (D1),
* no `StopOnLossSide` / `TargetOnProfitSide` (D2),
* no `REJ_TARGET_REFERENCE_INVALID`,
* partial coverage of the D3 bounded waits.

It is still compiled (`build/phase4/baseline/compile_results.txt:3`), still
unit-tested (`Test_Replay.mqh`, RP-001…RP-010) and **still reachable**
(`SMC_ReplayRunner.mq5:69,352-403`). Anything produced through it is not
decision-grade. **Needed:** an explicit status statement (retire / freeze / port the
Phase 3 semantics).

### N4 — preset files reference an input that no longer exists · **MEDIUM (operational)**

`InpSessionTimeZone=SESSION_TZ_LONDON` in
`MQL5/Presets/SMC_AnalysisOnly.set:19`, `SMC_Demo_AllTypes.set:19`,
`SMC_Live_Armed.set:19`, `SMC_Type1_Conservative.set:19`.
The EA has no such input — Phase 1 P1-01 replaced it with two per-session inputs,
`MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5:50-51` (`InpLondonTimeZone`,
`InpNyTimeZone`).

**Impact:** loading any of these presets cannot set the session timezones; the
compiled defaults silently apply. The presets otherwise load, so nothing fails
loudly.

### N5 — `UNRESOLVED_PARAMETERS.md` references the removed `SessionTimeZone` · **LOW**

`Documentation/UNRESOLVED_PARAMETERS.md:36` — "Only used when
`SessionTimeZone = BROKER`". Same root cause as N4; the parameter is now
`LondonTimeZone`/`NyTimeZone` (`Config.mqh:88-89`), and
`BrokerServerGmtOffsetHours` is consumed at `SessionManager.mqh:140` only when one
of those is `SESSION_TZ_BROKER`.

### N6 — `VALIDATION_STATUS.md` presents superseded numbers as the single source of truth · **MEDIUM**

`Documentation/VALIDATION_STATUS.md:7-12` claims to be the "single source of truth
for numbers" and states 2,000 assertions / 47-52 include modules / 13 suites. The
current executed total is **2,204** (`build/phase4/baseline/unit_test_report.txt`,
`build/phase3/unit_test_report_phase3.txt`) and there are **58** include modules.
The document also contains no reference to Phases 2-3 at all.

### N7 — `TryReleaseScaling` has no production caller ⇒ the Type-2 scaling block is permanent · **HIGH (functional)**

* Block **set** in production: `Runtime.mqh:612-613`
  (`m_campRisk.BlockScaling(ctx.campaignId, release, "post-scale-in restriction")`),
  which also forces `state=CAMP_SCALING_BLOCKED` (`CampaignRisk.mqh:337-342`).
* Block **queried** in production: `Runtime.mqh:418-424` →
  `REJ_SCALING_BLOCKED "campaign scaling blocked until the release target is reached"`.
* Block **released** by `CCampaignRisk::TryReleaseScaling`
  (`CampaignRisk.mqh:352-373`) — which has **no caller outside tests**
  (`Test_Strategies.mqh:257,288`).

**Impact:** after a campaign's first scale-in, every later scale-in on that campaign
is refused for the rest of the campaign's life, because the release condition is
never evaluated. This is a live-path finding, independent of the replay analysis, and
it is **not** currently listed in Phase 1/2/3 open items.
`Documentation/RULES_TRACEABILITY.md:100` describes this mechanism as working.
**Needed:** a production call site for the release evaluation (in `ProcessSymbol` or
`OnTimer`, using the per-symbol high/low) — a wiring fix, not a rule change.

### N8 — "`AllowLiveTrading=0` in every tester config" is not accurate · **MEDIUM (safety-claim precision)**

| Config generator | `AllowLiveTrading` |
|---|---|
| `tools/win/run_mt5_tester.ps1:87` | `0` |
| `tools/win/run_mt5_script.ps1:52` | `0` |
| `tools/win/run_mt5_chart_ea.ps1:41` | `0` |
| `tools/mql_run_tester.sh:52-77` | **key absent** (no `[Experts]` section at all) |
| `tools/mql_run_script.sh:36` | **`1`** |

Claimed as universal in `Documentation/PHASE2_FINAL_REPORT.md:68,189` and
`Documentation/PHASE3_FINAL_REPORT.md:92`. The residual risk is low (the replay EA
cannot trade, and the live EA fails closed on `InpEnableTrading=false`), but the
statement must be scoped: "the PowerShell tester/chart runners set it to 0".

### N9 — two more inert inputs (`MinObSizePoints`, `SessionDstAware`) · **MEDIUM**

Not in the Phase 1 register (which only caught `FvgMaxAgeBars`, P1-21).

| Input | Assigned | Read | Effect |
|---|---|---|---|
| `InpMinObSizePoints` | `SMC_MultiSymbol_EA.mq5:71,152`; `Config.mqh:105,156` | **never** | "Minimum OB size in points (0 = no minimum)" is not enforced anywhere; a tiny OB can qualify |
| `InpSessionDstAware` | `SMC_MultiSymbol_EA.mq5:60,143`; `Config.mqh:94,152`; `ReplaySessionGate.mqh:302` | **never** | statutory DST is always applied for `LONDON`/`NEWYORK` (`SessionManager.mqh:106-143`); setting it `false` has no effect |

### N10 — `CStrategyStateMachine::Reset` bypasses the transition contract and the observer · **MEDIUM (auditability)**

`MQL5/Include/SMC/Core/StateMachine.mqh:144-153` writes `m_state=STRAT_IDLE` directly.
It does not call `Transition()` (`:107-132`), so: no `IsAllowed()` check, no
`m_transitionCount` increment, no `m_log.StateTransition`, **no
`m_observer.OnStrategyTransition`**. The re-arm rule
(`StrategyHelpers.mqh:248-266`) and the campaign-close reset
(`Runtime.mqh:770-771`) both use it.

Consequences: (a) `state_transitions` evidence for re-arm exists only because the
replay engine synthesises a `REARM` row (`ReplayEngineProduction.mqh:395-397`);
(b) any future observer/metric counting transitions will silently miss re-arms;
(c) the spec §8 requirement ("every state transition must be logged") is met for
`Transition()` only, not for `Reset()`.

### N11 — the pre-flight portfolio gate is called with zero planned risk · **LOW**

`Runtime.mqh:445-446`
(`m_portRisk.CanStartCampaign(m_campRisk.TotalOpenRisk(), 0.0, …)`) passes
`plannedRiskMoney = 0.0`, so `AllowAdditionalRisk` (`PortfolioRisk.mqh:91-109`)
compares current exposure only. The real exposure check happens later at
`RiskManager.mqh:178` with the computed `actualRisk`, so no risk is unguarded — but
the pre-flight function's contract (`PortfolioRisk.mqh:112-129`, parameter
`plannedRiskMoney`) is not honoured at its main call site.

### N12 — two age-limit parameters have two different "0" semantics · **LOW (latent)**

Full table in `PHASE4_REPOSITORY_AUDIT.md` §5.2. `SetupMaxAgeBars=0` means
"expire on the first bar" at `Type1Conservative.mqh:224,269,305` and "disabled" at
`Type1Conservative.mqh:244,330`, `Type2Scaling.mqh:175,231`,
`Type3LiquidityHunt.mqh:332`. `MaxBarsForRetest=0` means "expire at once" at
`Type1Conservative.mqh:377` and "disabled" at `Type2Scaling.mqh:293`.
Latent only because both defaults are non-zero.

### N13 — two documentation files disagree with the source on the Type-2 gate set · **LOW**

`Documentation/PHASE2_REPLAY_PARITY.md:158` states
`ctx.campaignState==CAMP_SCALING_BLOCKED` is "**unreachable in both**" engines, on the
grounds that `RT` never assigns `CAMP_SCALING_BLOCKED`. That is still true for
`ctx.campaignState` (Runtime assigns `CAMP_INITIAL_ENTRY/SCALING_ALLOWED/PROTECTED/
RECOVERY_REQUIRED/NONE` only: `:580,595,619,662,768,1109`), so `Type2Scaling.mqh:141-142`
is indeed dead-ish. **But** the *effective* gate is `CCampaignRisk::IsScalingBlocked`
(`Runtime.mqh:418`) and, per N7, once set it is never released. The parity document's
conclusion ("moot") should be revisited together with N7.

### N14 — Phase 4 source-of-truth drift (uncommitted changes during validation) · **HIGH (process)**

At audit time the working tree carried +260 lines across 4 files that change replay
behaviour (campaign lifecycle, Type-2 diagnostics, exporter columns). Any Phase 4
number produced from the working tree is **not comparable** to
`build/phase3/**`. The Phase 4 baseline harness
(`tools/win/phase4_baseline_reproduce.ps1`) compiles from the synced working tree
(`:33-41`), so its `compile_results.txt` describes the *uncommitted* code.

**Needed:** an explicit decision to (a) baseline the commit, then (b) label the
research layer as a separate evidence series.

### N15 — Phase 3 evidence does not carry per-rejection diagnostic columns · **MEDIUM (blocks D4)**

`build/phase3/rejections.tsv:1` — 7 columns. No OB identity/state/geometry, no
triggering bar. See D4 §1.3-1.4. This is the single largest evidence gap for the
Phase 4 quantitative work.

### N16 — no-op loop in the production engine · **LOW**

`ReplayEngineProduction.mqh:328`:
`for(int i=0; i<m_cfg.setupTf; i++) { }   // no-op, keeps the compiler quiet about unused fields`
Iterates an `ENUM_TIMEFRAMES` value (M15 = 15) doing nothing, on every M15 close.
The stated justification is not true (an empty loop silences no diagnostic).

### N17 — `&& false` dead conditional in the risk facade · **LOW**

`MQL5/Include/SMC/Risk/RiskManager.mqh:96`:
`if(!m_cfg.ValidateVolumeConfig() && false) { /* volume gate is Type3-only */ }`
Unconditionally false; dead code retained with a comment. Harmless, but it is the
only occurrence of a deliberately-false branch in the codebase and it sits on the
order path.

### N18 — residual direct campaign-state writes · **LOW**

`CampaignRisk.mqh:327` (`OnPositionClosed` → `state=CAMP_CLOSED`), `:342`
(`BlockScaling` → `CAMP_SCALING_BLOCKED`), `:365` (`TryReleaseScaling` →
`CAMP_SCALING_ALLOWED`) bypass `CCampaignStateMachine`, although `SetState`
(`:302-319`) exists and is the documented path. Phase 1 D-4 was closed only for
`SetState` callers.

### N19 — daily-loss gate evaluated twice per new campaign · **INFO**

`PortfolioRisk.mqh:126` (inside `CanStartCampaign`) and `Runtime.mqh:455-468`
(explicit block). Same implementation, two calls. No functional issue; the
"single authoritative source" claim is about implementation, not call count.

### N20 — `MaxSpreadPoints` is `double` but compared to an integer spread · **INFO**

`Config.mqh:80` (`double MaxSpreadPoints`), `OrderValidator.mqh:423`
(`SpreadOk(specs, m_cfg.MaxSpreadPoints, spreadPoints)` with `int spreadPoints`).
Implicit conversion; no correctness impact found.

---

## 8. Summary table

| ID | Severity | One-line | Status | Blocks |
|---|---|---|---|---|
| D4 | High | Type 2 loses the OB freshness race 19,080× — mechanism identified, cause not attributable | OPEN, evidence needed | Type-2 validation |
| D5 | High (design) | Replay models ≤1 campaign/symbol/run | OPEN (being reworked in worktree) | Multi-campaign statistics |
| D10 | Info | 34,354 re-arms = 1:1 with 34,354 terminal rejections | ACCEPTED | — |
| T2-ISL | Medium | 7,297 Type-2 stops on the wrong side (guard is correct; OB selection is the issue) | ACCEPTED + open sub-study | Type-2 validation |
| TIGHT | Medium | EURUSD structural stop 13 pts; outcome study is about raw structural stops | OPEN (quantify, don't widen) | Outcome interpretation |
| V1-V5 | High | in-sample only · no OOS · one broker · no real execution · no visual sign-off | OPEN | Any edge claim |
| N1 | High | `RP2-CADENCE` test cited but non-existent; `fullCadence=false` in all evidence | NEW, evidence needed | Replay fidelity claim |
| N3 | High | Legacy replay port diverged from production, still reachable | NEW | Evidence hygiene |
| N7 | High | `TryReleaseScaling` never called ⇒ scaling block permanent in live | NEW | Type-2 live reachability |
| N14 | High (process) | Uncommitted replay changes during validation | NEW | Comparability of Phase 4 |
| N2 | Medium | re-arm default documented `false`, implemented `true` | NEW | Documentation |
| N4 | Medium | presets reference removed `InpSessionTimeZone` | NEW | Preset correctness |
| N6 | Medium | `VALIDATION_STATUS.md` superseded numbers claim to be authoritative | NEW | Documentation |
| N8 | Medium | "`AllowLiveTrading=0` in every config" is false for the shell tooling | NEW | Safety claim precision |
| N9 | Medium | `MinObSizePoints`, `SessionDstAware` inert | NEW | Parameter honesty |
| N10 | Medium | `Reset()` bypasses transition contract + observer | NEW | Auditability |
| N15 | Medium | Rejection evidence lacks diagnostic columns | NEW | D4 |
| N5, N11, N12, N13, N16, N17, N18 | Low/Info | see above | NEW | — |
