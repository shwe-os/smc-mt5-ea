//+------------------------------------------------------------------+
//|                                            RecoveryManager.mqh   |
//|  SMC Multi-Symbol EA — persistence + restart recovery (spec §9).  |
//|                                                                  |
//|  WHAT IS PERSISTED                                                |
//|   * campaign records   (C) — id, symbol, type, side, state,        |
//|                            budget, current risk, stop, entry,      |
//|                            OB state blob, note                    |
//|   * OB first-touch mitigation (O) — spec §9 / STR-018: a mitigated  |
//|                            OB must stay mitigated across a restart |
//|   * scale-in markers   (S) — stop a scale-in from being repeated    |
//|                            after a reconnect / restart              |
//|                                                                  |
//|  FILE FORMAT                                                      |
//|   Plain tab-separated text, ONE COMPLETE RECORD PER LINE, written  |
//|   with FileWrite and read with FileReadString.                     |
//|                                                                  |
//|   MQL5 cannot write-temp-then-rename, so crash tolerance is         |
//|   achieved differently:                                            |
//|     - records are only ever APPENDED, and a record is only written  |
//|       after it is complete in memory;                              |
//|     - the reader validates the exact field count of every line and  |
//|       SKIPS (and counts) any line that does not match, so a        |
//|       half-written trailing line from a crash is ignored;           |
//|     - the newest line for a key WINS (append-only journal), so a     |
//|       crash between two records can lose at most that one update,   |
//|       never corrupt the whole state.                                |
//|     - Compact() rewrites the journal from the in-memory state        |
//|       (last value per key) and can be called from OnDeinit.         |
//|                                                                  |
//|  RECOVERY RULES (spec §9)                                         |
//|   * THE BROKER IS AUTHORITATIVE. A persisted campaign with no       |
//|     matching broker position, or a broker position that cannot be    |
//|     attributed to a persisted campaign, marks the symbol            |
//|     RECOVERY_REQUIRED and blocks NEW entries for it.                |
//|   * Evidence is never deleted silently: a campaign that becomes      |
//|     RECOVERY_REQUIRED is persisted in that state and the reason is   |
//|     kept in RecoveryDetail() and the log.                           |
//+------------------------------------------------------------------+
#ifndef SMC_RECOVERY_MANAGER_MQH
#define SMC_RECOVERY_MANAGER_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Constants.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Core/Ids.mqh>

//--- persistence location: MQL5/Files/SMC/recovery_<magic>.dat
#define SMC_RECOVERY_DIR            "SMC"
#define SMC_RECOVERY_FILE_PREFIX    "recovery_"
#define SMC_RECOVERY_FILE_EXT       ".dat"

//--- record tags and exact field counts (crash-tolerance contract)
#define SMC_REC_TAG_CAMPAIGN        "C"
#define SMC_REC_TAG_OB              "O"
#define SMC_REC_TAG_SCALEIN         "S"
#define SMC_REC_FIELDS_CAMPAIGN     13
#define SMC_REC_FIELDS_OB           10
#define SMC_REC_FIELDS_OB_LEGACY     7
#define SMC_REC_FIELDS_SCALEIN      4

//--- empty strings are encoded so a record always has its exact field count
//  (an empty field would rely on the parser keeping empty split tokens).
#define SMC_REC_EMPTY_TOKEN         "~"

//+------------------------------------------------------------------+
//| Persisted campaign record                                        |
//+------------------------------------------------------------------+
struct SRecoveryCampaign
  {
   SMCId                 campaignId;
   string                symbol;
   ENUM_ENTRY_TYPE       type;
   ENUM_TRADE_SIDE       side;
   ENUM_CAMPAIGN_STATE   state;
   double                budgetMoney;
   double                currentRiskMoney;
   double                stopPrice;
   double                initialEntry;
   string                obStateBlob;
   string                note;
   datetime              updatedAt;
  };

//+------------------------------------------------------------------+
//| Persisted OB first-touch mitigation (spec §9 / STR-018)           |
//+------------------------------------------------------------------+
struct SRecoveryObMitigation
  {
   SMCId     obId;
   string    symbol;
   //--- ZONE IDENTITY: the stable cross-restart key. A manager-local id is not
   //    stable, so mitigation is matched on (symbol, obTime, high, low).
   datetime  obTime;
   double    obHigh;
   double    obLow;
   datetime  mitigatedTime;
   double    mitigationPrice;
   int       touchCount;
   datetime  updatedAt;
  };

//+------------------------------------------------------------------+
//| Persisted scale-in marker (no duplicate scale-ins after restart)  |
//+------------------------------------------------------------------+
struct SRecoveryScaleInMarker
  {
   SMCId     campaignId;
   string    key;
   datetime  updatedAt;
  };

