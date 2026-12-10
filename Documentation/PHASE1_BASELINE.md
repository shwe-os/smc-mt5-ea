# PHASE 1A — Baseline Reproduction

**Purpose:** independently reproduce the reported baseline *before* any Phase 1 edit.
**Rule applied:** a result is only accepted after inspecting the generated artifact/report — not from
an exit code alone.

---

## 1. Environment

| Item | Value |
|---|---|
| OS / session | macOS, console user `aungkyaw`, headless agent session (no WindowServer screen capture) |
| MT5 terminal build | **6380** (`MetaTrader 5 x64 build 6380 started for MetaQuotes Ltd.`) |
| Wine runtime | **wine-11.7** (`.../MetaTrader 5.app/Contents/SharedSupport/wine/bin/wine`) |
| Wine prefix | `~/Library/Application Support/net.metaquotes.wine.metatrader5` |
| MT5 data folder | `<prefix>/drive_c/Program Files/MetaTrader 5` |
| Compile path strategy | drive **`T:`** → install dir (avoids the wine 11.7 `/compile:` space-splitting bug) |
| Broker connection | MetaQuotes-Demo — **drops immediately**; unusable for market-data backtests |
| Git repository | **none** (`fatal: not a git repository`) — no version control in this workspace |

Compiler version is not exposed separately by this MetaEditor build; the terminal/compiler version
is reported together as build **6380**.

---

## 2. Repository inventory (before Phase 1 edits)

| Metric | Value |
|---|---|
| MQL5 source files | **57** (55 `.mqh` + 2 `.mq5`) |
| MQL5 lines | **18,904** |
| Reusable include modules | 47 under `MQL5/Include/SMC/**` |
| Experts | 2 (`SMC_MultiSymbol_EA.mq5`, `Tests/SMC_UnitTestRunner.mq5`) |
| Test suites | 8 under `MQL5/Tests/Unit/` |
| Presets | 4 |

---

## 3. Reproduction commands (exact)

```bash
cd /Users/aungkyaw/workspace/trade
./tools/verify_all.sh 360
```

`verify_all.sh` performs, in order: `mql_sync.sh` → compile-probe every module in
`MQL5/Include/SMC/**` → `mql_compile.sh` on the EA and the test runner → `mql_run_tester.sh` to
execute the unit suite in the Strategy Tester.

---

## 4. Results

### 4.1 Module compilation — **47/47 OK**

Every include module compiled in isolation through `tools/check_module.sh` (which generates a probe
EA that `#include`s the header). All returned **0 errors**.

### 4.2 Expert Advisor compilation — **PASS**

```
[SMC_MultiSymbol_EA.mq5] Result: 0 errors, 0 warnings, 5690 ms elapsed, cpu='X64 Regular'
```

Artifact: `MQL5/Experts/SMC/SMC_MultiSymbol_EA.ex5` = **347,750 bytes** (presence confirmed).

### 4.3 Test runner compilation — **PASS**

```
[SMC_UnitTestRunner.mq5] Result: 0 errors, 0 warnings, 6748 ms elapsed, cpu='X64 Regular'
```

Artifact: `MQL5/Experts/SMC/Tests/SMC_UnitTestRunner.ex5` = **414,850 bytes** (presence confirmed).

### 4.4 Executed test suite — **PASS**

Report produced by the EA inside the Strategy Tester (Math calculations mode) and copied out:

```
# TOTAL=1018 PASSED=1018 FAILED=0
# RESULT: ALL TESTS PASSED
```

Independently verified by inspecting the report file itself:

| Check | Value |
|---|---|
| Report lines | 1139 |
| `[SUITE]` headings | **56** |
| `PASS` assertion lines | **1018** |
| `FAIL` assertion lines | **0** |
| Failed tests | **none** |

Evidence copy (frozen before any edit):

* `build/phase1/baseline_test_report_1018.txt`
* SHA-256 `850b4ca0ee762afc4a3dd8925120eb4b056067e5979b4fa7fb7e8c5490236451`

### 4.5 Artifact locations

| Artifact | Path |
|---|---|
| Live test report | `build/tester/smc_unit_test_report.txt` |
| Frozen baseline copy | `build/phase1/baseline_test_report_1018.txt` |
| Terminal tester log | `build/tester/tester_log.txt` |
| Compile evidence | terminal `logs/metaeditor.log` + per-source `<file>.log` |
| Common-folder report (EA output) | `<prefix>/drive_c/users/aungkyaw/AppData/Roaming/MetaQuotes/Terminal/Common/Files/smc_unit_test_report.txt` |

---

## 5. Conclusion

The previously reported baseline is **independently reproduced and confirmed**:

* 47/47 modules compile, 0 errors, 0 warnings
* EA compiles, 0 errors, 0 warnings
* Test runner compiles, 0 errors, 0 warnings
* **1018 executed assertions, 1018 passed, 0 failed** — confirmed by reading the report, not by exit code

This is the authoritative baseline for Phase 1. Any subsequent regression will be measured against
the frozen report hash above.

---

## 6. What this baseline does NOT establish

Unchanged from Phase 0 and re-confirmed here:

| Not established | Reason |
|---|---|
| Broker execution correctness | No synchronised account; MetaQuotes-Demo connection drops |
| Real market-data strategy behaviour | No usable history feed in this environment (addressed in Phase 1C via replay) |
| Visual chart correctness | Headless session; no interactive chart (addressed in Phase 1D, reported as NOT DONE if unverifiable) |
| Profitability of any kind | Never claimed |

Broker-dependent tests remain **BLOCKED** and are marked as such in
`MQL5/Tests/Integration/README.md`.
