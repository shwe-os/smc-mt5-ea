//+------------------------------------------------------------------+
//|                                                 Test_Runtime.mqh |
//|  SMC Multi-Symbol EA — unit tests for the MULTI-SYMBOL RUNTIME    |
//|  invariants (spec §6, §7, §8, §9):                                |
//|      per-symbol state isolation, per-symbol point/tick/volume     |
//|      sizing, per-symbol volume-step + digits behaviour, session   |
//|      gating, fail-closed history readiness, persisted campaign    |
//|      restore, magic ownership, symbol registry de-dup/trim and    |
//|      duplicate-execution key composition.                         |
//|                                                                  |
//|  Entry point:  void RunRuntimeTests(CSMCTestRunner &t)            |
//|                                                                  |
//|  WHAT IS TESTED HERE (all deterministic, no broker)               |
//|     RT-001  two CSymbolContext instances share NO engine/state    |
//|             memory (liquidity, OB store, state machines, setup,   |
//|             campaign binding, analysis snapshot) — and a reset of |
//|             one context cannot disturb the other                  |
//|     RT-002  different point/tick sizes: same PRICE stop distance  |
//|             yields different point counts and different volumes   |
//|     RT-003  different volume steps: volume respects each step and |
//|             the realised risk never exceeds the budget            |
//|     RT-004  volume precision/digits: RoundDownToStep truncates on |
//|             the symbol's own step, sized volume stays step-aligned|
//|     RT-005  session gate: an instant inside the window is allowed |
//|             while an instant outside both windows is blocked      |
//|     RT-006  missing/short history is FAIL-CLOSED: a context with  |
//|             no history reports not-ready, the M15 closed-bar read |
//|             returns an empty set, and the strategy gate on that   |
//|             context returns REJ_HISTORY_NOT_READY                 |
//|     RT-007  restart: a persisted campaign can be restored into    |
//|             the campaign store, is bound to ONE symbol context    |
//|             only, is not duplicated, and neither state machine    |
//|             allows a state to be skipped                          |
//|     RT-008  magic ownership partition: base and base+1..3 owned,  |
//|             base+4 / 0 / negative / foreign NOT owned             |
//|     RT-009  symbol-list trim/de-dup: GetSymbols trims + drops     |
//|             empty tokens, keeps duplicates; registry init is      |
//|             fail-closed on unknown (e.g. suffixed) symbol names   |
//|     RT-010  duplicate-execution key: composition is deterministic |
//|             and every component (symbol/type/side/structure/OB/   |
//|             bar time) changes the key                             |
//|                                                                  |
//|  WHAT CANNOT BE TESTED WITHOUT A LIVE TERMINAL (honest notes)     |
//|   * CExpertRuntime itself: Init()/OnTimer()/OnTick()/Deinit() call |
//|     SymbolSelect (CSymbolRegistry), AccountInfoDouble, FileOpen   |
//|     (id/dedupe persistence), PositionsTotal / PositionSelect* and |
//|     OrderCalcMargin. Instantiating it broker-free would either    |
//|     fail or write files, so the runtime-level rules (OnTimer      |
//|     scans every symbol, OnTick is not the only scan path,         |
//|     management outside sessions, restart rebinding) are verified  |
//|     by the code trace in Documentation/PHASE1_RUNTIME_AUDIT.md    |
//|     and must be confirmed in the Strategy Tester.                 |
//|   * COrderValidator::Validate()/HistoryFresh(): needs             |
//|     TERMINAL_CONNECTED, live Bars(symbol,PERIOD_M1), a live tick  |
//|     and OrderCalcMargin. The fail-closed HISTORY rule is instead  |
//|     asserted through CSymbolContext/CSymbolMultiTimeframe and the |
//|     reachable per-strategy gate (REJ_HISTORY_NOT_READY).           |
//|   * CPositionSizer::CalcRiskMoney()'s OrderCalcProfit branch      |
//|     needs a real broker symbol; against fabricated symbol names   |
//|     the deterministic tick-value fallback is exercised, which is  |
//|     exactly what is asserted here.                                |
//|   * CSymbolRegistry::Init() needs the terminal symbol table (no   |
//|     market data, but a real symbol name). Only its fail-closed    |
//|     unknown-name behaviour is asserted.                           |
//|   * CSMCSignalDeduper::Register() persists to MQL5/Files, so the  |
//|     unit test asserts key COMPOSITION + the pure Contains()       |
//|     predicate; persistence round-trip is tester/integration only. |
//|   * CRecoveryManager / CPositionManager / CTradeTransactionHandler |
//|     broker interactions (reconcile, ProtectOrClose, transaction   |
//|     handling) are tester/integration only; only their pure magic  |
//|     predicate is unit tested (RT-008).                            |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_RUNTIME_MQH
#define SMC_TEST_RUNTIME_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Core/Ids.mqh>
#include <SMC/Core/StateMachine.mqh>
#include <SMC/Market/MarketData.mqh>
#include <SMC/Market/SessionManager.mqh>
#include <SMC/Market/SymbolRegistry.mqh>
#include <SMC/Risk/PositionSizer.mqh>
#include <SMC/Risk/CampaignRisk.mqh>
#include <SMC/Execution/OrderValidator.mqh>
#include <SMC/Execution/PositionManager.mqh>
#include <SMC/Strategies/SymbolContext.mqh>
#include <SMC/Strategies/Type2Scaling.mqh>

//+------------------------------------------------------------------+
//| Deterministic fixtures (no broker, no market data)                |
//+------------------------------------------------------------------+

//--- build a fixed UTC instant from calendar fields (no timezone lookup)
datetime RTT_Utc(const int y, const int mo, const int d,
                 const int h, const int mi=0, const int se=0)
  {
   MqlDateTime s;
   ZeroMemory(s);
   s.year=y; s.mon=mo; s.day=d;
   s.hour=h; s.min=mi; s.sec=se;
   return StructToTime(s);
  }

//--- Fabricate a broker symbol-spec snapshot by hand.
//    `point` deliberately equals `tickSize`: that is the case for a 5-digit
//    FX pair and for metals on the major brokers (SYMBOL_POINT ==
//    SYMBOL_TRADE_TICK_SIZE). Nothing here reads the terminal.
void RTT_MakeSpecs(SSymbolSpecs &s,
                   const int digits, const double tickSize, const double tickValue,
                   const double volumeStep, const double volumeMin, const double volumeMax)
  {
   ZeroMemory(s);
   s.digits           = digits;
   s.tickSize         = tickSize;
   s.tickValue        = tickValue;
   s.tickValueProfit  = tickValue;
   s.tickValueLoss    = tickValue;   // deterministic fallback uses this first
   s.contractSize     = 1.0;
   s.volumeStep       = volumeStep;
   s.volumeMin        = volumeMin;
   s.volumeMax        = volumeMax;
   s.point            = tickSize;
   s.stopsLevelPoints = 0;
   s.freezeLevelPoints= 0;
   s.spreadPoints     = 1;
   s.tradeMode        = (long)SYMBOL_TRADE_MODE_FULL;
   s.valid            = true;
  }

//--- Fabricate an order block record for the OB store (RT-001).
void RTT_MakeOb(SOrderBlock &ob, const double high, const double low, const datetime t)
  {
   ZeroMemory(ob);
   ob.id       = SMC_ID_NONE;
   ob.side     = SIDE_BUY;
   ob.time     = t;
   ob.barIndex = 10;
   ob.high     = high;
   ob.low      = low;
   ob.open     = low;
   ob.close    = high;
   ob.state    = OB_VALIDATED;
   ob.fromM15  = true;
  }

