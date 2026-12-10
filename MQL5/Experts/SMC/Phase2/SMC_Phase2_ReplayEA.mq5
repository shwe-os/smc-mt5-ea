//+------------------------------------------------------------------+
//| SMC_Phase2_ReplayEA.mq5                                          |
//|                                                                  |
//| PHASE 2D/2E driver - runs the PRODUCTION-PATH replay engine over  |
//| the REAL broker history exported in Phase 2A.                     |
//|                                                                  |
//| * Evaluates the real Type 1 and Type 2 strategy classes            |
//|   (Type 3 is DISABLED for Phase 2 by design).                      |
//| * DST-aware London/New York session gate on ENTRIES only, using    |
//|   the measured broker server clock (Exness-MT5Trial7 server clock  |
//|   = UTC; measured server_gmt_offset_minutes=0 in December, and the  |
//|   intraday grid shift observed in the data is the US-DST market     |
//|   session shift, not a broker clock change -> BROKER_DST_NONE).     |
//| * Real broker H4/D1 candles are used when the CSVs are present.     |
//| * Analysis only: no orders, no fills, no profitability claim.       |
//|                                                                     |
//| All settings are fixed here on purpose (deterministic artefact);     |
//| they are echoed in the run report / summary.txt.                    |
//+------------------------------------------------------------------+
#property copyright "SMC Multi-Symbol EA - Phase 2"
#property version   "1.00"
#property strict

#include <SMC/Replay/SignalExporterProduction.mqh>

#define P2_REPORT_FILE "smc_phase2_replay_report.txt"
#define P2_FROM        "2026.06.10 00:00"
#define P2_TO          "2026.12.10 00:00"

//--- set to true to run the full-cadence equivalence verification
input bool   InpFullCadenceRun = false;   // verification mode (see PHASE2_METHODOLOGY)
input bool   InpRearmTerminal  = true;    // PHASE 3 D1 fix: re-arm terminal machines (production parity)
input bool   InpVerboseProgress = false;  // log replay progress every 2000 setup bars
input string InpRunName        = "A_faithful"; // artefact subfolder under SMC\phase2
input string InpFrom           = P2_FROM;
input string InpTo             = P2_TO;
input string InpSymbolsCsv     = "XAUUSD,EURUSD";
input string InpInputDir       = "SMC\\replay";   // CSV folder (allows a frozen OOS data set)
//--- PHASE 4 research layer (analysis only; no orders)
input bool   InpLifecycle      = false;   // simulate the theoretical campaign lifecycle
input int    InpHorizonBars    = 1440;    // theoretical resolution horizon (M1 bars)
input bool   InpType2Diag      = false;   // write the per-rejection Type 2 evidence table

bool WriteTextBoth(const string filename, const string text)
  {
   bool ok=true;
   for(int pass=0; pass<2; pass++)
     {
      int flags=FILE_WRITE|FILE_TXT|FILE_ANSI|(pass==1 ? FILE_COMMON : 0);
      int h=FileOpen(filename,flags);
      if(h==INVALID_HANDLE) { ok=false; continue; }
      string lines[];
      int n=StringSplit(text,'\n',lines);
      if(n<=0) { ArrayResize(lines,1); lines[0]=text; }
      for(int i=0; i<n; i++) FileWrite(h,lines[i]);
      FileClose(h);
     }
   return ok;
  }

