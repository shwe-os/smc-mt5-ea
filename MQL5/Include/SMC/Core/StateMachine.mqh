//+------------------------------------------------------------------+
//|                                                 StateMachine.mqh |
//|  Explicit, auditable state machines (spec §8).                    |
//|                                                                  |
//|  "Every state transition must: have a defined precondition,        |
//|   have a defined output, be logged, be reproducible, be testable.  |
//|   Do not allow arbitrary transitions."                            |
//|                                                                  |
//|  The transition tables below ARE the contract. An illegal          |
//|  transition is refused and reported, never silently applied.       |
//+------------------------------------------------------------------+
#ifndef SMC_STATEMACHINE_MQH
#define SMC_STATEMACHINE_MQH

#include "Types.mqh"
#include "EnumText.mqh"
#include "Logger.mqh"

//+------------------------------------------------------------------+
//| PHASE 2 (replay fidelity): optional transition observer.          |
//|                                                                   |
//| The historical replay engine evaluates the PRODUCTION strategy     |
//| classes. To record every transition those classes make (instead of |
//| re-implementing their sequences), the replay attaches an observer  |
//| to the per-symbol state machines. The live runtime leaves the      |
//| observer unset, so its behaviour is unchanged.                     |
//+------------------------------------------------------------------+
class IStateTransitionObserver
  {
public:
   virtual ~IStateTransitionObserver() { }
   virtual void OnStrategyTransition(const string symbol, const ENUM_ENTRY_TYPE type,
                                     const ENUM_STRATEGY_STATE from, const ENUM_STRATEGY_STATE to,
                                     const string precondition, const string output) { }
  };

//+------------------------------------------------------------------+
//| Strategy state machine                                           |
//+------------------------------------------------------------------+
class CStrategyStateMachine
  {
private:
   ENUM_STRATEGY_STATE m_state;
   string              m_symbol;
   ENUM_ENTRY_TYPE     m_type;
   CSMCLogger         *m_log;
   int                 m_transitionCount;
   long                m_lastChangeMs;
   IStateTransitionObserver *m_observer;

   //--- single source of truth for legal transitions
   bool IsAllowed(const ENUM_STRATEGY_STATE from, const ENUM_STRATEGY_STATE to) const
     {
      // Any state may be forced into REJECTED or EXPIRED by the engine.
      if(to==STRAT_REJECTED || to==STRAT_EXPIRED) return (from!=STRAT_ACTIVE_CAMPAIGN);
      if(from==to) return false;

      switch(from)
        {
         case STRAT_IDLE:
            return (to==STRAT_HTF_CONTEXT_READY || to==STRAT_REJECTED);
         case STRAT_HTF_CONTEXT_READY:
            return (to==STRAT_POI_IDENTIFIED || to==STRAT_IDLE || to==STRAT_REJECTED || to==STRAT_EXPIRED);
         case STRAT_POI_IDENTIFIED:
            return (to==STRAT_WAITING_FOR_PRICE || to==STRAT_IDLE || to==STRAT_REJECTED || to==STRAT_EXPIRED);
         case STRAT_WAITING_FOR_PRICE:
            return (to==STRAT_LIQUIDITY_CONFIRMED || to==STRAT_IDLE || to==STRAT_REJECTED || to==STRAT_EXPIRED);
         case STRAT_LIQUIDITY_CONFIRMED:
            return (to==STRAT_ENTRY_CONFIRMATION || to==STRAT_WAITING_FOR_PRICE || to==STRAT_REJECTED || to==STRAT_EXPIRED);
         case STRAT_ENTRY_CONFIRMATION:
            return (to==STRAT_WAITING_FOR_RETEST || to==STRAT_RISK_VALIDATION || to==STRAT_REJECTED || to==STRAT_EXPIRED);
         case STRAT_WAITING_FOR_RETEST:
            return (to==STRAT_RISK_VALIDATION || to==STRAT_REJECTED || to==STRAT_EXPIRED);
         case STRAT_RISK_VALIDATION:
            return (to==STRAT_READY_TO_EXECUTE || to==STRAT_REJECTED || to==STRAT_EXPIRED);
         case STRAT_READY_TO_EXECUTE:
            return (to==STRAT_EXECUTING || to==STRAT_REJECTED || to==STRAT_EXPIRED);
         case STRAT_EXECUTING:
            return (to==STRAT_ACTIVE_CAMPAIGN || to==STRAT_REJECTED || to==STRAT_IDLE);
         case STRAT_ACTIVE_CAMPAIGN:
            return (to==STRAT_COMPLETED || to==STRAT_IDLE);
         case STRAT_COMPLETED:
         case STRAT_REJECTED:
         case STRAT_EXPIRED:
            return (to==STRAT_IDLE);
         default:
            return false;
        }
     }

public:
   CStrategyStateMachine() { m_state=STRAT_IDLE; m_symbol=""; m_type=ENTRY_TYPE_NONE; m_log=NULL; m_transitionCount=0; m_lastChangeMs=0; m_observer=NULL; }

   void Init(const string symbol, const ENUM_ENTRY_TYPE type, CSMCLogger *log)
     {
      m_symbol=symbol; m_type=type; m_log=log; m_state=STRAT_IDLE; m_transitionCount=0;
     }

   //--- PHASE 2: attach a transition observer (replay only; NULL in live)
   void SetObserver(IStateTransitionObserver *observer) { m_observer=observer; }

   ENUM_STRATEGY_STATE State() const { return m_state; }
   void               ForceState(const ENUM_STRATEGY_STATE s) { m_state=s; }
   int                TransitionCount() const { return m_transitionCount; }

   //--- the only sanctioned way to change state
   bool Transition(const ENUM_STRATEGY_STATE to, const string precondition, const string output)
     {
      if(to==m_state)
        {
         if(m_log!=NULL) m_log.Warn(m_symbol+" "+SMCEntryTypeText(m_type)+
                                    " redundant transition to "+SMCStrategyStateText(to));
         return false;
        }
      if(!IsAllowed(m_state,to))
        {
         if(m_log!=NULL) m_log.Error(m_symbol+" "+SMCEntryTypeText(m_type)+
                                     " ILLEGAL transition "+SMCStrategyStateText(m_state)+" -> "+
                                     SMCStrategyStateText(to)+" (refused)");
         return false;
        }
      ENUM_STRATEGY_STATE from=m_state;
      m_state=to;
      m_transitionCount++;
      m_lastChangeMs=(long)GetTickCount64();
      if(m_log!=NULL)
         m_log.StateTransition(m_symbol,m_type,from,to,precondition,output);
      //--- PHASE 2: notify the replay recorder (NULL in live)
      if(m_observer!=NULL)
         m_observer.OnStrategyTransition(m_symbol,m_type,from,to,precondition,output);
      return true;
     }

   bool Reject(const ENUM_REJECT_REASON reason, const string precondition)
     {
      return Transition(STRAT_REJECTED, precondition, "REJECTED:"+SMCRejectText(reason));
     }

   bool Expire(const string why)
     {
      return Transition(STRAT_EXPIRED, why, "EXPIRED");
     }

   void Reset(const string why="")
     {
      if(m_state!=STRAT_IDLE)
        {
         if(m_log!=NULL)
            m_log.Info(m_symbol+" "+SMCEntryTypeText(m_type)+" state reset from "+
                       SMCStrategyStateText(m_state)+(why!=""?(" ("+why+")"):""));
        }
      m_state=STRAT_IDLE;
     }
  };

