# Phase 1F — Risk & Exit Configuration Audit

**Scope:** the risk/exit configuration surface of the SMC Multi-Symbol EA, plus the exit layer's
decision predicates.
**Mode:** read-only audit. **No production file under `MQL5/Include/**` or `MQL5/Experts/**` was
modified by this audit** (other phase agents edited some of those files concurrently — see the drift
warning below). The only files written by Phase 1F are this document and
[`MQL5/Tests/Unit/Test_RiskExit.mqh`](../MQL5/Tests/Unit/Test_RiskExit.mqh).
**Trading:** live execution was not enabled, Type 3 was not enabled, the 1% ceiling was not changed,
the Strategy Tester was not run and `terminal64.exe` was not launched.

## Audit snapshot (line numbers are valid for exactly these files)

| File | MD5 |
|---|---|
| `Core/Config.mqh` | `49e9c4521c8de599d17a20d911596a31` |
| `Core/Constants.mqh` | `296272a15c9765bf2ab5eec3d51af638` |
| `Risk/RiskManager.mqh` | `3ef83785be9a230d1c32ec91254892e6` |
| `Risk/PositionSizer.mqh` | `58d57c62a07bc52eb7fba78fc11c7e4f` |
| `Risk/CampaignRisk.mqh` | `1bc1ecd6f96e7b215c7f89ddc95f2283` |
| `Risk/PortfolioRisk.mqh` | `ee2ee8d7930b97db92bb0485886fc7f4` |
| `Execution/PositionManager.mqh` | `a522257b3994f1418305628123d7950d` |
| `Execution/OrderValidator.mqh` | `c46a8bcce8b58337c23aecfc35ced3d8` |
| `Execution/TradeExecutor.mqh` | `2f9896cb9e30e02ab34a49e48a6f9c89` |
| `Analytics/PerformanceMetrics.mqh` | `1f434a596652d480920d91ee1c3e3849` |
| `Expert/Runtime.mqh` | `14a8a27ec77f6572347c4a45beada2d9` |
| `Strategies/Type1Conservative.mqh` | `466f1a1b8c5b1126f99d6c131b70a8de` |
| `Strategies/Type2Scaling.mqh` | `d0d631ef439e8f22f830ad90c5bdd639` |
| `Strategies/Type3LiquidityHunt.mqh` | `a7fa02c1596399f222f28981b690eb3d` |
| `Experts/SMC/SMC_MultiSymbol_EA.mq5` | `9ea1d61a448db6182f7eb9f8fd4caefd` |

**Snapshot drift warning.** Several production files were edited by other phase agents *during*
this audit: `Config.mqh`, `Expert/Runtime.mqh`, `Experts/SMC/SMC_MultiSymbol_EA.mq5` and the three
strategy files all changed at 07:02 on 2026-12-10 (`Config.mqh` gained the per-session
`LondonTimeZone`/`NyTimeZone` split plus the warning-only `AllowExperimentalEqualityLiquidity` flag at
`Config.mqh:110`, `:158`, `:260-262`). Every line number below was re-verified against the hashes
above at 07:10; **re-verify before merging** if any of those files moves again. The two new
`Config.mqh` fields do not change any gate discussed here (the experimental flag adds a warning only,
and the timezone split is validated at `Config.mqh:220-231`).

**Classification legend**

* **engineering default** — an implementation choice the specification does not define. Never
  validated, never optimal. Only a starting value an operator must consciously accept or change.
* **broker** — a value whose meaning depends on the broker's symbol/account contract.
* **experimental** — provisional evidence; ships disabled or with a placeholder.
* **immutable** — a confirmed mechanical rule or hard ceiling (compile-time constant in
  `Core/Constants.mqh`).

**"Can it change the original strategy?"** is answered *No* when the value cannot alter a confirmed
mechanical rule (2/2 pivots, close-confirmed BOS/CHoCH, wick-sweep-with-close-back, full-wick OB,
first-touch mitigation, tick-volume source, 1% ceiling). It is answered *Yes (exposure)* when the
value changes the account-risk envelope without touching strategy logic.

---

## 1. MECE table — every shipped engineering default

One row per default. Columns are exactly the ones requested.

