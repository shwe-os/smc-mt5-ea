//+------------------------------------------------------------------+
//|                                                Type2Scaling.mqh |
//|  TYPE 2 — SCALING ONLY (spec §2).                                 |
//|                                                                  |
//|  "This strategy is for scaling, not unrestricted independent       |
//|   entries."                                                       |
//|                                                                  |
//|  Sequence:                                                        |
//|   1. identify engineered liquidity or inducement                  |
//|   2. confirm the liquidity sweep                                  |
//|   3. optional LTF sweep / CHoCH confirmation                      |
//|   4. identify the M1 OB                                           |
//|   5. validate campaign risk (done by the risk engine)             |
//|   6. execute a permitted scale-in                                 |
//|                                                                  |
//|  HARD CAMPAIGN RULE: after an inducement sweep and entry, further  |
//|  scaling is blocked until the relevant M1 swing/pullback target is |
//|  reached. The block lives in explicit CAMPAIGN STATE (see           |
//|  CCampaignRisk::BlockScaling / TryReleaseScaling), never in a       |
//|  local variable.                                                  |
//+------------------------------------------------------------------+
#ifndef SMC_TYPE2SCALING_MQH
#define SMC_TYPE2SCALING_MQH

#include <SMC/Strategies/IEntryStrategy.mqh>
#include <SMC/Strategies/StrategyHelpers.mqh>

