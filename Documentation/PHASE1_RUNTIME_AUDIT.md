# PHASE 1E — Multi-Symbol Runtime Audit

**Audit target:** `MQL5/Include/SMC/Expert/Runtime.mqh` (the multi-symbol runtime) and every module it
drives on the per-symbol analysis / risk / execution path.
**Deliverables:** this document + `MQL5/Tests/Unit/Test_Runtime.mqh` (exposes exactly
`void RunRuntimeTests(CSMCTestRunner &t)`).
**Mode:** read-only on production code. No file under `MQL5/Include/**` or `MQL5/Experts/**` was
modified by this audit. **No Strategy Tester run, no `terminal64.exe` launch, no direct MetaEditor call.**

---

## 1. Snapshot, method, and concurrent-change notice

| Item | Value |
|---|---|
| Repo root | `/Users/aungkyaw/workspace/trade` |
| **Final snapshot** | 2026-12-10 **07:22** (+06:30); last production edit: `Runtime.mqh` 07:15:04, `SMC_UnitTestRunner.mq5` 07:15:17, `Replay/HistoricalData.mqh` 07:15:55 (production stayed stable from 07:15:55 through the 07:22 verification) |
| MT5 build / wine | 6380 / wine 11.7 (`tools/mql_env.sh`; both compile runs below succeeded under it) |
| Method | full read of the runtime + dependency chain, targeted `grep` sweeps (Appendix A), line-precise trace; broker-free unit tests for every invariant that can be expressed without a terminal |
| Not used | Strategy Tester, live terminal, broker connection |

> **Concurrent-change notice (important for reading the line numbers).**
> Production files were being actively edited by the lead/other phase work *during* this audit
> (`SessionManager` 06:59, `Types/EnumText/LiquidityEngine` 07:02, `Config` 07:02→07:14,
> `Type1/Type2` 07:10–07:11, `RecoveryManager` 07:12, `CampaignRisk` 07:14,
> `External/InternalStructure` 07:14, `Runtime.mqh` 07:02:46 → **07:15:04 (857 → 1199 lines)**,
> `SMC_UnitTestRunner.mq5` 07:15:17, new `Replay/HistoricalData.mqh` 07:15:55).
> This document is written against the **final snapshot above**. Several findings from the first pass
> were fixed by that concurrent work while the audit was running; they are kept in §4 with an explicit
> status so the lede is honest about what *was* broken and what is *now* fixed. Re-run the Appendix A
> greps if the tree moves again.

### Verification performed (exact output)

```
$ ./tools/check_module.sh ../Tests/Unit/Test_Runtime.mqh
[chk_Test_Runtime_.mq5] Result: 0 errors, 0 warnings, 1243 ms elapsed, cpu='X64 Regular'
Result: 0 errors, 0 warnings, 1243 ms elapsed, cpu='X64 Regular'
ex5=10846B errors=0 warnings=0, 1243 ms elapsed, cpu='X64 Regular'

$ ./tools/check_module.sh SMC/Expert/Runtime.mqh        # production runtime, read-only probe
[chk_Runtime_.mq5] Result: 0 errors, 0 warnings, 810 ms elapsed, cpu='X64 Regular'
Result: 0 errors, 0 warnings, 810 ms elapsed, cpu='X64 Regular'
ex5=11874B errors=0 warnings=0, 810 ms elapsed, cpu='X64 Regular'
```

* `Test_Runtime.mqh`: **0 errors, 0 warnings**, `.ex5` produced; probe removed on success.
* The suite is registered in the runner **by the lead** (`SMC_UnitTestRunner.mq5:35` include,
  `:76` `RunRuntimeTests(t);`) — this audit did not add it.
