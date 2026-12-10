//+------------------------------------------------------------------+
//|                                                   MarketData.mqh |
//|  Per-symbol, per-timeframe bar cache with strict readiness and    |
//|  new-bar detection (spec §3, §6).                                 |
//|                                                                  |
//|  Contract: every consumer receives bars in CHRONOLOGICAL order    |
//|  (index 0 = oldest, last = newest) and only CLOSED bars are used  |
//|  for detection. The newest bar (index total-1) may be the forming  |
//|  bar; callers that must not look at an unclosed bar pass           |
//|  total-1 as the limit (see ClosedCount()).                         |
//+------------------------------------------------------------------+
#ifndef SMC_MARKETDATA_MQH
#define SMC_MARKETDATA_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>

//+------------------------------------------------------------------+
//| IMarketDataProvider - closed-bar source seam.                    |
//|                                                                  |
//| PHASE 2 (replay fidelity): the historical replay engine must feed |
//| the PRODUCTION strategy classes (CType1Conservative /             |
//| CType2Scaling / CType3LiquidityHunt) instead of a duplicated      |
//| replay-side port. Those classes read bars through                  |
//| CSymbolMultiTimeframe::ClosedBars(), which was hard-wired to       |
//| CopyRates() (broker data). This interface is the seam:            |
//|                                                                  |
//|   * provider NOT attached (the live runtime, all Phase 1 tests)    |
//|        -> the class keeps EXACTLY its historical behaviour.        |
//|   * provider attached (the replay engine only)                    |
//|        -> ClosedBars()/HistoryReady()/NotReadySlots() are served   |
//|           from a deterministic CSV-backed closed-bar source whose  |
//|           "now" is the simulated replay time.                      |
//|                                                                  |
//| Contract: VisibleCount() returns the number of CLOSED bars that    |
//| are visible at the provider's simulated time T (i.e. every bar     |
//| with bar.time + PeriodSeconds(tf) <= T), or -1 when the provider   |
//| has no series for that symbol/timeframe. VisibleBar() reads one    |
//| of those visible bars (0 = oldest visible). The provider must      |
//| never expose a bar that closes after T - that is the no-look-ahead |
//| invariant the replay engine tests (RP-003).                        |
//+------------------------------------------------------------------+
class IMarketDataProvider
  {
public:
   virtual ~IMarketDataProvider() { }
   virtual bool     IsReplayProvider() { return false; }
   virtual datetime ProviderNow() { return 0; }
   virtual int      VisibleCount(const string symbol, const ENUM_TIMEFRAMES tf) { return -1; }
   virtual bool     VisibleBar(const string symbol, const ENUM_TIMEFRAMES tf,
                               const int index, MqlRates &out) { return false; }
   virtual string   VisibleSource(const string symbol, const ENUM_TIMEFRAMES tf) { return ""; }
  };

