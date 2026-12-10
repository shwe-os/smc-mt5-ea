# PHASE 1B — Strategy Implementation Audit

**Auditor role:** independent read-only strategy audit (Phase 1B).
**Subject:** SMC Multi-Symbol MT5 Expert Advisor — entry strategies Type 1 / Type 2 / Type 3,
their state machines, campaign risk hand-off and cross-cutting behaviour.
**Specification under audit:** the confirmed mechanical specification as already encoded in
`MQL5/Include/SMC/Core/Constants.mqh`, `Documentation/RULES_TRACEABILITY.md`,
`Documentation/UNRESOLVED_PARAMETERS.md`, plus the five authoritative 2025 user decisions
listed in §2 below.
**Evidence rule:** every verdict cites `file:line` from the frozen snapshot in §1 and/or a test ID.
No result is claimed from an exit code alone. No production file was modified by this audit.

---

## 1. Audited snapshot

The tree was **not a moving target by accident**: the lead was landing Phase 1B repairs while the
first read pass was in progress (pre-07:02 snapshot). The lead confirmed the strategy/config API
was **frozen for this compile run** at 07:02. All evidence below refers to that frozen snapshot
(mtimes shown as local +06:30). Hashes are MD5 of the repository copy.

| File | mtime (frozen) | MD5 |
|---|---|---|
| `MQL5/Include/SMC/Core/Constants.mqh` | 2026-12-10 01:52 | `296272a15c9765bf2ab5eec3d51af638` |
| `MQL5/Include/SMC/Core/Types.mqh` | 2026-12-10 07:02:03 | `014a5b8b979491a77e7091b716ace166` |
| `MQL5/Include/SMC/Core/Config.mqh` | 2026-12-10 07:02:14 | `49e9c4521c8de599d17a20d911596a31` |
| `MQL5/Include/SMC/Core/StateMachine.mqh` | 2026-12-10 01:57 | `298b4bacd8ce3a4791748c6364b2ebbb` |
| `MQL5/Include/SMC/Core/EnumText.mqh` | 2026-12-10 02:0x | `e1a9f0212666bda9df265248df87fd57` |
| `MQL5/Include/SMC/Strategies/Type1Conservative.mqh` | 2026-12-10 02:10 | `466f1a1b8c5b1126f99d6c131b70a8de` |
| `MQL5/Include/SMC/Strategies/Type2Scaling.mqh` | 2026-12-10 07:02:20 | `d0d631ef439e8f22f830ad90c5bdd639` |
| `MQL5/Include/SMC/Strategies/Type3LiquidityHunt.mqh` | 2026-12-10 07:02:34 | `a7fa02c1596399f222f28981b690eb3d` |
| `MQL5/Include/SMC/Strategies/StrategyHelpers.mqh` | 2026-12-10 02:11 | `66853d3f74676edbf39d284b8e7e21a5` |
| `MQL5/Include/SMC/Strategies/SymbolContext.mqh` | 2026-12-10 02:09 | `3ceba34395d408dd3d428cb524101057` |
| `MQL5/Include/SMC/Expert/Runtime.mqh` | 2026-12-10 07:02:46 | `14a8a27ec77f6572347c4a45beada2d9` |
| `MQL5/Include/SMC/Liquidity/LiquidityEngine.mqh` | 2026-12-10 07:02:03 | `ce20807870513a9d11e9f0e840e20178` |
| `MQL5/Include/SMC/Liquidity/LiquiditySweepDetector.mqh` | 2026-12-10 02:0x | `b973937e0c82e2f095415b8cbe70c3d7` |
| `MQL5/Include/SMC/Structure/InducementDetector.mqh` | 2026-12-10 02:01 | `130962373b9140af20afdc6c00f31448` |
| `MQL5/Include/SMC/Structure/SwingDetector.mqh` | 2026-12-10 01:59 | `b660918f970af52fc2f5d4aff316ae50` |
| `MQL5/Include/SMC/Zones/OrderBlockManager.mqh` | 2026-12-10 02:02 | `e3593a44531d82c5ea2e427da79f3441` |
| `MQL5/Include/SMC/Zones/POIManager.mqh` | 2026-12-10 02:0x | `0f877998605ac9cc5fd31ef2042cb5d5` |
| `MQL5/Include/SMC/Risk/CampaignRisk.mqh` | 2026-12-10 02:26 | `1bc1ecd6f96e7b215c7f89ddc95f2283` |
| `MQL5/Include/SMC/Market/SessionManager.mqh` | 2026-12-10 06:59:42 | `d77a5de7690f59ed35be88a91295708b` |
| `MQL5/Include/SMC/Execution/RecoveryManager.mqh` | 2026-12-10 02:0x | `46e962ca48214f887d3c351f4ee3da35` |
| `MQL5/Include/SMC/Market/MarketData.mqh` | 2026-12-10 02:0x | `6721461d5b9ac3d91302f62609ea7bba` |
| `MQL5/Tests/Unit/Test_Strategies.mqh` (existing 156-assertion suite) | 2026-12-10 02:24 | `3e5f4f365ce9f008e784578ab1203131` |
| `MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5` | 2026-12-10 07:02 | `9ea1d61a448db6182f7eb9f8fd4caefd` |

**Fix-window note.** Between ~06:58 and 07:02 the lead performed deliberate Phase 1B repairs
(§2.3 evidence split; per-session timezones). Findings that were true of the pre-fix snapshot and
are repaired in the frozen snapshot are marked **[REPAIRED]** and cite both the historical evidence
and the current repair lines. The repair was performed by the lead, **not** by this audit.

**Deliverables / writes (scope compliance).** This audit wrote exactly two files and nothing else:

- `Documentation/PHASE1_STRATEGY_AUDIT.md` (this document)
- `MQL5/Tests/Unit/Test_StrategyGaps.mqh` (new gap suite, exposes only
  `void RunStrategyGapTests(CSMCTestRunner &t);`)

No `MQL5/Include/**` or `MQL5/Experts/**` file was modified. The gap suite was **not** added to
`SMC_UnitTestRunner.mq5` (per instruction — the lead registers it).

---

## 2. Authoritative user decisions audited against

| # | Decision (2025 final) | Audit anchor |
|---|---|---|
| D1 | **Type 3 stays DISABLED** until its volume configuration is validated; it must reject with `VOLUME_CONFIGURATION_INVALID`; no invented threshold. | §4.C, rows T3-4/5/6 |
| D2 | **Type 1 previous low/high** = the most recent **confirmed M1 swing** low (BUY) / high (SELL) **strictly before the setup bar**, 2-left/2-right pivot; previous-day/session extremes must not substitute. | §4.A, rows T1-4/6 |
| D3 | **Inducement tolerance 2.0 points is EXPERIMENTAL.** An equal-high/equal-low cluster alone must **not** be sufficient evidence for a live Type 2/3 trade. Confirmed swing-based inducement is the independent logic; if only experimental evidence exists the setup must be **rejected**, not silently treated as confirmed. | §3 finding F1, §4.B rows T2-3/4, §4.C row T3-10 |
| D4 | Sessions: London 08:00–16:30 Europe/London, New York 08:30–17:00 America/New_York, DST-correct; existing positions managed outside sessions. | §4.D rows X-9/10 |
| D5 | **Live execution stays FALSE.** | §4.D row X-8 |

---

## 3. Findings register (defects and the §2.3 violation)

