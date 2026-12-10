//+------------------------------------------------------------------+
//|                                                 SignalLogger.mqh |
//|  SMC Multi-Symbol EA — structured signal explanation log (§11).   |
//|                                                                  |
//|  Owner of the "one explanation per evaluated setup" requirement:  |
//|  every approved AND every rejected setup is recorded, counted by  |
//|  decision and by rejection reason, and can be rendered as a       |
//|  human readable line that always contains symbol, strategy,       |
//|  HTF bias and decision.                                           |
//|                                                                  |
//|  FILE OWNERSHIP                                                   |
//|    CSMCLogger::Signal() owns the structured TSV               |
//|    (MQL5/Files/SMC/signals_<date>.tsv). Record() forwards to it   |
//|    exactly once, so callers must use either Record() or           |
//|    logger.Signal(), never both for the same setup.                |
//|    This class owns the human-readable audit trail                 |
//|    (MQL5/Files/SMC/signal_explain_<date>.tsv) written by Flush(). |
//|                                                                  |
//|  This module only RECORDS and EXPLAINS. It never decides trades.  |
//+------------------------------------------------------------------+
#ifndef SMC_SIGNALLOGGER_MQH
#define SMC_SIGNALLOGGER_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/Config.mqh>

//--- human-readable explanation audit trail (spec §11)
#define SMC_SIGNAL_EXPLAIN_FOLDER      "SMC"
#define SMC_SIGNAL_EXPLAIN_PREFIX      "SMC\\signal_explain_"
#define SMC_SIGNAL_EXPLAIN_SUFFIX      ".tsv"

//--- rejection reason counter span: REJ_NONE(0) .. REJ_SETUP_EXPIRED(32)
#define SMC_REJECT_REASON_COUNT        33
#define SMC_REJECT_LAST_MAX            256   // truncated one-line memory

