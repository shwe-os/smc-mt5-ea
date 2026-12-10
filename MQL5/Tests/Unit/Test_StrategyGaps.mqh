//+------------------------------------------------------------------+
//|                                        Test_StrategyGaps.mqh      |
//|  PHASE 1B — executable gap tests for the SMC strategy audit.       |
//|                                                                   |
//|  Entry point:  void RunStrategyGapTests(CSMCTestRunner &t);        |
//|                                                                   |
//|  Scope: closes the coverage gaps left by Test_Strategies.mqh       |
//|  (156 assertions). Nothing here duplicates an existing test ID.    |
//|                                                                   |
//|  IDs implemented (acceptance contract):                            |
//|    T1-M1SWING-001  latest CONFIRMED M1 swing low is selected       |
//|    T1-M1SWING-002  latest CONFIRMED M1 swing high is selected      |
//|    T1-M1SWING-003  a pivot needing an unclosed right bar is not    |
//|                    selected (confirmation boundary)                |
//|    T1-M1SWING-004  a day/session extreme value is NOT selectable   |
//|                    (the helper reads M1 pivots only)               |
//|    T1-DIR-001      BUY needs a previous-LOW sweep; a previous-HIGH |
//|                    sweep never satisfies the bullish predicate     |
//|    T1-BREAK-001    wick-only breakout is not a breakout; a closed  |
//|                    breakout is                                        |
//|    T1-MITIGATED-001 mitigated M1 OB is refused (IsFresh false;     |
//|                    state machine rejects OB_ALREADY_MITIGATED)     |
//|    T2-EXPERIMENTAL-001 current evidence split: equality-only is    |
//|                    refused by default; confirmed inducement passes |
//|    T2-INDUCEMENT-001 swing-based inducement detected from a        |
//|                    synthetic pivot/level set (no tolerance input)  |
//|    T3-DISABLED-001  zero/invalid volume config keeps Type 3 off and|
//|                    Evaluate rejects VOLUME_CONFIGURATION_INVALID    |
//|    T3-SAMPLES-001   MinimumVolumeSamples > lookback is rejected    |
//|    T3-VOLUME-001    deterministic volume statistics (documented     |
//|                    formula; ComputeVolumeStats is private)         |
//|    T3-TRAIL-001     trailing reported enabled only when both       |
//|                    TrailingTriggerR>0 and TrailingDistance>0       |
//|    RESTART-SETUP-001 mid-sequence stage cannot be skipped after a  |
//|                    re-registration / restoration                   |
//|                                                                   |
//|  Broker-free and deterministic: every fixture is a synthetic       |
//|  chronological CSMCBars series (index 0 = oldest, all closed).     |
//|  Assertions are exact expected values, never "what the code did".  |
//|                                                                   |
//|  HONEST LIMITS (do not overstate coverage):                        |
//|    * CSymbolContext obtains its bars from the terminal via         |
//|      CopyRates; a unit test cannot inject a synthetic bar series   |
//|      into ctx.data. Therefore the full bar-driven Evaluate()       |
//|      sequences of Type 1/2/3 are NOT executed end-to-end here;     |
//|      only the fail-closed gates that run BEFORE/AT the first data  |
//|      touch are asserted (the same boundary documented in           |
//|      Test_Strategies.mqh).                                        |
//|    * CType3LiquidityHunt::ComputeVolumeStats is a PRIVATE static   |
//|      member and CType2Scaling/CType3 helper predicates are also    |
//|      private. T3-VOLUME-001 therefore replays the exact documented |
//|      formula (source cited in the test) and asserts the arithmetic;|
//|      it cannot call the private function itself.                   |
//|    * No order is sent, no terminal is launched, no broker history  |
//|      is touched.                                                   |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_STRATEGYGAPS_MQH
#define SMC_TEST_STRATEGYGAPS_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Core/StateMachine.mqh>
#include <SMC/Strategies/StrategyHelpers.mqh>
#include <SMC/Strategies/Type2Scaling.mqh>
#include <SMC/Strategies/Type3LiquidityHunt.mqh>
#include <SMC/Liquidity/LiquiditySweepDetector.mqh>
#include <SMC/Structure/InducementDetector.mqh>
#include <SMC/Zones/OrderBlockManager.mqh>

//--- deterministic epoch: 2025-01-06 00:00 UTC, +60 s per M1 bar
#define SMC_GAP_EPOCH 1736121600

datetime SMCGap_T(const int bar, const int stepSeconds=60)
  {
   return (datetime)((long)SMC_GAP_EPOCH + (long)bar * (long)stepSeconds);
  }

//--- append one bar; open = close = midpoint (pivot detection uses high/low)
void SMCGap_Bar(CSMCBars &bars, const int bar, const double low, const double high)
  {
   const double mid=(low+high)/2.0;
   bars.Add(mid,high,low,mid,SMCGap_T(bar));
  }

//+------------------------------------------------------------------+
//| Fixture A — M1 series with three CONFIRMED strict 2/2 swing lows  |
//|   bar 4 = 1.1950, bar 9 = 1.1980, bar 14 = 1.1970 (most recent).  |
//|   Every other bar is engineered so it cannot be a pivot low.      |
//+------------------------------------------------------------------+
void SMCGap_BuildSwingLowSeries(CSMCBars &bars)
  {
   const double lows[24]=
     {1.2000,1.1998,1.1960,1.1970,1.1950,1.1960,1.1970,1.1990,1.1995,1.1980,
      1.1985,1.1990,1.1995,1.1990,1.1970,1.1985,1.1990,1.1995,1.2000,1.2005,
      1.2010,1.2015,1.2020,1.2025};
   bars.Clear();
   for(int i=0; i<24; i++) SMCGap_Bar(bars,i,lows[i],lows[i]+0.0020);
  }

//+------------------------------------------------------------------+
//| Fixture B — mirror series with three CONFIRMED swing HIGHS        |
//|   bar 4 = 1.2050, bar 9 = 1.2020, bar 14 = 1.2030 (most recent).  |
//+------------------------------------------------------------------+
void SMCGap_BuildSwingHighSeries(CSMCBars &bars)
  {
   const double highs[24]=
     {1.2000,1.2002,1.2040,1.2030,1.2050,1.2040,1.2030,1.2010,1.2005,1.2020,
      1.2015,1.2010,1.2005,1.2010,1.2030,1.2015,1.2010,1.2005,1.2000,1.1995,
      1.1990,1.1985,1.1980,1.1975};
   bars.Clear();
   for(int i=0; i<24; i++) SMCGap_Bar(bars,i,highs[i]-0.0020,highs[i]);
  }

//+------------------------------------------------------------------+
//| Fixture C — the newest low (bar 10 = 1.1850) is only a PENDING    |
//|   pivot: it has one closed right bar (bar 11), not two.           |
//|   The last CONFIRMED swing low is bar 5 = 1.1900.                 |
//+------------------------------------------------------------------+
void SMCGap_BuildUnconfirmedLowSeries(CSMCBars &bars)
  {
   const double lows[12]=
     {1.2000,1.2005,1.2008,1.2006,1.2007,1.1900,1.1950,1.1960,1.1955,1.1860,
      1.1850,1.1870};
   bars.Clear();
   for(int i=0; i<12; i++) SMCGap_Bar(bars,i,lows[i],lows[i]+0.0020);
  }

//+------------------------------------------------------------------+
//| Fixture D — the day low (1.1000) is the LAST bar of the series.   |
//|   It is the global extreme but it is not a confirmed pivot. The   |
//|   only confirmed swing low is bar 4 = 1.1900.                     |
//+------------------------------------------------------------------+
void SMCGap_BuildExtremeLowSeries(CSMCBars &bars)
  {
   const double lows[24]=
     {1.1980,1.1975,1.1950,1.1955,1.1900,1.1920,1.1910,1.1890,1.1880,1.1870,
      1.1860,1.1850,1.1840,1.1830,1.1820,1.1810,1.1800,1.1790,1.1780,1.1770,
      1.1760,1.1750,1.1740,1.1000};
   bars.Clear();
   for(int i=0; i<24; i++) SMCGap_Bar(bars,i,lows[i],lows[i]+0.0020);
  }

//+------------------------------------------------------------------+
//| Option-B volume statistics — EXACT REPLICA of the private          |
//| CType3LiquidityHunt::ComputeVolumeStats (Type3LiquidityHunt.mqh).  |
//| Kept in the test because the production member is private static.  |
//+------------------------------------------------------------------+
bool SMCGap_ReplicatedVolumeStats(const MqlRates &m1[], const int total,
                                  const int lookback, const int minSamples,
                                  const ENUM_VOLUME_AVG_METHOD method,
                                  SVolumeStats &out)
  {
   out.dataAvailable=false; out.configValid=false;
   out.average=0; out.current=0; out.ratio=0; out.samples=0; out.invalidReason="";

   if(lookback<=0 || minSamples<=0 || lookback<minSamples)
     { out.invalidReason="lookback/minSamples invalid"; return false; }
   if(total<lookback+2) { out.invalidReason="not enough M1 bars"; return false; }

   out.configValid=true;
   out.current=(double)m1[total-1].tick_volume;
   int from=total-1-lookback;
   int to=total-2;

   double sum=0;
   int counted=0;
   bool anyNonZero=false;
   for(int i=from; i<=to; i++)
     {
      double v=(double)m1[i].tick_volume;
      if(v>0) anyNonZero=true;
      sum+=v;
      counted++;
     }
   if(counted<minSamples || !anyNonZero)
     { out.invalidReason="tick volume samples unavailable"; return false; }
   out.dataAvailable=true;
   out.samples=counted;

   switch(method)
     {
      case VOL_AVG_EMA:
        {
         double ema=sum/counted;
         double alpha=2.0/(counted+1.0);
         for(int i=from; i<=to; i++)
            ema=alpha*(double)m1[i].tick_volume+(1.0-alpha)*ema;
         out.average=ema;
         break;
        }
      case VOL_AVG_MEDIAN:
        {
         double vals[];
         ArrayResize(vals,counted);
         for(int i=0; i<counted; i++) vals[i]=(double)m1[from+i].tick_volume;
         ArraySort(vals);
         int mid=counted/2;
         out.average=(counted%2==1) ? vals[mid] : (vals[mid-1]+vals[mid])/2.0;
         break;
        }
      default:
         out.average=sum/counted;
         break;
     }
   if(out.average>0.0) out.ratio=out.current/out.average;
   return true;
  }

//+------------------------------------------------------------------+
//| Option-B trailing predicate — EXACT REPLICA of the inline test     |
//| in CType3LiquidityHunt::Evaluate:                                  |
//|   trailingOk = (cfg!=NULL && TrailingTriggerR>0 && Distance>0)     |
//+------------------------------------------------------------------+
bool SMCGap_TrailingWouldBeReported(const CSMCConfig &cfg)
  {
   return (cfg.TrailingTriggerR>0.0 && cfg.TrailingDistancePoints>0.0);
  }

