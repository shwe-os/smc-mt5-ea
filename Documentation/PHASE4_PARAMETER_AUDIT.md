# PHASE 4F — PARAMETER AUDIT (and sensitivity status)

**Method:** every parameter was checked against the *current source* (grep of
every read), not against documentation. The audit was performed on commit
`8fe808c`; Phase 4 research-layer changes were re-checked afterwards. Sources:
`MQL5/Include/SMC/Core/Config.mqh`, `MQL5/Include/SMC/Core/Constants.mqh`,
`MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5` (input declarations),
`MQL5/Experts/SMC/Phase2/SMC_Phase2_ReplayEA.mq5` (frozen research config).

Legend: **D** = affects detection/strategy, **R** = risk, **X** = execution,
**T** = tester/tooling only. "Spec" = defined by the mechanical specification;
"Eng" = engineering default.

---

## 1. Confirmed (immutable) constants — NOT parameters

`Core/Constants.mqh` (unchanged in Phases 2–4): `PIVOT_LEFT_BARS=2`,
`PIVOT_RIGHT_BARS=2`, `BOS_CONFIRMATION_MODE=CONFIRM_CLOSE`,
`CHOCH_CONFIRMATION_MODE=CONFIRM_CLOSE`,
`SWEEP_CONFIRMATION_MODE=SWEEP_WICK_THROUGH_CLOSE_BACK`,
`OB_ZONE_MODE_CONST=OB_ZONE_FULL_WICK`,
`OB_MITIGATION_MODE_CONST=OB_MITIGATION_FIRST_WICK_TOUCH`,
`TYPE1_BUY_SWEEP=TYPE1_SWEEP_PREV_LOW_BUY`,
`TYPE1_SELL_SWEEP=TYPE1_SWEEP_PREV_HIGH_SELL`,
`TYPE3_VOLUME_SOURCE=VOLUME_SOURCE_TICK`,
`DEFAULT_CAMPAIGN_RISK_PERCENT=1.0`, `MAX_CAMPAIGN_RISK_PERCENT=1.0`.

These are compile-time constants and were **not** touched in Phase 4.

## 2. Engineering parameters — verified audit

| Parameter | Default | Source | Production call sites (read) | Unit / basis | Class | Spec or Eng | Verdict |
|---|---|---|---|---|---|---|---|
| `ObExpiryBars` | 200 | `Config.mqh` / replay cfg | `Type1Conservative` setup-POI since-window, `Type2Scaling` sweep horizon, `AnalysisPipeline` prune horizon | setup-TF bars (M15) | D | Eng (UNRESOLVED §1) | **USED** |
| `SetupMaxAgeBars` | 50 | same | `Type1` (waiting/breakout/no-sweep/no-OB), `Type2` (no sweep/no OB), `Type3` (confirm wait) | evaluations (≈ M1 bars) | D | Eng | **USED** (note §3.1) |
| `MaxBarsForRetest` | 10 | same | `Type1`/`Type2` retest window | evaluations | D | Eng | **USED** |
| `FvgMaxAgeBars` | 200 | same | **no reader anywhere** | — | — | Eng | **NO-OP** (Phase 1 P1-21 still true) |
| `MinObSizePoints` | 0 | `Config.mqh:105,156` | **no reader** (declared/assigned only) | — | — | Eng | **NO-OP** (new finding) |
| `SessionDstAware` | true | `Config.mqh:94,152` | **no reader**; DST is always applied by `CSessionManager` | — | — | Eng | **NO-OP** (new finding) |
| `InducementEqualityTolerancePoints` | 2.0 | same | `AnalysisPipeline` experimental-equalities **only when** `AllowExperimentalEqualityLiquidity=true` (default false) | points | D | Eng (EXPERIMENTAL) | **INERT BY DEFAULT** (correct per spec §2.3) |
| `StopLossBufferPoints` | 0 | `Config.mqh` | only `SL_NONE`/`SL_FIXED_POINTS` branches read it; structural stops dominate | points | R/X | Eng | **EFFECTIVELY INERT** (P1-22) |
| `SpreadBufferPoints` | 0 | same | read in the spread gate path | points | X | Eng | **USED (gate only)** |
| `RewardRisk` | 1.5 | same | `RiskManager` TP_RR branch; `TP_STRUCTURE` (default) ignores it | R | R | Eng | **CONFIG-DEPENDENT** (P1-23) |
| `MaxConcurrentCampaigns` | 8 | same | `PortfolioRisk::CanStartCampaign` (pre-flight, production) | count | R | Eng | **USED** |
| `MaxPortfolioRiskPct` | 3.0 | same | `PortfolioRisk` gate (production) | % | R | Eng | **USED** |
| `DailyLossLimitPct` | 3.0 | same | `PortfolioRisk::DailyLossLimitBreached` (production, single authoritative gate) | % | R | Eng | **USED** |
| `UseSessions`, London/NY windows + tz | on, 08:00–16:30 / 08:30–17:00 | same | `SessionManager::IsEntryAllowed` in `Runtime::HandleSignal`; replay `ReplaySessionGate` | local clocks | D/X | Spec §5 + Eng tz | **USED** |

