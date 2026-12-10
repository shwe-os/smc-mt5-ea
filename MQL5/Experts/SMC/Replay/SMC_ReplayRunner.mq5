//+------------------------------------------------------------------+
//|                                              SMC_ReplayRunner.mq5 |
//|  Phase 1C - executable driver for the historical bar replay engine.|
//|                                                                  |
//|  WHAT THIS EA DOES (analysis only; it NEVER sends an order)        |
//|    1. builds an SReplayConfig from its inputs (or from             |
//|       MQL5/Files/SMC/replay/replay.ini),                          |
//|    2. loads the closed-bar CSVs (or tester history),               |
//|    3. runs CReplayEngine::RunToEnd(),                              |
//|    4. exports signals.tsv / state_transitions.tsv /                |
//|       rejections.tsv / summary.txt (with the determinism hash),    |
//|    5. writes a report to the shared COMMON files folder and        |
//|       returns INIT_FAILED so a tester run stops immediately        |
//|       (the same trick the unit-test runner uses).                  |
//|                                                                  |
//|  RUN IN THE STRATEGY TESTER (offline, Model=3):                    |
//|    tools/mql_run_tester.sh 'SMC\\Replay\\SMC_ReplayRunner'          |
//|        smc_replay_report.txt 300 EURUSD M15 3                      |
//|    The CSV fixtures must exist in                              |
//|      <prefix>/drive_c/users/<user>/AppData/Roaming/MetaQuotes/    |
//|      Terminal/Common/Files/SMC/replay/                            |
//|    (see Documentation/PHASE1_REPLAY_GUIDE.md).                     |
//|                                                                  |
//|  RUN MANUALLY FROM A CHART:                                        |
//|    attach the EA, set InpHaltAfterReplay=false, InpSource=         |
//|    REPLAY_SOURCE_TESTER_HISTORY (or point InpInputDir at your own  |
//|    CSVs). The outputs land in MQL5/Files/SMC/replay/.              |
//+------------------------------------------------------------------+
#property copyright "SMC Multi-Symbol EA"
#property version   "1.00"
#property strict

#include <SMC/Replay/SignalExporter.mqh>
#include <SMC/Replay/SignalExporterProduction.mqh>

//--- report file (picked up by tools/mql_run_tester.sh from Common/Files)
#define SMC_REPLAY_REPORT_DEFAULT "smc_replay_report.txt"

//--- inputs ---------------------------------------------------------
input bool                InpUseIniFile      = false;                    // read the replay config from replay.ini
input string              InpIniFile         = "SMC\\replay\\replay.ini"; // ini path (MQL5/Files or Common/Files)
input ENUM_REPLAY_SOURCE  InpSource          = REPLAY_SOURCE_CSV_FILE;   // data source
input string              InpSymbolsCsv      = "EURUSD";                 // comma separated symbol list
input string              InpSetupTf         = "M15";                    // setup timeframe
input string              InpExecTf          = "M1";                     // execution timeframe
input string              InpBiasTf          = "H4";                     // external-structure timeframe (derived)
input string              InpFrom            = "2024.01.02 00:00";       // window start (empty = unbounded)
input string              InpTo              = "2024.01.10 00:00";       // window end   (empty = unbounded)
input int                 InpMaxBars         = 0;                        // max setup bars per symbol (0 = all)
input bool                InpRequireVolumeConfig = true;                 // Type 3 fails closed without a valid volume config
input string              InpInputDir        = "SMC\\replay";             // CSV folder
input string              InpOutputDir       = "SMC\\replay";             // artefact folder
input bool                InpUseCommonFolder = true;                     // resolve inputs in Common/Files too
input bool                InpWriteCommonFolder = true;                   // mirror outputs to Common/Files
input bool                InpEnableType1     = true;                     // evaluate Type 1
input bool                InpEnableType2     = true;                     // evaluate Type 2
input bool                InpEnableType3     = true;                     // evaluate Type 3
input int                 InpTickVolumeLookback = 0;                     // Type 3 volume lookback (0 = unset)
input double              InpRelativeVolumeThreshold = 0.0;              // Type 3 volume threshold (0 = unset)
input int                 InpMinimumVolumeSamples = 0;                   // Type 3 minimum samples (0 = unset)
input string              InpVolumeAvgMethod = "SMA";                    // SMA | EMA | MEDIAN
input bool                InpAllowExperimentalEqualityLiquidity = false; // EXPERIMENTAL equality liquidity
input int                 InpMinSetupBars    = 30;                       // warm-up requirement (setup TF)
input int                 InpMinExecBars     = 30;                       // warm-up requirement (exec TF)
input bool                InpHaltAfterReplay = true;                     // INIT_FAILED after the run (tester)
input string              InpReportFile      = SMC_REPLAY_REPORT_DEFAULT; // report file name (Common/Files)

