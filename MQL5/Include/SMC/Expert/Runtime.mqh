//+------------------------------------------------------------------+
//|                                                      Runtime.mqh |
//|  The multi-symbol runtime: scanning, orchestration, execution.    |
//|  (spec §6, §7, §8, §9)                                           |
//|                                                                  |
//|  Responsibilities:                                                |
//|    * per-symbol isolated analysis pipeline                        |
//|    * OnTimer multi-symbol scan / OnTick fast path for the chart    |
//|    * strategy evaluation -> risk -> validation -> execution        |
//|    * position management independent of entry sessions             |
//|    * persistence + broker reconciliation                          |
//+------------------------------------------------------------------+
#ifndef SMC_RUNTIME_MQH
#define SMC_RUNTIME_MQH

#include <SMC/Core/Config.mqh>
#include <SMC/Core/Constants.mqh>
#include <SMC/Core/Ids.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/StateMachine.mqh>
#include <SMC/Market/SymbolRegistry.mqh>
#include <SMC/Market/SessionManager.mqh>
#include <SMC/Liquidity/DailyLiquidity.mqh>
#include <SMC/Expert/AnalysisPipeline.mqh>
#include <SMC/Liquidity/SessionLiquidity.mqh>
#include <SMC/Structure/InducementDetector.mqh>
#include <SMC/Strategies/SymbolContext.mqh>
#include <SMC/Strategies/Type1Conservative.mqh>
#include <SMC/Strategies/Type2Scaling.mqh>
#include <SMC/Strategies/Type3LiquidityHunt.mqh>
#include <SMC/Risk/CampaignRisk.mqh>
#include <SMC/Risk/PortfolioRisk.mqh>
#include <SMC/Risk/RiskManager.mqh>
#include <SMC/Execution/OrderValidator.mqh>
#include <SMC/Execution/TradeExecutor.mqh>
#include <SMC/Execution/PositionManager.mqh>
#include <SMC/Execution/TradeTransactionHandler.mqh>
#include <SMC/Execution/RecoveryManager.mqh>
#include <SMC/Analytics/TradeJournal.mqh>
#include <SMC/Analytics/SignalLogger.mqh>
#include <SMC/Analytics/PerformanceMetrics.mqh>
#include <SMC/UI/Dashboard.mqh>
#include <SMC/UI/ChartObjects.mqh>

//--- order comment per strategy (short, broker safe)
string SMC_ENTRY_COMMENT(const ENUM_ENTRY_TYPE t)
  {
   switch(t)
     {
      case ENTRY_TYPE_1: return "SMC-T1";
      case ENTRY_TYPE_2: return "SMC-T2";
      case ENTRY_TYPE_3: return "SMC-T3";
      default:           return "SMC";
     }
  }

//+------------------------------------------------------------------+
//| Adapter: exposes persisted OB mitigation to the OB managers.      |
//| Single source of truth stays CRecoveryManager; the managers only   |
//| consume a read-only predicate (dependency inversion, PoLP).        |
//+------------------------------------------------------------------+
class CObMitigationHistoryAdapter : public IObMitigationHistory
  {
private:
   CRecoveryManager *m_rec;
public:
   CObMitigationHistoryAdapter() { m_rec=NULL; }
   void Attach(CRecoveryManager *rec) { m_rec=rec; }

   virtual bool IsZoneMitigated(const string symbol, const datetime obTime,
                                const double high, const double low,
                                datetime &mitTime, double &mitPrice,
                                int &touchCount) const
     {
      mitTime=0; mitPrice=0.0; touchCount=0;
      if(m_rec==NULL || !m_rec.IsInitialised()) return false;
      SRecoveryObMitigation o;
      ZeroMemory(o);
      if(!m_rec.FindObMitigationByZone(symbol,obTime,high,low,o)) return false;
      mitTime=o.mitigatedTime; mitPrice=o.mitigationPrice; touchCount=o.touchCount;
      return true;
     }
  };