| # | Finding | Evidence (frozen snapshot) | Severity | Status |
|---|---|---|---|---|
| **F1** | **§2.3 VIOLATION (confirmed, pre-fix snapshot).** The pre-07:02 snapshot had a single `CType2Scaling::IsEngineeredKind()` predicate that returned `true` for `LIQ_EQUAL_LOWS`, `LIQ_EQUAL_HIGHS`, `LIQ_INDUCEMENT_HIGH` **and** `LIQ_INDUCEMENT_LOW` with equal weight; `FindRecentEngineeredSweep()` then accepted any swept one. The identical predicate existed in `CType3LiquidityHunt`. Consequence: a swept equal-high/low cluster **alone** gated a live Type 2/3 setup — directly contrary to D3. Reproduced by reading the then-current `Type2Scaling.mqh`/`Type3LiquidityHunt.mqh`; corroborated by the lead, who confirmed the pre-fix code. | **Pre-fix (no longer on disk):** `Type2Scaling.mqh` `IsEngineeredKind()` (`return (k==LIQ_EQUAL_LOWS || k==LIQ_EQUAL_HIGHS || k==LIQ_INDUCEMENT_HIGH || k==LIQ_INDUCEMENT_LOW);`) used by `FindRecentEngineeredSweep()`; mirrored in `Type3LiquidityHunt.mqh`.<br>**Frozen repair:** `Types.mqh:149-161` (new `ENUM_LIQUIDITY_EVIDENCE` + `SLiquidityLevel.evidence`), `Types.mqh:358` (`REJ_EXPERIMENTAL_EVIDENCE_ONLY`), `LiquidityEngine.mqh:211-220` (evidence derived from kind), `Type2Scaling.mqh:51-63,82-117,168-177` (two-pass selection + explicit refusal), `Type3LiquidityHunt.mqh:51-66,206-241` (same), `Config.mqh:110,158,260-262` (`AllowExperimentalEqualityLiquidity=false` default + warning), `Runtime.mqh:169-179` (equal-high/low detector runs only on opt-in), `EnumText.mqh:207,212-221`. | **Critical** | **[REPAIRED]** by lead 2026-12-10 07:02 (+06:30). Covered by `T2-EXPERIMENTAL-001` (pins the split so a silent revert fails). |
| **F2** | **Type 1 sweep evidence can predate the swing it is supposed to confirm.** `LastSwingLowBefore/HighBefore` returns `prevIdx`, but the strategy discards the index and scans the last 120 M1 bars for the **first chronological** sweep of that level. A bar that traded through the level *before the pivot bar was even formed/confirmed* can therefore be accepted as the "previous swing sweep". No look-ahead occurs (all bars closed), but the evidence is temporally invalid. | `Type1Conservative.mqh:234-246`: `prevIdx` computed but unused; `fromIdx=MathMax(0,n1-m_m1ScanBars)` (line 245); `CLiquiditySweepDetector::ScanForSweep(...,fromIdx,n1-1,...)` (line 246) returns the **first** matching bar (`LiquiditySweepDetector.mqh:172-180`); the pivot's confirmation index (`prevIdx`) and `PIVOT_RIGHT_BARS` are never used as a lower bound. | High | Open — lead to fix. |
| **F3** | **Type 1 "resulting M1 OB" is labelled validated without validation.** After `FindPrecedingOrderBlock` (last opposite-direction candle), the code force-sets `displacementConfirmed`, `bosConfirmed`, `liquidityHunted`, `htfBiasValid` to `true` instead of deriving them. The OB is not passed through `COrderBlockDetector::Validate` (unlike the M15 setup OB). Entry is still gated by freshness + retest, so it is a traceability defect, not an immediate mis-trade. | `Type1Conservative.mqh:305-316` (notably 308-311); contrast the M15 path that does call `COrderBlockDetector::Validate` at `Type1Conservative.mqh:106`. | Medium | Open — lead to fix. |
| **F4** | **Arbitrary state transition bypass is public.** `CStrategyStateMachine::ForceState()` sets any stage with no legality check, and the runtime uses it to jump `IDLE → RISK_VALIDATION` before executing. This contradicts "Do not allow arbitrary transitions" (§8) even though the call site is a defensive fallback. | `StateMachine.mqh:81`; call site `Runtime.mqh:418` (`if(sm.State()==STRAT_IDLE) sm.ForceState(STRAT_RISK_VALIDATION);`). | Low | Open — design decision needed (make restoration explicit/guarded). Covered/documented by `RESTART-SETUP-001`. |
| **F5** | **Type 2 M1 OB is not a validated OB.** The scale-in path takes the last opposite-direction M1 candle within 8 bars and never checks displacement/BOS/FVG/HTF-bias qualification; `displacementConfirmed`, `bosConfirmed`, `fvgConfirmed` remain `false` (the strategy only sets `liquidityHunted`/`htfBiasValid`). Retest + freshness are the only structural gates. | `Type2Scaling.mqh:206-220` (esp. 211 and 214-215); helper `StrategyHelpers.mqh:89-123` returns a bare candle. | Medium | Open — confirm intended Type 2 OB rules with the user. |
| **F6** | **Type 2 and Type 3 setups never expire.** Type 1 enforces `SetupMaxAgeBars` at three stages and `MaxBarsForRetest` at the OB-retest stage; Type 2/Type 3 contain **no** reference to `SetupMaxAgeBars`, `MaxBarsForRetest` or any `barsSince` counter. A stale `LIQUIDITY_CONFIRMED`/`WAITING_FOR_RETEST` setup can wait indefinitely. | Grep of `Type2Scaling.mqh` / `Type3LiquidityHunt.mqh` for `SetupMaxAgeBars|MaxBarsForRetest|barsSince` → no hits. Type 1 counters: `Type1Conservative.mqh:224,251,286,347-349`. | Medium | Open — lead to fix. |
| **F7** | **Restart persistence of campaigns/scaling state is not wired.** `CCampaignRisk::RestoreCampaign()` exists and is unit-tested but has **zero production callers**; `Runtime::RecoverState()` loads campaign records into the recovery journal only, then never reinstates them into `CCampaignRisk` nor re-binds `ctx.campaignId`. After a restart with a broker-matching open position, `ctx.campaignId==0`, so: Type 2 scaling is unavailable, and `startsCampaign=(ctx.campaignId==0)` allows Type 1 to open a **second** campaign on the same symbol while the first position is still open. The "Bind recovered campaigns to symbols" comment block contains no binding. | `CampaignRisk.mqh:371` (definition only; callers = tests only). `Runtime.mqh:742-744` (load only), `Runtime.mqh:756-777` (no campaign restore/rebind; only checks `ctx.campaignId==0` and sets `ctx.campaignState=CAMP_RECOVERY_REQUIRED`), `Runtime.mqh:361` (`startsCampaign=(ctx.campaignId==0)`), `Runtime.mqh:469` (the only write of `ctx.campaignId`, after a fill), `Runtime.mqh:795-808` (`SaveAll` persists). | **High** | Open — lead to fix (wire restore/rebind and block new campaigns on symbols with unbound recovered positions). |
| **F8** | **Fail-closed on unknown recovery state is only partial.** The risk-engine query is fail-closed (`IsScalingBlocked(unknown id) == true`), but `CType2Scaling::Evaluate` only tests `CAMP_SCALING_BLOCKED`; it does not reject `CAMP_RECOVERY_REQUIRED` or any unknown campaign state. The runtime's recovery gate uses the recovery journal flag, **not** `ctx.campaignState`, so a symbol whose context was flagged `CAMP_RECOVERY_REQUIRED` by `EncodeRecoveryEntry()` (which does not call `MarkRecovery`) could still be scaled. | `CampaignRisk.mqh:354-359` (fail-closed PASS); `Type2Scaling.mqh:141` (only `CAMP_SCALING_BLOCKED` checked); `Runtime.mqh:373` (gate on `m_recovery.IsRecoveryRequired`); `Runtime.mqh:542-552` (`EncodeRecoveryEntry` sets `ctx.campaignState=CAMP_RECOVERY_REQUIRED` without marking recovery). | Medium | Open — lead to fix (strategy must reject `CAMP_RECOVERY_REQUIRED` and any state it does not positively know). |
| **F9** | **Type 2 scale-in side is not tied to the campaign side.** The side is taken from the swept level direction; nothing compares it with the existing campaign's side (no such check in the strategy, the runtime execution gate, or `CCampaignRisk::AddPositionRisk`). A BUY campaign can therefore receive a SELL scale-in under the same campaign budget. | `Type2Scaling.mqh:181-189`; execution gate `Runtime.mqh:361-388`/`453-469` (no campaign-side comparison); `CampaignRisk.mqh:235-265` (no side parameter). | **High** | Open — lead to fix. |
| **F10** | **Scale-in/reconnect duplicate guard is not wired.** `ClaimScaleInMarker()`/`HasScaleInMarker()`/`SaveScaleInMarker()` exist and are unit-tested, but have **no production caller**; the only restart duplicate protection actually live is `CSMCSignalDeduper`. | `RecoveryManager.mqh:821,846,859` (definitions); grep over `MQL5/Include/SMC/Expert` + `MQL5/Experts` → no callers. Deduper live at `Runtime.mqh:350-355,482`. | Medium | Open — lead to wire or remove. |
| **F11** | **Mid-sequence setup state is not persisted at all.** `SSetupState` (stage, sweepIdx, breakIdx, POI/OB/liquidity ids, barsSince, startTime) is not serialised; the recovery journal records only campaign records, OB mitigation records and scale-in markers. On restart `CSymbolContext::Init()/ResetSetup()` returns every strategy to `IDLE` with `stage=0`, so a setup that was at `WAITING_FOR_RETEST` simply restarts from scratch (it cannot skip a stage, but the progress is lost). | `SymbolContext.mqh:51-68` (`SSetupState`), `SymbolContext.mqh:154-166` (`Init` → `ResetSetup`), `SymbolContext.mqh:169-191`; `RecoveryManager.mqh:5-11` (persisted record types only C/O/S). | Medium | GAP / design decision — persisted in `RESTART-SETUP-001` as "cold restart = IDLE, cannot jump". |
| **F12** | **OB-mitigation persistence is loaded but never applied.** `SaveObMitigation` has no caller and `GetObMitigation`/`IsObMitigated`/`GetObMitigationAt` are never consumed by the runtime; `LoadObMitigations()` runs but the loaded records never seed `m15Blocks`/`m1Blocks`. Therefore a mitigated OB store is rebuilt empty after restart. The unit suite `STR-018` proves the manager can restore a mitigated record when *handed* one, but production never hands it one. | `RecoveryManager.mqh:774` (save), `:798` (load), `:810` (get); `Runtime.mqh:743` (load only); no apply step anywhere (`grep` for the getters yields definitions only). | **High** (for the §1.4 "mitigation survives restart" claim) | Open — lead to wire. |

