//+------------------------------------------------------------------+
//|                                   ReplayEngineProduction.mqh     |
//|  PHASE 2 - HISTORICAL REPLAY ENGINE (production-path)            |
//|                                                                  |
//|  ANALYSIS ONLY. Never sends an order, never sizes a position,     |
//|  never claims profitability. No execution/risk module is          |
//|  imported.                                                        |
//|                                                                  |
//|  WHY A NEW ENGINE                                                 |
//|    The Phase 1C engine (ReplayEngine.mqh) drove a DUPLICATED       |
//|    replay-side port of Type 1/2/3. Phase 2B proved that port had   |
//|    drifted (dead Type-2/3 sequences, M15-only cadence). This       |
//|    engine removes the duplication: it evaluates the REAL           |
//|    CType1Conservative / CType2Scaling / CType3LiquidityHunt        |
//|    classes through the production CSymbolContext, with bars        |
//|    supplied by CReplayDataProvider (a CSV-backed closed-bar        |
//|    source attached through the MarketData seam), on the production |
//|    evaluation cadence (new M15 bar OR new M1 bar).                |
//|                                                                  |
//|  WHAT DIFFERS FROM LIVE (documented, INTENTIONAL)                 |
//|    * no broker/execution/risk/portfolio gates (analysis only)     |
//|    * no fills, no spread/slippage model beyond the CSV column     |
//|    * session gating is applied to ENTRIES only via the DST-aware   |
//|      CReplaySessionGate using the measured broker server clock     |
//|    * state transitions are captured through a state-machine        |
//|      observer attached to the production machines                  |
//|    * campaign lifecycle: an approved signal binds the campaign     |
//|      identity (as the live runtime would) but replay cannot close  |
//|      it, so at most one campaign per symbol is modelled            |
//|      (documented limitation; see PHASE2_METHODOLOGY)               |
//+------------------------------------------------------------------+
#ifndef SMC_REPLAY_ENGINE_PRODUCTION_MQH
#define SMC_REPLAY_ENGINE_PRODUCTION_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Constants.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/StateMachine.mqh>
#include <SMC/Market/MarketData.mqh>
#include <SMC/Market/SessionManager.mqh>
#include <SMC/Liquidity/DailyLiquidity.mqh>
#include <SMC/Structure/SwingDetector.mqh>
#include <SMC/Strategies/SymbolContext.mqh>
#include <SMC/Strategies/Type1Conservative.mqh>
#include <SMC/Strategies/Type2Scaling.mqh>
#include <SMC/Strategies/Type3LiquidityHunt.mqh>
#include <SMC/Expert/AnalysisPipeline.mqh>
#include <SMC/Replay/ReplayConfig.mqh>
#include <SMC/Replay/HistoricalData.mqh>
#include <SMC/Replay/ReplaySessionGate.mqh>
#include <SMC/Replay/ReplayMarketData.mqh>

//+------------------------------------------------------------------+
//| Transition capture: one line per production state transition.     |
//+------------------------------------------------------------------+
class CReplayTransitionLog
  {
public:
   string   lines[];
   int      count;
   datetime now;

   CReplayTransitionLog() { count=0; now=0; ArrayResize(lines,0); }
   void Reset() { count=0; ArrayResize(lines,0); }

   void Add(const string sym, const ENUM_ENTRY_TYPE type,
            const ENUM_STRATEGY_STATE from, const ENUM_STRATEGY_STATE to,
            const string precondition, const string output)
     {
      ArrayResize(lines,count+1,64);
      lines[count]=sym+"\t"+TimeToString(now,TIME_DATE|TIME_MINUTES|TIME_SECONDS)+"\t"+
                   SMCEntryTypeText(type)+"\t"+SMCStrategyStateText(from)+"\t"+
                   SMCStrategyStateText(to)+"\t"+precondition+"\t"+output;
      count++;
     }
  };

class CReplayTransitionObserver : public IStateTransitionObserver
  {
private:
   CReplayTransitionLog *m_logp;
public:
   CReplayTransitionObserver() { m_logp=NULL; }
   void Attach(CReplayTransitionLog *p) { m_logp=p; }
   virtual void OnStrategyTransition(const string symbol, const ENUM_ENTRY_TYPE type,
                                     const ENUM_STRATEGY_STATE from, const ENUM_STRATEGY_STATE to,
                                     const string precondition, const string output)
     {
      if(m_logp!=NULL) m_logp.Add(symbol,type,from,to,precondition,output);
     }
  };

//+------------------------------------------------------------------+
//| Per-symbol replay state.                                          |
//+------------------------------------------------------------------+
class CReplayProductionSymbol
  {
public:
   string                        symbol;
   int                           index;
   CSymbolContext                ctx;
   CCampaignStateMachine         campaign;
   CReplayTransitionLog          transLog;
   CReplayTransitionObserver     observer;

   //--- simulated window (setup-timeframe bar indices)
   int                           barWindow[];
   int                           barWindowCount;
   int                           nextBar;

   //--- M1 bars belonging to the simulated window
   int                           m1First;
   int                           m1Last;
   int                           nextM1;
   int                           m1ConsumedIdx;

   datetime                      lastBarTime;
   int                           duplicateBars;

   //--- last analysis snapshot bookkeeping
   int                           n15;
   int                           n1;
   int                           n4;
   int                           nDaily;
   datetime                      lastM15Close;

   //--- counters
   int                           evaluations;
   int                           approvals;
   int                           pureSkips;
   int                           rearms;

   //--- PHASE 4 research layer: theoretical campaign lifecycle (off by default)
   bool                          campActive;
   ENUM_ENTRY_TYPE               campType;
   ENUM_TRADE_SIDE               campSide;
   double                        campEntry;
   double                        campStop;
   double                        campTarget;
   datetime                      campOpenTime;
   datetime                      campEntryBarTime;
   datetime                      campLastCheckedBar;
   int                           campBarsTracked;
   int                           campScaleIns;

   CReplayProductionSymbol()
     {
      symbol=""; index=-1;
      barWindowCount=0; nextBar=0;
      m1First=-1; m1Last=-1; nextM1=0; m1ConsumedIdx=-1;
      lastBarTime=0; duplicateBars=0;
      n15=0; n1=0; n4=0; nDaily=0; lastM15Close=0;
      evaluations=0; approvals=0; pureSkips=0; rearms=0;
      campActive=false; campType=ENTRY_TYPE_NONE; campSide=SIDE_NONE;
      campEntry=0; campStop=0; campTarget=0; campOpenTime=0; campEntryBarTime=0;
      campLastCheckedBar=0; campBarsTracked=0; campScaleIns=0;
      ArrayResize(barWindow,0);
     }
  };

