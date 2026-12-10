# PHASE 2 — SIGNAL ANALYSIS (2D / 2E)

**Configuration under test (one run, no optimisation):**
production-path replay engine · XAUUSD + EURUSD · simulated window
**2026.06.10 00:00 – 2026.12.10 00:00** (broker server clock) · setup M15 ·
execution M1 · bias H4 (real broker candles) · **Type 1 enabled, Type 2 enabled,
Type 3 disabled** · DST-aware London/New York entry gate ON · real H4/D1 ·
engineering defaults unchanged (`obExpiryBars=200`, `setupMaxAgeBars=50`,
`maxBarsForRetest=10`, `fvgMaxAgeBars=200`, equality heuristic OFF, 1 % risk
label).

Artefacts: `build/phase2/signals.tsv`, `state_transitions.tsv`,
`rejections.tsv`, `counters.tsv`, `summary.txt`, `per_strategy_summary.tsv`,
`per_symbol_summary.tsv`, `per_session_summary.tsv`, `rejection_reasons.tsv`,
`session_exposure.tsv`, `setup_durations.tsv`, `visual_review_index.tsv`.
Run report: `build/phase2/A_faithful/run_report.txt`.

> Counts below are **mechanical stage counts**, not profitability evidence.

---

## 1. Headline result

| Metric | Value |
|---|---|
| Symbols replayed | 2 (XAUUSD, EURUSD) |
| M15 setup bars replayed | **24,559** (11,987 + 12,572) |
| M1 bars in the simulated window | **367,577** (179,503 + 188,074) |
| Strategy evaluations | **367,708** (M15 24,559 + M1 343,149) |
| Approved signals | **1** (XAUUSD, Type 1, SELL, New York) |
| Actionable rejections recorded | **2** (both `SETUP_EXPIRED`) |
| State transitions recorded | **17** |
| Future-bar read attempts | **0** |
| Duplicate bars | **0** |

**The SMC rules identified and approved one complete setup on real broker data.**
The Phase-1 statement "no synthetic fixture reached a complete approved signal"
is now resolved for Type 1 on real data — the chain closes end to end. The small
number of signals is not a market verdict: it is a direct consequence of the two
production defects in §5, which stop a symbol after its first terminal state.

---

## 2. Stage census (2D)

Per strategy (`per_strategy_summary.tsv`):

| Stage | Type 1 | Type 2 |
|---|---|---|
| HTF context ready | 2 | 1 |
| Setups identified (valid POI) | **2** | 0 |
| Waiting for price | 2 | 0 |
| Liquidity sweep confirmed | 2 | 0 |
| Structure/breakout confirmed | 2 | 0 |
| Entry OB identified | 2 | 0 |
| Handed to risk validation (strategy approved) | **1** | 0 |
| Expired | 1 | 1 |
| Rejected (actionable) | 0 | 0 |
| **Approved signals** | **1** | **0** |

Context counters at end of run (`counters.tsv`):

| Metric | XAUUSD | EURUSD |
|---|---|---|
| Liquidity levels tracked | 256 (cap) | 256 (cap) |
| Liquidity levels swept | 89 | 76 |
| M15 order blocks registered | 1 | 1 |
| M15 OBs mitigated | 1 | 1 |
| M1 order blocks registered | 1 | 1 |
| M1 OBs mitigated | 1 | 1 |
| POIs registered | 1 | 1 |
| Strategy evaluations | 179,617 | 188,091 |

The sweep counts (89 / 76) show the liquidity engine was actively tracking and
confirming sweeps throughout the window. The OB/POI counts stay at one per symbol
**because the strategy state machine is never re-armed after its first terminal
state** (§5, defect D1) — not because the market produced nothing else.

### 2.1 Rejections by reason (`rejection_reasons.tsv`)

| Strategy | Reason | Count |
|---|---|---|
| TYPE_1_CONSERVATIVE | `SETUP_EXPIRED` — "M1 OB not retested in time" | 1 (EURUSD, 2026.06.10 03:58) |
| TYPE_2_SCALING | `SETUP_EXPIRED` — "no engineered liquidity sweep in time" | 1 (XAUUSD, 2026.06.10 16:38) |

No `OUTSIDE_SESSION` rejection occurred because no strategy reached `ready`
outside a session window (the one approval was inside New York). Transient
"waiting" conditions are deliberately not recorded, exactly like the live
runtime's `LogReject`.

### 2.2 Separating the four states the brief asks for

