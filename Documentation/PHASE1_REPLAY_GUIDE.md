# Phase 1C — Deterministic Historical Bar Replay Engine

**Purpose:** replay the EA's **signal lifecycle** bar by bar over historical closed candles so the
mechanical analysis can be inspected, audited and reproduced — without a broker.

**The replay engine is analysis only. It never sends an order, never sizes a position, and makes no
profitability claim.** It does not import the execution, risk or position-management modules.

---

## 0. THE REPOSITORY SHIPS NO MARKET DATA

There is **no market data in this repository**, and none is generated, downloaded or embedded by any
of these files. Every CSV must come from the user's own terminal (see §2). The unit tests build
**synthetic fixtures** in memory/temporarily on disk and label them as fixtures — those files are
deleted by the tests and are never presented as market data.

The verification run recorded under `build/replay/` used a **synthetic sawtooth fixture** (kept in
`build/replay/_fixtures/` with a README saying exactly that). It is a test artefact, not market data.

---

## 1. Scope

| In scope | Out of scope (deliberately) |
|---|---|
| Closed-bar loading + strict validation | Broker fills / order execution |
| Chronological, one-bar-at-a-time replay | Spread/slippage modelling beyond the recorded `spread` column |
| Per-symbol structure, liquidity, OB/POI state | Position management (break-even, partials, trailing) |
| Strategy state machine + signal/rejection records | Risk sizing, campaign P/L, equity curve |
| Determinism fingerprint | Profitability of any kind |
| Session window gating | News / commission / swap |

`MQL5/Include/SMC/Replay/*` never includes `Execution/`, `Risk/` or `Analytics/`.

---

## 2. CSV format and how to obtain real data from your own terminal

### 2.1 Required file names

```
<SYMBOL>_<PERIOD>.csv     e.g.  EURUSD_M15.csv ,  EURUSD_M1.csv ,  XAUUSD_H4.csv
```

Files are looked up in the **input directory** (`InpInputDir`, ini key `input_dir`, default
`SMC\replay`) in this order:

1. the terminal/agent sandbox: `MQL5\Files\SMC\replay\` (tester runs use their sandbox copy),
2. the shared **Common** folder:
   `<terminal_data>\..\Terminal\Common\Files\SMC\replay\` (this is what an offline tester run sees).

The replay needs **two** series per symbol: the setup timeframe (`setupTf`, default M15) and the
execution timeframe (`execTf`, default M1).

### 2.2 Exact CSV layout

| Column | Type | Validation |
|---|---|---|
| `time` | `YYYY.MM.DD HH:MM` or `YYYY.MM.DD HH:MM:SS` or `YYYY-MM-DD HH:MM[:SS]` or **Unix epoch seconds** | must be strictly increasing |
| `open`,`high`,`low`,`close` | decimal number | `> 0`, `high >= low`, `low <= open/close <= high` |
| `tick_volume` | integer | `>= 0` |
| `spread` | integer (points) | `>= 0` |

* First line is the header, exactly: `time,open,high,low,close,tick_volume,spread`
* Blank lines are ignored. Any other structural error **rejects the whole file** and the error names
  the offending **line number** — replay never silently patches data.
* The timestamp format is taken literally (it is not converted from another zone). Use the same
  clock convention for every file of a run.
* Price precision (digits) is derived from the text of the prices; it only drives the EXPERIMENTAL
  equal-high/low tolerance and display formatting.

### 2.3 Exporting real bars from your terminal

MT5 can export the bars of the current chart:

1. Open the symbol/timeframe chart (e.g. EURUSD M15).
2. Scroll left to load the history you need.
3. Right-click the chart → **Save As…** → choose a `.csv` file.
4. MT5 writes a tab-separated file whose header is
   `<DATE> <TIME> <OPEN> <HIGH> <LOW> <CLOSE> <TICKVOL> <VOL> <SPREAD>`.

Convert it to the replay format (the repository deliberately does **not** ship the data or a
pre-made converter binary). One documented example with standard shell tools:

```bash
# input:  MT5 chart export (tab separated, <DATE> <TIME> <OPEN> <HIGH> <LOW> <CLOSE> <TICKVOL> <VOL> <SPREAD>)
# output: replay CSV (time,open,high,low,close,tick_volume,spread)
awk -F'\t' 'BEGIN{OFS=","; print "time,open,high,low,close,tick_volume,spread"}
            NR>1 && NF>=8 { print $1" "$2, $3,$4,$5,$6,$7,$9 }' EURUSD_M15.raw.csv > EURUSD_M15.csv