//+------------------------------------------------------------------+
//| Signal logger                                                    |
//+------------------------------------------------------------------+
class CSignalLogger
  {
private:
   CSMCConfig      *m_cfg;
   CSMCLogger      *m_log;
   int              m_approved;
   int              m_rejected;
   int              m_reasonCounts[SMC_REJECT_REASON_COUNT];
   string           m_lastRejection;
   SSignalRecord    m_pending[];     // buffered explanations not yet flushed
   int              m_pendingCount;
   int              m_flushed;
   string           m_path;
   bool             m_initialised;

   //--- helpers -----------------------------------------------------
   static string DayStamp()
     {
      string d=TimeToString(TimeCurrent(), TIME_DATE);
      StringReplace(d, ".", "");
      return d;
     }

   static void EnsureFolder()
     {
      if(!FileIsExist(SMC_SIGNAL_EXPLAIN_FOLDER))
         FolderCreate(SMC_SIGNAL_EXPLAIN_FOLDER);
     }

   void RefreshPath()
     {
      m_path=SMC_SIGNAL_EXPLAIN_PREFIX+DayStamp()+SMC_SIGNAL_EXPLAIN_SUFFIX;
     }

   static bool OpenAppend(const string path, int &handle)
     {
      handle=FileOpen(path, FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI);
      if(handle==INVALID_HANDLE)
        {
         handle=FileOpen(path, FILE_WRITE|FILE_TXT|FILE_ANSI);
         if(handle==INVALID_HANDLE) return false;
         return true;
        }
      FileSeek(handle, 0, SEEK_END);
      return true;
     }

   bool WriteHeaderIfNew() const
     {
      if(FileIsExist(m_path)) return true;
      int h=FileOpen(m_path, FILE_WRITE|FILE_TXT|FILE_ANSI);
      if(h==INVALID_HANDLE) return false;
      FileWrite(h, "time\tsymbol\tstrategy\tdecision\texplanation");
      FileClose(h);
      return true;
     }

   void CountReason(const ENUM_REJECT_REASON reason)
     {
      int i=(int)reason;
      if(i<0 || i>=SMC_REJECT_REASON_COUNT) return;
      m_reasonCounts[i]++;
     }

   //--- one-line truncated note for LastRejection()
   static string Trim(const string s, const int maxLen)
     {
      if(StringLen(s)<=maxLen) return s;
      return StringSubstr(s, 0, maxLen);
     }

public:
   CSignalLogger()
     {
      m_cfg=NULL;
      m_log=NULL;
      m_approved=0;
      m_rejected=0;
      m_pendingCount=0;
      m_flushed=0;
      m_path="";
      m_initialised=false;
      m_lastRejection="";
      for(int i=0; i<SMC_REJECT_REASON_COUNT; i++) m_reasonCounts[i]=0;
      ArrayResize(m_pending, 0);
     }

   //--- lifecycle ---------------------------------------------------
   //  Never truncates the audit trail: it is append-only.
   //  Returns false only when cfg is NULL.
   bool Init(CSMCConfig *cfg, CSMCLogger *log)
     {
      m_cfg=cfg;
      m_log=log;
      m_approved=0;
      m_rejected=0;
      m_lastRejection="";
      m_pendingCount=0;
      m_flushed=0;
      for(int i=0; i<SMC_REJECT_REASON_COUNT; i++) m_reasonCounts[i]=0;
      ArrayResize(m_pending, 0);
      if(cfg==NULL)
        {
         m_initialised=false;
         if(m_log!=NULL) m_log.Error("SignalLogger", "Init called with a NULL config");
         return false;
        }
      EnsureFolder();
      RefreshPath();
      m_initialised=true;
      return true;
     }

   //--- record one evaluated setup ----------------------------------
   void Record(const SSignalRecord &r)
     {
      if(!m_initialised) return;

      if(r.decision==DECISION_APPROVED)
         m_approved++;
      else
         if(r.decision==DECISION_REJECTED)
           {
            m_rejected++;
            CountReason(r.rejectReason);
            m_lastRejection=Trim(Explain(r), SMC_REJECT_LAST_MAX);
           }
      //  DECISION_PENDING is a non-event: it is neither approved nor
      //  rejected, so it is not counted and not persisted.

      //--- structured journal / TSV (owned by CSMCLogger)
      if(m_log!=NULL) m_log.Signal(r);

      //--- human-readable explanation buffer
      if(r.decision==DECISION_PENDING) return;
      int n=ArrayResize(m_pending, m_pendingCount+1);
      if(n<0) return;
      m_pending[m_pendingCount]=r;
      m_pendingCount++;
     }

   //--- convenience: build a minimal rejection record and log it
   void Reject(const string symbol, const ENUM_ENTRY_TYPE type, const ENUM_TRADE_SIDE side,
               const ENUM_REJECT_REASON reason, const string note)
     {
      SSignalRecord r;
      // MQL5 structs have no constructors: zero every field explicitly.
      r.signalId           = SMC_ID_NONE;
      r.symbol             = symbol;
      r.timeframe          = PERIOD_CURRENT;
      r.entryType          = type;
      r.side               = side;
      r.htfBias            = STRUCT_UNKNOWN;
      r.structureId        = SMC_ID_NONE;
      r.poiId              = SMC_ID_NONE;
      r.liquidityId        = SMC_ID_NONE;
      r.obId               = SMC_ID_NONE;
      r.sweepConfirmed     = false;
      r.bosConfirmed       = false;
      r.chochConfirmed     = false;
      r.fvgValid           = false;
      r.obFresh            = false;
      r.session            = SESSION_OFF;
      r.riskPercent        = 0.0;
      r.state              = STRAT_REJECTED;
      r.decision           = DECISION_REJECTED;
      r.rejectReason       = reason;
      r.time               = TimeCurrent();
      r.note               = note;
      Record(r);
     }

   //--- counters ----------------------------------------------------
   int ApprovedCount() const { return m_approved; }
   int RejectedCount() const { return m_rejected; }

   int RejectionCount(const ENUM_REJECT_REASON reason) const
     {
      int i=(int)reason;
      if(i<0 || i>=SMC_REJECT_REASON_COUNT) return 0;
      return m_reasonCounts[i];
     }

   //--- last rejection, one-line explanation ("" when none)
   string LastRejection() const { return m_lastRejection; }

   //--- human readable one-line explanation -------------------------
   //  Contract: always contains symbol, strategy (entry type), HTF bias
   //  and decision; rejected setups additionally carry the reason.
   string Explain(const SSignalRecord &r) const
     {
      string s = "SYMBOL=" + (StringLen(r.symbol)>0 ? r.symbol : "?") +
                 " STRATEGY=" + SMCEntryTypeText(r.entryType) +
                 " SIDE=" + SMCSideText(r.side) +
                 " TF=" + EnumToString(r.timeframe) +
                 " BIAS=" + SMCStructureText(r.htfBias) +
                 " SESSION=" + SMCSessionText(r.session) +
                 " RISK=" + DoubleToString(r.riskPercent, 2) + "%" +
                 " STATE=" + SMCStrategyStateText(r.state) +
                 " DECISION=" + SMCDecisionText(r.decision);
      if(r.decision==DECISION_REJECTED)
         s += " REASON=" + SMCRejectText(r.rejectReason);
      if(StringLen(r.note)>0)
         s += " NOTE=" + r.note;
      return s;
     }

   //--- flush buffered explanations to the daily audit file ---------
   //  Respects cfg.EnableFileLogging. Keeps the pending window on
   //  failure so nothing is silently lost.
   bool Flush()
     {
      if(!m_initialised) return false;
      if(m_flushed>=m_pendingCount) return true;
      if(m_cfg!=NULL && !m_cfg.EnableFileLogging) return true;

      EnsureFolder();
      RefreshPath();
      if(!WriteHeaderIfNew())
        {
         if(m_log!=NULL) m_log.Warn("SignalLogger", "cannot create "+m_path);
         return false;
        }
      int h;
      if(!OpenAppend(m_path, h))
        {
         if(m_log!=NULL) m_log.Warn("SignalLogger", "cannot open "+m_path+" for append");
         return false;
        }
      for(int i=m_flushed; i<m_pendingCount; i++)
         FileWrite(h, TimeToString(m_pending[i].time, TIME_DATE|TIME_SECONDS)+"\t"+
                      m_pending[i].symbol+"\t"+
                      SMCEntryTypeText(m_pending[i].entryType)+"\t"+
                      SMCDecisionText(m_pending[i].decision)+"\t"+
                      Explain(m_pending[i]));
      FileClose(h);
      m_flushed=m_pendingCount;
      return true;
     }

   //--- introspection ----------------------------------------------
   bool   Initialised() const { return m_initialised; }
   string Path() const { return m_path; }
   int    Pending() const { return m_pendingCount-m_flushed; }
  };

#endif // SMC_SIGNALLOGGER_MQH
//+------------------------------------------------------------------+