**F1 conclusion required by the brief:** the §2.3 violation was **confirmed by reading the code**
at the pre-fix snapshot. It is **repaired in the frozen snapshot** and the repair is verified by
reading the new evidence-classification code and by `T2-EXPERIMENTAL-001`, which fails if the
split is silently reverted.

---

## 4. Audit tables (MECE — one row per requirement)

Legend: **PASS** = implemented and evidenced; **PARTIAL** = implemented with a stated caveat/
defect; **FAIL** = contradicts the requirement; **GAP** = requirement not implemented.
`Source` cites the user decision / spec section; `Implementation evidence` cites the frozen
snapshot; `Covering test ID` cites existing executed tests (from `Test_Strategies.mqh`) or the new
gap tests (not yet executed — compile-verified only, see §7).

### 4.A Type 1 — Conservative entry

| Requirement | Source | Implementation evidence (file:line) | Verdict | Covering test ID | Notes |
|---|---|---|---|---|---|
| T1-1 A valid **M15 order block in the HTF bias direction** is located before anything else | Spec §2 Type 1 step 1; D2 | Bias read from H4 external structure: `Type1Conservative.mqh:158-170`; M15 setup scan: `:48-129` (`ClosedBars(TF_SETUP)` `:54`; opposite-direction candle `:70-73`; BOS `:77`; FVG `:82`; liquidity `:87`; qualification `COrderBlockDetector::Validate(...,true,true,true,true,bias,side,...)` `:106`; registration `:114`) | PASS | `T1-SEQ-001/002/003`, `T1-NOSWEEP-001/002` (state/sequence) + `T1-MITIGATED-001` (OB store) | Only a fully evidenced M15 OB (opposite candle + BOS close + FVG + prior liquidity sweep + HTF bias) is registered. HTF external mapping: `Runtime.mqh:262-266`. |
| T1-2 Price **tests and reacts** from the OB before execution analysis | Spec §2 Type 1 step 2 | `Type1Conservative.mqh:203-227` (`WAITING_FOR_PRICE`, scans the last 5 closed M15 bars, `TestedAndReacted` `:218`); predicate `POIManager.mqh:280-297` (range enters zone AND close back outside in trade direction) | PASS | `T1-SEQ-001` (stage ordering) | Reaction = close beyond the POI envelope (OB∪FVG, `POIManager.mqh:137-191`), not a wick poke. Timeout: `SetupMaxAgeBars` `:224-225`. |
| T1-3 Strategy **switches to M1 execution analysis** after the POI reaction | Spec §2 Type 1 step 3; `Constants.mqh:102` | `Type1Conservative.mqh:229-232` (`ClosedBars(TF_EXEC, m1)`, requires ≥30 closed M1 bars); M1 used for sweep `:237-239`, breakout `:276-283`, OB `:305`, retest `:331-352` | PASS | `T1-SEQ-001` | The M15 stage does not skip ahead; every later step reads TF_EXEC. |
| T1-4 BUY uses the most recent **confirmed M1 swing low**, SELL the confirmed **M1 swing high**, strictly before the setup bar (2/2 pivot) | **D2**; `Constants.mqh:22-26` | `Type1Conservative.mqh:234-239`; helpers `StrategyHelpers.mqh:32-68` (only `PIVOT_LOW/HIGH` from `CSwingDetector::Detect(...,false)`); confirmation `SwingDetector.mqh:133-135` (`confirmed = availRight>=right`; unconfirmed never emitted) | PASS | `T1-M1SWING-001/002/003`, `T1-SEQ-002`, `T1-NOSWEEP-002` | Exact selected price/index and the confirmation boundary are asserted by the new tests; `DIR-001/002` cover the sweep predicates. |
| T1-5 The mandatory sweep is evaluated **after** the reference pivot became valid | D2 (implied ordering) | **F2:** `Type1Conservative.mqh:234-246` — `prevIdx` unused, scan starts at `n1-120` and accepts the first chronological sweep (`LiquiditySweepDetector.mqh:172-180`) | PARTIAL | `T1-DIR-001` (direction only), `T1-BREAK-001` (breakout) | Direction/predicate are correct; the **time window** is not bounded by the pivot's confirmation index. Genuine defect F2. |
| T1-6 A previous **day/session extreme cannot substitute** for the confirmed M1 swing | **D2** | Helper takes only `(rates[], total, beforeIdx)` and reads `CSwingDetector` pivots only (`StrategyHelpers.mqh:33-68`); no `ctx`/`analysis` parameter; day/session extremes live in `ctx.analysis.dayHigh/dayLow` (`Runtime.mqh:275-278`) and are never passed to the helper; a 2/2 pivot needs two closed right bars (`SwingDetector.mqh:56-57,66-79,133-135`) | PASS | `T1-M1SWING-004` | Test proves the global low `1.1000` cannot be returned by the helper at any `beforeIdx`, while a window-extreme scan does return it; the helper always returns the confirmed pivot price. |
| T1-7 The **first valid breakout** is close-based (not wick-based) | Spec §2 Type 1 step 5; `Constants.mqh:28-37` | `Type1Conservative.mqh:267-297`; `StrategyHelpers.mqh:70-85` uses `r[i].close` only (`SIDE_BUY: close>level`; `SIDE_SELL: close<level`) | PASS | `T1-BREAK-001` | Breakout reference = most recent opposite M1 swing before the current bar (`:276-277`); scan starts at the sweep bar (`:282`). |
| T1-8 The **resulting M1 OB** is identified | Spec §2 Type 1 step 6 | `Type1Conservative.mqh:299-325`; `FindPrecedingOrderBlock` = last opposite-direction candle within 6 bars before the breakout (`StrategyHelpers.mqh:87-123`) | PARTIAL | `T1-MITIGATED-001`, `RESTART-SETUP-001` | Structure is identified, but qualification flags are **forced true** (`:308-311`) rather than derived — F3. |
| T1-9 **M1 OB retest** is required before the signal can be ready | Spec §2 Type 1 step 7 | `Type1Conservative.mqh:327-353`: freshness gate (mitigated OB refused `:338-345`), `MaxBarsForRetest` expiry `:347-349`, retest predicate `StrategyHelpers.mqh:188-202` (wick enters zone **and** close back outside in direction) | PASS | `T1-MITIGATED-001` | The retest is checked on the newest closed bar (`:352`), after freshness; a mitigated OB is rejected with `REJ_OB_ALREADY_MITIGATED` and the state machine rejects. |
| T1-10 **Risk validation hand-off** (signal only becomes ready after the full sequence) | Spec §2 Type 1 step 8; spec §4 | `Type1Conservative.mqh:355-376` (all evidence fields set, `out.ready=true`, `sm.Transition(STRAT_RISK_VALIDATION,...)` `:373`); runtime gate `Runtime.mqh:378-419`; validator `OrderValidator` | PASS | `T1-SEQ-001`, `SIG-002`, `EXE-*` (existing) | `READY_TO_EXECUTE` is unreachable from `WAITING_FOR_RETEST` without passing `RISK_VALIDATION` (`StateMachine.mqh:53-56`); `SIG-002` proves it. |
| T1-11 **Execution eligibility** gates run in order after the strategy signal | Spec §2 step 9; spec §12 | `Runtime.mqh:331-419`: session `:340`, duplicate `:350-355`, campaign `:361-366`, recovery `:373-376`, risk plan `:382-390`, broker/session/spread/margin validator `:401-409`, then state machine `:412-419` | PASS | `T2-GATE-001`, `EXE-009/012`, `SIG-002` (existing) | Strategy is side-effect free; execution gate is outside the strategy. |
| T1-12 Every required **state transition** exists, is ordered and is logged | Spec §8 | `StateMachine.mqh:33-70` (transition table), `:85-107` (`Transition` refuses illegal/redundant, logs via `StateTransition`); Type 1 calls at `Type1Conservative.mqh:166,189,199,260,293,321,373` | PASS | `T1-SEQ-001/002/003`, `T1-NOSWEEP-002` | Table verified row-by-row in §8 appendix. |
| T1-13 The mandatory **sweep cannot be skipped** | **D2**; spec §2 | `StateMachine.mqh:47-50`: `WAITING_FOR_PRICE`→ only `LIQUIDITY_CONFIRMED`/IDLE/REJECTED/EXPIRED; `ENTRY_CONFIRMATION` only reachable from `LIQUIDITY_CONFIRMED`; strategy only calls `Transition(STRAT_LIQUIDITY_CONFIRMED)` after a scan hit (`Type1Conservative.mqh:246-262`) | PASS | `T1-SEQ-002`, `T1-NOSWEEP-002` | No legal path from `WAITING_FOR_PRICE` to `ENTRY_CONFIRMATION`; FAIL/PASS asserted by existing tests. |
| T1-14 No **arbitrary transition** bypass | Spec §8 | `StateMachine.mqh:81` public `ForceState()`; used at `Runtime.mqh:418` (`IDLE → RISK_VALIDATION`) | PARTIAL | `RESTART-SETUP-001` | Table governs normal flow; the forced setter is an unguarded escape hatch — F4. |

