//+------------------------------------------------------------------+
//|                                                 CampaignRisk.mqh |
//|  Campaign-level risk accounting (spec §4, §8, §10).                |
//|                                                                  |
//|  A CAMPAIGN is: initial entry + all scale-ins + all associated     |
//|  positions. The total planned loss at the campaign stop must NEVER |
//|  exceed the campaign budget (default 1% of account equity).        |
//|  The budget is applied ONCE per campaign, not per scale-in.         |
//|                                                                  |
//|  Budget is fixed at campaign creation from live equity. New         |
//|  campaigns use the CURRENT equity (RISK-009).                       |
//+------------------------------------------------------------------+
#ifndef SMC_CAMPAIGNRISK_MQH
#define SMC_CAMPAIGNRISK_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/Ids.mqh>
#include <SMC/Core/Constants.mqh>
#include <SMC/Core/StateMachine.mqh>

#define SMC_MAX_POSITIONS_PER_CAMPAIGN 16

//+------------------------------------------------------------------+
//| One campaign — a class because it owns dynamic position arrays.   |
//+------------------------------------------------------------------+
class CCampaign
  {
public:
   SMCId                 id;
   string                symbol;
   ENUM_ENTRY_TYPE       entryType;
   ENUM_TRADE_SIDE       side;
   ENUM_CAMPAIGN_STATE   state;

   double                budgetMoney;       // hard ceiling for this campaign
   double                currentRiskMoney;  // sum of open position risk
   double                initialRiskMoney;
   double                stopPrice;
   double                initialEntry;
   datetime              openTime;
   int                   scaleInCount;

   //--- Type 2 scaling restriction (spec §2 Type 2)
   bool                  scalingBlocked;
   double                scalingReleasePrice;   // M1 swing/pullback target
   string                scalingBlockReason;

   //--- protected positions
   ulong                 tickets[];
   double                posRisk[];
   double                posVolume[];
   double                posEntry[];

   CCampaign()
     {
      id=0; symbol=""; entryType=ENTRY_TYPE_NONE; side=SIDE_NONE; state=CAMP_NONE;
      budgetMoney=0; currentRiskMoney=0; initialRiskMoney=0; stopPrice=0; initialEntry=0;
      openTime=0; scaleInCount=0; scalingBlocked=false; scalingReleasePrice=0;
      scalingBlockReason="";
     }

   int PositionCount() const { return ArraySize(tickets); }

   bool GetPosition(const int i, ulong &ticket, double &risk, double &volume, double &entry) const
     {
      if(i<0 || i>=ArraySize(tickets)) return false;
      ticket=tickets[i]; risk=posRisk[i]; volume=posVolume[i]; entry=posEntry[i];
      return true;
     }

   bool HasTicket(const ulong ticket) const
     {
      for(int i=0; i<ArraySize(tickets); i++)
         if(tickets[i]==ticket) return true;
      return false;
     }

   double RecalcRisk() const
     {
      double s=0;
      for(int i=0; i<ArraySize(posRisk); i++) s+=posRisk[i];
      return s;
     }

   double RemainingBudget() const
     {
      double r=budgetMoney-RecalcRisk();
      return (r>0 ? r : 0.0);
     }
  };

