//+------------------------------------------------------------------+
//|                                                 SignalExporter.mqh |
//|  Phase 1C - writes the replay artefacts (analysis only).          |
//|                                                                  |
//|  OUTPUT FILES (tab separated, one header row, UTF-ANSI text)       |
//|    signals.tsv                                                        |
//|      signalId, symbol, timeframe, time, strategy, side, htfBias,   |
//|      structureId, poiId, liquidityId, obId, sweep, bos, choch,     |
//|      fvg, obFresh, state, decision, reason, note                   |
//|    state_transitions.tsv                                            |
//|      symbol, time, strategy, fromState, toState, precondition, output|
//|    rejections.tsv                                                   |
//|      symbol, time, strategy, side, reason, note                    |
//|    summary.txt                                                      |
//|      counts, config, data ranges, determinism hash inputs           |
//|                                                                  |
//|  DETERMINISM FINGERPRINT                                           |
//|    FNV-1a (32-bit) over the emitted data lines (header excluded).   |
//|    Two replay runs over the same CSV input must produce the same    |
//|    fingerprint AND byte-identical files. The hash is an integrity   |
//|    check, not a security primitive.                                 |
//+------------------------------------------------------------------+
#ifndef SMC_REPLAY_SIGNALEXPORTER_MQH
#define SMC_REPLAY_SIGNALEXPORTER_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Replay/ReplayConfig.mqh>
#include <SMC/Replay/ReplayEngine.mqh>

//--- column headers (contract: do not reorder without updating the guide)
#define SMC_REPLAY_SIGNALS_HEADER \
   "signalId\tsymbol\ttimeframe\ttime\tstrategy\tside\thtfBias\tstructureId\tpoiId\tliquidityId\tobId\tsweep\tbos\tchoch\tfvg\tobFresh\tstate\tdecision\treason\tnote"
#define SMC_REPLAY_TRANSITIONS_HEADER \
   "symbol\ttime\tstrategy\tfromState\ttoState\tprecondition\toutput"
#define SMC_REPLAY_REJECTIONS_HEADER \
   "symbol\ttime\tstrategy\tside\treason\tnote"

