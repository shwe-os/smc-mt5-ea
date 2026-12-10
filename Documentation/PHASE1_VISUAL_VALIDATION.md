# Phase 1D — Visual Chart Validation Readiness

**Project:** SMC Multi-Symbol EA · **Phase:** 1D (visual validation readiness)
**Date:** 2026-12-10 · **MT5 build:** 6380 · **Host:** macOS + Wine 11.7 (headless)
**Author scope:** `MQL5/Include/SMC/UI/ChartStyles.mqh` (new),
`MQL5/Include/SMC/UI/ChartObjects.mqh` (extended, existing signatures preserved),
`MQL5/Tests/Unit/Test_Visual.mqh` (new), this document.

> ## ⚠️ VISUAL VERIFICATION STATUS: **NOT DONE**
>
> **Visual verification of the rendered chart has NOT been performed.**
> This environment is **headless** (no interactive chart surface, no GUI
> terminal session). `ObjectCreate()`/`ObjectSet*()` only produce pixels on a
> live, interactive chart, and this phase explicitly forbids launching
> `terminal64.exe` or the Strategy Tester.
>
> What WAS done here instead:
> 1. the full rendering code was **implemented and compiled** (0 errors,
>    0 warnings on every affected module, including the whole EA);
> 2. the pure logic that *guarantees* each visual requirement was extracted
>    into `ChartStyles.mqh` and covered by **129 compiled assertions** in
>    `Test_Visual.mqh` (assertions are compiled, **not executed** here);
> 3. the human checklist in §8 is the exact procedure that must be walked on a
>    desktop terminal to close this item.
>
> **No claim is made that the chart "looks correct".** Only that the style /
> naming / confirmation-gate contract is implemented and compile-verified.

**Constraints honoured in this phase (confirmed):**
- No confirmed mechanical rule changed. No rule constants, no detection logic,
  no engine file touched.
- Live trading not enabled. Type 3 not enabled.
- `MQL5/Include/SMC/Expert/Runtime.mqh` **not modified**. The exact wiring the
  lead must add is reported in §7 (and it was compile-probed against the real
  `Runtime.mqh`/context APIs).
- No existing public method signature in `MQL5/Include/SMC/UI/*` was changed;
  methods were only **added** (plus private helpers changed freely).

---

## 1. What is rendered

| # | Element | Object kind | Geometries | Drawn only when | Source method |
|---|---------|-------------|-----------|-----------------|---------------|
| 1 | H4 external structure levels | `STL` | trend segment | level price > 0 | `DrawStructureLevel()` |
| 2 | M15 internal structure levels | `STL` | trend segment | level price > 0 | `DrawStructureLevel()` |
| 3 | BOS | `BRK` + `BLB` | segment + text label | **`viaClose==true` and `type==BREAK_BOS`** | `DrawStructureBreak()` |
| 4 | CHoCH | `BRK` + `BLB` | segment + text label | **`viaClose==true` and `type==BREAK_CHOCH`** | `DrawStructureBreak()` |
| 5 | Liquidity levels | `LIQ` | horizontal line | price > 0 | `DrawLiquidityLevel()` |
| 6 | Confirmed sweeps | `SWL`+`SWP`+`SWK` | level line + wick arrow + connector | `SmcSweepDrawable()` accepts | `DrawSweepResult()` / `DrawConfirmedSweep()` |
| 7 | H4/H1 POIs | `POI` | rectangle | upper > lower | `DrawPoi()` |
| 8 | M15 order blocks | `OB` | rectangle | high > low | `DrawOrderBlockZone(..., TF_SETUP)` |
| 9 | M1 execution OBs | `OB` | rectangle, **EXEC token set** | high > low | `DrawOrderBlockZone(..., TF_EXEC)` |
| 10 | FVG zones | `FVG` | rectangle | upper > lower | `DrawFvgZone()` |
| 11 | Entry zones | `ENT` | rectangle | entryPrice > 0 | `DrawEntryPlan()` |
| 12 | Stop-loss / target references | `SL`, `TP` | horizontal lines (with price text) | price > 0 | `DrawEntryPlan()` |

The renderer **draws what the engines already decided** — it never detects,
never decides, and never reads market data.

---

## 2. Style legend (the tokens live in `ChartStyles.mqh`)

Colours are RGB(C'…'). "w" = line width; fill = rectangle filled.

### 2.1 Market structure (requirement: external ≠ internal at a glance)

| Element | Colour | Line style | Width | Fill |
|---|---|---|---|---|
| External structure up (H4) | C'0,150,136' teal | **solid** | **2** | no |
| External structure down (H4) | C'214,93,63' rust | **solid** | **2** | no |
| Internal structure up (M15) | C'120,170,160' muted teal | **dotted** | **1** | no |
| Internal structure down (M15) | C'180,140,125' muted rust | **dotted** | **1** | no |
| External structure level | C'0,150,136' | solid | 1 | no |
| Internal structure level | C'150,150,150' | dotted | 1 | no |
| Broken structure level | C'85,85,85' | dotted | 1 | no |
| BOS (external) | C'0,200,180' bright cyan | solid | 2 | no |
| BOS (internal) | C'0,200,180' | dotted | 1 | no |
| CHoCH (external) | C'235,150,50' amber | dashed | 2 | no |
| CHoCH (internal) | C'235,150,50' | dotted | 1 | no |
| Break label text | C'210,210,210' | — | — | — |

