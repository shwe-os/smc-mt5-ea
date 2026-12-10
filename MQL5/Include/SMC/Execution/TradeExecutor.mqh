//+------------------------------------------------------------------+
//|                                               TradeExecutor.mqh  |
//|  SMC Multi-Symbol EA — broker interaction (spec §4, §5).          |
//|                                                                  |
//|  This is the ONLY place in the EA that calls OrderSend(). Every    |
//|  function here obeys the execution contract:                      |
//|                                                                  |
//|   1. NO ORDER WITHOUT A VALID PROTECTIVE STOP. request.sl is       |
//|      always set from the risk plan; a plan without a usable stop   |
//|      is rejected with REJ_INVALID_STOP_LOSS before any request is  |
//|      built.                                                       |
//|   2. THE BROKER RESULT IS THE SOURCE OF TRUTH. Nothing here         |
//|      assumes that a send succeeded: success is only reported when   |
//|      the broker retcode says DONE / DONE_PARTIAL, and the          |
//|      resulting position volume is re-read from the terminal.       |
//|   3. FILLING MODE IS NEVER ASSUMED. The mode is negotiated from     |
//|      SYMBOL_FILLING_MODE and, if the broker still answers          |
//|      TRADE_RETCODE_INVALID_FILL, every other advertised mode is    |
//|      tried once.                                                   |
//|   4. POSITIONS OF OTHER EAs ARE NEVER TOUCHED (EXE-012): every      |
//|      modify / close path filters on the SMC magic partition        |
//|      (magic == base or base + strategy id, see Constants.mqh).     |
//|   5. VOLUME IS NEVER RAISED. Volume is rounded DOWN to the broker  |
//|      step; if that falls below the broker minimum the request is    |
//|      rejected rather than silently increasing risk.                |
//+------------------------------------------------------------------+
#ifndef SMC_TRADE_EXECUTOR_MQH
#define SMC_TRADE_EXECUTOR_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Constants.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Execution/OrderValidator.mqh>

//--- ORDER COMMENT LIMIT: MT5 truncates order comments to 31 characters.
#define SMC_EXEC_COMMENT_MAX   31

