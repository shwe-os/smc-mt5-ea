//+------------------------------------------------------------------+
//|                                          ReplayMarketData.mqh    |
//|  Phase 2C - deterministic CLOSED-BAR provider for the historical  |
//|  replay engine.                                                   |
//|                                                                  |
//|  This is the seam that lets the replay engine drive the REAL       |
//|  production strategy classes (CType1Conservative / CType2Scaling / |
//|  CType3LiquidityHunt) instead of a duplicated replay-side port:    |
//|  CSymbolMultiTimeframe::ClosedBars() is served from here when the  |
//|  engine attaches this provider.                                    |
//|                                                                  |
//|  * REAL BROKER SERIES: <SYMBOL>_<TF>.csv loaded for the setup,     |
//|    execution, bias (H4) and D1 timeframes when the files exist.    |
//|  * DERIVED SERIES (explicitly labelled DERIVED): any other slot    |
//|    (H1 from M15, M5 from M1, W1 from D1) and H4/D1 only when the   |
//|    real broker file is absent.                                     |
//|  * NO LOOK-AHEAD: a bar is visible only when                     |
//|        bar.time + PeriodSeconds(tf) <= simulated time T           |
//|    The provider never returns a bar that closes after T.          |
//+------------------------------------------------------------------+
#ifndef SMC_REPLAY_MARKETDATA_MQH
#define SMC_REPLAY_MARKETDATA_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Market/MarketData.mqh>
#include <SMC/Replay/ReplayConfig.mqh>
#include <SMC/Replay/HistoricalData.mqh>

#define SMC_RP_MAX_SERIES  (SMC_REPLAY_MAX_SYMBOLS*TF_SLOT_COUNT)
#define SMC_RP_MAX_DERIVED (SMC_REPLAY_MAX_SYMBOLS*TF_SLOT_COUNT)

//+------------------------------------------------------------------+
//| A derived higher-timeframe series (deterministic aggregation).     |
//+------------------------------------------------------------------+
class CReplayDerivedSeries
  {
public:
   MqlRates  bars[];
   int       count;
   int       period;
   bool      built;
   string    parent;
   string    label;

   CReplayDerivedSeries() { count=0; period=0; built=false; parent=""; label=""; }

   void Reset()
     {
      count=0; period=0; built=false; parent=""; label="";
      ArrayResize(bars,0);
     }
  };