**Scope is pre-attentive:** solid/wide/saturated = H4 external; dotted/thin/muted
= M15 internal. The difference survives at a glance, before any label is read.

### 2.2 Order blocks (requirement: fresh must look alive, mitigated must never)

| State | Colour | Line style | Width | Fill | Label |
|---|---|---|---|---|---|
| `OB_FRESH` | C'30,120,200' dodger blue | **solid** | **2** | **YES** | `OB FRESH` |
| `OB_VALIDATED` | C'70,120,165' steel | solid | 1 | YES | `OB VALIDATED` |
| `OB_CANDIDATE` | C'120,120,120' grey | dotted | 1 | no | `OB CANDIDATE` |
| `OB_MITIGATED` | C'95,95,95' dim | **dash-dot** | 1 | **no** | `OB MITIGATED` |
| `OB_INVALIDATED` | C'70,70,70' | dashed | 1 | no | `OB INVALIDATED` |
| `OB_EXPIRED` | C'55,55,55' | dash-dot-dot | 1 | no | `OB EXPIRED` |
| `EXEC OB_FRESH` (M1) | C'0,190,210' cyan | **solid** | **3** | YES | `EXEC OB FRESH` |
| `EXEC OB_VALIDATED` (M1) | C'60,150,170' | solid | **2** | YES | `EXEC OB VALIDATED` |
| `EXEC OB_MITIGATED` (M1) | C'105,105,105' | dash-dot | 1 | no | `EXEC OB MITIGATED` |

Fresh and mitigated differ on **three independent axes** (colour, line style,
fill), so they cannot be aliased by a colour-blind palette either. M1 execution
OBs are additionally brighter (cyan family) and wider than M15 setup OBs, and
are labelled `EXEC OB …`.

### 2.3 Fair value gaps

| Variant | Colour | Line style | Fill |
|---|---|---|---|
| Bullish open | C'60,160,120' | solid | YES |
| Bearish open | C'190,90,80' | solid | YES |
| Bullish filled | C'90,105,95' | dotted | no |
| Bearish filled | C'115,90,85' | dotted | no |

### 2.4 Liquidity (colour per `ENUM_LIQUIDITY_KIND`, emphasis per state)

Kind colour (full mode) — warm = highs, cool = lows, magenta/violet = engineered:

| Kind | Colour |
|---|---|
| `LIQ_PREVIOUS_HIGH` | C'200,120,80' |
| `LIQ_PREVIOUS_LOW` | C'80,140,190' |
| `LIQ_EQUAL_HIGHS` | C'190,100,150' |
| `LIQ_EQUAL_LOWS` | C'140,100,190' |
| `LIQ_SESSION_HIGH` | C'190,160,70' |
| `LIQ_SESSION_LOW` | C'90,160,150' |
| `LIQ_DAILY_HIGH` | C'200,140,60' |
| `LIQ_DAILY_LOW` | C'70,130,180' |
| `LIQ_SWING_HIGH` | C'150,120,90' |
| `LIQ_SWING_LOW` | C'90,120,150' |
| `LIQ_INDUCEMENT_HIGH` | C'190,90,110' |
| `LIQ_INDUCEMENT_LOW` | C'110,150,80' |

State treatment (overrides the colour when the level is dead):

| State | Treatment |
|---|---|
| `IDENTIFIED` | kind colour, **dotted**, w1 (restrained) |
| `APPROACHED` | kind colour, **solid**, w2 (pre-attentive: price is coming) |
| `SWEPT` | C'100,100,100' grey, dash-dot, w1 (dead) |
| `INVALIDATED` | C'70,70,70' dark grey, dashed, w1 (dead) |
| `UNIDENTIFIED` | C'120,120,120', dotted, w1 |

HLine objects carry the text `KIND STATE` (e.g. `DAILY_HIGH APPROACHED`) so the
kind is readable without hovering.

### 2.5 Confirmed sweeps (the swept level must be identifiable)

A confirmed sweep is drawn as a three-part group sharing the same
`symbol/timeframe/id` (only the kind differs, so the names never collide):

| Part | Kind | Style | Meaning |
|---|---|---|---|
| Swept level | `SWL` | C'170,165,90' dashed w1, text `SWEPT LVL <TF>` | the level that was taken out |
| Wick marker | `SWP` | bullish C'0,200,120' arrow 233 (up); bearish C'230,80,70' arrow 234 (down) | the wick that did the sweeping |
| Connector | `SWK` | same colour, dotted w1, vertical level→wick | proves which level the wick belongs to |

