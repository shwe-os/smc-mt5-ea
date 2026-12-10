# SMC Multi-Symbol MT5 Expert Advisor — Architecture

**Version:** 1.0.0
**Specification:** Mechanical Strategy Specification v1.0
**Language:** native MQL5 (no external libraries, no DLLs)

---

## 1. Design principles

| Principle | How it is enforced |
|---|---|
| The user's mechanical rules are immutable | Confirmed rules live as compile-time constants in `Core/Constants.mqh`. They are **not** EA inputs. |
| Determinism | All detection engines are pure functions over closed-bar arrays. No randomness, no time-dependent branches in detection. |
| No look-ahead bias | Every engine receives **chronological closed bars only**. A pivot needs `PIVOT_RIGHT_BARS` closed candles; breaks need a close. |
| Symbol isolation | Each symbol owns a full `CSymbolContext` (own engines, own state machines, own campaign binding). |
| Fail closed | Any missing/invalid configuration or broker property rejects the trade with an explicit reason code. |
| Testability | Mechanical logic is separable from the broker. Executable assertions run inside the MT5 Strategy Tester with synthetic fixtures. The **authoritative count lives in `Documentation/PHASE1_BASELINE.md`** and is reported per run in `Documentation/VALIDATION_STATUS.md` — it is deliberately not duplicated here, to keep one source of truth. |

---

## 2. Data contract (`Core/Types.mqh`)

**Bar-array convention — used by every engine without exception:**

```
const MqlRates &rates[], const int total
  index 0        = OLDEST bar
  index total-1  = NEWEST CLOSED bar
  every bar passed in is already CLOSED
```

This single convention is what prevents future-candle leakage: an engine can only see bars that have finished.

Value objects are plain structs (no dynamic arrays, no constructors) so they can be copied and stored. Stateful entities (`CCampaign`, the managers) are classes.

Identifiers: `#define SMCId long` — MQL5 has no `typedef` for primitive types.

---

## 3. Module map

