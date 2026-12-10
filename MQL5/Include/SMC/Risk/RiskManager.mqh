//+------------------------------------------------------------------+
//|                                                    RiskManager.mqh|
//|  Facade that turns a raw strategy setup into a validated risk plan.|
//|                                                                  |
//|  Order of operations (spec §4):                                   |
//|    1. build the protective stop from the strategy basis + buffers  |
//|    2. derive take profit from the configured method                |
//|    3. size the position against the campaign budget                |
//|    4. verify campaign budget + portfolio exposure                  |
//|  Any failure returns a machine-readable ENUM_REJECT_REASON.        |
//+------------------------------------------------------------------+
#ifndef SMC_RISKMANAGER_MQH
#define SMC_RISKMANAGER_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Market/SymbolRegistry.mqh>
#include <SMC/Risk/PositionSizer.mqh>
#include <SMC/Risk/CampaignRisk.mqh>
#include <SMC/Risk/PortfolioRisk.mqh>

class CRiskManager
  {
private:
   CSMCConfig       *m_cfg;
   CSMCLogger       *m_log;
   CSymbolRegistry  *m_reg;
   CCampaignRisk    *m_camp;
   CPortfolioRisk   *m_port;
   CSMCIdGenerator  *m_ids;

public:
   CRiskManager() { m_cfg=NULL; m_log=NULL; m_reg=NULL; m_camp=NULL; m_port=NULL; m_ids=NULL; }

   bool Init(CSMCConfig *cfg, CSMCLogger *log, CSymbolRegistry *reg,
             CCampaignRisk *camp, CPortfolioRisk *port, CSMCIdGenerator *ids)
     {
      m_cfg=cfg; m_log=log; m_reg=reg; m_camp=camp; m_port=port; m_ids=ids;
      return (cfg!=NULL && reg!=NULL && camp!=NULL && port!=NULL);
     }

   //--- stop construction ------------------------------------------
   //  `rawStop` is the strategy's structural invalidation level (OB extreme,
   //  swing, hunt wick). Buffers are added AWAY from the entry so the stop is
   //  never tighter than the structure plus slippage allowance.
   static double ApplyStopBuffer(const ENUM_TRADE_SIDE side, const double rawStop,
                                 const double bufferPrice)
     {
      double b=MathAbs(bufferPrice);
      return (side==SIDE_BUY) ? (rawStop-b) : (rawStop+b);
     }

   double BufferPriceFor(const string symbol) const
     {
      if(m_cfg==NULL) return 0.0;
      double point=SymbolInfoDouble(symbol, SYMBOL_POINT);
      if(point<=0.0) point=SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      return (m_cfg.StopLossBufferPoints+m_cfg.SpreadBufferPoints)*point;
     }

   //--- take profit from the configured method ---------------------
   double ComputeTakeProfit(const ENUM_TRADE_SIDE side, const double entry,
                            const double stop, const double structuralTarget) const
     {
      if(m_cfg==NULL) return 0.0;
      double dist=MathAbs(entry-stop);
      switch(m_cfg.TakeProfitMethod)
        {
         case TP_REWARD_RISK:
           {
            if(dist<=0.0 || m_cfg.RewardRisk<=0.0) return 0.0;
            double tp=(side==SIDE_BUY) ? entry+dist*m_cfg.RewardRisk
                                       : entry-dist*m_cfg.RewardRisk;
            return tp;
           }
         case TP_STRUCTURE:
            return structuralTarget;
         default:
            return 0.0;
        }
     }

   //--- build the plan ---------------------------------------------
   //  campaignId==0 means this is a NEW campaign (budget = 1% of current equity).
   bool BuildPlan(const string symbol, const ENUM_TRADE_SIDE side,
                  const double entryPrice, const double rawStop,
                  const double structuralTarget, const SMCId campaignId,
                  SRiskPlan &plan, ENUM_REJECT_REASON &reason, string &detail)
     {
      reason=REJ_NONE; detail="";
      plan.valid=false;

      if(m_cfg==NULL || m_reg==NULL) { reason=REJ_INVALID_CONFIGURATION; detail="risk manager not initialised"; return false; }
      if(!m_cfg.ValidateVolumeConfig() && false) { /* volume gate is Type3-only */ }

      SSymbolSpecs specs;
      if(!m_reg.GetSpecs(symbol, specs))
        {
         reason=REJ_INVALID_CONFIGURATION;
         detail="symbol specs unavailable for "+symbol;
         return false;
        }

      if(entryPrice<=0.0 || rawStop<=0.0)
        {
         reason=REJ_INVALID_STOP_LOSS;
         detail="entry/stop not set";
         return false;
        }

      //--- 1) protective stop
      double buffer=BufferPriceFor(symbol);
      double stop=ApplyStopBuffer(side, rawStop, buffer);
      if(side==SIDE_BUY && !(stop<entryPrice))
        {
         reason=REJ_INVALID_STOP_LOSS;
         detail="buy stop "+DoubleToString(stop,specs.digits)+" not below entry "+DoubleToString(entryPrice,specs.digits);
         return false;
        }
      if(side==SIDE_SELL && !(stop>entryPrice))
        {
         reason=REJ_INVALID_STOP_LOSS;
         detail="sell stop "+DoubleToString(stop,specs.digits)+" not above entry "+DoubleToString(entryPrice,specs.digits);
         return false;
        }

      //--- 2) take profit
      double tp=ComputeTakeProfit(side, entryPrice, stop, structuralTarget);
      // A TP closer than the stop distance would be nonsense: drop it rather than
      // fabricate a different strategy rule.
      if(tp>0.0)
        {
         double stopDist=MathAbs(entryPrice-stop);
         double tpDist=MathAbs(tp-entryPrice);
         if(tpDist<stopDist*0.1 || (side==SIDE_BUY && tp<=entryPrice) || (side==SIDE_SELL && tp>=entryPrice))
            tp=0.0;
        }

      //--- 3) budget
      double equity=AccountInfoDouble(ACCOUNT_EQUITY);
      double budget=0.0;
      if(campaignId==0)
         budget=MathMin(m_camp.BudgetFromEquity(equity),
                        equity*(m_cfg.RiskPercent/100.0));
      else
        {
         CCampaign c;
         if(!m_camp.GetById(campaignId,c))
           { reason=REJ_INVALID_CONFIGURATION; detail="unknown campaign "+IntegerToString((long)campaignId); return false; }
         budget=c.RemainingBudget();
        }

      if(budget<=0.0)
        {
         reason=REJ_RISK_LIMIT_EXCEEDED;
         detail="no campaign budget remaining";
         return false;
        }

      //--- 4) size
      double volume=0.0, actualRisk=0.0;
      string sizeReason="";
      if(!CPositionSizer::CalcVolume(symbol, side, entryPrice, stop, budget, specs,
                                     volume, actualRisk, sizeReason))
        {
         reason=REJ_RISK_LIMIT_EXCEEDED;
         detail=sizeReason;
         // Distinguish broker-minimum rejection explicitly (spec §4).
         if(StringFind(sizeReason,"MIN_LOT_EXCEEDS_RISK_BUDGET")>=0)
            reason=REJ_VOLUME_INVALID;
         return false;
        }

      //--- 5) portfolio gate
      ENUM_REJECT_REASON preason=REJ_NONE; string pdetail="";
      if(!m_port.AllowAdditionalRisk(m_camp.TotalOpenRisk(), actualRisk, preason, pdetail))
        {
         reason=preason; detail=pdetail;
         return false;
        }

      //--- 6) broker stop distance
      int requiredPoints=specs.stopsLevelPoints;
      int actualPoints=CPositionSizer::DistancePoints(entryPrice, stop, specs.point);
      if(requiredPoints>0 && actualPoints<requiredPoints)
        {
         reason=REJ_STOP_DISTANCE_INVALID;
         detail="stop distance "+IntegerToString(actualPoints)+"pts < broker minimum "+
                IntegerToString(requiredPoints)+"pts";
         return false;
        }

      //--- assemble
      plan.valid=true;
      plan.side=side;
      plan.entryPrice=NormalizeDouble(entryPrice,specs.digits);
      plan.stopPrice=NormalizeDouble(stop,specs.digits);
      plan.takeProfitPrice=(tp>0.0 ? NormalizeDouble(tp,specs.digits) : 0.0);
      plan.volume=volume;
      plan.riskMoney=actualRisk;
      plan.riskPercent=(equity>0.0 ? actualRisk/equity*100.0 : 0.0);
      plan.tickSize=specs.tickSize;
      plan.tickValueLoss=(specs.tickValueLoss>0.0?specs.tickValueLoss:specs.tickValue);
      plan.stopDistance=MathAbs(plan.entryPrice-plan.stopPrice);
      plan.spreadAtPlan=(double)specs.spreadPoints;
      plan.reason="OK";
      return true;
     }

   //--- convenience: does a campaign have budget for a scale-in? ---
   bool CanScaleIn(const SMCId campaignId, const double plannedRisk,
                   ENUM_REJECT_REASON &reason, string &detail)
     {
      double remaining=0.0;
      return m_camp.CanAddRisk(campaignId, plannedRisk, remaining, reason, detail);
     }
  };

#endif // SMC_RISKMANAGER_MQH
//+------------------------------------------------------------------+