`DrawSweepResult()` returns false and draws **nothing** unless
`SmcSweepDrawable(confirmed, bullish, bearish, levelPrice, extremePrice)` is
true: unconfirmed sweeps, direction-less sweeps and sweeps with an unknown
level/wick are impossible to draw.

### 2.6 POIs, entry plan

| Element | Colour | Line style | Fill |
|---|---|---|---|
| POI HTF (H4/H1) active | C'70,110,150' | solid | no |
| POI HTF inactive | C'65,90,110' | dotted | no |
| POI setup (M15) active | C'110,140,90' | solid | no |
| POI setup inactive | C'85,95,85' | dotted | no |
| Entry zone (`ENT`) | C'0,170,200' | solid w2 | **YES** |
| Stop-loss (`SL`) | C'210,80,70' | dash-dot w2 | no |
| Target (`TP`) | C'60,190,110' | dash-dot w2 | no |

`SL`/`TP` HLine text is `SL <price>` / `TP <price>`; the entry box label is
`ENTRY BUY` / `ENTRY SELL`.

### 2.7 Compact mode (`SetCompactMode(true)`)

Compact mode keeps every safety-critical distinction and reduces the ink:

| Aspect | Full mode | Compact mode |
|---|---|---|
| Every width | 1–3 | **capped at 1** |
| Every fill | fresh OB / FVG open / entry box filled | **no fills at all** |
| Liquidity kind palette | 12 distinct colours | **3 classes** (high-side / low-side / engineered) |
| POI HTF vs setup palette | 4 colours | 1 muted POI colour (timeframe still in the label + name) |
| Fresh vs mitigated OB | blue solid filled vs grey dash-dot outline | **still distinct**: C'65,105,150' solid vs C'90,90,90' dash-dot |
| External vs internal structure | solid w2 vs dotted w1 | **still distinct**: C'95,120,115' solid w1 vs C'100,100,100' dotted w1 |

Labels are still emitted in compact mode (they are cheap and unambiguous).

---

## 3. Object naming scheme (uniqueness guarantee)

```
SMC_<KIND>_<SYMBOL>_<TF>_<ID>
```

- `KIND` ∈ {`OB`, `FVG`, `LIQ`, `SWP`, `SWL`, `SWK`, `STL`, `BRK`, `BLB`,
  `POI`, `ENT`, `SL`, `TP`}
- `SYMBOL` = uppercased, every non `[A-Z0-9]` character replaced by `_`
  (`eurusd.a` → `EURUSD_A`; empty → `NOSYM`)
- `TF` = `M1 M2 M3 M4 M5 M6 M10 M12 M15 M20 M30 H1 H2 H3 H4 H6 H8 H12 D1 W1 MN1`
- `ID` = decimal `SMCId`

Examples:

```
SMC_OB_EURUSD_M15_42        order block 42 on EURUSD M15
SMC_OB_XAUUSD_M1_42         same id, other symbol   -> different object
SMC_OB_EURUSD_H4_42         same id, other timeframe -> different object
SMC_SWL_EURUSD_M15_9        swept-level line of sweep 9
SMC_SWP_EURUSD_M15_9        wick marker of sweep 9
SMC_SWK_EURUSD_M15_9        connector of sweep 9
SMC_ENT_EURUSD_M15_5        entry box of plan 5
SMC_SL_EURUSD_M15_5         stop-loss line of plan 5
```

Because the **symbol and timeframe are part of the name**, the same engine id
on two symbols/timeframes can never collide. Because `id` is the last token,
names stay unambiguous even when a broker symbol itself contains `_`.

Pure helpers (all in `ChartStyles.mqh`, no chart calls):

```mql5
string SmcObjectName(kind, symbol, tf, id);
string SmcSanitizeSymbol(symbol);
string SmcTimeframeName(tf);
bool   SmcIsOwnObjectName(name);      // ownership predicate
bool   SmcNameHasSymbol(name, symbol);
int    SmcSelectOwnNames(names[], out[]);   // stale-removal predicate
uint   SmcNameHash(name);             // FNV-1a, cache index
```

**Ownership:** `RemoveAll()`/`RemoveStale()`/`RemoveForSymbol()` delete only
names accepted by `SmcIsOwnObjectName()`. `SMC_DASH_*` (the dashboard) is
deliberately **not** a chart-object family, so the renderer can never delete the
dashboard or a foreign indicator/user drawing.

---

## 4. Confirmation gates (mechanical rules untouched)

| Gate | Rule | Enforced by |
|---|---|---|
| BOS/CHoCH | drawable only when `viaClose==true` **and** `type ∈ {BOS, CHoCH}` | `SmcBreakDrawable()` — called first inside `DrawStructureBreak()`; a refused break performs **no chart I/O** and creates **no tracked object** |
| Sweep | drawable only when `confirmed` **and** exactly a bullish/bearish direction **and** `levelPrice>0` **and** `extremePrice>0` | `SmcSweepDrawable()` |
| Mitigated OB | still drawn (spec §1.4 keeps it visible) but only as faded outline — never filled, never solid | `SmcOrderBlockStyle()` |

