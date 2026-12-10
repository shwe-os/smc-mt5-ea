//+------------------------------------------------------------------+
//|                                            AnalysisPipeline.mqh  |
//|  PHASE 2 - single source of truth for the per-bar analysis        |
//|  pipeline that both the LIVE runtime and the HISTORICAL REPLAY    |
//|  engine must execute identically:                                 |
//|                                                                   |
//|    * liquidity map refresh (previous-day extremes, confirmed       |
//|      setup-TF swings, the EXPERIMENTAL equality heuristic - only  |
//|      when explicitly opted in - and inducement levels)            |
//|                                                                   |
//|  Why this file exists: the replay engine evaluates the PRODUCTION  |
//|  strategy classes, so the analysis inputs it feeds them must be    |
//|  built by the SAME code the live runtime uses. A duplicated copy   |
//|  is exactly the drift Phase 1 suffered from; this helper removes   |
//|  it. The live runtime and the replay engine both call it.          |
//|                                                                   |
//|  The only caller-supplied difference is the price `point`: the live |
//|  runtime reads it from the broker symbol, the replay from the      |
//|  CSV price precision. That is the documented, unavoidable datum    |
//|  difference between a broker universe and an offline file universe.|
//+------------------------------------------------------------------+
#ifndef SMC_ANALYSISPIPELINE_MQH
#define SMC_ANALYSISPIPELINE_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Strategies/SymbolContext.mqh>
#include <SMC/Liquidity/DailyLiquidity.mqh>
#include <SMC/Structure/InducementDetector.mqh>
#include <SMC/Structure/SwingDetector.mqh>

class CAnalysisPipeline
  {
public:
   //+---------------------------------------------------------------+
   //| Add a liquidity level unless an equivalent one is already known|
   //+---------------------------------------------------------------+
   static void AddLiquidityIfNew(CSymbolContext *ctx, const ENUM_LIQUIDITY_KIND kind,
                                 const double price, const datetime t,
                                 const ENUM_TRADE_SIDE side, const double point)
     {
      if(ctx==NULL || price<=0.0) return;
      int n=ctx.liquidity.Count();
      double p=point;
      if(p<=0.0) p=0.00001;
      for(int i=n-1; i>=0; i--)
        {
         SLiquidityLevel lv;
         if(!ctx.liquidity.Get(i,lv)) continue;
         if(lv.kind!=kind) continue;
         if(MathAbs(lv.price-price)<p*0.5) return;   // already known
        }
      ctx.liquidity.AddLevel(kind,price,t,side);
     }

   //+---------------------------------------------------------------+
   //| Refresh the liquidity map for one symbol from closed bars.     |
   //| nD1/d1 may be 0/NULL when no daily series is available.        |
   //+---------------------------------------------------------------+
   static void RefreshLiquidity(CSymbolContext *ctx, const CSMCConfig &cfg,
                                const int n15, const MqlRates &m15[],
                                const int nD1, const MqlRates &d1[],
                                const double point, const datetime now)
     {
      if(ctx==NULL || n15<10) return;

      //--- PHASE 3 FIX (defect D7): capacity hygiene BEFORE refilling the map.
      //    The stores are hard-capacity arrays with no eviction, so without this
      //    they saturate and the strategy stops seeing new liquidity / OBs / POIs
      //    (observed on real data: the map filled and no setup was found for the
      //    rest of a six-month run). The strategy never reads entries older than
      //    its own ObExpiryBars horizon, so pruning beyond that horizon cannot
      //    change a decision.
      if(cfg.ObExpiryBars>0 && now>0)
        {
         const int setupPeriod=(int)PeriodSeconds(TF_SETUP);
         const int horizon=cfg.ObExpiryBars*setupPeriod;
         ctx.liquidity.PruneStale(now,horizon);
         ctx.m15Blocks.PruneOld(now,horizon);
         ctx.m1Blocks.PruneOld(now,horizon);
         ctx.pois.PruneOld(now,horizon);
        }

      //--- 1) previous completed day high/low
      double ph=0, pl=0; datetime dt=0;
      if(nD1>0 && CDailyLiquidity::PreviousDayExtremes(d1,nD1,ph,pl,dt))
        {
         AddLiquidityIfNew(ctx,LIQ_DAILY_HIGH,ph,dt,SIDE_SELL,point);
         AddLiquidityIfNew(ctx,LIQ_DAILY_LOW, pl,dt,SIDE_BUY, point);
        }

      //--- 2) recent confirmed setup-TF swing highs/lows (session independent)
      SPivot pivots[];
      int np=CSwingDetector::Detect(m15,n15,pivots,256,false);
      int added=0;
      for(int i=np-1; i>=0 && added<8; i--)
        {
         if(pivots[i].type==PIVOT_HIGH)
            AddLiquidityIfNew(ctx,LIQ_SWING_HIGH,pivots[i].price,pivots[i].time,SIDE_SELL,point);
         else
            AddLiquidityIfNew(ctx,LIQ_SWING_LOW, pivots[i].price,pivots[i].time,SIDE_BUY, point);
         added++;
        }

      //--- 3) EXPERIMENTAL heuristic: equal highs/lows within tolerance.
      //    Only when the operator explicitly opted in (spec 2.3).
      double tol=0.0;
      if(cfg.AllowExperimentalEqualityLiquidity)
        {
         double p=point;
         if(p<=0.0) p=0.00001;
         tol=cfg.InducementEqualityTolerancePoints*p;
        }
      if(tol>0.0)
        {
         for(int i=np-1; i>0 && i>=np-12; i--)
           {
            if(pivots[i].type!=pivots[i-1].type) continue;
            if(MathAbs(pivots[i].price-pivots[i-1].price)>tol) continue;
            double avg=(pivots[i].price+pivots[i-1].price)/2.0;
            if(pivots[i].type==PIVOT_HIGH)
               AddLiquidityIfNew(ctx,LIQ_EQUAL_HIGHS,avg,pivots[i].time,SIDE_SELL,point);
            else
               AddLiquidityIfNew(ctx,LIQ_EQUAL_LOWS, avg,pivots[i].time,SIDE_BUY, point);
           }
        }

      //--- 4) inducement levels from the internal structure
      SStructureLevel levels[];
      int lc=0;
      ArrayResize(levels,ctx.internal.LevelCount());
      for(int i=0; i<ctx.internal.LevelCount(); i++)
        {
         SStructureLevel lv;
         if(ctx.internal.GetLevel(i,lv)) { levels[lc]=lv; lc++; }
        }
      if(lc>0 && np>0)
        {
         SStructureLevel ind[];
         int ni=CInducementDetector::Detect(pivots,np,levels,lc,SCOPE_INTERNAL,ind,32);
         for(int i=0; i<ni; i++)
           {
            if(ind[i].pivotType==PIVOT_HIGH)
               AddLiquidityIfNew(ctx,LIQ_INDUCEMENT_HIGH,ind[i].price,ind[i].time,SIDE_SELL,point);
            else
               AddLiquidityIfNew(ctx,LIQ_INDUCEMENT_LOW, ind[i].price,ind[i].time,SIDE_BUY, point);
           }
        }
     }
  };

#endif // SMC_ANALYSISPIPELINE_MQH