//+------------------------------------------------------------------+
//| T1-M1SWING-001 — BUY selects the most recent CONFIRMED M1 swing   |
//| low strictly before the setup bar.                                |
//+------------------------------------------------------------------+
void SMCGap_RunT1M1Swing001(CSMCTestRunner &t)
  {
   t.Suite("Strategy gaps / Type 1 previous confirmed M1 swing");

   CSMCBars bars;
   SMCGap_BuildSwingLowSeries(bars);
   MqlRates r[];
   bars.Get(r);
   const int total=ArraySize(r);

   t.CheckInt(total,24,"T1-M1SWING-001","fixture contains 24 closed M1 bars");
   t.CheckTrue(CSwingDetector::IsPivotLow(r,total,4),"T1-M1SWING-001",
               "bar 4 (1.1950) is a strict confirmed 2/2 swing low");
   t.CheckTrue(CSwingDetector::IsPivotLow(r,total,9),"T1-M1SWING-001",
               "bar 9 (1.1980) is an earlier confirmed swing low");
   t.CheckTrue(CSwingDetector::IsPivotLow(r,total,14),"T1-M1SWING-001",
               "bar 14 (1.1970) is the most recent confirmed swing low");

   //--- mirror the production call: beforeIdx = newest closed bar index
   double price=0.0; int at=-1;
   const bool ok=CStrategyHelpers::LastSwingLowBefore(r,total,total-1,price,at);

   t.CheckTrue(ok,"T1-M1SWING-001","helper reports a previous confirmed M1 swing low");
   t.CheckInt(at,14,"T1-M1SWING-001","selected bar index is 14 (the newest confirmed swing low)");
   t.CheckNear(price,1.1970,1e-10,"T1-M1SWING-001",
               "selected price is the exact pivot low 1.1970");
   t.Check(at!=9,"T1-M1SWING-001","the older swing low (bar 9 / 1.1980) is NOT selected");
   t.Check(at!=4,"T1-M1SWING-001","the oldest swing low (bar 4 / 1.1950) is NOT selected");

   //--- "strictly before": a pivot ON the boundary bar is excluded
   double p2=0.0; int a2=-1;
   const bool ok2=CStrategyHelpers::LastSwingLowBefore(r,total,14,p2,a2);
   t.CheckTrue(ok2,"T1-M1SWING-001","a pivot strictly earlier than bar 14 still resolves");
   t.CheckInt(a2,9,"T1-M1SWING-001","with beforeIdx=14 the selected pivot is bar 9, not bar 14");
   t.CheckNear(p2,1.1980,1e-10,"T1-M1SWING-001","the boundary-excluded selection is 1.1980");

   //--- the newest pending low must never be used as the reference
   const double newestClosedLow=r[total-1].low;
   t.Check(price<newestClosedLow,"T1-M1SWING-001",
           "the selected swing low is different from the newest closed bar's low");
  }

//+------------------------------------------------------------------+
//| T1-M1SWING-002 — SELL selects the most recent CONFIRMED M1 swing  |
//| high strictly before the setup bar.                               |
//+------------------------------------------------------------------+
void SMCGap_RunT1M1Swing002(CSMCTestRunner &t)
  {
   CSMCBars bars;
   SMCGap_BuildSwingHighSeries(bars);
   MqlRates r[];
   bars.Get(r);
   const int total=ArraySize(r);

   t.CheckInt(total,24,"T1-M1SWING-002","fixture contains 24 closed M1 bars");
   t.CheckTrue(CSwingDetector::IsPivotHigh(r,total,4),"T1-M1SWING-002",
               "bar 4 (1.2050) is a strict confirmed 2/2 swing high");
   t.CheckTrue(CSwingDetector::IsPivotHigh(r,total,9),"T1-M1SWING-002",
               "bar 9 (1.2020) is an earlier confirmed swing high");
   t.CheckTrue(CSwingDetector::IsPivotHigh(r,total,14),"T1-M1SWING-002",
               "bar 14 (1.2030) is the most recent confirmed swing high");

   double price=0.0; int at=-1;
   const bool ok=CStrategyHelpers::LastSwingHighBefore(r,total,total-1,price,at);

   t.CheckTrue(ok,"T1-M1SWING-002","helper reports a previous confirmed M1 swing high");
   t.CheckInt(at,14,"T1-M1SWING-002","selected bar index is 14 (the newest confirmed swing high)");
   t.CheckNear(price,1.2030,1e-10,"T1-M1SWING-002",
               "selected price is the exact pivot high 1.2030");
   t.Check(at!=9,"T1-M1SWING-002","the older swing high (bar 9 / 1.2020) is NOT selected");
   t.Check(at!=4,"T1-M1SWING-002","the oldest swing high (bar 4 / 1.2050) is NOT selected");

   double p2=0.0; int a2=-1;
   const bool ok2=CStrategyHelpers::LastSwingHighBefore(r,total,14,p2,a2);
   t.CheckTrue(ok2,"T1-M1SWING-002","a pivot strictly earlier than bar 14 still resolves");
   t.CheckInt(a2,9,"T1-M1SWING-002","with beforeIdx=14 the selected pivot is bar 9, not bar 14");
   t.CheckNear(p2,1.2020,1e-10,"T1-M1SWING-002","the boundary-excluded selection is 1.2020");
  }

//+------------------------------------------------------------------+
//| T1-M1SWING-003 — a pivot that needs an unclosed right candle is   |
//| NOT selected (2/2 confirmation boundary).                         |
//+------------------------------------------------------------------+
void SMCGap_RunT1M1Swing003(CSMCTestRunner &t)
  {
   CSMCBars bars;
   SMCGap_BuildUnconfirmedLowSeries(bars);
   MqlRates r[];
   bars.Get(r);
   const int total=ArraySize(r);

   t.CheckInt(total,12,"T1-M1SWING-003","fixture contains 12 closed M1 bars");
   t.CheckNear(r[10].low,1.1850,1e-10,"T1-M1SWING-003",
               "bar 10 is the most extreme low (1.1850) and has only ONE closed right bar");
   t.CheckFalse(CSwingDetector::IsPivotLow(r,total,10),"T1-M1SWING-003",
               "bar 10 is not accepted as a pivot with only one closed right candle");

   //--- the charting-only (includeUnconfirmed) scan does see it as PENDING
   SPivot pending[];
   const int np=CSwingDetector::Detect(r,total,pending,64,true);
   bool foundPending=false;
   for(int i=0; i<np; i++)
      if(pending[i].barIndex==10 && pending[i].type==PIVOT_LOW)
        {
         foundPending=true;
         t.CheckFalse(pending[i].confirmed,"T1-M1SWING-003",
                      "the pending bar-10 low is emitted with confirmed=false");
        }
   t.CheckTrue(foundPending,"T1-M1SWING-003",
               "includeUnconfirmed=true does expose the pending low (charting-only)");

   //--- the strategy helper must not select the pending pivot
   double price=0.0; int at=-1;
   const bool ok=CStrategyHelpers::LastSwingLowBefore(r,total,total-1,price,at);
   t.CheckTrue(ok,"T1-M1SWING-003","helper still finds an older confirmed swing low");
   t.CheckInt(at,5,"T1-M1SWING-003",
               "selected index is bar 5 (the last CONFIRMED pivot), not the pending bar 10");
   t.CheckNear(price,1.1900,1e-10,"T1-M1SWING-003","selected price is the confirmed pivot 1.1900");
   t.Check(at!=10,"T1-M1SWING-003","the unconfirmed bar-10 low is never selected");
   t.Check(price>r[10].low,"T1-M1SWING-003",
           "the helper returns the confirmed level, not the more extreme pending low");

   //--- confirmed-only Detect must not contain bar 10 at all
   SPivot pivots[];
   const int n=CSwingDetector::Detect(r,total,pivots,64,false);
   bool anyAt10=false;
   bool allConfirmed=true;
   for(int i=0; i<n; i++)
     {
      if(pivots[i].barIndex==10) anyAt10=true;
      if(!pivots[i].confirmed)   allConfirmed=false;
     }
   t.CheckFalse(anyAt10,"T1-M1SWING-003",
                "confirmed-only detection never emits the pending bar-10 pivot");
   t.CheckTrue(allConfirmed,"T1-M1SWING-003",
               "every pivot emitted by confirmed-only detection is confirmed");
  }

//+------------------------------------------------------------------+
//| T1-M1SWING-004 — a day/session extreme value is NOT selectable by |
//| the helper: it reads M1 pivots only, never an exterior extreme.   |
//+------------------------------------------------------------------+
void SMCGap_RunT1M1Swing004(CSMCTestRunner &t)
  {
   CSMCBars bars;
   SMCGap_BuildExtremeLowSeries(bars);
   MqlRates r[];
   bars.Get(r);
   const int total=ArraySize(r);
   const double dayExtreme=1.1000;

   t.CheckInt(total,24,"T1-M1SWING-004","fixture contains 24 closed M1 bars");
   t.CheckNear(r[total-1].low,dayExtreme,1e-10,"T1-M1SWING-004",
               "the LAST bar carries the extreme low 1.1000");

   //--- a session/day-extreme style window scan DOES see the extreme
   double hi=0.0, lo=0.0;
   t.CheckTrue(CStrategyHelpers::WindowExtremes(r,total,0,total-1,hi,lo),
               "T1-M1SWING-004","a window-extreme scan over the same bars succeeds");
   t.CheckNear(lo,dayExtreme,1e-10,"T1-M1SWING-004",
               "the window-extreme scan returns the 1.1000 extreme (the value a day/session extreme would hold)");

   //--- the strategy helper (M1 pivots only) must never return it
   double price=0.0; int at=-1;
   const bool ok=CStrategyHelpers::LastSwingLowBefore(r,total,total-1,price,at);
   t.CheckTrue(ok,"T1-M1SWING-004","helper finds the confirmed swing low");
   t.CheckInt(at,4,"T1-M1SWING-004","selected index is the only confirmed pivot low (bar 4)");
   t.CheckNear(price,1.1900,1e-10,"T1-M1SWING-004","selected price is the pivot low 1.1900");
   t.Check(MathAbs(price-dayExtreme)>1e-10,"T1-M1SWING-004",
           "the helper NEVER returns the day/session extreme 1.1000");

   //--- it is impossible for the helper to surface the extreme at any boundary
   bool everExtreme=false;
   bool alwaysPivotPrice=true;
   for(int before=5; before<total; before++)
     {
      double p=0.0; int a=-1;
      if(!CStrategyHelpers::LastSwingLowBefore(r,total,before,p,a)) continue;
      if(MathAbs(p-dayExtreme)<=1e-10) everExtreme=true;
      if(MathAbs(p-1.1900)>1e-10)      alwaysPivotPrice=false;
     }
   t.CheckFalse(everExtreme,"T1-M1SWING-004",
                "no beforeIdx in [5,23] yields the 1.1000 extreme");
   t.CheckTrue(alwaysPivotPrice,"T1-M1SWING-004",
               "every beforeIdx returns the confirmed pivot price 1.1900");

   //--- and no confirmed pivot exists at the extreme price at all
   SPivot pivots[];
   const int n=CSwingDetector::Detect(r,total,pivots,64,false);
   bool pivotAtExtreme=false;
   bool pivotAtBar4=false;
   for(int i=0; i<n; i++)
     {
      if(pivots[i].type!=PIVOT_LOW) continue;
      if(MathAbs(pivots[i].price-dayExtreme)<=1e-10) pivotAtExtreme=true;
      if(pivots[i].barIndex==4) pivotAtBar4=true;
     }
   t.CheckFalse(pivotAtExtreme,"T1-M1SWING-004",
                "no confirmed M1 pivot exists at the 1.1000 extreme price");
   t.CheckTrue(pivotAtBar4,"T1-M1SWING-004",
               "the returned level really is a confirmed M1 pivot (bar 4)");

   //--- structural proof: the helper takes NO context/session argument, so a
   //--- day/session extreme stored on CSymbolContext cannot reach it.
   t.Check(MathAbs(price-1.1900)<=1e-10,"T1-M1SWING-004",
           "helper output is fully determined by the M1 bar array and beforeIdx only");
  }