//+------------------------------------------------------------------+
//| RT-001 — per-symbol state isolation                               |
//|                                                                  |
//|  Two CSymbolContext instances are initialised with fabricated      |
//|  symbol names (CSymbolContext::Init does NOT touch the terminal:   |
//|  it only stores the name and initialises in-memory engines). One   |
//|  context is then mutated in every stateful dimension the runtime   |
//|  relies on and the other must stay exactly at its defaults.        |
//+------------------------------------------------------------------+
void RTT_TestSymbolIsolation(CSMCTestRunner &t)
  {
   t.Suite("RT-001 per-symbol state isolation");

   CSymbolContext ctxA, ctxB;
   bool okA=ctxA.Init("SMC_RT_FAKE_A",0,NULL);
   bool okB=ctxB.Init("SMC_RT_FAKE_B",1,NULL);

   //--- CSymbolContext::Init is broker-free: it must succeed without a
   //--- terminal symbol (documented at Runtime.mqh: Init only stores names).
   t.CheckTrue(okA, "RT-001a", "context A initialises broker-free with a fabricated symbol");
   t.CheckTrue(okB, "RT-001b", "context B initialises broker-free with a fabricated symbol");
   t.Check(ctxA.symbol=="SMC_RT_FAKE_A", "RT-001c", "context A keeps its own symbol name");
   t.Check(ctxB.symbol=="SMC_RT_FAKE_B", "RT-001d", "context B keeps its own symbol name");
   t.CheckInt(ctxA.index,0, "RT-001e", "context A keeps index 0");
   t.CheckInt(ctxB.index,1, "RT-001f", "context B keeps index 1");

   //--- independent timeframe buffers (no shared MqlRates storage) -----
   CSymbolTimeframeData *slotA_m15=ctxA.data.Slot(TF_SLOT_M15);
   CSymbolTimeframeData *slotB_m15=ctxB.data.Slot(TF_SLOT_M15);
   CSymbolTimeframeData *slotA_m1 =ctxA.data.Slot(TF_SLOT_M1);
   t.CheckTrue(slotA_m15!=NULL && slotB_m15!=NULL, "RT-001g",
               "both contexts expose an M15 data slot");
   if(slotA_m15!=NULL && slotB_m15!=NULL)
     {
      t.CheckTrue(slotA_m15!=slotB_m15, "RT-001h",
                  "A and B do not share the same M15 buffer object");
      t.Check(slotA_m15.Symbol()=="SMC_RT_FAKE_A", "RT-001i",
              "A's M15 buffer is bound to A's symbol");
      t.Check(slotB_m15.Symbol()=="SMC_RT_FAKE_B", "RT-001j",
              "B's M15 buffer is bound to B's symbol");
      t.CheckInt((int)slotA_m15.Timeframe(),(int)PERIOD_M15, "RT-001k",
                 "A's M15 buffer uses the M15 period");
     }
   t.CheckTrue(slotA_m1!=NULL && slotA_m1!=slotA_m15, "RT-001l",
               "A's M1 and M15 buffers are distinct objects");

   //--- baseline: B starts fully clean --------------------------------
   t.CheckInt(ctxB.liquidity.Count(),0, "RT-001m", "B starts with an empty liquidity map");
   t.CheckInt(ctxB.m15Blocks.Count(),0,"RT-001n", "B starts with an empty M15 OB store");
   t.CheckInt(ctxB.m1Blocks.Count(),0, "RT-001o", "B starts with an empty M1 OB store");
   t.CheckInt((int)ctxB.StrategyMachine(ENTRY_TYPE_1).State(),(int)STRAT_IDLE,
              "RT-001p", "B's Type1 state machine starts IDLE");
   t.CheckInt(ctxB.campaignId,0, "RT-001q", "B has no campaign bound");

   //--- mutate ONLY context A ----------------------------------------
   int liqIdx=ctxA.liquidity.AddLevel(LIQ_DAILY_HIGH,2400.0,
                                      RTT_Utc(2024,1,15,0,0,0),SIDE_SELL);
   t.CheckInt(liqIdx,0, "RT-001r", "A accepts a liquidity level at index 0");
   t.CheckInt(ctxA.liquidity.Count(),1, "RT-001s", "A's liquidity map now holds 1 level");

   SOrderBlock ob;
   RTT_MakeOb(ob,2410.0,2400.0,RTT_Utc(2024,1,15,9,0,0));
   SMCId obId=ctxA.m15Blocks.Register(ob);
   t.CheckGreater((double)obId,0.0, "RT-001t", "A registers an M15 order block");
   t.CheckInt(ctxA.m15Blocks.Count(),1,"RT-001u", "A's M15 OB store now holds 1 block");

   CStrategyStateMachine *smA=ctxA.StrategyMachine(ENTRY_TYPE_1);
   t.CheckTrue(smA!=NULL, "RT-001v", "A exposes its Type1 state machine");
   if(smA!=NULL)
     {
      bool moved=smA.Transition(STRAT_HTF_CONTEXT_READY,"isolation test","bias set");
      t.CheckTrue(moved, "RT-001w", "A's Type1 machine advances IDLE -> HTF_CONTEXT_READY");
      t.CheckInt((int)smA.State(),(int)STRAT_HTF_CONTEXT_READY,"RT-001x",
                 "A's Type1 machine reports HTF_CONTEXT_READY");
     }

   ctxA.setups[0].active=true;
   ctxA.setups[0].stage=3;
   ctxA.setups[0].side=SIDE_BUY;
   ctxA.setups[0].obId=obId;
   ctxA.activeM1ObId=obId;
   ctxA.campaignId=777;
   ctxA.campaignState=CAMP_INITIAL_ENTRY;
   ctxA.analysis.valid=true;
   ctxA.analysis.barTime=RTT_Utc(2024,1,15,9,15,0);
   ctxA.analysis.externalBias=STRUCT_BULLISH;
   ctxA.analysis.m15ClosedBars=123;
   ctxA.lastM15BarIndex=42;
   ctxA.blacklisted=false;

   //--- B must be completely untouched -------------------------------
   t.CheckInt(ctxB.liquidity.Count(),0, "RT-001y",
              "A's liquidity level does not appear in B");
   t.CheckInt(ctxB.m15Blocks.Count(),0,"RT-001z",
              "A's order block does not appear in B");
   t.CheckInt(ctxB.m1Blocks.Count(),0, "RT-001aa",
              "B's M1 OB store is still empty");
   t.CheckInt((int)ctxB.StrategyMachine(ENTRY_TYPE_1).State(),(int)STRAT_IDLE,
              "RT-001ab", "A's state machine advance does not change B's Type1 machine");
   t.CheckFalse(ctxB.setups[0].active, "RT-001ac",
                "A's active setup does not activate B's setup");
   t.CheckInt(ctxB.setups[0].stage,0, "RT-001ad",
              "B's setup stage is still 0");
   t.CheckInt(ctxB.setups[0].obId,0, "RT-001ae",
              "B's setup does not inherit A's OB id");
   t.CheckInt(ctxB.activeM1ObId,0, "RT-001af",
              "B's active M1 OB id is still 0");
   t.CheckInt(ctxB.campaignId,0, "RT-001ag",
              "A's campaign binding does not leak into B");
   t.CheckInt((int)ctxB.campaignState,(int)CAMP_NONE, "RT-001ah",
              "B's campaign state is still CAMP_NONE");
   t.CheckFalse(ctxB.analysis.valid, "RT-001ai",
                "B's analysis snapshot is still invalid");
   t.CheckInt((long)ctxB.analysis.barTime,0, "RT-001aj",
              "B's analysis bar time is still 0");
   t.CheckInt((int)ctxB.analysis.externalBias,(int)STRUCT_UNKNOWN,"RT-001ak",
              "B's external bias is still UNKNOWN");
   t.CheckInt(ctxB.analysis.m15ClosedBars,0, "RT-001al",
              "B's closed-bar counter is still 0");
   t.CheckInt(ctxB.lastM15BarIndex,-1, "RT-001am",
              "B's new-bar index is still -1");

   //--- mutate B, then reset A: no shared memory may be revealed -----
   CStrategyStateMachine *smB=ctxB.StrategyMachine(ENTRY_TYPE_3);
   if(smB!=NULL) smB.ForceState(STRAT_REJECTED);
   ctxB.liquidity.AddLevel(LIQ_DAILY_LOW,1900.0,RTT_Utc(2024,1,15,0,0,0),SIDE_BUY);
   t.CheckInt(ctxB.liquidity.Count(),1, "RT-001an",
              "B accepts its own independent liquidity level");

   ctxA.ResetEngines();
   t.CheckInt(ctxA.liquidity.Count(),0, "RT-001ao",
              "ResetEngines clears ONLY context A's liquidity map");
   t.CheckFalse(ctxA.analysis.valid, "RT-001ap",
                "ResetEngines clears ONLY context A's analysis snapshot");
   t.CheckInt(ctxB.liquidity.Count(),1, "RT-001aq",
              "context B's liquidity map survives A's ResetEngines()");
   if(smB!=NULL)
      t.CheckInt((int)smB.State(),(int)STRAT_REJECTED, "RT-001ar",
                 "context B's Type3 state survives A's ResetEngines()");
   t.Check(ctxB.symbol=="SMC_RT_FAKE_B", "RT-001as",
           "context B's identity survives A's engine reset");
  }