* No global-symbol collision with the other suites: every helper is prefixed `RTT_`
  (`grep -rn "RTT_\|RunRuntimeTests" MQL5/` finds only this file and the lead's runner line).

---

## 2. Verdict summary

| Verdict | Count |
|---|---|
| PASS | 63 |
| PARTIAL | 12 |
| FAIL | 4 |
| GAP | 7 |
| **Total rows** | **86** (14 requirement groups, R1–R14) |

Defect register: **1 critical open, 2 high open, 3 medium open, 6 low/info open**, plus
**2 findings fixed by concurrent work during this audit** and **3 partially-fixed findings with a
residual defect** — see §4 (status column).

**Headline:** the multi-symbol *architecture* is sound (per-symbol isolation, per-symbol broker specs,
broker-authoritative fills, timer-scan-all, fail-closed history) and is now covered by 204 unit
assertions. The remaining defects are almost all in **campaign lifecycle bookkeeping across
close/restart** and in **operational heterogeneity** (suffixes, chart-`_Digits`, per-symbol session
limits). One is still capable of producing wrong live risk: **D-1**.

---

## 3. Requirement audit (MECE)

Legend — **PASS**: implemented and evidenced; **PARTIAL**: implemented with a real deficiency;
**FAIL**: requirement not met; **GAP**: feature/telemetry absent.
Test IDs refer to `MQL5/Tests/Unit/Test_Runtime.mqh`; `—` means the row is only verifiable by code
trace (terminal/broker required) and is listed in §6 as not unit-testable.

### R1 — Each symbol has isolated state (own engines, own state machines, own campaign binding)

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R1.1 One context object per registered symbol, indexed by registry position | `MQL5/Include/SMC/Expert/Runtime.mqh:96-97`, `962-971`; `135-139` (`ContextAt` bounds-checked) | PASS | RT-001a-f | `m_ctx[]` sized from `m_reg.Count()` |
| R1.2 Per-symbol multi-timeframe data container | `MQL5/Include/SMC/Strategies/SymbolContext.mqh:80`; `MQL5/Include/SMC/Market/MarketData.mqh:140-162` | PASS | RT-001g-l | one `CSymbolMultiTimeframe` (7 slots) per symbol |
| R1.3 Per-symbol external/internal structure engines | `SymbolContext.mqh:83-84`; `Runtime.mqh:315-317` | PASS | RT-001a-f | separate object instances; no static engine state |
| R1.4 Per-symbol liquidity / M15-OB / M1-OB / POI stores | `SymbolContext.mqh:87-90`, capacities `156-161` | PASS | RT-001m-u | |
| R1.5 Three strategy state machines per symbol (one per entry type) | `SymbolContext.mqh:93`, `193-198` | PASS | RT-001p,w-x,ab | `StrategyMachine()` = `strategies[type-1]` |
| R1.6 Per-symbol setup bookkeeping (per-strategy `SSetupState[3]`) | `SymbolContext.mqh:99-114` | PASS | RT-001ac-ae | |
| R1.7 Per-symbol analysis snapshot | `SymbolContext.mqh:117` | PASS | RT-001ai-ak | |
| R1.8 Per-symbol campaign binding field | `SymbolContext.mqh:96-97`; writer `Runtime.mqh:614`, restore `1077` | **PARTIAL** | RT-001q,ag | the field is per-symbol, but **nothing ever clears it when the campaign closes** → **D-1** |
| R1.9 Engine reset is scoped to one symbol | `SymbolContext.mqh:201-212` | PASS | RT-001ao-ar | `ResetEngines()` touches only that context |
| R1.10 No second live copy of per-symbol state | `MQL5/Include/SMC/Market/SymbolRegistry.mqh:26`, `49-51` | **PARTIAL** | — | the registry also allocates `CSymbolMultiTimeframe m_data[]` that is **never updated or read** (`UpdateAllData`/`DataAt` have zero call sites) → dead parallel layer, **D-10** |

### R2 — Each symbol has independent timeframe data (no shared buffers)

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R2.1 Separate `MqlRates[]` per symbol **and** per timeframe | `MarketData.mqh:23-30`, `144`, `47-59` | PASS | RT-001g-l | each `CSymbolTimeframeData` owns `m_bars[]` |
| R2.2 No buffer sharing between symbols | `MarketData.mqh:110-113`, `124-128` | PASS | RT-001h | `Bars()`/`CopyTo()` copy out; no static arrays |
| R2.3 Only closed bars reach the detectors | `MarketData.mqh:69-77`, `221-232` | PASS | RT-006g-i | `ClosedCount()` excludes the forming bar |
| R2.4 Refresh is per symbol only | `Runtime.mqh:292-300` | PASS | RT-006r | a failing symbol cannot mark another ready |
| R2.5 Per-scan work is bounded per symbol | `Runtime.mqh:293` (7 × `CopyRates`), `335` (`RefreshLiquidity` re-runs pivot detection), `340-342` (`PersistMitigations` walk) | **PARTIAL** | — | 16 symbols × 7 `CopyRates` + pivot/inducement scans + OB-mitigation lookups every `TimerSeconds` (default 5 s), no time budget → **D-12** |

### R3 — Each symbol has independent new-bar detection

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R3.1 New-bar detection is per symbol | `Runtime.mqh:344-345` (`ctx.lastM15BarIndex`, `ctx.lastM1BarIndex`) | PASS | — | state lives in the context, not the runtime |
| R3.2 Detection is per timeframe (M15 setup + M1 execution) | `Runtime.mqh:344-349` | PASS | — | both indices updated before evaluation |
| R3.3 Detection is based on closed bars, not the forming bar | `MarketData.mqh:69-77` | PASS | — | |
| R3.4 Readiness threshold is coherent with the requested history | `MarketData.mqh:147-162` (want 120–900 bars) vs `171` (`Init(..., 30)`), `Runtime.mqh:309-313` (H4 < 20, M15 < 30, M1 < 30) | **PARTIAL** | RT-006b,d | a slot is "ready" at 30 bars although 200–900 are requested (Type 2 keeps its own `<30` guard, `Type2Scaling.mqh:210`) |

### R4 — Missing history blocks only the affected symbol (traced control flow)

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R4.1 Affected symbol is skipped: no analysis, no strategy, no entry | `Runtime.mqh:292-300` (`!ctx.data.HistoryReady()` → `analysis.valid=false`, return) and `309-313` (minimum-bars gate) | PASS | RT-006b,c | returns before any strategy evaluation |
| R4.2 The scan continues with the remaining symbols | `Runtime.mqh:1168-1169` (loop, no break/abort) | PASS | RT-006r | one bad symbol never aborts `OnTimer` |
| R4.3 No blacklisting on missing history | `Runtime.mqh:290` (blacklist only from context-init failure, `966-970`) | PASS | — | retries and recovers automatically when history arrives |
| R4.4 History starvation is visible to the operator | `Runtime.mqh:293-300`, `309-313` (silent `return`, no log), `895-917` (dashboard), `SymbolContext.mqh:219-228` (`Describe()` has no readiness field), `SymbolRegistry.mqh:210-220` (`DescribeAll()` shows it — zero call sites) | **GAP** | RT-006u | cannot distinguish "no setup" from "history starved" → **D-9** |
| R4.5 Missing history is fail-closed with `REJ_HISTORY_NOT_READY` | `MQL5/Include/SMC/Execution/OrderValidator.mqh:86-112` (`HistoryFresh`), `432-434` (mapped); `Type2Scaling.mqh:144-145` | PASS | RT-006l-p | asserted through the reachable strategy gate + `SMCRejectText` |
| R4.6 Per-strategy short-history guards | `Runtime.mqh:309-313`; `Type2Scaling.mqh:210` | PASS | — | |

### R5 — One symbol's signal cannot affect another symbol's campaign

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R5.1 A signal is evaluated only against its own context | `Runtime.mqh:286-290`, `388-391` | PASS | RT-001 | no global "current symbol" state anywhere in the runtime |
| R5.2 Campaign is created for the signal's own symbol | `Runtime.mqh:598-616`; `MQL5/Include/SMC/Risk/CampaignRisk.mqh:184-217` | PASS | RT-007c-h | `CreateCampaign(ctx.symbol,...)`; campaign stores its symbol |
| R5.3 Scale-in risk is booked to the context's own campaign id | `Runtime.mqh:506`, `618-623` | PASS | RT-007h | `planCampaign = ctx.campaignId` |
| R5.4 Dedupe key includes the symbol (no cross-symbol suppression) | `MQL5/Include/SMC/Core/Ids.mqh:112-119`; `Runtime.mqh:405-413` | PASS | RT-010d,j | |
| R5.5 At most one live campaign per symbol | `Runtime.mqh:415-424` (guard is only `ctx.campaignId!=0`), `426-460` (campaign looked up in the risk store); `CampaignRisk.mqh:175-181` (`HasActiveOnSymbol` never called) | **FAIL** | — | **D-1**: the binding is never released, so after a campaign closes the symbol's Type-1 entries are rejected forever ("campaign already active on symbol") while the closed campaign lives on in the risk store (`CAMP_CLOSED` still returned by `GetById`) |
| R5.6 Campaign → context reverse binding is used for reconciliation | `Runtime.mqh:776-782` (`ContextForCampaign`) — zero call sites | **GAP** | — | reconciliation walks contexts, never campaigns → **D-10** |
| R5.7 Cross-symbol *risk-limit* coupling is by design (global campaign/portfolio limits) | `CampaignRisk.mqh:190-195`; `Runtime.mqh:990-998` | PASS | — | intentional global budget, not a state leak |
| R5.8 Scale-in consistency gates (campaign exists, direction matches, scaling not blocked, recovery) | `Runtime.mqh:426-460`, `462-470`, `476-488` | PASS | — | added by concurrent phase work; fail-closed before sizing |
| R5.9 Daily-loss / portfolio pre-flight gates run before execution | `Runtime.mqh:472-503` | PASS | — | single authoritative gate in `CPortfolioRisk` |

### R6 — `OnTimer` scans all registered symbols

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R6.1 Timer iterates every registered symbol | `Runtime.mqh:1162-1176` (`for(i=0;i<m_symbolCount;i++) ProcessSymbol(i,false)`) | PASS | — | `m_symbolCount` = registry count (`962`) |
| R6.2 Symbol list is fixed after init | `Runtime.mqh:962-971` | PASS | — | contexts created once in `Init()` |
| R6.3 Deliberately excluded symbols are skipped explicitly | `Runtime.mqh:290` (`ctx.blacklisted`) | PASS | — | blacklist only from context-init failure |
| R6.4 The timer is actually installed by the EA | `MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5:193-197` (`EventSetTimer`), `238-242` (`OnTimer → runtime.OnTimer`) | PASS | — | |

### R7 — `OnTick` is not the only scan path

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R7.1 Ticks drive only the chart symbol (fast path) | `Runtime.mqh:1150-1156` (`_Symbol` → `m_reg.IndexOf` → one `ProcessSymbol`) | PASS | — | |
| R7.2 All other symbols are driven by the timer | `Runtime.mqh:1162-1176`; `EA:238-242` | PASS | — | two independent scan paths |
| R7.3 Chart symbol not in the registry is harmless | `Runtime.mqh:1155-1156` (`idx>=0` guard), `793-794` (chart rendering same guard) | PASS | — | the timer still scans every configured symbol |
| R7.4 Tick and timer cannot double-process the same bar | `Runtime.mqh:344-349` | PASS | — | per-context last-bar indices make processing idempotent |

### R8 — Existing positions are managed outside trading sessions

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R8.1 Management path has no session gate | `Runtime.mqh:700-717` (`ManagePositions`), `1157` (every tick), `1171` (every timer) | PASS | — | no `IsEntryAllowed`/`IsSessionActive` on this path |
| R8.2 Position manager API has no session parameter at all | `MQL5/Include/SMC/Execution/PositionManager.mqh:322` (`ManagePosition`), `14-19` (documented contract) | PASS | — | protection/break-even/trailing/partial are session-free |
| R8.3 Campaign close reconciliation is session-free | `Runtime.mqh:719-752` | PASS | — | |
| R8.4 Session gate is applied only to entries | `Runtime.mqh:394-402`; `OrderValidator.mqh:416-420` | PASS | RT-005c,g | |

### R9 — Duplicate execution prevention (deduper + scale-in markers + key composition)

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R9.1 Dedupe key composition covers symbol, type, side, structureId, obId, barTime | `Ids.mqh:112-119` | PASS | RT-010a-k | deterministic, no field swallowing |
| R9.2 Gate before any order is sent (twice: runtime + validator) | `Runtime.mqh:405-413`; `OrderValidator.mqh:327-337`, `534-539` | PASS | RT-010l | reason `REJ_DUPLICATE_SIGNAL` |
| R9.3 Duplicate ticket inside one campaign rejected | `CampaignRisk.mqh:247` | PASS | — | |
| R9.4 Duplicate *campaign* per symbol prevented | `Runtime.mqh:415-424`, `426-437` | **FAIL** | — | **D-1**: never released on close, so it is either a permanent block or (post-restart before the F7 fix) a second campaign; see R10.4 for the restart half |
| R9.5 Dedupe key is registered only after a broker-confirmed fill | `Runtime.mqh:627` | **PARTIAL** | — | a rejected signal is retried on the next scan; deliberate decision (`OrderValidator.mqh:318-325`) but the spec sentence "rejected-and-terminal keys are never acted upon twice" is not fully met |
| R9.6 Scale-in markers are wired and persistent | `Runtime.mqh:557-567` (`ClaimScaleInMarker` before execution); `RecoveryManager.mqh:896-940` | **PARTIAL** | — | **D-3 residual**: only Type-2 marks a scale-in (a Type-3 scale-in is unmarked), and the marker is *claimed before* the order and **never released if the order fails**, so that (campaign, key) can never be retried |
| R9.7 Dedupe store lifecycle (bounded) | `Ids.mqh:94-107` (`TrimIfNeeded`, 1024 keys), `159-172` (`Register`) | PASS | RT-010o | bounded; each registration persists to file (I/O per fill) |

### R10 — Broker-confirmed positions are authoritative (recovery/reconcile)

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R10.1 Risk/volume registered from the **filled** volume | `Runtime.mqh:588-596` | PASS | — | requested volume not trusted |
| R10.2 Positions are re-read from the broker, never assumed | `PositionManager.mqh:322-365` (refresh from `PositionGet*`), `490-520` (`Reconcile`), `Runtime.mqh:700-717` | PASS | — | |
| R10.3 Broker vs persisted campaign reconciliation, per symbol, three failure classes | `RecoveryManager.mqh:683-772`, `487-514` (matching/attribution), `516-534` (`MarkRecovery` per symbol) | PASS | — | missing position / live position on CLOSED campaign / unattributable owned position |
| R10.4 Persisted campaigns restored and rebound to their symbol context on restart | `Runtime.mqh:1034-1087` (`RecoverState` → `RestoreCampaign` + `cctx.campaignId`), `CampaignRisk.mqh:377`; `RecoveryManager.mqh:586-595` (`GetCampaignAt`) | PASS | RT-007z | **was D-2 (critical) in the first pass; fixed by concurrent work during this audit** |
| R10.5 Recovery blocks **only** the flagged symbol's entries | `Runtime.mqh:462-470` (`IsRecoveryRequired(ctx.symbol)` inside per-symbol `HandleSignal`); `RecoveryManager.mqh:774-781` | PASS | — | correctly per-symbol, not EA-global |
| R10.6 Campaign state transitions validated/logged per spec §8 | `MQL5/Include/SMC/Core/StateMachine.mqh:134-195` (`CCampaignStateMachine`) — **zero references in production**; `Runtime.mqh:653` uses raw `CampaignRisk::SetState`; `CampaignRisk.mqh:298-305` accepts any target state | **FAIL** | RT-007w-y | **D-4**: e.g. a `CAMP_CLOSED` campaign can be flipped back to `CAMP_PROTECTED` by a late scale-in |
| R10.7 Strategy machine cannot skip a state; no state forcing | `Runtime.mqh:538-555` (execution only from `STRAT_RISK_VALIDATION`; `ForceState` removed) | PASS | RT-007r-v | **was D-5 in the first pass; fixed by concurrent work** |
| R10.8 Strategy machine is reset when the campaign closes | `Runtime.mqh:719-752` (close reconciliation) — no machine reset; `IEntryStrategy.mqh:101-107` (`ResetForSymbol`) has zero call sites | **GAP** | — | **D-5 residual**: the machine stays in `STRAT_ACTIVE_CAMPAIGN`, so later signals are refused by R10.7's own gate (state != RISK_VALIDATION) |
| R10.9 Startup reconcile covers every owned strategy magic | `Runtime.mqh:1090-1094` (`MagicForStrategy(ENTRY_TYPE_1)` only) | **PARTIAL** | — | Type 2/3- magic positions are only picked up lazily by the next `ManagePositions` pass (`PositionManager.mqh:343-350`), i.e. one scan later than Type 1 |

### R11 — Symbol suffixes (`XAUUSD.m`, `EURUSD.pro`)

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R11.1 Any suffix / base-symbol resolution | **no code exists**: `grep -rni suffix MQL5/Include MQL5/Experts` returns only journal/signal **file extensions**; `SymbolRegistry.mqh:32-54` uses the literal CSV name; no `SYMBOL_BASIS`/prefix matching anywhere | **GAP** | RT-009l | **the truth: the operator must list the exact broker symbol names** (`XAUUSD.m,EURUSD.pro`). The default `InpSymbols="XAUUSD,EURUSD"` (`SMC_MultiSymbol_EA.mq5:37`) resolves to nothing on a suffixed broker |
| R11.2 Behaviour when one listed name does not exist | `SymbolRegistry.mqh:37-46` (error log, `RegisterOne` false), `92-98` (skipped, others continue) | PASS | RT-009l-n | the rest of the list still registers; the EA trades a smaller universe |
| R11.3 Behaviour when **no** listed name resolves | `Runtime.mqh:956-961` (`m_reg.Init` false → `Init()` false); `EA:182-190` (`INIT_FAILED`) | PASS | RT-009i-k | fail-closed; operator sees `no tradeable symbols registered` |
| R11.4 List parsing / de-dup | `Config.mqh:307-322` (`GetSymbols`: trims, drops empty, **keeps duplicates**); `SymbolRegistry.mqh:78-91` (de-dupes) | PASS | RT-009a-e | two-stage: config trims, registry de-dupes |
| R11.5 `SymbolCount()` agrees with `GetSymbols()` | `Config.mqh:178-189` (counts untrimmed non-empty tokens) vs `307-322` (trims empty away); used by `Validate()` `Config.mqh:218-221` | **PARTIAL** | RT-009e,f | a `" "` token counts as a symbol → possible spurious "more symbols than MaxSymbols" → **D-13** |

### R12 — Different `digits`, `tick size`, `contract size`, `volume step`, spread characteristics

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R12.1 Tick size / point read per symbol, used for distance maths | `SymbolRegistry.mqh:174-206`; `MQL5/Include/SMC/Risk/PositionSizer.mqh:23-28`, `76-92` | PASS | RT-002c-f | no pip-size assumption anywhere |
| R12.2 Same price distance ⇒ different point counts and volumes | `PositionSizer.mqh:23-28`, `97-175` | PASS | RT-002g-q | tested: 0.50 price ⇒ 50 points / 20.00 lots (gold-like) vs 50 000 points / 0.02 lots (FX-like), risk exactly at budget |
| R12.3 Volume step respected; volume rounded **down** | `PositionSizer.mqh:32-42`, `124`, `139-150`, `160-176` | PASS | RT-003 | tested: step 0.01 → 15.54 lots, step 0.1 → 15.50 lots, risk ≤ budget both |
| R12.4 Volume never exceeds the budget after re-check | `PositionSizer.mqh:152-176`; second gate `OrderValidator.mqh:300-320` | PASS | RT-002n, RT-003i-j | |
| R12.5 `digits` used for price normalisation, not for volume | `MQL5/Include/SMC/Risk/RiskManager.mqh:198-200`; `PositionSizer.mqh` (digits-independent) | PASS | RT-004 | tested: same 50-point stop on 2-digit and 5-digit symbols ⇒ same 15.54 lots |
| R12.6 Contract size never assumed; tick value/loss authoritative | `SymbolRegistry.mqh:176-179`, `TradeExecutor.mqh:80-87` (read only); `PositionSizer.mqh:76-77`; `contractSize` is used in **no** calculation (`grep` = 2 read sites) | PASS | RT-002l-n | correct: tick value already embeds contract size + currency |
| R12.7 No hardcoded price/point literals in the runtime/risk/execution path | `Runtime.mqh:255` (`point=0.00001` fallback) — sole hit of the literal sweep (`0.0001`, `0.00001`, `100000`, `0.01`) | **PARTIAL** | — | **D-11**: only reachable with corrupt broker data (both point and tick size ≤ 0), but it is a magic 5-digit constant |
| R12.8 Spread gate respects per-symbol spread characteristics | `Config.mqh:80` (one global `MaxSpreadPoints`); `OrderValidator.mqh:161-168` compares `specs.spreadPoints` | **PARTIAL** | — | **flagged**: one global "50 points" = $0.50 on XAUUSD (point 0.01) but 5 pips on 5-digit EURUSD — the same number is a different economic gate per symbol (same for `MaxSlippagePoints`, `Config.mqh:81` → `Runtime.mqh:574`) |
| R12.9 Broker stops level / freeze level respected per symbol | `OrderValidator.mqh:212-240`; gates 7a/7b `OrderValidator.mqh:469-491` | PASS | — | values from the per-symbol `SSymbolSpecs` |
| R12.10 Price/number formatting uses the **symbol's** digits | `Runtime.mqh:1146` (`DoubleToString(c.scalingReleasePrice,_Digits)`), `CampaignRisk.mqh:351` (`_Digits`), `MQL5/Include/SMC/Analytics/TradeJournal.mqh:153-155` (every symbol's journal row) | **FAIL** | — | **D-7**: `_Digits` is the **chart** symbol's precision; with XAUUSD (2) on the chart and EURUSD (5) in the book, journal/persisted prices are truncated (`1.23456 → 1.23`) |

