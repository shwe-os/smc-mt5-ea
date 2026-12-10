# Installation, Build and Testing

## 1. Layout

```
trade/
├── MQL5/
│   ├── Experts/SMC/SMC_MultiSymbol_EA.mq5          the Expert Advisor
│   ├── Experts/SMC/Tests/SMC_UnitTestRunner.mq5    executable test harness
│   ├── Include/SMC/…                               47 modules (see ARCHITECTURE.md)
│   ├── Tests/Unit/…                                8 acceptance-test suites
│   └── Presets/…                                   4 presets
├── Documentation/
├── tools/                                          headless build/test drivers
└── build/                                          build + test artefacts (generated)
```

## 2. Installing into MetaTrader 5

The repository's `MQL5/` tree is the canonical source. Copy it into the terminal's data folder:

```bash
# macOS (Wine-wrapped MT5 — path used on this machine)
MT5="$HOME/Library/Application Support/net.metaquotes.wine.metatrader5/drive_c/Program Files/MetaTrader 5/MQL5"
cp -R MQL5/Include/SMC        "$MT5/Include/"
cp -R MQL5/Experts/SMC        "$MT5/Experts/"
cp -R MQL5/Tests              "$MT5/Tests/"
cp -R MQL5/Presets            "$MT5/Presets/"
```

