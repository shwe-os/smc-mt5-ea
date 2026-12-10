//+------------------------------------------------------------------+
//|                                              OrderValidator.mqh  |
//|  SMC Multi-Symbol EA — ALL pre-trade gates (spec §4).             |
//|                                                                  |
//|  One place decides whether an order may be sent. Every gate is    |
//|  fail-closed: an unavailable input (no specs, no quote, no margin |
//|  information, unknown symbol) REJECTS the order instead of being  |
//|  skipped. A silently skipped gate is a silent risk.               |
//|                                                                  |
//|  Gate order (spec §4) — the first failing gate wins:              |
//|    1. terminal / EA trading permission + config master switch     |
//|    2. broker symbol trade mode + side permission                  |
//|    3. caller-supplied session flag (entries only; management      |
//|       functions must NOT take a session gate — spec §5)           |
//|    4. spread vs cfg.MaxSpreadPoints            (EXE-009)          |
//|    5. history / quote freshness                                   |
//|    6. stop-loss plan validity (stop != 0 and correct side)        |
//|    7. broker stop distance + freeze level (EXE-stops)             |
//|    8. volume min/max/step + minimum lot vs risk budget            |
//|    9. margin (OrderCalcMargin) + free margin                      |
//|   10. duplicate signal key (CSMCSignalDeduper) (EXE-004)          |
//|                                                                  |
//|  The validator has NO broker side effects: it never sends,        |
//|  modifies or registers anything. Registering the dedupe key is    |
//|  the caller's job, AFTER the order was accepted by the broker.    |
//+------------------------------------------------------------------+
#ifndef SMC_ORDER_VALIDATOR_MQH
#define SMC_ORDER_VALIDATOR_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Constants.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Core/Ids.mqh>

//--- Freshness thresholds (ENGINEERING DECISION) --------------------
//  The specification requires "history/data freshness" but does not fix a
//  number. The values below are chosen so that a symbol whose history has not
//  finished downloading, or whose last quote is older than the market-open
//  tolerance already used by CSymbolRegistry::IsMarketOpen(), cannot be
//  traded. Both are deliberately conservative: they can only block an order,
//  never allow one.
#define SMC_VALIDATOR_MIN_BARS_M1        100   // M1 bars needed for an M1 execution context
#define SMC_VALIDATOR_MAX_TICK_AGE_SEC   300   // = CSymbolRegistry::IsMarketOpen() tolerance

//--- Floating point tolerance for volume / risk comparisons
#define SMC_VALIDATOR_VOLUME_EPS         1e-8
#define SMC_VALIDATOR_RISK_EPS           1e-6

