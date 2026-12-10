# PHASE 4 — STATISTICAL REPORT (campaign-level, theoretical R)

**Status:** `INSUFFICIENT_EVIDENCE` for any edge claim. This report describes a
sample; it does not certify a strategy. No p-value appears anywhere in it and no
result is described as significant.

**One line:** 650 replay campaigns over 182.5 days produce 633 resolved trades with
a win rate of **18.80 % (119/633, Wilson 95 % 15.95–22.03 %)** and a mean of
**−0.250 R** per resolved trade. Every positive aggregate in the dataset is carried
by the 17 **censored** (unresolved, marked-to-market) campaigns, not by closed
trades.

| Item | Value |
|---|---|
| Campaigns analysed | 650 |
| Approved signals | 651 (1 opened too close to the data edge to become a campaign) |
| Resolved / censored / ambiguous | 633 / 17 / 0 |
| Observation window | 2026.06.10 07:48 → 2026.12.09 20:38 (182.53 days, 7 calendar months) |
| Generator | `tools/phase4/campaign_stats.py` (this report is its `report.txt`) |
| Self-tests | `tools/phase4/test_campaign_stats.py` — **186/186 assertions pass** |

---

## 1. Inputs and provenance

| Input | Path | sha256 |
|---|---|---|
| Campaigns | `build/phase4/lifecycle2/campaigns.tsv` | `7e4830b0cf90312d…dee5d49d` |
| Signals | `build/phase4/lifecycle2/signals.tsv` | `70345e2232443d27…d4ddff4b` |
| Run provenance | `build/phase4/lifecycle2/run_report.txt` | `fingerprint_composite=EEAD2A5C` |
| Entry-level outcomes | `build/phase4/outcomes/outcomes_net_normal.tsv` | 651 rows, 42 columns |
| M15 data | `SMC/replay/{EURUSD,XAUUSD}_M15.csv` | (used by the regime report) |

The `signals.tsv` digest matches the one already quoted in
`Documentation/PHASE4_OUTCOME_COSTS.md` (`70345e22…ddff4b`), and the EURUSD M1
digest matches `Documentation/PHASE2_OUTCOME_ANALYSIS.md`
(`4a7779acdb18ff18…`), so the lineage is consistent with the earlier phase records.

**Reproduce:**

```
python tools/phase4/campaign_stats.py \
  --campaigns build/phase4/lifecycle2/campaigns.tsv \
  --signals   build/phase4/lifecycle2/signals.tsv \
  --data-dir  SMC/replay \
  --out-dir   build/phase4/statistics \
  --bootstrap-iters 10000 --seed 20240610
```

Artefacts: `stats.tsv` (212 rows, `group,key,n,metric,value`), `sequences.tsv`
(633 rows, `campaignId,exitTime,R,cumulativeR`), `distributions.tsv` (124 rows,
`R,count`), `report.txt`.

---

## 2. Method

### 2.1 The R unit (theoretical, not realised money)

```
risk = |entryPrice − stopPrice|            (must be > 0; otherwise no R)
d    = +1 for BUY, −1 for SELL
R    = d · (price − entryPrice) / risk
```

| Outcome | R | Treatment |
|---|---|---|
| `TARGET` | `d · (targetPrice − entryPrice) / risk` | resolved **win** if R>0. Uses the **theoretical target**, not `exitPrice`, so a target that was reached by a wick still scores the full target R |
| `STOP` | exactly `−1.0` | resolved loss. `exitPrice` is deliberately ignored, so a sloppy exit price on a STOP row cannot leak into the statistics |
| `STOP_GAP` | `d · (exitPrice − entryPrice) / risk` | resolved, **never clamped** — may be much worse than −1R (worst observed: −23.11R) |
| `EXPIRED` | `d · (exitPrice − entryPrice) / risk` | **censored** — has an R but is neither a win nor a loss |
| `AMBIGUOUS` | *none* | counted, never imputed, never assumed favourable |

