# PHASE 5C — EXECUTION STATE MACHINE, IDEMPOTENCY AND RECOVERY (AUDIT)

**Scope:** audit the existing execution lifecycle against the brief's required
conceptual states; identify real components, real gaps, and the evidence that
exists. **No order was sent in this phase.** Evidence: source code + the executed
mock/unit suites (2,305/2,305 in
`build/phase4/baseline/unit_test_report_2305.txt`).

---

## 1. Mapping the required states to the implementation

| Required state | Implementation | Evidence |
|---|---|---|
| SIGNAL_APPROVED | `Runtime::HandleSignal` after gates | runtime suite, replay parity tests |
| RISK_RESERVED | `CCampaignRisk::AddPositionRisk` + journal encode | `RE-*`, `EXE-REC*` |
| ORDER_PREPARED | `SRiskPlan` + `COrderValidator::Validate` | `EXE-STOP/VOL/009/FILL/PATH` |
| ORDER_SUBMITTED | `CTradeExecutor` (order send wrapped) | `EXE-PATH` guards |
| ORDER_ACCEPTED / REJECTED | order result `retcode` handling + reject mapping | `EXE-PATH` (mock) |
| PARTIALLY_FILLED / FILLED | `OnTradeTransaction` + `CTradeTransactionHandler`; position reconciliation | `EXE-FILL` (mock), **real partial fill NOT tested** |
| POSITION_RECONCILED | `CPositionManager::Reconcile` / `ManagePosition` | `EXE-REC`, runtime suite |
| CAMPAIGN_ACTIVE | campaign state machine + campaign risk ledger | `RT-*`, `RE-*` |
| CLOSE_REQUESTED | `CPositionManager` close path | mock paths only |
| CLOSED / CLOSE_FAILED | `ProtectOrClose`, `EnsureProtection` fail-safe | `EXE-PATH` (mock) |

There is **one** execution state machine (no competing implementation): the
runtime drives it and `RecoveryManager` persists it.

## 2. Idempotency

* Deterministic identity: `symbol + strategy + side + structureId + obId + barTime`
  dedupe key (`CSMCSignalDeduper`), plus per-campaign magic ownership
  (`SMC_MAGIC_BASE + strategy id`) and per-symbol campaign binding.
* Scale-in markers: journal markers claim a scale-in key before execution
  (`EXE-REC`, `RE-*`).
* Duplicate protection in the pre-execution gate (`EXE-004`, `EXE-012`).
* **Gap:** duplicate suppression across a *restart during submission* relies on
  reconciling with the broker before retry; the unit evidence is mock-only and no
  real restart-during-submission test was performed.

## 3. Restart recovery (persistence)

`CRecoveryManager` persists and reloads: campaigns (identity, strategy, symbol,
tickets, volume, average price, SL/TP, risk, status), OB mitigation records with
zone identity, and scale-in markers. On startup the runtime loads the journal,
reconciles broker orders/positions/deals, matches campaigns, and fails closed
(`RECOVERY_REQUIRED`) on unresolved conflicts. Unit coverage: `EXE-REC`
(round-trip, crash tolerance, legacy record parsing).

**Not verified:** recovery against a live broker state (needs demo execution),
recovery after a real disconnection during submission, recovery after a real
partial fill.

## 4. Fail-safe behaviours (verified in code/tests)

| Behaviour | Status |
|---|---|
| Disable entries when recovery incomplete | implemented, unit-tested |
| Disable entries when risk calculation fails | implemented (`RE-010*`) |
| Never remove protective SL because modification failed | implemented (`ProtectOrClose`, `EnsureProtection`) |
| Never increase exposure to recover losses | no martingale/grid code path exists (verified by audit) |
| Fail closed on ambiguous symbol mapping | **NEW**: `SymbolResolver` (101 assertions, executed) — not yet wired into `SymbolRegistry` (open item R1) |

## 5. Conclusion

The execution plumbing exists with a single state machine, deterministic
identities, persistence and fail-closed guards, and it is covered by mock/unit
tests. **It has never exercised a real broker order**, so Phase 5C cannot be
called "broker-verified". Required before demo execution:
1. wire `SymbolResolver` into `SymbolRegistry` (fail-closed mapping, logged);
2. fix `TryReleaseScaling` (A-1);
3. run the failure-injection matrix against a demo account **after approval**.