int OnInit()
  {
   Print("=== SMC PHASE 2 REPLAY START (analysis only; no orders) ===");

   SReplayConfig cfg;
   SMCReplayConfigDefaults(cfg);

   cfg.symbolCount=0;
   {
    string syms[];
    int ns=StringSplit(InpSymbolsCsv,(ushort)',',syms);
    for(int i=0; i<ns && i<SMC_REPLAY_MAX_SYMBOLS; i++)
      {
       string s=syms[i];
       StringTrimLeft(s);
       StringTrimRight(s);
       if(StringLen(s)==0) continue;
       cfg.symbols[cfg.symbolCount]=s;
       cfg.symbolCount++;
      }
   }
   cfg.setupTf=PERIOD_M15;
   cfg.execTf =PERIOD_M1;
   cfg.biasTf =PERIOD_H4;
   cfg.from=StringToTime(InpFrom);
   cfg.to  =StringToTime(InpTo);
   cfg.source=REPLAY_SOURCE_CSV_FILE;
   cfg.inputDir=InpInputDir;
   cfg.outputDir="SMC\\phase2\\"+InpRunName;
   cfg.useCommonFolder=true;
   cfg.writeCommonFolder=true;
   cfg.maxBars=0;
   cfg.requireVolumeConfig=false;   // Type 3 disabled -> the volume config is irrelevant

   //--- strategy enablement per Phase 2: Type 1 and Type 2 only
   cfg.enableType1=true;
   cfg.enableType2=true;
   cfg.enableType3=false;

   //--- confirmed mechanical engineering parameters (unchanged defaults)
   cfg.obExpiryBars=200;
   cfg.setupMaxAgeBars=50;
   cfg.maxBarsForRetest=10;
   cfg.fvgMaxAgeBars=200;
   cfg.inducementEqualityTolerancePoints=2.0;
   cfg.allowExperimentalEqualityLiquidity=false;
   cfg.riskPercent=DEFAULT_CAMPAIGN_RISK_PERCENT;

   cfg.minSetupBars=30;
   cfg.minExecBars=30;

   //--- Phase 2C fidelity
   cfg.useRealHtf=true;
   cfg.useSessionGate=true;
   cfg.brokerGmtOffsetMinutes=0;              // measured: server clock = UTC
   cfg.brokerDstPolicy=BROKER_DST_NONE;       // server clock follows no DST
   cfg.londonStartHour=8;  cfg.londonStartMinute=0;  cfg.londonEndHour=16; cfg.londonEndMinute=30;
   cfg.nyStartHour=8;      cfg.nyStartMinute=30;     cfg.nyEndHour=17;     cfg.nyEndMinute=0;
   cfg.fullCadence=InpFullCadenceRun;
   cfg.recordEvidence=true;
   //--- PHASE 3 (D1): the re-arm rule is now shared with the live runtime
   cfg.rearmAfterTerminalState=InpRearmTerminal;
   cfg.verboseProgress=InpVerboseProgress;
   cfg.simulateCampaignLifecycle=InpLifecycle;
   cfg.campaignHorizonBars=InpHorizonBars;
   cfg.type2Diagnostics=InpType2Diag;

   string reportFile="smc_phase2_replay_report_"+InpRunName+".txt";

   string report="# SMC PHASE 2 REPLAY REPORT\n";
   report += "mode="+string(MQLInfoInteger(MQL_TESTER) ? "STRATEGY_TESTER" : "CHART")+"\n";
   report += "engine=PRODUCTION (real Type1/Type2 strategy classes, not the Phase 1C port)\n";
   report += "fullCadence="+(cfg.fullCadence?"true":"false")+"\n";
   report += "runName="+InpRunName+"\n";
   report += "rearmAfterTerminalState="+(cfg.rearmAfterTerminalState?"true":"false")+"\n";
   report += "simulateCampaignLifecycle="+(cfg.simulateCampaignLifecycle?"true":"false")+"\n";
   report += "campaignHorizonBars="+IntegerToString(cfg.campaignHorizonBars)+"\n";
   report += "type2Diagnostics="+(cfg.type2Diagnostics?"true":"false")+"\n";
   report += "config="+SMCReplayConfigDescribe(cfg)+"\n";

   bool ok=false;
   string runError="";
   int outSignals=0, outTransitions=0, outRejections=0;
   int outFuture=0, outEvals=0, outSessionRej=0;

   CSMCLogger log;
   log.Init("SMC_PHASE2",LOG_LEVEL_ERROR,false);   // no log file: determinism

   CReplayProductionEngine engine;
   if(!engine.Init(cfg,&log))
      runError=engine.InitError();
   else
     {
      engine.RunToEnd();
      string err="";
      bool wroteLocal=CSignalExporterProduction::WriteAll(engine,cfg.outputDir,false,err);
      string localErr=err;
      bool wroteCommon=true;
      string commonErr="";
      if(cfg.writeCommonFolder)
         wroteCommon=CSignalExporterProduction::WriteAll(engine,cfg.outputDir,true,commonErr);

      report += engine.Summary();
      report += "\n# FINGERPRINTS (FNV-1a-32 over emitted data lines)\n";
      report += "fingerprint_signals="+CSignalExporterProduction::SignalFingerprint(engine)+"\n";
      report += "fingerprint_transitions="+CSignalExporterProduction::TransitionFingerprint(engine)+"\n";
      report += "fingerprint_rejections="+CSignalExporterProduction::RejectionFingerprint(engine)+"\n";
      report += "fingerprint_composite="+CSignalExporterProduction::CompositeFingerprint(engine)+"\n";
      report += "futureBarReadAttempts="+IntegerToString(engine.FutureAccessAttempts())+"\n";
      report += "# OUTPUTS\n";
      report += "signals.tsv rows="+IntegerToString(engine.SignalCount())+"\n";
      report += "state_transitions.tsv rows="+IntegerToString(engine.TransitionCount())+"\n";
      report += "rejections.tsv rows="+IntegerToString(engine.RejectionCount())+"\n";
      report += "evaluations="+IntegerToString(engine.EvalCount())+"\n";
      report += "sessionRejections="+IntegerToString(engine.SessionRejectionCount())+"\n";
      report += "write_local="+string(wroteLocal?"OK":"FAILED")+(wroteLocal?"":" ("+localErr+")")+"\n";
      report += "write_common="+string(cfg.writeCommonFolder?(wroteCommon?"OK":"FAILED"):"SKIPPED")+
                ((!wroteCommon && commonErr!="") ? " ("+commonErr+")" : "")+"\n";

      outSignals=engine.SignalCount();
      outTransitions=engine.TransitionCount();
      outRejections=engine.RejectionCount();
      outFuture=engine.FutureAccessAttempts();
      outEvals=engine.EvalCount();
      outSessionRej=engine.SessionRejectionCount();
      ok=(wroteLocal && (wroteCommon || !cfg.writeCommonFolder));
      if(!ok) runError="artefact export failed: "+localErr+" / "+commonErr;
     }

   report += "result="+string(ok?"RUN_OK":"RUN_FAILED")+"\n";
   if(!ok) report += "reason="+runError+"\n";

   bool wroteReport=WriteTextBoth(reportFile,report);

   Print("=== SMC PHASE 2 REPLAY END: result=",(ok?"RUN_OK":"RUN_FAILED"),
         " signals=",IntegerToString(outSignals),
         " transitions=",IntegerToString(outTransitions),
         " rejections=",IntegerToString(outRejections),
         " evaluations=",IntegerToString(outEvals),
         " sessionRejections=",IntegerToString(outSessionRej),
         " futureBarReads=",IntegerToString(outFuture),
         " report=",reportFile,
         " reportWritten=",(wroteReport?"yes":"no")," ===");
   if(!ok) Print("SMC PHASE 2: ",runError);
   Print("SMC PHASE 2 REPORT:\n",report);

   if(MQLInfoInteger(MQL_TESTER)>0) return(INIT_FAILED);
   return(INIT_SUCCEEDED);
  }

void OnTick() { }
void OnDeinit(const int reason) { }
//+------------------------------------------------------------------+