class CExpertRuntime
  {
private:
   //--- configuration & infrastructure
   CSMCConfig              m_cfg;
   CSMCLogger              m_log;
   CSymbolRegistry         m_reg;
   CSessionManager         m_sessions;
   CSMCIdGenerator         m_ids;
   CSMCSignalDeduper       m_dedup;

   //--- per-symbol state
   CSymbolContext          m_ctx[];
   int                     m_symbolCount;

   //--- engines
   CType1Conservative      m_type1;
   CType2Scaling           m_type2;
   CType3LiquidityHunt     m_type3;

   //--- risk
   CCampaignRisk           m_campRisk;
   CPortfolioRisk          m_portRisk;
   CRiskManager            m_risk;

   //--- execution
   COrderValidator         m_validator;
   CTradeExecutor          m_executor;
   CPositionManager        m_positions;
   CTradeTransactionHandler m_txn;
   CRecoveryManager        m_recovery;

   //--- analytics / ui
   CTradeJournal           m_journal;
   CSignalLogger           m_signals;
   CPerformanceMetrics     m_metrics;
   CDashboard              m_dash;
   CChartObjects           m_objects;

   //--- runtime
   bool                    m_ready;
   bool                    m_tradingEnabled;
   datetime                m_lastTimerScan;
   string                  m_lastError;
   int                     m_signalsEvaluated;
   int                     m_ordersSent;
   CObMitigationHistoryAdapter m_obHistory;
   datetime                m_lastChartRedraw;
   datetime                m_lastChartPrune;

   //--- helpers -----------------------------------------------------
   CSymbolContext* ContextAt(const int i)
     {
      if(i<0 || i>=m_symbolCount) return NULL;
      return GetPointer(m_ctx[i]);
     }

   void LogReject(CSymbolContext *ctx, const SStrategySignal &sig)
     {
      if(ctx==NULL) return;
      SSignalRecord r;
      ZeroMemory(r);
      r.symbol=ctx.symbol;
      r.timeframe=TF_SETUP;
      r.entryType=sig.type;
      r.side=sig.side;
      r.htfBias=(ctx.analysis.valid ? ctx.analysis.externalBias : STRUCT_UNKNOWN);
      r.structureId=sig.structureId;
      r.poiId=sig.poiId;
      r.liquidityId=sig.liquidityId;
      r.obId=sig.obId;
      r.sweepConfirmed=sig.sweepConfirmed;
      r.bosConfirmed=sig.bosConfirmed;
      r.chochConfirmed=sig.chochConfirmed;
      r.fvgValid=sig.fvgValid;
      r.obFresh=sig.obFresh;
      r.session=m_sessions.ActiveSession(TimeGMT());
      r.riskPercent=m_cfg.RiskPercent;
      r.state=sig.state;
      r.decision=DECISION_REJECTED;
      r.rejectReason=sig.reject;
      r.time=TimeCurrent();
      r.note=sig.note;
      // Waiting conditions are high-frequency; only log actionable rejections.
      if(sig.reject!=REJ_NONE && !sig.waiting)
         m_signals.Record(r);
     }

   //--- build/refresh the liquidity map for one symbol ---------------
   //    PHASE 2: the analysis pipeline lives in ONE place
   //    (SMC/Expert/AnalysisPipeline.mqh). The historical replay engine calls
   //    the same helper, so the liquidity inputs the production strategies see
   //    can never drift between live and replay. The only caller-supplied
   //    difference is the price `point` (broker symbol here, CSV precision in
   //    replay).
   void RefreshLiquidity(CSymbolContext *ctx, const int n15, const MqlRates &m15[])
     {
      if(ctx==NULL) return;
      MqlRates d1[];
      int nd1=ctx.data.ClosedBars(TF_CONTEXT_D1,d1);
      double point=SymbolInfoDouble(ctx.symbol,SYMBOL_POINT);
      if(point<=0.0) point=SymbolInfoDouble(ctx.symbol,SYMBOL_TRADE_TICK_SIZE);
      if(point<=0.0) point=0.00001;
      CAnalysisPipeline::RefreshLiquidity(ctx,m_cfg,n15,m15,nd1,d1,point,TimeCurrent());
     }
   //--- persist OB mitigations; SaveObMitigationEx is only called when the
   //    zone is not already recorded, so repeated bars cannot duplicate lines.
   void PersistMitigations(CSymbolContext *ctx, COrderBlockManager *mgr)
     {
      if(ctx==NULL || mgr==NULL) return;
      int n=mgr.Count();
      for(int i=0; i<n; i++)
        {
         SOrderBlock ob;
         if(!mgr.Get(i,ob)) continue;
         if(ob.state!=OB_MITIGATED) continue;
         if(ob.mitigatedTime==0) continue;
         SRecoveryObMitigation existing;
         ZeroMemory(existing);
         if(m_recovery.FindObMitigationByZone(ctx.symbol,ob.time,ob.high,ob.low,existing)) continue;
         m_recovery.SaveObMitigationEx(ob.id,ctx.symbol,ob.time,ob.high,ob.low,
                                       ob.mitigatedTime,ob.mitigationPrice,ob.touchCount);
        }
     }

   //--- per-symbol analysis + strategy evaluation --------------------
   void ProcessSymbol(const int idx, const bool tickDriven)
     {
      CSymbolContext *ctx=ContextAt(idx);
      if(ctx==NULL || ctx.blacklisted) return;

      //--- data refresh (cheap: CopyRates per timeframe)
      ctx.data.UpdateAll();
      if(!ctx.data.HistoryReady())
        {
         ctx.analysis.historyReady=false;
         ctx.analysis.valid=false;
         return;
        }
      ctx.analysis.historyReady=true;

      //--- closed-bar arrays
      MqlRates h4[], h1[], m15[], m5[], m1[];
      int n4 =ctx.data.ClosedBars(TF_EXTERNAL,h4);
      int n1h=ctx.data.ClosedBars(TF_BIAS,h1);
      int n15=ctx.data.ClosedBars(TF_SETUP,m15);
      int n5 =ctx.data.ClosedBars(TF_EXEC_MID,m5);
      int n1 =ctx.data.ClosedBars(TF_EXEC,m1);
      if(n4<20 || n15<30 || n1<30)
        {
         ctx.analysis.historyReady=false;
         return;
        }

      //--- structure: external (H4), internal (M15)  [independent]
      ctx.external.Update(h4,n4);
      ctx.internal.Update(m15,n15);

      ctx.analysis.externalBias=ctx.external.Direction();
      ctx.analysis.internalBias=ctx.internal.Direction();
      ctx.analysis.m15ClosedBars=n15;
      ctx.analysis.m1ClosedBars=n1;
      ctx.analysis.valid=true;
      ctx.analysis.barTime=m15[n15-1].time;
      ctx.analysis.lastClose=m15[n15-1].close;

      //--- day / session extremes for context + targets
      MqlRates d1[];
      int nd1=ctx.data.ClosedBars(TF_CONTEXT_D1,d1);
      double dh=0, dl=0; datetime dd=0;
      if(nd1>0 && CDailyLiquidity::PreviousDayExtremes(d1,nd1,dh,dl,dd))
        { ctx.analysis.dayHigh=dh; ctx.analysis.dayLow=dl; }

      //--- liquidity map + state machine updates
      RefreshLiquidity(ctx,n15,m15);
      ctx.liquidity.UpdateOnBar(m15,n15-1);
      ctx.m15Blocks.UpdateOnBar(m15,n15-1);
      // NOTE: the M1 OB mitigation pass is deliberately deferred until AFTER the
      // strategies run. The retest bar IS the first wick touch, so consuming it
      // first marked the OB mitigated before Type 1/2 could evaluate the retest,
      // making approval structurally unreachable (Phase 1 defect found by replay).

      //--- persist any newly mitigated OB so it survives a restart (idempotent)
      PersistMitigations(ctx,GetPointer(ctx.m15Blocks));

      //--- evaluate strategies on a new bar only
      bool newM15=(ctx.lastM15BarIndex!=n15-1);
      bool newM1 =(ctx.lastM1BarIndex !=n1-1);
      if(!newM15 && !newM1) return;
      ctx.lastM15BarIndex=n15-1;
      ctx.lastM1BarIndex=n1-1;

      datetime now=TimeCurrent();
      SStrategySignal sig;

      //--- Type 1 (can open a campaign)
      if(m_type1.Enabled())
        {
         SMCInitSignal(sig,ENTRY_TYPE_1);
         if(m_type1.Evaluate(ctx,now,sig))
           {
            HandleSignal(ctx,sig);
           }
         else if(sig.reject!=REJ_NONE) LogReject(ctx,sig);
        }

      //--- Type 3 (can open a campaign)
      if(m_type3.Enabled())
        {
         SMCInitSignal(sig,ENTRY_TYPE_3);
         if(m_type3.Evaluate(ctx,now,sig))
           {
            HandleSignal(ctx,sig);
           }
         else if(sig.reject!=REJ_NONE) LogReject(ctx,sig);
        }

      //--- Type 2 (scaling only, requires an active campaign)
      if(m_type2.Enabled() && ctx.campaignId!=0)
        {
         SMCInitSignal(sig,ENTRY_TYPE_2);
         if(m_type2.Evaluate(ctx,now,sig))
           {
            HandleSignal(ctx,sig);
           }
         else if(sig.reject!=REJ_NONE) LogReject(ctx,sig);
        }

      //--- consume the M1 bar for OB mitigation AFTER evaluation (see note above),
      //    and only once per closed bar (UpdateOnBar is idempotent per bar index).
      ctx.m1Blocks.UpdateOnBar(m1,n1-1);
      PersistMitigations(ctx,GetPointer(ctx.m1Blocks));

      //--- PHASE 4 FIX (A-1): release the post-scale-in scaling block when the
      //--- campaign's M1 swing/pullback release target is reached. The block is
      //--- set after a Type 2 scale-in (HandleSignal) but had NO production
      //--- caller to release it, so one scale-in disabled scaling for the rest of
      //--- the campaign (Phase 4 audit finding A-1). The release rule itself is
      //--- unchanged (CCampaignRisk::TryReleaseScaling); only its caller was
      //--- missing.
      if(ctx.campaignId!=0 && m_campRisk.IsScalingBlocked(ctx.campaignId))
        {
         string relDetail="";
         if(m_campRisk.TryReleaseScaling(ctx.campaignId,m1[n1-1].close,m1[n1-1].high,
                                         m1[n1-1].low,relDetail))
           {
            ctx.campaignState=CAMP_SCALING_ALLOWED;
            m_log.Info("runtime",ctx.symbol+" "+relDetail);
           }
        }
      //--- PHASE 3 FIX (defect D1): a strategy machine that reached a terminal
      //    REJECTED/EXPIRED state while NO campaign is active must be re-armed,
      //    otherwise one expired setup silences that strategy on this symbol for
      //    the rest of the session (Phase 2 finding D1). The state machine already
      //    allows REJECTED/EXPIRED -> IDLE; this takes that edge and clears the
      //    per-strategy setup state. No detection rule is touched.
      int rearmed=CStrategyHelpers::ReArmTerminalStrategies(ctx,"re-arm after terminal state (no campaign)");
      if(rearmed>0)
         m_log.Info("runtime",ctx.symbol+" re-armed "+IntegerToString(rearmed)+
                    " terminal strategy machine(s)");
     }

   //--- the full execution gate -------------------------------------
   //+---------------------------------------------------------------+
   //| PHASE 3 FIX (defect D6).                                      |
   //|                                                               |
   //| A signal that passes every analysis gate and is then refused   |
   //| by an EXECUTION-side gate (session, duplicate, campaign, risk, |
   //| broker validation, execute failure) used to leave its strategy  |
   //| machine parked in RISK_VALIDATION. No strategy branch handles   |
   //| that state, so the symbol silently stopped scanning forever.    |
   //|                                                               |
   //| This helper logs the rejection exactly as before AND moves the  |
   //| machine to its terminal REJECTED state, which the D1 re-arm     |
   //| rule then resets so the strategy can look for the next setup.   |
   //| No detection rule, threshold or ordering changes.               |
   //+---------------------------------------------------------------+
   void GateReject(CSymbolContext *ctx, SStrategySignal &sig)
     {
      LogReject(ctx,sig);
      if(ctx==NULL) return;
      CStrategyStateMachine *sm=ctx.StrategyMachine(sig.type);
      if(sm==NULL) return;
      if(sm.State()!=STRAT_RISK_VALIDATION) return;
      sm.Reject(sig.reject,sig.note);
     }
   void HandleSignal(CSymbolContext *ctx, SStrategySignal &sig)
     {
      if(ctx==NULL) return;
      m_signalsEvaluated++;

      //--- 1) session gate (entries only; management is not gated)
      bool inSession=m_sessions.IsEntryAllowed(TimeGMT());
      if(!inSession)
        {
         sig.reject=REJ_OUTSIDE_SESSION;
         sig.note=m_sessions.Describe(TimeGMT());
         GateReject(ctx,sig);
         return;
        }

      //--- 2) duplicate signal gate (persisted across restarts)
      string key=CSMCSignalDeduper::MakeKey(ctx.symbol,sig.type,sig.side,
                                            sig.structureId,sig.obId,ctx.analysis.barTime);
      if(m_dedup.Contains(key))
        {
         sig.reject=REJ_DUPLICATE_SIGNAL;
         sig.note="signal key already processed";
         GateReject(ctx,sig);
         return;
        }

      //--- 3) campaign identity --------------------------------------
      bool startsCampaign=(ctx.campaignId==0);
      if(!startsCampaign && sig.type==ENTRY_TYPE_1)
        {
         // Type 1 opens campaigns; if one is already live on this symbol, skip.
         sig.reject=REJ_DUPLICATE_SIGNAL;
         sig.note="campaign already active on symbol";
         GateReject(ctx,sig);
         return;
        }

      //--- 3a) campaign-consistency gates (PHASE 1 FIXES F9/F8)
      if(!startsCampaign)
        {
         CCampaign camp;
         ZeroMemory(camp);
         if(!m_campRisk.GetById(ctx.campaignId,camp))
           {
            sig.reject=REJ_INVALID_CONFIGURATION;
            sig.note="campaign "+IntegerToString((long)ctx.campaignId)+" not found in risk engine";
            GateReject(ctx,sig);
            return;
           }
         if(camp.state==CAMP_RECOVERY_REQUIRED)
           {
            sig.reject=REJ_RECOVERY_REQUIRED;
            sig.note="campaign is in RECOVERY_REQUIRED; scaling refused";
            GateReject(ctx,sig);
            return;
           }
         if(camp.side!=sig.side)
           {
            sig.reject=REJ_SCALING_BLOCKED;
            sig.note="scale-in direction "+SMCSideText(sig.side)+
                     " does not match campaign direction "+SMCSideText(camp.side);
            GateReject(ctx,sig);
            return;
           }
         if(m_campRisk.IsScalingBlocked(ctx.campaignId))
           {
            sig.reject=REJ_SCALING_BLOCKED;
            sig.note="campaign scaling blocked until the release target is reached";
            GateReject(ctx,sig);
            return;
           }
        }

      //--- 3b) RECOVERY_REQUIRED gate: a symbol whose local state conflicts with
      //        broker state must not create new entries (spec §9).
      if(m_recovery.IsRecoveryRequired(ctx.symbol))
        {
         sig.reject=REJ_RECOVERY_REQUIRED;
         sig.note="symbol is in RECOVERY_REQUIRED: "+m_recovery.RecoveryDetail();
         GateReject(ctx,sig);
         return;
        }

      //--- 3c) PRE-FLIGHT portfolio/campaign gate (PHASE 1 FIX D-02).
      //    Must run BEFORE the order: the previous implementation registered the
      //    campaign AFTER the fill, so a rejected campaign left a position that
      //    then had to be emergency-closed. Fail closed here instead.
      if(startsCampaign)
        {
         ENUM_REJECT_REASON preason=REJ_NONE;
         string pdetail="";
         if(!m_portRisk.CanStartCampaign(m_campRisk.TotalOpenRisk(),0.0,
                                         m_campRisk.ActiveCampaignCount(),preason,pdetail))
           {
            sig.reject=preason;
            sig.note="pre-flight campaign gate: "+pdetail;
            GateReject(ctx,sig);
            return;
           }
        }

      //--- 3d) DAILY LOSS LIMIT — single authoritative source (PHASE 1 FIX D-01/D-03).
      //    CPortfolioRisk is the only gate; PerformanceMetrics keeps the metric but
      //    is no longer consulted for entry eligibility.
      {
         ENUM_REJECT_REASON dreason=REJ_NONE;
         string ddetail="";
         if(m_portRisk.DailyLossLimitBreached(dreason,ddetail))
           {
            sig.reject=dreason;
            sig.note="daily loss limit: "+ddetail;
            GateReject(ctx,sig);
            return;
           }
      }

      //--- 4) risk plan ---------------------------------------------
      SMCId planCampaign=(startsCampaign ? 0 : ctx.campaignId);
      SRiskPlan plan;
      ENUM_REJECT_REASON reason=REJ_NONE;
      string detail="";
      if(!m_risk.BuildPlan(ctx.symbol,sig.side,sig.entryPrice,sig.stopPrice,sig.targetPrice,
                            planCampaign,plan,reason,detail))
        {
         sig.reject=reason;
         sig.note=detail;
         GateReject(ctx,sig);
         return;
        }

      //--- 5) broker / session / spread / margin validation ----------
      SSymbolSpecs specs;
      if(!m_reg.GetSpecs(ctx.symbol,specs))
        {
         sig.reject=REJ_INVALID_CONFIGURATION;
         sig.note="symbol specs unavailable";
         GateReject(ctx,sig);
         return;
        }
      string checks="";
      if(!m_validator.Validate(ctx.symbol,sig.side,plan,specs,inSession,&m_dedup,key,
                                reason,detail,checks))
        {
         sig.reject=reason;
         sig.note=detail;
         GateReject(ctx,sig);
         return;
        }

      //--- 6) state machine: RISK_VALIDATION -> READY -> EXECUTING ---
      CStrategyStateMachine *sm=ctx.StrategyMachine(sig.type);
      if(sm!=NULL)
        {
         //--- PHASE 1 FIX (F4): no state forcing. A signal may only execute from
         //    RISK_VALIDATION, which the strategy itself must have reached.
         if(sm.State()!=STRAT_RISK_VALIDATION)
           {
            sig.reject=REJ_INVALID_CONFIGURATION;
            sig.note="signal produced outside RISK_VALIDATION (state="+
                     SMCStrategyStateText(sm.State())+")";
            GateReject(ctx,sig);
            return;
           }
         sm.Transition(STRAT_READY_TO_EXECUTE,"risk plan valid",
                       "vol="+DoubleToString(plan.volume,2)+" risk="+DoubleToString(plan.riskMoney,2));
         sm.Transition(STRAT_EXECUTING,"sending order","checks="+checks);
        }

      //--- 6b) duplicate scale-in guard across restarts (PHASE 1 FIX F10)
      if(sig.type==ENTRY_TYPE_2)
        {
         if(!m_recovery.ClaimScaleInMarker(ctx.campaignId,key))
           {
            sig.reject=REJ_DUPLICATE_SIGNAL;
            sig.note="scale-in marker already claimed for this campaign/signal";
            GateReject(ctx,sig);
            return;
           }
        }

      //--- 7) execute ------------------------------------------------
      long magic=m_cfg.MagicForStrategy(sig.type);
      ulong ticket=0, deal=0;
      double filled=0.0;
      string comment=SMC_ENTRY_COMMENT(sig.type);
      bool sent=m_executor.ExecuteMarket(ctx.symbol,plan,m_cfg.MaxSlippagePoints,comment,
                                         ticket,deal,filled,reason,detail);
      if(!sent || ticket==0)
        {
         sig.reject=(reason!=REJ_NONE ? reason : REJ_INVALID_CONFIGURATION);
         sig.note="execute failed: "+detail;
         if(sm!=NULL) sm.Transition(STRAT_IDLE,"execution failed","no position created");
         GateReject(ctx,sig);
         m_lastError="execute failed "+ctx.symbol+": "+detail;
         m_log.Error("runtime",ctx.symbol+" order failed: "+detail);
         return;
        }
      m_ordersSent++;

      //--- 8) register the broker-confirmed position ------------------
      //      Broker ticket is the source of truth; risk is recorded from the
      //      FILLED volume, not the requested volume.
      double actualVolume=(filled>0.0 ? filled : plan.volume);
      double actualRisk=plan.riskMoney;
      if(filled>0.0 && plan.volume>0.0 && MathAbs(filled-plan.volume)>1e-8)
        {
         actualRisk=plan.riskMoney*(filled/plan.volume);
        }

      if(startsCampaign)
        {
         SMCId cid=m_campRisk.CreateCampaign(ctx.symbol,sig.type,sig.side,
                                             plan.entryPrice,plan.stopPrice,
                                             AccountInfoDouble(ACCOUNT_EQUITY),reason,detail);
         if(cid==0)
           {
            // The position exists but cannot be accounted for. This is a safety
            // event: close it rather than run unaccounted risk.
            m_log.Error("runtime",ctx.symbol+" campaign creation failed after fill ("+detail+
                        "); closing unprotected-by-budget position "+IntegerToString((long)ticket));
            string cd="";
            m_executor.ClosePosition(ctx.symbol,ticket,cd);
            if(sm!=NULL) sm.Transition(STRAT_IDLE,"campaign registration failed","position closed");
            return;
           }
         ctx.campaignId=cid;
         ctx.campaignState=CAMP_INITIAL_ENTRY;
        }

      if(!m_campRisk.AddPositionRisk(ctx.campaignId,ticket,actualRisk,actualVolume,plan.entryPrice,
                                     reason,detail))
        {
         m_log.Error("runtime",ctx.symbol+" campaign risk registration failed: "+detail);
         EncodeRecoveryEntry(ctx,sig,plan,ticket,actualRisk,actualVolume);
        }

      // position manager registers tickets via ManagePosition/Reconcile
      m_journal.Append(MakeOpenEntry(ctx,sig,plan,ticket,actualVolume,actualRisk));
      m_dedup.Register(key,TimeCurrent());

      //--- 9) campaign state + Type 2 scaling restriction -----------
      ctx.campaignState=(startsCampaign ? CAMP_INITIAL_ENTRY : CAMP_SCALING_ALLOWED);
      if(ctx.campaignState==CAMP_SCALING_ALLOWED)
        {
         // After a Type-2 inducement sweep entry, block further scaling until the
         // relevant M1 swing/pullback target is reached (spec §2 Type 2).
         double release=0.0;
         MqlRates m1[];
         int nb=ctx.data.ClosedBars(TF_EXEC,m1);
         if(nb>3)
           {
            double lvl=0; int li=-1;
            if(sig.side==SIDE_BUY)
               CStrategyHelpers::LastSwingHighBefore(m1,nb,nb-1,lvl,li);
            else
               CStrategyHelpers::LastSwingLowBefore(m1,nb,nb-1,lvl,li);
            release=lvl;
           }
         if(release>0.0)
            m_campRisk.BlockScaling(ctx.campaignId,release,"post-scale-in restriction");
        }
      else
        {
         // A fresh campaign may scale once it is protected.
         m_campRisk.SetState(ctx.campaignId,CAMP_PROTECTED);
         ctx.campaignState=CAMP_PROTECTED;
        }

      if(sm!=NULL) sm.Transition(STRAT_ACTIVE_CAMPAIGN,"broker confirmed fill",
                                 "ticket="+IntegerToString((long)ticket));
      m_log.Journal(ctx.campaignId,ctx.symbol,sig.type,sig.side,
                    (startsCampaign?"OPEN":"SCALE_IN"),ticket,actualVolume,plan.entryPrice,
                    plan.stopPrice,actualRisk,
                    (startsCampaign?CAMP_INITIAL_ENTRY:CAMP_SCALING_ALLOWED),"filled");
     }

   SJournalEntry MakeOpenEntry(CSymbolContext *ctx, const SStrategySignal &sig, const SRiskPlan &plan,
                               const ulong ticket, const double volume, const double risk)
     {
      SJournalEntry e;
      e.campaignId=ctx.campaignId;
      e.signalId=m_ids.Peek();
      e.symbol=ctx.symbol;
      e.entryType=sig.type;
      e.side=sig.side;
      e.event="OPEN";
      e.ticket=ticket;
      e.volume=volume;
      e.price=plan.entryPrice;
      e.stop=plan.stopPrice;
      e.takeProfit=plan.takeProfitPrice;
      e.riskMoney=risk;
      e.profit=0;
      e.time=TimeCurrent();
      e.note=sig.note;
      return e;
     }

   //--- persistence hook for a failed risk registration -----------
   void EncodeRecoveryEntry(CSymbolContext *ctx, const SStrategySignal &sig,
                            const SRiskPlan &plan, const ulong ticket,
                            const double risk, const double volume)
     {
      if(ctx==NULL) return;
      m_recovery.SaveCampaign(ctx.campaignId,ctx.symbol,sig.type,sig.side,
                              CAMP_RECOVERY_REQUIRED,plan.riskMoney,risk,plan.stopPrice,
                              plan.entryPrice,"","risk registration failed ticket="+
                              IntegerToString((long)ticket));
      ctx.campaignState=CAMP_RECOVERY_REQUIRED;
     }

   //--- position management (never gated by sessions) --------------
   void ManagePositions()
     {
      int total=PositionsTotal();
      for(int i=total-1; i>=0; i--)
        {
         ulong ticket=PositionGetTicket(i);
         if(ticket==0) continue;
         if(!PositionSelectByTicket(ticket)) continue;
         long magic=(long)PositionGetInteger(POSITION_MAGIC);
         if(!CTradeExecutor::MagicOwned(magic,m_cfg.MagicBase)) continue;   // EXE-012

         string action="";
         m_positions.ManagePosition(ticket,action);
         if(action!="")
            m_log.Info("positions",IntegerToString((long)ticket)+" "+action);
        }
     }

   //--- campaign <-> broker reconciliation -------------------------
   void ReconcileCampaigns()
     {
      int n=m_campRisk.Count();
      for(int i=0; i<n; i++)
        {
         CCampaign c;
         if(!m_campRisk.GetAt(i,c)) continue;
         if(c.state==CAMP_CLOSED || c.state==CAMP_NONE) continue;

         // drop tickets that no longer exist in the broker
         ulong tickets[];
         int nt=ArraySize(c.tickets);
         if(nt==0) continue;
         for(int k=0; k<nt; k++)
           {
            if(!PositionSelectByTicket(c.tickets[k]))
              {
               //--- PHASE 1 FIX (D-01): feed the closed P&L into the SINGLE daily-loss
               //    gate and the metrics. Previously nothing was ever recorded, so the
               //    daily-loss limit could not trigger.
               double closedProfit=ClosedPositionProfit(c.tickets[k]);
               m_portRisk.AddRealisedPnl(closedProfit);
               m_metrics.OnTradeClosed(closedProfit,TimeCurrent());
               m_campRisk.OnPositionClosed(c.id,c.tickets[k]);
               m_log.Journal(c.id,c.symbol,c.entryType,c.side,"CLOSE",c.tickets[k],0,0,0,
                             closedProfit,CAMP_CLOSED,
                             "realised="+DoubleToString(closedProfit,2));
               // refresh local copy
               m_campRisk.GetAt(i,c);
              }
           }
         if(c.state==CAMP_CLOSED || c.PositionCount()==0)
            ReleaseCampaignBinding(c.id);
        }
     }

   //--- realised profit of a position that is no longer open (from deal history)
   double ClosedPositionProfit(const ulong positionTicket)
     {
      double profit=0.0;
      if(HistorySelect(0,TimeCurrent()+3600))
        {
         int deals=HistoryDealsTotal();
         for(int i=0; i<deals; i++)
           {
            ulong dticket=HistoryDealGetTicket(i);
            if(dticket==0) continue;
            if((ulong)HistoryDealGetInteger(dticket,DEAL_POSITION_ID)!=positionTicket) continue;
            long entry=HistoryDealGetInteger(dticket,DEAL_ENTRY);
            if(entry!=DEAL_ENTRY_OUT && entry!=DEAL_ENTRY_INOUT && entry!=DEAL_ENTRY_OUT_BY) continue;
            profit+=HistoryDealGetDouble(dticket,DEAL_PROFIT)
                   +HistoryDealGetDouble(dticket,DEAL_SWAP)
                   +HistoryDealGetDouble(dticket,DEAL_COMMISSION);
           }
        }
      return profit;
     }

   //--- symbol digit count (NEVER the chart's _Digits in a multi-symbol EA)
   int SymDigits(const string symbol) const
     {
      int d=(int)SymbolInfoInteger(symbol,SYMBOL_DIGITS);
      return (d>0 ? d : 5);
     }

   //--- release a finished campaign back to the symbol (PHASE 1 FIX D-1/D-5).
   //    Without this ctx.campaignId stayed set forever, so every later Type 1
   //    signal on that symbol was rejected as "campaign already active", and the
   //    strategy state machines never returned to IDLE for a new setup.
   void ReleaseCampaignBinding(const SMCId id)
     {
      if(id==SMC_ID_NONE) return;
      for(int i=0; i<m_symbolCount; i++)
        {
         CSymbolContext *ctx=GetPointer(m_ctx[i]);
         if(ctx.campaignId!=id) continue;
         if(ctx.campaignState==CAMP_RECOVERY_REQUIRED)
           {
            m_log.Warn("runtime",ctx.symbol+" campaign "+IntegerToString((long)id)+
                       " is RECOVERY_REQUIRED; binding kept (fail closed)");
            return;
           }
         ctx.campaignId=0;
         ctx.campaignState=CAMP_NONE;
         ctx.ResetSetup();
         for(int st=0; st<3; st++)
            ctx.strategies[st].Reset("campaign closed");
         m_log.Info("runtime",ctx.symbol+" campaign "+IntegerToString((long)id)+
                    " closed and released; new setups allowed");
         return;
        }
     }

   //--- find the context bound to an active campaign ----------------
   CSymbolContext* ContextForCampaign(const SMCId campaignId)
     {
      for(int i=0; i<m_symbolCount; i++)
         if(m_ctx[i].campaignId==campaignId) return GetPointer(m_ctx[i]);
      return NULL;
     }

   //--- chart rendering (PHASE 1D) ---------------------------------
   //  One MT5 chart has ONE price scale, so only the chart's own symbol is drawn.
   //  Rendering is throttled to once per second and pruned once per hour; the
   //  renderer itself caches styles so unchanged elements cost no chart writes.
   void UpdateChartObjects()
     {
      if(!m_ready) return;
      if(!m_objects.Enabled()) return;

      int idx=m_reg.IndexOf(_Symbol);
      if(idx<0) return;
      CSymbolContext *ctx=GetPointer(m_ctx[idx]);
      if(ctx==NULL) return;

      string sym=ctx.symbol;

      //--- external (H4) structure
      DrawStructure(ctx,sym,TF_EXTERNAL,true);
      //--- internal (M15) structure
      DrawStructure(ctx,sym,TF_SETUP,false);

      //--- liquidity levels + confirmed sweeps
      int ln=ctx.liquidity.Count();
      int drawn=0;
      for(int i=ln-1; i>=0 && drawn<24; i--)
        {
         SLiquidityLevel lv;
         ZeroMemory(lv);
         if(!ctx.liquidity.Get(i,lv)) continue;
         m_objects.DrawLiquidityLevel(lv.id,sym,TF_SETUP,lv.price,lv.kind,lv.state);
         if(lv.state==LIQ_STATE_SWEPT)
            m_objects.DrawConfirmedSweep(lv.id,sym,TF_SETUP,lv);
         drawn++;
        }

      //--- order blocks (M15 setup + M1 execution)
      int on=ctx.m15Blocks.Count();
      drawn=0;
      for(int i=on-1; i>=0 && drawn<20; i--)
        {
         SOrderBlock ob;
         ZeroMemory(ob);
         if(!ctx.m15Blocks.Get(i,ob)) continue;
         m_objects.DrawOrderBlockZone(ob,sym,TF_SETUP);
         drawn++;
        }
      on=ctx.m1Blocks.Count();
      drawn=0;
      for(int i=on-1; i>=0 && drawn<12; i--)
        {
         SOrderBlock ob;
         ZeroMemory(ob);
         if(!ctx.m1Blocks.Get(i,ob)) continue;
         m_objects.DrawOrderBlockZone(ob,sym,TF_EXEC);
         drawn++;
        }

      //--- points of interest
      int pn=ctx.pois.Count();
      drawn=0;
      for(int i=pn-1; i>=0 && drawn<8; i--)
        {
         SPOI poi;
         ZeroMemory(poi);
         if(!ctx.pois.Get(i,poi)) continue;
         if(!poi.active) continue;
         m_objects.DrawPoi(poi,sym);
         drawn++;
        }

      m_lastChartRedraw=TimeCurrent();

      //--- stale-object pruning, once per hour
      if(m_lastChartPrune==0 || (TimeCurrent()-m_lastChartPrune)>=3600)
        {
         m_objects.RemoveStale(TimeCurrent()-3600);
         m_lastChartPrune=TimeCurrent();
        }
     }

   //--- draw the most recent structure levels/breaks for one scope
   void DrawStructure(CSymbolContext *ctx, const string sym, const ENUM_TIMEFRAMES tf,
                      const bool externalScope)
     {
      CStructureEngine *eng=(externalScope ? ctx.external.Engine() : ctx.internal.Engine());
      if(eng==NULL) return;

      int lc=eng.LevelCount();
      int drawn=0;
      for(int i=lc-1; i>=0 && drawn<12; i--)
        {
         SStructureLevel lvl;
         ZeroMemory(lvl);
         if(!eng.GetLevel(i,lvl)) continue;
         if(lvl.broken) continue;
         m_objects.DrawStructureLevel(lvl,sym,tf);
         drawn++;
        }
      int bc=eng.BreakCount();
      drawn=0;
      for(int i=bc-1; i>=0 && drawn<12; i--)
        {
         SStructureBreak brk;
         ZeroMemory(brk);
         if(!eng.GetBreak(i,brk)) continue;
         if(!brk.viaClose) continue;            // only CLOSE-confirmed breaks
         m_objects.DrawStructureBreak(brk,sym,tf);
         drawn++;
        }
     }

   //--- dashboard ---------------------------------------------------
   void UpdateDashboard()
     {
      if(!m_dash.Enabled()) return;
      string lines[];
      ArrayResize(lines,6+m_symbolCount);
      lines[0]="SMC Multi-Symbol EA  v"+SMC_PROJECT_VERSION;
      lines[1]="Equity="+DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY),2)+
               "  Risk/campaign="+DoubleToString(m_cfg.RiskPercent,2)+"%";
      lines[2]=m_sessions.Describe(TimeGMT());
      lines[3]="Campaigns="+IntegerToString(m_campRisk.ActiveCampaignCount())+
               "  OpenRisk="+DoubleToString(m_campRisk.TotalOpenRisk(),2);
      lines[4]="Signals="+IntegerToString(m_signalsEvaluated)+
               "  Orders="+IntegerToString(m_ordersSent)+
               "  Approved="+IntegerToString(m_signals.ApprovedCount())+
               "  Rejected="+IntegerToString(m_signals.RejectedCount());
      lines[5]="Types: T1="+(m_type1.Enabled()?"ON":"off")+
               " T2="+(m_type2.Enabled()?"ON":"off")+
               " T3="+(m_type3.Enabled()?"ON":"off");
      for(int i=0; i<m_symbolCount; i++)
         lines[6+i]=m_ctx[i].Describe();
      m_dash.Update(lines);
     }