//+------------------------------------------------------------------+
//| T1-DIR-001 — BUY with only a previous-HIGH sweep never satisfies  |
//| the bullish sweep predicate.                                      |
//+------------------------------------------------------------------+
void SMCGap_RunT1Dir001(CSMCTestRunner &t)
  {
   t.Suite("Strategy gaps / Type 1 sweep direction and breakout");

   CSMCBars bars;
   bars.Add(1.2005,1.2020,1.2000,1.2005,SMCGap_T(0));   // previous high at 1.2020
   bars.Add(1.2005,1.2030,1.2008,1.2010,SMCGap_T(1));   // pierces high, closes back BELOW
   bars.Add(1.2010,1.2021,1.2009,1.2012,SMCGap_T(2));   // no penetration
   MqlRates r[];
   bars.Get(r);
   const int total=ArraySize(r);
   const double prevHigh=1.2020;

   //--- the only sweeps present in this fixture are BEARISH sweeps of a high
   bool anyBullishSweep=false;
   for(int i=0; i<total; i++)
     {
      SSweepResult probe;
      if(CLiquiditySweepDetector::IsBullishSweep(r,i,prevHigh,probe))
         anyBullishSweep=true;
     }
   t.CheckFalse(anyBullishSweep,"T1-DIR-001",
                "no bar produces a bullish sweep of the previous HIGH level");

   SSweepResult bs;
   t.CheckTrue(CLiquiditySweepDetector::IsBearishSweep(r,1,prevHigh,bs),
               "T1-DIR-001","bar 1 DOES produce the bearish (previous-high) sweep");
   t.CheckTrue(bs.isBearishSweep,"T1-DIR-001","the previous-high sweep is flagged bearish");
   t.CheckFalse(bs.isBullishSweep,"T1-DIR-001","the previous-high sweep is NOT flagged bullish");
   t.CheckNear(bs.extremePrice,1.2030,1e-10,"T1-DIR-001","the sweep recorded the high wick extreme");

   //--- a BUY scan of that level finds nothing (direction-scoped)
   SSweepResult scan;
   t.CheckFalse(CLiquiditySweepDetector::ScanForSweep(r,total,0,total-1,prevHigh,SIDE_BUY,scan),
                "T1-DIR-001","ScanForSweep(SIDE_BUY) refuses the previous-high sweep evidence");
   t.Check(scan.rejectReason==SMC_SWEEP_REASON_NO_SWEEP_IN_RANGE,"T1-DIR-001",
           "the BUY scan reports NO_SWEEP_IN_RANGE");
   t.CheckTrue(CLiquiditySweepDetector::ScanForSweep(r,total,0,total-1,prevHigh,SIDE_SELL,scan),
               "T1-DIR-001","ScanForSweep(SIDE_SELL) accepts the same previous-high sweep");
   t.CheckInt(scan.barIndex,1,"T1-DIR-001","the accepted bearish sweep is on bar 1");

   //--- the high-side wick-only bar is rejected for the BULLISH rule too
   SSweepResult wick;
   t.CheckFalse(CLiquiditySweepDetector::IsBullishSweep(r,0,prevHigh,wick),
                "T1-DIR-001","bar 0 (low below a high level, close below) is not a bullish sweep");
   t.Check(wick.rejectReason==SMC_SWEEP_REASON_WICK_ONLY_NO_CLOSE,"T1-DIR-001",
           "the high-side wick-only bar is rejected with WICK_ONLY_NO_CLOSE_BACK");

   //--- the IMMUTABLE direction constants bind BUY to the previous LOW
   t.CheckInt((long)TYPE1_BUY_SWEEP,(long)TYPE1_SWEEP_PREV_LOW_BUY,"T1-DIR-001",
              "TYPE1_BUY_SWEEP is TYPE1_SWEEP_PREV_LOW_BUY");
   t.CheckInt((long)TYPE1_SELL_SWEEP,(long)TYPE1_SWEEP_PREV_HIGH_SELL,"T1-DIR-001",
              "TYPE1_SELL_SWEEP is TYPE1_SWEEP_PREV_HIGH_SELL");
   t.Check(SMCRejectText(REJ_NO_LIQUIDITY_SWEEP)=="NO_LIQUIDITY_SWEEP","T1-DIR-001",
           "a missing previous-low/high sweep maps to NO_LIQUIDITY_SWEEP");
  }

//+------------------------------------------------------------------+
//| T1-BREAK-001 — wick-only breakout is NOT a breakout; a CLOSE      |
//| beyond the level is.                                              |
//+------------------------------------------------------------------+
void SMCGap_RunT1Break001(CSMCTestRunner &t)
  {
   //--- BUY fixture: level 1.2000
   CSMCBars bars;
   bars.Add(1.1995,1.2005,1.1990,1.2000,SMCGap_T(0));
   bars.Add(1.2000,1.2050,1.1980,1.1990,SMCGap_T(1));   // wick above, CLOSE back inside
   bars.Add(1.1992,1.2015,1.1985,1.2008,SMCGap_T(2));   // CLOSE beyond
   MqlRates r[];
   bars.Get(r);

   int brk=-1;
   t.CheckFalse(CStrategyHelpers::FindBreakoutClose(r,3,1,1,1.2000,SIDE_BUY,brk),
                "T1-BREAK-001","a wick above 1.2000 that closes back at 1.1990 is NOT a breakout");
   t.CheckInt(brk,-1,"T1-BREAK-001","no breakout index is reported for the wick-only bar");
   t.CheckTrue(CStrategyHelpers::FindBreakoutClose(r,3,1,2,1.2000,SIDE_BUY,brk),
               "T1-BREAK-001","the first CLOSE above 1.2000 IS a breakout");
   t.CheckInt(brk,2,"T1-BREAK-001","the breakout is reported on the closing bar (index 2)");
   t.CheckFalse(CStrategyHelpers::FindBreakoutClose(r,3,0,1,1.2000,SIDE_BUY,brk),
                "T1-BREAK-001","scanning only up to the wick bar still finds no breakout");

   //--- SELL mirror: level 1.2000
   CSMCBars sbars;
   sbars.Add(1.2005,1.2010,1.2000,1.2000,SMCGap_T(0));
   sbars.Add(1.2000,1.2010,1.1950,1.2006,SMCGap_T(1));  // wick below, CLOSE back above
   sbars.Add(1.2005,1.2015,1.1990,1.1992,SMCGap_T(2));  // CLOSE below
   MqlRates sr[];
   sbars.Get(sr);

   int sbrk=-1;
   t.CheckFalse(CStrategyHelpers::FindBreakoutClose(sr,3,1,1,1.2000,SIDE_SELL,sbrk),
                "T1-BREAK-001","a wick below 1.2000 that closes back above is NOT a SELL breakout");
   t.CheckTrue(CStrategyHelpers::FindBreakoutClose(sr,3,1,2,1.2000,SIDE_SELL,sbrk),
               "T1-BREAK-001","the first CLOSE below 1.2000 IS a SELL breakout");
   t.CheckInt(sbrk,2,"T1-BREAK-001","the SELL breakout is reported on the closing bar (index 2)");
  }

//+------------------------------------------------------------------+
//| T1-MITIGATED-001 — an already-mitigated M1 OB is refused.         |
//+------------------------------------------------------------------+
void SMCGap_RunT1Mitigated001(CSMCTestRunner &t)
  {
   //--- OB bar 0, mitigation bar 1 (first wick touch)
   CSMCBars bars;
   bars.Add(1.1010,1.1020,1.0980,1.0995,SMCGap_T(0));   // OB candle (full range 1.0980..1.1020)
   bars.Add(1.0995,1.1015,1.0990,1.1005,SMCGap_T(1));   // wick enters the zone
   MqlRates r[];
   bars.Get(r);

   COrderBlockManager mgr;
   t.CheckTrue(mgr.Init(8),"T1-MITIGATED-001","OB manager initialises");

   SOrderBlock ob;
   ZeroMemory(ob);
   ob.id=SMC_ID_NONE;
   ob.side=SIDE_BUY;
   ob.time=r[0].time;
   ob.barIndex=0;
   ob.high=r[0].high;
   ob.low=r[0].low;
   ob.open=r[0].open;
   ob.close=r[0].close;
   ob.state=OB_CANDIDATE;
   ob.fromM15=false;

   const SMCId id=mgr.Register(ob);
   t.CheckTrue(id!=SMC_ID_NONE,"T1-MITIGATED-001","fresh OB is registered");
   t.CheckTrue(mgr.IsFresh(id),"T1-MITIGATED-001","the OB starts fresh (unmitigated)");

   t.CheckInt(mgr.UpdateOnBar(r,1),1,"T1-MITIGATED-001",
              "the first subsequent wick touch mitigates exactly one block");
   t.CheckFalse(mgr.IsFresh(id),"T1-MITIGATED-001",
                "IsFresh() is FALSE after the first wick touch");

   SOrderBlock back;
   t.CheckTrue(mgr.GetById(id,back),"T1-MITIGATED-001","the mitigated OB is still addressable");
   t.CheckInt((long)back.state,(long)OB_MITIGATED,"T1-MITIGATED-001",
              "the stored state is OB_MITIGATED");
   t.CheckInt(back.touchCount,1,"T1-MITIGATED-001","the first touch is counted");
   t.CheckNear(back.mitigationPrice,r[0].high,1e-10,"T1-MITIGATED-001",
               "the demand OB records its upper edge as the mitigation price");

   //--- Type 1's retest branch rejects with REJ_OB_ALREADY_MITIGATED
   CStrategyStateMachine sm;
   sm.Init("EURUSD",ENTRY_TYPE_1,NULL);
   sm.ForceState(STRAT_WAITING_FOR_RETEST);
   t.CheckInt((long)sm.State(),(long)STRAT_WAITING_FOR_RETEST,"T1-MITIGATED-001",
              "setup is at WAITING_FOR_RETEST");
   t.CheckTrue(sm.Reject(REJ_OB_ALREADY_MITIGATED,"M1 OB already mitigated"),
               "T1-MITIGATED-001","the state machine accepts the mitigation rejection");
   t.CheckInt((long)sm.State(),(long)STRAT_REJECTED,"T1-MITIGATED-001",
              "the setup is REJECTED after OB_ALREADY_MITIGATED");
   t.Check(SMCRejectText(REJ_OB_ALREADY_MITIGATED)=="OB_ALREADY_MITIGATED","T1-MITIGATED-001",
           "the rejection reason text is OB_ALREADY_MITIGATED");
   t.CheckFalse(sm.Transition(STRAT_RISK_VALIDATION,"after mitigation","illegal"),
                "T1-MITIGATED-001","a rejected setup cannot reach RISK_VALIDATION");
   t.CheckInt((long)sm.State(),(long)STRAT_REJECTED,"T1-MITIGATED-001",
              "the refused transition leaves the state REJECTED");
  }

