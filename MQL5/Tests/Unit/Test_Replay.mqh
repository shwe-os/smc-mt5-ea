//+------------------------------------------------------------------+
//|                                                     Test_Replay.mqh |
//|  Phase 1C - unit tests for the deterministic replay engine.       |
//|                                                                  |
//|  EVERYTHING HERE IS BROKER-FREE AND DETERMINISTIC.                |
//|  The bar series are SYNTHETIC FIXTURES built in-memory and written |
//|  to MQL5/Files/SMC/replay/_rp_tests/ as temporary CSV files. They  |
//|  are labelled fixtures - they are NOT market data.                 |
//|                                                                  |
//|  Coverage (RP-001 .. RP-010):                                     |
//|    RP-001 chronological processing order preserved                |
//|    RP-002 same input -> identical fingerprints on two runs        |
//|    RP-003 no future-candle access (guard counter + refusal)       |
//|    RP-004 state persists between bars                             |
//|    RP-005 different symbol timestamps do not break replay         |
//|    RP-006 missing/short history -> clear refusal, no crash        |
//|    RP-007 duplicate bar protection (no-op + reported)             |
//|    RP-008 CSV validation rejects out-of-order/duplicate/bad OHLC  |
//|    RP-009 Type-3 refusal when the volume config is invalid        |
//|    RP-010 exporter writes header + one line per record            |
//+------------------------------------------------------------------+
#ifndef SMC_TESTS_REPLAY_MQH
#define SMC_TESTS_REPLAY_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Replay/SignalExporter.mqh>

//--- fixture folder (temporary; removed by the tests)
#define RP_DIR        "SMC\\replay\\_rp_tests"
#define RP_EXPORT_DIR "SMC\\replay\\_rp_export"
#define RP_EXPORT_DIR2 "SMC\\replay\\_rp_export2"

//+------------------------------------------------------------------+
//| Fixture helpers                                                  |
//+------------------------------------------------------------------+
void RpEnsureDir(const string dir)
  {
   string acc="";
   int n=StringLen(dir);
   int start=0;
   while(start<=n)
     {
      int sep=StringFind(dir,"\\",start);
      string piece=(sep<0 ? StringSubstr(dir,start) : StringSubstr(dir,start,sep-start));
      if(StringLen(piece)>0)
        {
         acc += (StringLen(acc)>0 ? "\\" : "")+piece;
         if(!FolderCreate(acc))
           {
            // already-existing folder is fine; nothing else to do (FileOpen
            // fails later with a precise error if the folder is truly absent)
           }
        }
      if(sep<0) break;
      start=sep+1;
     }
  }

bool RpWriteCsv(const string path, const string &lines[], string &err)
  {
   err="";
   int h=FileOpen(path,FILE_WRITE|FILE_TXT|FILE_ANSI);
   if(h==INVALID_HANDLE)
     {
      err="cannot write fixture '"+path+"' (error "+IntegerToString(GetLastError())+")";
      return false;
     }
   int n=ArraySize(lines);
   for(int i=0; i<n; i++) FileWrite(h,lines[i]);
   FileClose(h);
   return true;
  }

bool RpReadLines(const string path, string &lines[])
  {
   ArrayResize(lines,0);
   int h=FileOpen(path,FILE_READ|FILE_TXT|FILE_ANSI);
   if(h==INVALID_HANDLE) return false;
   int n=0;
   while(!FileIsEnding(h))
     {
      string line=FileReadString(h);
      while(StringLen(line)>0 &&
            (StringGetCharacter(line,StringLen(line)-1)=='\r' ||
             StringGetCharacter(line,StringLen(line)-1)=='\n'))
         line=StringSubstr(line,0,StringLen(line)-1);
      ArrayResize(lines,n+1);
      lines[n]=line;
      n++;
     }
   FileClose(h);
   return true;
  }

void RpDeleteFile(const string path) { if(FileIsExist(path)) FileDelete(path); }

//--- deterministic synthetic series: monotone upward bars (fixture only)
void RpBuildBars(const datetime start, const int count, const int stepSeconds,
                 const double begin, const double driftPerBar, const double wick,
                 const long volume, MqlRates &out[])
  {
   ArrayResize(out,count);
   double p=begin;
   datetime t=start;
   for(int i=0; i<count; i++)
     {
      double o=p;
      double c=p+driftPerBar;
      double h=MathMax(o,c)+wick;
      double l=MathMin(o,c)-wick;
      out[i].time        =t;
      out[i].open        =o;
      out[i].high        =h;
      out[i].low         =l;
      out[i].close       =c;
      out[i].tick_volume =volume;
      out[i].real_volume =0;
      out[i].spread      =2;
      p=c;
      t+=(datetime)stepSeconds;
     }
  }

void RpBarsToLines(const MqlRates &bars[], string &lines[])
  {
   int n=ArraySize(bars);
   ArrayResize(lines,n+1);
   lines[0]="time,open,high,low,close,tick_volume,spread";
   for(int i=0; i<n; i++)
     {
      lines[i+1]=TimeToString(bars[i].time,TIME_DATE|TIME_MINUTES)+","+
                 DoubleToString(bars[i].open,5)+","+
                 DoubleToString(bars[i].high,5)+","+
                 DoubleToString(bars[i].low,5)+","+
                 DoubleToString(bars[i].close,5)+","+
                 IntegerToString(bars[i].tick_volume)+","+
                 IntegerToString(bars[i].spread);
     }
  }

