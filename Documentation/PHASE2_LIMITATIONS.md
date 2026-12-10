# PHASE 2 — LIMITATIONS

Every limitation below was observed while producing the Phase 2 evidence. None of
them is hidden in the result documents; each result document points here.

---

## 1. What the replay is, and is not

| Ist | Ist NICHT |
|---|---|
| a deterministic bar-by-bar replay of the **signal lifecycle** of the real strategy classes | a backtest |
| an evidence chain per approved signal (structure → POI → liquidity → sweep → confirmation → OB → retest) | a fill simulation |
| a mechanical stage census (how far setups progress, and where they stop) | a profitability estimate |
| a faithful reproduction of the production evaluation cadence (every closed M1 bar) | a model of spread, slippage, commission, swap or sizing |

The engine never sends an order, never sizes a position and imports no
execution/risk/portfolio module. `signals.tsv` rows are **theoretical signal
approvals**, not trades.

---

## 2. Data limitations

1. **One broker, one account, one time window.** Exness-MT5Trial7 demo,
   account 4346****, 2026.06.10–2026.12.10. Candles differ between brokers;
   the source identity (broker symbol `XAUUSDm`/`EURUSDm`, digits, point, tick
   size, contract size, spreads) is preserved in
   `build/phase2/data_manifest.json`. The result must not be generalised to
   another feed without re-exporting.
2. **Broker-side halts inside the window** (XAUUSD): 2026.09.07 18:27–22:01,
   2026.11.26 19:29–23:01 (Thanksgiving), 2026.12.08 19:19–19:31 — 435 M1 bars
   (0.24 %) and 28 M15 bars (0.23 %). EURUSD M1 has 58 missing bars (0.03 %).
   These are market/halt gaps, not file defects; they are reported with line
   numbers in `PHASE2_DATA_READINESS.md`. No bar was interpolated, repaired or
   invented.
3. **Session calendar of this broker** is Sun–Fri (six D1 bars per week) and gold
   has a daily ~1 h break (21:00–22:00 server, 22:00–23:00 after the US-DST
   shift). These are classified as expected breaks, not missing data.
4. **Clock convention.** CSV timestamps are the terminal's server-clock labels.
   The measured server-vs-UTC offset was 0 minutes at export time, and the
   observed grid shift is the US-DST market-session shift. The session gate
   therefore runs with `brokerGmtOffsetMinutes=0` and `brokerDstPolicy=NONE`.
   If this broker changes its server clock rule, the gate configuration must be
   re-measured — the gate is configurable for exactly that reason.
5. **Tick volume is MT5 tick volume**, not exchange volume (spec §1.6). It is
   only used by Type 3, which is disabled.

---

## 3. Engine / fidelity limitations

1. **No risk, portfolio or execution gates.** The live `HandleSignal` applies
   campaign risk, portfolio cap, daily-loss limit, broker validation and
   execution. Replay applies only session, duplicate and campaign-identity gates.
   A replay approval therefore means "every mechanical analysis gate passed",
   not "the live EA would have traded".
2. **Campaign lifecycle is one-way.** With no fills there is no campaign close,
   so at most **one campaign per symbol per run** can be approved, and the
   campaign-binding gate then blocks further Type 1 approvals on that symbol.
   Consequence: approved-signal counts are **not** an opportunity count. The
   stage census (`state_transitions.tsv`) is the correct measure of opportunity.
3. **No re-arm after a terminal strategy state (production behaviour).** The
   production code has no reset path from `STRAT_EXPIRED`/`STRAT_REJECTED`
   except a campaign close. Run A reproduces this faithfully and therefore stops
   testing a symbol after its first expired setup. Run B applies an explicit,
   default-off diagnostic re-arm to measure opportunities. Run B counts are
   **not** production output. See `PHASE2_SIGNAL_ANALYSIS.md`.
4. **Cadence optimisation.** On M1-only sub-steps the engine skips a
   provably-pure repeated M15 scan (see `PHASE2_METHODOLOGY.md` §3.3). A
   verification run with `fullCadence=true` produces identical artefacts.
5. **Derived timeframes.** H4 and D1 are real broker series. H1, M5 and W1 are
   **DERIVED** from M15/M1/D1 (deterministic aggregation, complete buckets only)
   because the CSV contract only carries the four series. The strategy classes do
   not read H1/M5/W1 in any decision; they are provided so the production
   readiness gate is satisfied. Every artefact and the summary label them.
6. **No cross-symbol time alignment assumption.** Symbols keep their own
   timestamps; the engine merges the setup timelines and only evaluates a symbol
   when one of its own bars closes.
7. **The Phase 1C port is retained, not used.** It stays in the tree so Phase 1
   evidence remains reproducible; the Phase 2 runner defaults to the
   production-path engine (`InpEngineVersion=PRODUCTION`). The parity audit
   documents why the port's output must not be used as validation evidence.

---

## 4. Session-gate limitations

1. The gate is an **entry** gate only. Replay has no position management, so
   "management is never gated" is a design property of the live runtime, not
   something replay can demonstrate.
2. `CSessionManager` has no market-calendar rule, so the replay gate adds a
   weekend refusal (Saturday/Sunday UTC). That rule can only close the gate,
   never open it.
3. Entries are evaluated against the **bar-close** instant of the decision bar.
   A live tick could arrive marginally earlier or later inside the second.
4. Holiday calendars are not modelled; a holiday is simply a period with no bars.

---

## 5. Outcome-study limitations (Phase 2F)

1. The entry is **theoretical**: the close of the entry-reference M1 bar. No
   fill, no spread, no slippage, no commission, no swap.
2. If both the stop and the target are touched inside one M1 candle, the outcome
   is classified **AMBIGUOUS** and counted separately; the favourable side is
   never assumed.
3. The primary horizon is 1,440 M1 bars (24 h). A signal that reaches neither
   level by then is `EXPIRED` (open), not a loss or a win. Another horizon is
   reported only if explicitly stated.
4. R multiples are gross and theoretical; they are **not** an equity curve and
   **not** a profitability claim.
5. Type 2 defines no structural target (`targetPrice=0`), so its outcomes can
   only be STOP / EXPIRED / AMBIGUOUS-by-stop; this is reported, not worked
   around.

---

## 6. Statistical limitations

1. The evidence is **descriptive**: stage counts, rejection reasons, signal
   frequencies and theoretical outcomes over a single six-month window on two
   instruments. No confidence interval, no out-of-sample split, no Monte Carlo,
   no significance test is claimed.
2. Sample sizes of approved signals are small by construction (§3.2). Anything
   derived from a handful of signals is reported with its `n`.
3. No parameter was optimised. The single configuration used for each
   diagnostic is recorded in the run report and in `PHASE2_METHODOLOGY.md` §6.

---

## 7. Environment limitations

1. The `/config` startup **script/Expert** mechanism did not initialise
   programs on this terminal build; the export and the replay therefore run as
   EAs inside the Strategy Tester (math calculations), which is the same
   mechanism Phase 1 used for its test harness.
2. The MT5 Python bridge requires the terminal to be running and logged in; the
   export is reproducible only while the broker still serves the same history.
3. `build/` is git-ignored (`build/*`), so the Phase 2 evidence under
   `build/phase2/` is generated, not versioned. It is reproducible with the
   commands in `PHASE2_METHODOLOGY.md` §8.
4. No live trading was enabled, no order was sent, and nothing was committed,
   pushed or deployed in Phase 2.
