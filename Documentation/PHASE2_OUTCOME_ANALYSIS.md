# PHASE 2F — Post-Signal Outcome Analysis

**Status: DRAFT — awaiting lead review.**
Owned by the Phase 2F workstream. Implements the outcome layer only; it is
deliberately separate from the signal detector and from Phase 2A data intake.

| Item | Value |
|---|---|
| Analysis tool | `tools/phase2/outcome_study.py` |
| Self-tests | `tools/phase2/test_outcome_study.py` (60 synthetic-data cases) |
| Generated table | `build/phase2/outcomes.tsv` |
| Generated report | `build/phase2/outcome_report.txt` |
| This document | `Documentation/PHASE2_OUTCOME_ANALYSIS.md` |
| Inputs (owned elsewhere) | `build/phase2/signals.tsv`, `SMC/replay/<SYMBOL>_M1.csv` |
| Current real-data run | **executed — 1 approved signal, 1 `INVALID_REFERENCES` (geometry), no R statistics (see §11)** |

---

## 1. Purpose and scope

Phase 2 replays the SMC strategy over **real broker history** and emits the
signals the detector actually approved. Phase 2F answers one narrow question
about those signals:

> *After the approved entry reference, what happened next, under deliberately
> conservative assumptions?*

For every `decision=APPROVED` row it records the first structural event that
occurred — stop, target, an unresolvable same-bar ambiguity, or the end of the
configured horizon — plus the maximum favourable and adverse excursions reached
along the way. Results are expressed in price units and in **R multiples**.

The output is a set of *theoretical references*, not a trading result.

### 1.1 What this layer is NOT

This is **not a profitability backtest** and it is **not an execution model**.
It does not model order fills, spread, slippage, commission, swap, position
sizing, partial exits, break-even moves or trailing stops, and it computes **no
currency P&L anywhere**. Every R multiple it prints is theoretical and gross.

Signal counts, outcome-category counts and R distributions are **not
profitability claims**. A high `TARGET` count in this study says only that
price later reached the structural target before the structural stop under the
assumptions of §4. It says nothing about whether the strategy makes money.

---

## 2. Position in Phase 2

```
 Phase 2A data intake            Phase 2B/2C replay + detector
 (MQL5 export script)            (MQL5 ReplayEngine, unchanged)
        |                                  |
        | SMC/replay/<SYMBOL>_M1.csv       | build/phase2/signals.tsv
        v                                  v
   +-------------------------------------------------------+
   |  PHASE 2F  tools/phase2/outcome_study.py               |
   |  read-only: signals.tsv (APPROVED rows) + M1 candles   |
   |  no detector code, no state files, no rejection logs   |
   +-------------------------------------------------------+
                        |
                        v
        build/phase2/outcomes.tsv  +  build/phase2/outcome_report.txt
```

The tool is a standalone Python 3 CLI. It never imports MQL5 code, never re-runs
the detector, and never modifies any file it did not create. It does not read
`build/replay/**`, `build/phase1/**`, `MQL5/**` or any rejection log.

---

## 3. Inputs and contracts

### 3.1 Signals file — `build/phase2/signals.tsv`

Tab-separated, one header row, written by the Phase 2 replay engine. The full
Phase 2 header (exact order) is:

```
signalId symbol timeframe time strategy side htfBias structureId poiId
liquidityId obId sweep bos choch fvg obFresh state decision reason note session
entryPrice stopPrice targetPrice entryBarTime entryBarClose poiUpper poiLower
poiTime obTime obHigh obLow obState obTouchCount obMitigatedTime sweepTime
sweepLevel sweepKind bosLevel bosTime chochTime htfBiasTime
```

Columns this layer **requires** (a missing one is a fatal contract error,
exit code 5, never a silent skip):

| Column | Use |
|---|---|
| `signalId` | row identity and deterministic sort key |
| `symbol` | selects `SMC/replay/<SYMBOL>_M1.csv` |
| `strategy` | grouping (`TYPE_1_CONSERVATIVE`, `TYPE_2_SCALING`, `TYPE_3_LIQUIDITY_HUNT`) |
| `side` | `BUY` / `SELL` mirror logic |
| `session` | grouping (`LONDON`, `NEWYORK`, `OFF`); empty becomes `OFF` |
| `time` | decision time (M15 bar close); validated, used as context only |
| `entryBarTime` | open time of the M1 bar whose **close** is the entry reference |
| `entryPrice` | assumed entry reference (theoretical fill price) |
| `stopPrice` | defines R and the adverse trigger |
| `targetPrice` | structural target; `0` means the strategy defines none |