//+------------------------------------------------------------------+
//| Campaign state machine (spec §8)                                 |
//+------------------------------------------------------------------+
class CCampaignStateMachine
  {
private:
   ENUM_CAMPAIGN_STATE m_state;
   SMCId               m_campaignId;
   CSMCLogger         *m_log;

   bool IsAllowed(const ENUM_CAMPAIGN_STATE from, const ENUM_CAMPAIGN_STATE to) const
     {
      if(from==to) return false;
      // Recovery may be entered from any live state.
      if(to==CAMP_RECOVERY_REQUIRED)
         return (from==CAMP_INITIAL_ENTRY || from==CAMP_SCALING_ALLOWED ||
                 from==CAMP_SCALING_BLOCKED || from==CAMP_PROTECTED || from==CAMP_CLOSING);

      switch(from)
        {
         case CAMP_NONE:
            return (to==CAMP_INITIAL_ENTRY);
         case CAMP_INITIAL_ENTRY:
            return (to==CAMP_PROTECTED || to==CAMP_SCALING_ALLOWED || to==CAMP_SCALING_BLOCKED ||
                    to==CAMP_CLOSING);
         case CAMP_SCALING_ALLOWED:
            return (to==CAMP_SCALING_BLOCKED || to==CAMP_PROTECTED || to==CAMP_CLOSING);
         case CAMP_SCALING_BLOCKED:
            return (to==CAMP_SCALING_ALLOWED || to==CAMP_PROTECTED || to==CAMP_CLOSING);
         case CAMP_PROTECTED:
            return (to==CAMP_SCALING_ALLOWED || to==CAMP_SCALING_BLOCKED || to==CAMP_CLOSING);
         case CAMP_CLOSING:
            return (to==CAMP_CLOSED);
         case CAMP_CLOSED:
            return (to==CAMP_NONE);
         case CAMP_RECOVERY_REQUIRED:
            return (to==CAMP_CLOSING || to==CAMP_PROTECTED);
         default:
            return false;
        }
     }

public:
   CCampaignStateMachine() { m_state=CAMP_NONE; m_campaignId=0; m_log=NULL; }

   void Init(const SMCId id, CSMCLogger *log) { m_campaignId=id; m_log=log; m_state=CAMP_NONE; }

   ENUM_CAMPAIGN_STATE State() const { return m_state; }
   void ForceState(const ENUM_CAMPAIGN_STATE s) { m_state=s; }

   bool Transition(const ENUM_CAMPAIGN_STATE to, const string note)
     {
      if(!IsAllowed(m_state,to))
        {
         if(m_log!=NULL)
            m_log.Error("campaign "+IntegerToString((long)m_campaignId)+" ILLEGAL transition "+
                        SMCCampaignStateText(m_state)+" -> "+SMCCampaignStateText(to)+" (refused)");
         return false;
        }
      ENUM_CAMPAIGN_STATE from=m_state;
      m_state=to;
      if(m_log!=NULL) m_log.CampaignTransition(m_campaignId,from,to,note);
      return true;
     }
  };

#endif // SMC_STATEMACHINE_MQH
//+------------------------------------------------------------------+