//+------------------------------------------------------------------+
//| CTradeExecutor                                                   |
//+------------------------------------------------------------------+
class CTradeExecutor
  {
private:
   CSMCLogger *m_log;
   long        m_magic;

   //--- ENGINEERING DECISION: the API of this class is fixed to
   //    Init(log, magic), so the close slippage tolerance cannot come from
   //    CSMCConfig at construction time. It defaults to 0 ("broker decides")
   //    and the wiring layer should call SetCloseSlippagePoints(
   //    cfg.MaxSlippagePoints). No default trading rule is invented here.
   int         m_closeSlippage;

   //--- cached filling mode (one symbol per executor instance is the normal
   //    case; the cache is invalidated when the symbol changes)
   string      m_fillSymbol;
   ENUM_ORDER_TYPE_FILLING m_fillMode;
   bool        m_fillCached;

   //--- round a volume DOWN to the broker step. Never rounds up: rounding up
   //    would breach the risk budget (rule 2 of the execution contract).
   static double RoundDownVolume(const double volume, const SSymbolSpecs &specs)
     {
      if(specs.volumeStep<=0.0) return volume;
      double steps=MathFloor(volume/specs.volumeStep+1e-9);
      return NormalizeDouble(steps*specs.volumeStep, 8);
     }

   //--- read the LIVE broker constraints at send time. The executor cannot
   //    receive an SSymbolSpecs (fixed API) and broker constraints may change
   //    between planning and sending, so they are re-read here on purpose.
   static bool ReadSpecs(const string symbol, SSymbolSpecs &out)
     {
      ZeroMemory(out);
      if(StringLen(symbol)==0) return false;
      if(!(bool)SymbolInfoInteger(symbol, SYMBOL_EXIST)) return false;

      out.digits           = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      out.tickSize         = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      out.tickValue        = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
      out.tickValueProfit  = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_PROFIT);
      out.tickValueLoss    = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
      out.contractSize     = SymbolInfoDouble(symbol, SYMBOL_TRADE_CONTRACT_SIZE);
      out.volumeMin        = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
      out.volumeMax        = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
      out.volumeStep       = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
      out.stopsLevelPoints = (int)SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
      out.freezeLevelPoints= (int)SymbolInfoInteger(symbol, SYMBOL_TRADE_FREEZE_LEVEL);
      out.spreadPoints     = (int)SymbolInfoInteger(symbol, SYMBOL_SPREAD);
      out.tradeMode        = SymbolInfoInteger(symbol, SYMBOL_TRADE_MODE);
      out.currencyProfit   = SymbolInfoString(symbol, SYMBOL_CURRENCY_PROFIT);
      out.currencyMargin   = SymbolInfoString(symbol, SYMBOL_CURRENCY_MARGIN);

      MqlTick tick;
      if(SymbolInfoTick(symbol, tick)) { out.ask=tick.ask; out.bid=tick.bid; }

      double point=SymbolInfoDouble(symbol, SYMBOL_POINT);
      out.point=(point>0.0 ? point : out.tickSize);

      out.valid=(out.tickSize>0.0 && out.volumeStep>0.0 && out.volumeMin>0.0 &&
                 out.volumeMax>=out.volumeMin && out.point>0.0);
      return out.valid;
     }

   //--- map a broker retcode onto the project's rejection vocabulary.
   //    ENGINEERING DECISION: retcodes that have no dedicated REJ_* value
   //    (requote, price moved, timeout, connection loss) map to REJ_NONE and
   //    the raw retcode is carried in `detail`; IsRetryableRetcode() tells the
   //    caller whether a resend is meaningful.
   static ENUM_REJECT_REASON MapRetcode(const uint rc)
     {
      switch((int)rc)
        {
         case TRADE_RETCODE_NO_MONEY:        return REJ_INSUFFICIENT_MARGIN;
         case TRADE_RETCODE_INVALID_STOPS:   return REJ_STOP_DISTANCE_INVALID;
         case TRADE_RETCODE_INVALID_VOLUME:  return REJ_VOLUME_INVALID;
         case TRADE_RETCODE_INVALID_FILL:    return REJ_INVALID_CONFIGURATION;
         case TRADE_RETCODE_TRADE_DISABLED:  return REJ_TRADING_DISABLED;
         case TRADE_RETCODE_MARKET_CLOSED:   return REJ_SYMBOL_TRADE_MODE;
         case TRADE_RETCODE_LONG_ONLY:       return REJ_SYMBOL_TRADE_MODE;
         case TRADE_RETCODE_SHORT_ONLY:      return REJ_SYMBOL_TRADE_MODE;
         case TRADE_RETCODE_CLOSE_ONLY:      return REJ_SYMBOL_TRADE_MODE;
         case TRADE_RETCODE_FROZEN:          return REJ_STOP_DISTANCE_INVALID;
         default:                            return REJ_NONE;
        }
     }

