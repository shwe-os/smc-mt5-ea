//+------------------------------------------------------------------+
//|                                                  Test_Zones.mqh |
//|  SMC Multi-Symbol EA — unit tests for the Zones modules:          |
//|      CFVGDetector, COrderBlockDetector, COrderBlockManager,      |
//|      CPOIManager                                                 |
//|                                                                  |
//|  Entry point:  void RunZoneTests(CSMCTestRunner &t)               |
//|                                                                  |
//|  Every fixture is built with CSMCBars (deterministic synthetic    |
//|  CHRONOLOGICAL bars: index 0 = oldest, all bars CLOSED), so the   |
//|  tests need no broker connection and no market history.           |
//|                                                                  |
//|  Required IDs covered: STR-014 .. STR-020. Extra IDs added by     |
//|  this file: FVG-001..FVG-004 (fair value gap), OBX-001..OBX-007   |
//|  (detector/gate details) and POI-001..POI-002 (POI manager).      |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_ZONES_MQH
#define SMC_TEST_ZONES_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Zones/FVGDetector.mqh>
#include <SMC/Zones/OrderBlockDetector.mqh>
#include <SMC/Zones/OrderBlockManager.mqh>
#include <SMC/Zones/POIManager.mqh>

//+------------------------------------------------------------------+
//| Fixture helpers                                                  |
//+------------------------------------------------------------------+
#define ZONE_T_STEP  900                       // 15-minute synthetic bars
#define ZONE_T_OB_HIGH 1.1000                  // demand OB candle: wick high
#define ZONE_T_OB_LOW  1.0950                  // demand OB candle: wick low
#define ZONE_T_OB_BODY_TOP 1.0990              // demand OB candle: body top
#define ZONE_T_OB_BODY_BOT 1.0955              // demand OB candle: body bottom

datetime ZoneT_Time(const datetime t0, const int idx)
  {
   return((datetime)((long)t0+(long)idx*(long)ZONE_T_STEP));
  }

//--- append one bar whose open time is derived from its own index
void ZoneT_Add(CSMCBars &bars, const datetime t0, const double o, const double h,
               const double l, const double c)
  {
   bars.Add(o,h,l,c,ZoneT_Time(t0,bars.Count()));
  }

//--- flat context @1.1000, then a bearish FULL-RANGE demand OB candle.
//    After this call the OB candle sits at index `contextBars`.
void ZoneT_BeginDemandSeries(CSMCBars &bars, const datetime t0, const int contextBars)
  {
   bars.Clear();
   for(int i=0; i<contextBars; i++)
      ZoneT_Add(bars,t0,1.1000,1.1001,0.9999,1.1000);
   ZoneT_Add(bars,t0,1.0990,ZONE_T_OB_HIGH,ZONE_T_OB_LOW,ZONE_T_OB_BODY_BOT);
  }

//--- deterministic zeroing + fill of a value struct (no struct ctors in MQL5)
void ZoneT_MakeOb(SOrderBlock &ob, const ENUM_TRADE_SIDE side, const double low,
                  const double high, const SMCId id, const datetime when)
  {
   ob.id                   = id;
   ob.side                 = side;
   ob.time                 = when;
   ob.barIndex             = 0;
   ob.high                 = high;
   ob.low                  = low;
   ob.open                 = high;
   ob.close                = low;
   ob.state                = OB_FRESH;
   ob.displacementConfirmed= false;
   ob.bosConfirmed         = false;
   ob.fvgConfirmed         = false;
   ob.liquidityHunted      = false;
   ob.htfBiasValid         = false;
   ob.linkedBosId          = SMC_ID_NONE;
   ob.linkedFvgId          = SMC_ID_NONE;
   ob.linkedLiquidityId    = SMC_ID_NONE;
   ob.mitigatedTime        = 0;
   ob.mitigationPrice      = 0.0;
   ob.touchCount           = 0;
   ob.volumeRatio          = 0.0;
   ob.htfBiasAtCreation    = STRUCT_UNKNOWN;
   ob.fromM15              = false;
  }

void ZoneT_MakeFvg(SFVG &f, const bool bullish, const double lower, const double upper,
                   const SMCId id, const datetime when)
  {
   f.id         = id;
   f.bullish    = bullish;
   f.time       = when;
   f.barIndex   = 0;
   f.upper      = upper;
   f.lower      = lower;
   f.filled     = false;
   f.filledTime = 0;
   f.sourceObId = SMC_ID_NONE;
  }

void ZoneT_MakePoi(SPOI &p, const ENUM_TRADE_SIDE side, const double lower, const double upper,
                   const ENUM_MARKET_STRUCTURE bias, const bool active)
  {
   p.id          = 1;
   p.obId        = SMC_ID_NONE;
   p.fvgId       = SMC_ID_NONE;
   p.side        = side;
   p.upper       = upper;
   p.lower       = lower;
   p.timeframe   = PERIOD_M15;
   p.htfBias     = bias;
   p.createdTime = 0;
   p.active      = active;
  }