No detection logic was changed; these are presentation gates that make the
spec's close-confirmation requirement impossible to violate *visually*.

---

## 5. Idempotency, ownership and performance

### 5.1 Idempotency

Every draw method is create-or-maintain on a **deterministic name**. Re-issuing
the same draw request:

- reuses the same object (never creates a duplicate),
- skips the chart write when the style signature, text **and** geometry are
  unchanged (`m_sig`, `m_text`, `m_geo1/2`, `m_gp1/2` caches),
- returns without any `ObjectSet*/ObjectMove` traffic in the steady state.

Counters `Applied()` / `Skipped()` expose how many style writes were performed
vs avoided; `ResetCounters()` resets them.

### 5.2 Tracked-object set + hash index

The renderer keeps a tracked set of exactly the objects it created, indexed by
FNV-1a name hash with chaining (open-address buckets, 50 % load factor, ×4
growth). Lookup/insert is **O(1) average**. No `ObjectsTotal()` scan occurs in
any draw path.

### 5.3 Complexity per public method

| Method | Chart objects touched | Complexity |
|---|---|---|
| `Init()` | chart-wide sweep, once | **O(objects on chart)** — init only |
| `DrawStructureLevel()` | 1 (`STL`) | **O(1)** avg |
| `DrawStructureBreak()` | ≤2 (`BRK`,`BLB`) | **O(1)** avg |
| `DrawLiquidityLevel()` / `DrawLiquidity()` | 1 (`LIQ`) | **O(1)** avg |
| `DrawSweepResult()` | ≤3 (`SWL`,`SWP`,`SWK`) | **O(1)** avg |
| `DrawConfirmedSweep()` | ≤3 (delegates) | **O(1)** avg |
| `DrawSweepMarker()` | 1 (`SWP`) | **O(1)** avg |
| `DrawOrderBlock*()` | 1 (`OB`) | **O(1)** avg |
| `DrawFvg*()` | 1 (`FVG`) | **O(1)** avg |
| `DrawPoi()` | 1 (`POI`) | **O(1)** avg |
| `DrawEntryPlan()` | ≤3 (`ENT`,`SL`,`TP`) | **O(1)** avg |
| `RemoveStale()` | only stale elements | **O(tracked)** — housekeeping pass |
| `RemoveForSymbol()` | that symbol's elements | **O(tracked)** — symbol removal only |
| `RemoveAll()` / `Destroy()` | chart-wide sweep | **O(objects on chart)** — deinit only |
| `Tracked()`/`Applied()`/`Skipped()` | 0 | **O(1)** |

**Redraw policy:** drawing the *in-memory* element set costs one hash lookup per
element (O(N) comparisons) but the number of *chart-modifying* calls is
**O(changed)**. A timer tick that re-issues 60 unchanged elements writes zero
pixels' worth of object properties; only elements whose state/geometry changed
cause chart traffic.

**Not done automatically:** `RemoveStale()` is not on a timer inside this
module (it must not be called on every tick). The Runtime must schedule it, e.g.
once per H1 bar close with `olderThan = TimeCurrent()-3600` (see §7).

---

## 6. Test coverage (`MQL5/Tests/Unit/Test_Visual.mqh`)

Entry point: `void RunVisualTests(CSMCTestRunner &t)`.

**129 assertions** across 9 suites — **compiled, not executed** in this
environment (see banner). They assert the pure contract, not pixels:

| ID range | What is asserted |
|---|---|
| `VIS-001..` (14) | namespacing, uniqueness across symbol/tf/id/kind, sanitisation, same-triple idempotency, exact symbol attribution |
| `VIS-002..` (17) | fresh vs mitigated differ in colour **and** line style **and** fill; all 6 OB states distinct; M1 exec OB distinguishable; labels |
| `VIS-003..` (14) | external vs internal structure differ in colour/style/width (levels, levels-broken, breaks); BOS≠CHoCH; exact labels |
| `VIS-004..` (10) | `viaClose==false` refused by pure predicate **and** by `DrawStructureBreak()` with zero tracked objects; untyped refused |
| `VIS-005..` (8) | FVG bull/bear/filled: 3- and 4-way distinct styles, fill differs, exact labels |
| `VIS-006..` (7) | style-cache predicate: repeat draw = cache hit; state change = redraw; text change = redraw; geometry-only ≠ style change; compact toggle = redraw |
| `VIS-007..` (17) | stale-removal predicate picks only namespaced names from a mixed list (incl. `SMC_DASH_*`, foreign indicator, user drawing, empty); `RemoveStale()` on empty set; tf tokens |
| `VIS-008..` (12) | compact mode caps widths, removes fills, collapses 12 liquidity colours → 3, but preserves fresh/mitigated and external/internal distinctions |
| `VIS-009..` (30) | liquidity kind×state styles, sweep gate, sweep tokens/arrows, POI HTF/setup active/inactive, plan entry/stop/target distinct + labels, plan name collisions |