//+------------------------------------------------------------------+
//| CRecoveryManager                                                 |
//+------------------------------------------------------------------+
class CRecoveryManager
  {
private:
   CSMCConfig      *m_cfg;
   CSMCLogger      *m_log;
   CSMCIdGenerator *m_ids;

   string  m_file;
   bool    m_initialised;
   bool    m_loaded;

   SRecoveryCampaign     m_camps[];
   int                   m_campCount;
   SRecoveryObMitigation m_obs[];
   int                   m_obCount;
   SRecoveryScaleInMarker m_markers[];
   int                   m_markerCount;

   //--- recovery flags (per symbol, with the reason kept for the UI/log)
   string  m_recSymbols[];
   string  m_recReasons[];
   int     m_recCount;
   string  m_detail;
   int     m_skippedLines;
   int     m_lastError;

   //--- string field encoding --------------------------------------
   static string Sanitize(const string s)
     {
      string r=s;
      StringReplace(r, "\t", " ");
      StringReplace(r, "\r", " ");
      StringReplace(r, "\n", " ");
      return r;
     }

   static string EncodeField(const string s)
     {
      string r=Sanitize(s);
      return (StringLen(r)==0 ? SMC_REC_EMPTY_TOKEN : r);
     }

   static string DecodeField(const string s)
     {
      return (s==SMC_REC_EMPTY_TOKEN ? "" : s);
     }

   static string Join(const string &fields[])
     {
      string line="";
      int n=ArraySize(fields);
      for(int i=0; i<n; i++)
         line += (i==0 ? "" : "\t") + fields[i];
      return line;
     }

   static string TrimLine(const string s)
     {
      string r=s;
      //--- trailing CR/LF/space (a text reader may keep the '\r' of '\r\n')
      while(StringLen(r)>0)
        {
         ushort c=StringGetCharacter(r, StringLen(r)-1);
         if(c=='\r' || c=='\n' || c==' ') r=StringSubstr(r, 0, StringLen(r)-1);
         else break;
        }
      //--- leading CR/LF (defensive: some readers leave the terminator at the
      //    start of the following read, which would corrupt the tag field)
      while(StringLen(r)>0)
        {
         ushort c=StringGetCharacter(r, 0);
         if(c=='\r' || c=='\n' || c==' ') r=StringSubstr(r, 1);
         else break;
        }
      return r;
     }

   //--- lookups -----------------------------------------------------
   int CampIndex(const SMCId id) const
     {
      for(int i=0; i<m_campCount; i++)
         if(m_camps[i].campaignId==id) return i;
      return -1;
     }

   int ObIndex(const SMCId id) const
     {
      for(int i=0; i<m_obCount; i++)
         if(m_obs[i].obId==id) return i;
      return -1;
     }

   int MarkerIndex(const SMCId campaignId, const string key) const
     {
      for(int i=0; i<m_markerCount; i++)
         if(m_markers[i].campaignId==campaignId && m_markers[i].key==key) return i;
      return -1;
     }

   //--- file append (complete line only) ---------------------------
   bool AppendLine(const string line)
     {
      int h=FileOpen(m_file, FILE_READ|FILE_WRITE|FILE_TXT|FILE_ANSI, '\n');
      if(h==INVALID_HANDLE)
        {
         h=FileOpen(m_file, FILE_WRITE|FILE_TXT|FILE_ANSI, '\n');
         if(h==INVALID_HANDLE)
           {
            m_lastError=GetLastError();
            if(m_log!=NULL)
               m_log.Error("recovery", "cannot open "+m_file+" for append: err="+
                           IntegerToString(m_lastError));
            return false;
           }
        }
      else
         FileSeek(h, 0, SEEK_END);

      FileWrite(h, line);
      FileClose(h);
      return true;
     }

   //--- one journal record -> in-memory state (last line wins) -----
   bool ParseRecord(const string line)
     {
      string f[];
      int n=StringSplit(line, '\t', f);
      if(n<1) { m_skippedLines++; return false; }

      string tag=f[0];

      if(tag==SMC_REC_TAG_CAMPAIGN)
        {
         if(n!=SMC_REC_FIELDS_CAMPAIGN)
           {
            m_skippedLines++;
            if(m_log!=NULL)
               m_log.Warn("recovery", "skipping malformed campaign record (fields="+
                          IntegerToString(n)+", expected="+
                          IntegerToString(SMC_REC_FIELDS_CAMPAIGN)+")");
            return false;
           }
         SRecoveryCampaign c;
         c.campaignId      =(SMCId)StringToInteger(f[1]);
         c.symbol          =DecodeField(f[2]);
         c.type            =(ENUM_ENTRY_TYPE)StringToInteger(f[3]);
         c.side            =(ENUM_TRADE_SIDE)StringToInteger(f[4]);
         c.state           =(ENUM_CAMPAIGN_STATE)StringToInteger(f[5]);
         c.budgetMoney     =StringToDouble(f[6]);
         c.currentRiskMoney=StringToDouble(f[7]);
         c.stopPrice       =StringToDouble(f[8]);
         c.initialEntry    =StringToDouble(f[9]);
         c.obStateBlob     =DecodeField(f[10]);
         c.note            =DecodeField(f[11]);
         c.updatedAt       =(datetime)StringToInteger(f[12]);
         UpsertCampaign(c);
         return true;
        }

      if(tag==SMC_REC_TAG_OB)
        {
         SRecoveryObMitigation o;
         if(n==SMC_REC_FIELDS_OB)
           {
            o.obId           =(SMCId)StringToInteger(f[1]);
            o.symbol         =DecodeField(f[2]);
            o.obTime         =(datetime)StringToInteger(f[3]);
            o.obHigh         =StringToDouble(f[4]);
            o.obLow          =StringToDouble(f[5]);
            o.mitigatedTime  =(datetime)StringToInteger(f[6]);
            o.mitigationPrice=StringToDouble(f[7]);
            o.touchCount     =(int)StringToInteger(f[8]);
            o.updatedAt      =(datetime)StringToInteger(f[9]);
           }
         else if(n==SMC_REC_FIELDS_OB_LEGACY)
           {
            // Legacy record: no zone identity, so it cannot match a future OB.
            // Kept (not dropped) for the audit trail.
            o.obId           =(SMCId)StringToInteger(f[1]);
            o.symbol         =DecodeField(f[2]);
            o.obTime         =0;
            o.obHigh         =0.0;
            o.obLow          =0.0;
            o.mitigatedTime  =(datetime)StringToInteger(f[3]);
            o.mitigationPrice=StringToDouble(f[4]);
            o.touchCount     =(int)StringToInteger(f[5]);
            o.updatedAt      =(datetime)StringToInteger(f[6]);
           }
         else
           {
            m_skippedLines++;
            if(m_log!=NULL)
               m_log.Warn("recovery", "skipping malformed OB mitigation record (fields="+
                          IntegerToString(n)+", expected="+IntegerToString(SMC_REC_FIELDS_OB)+")");
            return false;
           }
         UpsertOb(o);
         return true;
        }

      if(tag==SMC_REC_TAG_SCALEIN)
        {
         if(n!=SMC_REC_FIELDS_SCALEIN)
           {
            m_skippedLines++;
            if(m_log!=NULL)
               m_log.Warn("recovery", "skipping malformed scale-in marker (fields="+
                          IntegerToString(n)+", expected="+
                          IntegerToString(SMC_REC_FIELDS_SCALEIN)+")");
            return false;
           }
         SRecoveryScaleInMarker s;
         s.campaignId=(SMCId)StringToInteger(f[1]);
         s.key       =DecodeField(f[2]);
         s.updatedAt =(datetime)StringToInteger(f[3]);
         UpsertMarker(s);
         return true;
        }

      //--- unknown tag: keep reading (forward compatible), count it
      m_skippedLines++;
      return false;
     }

   void UpsertCampaign(const SRecoveryCampaign &c)
     {
      int i=CampIndex(c.campaignId);
      if(i<0)
        {
         m_campCount++;
         ArrayResize(m_camps, m_campCount);
         m_camps[m_campCount-1]=c;
         return;
        }
      m_camps[i]=c;
     }

   void UpsertOb(const SRecoveryObMitigation &o)
     {
      int i=ObIndex(o.obId);
      if(i<0)
        {
         m_obCount++;
         ArrayResize(m_obs, m_obCount);
         m_obs[m_obCount-1]=o;
         return;
        }
      m_obs[i]=o;
     }

   void UpsertMarker(const SRecoveryScaleInMarker &s)
     {
      int i=MarkerIndex(s.campaignId, s.key);
      if(i<0)
        {
         m_markerCount++;
         ArrayResize(m_markers, m_markerCount);
         m_markers[m_markerCount-1]=s;
         return;
        }
      m_markers[i]=s;
     }

   string CampaignLine(const SRecoveryCampaign &c) const
     {
      string f[SMC_REC_FIELDS_CAMPAIGN];
      f[0] =SMC_REC_TAG_CAMPAIGN;
      f[1] =IntegerToString((long)c.campaignId);
      f[2] =EncodeField(c.symbol);
      f[3] =IntegerToString((int)c.type);
      f[4] =IntegerToString((int)c.side);
      f[5] =IntegerToString((int)c.state);
      f[6] =DoubleToString(c.budgetMoney, 8);
      f[7] =DoubleToString(c.currentRiskMoney, 8);
      f[8] =DoubleToString(c.stopPrice, 8);
      f[9] =DoubleToString(c.initialEntry, 8);
      f[10]=EncodeField(c.obStateBlob);
      f[11]=EncodeField(c.note);
      f[12]=IntegerToString((long)c.updatedAt);
      return Join(f);
     }

   string ObLine(const SRecoveryObMitigation &o) const
     {
      string f[SMC_REC_FIELDS_OB];
      f[0]=SMC_REC_TAG_OB;
      f[1]=IntegerToString((long)o.obId);
      f[2]=EncodeField(o.symbol);
      f[3]=IntegerToString((long)o.obTime);
      f[4]=DoubleToString(o.obHigh, 8);
      f[5]=DoubleToString(o.obLow, 8);
      f[6]=IntegerToString((long)o.mitigatedTime);
      f[7]=DoubleToString(o.mitigationPrice, 8);
      f[8]=IntegerToString(o.touchCount);
      f[9]=IntegerToString((long)o.updatedAt);
      return Join(f);
     }

   string ScaleInLine(const SRecoveryScaleInMarker &s) const
     {
      string f[SMC_REC_FIELDS_SCALEIN];
      f[0]=SMC_REC_TAG_SCALEIN;
      f[1]=IntegerToString((long)s.campaignId);
      f[2]=EncodeField(s.key);
      f[3]=IntegerToString((long)s.updatedAt);
      return Join(f);
     }

   //--- reload every record type from the journal -------------------
   bool LoadAll()
     {
      m_campCount=0; m_obCount=0; m_markerCount=0; m_skippedLines=0;
      m_recCount=0; m_detail="";
      ArrayResize(m_camps, 0);
      ArrayResize(m_obs, 0);
      ArrayResize(m_markers, 0);
      ArrayResize(m_recSymbols, 0);
      ArrayResize(m_recReasons, 0);
      m_loaded=true;

      int h=FileOpen(m_file, FILE_READ|FILE_TXT|FILE_ANSI, '\n');
      if(h==INVALID_HANDLE)
        {
         // A missing recovery file is NORMAL on the first run: there is no
         // evidence to lose, so this is not a failure.
         if(m_log!=NULL)
            m_log.Info("recovery", "no recovery file yet ("+m_file+"): clean start");
         return true;
        }

      int lineNo=0;
      while(!FileIsEnding(h))
        {
         string line=TrimLine(FileReadString(h));
         lineNo++;
         if(StringLen(line)==0) continue;
         if(!ParseRecord(line) && m_log!=NULL)
            m_log.Warn("recovery", "journal line "+IntegerToString(lineNo)+
                       " ignored (see above)");
        }
      FileClose(h);

      //--- identifiers must never be reissued after a restart
      if(m_ids!=NULL)
        {
         SMCId maxId=0;
         for(int i=0; i<m_campCount; i++)
            if(m_camps[i].campaignId>maxId) maxId=m_camps[i].campaignId;
         for(int i=0; i<m_obCount; i++)
            if(m_obs[i].obId>maxId) maxId=m_obs[i].obId;
         if(maxId>0) m_ids.EnsureAtLeast(maxId);
        }

      if(m_log!=NULL)
         m_log.Info("recovery", "loaded "+IntegerToString(m_campCount)+" campaign(s), "+
                    IntegerToString(m_obCount)+" OB mitigation(s), "+
                    IntegerToString(m_markerCount)+" scale-in marker(s), skipped="+
                    IntegerToString(m_skippedLines)+" from "+m_file);
      return true;
     }

   //--- broker queries used by ReconcileWithBroker ------------------
   long MagicForType(const ENUM_ENTRY_TYPE t) const
     {
      if(m_cfg==NULL) return 0;
      return m_cfg.MagicForStrategy(t);
     }

   bool PositionMatchesCampaign(const SRecoveryCampaign &c) const
     {
      int total=PositionsTotal();
      for(int p=0; p<total; p++)
        {
         ulong ticket=PositionGetTicket(p);
         if(ticket==0) continue;
         if(PositionGetString(POSITION_SYMBOL)!=c.symbol) continue;
         if(PositionGetInteger(POSITION_MAGIC)!=MagicForType(c.type)) continue;
         long posType=PositionGetInteger(POSITION_TYPE);
         bool posBuy=(posType==POSITION_TYPE_BUY);
         if(c.side==SIDE_BUY  && !posBuy) continue;
         if(c.side==SIDE_SELL && posBuy)  continue;
         return true;
        }
      return false;
     }

   bool PositionAttributable(const string symbol, const long magic) const
     {
      for(int i=0; i<m_campCount; i++)
        {
         if(m_camps[i].symbol!=symbol) continue;
         if(MagicForType(m_camps[i].type)!=magic) continue;
         return true;
        }
      return false;
     }

   void MarkRecovery(const string symbol, const string why)
     {
      // one flag per symbol, but keep every reason for the audit trail
      int found=-1;
      for(int i=0; i<m_recCount; i++)
         if(m_recSymbols[i]==symbol) { found=i; break; }
      if(found<0)
        {
         m_recCount++;
         ArrayResize(m_recSymbols, m_recCount);
         ArrayResize(m_recReasons, m_recCount);
         m_recSymbols[m_recCount-1]=symbol;
         m_recReasons[m_recCount-1]=why;
        }
      else
         m_recReasons[found]=m_recReasons[found]+" ; "+why;

      m_detail += (StringLen(m_detail)==0 ? "" : " | ") + why;
      if(m_log!=NULL)
         m_log.Error("recovery", (symbol=="" ? "*" : symbol)+" RECOVERY_REQUIRED: "+why);
     }

public:
   CRecoveryManager()
     {
      m_cfg=NULL; m_log=NULL; m_ids=NULL;
      m_file=""; m_initialised=false; m_loaded=false;
      m_campCount=0; m_obCount=0; m_markerCount=0;
      m_recCount=0; m_detail=""; m_skippedLines=0; m_lastError=0;
     }

   bool Init(CSMCConfig *cfg, CSMCLogger *log, CSMCIdGenerator *ids)
     {
      m_cfg=cfg;
      m_log=log;
      m_ids=ids;
      m_campCount=0; m_obCount=0; m_markerCount=0;
      m_recCount=0; m_detail=""; m_skippedLines=0; m_lastError=0;
      m_loaded=false;

      if(cfg==NULL)
        {
         if(m_log!=NULL) m_log.Error("recovery", "Init without CSMCConfig");
         m_initialised=false;
         return false;
        }

      m_file=SMC_RECOVERY_DIR+"\\"+SMC_RECOVERY_FILE_PREFIX+
             IntegerToString(cfg.MagicBase)+SMC_RECOVERY_FILE_EXT;

      //--- FileOpen cannot create directories. FolderCreate() returns false
      //    when the folder already exists, which is the normal case and must
      //    not be treated as an error (this MetaEditor build has no
      //    FolderExists() helper).
      if(!FolderCreate(SMC_RECOVERY_DIR))
        {
         // Nothing to do: the append path reports a real IO failure itself.
        }

      m_initialised=true;
      if(m_log!=NULL)
         m_log.Info("recovery", "journal file: "+m_file);
      return true;
     }

   bool IsInitialised() const { return m_initialised; }
   string FilePath()      const { return m_file; }
   int    LastErrorCode() const { return m_lastError; }
   int    SkippedLines()  const { return m_skippedLines; }

   int  CampaignCount() const { return m_campCount; }
   int  ObMitigationCount() const { return m_obCount; }
   int  ScaleInMarkerCount() const { return m_markerCount; }

   bool GetCampaignAt(const int index, SRecoveryCampaign &out) const
     {
      if(index<0 || index>=m_campCount) return false;
      out=m_camps[index];
      return true;
     }

   bool FindCampaign(const SMCId campaignId, SRecoveryCampaign &out) const
     {
      int i=CampIndex(campaignId);
      if(i<0) return false;
      out=m_camps[i];
      return true;
     }

   bool GetObMitigationAt(const int index, SRecoveryObMitigation &out) const
     {
      if(index<0 || index>=m_obCount) return false;
      out=m_obs[index];
      return true;
     }

//+------------------------------------------------------------------+
//| Campaign persistence                                             |
//+------------------------------------------------------------------+
   bool SaveCampaign(const SMCId campaignId, const string symbol, const ENUM_ENTRY_TYPE type,
                     const ENUM_TRADE_SIDE side, const ENUM_CAMPAIGN_STATE state,
                     const double budgetMoney, const double currentRiskMoney,
                     const double stopPrice, const double initialEntry,
                     const string obStateBlob, const string note)
     {
      if(!m_initialised) return false;
      if(campaignId<=0)
        {
         if(m_log!=NULL) m_log.Error("recovery", "SaveCampaign with invalid campaign id");
         return false;
        }

      SRecoveryCampaign c;
      c.campaignId      =campaignId;
      c.symbol          =Sanitize(symbol);
      c.type            =type;
      c.side            =side;
      c.state           =state;
      c.budgetMoney     =budgetMoney;
      c.currentRiskMoney=currentRiskMoney;
      c.stopPrice       =stopPrice;
      c.initialEntry    =initialEntry;
      c.obStateBlob     =Sanitize(obStateBlob);
      c.note            =Sanitize(note);
      c.updatedAt       =TimeCurrent();

      UpsertCampaign(c);                    // in-memory view first
      if(!AppendLine(CampaignLine(c)))      // then the journal (append-only)
         return false;
      //--- ids must never be reissued
      if(m_ids!=NULL) m_ids.EnsureAtLeast(campaignId);
      return true;
     }

   bool LoadCampaigns()
     {
      if(!m_initialised) return false;
      return LoadAll();
     }

   //--- raw broker-confirmed position volume per campaign (diagnostics)
   double BrokerVolumeOf(const SMCId campaignId) const
     {
      int i=CampIndex(campaignId);
      if(i<0) return 0.0;
      double total=0.0;
      int n=PositionsTotal();
      for(int p=0; p<n; p++)
        {
         ulong ticket=PositionGetTicket(p);
         if(ticket==0) continue;
         if(PositionGetString(POSITION_SYMBOL)!=m_camps[i].symbol) continue;
         if(PositionGetInteger(POSITION_MAGIC)!=MagicForType(m_camps[i].type)) continue;
         total+=PositionGetDouble(POSITION_VOLUME);
        }
      return total;
     }

//+------------------------------------------------------------------+
//| Reconcile persisted campaigns with REAL broker positions         |
//|                                                                  |
//|  Returns true when the persisted state and the broker agree.      |
//|  On any mismatch: REJ_RECOVERY_REQUIRED in `reason`, the evidence  |
//|  is kept (campaigns are re-persisted as RECOVERY_REQUIRED), the    |
//|  symbol is flagged so NEW entries are blocked, and `detail`        |
//|  explains every mismatch.                                         |
//+------------------------------------------------------------------+
   bool ReconcileWithBroker(ENUM_REJECT_REASON &reason, string &detail)
     {
      reason=REJ_NONE;
      detail="";
      m_recCount=0;
      m_detail="";
      ArrayResize(m_recSymbols, 0);
      ArrayResize(m_recReasons, 0);

      if(!m_initialised || m_cfg==NULL)
        {
         reason=REJ_INVALID_CONFIGURATION;
         detail="recovery manager not initialised";
         if(m_log!=NULL) m_log.Error("recovery", detail);
         return false;
        }

      bool ok=true;

      //--- 1) every live campaign must have a matching broker position
      for(int i=0; i<m_campCount; i++)
        {
         if(m_camps[i].state==CAMP_CLOSED) continue;
         if(PositionMatchesCampaign(m_camps[i])) continue;

         string why="campaign "+IntegerToString((long)m_camps[i].campaignId)+" ("+
                    m_camps[i].symbol+" "+SMCEntryTypeText(m_camps[i].type)+" "+
                    SMCSideText(m_camps[i].side)+") is persisted in state '"+
                    SMCCampaignStateText(m_camps[i].state)+
                    "' but has NO matching broker position";
         MarkRecovery(m_camps[i].symbol, why);

         //--- keep the evidence: persist the campaign as RECOVERY_REQUIRED
         m_camps[i].state=CAMP_RECOVERY_REQUIRED;
         m_camps[i].updatedAt=TimeCurrent();
         AppendLine(CampaignLine(m_camps[i]));
         ok=false;
        }

      //--- 2) a campaign persisted as CLOSED must not have a live position
      for(int i=0; i<m_campCount; i++)
        {
         if(m_camps[i].state!=CAMP_CLOSED) continue;
         if(!PositionMatchesCampaign(m_camps[i])) continue;
         string why="campaign "+IntegerToString((long)m_camps[i].campaignId)+" ("+
                    m_camps[i].symbol+") is persisted as CLOSED but a matching broker "+
                    "position is still open";
         MarkRecovery(m_camps[i].symbol, why);
         ok=false;
        }

      //--- 3) broker positions that cannot be attributed to a campaign
      int total=PositionsTotal();
      for(int p=0; p<total; p++)
        {
         ulong ticket=PositionGetTicket(p);
         if(ticket==0) continue;
         string symbol=PositionGetString(POSITION_SYMBOL);
         long magic=PositionGetInteger(POSITION_MAGIC);
         if(!OwnsMagic(magic, m_cfg.MagicBase)) continue;
         if(PositionAttributable(symbol, magic)) continue;
         string why="broker position ticket="+IntegerToString((long)ticket)+" "+symbol+
                    " magic="+IntegerToString(magic)+
                    " is not attributable to any persisted campaign";
         MarkRecovery(symbol, why);
         ok=false;
        }

      if(!ok)
        {
         reason=REJ_RECOVERY_REQUIRED;
         detail=m_detail;
         if(m_log!=NULL)
            m_log.Error("recovery", "RECOVERY REQUIRED — new entries blocked: "+detail);
         return false;
        }

      detail="persisted campaigns match the broker";
      return true;
     }

   //--- magic partition check, duplicated here so RecoveryManager does not
   //    need to include the whole execution stack (layering: persistence is
   //    below broker interaction). Same rule as CTradeExecutor::MagicOwned.
   static bool OwnsMagic(const long positionMagic, const long magicBase)
     {
      if(positionMagic<=0 || magicBase<=0) return false;
      if(positionMagic==magicBase) return true;
      return (positionMagic>magicBase && positionMagic<=magicBase+(long)ENTRY_TYPE_3);
     }

   bool IsRecoveryRequired(const string symbol) const
     {
      if(m_recCount==0) return false;
      if(StringLen(symbol)==0) return true;
      for(int i=0; i<m_recCount; i++)
         if(m_recSymbols[i]==symbol) return true;
      return false;
     }

   string RecoveryDetail() const { return m_detail; }

   string RecoveryDetailFor(const string symbol) const
     {
      for(int i=0; i<m_recCount; i++)
         if(m_recSymbols[i]==symbol) return m_recReasons[i];
      return "";
     }

   void ResetRecoveryState()
     {
      m_recCount=0;
      m_detail="";
      ArrayResize(m_recSymbols, 0);
      ArrayResize(m_recReasons, 0);
     }

//+------------------------------------------------------------------+
//| OB first-touch mitigation persistence (spec §9 / STR-018)        |
//+------------------------------------------------------------------+
   bool SaveObMitigation(const SMCId obId, const string symbol, const datetime mitigatedTime,
                         const double mitigationPrice, const int touchCount)
     {
      if(!m_initialised) return false;
      if(obId<=0)
        {
         if(m_log!=NULL) m_log.Error("recovery", "SaveObMitigation with invalid ob id");
         return false;
        }

      SRecoveryObMitigation o;
      o.obId           =obId;
      o.symbol         =Sanitize(symbol);
      o.mitigatedTime  =mitigatedTime;
      o.mitigationPrice=mitigationPrice;
      o.touchCount     =touchCount;
      o.updatedAt      =TimeCurrent();

      UpsertOb(o);
      if(!AppendLine(ObLine(o))) return false;
      if(m_ids!=NULL) m_ids.EnsureAtLeast(obId);
      return true;
     }

   bool LoadObMitigations()
     {
      if(!m_initialised) return false;
      return LoadAll();
     }

   bool IsObMitigated(const SMCId obId) const
     {
      return (ObIndex(obId)>=0);
     }

   //--- Save a mitigation WITH zone identity so it can be matched after restart.
   bool SaveObMitigationEx(const SMCId obId, const string symbol,
                           const datetime obTime, const double obHigh, const double obLow,
                           const datetime mitigatedTime, const double mitigationPrice,
                           const int touchCount)
     {
      if(!m_initialised) return false;
      if(obId<=0) { if(m_log!=NULL) m_log.Error("recovery","SaveObMitigationEx invalid ob id"); return false; }
      if(obTime<=0 || !(obHigh>obLow))
        { if(m_log!=NULL) m_log.Error("recovery","SaveObMitigationEx invalid OB zone"); return false; }

      SRecoveryObMitigation o;
      o.obId           =obId;
      o.symbol         =Sanitize(symbol);
      o.obTime         =obTime;
      o.obHigh         =obHigh;
      o.obLow          =obLow;
      o.mitigatedTime  =mitigatedTime;
      o.mitigationPrice=mitigationPrice;
      o.touchCount     =touchCount;
      o.updatedAt      =TimeCurrent();

      UpsertOb(o);
      if(!AppendLine(ObLine(o))) return false;
      if(m_ids!=NULL) m_ids.EnsureAtLeast(obId);
      return true;
     }

   //--- Find a persisted mitigation by ZONE IDENTITY (symbol + ob time + zone).
   bool FindObMitigationByZone(const string symbol, const datetime obTime,
                               const double obHigh, const double obLow,
                               SRecoveryObMitigation &out) const
     {
      for(int i=0; i<m_obCount; i++)
        {
         const SRecoveryObMitigation o=m_obs[i];
         if(o.obTime!=obTime) continue;
         if(o.symbol!=symbol) continue;
         if(MathAbs(o.obHigh-obHigh)>1e-8) continue;
         if(MathAbs(o.obLow-obLow)>1e-8) continue;
         out=o;
         return true;
        }
      return false;
     }

   //--- full mitigation record (touch count / price) for the OB manager
   bool GetObMitigation(const SMCId obId, SRecoveryObMitigation &out) const
     {
      int i=ObIndex(obId);
      if(i<0) return false;
      out=m_obs[i];
      return true;
     }

//+------------------------------------------------------------------+
//| Scale-in markers (no duplicate scale-ins after restart)          |
//+------------------------------------------------------------------+
   bool SaveScaleInMarker(const SMCId campaignId, const string key)
     {
      if(!m_initialised) return false;
      if(campaignId<=0 || StringLen(key)==0)
        {
         if(m_log!=NULL) m_log.Error("recovery", "SaveScaleInMarker with invalid id/key");
         return false;
        }
      int i=MarkerIndex(campaignId, key);
      if(i>=0)
        {
         // Already persisted: refreshing the timestamp would only grow the
         // journal without adding information.
         return true;
        }

      SRecoveryScaleInMarker s;
      s.campaignId=campaignId;
      s.key       =Sanitize(key);
      s.updatedAt =TimeCurrent();

      UpsertMarker(s);
      return AppendLine(ScaleInLine(s));
     }

   bool HasScaleInMarker(const SMCId campaignId, const string key) const
     {
      return (MarkerIndex(campaignId, key)>=0);
     }

   //+---------------------------------------------------------------+
   //| Atomically claim a scale-in marker.                            |
   //|                                                               |
   //|  Returns true only when this call CREATED the marker, so two    |
   //|  ticks/threads (or a restart) can never both perform the same   |
   //|  scale-in. This is the guard required by spec §9 together with   |
   //|  the signal deduper.                                            |
   //+---------------------------------------------------------------+
   bool ClaimScaleInMarker(const SMCId campaignId, const string key)
     {
      if(HasScaleInMarker(campaignId, key)) return false;
      if(!SaveScaleInMarker(campaignId, key)) return false;
      return true;
     }

//+------------------------------------------------------------------+
//| Journal maintenance                                              |
//+------------------------------------------------------------------+
   //--- rewrite the journal with exactly one line per live record.
   //  Called from OnDeinit; NOT required for correctness (the reader
   //  already handles an append-only journal), only for file size.
   bool Compact()
     {
      if(!m_initialised) return false;

      string tmp=m_file+".tmp";
      int h=FileOpen(tmp, FILE_WRITE|FILE_TXT|FILE_ANSI, '\n');
      if(h==INVALID_HANDLE)
        {
         m_lastError=GetLastError();
         if(m_log!=NULL)
            m_log.Warn("recovery", "compact: cannot create "+tmp+" err="+
                       IntegerToString(m_lastError));
         return false;
        }
      for(int i=0; i<m_campCount; i++)   FileWrite(h, CampaignLine(m_camps[i]));
      for(int i=0; i<m_obCount; i++)     FileWrite(h, ObLine(m_obs[i]));
      for(int i=0; i<m_markerCount; i++) FileWrite(h, ScaleInLine(m_markers[i]));
      FileClose(h);

      //--- MQL5 cannot rename over an existing file, so the journal is moved
      //    aside first and restored if the swap fails: the journal must never
      //    be lost just because compaction failed.
      string bak=m_file+".bak";
      FileDelete(bak);
      if(!FileMove(m_file, 0, bak, 0))
        {
         m_lastError=GetLastError();
         FileDelete(tmp);
         if(m_log!=NULL)
            m_log.Warn("recovery", "compact: cannot move the journal aside err="+
                       IntegerToString(m_lastError)+" (journal left untouched)");
         return false;
        }
      if(!FileMove(tmp, 0, m_file, 0))
        {
         m_lastError=GetLastError();
         FileMove(bak, 0, m_file, 0);       // restore the original journal
         FileDelete(tmp);
         if(m_log!=NULL)
            m_log.Warn("recovery", "compact: swap failed err="+IntegerToString(m_lastError)+
                       " (original journal restored)");
         return false;
        }
      FileDelete(bak);
      if(m_log!=NULL)
         m_log.Info("recovery", "journal compacted: "+IntegerToString(m_campCount)+" campaign(s), "+
                    IntegerToString(m_obCount)+" OB, "+IntegerToString(m_markerCount)+" marker(s)");
      return true;
     }

   string Describe() const
     {
      return "recovery["+m_file+"] campaigns="+IntegerToString(m_campCount)+
             " ob="+IntegerToString(m_obCount)+" markers="+IntegerToString(m_markerCount)+
             " recoveryFlags="+IntegerToString(m_recCount);
     }
  };

#endif // SMC_RECOVERY_MANAGER_MQH
//+------------------------------------------------------------------+