### 2.2 Denominators (stated exactly, three ways)

| Label | Formula | Value in this sample |
|---|---|---|
| `n_total` | every campaign row | **650** |
| `n_resolved` | outcome ∈ {TARGET, STOP, STOP_GAP} | **633** |
| `n_censored` | outcome == EXPIRED | **17** |
| `n_ambiguous` | outcome == AMBIGUOUS | **0** |
| **PRIMARY** win rate | `wins / n_resolved` | **119/633 = 18.80 %** |
| **CONSERVATIVE** win rate | `wins / n_total` (censored + ambiguous as non-wins) | **119/650 = 18.31 %** |
| ALTERNATIVE win rate | `wins / (wins + losses)` | **119/633 = 18.80 %** (0 breakeven, so it coincides) |

The primary denominator is the most permissive of the three. The conservative
figure is always reported beside it so the weakest reading is never hidden.

### 2.3 Intervals

* **Win rate:** Wilson score interval, 95 %, `z = 1.959963984540054`. No continuity
  correction. scipy is **not** available in the bundled runtime, so the interval is
  implemented explicitly and pinned by unit tests against the textbook values
  (0/10 → upper 0.277533; 5/10 → 0.236593–0.763407; 10/10 → lower 0.722467).
* **Mean R:** percentile bootstrap, 10 000 resamples, fixed seed `20240610`,
  implemented with `numpy.random.default_rng`. Determinism under a fixed seed is a
  unit test, not a claim.
* **Cluster-robust intervals:** a second bootstrap resamples whole
  `(symbol, open-month)` blocks instead of individual campaigns (see §7).

### 2.4 Sequencing definitions

* **Drawdown:** peak-to-trough of the cumulative R curve in **chronological exit
  order** (tie-break: numeric `campaignId`). The running peak starts at 0, so a
  losing sequence from the first trade already counts. Reported as a positive
  magnitude.
* **Losing streak:** consecutive `R < 0`. A win **or a breakeven (R = 0)** ends the
  streak. This is a definitional choice and is pinned by a test.
* **Profit factor:** `sum(R>0) / |sum(R<0)|` over resolved campaigns.
* **Expectancy per resolved trade** is by construction the mean R of the resolved
  sample (`E[R] = p·avgWin + (1−p)·avgLoss`); both decompositions are printed so the
  identity is visible rather than asserted.

### 2.5 Frequency

Counts are per **open month** of the campaign. Because the first and last months are
truncated by the data edges, "per 30 days" figures are **projections from the
observed window**, explicitly labelled as such, not monthly estimates.

---

## 3. Results

### 3.1 Census (every bucket with its n)

| Dimension | Counts | n |
|---|---|---|
| Outcome | TARGET 119, STOP 509, STOP_GAP 5, EXPIRED 17 | 650 |
| Symbol | XAUUSD 354, EURUSD 296 | 650 |
| Side | SELL 535, BUY 115 | 650 |
| Strategy | TYPE_1_CONSERVATIVE 650 | 650 |
| Scale-ins | `scaleIns=0` on every row (Type 2 approved none) | 650 |
| Session | LONDON 459, NEWYORK 191 | 650 |

**Session join.** `campaigns ⋈ signals` on the composite key
`(symbol, openTime == time, side, strategy)`: **650/650 matched**. The
`campaignId == signalId` cross-check agrees on **650/650**. One approved signal
(`signalId=651`, XAUUSD 2026.12.09 21:06 SELL) has no campaign because it opened
with too little remaining data to resolve — it is reported, not silently dropped.

### 3.2 Win rate, with n and interval

| Denominator | Wins | n | Rate | Wilson 95 % |
|---|---|---|---|---|
| Resolved (**primary**) | 119 | **633** | **18.80 %** | 15.95 – 22.03 % |
| All campaigns (**conservative**) | 119 | **650** | **18.31 %** | 15.52 – 21.46 % |

Bootstrap cross-check: 18.80 % with 95 % CI 15.80 – 21.80 % (n = 633); cluster-aware
14.70 – 23.37 % (n = 633, 14 clusters).