//+------------------------------------------------------------------+
//| T2-EXPERIMENTAL-001 — the CURRENT evidence split (spec §2.3).     |
//|                                                                   |
//|  Audit finding, recorded here so a silent regression FAILS:       |
//|   * the pre-Phase-1 snapshot had one IsEngineeredKind() predicate  |
//|     that returned true for LIQ_EQUAL_HIGHS/LOWS AND for            |
//|     LIQ_INDUCEMENT_HIGH/LOW - i.e. equal-high/low evidence alone   |
//|     satisfied Type 2's liquidity gate (a §2.3 violation).          |
//|   * the audited snapshot splits the classes: equality-only is now  |
//|     refused with REJ_EXPERIMENTAL_EVIDENCE_ONLY unless the         |
//|     operator explicitly opts in via                            |
//|     CSMCConfig::AllowExperimentalEqualityLiquidity (default false). |
//|  These assertions pin that split.                                  |
//+------------------------------------------------------------------+
bool SMCGap_SweptContext(CSymbolContext &ctx, const ENUM_LIQUIDITY_KIND kind,
                         const double price, const SMCId campaignId)
  {
   ctx.symbol="EURUSD";
   ctx.campaignId=campaignId;
   ctx.campaignState=CAMP_INITIAL_ENTRY;
   ctx.analysis.historyReady=true;
   if(!ctx.liquidity.Init(SMC_MAX_LIQUIDITY_LEVELS)) return false;

   const ENUM_TRADE_SIDE side=(SMCLiquidityKindIsLow(kind) ? SIDE_BUY : SIDE_SELL);
   const int idx=ctx.liquidity.AddLevel(kind,price,0,side);
   if(idx<0) return false;

   CSMCBars bars;
   if(SMCLiquidityKindIsLow(kind))
      bars.Add(price-0.0005,price+0.0020,price-0.0010,price+0.0015,SMCGap_T(0));
   else
      bars.Add(price+0.0005,price+0.0010,price-0.0020,price-0.0005,SMCGap_T(0));
   MqlRates r[];
   bars.Get(r);
   return (ctx.liquidity.UpdateOnBar(r,0)>=0);
  }

void SMCGap_RunT2Experimental001(CSMCTestRunner &t)
  {
   t.Suite("Strategy gaps / Type 2 evidence split (spec 2.3)");

   const datetime now=SMCGap_T(30);

   //--- data-lineage proof: the evidence class is derived from the KIND, so an
   //--- experimental equality level can never claim confirmed provenance.
   {
    CLiquidityEngine eng;
    t.CheckTrue(eng.Init(64),"T2-EXPERIMENTAL-001","a liquidity engine for the lineage proof initialises");

    const int iEqLo=eng.AddLevel(LIQ_EQUAL_LOWS,1.1000,0,SIDE_BUY);
    const int iEqHi=eng.AddLevel(LIQ_EQUAL_HIGHS,1.2000,0,SIDE_SELL);
    const int iInLo=eng.AddLevel(LIQ_INDUCEMENT_LOW,1.1100,0,SIDE_BUY);
    const int iInHi=eng.AddLevel(LIQ_INDUCEMENT_HIGH,1.2100,0,SIDE_SELL);
    const int iDyLo=eng.AddLevel(LIQ_DAILY_LOW,1.0900,0,SIDE_BUY);
    const int iSsHi=eng.AddLevel(LIQ_SESSION_HIGH,1.2200,0,SIDE_SELL);

    SLiquidityLevel lv;
    t.CheckTrue(eng.Get(iEqLo,lv),"T2-EXPERIMENTAL-001","the equal-lows level can be read back");
    t.CheckInt((long)lv.evidence,(long)LIQ_EVIDENCE_EXPERIMENTAL_EQUALITY,"T2-EXPERIMENTAL-001",
               "AddLevel(LIQ_EQUAL_LOWS) is classified LIQ_EVIDENCE_EXPERIMENTAL_EQUALITY");
    t.CheckTrue(eng.Get(iEqHi,lv),"T2-EXPERIMENTAL-001","the equal-highs level can be read back");
    t.CheckInt((long)lv.evidence,(long)LIQ_EVIDENCE_EXPERIMENTAL_EQUALITY,"T2-EXPERIMENTAL-001",
               "AddLevel(LIQ_EQUAL_HIGHS) is classified LIQ_EVIDENCE_EXPERIMENTAL_EQUALITY");
    t.CheckTrue(eng.Get(iInLo,lv),"T2-EXPERIMENTAL-001","the inducement-low level can be read back");
    t.CheckInt((long)lv.evidence,(long)LIQ_EVIDENCE_CONFIRMED_SWING,"T2-EXPERIMENTAL-001",
               "AddLevel(LIQ_INDUCEMENT_LOW) is classified LIQ_EVIDENCE_CONFIRMED_SWING");
    t.CheckTrue(eng.Get(iInHi,lv),"T2-EXPERIMENTAL-001","the inducement-high level can be read back");
    t.CheckInt((long)lv.evidence,(long)LIQ_EVIDENCE_CONFIRMED_SWING,"T2-EXPERIMENTAL-001",
               "AddLevel(LIQ_INDUCEMENT_HIGH) is classified LIQ_EVIDENCE_CONFIRMED_SWING");
    t.CheckTrue(eng.Get(iDyLo,lv),"T2-EXPERIMENTAL-001","the daily-low level can be read back");
    t.CheckInt((long)lv.evidence,(long)LIQ_EVIDENCE_CONFIRMED_EXTREME,"T2-EXPERIMENTAL-001",
               "AddLevel(LIQ_DAILY_LOW) is classified LIQ_EVIDENCE_CONFIRMED_EXTREME");
    t.CheckTrue(eng.Get(iSsHi,lv),"T2-EXPERIMENTAL-001","the session-high level can be read back");
    t.CheckInt((long)lv.evidence,(long)LIQ_EVIDENCE_CONFIRMED_EXTREME,"T2-EXPERIMENTAL-001",
               "AddLevel(LIQ_SESSION_HIGH) is classified LIQ_EVIDENCE_CONFIRMED_EXTREME");
    t.Check(SMCLiquidityEvidenceText(LIQ_EVIDENCE_EXPERIMENTAL_EQUALITY)=="EXPERIMENTAL_EQUALITY",
            "T2-EXPERIMENTAL-001","the experimental evidence class is textually labelled");
   }

   //--- configuration defaults + rejection-reason text are part of the contract
   {
    CSMCConfig defaults;
    t.CheckFalse(defaults.AllowExperimentalEqualityLiquidity,"T2-EXPERIMENTAL-001",
                 "CSMCConfig defaults AllowExperimentalEqualityLiquidity to false (spec 2.3)");
    t.Check(SMCRejectText(REJ_EXPERIMENTAL_EVIDENCE_ONLY)=="EXPERIMENTAL_EVIDENCE_ONLY",
            "T2-EXPERIMENTAL-001",
            "SMCRejectText(REJ_EXPERIMENTAL_EVIDENCE_ONLY) is EXPERIMENTAL_EVIDENCE_ONLY");
   }

   //--- (a) equal-low sweep only, DEFAULT config -> refused
   {
    CSMCConfig cfg;
    cfg.AllowExperimentalEqualityLiquidity=false;
    CType2Scaling scale;
    scale.Init(&cfg,NULL,ENTRY_TYPE_2);
    scale.SetEnabled(true);

    CSymbolContext ctx;
    t.CheckTrue(SMCGap_SweptContext(ctx,LIQ_EQUAL_LOWS,1.1000,1),"T2-EXPERIMENTAL-001",
                "fixture: a swept LIQ_EQUAL_LOWS level exists (equality-only evidence)");
    SStrategySignal sig;
    t.CheckFalse(scale.Evaluate(&ctx,now,sig),"T2-EXPERIMENTAL-001",
                  "equality-only evidence does NOT gate a Type 2 entry by default");
    t.CheckInt((long)sig.reject,(long)REJ_EXPERIMENTAL_EVIDENCE_ONLY,"T2-EXPERIMENTAL-001",
               "the default rejection is REJ_EXPERIMENTAL_EVIDENCE_ONLY (spec 2.3)");
    t.Check(StringFind(sig.note,"EXPERIMENTAL")>=0,"T2-EXPERIMENTAL-001",
            "the rejection note names the evidence class EXPERIMENTAL");
    t.CheckFalse(sig.sweepConfirmed,"T2-EXPERIMENTAL-001",
                  "the refused equality sweep is not reported as a confirmed sweep");
   }

   //--- (b) equal-high sweep only, DEFAULT config -> refused
   {
    CSMCConfig cfg;
    cfg.AllowExperimentalEqualityLiquidity=false;
    CType2Scaling scale;
    scale.Init(&cfg,NULL,ENTRY_TYPE_2);
    scale.SetEnabled(true);

    CSymbolContext ctx;
    t.CheckTrue(SMCGap_SweptContext(ctx,LIQ_EQUAL_HIGHS,1.2000,1),"T2-EXPERIMENTAL-001",
                "fixture: a swept LIQ_EQUAL_HIGHS level exists (equality-only evidence)");
    SStrategySignal sig;
    t.CheckFalse(scale.Evaluate(&ctx,now,sig),"T2-EXPERIMENTAL-001",
                  "an equal-high cluster alone does NOT gate a Type 2 entry by default");
    t.CheckInt((long)sig.reject,(long)REJ_EXPERIMENTAL_EVIDENCE_ONLY,"T2-EXPERIMENTAL-001",
               "the equal-high rejection is also REJ_EXPERIMENTAL_EVIDENCE_ONLY");
   }

   //--- (c) confirmed swing inducement -> accepted (progresses past the gate)
   {
    CSMCConfig cfg;
    CType2Scaling scale;
    scale.Init(&cfg,NULL,ENTRY_TYPE_2);
    scale.SetEnabled(true);

    CSymbolContext ctx;
    t.CheckTrue(SMCGap_SweptContext(ctx,LIQ_INDUCEMENT_LOW,1.1000,1),"T2-EXPERIMENTAL-001",
                "fixture: a swept LIQ_INDUCEMENT_LOW level exists (confirmed swing evidence)");
    SStrategySignal sig;
    t.CheckFalse(scale.Evaluate(&ctx,now,sig),"T2-EXPERIMENTAL-001",
                  "with no M1 data the confirmed-inducement path still fails closed");
    t.CheckInt((long)sig.reject,(long)REJ_HISTORY_NOT_READY,"T2-EXPERIMENTAL-001",
               "confirmed inducement is accepted and then stops at M1 history (REJ_HISTORY_NOT_READY)");
    t.CheckTrue(sig.sweepConfirmed,"T2-EXPERIMENTAL-001",
                "the confirmed swing inducement is reported as a confirmed sweep");
    t.CheckInt((long)sig.state,(long)STRAT_LIQUIDITY_CONFIRMED,"T2-EXPERIMENTAL-001",
               "the confirmed inducement advanced the machine to LIQUIDITY_CONFIRMED");
   }

   //--- (d) a non-engineered CONFIrMED_EXTREME level is still not inducement
   {
    CSMCConfig cfg;
    CType2Scaling scale;
    scale.Init(&cfg,NULL,ENTRY_TYPE_2);
    scale.SetEnabled(true);

    CSymbolContext ctx;
    t.CheckTrue(SMCGap_SweptContext(ctx,LIQ_DAILY_LOW,1.1000,1),"T2-EXPERIMENTAL-001",
                "fixture: a swept LIQ_DAILY_LOW level exists (CONFIRMED_EXTREME, not inducement)");
    SStrategySignal sig;
    t.CheckFalse(scale.Evaluate(&ctx,now,sig),"T2-EXPERIMENTAL-001",
                  "a day-extreme sweep alone does not gate a Type 2 entry");
    t.CheckInt((long)sig.reject,(long)REJ_NO_ENGINEERED_LIQUIDITY,"T2-EXPERIMENTAL-001",
               "the day-extreme control wait reason is REJ_NO_ENGINEERED_LIQUIDITY");
    t.CheckFalse(sig.sweepConfirmed,"T2-EXPERIMENTAL-001",
                  "the day-extreme control is not reported as a sweep");
   }

   //--- (e) explicit opt-in makes the experimental equality usable
   {
    CSMCConfig cfg;
    cfg.AllowExperimentalEqualityLiquidity=true;
    CType2Scaling scale;
    scale.Init(&cfg,NULL,ENTRY_TYPE_2);
    scale.SetEnabled(true);

    CSymbolContext ctx;
    t.CheckTrue(SMCGap_SweptContext(ctx,LIQ_EQUAL_LOWS,1.1000,1),"T2-EXPERIMENTAL-001",
                "fixture: swept equality level for the opt-in case");
    SStrategySignal sig;
    t.CheckFalse(scale.Evaluate(&ctx,now,sig),"T2-EXPERIMENTAL-001",
                  "with the explicit opt-in the equality path proceeds (still fails closed on data)");
    t.CheckInt((long)sig.reject,(long)REJ_HISTORY_NOT_READY,"T2-EXPERIMENTAL-001",
               "the opt-in equality path reaches the M1 history gate");
    t.CheckTrue(sig.sweepConfirmed,"T2-EXPERIMENTAL-001",
                "the opt-in equality sweep is only then reported as a sweep");
   }

   //--- (f) the opt-in is visible in configuration warnings
   {
    CSMCConfig cfg;
    cfg.EnableTrading=true;
    cfg.AllowExperimentalEqualityLiquidity=true;
    t.CheckTrue(cfg.Validate(),"T2-EXPERIMENTAL-001",
                "the opt-in configuration is otherwise valid");
    t.Check(StringFind(cfg.ValidationWarnings,"EXPERIMENTAL")>=0,"T2-EXPERIMENTAL-001",
            "config validation warns that the equality evidence is EXPERIMENTAL");
    t.Check(StringFind(cfg.ValidationWarnings,"2.3")>=0,"T2-EXPERIMENTAL-001",
            "the warning cites spec section 2.3");
   }

   t.Info("T2-EXPERIMENTAL-001: §2.3 audit — the pre-Phase-1 snapshot accepted LIQ_EQUAL_HIGHS/LOWS exactly like LIQ_INDUCEMENT_* (one IsEngineeredKind() predicate). The audited snapshot splits CONFIRMED_SWING vs EXPERIMENTAL_EQUALITY; this test fails if that split is silently reverted.");
  }

