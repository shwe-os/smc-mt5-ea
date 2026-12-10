//+------------------------------------------------------------------+
//|                                              Test_Structure.mqh  |
//|  SMC Multi-Symbol EA — unit tests for the structure modules.      |
//|                                                                  |
//|  Acceptance tests covered here (IDs are contract):                |
//|    STR-001 strict pivot high vs 2 left / 2 right candles          |
//|    STR-002 potential pivot with only 1 closed right candle        |
//|    STR-003 pivot high equal to a neighbouring High                |
//|    STR-004 wick breaks swing high but closes below -> no BOS      |
//|    STR-005 close above swing high -> bullish BOS                  |
//|    STR-006 close below swing low  -> bearish BOS                  |
//|    STR-012 internal break does not change external bias           |
//|    STR-013 break against established direction -> CHoCH           |
//|                                                                  |
//|  Fixtures are synthetic (CSMCBars from TestFramework.mqh), fully  |
//|  deterministic and chronological, matching the project-wide        |
//|  "index 0 = oldest, every bar CLOSED" data convention.            |
//|                                                                  |
//|  NOTE: this file only has to COMPILE on this machine. The tests    |
//|  are executed by the unit-test EA on a terminal with a broker       |
//|  connection; compiling proves the API contract, not the results.  |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_STRUCTURE_MQH
#define SMC_TEST_STRUCTURE_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Structure/SwingDetector.mqh>
#include <SMC/Structure/BOSDetector.mqh>
#include <SMC/Structure/CHoCHDetector.mqh>
#include <SMC/Structure/InternalStructure.mqh>
#include <SMC/Structure/ExternalStructure.mqh>

//--- deterministic timestamps (2025-01-06 00:00 UTC, +15 min per bar)
#define SMC_STRUCT_TEST_EPOCH  1736121600

datetime SMCStructTest_T(const int bar)
  {
   return (datetime)((long)SMC_STRUCT_TEST_EPOCH+(long)bar*900);
  }

//--- fill a structure level by out-parameter (no struct returns needed)
void SMCStructTest_MakeLevel(SStructureLevel &lv, const SMCId id,
                             const ENUM_PIVOT_TYPE type, const double price,
                             const int barIndex, const ENUM_STRUCTURE_SCOPE scope)
  {
   lv.id         = id;
   lv.scope      = scope;
   lv.pivotType  = type;
   lv.price      = price;
   lv.time       = SMCStructTest_T(barIndex);
   lv.barIndex   = barIndex;
   lv.broken     = false;
   lv.brokenTime = 0;
  }

//--- 5 flat warm-up bars, then the bar under test at index 5
void SMCStructTest_SingleBarFixture(CSMCBars &b,
                                    const double o, const double h,
                                    const double l, const double c)
  {
   b.Clear();
   for(int i=0; i<5; i++)
      b.Add(1.2000,1.2010,1.1990,1.2000,SMCStructTest_T(i));
   b.Add(o,h,l,c,SMCStructTest_T(5));
  }

//+------------------------------------------------------------------+
//| STR-001 / STR-002 / STR-003 fixtures                             |
//+------------------------------------------------------------------+
void SMCStructTest_PivotHighSeries(CSMCBars &b)
  {
   //  bar 2 high 1.0300 exceeds the 2 candles on each side
   b.Clear();
   b.Add(1.0000,1.0100,0.9990,1.0050,SMCStructTest_T(0));
   b.Add(1.0050,1.0200,1.0040,1.0150,SMCStructTest_T(1));
   b.Add(1.0150,1.0300,1.0140,1.0250,SMCStructTest_T(2));   // candidate pivot high
   b.Add(1.0250,1.0250,1.0150,1.0180,SMCStructTest_T(3));
   b.Add(1.0180,1.0190,1.0100,1.0120,SMCStructTest_T(4));
  }