```

Repeat for the execution timeframe (M1). Then place both files under
`MQL5\Files\SMC\replay\` (chart runs) or
`…\Terminal\Common\Files\SMC\replay\` (offline tester runs).

> MT5 chart exports are limited to the bars the chart has loaded. Load the history first; otherwise
> the replay honestly reports `REPLAY_HISTORY_SHORT`.

### 2.4 Derived higher timeframes (documented transformation)

The strategy needs an **external (HTF) bias** and a **previous-day** level. The CSV contract has only
the setup and execution series, so replay derives them deterministically by aggregating the setup
timeframe:

* `biasTf` (default **H4**) → external structure / HTF bias,
* **D1** → previous-day high/low liquidity levels.

A derived bar is only exposed **after its bucket is complete** (`bucket_start + PeriodSeconds <= T`),
so the derived series can never contain future information. The aggregate is built from the exact
setup bars (`open` = first, `close` = last, `high`/`low` = extremes, `tick_volume` = sum).
These are **derived bars, not broker H4/D1 data**; the summary lists them as such.

---

## 3. Configuration reference

### 3.1 `SReplayConfig` (MQL5/Include/SMC/Replay/ReplayConfig.mqh)

| Field | Default | Meaning |
|---|---|---|
| `symbols[]`, `symbolCount` | – | 1..8 distinct symbol names |
| `setupTf` | M15 | setup timeframe (analysis, OB/FVG/liquidity) |
| `execTf` | M1 | execution timeframe (sweep/CHoCH/OB retest) |
| `from`, `to` | 0 (unbounded) | simulated window; bars **before** `from` are warm-up context only |
| `requireVolumeConfig` | `true` | Type 3 fails closed without a valid volume config (rejects `VOLUME_CONFIGURATION_INVALID`); `false` skips Type 3 entirely |
| `maxBars` | 0 | max setup bars replayed **per symbol** inside the window (0 = all) |
| `outputDir` | `SMC\replay` | artefact folder (`MQL5/Files/...` or Common) |
| `source` | CSV | `REPLAY_SOURCE_CSV_FILE` or `REPLAY_SOURCE_TESTER_HISTORY` |
| `inputDir` | `SMC\replay` | CSV folder |
| `biasTf` | H4 | derived external-structure timeframe |
| `useCommonFolder` | true | resolve inputs in Common/Files too |
| `writeCommonFolder` | true | mirror artefacts to Common/Files |
| `enableType1/2/3` | true | which sequences to evaluate |
| `tickVolumeLookback`, `relativeVolumeThreshold`, `minimumVolumeSamples`, `volumeAverageMethod` | **unset (0)** | Type 3 tick-volume proxy. There is deliberately **no default threshold** (spec §1.6) |
| `obExpiryBars`, `setupMaxAgeBars`, `maxBarsForRetest`, `fvgMaxAgeBars`, `inducementEqualityTolerancePoints` | 200/50/10/200/2.0 | zone/setup engineering parameters |
| `allowExperimentalEqualityLiquidity` | false | EXPERIMENTAL equal-high/low detector (opt-in only) |
| `riskPercent` | 1.0 | label written into signal records only (nothing is sized) |
| `minSetupBars`, `minExecBars` | 30/30 | warm-up requirement before the first simulated bar |

`SMCReplayConfigValidate()` is the single fail-closed gate: empty/duplicate symbol list, unknown or
`PERIOD_CURRENT` timeframe, `from >= to`, empty folder, negative limits or a risk out of range all
return `false` with a precise `REPLAY_CONFIG_INVALID: …` reason.

### 3.2 Runner inputs (`SMC_ReplayRunner.mq5`)

`InpUseIniFile`, `InpIniFile`, `InpSource`, `InpSymbolsCsv`, `InpSetupTf`, `InpExecTf`, `InpBiasTf`,
`InpFrom`, `InpTo`, `InpMaxBars`, `InpRequireVolumeConfig`, `InpInputDir`, `InpOutputDir`,
`InpUseCommonFolder`, `InpWriteCommonFolder`, `InpEnableType1/2/3`, `InpTickVolumeLookback`,
`InpRelativeVolumeThreshold`, `InpMinimumVolumeSamples`, `InpVolumeAvgMethod` (`SMA|EMA|MEDIAN`),
`InpAllowExperimentalEqualityLiquidity`, `InpMinSetupBars`, `InpMinExecBars`,
`InpHaltAfterReplay`, `InpReportFile`.

### 3.3 `replay.ini` (used when `InpUseIniFile=true`)

`key=value`, `#`/`;` comments and `[section]` lines ignored. Looked up in `MQL5\Files` then Common.