//+------------------------------------------------------------------+
//| RT-002 — different point / tick sizes                             |
//|                                                                  |
//|  Same STOP DISTANCE IN PRICE (0.50) on a gold-like and an FX-like  |
//|  symbol: the point count must differ by the point-size ratio and   |
//|  the sized volume must differ accordingly, both inside budget.     |
//|  Nothing in CPositionSizer is allowed to assume a pip size.        |
//+------------------------------------------------------------------+
void RTT_TestPointAndTickSizes(CSMCTestRunner &t)
  {
   t.Suite("RT-002 per-symbol point/tick size");

   SSymbolSpecs gold, fx;
   RTT_MakeSpecs(gold, 2, 0.01,    1.0, 0.01, 0.01, 100.0);   // XAUUSD-like
   RTT_MakeSpecs(fx,   5, 0.00001, 1.0, 0.01, 0.01, 100.0);   // EURUSD 5-digit-like

   t.CheckTrue(gold.valid && fx.valid, "RT-002a",
               "both fabricated spec snapshots are valid");
   t.CheckTrue(gold.point!=fx.point, "RT-002b",
               "the two fabricated symbols have different point sizes");

   //--- the SAME price distance (0.50 price units), two point counts ---
   //    Deliberately not "pip realistic" for the FX-like symbol: the point is
   //    to prove the arithmetic scales with the symbol's own point size, so
   //    both legs use the identical 0.50 price-unit distance.
   double entryGold=2000.00, stopGold=1999.50;    // 0.50 price distance
   double entryFx  =1.10000,  stopFx  =0.60000;   // 0.50 price distance
   int ptGold=CPositionSizer::DistancePoints(entryGold,stopGold,gold.point);
   int ptFx  =CPositionSizer::DistancePoints(entryFx,  stopFx,  fx.point);
   t.CheckInt(ptGold,50, "RT-002c",
              "gold: 0.50 price distance is 50 points at point=0.01");
   t.CheckInt(ptFx,50000, "RT-002d",
              "fx: 0.50 price distance is 50000 points at point=0.00001");
   t.CheckTrue(ptFx!=ptGold, "RT-002e",
               "identical price distance yields different point counts");
   t.CheckNear((double)ptFx/(double)ptGold,1000.0,1e-9, "RT-002f",
               "point-count ratio equals the point-size ratio (1000x)");

   //--- volume for the same budget, same PRICE distance --------------
   //    loss/lot = (distance/tickSize) * tickValue
   //    gold: (0.50/0.01)*1.0    =     50 money per lot
   //    fx  : (0.50/0.00001)*1.0 =  50000 money per lot
   double volGoldGold=0, riskGold=0, volFx=0, riskFx=0;
   string whyGold="", whyFx="";
   bool okGold=CPositionSizer::CalcVolume("SMC_RT_FAKE_GOLD",SIDE_BUY,
                                          entryGold,stopGold,1000.0,gold,
                                          volGoldGold,riskGold,whyGold);
   bool okFx  =CPositionSizer::CalcVolume("SMC_RT_FAKE_FX",SIDE_BUY,
                                          entryFx,stopFx,1000.0,fx,
                                          volFx,riskFx,whyFx);
   t.CheckTrue(okGold, "RT-002g",
               "gold-like symbol sizes inside a 1000 budget (why='"+whyGold+"')");
   t.CheckTrue(okFx, "RT-002h",
               "fx-like symbol sizes inside the same 1000 budget (why='"+whyFx+"')");
   t.CheckNear(volGoldGold,20.0,1e-9, "RT-002i",
               "gold-like volume is 20.00 lots at a 0.50 stop for 1000 budget");
   t.CheckNear(volFx,0.02,1e-9, "RT-002j",
               "fx-like volume is 0.02 lots at the same 0.50 price stop for 1000 budget");
   t.CheckTrue(volGoldGold!=volFx, "RT-002k",
               "identical price stop and budget yield different volumes");
   t.CheckNear(riskGold,1000.0,1e-6, "RT-002l",
               "gold-like realised risk equals the budget");
   t.CheckNear(riskFx,1000.0,1e-6, "RT-002m",
               "fx-like realised risk equals the budget");
   t.CheckTrue(riskGold<=1000.0+1e-8 && riskFx<=1000.0+1e-8, "RT-002n",
               "neither symbol exceeds the risk budget");

   //--- an awkward budget must still never be exceeded --------------
   double volA=0, riskA=0; string whyA="";
   bool okA=CPositionSizer::CalcVolume("SMC_RT_FAKE_GOLD",SIDE_BUY,
                                       entryGold,stopGold,1033.33,gold,
                                       volA,riskA,whyA);
   t.CheckTrue(okA, "RT-002o",
               "gold-like symbol sizes inside an awkward 1033.33 budget");
   t.CheckTrue(riskA<=1033.33+1e-6, "RT-002p",
               "awkward-budget realised risk never exceeds the budget");
   t.CheckNear(volA,20.66,1e-9, "RT-002q",
               "awkward budget floors to the 0.01 volume step (20.66)");
  }

