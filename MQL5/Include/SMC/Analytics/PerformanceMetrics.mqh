//+------------------------------------------------------------------+
//|                                            PerformanceMetrics.mqh |
//|  SMC Multi-Symbol EA — rolling account performance metrics.       |
//|                                                                  |
//|  Tracks two independent input streams:                           |
//|    * OnTradeClosed(profit, t)  — realised money per closed trade  |
//|    * OnEquitySample(equity, t) — floating account equity samples   |
//|                                                                  |
//|  Everything is derived from those streams; this module never      |
//|  decides, sizes or blocks a trade by itself. The daily-loss gate  |
//|  is exposed as a QUESTION (DailyLossLimitBreached) that the risk   |
//|  layer asks; this layer holds no trading rules of its own.        |
//|                                                                  |
//|  DAY BOUNDARY / CONVENTIONS                                       |
//|    * A "day" is the calendar day of the supplied timestamps as     |
//|      reported by TimeToStruct (terminal time), so the accounting   |
//|      day follows the same clock as the journal and the sessions.   |
//|    * The first equity sample of a new day becomes that day's       |
//|      opening equity when available; otherwise the previous        |
//|      known equity is used.                                        |
//|    * DailyLossLimitBreached(limitPercent) compares the WORSE of    |
//|      (a) realised daily loss / day opening equity and              |
//|      (b) equity loss / day opening equity, and returns false when  |
//|      the limit is <= 0 (gate disabled) or the opening equity is    |
//|      unknown (nothing can be proven, so nothing is blocked).       |
//+------------------------------------------------------------------+
#ifndef SMC_PERFORMANCEMETRICS_MQH
#define SMC_PERFORMANCEMETRICS_MQH

#include <SMC/Core/Types.mqh>

class CPerformanceMetrics
  {
private:
   //--- equity stream
   double   m_equity;
   double   m_peak;
   bool     m_hasEquity;
   //--- day accounting
   bool     m_hasDay;
   int      m_dayYear;
   int      m_dayMonth;
   int      m_dayDay;
   double   m_dayStartEquity;
   double   m_dailyPnl;
   int      m_tradesToday;
   //--- all-time realised
   double   m_totalPnl;
   int      m_closedCount;

   void UpdatePeak()
     {
      if(m_equity>m_peak) m_peak=m_equity;
     }

   void StampDay(const datetime t)
     {
      MqlDateTime ts;
      TimeToStruct(t, ts);
      m_dayYear=ts.year;
      m_dayMonth=ts.mon;
      m_dayDay=ts.day;
      m_hasDay=true;
     }

   bool SameDay(const datetime t) const
     {
      if(!m_hasDay) return false;
      MqlDateTime ts;
      TimeToStruct(t, ts);
      return(ts.year==m_dayYear && ts.mon==m_dayMonth && ts.day==m_dayDay);
     }

   //--- start a new accounting day, anchored on a known opening equity
   void BeginDay(const datetime t, const double openingEquity, const bool equityKnown)
     {
      StampDay(t);
      m_dailyPnl=0.0;
      m_tradesToday=0;
      m_dayStartEquity=equityKnown ? openingEquity : 0.0;
     }

   //--- roll the day over when required, using the currently known equity
   void EnsureDay(const datetime t)
     {
      if(SameDay(t)) return;
      BeginDay(t, m_equity, m_hasEquity);
     }

public:
   CPerformanceMetrics() { Init(); }

   void Init()
     {
      m_equity=0.0;
      m_peak=0.0;
      m_hasEquity=false;
      m_hasDay=false;
      m_dayYear=0;
      m_dayMonth=0;
      m_dayDay=0;
      m_dayStartEquity=0.0;
      m_dailyPnl=0.0;
      m_tradesToday=0;
      m_totalPnl=0.0;
      m_closedCount=0;
     }

   //--- input streams ----------------------------------------------
   void OnTradeClosed(const double profit, const datetime t)
     {
      EnsureDay(t);
      m_dailyPnl+=profit;
      m_tradesToday++;
      m_totalPnl+=profit;
      m_closedCount++;
      if(m_hasEquity)
        {
         // Realised money moves the balance; the next equity sample
         // (which includes floating P&L) overwrites this value.
         m_equity+=profit;
         UpdatePeak();
        }
     }

   void OnEquitySample(const double equity, const datetime t)
     {
      if(!SameDay(t))
         BeginDay(t, equity, true);   // first sample of the day = opening equity
      m_equity=equity;
      m_hasEquity=true;
      UpdatePeak();
     }

   //--- equity view ------------------------------------------------
   double CurrentEquity() const { return m_equity; }
   double PeakEquity() const { return m_peak; }

   //--- peak-to-current drawdown as a percentage of the peak
   double DrawdownPercent() const
     {
      if(!m_hasEquity || m_peak<=0.0) return 0.0;
      double dd=(m_peak-m_equity)/m_peak*100.0;
      return(dd>0.0 ? dd : 0.0);
     }

   //--- day view ---------------------------------------------------
   double DailyRealisedPnl() const { return m_dailyPnl; }
   int    TradesToday() const { return m_tradesToday; }
   double DayStartEquity() const { return m_dayStartEquity; }

   //--- worst of realised and equity loss against the day's opening
   double DailyLossPercent() const
     {
      if(!m_hasDay || m_dayStartEquity<=0.0) return 0.0;
      double realisedPct=(m_dailyPnl<0.0) ? (-m_dailyPnl/m_dayStartEquity*100.0) : 0.0;
      double equityPct=0.0;
      if(m_hasEquity && m_equity<m_dayStartEquity)
         equityPct=(m_dayStartEquity-m_equity)/m_dayStartEquity*100.0;
      return MathMax(realisedPct, equityPct);
     }

   //--- "daily loss limit" gate (spec §5): true = limit reached/exceeded
   //  limitPercent <= 0 disables the gate. Unknown opening equity can
   //  never breach it (no proof, no block).
   bool DailyLossLimitBreached(const double limitPercent) const
     {
      if(limitPercent<=0.0) return false;
      if(!m_hasDay || m_dayStartEquity<=0.0) return false;
      return(DailyLossPercent()>=limitPercent);
     }

   void ResetDay()
     {
      m_dailyPnl=0.0;
      m_tradesToday=0;
      m_dayStartEquity=(m_hasEquity ? m_equity : 0.0);
      StampDay(TimeCurrent());
     }

   //--- expectancy = average realised money per closed trade
   double Expectancy() const
     {
      if(m_closedCount<=0) return 0.0;
      return m_totalPnl/(double)m_closedCount;
     }

   //--- introspection ----------------------------------------------
   int    ClosedTrades() const { return m_closedCount; }
   double TotalRealisedPnl() const { return m_totalPnl; }
   bool   HasEquity() const { return m_hasEquity; }
  };

#endif // SMC_PERFORMANCEMETRICS_MQH
//+------------------------------------------------------------------+