```ini
[replay]
source=CSV
symbols=EURUSD,XAUUSD
setup_tf=M15
exec_tf=M1
bias_tf=H4
from=2024.01.02 00:00
to=2024.01.10 00:00
max_bars=0
require_volume_config=true
input_dir=SMC\replay
output_dir=SMC\replay
use_common_folder=true
write_common_folder=true
type1=true
type2=true
type3=true
tick_volume_lookback=20
relative_volume_threshold=1.5
minimum_volume_samples=20
volume_avg_method=SMA
allow_experimental_equality_liquidity=false
min_setup_bars=30
min_exec_bars=30
```

---

## 4. How to run

### 4.1 Strategy Tester (offline, Model=3 "Math calculations")

```bash
cd /Users/aungkyaw/workspace/trade
./tools/mql_sync.sh
./tools/mql_compile.sh "$MT5_MQL5/Experts/SMC/Replay/SMC_ReplayRunner.mq5"
./tools/mql_run_tester.sh 'SMC\Replay\SMC_ReplayRunner' smc_replay_report.txt 300 EURUSD M15 3
```

The CSVs must be in `…/Terminal/Common/Files/SMC/replay/` for an offline tester run.
The EA does the whole replay in `OnInit()` and returns `INIT_FAILED`, so the tester terminates
immediately after the run (the same trick as the unit-test runner). Exit code 0 from the tool means
the report was produced; **inspect the report**, not just the exit code.

The report (`smc_replay_report.txt` in Common/Files, copied to `build/tester/`) contains the
config, the counts, the data ranges, the fingerprints and the result line.

### 4.2 Manually from a chart (tester-history or CSV mode)

Attach `SMC_ReplayRunner` to a chart. Use either

* `InpSource=REPLAY_SOURCE_TESTER_HISTORY` → the runner reads **closed** bars with `CopyRates()` from
  the terminal that is running it, or
* `InpSource=REPLAY_SOURCE_CSV_FILE` with `InpInputDir` pointing at your CSVs.

Set `InpHaltAfterReplay=false` to keep the EA loaded after the replay (the outputs are written in
`OnInit`). Artefacts land in `MQL5/Files/SMC/replay/` (and in Common/Files if enabled).

### 4.3 Preset

`MQL5/Presets/SMC_Replay.set` mirrors the input defaults; load it in the Strategy Tester.

---

## 5. Output files

All files are **tab separated**, `FILE_TXT|FILE_ANSI`, with a header row. Free text is sanitised
(tabs/newlines replaced) so the column count is stable. Default folder `SMC\replay`.

### 5.1 `signals.tsv` — one row per **approved** signal

```
signalId  symbol  timeframe  time  strategy  side  htfBias  structureId  poiId  liquidityId
obId  sweep  bos  choch  fvg  obFresh  state  decision  reason  note
```

`signalId` is a **local monotonic counter** starting at 1 for every run (never a persisted id, so
two identical runs produce identical files). `time` is the **simulated** bar-closed time
(setup bar open time + `PeriodSeconds(setupTf)`). `decision` is `APPROVED`; rejections live in
`rejections.tsv`.

### 5.2 `state_transitions.tsv` — every strategy + campaign state transition

```
symbol  time  strategy  fromState  toState  precondition  output
```

Strategy rows use `strategy=TYPE_1_CONSERVATIVE|TYPE_2_SCALING|TYPE_3_LIQUIDITY_HUNT`; campaign rows
use `strategy=CAMPAIGN` with campaign states. Transitions go through the real
`CStrategyStateMachine` / `CCampaignStateMachine` legal-transition tables — an illegal transition is
refused, never recorded as applied.

