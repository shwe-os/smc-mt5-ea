//+------------------------------------------------------------------+
//|                                               HistoricalData.mqh |
//|  Phase 1C - deterministic CLOSED-BAR loading for the replay engine.|
//|                                                                  |
//|  THE REPO SHIPS NO MARKET DATA.                                   |
//|  * CSV mode reads a file the user exported from their own terminal.|
//|  * Tester-history mode reads closed bars from the terminal that is   |
//|    running the replay (CopyRates); it is provided for convenience,   |
//|    but only CSV mode is byte-for-byte reproducible across machines.  |
//|  * Unit tests build SYNTHETIC fixtures and label them as fixtures.   |
//|                                                                  |
//|  CSV FORMAT (exact)                                                |
//|    header line: time,open,high,low,close,tick_volume,spread        |
//|    data lines  : 7 comma-separated fields                          |
//|      time        "YYYY.MM.DD HH:MM" or "YYYY.MM.DD HH:MM:SS"        |
//|                  or "YYYY-MM-DD HH:MM[:SS]" or Unix epoch seconds  |
//|      open/high/low/close   decimal numbers > 0                     |
//|      tick_volume           integer >= 0 (MT5 tick volume proxy)    |
//|      spread                integer >= 0 (points, as exported)      |
//|    Blank lines are ignored; any other structural error rejects the |
//|    WHOLE file and reports the offending line number.               |
//|                                                                  |
//|  CONTRACT: bars are chronological (index 0 = oldest) and always    |
//|  CLOSED. The engine may only see bars whose close time (open time + |
//|  PeriodSeconds(tf)) is <= the simulated time. CReplayBarGuard is    |
//|  the enforcement point and counts any attempt to read a future bar. |
//+------------------------------------------------------------------+
#ifndef SMC_REPLAY_HISTORICALDATA_MQH
#define SMC_REPLAY_HISTORICALDATA_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Replay/ReplayConfig.mqh>

//+------------------------------------------------------------------+
//| Small deterministic string/number helpers                        |
//+------------------------------------------------------------------+
void SMCReplayTrim(string &s)
  {
   StringTrimLeft(s);
   StringTrimRight(s);
  }

bool SMCReplayIsBlank(const string s)
  {
   for(int i=0; i<StringLen(s); i++)
     {
      ushort c=StringGetCharacter(s,i);
      if(c!=' ' && c!='\t' && c!='\r' && c!='\n') return false;
     }
   return true;
  }

bool SMCReplayAllDigits(const string s, const bool allowSign)
  {
   int n=StringLen(s);
   if(n<=0) return false;
   for(int i=0; i<n; i++)
     {
      ushort c=StringGetCharacter(s,i);
      if(allowSign && (c=='-' || c=='+') && i==0) continue;
      if(c<'0' || c>'9') return false;
     }
   return true;
  }

//--- strict decimal parser: rejects empty, embedded spaces, letters, NaN/INF
bool SMCReplayParseDoubleStrict(const string text, double &value)
  {
   value=0.0;
   string s=text;
   SMCReplayTrim(s);
   int n=StringLen(s);
   if(n<=0) return false;
   int digits=0, dots=0;
   for(int i=0; i<n; i++)
     {
      ushort c=StringGetCharacter(s,i);
      if(c=='+' || c=='-')
        {
         if(i!=0) return false;
         continue;
        }
      if(c=='.')
        {
         dots++;
         if(dots>1) return false;
         continue;
        }
      if(c<'0' || c>'9') return false;
      digits++;
     }
   if(digits<=0) return false;
   value=StringToDouble(s);
   if(!MathIsValidNumber(value)) return false;
   return true;
  }

bool SMCReplayParseIntegerStrict(const string text, long &value)
  {
   value=0;
   string s=text;
   SMCReplayTrim(s);
   if(!SMCReplayAllDigits(s,true)) return false;
   value=StringToInteger(s);
   return true;
  }

int SMCReplayDaysInMonth(const int year, const int month)
  {
   if(month<1 || month>12) return 0;
   if(month==2)
     {
      bool leap=((year%4==0 && year%100!=0) || (year%400==0));
      return leap ? 29 : 28;
     }
   if(month==4 || month==6 || month==9 || month==11) return 30;
   return 31;
  }

