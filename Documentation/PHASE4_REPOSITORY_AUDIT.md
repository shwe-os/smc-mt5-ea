# PHASE 4A — REPOSITORY & EVIDENCE AUDIT

**Status:** documentation only. No source file was modified by this audit.
**Auditor role:** read-only source audit; no MT5 terminal / MetaEditor was launched,
no process was started or killed, no commit was made.

---

## 0. Snapshot, method and limits

### 0.1 Audited snapshot

| Item | Value |
|---|---|
| Branch | `phase4-quant-validation` |
| Commit (source of truth for every line number below) | `8fe808c` — "Phase 2 + Phase 3: real-data validation, production-path replay, defect fixes" |
| Files in `MQL5/**` at that commit | 58 `.mqh` + 6 expert `.mq5` + 2 script `.mq5` = 32,506 lines |
| `Documentation/**` at that commit | 23 files |

**All `file:line` citations in this document refer to commit `8fe808c`.** Where the
working tree differs from that commit it is stated explicitly (§0.2) and never used
as the basis of an audit finding.

### 0.2 The working tree was being modified *during* this audit — read this first

`git status` at audit time:

```
 M MQL5/Experts/SMC/Phase2/SMC_Phase2_ReplayEA.mq5        (+10 lines)
 M MQL5/Include/SMC/Replay/ReplayConfig.mqh                (+9 lines)
 M MQL5/Include/SMC/Replay/ReplayEngineProduction.mqh      (+202 lines)
 M MQL5/Include/SMC/Replay/SignalExporterProduction.mqh    (+39 lines)
?? tools/win/phase4_baseline_reproduce.ps1                (new, untracked)
```

`ReplayEngineProduction.mqh` grew from 1,306 lines (commit) to 1,508 lines
(work tree) while this audit was running. The uncommitted work is a
"PHASE 4 research layer": `simulateCampaignLifecycle`, theoretical
stop/target resolution (`STOP`/`TARGET`/`STOP_GAP`/`AMBIGUOUS`/`EXPIRED`),
campaign release back to the symbol, a `type2Diagnostics` evidence channel, and
new research flags in `SReplayConfig`.

**Consequence for this phase:** there are currently **two different replay
engines** in the tree (committed and working-tree) and **two different answers to
D5** (see `PHASE4_OPEN_ITEMS.md`). No result in this audit depends on the
uncommitted code; every finding was re-derived against `git show 8fe808c:<path>`.

`tools/win/phase4_baseline_reproduce.ps1` (untracked, 61 lines) is the harness the
lead is using for the Phase 4 baseline: it syncs, compiles 4 programs
(`:35-42`), runs the unit suite (`:47-50`) and runs the Phase 3 replay
configuration (`:53-57`). Its artefacts (`build/phase4/baseline/compile_results.txt`,
`unit_test_report.txt`) already exist and are used below as evidence.

### 0.3 What this audit did and did not do

**Did:** read all MQL5 parameter/gate/strategy/risk/execution/replay sources at
`8fe808c`; cross-checked every Phase 1/2/3 documentation claim that this task
asked about; read the Phase 3 evidence artefacts and the Phase 4 baseline
artefacts; counted call sites and dead code with `grep`.

**Did not:** run the terminal, the strategy tester or MetaEditor. All execution
numbers below are quoted from artefacts already in `build/**`, and each is
labelled with the artefact it comes from. Anything that could not be settled from
code or an existing artefact is marked **UNVERIFIED**.

---

## 1. Repository inventory

### 1.1 `MQL5/Include/SMC/**` (58 modules, the library)

| Area | Modules (lines) |
|---|---|
| `Core/` | `Config.mqh` (332), `Types.mqh` (505), `Constants.mqh` (105), `StateMachine.mqh` (223), `EnumText.mqh` (232), `Ids.mqh` (159), `Logger.mqh` (231), `TestFramework.mqh` (167) |
| `Strategies/` | `Type1Conservative.mqh` (475), `Type2Scaling.mqh` (335), `Type3LiquidityHunt.mqh` (396), `StrategyHelpers.mqh` (270), `SymbolContext.mqh` (208), `IEntryStrategy.mqh` (101) |
| `Expert/` | `Runtime.mqh` (1,201), `AnalysisPipeline.mqh` (152) |
| `Replay/` | `ReplayEngine.mqh` (1,859 — legacy), `ReplayEngineProduction.mqh` (1,306 — authoritative), `ReplayConfig.mqh` (428), `HistoricalData.mqh` (722), `ReplayMarketData.mqh` (451), `ReplaySessionGate.mqh` (344), `SignalExporter.mqh` (295), `SignalExporterProduction.mqh` (301) |
| `Risk/` | `CampaignRisk.mqh` (423), `PortfolioRisk.mqh` (143), `RiskManager.mqh` (222), `PositionSizer.mqh` (174) |
| `Execution/` | `RecoveryManager.mqh` (912), `PositionManager.mqh` (633), `TradeExecutor.mqh` (630), `OrderValidator.mqh` (549), `TradeTransactionHandler.mqh` (464) |
| `Structure/` | `StructureEngine.mqh` (363), `SwingDetector.mqh` (195), `BOSDetector.mqh` (145), `InducementDetector.mqh` (125), `CHoCHDetector.mqh` (93), `InternalStructure.mqh` (63), `ExternalStructure.mqh` (62) |
| `Zones/` | `OrderBlockManager.mqh` (438), `OrderBlockDetector.mqh` (272), `POIManager.mqh` (294), `FVGDetector.mqh` (238) |
| `Liquidity/` | `LiquidityEngine.mqh` (406), `LiquiditySweepDetector.mqh` (172), `SessionLiquidity.mqh` (64), `DailyLiquidity.mqh` (59) |
| `Market/` | `MarketData.mqh` (334), `SessionManager.mqh` (257), `SymbolRegistry.mqh` (202) |
| `Analytics/` | `TradeJournal.mqh` (342), `SignalLogger.mqh` (262), `PerformanceMetrics.mqh` (175) |
| `UI/` | `Dashboard.mqh` (216), `ChartStyles.mqh` (821), `ChartObjects.mqh` (820) |
| `Phase2/` | `DataExport.mqh` (489) |

### 1.2 `MQL5/Experts/**` (6 programs)