Campaign modelling is deliberately minimal: replay records only the **campaign identity** that a
signal approval implies (`NONE -> INITIAL_ENTRY`, note "analysis-only approval: no order was sent").
There are no fills, so no scaling/protected/closing transitions are invented.

### 5.3 `rejections.tsv` — every **actionable** rejection

```
symbol  time  strategy  side  reason  note
```

Transient "still waiting" conditions (`sig.waiting==true`, e.g. `WAITING_FOR_RETEST`) are **not**
recorded, exactly like the live runtime's `LogReject`. Every hard refusal (fail-closed
config gates, expired setups, invalid OB, duplicate signal, …) is recorded with the contract reason
code from `Core/EnumText.mqh` (e.g. `NO_HTF_BIAS`, `VOLUME_CONFIGURATION_INVALID`,
`OB_ALREADY_MITIGATED`).

### 5.4 `summary.txt`

Config, counts, per-symbol data ranges and sources, window sizes, duplicate/look-ahead counters, the
volume-config state, and the **determinism fingerprint block**:

```
determinism_fingerprint_algorithm=FNV-1a-32 over TSV data lines (header excluded)
determinism_hash_inputs=signals.tsv data lines; state_transitions.tsv data lines; rejections.tsv data lines
fingerprint_signals=…
fingerprint_transitions=…
fingerprint_rejections=…
fingerprint_composite=…
```

---

## 6. Determinism and reproducibility

* No randomness, no `TimeCurrent()`, no account/broker state in any decision or identifier.
* Bars are fed strictly in time order; at simulated time `T` only bars with
  `bar.time + PeriodSeconds(tf) <= T` are visible. All access goes through
  `CReplayBarGuard`, which refuses — and **counts** — any read of a bar that closes after `T`.
  The summary prints `futureBarReadAttempts`; a correct run reports `0`.
* Signal ids are local and monotonic; the merged symbol timeline is sorted and de-duplicated.
* **Same input ⇒ byte-identical output.** Verified by running the tester twice and comparing. The
two captured runs are kept under `build/replay/run1/` and `build/replay/run2/`: `signals.tsv`,
`state_transitions.tsv`, `rejections.tsv`, `summary.txt` and the report are byte-identical
(`cmp` clean; `summary.txt` = 1 761 B, `rejections.tsv` = 57 846 B, `state_transitions.tsv` = 153 B).

```bash
shasum -a 256 build/replay/run1/* build/replay/run2/*
# every file must match byte for byte
```

The fingerprints are an integrity check (FNV-1a-32), not a security primitive.

**Caveat:** CSV mode is byte-reproducible. `REPLAY_SOURCE_TESTER_HISTORY` mode is convenient but
depends on the terminal's cached history and `TimeCurrent()`, so it is **not** guaranteed
reproducible across machines/terminals. Use CSV mode for any audit.

---

## 7. Limitations (read before interpreting results)

1. **Signal lifecycle only.** No fills, no exit management, no equity curve, no profitability. An
   approved signal means "every mechanical gate passed at this bar", nothing more.
2. **No session gating.** The live runtime applies a London/New York session gate before execution;
   replay does not model session windows (the `from`/`to` window defines the replay period). Signal
   records carry `session=OFF`.
3. **No risk/portfolio gates.** Risk sizing, portfolio caps, daily-loss limits and
   `RECOVERY_REQUIRED` are runtime execution concerns and are not replayed.
4. **No spread/slippage model beyond the `spread` column.** The column is loaded and validated but
   does not gate entries in replay.
5. **Derived HTF bars.** The external bias and previous-day levels are aggregated from `setupTf`
   (§2.4). They are deterministic but are not broker H4/D1 bars; a user who wants true HTF data must
   extend the loader (out of Phase 1C scope).
6. **No cross-symbol time alignment is assumed.** Symbols keep their own timestamps; the engine
   merges them into one chronological event list and only evaluates a symbol when one of *its* setup
   bars closes. A symbol with missing timestamps simply contributes fewer events.
7. **Multi-symbol state is isolated** (`CSymbolContext` per symbol): a break or a campaign on one
   symbol can never change another symbol's analysis.