| Category | Where it appears |
|---|---|
| **No setup** | no transition to `POI_IDENTIFIED` (Type 2 on both symbols) |
| **Waiting** | `WAITING_FOR_PRICE`, `WAITING_FOR_RETEST` — transient, not logged |
| **Invalid setup** | not observed (`REJECTED` count = 0) |
| **Expired setup** | 1 Type 1 (EURUSD), 1 Type 2 (XAUUSD) |
| **Approved setup** | 1 Type 1 (XAUUSD) |

---

## 3. The approved signal — full evidence chain (2E)

`signalId=1`, `XAUUSD`, `TYPE_1_CONSERVATIVE`, **SELL**, session **NEWYORK**,
decision time `2026.06.10 15:48:00`.

| Chain link | Value | Source |
|---|---|---|
| HTF bias (H4 external structure) | **BEARISH** | `htfBias`; bias bar `2026.06.10 08:00` (`htfBiasTime`) |
| POI (M15 order block) | `4173.680 – 4186.372`, registered `2026.06.10 13:45` | `poiLower/poiUpper/poiTime` |
| Liquidity level swept | previous high at **4130.902** | `sweepLevel`, `sweepTime=15:46` |
| Sweep candle (M1) | `2026.06.10 15:46` — previous HIGH sweep (SELL direction, spec §1.5) | `sweepTime`, transitions |
| Breakout / BOS confirmation | close beyond `4121.971` at `2026.06.10 15:47` | transition `LIQUIDITY_CONFIRMED → ENTRY_CONFIRMATION` |
| CHoCH reference (internal structure) | last CHOCH `2026.06.09 19:30` | `chochTime` |
| Entry order block (M1) | high **4130.985**, low **4126.088**, OB candle `2026.06.10 15:46`, state **FRESH**, touchCount **0** | `obHigh/obLow/obTime/obState/obTouchCount` |
| OB freshness at approval | **FRESH / touch 0** — proves the P1-07 mitigation ordering (mitigation consumed *after* evaluation) holds on real data | `obState` |
| Retest | M1 bar `2026.06.10 15:47` closed back beyond the zone | `entryBarTime` |
| Entry reference (theoretical) | **4121.576** = close of the `15:47` M1 bar | `entryPrice`, `entryBarClose` |
| Structural stop reference | **4130.985** (OB high for a SELL) | `stopPrice` |
| Target reference | **4173.680** (= POI lower edge) — **on the wrong side of entry, see §5 D2** | `targetPrice` |
| Gates passed | session (New York), duplicate gate, campaign identity | transitions, `session` |
| Approval reason | `Type1 sequence complete` → `RISK_VALIDATION` | `note`, `state` |
| Setup duration | 48 min from `POI_IDENTIFIED` (15:00) to approval (15:48) | `setup_durations.tsv` |

The chain is reconstructable from IDs/timestamps alone: `poiId=1`, `obId=1`,
`structureId=0` (BOS level id not emitted by the strategy), `liquidityId=0`
(the mandatory Type-1 sweep is a *swing* sweep, not a registered liquidity
level; the swept level price/time are recorded in `sweepLevel/sweepTime`).

---

## 4. Per-symbol and per-session frequency

`per_session_summary.tsv` + `session_exposure.tsv` (session denominator =
M15 bars inside each window, computed with the same DST rules):

| Symbol | Session | M15 bars in window | Approved signals | per 1,000 bars |
|---|---|---|---|---|
| XAUUSD | London | 4,454 | 0 | 0.00 |
| XAUUSD | New York | 2,801 | 1 | 0.36 |
| XAUUSD | outside | 4,732 | 0 | 0.00 |
| EURUSD | London | 4,454 | 0 | 0.00 |
| EURUSD | New York | 2,862 | 0 | 0.00 |
| EURUSD | outside | 5,256 | 0 | 0.00 |

Both setups were identified inside the New York window (EURUSD 02:45–03:58
server = 22:45–23:58 New York *previous day*… see the note below) — careful
reading is required:

* the **XAUUSD** chain ran 15:00–15:48 server = **11:00–11:48 New York** →
  inside New York (and inside London).
* the **EURUSD** chain ran 02:45–03:58 server = **22:45–23:58 New York previous
  day** → **outside both sessions**; its expiry occurred outside the session
  window. The setup was nevertheless *built* from M15 structure that formed
  outside the session windows; only the entry gate is session-restricted.

Market-condition split (from `htfBias`): the single approval occurred with
**BEARISH** H4 bias; the EURUSD expired setup had **BULLISH** bias. No
conclusion about "which condition works" can be drawn from n=1 (see
`PHASE2_LIMITATIONS.md` §6).

