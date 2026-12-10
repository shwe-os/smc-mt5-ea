# PHASE 5 — FINAL REPORT (broker execution readiness)

**Phase 5 completion status: preflight, symbol mapping and auditing are complete;
execution simulation is mock-only; shadow mode was not run; demo order execution
was NOT authorised and was NOT started. No order was ever sent.**

---

## 1. Account / environment identity (secrets redacted)

| Item | Value |
|---|---|
| Terminal | MetaTrader 5 build **6380**, Windows 11 |
| Broker | **Exness-MT5Trial7** (Exness Technologies Ltd) |
| Account | demo, login `4346****`, currency **USD**, balance 500.00, leverage 1:2000, margin mode hedging |
| Connection | connected; **`terminal.trade_allowed = false` at preflight capture** → the terminal would refuse any EA order |
| Symbol mapping | `XAUUSD → XAUUSDm`, `EURUSD → EURUSDm` (unique, validated; `XAUUSD247m` rejected by the resolver's suffix rule) |

## 2. Broker / symbol specifications (captured)

| | XAUUSDm | EURUSDm |
|---|---|---|
| digits / point | 3 / 0.001 | 5 / 0.00001 |
| tick size / tick value | 0.001 / 0.1 USD | 0.00001 / 1.0 USD |
| contract size | 100 | 100,000 |
| spread (capture) | 200 points | 6 points |
| volume min/step/max | 0.01 / 0.01 / 200 | 0.01 / 0.01 / 200 |
| stops / freeze level | 0 / 0 | 0 / 0 |
| trade mode / filling | FULL (4) / FOK\|IOC | FULL (4) / FOK\|IOC |
| swap (snapshot) | −627.4 / 0.0 points | −6.0 / 0.0 points |
| commission | **UNKNOWN** | **UNKNOWN** |

Details, unknowns and what would settle each: `PHASE5_BROKER_PREFLIGHT.md`,
`build/phase5/preflight/preflight.json`.

## 3. What was executed (evidence)

| Item | Result |
|---|---|
| Compile (main EA, unit runner, replay runner, replay EA) | 4 × 0 errors / 0 warnings |
| Full unit + acceptance suite | **2,305 / 2,305 passed** (includes the 101 new `SymbolResolver` assertions) |
| Symbol mapping resolver | new `Market/SymbolResolver.mqh`; 101 assertions executed, fail-closed ambiguity policy |
| Broker preflight | captured and documented (`PHASE5_BROKER_PREFLIGHT.md`) |
| Risk engine audit | `PHASE5_RISK_VALIDATION.md` |
| Execution lifecycle / idempotency / recovery audit | `PHASE5_EXECUTION_VALIDATION.md` |
| Failure matrix | `PHASE5_FAILURE_TESTS.md` — mock evidence only |
| Shadow mode | **NOT RUN** (`PHASE5_SHADOW_MODE.md`) |
| Demo order execution | **NOT STARTED — requires explicit human approval** |

## 4. Readiness classification (separate categories, not one PASS)

| Category | Status |
|---|---|
| **SOFTWARE_READY** | **YES** — compiles clean, 2,305/2,305 assertions, deterministic replay, no look-ahead, single execution state machine |
| **RESEARCH_VALIDATION_PASSED** | **NO** — `RESEARCH_VALIDATION_INSUFFICIENT` (in-sample gross −0.25 R, holdout +0.03 R, net negative, correlated sample) |
| **EXECUTION_SIMULATION_PASSED** | **PARTIAL (mock only)** — required fault-injection harness not built; no broker-dependent behaviour proven |
| **SHADOW_MODE_PASSED** | **NO** — not run |
| **DEMO_EXECUTION_VALIDATED** | **NO** — not authorised, not started |
| **LIVE_READINESS_NOT_ESTABLISHED** | **CONFIRMED NOT ESTABLISHED** |

## 5. Blocking items before demo execution could even be requested

1. **Research**: Type 1 has no established edge (`RESEARCH_VALIDATION_INSUFFICIENT`).
   Demo execution to "get more trades" would violate the brief.
2. ~~**A-1**: no production caller for the scaling release~~ **FIXED in Phase 4**: Runtime::ProcessSymbol now calls TryReleaseScaling on every closed M1 bar while the campaign block is set (release rule unchanged; suite 2,305/2,305).
3. **Symbol resolver integration**: `SymbolResolver` exists and is tested but is
   not yet wired into `SymbolRegistry`/`Runtime` (fail-closed mapping, logged).
4. **Fault-injection harness** for the execution state machine.
5. **Shadow recorder** and a stated observation period.
6. Broker verification of permission (`terminal.trade_allowed` is currently
   **false**) and commission/margin facts.

## 6. What Phase 5 does NOT claim

* No broker acceptance, rejection, partial-fill, slippage or commission behaviour
  is proven.
* No shadow observation exists.
* No demo orders were placed; live trading was never enabled and is explicitly
  out of scope.

## 6.1 Safety defaults tightened in this phase

* `InpEnableType3` default changed **true → false** in the main EA (the brief
  requires Type 3 to remain disabled; it was previously only disabled *in
  practice* by the fail-closed volume-configuration gate).
* `InpEnableTrading` remains **false**.
* Tester/script runners set `AllowLiveTrading=0`.
* The four stale EA presets were repaired (they referenced a removed input,
  `InpSessionTimeZone`, so session timezones could not be set from a preset).

## 7. Recommended next step (needs authorisation)

1. Wire the SymbolResolver into SymbolRegistry (A-1 and A-2 are already closed).
2. Build the fault-injection harness, then run it against the demo account only
   after explicit approval.
3. If — and only if — a pre-registered, cost-aware validation shows a defensible
   edge, authorise a **Type 1-only**, 1 %-risk, one-campaign demo forward test
   with the shadow recorder enabled first.