class CSymbolTimeframeData
  {
private:
   string           m_symbol;
   ENUM_TIMEFRAMES  m_tf;
   MqlRates         m_bars[];
   int              m_count;
   datetime         m_lastBarTime;
   datetime         m_prevLastBarTime;
   bool             m_ready;
   int              m_lastError;
   int              m_minBars;
   datetime         m_lastSyncAttempt;

   //--- CopyRates returns newest-first on most builds; normalise to chronological.
   static bool NormaliseChronological(MqlRates &arr[], const int n)
     {
      if(n<2) return true;
      if(arr[0].time<=arr[n-1].time) return true;   // already chronological
      for(int i=0, j=n-1; i<j; i++, j--)
        {
         MqlRates tmp=arr[i];
         arr[i]=arr[j];
         arr[j]=tmp;
        }
      return true;
     }

public:
   CSymbolTimeframeData()
     {
      m_symbol=""; m_tf=PERIOD_CURRENT; m_count=0; m_lastBarTime=0;
      m_prevLastBarTime=0; m_ready=false; m_lastError=0; m_minBars=50; m_lastSyncAttempt=0;
     }

   bool Init(const string symbol, const ENUM_TIMEFRAMES tf, const int minBars)
     {
      m_symbol=symbol; m_tf=tf; m_minBars=minBars; m_count=0; m_ready=false;
      m_lastBarTime=0; m_prevLastBarTime=0; m_lastError=0; m_lastSyncAttempt=0;
      ArrayResize(m_bars,0);
      return true;
     }

   string          Symbol() const { return m_symbol; }
   ENUM_TIMEFRAMES Timeframe() const { return m_tf; }
   int             Count() const { return m_count; }
   bool            IsReady() const { return m_ready; }
   int             LastError() const { return m_lastError; }
   datetime        LastBarTime() const { return m_lastBarTime; }

   //--- number of CLOSED bars (excludes the currently forming bar)
   int ClosedCount() const
     {
      if(m_count<=0) return 0;
      // The forming bar is the last element when it is younger than one period.
      if(m_lastBarTime>0 &&
         TimeCurrent()-m_lastBarTime < PeriodSeconds(m_tf))
         return m_count-1;
      return m_count;
     }

   //--- refresh the cache. Returns true when data is usable.
   bool Update(const int want)
     {
      m_lastSyncAttempt=TimeCurrent();
      MqlRates tmp[];
      int n=CopyRates(m_symbol, m_tf, 0, want, tmp);
      if(n<=0)
        {
         m_lastError=GetLastError();
         m_ready=false;
         return false;
        }
      NormaliseChronological(tmp,n);
      ArrayResize(m_bars, n);
      for(int i=0; i<n; i++) m_bars[i]=tmp[i];
      m_prevLastBarTime=m_lastBarTime;
      m_lastBarTime=m_bars[n-1].time;
      m_count=n;
      m_lastError=0;
      m_ready=(n>=m_minBars);
      return m_ready;
     }

   //--- true when the most recent Update() rolled a new bar
   bool IsNewBar() const
     {
      return (m_lastBarTime>0 && m_lastBarTime!=m_prevLastBarTime);
     }

   int  Bars(MqlRates &out[]) const
     {
      ArrayResize(out, m_count);
      for(int i=0; i<m_count; i++) out[i]=m_bars[i];
      return m_count;
     }

   //--- direct read access (no copy) for the detection engines
   bool GetBar(const int i, MqlRates &out) const
     {
      if(i<0 || i>=m_count) return false;
      out=m_bars[i];
      return true;
     }

   //--- a copy of the cache for passing into detectors
   void CopyTo(MqlRates &out[]) const
     {
      ArrayResize(out, m_count);
      for(int i=0; i<m_count; i++) out[i]=m_bars[i];
     }

   datetime BarTime(const int i) const
     {
      if(i<0 || i>=m_count) return 0;
      return m_bars[i].time;
     }
  };