### 2.1 Verified latent contract bug (documented, not changed)
`SetupMaxAgeBars` / `MaxBarsForRetest` value `0` means **"expire immediately"** in
`Type1Conservative` lines ~224/269/305/377 but **"disabled"** in lines ~244/330 and
in `Type2Scaling` ~175/231/293. With the defaults (50/10) this is inert; it is an
inconsistent sentinel that should be clarified before any operator sets 0.

## 3. Phase 4 sensitivity — status and method decision

**What was run:** none, deliberately.

Rationale (evidence-based, and stated so it cannot be mistaken for a pass):

1. The Phase 4 frozen configuration must stay frozen for the out-of-sample and
   regime analysis; a sensitivity sweep on the in-sample window would be a
   de-facto optimisation loop against data already inspected.
2. With **one** six-month window and 651 highly correlated campaigns, a
   one-factor sweep cannot distinguish a real effect from sampling noise. A
   sensitivity table on this sample would be misleading.
3. Two parameters were **found to be no-ops**, which makes a "sensitivity" for
   them meaningless until either the feature is implemented or the parameter is
   removed (a change requiring authorisation because it changes configuration).

**Method that would be admissible later** (documented for the next phase):

* freeze the current version and its holdout result first;
* vary one parameter at a time on the **development** window only,
  `ObExpiryBars ∈ {100, 200, 400}`, `SetupMaxAgeBars ∈ {25, 50, 100}`,
  `MaxBarsForRetest ∈ {5, 10, 20}` (the three that actually gate detection);
* require the effect to survive on a **second, untouched** window before it is
  called real;
* never promote the best historical value to production without written approval.

Artefacts: `build/phase4/sensitivity/` (contains the status note; no sweeps were
run, so no result files are fabricated).

## 4. Parameters that are broker-dependent (Phase 5 scope)

Stop distance relies on the broker `SYMBOL_TRADE_STOPS_LEVEL`; volume rounding on
`SYMBOL_VOLUME_STEP/MIN`; risk value on `SYMBOL_TRADE_TICK_VALUE*`. These are
audited in `PHASE5_BROKER_PREFLIGHT.md` / `PHASE5_RISK_VALIDATION.md` and were not
used to change any strategy parameter.

## 5. Conclusion

* Two parameters are **no-ops** (`FvgMaxAgeBars`, `MinObSizePoints`) and one is a
  dead flag (`SessionDstAware`) — reported, not silently removed.
* Two are **inert in the default configuration** (`StopLossMethod`,
  `InducementEqualityTolerancePoints`).
* The detection/risk parameters that matter are genuinely read by production code.
* No Phase 4 sensitivity sweep is claimed; the reasoning is above.