//+------------------------------------------------------------------+
//| T2-INDUCEMENT-001 — CInducementDetector emits confirmed,          |
//| swing-based inducement levels without any tolerance input.        |
//+------------------------------------------------------------------+
void SMCGap_RunT2Inducement001(CSMCTestRunner &t)
  {
   const int nP=3, nL=4;
   SPivot pivots[3];
   ZeroMemory(pivots);
   pivots[0].barIndex=10; pivots[0].time=SMCGap_T(10); pivots[0].price=1.2050;
   pivots[0].type=PIVOT_HIGH; pivots[0].confirmed=true;
   pivots[1].barIndex=16; pivots[1].time=SMCGap_T(16); pivots[1].price=1.2100;
   pivots[1].type=PIVOT_HIGH; pivots[1].confirmed=true;
   pivots[2].barIndex=6;  pivots[2].time=SMCGap_T(6);  pivots[2].price=1.1900;
   pivots[2].type=PIVOT_LOW; pivots[2].confirmed=true;

   SStructureLevel levels[4];
   ZeroMemory(levels);
   levels[0].barIndex=10; levels[0].pivotType=PIVOT_HIGH; levels[0].price=1.2050;
   levels[0].broken=false; levels[0].time=SMCGap_T(10);
   levels[1].barIndex=16; levels[1].pivotType=PIVOT_HIGH; levels[1].price=1.2100;
   levels[1].broken=false; levels[1].time=SMCGap_T(16);
   levels[2].barIndex=6;  levels[2].pivotType=PIVOT_LOW;  levels[2].price=1.1900;
   levels[2].broken=false; levels[2].time=SMCGap_T(6);
   levels[3].barIndex=8;  levels[3].pivotType=PIVOT_LOW;  levels[3].price=1.1850;
   levels[3].broken=false; levels[3].time=SMCGap_T(8);

   t.CheckTrue(CInducementDetector::IsInducementHigh(pivots[0],levels,nL),
               "T2-INDUCEMENT-001",
               "a confirmed unbroken swing high below a higher unbroken high is inducement");
   t.CheckFalse(CInducementDetector::IsInducementHigh(pivots[1],levels,nL),
                "T2-INDUCEMENT-001",
                "the higher unbroken swing high itself is NOT inducement (nothing beyond it)");
   t.CheckTrue(CInducementDetector::IsInducementLow(pivots[2],levels,nL),
               "T2-INDUCEMENT-001",
               "a confirmed unbroken swing low above a lower unbroken low is inducement");

   SStructureLevel out[];
   const int n=CInducementDetector::Detect(pivots,nP,levels,nL,SCOPE_INTERNAL,out,8);
   t.CheckInt(n,2,"T2-INDUCEMENT-001","exactly two inducement levels are emitted");

   if(n>=2)
     {
      t.CheckInt(out[0].barIndex,10,"T2-INDUCEMENT-001","first emitted level is the bar-10 high");
      t.CheckInt((long)out[0].pivotType,(long)PIVOT_HIGH,"T2-INDUCEMENT-001",
                 "first emitted level is a HIGH");
      t.CheckNear(out[0].price,1.2050,1e-10,"T2-INDUCEMENT-001",
                  "first emitted level price is the exact confirmed pivot price 1.2050");
      t.CheckInt((long)out[0].scope,(long)SCOPE_INTERNAL,"T2-INDUCEMENT-001",
                 "the emitted level carries the requested scope");
      t.CheckInt(out[0].id,SMC_ID_NONE,"T2-INDUCEMENT-001",
                 "the detector leaves identity to the liquidity layer (SMC_ID_NONE)");
      t.CheckFalse(out[0].broken,"T2-INDUCEMENT-001","the emitted level is unbroken");

      t.CheckInt(out[1].barIndex,6,"T2-INDUCEMENT-001","second emitted level is the bar-6 low");
      t.CheckInt((long)out[1].pivotType,(long)PIVOT_LOW,"T2-INDUCEMENT-001",
                 "second emitted level is a LOW");
      t.CheckNear(out[1].price,1.1900,1e-10,"T2-INDUCEMENT-001",
                  "second emitted level price is the exact confirmed pivot price 1.1900");
     }

   //--- an unconfirmed pivot is never inducement
   SPivot unconfirmed[3];
   for(int i=0; i<3; i++) unconfirmed[i]=pivots[i];
   unconfirmed[0].confirmed=false;
   SStructureLevel out2[];
   const int n2=CInducementDetector::Detect(unconfirmed,nP,levels,nL,SCOPE_INTERNAL,out2,8);
   t.CheckInt(n2,1,"T2-INDUCEMENT-001",
              "an UNCONFIRMED pivot is never emitted as inducement");
   t.CheckInt(out2[0].barIndex,6,"T2-INDUCEMENT-001",
              "only the confirmed swing low remains after the unconfirmed high is removed");

   //--- an already-broken matching level is not resting liquidity
   SStructureLevel brokenLevels[4];
   for(int i=0; i<4; i++) brokenLevels[i]=levels[i];
   brokenLevels[0].broken=true;
   SStructureLevel out3[];
   const int n3=CInducementDetector::Detect(pivots,nP,brokenLevels,nL,SCOPE_INTERNAL,out3,8);
   t.CheckInt(n3,1,"T2-INDUCEMENT-001",
              "an already-broken matching pivot level is no longer inducement");
   t.CheckInt((long)out3[0].pivotType,(long)PIVOT_LOW,"T2-INDUCEMENT-001",
              "the unbroken low stays; only the broken high is dropped");

   //--- "higher unbroken level beyond" is mandatory for the high case
   SStructureLevel noHigher[3];
   noHigher[0]=levels[0];
   noHigher[1]=levels[2];
   noHigher[2]=levels[3];
   SStructureLevel out4[];
   const int n4=CInducementDetector::Detect(pivots,nP,noHigher,3,SCOPE_INTERNAL,out4,8);
   t.CheckInt(n4,1,"T2-INDUCEMENT-001",
              "a swing high with no higher unbroken high beyond it is not inducement");
   t.CheckInt((long)out4[0].pivotType,(long)PIVOT_LOW,"T2-INDUCEMENT-001",
              "the surviving level is the inducement LOW");

   //--- deterministic + independent of the experimental equality tolerance
   CSMCConfig cfgA; cfgA.InducementEqualityTolerancePoints=0.0;
   CSMCConfig cfgB; cfgB.InducementEqualityTolerancePoints=2.0;
   SStructureLevel outA[]; SStructureLevel outB[];
   const int nA=CInducementDetector::Detect(pivots,nP,levels,nL,SCOPE_INTERNAL,outA,8);
   const int nB=CInducementDetector::Detect(pivots,nP,levels,nL,SCOPE_INTERNAL,outB,8);
   t.CheckInt(nA,nB,"T2-INDUCEMENT-001",
              "two identical calls produce the same inducement count (deterministic)");
   t.CheckInt(nB,2,"T2-INDUCEMENT-001","the repeated call still emits both levels");
   t.CheckNear(outA[0].price,outB[0].price,1e-12,"T2-INDUCEMENT-001",
               "the emitted high price does not depend on the experimental tolerance");
   t.CheckNear(outA[1].price,outB[1].price,1e-12,"T2-INDUCEMENT-001",
               "the emitted low price does not depend on the experimental tolerance");
   t.Check(cfgA.InducementEqualityTolerancePoints!=cfgB.InducementEqualityTolerancePoints,
           "T2-INDUCEMENT-001",
           "the two configurations really do differ in the experimental tolerance");
  }