//+------------------------------------------------------------------+
//| FVG-001 / FVG-002 / FVG-003 / FVG-004 — fair value gap engine     |
//+------------------------------------------------------------------+
void ZoneTest_Fvg(CSMCTestRunner &t)
  {
   t.Suite("Zones / FVG");

   const datetime t0 = D'2026.01.05 00:00';
   MqlRates rates[];
   SFVG found[];

   //--- FVG-001: a bullish three-candle imbalance is detected with the
   //    empty space between candle[i-2].high and candle[i].low.
   CSMCBars bull;
   ZoneT_Add(bull,t0,1.1000,1.1005,1.0995,1.1000);
   ZoneT_Add(bull,t0,1.1000,1.1012,1.1000,1.1010);
   ZoneT_Add(bull,t0,1.1010,1.1025,1.1010,1.1020);
   int total = bull.Count();
   bull.Get(rates);

   SFVG g1;
   const bool haveBull = CFVGDetector::DetectAt(rates,total,2,g1);
   t.CheckTrue(haveBull,"FVG-001a","bullish FVG detected at the completing bar");
   t.CheckTrue(g1.bullish,"FVG-001b","gap flagged bullish");
   t.CheckNear(g1.upper,1.1010,1e-9,"FVG-001c","bullish gap upper = candle[i].low");
   t.CheckNear(g1.lower,1.1005,1e-9,"FVG-001d","bullish gap lower = candle[i-2].high");
   t.CheckInt((long)g1.barIndex,2,"FVG-001e","gap barIndex = completing candle");
   t.CheckTrue(g1.time==bull.TimeAt(2),"FVG-001f","gap time = completing candle open time");
   t.CheckTrue(g1.id!=SMC_ID_NONE,"FVG-001g","gap carries a deterministic id");
   t.CheckFalse(g1.filled,"FVG-001h","newly detected gap is not filled");
   t.CheckFalse(CFVGDetector::DetectAt(rates,total,1,g1),"FVG-001i","idx<2 cannot complete a gap");

   int n = CFVGDetector::DetectAll(rates,total,found,8);
   t.CheckInt((long)n,1,"FVG-001j","DetectAll emits exactly one gap");
   if(n>0)
     {
      t.CheckNear(found[0].upper,1.1010,1e-9,"FVG-001k","DetectAll gap upper matches DetectAt");
      t.CheckNear(found[0].lower,1.1005,1e-9,"FVG-001l","DetectAll gap lower matches DetectAt");
     }
   else
      t.CheckFalse(true,"FVG-001k","DetectAll gap upper matches DetectAt");
   t.CheckInt((long)CFVGDetector::DetectAll(rates,total,found,0),0,"FVG-001m",
              "maxOut=0 emits nothing");

   //--- FVG-002: a bearish imbalance is detected with the inverted geometry.
   CSMCBars bear;
   ZoneT_Add(bear,t0,1.1020,1.1025,1.1015,1.1020);
   ZoneT_Add(bear,t0,1.1020,1.1020,1.1002,1.1005);
   ZoneT_Add(bear,t0,1.1005,1.1008,1.0995,1.1000);
   total = bear.Count();
   bear.Get(rates);

   SFVG g2;
   const bool haveBear = CFVGDetector::DetectAt(rates,total,2,g2);
   t.CheckTrue(haveBear,"FVG-002a","bearish FVG detected at the completing bar");
   t.CheckFalse(g2.bullish,"FVG-002b","gap flagged bearish");
   t.CheckNear(g2.upper,1.1015,1e-9,"FVG-002c","bearish gap upper = candle[i-2].low");
   t.CheckNear(g2.lower,1.1008,1e-9,"FVG-002d","bearish gap lower = candle[i].high");

   //--- FVG-003: a later candle trading fully back through the zone fills it.
   datetime filledTime = 0;
   t.CheckFalse(CFVGDetector::IsFilled(rates,total,g2,filledTime),"FVG-003a",
                "gap is unfilled while no later candle returns into it");
   t.CheckInt((long)filledTime,0,"FVG-003b","filledTime stays unset while unfilled");

   ZoneT_Add(bear,t0,1.1000,1.1020,1.0998,1.1018);   // rallies through the gap
   total = bear.Count();
   bear.Get(rates);
   t.CheckTrue(CFVGDetector::IsFilled(rates,total,g2,filledTime),"FVG-003c",
               "bearish gap filled once a later candle reaches its far edge");
   t.CheckTrue(filledTime==bear.TimeAt(3),"FVG-003d",
               "filledTime = open time of the filling candle");

   //--- FVG-004: strategy-side existence query filters filled / stale /
   //    wrong-direction gaps and requires price overlap.
   SFVG list[3];
   ZoneT_MakeFvg(list[0],true,1.1000,1.1010,101,ZoneT_Time(t0,0));
   ZoneT_MakeFvg(list[1],true,1.1000,1.1010,102,ZoneT_Time(t0,5));
   list[1].filled = true;                            // already rebalanced
   ZoneT_MakeFvg(list[2],false,1.1000,1.1010,103,ZoneT_Time(t0,6));

   SMCId fvgId = SMC_ID_NONE;
   t.CheckTrue(CFVGDetector::HasValidFvg(list,3,SIDE_BUY,1.0995,1.1015,ZoneT_Time(t0,0),fvgId),
               "FVG-004a","unfilled bullish gap overlapping the retest band is found");
   t.CheckInt((long)fvgId,101,"FVG-004b","filled newer gap is skipped in favour of the valid one");
   t.CheckFalse(CFVGDetector::HasValidFvg(list,3,SIDE_BUY,1.0995,1.1015,ZoneT_Time(t0,1),fvgId),
                "FVG-004c","stale gap (older than notOlderThan) is rejected");
   t.CheckTrue(CFVGDetector::HasValidFvg(list,3,SIDE_SELL,1.0995,1.1015,ZoneT_Time(t0,0),fvgId),
               "FVG-004d","bearish gap is valid for a sell setup");
   t.CheckInt((long)fvgId,103,"FVG-004e","sell setup picks the bearish gap");
   t.CheckFalse(CFVGDetector::HasValidFvg(list,3,SIDE_BUY,1.2000,1.2100,ZoneT_Time(t0,0),fvgId),
                "FVG-004f","gap nowhere near the price band is rejected");
   t.CheckInt((long)fvgId,0,"FVG-004g","fvgId reset to SMC_ID_NONE on failure");
   t.CheckFalse(CFVGDetector::HasValidFvg(list,0,SIDE_BUY,1.0995,1.1015,0,fvgId),
                "FVG-004h","empty gap list reports no valid gap");
  }

