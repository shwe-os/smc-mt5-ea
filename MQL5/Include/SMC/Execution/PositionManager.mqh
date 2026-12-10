//+------------------------------------------------------------------+
//|                                             PositionManager.mqh  |
//|  SMC Multi-Symbol EA — protective position management (spec §5).  |
//|                                                                  |
//|  Contract:                                                       |
//|   * Everything here is driven by BROKER-CONFIRMED position state  |
//|     (PositionGetDouble / PositionGetInteger on a selected ticket), |
//|     never by a local assumption about what was sent.               |
//|   * Management is INDEPENDENT OF SESSIONS: unlike order entry,     |
//|     break-even / trailing / protection are not session gated      |
//|     (spec §5). No session parameter exists on any method here.     |
//|   * NOTHING IS INVENTED: break-even, trailing and partial close    |
//|     only run when CSMCConfig actually configures them. A 0 value   |
//|     means "rule not configured" and the corresponding step is      |
//|     skipped entirely.                                             |
//|   * EXE-012: a position whose magic is not owned by this EA is      |
//|     never touched, never registered and never summarised.          |
//|   * A POSITION MUST NEVER REMAIN UNPROTECTED (execution rule 3):    |
//|     see ProtectOrClose() for the retry-then-close policy and its    |
//|     justification.                                                 |
//+------------------------------------------------------------------+
#ifndef SMC_POSITION_MANAGER_MQH
#define SMC_POSITION_MANAGER_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Constants.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Execution/TradeExecutor.mqh>

//--- one point of improvement is the smallest modification worth sending.
//  ENGINEERING DECISION: trailing would otherwise re-send the same stop many
//  times per second while the price creeps forward.
#define SMC_PM_MIN_IMPROVEMENT_POINTS 1.0
#define SMC_PM_EPS                    1e-8

//+------------------------------------------------------------------+
//| Per-position state mirrored from the broker                      |
//+------------------------------------------------------------------+
struct SManagedPosition
  {
   ulong            ticket;
   string           symbol;
   ENUM_TRADE_SIDE  side;
   double           entry;          // POSITION_PRICE_OPEN
   double           initialStop;    // first observed protective stop -> 1R
   double           riskDistance;   // |entry - initialStop| in price
   double           initialVolume;  // volume at first registration
   double           lastStopSent;   // last stop this manager set
   bool             partialDone;    // partial close already executed/skipped
   bool             breakEvenDone;  // break-even already applied
   bool             warnedNoTrigger;// partial configured without an R milestone
   datetime         registeredAt;
  };

