//+------------------------------------------------------------------+
//|                                                   Test_Visual.mqh |
//|  SMC Multi-Symbol EA — Phase 1D visual-contract unit tests.       |
//|                                                                  |
//|  Entry point:  void RunVisualTests(CSMCTestRunner &t)            |
//|                                                                  |
//|  WHAT IS TESTED (and why it is testable headlessly)               |
//|    ObjectCreate() needs a live interactive chart, so the tests     |
//|    do NOT try to assert pixels. Instead they assert the PURE logic |
//|    in SMC/UI/ChartStyles.mqh that guarantees each visual           |
//|    requirement:                                                    |
//|      VIS-001  object-name uniqueness / namespacing / idempotency   |
//|      VIS-002  fresh OB style != mitigated OB style (colour+style)  |
//|      VIS-003  external structure style != internal structure style |
//|      VIS-004  a break with viaClose==false is refused              |
//|      VIS-005  FVG bullish/bearish/filled => distinct styles        |
//|      VIS-006  repeat draw request detected as "unchanged"          |
//|      VIS-007  stale removal selects only namespaced names          |
//|      VIS-008  compact mode reduces widths / palette / fills        |
//|      VIS-009+ supporting contract: liquidity kinds+states, sweeps, |
//|               M1 execution OBs, POI/plan labels, sweep draw gate.  |
//|                                                                  |
//|  Naming scheme under test:  SMC_<KIND>_<SYMBOL>_<TF>_<ID>         |
//|  e.g. SMC_OB_EURUSD_M15_42                                        |
//|                                                                  |
//|  NOTE: the chart-rendering I/O itself is NOT visually verified in  |
//|  this environment — see Documentation/PHASE1_VISUAL_VALIDATION.md. |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_VISUAL_MQH
#define SMC_TEST_VISUAL_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/UI/ChartStyles.mqh>
#include <SMC/UI/ChartObjects.mqh>

//--- fixed synthetic clock
#define VIS_T0        ((datetime)1700000000)
#define VIS_M15       900

//+------------------------------------------------------------------+
//| Small pure helpers (test-local)                                  |
//+------------------------------------------------------------------+
//--- number of distinct colours in a colour array
int VisDistinctColors(const color &cols[])
  {
   int n=ArraySize(cols);
   int distinct=0;
   for(int i=0; i<n; i++)
     {
      bool seen=false;
      for(int j=0; j<i; j++)
         if(cols[j]==cols[i]) { seen=true; break; }
      if(!seen) distinct++;
     }
   return distinct;
  }

//--- number of distinct style signatures in a style array
int VisDistinctStyles(const SSmcStyle &styles[])
  {
   int n=ArraySize(styles);
   int distinct=0;
   for(int i=0; i<n; i++)
     {
      bool seen=false;
      for(int j=0; j<i; j++)
         if(SmcStylesEqual(styles[j],styles[i])) { seen=true; break; }
      if(!seen) distinct++;
     }
   return distinct;
  }

