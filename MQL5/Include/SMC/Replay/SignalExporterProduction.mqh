//+------------------------------------------------------------------+
//|                                  SignalExporterProduction.mqh    |
//|  Phase 2 - artefact writer for the production-path replay engine. |
//|                                                                  |
//|  OUTPUT FILES (tab separated, header row, ANSI)                   |
//|    signals.tsv              one row per APPROVED signal, with a    |
//|                             complete evidence chain (42 columns)   |
//|    state_transitions.tsv    every strategy + campaign transition   |
//|    rejections.tsv           every actionable rejection             |
//|    counters.tsv             per-symbol analysis counters           |
//|    summary.txt              config, provenance, counts, hashes     |
//|                                                                  |
//|  DETERMINISM: FNV-1a-32 over the emitted data lines. Two runs over |
//|  the same CSVs must produce identical bytes and hashes.           |
//+------------------------------------------------------------------+
#ifndef SMC_REPLAY_SIGNALEXPORTER_PRODUCTION_MQH
#define SMC_REPLAY_SIGNALEXPORTER_PRODUCTION_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Replay/ReplayConfig.mqh>
#include <SMC/Replay/ReplayEngineProduction.mqh>

//--- PHASE 2 column contract (do not reorder; the outcome-analysis layer and
//--- the visual-review index read this exact header)
#define SMC_RP2_SIGNALS_HEADER \
   "signalId\tsymbol\ttimeframe\ttime\tstrategy\tside\thtfBias\tstructureId\tpoiId\tliquidityId\tobId\tsweep\tbos\tchoch\tfvg\tobFresh\tstate\tdecision\treason\tnote\tsession\tentryPrice\tstopPrice\ttargetPrice\tentryBarTime\tentryBarClose\tpoiUpper\tpoiLower\tpoiTime\tobTime\tobHigh\tobLow\tobState\tobTouchCount\tobMitigatedTime\tsweepTime\tsweepLevel\tsweepKind\tbosLevel\tbosTime\tchochTime\thtfBiasTime"

#define SMC_RP2_TRANSITIONS_HEADER \
   "symbol\ttime\tstrategy\tfromState\ttoState\tprecondition\toutput"
#define SMC_RP2_REJECTIONS_HEADER \
   "symbol\ttime\tstrategy\tside\treason\tnote\tsession"
#define SMC_RP2_COUNTERS_HEADER \
   "symbol\tmetric\tvalue"

//--- PHASE 4 research artefacts (written only when the research flags are on)
#define SMC_RP2_CAMPAIGNS_HEADER \
   "campaignId\tsymbol\tstrategy\tside\topenTime\tentryPrice\tstopPrice\ttargetPrice\tscaleIns\toutcome\texitTime\texitPrice\tbarsHeld"
#define SMC_RP2_TYPE2DIAG_HEADER \
   "symbol\ttime\treason\tnote\tside\tliqPrice\tliqKind\tliqSweptTime\tbarsSince\tobTime\tobHigh\tobLow\tobState\tobTouchCount\tobMitigatedTime\tbarTime\tbarOpen\tbarHigh\tbarLow\tbarClose"