//+------------------------------------------------------------------+
//| Timestamp parser (the two documented formats).                   |
//|   Returns false + a reason for any malformed / impossible date.   |
//+------------------------------------------------------------------+
bool SMCReplayParseTimestamp(const string text, datetime &value, string &error)
  {
   value=0; error="";
   string s=text;
   SMCReplayTrim(s);
   if(StringLen(s)==0) { error="empty timestamp"; return false; }

   //--- format A: Unix epoch seconds (>= 9 digits keeps "2024" from matching)
   if(SMCReplayAllDigits(s,false))
     {
      if(StringLen(s)<9) { error="timestamp '"+s+"' is neither an ISO date-time nor epoch seconds"; return false; }
      value=(datetime)StringToInteger(s);
      return true;
     }

   //--- format B: ISO "YYYY.MM.DD HH:MM[:SS]" (dash separator also accepted)
   int sp=StringFind(s," ");
   if(sp<=0) { error="timestamp '"+s+"' must be 'YYYY.MM.DD HH:MM' or epoch seconds"; return false; }
   string datePart=StringSubstr(s,0,sp);
   string timePart=StringSubstr(s,sp+1);
   SMCReplayTrim(datePart); SMCReplayTrim(timePart);

   string dparts[];
   ushort dsep=(StringFind(datePart,"-")>=0 ? '-' : '.');
   int dn=StringSplit(datePart,dsep,dparts);
   if(dn!=3) { error="timestamp '"+s+"': date must be YYYY.MM.DD"; return false; }

   long year=0, month=0, day=0;
   if(!SMCReplayParseIntegerStrict(dparts[0],year) || !SMCReplayParseIntegerStrict(dparts[1],month) ||
      !SMCReplayParseIntegerStrict(dparts[2],day))
     { error="timestamp '"+s+"': non-numeric date field"; return false; }

   string tparts[];
   int tn=StringSplit(timePart,':',tparts);
   if(tn!=2 && tn!=3) { error="timestamp '"+s+"': time must be HH:MM or HH:MM:SS"; return false; }
   long hour=0, minute=0, second=0;
   if(!SMCReplayParseIntegerStrict(tparts[0],hour) || !SMCReplayParseIntegerStrict(tparts[1],minute) ||
      (tn==3 && !SMCReplayParseIntegerStrict(tparts[2],second)))
     { error="timestamp '"+s+"': non-numeric time field"; return false; }

   if(year<1970 || year>2100) { error="timestamp '"+s+"': year out of supported range"; return false; }
   if(month<1 || month>12)    { error="timestamp '"+s+"': month out of range"; return false; }
   int dim=SMCReplayDaysInMonth((int)year,(int)month);
   if(day<1 || day>dim)       { error="timestamp '"+s+"': day out of range"; return false; }
   if(hour<0 || hour>23)      { error="timestamp '"+s+"': hour out of range"; return false; }
   if(minute<0 || minute>59)  { error="timestamp '"+s+"': minute out of range"; return false; }
   if(second<0 || second>59)  { error="timestamp '"+s+"': second out of range"; return false; }

   MqlDateTime dt;
   dt.year=(int)year; dt.mon=(int)month; dt.day=(int)day;
   dt.hour=(int)hour; dt.min=(int)minute; dt.sec=(int)second;
   dt.day_of_week=0; dt.day_of_year=0;
   value=StructToTime(dt);
   return true;
  }

//--- number of decimal places in a textual price ("1.10050" -> 5)
int SMCReplayDecimals(const string text)
  {
   int dot=StringFind(text,".");
   if(dot<0) return 0;
   return StringLen(text)-dot-1;
  }

