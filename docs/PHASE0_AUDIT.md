# PHASE 0 — Repository & Toolchain Audit

**Date:** 2026-12-10
**Project:** SMC Multi-Symbol MT5 Expert Advisor (Mechanical Strategy Spec v1.0)
**Auditor:** lead agent
**Status:** audit complete; implementation may proceed
**Document class:** HISTORICAL SNAPSHOT — describes the environment as found at Phase 0.
Later phases resolved the §2.4 test-execution blocker (see the supersession note in §2.4).

---

## 1. Repository audit

| Item | Finding |
|---|---|
| Working directory | `/Users/aungkyaw/workspace/trade` |
| Contents at audit | **Empty** (only `.` and `..`) |
| Git repository | **None** (`fatal: not a git repository`) |
| Existing MQL5 code | **None** |
| Existing build setup | **None** |
| Existing tests | **None** |

**Conclusion:** This is a greenfield build. There are no reusable modules, no legacy code to
integrate, and no existing conventions to preserve. Every module listed in the specification
must be written from scratch.

Per the specification, **nothing is committed, pushed, published or deployed** — the working
tree is created locally only.

---

## 2. Toolchain audit (verified by execution, not assumed)

### 2.1 MetaTrader 5 runtime

| Item | Value |
|---|---|
| App bundle | `/Applications/MetaTrader 5.app` (Wine-wrapped macOS app) |
| Wine runtime | `Contents/SharedSupport/wine` (was wine 10.0 at session start) |
| Wine prefix | `~/Library/Application Support/net.metaquotes.wine.metatrader5` |
| Install / data dir | `<prefix>/drive_c/Program Files/MetaTrader 5` |
| MQL5 tree | `<install>/MQL5` (data folder is **inside the install dir**, not AppData) |
| Terminal build | 5660 at session start → **6380** after an automatic LiveUpdate |
| Broker account | MetaQuotes-Demo (last connected login 51966903; `config/common.ini` holds 243077953) |
| Cached history | `Bases/MetaQuotes-Demo/history/` → **EURUSD, XAUUSD** (125 MB total) |

### 2.2 Mid-session environment change (important)

The MT5 app **auto-updated itself during the audit** (MT5 5660 → 6380, wine 10.0 → 11.7).
Observed consequences, each diagnosed and worked around:

1. `bin/wine64` disappeared — wine 11.7 ships a single unified `bin/wine`.
2. MetaEditor `/compile` **silently fails** when the path contains a space.
   Wine 11.7 splits the `/compile:` argument at `Program Files`. The process exits with
   code 0, writes no `.ex5` and no log line — a silent failure, not an error.
3. MetaEditor never exits after compiling, so every invocation must be polled and killed.

### 2.3 Compilation — **VERIFIED WORKING**

MQL5 compilation is fully automated through `tools/mql_compile.sh`:

```
tools/mql_compile.sh <file.mq5|dir> [timeout]
```

Working mechanism (all verified by running it):

* The install dir is mapped to DOS drive **`T:`** (`<prefix>/dosdevices/t:`), so compile
  arguments such as `T:\MQL5\Experts\SMC\SMC_MultiSymbol_EA.mq5` contain **no spaces**.
* MetaEditor is launched in the background with `/compile:... /log`.
* The driver polls for the produced `.ex5` and the per-source `.log`, then kills MetaEditor.
* Diagnostics are parsed from `<source>.log` (UTF-16LE):
  `T:\...\Bad.mq5(1,25) : error 157: expression expected` / `Result: 1 errors, 0 warnings`.

Verified failure path (exit 1, diagnostics surfaced):

```
[Bad.mq5] Result: 1 errors, 0 warnings
T:\MQL5\Scripts\_probe\Bad.mq5(1,25) : error 157: expression expected
```

Verified success path (exit 0):

```
[Probe.mq5] Result: 0 errors, 0 warnings, 1286 ms elapsed, cpu='X64 Regular'
ex5=8144B errors=0 warnings=0
```

**Therefore: compiler warnings and errors are NOT hidden — they are captured and reported.**

### 2.4 Test execution — **BLOCKED at Phase 0** (SUPERSEDED — see the note at the end of this section)

Two execution paths were attempted and both are blocked by the environment, not by our code:

