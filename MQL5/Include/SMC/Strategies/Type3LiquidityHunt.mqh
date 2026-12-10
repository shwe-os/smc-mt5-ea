//+------------------------------------------------------------------+
//|                                          Type3LiquidityHunt.mqh |
//|  TYPE 3 — LIQUIDITY HUNT ENTRY (spec §2, §1.6).                   |
//|                                                                  |
//|  Sequence:                                                        |
//|   1. identify inducement or engineered liquidity                  |
//|   2. detect the liquidity hunt                                    |
//|   3. confirm the required candle close beyond/through the level   |
//|   4. evaluate the MT5 TICK VOLUME proxy                           |
//|   5. entry zone = the qualifying wick range                       |
//|   6. target = the relevant swing low/high                         |
//|   7. trailing only when its configuration is valid                |
//|                                                                  |
//|  VOLUME: MT5 tick volume is a PROXY for activity. It is NOT       |
//|  centralised exchange buy/sell volume and is never labelled as    |
//|  such anywhere in this project.                                   |
//|                                                                  |
//|  Until TickVolumeLookback / RelativeVolumeThreshold /             |
//|  MinimumVolumeSamples are explicitly configured, Type 3 rejects   |
//|  with VOLUME_CONFIGURATION_INVALID. There is deliberately NO       |
//|  built-in "reasonable" default threshold (spec §1.6).             |
//+------------------------------------------------------------------+
#ifndef SMC_TYPE3LIQUIDITYHUNT_MQH
#define SMC_TYPE3LIQUIDITYHUNT_MQH

#include <SMC/Strategies/IEntryStrategy.mqh>
#include <SMC/Strategies/StrategyHelpers.mqh>

class CType3LiquidityHunt : public IEntryStrategy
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

   //--- CONFIRMED inducement evidence (swing-based, spec §2.3)
   static bool IsConfirmedInducement(const SLiquidityLevel &lv)
     {
      bool isInducement=(lv.kind==LIQ_INDUCEMENT_HIGH || lv.kind==LIQ_INDUCEMENT_LOW);
      return isInducement && (lv.evidence==LIQ_EVIDENCE_CONFIRMED_SWING);
     }

   //--- EXPERIMENTAL equality heuristic (equal highs/lows within a tolerance)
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
      if(lv.sweptTime<since) return false;
      if(!lv.bullishSweep && !lv.bearishSweep) return false;
      return true;
     }

   //--- MT5 tick-volume proxy statistics (never "exchange volume") ---
   //  `current` is the last closed bar's tick volume; the average is taken over
   //  the `lookback` bars immediately BEFORE it.
   static bool ComputeVolumeStats(const MqlRates &m1[], const int total,
                                  const int lookback, const int minSamples,
                                  const ENUM_VOLUME_AVG_METHOD method,
                                  SVolumeStats &out)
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

      switch(method)
        {
         case VOL_AVG_EMA:
           {
            // seed with the SMA of the window, then apply EMA smoothing
            double ema=sum/counted;
            double alpha=2.0/(counted+1.0);
            for(int i=from; i<=to; i++)
               ema=alpha*(double)m1[i].tick_volume+(1.0-alpha)*ema;
            out.average=ema;
            break;
           }
         case VOL_AVG_MEDIAN:
           {
            double vals[];
            ArrayResize(vals,counted);
            for(int i=0; i<counted; i++) vals[i]=(double)m1[from+i].tick_volume;
            ArraySort(vals);   // MQL5 ArraySort sorts ascending in place
            int mid=counted/2;
            out.average=(counted%2==1) ? vals[mid] : (vals[mid-1]+vals[mid])/2.0;
            break;
           }
         default: // SMA
            out.average=sum/counted;
            break;
        }
      if(out.average>0.0) out.ratio=out.current/out.average;
      return true;
     }

