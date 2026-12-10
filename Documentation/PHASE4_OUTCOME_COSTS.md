# PHASE 4C — Cost-Aware Post-Signal Outcome Model

**Status: DRAFT — awaiting lead review.**
Owned by the Phase 4C workstream. This layer only *extends* the Phase 2F gross
outcome study with an explicit transaction-cost overlay. It is analysis-only: no
orders, no fills, no money P&L, no profitability claim.

| Item | Value |
|---|---|
| Tool | `tools/phase4/outcome_costs.py` |
| Self-tests | `tools/phase4/test_outcome_costs.py` (**66 synthetic-data cases, 66/66 passing**) |
| Primary signals (lead-assigned) | `build/phase4/lifecycle2/signals.tsv` — **651 APPROVED** Type 1 signals, 2026.06.10 → 2026.12.10 |
| Campaign context | `build/phase4/lifecycle2/campaigns.tsv` (650 campaigns), `run_report.txt` |
| Candles | `SMC/replay/{EURUSD,XAUUSD}_M1.csv` (read-only) |
| Broker specs | `build/phase5/preflight/preflight.json` (read-only) |
| Outputs | `build/phase4/outcomes/` — `outcomes_gross.tsv`, `outcomes_net_{normal,elevated,stress}.tsv`, `scenario_assumptions.txt`, `integrity_report.txt`, `summary.txt` |
| Phase 2F dependency | `tools/phase2/outcome_study.py` — imported read-only, never modified |
| This document | `Documentation/PHASE4_OUTCOME_COSTS.md` |

> **Scope warning.** This is a *theoretical entry model*, not an execution
> model and not a P&L. Entries and exits are modelled prices, never fills.
> There are **651 approved rows, but they are highly correlated** (clustered
> campaigns on two price paths inside one six-month window), so the effective
> sample is far smaller than n. Every number below is descriptive of the listed
> rows only. No inference, no expectancy, no edge and no profitability claim is
> made anywhere in this document or in the generated files.

---

## 1. Purpose and non-goals

Phase 2F answers *"what did price do after the reference, gross of costs?"*.
Phase 4C answers the next narrow question:

> *"What happens to that gross outcome reference when a documented spread and
> slippage model is charged against it?"*

It does **not** answer *"would this strategy have made money?"*:

- no fills, requotes, rejection or latency model;
- no commission schedule exists in the data (UNKNOWN, default 0, explicit);
- no historical swap/financing series exists (NOT MODELLED);
- no position sizing, equity, margin, contract volume or currency P&L;
- no partial exits, break-even, trailing stops, pyramiding, re-entry or
  portfolio interaction;
- results are **theoretical R multiples**, conditional on the cost assumptions
  printed next to them.

The gross classification is **not re-implemented**. Phase 4C imports
`tools/phase2/outcome_study.py` and calls its tracking function directly, so the
no-look-ahead rule, the AMBIGUOUS policy, the gap rules and the censoring policy
are identical **by construction**, not by convention.

## 2. Position in the phase stack

```
 Phase 2A intake                 Phase 2B/2C replay + detector
 SMC/replay/<SYM>_M1.csv         build/phase4/lifecycle2/signals.tsv (651 APPROVED)
        |                                  |
        v                                  v
   +--------------------------------------------------------------+
   |  PHASE 2F  tools/phase2/outcome_study.py   (read-only import) |
   |  gross: TARGET / STOP / AMBIGUOUS / EXPIRED / INVALID         |
   +--------------------------------------------------------------+
                               |  same signal, same candles, same horizon
                               v
   +--------------------------------------------------------------+
   |  PHASE 4C  tools/phase4/outcome_costs.py                      |
   |  integrity validation (broker spec) + explicit cost overlay    |
   +--------------------------------------------------------------+
                               |
                               v
        build/phase4/outcomes/outcomes_gross.tsv
        build/phase4/outcomes/outcomes_net_{normal,elevated,stress}.tsv
        build/phase4/outcomes/{scenario_assumptions,integrity_report,summary}.txt
```

Phase 4C reads only the signals table, the M1 CSVs and the preflight symbol
specs. It never reads detector state, rejection logs or MQL5 sources, and it
never writes outside `build/phase4/outcomes/`. The Phase 2F tool and its outputs
are untouched.

