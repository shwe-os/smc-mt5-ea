//+------------------------------------------------------------------+
//|                                            StructureEngine.mqh   |
//|  SMC Multi-Symbol EA — shared stateful market-structure engine.   |
//|                                                                  |
//|  One instance tracks ONE scope (SCOPE_EXTERNAL or SCOPE_INTERNAL).|
//|  Internal and external structure are SEPARATE instances on        |
//|  purpose: an internal break can then never change the external    |
//|  direction (spec 1.1). There are no cross-instance links, no      |
//|  global state and no static members in this header, so two        |
//|  engines cannot leak state into each other.                      |
//|                                                                  |
//|  DATA CONVENTION (project-wide):                                  |
//|    rates[] is CHRONOLOGICAL: index 0 = oldest, total-1 = newest,  |
//|    every bar already CLOSED. Update() is incremental and never    |
//|    looks at an index above `total-1`.                             |
//|                                                                  |
//|  MECHANICS (immutable):                                           |
//|    * Structure levels come ONLY from CSwingDetector (strict 2/2,  |
//|      confirmed pivots). A level is usable for a break only once   |
//|      it is confirmed and one further candle has closed:           |
//|      level.barIndex + PIVOT_RIGHT_BARS < breakBarIndex.           |
//|    * A break needs a CLOSE strictly beyond the level (viaClose    |
//|      is always true). Wicks never confirm anything here.          |
//|    * Direction starts STRUCT_UNKNOWN. The FIRST confirmed break    |
//|      establishes the direction and is classified BOS.             |
//|    * A break in the established direction is a BOS and leaves the |
//|      direction unchanged.                                         |
//|    * A break AGAINST the established direction is a CHoCH and     |
//|      flips the direction. Direction therefore only changes on a   |
//|      CHoCH, and only via a close.                                 |
//|    * Each break is emitted at most once: the engine remembers the |
//|      last processed bar, so calling Update() twice with the same  |
//|      array returns 0 the second time.                             |
//|                                                                  |
//|  ENGINEERING PARAMETERS (unresolved by spec):                     |
//|    1) ONE structure break per bar. When a single close satisfies  |
//|       several levels, the level NEAREST to the close is emitted   |
//|       (highest price below the close for an up-break, lowest      |
//|       price above the close for a down-break) and every level the |
//|       close traded through is marked broken without a second      |
//|       break record. One candle cannot produce a BOS and a CHoCH.  |
//|    2) If one close ends up beyond BOTH an unbroken swing high and  |
//|       an unbroken swing low (wide reversal candle spanning prior   |
//|       structure), the nearer of the two is emitted; on an exact    |
//|       distance tie the direction-changing (CHoCH) side is chosen,  |
//|       and with no direction yet established the up-break wins.     |
//|    3) History caps: at most SMC_MAX_STRUCTURE_LEVELS live levels    |
//|       (project ceiling from Constants.mqh); when full, the oldest  |
//|       BROKEN level is pruned to make room. Break records are capped|
//|       at SMC_STRUCTURE_MAX_BREAKS and the oldest is dropped when   |
//|       the cap is hit. Keeping every level forever on multi-year     |
//|       histories is not required by the spec and would grow without |
//|       bound.                                                       |
//|    4) If the caller passes an array that SHRANK (re-sliced history),|
//|       the engine resets and recomputes from scratch instead of      |
//|       mixing two index spaces. The caller must call Reset() when it |
//|       switches symbol / timeframe: an append-only closed-bar array  |
//|       of unchanged length is assumed to be unchanged data.          |
//+------------------------------------------------------------------+
#ifndef SMC_STRUCTURE_ENGINE_MQH
#define SMC_STRUCTURE_ENGINE_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Structure/SwingDetector.mqh>
#include <SMC/Structure/BOSDetector.mqh>
#include <SMC/Structure/CHoCHDetector.mqh>

//--- history caps, see ENGINEERING PARAMETER 3 above ------------------
//--- (pivot scan cap: 2/2 pivots are sparse, this comfortably covers the
//---  max history the EA reads; it only bounds one temporary array)
#define SMC_STRUCTURE_MAX_PIVOT_SCAN  8192
#define SMC_STRUCTURE_MAX_BREAKS      4096

