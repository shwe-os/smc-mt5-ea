//+------------------------------------------------------------------+
//|                                              Test_Liquidity.mqh  |
//|  SMC Multi-Symbol EA — unit tests for the liquidity modules.      |
//|                                                                  |
//|  Acceptance tests covered here (IDs are contract):                |
//|    STR-007 bullish sweep: low below level, close above -> sweeps  |
//|    STR-008 bullish sweep: low below level, close below -> rejected|
//|    STR-009 bearish sweep: high above level, close below -> sweeps |
//|    STR-010 bearish sweep: high above level, close above -> reject |
//|    STR-011 price only TOUCHES the level -> no sweep               |
//|    STR-014 liquidity map state machine (IDENTIFIED -> APPROACHED  |
//|            -> SWEPT, no skipped state, logged-ready transition)   |
//|                                                                  |
//|  Fixtures are synthetic (CSMCBars from TestFramework.mqh), fully  |
//|  deterministic and chronological, matching the project-wide        |
//|  "index 0 = oldest, every bar CLOSED" data convention.            |
//|                                                                  |
//|  NOTE: this file only has to COMPILE on this machine. The tests    |
//|  are executed by the unit-test EA on a terminal with a broker       |
//|  connection; compiling proves the API contract, not the results.   |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_LIQUIDITY_MQH
#define SMC_TEST_LIQUIDITY_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Liquidity/LiquiditySweepDetector.mqh>
#include <SMC/Liquidity/LiquidityEngine.mqh>
#include <SMC/Liquidity/SessionLiquidity.mqh>
#include <SMC/Liquidity/DailyLiquidity.mqh>

//--- deterministic timestamps (2025-01-06 00:00 UTC, +15 min per bar)
#define SMC_LIQ_TEST_EPOCH  1736121600

datetime SMCLiqTest_T(const int bar)
  {
   return (datetime)((long)SMC_LIQ_TEST_EPOCH+(long)bar*900);
  }

//--- 3 bars, the bar under test sits at index 1
void SMCLiqTest_SingleBar(CSMCBars &b,
                          const double o, const double h,
                          const double l, const double c)
  {
   b.Clear();
   b.Add(1.2000,1.2010,1.1990,1.2000,SMCLiqTest_T(0));
   b.Add(o,h,l,c,SMCLiqTest_T(1));
   b.Add(1.2000,1.2010,1.1990,1.2000,SMCLiqTest_T(2));
  }

//+------------------------------------------------------------------+
//| STR-007 — bullish sweep confirmed                                |
//+------------------------------------------------------------------+
void SMCLiqTest_RunSTR007(CSMCTestRunner &t)
  {
   CSMCBars b;
   SMCLiqTest_SingleBar(b,1.2000,1.2010,1.1950,1.1990);   // low below, close above
   MqlRates r[];
   b.Get(r);

   SSweepResult sr;
   t.CheckTrue(CLiquiditySweepDetector::IsBullishSweep(r,1,1.1980,sr),
               "STR-007","bullish sweep confirmed: low below the level, close back above");
   t.CheckTrue(sr.confirmed,"STR-007","sweep result is marked confirmed");
   t.CheckTrue(sr.isBullishSweep,"STR-007","sweep result is flagged bullish");
   t.CheckFalse(sr.isBearishSweep,"STR-007","sweep result is not flagged bearish");
   t.CheckNear(sr.levelPrice,1.1980,1e-10,"STR-007","result records the swept level price");
   t.CheckNear(sr.extremePrice,1.1950,1e-10,"STR-007","result records the wick extreme (Low)");
   t.CheckNear(sr.closePrice,1.1990,1e-10,"STR-007","result records the close back above");
   t.CheckInt(sr.barIndex,1,"STR-007","result records the sweeping bar index");
   t.Check(sr.time==SMCLiqTest_T(1),"STR-007","result records the sweeping bar time");
   t.Check(sr.rejectReason==SMC_SWEEP_REASON_NONE,"STR-007",
           "confirmed sweep carries no reject reason");

   t.CheckFalse(CLiquiditySweepDetector::IsBearishSweep(r,1,1.1980,sr),
                "STR-007","the same bar is not a bearish sweep of the same level");
  }