//+------------------------------------------------------------------+
//| VIS-001..: object-name uniqueness, namespacing, idempotency      |
//+------------------------------------------------------------------+
void VisualTest_Names(CSMCTestRunner &t)
  {
   t.Suite("VISUAL / object names — namespacing + uniqueness");

   string n=SmcObjectName(SMC_OK_ORDER_BLOCK,"EURUSD",PERIOD_M15,42);
   t.Check(n=="SMC_OB_EURUSD_M15_42","VIS-001",
           "name is SMC_<KIND>_<SYMBOL>_<TF>_<ID>", "actual="+n);

   //--- same everything => byte-identical name (idempotent drawing)
   string nRepeat=SmcObjectName(SMC_OK_ORDER_BLOCK,"EURUSD",PERIOD_M15,42);
   t.Check(nRepeat==n,"VIS-001a",
           "same kind/symbol/tf/id produces an identical name", "repeat="+nRepeat);

   //--- same id, different symbol => different name (collision proof)
   string nOtherSym=SmcObjectName(SMC_OK_ORDER_BLOCK,"XAUUSD",PERIOD_M15,42);
   t.Check(nOtherSym!=n,"VIS-001b",
           "same id on a second symbol produces a different name", "actual="+nOtherSym);
   t.Check(nOtherSym=="SMC_OB_XAUUSD_M15_42","VIS-001c",
           "second symbol follows the same scheme", "actual="+nOtherSym);

   //--- same id, different timeframe => different name
   string nOtherTf=SmcObjectName(SMC_OK_ORDER_BLOCK,"EURUSD",PERIOD_H4,42);
   t.Check(nOtherTf!=n,"VIS-001d",
           "same id on a second timeframe produces a different name", "actual="+nOtherTf);
   t.Check(nOtherTf=="SMC_OB_EURUSD_H4_42","VIS-001e",
           "timeframe token is H4", "actual="+nOtherTf);

   //--- same symbol+tf, different id => different name
   string nOtherId=SmcObjectName(SMC_OK_ORDER_BLOCK,"EURUSD",PERIOD_M15,43);
   t.Check(nOtherId!=n,"VIS-001f",
           "different id produces a different name", "actual="+nOtherId);

   //--- every kind has its own distinct name for the same triple
   string names[];
   ArrayResize(names,(int)SMC_OK_COUNT);
   for(int k=0; k<(int)SMC_OK_COUNT; k++)
      names[k]=SmcObjectName((ENUM_SMC_OBJECT_KIND)k,"EURUSD",PERIOD_M15,7);
   bool kindsUnique=true;
   for(int i=0; i<(int)SMC_OK_COUNT && kindsUnique; i++)
      for(int j=i+1; j<(int)SMC_OK_COUNT; j++)
         if(names[i]==names[j]) { kindsUnique=false; break; }
   t.CheckTrue(kindsUnique,"VIS-001g",
               "all "+IntegerToString((int)SMC_OK_COUNT)+
               " object kinds produce distinct names");

   //--- the sweep trio (level / marker / connector) shares symbol+tf+id
   //    but never produces the same object name
   string sl=SmcObjectName(SMC_OK_SWEEP_LEVEL,"EURUSD",PERIOD_M15,9);
   string sm=SmcObjectName(SMC_OK_SWEEP_MARKER,"EURUSD",PERIOD_M15,9);
   string sw=SmcObjectName(SMC_OK_SWEEP_WICK,"EURUSD",PERIOD_M15,9);
   t.Check(sl!=sm && sl!=sw && sm!=sw,"VIS-001h",
           "sweep level/marker/connector names never collide");

   //--- symbol sanitisation (broker suffixes) never leaks separators
   string dirty=SmcObjectName(SMC_OK_ORDER_BLOCK,"eurusd.a",PERIOD_M15,42);
   t.Check(dirty=="SMC_OB_EURUSD_A_M15_42","VIS-001i",
           "symbol is uppercased and non [A-Z0-9] characters become '_'",
           "actual="+dirty);
   string empty=SmcObjectName(SMC_OK_ORDER_BLOCK,"",PERIOD_M15,42);
   t.Check(StringFind(empty,"SMC_OB_NOSYM_M15_42")==0,"VIS-001j",
           "empty symbol falls back to NOSYM", "actual="+empty);

   //--- SmcNameHasSymbol() is exact, not a substring match
   t.CheckTrue(SmcNameHasSymbol(n,"EURUSD"),"VIS-001k",
               "owned name is attributed to its symbol");
   t.CheckFalse(SmcNameHasSymbol(n,"XAUUSD"),"VIS-001l",
                "owned name is not attributed to another symbol");
   t.CheckFalse(SmcNameHasSymbol(n,"EUR"),"VIS-001m",
                "symbol attribution is exact (no prefix match)");
  }

