# PHASE 4 — OUT-OF-SAMPLE METHODOLOGY (design only)

> **This document reports NO out-of-sample result.** It specifies how a holdout is
> defined, what makes a result contaminated, and what must be frozen before any holdout
> run. Where an out-of-sample run exists, its *results* live in
> `Documentation/PHASE4_OOS_RESULTS.md`; nothing from it is repeated, quoted or
> reinterpreted here.

---

## 1. Why a holdout is needed, and which windows are already spent

Phase 2 verified replay parity on **`2026.06.10 → 2026.12.10`** (broker-server time;
UTC for this broker, `brokerGmtOffsetMinutes=0`, `brokerDstPolicy=0`). Phase 3 then
**found and fixed seven defects (D1, D2, D3, D6, D7, D8, D9) on that same window**, and
the Phase 4 statistics and regime analyses were computed on it too. That window is a
**development set for the rest of the project's life** and can never be a holdout — not
as a whole, and not sub-sliced (both halves were read; the defects were found across
the whole span).

A separate holdout run has since been performed on **`2025.07.01 → 2026.01.01`**
using `SMC/replay_oos/` (real broker series), documented in `PHASE4_OOS_RESULTS.md`.
**That window is now spent as well**: it has been evaluated once, and any further look
at it is no longer out-of-sample. Note also the caveat already recorded there — a
defect fix (D11, POI-store saturation) was made *after* in-sample inspection but
*before* the holdout run, so that run is **post-fix, not pre-registered**. This document
treats that as a named category (§4), not as a detail to be smoothed over.

### 1.1 Window ledger (the authoritative consumption record)

| Window | Status | Runnable at M1? | Notes |
|---|---|---|---|
| `2024.06.02 → 2025.05.14` | warm-up only | **no** | M15/H4/D1 only in `SMC/replay_oos`; no M1 |
| `2025.05.15 → 2025.06.30` | warm-up only | yes | M1 exists; used as warm-up, must not contribute campaigns |
| **`2025.07.01 → 2026.01.01`** | **CONSUMED** | yes | the OOS run (`build/phase4/oos/`, 749 campaigns) |
| `2026.01.01 → 2026.04.25` | **not runnable** | **no** | M1 absent from *both* `SMC/replay` and `SMC/replay_oos` |
| `2026.04.26 → 2026.06.09` | **UNTOUCHED** | yes | M1 in `SMC/replay` from 2026.04.26 21:06; 44.6 days |
| **`2026.06.10 → 2026.12.09`** | **CONSUMED (development)** | yes | the Phase 2/3/4 window |
| `2026.12.10 →` | **not yet available** | — | must accrue; the only true forward holdout |

The single hardest constraint is **M1 coverage**: the engine executes on M1
(`execTf=M1`), so M15 history alone cannot reproduce the entry cadence. That is why
`2026.01.01 → 2026.04.25` — five months of otherwise untouched calendar time — is
**not runnable**.

---

## 2. Admissible partitions (what remains)

Ranked by evidential value. Only **A** and **B** are temporal holdouts; the rest are
robustness checks and must be labelled as such.

### A. Forward temporal holdout — **PREFERRED, not yet available**

* **Window:** `2026.12.10 00:00 → T_end`, `T_end` fixed *before* the run, ≥ 6 months later.
* **Why admissible:** later in calendar time than every inspection performed, so no
  outcome, defect, parameter or regime decision could have been informed by it.
* **Status:** unavailable until data accrues (≈ 2027-06-10 for six months, ideally
  ≈ 2027-12-10 for twelve). This is the gate on the whole exercise.
* **Warm-up:** indicators need history (EMA(50) needs ≥ 50 M15 bars; the trailing
  volatility window is 182 days), so the run must be preceded by a **declared** warm-up
  drawn from ≤ 2026.12.09. Warm-up bars may set indicator state and must contribute
  **no campaigns and no outcomes**. Declare the warm-up length before the run
  (recommend 182 days + 50 M15 bars), and state that those bars were already used for
  in-sample work.
* **Power** (from the measured rate ≈ 106.8 campaigns/30 d and measured `sd ≈ 4.557R`):
  six months ≈ 640 campaigns → ≈ **±0.41R**; ten months ≈ 1 740 campaigns → ≈ **±0.25R**.
  A six-month holdout is **underpowered** for a 0.25R question. Either plan a 10–12
  month forward holdout or pre-declare the wider interval.