8. **Fidelity boundary — important.** The three entry sequences are executed by a **replay-side port**
   inside `ReplayEngine.mqh`. The live strategy classes read bars through
   `CSymbolContext::data` (a broker-backed `CopyRates()` cache) and cannot be fed from a CSV without
   modifying `MarketData.mqh`, which Phase 1C is not allowed to touch. The port reuses the same
   detectors, helpers, state machines, engineering parameters and rejection codes, so it is
   structurally identical — **but it is a copy**. Whenever `Type1Conservative.mqh`,
   `Type2Scaling.mqh` or `Type3LiquidityHunt.mqh` changes, the port must be re-synced, and parity
   should be re-checked.
9. **`requireVolumeConfig` is fail-closed.** With no explicit `TickVolumeLookback` /
   `MinimumVolumeSamples` / `RelativeVolumeThreshold`, Type 3 rejects every setup with
   `VOLUME_CONFIGURATION_INVALID` (spec §1.6: no invented default threshold). That is intended.
10. **The engine does not repair data.** A malformed CSV is rejected as a whole, with the line number.

### 7.1 Parity note — production fixes mirrored by the replay port

The replay port is a **copy** of the live sequences. It has been re-synced with the production
Phase-1 fixes that landed while Phase 1C was being built:

| Production fix | Where (production) | Mirrored in `ReplayEngine.mqh` |
|---|---|---|
| **M1 OB mitigation consumed AFTER the strategy evaluations** (retest bar no longer pre-mitigates the OB; once per closed bar) | `Expert/Runtime.mqh` `ProcessSymbol` | mitigation pass moved after `EvaluateSymbol`; each closed M1 bar is consumed exactly once, in order, with the bar that closes at the evaluation instant consumed after the strategies |
| **Type 1 sweep window (F2)** — the sweep bar must reference an already-confirmed pivot, bounded by setup age | `Strategies/Type1Conservative.mqh` | same window arithmetic |
| **Type 2 degenerate-OB / displacement guards (F5)** + setup-age expiry | `Strategies/Type2Scaling.mqh` | same guards |
| **Type 3 confirm-bar entry trigger (P1-08 + replay finding)** — compares against the latest **closed M15 hunt bar** (`hunt.sweptTime == m15[n15-1].time`), requires the confirming close beyond the level, and transitions to `ENTRY_CONFIRMATION` **only after** the trigger fires (so a miss stays re-evaluable) | `Strategies/Type3LiquidityHunt.mqh` | same code shape, marked `LEAD-SPECIFIED PHASE 1 FIX` |
| **Campaign-consistency gates F9/F8** (campaign found / recovery / side match / scaling blocked) | `Expert/Runtime.mqh` `HandleSignal` | **NOT mirrored**: replay has no risk engine or live campaign book. Replay records only the campaign *identity* a signal implies; see the limitations in §7. |

**Parity must be re-checked whenever `Runtime.mqh` or any `Strategies/*.mqh` file changes.** The port
cannot be mechanically guaranteed to track those files (it exists because the strategy classes read
bars through a broker-backed cache that cannot be fed from a CSV). Re-read the changed file, update
`ReplayEngine.mqh`, and re-run the RP suite.

### 7.2 Approval reachability after the Phase-1 fixes (honest status)

The verification fixture produces **0 approved signals**, 367 recorded rejections and **1** state
transition (`TYPE_1_CONSERVATIVE IDLE -> HTF_CONTEXT_READY, bias=BULLISH, side=BUY` at
2024.01.03 08:00; 127 Type-1 rejections are `NO_HTF_BIAS` before the derived H4 structure resolved,
and all 240 Type-3 entries are `VOLUME_CONFIGURATION_INVALID` because the verification run
deliberately leaves the volume parameters unset). The fixtures were deliberately **not** tuned to
force an approval.

* **Type 1 / Type 2 — structural blocker removed.** The runtime now consumes the M1 mitigation pass
  *after* the strategy evaluations, so the retest bar is evaluated while the OB is still `OB_FRESH`
  and the mitigation is applied afterwards. Replay mirrors that order. No fixture demonstrates an
  approval because none reaches the full Type-1 chain (M15 OB + BOS + FVG + swept liquidity -> POI
  test/react -> previous-swing sweep -> breakout -> M1 OB -> retest). The fixture's chain stops at
  "no qualifying M15 POI" (`WAITING_FOR_PRICE` never entered).