| Program | Lines | Role |
|---|---|---|
| `SMC_MultiSymbol_EA.mq5` | 262 | **the live EA** (single production entry point) |
| `Tests/SMC_UnitTestRunner.mq5` | 100 | unit/acceptance harness (runs every suite in `OnInit`, returns `INIT_FAILED` — `:96`) |
| `Replay/SMC_ReplayRunner.mq5` | 473 | interactive/tester replay driver — **can run either replay engine** |
| `Phase2/SMC_Phase2_ReplayEA.mq5` | 202 | the **Phase 2/3 production-path replay driver** (produced all Phase 2/3 evidence) |
| `Phase2/SMC_Phase2_ExportEA.mq5` | 39 | Phase 2A data export driver |
| `Phase2/SMC_Phase2_ChartProbe.mq5` | 46 | Phase 2A chart probe |

`MQL5/Scripts/SMC_Phase2/SMC_ExportHistory.mq5` (474) and
`MQL5/Scripts/SMC_Phase2/SMC_Phase2_Probe.mq5` (18) are data-acquisition scripts.

### 1.3 `MQL5/Tests/**` (16 unit files + integration README)

`Test_Structure` (379) · `Test_Liquidity` (334) · `Test_Zones` (597) ·
`Test_Execution` (590) · `Test_Analytics` (504) · `Test_Risk` (615) ·
`Test_Sessions` (623) · `Test_Strategies` (615) · `Test_StrategyGaps` (1,277) ·
`Test_RiskExit` (1,077) · `Test_Runtime` (925) · `Test_Visual` (574) ·
`Test_Replay` (746, **legacy engine**) · `Test_ReplaySession` (633) ·
`Test_ReplayProduction` (299, **production engine**) · `Test_Phase3Fixes` (235).
All are wired into the runner at `MQL5/Experts/SMC/Tests/SMC_UnitTestRunner.mq5:25-40`.

### 1.4 `MQL5/Presets/**` (5 presets) and `tools/**`

Presets: `SMC_AnalysisOnly.set`, `SMC_Demo_AllTypes.set`, `SMC_Live_Armed.set`,
`SMC_Replay.set`, `SMC_Type1_Conservative.set` (templates; see §6.3 for a stale
key they all share).

`tools/**` (excluding the vendored numpy tree `tools/phase2/pylibs/**`, which is
third-party and not project code): `mql_env.sh`, `mql_compile.sh`, `mql_sync.sh`,
`mql_run_tester.sh`, `mql_run_script.sh`, `check_module.sh`, `verify_all.sh`,
`phase2/{export_mt5_data.py, validate_data.py, outcome_study.py,
make_summaries.py, compare_runs.py, test_outcome_study.py}`,
`win/{run_mt5_tester.ps1, run_mt5_script.ps1, run_mt5_chart_ea.ps1, sync_mql5.ps1,
phase4_baseline_reproduce.ps1}`.

### 1.5 Evidence directories (git-ignored)

