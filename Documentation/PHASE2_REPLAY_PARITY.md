# Phase 2B — Replay â‡„ Production Parity Matrix

**Status:** source-level audit. No replay run, no tester run, no execution was performed for this
document, and it claims no signal counts, no profitability and no test result.

**Scope:** the three entry strategies as implemented twice — once in the live strategy classes driven
by `CExpertRuntime`, once in the `CReplayEngine` port — plus the shared helpers/engines both use, the
evaluation cadence that drives them, and the gates/records around them.

---

## 1. Method

### 1.1 What was compared

Every file below was read in full and compared **item by item, side by side, at source level**:

| Abbrev. | File |
|---|---|
| `T1` | `MQL5/Include/SMC/Strategies/Type1Conservative.mqh` (406 lines) |
| `T2` | `MQL5/Include/SMC/Strategies/Type2Scaling.mqh` (303) |
| `T3` | `MQL5/Include/SMC/Strategies/Type3LiquidityHunt.mqh` (369) |
| `SH` | `MQL5/Include/SMC/Strategies/StrategyHelpers.mqh` (212) |
| `CTX` | `MQL5/Include/SMC/Strategies/SymbolContext.mqh` (232) |
| `RT` | `MQL5/Include/SMC/Expert/Runtime.mqh` (1243) |
| `RE` | `MQL5/Include/SMC/Replay/ReplayEngine.mqh` (1859) |
| `RC` | `MQL5/Include/SMC/Replay/ReplayConfig.mqh` (368) |
| `HD` | `MQL5/Include/SMC/Replay/HistoricalData.mqh` (792) |
| `SM` | `MQL5/Include/SMC/Core/StateMachine.mqh` (198) |
| `EN` | `MQL5/Include/SMC/Core/EnumText.mqh` (rejection texts) |
| `TY` | `MQL5/Include/SMC/Core/Types.mqh` |
| `CFG` | `MQL5/Include/SMC/Core/Config.mqh` |
| `CONST` | `MQL5/Include/SMC/Core/Constants.mqh` |
| `OBD` | `MQL5/Include/SMC/Zones/OrderBlockDetector.mqh` |
| `OBM` | `MQL5/Include/SMC/Zones/OrderBlockManager.mqh` |
| `POI` | `MQL5/Include/SMC/Zones/POIManager.mqh` |
| `LSD` | `MQL5/Include/SMC/Liquidity/LiquiditySweepDetector.mqh` |
| `LE` | `MQL5/Include/SMC/Liquidity/LiquidityEngine.mqh` |
| `DL` | `MQL5/Include/SMC/Liquidity/DailyLiquidity.mqh` |
| `SW` | `MQL5/Include/SMC/Structure/SwingDetector.mqh` |
| `SE` | `MQL5/Include/SMC/Structure/StructureEngine.mqh` |
| `IND` | `MQL5/Include/SMC/Structure/InducementDetector.mqh` |
| `IEN` | `MQL5/Include/SMC/Strategies/IEntryStrategy.mqh` |
| `MD` | `MQL5/Include/SMC/Market/MarketData.mqh` |
| `SESS` | `MQL5/Include/SMC/Market/SessionManager.mqh` |
| `IDS` | `MQL5/Include/SMC/Core/Ids.mqh` (signal deduper) |
| `EA` | `MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5` |
| `G1` | `Documentation/PHASE1_REPLAY_GUIDE.md` (§7 / §7.1) |

### 1.2 How

1. For each mechanical step of each strategy: locate the production statement, locate the ported
   statement, compare the **operands, the window arithmetic, the operand order, the guard
   conditions, the counter placement (increment before/after the test) and the transition targets**.
2. For everything both sides call (helpers, detectors, managers, state machines) verify that the
   *same* function is called with *equivalent arguments* — i.e. the question asked is "is the code
   path shared, and are its inputs the same values at the same instant?".
3. For the driver: identify exactly when each side calls the strategy `Evaluate` methods, count how
   many evaluations per wall-clock unit that produces, and trace every counter/expiry/window that is
   expressed in evaluations rather than in bars.
4. Classify each row with exactly one of:

| Classification | Meaning in this document |
|---|---|
| **IDENTICAL** | Semantically equivalent: same rule, same operands, same window, same order. Parameterisation or message-text differences that cannot change a decision are called out in the notes. |
| **INTENTIONAL REPLAY DIFFERENCE** | A difference justified *only* by the replay being analysis-only (no risk engine, no execution, no broker/account state, no campaign book). |
| **UNINTENTIONAL DRIFT** | A real behavioural divergence in a mechanical rule, detector, transition or ordering — i.e. the two implementations do not implement the same rule or do not run it at the same instant. |
| **NOT IMPLEMENTED** | Present and active in production, absent in replay. |

**Severity** is stated as the first token of the Evidence/notes column ("**Severity: High.**" etc.) for
every UNINTENTIONAL DRIFT and NOT IMPLEMENTED row, using this rubric:

* **High** — can change *whether*, *when* or *at what price* a signal is approved, or makes a whole
  code path unreachable.
* **Medium** — cannot by itself change an approval, but changes which state is reached or which
  evidence (rejections, transitions, stored counters) is recorded, so the replay output can no longer
  be read as production's output.
* **Low** — log text, warning logging, or a stored counter that no decision reads.

### 1.3 Limitation (mandatory reading)

This is a **source-level comparison only**. It establishes what the two code bases *say*; it does not
establish what they do on any particular dataset. Consequences:

* A row classified UNINTENTIONAL DRIFT proves a *possible* divergence; it does not quantify how often
  it fires on real bars, and nothing here measures how many signals would differ.
* Divergences show up both ways: some rows make replay more permissive than production (missing
  gates), some make it stricter (unreachable transitions), some only shift timing.
* Two production-side properties found during this audit are **not replay defects but production
  behaviour that the port does not reproduce** (see `EV-05`, `SH-22`). They are recorded as drift
  because parity is a two-way claim, and they must be resolved before either side can be called the
  reference.
* Everything below must be re-read whenever `RT`, `T1`, `T2`, `T3`, `SH`, `RE` or any engine header
  changes — which is exactly the maintenance liability that §4 proposes to eliminate.

### 1.4 Citation baseline

All `file:line` references were verified against the working tree at the start of this audit:
`HEAD = 65e324f2a6634f12846e4c312520db48e223a947`, with `ReplayEngine.mqh`, `Runtime.mqh`, the three
strategy headers and every engine header **unmodified**.

One caveat for the `MD:` citations only: while this document was being written, a concurrent Phase-2
change added an `IMarketDataProvider` seam to `MQL5/Include/SMC/Market/MarketData.mqh` (the plan
assessed in §4.2). Every `MD:` citation here therefore refers to the **pre-seam** baseline —
reproduce it with `git show HEAD:MQL5/Include/SMC/Market/MarketData.mqh` — and the seam shifts those
line numbers. The seam itself does not change any finding in §2: the ported strategy code in
`RE` was still unmodified when the audit closed.

---

## 2. PARITY MATRIX

### 2.1 Type 1 — Conservative (`T1`)