//+------------------------------------------------------------------+
//| STR-014 — OB zone is the FULL candle High-Low range               |
//+------------------------------------------------------------------+
void ZoneTest_Str014(CSMCTestRunner &t)
  {
   t.Suite("Zones / OB zone (spec 1.4)");

   const datetime t0 = D'2026.01.05 00:00';
   CSMCBars bars;
   ZoneT_BeginDemandSeries(bars,t0,3);                  // OB candle at index 3
   const int obIdx = 3;

   MqlRates rates[];
   bars.Get(rates);
   const int total = ArraySize(rates);

   SOrderBlock ob;
   const bool built = COrderBlockDetector::BuildCandidate(rates,total,obIdx,SIDE_BUY,ob);
   t.CheckTrue(built,"STR-014a","candidate OB built from the opposite-direction candle");
   t.CheckNear(ob.high,ZONE_T_OB_HIGH,1e-9,"STR-014b","OB zone upper = candle High (full range)");
   t.CheckNear(ob.low,ZONE_T_OB_LOW,1e-9,"STR-014c","OB zone lower = candle Low (full range)");
   t.CheckTrue(ob.high>ZONE_T_OB_BODY_TOP,"STR-014d",
               "zone upper includes the wick, not just the body top");
   t.CheckTrue(ob.low<ZONE_T_OB_BODY_BOT,"STR-014e",
               "zone lower includes the wick, not just the body bottom");
   t.CheckInt((long)ob.state,(long)OB_CANDIDATE,"STR-014f","candidate starts in OB_CANDIDATE state");
   t.CheckInt((long)ob.barIndex,obIdx,"STR-014g","barIndex points at the OB candle");
   t.CheckTrue(ob.time==bars.TimeAt(obIdx),"STR-014h","OB time = OB candle open time");
   t.CheckTrue(ob.side==SIDE_BUY,"STR-014i","OB side = trade side (demand for a buy)");
  }

//+------------------------------------------------------------------+
//| STR-015 — first subsequent wick entering the zone mitigates it    |
//+------------------------------------------------------------------+
void ZoneTest_Str015(CSMCTestRunner &t)
  {
   t.Suite("Zones / OB mitigation (first wick touch)");

   const datetime t0 = D'2026.01.05 00:00';
   CSMCBars bars;
   ZoneT_BeginDemandSeries(bars,t0,3);
   const int obIdx = 3;
   ZoneT_Add(bars,t0,1.1005,1.1010,1.0980,1.1005);      // wick enters the zone
   const int touchIdx = 4;
   ZoneT_Add(bars,t0,1.1005,1.1035,1.1012,1.1030);      // later bar, no touch

   MqlRates rates[];
   bars.Get(rates);
   const int total = ArraySize(rates);

   COrderBlockManager mgr;
   t.CheckTrue(mgr.Init(8),"STR-015a","manager initialises");

   SOrderBlock ob;
   COrderBlockDetector::BuildCandidate(rates,total,obIdx,SIDE_BUY,ob);
   const SMCId id = mgr.Register(ob);
   t.CheckTrue(id!=SMC_ID_NONE,"STR-015b","validated OB registered");
   t.CheckTrue(mgr.IsFresh(id),"STR-015c","registered OB is fresh");

   t.CheckInt((long)mgr.UpdateOnBar(rates,touchIdx),1,"STR-015d",
              "the first wick-touch bar newly mitigates exactly one OB");

   SOrderBlock got;
   t.CheckTrue(mgr.GetById(id,got),"STR-015e","mitigated OB still addressable by id");
   t.CheckInt((long)got.state,(long)OB_MITIGATED,"STR-015f","OB state = OB_MITIGATED");
   t.CheckFalse(mgr.IsFresh(id),"STR-015g","mitigated OB is no longer fresh");
   t.CheckTrue(got.mitigatedTime==bars.TimeAt(touchIdx),"STR-015h",
               "mitigatedTime = open time of the touching candle");
   t.CheckNear(got.mitigationPrice,ZONE_T_OB_HIGH,1e-9,"STR-015i",
               "demand zone records the upper edge as the first-touch price");
   t.CheckInt(got.touchCount,1,"STR-015j","touchCount = 1 after the first touch");

   t.CheckInt((long)mgr.UpdateOnBar(rates,5),0,"STR-015k","non-touching bar mitigates nothing");
   t.CheckFalse(mgr.IsFresh(id),"STR-015l","mitigated OB never becomes fresh again");
  }

