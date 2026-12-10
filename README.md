# SMC Multi-Symbol MT5 Expert Advisor

A production-grade, fully automated **Smart Money Concepts** Expert Advisor for MetaTrader 5,
implementing the **Mechanical Strategy Specification v1.0** in native MQL5.

* Multi-symbol, multi-timeframe (W1/D1 → H4 → H1 → M15 → M5 → M1)
* Three independent entry engines (Type 1 Conservative, Type 2 Scaling, Type 3 Liquidity Hunt)
* Maximum **1% of equity risk per campaign**, enforced structurally
* Restart/reconnect-safe with broker-authoritative recovery
* Full structured signal explanations, journals and rejection reasons
* Deterministic unit tests that **execute** inside the MT5 Strategy Tester

---

## Status at a glance

| Area | Status |
|---|---|
| Compilation | **0 errors, 0 warnings** for the EA, the test harness, the replay runner and all 52 modules |
| Unit/acceptance tests | **2000 executed assertions, 2000 passed, 0 failed** in the MT5 Strategy Tester |
| Baseline reproduced | 1018/1018 reproduced before any Phase 1 edit (`Documentation/PHASE1_BASELINE.md`) |
| Historical replay | Implemented and executed — deterministic (byte-identical) repeated runs |
| Live/broker integration tests | **Require a connected terminal** — not executed offline (documented) |
| Visual validation / demo forward test | **Not performed** — requires an interactive session |

Read [`Documentation/VALIDATION_STATUS.md`](Documentation/VALIDATION_STATUS.md) for exactly what was
verified and what was not. Nothing in this repository claims a test passed unless it actually ran.

---

## Quick start

1. Copy `MQL5/Include/SMC`, `MQL5/Experts/SMC`, `MQL5/Tests` and `MQL5/Presets` into your MT5 data
   folder's `MQL5/` tree.
2. Compile `MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5` in MetaEditor (expect 0 errors / 0 warnings).
3. Load a preset from `MQL5/Presets/`. Start with **`SMC_AnalysisOnly.set`**.
4. `InpEnableTrading` is **false by default**. The EA will analyse, log and expose its reasoning
   without sending any order until you explicitly arm it *and* the configuration validates.

Full instructions: [`Documentation/INSTALLATION_AND_TESTING.md`](Documentation/INSTALLATION_AND_TESTING.md)

---

## Documentation

| Document | Contents |
|---|---|
| [`Documentation/ARCHITECTURE.md`](Documentation/ARCHITECTURE.md) | Module map, data contract, runtime flow, state machines, risk model, persistence |
| [`Documentation/RULES_TRACEABILITY.md`](Documentation/RULES_TRACEABILITY.md) | Every immutable rule → code location → test ID → result |
| [`Documentation/VALIDATION_STATUS.md`](Documentation/VALIDATION_STATUS.md) | What was actually executed, what is blocked, and why |
| [`Documentation/PHASE1_BASELINE.md`](Documentation/PHASE1_BASELINE.md) | Phase 1 baseline: independently reproduced 1018/1018 |
| [`Documentation/PHASE1_FINDINGS.md`](Documentation/PHASE1_FINDINGS.md) | Consolidated defect register: 13 high/critical fixes + open items |
| [`Documentation/PHASE1_STRATEGY_AUDIT.md`](Documentation/PHASE1_STRATEGY_AUDIT.md) | 46-row MECE audit of Type 1/2/3 against the specification |
| [`Documentation/PHASE1_RUNTIME_AUDIT.md`](Documentation/PHASE1_RUNTIME_AUDIT.md) | 86-row multi-symbol runtime audit |
| [`Documentation/PHASE1_EXIT_CRITERIA.md`](Documentation/PHASE1_EXIT_CRITERIA.md) | Every risk/exit default: behaviour, impact, classification, test |
| [`Documentation/PHASE1_VISUAL_VALIDATION.md`](Documentation/PHASE1_VISUAL_VALIDATION.md) | Rendering legend + human checklist; visual verification NOT DONE (headless) |
| [`Documentation/PHASE1_REPLAY_GUIDE.md`](Documentation/PHASE1_REPLAY_GUIDE.md) | Replay engine: CSV format, determinism, parity notes, limitations |
| [`Documentation/UNRESOLVED_PARAMETERS.md`](Documentation/UNRESOLVED_PARAMETERS.md) | Every unspecified rule and the engineering decision taken |
| [`Documentation/INSTALLATION_AND_TESTING.md`](Documentation/INSTALLATION_AND_TESTING.md) | Install, build, run the tests, backtest |
| [`docs/PHASE0_AUDIT.md`](docs/PHASE0_AUDIT.md) | Repository + toolchain audit performed before any code was written |

---

## The immutable rules are not settings

The user's confirmed mechanical rules are compile-time constants in
`MQL5/Include/SMC/Core/Constants.mqh` and **cannot be changed from the EA inputs**:

```
PIVOT_LEFT_BARS = 2, PIVOT_RIGHT_BARS = 2     (strict pivots, confirmed on close)
BOS / CHoCH    = CONFIRM_CLOSE                (wick-only never qualifies)
SWEEP          = WICK_THROUGH_CLOSE_BACK      (equality is not a sweep)
OB ZONE        = FULL WICK (High..Low)
OB MITIGATION  = FIRST_WICK_TOUCH             (one-way, persisted)
TYPE1 BUY      = PREVIOUS LOW sweep,  SELL = PREVIOUS HIGH sweep
TYPE3 VOLUME   = MT5 TICK VOLUME PROXY        (never labelled exchange volume)
RISK           = 1.0% of equity per campaign  (hard ceiling)
```

Everything the specification leaves open is an input, and is listed in
`Documentation/UNRESOLVED_PARAMETERS.md`.

---

## Repository layout

```
MQL5/Include/SMC/     47 modules: Core, Market, Structure, Liquidity, Zones,
                      Strategies, Risk, Execution, Analytics, UI, Expert
MQL5/Experts/SMC/     SMC_MultiSymbol_EA.mq5 + Tests/SMC_UnitTestRunner.mq5
MQL5/Tests/Unit/      8 acceptance suites (STR/RISK/SES/EXE/T1/…)
MQL5/Presets/         4 ready-to-load .set files
Documentation/        architecture, traceability, validation, parameters, install
tools/                headless sync / compile / tester drivers (macOS + Wine)
docs/                 Phase 0 audit
build/                generated artefacts (compile logs, tester reports)
```

---

## Safety

* Live execution ships **disabled**.
* A campaign can never exceed 1% of equity; the sizer rounds volume **down** and refuses a trade
  when the broker minimum lot would exceed the budget.
* Every order carries a protective stop; a failed stop modification is retried and, if the position
  would be left unprotected, closed.
* Any mismatch between local state and broker state puts the symbol into `RECOVERY_REQUIRED` and
  blocks new entries.

> **Not financial advice.** Trade at your own risk. Validate on a demo account first.