| ID | Item | Production location | Replay location | Classification | Evidence/notes |
|---|---|---|---|---|---|
| T1-01 | Entry point, `SMCInitSignal`, null/disabled gate | `T1:141-149` | `RE:549-557` | IDENTICAL | Same init, same `REJ_STRATEGY_DISABLED`/`REJ_INVALID_CONFIGURATION` order. The replay branch is dead in both (the driver already gates on enabled: `RT:357`, `RE:1307`). |
| T1-02 | `historyReady` gate before anything else | `T1:151-152` | `RE:559-560` | IDENTICAL | Same `REJ_HISTORY_NOT_READY` fail. *When* `historyReady` becomes true differs — see `EV-06`. |
| T1-03 | IDLE → `HTF_CONTEXT_READY`, side from `externalBias`, reject on UNKNOWN/RANGING | `T1:158-170` | `RE:565-577` | IDENTICAL | Same `REJ_NO_HTF_BIAS` condition and same side derivation from the bias. The bias *input* differs — see `DT-01`. |
| T1-04 | `FindSetupPoi` minimum history (`n<20`) | `T1:54-55` | `RE:465-466` | IDENTICAL | Same threshold and reason. |
| T1-05 | OB expiry anchor `since` (`ObExpiryBars`, `r[n-1-back].time`) | `T1:57-62` | `RE:468-473` | IDENTICAL | Same `MathMin(ObExpiryBars,n-1)` back-offset. Default `ObExpiryBars=200` in both (`CFG:156`, `RC:260`). |
| T1-06 | Candidate scan window / order (`scan=min(40,n-5)`, `idx=n-3 … ≥n-1-scan, ≥2`) | `T1:64,67` | `RE:475,478` | IDENTICAL | Same macro value 40 (`RE:68`), same descending order, same lower bound. Window is newest-relative, so the different array depth (600 vs full CSV) does not move it. |
| T1-07 | Candle-direction test per candidate (BUY needs bearish, SELL needs bullish) | `T1:70-73` | `RE:480-483` | IDENTICAL | Same strict comparisons (`close<open` / `close>open`). |
| T1-08 | `HasBosAfter(...,window=4)` BOS evidence | `T1:76-78` | `RE:485-487` | IDENTICAL | Same window 4, same helper (`SH:148-163`). |
| T1-09 | `FindDisplacementFvg(...,window=4)` FVG evidence | `T1:81-83` | `RE:489-491` | IDENTICAL | Same window 4, same helper (`SH:126-145`), same bullish flag. |
| T1-10 | `LiquiditySweptBefore(ctx,side,ob.time,since)` | `T1:86-89` | `RE:493-496` | IDENTICAL | Same helper (`SH:166-186`), same arguments, same liquidity store instance (`CTX:87`). |
| T1-11 | Candidate OB field population (`high/low/open/close`, four evidence flags, `htfBiasValid`, links) | `T1:91-103` | `RE:498-510` | IDENTICAL | Field-for-field identical. |
| T1-12 | `COrderBlockDetector::Validate(ob,true,true,true,true,bias,side,reason)` | `T1:105-111` | `RE:512-518` | IDENTICAL | Same five evidence arguments, same precedence gate (`OBD:168-239`); rejection continues the loop and stores `vreason`. |
| T1-13 | `m15Blocks.Register` + `GetById` readback, fail on either | `T1:114-117` | `RE:520-523` | IDENTICAL | Same failure reasons/notes. |
| T1-14 | Link overwrite after readback (`linkedLiquidityId`, `linkedFvgId`) | `T1:119-120` | `RE:525-526` | IDENTICAL | Same two writes on the returned copy. |
| T1-15 | Reason precedence when no candidate qualifies (no-liq â†’ no-FVG â†’ no-BOS) | `T1:124-127` | `RE:530-532` | IDENTICAL | Same `if/else if` ordering, same note. |
| T1-16 | POI registration (`pois.Register(ob,TF_SETUP,bias)`), setup bookkeeping, `barsSince=0` | `T1:182-193` | `RE:587-599` | IDENTICAL | Same OB-only overload (`POI:194-208`), so the POI zone is the OB full range (the validated FVG is *not* folded in) in both. |
| T1-17 | `POI_IDENTIFIED` â†’ `WAITING_FOR_PRICE` unconditional advance | `T1:197-201` | `RE:603-607` | IDENTICAL | Same unconditional transition in the same evaluation. |
| T1-18 | POI vanished guard | `T1:205-207` | `RE:611-613` | IDENTICAL | Same `REJ_NO_VALID_POI`. |
| T1-19 | Stage-0 "tested and reacted" scan over the **last 6 closed M15 bars**, first hit wins | `T1:214-220` | `RE:617-623` | IDENTICAL | Same `MathMax(0,n15-6)..n15-1` loop, same `CPOIManager::TestedAndReacted` (`POI:280-297`), same `stage=1; barsSince=0`. |
| T1-20 | Stage-0 expiry counter (`barsSince++`, expire when `> SetupMaxAgeBars`) | `T1:221-227` | `RE:624-631` | IDENTICAL | Same increment-then-test order and same `sm.Expire` + `REJ_SETUP_EXPIRED`. The counter is **in evaluations**, so its wall-clock meaning differs — see `EV-02`. |
| T1-21 | Mandatory previous-low/high M1 swing reference (`LastSwingLowBefore/HighBefore(m1,n1,n1-1)`) | `T1:234-242` | `RE:636-644` | IDENTICAL | Same helper (`SH:33-68`), same `beforeIdx=n1-1`, same waiting reason. |
| T1-22 | Sweep window arithmetic F2: `firstValid=prevIdx+PIVOT_RIGHT_BARS+1`, `fromIdx=max(firstValid,max(0,n1-maxAge))`, guard `fromIdx>n1-1` | `T1:244-258` | `RE:646-659` | IDENTICAL | Byte-identical arithmetic with the same constant (`CONST:26`) and same `maxAge` fallback to the M1 scan length. |
| T1-23 | `ScanForSweep(fromIdx..n1-1)` strict wick-through + close-back | `T1:257` | `RE:657-658` | IDENTICAL | Same detector (`LSD:143-187`), same strict inequalities. |
| T1-24 | Waiting note text for the previous-sweep wait | `T1:264-266` | `RE:666-667` | UNINTENTIONAL DRIFT | **Severity: Low.** Operator-precedence bug in the port: `"previous LOW":"previous HIGH"+" sweep"` drops the `" sweep"` suffix on the BUY branch. Waiting rejections are never written to `rejections.tsv` (`RE:1311,1317,1323` require `!sig.waiting`), so the text never reaches output — cosmetic only. |
| T1-25 | Sweep-not-found counter/expiry, then `lastSweep`/`sweepIdx`/`liquidityId=0`/`barsSince=0`, `LIQUIDITY_CONFIRMED` | `T1:259-277` | `RE:660-679` | IDENTICAL | Same order: increment, test expiry, wait; on success reset `barsSince`, record sweep, transition. |
| T1-26 | Breakout reference = opposite swing (`LastSwingHighBefore` for BUY) | `T1:286-291` | `RE:686-693` | IDENTICAL | Same helper, same side inversion, same `REJ_BREAKOUT_NOT_CONFIRMED` wait. |
| T1-27 | First-breakout scan start `fromIdx = sweepIdx>=0 ? sweepIdx : n1-120` | `T1:293-295` | `RE:695-699` | IDENTICAL | Same clamp `MathMax(0,…)`, same fallback constant 120 (`RE:69`). |
| T1-28 | Breakout wait + counter + expiry â†’ `ENTRY_CONFIRMATION` | `T1:296-308` | `RE:700-714` | IDENTICAL | Same increment-before-test, same `barsSince=0` on success. |
| T1-29 | M1 OB search `FindPrecedingOrderBlock(m1,n1,breakIdx,side,6)` | `T1:311-318` | `RE:717-723` | IDENTICAL | Same lookback 6 and same helper (`SH:89-123`). |
| T1-30 | M1 OB evidence overrides + `m1Blocks.Register` + `activeM1ObId` | `T1:320-336` | `RE:725-740` | IDENTICAL | Same forced evidence flags, same failure path (`REJ_OB_NOT_VALID` for register failure, not expiry). |
| T1-31 | Retest freshness check (`IsFresh`, `sm.Reject(REJ_OB_ALREADY_MITIGATED)`) | `T1:350-357` | `RE:752-758` | IDENTICAL | Same order (freshness before the retest test), same state-machine reject. |
| T1-32 | Retest counter placement (`barsSince++` **before** the retest test; expire on `> MaxBarsForRetest`) | `T1:359-361` | `RE:760-763` | IDENTICAL | Same placement. Counter is in evaluations — see `EV-02`. |
| T1-33 | Retest predicate on the newest closed M1 bar only (`m1[n1-1]`) | `T1:364-365` | `RE:765-766` | IDENTICAL | Same helper (`SH:189-202`) and same single-bar argument. The *number of M1 bars inspected* differs — see `EV-03`. |
| T1-34 | Entry = last closed M1 close; stop = zone edge; target = POI opposite edge | `T1:373-375`, `T1:396-402` | `RE:774-776`, `RE:537-544` | IDENTICAL | Same expressions (`StopForSide` `SH:205-208`; POI `upper/lower`), same `_Digits`â†’CSV-digits substitution in messages only. |
| T1-35 | Final field population, `RISK_VALIDATION` transition, `return true` | `T1:368-388` | `RE:768-790` | IDENTICAL | Same field set, same transition, same note. |

### 2.2 Type 2 — Scaling (`T2`)