//+------------------------------------------------------------------+
//| STR-016 — a PARTIAL wick touch is enough (no full fill required)  |
//+------------------------------------------------------------------+
void ZoneTest_Str016(CSMCTestRunner &t)
  {
   t.Suite("Zones / OB partial touch");

   const datetime t0 = D'2026.01.05 00:00';
   CSMCBars bars;
   ZoneT_BeginDemandSeries(bars,t0,3);
   const int obIdx = 3;
   //--- low pokes only 10 of the zone's 50 points; the bar closes above it
   ZoneT_Add(bars,t0,1.1002,1.1008,1.0990,1.1004);
   const int touchIdx = 4;

   MqlRates rates[];
   bars.Get(rates);
   const int total = ArraySize(rates);

   COrderBlockManager mgr;
   t.CheckTrue(mgr.Init(8),"STR-016a","manager initialises");

   SOrderBlock ob;
   COrderBlockDetector::BuildCandidate(rates,total,obIdx,SIDE_BUY,ob);
   const SMCId id = mgr.Register(ob);

   const MqlRates touchBar = rates[touchIdx];
   t.CheckTrue(touchBar.low>ob.low,"STR-016b",
               "fixture really is a partial touch (wick never reaches the zone low)");
   t.CheckTrue(touchBar.close>ZONE_T_OB_HIGH,"STR-016c",
               "fixture closes back above the zone (no full fill)");

   t.CheckInt((long)mgr.UpdateOnBar(rates,touchIdx),1,"STR-016d",
              "partial wick touch still mitigates the OB");
   SOrderBlock got;
   mgr.GetById(id,got);
   t.CheckInt((long)got.state,(long)OB_MITIGATED,"STR-016e",
              "OB mitigated on a partial touch, no full fill required");
   t.CheckFalse(mgr.IsFresh(id),"STR-016f","partially mitigated OB is not fresh");
  }

//+------------------------------------------------------------------+
//| STR-017 — no price interaction => the OB stays FRESH              |
//+------------------------------------------------------------------+
void ZoneTest_Str017(CSMCTestRunner &t)
  {
   t.Suite("Zones / OB untouched");

   const datetime t0 = D'2026.01.05 00:00';
   CSMCBars bars;
   ZoneT_BeginDemandSeries(bars,t0,3);
   const int obIdx = 3;
   ZoneT_Add(bars,t0,1.1010,1.1030,1.1005,1.1025);      // stays above the zone
   ZoneT_Add(bars,t0,1.1025,1.1040,1.1018,1.1035);

   MqlRates rates[];
   bars.Get(rates);
   const int total = ArraySize(rates);

   COrderBlockManager mgr;
   t.CheckTrue(mgr.Init(8),"STR-017a","manager initialises");

   SOrderBlock ob;
   COrderBlockDetector::BuildCandidate(rates,total,obIdx,SIDE_BUY,ob);
   const SMCId id = mgr.Register(ob);

   t.CheckInt((long)mgr.UpdateOnBar(rates,4),0,"STR-017b","untouched bar mitigates nothing");
   t.CheckInt((long)mgr.UpdateOnBar(rates,5),0,"STR-017c","second untouched bar mitigates nothing");

   SOrderBlock got;
   mgr.GetById(id,got);
   t.CheckInt((long)got.state,(long)OB_FRESH,"STR-017d","OB remains OB_FRESH");
   t.CheckTrue(mgr.IsFresh(id),"STR-017e","IsFresh reports true");
   t.CheckInt(got.touchCount,0,"STR-017f","touchCount stays zero");
   t.CheckInt((long)got.mitigatedTime,0,"STR-017g","no mitigatedTime recorded");
  }