void SMCStructTest_RunSTR001(CSMCTestRunner &t)
  {
   CSMCBars b;
   SMCStructTest_PivotHighSeries(b);

   MqlRates r[];
   b.Get(r);
   const int total=b.Count();

   SPivot piv[];
   const int n=CSwingDetector::Detect(r,total,piv,16);

   t.CheckInt(n,1,"STR-001","exactly one confirmed 2/2 pivot in the fixture");
   if(n==1)
     {
      t.Check(piv[0].type==PIVOT_HIGH,"STR-001","the pivot is a PIVOT_HIGH");
      t.CheckNear(piv[0].price,1.0300,1e-10,"STR-001","pivot price is the bar-2 high");
      t.CheckInt(piv[0].barIndex,2,"STR-001","pivot sits on bar index 2");
      t.Check(piv[0].confirmed,"STR-001","pivot is confirmed because both right candles closed");
      t.Check(piv[0].confirmedTime!=0,"STR-001","confirmedTime is populated");
      t.Check(piv[0].time==SMCStructTest_T(2),"STR-001","pivot time is the bar-2 open time");
     }
   t.CheckTrue(CSwingDetector::IsPivotHigh(r,total,2),"STR-001","IsPivotHigh accepts the 2/2 ctx");
   t.CheckFalse(CSwingDetector::IsPivotHigh(r,4,2),
                "STR-001","IsPivotHigh needs the full right window inside [0,total-1]");
   t.CheckInt(CSwingDetector::LastConfirmed(piv,n,PIVOT_HIGH),0,
              "STR-001","LastConfirmed locates the confirmed pivot");
   t.CheckInt(CSwingDetector::PreviousConfirmed(piv,n,PIVOT_HIGH,3),0,
              "STR-001","PreviousConfirmed respects the beforeBarIndex bound");
   t.CheckInt(CSwingDetector::PreviousConfirmed(piv,n,PIVOT_HIGH,2),-1,
              "STR-001","PreviousConfirmed excludes a pivot on/after the bound");
  }

void SMCStructTest_RunSTR002(CSMCTestRunner &t)
  {
   CSMCBars b;
   SMCStructTest_PivotHighSeries(b);

   MqlRates r[];
   b.Get(r);

   //--- only ONE right candle has closed (bars 0..3)
   SPivot confirmed[];
   const int nConfirmed=CSwingDetector::Detect(r,4,confirmed,16);
   t.CheckInt(nConfirmed,0,"STR-002",
              "potential pivot with only 1 closed right candle is NOT confirmed");

   SPivot candidates[];
   const int nCand=CSwingDetector::Detect(r,4,candidates,16,true);
   t.CheckInt(nCand,1,"STR-002","charting-only candidate is emitted when requested");
   if(nCand==1)
     {
      t.CheckFalse(candidates[0].confirmed,"STR-002","charting candidate is flagged unconfirmed");
      t.CheckInt(candidates[0].barIndex,2,"STR-002","candidate is the bar-2 high");
      t.Check(candidates[0].confirmedTime==0,"STR-002",
              "unconfirmed candidate carries no confirmedTime");
     }
  }

void SMCStructTest_RunSTR003(CSMCTestRunner &t)
  {
   //--- equality on the RIGHT side
   CSMCBars right;
   right.Clear();
   right.Add(1.0000,1.0100,0.9990,1.0050,SMCStructTest_T(0));
   right.Add(1.0050,1.0200,1.0040,1.0150,SMCStructTest_T(1));
   right.Add(1.0150,1.0300,1.0140,1.0250,SMCStructTest_T(2));   // candidate
   right.Add(1.0250,1.0300,1.0150,1.0180,SMCStructTest_T(3));   // EQUAL high
   right.Add(1.0180,1.0190,1.0100,1.0120,SMCStructTest_T(4));

   MqlRates rr[];
   right.Get(rr);
   t.CheckFalse(CSwingDetector::IsPivotHigh(rr,5,2),
                "STR-003","pivot high equal to a right neighbour is not a strict pivot");

   SPivot pr[];
   t.CheckInt(CSwingDetector::Detect(rr,5,pr,16),0,"STR-003",
              "no confirmed pivot is emitted for an equal-high pair on the right");

   //--- equality on the LEFT side
   CSMCBars left;
   left.Clear();
   left.Add(1.0000,1.0100,0.9990,1.0050,SMCStructTest_T(0));
   left.Add(1.0050,1.0300,1.0040,1.0150,SMCStructTest_T(1));   // EQUAL high
   left.Add(1.0150,1.0300,1.0140,1.0250,SMCStructTest_T(2));   // candidate
   left.Add(1.0250,1.0250,1.0150,1.0180,SMCStructTest_T(3));
   left.Add(1.0180,1.0190,1.0100,1.0120,SMCStructTest_T(4));

   MqlRates rl[];
   left.Get(rl);
   t.CheckFalse(CSwingDetector::IsPivotHigh(rl,5,2),
                "STR-003","pivot high equal to a left neighbour is not a strict pivot");

   SPivot pl[];
   t.CheckInt(CSwingDetector::Detect(rl,5,pl,16),0,"STR-003",
              "no confirmed pivot is emitted for an equal-high pair on the left");
  }