| ID | Item | Production location | Replay location | Classification | Evidence/notes |
|---|---|---|---|---|---|
| T2-01 | Campaign-identity gate `campaignId==0` â†’ `REJ_SCALING_BLOCKED` | `T2:136-138` | `RE:1124-1126` | IDENTICAL | Same reason and note. |
| T2-02 | `campaignState==CAMP_SCALING_BLOCKED` gate | `T2:140-142` | `RE:1127-1128` | IDENTICAL | Equivalent — and **unreachable in both**: `RT` never assigns `CAMP_SCALING_BLOCKED` to `ctx.campaignState` (only `INITIAL_ENTRY/SCALING_ALLOWED/PROTECTED/RECOVERY_REQUIRED/NONE`, `RT:622,637,661,704,810,1122,1151`); the real block lives in `CCampaignRisk::IsScalingBlocked` (`CampaignRisk.mqh:375`) and is only consulted in `HandleSignal` (`RT:460`). |
| T2-03 | `historyReady` gate | `T2:144-145` | `RE:1129-1130` | IDENTICAL | Same fail. |
| T2-04 | IDLE â†’ `HTF_CONTEXT_READY` ("campaign active") | `T2:151-156` | `RE:1136-1141` | IDENTICAL | Same unconditional transition. |
| T2-05 | Sweep-recency anchor `since` = now−24h, overridden by `ObExpiryBars*PeriodSeconds(TF_SETUP)` | `T2:161-163` | `RE:1145-1147` | IDENTICAL | Same formula; replay uses `::PeriodSeconds(m_cfg.setupTf)` (default M15 = `TF_SETUP`, `RC:237`). Non-default `setupTf` in a replay config would diverge from production's hard-coded `TF_SETUP` — config-level caveat only. |
| T2-06 | `FindRecentEngineeredSweep`: pass 1 confirmed inducement, pass 2 experimental (opt-in), newest-first, `experimentalSeen`/`usedExperimental` out-params | `T2:82-117` | `RE:1081-1112` | IDENTICAL | Same two passes, same `n-1 â†’ 0` order, same early returns and same flags. |
| T2-07 | `IsConfirmedInducement`, `IsExperimentalEquality`, `SweepUsable` | `T2:51-76` | `RE:800-820` | IDENTICAL | Same predicates. Replay has one shared `SweepUsable`; production's Type-3 copy omits the `since>0` guard (`T3:69-75`) but its `since` is always >0, so no behavioural difference. |
| T2-08 | No-sweep wait: `barsSince++`, expire on `> SetupMaxAgeBars` (guarded by `>0`), `REJ_NO_ENGINEERED_LIQUIDITY` | `T2:168-181` | `RE:1152-1166` | IDENTICAL | Same order and same zero-guard. |
| T2-09 | Experimental-only refusal â†’ `REJ_EXPERIMENTAL_EVIDENCE_ONLY` | `T2:170-173` | `RE:1154-1157` | IDENTICAL | Same condition `experimentalSeen && !ExperimentalAllowed()`, same reason. |
| T2-10 | Warning log when a scale-in is gated on EXPERIMENTAL equality evidence | `T2:182-183` | absent (`RE:1166-1178`) | UNINTENTIONAL DRIFT | **Severity: Low.** Log-only omission; no decision reads the logger. |
| T2-11 | Side from `bullishSweep`, setup bookkeeping, `WAITING_FOR_PRICE`â†’IDLE re-arm, â†’`HTF_CONTEXT_READY` | `T2:185-194` | `RE:1168-1177` | IDENTICAL | Same sequence, same ignored transition results. |
| T2-12 | Legal-path walk `HTF_CONTEXT_READY → POI_IDENTIFIED → WAITING_FOR_PRICE → LIQUIDITY_CONFIRMED` (Phase-1 fix in production) | `T2:197-213` (three explicit transitions, each preconditions-checked) | `RE:1180-1185` (single `Transition(…,STRAT_LIQUIDITY_CONFIRMED,…)`) | UNINTENTIONAL DRIFT | **Severity: High.** The transition table (`SM:43-44`) allows only `POI_IDENTIFIED / IDLE / REJECTED / EXPIRED` out of `HTF_CONTEXT_READY`; `HTF_CONTEXT_READY → LIQUIDITY_CONFIRMED` is illegal, so `sm.Transition` returns false and the port takes `Fail(REJ_INVALID_CONFIGURATION,"illegal transition")`. **Replay Type 2 can never reach `LIQUIDITY_CONFIRMED`**, therefore never finds an M1 OB, never waits for a retest and can never emit a scale-in — independent of data. Every bar with a usable engineered sweep instead records an INVALID_CONFIGURATION rejection. The legal-path fix named in `G1:351` was applied to `T2` but not carried into `RE`. |
| T2-13 | M1 OB search lookback 8 at `n1-1` | `T2:225-228` | `RE:1193-1196` | IDENTICAL | Same lookback and same `REJ_OB_NOT_VALID` wait. |
| T2-14 | Degenerate-zone guard (`high>low`, `low>0`) and displacement guard F5 | `T2:230-236` | `RE:1198-1203` | IDENTICAL | Same two guards, same `Fail` (hard) vs `Wait` (soft) split. |
| T2-15 | OB evidence overrides, register, `WAITING_FOR_RETEST` | `T2:238-249` | `RE:1205-1216` | IDENTICAL | Same field set (note: `active=true` set in both, `T2:246`, `RE:1213`). |
| T2-16 | Retest freshness + `sm.Reject` | `T2:259-268` | `RE:1223-1232` | IDENTICAL | Same order and reason. |
| T2-17 | Retest wait: `barsSince++` **and** `MaxBarsForRetest` expiry before/around the retest test | `T2:270-278` | `RE:1234-1235` (test only) | UNINTENTIONAL DRIFT | **Severity: High.** The port omits both the increment and the `sm.Expire("retest window exceeded")`/`REJ_SETUP_EXPIRED` branch. Production abandons a scale-in that is not retested within `MaxBarsForRetest` evaluations (`CFG:157` = 10); replay waits forever, so a late retest that production rejected can still be approved, and the setup never expires. Currently masked by T2-12 (the path is unreachable), which makes it a latent second defect. |
| T2-18 | Signal fields, `targetPrice=0.0`, `RISK_VALIDATION`, note | `T2:280-294` | `RE:1237-1252` | IDENTICAL | Same entry (`m1[n1-1].close`), same stop, same explicit `0.0` target. |
| T2-19 | `chochConfirmed` from internal structure direction | `T2:222-223` | `RE:1190-1191` | IDENTICAL | Same expression. Input depends on `EV-05`/`DT-01`. |

### 2.3 Type 3 — Liquidity Hunt (`T3`)

| ID | Item | Production location | Replay location | Classification | Evidence/notes |
|---|---|---|---|---|---|
| T3-01 | Volume-config fail-closed gate before everything (`ValidateVolumeConfig`) | `T3:159-164` | `RE:888-890` | IDENTICAL | Same reason `REJ_VOLUME_CONFIGURATION_INVALID` and same no-default policy. Replay caches the verdict once at `Init` (`RE:1718`) vs production re-validating per call (`CFG:280`) — equivalent for a static config. Which *evaluations* happen at all differs — see `GS-15`. |
| T3-02 | `historyReady` gate | `T3:166-167` | `RE:892-893` | IDENTICAL | Same fail. |
| T3-03 | Minimum M1 bars `max(60, TickVolumeLookback+5)` | `T3:174-176` | `RE:899-900` | IDENTICAL | Same expression. Array depth 900 vs full CSV is a `DT-06` caveat for lookbacks near the 900 cap. |
| T3-04 | `ComputeVolumeStats` â‰¡ `Type3VolumeStats`: SMA/EMA/MEDIAN, `from=total-1-lookback`, `to=total-2`, `current=m1[total-1]`, `counted<minSamples` and `anyNonZero` guards, ratio | `T3:80-140` | `RE:823-876` | IDENTICAL | Line-for-line equivalent (EMA seeded with the window SMA then smoothed oldestâ†’newest; median via in-place `ArraySort`; identical `invalidReason` strings). |
| T3-05 | Ratio below `RelativeVolumeThreshold` â†’ waiting | `T3:183-187` | `RE:908-912` | IDENTICAL | Same comparison and same proxy disclaimer text. |
| T3-06 | IDLE â†’ `HTF_CONTEXT_READY` on a valid volume proxy | `T3:189-194` | `RE:914-920` | IDENTICAL | Same. |
| T3-07 | Hunt scan window and `since` (`scanFrom=max(0,n1-120)`, `since=m1[scanFrom].time`) | `T3:203-204` | `RE:929-930` | IDENTICAL | Same 120-bar macro (`RE:71`). |
| T3-08 | Two-pass hunt search (confirmed inducement, then experimental with explicit opt-in) + `experimentalSeen` refusal | `T3:206-239` | `RE:932-965` | IDENTICAL | Same newest-first iteration, same refusal reason `REJ_EXPERIMENTAL_EVIDENCE_ONLY`, same wait text. |
| T3-09 | Warning log for EXPERIMENTAL-gated hunt | `T3:240-241` | absent (`RE:966-987`) | UNINTENTIONAL DRIFT | **Severity: Low.** Log-only omission. |
| T3-10 | Close-beyond confirmation on the sweep bar (`sweepClose` vs `price`) | `T3:243-251` | `RE:967-972` | IDENTICAL | Same inequality per side, same waiting reason. |
| T3-11 | Setup bookkeeping, `WAITING_FOR_PRICE`â†’IDLE re-arm, â†’`HTF_CONTEXT_READY` | `T3:253-265` | `RE:974-986` | IDENTICAL | Same. |
| T3-12 | Legal-path walk `HTF_CONTEXT_READY â†’ POI_IDENTIFIED â†’ WAITING_FOR_PRICE â†’ LIQUIDITY_CONFIRMED` | `T3:268-280` | `RE:989-994` (single jump to `LIQUIDITY_CONFIRMED`) | UNINTENTIONAL DRIFT | **Severity: High.** Same defect as T2-12: the jump is illegal per `SM:43-44`, so the port returns `REJ_INVALID_CONFIGURATION` and **never reaches the zone/trigger block (`RE:997-1072`)**. Replay Type 3 can therefore never produce a signal, never reaches `ENTRY_CONFIRMATION`, and never exercises the confirm-bar logic. This directly contradicts `G1:374-384`, which states Type 3 is "structurally reachable"; it is reachable in `T3` but not in `RE`. |
| T3-13 | Hunt level reload by id | `T3:285-288` | `RE:999-1002` | IDENTICAL | Same `GetById` + `REJ_NO_LIQUIDITY_SWEEP` fail. (Unreachable in replay — T3-12.) |
| T3-14 | Target reference = opposite M1 swing (`LastSwingHighBefore/LowBefore`) with `<=0` guard | `T3:292-299` | `RE:1006-1012` | IDENTICAL | Same helper and guard. |
| T3-15 | Entry zone = wick extreme â†” level, ordered (`zoneLow/zoneHigh` swap) | `T3:301-307` | `RE:1014-1018` | IDENTICAL | Same construction and same normalisation swap. |
| T3-16 | Confirm-bar timing `hunt.sweptTime == m15[n15-1].time` **and** close beyond on `m1[n1-1]`; wait otherwise | `T3:309-330` | `RE:1020-1039` | IDENTICAL | Same two conditions, same `REJ_RETEST_NOT_CONFIRMED` wait, same comment block. NOTE: on replay's cadence the "confirming close" is always the M1 bar that closed at the M15 boundary, whereas production samples every M1 close — see `EV-03`/`EV-04`. |
| T3-17 | `ENTRY_CONFIRMATION` deferred until the trigger fires | `T3:332-338` | `RE:1041-1048` | IDENTICAL | Same deferred transition and failure handling. |
| T3-18 | Signal fields (entry=`lastClose`, stop=zone edge, target=swing, `poiId/obId=0`), `chochConfirmed`, trailing note, `RISK_VALIDATION` | `T3:340-360` | `RE:1050-1071` | IDENTICAL | Same fields; trailing note uses the same `TrailingTriggerR`/`TrailingDistancePoints` validity test (`CFG`) with no `m_cfg!=NULL` prefix (replay has a non-null config). |
| T3-19 | M1 scan constant 120 in the constructor vs replay macro | `T3:143,149,203` | `RE:71,929` | IDENTICAL | Same value; replay's `m_m1ScanBars` member is intentionally not ported. |