> **These assertions have not been run.** They were compile-verified only. The
> lead adds `RunVisualTests(t)` to `SMC_UnitTestRunner.mq5`; execution then
> happens wherever the suite is executed (tester/terminal). No result is claimed
> here.

Note: `ObjectCreate()` needs a live chart, so the tests never assert pixels.
The only renderer instances the tests touch are exercised in the *refusal*
paths, which return before any chart I/O (`DrawStructureBreak` with
`viaClose=false`, `DrawSweepResult` with `confirmed=false`), proving the gate
runs first.

---

## 7. Runtime wiring gap — audit + exact call sites for the lead

### 7.1 Current state (audit)

`MQL5/Include/SMC/Expert/Runtime.mqh` includes the renderer and owns an
instance, but **never draws anything**:

| Location (current file) | Code | Assessment |
|---|---|---|
| include block | `#include <SMC/UI/ChartObjects.mqh>` | ✅ |
| member list | `CChartObjects m_objects;` | ✅ |
| `Init()` | `m_objects.Init(GetPointer(m_cfg),GetPointer(m_log));` | ✅ lifecycle |
| `Deinit()` | `m_objects.Destroy();` | ✅ teardown |
| whole file | **no `m_objects.Draw*()` call at all** | ❌ renderer is dead code |

Consequences today: with `InpEnableChartObjects=true` the chart shows **nothing**
from this EA; `RemoveAll()` runs at init/deinit only; compact mode, stale
removal and the entry-plan overlay are never invoked. The dashboard (text panel)
is the only UI that is actually wired (`UpdateDashboard()` from `OnTick()` and
`OnTimer()`).

**Important multi-symbol constraint:** an MT5 EA runs on **one chart**, and one
chart has **one price scale**. Drawing XAUUSD zones (prices ≈ 2000) on an
EURUSD chart (prices ≈ 1.1) would place them far off-screen. The wiring below
therefore renders **only the context whose symbol equals the chart symbol**
(`_Symbol`). Per-symbol visual review needs one chart per symbol.

### 7.2 Exact additions (compile-verified proposal)

The block below was **compile-probed** against the real `Runtime.mqh`,
`SymbolContext`, `StructureExternal/Internal`, `CLiquidityEngine`,
`COrderBlockManager`, `CPOIManager` and `CChartObjects` APIs: **0 errors,
0 warnings**. It is a proposal — the lead owns `Runtime.mqh` and must apply it.

**Step 1 — private member** (next to `m_lastTimerScan` / `m_lastError`):

```mql5
   datetime                m_lastChartRedraw;      // throttle: once per second
   datetime                m_lastChartPrune;       // throttle: RemoveStale cadence
```

Initialise both to `0` in the constructor (or in `Init()`).

**Step 2 — private method** (place after `UpdateDashboard()`):

```mql5
   //--- chart rendering ---------------------------------------------
   //  Draws the chart's OWN symbol only: one MT5 chart has one price scale,
   //  so foreign-symbol zones would be off-screen. O(1) per element; every
   //  call is idempotent and issues zero chart traffic when nothing changed.
   void UpdateChartObjects()
     {
      if(!m_objects.Enabled()) return;
      int idx=m_reg.IndexOf(_Symbol);
      if(idx<0) return;
      CSymbolContext *ctx=ContextAt(idx);
      if(ctx==NULL || ctx.blacklisted || !ctx.analysis.valid) return;

      const string sym=ctx.symbol;

      //--- 1) H4 external structure: recent confirmed breaks + live levels
      SStructureBreak brk;
      int nb=ctx.external.BreakCount();
      for(int i=nb-1; i>=0 && i>=nb-12; i--)
         if(ctx.external.GetBreak(i,brk))
            m_objects.DrawStructureBreak(brk,sym,TF_EXTERNAL);

      SStructureLevel lv;
      int nl=ctx.external.LevelCount();
      for(int i=nl-1; i>=0 && i>=nl-12; i--)
         if(ctx.external.GetLevel(i,lv) && !lv.broken)
            m_objects.DrawStructureLevel(lv,sym,TF_EXTERNAL);

      //--- 2) M15 internal structure: confirmed breaks + live levels
      int ni=ctx.internal.BreakCount();
      for(int i=ni-1; i>=0 && i>=ni-12; i--)
         if(ctx.internal.GetBreak(i,brk))
            m_objects.DrawStructureBreak(brk,sym,TF_SETUP);

      int nil=ctx.internal.LevelCount();
      for(int i=nil-1; i>=0 && i>=nil-12; i--)
         if(ctx.internal.GetLevel(i,lv) && !lv.broken)
            m_objects.DrawStructureLevel(lv,sym,TF_SETUP);

      //--- 3) liquidity levels (kind + state) + confirmed sweep pairs
      SLiquidityLevel q;
      int nq=ctx.liquidity.Count();
      for(int i=0; i<nq; i++)
        {
         if(!ctx.liquidity.Get(i,q)) continue;
         m_objects.DrawLiquidityLevel(q.id,sym,TF_SETUP,q.price,q.kind,q.state);
         if(q.state==LIQ_STATE_SWEPT)
            m_objects.DrawConfirmedSweep(q.id,sym,TF_SETUP,q);
        }

      //--- 4) M15 setup OBs and M1 execution OBs (distinct token sets)
      SOrderBlock ob;
      int n15=ctx.m15Blocks.Count();
      for(int i=0; i<n15; i++)
         if(ctx.m15Blocks.Get(i,ob))
            m_objects.DrawOrderBlockZone(ob,sym,TF_SETUP);

      int nm1=ctx.m1Blocks.Count();
      for(int i=0; i<nm1; i++)
         if(ctx.m1Blocks.Get(i,ob))
            m_objects.DrawOrderBlockZone(ob,sym,TF_EXEC);

      //--- 5) POIs (HTF vs setup are styled differently)
      SPOI poi;
      int np=ctx.pois.Count();
      for(int i=0; i<np; i++)
         if(ctx.pois.Get(i,poi))
            m_objects.DrawPoi(poi,sym);

      //--- 6) housekeeping: stale SMC_* objects only, once per H1 bar
      if(m_lastChartPrune==0 || TimeCurrent()-m_lastChartPrune>=3600)
        {
         m_objects.RemoveStale(TimeCurrent()-3600);
         m_lastChartPrune=TimeCurrent();
        }
     }
```