### 4.B Type 2 — Scaling-only entry

| Requirement | Source | Implementation evidence (file:line) | Verdict | Covering test ID | Notes |
|---|---|---|---|---|---|
| T2-1 **Scaling only** — never opens the first position | Spec §2 Type 2 | `Type2Scaling.mqh:136-138` (`ctx.campaignId==0` → `REJ_SCALING_BLOCKED`); runtime only evaluates Type 2 when a campaign exists (`Runtime.mqh:322`) | PASS | `T2-GATE-001` | Hard gate before any market-data access. |
| T2-2 **Existing-campaign requirement** and campaign-state gate | Spec §2 Type 2; §8 | `Type2Scaling.mqh:136-142`; runtime campaign id/state set on fill `Runtime.mqh:469,485-510` | PASS | `T2-GATE-001`, `CAMP-SEQ-001/002`, `BLOCK-001..005` | Explicit `CAMP_SCALING_BLOCKED` gate. |
| T2-3 Sweep evidence comes from the **close-confirmed liquidity engine** (not a raw wick) | Spec §1.3 | `Type2Scaling.mqh:70-76,82-117` (state `LIQ_STATE_SWEPT` + sweep flags + 24h/ObExpiry horizon); engine only reaches SWEPT through `CLiquiditySweepDetector` (`LiquidityEngine.mqh:269-293`); predicates `LiquiditySweepDetector.mqh:56-135` (strict inequalities, close-back required) | PASS | `DIR-001/002`, `T1-NOSWEEP-001` | Equality/wick-only cannot set SWEPT (`LiquiditySweepDetector.mqh:78-87,119-128`). |
| T2-4 **Confirmed swing inducement** is the independent evidence; experimental equality is refused unless explicitly opted in | **D3** | `Type2Scaling.mqh:51-63` (evidence split), `:82-117` (two-pass: confirmed first, experimental only when `ExperimentalAllowed()`), `:168-177` (explicit `REJ_EXPERIMENTAL_EVIDENCE_ONLY`); `Config.mqh:110,158` (`AllowExperimentalEqualityLiquidity=false` default); `LiquidityEngine.mqh:211-220` (evidence derived from kind); `Types.mqh:149-161,358`; `Runtime.mqh:169-179` (heuristic detector only when opted in) | PASS | `T2-EXPERIMENTAL-001` | Current snapshot satisfies D3. The pre-fix violation is F1 **[REPAIRED]**. The new test pins the split (default refuse; inducement accepted; opt-in documented) so a silent revert fails. |
| T2-5 **M1 OB** is identified for the scale-in | Spec §2 Type 2 step 4 | `Type2Scaling.mqh:206-223`; helper `StrategyHelpers.mqh:87-123` | PARTIAL | `T1-MITIGATED-001` (freshness machinery) | Bare last-opposite candle; no BOS/FVG/displacement/HTF validation; flags not derived — F5. Confirm intended Type 2 OB qualification with the user. |
| T2-6 **Retest behaviour as currently implemented** (stated precisely) | Spec §2 Type 2; UNRESOLVED §2.9 | `Type2Scaling.mqh:228-262`: (a) OB must be in `OB_FRESH` state (`:238-245`, else `sm.Reject(REJ_OB_ALREADY_MITIGATED)`), (b) **one** closed-bar retest test on `n1-1` (`:246`): the bar's range must enter the full-range OB zone **and** its close must be outside the zone in trade direction (`StrategyHelpers.mqh:188-202`), (c) no retest-expiry counter and no `SetupMaxAgeBars` anywhere in Type 2 — the setup can wait indefinitely | PARTIAL | `T1-MITIGATED-001`, `RESTART-SETUP-001` | Retest semantics match Type 1's predicate, but there is no expiry and no timeout log — F6. |
| T2-7 **Campaign risk budget** is applied and never exceeded | Spec §4; D5 | `CampaignRisk.mqh:132-136` (1% of current equity), `:184-211` (campaign create, max campaigns), `:215-265` (`CanAddRisk`/`AddPositionRisk`, hard ceiling), runtime `Runtime.mqh:382-390,453-475` | PASS | `RISK-001..005`, `BLOCK-*` (existing), `CAMP-SEQ-001` | Type 2 scale-ins add to the **same** campaign budget (`AddPositionRisk`), not a new 1%. |
| T2-8 **Scaling-block state** is explicit campaign state, not a local flag | Spec §2 Type 2 | `CampaignRisk.mqh:312-328` (`BlockScaling` sets `scalingBlocked`, `scalingReleasePrice`, `state=CAMP_SCALING_BLOCKED` atomically + journal), `:331-352` (`TryReleaseScaling`), `:354-359` (`IsScalingBlocked`, unknown ⇒ true) | PASS | `BLOCK-001..005` | Block is set after a scale-in fill (`Runtime.mqh:485-501`). |
| T2-9 **Release target** is the relevant M1 swing/pullback level | Spec §2 Type 2 | `CampaignRisk.mqh:331-352` (BUY released when `highPrice>=target`, SELL when `lowPrice<=target`); target selected from M1 swing in `Runtime.mqh:487-501` (`LastSwingHighBefore` BUY / `LastSwingLowBefore` SELL) | PASS | `BLOCK-002/003/004` | Target selection is an engineering parameter (UNRESOLVED §2.6); the mechanism is correct. |
| T2-10 Scaling restriction **survives restart** | Spec §9; DoD #12 | Persist side: `RecoveryManager.mqh:600-615` (`SaveCampaign`) + `Runtime.mqh:795-808` (`SaveAll`); primitive: `CampaignRisk.mqh:371-387` (`RestoreCampaign`); **but** `RestoreCampaign` has no production caller and `Runtime::RecoverState()` never recreates campaigns or re-binds `ctx.campaignId` (`Runtime.mqh:737-777`) | FAIL | `BLOCK-004` (unit-level primitive only) | F7. After restart the scaling block cannot be enforced because the campaign does not exist in the live risk engine and `ctx.campaignId` is 0 (scaling disabled; new Type 1 campaign possible beside an open position). |
| T2-11 Fail closed on an **unknown recovery state** | Spec §9 | `CampaignRisk.mqh:354-359` (unknown campaign ⇒ `IsScalingBlocked=true`); strategy only checks `CAMP_SCALING_BLOCKED` (`Type2Scaling.mqh:141`); runtime gate uses the recovery journal, not `ctx.campaignState` (`Runtime.mqh:373`); `EncodeRecoveryEntry` sets `ctx.campaignState=CAMP_RECOVERY_REQUIRED` without marking recovery (`Runtime.mqh:552`) | PARTIAL | `BLOCK-005` (risk-engine fail-closed) | F8: risk-engine layer passes; strategy layer is not fail-closed for `CAMP_RECOVERY_REQUIRED`/unknown states. |
| T2-12 Scale-in **side matches the campaign side** | Spec §2 Type 2 (campaign coherence); spec §9 | `Type2Scaling.mqh:180-188` takes side from the swept level; no campaign-side comparison in strategy, `Runtime.mqh:361-388,453-469`, or `CampaignRisk.mqh:235-265` | FAIL | — (not covered; lead to fix + add test) | F9. A BUY campaign can receive a SELL scale-in. |