//+------------------------------------------------------------------+
//| CHistoricalData - one symbol / one timeframe of closed bars.     |
//+------------------------------------------------------------------+
class CHistoricalData
  {
private:
   string           m_symbol;
   ENUM_TIMEFRAMES  m_tf;
   int              m_period;
   MqlRates         m_bars[];
   int              m_count;
   datetime         m_first;
   datetime         m_last;
   int              m_digits;
   string           m_sourcePath;
   bool             m_loaded;
   int              m_errorLine;
   bool             m_synthetic;

   void ResetState()
     {
      m_symbol=""; m_tf=PERIOD_CURRENT; m_period=0;
      m_count=0; m_first=0; m_last=0; m_digits=0;
      m_sourcePath=""; m_loaded=false; m_errorLine=0; m_synthetic=false;
      ArrayResize(m_bars,0);
     }

   void AppendBar(const datetime t, const double o, const double h, const double l,
                  const double c, const long tickVolume, const long spread)
     {
      ArrayResize(m_bars,m_count+1,4096);
      m_bars[m_count].time        = t;
      m_bars[m_count].open        = o;
      m_bars[m_count].high        = h;
      m_bars[m_count].low         = l;
      m_bars[m_count].close       = c;
      m_bars[m_count].tick_volume = tickVolume;
      m_bars[m_count].real_volume = 0;
      m_bars[m_count].spread      = (int)spread;
      m_count++;
      m_last=t;
      if(m_count==1) m_first=t;
     }

   static string StripBom(const string line)
     {
      if(StringLen(line)>=3 &&
         StringGetCharacter(line,0)==0xEF &&
         StringGetCharacter(line,1)==0xBB &&
         StringGetCharacter(line,2)==0xBF)
         return StringSubstr(line,3);
      return line;
     }

   static string StripCr(const string line)
     {
      string s=line;
      int n=StringLen(s);
      while(n>0 && (StringGetCharacter(s,n-1)=='\r' || StringGetCharacter(s,n-1)=='\n'))
        {
         s=StringSubstr(s,0,n-1);
         n--;
        }
      return s;
     }

   static void SplitCsv(const string line, string &parts[])
     {
      StringSplit(line,',',parts);
     }

public:
   CHistoricalData() { ResetState(); }

   void Reset() { ResetState(); }

   //--- true when this series was built by a test as a labelled fixture
   bool IsSyntheticFixture() const { return m_synthetic; }
   void MarkSyntheticFixture() { m_synthetic=true; }

   //+---------------------------------------------------------------+
   //| Load a CSV file. Rejects the WHOLE file on the first structural |
   //| error and reports the line number. Never patches data.          |
   //+---------------------------------------------------------------+
   bool LoadCsv(const string symbol, const ENUM_TIMEFRAMES tf, const string path, string &error)
     {
      ResetState();
      error="";
      if(!SMCReplayTimeframeValid(tf))
        {
         error="REPLAY_DATA_INVALID: timeframe is not a known timeframe";
         return false;
        }
      m_symbol=symbol;
      m_tf=tf;
      m_period=::PeriodSeconds(tf);
      m_sourcePath=path;
      if(m_period<=0)
        {
         error="REPLAY_DATA_INVALID: PeriodSeconds() returned 0 for the timeframe";
         return false;
        }

      //--- resolve the file: terminal sandbox first, then the shared Common folder
      int h=FileOpen(path,FILE_READ|FILE_TXT|FILE_ANSI);
      bool usedCommon=false;
      if(h==INVALID_HANDLE)
        {
         h=FileOpen(path,FILE_READ|FILE_TXT|FILE_ANSI|FILE_COMMON);
         usedCommon=true;
        }
      if(h==INVALID_HANDLE)
        {
         error="REPLAY_DATA_MISSING: cannot open '"+path+"' (terminal MQL5/Files or shared Common folder)";
         return false;
        }

      int lineNo=0;
      bool headerOk=false;
      int prevDecimals=0;
      datetime prevTime=0;
      double prevHigh=0.0;

      while(!FileIsEnding(h))
        {
         string line=FileReadString(h);
         lineNo++;
         line=StripCr(line);
         if(lineNo==1) line=StripBom(line);
         if(SMCReplayIsBlank(line)) continue;

         string parts[];
         SplitCsv(line,parts);

         //=== header =================================================
         if(!headerOk)
           {
            if(lineNo!=1)
              {
               error="line "+IntegerToString(lineNo)+": expected the header as the first line";
               FileClose(h); ResetState(); m_errorLine=lineNo; return false;
              }
            if(ArraySize(parts)!=7)
              {
               error="line 1: invalid header (expected 7 columns "
                     "'time,open,high,low,close,tick_volume,spread')";
               FileClose(h); ResetState(); m_errorLine=1; return false;
              }
            string want[7]={"time","open","high","low","close","tick_volume","spread"};
            for(int k=0; k<7; k++)
              {
               string got=parts[k];
               SMCReplayTrim(got);
               StringToLower(got);
               if(got!=want[k])
                 {
                  error="line 1: invalid header column "+IntegerToString(k+1)+
                        " (expected '"+want[k]+"', got '"+got+"')";
                  FileClose(h); ResetState(); m_errorLine=1; return false;
                 }
              }
            headerOk=true;
            continue;
           }

         //=== data row ===============================================
         if(ArraySize(parts)!=7)
           {
            error="line "+IntegerToString(lineNo)+": expected 7 fields, got "+
                  IntegerToString(ArraySize(parts));
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }

         datetime t=0;
         string terr="";
         if(!SMCReplayParseTimestamp(parts[0],t,terr))
           {
            error="line "+IntegerToString(lineNo)+": "+terr;
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }

         double o=0,h1=0,l1=0,c1=0;
         if(!SMCReplayParseDoubleStrict(parts[1],o) ||
            !SMCReplayParseDoubleStrict(parts[2],h1) ||
            !SMCReplayParseDoubleStrict(parts[3],l1) ||
            !SMCReplayParseDoubleStrict(parts[4],c1))
           {
            error="line "+IntegerToString(lineNo)+": open/high/low/close must be decimal numbers";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }
         long tickVolume=0, spread=0;
         if(!SMCReplayParseIntegerStrict(parts[5],tickVolume))
           {
            error="line "+IntegerToString(lineNo)+": tick_volume must be an integer";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }
         if(!SMCReplayParseIntegerStrict(parts[6],spread))
           {
            error="line "+IntegerToString(lineNo)+": spread must be an integer";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }

         //--- chronological integrity (duplicates and out-of-order refused)
         if(m_count>0)
           {
            if(t==prevTime)
              {
               error="line "+IntegerToString(lineNo)+": duplicate timestamp "+
                     TimeToString(t,TIME_DATE|TIME_MINUTES|TIME_SECONDS);
               FileClose(h); ResetState(); m_errorLine=lineNo; return false;
              }
            if(t<prevTime)
              {
               error="line "+IntegerToString(lineNo)+": time is not strictly increasing ("+
                     TimeToString(t,TIME_DATE|TIME_MINUTES|TIME_SECONDS)+" after "+
                     TimeToString(prevTime,TIME_DATE|TIME_MINUTES|TIME_SECONDS)+")";
               FileClose(h); ResetState(); m_errorLine=lineNo; return false;
              }
           }

         //--- OHLC/volume structural integrity
         if(!(h1>=l1))
           {
            error="line "+IntegerToString(lineNo)+": high ("+DoubleToString(h1,8)+
                  ") < low ("+DoubleToString(l1,8)+")";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }
         if(c1>h1)
           {
            error="line "+IntegerToString(lineNo)+": close ("+DoubleToString(c1,8)+
                  ") > high ("+DoubleToString(h1,8)+")";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }
         if(c1<l1)
           {
            error="line "+IntegerToString(lineNo)+": close ("+DoubleToString(c1,8)+
                  ") < low ("+DoubleToString(l1,8)+")";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }
         if(o>h1)
           {
            error="line "+IntegerToString(lineNo)+": open ("+DoubleToString(o,8)+
                  ") > high ("+DoubleToString(h1,8)+")";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }
         if(o<l1)
           {
            error="line "+IntegerToString(lineNo)+": open ("+DoubleToString(o,8)+
                  ") < low ("+DoubleToString(l1,8)+")";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }
         if(!(o>0.0) || !(h1>0.0) || !(l1>0.0) || !(c1>0.0))
           {
            error="line "+IntegerToString(lineNo)+": prices must be > 0";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }
         if(tickVolume<0)
           {
            error="line "+IntegerToString(lineNo)+": tick_volume must be >= 0";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }
         if(spread<0)
           {
            error="line "+IntegerToString(lineNo)+": spread must be >= 0";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }
         if(spread>2147483647)
           {
            error="line "+IntegerToString(lineNo)+": spread exceeds the MqlRates integer range";
            FileClose(h); ResetState(); m_errorLine=lineNo; return false;
           }

         AppendBar(t,o,h1,l1,c1,tickVolume,spread);
         //--- price precision is derived from the FILE TEXT (deterministic)
         int dec=MathMax(SMCReplayDecimals(parts[1]),SMCReplayDecimals(parts[2]));
         dec=MathMax(dec,SMCReplayDecimals(parts[3]));
         dec=MathMax(dec,SMCReplayDecimals(parts[4]));
         if(dec>prevDecimals) prevDecimals=dec;
         prevTime=t;
         prevHigh=h1;
        }

      FileClose(h);

      if(!headerOk)
        {
         error="line 1: file is empty (no header)";
         m_errorLine=1;
         return false;
        }
      if(m_count<=0)
        {
         error="file contains a header but no data rows";
         m_errorLine=lineNo;
         return false;
        }

      m_digits=MathMin(prevDecimals,10);
      if(usedCommon) m_sourcePath=path+" (COMMON)";
      m_loaded=true;
      return true;
     }

   //+---------------------------------------------------------------+
   //| Load CLOSED bars from the terminal via CopyRates().             |
   //| Only bars whose close time has already passed are kept.         |
   //| This mode is convenient, but it is NOT byte-reproducible across |
   //| machines/terminals - use CSV mode for determinism verification. |
   //+---------------------------------------------------------------+
   bool LoadTesterHistory(const string symbol, const ENUM_TIMEFRAMES tf,
                          const datetime from, const datetime to, string &error)
     {
      ResetState();
      error="";
      if(!SMCReplayTimeframeValid(tf))
        {
         error="REPLAY_DATA_INVALID: timeframe is not a known timeframe";
         return false;
        }
      m_symbol=symbol;
      m_tf=tf;
      m_period=::PeriodSeconds(tf);
      m_sourcePath=symbol+" "+SMCReplayTimeframeText(tf)+" (tester history)";

      MqlRates tmp[];
      int n=0;
      if(from!=0 && to!=0) n=CopyRates(symbol,tf,from,to,tmp);
      else                 n=CopyRates(symbol,tf,0,100000,tmp);
      if(n<=0)
        {
         error="REPLAY_DATA_MISSING: CopyRates('"+symbol+"',"+
               SMCReplayTimeframeText(tf)+") returned "+IntegerToString(n)+
               " bars (error "+IntegerToString(GetLastError())+")";
         return false;
        }

      //--- normalise to chronological even if the terminal returned newest-first
      if(n>1 && tmp[0].time>tmp[n-1].time)
        {
         for(int i=0, j=n-1; i<j; i++, j--)
           {
            MqlRates t2=tmp[i]; tmp[i]=tmp[j]; tmp[j]=t2;
           }
        }

      datetime nowServer=TimeCurrent();
      for(int i=0; i<n; i++)
        {
         datetime closeTime=tmp[i].time+(datetime)m_period;
         if(nowServer>0 && closeTime>nowServer) continue;   // forming bar: never used
         if(m_count>0 && tmp[i].time<m_last)
           {
            error="REPLAY_DATA_INVALID: CopyRates() returned non-monotonic bars";
            return false;
           }
         if(m_count>0 && tmp[i].time==m_last) continue;      // defensive de-duplication
         AppendBar(tmp[i].time,tmp[i].open,tmp[i].high,tmp[i].low,tmp[i].close,
                   tmp[i].tick_volume,tmp[i].spread);
         if(m_count==1) m_digits=0;
         m_digits=MathMax(m_digits,(int)SymbolInfoInteger(symbol,SYMBOL_DIGITS));
        }
      if(m_count<=0)
        {
         error="REPLAY_DATA_MISSING: no CLOSED '"+symbol+"' bars returned by CopyRates()";
         return false;
        }
      m_loaded=true;
      return true;
     }

   //--- mandatory accessors -------------------------------------------
   int Count() const { return m_count; }

   bool Bar(const int i, MqlRates &out) const
     {
      if(i<0 || i>=m_count) return false;
      out=m_bars[i];
      return true;
     }

   //--- Bars STRICTLY before `closedBefore`: bar.time + PeriodSeconds(tf) < closedBefore
   int BarsClosedBefore(const datetime closedBefore, MqlRates &out[]) const
     {
      int n=0;
      for(int i=0; i<m_count; i++)
        {
         if(m_bars[i].time+(datetime)m_period >= closedBefore) break;
         n++;
        }
      ArrayResize(out,n);
      for(int i=0; i<n; i++) out[i]=m_bars[i];
      return n;
     }

   datetime FirstTime() const { return m_first; }
   datetime LastTime()  const { return m_last; }

   //--- extensions (documented, used by the engine/tests/exporter) -----
   string          Symbol()       const { return m_symbol; }
   ENUM_TIMEFRAMES Timeframe()    const { return m_tf; }
   int             BarPeriod() const { return m_period; }
   int             PriceDigits()  const { return m_digits; }
   string          SourcePath()   const { return m_sourcePath; }
   bool            Loaded()       const { return m_loaded; }
   int             ErrorLine()    const { return m_errorLine; }

   datetime CloseTime(const int i) const
     {
      if(i<0 || i>=m_count) return 0;
      return m_bars[i].time+(datetime)m_period;
     }
  };