//+------------------------------------------------------------------+
//| RT-003 — different volume steps                                   |
//|                                                                  |
//|  step 0.01 vs step 0.1 on otherwise identical symbols/budget: the  |
//|  volume must be a multiple of each symbol's own step and the        |
//|  realised risk must stay inside the budget.                        |
//+------------------------------------------------------------------+
void RTT_TestVolumeSteps(CSMCTestRunner &t)
  {
   t.Suite("RT-003 per-symbol volume step");

   SSymbolSpecs fine, coarse;
   RTT_MakeSpecs(fine,   2, 0.01, 1.0, 0.01, 0.01, 100.0);
   RTT_MakeSpecs(coarse, 2, 0.01, 1.0, 0.1,  0.1,  100.0);
   t.CheckTrue(fine.volumeStep!=coarse.volumeStep, "RT-003a",
               "the two fabricated symbols have different volume steps");

   double entry=2000.00, stop=1999.50, budget=777.0;
   double volFine=0, riskFine=0, volCoarse=0, riskCoarse=0;
   string whyFine="", whyCoarse="";

   bool okFine=CPositionSizer::CalcVolume("SMC_RT_FAKE_FINE",SIDE_BUY,entry,stop,
                                          budget,fine,volFine,riskFine,whyFine);
   bool okCoarse=CPositionSizer::CalcVolume("SMC_RT_FAKE_COARSE",SIDE_BUY,entry,stop,
                                            budget,coarse,volCoarse,riskCoarse,whyCoarse);
   t.CheckTrue(okFine, "RT-003b",
               "step-0.01 symbol sizes inside a 777 budget (why='"+whyFine+"')");
   t.CheckTrue(okCoarse, "RT-003c",
               "step-0.1 symbol sizes inside a 777 budget (why='"+whyCoarse+"')");

   //--- raw volume = 777/50 = 15.54 -> 15.54 (0.01) vs 15.5 (0.1)
   t.CheckNear(volFine,15.54,1e-9, "RT-003d",
               "step 0.01 keeps 15.54 lots");
   t.CheckNear(volCoarse,15.5,1e-9, "RT-003e",
               "step 0.1 floors the same budget to 15.5 lots");
   t.CheckTrue(volFine!=volCoarse, "RT-003f",
               "different volume steps produce different volumes");

   //--- each volume must be a multiple of its OWN step ---------------
   double stepsFine=volFine/fine.volumeStep;
   double stepsCoarse=volCoarse/coarse.volumeStep;
   t.CheckNear(stepsFine,MathRound(stepsFine),1e-6, "RT-003g",
               "fine volume is an exact multiple of step 0.01");
   t.CheckNear(stepsCoarse,MathRound(stepsCoarse),1e-6,"RT-003h",
               "coarse volume is an exact multiple of step 0.1");

   //--- and the realised risk must not exceed the budget -------------
   t.CheckLess(riskFine,budget+1e-6, "RT-003i",
               "fine-step realised risk stays inside the budget");
   t.CheckLess(riskCoarse,budget+1e-6, "RT-003j",
               "coarse-step realised risk stays inside the budget");
   t.CheckNear(riskCoarse,775.0,1e-6, "RT-003k",
               "coarse-step realised risk is 775 (15.5 x 50), below 777");

   //--- rounding DOWN is what guarantees the ceiling ------------------
   t.CheckNear(CPositionSizer::RoundDownToStep(15.54,0.01),15.54,1e-9,"RT-003l",
               "RoundDownToStep(15.54, 0.01) keeps 15.54");
   t.CheckNear(CPositionSizer::RoundDownToStep(15.54,0.1),15.5,1e-9,"RT-003m",
               "RoundDownToStep(15.54, 0.1) truncates to 15.5");
   double coarseRaw=budget/(0.5/0.01*1.0);            // 15.54
   t.CheckLess(CPositionSizer::RoundDownToStep(coarseRaw,0.1),coarseRaw+1e-9,"RT-003n",
               "coarse rounding never rounds the raw volume UP");
  }

//+------------------------------------------------------------------+
//| RT-004 — different digits / volume precision                      |
//|                                                                  |
//|  Volume arithmetic must follow the symbol's own step (which is the |
//|  precision carrier), and the resulting size must survive          |
//|  normalisation at that symbol's digits without gaining money.     |
//+------------------------------------------------------------------+
void RTT_TestDigitsAndPrecision(CSMCTestRunner &t)
  {
   t.Suite("RT-004 per-symbol digits and volume precision");

   SSymbolSpecs twoDigit, fiveDigit, milliStep;
   RTT_MakeSpecs(twoDigit,  2, 0.01,    1.0, 0.01,   0.01, 100.0);
   RTT_MakeSpecs(fiveDigit, 5, 0.00001, 1.0, 0.01,   0.01, 100.0);
   RTT_MakeSpecs(milliStep, 3, 0.001,   1.0, 0.001,  0.001,100.0);

   //--- the same STEP on symbols with different DIGITS gives the same
   //--- volume: volume is a step-domain quantity, never a price one.
   double v2=0,r2=0,v5=0,r5=0; string w2="",w5="";
   bool ok2=CPositionSizer::CalcVolume("SMC_RT_FAKE_D2",SIDE_BUY,2000.00,1999.50,
                                       777.0,twoDigit,v2,r2,w2);
   bool ok5=CPositionSizer::CalcVolume("SMC_RT_FAKE_D5",SIDE_BUY,1.10000,1.09950,
                                       777.0,fiveDigit,v5,r5,w5);
   t.CheckTrue(ok2 && ok5, "RT-004a",
               "both digit variants size successfully");
   t.CheckNear(v2,v5,1e-12, "RT-004b",
               "same step + same price distance => same volume at any digits");
   t.CheckNear(v2,15.54,1e-9, "RT-004c",
               "2-digit symbol volume is 15.54 for the 777 budget");
   t.CheckNear(v5,15.54,1e-9, "RT-004d",
               "5-digit symbol volume is 15.54 for the same budget");

   //--- normalising the volume at each symbol's digits must not change
   //--- the value (a digits bug would create 15.540000001 style dust).
   t.CheckNear(NormalizeDouble(v2,2),v2,1e-12, "RT-004e",
               "2-digit symbol volume survives normalisation at digits=2");
   t.CheckNear(NormalizeDouble(v5,5),v5,1e-12, "RT-004f",
               "5-digit symbol volume survives normalisation at digits=5");

   //--- finer step is honoured independently of digits ---------------
   double vMilli=0,rMilli=0; string wMilli="";
   bool okMilli=CPositionSizer::CalcVolume("SMC_RT_FAKE_MILLI",SIDE_BUY,2.00000,1.99000,
                                          1000.0,milliStep,vMilli,rMilli,wMilli);
   t.CheckTrue(okMilli, "RT-004g",
               "step-0.001 symbol sizes inside a 1000 budget (why='"+wMilli+"')");
   t.CheckNear(vMilli,100.0,1e-9, "RT-004h",
               "step-0.001 symbol volume is 100.000 lots (1.00 price stop)");
   t.CheckTrue(rMilli<=1000.0+1e-6, "RT-004i",
               "fine-step volume never exceeds the 1000 budget");
   double stepsMilli=vMilli/milliStep.volumeStep;
   t.CheckNear(stepsMilli,MathRound(stepsMilli),1e-6, "RT-004j",
               "fine-step volume is an exact multiple of 0.001");

   //--- shape validation is step-driven, not digits-driven -----------
   string shapeWhy="";
   t.CheckTrue(CPositionSizer::ShapeOk(15.54,twoDigit,shapeWhy), "RT-004k",
               "15.54 is a valid shape for step 0.01");
   t.CheckFalse(CPositionSizer::ShapeOk(15.545,twoDigit,shapeWhy),"RT-004l",
                "15.545 is rejected as a shape for step 0.01");
   t.CheckFalse(CPositionSizer::ShapeOk(0.0055,milliStep,shapeWhy),"RT-004m",
                "0.0055 is rejected as a shape for step 0.001 (not a multiple)");
   t.CheckTrue(CPositionSizer::ShapeOk(0.005,milliStep,shapeWhy),"RT-004n",
               "0.005 is accepted as a shape for step 0.001 (exact multiple)");
  }