public:
   CTradeExecutor()
     {
      m_log=NULL;
      m_magic=0;
      m_closeSlippage=0;
      m_fillSymbol="";
      m_fillMode=ORDER_FILLING_RETURN;
      m_fillCached=false;
     }

   void Init(CSMCLogger *log, const long magic)
     {
      m_log=log;
      m_magic=magic;
      m_closeSlippage=0;
      m_fillSymbol="";
      m_fillCached=false;
     }

   void SetCloseSlippagePoints(const int points)
     {
      m_closeSlippage=(points>0 ? points : 0);
     }

   long Magic() const { return m_magic; }

   //+---------------------------------------------------------------+
   //| Magic partition (EXE-012)                                     |
   //|                                                               |
   //|  Constants.mqh: "Campaign magic = base + strategy id, so       |
   //|  unrelated positions are never touched." ENTRY_TYPE ids are     |
   //|  1..3, so the magics owned by this EA are                         |
   //|      base + 1 .. base + ENTRY_TYPE_3   (and `base` itself, which  |
   //|  can never be produced by MagicForStrategy for a real setup).    |
   //|  Anything else belongs to another EA / a manual trade.           |
   //+---------------------------------------------------------------+
   static bool MagicOwned(const long positionMagic, const long magic)
     {
      if(positionMagic<=0 || magic<=0) return false;
      if(positionMagic==magic) return true;
      return (positionMagic>magic && positionMagic<=magic+(long)ENTRY_TYPE_3);
     }

   //--- broker success codes for a market DEAL
   static bool IsSuccessRetcode(const uint rc)
     {
      return (rc==(uint)TRADE_RETCODE_DONE || rc==(uint)TRADE_RETCODE_DONE_PARTIAL);
     }

   //--- transient broker conditions where a resend can succeed
   static bool IsRetryableRetcode(const uint rc)
     {
      switch((int)rc)
        {
         case TRADE_RETCODE_REQUOTE:
         case TRADE_RETCODE_PRICE_CHANGED:
         case TRADE_RETCODE_PRICE_OFF:
         case TRADE_RETCODE_TIMEOUT:
         case TRADE_RETCODE_CONNECTION:
         case TRADE_RETCODE_TOO_MANY_REQUESTS:
            return true;
         default:
            return false;
        }
     }

   static string RetcodeText(const uint rc)
     {
      return "retcode="+IntegerToString((int)rc);
     }

   //+---------------------------------------------------------------+
   //| Filling-mode negotiation (never assume ORDER_FILLING_FOK)      |
   //|                                                               |
   //|  SYMBOL_FILLING_MODE is a bit mask of the modes the broker     |
   //|  accepts for this symbol. Market orders accept FOK / IOC;       |
   //|  RETURN is the terminal-level fallback for symbols that          |
   //|  advertise neither (e.g. some exchange CFDs).                   |
   //+---------------------------------------------------------------+
   static ENUM_ORDER_TYPE_FILLING ResolveFillingMode(const string symbol)
     {
      if(StringLen(symbol)==0) return ORDER_FILLING_RETURN;
      int flags=(int)SymbolInfoInteger(symbol, SYMBOL_FILLING_MODE);
      if((flags & (int)SYMBOL_FILLING_FOK)!=0) return ORDER_FILLING_FOK;
      if((flags & (int)SYMBOL_FILLING_IOC)!=0) return ORDER_FILLING_IOC;
      // Neither advertised: RETURN is the only mode the server may accept.
      return ORDER_FILLING_RETURN;
     }

   //--- per-instance cached filling mode (SymbolInfoInteger is not free and
   //    the mode never changes for a symbol at runtime)
   ENUM_ORDER_TYPE_FILLING FillingMode(const string symbol)
     {
      if(m_fillCached && m_fillSymbol==symbol) return m_fillMode;
      m_fillSymbol=symbol;
      m_fillMode=ResolveFillingMode(symbol);
      m_fillCached=true;
      return m_fillMode;
     }

