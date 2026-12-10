# Immutable Rules → Implementation → Verification Traceability

Every **confirmed mechanical rule** from the specification, where it is implemented, and how it is
verified. "Executed tests" means assertions that actually ran inside the MT5 Strategy Tester
(`tools/mql_run_tester.sh`) — not merely compiled.

Legend: **EXEC** = executed in the tester · **COMPILE** = compiles, execution not possible offline · **DESIGN** = structural property, verified by inspection/architecture.

---

## 1.1 BOS and CHoCH

| Rule | Implementation | Verification |
|---|---|---|
| BOS confirmed only when a candle **CLOSES** beyond the level | `Structure/BOSDetector.mqh` `IsBosClose`, `DetectOnBar` (emits `viaClose=true`) | EXEC: STR-005, STR-006, STR-004 |
| Wick-only penetration is not BOS | same — uses `close`, never `high`/`low` | EXEC: STR-004 |
| CHoCH is a break **against** established direction | `Structure/CHoCHDetector.mqh` `IsChochClose`, `DetectOnBar` | EXEC: STR-013 |
| Wick-only penetration is not CHoCH | same | EXEC: STR-013 (negative cases) |
| Internal and external tracked separately | `Structure/InternalStructure.mqh`, `ExternalStructure.mqh` — each owns its own `CStructureEngine`, no cross-links | EXEC: STR-012 |
| An internal break must not become an external reversal | Scope-pinned engines; `Runtime.mqh` feeds H4→external and M15→internal only | EXEC: STR-012 |

Harness constants: `BOS_CONFIRMATION_MODE=CONFIRM_CLOSE`, `CHOCH_CONFIRMATION_MODE=CONFIRM_CLOSE` in `Core/Constants.mqh` — not inputs.

## 1.2 Swing pivot

| Rule | Implementation | Verification |
|---|---|---|
| 2 candles left, 2 candles right | `PIVOT_LEFT_BARS=2`, `PIVOT_RIGHT_BARS=2` (`Core/Constants.mqh`); `SwingDetector.mqh` | EXEC: STR-001 |
| Pivot high higher than both sides / pivot low lower than both sides (strict) | `IsPivotHigh` / `IsPivotLow` strict `>` / `<` | EXEC: STR-001, STR-003 |
| Not confirmed until both right candles closed | `Detect()` requires `idx + PIVOT_RIGHT_BARS <= total-1` | EXEC: STR-002 |
| Never use future candles | Whole codebase: chronological closed bars only; detectors cannot see `idx+1` for a pivot | DESIGN + EXEC (STR-002 proves the boundary) |

## 1.3 Liquidity sweep

| Rule | Implementation | Verification |
|---|---|---|
| Bullish sweep = Low below level **and** Close back above | `LiquiditySweepDetector::IsBullishSweep` (`low < level && close > level`) | EXEC: STR-007 |
| Bullish sweep rejected when close stays below | same | EXEC: STR-008 |
| Bearish sweep = High above level **and** Close back below | `IsBearishSweep` | EXEC: STR-009 |
| Bearish sweep rejected when close stays above | same | EXEC: STR-010 |
| Wick-only penetration without close-back is not a sweep | strict close condition | EXEC: STR-008 / STR-010 |
| Equality does not count | strict `<`/`>` (no epsilon) | EXEC: STR-011 |

## 1.4 Order block

| Rule | Implementation | Verification |
|---|---|---|
| Zone = full candle range (upper = High, lower = Low) | `OrderBlockDetector::BuildCandidate`; `OB_ZONE_MODE_CONST=OB_ZONE_FULL_WICK` | EXEC: STR-014 |
| Last opposite-direction candle before qualifying displacement | `FindLastOppositeCandle` | EXEC: STR-020 (displacement gate), zones suite |
| Displacement must produce BOS **and** FVG | `Validate(...)` requires both | EXEC: STR-019, STR-020 |
| Liquidity must have been hunted before the OB | `Validate(... liquidityHunted)` | EXEC: zones qualification suite |
| Must pass HTF bias + freshness validation | `Validate(... htfBias, side)`; freshness in `OrderBlockManager::IsFresh` | EXEC: zones qualification + T1 freshness checks |
| First subsequent wick entering the zone ⇒ MITIGATED | `OrderBlockManager::UpdateOnBar` | EXEC: STR-015 |
| No full fill required | mitigation triggers on any zone overlap | EXEC: STR-016 |
| Mitigated OB never becomes fresh again | one-way latch in `UpdateOnBar` + `RestoredAsMitigated` on register | EXEC: STR-016, STR-018 |
| Mitigation state survives restart | persisted by `RecoveryManager::SaveObMitigation` / `LoadObMitigations`; register honours restored state | EXEC: STR-018 |
| Mitigated OBs may still be drawn differently | `UI/ChartObjects::DrawOrderBlock` renders MITIGATED as outline/grey vs FRESH filled | COMPILE |

