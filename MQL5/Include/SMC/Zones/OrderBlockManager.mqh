//+------------------------------------------------------------------+
//|                                           OrderBlockManager.mqh |
//|  SMC Multi-Symbol EA — Order Block store + FIRST-TOUCH mitigation |
//|                                                                  |
//|  Spec §1.4 (IMMUTABLE):                                          |
//|    "First subsequent wick entering the zone marks the OB as       |
//|     MITIGATED. Do not require a full fill. Do not treat a         |
//|     mitigated OB as fresh again."                                 |
//|                                                                  |
//|  Therefore mitigation is a ONE-WAY, MONOTONIC latch:              |
//|                                                                  |
//|      OB_CANDIDATE / OB_VALIDATED                                  |
//|                     |  Register()                                 |
//|                     v                                             |
//|                 OB_FRESH  --first wick touch-->  OB_MITIGATED     |
//|                                                    (terminal)     |
//|                                                                  |
//|  OB_MITIGATED can NEVER return to OB_FRESH / OB_VALIDATED /       |
//|  OB_CANDIDATE. There is deliberately no API that resurrects       |
//|  freshness: the manager has no "reset to fresh" path, Register()  |
//|  refuses to upgrade a restored mitigated record, and UpdateOnBar()|
//|  only writes in the FRESH/VALIDATED -> MITIGATED direction (plus  |
//|  a touch counter). A restored (persisted) mitigated OB stays      |
//|  mitigated straight after a restart.                              |
//|                                                                  |
//|  Data convention (project-wide): rates[] is CHRONOLOGICAL,       |
//|  index 0 = oldest, total-1 = newest, EVERY bar already CLOSED.    |
//|  UpdateOnBar() is called once per newly closed bar; a bar that is |
//|  not strictly newer than the OB candle can never mitigate it.     |
//+------------------------------------------------------------------+
#ifndef SMC_ORDERBLOCK_MANAGER_MQH
#define SMC_ORDERBLOCK_MANAGER_MQH

#include <SMC/Core/Types.mqh>

//+------------------------------------------------------------------+
//| Read-only seam for persisted OB mitigation (spec §1.4 / DoD #8).  |
//| The manager asks this when an OB is registered so a mitigation     |
//| that happened BEFORE a restart is restored instead of the block    |
//| silently reappearing as fresh. Implemented by the runtime adapter  |
//| over CRecoveryManager; NULL means "no persistence available".      |
//+------------------------------------------------------------------+
class IObMitigationHistory
  {
public:
   virtual ~IObMitigationHistory() { }
   virtual bool IsZoneMitigated(const string symbol, const datetime obTime,
                                const double high, const double low,
                                datetime &mitTime, double &mitPrice,
                                int &touchCount) const = 0;
  };