### B. Pre-window temporal holdout `2026.04.26 → 2026.06.09` — **runnable now, weak**

* **Why admissible:** it precedes the development window, post-dates the consumed OOS
  window, and no outcome analysis is recorded on it.
* **Why weak:** 44.6 days ≈ **159 campaigns** → 95 % CI half-width on mean R ≈
  **±0.71R**. It could only detect an implausibly large effect, and 44 days is one
  regime.
* **Verdict:** admissible as a first read, **underpowered by design**; it may not be
  promoted to "the" OOS result, and if both A and B are run, both are reported.

### C. Instrument holdout — secondary only

Hold out one symbol entirely (e.g. run EURUSD only, never load XAUUSD).

* **Why weak:** only two symbols exist and both were used for defect discovery and for
  every published Phase 4 table. This probes *generalisation across instruments*, not
  *out-of-sample validity*.
* **Verdict:** admissible as a robustness check **only if the instrument is chosen
  before the run**; must be labelled "cross-instrument robustness", never "OOS".

### D. Partitions that are **NOT admissible**

| Proposal | Why it fails |
|---|---|
| Split `2026.06.10–2026.12.09` into halves or quarters | both halves already inspected; defects found across the whole span |
| Reuse `2025.07.01–2026.01.01` | already evaluated once (`PHASE4_OOS_RESULTS.md`); spent |
| Hold out one session (London vs New York) | selection on inspected data; confounded with symbol and side |
| Hold out one outcome type, or the top-N winners | conditioning on the outcome is circular |
| Walk-forward inside a consumed window | every fold is in-sample |
| Bootstrap / Monte-Carlo resampling presented as OOS | estimates sampling noise, not generalisation |
| A second broker's regenerated copy of the same dates | same market events; not new information |
| `2026.01.01–2026.04.25` | no M1 data in either dataset — not runnable, not a holdout |

---

## 3. What makes a result contaminated

A holdout result is **contaminated** — and must be reported as in-sample — if **any**
of the following holds.

1. **Window overlap.** Any bar of the evaluation window falls inside a consumed window
   (§1.1).
2. **Parameter change after inspection.** Any detection, risk or execution parameter,
   or any *fixed* technical constant, changed after seeing development results.
3. **Post-fix rather than pre-registered.** A defect fix that lands between inspecting
   the development data and running the holdout. The frozen configuration is then not
   the one that was inspected, and — however innocent the fix — the run must be labelled
   **post-fix**. *(This is precisely the status recorded for the `2025.07.01–2026.01.01`
   run: D11 was fixed before it but after in-sample inspection.)*
4. **Statistic selection after inspection.** The reported metric chosen because of what
   the development data showed — concretely, deciding *after* seeing that the censored
   marks flip the aggregate sign that "resolved trades only" is the headline metric.
   **The metric must be pre-registered** (§5.2).
5. **Exclusion rules chosen post hoc.** Dropping "outliers", a symbol, a session or a
   campaign id because it dominates the result.
6. **Regime thresholds fitted on the sample.** The volatility terciles and the 20-bar
   EMA slope window must stay fixed a priori; re-fitting them — even on the development
   window — contaminates any later read that reuses them.
7. **Holdout peeking.** Inspecting holdout prices, charts, campaign outcomes or
   aggregates before the configuration is frozen, including "just to check the data
   loads" on the holdout range.
8. **Repeated holdout use.** Running the holdout more than once and reporting the best
   run. One configuration, one holdout, one result.
9. **Defect fixing on the holdout.** A bug found *during* a holdout run burns that
   holdout: the fix starts a new version (§6) needing its own new holdout.
10. **Undeclared warm-up**, or warm-up bars silently contributing campaigns.
11. **Data change.** Swapping source, broker, timezone convention,
    `brokerGmtOffsetMinutes` or `brokerDstPolicy` without a new strategy hash.

---

## 4. The exact frozen configuration identity to use

Two hashes are required, because a strategy and a *run* are different things. Freezing
a single hash over a config string that embeds `from`/`to` would change the identity
whenever the window changed — which would wrongly turn every new window into a new
strategy.