//+------------------------------------------------------------------+
//| STR-004 / STR-005 / STR-006 — single bar BOS detection           |
//+------------------------------------------------------------------+
void SMCStructTest_RunSTR004(CSMCTestRunner &t)
  {
   CSMCBars b;
   SMCStructTest_SingleBarFixture(b,1.1980,1.2050,1.1970,1.1980);
   MqlRates r[];
   b.Get(r);

   SStructureLevel lv;
   SMCStructTest_MakeLevel(lv,11,PIVOT_HIGH,1.2000,2,SCOPE_INTERNAL);
   SStructureLevel levels[1];
   levels[0]=lv;

   t.CheckGreater(r[5].high,1.2000,"STR-004","fixture wick really pierced the level");
   t.CheckLess(r[5].close,1.2000,"STR-004","fixture candle closed back below the level");

   t.CheckFalse(CBOSDetector::IsBosClose(r,5,1.2000,STRUCT_BULLISH),
                "STR-004","wick through a swing high closing below is NOT a bullish BOS close");

   SStructureBreak brk;
   t.CheckFalse(CBOSDetector::DetectOnBar(r,5,levels,1,STRUCT_BULLISH,SCOPE_INTERNAL,brk),
                "STR-004","no BOS record is emitted for a wick-only penetration");
   t.Check(brk.type==BREAK_NONE,"STR-004","rejected attempt leaves BREAK_NONE");
   t.CheckFalse(brk.viaClose,"STR-004","rejected attempt is not marked viaClose");
  }

void SMCStructTest_RunSTR005(CSMCTestRunner &t)
  {
   CSMCBars b;
   SMCStructTest_SingleBarFixture(b,1.1980,1.2050,1.1970,1.2030);
   MqlRates r[];
   b.Get(r);

   SStructureLevel lv;
   SMCStructTest_MakeLevel(lv,11,PIVOT_HIGH,1.2000,2,SCOPE_INTERNAL);
   SStructureLevel levels[1];
   levels[0]=lv;

   t.CheckTrue(CBOSDetector::IsBosClose(r,5,1.2000,STRUCT_BULLISH),
               "STR-005","close above the swing high is a bullish BOS close");

   SStructureBreak brk;
   t.CheckTrue(CBOSDetector::DetectOnBar(r,5,levels,1,STRUCT_BULLISH,SCOPE_INTERNAL,brk),
               "STR-005","bullish BOS detected on the closing bar");
   t.Check(brk.type==BREAK_BOS,"STR-005","emitted break is classified BOS");
   t.Check(brk.scope==SCOPE_INTERNAL,"STR-005","break carries the requested scope");
   t.Check(brk.newDirection==STRUCT_BULLISH,"STR-005","BOS keeps the bullish direction");
   t.CheckNear(brk.levelPrice,1.2000,1e-10,"STR-005","break records the swept level price");
   t.CheckNear(brk.breakClose,1.2030,1e-10,"STR-005","break records the confirming close");
   t.CheckInt(brk.barIndex,5,"STR-005","break records the confirming bar index");
   t.Check(brk.levelId==11,"STR-005","break references the broken level id");
   t.CheckTrue(brk.viaClose,"STR-005","BOS is close-confirmed (viaClose)");
   t.Check(brk.id==SMC_ID_NONE,"STR-005","detector leaves id assignment to the caller");
   t.Check(brk.time==SMCStructTest_T(5),"STR-005","break time is the confirming bar open time");
  }