**Step 3 — call it from both event handlers** (throttled in `OnTick`; the
renderer itself is idempotent, but the throttle avoids even the O(N) hash
lookups multiple times per second):

```mql5
   void OnTick()
     {
      if(!m_ready) return;
      string sym=_Symbol;
      int idx=m_reg.IndexOf(sym);
      if(idx>=0) ProcessSymbol(idx,true);
      ManagePositions();
      UpdateDashboard();
      if(TimeCurrent()!=m_lastChartRedraw)          // at most once per second
        {
         UpdateChartObjects();
         m_lastChartRedraw=TimeCurrent();
        }
     }

   void OnTimer()
     {
      ...existing body...
      UpdateDashboard();
      UpdateChartObjects();
      m_lastTimerScan=TimeCurrent();
     }
```

**Step 4 — optional entry-plan overlay in `HandleSignal()`** (right after
`m_risk.BuildPlan(...)` succeeds, before broker validation, so the trader sees
the intended plan). `SRiskPlan` is already local there:

```mql5
      //--- show the planned entry / stop / target on the chart
      m_objects.DrawEntryPlan((SMCId)m_signalsEvaluated,ctx.symbol,TF_SETUP,plan);
```

`m_signalsEvaluated` is monotonic within a run and unique per evaluated signal,
so plan objects never collide and are replaced on the next signal. (If the lead
prefers a stable id, use the campaign id for a live campaign and the signal
counter otherwise.)

**Step 5 — compact mode (no Config.mqh change needed):** compact mode can be
switched at runtime, e.g. from an optional new input the lead owns:

```mql5
      m_objects.SetCompactMode(false);   // or an InpChartCompact input
```

**Not wired / deliberately out of scope:** FVG rendering. `DrawFvgZone()` exists
and is tested, but `CSymbolContext` has no FVG store today (only
`SOrderBlock.linkedFvgId`), so there is nothing for Runtime to iterate. Wiring
FVGs requires the lead to expose the detector's output; that is a Phase-2
decision, not a UI change.

**Also reported (not changed):** `FVGDetector`/`SOrderBlock` linkage is present,
but `DrawFvgZone()` is currently only reachable from custom code. No live
trading, Type 3 or detection behaviour is affected by the wiring above.

---

## 8. Visual-validation checklist (human, on a real desktop chart)

Do not tick a box because the code exists — tick it because you *saw* it.
Record date / MT5 build / symbol / screenshots next to each row.

### Structure & confirmation
- [ ] H4 external structure lines are **solid, wide, saturated**; M15 internal structure lines are **dotted, thin, muted**. Distinguishable without reading any label, at default zoom.
- [ ] BOS labels appear **only** on candles that **closed** beyond the level. Deliberately find a **wick-only** penetration in history: there is **no** BOS/CHoCH label there.
- [ ] CHoCH is visually distinct from BOS (colour **and** line style) and still only appears on a close-confirmed break.
- [ ] A structural level that has been broken turns faded/dotted; an unbroken live level does not.
- [ ] Break labels include the timeframe (`BOS H4`, `CHoCH M15`).

### Liquidity & sweeps
- [ ] Liquidity lines show their kind in the line text (`DAILY_HIGH …`, `EQUAL_LOWS …`); different kinds are visibly different colours (warm = highs, cool = lows).
- [ ] An approached level becomes emphasised (solid/wider); identified levels stay dotted.
- [ ] A swept level turns grey/dash-dot and **never** looks live. Zoom in: the sweep has **a line exactly at the swept level**, an **arrow at the wick extreme**, and a **dotted connector** between them.
- [ ] Sweep arrows point the right way (bullish = up arrow below the wick; bearish = down arrow above) and sit at the wick, not at the close.