| Parameter | Current value | Actual behaviour (file:line) | Affects entry eligibility? | Affects exits? | Can it change the original strategy? | Classification | How it is tested (test ID) |
|---|---|---|---|---|---|---|---|
| `StopLossBufferPoints` | `10.0` | Added to `SpreadBufferPoints` and converted to price (`RiskManager.mqh:55-61`); the sum is applied by `ApplyStopBuffer` **away from entry** (`RiskManager.mqh:48-53`, used at `:114-115`). Never used to *narrow* a stop. | Yes — the stop distance sets the sized volume and can trip the broker stop-distance gate (`RiskManager.mqh:185-193`) | Yes — it defines 1R, therefore break-even/trailing/partial thresholds | No — engineering buffer on a structural level | engineering default | `RE-012a–k` (arithmetic + monotonicity), `RE-012l`/`RE-012o` (sum + no-quote behaviour) |
| `SpreadBufferPoints` | `2.0` | Only ever added to `StopLossBufferPoints` (`RiskManager.mqh:60`). Not validated at all; a negative value cannot tighten the stop because `ApplyStopBuffer` takes `MathAbs` (`RiskManager.mqh:51`) but it does shrink the total buffer toward zero. | Yes (via the stop distance / volume) | Yes (via 1R) | No | engineering default | `RE-012a`, `RE-012c`, `RE-012g–j`, `RE-012l` |
| `RewardRisk` | `2.0` | Multiply stop distance to place the TP (`RiskManager.mqh:64-83`, `:130`). A TP closer than 10 % of the stop distance is silently dropped to "no TP" (`RiskManager.mqh:133-139`). Ignored by `TP_STRUCTURE`/`TP_NONE` (`RiskManager.mqh:78-82`). | No | Yes — TP placement / whether a TP exists | No | engineering default | `RE-002o–u` (exact TP arithmetic, 2.0 / 1.5 / TP_NONE / TP_STRUCTURE / zero-distance guard), `RE-002k` |
| `MaxConcurrentCampaigns` | `8` | Passed to `CCampaignRisk::Init` (`Runtime.mqh:696`); the real gate is `CampaignRisk.mqh:184-189` (`REJ_CAMPAIGN_LIMIT`), counting only **active** campaigns (`:161-167`). `CPortfolioRisk::CanStartCampaign` has the same check (`PortfolioRisk.mqh:119-125`) but **has no production call site**. In the live path the check runs only when the campaign is registered **after** the fill (`Runtime.mqh:455`), and a refusal closes the freshly opened position (`Runtime.mqh:465`). | Pre-trade: **no** (post-fill only) | No | Yes (exposure) | engineering default | `RE-008a–o`; the equity half is broker-bound (see §9) |
| `MaxPortfolioRiskPercent` | `3.0` | Ceiling on total planned open risk across campaigns: `equity*pct/100` vs `TotalOpenRisk()+newRisk` (`PortfolioRisk.mqh:91-109`), called from `RiskManager.mqh:178` inside `BuildPlan`, i.e. **pre-trade**. No upper bound is validated (`Config.mqh:204-205` only requires >0). | Yes — can reject an otherwise valid entry | No | Yes (exposure) | engineering default | `RE-008p–s` (fail-closed guard); the equity comparison itself is broker-bound (see §9) |
| `DailyLossLimitPercent` | `3.0` | Two independent implementations exist (`PortfolioRisk.mqh:70-87`, `PerformanceMetrics.mqh:166-171`) and **neither is called from the runtime**: `CanStartCampaign` (`PortfolioRisk.mqh:112-129`) has no caller, `Runtime.mqh:824-825` only feeds samples/refreshes the baseline. `AddRealisedPnl` (`PortfolioRisk.mqh:59`) and `OnTradeClosed` (`PerformanceMetrics.mqh:110`) are never called either. | **No — currently inert** | No | Yes (exposure) if wired | engineering default (**dead code today**) | `RE-009a–ag` (baseline/reset arithmetic), `RE-008s`; see §5 for the SVOT defect |
| `ObExpiryBars` | `200` | Order-block lookback bound; `<=0` disables the bound (`Type1Conservative.mqh:58-60`, `Type2Scaling.mqh:162-163`). | Yes — an expired OB stops being a valid setup | No | No — engineering staleness bound | engineering default | Not covered here (zone/strategy suites); no exit-layer coupling |
| `FvgMaxAgeBars` | `200` | **No reader anywhere in `MQL5/Include` or `MQL5/Experts`.** It is stored from the input (`SMC_MultiSymbol_EA.mq5:153`) and never consulted; FVG age is not enforced by any module. | No — dead setting | No | No | engineering default (**no-op**) | Documented here; nothing to assert (see defect D-04) |
| `SetupMaxAgeBars` | `50` | Rejects a setup older than N setup-timeframe bars (`Type1Conservative.mqh:224`, `:262`, `:298`). | Yes | No | No | engineering default | Not covered here (strategy suite) |
| `MaxBarsForRetest` | `10` | Rejects the OB-retest wait after N bars (`Type1Conservative.mqh:360`). | Yes | No | No | engineering default | Not covered here (strategy suite) |
| `PartialClosePercent` | `0.0` (off) | When `>0`, closes `volume*pct/100` rounded **down** to the volume step at the earliest configured R milestone (`PositionManager.mqh:387-438`). Skipped (logged) if the computed volume is under the broker minimum or equals the whole position (`:411-422`). No dedicated trigger field exists; the trigger is `BreakEvenTriggerR`, else `TrailingTriggerR` (`:76-82`). | No | Yes — reduces exposure mid-trade | No — it can only ever reduce risk | engineering default | `RE-004a–q` (range), `RE-011i`/`RE-011j` (inert without a milestone) |
| `BreakEvenTriggerR` | `1.0` | At `>=` N·R, moves the stop to `entry ± BreakEvenOffsetPoints` **if** that is a strict improvement (`PositionManager.mqh:441-458`). `0` disables the step (`:441`); negative fails validation (`Config.mqh:243`). Also doubles as the partial-close trigger (`:79`). | No | Yes | No | engineering default | `RE-011a–j`, `RE-011p–q2` (R arithmetic + `>=` boundary) |
| `BreakEvenOffsetPoints` | `2.0` | Offset from entry used by the break-even step (`PositionManager.mqh:446-448`). **Never validated** — a negative value is accepted but remains inert because `Improves` still demands a strictly better stop (`Config.mqh` has no check; gap G-05). | No | Yes | No | engineering default | `RE-011u` (gap assertion), `RE-007a–y` (predicate that contains it) |
| `TrailingTriggerR` | `0.0` (off) | Trailing requires **both** `TrailingTriggerR>0` and `TrailingDistancePoints>0` (`PositionManager.mqh:461`); the stop follows `market ∓ distance` (`:466-468`) only when that is a strict improvement (`:469`). Also a partial-close trigger fallback (`:80`) and a note string in Type 3 (`Type3LiquidityHunt.mqh:329-331`, which mislabels "off" as "config invalid"). | No | Yes | No | engineering default | `RE-003a–m`, `RE-011d–h`, `RE-011t` |
| `TrailingDistancePoints` | `0.0` | The trailing gap (`PositionManager.mqh:466-468`). Validated **only** when `TrailingTriggerR>0` (`Config.mqh:244-245`); a negative value with trigger 0 passes validation and stays inert (gap G-04). | No | Yes | No | engineering default | `RE-003a–m`, `RE-012k` |
| `MaxSpreadPoints` | `50.0` | Entry gate only: `SpreadOk(specs, MaxSpreadPoints, …)` (`OrderValidator.mqh:161-171`, used at `:423-426`). `<=0` **disables** the gate (documented decision, `OrderValidator.mqh:153-171`); corruption (`spread<0`, `!specs.valid`) fails closed. | Yes | No | No | broker / engineering default | `EXE-009a–i` (existing suite, **not duplicated**); `RE-010w` covers the unvalidated-config side |
| `MaxSlippagePoints` | `30` | Passed as the order deviation (`Runtime.mqh:429` → `TradeExecutor.mqh:489`, `0` when `<=0`) and as the close/modify tolerance (`Runtime.mqh:709` → `TradeExecutor.mqh:376`). Never validated. | Yes — affects fill/rejection behaviour | Yes — affects SL-modification acceptance | No (execution quality only) | broker | Not unit-testable (reaches `OrderSend`); documented in §9 |
| `TimerSeconds` | `5` | EA scan interval: `EventSetTimer` with a `<1 → 5` clamp (`SMC_MultiSymbol_EA.mq5:194-196`); `<1` also fails validation (`Config.mqh:246`). The clamp and the validation disagree about what a bad value means (fail-closed vs silently fixed). | Yes — scan cadence, not a rule | Yes — management cadence (`OnTimer` → `ManagePosition`) | No | engineering default | `RE-001-v1–v3` |