//+------------------------------------------------------------------+
//| STR-008 — bullish sweep rejected (no close back above)           |
//+------------------------------------------------------------------+
void SMCLiqTest_RunSTR008(CSMCTestRunner &t)
  {
   CSMCBars b;
   SMCLiqTest_SingleBar(b,1.2000,1.2010,1.1950,1.1960);   // low below, close below
   MqlRates r[];
   b.Get(r);

   SSweepResult sr;
   t.CheckFalse(CLiquiditySweepDetector::IsBullishSweep(r,1,1.1980,sr),
                "STR-008","bullish sweep rejected: the candle closed below the level");
   t.CheckFalse(sr.confirmed,"STR-008","rejected result is not confirmed");
   t.CheckFalse(sr.isBullishSweep,"STR-008","rejected result is not flagged bullish");
   t.Check(sr.rejectReason==SMC_SWEEP_REASON_WICK_ONLY_NO_CLOSE,"STR-008",
           "reject reason is WICK_ONLY_NO_CLOSE_BACK");
   t.CheckNear(sr.extremePrice,1.1950,1e-10,"STR-008",
               "rejected result still records the wick extreme for diagnostics");
  }

//+------------------------------------------------------------------+
//| STR-009 — bearish sweep confirmed                                |
//+------------------------------------------------------------------+
void SMCLiqTest_RunSTR009(CSMCTestRunner &t)
  {
   CSMCBars b;
   SMCLiqTest_SingleBar(b,1.2000,1.2050,1.1980,1.2005);   // high above, close below
   MqlRates r[];
   b.Get(r);

   SSweepResult sr;
   t.CheckTrue(CLiquiditySweepDetector::IsBearishSweep(r,1,1.2020,sr),
               "STR-009","bearish sweep confirmed: high above the level, close back below");
   t.CheckTrue(sr.confirmed,"STR-009","sweep result is marked confirmed");
   t.CheckTrue(sr.isBearishSweep,"STR-009","sweep result is flagged bearish");
   t.CheckFalse(sr.isBullishSweep,"STR-009","sweep result is not flagged bullish");
   t.CheckNear(sr.levelPrice,1.2020,1e-10,"STR-009","result records the swept level price");
   t.CheckNear(sr.extremePrice,1.2050,1e-10,"STR-009","result records the wick extreme (High)");
   t.CheckNear(sr.closePrice,1.2005,1e-10,"STR-009","result records the close back below");
   t.Check(sr.rejectReason==SMC_SWEEP_REASON_NONE,"STR-009",
           "confirmed sweep carries no reject reason");
  }

//+------------------------------------------------------------------+
//| STR-010 — bearish sweep rejected (no close back below)           |
//+------------------------------------------------------------------+
void SMCLiqTest_RunSTR010(CSMCTestRunner &t)
  {
   CSMCBars b;
   SMCLiqTest_SingleBar(b,1.2000,1.2050,1.1980,1.2030);   // high above, close above
   MqlRates r[];
   b.Get(r);

   SSweepResult sr;
   t.CheckFalse(CLiquiditySweepDetector::IsBearishSweep(r,1,1.2020,sr),
                "STR-010","bearish sweep rejected: the candle closed above the level");
   t.CheckFalse(sr.confirmed,"STR-010","rejected result is not confirmed");
   t.CheckFalse(sr.isBearishSweep,"STR-010","rejected result is not flagged bearish");
   t.Check(sr.rejectReason==SMC_SWEEP_REASON_WICK_ONLY_NO_CLOSE,"STR-010",
           "reject reason is WICK_ONLY_NO_CLOSE_BACK");
  }