### R13 — Symbols with different trading sessions/hours

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R13.1 Per-symbol session windows configurable | `MQL5/Include/SMC/Market/SessionManager.mqh:180-207` (no `symbol` parameter); `Config.mqh:88-96` (two EA-global windows) | **GAP** | RT-005t | **the truth: entries are gated by one global London/NY window pair; per-symbol hours do not exist.** A symbol with different hours is either blocked during its own active hours or protected only by R13.4 |
| R13.2 Entry session gate is DST-aware and per-session-timezone | `SessionManager.mqh:166-178` (per-session TZ), `180-207` | PASS | RT-005a-s | |
| R13.3 Per-symbol market-open / trade-mode helpers are wired | `SymbolRegistry.mqh:140-166` (`IsTradeModeAllowed`, `CanTradeSide`, `IsMarketOpen`) — zero call sites | **GAP** | — | **D-10**: the runtime never asks whether *this* symbol is open; trade mode is covered indirectly by `OrderValidator.mqh:395-414` via `specs.tradeMode` |
| R13.4 A closed/quiet symbol cannot be traded | `OrderValidator.mqh:86-112` (tick age > 300 s → `REJ_HISTORY_NOT_READY`); analysis stalls because no new closed bar appears (`Runtime.mqh:344-349`) | PASS | — | fail-closed by data staleness instead of a session calendar |

