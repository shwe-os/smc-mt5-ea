//+------------------------------------------------------------------+
//|                                                SymbolContext.mqh |
//|  Everything belonging to ONE symbol. (spec §6 multi-symbol engine) |
//|                                                                  |
//|  "Do not mix structure or setup states between symbols."          |
//|  Each symbol owns its own instances of every engine and every      |
//|  state machine, so a break or a campaign on XAUUSD can never       |
//|  influence EURUSD.                                                |
//+------------------------------------------------------------------+
#ifndef SMC_SYMBOLCONTEXT_MQH
#define SMC_SYMBOLCONTEXT_MQH

#include <SMC/Core/Types.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Core/Logger.mqh>
#include <SMC/Core/StateMachine.mqh>
#include <SMC/Market/MarketData.mqh>
#include <SMC/Structure/SwingDetector.mqh>
#include <SMC/Structure/StructureEngine.mqh>
#include <SMC/Structure/InternalStructure.mqh>
#include <SMC/Structure/ExternalStructure.mqh>
#include <SMC/Liquidity/LiquidityEngine.mqh>
#include <SMC/Liquidity/LiquiditySweepDetector.mqh>
#include <SMC/Zones/FVGDetector.mqh>
#include <SMC/Zones/OrderBlockManager.mqh>
#include <SMC/Zones/POIManager.mqh>

//+------------------------------------------------------------------+
//| Per-symbol analysis snapshot produced once per closed M15 bar.    |
//+------------------------------------------------------------------+
struct SSymbolAnalysis
  {
   bool                  valid;
   datetime              barTime;          // M15 bar the snapshot refers to
   ENUM_MARKET_STRUCTURE externalBias;     // H4 external structure
   ENUM_MARKET_STRUCTURE internalBias;     // M15/H1 internal structure
   double                lastClose;
   double                atrM15;
   double                sessionHigh;
   double                sessionLow;
   double                dayHigh;
   double                dayLow;
   bool                  historyReady;
   int                   m15ClosedBars;
   int                   m1ClosedBars;
  };

//+------------------------------------------------------------------+
//| Per-strategy setup state (one per entry type, per symbol)         |
//+------------------------------------------------------------------+
struct SSetupState
  {
   bool     active;
   int      stage;
   ENUM_TRADE_SIDE      side;
   ENUM_MARKET_STRUCTURE bias;
   int      sweepIdx;
   int      breakIdx;
   SMCId    poiId;
   SMCId    obId;
   SMCId    liquidityId;
   SMCId    structureId;
   double   entry;
   double   stop;
   double   target;
   datetime startTime;
   int      barsSince;
  };

