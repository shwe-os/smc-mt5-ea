//+------------------------------------------------------------------+
//|                                                  POIManager.mqh |
//|  SMC Multi-Symbol EA — Point Of Interest (HTF OB/FVG zone) store  |
//|                                                                  |
//|  A POI is the higher-timeframe zone (OB and/or FVG) where the     |
//|  strategy waits for price. A POI is a pure bookkeeping object:    |
//|  the mechanical rules live in CFVGDetector / COrderBlockDetector. |
//|                                                                  |
//|  -----------------------------------------------------------------|
//|  DOCUMENTED API DEVIATION (unavoidable, compiler-enforced)        |
//|  -----------------------------------------------------------------|
//|  The agreed signature was                                        |
//|      SMCId Register(const SOrderBlock &ob, const SFVG *fvg, ...)  |
//|  MQL5 forbids pointers to STRUCTs (verified on this toolchain:    |
//|  "error 299: class type expected, pointer to type 'SFVG' is not   |
//|  allowed"), so `const SFVG *fvg` cannot be expressed. The two     |
//|  overloads below are the MQL5-native equivalent of "FVG optional":|
//|      Register(ob, fvg, tf, bias)  -- with an FVG                  |
//|      Register(ob, tf, bias)       -- OB-only POI                  |
//|  Passing an SFVG whose zone is invalid (upper <= lower, e.g. a     |
//|  zero-initialised struct) has the same meaning as passing "no     |
//|  FVG", so callers ported from a pointer style keep their semantics.|
//|                                                                  |
//|  Data convention (project-wide): rates[] is CHRONOLOGICAL,        |
//|  index 0 = oldest, total-1 = newest, every bar already CLOSED.    |
//+------------------------------------------------------------------+
#ifndef SMC_POI_MANAGER_MQH
#define SMC_POI_MANAGER_MQH

#include <SMC/Core/Types.mqh>