//+------------------------------------------------------------------+
//| CReplayBarGuard - the ONLY way the engine may read bars.         |
//|                                                                  |
//| At simulated time T a bar is visible only when                    |
//|      bar.time + PeriodSeconds(tf) <= T                            |
//| (i.e. the candle has CLOSED). Any read of a bar that closes after |
//| T is REFUSED and counted in FutureAccessAttempts(); the replay    |
//| engine asserts that counter is 0 at the end of a run.             |
//+------------------------------------------------------------------+
class CReplayBarGuard
  {
private:
   CHistoricalData *m_data;
   datetime         m_watermark;
   int              m_futureAttempts;
   int              m_readCalls;
   int              m_refusedReads;

public:
   CReplayBarGuard() { m_data=NULL; m_watermark=0; m_futureAttempts=0; m_readCalls=0; m_refusedReads=0; }

   void Bind(CHistoricalData *data) { m_data=data; }
   void SetWatermark(const datetime t) { m_watermark=t; }
   datetime Watermark() const { return m_watermark; }

   int FutureAccessAttempts() const { return m_futureAttempts; }
   int ReadCalls() const { return m_readCalls; }
   int RefusedReads() const { return m_refusedReads; }

   void ResetCounters() { m_futureAttempts=0; m_readCalls=0; m_refusedReads=0; }

   datetime BarCloseTime(const int i) const
     {
      if(m_data==NULL) return 0;
      return m_data.CloseTime(i);
     }

   //--- single-bar read with the closed-candle guard
   bool ReadBar(const int i, MqlRates &out)
     {
      m_readCalls++;
      if(m_data==NULL) return false;
      if(i<0 || i>=m_data.Count()) return false;
      datetime closeTime=m_data.CloseTime(i);
      if(closeTime>m_watermark)
        {
         m_futureAttempts++;
         m_refusedReads++;
         return false;
        }
      return m_data.Bar(i,out);
     }

   //--- every visible closed bar (chronological). This is the engine's
   //--- primary accessor: it delegates to CHistoricalData::BarsClosedBefore.
   int ReadVisible(MqlRates &out[])
     {
      m_readCalls++;
      if(m_data==NULL) { ArrayResize(out,0); return 0; }
      return m_data.BarsClosedBefore(m_watermark+1,out);
     }
  };