class CSignalExporterProduction
  {
private:
   static string Clean(const string src)
     {
      string s=src;
      StringReplace(s,"\r"," ");
      StringReplace(s,"\n"," ");
      StringReplace(s,"\t"," ");
      return s;
     }

   static string Hex32(const uint v) { return StringFormat("%08X",(int)v); }

   static uint FnvMerge(uint seed, const string s)
     {
      uint h=seed;
      int n=StringLen(s);
      for(int i=0; i<n; i++)
        {
         h ^= (uint)(StringGetCharacter(s,i) & 0xFF);
         h *= 16777619;
        }
      h ^= (uint)10;
      h *= 16777619;
      return h;
     }

   static string TimeText(const datetime t) { return TimeToString(t,TIME_DATE|TIME_MINUTES|TIME_SECONDS); }
   static string PriceText(const double v)  { return DoubleToString(v,8); }

   static string SignalLine(const SSignalRecord &r)
     {
      return IntegerToString((long)r.signalId)+"\t"+
             Clean(r.symbol)+"\t"+
             SMCReplayTimeframeText(r.timeframe)+"\t"+
             TimeText(r.time)+"\t"+
             SMCEntryTypeText(r.entryType)+"\t"+
             SMCSideText(r.side)+"\t"+
             SMCStructureText(r.htfBias)+"\t"+
             IntegerToString((long)r.structureId)+"\t"+
             IntegerToString((long)r.poiId)+"\t"+
             IntegerToString((long)r.liquidityId)+"\t"+
             IntegerToString((long)r.obId)+"\t"+
             (r.sweepConfirmed?"1":"0")+"\t"+
             (r.bosConfirmed?"1":"0")+"\t"+
             (r.chochConfirmed?"1":"0")+"\t"+
             (r.fvgValid?"1":"0")+"\t"+
             (r.obFresh?"1":"0")+"\t"+
             SMCStrategyStateText(r.state)+"\t"+
             SMCDecisionText(r.decision)+"\t"+
             SMCRejectText(r.rejectReason)+"\t"+
             Clean(r.note)+"\t"+
             SMCSessionText(r.session)+"\t"+
             PriceText(r.entryPrice)+"\t"+
             PriceText(r.stopPrice)+"\t"+
             PriceText(r.targetPrice)+"\t"+
             (r.entryBarTime==0 ? "" : TimeText(r.entryBarTime))+"\t"+
             PriceText(r.entryBarClose)+"\t"+
             PriceText(r.poiUpper)+"\t"+
             PriceText(r.poiLower)+"\t"+
             (r.poiTime==0 ? "" : TimeText(r.poiTime))+"\t"+
             (r.obTime==0 ? "" : TimeText(r.obTime))+"\t"+
             PriceText(r.obHigh)+"\t"+
             PriceText(r.obLow)+"\t"+
             SMCObStateText(r.obState)+"\t"+
             IntegerToString(r.obTouchCount)+"\t"+
             (r.obMitigatedTime==0 ? "" : TimeText(r.obMitigatedTime))+"\t"+
             (r.sweepTime==0 ? "" : TimeText(r.sweepTime))+"\t"+
             PriceText(r.sweepLevel)+"\t"+
             (r.liquidityId==0 ? "" : SMCLiquidityKindText(r.sweepKind))+"\t"+
             PriceText(r.bosLevel)+"\t"+
             (r.bosTime==0 ? "" : TimeText(r.bosTime))+"\t"+
             (r.chochTime==0 ? "" : TimeText(r.chochTime))+"\t"+
             (r.htfBiasTime==0 ? "" : TimeText(r.htfBiasTime));
     }

   static string RejectionLine(const SSignalRecord &r)
     {
      return Clean(r.symbol)+"\t"+
             TimeText(r.time)+"\t"+
             SMCEntryTypeText(r.entryType)+"\t"+
             SMCSideText(r.side)+"\t"+
             SMCRejectText(r.rejectReason)+"\t"+
             Clean(r.note)+"\t"+
             SMCSessionText(r.session);
     }

   static bool EnsureFolders(const string dir, const bool common, string &error)
     {
      if(StringLen(dir)==0) { error="REPLAY_OUTPUT_INVALID: empty output directory"; return false; }
      int flags=(common ? FILE_COMMON : 0);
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
            if(!FolderCreate(acc,flags))
               if(!FileIsExist(acc,flags))
                 {
                  error="REPLAY_OUTPUT_INVALID: cannot create '"+acc+"'";
                  return false;
                 }
           }
         if(sep<0) break;
         start=sep+1;
        }
      return true;
     }

   static bool WriteLines(const string path, const bool common,
                          const string &lines[], string &error)
     {
      int flags=FILE_WRITE|FILE_TXT|FILE_ANSI|(common ? FILE_COMMON : 0);
      int h=FileOpen(path,flags);
      if(h==INVALID_HANDLE)
        {
         error="REPLAY_OUTPUT_INVALID: cannot write '"+path+"' (error "+
               IntegerToString(GetLastError())+")";
         return false;
        }
      int n=ArraySize(lines);
      for(int i=0; i<n; i++) FileWrite(h,lines[i]);
      FileClose(h);
      return true;
     }