//+------------------------------------------------------------------+
//| VIS-002..: fresh vs mitigated order-block styles                 |
//+------------------------------------------------------------------+
void VisualTest_OrderBlockStyles(CSMCTestRunner &t)
  {
   t.Suite("VISUAL / order blocks — fresh vs mitigated");

   SSmcStyle fresh=SmcOrderBlockStyle(OB_FRESH,false,false);
   SSmcStyle mitigated=SmcOrderBlockStyle(OB_MITIGATED,false,false);
   SSmcStyle validated=SmcOrderBlockStyle(OB_VALIDATED,false,false);

   t.Check(fresh.clr!=mitigated.clr,"VIS-002",
           "fresh and mitigated OBs differ in COLOUR",
           "fresh="+ColorToString(fresh.clr)+" mitigated="+ColorToString(mitigated.clr));
   t.Check(fresh.lineStyle!=mitigated.lineStyle,"VIS-002a",
           "fresh and mitigated OBs differ in LINE STYLE");
   t.CheckTrue(fresh.fill,"VIS-002b","fresh OB is filled (solid, alive)");
   t.CheckFalse(mitigated.fill,"VIS-002c",
                "mitigated OB is outline-only (faded, never looks active)");
   t.Check(SmcStyleSignature(fresh)!=SmcStyleSignature(mitigated),"VIS-002d",
           "fresh and mitigated OB signatures differ");
   t.CheckTrue(SmcObLooksActive(OB_FRESH),"VIS-002e",
               "FRESH is an actionable state");
   t.CheckTrue(SmcObLooksActive(OB_VALIDATED),"VIS-002f",
               "VALIDATED is an actionable state");
   t.CheckFalse(SmcObLooksActive(OB_MITIGATED),"VIS-002g",
                "MITIGATED is NOT an actionable state");
   t.CheckFalse(SmcObLooksActive(OB_INVALIDATED),"VIS-002h",
                "INVALIDATED is NOT an actionable state");

   //--- fresh is visually stronger than validated (saturation + width)
   t.CheckGreater((double)fresh.width,(double)validated.width,"VIS-002i",
                  "fresh OB is wider than a validated OB");

   //--- M1 execution OB must be distinguishable from the M15 setup OB
   SSmcStyle execFresh=SmcOrderBlockStyle(OB_FRESH,true,false);
   t.Check(execFresh.clr!=fresh.clr,"VIS-002j",
           "M1 execution OB colour differs from the M15 setup OB colour");
   t.CheckGreater((double)execFresh.width,(double)fresh.width,"VIS-002k",
                  "M1 execution OB is wider than the M15 setup OB");
   t.Check(execFresh.lineStyle==fresh.lineStyle,"VIS-002l",
           "both fresh states stay SOLID (actionable is pre-attentive)");

   //--- every OB state maps to a distinct visual (no two states alias)
   SSmcStyle states[6];
   states[0]=SmcOrderBlockStyle(OB_FRESH,false,false);
   states[1]=SmcOrderBlockStyle(OB_VALIDATED,false,false);
   states[2]=SmcOrderBlockStyle(OB_CANDIDATE,false,false);
   states[3]=SmcOrderBlockStyle(OB_MITIGATED,false,false);
   states[4]=SmcOrderBlockStyle(OB_INVALIDATED,false,false);
   states[5]=SmcOrderBlockStyle(OB_EXPIRED,false,false);
   t.CheckInt(VisDistinctStyles(states),6,"VIS-002m",
              "all 6 OB states render distinctly");

   //--- labels are explicit (a mitigated OB is labelled as such)
   t.Check(SmcObLabel(OB_FRESH,false)=="OB FRESH","VIS-002n",
           "fresh setup OB label", "actual="+SmcObLabel(OB_FRESH,false));
   t.Check(SmcObLabel(OB_MITIGATED,false)=="OB MITIGATED","VIS-002o",
           "mitigated OB label", "actual="+SmcObLabel(OB_MITIGATED,false));
   t.Check(SmcObLabel(OB_FRESH,true)=="EXEC OB FRESH","VIS-002p",
           "M1 execution OB is labelled EXEC OB", "actual="+SmcObLabel(OB_FRESH,true));
  }

//+------------------------------------------------------------------+
//| VIS-003..: external vs internal structure styles                 |
//+------------------------------------------------------------------+
void VisualTest_StructureStyles(CSMCTestRunner &t)
  {
   t.Suite("VISUAL / structure — external vs internal");

   SSmcStyle ext=SmcStructureStyle(SCOPE_EXTERNAL,STRUCT_BULLISH,false);
   SSmcStyle intl=SmcStructureStyle(SCOPE_INTERNAL,STRUCT_BULLISH,false);

   t.Check(ext.clr!=intl.clr,"VIS-003",
           "external and internal structure differ in COLOUR",
           "ext="+ColorToString(ext.clr)+" int="+ColorToString(intl.clr));
   t.Check(ext.lineStyle!=intl.lineStyle,"VIS-003a",
           "external and internal structure differ in LINE STYLE");
   t.CheckGreater((double)ext.width,(double)intl.width,"VIS-003b",
                  "external structure is wider than internal structure");

   //--- direction is also pre-attentive within the same scope
   SSmcStyle extDown=SmcStructureStyle(SCOPE_EXTERNAL,STRUCT_BEARISH,false);
   t.Check(ext.clr!=extDown.clr,"VIS-003c",
           "bullish and bearish external structure differ in colour");
   SSmcStyle intDown=SmcStructureStyle(SCOPE_INTERNAL,STRUCT_BEARISH,false);
   t.Check(intl.clr!=intDown.clr,"VIS-003d",
           "bullish and bearish internal structure differ in colour");

   //--- structural levels: scope and broken state are both encoded
   SSmcStyle lvlExt=SmcStructureLevelStyle(SCOPE_EXTERNAL,false,false);
   SSmcStyle lvlInt=SmcStructureLevelStyle(SCOPE_INTERNAL,false,false);
   SSmcStyle lvlBroken=SmcStructureLevelStyle(SCOPE_EXTERNAL,true,false);
   t.Check(lvlExt.clr!=lvlInt.clr,"VIS-003e",
           "external and internal structure levels differ in colour");
   t.Check(lvlExt.lineStyle!=lvlInt.lineStyle,"VIS-003f",
           "external and internal structure levels differ in line style");
   t.Check(lvlBroken.clr!=lvlExt.clr,"VIS-003g",
           "a broken structure level is faded out");

   //--- breaks: scope is encoded too (type is encoded in the colour)
   SSmcStyle bosExt=SmcStructureBreakStyle(SCOPE_EXTERNAL,BREAK_BOS,false);
   SSmcStyle bosInt=SmcStructureBreakStyle(SCOPE_INTERNAL,BREAK_BOS,false);
   SSmcStyle chochExt=SmcStructureBreakStyle(SCOPE_EXTERNAL,BREAK_CHOCH,false);
   t.Check(bosExt.lineStyle!=bosInt.lineStyle,"VIS-003h",
           "external and internal BOS differ in line style");
   t.CheckGreater((double)bosExt.width,(double)bosInt.width,"VIS-003i",
                  "external BOS is wider than internal BOS");
   t.Check(bosExt.clr!=chochExt.clr,"VIS-003j",
           "BOS and CHoCH differ in colour");
   t.Check(bosExt.lineStyle!=chochExt.lineStyle,"VIS-003k",
           "BOS and CHoCH differ in line style");

   //--- labels carry type + timeframe
   t.Check(SmcBreakLabel(BREAK_BOS,PERIOD_H4)=="BOS H4","VIS-003l",
           "BOS label includes the timeframe",
           "actual="+SmcBreakLabel(BREAK_BOS,PERIOD_H4));
   t.Check(SmcBreakLabel(BREAK_CHOCH,PERIOD_M15)=="CHoCH M15","VIS-003m",
           "CHoCH label includes the timeframe",
           "actual="+SmcBreakLabel(BREAK_CHOCH,PERIOD_M15));
  }