### 4.1 Strategy identity (window-independent) — **use this one**

```
SMC-STRATEGY-CONFIG-v1   sha256  8c313abc39f7e358437d640aa2c5ce01fa35a2a531464994d3e357afbaa12a16
```

Construction (reproducible, 1 927 bytes of manifest):

```
manifest = "SMC-STRATEGY-CONFIG-v1"
         + "[configuration]" + normalize(config_line)      # window + IO paths blanked
         + "[immutable]"     + sorted(12 protocol constants)
         + "[parameters]"    + sorted(21 parameter / model entries)
         + "[source_sha256]" + sorted(5 source-file digests)
sha256(manifest, utf-8) = 8c313abc…baa12a16
```

`normalize()` replaces exactly three things with placeholders and nothing else:

```
from=<WINDOW_FROM>  to=<WINDOW_TO>   inputDir=<INPUT_DIR>   outputDir=<OUTPUT_DIR>
```

**Verified property.** Normalising the development run's config line
(`build/phase4/lifecycle2/run_report.txt`) and the OOS run's config line
(`build/phase4/oos/run_report.txt`) yields **byte-identical strings**, so both runs
carry the same `8c313abc…baa12a16` strategy hash. The two runs differ only in window
and IO paths — no detection, risk, session or execution parameter moved. That is the
check any future run must reproduce; if the normalised strings differ, the hash differs
and it is a different strategy version.

### 4.2 Run manifest (window-specific)

```
SMC-RUN-MANIFEST-v1  = sha256(
    "SMC-RUN-MANIFEST-v1"
  + "strategy=" + <§4.1 hash>
  + "window="   + <declared evaluation window, UTC>
  + "warmup="   + <declared warm-up window and source>
  + sorted("<input name>=<sha256>" for every input series)
)
```

Recorded manifests:

| Run | Window | Manifest sha256 |
|---|---|---|
| Development (in-sample) | `2026.06.10 → 2026.12.10` | `5cdbeae9ebbb6ecea33bfd13a4dab8bd278547dd3bc335b836aa606115101e62` |
| Existing OOS run | `2025.07.01 → 2026.01.01` | `a710317d6fc728f75dc9f85b1bcb0e149cb5b92dac1b3864d59e3da9fd412421` |

### 4.3 Immutable technical constants (must not change)

```
PIVOT_LEFT_BARS=2
PIVOT_RIGHT_BARS=2
BOS_CONFIRMATION_MODE=CONFIRM_CLOSE
CHOCH_CONFIRMATION_MODE=CONFIRM_CLOSE
SWEEP_CONFIRMATION_MODE=SWEEP_WICK_THROUGH_CLOSE_BACK
OB_ZONE_MODE_CONST=OB_ZONE_FULL_WICK
OB_MITIGATION_MODE_CONST=OB_MITIGATION_FIRST_WICK_TOUCH
TYPE1_BUY_SWEEP=TYPE1_SWEEP_PREV_LOW_BUY
TYPE1_SELL_SWEEP=TYPE1_SELL_SWEEP_PREV_HIGH_SELL
TYPE3_VOLUME_SOURCE=VOLUME_SOURCE_TICK
DEFAULT_CAMPAIGN_RISK_PERCENT=1.0
MAX_CAMPAIGN_RISK_PERCENT=1.0
```

### 4.4 Parameters and model entries frozen at their current values

```
ObExpiryBars=200              SetupMaxAgeBars=50           MaxBarsForRetest=10
FvgMaxAgeBars=200             MinObSizePoints=0            SessionDstAware=true
InducementEqualityTolerancePoints=2.0                      StopLossBufferPoints=0
SpreadBufferPoints=0          RewardRisk=1.5               MaxConcurrentCampaigns=8
MaxPortfolioRiskPct=3.0       DailyLossLimitPct=3.0        UseSessions=on
LondonWindow=08:00-16:30 Europe/London
NewYorkWindow=08:30-17:00 America/New_York
StopLossMethod=TP_STRUCTURE_default                        campaignHorizonBars=1440
executionModel=replay-no-fills
costModel=theoretical-R (no spread/slippage/commission)
reportingMetric=mean net R per resolved campaign
```

The normalised configuration string, verbatim (this is the `[configuration]` block):