### R14 — Threading/timing: `OnTimer` re-entrancy, long scans

| Requirement | Implementation evidence (file:line) | Verdict | Test ID | Notes |
|---|---|---|---|---|
| R14.1 `OnTimer` cannot be re-entered | MQL5 serialises event handlers on one thread; `CExpertRuntime` holds no static/shared mutable state (`Runtime.mqh:84-133`) | PASS | — | no lock needed; also no `#property` multi-process flag |
| R14.2 A long scan cannot silently overlap or queue-storm | `Runtime.mqh:126`, `1175` (`m_lastTimerScan` **written, never read**); no elapsed-time budget in `OnTimer()` (`1162-1176`) | **GAP** | — | **D-12**: a scan slower than `TimerSeconds` does not skip the next timer event; ticks queue behind the scan |
| R14.3 Worst-case per-scan cost is bounded | `Runtime.mqh:293` (7 `CopyRates` × N), `335` (pivot/inducement scan), `340-342` (`PersistMitigations` per OB per scan), `574` (synchronous send), `788-862` (chart redraw) | **PARTIAL** | — | default 16 symbols ⇒ 112 `CopyRates` + 16 detector passes every 5 s, plus chart writes and synchronous order sends on the same thread |
| R14.4 Tick and timer cannot double-process the same bar | `Runtime.mqh:344-349` | PASS | — | |
| R14.5 Unexpected/uncaught failures cannot abort the scan | `Runtime.mqh:1168-1176` (no return-value checks that throw; all early-returns are per symbol); chart prune is throttled (`857-861`) | **PARTIAL** | — | there is no per-symbol error isolation wrapper: a terminal-level failure inside `ProcessSymbol` (e.g. `CopyRates` error) is handled, but no timing/failure telemetry is recorded |

