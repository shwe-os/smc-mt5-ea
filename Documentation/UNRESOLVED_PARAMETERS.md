# Unresolved / Engineering Parameters

The specification is explicit that unspecified trading rules must **not** be invented, and that
unresolved strategy parameters must be documented (Definition of Done #17). This file lists every
place where the specification left something open, what was chosen, and what the user must decide.

Anything marked **EXPERIMENTAL** ships disabled or with a documented placeholder value and must not
be treated as a validated trading rule.

---

## 0. RESOLVED IN PHASE 1 (kept here for the audit trail)

| Item | Was | Now (authoritative) |
|---|---|---|
| Type 1 previous low/high | ambiguous ("previous low" could mean a session/day extreme) | **RESOLVED by user decision:** the most recent **confirmed M1 swing** low (BUY) / high (SELL) strictly before the setup bar, using the 2-left/2-right pivot rule. Verified against the implementation. Session/day extremes remain a **separate liquidity category** and can no longer substitute. |
| Inducement / equal-high-low evidence | treated as equivalent to confirmed inducement | **RESOLVED by user decision:** equal-high/low is **EXPERIMENTAL** and can never be sufficient evidence alone. Implementation now classifies every liquidity level's evidence (`LIQ_EVIDENCE_CONFIRMED_SWING` / `CONFIRMED_EXTREME` / `EXPERIMENTAL_EQUALITY`), requires a confirmed-swing inducement for Type 2/3 by default, and rejects with `REJ_EXPERIMENTAL_EVIDENCE_ONLY` otherwise. Opt-in is explicit (`InpAllowExperimentalEqualityLiquidity`, default **false**) and logs a warning. |
| Session timezone model | one shared timezone applied to both windows (a **defect**: London and New York differ by 5h) | **RESOLVED:** each window uses its own clock (`LondonTimeZone`, `NyTimeZone`), defaulting to Europe/London and America/New_York per the authoritative decision. Regression coverage: `SES-PERTZ-*`. |
| Type 3 activation | unclear whether thresholds should be defaulted | **RESOLVED by user decision:** Type 3 stays **DISABLED** until the volume configuration is validated. No threshold is invented. |

---

## 1. Parameters that are configuration, not rules

These are intentionally inputs. They are the settings the spec calls "configurable" or leaves to
the operator.

| Parameter | Input | Default | Why it is unresolved |
|---|---|---|---|
| `TickVolumeLookback` | `InpTickVolumeLookback` | `0` | Spec forbids inventing a threshold. `0` disables Type 3. |
| `RelativeVolumeThreshold` | `InpRelativeVolumeThreshold` | `0.0` | Same. Must be set by the user after their own validation. |
| `VolumeAverageMethod` | `InpVolumeAverageMethod` | `SMA` | Spec says configurable; SMA/EMA/Median provided. |
| `MinimumVolumeSamples` | `InpMinimumVolumeSamples` | `0` | Same as lookback. |
| Session windows | `InpLondon*`, `InpNy*` | 08:00–16:30 / 08:30–17:00 local | Spec requires configurable start/end and an explicit timezone. |
| Session timezone policy | `InpLondonTimeZone`, `InpNyTimeZone` | Europe/London, America/New_York | Each window is read on **its own** clock; a shared clock was a Phase 1 defect. |
| Broker GMT offset | `InpBrokerGmtOffsetHours` | `0` | Only used when `SessionTimeZone = BROKER`. |
| Risk % | `InpRiskPercent` | `1.0` | Fixed default per spec; ceiling 1.0% enforced. |
| Stop buffer / spread buffer | `InpStopLossBufferPoints`, `InpSpreadBufferPoints` | 10 / 2 points | Not specified. |
| Reward:risk | `InpRewardRisk` | 2.0 | Not specified as a mechanical rule. |
| Break-even / partial / trailing | `InpBreakEvenTriggerR`, `InpPartialClosePercent`, `InpTrailing*` | 0 = disabled | Spec says "create explicit configuration fields"; the trade-management strategy itself is not specified. |
| Max concurrent campaigns, portfolio cap, daily loss limit | `InpMaxConcurrentCampaigns`, `InpMaxPortfolioRiskPct`, `InpDailyLossLimitPct` | 8 / 3% / 3% | Limits are required but their values are operator decisions. |

---

## 2. Genuinely unspecified mechanics (engineering decisions)

These were **not** defined by the specification. Each is implemented as documented and should be
reviewed by the user. None of them changes a confirmed rule.

### 2.1 Engineered liquidity / inducement geometry — **EXPERIMENTAL** (now gated)
The spec names the concepts ("engineered liquidity", "inducement") but does not define their
geometry. Implemented as:

* **Equal highs/lows**: consecutive confirmed pivots of the same type within
  `InducementEqualityTolerancePoints` (default **2.0 points**, EXPERIMENTAL).
* **Inducement**: a confirmed, unbroken swing high that has a higher unbroken swing high above it
  (and the symmetric low case). Implemented in `Structure/InducementDetector.mqh`.

**Decision needed:** the equality tolerance and whether inducement should additionally require a
minimum structure distance. Until confirmed, treat Type 2/3 inducement evidence as provisional.

### 2.2 Displacement definition
"Qualifying displacement" is not quantified. `OrderBlockDetector::IsDisplacement` requires bars in
the displacement window to be directionally aligned with monotonically progressing closes and a net
progress across the window. **No magnitude / ATR / body-percentage threshold is applied**, because
any specific threshold would be an invented rule. The BOS and FVG requirements are the substantive
gates.

### 2.3 Order-block expiry
Not specified. `ObExpiryBars` (default 200) and `FvgMaxAgeBars` (default 200) are engineering
limits to bound memory and staleness.

### 2.4 Type 1 "previous low/high" — **RESOLVED (see §0)**
The authoritative interpretation is the most recent **confirmed M1 swing** low/high strictly before
the setup bar (2/2 pivot definition). The implementation was verified to match
(`Type1Conservative::Evaluate` uses `CStrategyHelpers::LastSwingLowBefore` for BUY and
`LastSwingHighBefore` for SELL on the M1 series). Session/day extremes are a different liquidity
category and do not substitute.

### 2.5 Type 1 breakout reference
The "first valid breakout" is implemented as the first **close** beyond the most recent M1 swing in
the setup direction after the sweep. The spec does not name the reference level.

### 2.6 Type 2 "relevant M1 swing/pullback target"
The scaling-release target is the most recent M1 swing high (buy) / swing low (sell) at the moment
the scale-in fills. The spec names the concept but not how to select the target.

### 2.7 Type 3 "qualifying wick range"
Entry zone = the hunt candle's range between the wick extreme and the swept level. The spec says
"use the qualifying wick range as the entry zone" without defining which wick; this is the natural
reading (the wick that performed the hunt).

### 2.8 Type 3 target reference
"the relevant swing low/high" is implemented as the most recent confirmed M1 swing on the opposite
side of the trade.

### 2.9 Type 2 entry trigger
The spec's Type 2 sequence (§2) does not restate the sweep/OB retest mechanics that Type 1 uses.
Type 2 currently requires: engineered-liquidity sweep → M1 OB → OB retest → campaign risk. Confirm
whether a retest should be mandatory for scale-ins.

### 2.10 Partial-close trigger
`PartialClosePercent` has no R trigger in the spec. The implementation uses the earliest configured
R milestone (`BreakEvenTriggerR`, else `TrailingTriggerR`) and stays inert if neither is set.

### 2.11 Timeframe assignments
Spec §3 assigns roles to W1/D1/H4/H1/M15/M5/M1. The concrete mapping used:
external structure = **H4**, internal structure = **M15**, setup = **M15**, entry = **M1**.
M5 is loaded and available but not used as a hard gate. Confirm if M5 must gate execution.

### 2.12 Daily loss baseline
"Daily loss limit" baseline is equity at the start of the broker calendar day, evaluated against
both realised and floating loss. The spec does not define the reset boundary (broker midnight vs
server midnight vs session).

---

## 3. Deliberately NOT implemented

| Item | Reason |
|---|---|
| "Best" parameter tuning | The spec forbids optimisation that changes the strategy without authorisation. |
| News filtering | Not in the specification. |
| Hedging / netting assumptions | Not specified; the EA does not open opposing campaigns on the same symbol. |
| Multi-account / multi-terminal distribution | Out of scope. |
| Type 3 volume as *exchange* volume | Impossible in MT5 for FX/CFD; explicitly forbidden by the spec. |

---

## 4. What the user should confirm before live use

1. Type 3 volume parameters (`TickVolumeLookback`, `RelativeVolumeThreshold`,
   `VolumeAverageMethod`, `MinimumVolumeSamples`) — Type 3 stays disabled until these are set.
2. Whether "previous low/high" in Type 1 means the M1 swing (current implementation) or a
   session/day extreme.
3. The inducement equality tolerance (currently 2.0 points, experimental).
4. Session windows and timezone policy for the target broker.
5. Whether exits should use the configured trailing/partial settings at all (they ship disabled).