//+------------------------------------------------------------------+
//| RT-005 — session gating                                           |
//|                                                                  |
//|  CSessionManager is a pure function of (config, UTC instant). One  |
//|  instant inside the configured window must be allowed while an     |
//|  instant outside BOTH windows must be blocked.                     |
//+------------------------------------------------------------------+
void RTT_TestSessions(CSMCTestRunner &t)
  {
   t.Suite("RT-005 session gating");

   CSMCConfig cfg;
   cfg.UseSessions      = true;
   cfg.LondonTimeZone   = SESSION_TZ_UTC;   // deterministic: no DST lookup
   cfg.NyTimeZone       = SESSION_TZ_UTC;
   cfg.LondonStartHour  = 8;  cfg.LondonStartMinute = 0;
   cfg.LondonEndHour    = 16; cfg.LondonEndMinute   = 30;
   cfg.NyStartHour      = 13; cfg.NyStartMinute     = 30;
   cfg.NyEndHour        = 21; cfg.NyEndMinute       = 30;

   CSessionManager sm;
   bool ok=sm.Init(&cfg);
   t.CheckTrue(ok, "RT-005a", "session manager initialises with the fabricated config");
   t.CheckTrue(sm.IsValid(), "RT-005b", "fabricated session config is valid");

   //--- inside the London window (10:00 UTC) -------------------------
   datetime inLondon=RTT_Utc(2024,1,15,10,0,0);
   t.CheckTrue(sm.IsEntryAllowed(inLondon), "RT-005c",
               "10:00 UTC is inside the London window => entry allowed");
   t.CheckInt((int)sm.ActiveSession(inLondon),(int)SESSION_LONDON,"RT-005d",
              "10:00 UTC resolves to the London session");
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON,inLondon),"RT-005e",
               "IsSessionActive(London, 10:00) is true");
   t.CheckFalse(sm.IsSessionActive(SESSION_NEWYORK,inLondon),"RT-005f",
                "IsSessionActive(NY, 10:00) is false (NY opens at 13:30)");

   //--- outside BOTH windows (03:00 UTC) ----------------------------
   datetime outOfSession=RTT_Utc(2024,1,15,3,0,0);
   t.CheckFalse(sm.IsEntryAllowed(outOfSession), "RT-005g",
                "03:00 UTC is outside both windows => entry blocked");
   t.CheckInt((int)sm.ActiveSession(outOfSession),(int)SESSION_OFF,"RT-005h",
              "03:00 UTC resolves to SESSION_OFF");
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON,outOfSession),"RT-005i",
                "IsSessionActive(London, 03:00) is false");
   t.CheckFalse(sm.IsSessionActive(SESSION_NEWYORK,outOfSession),"RT-005j",
                "IsSessionActive(NY, 03:00) is false");

   //--- NY-only instant (17:00 UTC: London closed 16:30 --------------
   datetime nyOnly=RTT_Utc(2024,1,15,17,0,0);
   t.CheckTrue(sm.IsEntryAllowed(nyOnly), "RT-005k",
               "17:00 UTC is inside the NY window only => entry allowed");
   t.CheckInt((int)sm.ActiveSession(nyOnly),(int)SESSION_NEWYORK,"RT-005l",
              "17:00 UTC resolves to the New York session");
   t.CheckFalse(sm.IsSessionActive(SESSION_LONDON,nyOnly),"RT-005m",
                "17:00 UTC is outside the London window");

   //--- both windows open: the documented priority is London first ----
   datetime both=RTT_Utc(2024,1,15,15,0,0);
   t.CheckTrue(sm.IsSessionActive(SESSION_LONDON,both), "RT-005n",
               "15:00 UTC is inside the London window");
   t.CheckTrue(sm.IsSessionActive(SESSION_NEWYORK,both), "RT-005o",
               "15:00 UTC is inside the NY window");
   t.CheckInt((int)sm.ActiveSession(both),(int)SESSION_LONDON,"RT-005p",
              "when both windows overlap the London label wins (documented order)");

   //--- sessions disabled by configuration => always allowed ---------
   CSMCConfig noSessions;
   noSessions.UseSessions=false;
   CSessionManager smOff;
   smOff.Init(&noSessions);
   t.CheckTrue(smOff.IsEntryAllowed(outOfSession), "RT-005q",
               "UseSessions=false removes the entry gate");

   //--- invalid configuration is fail-closed -------------------------
   CSMCConfig bad;
   bad.UseSessions=true;
   bad.LondonStartHour=99;
   CSessionManager smBad;
   bool badOk=smBad.Init(&bad);
   t.CheckFalse(badOk, "RT-005r",
                "an invalid session clock makes Init() fail (fail-closed)");
   t.CheckFalse(smBad.IsEntryAllowed(inLondon), "RT-005s",
                "an invalid session manager never allows an entry");

   //--- HONEST LIMIT: the gate has NO symbol parameter, so per-symbol
   //--- session windows are not supported by the runtime (audit GAP).
   t.Info("RT-005t: session gate is EA-global (config + UTC only) — "
          "per-symbol trading hours are NOT configurable; audited as GAP");
  }

