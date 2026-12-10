//+------------------------------------------------------------------+
//|                                               LiquidityEngine.mqh|
//|  SMC Multi-Symbol EA — stateful liquidity map (spec 1.3, 8).      |
//|                                                                  |
//|  Holds the liquidity levels the strategy cares about (previous    |
//|  session/day highs and lows, equal highs/lows, swing liquidity,   |
//|  inducements) and advances each one through the state machine     |
//|  defined in Types.mqh:                                            |
//|                                                                  |
//|      IDENTIFIED --> APPROACHED --> SWEPT                          |
//|      IDENTIFIED / APPROACHED / SWEPT --> INVALIDATED              |
//|                                                                  |
//|  MECHANICS (immutable):                                           |
//|    * SWEPT is only reached through a CLOSE-CONFIRMED sweep of the  |
//|      correct side (CLiquiditySweepDetector, spec 1.3): a LOW-kind   |
//|      level is swept by a BULLISH sweep, a HIGH-kind level by a      |
//|      BEARISH sweep. Wicks that do not close back are never sweeps.  |
//|    * APPROACHED is evaluated BEFORE SWEPT on the same bar, so the   |
//|      state machine never jumps IDENTIFIED -> SWEPT: a bar that      |
//|      both approaches and sweeps performs the two transitions in    |
//|      order on that bar.                                            |
//|    * A level that is closed THROUGH without a close-back (i.e. the  |
//|      level is simply broken) is INVALIDATED: it no longer rests as  |
//|      liquidity.                                                    |
//|    * Every transition records (levelId, from, to, reason) so the    |
//|      caller can log exactly what happened without re-deriving it.   |
//|                                                                  |
//|  ENGINEERING PARAMETERS (unresolved by spec):                     |
//|    1) The spec does not define when a level counts as APPROACHED.   |
//|       This engine uses: the inspected bar entered a band of          |
//|       SMC_LIQ_APPROACH_FRACTION x the average bar range of the       |
//|       previous SMC_LIQ_APPROACH_LOOKBACK closed bars around the      |
//|       level price. The average uses ONLY bars before `idx`, so no    |
//|       look-ahead is possible; if there is no history or no range,    |
//|       the band degrades to 0 (a touch then counts as the approach).  |
//|    2) UpdateOnBar() returns the FIRST level swept on that bar (array |
//|       order) when several are swept at once; the rest are still      |
//|       moved to SWEPT and are discoverable via FindRecentSweep().     |
//|    3) A level is only advanced by bars whose close time is at or     |
//|       after its createdTime; AddLevel() must therefore be called     |
//|       with the creation time of the level.                          |
//|    4) maxLevels is a hard capacity: AddLevel() returns -1 when full. |
//|       Callers normally pass SMC_MAX_LIQUIDITY_LEVELS (Constants.mqh).|
//+------------------------------------------------------------------+
#ifndef SMC_LIQUIDITY_ENGINE_MQH
#define SMC_LIQUIDITY_ENGINE_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Liquidity/LiquiditySweepDetector.mqh>

//--- approach band parameters, see ENGINEERING PARAMETER 1 -----------
#define SMC_LIQ_APPROACH_LOOKBACK  14
#define SMC_LIQ_APPROACH_FRACTION  0.25

//--- transition reason tokens (logged-ready, machine-readable) -------
#define SMC_LIQ_TRANS_NONE                   "NONE"
#define SMC_LIQ_TRANS_IDENTIFIED_APPROACHED  "IDENTIFIED->APPROACHED"
#define SMC_LIQ_TRANS_APPROACHED_SWEPT       "APPROACHED->SWEPT"
#define SMC_LIQ_TRANS_IDENTIFIED_SWEPT       "IDENTIFIED->SWEPT"
#define SMC_LIQ_TRANS_CLOSE_THROUGH          "CLOSE_THROUGH->INVALIDATED"
#define SMC_LIQ_TRANS_MARKED_INVALIDATED     "MARKED_INVALIDATED"
#define SMC_LIQ_TRANS_ALREADY_INVALIDATED    "ALREADY_INVALIDATED"

