//+------------------------------------------------------------------+
//|                                                DailyLiquidity.mqh|
//|  SMC Multi-Symbol EA — previous-day high/low (spec 1.3).          |
//|                                                                  |
//|  Pure helper: derives the previous COMPLETED day's extremes from   |
//|  a chronological array of CLOSED D1 bars. No state, no side        |
//|  effects, no look-ahead.                                          |
//|                                                                  |
//|  DATA CONVENTION (project-wide):                                  |
//|    d1[] is CHRONOLOGICAL (index 0 = oldest, total-1 = newest) and  |
//|    every bar passed in is already CLOSED. Nothing reads past       |
//|    total-1.                                                       |
//|                                                                  |
//|  DEFINITION OF "PREVIOUS DAY" (engineering decision, documented):  |
//|    Because the caller may only pass CLOSED bars, the still-forming |
//|    day bar is never present in the array. The previous completed   |
//|    day is therefore the NEWEST bar in the array (index total-1);   |
//|    called from an intraday chart that is exactly "yesterday".      |
//|    If a caller needs the day before that (e.g. for a two-day        |
//|    reference window), DayExtremesAt(d1,total,total-2,...) returns  |
//|    it explicitly. This keeps the decision in the caller's hands    |
//|    instead of guessing broker calendar offsets here.               |
//+------------------------------------------------------------------+
#ifndef SMC_DAILY_LIQUIDITY_MQH
#define SMC_DAILY_LIQUIDITY_MQH

#include <SMC/Core/Types.mqh>

class CDailyLiquidity
  {
public:
   //--- Extremes of one explicit day bar (0-based chronological index).
   static bool DayExtremesAt(const MqlRates &d1[], const int total, const int dayIndex,
                             double &high, double &low, datetime &dayTime)
     {
      high   = 0.0;
      low    = 0.0;
      dayTime= 0;

      if(total<=0 || total>ArraySize(d1)) return false;
      if(dayIndex<0 || dayIndex>=total)   return false;
      if(d1[dayIndex].high<d1[dayIndex].low) return false;   // malformed bar
      if(d1[dayIndex].high<=0.0)             return false;   // no data

      high   = d1[dayIndex].high;
      low    = d1[dayIndex].low;
      dayTime= d1[dayIndex].time;
      return true;
     }

   //--- Previous completed day's high/low. See the header note: this is the
   //--- newest CLOSED daily bar in the chronological array.
   static bool PreviousDayExtremes(const MqlRates &d1[], const int total,
                                   double &prevHigh, double &prevLow, datetime &dayTime)
     {
      prevHigh= 0.0;
      prevLow = 0.0;
      dayTime = 0;

      if(total<=0 || total>ArraySize(d1)) return false;
      return DayExtremesAt(d1,total,total-1,prevHigh,prevLow,dayTime);
     }
  };

#endif // SMC_DAILY_LIQUIDITY_MQH
//+------------------------------------------------------------------+