//+------------------------------------------------------------------+
//| STR-011 — touching the level is not a sweep                      |
//+------------------------------------------------------------------+
void SMCLiqTest_RunSTR011(CSMCTestRunner &t)
  {
   //--- (a) bullish: Low EQUALS the level exactly
   CSMCBars b1;
   SMCLiqTest_SingleBar(b1,1.1995,1.2010,1.1980,1.1995);
   MqlRates r1[];
   b1.Get(r1);

   SSweepResult sr;
   t.CheckFalse(CLiquiditySweepDetector::IsBullishSweep(r1,1,1.1980,sr),
                "STR-011","an exact touch of the liquidity level is not a sweep");
   t.Check(sr.rejectReason==SMC_SWEEP_REASON_EQUALITY_ONLY,"STR-011",
           "reject reason for a touch is EQUALITY_ONLY");

   //--- (b) bearish: High EQUALS the level exactly
   CSMCBars b2;
   SMCLiqTest_SingleBar(b2,1.2005,1.2020,1.1995,1.2005);
   MqlRates r2[];
   b2.Get(r2);

   t.CheckFalse(CLiquiditySweepDetector::IsBearishSweep(r2,1,1.2020,sr),
                "STR-011","an exact touch from below is not a bearish sweep either");
   t.Check(sr.rejectReason==SMC_SWEEP_REASON_EQUALITY_ONLY,"STR-011",
           "bearish touch reject reason is EQUALITY_ONLY");

   //--- (c) price never reached the level at all
   CSMCBars b3;
   SMCLiqTest_SingleBar(b3,1.2005,1.2010,1.1990,1.2000);
   MqlRates r3[];
   b3.Get(r3);

   t.CheckFalse(CLiquiditySweepDetector::IsBullishSweep(r3,1,1.1980,sr),
                "STR-011","no penetration of the level is not a sweep");
   t.Check(sr.rejectReason==SMC_SWEEP_REASON_NO_PENETRATION,"STR-011",
           "reject reason without penetration is NO_PENETRATION");

   //--- (d) bounds guard: an out-of-range bar never crashes and never confirms
   t.CheckFalse(CLiquiditySweepDetector::IsBullishSweep(r3,99,1.1980,sr),
                "STR-011","out-of-range bar is rejected, not read");
   t.Check(sr.rejectReason==SMC_SWEEP_REASON_BAR_OUT_OF_RANGE,"STR-011",
           "out-of-range reject reason is BAR_OUT_OF_RANGE");
  }

//+------------------------------------------------------------------+
//| STR-014 — liquidity map state machine + sweep scanning           |
//+------------------------------------------------------------------+
void SMCLiqTest_EngineSeries(CSMCBars &b)
  {
   //--- 15 calm bars (range 0.0020), then an approach bar, then a sweep bar.
   //--- Approach band = 0.25 * average range of the previous 14 bars = 0.0005,
   //--- so a Low of 1.1984 enters the band of the 1.1980 level without
   //--- penetrating it, and bar 16 wick-sweeps it and closes back above.
   b.Clear();
   for(int i=0; i<15; i++)
      b.Add(1.2000,1.2010,1.1990,1.2000,SMCLiqTest_T(i));
   b.Add(1.2000,1.2010,1.1984,1.1995,SMCLiqTest_T(15));   // APPROACHED
   b.Add(1.1995,1.2010,1.1950,1.1995,SMCLiqTest_T(16));   // SWEPT
  }