## 3. Research sample and its correlation structure

| Property | Value |
|---|---|
| Signals file | `build/phase4/lifecycle2/signals.tsv` (sha256 `70345e22…ddff4b`) |
| APPROVED rows | **651** (all `TYPE_1_CONSERVATIVE`; SELL 536 / BUY 115) |
| Symbols | EURUSD 296, XAUUSD 355 |
| Window | 2026.06.10 → 2026.12.10 (broker server time) |
| Distinct signal days | 125 calendar days |
| Symbol-day cells | 206 (EURUSD 101, XAUUSD 105) |
| Signals per symbol-day | mean 3.16, median 3, p90 6, **max 10** |
| Horizon studied | 1440 M1 bars = 24 h per signal |

The lifecycle run re-arms after every terminal outcome, so consecutive approved
signals are often entries into the **same campaign cluster / same price leg**.
Signals inside one symbol-day cell are not independent observations; neither are
BUY and SELL rows that share the same underlying price path. The row count 651
must not be read as an effective sample size of 651. This is why the report
prints n next to every statistic and why the document leads with the caution
rather than with a mean.

Campaign context (`build/phase4/lifecycle2/campaigns.tsv`): 650 campaigns with
theoretical outcomes TARGET 119, STOP 509, `STOP_GAP` 5, EXPIRED 17. The 651st
approved signal has no campaign row because the run ended on it (see §9).

## 4. Inputs and contracts

### 4.1 Signals — `build/phase4/lifecycle2/signals.tsv`
Tab-separated with the exact 42-column Phase 2/3 header (the Phase 4 lifecycle
layer re-emits the same contract; a future Phase 4 run can be passed with
`--signals`). Required columns for this layer:

```
signalId symbol strategy side session time entryPrice stopPrice targetPrice
entryBarTime entryBarClose decision
```

Any missing required column is a fatal contract error (exit code 5). Only
`decision=APPROVED` rows are analysed. References are taken **as emitted**; this
layer never repairs, re-derives or re-interprets them.

### 4.2 Candles — `SMC/replay/<SYMBOL>_M1.csv`
Header `time,open,high,low,close,tick_volume,spread`; `time` is broker server
time `YYYY.MM.DD HH:MM`; `spread` is in **points** (integer). The `spread`
column is the **only observed cost input** in the data set. Both files are read
in full and fingerprinted:

| Series | Bars | Window | sha256 |
|---|---|---|---|
| EURUSD_M1 | 234 216 | 2026.04.26 21:06 → 2026.12.09 23:59 | `4a7779ac…0dd14e` |
| XAUUSD_M1 | 223 547 | 2026.04.26 22:02 → 2026.12.09 23:59 | `63f66d88…091cdd` |

Clock assumption: signal timestamps and CSV timestamps are both broker-server
time, so no timezone or DST conversion is applied (identical to Phase 2F).

### 4.3 Broker specs — `build/phase5/preflight/preflight.json`
Captured from the live terminal on 2026-12-10T06:13:28Z (sha256
`04a16189…b70d5`). Every cost number that is not the spread column comes from
here, never from a hardcoded pip value:

| Research label | Resolved | digits | point | trade_tick_size | trade_tick_value | contract | stops_level | swap_long / swap_short | swap_mode |
|---|---|---|---|---|---|---|---|---|---|
| XAUUSD | XAUUSDm | 3 | 0.001 | 0.001 | 0.1 USD | 100 | 0 | −627.4 / 0.0 points | 1 |
| EURUSD | EURUSDm | 5 | 0.00001 | 0.00001 | 1.0 USD | 100 000 | 0 | −6.0 / 0.0 points | 1 |

Account: currency USD, leverage 2000, demo. Leverage is recorded for context
only; no margin or position sizing is modelled. A signal symbol with no spec is
a fatal error (exit code 8) — no broker fact is invented.

## 5. Method

### 5.1 Gross layer (inherited, not re-implemented)
For each APPROVED signal, Phase 4C calls
`phase2.outcome_study.analyze_signal(signal, series, horizon_bars=1440)`:

- entry reference = **close** of the `entryBarTime` M1 bar;
- tracking starts at the **next** M1 bar; the entry bar's own high/low are never
  used for a touch or an excursion;