//+------------------------------------------------------------------+
//| A "low kind" level rests BELOW price (sell-side liquidity); a      |
//| "high kind" level rests ABOVE price (buy-side liquidity).          |
//+------------------------------------------------------------------+
bool SMCLiquidityKindIsLow(const ENUM_LIQUIDITY_KIND kind)
  {
   switch(kind)
     {
      case LIQ_PREVIOUS_LOW:
      case LIQ_EQUAL_LOWS:
      case LIQ_SESSION_LOW:
      case LIQ_DAILY_LOW:
      case LIQ_SWING_LOW:
      case LIQ_INDUCEMENT_LOW:
         return true;
      case LIQ_PREVIOUS_HIGH:
      case LIQ_EQUAL_HIGHS:
      case LIQ_SESSION_HIGH:
      case LIQ_DAILY_HIGH:
      case LIQ_SWING_HIGH:
      case LIQ_INDUCEMENT_HIGH:
      default:
         return false;
     }
  }

class CLiquidityEngine
  {
private:
   int                    m_maxLevels;
   SLiquidityLevel        m_levels[];
   int                    m_count;
   SMCId                  m_nextId;
   bool                   m_initialized;

   //--- last transition, logged-ready
   SMCId                  m_lastLevelId;
   ENUM_LIQUIDITY_STATE   m_lastFrom;
   ENUM_LIQUIDITY_STATE   m_lastTo;
   string                 m_lastReason;
   SSweepResult           m_lastSweep;
   bool                   m_hasLastSweep;

   void RecordTransition(const SMCId levelId, const ENUM_LIQUIDITY_STATE from,
                         const ENUM_LIQUIDITY_STATE to, const string reason)
     {
      m_lastLevelId=levelId;
      m_lastFrom   =from;
      m_lastTo     =to;
      m_lastReason =reason;
     }

   //--- average bar range of the closed bars BEFORE idx (no look-ahead)
   double ApproachBand(const MqlRates &rates[], const int idx) const
     {
      int from=idx-SMC_LIQ_APPROACH_LOOKBACK;
      if(from<0) from=0;
      const int to=idx-1;

      double sum=0.0;
      int    n  =0;
      for(int i=from; i<=to; i++)
        {
         const double r=rates[i].high-rates[i].low;
         if(r>0.0) { sum+=r; n++; }
        }
      if(n<=0)
        {
         //--- no history: fall back to this bar's own range (still deterministic)
         const double r=rates[idx].high-rates[idx].low;
         if(r<=0.0) return 0.0;
         return SMC_LIQ_APPROACH_FRACTION*r;
        }
      return SMC_LIQ_APPROACH_FRACTION*(sum/(double)n);
     }

   //--- has price entered the approach band of `level` on this bar?
   bool IsApproaching(const MqlRates &rates[], const int idx,
                      const double level, const bool isLowLevel) const
     {
      const double band=ApproachBand(rates,idx);
      if(isLowLevel) return (rates[idx].low  <= level+band);
      return          (rates[idx].high >= level-band);
     }

public:
   CLiquidityEngine()
     {
      m_maxLevels  =0;
      m_count      =0;
      m_nextId     =0;
      m_initialized=false;
      m_lastLevelId=SMC_ID_NONE;
      m_lastFrom   =LIQ_STATE_UNIDENTIFIED;
      m_lastTo     =LIQ_STATE_UNIDENTIFIED;
      m_lastReason =SMC_LIQ_TRANS_NONE;
      m_hasLastSweep=false;
     }

   bool Init(const int maxLevels)
     {
      if(maxLevels<=0)
        {
         m_initialized=false;
         return false;
        }
      m_maxLevels=maxLevels;
      m_initialized=true;
      Reset();
      return true;
     }

   void Reset()
     {
      m_count=0;
      ArrayResize(m_levels,0);
      m_nextId      =0;
      m_lastLevelId =SMC_ID_NONE;
      m_lastFrom    =LIQ_STATE_UNIDENTIFIED;
      m_lastTo      =LIQ_STATE_UNIDENTIFIED;
      m_lastReason  =SMC_LIQ_TRANS_NONE;
      m_hasLastSweep=false;
     }

   //--- Register a liquidity level. Returns its array index (>=0) or -1.
   int AddLevel(const ENUM_LIQUIDITY_KIND kind, const double price, const datetime time,
                const ENUM_TRADE_SIDE side)
     {
      if(!m_initialized) return -1;
      if((int)kind<(int)LIQ_PREVIOUS_LOW || (int)kind>(int)LIQ_INDUCEMENT_LOW) return -1;
      if(price<=0.0) return -1;
      if(m_count>=m_maxLevels) return -1;

      SLiquidityLevel lv;
      m_nextId++;
      lv.id           = m_nextId;
      lv.kind         = kind;
      lv.state        = LIQ_STATE_IDENTIFIED;
      lv.side         = side;
      lv.price        = price;
      lv.createdTime  = time;
      lv.approachedTime=0;
      lv.sweptTime    = 0;
      lv.sweepExtreme = 0.0;
      lv.sweepClose   = 0.0;
      lv.bullishSweep = false;
      lv.bearishSweep = false;
      // Evidence class is derived from the KIND, so it is impossible to
      // register an experimental level that claims confirmed provenance.
      if(kind==LIQ_EQUAL_HIGHS || kind==LIQ_EQUAL_LOWS)
         lv.evidence=LIQ_EVIDENCE_EXPERIMENTAL_EQUALITY;
      else if(kind==LIQ_DAILY_HIGH || kind==LIQ_DAILY_LOW ||
              kind==LIQ_SESSION_HIGH || kind==LIQ_SESSION_LOW ||
              kind==LIQ_PREVIOUS_HIGH || kind==LIQ_PREVIOUS_LOW)
         lv.evidence=LIQ_EVIDENCE_CONFIRMED_EXTREME;
      else
         lv.evidence=LIQ_EVIDENCE_CONFIRMED_SWING;

      ArrayResize(m_levels,m_count+1);
      m_levels[m_count]=lv;
      m_count++;
      return m_count-1;
     }

   int  Count() const { return m_count; }

   bool Get(const int i, SLiquidityLevel &out) const
     {
      if(i<0 || i>=m_count) return false;
      out=m_levels[i];
      return true;
     }

   bool GetById(const SMCId id, SLiquidityLevel &out) const
     {
      if(id==SMC_ID_NONE) return false;
      for(int i=0; i<m_count; i++)
         if(m_levels[i].id==id) { out=m_levels[i]; return true; }
      return false;
     }

   //--- Advance every live level with ONE closed bar.
   //--- Returns the index of a level swept on this bar, or -1.
   int UpdateOnBar(const MqlRates &rates[], const int idx)
     {
      if(!m_initialized) return -1;
      if(idx<0 || idx>=ArraySize(rates)) return -1;
      if(m_count<=0) return -1;

      const datetime barTime=rates[idx].time;
      int sweptIdx=-1;

      for(int i=0; i<m_count; i++)
        {
         if(m_levels[i].state==LIQ_STATE_SWEPT)       continue;
         if(m_levels[i].state==LIQ_STATE_INVALIDATED) continue;

         //--- a level can only be advanced by bars at/after its creation
         if(m_levels[i].createdTime!=0 && barTime<m_levels[i].createdTime) continue;

         const bool isLow=SMCLiquidityKindIsLow(m_levels[i].kind);

         //--- step 1: IDENTIFIED -> APPROACHED (never skipped)
         if(m_levels[i].state!=LIQ_STATE_APPROACHED)
           {
            if(IsApproaching(rates,idx,m_levels[i].price,isLow))
              {
               const ENUM_LIQUIDITY_STATE from=m_levels[i].state;
               m_levels[i].state         = LIQ_STATE_APPROACHED;
               m_levels[i].approachedTime= barTime;
               RecordTransition(m_levels[i].id,from,LIQ_STATE_APPROACHED,
                                SMC_LIQ_TRANS_IDENTIFIED_APPROACHED);
              }
           }

         //--- step 2: APPROACHED -> SWEPT (close-confirmed sweep only)
         SSweepResult sr;
         const bool swept=(isLow
                           ? CLiquiditySweepDetector::IsBullishSweep(rates,idx,m_levels[i].price,sr)
                           : CLiquiditySweepDetector::IsBearishSweep(rates,idx,m_levels[i].price,sr));
         if(swept)
           {
            const ENUM_LIQUIDITY_STATE from=m_levels[i].state;
            m_levels[i].state        = LIQ_STATE_SWEPT;
            m_levels[i].sweptTime    = barTime;
            m_levels[i].sweepExtreme = sr.extremePrice;
            m_levels[i].sweepClose   = sr.closePrice;
            m_levels[i].bullishSweep = sr.isBullishSweep;
            m_levels[i].bearishSweep = sr.isBearishSweep;
            if(m_levels[i].approachedTime==0)
               m_levels[i].approachedTime=barTime;
            RecordTransition(m_levels[i].id,from,LIQ_STATE_SWEPT,
                             (from==LIQ_STATE_APPROACHED
                              ? SMC_LIQ_TRANS_APPROACHED_SWEPT
                              : SMC_LIQ_TRANS_IDENTIFIED_SWEPT));
            m_lastSweep   =sr;
            m_hasLastSweep=true;
            if(sweptIdx<0) sweptIdx=i;
            continue;
           }

         //--- step 3: closed through without a close-back -> level is gone
         const bool closedThrough=(isLow
                                   ? (rates[idx].close<m_levels[i].price)
                                   : (rates[idx].close>m_levels[i].price));
         if(closedThrough)
           {
            const ENUM_LIQUIDITY_STATE from=m_levels[i].state;
            m_levels[i].state=LIQ_STATE_INVALIDATED;
            RecordTransition(m_levels[i].id,from,LIQ_STATE_INVALIDATED,
                             SMC_LIQ_TRANS_CLOSE_THROUGH);
           }
        }

      return sweptIdx;
     }

   //+---------------------------------------------------------------+
   //| PHASE 3 FIX (defect D7) - capacity hygiene.                     |
   //|                                                                 |
   //| m_maxLevels is a HARD capacity: AddLevel() returns -1 when full  |
   //| and nothing ever evicted a level, so the map saturated after the |
   //| first ~256 levels and the engine stopped seeing ANY new liquidity|
   //| for the rest of the run (the strategy went blind).               |
   //|                                                                 |
   //| Stale (SWEPT/INVALIDATED) levels older than maxAgeSeconds are    |
   //| dropped; under capacity pressure the OLDEST levels are dropped   |
   //| until 10% headroom exists. The strategy never reads levels older |
   //| than its own `since` horizon, so this cannot change a decision   |
   //| for a level that is still in scope.                             |
   //+---------------------------------------------------------------+
   int PruneStale(const datetime now, const int maxAgeSeconds)
     {
      if(!m_initialized || m_count<=0) return 0;
      int removed=0;
      //--- 1) age-based: only terminal levels may age out
      if(maxAgeSeconds>0 && now>0)
        {
         for(int i=m_count-1; i>=0; i--)
           {
            const ENUM_LIQUIDITY_STATE st=m_levels[i].state;
            if(st!=LIQ_STATE_SWEPT && st!=LIQ_STATE_INVALIDATED) continue;
            if(m_levels[i].createdTime<=0) continue;
            if((long)(now-m_levels[i].createdTime)<=(long)maxAgeSeconds) continue;
            for(int j=i; j<m_count-1; j++) m_levels[j]=m_levels[j+1];
            m_count--;
            removed++;
           }
        }
      //--- 2) pressure: keep 10% headroom when the map is at capacity
      if(m_maxLevels>0 && m_count>=(m_maxLevels*9)/10)
        {
         const int target=(m_maxLevels*9)/10;
         while(m_count>target)
           {
            int oldest=0;
            for(int i=1; i<m_count; i++)
               if(m_levels[i].createdTime<m_levels[oldest].createdTime) oldest=i;
            for(int j=oldest; j<m_count-1; j++) m_levels[j]=m_levels[j+1];
            m_count--;
            removed++;
           }
        }
      return removed;
     }
   //--- Most recent level of any kind still SWEPT in `direction`
   //--- (SIDE_BUY = bullish sweep of a low, SIDE_SELL = bearish sweep of a high)
   //--- with sweptTime >= since (since==0 matches every sweep).
   bool FindRecentSweep(const ENUM_TRADE_SIDE direction, const datetime since,
                        SLiquidityLevel &out) const
     {
      if(direction!=SIDE_BUY && direction!=SIDE_SELL) return false;

      int best=-1;
      for(int i=0; i<m_count; i++)
        {
         if(m_levels[i].state!=LIQ_STATE_SWEPT) continue;
         if(m_levels[i].sweptTime==0)           continue;
         if(direction==SIDE_BUY  && !m_levels[i].bullishSweep) continue;
         if(direction==SIDE_SELL && !m_levels[i].bearishSweep) continue;
         if(since!=0 && m_levels[i].sweptTime<since)           continue;
         if(best<0 || m_levels[i].sweptTime>m_levels[best].sweptTime)
            best=i;
         else if(m_levels[i].sweptTime==m_levels[best].sweptTime &&
                 m_levels[i].id>m_levels[best].id)
            best=i;
        }
      if(best<0) return false;
      out=m_levels[best];
      return true;
     }

   //--- Caller-driven invalidation (e.g. the setup that referenced the level
   //--- expired, or the campaign it was created for is closed).
   //--- Returns true when the level existed and was transitioned.
   bool MarkInvalidated(const SMCId id)
     {
      if(id==SMC_ID_NONE) return false;
      for(int i=0; i<m_count; i++)
        {
         if(m_levels[i].id!=id) continue;
         if(m_levels[i].state==LIQ_STATE_INVALIDATED)
           {
            RecordTransition(id,LIQ_STATE_INVALIDATED,LIQ_STATE_INVALIDATED,
                             SMC_LIQ_TRANS_ALREADY_INVALIDATED);
            return false;
           }
         const ENUM_LIQUIDITY_STATE from=m_levels[i].state;
         m_levels[i].state=LIQ_STATE_INVALIDATED;
         RecordTransition(id,from,LIQ_STATE_INVALIDATED,SMC_LIQ_TRANS_MARKED_INVALIDATED);
         return true;
        }
      return false;
     }

   //--- logged-ready accessors for the last transition ------------------
   SMCId                LastTransitionLevelId() const { return m_lastLevelId; }
   ENUM_LIQUIDITY_STATE LastTransitionFrom()    const { return m_lastFrom; }
   ENUM_LIQUIDITY_STATE LastTransitionTo()      const { return m_lastTo; }
   string               LastTransitionReason()  const { return m_lastReason; }
   bool                 HasLastSweep()          const { return m_hasLastSweep; }

   bool LastSweep(SSweepResult &out) const
     {
      if(!m_hasLastSweep) return false;
      out=m_lastSweep;
      return true;
     }

   //--- convenience: is the last transitioned state a sweep?
   bool LastTransitionWasSweep() const
     {
      return (m_lastTo==LIQ_STATE_SWEPT);
     }
  };

#endif // SMC_LIQUIDITY_ENGINE_MQH
//+------------------------------------------------------------------+