//--- PHASE 2 inputs (production-path engine + session gate + real HTF) -----
input string              InpEngineVersion   = "PRODUCTION";             // PRODUCTION | LEGACY (Phase 1C port)
input bool                InpUseRealHtf      = true;                     // use real broker H4/D1 CSVs when present
input bool                InpUseSessions     = false;                    // DST-aware London/NY entry gate
input int                 InpBrokerGmtOffsetMinutes = 0;                 // broker server clock vs UTC (standard time)
input string              InpBrokerDstPolicy = "NONE";                   // NONE | US | EU (which DST the SERVER clock follows)
input bool                InpFullCadence     = false;                    // verification mode: evaluate in every state

//+------------------------------------------------------------------+
//| Small local helpers                                              |
//+------------------------------------------------------------------+
bool RunnerWriteText(const string filename, const string text, const bool common)
  {
   int flags=FILE_WRITE|FILE_TXT|FILE_ANSI|(common ? FILE_COMMON : 0);
   int h=FileOpen(filename,flags);
   if(h==INVALID_HANDLE) return false;
   string lines[];
   int n=StringSplit(text,'\n',lines);
   if(n<=0) { ArrayResize(lines,1); lines[0]=text; }
   for(int i=0; i<n; i++) FileWrite(h,lines[i]);
   FileClose(h);
   return true;
  }

void RunnerSplitCsv(const string csv, string &out[])
  {
   ArrayResize(out,0);
   string parts[];
   int n=StringSplit(csv,',',parts);
   int c=0;
   for(int i=0; i<n; i++)
     {
      string p=parts[i];
      SMCReplayTrim(p);
      if(StringLen(p)==0) continue;
      ArrayResize(out,c+1);
      out[c]=p;
      c++;
     }
  }

bool RunnerParseDate(const string text, datetime &out)
  {
   out=0;
   string s=text;
   SMCReplayTrim(s);
   if(StringLen(s)==0) return true;             // empty = unbounded
   string err="";
   return SMCReplayParseTimestamp(s,out,err);
  }

void RunnerApplySymbols(SReplayConfig &cfg, const string csv)
  {
   string syms[];
   RunnerSplitCsv(csv,syms);
   cfg.symbolCount=0;
   for(int i=0; i<SMC_REPLAY_MAX_SYMBOLS; i++) cfg.symbols[i]="";
   for(int i=0; i<ArraySize(syms) && i<SMC_REPLAY_MAX_SYMBOLS; i++)
     {
      cfg.symbols[i]=syms[i];
      cfg.symbolCount++;
     }
  }

ENUM_VOLUME_AVG_METHOD RunnerVolumeMethod(const string text)
  {
   string s=text;
   StringToUpper(s);
   if(s=="EMA") return VOL_AVG_EMA;
   if(s=="MEDIAN") return VOL_AVG_MEDIAN;
   return VOL_AVG_SMA;
  }

bool RunnerParseBool(const string text, bool &out)
  {
   string s=text;
   StringToUpper(s);
   if(s=="1" || s=="TRUE" || s=="YES" || s=="ON")  { out=true;  return true; }
   if(s=="0" || s=="FALSE" || s=="NO" || s=="OFF") { out=false; return true; }
   return false;
  }