void SMCStructTest_RunSTR006(CSMCTestRunner &t)
  {
   CSMCBars b;
   SMCStructTest_SingleBarFixture(b,1.1920,1.1930,1.1840,1.1850);
   MqlRates r[];
   b.Get(r);

   SStructureLevel lv;
   SMCStructTest_MakeLevel(lv,12,PIVOT_LOW,1.1900,2,SCOPE_EXTERNAL);
   SStructureLevel levels[1];
   levels[0]=lv;

   t.CheckTrue(CBOSDetector::IsBosClose(r,5,1.1900,STRUCT_BEARISH),
               "STR-006","close below the swing low is a bearish BOS close");
   t.CheckFalse(CBOSDetector::IsBosClose(r,5,1.1900,STRUCT_BULLISH),
                "STR-006","the same bar is not a bullish BOS close");

   SStructureBreak brk;
   t.CheckTrue(CBOSDetector::DetectOnBar(r,5,levels,1,STRUCT_BEARISH,SCOPE_EXTERNAL,brk),
               "STR-006","bearish BOS detected on the closing bar");
   t.Check(brk.type==BREAK_BOS,"STR-006","emitted break is classified BOS");
   t.Check(brk.newDirection==STRUCT_BEARISH,"STR-006","BOS keeps the bearish direction");
   t.CheckNear(brk.levelPrice,1.1900,1e-10,"STR-006","break records the swept swing-low price");
   t.CheckTrue(brk.viaClose,"STR-006","bearish BOS is close-confirmed (viaClose)");
  }

//+------------------------------------------------------------------+
//| STR-012 — internal break must not change external bias           |
//+------------------------------------------------------------------+
void SMCStructTest_InternalSeries(CSMCBars &b)
  {
   //--- M15-like series: internal swing high 1.10950 gets closed through,
   //--- while the higher H4 swing high 1.11000 above is never touched.
   b.Clear();
   b.Add(1.1060,1.1080,1.1050,1.1070,SMCStructTest_T(0));
   b.Add(1.1070,1.1090,1.1060,1.1080,SMCStructTest_T(1));
   b.Add(1.1080,1.1095,1.1075,1.1085,SMCStructTest_T(2));   // internal pivot high 1.1095
   b.Add(1.1085,1.1090,1.1070,1.1075,SMCStructTest_T(3));
   b.Add(1.1075,1.1082,1.1060,1.1065,SMCStructTest_T(4));
   b.Add(1.1065,1.1099,1.1060,1.1097,SMCStructTest_T(5));   // closes above 1.1095
   b.Add(1.1097,1.1100,1.1090,1.1098,SMCStructTest_T(6));
   b.Add(1.1098,1.1099,1.1090,1.1095,SMCStructTest_T(7));
   b.Add(1.1095,1.1096,1.1088,1.1090,SMCStructTest_T(8));
  }

void SMCStructTest_ExternalSeries(CSMCBars &b)
  {
   //--- H4-like series: external swing high 1.11000 stays unbroken.
   b.Clear();
   b.Add(1.1060,1.1080,1.1050,1.1070,SMCStructTest_T(0));
   b.Add(1.1070,1.1090,1.1060,1.1080,SMCStructTest_T(1));
   b.Add(1.1080,1.1100,1.1070,1.1090,SMCStructTest_T(2));   // external pivot high 1.1100
   b.Add(1.1090,1.1095,1.1060,1.1070,SMCStructTest_T(3));
   b.Add(1.1070,1.1080,1.1055,1.1065,SMCStructTest_T(4));
   b.Add(1.1065,1.1075,1.1050,1.1060,SMCStructTest_T(5));
   b.Add(1.1060,1.1070,1.1045,1.1055,SMCStructTest_T(6));
  }