`entryBarClose` is optional. When present it is cross-checked against the M1
CSV bar close (same clock assumption) and any disagreement is reported as a
data-quality note; the CSV close remains authoritative. `time` is validated as
a timestamp but is not used for tracking (`entryBarTime` drives everything).

Only rows whose `decision` field is exactly `APPROVED` (trimmed,
case-insensitive) are analysed. Every other decision is counted and ignored.
Duplicate `signalId` values are counted and reported (each row still produces
its own outcome row, in source order). The tool refuses to guess at a different
signal format: a Phase 1 style header without
`entryPrice`/`stopPrice`/`targetPrice`/`entryBarTime` fails with exit code 5
and names the missing columns.

### 3.2 M1 candles — `SMC/replay/<SYMBOL>_M1.csv`

Comma-separated broker history, one header row:

```
time,open,high,low,close,tick_volume,spread
```

| Field | Format |
|---|---|
| `time` | `YYYY.MM.DD HH:MM` (broker **server** time, bar open time) |
| open/high/low/close | decimal with `.` separator, broker digits |
| tick_volume | integer |
| spread | integer, symbol points |

The loader validates the header, requires ascending unique timestamps, counts
(and drops) duplicate timestamps, and counts OHLC sanity anomalies. Missing
required columns are a fatal error (exit code 6). **No candle is ever
synthesised, adjusted, filled or re-timed by this layer.** If a series is
missing, the run fails (exit code 4) rather than producing results from
different data; `--skip-missing-data` is the only explicit opt-out and it marks
affected signals `INVALID_REFERENCES` instead of inventing prices.

**Broker symbol names are never renamed.** The signals' `symbol` field maps to
a file of the *same* name (`<symbol>_M1.csv`), tolerating case differences
only. Some brokers expose `XAUUSD` as `XAUUSDm`; if the exported CSV is
`XAUUSDm_M1.csv` then the signals' `symbol` field must be `XAUUSDm`, and this
document/report will show `XAUUSDm` as the symbol name. If a symbol has no
matching file, the run fails with exit code 4 and lists the `*_M1.csv` files
that do exist, including a broker-naming hint when a prefix match is found
(e.g. `XAUUSD` vs `XAUUSDm_M1.csv`). The tool never renames or edits a
market-data file; the analysis is re-run with the broker's exact name instead.

### 3.3 Clock assumption (asserted, not converted)

Signal timestamps and M1 CSV timestamps are **both broker-server time**, so the
two files are on the same clock and **no timezone or DST conversion is applied**
anywhere in this layer. The DST/session question is a replay concern; by the
time an approved signal exists, its `entryBarTime` already refers to a bar that
is present in the M1 CSV under the same clock. This assumption is restated in
every generated report (§reproducibility block).

### 3.4 Missing-input behaviour

| Situation | Behaviour |
|---|---|
| `signals.tsv` absent | fail, exit 3, no outputs written |
| signals header not the Phase 2 contract | fail, exit 5, names missing columns |
| an APPROVED symbol has no `<SYMBOL>_M1.csv` | fail, exit 4, names the expected path, no outputs |
| candle CSV malformed (header/order/number) | fail, exit 6 |
| zero APPROVED rows | valid run, exit 0; header-only `outcomes.tsv`; report states that no signals exist |

---

## 4. Method

### 4.1 Entry reference and the no-look-ahead rule

* The **entry reference** is the **close** of the M1 bar whose open time is
  `entryBarTime`. It is recorded as `entryTime = entryBarTime + 60 s`.
* Tracking starts at the **next** M1 bar (the bar starting at `entryBarTime +
  60 s`). The entry bar's own high and low happened *before* the assumed entry
  and are therefore **never** used for stop/target touches or for MFE/MAE.
* Only bars strictly after the entry bar are read. Appending or corrupting bars
  after an exit cannot change that signal's row — this is asserted by a
  self-test (`test_future_bars_after_exit_do_not_change_result`).