//+---------------------------------------------------------------+
//| Build a labelled synthetic fixture for one symbol.              |
//|   M15 series: m15Count bars from t0+offset.                     |
//|   M1 series : m1Warmup bars BEFORE t0+offset, then all M15 bars  |
//|               expanded to 15 M1 bars each.                      |
//+---------------------------------------------------------------+
bool RpMakeFixture(const string symbol, const datetime t0, const int offsetSeconds,
                   const int m15Count, const int m1Warmup,
                   string &m15Path, string &m1Path, string &err)
  {
   err="";
   RpEnsureDir(RP_DIR);
   m15Path=RP_DIR+"\\"+symbol+"_M15.csv";
   m1Path =RP_DIR+"\\"+symbol+"_M1.csv";

   MqlRates m15[];
   RpBuildBars(t0+(datetime)offsetSeconds,m15Count,900,1.10000,0.00002,0.00001,100,m15);
   m15[0].low=1.10000-0.00001;   // keep the first fixture bar structurally sane
   string l15[];
   RpBarsToLines(m15,l15);
   if(!RpWriteCsv(m15Path,l15,err)) return false;

   datetime m1Start=t0+(datetime)offsetSeconds-(datetime)(m1Warmup*60);
   int m1Count=m1Warmup+m15Count*15;
   MqlRates m1[];
   RpBuildBars(m1Start,m1Count,60,1.09900,0.00002/15.0,0.00001,100,m1);
   string l1[];
   RpBarsToLines(m1,l1);
   if(!RpWriteCsv(m1Path,l1,err)) return false;

   return true;
  }

//--- baseline replay config for the tests (deterministic, local files only)
void RpBaseConfig(SReplayConfig &cfg, const string dir)
  {
   SMCReplayConfigDefaults(cfg);
   cfg.inputDir=dir;
   cfg.outputDir=dir;
   cfg.useCommonFolder=false;
   cfg.writeCommonFolder=false;
   cfg.source=REPLAY_SOURCE_CSV_FILE;
   cfg.setupTf=PERIOD_M15;
   cfg.execTf=PERIOD_M1;
   cfg.biasTf=PERIOD_H4;
   cfg.from=0;
   cfg.to=0;
   cfg.maxBars=0;
   cfg.requireVolumeConfig=true;
   cfg.enableType1=false;
   cfg.enableType2=false;
   cfg.enableType3=true;
   cfg.tickVolumeLookback=20;
   cfg.relativeVolumeThreshold=1.0;
   cfg.minimumVolumeSamples=20;
   cfg.volumeAverageMethod=VOL_AVG_SMA;
   cfg.allowExperimentalEqualityLiquidity=false;
   cfg.minSetupBars=0;
   cfg.minExecBars=0;
  }

void RpSetSymbols(SReplayConfig &cfg, const string s1, const string s2="")
  {
   for(int i=0; i<SMC_REPLAY_MAX_SYMBOLS; i++) cfg.symbols[i]="";
   cfg.symbolCount=1;
   cfg.symbols[0]=s1;
   if(StringLen(s2)>0)
     {
      cfg.symbols[1]=s2;
      cfg.symbolCount=2;
     }
  }

//--- deterministic fixture anchor (never uses the wall clock)
datetime RpDate(const string text)
  {
   datetime t=0; string err="";
   if(SMCReplayParseTimestamp(text,t,err)) return t;
   return 0;
  }

//--- number of tab-separated fields in a TSV line
int RpFieldCount(const string line, const ushort sep)
  {
   string parts[];
   int n=StringSplit(line,sep,parts);
   return n;
  }