### 4.C Type 3 — Liquidity-hunt entry

| Requirement | Source | Implementation evidence (file:line) | Verdict | Covering test ID | Notes |
|---|---|---|---|---|---|
| T3-1 **Hunt detection** (inducement/engineered liquidity swept) | Spec §2 Type 3 | `Type3LiquidityHunt.mqh:196-241`: two-pass selection — pass 1 confirmed swing inducement (`:206-216`), pass 2 experimental equality only with opt-in (`:217-231`), explicit refusal otherwise (`:232-237`); horizon from the M1 scan window (`:202-204`) | PASS | `T2-EXPERIMENTAL-001` (shared evidence engine), `T3-DISABLED-001` (gate precedence) | Same evidence-class split as Type 2 (D3). Equal-only evidence is not sufficient. |
| T3-2 **Close confirmation** beyond/through the hunted level | Spec §1.3; Type 3 step 3 | `Type3LiquidityHunt.mqh:246-253` (`sweepClose` beyond level in setup direction); sweep engine guarantees close-back (`LiquiditySweepDetector.mqh:56-135`) | PASS | `DIR-001/002`, `T1-NOSWEEP-001` | A wick-only hunt cannot reach `SWEPT` in the engine. |
| T3-3 **Tick-volume proxy** evaluated before any trade logic | Spec §1.6; `Constants.mqh:79-88` | `Type3LiquidityHunt.mqh:80-146` (`ComputeVolumeStats`, SMA/EMA/median, `tick_volume` only), gate `:180-189` (`ratio < RelativeVolumeThreshold` → `REJ_VOLUME_BELOW_THRESHOLD`) | PASS | `T3-VOLUME-001` (arithmetic replica — private member) | No exchange-volume claim anywhere; comments/log text say "proxy". Private static cannot be called from tests — see honesty note in §7. |
| T3-4 Volume configuration is **explicit**, no invented default | **D1**; `Config.mqh:153-155` | `Config.mqh:154-155` (lookbacks/threshold/samples default 0), `:274-281` (`ValidateVolumeConfig`), `:283-292` (`VolumeInvalidReason`); `Type3LiquidityHunt.mqh:160-163` re-checks before data; EA inputs default 0 (`SMC_MultiSymbol_EA.mq5:64,65,67`) | PASS | `VOL-001..004`, `T3-DISABLED-001`, `T3-SAMPLES-001` | Threshold is a configured number; no hidden "reasonable" default. |
| T3-5 **Zero/invalid configuration refuses** with `VOLUME_CONFIGURATION_INVALID` | **D1**; spec §1.6 | `Config.mqh:256-258` (`Type3Enabled = EnableType3 && baseOk && exitCfgOk && volumeOk`), `:264-265` warning; `Type3LiquidityHunt.mqh:158-163` → `Fail(ctx,out,REJ_VOLUME_CONFIGURATION_INVALID,why)`; reason text `EnumText.mqh` + `Types.mqh:338` | PASS | `VOL-001`, `T3-DISABLED-001`, `T3-SAMPLES-001` | The volume gate is the **first** market-independent check after `m_enabled`; confirmed evidence cannot bypass it (asserted in `T3-DISABLED-001`). |
| T3-6 Type 3 **stays disabled** until its volume config is validated | **D1** | `Config.mqh:258`; runtime `Runtime.mqh:721` (`m_type3.SetEnabled(cfg.Type3Enabled && m_tradingEnabled)`); EA default `InpEnableTrading=false` (`:29`) and volume inputs 0 (`:64-67`); EA prints analysis-only mode `:202` | PASS | `VOL-001`, `T3-DISABLED-001` | Both layers (enable flag + Evaluate re-check) refuse. |
| T3-7 **Wick-range entry zone** = qualifying wick range | Spec §2 Type 3 step 5; UNRESOLVED §2.7 | `Type3LiquidityHunt.mqh:292-313` (zone = swept wick extreme ↔ level; normalized at `:295-302`), entry requires the last close inside the zone (`:311-313`) | PASS | — (compile-only path; zone arithmetic asserted indirectly) | Engineering reading of an under-specified rule; no look-ahead (closed bars only). |
| T3-8 **Swing target** = relevant opposite swing | Spec §2 Type 3 step 6; UNRESOLVED §2.8 | `Type3LiquidityHunt.mqh:285-293` (`LastSwingHighBefore` for BUY, `LastSwingLowBefore` for SELL; `REJ_NO_VALID_POI` wait if none) | PASS | `T1-M1SWING-001/002` (helper arithmetic) | Uses the same confirmed-pivot helper as Type 1. |
| T3-9 **Trailing only when its configuration is valid** | Spec §2 Type 3 step 7 | `Type3LiquidityHunt.mqh:329` (`trailingOk = cfg && TrailingTriggerR>0 && TrailingDistancePoints>0`) reported in the signal note; `Config.mqh:244-245` rejects trigger-without-distance; defaults off `Config.mqh:162`; EA defaults 0 (`:87-88`) | PASS | `T3-TRAIL-001` | Config validation enforces only one direction (trigger⇒distance); the runtime predicate requires both. Test replicates the inline predicate (private). |
| T3-10 Experimental equality evidence cannot gate Type 3 unless opted in, and is never silently "confirmed" | **D3** | `Type3LiquidityHunt.mqh:51-66,219-241`; evidence from kind `LiquidityEngine.mqh:211-220`; config warning `Config.mqh:260-262` | PASS | `T2-EXPERIMENTAL-001` (shared evidence engine), `T3-DISABLED-001` | Repair of F1 covers Type 3 identically. |