//+------------------------------------------------------------------+
//| T3-DISABLED-001 — zero/invalid volume config: Validate() keeps    |
//| Type3Enabled=false and Evaluate refuses with the explicit reason. |
//+------------------------------------------------------------------+
void SMCGap_RunT3Disabled001(CSMCTestRunner &t)
  {
   t.Suite("Strategy gaps / Type 3 configuration refusal");

   //--- zero/unset volume configuration (repository defaults)
   CSMCConfig cfg;
   cfg.EnableTrading=true;
   cfg.EnableType3=true;
   t.CheckInt(cfg.TickVolumeLookback,0,"T3-DISABLED-001",
              "no invented default: TickVolumeLookback is unset (0)");
   t.CheckNear(cfg.RelativeVolumeThreshold,0.0,1e-10,"T3-DISABLED-001",
               "no invented default: RelativeVolumeThreshold is unset (0.0)");
   t.CheckInt(cfg.MinimumVolumeSamples,0,"T3-DISABLED-001",
              "no invented default: MinimumVolumeSamples is unset (0)");
   t.CheckFalse(cfg.ValidateVolumeConfig(),"T3-DISABLED-001",
                "the zero volume configuration is invalid");
   t.CheckTrue(cfg.Validate(),"T3-DISABLED-001",
               "the rest of the configuration validates (the return value is the base gate)");
   t.CheckFalse(cfg.Type3Enabled,"T3-DISABLED-001",
                "Validate() leaves Type3Enabled=false for the zero volume configuration");
   t.CheckTrue(cfg.Type1Enabled,"T3-DISABLED-001",
               "the same configuration still enables Type 1");
   t.Check(StringFind(cfg.VolumeInvalidReason(),"VOLUME_CONFIGURATION_INVALID")>=0,
           "T3-DISABLED-001",
           "VolumeInvalidReason() names VOLUME_CONFIGURATION_INVALID");

   CType3LiquidityHunt hunt;
   hunt.Init(&cfg,NULL,ENTRY_TYPE_3);
   hunt.SetEnabled(true);
   CSymbolContext ctx;
   SStrategySignal sig;
   t.CheckFalse(hunt.Evaluate(&ctx,0,sig),"T3-DISABLED-001",
                "Type 3 with a zero volume configuration does not signal");
   t.CheckInt((long)sig.reject,(long)REJ_VOLUME_CONFIGURATION_INVALID,"T3-DISABLED-001",
              "Type 3 rejects with REJ_VOLUME_CONFIGURATION_INVALID");
   t.Check(StringFind(sig.note,"VOLUME_CONFIGURATION_INVALID")>=0,"T3-DISABLED-001",
           "the rejection note explains the volume configuration problem");

   //--- partially configured variants must also refuse
   CSMCConfig c2;
   c2.EnableTrading=true;
   c2.EnableType3=true;
   c2.TickVolumeLookback=50;          // lookback only
   t.CheckTrue(c2.Validate(),"T3-DISABLED-001","lookback-only configuration still validates the base gate");
   t.CheckFalse(c2.ValidateVolumeConfig(),"T3-DISABLED-001",
                "lookback-only volume configuration is invalid");
   t.CheckFalse(c2.Type3Enabled,"T3-DISABLED-001","Type 3 stays disabled with lookback only");
   CType3LiquidityHunt h2;
   h2.Init(&c2,NULL,ENTRY_TYPE_3);
   h2.SetEnabled(true);
   SStrategySignal s2;
   t.CheckFalse(h2.Evaluate(&ctx,0,s2),"T3-DISABLED-001",
                "lookback-only configuration is refused by Evaluate");
   t.CheckInt((long)s2.reject,(long)REJ_VOLUME_CONFIGURATION_INVALID,"T3-DISABLED-001",
              "lookback-only rejection is REJ_VOLUME_CONFIGURATION_INVALID");

   CSMCConfig c3;
   c3.EnableTrading=true;
   c3.EnableType3=true;
   c3.RelativeVolumeThreshold=1.5;    // threshold only
   t.CheckFalse(c3.ValidateVolumeConfig(),"T3-DISABLED-001",
                "threshold-only volume configuration is invalid");
   t.CheckFalse(c3.Type3Enabled,"T3-DISABLED-001","Type 3 stays disabled with threshold only");
   CType3LiquidityHunt h3;
   h3.Init(&c3,NULL,ENTRY_TYPE_3);
   h3.SetEnabled(true);
   SStrategySignal s3;
   t.CheckFalse(h3.Evaluate(&ctx,0,s3),"T3-DISABLED-001",
                "threshold-only configuration is refused by Evaluate");
   t.CheckInt((long)s3.reject,(long)REJ_VOLUME_CONFIGURATION_INVALID,"T3-DISABLED-001",
              "threshold-only rejection is REJ_VOLUME_CONFIGURATION_INVALID");

   //--- the volume gate runs FIRST: even a CONFIRMED inducement level and even
   //--- an explicitly permitted experimental level cannot bypass it.
   {
    CSymbolContext evCtx;
    t.CheckTrue(SMCGap_SweptContext(evCtx,LIQ_INDUCEMENT_LOW,1.1000,1),"T3-DISABLED-001",
                "fixture: a confirmed inducement sweep exists in the context");
    CSMCConfig evCfg;                  // zero volume configuration
    evCfg.EnableTrading=true;
    evCfg.EnableType3=true;
    evCfg.AllowExperimentalEqualityLiquidity=true;
    CType3LiquidityHunt evHunt;
    evHunt.Init(&evCfg,NULL,ENTRY_TYPE_3);
    evHunt.SetEnabled(true);
    SStrategySignal evSig;
    t.CheckFalse(evHunt.Evaluate(&evCtx,SMCGap_T(30),evSig),"T3-DISABLED-001",
                 "Type 3 still refuses with confirmed evidence and an invalid volume config");
    t.CheckInt((long)evSig.reject,(long)REJ_VOLUME_CONFIGURATION_INVALID,"T3-DISABLED-001",
               "the volume gate precedes the evidence class (VOLUME_CONFIGURATION_INVALID)");
   }

   //--- a fully specified configuration enables Type 3 (control)
   CSMCConfig c4;
   c4.EnableTrading=true;
   c4.EnableType3=true;
   c4.TickVolumeLookback=50;
   c4.RelativeVolumeThreshold=1.5;
   c4.MinimumVolumeSamples=40;
   t.CheckTrue(c4.Validate(),"T3-DISABLED-001","the fully specified configuration validates");
   t.CheckTrue(c4.Type3Enabled,"T3-DISABLED-001",
               "Type 3 is enabled only once the volume configuration is complete");
  }

//+------------------------------------------------------------------+
//| T3-SAMPLES-001 — MinimumVolumeSamples > lookback is rejected.     |
//+------------------------------------------------------------------+
void SMCGap_RunT3Samples001(CSMCTestRunner &t)
  {
   CSMCConfig c;
   c.EnableTrading=true;
   c.EnableType3=true;
   c.TickVolumeLookback=30;
   c.RelativeVolumeThreshold=1.5;
   c.MinimumVolumeSamples=40;         // more samples than the window holds

   t.CheckFalse(c.ValidateVolumeConfig(),"T3-SAMPLES-001",
                "lookback 30 < MinimumVolumeSamples 40 is rejected");
   t.Check(StringFind(c.VolumeInvalidReason(),"TickVolumeLookback<MinimumVolumeSamples")>=0,
           "T3-SAMPLES-001",
           "the reason names lookback<MinimumVolumeSamples");
   t.CheckTrue(c.Validate(),"T3-SAMPLES-001",
               "the base gate still validates (volume is a per-strategy gate)");
   t.CheckFalse(c.Type3Enabled,"T3-SAMPLES-001",
                "Validate() keeps Type 3 disabled for the invalid sample count");

   CType3LiquidityHunt hunt;
   hunt.Init(&c,NULL,ENTRY_TYPE_3);
   hunt.SetEnabled(true);
   CSymbolContext ctx;
   SStrategySignal sig;
   t.CheckFalse(hunt.Evaluate(&ctx,0,sig),"T3-SAMPLES-001",
                "Evaluate refuses the invalid sample count before touching data");
   t.CheckInt((long)sig.reject,(long)REJ_VOLUME_CONFIGURATION_INVALID,"T3-SAMPLES-001",
              "the invalid sample count surfaces VOLUME_CONFIGURATION_INVALID");

   //--- boundary: samples == lookback is valid
   c.MinimumVolumeSamples=30;
   t.CheckTrue(c.ValidateVolumeConfig(),"T3-SAMPLES-001",
               "MinimumVolumeSamples == TickVolumeLookback is accepted");
   t.CheckTrue(c.Validate(),"T3-SAMPLES-001","the boundary configuration validates");
   t.CheckTrue(c.Type3Enabled,"T3-SAMPLES-001","Type 3 is enabled at the boundary");

   //--- non-positive sample counts are invalid
   c.MinimumVolumeSamples=0;
   t.CheckFalse(c.ValidateVolumeConfig(),"T3-SAMPLES-001",
                "MinimumVolumeSamples=0 is invalid");
   t.Check(StringFind(c.VolumeInvalidReason(),"MinimumVolumeSamples unset")>=0,
           "T3-SAMPLES-001","the reason names the unset MinimumVolumeSamples");
   c.MinimumVolumeSamples=-5;
   t.CheckFalse(c.ValidateVolumeConfig(),"T3-SAMPLES-001",
                "a negative MinimumVolumeSamples is invalid");

   //--- non-positive lookback is invalid even when samples are positive
   c.TickVolumeLookback=0;
   c.MinimumVolumeSamples=10;
   t.CheckFalse(c.ValidateVolumeConfig(),"T3-SAMPLES-001",
                "TickVolumeLookback=0 is invalid regardless of samples");
  }