//+------------------------------------------------------------------+
//| VIS-004..: unconfirmed (wick-only) breaks are impossible to draw |
//+------------------------------------------------------------------+
void VisualTest_BreakGate(CSMCTestRunner &t)
  {
   t.Suite("VISUAL / break confirmation gate");

   t.CheckFalse(SmcBreakDrawable(BREAK_BOS,false),"VIS-004",
                "a BOS with viaClose==false is not drawable");
   t.CheckFalse(SmcBreakDrawable(BREAK_CHOCH,false),"VIS-004a",
                "a CHoCH with viaClose==false is not drawable");
   t.CheckTrue(SmcBreakDrawable(BREAK_BOS,true),"VIS-004b",
               "a close-confirmed BOS is drawable");
   t.CheckTrue(SmcBreakDrawable(BREAK_CHOCH,true),"VIS-004c",
               "a close-confirmed CHoCH is drawable");
   t.CheckFalse(SmcBreakDrawable(BREAK_NONE,true),"VIS-004d",
                "an untyped break is never drawable");

   //--- the renderer refuses before performing any chart I/O
   CSMCConfig cfg;
   cfg.EnableChartObjects=true;
   CChartObjects objs;
   t.CheckTrue(objs.Init(&cfg,NULL),"VIS-004e","renderer initialises enabled");

   SStructureBreak brk;
   ZeroMemory(brk);
   brk.id=1;
   brk.type=BREAK_BOS;
   brk.scope=SCOPE_EXTERNAL;
   brk.newDirection=STRUCT_BULLISH;
   brk.levelPrice=1.2000;
   brk.breakClose=1.2010;
   brk.time=VIS_T0;
   brk.confirmTime=VIS_T0+VIS_M15;
   brk.viaClose=false;                       // wick-only — must be refused

   t.CheckFalse(objs.DrawStructureBreak(brk,"EURUSD",PERIOD_M15),"VIS-004f",
                "DrawStructureBreak refuses a wick-only break");
   t.CheckInt(objs.Tracked(),0,"VIS-004g",
              "a refused break creates no tracked chart object");

   brk.viaClose=true;
   brk.type=BREAK_NONE;                      // untyped — must be refused
   t.CheckFalse(objs.DrawStructureBreak(brk,"EURUSD",PERIOD_M15),"VIS-004h",
                "DrawStructureBreak refuses an untyped break");
   t.CheckInt(objs.Tracked(),0,"VIS-004i",
              "a refusal never registers a tracked object");

   objs.Destroy();
  }