### 1b. Adjacent settings read during the audit (same columns, not part of the 18 above)

| Parameter | Current value | Actual behaviour (file:line) | Affects entry eligibility? | Affects exits? | Can it change the original strategy? | Classification | How it is tested (test ID) |
|---|---|---|---|---|---|---|---|
| `RiskPercent` | `1.0` | Hard ceiling enforced twice: `Config.mqh:202-203` (reject `<=0` or `>1.0`) and `CampaignRisk.mqh:118` (clamp to `MAX_CAMPAIGN_RISK_PERCENT`). `BuildPlan` takes `min(BudgetFromEquity, equity*RiskPercent/100)` (`RiskManager.mqh:144-146`). | Yes — sizing/budget | No | No — ceiling is immutable | immutable ceiling, operator-settable below it | `RE-010a–w` |
| `StopLossMethod` | `SL_OB_EXTREME` | **Only `SL_NONE` and `SL_FIXED_POINTS`+buffer have any effect** (`Config.mqh:235-238`). The stop price always comes from the strategy (`Type1Conservative.mqh:374`, `Type2Scaling.mqh:274`, `Type3LiquidityHunt.mqh:321`) and `CRiskManager::BuildPlan` never reads this field — `SL_SWING` and `SL_FIXED_POINTS` are silently identical to `SL_OB_EXTREME`. | Only via validation (invalid value blocks everything) | No (stop is strategy-derived) | Yes — the selector claims a rule it does not implement | engineering default (**partially inert**, defect D-05) | `RE-001-g1-a…-e`, `RE-001k–m` |
| `TakeProfitMethod` | `TP_REWARD_RISK` | Selects the TP formula (`RiskManager.mqh:69-82`) and whether a TP is mandatory at validation (`OrderValidator.mqh:461`). `TP_STRUCTURE` uses the strategy target; Type 2 supplies `targetPrice=0` (`Type2Scaling.mqh:275`), so Type 2 under `TP_STRUCTURE` gets no TP. | No | Yes | No — TP method is explicitly configurable | engineering default | `RE-002o–u` |
| `EnableTrading` | `false` | Master switch. `Validate()` fails when false (`Config.mqh:198-199`); `m_tradingEnabled = cfgOk && EnableTrading` (`Runtime.mqh:651-657`) gates all three strategies (`:719-721`). | Yes — global | No | No | immutable safety switch | `RE-001a`, `RE-001-g1-a…-e` |
| `SMC_PM_MIN_IMPROVEMENT_POINTS` | `1.0` (point) | Minimum improvement required before a stop modification is sent (`PositionManager.mqh:32-35`), used in `Improves` (`:121`). | No | Yes — throttles trailing/break-even modifications | No | engineering default (compile-time, not an input) | `RE-007d`, `RE-007e`, `RE-007o`, `RE-007p` |

---

## 2. Observable behaviour, parameter by parameter

Read from the code, not from the comments. Where a comment and the code disagree, the code is stated.

**`StopLossBufferPoints` = 10.** The stop is never the raw structural level: `BuildPlan` computes
`buffer = (StopLossBufferPoints + SpreadBufferPoints) * point` (`RiskManager.mqh:60`) and moves the
raw stop *away* from entry by that amount (`:48-53`, `:114-115`). On a 5-digit FX symbol that is
12 points = 0.00012 of price. Because the stop distance feeds `CPositionSizer::CalcVolume`, a larger
buffer means a smaller volume for the same 1% budget, and can push the plan under the broker's
`SYMBOL_TRADE_STOPS_LEVEL`, which rejects the entry (`RiskManager.mqh:185-193`). If `SYMBOL_POINT`
is unavailable the buffer becomes 0 and the structural level is used unchanged — no buffer is ever
invented.

**`SpreadBufferPoints` = 2.** Purely additive to the buffer above (`RiskManager.mqh:60`). It is not
validated (`Config.mqh` has no check), so a negative value shrinks the combined buffer; it cannot
*tighten* the stop past the raw level because `ApplyStopBuffer` uses `MathAbs` (`RiskManager.mqh:51`).
A combined buffer of exactly zero leaves the structural stop untouched.

**`RewardRisk` = 2.0.** Only consumed by `TP_REWARD_RISK`
(`RiskManager.mqh:69-77`): `tp = entry ± stopDistance * RewardRisk`. The TP is then sanity-filtered
(`:133-139`): if `tpDistance < 0.1 * stopDistance` or the TP is on the wrong side, the TP is dropped
to 0 (= "no take profit") rather than replaced with an invented one. Consequence: `RewardRisk=0.001`
passes `Validate()` yet produces **no TP at all** — a silent strategy change via a legal
configuration. `TP_STRUCTURE` returns the strategy's structural target verbatim; `TP_NONE` returns 0.

**`MaxConcurrentCampaigns` = 8.** This is *not* a pre-trade gate in the live path. `HandleSignal`
builds the plan, validates it, sends the order and *then* calls `CreateCampaign`
(`Runtime.mqh:455`), which is where the count is checked (`CampaignRisk.mqh:184-189`). If the cap is
already reached, the campaign is refused and the just-filled position is closed
(`Runtime.mqh:463-467`). So the observable behaviour of the setting is "the 9th simultaneous entry
gets opened and immediately closed and logged at ERROR", not "the 9th entry is not attempted". The
intended combined gate `CPortfolioRisk::CanStartCampaign` (`PortfolioRisk.mqh:112-129`), which would
have performed the count check *and* the daily-loss check before sending, is never called.
The counter itself counts **active** campaigns only: closing the last position of a campaign sets
`CAMP_CLOSED` (`CampaignRisk.mqh:300-307`) and frees a slot while `Count()` keeps the historical
record.

**`MaxPortfolioRiskPercent` = 3.0.** Checked before the order is sent, inside `BuildPlan`
(`RiskManager.mqh:178` → `PortfolioRisk.mqh:91-109`): `TotalOpenRisk() + actualRisk` must not exceed
`equity * 3%`. Because each campaign may risk 1%, the portfolio cap binds at 3 full-risk campaigns —
i.e. with the shipped defaults the reachable concurrency is **3, not 8**. Both numbers are
engineering defaults; neither is a confirmed rule, and `Validate()` imposes no ceiling on the
portfolio percentage itself (100% is accepted — gap G-06).