//+------------------------------------------------------------------+
//| CReplayDataProvider                                              |
//+------------------------------------------------------------------+
class CReplayDataProvider : public IMarketDataProvider
  {
private:
   CHistoricalData      m_real[SMC_RP_MAX_SERIES];
   bool                 m_hasReal[SMC_RP_MAX_SERIES];
   CReplayDerivedSeries m_derived[SMC_RP_MAX_DERIVED];
   string               m_symbols[SMC_REPLAY_MAX_SYMBOLS];
   int                  m_futureAttempts;
   int                  m_symbolCount;
   datetime             m_now;
   string               m_notes[];
   int                  m_noteCount;

   int SeriesIndex(const int si, const int slot) const { return si*TF_SLOT_COUNT+slot; }
   int DerivedIndex(const int si, const int slot) const { return si*TF_SLOT_COUNT+slot; }



   void Note(const string s)
     {
      ArrayResize(m_notes,m_noteCount+1);
      m_notes[m_noteCount]=s;
      m_noteCount++;
     }

   //--- count of bars of a real series that CLOSED by `now`
   static int ClosedCountOf(CHistoricalData &d, const datetime now)
     {
      int lo=0, hi=d.Count();
      while(lo<hi)
        {
         int mid=(lo+hi)/2;
         if(d.CloseTime(mid)<=now) lo=mid+1; else hi=mid;
        }
      return lo;
     }

   static int ClosedCountOfDerived(CReplayDerivedSeries &d, const datetime now)
     {
      int lo=0, hi=d.count;
      while(lo<hi)
        {
         int mid=(lo+hi)/2;
         datetime close=d.bars[mid].time+(datetime)d.period;
         if(close<=now) lo=mid+1; else hi=mid;
        }
      return lo;
     }

   //+---------------------------------------------------------------+
   //| Deterministic aggregation of a chronological source series.    |
   //| Buckets are aligned to the epoch grid (or to Monday 00:00 for  |
   //| the weekly series). Incomplete trailing buckets are harmless:  |
   //| their close time lies beyond the data and the visibility gate  |
   //| never exposes them before they close.                          |
   //+---------------------------------------------------------------+
   static void AggregateBars(const MqlRates &src[], const int n, const int targetPeriod,
                             const bool weeklyMonday, MqlRates &out[], int &outCount)
     {
      outCount=0;
      ArrayResize(out,0);
      if(n<=0 || targetPeriod<=0) return;

      long curBucket=0; bool pending=false;
      MqlRates cur;
      ZeroMemory(cur);

      for(int i=0; i<n; i++)
        {
         long bucket=0;
         if(weeklyMonday)
           {
            MqlDateTime s;
            TimeToStruct(src[i].time,s);
            int dow=s.day_of_week;                 // 0=Sunday..6=Saturday
            int daysFromMonday=(dow+6)%7;          // Monday=0
            bucket=(long)src[i].time-(long)daysFromMonday*86400L;
           }
         else
            bucket=((long)src[i].time/(long)targetPeriod)*(long)targetPeriod;

         if(!pending || bucket!=curBucket)
           {
            if(pending)
              {
               ArrayResize(out,outCount+1,4096);
               out[outCount]=cur;
               outCount++;
              }
            pending=true;
            curBucket=bucket;
            ZeroMemory(cur);
            cur.time=(datetime)bucket;
            cur.open=src[i].open;
            cur.high=src[i].high;
            cur.low=src[i].low;
            cur.close=src[i].close;
            cur.tick_volume=src[i].tick_volume;
            cur.real_volume=src[i].real_volume;
            cur.spread=src[i].spread;
           }
         else
           {
            if(src[i].high>cur.high) cur.high=src[i].high;
            if(src[i].low<cur.low)   cur.low=src[i].low;
            cur.close=src[i].close;
            cur.tick_volume+=src[i].tick_volume;
            cur.real_volume+=src[i].real_volume;
           }
        }
      if(pending)
        {
         ArrayResize(out,outCount+1,4096);
         out[outCount]=cur;
         outCount++;
        }
     }

   bool LoadRealSlot(const int si, const string label, const int slot,
                     const string dir, const bool optional,
                     string &error, string &warning)
     {
      error=""; warning="";
      string tfText=SMCReplayTimeframeText(SMC_TF_SLOT_PERIOD[slot]);
      string path=(StringLen(dir)>0 ? dir+"\\" : "")+label+"_"+tfText+".csv";
      string err="";
      CHistoricalData tmp;
      if(!tmp.LoadCsv(label,SMC_TF_SLOT_PERIOD[slot],path,err))
        {
         if(optional && StringFind(err,"REPLAY_DATA_MISSING")==0)
           {
            warning="optional real "+tfText+" series absent ('"+path+"'); a DERIVED series is used";
            return false;
           }
         error="REPLAY_DATA_INVALID: "+tfText+" series: "+err;
         return false;
        }
      int idx=SeriesIndex(si,slot);
      m_real[idx]=tmp;
      m_hasReal[idx]=true;
      Note("real "+label+" "+tfText+" bars="+IntegerToString(tmp.Count())+
           " source="+tmp.SourcePath());
      return true;
     }

   //--- copy a source (real or derived) into a plain array for aggregation
   int SourceBars(const int si, const int slot, MqlRates &out[]) const
     {
      int idx=SeriesIndex(si,slot);
      if(m_hasReal[idx])
        {
         int n=m_real[idx].Count();
         ArrayResize(out,n);
         for(int i=0; i<n; i++) m_real[idx].Bar(i,out[i]);
         return n;
        }
      //--- a DERIVED parent is a valid aggregation source too (e.g. W1 from a
      //    derived D1 when the broker D1 file is absent)
      int di=DerivedIndex(si,slot);
      if(m_derived[di].built)
        {
         int n=m_derived[di].count;
         ArrayResize(out,n);
         for(int i=0; i<n; i++) out[i]=m_derived[di].bars[i];
         return n;
        }
      return 0;
     }

   bool BuildDerivedSlot(const int si, const string label, const int slot, const int parentSlot)
     {
      MqlRates src[];

      int n=SourceBars(si,parentSlot,src);
      if(n<=0) return false;
      MqlRates agg[];
      int na=0;
      int targetPeriod=(int)PeriodSeconds(SMC_TF_SLOT_PERIOD[slot]);
      AggregateBars(src,n,targetPeriod,(slot==TF_SLOT_W1),agg,na);
      if(na<=0) return false;
      int di=DerivedIndex(si,slot);
      m_derived[di].Reset();

      m_derived[di].count=na;
      m_derived[di].period=targetPeriod;
      m_derived[di].built=true;
      m_derived[di].parent=SMCReplayTimeframeText(SMC_TF_SLOT_PERIOD[parentSlot]);
      m_derived[di].label=label+" "+SMCReplayTimeframeText(SMC_TF_SLOT_PERIOD[slot])+" (DERIVED from "+m_derived[di].parent+")";
      ArrayResize(m_derived[di].bars,na);
      for(int i=0; i<na; i++) m_derived[di].bars[i]=agg[i];
      Note("DERIVED "+label+" "+SMCReplayTimeframeText(SMC_TF_SLOT_PERIOD[slot])+
           " bars="+IntegerToString(na)+" from "+m_derived[di].parent);
      return true;
     }

public:
   CReplayDataProvider()
     {
      m_symbolCount=0; m_now=0; m_noteCount=0; m_futureAttempts=0;
      for(int i=0; i<SMC_RP_MAX_SERIES; i++) m_hasReal[i]=false;
      ArrayResize(m_notes,0);
     }

   void Reset()
     {
      m_symbolCount=0; m_now=0; m_noteCount=0; m_futureAttempts=0;
      ArrayResize(m_notes,0);
      for(int i=0; i<SMC_RP_MAX_SERIES; i++)
        {
         m_hasReal[i]=false;
         m_real[i].Reset();
        }
      for(int i=0; i<SMC_RP_MAX_DERIVED; i++) m_derived[i].Reset();
     }

   void SetNow(const datetime t) { m_now=t; }
   datetime ProviderNow() { return m_now; }
   bool IsReplayProvider() { return true; }
   int  NoteCount() const { return m_noteCount; }
   string NoteAt(const int i) const { return (i>=0 && i<m_noteCount) ? m_notes[i] : ""; }

   //+---------------------------------------------------------------+
   //| Load every series of one symbol.                              |
   //|  required: setupTf and execTf REAL CSV files                    |
   //|  optional: biasTf and D1 REAL CSV files (else DERIVED)          |
   //+---------------------------------------------------------------+
   bool LoadSymbol(const int si, const string label, const SReplayConfig &cfg,
                   string &error)
     {
      error="";
      if(si<0 || si>=SMC_REPLAY_MAX_SYMBOLS) { error="symbol index out of range"; return false; }
      m_symbols[si]=label;
      string dir=SMCReplayNormalizeDir(cfg.inputDir);
      string err="", warn="";

      int setupSlot=SMCPeriodToSlot(cfg.setupTf);
      int execSlot =SMCPeriodToSlot(cfg.execTf);
      int biasSlot =SMCPeriodToSlot(cfg.biasTf);

      //--- mandatory real series
      if(!LoadRealSlot(si,label,setupSlot,dir,false,err,warn))
        { error="setup series: "+err; return false; }
      if(!LoadRealSlot(si,label,execSlot,dir,false,err,warn))
        { error="execution series: "+err; return false; }

      //--- optional real higher timeframes (Phase 2C)
      if(cfg.useRealHtf)
        {
         if(biasSlot!=setupSlot && biasSlot!=execSlot)
            LoadRealSlot(si,label,biasSlot,dir,true,err,warn);
         int d1Slot=SMCPeriodToSlot(PERIOD_D1);
         if(d1Slot!=setupSlot && d1Slot!=execSlot && d1Slot!=biasSlot)
            LoadRealSlot(si,label,d1Slot,dir,true,err,warn);
        }

      //--- derived fallbacks, built in dependency order
      //    D1 (if not real) from the setup timeframe
      int d1Slot=SMCPeriodToSlot(PERIOD_D1);
      if(!m_hasReal[SeriesIndex(si,d1Slot)])
         BuildDerivedSlot(si,label,d1Slot,setupSlot);
      //    H4 (if not real) from the setup timeframe
      if(biasSlot==TF_SLOT_H4 && !m_hasReal[SeriesIndex(si,biasSlot)])
         BuildDerivedSlot(si,label,biasSlot,setupSlot);
      //    H1 from M15, M5 from M1
      if(!m_hasReal[SeriesIndex(si,TF_SLOT_H1)])
         BuildDerivedSlot(si,label,TF_SLOT_H1,setupSlot);
      if(!m_hasReal[SeriesIndex(si,TF_SLOT_M5)])
         BuildDerivedSlot(si,label,TF_SLOT_M5,execSlot);
      //    W1 from D1 (real or derived)
      if(!m_hasReal[SeriesIndex(si,TF_SLOT_W1)])
        {
         MqlRates d1[];
         int nd1=SourceBars(si,d1Slot,d1);
         if(nd1>0)
           {
            MqlRates agg[];
            int na=0;
            AggregateBars(d1,nd1,(int)PeriodSeconds(PERIOD_W1),true,agg,na);
            if(na>0)
              {
               int di=DerivedIndex(si,TF_SLOT_W1);
               m_derived[di].Reset();
               m_derived[di].count=na;
               m_derived[di].period=(int)PeriodSeconds(PERIOD_W1);
               m_derived[di].built=true;
               m_derived[di].parent="D1";
               m_derived[di].label=label+" W1 (DERIVED from D1)";
               ArrayResize(m_derived[di].bars,na);
               for(int i=0; i<na; i++) m_derived[di].bars[i]=agg[i];
               Note("DERIVED "+label+" W1 bars="+IntegerToString(na)+" from D1");
              }
           }
        }

      m_symbolCount=MathMax(m_symbolCount,si+1);
      return true;
     }

      //+---------------------------------------------------------------+
   //| IMarketDataProvider implementation                             |
   //+---------------------------------------------------------------+
   int VisibleCount(const string symbol, const ENUM_TIMEFRAMES tf)
     {
      int si=SymbolIndex(symbol);
      if(si<0) return -1;
      int slot=SMCPeriodToSlot(tf);
      if(slot<0) return -1;
      int idx=SeriesIndex(si,slot);
      if(m_hasReal[idx]) return ClosedCountOf(m_real[idx],m_now);
      int di=DerivedIndex(si,slot);
      if(m_derived[di].built) return ClosedCountOfDerived(m_derived[di],m_now);
      return -1;

     }

   bool VisibleBar(const string symbol, const ENUM_TIMEFRAMES tf, const int index, MqlRates &out)
     {
      int si=SymbolIndex(symbol);
      if(si<0) return false;
      int slot=SMCPeriodToSlot(tf);
      if(slot<0) return false;
      int idx=SeriesIndex(si,slot);
      if(m_hasReal[idx])
        {
         if(index<0 || index>=m_real[idx].Count()) return false;
         return m_real[idx].Bar(index,out);
        }
      int di=DerivedIndex(si,slot);
      if(!m_derived[di].built) return false;
      if(index<0 || index>=m_derived[di].count) return false;
      out=m_derived[di].bars[index];
      return true;

     }

   string VisibleSource(const string symbol, const ENUM_TIMEFRAMES tf)
     {
      int si=SymbolIndex(symbol);
      if(si<0) return "";
      int slot=SMCPeriodToSlot(tf);
      if(slot<0) return "";
      int idx=SeriesIndex(si,slot);
      if(m_hasReal[idx]) return m_real[idx].SourcePath();
      int di=DerivedIndex(si,slot);
      if(m_derived[di].built) return m_derived[di].label;
      return "";

     }

   //--- raw (non-watermarked) series access for the engine's window/timeline build.
   //    These are the FULL loaded series; the replay engine uses them only to plan
   //    the simulated window, never to feed a strategy (strategies read through
   //    ClosedBars/Visible*, which enforce the closed-bar watermark).
   int SeriesCount(const string symbol, const ENUM_TIMEFRAMES tf) const
     {
      int si=SymbolIndex(symbol);
      if(si<0) return -1;
      int slot=SMCPeriodToSlot(tf);
      if(slot<0) return -1;
      int idx=si*TF_SLOT_COUNT+slot;
      return (m_hasReal[idx] ? m_real[idx].Count() : -1);
     }

   bool SeriesBar(const string symbol, const ENUM_TIMEFRAMES tf, const int index, MqlRates &out) const
     {
      int si=SymbolIndex(symbol);
      if(si<0) return false;
      int slot=SMCPeriodToSlot(tf);
      if(slot<0) return false;
      int idx=si*TF_SLOT_COUNT+slot;
      if(!m_hasReal[idx]) return false;
      return m_real[idx].Bar(index,out);
     }

   datetime SeriesFirst(const string symbol, const ENUM_TIMEFRAMES tf) const
     {
      int si=SymbolIndex(symbol);
      if(si<0) return 0;
      int slot=SMCPeriodToSlot(tf);
      if(slot<0) return 0;
      int idx=si*TF_SLOT_COUNT+slot;
      return (m_hasReal[idx] ? m_real[idx].FirstTime() : 0);
     }

   datetime SeriesLast(const string symbol, const ENUM_TIMEFRAMES tf) const
     {
      int si=SymbolIndex(symbol);
      if(si<0) return 0;
      int slot=SMCPeriodToSlot(tf);
      if(slot<0) return 0;
      int idx=si*TF_SLOT_COUNT+slot;
      return (m_hasReal[idx] ? m_real[idx].LastTime() : 0);
     }

   int SeriesDigits(const string symbol, const ENUM_TIMEFRAMES tf) const
     {
      int si=SymbolIndex(symbol);
      if(si<0) return 0;
      int slot=SMCPeriodToSlot(tf);
      if(slot<0) return 0;
      int idx=si*TF_SLOT_COUNT+slot;
      return (m_hasReal[idx] ? m_real[idx].PriceDigits() : 0);
     }

   int FutureAccessAttempts() const { return m_futureAttempts; }
   void ResetFutureAccessAttempts() { m_futureAttempts=0; }
   int SymbolIndex(const string symbol) const
     {
      for(int i=0; i<m_symbolCount; i++)
         if(m_symbols[i]==symbol) return i;
      return -1;
     }

   bool HasRealSeries(const string symbol, const ENUM_TIMEFRAMES tf) const
     {
      int si=SymbolIndex(symbol);
      if(si<0) return false;
      int slot=SMCPeriodToSlot(tf);
      if(slot<0) return false;
      return m_hasReal[si*TF_SLOT_COUNT+slot];
     }

   string SeriesSourceText(const string symbol, const ENUM_TIMEFRAMES tf)
     {
      string src=VisibleSource(symbol,tf);
      return (StringLen(src)>0 ? src : "NONE");
     }

   //--- last visible bar open time of a timeframe (evidence chain helper)
   datetime LastVisibleTime(const string symbol, const ENUM_TIMEFRAMES tf)
     {
      int c=VisibleCount(symbol,tf);
      if(c<=0) return 0;
      MqlRates r;
      if(!VisibleBar(symbol,tf,c-1,r)) return 0;
      return r.time;
     }
  };

#endif // SMC_REPLAY_MARKETDATA_MQH