//+------------------------------------------------------------------+
//| VIS-005..: FVG bullish / bearish / open / filled styles          |
//+------------------------------------------------------------------+
void VisualTest_FvgStyles(CSMCTestRunner &t)
  {
   t.Suite("VISUAL / fair value gaps");

   SSmcStyle bullOpen  =SmcFvgStyle(true, false,false);
   SSmcStyle bearOpen  =SmcFvgStyle(false,false,false);
   SSmcStyle bullFilled=SmcFvgStyle(true, true, false);
   SSmcStyle bearFilled=SmcFvgStyle(false,true, false);

   t.Check(bullOpen.clr!=bearOpen.clr,"VIS-005",
           "bullish and bearish FVGs differ in colour");
   t.Check(bullOpen.clr!=bullFilled.clr,"VIS-005a",
           "open and filled bullish FVGs differ in colour");
   t.Check(bullOpen.fill!=bullFilled.fill,"VIS-005b",
           "open FVG is filled, filled FVG is outline-only");
   t.Check(bullOpen.lineStyle!=bullFilled.lineStyle,"VIS-005c",
           "open and filled FVG differ in line style");

   SSmcStyle triple[3];
   triple[0]=bullOpen;
   triple[1]=bearOpen;
   triple[2]=bullFilled;
   t.CheckInt(VisDistinctStyles(triple),3,"VIS-005d",
              "bullish / bearish / filled produce three distinct styles");

   SSmcStyle quad[4];
   quad[0]=bullOpen; quad[1]=bearOpen; quad[2]=bullFilled; quad[3]=bearFilled;
   t.CheckInt(VisDistinctStyles(quad),4,"VIS-005e",
              "all four FVG variants are visually distinct");

   t.Check(SmcFvgLabel(true,false)=="FVG BULL OPEN","VIS-005f",
           "open bullish FVG label", "actual="+SmcFvgLabel(true,false));
   t.Check(SmcFvgLabel(false,true)=="FVG BEAR FILLED","VIS-005g",
           "filled bearish FVG label", "actual="+SmcFvgLabel(false,true));
  }

//+------------------------------------------------------------------+
//| VIS-006..: style-cache predicate (no redundant chart work)       |
//+------------------------------------------------------------------+
void VisualTest_StyleCache(CSMCTestRunner &t)
  {
   t.Suite("VISUAL / style cache — idempotent redraw");

   SSmcStyle st=SmcOrderBlockStyle(OB_FRESH,false,false);
   string text=SmcObLabel(OB_FRESH,false);
   long sig=SmcStyleSignature(st);

   //--- first draw: nothing cached
   t.CheckTrue(SmcNeedsRedraw(-1,"",st,text),"VIS-006",
               "an uncached element always needs a redraw");

   //--- repeat draw with identical style + text: unchanged
   t.CheckFalse(SmcNeedsRedraw(sig,text,st,text),"VIS-006a",
                "a repeat draw of an unchanged element is a cache hit");
   t.Check(sig==SmcStyleSignature(SmcOrderBlockStyle(OB_FRESH,false,false)),"VIS-006b",
           "style signature is deterministic for the same inputs");

   //--- a state change invalidates the cache
   SSmcStyle mitigated=SmcOrderBlockStyle(OB_MITIGATED,false,false);
   t.CheckTrue(SmcNeedsRedraw(sig,text,mitigated,text),"VIS-006c",
               "a state change (fresh -> mitigated) requires a redraw");

   //--- a text-only change invalidates the cache
   t.CheckTrue(SmcNeedsRedraw(sig,text,st,"OB FRESH (moved)"),"VIS-006d",
               "a label change requires a redraw");

   //--- geometry is NOT part of the style signature: unchanged style must
   //    stay a style-cache hit even when the zone is redrawn at a new price
   SSmcStyle sameStyle=SmcOrderBlockStyle(OB_FRESH,false,false);
   t.CheckFalse(SmcNeedsRedraw(sig,text,sameStyle,text),"VIS-006e",
                "geometry-only changes do not invalidate the style cache");

   //--- compact mode is a different signature (must repaint)
   SSmcStyle compact=SmcOrderBlockStyle(OB_FRESH,false,true);
   t.CheckTrue(SmcNeedsRedraw(sig,text,compact,text),"VIS-006f",
               "toggling compact mode requires a repaint");
  }

