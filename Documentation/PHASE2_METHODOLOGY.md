# PHASE 2 — METHODOLOGY

**Scope of this document:** how the Phase 2 evidence was produced. It is the
companion of the result documents (`PHASE2_SIGNAL_ANALYSIS.md`,
`PHASE2_OUTCOME_ANALYSIS.md`, `PHASE2_FINAL_REPORT.md`) and of the data document
(`PHASE2_DATA_READINESS.md`). Nothing here is a profitability claim.

**Build under test:** MT5 terminal build **6380** on Windows 11 (the Phase 1 host
was macOS/Wine; the Phase 2 host is the real terminal described below).
**Broker:** Exness-MT5Trial7, account 4346****, Exness Technologies Ltd (demo).
**Strategy code:** unchanged confirmed mechanical rules (pivot 2/2, BOS/CHoCH
close-only, wick-through + close-back sweep, full-wick OB, first-touch
mitigation, Type 1 previous-low/high sweep direction, Type 2 scaling
restriction, 1 % campaign risk).

---

## 1. What changed in Phase 2 and why

Phase 1C replayed the strategy through a **replay-side port** of Type 1/2/3. The
Phase 2B audit (`PHASE2_REPLAY_PARITY.md`) proved that port had drifted from
production: the Type 2 and Type 3 sequences were structurally dead (an illegal
`HTF_CONTEXT_READY → LIQUIDITY_CONFIRMED` jump), the port evaluated only on M15
closes while production evaluates on every new M1 **or** M15 bar (so the
evaluation-denominated expiry counters meant 12.5 h instead of 50 min), and the
port derived H4/D1 from M15 instead of using broker candles.

Phase 2 therefore **removed the duplicated strategy logic** instead of patching
it:

| Component | Phase 1C | Phase 2 |
|---|---|---|
| Strategy logic in replay | replay-side port | **the real `CType1Conservative`, `CType2Scaling`, `CType3LiquidityHunt` classes** |
| Bar source for strategies | bespoke arrays in the port | production `CSymbolContext` + `CSymbolMultiTimeframe`, fed through a new **`IMarketDataProvider` seam** in `Market/MarketData.mqh` |
| Evaluation cadence | one evaluation per M15 close | **one evaluation per closed M1 bar, full analysis refresh per closed M15 bar** — the live `ProcessSymbol` condition (`newM15 \|\| newM1`) |
| Analysis pipeline | copy of `Runtime::RefreshLiquidity` | **one shared helper** (`Expert/AnalysisPipeline.mqh`) used by both the live runtime and replay |
| Higher timeframes | H4/D1 derived from M15 | **real broker H4/D1 CSVs** when present; DERIVED fallback explicitly labelled |
| State transitions | re-implemented transition calls | captured from the real state machines through a new observer hook |
| Session gating | none (`session=OFF`) | **DST-aware London/NY entry gate** using the measured broker clock |

The production runtime keeps its behaviour: the seam, the observer hook and the
shared analysis helper are no-ops for it (provider/observer unset), and the full
Phase 1 assertion suite still runs (see `PHASE2_FINAL_REPORT.md`).

The Phase 1C engine is retained unchanged as a **legacy** artefact so the Phase 1
evidence stays reproducible; the Phase 2 runner defaults to the production-path
engine (`InpEngineVersion=PRODUCTION`).

### 1.1 Why the seam is not a "convenience hack"
`CSymbolMultiTimeframe::ClosedBars()` is the only bar accessor the strategy
classes use. With a provider attached it returns **the same shape of data the
live cache returns** (chronological, closed bars, capped to the live history
depth: M1 900 / M15 600 / H4 400 / D1 250 / H1 400 / M5 600 / W1 120). The
provider's contract is enforced by a watermark: a bar is visible only when
`bar.time + PeriodSeconds(tf) <= simulatedTime`, so no strategy can see a bar
before it closed (regression-tested: RP2-001).

---

## 2. Data

Real broker history exported from the user's own terminal through the
MetaTrader5 Python IPC bridge (details, hashes and validation:
`PHASE2_DATA_READINESS.md`).

* Research labels vs broker symbols: **XAUUSD → `XAUUSDm`**, **EURUSD → `EURUSDm`**.
  CSV file names use the research labels; the exact broker identity is preserved
  in the manifest and metadata.