## 1.5 Type 1 sweep direction

| Rule | Implementation | Verification |
|---|---|---|
| Buy ⇒ previous **Low** sweep, defined as the most recent **confirmed M1 swing low** strictly before the setup bar (authoritative Phase 1 interpretation) | `TYPE1_SWEEP_PREV_LOW_BUY`; `Type1Conservative::Evaluate` uses `CStrategyHelpers::LastSwingLowBefore(m1, n1, n1-1, …)` — M1 pivots only, strict `barIndex < beforeIdx` | EXEC: DIR-001 / T1-NOSWEEP-001 / T1-M1SWING-001..004 |
| Sell ⇒ previous **High** sweep, defined as the most recent **confirmed M1 swing high** strictly before the setup bar | `TYPE1_SWEEP_PREV_HIGH_SELL`; uses `LastSwingHighBefore` for `SIDE_SELL` on M1 | EXEC: DIR-002 / T1-M1SWING-001..004 |
| Direction must not be reversed or reinterpreted | constants are compile-time; no input can swap them | DESIGN + EXEC |
| Session/day extremes must **not** substitute for the M1 swing | the sweep level comes from `SwingDetector` on the M1 series only; session/day extremes are registered under `LIQ_DAILY_*` / `LIQ_SESSION_*` and are a separate category | EXEC: T1-M1SWING-004 |

## 1.6 Type 3 volume

| Rule | Implementation | Verification |
|---|---|---|
| Use MT5 tick volume as the proxy | `Type3LiquidityHunt::ComputeVolumeStats` reads `MqlRates.tick_volume`; `TYPE3_VOLUME_SOURCE=VOLUME_SOURCE_TICK` | EXEC: VOL-002 |
| Never label it actual exchange volume | Comments and log text say "tick volume proxy (not exchange volume)" | DESIGN |
| Configurable lookback / threshold / method / min samples | `TickVolumeLookback`, `RelativeVolumeThreshold`, `VolumeAverageMethod`, `MinimumVolumeSamples` inputs | EXEC: VOL-001/002/003/004 |
| No invented threshold | Defaults are `0`; `ValidateVolumeConfig()` fails ⇒ `Type3Enabled=false` | EXEC: VOL-001 |
| Type 3 must not trade with an invalid volume config | `Config.Validate()` gate + strategy re-checks and returns `REJ_VOLUME_CONFIGURATION_INVALID` | EXEC: VOL-001 |

## 1.7 Sessions

| Rule | Implementation | Verification |
|---|---|---|
| Only London and New York entries | `SessionManager::ActiveSession` (two windows only) | EXEC: SES-001, SES-002, SES-003 |
| Explicit timezone, **per session** | `LondonTimeZone` + `NyTimeZone` (`UTC` / `LONDON` / `NEWYORK` / `BROKER`). Phase 1 corrected a defect where one shared clock was applied to both windows. | EXEC: SES-007, SES-PERTZ-001..019 |
| Configurable start/end | `London*`, `Ny*` inputs | EXEC: SES-001/002 |
| DST-aware | statutory DST rules in `IsLondonDst` / `IsNewYorkDst` | EXEC: SES-005, SES-006 |
| Broker server time conversion | `SESSION_TZ_BROKER` + `BrokerServerGmtOffsetHours` | EXEC: SES-007 |
| Existing positions managed outside sessions | `Runtime::ManagePositions` takes no session gate | DESIGN + EXEC (SES-004 asserts the entry gate is closed while management remains independent) |
| Invalid timezone config ⇒ no entries | `SessionManager::Init` fails, `IsEntryAllowed=false` | EXEC: SES-008 |

