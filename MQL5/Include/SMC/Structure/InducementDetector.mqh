//+------------------------------------------------------------------+
//|                                          InducementDetector.mqh  |
//|  SMC Multi-Symbol EA — inducement liquidity identification.       |
//|                                                                  |
//|  The specification defines inducement only as a LIQUIDITY KIND     |
//|  (LIQ_INDUCEMENT_HIGH / LIQ_INDUCEMENT_LOW in Types.mqh) and as a  |
//|  gate for Type-1 entries. It does NOT define the geometric         |
//|  construction, so this header implements the most conservative     |
//|  mechanical reading built strictly from the primitives the spec    |
//|  does define: confirmed strict 2/2 pivots (CSwingDetector) and     |
//|  unbroken structure levels (CStructureEngine).                     |
//|                                                                  |
//|  ENGINEERING PARAMETER (unresolved by spec):                      |
//|    INDUCEMENT HIGH = a confirmed, still-unbroken swing HIGH that   |
//|      has a HIGHER still-unbroken swing high above it. It is the    |
//|      minor (lower) resting buy-side liquidity that sits ahead of   |
//|      the real/major high and is therefore the level likely to be   |
//|      swept first.                                                  |
//|    INDUCEMENT LOW  = a confirmed, still-unbroken swing LOW that    |
//|      has a LOWER still-unbroken swing low below it (minor resting  |
//|      sell-side liquidity ahead of the real/major low).             |
//|    A level that the engine has already marked broken is no longer   |
//|    resting liquidity and is never an inducement.                    |
//|    All pivots and levels must be CONFIRMED; nothing here looks at    |
//|    unconfirmed candidates, so no look-ahead is possible.            |
//|                                                                  |
//|  Side-effect free: no state, no logging, pure functions.           |
//+------------------------------------------------------------------+
#ifndef SMC_INDUCEMENT_DETECTOR_MQH
#define SMC_INDUCEMENT_DETECTOR_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Structure/SwingDetector.mqh>

class CInducementDetector
  {
private:
   //--- true when a level with the same barIndex+pivotType is already known
   static bool FindMatchingLevel(const int barIndex, const ENUM_PIVOT_TYPE type,
                                 const SStructureLevel &levels[], const int levelCount,
                                 SStructureLevel &out)
     {
      for(int i=0; i<levelCount; i++)
        {
         if(levels[i].barIndex!=barIndex)  continue;
         if(levels[i].pivotType!=type)     continue;
         out=levels[i];
         return true;
        }
      return false;
     }

   //--- is there an unbroken level of `type` strictly beyond `price`?
   //--- (above for PIVOT_HIGH, below for PIVOT_LOW)
   static bool HasUnbrokenBeyond(const ENUM_PIVOT_TYPE type, const double price,
                                 const SStructureLevel &levels[], const int levelCount)
     {
      for(int i=0; i<levelCount; i++)
        {
         if(levels[i].broken)          continue;
         if(levels[i].pivotType!=type) continue;
         if(type==PIVOT_HIGH && levels[i].price>price) return true;
         if(type==PIVOT_LOW  && levels[i].price<price) return true;
        }
      return false;
     }

public:
   static bool IsInducementHigh(const SPivot &pivot,
                                const SStructureLevel &levels[], const int levelCount)
     {
      if(!pivot.confirmed)          return false;
      if(pivot.type!=PIVOT_HIGH)    return false;
      if(levelCount<=0)             return false;

      //--- already swept: not resting liquidity any more
      SStructureLevel match;
      if(FindMatchingLevel(pivot.barIndex,PIVOT_HIGH,levels,levelCount,match))
         if(match.broken) return false;

      //--- needs a higher, still-unbroken high above it
      return HasUnbrokenBeyond(PIVOT_HIGH,pivot.price,levels,levelCount);
     }

   static bool IsInducementLow(const SPivot &pivot,
                               const SStructureLevel &levels[], const int levelCount)
     {
      if(!pivot.confirmed)          return false;
      if(pivot.type!=PIVOT_LOW)     return false;
      if(levelCount<=0)             return false;

      SStructureLevel match;
      if(FindMatchingLevel(pivot.barIndex,PIVOT_LOW,levels,levelCount,match))
         if(match.broken) return false;

      return HasUnbrokenBeyond(PIVOT_LOW,pivot.price,levels,levelCount);
     }

   //--- Emit every confirmed inducement level as an SStructureLevel (ids are
   //--- SMC_ID_NONE: the liquidity layer assigns identity when registering).
   //--- Returns the number written to out[] (never more than maxOut).
   static int Detect(const SPivot &pivots[], const int pivotCount,
                     const SStructureLevel &levels[], const int levelCount,
                     const ENUM_STRUCTURE_SCOPE scope,
                     SStructureLevel &out[], const int maxOut)
     {
      ArrayResize(out,0);
      if(maxOut<=0 || pivotCount<=0) return 0;
      const int psize=ArraySize(pivots);
      if(psize<=0) return 0;
      const int plim=(pivotCount<psize ? pivotCount : psize);
      const int lsize=ArraySize(levels);
      if(levelCount>lsize) return 0;

      int n=0;
      for(int i=0; i<plim && n<maxOut; i++)
        {
         bool isHigh=IsInducementHigh(pivots[i],levels,levelCount);
         bool isLow =(isHigh ? false : IsInducementLow(pivots[i],levels,levelCount));
         if(!isHigh && !isLow) continue;

         ArrayResize(out,n+1);
         out[n].id         = SMC_ID_NONE;
         out[n].scope      = scope;
         out[n].pivotType  = pivots[i].type;
         out[n].price      = pivots[i].price;
         out[n].time       = pivots[i].time;
         out[n].barIndex   = pivots[i].barIndex;
         out[n].broken     = false;
         out[n].brokenTime = 0;
         n++;
        }
      return n;
     }
  };

#endif // SMC_INDUCEMENT_DETECTOR_MQH
//+------------------------------------------------------------------+