//+------------------------------------------------------------------+
//| The test suites                                                  |
//+------------------------------------------------------------------+
void RunReplayTests(CSMCTestRunner &t)
  {
   RpEnsureDir(RP_DIR);

   //=== RP-001 - chronological processing order ====================
   t.Suite("REPLAY / RP-001 chronological order");
     {
      string err="";
      string p15,p1;
      datetime t0=RpDate("2024.01.02 00:00");
      if(t0==0) t0=(datetime)1704153600;
      bool built=RpMakeFixture("RPA",t0,0,60,60,p15,p1,err);
      t.Check(built,"RP-001","synthetic M15/M1 fixture written",err);

      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPA");

      CSMCLogger log;
      log.Init("RP_TEST",LOG_LEVEL_ERROR,false);
      CReplayEngine engine;
      t.Check(engine.Init(cfg,&log),"RP-001","engine initialises",engine.InitError());
      t.CheckInt(engine.ProcessedCount(),0,"RP-001","no bar processed before the first Step");
      t.CheckInt(engine.TimelineCount(),60,"RP-001","merged timeline holds the 60 setup bars");

      int idx=0;
      int n1=engine.Step(idx);
      t.CheckInt(n1,0,"RP-001","first Step processes one bar and emits no signal");
      t.CheckInt(engine.ProcessedCount(),1,"RP-001","exactly one bar processed by the first Step");
      engine.RunToEnd();
      t.CheckInt(engine.ProcessedCount(),60,"RP-001","every timeline bar processed exactly once");

      bool asc=true;
      for(int i=1; i<engine.ProcessedCount(); i++)
         if(engine.ProcessedTime(i)<=engine.ProcessedTime(i-1)) asc=false;
      t.CheckTrue(asc,"RP-001","processed bar times are STRICTLY increasing");
      t.CheckInt(engine.ProcessedCount(),engine.WindowBarCount(0),"RP-001",
                 "processed count equals the simulated setup-bar window");
      t.CheckTrue(engine.ProcessedSymbol(0)=="RPA","RP-001","every processed bar belongs to RPA");
      t.CheckInt(engine.FutureAccessAttempts(),0,"RP-001","no future-bar read attempt during the run");
      t.CheckInt(engine.DuplicateStepRejections(),0,"RP-001","no duplicate step during a normal run");

      RpDeleteFile(p15);
      RpDeleteFile(p1);
     }

   //=== RP-002 - determinism (two independent runs) ================
   t.Suite("REPLAY / RP-002 determinism");
     {
      string err="";
      string p15,p1;
      datetime t0=RpDate("2024.02.01 00:00");
      if(t0==0) t0=(datetime)1706745600;
      bool built=RpMakeFixture("RPA",t0,0,60,60,p15,p1,err);
      t.Check(built,"RP-002","synthetic fixture written",err);

      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPA");
      cfg.enableType1=true;              // add rejection records to the hash input
      cfg.enableType3=true;

      CSMCLogger log;
      log.Init("RP_TEST",LOG_LEVEL_ERROR,false);

      CReplayEngine a; bool okA=a.Init(cfg,&log); a.RunToEnd();
      CReplayEngine b; bool okB=b.Init(cfg,&log); b.RunToEnd();
      t.CheckTrue(okA,"RP-002","first engine initialises");
      t.CheckTrue(okB,"RP-002","second engine initialises");

      t.CheckInt(a.SignalCount(),b.SignalCount(),"RP-002","identical approved-signal count");
      t.CheckInt(a.TransitionCount(),b.TransitionCount(),"RP-002","identical state-transition count");
      t.CheckInt(a.RejectionCount(),b.RejectionCount(),"RP-002","identical rejection count");
      t.Check(a.Summary()==b.Summary(),"RP-002","identical summary text");
      t.Check(CSignalExporter::SignalFingerprint(a)==CSignalExporter::SignalFingerprint(b),
              "RP-002","identical signals fingerprint");
      t.Check(CSignalExporter::TransitionFingerprint(a)==CSignalExporter::TransitionFingerprint(b),
              "RP-002","identical transitions fingerprint");
      t.Check(CSignalExporter::RejectionFingerprint(a)==CSignalExporter::RejectionFingerprint(b),
              "RP-002","identical rejections fingerprint");
      t.Check(CSignalExporter::CompositeFingerprint(a)==CSignalExporter::CompositeFingerprint(b),
              "RP-002","identical composite fingerprint");
      t.Check(StringLen(CSignalExporter::CompositeFingerprint(a))==8,
              "RP-002","fingerprint is an 8-hex-digit FNV-1a value");
      t.CheckInt(a.FutureAccessAttempts(),0,"RP-002","first run made no future-bar read attempt");
      t.CheckInt(b.FutureAccessAttempts(),0,"RP-002","second run made no future-bar read attempt");

      RpDeleteFile(p15);
      RpDeleteFile(p1);
     }

   //=== RP-003 - no future-candle access ===========================
   t.Suite("REPLAY / RP-003 closed-candle guard");
     {
      string err="";
      string p15,p1;
      datetime t0=RpDate("2024.03.01 00:00");
      if(t0==0) t0=(datetime)1709251200;
      bool built=RpMakeFixture("RPA",t0,0,20,60,p15,p1,err);
      t.Check(built,"RP-003","synthetic fixture written",err);

      CHistoricalData data;
      bool loaded=data.LoadCsv("RPA",PERIOD_M15,p15,err);
      t.Check(loaded,"RP-003","fixture loads through the CSV loader",err);
      t.CheckInt(data.Count(),20,"RP-003","fixture row count");

      CReplayBarGuard guard;
      guard.Bind(GetPointer(data));

      datetime wm=data.CloseTime(4);           // bar 4 has just closed
      guard.SetWatermark(wm);
      MqlRates bar;
      t.CheckTrue(guard.ReadBar(4,bar),"RP-003","the bar that closed at T is readable");
      t.CheckFalse(guard.ReadBar(5,bar),"RP-003","a bar that closes AFTER T is REFUSED");
      t.CheckInt(guard.FutureAccessAttempts(),1,"RP-003","the refused future read is counted");
      t.CheckFalse(guard.ReadBar(6,bar),"RP-003","a second future read is refused too");
      t.CheckInt(guard.FutureAccessAttempts(),2,"RP-003","the counter tracks every future read");

      MqlRates visible[];
      int nv=guard.ReadVisible(visible);
      t.CheckInt(nv,5,"RP-003","only the 5 bars closed by T are visible");
      t.CheckTrue(ArraySize(visible)==5,"RP-003","visible array length matches the closed-bar count");

      //--- a full engine run must never attempt a future read
      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPA");
      CSMCLogger log;
      log.Init("RP_TEST",LOG_LEVEL_ERROR,false);
      CReplayEngine engine;
      string ierr="";
      bool okE=engine.Init(cfg,&log);
      if(okE) engine.RunToEnd();
      t.Check(okE,"RP-003","engine initialises for the guard counter test",engine.InitError());
      t.CheckInt(engine.FutureAccessAttempts(),0,"RP-003","engine run reports 0 future-bar read attempts");

      RpDeleteFile(p15);
      RpDeleteFile(p1);
     }

   //=== RP-004 - state persists between bars =======================
   t.Suite("REPLAY / RP-004 state persistence");
     {
      string err="";
      string p15,p1;
      datetime t0=RpDate("2024.04.01 00:00");
      if(t0==0) t0=(datetime)1711929600;
      bool built=RpMakeFixture("RPA",t0,0,40,90,p15,p1,err);
      t.Check(built,"RP-004","synthetic fixture written",err);

      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPA");

      CSMCLogger log;
      log.Init("RP_TEST",LOG_LEVEL_ERROR,false);
      CReplayEngine engine;
      bool okE=engine.Init(cfg,&log);
      t.Check(okE,"RP-004","engine initialises",engine.InitError());

      if(okE)
        {
         int idx=0;
         engine.Step(idx);                         // bar 1
         ENUM_STRATEGY_STATE s1=engine.StrategyState(0,ENTRY_TYPE_3);
         t.CheckTrue(s1==STRAT_HTF_CONTEXT_READY,"RP-004",
                     "Type 3 context state is set up on the first evaluated bar");
         for(int k=0; k<8; k++) engine.Step(idx);   // bars 2..9
         ENUM_STRATEGY_STATE s9=engine.StrategyState(0,ENTRY_TYPE_3);
         t.CheckInt((long)s9,(long)s1,"RP-004",
                    "the setup/context state started at bar 1 is still live at bar 9");
         t.CheckTrue(s9!=STRAT_IDLE,"RP-004","the state never fell back to IDLE between bars");

         int hits=0;
         for(int i=0; i<engine.TransitionCount(); i++)
           {
            string line;
            if(!engine.GetTransition(i,line)) continue;
            if(StringFind(line,"HTF_CONTEXT_READY")>=0) hits++;
           }
         t.CheckInt(hits,1,"RP-004","exactly one IDLE->HTF_CONTEXT_READY transition was recorded");
         t.CheckInt(engine.ProcessedCount(),9,"RP-004","nine bars were replayed");
        }

      RpDeleteFile(p15);
      RpDeleteFile(p1);
     }

   //=== RP-005 - different symbol timestamps =======================
   t.Suite("REPLAY / RP-005 unaligned symbol timestamps");
     {
      string err="";
      string a15,a1,b15,b1;
      datetime t0=RpDate("2024.05.01 00:00");
      if(t0==0) t0=(datetime)1714521600;
      bool builtA=RpMakeFixture("RPA",t0,0,30,60,a15,a1,err);
      t.Check(builtA,"RP-005","symbol A fixture written",err);
      bool builtB=RpMakeFixture("RPB",t0,300,30,60,b15,b1,err);
      t.Check(builtB,"RP-005","symbol B fixture written with a +5 minute offset",err);

      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPA","RPB");

      CSMCLogger log;
      log.Init("RP_TEST",LOG_LEVEL_ERROR,false);
      CReplayEngine engine;
      bool okE=engine.Init(cfg,&log);
      t.Check(okE,"RP-005","engine initialises with two unaligned symbols",engine.InitError());
      t.CheckInt(engine.TimelineCount(),60,"RP-005","the merged timeline holds both symbols (2 x 30 bars)");

      if(okE)
        {
         engine.RunToEnd();
         t.CheckInt(engine.ProcessedCount(),60,"RP-005","all 60 bars from both symbols were replayed");

         bool asc=true;
         for(int i=1; i<engine.ProcessedCount(); i++)
            if(engine.ProcessedTime(i)<=engine.ProcessedTime(i-1)) asc=false;
         t.CheckTrue(asc,"RP-005","global processing order stayed strictly chronological");

         //--- per-symbol order (each symbol's own timestamps ascend)
         datetime lastA=0,lastB=0;
         bool orderA=true,orderB=true;
         for(int i=0; i<engine.ProcessedCount(); i++)
           {
            datetime tt=engine.ProcessedTime(i);
            if(engine.ProcessedSymbol(i)=="RPA")
              {
               if(lastA!=0 && tt<=lastA) orderA=false;
               lastA=tt;
              }
            else
              {
               if(lastB!=0 && tt<=lastB) orderB=false;
               lastB=tt;
              }
           }
         t.CheckTrue(orderA,"RP-005","symbol A bars were processed in their own chronological order");
         t.CheckTrue(orderB,"RP-005","symbol B bars were processed in their own chronological order");

         t.Check(engine.ProcessedSymbol(0)=="RPA" && engine.ProcessedSymbol(1)=="RPB" &&
                 engine.ProcessedSymbol(2)=="RPA","RP-005",
                 "the offset timestamps interleave the two symbols without assuming alignment");
         t.CheckInt(engine.FutureAccessAttempts(),0,"RP-005","no future-bar read attempt with unaligned symbols");
        }

      RpDeleteFile(a15); RpDeleteFile(a1);
      RpDeleteFile(b15); RpDeleteFile(b1);
     }

   //=== RP-006 - missing / short history ===========================
   t.Suite("REPLAY / RP-006 history refusal");
     {
      //--- short history: 10 setup bars, default warm-up requirement is 30
      string err="";
      string p15,p1;
      datetime t0=RpDate("2024.06.01 00:00");
      if(t0==0) t0=(datetime)1717200000;
      bool built=RpMakeFixture("RPA",t0,0,10,60,p15,p1,err);
      t.Check(built,"RP-006","short synthetic fixture written",err);

      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPA");
      cfg.minSetupBars=SMC_REPLAY_DEFAULT_MIN_SETUP_BARS;   // 30

      CSMCLogger log;
      log.Init("RP_TEST",LOG_LEVEL_ERROR,false);
      CReplayEngine engine;
      bool ok=engine.Init(cfg,&log);
      t.CheckFalse(ok,"RP-006","engine REFUSES to start on a too-short setup history");
      t.Check(StringFind(engine.InitError(),"REPLAY_HISTORY_SHORT")>=0,"RP-006",
              "the refusal reason names REPLAY_HISTORY_SHORT",engine.InitError());
      t.Check(StringFind(engine.InitError(),"need 30")>=0,"RP-006",
              "the refusal reason states the warm-up requirement",engine.InitError());
      t.CheckFalse(engine.Inited(),"RP-006","the engine is not partially initialised");

      //--- missing file
      SReplayConfig cfg2;
      RpBaseConfig(cfg2,RP_DIR);
      RpSetSymbols(cfg2,"RP_MISSING");
      CReplayEngine engine2;
      bool ok2=engine2.Init(cfg2,&log);
      t.CheckFalse(ok2,"RP-006","engine refuses a missing CSV");
      t.Check(StringFind(engine2.InitError(),"REPLAY_DATA_MISSING")>=0,"RP-006",
              "the refusal reason names REPLAY_DATA_MISSING",engine2.InitError());

      RpDeleteFile(p15);
      RpDeleteFile(p1);
     }

   //=== RP-007 - duplicate bar protection ==========================
   t.Suite("REPLAY / RP-007 duplicate bar protection");
     {
      string err="";
      string p15,p1;
      datetime t0=RpDate("2024.07.01 00:00");
      if(t0==0) t0=(datetime)1719792000;
      bool built=RpMakeFixture("RPA",t0,0,30,60,p15,p1,err);
      t.Check(built,"RP-007","synthetic fixture written",err);

      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPA");

      CSMCLogger log;
      log.Init("RP_TEST",LOG_LEVEL_ERROR,false);
      CReplayEngine engine;
      bool okE=engine.Init(cfg,&log);
      t.Check(okE,"RP-007","engine initialises",engine.InitError());

      if(okE)
        {
         int idx=0;
         engine.Step(idx);
         int processed=engine.ProcessedCount();
         t.CheckInt(processed,1,"RP-007","the first Step processed one bar");

         //--- feed the SAME bar again (rewind the step index)
         int again=0;
         int sigs=engine.Step(again);
         t.CheckInt(sigs,0,"RP-007","re-feeding the same bar emits no signal");
         t.CheckInt(engine.ProcessedCount(),processed,"RP-007","re-feeding the same bar is a no-op");
         t.CheckInt(engine.DuplicateStepRejections(),1,"RP-007",
                    "the duplicate feed is reported by the engine");
         t.Check(StringFind(engine.Summary(),"duplicateStepRejections=1")>=0,"RP-007",
                 "the duplicate feed appears in the deterministic summary");
         t.CheckInt(engine.DuplicateBarRejections(),0,"RP-007",
                    "no symbol-level duplicate bar occurred in the normal flow");

         //--- continuing forwards still works
         engine.RunToEnd();
         t.CheckInt(engine.ProcessedCount(),30,"RP-007","the rest of the timeline replays normally");
        }

      RpDeleteFile(p15);
      RpDeleteFile(p1);
     }

   //=== RP-008 - CSV validation ====================================
   t.Suite("REPLAY / RP-008 CSV validation");
     {
      RpEnsureDir(RP_DIR);
      string path=RP_DIR+"\\_rp_bad.csv";
      string err="";
      CHistoricalData data;

      //--- 1) out-of-order row (line 4)
      string bad1[];
      ArrayResize(bad1,5);
      bad1[0]="time,open,high,low,close,tick_volume,spread";
      bad1[1]="2024.01.02 09:00,1.10000,1.10050,1.09950,1.10020,100,2";
      bad1[2]="2024.01.02 09:15,1.10020,1.10080,1.09980,1.10050,100,2";
      bad1[3]="2024.01.02 09:05,1.10050,1.10100,1.10000,1.10080,100,2";
      bad1[4]="2024.01.02 09:30,1.10080,1.10120,1.10020,1.10100,100,2";
      t.Check(RpWriteCsv(path,bad1,err),"RP-008","out-of-order fixture written",err);
      bool ok1=data.LoadCsv("RPX",PERIOD_M15,path,err);
      t.CheckFalse(ok1,"RP-008","out-of-order row rejects the WHOLE file");
      t.Check(StringFind(err,"line 4")>=0,"RP-008","the offending line number (4) is reported",err);
      t.Check(StringFind(err,"not strictly increasing")>=0,"RP-008",
              "the out-of-order error is explicit",err);
      t.CheckInt(data.Count(),0,"RP-008","no rows are kept from a rejected file");

      //--- 2) duplicate timestamp (line 3)
      string bad2[];
      ArrayResize(bad2,4);
      bad2[0]="time,open,high,low,close,tick_volume,spread";
      bad2[1]="2024.01.02 09:00,1.10000,1.10050,1.09950,1.10020,100,2";
      bad2[2]="2024.01.02 09:00,1.10020,1.10080,1.09980,1.10050,100,2";
      bad2[3]="2024.01.02 09:15,1.10050,1.10100,1.10000,1.10080,100,2";
      t.Check(RpWriteCsv(path,bad2,err),"RP-008","duplicate-timestamp fixture written",err);
      bool ok2=data.LoadCsv("RPX",PERIOD_M15,path,err);
      t.CheckFalse(ok2,"RP-008","duplicate timestamp rejects the file");
      t.Check(StringFind(err,"line 3")>=0,"RP-008","the duplicate line number (3) is reported",err);
      t.Check(StringFind(err,"duplicate timestamp")>=0,"RP-008","the duplicate error is explicit",err);

      //--- 3) high < low (line 2)
      string bad3[];
      ArrayResize(bad3,3);
      bad3[0]="time,open,high,low,close,tick_volume,spread";
      bad3[1]="2024.01.02 09:00,1.10000,1.09900,1.10050,1.10020,100,2";
      bad3[2]="2024.01.02 09:15,1.10020,1.10080,1.09980,1.10050,100,2";
      t.Check(RpWriteCsv(path,bad3,err),"RP-008","high<low fixture written",err);
      bool ok3=data.LoadCsv("RPX",PERIOD_M15,path,err);
      t.CheckFalse(ok3,"RP-008","high<low rejects the file");
      t.Check(StringFind(err,"line 2")>=0,"RP-008","the high<low line number (2) is reported",err);
      t.Check(StringFind(err,"high")>=0,"RP-008","the high<low error names the field",err);

      //--- 4) close > high (line 3)
      string bad4[];
      ArrayResize(bad4,4);
      bad4[0]="time,open,high,low,close,tick_volume,spread";
      bad4[1]="2024.01.02 09:00,1.10000,1.10050,1.09950,1.10020,100,2";
      bad4[2]="2024.01.02 09:15,1.10020,1.10080,1.09980,1.20000,100,2";
      bad4[3]="2024.01.02 09:30,1.10050,1.10100,1.10000,1.10080,100,2";
      t.Check(RpWriteCsv(path,bad4,err),"RP-008","close>high fixture written",err);
      bool ok4=data.LoadCsv("RPX",PERIOD_M15,path,err);
      t.CheckFalse(ok4,"RP-008","close>high rejects the file");
      t.Check(StringFind(err,"line 3")>=0,"RP-008","the close>high line number (3) is reported",err);
      t.Check(StringFind(err,"close")>=0,"RP-008","the close>high error names the field",err);

      //--- 5) negative tick volume (line 3)
      string bad5[];
      ArrayResize(bad5,4);
      bad5[0]="time,open,high,low,close,tick_volume,spread";
      bad5[1]="2024.01.02 09:00,1.10000,1.10050,1.09950,1.10020,100,2";
      bad5[2]="2024.01.02 09:15,1.10020,1.10080,1.09980,1.10050,-5,2";
      bad5[3]="2024.01.02 09:30,1.10050,1.10100,1.10000,1.10080,100,2";
      t.Check(RpWriteCsv(path,bad5,err),"RP-008","negative-volume fixture written",err);
      bool ok5=data.LoadCsv("RPX",PERIOD_M15,path,err);
      t.CheckFalse(ok5,"RP-008","negative tick_volume rejects the file");
      t.Check(StringFind(err,"line 3")>=0,"RP-008","the negative-volume line number is reported",err);
      t.Check(StringFind(err,"tick_volume")>=0,"RP-008","the negative-volume error names the field",err);

      //--- 6) a VALID file loads (and accepts epoch-second timestamps)
      string good[];
      ArrayResize(good,4);
      good[0]="time,open,high,low,close,tick_volume,spread";
      good[1]="2024.01.02 09:00,1.10000,1.10050,1.09950,1.10020,100,2";
      good[2]="1704186900,1.10020,1.10080,1.09980,1.10050,120,2";
      good[3]="2024.01.02 09:30,1.10050,1.10100,1.10000,1.10080,140,2";
      t.Check(RpWriteCsv(path,good,err),"RP-008","mixed ISO/epoch fixture written",err);
      bool ok6=data.LoadCsv("RPX",PERIOD_M15,path,err);
      t.Check(ok6,"RP-008","a structurally valid file loads (ISO and epoch timestamps)",err);
      t.CheckInt(data.Count(),3,"RP-008","the valid file contributes every row");
      t.CheckTrue(data.FirstTime()<data.LastTime(),"RP-008","loaded bars are chronological");
      RpDeleteFile(path);
     }

   //=== RP-009 - Type-3 volume-configuration refusal ===============
   t.Suite("REPLAY / RP-009 Type-3 volume gate");
     {
      string err="";
      string p15,p1;
      datetime t0=RpDate("2024.08.01 00:00");
      if(t0==0) t0=(datetime)1722470400;
      bool built=RpMakeFixture("RPA",t0,0,30,90,p15,p1,err);
      t.Check(built,"RP-009","synthetic fixture written",err);

      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPA");
      cfg.enableType3=true;
      cfg.tickVolumeLookback=0;              // unset on purpose (spec 1.6)
      cfg.relativeVolumeThreshold=0.0;
      cfg.minimumVolumeSamples=0;

      CSMCLogger log;
      log.Init("RP_TEST",LOG_LEVEL_ERROR,false);
      CReplayEngine engine;
      bool okE=engine.Init(cfg,&log);
      t.Check(okE,"RP-009","engine initialises with an INVALID volume config",engine.InitError());
      t.CheckFalse(engine.VolumeConfigValid(),"RP-009","the engine reports the volume config as invalid");
      t.Check(StringFind(engine.VolumeConfigStatus(),"VOLUME_CONFIGURATION_INVALID")>=0,
              "RP-009","the invalid-volume reason carries the contract code",engine.VolumeConfigStatus());

      if(okE)
        {
         engine.RunToEnd();
         t.CheckInt(engine.SignalCount(),0,"RP-009","Type 3 emits no signal without a valid volume config");
         t.CheckGreater(engine.RejectionCount(),0,"RP-009","Type 3 rejections were recorded");

         int volumeRejections=0, otherType3=0;
         for(int i=0; i<engine.RejectionCount(); i++)
           {
            SSignalRecord r;
            if(!engine.GetRejection(i,r)) continue;
            if(r.entryType!=ENTRY_TYPE_3) continue;
            if(r.rejectReason==REJ_VOLUME_CONFIGURATION_INVALID) volumeRejections++;
            else otherType3++;
           }
         t.CheckInt(volumeRejections,engine.RejectionCount(),"RP-009",
                    "every recorded rejection is VOLUME_CONFIGURATION_INVALID");
         t.CheckInt(otherType3,0,"RP-009","no other Type-3 rejection slipped through");
         t.Check(StringFind(engine.Summary(),"signalsApproved=0")>=0,"RP-009",
                 "the summary reports zero approved signals");
        }

      RpDeleteFile(p15);
      RpDeleteFile(p1);
     }

   //=== RP-010 - exporter ==========================================
   t.Suite("REPLAY / RP-010 exporter");
     {
      string err="";
      string p15,p1;
      datetime t0=RpDate("2024.09.01 00:00");
      if(t0==0) t0=(datetime)1725148800;
      bool built=RpMakeFixture("RPA",t0,0,30,60,p15,p1,err);
      t.Check(built,"RP-010","synthetic fixture written",err);

      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPA");
      cfg.enableType1=true;                  // rejection + transition records for the files

      CSMCLogger log;
      log.Init("RP_TEST",LOG_LEVEL_ERROR,false);
      CReplayEngine engine;
      bool okE=engine.Init(cfg,&log);
      if(okE) engine.RunToEnd();
      t.Check(okE,"RP-010","engine initialises",engine.InitError());

      if(okE)
        {
         RpEnsureDir(RP_EXPORT_DIR);
         RpEnsureDir(RP_EXPORT_DIR2);
         string werr="";
         bool w1=CSignalExporter::WriteAll(engine,RP_EXPORT_DIR,false,werr);
         t.Check(w1,"RP-010","signals/transitions/rejections/summary were written",werr);

         string sigLines[];
         t.CheckTrue(RpReadLines(RP_EXPORT_DIR+"\\signals.tsv",sigLines),"RP-010","signals.tsv is readable");
         t.Check(StringLen(sigLines[0])>0 && sigLines[0]==CSignalExporter::SignalsHeader(),"RP-010",
                 "signals.tsv starts with the contracted header row");
         t.CheckInt(ArraySize(sigLines)-1,engine.SignalCount(),"RP-010",
                    "signals.tsv has exactly one data line per approved signal");

         //--- every emitted signal row has 20 tab-separated fields
         int badRows=0;
         for(int i=1; i<ArraySize(sigLines); i++)
            if(RpFieldCount(sigLines[i],'\t')!=20) badRows++;
         t.CheckInt(badRows,0,"RP-010","every signal row has 20 tab-separated fields");

         string trLines[];
         t.CheckTrue(RpReadLines(RP_EXPORT_DIR+"\\state_transitions.tsv",trLines),"RP-010",
                     "state_transitions.tsv is readable");
         t.Check(trLines[0]==CSignalExporter::TransitionsHeader(),"RP-010",
                 "state_transitions.tsv starts with the contracted header row");
         t.CheckInt(ArraySize(trLines)-1,engine.TransitionCount(),"RP-010",
                    "state_transitions.tsv has one line per state transition");
         int badTr=0;
         for(int i=1; i<ArraySize(trLines); i++)
            if(RpFieldCount(trLines[i],'\t')!=7) badTr++;
         t.CheckInt(badTr,0,"RP-010","every transition row has 7 tab-separated fields");

         string rejLines[];
         t.CheckTrue(RpReadLines(RP_EXPORT_DIR+"\\rejections.tsv",rejLines),"RP-010",
                     "rejections.tsv is readable");
         t.Check(rejLines[0]==CSignalExporter::RejectionsHeader(),"RP-010",
                 "rejections.tsv starts with the contracted header row");
         t.CheckInt(ArraySize(rejLines)-1,engine.RejectionCount(),"RP-010",
                    "rejections.tsv has one line per rejection");
         int badRej=0;
         for(int i=1; i<ArraySize(rejLines); i++)
            if(RpFieldCount(rejLines[i],'\t')!=6) badRej++;
         t.CheckInt(badRej,0,"RP-010","every rejection row has 6 tab-separated fields");

         string sumText="";
         string sumLines[];
         if(RpReadLines(RP_EXPORT_DIR+"\\summary.txt",sumLines))
            for(int i=0; i<ArraySize(sumLines); i++) sumText+=sumLines[i]+"\n";
         t.Check(StringFind(sumText,"fingerprint_composite=")>=0,"RP-010",
                 "summary.txt carries the determinism fingerprint");
         t.Check(StringFind(sumText,"signalsApproved=")>=0,"RP-010","summary.txt carries the counts");
         t.Check(StringFind(sumText,"config=")>=0,"RP-010","summary.txt carries the config");
         t.Check(StringFind(sumText,"determinism_hash_inputs=")>=0,"RP-010",
                 "summary.txt documents the hashed inputs");

         //--- a second export of the same state must be byte-identical
         string werr2="";
         bool w2=CSignalExporter::WriteAll(engine,RP_EXPORT_DIR2,false,werr2);
         t.Check(w2,"RP-010","second export succeeds",werr2);
         string s2[];
         RpReadLines(RP_EXPORT_DIR2+"\\signals.tsv",s2);
         bool identical=(ArraySize(sigLines)==ArraySize(s2));
         if(identical)
            for(int i=0; i<ArraySize(sigLines); i++) if(sigLines[i]!=s2[i]) identical=false;
         t.CheckTrue(identical,"RP-010","two exports of the same engine state are byte-identical");

         //--- free-text sanitising + the 20-column row contract (formatter)
         SSignalRecord r;
         ZeroMemory(r);
         r.signalId=1; r.symbol="RPA"; r.timeframe=PERIOD_M15; r.entryType=ENTRY_TYPE_1;
         r.side=SIDE_BUY; r.htfBias=STRUCT_BULLISH; r.structureId=10; r.poiId=11;
         r.liquidityId=12; r.obId=13; r.sweepConfirmed=true; r.bosConfirmed=true;
         r.chochConfirmed=false; r.fvgValid=true; r.obFresh=true;
         r.state=STRAT_RISK_VALIDATION; r.decision=DECISION_APPROVED;
         r.rejectReason=REJ_NONE; r.time=t0; r.note="tab\there and\nnewline";
         string formatted=CSignalExporter::FormatSignalLineForTest(r);
         t.CheckInt(RpFieldCount(formatted,'\t'),20,"RP-010",
                    "the signal row formatter always emits 20 tab-separated fields");
         t.Check(StringFind(formatted,"\n")<0,"RP-010","newlines in free text are neutralised");

         RpDeleteFile(RP_EXPORT_DIR+"\\signals.tsv");
         RpDeleteFile(RP_EXPORT_DIR+"\\state_transitions.tsv");
         RpDeleteFile(RP_EXPORT_DIR+"\\rejections.tsv");
         RpDeleteFile(RP_EXPORT_DIR+"\\summary.txt");
         RpDeleteFile(RP_EXPORT_DIR2+"\\signals.tsv");
         RpDeleteFile(RP_EXPORT_DIR2+"\\state_transitions.tsv");
         RpDeleteFile(RP_EXPORT_DIR2+"\\rejections.tsv");
         RpDeleteFile(RP_EXPORT_DIR2+"\\summary.txt");
        }

      RpDeleteFile(p15);
      RpDeleteFile(p1);
     }
  }

#endif // SMC_TESTS_REPLAY_MQH
//+------------------------------------------------------------------+