```
MQL5/Include/SMC/
├── Core/
│   ├── Constants.mqh        IMMUTABLE mechanical rules (2/2 pivots, CLOSE-confirm,
│   │                        full-wick OB, first-touch mitigation, tick-volume source,
│   │                        1% ceiling). Not inputs.
│   ├── Types.mqh            All enums + POD structs. The shared contract.
│   ├── EnumText.mqh         Enum → human/machine text (rejection-reason strings are contract).
│   ├── Config.mqh           Engineering/broker/experimental inputs + single Validate() gate.
│   ├── StateMachine.mqh     Strategy + campaign state machines with LEGAL transition tables.
│   ├── Ids.mqh              Monotonic persisted ids + duplicate-signal deduper.
│   ├── Logger.mqh           Structured logs, signal explanations, campaign journal.
│   └── TestFramework.mqh    In-MQL5 test runner + synthetic bar builder.
│
├── Market/
│   ├── MarketData.mqh       Per-symbol/per-TF cache, strict readiness, chronological normalisation.
│   ├── SymbolRegistry.mqh   SymbolSelect registration, live SSymbolSpecs, trade-mode checks.
│   └── SessionManager.mqh   DST-aware London/New York windows (statutory DST rules, UTC math).
│
├── Structure/
│   ├── SwingDetector.mqh    2-left / 2-right STRICT pivots, confirmed only after right closes.
│   ├── BOSDetector.mqh      Close-beyond structure level.
│   ├── CHoCHDetector.mqh    Close-beyond opposing level (direction change only).
│   ├── StructureEngine.mqh  Shared stateful engine, parameterised by scope.
│   ├── InternalStructure.mqh / ExternalStructure.mqh   Scope-pinned wrappers (separate state).
│   └── InducementDetector.mqh  Inducement pivots from unbroken structure levels.
│
├── Liquidity/
│   ├── LiquiditySweepDetector.mqh  Bull/bear sweep = wick through AND close back. Equality fails.
│   ├── LiquidityEngine.mqh         Level store + IDENTIFIED→APPROACHED→SWEPT/INVALIDATED.
│   ├── SessionLiquidity.mqh / DailyLiquidity.mqh  Session and previous-day extremes.
│
├── Zones/
│   ├── FVGDetector.mqh      3-candle imbalances, detection + fill tracking.
│   ├── OrderBlockDetector.mqh  Full-wick OB, displacement, qualification gate.
│   ├── OrderBlockManager.mqh   FIRST-WICK-TOUCH mitigation, monotonic (never un-mitigates).
│   └── POIManager.mqh         HTF zone store, test-and-react predicate.
│
├── Strategies/
│   ├── IEntryStrategy.mqh   Abstract base + SStrategySignal.
│   ├── SymbolContext.mqh    Per-symbol bundle: data, engines, 3 state machines, setup state.
│   ├── StrategyHelpers.mqh  Shared pure helpers (swings, breakouts, OB lookup, retests).
│   ├── Type1Conservative.mqh   The mandated 9-step sequence.
│   ├── Type2Scaling.mqh        Scaling only, campaign-state scaling restriction.
│   └── Type3LiquidityHunt.mqh   Hunt + close confirmation + tick-volume proxy gate.
│
├── Risk/
│   ├── PositionSizer.mqh    Broker-property sizing; rounds volume DOWN; min-lot never forces risk.
│   ├── CampaignRisk.mqh     One budget per campaign; scale-ins draw from it; scaling block state.
│   ├── PortfolioRisk.mqh    Portfolio exposure cap, daily loss limit, day rollover.
│   └── RiskManager.mqh      Facade: raw stop → buffered stop → TP → size → campaign/portfolio gates.
│
├── Execution/
│   ├── OrderValidator.mqh        Every pre-trade gate, fail-closed.
│   ├── TradeExecutor.mqh         OrderSend with mandatory attached SL, filling-mode negotiation.
│   ├── PositionManager.mqh       Break-even / partial / trailing, SL-failure safety policy.
│   ├── TradeTransactionHandler.mqh  Broker-confirmed deal reconciliation, partial-fill safety.
│   └── RecoveryManager.mqh       Append-only persistence + broker reconciliation.
│
├── Analytics/
│   ├── TradeJournal.mqh     Durable trade journal + derived statistics.
│   ├── SignalLogger.mqh     Structured signal explanations, rejection counters.
│   └── PerformanceMetrics.mqh  Equity curve, drawdown, daily-loss gate.
│
├── UI/
│   ├── Dashboard.mqh        Namespaced on-chart panel, no-op when disabled.
│   ├── ChartStyles.mqh      Pure style tokens + object-name scheme (no chart I/O → testable).
│   └── ChartObjects.mqh     Zone/structure/sweep/POI/plan drawing; MITIGATED OBs render
│                            differently from FRESH; only CLOSE-confirmed breaks are drawn.
│
├── Replay/                  Phase 1C: deterministic historical replay (analysis only)
│   ├── ReplayConfig.mqh     Replay configuration + fail-closed validation.
│   ├── HistoricalData.mqh   Strict CSV loader (or tester history); rejects bad data by line.
│   ├── ReplayEngine.mqh     Bar-by-bar lifecycle replay; closed-candle guard; no future access.
│   └── SignalExporter.mqh   signals.tsv / state_transitions.tsv / rejections.tsv / summary.txt
│
└── Expert/
    └── Runtime.mqh          The multi-symbol runtime: scan → analyse → evaluate → risk → execute → manage.
                             Also owns chart rendering, campaign restore/release, and the
                             persisted-OB-mitigation seam (IObMitigationHistory).

MQL5/Experts/SMC/
├── SMC_MultiSymbol_EA.mq5   The EA: inputs, OnInit/OnTick/OnTimer/OnTradeTransaction/OnDeinit.
├── Tests/SMC_UnitTestRunner.mq5  Executable test harness (runs in the Strategy Tester).
└── Replay/SMC_ReplayRunner.mq5   Replay driver (CSV or tester history; writes the replay artefacts).

MQL5/Tests/Unit/             13 suites: Structure, Liquidity, Zones, Execution, Analytics, Risk,
                             Sessions, Strategies, StrategyGaps, RiskExit, Runtime, Visual, Replay.
```

Dependency direction is strictly one-way — `Core ← Market ← {Structure, Liquidity, Zones} ← Strategies ← Risk ← Execution ← Analytics/UI ← Expert`. There are no cycles.

---

## 4. Runtime flow