### 2.4 Shared helpers and engines (`SH`)

Both sides call the **same** functions from the same headers; the rows below verify the call sites and
arguments, and isolate the cases where the *inputs* differ.

| ID | Item | Production location | Replay location | Classification | Evidence/notes |
|---|---|---|---|---|---|
| SH-01 | `CStrategyHelpers::LastSwingLowBefore/HighBefore` (confirmed pivots only, strictly before `beforeIdx`, newest first) | `SH:33-68`; called `T1:237,239,288,289`, `T3:295,297` | `RE:639,641,689,691,1008,1010` | IDENTICAL | Shared static code. Depends on the M1 array contents only; depth caveat `DT-06`. |
| SH-02 | `FindBreakoutClose` (first close strictly beyond the level, inclusive scan) | `SH:71-85`; `T1:295` | `RE:698-699` | IDENTICAL | Same inclusive `[a,b]` scan and strict comparisons. |
| SH-03 | `FindPrecedingOrderBlock` (last opposite candle before `beforeIdx`, full-range zone, evidence flags cleared) | `SH:89-123`; `T1:317`, `T2:227` | `RE:721,1194` | IDENTICAL | Same scan bounds (`start=min(total-1,beforeIdx-1)`, `stop=max(0,start-maxLookback)`) and same field initialisation. |
| SH-04 | `FindDisplacementFvg` (FVG in `[obIdx+2, obIdx+window]`, direction filter, must sit beyond the OB edge) | `SH:126-145`; `T1:82` | `RE:490` | IDENTICAL | Same `CFVGDetector::DetectAt` call and same positional filters. |
| SH-05 | `HasBosAfter` (last opposite swing before the pivot index, then first close beyond within `window`) | `SH:148-163`; `T1:77` | `RE:486` | IDENTICAL | Same window semantics and same `MathMin(total-1, pivotBeforeIdx+window)` clamp. |
| SH-06 | `LiquiditySweptBefore` (SWEPT, `sweptTime<=beforeTime`, `since` filter, sweep direction by side) | `SH:166-186`; `T1:87` | `RE:494` | IDENTICAL | Same predicate over the same `CLiquidityEngine` instance. |
| SH-07 | `OrderBlockRetested` (wick enters full-range zone AND close back outside) | `SH:189-202`; `T1:364`, `T2:270` | `RE:765,1234` | IDENTICAL | Same predicate in both. |
| SH-08 | `StopForSide` (zone edge) | `SH:205-208`; `T1:374`, `T2:285` | `RE:775,1242` | IDENTICAL | Same. |
| SH-09 | `CSwingDetector::Detect` 2/2 pivot confirmation (`PIVOT_LEFT_BARS=PIVOT_RIGHT_BARS=2`, strict inequality, confirmed only when `idx+right<=total-1`) | `SW:116-172`, `SW:128-137`; `CONST:25-26`; used `SH:39,58`, `RT:189`, `RE:404` | same header, `RE:404` | IDENTICAL | Shared code, `includeUnconfirmed=false` everywhere. Confirmation timing is therefore identical *given the same array*. |
| SH-10 | `CLiquiditySweepDetector` wick-through + close-back, strict `!=` equality rules, `ScanForSweep` first-hit semantics | `LSD:56-187`; `T1:257`, `LE:281-283` | `RE:657` | IDENTICAL | Shared code; both go through `CLiquidityEngine::UpdateOnBar` (`LE:281-283`) for level state, so sweep confirmation is identical on identical bars. |
| SH-11 | `CLiquidityEngine::UpdateOnBar` state advance (APPROACHED before SWEPT, close-through invalidation, terminal-state skips) | `LE:247-319`; called `RT:336` | `RE:1383` | IDENTICAL | Same function on the same bar; transitions are latency-free and monotonic, so the different **call frequency** (every timer tick in production vs once per setup bar in replay) cannot change the resulting level states for a given closed-bar sequence. |
| SH-12 | `COrderBlockDetector::Validate` (precedence: side â†’ zone â†’ displacement â†’ BOS â†’ FVG â†’ liquidity â†’ bias) | `OBD:168-239`; `T1:106` | `RE:513` | IDENTICAL | Shared code, same argument vector `(true,true,true,true,bias,side)`. |
| SH-13 | `COrderBlockManager::Register` (degenerate-zone refusal, id allocation, restored-mitigation latch) | `OBM:188-234`; `T1:114,328`, `T2:243` | `RE:520,733,1210` | IDENTICAL | Same code. Production additionally installs a persistence seam (`RT:1017-1025`, `OBM:207-217`); replay passes `NULL`, so the difference is limited to restart restoration, which does not exist in replay. |
| SH-14 | `COrderBlockManager::UpdateOnBar` FIRST-TOUCH mitigation (`bar.low<=ob.high && bar.high>=ob.low`, strictly newer bar, monotonic latch) | `OBM:259-307`; M15 `RT:337`, M1 `RT:391` | M15 `RE:1384`, M1 `RE:1399-1400,1408` | IDENTICAL | Same code and same bar set. **Ordering** is preserved: the M1 pass runs after the evaluations in both (`RT:338-341` comment + `RT:389-392`; `RE:1387-1410`). |
| SH-15 | `COrderBlockManager::IsFresh` (only `OB_FRESH` counts) | `OBM:310-316`; `T1:351`, `T2:262` | `RE:752,1226` | IDENTICAL | Same. |
| SH-16 | `CPOIManager::Register` (zone = OB range when no valid FVG, `active=true`) and `TestedAndReacted` (entered AND closed beyond) | `POI:151-208`, `POI:280-297`; `T1:182,218` | `RE:587,621` | IDENTICAL | Same overload used (OB-only), same predicate. |
| SH-17 | `CStructureEngine`/`CExternalStructure`/`CInternalStructure` implementation (levels from 2/2 pivots, close-only breaks, BOS/CHoCH classification, one break per bar) | `SE:169-257`, `SE:351-378`; `RT:316-317` | `RE:1366-1367` | IDENTICAL | The engine code is shared unchanged; external and internal are separate instances in both (`CTX:83-84`). The **inputs** are not the same — see `EV-05`, `DT-01`. |
| SH-18 | `CInducementDetector::Detect` + evidence class derived from kind at registration (swing â†’ CONFIRMED_SWING, equal H/L â†’ EXPERIMENTAL_EQUALITY) | `IND:102-134`; `LE:211-220`; `RT:226-245` | `RE:434-455` | IDENTICAL | Same call `(pivots,np,levels,lc,SCOPE_INTERNAL,ind,32)`; the evidence class is assigned inside `LE::AddLevel` in both, so the Type2/Type3 classification predicates see the same values. |
| SH-19 | `CDailyLiquidity::PreviousDayExtremes` (newest closed day bar) | `DL:53-62`; `RT:331` | `RE:1377` | IDENTICAL | Same function; the D1 series feeding it differs — see `DT-02`. |
| SH-20 | `RefreshLiquidity` port: daily H/L, up to 8 newest M15 swings, experimental equal H/L (opt-in, 12-pivot window, tolerance in points), inducement levels | `RT:173-246` | `RE:371-455` | IDENTICAL | Step-for-step port including the 8-level cap and the `np-12` window. Two substitutions: point size (`DT-07`) and the D1 source (`DT-02`). |
| SH-21 | `AddLiquidityIfNew` de-duplication (same kind within `point*0.5`) | `RT:248-264` | `RE:371-385` | IDENTICAL | Same predicate. Point derivation differs only if the CSV precision differs from the broker's digits (`DT-07`). |
| SH-22 | M15 OB-manager update cadence (production: every timer tick and every new bar; replay: once per setup bar) | `RT:337` | `RE:1384` | UNINTENTIONAL DRIFT | **Severity: Low.** `UpdateOnBar` is idempotent for *state* (monotonic latch), but the `touchCount++` on the already-mitigated branch (`OBM:297-304`) fires once per call, so production inflates `touchCount` by the number of ticks in which the newest closed M15 bar touches the zone. `touchCount` is only read by `RestoredAsMitigated` (`OBM:107`) and by persistence of already-mitigated zones (`RT:268-284`), so no entry decision changes; only the persisted counter differs. |
| SH-23 | State transition recording (`RecordTransitionLine`, `RejectStrategy`, `ExpireStrategy`, `CampaignTransition`) | production logs through `CSMCLogger` (`SM:85-117`), no TSV | `RE:187-329` | INTENTIONAL REPLAY DIFFERENCE | Replay must emit `state_transitions.tsv` (`G1:240-254`); the state changes themselves are the same ones (T1 rows), the record format is analysis plumbing. |