void SMCLiqTest_RunSTR014(CSMCTestRunner &t)
  {
   CSMCBars b;
   SMCLiqTest_EngineSeries(b);
   MqlRates r[];
   b.Get(r);
   const int total=b.Count();

   CLiquidityEngine eng;
   t.CheckTrue(eng.Init(SMC_MAX_LIQUIDITY_LEVELS),"STR-014","liquidity engine initialises");
   t.CheckInt(eng.Count(),0,"STR-014","engine starts empty");

   const int li=eng.AddLevel(LIQ_PREVIOUS_LOW,1.1980,SMCLiqTest_T(0),SIDE_BUY);
   t.CheckInt(li,0,"STR-014","AddLevel returns the level index");
   t.CheckInt(eng.Count(),1,"STR-014","level count tracks AddLevel");

   SLiquidityLevel lv;
   t.CheckTrue(eng.Get(0,lv),"STR-014","Get(0) returns the level");
   t.Check(lv.state==LIQ_STATE_IDENTIFIED,"STR-014","a new level starts IDENTIFIED");
   const SMCId lid=lv.id;
   SMCId unused=SMC_ID_NONE;
   t.Check(lid!=unused,"STR-014","the level receives a non-zero identity");

   //--- bars 0..14 are far from the level: no approach, no sweep
   int sweptAt=-1;
   for(int i=0; i<=14; i++)
     {
      const int s=eng.UpdateOnBar(r,i);
      if(s>=0) sweptAt=s;
     }
   t.CheckInt(sweptAt,-1,"STR-014","a level that price never reached is never swept");
   eng.Get(0,lv);
   t.Check(lv.state==LIQ_STATE_IDENTIFIED,"STR-014","distant bars leave the level IDENTIFIED");

   //--- bar 15 enters the approach band only
   t.CheckInt(eng.UpdateOnBar(r,15),-1,"STR-014","an approaching bar does not sweep the level");
   eng.Get(0,lv);
   t.Check(lv.state==LIQ_STATE_APPROACHED,"STR-014",
           "the level advances IDENTIFIED -> APPROACHED before any sweep");
   t.Check(lv.approachedTime==SMCLiqTest_T(15),"STR-014",
           "the approach time is recorded");
   t.Check(lv.sweptTime==0,"STR-014","an approaching bar does not set a sweep time");

   //--- bar 16 sweeps it (never skipping APPROACHED -> SWEPT)
   t.CheckInt(eng.UpdateOnBar(r,16),0,"STR-014",
              "the sweeping bar returns the index of the swept level");
   eng.Get(0,lv);
   t.Check(lv.state==LIQ_STATE_SWEPT,"STR-014","the level reaches SWEPT");
   t.CheckTrue(lv.bullishSweep,"STR-014","a LOW-kind level is swept bullishly");
   t.CheckFalse(lv.bearishSweep,"STR-014","the sweep is not bearish");
   t.CheckNear(lv.sweepExtreme,1.1950,1e-10,"STR-014","the sweep wick extreme is recorded");
   t.CheckNear(lv.sweepClose,1.1995,1e-10,"STR-014","the sweep close is recorded");
   t.Check(lv.sweptTime==SMCLiqTest_T(16),"STR-014","the sweep time is recorded");

   //--- transitions are logged-ready
   t.Check(eng.LastTransitionTo()==LIQ_STATE_SWEPT,"STR-014",
           "the last transition reports SWEPT as its target state");
   t.Check(eng.LastTransitionFrom()==LIQ_STATE_APPROACHED,"STR-014",
           "the last transition came from APPROACHED (no skipped state)");
   t.Check(eng.LastTransitionLevelId()==lid,"STR-014",
           "the last transition references the swept level id");
   t.Check(StringFind(eng.LastTransitionReason(),"APPROACHED->SWEPT")>=0,"STR-014",
           "the transition reason is machine-readable");
   t.CheckTrue(eng.LastTransitionWasSweep(),"STR-014","the last transition is flagged as a sweep");

   //--- recent-sweep lookup by side
   SLiquidityLevel rec;
   t.CheckTrue(eng.FindRecentSweep(SIDE_BUY,SMCLiqTest_T(0),rec),"STR-014",
               "FindRecentSweep finds the bullish sweep of a low");
   t.CheckNear(rec.price,1.1980,1e-10,"STR-014","FindRecentSweep returns the right level");
   t.CheckFalse(eng.FindRecentSweep(SIDE_SELL,SMCLiqTest_T(0),rec),"STR-014",
                "a bullish sweep is not reported as a sell-side sweep");
   t.CheckFalse(eng.FindRecentSweep(SIDE_BUY,SMCLiqTest_T(17),rec),"STR-014",
                "the since filter excludes older sweeps");

   //--- invalidation is a real transition and idempotent afterwards
   t.CheckTrue(eng.MarkInvalidated(lid),"STR-014","MarkInvalidated transitions the level");
   eng.Get(0,lv);
   t.Check(lv.state==LIQ_STATE_INVALIDATED,"STR-014","the level is INVALIDATED");
   t.CheckFalse(eng.FindRecentSweep(SIDE_BUY,SMCLiqTest_T(0),rec),"STR-014",
                "an invalidated level is no longer reported as a recent sweep");
   t.CheckFalse(eng.MarkInvalidated(lid),"STR-014",
                "invalidating an already invalidated level is a no-op");
   t.CheckFalse(eng.MarkInvalidated(999999),"STR-014",
                "invalidating an unknown id returns false");

   //--- ScanForSweep returns the FIRST sweeping bar in the range
   SSweepResult scan;
   t.CheckTrue(CLiquiditySweepDetector::ScanForSweep(r,total,0,total-1,1.1980,SIDE_BUY,scan),
               "STR-014","ScanForSweep locates the sweep inside the range");
   t.CheckInt(scan.barIndex,16,"STR-014","ScanForSweep reports the first sweeping bar");
   t.CheckNear(scan.extremePrice,1.1950,1e-10,"STR-014","ScanForSweep reports the sweep wick");

   t.CheckFalse(CLiquiditySweepDetector::ScanForSweep(r,total,0,15,1.1980,SIDE_BUY,scan),
                "STR-014","a range that ends before the sweep bar finds nothing");
   t.Check(scan.rejectReason==SMC_SWEEP_REASON_NO_SWEEP_IN_RANGE,"STR-014",
           "empty scan result reports NO_SWEEP_IN_RANGE");

   t.CheckFalse(CLiquiditySweepDetector::ScanForSweep(r,total,0,total-1,1.1980,SIDE_NONE,scan),
                "STR-014","SIDE_NONE is not a valid sweep direction");
   t.Check(scan.rejectReason==SMC_SWEEP_REASON_INVALID_DIRECTION,"STR-014",
           "invalid direction reports INVALID_DIRECTION");

   //--- capacity guard
   CLiquidityEngine tiny;
   t.CheckTrue(tiny.Init(1),"STR-014","engine initialises with a small capacity");
   t.CheckInt(tiny.AddLevel(LIQ_SESSION_HIGH,1.2100,SMCLiqTest_T(0),SIDE_SELL),0,
              "STR-014","first level fits the capacity");
   t.CheckInt(tiny.AddLevel(LIQ_SESSION_LOW,1.1900,SMCLiqTest_T(0),SIDE_BUY),-1,
              "STR-014","AddLevel returns -1 when the capacity is exhausted");
  }