*Synthetic illustration of the timing convention (not market data):* if the
entry bar is the M1 bar opening at `09:00`, the entry reference is its `09:00`
close and the first tracked bar is the one opening at `09:01`.

### 4.2 Risk unit and validity

* `R = |entryPrice − stopPrice|`, in price units.
* A signal is `INVALID_REFERENCES` (listed, excluded from all R statistics)
  when: `stopPrice <= 0`; `R == 0` (stop equals entry); `entryPrice` is not
  finite; `targetPrice > 0` and equals the entry price; the entry bar is absent
  from the M1 series; or the stop/target geometry contradicts the side (for a
  `BUY`, stop not below entry or target not above entry — mirrored for `SELL`).
  Geometry is checked because a nonsensical R unit would make every derived
  statistic meaningless.
* `targetR = |targetPrice − entryPrice| / R` when `targetPrice > 0`, else blank.
  `targetPrice == 0` is normal (Type 2 scaling defines no structural target).

### 4.3 Walk-forward touch rules

Bars are walked forward one at a time inside the horizon. For each bar:

| Event | BUY | SELL |
|---|---|---|
| stop touched | `low <= stopPrice` | `high >= stopPrice` |
| target touched | `targetPrice > 0 and high >= targetPrice` | `targetPrice > 0 and low <= targetPrice` |

Only one side touched in the bar → that is the exit (`STOP` or `TARGET`).
Neither touched → continue. At the horizon boundary → `EXPIRED`.

### 4.4 Same-bar both-side touch ⇒ `AMBIGUOUS` (conservative policy)

If **both** the stop and the target lie inside the same M1 bar's range, the
intra-bar ordering is unknowable from M1 OHLC. The signal is classified
`AMBIGUOUS`:

* it is **never** counted as a `TARGET` (win) and **never** as a `STOP` (loss);
* it gets **no exit price** (blank field — no defensible number exists);
* it is counted separately in every table;
* its excursions are still reported, clipped at the protective levels.

This is the deliberate conservative choice: the favourable side is never
assumed to have printed first. The `AMBIGUOUS` count is also a direct measure
of the M1-granularity limitation (§8).

### 4.5 Gap handling

* **Gap through the stop.** If the bar opens beyond the stop (`BUY: open <
  stopPrice`, `SELL: open > stopPrice`) then the stop is the first price
  printed, so the exit is at the **bar open** — strictly worse than the stop —
  and `gapStop=true`. MAE for that bar uses the open, not the (better) stop.
* **Gap through the target.** If the bar opens beyond the target favourably, the
  exit is booked at **`targetPrice`**; the better open price is **not**
  claimed. `gapTarget=true`.

### 4.6 MFE / MAE definition

* `MFE` = maximum **favourable** excursion, `MAE` = maximum **adverse**
  excursion, measured from `entryPrice` using bar high/low of tracked bars
  only (entry bar excluded).
* They are stored twice: in price units (`mfePrice`, `maePrice`, both
  non-negative magnitudes) and divided by R (`mfeR`, `maeR`).
* Excursions are **clipped at the protective levels**, because a closed
  position is no longer exposed: for a `BUY`, MFE `<= targetPrice − entryPrice`
  and MAE `<= entryPrice − stopPrice`; mirrored for `SELL`. The one exception
  is a gap through the stop, where the true worse fill (the bar open) is used,
  so `maeR` can exceed `1.0`.
* For a `TARGET` exit, `mfeR` may equal `targetR`; for a `STOP` exit, `maeR`
  is normally exactly `1.0` (or worse after a gap). Excursions on `EXPIRED`
  rows are uncapped raw observations because no protective level was reached.

### 4.7 Horizon, expiry and censoring

* `--horizon-bars N` is the maximum number of M1 bars tracked after the entry
  bar. Default and primary reported view: **1440 bars (24 h)**.
* `--horizon-bars unlimited` tracks to the end of the available M1 data (it is
  supported for completeness; the 24 h view remains primary).
* Neither stop nor target inside the horizon → `EXPIRED`, marked at the **close
  of the last tracked bar**. `EXPIRED` rows are **censored observations**, not
  resolutions, and are reported separately from resolved exits in the
  distribution tables.