**`DailyLossLimitPercent` = 3.0.** Currently has **no runtime effect at all**. The only production
calls in the timer are `m_metrics.OnEquitySample(...)` and `m_portRisk.RefreshDay(...)`
(`Runtime.mqh:824-825`); no path asks either object whether the limit was breached, and the one
production-adjacent consumer (`RiskManager::BuildPlan`) calls only `AllowAdditionalRisk`, not the
daily gate. Two implementations with different formulas wait to be wired (see §5): a nightly loss
limit that is documented but unenforced is worse than none, because the operator believes it exists.

**`ObExpiryBars` = 200.** Bounds how far back an order block is considered live; `0` removes the
bound (`Type1Conservative.mqh:58-60`, `Type2Scaling.mqh:162-163`). It filters *setups*; it never
touches the exit layer, so it cannot invalidate a stop.

**`FvgMaxAgeBars` = 200.** **Inert.** No module reads the field; FVG staleness is never enforced. It
appears only as an input and an assignment (`SMC_MultiSymbol_EA.mq5:153`). The similar-sounding
`OrderBlockManager::RemoveExpired(now, maxAgeSeconds)` (`OrderBlockManager.mqh:287-302`) is a
different mechanism fed by a caller-computed age, and that caller passes the OB bound, not this one.

**`SetupMaxAgeBars` = 50.** A setup whose `barsSince` exceeds the value is rejected at the three
Type-1 evaluation points (`Type1Conservative.mqh:224`, `:262`, `:298`), and `MaxBarsForRetest` = 10
does the same for the OB-retest wait (`:360`). Both are pure entry filters; neither has an exit
consequence.

**`PartialClosePercent` = 0 (off).** Inert by default: the whole block is skipped when the value is
`0` (`PositionManager.mqh:387`). When set, the trigger is *not* a separate parameter — it is the
earliest configured R milestone (`BreakEvenTriggerR`, else `TrailingTriggerR`, `:76-82`). If neither
milestone is set the partial close stays inert and logs one WARN per position (`:390-402`); it never
invents a trigger. The close volume is rounded **down** to `SYMBOL_VOLUME_STEP`, and the close is
skipped (never rounded up) when the result is below the broker minimum or equals the whole position
(`:408-422`).

**`BreakEvenTriggerR` = 1.0.** At `R >= trigger` the stop is moved to `entry + offset` (buy) or
`entry - offset` (sell) — but **only** if `Improves(...)` says the new stop is strictly better and
still on the protective side of the market (`PositionManager.mqh:441-458`, predicate `:115-136`).
Consequently break-even can never move a stop backwards over one that trailing has already advanced,
and a failed modification keeps the existing stop instead of closing the position
(`:232-257`). `0` disables the step; a negative value fails validation (`Config.mqh:243`).

**`BreakEvenOffsetPoints` = 2.0.** The offset above. Unvalidated: a negative value is accepted by
`Validate()` (gap G-05) but still cannot weaken the stop, because the improvement predicate is the
real gate. Its practical effect is nil at 2 points on a 5-digit symbol (0.00002), i.e. break-even
essentially lands at entry.

**`TrailingTriggerR` = 0 (off), `TrailingDistancePoints` = 0.** Both must be `>0` for the trailing
step to run (`PositionManager.mqh:461`); with the shipped defaults trailing is inert, which is the
intended "not configured" state. When enabled, the stop target is `market - distance` (buy) /
`market + distance` (sell) and is applied only on a strict improvement (`:466-472`). The only other
reader is Type 3's note string (`Type3LiquidityHunt.mqh:329-331`), which prints
`trailing=DISABLED (config invalid)` for a legitimately-disabled trailing — a misleading label, not a
functional defect.

**`MaxSpreadPoints` = 50.** Entry-only gate (`OrderValidator.mqh:423-426`, predicate `:161-171`).
`<=0` disables the gate rather than blocking everything (documented engineering decision); a
negative *observed* spread, or an invalid spec snapshot, fails closed. It has no exit effect: spread
during management is not re-checked, which is why the stop buffer exists.

**`MaxSlippagePoints` = 30.** Becomes `request.deviation` on entries
(`Runtime.mqh:429` → `TradeExecutor.mqh:489`) and on modifications/closes
(`Runtime.mqh:709` → `TradeExecutor.mqh:376`). It changes the *acceptance* of a broker fill, never a
price level in the strategy. Not validated: a negative value reaches `OrderSend` as `0` deviation.

**`TimerSeconds` = 5.** `EventSetTimer` with a `<1 → 5` clamp in the EA
(`SMC_MultiSymbol_EA.mq5:194-196`), plus a `<1` validation error (`Config.mqh:246`). This is the only
cadence for `ManagePositions` (`Runtime.mqh:568`), so it sets the granularity of break-even/trailing
in the absence of ticks — an *exit* timing parameter, not a strategy rule.

---

## 3. What happens when an exit configuration is invalid or contradictory

`CSMCConfig::Validate()` (`Config.mqh:191-271`) is the single gate. For the exit surface it sets a
local `exitCfgOk` and appends an error for each violation (`Config.mqh:233-246`):

| Configuration | Error raised | Consequence |
|---|---|---|
| `StopLossMethod = SL_NONE` | `StopLossMethod=SL_NONE is not permitted` (`:235`) | `exitCfgOk=false` |
| `SL_FIXED_POINTS` with `StopLossBufferPoints<=0` | `SL_FIXED_POINTS requires StopLossBufferPoints>0` (`:236-237`) | `exitCfgOk=false` |
| `StopLossBufferPoints<0` | `StopLossBufferPoints must be >=0` (`:238`) | `exitCfgOk=false` |
| `TP_REWARD_RISK` with `RewardRisk<=0` | `TP_REWARD_RISK requires RewardRisk>0` (`:239-240`) | `exitCfgOk=false` |
| `PartialClosePercent<0` or `>=100` | `PartialClosePercent must be in [0,100)` (`:241-242`) | `exitCfgOk=false` |
| `BreakEvenTriggerR<0` | `BreakEvenTriggerR must be >=0` (`:243`) | `exitCfgOk=false` |
| `TrailingTriggerR>0` with `TrailingDistancePoints<=0` | `TrailingTriggerR>0 requires TrailingDistancePoints>0` (`:244-245`) | `exitCfgOk=false` |
| `TimerSeconds<1` | `TimerSeconds must be >=1` (`:246`) | error (does **not** set `exitCfgOk`, but corrupts `baseOk`) |

Then (`Config.mqh:248-270`):

