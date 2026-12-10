//+------------------------------------------------------------------+
//|                                        LiquiditySweepDetector.mqh|
//|  SMC Multi-Symbol EA — liquidity sweep detection (spec 1.3).      |
//|                                                                  |
//|  IMMUTABLE MECHANICS (spec 1.3 / Constants.mqh SWEEP_CONFIRMATION):|
//|    Bullish sweep: bar Low  < level  AND bar Close > level.        |
//|    Bearish sweep: bar High > level  AND bar Close < level.        |
//|    * STRICT inequalities: EQUALITY does not count as a sweep      |
//|      (SMC_PRICE_EPSILON == 0.0 by project rule), so merely        |
//|      TOUCHING the level is not a sweep.                           |
//|    * A wick through the level that closes back beyond it in the    |
//|      same direction (no close back on the correct side) is NOT     |
//|      a confirmed sweep.                                           |
//|                                                                  |
//|  DATA CONVENTION: rates[] is CHRONOLOGICAL (0 = oldest) and every  |
//|  bar passed in is CLOSED; only the bar at `idx` is inspected.      |
//|  No look-ahead is possible: nothing beyond idx is read.            |
//|                                                                  |
//|  rejectReason is machine-readable and is one of the macros below.  |
//|  It is always filled when the result is not confirmed, so a         |
//|  rejected signal can be explained without re-deriving the maths.    |
//+------------------------------------------------------------------+
#ifndef SMC_LIQUIDITY_SWEEP_DETECTOR_MQH
#define SMC_LIQUIDITY_SWEEP_DETECTOR_MQH

#include <SMC/Core/Types.mqh>

//--- machine-readable rejection reasons (contract for callers / logs) ---
#define SMC_SWEEP_REASON_NONE                  ""
#define SMC_SWEEP_REASON_BAR_OUT_OF_RANGE      "BAR_OUT_OF_RANGE"
#define SMC_SWEEP_REASON_NO_PENETRATION        "NO_PENETRATION"
#define SMC_SWEEP_REASON_EQUALITY_ONLY         "EQUALITY_ONLY"
#define SMC_SWEEP_REASON_WICK_ONLY_NO_CLOSE    "WICK_ONLY_NO_CLOSE_BACK"
#define SMC_SWEEP_REASON_INVALID_DIRECTION     "INVALID_DIRECTION"
#define SMC_SWEEP_REASON_EMPTY_RANGE           "EMPTY_RANGE"
#define SMC_SWEEP_REASON_NO_SWEEP_IN_RANGE     "NO_SWEEP_IN_RANGE"

class CLiquiditySweepDetector
  {
private:
   static void ResetResult(SSweepResult &out, const int idx, const double level)
     {
      out.confirmed     = false;
      out.isBullishSweep= false;
      out.isBearishSweep= false;
      out.levelPrice    = level;
      out.extremePrice  = 0.0;
      out.closePrice    = 0.0;
      out.time          = 0;
      out.barIndex      = idx;
      out.rejectReason  = SMC_SWEEP_REASON_NONE;
     }

public:
   //--- Bullish sweep: Low < level AND Close > level (both strict).
   static bool IsBullishSweep(const MqlRates &rates[], const int idx, const double level,
                              SSweepResult &out)
     {
      ResetResult(out,idx,level);

      if(idx<0 || idx>=ArraySize(rates))
        {
         out.rejectReason=SMC_SWEEP_REASON_BAR_OUT_OF_RANGE;
         return false;
        }

      const double low  =rates[idx].low;
      const double close=rates[idx].close;
      out.extremePrice  = low;
      out.closePrice    = close;
      out.time          = rates[idx].time;

      if(low>level)                       // never traded below the level
        {
         out.rejectReason=SMC_SWEEP_REASON_NO_PENETRATION;
         return false;
        }
      if(low==level)                      // touch only: equality does not count
        {
         out.rejectReason=SMC_SWEEP_REASON_EQUALITY_ONLY;
         return false;
        }
      if(close<=level)                    // pierced but did not close back above
        {
         out.rejectReason=SMC_SWEEP_REASON_WICK_ONLY_NO_CLOSE;
         return false;
        }

      out.confirmed     = true;
      out.isBullishSweep= true;
      out.isBearishSweep= false;
      out.rejectReason  = SMC_SWEEP_REASON_NONE;
      return true;
     }

   //--- Bearish sweep: High > level AND Close < level (both strict).
   static bool IsBearishSweep(const MqlRates &rates[], const int idx, const double level,
                              SSweepResult &out)
     {
      ResetResult(out,idx,level);

      if(idx<0 || idx>=ArraySize(rates))
        {
         out.rejectReason=SMC_SWEEP_REASON_BAR_OUT_OF_RANGE;
         return false;
        }

      const double high =rates[idx].high;
      const double close=rates[idx].close;
      out.extremePrice  = high;
      out.closePrice    = close;
      out.time          = rates[idx].time;

      if(high<level)                      // never traded above the level
        {
         out.rejectReason=SMC_SWEEP_REASON_NO_PENETRATION;
         return false;
        }
      if(high==level)                     // touch only: equality does not count
        {
         out.rejectReason=SMC_SWEEP_REASON_EQUALITY_ONLY;
         return false;
        }
      if(close>=level)                    // pierced but did not close back below
        {
         out.rejectReason=SMC_SWEEP_REASON_WICK_ONLY_NO_CLOSE;
         return false;
        }

      out.confirmed     = true;
      out.isBullishSweep= false;
      out.isBearishSweep= true;
      out.rejectReason  = SMC_SWEEP_REASON_NONE;
      return true;
     }

   //--- Scan bars [fromIndex..toIndex] (inclusive, clamped to [0,total-1]) for
   //--- the FIRST bar that sweeps `level` in `direction`.
   //---   direction SIDE_BUY  -> bullish sweep (liquidity below a low taken)
   //---   direction SIDE_SELL -> bearish sweep (liquidity above a high taken)
   //--- Returns the SSweepResult of the first confirmed sweep, or false with
   //--- out.rejectReason == NO_SWEEP_IN_RANGE / EMPTY_RANGE.
   static bool ScanForSweep(const MqlRates &rates[], const int total,
                            const int fromIndex, const int toIndex,
                            const double level, const ENUM_TRADE_SIDE direction,
                            SSweepResult &out)
     {
      ResetResult(out,-1,level);

      if(total<=0 || total>ArraySize(rates))
        {
         out.rejectReason=SMC_SWEEP_REASON_BAR_OUT_OF_RANGE;
         return false;
        }
      if(direction!=SIDE_BUY && direction!=SIDE_SELL)
        {
         out.rejectReason=SMC_SWEEP_REASON_INVALID_DIRECTION;
         return false;
        }

      int from=fromIndex;
      int to  =toIndex;
      if(from<0)    from=0;
      if(to>total-1) to=total-1;
      if(from>to)
        {
         out.rejectReason=SMC_SWEEP_REASON_EMPTY_RANGE;
         return false;
        }

      SSweepResult probe;
      for(int i=from; i<=to; i++)
        {
         const bool hit=(direction==SIDE_BUY
                         ? IsBullishSweep(rates,i,level,probe)
                         : IsBearishSweep(rates,i,level,probe));
         if(!hit) continue;
         out=probe;
         return true;
        }

      out.confirmed    = false;
      out.levelPrice   = level;
      out.barIndex     = -1;
      out.rejectReason = SMC_SWEEP_REASON_NO_SWEEP_IN_RANGE;
      return false;
     }
  };

#endif // SMC_LIQUIDITY_SWEEP_DETECTOR_MQH
//+------------------------------------------------------------------+