void SMCStructTest_RunSTR012(CSMCTestRunner &t)
  {
   CInternalStructure in;
   CExternalStructure ex;
   t.CheckTrue(in.Init(),"STR-012","internal structure initialises");
   t.CheckTrue(ex.Init(),"STR-012","external structure initialises");
   t.Check(in.Scope()==SCOPE_INTERNAL,"STR-012","internal instance reports SCOPE_INTERNAL");
   t.Check(ex.Scope()==SCOPE_EXTERNAL,"STR-012","external instance reports SCOPE_EXTERNAL");

   CSMCBars bi, be;
   SMCStructTest_InternalSeries(bi);
   SMCStructTest_ExternalSeries(be);

   MqlRates ri[], re[];
   bi.Get(ri);
   be.Get(re);

   const int inNew=in.Update(ri,bi.Count());
   const int exNew=ex.Update(re,be.Count());

   t.CheckInt(inNew,1,"STR-012","internal structure produced exactly one break");
   t.Check(in.Direction()==STRUCT_BULLISH,"STR-012",
           "internal bias turned BULLISH after a close above the internal swing high");
   t.CheckInt(in.BreakCount(),1,"STR-012","internal engine stored one break");

   SStructureBreak ib;
   t.CheckTrue(in.GetBreak(0,ib),"STR-012","internal break record is readable");
   t.Check(ib.type==BREAK_BOS,"STR-012","the internal break is a BOS");
   t.Check(ib.scope==SCOPE_INTERNAL,"STR-012","the internal break is tagged internal");
   t.CheckNear(ib.levelPrice,1.10950,1e-10,"STR-012","internal break level is the internal high");

   t.CheckInt(exNew,0,"STR-012","external structure produced no break on its own series");
   t.Check(ex.Direction()==STRUCT_UNKNOWN,"STR-012",
           "internal break did NOT change the external bias");
   t.CheckInt(ex.BreakCount(),0,"STR-012","external engine stored no break");

   double px=0.0;
   SMCId    lid=SMC_ID_NONE;
   t.CheckTrue(ex.NearestUnbrokenHigh(px,lid),"STR-012",
               "external unbroken high is still available as a target");
   t.CheckNear(px,1.1100,1e-10,"STR-012","external unbroken high is the higher H4 swing high");
   t.Check(lid!=SMC_ID_NONE,"STR-012","external unbroken high carries a level id");

   double lowPx=0.0;
   SMCId   lowId=SMC_ID_NONE;
   t.CheckFalse(ex.NearestUnbrokenLow(lowPx,lowId),"STR-012",
                "external engine has no unbroken swing low in this fixture");

   //--- internal state must not leak into the external instance in any way
   t.Check(ex.Direction()==STRUCT_UNKNOWN && in.Direction()==STRUCT_BULLISH,
           "STR-012","internal and external directions are independent");
  }

//+------------------------------------------------------------------+
//| STR-013 — first break = BOS, break against direction = CHoCH     |
//+------------------------------------------------------------------+
void SMCStructTest_StructureEngineSeries(CSMCBars &b)
  {
   b.Clear();
   b.Add(1.0990,1.1000,1.0990,1.0995,SMCStructTest_T(0));
   b.Add(1.0995,1.1010,1.0980,1.1000,SMCStructTest_T(1));
   b.Add(1.1000,1.1030,1.0950,1.0960,SMCStructTest_T(2));   // swing high 1.1030 / low 1.0950
   b.Add(1.0960,1.1020,1.0960,1.0980,SMCStructTest_T(3));
   b.Add(1.0980,1.1015,1.0970,1.0990,SMCStructTest_T(4));
   b.Add(1.0990,1.1060,1.0980,1.1050,SMCStructTest_T(5));   // BOS: close above 1.1030
   b.Add(1.1050,1.1080,1.1040,1.1070,SMCStructTest_T(6));
   b.Add(1.1070,1.1085,1.1045,1.1050,SMCStructTest_T(7));
   b.Add(1.1050,1.1060,1.1000,1.1010,SMCStructTest_T(8));
   b.Add(1.1010,1.1020,1.0970,1.0980,SMCStructTest_T(9));
   b.Add(1.0980,1.0990,1.0900,1.0920,SMCStructTest_T(10));  // CHoCH: close below 1.0950
  }