//+------------------------------------------------------------------+
//| CPositionManager                                                 |
//+------------------------------------------------------------------+
class CPositionManager
  {
private:
   CSMCConfig      *m_cfg;
   CSMCLogger      *m_log;
   CTradeExecutor  *m_exec;
   SManagedPosition m_pos[];
   int              m_count;

   //--- ENGINEERING DECISION (partial close trigger):
   //  The configuration surface exposes PartialClosePercent but no dedicated
   //  partial-close R trigger (spec §5 exposes BreakEvenTriggerR and
   //  TrailingTriggerR only). Rather than invent a new number, the EARLIEST
   //  configured R milestone is used as the partial-close trigger. If neither
   //  is configured, the partial close stays inert (a WARN is logged once) —
   //  doing nothing is the only behaviour that adds no unconfigured rule.
   double PartialTriggerR() const
     {
      if(m_cfg==NULL) return 0.0;
      if(m_cfg.BreakEvenTriggerR>0.0) return m_cfg.BreakEvenTriggerR;
      if(m_cfg.TrailingTriggerR>0.0)  return m_cfg.TrailingTriggerR;
      return 0.0;
     }

   int IndexOf(const ulong ticket) const
     {
      for(int i=0; i<m_count; i++)
         if(m_pos[i].ticket==ticket) return i;
      return -1;
     }

   void RemoveAt(const int i)
     {
      if(i<0 || i>=m_count) return;
      for(int k=i; k<m_count-1; k++) m_pos[k]=m_pos[k+1];
      m_count--;
      ArrayResize(m_pos, m_count);
     }

   static double ProfitR(const ENUM_TRADE_SIDE side, const double entry,
                         const double price, const double riskDistance)
     {
      if(riskDistance<=0.0) return 0.0;
      double moved=(side==SIDE_BUY ? price-entry : entry-price);
      return moved/riskDistance;
     }

   static double RoundDownVolume(const double volume, const double step)
     {
      if(step<=0.0) return volume;
      return NormalizeDouble(MathFloor(volume/step+1e-9)*step, 8);
     }

   //--- would `desired` be a strictly better (safer) stop than `current`,
   //    while still staying on the protective side of `market`?
   static bool Improves(const ENUM_TRADE_SIDE side, const double current,
                        const double desired, const double market,
                        const double point, const double minImprovementPoints)
     {
      if(!MathIsValidNumber(desired) || desired<=0.0) return false;
      if(!MathIsValidNumber(market) || market<=0.0)   return false;
      double need=minImprovementPoints*(point>0.0 ? point : 0.0);

      if(side==SIDE_BUY)
        {
         if(!(desired<market)) return false;                 // must stay below the market
         if(current<=0.0) return true;                       // no stop yet -> any valid stop improves
         return (desired>current+need-SMC_PM_EPS);
        }
      if(side==SIDE_SELL)
        {
         if(!(desired>market)) return false;
         if(current<=0.0) return true;
         return (desired<current-need+SMC_PM_EPS);
        }
      return false;
     }

   //--- risk of the open position in account currency (broker tick value
   //    mathematics; OrderCalcProfit is preferred when available).
   //  NOTE: this deliberately does NOT depend on SMC/Risk/PositionSizer.mqh.
   //  Execution sits BELOW Risk in the layering: the risk engine consumes
   //  this number, not the other way round.
   static double RiskMoneyForPosition(const string symbol, const ENUM_TRADE_SIDE side,
                                      const double entry, const double stop,
                                      const double volume)
     {
      if(entry<=0.0 || stop<=0.0 || volume<=0.0) return 0.0;

      double profit=0.0;
      ENUM_ORDER_TYPE t=(side==SIDE_BUY ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
      if(OrderCalcProfit(t, symbol, volume, entry, stop, profit))
        {
         if(profit<0.0) return -profit;
         if(profit==0.0) return 0.0;
         // A positive "profit" means the stop is on the wrong side of the entry.
        }

      double tickSize=SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      double tickValue=SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
      if(tickValue<=0.0) tickValue=SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
      if(tickSize<=0.0 || tickValue<=0.0) return 0.0;
      return (MathAbs(entry-stop)/tickSize)*tickValue*volume;
     }

   //--- register a broker position with this manager (magic filtered)
   int Register(const ulong ticket)
     {
      if(m_cfg==NULL) return -1;
      if(!PositionSelectByTicket(ticket)) return -1;
      if(!OwnsMagic(PositionGetInteger(POSITION_MAGIC), m_cfg.MagicBase)) return -1;

      SManagedPosition p;
      p.ticket        = ticket;
      p.symbol        = PositionGetString(POSITION_SYMBOL);
      p.side          = (PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY ? SIDE_BUY : SIDE_SELL);
      p.entry         = PositionGetDouble(POSITION_PRICE_OPEN);
      p.initialStop   = PositionGetDouble(POSITION_SL);   // may be 0: not yet protected
      p.riskDistance  = (p.initialStop>0.0 ? MathAbs(p.entry-p.initialStop) : 0.0);
      p.initialVolume = PositionGetDouble(POSITION_VOLUME);
      p.lastStopSent  = p.initialStop;
      p.partialDone   = false;
      p.breakEvenDone = false;
      p.warnedNoTrigger=false;
      p.registeredAt  = TimeCurrent();

      m_count++;
      ArrayResize(m_pos, m_count);
      m_pos[m_count-1]=p;
      if(m_log!=NULL)
         m_log.Info("posmgr", "tracking position "+IntegerToString((long)ticket)+" "+p.symbol+
                    " "+SMCSideText(p.side)+" vol="+DoubleToString(p.initialVolume,2)+
                    " sl="+DoubleToString(p.initialStop,8));
      return m_count-1;
     }

   //--- set / move a protective stop with the retry-then-close policy.
   //  Returns true when the modification was confirmed by the broker.
   bool ProtectOrClose(const ulong ticket, const double desiredStop, string &detail)
     {
      detail="";
      if(m_exec==NULL) { detail="executor not initialised"; return false; }

      string det="";
      if(m_exec.ModifyStop(ticket, desiredStop, 0.0, det))
        {
         detail="stop set to "+DoubleToString(desiredStop,8);
         return true;
        }

      //--- EXPECTED BEHAVIOUR (execution rule 3): log at ERROR, retry once.
      if(m_log!=NULL)
         m_log.Error("posmgr", "protective stop modification failed for position "+
                     IntegerToString((long)ticket)+" (attempt 1/2): "+det);

      if(PositionSelectByTicket(ticket))
        {
         string det2="";
         if(m_exec.ModifyStop(ticket, desiredStop, 0.0, det2))
           {
            detail="stop set to "+DoubleToString(desiredStop,8)+" on retry";
            if(m_log!=NULL)
               m_log.Warn("posmgr", "protective stop modification succeeded on retry for position "+
                          IntegerToString((long)ticket));
            return true;
           }
         if(m_log!=NULL)
            m_log.Error("posmgr", "protective stop modification failed for position "+
                        IntegerToString((long)ticket)+" (attempt 2/2): "+det2);
         det=det2;
        }

      //--- SAFETY POLICY (execution rule 3, "a position must never remain
      //    unprotected"):
      //    * if the position still carries a usable stop, that stop is kept.
      //      Sending a close because a break-even/trailing MOVE failed would
      //      destroy a protected trade — the failure changes the target stop,
      //      not the existence of protection.
      //    * if the position has NO stop at all, it is closed. Between
      //      "unprotected" and "closed", closed is the only state that cannot
      //      lose more than the account was prepared for.
      if(!PositionSelectByTicket(ticket))
        {
         detail="position vanished while protecting it: "+det;
         RemoveAt(IndexOf(ticket));
         return false;
        }

      double currentSl=PositionGetDouble(POSITION_SL);
      if(currentSl>0.0)
        {
         detail="modification rejected twice; the existing stop "+
                DoubleToString(currentSl,8)+" is retained (last error: "+det+")";
         if(m_log!=NULL)
            m_log.Warn("posmgr", "position "+IntegerToString((long)ticket)+
                       " keeps its existing protective stop "+DoubleToString(currentSl,8));
         return false;
        }

      string symbol=PositionGetString(POSITION_SYMBOL);
      string closeDetail="";
      if(m_exec.ClosePosition(symbol, ticket, closeDetail))
        {
         detail="position could not be protected ("+det+") and was CLOSED to avoid an "+
                "unprotected position";
         if(m_log!=NULL)
            m_log.Error("posmgr", "position "+IntegerToString((long)ticket)+" "+symbol+
                        " CLOSED: no protective stop could be established ("+det+")");
         RemoveAt(IndexOf(ticket));
         return false;
        }

      detail="position could not be protected ("+det+") and could not be closed either: "+
             closeDetail;
      if(m_log!=NULL)
         m_log.Error("posmgr", "CRITICAL: position "+IntegerToString((long)ticket)+" "+symbol+
                     " is UNPROTECTED: "+detail);
      return false;
     }

public:
   CPositionManager() { m_cfg=NULL; m_log=NULL; m_exec=NULL; m_count=0; }

   void Init(CSMCConfig *cfg, CSMCLogger *log, CTradeExecutor *exec)
     {
      m_cfg=cfg;
      m_log=log;
      m_exec=exec;
      m_count=0;
      ArrayResize(m_pos, 0);
     }

   //+---------------------------------------------------------------+
   //| EXE-012 — the single pure magic predicate of the execution     |
   //| layer. True only for positions this EA may manage.             |
   //+---------------------------------------------------------------+
   static bool OwnsMagic(const long positionMagic, const long magicBase)
     {
      return CTradeExecutor::MagicOwned(positionMagic, magicBase);
     }

   int  ManagedCount() const { return m_count; }

   bool IsTicketManaged(const ulong ticket) const { return (IndexOf(ticket)>=0); }

   bool Forget(const ulong ticket)
     {
      int i=IndexOf(ticket);
      if(i<0) return false;
      RemoveAt(i);
      return true;
     }

   //+---------------------------------------------------------------+
   //| Per-position management (spec §5).                             |
   //|                                                               |
   //|  Order of steps: protection -> partial close -> break-even ->  |
   //|  trailing. At most ONE broker modification is sent per call, so  |
   //|  two overlapping rules can never send conflicting stops in the   |
   //|  same tick.                                                    |
   //|  Returns true when a modification was ATTEMPTED.               |
   //+---------------------------------------------------------------+
   bool ManagePosition(const ulong ticket, string &action)
     {
      action="";
      if(m_cfg==NULL || m_exec==NULL) return false;

      //--- broker is the source of truth: the position must exist
      if(!PositionSelectByTicket(ticket))
        {
         if(IndexOf(ticket)>=0) RemoveAt(IndexOf(ticket));
         action="position_missing";
         return false;
        }

      //--- EXE-012: never manage a foreign position
      if(!OwnsMagic(PositionGetInteger(POSITION_MAGIC), m_cfg.MagicBase))
        {
         action="foreign_magic";
         return false;
        }

      int i=IndexOf(ticket);
      if(i<0)
        {
         i=Register(ticket);
         if(i<0) return false;
        }

      //--- refresh the mirrored state from the broker
      string symbol=PositionGetString(POSITION_SYMBOL);
      ENUM_TRADE_SIDE side=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY
                            ? SIDE_BUY : SIDE_SELL);
      double entry=PositionGetDouble(POSITION_PRICE_OPEN);
      double sl   =PositionGetDouble(POSITION_SL);
      double volume=PositionGetDouble(POSITION_VOLUME);

      m_pos[i].symbol=symbol;
      m_pos[i].side=side;
      m_pos[i].entry=entry;
      if(m_pos[i].initialStop<=0.0 && sl>0.0)
        {
         m_pos[i].initialStop=sl;
         m_pos[i].riskDistance=MathAbs(entry-sl);
        }
      if(m_pos[i].riskDistance<=0.0 && m_pos[i].initialStop>0.0)
         m_pos[i].riskDistance=MathAbs(entry-m_pos[i].initialStop);

      double point=SymbolInfoDouble(symbol, SYMBOL_POINT);
      if(point<=0.0) { action="no_point"; return false; }
      double market=(side==SIDE_BUY ? SymbolInfoDouble(symbol, SYMBOL_BID)
                                    : SymbolInfoDouble(symbol, SYMBOL_ASK));
      if(market<=0.0) { action="no_quote"; return false; }

      //--- (1) PROTECTION FIRST: an unprotected position outranks every
      //    profit-taking rule.
      if(sl<=0.0)
        {
         double fallback=m_pos[i].initialStop;
         string det="";
         if(EnsureProtection(ticket, fallback, det))
           { action="protection_restored"; return true; }
         action="protection_failed:"+det;
         return true;                     // an action was attempted
        }

      //--- (2) PARTIAL CLOSE (only when configured) -----------------
      if(m_cfg.PartialClosePercent>0.0 && !m_pos[i].partialDone)
        {
         double triggerR=PartialTriggerR();
         if(triggerR<=0.0)
           {
            if(!m_pos[i].warnedNoTrigger)
              {
               m_pos[i].warnedNoTrigger=true;
               if(m_log!=NULL)
                  m_log.Warn("posmgr", "PartialClosePercent is set ("+
                             DoubleToString(m_cfg.PartialClosePercent,2)+
                             "%) but no R milestone (BreakEvenTriggerR/TrailingTriggerR) is "+
                             "configured; partial close stays inert for position "+
                             IntegerToString((long)ticket));
              }
           }
         else if(m_pos[i].riskDistance>0.0)
           {
            double r=ProfitR(side, entry, market, m_pos[i].riskDistance);
            if(r>=triggerR)
              {
               double step=SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
               double vmin=SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
               double target=RoundDownVolume(volume*m_cfg.PartialClosePercent/100.0, step);
               if(target<=0.0 || target<vmin-1e-8 || target>=volume-1e-8)
                 {
                  // A partial close that would breach the broker minimum (or
                  // that equals the whole position) is skipped, never rounded
                  // UP: raising volume is forbidden by the execution contract.
                  m_pos[i].partialDone=true;
                  if(m_log!=NULL)
                     m_log.Warn("posmgr", "partial close skipped for position "+
                                IntegerToString((long)ticket)+": computed volume "+
                                DoubleToString(target,8)+" is not tradable (min="+
                                DoubleToString(vmin,8)+", position="+DoubleToString(volume,8)+")");
                 }
               else
                 {
                  string det="";
                  if(m_exec.PartialClose(symbol, ticket, target, 0.0, det))
                    {
                     m_pos[i].partialDone=true;
                     action="partial_close "+DoubleToString(target,2);
                     return true;
                    }
                  if(m_log!=NULL)
                     m_log.Error("posmgr", "partial close failed for position "+
                                 IntegerToString((long)ticket)+": "+det);
                 }
              }
           }
        }

      //--- (3) BREAK-EVEN (only when configured) -------------------
      if(m_cfg.BreakEvenTriggerR>0.0 && m_pos[i].riskDistance>0.0)
        {
         double r=ProfitR(side, entry, market, m_pos[i].riskDistance);
         if(r>=m_cfg.BreakEvenTriggerR)
           {
            double desired=(side==SIDE_BUY
                            ? entry+m_cfg.BreakEvenOffsetPoints*point
                            : entry-m_cfg.BreakEvenOffsetPoints*point);
            if(Improves(side, sl, desired, market, point, SMC_PM_MIN_IMPROVEMENT_POINTS))
              {
               string det="";
               bool ok=ProtectOrClose(ticket, desired, det);
               if(ok) m_pos[i].breakEvenDone=true;
               action=(ok ? "break_even" : "break_even_failed")+" "+det;
               return true;
              }
           }
        }

      //--- (4) TRAILING (only when configured) --------------------
      if(m_cfg.TrailingTriggerR>0.0 && m_cfg.TrailingDistancePoints>0.0 && m_pos[i].riskDistance>0.0)
        {
         double r=ProfitR(side, entry, market, m_pos[i].riskDistance);
         if(r>=m_cfg.TrailingTriggerR)
           {
            double desired=(side==SIDE_BUY
                            ? market-m_cfg.TrailingDistancePoints*point
                            : market+m_cfg.TrailingDistancePoints*point);
            if(Improves(side, sl, desired, market, point, SMC_PM_MIN_IMPROVEMENT_POINTS))
              {
               string det="";
               bool ok=ProtectOrClose(ticket, desired, det);
               action=(ok ? "trail" : "trail_failed")+" "+det;
               return true;
              }
           }
        }

      return false;
     }

   //+---------------------------------------------------------------+
   //| Reconcile the manager against real broker positions.            |
   //|                                                               |
   //|  Detects positions that vanished (closed / closed by SL or by   |
   //|  the broker) and positions that appeared (scale-in, manual      |
   //|  reopen, or a restart). Returns the number of state changes.    |
   //|  symbol="" means "every symbol of this EA".                    |
   //+---------------------------------------------------------------+
   int Reconcile(const string symbol, const long magic)
     {
      int changes=0;

      //--- 1) managed positions that no longer exist
      for(int i=m_count-1; i>=0; i--)
        {
         ulong ticket=m_pos[i].ticket;
         if(PositionSelectByTicket(ticket))
           {
            string sym=PositionGetString(POSITION_SYMBOL);
            if(StringLen(symbol)>0 && sym!=symbol) continue;
            if(!OwnsMagic(PositionGetInteger(POSITION_MAGIC), magic))
              {
               if(m_log!=NULL)
                  m_log.Warn("posmgr", "position "+IntegerToString((long)ticket)+
                             " is no longer owned by this EA; dropping it from management");
               RemoveAt(i);
               changes++;
              }
            continue;
           }
         if(m_log!=NULL)
            m_log.Info("posmgr", "position "+IntegerToString((long)ticket)+" ("+
                       m_pos[i].symbol+") vanished: closed by broker/SL/TP or by the user");
         RemoveAt(i);
         changes++;
        }

      //--- 2) broker positions we do not manage yet
      int total=PositionsTotal();
      for(int p=0; p<total; p++)
        {
         ulong ticket=PositionGetTicket(p);
         if(ticket==0) continue;
         string sym=PositionGetString(POSITION_SYMBOL);
         if(StringLen(symbol)>0 && sym!=symbol) continue;
         if(!OwnsMagic(PositionGetInteger(POSITION_MAGIC), magic)) continue;
         if(IndexOf(ticket)>=0) continue;
         if(Register(ticket)>=0)
           {
            changes++;
            if(m_log!=NULL)
               m_log.Info("posmgr", "new position discovered: "+IntegerToString((long)ticket)+
                          " "+sym);
           }
        }
      return changes;
     }

   //+---------------------------------------------------------------+
   //| Restore protection on a single position.                       |
   //|                                                               |
   //|  Returns true when the position is protected (it already was,   |
   //|  or the stop was restored). Returns false when it could not be   |
   //|  protected — in which case ProtectOrClose() has already closed   |
   //|  an unprotected position or kept an existing valid stop.         |
   //|  `fallbackStop` is the caller's last known stop; 0 means "none    |
   //|  known" and no stop is invented.                                |
   //+---------------------------------------------------------------+
   bool EnsureProtection(const ulong ticket, const double fallbackStop, string &detail)
     {
      detail="";
      if(m_cfg==NULL || m_exec==NULL) { detail="position manager not initialised"; return false; }
      if(!PositionSelectByTicket(ticket))
        {
         detail="position "+IntegerToString((long)ticket)+" not found";
         return false;
        }
      if(!OwnsMagic(PositionGetInteger(POSITION_MAGIC), m_cfg.MagicBase))
        {
         detail="position "+IntegerToString((long)ticket)+" is not owned by this EA";
         return false;
        }

      bool   isBuy=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY);
      double entry=PositionGetDouble(POSITION_PRICE_OPEN);
      double sl   =PositionGetDouble(POSITION_SL);
      string symbol=PositionGetString(POSITION_SYMBOL);

      if(sl>0.0)
        {
         detail="already protected (sl="+DoubleToString(sl,8)+")";
         return true;
        }

      //--- ENGINEERING DECISION (execution rule 3): when no protective stop can
      //    be established at all — not even from the last known stop — the
      //    position is CLOSED rather than left exposed. Between "unprotected"
      //    and "closed", closed is the only state whose maximum loss is known.
      //    A stop is never invented, and this is logged at ERROR level.
      if(!MathIsValidNumber(fallbackStop) || fallbackStop<=0.0)
        {
         detail="position is UNPROTECTED and no fallback stop is known";
         if(m_log!=NULL)
            m_log.Error("posmgr", "position "+IntegerToString((long)ticket)+" "+symbol+
                        " is UNPROTECTED and no fallback stop is available: closing it");
         string closeDetail="";
         if(m_exec.ClosePosition(symbol, ticket, closeDetail))
           {
            detail=detail+"; position CLOSED to avoid an unprotected position";
            RemoveAt(IndexOf(ticket));
           }
         else
            detail=detail+"; CLOSE FAILED: "+closeDetail;
         return false;
        }

      //--- the fallback must be usable at the current market price
      double market=(isBuy ? SymbolInfoDouble(symbol, SYMBOL_BID)
                           : SymbolInfoDouble(symbol, SYMBOL_ASK));
      if(!Improves((isBuy?SIDE_BUY:SIDE_SELL), 0.0, fallbackStop, market,
                   SymbolInfoDouble(symbol, SYMBOL_POINT), 0.0))
        {
         detail="fallback stop "+DoubleToString(fallbackStop,8)+
                " is not usable at the current market price "+DoubleToString(market,8);
         if(m_log!=NULL)
            m_log.Error("posmgr", "position "+IntegerToString((long)ticket)+" "+symbol+" "+
                        detail+": closing the unprotected position");
         string closeDetail2="";
         if(m_exec.ClosePosition(symbol, ticket, closeDetail2))
           {
            detail=detail+"; position CLOSED to avoid an unprotected position";
            RemoveAt(IndexOf(ticket));
           }
         else
            detail=detail+"; CLOSE FAILED: "+closeDetail2;
         return false;
        }

      bool ok=ProtectOrClose(ticket, fallbackStop, detail);
      if(ok)
        {
         int i=IndexOf(ticket);
         if(i>=0) m_pos[i].lastStopSent=fallbackStop;
        }
      return ok;
     }

   //+---------------------------------------------------------------+
   //| Aggregate open risk for a campaign (used by the risk engine).   |
   //|                                                               |
   //|  Only positions of this EA are counted. A position WITHOUT a     |
   //|  stop has no quantifiable loss, so it contributes 0 here and is  |
   //|  surfaced through SumOpenRisk()'s `unprotectedCount`; call        |
   //|  EnsureProtection() first — the risk engine must not treat an    |
   //|  unprotected position as risk-free.                            |
   //+---------------------------------------------------------------+
   double SumOpenRisk(const string symbol, const long magic, int &unprotectedCount)
     {
      unprotectedCount=0;
      double total=0.0;
      int totalPos=PositionsTotal();
      for(int p=0; p<totalPos; p++)
        {
         ulong ticket=PositionGetTicket(p);
         if(ticket==0) continue;
         string sym=PositionGetString(POSITION_SYMBOL);
         if(StringLen(symbol)>0 && sym!=symbol) continue;
         if(!OwnsMagic(PositionGetInteger(POSITION_MAGIC), magic)) continue;

         double sl=PositionGetDouble(POSITION_SL);
         if(sl<=0.0) { unprotectedCount++; continue; }
         double entry=PositionGetDouble(POSITION_PRICE_OPEN);
         double vol  =PositionGetDouble(POSITION_VOLUME);
         ENUM_TRADE_SIDE side=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY
                               ? SIDE_BUY : SIDE_SELL);
         total+=RiskMoneyForPosition(sym, side, entry, sl, vol);
        }
      return total;
     }

   double SumOpenRiskMoney(const string symbol, const long magic)
     {
      int unprotected=0;
      double total=SumOpenRisk(symbol, magic, unprotected);
      if(unprotected>0 && m_log!=NULL)
         m_log.Warn("posmgr", IntegerToString(unprotected)+" position(s) without a protective "+
                    "stop are excluded from the open-risk total for '"+(symbol==""?"*":symbol)+
                    "'; EnsureProtection() must run first");
      return total;
     }

   //--- trading state of a position, for the dashboard / journal
   bool DescribeTicket(const ulong ticket, string &out) const
     {
      out="";
      if(!PositionSelectByTicket(ticket)) return false;
      out = IntegerToString((long)ticket)+" "+PositionGetString(POSITION_SYMBOL)+
            " "+(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY?"BUY":"SELL")+
            " vol="+DoubleToString(PositionGetDouble(POSITION_VOLUME),2)+
            " open="+DoubleToString(PositionGetDouble(POSITION_PRICE_OPEN),8)+
            " sl="+DoubleToString(PositionGetDouble(POSITION_SL),8)+
            " tp="+DoubleToString(PositionGetDouble(POSITION_TP),8)+
            " magic="+IntegerToString(PositionGetInteger(POSITION_MAGIC));
      return true;
     }
  };

#endif // SMC_POSITION_MANAGER_MQH
//+------------------------------------------------------------------+