private:
   //--- send one DEAL request; OrderCheck first, then OrderSend, plus the
   //    explicit INVALID_FILL retry. Broker result is authoritative.
   bool SendDeal(MqlTradeRequest &req, MqlTradeResult &res,
                 ENUM_REJECT_REASON &reason, string &detail)
     {
      reason=REJ_NONE;
      detail="";

      MqlTradeCheckResult chk;
      ZeroMemory(chk);
      if(!OrderCheck(req, chk))
        {
         reason=MapRetcode(chk.retcode);
         detail="OrderCheck rejected: "+RetcodeText(chk.retcode)+
                (StringLen(chk.comment)>0 ? (" comment="+chk.comment) : "");
         if(m_log!=NULL) m_log.Warn("exec", req.symbol+" "+detail);
         return false;
        }

      ZeroMemory(res);
      bool sent=OrderSend(req, res);

      //--- explicit filling-mode negotiation: a broker that rejects the
      //    selected mode gets one attempt per other advertised mode.
      if(!sent || res.retcode==(uint)TRADE_RETCODE_INVALID_FILL)
        {
         ENUM_ORDER_TYPE_FILLING alts[3];
         int n=0;
         int flags=(int)SymbolInfoInteger(req.symbol, SYMBOL_FILLING_MODE);
         if(req.type_filling!=ORDER_FILLING_FOK && (flags & (int)SYMBOL_FILLING_FOK)!=0)
            alts[n++]=ORDER_FILLING_FOK;
         if(req.type_filling!=ORDER_FILLING_IOC && (flags & (int)SYMBOL_FILLING_IOC)!=0)
            alts[n++]=ORDER_FILLING_IOC;
         if(req.type_filling!=ORDER_FILLING_RETURN) alts[n++]=ORDER_FILLING_RETURN;

         for(int i=0; i<n; i++)
           {
            req.type_filling=alts[i];
            ZeroMemory(res);
            sent=OrderSend(req, res);
            if(sent && IsSuccessRetcode(res.retcode))
              {
               m_fillSymbol=req.symbol;
               m_fillMode=alts[i];
               m_fillCached=true;
               if(m_log!=NULL)
                  m_log.Warn("exec", req.symbol+" filling mode negotiated: retried with "+
                             EnumToString(alts[i])+" -> "+RetcodeText(res.retcode));
               return true;
              }
            if(sent && !IsSuccessRetcode(res.retcode) && !IsRetryableRetcode(res.retcode))
               break;   // a real rejection: trying other modes cannot help
           }
         if(!sent)
           {
            reason=REJ_NONE;
            detail="OrderSend failed without a trade result (last error="+
                   IntegerToString(GetLastError())+")";
            if(m_log!=NULL) m_log.Error("exec", req.symbol+" "+detail);
            return false;
           }
        }

      if(!sent)
        {
         reason=REJ_NONE;
         detail="OrderSend returned false (last error="+IntegerToString(GetLastError())+")";
         if(m_log!=NULL) m_log.Error("exec", req.symbol+" "+detail);
         return false;
        }

      if(!IsSuccessRetcode(res.retcode))
        {
         reason=MapRetcode(res.retcode);
         detail="broker rejected the order: "+RetcodeText(res.retcode)+
                (StringLen(res.comment)>0 ? (" comment="+res.comment) : "")+
                (IsRetryableRetcode(res.retcode) ? " [retryable]" : "");
         if(m_log!=NULL) m_log.Error("exec", req.symbol+" "+detail);
         return false;
        }
      return true;
     }

   //--- shared close path (partial and full)
   bool SendClose(const string symbol, const ulong positionTicket, const double volume,
                  const double price, string &detail)
     {
      detail="";
      if(m_log==NULL) { detail="executor not initialised"; return false; }
      if(!PositionSelectByTicket(positionTicket))
        {
         detail="position "+IntegerToString((long)positionTicket)+" not found";
         if(m_log!=NULL) m_log.Error("exec", detail);
         return false;
        }

      long posMagic=PositionGetInteger(POSITION_MAGIC);
      if(!MagicOwned(posMagic, m_magic))
        {
         detail="refusing to close position "+IntegerToString((long)positionTicket)+
                ": magic "+IntegerToString(posMagic)+" is not owned by this EA";
         if(m_log!=NULL) m_log.Error("exec", detail);
         return false;
        }

      string posSymbol=PositionGetString(POSITION_SYMBOL);
      if(StringLen(symbol)>0 && symbol!=posSymbol)
        {
         detail="symbol mismatch: requested '"+symbol+"' but position is '"+posSymbol+"'";
         if(m_log!=NULL) m_log.Error("exec", detail);
         return false;
        }

      SSymbolSpecs specs;
      if(!ReadSpecs(posSymbol, specs)) { detail="broker constraints unavailable for "+posSymbol; return false; }

      bool isBuy=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY);
      double posVolume=PositionGetDouble(POSITION_VOLUME);
      double v=(MathIsValidNumber(volume) && volume>0.0 ? volume : posVolume);

      //--- never raise the volume, round down to the broker step
      v=RoundDownVolume(v, specs);
      if(v<=0.0 || v<specs.volumeMin-1e-8)
        {
         detail="close volume "+DoubleToString(v,8)+" is below the broker minimum "+
                DoubleToString(specs.volumeMin,8);
         if(m_log!=NULL) m_log.Error("exec", detail);
         return false;
        }
      if(v>posVolume+1e-8) v=posVolume;          // never request more than exists

      //--- price: caller supplied, else the live executable side
      double px=price;
      if(!MathIsValidNumber(px) || px<=0.0)
         px=(isBuy ? specs.bid : specs.ask);
      if(px<=0.0) { detail="no live quote to close position"; return false; }

      MqlTradeRequest req;
      ZeroMemory(req);
      req.action      = TRADE_ACTION_DEAL;
      req.symbol      = posSymbol;
      req.position    = positionTicket;
      req.volume      = v;
      req.type        = (isBuy ? ORDER_TYPE_SELL : ORDER_TYPE_BUY);
      req.price       = NormalizeDouble(px, specs.digits);
      req.deviation   = m_closeSlippage;
      req.magic       = m_magic;
      req.type_filling= FillingMode(posSymbol);
      req.type_time   = ORDER_TIME_GTC;
      req.comment     = "SMC close";

      ENUM_REJECT_REASON reason=REJ_NONE;
      MqlTradeResult res;
      if(!SendDeal(req, res, reason, detail)) return false;

      if(m_log!=NULL)
         m_log.Journal(0, posSymbol, ENTRY_TYPE_NONE, (isBuy?SIDE_BUY:SIDE_SELL), "CLOSE_CONFIRMED",
                       positionTicket, res.volume, res.price, 0.0, 0.0, CAMP_CLOSING,
                       "deal="+IntegerToString((long)res.deal)+" vol="+DoubleToString(res.volume,2));
      return true;
     }