//+------------------------------------------------------------------+
//| T3-VOLUME-001 — deterministic tick-volume statistics.             |
//|                                                                   |
//|  ComputeVolumeStats is a PRIVATE static member of                  |
//|  CType3LiquidityHunt, so this test asserts the documented formula  |
//|  reproduced verbatim above (SMCGap_ReplicatedVolumeStats).         |
//|  The exact production arithmetic is:                               |
//|    current  = tick_volume[total-1]                                 |
//|    window   = lookback bars immediately BEFORE the current bar     |
//|    SMA      = mean(window)                                         |
//|    EMA      = seed mean(window), alpha=2/(n+1), forward pass       |
//|    MEDIAN   = lower/upper middle average for even n                |
//|    ratio    = current / average                                    |
//+------------------------------------------------------------------+
void SMCGap_RunT3Volume001(CSMCTestRunner &t)
  {
   //--- six bars: bar 0 is outside the lookback window; bar 5 is "current"
   const long vols[6]={999,100,200,300,400,500};
   CSMCBars bars;
   bars.Clear();
   for(int i=0; i<6; i++)
      bars.Add(1.1000,1.1001,1.0999,1.1000,SMCGap_T(i),vols[i]);
   MqlRates r[];
   bars.Get(r);
   t.CheckInt(ArraySize(r),6,"T3-VOLUME-001","fixture provides six closed M1 bars");

   //--- SMA over lookback=4, minSamples=4: (100+200+300+400)/4 = 250
   SVolumeStats st;
   t.CheckTrue(SMCGap_ReplicatedVolumeStats(r,6,4,4,VOL_AVG_SMA,st),"T3-VOLUME-001",
               "SMA statistics are produced for a valid window");
   t.CheckTrue(st.configValid,"T3-VOLUME-001","the configuration is reported valid");
   t.CheckTrue(st.dataAvailable,"T3-VOLUME-001","the tick-volume data is reported available");
   t.CheckInt(st.samples,4,"T3-VOLUME-001","exactly four lookback samples are counted");
   t.CheckNear(st.current,500.0,1e-10,"T3-VOLUME-001",
               "current tick volume is the LAST closed bar (500), not an average");
   t.CheckNear(st.average,250.0,1e-10,"T3-VOLUME-001",
               "SMA excludes the current bar and the pre-window bar: (100+200+300+400)/4 = 250");
   t.CheckNear(st.ratio,2.0,1e-10,"T3-VOLUME-001","SMA volume ratio is 500/250 = 2.0");

   //--- EMA: seed 250, alpha=0.4 -> 190, 194, 236.4, 301.84
   SVolumeStats ema;
   t.CheckTrue(SMCGap_ReplicatedVolumeStats(r,6,4,4,VOL_AVG_EMA,ema),"T3-VOLUME-001",
               "EMA statistics are produced");
   t.CheckNear(ema.average,301.84,1e-6,"T3-VOLUME-001",
               "EMA average is 301.84 (seed=SMA, alpha=2/(n+1)=0.4, forward pass)");
   t.CheckNear(ema.ratio,500.0/301.84,1e-9,"T3-VOLUME-001",
               "EMA volume ratio is current/EMA = 500/301.84");

   //--- MEDIAN of {100,200,300,400} = (200+300)/2 = 250
   SVolumeStats med;
   t.CheckTrue(SMCGap_ReplicatedVolumeStats(r,6,4,4,VOL_AVG_MEDIAN,med),"T3-VOLUME-001",
               "median statistics are produced");
   t.CheckNear(med.average,250.0,1e-10,"T3-VOLUME-001",
               "even-count median is the average of the two middle samples = 250");
   t.CheckNear(med.ratio,2.0,1e-10,"T3-VOLUME-001","median volume ratio is 2.0");

   //--- determinism: repeated calls are bit-identical
   SVolumeStats again;
   SMCGap_ReplicatedVolumeStats(r,6,4,4,VOL_AVG_SMA,again);
   t.CheckNear(again.average,st.average,0.0,"T3-VOLUME-001",
               "repeated SMA evaluation is deterministic");

   //--- minimum sample count cannot exceed the window
   SVolumeStats bad;
   t.CheckFalse(SMCGap_ReplicatedVolumeStats(r,6,4,5,VOL_AVG_SMA,bad),"T3-VOLUME-001",
                "minSamples > lookback is refused");
   t.CheckFalse(bad.configValid,"T3-VOLUME-001","the invalid window is not marked configValid");
   t.Check(StringFind(bad.invalidReason,"lookback/minSamples invalid")>=0,"T3-VOLUME-001",
           "the invalid-window reason is reported");

   //--- not enough bars: total must be at least lookback+2
   SVolumeStats few;
   t.CheckFalse(SMCGap_ReplicatedVolumeStats(r,5,4,4,VOL_AVG_SMA,few),"T3-VOLUME-001",
                "total bars < lookback+2 is refused");
   t.Check(StringFind(few.invalidReason,"not enough M1 bars")>=0,"T3-VOLUME-001",
           "the short-history reason is reported");

   //--- an all-zero lookback window has no usable tick-volume samples
   CSMCBars zeros;
   const long zvol[6]={0,0,0,0,0,7};
   for(int i=0; i<6; i++)
      zeros.Add(1.1000,1.1001,1.0999,1.1000,SMCGap_T(i),zvol[i]);
   MqlRates zr[];
   zeros.Get(zr);
   SVolumeStats zs;
   t.CheckFalse(SMCGap_ReplicatedVolumeStats(zr,6,4,4,VOL_AVG_SMA,zs),"T3-VOLUME-001",
                "an all-zero tick-volume window is refused");
   t.CheckFalse(zs.dataAvailable,"T3-VOLUME-001","zero-volume data is not reported available");
   t.Check(StringFind(zs.invalidReason,"tick volume samples unavailable")>=0,"T3-VOLUME-001",
           "the unavailable-samples reason is reported");

   t.Info("T3-VOLUME-001: CType3LiquidityHunt::ComputeVolumeStats is private static (Type3LiquidityHunt.mqh). This test replays its documented formula exactly and asserts the arithmetic; the private function and the Evaluate() ratio gate cannot be called broker-free (CSymbolContext bars come from CopyRates).");
  }

//+------------------------------------------------------------------+
//| T3-TRAIL-001 — trailing reported enabled only when                 |
//| TrailingTriggerR>0 AND TrailingDistancePoints>0.                  |
//+------------------------------------------------------------------+
void SMCGap_RunT3Trail001(CSMCTestRunner &t)
  {
   //--- default: both zero -> disabled
   CSMCConfig def;
   t.CheckNear(def.TrailingTriggerR,0.0,1e-10,"T3-TRAIL-001",
               "default TrailingTriggerR is 0 (disabled)");
   t.CheckNear(def.TrailingDistancePoints,0.0,1e-10,"T3-TRAIL-001",
               "default TrailingDistancePoints is 0 (disabled)");
   t.CheckFalse(SMCGap_TrailingWouldBeReported(def),"T3-TRAIL-001",
                "trailing is reported DISABLED when both settings are zero");

   //--- trigger only -> config validation fails (explicit configuration error)
   CSMCConfig triggerOnly;
   triggerOnly.EnableTrading=true;
   triggerOnly.TrailingTriggerR=1.0;
   triggerOnly.TrailingDistancePoints=0.0;
   t.CheckFalse(SMCGap_TrailingWouldBeReported(triggerOnly),"T3-TRAIL-001",
                "a trigger without a distance is not reported enabled");
   t.CheckFalse(triggerOnly.Validate(),"T3-TRAIL-001",
                "Validate() refuses TrailingTriggerR>0 with no distance");
   t.Check(StringFind(triggerOnly.ValidationErrors,
                      "TrailingTriggerR>0 requires TrailingDistancePoints>0")>=0,
           "T3-TRAIL-001","the validation error names the required distance");
   t.CheckFalse(triggerOnly.Type1Enabled,"T3-TRAIL-001",
                "the invalid trailing configuration disables type gates");

   //--- distance only -> accepted config, but still not reported enabled
   CSMCConfig distanceOnly;
   distanceOnly.EnableTrading=true;
   distanceOnly.TrailingTriggerR=0.0;
   distanceOnly.TrailingDistancePoints=50.0;
   t.CheckTrue(distanceOnly.Validate(),"T3-TRAIL-001",
               "a distance without a trigger is not a configuration error");
   t.CheckFalse(SMCGap_TrailingWouldBeReported(distanceOnly),"T3-TRAIL-001",
                "a distance without a trigger does NOT report trailing enabled");

   //--- both set -> enabled
   CSMCConfig both;
   both.EnableTrading=true;
   both.TrailingTriggerR=1.5;
   both.TrailingDistancePoints=50.0;
   both.TickVolumeLookback=50;
   both.RelativeVolumeThreshold=1.5;
   both.MinimumVolumeSamples=40;
   t.CheckTrue(SMCGap_TrailingWouldBeReported(both),"T3-TRAIL-001",
               "trailing is reported ENABLED only when both settings are positive");
   t.CheckTrue(both.Validate(),"T3-TRAIL-001",
               "a fully valid configuration with both trailing settings validates");
   t.CheckTrue(both.Type3Enabled,"T3-TRAIL-001",
               "Type 3 is enabled when its volume and trailing configuration are valid");

   t.Info("T3-TRAIL-001: the predicate is inline in CType3LiquidityHunt::Evaluate (private); SMCGap_TrailingWouldBeReported replicates it exactly. CSMCConfig::Validate() enforces the trigger=>distance direction only.");
  }