//+------------------------------------------------------------------+
//| CReplayProductionEngine                                          |
//+------------------------------------------------------------------+
class CReplayProductionEngine
  {
private:
   //--- configuration
   SReplayConfig                 m_cfg;
   CSMCConfig                    m_stratCfg;
   CSMCLogger                   *m_log;
   bool                          m_inited;
   string                        m_initError;
   bool                          m_volumeConfigValid;
   string                        m_volumeConfigStatus;

   //--- engines (PRODUCTION classes)
   CReplayDataProvider           m_provider;
   CReplaySessionGate            m_session;
   CType1Conservative            m_type1;
   CType2Scaling                 m_type2;
   CType3LiquidityHunt           m_type3;

   //--- symbols / timeline
   CReplayProductionSymbol       m_sym[SMC_REPLAY_MAX_SYMBOLS];
   int                           m_symbolCount;
   datetime                      m_timeline[];
   int                           m_timelineCount;
   int                           m_lastStepIndex;

   //--- results
   SSignalRecord                 m_signals[];
   int                           m_signalCount;
   SSignalRecord                 m_rejections[];
   int                           m_rejectionCount;
   string                        m_transitions[];
   int                           m_transitionCount;
   //--- PHASE 4 research artefacts (empty unless the research flags are on)
   string                        m_campaigns[];
   int                           m_campaignCount;
   string                        m_type2Diag[];
   int                           m_type2DiagCount;

   //--- bookkeeping
   int                           m_nextSignalId;
   SMCId                         m_nextCampaignId;
   datetime                      m_processedTimes[];
   string                        m_processedSymbols[];
   int                           m_processedCount;
   int                           m_duplicateStepRejections;
   string                        m_dedupeKeys[];
   int                           m_dedupeCount;
   datetime                      m_now;
   ulong                         m_t0;          // diagnostics only: wall clock for progress logging

   //--- diagnostic counters
   int                           m_evalCount;
   int                           m_subStepEvalCount;
   int                           m_m15EvalCount;
   int                           m_pureSkipCount;
   int                           m_sessionRejections;
   int                           m_duplicateRejections;
   int                           m_campaignRejections;

   //+---------------------------------------------------------------+
   //| helpers                                                       |
   //+---------------------------------------------------------------+
   static string CountTxt(const long v) { return IntegerToString(v); }

   static string Clean(const string src)
     {
      string t=src;
      StringReplace(t,"\t"," ");
      StringReplace(t,"\r"," ");
      StringReplace(t,"\n"," ");
      return t;
     }

   static string FnvText(const string s)
     {
      uint h=2166136261;
      int n=StringLen(s);
      for(int i=0; i<n; i++)
        {
         h ^= (uint)(StringGetCharacter(s,i) & 0xFF);
         h *= 16777619;
        }
      return StringFormat("%08X",(int)h);
     }

   void PushTransition(const string line)
     {
      ArrayResize(m_transitions,m_transitionCount+1,2048);
      m_transitions[m_transitionCount]=line;
      m_transitionCount++;
     }

   void CampaignTransition(CReplayProductionSymbol &st, const ENUM_CAMPAIGN_STATE to,
                           const string note)
     {
      ENUM_CAMPAIGN_STATE from=st.campaign.State();
      if(!st.campaign.Transition(to,note)) return;
      st.ctx.campaignState=st.campaign.State();
      PushTransition(st.symbol+"\t"+TimeToString(m_now,TIME_DATE|TIME_MINUTES|TIME_SECONDS)+
                     "\tCAMPAIGN\t"+SMCCampaignStateText(from)+"\t"+
                     SMCCampaignStateText(to)+"\t"+note+"\t");
     }

   string MakeDedupeKey(const string symbol, const ENUM_ENTRY_TYPE type,
                        const ENUM_TRADE_SIDE side, const SMCId structureId,
                        const SMCId obId, const datetime barTime) const
     {
      return symbol+"|"+SMCEntryTypeText(type)+"|"+SMCSideText(side)+"|"+
             CountTxt(structureId)+"|"+CountTxt(obId)+"|"+
             TimeToString(barTime,TIME_DATE|TIME_MINUTES);
     }

   bool DedupeContains(const string key) const
     {
      for(int i=0; i<m_dedupeCount; i++)
         if(m_dedupeKeys[i]==key) return true;
      return false;
     }

   void DedupeAdd(const string key)
     {
      ArrayResize(m_dedupeKeys,m_dedupeCount+1,256);
      m_dedupeKeys[m_dedupeCount]=key;
      m_dedupeCount++;
     }

   void FlushTransitions(CReplayProductionSymbol &st)
     {
      for(int i=0; i<st.transLog.count; i++) PushTransition(st.transLog.lines[i]);
      st.transLog.Reset();
     }

   //--- last closed M1 bar of one symbol (from the provider watermark)
   bool LastM1Bar(CReplayProductionSymbol &st, MqlRates &out)
     {
      int c=m_provider.VisibleCount(st.symbol,m_cfg.execTf);
      if(c<=0) return false;
      return m_provider.VisibleBar(st.symbol,m_cfg.execTf,c-1,out);
     }

   //+---------------------------------------------------------------+
   //| Mirror of CExpertRuntime::ProcessSymbol analysis stage.        |
   //| Runs on every NEW M15 bar (the higher-timeframe inputs can      |
   //| only change then; the production cache engines are incremental  |
   //| and therefore idempotent for an unchanged input length -        |
   //| proven by CStructureEngine::Update / CSymbolMultiTimeframe).    |
   //+---------------------------------------------------------------+
   bool AdvanceAnalysis(CReplayProductionSymbol &st)
     {
      st.ctx.data.UpdateAll();
      if(!st.ctx.data.HistoryReady())
        {
         st.ctx.analysis.historyReady=false;
         st.ctx.analysis.valid=false;
         return false;
        }

      MqlRates h4[], m15[], m1[], d1[];
      int n4 =st.ctx.data.ClosedBars(TF_EXTERNAL,h4);
      int n15=st.ctx.data.ClosedBars(TF_SETUP,m15);
      int n1 =st.ctx.data.ClosedBars(TF_EXEC,m1);
      int nd1=st.ctx.data.ClosedBars(TF_CONTEXT_D1,d1);
      if(n4<20 || n15<30 || n1<30)
        {
         st.ctx.analysis.historyReady=false;
         st.ctx.analysis.valid=false;
         return false;
        }

      st.ctx.external.Update(h4,n4);
      st.ctx.internal.Update(m15,n15);

      st.ctx.analysis.externalBias=st.ctx.external.Direction();
      st.ctx.analysis.internalBias=st.ctx.internal.Direction();
      st.ctx.analysis.m15ClosedBars=n15;
      st.ctx.analysis.m1ClosedBars=n1;
      st.ctx.analysis.valid=true;
      st.ctx.analysis.historyReady=true;
      st.ctx.analysis.barTime=m15[n15-1].time;
      st.ctx.analysis.lastClose=m15[n15-1].close;

      //--- day extremes
      double dh=0, dl=0; datetime dd=0;
      if(nd1>0 && CDailyLiquidity::PreviousDayExtremes(d1,nd1,dh,dl,dd))
        {
         st.ctx.analysis.dayHigh=dh;
         st.ctx.analysis.dayLow=dl;
        }

      //--- liquidity map + per-bar engine updates (single shared pipeline)
      double point=1.0;
      for(int i=0; i<m_cfg.setupTf; i++) { }   // no-op, keeps the compiler quiet about unused fields
      int digits=m_provider.SeriesDigits(st.symbol,m_cfg.setupTf);
      if(digits>0) { point=1.0; for(int i=0; i<digits && i<10; i++) point/=10.0; }
      if(point<=0.0) point=0.00001;
      CAnalysisPipeline::RefreshLiquidity(GetPointer(st.ctx),m_stratCfg,n15,m15,nd1,d1,point,m_now);
      st.ctx.liquidity.UpdateOnBar(m15,n15-1);
      st.ctx.m15Blocks.UpdateOnBar(m15,n15-1);

      st.n15=n15; st.n1=n1; st.n4=n4; st.nDaily=nd1;
      st.lastM15Close=m15[n15-1].time+(datetime)::PeriodSeconds(m_cfg.setupTf);
      return true;
     }

   //+---------------------------------------------------------------+
   //| Consume the newest closed M1 bar for OB mitigation.            |
   //| Mirrors Runtime::ProcessSymbol, where the pass runs AFTER the  |
   //| strategy evaluations so the retest bar itself is still seen as |
   //| a fresh OB by the strategy (Phase 1 defect P1-07).             |
   //+---------------------------------------------------------------+
   void ConsumeM1Mitigation(CReplayProductionSymbol &st)
     {
      int c=m_provider.VisibleCount(st.symbol,m_cfg.execTf);
      if(c<=0) return;
      if(c-1<=st.m1ConsumedIdx) return;
      MqlRates bar;
      if(!m_provider.VisibleBar(st.symbol,m_cfg.execTf,c-1,bar)) return;
      //--- UpdateOnBar only reads rates[idx]; a single-bar array is equivalent
      MqlRates one[];
      ArrayResize(one,1);
      one[0]=bar;
      st.ctx.m1Blocks.UpdateOnBar(one,0);
      st.m1ConsumedIdx=c-1;
     }

   //+---------------------------------------------------------------+
   //| DIAGNOSTIC (Phase 2E): re-arm a strategy machine that reached a |
   //| terminal REJECTED/EXPIRED state while no campaign is active.    |
   //|                                                                 |
   //| Production never re-arms such a machine (only a campaign close  |
   //| resets strategies), so a single expired setup disables that      |
   //| strategy on that symbol until restart. That is reported as a     |
   //| defect (PHASE2_SIGNAL_ANALYSIS). This switch is OFF by default;  |
   //| when ON it lets a 6-month run measure repeated setup             |
   //| opportunities instead of stopping after the first one. It does   |
   //| NOT relax any mechanical SMC rule.                               |
   //+---------------------------------------------------------------+
   void MaybeRearm(CReplayProductionSymbol &st)
     {
      //--- PHASE 3 FIX (defect D1): production and replay now share ONE re-arm
      //    rule (CStrategyHelpers::ReArmTerminalStrategies) because the live
      //    runtime calls the same helper. The replay record additionally logs a
      //    transition line so the re-arm is visible in the evidence.
      if(!m_cfg.rearmAfterTerminalState) return;
      //--- capture the pre-reset states so the evidence shows what was re-armed
      string rearmedTypes="";
      for(int i=0; i<3; i++)
        {
         ENUM_ENTRY_TYPE type=(ENUM_ENTRY_TYPE)(i+1);
         CStrategyStateMachine *sm=st.ctx.StrategyMachine(type);
         if(sm==NULL) continue;
         ENUM_STRATEGY_STATE state=sm.State();
         if(state!=STRAT_EXPIRED && state!=STRAT_REJECTED) continue;
         rearmedTypes=rearmedTypes+(rearmedTypes==""?"":", ")+SMCEntryTypeText(type);
        }
      int rearmed=CStrategyHelpers::ReArmTerminalStrategies(GetPointer(st.ctx),
                                                           "re-arm after terminal state (no campaign)");
      if(rearmed<=0) return;
      PushTransition(st.symbol+"\t"+TimeToString(m_now,TIME_DATE|TIME_MINUTES|TIME_SECONDS)+
                     "\tREARM\tTERMINAL_STATE\tIDLE\tre-arm after terminal state (no campaign)"+
                     "\t"+"machines="+IntegerToString(rearmed)+" ("+rearmedTypes+")");
      st.rearms+=rearmed;
     }
   //+---------------------------------------------------------------+
   //| Evaluate the PRODUCTION strategies at one evaluation instant.  |
   //| `m15Changed` is true on the instant a new M15 bar closes.      |
   //+---------------------------------------------------------------+
   void EvaluateAt(CReplayProductionSymbol &st, const bool m15Changed)
     {
      if(!st.ctx.analysis.valid)
        {
         //--- no analysis snapshot yet (warm-up): nothing can be evaluated
         return;
        }

      MaybeRearm(st);
      st.evaluations++;
      m_evalCount++;
      if(m15Changed) m_m15EvalCount++; else m_subStepEvalCount++;
      st.transLog.now=m_now;

      SStrategySignal sig;

      //--- Type 1 ---------------------------------------------------
      if(m_cfg.enableType1)
        {
         bool skip=false;
         if(!m_cfg.fullCadence && !m15Changed)
           {
            //--- INTENTIONAL REPLAY OPTIMISATION (proven no-op):
            //    in HTF_CONTEXT_READY the production sequence only scans the M15
            //    series and the liquidity map (both unchanged between M15 closes)
            //    and, on failure, takes the Wait() path which mutates nothing.
            //    Re-evaluating it on every M1 close therefore cannot change the
            //    observable outcome; the optimisation only avoids a 40-candidate
            //    M15 rescan per M1 bar. --fullCadence disables it and the
            //    equivalence is regression-tested (RP2-CADENCE).
            CStrategyStateMachine *sm=st.ctx.StrategyMachine(ENTRY_TYPE_1);
            if(sm!=NULL && sm.State()==STRAT_HTF_CONTEXT_READY)
              { skip=true; st.pureSkips++; m_pureSkipCount++; }
           }
         if(!skip)
           {
            SMCInitSignal(sig,ENTRY_TYPE_1);
            if(m_type1.Evaluate(GetPointer(st.ctx),m_now,sig)) HandleSignal(st,sig);
            else LogReject(st,sig);
           }
        }

      //--- Type 3 (production evaluates it whenever enabled; the class itself
      //    fails closed without a valid volume configuration) ------------
      if(m_cfg.enableType3 && m_type3.Enabled())
        {
         SMCInitSignal(sig,ENTRY_TYPE_3);
         if(m_type3.Evaluate(GetPointer(st.ctx),m_now,sig)) HandleSignal(st,sig);
         else LogReject(st,sig);
        }

      //--- Type 2 (scaling only; production requires an active campaign) ---
      if(m_cfg.enableType2 && m_type2.Enabled() && st.ctx.campaignId!=0)
        {
         SMCInitSignal(sig,ENTRY_TYPE_2);
         if(m_type2.Evaluate(GetPointer(st.ctx),m_now,sig)) HandleSignal(st,sig);
         else LogReject(st,sig);
        }

      //--- M1 OB mitigation AFTER the strategy evaluations
      ConsumeM1Mitigation(st);

      //--- PHASE 4 research lifecycle: resolve the open campaign on the newest
      //    closed M1 bar (conservative rules, never the entry bar).
      UpdateCampaign(st);
     }

   void LogReject(CReplayProductionSymbol &st, const SStrategySignal &sig)
     {
      if(sig.reject==REJ_NONE || sig.waiting) return;
      RecordRejection(st,sig);
     }

   void RecordRejection(CReplayProductionSymbol &st, const SStrategySignal &sig)
     {
      SSignalRecord r;
      ZeroMemory(r);
      r.signalId      =0;
      r.symbol        =st.symbol;
      r.timeframe     =m_cfg.setupTf;
      r.entryType     =sig.type;
      r.side          =sig.side;
      r.htfBias       =(st.ctx.analysis.valid ? st.ctx.analysis.externalBias : STRUCT_UNKNOWN);
      r.structureId   =sig.structureId;
      r.poiId         =sig.poiId;
      r.liquidityId   =sig.liquidityId;
      r.obId          =sig.obId;
      r.sweepConfirmed=sig.sweepConfirmed;
      r.bosConfirmed  =sig.bosConfirmed;
      r.chochConfirmed=sig.chochConfirmed;
      r.fvgValid      =sig.fvgValid;
      r.obFresh       =sig.obFresh;
      r.session       =(m_cfg.useSessionGate ? m_session.ActiveSessionAt(m_now) : SESSION_OFF);
      r.riskPercent   =m_stratCfg.RiskPercent;
      r.state         =sig.state;
      r.decision      =DECISION_REJECTED;
      r.rejectReason  =sig.reject;
      r.time          =m_now;
      r.note          =sig.note;
      r.serverTime    =m_now;
      ArrayResize(m_rejections,m_rejectionCount+1,512);
      m_rejections[m_rejectionCount]=r;
      m_rejectionCount++;
      DiagnoseType2(st,sig);
     }

   void RecordSignal(CReplayProductionSymbol &st, const SStrategySignal &sig)
     {
      SSignalRecord r;
      ZeroMemory(r);
      r.signalId      =(SMCId)m_nextSignalId;
      r.symbol        =st.symbol;
      r.timeframe     =m_cfg.setupTf;
      r.entryType     =sig.type;
      r.side          =sig.side;
      r.htfBias       =(st.ctx.analysis.valid ? st.ctx.analysis.externalBias : STRUCT_UNKNOWN);
      r.structureId   =sig.structureId;
      r.poiId         =sig.poiId;
      r.liquidityId   =sig.liquidityId;
      r.obId          =sig.obId;
      r.sweepConfirmed=sig.sweepConfirmed;
      r.bosConfirmed  =sig.bosConfirmed;
      r.chochConfirmed=sig.chochConfirmed;
      r.fvgValid      =sig.fvgValid;
      r.obFresh       =sig.obFresh;
      r.session       =(m_cfg.useSessionGate ? m_session.ActiveSessionAt(m_now) : SESSION_OFF);
      r.riskPercent   =m_stratCfg.RiskPercent;
      r.state         =sig.state;
      r.decision      =DECISION_APPROVED;
      r.rejectReason  =REJ_NONE;
      r.time          =m_now;
      r.note          =sig.note;
      r.serverTime    =m_now;
      r.utcOffsetMinutes=(m_cfg.useSessionGate ? m_session.ServerOffsetMinutesAt(m_now) : 0);

      //--- theoretical references
      r.entryPrice =sig.entryPrice;
      r.stopPrice  =sig.stopPrice;
      r.targetPrice=sig.targetPrice;

      //--- entry reference bar (the newest CLOSED M1 bar at this instant)
      MqlRates m1[];
      int n1=st.ctx.data.ClosedBars(TF_EXEC,m1);
      if(n1>0)
        {
         r.entryBarTime =m1[n1-1].time;
         r.entryBarClose=m1[n1-1].close;
        }

      //--- POI
      if(sig.poiId!=0)
        {
         SPOI poi;
         if(st.ctx.pois.GetById(sig.poiId,poi))
           {
            r.poiUpper=poi.upper;
            r.poiLower=poi.lower;
            r.poiTime =poi.createdTime;
           }
        }

      //--- entry OB
      if(sig.obId!=0)
        {
         SOrderBlock ob;
         if(st.ctx.m1Blocks.GetById(sig.obId,ob))
           {
            r.obTime=ob.time;
            r.obHigh=ob.high;
            r.obLow =ob.low;
            r.obState=ob.state;
            r.obTouchCount=ob.touchCount;
            r.obMitigatedTime=ob.mitigatedTime;
           }
        }

      //--- liquidity level
      if(sig.liquidityId!=0)
        {
         SLiquidityLevel lv;
         if(st.ctx.liquidity.GetById(sig.liquidityId,lv))
           {
            r.sweepLevel=lv.price;
            r.sweepKind =lv.kind;
            r.sweepTime =lv.sweptTime;
           }
        }

      //--- sweep evidence (last M1/M15 sweep result the engine saw)
      if(st.ctx.lastSweep.confirmed)
        {
         if(r.sweepTime==0) r.sweepTime=st.ctx.lastSweep.time;
         if(r.sweepLevel==0.0) r.sweepLevel=st.ctx.lastSweep.levelPrice;
        }

      //--- BOS/CHoCH evidence
      int si=(int)sig.type-1;
      if(si>=0 && si<3 && st.ctx.setups[si].breakIdx>=0 &&
         st.ctx.setups[si].breakIdx<n1)
         r.bosTime=m1[st.ctx.setups[si].breakIdx].time;
      for(int i=st.ctx.internal.BreakCount()-1; i>=0; i--)
        {
         SStructureBreak br;
         if(!st.ctx.internal.GetBreak(i,br)) continue;
         if(br.type!=BREAK_CHOCH) continue;
         r.chochTime=br.time;
         break;
        }

      //--- HTF bias provenance
      r.htfBiasTime=m_provider.LastVisibleTime(st.symbol,m_cfg.biasTf);

      ArrayResize(m_signals,m_signalCount+1,64);
      m_signals[m_signalCount]=r;
      m_signalCount++;
      st.approvals++;
     }

   //+---------------------------------------------------------------+
   //| Replay-side approval gate (mirrors the parts of                |
   //| CExpertRuntime::HandleSignal that do not need risk/broker      |
   //| state: session -> duplicate -> campaign identity -> approve.    |
   //+---------------------------------------------------------------+
   //+---------------------------------------------------------------+
   //| PHASE 4 RESEARCH LAYER - theoretical campaign lifecycle.        |
   //|                                                                 |
   //| ANALYSIS ONLY. Nothing here models a broker fill: the entry is   |
   //| the signal's own theoretical reference and the exit is resolved  |
   //| from the NEXT M1 bars with conservative rules:                   |
   //|   * both levels touched inside one bar      -> AMBIGUOUS          |
   //|   * a gap through the stop                  -> exit at the OPEN   |
   //|                                                (worse than stop)  |
   //|   * a gap through the target                -> exit at the TARGET |
   //|   * neither level inside the horizon        -> EXPIRED at close   |
   //| On resolution the campaign is walked through the real campaign    |
   //| state machine (INITIAL_ENTRY -> CLOSING -> CLOSED -> NONE) and    |
   //| the symbol is released so the next campaign can open. That is     |
   //| what makes a multi-campaign six-month sample possible; the flag   |
   //| is OFF by default so the Phase 2/3 evidence stays reproducible.   |
   //+---------------------------------------------------------------+
   void ReleaseCampaignBinding(CReplayProductionSymbol &st)
     {
      st.ctx.campaignId=0;
      st.ctx.campaignState=CAMP_NONE;
      st.ctx.ResetSetup();
      for(int t=0; t<3; t++)
        {
         CStrategyStateMachine *sm=st.ctx.StrategyMachine((ENUM_ENTRY_TYPE)(t+1));
         if(sm!=NULL) sm.Reset("campaign closed (research lifecycle)");
        }
     }

   void RecordCampaignRow(const CReplayProductionSymbol &st, const string outcome,
                          const double exitPrice, const datetime exitTime, const int barsHeld)
     {
      ArrayResize(m_campaigns,m_campaignCount+1,256);
      m_campaigns[m_campaignCount]=
         IntegerToString((long)st.ctx.campaignId)+"\t"+st.symbol+"\t"+
         SMCEntryTypeText(st.campType)+"\t"+SMCSideText(st.campSide)+"\t"+
         TimeToString(st.campOpenTime,TIME_DATE|TIME_MINUTES|TIME_SECONDS)+"\t"+
         DoubleToString(st.campEntry,8)+"\t"+DoubleToString(st.campStop,8)+"\t"+
         DoubleToString(st.campTarget,8)+"\t"+IntegerToString(st.campScaleIns)+"\t"+
         outcome+"\t"+
         (exitTime==0 ? string("") : TimeToString(exitTime,TIME_DATE|TIME_MINUTES|TIME_SECONDS))+"\t"+
         DoubleToString(exitPrice,8)+"\t"+IntegerToString(barsHeld);
      m_campaignCount++;
     }

   void ResolveCampaign(CReplayProductionSymbol &st, const string outcome,
                        const double exitPrice, const datetime exitTime)
     {
      RecordCampaignRow(st,outcome,exitPrice,exitTime,st.campBarsTracked);
      CampaignTransition(st,CAMP_CLOSING,"theoretical "+outcome+" at "+
                         TimeToString(exitTime,TIME_DATE|TIME_MINUTES));
      CampaignTransition(st,CAMP_CLOSED,"campaign closed (research lifecycle)");
      CampaignTransition(st,CAMP_NONE,"release symbol for the next campaign");
      st.campActive=false;
      st.campBarsTracked=0;
      st.campScaleIns=0;
      ReleaseCampaignBinding(st);
     }

   void UpdateCampaign(CReplayProductionSymbol &st)
     {
      if(!m_cfg.simulateCampaignLifecycle) return;
      if(!st.campActive) return;
      int c=m_provider.VisibleCount(st.symbol,m_cfg.execTf);
      if(c<=0) return;
      MqlRates bar;
      if(!m_provider.VisibleBar(st.symbol,m_cfg.execTf,c-1,bar)) return;
      if(bar.time<=st.campEntryBarTime) return;      // never the entry-reference bar
      if(bar.time<=st.campLastCheckedBar) return;    // each closed bar exactly once
      st.campLastCheckedBar=bar.time;
      st.campBarsTracked++;

      const bool   isBuy=(st.campSide==SIDE_BUY);
      const double stop=st.campStop;
      const double target=st.campTarget;
      const bool   hasTarget=(target>0.0);

      if(isBuy  && bar.open<stop) { ResolveCampaign(st,"STOP_GAP",bar.open,bar.time); return; }
      if(!isBuy && bar.open>stop) { ResolveCampaign(st,"STOP_GAP",bar.open,bar.time); return; }

      const bool hitStop  =isBuy ? (bar.low<=stop)  : (bar.high>=stop);
      const bool hitTarget=hasTarget ? (isBuy ? (bar.high>=target) : (bar.low<=target)) : false;

      if(hitStop && hitTarget) { ResolveCampaign(st,"AMBIGUOUS",0.0,bar.time); return; }
      if(hitStop)              { ResolveCampaign(st,"STOP",stop,bar.time);      return; }
      if(hitTarget)            { ResolveCampaign(st,"TARGET",target,bar.time);  return; }
      if(m_cfg.campaignHorizonBars>0 && st.campBarsTracked>=m_cfg.campaignHorizonBars)
         ResolveCampaign(st,"EXPIRED",bar.close,bar.time);
     }

   //--- Type 2 evidence row (research flag; written only when enabled).
   //    Captures the geometric context of a refusal so a reviewer can decide
   //    whether it is legitimate under the first-touch rule or an ordering
   //    defect. Nothing here changes a decision.
   void DiagnoseType2(CReplayProductionSymbol &st, const SStrategySignal &sig)
     {
      if(!m_cfg.type2Diagnostics) return;
      if(sig.type!=ENTRY_TYPE_2) return;
      MqlRates bar;
      ZeroMemory(bar);
      int c=m_provider.VisibleCount(st.symbol,m_cfg.execTf);
      bool haveBar=(c>0 && m_provider.VisibleBar(st.symbol,m_cfg.execTf,c-1,bar));

      const int SI=1;
      const ENUM_TRADE_SIDE side=st.ctx.setups[SI].side;

      SLiquidityLevel lv;
      ZeroMemory(lv);
      bool haveLv=(st.ctx.setups[SI].liquidityId!=0 &&
                   st.ctx.liquidity.GetById(st.ctx.setups[SI].liquidityId,lv));

      SOrderBlock ob;
      ZeroMemory(ob);
      bool haveOb=(st.ctx.setups[SI].obId!=0 && st.ctx.m1Blocks.GetById(st.ctx.setups[SI].obId,ob));

      ArrayResize(m_type2Diag,m_type2DiagCount+1,2048);
      m_type2Diag[m_type2DiagCount]=
         st.symbol+"\t"+TimeToString(m_now,TIME_DATE|TIME_MINUTES|TIME_SECONDS)+"\t"+
         SMCRejectText(sig.reject)+"\t"+Clean(sig.note)+"\t"+
         SMCSideText(side)+"\t"+
         (haveLv ? DoubleToString(lv.price,8) : "")+"\t"+
         (haveLv ? SMCLiquidityKindText(lv.kind) : "")+"\t"+
         (haveLv && lv.sweptTime!=0 ? TimeToString(lv.sweptTime,TIME_DATE|TIME_MINUTES) : "")+"\t"+
         IntegerToString(st.ctx.setups[SI].barsSince)+"\t"+
         (haveOb ? TimeToString(ob.time,TIME_DATE|TIME_MINUTES) : "")+"\t"+
         (haveOb ? DoubleToString(ob.high,8) : "")+"\t"+
         (haveOb ? DoubleToString(ob.low,8) : "")+"\t"+
         (haveOb ? SMCObStateText(ob.state) : "")+"\t"+
         (haveOb ? IntegerToString(ob.touchCount) : "")+"\t"+
         (haveOb && ob.mitigatedTime!=0 ? TimeToString(ob.mitigatedTime,TIME_DATE|TIME_MINUTES) : "")+"\t"+
         (haveBar ? TimeToString(bar.time,TIME_DATE|TIME_MINUTES) : "")+"\t"+
         (haveBar ? DoubleToString(bar.open,8) : "")+"\t"+
         (haveBar ? DoubleToString(bar.high,8) : "")+"\t"+
         (haveBar ? DoubleToString(bar.low,8) : "")+"\t"+
         (haveBar ? DoubleToString(bar.close,8) : "");
      m_type2DiagCount++;
     }

   //--- PHASE 3 (defect D6, replay parity): a signal refused by an execution-side
   //--- gate must not leave its strategy machine parked in RISK_VALIDATION.
   //--- The live runtime does the same through Runtime::GateReject; without this
   //--- the replay silently stopped scanning a symbol after its first gate
   //--- rejection (observed: every transition stopped on day two).
   void GateRejectStrategy(CReplayProductionSymbol &st, const SStrategySignal &sig)
     {
      CStrategyStateMachine *sm=st.ctx.StrategyMachine(sig.type);
      if(sm==NULL) return;
      if(sm.State()!=STRAT_RISK_VALIDATION) return;
      sm.Reject(sig.reject,sig.note);
     }
   void HandleSignal(CReplayProductionSymbol &st, SStrategySignal &sig)
     {
      //--- 1) session gate (entries only; replay has no management)
      if(m_cfg.useSessionGate)
        {
         if(!m_session.EntryAllowedAt(m_now))
           {
            sig.reject=REJ_OUTSIDE_SESSION;
            sig.note="SESSION_CLOSED: "+m_session.DescribeAt(m_now);
            m_sessionRejections++;
            RecordRejection(st,sig);
            GateRejectStrategy(st,sig);   // PHASE 3 (D6 parity)
            return;
           }
        }

      //--- 2) duplicate-signal gate
      datetime barTime=st.ctx.analysis.barTime;
      string key=MakeDedupeKey(st.symbol,sig.type,sig.side,sig.structureId,sig.obId,barTime);
      if(DedupeContains(key))
        {
         sig.reject=REJ_DUPLICATE_SIGNAL;
         sig.note="signal key already processed";
         m_duplicateRejections++;
         RecordRejection(st,sig);
         GateRejectStrategy(st,sig);        // PHASE 3 (D6 parity)
         return;
        }

      //--- 3) campaign identity
      bool startsCampaign=(st.ctx.campaignId==0);
      if(!startsCampaign && sig.type==ENTRY_TYPE_1)
        {
         sig.reject=REJ_DUPLICATE_SIGNAL;
         sig.note="campaign already active on symbol";
         m_campaignRejections++;
         RecordRejection(st,sig);
         GateRejectStrategy(st,sig);        // PHASE 3 (D6 parity)
         return;
        }

      //--- approved
      m_nextSignalId++;
      RecordSignal(st,sig);
      DedupeAdd(key);

      if(startsCampaign)
        {
         m_nextCampaignId++;
         st.ctx.campaignId=m_nextCampaignId;
         st.campaign.Init(st.ctx.campaignId,m_log);
         CampaignTransition(st,CAMP_INITIAL_ENTRY,
                            "analysis-only approval: replay sent no order");
         //--- PHASE 4 research lifecycle: start theoretical tracking
         if(m_cfg.simulateCampaignLifecycle)
           {
            MqlRates eb;
            int ne=m_provider.VisibleCount(st.symbol,m_cfg.execTf);
            bool haveEntry=(ne>0 && m_provider.VisibleBar(st.symbol,m_cfg.execTf,ne-1,eb));
            st.campActive=true;
            st.campType=sig.type;
            st.campSide=sig.side;
            st.campEntry=sig.entryPrice;
            st.campStop=sig.stopPrice;
            st.campTarget=sig.targetPrice;
            st.campOpenTime=m_now;
            st.campEntryBarTime=(haveEntry ? eb.time : m_now);
            st.campLastCheckedBar=(haveEntry ? eb.time : m_now);
            st.campBarsTracked=0;
            st.campScaleIns=0;
           }
        }
      else if(m_cfg.simulateCampaignLifecycle && sig.type==ENTRY_TYPE_2)
        {
         //--- a theoretical scale-in inside the open campaign: equal-weight the
         //--- entry and keep the WIDER structural stop (never a tighter one)
         st.campScaleIns++;
         const double n=(double)st.campScaleIns;
         st.campEntry=(st.campEntry*n+sig.entryPrice)/(n+1.0);
         if(sig.side==SIDE_BUY && sig.stopPrice>0.0 && sig.stopPrice<st.campStop)
            st.campStop=sig.stopPrice;
         if(sig.side==SIDE_SELL && sig.stopPrice>st.campStop)
            st.campStop=sig.stopPrice;
        }
     }

   //+---------------------------------------------------------------+
   //| Process one setup-timeframe bar (with its M1 sub-steps).        |
   //+---------------------------------------------------------------+
   void ProcessSetupBar(CReplayProductionSymbol &st, const datetime barTime)
     {
      if(st.lastBarTime!=0 && barTime<=st.lastBarTime)
        {
         st.duplicateBars++;
         return;
        }
      st.lastBarTime=barTime;

      datetime barClose=barTime+(datetime)::PeriodSeconds(m_cfg.setupTf);
      datetime m1Period=(datetime)::PeriodSeconds(m_cfg.execTf);

      //--- 1) M1 evaluation instants strictly inside the setup bucket.
      //      The last M1 bar of the bucket closes exactly at barClose and is
      //      evaluated together with the new M15 bar, exactly like the live
      //      runtime (one ProcessSymbol call sees both new bars).
      while(st.nextM1<=st.m1Last)
        {
         MqlRates r;
         if(!m_provider.SeriesBar(st.symbol,m_cfg.execTf,st.nextM1,r)) break;
         if(r.time<barTime) { st.nextM1++; continue; }
         datetime c=r.time+m1Period;
         if(c>=barClose) break;
         m_now=c;
         m_provider.SetNow(m_now);
         EvaluateAt(st,false);
         st.nextM1++;
        }

      //--- 2) the setup-bar close instant
      m_now=barClose;
      m_provider.SetNow(m_now);
      bool analysisOk=AdvanceAnalysis(st);
      if(analysisOk) EvaluateAt(st,true);

      FlushTransitions(st);

      //--- processed-bar journal
      int p=ArraySize(m_processedTimes);
      ArrayResize(m_processedTimes,p+1);
      ArrayResize(m_processedSymbols,p+1);
      m_processedTimes[p]=barTime;
      m_processedSymbols[p]=st.symbol;
      m_processedCount=p+1;
     }

   //+---------------------------------------------------------------+
   //| Load one symbol: provider series + window + context.           |
   //+---------------------------------------------------------------+
   bool LoadSymbolData(CReplayProductionSymbol &st, const int index, string &error)
     {
      error="";
      st.symbol=m_cfg.symbols[index];
      st.index=index;

      if(!m_provider.LoadSymbol(index,st.symbol,m_cfg,error))
        {
         error="SYMBOL '"+st.symbol+"': "+error;
         return false;
        }
      return true;
     }

   bool BuildWindow(CReplayProductionSymbol &st, string &error)
     {
      error="";
      int total=m_provider.SeriesCount(st.symbol,m_cfg.setupTf);
      if(total<=0)
        {
         error="REPLAY_DATA_INVALID: no setup series";
         return false;
        }

      ArrayResize(st.barWindow,0);
      st.barWindowCount=0;
      st.nextBar=0;

      int firstIndex=-1, lastIndex=-1;
      for(int i=0; i<total; i++)
        {
         MqlRates r;
         if(!m_provider.SeriesBar(st.symbol,m_cfg.setupTf,i,r)) break;
         if(m_cfg.from!=0 && r.time<m_cfg.from) continue;
         if(m_cfg.to!=0 && r.time>m_cfg.to) break;
         if(firstIndex<0) firstIndex=i;
         lastIndex=i;
         if(m_cfg.maxBars>0 && st.barWindowCount>=m_cfg.maxBars) break;
         ArrayResize(st.barWindow,st.barWindowCount+1);
         st.barWindow[st.barWindowCount]=i;
         st.barWindowCount++;
        }

      if(st.barWindowCount<=0)
        {
         error="REPLAY_DATA_INVALID: no setup bars inside the requested [from,to] window";
         return false;
        }

      //--- warm-up: closed setup/exec bars visible at the first simulated close
      MqlRates firstBar;
      if(!m_provider.SeriesBar(st.symbol,m_cfg.setupTf,st.barWindow[0],firstBar))
        {
         error="REPLAY_DATA_INVALID: cannot read the first window bar";
         return false;
        }
      int setupWarm=0;
      for(int i=0; i<st.barWindow[0]; i++)
        {
         MqlRates r;
         if(!m_provider.SeriesBar(st.symbol,m_cfg.setupTf,i,r)) break;
         if(r.time+(datetime)::PeriodSeconds(m_cfg.setupTf)<=firstBar.time) setupWarm++;
        }
      if(setupWarm<m_cfg.minSetupBars)
        {
         error="REPLAY_HISTORY_SHORT: '"+st.symbol+"' "+
               SMCReplayTimeframeText(m_cfg.setupTf)+" has "+IntegerToString(setupWarm)+
               " closed bars before the first simulated bar, need "+
               IntegerToString(m_cfg.minSetupBars);
         return false;
        }

      //--- M1 bars belonging to the simulated window
      int m1Total=m_provider.SeriesCount(st.symbol,m_cfg.execTf);
      if(m1Total<=0)
        {
         error="REPLAY_DATA_INVALID: no execution series";
         return false;
        }
      datetime windowEnd=firstBar.time;
      MqlRates lastBar;
      if(!m_provider.SeriesBar(st.symbol,m_cfg.setupTf,st.barWindow[st.barWindowCount-1],lastBar))
        {
         error="REPLAY_DATA_INVALID: cannot read the last window bar";
         return false;
        }
      windowEnd=lastBar.time+(datetime)::PeriodSeconds(m_cfg.setupTf);

      int warmExec=0;
      st.m1First=-1;
      st.m1Last=-1;
      st.nextM1=0;
      for(int i=0; i<m1Total; i++)
        {
         MqlRates r;
         if(!m_provider.SeriesBar(st.symbol,m_cfg.execTf,i,r)) break;
         datetime close=r.time+(datetime)::PeriodSeconds(m_cfg.execTf);
         if(close<=firstBar.time) { warmExec++; continue; }
         if(r.time<firstBar.time) continue;
         if(r.time>=windowEnd) break;
         if(st.m1First<0) { st.m1First=i; st.nextM1=i; }
         st.m1Last=i;
        }
      if(warmExec<m_cfg.minExecBars)
        {
         error="REPLAY_HISTORY_SHORT: '"+st.symbol+"' "+
               SMCReplayTimeframeText(m_cfg.execTf)+" has "+IntegerToString(warmExec)+
               " closed bars before the first simulated bar, need "+
               IntegerToString(m_cfg.minExecBars);
         return false;
        }
      if(st.m1First<0)
        {
         error="REPLAY_DATA_INVALID: no execution bars inside the simulated window";
         return false;
        }
      return true;
     }

   void BuildTimeline()
     {
      long times[];
      int n=0;
      for(int s=0; s<m_symbolCount; s++)
        {
         CReplayProductionSymbol *st=GetPointer(m_sym[s]);
         for(int b=0; b<st.barWindowCount; b++)
           {
            MqlRates r;
            if(!m_provider.SeriesBar(st.symbol,m_cfg.setupTf,st.barWindow[b],r)) continue;
            ArrayResize(times,n+1);
            times[n]=(long)r.time;
            n++;
           }
        }
      ArraySort(times);
      ArrayResize(m_timeline,0);
      m_timelineCount=0;
      long prev=-1;
      for(int i=0; i<n; i++)
        {
         if(times[i]==prev) continue;
         ArrayResize(m_timeline,m_timelineCount+1);
         m_timeline[m_timelineCount]=(datetime)times[i];
         m_timelineCount++;
         prev=times[i];
        }
     }

public:
   CReplayProductionEngine()
     {
      m_log=NULL;
      m_inited=false;
      m_initError="";
      m_volumeConfigValid=false;
      m_volumeConfigStatus="";
      m_symbolCount=0;
      m_timelineCount=0;
      m_lastStepIndex=0;
      m_signalCount=0;
      m_rejectionCount=0;
      m_transitionCount=0;
      m_campaignCount=0;
      m_type2DiagCount=0;
      ArrayResize(m_campaigns,0);
      ArrayResize(m_type2Diag,0);
      m_nextSignalId=0;
      m_nextCampaignId=0;
      m_processedCount=0;
      m_duplicateStepRejections=0;
      m_dedupeCount=0;
      m_now=0;
      m_t0=0;
      m_evalCount=0;
      m_subStepEvalCount=0;
      m_m15EvalCount=0;
      m_pureSkipCount=0;
      m_sessionRejections=0;
      m_duplicateRejections=0;
      m_campaignRejections=0;
      SMCReplayConfigDefaults(m_cfg);
     }

   //--- accessors ---------------------------------------------------
   SReplayConfig Config() const { return m_cfg; }
   bool Inited() const { return m_inited; }
   string InitError() const { return m_initError; }
   bool VolumeConfigValid() const { return m_volumeConfigValid; }
   string VolumeConfigStatus() const { return m_volumeConfigStatus; }
   int SymbolCount() const { return m_symbolCount; }
   string SymbolName(const int i) const { return (i>=0 && i<m_symbolCount) ? m_sym[i].symbol : ""; }
   int TimelineCount() const { return m_timelineCount; }
   datetime TimelineTime(const int i) const { return (i>=0 && i<m_timelineCount) ? m_timeline[i] : 0; }
   int ProcessedCount() const { return m_processedCount; }
   datetime ProcessedTime(const int i) const { return (i>=0 && i<m_processedCount) ? m_processedTimes[i] : 0; }
   string ProcessedSymbol(const int i) const { return (i>=0 && i<m_processedCount) ? m_processedSymbols[i] : ""; }
   int DuplicateStepRejections() const { return m_duplicateStepRejections; }
   int DuplicateBarRejections() const
     {
      int n=0;
      for(int s=0; s<m_symbolCount; s++) n+=m_sym[s].duplicateBars;
      return n;
     }
   int WindowBarCount(const int s) const { return (s>=0 && s<m_symbolCount) ? m_sym[s].barWindowCount : 0; }
   int FutureAccessAttempts() { return m_provider.FutureAccessAttempts(); }
   int EvalCount() const { return m_evalCount; }
   int SubStepEvalCount() const { return m_subStepEvalCount; }
   int M15EvalCount() const { return m_m15EvalCount; }
   int PureSkipCount() const { return m_pureSkipCount; }
   int SessionRejectionCount() const { return m_sessionRejections; }
   ENUM_MARKET_STRUCTURE ExternalBias(const int s) const
     { return (s>=0 && s<m_symbolCount) ? m_sym[s].ctx.analysis.externalBias : STRUCT_UNKNOWN; }
   ENUM_STRATEGY_STATE StrategyState(const int s, const ENUM_ENTRY_TYPE type)
     {
      if(s<0 || s>=m_symbolCount) return STRAT_IDLE;
      CStrategyStateMachine *sm=m_sym[s].ctx.StrategyMachine(type);
      return (sm==NULL ? STRAT_IDLE : sm.State());
     }
   ENUM_CAMPAIGN_STATE CampaignState(const int s) const
     { return (s>=0 && s<m_symbolCount) ? m_sym[s].ctx.campaignState : CAMP_NONE; }
   SMCId CampaignId(const int s) const
     { return (s>=0 && s<m_symbolCount) ? m_sym[s].ctx.campaignId : 0; }
   int SymbolEvaluations(const int s) const { return (s>=0 && s<m_symbolCount) ? m_sym[s].evaluations : 0; }
   int SymbolApprovals(const int s) const { return (s>=0 && s<m_symbolCount) ? m_sym[s].approvals : 0; }

   int SignalCount() const { return m_signalCount; }
   bool GetSignal(const int i, SSignalRecord &out) const
     {
      if(i<0 || i>=m_signalCount) return false;
      out=m_signals[i];
      return true;
     }
   int TransitionCount() const { return m_transitionCount; }
   bool GetTransition(const int i, string &line) const
     {
      if(i<0 || i>=m_transitionCount) return false;
      line=m_transitions[i];
      return true;
     }
   int CampaignCount() const { return m_campaignCount; }
   bool GetCampaignRow(const int i, string &line) const
     {
      if(i<0 || i>=m_campaignCount) return false;
      line=m_campaigns[i];
      return true;
     }
   int Type2DiagCount() const { return m_type2DiagCount; }
   bool GetType2DiagRow(const int i, string &line) const
     {
      if(i<0 || i>=m_type2DiagCount) return false;
      line=m_type2Diag[i];
      return true;
     }

   int RejectionCount() const { return m_rejectionCount; }
   bool GetRejection(const int i, SSignalRecord &out) const
     {
      if(i<0 || i>=m_rejectionCount) return false;
      out=m_rejections[i];
      return true;
     }

   //--- data provenance for reports
   string SeriesSource(const int s, const ENUM_TIMEFRAMES tf)
     { return (s>=0 && s<m_symbolCount) ? m_provider.SeriesSourceText(m_sym[s].symbol,tf) : ""; }
   bool HasRealSeries(const int s, const ENUM_TIMEFRAMES tf)
     { return (s>=0 && s<m_symbolCount) ? m_provider.HasRealSeries(m_sym[s].symbol,tf) : false; }
   int SeriesCount(const int s, const ENUM_TIMEFRAMES tf)
     { return (s>=0 && s<m_symbolCount) ? m_provider.SeriesCount(m_sym[s].symbol,tf) : 0; }
   datetime SeriesFirst(const int s, const ENUM_TIMEFRAMES tf)
     { return (s>=0 && s<m_symbolCount) ? m_provider.SeriesFirst(m_sym[s].symbol,tf) : 0; }
   datetime SeriesLast(const int s, const ENUM_TIMEFRAMES tf)
     { return (s>=0 && s<m_symbolCount) ? m_provider.SeriesLast(m_sym[s].symbol,tf) : 0; }
   string SessionDescription(const datetime t)
     { return (m_cfg.useSessionGate ? m_session.DescribeAt(t) : "session gate OFF"); }

   //+---------------------------------------------------------------+
   //| Init: validate, load, build the timeline. Fail closed.         |
   //+---------------------------------------------------------------+
   bool Init(const SReplayConfig &cfg, CSMCLogger *log)
     {
      m_inited=false;
      m_initError="";
      m_log=log;
      m_cfg=cfg;
      m_symbolCount=0;
      m_timelineCount=0;
      m_signalCount=0;
      m_rejectionCount=0;
      m_transitionCount=0;
      m_campaignCount=0;
      m_type2DiagCount=0;
      m_processedCount=0;
      m_duplicateStepRejections=0;
      m_dedupeCount=0;
      m_nextSignalId=0;
      m_nextCampaignId=0;
      m_lastStepIndex=0;
      m_now=0;
      m_t0=0;
      m_evalCount=0;
      m_subStepEvalCount=0;
      m_m15EvalCount=0;
      m_pureSkipCount=0;
      m_sessionRejections=0;
      m_duplicateRejections=0;
      m_campaignRejections=0;
      m_provider.Reset();
      ArrayResize(m_dedupeKeys,0);

      string reason="";
      if(!SMCReplayConfigValidate(m_cfg,reason))
        {
         m_initError=reason;
         return false;
        }

      //--- strategy engineering configuration (analysis only)
      m_stratCfg=CSMCConfig();
      m_stratCfg.EnableType1=m_cfg.enableType1;
      m_stratCfg.EnableType2=m_cfg.enableType2;
      m_stratCfg.EnableType3=m_cfg.enableType3;
      m_stratCfg.RiskPercent=m_cfg.riskPercent;
      m_stratCfg.TickVolumeLookback=m_cfg.tickVolumeLookback;
      m_stratCfg.RelativeVolumeThreshold=m_cfg.relativeVolumeThreshold;
      m_stratCfg.MinimumVolumeSamples=m_cfg.minimumVolumeSamples;
      m_stratCfg.VolumeAverageMethod=m_cfg.volumeAverageMethod;
      m_stratCfg.ObExpiryBars=m_cfg.obExpiryBars;
      m_stratCfg.FvgMaxAgeBars=m_cfg.fvgMaxAgeBars;
      m_stratCfg.SetupMaxAgeBars=m_cfg.setupMaxAgeBars;
      m_stratCfg.MaxBarsForRetest=m_cfg.maxBarsForRetest;
      m_stratCfg.InducementEqualityTolerancePoints=m_cfg.inducementEqualityTolerancePoints;
      m_stratCfg.AllowExperimentalEqualityLiquidity=m_cfg.allowExperimentalEqualityLiquidity;
      m_stratCfg.Type1Enabled=m_cfg.enableType1;
      m_stratCfg.Type2Enabled=m_cfg.enableType2;
      m_volumeConfigValid=m_stratCfg.ValidateVolumeConfig();
      m_stratCfg.Type3Enabled=(m_cfg.enableType3 && m_volumeConfigValid);
      m_volumeConfigStatus=(m_volumeConfigValid ? "VALID" : m_stratCfg.VolumeInvalidReason());

      //--- session gate
      if(m_cfg.useSessionGate)
        {
         SReplaySessionConfig sc;
         SMCReplaySessionConfigDefaults(sc);
         sc.useSessions             = true;
         sc.brokerGmtOffsetMinutes   = m_cfg.brokerGmtOffsetMinutes;
         sc.brokerDstPolicy          = m_cfg.brokerDstPolicy;
         sc.londonStartHour          = m_cfg.londonStartHour;
         sc.londonStartMinute        = m_cfg.londonStartMinute;
         sc.londonEndHour            = m_cfg.londonEndHour;
         sc.londonEndMinute          = m_cfg.londonEndMinute;
         sc.nyStartHour              = m_cfg.nyStartHour;
         sc.nyStartMinute            = m_cfg.nyStartMinute;
         sc.nyEndHour                = m_cfg.nyEndHour;
         sc.nyEndMinute              = m_cfg.nyEndMinute;
         if(!m_session.Init(sc))
           {
            m_initError="REPLAY_CONFIG_INVALID: session gate: "+m_session.InvalidReason();
            return false;
           }
        }

      //--- production strategy instances
      m_type1.Init(GetPointer(m_stratCfg),m_log,ENTRY_TYPE_1);
      m_type2.Init(GetPointer(m_stratCfg),m_log,ENTRY_TYPE_2);
      m_type3.Init(GetPointer(m_stratCfg),m_log,ENTRY_TYPE_3);
      m_type1.SetEnabled(m_cfg.enableType1);
      m_type2.SetEnabled(m_cfg.enableType2);
      m_type3.SetEnabled(m_cfg.enableType3 && m_volumeConfigValid);

      //--- load + window
      for(int i=0; i<m_cfg.symbolCount; i++)
        {
         string err="";
         if(!LoadSymbolData(m_sym[i],i,err))
           {
            m_initError=err;
            return false;
           }
         if(!BuildWindow(m_sym[i],err))
           {
            m_initError="SYMBOL '"+m_cfg.symbols[i]+"': "+err;
            return false;
           }
         m_symbolCount++;
        }

      //--- per-symbol contexts, production state machines + transition observer
      for(int i=0; i<m_symbolCount; i++)
        {
         if(!m_sym[i].ctx.Init(m_sym[i].symbol,i,m_log))
           {
            m_initError="SYMBOL '"+m_sym[i].symbol+"': failed to initialise the symbol context";
            return false;
           }
         m_sym[i].ctx.data.AttachProvider(GetPointer(m_provider));
         m_sym[i].campaign.Init(0,m_log);
         m_sym[i].ctx.campaignId=0;
         m_sym[i].ctx.campaignState=CAMP_NONE;
         m_sym[i].ctx.ClearAnalysis();
         m_sym[i].observer.Attach(GetPointer(m_sym[i].transLog));
         for(int t=0; t<3; t++)
           {
            CStrategyStateMachine *sm=m_sym[i].ctx.StrategyMachine((ENUM_ENTRY_TYPE)(t+1));
            if(sm!=NULL) sm.SetObserver(GetPointer(m_sym[i].observer));
           }
        }

      BuildTimeline();
      if(m_timelineCount<=0)
        {
         m_initError="REPLAY_DATA_INVALID: the merged symbol timeline is empty";
         return false;
        }

      m_t0=GetMicrosecondCount();
      m_inited=true;
      return true;
     }

   //+---------------------------------------------------------------+
   //| Advance exactly one merged ROW of the setup timeframe.         |
   //+---------------------------------------------------------------+
   int Step(int &nextBarIndex)
     {
      if(!m_inited) return 0;
      if(nextBarIndex<0) nextBarIndex=0;
      if(nextBarIndex<m_lastStepIndex)
        {
         m_duplicateStepRejections++;
         return 0;
        }
      if(nextBarIndex>=m_timelineCount)
        {
         nextBarIndex=m_timelineCount;
         return 0;
        }

      datetime barTime=m_timeline[nextBarIndex];
      int before=m_signalCount;

      for(int s=0; s<m_symbolCount; s++)
        {
         CReplayProductionSymbol *st=GetPointer(m_sym[s]);
         if(st.nextBar>=st.barWindowCount) continue;
         MqlRates r;
         if(!m_provider.SeriesBar(st.symbol,m_cfg.setupTf,st.barWindow[st.nextBar],r)) continue;
         if(r.time!=barTime) continue;
         st.nextBar++;
         ProcessSetupBar(*st,barTime);
        }

      nextBarIndex++;
      m_lastStepIndex=nextBarIndex;
      if(m_cfg.verboseProgress && (nextBarIndex%500==0))
         Print("REPLAY_PROGRESS step=",IntegerToString(nextBarIndex),"/",IntegerToString(m_timelineCount),
               " signals=",IntegerToString(m_signalCount)," rejections=",IntegerToString(m_rejectionCount),
               " transitions=",IntegerToString(m_transitionCount),
               " elapsed_ms=",IntegerToString((long)((GetMicrosecondCount()-m_t0)/1000)));
      return m_signalCount-before;
     }

   int RunToEnd()
     {
      if(!m_inited) return 0;
      int idx=m_lastStepIndex;
      while(idx<m_timelineCount)
        {
         Step(idx);
         if(idx>=m_timelineCount) break;
        }
      return m_signalCount;
     }

   //+---------------------------------------------------------------+
   //| Deterministic summary block.                                   |
   //+---------------------------------------------------------------+
   string Summary()
     {
      string s="";
      s += "# SMC REPLAY SUMMARY (production-path engine; analysis only)\n";
      s += "engine=CReplayProductionEngine phase=2 version="+string(SMC_PROJECT_VERSION)+"\n";
      s += "production_strategies=CType1Conservative+CType2Scaling+CType3LiquidityHunt (NOT a port)\n";
      s += "config="+SMCReplayConfigDescribe(m_cfg)+"\n";
      s += "symbols="+IntegerToString(m_symbolCount)+"\n";
      s += "timelineBars="+IntegerToString(m_timelineCount)+"\n";
      s += "processedBars="+IntegerToString(m_processedCount)+"\n";
      s += "evaluations="+IntegerToString(m_evalCount)+
           " (m15="+IntegerToString(m_m15EvalCount)+
           ", m1="+IntegerToString(m_subStepEvalCount)+
           ", pureSkipped="+IntegerToString(m_pureSkipCount)+")\n";
      s += "signalsApproved="+IntegerToString(m_signalCount)+"\n";
      s += "rejectionsRecorded="+IntegerToString(m_rejectionCount)+"\n";
      s += "sessionRejections="+IntegerToString(m_sessionRejections)+"\n";
      s += "stateTransitions="+IntegerToString(m_transitionCount)+"\n";
      s += "futureBarReadAttempts="+IntegerToString(m_provider.FutureAccessAttempts())+"\n";
      s += "duplicateStepRejections="+IntegerToString(m_duplicateStepRejections)+"\n";
      s += "duplicateBarRejections="+IntegerToString(DuplicateBarRejections())+"\n";
      s += "volumeConfig="+m_volumeConfigStatus+"\n";
      s += "sessionGate="+(m_cfg.useSessionGate ? "ON" : "OFF")+"\n";
      if(m_cfg.useSessionGate)
         s += "sessionGateDetail=brokerOffsetMinutes="+IntegerToString(m_cfg.brokerGmtOffsetMinutes)+
              " dstPolicy="+IntegerToString((int)m_cfg.brokerDstPolicy)+
              " london="+IntegerToString(m_cfg.londonStartHour)+":00-"+IntegerToString(m_cfg.londonEndHour)+":30"+
              " newyork="+IntegerToString(m_cfg.nyStartHour)+":30-"+IntegerToString(m_cfg.nyEndHour)+":00\n";
      s += "cadence=live-equivalent: one evaluation per closed M1 bar, full analysis refresh on each closed M15 bar\n";
      for(int i=0; i<m_symbolCount; i++)
        {
         s += "data "+m_sym[i].symbol+
              " M15="+IntegerToString(m_provider.SeriesCount(m_sym[i].symbol,PERIOD_M15))+" bars "+
              TimeToString(m_provider.SeriesFirst(m_sym[i].symbol,PERIOD_M15),TIME_DATE|TIME_MINUTES)+" .. "+
              TimeToString(m_provider.SeriesLast(m_sym[i].symbol,PERIOD_M15),TIME_DATE|TIME_MINUTES)+
              " source="+m_provider.SeriesSourceText(m_sym[i].symbol,PERIOD_M15)+"\n";
         s += "data "+m_sym[i].symbol+
              " M1="+IntegerToString(m_provider.SeriesCount(m_sym[i].symbol,PERIOD_M1))+" bars "+
              TimeToString(m_provider.SeriesFirst(m_sym[i].symbol,PERIOD_M1),TIME_DATE|TIME_MINUTES)+" .. "+
              TimeToString(m_provider.SeriesLast(m_sym[i].symbol,PERIOD_M1),TIME_DATE|TIME_MINUTES)+
              " source="+m_provider.SeriesSourceText(m_sym[i].symbol,PERIOD_M1)+"\n";
         s += "data "+m_sym[i].symbol+" H4 source="+m_provider.SeriesSourceText(m_sym[i].symbol,PERIOD_H4)+"\n";
         s += "data "+m_sym[i].symbol+" D1 source="+m_provider.SeriesSourceText(m_sym[i].symbol,PERIOD_D1)+"\n";
         s += "data "+m_sym[i].symbol+" H1 source="+m_provider.SeriesSourceText(m_sym[i].symbol,PERIOD_H1)+"\n";
         s += "data "+m_sym[i].symbol+" M5 source="+m_provider.SeriesSourceText(m_sym[i].symbol,PERIOD_M5)+"\n";
         s += "data "+m_sym[i].symbol+" W1 source="+m_provider.SeriesSourceText(m_sym[i].symbol,PERIOD_W1)+"\n";
         s += "window "+m_sym[i].symbol+"="+IntegerToString(m_sym[i].barWindowCount)+" setup bars, "+
              IntegerToString(m_sym[i].m1Last-m_sym[i].m1First+1)+" M1 bars\n";
         s += "symbol_evaluations "+m_sym[i].symbol+"="+IntegerToString(m_sym[i].evaluations)+"\n";
        }
      s += "note=replay evaluates the signal lifecycle only: no fills, no spread/slippage model "
           "beyond the CSV spread column, no position management, no profitability claim\n";
      return s;
     }

   //+---------------------------------------------------------------+
   //| Per-symbol context counters (analysis evidence, TSV).           |
   //+---------------------------------------------------------------+
   string CountersTsv()
     {
      string out="symbol\tmetric\tvalue\n";
      for(int i=0; i<m_symbolCount; i++)
        {
         string sym=m_sym[i].symbol;
         //--- liquidity levels
         int liq=m_sym[i].ctx.liquidity.Count();
         int liqSwept=0;
         for(int k=0; k<liq; k++)
           {
            SLiquidityLevel lv;
            if(!m_sym[i].ctx.liquidity.Get(k,lv)) continue;
            if(lv.state==LIQ_STATE_SWEPT) liqSwept++;
           }
         out += sym+"\tliquidity_levels\t"+IntegerToString(liq)+"\n";
         out += sym+"\tliquidity_swept\t"+IntegerToString(liqSwept)+"\n";
         //--- order blocks (setup and execution)
         for(int mgr=0; mgr<2; mgr++)
           {
            COrderBlockManager *m=(mgr==0 ? GetPointer(m_sym[i].ctx.m15Blocks)
                                          : GetPointer(m_sym[i].ctx.m1Blocks));
            string tag=(mgr==0 ? "m15" : "m1");
            int total=0, fresh=0, mitigated=0;
            for(int k=0; k<m.Count(); k++)
              {
               SOrderBlock ob;
               if(!m.Get(k,ob)) continue;
               total++;
               if(ob.state==OB_FRESH) fresh++;
               if(ob.state==OB_MITIGATED) mitigated++;
              }
            out += sym+"\t"+tag+"_obs\t"+IntegerToString(total)+"\n";
            out += sym+"\t"+tag+"_obs_fresh\t"+IntegerToString(fresh)+"\n";
            out += sym+"\t"+tag+"_obs_mitigated\t"+IntegerToString(mitigated)+"\n";
           }
         out += sym+"\tpois\t"+IntegerToString(m_sym[i].ctx.pois.Count())+"\n";
         out += sym+"\tevaluations\t"+IntegerToString(m_sym[i].evaluations)+"\n";
         out += sym+"\tapprovals\t"+IntegerToString(m_sym[i].approvals)+"\n";
         out += sym+"\tpure_skips\t"+IntegerToString(m_sym[i].pureSkips)+"\n";
         out += sym+"\trearms\t"+IntegerToString(m_sym[i].rearms)+"\n";
         out += sym+"\tsetup_bars\t"+IntegerToString(m_provider.SeriesCount(sym,m_cfg.setupTf))+"\n";
         out += sym+"\texec_bars\t"+IntegerToString(m_provider.SeriesCount(sym,m_cfg.execTf))+"\n";
        }
      return out;
     }
  };

#endif // SMC_REPLAY_ENGINE_PRODUCTION_MQH
//+------------------------------------------------------------------+