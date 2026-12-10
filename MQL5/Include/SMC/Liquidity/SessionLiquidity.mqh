//+------------------------------------------------------------------+
//|                                              SessionLiquidity.mqh|
//|  SMC Multi-Symbol EA — previous-session high/low (spec 1.3, 1.7). |
//|                                                                  |
//|  Pure helper: derives the high/low of a COMPLETED session from a   |
//|  chronological array of CLOSED bars whose [fromIndex..toIndex]     |
//|  range has already been selected by the caller.                    |
//|                                                                  |
//|  Why the caller selects the range: the specification defines the   |
//|  sessions by local hours and the broker offset is a broker fact    |
//|  that belongs to the session module of the strategy layer, not to  |
//|  a pure detector. This header therefore never guesses the session  |
//|  window from bar timestamps; it only aggregates the bars it is     |
//|  given, deterministically.                                        |
//|                                                                  |
//|  DATA CONVENTION (project-wide):                                  |
//|    bars[] is CHRONOLOGICAL (index 0 = oldest, total-1 = newest)    |
//|    and every bar passed in is already CLOSED. `toIndex` is         |
//|    INCLUSIVE. Both bounds are clamped into [0,total-1]; an empty   |
//|    clamped range returns false and leaves the outputs zeroed.      |
//+------------------------------------------------------------------+
#ifndef SMC_SESSION_LIQUIDITY_MQH
#define SMC_SESSION_LIQUIDITY_MQH

#include <SMC/Core/Types.mqh>

class CSessionLiquidity
  {
public:
   static bool SessionExtremes(const MqlRates &bars[], const int total,
                               const int fromIndex, const int toIndex,
                               double &high, double &low)
     {
      high=0.0;
      low =0.0;

      if(total<=0 || total>ArraySize(bars)) return false;

      int from=fromIndex;
      int to  =toIndex;
      if(from<0)     from=0;
      if(to>total-1) to=total-1;
      if(from>to)    return false;

      double hi=bars[from].high;
      double lo=bars[from].low;
      bool   any=false;

      for(int i=from; i<=to; i++)
        {
         if(bars[i].high<bars[i].low) continue;   // malformed bar: skip
         if(bars[i].high<=0.0)        continue;   // no data
         if(!any)
           {
            hi=bars[i].high;
            lo=bars[i].low;
            any=true;
            continue;
           }
         if(bars[i].high>hi) hi=bars[i].high;
         if(bars[i].low <lo) lo=bars[i].low;
        }

      if(!any) return false;

      high=hi;
      low =lo;
      return true;
     }
  };

#endif // SMC_SESSION_LIQUIDITY_MQH
//+------------------------------------------------------------------+