//+------------------------------------------------------------------+
//| VIS-007..: ownership / stale-removal predicates                  |
//+------------------------------------------------------------------+
void VisualTest_Ownership(CSMCTestRunner &t)
  {
   t.Suite("VISUAL / object ownership + stale removal selection");

   string mixed[8];
   mixed[0]="SMC_OB_EURUSD_M15_7";       // ours
   mixed[1]="Indi_ADX_14";               // foreign indicator
   mixed[2]="SMC_DASH_ROW0";             // dashboard, NOT a chart object
   mixed[3]="MyManualTrendline";         // user drawing
   mixed[4]="SMC_FVG_EURUSD_H4_2";       // ours
   mixed[5]="SMC_UNKNOWN_EURUSD_M15_1";  // unknown family: foreign
   mixed[6]="SMC_SWP_XAUUSD_M1_3";       // ours
   mixed[7]=""                           // degenerate
   ;

   int picked[];
   int nPicked=SmcSelectOwnNames(mixed,picked);
   t.CheckInt(nPicked,3,"VIS-007",
              "stale selection picks exactly the namespaced objects");
   t.CheckInt(ArraySize(picked),3,"VIS-007a",
              "selection output length matches the selection count");
   t.CheckInt(picked[0],0,"VIS-007b","first owned name selected (SMC_OB_*)");
   t.CheckInt(picked[1],4,"VIS-007c","second owned name selected (SMC_FVG_*)");
   t.CheckInt(picked[2],6,"VIS-007d","third owned name selected (SMC_SWP_*)");

   //--- individual ownership decisions
   t.CheckTrue(SmcIsOwnObjectName("SMC_OB_EURUSD_M15_7"),"VIS-007e",
               "an OB name is owned by this EA");
   t.CheckFalse(SmcIsOwnObjectName("SMC_DASH_ROW0"),"VIS-007f",
                "a dashboard object is NOT a chart object of this renderer");
   t.CheckFalse(SmcIsOwnObjectName("SMC_DASH_BG"),"VIS-007g",
                "the dashboard background is never deleted by RemoveAll");
   t.CheckFalse(SmcIsOwnObjectName("Indi_ADX_14"),"VIS-007h",
                "a foreign indicator object is never deleted");
   t.CheckFalse(SmcIsOwnObjectName("SMC_"),"VIS-007i",
                "a bare prefix is not an owned name");
   t.CheckFalse(SmcIsOwnObjectName(""),"VIS-007j",
                "an empty name is not an owned name");
   t.CheckTrue(SmcIsOwnObjectName("SMC_OB_1"),"VIS-007k",
               "legacy SMC_OB_<id> names are still recognised as ours");

   //--- RemoveStale() with an empty tracked set is a no-op
   CChartObjects objs;
   t.CheckInt(objs.RemoveStale(VIS_T0),0,"VIS-007l",
              "RemoveStale removes nothing when nothing is tracked");
   t.CheckInt(objs.Tracked(),0,"VIS-007m",
              "RemoveStale leaves the tracked set empty");

   //--- timeframe tokens used by the naming scheme
   t.Check(SmcTimeframeName(PERIOD_M15)=="M15","VIS-007n","M15 timeframe token");
   t.Check(SmcTimeframeName(PERIOD_H4)=="H4","VIS-007o","H4 timeframe token");
   t.Check(SmcTimeframeName(PERIOD_M1)=="M1","VIS-007p","M1 timeframe token");
  }

//+------------------------------------------------------------------+
//| VIS-008..: compact mode token reduction                          |
//+------------------------------------------------------------------+
void VisualTest_CompactMode(CSMCTestRunner &t)
  {
   t.Suite("VISUAL / compact mode");

   //--- widths are capped at 1 and fills are removed for every role
   bool widthsReduced=true;
   bool noFills=true;
   for(int r=0; r<(int)SMC_ROLE_COUNT; r++)
     {
      SSmcStyle full   =SmcRoleStyle((ENUM_SMC_STYLE_ROLE)r,false);
      SSmcStyle compact=SmcRoleStyle((ENUM_SMC_STYLE_ROLE)r,true);
      if(compact.width>1) widthsReduced=false;
      if(compact.width>full.width) widthsReduced=false;
      if(compact.fill) noFills=false;
     }
   t.CheckTrue(widthsReduced,"VIS-008",
               "compact mode caps every style width at 1");
   t.CheckTrue(noFills,"VIS-008a",
               "compact mode removes every filled rectangle");

   //--- exact documented example: the fresh OB is 2px normally, 1px compact
   SSmcStyle freshFull   =SmcRoleStyle(SMC_ROLE_OB_FRESH,false);
   SSmcStyle freshCompact=SmcRoleStyle(SMC_ROLE_OB_FRESH,true);
   t.CheckInt(freshFull.width,2,"VIS-008b","default fresh OB width is 2");
   t.CheckInt(freshCompact.width,1,"VIS-008c","compact fresh OB width is 1");
   t.CheckTrue(freshFull.fill,"VIS-008d","default fresh OB is filled");
   t.CheckFalse(freshCompact.fill,"VIS-008e","compact fresh OB is not filled");

   //--- the 12 liquidity-kind colours collapse to 3 in compact mode
   color full[12];
   color compact[12];
   for(int k=0; k<12; k++)
     {
      full[k]   =SmcLiquidityKindColor((ENUM_LIQUIDITY_KIND)k,false);
      compact[k]=SmcLiquidityKindColor((ENUM_LIQUIDITY_KIND)k,true);
     }
   t.CheckInt(VisDistinctColors(full),12,"VIS-008f",
              "all 12 liquidity kinds have distinct colours in full mode");
   t.CheckInt(VisDistinctColors(compact),3,"VIS-008g",
              "compact mode collapses the liquidity palette to 3 classes");

   //--- compact mode must NOT destroy the safety-critical distinctions
   SSmcStyle cFresh    =SmcOrderBlockStyle(OB_FRESH,false,true);
   SSmcStyle cMitigated=SmcOrderBlockStyle(OB_MITIGATED,false,true);
   t.Check(cFresh.clr!=cMitigated.clr,"VIS-008h",
           "compact mode still separates fresh and mitigated OB colours");
   t.Check(cFresh.lineStyle!=cMitigated.lineStyle,"VIS-008i",
           "compact mode still separates fresh and mitigated OB line styles");
   SSmcStyle cExt=SmcStructureStyle(SCOPE_EXTERNAL,STRUCT_BULLISH,true);
   SSmcStyle cInt=SmcStructureStyle(SCOPE_INTERNAL,STRUCT_BULLISH,true);
   t.Check(cExt.lineStyle!=cInt.lineStyle,"VIS-008j",
           "compact mode still separates external and internal structure style");
   t.Check(cExt.clr!=cInt.clr,"VIS-008k",
           "compact mode still separates external and internal structure colour");
  }

