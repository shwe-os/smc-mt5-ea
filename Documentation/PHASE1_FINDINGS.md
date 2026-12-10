# PHASE 1 — Consolidated Defect Register

Every defect found by the Phase 1 workstreams, its severity, evidence, and status.
**Nothing here is inferred**: each row traces to a named audit or to an executed test.

Status legend: **FIXED** = corrected in production and recompiled · **DOCUMENTED** = correct-by-design or accepted with a written explanation · **OPEN** = known, not fixed in Phase 1.

---

## 1. Critical / High — confirmed-rule or capital-loss impact

| # | Defect | Severity | Evidence | Status |
|---|---|---|---|---|
| **P1-01** | **Session windows shared ONE timezone.** London and New York were both interpreted on the same clock, misplacing the New York window by 5 hours (US/EU offset difference). | Critical — wrong entry hours | `SessionManager::IsSessionActive` used `m_cfg.SessionTimeZone` for both windows | **FIXED** — per-session `LondonTimeZone` / `NyTimeZone`; regression suite `SES-PERTZ-001…019` |
| **P1-02** | **§2.3 violation:** equal-high/low (`LIQ_EQUAL_*`) was accepted as trade evidence with equal weight to confirmed swing inducement. | High — unvalidated heuristic gating live trades | `Type2Scaling::IsEngineeredKind`, `Type3LiquidityHunt::IsEngineeredKind` (pre-fix snapshot) | **FIXED** — `SLiquidityLevel.evidence` (`CONFIRMED_SWING`/`CONFIRMED_EXTREME`/`EXPERIMENTAL_EQUALITY`) derived from level KIND; Type 2/3 accept only confirmed inducement; opt-in `AllowExperimentalEqualityLiquidity` (default false); new reason `REJ_EXPERIMENTAL_EVIDENCE_ONLY` |
| **P1-03** | **Type 1 sweep window ignored pivot confirmation.** The sweep scan could start before the pivot existed, so a bar predating the swing could be accepted as its "sweep". | High — violates §1.2/§1.5 mechanical rules | `Type1Conservative` used `fromIdx = n1 - 120`, `prevIdx` unused | **FIXED** — `fromIdx = max(prevIdx + PIVOT_RIGHT_BARS + 1, n1 - SetupMaxAgeBars)` |
| **P1-04** | **OB mitigation never survived a restart.** `SaveObMitigation` was never called and loaded records were never applied, so mitigated OBs reappeared as fresh. Violates §1.4 / DoD #8. | High | `RecoveryManager` had no runtime callers | **FIXED** — persisted record now carries ZONE IDENTITY (symbol, obTime, high, low); `IObMitigationHistory` seam consulted at `COrderBlockManager::Register`; runtime saves idempotently after each bar; legacy 7-field records still parse |
| **P1-05** | **Persisted campaigns were never rebuilt on restart** and `ctx.campaignId` was never bound — allowing a second Type 1 campaign beside an open position and disabling Type 2 scaling. | High | `RestoreCampaign` had zero callers; `RecoverState` only queried the broker | **FIXED** — `RecoverState` restores campaigns, binds symbol contexts, advances the id generator, and keeps `RECOVERY_REQUIRED` fail-closed |
| **P1-06** | **`ctx.campaignId` was never released when a campaign closed**, so after the first campaign every later Type 1 signal on that symbol was rejected as "campaign already active" — permanently blocking the symbol. Strategy machines also never reset. | High | reported by runtime audit (R5.5/R9.4), confirmed in `ReconcileCampaigns` | **FIXED** — `ReleaseCampaignBinding()` clears the binding, resets setups and all three strategy machines; skipped for `RECOVERY_REQUIRED` |
| **P1-07** | **Neither Type 1 nor Type 2 could ever approve.** The runtime consumed the M1 bar for OB mitigation *before* the strategy evaluated it, so the retest bar mitigated the OB first → `OB_ALREADY_MITIGATED`. Found by running the replay engine. | High — strategy unreachable | replay agent; `Runtime::ProcessSymbol` ordering | **FIXED** — M1 mitigation pass moved after strategy evaluation (also stops touchCount double-counting on non-new-bar passes) |
| **P1-08** | **Type 3 could never approve.** It required the close to be *inside* the wick zone, but a confirmed sweep closes *beyond* the level, outside the zone. | High — strategy unreachable | replay agent; `Type3LiquidityHunt` | **FIXED** — trigger is the confirming close on the hunt bar (`hunt.sweptTime == bar.time` and close beyond the level) |
| **P1-09** | **Daily-loss limit was dead code** — both gate implementations existed but nothing called them, and realised P&L was never recorded. | High — risk control absent | risk/exit audit D-01 | **FIXED** — `CPortfolioRisk` is the single gate consulted before any entry; realised P&L is fed from deal history on close |
| **P1-10** | **Campaign cap enforced only after the fill** — the 9th entry was opened and then emergency-closed instead of being blocked. | High | risk/exit audit D-02 | **FIXED** — pre-flight `CanStartCampaign` gate runs before the order |
| **P1-11** | **Type 2 direction mismatch:** a BUY campaign could receive a SELL scale-in. | High | strategy audit F9 | **FIXED** — scale-in side must equal campaign side (`REJ_SCALING_BLOCKED`) |
| **P1-12** | **Campaign state transitions were unvalidated** (`CCampaignStateMachine` had no production callers; raw field assignment). Illegal transitions such as `CLOSED → PROTECTED` were possible. | High | runtime audit D-4 | **FIXED** — `CCampaignRisk::SetState` routes through the campaign state machine and refuses/logs illegal transitions |
| **P1-13** | **Renderer was dead code** — `CChartObjects` was constructed and destroyed but no `Draw*` method was ever called, so the chart showed nothing. | High (Phase 1D objective) | visual audit | **FIXED** — `Runtime::UpdateChartObjects()` draws structure (H4/M15, distinct styles), liquidity, confirmed sweeps, M15/M1 OBs, POIs; throttled to 1 s, pruned hourly, `viaClose`-gated |