public:
   CType3LiquidityHunt() { m_m1ScanBars=120; }
   virtual ~CType3LiquidityHunt() { }

   virtual void Init(CSMCConfig *cfg, CSMCLogger *log, const ENUM_ENTRY_TYPE type)
     {
      IEntryStrategy::Init(cfg,log,ENTRY_TYPE_3);
      m_m1ScanBars=120;
     }

   virtual bool Evaluate(CSymbolContext *ctx, const datetime now, SStrategySignal &out)
     {
      SMCInitSignal(out,ENTRY_TYPE_3);
      out.state=STRAT_IDLE;
      if(ctx==NULL) { out.reject=REJ_INVALID_CONFIGURATION; out.note="null context"; return false; }
      if(!m_enabled) { out.reject=REJ_STRATEGY_DISABLED; out.note="Type3 disabled"; return false; }

      //=== 4a. volume configuration gate (checked first: no silent defaults)
      if(m_cfg==NULL || !m_cfg.ValidateVolumeConfig())
        {
         string why=(m_cfg==NULL ? "no config" : m_cfg.VolumeInvalidReason());
         return Fail(ctx,out,REJ_VOLUME_CONFIGURATION_INVALID,why);
        }

      if(!ctx.analysis.historyReady)
         return Fail(ctx,out,REJ_HISTORY_NOT_READY,"history not ready: "+ctx.data.NotReadySlots());

      CStrategyStateMachine *sm=ctx.StrategyMachine(ENTRY_TYPE_3);
      if(sm==NULL) return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"no state machine");
      const int SI=2;   // Type 3 owns setups[2]

      MqlRates m1[];
      int n1=ctx.data.ClosedBars(TF_EXEC,m1);
      if(n1<MathMax(60,m_cfg.TickVolumeLookback+5))
         return Fail(ctx,out,REJ_HISTORY_NOT_READY,"M1 closed bars="+IntegerToString(n1));

      //=== 4b. tick volume proxy ===================================
      SVolumeStats vs;
      if(!ComputeVolumeStats(m1,n1,m_cfg.TickVolumeLookback,m_cfg.MinimumVolumeSamples,
                             m_cfg.VolumeAverageMethod,vs))
         return Fail(ctx,out,REJ_HISTORY_NOT_READY,"tick volume unavailable: "+vs.invalidReason);
      if(vs.ratio<m_cfg.RelativeVolumeThreshold)
         return Wait(ctx,out,REJ_VOLUME_BELOW_THRESHOLD,
                     "tickVolume ratio "+DoubleToString(vs.ratio,2)+" < threshold "+
                     DoubleToString(m_cfg.RelativeVolumeThreshold,2)+
                     " (proxy: MT5 tick volume, not exchange volume)");

      if(sm.State()==STRAT_IDLE)
        {
         if(!sm.Transition(STRAT_HTF_CONTEXT_READY,"volume proxy valid","ratio="+DoubleToString(vs.ratio,2)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition from IDLE");
         out.state=sm.State();
        }

      //=== 1+2. inducement / engineered liquidity hunted ============
      if(sm.State()==STRAT_HTF_CONTEXT_READY || sm.State()==STRAT_WAITING_FOR_PRICE)
        {
         int n=ctx.liquidity.Count();
         SLiquidityLevel hunt;
         ZeroMemory(hunt);
         bool found=false, usedExperimental=false, experimentalSeen=false;
         int scanFrom=MathMax(0,n1-m_m1ScanBars);
         datetime since=m1[scanFrom].time;

         // pass 1: confirmed swing-based inducement
         for(int i=n-1; i>=0; i--)
           {
            SLiquidityLevel lv;
            ZeroMemory(lv);
            if(!ctx.liquidity.Get(i,lv)) continue;
            if(!IsConfirmedInducement(lv)) continue;
            if(!SweepUsable(lv,since)) continue;
            hunt=lv; found=true; break;
           }
         // pass 2: experimental equality heuristic - only with an explicit opt-in
         if(!found)
           {
            for(int i=n-1; i>=0; i--)
              {
               SLiquidityLevel lv;
               ZeroMemory(lv);
               if(!ctx.liquidity.Get(i,lv)) continue;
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
               return Fail(ctx,out,REJ_EXPERIMENTAL_EVIDENCE_ONLY,
                           "only equal-high/low (EXPERIMENTAL) liquidity was hunted; "
                           "refused as trade evidence (spec 2.3)");
            return Wait(ctx,out,REJ_NO_ENGINEERED_LIQUIDITY,
                        "no hunted CONFIRMED inducement liquidity");
           }
         if(usedExperimental && m_log!=NULL)
            m_log.Warn("Type3",ctx.symbol+" hunt gated on EXPERIMENTAL equal-high/low evidence");

         //=== 3. required close beyond/through the level ============
         //     The sweep definition already guarantees the close came back through
         //     the level in the opposite direction; we additionally require that the
         //     close is beyond the level in the SETUP direction.
         ENUM_TRADE_SIDE side=(hunt.bullishSweep ? SIDE_BUY : SIDE_SELL);
         bool closeOk=(side==SIDE_BUY) ? (hunt.sweepClose>hunt.price)
                                       : (hunt.sweepClose<hunt.price);
         if(!closeOk)
            return Wait(ctx,out,REJ_NO_LIQUIDITY_SWEEP,"close did not confirm beyond the hunted level");

         ctx.setups[SI].side=side;
         ctx.setups[SI].liquidityId=hunt.id;
         ctx.setups[SI].startTime=now;
         ctx.setups[SI].active=true;
         out.side=side;
         out.sweepConfirmed=true;
         out.liquidityId=hunt.id;
         if(sm.State()==STRAT_WAITING_FOR_PRICE) sm.Transition(STRAT_IDLE,"re-arm","new hunt");
         sm.Transition(STRAT_HTF_CONTEXT_READY,
                       (usedExperimental?"EXPERIMENTAL equality hunt":"confirmed inducement hunt"),
                       SMCLiquidityKindText(hunt.kind)+" @"+DoubleToString(hunt.price,_Digits)+
                       " evidence="+SMCLiquidityEvidenceText(hunt.evidence));
         out.state=sm.State();
        }

      if(sm.State()==STRAT_HTF_CONTEXT_READY)
        {
         //--- PHASE 1 FIX: same illegal-jump defect as Type 2 — walk the legal path.
         if(!sm.Transition(STRAT_POI_IDENTIFIED,"hunt level identified",
                           "liq="+IntegerToString((long)ctx.setups[SI].liquidityId)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to POI_IDENTIFIED");
         if(!sm.Transition(STRAT_WAITING_FOR_PRICE,"waiting for the close confirmation",
                           "liq="+IntegerToString((long)ctx.setups[SI].liquidityId)))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to WAITING_FOR_PRICE");
         if(!sm.Transition(STRAT_LIQUIDITY_CONFIRMED,"close confirmation","building entry zone"))
            return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition to LIQUIDITY_CONFIRMED");
         out.state=sm.State();
        }

      //=== 5+6. entry zone = qualifying wick range, target = swing ===
      if(sm.State()==STRAT_LIQUIDITY_CONFIRMED)
        {
         SLiquidityLevel hunt;
         ZeroMemory(hunt);
         if(!ctx.liquidity.GetById(ctx.setups[SI].liquidityId,hunt))
            return Fail(ctx,out,REJ_NO_LIQUIDITY_SWEEP,"hunted level lost");

         ENUM_TRADE_SIDE side=ctx.setups[SI].side;

         // relevant swing on the opposite side is the strategy target reference
         double swing=0; int swingIdx=-1;
         if(side==SIDE_BUY)
            CStrategyHelpers::LastSwingHighBefore(m1,n1,n1-1,swing,swingIdx);
         else
            CStrategyHelpers::LastSwingLowBefore(m1,n1,n1-1,swing,swingIdx);
         if(swing<=0.0)
            return Wait(ctx,out,REJ_NO_VALID_POI,"no swing target reference");

         // the qualifying wick range of the hunt bar defines the entry zone
         double zoneLow=hunt.sweepExtreme;
         double zoneHigh=hunt.sweepExtreme;
         // hunt.sweepExtreme is the wick extreme; the opposite edge is the level itself
         if(side==SIDE_BUY) { zoneLow=hunt.sweepExtreme; zoneHigh=hunt.price; }
         else               { zoneLow=hunt.price;        zoneHigh=hunt.sweepExtreme; }
         if(zoneHigh<zoneLow) { double t=zoneHigh; zoneHigh=zoneLow; zoneLow=t; }

         //--- PHASE 1 FIX (P1-08 + replay finding): the entry trigger is the
         //    CONFIRMING CLOSE on the bar that performed the hunt, with the wick
         //    range defining the zone/stop.
         //    Two defects made this unreachable:
         //      (a) the old test demanded the close be INSIDE the wick zone, but a
         //          confirmed sweep closes back BEYOND the level (outside the zone);
         //      (b) liquidity is swept on the M15 series, so `hunt.sweptTime` is an
         //          M15 bar-open time and could never equal an M1 bar-open time.
         //    The transition to ENTRY_CONFIRMATION is also deferred until the trigger
         //    actually fires, otherwise a failed trigger parked the machine in a
         //    state no later evaluation handles (no retry).
         MqlRates m15[];
         int n15=ctx.data.ClosedBars(TF_SETUP,m15);
         if(n15<2) return Fail(ctx,out,REJ_HISTORY_NOT_READY,"M15 not ready for hunt confirmation");

         double lastClose=m1[n1-1].close;
         bool onConfirmBar=(hunt.sweptTime==m15[n15-1].time);   // hunt happened on the latest closed M15 bar
         bool closeBeyond=(side==SIDE_BUY) ? (lastClose>hunt.price)
                                           : (lastClose<hunt.price);
         if(!(onConfirmBar && closeBeyond))
           {
            //--- PHASE 3 FIX (defect D3): bounded wait (previously unbounded)
            ctx.setups[SI].barsSince++;
            if(m_cfg!=NULL && m_cfg.SetupMaxAgeBars>0 &&
               ctx.setups[SI].barsSince>m_cfg.SetupMaxAgeBars)
              { sm.Expire("no confirming close"); return Fail(ctx,out,REJ_SETUP_EXPIRED,
                                                              "no confirming close on the hunt bar in time"); }
            return Wait(ctx,out,REJ_RETEST_NOT_CONFIRMED,
                        "waiting for the confirming close on the hunt bar");
           }

         if(sm.State()==STRAT_LIQUIDITY_CONFIRMED)
           {
            if(!sm.Transition(STRAT_ENTRY_CONFIRMATION,"hunt confirmed by close",
                              "zone="+DoubleToString(zoneLow,5)+".."+DoubleToString(zoneHigh,5)))
               return Fail(ctx,out,REJ_INVALID_CONFIGURATION,"illegal transition");
            out.state=sm.State();
           }

         //--- PHASE 3 (defect D2) guards: the hunt target is the opposite swing
         //    and the stop is the wick extreme; both must sit on the correct side
         //    of the confirming close, otherwise the setup is refused.
         double entryRef3=lastClose;
         double stopRef3=(side==SIDE_BUY) ? zoneLow : zoneHigh;
         double targetRef3=swing;
         if(!CStrategyHelpers::StopOnLossSide(side,entryRef3,stopRef3))
           {
            sm.Reject(REJ_INVALID_STOP_LOSS,"hunt stop not on the loss side");
            return Fail(ctx,out,REJ_INVALID_STOP_LOSS,
                        "hunt stop is not on the loss side of the confirming close");
           }
         if(!CStrategyHelpers::TargetOnProfitSide(side,entryRef3,targetRef3))
           {
            sm.Reject(REJ_TARGET_REFERENCE_INVALID,"hunt swing target not on the profit side");
            return Fail(ctx,out,REJ_TARGET_REFERENCE_INVALID,
                        "hunt swing target is not on the profit side of the confirming close (defect D2 guard)");
           }

         out.ready=true;
         out.type=ENTRY_TYPE_3;
         out.side=side;
         out.htfBias=ctx.analysis.externalBias;
         out.entryPrice=entryRef3;
         out.stopPrice=stopRef3;
         out.targetPrice=targetRef3;
         out.poiId=0;
         out.obId=0;
         out.liquidityId=hunt.id;
         out.sweepConfirmed=true;
         out.chochConfirmed=(ctx.internal.Direction()==
                             (side==SIDE_BUY ? STRUCT_BULLISH : STRUCT_BEARISH));
         bool trailingOk=(m_cfg!=NULL && m_cfg.TrailingTriggerR>0.0 && m_cfg.TrailingDistancePoints>0.0);
         out.note="Type3 hunt entry; tickVolumeRatio="+DoubleToString(vs.ratio,2)+
                  "; trailing="+(trailingOk?"ENABLED":"DISABLED (config invalid)");
         out.reject=REJ_NONE;
         sm.Transition(STRAT_RISK_VALIDATION,"hunt entry ready","entry="+DoubleToString(out.entryPrice,_Digits)+
                       " sl="+DoubleToString(out.stopPrice,_Digits));
         out.state=sm.State();
         return true;
        }

      out.state=sm.State();
      return false;
     }
  };

#endif // SMC_TYPE3LIQUIDITYHUNT_MQH
//+------------------------------------------------------------------+