### 2.5 Evaluation cadence and driver (`EV`)

| ID | Item | Production location | Replay location | Classification | Evidence/notes |
|---|---|---|---|---|---|
| EV-01 | Evaluation trigger | `RT:346-351`: `newM15=(lastM15BarIndex!=n15-1)`, `newM1=(lastM1BarIndex!=n1-1)`, `if(!newM15 && !newM1) return;` — reached from `OnTimer` every `InpTimerSeconds=5` (`RT:1206-1213`, `EA:98,196,238-241`) for **all** symbols, and from `OnTick` for the chart symbol (`RT:1195-1204`) | `RE:1769-1804` `Step` → only timeline times built from **setup bars** (`RE:1538-1566`), `ProcessSymbolBar` (`RE:1330`) | UNINTENTIONAL DRIFT | **Severity: High.** Production evaluates each symbol on **every closed M1 bar** (the condition reduces to "a new M1 bar closed", since an M15 close is also an M1 close): ~1 evaluation/min/symbol. Replay evaluates only on **closed M15 bars**: 1 evaluation per 15 min/symbol. The strategies are therefore the same code shape but sampled 15× less often; every M1-resolution decision (sweep, breakout, M1 OB identification, retest) can only be observed at the next M15 boundary in replay. |
| EV-02 | Meaning of the setup-expiry counters (`SetupMaxAgeBars=50`, `MaxBarsForRetest=10`) | `T1:223-225,261-263,297-299,359-361`; `T2:174-178,272-276`; defaults `CFG:156-157` = 50/10 | `RE:626-629,662-665,701-704,760-763`; `RE:1158-1160`; defaults `RC:260-262` = 50/10 | UNINTENTIONAL DRIFT | **Severity: High.** Both sides count **evaluations**, not bars, and evaluations are 1/min (production) vs 1/15 min (replay). `SetupMaxAgeBars=50` means ~50 **minutes** of production wall-clock but 50 **M15 bars = 12.5 hours** in replay; `MaxBarsForRetest=10` means ~10 minutes vs 2.5 hours. Setup persistence, POI ageing and retest windows therefore differ by a factor of 15 in wall-clock terms, so approval timing and even approval existence diverge. This is the single largest timing divergence in the port. |
| EV-03 | Retest-detection granularity | `T1:364`, `T2:270` called on every closed M1 bar | `RE:765,1234` called only on the newest M1 bar at an M15 boundary (`m1[n1-1]`) | UNINTENTIONAL DRIFT | **Severity: High.** Production tests `OrderBlockRetested` against each of the ~15 M1 bars that close inside an M15 window; replay tests exactly one of them (the last). A retest that touches the zone and closes back on an intermediate M1 bar is *detected* in production and *invisible* in replay, and the port cannot recover it later because the intermediate bars are never passed to the predicate. Combined with EV-02 this can expire a setup that production would have approved. |
| EV-04 | Entry reference price and signal instant (`entryPrice = m1[n1-1].close`) | `T1:373`, `T2:284`, `T3:324` | `RE:774,1241,1033` | UNINTENTIONAL DRIFT | **Severity: High.** The *rule* is identical (last closed M1 close), but the sampling instant is not: production can approve at any M1 boundary (e.g. 09:07 with the 09:06 close), replay only at M15 boundaries (09:15 with the 09:14 close). For a signal both sides produce, the recorded entry price/timestamp differ by up to 14 minutes of price action; and because the retest bar was different (EV-03), the stop/target can differ through the OB/POI ids selected. |
| EV-05 | `CStructureEngine::Update` input contract: append-only array assumed ("a re-sliced history resets; an append-only array of unchanged length is assumed unchanged data", `SE:54-58`, `SE:358-361`) | `RT:316-317` fed by fixed-length rolling windows: `ClosedBars` returns the **last** `m_wantBars[slot]` bars (`MD:221-232`, `MD:151-162`: H4 400, M15 600, M1 900), so the array **length is pinned while its contents shift** | `RE:1366-1367` fed by growing arrays (`st.biasBars`/`st.m15` from `BarsClosedBefore`, `HD:569-580`) | UNINTENTIONAL DRIFT | **Severity: High.** In production, once the cache is full the closed-bar count stops changing, so `Update()` returns 0 at `SE:360-361` and the engine's structure/bias only refreshes when a length change triggers the reset path (`SE:358-359`). In replay the arrays grow monotonically, so every new closed bar is processed and levels/breaks accumulate exactly as the engine intends. Consequence: `externalBias`/`internalBias` (and every `ctx.external`/`ctx.internal` read: Type-1 bias gate, Type-2/3 `chochConfirmed`, liquidity inducement levels derived from `internal.LevelCount()`) are computed from different state machines on the two sides. The engine's own tests exercise it with a *growing* array and pin the frozen behaviour for an *unchanged-length* array (`MQL5/Tests/Unit/Test_Structure.mqh:405` grows 6 -> total; `:411-414` asserts repeated same-length `Update()` returns 0), which is exactly the case production feeds it every tick. This is a production-side defect surfaced by the port, not merely a port bug — but it is a divergence and it gates every entry. |
| EV-06 | History-readiness gate | `RT:293-300` + `MD:234-239` it requires **all seven slots** ready (â‰¥30 bars each: W1/D1/H4/H1/M15/M5/M1), then `RT:309-313` requires `n4>=20 && n15>=30 && n1>=30` | `RE:1357-1361`: `n15>=minSetupBars && n1>=minExecBars` (default 30/30, `RC:268-269`) | UNINTENTIONAL DRIFT | **Severity: Low.** Replay can start evaluating before production would (production additionally needs W1/H1/M5/D1 depth). Divergence is confined to the very beginning of a run. |
| EV-07 | Rejections emitted while history is not ready | `RT:294-300`: returns **before** the strategies run, so no `HISTORY_NOT_READY` row is produced | `RE:1403` evaluates regardless; each `Eval*` returns `Fail(REJ_HISTORY_NOT_READY)` which `RE:1311,1317,1323` records (non-waiting) | UNINTENTIONAL DRIFT | **Severity: Medium.** Replay writes up to three `HISTORY_NOT_READY` rejection rows per symbol per setup bar until warm; production writes none. Evidence-only divergence, but it inflates `rejections.tsv` and any per-reason tally used as Phase 2 evidence. |
| EV-08 | Strategy evaluation order within one evaluation | `RT:357-387`: Type1 â†’ Type3 â†’ Type2 | `RE:1303-1325`: Type1 â†’ Type3 â†’ Type2 | IDENTICAL | Same order, same per-evaluation `SMCInitSignal` reset, same `!waiting` recording filter. |
| EV-09 | Duplicate-evaluation / duplicate-bar suppression | `RT:347-351` last-index comparison | `RE:1332-1338` `lastProcessedBarTime` + `Step` re-feed refusal (`RE:1773-1778`) | IDENTICAL | Different mechanism, same guarantee: one evaluation per (symbol, new bar) and no re-processing. |
| EV-10 | M1 OB mitigation consumption cursor | `RT:389-392` (after evaluation, `UpdateOnBar` idempotent per bar index) | `RE:1396-1401` pre-consume to `n1-2`, then `RE:1406-1410` consume `n1-1` after evaluation, cursor `m1Consumed` | IDENTICAL | Equivalent bar set and equivalent ordering: the bar closing at the evaluation instant is consumed *after* the strategies in both, which is the Phase-1 fix both sides claim (`RT:338-341`, `RE:1387-1395`). |

### 2.6 Gates, records and campaign identity (`GS`)