### Zones
- [ ] H4/H1 POI rectangles are quietly tinted and clearly different from M15 POI rectangles.
- [ ] M15 order blocks: fresh = filled solid blue; validated = filled steel; candidate = dotted grey outline.
- [ ] M1 execution OBs are visibly brighter/wider than their M15 counterparts and labelled `EXEC OB …` — you cannot confuse an M1 execution OB with an M15 setup OB.
- [ ] FVG bullish vs bearish are clearly different colours; an open FVG is filled, a filled FVG becomes dotted outline.
- [ ] **Fresh → mitigated transition:** note a fresh OB, wait for price to wick into it. The OB must change to grey outline (dash-dot, unfilled) and the label must read `OB MITIGATED`. It must **never** still look filled/solid afterwards.
- [ ] No OB is ever simultaneously drawn both filled and mitigated (stale duplicate check).

### Entry plan
- [ ] A plan renders an entry box plus SL and TP horizontal lines, with `SL <price>` / `TP <price>` text matching the planned values.
- [ ] The entry box does not obscure the candles (it is a thin band; if it does, switch on compact mode and re-check).

### Idempotency / stability / performance
- [ ] Leave the EA running for **at least 10 timer ticks** (`InpTimerSeconds`, 5 s → ~50 s) and confirm in *Object List* that the number of `SMC_*` objects is **stable** (no duplicates growing). Optionally compare `CChartObjects::Tracked()` in the log.
- [ ] Scroll/zoom the chart continuously while ticks arrive: stays responsive, no growing lag, no flicker.
- [ ] Restart the EA (remove + reattach): old `SMC_*` objects are removed, then redrawn — no duplicates, no orphans.
- [ ] Detach the EA: **zero** `SMC_*` objects remain, and all foreign objects (indicators, manual trendlines, dashboard `SMC_DASH_*`) are intact.
- [ ] Run on two charts/symbols: object names contain symbol+timeframe (open Object List) and no name collides; zone objects from symbol A never appear on symbol B's chart.
- [ ] Turn `InpEnableChartObjects=false`: no chart objects are created at all; dashboard still updates.
- [ ] Compact mode ON: no fills, hairline widths, muted palette — but fresh vs mitigated OB and H4 vs M15 structure remain distinguishable.
- [ ] Object count stays well below the documented cap (4096 tracked objects); if it approaches it, verify `RemoveStale` housekeeping is pruning.
- [ ] EA log shows no `object already exists` / chart-object errors, and CPU load is not raised noticeably by rendering.

### Record
| Checklist row | Result | Date | Build | Symbol/TF | Screenshot |
|---|---|---|---|---|---|
| … | PASS / FAIL | | | | |

---

## 9. Exact steps to complete visual verification on a desktop terminal

Prerequisites: an interactive desktop session on Windows (or macOS with the MT5
GUI) — **not** this headless environment. Do **not** run the Strategy Tester for
this step; visual verification needs a live chart.

1. Install/launch MT5 build 6380 with a GUI and log into a **demo** account.
   Keep **Algo Trading disabled** (`EnableTrading=false` in the EA inputs) —
   the visual review must not place orders.
2. Sync the code: `./tools/mql_sync.sh` (or copy the repo's `MQL5/` tree into
   the terminal's `MQL5/` data folder).
3. In MetaEditor open `MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5` and compile
   (F7). Expect **0 errors, 0 warnings**.
4. Set chart history: *Tools ▸ Options ▸ Charts ▸ Max bars in chart = 0
   (unlimited)*; open **EURUSD, M15** with at least ~3000 closed M15 bars and
   ~500 H4 bars (scroll left / *Home* until H4 data loads).
5. Attach the EA to the EURUSD M15 chart with:
   `InpEnableChartObjects=true`, `InpEnableDashboard=true`,
   `InpEnableTrading=false`, `InpTimerSeconds=5`.
6. Wait until at least one M15 bar and one H4 bar have closed (the renderer
   only draws after `analysis.valid`).
7. Walk **every** item in the §8 checklist. For each row capture a screenshot
   (chart + Object List where relevant) and record PASS/FAIL.
8. For the **wick-gate** row: find a historical wick-only penetration of a
   structure level on M15. Confirm there is **no** BOS/CHoCH label at that bar.
   Then find a close-confirmed break and confirm the label exists. Screenshot
   both.
9. For the **fresh→mitigated** row: identify a fresh OB (filled blue,
   `OB FRESH`), wait for a wick to enter it, and screenshot before/after. The
   label must read `OB MITIGATED` and the box must be grey/dash-dot/unfilled.
10. For the **idempotency** row: open *Charts ▸ Object List*, note the object
    count, wait 10 timer ticks (~50 s), confirm the count is unchanged and no
    name appears twice.
11. For the **foreign-object** row: add a manual trendline and an indicator to
    the chart, detach the EA, confirm only `SMC_*` chart objects disappeared.
12. Update §8's record table and change the banner status at the top of this
    document only after every row passes; attach the screenshots to the review
    folder (e.g. `Documentation/visual_verification/`).
13. If any row fails, file the discrepancy with the exact object name, the
    expected token from §2 and the observed screenshot. Do not "fix" it by
    changing a strategy rule.

---

## 10. Known limitations

1. **Headless verification impossible.** `ObjectCreate`/`ObjectSet*` need a live
   chart; this environment has none and terminal launch is prohibited. The
   assertions in `Test_Visual.mqh` cover tokens/predicates only, never pixels.
2. **One chart = one price scale.** The renderer draws onto the chart it is
   initialised on and therefore only the chart symbol's context is drawn (see
   §7.2). Reviewing the other symbols requires one chart per symbol. Any future
   "draw all symbols on one chart" requirement needs separate price-scaled
   sub-windows and is explicitly out of scope.