```
config=source=REPLAY_SOURCE_CSV_FILE symbols=XAUUSD,EURUSD setupTf=M15 execTf=M1 biasTf=H4
from=<WINDOW_FROM> to=<WINDOW_TO> maxBars=0 requireVolumeConfig=false type1=on type2=on
type3=off inputDir=<INPUT_DIR> outputDir=<OUTPUT_DIR> minSetupBars=30 minExecBars=30
useRealHtf=true useSessionGate=true brokerGmtOffsetMinutes=0 brokerDstPolicy=0
london=8:00-16:30 newyork=8:30-17:00 fullCadence=false rearmAfterTerminalState=true
verboseProgress=false
```

*(wrapped for readability; the hash is over the single-line original)*

### 4.5 Source digests inside the strategy manifest

| Source | SHA-256 |
|---|---|
| `MQL5/Experts/SMC/Phase2/SMC_Phase2_ReplayEA.mq5` | `be158125a74b2063f0adc511fd58b6299e5ea980a2d184b2ff7479e1bacd469c` |
| `MQL5/Include/SMC/Core/Config.mqh` | `85df521b07ac7a4631eddc3f098b969126825d5bdd183f30aa6ffe1223e01165` |
| `MQL5/Include/SMC/Core/Constants.mqh` | `8b7a0f6e1a6765c1d970cf0511261bb699b07219f697fad1e5dd7e2b510ce8c1` |
| `MQL5/Include/SMC/Market/SessionManager.mqh` | `156c723cbfed433f7d82295eb54e3b9e101b851d7ecdcf6cb7d1fe89a81377c9` |
| `MQL5/Include/SMC/Replay/ReplayEngineProduction.mqh` | `a9f38278969cc000d50e05b3b973f0a4ccefe873a205525f491514554a6dfd66` |

> **Any edit to one of these five files changes the strategy hash**, even if the edit is
> "just" a defect fix. That is the intended behaviour: a post-fix run is a new version.

### 4.6 Input digests (run manifests)

| Series | Development (`SMC/replay`) | OOS (`SMC/replay_oos`) |
|---|---|---|
| EURUSD M15 | `9d085705c3264e4dbd189d4c380d07b4dcbfd992cf9482ee79b3d3b51d5d3e73` | `6ec4d3d435dc7f4d77d11ae9adcddd537f93d405ad0d6d6ad479a8a23e34913c` |
| XAUUSD M15 | `c013574ef2d32bac168bfa0f6feada9dc67726fb2991e5f383fc44104e8eace3` | `d1babe861d9ac1a96922f75b3a1264618a5ed46cbb44a4c43e7e609782d06a97` |
| EURUSD M1 | `4a7779acdb18ff18f946e4af10f714a6bb9634a4f46eeadd282f5a4c690dd14e` | `d8b9c6aa51ba4e4430f095f235ac2336b9b198b4aefda5cdc6b43305014f8763` |
| XAUUSD M1 | `63f66d8884079d3581e5a262644bc0ff7ad2b8b3f31d4bdeb08838873c091cdd` | `d8c245eed2d3a1a72c4aea4dc3a2cfaffeabaf00de428a08c68c8c0838faefca` |

The development-run digests are consistent with independently recorded values elsewhere
in `Documentation/` (`PHASE4_OUTCOME_COSTS.md` quotes the dev `signals.tsv` digest
`70345e22…ddff4b`; `PHASE2_OUTCOME_ANALYSIS.md` quotes the EURUSD M1 digest
`4a7779acdb18ff18…`), so the manifest is anchored to prior records rather than
self-certified.

> **Multi-symbol note.** `symbols=XAUUSD,EURUSD` is part of the configuration. Adding or
> dropping a symbol is a configuration change, not a reporting choice, and voids
> `8c313abc…baa12a16`.

---

## 5. The versioning rule (binding)

> **Any change to any item in §4.1 — a parameter, a protocol constant, a source file, the
> symbol set, a timeframe, the cost model, the session/DST convention, or the reporting
> metric — produces a new strategy hash, which is a new strategy version, which requires
> a new untouched holdout.**

Operationally:

