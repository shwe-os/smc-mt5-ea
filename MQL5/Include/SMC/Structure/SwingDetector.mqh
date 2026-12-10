//+------------------------------------------------------------------+
//|                                              SwingDetector.mqh   |
//|  SMC Multi-Symbol EA — strict 2/2 swing pivot detection (spec 1.2)|
//|                                                                  |
//|  DATA CONVENTION (project-wide, MUST be honoured by every caller):|
//|    rates[] is CHRONOLOGICAL: index 0 = oldest, total-1 = newest.  |
//|    Every bar passed in is already CLOSED. Nothing here ever       |
//|    indexes past total-1, which is what prevents look-ahead bias.  |
//|                                                                  |
//|  MECHANICS (immutable, spec 1.2):                                |
//|    * PIVOT_LEFT_BARS candles on the left must be strictly LOWER   |
//|      (pivot high) / strictly HIGHER (pivot low).                  |
//|    * PIVOT_RIGHT_BARS candles on the right must satisfy the same  |
//|      strict relation.                                            |
//|    * STRICT means EQUALITY on either side disqualifies the pivot. |
//|    * A pivot is CONFIRMED only once both right-side candles have  |
//|      CLOSED, i.e. idx + PIVOT_RIGHT_BARS <= total-1.              |
//|                                                                  |
//|  ENGINEERING PARAMETER (unresolved by spec):                      |
//|    MqlRates exposes only the bar OPEN time, so there is no direct |
//|    source for SPivot.confirmedTime ("close time of the last right |
//|    candle"). The bar period is therefore inferred as the smallest |
//|    POSITIVE time delta found in the array (weekend / holiday gaps |
//|    are larger than the nominal period, so the minimum is the      |
//|    period). If the array has no positive delta the value degrades |
//|    to the open time of the confirming candle instead of inventing |
//|    information.                                                   |
//|    Unconfirmed pivots (charting only) carry confirmed=false and   |
//|    confirmedTime=0: there is no confirming candle yet.            |
//|    A wide OUTSIDE bar can be a strict pivot high AND a strict     |
//|    pivot low at the same index; both are emitted, because the two |
//|    definitions in 1.2 are independent of each other.              |
//+------------------------------------------------------------------+
#ifndef SMC_SWING_DETECTOR_MQH
#define SMC_SWING_DETECTOR_MQH

#include <SMC/Core/Types.mqh>

//--- ENGINEERING NOTE: MQL5 only accepts literal constants in default
//--- arguments, so the immutable spec constants PIVOT_LEFT_BARS /
//--- PIVOT_RIGHT_BARS (=2 in Core/Constants.mqh) cannot be referenced in the
//--- default arguments below. These macros mirror them 1:1 and are checked by
//--- the unit tests (STR-001) against the real 2/2 behaviour.
#define SMC_PIVOT_LEFT_DEFAULT   2
#define SMC_PIVOT_RIGHT_DEFAULT  2