- walk forward one M1 bar at a time within the horizon;
- first event wins: stop touch, target touch, both in one bar → AMBIGUOUS;
- gap through the stop → exit at the bar **open** (worse than the stop);
  gap through the target → exit at the **target** (the better open is never claimed);
- no event inside the horizon → EXPIRED, marked at the last tracked close;
- MFE/MAE from post-entry highs/lows, clipped at the protective levels.

The gross table therefore contains exactly the Phase 2F classification. It was
verified twice: the 66 self-tests assert equality against
`analyze_signal` directly, and the two signals of the old Phase 3 file reproduce
`build/phase3/outcomes.tsv` exactly when the tool is pointed at it (sanity check
only; the Phase 3 outputs are not changed).

### 5.2 Cost overlay (added by this layer)
The overlay never changes which event happened or when; it only changes the
**prices** at which the assumed entry and exit are booked, and therefore the R.
Two rules keep it conservative:

1. **no cost may ever improve R** — a runtime invariant raises an internal error
   if `netR > grossR` by more than float noise;
2. **gross and net are strictly separated** — `outcomes_gross.tsv` contains no
   cost of any kind; each `outcomes_net_<scenario>.tsv` contains the same rows
   plus the cost columns.

The risk unit is the signal's own reference `riskPrice = |entryPrice −
stopPrice|`, identical to Phase 2F. A worse entry fill is **not** folded into a
larger denominator: the entry cost appears explicitly as an R loss, so gross and
net remain directly comparable. This is a presentation choice and it is stated
here on purpose.

## 6. Exact cost model

All quantities are in **price units** unless marked R.

```
point            p  = spec.point                                [OBSERVED]
tick size        ts = spec.trade_tick_size                      [OBSERVED]
observed spread  s  = spread column of the ENTRY bar, points    [OBSERVED]
spread price     sp = s * p                                     [OBSERVED]
half spread      hs = sp / 2                                    [ASSUMPTION A1]
slippage         sl = slip_ticks * ts                           [ASSUMPTION A2]
entry cost       ec = hs + sl

BUY  entry fill  = entryPrice + ec
SELL entry fill  = entryPrice - ec

TARGET exit fill = targetPrice exactly                          [ASSUMPTION A3]
STOP   exit fill = stopPrice/bar-open − sl            (BUY)     [ASSUMPTION A4]
                 = stopPrice/bar-open + sl            (SELL)
EXPIRED mark     = last tracked close − sl / + sl                 [ASSUMPTION A5]
                   (CENSORED mark, not a realised exit)