public:
   CExpertRuntime() { m_symbolCount=0; m_ready=false; m_tradingEnabled=false; m_lastTimerScan=0; m_signalsEvaluated=0; m_ordersSent=0; }

   bool Ready() const { return m_ready; }
   string LastError() const { return m_lastError; }
   CSMCConfig* Config() { return GetPointer(m_cfg); }

   //--- initialisation ---------------------------------------------
   bool Init()
     {
      m_ready=false;
      m_log.Init("SMC",m_cfg.LogLevel,m_cfg.EnableFileLogging);

      m_log.Info("=== "+SMC_PROJECT_NAME+" v"+SMC_PROJECT_VERSION+" starting ===");
      m_log.Info("spec: "+SMC_SPEC_VERSION);

      //--- configuration must validate before anything else
      bool cfgOk=m_cfg.Validate();
      if(m_cfg.ValidationErrors!="")
         m_log.Error("config",m_cfg.ValidationErrors);
      if(m_cfg.ValidationWarnings!="")
         m_log.Warn("config",m_cfg.ValidationWarnings);

      m_tradingEnabled=(cfgOk && m_cfg.EnableTrading);
      if(!m_tradingEnabled)
         m_log.Warn("config","LIVE EXECUTION DISABLED (missing or invalid mandatory configuration)");

      //--- ids + deduper
      m_ids.Load();
      m_dedup.Load();

      //--- logging / analytics
      m_journal.Init(GetPointer(m_cfg),GetPointer(m_log));
      m_signals.Init(GetPointer(m_cfg),GetPointer(m_log));
      m_metrics.Init();
      m_metrics.OnEquitySample(AccountInfoDouble(ACCOUNT_EQUITY),TimeCurrent());

      //--- symbols
      if(!m_reg.Init(m_cfg.SymbolsCsv,m_cfg.MaxSymbols,GetPointer(m_log)))
        {
         m_log.Error("runtime","no tradeable symbols registered");
         return false;
        }
      m_symbolCount=m_reg.Count();
      ArrayResize(m_ctx,m_symbolCount);
      for(int i=0; i<m_symbolCount; i++)
        {
         if(!m_ctx[i].Init(m_reg.SymbolAt(i),i,GetPointer(m_log)))
           {
            m_log.Error("runtime","context init failed for "+m_reg.SymbolAt(i));
            m_ctx[i].Blacklist("context init failed");
           }
        }

      //--- OB mitigation persistence seam (spec §1.4 / DoD #8)
      m_obHistory.Attach(GetPointer(m_recovery));
      for(int i=0; i<m_symbolCount; i++)
        {
         m_ctx[i].m15Blocks.SetSymbol(m_ctx[i].symbol);
         m_ctx[i].m1Blocks.SetSymbol(m_ctx[i].symbol);
         m_ctx[i].m15Blocks.SetMitigationHistory(GetPointer(m_obHistory));
         m_ctx[i].m1Blocks.SetMitigationHistory(GetPointer(m_obHistory));
        }

      //--- sessions
      if(!m_sessions.Init(GetPointer(m_cfg)))
        {
         m_log.Error("session","invalid session configuration: "+m_sessions.InvalidReason());
         m_log.Error("runtime","entries disabled until session configuration is fixed");
        }

      //--- risk
      m_campRisk.Init(m_cfg.RiskPercent,m_cfg.MaxConcurrentCampaigns,GetPointer(m_log),GetPointer(m_ids));
      m_portRisk.Init(GetPointer(m_cfg),GetPointer(m_log));
      if(!m_risk.Init(GetPointer(m_cfg),GetPointer(m_log),GetPointer(m_reg),
                      GetPointer(m_campRisk),GetPointer(m_portRisk),GetPointer(m_ids)))
        {
         m_log.Error("runtime","risk manager init failed");
         return false;
        }

      //--- execution
      m_validator.Init(GetPointer(m_cfg),GetPointer(m_log));
      m_executor.Init(GetPointer(m_log),m_cfg.MagicBase);
      // Closing/modifying slippage tolerance follows the configured deviation.
      m_executor.SetCloseSlippagePoints(m_cfg.MaxSlippagePoints);
      m_positions.Init(GetPointer(m_cfg),GetPointer(m_log),GetPointer(m_executor));
      m_txn.Init(GetPointer(m_log),GetPointer(m_executor),GetPointer(m_positions));
      if(!m_recovery.Init(GetPointer(m_cfg),GetPointer(m_log),GetPointer(m_ids)))
         m_log.Warn("recovery","recovery manager init reported failure");

      //--- strategies
      m_type1.Init(GetPointer(m_cfg),GetPointer(m_log),ENTRY_TYPE_1);
      m_type2.Init(GetPointer(m_cfg),GetPointer(m_log),ENTRY_TYPE_2);
      m_type3.Init(GetPointer(m_cfg),GetPointer(m_log),ENTRY_TYPE_3);
      m_type1.SetEnabled(m_cfg.Type1Enabled && m_tradingEnabled);
      m_type2.SetEnabled(m_cfg.Type2Enabled && m_tradingEnabled);
      m_type3.SetEnabled(m_cfg.Type3Enabled && m_tradingEnabled);

      //--- ui
      m_dash.Init(GetPointer(m_cfg),GetPointer(m_log));
      m_objects.Init(GetPointer(m_cfg),GetPointer(m_log));

      //--- recovery / reconciliation --------------------------------
      RecoverState();

      m_ready=true;
      m_log.Info("runtime","ready: symbols="+IntegerToString(m_symbolCount)+
                 " trading="+(m_tradingEnabled?"ENABLED":"disabled")+
                 " T1="+(m_type1.Enabled()?"on":"off")+
                 " T2="+(m_type2.Enabled()?"on":"off")+
                 " T3="+(m_type3.Enabled()?"on":"off"));
      return m_ready;
     }

   //--- restart recovery -------------------------------------------
   void RecoverState()
     {
      m_recovery.LoadCampaigns();
      m_recovery.LoadObMitigations();

      ENUM_REJECT_REASON rreason=REJ_NONE;
      string rdetail="";
      if(!m_recovery.ReconcileWithBroker(rreason,rdetail))
        {
         m_log.Warn("recovery","reconcile incomplete: "+SMCRejectText(rreason)+" "+rdetail);
        }
      else if(rdetail!="")
         m_log.Info("recovery",rdetail);

      //--- PHASE 1 FIX (F7): rebuild the persisted campaigns into the risk
      //    engine and BIND them to their symbol contexts. Without this a restart
      //    left ctx.campaignId==0, which allowed a SECOND Type 1 campaign beside
      //    a still-open position and disabled Type 2 scaling.
      int restored=0;
      for(int i=0; i<m_recovery.CampaignCount(); i++)
        {
         SRecoveryCampaign rc;
         ZeroMemory(rc);
         if(!m_recovery.GetCampaignAt(i,rc)) continue;
         if(rc.state==CAMP_CLOSED || rc.state==CAMP_NONE) continue;

         int si=m_reg.IndexOf(rc.symbol);
         if(si<0)
           {
            m_log.Error("recovery","persisted campaign "+IntegerToString((long)rc.campaignId)+
                        " references unregistered symbol '"+rc.symbol+"' -> ignored (RECOVERY_REQUIRED)");
            continue;
           }
         CSymbolContext *cctx=GetPointer(m_ctx[si]);
         bool hadBlocked=(StringFind(rc.note,"scalingBlocked=1")>=0);

         if(m_campRisk.RestoreCampaign(rc.campaignId,rc.symbol,rc.type,rc.side,rc.state,
                                       rc.budgetMoney,rc.stopPrice,rc.initialEntry,
                                       rc.updatedAt,hadBlocked,0.0))
           {
            restored++;
            m_ids.EnsureAtLeast(rc.campaignId);
            cctx.campaignId=rc.campaignId;
            cctx.campaignState=rc.state;
           }
         else
           {
            m_log.Warn("recovery","campaign "+IntegerToString((long)rc.campaignId)+
                       " already present; not restored twice");
           }
        }
      if(restored>0)
         m_log.Info("recovery","restored "+IntegerToString(restored)+" campaign(s) from persistence");

      // Bind recovered campaigns to symbols and verify the broker agrees.
      for(int i=0; i<m_symbolCount; i++)
        {
         CSymbolContext *ctx=GetPointer(m_ctx[i]);
         long magic=m_cfg.MagicForStrategy(ENTRY_TYPE_1);
         m_positions.Reconcile(ctx.symbol,magic);

         // Any position on this symbol belonging to us must be campaign-bound.
         int total=PositionsTotal();
         for(int k=0; k<total; k++)
           {
            ulong tk=PositionGetTicket(k);
            if(tk==0 || !PositionSelectByTicket(tk)) continue;
            if(PositionGetString(POSITION_SYMBOL)!=ctx.symbol) continue;
            long mg=(long)PositionGetInteger(POSITION_MAGIC);
            if(!CTradeExecutor::MagicOwned(mg,m_cfg.MagicBase)) continue;
            if(ctx.campaignId==0)
              {
               ctx.campaignState=CAMP_RECOVERY_REQUIRED;
               m_log.Error("recovery",ctx.symbol+" has an unbound position ticket="+
                           IntegerToString((long)tk)+" -> RECOVERY_REQUIRED");
              }
            else if(ctx.campaignState==CAMP_RECOVERY_REQUIRED)
              {
               m_log.Error("recovery",ctx.symbol+" campaign "+IntegerToString((long)ctx.campaignId)+
                           " is RECOVERY_REQUIRED; new entries stay blocked");
              }
           }
        }
     }

   //--- shutdown ----------------------------------------------------
   void Deinit(const int reason)
     {
      m_log.Info("runtime","shutting down (reason="+IntegerToString(reason)+")");
      SaveAll();
      m_dedup.Save();
      m_ids.Save();
      m_journal.Flush();
      m_signals.Flush();
      m_sessions.Init(NULL);
      m_dash.Destroy();
      m_objects.Destroy();
      m_log.Flush();
     }

   void SaveAll()
     {
      int n=m_campRisk.Count();
      for(int i=0; i<n; i++)
        {
         CCampaign c;
         if(!m_campRisk.GetAt(i,c)) continue;
         if(c.state==CAMP_CLOSED) continue;
         m_recovery.SaveCampaign(c.id,c.symbol,c.entryType,c.side,c.state,
                                 c.budgetMoney,c.RecalcRisk(),c.stopPrice,c.initialEntry,
                                 "","scalingBlocked="+(c.scalingBlocked?"1":"0")+
                                 " release="+DoubleToString(c.scalingReleasePrice,SymDigits(c.symbol)));
        }
     }

   //--- event handlers ---------------------------------------------
   void OnTick()
     {
      if(!m_ready) return;
      string sym=_Symbol;
      int idx=m_reg.IndexOf(sym);
      if(idx>=0) ProcessSymbol(idx,true);
      ManagePositions();
      UpdateDashboard();
      if(TimeCurrent()!=m_lastChartRedraw) UpdateChartObjects();
     }

   void OnTimer()
     {
      if(!m_ready) return;
      m_metrics.OnEquitySample(AccountInfoDouble(ACCOUNT_EQUITY),TimeCurrent());
      m_portRisk.RefreshDay(TimeCurrent());

      for(int i=0; i<m_symbolCount; i++)
         ProcessSymbol(i,false);

      ManagePositions();
      ReconcileCampaigns();
      UpdateDashboard();
      UpdateChartObjects();
      m_lastTimerScan=TimeCurrent();
     }

   void OnTradeTransaction(const MqlTradeTransaction &trans,
                           const MqlTradeRequest &request,
                           const MqlTradeResult &result)
     {
      if(!m_ready) return;
      m_txn.OnTransaction(trans,request,result);
     }

   //--- test/QA hooks ----------------------------------------------
   int SymbolCount() const { return m_symbolCount; }
   int CampaignCount() { return m_campRisk.Count(); }
   string DescribeSymbols()
     {
      string r="";
      for(int i=0; i<m_symbolCount; i++)
         r+=(r==""?"":" | ")+m_ctx[i].Describe();
      return r;
     }
  };

#endif // SMC_RUNTIME_MQH
//+------------------------------------------------------------------+