//+------------------------------------------------------------------+
//| STR-018 — restart after mitigation => mitigated state restored    |
//+------------------------------------------------------------------+
void ZoneTest_Str018(CSMCTestRunner &t)
  {
   t.Suite("Zones / OB persistence across restart");

   const datetime t0 = D'2026.01.05 00:00';
   CSMCBars bars;
   ZoneT_BeginDemandSeries(bars,t0,3);
   const int obIdx = 3;
   ZoneT_Add(bars,t0,1.1005,1.1010,1.0980,1.1005);      // mitigation bar
   const int touchIdx = 4;
   ZoneT_Add(bars,t0,1.1002,1.1014,1.0992,1.1008);      // later retest bar
   const int retestIdx = 5;

   MqlRates rates[];
   bars.Get(rates);
   const int total = ArraySize(rates);

   //--- session 1: OB gets mitigated
   COrderBlockManager before;
   t.CheckTrue(before.Init(8),"STR-018a","first manager session initialises");
   SOrderBlock ob;
   COrderBlockDetector::BuildCandidate(rates,total,obIdx,SIDE_BUY,ob);
   const SMCId id = before.Register(ob);
   before.UpdateOnBar(rates,touchIdx);

   SOrderBlock persisted;
   t.CheckTrue(before.GetById(id,persisted),"STR-018b","persisted record read back");
   t.CheckInt((long)persisted.state,(long)OB_MITIGATED,"STR-018c",
              "record persisted in OB_MITIGATED state");

   //--- session 2: "restart" — a NEW manager is rebuilt from the persisted
   //    record. Its state must be honoured, not reset to fresh.
   COrderBlockManager after;
   t.CheckTrue(after.Init(8),"STR-018d","second manager session initialises");
   SOrderBlock restored = persisted;                    // struct copy
   const SMCId rid = after.Register(restored);
   t.CheckTrue(rid!=SMC_ID_NONE,"STR-018e","persisted OB re-registered after restart");
   t.CheckInt((long)rid,(long)persisted.id,"STR-018f","persisted id is stable across the restart");

   SOrderBlock back;
   t.CheckTrue(after.GetById(rid,back),"STR-018g","restored OB addressable by its id");
   t.CheckInt((long)back.state,(long)OB_MITIGATED,"STR-018h",
              "mitigated state restored (never resurrected as fresh)");
   t.CheckFalse(after.IsFresh(rid),"STR-018i","restored OB is not fresh");
   t.CheckTrue(back.mitigatedTime==persisted.mitigatedTime,"STR-018j",
               "mitigatedTime survives the restart");
   t.CheckNear(back.mitigationPrice,persisted.mitigationPrice,1e-9,"STR-018k",
               "mitigationPrice survives the restart");
   t.CheckInt(back.touchCount,persisted.touchCount,"STR-018l",
              "touchCount survives the restart");

   //--- replaying the bars must not re-mitigate or resurrect freshness
   t.CheckInt((long)after.UpdateOnBar(rates,touchIdx),0,"STR-018m",
              "replayed mitigation bar newly mitigates nothing");
   t.CheckInt((long)after.UpdateOnBar(rates,retestIdx),0,"STR-018n",
              "later retest bar newly mitigates nothing");
   after.GetById(rid,back);
   t.CheckInt((long)back.state,(long)OB_MITIGATED,"STR-018o",
              "state is still OB_MITIGATED after replay");
   t.CheckTrue(back.mitigatedTime==persisted.mitigatedTime,"STR-018p",
               "mitigatedTime is never rewritten by later bars");
   t.CheckFalse(after.IsFresh(rid),"STR-018q","freshness is never restored");
  }