public:
   //+---------------------------------------------------------------+
   //| Market order with an attached protective stop (rule 1)         |
   //+---------------------------------------------------------------+
   bool ExecuteMarket(const string symbol, const SRiskPlan &plan, const int slippagePoints,
                      const string comment, ulong &ticket, ulong &dealTicket,
                      double &filledVolume, ENUM_REJECT_REASON &reason, string &detail)
     {
      ticket=0;
      dealTicket=0;
      filledVolume=0.0;
      reason=REJ_NONE;
      detail="";

      if(m_log==NULL)
        { reason=REJ_INVALID_CONFIGURATION; detail="executor not initialised"; return false; }
      if(StringLen(symbol)==0)
        { reason=REJ_INVALID_CONFIGURATION; detail="empty symbol"; return false; }

      //--- HARD GATE: no order may be placed without a valid stop-loss plan.
      if(!plan.valid || !MathIsValidNumber(plan.stopPrice) || plan.stopPrice<=0.0)
        {
         reason=REJ_INVALID_STOP_LOSS;
         detail="refusing to send an order without a protective stop (plan.valid="+
                (plan.valid?"true":"false")+" stop="+DoubleToString(plan.stopPrice,8)+")";
         m_log.Error("exec", symbol+" "+detail);
         return false;
        }
      if(plan.side!=SIDE_BUY && plan.side!=SIDE_SELL)
        { reason=REJ_INVALID_STOP_LOSS; detail="plan side is not BUY/SELL"; m_log.Error("exec", detail); return false; }
      if(!MathIsValidNumber(plan.volume) || plan.volume<=0.0)
        { reason=REJ_VOLUME_INVALID; detail="plan volume is invalid"; m_log.Error("exec", detail); return false; }

      //--- live broker constraints (re-read: they can change at any time)
      SSymbolSpecs specs;
      if(!ReadSpecs(symbol, specs))
        {
         reason=REJ_INVALID_CONFIGURATION;
         detail="broker constraints unavailable for "+symbol;
         m_log.Error("exec", detail);
         return false;
        }
      if(specs.ask<=0.0 || specs.bid<=0.0)
        {
         reason=REJ_HISTORY_NOT_READY;
         detail="no live quote for "+symbol;
         m_log.Error("exec", detail);
         return false;
        }

      bool   isBuy=(plan.side==SIDE_BUY);
      double price=(isBuy ? specs.ask : specs.bid);
      bool   hasTp=(MathIsValidNumber(plan.takeProfitPrice) && plan.takeProfitPrice>0.0);

      //--- the plan may have gone stale since validation: re-check the stop
      //    against the price that would actually fill, not against the plan.
      if(!COrderValidator::StopSideOk(plan.side, price, plan.stopPrice,
                                      plan.takeProfitPrice, hasTp))
        {
         reason=REJ_INVALID_STOP_LOSS;
         detail="stop "+DoubleToString(plan.stopPrice,8)+" is not protective at the current price "+
                DoubleToString(price,8);
         m_log.Error("exec", symbol+" "+detail);
         return false;
        }

      int reqPts=0, actPts=0;
      if(!COrderValidator::StopDistanceOk(specs, price, plan.stopPrice, reqPts, actPts))
        {
         reason=REJ_STOP_DISTANCE_INVALID;
         detail="stop distance "+IntegerToString(actPts)+"pt < broker minimum "+
                IntegerToString(reqPts)+"pt";
         m_log.Error("exec", symbol+" "+detail);
         return false;
        }

      //--- volume: round DOWN, never raise (rule 2)
      double volume=RoundDownVolume(plan.volume, specs);
      string volDetail="";
      if(!COrderValidator::VolumeShapeOk(volume, specs, volDetail))
        {
         reason=REJ_VOLUME_INVALID;
         detail="volume "+DoubleToString(plan.volume,8)+" -> "+DoubleToString(volume,8)+": "+volDetail;
         m_log.Error("exec", symbol+" "+detail);
         return false;
        }

      MqlTradeRequest req;
      ZeroMemory(req);
      req.action      = TRADE_ACTION_DEAL;
      req.symbol      = symbol;
      req.volume      = volume;
      req.type        = (isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
      req.price       = NormalizeDouble(price, specs.digits);
      req.sl          = NormalizeDouble(plan.stopPrice, specs.digits);   // mandatory
      req.tp          = (hasTp ? NormalizeDouble(plan.takeProfitPrice, specs.digits) : 0.0);
      req.deviation   = (slippagePoints>0 ? slippagePoints : 0);
      req.magic       = m_magic;
      req.comment     = (StringLen(comment)>SMC_EXEC_COMMENT_MAX
                         ? StringSubstr(comment, 0, SMC_EXEC_COMMENT_MAX) : comment);
      req.type_filling= FillingMode(symbol);
      req.type_time   = ORDER_TIME_GTC;
      req.expiration  = 0;

      MqlTradeResult res;
      if(!SendDeal(req, res, reason, detail))
         return false;                                     // reason/detail already set

      //--- broker-confirmed success only
      dealTicket=res.deal;
      ticket=res.order;
      filledVolume=(res.volume>0.0 ? res.volume : volume);

      //--- never assume: re-read the resulting position from the terminal.
      if(PositionSelectByTicket(ticket))
        {
         filledVolume=PositionGetDouble(POSITION_VOLUME);
        }
      else if(PositionSelect(symbol))
        {
         if(PositionGetInteger(POSITION_MAGIC)==m_magic)
           {
            ticket=(ulong)PositionGetInteger(POSITION_TICKET);
            filledVolume=PositionGetDouble(POSITION_VOLUME);
           }
         else
            m_log.Warn("exec", symbol+" order confirmed but the visible position belongs to magic "+
                       IntegerToString(PositionGetInteger(POSITION_MAGIC)));
        }
      else
         m_log.Warn("exec", symbol+" order confirmed (order="+IntegerToString((long)ticket)+
                    " deal="+IntegerToString((long)dealTicket)+
                    ") but the position is not visible yet: caller must reconcile");

      m_log.Journal(0, symbol, ENTRY_TYPE_NONE, plan.side, "OPEN_CONFIRMED", ticket,
                    filledVolume, res.price, plan.stopPrice, plan.riskMoney,
                    CAMP_INITIAL_ENTRY,
                    "deal="+IntegerToString((long)dealTicket)+" retcode="+
                    IntegerToString((int)res.retcode)+" planned="+DoubleToString(plan.volume,2));
      if(res.retcode==(uint)TRADE_RETCODE_DONE_PARTIAL)
         m_log.Warn("exec", symbol+" PARTIAL FILL: requested "+DoubleToString(volume,2)+
                    " got "+DoubleToString(filledVolume,2)+
                    " (broker result is authoritative; residual volume was not executed)");
      return true;
     }

   //+---------------------------------------------------------------+
   //| Modify the protective stop of an existing position.            |
   //|                                                               |
   //|  ENGINEERING DECISION (newTp): newTp <= 0 means "keep the       |
   //|  position's current take profit". Removing a TP by accident is  |
   //|  harmless, but the reverse (wiping a TP while repositioning a   |
   //|  stop) is not, and the callers in PositionManager only ever     |
   //|  care about the stop.                                          |
   //|                                                               |
   //|  ENGINEERING DECISION (clamping): if the requested stop is      |
   //|  closer to the market than the broker's stops/freeze level, the  |
   //|  stop is CLAMPED to the nearest legal distance (away from the    |
   //|  market, i.e. safer) and the clamp is logged at WARN. The        |
   //|  alternative — asking the broker and failing — would leave the   |
   //|  position with a worse stop for one more tick.                  |
   //+---------------------------------------------------------------+
   bool ModifyStop(const ulong positionTicket, const double newStop, const double newTp,
                   string &detail)
     {
      detail="";
      if(m_log==NULL) { detail="executor not initialised"; return false; }
      if(!PositionSelectByTicket(positionTicket))
        {
         detail="position "+IntegerToString((long)positionTicket)+" not found";
         m_log.Error("exec", detail);
         return false;
        }

      //--- EXE-012: never touch a position owned by somebody else
      long posMagic=PositionGetInteger(POSITION_MAGIC);
      if(!MagicOwned(posMagic, m_magic))
        {
         detail="refusing to modify position "+IntegerToString((long)positionTicket)+
                ": magic "+IntegerToString(posMagic)+" is not owned by this EA";
         m_log.Error("exec", detail);
         return false;
        }

      if(!MathIsValidNumber(newStop) || newStop<=0.0)
        {
         detail="refusing to modify position "+IntegerToString((long)positionTicket)+
                ": new stop is invalid ("+DoubleToString(newStop,8)+
                ") — a position must never lose its protection";
         m_log.Error("exec", detail);
         return false;
        }

      string symbol=PositionGetString(POSITION_SYMBOL);
      SSymbolSpecs specs;
      if(!ReadSpecs(symbol, specs)) { detail="broker constraints unavailable for "+symbol; return false; }

      bool   isBuy=(PositionGetInteger(POSITION_TYPE)==POSITION_TYPE_BUY);
      double cur=(isBuy ? specs.bid : specs.ask);
      if(cur<=0.0) { detail="no live quote for "+symbol; return false; }

      double stop=newStop;
      //--- the stop must stay on the protective side of the market
      if(isBuy && !(stop<cur))
        {
         detail="stop "+DoubleToString(stop,8)+" is not below the current bid "+
                DoubleToString(cur,8);
         m_log.Error("exec", symbol+" "+detail);
         return false;
        }
      if(!isBuy && !(stop>cur))
        {
         detail="stop "+DoubleToString(stop,8)+" is not above the current ask "+
                DoubleToString(cur,8);
         m_log.Error("exec", symbol+" "+detail);
         return false;
        }

      //--- broker minimum distance (stops level and freeze level both make a
      //    level unusable when it is too close to the market)
      int minPts=specs.stopsLevelPoints;
      if(specs.freezeLevelPoints>minPts) minPts=specs.freezeLevelPoints;
      int distPts=(int)MathRound(MathAbs(cur-stop)/specs.point);
      if(minPts>0 && distPts<minPts)
        {
         double clamped=(isBuy ? cur-minPts*specs.point : cur+minPts*specs.point);
         m_log.Warn("exec", symbol+" stop "+DoubleToString(stop,8)+" ("+IntegerToString(distPts)+
                    "pt) is inside the broker minimum ("+IntegerToString(minPts)+
                    "pt); clamped to "+DoubleToString(clamped,8));
         stop=clamped;
         if(isBuy && !(stop<cur))      { detail="cannot clamp stop below the market"; return false; }
         if(!isBuy && !(stop>cur))     { detail="cannot clamp stop above the market"; return false; }
        }

      //--- take profit: keep the existing one unless a valid new one is given
      double curTp=PositionGetDouble(POSITION_TP);
      double tp=(MathIsValidNumber(newTp) && newTp>0.0 ? newTp : curTp);
      if(tp>0.0)
        {
         bool tpOk=(isBuy ? (tp>cur) : (tp<cur));
         if(!tpOk)
           {
            m_log.Warn("exec", symbol+" requested tp "+DoubleToString(newTp,8)+
                       " is not on the profit side of the market; keeping the existing tp "+
                       DoubleToString(curTp,8));
            tp=curTp;
           }
        }

      MqlTradeRequest req;
      ZeroMemory(req);
      req.action  = TRADE_ACTION_SLTP;
      req.symbol  = symbol;
      req.position= positionTicket;
      req.sl      = NormalizeDouble(stop, specs.digits);
      req.tp      = (tp>0.0 ? NormalizeDouble(tp, specs.digits) : 0.0);
      req.magic   = m_magic;

      MqlTradeResult res;
      ZeroMemory(res);
      bool sent=OrderSend(req, res);
      bool done=(sent && (res.retcode==(uint)TRADE_RETCODE_DONE ||
                          res.retcode==(uint)TRADE_RETCODE_NO_CHANGES));   // no change == already correct
      if(!done)
        {
         detail="SL/TP modify failed for position "+IntegerToString((long)positionTicket)+
                ": "+RetcodeText(res.retcode)+
                (StringLen(res.comment)>0 ? (" comment="+res.comment) : "")+
                (sent ? "" : (" lasterror="+IntegerToString(GetLastError())));
         m_log.Error("exec", symbol+" "+detail);
         return false;
        }

      if(m_log!=NULL)
         m_log.Journal(0, symbol, ENTRY_TYPE_NONE, (isBuy?SIDE_BUY:SIDE_SELL), "SL_MODIFIED",
                       positionTicket, PositionGetDouble(POSITION_VOLUME), cur, stop, 0.0,
                       CAMP_PROTECTED, "tp="+DoubleToString(tp,specs.digits));
      return true;
     }

   //--- partial close, broker-confirmed
   bool PartialClose(const string symbol, const ulong positionTicket, const double volume,
                     const double price, string &detail)
     {
      return SendClose(symbol, positionTicket, volume, price, detail);
     }

   //--- full close, broker-confirmed
   bool ClosePosition(const string symbol, const ulong positionTicket, string &detail)
     {
      detail="";
      if(!PositionSelectByTicket(positionTicket))
        {
         detail="position "+IntegerToString((long)positionTicket)+" not found";
         if(m_log!=NULL) m_log.Error("exec", detail);
         return false;
        }
      double vol=PositionGetDouble(POSITION_VOLUME);
      return SendClose(symbol, positionTicket, vol, 0.0, detail);
     }
  };

#endif // SMC_TRADE_EXECUTOR_MQH
//+------------------------------------------------------------------+
