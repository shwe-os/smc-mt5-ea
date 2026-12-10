//+------------------------------------------------------------------+
//|                                                  PositionSizer.mqh|
//|  Broker-aware position sizing (spec §4).                          |
//|                                                                  |
//|  Hard rules enforced here:                                       |
//|    * Loss is computed from the proposed ENTRY and STOP prices      |
//|      using actual symbol properties, never a hardcoded pip value.  |
//|    * Volume is rounded DOWN to the volume step, so the realised    |
//|      risk can never exceed the requested budget.                   |
//|    * If the broker minimum volume would exceed the budget, the     |
//|      trade is REJECTED. Risk is never silently increased.          |
//+------------------------------------------------------------------+
#ifndef SMC_POSITIONSIZER_MQH
#define SMC_POSITIONSIZER_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>

class CPositionSizer
  {
public:
   //--- price distance between entry and stop, in points
   static int DistancePoints(const double entry, const double stop, const double point)
     {
      if(point<=0.0) return 0;
      double d=MathAbs(entry-stop);
      return (int)MathRound(d/point);
     }

   //--- Round a volume DOWN to the broker step (never up: rounding up would
   //    breach the risk budget).
   static double RoundDownToStep(const double volume, const double step)
     {
      if(step<=0.0) return volume;
      double steps=MathFloor(volume/step + 1e-9);
      double v=steps*step;
      // kill floating point dust
      int digits=0;
      double s=step;
      while(s<1.0 && digits<8) { s*=10.0; digits++; }
      return NormalizeDouble(v, digits+2);
     }

   //--- Loss in account currency for `volume` between entry and stop.
   //    Prefers OrderCalcProfit (handles currency conversion), falls back to
   //    tick value mathematics when the terminal cannot compute it.
   static bool CalcRiskMoney(const string symbol, const ENUM_TRADE_SIDE side,
                             const double entry, const double stop, const double volume,
                             const SSymbolSpecs &specs, double &money, string &method)
     {
      money=0.0; method="";
      if(volume<=0.0) { method="volume<=0"; return false; }
      if(entry<=0.0 || stop<=0.0) { method="price<=0"; return false; }

      double distance=MathAbs(entry-stop);
      if(distance<=0.0) { method="zero stop distance"; return false; }

      //--- 1) OrderCalcProfit: close the position AT THE STOP -> negative profit.
      double profit=0.0;
      ENUM_ORDER_TYPE openType=(side==SIDE_BUY ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
      if(OrderCalcProfit(openType, symbol, volume, entry, stop, profit))
        {
         // For a BUY closed at a lower price profit is negative; for a SELL closed
         // at a higher price profit is negative. Either way the loss is -profit.
         if(profit<0.0)
           {
            money=-profit;
            method="OrderCalcProfit";
            return true;
           }
         // A zero/positive value means the prices are on the wrong sides; fall through
         // to the deterministic tick-value calculation so a bad plan cannot exploit it.
        }

      //--- 2) Deterministic fallback using broker tick value.
      double tickSize=specs.tickSize;
      double tickValue=(specs.tickValueLoss>0.0 ? specs.tickValueLoss : specs.tickValue);
      if(tickSize<=0.0 || tickValue<=0.0)
        {
         method="cannot price risk: tickSize/tickValue unavailable";
         return false;
        }
      double ticks=distance/tickSize;
      double lossPerLot=ticks*tickValue;
      if(lossPerLot<=0.0)
        {
         method="computed lossPerLot<=0";
         return false;
        }
      money=lossPerLot*volume;
      method="tickvalue";
      return true;
     }

   //--- Size a position so the stop loss costs at most `riskMoney`.
   //    Returns false with a machine readable reason on any violation.
   static bool CalcVolume(const string symbol, const ENUM_TRADE_SIDE side,
                          const double entry, const double stop,
                          const double riskMoney, const SSymbolSpecs &specs,
                          double &volume, double &actualRiskMoney, string &reason)
     {
      volume=0.0; actualRiskMoney=0.0; reason="";

      if(!specs.valid) { reason="INVALID_SYMBOL_SPECS"; return false; }
      if(riskMoney<=0.0) { reason="RISK_BUDGET_ZERO"; return false; }
      if(specs.volumeStep<=0.0) { reason="VOLUME_STEP_NOT_SET"; return false; }

      //--- stop must be on the correct side of entry
      if(side==SIDE_BUY  && !(stop<entry)) { reason="STOP_NOT_BELOW_ENTRY"; return false; }
      if(side==SIDE_SELL && !(stop>entry)) { reason="STOP_NOT_ABOVE_ENTRY"; return false; }

      //--- 1 lot risk
      double lossPerLot=0.0;
      string method="";
      if(!CalcRiskMoney(symbol, side, entry, stop, 1.0, specs, lossPerLot, method))
        {
         reason="RISK_CALC_FAILED: "+method;
         return false;
        }
      if(lossPerLot<=0.0) { reason="RISK_PER_LOT_ZERO"; return false; }

      //--- raw volume that would consume exactly the budget
      double raw=riskMoney/lossPerLot;
      double stepped=RoundDownToStep(raw, specs.volumeStep);

      //--- the broker minimum is a hard floor, but we never raise risk to meet it
      if(stepped<specs.volumeMin)
        {
         // Would the MINIMUM lot stay inside the budget?
         double minRisk=lossPerLot*specs.volumeMin;
         if(minRisk>riskMoney + 1e-8)
           {
            reason="MIN_LOT_EXCEEDS_RISK_BUDGET min="+DoubleToString(specs.volumeMin,2)+
                   " minRisk="+DoubleToString(minRisk,2)+" budget="+DoubleToString(riskMoney,2);
            return false;
           }
         stepped=specs.volumeMin;
        }
      if(stepped>specs.volumeMax)
        {
         stepped=RoundDownToStep(specs.volumeMax, specs.volumeStep);
         if(stepped<specs.volumeMin) { reason="VOLUME_MAX_BELOW_MIN"; return false; }
        }
      if(stepped<=0.0) { reason="VOLUME_ROUNDED_TO_ZERO"; return false; }

      //--- final verification: actual risk must not exceed the budget
      double actual=0.0;
      string m2="";
      if(!CalcRiskMoney(symbol, side, entry, stop, stepped, specs, actual, m2))
        {
         reason="RISK_RECALC_FAILED: "+m2;
         return false;
        }
      if(actual>riskMoney + 1e-6)
        {
         // Round down one more step and retry once.
         double lower=stepped-specs.volumeStep;
         if(lower>=specs.volumeMin)
           {
            double actual2=0.0; string m3="";
            if(CalcRiskMoney(symbol, side, entry, stop, lower, specs, actual2, m3) &&
               actual2<=riskMoney + 1e-6)
              {
               volume=lower; actualRiskMoney=actual2;
               return true;
              }
           }
         reason="RISK_EXCEEDS_BUDGET actual="+DoubleToString(actual,2)+" budget="+DoubleToString(riskMoney,2);
         return false;
        }

      volume=stepped;
      actualRiskMoney=actual;
      return true;
     }

   //--- volume shape validation against broker constraints
   static bool ShapeOk(const double volume, const SSymbolSpecs &specs, string &detail)
     {
      detail="";
      if(volume<=0.0) { detail="volume<=0"; return false; }
      if(volume<specs.volumeMin) { detail="volume<min"; return false; }
      if(volume>specs.volumeMax) { detail="volume>max"; return false; }
      double stepped=RoundDownToStep(volume, specs.volumeStep);
      if(MathAbs(stepped-volume)>1e-8) { detail="volume not a multiple of step"; return false; }
      return true;
     }
  };

#endif // SMC_POSITIONSIZER_MQH
//+------------------------------------------------------------------+