spread+slippage cost in R = (ec + exit_slippage) / riskPrice
netR = grossR − spread+slippage cost in R − commission assumed in R
```

`exit_slippage = 0` for TARGET fills, `sl` for STOP and EXPIRED marks.
`commission assumed in R = 0` by default (UNKNOWN, see A6). "Bar-open" above
means the Phase 2F gap-through-stop exit price, which is already worse than the
stop; the slippage is added on top of it and can never improve it.

The overlay also shifts excursions: `netMFE = max(0, grossMFE − ec)` and
`netMAE = grossMAE + ec`, both divided by `riskPrice`. MFE/MAE are excursions
before the exit, so no exit cost is charged against them (A10).

### 6.1 Assumption register (every non-observed number is labelled)

| ID | Number | Value | Label | Justification | Sensitivity |
|---|---|---|---|---|---|
| A1 | entry half spread | 0.5 × observed entry-bar spread | **ASSUMPTION** | CSV OHLC is quote data; a market entry pays about half the quoted spread relative to the mid. This is a model of an entry, never a fill. | Proportional: doubling the observed spread doubles the entry cost; scenario table re-run per scenario and per symbol. |
| A2 | entry/stop slippage | 1 / 3 / 6 ticks per side | **ASSUMPTION** | No execution log and no tick data exist, so the only defensible choice is a small monotone ladder. 1 tick ≈ normal market-fill deviation on these symbols (EURUSD 0.1 pip, XAUUSD 0.001 USD); 3 and 6 are stress multiples, not measurements. | Full results are reported for all three; CLI parameters `--slip-ticks-*`. |
| A3 | target fill | exactly `targetPrice` | **ASSUMPTION (conservative)** | Structural target is modelled as a resting order filled at the level; no favourable slippage is ever booked. | None: this is the optimistic side of the model for target exits only. |
| A4 | stop fill | stop/gap-open ∓ slippage | **ASSUMPTION** | Protective stop is a market fill: adverse slippage and never better. | Charged in every scenario; see §11.4. |
| A5 | EXPIRED mark | last close ∓ slippage | **ASSUMPTION** | EXPIRED is a censored mark, not a fill; the overlay still charges adverse slippage so the mark is not flattered. | Impact ≈ one tick / R; shown in `netR` and flagged `censored=true`. |
| A6 | commission | 0.00 USD/lot/side | **UNKNOWN → explicit 0** | No commission schedule is present in signals.tsv, the M1 CSVs or preflight.json. Fabricating one would invent a broker fact. | Probe at 3.50 USD/lot/side reported separately in every net TSV: `netRCommissionProbe`. |
| A7 | commission probe | 3.50 USD/lot/side (round trip 7.00) | **ASSUMPTION** | Illustrative retail-scale value, used only to show the magnitude of a possible commission. Conversion is defensible (below). | Separate column; never in the headline. |
| A8 | stop distance vs `trade_stops_level` | reject if distance < stops_level | **ASSUMPTION (interpretation)** | Interpreted as the broker's minimum stop/target distance in points. `stops_level = 0` means no floor for both symbols, so this check never rejects in this run. | Would reject 0 rows here; self-tested with synthetic specs. |
| A9 | tick alignment tolerance | 1e-6 of a tick | **ASSUMPTION** | Protects against float-representation noise when asserting that prices are exact multiples of `trade_tick_size`. | Does not change any accepted price; tested with synthetic misalignments. |
| A10 | MFE/MAE overlay | entry cost only | **ASSUMPTION** | MFE/MAE are measured before the exit, so charging an exit cost would double-count. | MFE falls and MAE rises by exactly `ec/R`; self-tested. |
| A11 | swap / financing | not in headline; probe only | **NOT MODELLED + ASSUMPTION probe** | No historical swap series exists. preflight holds only the current terminal snapshot, which is a broker fact at capture time but not at signal time, and rollover counts are unknown. | Probe column `netRSwapProbe`; headline excludes it. |
| A12 | exit spread | 0 | **NOT MODELLED** | The specified model charges the spread on entry and slippage on exit; a market stop would also cross the exit spread. | STOP losses are therefore **mildly understated**; direction of bias stated in L4. |

### 6.2 Why the commission conversion is defensible
`trade_tick_value` is by definition the **account-currency** value of one
`trade_tick_size` move for 1.00 lot. Hence
`price_per_USD = trade_tick_size / trade_tick_value`, with no FX rate involved:

- EURUSD: `1e-5 / 1.0 = 1e-5` price per USD → a 7.00 USD round trip is
  `0.00007` price (0.29R at the median EURUSD reference risk);
- XAUUSD: `0.001 / 0.1 = 0.01` price per USD → a 7.00 USD round trip is
  `0.07` price (0.02R at the median XAUUSD reference risk).

The probe is only computed when the account currency is USD (it is) and
`trade_tick_value > 0`; otherwise the column is blank and the row notes
`COMMISSION_PROBE_UNAVAILABLE`. The probe **never** enters `netR`.

### 6.3 Swap probe (illustrative only)
`swap_usd_per_lot_per_day = swap_points × point × trade_tick_value /
trade_tick_size`, prorated by tracked holding time (`minutesToExit / 1440`) and
converted to price with the same `tick_size / tick_value` factor. At the median
reference risk the probe is about **−0.25R/day for EURUSD BUY, −0.20R/day for
XAUUSD BUY, 0 for SELL** (both symbols quote `swap_short = 0`). MT5 charges swap
at the rollover instant (triple on the configured weekday), not prorated, so this
is an illustration, not a charge. The primary signals hold intraday within a
24 h horizon, so at most one rollover can fall inside it.

## 7. Integrity rules and results

Every APPROVED row is validated **before any price is interpreted**. Checks run
in the listed order and stop at the first failure, so each invalid reference is
counted exactly once under its primary reason. Failed rows are listed with their
reason in `integrity_report.txt` and excluded from **every** R aggregate (gross
and net alike).

| # | Check | Meaning | Evaluated | Failed |
|---|---|---|---|---|
| 1 | `ENTRY_BAR_MISSING` | `entryBarTime` bar absent from the M1 series | 651 | 0 |
| 2 | `PRICE_NOT_FINITE` | entry/stop/target not finite | 651 | 0 |
| 3 | `ENTRY_NOT_POSITIVE` | entryPrice ≤ 0 | 651 | 0 |
| 4 | `STOP_NOT_POSITIVE` | stopPrice ≤ 0 | 651 | 0 |
| 5 | `TARGET_NEGATIVE` | targetPrice < 0 (0 = no structural target, allowed) | 651 | 0 |
| 6 | `TARGET_EQUALS_ENTRY` | zero target distance | 651 | 0 |
| 7 | `RISK_ZERO` | stopPrice == entryPrice, R undefined | 651 | 0 |
| 8 | `STOP_WRONG_SIDE` | BUY stop ≥ entry / SELL stop ≤ entry | 651 | 0 |
| 9 | `TARGET_WRONG_SIDE` | BUY target ≤ entry / SELL target ≥ entry | 651 | 0 |
| 10 | `STOP_INSIDE_STOPS_LEVEL` | stop distance < broker `trade_stops_level` | 651 | 0 |
| 11 | `TARGET_INSIDE_STOPS_LEVEL` | target distance < broker `trade_stops_level` | 651 | 0 |
| 12 | `TICK_MISALIGNED` | price not an exact multiple of `trade_tick_size` | 651 | 0 |
| 13 | `ENTRY_SPREAD_MISSING` | no observed spread on the entry bar | 651 | 0 |
| 14 | `SYMBOL_DATA_MISSING` | M1 series not supplied (`--skip-missing-data`) | 651 | 0 |

**Result of the primary run: 651 / 651 valid, 0 invalid.** No geometry check
failed and therefore there is no failing-signal reason list to quote — the
report states this explicitly instead of printing an empty section. The checks
are the ones that would have caught: wrong-side stop/target, non-positive or
non-finite prices, a stop equal to the entry (R = 0), a target equal to the
entry, tick-size misalignment, a stop/target closer than the broker minimum and
a missing spread. Their rejection paths are covered by the 66 self-tests.

Non-fatal data-quality notes (not exclusions) are also recorded:

- **5 gap-through-stop exits** (XAUUSD only): e.g. signal 177 opened at
  4091.771 vs a stop of 4056.100, so the gross loss is −23.11R rather than
  −1R. Exits at the bar open, never at the stop, per Phase 2F policy.
- **1 gap-through-target** (EURUSD, signal 181): bar opened 1.13971 beyond the
  target 1.13972; exit booked at the target (better price not claimed).
- **18 EXPIRED** rows: 17 horizon censors (24 h) and signal 651 marked at the
  last available close after 112 tracked bars because the M1 data ended.

## 8. AMBIGUOUS and censoring policy

### 8.1 AMBIGUOUS
A bar that touches both the stop and the target has unknowable intra-bar
ordering. Phase 2F — and therefore Phase 4C — classifies it **AMBIGUOUS**, gives
it **no exit price**, and counts it separately: never a win, never a loss, never
included in an R aggregate. In `outcomes_net_<scenario>.tsv` the row carries
`exitKind=UNRESOLVED_AMBIGUOUS`, blank `grossExitPrice` / `exitFillPrice` /
`costR` / `netR`, and a note.

This run contains **0 AMBIGUOUS rows**. That is a property of the lifecycle
input, not a claim of precision: the campaign layer closes each campaign on its
own theoretical outcome before the M1 outcome study is applied, so both-sided
bars were already resolved upstream in a way this layer does not redistribute.
The policy remains in force and is exercised by the self-tests.

### 8.2 Censoring (EXPIRED)
EXPIRED rows are **censored observations, not resolutions**. They are marked at
the last tracked close (adverse slippage applied) and reported as
`exitKind=EXPIRED_CENSORED_MARK`, `censored=true`. Aggregates are always printed
both ways — resolved only (TARGET+STOP) and all scored including censored — and
the sample size is printed for each. EXPIRED marks are **not** realised R and are
not presented as such.

Signal 651 is censored by data end rather than by the 24 h horizon (112 tracked
bars, M1 data ends 2026.12.09 23:59). This is reported in the integrity report.

## 9. Results of the primary run

Reproduce with:

```
python tools/phase4/outcome_costs.py \
    --signals build/phase4/lifecycle2/signals.tsv \
    --data-dir SMC/replay \
    --specs build/phase5/preflight/preflight.json \
    --out-dir build/phase4/outcomes \
    --horizon-bars 1440 --scenario all