class CStructureEngine
  {
private:
   ENUM_STRUCTURE_SCOPE   m_scope;
   bool                   m_initialized;
   ENUM_MARKET_STRUCTURE  m_direction;
   SStructureLevel        m_levels[];
   int                    m_levelCount;
   SStructureBreak        m_breaks[];
   int                    m_breakCount;
   int                    m_lastProcessedBar;
   datetime               m_lastProcessedTime;   // PHASE 3 (D8): time-based incremental cursor
   SMCId                  m_nextLevelId;
   SMCId                  m_nextBreakId;

   //--- internal helpers -------------------------------------------
   bool LevelExists(const int barIndex, const ENUM_PIVOT_TYPE type) const
     {
      for(int i=0; i<m_levelCount; i++)
         if(m_levels[i].barIndex==barIndex && m_levels[i].pivotType==type)
            return true;
      return false;
     }

   void RemoveLevelAt(const int i)
     {
      if(i<0 || i>=m_levelCount) return;
      for(int k=i; k<m_levelCount-1; k++)
         m_levels[k]=m_levels[k+1];
      m_levelCount--;
      ArrayResize(m_levels,m_levelCount);
     }

   void PruneOldestBrokenLevel()
     {
      int oldest=-1;
      for(int i=0; i<m_levelCount; i++)
        {
         if(!m_levels[i].broken) continue;
         if(oldest<0 || m_levels[i].barIndex<m_levels[oldest].barIndex)
            oldest=i;
        }
      if(oldest>=0) RemoveLevelAt(oldest);
     }

   bool EnsureLevel(const SPivot &p)
     {
      if(!p.confirmed) return false;
      if(LevelExists(p.barIndex,p.type)) return false;

      if(m_levelCount>=SMC_MAX_STRUCTURE_LEVELS)
        {
         PruneOldestBrokenLevel();
         if(m_levelCount>=SMC_MAX_STRUCTURE_LEVELS)
            return false;            // store still full: drop this level
        }

      SStructureLevel lv;
      m_nextLevelId++;
      lv.id         = m_nextLevelId;
      lv.scope      = m_scope;
      lv.pivotType  = p.type;
      lv.price      = p.price;
      lv.time       = p.time;
      lv.barIndex   = p.barIndex;
      lv.broken     = false;
      lv.brokenTime = 0;

      ArrayResize(m_levels,m_levelCount+1);
      m_levels[m_levelCount]=lv;
      m_levelCount++;
      return true;
     }

   void AppendBreak(const SStructureBreak &brk)
     {
      if(m_breakCount>=SMC_STRUCTURE_MAX_BREAKS)
        {
         for(int k=0; k<m_breakCount-1; k++)
            m_breaks[k]=m_breaks[k+1];
         m_breakCount--;
        }
      ArrayResize(m_breaks,m_breakCount+1);
      m_breaks[m_breakCount]=brk;
      m_breakCount++;
     }

   bool LevelUsableForBreak(const int i, const int idx) const
     {
      if(i<0 || i>=m_levelCount) return false;
      if(m_levels[i].broken)     return false;
      if(m_levels[i].barIndex>=idx) return false;
      return (m_levels[i].barIndex+PIVOT_RIGHT_BARS<idx);
     }

   //--- evaluate the structure breaks of ONE closed bar ------------
   int EvaluateBar(const MqlRates &rates[], const int idx)
     {
      if(idx<0 || idx>=ArraySize(rates)) return 0;
      const double close=rates[idx].close;

      //--- 1) nearest unbroken level closed through, per side
      int hi=-1;
      int lo=-1;
      for(int i=0; i<m_levelCount; i++)
        {
         if(!LevelUsableForBreak(i,idx)) continue;

         if(m_levels[i].pivotType==PIVOT_HIGH)
           {
            if(!SMCIsCloseBeyond(close,m_levels[i].price,STRUCT_BULLISH)) continue;
            if(hi<0 || m_levels[i].price>m_levels[hi].price) hi=i;
           }
         else if(m_levels[i].pivotType==PIVOT_LOW)
           {
            if(!SMCIsCloseBeyond(close,m_levels[i].price,STRUCT_BEARISH)) continue;
            if(lo<0 || m_levels[i].price<m_levels[lo].price) lo=i;
           }
        }

      if(hi<0 && lo<0) return 0;

      //--- 2) choose the single break of this bar (ENGINEERING PARAMETER 2)
      int chosen=-1;
      ENUM_MARKET_STRUCTURE breakDir=STRUCT_UNKNOWN;
      if(hi>=0 && lo<0)
        {
         chosen=hi; breakDir=STRUCT_BULLISH;
        }
      else if(lo>=0 && hi<0)
        {
         chosen=lo; breakDir=STRUCT_BEARISH;
        }
      else
        {
         const double dHi=close-m_levels[hi].price;
         const double dLo=m_levels[lo].price-close;
         if(dHi<dLo)       { chosen=hi; breakDir=STRUCT_BULLISH; }
         else if(dLo<dHi)  { chosen=lo; breakDir=STRUCT_BEARISH; }
         else if(m_direction==STRUCT_BULLISH) { chosen=lo; breakDir=STRUCT_BEARISH; }
         else                                  { chosen=hi; breakDir=STRUCT_BULLISH; }
        }

      //--- 3) classify BOS vs CHoCH (immutable rules)
      ENUM_BREAK_TYPE type;
      if(m_direction==STRUCT_UNKNOWN || m_direction==STRUCT_RANGING)
         type=BREAK_BOS;                         // first break establishes direction
      else if(breakDir==m_direction)
         type=BREAK_BOS;                         // continues the established direction
      else
         type=BREAK_CHOCH;                       // break against it

      //--- 4) emit the break record
      SStructureBreak brk;
      m_nextBreakId++;
      brk.id           = m_nextBreakId;
      brk.type         = type;
      brk.scope        = m_scope;
      brk.newDirection = breakDir;
      brk.levelPrice   = m_levels[chosen].price;
      brk.breakClose   = close;
      brk.time         = rates[idx].time;
      brk.confirmTime  = rates[idx].time;        // MqlRates carries open times only
      brk.barIndex     = idx;
      brk.levelId      = m_levels[chosen].id;
      brk.viaClose     = true;                   // always close-confirmed
      AppendBreak(brk);

      m_direction=breakDir;

      //--- 5) every level this close traded through is now broken,
      //---    including the ones that produced no break record.
      for(int i=0; i<m_levelCount; i++)
        {
         if(!LevelUsableForBreak(i,idx)) continue;
         bool passed=false;
         if(m_levels[i].pivotType==PIVOT_HIGH) passed=(m_levels[i].price<close);
         else                                  passed=(m_levels[i].price>close);
         if(!passed) continue;
         m_levels[i].broken     = true;
         m_levels[i].brokenTime = rates[idx].time;
        }

      return 1;
     }

public:
   CStructureEngine()
     {
      m_initialized=false;
      m_scope=SCOPE_INTERNAL;
      m_levelCount=0;
      m_breakCount=0;
      m_lastProcessedBar=-1;
      m_nextLevelId=0;
      m_nextBreakId=0;
      m_direction=STRUCT_UNKNOWN;
     }

   bool Init(const ENUM_STRUCTURE_SCOPE scope)
     {
      if(scope!=SCOPE_EXTERNAL && scope!=SCOPE_INTERNAL)
        {
         m_initialized=false;
         return false;
        }
      m_scope=scope;
      m_initialized=true;
      Reset();
      return true;
     }

   void Reset()
     {
      m_direction       = STRUCT_UNKNOWN;
      m_levelCount      = 0;
      m_breakCount      = 0;
      m_lastProcessedBar= -1;
      m_nextLevelId     = 0;
      m_nextBreakId     = 0;
      ArrayResize(m_levels,0);
      ArrayResize(m_breaks,0);
     }

   ENUM_STRUCTURE_SCOPE  Scope()     const { return m_scope; }
   ENUM_MARKET_STRUCTURE Direction() const { return m_direction; }
   int                   LevelCount() const { return m_levelCount; }
   int                   BreakCount() const { return m_breakCount; }
   int                   LastProcessedBar() const { return m_lastProcessedBar; }

   bool GetLevel(const int i, SStructureLevel &out) const
     {
      if(i<0 || i>=m_levelCount) return false;
      out=m_levels[i];
      return true;
     }

   bool GetBreak(const int i, SStructureBreak &out) const
     {
      if(i<0 || i>=m_breakCount) return false;
      out=m_breaks[i];
      return true;
     }

   //--- Highest unresolved (unbroken) swing high: target / level price.
   bool NearestUnbrokenHigh(double &price, SMCId &levelId) const
     {
      int best=-1;
      for(int i=0; i<m_levelCount; i++)
        {
         if(m_levels[i].broken)            continue;
         if(m_levels[i].pivotType!=PIVOT_HIGH) continue;
         if(best<0 || m_levels[i].price>m_levels[best].price) best=i;
        }
      if(best<0) { price=0.0; levelId=SMC_ID_NONE; return false; }
      price  = m_levels[best].price;
      levelId= m_levels[best].id;
      return true;
     }

   //--- Lowest unresolved (unbroken) swing low: target / level price.
   bool NearestUnbrokenLow(double &price, SMCId &levelId) const
     {
      int best=-1;
      for(int i=0; i<m_levelCount; i++)
        {
         if(m_levels[i].broken)           continue;
         if(m_levels[i].pivotType!=PIVOT_LOW) continue;
         if(best<0 || m_levels[i].price<m_levels[best].price) best=i;
        }
      if(best<0) { price=0.0; levelId=SMC_ID_NONE; return false; }
      price  = m_levels[best].price;
      levelId= m_levels[best].id;
      return true;
     }

   //--- Incremental update from a full chronological closed-bar array.
   //--- Returns the number of NEW structure breaks since the previous call.
   //---
   //--- PHASE 3 FIX (defect D8): the previous implementation advanced by ARRAY
   //--- INDEX, assuming the caller's array only ever grows. The production data
   //--- cache (and the replay provider) deliver a SLIDING window of fixed length
   //--- (M15 600 / H4 400 bars), so once the window was full `total-1` never
   //--- changed again, Update() returned 0 forever and the external/internal
   //--- structure (and therefore the HTF bias) FROZE at the first snapshot.
   //--- The engine now advances by the newest bar's TIME, which is correct for
   //--- both growing and sliding windows: every bar with a strictly newer open
   //--- time than the last processed bar is evaluated exactly once, and an
   //--- unchanged newest time remains an idempotent no-op.
   int Update(const MqlRates &rates[], const int total)
     {
      if(!m_initialized) return 0;
      if(total<=0)       return 0;
      if(total>ArraySize(rates)) return 0;      // caller contract violation guard

      const datetime lastTime=rates[total-1].time;

      //--- a newer-to-older jump means the caller re-sliced history: recompute
      if(m_lastProcessedTime>0 && lastTime<m_lastProcessedTime)
         Reset();

      //--- idempotent when the newest closed bar has not changed
      if(m_lastProcessedTime>0 && lastTime==m_lastProcessedTime)
         return 0;

      //--- 1) refresh structure levels from confirmed strict 2/2 pivots
      SPivot piv[];
      const int np=CSwingDetector::Detect(rates,total,piv,
                                          SMC_STRUCTURE_MAX_PIVOT_SCAN,false);
      for(int i=0; i<np; i++)
         EnsureLevel(piv[i]);

      //--- 2) process every bar strictly newer than the last processed bar
      int start=0;
      if(m_lastProcessedTime>0)
         while(start<total && rates[start].time<=m_lastProcessedTime) start++;
      int newBreaks=0;
      for(int i=start; i<total; i++)
         newBreaks+=EvaluateBar(rates,i);

      m_lastProcessedTime=lastTime;
      m_lastProcessedBar=total-1;
      return newBreaks;
     }
  };

#endif // SMC_STRUCTURE_ENGINE_MQH
//+------------------------------------------------------------------+