* If the data ends before the horizon, the row is still `EXPIRED` and the note
  says that the data (not the horizon) ran out.

### 4.8 Data gaps, duplicates and quality

* If M1 bars are missing immediately after the entry bar (weekend, rollover,
  data hole), tracking starts at the first available bar and the gap is noted.
  Moves inside the gap are not reconstructed and not claimed.
* Duplicate candle timestamps are counted and dropped (first occurrence wins);
  OHLC anomalies are counted; both counters appear in the generated report.
* If `entryPrice` differs from the entry bar's close by more than a relative
  epsilon, a note is attached — that is a detector/export data-quality signal,
  not a silent correction.

### 4.9 Determinism

The same inputs and the same arguments always produce **byte-identical**
`outcomes.tsv` and `outcome_report.txt`. There is no wall-clock timestamp,
random state or environment-dependent ordering in the outputs; rows are sorted
by `(symbol, entryTime, signalId numeric, source line)`. The report identifies
the exact inputs by **sha256** and the exact analysis tool by **sha256**, so a
run can be reproduced and its code version pinned. A self-test runs the whole
pipeline twice and compares bytes.

---

## 5. Outputs

### 5.1 `build/phase2/outcomes.tsv`

Tab-separated, one header row, one row per APPROVED signal (including invalid
ones), sorted by `symbol, entryTime, signalId`.

```
signalId symbol strategy side session entryTime entryPrice stopPrice targetPrice
riskR targetR exitType exitTime exitPrice barsToExit minutesToExit mfePrice
maePrice mfeR maeR gapStop gapTarget barsTracked notes
```

| Column | Meaning |
|---|---|
| `signalId`, `symbol`, `strategy`, `side`, `session` | copied from the signal (session empty → `OFF`) |
| `entryTime` | close time of the entry bar = `entryBarTime + 60 s` |
| `entryPrice` | assumed theoretical entry reference |
| `stopPrice`, `targetPrice` | copied from the signal (`0` = no structural target) |
| `riskR` | `|entry − stop|` in price units; blank if not computable |
| `targetR` | `|target − entry| / R`; blank when `targetPrice == 0` |
| `exitType` | `TARGET` \| `STOP` \| `AMBIGUOUS` \| `EXPIRED` \| `INVALID_REFERENCES` |
| `exitTime` | close time of the bar in which the event was observed (the latest instant the touch could have printed); horizon boundary for `EXPIRED`; blank for `INVALID` |
| `exitPrice` | `targetPrice` / `stopPrice` / bar open on a stop gap / last close on expiry; blank for `AMBIGUOUS` and `INVALID` |
| `barsToExit` | tracked bars walked until the exit; for `EXPIRED` equals `barsTracked`; blank for `INVALID` |
| `minutesToExit` | clock minutes from `entryTime` to `exitTime` (includes data gaps) |
| `mfePrice` / `maePrice` | max favourable / adverse excursion in price units, post-entry bars only (§4.6) |
| `mfeR` / `maeR` | the same excursions divided by R |
| `gapStop` / `gapTarget` | `true` when that gap rule fired |
| `barsTracked` | number of M1 bars examined (0 for `INVALID`) |
| `notes` | free text: ambiguity/gap/expiry explanation, data-quality flags (sanitised: no tabs or newlines) |

### 5.2 `build/phase2/outcome_report.txt`

Human-readable, deterministic, ASCII. Sections:

1. **Inputs and reproducibility** — exact paths, sha256 of `signals.tsv`, sha256
   and bar range of every M1 CSV used, horizon, entry/clock assumptions, the
   exact command to reproduce the run, plus signal-table structure counters.
2. **Signal counts** (APPROVED only) — totals by strategy, symbol, session, side.
3. **Outcome counts** — overall, by strategy, by symbol, by session; columns
   `TARGET / STOP / AMBIG / EXPIRED / INVALID / gapStop / gapTarget`; plus an
   `INVALID_REFERENCES` reason breakdown.
4. **Distribution statistics** — per scope (ALL, each strategy, each symbol,
   each session): MFE R, MAE R, `barsToExit` (resolved exits only),
   `barsTracked` (all valid, includes censored expiry), `minutesToExit`,
   `targetR` — each with **sample size n**, mean, median, min, max.