---

## 4. Defect register (lead fixes; this audit is read-only)

Status: **OPEN** (present in the final snapshot) / **FIXED** (was present at the first snapshot,
corrected by concurrent work while the audit ran) / **RESIDUAL** (partially fixed; a smaller defect
remains).

| # | Sev | Status | Defect | Evidence (final snapshot) | Impact / fix direction |
|---|---|---|---|---|---|
| D-1 | **Critical** | **OPEN** | Per-symbol campaign binding is never released when the campaign closes | `Runtime.mqh:415-424` (Type-1 rejected while `ctx.campaignId!=0`), `614` (only writer), `1077` (restore writer), `719-752` (close handling never clears the context); `CampaignRisk.mqh:306-313` sets `CAMP_CLOSED` but keeps the campaign in the store; `grep` finds no `campaignId=0` outside `SymbolContext.mqh:125,154` | After the first campaign on a symbol finishes, every later Type-1 signal on that symbol is rejected forever ("campaign already active on symbol", `REJ_DUPLICATE_SIGNAL`), and `CAMP_CLOSED` still resolves through `GetById`, so stale-campaign scale-ins are still possible. **Fix:** on campaign close (all tickets gone), clear `ctx.campaignId`/`ctx.campaignState`, reset the strategy machines, and gate scale-ins on the campaign's live state rather than on `!=0`. |
| D-2 | **Critical** | **FIXED** | Persisted campaigns were never restored/rebound after a restart → a second campaign could be opened beside a live position (2× the 1 % budget, under-counted portfolio risk) | Fixed at `Runtime.mqh:1034-1087` (rebuild `CCampaignRisk` from `RecoveryManager`, bind `cctx.campaignId`, `EnsureAtLeast`), enabled by `RecoveryManager.mqh:586-595` and `CampaignRisk.mqh:377` | Residual **D-15** below. |
| D-3 | **High** | **RESIDUAL** | Scale-in markers: only Type 2 marks a scale-in; the marker is claimed **before** the order and is never released when the order fails | `Runtime.mqh:557-567` (claim before `ExecuteMarket` at `574`), `RecoveryManager.mqh:896-940` (`SaveScaleInMarker` is idempotent, no delete/release API), `Runtime.mqh:366-374` (Type 3 can also scale in, unmarked) | A failed/requoted scale-in burns its marker, so the same (campaign, key) can never be retried; a Type-3 scale-in has no crash protection at all. **Fix:** claim only on broker confirmation (next to `m_dedup.Register`, `Runtime.mqh:627`), add a release-on-failure path, and use the marker for every scale-in type. |
| D-4 | **High** | **OPEN** | Campaign state machine is bypassed; campaign transitions are unvalidated raw writes | `StateMachine.mqh:134-195` (`CCampaignStateMachine`) has **zero production references**; `Runtime.mqh:653` `m_campRisk.SetState(...)`; `CampaignRisk.mqh:298-305` (no precondition), `318-334` (`BlockScaling` writes state directly) | Spec §8 ("defined precondition, logged, reproducible, testable") is not met for campaigns; illegal transitions (e.g. `CLOSED → PROTECTED`) are possible, which interacts with D-1. **Fix:** route every campaign transition through `CCampaignStateMachine`, log refusals. |
| D-5 | **Medium** | **RESIDUAL** | Strategy state machines are never reset when the campaign closes | `Runtime.mqh:538-555` (fixed: no more `ForceState`, execution only from `RISK_VALIDATION`), but `719-752` never resets the machine and `IEntryStrategy.mqh:101-107` (`ResetForSymbol`) has zero call sites | The machine stays in `STRAT_ACTIVE_CAMPAIGN`, so the next signal is refused by the new gate itself ("signal produced outside RISK_VALIDATION") — another permanent per-symbol freeze, consistent with D-1. **Fix:** call `ResetForSymbol` for all three types in the campaign-close path. |
| D-6 | **High (operational)** | **OPEN** | No symbol-suffix / base-symbol resolution | `SymbolRegistry.mqh:32-54`; `SMC_MultiSymbol_EA.mq5:37`; `Runtime.mqh:956-961`; `grep -i suffix` finds only file extensions | On `XAUUSD.m`-style brokers the default list registers nothing and `OnInit` returns `INIT_FAILED`; with a partly-wrong list the EA silently trades fewer symbols. **Fix:** optional suffix input / base-name resolution + a loud startup validation message. |
| D-7 | **Medium** | **OPEN** | Chart-symbol `_Digits` used to format other symbols' prices | `Runtime.mqh:1146`; `CampaignRisk.mqh:351`; `TradeJournal.mqh:153-155` | Mixed-digit universes persist/journal wrong prices (truncation on the low-digit chart symbol). **Fix:** `SymbolInfoInteger(sym,SYMBOL_DIGITS)` or the campaign's `specs.digits`. |
| D-8 | **Medium** | **OPEN** | Liquidity map silently saturates; no eviction of dead levels | `Runtime.mqh:263` ignores `AddLevel`'s return; `MQL5/Include/SMC/Liquidity/LiquidityEngine.mqh:189-196` returns -1 when full; capacity 256 (`SymbolContext.mqh:158`, `SMC_MAX_LIQUIDITY_LEVELS`); swept/invalidated levels are retained, no `Remove`/`Compact` (verified by grep) | After ≤256 level creations per symbol the liquidity map stops accepting new levels for the rest of the session → stale evidence for Type 1/2/3. **Fix:** compact swept/invalidated levels or expire by age. |
| D-9 | **Low** | **OPEN** | History starvation is silent | `Runtime.mqh:293-300`, `309-313` (no log), `895-917` (dashboard), `SymbolContext.mqh:219-228`, `SymbolRegistry.mqh:210-220` (unused) | Operators cannot tell why a symbol is not trading. **Fix:** log once per symbol on transition into not-ready, and add readiness to the dashboard/`Describe()`. |
| D-10 | **Low** | **OPEN** | Dead code on the multi-symbol path | `Runtime.mqh:776-782` (`ContextForCampaign`), `126/1175` (`m_lastTimerScan`), `287` (`tickDriven`), `SymbolRegistry.mqh:26,49-51,114-118,130-137,140-166,210-220` | Hides the real data path (`ctx.data`), doubles registry memory, misleads maintenance. |
| D-11 | **Low** | **OPEN** | Hardcoded point fallback | `Runtime.mqh:255` | Only reachable with corrupt broker data, but it would apply a 5-digit-FX point to a gold/index symbol (1000× wrong distances). **Fix:** reject instead of guessing. |
| D-12 | **Low** | **OPEN** | No scan budget / timer-overrun control or telemetry | `Runtime.mqh:1162-1176`, `126`, `1175`; per-scan work at `293`, `335`, `340-342`, `788-862` | Slow scans delay tick handling with no record of overrun. **Fix:** record start/end and skip/log when a scan overruns the timer interval. |
| D-13 | **Low** | **OPEN** | `SymbolCount()` vs `GetSymbols()` disagree on whitespace-only tokens | `Config.mqh:178-189` vs `307-322`; used by `Validate()` `Config.mqh:218-221` | Spurious "more symbols than MaxSymbols" for a list that actually fits. |
| D-14 | **Low** | **OPEN** | `ZeroMemory()` on a `CCampaign` class object (dynamic arrays) | `Runtime.mqh:429-430` | MQL5 object internals (array handles) are not meant to be zeroed this way; currently masked by the immediate copy-assignment from `GetById`, but it is undefined-behaviour-adjacent and should be replaced by a normal copy (`CCampaign camp; if(!m_campRisk.GetById(...)) …`). Verify in the tester. |
| D-15 | **Low** | **RESIDUAL of D-2** | A persisted campaign whose symbol is no longer registered is skipped, while its broker position may still be open | `Runtime.mqh:1061-1067` | That position remains unaccounted for in the campaign risk store (portfolio risk under-counts). **Fix:** mark such a symbol/position `RECOVERY_REQUIRED` (the broker position still gets managed by `ManagePositions`). |
| D-16 | **Low** | **OPEN** | Startup `PositionManager::Reconcile` only uses the Type-1 magic | `Runtime.mqh:1090-1094` | Type 2/3 positions are registered lazily one scan later (`PositionManager.mqh:343-350`). **Fix:** reconcile per entry type (3 magics), or let `ManagePositions` be the only entry point. |