//+------------------------------------------------------------------+
//| CSymbolContext                                                   |
//+------------------------------------------------------------------+
class CSymbolContext
  {
public:
   string                 symbol;
   int                    index;

   //--- data
   CSymbolMultiTimeframe  data;

   //--- structure (independent per symbol)
   CExternalStructure     external;
   CInternalStructure     internal;

   //--- liquidity / zones
   CLiquidityEngine       liquidity;
   COrderBlockManager     m15Blocks;      // setup timeframe OB
   COrderBlockManager     m1Blocks;       // execution timeframe OB
   CPOIManager            pois;

   //--- strategy state machines (one per entry type)
   CStrategyStateMachine  strategies[3];  // [0]=Type1, [1]=Type2, [2]=Type3

   //--- campaign binding
   SMCId                  campaignId;
   ENUM_CAMPAIGN_STATE    campaignState;

   //--- setup bookkeeping
   datetime               lastEvaluatedBar;
   int                    lastM15BarIndex;
   int                    lastM1BarIndex;
   SMCId                  activePoiId;
   SMCId                  activeM1ObId;
   SMCId                  activeLiquidityId;
   SSweepResult           lastSweep;
   datetime               setupStartTime;
   int                    barsSinceSetup;
   double                 pendingStop;
   double                 pendingEntry;
   double                 pendingTarget;

   //--- per-strategy setup state
   SSetupState            setups[3];

   //--- analysis snapshot
   SSymbolAnalysis        analysis;

   //--- health
   bool                   blacklisted;
   string                 blacklistReason;

   CSymbolContext()
     {
      symbol=""; index=-1; campaignId=0; campaignState=CAMP_NONE;
      lastEvaluatedBar=0; lastM15BarIndex=-1; lastM1BarIndex=-1;
      activePoiId=0; activeM1ObId=0; activeLiquidityId=0;
      setupStartTime=0; barsSinceSetup=0; pendingStop=0; pendingEntry=0; pendingTarget=0;
      blacklisted=false; blacklistReason="";
      ClearAnalysis();
      ClearSweep();
      for(int i=0;i<3;i++) ResetSetupAt(i);
     }

   void ClearSweep()
     {
      lastSweep.confirmed=false; lastSweep.isBullishSweep=false; lastSweep.isBearishSweep=false;
      lastSweep.levelPrice=0; lastSweep.extremePrice=0; lastSweep.closePrice=0;
      lastSweep.time=0; lastSweep.barIndex=-1; lastSweep.rejectReason="";
     }

   void ClearAnalysis()
     {
      analysis.valid=false; analysis.barTime=0;
      analysis.externalBias=STRUCT_UNKNOWN; analysis.internalBias=STRUCT_UNKNOWN;
      analysis.lastClose=0; analysis.atrM15=0;
      analysis.sessionHigh=0; analysis.sessionLow=0;
      analysis.dayHigh=0; analysis.dayLow=0;
      analysis.historyReady=false; analysis.m15ClosedBars=0; analysis.m1ClosedBars=0;
     }

   bool Init(const string sym, const int idx, CSMCLogger *log)
     {
      symbol=sym; index=idx; campaignId=0; campaignState=CAMP_NONE;
      if(!data.Init(sym)) return false;
      if(!external.Init()) return false;
      if(!internal.Init()) return false;
      if(!liquidity.Init(SMC_MAX_LIQUIDITY_LEVELS)) return false;
      if(!m15Blocks.Init(SMC_MAX_OB_ZONES)) return false;
      if(!m1Blocks.Init(SMC_MAX_OB_ZONES)) return false;
      if(!pois.Init(128)) return false;
      strategies[0].Init(sym, ENTRY_TYPE_1, log);
      strategies[1].Init(sym, ENTRY_TYPE_2, log);
      strategies[2].Init(sym, ENTRY_TYPE_3, log);
      ResetSetup();
      return true;
     }

   void ResetSetupAt(const int idx)
     {
      if(idx<0 || idx>2) return;
      setups[idx].active=false;
      setups[idx].stage=0;
      setups[idx].side=SIDE_NONE;
      setups[idx].bias=STRUCT_UNKNOWN;
      setups[idx].sweepIdx=-1;
      setups[idx].breakIdx=-1;
      setups[idx].poiId=0; setups[idx].obId=0;
      setups[idx].liquidityId=0; setups[idx].structureId=0;
      setups[idx].entry=0; setups[idx].stop=0; setups[idx].target=0;
      setups[idx].startTime=0; setups[idx].barsSince=0;
     }

   void ResetSetup()
     {
      activePoiId=0; activeM1ObId=0; activeLiquidityId=0;
      setupStartTime=0; barsSinceSetup=0;
      pendingStop=0; pendingEntry=0; pendingTarget=0;
      for(int i=0; i<3; i++) ResetSetupAt(i);
      ClearSweep();
     }

   CStrategyStateMachine* StrategyMachine(const ENUM_ENTRY_TYPE t)
     {
      int i=(int)t-1;
      if(i<0 || i>2) return NULL;
      return GetPointer(strategies[i]);
     }

   //--- reset the whole per-symbol analysis pipeline (new day / reload)
   void ResetEngines()
     {
      external.Reset();
      internal.Reset();
      liquidity.Reset();
      m15Blocks.Reset();
      m1Blocks.Reset();
      pois.Reset();
      lastEvaluatedBar=0; lastM15BarIndex=-1; lastM1BarIndex=-1;
      ResetSetup();
      ClearAnalysis();
     }

   void Blacklist(const string reason)
     {
      blacklisted=true; blacklistReason=reason;
     }

   string Describe()
     {
      return symbol+" bias="+SMCStructureText(analysis.externalBias)+
             " ext="+SMCStructureText(external.Direction())+
             " int="+SMCStructureText(internal.Direction())+
             " liq="+IntegerToString(liquidity.Count())+
             " ob15="+IntegerToString(m15Blocks.Count())+
             " ob1="+IntegerToString(m1Blocks.Count())+
             " poi="+IntegerToString(pois.Count());
     }
  };

#endif // SMC_SYMBOLCONTEXT_MQH
//+------------------------------------------------------------------+
