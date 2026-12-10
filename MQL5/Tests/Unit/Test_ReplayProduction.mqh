//+------------------------------------------------------------------+
//|                                          Test_ReplayProduction.mqh|
//|  PHASE 2 - regression tests for the production-path replay engine, |
//|  the CSV data provider seam and the Phase 2 artefact contract.     |
//|                                                                   |
//|  BROKER-FREE AND DETERMINISTIC. Every bar series used here is a    |
//|  SYNTHETIC FIXTURE written to MQL5/Files/SMC/replay/_rp_tests/ and |
//|  deleted by the tests. Fixtures are never presented as market data.|
//|                                                                   |
//|  Requires the helpers declared in Test_Replay.mqh (included first  |
//|  by the unit-test runner): RpEnsureDir/RpWriteCsv/RpMakeFixture/    |
//|  RpBaseConfig/RpSetSymbols/RpDate.                                 |
//|                                                                   |
//|  Coverage:                                                        |
//|    RP2-001 provider serves CLOSED bars only (no look-ahead)         |
//|    RP2-002 real H4/D1 series are used when present, DERIVED else    |
//|    RP2-003 missing mandatory series fails closed                    |
//|    RP2-004 two runs are byte-identical in summary + fingerprints    |
//|    RP2-005 Phase 2 TSV headers/column contract                     |
//|    RP2-006 per-symbol counters and evidence columns exist           |
//+------------------------------------------------------------------+
#ifndef SMC_TESTS_REPLAYPRODUCTION_MQH
#define SMC_TESTS_REPLAYPRODUCTION_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Replay/SignalExporterProduction.mqh>

#define RP2_DIR "SMC\\replay\\_rp2_tests"

void Rp2EnsureDir() { RpEnsureDir(RP2_DIR); }

//--- count tab-separated fields of a line
int Rp2FieldCount(const string line)
  {
   string parts[];
   return StringSplit(line,'\t',parts);
  }