//+------------------------------------------------------------------+
//| STR-019 / STR-020 and OBX-001..004 — qualification gate           |
//+------------------------------------------------------------------+
void ZoneTest_ObGate(CSMCTestRunner &t)
  {
   t.Suite("Zones / OB qualification gate");

   const datetime t0 = D'2026.01.05 00:00';
   CSMCBars bars;
   ZoneT_BeginDemandSeries(bars,t0,3);
   const int obIdx = 3;

   MqlRates rates[];
   bars.Get(rates);
   const int total = ArraySize(rates);

   SOrderBlock ob;
   COrderBlockDetector::BuildCandidate(rates,total,obIdx,SIDE_BUY,ob);

   ENUM_REJECT_REASON reason = REJ_NONE;

   //--- STR-019: a qualifying OB without the required FVG is rejected
   bool ok = COrderBlockDetector::Validate(ob,true,true,false,true,
                                           STRUCT_BULLISH,SIDE_BUY,reason);
   t.CheckFalse(ok,"STR-019a","qualifying OB without FVG is rejected");
   t.CheckInt((long)reason,(long)REJ_FVG_NOT_VALID,"STR-019b",
              "reject reason = REJ_FVG_NOT_VALID");

   //--- STR-020: missing displacement and missing BOS both reject
   ok = COrderBlockDetector::Validate(ob,false,true,true,true,
                                      STRUCT_BULLISH,SIDE_BUY,reason);
   t.CheckFalse(ok,"STR-020a","OB without displacement is rejected");
   t.CheckInt((long)reason,(long)REJ_OB_NOT_VALID,"STR-020b",
              "reject reason = REJ_OB_NOT_VALID (no displacement)");

   ok = COrderBlockDetector::Validate(ob,true,false,true,true,
                                      STRUCT_BULLISH,SIDE_BUY,reason);
   t.CheckFalse(ok,"STR-020c","displacement without the required BOS is rejected");
   t.CheckInt((long)reason,(long)REJ_BOS_NOT_CONFIRMED,"STR-020d",
              "reject reason = REJ_BOS_NOT_CONFIRMED");

   //--- OBX-001: full evidence is accepted
   reason = REJ_FVG_NOT_VALID;                          // dirty on purpose
   ok = COrderBlockDetector::Validate(ob,true,true,true,true,
                                      STRUCT_BULLISH,SIDE_BUY,reason);
   t.CheckTrue(ok,"OBX-001a","fully evidenced OB is accepted");
   t.CheckInt((long)reason,(long)REJ_NONE,"OBX-001b","reason reset to REJ_NONE on success");

   //--- OBX-002: liquidity sweep is mandatory
   ok = COrderBlockDetector::Validate(ob,true,true,true,false,
                                      STRUCT_BULLISH,SIDE_BUY,reason);
   t.CheckFalse(ok,"OBX-002a","OB without a liquidity hunt is rejected");
   t.CheckInt((long)reason,(long)REJ_NO_LIQUIDITY_SWEEP,"OBX-002b",
              "reject reason = REJ_NO_LIQUIDITY_SWEEP");

   //--- OBX-003: HTF bias must match the side
   ok = COrderBlockDetector::Validate(ob,true,true,true,true,
                                      STRUCT_BEARISH,SIDE_BUY,reason);
   t.CheckFalse(ok,"OBX-003a","buy OB against bearish HTF bias is rejected");
   t.CheckInt((long)reason,(long)REJ_NO_HTF_BIAS,"OBX-003b","reject reason = REJ_NO_HTF_BIAS");

   //--- OBX-004: degenerate zone (high == low) is rejected
   SOrderBlock flat = ob;
   flat.high = flat.low;
   ok = COrderBlockDetector::Validate(flat,true,true,true,true,
                                      STRUCT_BULLISH,SIDE_BUY,reason);
   t.CheckFalse(ok,"OBX-004a","zero-height OB zone is rejected");
   t.CheckInt((long)reason,(long)REJ_OB_NOT_VALID,"OBX-004b",
              "reject reason = REJ_OB_NOT_VALID (degenerate zone)");
  }