### 3.3 R distribution (resolved campaigns, n = 633)

| Statistic | Value |
|---|---|
| Mean | **−0.250081** |
| Median | −1.000000 |
| Standard deviation | 4.557421 |
| Minimum | −23.114693 |
| Maximum | +81.000000 |
| Sum | **−158.301273 R** |

| Component | Value (n = 633) |
|---|---|
| Expectancy per resolved trade | −0.250081 R |
| Average win R | +3.295496 |
| Average loss R | −1.070944 |
| Gross wins | +392.164014 R |
| Gross losses | −550.465287 R |
| **Profit factor** | **0.712423** |

The spread between mean (+3.30R) and median (−1.00R) is the signature of a
long-option-like payoff: a small number of very large winners against a large number
of −1R losses.

### 3.4 Censored and ambiguous treatment

| Group | n | Mean R | Sum R |
|---|---|---|---|
| Resolved | 633 | −0.250081 | −158.301273 |
| Censored (EXPIRED) | 17 | **+15.873112** | **+269.842898** |
| Resolved + censored | 650 | +0.171602 | **+111.541625** |

**This is the single most important caveat in the report.** The headline sum flips
from **−158.30 R** to **+111.54 R** purely by including 17 campaigns whose target was
never reached. Those are mark-to-market valuations at the 1 440-bar horizon, not
realised wins. Any quotation of the positive total without this split is misleading.

### 3.5 Per symbol / side / session (each with its own n)

| Bucket | Campaigns | Resolved n | Wins | Win rate | Wilson 95 % | Mean R | Sum R |
|---|---|---|---|---|---|---|---|
| EURUSD | 296 | **289** | 64 | 22.15 % | 17.74 – 27.28 % | +0.001331 | +0.384700 |
| XAUUSD | 354 | **344** | 55 | 15.99 % | 12.49 – 20.23 % | −0.461296 | −158.685973 |
| BUY | 115 | **112** | 15 | 13.39 % | 8.29 – 20.93 % | −0.705746 | −79.043594 |
| SELL | 535 | **521** | 104 | 19.96 % | 16.75 – 23.61 % | −0.152126 | −79.257679 |
| LONDON | 459 | **444** | 94 | 21.17 % | 17.63 – 25.21 % | −0.209141 | −92.858433 |
| NEWYORK | 191 | **189** | 25 | 13.23 % | 9.12 – 18.80 % | −0.346258 | −65.442840 |

Read this table as description, not comparison. The buckets are unequal
(SELL 535 vs BUY 115), they are confounded with symbol and time, and the intervals
overlap almost completely. The EURUSD/XAUUSD split is nonetheless worth flagging:
the **entire** negative net R of the sample sits in XAUUSD.

### 3.6 Sequencing (chronological exit order)

| Metric | Value | n |
|---|---|---|
| Max drawdown (resolved only) | **292.81 R** | 633 |
| Max drawdown (incl. censored marks) | 211.29 R | 650 |
| Longest losing streak | **28** | 633 |

The 292.81R drawdown against a −158.30R net total is the practical statement of this
sample: the equity path is dominated by a handful of gap-stop losses.

### 3.7 Duration and frequency

| Metric | Value | n |
|---|---|---|
| `barsHeld` mean / median / max | 95.44 / 11 / 1 440 | 650 |
| Holding hours mean / median / max | 2.45 / 0.17 / 73.03 | 650 |

| Open month | Campaigns | Projected per 30 d |
|---|---|---|
| 2026-06 (from 10th) | **76** | 12.49 |
| 2026-07 | **128** | 21.04 |
| 2026-08 | **91** | 14.96 |
| 2026-09 | **106** | 17.42 |
| 2026-10 | **105** | 17.26 |
| 2026-11 | **104** | 17.09 |
| 2026-12 (to 9th) | **40** | 6.57 |