* Simulated window: **2026.06.10 00:00 .. 2026.12.10 00:00** (broker server clock).
* Warm-up: M15/H4/D1 from **2025.06.10** (~18 months) so the replay's history
  depth matches the live cache; M1 from **2026.04.26**.
* Timezone: the CSV timestamps are the terminal's **server-clock** bar-open
  labels (verified against timezone-aware API requests and against the broker's
  D1 bars, which all sit at 00:00).
  The measured server-vs-UTC offset at export time was **0 minutes**; the
  intraday grid shift observed in the data around the end of October is the
  US-DST **market session** shift, not a broker clock change. The session gate
  is therefore configured with `brokerGmtOffsetMinutes=0` and
  `brokerDstPolicy=NONE` (the city zones, London and New York, carry their own
  DST rules).

---

## 3. Replay mechanics

### 3.1 Clock and event ordering
For every symbol the engine walks the **merged setup-timeframe timeline** of the
simulated window (12,572 M15 bars for EURUSD, 11,987 for XAUUSD). For each M15
bucket it:

1. evaluates at every M1 close **strictly inside** the bucket (sub-steps), with
   the analysis snapshot as of the previous M15 close — exactly what the live
   timer scan sees between M15 closes;
2. at the bucket close, refreshes the analysis pipeline (structure, liquidity
   map, OB managers, day extremes) and evaluates once more with the new M15 bar
   visible — the live `ProcessSymbol` call where `newM15` and `newM1` are both
   true;
3. consumes the newest closed M1 bar for OB mitigation **after** the strategy
   evaluations (the Phase 1 P1-07 fix), once per closed M1 bar.

No wall clock, no randomness, no account state is read. The same CSVs produce
byte-identical artefacts (verified: `build/phase2/determinism_report.txt`).

### 3.2 Analysis pipeline (identical to live)
`ExternalStructure` is fed the real H4 series, `InternalStructure` the M15
series; the liquidity map is refreshed with the shared
`CAnalysisPipeline::RefreshLiquidity` (previous-day extremes from the real D1
series, recent confirmed M15 swings, inducement levels from internal structure,
and the EXPERIMENTAL equality heuristic only when explicitly enabled — it is
**not** enabled). The M15 OB manager then advances one closed bar.

### 3.3 Cadence optimisation (documented, regression-tested)
Production re-scans the M15 setup window on **every** evaluation while Type 1 is
in `HTF_CONTEXT_READY`. That scan is a pure function of the M15 series and the
liquidity map, both unchanged between M15 closes, and its failure path
(`Wait`) mutates nothing. Re-evaluating it on every M1 close therefore cannot
change any observable outcome, so the replay skips it on M1-only sub-steps
(`pureSkipped` is reported). The switch `fullCadence=true` disables the
optimisation; a verification run compares both modes on a one-month slice and
must produce identical artefacts (`build/phase2/cadence_equivalence.txt`).

This is the **only** behavioural difference introduced by the engine and it is
proven equivalent, not assumed.

### 3.4 Session gate (Phase 2C)
Entries are gated with the authoritative windows interpreted in their own city
clock:

* London **08:00–16:30 Europe/London**
* New York **08:30–17:00 America/New_York**

`CSessionManager` supplies the statutory DST rules (last Sunday of March /
October for London; second Sunday of March / first Sunday of November for New
York), so the weeks where US and EU transitions differ are handled correctly.
`CReplaySessionGate` converts the broker server clock to UTC (two-pass, so the
DST lookup is consistent) and adds a weekend refusal (Saturday/Sunday UTC),
which can only close the gate, never open it. The gate applies to **entries
only** — the live runtime's position management is never gated, and replay has
no management to gate. A rejected entry is recorded with
`reason=OUTSIDE_SESSION` and a `SESSION_CLOSED` note. 100 assertions cover the
gate (`RPS-001…RPS-006`).

### 3.5 Approval path and campaign identity
A strategy signal that reports `ready` goes through the replay equivalent of the
non-risk part of `Runtime::HandleSignal`:

1. session gate (above);
2. duplicate-signal gate (symbol + strategy + side + structure id + OB id + M15 bar time);
3. campaign identity: an approval with no campaign on the symbol opens the
   analysis-only campaign (`NONE → INITIAL_ENTRY`); Type 1 cannot open a second
   campaign while one is bound.