//+------------------------------------------------------------------+
//| CReplayBarAggregator - deterministic aggregation of closed bars   |
//| from the setup timeframe to a higher timeframe (H4 for the bias,  |
//| D1 for previous-day liquidity).                                   |
//|                                                                  |
//| A bucket is only emitted when it is COMPLETE (bucket start +      |
//| toPeriod <= simulated time), so the derived bar never contains     |
//| information from the future. These are DERIVED bars (labelled as   |
//| such in the guide); they are not claimed to be broker H4/D1 data.  |
//+------------------------------------------------------------------+
class CReplayBarAggregator
  {
private:
   ENUM_TIMEFRAMES m_fromTf;
   ENUM_TIMEFRAMES m_toTf;
   int             m_fromPeriod;
   int             m_toPeriod;
   bool            m_inited;
   MqlRates        m_out[];
   int             m_count;
   int             m_cursor;
   bool            m_hasPending;
   long            m_pendingBucket;
   double          m_pOpen,m_pHigh,m_pLow,m_pClose;
   long            m_pTickVolume,m_pRealVolume;
   int             m_pSpread;

   void Finalize()
     {
      if(!m_hasPending) return;
      ArrayResize(m_out,m_count+1);
      m_out[m_count].time        =(datetime)m_pendingBucket;
      m_out[m_count].open        =m_pOpen;
      m_out[m_count].high        =m_pHigh;
      m_out[m_count].low         =m_pLow;
      m_out[m_count].close       =m_pClose;
      m_out[m_count].tick_volume =m_pTickVolume;
      m_out[m_count].real_volume =m_pRealVolume;
      m_out[m_count].spread      =m_pSpread;
      m_count++;
      m_hasPending=false;
     }

public:
   CReplayBarAggregator()
     {
      m_fromTf=PERIOD_CURRENT; m_toTf=PERIOD_CURRENT;
      m_fromPeriod=0; m_toPeriod=0; m_inited=false; m_count=0;
      m_cursor=0; m_hasPending=false; m_pendingBucket=0;
      m_pOpen=0; m_pHigh=0; m_pLow=0; m_pClose=0;
      m_pTickVolume=0; m_pRealVolume=0; m_pSpread=0;
     }

   bool Init(const ENUM_TIMEFRAMES fromTf, const ENUM_TIMEFRAMES toTf)
     {
      m_fromTf=fromTf; m_toTf=toTf;
      m_fromPeriod=::PeriodSeconds(fromTf);
      m_toPeriod=::PeriodSeconds(toTf);
      m_count=0; m_cursor=0; m_hasPending=false;
      ArrayResize(m_out,0);
      m_inited=false;
      if(m_fromPeriod<=0 || m_toPeriod<=0) return false;
      if(m_toPeriod<=m_fromPeriod) return false;             // not a higher timeframe
      if((m_toPeriod%m_fromPeriod)!=0) return false;         // must divide exactly
      m_inited=true;
      return true;
     }

   void Reset()
     {
      m_count=0; m_cursor=0; m_hasPending=false; ArrayResize(m_out,0);
     }

   int Count() const { return m_count; }

   bool Bar(const int i, MqlRates &out) const
     {
      if(i<0 || i>=m_count) return false;
      out=m_out[i];
      return true;
     }

   bool Get(MqlRates &out[]) const
     {
      ArrayResize(out,m_count);
      for(int i=0; i<m_count; i++) out[i]=m_out[i];
      return true;
     }

   //--- consume newly visible source bars; emit only COMPLETE buckets
   int Update(const MqlRates &src[], const int total, const datetime watermark)
     {
      if(!m_inited) return m_count;
      if(total<=m_cursor) return m_count;
      long wm=(long)watermark;

      for(int i=m_cursor; i<total; i++)
        {
         long bucket=((long)src[i].time/(long)m_toPeriod)*(long)m_toPeriod;
         if(bucket+(long)m_toPeriod>wm) break;     // current bucket still forming
         if(!m_hasPending || bucket!=m_pendingBucket)
           {
            Finalize();
            m_hasPending=true;
            m_pendingBucket=bucket;
            m_pOpen=src[i].open; m_pHigh=src[i].high;
            m_pLow=src[i].low;   m_pClose=src[i].close;
            m_pTickVolume=src[i].tick_volume; m_pRealVolume=src[i].real_volume;
            m_pSpread=src[i].spread;
           }
         else
           {
            if(src[i].high>m_pHigh) m_pHigh=src[i].high;
            if(src[i].low<m_pLow)   m_pLow=src[i].low;
            m_pClose=src[i].close;
            m_pTickVolume+=src[i].tick_volume;
            m_pRealVolume+=src[i].real_volume;
           }
         m_cursor=i+1;
        }

      //--- a pending bucket that is already complete can be emitted now
      if(m_hasPending && m_pendingBucket+(long)m_toPeriod<=wm) Finalize();
      return m_count;
     }
  };

#endif // SMC_REPLAY_HISTORICALDATA_MQH
//+------------------------------------------------------------------+
