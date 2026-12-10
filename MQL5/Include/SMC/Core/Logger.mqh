//+------------------------------------------------------------------+
//|                                                       Logger.mqh |
//|  Structured logger + signal explanation writer (spec §11).        |
//|                                                                  |
//|  Every evaluated setup must produce an explanation. Logs are      |
//|  written both to the MT5 Experts journal and to a structured      |
//|  tab-separated file under MQL5/Files/SMC/ so trades and rejections|
//|  can be audited after the fact.                                   |
//+------------------------------------------------------------------+
#ifndef SMC_LOGGER_MQH
#define SMC_LOGGER_MQH

#include "Types.mqh"
#include "EnumText.mqh"

enum ENUM_LOG_LEVEL
  {
   LOG_LEVEL_DEBUG = 0,
   LOG_LEVEL_INFO  = 1,
   LOG_LEVEL_WARN  = 2,
   LOG_LEVEL_ERROR = 3,
   LOG_LEVEL_NONE  = 4
  };

class CSMCLogger
  {
private:
   ENUM_LOG_LEVEL m_level;
   bool           m_toFile;
   bool           m_initialised;
   string         m_logPath;
   string         m_signalPath;
   string         m_journalPath;
   string         m_module;
   int            m_seq;

   string TimeStamp(const datetime t) const
     {
      return TimeToString(t, TIME_DATE|TIME_SECONDS);
     }

   bool OpenAppend(const string path, int &handle)
     {
      handle = FileOpen(path, FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI);
      if(handle==INVALID_HANDLE)
        {
         // Fall back to creating the file.
         handle = FileOpen(path, FILE_WRITE|FILE_TXT|FILE_ANSI);
         if(handle==INVALID_HANDLE) return false;
         return true;
        }
      FileSeek(handle, 0, SEEK_END);
      return true;
     }

   void EnsureFolders()
     {
      // MQL5/Files/SMC may not exist on first run.
      if(!FileIsExist("SMC", FILE_COMMON))
        {
         // FileOpen cannot create directories; MT5 creates the folder lazily.
        }
     }

   void Emit(const ENUM_LOG_LEVEL level, const string text)
     {
      if(level<m_level || m_level==LOG_LEVEL_NONE) return;
      string line = TimeStamp(TimeCurrent()) + " [" + LevelText(level) + "] [" + m_module + "] " + text;
      Print(line);
      if(m_toFile && m_initialised)
        {
         int h;
         if(OpenAppend(m_logPath, h))
           {
            FileWrite(h, line);
            FileClose(h);
           }
        }
     }

public:
   CSMCLogger() { m_level=LOG_LEVEL_INFO; m_toFile=true; m_initialised=false; m_module="SMC"; m_seq=0; }

   static string LevelText(const ENUM_LOG_LEVEL l)
     {
      switch(l)
        {
         case LOG_LEVEL_DEBUG: return "DEBUG";
         case LOG_LEVEL_INFO:  return "INFO";
         case LOG_LEVEL_WARN:  return "WARN";
         case LOG_LEVEL_ERROR: return "ERROR";
         default:              return "NONE";
        }
     }

   //--- lifecycle ---------------------------------------------------
   bool Init(const string module, const ENUM_LOG_LEVEL level, const bool toFile)
     {
      m_module = module;
      m_level  = level;
      m_toFile = toFile;
      m_seq    = 0;
      string day = TimeToString(TimeCurrent(), TIME_DATE);
      StringReplace(day, ".", "");
      m_logPath     = "SMC\\log_" + day + ".tsv";
      m_signalPath  = "SMC\\signals_" + day + ".tsv";
      m_journalPath = "SMC\\journal_" + day + ".tsv";
      m_initialised = true;

      if(m_toFile)
        {
         // Create headers once per day file.
         if(!FileIsExist(m_signalPath))
           {
            int h=FileOpen(m_signalPath, FILE_WRITE|FILE_TXT|FILE_ANSI);
            if(h!=INVALID_HANDLE)
              {
               FileWrite(h, "signalId\ttime\tsymbol\ttimeframe\tstrategy\tside\thtfBias\tstructureId\tpoiId\tliquidityId\tobId\tsweep\tbos\tchoch\tfvg\tobFresh\tsession\triskPercent\tstate\tdecision\treason\tnote");
               FileClose(h);
              }
           }
         if(!FileIsExist(m_journalPath))
           {
            int h=FileOpen(m_journalPath, FILE_WRITE|FILE_TXT|FILE_ANSI);
            if(h!=INVALID_HANDLE)
              {
               FileWrite(h, "campaignId\ttime\tsymbol\tstrategy\tside\tevent\tticket\tvolume\tprice\tstop\triskMoney\tstate\tnote");
               FileClose(h);
              }
           }
        }
      return true;
     }

   void SetLevel(const ENUM_LOG_LEVEL l) { m_level=l; }
   ENUM_LOG_LEVEL Level() const { return m_level; }
   void SetModule(const string m) { m_module=m; }

   //--- basic logging ----------------------------------------------
   void Debug(const string m) { Emit(LOG_LEVEL_DEBUG, m); }
   void Info(const string m)  { Emit(LOG_LEVEL_INFO,  m); }
   void Warn(const string m)  { Emit(LOG_LEVEL_WARN,  m); }
   void Error(const string m) { Emit(LOG_LEVEL_ERROR, m); }

   void Info(const string module, const string m) { string s=m_module; m_module=module; Emit(LOG_LEVEL_INFO,m); m_module=s; }
   void Warn(const string module, const string m) { string s=m_module; m_module=module; Emit(LOG_LEVEL_WARN,m); m_module=s; }
   void Error(const string module, const string m){ string s=m_module; m_module=module; Emit(LOG_LEVEL_ERROR,m); m_module=s; }

   //--- signal explanation (spec §11) ------------------------------
   void Signal(const SSignalRecord &r)
     {
      m_seq++;
      // Journal line, always printed even when file logging is off.
      string text =
         "Symbol=" + r.symbol +
         " Strategy=" + SMCEntryTypeText(r.entryType) +
         " Side=" + SMCSideText(r.side) +
         " HTF=" + SMCStructureText(r.htfBias) +
         " POI=" + IntegerToString((long)r.poiId) +
         " LIQ=" + IntegerToString((long)r.liquidityId) +
         " Sweep=" + (r.sweepConfirmed?"CONFIRMED":"NO") +
         " BOS=" + (r.bosConfirmed?"CONFIRMED":"NO") +
         " CHoCH=" + (r.chochConfirmed?"CONFIRMED":"NO") +
         " FVG=" + (r.fvgValid?"VALID":"NO") +
         " OB=" + IntegerToString((long)r.obId) +
         " Fresh=" + (r.obFresh?"FRESH":"NOT_FRESH") +
         " Session=" + SMCSessionText(r.session) +
         " Risk=" + DoubleToString(r.riskPercent,2) + "%" +
         " State=" + SMCStrategyStateText(r.state) +
         " Decision=" + SMCDecisionText(r.decision) +
         (r.decision==DECISION_REJECTED ? (" Reason=" + SMCRejectText(r.rejectReason)) : "");
      Emit(LOG_LEVEL_INFO, text);

      if(!m_toFile || !m_initialised) return;
      int h;
      if(OpenAppend(m_signalPath, h))
        {
         FileWrite(h,
                   IntegerToString((long)r.signalId), TimeStamp(r.time), r.symbol,
                   EnumToString(r.timeframe), SMCEntryTypeText(r.entryType), SMCSideText(r.side),
                   SMCStructureText(r.htfBias), IntegerToString((long)r.structureId),
                   IntegerToString((long)r.poiId), IntegerToString((long)r.liquidityId),
                   IntegerToString((long)r.obId),
                   (r.sweepConfirmed?"1":"0"), (r.bosConfirmed?"1":"0"),
                   (r.chochConfirmed?"1":"0"), (r.fvgValid?"1":"0"), (r.obFresh?"1":"0"),
                   SMCSessionText(r.session), DoubleToString(r.riskPercent,2),
                   SMCStrategyStateText(r.state), SMCDecisionText(r.decision),
                   SMCRejectText(r.rejectReason), r.note);
         FileClose(h);
        }
     }

   void Rejection(const SSignalRecord &r)
     {
      SSignalRecord c=r;
      c.decision=DECISION_REJECTED;
      Signal(c);
     }

   //--- campaign journal -------------------------------------------
   void Journal(const SMCId campaignId, const string symbol, const ENUM_ENTRY_TYPE type,
                const ENUM_TRADE_SIDE side, const string event, const ulong ticket,
                const double volume, const double price, const double stop,
                const double riskMoney, const ENUM_CAMPAIGN_STATE state, const string note)
     {
      string text = "CAMPAIGN " + IntegerToString((long)campaignId) + " " + symbol + " " +
                    SMCEntryTypeText(type) + " " + SMCSideText(side) + " " + event +
                    " ticket=" + IntegerToString((long)ticket) +
                    " vol=" + DoubleToString(volume,2) +
                    " price=" + DoubleToString(price,_Digits) +
                    " sl=" + DoubleToString(stop,_Digits) +
                    " risk=" + DoubleToString(riskMoney,2) +
                    " state=" + SMCCampaignStateText(state) +
                    (note!="" ? (" note="+note) : "");
      Emit(LOG_LEVEL_INFO, text);

      if(!m_toFile || !m_initialised) return;
      int h;
      if(OpenAppend(m_journalPath, h))
        {
         FileWrite(h, IntegerToString((long)campaignId), TimeStamp(TimeCurrent()), symbol,
                   SMCEntryTypeText(type), SMCSideText(side), event,
                   IntegerToString((long)ticket), DoubleToString(volume,2),
                   DoubleToString(price,_Digits), DoubleToString(stop,_Digits),
                   DoubleToString(riskMoney,2), SMCCampaignStateText(state), note);
         FileClose(h);
        }
     }

   //--- state transition logging (spec §8) -------------------------
   void StateTransition(const string symbol, const ENUM_ENTRY_TYPE type,
                        const ENUM_STRATEGY_STATE from, const ENUM_STRATEGY_STATE to,
                        const string precondition, const string output)
     {
      Emit(LOG_LEVEL_INFO, symbol + " " + SMCEntryTypeText(type) + " transition " +
           SMCStrategyStateText(from) + " -> " + SMCStrategyStateText(to) +
           " | pre=" + precondition + " | out=" + output);
     }

   void CampaignTransition(const SMCId id, const ENUM_CAMPAIGN_STATE from,
                           const ENUM_CAMPAIGN_STATE to, const string note)
     {
      Emit(LOG_LEVEL_INFO, "campaign " + IntegerToString((long)id) + " " +
           SMCCampaignStateText(from) + " -> " + SMCCampaignStateText(to) + " | " + note);
     }

   void Flush()
     {
      // Files are opened/closed per write so there is nothing to flush.
     }
  };

#endif // SMC_LOGGER_MQH
//+------------------------------------------------------------------+