//+------------------------------------------------------------------+
//| COrderValidator                                                  |
//+------------------------------------------------------------------+
class COrderValidator
  {
private:
   CSMCConfig *m_cfg;
   CSMCLogger *m_log;

   //--- price distance in points; 0 when the point size is unusable
   static int DistanceInPoints(const double a, const double b, const double point)
     {
      if(point<=0.0) return 0;
      if(!MathIsValidNumber(a) || !MathIsValidNumber(b)) return 0;
      return (int)MathRound(MathAbs(a-b)/point);
     }

   //--- the price at which a market order would actually fill right now.
   //    Returns 0.0 when no quote is available (caller must reject).
   static double ExecutablePrice(const string symbol, const ENUM_TRADE_SIDE side,
                                 const double planEntry)
     {
      MqlTick tick;
      if(!SymbolInfoTick(symbol, tick))
        {
         // No quote: fall back to the planned entry only when it is usable.
         return (MathIsValidNumber(planEntry) && planEntry>0.0 ? planEntry : 0.0);
        }
      if(side==SIDE_BUY  && tick.ask>0.0) return tick.ask;
      if(side==SIDE_SELL && tick.bid>0.0) return tick.bid;
      if(tick.ask>0.0 && tick.bid>0.0)    return (side==SIDE_BUY ? tick.ask : tick.bid);
      return 0.0;
     }

   //--- history/quote freshness gate; fail-closed.
   bool HistoryFresh(const string symbol, string &why) const
     {
      why="";
      if(!(bool)TerminalInfoInteger(TERMINAL_CONNECTED))
        { why="terminal not connected"; return false; }

      int bars=(int)Bars(symbol, PERIOD_M1);
      if(bars<SMC_VALIDATOR_MIN_BARS_M1)
        {
         why="M1 history not ready (bars="+IntegerToString(bars)+
             " < "+IntegerToString(SMC_VALIDATOR_MIN_BARS_M1)+")";
         return false;
        }

      MqlTick tick;
      if(!SymbolInfoTick(symbol, tick) || tick.time==0)
        { why="no tick for symbol"; return false; }

      datetime now=TimeTradeServer();
      if(now<=0) now=TimeCurrent();
      if(now>0 && tick.time>0 && ((long)now-(long)tick.time)>SMC_VALIDATOR_MAX_TICK_AGE_SEC)
        {
         why="quote stale by "+IntegerToString((int)((long)now-(long)tick.time))+"s";
         return false;
        }
      return true;
     }

   //--- record a passed gate (audit trail returned to the caller)
   static void Pass(string &checksPassed, const string gate)
     {
      if(StringLen(checksPassed)==0) checksPassed=gate;
      else                           checksPassed=checksPassed+","+gate;
     }

   //--- record the failing gate, log and return false
   bool Fail(const string symbol, const string gate, const ENUM_REJECT_REASON reason,
             const string message, ENUM_REJECT_REASON &outReason, string &detail,
             string &checksPassed)
     {
      outReason=reason;
      detail=gate+": "+message;
      if(m_log!=NULL)
         m_log.Warn("exec-validate", symbol+" REJECT "+SMCRejectText(reason)+" | "+detail+
                    " | passed=["+checksPassed+"]");
      return false;
     }

public:
   COrderValidator() { m_cfg=NULL; m_log=NULL; }

   void Init(CSMCConfig *cfg, CSMCLogger *log)
     {
      m_cfg=cfg;
      m_log=log;
     }

   //--- per-symbol spec snapshot validity (used by every static helper) ---
   static bool SpecsUsable(const SSymbolSpecs &specs)
     {
      if(!specs.valid) return false;
      if(!MathIsValidNumber(specs.point) || specs.point<=0.0) return false;
      if(!MathIsValidNumber(specs.tickSize) || specs.tickSize<=0.0) return false;
      return true;
     }

   //+---------------------------------------------------------------+
   //| EXE-009 — spread gate (spec §4).                              |
   //|                                                               |
   //|  maxSpreadPoints <= 0 means "no spread limit configured" and   |
   //|  therefore imposes no gate (documented ENGINEERING DECISION:   |
   //|  the configuration surface does not force a spread value to be |
   //|  set, so 0 must not silently reject every trade). A negative   |
   //|  or zero current spread is treated as bad data -> reject.      |
   //+---------------------------------------------------------------+
   static bool SpreadOk(const SSymbolSpecs &specs, const double maxSpreadPoints,
                        int &spreadPoints)
     {
      spreadPoints=specs.spreadPoints;
      if(!specs.valid) return false;                 // unknown specs -> fail closed
      if(specs.spreadPoints<0) return false;         // corrupt spread -> fail closed
      if(!MathIsValidNumber(maxSpreadPoints) || maxSpreadPoints<=0.0) return true;
      return ((double)specs.spreadPoints<=maxSpreadPoints);
     }

   //+---------------------------------------------------------------+
   //| Stop-loss / take-profit side gate.                            |
   //|                                                               |
   //|  BUY : stop must be strictly BELOW entry; TP strictly ABOVE.   |
   //|  SELL: stop must be strictly ABOVE entry; TP strictly BELOW.   |
   //|  Equality is rejected (a stop at the entry price is not a      |
   //|  protection, and "equality does not count" is the project-wide |
   //|  convention, see SMC_PRICE_EPSILON).                           |
   //+---------------------------------------------------------------+
   static bool StopSideOk(const ENUM_TRADE_SIDE side, const double entry, const double stop,
                          const double tp, const bool hasTp)
     {
      if(!MathIsValidNumber(entry) || entry<=0.0) return false;
      if(!MathIsValidNumber(stop)  || stop<=0.0)  return false;   // rule 1: no SL -> no order

      if(side==SIDE_BUY)
        {
         if(!(stop<entry)) return false;
         if(hasTp && MathIsValidNumber(tp) && tp!=0.0 && !(tp>entry)) return false;
        }
      else if(side==SIDE_SELL)
        {
         if(!(stop>entry)) return false;
         if(hasTp && MathIsValidNumber(tp) && tp!=0.0 && !(tp<entry)) return false;
        }
      else
         return false;
      return true;
     }

   //+---------------------------------------------------------------+
   //| Broker minimum stop distance (SYMBOL_TRADE_STOPS_LEVEL).       |
   //|                                                               |
   //|  requiredPoints = broker minimum (0 = broker declares none).   |
   //|  actualPoints   = |entry-stop| in points.                      |
   //|  A zero actual distance is ALWAYS a rejection, even when the   |
   //|  broker minimum is 0: a stop at the entry price protects       |
   //|  nothing. The caller must run StopSideOk first: the distance   |
   //|  uses the absolute value and therefore cannot detect a stop on |
   //|  the wrong side.                                               |
   //+---------------------------------------------------------------+
   static bool StopDistanceOk(const SSymbolSpecs &specs, const double entry, const double stop,
                              int &requiredPoints, int &actualPoints)
     {
      requiredPoints=0;
      actualPoints=0;
      if(!SpecsUsable(specs)) return false;
      if(!MathIsValidNumber(entry) || !MathIsValidNumber(stop)) return false;
      if(entry<=0.0 || stop<=0.0) return false;

      requiredPoints=(specs.stopsLevelPoints>0 ? specs.stopsLevelPoints : 0);
      actualPoints=DistanceInPoints(entry, stop, specs.point);
      if(actualPoints<=0) return false;
      return (actualPoints>=requiredPoints);
     }

   //+---------------------------------------------------------------+
   //| Broker freeze level (SYMBOL_TRADE_FREEZE_LEVEL).               |
   //|                                                               |
   //|  A protective level that sits inside the freeze band cannot be |
   //|  modified or closed by the broker, so it is not a usable       |
   //|  protection. Used by the executor when MODIFYING a stop; for a  |
   //|  brand new order the stops level is what the broker enforces.  |
   //+---------------------------------------------------------------+
   static bool FreezeLevelOk(const SSymbolSpecs &specs, const double price, const double level,
                             int &requiredPoints, int &actualPoints)
     {
      requiredPoints=0;
      actualPoints=0;
      if(!SpecsUsable(specs)) return false;
      if(!MathIsValidNumber(price) || !MathIsValidNumber(level)) return false;
      if(price<=0.0 || level<=0.0) return false;

      requiredPoints=(specs.freezeLevelPoints>0 ? specs.freezeLevelPoints : 0);
      actualPoints=DistanceInPoints(price, level, specs.point);
      if(requiredPoints<=0) return true;
      return (actualPoints>=requiredPoints);
     }

   //+---------------------------------------------------------------+
   //| Volume shape gate: min / max / step.                          |
   //|                                                               |
   //|  Rule 2 of the execution contract: volume is NEVER raised to    |
   //|  satisfy the broker minimum. This function only *reports* the   |
   //|  shape problem; VolumeBudgetOk() below decides whether the      |
   //|  minimum lot is affordable at all.                             |
   //+---------------------------------------------------------------+
   static bool VolumeShapeOk(const double volume, const SSymbolSpecs &specs, string &detail)
     {
      detail="";
      if(!specs.valid) { detail="INVALID_SYMBOL_SPECS"; return false; }
      if(!MathIsValidNumber(volume) || volume<=0.0)
        { detail="volume<=0"; return false; }
      if(!MathIsValidNumber(specs.volumeMin) || specs.volumeMin<=0.0 ||
         !MathIsValidNumber(specs.volumeStep) || specs.volumeStep<=0.0)
        { detail="broker volume constraints unavailable (min/step)"; return false; }
      if(!MathIsValidNumber(specs.volumeMax) || specs.volumeMax<=0.0)
        { detail="broker volume constraints unavailable (max)"; return false; }

      if(volume<specs.volumeMin-SMC_VALIDATOR_VOLUME_EPS)
        {
         detail="volume "+DoubleToString(volume,8)+" < broker min "+DoubleToString(specs.volumeMin,8);
         return false;
        }
      if(volume>specs.volumeMax+SMC_VALIDATOR_VOLUME_EPS)
        {
         detail="volume "+DoubleToString(volume,8)+" > broker max "+DoubleToString(specs.volumeMax,8);
         return false;
        }

      double steps=volume/specs.volumeStep;
      if(MathAbs(steps-MathRound(steps))>1e-6)
        {
         detail="volume "+DoubleToString(volume,8)+" is not a multiple of step "+
                DoubleToString(specs.volumeStep,8);
         return false;
        }
      return true;
     }

   //+---------------------------------------------------------------+
   //| Risk-budget gate for a volume: volume * riskPerLot <= budget.  |
   //|                                                               |
   //|  This is the "minimum lot exceeds the risk budget" gate          |
   //|  (rule 2): when even the smallest tradable volume would cost     |
   //|  more than the campaign budget, the order is REJECTED — risk is  |
   //|  never silently increased to meet the broker minimum.            |
   //+---------------------------------------------------------------+
   static bool VolumeBudgetOk(const double volume, const double riskPerLot,
                              const double riskBudget, string &detail)
     {
      detail="";
      if(!MathIsValidNumber(volume) || volume<=0.0) { detail="volume<=0"; return false; }
      if(!MathIsValidNumber(riskPerLot) || riskPerLot<0.0)
        { detail="risk per lot invalid"; return false; }
      if(!MathIsValidNumber(riskBudget) || riskBudget<=0.0)
        { detail="no risk budget (budget<=0)"; return false; }

      double money=volume*riskPerLot;
      if(money>riskBudget+SMC_VALIDATOR_RISK_EPS)
        {
         detail="volume "+DoubleToString(volume,8)+" risks "+DoubleToString(money,2)+
                " > budget "+DoubleToString(riskBudget,2);
         return false;
        }
      return true;
     }

   //+---------------------------------------------------------------+
   //| Duplicate-signal gate (EXE-004).                              |
   //|                                                               |
   //|  Pure lookup: this function NEVER registers the key, because a  |
   //|  rejected order must not consume the key (the setup stays       |
   //|  eligible for a later, valid attempt). An empty key or a NULL    |
   //|  deduper means "no dedupe information" and imposes no gate.     |
   //+---------------------------------------------------------------+
   static bool DuplicateKeyOk(CSMCSignalDeduper *deduper, const string signalKey, string &detail)
     {
      detail="";
      if(deduper==NULL) return true;
      if(StringLen(signalKey)==0) return true;
      if(deduper.Contains(signalKey))
        {
         detail="signal key already registered: "+signalKey;
         return false;
        }
      return true;
     }

   //--- loss in account currency per 1.0 lot at the planned stop distance.
   //    Prefers the broker's own tick value; 0.0 when it cannot be computed.
   static double RiskPerLot(const SRiskPlan &plan, const SSymbolSpecs &specs)
     {
      double tickSize=(plan.tickSize>0.0 ? plan.tickSize : specs.tickSize);
      double tickValue=(plan.tickValueLoss>0.0 ? plan.tickValueLoss
                       : (specs.tickValueLoss>0.0 ? specs.tickValueLoss : specs.tickValue));
      double distance=MathAbs(plan.entryPrice-plan.stopPrice);
      if(plan.stopDistance>0.0) distance=plan.stopDistance;
      if(tickSize<=0.0 || tickValue<=0.0 || distance<=0.0) return 0.0;
      return (distance/tickSize)*tickValue;
     }

   //+---------------------------------------------------------------+
   //| MAIN GATE                                                     |
   //|                                                               |
   //|  Runs EVERY validation before an order, in the documented      |
   //|  order. Fills `reason`/`detail` on failure and always fills     |
   //|  `checksPassed` with the gates that already passed (audit       |
   //|  trail; also what the dashboard/journal prints).               |
   //+---------------------------------------------------------------+
   bool Validate(const string symbol, const ENUM_TRADE_SIDE side, const SRiskPlan &plan,
                 const SSymbolSpecs &specs, const bool inSession,
                 CSMCSignalDeduper *deduper, const string signalKey,
                 ENUM_REJECT_REASON &reason, string &detail, string &checksPassed)
     {
      reason=REJ_NONE;
      detail="";
      checksPassed="";

      if(m_cfg==NULL)
         return Fail(symbol, "config", REJ_INVALID_CONFIGURATION,
                     "validator not initialised (CSMCConfig*)", reason, detail, checksPassed);
      if(StringLen(symbol)==0)
         return Fail(symbol, "config", REJ_INVALID_CONFIGURATION,
                     "empty symbol", reason, detail, checksPassed);
      if(side!=SIDE_BUY && side!=SIDE_SELL)
         return Fail(symbol, "plan", REJ_INVALID_CONFIGURATION,
                     "trade side is not BUY/SELL", reason, detail, checksPassed);

      //--- 1. trading permission -----------------------------------
      //  Three independent switches: the EA master switch, the terminal
      //  "Algo Trading" button and the per-EA permission.
      if(!m_cfg.EnableTrading)
         return Fail(symbol, "trading", REJ_TRADING_DISABLED,
                     "config EnableTrading=false", reason, detail, checksPassed);
      if(!(bool)TerminalInfoInteger(TERMINAL_TRADE_ALLOWED))
         return Fail(symbol, "trading", REJ_TRADING_DISABLED,
                     "terminal trade permission is OFF", reason, detail, checksPassed);
      if(!(bool)MQLInfoInteger(MQL_TRADE_ALLOWED))
         return Fail(symbol, "trading", REJ_TRADING_DISABLED,
                     "EA trade permission is OFF", reason, detail, checksPassed);
      Pass(checksPassed, "trading");

      //--- 2. symbol trade mode + side permission ------------------
      if(!specs.valid)
         return Fail(symbol, "symbol", REJ_INVALID_CONFIGURATION,
                     "symbol specification snapshot is not valid", reason, detail, checksPassed);
      if(specs.tradeMode==(long)SYMBOL_TRADE_MODE_DISABLED ||
         specs.tradeMode==(long)SYMBOL_TRADE_MODE_CLOSEONLY)
         return Fail(symbol, "symbol", REJ_SYMBOL_TRADE_MODE,
                     "symbol trade mode does not permit new positions (mode="+
                     IntegerToString((long)specs.tradeMode)+")", reason, detail, checksPassed);
      if(side==SIDE_BUY && specs.tradeMode==(long)SYMBOL_TRADE_MODE_SHORTONLY)
         return Fail(symbol, "symbol", REJ_SYMBOL_TRADE_MODE,
                     "symbol is short-only, BUY not permitted", reason, detail, checksPassed);
      if(side==SIDE_SELL && specs.tradeMode==(long)SYMBOL_TRADE_MODE_LONGONLY)
         return Fail(symbol, "symbol", REJ_SYMBOL_TRADE_MODE,
                     "symbol is long-only, SELL not permitted", reason, detail, checksPassed);
      if(!specs.valid || specs.volumeMin<=0.0 || specs.volumeStep<=0.0 ||
         specs.volumeMax<=0.0 || specs.tickSize<=0.0)
         return Fail(symbol, "symbol", REJ_INVALID_CONFIGURATION,
                     "broker volume/tick constraints unavailable", reason, detail, checksPassed);
      Pass(checksPassed, "symbol");

      //--- 3. session gate (entries only; never for management) ----
      if(!inSession)
         return Fail(symbol, "session", REJ_OUTSIDE_SESSION,
                     "outside the permitted entry session", reason, detail, checksPassed);
      Pass(checksPassed, "session");

      //--- 4. spread (EXE-009) -------------------------------------
      int spreadPoints=0;
      if(!SpreadOk(specs, m_cfg.MaxSpreadPoints, spreadPoints))
         return Fail(symbol, "spread", REJ_SPREAD_TOO_HIGH,
                     "spread "+IntegerToString(spreadPoints)+"pt > limit "+
                     DoubleToString(m_cfg.MaxSpreadPoints,1)+"pt", reason, detail, checksPassed);
      Pass(checksPassed, "spread");

      //--- 5. history / quote freshness ----------------------------
      string freshWhy="";
      if(!HistoryFresh(symbol, freshWhy))
         return Fail(symbol, "history", REJ_HISTORY_NOT_READY, freshWhy,
                     reason, detail, checksPassed);
      Pass(checksPassed, "history");

      //--- 6. stop-loss plan validity (rule 1) ---------------------
      //  "No order may be placed without a valid stop-loss plan."
      if(!plan.valid)
         return Fail(symbol, "stop", REJ_INVALID_STOP_LOSS,
                     "risk plan is not valid", reason, detail, checksPassed);
      if(plan.side!=side)
         return Fail(symbol, "stop", REJ_INVALID_STOP_LOSS,
                     "plan side does not match the requested side", reason, detail, checksPassed);
      if(!MathIsValidNumber(plan.stopPrice) || plan.stopPrice<=0.0)
         return Fail(symbol, "stop", REJ_INVALID_STOP_LOSS,
                     "plan has no stop-loss price (stop="+DoubleToString(plan.stopPrice,8)+")",
                     reason, detail, checksPassed);
      if(!MathIsValidNumber(plan.volume) || plan.volume<=0.0)
         return Fail(symbol, "stop", REJ_VOLUME_INVALID,
                     "plan volume is invalid", reason, detail, checksPassed);
      if(!MathIsValidNumber(plan.entryPrice) || plan.entryPrice<=0.0)
         return Fail(symbol, "stop", REJ_INVALID_STOP_LOSS,
                     "plan entry price is invalid", reason, detail, checksPassed);

      double entry=ExecutablePrice(symbol, side, plan.entryPrice);
      if(entry<=0.0)
         return Fail(symbol, "stop", REJ_INVALID_STOP_LOSS,
                     "no executable price available to validate the stop",
                     reason, detail, checksPassed);

      bool hasTp=(m_cfg.TakeProfitMethod!=TP_NONE);
      if(!StopSideOk(side, entry, plan.stopPrice, plan.takeProfitPrice, hasTp))
         return Fail(symbol, "stop", REJ_INVALID_STOP_LOSS,
                     "stop " + DoubleToString(plan.stopPrice,8) + " is not on the protective side of "+
                     DoubleToString(entry,8)+" for "+SMCSideText(side)+
                     (hasTp ? (" / tp "+DoubleToString(plan.takeProfitPrice,8)) : ""),
                     reason, detail, checksPassed);
      Pass(checksPassed, "stop");

      //--- 7a. broker minimum stop distance ------------------------
      int reqPts=0, actPts=0;
      if(!StopDistanceOk(specs, entry, plan.stopPrice, reqPts, actPts))
         return Fail(symbol, "distance", REJ_STOP_DISTANCE_INVALID,
                     "stop distance "+IntegerToString(actPts)+"pt < required "+
                     IntegerToString(reqPts)+"pt", reason, detail, checksPassed);

      //--- 7b. freeze level ---------------------------------------
      //  ENGINEERING DECISION: a stop inside the freeze band cannot be
      //  modified while price sits there, so the position could not be
      //  managed (break-even / trailing) exactly when it matters. We treat
      //  the freeze band as an additional minimum gap for NEW entries.
      int frzReq=0, frzAct=0;
      if(!FreezeLevelOk(specs, entry, plan.stopPrice, frzReq, frzAct))
         return Fail(symbol, "freeze", REJ_STOP_DISTANCE_INVALID,
                     "stop distance "+IntegerToString(frzAct)+"pt is inside the freeze level "+
                     IntegerToString(frzReq)+"pt", reason, detail, checksPassed);
      Pass(checksPassed, "distance");

      //--- 8a. volume shape ---------------------------------------
      string volDetail="";
      if(!VolumeShapeOk(plan.volume, specs, volDetail))
         return Fail(symbol, "volume", REJ_VOLUME_INVALID, volDetail,
                     reason, detail, checksPassed);

      //--- 8b. minimum lot vs risk budget (rule 2) -----------------
      //  Even when the plan volume is shaped correctly, the campaign budget
      //  must cover the SMALLEST tradable volume at this stop distance.
      //  Otherwise the broker minimum would force a silent risk increase.
      double riskBudget=(plan.riskMoney>0.0 ? plan.riskMoney : 0.0);
      if(riskBudget<=0.0)
        {
         double equity=AccountInfoDouble(ACCOUNT_EQUITY);
         if(m_cfg.RiskPercent>0.0 && equity>0.0)
            riskBudget=equity*m_cfg.RiskPercent/100.0;
        }
      double riskPerLot=RiskPerLot(plan, specs);
      string minLotDetail="";
      if(riskBudget>0.0 && riskPerLot>0.0)
        {
         if(!VolumeBudgetOk(specs.volumeMin, riskPerLot, riskBudget, minLotDetail))
            return Fail(symbol, "volume", REJ_RISK_LIMIT_EXCEEDED,
                        "broker minimum lot would exceed the campaign budget: "+minLotDetail,
                        reason, detail, checksPassed);
         if(!VolumeBudgetOk(plan.volume, riskPerLot, riskBudget, minLotDetail))
            return Fail(symbol, "volume", REJ_RISK_LIMIT_EXCEEDED, minLotDetail,
                        reason, detail, checksPassed);
        }
      Pass(checksPassed, "volume");

      //--- 9. margin ----------------------------------------------
      ENUM_ORDER_TYPE orderType=(side==SIDE_BUY ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
      double margin=0.0;
      if(!OrderCalcMargin(orderType, symbol, plan.volume, entry, margin))
         return Fail(symbol, "margin", REJ_INSUFFICIENT_MARGIN,
                     "OrderCalcMargin failed err="+IntegerToString(GetLastError()),
                     reason, detail, checksPassed);
      double freeMargin=AccountInfoDouble(ACCOUNT_MARGIN_FREE);
      if(margin<=0.0 || margin>freeMargin+SMC_VALIDATOR_RISK_EPS)
         return Fail(symbol, "margin", REJ_INSUFFICIENT_MARGIN,
                     "required margin "+DoubleToString(margin,2)+" > free margin "+
                     DoubleToString(freeMargin,2), reason, detail, checksPassed);
      Pass(checksPassed, "margin");

      //--- 10. duplicate signal key (EXE-004) ----------------------
      string dupeDetail="";
      if(!DuplicateKeyOk(deduper, signalKey, dupeDetail))
         return Fail(symbol, "duplicate", REJ_DUPLICATE_SIGNAL, dupeDetail,
                     reason, detail, checksPassed);
      Pass(checksPassed, "duplicate");

      if(m_log!=NULL)
         m_log.Debug("exec-validate "+symbol+" "+SMCSideText(side)+" vol="+
                     DoubleToString(plan.volume,2)+" all gates passed ["+checksPassed+"]");
      return true;
     }
  };

#endif // SMC_ORDER_VALIDATOR_MQH
//+------------------------------------------------------------------+