//+------------------------------------------------------------------+
//| RT-006 — missing / short history is FAIL-CLOSED                   |
//|                                                                  |
//|  A context whose data cache has never been filled (no CopyRates,   |
//|  i.e. an empty/short dataset) must:                                |
//|    * report HistoryReady() == false and name every not-ready slot, |
//|    * return an EMPTY closed-bar array for the setup timeframe,     |
//|    * make the per-strategy gate reject with REJ_HISTORY_NOT_READY. |
//+------------------------------------------------------------------+
void RTT_TestMissingHistory(CSMCTestRunner &t)
  {
   t.Suite("RT-006 missing history is fail-closed");

   CSymbolContext ctx;
   bool ok=ctx.Init("SMC_RT_FAKE_NOHIST",0,NULL);
   t.CheckTrue(ok, "RT-006a",
               "a context can be created without any history being loaded");

   //--- 1) the runtime's per-symbol gate predicate is FALSE ---------
   t.CheckFalse(ctx.data.HistoryReady(), "RT-006b",
                "HistoryReady() is false on an empty dataset (fail-closed)");
   t.CheckFalse(ctx.analysis.historyReady, "RT-006c",
                "the analysis snapshot is marked history-not-ready before any scan");

   string notReady=ctx.data.NotReadySlots();
   t.Check(StringFind(notReady,"M15")>=0, "RT-006d",
           "NotReadySlots() names the M15 slot ("+notReady+")");
   t.Check(StringFind(notReady,"H4")>=0, "RT-006e",
           "NotReadySlots() names the H4 slot ("+notReady+")");
   t.Check(StringFind(notReady,"M1")>=0, "RT-006f",
           "NotReadySlots() names the M1 slot ("+notReady+")");

   //--- 2) closed-bar reads must be EMPTY, never fabricated ---------
   MqlRates setupBars[];
   int nSetup=ctx.data.ClosedBars(TF_SETUP,setupBars);
   t.CheckInt(nSetup,0, "RT-006g",
              "ClosedBars(M15) returns 0 bars for a symbol with no history");
   t.CheckInt(ArraySize(setupBars),0, "RT-006h",
              "ClosedBars(M15) leaves the output array empty (no stale bars)");
   MqlRates m1Bars[];
   int nM1=ctx.data.ClosedBars(TF_EXEC,m1Bars);
   t.CheckInt(nM1,0, "RT-006i",
              "ClosedBars(M1) returns 0 bars for a symbol with no history");
   t.CheckFalse(ctx.data.IsNewBarOn(TF_SETUP), "RT-006j",
                "no new-bar is reported without a first bar");

   //--- 3) the reachable strategy gate returns REJ_HISTORY_NOT_READY -
   //---    Type2 requires an active campaign, so fabricate the binding
   //---    and stop right before the history check.
   CSMCConfig cfg;
   CType2Scaling type2;
   type2.Init(&cfg,NULL,ENTRY_TYPE_2);
   type2.SetEnabled(true);
   t.CheckTrue(type2.Enabled(), "RT-006k",
               "Type2 engine is enabled for the gate test");

   ctx.campaignId=4242;
   ctx.campaignState=CAMP_PROTECTED;
   SStrategySignal sig;
   SMCInitSignal(sig,ENTRY_TYPE_2);
   datetime now=RTT_Utc(2024,1,15,10,0,0);
   bool accepted=type2.Evaluate(&ctx,now,sig);

   t.CheckFalse(accepted, "RT-006l",
                "Type2 refuses to evaluate a symbol whose history is not ready");
   t.CheckInt((int)sig.reject,(int)REJ_HISTORY_NOT_READY, "RT-006m",
              "rejection reason is REJ_HISTORY_NOT_READY");
   t.Check(SMCRejectText(sig.reject)=="HISTORY_NOT_READY", "RT-006n",
           "the rejection reason carries the machine-readable HISTORY_NOT_READY text");
   t.CheckFalse(sig.ready, "RT-006o",
                "the signal is not marked ready");
   t.CheckFalse(sig.waiting, "RT-006p",
                "a history failure is a rejection, not a 'waiting for price' state");
   t.Check(StringLen(sig.note)>0, "RT-006q",
           "the rejection carries a diagnostic note ("+sig.note+")");

   //--- 4) the failure is per symbol: a second context is unaffected -
   CSymbolContext ctx2;
   ctx2.Init("SMC_RT_FAKE_NOHIST2",1,NULL);
   t.CheckFalse(ctx2.data.HistoryReady(), "RT-006r",
                "the second symbol is independently not-ready (nothing propagates)");
   t.CheckInt(ctx.campaignId,4242, "RT-006s",
              "the history failure does not clear the symbol's campaign binding");
   t.CheckInt(ctx2.campaignId,0, "RT-006t",
              "the history failure on symbol A does not create a binding on B");

   t.Info("RT-006u: COrderValidator::HistoryFresh (OrderValidator.mqh) is "
          "private and needs TERMINAL_CONNECTED + live Bars(M1) + a live tick; "
          "it is exercised only in the Strategy Tester. The runtime-level "
          "predicate tested here is CSymbolMultiTimeframe::HistoryReady().");
  }

//+------------------------------------------------------------------+
//| RT-007 — restart with persisted setup/campaign state              |
//|                                                                  |
//|  A campaign restored after a restart must bind to ONE symbol       |
//|  context, must not be restorable twice, must leave every other     |
//|  symbol untouched, and neither state machine may skip a state.     |
//+------------------------------------------------------------------+
void RTT_TestRestorePersistedState(CSMCTestRunner &t)
  {
   t.Suite("RT-007 restart with persisted campaign state");

   CCampaignRisk camp;
   bool okInit=camp.Init(1.0,8,NULL,NULL);
   t.CheckTrue(okInit, "RT-007a",
               "campaign store initialises without a logger or id generator");
   t.CheckInt(camp.Count(),0, "RT-007b", "campaign store starts empty");

   CSymbolContext ctxA, ctxB;
   ctxA.Init("SMC_RT_FAKE_RESTORE_A",0,NULL);
   ctxB.Init("SMC_RT_FAKE_RESTORE_B",1,NULL);

   //--- restore the persisted campaign for symbol A only -------------
   bool restored=camp.RestoreCampaign((SMCId)9001,"SMC_RT_FAKE_RESTORE_A",
                                      ENTRY_TYPE_1,SIDE_BUY,CAMP_INITIAL_ENTRY,
                                      1000.0,1990.0,2000.0,
                                      RTT_Utc(2024,1,15,8,0,0),false,0.0);
   t.CheckTrue(restored, "RT-007c",
               "a persisted campaign is restored into the campaign store");
   t.CheckInt(camp.Count(),1, "RT-007d",
              "the campaign store holds exactly one campaign after restore");
   t.CheckTrue(camp.HasActiveOnSymbol("SMC_RT_FAKE_RESTORE_A"),"RT-007e",
               "the restored campaign is active on symbol A");
   t.CheckFalse(camp.HasActiveOnSymbol("SMC_RT_FAKE_RESTORE_B"),"RT-007f",
                "the restored campaign is NOT active on symbol B");

   CCampaign c;
   bool got=camp.GetById((SMCId)9001,c);
   t.CheckTrue(got, "RT-007g", "the restored campaign is retrievable by id");
   if(got)
     {
      t.Check(c.symbol=="SMC_RT_FAKE_RESTORE_A", "RT-007h",
              "the restored campaign keeps its own symbol (no cross-binding)");
      t.CheckNear(c.budgetMoney,1000.0,1e-9, "RT-007i",
                  "the restored campaign keeps its persisted budget");
      t.CheckInt((int)c.state,(int)CAMP_INITIAL_ENTRY,"RT-007j",
                 "the restored campaign keeps its persisted state");
     }

   //--- restoring the same id twice must be refused (no double count)
   bool again=camp.RestoreCampaign((SMCId)9001,"SMC_RT_FAKE_RESTORE_A",
                                   ENTRY_TYPE_1,SIDE_BUY,CAMP_INITIAL_ENTRY,
                                   1000.0,1990.0,2000.0,
                                   RTT_Utc(2024,1,15,8,0,0),false,0.0);
   t.CheckFalse(again, "RT-007k",
                "restoring the same campaign id twice is refused");
   t.CheckInt(camp.Count(),1, "RT-007l",
              "the refused duplicate restore did not add a campaign");

   //--- binding one context must leave the other pristine -------------
   ctxA.campaignId=9001;
   ctxA.campaignState=CAMP_INITIAL_ENTRY;
   t.CheckInt(ctxA.campaignId,9001, "RT-007m",
              "symbol A's context can bind the restored campaign id");
   t.CheckInt(ctxB.campaignId,0, "RT-007n",
              "symbol B's context remains unbound");
   t.CheckInt((int)ctxB.campaignState,(int)CAMP_NONE, "RT-007o",
              "symbol B's campaign state remains CAMP_NONE");
   t.CheckFalse(ctxB.setups[0].active, "RT-007p",
                "symbol B's setup is not activated by A's restore");

   //--- a restored setup may not skip a strategy state ---------------
   CStrategyStateMachine sm;
   sm.Init("SMC_RT_FAKE_RESTORE_A",ENTRY_TYPE_1,NULL);
   t.CheckInt((int)sm.State(),(int)STRAT_IDLE, "RT-007q",
              "a restored symbol's strategy machine starts at IDLE");
   bool skip=sm.Transition(STRAT_EXECUTING,"restore","try to jump straight to EXECUTING");
   t.CheckFalse(skip, "RT-007r",
                "IDLE -> EXECUTING is refused (no state may be skipped)");
   t.CheckInt((int)sm.State(),(int)STRAT_IDLE, "RT-007s",
              "the refused transition leaves the machine at IDLE");
   t.CheckTrue(sm.Transition(STRAT_HTF_CONTEXT_READY,"restore","legal first step"),"RT-007t",
               "IDLE -> HTF_CONTEXT_READY is allowed");
   bool skip2=sm.Transition(STRAT_RISK_VALIDATION,"restore","try to skip POI/sweep");
   t.CheckFalse(skip2, "RT-007u",
                "HTF_CONTEXT_READY -> RISK_VALIDATION is refused (skips POI/sweep/retest)");
   t.CheckInt((int)sm.State(),(int)STRAT_HTF_CONTEXT_READY,"RT-007v",
              "the machine stays at HTF_CONTEXT_READY after the refused skip");

   //--- the campaign state machine enforces the same discipline ------
   CCampaignStateMachine csm;
   csm.Init((SMCId)9001,NULL);
   t.CheckFalse(csm.Transition(CAMP_SCALING_ALLOWED,"restore"),"RT-007w",
                "CAMP_NONE -> CAMP_SCALING_ALLOWED is refused");
   t.CheckTrue(csm.Transition(CAMP_INITIAL_ENTRY,"restore"),"RT-007x",
               "CAMP_NONE -> CAMP_INITIAL_ENTRY is allowed");
   t.CheckFalse(csm.Transition(CAMP_CLOSED,"restore"),"RT-007y",
                "CAMP_INITIAL_ENTRY -> CAMP_CLOSED is refused (must pass CLOSING)");

   t.Info("RT-007z: the pure restore path above works, but the RUNTIME never "
          "calls CCampaignRisk::RestoreCampaign (audit FAIL: ctx.campaignId is "
          "never re-bound after restart) — verified by code trace, not here.");
  }