### 4.D Cross-cutting

| Requirement | Source | Implementation evidence (file:line) | Verdict | Covering test ID | Notes |
|---|---|---|---|---|---|
| X-1 **Duplicate-signal protection** across bars/restarts | Spec §9; DoD #7 | `CSMCSignalDeduper::MakeKey` (`Ids.mqh:112-118`), load/save (`Ids.mqh:120-140`); runtime gate `Runtime.mqh:350-355`; registration after fill `:482`; Type 1 second-campaign guard `:361-366`; ticket duplicate in risk `CampaignRisk.mqh:241` | PASS | `EXE-004`, `EXE-REC` (existing), `SIG-001/002` | Key includes symbol, type, side, structureId, obId and M15 bar time; persisted file `SMC_SIGNAL_FILE`. |
| X-2 **Duplicate scale-in execution** after reconnect/restart | Spec §9; DoD #7 | Deduper only (X-1). `ClaimScaleInMarker`/`HasScaleInMarker` exist (`RecoveryManager.mqh:846,859`) but have **no production caller** | PARTIAL | `EXE-REC` (marker unit tests only) | F10: the restart-durable marker guard is not wired; only the bar-keyed deduper is live. |
| X-3 **Setup expiration** — Type 1 | Spec §2/§8 | `Type1Conservative.mqh:224-225` (`SetupMaxAgeBars` at POI-test stage), `:251-252` (sweep stage), `:286-287` (breakout stage), `:347-349` (`MaxBarsForRetest` at retest stage); `sm.Expire(...)` → `STRAT_EXPIRED` | PASS | `T1-SEQ-003` (risk gate) + existing | Every waiting stage has a bounded lifetime. |
| X-4 **Setup expiration** — Type 2 / Type 3 | Spec §2/§8 | No `SetupMaxAgeBars`/`MaxBarsForRetest`/`barsSince` usage in `Type2Scaling.mqh` or `Type3LiquidityHunt.mqh` (grep: no hits) | GAP | — | F6. Stale setups can persist indefinitely; lead to fix. |
| X-5 **Restart during a setup** | Spec §9 | `SSetupState` (`SymbolContext.mqh:51-68`) not persisted; `RecoveryManager` record types are campaign/OB-marker only (`RecoveryManager.mqh:5-11`); `CSymbolContext::Init` resets to `IDLE` (`SymbolContext.mqh:154-166`); transition table prevents any stage skip from a cold start (`StateMachine.mqh:41-42`) | GAP | `RESTART-SETUP-001` | F11: stage progress is lost on restart. The test proves a cold machine cannot jump into a mid-sequence stage, and that a restored stage cannot be skipped forward. |
| X-6 **OB mitigation survives restart** (wiring) | Spec §1.4; DoD #8 | `SaveObMitigation`/`LoadObMitigations`/`GetObMitigation` exist (`RecoveryManager.mqh:774,798,810`) but save/get have no runtime callers; `LoadObMitigations` result is never applied to `m15Blocks`/`m1Blocks` (`Runtime.mqh:743`) | FAIL | `STR-018` (manager-level only) | F12: the manager *can* restore a mitigated record, production never supplies one. |
| X-7 **Experimental evidence is separable in configuration** | **D3** | `Config.mqh:109-112` (field explicitly documented EXPERIMENTAL), `:158` (default false), `:260-262` (validation warning naming spec §2.3); EA input labelled `[EXPERIMENTAL]` (`SMC_MultiSymbol_EA.mq5:75-76`); tolerance input `:75` | PASS | `T2-EXPERIMENTAL-001` | Opt-in is explicit and loud; default refuses. |
| X-8 **Experimental evidence is separable in logs** | **D3** | Liquidity kinds are distinct (`EnumText.mqh:130-141`) and now carry an evidence class (`EnumText.mqh:212-221`); state-transition output includes `evidence=` (`Type2Scaling.mqh:196-199`, `Type3LiquidityHunt.mqh:262-265`); opt-in warning `Config.mqh:260-262`; refusals use a dedicated reason (`Types.mqh:358`, `EnumText.mqh:207`) | PASS | `T2-EXPERIMENTAL-001`, `T3-DISABLED-001` | A reviewer can distinguish EQUAL_HIGHS/LOWS + EXPERIMENTAL_EQUALITY from INDUCEMENT_* + CONFIRMED_SWING in both logs and config. |
| X-9 **Live execution stays FALSE** | **D5** | EA input default `InpEnableTrading=false` (`SMC_MultiSymbol_EA.mq5:29,117,202`); `CSMCConfig` constructor sets `EnableTrading=false` (`Config.mqh:140`); `Validate()` errors when off (`Config.mqh:198-199`); runtime requires `EnableTrading && cfgOk` (`Runtime.mqh:654-657`); strategy enable flags all `&& m_tradingEnabled` (`:719-721`) | PASS | existing config/execution suites | No code path enables live execution without the explicit input. |
| X-10 **Sessions: London 08:00–16:30 Europe/London, NY 08:30–17:00 America/New_York, DST-correct; management outside sessions** | **D4** | Separate timezones: `Config.mqh:88-89`, defaults `:148-151`; per-session offset `SessionManager.mqh:137-142,169-171`; windows incl. midnight-crossing `:151-161`; DST rules (EU last-Sun Mar/Oct, US 2nd-Sun-Mar/1st-Sun-Nov) `:106-129`; entry gate `:196-207`; management is not session-gated: `Runtime.mqh:555-575` (`ManagePositions` takes no session argument) | PASS | `SES-001..008`, `SES-PERTZ`, `SES-BOUND` (existing) | The frozen snapshot also fixed the earlier single-shared-timezone defect (now per-session). |