On Windows the data folder is normally
`%APPDATA%\MetaQuotes\Terminal\<instance>\MQL5` (or the terminal's *File → Open Data Folder*).

Then in MetaEditor: open `Experts/SMC/SMC_MultiSymbol_EA.mq5` and compile (F7).
Expected: **0 errors, 0 warnings**.

## 3. Headless build (this machine)

MetaTrader 5 here is a Wine-wrapped macOS app. `tools/` wraps the quirks (see `docs/PHASE0_AUDIT.md`).

```bash
cd /Users/aungkyaw/workspace/trade

./tools/mql_sync.sh                                        # repo MQL5/ -> terminal MQL5/
./tools/mql_compile.sh \
  "$HOME/Library/Application Support/net.metaquotes.wine.metatrader5/drive_c/Program Files/MetaTrader 5/MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5"
```

A single module can be checked in isolation:

```bash
./tools/check_module.sh SMC/Risk/RiskManager.mqh
```

Both tools exit `0` only on **0 errors**, and print every compiler diagnostic with
`file(line,col)`.

> **Environment gotcha (solved):** wine 11.7 splits MetaEditor's `/compile:` argument at spaces, so
> a path containing `Program Files` fails *silently*. `tools/` maps the install dir to drive `T:`
> and always passes space-free paths. Do not call `metaeditor64.exe` directly.

## 4. Running the test suite (actually executes the tests)

The unit tests run **inside the MT5 Strategy Tester** in *Math calculations* mode. They need no
broker connection and no market data: every fixture is a synthetic chronological bar series and the
whole suite runs synchronously in `OnInit`.

```bash
cd /Users/aungkyaw/workspace/trade

./tools/mql_sync.sh
./tools/mql_compile.sh \
  "$HOME/Library/Application Support/net.metaquotes.wine.metatrader5/drive_c/Program Files/MetaTrader 5/MQL5/Experts/SMC/Tests/SMC_UnitTestRunner.mq5"

./tools/mql_run_tester.sh 'SMC\Tests\SMC_UnitTestRunner' smc_unit_test_report.txt 300 EURUSD M15 3
echo "exit=$?"
```

The driver:
1. writes a temporary `[Tester]` start config (login, `Model=3`, short date range, `ShutdownTerminal=1`);
2. starts `terminal64.exe /config:T:\…`;
3. waits for the report in the **Common** files folder
   (`…/Terminal/Common/Files/smc_unit_test_report.txt`) — the EA writes with `FILE_COMMON` so the
   file is visible regardless of which tester agent ran it;
4. copies the report to `build/tester/` and exits `0` when it was produced.

Read the result:

```bash
grep -E "^# TOTAL|^# RESULT" build/tester/smc_unit_test_report.txt
```

The EA ends with `return(INIT_FAILED)` on purpose: the suite has already run in `OnInit`, and this
stops the tester immediately instead of simulating the date range.

### Test suites and ID coverage

| Suite file | IDs |
|---|---|
| `Test_Structure.mqh` | STR-001…STR-006, STR-012, STR-013 |
| `Test_Liquidity.mqh` | STR-007…STR-011, session/daily helpers |
| `Test_Zones.mqh` | STR-014…STR-020, FVG-001…004, OBX, POI |
| `Test_Execution.mqh` | EXE-004, EXE-009, EXE-012, stops, volume/budget, fail-closed, recovery, in-flight |
| `Test_Analytics.mqh` | journal, signal logger, metrics, dashboard/chart enable gates |
| `Test_Risk.mqh` | RISK-001…RISK-012 |
| `Test_Sessions.mqh` | SES-001…SES-008 |
| `Test_Strategies.mqh` | T1-SEQ, T1-NOSWEEP, DIR, SIG, CAMP-SEQ, BLOCK, VOL |
| `Test_StrategyGaps.mqh` | T1-M1SWING, T1-DIR, T1-BREAK, T1-MITIGATED, T2-EXPERIMENTAL, T2-INDUCEMENT, T3-DISABLED, T3-SAMPLES, T3-VOLUME, T3-TRAIL, RESTART-SETUP (Phase 1 audit gaps) |
| `Test_RiskExit.mqh` | RE-001…RE-012 (exit-config fail-closed, min-lot vs budget, partial fill, portfolio cap, daily-loss reset, 1% ceiling, buffer direction) |
| `Test_Runtime.mqh` | RT-001…RT-010 (symbol isolation, differing point/tick/step/session, missing history, restart, magic ownership, dedupe keys) |
| `Test_Visual.mqh` | VIS-001…VIS-009 (namespacing, fresh vs mitigated styles, viaClose gate, cache/idempotency, compact mode) |
| `Test_Replay.mqh` | RP-001…RP-010 (chronology, determinism, no-future access, state persistence, CSV validation) — Phase 1C |
| `Test_Sessions.mqh` | also carries `SES-PERTZ-*`, the per-session timezone regression suite |

## 5. Backtesting / demo run

A strategy backtest needs broker history and a synchronised account, which this offline workstation
does not have. On a machine with a connected terminal:

1. Open MT5 → *View → Strategy Tester*.
2. Select `SMC_MultiSymbol_EA`, symbol (e.g. `XAUUSD`), period `M15`.
3. Set the multi-symbol list in the input `InpSymbols` (e.g. `XAUUSD,EURUSD`).
**Phase 1 input changes you must be aware of**

| Input | Meaning |
|---|---|
| `InpLondonTimeZone` | Timezone the **London** window hours are expressed in. Default `SESSION_TZ_LONDON` (Europe/London, DST aware). |
| `InpNyTimeZone` | Timezone the **New York** window hours are expressed in. Default `SESSION_TZ_NEWYORK` (America/New_York, DST aware). Previously a single shared timezone was (incorrectly) applied to both windows. |
| `InpAllowExperimentalEqualityLiquidity` | **EXPERIMENTAL, default false.** When false, an equal-high/low cluster can never gate a Type 2/3 trade; only confirmed swing-based inducement can. Enabling it logs a warning and is not a validated SMC rule. |
| `InpBrokerGmtOffsetHours` | Only used when a session timezone is set to `SESSION_TZ_BROKER`. |

4. Enable *Every tick based on real ticks* if the broker provides it, otherwise *Every tick*.
   **Never** rely on *Open prices only* results.
5. Load a preset from `MQL5/Presets/` (start with `SMC_AnalysisOnly.set`, then
   `SMC_Demo_AllTypes.set` once volume parameters are set).
6. For visual validation use *Visual mode* and confirm the drawn OB states differ for
   FRESH vs MITIGATED OBs, and that BOS/CHoCH appear only on closes.

`InpEnableTrading` defaults to **false**: the EA analyses and logs but sends no orders until it is
explicitly set to true *and* the configuration validates.

## 6. Logs and artefacts

Written under the terminal's `MQL5/Files/SMC/`:

| File | Content |
|---|---|
| `log_<date>.tsv` | General structured log |
| `signals_<date>.tsv` | Every evaluated setup: symbol, strategy, bias, POI/OB/liquidity ids, sweep/BOS/FVG flags, session, risk %, state, decision, rejection reason |
| `journal_<date>.tsv` | Campaign/execution events (open, scale-in, modify, close) |
| `recovery_<magic>.dat` | Persisted campaigns, OB mitigation, scale-in markers |
| `id_state.dat`, `signal_keys.dat` | Monotonic ids and duplicate-signal keys |

## 7. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Compile "file not found" for `SMC/...` | Run `./tools/mql_sync.sh` first. |
| MetaEditor exits with no `.ex5`, no log | Compile path contains a space — use `tools/mql_compile.sh` (drive `T:`). |
| Tester says "account is not specified" | The `[Common] Login=` in the generated ini must be a real saved account. |
| Tester says "cannot load …ex5" | The EA was not compiled (or was compiled after the run started). Compile, then run. |
| EA loads but does nothing | `InpEnableTrading=false`, or configuration validation failed — check the Experts journal and `MQL5/Files/SMC/log_*.tsv`. |
| Type 3 never trades | Volume parameters are unset by design. Set all four and re-validate. |