//+------------------------------------------------------------------+
//| OBX-005..007 — detector / manager helpers                        |
//+------------------------------------------------------------------+
void ZoneTest_ObHelpers(CSMCTestRunner &t)
  {
   t.Suite("Zones / OB detector + manager helpers");

   const datetime t0 = D'2026.01.05 00:00';

   //--- OBX-005: last opposite-direction candle before the displacement
   CSMCBars bars;
   ZoneT_Add(bars,t0,1.1000,1.1002,1.0998,1.1000);      // 0 flat
   ZoneT_Add(bars,t0,1.1000,1.1010,1.0998,1.1008);      // 1 bullish
   ZoneT_Add(bars,t0,1.1008,1.1009,1.0990,1.0992);      // 2 bearish (candidate OB)
   ZoneT_Add(bars,t0,1.0992,1.1030,1.0992,1.1028);      // 3 bullish displacement

   MqlRates rates[];
   bars.Get(rates);
   const int total = ArraySize(rates);

   t.CheckInt(COrderBlockDetector::FindLastOppositeCandle(rates,total,3,SIDE_BUY),2,
              "OBX-005a","buy OB = last bearish candle before the bullish displacement");
   t.CheckInt(COrderBlockDetector::FindLastOppositeCandle(rates,total,3,SIDE_SELL),1,
              "OBX-005b","sell OB = last bullish candle before the bullish displacement");
   t.CheckInt(COrderBlockDetector::FindLastOppositeCandle(rates,total,0,SIDE_BUY),-1,
              "OBX-005c","no opposite candle exists before index 0");

   //--- OBX-006: displacement leg is directional + monotonic
   t.CheckTrue(COrderBlockDetector::IsDisplacement(rates,total,3,3,SIDE_BUY),
               "OBX-006a","single strong bullish candle is displacement");
   t.CheckFalse(COrderBlockDetector::IsDisplacement(rates,total,2,3,SIDE_BUY),
                "OBX-006b","window containing a bearish candle is not displacement");
   t.CheckFalse(COrderBlockDetector::IsDisplacement(rates,total,0,3,SIDE_SELL),
                "OBX-006c","rising window is not bearish displacement");
   t.CheckFalse(COrderBlockDetector::IsDisplacement(rates,total,3,1,SIDE_BUY),
                "OBX-006d","reversed window is rejected");

   //--- OBX-007: FindFreshest only returns fresh blocks that overlap
   CSMCBars mb;
   ZoneT_Add(mb,t0,1.0920,1.0921,1.0919,1.0920);        // 0 older OB anchor
   ZoneT_Add(mb,t0,1.0970,1.0971,1.0969,1.0970);        // 1 newer OB anchor
   ZoneT_Add(mb,t0,1.0970,1.1020,1.0960,1.1010);        // 2 touches the newer zone only
   MqlRates mr[];
   mb.Get(mr);
   const int mtotal = ArraySize(mr);

   COrderBlockManager mgr;
   t.CheckTrue(mgr.Init(8),"OBX-007a","manager initialises");

   SOrderBlock older;
   ZoneT_MakeOb(older,SIDE_BUY,1.0900,1.0950,SMC_ID_NONE,mb.TimeAt(0));
   SOrderBlock newer;
   ZoneT_MakeOb(newer,SIDE_BUY,1.0950,1.1000,SMC_ID_NONE,mb.TimeAt(1));

   const SMCId idOlder = mgr.Register(older);
   const SMCId idNewer = mgr.Register(newer);
   t.CheckTrue(idOlder!=idNewer,"OBX-007b","each registered OB gets a distinct id");

   SOrderBlock hit;
   t.CheckTrue(mgr.FindFreshest(SIDE_BUY,1.0940,1.0960,hit),"OBX-007c",
               "freshest fresh OB overlapping the band is found");
   t.CheckInt((long)hit.id,(long)idNewer,"OBX-007d","the newest fresh OB wins");
   t.CheckFalse(mgr.FindFreshest(SIDE_SELL,1.0940,1.0960,hit),"OBX-007e",
                "no fresh sell OB exists");

   mgr.UpdateOnBar(mr,2);                               // mitigates the newer OB
   t.CheckTrue(mgr.FindFreshest(SIDE_BUY,1.0940,1.0960,hit),"OBX-007f",
               "mitigated OB is skipped, the older fresh OB is returned");
   t.CheckInt((long)hit.id,(long)idOlder,"OBX-007g","fallback is the remaining fresh OB");
   t.CheckFalse(mgr.IsFresh(idNewer),"OBX-007h","mitigated OB is not fresh");
   t.CheckTrue(mgr.IsFresh(idOlder),"OBX-007i","untouched OB is still fresh");

   //--- capacity / misuse guards
   COrderBlockManager bad;
   t.CheckFalse(bad.Init(0),"OBX-007j","Init(0) is rejected");
   t.CheckInt(mgr.Count(),2,"OBX-007k","both blocks are stored");
   mgr.Reset();
   t.CheckInt(mgr.Count(),0,"OBX-007l","Reset clears the store");
  }