### Fixed during this audit (for the record — do not re-report as open)

* **D-2** campaign restore/rebind after restart (`Runtime.mqh:1034-1087`).
* **D-5 (main part)** state forcing removed; execution requires `STRAT_RISK_VALIDATION`
  (`Runtime.mqh:538-555`).
* Also newly added by concurrent phase work (verified, not required by Phase 1E): campaign
  consistency gates (`Runtime.mqh:426-460`), pre-flight portfolio gate (`472-488`), single
  authoritative daily-loss gate (`490-503`), OB-mitigation persistence seam (`Runtime.mqh:57-82`,
  `266-284`, `973-981`), chart rendering throttled per second/hour (`784-862`), realised-P&L feed into
  the daily-loss gate (`Runtime.mqh:737-742`, `754-774`).

---

## 5. What would break with two symbols of different point sizes (explicit answer)

* **Sizing/risk maths: nothing breaks.** Every price distance, stop buffer, stops-level and
  freeze-level comparison is computed from the symbol's own `SSymbolSpecs` (`tickSize`, `point`,
  `digits`, `volumeStep`, `tickValue(Loss)`), never from a pip constant. Proven by RT-002/003/004:
  the same 0.50 price stop sizes **20.00 lots** on a gold-like symbol and **0.02 lots** on an FX-like
  symbol, each with risk exactly at the budget.
