//+------------------------------------------------------------------+
//|                                                  FVGDetector.mqh |
//|  SMC Multi-Symbol EA — Fair Value Gap (imbalance) detection       |
//|                                                                  |
//|  Spec: a fair value gap is a THREE-CANDLE imbalance. The gap is   |
//|  the empty price space left between candle[i-2] and candle[i]:   |
//|                                                                  |
//|    bullish : candle[i-2].high < candle[i].low                    |
//|              zone = [ candle[i-2].high .. candle[i].low ]        |
//|    bearish : candle[i-2].low  > candle[i].high                   |
//|              zone = [ candle[i].high   .. candle[i-2].low ]      |
//|                                                                  |
//|  Data convention (project-wide, look-ahead prevention):           |
//|    rates[] is CHRONOLOGICAL — index 0 = oldest, index total-1 =   |
//|    newest. EVERY bar is already CLOSED. Nothing past total-1 is   |
//|    ever read.                                                    |
//|                                                                  |
//|  Every function in this file is PURE: same input => same output,  |
//|  no state, no I/O, no time()/symbol() dependency, so unit tests    |
//|  can drive it with synthetic bars.                               |
//+------------------------------------------------------------------+
#ifndef SMC_FVG_DETECTOR_MQH
#define SMC_FVG_DETECTOR_MQH

#include <SMC/Core/Types.mqh>