//+------------------------------------------------------------------+
//| VIS-009..: liquidity kinds/states, sweeps, POIs, plans, exec OBs |
//+------------------------------------------------------------------+
void VisualTest_SupportingContract(CSMCTestRunner &t)
  {
   t.Suite("VISUAL / liquidity, sweeps, POI, plan, execution OBs");

   //--- liquidity: kind sets the colour, state sets the emphasis
   SSmcStyle identified=SmcLiquidityStyle(LIQ_DAILY_HIGH,LIQ_STATE_IDENTIFIED,false);
   SSmcStyle approached=SmcLiquidityStyle(LIQ_DAILY_HIGH,LIQ_STATE_APPROACHED,false);
   SSmcStyle swept     =SmcLiquidityStyle(LIQ_DAILY_HIGH,LIQ_STATE_SWEPT,false);
   t.Check(identified.clr==SMC_TOK_LIQ_DAILY_HIGH,"VIS-009",
           "an identified level uses its kind colour");
   t.Check(identified.lineStyle!=approached.lineStyle,"VIS-009a",
           "identified and approached levels differ in line style");
   t.CheckGreater((double)approached.width,(double)identified.width,"VIS-009b",
                  "an approached level is emphasised over an identified one");
   t.Check(swept.clr!=identified.clr,"VIS-009c",
           "a swept level is greyed out, not left looking live");
   t.Check(swept.clr==SMC_TOK_LIQ_SWEPT,"VIS-009d",
           "a swept level uses the dedicated swept colour");
   t.Check(swept.lineStyle!=identified.lineStyle,"VIS-009e",
           "a swept level differs in line style from a live level");

   //--- kind colours are per kind, not per side
   t.Check(SmcLiquidityKindColor(LIQ_PREVIOUS_HIGH,false)!=
           SmcLiquidityKindColor(LIQ_PREVIOUS_LOW,false),"VIS-009f",
           "high-side and low-side liquidity differ in colour");
   t.Check(SmcLiquidityKindColor(LIQ_EQUAL_HIGHS,false)!=
           SmcLiquidityKindColor(LIQ_PREVIOUS_HIGH,false),"VIS-009g",
           "engineered liquidity differs from previous-session liquidity");
   t.Check(SmcLiquidityLabel(LIQ_EQUAL_LOWS,LIQ_STATE_SWEPT)=="EQUAL_LOWS SWEPT",
           "VIS-009h","liquidity label names the kind and the state",
           "actual="+SmcLiquidityLabel(LIQ_EQUAL_LOWS,LIQ_STATE_SWEPT));

   //--- sweep gate: only confirmed sweeps with both prices are drawable
   t.CheckFalse(SmcSweepDrawable(false,true,false,1.1,1.09),"VIS-009i",
                "an unconfirmed sweep is not drawable");
   t.CheckFalse(SmcSweepDrawable(true,false,false,1.1,1.09),"VIS-009j",
                "a sweep with no direction is not drawable");
   t.CheckFalse(SmcSweepDrawable(true,true,false,0.0,1.09),"VIS-009k",
                "a sweep without its level price is not drawable");
   t.CheckTrue(SmcSweepDrawable(true,true,false,1.1,1.09),"VIS-009l",
               "a confirmed bullish sweep is drawable");

   //--- the renderer refuses unchecked sweeps before any chart I/O
   SSweepResult bad;
   ZeroMemory(bad);
   bad.confirmed=false;
   bad.levelPrice=1.1;
   bad.extremePrice=1.09;
   CSMCConfig cfg;
   cfg.EnableChartObjects=true;
   CChartObjects objs;
   t.CheckTrue(objs.Init(&cfg,NULL),"VIS-009m0","renderer initialises enabled");
   t.CheckFalse(objs.DrawSweepResult(1,"EURUSD",PERIOD_M15,bad),"VIS-009m",
                "DrawSweepResult refuses an unconfirmed sweep");
   t.CheckInt(objs.Tracked(),0,"VIS-009n",
              "a refused sweep creates no tracked objects");

   //--- sweep tokens
   SSmcStyle bull=SmcSweepMarkerStyle(true,false);
   SSmcStyle bear=SmcSweepMarkerStyle(false,false);
   t.Check(bull.clr!=bear.clr,"VIS-009o",
           "bullish and bearish sweep markers differ in colour");
   t.CheckInt(bull.arrowCode,233,"VIS-009p",
              "bullish sweep marker is the up arrow");
   t.CheckInt(bear.arrowCode,234,"VIS-009q",
              "bearish sweep marker is the down arrow");
   t.Check(SmcSweepLevelStyle(false).lineStyle!=STYLE_SOLID,"VIS-009r",
           "the swept-level line is dashed/dotted, never a live-looking solid");

   //--- POI: HTF and setup distinct, active and inactive distinct
   SSmcStyle poiHtf=SmcPoiStyle(PERIOD_H4,true,false);
   SSmcStyle poiSetup=SmcPoiStyle(PERIOD_M15,true,false);
   SSmcStyle poiInactive=SmcPoiStyle(PERIOD_H4,false,false);
   t.Check(poiHtf.clr!=poiSetup.clr,"VIS-009s",
           "H4/H1 POIs and M15 POIs differ in colour");
   t.Check(poiHtf.lineStyle!=poiInactive.lineStyle,"VIS-009t",
           "active and inactive POIs differ in line style");
   t.Check(SmcPoiLabel(SIDE_BUY,PERIOD_H4)=="POI BUY H4","VIS-009u",
           "POI label carries side and timeframe",
           "actual="+SmcPoiLabel(SIDE_BUY,PERIOD_H4));

   //--- plan: entry box, stop and target are three distinct treatments
   SSmcStyle entry=SmcEntryZoneStyle(false);
   SSmcStyle stop=SmcStopLossStyle(false);
   SSmcStyle target=SmcTakeProfitStyle(false);
   t.Check(entry.clr!=stop.clr,"VIS-009v",
           "the entry box and the stop-loss line differ in colour");
   t.Check(stop.clr!=target.clr,"VIS-009w",
           "the stop-loss and target lines differ in colour");
   t.CheckTrue(entry.fill,"VIS-009x","the entry box is filled");
   t.CheckFalse(stop.fill,"VIS-009y","the stop-loss reference line is not a box");
   t.Check(SmcPlanLabel(SMC_ROLE_STOP_LOSS,SIDE_BUY)=="SL","VIS-009z",
           "stop-loss label");
   t.Check(SmcPlanLabel(SMC_ROLE_ENTRY_ZONE,SIDE_SELL)=="ENTRY SELL","VIS-009aa",
           "entry-zone label carries the side");

   //--- plan objects share the plan id but never collide on names
   string e=SmcObjectName(SMC_OK_ENTRY_ZONE,"EURUSD",PERIOD_M15,5);
   string s=SmcObjectName(SMC_OK_STOP_LOSS,"EURUSD",PERIOD_M15,5);
   string g=SmcObjectName(SMC_OK_TAKE_PROFIT,"EURUSD",PERIOD_M15,5);
   t.Check(e!=s && e!=g && s!=g,"VIS-009ab",
           "entry / stop / target objects of one plan never collide");

   objs.Destroy();
  }

//+------------------------------------------------------------------+
//| Entry point                                                      |
//+------------------------------------------------------------------+
void RunVisualTests(CSMCTestRunner &t)
  {
   t.Info("naming scheme: SMC_<KIND>_<SYMBOL>_<TF>_<ID>  e.g. SMC_OB_EURUSD_M15_42");
   t.Info("style tokens: ChartStyles.mqh (pure, chart-free)");

   VisualTest_Names(t);              // VIS-001..
   VisualTest_OrderBlockStyles(t);   // VIS-002..
   VisualTest_StructureStyles(t);    // VIS-003..
   VisualTest_BreakGate(t);          // VIS-004..
   VisualTest_FvgStyles(t);          // VIS-005..
   VisualTest_StyleCache(t);         // VIS-006..
   VisualTest_Ownership(t);          // VIS-007..
   VisualTest_CompactMode(t);        // VIS-008..
   VisualTest_SupportingContract(t); // VIS-009..
  }

#endif // SMC_TEST_VISUAL_MQH
//+------------------------------------------------------------------+