## 2. Strategy requirements

| Requirement | Implementation | Verification |
|---|---|---|
| Type 1 exact 9-step sequence | `Strategies/Type1Conservative.mqh` + state machine transitions | EXEC: T1-SEQ-001/002/003, T1-NOSWEEP-001/002 |
| Type 1 requires the previous-low/high sweep (never skipped) | state must pass `LIQUIDITY_CONFIRMED` before `ENTRY_CONFIRMATION` | EXEC: T1-SEQ-002, T1-NOSWEEP-002 |
| Inducement sweep optional for Type 1 | not gated anywhere in Type 1 | DESIGN |
| Type 2 is scaling only | `Type2Scaling::Evaluate` rejects with `REJ_SCALING_BLOCKED` when `ctx.campaignId==0` | EXEC: BLOCK-001..005 |
| Inducement evidence cannot be faked by the heuristic | `SLiquidityLevel.evidence` (`CONFIRMED_SWING` / `CONFIRMED_EXTREME` / `EXPERIMENTAL_EQUALITY`) derived from level KIND in `LiquidityEngine::AddLevel`; Type 2/3 accept only confirmed swing inducement by default and reject heuristic-only setups with `REJ_EXPERIMENTAL_EVIDENCE_ONLY` | EXEC: T2-EXPERIMENTAL-001, T2-INDUCEMENT-001 |
| Experimental equality heuristic is opt-in and separable | `AllowExperimentalEqualityLiquidity` (default false) gates both detection (`Runtime::RefreshLiquidity`) and use; enabling it logs a WARNING | EXEC: SES/strategy gap suites; config validation |
| Type 2 scaling restriction until M1 target reached | `CCampaignRisk::BlockScaling` / `TryReleaseScaling`, held in campaign state | EXEC: BLOCK-001..005 |
| Type 2 restriction survives restart | campaign record persists `scalingBlocked`/`scalingReleasePrice`; `RestoreCampaign` restores it | EXEC: BLOCK-004 |
| Type 3 sequence (hunt → close confirm → volume → wick zone → swing target) | `Strategies/Type3LiquidityHunt.mqh` | EXEC: VOL-001..004 (gate); full sequence COMPILE (needs live bars) |
| Volume threshold explicit, no arbitrary default | see 1.6 | EXEC: VOL-001 |
| Trailing only when configuration valid | `Type3` requires `TrailingTriggerR>0 && TrailingDistancePoints>0`; `Config.Validate` rejects the combination otherwise | EXEC: config validation suite |

## 3. Multi-timeframe architecture

| Requirement | Implementation | Verification |
|---|---|---|
| W1/D1 context, H4 external, H1 bias, M15 setup, M5 execution context, M1 entry | `Market/MarketData.mqh` (`TF_SLOT_*`), `Expert/Runtime.mqh` mapping | DESIGN |
| Signals timestamped + symbol + TF + strategy + structure/POI/liquidity IDs + state | `SSignalRecord` + `Logger::Signal` (structured TSV) | EXEC: SIG-001, Analytics suite |
| No state mixed between symbols | `CSymbolContext` per symbol; engines are instance members | DESIGN + EXEC: SymbolContext isolation tests |

## 4. Risk engine