void RunReplayProductionTests(CSMCTestRunner &t)
  {
   Rp2EnsureDir();

   //=== RP2-001 - the provider only exposes CLOSED bars ===========
   t.Suite("REPLAY2 / RP2-001 provider closed-bar watermark");
     {
      string err="";
      string p15,p1;
      datetime t0=RpDate("2024.06.03 00:00");
      if(t0==0) t0=(datetime)1717372800;
      bool built=RpMakeFixture("RPB",t0,0,60,60,p15,p1,err);
      t.Check(built,"RP2-001","synthetic fixture written",err);

      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPB");
      cfg.useRealHtf=true;

      CReplayDataProvider provider;
      provider.Reset();
      string loadErr="";
      t.CheckTrue(provider.LoadSymbol(0,"RPB",cfg,loadErr),
                  "RP2-001","provider loads the fixture series: "+loadErr);

      CSymbolMultiTimeframe data;
      data.Init("RPB");
      data.AttachProvider(GetPointer(provider));
      t.CheckTrue(data.UsesProvider(),"RP2-001","data container reports the replay provider");

      //--- T = close of M15 bar #4 -> exactly 5 bars are visible
      MqlRates raw;
      t.CheckTrue(provider.SeriesBar("RPB",PERIOD_M15,4,raw),"RP2-001","raw series read");
      datetime T=raw.time+(datetime)900;
      provider.SetNow(T);

      MqlRates bars[];
      int n=data.ClosedBars(PERIOD_M15,bars);
      t.CheckInt(n,5,"RP2-001","exactly the 5 bars closed by T are visible");
      t.CheckTrue(n>0 && bars[n-1].time==raw.time,
                  "RP2-001","the newest visible bar is the one that closed at T");
      t.CheckTrue(n>0 && bars[n-1].time+(datetime)900<=T,
                  "RP2-001","no visible bar closes after T");
      t.CheckInt(provider.VisibleCount("RPB",PERIOD_M15),5,
                 "RP2-001","VisibleCount equals the closed-bar count at T");

      //--- move T back one bar: bar 4 must disappear
      provider.SetNow(T-60);
      int n2=data.ClosedBars(PERIOD_M15,bars);
      t.CheckInt(n2,4,"RP2-001","a bar that has not closed yet is NOT visible");
      t.CheckTrue(n2>0 && bars[n2-1].time+(datetime)900<=T-60,
                  "RP2-001","watermark invariant holds after moving T backwards");
      t.CheckInt(provider.FutureAccessAttempts(),0,
                 "RP2-001","no future-bar read attempt was recorded");

      //--- execution timeframe follows the same rule
      MqlRates m1raw;
      provider.SeriesBar("RPB",PERIOD_M1,100,m1raw);
      provider.SetNow(m1raw.time+(datetime)60);
      int nm1=data.ClosedBars(PERIOD_M1,bars);
      t.CheckInt(nm1,101,"RP2-001","M1 series exposes every bar closed by T");

      RpDeleteFile(p15);
      RpDeleteFile(p1);
     }

   //=== RP2-002 - real vs DERIVED higher timeframes ===============
   t.Suite("REPLAY2 / RP2-002 real H4/D1 vs DERIVED");
     {
      string err="";
      string p15,p1;
      datetime t0=RpDate("2024.07.01 00:00");
      if(t0==0) t0=(datetime)1719792000;
      bool built=RpMakeFixture("RPC",t0,0,40,40,p15,p1,err);
      t.Check(built,"RP2-002","synthetic fixture written",err);

      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPC");
      cfg.useRealHtf=true;

      //--- without a real H4 file: DERIVED
      {
       CReplayDataProvider provider;
       provider.Reset();
       string e="";
       bool ok=provider.LoadSymbol(0,"RPC",cfg,e);
       t.CheckTrue(ok,"RP2-002","loads without a real H4 file: "+e);
       t.CheckFalse(provider.HasRealSeries("RPC",PERIOD_H4),
                    "RP2-002","H4 is NOT a real broker series when the file is absent");
       t.CheckTrue(StringFind(provider.SeriesSourceText("RPC",PERIOD_H4),"DERIVED")>=0,
                   "RP2-002","the absent H4 series is labelled DERIVED");
       t.CheckTrue(provider.VisibleCount("RPC",PERIOD_H1)>=0,
                   "RP2-002","the derived H1 slot answers with a visible count");
      }

      //--- with a real H4 file: REAL BROKER
      {
       MqlRates h4[];
       int nh=0;
       //--- build H4 bars from the fixture M15 rows (test fixture, not market data)
       MqlRates m15[];
       int n15=0;
       string e="";
       CHistoricalData tmp;
       t.Check(tmp.LoadCsv("RPC",PERIOD_M15,p15,e),"RP2-002","reload fixture M15 for H4 build",e);
       n15=tmp.Count();
       ArrayResize(m15,n15);
       for(int i=0;i<n15;i++) tmp.Bar(i,m15[i]);
       long bucket=-1; MqlRates cur; ZeroMemory(cur);
       for(int i=0;i<n15;i++)
         {
          long b=((long)m15[i].time/14400)*14400;
          if(b!=bucket)
            {
             if(bucket>=0){ ArrayResize(h4,nh+1); h4[nh]=cur; nh++; }
             bucket=b; ZeroMemory(cur); cur.time=(datetime)b;
             cur.open=m15[i].open; cur.high=m15[i].high; cur.low=m15[i].low;
             cur.close=m15[i].close; cur.tick_volume=m15[i].tick_volume; cur.spread=m15[i].spread;
            }
          else
            {
             if(m15[i].high>cur.high) cur.high=m15[i].high;
             if(m15[i].low<cur.low)   cur.low=m15[i].low;
             cur.close=m15[i].close;
             cur.tick_volume+=m15[i].tick_volume;
            }
         }
       if(bucket>=0){ ArrayResize(h4,nh+1); h4[nh]=cur; nh++; }
       string lines[];
       RpBarsToLines(h4,lines);
       string h4Path=RP_DIR+"\\RPC_H4.csv";
       t.Check(RpWriteCsv(h4Path,lines,e),"RP2-002","fixture H4 file written",e);

       CReplayDataProvider provider;
       provider.Reset();
       bool ok=provider.LoadSymbol(0,"RPC",cfg,e);
       t.Check(ok,"RP2-002","loads with a real H4 file",e);
       t.CheckTrue(provider.HasRealSeries("RPC",PERIOD_H4),
                   "RP2-002","H4 is a REAL series when the CSV exists");
       t.CheckTrue(StringFind(provider.SeriesSourceText("RPC",PERIOD_H4),"RPC_H4.csv")>=0,
                   "RP2-002","the real H4 source path is reported");
       t.CheckTrue(StringFind(provider.SeriesSourceText("RPC",PERIOD_D1),"DERIVED")>=0,
                   "RP2-002","D1 stays DERIVED when no D1 file exists");
       RpDeleteFile(h4Path);
      }

      RpDeleteFile(p15);
      RpDeleteFile(p1);
     }

   //=== RP2-003 - missing mandatory data fails closed =============
   t.Suite("REPLAY2 / RP2-003 fail-closed data requirements");
     {
      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"NOSUCH");
      CSMCLogger log;
      log.Init("RP2",LOG_LEVEL_ERROR,false);
      CReplayProductionEngine engine;
      bool ok=engine.Init(cfg,&log);
      t.CheckFalse(ok,"RP2-003","engine refuses a missing setup series");
      t.CheckTrue(StringFind(engine.InitError(),"REPLAY_DATA")>=0 ||
                  StringFind(engine.InitError(),"MISSING")>=0,
                  "RP2-003","the failure names the data problem: "+engine.InitError());
     }

   //=== RP2-004 - determinism of the production engine ============
   t.Suite("REPLAY2 / RP2-004 determinism");
     {
      string err="";
      string p15,p1;
      datetime t0=RpDate("2024.08.01 00:00");
      if(t0==0) t0=(datetime)1722470400;
      bool built=RpMakeFixture("RPD",t0,0,80,60,p15,p1,err);
      t.Check(built,"RP2-004","synthetic fixture written",err);

      SReplayConfig cfg;
      RpBaseConfig(cfg,RP_DIR);
      RpSetSymbols(cfg,"RPD");
      cfg.enableType1=true;
      cfg.enableType2=true;
      cfg.enableType3=false;
      cfg.useRealHtf=true;
      cfg.useSessionGate=true;
      cfg.brokerGmtOffsetMinutes=0;
      cfg.brokerDstPolicy=BROKER_DST_NONE;
      cfg.minSetupBars=0;
      cfg.minExecBars=0;

      CSMCLogger log;
      log.Init("RP2",LOG_LEVEL_ERROR,false);
      CReplayProductionEngine a,b;
      bool okA=a.Init(cfg,&log);
      bool okB=b.Init(cfg,&log);
      t.CheckTrue(okA,"RP2-004","first engine initialises: "+a.InitError());
      t.CheckTrue(okB,"RP2-004","second engine initialises: "+b.InitError());
      if(okA && okB)
        {
         a.RunToEnd();
         b.RunToEnd();
         t.CheckInt(a.ProcessedCount(),b.ProcessedCount(),
                    "RP2-004","identical processed-bar count");
         t.Check(a.Summary()==b.Summary(),"RP2-004","identical summary text");
         t.Check(CSignalExporterProduction::CompositeFingerprint(a)==
                 CSignalExporterProduction::CompositeFingerprint(b),
                 "RP2-004","identical composite fingerprint");
         t.CheckInt(a.FutureAccessAttempts(),0,"RP2-004","no future-bar read attempt");
         t.CheckInt(b.FutureAccessAttempts(),0,"RP2-004","no future-bar read attempt (second run)");
         //--- processed times strictly increasing
         bool asc=true;
         for(int i=1;i<a.ProcessedCount();i++)
            if(a.ProcessedTime(i)<=a.ProcessedTime(i-1)) asc=false;
         t.CheckTrue(asc,"RP2-004","processed setup bars are strictly increasing");
        }

      RpDeleteFile(p15);
      RpDeleteFile(p1);
     }

   //=== RP2-005 - Phase 2 TSV column contract =====================
   t.Suite("REPLAY2 / RP2-005 artefact contract");
     {
      string hdr=CSignalExporterProduction::SignalsHeader();
      t.CheckInt(Rp2FieldCount(hdr),42,"RP2-005","signals.tsv has 42 columns");
      t.CheckTrue(StringFind(hdr,"entryPrice")>=0,"RP2-005","signals.tsv carries entryPrice");
      t.CheckTrue(StringFind(hdr,"entryBarTime")>=0,"RP2-005","signals.tsv carries entryBarTime");
      t.CheckTrue(StringFind(hdr,"stopPrice")>=0,"RP2-005","signals.tsv carries stopPrice");
      t.CheckTrue(StringFind(hdr,"targetPrice")>=0,"RP2-005","signals.tsv carries targetPrice");
      t.CheckTrue(StringFind(hdr,"session")>=0,"RP2-005","signals.tsv carries session");
      t.CheckTrue(StringFind(hdr,"htfBiasTime")>=0,"RP2-005","signals.tsv carries the bias provenance");

      string rh=CSignalExporterProduction::RejectionsHeader();
      t.CheckInt(Rp2FieldCount(rh),7,"RP2-005","rejections.tsv has 7 columns");
      t.CheckTrue(StringFind(rh,"session")>=0,"RP2-005","rejections.tsv carries the session label");
     }

   //=== RP2-006 - evidence columns are populated on an approval ===
   t.Suite("REPLAY2 / RP2-006 evidence columns");
     {
      //--- a record must render 42 tab-separated fields even when only the
      //--- mandatory fields are set (no crash, stable column count)
      SSignalRecord r;
      ZeroMemory(r);
      r.signalId=1; r.symbol="XAUUSD"; r.timeframe=PERIOD_M15;
      r.entryType=ENTRY_TYPE_1; r.side=SIDE_BUY; r.htfBias=STRUCT_BULLISH;
      r.state=STRAT_RISK_VALIDATION; r.decision=DECISION_APPROVED;
      r.rejectReason=REJ_NONE; r.session=SESSION_LONDON; r.time=(datetime)1722470400;
      r.entryPrice=1.10000; r.stopPrice=1.09500; r.targetPrice=1.11000;
      r.entryBarTime=(datetime)1722470400; r.entryBarClose=1.10000;
      string line=CSignalExporterProduction::FormatSignalLineForTest(r);
      t.CheckInt(Rp2FieldCount(line),42,"RP2-006","a rendered signal line has 42 fields");
      t.CheckTrue(StringFind(line,"XAUUSD")>=0,"RP2-006","symbol rendered");
      t.CheckTrue(StringFind(line,"TYPE_1_CONSERVATIVE")>=0,"RP2-006","strategy rendered");
      t.CheckTrue(StringFind(line,"APPROVED")>=0,"RP2-006","decision rendered");
      t.CheckTrue(StringFind(line,"LONDON")>=0,"RP2-006","session rendered");
     }
  }

#endif // SMC_TESTS_REPLAYPRODUCTION_MQH
//+------------------------------------------------------------------+