void SMCStructTest_RunSTR013(CSMCTestRunner &t)
  {
   CSMCBars b;
   SMCStructTest_StructureEngineSeries(b);
   MqlRates r[];
   b.Get(r);
   const int total=b.Count();

   CStructureEngine eng;
   t.CheckTrue(eng.Init(SCOPE_INTERNAL),"STR-013","structure engine initialises");
   t.Check(eng.Direction()==STRUCT_UNKNOWN,"STR-013",
           "direction starts UNKNOWN before the first confirmed break");

   const int nb=eng.Update(r,total);
   t.CheckInt(nb,2,"STR-013","two structure breaks are produced by the series");
   t.CheckInt(eng.BreakCount(),2,"STR-013","both breaks are stored");
   t.Check(eng.Direction()==STRUCT_BEARISH,"STR-013",
           "the CHoCH flipped the established direction to BEARISH");

   SStructureBreak b0, b1;
   t.CheckTrue(eng.GetBreak(0,b0),"STR-013","first break record is readable");
   t.Check(b0.type==BREAK_BOS,"STR-013","the FIRST break is a BOS, never a CHoCH");
   t.Check(b0.newDirection==STRUCT_BULLISH,"STR-013","the first break establishes BULLISH");
   t.CheckNear(b0.levelPrice,1.1030,1e-10,"STR-013","the BOS broke the swing high 1.1030");
   t.CheckInt(b0.barIndex,5,"STR-013","the BOS is confirmed on bar 5");
   t.CheckTrue(b0.viaClose,"STR-013","the BOS is close-confirmed");

   t.CheckTrue(eng.GetBreak(1,b1),"STR-013","second break record is readable");
   t.Check(b1.type==BREAK_CHOCH,"STR-013",
           "a break against the established direction is a CHoCH");
   t.Check(b1.newDirection==STRUCT_BEARISH,"STR-013","the CHoCH flips direction to BEARISH");
   t.CheckNear(b1.levelPrice,1.0950,1e-10,"STR-013","the CHoCH broke the swing low 1.0950");
   t.CheckInt(b1.barIndex,10,"STR-013","the CHoCH is confirmed on bar 10");
   t.CheckTrue(b1.viaClose,"STR-013","the CHoCH is close-confirmed (viaClose)");

   //--- a BOS keeps the direction: after the first break only, still BULLISH
   CStructureEngine early;
   t.CheckTrue(early.Init(SCOPE_EXTERNAL),"STR-013","second engine initialises");
   const int nbEarly=early.Update(r,6);
   t.CheckInt(nbEarly,1,"STR-013","only the BOS exists once six bars are closed");
   t.Check(early.Direction()==STRUCT_BULLISH,"STR-013",
           "a BOS in the established direction leaves the direction unchanged");

   //--- idempotency: the same closed-bar array must not emit twice
   t.CheckInt(eng.Update(r,total),0,"STR-013",
              "Update() is idempotent for an unchanged closed-bar array");
   t.CheckInt(eng.BreakCount(),2,"STR-013","idempotent update adds no break records");
   t.CheckInt(eng.Update(r,total),0,"STR-013","repeated Update() keeps returning zero");
  }

//+------------------------------------------------------------------+
//| Entry point used by the unit-test EA                             |
//+------------------------------------------------------------------+
void RunStructureTests(CSMCTestRunner &t)
  {
   t.Suite("STRUCTURE");

   SMCStructTest_RunSTR001(t);
   SMCStructTest_RunSTR002(t);
   SMCStructTest_RunSTR003(t);
   SMCStructTest_RunSTR004(t);
   SMCStructTest_RunSTR005(t);
   SMCStructTest_RunSTR006(t);
   SMCStructTest_RunSTR012(t);
   SMCStructTest_RunSTR013(t);
  }

#endif // SMC_TEST_STRUCTURE_MQH
//+------------------------------------------------------------------+