| Requirement | Implementation | Verification |
|---|---|---|
| 1.0% of equity per campaign (hard ceiling) | `DEFAULT_CAMPAIGN_RISK_PERCENT=1.0`, `MAX_CAMPAIGN_RISK_PERCENT=1.0`; `Config.Validate` rejects >1% | EXEC: RISK-001 |
| Campaign = initial + scale-ins, one budget | `CampaignRisk.mqh` `CanAddRisk` / `AddPositionRisk` | EXEC: RISK-002, RISK-003, RISK-004 |
| 1% not applied per scale-in | `RemainingBudget()` from campaign budget | EXEC: RISK-003 |
| Lot sizing from real symbol properties | `PositionSizer::CalcVolume` uses `SSymbolSpecs` read via `SymbolRegistry::GetSpecs` | EXEC: RISK-008 |
| Robust loss calc from entry/stop; `OrderCalcProfit` where appropriate | `PositionSizer::CalcRiskMoney` (OrderCalcProfit first, tick-value fallback) | EXEC: RISK-008 |
| No hardcoded pip value / contract assumptions | All values from broker | DESIGN |
| Pre-order: risk, step, min/max, margin, stop distance, spread, permission, session, duplicate, trade mode | `Execution/OrderValidator::Validate` (ordered gates) | EXEC: EXE-009, EXE-012, EXE-STOP, EXE-VOL, EXE-004 |
| Reject and log reason on any failure | Every gate returns `ENUM_REJECT_REASON` + detail; logged | EXEC: fail-closed guard suite |
| Never silently raise risk for minimum lot | `CalcVolume` returns `MIN_LOT_EXCEEDS_RISK_BUDGET` | EXEC: RISK-005 |
| Minimum lot > budget ⇒ reject | same | EXEC: RISK-005 |

## 5. Exit and position management

| Requirement | Implementation | Verification |
|---|---|---|
| Separate module | `Execution/PositionManager.mqh` | DESIGN |
| Explicit config fields for SL/TP/partial/BE/trailing/limits | `Core/Config.mqh` (all present) | EXEC: config validation |
| Every position has a protective stop | `TradeExecutor::ExecuteMarket` refuses a plan without a valid stop (`REJ_INVALID_STOP_LOSS`) | EXEC: EXE-STOP |
| No order without a valid SL plan | same | EXEC: EXE-STOP |
| Failed SL placement/modification handled safely | `PositionManager::ProtectOrClose`: retry once, then close if it would be left unprotected | COMPILE (broker-dependent path) |
| Positions managed outside sessions | `Runtime::ManagePositions` not session-gated | DESIGN + EXEC (SES-004) |
| Position state reconciled with broker | `PositionManager::Reconcile`, `RecoveryManager::ReconcileWithBroker` | EXEC: EXE-REC (persistence); live reconcile COMPILE |
| No duplicate scale-ins after reconnect/restart | `CSMCSignalDeduper` + `RecoveryManager::ClaimScaleInMarker` | EXEC: EXE-004, EXE-REC |
| Missing exit settings ⇒ disable live execution | `Config.Validate` → `Type*Enabled=false`; EA warns | EXEC: config validation |

## 6. Multi-symbol engine

| Requirement | Implementation | Verification |
|---|---|---|
| Symbol registry | `Market/SymbolRegistry.mqh` | EXEC: runtime compile + registry use |
| Independent per-symbol state | `CSymbolContext` per symbol | DESIGN |
| `SymbolSelect` during init | `SymbolRegistry::RegisterOne` | DESIGN |
| `OnTimer` multi-symbol scan, not OnTick-only | `Runtime::OnTimer` loops all symbols; `OnTick` only the chart symbol | DESIGN |
| Per-symbol/TF new-bar detection | `CSymbolTimeframeData::IsNewBar`, `ClosedCount` | DESIGN |
| Avoid recomputing structure on every timer | evaluation gated on `lastM15BarIndex`/`lastM1BarIndex` change | DESIGN |
| Async history loading handled; no trading on stale data | `HistoryReady()` per timeframe; strategies reject `REJ_HISTORY_NOT_READY` | EXEC: history-not-ready paths |
| Symbols do not open bars simultaneously | each symbol checks its own bar times independently | DESIGN (EXE-002 class) |

## 7. Event handling

| Handler | Implementation |
|---|---|
| `OnInit` validates config, registers symbols, inits managers, recovers, starts timer, inits journal | `SMC_MultiSymbol_EA.mq5` + `Runtime::Init` |
| `OnDeinit` stops timer, flushes state, releases resources | `Runtime::Deinit` |
| `OnTick` processes attached symbol once | `Runtime::OnTick` |
| `OnTimer` scans symbols, detects bars, updates structure/liquidity/OB, evaluates, manages | `Runtime::OnTimer` |
| `OnTradeTransaction` reconciles orders/deals/positions | `TradeTransactionHandler::OnTransaction` |
| Broker-confirmed state is source of truth | executor re-reads ticket; txn handler dedupes deals | 

## 8. State machines