5. **Theoretical gross R at exit** — `TARGET` = `+targetR`, `STOP` =
   `−(exit move)/R` (normally −1, worse on a gap), `EXPIRED` marked to market
   at the horizon close; `AMBIGUOUS`/`INVALID` excluded. Explicitly labelled as
   R multiples only, not a P&L.
6. **Assumptions, conservatism and policy** — the full A1–A10 list, the
   AMBIGUOUS policy, and an explicit list of what is *not* modelled.
7. **Separation from the signal detector.**
8. **Limitations.**
9. **Artefacts** — output paths and row count.

---

## 6. What is not modelled (by design, not by omission)

* order fills, requotes, rejections, execution latency;
* spread, slippage, commission, swap, financing;
* position sizing, equity, margin, account currency, any currency P&L;
* partial exits, break-even, trailing stops, ATR targets, pyramiding;
* news/spread/weekend filters;
* detector state after the signal (the detector is never re-run);
* re-entry, hedging, netting, portfolio interaction.

Consequently: **gross theoretical R multiples overstate any realistic
result, and signal counts are not profitability claims.**

---

## 7. Separation from the signal detector

* The layer's only inputs are `build/phase2/signals.tsv` (APPROVED rows) and
  raw M1 candles. It reads no detector state files, no rejection logs, no MQL5
  sources, and it cannot influence signal generation.
* The detector decides **whether** a signal exists and **where** its entry
  reference, stop and target are. This layer never re-derives them and never
  "repairs" a signal; it only observes what price did afterwards.
* Because of that separation, an error in the detector's `entryPrice` /
  `entryBarTime` / stop / target propagates into this study unchanged. The
  entry-price-vs-entry-bar-close note exists to make such inconsistencies
  visible rather than silently adjusting them.

---

## 8. Limitations

| # | Limitation | Consequence |
|---|---|---|
| L1 | Theoretical entries: no fill modelling | real entries would differ in price and time |
| L2 | No costs anywhere | gross R multiples overstate any realistic result |
| L3 | M1 granularity: intra-bar order unknowable | captured by the `AMBIGUOUS` category; its count measures the exposure |
| L4 | Horizon choice is arbitrary | 24 h default; a longer horizon adds both information and exposure the strategy may never have intended |
| L5 | `EXPIRED` rows are censored | not resolutions; reported separately, never mixed into resolved-exit statistics |
| L6 | Outcomes are conditional on the detector's entry timing | says nothing about signals the detector never emitted |
| L7 | The signal file is taken as-is | a wrong `entryPrice`/`entryBarTime` produces a wrong outcome; mismatches are flagged in notes |
| L8 | No estimate of statistical significance | sample sizes are printed; these are descriptive statistics, not a hypothesis test |

---

## 9. Verification — self-tests

`tools/phase2/test_outcome_study.py` builds **only synthetic** fixtures in a
`tempfile.TemporaryDirectory` created at runtime (each temp dir carries a
`SYNTHETIC_DATA_NOT_MARKET_DATA.txt` marker). **No fixture is ever written into
`SMC/`, `build/`, or any repository data folder, and no real market data is
read.** Run with:

```
python tools/phase2/test_outcome_study.py
python tools/phase2/outcome_study.py --self-test
```

Current result: **60/60 tests pass** (60 run, 0 failures, 0 errors).