1. **V1** = `8c313abc…baa12a16` (current). Holdouts used: `2025.07.01–2026.01.01` (one
   look, post-fix). Remaining untouched: `2026.04.26–2026.06.09` and everything ≥
   `2026.12.10`.
2. A change produces **V2** with a new hash. V2 may **not** be evaluated on V1's
   consumed windows — they are spent, and V2 already knows about the market through
   V1's result.
3. Each version carries its own pre-registration record (§6) written **before** the run,
   and its own holdout. A version is evaluated on a holdout **exactly once**.
4. A bug found during a holdout run burns that holdout (§3.9).
5. Versions are reported in sequence with their windows and their `n`; they are never
   compared by "best holdout result".
6. Promotion to demo-forward testing requires the pre-registered gate (§6.3) on an
   untouched holdout — never the development window.

---

## 6. Pre-registration template (complete before any holdout run)

### 6.1 Declarations

| Field | Value |
|---|---|
| Strategy version / hash | *to be filled* (`8c313abc…baa12a16` if V1) |
| Partition | A (forward), B (`2026.04.26–2026.06.09`), or C (instrument) |
| Evaluation window (exact, UTC) | *to be filled before the run* |
| Declared warm-up window | *to be filled*; contributes no campaigns |
| Input SHA-256 list | §4.6, re-verified at run time |
| Normalised-config equality check (§4.1) | must pass against the recorded string |
| Bootstrap seed / iterations | `20240610` / `10000` |
| Timestamp the record was written | *must precede the run* |

### 6.2 Endpoints (pre-registered, not chosen later)

| Rank | Endpoint | Definition | Denominator |
|---|---|---|---|
| **Primary** | Mean **net** R per resolved campaign | entry-level `netR` from the costed outcomes layer, resolved campaigns only (`censored=false`) | n_resolved |
| Secondary 1 | Win rate | `wins / n_resolved` | n_resolved |
| Secondary 2 | Mean **theoretical** R | theoretical R of resolved campaigns | n_resolved |
| Secondary 3 | Max drawdown in R | chronological exit order, peak starts at 0 | n_resolved |
| Mandatory always | Censored split | resolved vs censored net R, side by side, never combined | n each |

Rules: every figure reported **with n**; the censored split **always** shown (the
aggregate is never quoted alone); no p-value reported; intervals cluster-robust
(`(symbol, open-month)` block bootstrap) with the iid interval and the design effect
also reported.

### 6.3 Decision gate (a decision rule, not a significance claim)

* **Advance** to demo-forward testing only if the primary endpoint's cluster-robust
  95 % interval has a lower bound **> 0** *and* the holdout contains at least
  **10 independent clusters**.
* Otherwise **do not advance**. An underpowered holdout is reported as underpowered, not
  as evidence about the market.
* No endpoint, threshold or exclusion may change after seeing the holdout.

### 6.4 Minimum sample for the holdout to be informative

| Target | Requirement |
|---|---|
| ±0.25 R on mean R (cluster-robust) | ≈ **1 740 campaigns** ≈ **10.2 months**, ≈ 38 `(symbol, month)` clusters |
| ±0.41 R (6-month forward holdout) | ≈ 640 campaigns, 14 clusters — **underpowered for §6.3** |
| ±0.71 R (`2026.04.26–2026.06.09`, 44.6 d) | ≈ 159 campaigns — **indicative only** |

**Design conclusion:** a six-month forward holdout cannot resolve a 0.25R question. Plan
a **10–12 month** forward holdout, or pre-declare the wider interval and accept that the
gate in §6.3 may be unreachable.

---

## 7. Status statement

| Item | Status |
|---|---|
| Strategy identity `SMC-STRATEGY-CONFIG-v1` | frozen at `8c313abc39f7e358437d640aa2c5ce01fa35a2a531464994d3e357afbaa12a16` |
| `2025.07.01–2026.01.01` | **consumed** by the existing OOS run (post-fix; results in `PHASE4_OOS_RESULTS.md`) |
| `2026.06.10–2026.12.09` | **consumed** as the development window |
| `2026.04.26–2026.06.09` | **untouched and runnable**, underpowered (±0.71R), not yet run |
| `2026.12.10 →` | **not available**; the only true forward holdout, needs ≈ 10–12 months of accrual |
| Out-of-sample result claimed **by this document** | **none** |