```
baseOk = (ValidationErrors=="")
volumeOk = ValidateVolumeConfig()                       // Type 3 only (:266-273)
Type1Enabled = EnableType1 && baseOk && exitCfgOk        (:256)
Type2Enabled = EnableType2 && baseOk && exitCfgOk        (:257)
Type3Enabled = EnableType3 && baseOk && exitCfgOk && volumeOk   (:258)
return (baseOk && exitCfgOk)                             (:270)
```

**Which strategies end up disabled.** Every one of them. `baseOk` is false whenever any error was
added, and every exit violation adds an error, so `exitCfgOk` can never "save" a configuration;
`Type1/2/3Enabled` are all forced to `false`. Because `Validate()` clears the three flags on entry
(`:195`), a previously valid configuration that is then edited becomes invalid immediately — there
is no stale-enable path.

**Whether live execution is blocked.** Yes, twice over:

1. `CExpertRuntime::Init` does `bool cfgOk = m_cfg.Validate(); … m_tradingEnabled = (cfgOk && m_cfg.EnableTrading)`
   (`Runtime.mqh:651-657`) — `EnableTrading=true` alone cannot enable trading.
2. Each strategy is enabled only as `cfg.TypeXEnabled && m_tradingEnabled`
   (`Runtime.mqh:719-721`), so a false `Validate()` disables all three engines and the EA stays in
   analysis-only mode while logging the validation errors (`Runtime.mqh:652-659`).

**It fails closed, not "trades with a default".** No invalid value is replaced by a working default
anywhere on the exit path: `Validate()` only *records* errors, and the runtime only *disables*. The
repair path is explicit — the unit test changes `SL_NONE` back to `SL_OB_EXTREME` and validation
becomes true again (`RE-001k`), proving the same object validates as a function of its own fields and
nothing was silently substituted.

**Residual assumption worth recording.** The fail-closed behaviour lives in the *runtime*, not in the
order path: `COrderValidator::Validate` gate 1 only re-checks `EnableTrading` (`OrderValidator.mqh:383-386`),
and `CRiskManager::BuildPlan` never reads `StopLossMethod`/`RewardRisk` (`RiskManager.mqh:87-210`),
so a hypothetical future caller that bypassed the strategy enable flags could still build and send a
plan from an invalid exit configuration. The substantive protection is `plan.valid` + a real stop
(`OrderValidator.mqh:436-465`), which `BuildPlan` only produces from a structural stop.

---

## 4. Do break-even and trailing ever widen or weaken a stop?

**No.** Both steps are filtered through one predicate, `CPositionManager::Improves`
(`PositionManager.mqh:115-136`):

* buy: the new stop must be `< market` **and** `> current + minImprovement·point - ε`;
* sell: the new stop must be `> market` **and** `< current - minImprovement·point + ε`;
* `current <= 0` (no stop yet) accepts any valid protective stop;
* an invalid/zero market or desired price is refused.

The `minImprovement·point` term (`SMC_PM_MIN_IMPROVEMENT_POINTS = 1`, `:32-35`) makes every accepted
move strictly toward the market, so the distance to the market can only shrink. Break-even uses it at
`:449`, trailing at `:469`. `RE-007` asserts both directions, the exact 1-point boundary, the
wrong-side-of-market refusals, an exhaustive 20-step monotonicity sweep in each direction (0 accepted
widening moves), and the degenerate inputs.

Additionally, a *failed* modification cannot weaken protection: `ProtectOrClose`
(`PositionManager.mqh:198-278`) retries once, then keeps the existing stop if one is present and only
closes the position when it has no stop at all (`:232-277`). So the worst case of a failed
break-even/trailing request is "the previous stop stays", never "a worse stop is applied".

---

## 5. Daily loss baseline and reset boundary — two components, two answers (SVOT defect)

The same conceptual gate is implemented twice:

| | `CPerformanceMetrics` (`Analytics/PerformanceMetrics.mqh`) | `CPortfolioRisk` (`Risk/RiskManager` family, `Risk/PortfolioRisk.mqh`) |
|---|---|---|
| Gate | `DailyLossLimitBreached(limitPercent)` (:166-171) | `DailyLossLimitBreached(reason, detail)` (:70-87) |
| Loss measure | `max(realised loss %, equity loss %)` (:153-161) | `(dayStartEquity - currentEquity)` only (:77-80) |
| Limit source | **caller argument** | `cfg.DailyLossLimitPercent` (:74, :79) |
| Day boundary | calendar day of the supplied timestamp; baseline = first equity sample of the day (:56-88, :126-133) | calendar day of `TimeCurrent()`; baseline = `AccountInfoDouble` at `Init`/`RefreshDay` (:26-32, :48-57) |
| Baseline source | the equity value passed by the caller | a fresh `AccountInfoDouble(EQUITY)` read |
| Unknown baseline | returns `false` — fail-open, documented (`:168-169`) | returns `false` when `dayStartEquity<=0` (:75) |
| Realised P&L feed | `OnTradeClosed` — **never called in production** | `AddRealisedPnl` — **never called in production** |
| Wired to trading? | **No** (only fed by `Runtime.mqh:824`) | **No** (`CanStartCampaign` uncalled; only `RefreshDay` at `Runtime.mqh:825`) |

Two concrete disagreements:

1. **Formula.** With a day baseline of 10 000, realised −250 and a floating recovery to 10 000:
   `CPerformanceMetrics` reports 2.5 % (breach at a 1 % limit) while `CPortfolioRisk` reports 0 %
   (no breach). The documented behaviour ("evaluated against both realised and floating loss",
   `Documentation/UNRESOLVED_PARAMETERS.md` §2.12) matches the *analytics* formula; the *risk* formula
   is floating-only, and its realised accumulator is dead.
2. **Two baselines.** The analytics layer anchors on "first equity sample of the new day", the risk
   layer on "first `AccountInfoDouble` read after the calendar day changes". In the current timer they
   are sampled microseconds apart (`Runtime.mqh:824-825`), so they agree today by accident of call
   order, not by design; any future call site that feeds one and not the other (e.g. a
   `OnTradeTransaction` hook calling `OnTradeClosed`) makes the two baselines diverge.

**Verdict: Single-Version-of-the-Truth violation.** One limit must have one definition. Recommended
single source: `CPortfolioRisk` (it already reads the configured limit and is on the risk side of the
layering), with the realised-P&L feedback actually wired and the analytics class reduced to
presentation — or the reverse, but not both. The functional defect is bigger than the duplication:
**`DailyLossLimitPercent` currently blocks nothing** (defect D-02).