* **Type 3 — both blockers removed; structurally reachable, not demonstrated.** The applied fix
  (a) compares `hunt.sweptTime` with the latest **closed M15 bar** (`m15[n15-1].time`) instead of an
  M1 bar-open time, and (b) defers `LIQUIDITY_CONFIRMED -> ENTRY_CONFIRMATION` until the trigger
  fires, so a miss stays re-evaluable. On the bar where a hunt is detected, the M1 close is the
  confirming close and lies beyond the level by the sweep definition, so `onConfirmBar && closeBeyond`
  can be true. **No fixture reaches that point**: the chain stops one link earlier at
  "no hunted CONFIRMED inducement liquidity" — the synthetic series produces no inducement level
  (`CInducementDetector` needs unbroken internal structure levels) and the EXPERIMENTAL equal-high/low
  detector requires two consecutive same-type pivots, which an alternating zigzag does not produce.
  Reaching an approval would require a deliberately crafted inducement-sweep fixture; that is
  intentionally **not** done here, because such a fixture would test the fixture, not the engine.

Both fixes are ported faithfully; replay still never sends an order, never invents a volume threshold
and never claims market data.

## 8. Tests (`MQL5/Tests/Unit/Test_Replay.mqh`)

`RunReplayTests(CSMCTestRunner &t)` — broker-free, deterministic, synthetic fixtures only.
The lead adds it to the main unit-test runner; it does not live in the main runner EA.

| Test | Asserts |
|---|---|
| RP-001 | strict chronological processing, one bar per step, every timeline bar once |
| RP-002 | two independent runs ⇒ identical counts, summary and fingerprints |
| RP-003 | guard refuses future bars and counts them; engine run reports 0 attempts |
| RP-004 | Type-3 context state started at bar N is still live at bar N+8; one transition recorded |
| RP-005 | symbols with +5 min offset timestamps interleave correctly, per-symbol order preserved |
| RP-006 | short history / missing CSV refuse with `REPLAY_HISTORY_SHORT` / `REPLAY_DATA_MISSING` |
| RP-007 | re-feeding a bar is a no-op that the engine reports (`duplicateStepRejections=1`) |
| RP-008 | out-of-order, duplicate timestamp, `high<low`, `close>high`, negative volume each rejected with the line number; a valid ISO+epoch file loads |
| RP-009 | invalid volume config ⇒ `VOLUME_CONFIGURATION_INVALID`, zero Type-3 signals |
| RP-010 | exporter writes the contracted headers, exactly one line per record, 20/7/6 columns, identical bytes on re-export, sanitised free text |

Verification result of this Phase 1C delivery: **128 assertions, 128 passed, 0 failed** inside the
Strategy Tester (Model=3), report `build/tester/smc_replay_unit_report.txt`. The header was also
compiled together with every existing unit-test suite (integration probe) with 0 errors and
0 warnings, so adding `RunReplayTests(t)` to the main runner is a one-line change for the lead.

---

## 9. Troubleshooting

| Symptom | Cause / fix |
|---|---|
| `REPLAY_DATA_MISSING` | CSV name/path wrong, or the file is in the wrong Files folder (tester runs read Common/Files). |
| `REPLAY_CONFIG_INVALID` | See the reason: empty/duplicate symbol, bad timeframe (`PERIOD_CURRENT`), `from >= to`, empty folder, invalid numeric range. |
| `REPLAY_HISTORY_SHORT` | Not enough closed bars before the first simulated bar. Lower `minSetupBars`/`minExecBars`, move `from` later, or export more history. |
| Type 3 always `VOLUME_CONFIGURATION_INVALID` | Set `InpTickVolumeLookback`, `InpMinimumVolumeSamples`, `InpRelativeVolumeThreshold` (spec §1.6 requires explicit values). |
| `signals.tsv` has only a header | No sequence completed (see §7.1). Check `rejections.tsv` for the contract reason. Also open `summary.txt` for counts and hashes. |
| Tester run "fails" | Expected: the runner returns `INIT_FAILED` after writing the report; read `smc_replay_report.txt`. |
