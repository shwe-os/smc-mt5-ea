//+------------------------------------------------------------------+
//|                                               CHoCHDetector.mqh  |
//|  SMC Multi-Symbol EA — Change Of Character detection (spec 1.1).  |
//|                                                                  |
//|  DATA CONVENTION: rates[] is CHRONOLOGICAL (0 = oldest) and every |
//|  bar passed in is CLOSED. Only the bar at `idx` is inspected.     |
//|                                                                  |
//|  MECHANICS (immutable, spec 1.1):                                |
//|    CHoCH = a candle that CLOSES beyond the relevant OPPOSING      |
//|    structure level, i.e. a break AGAINST the currently            |
//|    established structure direction.                               |
//|      established BULLISH -> CHoCH is a bearish close below a      |
//|                             still-unbroken swing LOW.             |
//|      established BEARISH -> CHoCH is a bullish close above a      |
//|                             still-unbroken swing HIGH.            |
//|    A wick through the level that closes back is NOT a CHoCH.      |
//|    Equality does not count (SMC_PRICE_EPSILON == 0.0).            |
//|    With no established direction (STRUCT_UNKNOWN) there is nothing|
//|    to change, so DetectOnBar returns false: that first break is a |
//|    BOS (see CStructureEngine), never a CHoCH.                     |
//|                                                                  |
//|  ENGINEERING PARAMETER (unresolved by spec):                     |
//|    Same nearest-level rule as BOSDetector.mqh: when one close      |
//|    clears several opposing swing levels, the level NEAREST to the  |
//|    close is reported and every level the close passed through is   |
//|    expected to be marked broken by the caller. A level is eligible |
//|    only once level.barIndex + PIVOT_RIGHT_BARS < idx.              |
//|    SStructureBreak.confirmTime is set equal to .time because       |
//|    MqlRates only exposes bar open times.                          |
//+------------------------------------------------------------------+
#ifndef SMC_CHOCH_DETECTOR_MQH
#define SMC_CHOCH_DETECTOR_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Structure/BOSDetector.mqh>

class CCHoCHDetector
  {
public:
   //--- Is this bar a CHoCH close relative to `level`, given the established
   //--- structure direction? The close must be strictly against that direction.
   static bool IsChochClose(const MqlRates &rates[], const int idx, const double level,
                            const ENUM_MARKET_STRUCTURE establishedDirection)
     {
      if(idx<0 || idx>=ArraySize(rates)) return false;
      if(establishedDirection==STRUCT_BULLISH)
         return SMCIsCloseBeyond(rates[idx].close,level,STRUCT_BEARISH);
      if(establishedDirection==STRUCT_BEARISH)
         return SMCIsCloseBeyond(rates[idx].close,level,STRUCT_BULLISH);
      return false;   // UNKNOWN / RANGING: no established character to change
     }

   //--- Detect a CHoCH on a single bar against the supplied structure levels.
   //--- out is always fully reset first (id = SMC_ID_NONE, filled by caller).
   //--- Returns true only when the bar CLOSED against the established
   //--- direction (viaClose=true).
   static bool DetectOnBar(const MqlRates &rates[], const int idx,
                           const SStructureLevel &levels[], const int levelCount,
                           const ENUM_MARKET_STRUCTURE establishedDirection,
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
      if(levelCount<=0) return false;

      ENUM_MARKET_STRUCTURE breakDir=STRUCT_UNKNOWN;
      if(establishedDirection==STRUCT_BULLISH)      breakDir=STRUCT_BEARISH;
      else if(establishedDirection==STRUCT_BEARISH) breakDir=STRUCT_BULLISH;
      else                                          return false;

      SStructureLevel lvl;
      const int li=SMCScanBrokenLevel(rates,idx,levels,levelCount,breakDir,lvl);
      if(li<0) return false;

      out.type         = BREAK_CHOCH;        // break AGAINST the established direction
      out.scope        = scope;
      out.newDirection = breakDir;           // direction flips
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

#endif // SMC_CHOCH_DETECTOR_MQH
//+------------------------------------------------------------------+