| Required coverage | Test(s) |
|---|---|
| target-first | `TestTargetFirst::test_target_hit_before_stop`, `test_exact_touch_counts_as_target_and_stop` |
| stop-first | `TestStopFirst::test_stop_hit_before_target`, `test_mae_clipped_at_stop_on_a_deep_wick` |
| same-candle both ⇒ `AMBIGUOUS` | `TestAmbiguous::test_same_bar_both_touched_is_ambiguous`, `test_ambiguous_is_not_counted_as_win` |
| gap through stop ⇒ exit at open | `TestGaps::test_buy_gap_through_stop_exits_at_open`, `test_sell_gap_through_stop_exits_at_open` |
| gap through target ⇒ target price only | `TestGaps::test_buy_gap_through_target_uses_target_price`, `test_sell_gap_through_target_uses_target_price` |
| `targetPrice == 0` ⇒ only stop/expiry | `TestNoStructuralTarget` (3 cases) |
| SELL side mirror | `TestSellMirror` (3 cases) |
| entry bar excluded (incl. wild entry bar) | `TestEntryBarExcluded` (2 cases) |
| no look-ahead (corrupt/removed future bars) | `TestNoLookAhead` (2 cases) |
| determinism (two runs byte-identical) | `TestDeterminism` (2 cases) |
| horizon expiry / unlimited / no bars | `TestHorizon` (4 cases) |
| `INVALID_REFERENCES` (stop ≤ 0, R = 0, missing entry bar, inconsistent geometry, target = entry) | `TestInvalidReferences` (8 cases) |
| signal contract (APPROVED filter, Phase 1 header rejection, session default, sorting, provenance, broker-name mapping, duplicates, entryBarClose) | `TestSignalContract` (11 cases) |
| candle contract (bad header, descending time, duplicates) | `TestCandleContract` (3 cases) |
| CLI exit codes and skip-missing-data | `TestCliExitCodes` (8 cases) |
| report statistics content (incl. full research universe with zero rows, both M1 sha256 fingerprints, the "WHY THIS SIGNAL HAS NO R STATISTICS" section and the no-inference statement) | `TestStatisticsHelpers` |

Exact expected TSV rows (all 23 deterministic fields) are asserted for
target-first, stop-first, ambiguous, gap-stop, no-target and expiry scenarios.

---

## 10. Reproducibility

### 10.1 Command

```
python tools/phase2/outcome_study.py \
    --signals build/phase2/signals.tsv \
    --data-dir SMC/replay \
    --out-dir build/phase2 \
    --horizon-bars 1440
```

Use the bundled Python (pandas/numpy available):
`C:\Users\akksy\.dsh\dsh-runtimes\dsh-primary-runtime\dependencies\python\python.exe`.
The tool itself only needs the Python standard library.

### 10.2 Exit codes

| Code | Meaning |
|---|---|
| 0 | success (outputs written; zero approved signals is a valid run) |
| 2 | usage error (bad/negative horizon, bad arguments) |
| 3 | signals file missing/unreadable |
| 4 | M1 candle data missing for an approved-signal symbol (or data dir absent) |
| 5 | signals file contract error (header/field/time/value) |
| 6 | M1 candle CSV parse/contract error |
| 7 | unexpected internal error |

### 10.3 Pinning a run

Every generated report embeds:

* absolute path + sha256 of `signals.tsv`;
* absolute path + sha256 + bar count + first/last timestamp of every M1 CSV used;
* absolute path + sha256 of `outcome_study.py`;
* the horizon setting and the entry/clock assumptions;
* the exact command line that reproduces the run.

That package of facts is what makes the run verifiable; a report whose sha256
does not match the current inputs is stale by definition.

---

## 11. Official real-data run — executed

**Status: executed on real broker history, on the official Phase 2 inputs.
The run contains exactly one APPROVED signal, and that signal is
`INVALID_REFERENCES` because its emitted target sits on the wrong side of its
entry. The outcome layer therefore publishes no R statistics for this run.
One theoretical signal cannot support any statistical conclusion about the
strategy, its edge, or its profitability. Nothing was substituted,
re-interpreted or repaired; the row is listed, flagged and excluded from all R
aggregates, exactly as the contract requires.**

### 11.1 Inputs used (official paths)

| Input | Fingerprint / facts |
|---|---|
| signals file | `build/phase2/signals.tsv` (engine-written, official faithful run `A_faithful`; not edited by this workstream) |
| signals sha256 | `4dd552bce0b83f48f34ba91157c59608ff1b700279d9f9a3c525196e3e89719a` |
| signals content | 2 lines: the exact 42-column Phase 2 header + **1** `decision=APPROVED` row |
| `SMC/replay/XAUUSD_M1.csv` | 223 547 bars, 2026.04.26 22:02 → 2026.12.09 23:59, 0 duplicate timestamps, 0 OHLC anomalies, sha256 `63f66d8884079d3581e5a262644bc0ff7ad2b8b3f31d4bdeb08838873c091cdd` |
| `SMC/replay/EURUSD_M1.csv` | 234 216 bars, 2026.04.26 21:06 → 2026.12.09 23:59, sha256 `4a7779acdb18ff18f946e4af10f714a6bb9634a4f46eeadd282f5a4c690dd14e` (present and fingerprinted; not loaded because the official run approved no EURUSD signal) |
| horizon | 1440 M1 bars (24 h) |
| analysis tool sha256 | `7219aeb3851a39d1aadfb33be90f87e545c782e402932c80cff1c758f1b9ba47` |
| generated table | `build/phase2/outcomes.tsv`, sha256 `594dff1b673eb59ed16407a399e4bca197e8db6fe182e679d519e297f40ebf9b` |
| generated report | `build/phase2/outcome_report.txt`, sha256 `149e6f3e2595181f8b05bb0354e62a424dc6f081785f4a86e0a462a2e9819201` |