public:
   static string SignalsHeader() { return SMC_RP2_SIGNALS_HEADER; }
   static string RejectionsHeader() { return SMC_RP2_REJECTIONS_HEADER; }
   static string FormatSignalLineForTest(const SSignalRecord &r) { return SignalLine(r); }

   static string SignalFingerprint(CReplayProductionEngine &engine)
     {
      uint h=2166136261;
      for(int i=0; i<engine.SignalCount(); i++)
        {
         SSignalRecord r;
         if(!engine.GetSignal(i,r)) continue;
         h=FnvMerge(h,SignalLine(r));
        }
      return Hex32(h);
     }

   static string TransitionFingerprint(CReplayProductionEngine &engine)
     {
      uint h=2166136261;
      for(int i=0; i<engine.TransitionCount(); i++)
        {
         string line;
         if(!engine.GetTransition(i,line)) continue;
         h=FnvMerge(h,line);
        }
      return Hex32(h);
     }

   static string RejectionFingerprint(CReplayProductionEngine &engine)
     {
      uint h=2166136261;
      for(int i=0; i<engine.RejectionCount(); i++)
        {
         SSignalRecord r;
         if(!engine.GetRejection(i,r)) continue;
         h=FnvMerge(h,RejectionLine(r));
        }
      return Hex32(h);
     }

   static string CompositeFingerprint(CReplayProductionEngine &engine)
     {
      uint h=2166136261;
      h=FnvMerge(h,SignalFingerprint(engine));
      h=FnvMerge(h,TransitionFingerprint(engine));
      h=FnvMerge(h,RejectionFingerprint(engine));
      h=FnvMerge(h,IntegerToString(engine.SignalCount())+"/"+
                   IntegerToString(engine.TransitionCount())+"/"+
                   IntegerToString(engine.RejectionCount()));
      return Hex32(h);
     }

   //+---------------------------------------------------------------+
   //| Write every artefact into `dir` (local sandbox or COMMON).      |
   //+---------------------------------------------------------------+
   static bool WriteAll(CReplayProductionEngine &engine, const string dir, const bool common,
                        string &error)
     {
      error="";
      string d=SMCReplayNormalizeDir(dir);
      if(!EnsureFolders(d,common,error)) return false;
      string base=(StringLen(d)>0 ? d+"\\" : "");

      //--- signals
      string sigLines[];
      int ns=engine.SignalCount();
      ArrayResize(sigLines,ns+1);
      sigLines[0]=SMC_RP2_SIGNALS_HEADER;
      for(int i=0; i<ns; i++)
        {
         SSignalRecord r;
         if(!engine.GetSignal(i,r)) { sigLines[i+1]=""; continue; }
         sigLines[i+1]=SignalLine(r);
        }
      if(!WriteLines(base+"signals.tsv",common,sigLines,error)) return false;

      //--- transitions
      string trLines[];
      int nt=engine.TransitionCount();
      ArrayResize(trLines,nt+1);
      trLines[0]=SMC_RP2_TRANSITIONS_HEADER;
      for(int i=0; i<nt; i++)
        {
         string line;
         if(!engine.GetTransition(i,line)) { trLines[i+1]=""; continue; }
         trLines[i+1]=line;
        }
      if(!WriteLines(base+"state_transitions.tsv",common,trLines,error)) return false;

      //--- rejections
      string rejLines[];
      int nr=engine.RejectionCount();
      ArrayResize(rejLines,nr+1);
      rejLines[0]=SMC_RP2_REJECTIONS_HEADER;
      for(int i=0; i<nr; i++)
        {
         SSignalRecord r;
         if(!engine.GetRejection(i,r)) { rejLines[i+1]=""; continue; }
         rejLines[i+1]=RejectionLine(r);
        }
      if(!WriteLines(base+"rejections.tsv",common,rejLines,error)) return false;

      //--- PHASE 4 research artefacts (optional)
      if(engine.CampaignCount()>0)
        {
         string campLines[];
         ArrayResize(campLines,engine.CampaignCount()+1);
         campLines[0]=SMC_RP2_CAMPAIGNS_HEADER;
         for(int i=0; i<engine.CampaignCount(); i++)
           {
            string line;
            if(!engine.GetCampaignRow(i,line)) { campLines[i+1]=""; continue; }
            campLines[i+1]=line;
           }
         if(!WriteLines(base+"campaigns.tsv",common,campLines,error)) return false;
        }
      if(engine.Type2DiagCount()>0)
        {
         string diagLines[];
         ArrayResize(diagLines,engine.Type2DiagCount()+1);
         diagLines[0]=SMC_RP2_TYPE2DIAG_HEADER;
         for(int i=0; i<engine.Type2DiagCount(); i++)
           {
            string line;
            if(!engine.GetType2DiagRow(i,line)) { diagLines[i+1]=""; continue; }
            diagLines[i+1]=line;
           }
         if(!WriteLines(base+"type2_diagnostics.tsv",common,diagLines,error)) return false;
        }

      //--- counters
      string counters=engine.CountersTsv();
      string cntLines[];
      int nc=StringSplit(counters,'\n',cntLines);
      if(nc<=0) { ArrayResize(cntLines,1); cntLines[0]=SMC_RP2_COUNTERS_HEADER; }
      if(!WriteLines(base+"counters.tsv",common,cntLines,error)) return false;

      //--- summary with fingerprints
      string summary=engine.Summary();
      summary += "\n# ARTEFACTS\n";
      summary += "file=signals.tsv data_rows="+IntegerToString(ns)+"\n";
      summary += "file=state_transitions.tsv data_rows="+IntegerToString(nt)+"\n";
      summary += "file=rejections.tsv data_rows="+IntegerToString(nr)+"\n";
      summary += "file=counters.tsv\n";
      if(engine.CampaignCount()>0)
         summary += "file=campaigns.tsv data_rows="+IntegerToString(engine.CampaignCount())+"\n";
      if(engine.Type2DiagCount()>0)
         summary += "file=type2_diagnostics.tsv data_rows="+IntegerToString(engine.Type2DiagCount())+"\n";
      summary += "determinism_fingerprint_algorithm=FNV-1a-32 over TSV data lines (header excluded)\n";
      summary += "fingerprint_signals="+SignalFingerprint(engine)+"\n";
      summary += "fingerprint_transitions="+TransitionFingerprint(engine)+"\n";
      summary += "fingerprint_rejections="+RejectionFingerprint(engine)+"\n";
      summary += "fingerprint_composite="+CompositeFingerprint(engine)+"\n";
      summary += "files_written_to="+d+" ("+(common?"COMMON":"terminal sandbox")+")\n";
      string sumLines[];
      int nsum=StringSplit(summary,'\n',sumLines);
      if(nsum<=0) { ArrayResize(sumLines,1); sumLines[0]=summary; }
      if(!WriteLines(base+"summary.txt",common,sumLines,error)) return false;

      return true;
     }
  };

#endif // SMC_REPLAY_SIGNALEXPORTER_PRODUCTION_MQH
//+------------------------------------------------------------------+