| Requirement | Implementation |
|---|---|
| Explicit strategy + campaign machines | `Core/StateMachine.mqh` |
| Defined preconditions/outputs, logged, legal transitions only | `Transition(to, precondition, output)` with `IsAllowed()` tables; illegal transitions refused + logged |
| No arbitrary transitions | enforced by table | EXEC: T1-SEQ-001/002/003, CAMP-SEQ-001/002 |

## 9. Persistence and recovery

| Requirement | Implementation | Verification |
|---|---|---|
| Campaign ids, strategy ids, symbol, direction, entry type, risk, OB ids/mitigation, sweep state, scaling state, tickets, last candle times | `CSymbolContext`, `CCampaign`, `RecoveryManager` records | EXEC: EXE-REC |
| Broker positions/deals authoritative | `ReconcileWithBroker`; conflicts ⇒ `RECOVERY_REQUIRED` | EXEC: EXE-REC; live path COMPILE |
| Unique magic + ids, duplicate prevention | magic = base + strategy id; persisted id counter + dedupe keys | EXEC: EXE-004, EXE-012 |
| Conflict ⇒ RECOVERY_REQUIRED, no new entries, log, reconcile | `Runtime::HandleSignal` recovery gate + `RecoverState` | EXEC: EXE-REC; gate exercised in runtime |

## 11. Logging and explainability

| Requirement | Implementation | Verification |
|---|---|---|
| Every evaluated setup explained | `Logger::Signal` writes a full one-line explanation + TSV row | EXEC: Analytics/SignalLogger suite |
| Structured rejection reasons | `ENUM_REJECT_REASON` + `EnumText::SMCRejectText` (all spec-required codes present) | EXEC: rejection-text assertions |
| Do not silently discard signals | `Runtime::LogReject` records actionable rejections; waiting states are deliberately not spammed | DESIGN |

## 12. Configuration classification

| Class | Where |
|---|---|
| Confirmed mechanical rules (not editable) | `Core/Constants.mqh` — pivots 2/2, CLOSE confirmation, full-wick OB, first-touch mitigation, Type-1 sweep direction, tick-volume source, 1% ceiling |
| Engineering parameters | EA inputs groups 4–8 |
| Broker-specific | `InpMagicBase`, `InpBrokerGmtOffsetHours`, `InpMaxSpreadPoints`, `InpMaxSlippagePoints` |
| Experimental | `InpInducementTolerancePts` (documented as experimental) |

## 15. Definition of done — status

| # | Criterion | Status |
|---|---|---|
| 1 | All P0 mechanical rules implemented exactly | **MET** (section 1) |
| 2 | No look-ahead bias | **MET** — chronological closed bars only; STR-002 proves the pivot boundary |
| 3 | All three entry types implemented | **MET** (section 2) |
| 4 | Multi-symbol state isolation | **MET** by design (`CSymbolContext`) |
| 5 | Campaign risk never exceeds 1% | **MET** — RISK-001..005 |
| 6 | Broker-specific position sizing validated | **MET** — RISK-008, broker properties only |
| 7 | No duplicate execution | **MET** — EXE-004, EXE-REC |
| 8 | OB first-touch mitigation persistent | **MET** — STR-015..018 |
| 9 | Type 2 scaling restriction enforced | **MET** — BLOCK-001..005 |
| 10 | Session filtering with timezone policy | **MET** — SES-001..008 |
| 11 | Existing trades managed outside sessions | **MET** — design + SES-004 |
| 12 | Restart recovery verified | **PARTIAL** — persistence round-trip executed; full restart-vs-live-broker path needs a live tester |
| 13 | Rejected trades have clear reasons | **MET** — reason codes + tests |
| 14 | Unit and integration tests pass | **PARTIAL** — unit suites execute and pass; broker-dependent integration cases cannot run offline |
| 15 | Strategy Tester results reproducible | **PARTIAL** — tests are reproducible; a strategy backtest needs broker history + connection |
| 16 | Visual chart validation completed | **NOT DONE** — requires an interactive session |
| 17 | Unresolved strategy parameters documented | **MET** — `UNRESOLVED_PARAMETERS.md` |
| 18 | No live trading with missing risk/exit config | **MET** — `Config.Validate` gate; `InpEnableTrading=false` default |