Both M1 files match the Phase 2A export's own `export_metadata.tsv` sha256
exactly (`STATUS=COMPLETE`, `exported_series=8`, `missing_series=0`). The
official replay run is `A_faithful` from the production-path engine
(`phase=2`, `rearmAfterTerminalState=false`, window 2026.06.10 00:00 →
2026.12.10 00:00, symbols XAUUSD,EURUSD, `type1=on type2=on type3=off`, session
gate ON, real H4/D1, `signalsApproved=1`, `rejectionsRecorded=2`,
`stateTransitions=17`, `futureBarReadAttempts=0`, `result=RUN_OK`).

The run's `B_rearm` variant directory exists beside it but is **not** the
official run and is not used here; only the engine-written `build/phase2/`
artefacts of `A_faithful` are inputs to this layer. The outcome layer performs
no copying and no edits of those files.

### 11.2 Clock assumption verified on real data

The approved signal's entry bar (`XAUUSD`, `entryBarTime = 2026.06.10 15:47`)
exists in `XAUUSD_M1.csv` with OHLC `4129.27 / 4130.263 / 4116.93 / 4121.576`,
i.e. its **close equals `entryPrice` and `entryBarClose` (4121.576) exactly**.
The CSV bar and the signal refer to the same instant on the same broker clock;
no timezone or DST conversion was needed or applied. This is the direct
real-data confirmation of the assumption stated in §3.3.

### 11.3 Command executed (official)

```
python tools/phase2/outcome_study.py \
    --signals build/phase2/signals.tsv \
    --data-dir SMC/replay \
    --out-dir build/phase2 \
    --horizon-bars 1440
```

Both output files were regenerated twice and compared byte-for-byte:
identical (`outcomes.tsv` and `outcome_report.txt` are deterministic).

### 11.4 Results (official run)

Signal counts (`decision=APPROVED` only): **1 approved signal**
(1 × `TYPE_1_CONSERVATIVE`, 1 × XAUUSD, 1 × NEWYORK, 1 × SELL;
0 × EURUSD, 0 × `TYPE_2_SCALING`, 0 × `TYPE_3_LIQUIDITY_HUNT`,
0 × LONDON, 0 × OFF).

Outcome counts (overall):

| TARGET | STOP | AMBIGUOUS | EXPIRED | INVALID_REFERENCES | gapStop | gapTarget |
|---|---|---|---|---|---|---|
| 0 | 0 | 0 | 0 | **1** | 0 | 0 |

`INVALID_REFERENCES` breakdown: `GEOMETRY_INCONSISTENT` = 1 (excluded from
every R statistic; `riskR`/`targetR` blank; `barsTracked = 0`).

The single row in `build/phase2/outcomes.tsv`:

```
1  XAUUSD  TYPE_1_CONSERVATIVE  SELL  NEWYORK  2026.06.10 15:48
   entryPrice=4121.576  stopPrice=4130.985  targetPrice=4173.68
   exitType=INVALID_REFERENCES  gapStop=false  gapTarget=false  barsTracked=0
   note: SELL targetPrice 4173.68 is not below entryPrice 4121.576
```

Distribution statistics: **n = 0 for every statistic** (MFE R, MAE R,
`barsToExit`, `barsTracked`, `minutesToExit`, `targetR`), because the only row
is invalid by construction. No R multiple is claimed anywhere. `n` is printed
with every statistic in the generated report; with `approved=1, valid=0,
resolved=0` the report explicitly states that no statistical inference of any
kind is possible from this sample.

### 11.5 Why the single approved signal has no R statistics

