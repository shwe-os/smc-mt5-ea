//+------------------------------------------------------------------+
//|                                              IEntryStrategy.mqh |
//|  Common interface for the three entry engines (spec §2).          |
//|                                                                  |
//|  The strategies are deliberately INDEPENDENT classes: Type 2 can   |
//|  be disabled without touching Type 1, and the Type 3 volume model  |
//|  is isolated from the OB engine.                                  |
//+------------------------------------------------------------------+
#ifndef SMC_IENTRYSTRATEGY_MQH
#define SMC_IENTRYSTRATEGY_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Strategies/SymbolContext.mqh>

//+------------------------------------------------------------------+
//| Result of one strategy evaluation.                                |
//| `ready` means every mechanical condition is satisfied and the     |
//| signal may proceed to RISK_VALIDATION. Rejections carry a reason. |
//+------------------------------------------------------------------+
struct SStrategySignal
  {
   bool                 ready;          // all mechanical conditions met
   bool                 waiting;        // still a live setup, just not complete yet
   ENUM_ENTRY_TYPE      type;
   ENUM_TRADE_SIDE      side;
   ENUM_MARKET_STRUCTURE htfBias;
   double               entryPrice;
   double               stopPrice;
   double               targetPrice;
   SMCId                structureId;
   SMCId                poiId;
   SMCId                liquidityId;
   SMCId                obId;
   bool                 sweepConfirmed;
   bool                 bosConfirmed;
   bool                 chochConfirmed;
   bool                 fvgValid;
   bool                 obFresh;
   ENUM_REJECT_REASON   reject;
   string               note;
   ENUM_STRATEGY_STATE  state;
  };

void SMCInitSignal(SStrategySignal &s, const ENUM_ENTRY_TYPE type)
  {
   s.ready=false; s.waiting=false; s.type=type; s.side=SIDE_NONE;
   s.htfBias=STRUCT_UNKNOWN;
   s.entryPrice=0; s.stopPrice=0; s.targetPrice=0;
   s.structureId=0; s.poiId=0; s.liquidityId=0; s.obId=0;
   s.sweepConfirmed=false; s.bosConfirmed=false; s.chochConfirmed=false;
   s.fvgValid=false; s.obFresh=false;
   s.reject=REJ_NONE; s.note=""; s.state=STRAT_IDLE;
  }

//+------------------------------------------------------------------+
//| Abstract strategy base.                                          |
//+------------------------------------------------------------------+
class IEntryStrategy
  {
protected:
   CSMCConfig  *m_cfg;
   CSMCLogger  *m_log;
   bool         m_enabled;
   ENUM_ENTRY_TYPE m_type;

   //--- helper: reject and keep the machine in a legal state
   bool Reject(SStrategySignal &sig, CSymbolContext *ctx, const ENUM_REJECT_REASON reason,
               const string note)
     {
      sig.reject=reason;
      sig.note=note;
      sig.ready=false;
      if(ctx!=NULL)
        {
         CStrategyStateMachine *sm=ctx.StrategyMachine(m_type);
         if(sm!=NULL) sig.state=sm.State();
        }
      return false;
     }

public:
   IEntryStrategy() { m_cfg=NULL; m_log=NULL; m_enabled=false; m_type=ENTRY_TYPE_NONE; }
   virtual ~IEntryStrategy() { }

   virtual void Init(CSMCConfig *cfg, CSMCLogger *log, const ENUM_ENTRY_TYPE type)
     {
      m_cfg=cfg; m_log=log; m_type=type;
     }

   virtual bool Enabled() const { return m_enabled; }
   virtual void SetEnabled(const bool v) { m_enabled=v; }
   virtual ENUM_ENTRY_TYPE Type() const { return m_type; }

   //--- Evaluate the symbol. Must be side-effect free regarding orders;
   //    it only advances the per-symbol setup state and reports readiness.
   virtual bool Evaluate(CSymbolContext *ctx, const datetime now, SStrategySignal &out)=0;

   //--- reset the per-symbol setup (called when a campaign closes or on reload)
   virtual void ResetForSymbol(CSymbolContext *ctx)
     {
      if(ctx==NULL) return;
      CStrategyStateMachine *sm=ctx.StrategyMachine(m_type);
      if(sm!=NULL) sm.Reset("reset requested");
      int i=(int)m_type-1;
      if(i>=0 && i<3) ctx.ResetSetupAt(i);
     }
  };

#endif // SMC_IENTRYSTRATEGY_MQH
//+------------------------------------------------------------------+