Per symbol: EURUSD **296** (48.65 per 30 d), XAUUSD **354** (58.18 per 30 d).

> **Correction to the brief.** The run brief quoted June 68 / July 45. Verified from
> `campaigns.tsv` the figures are **June 76 / July 128**. August (91), September
> (106), October (105), November (104) and December (40) match the brief. The
> verified column sums to 650, which reconciles with the row count; the quoted
> June/July pair sums to 559 and does not.

### 3.8 Outlier concentration

| Group | Absolute contribution | Share of total R | Campaigns |
|---|---|---|---|
| Top 1 | **+81.000000 R** | undefined (total R ≤ 0) | 35 |
| Top 3 | **+164.370373 R** | undefined (total R ≤ 0) | 35, 54, 533 |

The share is reported as *undefined* rather than computed, because a share of a
negative total is meaningless. For scale, and explicitly **not** as the share
formula: the single largest winner (+81.0R) equals 51 % of the magnitude of the
entire net loss (158.3R), and the top three winners (164.4R) **exceed** it. Remove
them and the sample is a pure loss.

---

## 4. Campaign-level vs entry-level

`build/phase4/outcomes/outcomes_net_normal.tsv` exists (651 rows × 42 columns). Its
schema was **discovered from the header**, not assumed: `signalId`, `grossR`,
`netR`, `costR`, `censored`, `exitKind`.

**Cross-implementation check.** Joining on `campaignId`:

* 650 campaigns, 651 entry rows, **650 matched**.
* `max |R_theoretical − grossR| = 4.878e-07`; `mean = 5.213e-08`.
* Sum R campaign-level `= 111.541625`; sum `grossR` matched `= 111.541623`.
* The one unmatched entry row is `signalId=651`, the edge campaign.

Two independently written implementations agree to rounding, so the theoretical R
used throughout this report is corroborated rather than merely asserted.

**Entry-level net R (after spread/slippage cost, `netR`):**

| Group | n | Mean | Sum |
|---|---|---|---|
| Resolved (`censored=false`) | **633** | **−0.402867** | **−255.014875** |
| Censored (`censored=true`) | **18** | +14.924291 | +268.637244 |
| All entries | 651 | +0.020925 | +13.622369 |

Cost load: `costR` totals **98.625430 R** over 651 entries (mean 0.151498 R/trade).
Costs make the resolved picture **worse**, not better: −0.250 R theoretical →
−0.403 R net.

`exitKind` agrees with `outcome` 1:1: `STOP_FILL` 509, `TARGET_FILL` 119,
`GAP_STOP_FILL` 5, `EXPIRED_CENSORED_MARK` 18.

**Scale-ins.** `campaigns.tsv` has `scaleIns=0` on all 650 rows and the entry-level
file has one entry per campaign (1.00 entries/campaign, no scale-in column), so for
*this* dataset campaign-level and entry-level coincide **by construction**. They are
still reported separately because that coincidence is a property of this run
(Type 2 approved no scale-ins), not of the method — as soon as a scale-in exists, one
campaign becomes several entries and pooling them as independent trades would
inflate every n in this report.

---

## 5. Effective sample and dependence

650 campaigns are **not** 650 independent observations: same two symbols, opened
sequentially on the same symbol, several open simultaneously, inside a handful of
regime blocks.

| Quantity | iid bootstrap | cluster bootstrap | Design effect | Effective n |
|---|---|---|---|---|
| Mean R half-width | 0.350298 | **0.414491** | **1.4001** | **452.1** |
| Win rate half-width | 0.030016 | **0.043350** | **2.0858** | **303.5** |

The clustering unit is `(symbol, open-month)` — 14 blocks. The cluster interval is
the honest one. **Caveat on the caveat:** with only 14 clusters the block bootstrap
is itself imprecise and can only capture between-block correlation, not correlation
*inside* a block (two campaigns on the same symbol in the same week share far more
than a block label). Treat the design effect as a **lower bound** on the dependence,
not a correction.

---

## 6. What this sample cannot establish