class CType2Scaling : public IEntryStrategy
  {
private:
   int m_m1ScanBars;

   bool Fail(CSymbolContext *ctx, SStrategySignal &sig, const ENUM_REJECT_REASON r, const string note)
     {
      sig.reject=r; sig.note=note; sig.ready=false; sig.waiting=false;
      CStrategyStateMachine *sm=ctx.StrategyMachine(m_type);
      if(sm!=NULL) sig.state=sm.State();
      return false;
     }

   bool Wait(CSymbolContext *ctx, SStrategySignal &sig, const ENUM_REJECT_REASON r, const string note)
     {
      sig.reject=r; sig.note=note; sig.ready=false; sig.waiting=true;
      CStrategyStateMachine *sm=ctx.StrategyMachine(m_type);
      if(sm!=NULL) sig.state=sm.State();
      return false;
     }

   //--- CONFIRMED inducement evidence: a swept swing-based inducement level.
   //    (spec §2.3: the independently defined swing logic, not the heuristic)
   static bool IsConfirmedInducement(const SLiquidityLevel &lv)
     {
      bool isInducement=(lv.kind==LIQ_INDUCEMENT_HIGH || lv.kind==LIQ_INDUCEMENT_LOW);
      return isInducement && (lv.evidence==LIQ_EVIDENCE_CONFIRMED_SWING);
     }

   //--- EXPERIMENTAL equality heuristic: equal highs/lows within a tolerance.
   //    "must not ... be sufficient evidence for a live Type 2 or Type 3 trade"
   static bool IsExperimentalEquality(const SLiquidityLevel &lv)
     {
      return (lv.kind==LIQ_EQUAL_HIGHS || lv.kind==LIQ_EQUAL_LOWS ||
              lv.evidence==LIQ_EVIDENCE_EXPERIMENTAL_EQUALITY);
     }

   bool ExperimentalAllowed() const
     {
      return (m_cfg!=NULL && m_cfg.AllowExperimentalEqualityLiquidity);
     }

   bool SweepUsable(const SLiquidityLevel &lv, const datetime since) const
     {
      if(lv.state!=LIQ_STATE_SWEPT) return false;
      if(since>0 && lv.sweptTime<since) return false;
      if(!lv.bullishSweep && !lv.bearishSweep) return false;
      return true;
     }

   //--- most recent CONFIRMED inducement sweep (preferred), else - only when the
   //    operator has explicitly opted in - the EXPERIMENTAL equality heuristic.
   //    `experimentalSeen` reports that only heuristic evidence existed, so the
   //    caller can reject with the correct reason instead of silently accepting.
   bool FindRecentEngineeredSweep(CSymbolContext *ctx, const datetime since,
                                  SLiquidityLevel &outLevel, bool &usedExperimental,
                                  bool &experimentalSeen)
     {
      usedExperimental=false; experimentalSeen=false;
      if(ctx==NULL) return false;
      int n=ctx.liquidity.Count();

      // pass 1: confirmed swing-based inducement
      for(int i=n-1; i>=0; i--)
        {
         SLiquidityLevel lv;
         ZeroMemory(lv);
         if(!ctx.liquidity.Get(i,lv)) continue;
         if(!IsConfirmedInducement(lv)) continue;
         if(!SweepUsable(lv,since)) continue;
         outLevel=lv;
         return true;
        }

      // pass 2: experimental equality heuristic - never silently sufficient
      for(int i=n-1; i>=0; i--)
        {
         SLiquidityLevel lv;
         ZeroMemory(lv);
         if(!ctx.liquidity.Get(i,lv)) continue;
         if(!IsExperimentalEquality(lv)) continue;
         if(!SweepUsable(lv,since)) continue;
         experimentalSeen=true;
         if(!ExperimentalAllowed()) continue;   // refused: heuristic alone
         outLevel=lv;
         usedExperimental=true;
         return true;
        }
      return false;
     }

public:
   CType2Scaling() { m_m1ScanBars=120; }
   virtual ~CType2Scaling() { }

   virtual void Init(CSMCConfig *cfg, CSMCLogger *log, const ENUM_ENTRY_TYPE type)
     {
      IEntryStrategy::Init(cfg,log,ENTRY_TYPE_2);
      m_m1ScanBars=120;
     }

   virtual bool Evaluate(CSymbolContext *ctx, const datetime now, SStrategySignal &out)
     {
      SMCInitSignal(out,ENTRY_TYPE_2);
      out.state=STRAT_IDLE;
      if(ctx==NULL) { out.reject=REJ_INVALID_CONFIGURATION; out.note="null context"; return false; }
      if(!m_enabled) { out.reject=REJ_STRATEGY_DISABLED; out.note="Type2 disabled"; return false; }

      //--- Type 2 is SCALING ONLY: it must never open the first position.
      if(ctx.campaignId==0)
         return Fail(ctx,out,REJ_SCALING_BLOCKED,"no active campaign on "+ctx.symbol+" (Type2 is scaling only)");

      //--- explicit campaign-state scaling restriction
      if(ctx.campaignState==CAMP_SCALING_BLOCKED)
         return Fail(ctx,out,REJ_SCALING_BLOCKED,"campaign scaling blocked until target reached");

      if(!ctx.analysis.historyReady)
         return Fail(ctx,out,REJ_HISTORY_NOT_READY,"history not ready: "+ctx.data.NotReadySlots());

      CStrategyStateMachine *sm=ctx.StrategyMachine(ENTRY_TYPE_2);
      if(sm==NULL) return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"no state machine");
      const int SI=1;   // Type 2 owns setups[1]

      if(sm.State()==STRAT_IDLE)
        {
         if(!sm.Transition(STRAT_HTF_CONTEXT_READY,"campaign active","scaling engine armed"))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition from IDLE");
         out.state=sm.State();
        }

      //=== 1+2. engineered liquidity identified and swept ==========
      if(sm.State()==STRAT_HTF_CONTEXT_READY || sm.State()==STRAT_WAITING_FOR_PRICE)
        {
         datetime since=now-(datetime)(60*60*24);   // engineering horizon: 24h
         if(m_cfg!=NULL && m_cfg.ObExpiryBars>0)
            since=now-(datetime)(m_cfg.ObExpiryBars*PeriodSeconds(TF_SETUP));

         SLiquidityLevel lv;
         ZeroMemory(lv);
         bool usedExperimental=false, experimentalSeen=false;
         if(!FindRecentEngineeredSweep(ctx,since,lv,usedExperimental,experimentalSeen))
           {
            if(experimentalSeen && !ExperimentalAllowed())
               return Fail(ctx,out,REJ_EXPERIMENTAL_EVIDENCE_ONLY,
                           "only equal-high/low (EXPERIMENTAL) liquidity was swept; "
                           "refused as trade evidence (spec 2.3)");
            ctx.setups[SI].barsSince++;
            if(m_cfg!=NULL && m_cfg.SetupMaxAgeBars>0 &&
               ctx.setups[SI].barsSince>m_cfg.SetupMaxAgeBars)
              { sm.Expire("no engineered sweep"); return Fail(ctx,out,REJ_SETUP_EXPIRED,
                                                             "no engineered liquidity sweep in time"); }
            return Wait(ctx,out,REJ_NO_ENGINEERED_LIQUIDITY,
                        "no swept CONFIRMED inducement liquidity");
           }
         if(usedExperimental && m_log!=NULL)
            m_log.Warn("Type2",ctx.symbol+" scale-in gated on EXPERIMENTAL equal-high/low evidence");

         ctx.setups[SI].side=(lv.bullishSweep ? SIDE_BUY : SIDE_SELL);
         ctx.setups[SI].liquidityId=lv.id;
         ctx.setups[SI].startTime=now;
         if(sm.State()==STRAT_WAITING_FOR_PRICE) sm.Transition(STRAT_IDLE,"re-arm","new engineered sweep");
         sm.Transition(STRAT_HTF_CONTEXT_READY,
                       (usedExperimental?"EXPERIMENTAL equality sweep":"confirmed inducement sweep"),
                       SMCLiquidityKindText(lv.kind)+" @"+DoubleToString(lv.price,_Digits)+
                       " evidence="+SMCLiquidityEvidenceText(lv.evidence));
         out.sweepConfirmed=true;
         out.state=sm.State();
        }

      if(sm.State()==STRAT_HTF_CONTEXT_READY)
        {
         //--- PHASE 1 FIX: HTF_CONTEXT_READY -> LIQUIDITY_CONFIRMED is NOT a legal
         //    transition in CStrategyStateMachine, so Type 2 could never advance
         //    (discovered by executing Test_StrategyGaps). Walk the mandated legal
         //    path instead, with an explicit precondition per step:
         //      engineered liquidity identified -> waiting for price -> sweep held.
         if(!sm.Transition(STRAT_POI_IDENTIFIED,"engineered liquidity identified",
                           "liq="+IntegerToString((long)ctx.setups[SI].liquidityId)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to POI_IDENTIFIED");
         if(!sm.Transition(STRAT_WAITING_FOR_PRICE,"waiting for the sweep to hold",
                           "liq="+IntegerToString((long)ctx.setups[SI].liquidityId)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to WAITING_FOR_PRICE");
         if(!sm.Transition(STRAT_LIQUIDITY_CONFIRMED,"sweep confirmed","scaling scan"))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to LIQUIDITY_CONFIRMED");
         out.state=sm.State();
        }

      //=== 3. optional LTF confirmation (CHoCH) — recorded, not required
      //       (spec says "Optional LTF sweep or CHoCH confirmation")
      if(sm.State()==STRAT_LIQUIDITY_CONFIRMED)
        {
         MqlRates m1[];
         int n1=ctx.data.ClosedBars(TF_EXEC,m1);
         if(n1<30) return Fail(ctx,out,REJ_HISTORY_NOT_READY,"M1 not ready");
         out.chochConfirmed=(ctx.internal.Direction()==
                             (ctx.setups[SI].side==SIDE_BUY ? STRUCT_BULLISH : STRUCT_BEARISH));

         //=== 4. identify the M1 OB ================================
         SOrderBlock ob;
         if(!CStrategyHelpers::FindPrecedingOrderBlock(m1,n1,n1-1,ctx.setups[SI].side,8,ob))
           {
            //--- PHASE 3 FIX (defect D3): bounded wait (previously unbounded)
            ctx.setups[SI].barsSince++;
            if(m_cfg!=NULL && m_cfg.SetupMaxAgeBars>0 &&
               ctx.setups[SI].barsSince>m_cfg.SetupMaxAgeBars)
              { sm.Expire("no M1 OB for scaling"); return Fail(ctx,out,REJ_SETUP_EXPIRED,
                                                              "no M1 OB for scaling in time"); }
            return Wait(ctx,out,REJ_OB_NOT_VALID,"no M1 OB for scaling");
           }

         //--- PHASE 1 FIX (F5): an order block must be a real, non-degenerate zone
         //    before it can gate a scale-in. Reject a zero/inverted range outright
         //    instead of registering it.
         if(!(ob.high>ob.low) || ob.low<=0.0)
            return Fail(ctx,out,REJ_OB_NOT_VALID,"degenerate M1 OB zone for scaling");
         if(!ob.displacementConfirmed && ob.barIndex>=n1-1)
            return Wait(ctx,out,REJ_OB_NOT_VALID,"M1 OB has no displacement yet");

         ob.liquidityHunted=true;
         ob.htfBiasValid=true;
         ob.htfBiasAtCreation=ctx.analysis.externalBias;
         ob.fromM15=false;
         ob.linkedLiquidityId=ctx.setups[SI].liquidityId;
         SMCId obId=ctx.m1Blocks.Register(ob);
         if(obId==SMC_ID_NONE) return Fail(ctx,out,REJ_OB_NOT_VALID,"M1 OB registration failed");
         ctx.setups[SI].obId=obId;
         ctx.setups[SI].active=true;
         //--- PHASE 3 FIX (defect D9): LIQUIDITY_CONFIRMED -> WAITING_FOR_RETEST is
         //    NOT a legal transition in CStrategyStateMachine (the permitted path is
         //    LIQUIDITY_CONFIRMED -> ENTRY_CONFIRMATION -> WAITING_FOR_RETEST), so
         //    Type 2 could never reach its retest stage. Worse, the failed transition
         //    left the machine in LIQUIDITY_CONFIRMED, so every later evaluation
         //    registered ANOTHER order block and failed again (observed on real data:
         //    313,650 "illegal transition" rejections in one six-month run).
         //    The legal two-step path is walked explicitly, exactly like Type 3.
         if(!sm.Transition(STRAT_ENTRY_CONFIRMATION,"M1 OB identified",
                           "ob="+IntegerToString((long)obId)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to ENTRY_CONFIRMATION");
         if(!sm.Transition(STRAT_WAITING_FOR_RETEST,"awaiting M1 OB retest",
                           "ob="+IntegerToString((long)obId)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to WAITING_FOR_RETEST");
         out.state=sm.State();
        }

      //=== 5. retest, then hand to risk validation ==================
      if(sm.State()==STRAT_WAITING_FOR_RETEST)
        {
         MqlRates m1[];
         int n1=ctx.data.ClosedBars(TF_EXEC,m1);
         if(n1<5) return Fail(ctx,out,REJ_HISTORY_NOT_READY,"M1 not ready");

         SOrderBlock ob;
         if(!ctx.m1Blocks.GetById(ctx.setups[SI].obId,ob))
            return Fail(ctx,out,REJ_OB_NOT_VALID,"M1 OB lost");
         if(!ctx.m1Blocks.IsFresh(ctx.setups[SI].obId))
           {
            out.obFresh=false;
            sm.Reject(REJ_OB_ALREADY_MITIGATED,"OB state="+SMCObStateText(ob.state));
            return Fail(ctx,out,REJ_OB_ALREADY_MITIGATED,"M1 OB already mitigated");
           }
         out.obFresh=true;

         if(!CStrategyHelpers::OrderBlockRetested(m1,n1-1,ob,ctx.setups[SI].side))
           {
            ctx.setups[SI].barsSince++;
            if(m_cfg!=NULL && m_cfg.MaxBarsForRetest>0 &&
               ctx.setups[SI].barsSince>m_cfg.MaxBarsForRetest)
              { sm.Expire("retest window exceeded"); return Fail(ctx,out,REJ_SETUP_EXPIRED,
                                                                "M1 OB not retested in time"); }
            return Wait(ctx,out,REJ_RETEST_NOT_CONFIRMED,"waiting for M1 OB retest");
           }

         //--- PHASE 3 (defect D2) guard: a scale-in must not carry a stop on the
         //    profit side of its own entry. Type 2 defines no independent target
         //    (the campaign target owns the exit), so only the stop is checked.
         double entryRef2=m1[n1-1].close;
         double stopRef2=CStrategyHelpers::StopForSide(out.side,ob.low,ob.high);
         if(!CStrategyHelpers::StopOnLossSide(out.side,entryRef2,stopRef2))
           {
            sm.Reject(REJ_INVALID_STOP_LOSS,"scale-in stop not on the loss side");
            return Fail(ctx,out,REJ_INVALID_STOP_LOSS,
                        "scale-in stop is not on the loss side of the entry");
           }

         out.ready=true;
         out.type=ENTRY_TYPE_2;
         out.side=ctx.setups[SI].side;
         out.htfBias=ctx.analysis.externalBias;
         out.entryPrice=entryRef2;
         out.stopPrice=stopRef2;
         out.targetPrice=0.0;   // scaling targets follow the campaign, not a new structure target
         out.obId=ctx.setups[SI].obId;
         out.liquidityId=ctx.setups[SI].liquidityId;
         out.sweepConfirmed=true;
         out.reject=REJ_NONE;
         out.note="Type2 scale-in candidate";
         sm.Transition(STRAT_RISK_VALIDATION,"M1 OB retested","entry="+DoubleToString(out.entryPrice,_Digits));
         out.state=sm.State();
         return true;
        }

      out.state=sm.State();
      return false;
     }
  };

#endif // SMC_TYPE2SCALING_MQH
//+------------------------------------------------------------------+