class CSwingDetector
  {
private:
   //--- core strictness test; rightAvail may be < right for unconfirmed scans
   static bool CheckHigh(const MqlRates &rates[], const int total, const int idx,
                         const int left, const int rightAvail)
     {
      if(idx<0 || idx>=total)      return false;
      if(left<1 || rightAvail<0)   return false;
      if(idx-left<0)               return false;
      if(idx+rightAvail>total-1)   return false;
      const double h=rates[idx].high;
      for(int k=1; k<=left; k++)
         if(rates[idx-k].high>=h) return false;   // equality is not a pivot
      for(int k=1; k<=rightAvail; k++)
         if(rates[idx+k].high>=h) return false;   // equality is not a pivot
      return true;
     }

   static bool CheckLow(const MqlRates &rates[], const int total, const int idx,
                        const int left, const int rightAvail)
     {
      if(idx<0 || idx>=total)      return false;
      if(left<1 || rightAvail<0)   return false;
      if(idx-left<0)               return false;
      if(idx+rightAvail>total-1)   return false;
      const double l=rates[idx].low;
      for(int k=1; k<=left; k++)
         if(rates[idx-k].low<=l) return false;    // equality is not a pivot
      for(int k=1; k<=rightAvail; k++)
         if(rates[idx+k].low<=l) return false;    // equality is not a pivot
      return true;
     }

   //--- bar period inferred from the array (see ENGINEERING PARAMETER above)
   static int InferPeriodSeconds(const MqlRates &rates[], const int total)
     {
      int best=0;
      for(int i=1; i<total; i++)
        {
         const long d=(long)(rates[i].time-rates[i-1].time);
         if(d>0 && (best==0 || d<(long)best))
            best=(int)d;
        }
      return best;
     }

public:
   //--- STRICT pivot high. idx must have `left` bars before and `right` bars
   //--- after inside [0,total-1], otherwise false. Equality => false.
   static bool IsPivotHigh(const MqlRates &rates[], const int total, const int idx,
                           const int left=SMC_PIVOT_LEFT_DEFAULT, const int right=SMC_PIVOT_RIGHT_DEFAULT)
     {
      return CheckHigh(rates,total,idx,left,right);
     }

   //--- STRICT pivot low. Same bounds / equality rules.
   static bool IsPivotLow(const MqlRates &rates[], const int total, const int idx,
                          const int left=SMC_PIVOT_LEFT_DEFAULT, const int right=SMC_PIVOT_RIGHT_DEFAULT)
     {
      return CheckLow(rates,total,idx,left,right);
     }

   //--- Scan the whole array chronologically.
   //---   includeUnconfirmed=false (default) -> confirmed pivots only.
   //---   includeUnconfirmed=true -> also emits charting-only candidates that
   //---   already have at least one closed right candle and whose available
   //---   right candles are all strictly lower/higher (confirmed=false).
   //--- Returns the number of pivots written to out[] (never more than maxOut).
   static int Detect(const MqlRates &rates[], const int total, SPivot &out[], const int maxOut,
                     const bool includeUnconfirmed=false,
                     const int left=SMC_PIVOT_LEFT_DEFAULT, const int right=SMC_PIVOT_RIGHT_DEFAULT)
     {
      ArrayResize(out,0);
      if(total<=0 || maxOut<=0) return 0;
      if(left<1 || right<1)     return 0;
      if(total<left+1)          return 0;          // not even a left side exists

      const int period=InferPeriodSeconds(rates,total);

      //--- PHASE 3 PERFORMANCE (output-identical; no rule change):
      //    grow the result array with a RESERVE so it is reallocated O(log n)
      //    times instead of once per discovered pivot. The previous code copied
      //    the whole array on every pivot (O(pivots^2) struct copies), which
      //    dominated the replay once the D1 fix keeps a strategy scanning every
      //    M1 bar. Output content and order are unchanged.
      ArrayResize(out,0,256);
      int n=0;

      for(int i=0; i<total && n<maxOut; i++)
        {
         if(i-left<0) continue;

         const int availRight=total-1-i;
         const bool confirmed=(availRight>=right);
         if(!confirmed && !includeUnconfirmed) continue;
         if(!confirmed && availRight<1)        continue;   // charting needs 1 closed right bar

         const int checkRight=(confirmed ? right : availRight);

         //--- pivot high ------------------------------------------------
         if(CheckHigh(rates,total,i,left,checkRight))
           {
            if(n>=maxOut) break;
            ArrayResize(out,n+1,256);
            out[n].barIndex      = i;
            out[n].time          = rates[i].time;
            out[n].price         = rates[i].high;
            out[n].type          = PIVOT_HIGH;
            out[n].confirmed     = confirmed;
            out[n].confirmedTime = confirmed
                                   ? (datetime)((long)rates[i+right].time+(long)period)
                                   : (datetime)0;
            n++;
           }

         //--- pivot low -------------------------------------------------
         if(n<maxOut && CheckLow(rates,total,i,left,checkRight))
           {
            ArrayResize(out,n+1,256);
            out[n].barIndex      = i;
            out[n].time          = rates[i].time;
            out[n].price         = rates[i].low;
            out[n].type          = PIVOT_LOW;
            out[n].confirmed     = confirmed;
            out[n].confirmedTime = confirmed
                                   ? (datetime)((long)rates[i+right].time+(long)period)
                                   : (datetime)0;
            n++;
           }
        }

      ArrayResize(out,n);
      return n;
     }

   //--- array position (0..count-1) of the newest CONFIRMED pivot of `type`,
   //--- or -1 when none exists.
   static int LastConfirmed(const SPivot &pivots[], const int count, const ENUM_PIVOT_TYPE type)
     {
      const int size=ArraySize(pivots);
      if(size<=0 || count<=0) return -1;
      const int lim=(count<size ? count : size);
      for(int i=lim-1; i>=0; i--)
         if(pivots[i].type==type && pivots[i].confirmed)
            return i;
      return -1;
     }

   //--- array position of the newest CONFIRMED pivot of `type` whose barIndex
   //--- is STRICTLY BEFORE beforeBarIndex, or -1 when none exists.
   //--- (Callers pass the current bar index; a pivot on the same bar can never
   //---  be used to confirm that bar, e.g. a BOS on the pivot bar itself.)
   static int PreviousConfirmed(const SPivot &pivots[], const int count, const ENUM_PIVOT_TYPE type,
                                const int beforeBarIndex)
     {
      const int size=ArraySize(pivots);
      if(size<=0 || count<=0) return -1;
      const int lim=(count<size ? count : size);
      for(int i=lim-1; i>=0; i--)
         if(pivots[i].type==type && pivots[i].confirmed && pivots[i].barIndex<beforeBarIndex)
            return i;
      return -1;
     }
  };

#endif // SMC_SWING_DETECTOR_MQH
//+------------------------------------------------------------------+
