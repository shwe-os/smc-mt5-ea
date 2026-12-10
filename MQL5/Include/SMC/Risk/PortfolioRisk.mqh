//+------------------------------------------------------------------+
//|                                                PortfolioRisk.mqh |
//|  Portfolio-wide exposure and daily-loss gates (spec §4, §5).      |
//|                                                                  |
//|  Sits ABOVE campaign risk: even when a campaign is inside its 1%   |
//|  budget, the portfolio as a whole may be over-exposed.             |
//+------------------------------------------------------------------+
#ifndef SMC_PORTFOLIORISK_MQH
#define SMC_PORTFOLIORISK_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>

class CPortfolioRisk
  {
private:
   CSMCConfig  *m_cfg;
   CSMCLogger  *m_log;
   double       m_dayStartEquity;
   datetime     m_dayStartTime;
   double       m_dailyRealisedPnl;
   datetime     m_currentDay;

   static datetime DayOf(const datetime t)
     {
      MqlDateTime s;
      TimeToStruct(t,s);
      s.hour=0; s.min=0; s.sec=0;
      return StructToTime(s);
     }

public:
   CPortfolioRisk() { m_cfg=NULL; m_log=NULL; m_dayStartEquity=0; m_dayStartTime=0; m_dailyRealisedPnl=0; m_currentDay=0; }

   bool Init(CSMCConfig *cfg, CSMCLogger *log)
     {
      m_cfg=cfg; m_log=log;
      m_dayStartEquity=AccountInfoDouble(ACCOUNT_EQUITY);
      m_dayStartTime=TimeCurrent();
      m_currentDay=DayOf(m_dayStartTime);
      m_dailyRealisedPnl=0.0;
      return (cfg!=NULL);
     }

   //--- roll the day baseline automatically ------------------------
   void RefreshDay(const datetime now)
     {
      datetime d=DayOf(now);
      if(d==m_currentDay) return;
      m_currentDay=d;
      m_dayStartEquity=AccountInfoDouble(ACCOUNT_EQUITY);
      m_dayStartTime=now;
      m_dailyRealisedPnl=0.0;
      if(m_log!=NULL) m_log.Info("portfolio", "new trading day; baseline equity="+DoubleToString(m_dayStartEquity,2));
     }

   void AddRealisedPnl(const double pnl) { m_dailyRealisedPnl+=pnl; }

   double DayStartEquity() const { return m_dayStartEquity; }
   double DailyRealisedPnl() const { return m_dailyRealisedPnl; }
   datetime CurrentDay() const { return m_currentDay; }

   double CurrentEquity() const { return AccountInfoDouble(ACCOUNT_EQUITY); }
   double CurrentBalance() const { return AccountInfoDouble(ACCOUNT_BALANCE); }

   //--- daily loss limit -------------------------------------------
   //  A limit of 0 disables the gate. Evaluates both realised and floating loss.
   bool DailyLossLimitBreached(ENUM_REJECT_REASON &reason, string &detail) const
     {
      reason=REJ_NONE; detail="";
      if(m_cfg==NULL) return false;
      if(m_cfg.DailyLossLimitPercent<=0.0) return false;
      if(m_dayStartEquity<=0.0) return false;

      double equity=AccountInfoDouble(ACCOUNT_EQUITY);
      double lossMoney=m_dayStartEquity-equity;         // positive => losing
      double limitMoney=m_dayStartEquity*(m_cfg.DailyLossLimitPercent/100.0);
      if(lossMoney>=limitMoney)
        {
         reason=REJ_DAILY_LOSS_LIMIT;
         detail="daily loss "+DoubleToString(lossMoney,2)+" >= limit "+DoubleToString(limitMoney,2);
         return true;
        }
      return false;
     }

   //--- total portfolio exposure gate ------------------------------
   //  `newRiskMoney` is the planned risk of the campaign about to be added.
   bool AllowAdditionalRisk(const double totalOpenRiskMoney, const double newRiskMoney,
                            ENUM_REJECT_REASON &reason, string &detail) const
     {
      reason=REJ_NONE; detail="";
      if(m_cfg==NULL) { reason=REJ_INVALID_CONFIGURATION; detail="no config"; return false; }
      double equity=AccountInfoDouble(ACCOUNT_EQUITY);
      if(equity<=0.0) { reason=REJ_RISK_LIMIT_EXCEEDED; detail="equity<=0"; return false; }

      double maxMoney=equity*(m_cfg.MaxPortfolioRiskPercent/100.0);
      double after=totalOpenRiskMoney+newRiskMoney;
      if(after>maxMoney+1e-8)
        {
         reason=REJ_PORTFOLIO_LIMIT;
         detail="portfolio risk "+DoubleToString(after,2)+" > max "+DoubleToString(maxMoney,2)+
                " ("+DoubleToString(m_cfg.MaxPortfolioRiskPercent,2)+"% of equity)";
         return false;
        }
      return true;
     }

   //--- combined pre-campaign gate ---------------------------------
   bool CanStartCampaign(const double totalOpenRiskMoney, const double plannedRiskMoney,
                         const int activeCampaigns,
                         ENUM_REJECT_REASON &reason, string &detail) const
     {
      reason=REJ_NONE; detail="";
      if(m_cfg==NULL) { reason=REJ_INVALID_CONFIGURATION; detail="no config"; return false; }

      if(activeCampaigns>=m_cfg.MaxConcurrentCampaigns)
        {
         reason=REJ_CAMPAIGN_LIMIT;
         detail="active campaigns "+IntegerToString(activeCampaigns)+" >= max "+
                IntegerToString(m_cfg.MaxConcurrentCampaigns);
         return false;
        }
      if(DailyLossLimitBreached(reason, detail)) return false;
      if(!AllowAdditionalRisk(totalOpenRiskMoney, plannedRiskMoney, reason, detail)) return false;
      return true;
     }

   string Describe() const
     {
      double equity=AccountInfoDouble(ACCOUNT_EQUITY);
      double loss=m_dayStartEquity-equity;
      return "equity="+DoubleToString(equity,2)+
             " dayStart="+DoubleToString(m_dayStartEquity,2)+
             " dayPnl="+DoubleToString(-loss,2)+
             " realised="+DoubleToString(m_dailyRealisedPnl,2);
     }
  };

#endif // SMC_PORTFOLIORISK_MQH
//+------------------------------------------------------------------+