* **What does break / is wrong:**
  1. **Journal + persistence price formatting** uses the chart symbol's `_Digits` for all symbols
     (**D-7**) — corrupted records for a mixed-digit universe.
  2. **Spread and slippage limits are one global number expressed in points** (**R12.8**): "50 points"
     is $0.50 on XAUUSD but 5 pips on 5-digit EURUSD; the same configured limit is a different economic
     gate per symbol (not a crash — an operator/risk-posture hazard).
  3. **Liquidity dedupe tolerance** is `InducementEqualityTolerancePoints * point` per symbol
     (`Runtime.mqh:207-209`) — correctly per symbol, *not* a point-size bug.
  4. The hardcoded `0.00001` fallback (**D-11**) would silently apply a 5-digit-FX point to a
     gold/index symbol whose broker data is corrupt (then stop distances are 1000× off).
  5. Everything else (stops level, freeze level, volume min/max/step, tick value, contract size) is per
     symbol and therefore unaffected by the mix.

---

## 6. Unit-test coverage (`MQL5/Tests/Unit/Test_Runtime.mqh`)

Broker-free and deterministic. Every fixture is fabricated in-file: no `SymbolInfo*`,
no `AccountInfo*`, no `CopyRates`, no `OrderCalcProfit` real-symbol path, no file writes, no clock
reads (`TimeCurrent`/`TimeGMT` are not used; instants are built with `StructToTime`).

| Test ID | Subject | Assertions | What is asserted |
|---|---|---|---|
| RT-001 | Symbol isolation | 45 | two `CSymbolContext`s init broker-free; independent M15/M1 buffer objects + symbol binding; mutation of A (liquidity, OB, state machine, setups, campaign id, analysis) leaves B at defaults; B's own mutation survives A's `ResetEngines()` |
| RT-002 | Point/tick size | 17 | same 0.50 **price** distance ⇒ 50 vs 50 000 points, 20.00 vs 0.02 lots, both at exactly the budget; an awkward budget floors (20.66) and never exceeds |
| RT-003 | Volume step | 14 | step 0.01 vs 0.1 on the same 777 budget ⇒ 15.54 vs 15.50 lots; both exact multiples of their own step; risk 777.00 vs 775.00, never above budget; `RoundDownToStep` truncates |
| RT-004 | Digits / precision | 14 | same 50-point stop on 2-digit vs 5-digit symbol ⇒ same 15.54 lots (volume is digits-independent) and survives `NormalizeDouble` at each symbol's digits; 0.001 step honours 100.000 lots; `ShapeOk` accepts/rejects on the step |
| RT-005 | Sessions | 19 | London-only instant allowed, outside-both instant blocked (`SESSION_OFF`), NY-only instant allowed, overlapping windows resolve to London, `UseSessions=false` removes the gate, invalid config fails closed; records the per-symbol-session GAP |
| RT-006 | Missing history | 20 | empty dataset ⇒ `HistoryReady()==false`, all 7 slots named, `ClosedBars` returns 0 and an empty array, no new bar; the reachable Type-2 gate returns `REJ_HISTORY_NOT_READY` with the machine-readable text; the second context is independently not-ready; the campaign binding is untouched |
| RT-007 | Restart / persisted state | 25 | `RestoreCampaign` binds one symbol only, is not duplicated, keeps symbol/budget/state; the second context stays unbound; both state machines refuse skipped states and illegal campaign transitions; records that the runtime wiring is traced, not unit-tested |
| RT-008 | Magic ownership | 22 | base and base+1..3 owned; base+4, base-1, 0, negative, foreign ⇒ not owned; `CPositionManager::OwnsMagic` agrees; `MagicForStrategy` produces exactly the owned partition |
| RT-009 | Symbol list parsing / registry | 14 | `GetSymbols` trims, drops empty tokens, keeps duplicates; the `SymbolCount` whitespace inconsistency is captured; the registry is fail-closed for empty and unresolvable (suffix-less) names; no suffix resolution exists |
| RT-010 | Duplicate-execution key | 14 | identical inputs ⇒ identical key; changing symbol / side / type / structureId / obId / barTime each changes the key; no cross-field collision; a fresh deduper contains nothing |
| — | Runner notes | 7 `t.Info` | explicit statements of what is tester-only / which API is dead |
| **Total** | | **204 assertions** | |