//+------------------------------------------------------------------+
//| POI-001 / POI-002 — point-of-interest manager                    |
//+------------------------------------------------------------------+
void ZoneTest_Poi(CSMCTestRunner &t)
  {
   t.Suite("Zones / POI");

   const datetime t0 = D'2026.01.05 00:00';

   //--- POI-001: zone is the UNION of the OB zone and the FVG zone,
   //    and FindContaining filters on side + HTF bias + price.
   CPOIManager poi;
   t.CheckTrue(poi.Init(8),"POI-001a","POI manager initialises");

   SOrderBlock demand;
   ZoneT_MakeOb(demand,SIDE_BUY,1.1000,1.1010,501,t0);
   SFVG demandFvg;
   ZoneT_MakeFvg(demandFvg,true,1.0990,1.1004,601,t0);
   const SMCId buyPoi = poi.Register(demand,demandFvg,PERIOD_H1,STRUCT_BULLISH);
   t.CheckTrue(buyPoi!=SMC_ID_NONE,"POI-001b","OB+FVG POI registered");

   SOrderBlock supply;
   ZoneT_MakeOb(supply,SIDE_SELL,1.1050,1.1060,502,ZoneT_Time(t0,1));
   const SMCId sellPoi = poi.Register(supply,PERIOD_H1,STRUCT_BEARISH);
   t.CheckTrue(sellPoi!=SMC_ID_NONE,"POI-001c","OB-only POI registered");

   SPOI rec;
   t.CheckTrue(poi.GetById(buyPoi,rec),"POI-001d","POI read back by id");
   t.CheckNear(rec.upper,1.1010,1e-9,"POI-001e","POI upper = max(OB high, FVG upper)");
   t.CheckNear(rec.lower,1.0990,1e-9,"POI-001f","POI lower = min(OB low, FVG lower)");
   t.CheckInt((long)rec.obId,501,"POI-001g","POI references its OB");
   t.CheckInt((long)rec.fvgId,601,"POI-001h","POI references its FVG");
   t.CheckTrue(rec.active,"POI-001i","registered POI is active");
   t.CheckTrue(rec.side==SIDE_BUY,"POI-001j","POI side = OB side");
   t.CheckTrue(rec.htfBias==STRUCT_BULLISH,"POI-001k","POI carries the HTF bias");
   t.CheckTrue(rec.timeframe==PERIOD_H1,"POI-001l","POI carries the HTF timeframe");

   t.CheckTrue(poi.GetById(sellPoi,rec),"POI-001m","OB-only POI read back");
   t.CheckNear(rec.upper,1.1060,1e-9,"POI-001n","OB-only POI upper = OB high");
   t.CheckNear(rec.lower,1.1050,1e-9,"POI-001o","OB-only POI lower = OB low");
   t.CheckInt((long)rec.fvgId,0,"POI-001p","OB-only POI has no FVG reference");

   SPOI hit;
   t.CheckTrue(poi.FindContaining(1.1002,SIDE_BUY,STRUCT_BULLISH,hit),"POI-001q",
               "price inside the demand POI with matching bias is found");
   t.CheckInt((long)hit.id,(long)buyPoi,"POI-001r","the demand POI is returned");
   t.CheckFalse(poi.FindContaining(1.1002,SIDE_BUY,STRUCT_BEARISH,hit),"POI-001s",
                "bias mismatch is rejected");
   t.CheckFalse(poi.FindContaining(1.1002,SIDE_SELL,STRUCT_BULLISH,hit),"POI-001t",
                "side mismatch is rejected");
   t.CheckFalse(poi.FindContaining(1.1100,SIDE_BUY,STRUCT_BULLISH,hit),"POI-001u",
                "price outside every POI is rejected");
   t.CheckTrue(poi.Deactivate(buyPoi),"POI-001v","POI deactivated");
   t.CheckFalse(poi.FindContaining(1.1002,SIDE_BUY,STRUCT_BULLISH,hit),"POI-001w",
                "deactivated POI is no longer returned");

   //--- POI-002: tested-and-reacted requires an entry into the zone AND a
   //    close back outside it in the trade direction.
   CSMCBars bars;
   ZoneT_Add(bars,t0,1.1020,1.1025,1.1003,1.1018);      // 0 buy: enters, closes above
   ZoneT_Add(bars,t0,1.1010,1.1012,1.1001,1.1006);      // 1 buy: enters, closes inside
   ZoneT_Add(bars,t0,1.1050,1.1060,1.1020,1.1055);      // 2 buy: never enters
   ZoneT_Add(bars,t0,1.0995,1.1008,1.0980,1.0990);      // 3 sell: enters, closes below
   ZoneT_Add(bars,t0,1.0995,1.1008,1.0998,1.1005);      // 4 sell: enters, closes inside
   MqlRates rates[];
   bars.Get(rates);

   SPOI zone;
   ZoneT_MakePoi(zone,SIDE_BUY,1.1000,1.1010,STRUCT_BULLISH,true);

   t.CheckTrue(CPOIManager::TestedAndReacted(rates,0,zone,SIDE_BUY),"POI-002a",
               "buy POI tested: wick entered, closed back above the zone");
   t.CheckFalse(CPOIManager::TestedAndReacted(rates,1,zone,SIDE_BUY),"POI-002b",
                "buy POI not reacted: candle closed inside the zone");
   t.CheckFalse(CPOIManager::TestedAndReacted(rates,2,zone,SIDE_BUY),"POI-002c",
                "buy POI not tested: price never entered the zone");
   t.CheckTrue(CPOIManager::TestedAndReacted(rates,3,zone,SIDE_SELL),"POI-002d",
               "sell POI tested: wick entered, closed back below the zone");
   t.CheckFalse(CPOIManager::TestedAndReacted(rates,4,zone,SIDE_SELL),"POI-002e",
                "sell POI not reacted: candle closed inside the zone");
   t.CheckFalse(CPOIManager::TestedAndReacted(rates,0,zone,SIDE_NONE),"POI-002f",
                "undefined trade side is rejected");
   SPOI broken;
   ZoneT_MakePoi(broken,SIDE_BUY,1.1010,1.1010,STRUCT_BULLISH,true);
   t.CheckFalse(CPOIManager::TestedAndReacted(rates,0,broken,SIDE_BUY),"POI-002g",
                "degenerate POI zone is rejected");
  }

//+------------------------------------------------------------------+
//| Entry point                                                      |
//+------------------------------------------------------------------+
void RunZoneTests(CSMCTestRunner &t)
  {
   ZoneTest_Fvg(t);          // FVG-001..FVG-004
   ZoneTest_Str014(t);       // STR-014 OB zone = full High-Low range
   ZoneTest_Str015(t);       // STR-015 first wick touch mitigates
   ZoneTest_Str016(t);       // STR-016 partial touch still mitigates
   ZoneTest_Str017(t);       // STR-017 no interaction => fresh
   ZoneTest_Str018(t);       // STR-018 mitigated state restored on restart
   ZoneTest_ObGate(t);       // STR-019, STR-020, OBX-001..004
   ZoneTest_ObHelpers(t);    // OBX-005..007
   ZoneTest_Poi(t);          // POI-001..002
  }

#endif // SMC_TEST_ZONES_MQH
//+------------------------------------------------------------------+