class CSignalExporter
  {
private:
   //--- free text must never break the tab-separated layout
   static string Clean(const string src)
     {
      string s=src;
      StringReplace(s,"\r"," ");
      StringReplace(s,"\n"," ");
      StringReplace(s,"\t"," ");
      return s;
     }

   static string Hex32(const uint v)
     {
      return StringFormat("%08X",(int)v);
     }

   static uint Fnv1aText(const string s)
     {
      uint h=2166136261;
      int n=StringLen(s);
      for(int i=0; i<n; i++)
        {
         h ^= (uint)(StringGetCharacter(s,i) & 0xFF);
         h *= 16777619;
        }
      return h;
     }

   static string TimeText(const datetime t)
     {
      return TimeToString(t,TIME_DATE|TIME_MINUTES|TIME_SECONDS);
     }

   static string SignalLine(const SSignalRecord &r)
     {
      return IntegerToString((long)r.signalId)+"\t"+
             Clean(r.symbol)+"\t"+
             EnumToString(r.timeframe)+"\t"+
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
             Clean(r.note);
     }

   static string RejectionLine(const SSignalRecord &r)
     {
      return Clean(r.symbol)+"\t"+
             TimeText(r.time)+"\t"+
             SMCEntryTypeText(r.entryType)+"\t"+
             SMCSideText(r.side)+"\t"+
             SMCRejectText(r.rejectReason)+"\t"+
             Clean(r.note);
     }

   //--- create "SMC" then "SMC\replay" (MQL5 cannot create a nested dir at once)
   static bool EnsureFolders(const string dir, const bool common, string &error)
     {
      if(StringLen(dir)==0)
        {
         error="REPLAY_OUTPUT_INVALID: output directory is empty";
         return false;
        }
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
              {
               // FolderCreate returns false when the folder already exists on
               // some builds; only fail when the folder is still missing.
               if(!FileIsExist(acc,flags))
                 {
                  error="REPLAY_OUTPUT_INVALID: cannot create output folder '"+acc+"'";
                  return false;
                 }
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

   static void AppendFingerprintLines(CReplayEngine &engine, const bool common,
                                      string &out)
     {
      out += "determinism_fingerprint_algorithm=FNV-1a-32 over TSV data lines (header excluded)\n";
      out += "determinism_hash_inputs=signals.tsv data lines; state_transitions.tsv data lines; rejections.tsv data lines\n";
      out += "fingerprint_signals="+SignalFingerprint(engine)+"\n";
      out += "fingerprint_transitions="+TransitionFingerprint(engine)+"\n";
      out += "fingerprint_rejections="+RejectionFingerprint(engine)+"\n";
      out += "fingerprint_composite="+CompositeFingerprint(engine)+"\n";
      out += "fingerprint_scope="+string(common ? "COMMON files folder" : "terminal MQL5/Files")+"\n";
     }

public:
   //--- exposed for the unit test that verifies the TSV row contract
   static string FormatSignalLineForTest(const SSignalRecord &r) { return SignalLine(r); }
   static string FormatRejectionLineForTest(const SSignalRecord &r) { return RejectionLine(r); }
   static string SignalsHeader() { return SMC_REPLAY_SIGNALS_HEADER; }
   static string TransitionsHeader() { return SMC_REPLAY_TRANSITIONS_HEADER; }
   static string RejectionsHeader() { return SMC_REPLAY_REJECTIONS_HEADER; }

   //+---------------------------------------------------------------+
   //| Fingerprints (public: the runner prints them, the tests compare) |
   //+---------------------------------------------------------------+
   static string SignalFingerprint(CReplayEngine &engine)
     {
      uint h=2166136261;
      int n=engine.SignalCount();
      for(int i=0; i<n; i++)
        {
         SSignalRecord r;
         if(!engine.GetSignal(i,r)) continue;
         h=FnvMerge(h,SignalLine(r));
        }
      return Hex32(h);
     }

   static string TransitionFingerprint(CReplayEngine &engine)
     {
      uint h=2166136261;
      int n=engine.TransitionCount();
      for(int i=0; i<n; i++)
        {
         string line;
         if(!engine.GetTransition(i,line)) continue;
         h=FnvMerge(h,line);
        }
      return Hex32(h);
     }

   static string RejectionFingerprint(CReplayEngine &engine)
     {
      uint h=2166136261;
      int n=engine.RejectionCount();
      for(int i=0; i<n; i++)
        {
         SSignalRecord r;
         if(!engine.GetRejection(i,r)) continue;
         h=FnvMerge(h,RejectionLine(r));
        }
      return Hex32(h);
     }

   static string CompositeFingerprint(CReplayEngine &engine)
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

   //--- incremental FNV-1a continuation (same constants as Fnv1aText)
   static uint FnvMerge(uint seed, const string s)
     {
      uint h=seed;
      int n=StringLen(s);
      for(int i=0; i<n; i++)
        {
         h ^= (uint)(StringGetCharacter(s,i) & 0xFF);
         h *= 16777619;
        }
      //--- the line boundary is part of the hashed byte stream
      h ^= (uint)10;   // '\n'
      h *= 16777619;
      return h;
     }

   //+---------------------------------------------------------------+
   //| Write all four artefacts into `dir` (local sandbox or COMMON).  |
   //+---------------------------------------------------------------+
   static bool WriteAll(CReplayEngine &engine, const string dir, const bool common,
                        string &error)
     {
      error="";
      string d=SMCReplayNormalizeDir(dir);
      if(!EnsureFolders(d,common,error)) return false;

      string base=(StringLen(d)>0 ? d+"\\" : "");

      //--- signals.tsv
      string sigLines[];
      int ns=engine.SignalCount();
      ArrayResize(sigLines,ns+1);
      sigLines[0]=SMC_REPLAY_SIGNALS_HEADER;
      for(int i=0; i<ns; i++)
        {
         SSignalRecord r;
         if(!engine.GetSignal(i,r)) { sigLines[i+1]=""; continue; }
         sigLines[i+1]=SignalLine(r);
        }
      if(!WriteLines(base+"signals.tsv",common,sigLines,error)) return false;

      //--- state_transitions.tsv
      string trLines[];
      int nt=engine.TransitionCount();
      ArrayResize(trLines,nt+1);
      trLines[0]=SMC_REPLAY_TRANSITIONS_HEADER;
      for(int i=0; i<nt; i++)
        {
         string line;
         if(!engine.GetTransition(i,line)) { trLines[i+1]=""; continue; }
         trLines[i+1]=line;
        }
      if(!WriteLines(base+"state_transitions.tsv",common,trLines,error)) return false;

      //--- rejections.tsv
      string rejLines[];
      int nr=engine.RejectionCount();
      ArrayResize(rejLines,nr+1);
      rejLines[0]=SMC_REPLAY_REJECTIONS_HEADER;
      for(int i=0; i<nr; i++)
        {
         SSignalRecord r;
         if(!engine.GetRejection(i,r)) { rejLines[i+1]=""; continue; }
         rejLines[i+1]=RejectionLine(r);
        }
      if(!WriteLines(base+"rejections.tsv",common,rejLines,error)) return false;

      //--- summary.txt (engine summary + determinism block)
      string summary=engine.Summary();
      summary += "\n# ARTEFACTS\n";
      summary += "file=signals.tsv lines="+IntegerToString(ns)+" (data rows, header excluded)\n";
      summary += "file=state_transitions.tsv lines="+IntegerToString(nt)+" (data rows)\n";
      summary += "file=rejections.tsv lines="+IntegerToString(nr)+" (data rows)\n";
      AppendFingerprintLines(engine,common,summary);
      summary += "files_written_to="+d+"\n";
      string sumLines[];
      int nsum=StringSplit(summary,'\n',sumLines);
      if(nsum<=0) { ArrayResize(sumLines,1); sumLines[0]=summary; }
      if(!WriteLines(base+"summary.txt",common,sumLines,error)) return false;

      return true;
     }
  };

#endif // SMC_REPLAY_SIGNALEXPORTER_MQH
//+------------------------------------------------------------------+
