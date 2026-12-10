//+------------------------------------------------------------------+
//|                                            Type1Conservative.mqh |
//|  TYPE 1 — CONSERVATIVE ENTRY (spec §2), exact mandated sequence:  |
//|                                                                  |
//|   1. valid M15 OB in HTF bias direction                          |
//|   2. price tests and reacts from the OB                          |
//|   3. switch to M1 execution analysis                             |
//|   4. BUY  requires a PREVIOUS LOW  sweep                         |
//|      SELL requires a PREVIOUS HIGH sweep   (spec §1.5, immutable) |
//|   5. first valid breakout                                        |
//|   6. identify the resulting M1 OB                                |
//|   7. wait for the OB retest                                      |
//|   8. validate risk (done by the risk engine, not here)            |
//|   9. execute                                                     |
//|                                                                  |
//|  The inducement sweep is OPTIONAL for Type 1. The previous-low /  |
//|  previous-high sweep is NOT optional and is never skipped.        |
//+------------------------------------------------------------------+
#ifndef SMC_TYPE1CONSERVATIVE_MQH
#define SMC_TYPE1CONSERVATIVE_MQH

#include <SMC/Strategies/IEntryStrategy.mqh>
#include <SMC/Strategies/StrategyHelpers.mqh>

class CType1Conservative : public IEntryStrategy
  {
private:
   int m_maxScanBars;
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

   //--- find a qualifying M15 order block in the bias direction
   bool FindSetupPoi(CSymbolContext *ctx, const ENUM_TRADE_SIDE side,
                     const ENUM_MARKET_STRUCTURE bias, SOrderBlock &outOb,
                     ENUM_REJECT_REASON &reason, string &note)
     {
      reason=REJ_NO_VALID_POI; note="";
      MqlRates r[];
      int n=ctx.data.ClosedBars(TF_SETUP, r);
      if(n<20) { reason=REJ_HISTORY_NOT_READY; note="M15 closed bars="+IntegerToString(n); return false; }

      datetime since=0;
      if(m_cfg!=NULL && m_cfg.ObExpiryBars>0)
        {
         int back=MathMin(m_cfg.ObExpiryBars, n-1);
         since=r[n-1-back].time;
        }

      int scan=MathMin(m_maxScanBars, n-5);
      bool sawLiquidity=false, sawBos=false, sawFvg=false;

      for(int idx=n-3; idx>=n-1-scan && idx>=2; idx--)
        {
         // candidate must be an opposite-direction candle for this side
         bool bear=(r[idx].close<r[idx].open);
         bool bull=(r[idx].close>r[idx].open);
         if(side==SIDE_BUY  && !bear) continue;
         if(side==SIDE_SELL && !bull) continue;

         // displacement must produce the required BOS
         double level=0; int brk=-1;
         if(!CStrategyHelpers::HasBosAfter(r,n,idx,4,side,level,brk)) continue;
         sawBos=true;

         // ... and an FVG in the displacement window
         SMCId fvgId=0; double fu=0, fl=0;
         if(!CStrategyHelpers::FindDisplacementFvg(r,n,idx,4,(side==SIDE_BUY),fvgId,fu,fl)) continue;
         sawFvg=true;

         // liquidity must have been hunted before the OB setup
         SLiquidityLevel lv;
         if(!CStrategyHelpers::LiquiditySweptBefore(ctx,side,r[idx].time,since,lv))
           { continue; }
         sawLiquidity=true;

         SOrderBlock ob;
         ob.id=SMC_ID_NONE; ob.side=side; ob.time=r[idx].time; ob.barIndex=idx;
         ob.high=r[idx].high; ob.low=r[idx].low;
         ob.open=r[idx].open; ob.close=r[idx].close;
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

         // register as fresh and open a POI
         SMCId obId=ctx.m15Blocks.Register(ob);
         if(obId==SMC_ID_NONE) { reason=REJ_OB_NOT_VALID; note="register failed"; return false; }
         if(!ctx.m15Blocks.GetById(obId,outOb))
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

public:
   CType1Conservative() { m_maxScanBars=40; m_m1ScanBars=120; }
   virtual ~CType1Conservative() { }

   virtual void Init(CSMCConfig *cfg, CSMCLogger *log, const ENUM_ENTRY_TYPE type)
     {
      IEntryStrategy::Init(cfg,log,ENTRY_TYPE_1);
      m_maxScanBars=40; m_m1ScanBars=120;
     }

   virtual bool Evaluate(CSymbolContext *ctx, const datetime now, SStrategySignal &out)
     {
      SMCInitSignal(out,ENTRY_TYPE_1);
      out.state=STRAT_IDLE;
      if(ctx==NULL) { out.reject=REJ_INVALID_CONFIGURATION; out.note="null context"; return false; }
      if(!m_enabled) { out.reject=REJ_STRATEGY_DISABLED; out.note="Type1 disabled"; return false; }

      CStrategyStateMachine *sm=ctx.StrategyMachine(ENTRY_TYPE_1);
      if(sm==NULL) { out.reject=REJ_INVALID_CONFIGURATION; out.note="no state machine"; return false; }

      if(!ctx.analysis.historyReady)
         return Fail(ctx,out,REJ_HISTORY_NOT_READY,"history not ready: "+ctx.data.NotReadySlots());

      const int SI=0;   // Type 1 owns setups[0]
      // (MQL5 cannot alias a struct array element by pointer; index directly.)

      //=== 1. HTF context ==========================================
      if(sm.State()==STRAT_IDLE)
        {
         ENUM_MARKET_STRUCTURE bias=ctx.analysis.externalBias;
         if(bias==STRUCT_UNKNOWN || bias==STRUCT_RANGING)
            return Fail(ctx,out,REJ_NO_HTF_BIAS,"H4 bias="+SMCStructureText(bias));

         ctx.setups[SI].side=(bias==STRUCT_BULLISH ? SIDE_BUY : SIDE_SELL);
         ctx.setups[SI].bias=bias;
         if(!sm.Transition(STRAT_HTF_CONTEXT_READY,"bias="+SMCStructureText(bias),
                           "side="+SMCSideText(ctx.setups[SI].side)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition from IDLE");
         out.state=sm.State();
        }

      //=== 2. POI identification (M15 OB in bias direction) ========
      if(sm.State()==STRAT_HTF_CONTEXT_READY)
        {
         SOrderBlock ob;
         ENUM_REJECT_REASON reason=REJ_NO_VALID_POI; string note="";
         if(!FindSetupPoi(ctx,ctx.setups[SI].side,ctx.setups[SI].bias,ob,reason,note))
           {
            // A missing setup is a normal waiting condition, not a hard failure.
            return Wait(ctx,out,reason,note);
           }
         //--- PHASE 4 FIX (D11): a refused POI registration used to leave the
         //    machine parked in WAITING_FOR_PRICE with poiId=0, which then failed
         //    every later evaluation with "POI vanished" (observed: 331,651
         //    rejections and no campaign for five months). The failure is now
         //    terminal, so the D1 re-arm rule can restart the scan.
         SMCId poiId=ctx.pois.Register(ob, TF_SETUP, ctx.setups[SI].bias);
         if(poiId==SMC_ID_NONE)
           {
            sm.Reject(REJ_OB_NOT_VALID,"POI store full");
            return Fail(ctx,out,REJ_OB_NOT_VALID,"POI store full - no POI registered");
           }
         ctx.setups[SI].poiId=poiId;
         ctx.setups[SI].obId=ob.id;
         ctx.setups[SI].structureId=ob.linkedBosId;
         ctx.setups[SI].active=true;
         ctx.setups[SI].startTime=now;
         ctx.setups[SI].barsSince=0;
         ctx.activePoiId=ctx.setups[SI].poiId;
         if(!sm.Transition(STRAT_POI_IDENTIFIED,"valid M15 OB fresh","poi="+IntegerToString((long)ctx.setups[SI].poiId)+
                           " ob="+IntegerToString((long)ob.id)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to POI_IDENTIFIED");
         out.state=sm.State();
         out.poiId=ctx.setups[SI].poiId; out.obId=ob.id; out.htfBias=ctx.setups[SI].bias; out.side=ctx.setups[SI].side;
        }

      //=== 3. Wait for price to test & react from the POI ==========
      if(sm.State()==STRAT_POI_IDENTIFIED)
        {
         sm.Transition(STRAT_WAITING_FOR_PRICE,"POI active","waiting for reaction");
         out.state=sm.State();
        }

      if(sm.State()==STRAT_WAITING_FOR_PRICE)
        {
         SPOI poi;
         if(!ctx.pois.GetById(ctx.setups[SI].poiId,poi))
           {
            //--- PHASE 4 FIX (D11): a vanished POI is a terminal setup failure
            //    (the store was pruned or saturated); expire so the re-arm rule
            //    can start a fresh scan instead of logging the same failure every
            //    bar forever.
            sm.Expire("POI vanished");
            return Fail(ctx,out,REJ_SETUP_EXPIRED,"POI no longer available (store pruned/saturated)");
           }

         MqlRates r15[];
         int n15=ctx.data.ClosedBars(TF_SETUP,r15);
         if(n15<5) return Fail(ctx,out,REJ_HISTORY_NOT_READY,"M15 too short");

         // Has price tested and reacted from the POI? (once)
         if(!ctx.setups[SI].active || ctx.setups[SI].stage==0)
           {
            bool reacted=false;
            for(int i=MathMax(0,n15-6); i<n15; i++)
               if(CPOIManager::TestedAndReacted(r15,i,poi,ctx.setups[SI].side)) { reacted=true; break; }
            if(reacted) { ctx.setups[SI].stage=1; ctx.setups[SI].barsSince=0; }
           }
         if(ctx.setups[SI].stage==0)
           {
            ctx.setups[SI].barsSince++;
            if(m_cfg!=NULL && ctx.setups[SI].barsSince>m_cfg.SetupMaxAgeBars)
              { sm.Expire("POI never tested"); return Fail(ctx,out,REJ_SETUP_EXPIRED,"POI not tested in time"); }
            return Wait(ctx,out,REJ_NO_VALID_POI,"waiting for POI test/reaction");
           }

         //=== 4. M1 execution: the MANDATORY previous low/high sweep ==
         MqlRates m1[];
         int n1=ctx.data.ClosedBars(TF_EXEC,m1);
         if(n1<30) return Fail(ctx,out,REJ_HISTORY_NOT_READY,"M1 closed bars="+IntegerToString(n1));

         double prevLevel=0; int prevIdx=-1;
         bool found=false;
         if(ctx.setups[SI].side==SIDE_BUY)
            found=CStrategyHelpers::LastSwingLowBefore(m1,n1,n1-1,prevLevel,prevIdx);
         else
            found=CStrategyHelpers::LastSwingHighBefore(m1,n1,n1-1,prevLevel,prevIdx);

         if(!found)
           {
            ctx.setups[SI].barsSince++;
            if(m_cfg!=NULL && m_cfg.SetupMaxAgeBars>0 &&
               ctx.setups[SI].barsSince>m_cfg.SetupMaxAgeBars)
              { sm.Expire("no previous swing"); return Fail(ctx,out,REJ_SETUP_EXPIRED,
                                                           "no previous swing to sweep in time"); }
            return Wait(ctx,out,REJ_NO_LIQUIDITY_SWEEP,"no previous swing to sweep");
           }

         //--- PHASE 1 FIX (F2): the sweep bar MUST be able to reference a pivot
         //    that already existed. A pivot at `prevIdx` is only CONFIRMED once
         //    PIVOT_RIGHT_BARS candles have closed, so the earliest bar that can
         //    legitimately "sweep" it is prevIdx + PIVOT_RIGHT_BARS + 1.
         //    The window is additionally bounded by the setup age so an ancient
         //    sweep cannot be reused for a current setup.
         SSweepResult sweepRes;
         int firstValid=prevIdx+PIVOT_RIGHT_BARS+1;
         int maxAge=(m_cfg!=NULL && m_cfg.SetupMaxAgeBars>0) ? m_cfg.SetupMaxAgeBars : m_m1ScanBars;
         int fromIdx=MathMax(firstValid, MathMax(0,n1-maxAge));
         if(fromIdx>n1-1)
            return Wait(ctx,out,REJ_NO_LIQUIDITY_SWEEP,
                        "previous swing confirmed too recently to have been swept yet");
         bool swept=CLiquiditySweepDetector::ScanForSweep(m1,n1,fromIdx,n1-1,prevLevel,ctx.setups[SI].side,sweepRes);
         out.sweepConfirmed=swept;
         if(!swept)
           {
            ctx.setups[SI].barsSince++;
            if(m_cfg!=NULL && ctx.setups[SI].barsSince>m_cfg.SetupMaxAgeBars)
              { sm.Expire("no sweep"); return Fail(ctx,out,REJ_SETUP_EXPIRED,"no previous low/high sweep in time"); }
            return Wait(ctx,out,REJ_NO_LIQUIDITY_SWEEP,
                        string("waiting for previous ")+
                        (ctx.setups[SI].side==SIDE_BUY ? "LOW":"HIGH")+" sweep");
           }
         ctx.lastSweep=sweepRes;
         ctx.setups[SI].sweepIdx=sweepRes.barIndex;
         ctx.setups[SI].liquidityId=0;
         ctx.setups[SI].barsSince=0;
         if(!sm.Transition(STRAT_LIQUIDITY_CONFIRMED,"previous "+(ctx.setups[SI].side==SIDE_BUY?"low":"high")+" sweep",
                           "sweep@"+TimeToString(sweepRes.time,TIME_DATE|TIME_MINUTES)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to LIQUIDITY_CONFIRMED");
         out.state=sm.State();
         out.liquidityId=ctx.setups[SI].liquidityId;
        }

      //=== 5. First valid breakout =================================
      if(sm.State()==STRAT_LIQUIDITY_CONFIRMED)
        {
         MqlRates m1[];
         int n1=ctx.data.ClosedBars(TF_EXEC,m1);
         if(n1<10) return Fail(ctx,out,REJ_HISTORY_NOT_READY,"M1 not ready");

         double refLevel=0; int refIdx=-1;
         bool ok=false;
         if(ctx.setups[SI].side==SIDE_BUY) ok=CStrategyHelpers::LastSwingHighBefore(m1,n1,n1-1,refLevel,refIdx);
         else                   ok=CStrategyHelpers::LastSwingLowBefore(m1,n1,n1-1,refLevel,refIdx);

         if(!ok) return Wait(ctx,out,REJ_BREAKOUT_NOT_CONFIRMED,"no breakout reference level");

         int brk=-1;
         int from=MathMax(0,ctx.setups[SI].sweepIdx>=0 ? ctx.setups[SI].sweepIdx : n1-m_m1ScanBars);
         if(!CStrategyHelpers::FindBreakoutClose(m1,n1,from,n1-1,refLevel,ctx.setups[SI].side,brk))
           {
            ctx.setups[SI].barsSince++;
            if(m_cfg!=NULL && ctx.setups[SI].barsSince>m_cfg.SetupMaxAgeBars)
              { sm.Expire("no breakout"); return Fail(ctx,out,REJ_SETUP_EXPIRED,"no breakout in time"); }
            return Wait(ctx,out,REJ_BREAKOUT_NOT_CONFIRMED,"waiting for first closed breakout");
           }
         out.bosConfirmed=true;
         ctx.setups[SI].breakIdx=brk;
         ctx.setups[SI].barsSince=0;
         if(!sm.Transition(STRAT_ENTRY_CONFIRMATION,"breakout close@"+TimeToString(m1[brk].time,TIME_DATE|TIME_MINUTES),
                           "break level="+DoubleToString(refLevel,_Digits)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to ENTRY_CONFIRMATION");
         out.state=sm.State();
        }

      //=== 6. Identify the resulting M1 OB =========================
      if(sm.State()==STRAT_ENTRY_CONFIRMATION)
        {
         MqlRates m1[];
         int n1=ctx.data.ClosedBars(TF_EXEC,m1);
         SOrderBlock m1ob;
         if(!CStrategyHelpers::FindPrecedingOrderBlock(m1,n1,ctx.setups[SI].breakIdx,ctx.setups[SI].side,6,m1ob))
           {
            //--- PHASE 3 FIX (defect D3): this wait had NO counter, so a symbol
            //    whose breakout has no preceding OB parked the machine here for
            //    the rest of the session, re-evaluating every bar forever.
            ctx.setups[SI].barsSince++;
            if(m_cfg!=NULL && m_cfg.SetupMaxAgeBars>0 &&
               ctx.setups[SI].barsSince>m_cfg.SetupMaxAgeBars)
              { sm.Expire("no M1 OB for the breakout"); return Fail(ctx,out,REJ_SETUP_EXPIRED,
                                                                    "no M1 OB before the breakout in time"); }
            return Wait(ctx,out,REJ_OB_NOT_VALID,"no M1 OB before the breakout");
           }

         m1ob.displacementConfirmed=true;
         m1ob.bosConfirmed=true;
         m1ob.liquidityHunted=true;
         m1ob.htfBiasValid=true;
         m1ob.htfBiasAtCreation=ctx.setups[SI].bias;
         m1ob.fromM15=false;
         m1ob.linkedLiquidityId=ctx.setups[SI].liquidityId;

         SMCId obId=ctx.m1Blocks.Register(m1ob);
         if(obId==SMC_ID_NONE) return Fail(ctx,out,REJ_OB_NOT_VALID,"M1 OB registration failed");
         ctx.setups[SI].obId=obId;
         ctx.activeM1ObId=obId;
         ctx.setups[SI].barsSince=0;
         if(!sm.Transition(STRAT_WAITING_FOR_RETEST,"M1 OB identified",
                           "ob="+IntegerToString((long)obId)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to WAITING_FOR_RETEST");
         out.state=sm.State();
        }

      //=== 7. Wait for the OB retest ===============================
      if(sm.State()==STRAT_WAITING_FOR_RETEST)
        {
         MqlRates m1[];
         int n1=ctx.data.ClosedBars(TF_EXEC,m1);
         if(n1<5) return Fail(ctx,out,REJ_HISTORY_NOT_READY,"M1 not ready");

         SOrderBlock ob;
         if(!ctx.m1Blocks.GetById(ctx.setups[SI].obId,ob))
            return Fail(ctx,out,REJ_OB_NOT_VALID,"M1 OB lost");

         // freshness: a mitigated OB must never be used (spec §1.4)
         if(!ctx.m1Blocks.IsFresh(ctx.setups[SI].obId))
           {
            out.obFresh=false;
            sm.Reject(REJ_OB_ALREADY_MITIGATED,"OB state="+SMCObStateText(ob.state));
            return Fail(ctx,out,REJ_OB_ALREADY_MITIGATED,"M1 OB already mitigated");
           }
         out.obFresh=true;

         ctx.setups[SI].barsSince++;
         if(m_cfg!=NULL && ctx.setups[SI].barsSince>m_cfg.MaxBarsForRetest)
           { sm.Expire("retest window exceeded"); return Fail(ctx,out,REJ_SETUP_EXPIRED,"M1 OB not retested in time"); }

         // consume bars for mitigation tracking before testing the retest
         if(!CStrategyHelpers::OrderBlockRetested(m1,n1-1,ob,ctx.setups[SI].side))
            return Wait(ctx,out,REJ_RETEST_NOT_CONFIRMED,"waiting for M1 OB retest");

         //=== retest confirmed -> risk validation stage ============
         //--- PHASE 3 FIX (defect D2): the strategy must never emit a target or
         //    stop that sits on the wrong side of its own entry. Type 1's target
         //    is the structural POI far edge; when price has already left the POI
         //    before the M1 retest that edge can be on the LOSS side (observed on
         //    real data: SELL entry 4121.576 with target 4173.68). The target is
         //    now resolved to a structural level on the PROFIT side, and the setup
         //    is REFUSED (not "repaired") when no such level exists.
         double entryRef=m1[n1-1].close;
         double stopRef=CStrategyHelpers::StopForSide(ctx.setups[SI].side,ob.low,ob.high);
         double targetRef=ComputeTarget(ctx,SI,entryRef);
         if(!CStrategyHelpers::StopOnLossSide(ctx.setups[SI].side,entryRef,stopRef))
           {
            sm.Reject(REJ_INVALID_STOP_LOSS,"stop not on the loss side");
            return Fail(ctx,out,REJ_INVALID_STOP_LOSS,
                        "M1 OB stop is not on the loss side of the entry");
           }
         if(!CStrategyHelpers::TargetOnProfitSide(ctx.setups[SI].side,entryRef,targetRef))
           {
            sm.Reject(REJ_TARGET_REFERENCE_INVALID,"no structural target on the profit side");
            return Fail(ctx,out,REJ_TARGET_REFERENCE_INVALID,
                        "no structural target on the profit side of the entry (defect D2 guard)");
           }

         out.ready=true;
         out.waiting=false;
         out.type=ENTRY_TYPE_1;
         out.side=ctx.setups[SI].side;
         out.htfBias=ctx.setups[SI].bias;
         out.entryPrice=entryRef;
         out.stopPrice=stopRef;
         out.targetPrice=targetRef;
         out.poiId=ctx.setups[SI].poiId;
         out.obId=ctx.setups[SI].obId;
         out.liquidityId=ctx.setups[SI].liquidityId;
         out.structureId=ctx.setups[SI].structureId;
         out.sweepConfirmed=true;
         out.bosConfirmed=true;
         out.fvgValid=true;
         out.reject=REJ_NONE;
         out.note="Type1 sequence complete";
         sm.Transition(STRAT_RISK_VALIDATION,"M1 OB retested","entry="+DoubleToString(out.entryPrice,_Digits)+
                       " sl="+DoubleToString(out.stopPrice,_Digits));
         out.state=sm.State();
         return true;
        }

      out.state=sm.State();
      return false;
     }

   //--- Structural target for the trade (PHASE 3, defect D2).
   //    1) the POI far edge, but ONLY when it is on the profit side of the entry;
   //    2) otherwise the nearest unbroken internal-structure level on the profit
   //       side (a real, already-detected level - nothing is invented);
   //    3) otherwise the NEAREST unswept liquidity level on the profit side
   //       (previous day/session extreme, swing or inducement level);
   //    4) otherwise 0.0, which the caller turns into
   //       REJ_TARGET_REFERENCE_INVALID (no defensible structural target exists).
   double ComputeTarget(CSymbolContext *ctx, const int SI, const double entry)
     {
      const ENUM_TRADE_SIDE side=ctx.setups[SI].side;
      SPOI poi;
      if(ctx.pois.GetById(ctx.setups[SI].poiId,poi))
        {
         double poiEdge=(side==SIDE_BUY) ? poi.upper : poi.lower;
         if(CStrategyHelpers::TargetOnProfitSide(side,entry,poiEdge)) return poiEdge;
        }
      double level=0.0;
      SMCId levelId=0;
      bool found=(side==SIDE_BUY) ? ctx.internal.NearestUnbrokenHigh(level,levelId)
                                  : ctx.internal.NearestUnbrokenLow(level,levelId);
      if(found && CStrategyHelpers::TargetOnProfitSide(side,entry,level)) return level;

      //--- 3) nearest unswept liquidity level on the profit side
      double best=0.0;
      for(int i=0; i<ctx.liquidity.Count(); i++)
        {
         SLiquidityLevel lv;
         if(!ctx.liquidity.Get(i,lv)) continue;
         if(lv.state==LIQ_STATE_SWEPT || lv.state==LIQ_STATE_INVALIDATED) continue;
         if(lv.price<=0.0) continue;
         if(!CStrategyHelpers::TargetOnProfitSide(side,entry,lv.price)) continue;
         if(best==0.0 || MathAbs(lv.price-entry)<MathAbs(best-entry)) best=lv.price;
        }
      if(best>0.0) return best;
      return 0.0;
     }
  };

#endif // SMC_TYPE1CONSERVATIVE_MQH
//+------------------------------------------------------------------+