The signal is a SELL with `stopPrice = 4130.985 > entryPrice = 4121.576`
(correct stop side) but `targetPrice = 4173.68 > entryPrice` (wrong target
side). `targetPrice` equals `poiLower`; the referenced POI is
4173.68–4186.372, entirely above the entry, and the M1 order block used for the
retest (4126.088–4130.985) is also above the entry. A SELL's structural profit
target must be **below** its entry, so under the outcome contract this
reference set is unusable: it is listed, flagged
`GEOMETRY_INCONSISTENT`, and excluded from every R statistic.

This is treated as a **defect of the emitted reference set**, reported as such
(equivalent in intent to a `TARGET_REFERENCE_ON_WRONG_SIDE` finding) and
deliberately **not** fixed or reinterpreted by this workstream — no engine
change is proposed here. The outcome layer only reports that the references
cannot describe a reward-to-risk outcome; it never substitutes a target, never
flips a side, and never assumes the favourable ordering.

For completeness, the price path that followed is **not** reported as a win:
over the next 1440 M1 bars the range was high 4135.245 / low 4023.773, but with
the emitted target above entry there is no defensible `TARGET` event, and no
fill, cost or P&L is modelled. Signal counts are not profitability claims.

### 11.6 Context: why a six-month run produced one signal

Recorded from the engine's own transitions (`build/phase2/state_transitions.tsv`,
read for context only — this layer does not read it as an analysis input):

* **EURUSD (Type 1)** reached `IDLE → HTF_CONTEXT_READY → POI_IDENTIFIED →
  WAITING_FOR_PRICE → LIQUIDITY_CONFIRMED → ENTRY_CONFIRMATION →
  WAITING_FOR_RETEST` and then **`EXPIRED` ("retest window exceeded")**.
* **XAUUSD (Type 2)** was armed by the campaign
  (`IDLE → HTF_CONTEXT_READY`, "campaign active", "scaling engine armed") and
  then **`EXPIRED` ("no engineered sweep")**.
* The production engine has **no re-arm after a terminal `EXPIRED` state**
  (`rearmAfterTerminalState=false` in the official run configuration), so once
  a symbol's strategy machine reaches `EXPIRED` it stops producing setups for
  the remainder of the run.

That is why a six-month, two-symbol run yields **1 approved signal and 2
rejections** rather than a continuous stream of setups. This is documented as
an **engine lifecycle defect (no re-arm after terminal state)**, not as market
conditions. It is also why the 2F sample is n=1: the small sample is a
consequence of the engine's terminal-state handling, not of the outcome layer.

### 11.7 Follow-ups

1. The official outputs are final for the `A_faithful` run. If the engine is
   changed and re-run, re-execute the command in §11.3 on the new
   `build/phase2/signals.tsv`; the outputs are deterministic and will be
   replaced, with new sha256 provenance in the regenerated report.
2. The wrong-side target on the single signal is a detector/engine finding, not
   a 2F finding to repair. It is documented in §11.5 and quoted verbatim in the
   generated report's "WHY THIS SIGNAL HAS NO R STATISTICS" section.
3. This run approved no EURUSD, Type 2 or Type 3 signal; there is nothing to
   analyse for those scopes. The generated report shows those scopes with
   `approved=0` and states that zero rows carry no observations.
4. No synthetic or fixture data was used: `build/replay/_fixtures/**` is a
   synthetic Phase 1 fixture and was **not** read by this run. The only inputs
   are the engine-written `build/phase2/signals.tsv` and the two raw broker M1
   CSVs under `SMC/replay/`.

---

## 12. Ownership and change control

Files owned by this workstream:

| File | Kind |
|---|---|
| `tools/phase2/outcome_study.py` | analysis CLI (source) |
| `tools/phase2/test_outcome_study.py` | synthetic-data self-tests (source) |
| `build/phase2/outcomes.tsv` | generated output |
| `build/phase2/outcome_report.txt` | generated output |
| `Documentation/PHASE2_OUTCOME_ANALYSIS.md` | this document (draft; lead reviews) |

Not modified by this workstream: `MQL5/**`, `Documentation/PHASE1_*`,
`build/phase1/**`, `build/replay/**`, and every TSV the MQL5 replay engine
writes. The tool is read-only with respect to all inputs. No git commit/push is
performed by this workstream.