---

## 2. Medium

| # | Defect | Status |
|---|---|---|
| P1-14 | `Type2` did not validate the M1 OB zone (zero/inverted range could be registered) | **FIXED** |
| P1-15 | `Type2` setups never expired | **FIXED** (SetupMaxAgeBars on sweep wait, MaxBarsForRetest on retest wait) |
| P1-16 | Execution required a forced state (`ForceState(STRAT_RISK_VALIDATION)`) instead of a legal transition | **FIXED** — execution requires the machine to already be in `RISK_VALIDATION`, else fail closed |
| P1-17 | Scale-in duplicate guard (`ClaimScaleInMarker`) was never called | **FIXED** — claimed for Type 2 before sending |
| P1-18 | `_Digits` (chart symbol) used for formatting in the runtime → wrong precision in mixed-digit universes | **FIXED** in Runtime (`SymDigits(symbol)`); same pattern remains in `TradeJournal` — see P1-24 |
| P1-19 | `CCampaignRisk::Init` clamped an out-of-range risk percent **up** to the 1% ceiling, silently substituting risk | **FIXED** — fails closed (budget 0, no campaign) |
| P1-20 | `MaxPortfolioRiskPercent` had no upper bound (100% validated) | **FIXED** — must be ≤100%; warns if below `RiskPercent` |
| P1-21 | `FvgMaxAgeBars` is a no-op (no reader anywhere) | **OPEN** — documented in `PHASE1_EXIT_CRITERIA.md` |
| P1-22 | `StopLossMethod` mostly inert: stops always come from the strategy structure; only `SL_NONE`/`SL_FIXED_POINTS` affect validation | **DOCUMENTED** |
| P1-23 | `RewardRisk` very small (e.g. 0.001) validates but the plan then drops the TP | **OPEN** — documented |
| P1-24 | Two daily-loss implementations still exist with different formulas (`PerformanceMetrics` vs `PortfolioRisk`); only `PortfolioRisk` is now consulted | **DOCUMENTED** — single authoritative gate; the duplicate remains as a metric with a warning comment |
| P1-25 | `Type1` M1 OB flags (`fvgValid`, etc.) are set to true from setup-context evidence rather than recomputed for the M1 OB | **DOCUMENTED** — the M1 OB is not passed through `Validate`, so the flags are contextual, not a validation claim |
| P1-26 | Symbol suffix handling does not exist (`XAUUSD.m` brokers would register 0 symbols → `INIT_FAILED`); operator must list exact names | **OPEN** — operational, documented |
| P1-27 | Setup-stage persistence: a mid-sequence setup is not restored across restart (campaign/scaling state is) | **OPEN** — documented |

---

## 3. Verification of the fixes

All fixes were compiled with **0 errors / 0 warnings** (`tools/check_module.sh` / `tools/mql_compile.sh`) and the whole suite re-executed in the Strategy Tester. New regression coverage was added for every mechanical fix:

| Fix | Regression test |
|---|---|
| P1-01 sessions | `SES-PERTZ-001…019` |
| P1-02 experimental evidence | `T2-EXPERIMENTAL-001`, `T2-INDUCEMENT-001` incl. evidence-class lineage |
| P1-03 sweep window | `T1-M1SWING-001…004`, `T1-NOSWEEP-002` |
| P1-19/P1-20 risk clamp & cap | `RISK-001e/f`, `RE-010`, `RE-010s/s2` (updated to fail-closed semantics) |
| P1-13 renderer | `VIS-001…VIS-009` (naming, style separation, viaClose gate, idempotency) |
| P1-07/P1-08 reachability | replay determinism runs + `RP-001…RP-010` |

**Defects that changed expected behaviour had their tests updated, not bypassed** — specifically the risk-percent clamp assertions (`RISK-001e/f`, `RE-010s`), which previously encoded the flawed "clamp up" behaviour and now assert fail-closed.

See `Documentation/VALIDATION_STATUS.md` for the executed counts.