//+------------------------------------------------------------------+
//| Campaign risk manager                                            |
//+------------------------------------------------------------------+
class CCampaignRisk
  {
private:
   CCampaign        m_camps[];
   double           m_riskPercent;
   CSMCLogger      *m_log;
   CSMCIdGenerator *m_ids;
   int              m_maxCampaigns;

   int IndexOf(const SMCId id) const
     {
      for(int i=0; i<ArraySize(m_camps); i++)
         if(m_camps[i].id==id) return i;
      return -1;
     }

public:
   CCampaignRisk() { m_riskPercent=DEFAULT_CAMPAIGN_RISK_PERCENT; m_log=NULL; m_ids=NULL; m_maxCampaigns=SMC_MAX_CAMPAIGNS_DEFAULT; }

   bool Init(const double riskPercent, const int maxCampaigns,
             CSMCLogger *log, CSMCIdGenerator *ids)
     {
      // PHASE 1 FIX (G-10): an out-of-range risk percent must FAIL CLOSED, not be
      // clamped UP to the 1% ceiling (silently increasing risk).
      m_riskPercent  = (riskPercent>0.0 && riskPercent<=MAX_CAMPAIGN_RISK_PERCENT) ? riskPercent : 0.0;
      if(m_riskPercent<=0.0 && log!=NULL)
         log.Error("risk","CCampaignRisk::Init rejected RiskPercent="+
                   DoubleToString(riskPercent,3)+" (must be >0 and <="+
                   DoubleToString(MAX_CAMPAIGN_RISK_PERCENT,2)+"%) — no campaigns will be created");
      m_maxCampaigns = (maxCampaigns>0 ? maxCampaigns : SMC_MAX_CAMPAIGNS_DEFAULT);
      m_log=log; m_ids=ids;
      ArrayResize(m_camps,0);
      return true;
     }

   void Reset() { ArrayResize(m_camps,0); }

   int  Count() const { return ArraySize(m_camps); }
   int  MaxCampaigns() const { return m_maxCampaigns; }
   double RiskPercent() const { return m_riskPercent; }

   //--- 1% of CURRENT equity: RISK-001 and RISK-009
   double BudgetFromEquity(const double equity) const
     {
      if(equity<=0.0) return 0.0;
      return equity*(m_riskPercent/100.0);
     }

   //--- open campaign accessors ------------------------------------
   bool GetById(const SMCId id, CCampaign &out) const
     {
      int i=IndexOf(id);
      if(i<0) return false;
      out=m_camps[i];
      return true;
     }

   CCampaign* GetPtr(const SMCId id)
     {
      int i=IndexOf(id);
      if(i<0) return NULL;
      return GetPointer(m_camps[i]);
     }

   bool GetAt(const int i, CCampaign &out) const
     {
      if(i<0 || i>=ArraySize(m_camps)) return false;
      out=m_camps[i];
      return true;
     }

   int ActiveCampaignCount() const
     {
      int c=0;
      for(int i=0; i<ArraySize(m_camps); i++)
         if(m_camps[i].state!=CAMP_CLOSED && m_camps[i].state!=CAMP_NONE) c++;
      return c;
     }

   bool HasActiveOnSymbol(const string symbol) const
     {
      for(int i=0; i<ArraySize(m_camps); i++)
         if(m_camps[i].symbol==symbol &&
            m_camps[i].state!=CAMP_CLOSED && m_camps[i].state!=CAMP_NONE) return true;
      return false;
     }

   //--- create a campaign; budget is set from current equity -------
   SMCId CreateCampaign(const string symbol, const ENUM_ENTRY_TYPE type,
                        const ENUM_TRADE_SIDE side, const double entry,
                        const double stop, const double equity,
                        ENUM_REJECT_REASON &reason, string &detail)
     {
      reason=REJ_NONE; detail="";
      if(ActiveCampaignCount()>=m_maxCampaigns)
        {
         reason=REJ_CAMPAIGN_LIMIT;
         detail="max concurrent campaigns reached ("+IntegerToString(m_maxCampaigns)+")";
         return 0;
        }
      double budget=BudgetFromEquity(equity);
      if(budget<=0.0)
        {
         reason=REJ_RISK_LIMIT_EXCEEDED;
         detail="campaign budget is zero (equity="+DoubleToString(equity,2)+")";
         return 0;
        }
      int n=ArraySize(m_camps);
      ArrayResize(m_camps, n+1);
      CCampaign c;
      c.id=(m_ids!=NULL ? m_ids.Next() : (SMCId)(n+1));
      c.symbol=symbol; c.entryType=type; c.side=side; c.state=CAMP_INITIAL_ENTRY;
      c.budgetMoney=budget; c.currentRiskMoney=0; c.initialRiskMoney=0;
      c.stopPrice=stop; c.initialEntry=entry; c.openTime=TimeCurrent();
      c.scaleInCount=0; c.scalingBlocked=false; c.scalingReleasePrice=0;
      m_camps[n]=c;
      if(m_log!=NULL)
         m_log.Journal(c.id, symbol, type, side, "CAMPAIGN_CREATED", 0, 0.0, entry, stop,
                       budget, CAMP_INITIAL_ENTRY,
                       "budget="+DoubleToString(budget,2)+" risk%="+DoubleToString(m_riskPercent,2));
      return c.id;
     }

   //--- risk accounting --------------------------------------------
   //  Returns false when the additional risk would breach the campaign budget.
   bool CanAddRisk(const SMCId id, const double additionalMoney, double &remaining,
                   ENUM_REJECT_REASON &reason, string &detail) const
     {
      reason=REJ_NONE; detail=""; remaining=0.0;
      int i=IndexOf(id);
      if(i<0) { reason=REJ_INVALID_CONFIGURATION; detail="unknown campaign"; return false; }
      double used=m_camps[i].RecalcRisk();
      remaining=m_camps[i].budgetMoney-used;
      if(remaining<0.0) remaining=0.0;
      if(additionalMoney>remaining+1e-8)
        {
         reason=REJ_RISK_LIMIT_EXCEEDED;
         detail="campaign budget exceeded: used="+DoubleToString(used,2)+
                " add="+DoubleToString(additionalMoney,2)+
                " budget="+DoubleToString(m_camps[i].budgetMoney,2);
         return false;
        }
      return true;
     }

   bool AddPositionRisk(const SMCId id, const ulong ticket, const double riskMoney,
                        const double volume, const double entry,
                        ENUM_REJECT_REASON &reason, string &detail)
     {
      int i=IndexOf(id);
      if(i<0) { reason=REJ_INVALID_CONFIGURATION; detail="unknown campaign"; return false; }
      if(m_camps[i].HasTicket(ticket)) { reason=REJ_DUPLICATE_SIGNAL; detail="ticket already recorded"; return false; }

      double remaining=0.0;
      if(!CanAddRisk(id, riskMoney, remaining, reason, detail)) return false;

      int n=ArraySize(m_camps[i].tickets);
      if(n>=SMC_MAX_POSITIONS_PER_CAMPAIGN)
        {
         reason=REJ_CAMPAIGN_LIMIT;
         detail="position array full";
         return false;
        }
      ArrayResize(m_camps[i].tickets, n+1);
      ArrayResize(m_camps[i].posRisk, n+1);
      ArrayResize(m_camps[i].posVolume, n+1);
      ArrayResize(m_camps[i].posEntry, n+1);
      m_camps[i].tickets[n]=ticket;
      m_camps[i].posRisk[n]=riskMoney;
      m_camps[i].posVolume[n]=volume;
      m_camps[i].posEntry[n]=entry;
      m_camps[i].currentRiskMoney=m_camps[i].RecalcRisk();
      if(n==0) m_camps[i].initialRiskMoney=riskMoney;
      else     m_camps[i].scaleInCount++;
      return true;
     }

   bool RemovePosition(const SMCId id, const ulong ticket)
     {
      int i=IndexOf(id);
      if(i<0) return false;
      int n=ArraySize(m_camps[i].tickets);
      for(int k=0; k<n; k++)
        {
         if(m_camps[i].tickets[k]!=ticket) continue;
         for(int j=k; j<n-1; j++)
           {
            m_camps[i].tickets[j]  = m_camps[i].tickets[j+1];
            m_camps[i].posRisk[j]  = m_camps[i].posRisk[j+1];
            m_camps[i].posVolume[j]= m_camps[i].posVolume[j+1];
            m_camps[i].posEntry[j] = m_camps[i].posEntry[j+1];
           }
         ArrayResize(m_camps[i].tickets, n-1);
         ArrayResize(m_camps[i].posRisk, n-1);
         ArrayResize(m_camps[i].posVolume, n-1);
         ArrayResize(m_camps[i].posEntry, n-1);
         m_camps[i].currentRiskMoney=m_camps[i].RecalcRisk();
         return true;
        }
      return false;
     }

   //--- PHASE 1 FIX (D-4): route campaign state changes through the CAMPAIGN
   //    STATE MACHINE so an illegal transition (e.g. CLOSED -> PROTECTED) is
   //    refused and logged instead of silently applied.
   bool SetState(const SMCId id, const ENUM_CAMPAIGN_STATE state)
     {
      int i=IndexOf(id);
      if(i<0) return false;
      if(m_camps[i].state==state) return true;          // idempotent
      CCampaignStateMachine sm;
      sm.Init(id,m_log);
      sm.ForceState(m_camps[i].state);
      if(!sm.Transition(state,"campaign risk SetState"))
        {
         if(m_log!=NULL)
            m_log.Error("risk","illegal campaign transition for "+IntegerToString((long)id)+": "+
                        SMCCampaignStateText(m_camps[i].state)+" -> "+SMCCampaignStateText(state));
         return false;
        }
      m_camps[i].state=state;
      return true;
     }

   void OnPositionClosed(const SMCId id, const ulong ticket)
     {
      int i=IndexOf(id);
      if(i<0) return;
      RemovePosition(id, ticket);
      if(m_camps[i].PositionCount()==0)
         m_camps[i].state=CAMP_CLOSED;
     }

   //--- Type 2 scaling restriction (spec §2) -----------------------
   //  "After an inducement sweep and entry, do not allow further scaling
   //   below the relevant M1 swing/pullback target until that target is reached."
   bool BlockScaling(const SMCId id, const double releasePrice, const string reason)
     {
      int i=IndexOf(id);
      if(i<0) return false;
      m_camps[i].scalingBlocked=true;
      m_camps[i].scalingReleasePrice=releasePrice;
      m_camps[i].scalingBlockReason=reason;
      // The restriction is CAMPAIGN STATE (spec §2 Type 2), not a local flag:
      // set it atomically with the block so no reader can see one without the other.
      m_camps[i].state=CAMP_SCALING_BLOCKED;
      if(m_log!=NULL)
         m_log.Journal(m_camps[i].id, m_camps[i].symbol, m_camps[i].entryType,
                       m_camps[i].side, "SCALING_BLOCKED", 0, 0.0, releasePrice,
                       m_camps[i].stopPrice, m_camps[i].currentRiskMoney,
                       CAMP_SCALING_BLOCKED, reason);
      return true;
     }

   //--- release the restriction once the target is reached
   bool TryReleaseScaling(const SMCId id, const double lastPrice, const double highPrice,
                          const double lowPrice, string &detail)
     {
      int i=IndexOf(id);
      detail="";
      if(i<0) return false;
      if(!m_camps[i].scalingBlocked) return false;
      double target=m_camps[i].scalingReleasePrice;
      bool reached=false;
      if(m_camps[i].side==SIDE_BUY)   reached=(highPrice>=target);
      else                            reached=(lowPrice<=target);
      if(!reached) { detail="target not reached"; return false; }
      m_camps[i].scalingBlocked=false;
      m_camps[i].state=CAMP_SCALING_ALLOWED;
      detail="scaling released at target "+DoubleToString(target,_Digits);
      if(m_log!=NULL)
         m_log.Journal(m_camps[i].id, m_camps[i].symbol, m_camps[i].entryType,
                       m_camps[i].side, "SCALING_RELEASED", 0, 0.0, lastPrice,
                       m_camps[i].stopPrice, m_camps[i].currentRiskMoney,
                       CAMP_SCALING_ALLOWED, detail);
      return true;
     }

   bool IsScalingBlocked(const SMCId id) const
     {
      int i=IndexOf(id);
      if(i<0) return true;   // unknown campaign must never scale
      return m_camps[i].scalingBlocked;
     }

   //--- aggregate exposure -----------------------------------------
   double TotalOpenRisk() const
     {
      double s=0;
      for(int i=0; i<ArraySize(m_camps); i++)
         if(m_camps[i].state!=CAMP_CLOSED) s+=m_camps[i].RecalcRisk();
      return s;
     }

   //--- restore a campaign from persisted state (recovery) ---------
   bool RestoreCampaign(const SMCId id, const string symbol, const ENUM_ENTRY_TYPE type,
                        const ENUM_TRADE_SIDE side, const ENUM_CAMPAIGN_STATE state,
                        const double budgetMoney, const double stopPrice,
                        const double initialEntry, const datetime openTime,
                        const bool scalingBlocked, const double releasePrice)
     {
      if(IndexOf(id)>=0) return false;   // already present
      int n=ArraySize(m_camps);
      ArrayResize(m_camps, n+1);
      CCampaign c;
      c.id=id; c.symbol=symbol; c.entryType=type; c.side=side; c.state=state;
      c.budgetMoney=budgetMoney; c.currentRiskMoney=0; c.initialRiskMoney=0;
      c.stopPrice=stopPrice; c.initialEntry=initialEntry; c.openTime=openTime;
      c.scalingBlocked=scalingBlocked; c.scalingReleasePrice=releasePrice;
      m_camps[n]=c;
      return true;
     }

   string Describe() const
     {
      string r="";
      for(int i=0; i<ArraySize(m_camps); i++)
         r += (r=="" ? "" : " ; ") + m_camps[i].symbol + "#" + IntegerToString((long)m_camps[i].id) +
              " " + SMCCampaignStateText(m_camps[i].state) +
              " risk=" + DoubleToString(m_camps[i].RecalcRisk(),2) +
              "/" + DoubleToString(m_camps[i].budgetMoney,2);
      return r;
     }
  };

#endif // SMC_CAMPAIGNRISK_MQH
//+------------------------------------------------------------------+
