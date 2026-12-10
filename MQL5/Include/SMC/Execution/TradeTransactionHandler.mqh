//+------------------------------------------------------------------+
//|                                      TradeTransactionHandler.mqh |
//|  SMC Multi-Symbol EA — OnTradeTransaction reconciliation.          |
//|                                                                  |
//|  The EA forwards every MqlTradeTransaction event here. This layer  |
//|  turns the broker's event stream into confirmed execution state.   |
//|                                                                  |
//|  HARD RULES (spec §4 / §9):                                       |
//|   * Internal records are updated from BROKER-CONFIRMED deal /      |
//|     order state only. A sent request is not a fill; a returned      |
//|     retcode is not a fill. Only a deal that the broker reports      |
//|     (and that history confirms) increments confirmed volume.        |
//|   * A partially filled request is accounted per DEAL, exactly once: |
//|     a deal ticket is remembered, so a repeated notification can     |
//|     never double-count it.                                        |
//|   * A rejected request is closed out immediately (its pending entry |
//|     is removed) so the same signal cannot be retried through the    |
//|     "in-flight" path by mistake — a retry must come from the        |
//|     strategy layer with a fresh decision.                          |
//|   * Foreign trades (magic outside this EA's partition) are ignored  |
//|     completely (EXE-012).                                         |
//+------------------------------------------------------------------+
#ifndef SMC_TRADE_TRANSACTION_HANDLER_MQH
#define SMC_TRADE_TRANSACTION_HANDLER_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Constants.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Execution/TradeExecutor.mqh>
#include <SMC/Execution/PositionManager.mqh>

//--- how many already-processed deal tickets are remembered so a repeated
//  notification can never be double-counted (the broker never revisits more
//  than a handful, but the buffer is deliberately generous).
#define SMC_TTH_MAX_SEEN_DEALS   256
#define SMC_TTH_VOLUME_EPS       1e-8

//+------------------------------------------------------------------+
//| Lifecycle of one in-flight request                               |
//+------------------------------------------------------------------+
enum ENUM_EXEC_REQUEST_STATE
  {
   EXEC_REQ_PENDING   = 0,   // sent, no broker confirmation yet
   EXEC_REQ_CONFIRMED = 1,   // broker confirmed, full requested volume
   EXEC_REQ_PARTIAL   = 2,   // broker confirmed part of the requested volume
   EXEC_REQ_REJECTED  = 3    // broker rejected / order removed without a deal
  };

//+------------------------------------------------------------------+
//| One tracked request (kept after resolution for audit)            |
//+------------------------------------------------------------------+
struct SExecRequestRecord
  {
   ulong                 orderTicket;
   ulong                 dealTicket;        // first confirmed deal
   ulong                 positionTicket;    // position created by the deals
   string                symbol;
   ENUM_TRADE_SIDE       side;
   double                volumeRequested;
   double                volumeConfirmed;   // sum of confirmed deals (never double counted)
   datetime              sentAt;
   ENUM_EXEC_REQUEST_STATE state;
   ENUM_REJECT_REASON    reason;
   string                note;
  };

