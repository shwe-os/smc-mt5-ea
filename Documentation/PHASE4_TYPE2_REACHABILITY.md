# PHASE 4B — TYPE 2 REACHABILITY AND THE OB-FRESHNESS RACE

**Question:** is Type 2 (scaling-only) mechanically reachable, and are the 19,080
`OB_ALREADY_MITIGATED` / 7,297 `INVALID_STOP_LOSS` rejections implementation
defects, ordering defects, or legitimate strategy rejections under the confirmed
rules?

**Method:** read the production Type 2 path line by line; then instrument the
replay research layer to record, for every Type 2 refusal, the liquidity level,
the OB zone/state/touch count/mitigation time and the current M1 bar
(`type2_diagnostics.tsv`, research flag, decision-neutral); then analyse 1,201
refusals from a one-month real-data diagnostic window (2026.06.10–2026.07.10).

Artefacts: `build/phase4/type2/` (`type2_diagnostics.tsv`, `run_report.txt`),
`Documentation/PHASE4_CAMPAIGN_LIFECYCLE.md`,
`Documentation/PHASE4_SIGNAL_ANALYSIS`-equivalent numbers in
`build/phase4/lifecycle2/`.

---

## 1. The production Type 2 path (traced in source)

`MQL5/Include/SMC/Strategies/Type2Scaling.mqh` (evaluated only when a campaign
exists, `Runtime.mqh` line ~379):

| # | Step | Source | Bar/timeframe | Closed-bar? | Evidence expiry | Can it repeat? |
|---|---|---|---|---|---|---|
| 1 | campaign gates (`campaignId`, `CAMP_SCALING_BLOCKED`) | `Type2Scaling.mqh:137-142` | — | — | campaign | per evaluation |
| 2 | swept CONFIRMED inducement level within `ObExpiryBars` horizon | `:158-195` | liquidity map (M15-driven) | yes | 24 h / `ObExpiryBars` | yes, until setup expires |
| 3 | legal path `HTF→POI→WAITING→LIQUIDITY_CONFIRMED` | `:197-213` | — | — | setup age | once per sweep |
| 4 | optional CHoCH record | `:215-223` | M1 | yes | — | each evaluation |
| 5 | M1 OB = last opposite candle before the newest closed bar | `StrategyHelpers::FindPrecedingOrderBlock(m1,n1,n1-1,side,8)` | M1 | yes | — | once per evaluation |
| 6 | degenerate-zone / displacement guards | `:233-236` | M1 | yes | — | — |
| 7 | register OB → legal path `LIQUIDITY_CONFIRMED→ENTRY_CONFIRMATION→WAITING_FOR_RETEST` (D9 fix) | `:251-260` | — | — | — | once per setup |
| 8 | OB freshness (`IsFresh` = `OB_FRESH` only) | `:262-268` | M1 manager state | — | **first wick touch consumes it** | each evaluation |
| 9 | retest = *current* bar wick into zone **and** close back outside | `StrategyHelpers::OrderBlockRetested(m1,n1-1,ob,side)` | the **newest closed M1 bar only** | yes | — | each evaluation |
| 10 | stop-side guard (D2) | `:270-283` | computed | — | — | each evaluation |
| 11 | hand to risk validation | `:285-294` | — | — | — | once |

Two rules interact here: **immutable first-touch mitigation** (`OrderBlock
→ OB_MITIGATED` on the first wick that enters the full-range zone; spec §1.4) and
**retest = one specific bar** (the newest closed bar must simultaneously wick in
and close back out). The evaluation order in both the live runtime and the replay
is: strategy evaluation **first**, mitigation pass **after** (`Runtime::ProcessSymbol`
and `ReplayEngineProduction::EvaluateAt`), so the retest bar itself is still
FRESH while it is evaluated. That ordering is correct (Phase 1 defect P1-07).

## 2. What the real data shows (1,201 refusals, one month)

| Reason | Count | Geometry |
|---|---|---|
| `OB_ALREADY_MITIGATED` | **682** | `obState=MITIGATED` · `obTouchCount=1` · mitigation time recorded in all 682 · **median `barsSince` = 1** |
| `INVALID_STOP_LOSS` | **250** | current bar closed **outside** the OB zone in all 250 (141 above `obHigh`, 109 below `obLow`; **0 inside**) |
| `SETUP_EXPIRED` | 269 | no engineered sweep / no retest inside the bounded windows |

**Finding 1 — the OB is consumed one bar after registration.** In every one of
the 682 freshness refusals the OB has exactly one touch and a mitigation
timestamp, with a median of one bar since the setup started. Because a touch —
even a wick that does not close back — latches `OB_MITIGATED` permanently, and
because the retest test only inspects the newest bar, Type 2's entry window is
effectively **one bar wide**: the bar immediately after registration must both
enter the zone and close back out of it. That is a **legitimate consequence of
the confirmed first-touch rule**, not an implementation or ordering defect (the
retest bar is evaluated before mitigation, as required).

**Finding 2 — the selected OB is often already behind price.** In all 250
stop-side refusals the current close is outside the OB zone, i.e. the OB that
`FindPrecedingOrderBlock` returns (the last opposite candle before the current
bar) sits on the wrong side of the entry, so the structural stop would be on the
profit side. The D2 guard correctly refuses these. Again **legitimate under the
current rules**, but it shows Type 2's OB selection can return a stale zone.

**Finding 3 — zero scale-ins are therefore expected, not forced.** In the
six-month research run with closed campaign lifecycle: 6,161 Type 2 refusals and
**0 approved scale-ins** (`scaleIns=0` in every campaign). Type 2 is **evaluated**
(29,357 setups reached the retest stage in Phase 3; 6,161 refusals here) but is
**not reachable end-to-end** under the confirmed rules.

## 3. Is this an implementation defect?

No. The three candidate defect hypotheses were each tested and rejected:

| Hypothesis | Test | Verdict |
|---|---|---|
| Mitigation pass runs **before** the retest evaluation | code path audit + Phase 3 evidence (OB `FRESH`, `touchCount=0` at approval) | **not a defect** — mitigation is after evaluation |
| The same bar is used for both mitigation and retest | `OrderBlockRetested` reads only `n1-1`; mitigation consumes it afterwards | **not a defect** |
| Stop derived from the wrong structural level | stop = `ob.low` (BUY) / `ob.high` (SELL) via `StopForSide`; refusals occur exactly when that level is on the profit side | **not a defect** |

## 4. Decision

**Type 2 status: `REQUIRES_SPEC_CLARIFICATION`.**

Mechanically valid but not reachable under the confirmed rules. Resolving it
requires a written strategy decision, not a code change:

1. May a scaling entry use an OB that has already been touched once (i.e. is
   "fresh" a requirement for scaling), or must the scale-in use the OB that
   formed on the sweep bar itself (same-bar retest)?
2. Or should Type 2 re-select an OB after the first touch, and if so under which
   rule?
3. Or is Type 2 intentionally inert unless a campaign already holds a winning
   position (in which case its zero count in this window is expected)?

Until one of these is authorised, **Type 2 remains disabled** (it is already off
by default in the live configuration and is reported as unvalidated). No rule
was relaxed, no gate was removed, and no signal was forced.

## 5. What would change this conclusion

* A specification clarification as above.
* Evidence from a trend-following regime where the sweep bar does **not** wick
  into the OB region (regime-conditional reachability).
* A forward/demo shadow run that observes a same-bar retest (probability is low
  but not zero — it is the only admissible path).