3. **Object count limit.** MT5 charts slow down with thousands of objects; this
   renderer hard-caps its tracked set at **`SMC_CHART_MAX_OBJECTS` = 4096**
   (`ChartObjects.mqh`) and refuses to track beyond it (draw calls silently
   return false). Mitigated OB history is deliberately retained by the engines
   (spec §1.4), so long sessions accumulate objects; the Runtime must run
   `RemoveStale()` (proposed: once per H1 bar with `olderThan = now-3600`).
4. **History depth.** Zones are only drawn once the engines have enough closed
   bars (`ProcessSymbol` requires n4≥20, n15≥30, n1≥30) and `analysis.valid`;
   on a fresh chart the first objects appear after the first closed bar(s).
   Structure/OB history beyond what the managers retain is not drawn.
5. **Redraw cadence.** The renderer itself is idempotent and O(changed), but it
   is *not* self-scheduling: the Runtime decides cadence. The proposal throttles
   `OnTick` rendering to ≤1/s and does a full element pass on each `OnTimer`
   scan. Drawing on every tick without the throttle would still be correct but
   would burn O(N) lookups per tick.
6. **Label overlap.** `OBJ_TEXT` break labels and HLine kind/price texts can
   overlap at low zoom or when many levels cluster. This is cosmetic; compact
   mode and pruning reduce it.
7. **Chart-timeframe distortion.** Zones drawn from a lower timeframe (M1) on a
   higher-timeframe chart (H4) compress into thin slivers; for execution-OB
   review use an M1 or M5 chart.
8. **Silent chart failures.** `ObjectSet*` return values are not checked: if the
   chart is closed/frozen, rendering fails silently (the EA's trading logic is
   unaffected). `Tracked()`/`Applied()`/`Skipped()` exist for QA diagnostics.
9. **No `ChartRedraw()` calls.** MT5 repaints on the next tick/chart event; if a
   future requirement needs immediate repaint after an out-of-band draw, the
   Runtime should call `ChartRedraw(0)` once after the batch (not per object).
10. **Legacy overloads.** `DrawOrderBlock()`/`DrawFvg()`/`DrawSweepMarker()`
    keep their old signatures for compatibility and assume M15; they are
    thinner wrappers over the timeframe-aware methods. The `DrawLiquidity()`
    overload has no kind parameter, so it uses the neutral swing colour for
    styling and labels the line `LIQ <STATE>` instead of naming a kind it does
    not know. Prefer the typed methods.

---

## 11. Compile evidence (this environment)

| Target | Command | Result |
|---|---|---|
| `SMC/UI/ChartStyles.mqh` | `./tools/check_module.sh SMC/UI/ChartStyles.mqh` | **0 errors, 0 warnings** |
| `SMC/UI/ChartObjects.mqh` | `./tools/check_module.sh SMC/UI/ChartObjects.mqh` | **0 errors, 0 warnings** |
| `SMC/UI/Dashboard.mqh` (regression) | `./tools/check_module.sh SMC/UI/Dashboard.mqh` | **0 errors, 0 warnings** |
| `Tests/Unit/Test_Visual.mqh` | `./tools/check_module.sh ../Tests/Unit/Test_Visual.mqh` | **0 errors, 0 warnings** |
| `SMC/Expert/Runtime.mqh` (post-change) | `./tools/check_module.sh SMC/Expert/Runtime.mqh` | **0 errors, 0 warnings** |
| `Tests/Unit/Test_Analytics.mqh` (regression) | `./tools/check_module.sh ../Tests/Unit/Test_Analytics.mqh` | **0 errors, 0 warnings** |
| Whole EA `SMC_MultiSymbol_EA.mq5` (integration) | `./tools/mql_compile.sh <terminal>/MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5` | **0 errors, 0 warnings** |
| §7 wiring snippet (compile probe) | throwaway probe EA including `Runtime.mqh` + the proposed calls | **0 errors, 0 warnings** |

**What is NOT verified:** the Strategy Tester was not run; no EA/unit-test
execution was performed; **no chart was ever rendered or visually inspected.**