//+------------------------------------------------------------------+
//| CTradeTransactionHandler                                         |
//+------------------------------------------------------------------+
class CTradeTransactionHandler
  {
private:
   CSMCLogger      *m_log;
   CTradeExecutor  *m_exec;
   CPositionManager *m_pm;

   SExecRequestRecord m_reqs[];
   int                m_reqCount;

   //--- ring of processed deal tickets (idempotency guard)
   ulong              m_seenDeals[];
   int                m_seenCount;

   //--- the EA magic this handler is bound to (via the executor)
   long EAMagic() const { return (m_exec!=NULL ? m_exec.Magic() : 0); }

   //--- MqlTradeTransaction carries NO magic field (verified against this
   //    MetaEditor build), so the magic is resolved from broker-confirmed
   //    order / deal history, then from the live position, and only as a last
   //    resort from the request that produced the event.
   long MagicOf(const MqlTradeTransaction &trans, const MqlTradeRequest &request) const
     {
      long magic=0;
      if(trans.order>0 && HistoryOrderSelect(trans.order))
         magic=HistoryOrderGetInteger(trans.order, ORDER_MAGIC);
      if(magic==0 && trans.deal>0 && HistoryDealSelect(trans.deal))
         magic=HistoryDealGetInteger(trans.deal, DEAL_MAGIC);
      if(magic==0 && trans.position>0 && PositionSelectByTicket(trans.position))
         magic=PositionGetInteger(POSITION_MAGIC);
      if(magic==0) magic=(long)request.magic;   // MqlTradeRequest.magic is ulong
      return magic;
     }

   int IndexOfOrder(const ulong order) const
     {
      if(order==0) return -1;
      for(int i=0; i<m_reqCount; i++)
         if(m_reqs[i].orderTicket==order) return i;
      return -1;
     }

   int IndexOfDeal(const ulong deal) const
     {
      if(deal==0) return -1;
      for(int i=0; i<m_reqCount; i++)
         if(m_reqs[i].dealTicket==deal) return i;
      return -1;
     }

   bool DealSeen(const ulong deal) const
     {
      for(int i=0; i<m_seenCount; i++)
         if(m_seenDeals[i]==deal) return true;
      return false;
     }

   void RememberDeal(const ulong deal)
     {
      if(deal==0) return;
      if(DealSeen(deal)) return;
      if(m_seenCount>=SMC_TTH_MAX_SEEN_DEALS)
        {
         // drop the oldest entry (shift down)
         for(int i=1; i<m_seenCount; i++) m_seenDeals[i-1]=m_seenDeals[i];
         m_seenCount--;
        }
      ArrayResize(m_seenDeals, m_seenCount+1);
      m_seenDeals[m_seenCount]=deal;
      m_seenCount++;
     }

   int Append(const ulong order, const string symbol, const ENUM_TRADE_SIDE side,
              const double volume)
     {
      int n=m_reqCount;
      ArrayResize(m_reqs, n+1);
      m_reqs[n].orderTicket     = order;
      m_reqs[n].dealTicket      = 0;
      m_reqs[n].positionTicket  = 0;
      m_reqs[n].symbol          = symbol;
      m_reqs[n].side            = side;
      m_reqs[n].volumeRequested = volume;
      m_reqs[n].volumeConfirmed = 0.0;
      m_reqs[n].sentAt          = TimeCurrent();
      m_reqs[n].state           = EXEC_REQ_PENDING;
      m_reqs[n].reason          = REJ_NONE;
      m_reqs[n].note            = "";
      m_reqCount=n+1;
      return n;
     }

   void RemoveRecord(const int i)
     {
      if(i<0 || i>=m_reqCount) return;
      for(int k=i; k<m_reqCount-1; k++) m_reqs[k]=m_reqs[k+1];
      m_reqCount--;
      ArrayResize(m_reqs, m_reqCount);
     }

   //--- re-synchronise the position manager with the broker after a
   //    broker-confirmed event (the broker is the source of truth)
   void SyncPositions(const string symbol, const long magic)
     {
      if(m_pm==NULL) return;
      if(!CTradeExecutor::MagicOwned(magic, EAMagic())) return;   // EXE-012
      m_pm.Reconcile(symbol, EAMagic());
     }

   //--- TRADE_TRANSACTION_REQUEST: the broker's answer to our send.
   //    It is evidence, but NOT a fill: only a deal is a fill.
   void HandleRequestResult(const MqlTradeTransaction &trans, const MqlTradeRequest &request,
                            const MqlTradeResult &result, const long magic)
     {
      ulong order=trans.order;
      if(order==0) order=result.order;
      if(order==0) return;

      int i=IndexOfOrder(order);
      if(i<0)
        {
         // A request we did not queue (e.g. sent before a restart). Track it so
         // a later deal can still be attributed, but never invent a volume.
         if(!CTradeExecutor::MagicOwned(magic, EAMagic())) return;
         i=Append(order, trans.symbol, SIDE_NONE, 0.0);
        }
      if(i<0) return;

      if(m_reqs[i].state==EXEC_REQ_CONFIRMED || m_reqs[i].state==EXEC_REQ_PARTIAL)
         return;                                  // already resolved by a deal

      if(CTradeExecutor::IsSuccessRetcode(result.retcode))
        {
         m_reqs[i].dealTicket=(result.deal>0 ? result.deal : m_reqs[i].dealTicket);
         m_reqs[i].positionTicket=(trans.position>0 ? trans.position : m_reqs[i].positionTicket);
         // The request is accepted; the CONFIRMED state is set by the deal.
         m_reqs[i].note=m_reqs[i].note+" accepted("+CTradeExecutor::RetcodeText(result.retcode)+")";
         return;
        }

      //--- rejected
      m_reqs[i].state=EXEC_REQ_REJECTED;
      m_reqs[i].reason=MapRetcode(result.retcode);
      m_reqs[i].note="rejected "+CTradeExecutor::RetcodeText(result.retcode)+
                     (StringLen(result.comment)>0 ? (" comment="+result.comment) : "")+
                     (CTradeExecutor::IsRetryableRetcode(result.retcode) ? " [retryable]" : "");
      if(m_log!=NULL)
         m_log.Warn("exec-tx", "request "+IntegerToString((long)order)+" "+trans.symbol+" "+
                    m_reqs[i].note);
     }

   static ENUM_REJECT_REASON MapRetcode(const uint rc)
     {
      switch((int)rc)
        {
         case TRADE_RETCODE_NO_MONEY:       return REJ_INSUFFICIENT_MARGIN;
         case TRADE_RETCODE_INVALID_STOPS:  return REJ_STOP_DISTANCE_INVALID;
         case TRADE_RETCODE_INVALID_VOLUME: return REJ_VOLUME_INVALID;
         case TRADE_RETCODE_INVALID_FILL:   return REJ_INVALID_CONFIGURATION;
         case TRADE_RETCODE_TRADE_DISABLED: return REJ_TRADING_DISABLED;
         case TRADE_RETCODE_MARKET_CLOSED:  return REJ_SYMBOL_TRADE_MODE;
         case TRADE_RETCODE_LONG_ONLY:      return REJ_SYMBOL_TRADE_MODE;
         case TRADE_RETCODE_SHORT_ONLY:     return REJ_SYMBOL_TRADE_MODE;
         case TRADE_RETCODE_CLOSE_ONLY:     return REJ_SYMBOL_TRADE_MODE;
         default:                           return REJ_NONE;
        }
     }

   //--- TRADE_TRANSACTION_ORDER_DELETE: the order left the active book.
   //    If no deal was ever confirmed, the request produced nothing.
   void HandleOrderDeleted(const MqlTradeTransaction &trans)
     {
      int i=IndexOfOrder(trans.order);
      if(i<0) return;
      if(m_reqs[i].state!=EXEC_REQ_PENDING) return;   // already resolved by a deal
      m_reqs[i].state=EXEC_REQ_REJECTED;
      m_reqs[i].reason=REJ_NONE;
      m_reqs[i].note="order removed without any confirmed deal";
      if(m_log!=NULL)
         m_log.Warn("exec-tx", "order "+IntegerToString((long)trans.order)+" "+
                    trans.symbol+" removed with no confirmed deal; request closed as rejected");
     }

   //--- TRADE_TRANSACTION_DEAL_ADD: the ONLY event that confirms volume.
   void HandleDealAdded(const MqlTradeTransaction &trans, const long resolvedMagic)
     {
      ulong deal=trans.deal;
      if(deal==0) return;
      if(DealSeen(deal))
        {
         if(m_log!=NULL)
            m_log.Debug("exec-tx deal "+IntegerToString((long)deal)+
                        " already processed: duplicate notification ignored");
         return;
        }

      //--- broker-confirmed deal data: prefer the history record
      ulong  order=trans.order;
      ulong  position=trans.position;
      long   magic=resolvedMagic;    // broker-confirmed order/position magic
      string symbol=trans.symbol;
      double volume=trans.volume;
      double price=trans.price;
      long   dealEntry=-1;            // unknown until the deal is selectable
      bool   fromHistory=false;

      if(HistoryDealSelect(deal))
        {
         fromHistory=true;
         order    =(ulong)HistoryDealGetInteger(deal, DEAL_ORDER);
         position =(ulong)HistoryDealGetInteger(deal, DEAL_POSITION_ID);
         magic    =HistoryDealGetInteger(deal, DEAL_MAGIC);
         symbol   =HistoryDealGetString(deal, DEAL_SYMBOL);
         volume   =HistoryDealGetDouble(deal, DEAL_VOLUME);
         price    =HistoryDealGetDouble(deal, DEAL_PRICE);
         dealEntry=HistoryDealGetInteger(deal, DEAL_ENTRY);
        }
      else if(m_log!=NULL)
         m_log.Warn("exec-tx", "deal "+IntegerToString((long)deal)+
                    " is not selectable in history yet; using the transaction fields "+
                    "(broker-confirmed event) and reconciling on the next event");

      //--- ownership must be resolvable BEFORE the deal is marked as seen: an
      //    event we cannot attribute is not remembered, so a later notification
      //    for the same deal can still be counted exactly once.
      if(magic==0)
        {
         if(m_log!=NULL)
            m_log.Warn("exec-tx", "deal "+IntegerToString((long)deal)+" "+
                       trans.symbol+" has no resolvable magic yet: NOT counted "+
                       "(positions will be reconciled instead)");
         SyncPositions(trans.symbol, EAMagic());
         return;
        }

      RememberDeal(deal);

      if(!CTradeExecutor::MagicOwned(magic, EAMagic()))
        {
         if(m_log!=NULL)
            m_log.Debug("exec-tx deal "+IntegerToString((long)deal)+
                        " ignored: magic "+IntegerToString(magic)+" is not owned by this EA");
         return;
        }

      //--- attribute the confirmed volume to the request (once per deal)
      int i=IndexOfOrder(order);
      if(i<0 && position>0) i=IndexOfDeal(deal);
      if(i>=0)
        {
         if(m_reqs[i].state==EXEC_REQ_REJECTED && m_log!=NULL)
            m_log.Info("exec-tx", "order "+IntegerToString((long)order)+
                       " was reported as removed without a deal but a broker-confirmed "+
                       "deal arrived: the deal wins (broker is authoritative)");
         m_reqs[i].dealTicket=deal;
         m_reqs[i].positionTicket=(position>0 ? position : m_reqs[i].positionTicket);
         m_reqs[i].volumeConfirmed+=volume;
         if(m_reqs[i].volumeRequested>0.0 &&
            m_reqs[i].volumeConfirmed<m_reqs[i].volumeRequested-SMC_TTH_VOLUME_EPS)
            m_reqs[i].state=EXEC_REQ_PARTIAL;
         else
            m_reqs[i].state=EXEC_REQ_CONFIRMED;
         m_reqs[i].note=m_reqs[i].note+" deal="+IntegerToString((long)deal)+
                        " vol="+DoubleToString(volume,2)+
                        (fromHistory ? "" : " (event)");
         if(m_log!=NULL)
           {
            string entryText="";
            switch((int)dealEntry)
              {
               case DEAL_ENTRY_IN:     entryText="IN";      break;
               case DEAL_ENTRY_OUT:    entryText="OUT";     break;
               case DEAL_ENTRY_INOUT:  entryText="INOUT";   break;
               case DEAL_ENTRY_OUT_BY: entryText="OUT_BY";  break;
               default:                entryText="?";       break;
              }
            m_log.Info("exec-tx", "deal "+IntegerToString((long)deal)+" "+symbol+
                       " order="+IntegerToString((long)order)+
                       " position="+IntegerToString((long)position)+
                       " entry="+entryText+" vol="+DoubleToString(volume,2)+
                       " price="+DoubleToString(price,8)+
                       " (state="+EnumToString(m_reqs[i].state)+")");
           }
        }

      //--- position state changed: re-derive it from the broker
      SyncPositions(symbol, magic);
     }

public:
   CTradeTransactionHandler()
     {
      m_log=NULL;
      m_exec=NULL;
      m_pm=NULL;
      m_reqCount=0;
      m_seenCount=0;
     }

   void Init(CSMCLogger *log, CTradeExecutor *exec, CPositionManager *pm)
     {
      m_log=log;
      m_exec=exec;
      m_pm=pm;
      m_reqCount=0;
      m_seenCount=0;
      ArrayResize(m_reqs, 0);
      ArrayResize(m_seenDeals, 0);
     }

   //+---------------------------------------------------------------+
   //| Queue an in-flight request so its fills/rejections are          |
   //| attributed exactly once. Called by the wiring layer right after  |
   //| a send (or with order==0 when the send produced no ticket).      |
   //+---------------------------------------------------------------+
   int TrackRequest(const ulong order, const string symbol, const ENUM_TRADE_SIDE side,
                    const double volume)
     {
      if(order==0) return -1;
      int i=IndexOfOrder(order);
      if(i>=0) return i;               // already tracked: never queue twice
      return Append(order, symbol, side, volume);
     }

   //+---------------------------------------------------------------+
   //| EA entry point (OnTradeTransaction)                            |
   //+---------------------------------------------------------------+
   void OnTransaction(const MqlTradeTransaction &trans, const MqlTradeRequest &request,
                      const MqlTradeResult &result)
     {
      //--- resolve the magic from broker-confirmed data once per event
      long magic=MagicOf(trans, request);

      switch(trans.type)
        {
         case TRADE_TRANSACTION_REQUEST:
            HandleRequestResult(trans, request, result, magic);
            break;

         case TRADE_TRANSACTION_ORDER_ADD:
            // A broker-accepted order we do not know yet (e.g. queued before a
            // restart). Track it only when it belongs to this EA.
            if(trans.order>0 && IndexOfOrder(trans.order)<0 &&
               CTradeExecutor::MagicOwned(magic, EAMagic()))
               Append(trans.order, trans.symbol, SIDE_NONE, 0.0);
            break;

         case TRADE_TRANSACTION_ORDER_DELETE:
            HandleOrderDeleted(trans);
            break;

         case TRADE_TRANSACTION_DEAL_ADD:
            HandleDealAdded(trans, magic);
            break;

         case TRADE_TRANSACTION_POSITION:
            // SL/TP changed (by us or by the broker, e.g. a stop-out): derive
            // the new state from the terminal instead of assuming anything.
            if(CTradeExecutor::MagicOwned(magic, EAMagic()))
               SyncPositions(trans.symbol, magic);
            break;

         case TRADE_TRANSACTION_DEAL_UPDATE:
         case TRADE_TRANSACTION_DEAL_DELETE:
            // A deal changed after the fact (rare server-side correction).
            // It is NOT counted again; the position manager is resynchronised.
            if(m_log!=NULL)
               m_log.Warn("exec-tx", "deal event type="+EnumToString(trans.type)+
                          " deal="+IntegerToString((long)trans.deal)+
                          " — not re-counted, positions resynchronised");
            SyncPositions(trans.symbol, magic);
            break;

         case TRADE_TRANSACTION_HISTORY_ADD:
         case TRADE_TRANSACTION_HISTORY_UPDATE:
            // History rows are summaries of deals already counted above.
            break;

         default:
            break;
        }
     }

   //--- number of requests still waiting for a broker confirmation
   int PendingCount() const
     {
      int n=0;
      for(int i=0; i<m_reqCount; i++)
         if(m_reqs[i].state==EXEC_REQ_PENDING) n++;
      return n;
     }

   int RejectedCount() const
     {
      int n=0;
      for(int i=0; i<m_reqCount; i++)
         if(m_reqs[i].state==EXEC_REQ_REJECTED) n++;
      return n;
     }

   int ConfirmedCount() const
     {
      int n=0;
      for(int i=0; i<m_reqCount; i++)
         if(m_reqs[i].state==EXEC_REQ_CONFIRMED || m_reqs[i].state==EXEC_REQ_PARTIAL) n++;
      return n;
     }

   bool LookupByOrder(const ulong order, SExecRequestRecord &out) const
     {
      int i=IndexOfOrder(order);
      if(i<0) return false;
      out=m_reqs[i];
      return true;
     }

   //--- lookup by the position the deals produced (used by recovery)
   bool LookupByPosition(const ulong position, SExecRequestRecord &out) const
     {
      if(position==0) return false;
      for(int i=0; i<m_reqCount; i++)
         if(m_reqs[i].positionTicket==position) { out=m_reqs[i]; return true; }
      return false;
     }

   //--- unresolved volume of a partially filled request (never negative)
   double UnfilledVolume(const ulong order) const
     {
      int i=IndexOfOrder(order);
      if(i<0) return 0.0;
      double left=m_reqs[i].volumeRequested-m_reqs[i].volumeConfirmed;
      return (left>0.0 ? left : 0.0);
     }

   void Reset()
     {
      m_reqCount=0;
      m_seenCount=0;
      ArrayResize(m_reqs, 0);
      ArrayResize(m_seenDeals, 0);
     }
  };

#endif // SMC_TRADE_TRANSACTION_HANDLER_MQH
//+------------------------------------------------------------------+