The risk engine, broker validator, margin and execution stages do not exist in
replay and are **not** simulated. Consequently replay cannot close a campaign, so
a symbol can approve at most one campaign per run; this is documented as a
limitation (and is exactly why the Type 2 diagnostic needs a separate run —
see §5).

---

## 4. Two run configurations (both reported)

| Run | `rearmAfterTerminalState` | Purpose |
|---|---|---|
| **A — faithful** | `false` | exactly the implemented production behaviour |
| **B — opportunity diagnostic** | `true` | re-arms a strategy machine that reached `REJECTED`/`EXPIRED` while **no campaign is active**, so a six-month run can measure repeated setup opportunities |

Run A exposed a real defect: production has **no reset path** from
`STRAT_EXPIRED`/`STRAT_REJECTED` (only `ReleaseCampaignBinding` on campaign
close resets strategies), so one expired setup disables that strategy on that
symbol permanently. A Run B diagnostic (re-arm while no campaign is active) was
implemented to isolate that defect from the mechanical SMC rules, but its runs
did not terminate inside the test budget (six-month window, and a one-day window
with the same symptom); the path is therefore **disabled in the delivered
engine** and **no reported number uses it**. All reported counts are Run A.

Neither run relaxes a confirmed rule. Type 3 stays **disabled** in both.

---

## 5. Outcome analysis layer (Phase 2F)
A separate Python layer reads the approved signals plus the raw M1 candles and
asks only "what happened after the theoretical entry". It never feeds back into
the detector and models no fills, slippage, commission, swap, sizing, partials,
break-even or trailing. Conservative rules: the entry reference is the *close* of
the `entryBarTime` bar, tracking starts on the **next** M1 bar, both-side touches
inside one candle are classified **AMBIGUOUS** (never assumed favourable first),
gap-through-stop exits at the bar open, and the primary horizon is 1,440 M1 bars
(24 h). Details: `PHASE2_OUTCOME_ANALYSIS.md`.

---

## 6. Parameters kept unchanged (no optimisation)
Pivot 2/2 · BOS close-only · CHoCH close-only · wick-through + close-back sweep ·
full-wick OB · first-touch mitigation · Type 1 BUY previous M1 swing low / SELL
previous M1 swing high · Type 2 scaling restriction · MT5 tick volume source ·
1 % maximum campaign risk.

Engineering defaults (reported separately, not tuned): `obExpiryBars=200`,
`setupMaxAgeBars=50`, `maxBarsForRetest=10`, `fvgMaxAgeBars=200`,
`inducementEqualityTolerancePoints=2.0` (heuristic disabled), `riskPercent=1.0`
(label only), session windows as specified in §3.4. No combination search was
performed; a single configuration per diagnostic was run.

---

## 7. Determinism and auditability
* no wall clock in any decision or identifier;
* signal ids are a local monotonic counter;
* artefacts are written with a FNV-1a-32 fingerprint over the emitted data lines;
* a second identical run is compared byte-for-byte
  (`tools/phase2/compare_runs.py` → `build/phase2/determinism_report.txt`);
* every input CSV is identified by SHA-256 in `build/phase2/data_manifest.json`.

## 8. Reproduction
```powershell
# 1. export the real history from the running terminal
python tools/phase2/export_mt5_data.py --from 2026.06.10 --to 2026.12.10 --warmup-from 2025.06.10

# 2. validate it
python tools/phase2/validate_data.py

# 3. replay (Strategy Tester, math calculations; the EA does all work in OnInit)
tools/win/run_mt5_tester.ps1 -Expert 'SMC\Phase2\SMC_Phase2_ReplayEA' `
    -DoneFile 'smc_phase2_replay_report_B_rearm.txt' -Symbol EURUSD -Period M15 `
    -FromDate 2026.06.10 -ToDate 2026.07.10 -SetFile 'P2_B_rearm.set'

# 4. summaries + visual index
python tools/phase2/make_summaries.py

# 5. per-signal outcome study (separate layer)
python tools/phase2/outcome_study.py --signals build/phase2/signals.tsv `
    --data-dir SMC/replay --out-dir build/phase2 --horizon-bars 1440
```
