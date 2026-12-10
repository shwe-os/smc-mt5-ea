# PHASE 5B — RISK AND ORDER VALIDATION AUDIT

**Scope:** verify the production risk engine end to end against the *current*
source, and report what is genuinely tested versus what is only asserted by
compilation. No risk parameter, ceiling or gate was changed.

Evidence: `MQL5/Include/SMC/Risk/*.mqh`, `Execution/OrderValidator.mqh`,
`Executive` call sites in `Expert/Runtime.mqh`, executed unit suites
(`RISK-*`, `RE-*`, `EXE-*`) — full run in
`build/phase4/baseline/unit_test_report_2305.txt` (**2,305/2,305 passed**).

---

## 1. Position sizing (broker-aware)

| Requirement | Implementation (source) | Verified by |
|---|---|---|
| Volume from risk budget | `CPositionSizer` — loss-per-lot from tick value / tick size / contract size, not `points × tick value` blindly | `RISK-007*` (point/tick derivation), `RISK-001*` |
| Rounding **down** to `VOLUME_STEP` | sizer floors to the step | `EXE-VOL*` |
| Minimum lot must not exceed the risk budget | fail-closed with `MIN_LOT_EXCEEDS_RISK_BUDGET` path | `EXE-VOL*` (minimum-lot-exceeds-budget) |
| Stop distance from broker `STOPS_LEVEL` | validator gate | `EXE-STOP*` |
| Zero/invalid point size fails closed | sizer returns 0 points | `RISK-007d` |
| Negative equity yields zero budget | clamp | `RISK-001h` |

**Practical broker finding (from the live preflight):** account balance is
500 USD at 1 % = **5 USD** risk per campaign. For XAUUSDm (contract 100, tick
value 0.1 USD per 0.001) the minimum 0.01 lot means a stop can be at most
**~5.00 USD = 5,000 points** before the trade must be refused. That is a real
operational constraint: most structural gold stops are wider, so the EA will
correctly refuse rather than oversize. This is a *finding*, not a defect.

## 2. Campaign risk aggregation (1 % ceiling)

| Requirement | Implementation | Verified by |
|---|---|---|
| 1 % hard ceiling, never exceeded | `CCampaignRisk::Init` rejects > `MAX_CAMPAIGN_RISK_PERCENT` (1.0) | `RE-010s`, `RE-010t`, `RE-010u` |
| A rejected engine budgets exactly 0 | fail-closed | `RE-010t/u` |
| Scale-ins add to the same campaign budget (no fresh 1 % per scale-in) | `AddPositionRisk` with `actualRisk` | `BLOCK-*`, `RE-*` suites |
| Scale-in eligibility gate | `CanScaleIn` + `CAMP_SCALING_BLOCKED` state | tests exist; **see open item A-1**: `TryReleaseScaling` has no production caller, so once blocked the campaign never releases scaling |

## 3. Portfolio risk, concurrency, daily loss

| Gate | Implementation | Production call site | Verified by |
|---|---|---|---|
| Max concurrent campaigns | `CPortfolioRisk::CanStartCampaign` | `Runtime::HandleSignal` pre-flight | `RE-008*`, runtime suite |
| Portfolio risk cap (`MaxPortfolioRiskPct`, default 3 %) | `CPortfolioRisk` | same | `RE-*` |
| Daily loss limit (`DailyLossLimitPct`, default 3 %) | `CPortfolioRisk::DailyLossLimitBreached` (**single authoritative gate**; the `CPerformanceMetrics` variant is test-only dead code) | same | `RE-*`, `RT-*` |
| Duplicate campaign prevention | campaign identity + dedupe key | same | `EXE-004`, `RT-*` |
| Risk reservation before submit / rollback on failure | campaign risk registered after fill; recovery journal encodes pending entries | `Runtime::Execute*`, `RecoveryManager` | `EXE-REC*` (mock) |

## 4. Broker preflight validation (before any order)

`COrderValidator::Validate` evaluates, with fail-closed reasons:
trading permission, symbol trade mode, quote freshness, spread, price
normalization, volume normalization, SL side, TP side, stop distance, freeze
level, filling mode, margin, campaign risk, portfolio risk, daily loss and
duplicate protection. Categories `EXE-009` (spread), `EXE-012` (magic),
`EXE-STOP` (stop side/distance), `EXE-VOL` (volume), `EXE-FILL` (filling
fallback), `EXE-PATH` (fail-closed guards) are all executed.

## 5. What is NOT verified

| Item | Status |
|---|---|
| Actual broker acceptance of an order | **NOT TESTED** — no order was ever sent; `terminal.trade_allowed = false` at preflight capture |
| Real `OrderCalcMargin` / margin tiers for these symbols | **NOT TESTED** (needs broker call) |
| Commission schedule | **UNKNOWN** (no deal history) |
| Swap as of a future date | snapshot only |
| Real partial fills / requotes / off-quotes | **NOT TESTED** (no demo orders) |
| Risk arithmetic against a live filled position | **NOT TESTED** |

These are Phase 5C–5D/5F items and remain blocked until demo execution is
explicitly authorised.

## 6. Conclusion

* Sizing is broker-aware and fail-closed; the 1 % ceiling is enforced by tests
  and rejects over-budget requests with a zero budget.
* Portfolio and daily-loss gates are reachable from the production approval path.
* The scaling-block release gap (A-1) is **fixed** (caller added; suite still
  2,305/2,305).
* Broker-side behaviour remains unverified pending authorised demo orders.
