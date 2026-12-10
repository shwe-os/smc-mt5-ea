//+------------------------------------------------------------------+
//|                                                   ReplayEngine.mqh |
//|  Phase 1C - DETERMINISTIC HISTORICAL BAR REPLAY ENGINE            |
//|                                                                  |
//|  ANALYSIS ONLY. This module never imports the execution/risk       |
//|  modules and can never send an order. It has no OnTrade, no        |
//|  OrderSend, no account access.                                    |
//|                                                                  |
//|  WHAT IT REPLAYS                                                  |
//|    For every symbol, bar by bar, in chronological order:          |
//|      1. closed bars are made visible up to the simulated time T   |
//|         (T = setup-bar open time + PeriodSeconds(setupTf));       |
//|      2. the per-symbol analysis pipeline is advanced exactly as    |
//|         the live runtime does it (bias structure, internal         |
//|         structure, liquidity map, OB managers, POI store);        |
//|      3. the three entry sequences are evaluated and every state    |
//|         transition and every actionable rejection is recorded;     |
//|      4. an approved signal becomes a signal record - and NOTHING   |
//|         is executed.                                              |
//|                                                                  |
//|  NO FUTURE CANDLES                                                |
//|    All bar access goes through CReplayBarGuard, whose watermark is |
//|    the simulated time. It refuses (and counts) any bar that closes |
//|    after T. The engine asserts that counter stays 0.              |
//|                                                                  |
//|  DETERMINISM                                                      |
//|    * no randomness, no TimeCurrent(), no wall clock in any         |
//|      decision or identifier;                                      |
//|    * signal ids are a local monotonic counter (1,2,3...);          |
//|    * the same CSVs produce byte-identical signals.tsv.            |
//|                                                                  |
//|  IMPORTANT FIDELITY NOTE (documented design decision)             |
//|    The three entry sequences are executed by a REPLAY-SIDE PORT    |
//|    of Type1Conservative / Type2Scaling / Type3LiquidityHunt in    |
//|    this file. They are ports, not the strategy classes: the live   |
//|    strategy classes read bars from CSymbolContext::data, which is  |
//|    a broker-backed CopyRates cache and cannot be fed from a CSV    |
//|    without modifying MarketData.mqh (out of Phase 1C scope). The   |
//|    port reuses the SAME detectors, helpers, state machines,        |
//|    rejection codes and engineering parameters, so the sequence is  |
//|    structurally identical; parity with the strategy files must be  |
//|    re-checked whenever those files change (see the guide). This     |
//|    port was synced with the Phase-1 strategy fixes F2 (Type 1 sweep  |
//|    window) and F5 (Type 2 degenerate OB) present on 2026-12-10.      |
//+------------------------------------------------------------------+
#ifndef SMC_REPLAY_ENGINE_MQH
#define SMC_REPLAY_ENGINE_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Constants.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/StateMachine.mqh>
#include <SMC/Market/MarketData.mqh>
#include <SMC/Liquidity/DailyLiquidity.mqh>
#include <SMC/Liquidity/LiquiditySweepDetector.mqh>
#include <SMC/Structure/InducementDetector.mqh>
#include <SMC/Zones/FVGDetector.mqh>
#include <SMC/Zones/OrderBlockDetector.mqh>
#include <SMC/Strategies/SymbolContext.mqh>
#include <SMC/Strategies/StrategyHelpers.mqh>
#include <SMC/Strategies/IEntryStrategy.mqh>
#include <SMC/Replay/ReplayConfig.mqh>
#include <SMC/Replay/HistoricalData.mqh>

//--- scan windows used by the live sequence (ported constants)
#define SMC_REPLAY_TYPE1_MAX_SCAN_BARS  40
#define SMC_REPLAY_TYPE1_M1_SCAN_BARS  120
#define SMC_REPLAY_TYPE2_M1_SCAN_BARS  120
#define SMC_REPLAY_TYPE3_M1_SCAN_BARS  120

//+------------------------------------------------------------------+
//| Per-symbol replay state (everything one symbol owns).            |
//+------------------------------------------------------------------+
class CReplaySymbolState
  {
public:
   string                 symbol;
   int                    index;

   //--- loaded closed-bar series (immutable after Init)
   CHistoricalData        setup;
   CHistoricalData        exec;

   //--- guarded views (the only way to read the series)
   CReplayBarGuard        setupGuard;
   CReplayBarGuard        execGuard;

   //--- derived higher timeframes (deterministic aggregation of setupTf)
   CReplayBarAggregator   biasAgg;
   CReplayBarAggregator   dailyAgg;

   //--- per-symbol engines / state machines (reused from the live modules)
   CSymbolContext         ctx;
   CCampaignStateMachine  campaign;

   //--- bars visible at the current simulated time
   MqlRates               m15[];
   int                    n15;
   MqlRates               m1[];
   int                    n1;
   MqlRates               biasBars[];
   int                    nBias;
   MqlRates               dailyBars[];
   int                    nDaily;

   //--- simulated-window bar indices
   int                    barWindow[];
   int                    barWindowCount;
   int                    nextBar;
   bool                   hasWindow;

   //--- duplicate-feed protection (a bar fed twice must be a no-op)
   datetime               lastProcessedBarTime;
   int                    duplicateBars;

   //--- M1 OB-mitigation consumption cursor (each closed M1 bar consumed exactly once)
   int                    m1Consumed;

   CReplaySymbolState()
     {
      symbol=""; index=-1;
      n15=0; n1=0; nBias=0; nDaily=0;
      barWindowCount=0; nextBar=0; hasWindow=false;
      lastProcessedBarTime=0; duplicateBars=0; m1Consumed=-1;
     }
  };