### Not unit-testable without a terminal/broker (honest list; also stated as `t.Info` in the suite)

1. `CExpertRuntime` as a whole — `Init()` needs `SymbolSelect` (registry), `AccountInfoDouble`
   (equity), `FileOpen` (id/dedupe persistence), `HistorySelect` (close P&L) and
   `PositionsTotal`/`PositionSelect*`; `OnTimer`/`OnTick` need real market data. Therefore
   **R6, R7, R8, R10.2–R10.5** are proven by code trace only and must be confirmed in the Strategy
   Tester.
2. `COrderValidator::Validate()` and its private `HistoryFresh()` — need `TERMINAL_CONNECTED`, live
   `Bars(symbol,PERIOD_M1)`, a live tick and `OrderCalcMargin`; the session/spread/history/margin gates
   are therefore only reachable in the tester. The unit test asserts the same fail-closed decision at
   the runtime predicate layer (`HistoryReady`) and at the reachable strategy gate.
3. `CPositionSizer::CalcRiskMoney`'s `OrderCalcProfit` branch — needs a real broker symbol; the tests
   deliberately exercise the deterministic tick-value fallback (what the runtime uses when the broker
   cannot price the trade).
4. `CSymbolRegistry::Init()` — needs the terminal symbol table (no market data); only its fail-closed
   unknown-name behaviour is asserted.
5. `CSMCSignalDeduper::Register()` — writes `MQL5/Files` on every call, so key composition and the pure
   `Contains()` predicate are unit-tested; persistence/restart round-trip is integration-only.
6. `CRecoveryManager`, `CPositionManager`, `CTradeTransactionHandler` broker interactions
   (`ReconcileWithBroker`, `ProtectOrClose`, transaction handling, scale-in marker I/O) — integration
   only; only the pure magic predicate is unit-tested (RT-008).
7. The D-1/D-5 campaign-close reset and D-2 restart rebinding cannot be asserted without broker
   positions/files; RT-007 proves the pure restore API and the audit documents the runtime wiring.

---

## 7. Recommended fix order (for the lead)

1. **D-1** (critical): release the per-symbol campaign binding and reset the strategy machines when
   all tickets of a campaign are gone; gate scale-ins on the campaign's live state. This is the last
   defect that can freeze a symbol or keep dead campaigns alive.
2. **D-3 residual + D-4**: claim scale-in markers on broker confirmation (with a release path) for
   every scale-in type, and route campaign transitions through `CCampaignStateMachine`.
3. **D-6, D-7, D-12** (operational): suffix handling or explicit startup validation, per-symbol
   `digits` in journal/persistence, scan-budget/overrun telemetry.
4. **D-8, D-9, D-14, D-15, D-16**: liquidity eviction, history-starvation logging, `ZeroMemory` on
   `CCampaign`, recovery for unregistered persisted symbols, per-type startup reconcile.
5. **D-10, D-11, D-13** (hygiene): remove the dead registry data layer/helpers, reject instead of the
   `0.00001` guess, unify `SymbolCount()` with `GetSymbols()`.

---

## Appendix A — reproduction / verification commands

```bash
cd /Users/aungkyaw/workspace/trade

# compile the new suite (phase verification) and the production runtime (read-only probe)
./tools/check_module.sh ../Tests/Unit/Test_Runtime.mqh
./tools/check_module.sh SMC/Expert/Runtime.mqh

# D-1: the only ctx.campaignId writers, and no reset anywhere
grep -rn "campaignId=" MQL5/Include/SMC/ MQL5/Experts/SMC/

# D-2 (now fixed): persisted campaigns are restored into the risk engine
grep -rn "RestoreCampaign\|GetCampaignAt\|cctx.campaignId" MQL5/Include/SMC/Expert/Runtime.mqh

# D-3: scale-in marker call sites (only the Type-2 claim before execution)
grep -rn "ScaleInMarker" MQL5/Include/SMC/Expert MQL5/Include/SMC/Strategies

# D-4: the campaign state machine is never instantiated in production
grep -rn "CCampaignStateMachine" MQL5/ | grep -v "StateMachine.mqh\|Tests/Unit"

# D-5 residual: the per-strategy reset hook is never called
grep -rn "ResetForSymbol" MQL5/Include/SMC/Expert MQL5/Include/SMC/Strategies

# D-10: registry duplicate data layer / market-open helpers are dead
grep -rn "\.UpdateAllData()\|\.DataAt(\|\.IsMarketOpen(\|\.IsTradeModeAllowed(\|\.CanTradeSide(\|\.DescribeAll(" MQL5/

# D-11: hardcoded price literals on the runtime/risk/exec path (only Runtime.mqh:255)
grep -rnE "\b0\.00001\b|\b0\.0001\b|\b100000\b|\b0\.01\b" \
  MQL5/Include/SMC/Expert MQL5/Include/SMC/Risk MQL5/Include/SMC/Execution \
  MQL5/Include/SMC/Strategies MQL5/Include/SMC/Market

# D-7: chart-symbol _Digits used for other symbols
grep -rn "_Digits" MQL5/Include/SMC/Expert MQL5/Include/SMC/Risk MQL5/Include/SMC/Analytics

# D-6: no symbol-suffix/base-name resolution exists
grep -rni "suffix" MQL5/Include/SMC/ MQL5/Experts/SMC/
```