```

### 9.1 Outcome counts (Phase 2F classification, gross, no costs)

| Outcome | EURUSD | XAUUSD | Total |
|---|---|---|---|
| TARGET | 64 | 55 | **119** |
| STOP (incl. 5 gap stops) | 225 | 289 | **514** |
| AMBIGUOUS | 0 | 0 | **0** |
| EXPIRED (censored) | 7 | 11 | **18** |
| INVALID_REFERENCES | 0 | 0 | **0** |
| **Approved / valid** | 296 | 355 | **651 / 651** |

### 9.2 Net R by scenario — the headline table

Resolved = TARGET+STOP only (n=633). "All scored" adds the 18 censored EXPIRED
marks (n=651). Gross R is shown for the same rows. R multiples, descriptive only.

| Scenario | Slip/side | n resolved | Mean | Median | Min | Max | Sum | n all-scored | Mean | Median |
|---|---|---|---|---|---|---|---|---|---|---|
| **gross** | — | 633 | −0.250 | −1.000 | −23.115 | +81.000 | −158.3 | — | — | — |
| **net normal** | 1 tick | 633 | −0.403 | −1.056 | −23.190 | +80.615 | −255.0 | 651 | +0.021 | −1.051 |
| **net elevated** | 3 ticks | 633 | −0.484 | −1.058 | −23.193 | +80.462 | −306.2 | 651 | −0.059 | −1.053 |
| **net stress** | 6 ticks | 633 | −0.605 | −1.060 | −23.197 | +80.231 | −383.1 | 651 | −0.180 | −1.056 |

**Read the median, not the mean.** Six target hits above +9R (max +80.6R) drag
the mean; the median state is a stop at about −1.05R. The mean difference
between scenarios (−0.40 → −0.60) is the slippage ladder, not a finding about
the strategy. "All scored" is positive at the normal scenario only because the
18 censored marks happen to contain large favourable floating excursions (e.g.
+68.2R at the data end) — they are **not** realisations and must not be read as
one.

### 9.3 Net R by symbol and by exit type (scenario normal, resolved only)

| Group | n | Mean | Median | Min | Max |
|---|---|---|---|---|---|
| symbol EURUSD | 289 | −0.278 | −1.222 | −2.000 | +80.615 |
| symbol XAUUSD | 344 | −0.508 | −1.036 | −23.190 | +59.774 |
| exit TARGET | 119 | +3.168 | +0.927 | −0.235 | +80.615 |
| exit STOP | 514 | −1.230 | −1.078 | −23.190 | −1.005 |

Per-symbol medians in the elevated / stress scenarios: EURUSD −1.370 / −1.593,
XAUUSD −1.037 / −1.039. All cells and sample sizes are repeated in
`summary.txt` §4b, and every per-signal row is in the TSVs.

### 9.4 Cost decomposition (R)

| Scenario | Entry cost (n=651) mean / median / max | Exit slippage mean / max | Total cost mean / median / max | Signals with total cost > 0.5R |
|---|---|---|---|---|
| normal | +0.133 / +0.077 / +0.833 | +0.018 / +0.167 | +0.151 / +0.078 / +1.000 | 26 of 651 |
| elevated | +0.178 / +0.082 / +1.167 | +0.054 / +0.500 | +0.232 / +0.086 / +1.667 | — |
| stress | +0.244 / +0.087 / +1.667 | +0.108 / +1.000 | +0.352 / +0.090 / +2.667 | — |

The entry cost dominates (median share ≈ 99% of total cost): targets pay no
exit slippage and stops pay one tick. No signal exceeds 1.0R of total cost in
the normal scenario.

Where the cost actually bites is decided by the reference's own risk size:

- **EURUSD references are extremely tight.** Median `riskPrice` = 0.00024
  (24 points = 2.4 pips). A half spread of 4 points plus one tick of slippage is
  ≈ 0.21R; the worst row costs 1.00R in the normal scenario. Costs are large
  relative to R for this symbol.
- **XAUUSD references are wide.** Median `riskPrice` = 3.133 (3 133 points).
  The same one-tick slippage is ≈ 0.0003R; the total cost is negligible.

That is a property of the approved reference geometry, not of the overlay. It is
reported, not "corrected".

### 9.5 Worked examples (exact numbers)

**Signal 1 — EURUSD BUY, STOP.** entry 1.15544, stop 1.15531 (risk 13 points =
0.00013), entry spread 8 points = 0.00008. Half spread 0.00004 + 1 tick 0.00001
= entry cost 0.00005 → entry fill 1.15549. Stop fill 1.15531 − 0.00001 =
1.15530. Gross R = −1.000; **normal net −1.4615**, elevated −1.7692, stress
−2.2308. CostR normal = 0.4615: the spread alone is 31% of R.

**Signal 4 — XAUUSD SELL, STOP.** entry 4125.901, stop 4132.340 (risk 6.439 =
6 439 points), entry spread 260 points = 0.26. Half 0.13 + 0.001 = 0.131 →
entry fill 4125.770; stop fill 4132.340 + 0.001 = 4132.341. Gross −1.000;
**normal net −1.0205**, elevated −1.0211, stress −1.0221. CostR = 0.0205.

**Signal 54 — XAUUSD SELL, TARGET.** gross +59.854R, normal net +59.774R:
costR 0.081. A genuine large target makes the overlay almost irrelevant — and
is exactly the kind of tail that makes the mean uninformative.

### 9.6 Cross-check against the campaign lifecycle table
`outcomes_gross.tsv` was merged against `build/phase4/lifecycle2/campaigns.tsv`
on `signalId == campaignId` (**650 rows matched**):

- 650/650 campaign rows match on outcome, exit price and bars held **exactly**
  (0 exit-price mismatches, 0 bars mismatches);
- the 5 campaign `STOP_GAP` rows are my `STOP` rows with `gapStop=true`
  (same exit prices, e.g. 4091.771);
- the 1 unmatched approved signal is 651, which has no campaign row because the
  run ended on it.

This is independent evidence that the gross layer classifies the same references
as the campaign layer, while the cost overlay is the only thing Phase 4C adds.

## 10. What this run does and does not say

**Descriptively**, for these 651 correlated references and this cost model:

- the median resolved outcome is a stop at about −1.05R gross and −1.06R net in
  all three scenarios;
- 119 references reached their structural target before their stop (18.8% of
  resolved rows), 514 stopped out; 18 were censored;
- costs are small in R for wide-stop XAUUSD references and material for tight-stop
  EURUSD references (median total cost 0.078R, max 1.000R in the normal
  scenario).

**This does not say** that the strategy is profitable, unprofitable, has an edge
or an expectancy. The rows are clustered campaigns on two correlated price
paths; entries and exits are modelled prices rather than fills; commission is
unknown and swap is not modelled; a single six-month window on one broker with
one symbol suffix is not a sample from which any inference can be drawn. No
profitability claim is made in this document or in the generated files.

## 11. Limitations

- **L1. Theoretical entries/exits.** No fills, requotes, rejection or latency
  model. A real entry would differ in price and time.
- **L2. Commission UNKNOWN.** 0.00 in the headline; the 3.50 USD/lot/side probe
  is illustrative and reported separately.
- **L3. Swap NOT MODELLED.** Only a current-terminal snapshot probe; no
  historical financing series exists in the repository.
- **L4. Exit spread NOT MODELLED.** A market stop would also cross the spread, so
  STOP losses are mildly understated and target exits are modelled as limit
  fills. Direction of residual bias: net R is mildly optimistic.
- **L5. Slippage is a constant tick assumption.** Not measured, not volume- or
  volatility-dependent, not news-aware. The spread is charged only at the entry
  bar; intrabar widening and spread spikes are not modelled (the full-series
  spread reaches 192 points on EURUSD and 770 on XAUUSD while the median entry
  bars of this run sit at 8 and 240 points respectively).
- **L6. MFE/MAE overlay** shifts the entry reference only; no exit cost is
  charged because they occur before the exit.
- **L7. Correlation.** 651 rows across 206 symbol-day cells; consecutive
  campaigns share price paths and re-enter the same leg. Effective sample far
  below n.
- **L8. M1 granularity.** Intrabar ordering is unknown; AMBIGUOUS is the explicit
  guard. The count is 0 here only because the lifecycle layer resolved campaigns
  upstream.
- **L9. Reference quality is taken as-is.** If a signal's entryPrice/stop/target
  are wrong, both the gross and the net outcome are wrong; Phase 4C never repairs
  a reference.
- **L10. Censoring.** EXPIRED marks are floating, not realised.

## 12. Reproducibility, determinism and self-tests

- **Self-tests: 66/66 passing** (`python tools/phase4/outcome_costs.py
  --self-test`, synthetic fixtures only, written in a temp directory, never into
  `SMC/` or `build/`). They cover, among other things: BUY/SELL geometry, zero
  and negative prices, stop equal to entry, target equal to entry, tick
  misalignment on entry/stop/target, stop and target inside the broker
  `trade_stops_level`, missing entry bar and missing entry spread, AMBIGUOUS
  same-bar (no exit, no net R), gap-through-stop (bar open, worse than the stop),
  gap-through-target (never the better open), exact half-spread + slippage
  arithmetic for BUY/SELL and for both symbols, the 1/3/6-tick ladder, zero cost
  equalling gross, commission default and probe conversion, MFE/MAE shift,
  censored EXPIRED, horizon truncation, no-look-ahead, sorted output,
  byte-identical determinism, exclusion of invalid geometry from aggregates with
  a reason, and every CLI exit code.
- **Determinism on the primary run:** two consecutive runs produced
  **byte-identical** files (SHA-256 compared on all seven outputs).
- **Inputs are fingerprinted** in every report: signals sha256, preflight
  sha256, both M1 sha256, Phase 2F tool sha256 and Phase 4C tool sha256. The
  gross layer is reproducible from the Phase 2F tool hash.
- **Exit codes:** 0 success (zero approved rows is a valid run), 1 self-tests
  failed, 2 usage error, 3 signals missing/unreadable, 4 M1 data missing for an
  approved-signal symbol, 5 signals contract error, 6 candle CSV / spread
  contract error, 7 internal error, 8 preflight spec missing/invalid.

## 13. Artefacts and traceability

| File | Content |
|---|---|
| `build/phase4/outcomes/outcomes_gross.tsv` | Phase 2F classification, observed entry spread, gross R, MFE/MAE, integrity status. **No costs.** |
| `build/phase4/outcomes/outcomes_net_normal.tsv` | Cost overlay, 1 tick/side: half spread, entry slippage, fills, costR, netR, net MFE/MAE, commission/swap probes. |
| `build/phase4/outcomes/outcomes_net_elevated.tsv` | Same, 3 ticks/side. |
| `build/phase4/outcomes/outcomes_net_stress.tsv` | Same, 6 ticks/side. |
| `build/phase4/outcomes/scenario_assumptions.txt` | Exact formulas, observed inputs, every ASSUMPTION with justification and sensitivity, commission/swap probes, residual limitations. |
| `build/phase4/outcomes/integrity_report.txt` | Broker specs used, all 14 checks with failure counts, failing signals with reasons (none), non-fatal notes, observed spread distributions. |
| `build/phase4/outcomes/summary.txt` | Headline counts, inputs/fingerprints, scenario tables, per-symbol/exit-type net R, per-signal net R, cost decomposition, limitations. |

Generated files contain no wall-clock timestamp and no ordering dependent on a
dict; the same inputs always produce the same bytes. Phase 2F and every file
outside `build/phase4/outcomes/` are read-only inputs to this workstream.

---

**No profitability claim.** Nothing in this document, in `summary.txt` or in the
TSVs is a P&L, an equity curve, an expectancy or evidence of an edge. The numbers
are theoretical R multiples under an explicit cost model applied to a small,
highly correlated sample, and they are descriptive of those rows only.