The pure arithmetic half of the analytics gate is executable without a broker and is asserted in
`RE-009`: baseline = first sample of the day, realised accumulation, exact percentages, `>=` boundary,
rollover reset to 0 with all-time totals preserved, `ResetDay()` clearing only the daily counters, a
disabled (`<=0`) limit never firing, and the documented fail-open when the opening equity is unknown.

---

## 6. Is `PartialClosePercent`'s missing R trigger documented?

**Yes, in the source; only obliquely in `Documentation/`.**

* `PositionManager.mqh:69-82` states the engineering decision: the configuration surface has no
  partial-close R field, so the **earliest configured R milestone** is used
  (`BreakEvenTriggerR`, else `TrailingTriggerR`), and the step stays inert when neither is set.
* `Documentation/UNRESOLVED_PARAMETERS.md` §2.10 records the same decision ("uses the earliest
  configured R milestone … stays inert if neither is set"), and §1 lists it as an unresolved
  management strategy.
* The runtime behaviour when the percent is set but no milestone is: one WARN per position, no
  partial close, no invented trigger (`PositionManager.mqh:390-402`).

The audit's quibble is precedence, not absence: the ordering is "break-even first, then trailing",
which is *not* "the earliest milestone" when break-even is configured **later** than trailing (e.g.
`BreakEvenTriggerR=3.0` with `TrailingTriggerR=1.0` → the partial fires at 3.0R, not at the earliest
1.0R). `RE-011h` asserts this precedence and the code comment calls it "EARLIEST", so the comment and
the ordering disagree. Low severity (both defaults make it inert), but the label should be
"break-even, else trailing" rather than "earliest".

---

## 7. Defect and gap register

Severity: **S1** = money/risk or a control the operator believes is active but is not; **S2** =
configuration that silently does something other than its name; **S3** = documentation/validation
hygiene.

| ID | Sev | Finding | Evidence |
|---|---|---|---|
| D-01 | S1 | **The daily loss limit is not enforced anywhere.** Both implementations exist; neither is called from the runtime. `CanStartCampaign` has no caller; `OnTradeClosed`/`AddRealisedPnl` are never called, so the realised-loss half is dead in both. | `PortfolioRisk.mqh:70-87,112-129`; `PerformanceMetrics.mqh:110-124,166-171`; `Runtime.mqh:824-825` (only `OnEquitySample`/`RefreshDay`) |
| D-02 | S1 | **The concurrent-campaign cap is post-fill, not pre-trade.** The order is sent first (`Runtime.mqh:429`), the campaign is registered second (`:455`); on refusal the position is closed (`:465`). The intended pre-trade combined gate is unused. | `Runtime.mqh:429-467`; `CampaignRisk.mqh:184-189`; `PortfolioRisk.mqh:112-129` (no caller) |
| D-03 | S1 | **Single-Version-of-the-Truth: two daily-loss gates with different formulas, limits and baselines** (§5). | `PerformanceMetrics.mqh:153-171` vs `PortfolioRisk.mqh:70-87` |
| D-04 | S2 | **`FvgMaxAgeBars` is a no-op.** No module reads it; FVG age is never enforced. | only `Config.mqh:156` + `SMC_MultiSymbol_EA.mq5:153` |
| D-05 | S2 | **`StopLossMethod` is largely inert.** Only `SL_NONE` (and `SL_FIXED_POINTS` with a zero buffer) affects anything; the stops always come from the strategies, so `SL_SWING` and `SL_FIXED_POINTS` behave exactly like `SL_OB_EXTREME`. | `Config.mqh:235-238`; `RiskManager.mqh:87-210` (never reads the field); `Type1Conservative.mqh:374`, `Type2Scaling.mqh:274`, `Type3LiquidityHunt.mqh:321` |
| D-06 | S2 | **A tiny `RewardRisk` silently removes the take profit.** `RewardRisk=0.001` validates and then `BuildPlan` drops the TP (<10 % of stop distance). | `Config.mqh:239-240`; `RiskManager.mqh:133-139` |
| D-07 | S3 | **`PerformanceMetrics` is write-only.** Fed by two `OnEquitySample` calls; its getters (`CurrentEquity`, `PeakEquity`, `DrawdownPercent`, `Expectancy`, …) are read by nothing in production. | `Runtime.mqh:669,824`; no other `m_metrics` use |
| D-08 | S3 | **`TimerSeconds` has two contradictory recovery policies**: `EventSetTimer` clamps `<1` to 5, `Validate()` rejects `<1`. | `SMC_MultiSymbol_EA.mq5:194-196`; `Config.mqh:246` |
| G-01 | S3 | `MaxSpreadPoints<=0` **disables** the spread gate (documented decision) — but a *negative* value reaches the same branch, so a typo turns a limit off instead of failing closed. | `OrderValidator.mqh:161-171` |
| G-02 | S3 | `MaxSlippagePoints` is never validated; `<=0` becomes deviation 0. | `TradeExecutor.mqh:489`; `Config.mqh` (no check) |
| G-03 | S3 | `SpreadBufferPoints` is never validated; a negative value shrinks the total stop buffer (cannot tighten past the structural stop, but silently weakens the intended allowance). | `RiskManager.mqh:60`; `Config.mqh` (no check) |
| G-04 | S3 | `TrailingDistancePoints` is validated only when the trigger is `>0`; a negative distance with trigger 0 validates and is inert. | `Config.mqh:244-245`; `PositionManager.mqh:461` |
| G-05 | S3 | `BreakEvenOffsetPoints` is never validated; a negative offset validates. Not dangerous (`Improves` dominates) but meaningless. | `Config.mqh` (no check); `PositionManager.mqh:446-449` |
| G-06 | S2 | `MaxPortfolioRiskPercent` has **no upper bound**: 100 % validates, and with 1 % per campaign the portfolio cap is the only thing standing between the account and 100 % planned risk. | `Config.mqh:204-205` |
| G-07 | S3 | `CCampaignRisk::Init` clamps a **non-positive** request *up* to 1.0 % (`(riskPercent>0 && <=MAX) ? riskPercent : MAX`). Fail-open by itself; only safe because `CSMCConfig::Validate()` rejects `RiskPercent<=0` first. | `CampaignRisk.mqh:118`; `Runtime.mqh:651-657,696` |
| G-08 | S3 | The partial-close trigger is documented as the "earliest" R milestone but is implemented as "break-even, else trailing" (§6). | `PositionManager.mqh:74-82`; `UNRESOLVED_PARAMETERS.md` §2.10 |
| G-09 | S3 | Type 3 labels a legitimately disabled trailing as `config invalid`. | `Type3LiquidityHunt.mqh:329-331` |
| G-10 | S3 | `8 × 1 % = 8 %` potential vs a `3.0 %` portfolio cap: with shipped defaults the concurrency limit can never be reached; operators should know the effective concurrency is 3. | `Config.mqh:144-145`; `CampaignRisk.mqh:184-189`; `PortfolioRisk.mqh:99-107` |

None of these required a production change in P1F. D-01/D-02/D-03 are the ones that need a decision
before any live use; D-04/D-05 mean two documented settings should either be implemented or removed
from the input list.

---

## 8. Test coverage added (`MQL5/Tests/Unit/Test_RiskExit.mqh`)

Entry point: `void RunRiskExitTests(CSMCTestRunner &t);`

| ID | Covers |
|---|---|
| RE-001 | invalid exit configuration disables live execution (control, `SL_NONE`, `TimerSeconds=0`, repair restores) |
| RE-002 | `TP_REWARD_RISK` with `RewardRisk<=0`; exact TP arithmetic (2.0R / 1.5R / `TP_NONE` / `TP_STRUCTURE` / zero-distance guard); the tiny-RR gap |
| RE-003 | `TrailingTriggerR>0` with `TrailingDistancePoints<=0`/negative; boundaries; the unvalidated negative-distance gap |
| RE-004 | `PartialClosePercent` `>=100`, `<0`; 0 and 99.99 boundaries |
| RE-005 | minimum lot above the budget → `MIN_LOT_EXCEEDS_RISK_BUDGET`, exact reason, exact boundary |
| RE-006 | partial-fill reconciliation: 0.40→40.0, 1.00→100.0 (never increases), 0.00→0.0, 55 % ratio, 10 %→90.0 remaining |
| RE-007 | stop-change predicate: improve/widen both sides, 1-point boundary, wrong-side refusals, 20-step monotonicity sweeps, degenerate inputs |
| RE-008 | `MaxConcurrentCampaigns` N+1 → `REJ_CAMPAIGN_LIMIT`, active-vs-historical counting, closed-campaign exposure, `CPortfolioRisk` fail-closed guards |
| RE-009 | daily baseline, realised accumulation, exact percentages, `>=` boundary, day rollover reset, all-time preservation, `ResetDay()`, disabled limit, unknown-baseline fail-open |
| RE-010 | 1 % ceiling: constant, `RiskPercent=2.0`/0/-1 rejected, 1.0 accepted, `Init` clamp, the `Init(0.0)` clamp-up gap, no portfolio ceiling |
| RE-011 | break-even/trailing inert when unset, production `PartialTriggerR` precedence, production `ProfitR` arithmetic, exact 1.0R boundary (binary-exact), management-off is a legal config |
| RE-012 | `ApplyStopBuffer` exact values for BUY/SELL, zero buffer, negative buffer, 1..10 point monotonicity, no-quote behaviour |

**Assertion count: 224 compiled assertions** (169 explicit `t.Check*` statements + 11 shared
fail-closed checks × 5 assertions each = 55). No assertion duplicates the existing `RISK-*` / `EXE-*` suites in
substance: `RISK-005` covers the min-lot rejection through `CPositionSizer` with a different fixture,
`RISK-010` covers `filled/volume` for 50/25/100/0 %, `RISK-012` covers the campaign cap through
`CCampaignRisk` for max 2, and `RISK-001e` covers one `Init` clamp case. The Phase 1F suite adds the
*configuration-gate* angle (what `Validate()` does to the three strategy flags), the exact TP/buffer
arithmetic, the stop-improvement predicate, the R-multiple boundary, and the daily-loss reset
boundary that none of them touch.

### Compile verification (exact output)

```
$ cd /Users/aungkyaw/workspace/trade
$ ./tools/mql_sync.sh
$ ./tools/check_module.sh ../Tests/Unit/Test_RiskExit.mqh
[chk_Test_RiskExit_.mq5] Result: 0 errors, 0 warnings, 821 ms elapsed, cpu='X64 Regular'
Result: 0 errors, 0 warnings, 821 ms elapsed, cpu='X64 Regular'
ex5=9480B errors=0 warnings=0, 821 ms elapsed, cpu='X64 Regular'
(exit code 0; the .ex5 byte size varies a little per build and is not meaningful)
```

Both include orders were verified, because the suite reaches the production `private` predicates of
`CPositionManager` through a translation-unit access redeclaration:

| Include order | Result |
|---|---|
| `Test_RiskExit.mqh` first (direct access to `Improves`/`ProfitR`/`PartialTriggerR`) | 0 errors, 0 warnings |
| `PositionManager.mqh` first, then `Test_RiskExit.mqh` (mirror fallback) | 0 errors, 0 warnings |

The suite therefore compiles regardless of where the runner includes it, and it prints
`RXT-ACCESS: DIRECT` or `RXT-ACCESS: MIRROR` at run time so the executed variant is never ambiguous.
**The assertions are compiled but NOT executed in this phase** — running them requires the Strategy
Tester, which Phase 1F forbids. They are deterministic and broker-free by construction; the lead's
tester run should report `failed=0`.

Expected values were additionally re-derived independently (IEEE-754 double arithmetic) for the
floating-point boundaries in RE-007/RE-011, so that the only remaining risk is a logic error, not a
miscomputed constant. The 1.0R boundary uses binary-exact values (`2^-9`) on purpose, because
`1.1 + 0.001` is *not* exactly 1.0R in binary floating point.

The suite must be added to `MQL5/Experts/SMC/Tests/SMC_UnitTestRunner.mq5` by the lead (not done here,
per the phase rules).

---

## 9. Honest list of broker-bound behaviours that could not be executed

1. **`CPositionManager::ProtectOrClose` / `ManagePosition`** — requires a real broker position
   (`PositionSelectByTicket`, `PositionGetDouble(POSITION_SL)`, `OrderSend`). Only the pure decision
   predicate `Improves` (and `ProfitR`, `PartialTriggerR`) was executed. Files:
   `PositionManager.mqh:198-278,322-480`.
2. **`CPortfolioRisk::AllowAdditionalRisk` / `DailyLossLimitBreached` / `CanStartCampaign`** — read
   `AccountInfoDouble(ACCOUNT_EQUITY)` (`PortfolioRisk.mqh:96`); only the "no config" fail-closed guard
   is asserted (`RE-008p-s`).
3. **`CPortfolioRisk::RefreshDay`** — re-anchors on live equity (`PortfolioRisk.mqh:53`).
4. **`CRiskManager::BuildPlan`** — needs a live `CSymbolRegistry` and live equity; its stop-buffer
   application, budget cap, portfolio check and stop-distance gate are broker-bound. The constituent
   pure pieces (`ApplyStopBuffer`, `ComputeTakeProfit`, `CPositionSizer::CalcVolume`) were executed
   individually.
5. **`CRiskManager::BufferPriceFor`** — needs `SYMBOL_POINT`; only the "no quote → 0 buffer" path was
   asserted.
6. **`OrderCalcProfit` / `OrderCalcMargin`** currency conversion — needs a real symbol; sizing tests
   force the deterministic tick-value fallback by using non-existent symbol names.
7. **`MaxSlippagePoints`** reaching `OrderSend.deviation` (`TradeExecutor.mqh:376,489`) — only
   readable, not executable.
8. **Real partial fills, SL-modification failures, broker rejections, live reconciliation** — need a
   live/tester account (already listed as `PARTIAL` in `Documentation/VALIDATION_STATUS.md` §3).
9. **The full `RunRiskExitTests` execution** — deferred to the lead's tester run (§8).

---

## 10. Unvalidated-but-mandatory settings

The rule under audit is: *invalid or missing required settings must disable the affected entries*.
Two different guarantees exist in the code, and they must not be confused.

### 10a. Settings whose absence keeps **all** live execution disabled — confirmed in code

`CSMCConfig::Validate()` returns `false` (and therefore `m_tradingEnabled=false`,
`Runtime.mqh:651-657`, and all three engines stay off, `Runtime.mqh:719-721`) when any of the
following is missing or invalid:

| Setting | Missing/invalid form | Confirmed by |
|---|---|---|
| `EnableTrading` | `false` (the shipped default) | `Config.mqh:198-199` |
| `RiskPercent` | `<=0` or `>1.0`; unset default would be `0` | `Config.mqh:202-203` |
| `MaxPortfolioRiskPercent` | `<=0` | `Config.mqh:204-205` |
| `MaxConcurrentCampaigns` | `<1` | `Config.mqh:206-207` |
| `DailyLossLimitPercent` | `<0` | `Config.mqh:208-209` |
| `SymbolsCsv` | empty, or more symbols than `MaxSymbols` | `Config.mqh:212-215` |
| `MagicBase` | `<=0` | `Config.mqh:216-217` |
| Session clock fields | any hour/minute out of range; broker offset out of range; London/NY timezone swapped | `Config.mqh:220-231` |
| `StopLossMethod` | `SL_NONE` — i.e. **no protective stop plan** | `Config.mqh:235` |
| `SL_FIXED_POINTS` + `StopLossBufferPoints` | buffer `<=0` | `Config.mqh:236-237` |
| `StopLossBufferPoints` | `<0` | `Config.mqh:238` |
| `RewardRisk` (when `TP_REWARD_RISK`) | `<=0` | `Config.mqh:239-240` |
| `PartialClosePercent` | `<0` or `>=100` | `Config.mqh:241-242` |
| `BreakEvenTriggerR` | `<0` | `Config.mqh:243` |
| `TrailingTriggerR`/`TrailingDistancePoints` | trigger `>0` with distance `<=0` | `Config.mqh:244-245` |
| `TimerSeconds` | `<1` | `Config.mqh:246` |

`EnableTrading` is the one that matters for a fresh install: **the shipped default is `false`**, so a
user who configures nothing gets analyse-only behaviour and a logged error
(`Config.mqh:198-199`, `Runtime.mqh:652-659`). Confirmed, not assumed.

### 10b. Settings whose absence disables **only Type 3**, not live execution — confirmed

`TickVolumeLookback`, `MinimumVolumeSamples`, `RelativeVolumeThreshold` (and
`TickVolumeLookback >= MinimumVolumeSamples`). All ship at `0`/`0.0`
(`Config.mqh:154-155`). `ValidateVolumeConfig()` fails (`Config.mqh:274-282`), `Type3Enabled` becomes
`false` (`:258`), a warning is logged (`:264-265`), and Type 1/Type 2 keep trading. This is the
documented intent (`Documentation/UNRESOLVED_PARAMETERS.md` §1) and the code matches it. The suite
asserts it: `RE-001d` (control: defaults leave Type 3 off while Type 1/2 are on) and `RE-001m`
(repairing an exit setting does not accidentally enable Type 3).

### 10c. Settings that are mandatory in practice but are **NOT validated** — this is the gap

These cannot keep live execution disabled today, because `Validate()` never looks at them. They are
listed here as the actionable part of the "unvalidated-but-mandatory" audit:

| Setting | Why it matters | Current treatment | Risk if left unset/absurd |
|---|---|---|---|
| `MaxPortfolioRiskPercent` upper bound | it is the last aggregate risk gate before the 1 %-per-campaign budget | only `>0` (`Config.mqh:204-205`) | 100 % of equity can be configured as "allowed open risk" (G-06) |
| `MaxSpreadPoints` | entry quality and stop-buffer adequacy | `<=0` disables the gate (`OrderValidator.mqh:161-171`) | a negative/zero typo silently removes the spread filter (G-01) |
| `MaxSlippagePoints` | execution quality on entries **and** on SL modifications | never validated (`TradeExecutor.mqh:489`) | `<=0` becomes deviation 0; SL modifications may be rejected exactly when protection is late (G-02) |
| `SpreadBufferPoints` | part of the protective stop allowance | never validated (`RiskManager.mqh:60`) | a negative value shrinks the buffer and can put the stop inside the spread (G-03) |
| `BreakEvenOffsetPoints` | break-even target | never validated (`PositionManager.mqh:446-448`) | meaningless value accepted; inert because `Improves` dominates (G-05) |
| `TrailingDistancePoints` (when trigger `>0` only) | trailing gap | validated one-sided (`Config.mqh:244-245`) | a negative distance validates at trigger 0 and is inert (G-04) |
| `DailyLossLimitPercent` | the documented account-level circuit breaker | validated (`>=0`) but **never consumed** | the operator believes a daily stop exists; it does not (D-01) |
| `FvgMaxAgeBars` | documented staleness bound | not read by any module | the setting does nothing at all (D-04) |

**Recommendation (no production change made in this phase):** treat 10c as the Phase 1F follow-up
list. Either implement or remove D-04/D-05, wire D-01 behind the existing `CPortfolioRisk` gate before
any live use, and add the `>0` bounds from 10c to `CSMCConfig::Validate()` so that an absurd value
fails closed instead of silently changing behaviour. None of this changes the 1 % ceiling or any
confirmed mechanical rule.