| Path | Attempt | Result |
|---|---|---|
| **Script** (`[StartUp] Script=`) | Start config successfully loaded; terminal logged `script Probe (EURUSD,M5) loaded successfully` | `OnStart()` never ran → no output file. Terminal shows a blocking startup dialog (account/connection), which freezes the main thread. |
| **Strategy Tester** (`[Tester]` in start config) | `automatic testing started` | Then `Tester not synchronized with trade server` / `'…': connection to MetaQuotes-Demo lost`. No tester agent directory was created, so the EA never executed. |

The MetaQuotes-Demo connection **drops immediately** on this machine, so the tester cannot
synchronise and the terminal cannot finish its startup sequence.

**Consequence for the project:**

* Tests **will be written as real executable MQL5 code** (an EA unit-test runner driven from
  `OnInit`, plus a script-compatible wrapper), and **compiled for real**.
* Test *execution* is reported as **BLOCKED** until an MT5 session can synchronise with a
  trade server. No test result will be claimed unless it was actually produced by running the
  code. This is recorded in `Documentation/VALIDATION_STATUS.md` and the final report.
* Exact reproduction commands are shipped in `Documentation/`.

---

**SUPERSESSION NOTE (added in Phase 1):** the blocker above was resolved later in the project.
The Strategy Tester *does* execute `OnInit` headlessly in **Math calculations (Model=3)** mode, and
the report must be written with **`FILE_COMMON`** (which resolves to
`.../users/aungkyaw/AppData/Roaming/MetaQuotes/Terminal/Common/Files` on this machine — *not*
`users/user`). With that, the unit/acceptance suite executes for real. The claim in this section is
therefore a true statement about Phase 0 only, not about the current project state. Current
evidence: `Documentation/PHASE1_BASELINE.md` (§4.4) and `build/phase1/baseline_test_report_1018.txt`.

---

## 3. Build harness created

| File | Purpose |
|---|---|
| `tools/mql_env.sh` | Resolves wine binary, install dir, drive mapping, drives UTF-16 log reads |
| `tools/mql_sync.sh` | Mirrors repo `MQL5/` tree into the terminal's MQL5 tree (repo is canonical) |
| `tools/mql_compile.sh` | Headless compile with real error/warning capture; exit 0/1/124 |
| `tools/mql_run_script.sh` | Headless script execution harness (blocked, see 2.4) |

All four are verified to run. `tools/mql_compile.sh` is the gate used for every phase:
**nothing is reported as "done" unless it compiles with 0 errors.**

---

## 4. Architecture to be implemented

The specification's module layout is preserved. Two deliberate, documented deviations:

1. **`Constants.mqh` holds the immutable mechanical constants** (`PivotLeftBars=2`,
   `PivotRightBars=2`, `BOS_CONFIRMATION=CLOSE`, …) as `const`/`#define` values that
   **cannot** be changed from an input. The spec requires that confirmed rules are not
   exposed as freely editable options.
2. **A `Testing/` seam**: every mechanical engine exposes pure functions over
   `MqlRates`-like arrays, so tests can drive deterministic synthetic bars with no broker
   dependency.

Module dependency direction (no cycles):

```
Core (Types, Constants, Config, StateMachine, Logger)
   ↑
Market (SymbolRegistry, MarketData, MultiTimeframeData, SessionManager)
   ↑
Structure (Swing, Internal, External, BOS, CHoCH, Inducement)
Liquidity (LiquidityEngine, SweepDetector, Session/DailyLiquidity)
Zones (FVG, OrderBlock, OrderBlockManager, POIManager)
   ↑
Strategies (IEntryStrategy, Type1, Type2, Type3)
   ↑
Risk (PositionSizer, CampaignRisk, PortfolioRisk, RiskManager)
   ↑
Execution (OrderValidator, TradeExecutor, PositionManager,
           TradeTransactionHandler, RecoveryManager)
   ↑
Analytics (TradeJournal, SignalLogger, PerformanceMetrics) + UI (Dashboard, ChartObjects)
   ↑
Experts/SMC/SMC_MultiSymbol_EA.mq5   (runtime: OnTick/OnTimer/OnTradeTransaction)
```

---

## 5. Phase 0 exit criteria

- [x] Repository inspected — empty, greenfield
- [x] Compiler/build setup inspected — MT5 + MetaEditor located, compile path solved
- [x] Existing EA code inspected — none
- [x] Reusable modules identified — none (MT5 standard library `Include/Trade` will be used)
- [x] Architecture reported before changing anything (this document)
- [x] Compilation harness proven working
- [x] Test-execution status determined and documented (blocked, with evidence)
- [ ] **Awaiting nothing — proceeding to Phase 1.**