//+------------------------------------------------------------------+
//| RT-008 — magic ownership per strategy                             |
//|                                                                  |
//|  Owned: base (legacy), base+1..base+3 (Type 1..3).                 |
//|  NOT owned: base+4, base-1, 0, negative, foreign ranges.           |
//+------------------------------------------------------------------+
void RTT_TestMagicOwnership(CSMCTestRunner &t)
  {
   t.Suite("RT-008 magic ownership partition");

   const long base=771000;

   t.CheckTrue(CTradeExecutor::MagicOwned(base,base), "RT-008a",
               "base magic itself is owned (documented legacy slot)");
   t.CheckTrue(CTradeExecutor::MagicOwned(base+1,base), "RT-008b",
               "base+1 (Type 1) is owned");
   t.CheckTrue(CTradeExecutor::MagicOwned(base+2,base), "RT-008c",
               "base+2 (Type 2) is owned");
   t.CheckTrue(CTradeExecutor::MagicOwned(base+3,base), "RT-008d",
               "base+3 (Type 3) is owned");
   t.CheckFalse(CTradeExecutor::MagicOwned(base+4,base), "RT-008e",
                "base+4 is NOT owned (outside the strategy partition)");
   t.CheckFalse(CTradeExecutor::MagicOwned(base+5,base), "RT-008f",
                "base+5 is NOT owned");
   t.CheckFalse(CTradeExecutor::MagicOwned(base-1,base), "RT-008g",
                "base-1 is NOT owned (foreign magic just below the base)");
   t.CheckFalse(CTradeExecutor::MagicOwned(0,base), "RT-008h",
                "magic 0 is NOT owned (manual/unset position)");
   t.CheckFalse(CTradeExecutor::MagicOwned(-1,base), "RT-008i",
                "a negative magic is NOT owned");
   t.CheckFalse(CTradeExecutor::MagicOwned(-(base+1),base), "RT-008j",
                "a negative copy of an owned magic is NOT owned");
   t.CheckFalse(CTradeExecutor::MagicOwned(999999,base), "RT-008k",
                "an unrelated foreign magic is NOT owned");
   t.CheckFalse(CTradeExecutor::MagicOwned(base,0), "RT-008l",
                "an invalid (0) base owns nothing");

   //--- CPositionManager::OwnsMagic is the same single predicate -----
   t.CheckTrue(CPositionManager::OwnsMagic(base,base), "RT-008m",
               "CPositionManager::OwnsMagic agrees on the base magic");
   t.CheckTrue(CPositionManager::OwnsMagic(base+2,base), "RT-008n",
               "CPositionManager::OwnsMagic agrees on base+2");
   t.CheckFalse(CPositionManager::OwnsMagic(base+4,base), "RT-008o",
                "CPositionManager::OwnsMagic rejects base+4");
   t.CheckFalse(CPositionManager::OwnsMagic(0,base), "RT-008p",
                "CPositionManager::OwnsMagic rejects magic 0");

   //--- MagicForStrategy covers exactly the owned partition ----------
   CSMCConfig cfg;
   cfg.MagicBase=base;
   t.CheckInt(cfg.MagicForStrategy(ENTRY_TYPE_1),base+1,"RT-008q",
              "Type 1 magic is base+1");
   t.CheckInt(cfg.MagicForStrategy(ENTRY_TYPE_2),base+2,"RT-008r",
              "Type 2 magic is base+2");
   t.CheckInt(cfg.MagicForStrategy(ENTRY_TYPE_3),base+3,"RT-008s",
              "Type 3 magic is base+3");
   t.CheckTrue(CTradeExecutor::MagicOwned(cfg.MagicForStrategy(ENTRY_TYPE_1),cfg.MagicBase),
               "RT-008t", "the magic produced for Type 1 is owned");
   t.CheckTrue(CTradeExecutor::MagicOwned(cfg.MagicForStrategy(ENTRY_TYPE_2),cfg.MagicBase),
               "RT-008u", "the magic produced for Type 2 is owned");
   t.CheckTrue(CTradeExecutor::MagicOwned(cfg.MagicForStrategy(ENTRY_TYPE_3),cfg.MagicBase),
               "RT-008v", "the magic produced for Type 3 is owned");

   t.Info("RT-008w: magic is per STRATEGY, not per SYMBOL — two symbols of the "
          "same entry type share a magic and are distinguished by symbol ticket "
          "(audited, PASS: ManagePositions filters by magic then manages by ticket).");
  }