//+------------------------------------------------------------------+
//| Supporting checks for the session / daily helpers                |
//+------------------------------------------------------------------+
void SMCLiqTest_RunHelpers(CSMCTestRunner &t)
  {
   //--- session extremes over an explicit inclusive range
   CSMCBars s;
   s.Clear();
   s.Add(1.2000,1.2010,1.1995,1.2005,SMCLiqTest_T(0));
   s.Add(1.2005,1.2050,1.2000,1.2030,SMCLiqTest_T(1));   // session high
   s.Add(1.2030,1.2040,1.1970,1.1985,SMCLiqTest_T(2));   // session low
   s.Add(1.1985,1.1995,1.1980,1.1990,SMCLiqTest_T(3));
   MqlRates sr[];
   s.Get(sr);

   double hi=0.0, lo=0.0;
   t.CheckTrue(CSessionLiquidity::SessionExtremes(sr,4,1,2,hi,lo),
               "STR-014","SessionExtremes aggregates an explicit session range");
   t.CheckNear(hi,1.2050,1e-10,"STR-014","session high is the maximum High in range");
   t.CheckNear(lo,1.1970,1e-10,"STR-014","session low is the minimum Low in range");
   t.CheckFalse(CSessionLiquidity::SessionExtremes(sr,4,3,1,hi,lo),
                "STR-014","an empty/inverted session range is rejected");

   //--- previous completed day = newest closed D1 bar in a closed-only array
   CSMCBars d;
   d.Clear();
   d.Add(1.2000,1.2100,1.1900,1.2050,(datetime)SMC_LIQ_TEST_EPOCH);
   d.Add(1.2050,1.2200,1.2000,1.2150,(datetime)(SMC_LIQ_TEST_EPOCH+86400));
   MqlRates dr[];
   d.Get(dr);

   double prevHigh=0.0, prevLow=0.0;
   datetime dayTime=0;
   t.CheckTrue(CDailyLiquidity::PreviousDayExtremes(dr,2,prevHigh,prevLow,dayTime),
               "STR-014","PreviousDayExtremes returns the last completed day");
   t.CheckNear(prevHigh,1.2200,1e-10,"STR-014","previous-day high is the newest closed day High");
   t.CheckNear(prevLow,1.2000,1e-10,"STR-014","previous-day low is the newest closed day Low");
   t.Check(dayTime==(datetime)(SMC_LIQ_TEST_EPOCH+86400),"STR-014",
           "previous-day timestamp is the newest closed day bar");

   t.CheckTrue(CDailyLiquidity::DayExtremesAt(dr,2,0,prevHigh,prevLow,dayTime),
               "STR-014","DayExtremesAt addresses an explicit day index");
   t.CheckNear(prevHigh,1.2100,1e-10,"STR-014","DayExtremesAt returns that day's High");
  }

//+------------------------------------------------------------------+
//| Entry point used by the unit-test EA                             |
//+------------------------------------------------------------------+
void RunLiquidityTests(CSMCTestRunner &t)
  {
   t.Suite("LIQUIDITY");

   SMCLiqTest_RunSTR007(t);
   SMCLiqTest_RunSTR008(t);
   SMCLiqTest_RunSTR009(t);
   SMCLiqTest_RunSTR010(t);
   SMCLiqTest_RunSTR011(t);
   SMCLiqTest_RunSTR014(t);
   SMCLiqTest_RunHelpers(t);
  }

#endif // SMC_TEST_LIQUIDITY_MQH
//+------------------------------------------------------------------+