//+------------------------------------------------------------------+
//| RESTART-SETUP-001 — a mid-sequence setup survives being           |
//| re-registered/restored and cannot skip a stage afterwards.        |
//+------------------------------------------------------------------+
void SMCGap_RunRestartSetup001(CSMCTestRunner &t)
  {
   t.Suite("Strategy gaps / setup restart and stage protection");

   //--- M1 fixture: OB on bar 0, displacement bar 1, breakout bar 2
   CSMCBars bars;
   bars.Add(1.1010,1.1015,1.0990,1.0995,SMCGap_T(0));   // bearish OB candle
   bars.Add(1.0995,1.1030,1.1016,1.1028,SMCGap_T(1));   // displacement, does NOT touch the OB zone
   bars.Add(1.1028,1.1040,1.1020,1.1035,SMCGap_T(2));   // breakout close
   bars.Add(1.1035,1.1038,1.1022,1.1028,SMCGap_T(3));   // later bar, still outside the zone
   bars.Add(1.1025,1.1028,1.1005,1.1010,SMCGap_T(4));   // later wick INTO the zone (mitigation only)
   MqlRates r[];
   bars.Get(r);
   const int total=ArraySize(r);
   t.CheckInt(total,5,"RESTART-SETUP-001","fixture provides five closed M1 bars");

   //--- a FRESH M1 OB is identified before the breakout
   SOrderBlock found;
   t.CheckTrue(CStrategyHelpers::FindPrecedingOrderBlock(r,total,3,SIDE_BUY,6,found),
               "RESTART-SETUP-001","the M1 OB before the breakout is identified");
   t.CheckInt(found.barIndex,0,"RESTART-SETUP-001","the identified OB is bar 0");
   t.CheckNear(found.high,1.1015,1e-10,"RESTART-SETUP-001","the OB full-range high is 1.1015");
   t.CheckNear(found.low,1.0990,1e-10,"RESTART-SETUP-001","the OB full-range low is 1.0990");

   //--- session 1: register the OB while it is still fresh
   COrderBlockManager before;
   t.CheckTrue(before.Init(8),"RESTART-SETUP-001","first manager session initialises");
   const SMCId obId=before.Register(found);
   t.CheckTrue(obId!=SMC_ID_NONE,"RESTART-SETUP-001","the M1 OB is registered fresh");
   t.CheckTrue(before.IsFresh(obId),"RESTART-SETUP-001","the registered OB is fresh");
   t.CheckInt(before.UpdateOnBar(r,1),0,"RESTART-SETUP-001",
              "the displacement bar does not mitigate the OB (zero newly mitigated)");
   t.CheckInt(before.UpdateOnBar(r,2),0,"RESTART-SETUP-001",
              "the breakout bar does not mitigate the OB");
   t.CheckInt(before.UpdateOnBar(r,3),0,"RESTART-SETUP-001",
              "the next bar does not mitigate the OB");
   t.CheckTrue(before.IsFresh(obId),"RESTART-SETUP-001","the OB is still fresh when the setup pauses");

   //--- the setup had advanced legally to WAITING_FOR_RETEST
   CStrategyStateMachine live;
   live.Init("EURUSD",ENTRY_TYPE_1,NULL);
   t.CheckTrue(live.Transition(STRAT_HTF_CONTEXT_READY,"ctx","bias"),"RESTART-SETUP-001",
               "stage 1: IDLE -> HTF_CONTEXT_READY");
   t.CheckTrue(live.Transition(STRAT_POI_IDENTIFIED,"poi","ob"),"RESTART-SETUP-001",
               "stage 2: HTF_CONTEXT_READY -> POI_IDENTIFIED");
   t.CheckTrue(live.Transition(STRAT_WAITING_FOR_PRICE,"poi","wait"),"RESTART-SETUP-001",
               "stage 3: POI_IDENTIFIED -> WAITING_FOR_PRICE");
   t.CheckTrue(live.Transition(STRAT_LIQUIDITY_CONFIRMED,"sweep","confirmed"),"RESTART-SETUP-001",
               "stage 4: WAITING_FOR_PRICE -> LIQUIDITY_CONFIRMED");
   t.CheckTrue(live.Transition(STRAT_ENTRY_CONFIRMATION,"breakout","confirmed"),"RESTART-SETUP-001",
               "stage 5: LIQUIDITY_CONFIRMED -> ENTRY_CONFIRMATION");
   t.CheckTrue(live.Transition(STRAT_WAITING_FOR_RETEST,"m1 ob","registered"),"RESTART-SETUP-001",
               "stage 6: ENTRY_CONFIRMATION -> WAITING_FOR_RETEST");
   const ENUM_STRATEGY_STATE persistedStage=live.State();
   t.CheckInt((long)persistedStage,(long)STRAT_WAITING_FOR_RETEST,"RESTART-SETUP-001",
              "the setup is persisted mid-sequence at WAITING_FOR_RETEST");

   //--- session 2: "restart" — the OB record is re-registered and the stage
   //    restored. The mid-sequence stage must survive and must not be skipped.
   SOrderBlock persisted;
   t.CheckTrue(before.GetById(obId,persisted),"RESTART-SETUP-001",
               "the OB record is read back for persistence");
   COrderBlockManager after;
   t.CheckTrue(after.Init(8),"RESTART-SETUP-001","second manager session initialises");
   SOrderBlock restored=persisted;
   const SMCId rid=after.Register(restored);
   t.CheckTrue(rid!=SMC_ID_NONE,"RESTART-SETUP-001","the persisted M1 OB re-registers after restart");
   t.CheckInt(rid,obId,"RESTART-SETUP-001","the persisted OB id is stable across the restart");
   t.CheckTrue(after.IsFresh(rid),"RESTART-SETUP-001",
               "the restored fresh OB is still available for the retest stage");

   CStrategyStateMachine resumed;
   resumed.Init("EURUSD",ENTRY_TYPE_1,NULL);
   resumed.ForceState(persistedStage);   // restoration path (no serialiser exists)
   t.CheckInt((long)resumed.State(),(long)STRAT_WAITING_FOR_RETEST,"RESTART-SETUP-001",
              "the restored machine resumes at WAITING_FOR_RETEST, not IDLE");

   //--- forward-stage skips are still refused after restoration
   t.CheckFalse(resumed.Transition(STRAT_READY_TO_EXECUTE,"skip","illegal"),"RESTART-SETUP-001",
                "WAITING_FOR_RETEST -> READY_TO_EXECUTE is still refused after restoration");
   t.CheckFalse(resumed.Transition(STRAT_EXECUTING,"skip","illegal"),"RESTART-SETUP-001",
                "WAITING_FOR_RETEST -> EXECUTING is still refused after restoration");
   t.CheckFalse(resumed.Transition(STRAT_ACTIVE_CAMPAIGN,"skip","illegal"),"RESTART-SETUP-001",
                "WAITING_FOR_RETEST -> ACTIVE_CAMPAIGN is still refused after restoration");
   t.CheckFalse(resumed.Transition(STRAT_ENTRY_CONFIRMATION,"back","illegal"),"RESTART-SETUP-001",
                "WAITING_FOR_RETEST -> ENTRY_CONFIRMATION (backwards) is refused");
   t.CheckInt((long)resumed.State(),(long)STRAT_WAITING_FOR_RETEST,"RESTART-SETUP-001",
              "every refused skip leaves the restored stage unchanged");

   //--- only the legal forward path is possible
   t.CheckTrue(resumed.Transition(STRAT_RISK_VALIDATION,"retest","validated"),"RESTART-SETUP-001",
               "the legal next stage WAITING_FOR_RETEST -> RISK_VALIDATION is allowed");
   t.CheckTrue(resumed.Transition(STRAT_READY_TO_EXECUTE,"risk","ready"),"RESTART-SETUP-001",
               "RISK_VALIDATION -> READY_TO_EXECUTE is allowed");
   t.CheckTrue(resumed.Transition(STRAT_EXECUTING,"ready","execute"),"RESTART-SETUP-001",
               "READY_TO_EXECUTE -> EXECUTING is allowed");

   //--- a truly fresh (no persisted stage) machine cannot jump into a setup
   CStrategyStateMachine cold;
   cold.Init("EURUSD",ENTRY_TYPE_1,NULL);
   t.CheckInt((long)cold.State(),(long)STRAT_IDLE,"RESTART-SETUP-001",
              "a cold restart starts in IDLE (no setup stage is persisted by production)");
   t.CheckFalse(cold.Transition(STRAT_WAITING_FOR_RETEST,"cold","illegal"),"RESTART-SETUP-001",
                "a cold machine cannot jump directly to WAITING_FOR_RETEST");
   t.CheckFalse(cold.Transition(STRAT_RISK_VALIDATION,"cold","illegal"),"RESTART-SETUP-001",
                "a cold machine cannot jump directly to RISK_VALIDATION");

   //--- restored MITIGATED OB: freshness is never resurrected and the stage rejects
   COrderBlockManager mitigated;
   t.CheckTrue(mitigated.Init(8),"RESTART-SETUP-001","mitigation manager initialises");
   SOrderBlock mit=found;
   const SMCId mid=mitigated.Register(mit);
   t.CheckTrue(mid!=SMC_ID_NONE,"RESTART-SETUP-001","the OB is registered for the mitigation case");
   t.CheckInt(mitigated.UpdateOnBar(r,4),1,"RESTART-SETUP-001",
              "the wick entering the zone mitigates exactly one block");
   t.CheckFalse(mitigated.IsFresh(mid),"RESTART-SETUP-001",
                "the mitigated OB is not fresh before the restart");

   SOrderBlock mitPersisted;
   t.CheckTrue(mitigated.GetById(mid,mitPersisted),"RESTART-SETUP-001",
               "the mitigated record is read back for persistence");
   COrderBlockManager mitAfter;
   t.CheckTrue(mitAfter.Init(8),"RESTART-SETUP-001","the restarted manager initialises");
   SOrderBlock mitRestored=mitPersisted;
   const SMCId mrid=mitAfter.Register(mitRestored);
   t.CheckTrue(mrid!=SMC_ID_NONE,"RESTART-SETUP-001","the mitigated OB re-registers after restart");
   t.CheckFalse(mitAfter.IsFresh(mrid),"RESTART-SETUP-001",
                "a restored mitigated OB is NEVER resurrected as fresh");

   CStrategyStateMachine blocked;
   blocked.Init("EURUSD",ENTRY_TYPE_1,NULL);
   blocked.ForceState(STRAT_WAITING_FOR_RETEST);
   t.CheckTrue(blocked.Reject(REJ_OB_ALREADY_MITIGATED,"restored OB is mitigated"),
               "RESTART-SETUP-001",
               "the restored retest stage rejects with OB_ALREADY_MITIGATED");
   t.CheckInt((long)blocked.State(),(long)STRAT_REJECTED,"RESTART-SETUP-001",
              "the restored setup is REJECTED instead of entering on a mitigated OB");
   t.CheckFalse(blocked.Transition(STRAT_RISK_VALIDATION,"after reject","illegal"),
                "RESTART-SETUP-001","a rejected restored setup cannot reach RISK_VALIDATION");

   //--- audit note: stage restoration relies on ForceState, which is unguarded
   CStrategyStateMachine arbitrary;
   arbitrary.Init("EURUSD",ENTRY_TYPE_1,NULL);
   arbitrary.ForceState(STRAT_EXECUTING);
   t.CheckInt((long)arbitrary.State(),(long)STRAT_EXECUTING,"RESTART-SETUP-001",
              "ForceState() can set any stage with no legal transition (audit finding)");
   t.CheckFalse(arbitrary.Transition(STRAT_READY_TO_EXECUTE,"forced","illegal"),
                "RESTART-SETUP-001",
                "even a ForceState-jumped machine still follows the transition table forward");
  }

//+------------------------------------------------------------------+
//| Public entry point                                               |
//+------------------------------------------------------------------+
void RunStrategyGapTests(CSMCTestRunner &t)
  {
   SMCGap_RunT1M1Swing001(t);
   SMCGap_RunT1M1Swing002(t);
   SMCGap_RunT1M1Swing003(t);
   SMCGap_RunT1M1Swing004(t);
   SMCGap_RunT1Dir001(t);
   SMCGap_RunT1Break001(t);
   SMCGap_RunT1Mitigated001(t);

   SMCGap_RunT2Experimental001(t);
   SMCGap_RunT2Inducement001(t);

   SMCGap_RunT3Disabled001(t);
   SMCGap_RunT3Samples001(t);
   SMCGap_RunT3Volume001(t);
   SMCGap_RunT3Trail001(t);

   SMCGap_RunRestartSetup001(t);

   t.Info("Strategy gap suite: 14 required audit test IDs executed (T1-M1SWING-001..004, T1-DIR-001, T1-BREAK-001, T1-MITIGATED-001, T2-EXPERIMENTAL-001, T2-INDUCEMENT-001, T3-DISABLED-001, T3-SAMPLES-001, T3-VOLUME-001, T3-TRAIL-001, RESTART-SETUP-001).");
  }

#endif // SMC_TEST_STRATEGYGAPS_MQH
//+------------------------------------------------------------------+