class CPOIManager
  {
private:
   SPOI  m_pois[];          // storage; entries [0, m_count-1] are valid
   int   m_count;
   int   m_max;
   SMCId m_nextId;          // manager-local monotonic id allocator
   bool  m_inited;

   int IndexOfId(const SMCId id) const
     {
      if(id==SMC_ID_NONE) return(-1);
      for(int i=0; i<m_count; i++)
         if(m_pois[i].id==id) return(i);
      return(-1);
     }

   SMCId NextId()
     {
      m_nextId++;
      if(m_nextId<=0) m_nextId=1;
      return(m_nextId);
     }

   //--- drop deactivated POIs to free capacity (they are terminal)
   int Compact()
     {
      int kept=0;
      for(int i=0; i<m_count; i++)
        {
         if(!m_pois[i].active) continue;
         if(kept!=i) m_pois[kept]=m_pois[i];
         kept++;
        }
      const int dropped = m_count-kept;
      m_count = kept;
      return(dropped);
     }

   static void ZeroPoi(SPOI &p)
     {
      p.id          = SMC_ID_NONE;
      p.obId        = SMC_ID_NONE;
      p.fvgId       = SMC_ID_NONE;
      p.side        = SIDE_NONE;
      p.upper       = 0.0;
      p.lower       = 0.0;
      p.timeframe   = PERIOD_CURRENT;
      p.htfBias     = STRUCT_UNKNOWN;
      p.createdTime = 0;
      p.active      = false;
     }

public:
   CPOIManager() { m_count=0; m_max=0; m_nextId=0; m_inited=false; }

   bool Init(const int maxPois)
     {
      m_count  = 0;
      m_nextId = 0;
      m_max    = 0;
      m_inited = false;
      ArrayResize(m_pois,0);
      if(maxPois<=0) return(false);
      if(ArrayResize(m_pois,maxPois)<0) return(false);
      m_max    = maxPois;
      m_inited = true;
      return(true);
     }

   void Reset()
     {
      m_count  = 0;
      m_nextId = 0;
      if(m_max>0) ArrayResize(m_pois,m_max);
     }

   //--- number of STORED POIs (Get/GetById index over storage). A
   //    deactivated POI stays stored until capacity pressure compacts it,
   //    because callers may still want to audit the record; use
   //    FindContaining() for trade eligibility.
   int Count() const { return(m_inited ? m_count : 0); }

   bool Get(const int i, SPOI &out) const
     {
      out.id = SMC_ID_NONE;
      if(!m_inited) return(false);
      if(i<0 || i>=m_count) return(false);
      out = m_pois[i];
      return(true);
     }

   bool GetById(const SMCId id, SPOI &out) const
     {
      out.id = SMC_ID_NONE;
      if(!m_inited) return(false);
      const int i = IndexOfId(id);
      if(i<0) return(false);
      out = m_pois[i];
      return(true);
     }

   //+---------------------------------------------------------------+
   //| PHASE 3 FIX (defect D7) - capacity hygiene for POIs.            |
   //|                                                                 |
   //| POIs are never deactivated by the strategies, so the hard cap   |
   //| (maxPois) was reached and Register() started returning          |
   //| SMC_ID_NONE, after which no new setup could be registered.      |
   //| EXISTING behaviour is reused: entries older than maxAgeSeconds  |
   //| are deactivated and Compact() drops them. Active setups are     |
   //| always far younger than the pruning horizon.                    |
   //+---------------------------------------------------------------+
   int PruneOld(const datetime now, const int maxAgeSeconds)
     {
      if(!m_inited || m_count<=0 || maxAgeSeconds<=0 || now<=0) return(0);
      int dropped=0;
      for(int i=0; i<m_count; i++)
        {
         if(m_pois[i].createdTime<=0) continue;
         if((long)(now-m_pois[i].createdTime)<=(long)maxAgeSeconds) continue;
         m_pois[i].active=false;
         dropped++;
        }
      if(dropped>0) Compact();
      //--- PHASE 4 FIX (D11): capacity pressure. The store is a hard-capacity
      //    array and POIs are never deactivated by the strategies, so it could
      //    fill with young POIs and then refuse every registration forever.
      //    Keep 10% headroom by dropping the OLDEST POIs (an active setup is
      //    always among the newest; if its POI is dropped the strategy now
      //    expires the setup instead of parking it).
      if(m_max>0 && m_count>=(m_max*9)/10)
        {
         const int target=(m_max*9)/10;
         while(m_count>target)
           {
            int oldest=0;
            for(int i=1; i<m_count; i++)
               if(m_pois[i].createdTime<m_pois[oldest].createdTime) oldest=i;
            for(int j=oldest; j<m_count-1; j++) m_pois[j]=m_pois[j+1];
            m_count--;
            dropped++;
           }
        }
      return(dropped);
     }

   //+---------------------------------------------------------------+
   //| Register an OB (and optionally its confirming FVG) as a POI.    |
   //|                                                               |
   //| ZONE (ENGINEERING PARAMETER, unresolved by spec): the POI zone  |
   //| is the UNION of the OB full-range zone and the FVG zone — the   |
   //| spec calls the POI "the HTF zone (OB and/or FVG)", so the       |
   //| envelope of both is the region a retest must be measured        |
   //| against. The intersection would make a POI smaller than either  |
   //| component and is not what "OB/FVG zone" denotes.               |
   //|                                                               |
   //| The POI's side is the OB's side (SIDE_BUY = demand, SIDE_SELL = |
   //| supply). createdTime is the OB candle's open time.              |
   //|                                                               |
   //| Returns SMC_ID_NONE when: the manager is not initialised, the   |
   //| OB zone is degenerate (high <= low), the OB has no trade side,  |
   //| or the store is full (inactive POIs are compacted first).       |
   //+---------------------------------------------------------------+
   SMCId Register(const SOrderBlock &ob, const SFVG &fvg, const ENUM_TIMEFRAMES tf,
                  const ENUM_MARKET_STRUCTURE htfBias)
     {
      if(!m_inited) return(SMC_ID_NONE);
      if(!(ob.high>ob.low)) return(SMC_ID_NONE);        // no zone => no POI
      if(ob.side!=SIDE_BUY && ob.side!=SIDE_SELL) return(SMC_ID_NONE);

      //--- an invalid/zero FVG zone means "no FVG supplied"
      const bool hasFvg = (fvg.upper>fvg.lower);

      double upper = ob.high;
      double lower = ob.low;
      if(hasFvg)
        {
         if(fvg.upper>upper) upper = fvg.upper;
         if(fvg.lower<lower) lower = fvg.lower;
        }

      if(m_count>=m_max)
        {
         Compact();
         if(m_count>=m_max) return(SMC_ID_NONE);
        }

      SPOI p;
      ZeroPoi(p);
      p.id          = NextId();
      p.obId        = ob.id;
      p.fvgId       = (hasFvg ? fvg.id : SMC_ID_NONE);
      p.side        = ob.side;
      p.upper       = upper;
      p.lower       = lower;
      p.timeframe   = tf;
      p.htfBias     = htfBias;
      p.createdTime = ob.time;
      p.active      = true;

      m_pois[m_count] = p;
      m_count++;
      return(p.id);
     }

   //--- OB-only POI (FVG omitted). See the deviation note in the header.
   SMCId Register(const SOrderBlock &ob, const ENUM_TIMEFRAMES tf,
                  const ENUM_MARKET_STRUCTURE htfBias)
     {
      SFVG none;
      none.id         = SMC_ID_NONE;
      none.bullish    = false;
      none.time       = 0;
      none.barIndex   = -1;
      none.upper      = 0.0;
      none.lower      = 0.0;      // upper <= lower => "no FVG"
      none.filled     = false;
      none.filledTime = 0;
      none.sourceObId = SMC_ID_NONE;
      return(Register(ob,none,tf,htfBias));
     }

   //--- deactivate (terminal): the POI is no longer eligible for entries.
   bool Deactivate(const SMCId id)
     {
      if(!m_inited) return(false);
      const int i = IndexOfId(id);
      if(i<0) return(false);
      m_pois[i].active = false;
      return(true);
     }

   //+---------------------------------------------------------------+
   //| The ACTIVE POI containing `price` for the given side and HTF    |
   //| bias.                                                         |
   //|                                                               |
   //| Match requires: active == true, side equal, htfBias equal, and  |
   //| lower <= price <= upper (zone edges inclusive). STRUCT_UNKNOWN  |
   //| is NOT a wildcard: an un-biased POI must not be traded.         |
   //|                                                               |
   //| If several POIs contain the price the NEWEST one wins          |
   //| (createdTime, ties broken by the higher id).                    |
   //+---------------------------------------------------------------+
   bool FindContaining(const double price, const ENUM_TRADE_SIDE side,
                       const ENUM_MARKET_STRUCTURE bias, SPOI &out) const
     {
      out.id = SMC_ID_NONE;
      if(!m_inited || m_count<=0) return(false);
      if(side!=SIDE_BUY && side!=SIDE_SELL) return(false);

      int      best     = -1;
      datetime bestTime = 0;
      SMCId    bestId   = SMC_ID_NONE;

      for(int i=0; i<m_count; i++)
        {
         if(!m_pois[i].active) continue;
         if(m_pois[i].side!=side) continue;
         if(m_pois[i].htfBias!=bias) continue;
         if(price<m_pois[i].lower || price>m_pois[i].upper) continue;

         if(best<0 || m_pois[i].createdTime>bestTime ||
            (m_pois[i].createdTime==bestTime && m_pois[i].id>bestId))
           {
            best     = i;
            bestTime = m_pois[i].createdTime;
            bestId   = m_pois[i].id;
           }
        }

      if(best<0) return(false);
      out = m_pois[best];
      return(true);
     }

   //+---------------------------------------------------------------+
   //| Price has tested and reacted from the POI:                     |
   //|                                                               |
   //|   1. the candle's range ENTERS the zone                        |
   //|         (bar.low <= poi.upper && bar.high >= poi.lower)        |
   //|   2. the candle CLOSES BACK OUTSIDE the zone in the trade      |
   //|      direction:                                               |
   //|         BUY  -> close > poi.upper  (closed above the zone)     |
   //|         SELL -> close < poi.lower  (closed below the zone)     |
   //|                                                               |
   //| A wick that pokes the zone but closes inside it is NOT a       |
   //| reaction (mirrors the "close back" sweep rule, spec §1.3).      |
   //|                                                               |
   //| This is a pure geometric predicate over one closed bar:         |
   //| poi.active is NOT checked here (callers gate on active/bias     |
   //| first) so the function also works for replay/backtest fixtures. |
   //+---------------------------------------------------------------+
   static bool TestedAndReacted(const MqlRates &rates[], const int idx, const SPOI &poi,
                                const ENUM_TRADE_SIDE side)
     {
      if(poi.upper<=poi.lower) return(false);
      if(side!=SIDE_BUY && side!=SIDE_SELL) return(false);

      const int total = ArraySize(rates);
      if(total<=0) return(false);
      if(idx<0 || idx>=total) return(false);

      const MqlRates bar = rates[idx];

      const bool entered = (bar.low<=poi.upper && bar.high>=poi.lower);
      if(!entered) return(false);

      if(side==SIDE_BUY)  return(bar.close>poi.upper);
      return(bar.close<poi.lower);
     }
  };

#endif // SMC_POI_MANAGER_MQH
//+------------------------------------------------------------------+