`build/phase1/**` (2 unit-test reports), `build/phase2/**` (signals,
rejections, counters, summaries, determinism), `build/phase3/**` (the same set for
the re-validation + `determinism_run/` + `raw_validation/`),
`build/phase4/baseline/**` (Phase 4 baseline: `compile_results.txt`,
`unit_test_report.txt`, plus this audit's `traceability.tsv`), `build/replay/**`
(**Phase 1C legacy-engine** artefacts), `build/tester/**`, `build/run/**`.

---

## 2. The two replay engines

### 2.1 Which engine each program uses

| Driver | Engine | Evidence |
|---|---|---|
| `SMC_Phase2_ReplayEA.mq5` (produced **all Phase 2 + Phase 3 evidence**) | **`CReplayProductionEngine`** | declaration `MQL5/Experts/SMC/Phase2/SMC_Phase2_ReplayEA.mq5:148`; report text `:124`; artefact header `build/phase3/run_report.txt:2` (`engine=PRODUCTION (real Type1/Type2 strategy classes, not the Phase 1C port)`) |
| `SMC_ReplayRunner.mq5` | **both**, selected by input `InpEngineVersion` | input `MQL5/Experts/SMC/Replay/SMC_ReplayRunner.mq5:69` (default `"PRODUCTION"`); branch `:354-356`; production instance `:358`; legacy instance `:403` |
| `SMC_UnitTestRunner.mq5` | tests **both** | `CReplayEngine` in `Test_Replay.mqh:253,298,362,389,439,502,515,541,683,733`; `CReplayProductionEngine` in `Test_ReplayProduction.mqh:198,231` |

**Answer to "is the legacy engine still reachable?" — yes.**
`InpEngineVersion="LEGACY"` in `SMC_ReplayRunner.mq5` (parsed at `:352-354`)
selects `CReplayEngine` (`:403`). It is therefore neither dead nor unreachable,
but it is **not** the engine behind any Phase 2/3 evidence.

### 2.2 Both engines are compiled and executed

`build/phase4/baseline/compile_results.txt:1-5` (Phase 4 baseline harness,
`tools/win/phase4_baseline_reproduce.ps1:35-44`):

```
SMC_MultiSymbol_EA.mq5 : Result: 0 errors, 0 warnings
SMC_UnitTestRunner.mq5 : Result: 0 errors, 0 warnings
SMC_ReplayRunner.mq5 : Result: 0 errors, 0 warnings      <- contains BOTH engines
SMC_Phase2_ReplayEA.mq5 : Result: 0 errors, 0 warnings
compile_errors_total=0
```

Execution: `build/phase4/baseline/unit_test_report.txt` ends with
`# TOTAL=2204 PASSED=2204 FAILED=0` / `# RESULT: ALL TESTS PASSED`, and its suite
list contains both `[SUITE] REPLAY / RP-001 … RP-010` (legacy) and
`[SUITE] REPLAY2 / RP2-001 … RP2-006` (production).

### 2.3 What the legacy engine actually is — and why it is a *divergent duplicate*

`ReplayEngine.mqh` is 1,859 lines. Its own header states it plainly
(`MQL5/Include/SMC/Replay/ReplayEngine.mqh:32-44`):

> "The three entry sequences are executed by a REPLAY-SIDE PORT of
> Type1Conservative / Type2Scaling / Type3LiquidityHunt in this file. They are
> ports, not the strategy classes … this file … must be re-checked whenever those
> files change."

That re-check **has not happened since Phase 3.** Verified by grep over the whole
legacy file:

| Phase 3 production change | Present in `ReplayEngine.mqh`? |
|---|---|
| D1 shared re-arm rule `CStrategyHelpers::ReArmTerminalStrategies` | **absent** (no `ReArm` token anywhere in the file) |
| D2 `StopOnLossSide` / `TargetOnProfitSide` guards | **absent** |
| D2 `REJ_TARGET_REFERENCE_INVALID` | **absent** |
| D3 bounded waits (some present: `SetupMaxAgeBars` at `:627,651,663,702`) | partial |

The port also hard-codes the scan windows it was written against
(`ReplayEngine.mqh:68-71`), duplicating the strategy constructors
(`Type1Conservative.mqh:132`). It carries its own copy of the campaign lifecycle
(`ReplayEngine.mqh:1279-1300`) with the same one-campaign cap as production replay.

**Honest status:** the legacy engine is a *live, compiled, unit-tested, reachable,
semantically stale* duplicate. It should either be frozen explicitly as
"Phase 1C reference only — not decision-grade" or retired; as of `8fe808c` the
documentation does not say either.

### 2.4 Legacy-engine evidence is Phase 1C evidence, not Phase 2/3

`build/replay/run1/smc_replay_report.txt:5` says
`engine=SMC_ReplayEngine phase=1C version=1.0.0` and the run is a synthetic
EURUSD 2024.01.02–01.10 fixture window (240 bars). It must never be cited as
Phase 2/3 evidence.

---

## 3. Duplicate / competing implementations

| # | Component | Locations | Authoritative | Other copy status |
|---|---|---|---|---|
| DUP-1 | Replay strategy sequences | `Replay/ReplayEngine.mqh` (in-file port) vs `Strategies/Type{1,2,3}*.mqh` used by `ReplayEngineProduction.mqh` | the strategy classes + `CReplayProductionEngine` | legacy port **reachable** (`SMC_ReplayRunner.mq5:403`), **stale** (§2.3) |
| DUP-2 | Replay result/TSV exporters | `Replay/SignalExporter.mqh` (295) vs `Replay/SignalExporterProduction.mqh` (301) | whichever engine ran; contract differs (Phase 1 columns vs Phase 2 evidence columns) | both compiled; `SignalExporter.mqh` only used by the legacy path (`SMC_ReplayRunner.mq5:413`) |
| DUP-3 | Replay "analysis inputs" | `Expert/AnalysisPipeline.mqh` (shared) vs the legacy engine's inline copy (`ReplayEngine.mqh:418,469-476,1146-1160`) | `CAnalysisPipeline` — live `Runtime.mqh:188` and production replay `ReplayEngineProduction.mqh:332` | inline copy is legacy-only |
| DUP-4 | Daily-loss gate | `Risk/PortfolioRisk.mqh:70-87` vs `Analytics/PerformanceMetrics.mqh:166-171` | `CPortfolioRisk` (only it is consulted: `Runtime.mqh:461`, `:126` inside `CanStartCampaign`) | `CPerformanceMetrics::DailyLossLimitBreached` has **no production caller** (only `Test_Analytics.mqh`, `Test_RiskExit.mqh`); documented as P1-24 |
| DUP-5 | Config surface | `Core/Config.mqh` (`CSMCConfig`, the live EA config) vs `Replay/ReplayConfig.mqh` (`SReplayConfig`, replay research config) | both, by design | they must be kept in sync by hand: `ReplayEngineProduction.mqh:1039-1059` copies 16 fields one by one; no compile-time link |
| DUP-6 | Session gating | `Market/SessionManager.mqh` (live) vs `Replay/ReplaySessionGate.mqh` (replay, DST-aware, wraps `CSessionManager` at `:302-303`) | live for trades; replay gate for replay | replay gate is a *different* implementation of the same windows; `ReplaySessionGate.mqh:303` explicitly sets an unused config field |
| DUP-7 | Day-extreme / liquidity feeds | `Liquidity/DailyLiquidity.mqh` + `Liquidity/SessionLiquidity.mqh` | both registered into the same liquidity map via `AnalysisPipeline` | **not** a duplicate: different categories, deliberately separate |
| DUP-8 | Structure engines | `Structure/InternalStructure.mqh` + `ExternalStructure.mqh` (each own `CStructureEngine`) | legitimate two scopes | not a duplicate |
| DUP-9 | Campaign state writes | `Core/StateMachine.mqh:159-220` (`CCampaignStateMachine`) vs direct field writes in `CampaignRisk.mqh:327,342,365` | state machine is the validated path (`CampaignRisk.mqh:302-319`); `OnPositionClosed`/`BlockScaling`/`TryReleaseScaling` still assign `state` directly (`:327,:342,:365`) | partial bypass remains (Phase 1 D-4 was only partially closed) |
| DUP-10 | Order-block mitigation persistence seam | `Runtime.mqh:62-83` adaptor over `RecoveryManager` | single implementation | not a duplicate |

---

## 4. TODO / FIXME / inert-flag scan

### 4.1 Literal markers

A full scan of `MQL5/**` and `tools/**` for `TODO`, `FIXME`, `XXX`,
`not implemented`, `placeholder`, `stub` returns **no actionable production
markers**. Every hit is one of:

* a test asserting documented no-op behaviour (`Test_Replay.mqh:17,556` RP-007;
  `Test_Analytics.mqh:510-511`; `Test_Visual.mqh:446`; `Test_Phase3Fixes.mqh:106`;
  `Test_Liquidity.mqh:285`);
* a comment explaining an intentional no-op (`UI/Dashboard.mqh:20`,
  `UI/ChartObjects.mqh:44`, `Structure/StructureEngine.mqh:362`,
  `PositionManager.mqh:74,399`);
* the word "unused"/"no-op" inside a comment
  (`ReplayEngineProduction.mqh:328,426`; `ReplaySessionGate.mqh:303`).

`tools/**` (PowerShell + shell): zero matches.

**Conclusion:** the codebase does not use TODO markers. Inert behaviour exists,
but it is *documented as intentional* rather than flagged — which is exactly why
§6 (parameter audit) had to be done by reading code rather than grepping
markers.

### 4.2 No-op statements / dead expressions found by inspection

| # | Location | Text | Runtime-reachable | Impact |
|---|---|---|---|---|
| N-1 | `Replay/ReplayEngineProduction.mqh:328` | `for(int i=0; i<m_cfg.setupTf; i++) { }   // no-op, keeps the compiler quiet about unused fields` | yes, every M15 close | none on results; a loop over an enum value is meaningless and the comment is wrong (the compiler is silenced by nothing else) |
| N-2 | `Risk/RiskManager.mqh:96` | `if(!m_cfg.ValidateVolumeConfig() && false) { /* volume gate is Type3-only */ }` | yes, every plan | dead condition (`&& false`); the Type-3 volume gate is *not* enforced here, by design; the construct is unconditionally-false code |
| N-3 | `Replay/ReplayEngineProduction.mqh:426-437` | pure-skip optimisation, justified by "equivalence is regression-tested (RP2-CADENCE)" | yes (default `fullCadence=false`) | **the cited test does not exist** — `RP2-CADENCE` appears exactly once in the whole repository, in that comment. The optimisation is asserted, not regression-tested. See open item N1. |
| N-4 | `Replay/ReplaySessionGate.mqh:303` | `m_smcCfg.BrokerServerGmtOffsetHours = 0;   // unused: hours are city-local` | yes when the replay gate is initialised | intentional; documented |
| N-5 | `Expert/Runtime.mqh:262-265` + `:313-316` | M1 mitigation deferred after strategies — comment says "consume the M1 bar … AFTER evaluation" | yes | intentional and load-bearing (P1-07 fix) |

---

## 5. Parameter audit (read from code, not documentation)

Legend: **spec** = the mechanical spec fixes it (belongs in `Constants.mqh`);
**eng** = engineering default chosen because the spec is silent.

### 5.1 Per-parameter table

| Parameter | Default | Default source | Production call sites | Unit / TF basis | Affects | No-op? | Broker-dependent | Class |
|---|---|---|---|---|---|---|---|---|
| `ObExpiryBars` | `200` | `Core/Config.mqh:156` | `AnalysisPipeline.mqh:74-82` (prune horizon); `Type1Conservative.mqh:58-62` (M15 OB search window); `Type2Scaling.mqh:162-163` (sweep lookback) | bars on the **M15 setup** TF (`PeriodSeconds(TF_SETUP)`), i.e. 200 × 15 min = 50 h | detection (which OBs/sweeps are visible) + store hygiene; **not** risk/execution | no | no | eng (memory/staleness bound) |
| `SetupMaxAgeBars` | `50` | `Core/Config.mqh:156` | `Type1Conservative.mqh:224,244,259,269,305,330`; `Type2Scaling.mqh:175,231`; `Type3LiquidityHunt.mqh:332` | setup bars (M15) | detection (setup expiry) | no — **but zero-semantics are inconsistent** (see §5.2) | no | eng |
| `MaxBarsForRetest` | `10` | `Core/Config.mqh:157` | `Type1Conservative.mqh:377`; `Type2Scaling.mqh:293-294` | M1 bars counted as evaluations (`barsSince`), compared against a bar count | detection (retest window) | no — **zero-semantics differ between Type 1 and Type 2** (§5.2) | no | eng |
| `FvgMaxAgeBars` | `200` | `Core/Config.mqh:156` | **none.** Assigned only: `Config.mqh:156`, `SMC_MultiSymbol_EA.mq5:153`, `ReplayConfig.mqh:287`, `ReplayEngineProduction.mqh:1050`, `ReplayEngine.mqh:1711`. It is validated as `>=0` at `ReplayConfig.mqh:359` and described at `ReplayConfig.mqh:223,287` | n/a | nothing | **YES — NO-OP** (verified) | n/a | eng default, dead |
| `StopLossBufferPoints` | `10.0` | `Core/Config.mqh:159` | `Risk/RiskManager.mqh:60` only (`BufferPriceFor` → `ApplyStopBuffer` at `:114-115`) → reachable only through `BuildPlan` (`:87-210`) ← `Runtime.mqh:475`. **Not used in replay at all** (no risk module in the replay include closure) | broker points (`SymbolInfoDouble(SYMBOL_POINT)`, `:58`) | execution (stop price), risk (distance → size) | no | **yes** (point size) | eng (spec silent) |
| `SpreadBufferPoints` | `2.0` | `Core/Config.mqh:159` | `Risk/RiskManager.mqh:60` (same sum as above) | broker points | as above | no | **yes** | eng (spec silent) |
| `RewardRisk` | `2.0` | `Core/Config.mqh:160` | `Risk/RiskManager.mqh:73-75` (`TP_REWARD_RISK`), reached via `BuildPlan` ← `Runtime.mqh:475`; validated `Config.mqh:245-246`. **Not used in replay** | R multiple of the stop distance | execution (TP price); risk indirectly | no | no | eng (spec says configurable) |
| `MaxConcurrentCampaigns` | `8` (`SMC_MAX_CAMPAIGNS_DEFAULT`) | `Core/Config.mqh:145` | `PortfolioRisk.mqh:119-125` (`CanStartCampaign`) ← `Runtime.mqh:445`; also passed to `CampaignRisk.Init` (`Runtime.mqh:993`) and re-checked at `CampaignRisk.mqh:191-196` | campaign count | risk gate (new campaign) | no | no | eng |
| `MaxPortfolioRiskPercent` | `3.0` | `Core/Config.mqh:144` | `PortfolioRisk.mqh:99-107` (`AllowAdditionalRisk`) ← `RiskManager.mqh:178` and `PortfolioRisk.mqh:127`; validated `Config.mqh:204-209` | % of live equity | risk gate | **partly no-op at pre-flight** — `Runtime.mqh:445` passes `plannedRisk=0.0`, so the exposure comparison is degenerate there; the real check is `RiskManager.mqh:178` | no | eng |
| `DailyLossLimitPercent` | `3.0` | `Core/Config.mqh:145` | `PortfolioRisk.mqh:74-86` ← `Runtime.mqh:461` (every entry) and `PortfolioRisk.mqh:126` (pre-flight) | % of the broker-day start equity | risk gate (entries only) | no (live path). **Not modelled in replay** — the replay approval gate (`ReplayEngineProduction.mqh:634-688`) has session/duplicate/campaign only | no (uses `TimeCurrent`/`AccountInfoDouble`) | eng |
| `InducementEqualityTolerancePoints` | `2.0` | `Core/Config.mqh:157` | `AnalysisPipeline.mqh:107-126` — **gated by `AllowExperimentalEqualityLiquidity`** (default `false`, `Config.mqh:158`), so with defaults the tolerance is multiplied into `tol` only when that flag is on | broker points (`point` passed by caller: `Runtime.mqh:185-188`, replay `ReplayEngineProduction.mqh:327-332`) | detection (EXPERIMENTAL liquidity levels only) | **effectively inert by default** (flag off) but not a code no-op | yes (point size) | eng, EXPERIMENTAL |

### 5.2 Two parameter-semantics inconsistencies (verified in code)

`SetupMaxAgeBars == 0` and `MaxBarsForRetest == 0` are documented in some places as
"disabled" and implemented in others as "expire immediately":

| Site | Guard | Meaning of `0` |
|---|---|---|
| `Type1Conservative.mqh:224` | `ctx.setups[SI].barsSince>m_cfg.SetupMaxAgeBars` (no `>0` guard) | expire on the first bar |
| `Type1Conservative.mqh:244` | `m_cfg.SetupMaxAgeBars>0 && …` | disabled |
| `Type1Conservative.mqh:269` | no `>0` guard | expire on the first bar |
| `Type1Conservative.mqh:305` | no `>0` guard | expire on the first bar |
| `Type1Conservative.mqh:330` | `>0` guard | disabled |
| `Type2Scaling.mqh:175,231` | `>0` guard | disabled |
| `Type3LiquidityHunt.mqh:332` | `>0` guard | disabled |
| `Type1Conservative.mqh:377` | `barsSince>m_cfg.MaxBarsForRetest` (no guard) | expire at first retest bar |
| `Type2Scaling.mqh:293` | `m_cfg.MaxBarsForRetest>0 && …` | disabled |

Default values are non-zero, so this is **latent**, not active — but it is a real
contract inconsistency for an operator who sets `0`.

### 5.3 Parameters that are assigned but never read (inert)

| Parameter | Assigned | Read |
|---|---|---|
| `FvgMaxAgeBars` | `Config.mqh:156`, `SMC_MultiSymbol_EA.mq5:153`, `ReplayConfig.mqh:287`, `ReplayEngineProduction.mqh:1050`, `ReplayEngine.mqh:1711` | **never** |
| `MinObSizePoints` | `Config.mqh:156`, `SMC_MultiSymbol_EA.mq5:152` | **never** |
| `SessionDstAware` | `Config.mqh:152`, `SMC_MultiSymbol_EA.mq5:143`, `ReplaySessionGate.mqh:302` | **never** — `SessionManager.mqh:134-143` always applies the statutory DST rule for `LONDON`/`NEWYORK`; setting `InpSessionDstAware=false` changes nothing |
| `StopLossMethod` | `Config.mqh:159` | only `SL_NONE` and `SL_FIXED_POINTS` are read, and only by `Config.mqh:241-243` validation; `SL_OB_EXTREME`/`SL_SWING`/`SL_FIXED_POINTS` do **not** change the stop anywhere (already registered as P1-22) |

`FvgMaxAgeBars` therefore remains **exactly what Phase 1 claimed**:
`Documentation/PHASE1_EXIT_CRITERIA.md:70,149,357,527` and
`Documentation/PHASE1_FINDINGS.md:41` (P1-21, status OPEN) are **still accurate at
`8fe808c`**. `MinObSizePoints` and `SessionDstAware` were **not** in the Phase 1
register and are new findings (see `PHASE4_OPEN_ITEMS.md` N9).

### 5.4 Codified parameter ownership

`Core/Config.mqh:5-13` states the classification policy (confirmed rules in
`Constants.mqh`, engineering parameters as inputs, broker markers, experimental
disabled by default). The audit found the policy honoured for the mechanical rules
(`Constants.mqh` is untouched by Phase 2/3, per
`Documentation/PHASE3_DEFECT_FIXES.md:7-11`) but **not enforced for the
engineering layer**: nothing prevents `SetupMaxAgeBars=0` from silently meaning two
different things (§5.2), and three inputs are inert (§5.3).

---

## 6. Risk & execution gate audit — is each gate actually called?

"Production path" = reachable from `CExpertRuntime::HandleSignal`
(`MQL5/Include/SMC/Expert/Runtime.mqh:354-628`), which is the only bridge from a
ready signal to an order.

### 6.1 Live gates — all reachable

| Gate | Implementation | Production caller | Verdict |
|---|---|---|---|
| Global master switch | `Config.mqh:198-199` | `Runtime.mqh:944` (`m_tradingEnabled`) + `OrderValidator.mqh:383-385` | CALLED |
| Config validity → strategy enable | `Config.mqh:262-264` | `Runtime.mqh:1016-1018` | CALLED |
| Type-3 volume gate | `Config.mqh:259,280-287` | same | CALLED |
| Session gate (entries only) | `SessionManager.mqh:180-208` | `Runtime.mqh:360-367` and again `OrderValidator.mqh:416-419` (double-gated, same flag) | CALLED |
| Duplicate signal | `CSMCSignalDeduper` (`Ids.mqh`) | `Runtime.mqh:370-378`; also inside `OrderValidator` (`:330-337`) | CALLED |
| Campaign identity (one Type-1 campaign/symbol) | inline | `Runtime.mqh:381-389` | CALLED |
| Campaign ↔ broker consistency (exists / recovery / side / scaling block) | `CampaignRisk` | `Runtime.mqh:392-425` | CALLED |
| Recovery-required gate | `RecoveryManager` | `Runtime.mqh:429-435` | CALLED |
| Pre-flight campaign count + portfolio | `PortfolioRisk.mqh:112-129` | `Runtime.mqh:441-453` | CALLED (but see §6.3-N11) |
| Daily-loss limit | `PortfolioRisk.mqh:70-87` | `Runtime.mqh:455-468` (every entry) + `PortfolioRisk.mqh:126` (new campaigns) | CALLED |
| Risk plan (stop buffer, TP, sizing, portfolio, broker stop distance) | `RiskManager.mqh:87-210` | `Runtime.mqh:470-482` | CALLED |
| Broker/execution validation (10 gates) | `OrderValidator.mqh:361-549` | `Runtime.mqh:484-501` (single call site) | CALLED |
| `RISK_VALIDATION` state requirement | inline | `Runtime.mqh:503-520` | CALLED |
| Scale-in marker | `RecoveryManager.mqh:934` | `Runtime.mqh:522-532` | CALLED |
| Execute | `TradeExecutor.mqh:397` (`OrderSend` at `:251,270,653` only here) | `Runtime.mqh:534-550` | CALLED |
| Campaign registration after fill | `CampaignRisk.mqh:185-218` | `Runtime.mqh:563-581` | CALLED |
| Gates inside `HandleSignal` are released by `GateReject` | `Runtime.mqh:345-353` | every rejection path | CALLED |

### 6.2 Gates/APIs with **no production caller** (dead in the live path)

| Symbol | Definition | Callers found | Impact |
|---|---|---|---|
| `CCampaignRisk::TryReleaseScaling` | `Risk/CampaignRisk.mqh:352-373` | **only tests** (`Test_Strategies.mqh:257,288`) | **High.** The scaling block is set in production (`Runtime.mqh:613`), but the only release function is never called ⇒ once a symbol reaches `CAMP_SCALING_BLOCKED`, no further scale-in is ever permitted for that campaign. `Runtime.mqh:418` (`IsScalingBlocked`) will then reject every Type-2 signal for the campaign's life. See N12. |
| `CRiskManager::CanScaleIn` | `Risk/RiskManager.mqh:213-218` | **none** (definition only) | dead convenience wrapper |
| `CPerformanceMetrics::DailyLossLimitBreached` | `Analytics/PerformanceMetrics.mqh:166-171` | **only tests** | dead as a gate; kept as a metric (documented P1-24) |
| `COrderBlockManager::RemoveExpired` | `Zones/OrderBlockManager.mqh:372-393` | **none in production** (replaced by `PruneOld`, `:322-352`, called from `AnalysisPipeline.mqh:79-80`) | dead code, superseded |
| `CLiquidityEngine::PruneStale` / `CPOIManager::PruneOld` | `LiquidityEngine.mqh:335`, `POIManager.mqh:144` | `AnalysisPipeline.mqh:78,81` | CALLED |
| `CCampaignStateMachine` | `Core/StateMachine.mqh:159-220` | `CampaignRisk.mqh:302-319` (`SetState`) only; the direct writes at `CampaignRisk.mqh:327,342,365` bypass it | partially dead (Phase 1 D-4 residue) |
| `IStateTransitionObserver` | `Core/StateMachine.mqh:28-35` | **replay only** (`ReplayEngineProduction.mqh:1126` via `SetObserver`) | intentionally unset in live — verified, this is the claimed behaviour |
| `IMarketDataProvider` | `Market/MarketData.mqh:43-53` | `AttachProvider` called only from `ReplayEngineProduction.mqh:1117` and `Test_ReplayProduction.mqh:66` | intentionally inert in live — verified |
| `CSMCSignalDeduper::Register` | `Ids.mqh` | `Runtime.mqh:592` | CALLED |

### 6.3 Gate-quality observations (not "dead", but weaker than the docs imply)

| # | Finding | Evidence |
|---|---|---|
| N11 | The pre-flight portfolio gate is called with `plannedRiskMoney = 0.0`, so its `AllowAdditionalRisk` component cannot reject anything at that point. The effective portfolio check is later, inside `BuildPlan`. | `Runtime.mqh:445` vs `PortfolioRisk.mqh:112-129` and `RiskManager.mqh:178` |
| N19 | The daily-loss gate is evaluated twice for a new campaign (`CanStartCampaign` → `DailyLossLimitBreached` at `PortfolioRisk.mqh:126`, then the explicit block at `Runtime.mqh:455-468`). Harmless, but it means the "single authoritative source" claim is about *one implementation*, not *one call*. | `PortfolioRisk.mqh:126`, `Runtime.mqh:461` |
| N20 | `SpreadOk(specs, m_cfg.MaxSpreadPoints, spreadPoints)` compares an `int` broker spread against a `double` limit — type narrowing is implicit but lossless here. | `OrderValidator.mqh:423` |

### 6.4 Replay-side gate set (explicitly narrower than live)

`CReplayProductionEngine::HandleSignal` (`ReplayEngineProduction.mqh:634-688`)
implements exactly three gates: session (`:637-648`), duplicate key
(`:650-661`), campaign identity (`:663-673`). There is **no** risk, portfolio,
broker, spread, margin or daily-loss gate — consistent with
`Documentation/PHASE2_REPLAY_PARITY.md:409` and with the header note
`ReplayEngineProduction.mqh:20-30`. A replay "approved" is therefore a **superset**
of what live would execute; this is documented and is not a defect, but it must be
remembered when reading Phase 2/3 approval counts.

---

## 7. Verification of the structural claims made by the Phase 2/3 documents

| # | Claim (document) | Verified? | Evidence |
|---|---|---|---|
| S1 | "replay evaluates the real production strategy classes" (`PHASE2_FINAL_REPORT`, `PHASE3_REVALIDATION.md:3-8`) | **TRUE** | `ReplayEngineProduction.mqh:165-167` instantiates `CType1Conservative`/`CType2Scaling`/`CType3LiquidityHunt`; `:421-461` calls their `Evaluate`; `:1204` prints "NOT a port" |
| S2 | "replay and live share `Expert/AnalysisPipeline.mqh`" (`PHASE2_METHODOLOGY.md`, `PHASE3_DEFECT_FIXES.md:172-185`) | **TRUE** | live `Runtime.mqh:180-189`; replay `ReplayEngineProduction.mqh:326-334`; single implementation in `AnalysisPipeline.mqh:60-149` |
| S3 | "state-machine observer hook is unset in live" (`PHASE2_METHODOLOGY.md:42`) | **TRUE** | `SetObserver` has exactly one production caller, `ReplayEngineProduction.mqh:1126`; `Runtime.mqh` never calls it; `StateMachine.mqh:99-100,128-130` |
| S4 | "the MarketData provider seam is inert in live" (`PHASE2_METHODOLOGY.md:42`) | **TRUE** | `AttachProvider` only at `ReplayEngineProduction.mqh:1117` + a test; with no provider, `CSymbolMultiTimeframe::UpdateAll` takes the `CopyRates` branch `MarketData.mqh:240-249` and `ClosedBars` takes `:290-298` |
| S5 | "Type 3 cannot be enabled while disabled in config/presets" | **TRUE for the code, with one caveat** | live: `Config.mqh:264` requires `volumeOk` and `Runtime.mqh:1018` requires `m_tradingEnabled`; replay: `ReplayEngineProduction.mqh:1058,1090` `enableType3 && m_volumeConfigValid`; preset `SMC_Live_Armed.set:9` sets `InpEnableType3=false`. **Caveat:** `SMC_Demo_AllTypes.set:30-33` supplies a valid volume proxy (`50 / 1.5 / 40`), so Type 3 *would* be enabled there — but that preset has `InpEnableTrading=false` (`:6`), so it cannot trade. |
| S6 | "live trading default is off" | **TRUE** | EA input `SMC_MultiSymbol_EA.mq5:29` `InpEnableTrading=false`; `Config.mqh:140`; `Config.mqh:198-199` makes `Validate()` fail closed; `Runtime.mqh:944` `m_tradingEnabled=(cfgOk && EnableTrading)`; EA prints ANALYSIS-ONLY (`:201-203`) |
| S7 | "replay imports no execution/risk module / no order API reachable" (`PHASE2_FINAL_REPORT.md:68,189`, `PHASE3_FINAL_REPORT.md:92`) | **TRUE** | the replay include closure (`Replay/*.mqh` + `AnalysisPipeline` + `Strategies` + `Market` + `Core`) contains no `Execution/` or `Risk/` include; the only `OrderSend`/`OrderCalcMargin` in the repository are in `Execution/TradeExecutor.mqh:251,270,653` and `Execution/OrderValidator.mqh:523`, reachable only from `Runtime.mqh` |
| S8 | "Type 3 remains disabled in Phase 3" (`PHASE3_DEFECT_FIXES.md:11,288`) | **TRUE for the evidence** | `SMC_Phase2_ReplayEA.mq5:93` `cfg.enableType3=false`; `build/phase3/rejection_reasons.tsv` has no Type-3 row; `counters.tsv` volume status `VOLUME_CONFIGURATION_INVALID` |

---

## 8. Stale / inaccurate documentation (claim vs current source)

| # | Document claim | Current source | Verdict |
|---|---|---|---|
| DOC-1 | `Documentation/VALIDATION_STATUS.md:7-12` — "Single source of truth for numbers", 2,000 assertions, 47/52 include modules, 8/13 suites | `build/phase4/baseline/unit_test_report.txt` → `# TOTAL=2204 PASSED=2204`; 58 include modules at `8fe808c` | **STALE** (numbers superseded by Phase 2/3; the file still presents itself as authoritative) |
| DOC-2 | `Documentation/VALIDATION_STATUS.md:137` — "Strategy Tester strategy backtest **NOT DONE**" | Phase 2/3 ran a bar-replay, not a tester backtest, so the *item* is still undone — but the file does not mention Phases 2-3 at all | **STALE (incomplete)** |
| DOC-3 | `Documentation/PHASE2_METHODOLOGY.md:42` — provider/observer "are no-ops for it" | true, and still true after Phase 3 | accurate |
| DOC-4 | `Documentation/PHASE2_REPLAY_PARITY.md:422` — replay "never reset an `EXPIRED` machine" / `:263,467` "no close path… at most one campaign" | Phase 3 added the shared re-arm: `ReplayEngineProduction.mqh:374-399`, `ReplayConfig.mqh:304` (`rearmAfterTerminalState=true` by default). Re-arm happens; campaign release still does not | **PARTLY STALE** (re-arm statement superseded by D1 fix; campaign-cap statement still true) |
| DOC-5 | `Documentation/PHASE2_LIMITATIONS.md:59` "at most **one campaign per symbol per run**" | still true at `8fe808c` (`ReplayEngineProduction.mqh:663-687`); **but the uncommitted working tree adds `simulateCampaignLifecycle`** which lifts it | accurate for the commit; about to change |
| DOC-6 | `Documentation/PHASE1_EXIT_CRITERIA.md:70,357` / `PHASE1_FINDINGS.md:41` — `FvgMaxAgeBars` is a no-op | re-verified by reading every assignment and every `m_cfg`/`m_stratCfg` field read | **accurate (still true)** |
| DOC-7 | `Documentation/UNRESOLVED_PARAMETERS.md:36` — "Only used when `SessionTimeZone = BROKER`" | there is no `SessionTimeZone` parameter any more; the field is `LondonTimeZone`/`NyTimeZone` (`Config.mqh:88-89`), and `BrokerServerGmtOffsetHours` is read at `SessionManager.mqh:140` | **STALE** (removed parameter name) |
| DOC-8 | All four EA presets contain `InpSessionTimeZone=SESSION_TZ_LONDON` (`SMC_AnalysisOnly.set:19`, `SMC_Demo_AllTypes.set:19`, `SMC_Live_Armed.set:19`, `SMC_Type1_Conservative.set:19`) | `SMC_MultiSymbol_EA.mq5` has **no** `InpSessionTimeZone` input (it has `InpLondonTimeZone:50` and `InpNyTimeZone:51`) | **STALE/BROKEN** — loading a preset silently leaves both timezone inputs at their compiled defaults |
| DOC-9 | `Documentation/PHASE2_FINAL_REPORT.md:68,189` and `PHASE3_FINAL_REPORT.md:92` — "`AllowLiveTrading=0` in every tester config" | `tools/win/run_mt5_tester.ps1:87` = 0 ✔; `tools/win/run_mt5_chart_ea.ps1:41` = 0 ✔; `tools/win/run_mt5_script.ps1:52` = 0 ✔; **`tools/mql_run_tester.sh:52-77` emits no `[Experts]` section at all**, and `tools/mql_run_script.sh:36` sets `AllowLiveTrading=1` | **OVERSTATED** — not "every"; see N8 |
| DOC-10 | `Documentation/RULES_TRACEABILITY.md:219` — DoD 15 "Strategy Tester results reproducible: PARTIAL … a strategy backtest needs broker history + connection" | Phase 2/3 produced a reproducible bar-replay with byte-identical artefacts (`build/phase3/determinism_report.txt` → `RESULT=DETERMINISTIC`) | **STALE (understated)** — the reproducibility claim is now stronger for replay, still absent for a tester backtest |
| DOC-11 | `Documentation/RULES_TRACEABILITY.md:100` — Type-2 scaling restriction documented as working via `BlockScaling`/`TryReleaseScaling` | `TryReleaseScaling` has no production caller (§6.2) | **OVERSTATED** — the block is set but never released in production |
| DOC-12 | `Documentation/PHASE3_DEFECT_FIXES.md:288` — "Type 3 | still disabled" | true for the runs; Type 3 *classes* are compiled and unit-tested and a preset can enable the proxy | accurate but worth stating precisely (see S5) |
| DOC-13 | `build/phase3/determinism_report.txt:1` — "# PHASE 2 DETERMINISM REPORT" for a **Phase 3** run | artefact title only | cosmetic stale label (evidence file, not Documentation) |

No documentation claim was found that asserts a **stronger mechanical result** than
the code supports, other than DOC-11 (`TryReleaseScaling`) and DOC-9
(`AllowLiveTrading`).

---

## 9. Safety invariants — verified by reading code/tools (not docs)

| # | Invariant | Verified result | Evidence |
|---|---|---|---|
| SI-1 | `InpEnableTrading=false` default in the live EA | **PASS** | `SMC_MultiSymbol_EA.mq5:29`; config default `Config.mqh:140`; fail-closed validation `Config.mqh:198-199`; `Runtime.mqh:944` |
| SI-2 | `AllowLiveTrading=0` in tester configs | **PASS for the PowerShell tooling, FAIL as an absolute claim** | `tools/win/run_mt5_tester.ps1:87`, `run_mt5_script.ps1:52`, `run_mt5_chart_ea.ps1:41` = 0; `tools/mql_run_tester.sh:52-77` does not set the key; `tools/mql_run_script.sh:36` sets **1** |
| SI-3 | No `OrderSend`/`CTrade` reachable from the replay path | **PASS** | see S7; replay include closure contains no `Execution/`; the string `OrderSend` appears in `ReplayEngine.mqh:7` only inside a comment |
| SI-4 | Type 3 disabled by default in presets | **PASS with caveat** | `SMC_Live_Armed.set:9` (`false`), `SMC_Type1_Conservative.set:9` (`false`); `SMC_AnalysisOnly.set:9`/`SMC_Demo_AllTypes.set:9` say `true` but the volume gate keeps it off there (`SMC_AnalysisOnly.set:30-33` = 0, and `SMC_Demo_AllTypes.set:6` has trading off) |
| SI-5 | Live execution requires a valid protective stop plan | **PASS** | `TradeExecutor.mqh:397+` refuses invalid plans; `OrderValidator.mqh:436-468`; `Config.mqh:241-248` makes an `SL_NONE` config invalid |
| SI-6 | Non-zero probability of look-ahead in replay | **PASS (evidence)** | `futureBarReadAttempts=0` in `build/phase3/summary.txt:11` and `build/phase3/run_report.txt` |
| SI-7 | Determinism | **PASS (evidence)** | `build/phase3/determinism_report.txt` → `RESULT=DETERMINISTIC` (5 artefacts identical) |

---

## 10. Phase 2/3 evidence provenance (for the traceability TSV)

| Artefact | Produced by | Key numbers used in this audit |
|---|---|---|
| `build/phase3/summary.txt` | `CReplayProductionEngine` (`engine=CReplayProductionEngine phase=2`) | evaluations 367,708; approvals 2; rejections 34,354; transitions 249,897; futureBarReads 0 |
| `build/phase3/counters.tsv` | same | `rearms` XAUUSD 17,658 / EURUSD 16,696 (= 34,354) |
| `build/phase3/rejection_reasons.tsv` | same | T2 `OB_ALREADY_MITIGATED` 19,080 · T2 `INVALID_STOP_LOSS` 7,297 · T2 `SETUP_EXPIRED` 7,970 · T1 3/3/1 |
| `build/phase3/state_transitions.tsv` | same | 249,897 data rows; 34,354 of them are `REARM` rows |
| `build/phase3/signals.tsv` | same | 2 rows, both `TYPE_1_CONSERVATIVE`; EURUSD stop distance 13 points (1.15544 → 1.15531) |
| `build/phase3/determinism_report.txt` | compare step | byte-identical artefacts |
| `build/phase4/baseline/compile_results.txt` | `tools/win/phase4_baseline_reproduce.ps1` | 4 programs, 0 errors |
| `build/phase4/baseline/unit_test_report.txt` | same | 2,204 / 2,204 passed |
| `build/replay/run1,run2` | **legacy** `CReplayEngine` (Phase 1C) | not Phase 2/3 evidence |

Cross-check performed: `rejections.tsv` per-symbol counts
(EURUSD 16,696 · XAUUSD 17,658) are **exactly equal** to the per-symbol `rearms`
counters — i.e. every recorded rejection terminalises a machine and produces
exactly one re-arm on the next evaluation. The two 34,354 figures are causally
linked, not independent metrics.

---

## 11. What could not be verified (explicit)

| Item | Why | Status |
|---|---|---|
| Actual MT5/tester execution in this session | audit is read-only and the lead owns the terminal; no process started | **UNVERIFIED** — execution numbers are quoted from existing artefacts |
| Whether Type-2 `OB_ALREADY_MITIGATED` is a bug or legitimate | `rejections.tsv` has no OB-state/OB-time/bar-range columns (`build/phase3/rejections.tsv:1` header), so the per-observation cause cannot be reconstructed | **UNVERIFIED** — see `PHASE4_OPEN_ITEMS.md` D4 |
| Whether the M1 OB "first-touch then retest" ordering keeps Type 2 reachable | requires row-level bar evidence or a targeted replay experiment | **UNVERIFIED** |
| Real broker execution, spread/margin/stop-level behaviour, partial fills | no connected account in this audit | **UNVERIFIED** (already declared in `VALIDATION_STATUS.md:128-141`) |
| Visual sign-off on a chart | no interactive session | **NOT DONE** (unchanged) |
| The uncommitted Phase-4 research layer's correctness | code is in flux during the audit | **NOT AUDITED** (deliberately) |
| `tools/phase2/*.py` analytical scripts' logic | out of scope for a source-truth audit; they consume TSVs | not audited |

---

## 12. Audit conclusion (one paragraph)

At `8fe808c` the repository has **one authoritative live path**
(`SMC_MultiSymbol_EA` → `CExpertRuntime` → strategies → risk → validator →
executor) and **one authoritative evidence path** (`SMC_Phase2_ReplayEA` →
`CReplayProductionEngine` → the real strategy classes, sharing
`CAnalysisPipeline` with live). The Phase 2/3 structural claims are true. The
material problems are not in the architecture but in the **engineering layer**:
a second, stale replay implementation that is still compiled/tested/reachable and
already diverges from production (no D1/D2 semantics); a scaling-block release
function that production never calls; three inert inputs (`FvgMaxAgeBars`,
`MinObSizePoints`, `SessionDstAware`) plus an inconsistent "0 = disabled"
contract for two age limits; an unverified-cited regression test
(`RP2-CADENCE`); and documentation that mixes accurate Phase 2/3 statements with
stale Phase 1 numbers and one over-stated tester-config safety claim.