---

## 5. Verdict counts

| Verdict | Count | Rows |
|---|---|---|
| **PASS** | **34** | T1-1, T1-2, T1-3, T1-4, T1-6, T1-7, T1-9, T1-10, T1-11, T1-12, T1-13; T2-1, T2-2, T2-3, T2-4, T2-7, T2-8, T2-9; T3-1…T3-10; X-1, X-3, X-7, X-8, X-9, X-10 |
| **PARTIAL** | **7** | T1-5, T1-8, T1-14; T2-5, T2-6, T2-11; X-2 |
| **FAIL** | **3** | T2-10 (restart persistence); T2-12 (side consistency); X-6 (OB-mitigation persistence wiring) |
| **GAP** | **2** | X-4 (Type 2/3 setup expiry); X-5 (restart during setup) |
| **Total rows** | **46** | — |

Additional historical item: the **§2.3 violation (F1)** was a FAIL in the pre-fix snapshot and is
**[REPAIRED]** in the frozen snapshot; it is recorded in the Findings register rather than counted
again in this table (T2-4 is the current conformance row).

---

## 6. Gap-test suite — coverage map

New file: `MQL5/Tests/Unit/Test_StrategyGaps.mqh` — broker-free, deterministic, synthetic
`CSMCBars` fixtures only. Public entry point exactly:

```mql5
void RunStrategyGapTests(CSMCTestRunner &t);
```

**Assertion count:** 273 `t.Check*` call sites (grep `t\.Check`); one call site sits inside a
loop branch that fires exactly once with its fixture, so the suite executes **274 assertions**
across 14 required test IDs. Assertions use exact expected values (prices, indices, states,
reject codes, averages), never "whatever the code returns".

| Required ID | What it asserts (exact expected values) | Key implementation evidence it exercises |
|---|---|---|
| **T1-M1SWING-001** | Fixture with confirmed swing lows at bars 4/9/14 → helper returns **index 14, price 1.1970**; older pivots not selected; `beforeIdx=14` excludes the pivot on the boundary and returns **bar 9 / 1.1980** | `StrategyHelpers.mqh:32-49`, `SwingDetector.mqh:116-172` |
| **T1-M1SWING-002** | Mirror fixture → helper returns **index 14, price 1.2030**; boundary semantics same | `StrategyHelpers.mqh:51-68` |
| **T1-M1SWING-003** | Pending low at bar 10 (1.1850, one closed right bar) is emitted only as `confirmed=false` under `includeUnconfirmed=true`, **never** selected; helper returns **bar 5 / 1.1900**; confirmed-only `Detect` contains no bar-10 pivot | `SwingDetector.mqh:133-135`, `StrategyHelpers.mqh:38-47` |
| **T1-M1SWING-004** | Global extreme **1.1000** is returned by `WindowExtremes` but **never** by `LastSwingLowBefore` for any `beforeIdx` in [5,23]; helper always returns pivot **1.1900 / bar 4**; no confirmed pivot exists at 1.1000 | D2 proof; `StrategyHelpers.mqh:19-68` |
| **T1-DIR-001** | Previous-HIGH sweep fixture: no bar is a bullish sweep; bearish sweep is true; `ScanForSweep(SIDE_BUY)` false with `NO_SWEEP_IN_RANGE`, `SIDE_SELL` true on bar 1; high-side wick-only = `WICK_ONLY_NO_CLOSE_BACK`; direction constants bound to previous LOW/HIGH | `LiquiditySweepDetector.mqh:56-135,143-187`, `Constants.mqh:68-77` |
| **T1-BREAK-001** | Wick above level + close back inside = **not** a breakout (`brk=-1`); first close beyond = breakout at **index 2**; SELL mirror same | `StrategyHelpers.mqh:70-85` |
| **T1-MITIGATED-001** | Fresh OB → first wick touch mitigates; `IsFresh=false`; state `OB_MITIGATED`, `touchCount=1`, `mitigationPrice=OB high`; state machine refuses with `REJ_OB_ALREADY_MITIGATED` → `REJECTED`, and `RISK_VALIDATION` is then refused | `OrderBlockManager.mqh:163-195,220-277`, `Type1Conservative.mqh:338-345`, `StateMachine.mqh:109-112` |
| **T2-EXPERIMENTAL-001** | **(a)** swept `LIQ_EQUAL_LOWS` + default config → `REJ_EXPERIMENTAL_EVIDENCE_ONLY`, `sweepConfirmed=false`; **(b)** equal-highs same; **(c)** swept `LIQ_INDUCEMENT_LOW` → progresses to `LIQUIDITY_CONFIRMED`, `sweepConfirmed=true`, stops at `REJ_HISTORY_NOT_READY`; **(d)** `LIQ_DAILY_LOW` control → `REJ_NO_ENGINEERED_LIQUIDITY`; **(e)** explicit opt-in makes equality usable; **(f)** opt-in emits an `EXPERIMENTAL`/`2.3` validation warning; **plus data-lineage**: `AddLevel` classifies EQUAL→`EXPERIMENTAL_EQUALITY`, INDUCEMENT→`CONFIRMED_SWING`, DAILY/SESSION→`CONFIRMED_EXTREME`; default `AllowExperimentalEqualityLiquidity=false`; `SMCRejectText==EXPERIMENTAL_EVIDENCE_ONLY` | F1 repair: `Type2Scaling.mqh:51-63,82-117,168-177`; `LiquidityEngine.mqh:211-220`; `Config.mqh:110,158,260-262` |
| **T2-INDUCEMENT-001** | Synthetic pivot/level set emits exactly **2** inducement levels: bar 10 high **1.2050** and bar 6 low **1.1900**; values are exact pivot prices, scope preserved, id `SMC_ID_NONE`; unconfirmed pivot not emitted; broken matching level not emitted; "no higher unbroken high" not emitted; deterministic and independent of `InducementEqualityTolerancePoints` (0.0 vs 2.0 same output) | `InducementDetector.mqh:68-134` |
| **T3-DISABLED-001** | Zero volume config: `Validate()` true (base gate) but `Type3Enabled=false`, defaults stay 0/0.0/0; `Evaluate` → `REJ_VOLUME_CONFIGURATION_INVALID`; lookback-only and threshold-only variants also refused; **evidence class cannot bypass the volume gate**; full config enables Type 3 | `Config.mqh:191-265,274-292`, `Type3LiquidityHunt.mqh:158-163` |
| **T3-SAMPLES-001** | samples 40 > lookback 30 refused with named reason and Type 3 disabled; boundary samples==lookback accepted; 0/negative samples refused; lookback 0 refused | `Config.mqh:274-292` |
| **T3-VOLUME-001** | Documented formula replica: `current=500`, SMA average **250.0** (ratio **2.0**), EMA average **301.84** (ratio 500/301.84), median **250.0**; window is the 4 bars *before* current; minSamples>lookback refused; total<lookback+2 refused; all-zero window refused; determinism. **Explicitly marked as a formula replica — the production member is private.** | `Type3LiquidityHunt.mqh:80-146` (documented copy) |
| **T3-TRAIL-001** | Predicate true **only** for trigger 1.5 + distance 50; default/trigger-only/distance-only false; config validation refuses trigger-without-distance with its exact message and disables type gates; both-set valid enables Type 3. **Explicitly marked as an inline-predicate replica.** | `Type3LiquidityHunt.mqh:329`, `Config.mqh:244-245` |
| **RESTART-SETUP-001** | Fresh M1 OB re-registers with stable persisted id and stays fresh; restored machine resumes at `WAITING_FOR_RETEST`; forward skips (`READY_TO_EXECUTE`, `EXECUTING`, `ACTIVE_CAMPAIGN`) and backwards skip refused; only the legal `RISK_VALIDATION→READY→EXECUTING` path works; a cold machine starts `IDLE` and cannot jump into a setup (actual production behaviour); restored **mitigated** OB is never fresh and the retest stage rejects with `OB_ALREADY_MITIGATED`; documents that restoration relies on unguarded `ForceState()` (F4) | `OrderBlockManager.mqh:84-90,163-195,271-277`, `StateMachine.mqh:33-81`, `StrategyHelpers.mqh:87-123,188-202` |