```
OnInit
  LoadConfiguration()          inputs → CSMCConfig
  Config.Validate()            ← single gate; sets Type1/2/3Enabled
  ids.Load(), dedup.Load()
  SymbolRegistry.Init()        SymbolSelect + per-symbol CSymbolContext
  SessionManager.Init()
  CampaignRisk / PortfolioRisk / RiskManager
  OrderValidator / TradeExecutor / PositionManager / TransactionHandler / RecoveryManager
  RecoverState()               load persisted campaigns, OB mitigation, reconcile vs broker
  EventSetTimer(cfg.TimerSeconds)

OnTimer (every N seconds)            OnTick (attached chart symbol only)
  for each symbol:                     process that symbol
    UpdateAll()  (all 7 timeframes)    manage positions
    structure: H4 external, M15 internal
    liquidity map refresh
    liquidity / OB mitigation updates
    on new bar only → strategies
  manage positions (not session-gated)
  reconcile campaigns vs broker
  dashboard
```

`OnTick` must never be the only path — the EA is explicitly designed so that symbols other than the chart symbol are driven by `OnTimer`.

### Trade decision path (per ready signal)

```
session gate → duplicate-key gate → RECOVERY_REQUIRED gate
   → RiskManager.BuildPlan (stop buffer, TP, size, campaign budget, portfolio cap)
   → OrderValidator.Validate (permissions, spread, stops, volume, margin, duplicates)
   → state machine: RISK_VALIDATION → READY_TO_EXECUTE → EXECUTING
   → TradeExecutor.ExecuteMarket (SL attached to the request)
   → broker-confirmed ticket → CampaignRisk.AddPositionRisk → journal → dedupe register
   → state machine → ACTIVE_CAMPAIGN
```

Any failure produces a structured rejection record with one of the contract reason codes.

---

## 5. State machines

Two machines, both with **explicit legal-transition tables** (`Core/StateMachine.mqh`). An illegal transition is refused and logged — it is never silently applied.

**Strategy:** `IDLE → HTF_CONTEXT_READY → POI_IDENTIFIED → WAITING_FOR_PRICE → LIQUIDITY_CONFIRMED → ENTRY_CONFIRMATION → WAITING_FOR_RETEST → RISK_VALIDATION → READY_TO_EXECUTE → EXECUTING → ACTIVE_CAMPAIGN → COMPLETED` (plus `REJECTED`, `EXPIRED`).

**Campaign:** `NONE → INITIAL_ENTRY → {SCALING_ALLOWED, SCALING_BLOCKED, PROTECTED} → CLOSING → CLOSED`, plus `RECOVERY_REQUIRED`.

The Type 2 scaling restriction lives in campaign state (`CCampaign::scalingBlocked` + `scalingReleasePrice`), never in a local variable, so it survives a restart.

---

## 6. Risk model

* One campaign = initial entry + all scale-ins.
* Budget = `RiskPercent × equity` fixed **at campaign creation** (default 1.0%, hard ceiling 1.0%).
* New campaigns use **current** equity (so a changed account balance re-budgets future risk, not past risk).
* Volume is derived from broker properties (`SYMBOL_TRADE_TICK_SIZE/VALUE*`, `SYMBOL_VOLUME_*`) and cross-checked with `OrderCalcProfit`; it is always rounded **down**.
* If the broker minimum lot would exceed the budget, the trade is **rejected** — risk is never raised to satisfy a broker minimum.

---

## 7. Persistence

| Data | Location | Notes |
|---|---|---|
| Id counter | `MQL5/Files/SMC/id_state.dat` | Monotonic; ids never reused after restart. |
| Signal dedupe keys | `MQL5/Files/SMC/signal_keys.dat` | Survives restart so a signal cannot fire twice. |
| Campaigns / OB mitigation / scale-in markers | `MQL5/Files/SMC/recovery_<magic>.dat` | Append-only, tagged records, field-count validated, crash tolerant. |
| Signal explanations | `MQL5/Files/SMC/signals_<date>.tsv` | Every evaluated setup, including rejections. |
| Trade journal | `MQL5/Files/SMC/journal_<date>.tsv` | Every execution event. |

Broker positions and deals always win over local state. A conflict puts the symbol into `RECOVERY_REQUIRED`, which blocks new entries and is logged.

---

## 8. Timeframe responsibilities

| Timeframe | Role |
|---|---|
| W1 / D1 | Broad context, previous-day liquidity, daily loss baseline |
| H4 | **External** structure / main trend / major POI |
| H1 | Trading range, directional bias |
| M15 | **Internal** structure, immediate bias, OB/FVG, liquidity, setup monitoring |
| M5 | Intermediate execution context |
| M1 | Liquidity sweep, CHoCH, OB refinement, entry, stop placement |
