//+------------------------------------------------------------------+
//|                                                TradeJournal.mqh  |
//|  SMC Multi-Symbol EA — durable per-trade journal (spec §11).      |
//|                                                                  |
//|  One journal entry is written for every trade lifecycle event:    |
//|  OPEN, SCALE_IN, PARTIAL_CLOSE, MODIFY_SL, CLOSE, REJECT.         |
//|  Entries are kept in memory so the EA can query and report on     |
//|  them at any time, and are appended to                          |
//|  MQL5/Files/SMC/journal_<YYYYMMDD>.tsv by Flush().                |
//|                                                                  |
//|  This module only RECORDS and REPORTS. It never decides trades.   |
//|                                                                  |
//|  STATISTICS DEFINITIONS (reporting conventions, not trading rules)|
//|    * A "realised trade" is a journal entry whose event is CLOSE   |
//|      or PARTIAL_CLOSE: both events realise money on the account.  |
//|      OPEN / SCALE_IN / MODIFY_SL / REJECT are never counted.      |
//|    * GrossLoss() and LargestLoss() are returned as POSITIVE       |
//|      magnitudes so that ProfitFactor()==GrossProfit()/GrossLoss() |
//|      reads naturally. LargestWin() is a positive number.          |
//|    * WinRate() is computed over DECISIVE trades (wins+losses);    |
//|      break-even trades are counted by ClosedTrades() but never    |
//|      counted as a win or a loss.                                  |
//|    * MaxDrawdown() is the maximum peak-to-trough drop of the      |
//|      cumulative realised-P&L curve, expressed in account money    |
//|      and returned as a positive magnitude. The curve starts at    |
//|      0 (starting equity is the reference, not a cash amount).      |
//|    * ProfitFactor() is unbounded when there are no losing trades; |
//|      it is capped at SMC_PROFIT_FACTOR_MAX to keep downstream     |
//|      arithmetic finite. With no realised trades it is 0.0.        |
//+------------------------------------------------------------------+
#ifndef SMC_TRADEJOURNAL_MQH
#define SMC_TRADEJOURNAL_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/Config.mqh>

//--- journal location inside the MQL5/Files sandbox (spec §11)
#define SMC_JOURNAL_FOLDER       "SMC"
#define SMC_JOURNAL_FILE_PREFIX  "SMC\\journal_"
#define SMC_JOURNAL_FILE_SUFFIX  ".tsv"

//--- event tokens (contract: callers pass exactly these strings)
#define SMC_EVENT_OPEN           "OPEN"
#define SMC_EVENT_SCALE_IN       "SCALE_IN"
#define SMC_EVENT_PARTIAL_CLOSE  "PARTIAL_CLOSE"
#define SMC_EVENT_MODIFY_SL      "MODIFY_SL"
#define SMC_EVENT_CLOSE          "CLOSE"
#define SMC_EVENT_REJECT         "REJECT"

//--- profit factor is meaningless without losses; keep it finite
#define SMC_PROFIT_FACTOR_MAX    999.0

//+------------------------------------------------------------------+
//| One immutable journal record (value type, no dynamic arrays).    |
//+------------------------------------------------------------------+
struct SJournalEntry
  {
   SMCId                 campaignId;   // campaign that owns the trade
   SMCId                 signalId;     // signal that created it
   string                symbol;
   ENUM_ENTRY_TYPE       entryType;
   ENUM_TRADE_SIDE       side;
   string                event;        // OPEN, SCALE_IN, PARTIAL_CLOSE, MODIFY_SL, CLOSE, REJECT
   ulong                 ticket;
   double                volume;
   double                price;
   double                stop;
   double                takeProfit;
   double                riskMoney;    // planned loss at the stop
   double                profit;       // realised money for CLOSE/PARTIAL_CLOSE, else 0
   datetime              time;
   string                note;
  };