| ID | Item | Production location | Replay location | Classification | Evidence/notes |
|---|---|---|---|---|---|
| GS-01 | Session gate before any entry (`CSessionManager::IsEntryAllowed(TimeGMT())`) and `REJ_OUTSIDE_SESSION` recording | `RT:401-409`; `SESS:205-207` | absent; `RE:218,250` hard-code `session=SESSION_OFF` | NOT IMPLEMENTED | **Severity: High.** Production suppresses every entry outside the configured London/New York windows and records `REJ_OUTSIDE_SESSION`; replay approves regardless of session and stamps `session=OFF` (`TY:364-369`). Consequently replay's approved set is a strict superset in time, and approved signals fall at times production would never trade. Phase 2C is scheduled to add this; until it does, replay approvals cannot be compared against live ones. |
| GS-02 | Duplicate-signal gate (key = symbol, type, side, structureId, obId, barTime) | `RT:412-420` + `IDS:112-118` (numeric encoding) | `RE:1267-1276` + `RE:332-338` (text encoding) | IDENTICAL | Same field set, so the same collisions and the same `REJ_DUPLICATE_SIGNAL`; encoding differs but equality semantics are preserved within a run. The **registration point** differs (`RT:634` registers only after a broker fill; `RE:1291` registers on approval) — intrinsic to `GS-12`. |
| GS-03 | Campaign-identity gate: Type 1 is refused while a campaign is live on the symbol | `RT:422-431` | `RE:1278-1286` | IDENTICAL | Same condition `!startsCampaign && sig.type==ENTRY_TYPE_1`, same `REJ_DUPLICATE_SIGNAL` + "campaign already active on symbol". |
| GS-04 | Campaign-consistency gates F9/F8: campaign exists in the risk engine, `CAMP_RECOVERY_REQUIRED`, side match, `IsScalingBlocked` | `RT:433-467`; `CampaignRisk.mqh:375` | absent | INTENTIONAL REPLAY DIFFERENCE | Justified by "no risk engine / no campaign book" (`G1:352`). Consequence to state honestly: replay cannot suppress a scale-in that production's campaign state would block, and cannot reject a direction-mismatched scale-in; replay's Type-2 approval set is a superset in this respect (currently moot because of T2-12). |
| GS-05 | `RECOVERY_REQUIRED` symbol gate | `RT:469-477` | absent | INTENTIONAL REPLAY DIFFERENCE | Broker/state reconciliation gate (`RT:471`, `RT:1079-1162`); no counterpart is possible without broker state. |
| GS-06 | Pre-flight portfolio/campaign budget gate | `RT:479-495` | absent | INTENTIONAL REPLAY DIFFERENCE | Needs `CCampaignRisk`/`CPortfolioRisk` plus account equity. |
| GS-07 | Single authoritative daily-loss-limit gate | `RT:497-510` | absent | INTENTIONAL REPLAY DIFFERENCE | Needs realised P&L from broker history (`RT:764-783`). |
| GS-08 | Risk plan construction (volume, risk money, stop distance, spread snapshot) and its rejection reasons | `RT:512-524` | absent | INTENTIONAL REPLAY DIFFERENCE | `SRiskPlan` (`TY:395-410`) is an execution artefact; replay records no volume/risk. |
| GS-09 | `COrderValidator` (symbol specs, stops level, spread, margin, trade mode) | `RT:526-543` | absent | INTENTIONAL REPLAY DIFFERENCE | Broker-side validation; replay has no `SymbolInfo*` and no account. |
| GS-10 | Execution state-machine gate (`state==RISK_VALIDATION` only; `READY_TO_EXECUTE`/`EXECUTING`) | `RT:545-562` | absent | INTENTIONAL REPLAY DIFFERENCE | Replay stops at `RISK_VALIDATION` (`RE:786,1067,1249`); no execution states are entered. |
| GS-11 | Scale-in marker claim across restarts (F10) | `RT:564-574` | absent | INTENTIONAL REPLAY DIFFERENCE | Persistence/duplicate-fill protection. |
| GS-12 | Order sending, fill handling, campaign creation/registration, campaign-state transitions (`CAMP_INITIAL_ENTRY` / `CAMP_PROTECTED` / `CAMP_SCALING_ALLOWED` + `BlockScaling`) | `RT:576-670` | `RE:1289-1300` records the signal and labels a local campaign (`CAMP_INITIAL_ENTRY` only) | INTENTIONAL REPLAY DIFFERENCE | Replay is analysis-only by construction (`RE:1-19`). This is the gate set that makes replay's "approved" a superset of production's "executed". |
| GS-13 | Campaign lifecycle: release on close, strategy-machine reset, setup reset, `campaignId` cleared | `RT:727-761` + `RT:792-818` (`ReleaseCampaignBinding` â†’ `ctx.ResetSetup()`, `strategies[st].Reset("campaign closed")`) | no close path; `ctx.campaignId` is set once (`RE:1293-1300`) and never cleared; no `Reset`/`ForceState` exists in `RE` | INTENTIONAL REPLAY DIFFERENCE | Justified by "no position management", but the consequences must be stated: (i) after the first approved signal on a symbol, `GS-03` blocks every later Type-1 signal for the rest of the run, so a symbol can contribute **at most one campaign**; (ii) `EXPIRED`/`REJECTED` machines are terminal (`SM:63-66` allows only â†’IDLE) and replay has no reset, so once a strategy machine expires it is silent forever, whereas production resets all three machines when the campaign closes. Replay signal counts are therefore not "opportunity counts". |
| GS-14 | Rejection recording policy "actionable only" (skip `waiting` conditions) | `RT:141-170` (`if(sig.reject!=REJ_NONE && !sig.waiting)` at `RT:168-169`) | `RE:1311,1317,1323` (`!sig.waiting`) | IDENTICAL | Same filter, same "waiting is not a rejection" policy. |
| GS-15 | Whether Type 3 is evaluated at all when the volume configuration is invalid | `RT:1060` sets `m_type3.SetEnabled(Type3Enabled && tradingEnabled)` where `Type3Enabled = EnableType3 && baseOk && exitCfgOk && volumeOk` (`CFG:259-271`); `RT:367` then never calls `Evaluate` | `RE:1313-1318` calls `EvalType3` whenever `enableType3`, regardless of volume validity (only `RE:1719` flips the unused `Type3Enabled` flag) | UNINTENTIONAL DRIFT | **Severity: Medium.** Production produces *no* Type-3 evidence when the volume config is invalid; replay produces one `VOLUME_CONFIGURATION_INVALID` rejection per symbol per setup bar (this is exactly the 240 Type-3 rows described in `G1:363-365`). Neither side approves, but the rejection evidence means different things. |
| GS-16 | `REJ_INVALID_CONFIGURATION` from a refused transition | production checks transition results and fails (`T2:204-211`, `T3:271-278`) | replay's `Fail("illegal transition")` branches at `RE:1182-1183`, `RE:991-992` | UNINTENTIONAL DRIFT | **Severity: High.** Row recorded separately because it is the observable *symptom* of T2-12/T3-12: replay emits `INVALID_CONFIGURATION` rejections on every bar where a sweep/hunt is usable, in both types. If such rows appear in `rejections.tsv` they are a port defect, not a market condition. |
| GS-17 | Session/structure/OB fields carried in the record (`session`, `htfBias`, ids, evidence flags) | `RT:141-166` (`r.session=m_sessions.ActiveSession(TimeGMT())`) | `RE:198-261` (`SESSION_OFF`) | INTENTIONAL REPLAY DIFFERENCE | Consequence of GS-01; documented in `G1:313-315`. |

### 2.7 Data, timeframes and time (`DT`)

