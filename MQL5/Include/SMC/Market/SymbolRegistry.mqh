//+------------------------------------------------------------------+
//|                                              SymbolRegistry.mqh |
//|  Multi-symbol registry with per-symbol isolated state (spec §6).  |
//|                                                                  |
//|  "Each symbol must have independent market data state, structure  |
//|   state, liquidity state, OB state, FVG state, strategy state,    |
//|   campaign state, risk allocation, execution state."              |
//|                                                                  |
//|  The registry owns the per-symbol DATA; the per-symbol strategy    |
//|  and campaign state live in the runtime container built by the EA  |
//|  (see Expert/RuntimeContext.mqh) so this file stays dependency-   |
//|  free of the strategy engines.                                    |
//+------------------------------------------------------------------+
#ifndef SMC_SYMBOLREGISTRY_MQH
#define SMC_SYMBOLREGISTRY_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/EnumText.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Market/MarketData.mqh>

class CSymbolRegistry
  {
private:
   string                 m_symbols[];
   CSymbolMultiTimeframe  m_data[];
   int                    m_count;
   int                    m_maxSymbols;
   CSMCLogger            *m_log;
   bool                   m_initialised;

   bool RegisterOne(const string symbol)
     {
      string sym=symbol;
      StringTrimLeft(sym); StringTrimRight(sym);
      if(StringLen(sym)==0) return false;
      if(!SymbolSelect(sym, true))
        {
         if(m_log!=NULL) m_log.Error("registry", "SymbolSelect failed for '"+sym+"' err="+IntegerToString(GetLastError()));
         return false;
        }
      if(!SymbolInfoInteger(sym, SYMBOL_EXIST))
        {
         if(m_log!=NULL) m_log.Error("registry", "symbol does not exist: '"+sym+"'");
         return false;
        }
      int n=ArraySize(m_symbols);
      ArrayResize(m_symbols, n+1);
      ArrayResize(m_data, n+1);
      m_symbols[n]=sym;
      m_data[n].Init(sym);
      m_count=n+1;
      return true;
     }

public:
   CSymbolRegistry() { m_count=0; m_maxSymbols=SMC_MAX_SYMBOLS_DEFAULT; m_log=NULL; m_initialised=false; }

   bool Init(const string symbolsCsv, const int maxSymbols, CSMCLogger *log)
     {
      m_log=log;
      m_maxSymbols=(maxSymbols>0 ? maxSymbols : SMC_MAX_SYMBOLS_DEFAULT);
      m_count=0;
      ArrayResize(m_symbols,0);
      ArrayResize(m_data,0);
      m_initialised=false;

      string parts[];
      int n=StringSplit(symbolsCsv, ',', parts);
      string seen[];
      int seenCount=0;
      ArrayResize(seen,0);
      for(int i=0; i<n; i++)
        {
         string sym=parts[i];
         StringTrimLeft(sym); StringTrimRight(sym);
         if(StringLen(sym)==0) continue;
         // de-duplicate
         bool dup=false;
         for(int k=0; k<seenCount; k++)
            if(seen[k]==sym) { dup=true; break; }
         if(dup)
           {
            if(m_log!=NULL) m_log.Warn("registry", "duplicate symbol ignored: "+sym);
            continue;
           }
         if(m_count>=m_maxSymbols)
           {
            if(m_log!=NULL) m_log.Warn("registry", "MaxSymbols reached, ignoring "+sym);
            break;
           }
         if(RegisterOne(sym))
           {
            ArrayResize(seen, seenCount+1);
            seen[seenCount]=sym; seenCount++;
            if(m_log!=NULL) m_log.Info("registry", "registered "+sym);
           }
        }
      m_initialised=(m_count>0);
      if(m_log!=NULL)
         m_log.Info("registry", "symbols registered="+IntegerToString(m_count));
      return m_initialised;
     }

   bool IsInitialised() const { return m_initialised; }
   int  Count() const { return m_count; }

   string SymbolAt(const int i) const
     {
      if(i<0 || i>=m_count) return "";
      return m_symbols[i];
     }

   CSymbolMultiTimeframe* DataAt(const int i)
     {
      if(i<0 || i>=m_count) return NULL;
      return GetPointer(m_data[i]);
     }

   int IndexOf(const string symbol) const
     {
      for(int i=0; i<m_count; i++)
         if(m_symbols[i]==symbol) return i;
      return -1;
     }

   bool Contains(const string symbol) const { return IndexOf(symbol)>=0; }

   //--- refresh all symbols' market data ---------------------------
   void UpdateAllData()
     {
      for(int i=0; i<m_count; i++)
        {
         if(m_data[i].IsBlacklisted()) continue;
         m_data[i].UpdateAll();
        }
     }

   //--- symbol trading availability -------------------------------
   bool IsTradeModeAllowed(const string symbol) const
     {
      long mode=SymbolInfoInteger(symbol, SYMBOL_TRADE_MODE);
      // 0=disabled,1=long only,2=short only,3=close only,4=full
      return (mode==SYMBOL_TRADE_MODE_FULL || mode==SYMBOL_TRADE_MODE_LONGONLY ||
              mode==SYMBOL_TRADE_MODE_SHORTONLY);
     }

   bool CanTradeSide(const string symbol, const ENUM_TRADE_SIDE side) const
     {
      long mode=SymbolInfoInteger(symbol, SYMBOL_TRADE_MODE);
      if(mode==SYMBOL_TRADE_MODE_DISABLED || mode==SYMBOL_TRADE_MODE_CLOSEONLY) return false;
      if(side==SIDE_BUY  && mode==SYMBOL_TRADE_MODE_SHORTONLY) return false;
      if(side==SIDE_SELL && mode==SYMBOL_TRADE_MODE_LONGONLY)  return false;
      return true;
     }

   bool IsMarketOpen(const string symbol)
     {
      MqlTick tick;
      if(!SymbolInfoTick(symbol, tick)) return false;
      // A stale quote means the market is closed / no data.
      if(tick.time==0) return false;
      datetime now=TimeCurrent();
      if(now>0 && tick.time>0 && (now-tick.time)>300) return false;
      return true;
     }

   //--- broker specification, read live (spec §4) ------------------
   bool GetSpecs(const string symbol, SSymbolSpecs &out)
     {
      out.valid=false;
      if(!SymbolInfoInteger(symbol, SYMBOL_EXIST)) return false;

      out.digits          = (int)SymbolInfoInteger(symbol, SYMBOL_DIGITS);
      out.tickSize        = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_SIZE);
      out.tickValue       = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE);
      out.tickValueProfit = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_PROFIT);
      out.tickValueLoss   = SymbolInfoDouble(symbol, SYMBOL_TRADE_TICK_VALUE_LOSS);
      out.contractSize    = SymbolInfoDouble(symbol, SYMBOL_TRADE_CONTRACT_SIZE);
      out.volumeMin       = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MIN);
      out.volumeMax       = SymbolInfoDouble(symbol, SYMBOL_VOLUME_MAX);
      out.volumeStep      = SymbolInfoDouble(symbol, SYMBOL_VOLUME_STEP);
      out.stopsLevelPoints= (int)SymbolInfoInteger(symbol, SYMBOL_TRADE_STOPS_LEVEL);
      out.freezeLevelPoints=(int)SymbolInfoInteger(symbol, SYMBOL_TRADE_FREEZE_LEVEL);
      out.spreadPoints    = (int)SymbolInfoInteger(symbol, SYMBOL_SPREAD);
      out.tradeMode       = SymbolInfoInteger(symbol, SYMBOL_TRADE_MODE);
      out.currencyProfit  = SymbolInfoString(symbol, SYMBOL_CURRENCY_PROFIT);
      out.currencyMargin  = SymbolInfoString(symbol, SYMBOL_CURRENCY_MARGIN);

      MqlTick tick;
      if(SymbolInfoTick(symbol, tick))
        {
         out.ask=tick.ask;
         out.bid=tick.bid;
        }
      else
        {
         out.ask=0; out.bid=0;
        }

      double point=SymbolInfoDouble(symbol, SYMBOL_POINT);
      out.point = (point>0 ? point : out.tickSize);

      // Validate the values a position sizer MUST have.
      out.valid = (out.tickSize>0.0 && out.volumeStep>0.0 && out.volumeMin>0.0 &&
                   out.volumeMax>=out.volumeMin && out.tickValue>0.0);
      return out.valid;
     }

   string DescribeAll()
     {
      string r="";
      for(int i=0; i<m_count; i++)
        {
         CSymbolMultiTimeframe *d=GetPointer(m_data[i]);
         r += (r=="" ? "" : " ; ") + m_symbols[i] +
              " ready=" + (d.HistoryReady() ? "1" : ("0["+d.NotReadySlots()+"]"));
        }
      return r;
     }
  };

#endif // SMC_SYMBOLREGISTRY_MQH
//+------------------------------------------------------------------+