//+------------------------------------------------------------------+
//| Trade journal                                                    |
//+------------------------------------------------------------------+
class CTradeJournal
  {
private:
   SJournalEntry  m_entries[];
   int            m_count;
   int            m_flushed;      // entries[0..m_flushed-1] already on disk
   CSMCConfig    *m_cfg;
   CSMCLogger    *m_log;
   string         m_path;
   bool           m_initialised;

   //--- helpers -----------------------------------------------------
   static string DayStamp()
     {
      // yyyy.mm.dd -> yyyymmdd (filesystem friendly, sortable)
      string d=TimeToString(TimeCurrent(), TIME_DATE);
      StringReplace(d, ".", "");
      return d;
     }

   static bool IsRealisedEvent(const string ev)
     {
      return(ev==SMC_EVENT_CLOSE || ev==SMC_EVENT_PARTIAL_CLOSE);
     }

   //--- mirror of the logger's convention: create the SMC\ folder once.
   //    FolderCreate() is the only native MQL5 way to create a sandbox dir.
   static void EnsureFolder()
     {
      if(!FileIsExist(SMC_JOURNAL_FOLDER))
         FolderCreate(SMC_JOURNAL_FOLDER);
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

   void RefreshPath()
     {
      m_path=SMC_JOURNAL_FILE_PREFIX+DayStamp()+SMC_JOURNAL_FILE_SUFFIX;
     }

   //--- write the column header exactly once per daily file
   bool WriteHeaderIfNew() const
     {
      if(FileIsExist(m_path)) return true;
      int h=FileOpen(m_path, FILE_WRITE|FILE_TXT|FILE_ANSI);
      if(h==INVALID_HANDLE) return false;
      FileWrite(h, "campaignId\tsignalId\ttime\tsymbol\tstrategy\tside\tevent\tticket\tvolume\tprice\tstop\ttakeProfit\triskMoney\tprofit\tnote");
      FileClose(h);
      return true;
     }

   string LineFor(const SJournalEntry &e) const
     {
      return(IntegerToString((long)e.campaignId)+"\t"+
             IntegerToString((long)e.signalId)+"\t"+
             TimeToString(e.time, TIME_DATE|TIME_SECONDS)+"\t"+
             e.symbol+"\t"+
             SMCEntryTypeText(e.entryType)+"\t"+
             SMCSideText(e.side)+"\t"+
             e.event+"\t"+
             IntegerToString((long)e.ticket)+"\t"+
             DoubleToString(e.volume, 2)+"\t"+
             DoubleToString(e.price, _Digits)+"\t"+
             DoubleToString(e.stop, _Digits)+"\t"+
             DoubleToString(e.takeProfit, _Digits)+"\t"+
             DoubleToString(e.riskMoney, 2)+"\t"+
             DoubleToString(e.profit, 2)+"\t"+
             e.note);
     }

   //--- realised-P&L accessors --------------------------------------
   double SumRealised() const
     {
      double sum=0.0;
      for(int i=0; i<m_count; i++)
         if(IsRealisedEvent(m_entries[i].event)) sum+=m_entries[i].profit;
      return sum;
     }

public:
   CTradeJournal()
     {
      m_count=0;
      m_flushed=0;
      m_cfg=NULL;
      m_log=NULL;
      m_path="";
      m_initialised=false;
      ArrayResize(m_entries, 0);
     }

   //--- lifecycle ---------------------------------------------------
   //  Init never truncates an existing journal: the file is durable and
   //  append-only across restarts. Returns false only when cfg is NULL.
   bool Init(CSMCConfig *cfg, CSMCLogger *log)
     {
      m_cfg=cfg;
      m_log=log;
      m_count=0;
      m_flushed=0;
      ArrayResize(m_entries, 0);
      if(cfg==NULL)
        {
         m_initialised=false;
         if(m_log!=NULL) m_log.Error("TradeJournal", "Init called with a NULL config");
         return false;
        }
      EnsureFolder();
      RefreshPath();
      m_initialised=true;
      return true;
     }

   //--- write path --------------------------------------------------
   void Append(const SJournalEntry &e)
     {
      if(!m_initialised) return;   // refuse to grow without Init
      int n=ArrayResize(m_entries, m_count+1);
      if(n<0) return;
      m_entries[m_count]=e;
      m_count++;
     }

   int Count() const { return m_count; }

   bool Get(const int i, SJournalEntry &out) const
     {
      if(i<0 || i>=m_count) return false;
      out=m_entries[i];
      return true;
     }

   //--- Flush pending entries to the daily TSV file.
   //  Returns true when everything is durable (or there was nothing to
   //  write / file logging is disabled). On failure the pending window is
   //  kept so a later Flush() retries instead of losing records.
   bool Flush()
     {
      if(!m_initialised) return false;
      if(m_flushed>=m_count) return true;
      if(m_cfg!=NULL && !m_cfg.EnableFileLogging)
        {
         // File logging disabled: entries stay queryable in memory.
         return true;
        }
      EnsureFolder();
      RefreshPath();
      if(!WriteHeaderIfNew())
        {
         if(m_log!=NULL) m_log.Warn("TradeJournal", "cannot create "+m_path);
         return false;
        }
      int h;
      if(!OpenAppend(m_path, h))
        {
         if(m_log!=NULL) m_log.Warn("TradeJournal", "cannot open "+m_path+" for append");
         return false;
        }
      for(int i=m_flushed; i<m_count; i++)
         FileWrite(h, LineFor(m_entries[i]));
      FileClose(h);
      m_flushed=m_count;
      return true;
     }

   //--- filtering ---------------------------------------------------
   int CountBySymbol(const string symbol) const
     {
      int c=0;
      for(int i=0; i<m_count; i++)
         if(m_entries[i].symbol==symbol) c++;
      return c;
     }

   //--- statistics over realised trades only ------------------------
   int ClosedTrades() const
     {
      int c=0;
      for(int i=0; i<m_count; i++)
         if(IsRealisedEvent(m_entries[i].event)) c++;
      return c;
     }

   double GrossProfit() const
     {
      double sum=0.0;
      for(int i=0; i<m_count; i++)
         if(IsRealisedEvent(m_entries[i].event) && m_entries[i].profit>0.0)
            sum+=m_entries[i].profit;
      return sum;
     }

   //--- positive magnitude: total money lost on losing trades
   double GrossLoss() const
     {
      double sum=0.0;
      for(int i=0; i<m_count; i++)
         if(IsRealisedEvent(m_entries[i].event) && m_entries[i].profit<0.0)
            sum+=MathAbs(m_entries[i].profit);
      return sum;
     }

   double NetProfit() const { return SumRealised(); }

   double ProfitFactor() const
     {
      if(ClosedTrades()==0) return 0.0;
      double gp=GrossProfit();
      double gl=GrossLoss();
      if(gl<=0.0)
         return(gp>0.0 ? SMC_PROFIT_FACTOR_MAX : 0.0);
      return gp/gl;
     }

   int Wins() const
     {
      int c=0;
      for(int i=0; i<m_count; i++)
         if(IsRealisedEvent(m_entries[i].event) && m_entries[i].profit>0.0) c++;
      return c;
     }

   int Losses() const
     {
      int c=0;
      for(int i=0; i<m_count; i++)
         if(IsRealisedEvent(m_entries[i].event) && m_entries[i].profit<0.0) c++;
      return c;
     }

   //--- wins / (wins+losses); break-even trades are excluded
   double WinRate() const
     {
      int w=Wins();
      int l=Losses();
      int decisive=w+l;
      if(decisive<=0) return 0.0;
      return (double)w/(double)decisive;
     }

   //--- peak-to-trough drop of the cumulative realised-P&L curve
   double MaxDrawdown() const
     {
      double equity=0.0;
      double peak=0.0;
      double maxDd=0.0;
      for(int i=0; i<m_count; i++)
        {
         if(!IsRealisedEvent(m_entries[i].event)) continue;
         equity+=m_entries[i].profit;
         if(equity>peak) peak=equity;
         double dd=peak-equity;
         if(dd>maxDd) maxDd=dd;
        }
      return maxDd;
     }

   double LargestWin() const
     {
      double best=0.0;
      for(int i=0; i<m_count; i++)
         if(IsRealisedEvent(m_entries[i].event) && m_entries[i].profit>best)
            best=m_entries[i].profit;
      return best;
     }

   //--- positive magnitude of the worst realised loss
   double LargestLoss() const
     {
      double worst=0.0;
      for(int i=0; i<m_count; i++)
        {
         if(!IsRealisedEvent(m_entries[i].event)) continue;
         double m=MathAbs(MathMin(0.0, m_entries[i].profit));
         if(m>worst) worst=m;
        }
      return worst;
     }

   //--- introspection ----------------------------------------------
   bool   Initialised() const { return m_initialised; }
   string Path() const { return m_path; }
  };

#endif // SMC_TRADEJOURNAL_MQH
//+------------------------------------------------------------------+