class COrderBlockManager
  {
private:
   SOrderBlock m_obs[];     // storage; entries [0, m_count-1] are valid
   int         m_count;
   int         m_max;
   SMCId       m_nextId;    // manager-local monotonic id allocator
   bool        m_inited;
   string      m_symbol;                 // owning symbol (part of zone identity)
   IObMitigationHistory *m_history;      // optional persisted-mitigation seam

   //--- linear id lookup (-1 when absent). Capacity is small (<=256), so
   //    a linear scan is deliberate: no hash map, no STL, no allocation.
   int IndexOfId(const SMCId id) const
     {
      if(id==SMC_ID_NONE) return(-1);
      for(int i=0; i<m_count; i++)
         if(m_obs[i].id==id) return(i);
      return(-1);
     }

   SMCId NextId()
     {
      m_nextId++;
      if(m_nextId<=0) m_nextId=1;      // defensive: never hand out SMC_ID_NONE
      return(m_nextId);
     }

   //--- drop terminal bookkeeping entries to free capacity.
   //    Only INVALIDATED / EXPIRED are dropped; a MITIGATED block is
   //    kept because its mitigated state is meaningful for auditing and
   //    must never be silently forgotten.
   int Compact()
     {
      int kept=0;
      for(int i=0; i<m_count; i++)
        {
         const ENUM_OB_STATE st = m_obs[i].state;
         if(st==OB_INVALIDATED || st==OB_EXPIRED) continue;
         if(kept!=i) m_obs[kept]=m_obs[i];
         kept++;
        }
      const int dropped = m_count-kept;
      m_count = kept;
      return(dropped);
     }

   //--- true when the restored record proves it was already mitigated
   //    (state latch or any recorded wick interaction). Used to stop a
   //    restart from resurrecting freshness.
   static bool RestoredAsMitigated(const SOrderBlock &ob)
     {
      if(ob.state==OB_MITIGATED) return(true);
      if(ob.mitigatedTime!=0)    return(true);
      if(ob.touchCount>0)        return(true);
      return(false);
     }

public:
   COrderBlockManager() { m_count=0; m_max=0; m_nextId=0; m_inited=false;
      m_symbol="";
      m_history=NULL;
   }

   //+---------------------------------------------------------------+
   //| Init(maxBlocks): capacity + clean state. maxBlocks must be > 0. |
   //+---------------------------------------------------------------+
   void SetSymbol(const string symbol) { m_symbol=symbol; }
   void SetMitigationHistory(IObMitigationHistory *history) { m_history=history; }

   bool Init(const int maxBlocks)
     {
      m_count  = 0;
      m_nextId = 0;
      m_max    = 0;
      m_inited = false;
      ArrayResize(m_obs,0);
      if(maxBlocks<=0) return(false);
      if(ArrayResize(m_obs,maxBlocks)<0) return(false);
      m_max    = maxBlocks;
      m_inited = true;
      return(true);
     }

   //--- clear all blocks, keep the configured capacity.
   void Reset()
     {
      m_count  = 0;
      m_nextId = 0;
      if(m_max>0) ArrayResize(m_obs,m_max);
     }

   int Count() const { return(m_inited ? m_count : 0); }

   bool Get(const int i, SOrderBlock &out) const
     {
      out.id = SMC_ID_NONE;
      if(!m_inited) return(false);
      if(i<0 || i>=m_count) return(false);
      out = m_obs[i];
      return(true);
     }

   bool GetById(const SMCId id, SOrderBlock &out) const
     {
      out.id = SMC_ID_NONE;
      if(!m_inited) return(false);
      const int i = IndexOfId(id);
      if(i<0) return(false);
      out = m_obs[i];
      return(true);
     }

   //+---------------------------------------------------------------+
   //| Register an already-validated OB.                              |
   //|                                                               |
   //| * A block without a persisted id gets a fresh manager-local id  |
   //|   (monotonic, never reused within the manager's lifetime).      |
   //| * A PERSISTED id is honoured when it is not already stored, so a |
   //|   restart can rebuild the store with stable ids (STR-018).      |
   //| * State: OB_VALIDATED / OB_CANDIDATE / OB_FRESH become OB_FRESH. |
   //|   A restored OB_MITIGATED / OB_INVALIDATED / OB_EXPIRED record   |
   //|   is preserved verbatim, together with mitigatedTime,            |
   //|   mitigationPrice and touchCount — in particular a restored      |
   //|   mitigated block is NEVER promoted back to fresh.               |
   //|                                                               |
   //| `ob` is updated in place with the assigned id and stored state,  |
   //| so the caller can immediately use the returned id on its copy.   |
   //|                                                               |
   //| Returns SMC_ID_NONE when: the manager is not initialised, the OB |
   //| zone is degenerate (high <= low — a zero-height zone is not a    |
   //| valid OB, spec §1.4 + Validate), or the store is full (mitigated  |
   //| history is retained, so capacity can be exhausted; use           |
   //| RemoveExpired / Reset to reclaim it).                            |
   //+---------------------------------------------------------------+
   SMCId Register(SOrderBlock &ob)
     {
      if(!m_inited) return(SMC_ID_NONE);
      if(!(ob.high>ob.low)) return(SMC_ID_NONE);   // defensive zone guard
      if(m_count>=m_max)
        {
         Compact();                       // reclaim invalidated/expired slots
         if(m_count>=m_max) return(SMC_ID_NONE);
        }

      //--- identity: keep a persisted id only when it is still unique
      SMCId id = ob.id;
      if(id==SMC_ID_NONE || IndexOfId(id)>=0)
         id = NextId();
      else
         if(id>m_nextId) m_nextId = id;   // never re-issue an id at or below it

      //--- state: a mitigation persisted BEFORE this restart is authoritative.
      //    Without this a mitigated OB would silently reappear as fresh (spec §1.4).
      if(m_history!=NULL && !RestoredAsMitigated(ob))
        {
         datetime mt=0; double mp=0.0; int tc=0;
         if(m_history.IsZoneMitigated(m_symbol, ob.time, ob.high, ob.low, mt, mp, tc))
           {
            ob.state          = OB_MITIGATED;
            ob.mitigatedTime  = mt;
            ob.mitigationPrice= mp;
            if(tc>ob.touchCount) ob.touchCount = tc;
           }
        }

      //--- state: honour a restored terminal state, promote anything else
      if(RestoredAsMitigated(ob))
        {
         ob.state = OB_MITIGATED;                        // monotonic latch
         if(ob.mitigatedTime==0) ob.mitigatedTime = ob.time;
        }
      else
         if(ob.state!=OB_INVALIDATED && ob.state!=OB_EXPIRED)
            ob.state = OB_FRESH;                         // validated => fresh
         //  (an INVALIDATED/EXPIRED record keeps its terminal state)

      ob.id = id;
      m_obs[m_count] = ob;
      m_count++;
      return(id);
     }

   //+---------------------------------------------------------------+
   //| Consume the newly closed bar at `idx` for EVERY stored block.   |
   //|                                                                 |
   //| FIRST-TOUCH RULE (spec §1.4): a block is mitigated the first    |
   //| time a subsequent candle's wick ENTERS the zone, i.e.           |
   //|      bar.low <= ob.high  &&  bar.high >= ob.low                 |
   //| A partial wick touch is enough; a full fill is NOT required.    |
   //|                                                                 |
   //| On the mitigation bar the manager records                       |
   //|      state           = OB_MITIGATED   (one-way latch)           |
   //|      mitigatedTime   = bar open time                            |
   //|      mitigationPrice = the zone edge the price entered first    |
   //|                        (BUY/demand: ob.high, SELL/supply: low)  |
   //|      touchCount      = 1                                        |
   //|                                                                 |
   //| MONOTONIC GUARD: the state machine only ever moves              |
   //| FRESH/VALIDATED -> MITIGATED. A block that is already           |
   //| MITIGATED/INVALIDATED/EXPIRED is skipped by the                 |
   //| state transition (only its touchCount may grow), so no          |
   //| later bar can ever turn it fresh again.                         |
   //|                                                                 |
   //| Returns the number of blocks NEWLY mitigated by this bar.       |
   //+---------------------------------------------------------------+
   int UpdateOnBar(const MqlRates &rates[], const int idx)
     {
      if(!m_inited || m_count<=0) return(0);
      const int total = ArraySize(rates);
      if(total<=0) return(0);
      if(idx<0 || idx>=total) return(0);

      const MqlRates bar = rates[idx];
      int newlyMitigated = 0;

      for(int i=0; i<m_count; i++)
        {
         SOrderBlock ob = m_obs[i];

         //--- a bar that is not strictly newer than the OB candle cannot
         //    mitigate it (chronological guard, also protects against a
         //    caller replaying history before the OB existed)
         if(bar.time<=ob.time) continue;

         //--- wick entering the FULL-RANGE zone (spec §1.4)
         const bool touched = (bar.low<=ob.high && bar.high>=ob.low);
         if(!touched) continue;

         //--- MONOTONIC LATCH: only unmitigated blocks may transition.
         //    OB_MITIGATED / OB_INVALIDATED / OB_EXPIRED never go back.
         if(ob.state==OB_FRESH || ob.state==OB_VALIDATED || ob.state==OB_CANDIDATE)
           {
            ob.state           = OB_MITIGATED;
            ob.mitigatedTime   = bar.time;
            if(ob.side==SIDE_SELL)
               ob.mitigationPrice = ob.low;    // supply entered from below
            else
               ob.mitigationPrice = ob.high;   // demand entered from above
            ob.touchCount++;
            m_obs[i] = ob;
            newlyMitigated++;
           }
         else
            if(ob.state==OB_MITIGATED)
              {
               //--- already mitigated: keep the state, the first mitigation
               //    time and the mitigation price FOREVER; only count the
               //    retest contact.
               ob.touchCount++;
               m_obs[i] = ob;
              }
        }
      return(newlyMitigated);
     }

   //+---------------------------------------------------------------+
   //| PHASE 3 FIX (defect D7) - capacity hygiene for order blocks.     |
   //|                                                                 |
   //| The store is a hard-capacity array (SMC_MAX_OB_ZONES). Mitigated  |
   //| blocks are retained forever by RemoveExpired(), so the store      |
   //| saturated and Register() started returning SMC_ID_NONE, blinding  |
   //| the strategy to every new order block.                            |
   //|                                                                 |
   //| This drops blocks whose candle is older than maxAgeSeconds        |
   //| (mitigated or not) and, under capacity pressure, the oldest ones  |
   //| until 10% headroom exists. The setup scan only ever looks at the  |
   //| last ObExpiryBars setup bars, which is far inside this horizon.   |
   //+---------------------------------------------------------------+
   int PruneOld(const datetime now, const int maxAgeSeconds)
     {
      if(!m_inited || m_count<=0) return(0);
      int removed=0;
      if(maxAgeSeconds>0 && now>0)
        {
         for(int i=m_count-1; i>=0; i--)
           {
            if(m_obs[i].time<=0) continue;
            if((long)(now-m_obs[i].time)<=(long)maxAgeSeconds) continue;
            for(int j=i; j<m_count-1; j++) m_obs[j]=m_obs[j+1];
            m_count--;
            removed++;
           }
        }
      const int cap=ArraySize(m_obs);
      if(cap>0 && m_count>=(cap*9)/10)
        {
         const int target=(cap*9)/10;
         while(m_count>target)
           {
            int oldest=0;
            for(int i=1; i<m_count; i++)
               if(m_obs[i].time<m_obs[oldest].time) oldest=i;
            for(int j=oldest; j<m_count-1; j++) m_obs[j]=m_obs[j+1];
            m_count--;
            removed++;
           }
        }
      return(removed);
     }
   //--- Freshness query used by strategies: ONLY OB_FRESH counts.
   bool IsFresh(const SMCId id) const
     {
      if(!m_inited) return(false);
      const int i = IndexOfId(id);
      if(i<0) return(false);
      return(m_obs[i].state==OB_FRESH);
     }

   //+---------------------------------------------------------------+
   //| Remove blocks that have aged out without being mitigated.       |
   //|                                                               |
   //| Only un-mitigated blocks (CANDIDATE/VALIDATED/FRESH) are        |
   //| expired: age is measured from the OB candle's open time.        |
   //| Mitigated blocks are retained (their state is history and must  |
   //| never be forgotten); call Reset() to clear everything.          |
   //|                                                               |
   //| maxAgeSeconds <= 0 disables expiry. Returns the number removed. |
   //+---------------------------------------------------------------+
   int RemoveExpired(const datetime now, const int maxAgeSeconds)
     {
      if(!m_inited || m_count<=0) return(0);
      if(maxAgeSeconds<=0) return(0);

      int removed = 0;
      for(int i=m_count-1; i>=0; i--)
        {
         const ENUM_OB_STATE st = m_obs[i].state;
         const bool eligible = (st==OB_CANDIDATE || st==OB_VALIDATED || st==OB_FRESH);
         if(!eligible) continue;
         if(now<=m_obs[i].time) continue;                 // clock/backfill guard
         const long age = (long)(now-m_obs[i].time);
         if(age<=(long)maxAgeSeconds) continue;

         for(int j=i; j<m_count-1; j++)
            m_obs[j]=m_obs[j+1];
         m_count--;
         removed++;
        }
      return(removed);
     }

   //+---------------------------------------------------------------+
   //| Freshest FRESH block of `side` overlapping [priceLow,priceHigh].|
   //|                                                               |
   //| "Freshest" = newest OB candle time; ties break on the higher id.|
   //| Overlap is inclusive (touching a zone edge counts), matching the |
   //| first-touch mitigation rule. Mitigated blocks never qualify.     |
   //+---------------------------------------------------------------+
   bool FindFreshest(const ENUM_TRADE_SIDE side, const double priceLow, const double priceHigh,
                     SOrderBlock &out) const
     {
      out.id = SMC_ID_NONE;
      if(!m_inited || m_count<=0) return(false);
      if(side!=SIDE_BUY && side!=SIDE_SELL) return(false);

      const double lo = (priceLow<priceHigh ? priceLow : priceHigh);
      const double hi = (priceLow<priceHigh ? priceHigh : priceLow);

      int      best     = -1;
      datetime bestTime = 0;
      SMCId    bestId   = SMC_ID_NONE;

      for(int i=0; i<m_count; i++)
        {
         if(m_obs[i].state!=OB_FRESH) continue;      // only fresh counts
         if(m_obs[i].side!=side) continue;
         if(m_obs[i].high<lo || m_obs[i].low>hi) continue;

         if(best<0 || m_obs[i].time>bestTime ||
            (m_obs[i].time==bestTime && m_obs[i].id>bestId))
           {
            best     = i;
            bestTime = m_obs[i].time;
            bestId   = m_obs[i].id;
           }
        }

      if(best<0) return(false);
      out = m_obs[best];
      return(true);
     }
  };

#endif // SMC_ORDERBLOCK_MANAGER_MQH
//+------------------------------------------------------------------+