//+------------------------------------------------------------------+
//| replay.ini reader: key=value, '#'/';' comments, sections ignored   |
//+------------------------------------------------------------------+
bool RunnerLoadIni(const string path, string &keys[], string &vals[])
  {
   int h=FileOpen(path,FILE_READ|FILE_TXT|FILE_ANSI);
   if(h==INVALID_HANDLE) h=FileOpen(path,FILE_READ|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(h==INVALID_HANDLE) return false;

   ArrayResize(keys,0);
   ArrayResize(vals,0);
   int n=0;
   while(!FileIsEnding(h))
     {
      string line=FileReadString(h);
      while(StringLen(line)>0 &&
            (StringGetCharacter(line,StringLen(line)-1)=='\r' ||
             StringGetCharacter(line,StringLen(line)-1)=='\n'))
         line=StringSubstr(line,0,StringLen(line)-1);
      if(n==0 && StringLen(line)>=3 &&
         StringGetCharacter(line,0)==0xEF && StringGetCharacter(line,1)==0xBB &&
         StringGetCharacter(line,2)==0xBF)
         line=StringSubstr(line,3);
      n++;
      SMCReplayTrim(line);
      if(StringLen(line)==0) continue;
      ushort c0=StringGetCharacter(line,0);
      if(c0=='#' || c0==';' || c0=='[') continue;
      int eq=StringFind(line,"=");
      if(eq<=0) continue;
      string k=StringSubstr(line,0,eq);
      string v=StringSubstr(line,eq+1);
      SMCReplayTrim(k);
      SMCReplayTrim(v);
      StringToLower(k);
      int idx=ArraySize(keys);
      ArrayResize(keys,idx+1);
      ArrayResize(vals,idx+1);
      keys[idx]=k;
      vals[idx]=v;
     }
   FileClose(h);
   return (ArraySize(keys)>0);
  }

bool RunnerIniGet(const string &keys[], const string &vals[], const string key, string &out)
  {
   for(int i=0; i<ArraySize(keys); i++)
      if(keys[i]==key) { out=vals[i]; return true; }
   return false;
  }

void RunnerApplyIni(SReplayConfig &cfg, const string &keys[], const string &vals[],
                    const string iniPath, string &error)
  {
   error="";
   string v="";
   if(RunnerIniGet(keys,vals,"source",v))
     {
      string s=v; StringToUpper(s);
      if(s=="CSV" || s=="CSV_FILE" || s=="0") cfg.source=REPLAY_SOURCE_CSV_FILE;
      else if(s=="TESTER" || s=="TESTER_HISTORY" || s=="1") cfg.source=REPLAY_SOURCE_TESTER_HISTORY;
      else { error="replay.ini: unknown source '"+v+"'"; return; }
     }
   if(RunnerIniGet(keys,vals,"symbols",v)) RunnerApplySymbols(cfg,v);
   if(RunnerIniGet(keys,vals,"setup_tf",v)) cfg.setupTf=SMCReplayTimeframeFromText(v);
   if(RunnerIniGet(keys,vals,"exec_tf",v))  cfg.execTf=SMCReplayTimeframeFromText(v);
   if(RunnerIniGet(keys,vals,"bias_tf",v))  cfg.biasTf=SMCReplayTimeframeFromText(v);
   if(RunnerIniGet(keys,vals,"from",v))
     {
      if(!RunnerParseDate(v,cfg.from)) { error="replay.ini: invalid from '"+v+"'"; return; }
     }
   if(RunnerIniGet(keys,vals,"to",v))
     {
      if(!RunnerParseDate(v,cfg.to)) { error="replay.ini: invalid to '"+v+"'"; return; }
     }
   if(RunnerIniGet(keys,vals,"max_bars",v)) cfg.maxBars=(int)StringToInteger(v);
   if(RunnerIniGet(keys,vals,"require_volume_config",v))
     { bool b=true; if(RunnerParseBool(v,b)) cfg.requireVolumeConfig=b; }
   if(RunnerIniGet(keys,vals,"input_dir",v)) cfg.inputDir=v;
   if(RunnerIniGet(keys,vals,"output_dir",v)) cfg.outputDir=v;
   if(RunnerIniGet(keys,vals,"use_common_folder",v))
     { bool b=true; if(RunnerParseBool(v,b)) cfg.useCommonFolder=b; }
   if(RunnerIniGet(keys,vals,"write_common_folder",v))
     { bool b=true; if(RunnerParseBool(v,b)) cfg.writeCommonFolder=b; }
   if(RunnerIniGet(keys,vals,"type1",v))
     { bool b=true; if(RunnerParseBool(v,b)) cfg.enableType1=b; }
   if(RunnerIniGet(keys,vals,"type2",v))
     { bool b=true; if(RunnerParseBool(v,b)) cfg.enableType2=b; }
   if(RunnerIniGet(keys,vals,"type3",v))
     { bool b=true; if(RunnerParseBool(v,b)) cfg.enableType3=b; }
   if(RunnerIniGet(keys,vals,"tick_volume_lookback",v)) cfg.tickVolumeLookback=(int)StringToInteger(v);
   if(RunnerIniGet(keys,vals,"relative_volume_threshold",v)) cfg.relativeVolumeThreshold=StringToDouble(v);
   if(RunnerIniGet(keys,vals,"minimum_volume_samples",v)) cfg.minimumVolumeSamples=(int)StringToInteger(v);
   if(RunnerIniGet(keys,vals,"volume_avg_method",v)) cfg.volumeAverageMethod=RunnerVolumeMethod(v);
   if(RunnerIniGet(keys,vals,"allow_experimental_equality_liquidity",v))
     { bool b=false; if(RunnerParseBool(v,b)) cfg.allowExperimentalEqualityLiquidity=b; }
   if(RunnerIniGet(keys,vals,"min_setup_bars",v)) cfg.minSetupBars=(int)StringToInteger(v);
   if(RunnerIniGet(keys,vals,"min_exec_bars",v)) cfg.minExecBars=(int)StringToInteger(v);
   if(RunnerIniGet(keys,vals,"use_real_htf",v))
     { bool b=true; if(RunnerParseBool(v,b)) cfg.useRealHtf=b; }
   if(RunnerIniGet(keys,vals,"use_sessions",v))
     { bool b=false; if(RunnerParseBool(v,b)) cfg.useSessionGate=b; }
   if(RunnerIniGet(keys,vals,"broker_gmt_offset_minutes",v)) cfg.brokerGmtOffsetMinutes=(int)StringToInteger(v);
   if(RunnerIniGet(keys,vals,"broker_dst_policy",v))
     {
      string d=v; StringToUpper(d);
      if(d=="US") cfg.brokerDstPolicy=BROKER_DST_US;
      else if(d=="EU") cfg.brokerDstPolicy=BROKER_DST_EU;
      else cfg.brokerDstPolicy=BROKER_DST_NONE;
     }
   if(RunnerIniGet(keys,vals,"full_cadence",v))
     { bool b=false; if(RunnerParseBool(v,b)) cfg.fullCadence=b; }
  }

//+------------------------------------------------------------------+
//| Build the config from the inputs.                                |
//+------------------------------------------------------------------+
bool RunnerBuildConfig(SReplayConfig &cfg, string &error)
  {
   error="";
   SMCReplayConfigDefaults(cfg);

   if(InpUseIniFile)
     {
      string keys[], vals[];
      if(!RunnerLoadIni(InpIniFile,keys,vals))
        {
         error="REPLAY_CONFIG_INVALID: cannot read ini file '"+InpIniFile+
               "' (MQL5/Files or Common/Files)";
         return false;
        }
      RunnerApplyIni(cfg,keys,vals,InpIniFile,error);
      if(error!="") return false;
      return true;
     }

   cfg.source=InpSource;
   RunnerApplySymbols(cfg,InpSymbolsCsv);
   cfg.setupTf=SMCReplayTimeframeFromText(InpSetupTf);
   cfg.execTf=SMCReplayTimeframeFromText(InpExecTf);
   cfg.biasTf=SMCReplayTimeframeFromText(InpBiasTf);
   if(!RunnerParseDate(InpFrom,cfg.from)) { error="REPLAY_CONFIG_INVALID: invalid InpFrom '"+InpFrom+"'"; return false; }
   if(!RunnerParseDate(InpTo,cfg.to))     { error="REPLAY_CONFIG_INVALID: invalid InpTo '"+InpTo+"'"; return false; }
   cfg.maxBars=InpMaxBars;
   cfg.requireVolumeConfig=InpRequireVolumeConfig;
   cfg.inputDir=InpInputDir;
   cfg.outputDir=InpOutputDir;
   cfg.useCommonFolder=InpUseCommonFolder;
   cfg.writeCommonFolder=InpWriteCommonFolder;
   cfg.enableType1=InpEnableType1;
   cfg.enableType2=InpEnableType2;
   cfg.enableType3=InpEnableType3;
   cfg.tickVolumeLookback=InpTickVolumeLookback;
   cfg.relativeVolumeThreshold=InpRelativeVolumeThreshold;
   cfg.minimumVolumeSamples=InpMinimumVolumeSamples;
   cfg.volumeAverageMethod=RunnerVolumeMethod(InpVolumeAvgMethod);
   cfg.allowExperimentalEqualityLiquidity=InpAllowExperimentalEqualityLiquidity;
   cfg.minSetupBars=InpMinSetupBars;
   cfg.minExecBars=InpMinExecBars;

   //--- Phase 2
   cfg.useRealHtf=InpUseRealHtf;
   cfg.useSessionGate=InpUseSessions;
   cfg.brokerGmtOffsetMinutes=InpBrokerGmtOffsetMinutes;
   {
    string d=InpBrokerDstPolicy; StringToUpper(d);
    if(d=="US") cfg.brokerDstPolicy=BROKER_DST_US;
    else if(d=="EU") cfg.brokerDstPolicy=BROKER_DST_EU;
    else cfg.brokerDstPolicy=BROKER_DST_NONE;
   }
   cfg.fullCadence=InpFullCadence;
   return true;
  }

//+------------------------------------------------------------------+
//| OnInit: do the whole replay, then terminate a tester run.        |
//+------------------------------------------------------------------+
int OnInit()
  {
   Print("=== SMC REPLAY RUN START (analysis only; no orders) ===");

   SReplayConfig cfg;
   string cfgError="";
   bool cfgOk=RunnerBuildConfig(cfg,cfgError);

   string report="# SMC REPLAY RUNNER REPORT\n";
   report += "mode="+string(MQLInfoInteger(MQL_TESTER) ? "STRATEGY_TESTER" : "CHART")+"\n";
   report += "inUseIniFile="+(InpUseIniFile?"true":"false")+"\n";
   if(cfgOk) report += "config="+SMCReplayConfigDescribe(cfg)+"\n";

   bool ok=false;
   string runError="";
   int outSignals=0, outTransitions=0, outRejections=0, outFutureReads=0;
   if(!cfgOk)
     {
      runError=cfgError;
     }
   else
     {
      CSMCLogger log;
      log.Init("SMC_REPLAY",LOG_LEVEL_ERROR,false);   // no log file: determinism
      string engineVersion=InpEngineVersion;
      StringToUpper(engineVersion);
      bool useProduction=(engineVersion!="LEGACY");

      if(useProduction)
        {
         CReplayProductionEngine engine;
         if(!engine.Init(cfg,&log))
           {
            runError=engine.InitError();
           }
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
            report += "sessionRejections="+IntegerToString(engine.SessionRejectionCount())+"\n";
            report += "evaluations="+IntegerToString(engine.EvalCount())+"\n";
            report += "write_local="+string(wroteLocal?"OK":"FAILED")+
                      (wroteLocal ? "" : " ("+localErr+")")+"\n";
            report += "write_common="+string(!cfg.writeCommonFolder ? "SKIPPED" :
                                             (wroteCommon?"OK":"FAILED"))+
                      ((!wroteCommon && commonErr!="") ? " ("+commonErr+")" : "")+"\n";
            report += "output_dir="+SMCReplayNormalizeDir(cfg.outputDir)+"\n";
            outSignals=engine.SignalCount();
            outTransitions=engine.TransitionCount();
            outRejections=engine.RejectionCount();
            outFutureReads=engine.FutureAccessAttempts();
            ok=(wroteLocal && (wroteCommon || !cfg.writeCommonFolder));
            if(!ok) runError="artefact export failed: "+localErr+" / "+commonErr;
           }
        }
      else
        {
         CReplayEngine engine;
         if(!engine.Init(cfg,&log))
           {
            runError=engine.InitError();
           }
         else
           {
            engine.RunToEnd();
            //--- export local (terminal sandbox) and, when requested, COMMON
            string err="";
            bool wroteLocal=CSignalExporter::WriteAll(engine,cfg.outputDir,false,err);
            string localErr=err;
            bool wroteCommon=true;
            string commonErr="";
            if(cfg.writeCommonFolder)
               wroteCommon=CSignalExporter::WriteAll(engine,cfg.outputDir,true,commonErr);

            report += engine.Summary();
            report += "\n# FINGERPRINTS (FNV-1a-32 over emitted data lines)\n";
            report += "fingerprint_signals="+CSignalExporter::SignalFingerprint(engine)+"\n";
            report += "fingerprint_transitions="+CSignalExporter::TransitionFingerprint(engine)+"\n";
            report += "fingerprint_rejections="+CSignalExporter::RejectionFingerprint(engine)+"\n";
            report += "fingerprint_composite="+CSignalExporter::CompositeFingerprint(engine)+"\n";
            report += "futureBarReadAttempts="+IntegerToString(engine.FutureAccessAttempts())+"\n";
            report += "# OUTPUTS\n";
            report += "signals.tsv rows="+IntegerToString(engine.SignalCount())+"\n";
            report += "state_transitions.tsv rows="+IntegerToString(engine.TransitionCount())+"\n";
            report += "rejections.tsv rows="+IntegerToString(engine.RejectionCount())+"\n";
            report += "write_local="+string(wroteLocal?"OK":"FAILED")+
                      (wroteLocal ? "" : " ("+localErr+")")+"\n";
            report += "write_common="+string(!cfg.writeCommonFolder ? "SKIPPED" :
                                             (wroteCommon?"OK":"FAILED"))+
                      ((!wroteCommon && commonErr!="") ? " ("+commonErr+")" : "")+"\n";
            report += "output_dir="+SMCReplayNormalizeDir(cfg.outputDir)+"\n";
            outSignals=engine.SignalCount();
            outTransitions=engine.TransitionCount();
            outRejections=engine.RejectionCount();
            outFutureReads=engine.FutureAccessAttempts();
            ok=(wroteLocal && (wroteCommon || !cfg.writeCommonFolder));
            if(!ok) runError="artefact export failed: "+localErr+" / "+commonErr;

        }
     }
  }

   report += "result="+string(ok?"RUN_OK":"RUN_FAILED")+"\n";
   report += "futureBarLookAheadSafety=the engine asserts 0 future-bar read attempts; see the count above\n";
   if(!ok) report += "reason="+runError+"\n";

   //--- report to the shared COMMON folder (tester harness) + local sandbox
   bool commonReport=RunnerWriteText(InpReportFile,report,true);
   bool localReport =RunnerWriteText(InpReportFile,report,false);

   Print("=== SMC REPLAY RUN END: result=",(ok?"RUN_OK":"RUN_FAILED"),
         " signals=",IntegerToString(outSignals),
         " transitions=",IntegerToString(outTransitions),
         " rejections=",IntegerToString(outRejections),
         " futureBarReads=",IntegerToString(outFutureReads),
         " reportCommon=",(commonReport?"yes":"no"),
         " reportLocal=",(localReport?"yes":"no")," ===");
   if(!ok) Print("SMC REPLAY: ",runError);
   Print("SMC REPLAY REPORT:\n",report);

   //--- terminate a tester run immediately (the work is already done)
   if(MQLInfoInteger(MQL_TESTER)>0 || InpHaltAfterReplay) return(INIT_FAILED);
   return(INIT_SUCCEEDED);
  }

void OnTick() { }
void OnDeinit(const int reason) { }
//+------------------------------------------------------------------+