//+------------------------------------------------------------------+
//| CReplayEngine                                                    |
//+------------------------------------------------------------------+
class CReplayEngine
  {
private:
   //--- configuration
   SReplayConfig           m_cfg;
   CSMCConfig              m_stratCfg;
   CSMCLogger             *m_log;
   bool                    m_inited;
   string                  m_initError;
   bool                    m_volumeConfigValid;
   string                  m_volumeConfigStatus;

   //--- symbols / timeline
   CReplaySymbolState      m_sym[SMC_REPLAY_MAX_SYMBOLS];
   int                     m_symbolCount;
   datetime                m_timeline[];
   int                     m_timelineCount;
   int                     m_lastStepIndex;

   //--- results
   SSignalRecord           m_signals[];
   int                     m_signalCount;
   SSignalRecord           m_rejections[];
   int                     m_rejectionCount;
   string                  m_transitions[];
   int                     m_transitionCount;

   //--- bookkeeping
   int                     m_nextSignalId;
   SMCId                   m_nextCampaignId;
   int                     m_processedCount;
   int                     m_duplicateStepRejections;
   datetime                m_processedTimes[];
   string                  m_processedSymbols[];
   string                  m_dedupeKeys[];
   int                     m_dedupeCount;
   datetime                m_now;

   //--- helpers -----------------------------------------------------
   static string CountText(const long v) { return IntegerToString(v); }

   static string FnvText(const string s)
     {
      // deterministic 32-bit FNV-1a over the character codes (ASCII output)
      uint h=2166136261;
      int n=StringLen(s);
      for(int i=0; i<n; i++)
        {
         h ^= (uint)(StringGetCharacter(s,i) & 0xFF);
         h *= 16777619;
        }
      return StringFormat("%08X",(int)h);
     }

   void RecordTransitionLine(const string symbol, const datetime t, const string strategy,
                             const string from, const string to,
                             const string precondition, const string output)
     {
      int n=ArraySize(m_transitions);
      ArrayResize(m_transitions,n+1);
      m_transitions[n]=symbol+"\t"+TimeToString(t,TIME_DATE|TIME_MINUTES|TIME_SECONDS)+"\t"+
                       strategy+"\t"+from+"\t"+to+"\t"+precondition+"\t"+output;
      m_transitionCount=n+1;
     }

   void RecordSignal(const CReplaySymbolState &st, const SStrategySignal &sig,
                     const ENUM_SIGNAL_DECISION decision, const datetime t)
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
      r.session       =SESSION_OFF;      // replay does not model session windows
      r.riskPercent   =m_stratCfg.RiskPercent;
      r.state         =sig.state;
      r.decision      =decision;
      r.rejectReason  =(decision==DECISION_REJECTED ? sig.reject : REJ_NONE);
      r.time          =t;
      r.note          =sig.note;
      int n=ArraySize(m_signals);
      ArrayResize(m_signals,n+1);
      m_signals[n]=r;
      m_signalCount=n+1;
     }

   void RecordRejection(const CReplaySymbolState &st, const SStrategySignal &sig, const datetime t)
     {
      SSignalRecord r;
      ZeroMemory(r);
      r.signalId      =0;                                  // rejections are not signals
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
      r.session       =SESSION_OFF;
      r.riskPercent   =m_stratCfg.RiskPercent;
      r.state         =sig.state;
      r.decision      =DECISION_REJECTED;
      r.rejectReason  =sig.reject;
      r.time          =t;
      r.note          =sig.note;
      int n=ArraySize(m_rejections);
      ArrayResize(m_rejections,n+1);
      m_rejections[n]=r;
      m_rejectionCount=n+1;
     }

   //--- ported fail/wait helpers (identical semantics to the strategy classes)
   bool Fail(CReplaySymbolState &st, const ENUM_ENTRY_TYPE type, SStrategySignal &sig,
             const ENUM_REJECT_REASON reason, const string note)
     {
      sig.reject=reason; sig.note=note; sig.ready=false; sig.waiting=false;
      CStrategyStateMachine *sm=st.ctx.StrategyMachine(type);
      if(sm!=NULL) sig.state=sm.State();
      return false;
     }

   bool Wait(CReplaySymbolState &st, const ENUM_ENTRY_TYPE type, SStrategySignal &sig,
             const ENUM_REJECT_REASON reason, const string note)
     {
      sig.reject=reason; sig.note=note; sig.ready=false; sig.waiting=true;
      CStrategyStateMachine *sm=st.ctx.StrategyMachine(type);
      if(sm!=NULL) sig.state=sm.State();
      return false;
     }

   //--- the ONLY sanctioned state transition path (records every transition)
   bool Transition(CReplaySymbolState &st, const ENUM_ENTRY_TYPE type,
                   const ENUM_STRATEGY_STATE to, const string precondition, const string output)
     {
      CStrategyStateMachine *sm=st.ctx.StrategyMachine(type);
      if(sm==NULL) return false;
      ENUM_STRATEGY_STATE from=sm.State();
      if(!sm.Transition(to,precondition,output)) return false;
      RecordTransitionLine(st.symbol,m_now,SMCEntryTypeText(type),
                           SMCStrategyStateText(from),SMCStrategyStateText(to),
                           precondition,output);
      return true;
     }

   bool RejectStrategy(CReplaySymbolState &st, const ENUM_ENTRY_TYPE type,
                       const ENUM_REJECT_REASON reason, const string precondition)
     {
      CStrategyStateMachine *sm=st.ctx.StrategyMachine(type);
      if(sm==NULL) return false;
      ENUM_STRATEGY_STATE from=sm.State();
      if(!sm.Reject(reason,precondition)) return false;
      RecordTransitionLine(st.symbol,m_now,SMCEntryTypeText(type),
                           SMCStrategyStateText(from),SMCStrategyStateText(STRAT_REJECTED),
                           precondition,"REJECTED:"+SMCRejectText(reason));
      return true;
     }

   bool ExpireStrategy(CReplaySymbolState &st, const ENUM_ENTRY_TYPE type, const string why)
     {
      CStrategyStateMachine *sm=st.ctx.StrategyMachine(type);
      if(sm==NULL) return false;
      ENUM_STRATEGY_STATE from=sm.State();
      if(!sm.Expire(why)) return false;
      RecordTransitionLine(st.symbol,m_now,SMCEntryTypeText(type),
                           SMCStrategyStateText(from),SMCStrategyStateText(STRAT_EXPIRED),
                           why,"EXPIRED");
      return true;
     }

   bool CampaignTransition(CReplaySymbolState &st, const ENUM_CAMPAIGN_STATE to, const string note)
     {
      ENUM_CAMPAIGN_STATE from=st.campaign.State();
      if(!st.campaign.Transition(to,note)) return false;
      st.ctx.campaignState=st.campaign.State();
      RecordTransitionLine(st.symbol,m_now,"CAMPAIGN",
                           SMCCampaignStateText(from),SMCCampaignStateText(to),note,"");
      return true;
     }

   //--- dedupe key (mirrors CSMCSignalDeduper::MakeKey field set, replay local)
   string MakeDedupeKey(const string symbol, const ENUM_ENTRY_TYPE type,
                        const ENUM_TRADE_SIDE side, const SMCId structureId,
                        const SMCId obId, const datetime barTime) const
     {
      return symbol+"|"+SMCEntryTypeText(type)+"|"+SMCSideText(side)+"|"+
             CountText(structureId)+"|"+CountText(obId)+"|"+TimeToString(barTime,TIME_DATE|TIME_MINUTES);
     }

   bool DedupeContains(const string key) const
     {
      for(int i=0; i<m_dedupeCount; i++)
         if(m_dedupeKeys[i]==key) return true;
      return false;
     }

   void DedupeAdd(const string key)
     {
      ArrayResize(m_dedupeKeys,m_dedupeCount+1);
      m_dedupeKeys[m_dedupeCount]=key;
      m_dedupeCount++;
     }

   //+---------------------------------------------------------------+
   //| Deterministic aggregation point value from the file's precision.|
   //+---------------------------------------------------------------+
   static double PointFromDigits(const int digits)
     {
      if(digits<=0) return 0.00001;
      double p=1.0;
      for(int i=0; i<digits && i<10; i++) p/=10.0;
      if(p<=0.0) return 0.00001;
      return p;
     }

   //+---------------------------------------------------------------+
   //| Liquidity-map refresh - port of CExpertRuntime::RefreshLiquidity |
   //| (the broker SymbolInfoDouble() point lookup is replaced by the  |
   //| deterministic point derived from the CSV's price precision).    |
   //+---------------------------------------------------------------+
   void AddLiquidityIfNewPort(CReplaySymbolState &st, const ENUM_LIQUIDITY_KIND kind,
                              const double price, const datetime t, const ENUM_TRADE_SIDE side)
     {
      if(price<=0.0) return;
      double point=PointFromDigits(st.setup.PriceDigits());
      int n=st.ctx.liquidity.Count();
      for(int i=n-1; i>=0; i--)
        {
         SLiquidityLevel lv;
         if(!st.ctx.liquidity.Get(i,lv)) continue;
         if(lv.kind!=kind) continue;
         if(MathAbs(lv.price-price)<point*0.5) return;   // already known
        }
      st.ctx.liquidity.AddLevel(kind,price,t,side);
     }

   void RefreshLiquidityPort(CReplaySymbolState &st)
     {
      if(st.n15<10) return;

      //--- 1) previous completed day high/low (D1 derived from setupTf)
      if(st.nDaily>0)
        {
         double ph=0,pl=0; datetime dt=0;
         if(CDailyLiquidity::PreviousDayExtremes(st.dailyBars,st.nDaily,ph,pl,dt))
           {
            AddLiquidityIfNewPort(st,LIQ_DAILY_HIGH,ph,dt,SIDE_SELL);
            AddLiquidityIfNewPort(st,LIQ_DAILY_LOW, pl,dt,SIDE_BUY);
           }
        }

      //--- 2) recent confirmed setup-TF swing highs/lows
      SPivot pivots[];
      int np=CSwingDetector::Detect(st.m15,st.n15,pivots,256,false);
      int added=0;
      for(int i=np-1; i>=0 && added<8; i--)
        {
         if(pivots[i].type==PIVOT_HIGH)
            AddLiquidityIfNewPort(st,LIQ_SWING_HIGH,pivots[i].price,pivots[i].time,SIDE_SELL);
         else
            AddLiquidityIfNewPort(st,LIQ_SWING_LOW, pivots[i].price,pivots[i].time,SIDE_BUY);
         added++;
        }

      //--- 3) EXPERIMENTAL equal highs/lows (opt-in only, spec 2.3)
      if(m_stratCfg.AllowExperimentalEqualityLiquidity)
        {
         double tol=m_stratCfg.InducementEqualityTolerancePoints*PointFromDigits(st.setup.PriceDigits());
         if(tol>0.0)
           {
            for(int i=np-1; i>0 && i>=np-12; i--)
              {
               if(pivots[i].type!=pivots[i-1].type) continue;
               if(MathAbs(pivots[i].price-pivots[i-1].price)>tol) continue;
               double avg=(pivots[i].price+pivots[i-1].price)/2.0;
               if(pivots[i].type==PIVOT_HIGH)
                  AddLiquidityIfNewPort(st,LIQ_EQUAL_HIGHS,avg,pivots[i].time,SIDE_SELL);
               else
                  AddLiquidityIfNewPort(st,LIQ_EQUAL_LOWS, avg,pivots[i].time,SIDE_BUY);
              }
           }
        }

      //--- 4) inducement levels from the internal structure
      SStructureLevel levels[];
      int lc=0;
      ArrayResize(levels,st.ctx.internal.LevelCount());
      for(int i=0; i<st.ctx.internal.LevelCount(); i++)
        {
         SStructureLevel lv;
         if(st.ctx.internal.GetLevel(i,lv)) { levels[lc]=lv; lc++; }
        }
      if(lc>0 && np>0)
        {
         SStructureLevel ind[];
         int ni=CInducementDetector::Detect(pivots,np,levels,lc,SCOPE_INTERNAL,ind,32);
         for(int i=0; i<ni; i++)
           {
            if(ind[i].pivotType==PIVOT_HIGH)
               AddLiquidityIfNewPort(st,LIQ_INDUCEMENT_HIGH,ind[i].price,ind[i].time,SIDE_SELL);
            else
               AddLiquidityIfNewPort(st,LIQ_INDUCEMENT_LOW, ind[i].price,ind[i].time,SIDE_BUY);
           }
        }
     }

   //+---------------------------------------------------------------+
   //| PORT of CType1Conservative::FindSetupPoi                        |
   //+---------------------------------------------------------------+
   bool Type1FindSetupPoi(CReplaySymbolState &st, const ENUM_TRADE_SIDE side,
                          const ENUM_MARKET_STRUCTURE bias, SOrderBlock &outOb,
                          ENUM_REJECT_REASON &reason, string &note)
     {
      reason=REJ_NO_VALID_POI; note="";
      int n=st.n15;
      if(n<20) { reason=REJ_HISTORY_NOT_READY; note="M15 closed bars="+IntegerToString(n); return false; }

      datetime since=0;
      if(m_stratCfg.ObExpiryBars>0)
        {
         int back=MathMin(m_stratCfg.ObExpiryBars,n-1);
         since=st.m15[n-1-back].time;
        }

      int scan=MathMin(SMC_REPLAY_TYPE1_MAX_SCAN_BARS,n-5);
      bool sawLiquidity=false,sawBos=false,sawFvg=false;

      for(int idx=n-3; idx>=n-1-scan && idx>=2; idx--)
        {
         bool bear=(st.m15[idx].close<st.m15[idx].open);
         bool bull=(st.m15[idx].close>st.m15[idx].open);
         if(side==SIDE_BUY  && !bear) continue;
         if(side==SIDE_SELL && !bull) continue;

         double level=0; int brk=-1;
         if(!CStrategyHelpers::HasBosAfter(st.m15,n,idx,4,side,level,brk)) continue;
         sawBos=true;

         SMCId fvgId=0; double fu=0, fl=0;
         if(!CStrategyHelpers::FindDisplacementFvg(st.m15,n,idx,4,(side==SIDE_BUY),fvgId,fu,fl)) continue;
         sawFvg=true;

         SLiquidityLevel lv;
         if(!CStrategyHelpers::LiquiditySweptBefore(GetPointer(st.ctx),side,st.m15[idx].time,since,lv))
            continue;
         sawLiquidity=true;

         SOrderBlock ob;
         ob.id=SMC_ID_NONE; ob.side=side; ob.time=st.m15[idx].time; ob.barIndex=idx;
         ob.high=st.m15[idx].high; ob.low=st.m15[idx].low;
         ob.open=st.m15[idx].open; ob.close=st.m15[idx].close;
         ob.state=OB_CANDIDATE;
         ob.displacementConfirmed=true;
         ob.bosConfirmed=true;
         ob.fvgConfirmed=true;
         ob.liquidityHunted=true;
         ob.htfBiasValid=(bias==STRUCT_BULLISH && side==SIDE_BUY)||(bias==STRUCT_BEARISH && side==SIDE_SELL);
         ob.linkedBosId=0; ob.linkedFvgId=fvgId; ob.linkedLiquidityId=lv.id;
         ob.mitigatedTime=0; ob.mitigationPrice=0; ob.touchCount=0;
         ob.volumeRatio=0; ob.htfBiasAtCreation=bias; ob.fromM15=true;

         ENUM_REJECT_REASON vreason=REJ_NONE;
         if(!COrderBlockDetector::Validate(ob,true,true,true,true,bias,side,vreason))
           {
            reason=vreason;
            note="M15 OB at "+TimeToString(ob.time,TIME_DATE|TIME_MINUTES)+" rejected";
            continue;
           }

         SMCId obId=st.ctx.m15Blocks.Register(ob);
         if(obId==SMC_ID_NONE) { reason=REJ_OB_NOT_VALID; note="register failed"; return false; }
         if(!st.ctx.m15Blocks.GetById(obId,outOb))
           { reason=REJ_OB_NOT_VALID; note="readback failed"; return false; }

         outOb.linkedLiquidityId=lv.id;
         outOb.linkedFvgId=fvgId;
         return true;
        }

      if(!sawLiquidity) reason=REJ_NO_LIQUIDITY_SWEEP;
      else if(!sawFvg)  reason=REJ_FVG_NOT_VALID;
      else if(!sawBos)  reason=REJ_BOS_NOT_CONFIRMED;
      note="no qualifying M15 OB in bias direction";
      return false;
     }

   double Type1Target(CReplaySymbolState &st)
     {
      const int SI=0;
      SPOI poi;
      if(st.ctx.pois.GetById(st.ctx.setups[SI].poiId,poi))
         return (st.ctx.setups[SI].side==SIDE_BUY) ? poi.upper : poi.lower;
      return 0.0;
     }

   //+---------------------------------------------------------------+
   //| PORT of CType1Conservative::Evaluate (9-step mandated sequence)  |
   //+---------------------------------------------------------------+
   bool EvalType1(CReplaySymbolState &st, SStrategySignal &out)
     {
      SMCInitSignal(out,ENTRY_TYPE_1);
      out.state=STRAT_IDLE;
      const ENUM_ENTRY_TYPE type=ENTRY_TYPE_1;
      if(!m_cfg.enableType1) return Fail(st,type,out,REJ_STRATEGY_DISABLED,"Type1 disabled");

      CStrategyStateMachine *sm=st.ctx.StrategyMachine(type);
      if(sm==NULL) return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"no state machine");

      if(!st.ctx.analysis.historyReady)
         return Fail(st,type,out,REJ_HISTORY_NOT_READY,"history not ready");

      const int SI=0;

      //=== 1. HTF context ==========================================
      if(sm.State()==STRAT_IDLE)
        {
         ENUM_MARKET_STRUCTURE bias=st.ctx.analysis.externalBias;
         if(bias==STRUCT_UNKNOWN || bias==STRUCT_RANGING)
            return Fail(st,type,out,REJ_NO_HTF_BIAS,"H4 bias="+SMCStructureText(bias));

         st.ctx.setups[SI].side=(bias==STRUCT_BULLISH ? SIDE_BUY : SIDE_SELL);
         st.ctx.setups[SI].bias=bias;
         if(!Transition(st,type,STRAT_HTF_CONTEXT_READY,"bias="+SMCStructureText(bias),
                        "side="+SMCSideText(st.ctx.setups[SI].side)))
            return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"illegal transition from IDLE");
         out.state=sm.State();
        }

      //=== 2. POI identification (setup-TF OB in bias direction) ====
      if(sm.State()==STRAT_HTF_CONTEXT_READY)
        {
         SOrderBlock ob;
         ENUM_REJECT_REASON reason=REJ_NO_VALID_POI; string note="";
         if(!Type1FindSetupPoi(st,st.ctx.setups[SI].side,st.ctx.setups[SI].bias,ob,reason,note))
            return Wait(st,type,out,reason,note);

         st.ctx.setups[SI].poiId=st.ctx.pois.Register(ob,m_cfg.setupTf,st.ctx.setups[SI].bias);
         st.ctx.setups[SI].obId=ob.id;
         st.ctx.setups[SI].structureId=ob.linkedBosId;
         st.ctx.setups[SI].active=true;
         st.ctx.setups[SI].startTime=m_now;
         st.ctx.setups[SI].barsSince=0;
         st.ctx.activePoiId=st.ctx.setups[SI].poiId;
         if(!Transition(st,type,STRAT_POI_IDENTIFIED,"valid M15 OB fresh",
                        "poi="+CountText(st.ctx.setups[SI].poiId)+" ob="+CountText(ob.id)))
            return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"illegal transition to POI_IDENTIFIED");
         out.state=sm.State();
         out.poiId=st.ctx.setups[SI].poiId; out.obId=ob.id;
         out.htfBias=st.ctx.setups[SI].bias; out.side=st.ctx.setups[SI].side;
        }

      //=== 3. Wait for price to test & react from the POI ==========
      if(sm.State()==STRAT_POI_IDENTIFIED)
        {
         Transition(st,type,STRAT_WAITING_FOR_PRICE,"POI active","waiting for reaction");
         out.state=sm.State();
        }

      if(sm.State()==STRAT_WAITING_FOR_PRICE)
        {
         SPOI poi;
         if(!st.ctx.pois.GetById(st.ctx.setups[SI].poiId,poi))
            return Fail(st,type,out,REJ_NO_VALID_POI,"POI vanished");

         if(st.n15<5) return Fail(st,type,out,REJ_HISTORY_NOT_READY,"M15 too short");

         if(!st.ctx.setups[SI].active || st.ctx.setups[SI].stage==0)
           {
            bool reacted=false;
            for(int i=MathMax(0,st.n15-6); i<st.n15; i++)
               if(CPOIManager::TestedAndReacted(st.m15,i,poi,st.ctx.setups[SI].side)) { reacted=true; break; }
            if(reacted) { st.ctx.setups[SI].stage=1; st.ctx.setups[SI].barsSince=0; }
           }
         if(st.ctx.setups[SI].stage==0)
           {
            st.ctx.setups[SI].barsSince++;
            if(st.ctx.setups[SI].barsSince>m_stratCfg.SetupMaxAgeBars)
              { ExpireStrategy(st,type,"POI never tested");
                return Fail(st,type,out,REJ_SETUP_EXPIRED,"POI not tested in time"); }
            return Wait(st,type,out,REJ_NO_VALID_POI,"waiting for POI test/reaction");
           }

         //=== 4. execution-TF: the MANDATORY previous low/high sweep ==
         if(st.n1<30) return Fail(st,type,out,REJ_HISTORY_NOT_READY,"M1 closed bars="+IntegerToString(st.n1));

         double prevLevel=0; int prevIdx=-1;
         bool found=false;
         if(st.ctx.setups[SI].side==SIDE_BUY)
            found=CStrategyHelpers::LastSwingLowBefore(st.m1,st.n1,st.n1-1,prevLevel,prevIdx);
         else
            found=CStrategyHelpers::LastSwingHighBefore(st.m1,st.n1,st.n1-1,prevLevel,prevIdx);

         if(!found)
            return Wait(st,type,out,REJ_NO_LIQUIDITY_SWEEP,"no previous swing to sweep");

         //--- PHASE 1 FIX (F2), synced from Type1Conservative.mqh: the sweep bar
         //    must be able to reference a pivot that was already CONFIRMED, and the
         //    window is additionally bounded by the setup age.
         SSweepResult sweepRes;
         int firstValid=prevIdx+PIVOT_RIGHT_BARS+1;
         int maxAge=(m_stratCfg.SetupMaxAgeBars>0) ? m_stratCfg.SetupMaxAgeBars
                                                   : SMC_REPLAY_TYPE1_M1_SCAN_BARS;
         int fromIdx=MathMax(firstValid,MathMax(0,st.n1-maxAge));
         if(fromIdx>st.n1-1)
            return Wait(st,type,out,REJ_NO_LIQUIDITY_SWEEP,
                        "previous swing confirmed too recently to have been swept yet");
         bool swept=CLiquiditySweepDetector::ScanForSweep(st.m1,st.n1,fromIdx,st.n1-1,prevLevel,
                                                          st.ctx.setups[SI].side,sweepRes);
         out.sweepConfirmed=swept;
         if(!swept)
           {
            st.ctx.setups[SI].barsSince++;
            if(st.ctx.setups[SI].barsSince>m_stratCfg.SetupMaxAgeBars)
              { ExpireStrategy(st,type,"no sweep");
                return Fail(st,type,out,REJ_SETUP_EXPIRED,"no previous low/high sweep in time"); }
            return Wait(st,type,out,REJ_NO_LIQUIDITY_SWEEP,
                        "waiting for "+(st.ctx.setups[SI].side==SIDE_BUY?"previous LOW":"previous HIGH"+" sweep"));
           }
         st.ctx.lastSweep=sweepRes;
         st.ctx.setups[SI].sweepIdx=sweepRes.barIndex;
         st.ctx.setups[SI].liquidityId=0;
         st.ctx.setups[SI].barsSince=0;
         if(!Transition(st,type,STRAT_LIQUIDITY_CONFIRMED,
                        "previous "+(st.ctx.setups[SI].side==SIDE_BUY?"low":"high")+" sweep",
                        "sweep@"+TimeToString(sweepRes.time,TIME_DATE|TIME_MINUTES)))
            return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"illegal transition to LIQUIDITY_CONFIRMED");
         out.state=sm.State();
         out.liquidityId=st.ctx.setups[SI].liquidityId;
        }

      //=== 5. First valid breakout =================================
      if(sm.State()==STRAT_LIQUIDITY_CONFIRMED)
        {
         if(st.n1<10) return Fail(st,type,out,REJ_HISTORY_NOT_READY,"M1 not ready");

         double refLevel=0; int refIdx=-1;
         bool ok=false;
         if(st.ctx.setups[SI].side==SIDE_BUY)
            ok=CStrategyHelpers::LastSwingHighBefore(st.m1,st.n1,st.n1-1,refLevel,refIdx);
         else
            ok=CStrategyHelpers::LastSwingLowBefore(st.m1,st.n1,st.n1-1,refLevel,refIdx);

         if(!ok) return Wait(st,type,out,REJ_BREAKOUT_NOT_CONFIRMED,"no breakout reference level");

         int brk=-1;
         int from=MathMax(0,st.ctx.setups[SI].sweepIdx>=0 ? st.ctx.setups[SI].sweepIdx
                                                          : st.n1-SMC_REPLAY_TYPE1_M1_SCAN_BARS);
         if(!CStrategyHelpers::FindBreakoutClose(st.m1,st.n1,from,st.n1-1,refLevel,
                                                 st.ctx.setups[SI].side,brk))
           {
            st.ctx.setups[SI].barsSince++;
            if(st.ctx.setups[SI].barsSince>m_stratCfg.SetupMaxAgeBars)
              { ExpireStrategy(st,type,"no breakout");
                return Fail(st,type,out,REJ_SETUP_EXPIRED,"no breakout in time"); }
            return Wait(st,type,out,REJ_BREAKOUT_NOT_CONFIRMED,"waiting for first closed breakout");
           }
         out.bosConfirmed=true;
         st.ctx.setups[SI].breakIdx=brk;
         st.ctx.setups[SI].barsSince=0;
         if(!Transition(st,type,STRAT_ENTRY_CONFIRMATION,
                        "breakout close@"+TimeToString(st.m1[brk].time,TIME_DATE|TIME_MINUTES),
                        "break level="+DoubleToString(refLevel,st.setup.PriceDigits())))
            return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"illegal transition to ENTRY_CONFIRMATION");
         out.state=sm.State();
        }

      //=== 6. Identify the resulting execution-TF OB ===============
      if(sm.State()==STRAT_ENTRY_CONFIRMATION)
        {
         SOrderBlock m1ob;
         if(!CStrategyHelpers::FindPrecedingOrderBlock(st.m1,st.n1,st.ctx.setups[SI].breakIdx,
                                                       st.ctx.setups[SI].side,6,m1ob))
            return Wait(st,type,out,REJ_OB_NOT_VALID,"no M1 OB before the breakout");

         m1ob.displacementConfirmed=true;
         m1ob.bosConfirmed=true;
         m1ob.liquidityHunted=true;
         m1ob.htfBiasValid=true;
         m1ob.htfBiasAtCreation=st.ctx.setups[SI].bias;
         m1ob.fromM15=false;
         m1ob.linkedLiquidityId=st.ctx.setups[SI].liquidityId;

         SMCId obId=st.ctx.m1Blocks.Register(m1ob);
         if(obId==SMC_ID_NONE) return Fail(st,type,out,REJ_OB_NOT_VALID,"M1 OB registration failed");
         st.ctx.setups[SI].obId=obId;
         st.ctx.activeM1ObId=obId;
         st.ctx.setups[SI].barsSince=0;
         if(!Transition(st,type,STRAT_WAITING_FOR_RETEST,"M1 OB identified","ob="+CountText(obId)))
            return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"illegal transition to WAITING_FOR_RETEST");
         out.state=sm.State();
        }

      //=== 7. Wait for the OB retest ===============================
      if(sm.State()==STRAT_WAITING_FOR_RETEST)
        {
         if(st.n1<5) return Fail(st,type,out,REJ_HISTORY_NOT_READY,"M1 not ready");

         SOrderBlock ob;
         if(!st.ctx.m1Blocks.GetById(st.ctx.setups[SI].obId,ob))
            return Fail(st,type,out,REJ_OB_NOT_VALID,"M1 OB lost");

         if(!st.ctx.m1Blocks.IsFresh(st.ctx.setups[SI].obId))
           {
            out.obFresh=false;
            RejectStrategy(st,type,REJ_OB_ALREADY_MITIGATED,"OB state="+SMCObStateText(ob.state));
            return Fail(st,type,out,REJ_OB_ALREADY_MITIGATED,"M1 OB already mitigated");
           }
         out.obFresh=true;

         st.ctx.setups[SI].barsSince++;
         if(st.ctx.setups[SI].barsSince>m_stratCfg.MaxBarsForRetest)
           { ExpireStrategy(st,type,"retest window exceeded");
             return Fail(st,type,out,REJ_SETUP_EXPIRED,"M1 OB not retested in time"); }

         if(!CStrategyHelpers::OrderBlockRetested(st.m1,st.n1-1,ob,st.ctx.setups[SI].side))
            return Wait(st,type,out,REJ_RETEST_NOT_CONFIRMED,"waiting for M1 OB retest");

         //=== retest confirmed -> risk validation stage ============
         out.ready=true;
         out.waiting=false;
         out.type=ENTRY_TYPE_1;
         out.side=st.ctx.setups[SI].side;
         out.htfBias=st.ctx.setups[SI].bias;
         out.entryPrice=st.m1[st.n1-1].close;
         out.stopPrice=CStrategyHelpers::StopForSide(st.ctx.setups[SI].side,ob.low,ob.high);
         out.targetPrice=Type1Target(st);
         out.poiId=st.ctx.setups[SI].poiId;
         out.obId=st.ctx.setups[SI].obId;
         out.liquidityId=st.ctx.setups[SI].liquidityId;
         out.structureId=st.ctx.setups[SI].structureId;
         out.sweepConfirmed=true;
         out.bosConfirmed=true;
         out.fvgValid=true;
         out.reject=REJ_NONE;
         out.note="Type1 sequence complete";
         Transition(st,type,STRAT_RISK_VALIDATION,"M1 OB retested",
                    "entry="+DoubleToString(out.entryPrice,st.setup.PriceDigits())+
                    " sl="+DoubleToString(out.stopPrice,st.setup.PriceDigits()));
         out.state=sm.State();
         return true;
        }

      out.state=sm.State();
      return false;
     }

   //+---------------------------------------------------------------+
   //| Type-3 helpers (ports of the private helpers of the strategy).  |
   //+---------------------------------------------------------------+
   static bool IsConfirmedInducement(const SLiquidityLevel &lv)
     {
      bool isInducement=(lv.kind==LIQ_INDUCEMENT_HIGH || lv.kind==LIQ_INDUCEMENT_LOW);
      return isInducement && (lv.evidence==LIQ_EVIDENCE_CONFIRMED_SWING);
     }

   static bool IsExperimentalEquality(const SLiquidityLevel &lv)
     {
      return (lv.kind==LIQ_EQUAL_HIGHS || lv.kind==LIQ_EQUAL_LOWS ||
              lv.evidence==LIQ_EVIDENCE_EXPERIMENTAL_EQUALITY);
     }

   bool ExperimentalAllowed() const { return m_stratCfg.AllowExperimentalEqualityLiquidity; }

   static bool SweepUsable(const SLiquidityLevel &lv, const datetime since)
     {
      if(lv.state!=LIQ_STATE_SWEPT) return false;
      if(since>0 && lv.sweptTime<since) return false;
      if(!lv.bullishSweep && !lv.bearishSweep) return false;
      return true;
     }

   //--- MT5 tick-volume proxy statistics (never labelled exchange volume)
   static bool Type3VolumeStats(const MqlRates &m1[], const int total,
                                const int lookback, const int minSamples,
                                const ENUM_VOLUME_AVG_METHOD method, SVolumeStats &out)
     {
      out.dataAvailable=false; out.configValid=false;
      out.average=0; out.current=0; out.ratio=0; out.samples=0; out.invalidReason="";

      if(lookback<=0 || minSamples<=0 || lookback<minSamples)
        { out.invalidReason="lookback/minSamples invalid"; return false; }
      if(total<lookback+2) { out.invalidReason="not enough M1 bars"; return false; }

      out.configValid=true;
      out.current=(double)m1[total-1].tick_volume;
      int from=total-1-lookback;
      int to=total-2;

      double sum=0;
      int counted=0;
      bool anyNonZero=false;
      for(int i=from; i<=to; i++)
        {
         double v=(double)m1[i].tick_volume;
         if(v>0) anyNonZero=true;
         sum+=v;
         counted++;
        }
      if(counted<minSamples || !anyNonZero)
        { out.invalidReason="tick volume samples unavailable"; return false; }
      out.dataAvailable=true;
      out.samples=counted;

      if(method==VOL_AVG_EMA)
        {
         double ema=sum/counted;
         double alpha=2.0/(counted+1.0);
         for(int i=from; i<=to; i++)
            ema=alpha*(double)m1[i].tick_volume+(1.0-alpha)*ema;
         out.average=ema;
        }
      else if(method==VOL_AVG_MEDIAN)
        {
         double vals[];
         ArrayResize(vals,counted);
         for(int i=0; i<counted; i++) vals[i]=(double)m1[from+i].tick_volume;
         ArraySort(vals);
         int mid=counted/2;
         out.average=(counted%2==1) ? vals[mid] : (vals[mid-1]+vals[mid])/2.0;
        }
      else
         out.average=sum/counted;

      if(out.average>0.0) out.ratio=out.current/out.average;
      return true;
     }

   //+---------------------------------------------------------------+
   //| PORT of CType3LiquidityHunt::Evaluate                           |
   //+---------------------------------------------------------------+
   bool EvalType3(CReplaySymbolState &st, SStrategySignal &out)
     {
      SMCInitSignal(out,ENTRY_TYPE_3);
      out.state=STRAT_IDLE;
      const ENUM_ENTRY_TYPE type=ENTRY_TYPE_3;
      if(!m_cfg.enableType3) return Fail(st,type,out,REJ_STRATEGY_DISABLED,"Type3 disabled");

      //=== 4a. volume configuration gate (no silent defaults) ========
      if(!m_volumeConfigValid)
         return Fail(st,type,out,REJ_VOLUME_CONFIGURATION_INVALID,m_stratCfg.VolumeInvalidReason());

      if(!st.ctx.analysis.historyReady)
         return Fail(st,type,out,REJ_HISTORY_NOT_READY,"history not ready");

      CStrategyStateMachine *sm=st.ctx.StrategyMachine(type);
      if(sm==NULL) return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"no state machine");
      const int SI=2;

      if(st.n1<MathMax(60,m_stratCfg.TickVolumeLookback+5))
         return Fail(st,type,out,REJ_HISTORY_NOT_READY,"M1 closed bars="+IntegerToString(st.n1));

      //=== 4b. tick volume proxy ===================================
      SVolumeStats vs;
      if(!Type3VolumeStats(st.m1,st.n1,m_stratCfg.TickVolumeLookback,
                           m_stratCfg.MinimumVolumeSamples,
                           m_stratCfg.VolumeAverageMethod,vs))
         return Fail(st,type,out,REJ_HISTORY_NOT_READY,"tick volume unavailable: "+vs.invalidReason);
      if(vs.ratio<m_stratCfg.RelativeVolumeThreshold)
         return Wait(st,type,out,REJ_VOLUME_BELOW_THRESHOLD,
                     "tickVolume ratio "+DoubleToString(vs.ratio,2)+" < threshold "+
                     DoubleToString(m_stratCfg.RelativeVolumeThreshold,2)+
                     " (proxy: MT5 tick volume, not exchange volume)");

      if(sm.State()==STRAT_IDLE)
        {
         if(!Transition(st,type,STRAT_HTF_CONTEXT_READY,"volume proxy valid",
                        "ratio="+DoubleToString(vs.ratio,2)))
            return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"illegal transition from IDLE");
         out.state=sm.State();
        }

      //=== 1+2. inducement / engineered liquidity hunted ============
      if(sm.State()==STRAT_HTF_CONTEXT_READY || sm.State()==STRAT_WAITING_FOR_PRICE)
        {
         int n=st.ctx.liquidity.Count();
         SLiquidityLevel hunt;
         ZeroMemory(hunt);
         bool found=false, usedExperimental=false, experimentalSeen=false;
         int scanFrom=MathMax(0,st.n1-SMC_REPLAY_TYPE3_M1_SCAN_BARS);
         datetime since=st.m1[scanFrom].time;

         //--- pass 1: confirmed swing-based inducement
         for(int i=n-1; i>=0; i--)
           {
            SLiquidityLevel lv;
            ZeroMemory(lv);
            if(!st.ctx.liquidity.Get(i,lv)) continue;
            if(!IsConfirmedInducement(lv)) continue;
            if(!SweepUsable(lv,since)) continue;
            hunt=lv; found=true; break;
           }
         //--- pass 2: experimental equality heuristic (explicit opt-in only)
         if(!found)
           {
            for(int i=n-1; i>=0; i--)
              {
               SLiquidityLevel lv;
               ZeroMemory(lv);
               if(!st.ctx.liquidity.Get(i,lv)) continue;
               if(!IsExperimentalEquality(lv)) continue;
               if(!SweepUsable(lv,since)) continue;
               experimentalSeen=true;
               if(!ExperimentalAllowed()) continue;
               hunt=lv; found=true; usedExperimental=true; break;
              }
           }
         if(!found)
           {
            if(experimentalSeen && !ExperimentalAllowed())
               return Fail(st,type,out,REJ_EXPERIMENTAL_EVIDENCE_ONLY,
                           "only equal-high/low (EXPERIMENTAL) liquidity was hunted; "
                           "refused as trade evidence (spec 2.3)");
            return Wait(st,type,out,REJ_NO_ENGINEERED_LIQUIDITY,
                        "no hunted CONFIRMED inducement liquidity");
           }

         //=== 3. required close beyond/through the level ============
         ENUM_TRADE_SIDE side=(hunt.bullishSweep ? SIDE_BUY : SIDE_SELL);
         bool closeOk=(side==SIDE_BUY) ? (hunt.sweepClose>hunt.price)
                                       : (hunt.sweepClose<hunt.price);
         if(!closeOk)
            return Wait(st,type,out,REJ_NO_LIQUIDITY_SWEEP,"close did not confirm beyond the hunted level");

         st.ctx.setups[SI].side=side;
         st.ctx.setups[SI].liquidityId=hunt.id;
         st.ctx.setups[SI].startTime=m_now;
         st.ctx.setups[SI].active=true;
         out.side=side;
         out.sweepConfirmed=true;
         out.liquidityId=hunt.id;
         if(sm.State()==STRAT_WAITING_FOR_PRICE) Transition(st,type,STRAT_IDLE,"re-arm","new hunt");
         Transition(st,type,STRAT_HTF_CONTEXT_READY,
                    (usedExperimental?"EXPERIMENTAL equality hunt":"confirmed inducement hunt"),
                    SMCLiquidityKindText(hunt.kind)+" @"+DoubleToString(hunt.price,st.setup.PriceDigits())+
                    " evidence="+SMCLiquidityEvidenceText(hunt.evidence));
         out.state=sm.State();
        }

      if(sm.State()==STRAT_HTF_CONTEXT_READY)
        {
         if(!Transition(st,type,STRAT_LIQUIDITY_CONFIRMED,"close confirmation","building entry zone"))
            return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"illegal transition");
         out.state=sm.State();
        }

      //=== 5+6. entry zone = qualifying wick range, target = swing ==
      if(sm.State()==STRAT_LIQUIDITY_CONFIRMED)
        {
         SLiquidityLevel hunt;
         ZeroMemory(hunt);
         if(!st.ctx.liquidity.GetById(st.ctx.setups[SI].liquidityId,hunt))
            return Fail(st,type,out,REJ_NO_LIQUIDITY_SWEEP,"hunted level lost");

         ENUM_TRADE_SIDE side=st.ctx.setups[SI].side;

         double swing=0; int swingIdx=-1;
         if(side==SIDE_BUY)
            CStrategyHelpers::LastSwingHighBefore(st.m1,st.n1,st.n1-1,swing,swingIdx);
         else
            CStrategyHelpers::LastSwingLowBefore(st.m1,st.n1,st.n1-1,swing,swingIdx);
         if(swing<=0.0)
            return Wait(st,type,out,REJ_NO_VALID_POI,"no swing target reference");

         double zoneLow=hunt.sweepExtreme;
         double zoneHigh=hunt.sweepExtreme;
         if(side==SIDE_BUY) { zoneLow=hunt.sweepExtreme; zoneHigh=hunt.price; }
         else               { zoneLow=hunt.price;        zoneHigh=hunt.sweepExtreme; }
         if(zoneHigh<zoneLow) { double t2=zoneHigh; zoneHigh=zoneLow; zoneLow=t2; }

         //--- LEAD-SPECIFIED PHASE 1 FIX (mirrors the applied Type 3 fix, P1-08
         //    plus the replay finding): the entry trigger is the CONFIRMING CLOSE on
         //    the bar that performed the hunt, with the wick range defining zone/stop.
         //    Two defects made this unreachable:
         //      (a) the old test demanded the close be INSIDE the wick zone, but a
         //          confirmed sweep closes back BEYOND the level (outside the zone);
         //      (b) liquidity is swept on the M15 series, so hunt.sweptTime is an M15
         //          bar-open time and can never equal an M1 bar-open time.
         //    The transition to ENTRY_CONFIRMATION is deferred until the trigger fires,
         //    so a miss stays re-evaluable instead of parking the machine in a state
         //    no later evaluation handles.
         if(st.n15<2)
            return Fail(st,type,out,REJ_HISTORY_NOT_READY,"M15 not ready for hunt confirmation");
         double lastClose=st.m1[st.n1-1].close;
         bool onConfirmBar=(hunt.sweptTime==st.m15[st.n15-1].time);  // latest CLOSED M15 bar
         bool closeBeyond=(side==SIDE_BUY) ? (lastClose>hunt.price)
                                           : (lastClose<hunt.price);
         if(!(onConfirmBar && closeBeyond))
            return Wait(st,type,out,REJ_RETEST_NOT_CONFIRMED,
                        "waiting for the confirming close on the hunt bar");

         if(sm.State()==STRAT_LIQUIDITY_CONFIRMED)
           {
            if(!Transition(st,type,STRAT_ENTRY_CONFIRMATION,"hunt confirmed by close",
                           "zone="+DoubleToString(zoneLow,st.setup.PriceDigits())+".."+
                           DoubleToString(zoneHigh,st.setup.PriceDigits())))
               return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"illegal transition");
            out.state=sm.State();
           }

         out.ready=true;
         out.type=ENTRY_TYPE_3;
         out.side=side;
         out.htfBias=st.ctx.analysis.externalBias;
         out.entryPrice=lastClose;
         out.stopPrice=(side==SIDE_BUY) ? zoneLow : zoneHigh;
         out.targetPrice=swing;
         out.poiId=0;
         out.obId=0;
         out.liquidityId=hunt.id;
         out.sweepConfirmed=true;
         out.chochConfirmed=(st.ctx.internal.Direction()==
                             (side==SIDE_BUY ? STRUCT_BULLISH : STRUCT_BEARISH));
         bool trailingOk=(m_stratCfg.TrailingTriggerR>0.0 && m_stratCfg.TrailingDistancePoints>0.0);
         out.note="Type3 hunt entry; tickVolumeRatio="+DoubleToString(vs.ratio,2)+
                  "; trailing="+(trailingOk?"ENABLED":"DISABLED (config invalid)");
         out.reject=REJ_NONE;
         Transition(st,type,STRAT_RISK_VALIDATION,"hunt entry ready",
                    "entry="+DoubleToString(out.entryPrice,st.setup.PriceDigits())+
                    " sl="+DoubleToString(out.stopPrice,st.setup.PriceDigits()));
         out.state=sm.State();
         return true;
        }

      out.state=sm.State();
      return false;
     }

   //+---------------------------------------------------------------+
   //| PORT of CType2Scaling::FindRecentEngineeredSweep                 |
   //+---------------------------------------------------------------+
   bool Type2FindRecentEngineeredSweep(CReplaySymbolState &st, const datetime since,
                                       SLiquidityLevel &outLevel, bool &usedExperimental,
                                       bool &experimentalSeen)
     {
      usedExperimental=false; experimentalSeen=false;
      int n=st.ctx.liquidity.Count();

      for(int i=n-1; i>=0; i--)
        {
         SLiquidityLevel lv;
         ZeroMemory(lv);
         if(!st.ctx.liquidity.Get(i,lv)) continue;
         if(!IsConfirmedInducement(lv)) continue;
         if(!SweepUsable(lv,since)) continue;
         outLevel=lv;
         return true;
        }
      for(int i=n-1; i>=0; i--)
        {
         SLiquidityLevel lv;
         ZeroMemory(lv);
         if(!st.ctx.liquidity.Get(i,lv)) continue;
         if(!IsExperimentalEquality(lv)) continue;
         if(!SweepUsable(lv,since)) continue;
         experimentalSeen=true;
         if(!ExperimentalAllowed()) continue;
         outLevel=lv;
         usedExperimental=true;
         return true;
        }
      return false;
     }

   //+---------------------------------------------------------------+
   //| PORT of CType2Scaling::Evaluate (scaling only)                   |
   //+---------------------------------------------------------------+
   bool EvalType2(CReplaySymbolState &st, SStrategySignal &out)
     {
      SMCInitSignal(out,ENTRY_TYPE_2);
      out.state=STRAT_IDLE;
      const ENUM_ENTRY_TYPE type=ENTRY_TYPE_2;
      if(!m_cfg.enableType2) return Fail(st,type,out,REJ_STRATEGY_DISABLED,"Type2 disabled");

      if(st.ctx.campaignId==0)
         return Fail(st,type,out,REJ_SCALING_BLOCKED,
                     "no active campaign on "+st.symbol+" (Type2 is scaling only)");
      if(st.ctx.campaignState==CAMP_SCALING_BLOCKED)
         return Fail(st,type,out,REJ_SCALING_BLOCKED,"campaign scaling blocked until target reached");
      if(!st.ctx.analysis.historyReady)
         return Fail(st,type,out,REJ_HISTORY_NOT_READY,"history not ready");

      CStrategyStateMachine *sm=st.ctx.StrategyMachine(type);
      if(sm==NULL) return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"no state machine");
      const int SI=1;

      if(sm.State()==STRAT_IDLE)
        {
         if(!Transition(st,type,STRAT_HTF_CONTEXT_READY,"campaign active","scaling engine armed"))
            return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"illegal transition from IDLE");
         out.state=sm.State();
        }

      if(sm.State()==STRAT_HTF_CONTEXT_READY || sm.State()==STRAT_WAITING_FOR_PRICE)
        {
         datetime since=m_now-(datetime)(60*60*24);
         if(m_stratCfg.ObExpiryBars>0)
            since=m_now-(datetime)(m_stratCfg.ObExpiryBars*::PeriodSeconds(m_cfg.setupTf));

         SLiquidityLevel lv;
         ZeroMemory(lv);
         bool usedExperimental=false, experimentalSeen=false;
         if(!Type2FindRecentEngineeredSweep(st,since,lv,usedExperimental,experimentalSeen))
           {
            if(experimentalSeen && !ExperimentalAllowed())
               return Fail(st,type,out,REJ_EXPERIMENTAL_EVIDENCE_ONLY,
                           "only equal-high/low (EXPERIMENTAL) liquidity was swept; "
                           "refused as trade evidence (spec 2.3)");
            st.ctx.setups[SI].barsSince++;
            if(m_stratCfg.SetupMaxAgeBars>0 &&
               st.ctx.setups[SI].barsSince>m_stratCfg.SetupMaxAgeBars)
              { ExpireStrategy(st,type,"no engineered sweep");
                return Fail(st,type,out,REJ_SETUP_EXPIRED,
                            "no engineered liquidity sweep in time"); }
            return Wait(st,type,out,REJ_NO_ENGINEERED_LIQUIDITY,
                        "no swept CONFIRMED inducement liquidity");
           }

         st.ctx.setups[SI].side=(lv.bullishSweep ? SIDE_BUY : SIDE_SELL);
         st.ctx.setups[SI].liquidityId=lv.id;
         st.ctx.setups[SI].startTime=m_now;
         if(sm.State()==STRAT_WAITING_FOR_PRICE) Transition(st,type,STRAT_IDLE,"re-arm","new engineered sweep");
         Transition(st,type,STRAT_HTF_CONTEXT_READY,
                    (usedExperimental?"EXPERIMENTAL equality sweep":"confirmed inducement sweep"),
                    SMCLiquidityKindText(lv.kind)+" @"+DoubleToString(lv.price,st.setup.PriceDigits())+
                    " evidence="+SMCLiquidityEvidenceText(lv.evidence));
         out.sweepConfirmed=true;
         out.state=sm.State();
        }

      if(sm.State()==STRAT_HTF_CONTEXT_READY)
        {
         if(!Transition(st,type,STRAT_LIQUIDITY_CONFIRMED,"sweep confirmed","scaling scan"))
            return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"illegal transition");
         out.state=sm.State();
        }

      if(sm.State()==STRAT_LIQUIDITY_CONFIRMED)
        {
         if(st.n1<30) return Fail(st,type,out,REJ_HISTORY_NOT_READY,"M1 not ready");
         out.chochConfirmed=(st.ctx.internal.Direction()==
                             (st.ctx.setups[SI].side==SIDE_BUY ? STRUCT_BULLISH : STRUCT_BEARISH));

         SOrderBlock ob;
         if(!CStrategyHelpers::FindPrecedingOrderBlock(st.m1,st.n1,st.n1-1,
                                                       st.ctx.setups[SI].side,8,ob))
            return Wait(st,type,out,REJ_OB_NOT_VALID,"no M1 OB for scaling");

         //--- PHASE 1 FIX (F5), synced from Type2Scaling.mqh: an order block must be
         //    a real, non-degenerate zone and must already show displacement.
         if(!(ob.high>ob.low) || ob.low<=0.0)
            return Fail(st,type,out,REJ_OB_NOT_VALID,"degenerate M1 OB zone for scaling");
         if(!ob.displacementConfirmed && ob.barIndex>=st.n1-1)
            return Wait(st,type,out,REJ_OB_NOT_VALID,"M1 OB has no displacement yet");

         ob.liquidityHunted=true;
         ob.htfBiasValid=true;
         ob.htfBiasAtCreation=st.ctx.analysis.externalBias;
         ob.fromM15=false;
         ob.linkedLiquidityId=st.ctx.setups[SI].liquidityId;
         SMCId obId=st.ctx.m1Blocks.Register(ob);
         if(obId==SMC_ID_NONE) return Fail(st,type,out,REJ_OB_NOT_VALID,"M1 OB registration failed");
         st.ctx.setups[SI].obId=obId;
         st.ctx.setups[SI].active=true;
         if(!Transition(st,type,STRAT_WAITING_FOR_RETEST,"M1 OB identified","ob="+CountText(obId)))
            return Fail(st,type,out,REJ_INVALID_CONFIGURATION,"illegal transition");
         out.state=sm.State();
        }

      if(sm.State()==STRAT_WAITING_FOR_RETEST)
        {
         if(st.n1<5) return Fail(st,type,out,REJ_HISTORY_NOT_READY,"M1 not ready");

         SOrderBlock ob;
         if(!st.ctx.m1Blocks.GetById(st.ctx.setups[SI].obId,ob))
            return Fail(st,type,out,REJ_OB_NOT_VALID,"M1 OB lost");
         if(!st.ctx.m1Blocks.IsFresh(st.ctx.setups[SI].obId))
           {
            out.obFresh=false;
            RejectStrategy(st,type,REJ_OB_ALREADY_MITIGATED,"OB state="+SMCObStateText(ob.state));
            return Fail(st,type,out,REJ_OB_ALREADY_MITIGATED,"M1 OB already mitigated");
           }
         out.obFresh=true;

         if(!CStrategyHelpers::OrderBlockRetested(st.m1,st.n1-1,ob,st.ctx.setups[SI].side))
            return Wait(st,type,out,REJ_RETEST_NOT_CONFIRMED,"waiting for M1 OB retest");

         out.ready=true;
         out.type=ENTRY_TYPE_2;
         out.side=st.ctx.setups[SI].side;
         out.htfBias=st.ctx.analysis.externalBias;
         out.entryPrice=st.m1[st.n1-1].close;
         out.stopPrice=CStrategyHelpers::StopForSide(out.side,ob.low,ob.high);
         out.targetPrice=0.0;
         out.obId=st.ctx.setups[SI].obId;
         out.liquidityId=st.ctx.setups[SI].liquidityId;
         out.sweepConfirmed=true;
         out.reject=REJ_NONE;
         out.note="Type2 scale-in candidate";
         Transition(st,type,STRAT_RISK_VALIDATION,"M1 OB retested",
                    "entry="+DoubleToString(out.entryPrice,st.setup.PriceDigits()));
         out.state=sm.State();
         return true;
        }

      out.state=sm.State();
      return false;
     }

   //+---------------------------------------------------------------+
   //| Replay-side approval gate (mirrors CExpertRuntime::HandleSignal  |
   //| for the parts that do not touch risk/broker state).             |
   //| No session gate, no recovery gate, no risk plan, no execution -  |
   //| replay is analysis only and documents those omissions.           |
   //+---------------------------------------------------------------+
   void HandleSignalPort(CReplaySymbolState &st, SStrategySignal &sig)
     {
      //--- 1) duplicate-signal gate (replay-local, deterministic)
      datetime barTime=(st.n15>0 ? st.m15[st.n15-1].time : m_now);
      string key=MakeDedupeKey(st.symbol,sig.type,sig.side,sig.structureId,sig.obId,barTime);
      if(DedupeContains(key))
        {
         sig.reject=REJ_DUPLICATE_SIGNAL;
         sig.note="signal key already processed";
         RecordRejection(st,sig,m_now);
         return;
        }

      //--- 2) campaign identity gate (Type 1/3 open campaigns; Type 2 scales)
      bool startsCampaign=(st.ctx.campaignId==0);
      if(!startsCampaign && sig.type==ENTRY_TYPE_1)
        {
         sig.reject=REJ_DUPLICATE_SIGNAL;
         sig.note="campaign already active on symbol";
         RecordRejection(st,sig,m_now);
         return;
        }

      //--- 3) approved: record the signal, then the (analysis-only) campaign
      m_nextSignalId++;
      RecordSignal(st,sig,DECISION_APPROVED,m_now);
      DedupeAdd(key);

      if(startsCampaign)
        {
         m_nextCampaignId++;
         st.ctx.campaignId=m_nextCampaignId;
         st.campaign.Init(st.ctx.campaignId,m_log);
         CampaignTransition(st,CAMP_INITIAL_ENTRY,
                            "analysis-only approval: no order was sent by replay");
        }
     }

   void EvaluateSymbol(CReplaySymbolState &st)
     {
      SStrategySignal sig;

      if(m_cfg.enableType1)
        {
         SMCInitSignal(sig,ENTRY_TYPE_1);
         if(EvalType1(st,sig))                  HandleSignalPort(st,sig);
         else if(sig.reject!=REJ_NONE && !sig.waiting) RecordRejection(st,sig,m_now);
        }
      if(m_cfg.enableType3)
        {
         SMCInitSignal(sig,ENTRY_TYPE_3);
         if(EvalType3(st,sig))                  HandleSignalPort(st,sig);
         else if(sig.reject!=REJ_NONE && !sig.waiting) RecordRejection(st,sig,m_now);
        }
      if(m_cfg.enableType2 && st.ctx.campaignId!=0)
        {
         SMCInitSignal(sig,ENTRY_TYPE_2);
         if(EvalType2(st,sig))                  HandleSignalPort(st,sig);
         else if(sig.reject!=REJ_NONE && !sig.waiting) RecordRejection(st,sig,m_now);
        }
     }

   //+---------------------------------------------------------------+
   //| Process one setup bar of one symbol at simulated time T.        |
   //+---------------------------------------------------------------+
   void ProcessSymbolBar(CReplaySymbolState &st, const int dataIndex, const datetime barTime)
     {
      //--- duplicate-bar protection: the same bar time is a no-op
      if(st.lastProcessedBarTime!=0 && barTime<=st.lastProcessedBarTime)
        {
         st.duplicateBars++;
         return;
        }
      st.lastProcessedBarTime=barTime;

      datetime T=barTime+(datetime)::PeriodSeconds(m_cfg.setupTf);
      m_now=T;

      //--- guarded visibility (closed candles only)
      st.setupGuard.SetWatermark(T);
      st.execGuard.SetWatermark(T);
      st.n15=st.setupGuard.ReadVisible(st.m15);
      st.n1 =st.execGuard.ReadVisible(st.m1);

      //--- derived higher timeframes (deterministic, complete buckets only)
      st.biasAgg.Update(st.m15,st.n15,T);
      st.biasAgg.Get(st.biasBars);
      st.nBias=st.biasAgg.Count();
      st.dailyAgg.Update(st.m15,st.n15,T);
      st.dailyAgg.Get(st.dailyBars);
      st.nDaily=st.dailyAgg.Count();

      bool historyReady=(st.n15>=m_cfg.minSetupBars && st.n1>=m_cfg.minExecBars);
      st.ctx.analysis.historyReady=historyReady;
      st.ctx.analysis.valid=historyReady;
      st.ctx.analysis.m15ClosedBars=st.n15;
      st.ctx.analysis.m1ClosedBars=st.n1;

      if(historyReady)
        {
         //--- structure: external (derived biasTf) + internal (setupTf), independent
         st.ctx.external.Update(st.biasBars,st.nBias);
         st.ctx.internal.Update(st.m15,st.n15);

         st.ctx.analysis.externalBias=st.ctx.external.Direction();
         st.ctx.analysis.internalBias=st.ctx.internal.Direction();
         st.ctx.analysis.barTime=st.m15[st.n15-1].time;
         st.ctx.analysis.lastClose=st.m15[st.n15-1].close;

         if(st.nDaily>0)
           {
            double dh=0,dl=0; datetime dd=0;
            if(CDailyLiquidity::PreviousDayExtremes(st.dailyBars,st.nDaily,dh,dl,dd))
              { st.ctx.analysis.dayHigh=dh; st.ctx.analysis.dayLow=dl; }
           }

         //--- liquidity map + per-bar state machine updates (same order as runtime)
         RefreshLiquidityPort(st);
         st.ctx.liquidity.UpdateOnBar(st.m15,st.n15-1);
         st.ctx.m15Blocks.UpdateOnBar(st.m15,st.n15-1);
        }

      //--- PHASE 1 FIX (mirrors CExpertRuntime::ProcessSymbol): the M1 order-block
      //    mitigation pass is consumed AFTER the strategy evaluations, because the
      //    retest bar IS the first wick touch: consuming it first marked the OB
      //    mitigated before Type 1/2 could evaluate the retest, which made approval
      //    structurally unreachable.
      //    Each closed M1 bar is consumed exactly ONCE, in chronological order: bars
      //    that closed before the current evaluation instant are consumed before it
      //    (as the live per-M1-bar passes would have), and the bar that closes
      //    exactly at this instant is consumed after the strategies.
      if(historyReady)
        {
         int m1Pre=st.n1-2;
         for(int i=st.m1Consumed+1; i<=m1Pre; i++)
            st.ctx.m1Blocks.UpdateOnBar(st.m1,i);
        }

      EvaluateSymbol(st);

      //--- consume the newest closed M1 bar after evaluation (see note above)
      if(historyReady && st.n1>0)
        {
         st.ctx.m1Blocks.UpdateOnBar(st.m1,st.n1-1);
         st.m1Consumed=st.n1-1;
        }

      //--- processed-bar journal (used by RP-001 to prove chronological order)
      int p=ArraySize(m_processedTimes);
      ArrayResize(m_processedTimes,p+1);
      ArrayResize(m_processedSymbols,p+1);
      m_processedTimes[p]=barTime;
      m_processedSymbols[p]=st.symbol;
      m_processedCount=p+1;
     }

   //+---------------------------------------------------------------+
   //| Load the two closed-bar series for one symbol.                  |
   //+---------------------------------------------------------------+
   bool LoadSymbolData(CReplaySymbolState &st, const string symbol, const int index, string &error)
     {
      error="";
      st.symbol=symbol;
      st.index=index;
      string dir=SMCReplayNormalizeDir(m_cfg.inputDir);
      string setupName=symbol+"_"+SMCReplayTimeframeText(m_cfg.setupTf)+".csv";
      string execName =symbol+"_"+SMCReplayTimeframeText(m_cfg.execTf)+".csv";
      string setupPath=(StringLen(dir)>0 ? dir+"\\" : "")+setupName;
      string execPath =(StringLen(dir)>0 ? dir+"\\" : "")+execName;

      bool ok=false;
      if(m_cfg.source==REPLAY_SOURCE_CSV_FILE)
        {
         ok=st.setup.LoadCsv(symbol,m_cfg.setupTf,setupPath,error);
         if(!ok) { error="REPLAY_DATA_INVALID: setup series: "+error; return false; }
         ok=st.exec.LoadCsv(symbol,m_cfg.execTf,execPath,error);
         if(!ok) { error="REPLAY_DATA_INVALID: execution series: "+error; return false; }
        }
      else
        {
         ok=st.setup.LoadTesterHistory(symbol,m_cfg.setupTf,m_cfg.from,m_cfg.to,error);
         if(!ok) { error="REPLAY_DATA_INVALID: setup series: "+error; return false; }
         ok=st.exec.LoadTesterHistory(symbol,m_cfg.execTf,m_cfg.from,m_cfg.to,error);
         if(!ok) { error="REPLAY_DATA_INVALID: execution series: "+error; return false; }
        }

      st.setupGuard.Bind(GetPointer(st.setup));
      st.execGuard.Bind(GetPointer(st.exec));
      st.setupGuard.SetWatermark(0);
      st.execGuard.SetWatermark(0);
      st.setupGuard.ResetCounters();
      st.execGuard.ResetCounters();

      //--- derived-timeframe aggregators (setupTf -> biasTf, setupTf -> D1)
      if(!st.biasAgg.Init(m_cfg.setupTf,m_cfg.biasTf))
        {
         error="REPLAY_CONFIG_INVALID: setupTf "+SMCReplayTimeframeText(m_cfg.setupTf)+
               " cannot be deterministically aggregated to biasTf "+
               SMCReplayTimeframeText(m_cfg.biasTf);
         return false;
        }
      if(!st.dailyAgg.Init(m_cfg.setupTf,PERIOD_D1))
        {
         error="REPLAY_CONFIG_INVALID: setupTf "+SMCReplayTimeframeText(m_cfg.setupTf)+
               " cannot be deterministically aggregated to D1";
         return false;
        }
      return true;
     }

   //+---------------------------------------------------------------+
   //| Build the simulated bar window and validate the warm-up depth.  |
   //+---------------------------------------------------------------+
   bool BuildWindow(CReplaySymbolState &st, string &error)
     {
      error="";
      int total=st.setup.Count();
      int period=::PeriodSeconds(m_cfg.setupTf);
      ArrayResize(st.barWindow,0);
      st.barWindowCount=0;
      st.nextBar=0;
      st.hasWindow=false;

      int firstIndex=-1;
      for(int i=0; i<total; i++)
        {
         MqlRates r;
         if(!st.setup.Bar(i,r)) break;
         if(m_cfg.from!=0 && r.time<m_cfg.from) continue;
         if(m_cfg.to!=0 && r.time>m_cfg.to) break;
         if(firstIndex<0) firstIndex=i;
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

      //--- warm-up: closed setup bars visible at the first simulated close
      MqlRates vis[];
      datetime firstT=st.setup.CloseTime(st.barWindow[0]);
      int nSetupWarm=st.setup.BarsClosedBefore(firstT+1,vis);
      if(nSetupWarm<m_cfg.minSetupBars)
        {
         error="REPLAY_HISTORY_SHORT: '"+st.symbol+"' "+SMCReplayTimeframeText(m_cfg.setupTf)+
               " has "+IntegerToString(nSetupWarm)+" closed bars before the first simulated bar, "+
               "need "+IntegerToString(m_cfg.minSetupBars);
         return false;
        }
      int nExecWarm=st.exec.BarsClosedBefore(firstT+1,vis);
      if(nExecWarm<m_cfg.minExecBars)
        {
         error="REPLAY_HISTORY_SHORT: '"+st.symbol+"' "+SMCReplayTimeframeText(m_cfg.execTf)+
               " has "+IntegerToString(nExecWarm)+" closed bars before the first simulated bar, "+
               "need "+IntegerToString(m_cfg.minExecBars);
         return false;
        }

      st.hasWindow=true;
      //--- sanity: period>0 (guards a corrupt timeframe)
      if(period<=0)
        {
         error="REPLAY_CONFIG_INVALID: setupTf has no period seconds";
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
         CReplaySymbolState *st=GetPointer(m_sym[s]);
         for(int b=0; b<st.barWindowCount; b++)
           {
            MqlRates r;
            if(!st.setup.Bar(st.barWindow[b],r)) continue;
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
   CReplayEngine()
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
      m_nextSignalId=0;
      m_nextCampaignId=0;
      m_processedCount=0;
      m_duplicateStepRejections=0;
      m_dedupeCount=0;
      m_now=0;
      SMCReplayConfigDefaults(m_cfg);
     }

   //--- configuration is retained for the exporter's summary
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

   int SetupBarCount(const int s) const
     { return (s>=0 && s<m_symbolCount) ? m_sym[s].setup.Count() : 0; }
   int ExecBarCount(const int s) const
     { return (s>=0 && s<m_symbolCount) ? m_sym[s].exec.Count() : 0; }
   datetime SetupFirstTime(const int s) const
     { return (s>=0 && s<m_symbolCount) ? m_sym[s].setup.FirstTime() : 0; }
   datetime SetupLastTime(const int s) const
     { return (s>=0 && s<m_symbolCount) ? m_sym[s].setup.LastTime() : 0; }
   datetime ExecFirstTime(const int s) const
     { return (s>=0 && s<m_symbolCount) ? m_sym[s].exec.FirstTime() : 0; }
   datetime ExecLastTime(const int s) const
     { return (s>=0 && s<m_symbolCount) ? m_sym[s].exec.LastTime() : 0; }
   int DuplicateStepRejections() const { return m_duplicateStepRejections; }
   int DuplicateBarRejections() const
     {
      int n=0;
      for(int s=0; s<m_symbolCount; s++) n+=m_sym[s].duplicateBars;
      return n;
     }
   int WindowBarCount(const int s) const
     { return (s>=0 && s<m_symbolCount) ? m_sym[s].barWindowCount : 0; }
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
     { return (s>=0 && s<m_symbolCount) ? m_sym[s].ctx.campaignId : 0;}

   //--- attempts to read a bar that had not closed at the simulated time
   int FutureAccessAttempts() const
     {
      int n=0;
      for(int s=0; s<m_symbolCount; s++) n+=m_sym[s].setupGuard.FutureAccessAttempts();
      for(int s=0; s<m_symbolCount; s++) n+=m_sym[s].execGuard.FutureAccessAttempts();
      return n;
     }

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
   int RejectionCount() const { return m_rejectionCount; }
   bool GetRejection(const int i, SSignalRecord &out) const
     {
      if(i<0 || i>=m_rejectionCount) return false;
      out=m_rejections[i];
      return true;
     }

   //+---------------------------------------------------------------+
   //| Init - validate the config, load the data, build the timeline.  |
   //| Fails closed with a precise reason; never partially initialises. |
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
      m_processedCount=0;
      m_duplicateStepRejections=0;
      m_dedupeCount=0;
      m_nextSignalId=0;
      m_nextCampaignId=0;
      m_lastStepIndex=0;
      m_now=0;

      string reason="";
      if(!SMCReplayConfigValidate(m_cfg,reason))
        {
         m_initError=reason;
         return false;
        }

      //--- strategy engineering configuration (replay uses it, never live execution)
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
      m_volumeConfigStatus=(m_volumeConfigValid ? "VALID"
                                                 : m_stratCfg.VolumeInvalidReason());

      //--- load + validate every symbol
      for(int i=0; i<m_cfg.symbolCount; i++)
        {
         string err="";
         if(!LoadSymbolData(m_sym[i],m_cfg.symbols[i],i,err))
           {
            m_initError="SYMBOL '"+(m_cfg.symbols[i])+"': "+err;
            return false;
           }
         if(!BuildWindow(m_sym[i],err))
           {
            m_initError="SYMBOL '"+(m_cfg.symbols[i])+"': "+err;
            return false;
           }
         m_symbolCount++;
        }

      //--- per-symbol contexts (analysis engines + state machines)
      for(int i=0; i<m_symbolCount; i++)
        {
         if(!m_sym[i].ctx.Init(m_sym[i].symbol,i,m_log))
           {
            m_initError="SYMBOL '"+m_sym[i].symbol+"': failed to initialise the symbol context";
            return false;
           }
         m_sym[i].campaign.Init(0,m_log);
         m_sym[i].ctx.campaignId=0;
         m_sym[i].ctx.campaignState=CAMP_NONE;
         m_sym[i].ctx.ClearAnalysis();
        }

      BuildTimeline();
      if(m_timelineCount<=0)
        {
         m_initError="REPLAY_DATA_INVALID: the merged symbol timeline is empty";
         return false;
        }

      m_inited=true;
      return true;
     }

   //+---------------------------------------------------------------+
   //| Advance exactly one merged setup bar.                           |
   //| Returns the number of NEW signals emitted by this step.          |
   //+---------------------------------------------------------------+
   int Step(int &nextBarIndex)
     {
      if(!m_inited) return 0;
      if(nextBarIndex<0) nextBarIndex=0;
      if(nextBarIndex<m_lastStepIndex)
        {
         //--- re-feeding an already processed bar is refused and reported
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
         CReplaySymbolState *st=GetPointer(m_sym[s]);
         if(!st.hasWindow) continue;
         if(st.nextBar>=st.barWindowCount) continue;
         int dataIndex=st.barWindow[st.nextBar];
         MqlRates r;
         if(!st.setup.Bar(dataIndex,r)) continue;
         if(r.time!=barTime) continue;              // this symbol has no bar at this time
         st.nextBar++;
         ProcessSymbolBar(*st,dataIndex,barTime);
        }

      nextBarIndex++;
      m_lastStepIndex=nextBarIndex;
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

   //--- compact, deterministic summary block (exporter appends fingerprints)
   string Summary() const
     {
      string s="";
      s += "# SMC REPLAY SUMMARY (analysis only - replay never sends an order)\n";
      s += "engine=SMC_ReplayEngine phase=1C version="+string(SMC_PROJECT_VERSION)+"\n";
      s += "config="+SMCReplayConfigDescribe(m_cfg)+"\n";
      s += "symbols="+IntegerToString(m_symbolCount)+"\n";
      s += "timelineBars="+IntegerToString(m_timelineCount)+"\n";
      s += "processedBars="+IntegerToString(m_processedCount)+"\n";
      s += "signalsApproved="+IntegerToString(m_signalCount)+"\n";
      s += "rejectionsRecorded="+IntegerToString(m_rejectionCount)+"\n";
      s += "stateTransitions="+IntegerToString(m_transitionCount)+"\n";
      s += "futureBarReadAttempts="+IntegerToString(FutureAccessAttempts())+"\n";
      s += "duplicateStepRejections="+IntegerToString(m_duplicateStepRejections)+"\n";
      s += "duplicateBarRejections="+IntegerToString(DuplicateBarRejections())+"\n";
      s += "volumeConfig="+m_volumeConfigStatus+"\n";
      s += "type3Mode="+string(m_cfg.requireVolumeConfig
                               ? "fail-closed: Type 3 rejects with VOLUME_CONFIGURATION_INVALID when the volume config is invalid"
                               : "disabled when the volume config is invalid")+"\n";
      for(int i=0; i<m_symbolCount; i++)
        {
         s += "data "+m_sym[i].symbol+" setup("+SMCReplayTimeframeText(m_cfg.setupTf)+")="+
              IntegerToString(m_sym[i].setup.Count())+" bars "+
              TimeToString(m_sym[i].setup.FirstTime(),TIME_DATE|TIME_MINUTES)+" .. "+
              TimeToString(m_sym[i].setup.LastTime(),TIME_DATE|TIME_MINUTES)+
              " source="+m_sym[i].setup.SourcePath()+"\n";
         s += "data "+m_sym[i].symbol+" exec("+SMCReplayTimeframeText(m_cfg.execTf)+")="+
              IntegerToString(m_sym[i].exec.Count())+" bars "+
              TimeToString(m_sym[i].exec.FirstTime(),TIME_DATE|TIME_MINUTES)+" .. "+
              TimeToString(m_sym[i].exec.LastTime(),TIME_DATE|TIME_MINUTES)+
              " source="+m_sym[i].exec.SourcePath()+"\n";
         s += "window "+m_sym[i].symbol+"="+IntegerToString(m_sym[i].barWindowCount)+" bars\n";
        }
      s += "note=replay evaluates the signal lifecycle only: no fills, no spread/slippage model "
           "beyond the CSV spread column, no position management, no profitability claim\n";
      return s;
     }
  };

#endif // SMC_REPLAY_ENGINE_MQH
//+------------------------------------------------------------------+