1. **A positive edge.** Mean R over resolved campaigns is −0.250081 (n = 633) and the
   net-of-cost figure is worse (−0.402867, n = 633). The only positive aggregate comes
   from including censored marks.
2. **A per-symbol, per-side, per-session or per-strategy difference.** Those cells are
   reported with their own n, are unequal and confounded with time; their intervals
   overlap. Nothing here separates them.
3. **Regime stability.** Seven calendar months, with June and December truncated by
   the data edges, cannot show that any effect persists across regimes.
4. **Anything out of sample.** This window (2026.06.10–2026.12.09) has already been
   inspected in Phase 2 and Phase 3, and Phase 3's defects D1–D9 were **found on it**.
   It is a development window, not a holdout. A separate holdout run exists on a
   different window (`2025.07.01–2026.01.01`, `SMC/replay_oos/`), documented in
   `PHASE4_OOS_RESULTS.md`; **no number in this report comes from it** and the two
   are never pooled. See `PHASE4_OOS_METHODOLOGY.md` for the window ledger.
5. **Live expectancy.** Campaign R is theoretical; the entry-level net R depends on
   assumed cost parameters, not on fills.
6. **A monthly frequency.** The per-30-day figures are projections from a 182.5-day
   window with two truncated months.

### 6.1 Minimum additional sample for the inferences attempted

Target: a 95 % CI half-width of ±0.25 R on mean R.

| Basis | Formula / scaling | n needed | Additional |
|---|---|---|---|
| Closed form, iid | `n = (1.96·sd/0.25)²`, observed `sd = 4.5574` | **1 276.6** | +626.6 |
| Bootstrap-scaled, iid | `n·(hw/0.25)²`, `hw = 0.3503` | **1 242.8** | +592.8 |
| **Bootstrap-scaled, cluster-robust** | `n·(hw_cluster/0.25)²`, `hw = 0.4145` | **1 740.0** | **+1 090** |
| Independent clusters | `14·(hw_cluster/0.25)²` | **38.5 clusters** | +24.5 symbol-months |

At the observed rate of ~106.8 campaigns per 30 days, **+1 090 campaigns is roughly
10.2 further months** of the same configuration, or about **24.5 further symbol-months
of clusters**. The cluster figure is the one to quote.

For the win rate, ±0.25 (25 percentage points) needs only `n = 9.4`
(`z²p(1−p)/0.25²` with p = 18.80 %) — the mean R is the binding constraint by two
orders of magnitude, because the R distribution is heavy-tailed.

**Assumptions:** independent identically distributed campaigns and an adequate
normal/CLT approximation, plus (for the cluster rows) that the current dependence
structure and effect size persist. Under dependence the true requirement is larger,
so all figures above are **lower bounds**.

---

## 7. Cross-checks performed

| Check | Result |
|---|---|
| Two independent R implementations (`campaign_stats` vs lead's `grossR`) | agree to 4.9e-07 |
| `campaignId == signalId` vs composite key join | 650/650 agree |
| `outcome` vs entry-level `exitKind` | 1:1 map, no exceptions |
| Wilson interval vs textbook values | pinned by 8 assertions |
| Bootstrap determinism under fixed seed | pinned by assertions |
| Re-run byte-identical outputs | pinned by assertion (temp dirs) |
| Session labels vs DST-aware derivation | 650/650 agree (see regime report) |
| Self-test suite | **186/186 pass** |

---

## 8. Limitations of this document

* It reports one window, one broker (Exness-MT5Trial7 demo), two symbols, one
  strategy family (Type 1 conservative), one scenario (`normal` costs).
* The replay model has no fills, no execution slippage beyond the CSV spread, no
  position management and makes **no profitability claim**
  (`run_report.txt`: `note=…no profitability claim`).
* The theoretical R and the entry-level net R are **different quantities** and are
  never pooled into one denominator here.
* Percentages are always quoted with n. Intervals are quoted with their method.
* Nothing in this document is a significance claim.
