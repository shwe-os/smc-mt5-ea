//+------------------------------------------------------------------+
//|                                             StrategyHelpers.mqh  |
//|  Shared mechanical helpers used by more than one entry strategy.  |
//|  All functions are pure over the bar arrays they are given.       |
//+------------------------------------------------------------------+
#ifndef SMC_STRATEGYHELPERS_MQH
#define SMC_STRATEGYHELPERS_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Strategies/SymbolContext.mqh>
#include <SMC/Zones/OrderBlockDetector.mqh>
#include <SMC/Structure/SwingDetector.mqh>

class CStrategyHelpers
  {
public:
   //--- highest high / lowest low over a closed-bar window [from..to]
   static bool WindowExtremes(const MqlRates &r[], const int total, const int from, const int to,
                              double &hi, double &lo)
     {
      if(total<=0 || from<0 || to<from || to>=total) return false;
      hi=r[from].high; lo=r[from].low;
      for(int i=from; i<=to; i++)
        {
         if(r[i].high>hi) hi=r[i].high;
         if(r[i].low<lo)  lo=r[i].low;
        }
      return true;
     }

   //--- the most recent confirmed swing low strictly before `beforeIdx`
   static bool LastSwingLowBefore(const MqlRates &r[], const int total, const int beforeIdx,
                                  double &price, int &atIdx)
     {
      price=0; atIdx=-1;
      if(total<=0) return false;
      SPivot pivots[];
      int n=CSwingDetector::Detect(r,total,pivots,2048,false);
      for(int i=n-1; i>=0; i--)
        {
         if(pivots[i].type!=PIVOT_LOW) continue;
         if(pivots[i].barIndex>=beforeIdx) continue;
         price=pivots[i].price;
         atIdx=pivots[i].barIndex;
         return true;
        }
      return false;
     }

   //--- the most recent confirmed swing high strictly before `beforeIdx`
   static bool LastSwingHighBefore(const MqlRates &r[], const int total, const int beforeIdx,
                                   double &price, int &atIdx)
     {
      price=0; atIdx=-1;
      if(total<=0) return false;
      SPivot pivots[];
      int n=CSwingDetector::Detect(r,total,pivots,2048,false);
      for(int i=n-1; i>=0; i--)
        {
         if(pivots[i].type!=PIVOT_HIGH) continue;
         if(pivots[i].barIndex>=beforeIdx) continue;
         price=pivots[i].price;
         atIdx=pivots[i].barIndex;
         return true;
        }
      return false;
     }

   //--- First valid breakout after `fromIdx`: a CLOSE beyond the level in `side` direction.
   static bool FindBreakoutClose(const MqlRates &r[], const int total, const int fromIdx,
                                 const int toIdx, const double level,
                                 const ENUM_TRADE_SIDE side, int &breakIdx)
     {
      breakIdx=-1;
      if(total<=0) return false;
      int a=MathMax(0,fromIdx);
      int b=MathMin(total-1,toIdx);
      for(int i=a; i<=b; i++)
        {
         if(side==SIDE_BUY && r[i].close>level) { breakIdx=i; return true; }
         if(side==SIDE_SELL && r[i].close<level){ breakIdx=i; return true; }
        }
      return false;
     }

   //--- Locate the order block that preceded a displacement/breakout.
   //    For SIDE_BUY the OB candle is the last bearish candle before `beforeIdx`.
   static bool FindPrecedingOrderBlock(const MqlRates &r[], const int total, const int beforeIdx,
                                       const ENUM_TRADE_SIDE side, const int maxLookback,
                                       SOrderBlock &out)
     {
      if(total<=0) return false;
      int start=MathMin(total-1,beforeIdx-1);
      int stop=MathMax(0,start-maxLookback);
      for(int i=start; i>=stop; i--)
        {
         bool bearish=(r[i].close<r[i].open);
         bool bullish=(r[i].close>r[i].open);
         if(side==SIDE_BUY  && !bearish) continue;
         if(side==SIDE_SELL && !bullish) continue;
         out.id=SMC_ID_NONE;
         out.side=side;
         out.time=r[i].time;
         out.barIndex=i;
         out.high=r[i].high;
         out.low=r[i].low;
         out.open=r[i].open;
         out.close=r[i].close;
         out.state=OB_CANDIDATE;
         out.displacementConfirmed=false;
         out.bosConfirmed=false;
         out.fvgConfirmed=false;
         out.liquidityHunted=false;
         out.htfBiasValid=false;
         out.linkedBosId=0; out.linkedFvgId=0; out.linkedLiquidityId=0;
         out.mitigatedTime=0; out.mitigationPrice=0; out.touchCount=0;
         out.volumeRatio=0; out.htfBiasAtCreation=STRUCT_UNKNOWN;
         out.fromM15=false;
         return true;
        }
      return false;
     }

   //--- Does a fair value gap exist in the displacement window after `obIdx`?
   static bool FindDisplacementFvg(const MqlRates &r[], const int total, const int obIdx,
                                   const int window, const bool bullish, SMCId &fvgId,
                                   double &upper, double &lower)
     {
      fvgId=0; upper=0; lower=0;
      if(total<=0) return false;
      int last=MathMin(total-1, obIdx+window);
      SFVG fvg;
      for(int i=obIdx+2; i<=last; i++)
        {
         if(!CFVGDetector::DetectAt(r,total,i,fvg)) continue;
         if(fvg.bullish!=bullish) continue;
         // must lie in the displacement direction (above OB high for bullish gap)
         if(bullish && fvg.lower < r[obIdx].high) continue;
         if(!bullish && fvg.upper > r[obIdx].low) continue;
         fvgId=fvg.id; upper=fvg.upper; lower=fvg.lower;
         return true;
        }
      return false;
     }

   //--- BOS evidence on the setup timeframe: a close beyond the last swing high/low
   static bool HasBosAfter(const MqlRates &r[], const int total, const int pivotBeforeIdx,
                           const int window, const ENUM_TRADE_SIDE side,
                           double &levelPrice, int &breakIdx)
     {
      levelPrice=0; breakIdx=-1;
      int pIdx=-1;
      if(side==SIDE_BUY)
        {
         if(!LastSwingHighBefore(r,total,pivotBeforeIdx,levelPrice,pIdx)) return false;
         return FindBreakoutClose(r,total,pivotBeforeIdx,MathMin(total-1,pivotBeforeIdx+window),
                                  levelPrice,side,breakIdx);
        }
      if(!LastSwingLowBefore(r,total,pivotBeforeIdx,levelPrice,pIdx)) return false;
      return FindBreakoutClose(r,total,pivotBeforeIdx,MathMin(total-1,pivotBeforeIdx+window),
                               levelPrice,side,breakIdx);
     }

   //--- Was a liquidity level of the OPPOSITE side swept before `beforeTime`?
   static bool LiquiditySweptBefore(CSymbolContext *ctx, const ENUM_TRADE_SIDE side,
                                    const datetime beforeTime, const datetime since,
                                    SLiquidityLevel &outLevel)
     {
      if(ctx==NULL) return false;
      int n=ctx.liquidity.Count();
      for(int i=n-1; i>=0; i--)
        {
         SLiquidityLevel lv;
         if(!ctx.liquidity.Get(i,lv)) continue;
         if(lv.state!=LIQ_STATE_SWEPT) continue;
         if(lv.sweptTime>beforeTime) continue;
         if(since>0 && lv.sweptTime<since) continue;
         // Buy setups need a bullish sweep (low taken out); sell needs bearish sweep.
         if(side==SIDE_BUY  && !lv.bullishSweep) continue;
         if(side==SIDE_SELL && !lv.bearishSweep) continue;
         outLevel=lv;
         return true;
        }
      return false;
     }

   //--- OB retest: price traded back into the zone and closed outside in direction.
   static bool OrderBlockRetested(const MqlRates &rates[], const int idx, const SOrderBlock &ob,
                                  const ENUM_TRADE_SIDE side)
     {
      if(idx<0) return false;
      const MqlRates b=rates[idx];
      if(side==SIDE_BUY)
        {
         // wick entered the zone, close back above the zone top
         bool entered=(b.low<=ob.high && b.high>=ob.low);
         return (entered && b.close>ob.high);
        }
      bool entered=(b.high>=ob.low && b.low<=ob.high);
      return (entered && b.close<ob.low);
     }

   //--- protective stop for a structural trade
   static double StopForSide(const ENUM_TRADE_SIDE side, const double zoneLow, const double zoneHigh)
     {
      return (side==SIDE_BUY) ? zoneLow : zoneHigh;
     }

   //+---------------------------------------------------------------+
   //| PHASE 3 (defect D2) - reference-side validation.                |
   //| A SELL must have its stop ABOVE and its target BELOW the entry;  |
   //| a BUY the opposite. Equality is not a valid side. These are pure |
   //| predicates so both live and replay use exactly the same rule.    |
   //+---------------------------------------------------------------+
   static bool TargetOnProfitSide(const ENUM_TRADE_SIDE side, const double entry, const double target)
     {
      if(entry<=0.0 || target<=0.0) return false;
      if(side==SIDE_BUY)  return (target>entry);
      if(side==SIDE_SELL) return (target<entry);
      return false;
     }

   static bool StopOnLossSide(const ENUM_TRADE_SIDE side, const double entry, const double stop)
     {
      if(entry<=0.0 || stop<=0.0) return false;
      if(side==SIDE_BUY)  return (stop<entry);
      if(side==SIDE_SELL) return (stop>entry);
      return false;
     }

   //+---------------------------------------------------------------+
   //| PHASE 3 (defect D1) - re-arm terminal strategy machines.        |
   //|                                                                 |
   //| Production only ever reset a strategy machine through            |
   //| CExpertRuntime::ReleaseCampaignBinding (campaign close), so a    |
   //| setup that expired/rejected while NO campaign was active left    |
   //| that strategy permanently in EXPIRED/REJECTED and the symbol was |
   //| never scanned again (Phase 2 finding D1).                        |
   //|                                                                 |
   //| CStrategyStateMachine already permits REJECTED/EXPIRED -> IDLE;  |
   //| this helper takes that edge and clears the per-strategy setup    |
   //| state so the next bar starts a clean scan. It does NOT change    |
   //| any detection rule, threshold or ordering.                       |
   //|                                                                 |
   //| Returns the number of machines re-armed.                         |
   //+---------------------------------------------------------------+
   static int ReArmTerminalStrategies(CSymbolContext *ctx, const string why)
     {
      if(ctx==NULL) return 0;
      //--- a live campaign does NOT block re-arming: after a gate rejection the
      //--- machine must return to IDLE so the scanner keeps looking (defect D6).
      int rearmed=0;
      for(int i=0; i<3; i++)
        {
         ENUM_ENTRY_TYPE type=(ENUM_ENTRY_TYPE)(i+1);
         CStrategyStateMachine *sm=ctx.StrategyMachine(type);
         if(sm==NULL) continue;
         ENUM_STRATEGY_STATE state=sm.State();
         if(state!=STRAT_EXPIRED && state!=STRAT_REJECTED) continue;
         sm.Reset(why);
         ctx.ResetSetupAt(i);
         rearmed++;
        }
      return rearmed;
     }
  };

#endif // SMC_STRATEGYHELPERS_MQH
//+------------------------------------------------------------------+