| ID | Item | Production location | Replay location | Classification | Evidence/notes |
|---|---|---|---|---|---|
| DT-01 | External (H4) structure input: **real broker H4** vs **M15-derived H4** | `RT:304,316` — `ClosedBars(TF_EXTERNAL)` from `CopyRates` (`MD:84`), 400 bars | `RE:1349-1352,1366` — `CReplayBarAggregator(setupTfâ†’biasTf)` buckets `floor(time/14400)*14400` (`HD:762`), complete buckets only (`HD:763,786`) | UNINTENTIONAL DRIFT | **Severity: High.** The derived H4 bars are aligned to Unix-epoch 4-hour buckets, not to the broker's H4 grid (a broker on UTC+2/+3 has H4 bars opening at :00 of the local day). The OHLC of a bucket, and hence every 2/2 pivot, break and the resulting `externalBias`, can differ from a real H4 bar. `externalBias` gates **every** Type-1 entry (`T1:158-162`) and is copied into signals, so this can change which signals exist. It is documented as a limitation (`G1:320-322`) but it is not justified by "analysis-only" — it is an implementation shortcut; a real-H4 CSV (or the provider in §4) removes it. |
| DT-02 | Daily (D1) input and day-boundary assumption: **real D1 bars** vs **M15-derived D1** | `RT:328-332` + `DL:53-62` (newest closed D1 bar from `CopyRates`, broker-day grid) | `RE:1374-1379` + `HD:762` (`floor(time/86400)*86400`, i.e. **UTC** midnight) | UNINTENTIONAL DRIFT | **Severity: Medium.** Same function (`DL:53-62`), different day definition: the port's "previous day" is the last complete UTC-midnight bucket, production's is the last complete broker-day bar. For a UTC+2/+3 server the affected window is up to 3 hours of the day, so the previous-day high/low level — and the `LIQ_DAILY_HIGH/LOW` entries it creates (`RE:395-399`, `RT:181-185`) — differ. These levels feed `LiquiditySweptBefore` (Type 1) and the inducement/hunt passes (Types 2/3). |
| DT-03 | Closed-bar visibility rule (forming bar never used) | `MD:69-77` (`ClosedCount` excludes the forming bar by comparing `TimeCurrent()-lastBarTime`) | `HD:604-607,656-661,569-580` (bar visible iff `time+period <= T`, `T=barTime+PeriodSeconds(setupTf)`, `RE:1340-1347`) | IDENTICAL | Both give "closed candles only"; at an M15 boundary both include the M15 bar that just closed and the M1 bar that just closed. |
| DT-04 | Slots loaded but unused by the strategies (W1, H1, M5) | `MD:155-161`, `RT:305,307` (`h1`, `n5` read; `TF_BIAS`/`TF_EXEC_MID` never consulted by `T1/T2/T3`) | not loaded | INTENTIONAL REPLAY DIFFERENCE | Production only uses them for `HistoryReady()`; replay does not model them (covered by `EV-06`). No decision reads them. |
| DT-05 | Tick-volume source for the Type-3 proxy | `MqlRates.tick_volume` from `CopyRates` (`MD:84`) | `CSV` column 6 (`HD:378-383`) or tester `CopyRates` (`HD:514-515`) | IDENTICAL | Same MqlRates field, same `ComputeVolumeStats` port (T3-04). Only the provenance of the number differs (exported data vs terminal cache), which is a data question, not a code-parity question. |
| DT-06 | Detector array depth (M15 600 / M1 900 capped vs whole CSV) | `MD:159-161`, `MD:221-232` | `RE:1346-1347` (all visible closed bars) | UNINTENTIONAL DRIFT | **Severity: Low.** All strategy windows are newest-relative (`T1-06`, `T1-22`, `T1-27`, T3-07), so the extra history cannot move them. It can matter only at the edges: (a) a pivot exists outside production's 900-bar M1 window but inside the CSV â†’ replay can find a sweep reference production cannot (`T1:236-242`); (b) `TickVolumeLookback` above ~895 cannot be satisfied in production (`T3:175`) but can in replay. |
| DT-07 | Point size / price precision used for level de-duplication and the EXPERIMENTAL tolerance | `RT:207-209,253-255` (`SymbolInfoDouble(SYMBOL_POINT)`, fallback tick size, then 0.00001) | `RE:357-364,375,418` (decimals parsed from the CSV text) | UNINTENTIONAL DRIFT | **Severity: Low.** If the exported CSV precision matches the broker's digits (the normal case) the values coincide. If not, `AddLiquidityIfNew`'s `point*0.5` de-duplication threshold and `InducementEqualityTolerancePoints*point` (`RT:209`, `RE:418`) shift, which can add/merge equal-high/low levels in the `EXPERIMENTAL` class only (opt-in, never sufficient evidence, `T2:59-63`). |
| DT-08 | "now" used for setup bookkeeping and the Type-2 recency horizon | `RT:353` `now=TimeCurrent()` (server clock) passed into `Evaluate` | `RE:1340-1341` `m_now = barTime+PeriodSeconds(setupTf)` (simulated) | IDENTICAL | Semantically equivalent (each side uses its own notion of the current instant); the values feeding `since`/`startTime` follow from `EV-01`. `startTime` is not read by any rule. |

---

## 3. Summary of the matrix

| Classification | Rows |
|---|---|
| IDENTICAL | 97 |
| INTENTIONAL REPLAY DIFFERENCE | 13 |
| UNINTENTIONAL DRIFT | 20 |
| NOT IMPLEMENTED | 1 |
| **Total** | **131** |

Distribution by group (drift rows only):

| Group | Rows | High | Medium | Low |
|---|---|---|---|---|
| T1 Type 1 | 35 | 0 | 0 | 1 |
| T2 Type 2 | 19 | 2 | 0 | 1 |
| T3 Type 3 | 19 | 1 | 0 | 1 |
| SH shared helpers/engines | 23 | 0 | 0 | 1 |
| EV evaluation cadence/driver | 10 | 5 | 1 | 1 |
| GS gates/records/campaign | 17 | 1 (+1 NOT IMPLEMENTED) | 1 | 0 |
| DT data/timeframes | 8 | 1 | 1 | 2 |

Non-parity rows: **21** = 20 UNINTENTIONAL DRIFT (High 10, Medium 3, Low 7) + 1 NOT IMPLEMENTED
(High). The High items are: `T2-12`, `T3-12`, `GS-16` (unreachable Type-2/Type-3 sequences), `T2-17`
(missing retest expiry), `EV-01` to `EV-05` (M15-only cadence, evaluation-denominated counters, single
M1-bar retest sampling, entry instant/price, structure-engine input shape), `DT-01` (derived vs real
H4) and `GS-01` (no session gate, NOT IMPLEMENTED).

The port is faithful where it is a literal copy: every Type-1 mechanical step, every shared helper,
every detector and manager call, the Type-2/Type-3 evidence classification, and the Type-3 volume
statistics match field for field. The divergences are concentrated in four places: (i) two missing
legal-path walks that make replay Type 2 and Type 3 unreachable, (ii) the evaluation cadence, which
changes the meaning of every evaluation-denominated counter and the granularity of every M1 test,
(iii) the structure-engine input shape (rolling window vs growing array) and the derived H4/D1 series,
and (iv) the absent production gate set (session, risk, broker, campaign lifecycle).

## 4. Decision

### 4.1 What must be fixed before replay output can be used as Phase 2 validation evidence

**Blocking — the replay cannot currently serve as validation evidence for any of the three sequences:**

1. **T2-12 / T3-12 / GS-16 (High).** Restore the Phase-1 legal-path walk in `RE` exactly as it exists
   in `T2:197-213` / `T3:268-280` (`HTF_CONTEXT_READY â†’ POI_IDENTIFIED â†’ WAITING_FOR_PRICE â†’
   LIQUIDITY_CONFIRMED`, each transition checked). Until then replay Type 2 and Type 3 are
   structurally dead: any "0 Type-2/Type-3 signals" figure is an artefact of a refused state
   transition, not a market observation, and `G1:374-384`'s reachability claim is false for `RE`.
2. **EV-01 / EV-02 / EV-03 / EV-04 (High).** Evaluate at M1-close cadence with the same
   `newM15 || newM1` condition, and re-express `SetupMaxAgeBars`/`MaxBarsForRetest` in the unit
   production actually uses (evaluations) rather than in replay's M15 ticks. Without this, every
   timing figure, every expiry decision and every entry price is shifted by up to 15 minutes, and
   about 14 of every 15 M1 retest bars are never inspected.
3. **EV-05 (High) + DT-01 / DT-02 (High/Medium).** Feed the structure engines the same way production
   does (or fix the append-only contract on both sides — do not leave one side growing and the other
   pinned), and use real H4/D1 series (or state explicitly that the derived series is the reference
   for both). `externalBias` gates all Type-1 entries; D1 levels feed the liquidity map used by all
   three types.
4. **T2-17 (High).** Add the retest counter and `MaxBarsForRetest` expiry to `RE`'s Type-2 branch
   (`T2:270-278`). Latent today only because of T2-12 — it must be fixed in the same change so the
   two defects cannot mask each other.
5. **GS-01 (High, NOT IMPLEMENTED).** Session gating. Scheduled as Phase 2C; until it lands, replay
   approvals are a superset of production approvals in time and carry `session=OFF`, so they cannot
   be compared one-to-one with live signals.

**Required before the *numbers* may be quoted, even after the above:**

6. **GS-13 (High impact, analysis-only justification).** Model campaign closure, or at minimum
   document per-symbol output as "first campaign only": `campaignId` is never released and expired
   machines are never reset in `RE`, so each symbol can contribute at most one approval and each
   strategy at most one setup chain per run. Any rate, hit-rate or opportunity count taken from the
   current replay is meaningless for that reason alone.
7. **EV-06 / EV-07 / GS-15 (Medium).** Align the warm-up gate and stop emitting rejections
   (`HISTORY_NOT_READY`, `VOLUME_CONFIGURATION_INVALID`) that production never writes. These are
   evidence-integrity issues, not mechanical ones.
8. **T1-24 / T2-10 / T3-09 / SH-22 / DT-06 / DT-07 (Low).** One-line fixes; they affect notes,
   warnings and counters that no decision reads, but they should be closed so the next audit is
   shorter.

**Acceptable analysis-only omissions (must be disclosed, not fixed):** `GS-04`–`GS-12`, `GS-17`,
`DT-04` — campaign risk gates, recovery gate, portfolio/daily-loss gates, risk plan, order validator,
execution/campaign registration, scale-in marker, `session` field, unused slots. Replay demonstrably
cannot reach them without a broker, an account and a risk book; they must be restated as a known
superset relation (`replay_approved âŠ‡ production_approved`, `replay_session = OFF`) in any Phase 2
write-up that uses replay numbers.

**No mechanical rule is to be relaxed, and no threshold/parameter change is proposed anywhere in this
document.** Every blocking item above is a porting or architecture correction that makes the port
execute the *existing* production rules; none of them loosens a gate, widens a window or adds
evidence.

### 4.2 Assessment of the planned remediation (eliminate the port)