//+------------------------------------------------------------------+
//| Multi-timeframe container for ONE symbol                         |
//+------------------------------------------------------------------+
class CSymbolMultiTimeframe
  {
private:
   string                 m_symbol;
   CSymbolTimeframeData   m_tf[TF_SLOT_COUNT];
   bool                   m_blacklisted;
   string                 m_blacklistReason;
   int                    m_wantBars[TF_SLOT_COUNT];
   IMarketDataProvider   *m_provider;          // NULL = live broker path (default)
   int                    m_minBars[TF_SLOT_COUNT];

public:
   CSymbolMultiTimeframe()
     {
      m_symbol=""; m_blacklisted=false; m_blacklistReason=""; m_provider=NULL;
      for(int i=0; i<TF_SLOT_COUNT; i++) { m_wantBars[i]=200; m_minBars[i]=30; }
      // Deeper history is needed on the higher timeframes.
      m_wantBars[TF_SLOT_W1]=120;
      m_wantBars[TF_SLOT_D1]=250;
      m_wantBars[TF_SLOT_H4]=400;
      m_wantBars[TF_SLOT_H1]=400;
      m_wantBars[TF_SLOT_M15]=600;
      m_wantBars[TF_SLOT_M5]=600;
      m_wantBars[TF_SLOT_M1]=900;
     }

   //--- PHASE 2 seam: attach a deterministic closed-bar provider (replay only).
   void AttachProvider(IMarketDataProvider *provider) { m_provider=provider; }
   bool UsesProvider() { return (m_provider!=NULL && m_provider.IsReplayProvider()); }
   IMarketDataProvider* Provider() { return m_provider; }

   bool Init(const string symbol)
     {
      m_symbol=symbol;
      m_blacklisted=false; m_blacklistReason="";
      bool ok=true;
      for(int i=0; i<TF_SLOT_COUNT; i++)
        {
         if(!m_tf[i].Init(symbol, SMC_TF_SLOT_PERIOD[i], 30)) ok=false;
        }
      return ok;
     }

   string Symbol() const { return m_symbol; }

   bool  IsBlacklisted() const { return m_blacklisted; }
   string BlacklistReason() const { return m_blacklistReason; }
   void  Blacklist(const string reason) { m_blacklisted=true; m_blacklistReason=reason; }
   void  Unblacklist() { m_blacklisted=false; m_blacklistReason=""; }

   CSymbolTimeframeData* Slot(const int slot)
     {
      if(slot<0 || slot>=TF_SLOT_COUNT) return NULL;
      return GetPointer(m_tf[slot]);
     }

   CSymbolTimeframeData* ByPeriod(const ENUM_TIMEFRAMES tf)
     {
      int s=SMCPeriodToSlot(tf);
      return (s<0) ? NULL : GetPointer(m_tf[s]);
     }

   //--- refresh every timeframe; returns true when ALL are ready
   bool UpdateAll()
     {
      if(UsesProvider()) return HistoryReady();
      bool all=true;
      for(int i=0; i<TF_SLOT_COUNT; i++)
        {
         if(!m_tf[i].Update(m_wantBars[i])) all=false;
        }
      return all;
     }

   bool UpdateSlot(const int slot)
     {
      if(slot<0 || slot>=TF_SLOT_COUNT) return false;
      if(UsesProvider()) return (m_provider.VisibleCount(m_symbol,SMC_TF_SLOT_PERIOD[slot])>=m_minBars[slot]);
      return m_tf[slot].Update(m_wantBars[slot]);
     }

   //--- cheap new-bar check (poll raw bar times) -------------------
   bool IsNewBarOn(const ENUM_TIMEFRAMES tf)
     {
      if(UsesProvider()) return false;   // the replay engine drives bar delivery explicitly
      int s=SMCPeriodToSlot(tf);
      if(s<0) return false;
      return m_tf[s].IsNewBar();
     }

   //--- closed-bar array for a timeframe (for detectors) -----------
   int ClosedBars(const ENUM_TIMEFRAMES tf, MqlRates &out[])
     {
      int s=SMCPeriodToSlot(tf);
      if(s<0) { ArrayResize(out,0); return 0; }

      //--- PHASE 2: served from the deterministic replay provider when attached.
      //    The same "last N bars" cap the live cache applies is applied here, so
      //    the production strategies see the same history depth as live.
      if(UsesProvider())
        {
         int vis=m_provider.VisibleCount(m_symbol,tf);
         if(vis<0) { ArrayResize(out,0); return 0; }
         int take=MathMin(vis,m_wantBars[s]);
         if(take<=0) { ArrayResize(out,0); return 0; }
         ArrayResize(out,take);
         int start=vis-take;
         for(int i=0; i<take; i++)
            if(!m_provider.VisibleBar(m_symbol,tf,start+i,out[i]))
              { ArrayResize(out,i); return i; }
         return take;
        }

      if(s<0) { ArrayResize(out,0); return 0; }
      int closed=m_tf[s].ClosedCount();
      if(closed<=0) { ArrayResize(out,0); return 0; }
      MqlRates full[];
      m_tf[s].CopyTo(full);
      ArrayResize(out, closed);
      for(int i=0; i<closed; i++) out[i]=full[i];
      return closed;
     }

   bool HistoryReady()
     {
      if(UsesProvider())
        {
         for(int i=0; i<TF_SLOT_COUNT; i++)
            if(m_provider.VisibleCount(m_symbol,SMC_TF_SLOT_PERIOD[i])<m_minBars[i]) return false;
         return true;
        }
      for(int i=0; i<TF_SLOT_COUNT; i++)
         if(!m_tf[i].IsReady()) return false;
      return true;
     }

   string NotReadySlots()
     {
      string r="";
      if(UsesProvider())
        {
         for(int i=0; i<TF_SLOT_COUNT; i++)
           {
            int vis=m_provider.VisibleCount(m_symbol,SMC_TF_SLOT_PERIOD[i]);
            if(vis<m_minBars[i])
               r += (r=="" ? "" : ",") + SMCSlotName(i)+"("+IntegerToString(vis)+")";
           }
         return r;
        }
      for(int i=0; i<TF_SLOT_COUNT; i++)
         if(!m_tf[i].IsReady())
            r += (r=="" ? "" : ",") + SMCSlotName(i) + "("+IntegerToString(m_tf[i].Count())+")";
      return r;
     }
  };

#endif // SMC_MARKETDATA_MQH
//+------------------------------------------------------------------+