---

## 7. Verification and honest coverage boundaries

### 7.1 Compile verification (performed)

Tooling: `./tools/check_module.sh ../Tests/Unit/Test_StrategyGaps.mqh` (generates a throwaway
probe EA that `#include`s the test header, compiles with MT5 build 6380 / wine 11.7; never launches
the terminal and never calls MetaEditor directly).

```
[chk_Test_StrategyGaps_.mq5] Result: 0 errors, 0 warnings, 814 ms elapsed, cpu='X64 Regular'
ex5=9952B errors=0 warnings=0, 814 ms elapsed, cpu='X64 Regular'
```

**0 errors, 0 warnings.** The suite was **not** added to `SMC_UnitTestRunner.mq5` (the lead does
that) and was **not executed** by this audit (the replay agent owns the Strategy Tester run).

### 7.2 What this audit could NOT verify without a broker / terminal

Stated precisely — no overstatement:

1. **Full bar-driven `Evaluate()` sequences of Type 1/2/3 against real history.** `CSymbolContext`
   gets its bars from `CopyRates` through `CSymbolMarketData`; there is no injection point for a
   synthetic series. Only the fail-closed gates that run before the first data touch are executed
   by the existing strategy suite; the new suite executes the pure helpers, predicates, config
   gates and state machines. A complete end-to-end Type 1/2/3 trade is **not** asserted anywhere
   in the unit suites.
2. **`CType3LiquidityHunt::ComputeVolumeStats` is `private static`** and the Type 2/3 helper
   predicates (`IsConfirmedInducement`, `IsExperimentalEquality`, `ExperimentalAllowed`,
   `trailingOk`) are private/inline. `T3-VOLUME-001` and `T3-TRAIL-001` replay the **documented
   formula/predicate verbatim** and assert arithmetic; they do **not** call the production members.
   This is labelled inside the tests and repeated here.
3. **Runtime wiring is compile-verified only.** `Runtime::RefreshLiquidity`, `RecoverState`,
   `HandleSignal` and the recovery journal file I/O cannot execute broker-free; the FAIL rows
   F7/F10/F12 were found by **static call-graph inspection** (definition present, zero production
   callers), which is strong but not an execution result.
4. **Not run:** Strategy Tester, `terminal64.exe`, any live broker call, any order. No claim of
   profitability or broker behaviour is made.
5. **Session/DST instants** are covered by the pre-existing executed `SES-*` suites (frozen
   snapshot per-session timezone repair, `SES-PERTZ`); this audit only inspected the code and did
   not re-execute them.

### 7.3 Reproduce

```bash
cd /Users/aungkyaw/workspace/trade
./tools/mql_sync.sh
./tools/check_module.sh ../Tests/Unit/Test_StrategyGaps.mqh   # expect 0 errors, 0 warnings
# The lead then registers RunStrategyGapTests in SMC_UnitTestRunner.mq5 and runs the
# combined suite; this audit did not run the tester.
```

---

## 8. Appendix — state-machine transition verification

Source of truth: `StateMachine.mqh:33-70`. Verified against the required Type 1 ordering and the
"cannot skip" requirement:

| From | Allowed to (live path) | Requirement satisfied |
|---|---|---|
| `IDLE` | `HTF_CONTEXT_READY`, `REJECTED` | T1-1 |
| `HTF_CONTEXT_READY` | `POI_IDENTIFIED`, `IDLE`, `REJECTED`, `EXPIRED` | T1-2 |
| `POI_IDENTIFIED` | `WAITING_FOR_PRICE`, `IDLE`, `REJECTED`, `EXPIRED` | T1-2 |
| `WAITING_FOR_PRICE` | **`LIQUIDITY_CONFIRMED`**, `IDLE`, `REJECTED`, `EXPIRED` | T1-4/T1-13 — sweep cannot be skipped |
| `LIQUIDITY_CONFIRMED` | `ENTRY_CONFIRMATION`, `WAITING_FOR_PRICE`, `REJECTED`, `EXPIRED` | T1-7 |
| `ENTRY_CONFIRMATION` | `WAITING_FOR_RETEST`, `RISK_VALIDATION`, `REJECTED`, `EXPIRED` | T1-8 |
| `WAITING_FOR_RETEST` | `RISK_VALIDATION`, `REJECTED`, `EXPIRED` | T1-9/T1-10 |
| `RISK_VALIDATION` | `READY_TO_EXECUTE`, `REJECTED`, `EXPIRED` | T1-10 |
| `READY_TO_EXECUTE` | `EXECUTING`, `REJECTED`, `EXPIRED` | T1-11 |
| `EXECUTING` | `ACTIVE_CAMPAIGN`, `REJECTED`, `IDLE` | execution |
| `ACTIVE_CAMPAIGN` | `COMPLETED`, `IDLE` | campaign lifecycle |
| Terminal (`COMPLETED`/`REJECTED`/`EXPIRED`) | `IDLE` only | no re-entry without reset |
| Any state except `ACTIVE_CAMPAIGN` | forced `REJECTED`/`EXPIRED` | fail-closed escape |

The table is the contract; `Transition()` refuses illegal and redundant transitions and logs them
(`StateMachine.mqh:85-107`). The only unguarded escape is public `ForceState()`
(`StateMachine.mqh:81`) — finding F4, exercised/documented by `RESTART-SETUP-001`.

Campaign machine (`StateMachine.mqh:141-195`) was inspected for the Type 2 requirements:
`CAMP_NONE→INITIAL_ENTRY`, `INITIAL_ENTRY→{PROTECTED,SCALING_ALLOWED,SCALING_BLOCKED,CLOSING}`,
`SCALING_ALLOWED↔SCALING_BLOCKED`, `PROTECTED↔{SCALING_ALLOWED,SCALING_BLOCKED}`,
`CLOSING→CLOSED→NONE`, and `→RECOVERY_REQUIRED` from every live state — consistent with the
scaling-block design (existing `CAMP-SEQ-001/002` tests cover it).

---

*End of audit. Every verdict above is traceable to the cited `file:line` in the frozen snapshot or
to the listed test ID; the execution status of each test is stated in §7 (existing suite = executed
in the Phase 1 baseline; new gap suite = compiled, not executed by this audit).*