The lead's plan is (i) add an injectable closed-bar data-provider seam to
`MQL5/Include/SMC/Market/MarketData.mqh` so the **real** `CType1Conservative`/`CType2Scaling`/
`CType3LiquidityHunt` classes are evaluated by the replay engine, and (ii) evaluate on M1 close
cadence like production.

**Would that be parity by construction for the strategy logic?** Yes for the three strategy classes
themselves, and it is the correct fix: it removes the entire class of defects found in §2.1–2.3 and
§2.4, including every copy error this audit found (`T2-12`, `T2-17`, `T3-12`, `T1-24`, `T2-10`,
`T3-09`). One implementation of a rule cannot drift from itself. Two conditions determine whether the
claim actually holds, and both must be part of the design rather than left to convention:

* **The seam must present bars with production's semantics, not `CHistoricalData`'s.** `CSymbolContext`
  reads through `data.ClosedBars(tf)` (`CTX:80`, `MD:221-232`); the provider has to satisfy that
  interface for at least M15 and M1, exclude the forming bar (`MD:69-77`), and bound the counts exactly
  as `m_wantBars` does (M1 900, M15 600, H1 400, H4 400, D1 250, M5 600, W1 120) if the goal is
  literal parity with live. Choosing growing arrays instead fixes `EV-05` but then the replay is
  *more correct* than live — which is acceptable only if the live path is fixed too, and must be
  documented as a deliberate difference in the other direction. The seam as drafted in the working
  tree takes the **rolling-cap** route (`take = min(VisibleCount, m_wantBars[slot])` in
  `CSymbolMultiTimeframe::ClosedBars`), so the strategy classes would see live's array geometry and
  the replay would inherit the `EV-05` freeze as well. That is parity, not a fix: if the freeze is to
  be removed it has to be removed on both sides, and leaving one side growing while the other is
  pinned is the one outcome that is neither parity nor correct.
* **M1-close cadence is necessary but not sufficient.** Production's `newM15 || newM1` condition
  (`RT:346-351`) must be reproduced with a simulated clock (so `ClosedCount`/`TimeCurrent()` semantics
  hold), the per-tick vs per-closed-bar update frequencies must be decided explicitly (they now differ
  for `m15Blocks`/`liquidity`/structure, `SH-11`, `SH-22`, `EV-05`), and the M1 series must be complete
  for every M15 window (otherwise `EV-03` reappears in a different form).

### 4.3 What would still differ after that change

Stated honestly, so the resulting document does not overclaim:

1. **Risk and portfolio gates** (`GS-04`, `GS-06`, `GS-07`, `GS-08`): campaign budgets, `IsScalingBlocked`,
   max concurrent campaigns, daily-loss limit, risk sizing. Without them the replayed engine approves
   signals production would reject. Parity holds for *strategy logic*, not for *approval*.
2. **Broker-side validation and state** (`GS-05`, `GS-09`): symbol specs, stops level, freeze level,
   spread at execution, margin, trade mode, symbol trade allowed, recovery/reconciliation. Replay has
   no `SymbolInfo*`, no `AccountInfo*` and no positions; these gates cannot be reproduced from CSV
   bars alone.
3. **Execution** (`GS-10`–`GS-12`): slippage, requotes, partial fills, actual filled volume, magic
   numbers, order comments, trade transactions, position management, trailing. Entry price in replay
   remains the *signal* reference price, not a fill.
4. **Campaign lifecycle** (`GS-13`): creation only after a broker fill, closure on position close,
   `ReleaseCampaignBinding` (`RT:792-818`) resetting all three strategy machines and the setup state.
   Unless the replay also models a synthetic campaign lifetime (open â†’ close â†’ release), it will keep
   approving at most one campaign per symbol and never reset an `EXPIRED` machine, so its signal
   stream remains a truncated subset of the live one. This is the biggest remaining semantic gap and
   it is *not* solved by the seam.
5. **Session gating** (`GS-01`, `GS-17`): until Phase 2C wires `CSessionManager` (`SESS:83-207`,
   UTC-clock based) into the replay driver, approvals are unrestricted in time and `session=OFF`.
6. **Time source** (`DT-08`): production uses `TimeCurrent()`/`TimeGMT()` (server clock, incl. the
   server's timezone and DST); replay uses a simulated close time derived from CSV timestamps. Any
   rule that keys off wall-clock time (sessions, day rollover, `PreviousDayExtremes` on real D1)
   inherits that difference, and the derived D1/H4 grids (`DT-01`, `DT-02`) remain a transformation,
   not broker data, unless the seam also supplies real H4/D1 series.
7. **Rejection evidence** (`GS-15`, `EV-07`): the replayed run will still not emit the gate rejections
   it does not implement, and will emit rejection rows for gates it enforces that production would
   never reach (or vice versa). Rejection totals will therefore not be comparable across the two
   environments even when strategy decisions are.
8. **Presence of evidence vs count of opportunities** (`GS-13`): one approval per symbol per run is a
   hard structural limit of a lifecycle-free replay. Any Phase 2 statistic must be phrased as
   "signals that the strategy logic would have produced", never as "trades" or "opportunities".

**Bottom line.** With the seam plus M1-cadence evaluation, the *mechanical strategy parity* question
becomes answerable and the port-drift class of defect disappears by construction. The *approval
parity* question still does not, because risk, broker, execution, campaign lifecycle and session gates
remain outside the replay by design. Phase 2 evidence should therefore be split explicitly into
(a) strategy-logic parity — provable after remediation, and (b) end-to-end approval parity — not
provable from bar replay alone at any point in this plan.

---

## 5. POST-AUDIT ADDENDUM — remediation as implemented (Phase 2, after this audit)

The audit above was written against the **Phase 1C port**. Remediation was then
implemented exactly along the lines assessed in §4.2, and the two High-severity
port paths it predicted were confirmed dead in practice (they were replaced, not
patched).

### 5.1 What was implemented

| Audit item | Remediation | Result |
|---|---|---|
| Port duplication (all `T1/T2/T3/SH` rows) | New `Replay/ReplayEngineProduction.mqh` evaluates the **real** `CType1Conservative`, `CType2Scaling`, `CType3LiquidityHunt` classes | strategy logic parity **by construction** |
| No way to feed CSV bars to production classes | `IMarketDataProvider` seam added to `Market/MarketData.mqh`; `Replay/ReplayMarketData.mqh` implements it with the closed-bar watermark and the live history-depth caps | production classes read the CSV universe unmodified |
| `EV-01…EV-04` cadence | engine evaluates on every closed **M1** bar with a full analysis refresh per closed **M15** bar (live `newM15 \|\| newM1` condition) | evaluation-denominated counters now mean the same thing |
| `EV-05` structure input shape | bars are delivered through the same `CSymbolMultiTimeframe::ClosedBars` API and caps as live | same input shape |
| `DT-01` derived H4/D1 | real broker H4/D1 CSVs are loaded; DERIVED is a labelled fallback only | reported per timeframe in `summary.txt` |
| `T2-12 / T3-12 / GS-16` dead legal path | production classes walk the legal path themselves | defect class removed |
| `GS-01` session gate | `Replay/ReplaySessionGate.mqh` (DST-aware London/NY, broker-clock conversion, weekend refusal) applied to entries | entries gated; 100 assertions (`RPS-*`) |
| `GS-13` one campaign per symbol | unchanged by design; documented as a limitation | reported, not worked around |
| transition recording | `IStateTransitionObserver` hook in `Core/StateMachine.mqh` (unset in live) | every production transition is recorded |
| liquidity pipeline duplication | extracted to `Expert/AnalysisPipeline.mqh`, used by **both** `Runtime` and replay | one source of truth |

M1-OB mitigation ordering, the campaign-identity gate, the duplicate-signal gate
and the rejection codes keep their live ordering.

### 5.2 What still differs after remediation (unchanged from §4.3)

Risk engine / portfolio caps / daily-loss limit, broker validator, margin and
execution, campaign lifecycle (no close â‡’ at most one campaign per symbol), the
session gate's weekend rule (replay-only, can only close), the evaluation-cadence
optimisation for provably-pure repeated scans (equivalence-tested), and derived
H1/M5/W1 (unused by any decision). **Approval parity remains out of scope**: bar
replay cannot prove what a broker would have filled.

### 5.3 Empirical confirmation from the Phase 2 runs
The production-path engine recorded 17 real transitions on the first day of the
window — a complete Type-1 chain (IDLE → HTF_CONTEXT_READY → POI_IDENTIFIED →
WAITING_FOR_PRICE â†’ LIQUIDITY_CONFIRMED â†’ ENTRY_CONFIRMATION â†’
WAITING_FOR_RETEST → RISK_VALIDATION) plus one Type-2 arm/expire — which the
audited port could not produce (`T2-12/T3-12`). Evidence:
`build/phase2/state_transitions.tsv`, `Documentation/PHASE2_SIGNAL_ANALYSIS.md`.

The audit's warning about opportunity counts was also confirmed: the run stops
producing setups after the first terminal state (production has no re-arm), which
is now recorded as defect **D1** in `PHASE2_SIGNAL_ANALYSIS.md` §5.