---

## 5. Defects found (diagnosis, not rule changes)

These are implementation defects exposed by real data. **No confirmed mechanical
rule was changed to obtain them.**

### D1 — HIGH — a terminal strategy state permanently disables the strategy on that symbol
`CStrategyStateMachine` allows `REJECTED/EXPIRED → IDLE`, but production never
takes that edge: the only reset path is `CExpertRuntime::ReleaseCampaignBinding`
(called when a campaign closes). A setup that expires with **no campaign active**
therefore leaves the machine in `STRAT_EXPIRED` forever.

Evidence: both symbols reach a terminal state on the **first day** of a
six-month window (EURUSD `EXPIRED` 03:58, XAUUSD Type 2 `EXPIRED` 16:38) and
never produce another setup or transition for the remaining ~183 days
(`state_transitions.tsv` has 17 rows, all on 2026.06.10; `pois=1`, `m15_obs=1`
per symbol).

Impact: approved-signal and setup counts are **opportunity-capped at one per
symbol per run**, and most of the six-month window is not actually exercised.
This is the single most important Phase 2 finding: the detector's reach is
limited by its own state bookkeeping, not by the market.

Status: **reported, not fixed** (fixing it changes production behaviour and
requires authorisation). A default-off diagnostic switch
(`rearmAfterTerminalState`) was implemented to measure opportunities with the
state machine re-armed, but the diagnostic runs did **not terminate inside the
test budget** (six-month window, and a one-day window with the same symptom), so
the path was never validated. It is therefore **disabled in the delivered
engine** (`MaybeRearm` returns immediately) rather than shipped as an unverified
switch that can hang. **No result in this document depends on it**, and the
switch remains a candidate for the Phase 3 defect fix in D1.

### D2 — HIGH — Type 1 target reference can be on the wrong side of the entry
`CType1Conservative::ComputeTarget` returns `poi.lower` for a SELL and
`poi.upper` for a BUY. When price has already moved away from the POI before the
M1 retest (here: entry 4121.576, POI 4173.680–4186.372 **above** entry), the
target for a SELL ends up **above** the entry. The mechanical sequence is still
internally consistent (stop above entry, both derived from the OB), but the
target is not a profit target.

Evidence: `signals.tsv` row 1 (`entryPrice=4121.576`,
`targetPrice=4173.680`), confirmed against the raw M1 candle (same close).
The outcome layer classifies it `INVALID_REFERENCES` and refuses to compute R
statistics (`PHASE2_OUTCOME_ANALYSIS.md`).

### D3 — MEDIUM — `ENTRY_CONFIRMATION` has no expiry counter
Type 1 step 6 (`FindPrecedingOrderBlock`) returns `Wait` without incrementing
`barsSince` and without an expiry test, so a symbol that reaches
`ENTRY_CONFIRMATION` and never finds a preceding OB stays there indefinitely,
re-evaluating every M1 bar. Not observed as a stuck state in this run (both
symbols progressed past it), but it is a code-level hole of the same class as D1.

### D4 — MEDIUM — Type 2 cannot be exercised without a live campaign
Type 2 is scaling-only by design and production only evaluates it when
`campaignId != 0`. It was armed once by the XAUUSD campaign and expired with "no
engineered liquidity sweep in time"; the `CAMP_SCALING_BLOCKED` gate is never
set in replay because it is a risk-engine state. **Type 2 was therefore
evaluated but its full sequence was never reachable in this run** — a structural
result, not a market result.

### D5 — INFORMATIONAL — replay campaign lifecycle is one-way
No fills → no campaign close → at most one campaign per symbol per run. See
`PHASE2_LIMITATIONS.md` §3.2.

---

## 6. What these numbers do and do not establish

**Established:** on real Exness history, the implemented Type 1 sequence can
identify a valid M15 POI, confirm the mandatory previous-high sweep on M1,
confirm the breakout, register the resulting M1 OB as FRESH, detect the retest,
pass the session/duplicate/campaign gates and approve a signal with a complete,
reconstructable evidence chain and a defined structural stop.

**Not established:** that the strategy is profitable, that one signal is
representative, or that the absence of further signals reflects market
conditions. D1 explains the absence mechanistically: the strategy stopped
looking.

**Root-cause attribution for the low count** (the brief asks for exactly this):
**implementation defect (D1), not market conditions, not data limitations, and
not an over-restrictive confirmed rule.**