//+------------------------------------------------------------------+
//| RT-009 — symbol registry de-duplication / trim                    |
//|                                                                  |
//|  CSymbolRegistry::Init needs the terminal symbol table, so the     |
//|  pure list parsing is tested through CSMCConfig::GetSymbols.       |
//+------------------------------------------------------------------+
void RTT_TestSymbolListParsing(CSMCTestRunner &t)
  {
   t.Suite("RT-009 symbol list parse, trim, de-dup");

   CSMCConfig cfg;

   //--- spacing + empty tokens are trimmed/ignored -------------------
   cfg.SymbolsCsv=" XAUUSD , EURUSD ,,XAUUSD ";
   string syms[];
   int n=cfg.GetSymbols(syms);
   t.CheckInt(n,3, "RT-009a",
              "GetSymbols keeps the three non-empty entries of the CSV");
   if(n==3)
     {
      t.Check(syms[0]=="XAUUSD", "RT-009b",
              "GetSymbols trims the left/right spaces of entry 0");
      t.Check(syms[1]=="EURUSD", "RT-009c",
              "GetSymbols trims the left/right spaces of entry 1");
      t.Check(syms[2]=="XAUUSD", "RT-009d",
              "GetSymbols KEEPS the duplicate (de-dup happens in the registry)");
     }

   //--- whitespace-only token: counted by SymbolCount, dropped by
   //--- GetSymbols. This is the current (inconsistent) behaviour and is
   //--- reported as an audit finding, not silently accepted.
   cfg.SymbolsCsv="XAUUSD, ,EURUSD";
   string syms2[];
   int n2=cfg.GetSymbols(syms2);
   t.CheckInt(n2,2, "RT-009e",
              "GetSymbols drops a whitespace-only CSV token");
   t.CheckInt(cfg.SymbolCount(),3, "RT-009f",
              "SymbolCount counts the whitespace-only token (inconsistent with GetSymbols)");

   //--- empty configuration -----------------------------------------
   cfg.SymbolsCsv="";
   string syms3[];
   t.CheckInt(cfg.GetSymbols(syms3),0, "RT-009g",
              "an empty symbol list yields no symbols");
   t.CheckInt(cfg.SymbolCount(),0, "RT-009h",
              "an empty symbol list has SymbolCount 0");

   //--- registry is fail-closed without resolvable symbol names ------
   CSymbolRegistry reg;
   bool regOk=reg.Init("",16,NULL);
   t.CheckFalse(regOk, "RT-009i",
                "registry init fails on an empty symbol list (fail-closed)");
   t.CheckInt(reg.Count(),0, "RT-009j",
              "registry count is 0 after the failed init");
   t.CheckFalse(reg.IsInitialised(), "RT-009k",
                "registry reports not-initialised after the failed init");

   //--- unknown names (e.g. a suffixed name the terminal does not have)
   CSymbolRegistry reg2;
   bool reg2Ok=reg2.Init("SMC_RT_FAKE_ZZZ001,SMC_RT_FAKE_ZZZ002",16,NULL);
   t.CheckFalse(reg2Ok, "RT-009l",
                "registry init fails when no listed symbol exists in the terminal");
   t.CheckInt(reg2.Count(),0, "RT-009m",
              "no symbol is registered from unresolvable names");
   t.CheckFalse(reg2.Contains("SMC_RT_FAKE_ZZZ001"), "RT-009n",
                "an unresolvable symbol is not registered");

   t.Info("RT-009o: CSymbolRegistry is a terminal-symbol-table test only; it "
          "needs no broker/market data but it does need real symbol names. "
          "NOTE (audit): there is NO base-symbol/suffix resolution, so a "
          "broker whose symbols are e.g. XAUUSD.m requires the operator to "
          "list the exact suffixed names.");
  }

//+------------------------------------------------------------------+
//| RT-010 — duplicate execution key composition                      |
//|                                                                  |
//|  The key must be deterministic and must change when ANY of its     |
//|  components changes, otherwise two symbols or two setups could     |
//|  suppress each other.                                              |
//+------------------------------------------------------------------+
void RTT_TestDuplicateKey(CSMCTestRunner &t)
  {
   t.Suite("RT-010 duplicate-execution key composition");

   const datetime bar1=RTT_Utc(2024,1,15,9,15,0);
   const datetime bar2=RTT_Utc(2024,1,15,9,30,0);

   string k=CSMCSignalDeduper::MakeKey("XAUUSD",ENTRY_TYPE_1,SIDE_BUY,
                                       (SMCId)11,(SMCId)22,bar1);
   string kAgain=CSMCSignalDeduper::MakeKey("XAUUSD",ENTRY_TYPE_1,SIDE_BUY,
                                            (SMCId)11,(SMCId)22,bar1);
   t.Check(k==kAgain, "RT-010a",
           "identical inputs produce an identical key (idempotent)");
   t.Check(StringLen(k)>0, "RT-010b", "the key is non-empty");
   t.Check(StringFind(k,"XAUUSD")>=0, "RT-010c",
           "the key embeds the symbol ("+k+")");

   string kOtherSymbol=CSMCSignalDeduper::MakeKey("EURUSD",ENTRY_TYPE_1,SIDE_BUY,
                                                  (SMCId)11,(SMCId)22,bar1);
   t.Check(k!=kOtherSymbol, "RT-010d",
           "a different symbol produces a different key");

   string kOtherSide=CSMCSignalDeduper::MakeKey("XAUUSD",ENTRY_TYPE_1,SIDE_SELL,
                                                (SMCId)11,(SMCId)22,bar1);
   t.Check(k!=kOtherSide, "RT-010e",
           "a different side produces a different key");

   string kOtherType=CSMCSignalDeduper::MakeKey("XAUUSD",ENTRY_TYPE_2,SIDE_BUY,
                                                (SMCId)11,(SMCId)22,bar1);
   t.Check(k!=kOtherType, "RT-010f",
           "a different entry type produces a different key");

   string kOtherStructure=CSMCSignalDeduper::MakeKey("XAUUSD",ENTRY_TYPE_1,SIDE_BUY,
                                                     (SMCId)12,(SMCId)22,bar1);
   t.Check(k!=kOtherStructure, "RT-010g",
           "a different structureId produces a different key");

   string kOtherOb=CSMCSignalDeduper::MakeKey("XAUUSD",ENTRY_TYPE_1,SIDE_BUY,
                                              (SMCId)11,(SMCId)23,bar1);
   t.Check(k!=kOtherOb, "RT-010h",
           "a different obId produces a different key");

   string kOtherBar=CSMCSignalDeduper::MakeKey("XAUUSD",ENTRY_TYPE_1,SIDE_BUY,
                                               (SMCId)11,(SMCId)22,bar2);
   t.Check(k!=kOtherBar, "RT-010i",
           "a different bar time produces a different key (no re-entry on a new bar collision)");

   //--- the key must not collide across the symbol/side cross product -
   t.Check(kOtherSymbol!=kOtherSide, "RT-010j",
           "symbol and side differences produce distinct keys (no truncation collision)");
   t.Check(kOtherStructure!=kOtherOb, "RT-010k",
           "structureId and obId differences produce distinct keys (no field swallowing)");

   //--- the pure containment predicate is fail-open only on a MISS ---
   CSMCSignalDeduper dedup;
   t.CheckFalse(dedup.Contains(k), "RT-010l",
                "an empty deduper does not contain any key (fresh = no duplicates)");
   t.CheckFalse(dedup.Contains(kOtherSymbol), "RT-010m",
                "an empty deduper does not contain an unrelated key either");
   t.CheckInt(dedup.Count(),0, "RT-010n", "a fresh deduper is empty");

   t.Info("RT-010o: CSMCSignalDeduper::Register() persists to MQL5/Files on "
          "every call, so the unit test verifies key composition + the pure "
          "Contains() lookup; the persistence/restart round-trip is tester-only.");
  }

//+------------------------------------------------------------------+
//| Entry point                                                       |
//+------------------------------------------------------------------+
void RunRuntimeTests(CSMCTestRunner &t)
  {
   t.Info("RT: multi-symbol runtime invariants — broker-free unit layer. "
          "Runtime wiring (CExpertRuntime) is tester/integration only; see "
          "Documentation/PHASE1_RUNTIME_AUDIT.md for the traced evidence.");

   RTT_TestSymbolIsolation(t);
   RTT_TestPointAndTickSizes(t);
   RTT_TestVolumeSteps(t);
   RTT_TestDigitsAndPrecision(t);
   RTT_TestSessions(t);
   RTT_TestMissingHistory(t);
   RTT_TestRestorePersistedState(t);
   RTT_TestMagicOwnership(t);
   RTT_TestSymbolListParsing(t);
   RTT_TestDuplicateKey(t);
  }

#endif // SMC_TEST_RUNTIME_MQH
//+------------------------------------------------------------------+