class CFVGDetector
  {
private:
   //--- array geometry guard: never index past total-1 or the real array
   static bool ArrayOk(const MqlRates &rates[], const int total)
     {
      if(total<=0) return(false);
      if(ArraySize(rates)<total) return(false);
      return(true);
     }

   static bool IndexOk(const MqlRates &rates[], const int total, const int idx)
     {
      if(!ArrayOk(rates,total)) return(false);
      if(idx<0 || idx>=total) return(false);
      return(true);
     }

   //--- strict zone sanity: a gap must have positive height
   static bool ZoneOk(const SFVG &fvg)
     {
      return(fvg.upper>fvg.lower);
     }

public:
   //+---------------------------------------------------------------+
   //| Detect the FVG COMPLETED by the bar at `idx` (requires idx>=2).|
   //|                                                               |
   //| The returned `time` is the OPEN time of the completing candle   |
   //| (idx): the gap is only knowable once that candle has closed,    |
   //| which keeps every consumer free of look-ahead bias.            |
   //|                                                               |
   //| `id` is derived deterministically from that open time           |
   //| (see ENGINEERING PARAMETER note below) so re-running detection  |
   //| over the same history yields identical ids.                    |
   //+---------------------------------------------------------------+
   static bool DetectAt(const MqlRates &rates[], const int total, const int idx, SFVG &out)
     {
      //--- caller misuse / short history: report "no FVG", never crash
      if(!IndexOk(rates,total,idx)) return(false);
      if(idx<2) return(false);

      const double highPrev2 = rates[idx-2].high;   // high of candle i-2
      const double lowPrev2  = rates[idx-2].low;    // low  of candle i-2
      const double highCur   = rates[idx].high;     // high of candle i
      const double lowCur    = rates[idx].low;      // low  of candle i

      bool  bullish = false;
      double lower   = 0.0;
      double upper   = 0.0;

      if(highPrev2<lowCur)              // bullish imbalance (gap up)
        {
         bullish = true;
         lower   = highPrev2;
         upper   = lowCur;
        }
      else if(lowPrev2>highCur)         // bearish imbalance (gap down)
        {
         bullish = false;
         lower   = highCur;
         upper   = lowPrev2;
        }
      else
         return(false);                 // candles overlap => no gap

      //--- equality is NOT a gap (SMC_PRICE_EPSILON == 0.0 convention):
      //    the strict comparisons above already guarantee upper > lower,
      //    but guard anyway so a malformed series can never emit a
      //    zero-height zone.
      if(upper<=lower) return(false);

      out.id       = (SMCId)rates[idx].time;   // deterministic, see header note
      out.bullish  = bullish;
      out.time     = rates[idx].time;
      out.barIndex = idx;
      out.upper    = upper;
      out.lower    = lower;
      out.filled   = false;
      out.filledTime = 0;
      out.sourceObId = SMC_ID_NONE;
      return(true);
     }

   //+---------------------------------------------------------------+
   //| Detect every FVG in [0, total-1].                              |
   //| Returns the number of gaps emitted (never more than maxOut).    |
   //|                                                               |
   //| `out` is (re)sized to maxOut when it is a dynamic array; a      |
   //| static array is never written past its own size.                |
   //+---------------------------------------------------------------+
   static int DetectAll(const MqlRates &rates[], const int total, SFVG &out[], const int maxOut)
     {
      if(!ArrayOk(rates,total)) return(0);
      if(total<3) return(0);
      if(maxOut<=0) return(0);

      int cap   = maxOut;
      int cur   = ArraySize(out);
      int grown = ArrayResize(out, cap);
      if(grown<0)                 // static array: cannot resize => clamp
         cap = (cur<cap ? cur : cap);
      if(cap<=0) return(0);

      int n = 0;
      for(int i=2; i<total && n<cap; i++)
        {
         SFVG f;
         if(DetectAt(rates,total,i,f))
           {
            out[n] = f;
            n++;
           }
        }
      return(n);
     }

   //+---------------------------------------------------------------+
   //| Is the gap filled?                                             |
   //|                                                               |
   //| "Fully back through the zone" = a LATER closed candle reaches   |
   //| the far edge of the imbalance:                                 |
   //|   bullish gap: candle.low  <= fvg.lower  (bottom edge traded)  |
   //|   bearish gap: candle.high >= fvg.upper  (top edge traded)     |
   //|                                                               |
   //| Only candles strictly after the gap's completing candle are     |
   //| inspected; equality at the far edge counts as filled            |
   //| (a fill is a touch, unlike a liquidity sweep).                  |
   //|                                                               |
   //| filledTime = open time of the FIRST candle that fills the gap.  |
   //+---------------------------------------------------------------+
   static bool IsFilled(const MqlRates &rates[], const int total, const SFVG &fvg,
                        datetime &filledTime)
     {
      filledTime = 0;
      if(!ArrayOk(rates,total)) return(false);
      if(!ZoneOk(fvg)) return(false);
      if(fvg.barIndex>=total) return(false);

      //--- tolerate fixtures built without a meaningful barIndex
      int start = fvg.barIndex+1;
      if(fvg.barIndex<0) start = 0;
      if(start>=total) return(false);

      for(int i=start; i<total; i++)
        {
         if(fvg.bullish)
           {
            if(rates[i].low<=fvg.lower)
              {
               filledTime = rates[i].time;
               return(true);
              }
           }
         else
           {
            if(rates[i].high>=fvg.upper)
              {
               filledTime = rates[i].time;
               return(true);
              }
           }
        }
      return(false);
     }

   //+---------------------------------------------------------------+
   //| Existence query used by strategies:                            |
   //| "is there a valid (unfilled, recent) FVG in `direction` that    |
   //|  overlaps the retest band [priceLow, priceHigh]?"               |
   //|                                                               |
   //| A gap is rejected when: filled, zero/invalid zone, older than   |
   //| `notOlderThan` (inclusive boundary: time == notOlderThan is     |
   //| recent enough), wrong direction, or no overlap (overlap is      |
   //| inclusive: touching the edge of the retest band counts).        |
   //|                                                               |
   //| When several gaps qualify the NEWEST one is returned, because   |
   //| the freshest imbalance is the one a POI/retest should use.      |
   //|                                                               |
   //| NOTE: fill status is taken from the SFVG.filled flag, which is  |
   //| maintained by the caller (see IsFilled / DetectAll). This       |
   //| function cannot re-derive it without the price series.          |
   //+---------------------------------------------------------------+
   static bool HasValidFvg(const SFVG &fvgs[], const int count, const ENUM_TRADE_SIDE direction,
                           const double priceLow, const double priceHigh,
                           const datetime notOlderThan, SMCId &fvgId)
     {
      fvgId = SMC_ID_NONE;
      if(count<=0) return(false);
      if(direction!=SIDE_BUY && direction!=SIDE_SELL) return(false);

      int avail = ArraySize(fvgs);
      int n     = (count<avail ? count : avail);
      if(n<=0) return(false);

      double lo = (priceLow<priceHigh ? priceLow : priceHigh);
      double hi = (priceLow<priceHigh ? priceHigh : priceLow);

      //--- spec: buy setups need a bullish gap, sell setups a bearish one
      const bool wantBullish = (direction==SIDE_BUY);

      bool       found   = false;
      datetime   bestTime= 0;
      SMCId      bestId  = SMC_ID_NONE;

      for(int i=0; i<n; i++)
        {
         const SFVG g = fvgs[i];
         if(g.filled) continue;                 // already rebalanced
         if(!ZoneOk(g)) continue;               // malformed zone
         if(g.time<notOlderThan) continue;      // stale
         if(g.bullish!=wantBullish) continue;   // wrong direction
         if(g.upper<lo || g.lower>hi) continue; // no overlap with the band
         if(!found || g.time>=bestTime)
           {
            found    = true;
            bestTime = g.time;
            bestId   = g.id;
           }
        }

      fvgId = bestId;
      return(found);
     }
  };

//--- ENGINEERING PARAMETER (unresolved by spec) ----------------------
//  The specification does not define an FVG identity/registry module.
//  SFVG.id is therefore derived from the completing candle's open time
//  ((SMCId)rates[idx].time). This is deterministic and reproducible,
//  so a re-scan of the same history returns the same ids, and it does
//  not collide with manager-allocated OB/POI ids (small monotonic
//  integers). A future FVG registry may re-key these ids.
//--------------------------------------------------------------------
#endif // SMC_FVG_DETECTOR_MQH
//+------------------------------------------------------------------+
