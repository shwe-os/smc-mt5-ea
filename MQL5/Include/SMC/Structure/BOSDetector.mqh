//+------------------------------------------------------------------+
//|                                                 BOSDetector.mqh  |
//|  SMC Multi-Symbol EA — Break Of Structure detection (spec 1.1).   |
//|                                                                  |
//|  DATA CONVENTION: rates[] is CHRONOLOGICAL (0 = oldest) and every |
//|  bar passed in is CLOSED. Only the bar at `idx` is inspected.     |
//|                                                                  |
//|  MECHANICS (immutable, spec 1.1):                                |
//|    A BOS is a candle that CLOSES beyond the relevant structure    |
//|    level in the ESTABLISHED direction. A wick that pokes through  |
//|    the level but closes back inside is NOT a BOS.                 |
//|    Equality does not count: the close must be strictly beyond     |
//|    the level (SMC_PRICE_EPSILON == 0.0 by project rule).          |
//|                                                                  |
//|  "Relevant structure level" (see ENGINEERING PARAMETER below):   |
//|    BOS bullish  -> an unbroken swing HIGH whose price is below    |
//|                     the confirming close; the NEAREST such level  |
//|                     (highest price below the close) is reported.  |
//|    BOS bearish  -> an unbroken swing LOW whose price is above the |
//|                     confirming close; the NEAREST such level      |
//|                     (lowest price above the close) is reported.   |
//|                                                                  |
//|  ENGINEERING PARAMETER (unresolved by spec):                     |
//|    The specification does not state how to pick the broken level  |
//|    when one close satisfies several swing levels at once. This    |
//|    module reports the level NEAREST to the close (maximum price    |
//|    for an up-break, minimum price for a down-break) because that  |
//|    is the level the market actually had to clear last. Callers     |
//|    that track a level set are expected to mark every level the     |
//|    close went through as broken, not only the reported one.        |
//|    A level is only eligible once it is fully confirmed and at      |
//|    least one closed candle has passed: level.barIndex +            |
//|    PIVOT_RIGHT_BARS < idx. Levels flagged broken==true are ignored |
//|    (the caller owns the level set; CSwingDetector /                |
//|    CStructureEngine produce zero-initialised, unbroken levels).    |
//|    SStructureBreak.confirmTime cannot be derived from MqlRates    |
//|    alone (open times only); it is set to the same value as        |
//|    .time (the open time of the closed confirming candle).         |
//+------------------------------------------------------------------+
#ifndef SMC_BOS_DETECTOR_MQH
#define SMC_BOS_DETECTOR_MQH

#include <SMC/Core/Types.mqh>

//+------------------------------------------------------------------+
//| Shared primitive: is `close` strictly beyond `level` in direction?|
//+------------------------------------------------------------------+
bool SMCIsCloseBeyond(const double close, const double level,
                      const ENUM_MARKET_STRUCTURE direction)
  {
   if(direction==STRUCT_BULLISH) return (close>level+SMC_PRICE_EPSILON);
   if(direction==STRUCT_BEARISH) return (close<level-SMC_PRICE_EPSILON);
   return false;
  }

//+------------------------------------------------------------------+
//| Shared primitive: nearest unbroken structure level that the bar   |
//| at `idx` CLOSED beyond, in `breakDirection`.                      |
//| Returns the index into levels[] (0..levelCount-1) or -1.          |
//| The matched level is copied to outLevel.                          |
//+------------------------------------------------------------------+
int SMCScanBrokenLevel(const MqlRates &rates[], const int idx,
                       const SStructureLevel &levels[], const int levelCount,
                       const ENUM_MARKET_STRUCTURE breakDirection,
                       SStructureLevel &outLevel)
  {
   if(idx<0 || idx>=ArraySize(rates)) return -1;
   if(levelCount<=0) return -1;

   const int size=ArraySize(levels);
   if(levelCount>size) return -1;

   const double close=rates[idx].close;
   int    best=-1;

   for(int i=0; i<levelCount; i++)
     {
      if(levels[i].broken)                        continue;
      if(levels[i].barIndex>=idx)                 continue;  // level must pre-date the break
      if(levels[i].barIndex+PIVOT_RIGHT_BARS>=idx) continue; // must be confirmed before idx

      if(breakDirection==STRUCT_BULLISH)
        {
         if(levels[i].pivotType!=PIVOT_HIGH)      continue;
         if(!SMCIsCloseBeyond(close,levels[i].price,STRUCT_BULLISH)) continue;
         if(best<0 || levels[i].price>levels[best].price) best=i;
        }
      else if(breakDirection==STRUCT_BEARISH)
        {
         if(levels[i].pivotType!=PIVOT_LOW)       continue;
         if(!SMCIsCloseBeyond(close,levels[i].price,STRUCT_BEARISH)) continue;
         if(best<0 || levels[i].price<levels[best].price) best=i;
        }
      else
         return -1;
     }

   if(best<0) return -1;
   outLevel=levels[best];
   return best;
  }

class CBOSDetector
  {
public:
   //--- Is this bar a bullish/bearish BOS close relative to `level`?
   //--- direction = the ESTABLISHED structure direction (BULLISH means an
   //--- up-break of a swing high; BEARISH means a down-break of a swing low).
   static bool IsBosClose(const MqlRates &rates[], const int idx, const double level,
                          const ENUM_MARKET_STRUCTURE direction)
     {
      if(idx<0 || idx>=ArraySize(rates)) return false;
      return SMCIsCloseBeyond(rates[idx].close,level,direction);
     }

   //--- Detect a BOS on a single bar against the supplied structure levels.
   //--- out is always fully reset first (id = SMC_ID_NONE, filled by caller).
   //--- Returns true only when the bar CLOSED beyond a level (viaClose=true).
   static bool DetectOnBar(const MqlRates &rates[], const int idx,
                           const SStructureLevel &levels[], const int levelCount,
                           const ENUM_MARKET_STRUCTURE direction,
                           const ENUM_STRUCTURE_SCOPE scope, SStructureBreak &out)
     {
      out.id           = SMC_ID_NONE;
      out.type         = BREAK_NONE;
      out.scope        = scope;
      out.newDirection = STRUCT_UNKNOWN;
      out.levelPrice   = 0.0;
      out.breakClose   = 0.0;
      out.time         = 0;
      out.confirmTime  = 0;
      out.barIndex     = idx;
      out.levelId      = SMC_ID_NONE;
      out.viaClose     = false;

      if(idx<0 || idx>=ArraySize(rates)) return false;
      if(direction!=STRUCT_BULLISH && direction!=STRUCT_BEARISH) return false;
      if(levelCount<=0) return false;

      SStructureLevel lvl;
      const int li=SMCScanBrokenLevel(rates,idx,levels,levelCount,direction,lvl);
      if(li<0) return false;

      out.type         = BREAK_BOS;
      out.scope        = scope;
      out.newDirection = direction;          // a BOS continues the direction
      out.levelPrice   = lvl.price;
      out.breakClose   = rates[idx].close;
      out.time         = rates[idx].time;
      out.confirmTime  = rates[idx].time;    // open time of the closed candle
      out.barIndex     = idx;
      out.levelId      = lvl.id;
      out.viaClose     = true;               // always close-confirmed
      return true;
     }
  };

#endif // SMC_BOS_DETECTOR_MQH
//+------------------------------------------------------------------+
