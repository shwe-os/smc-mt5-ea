//+------------------------------------------------------------------+
//|                                           Test_Phase3Fixes.mqh   |
//|  PHASE 3 - regression tests for the three defect fixes:           |
//|                                                                   |
//|    D1  a strategy machine that reached REJECTED/EXPIRED while no  |
//|        campaign is active is re-armed (shared helper used by the  |
//|        live runtime AND the replay engine)                        |
//|    D2  target / stop references must sit on the correct side of   |
//|        the entry (pure predicates used by all three strategies)   |
//|    D3  bounded waits: every non-terminal Wait that can repeat must |
//|        increment a counter and expire (covered by the strategy    |
//|        suites + the real-data run; the predicates are asserted    |
//|        here where they are testable without a broker)             |
//|                                                                   |
//|  BROKER-FREE. No data files, no terminal history.                 |
//+------------------------------------------------------------------+
#ifndef SMC_TESTS_PHASE3FIXES_MQH
#define SMC_TESTS_PHASE3FIXES_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Strategies/StrategyHelpers.mqh>

void RunPhase3FixTests(CSMCTestRunner &t)
  {
   //=== P3-001 - target must be on the profit side ==================
   t.Suite("PHASE3 / P3-001 target side predicate");
     {
      t.CheckTrue(CStrategyHelpers::TargetOnProfitSide(SIDE_BUY,1.10000,1.10500),
                  "P3-001a","BUY target above entry is valid");
      t.CheckFalse(CStrategyHelpers::TargetOnProfitSide(SIDE_BUY,1.10000,1.09500),
                   "P3-001b","BUY target below entry is refused");
      t.CheckTrue(CStrategyHelpers::TargetOnProfitSide(SIDE_SELL,4121.576,4100.000),
                  "P3-001c","SELL target below entry is valid");
      t.CheckFalse(CStrategyHelpers::TargetOnProfitSide(SIDE_SELL,4121.576,4173.680),
                   "P3-001d","SELL target above entry is refused (the Phase 2 D2 case)");
      t.CheckFalse(CStrategyHelpers::TargetOnProfitSide(SIDE_BUY,1.10000,1.10000),
                   "P3-001e","target equal to entry is refused");
      t.CheckFalse(CStrategyHelpers::TargetOnProfitSide(SIDE_SELL,1.10000,1.10000),
                   "P3-001f","target equal to entry is refused (SELL)");
      t.CheckFalse(CStrategyHelpers::TargetOnProfitSide(SIDE_BUY,1.10000,0.0),
                   "P3-001g","zero target is refused");
      t.CheckFalse(CStrategyHelpers::TargetOnProfitSide(SIDE_NONE,1.10000,1.10500),
                   "P3-001h","SIDE_NONE is refused");
     }

   //=== P3-002 - stop must be on the loss side =====================
   t.Suite("PHASE3 / P3-002 stop side predicate");
     {
      t.CheckTrue(CStrategyHelpers::StopOnLossSide(SIDE_BUY,1.10000,1.09500),
                  "P3-002a","BUY stop below entry is valid");
      t.CheckFalse(CStrategyHelpers::StopOnLossSide(SIDE_BUY,1.10000,1.10500),
                   "P3-002b","BUY stop above entry is refused");
      t.CheckTrue(CStrategyHelpers::StopOnLossSide(SIDE_SELL,4121.576,4130.985),
                  "P3-002c","SELL stop above entry is valid (the Phase 2 approved signal)");
      t.CheckFalse(CStrategyHelpers::StopOnLossSide(SIDE_SELL,4121.576,4110.000),
                   "P3-002d","SELL stop below entry is refused");
      t.CheckFalse(CStrategyHelpers::StopOnLossSide(SIDE_SELL,1.10000,1.10000),
                   "P3-002e","stop equal to entry is refused");
      t.CheckFalse(CStrategyHelpers::StopOnLossSide(SIDE_BUY,1.10000,0.0),
                   "P3-002f","zero stop is refused");
     }

   //=== P3-003 - the new rejection code is part of the contract ====
   t.Suite("PHASE3 / P3-003 rejection text");
     {
      t.Check(SMCRejectText(REJ_TARGET_REFERENCE_INVALID)=="TARGET_REFERENCE_INVALID",
              "P3-003a","REJ_TARGET_REFERENCE_INVALID has a stable text",
              SMCRejectText(REJ_TARGET_REFERENCE_INVALID));
      t.CheckTrue((int)REJ_TARGET_REFERENCE_INVALID==37,
                  "P3-003b","the new code is appended (no existing code renumbered)");
     }

   //=== P3-004 - D1: terminal machines are re-armed ================
   t.Suite("PHASE3 / P3-004 re-arm terminal strategy machines");
     {
      CSymbolContext ctx;
      bool ok=ctx.Init("SMC_P3_FAKE",0,NULL);
      t.CheckTrue(ok,"P3-004a","context initialises offline");
      ctx.campaignId=0;

      CStrategyStateMachine *sm1=ctx.StrategyMachine(ENTRY_TYPE_1);
      CStrategyStateMachine *sm2=ctx.StrategyMachine(ENTRY_TYPE_2);
      CStrategyStateMachine *sm3=ctx.StrategyMachine(ENTRY_TYPE_3);
      t.CheckTrue(sm1!=NULL && sm2!=NULL && sm3!=NULL,"P3-004b","the three machines exist");

      //--- drive two of them terminal, leave the third IDLE
      sm1.ForceState(STRAT_EXPIRED);
      sm2.ForceState(STRAT_REJECTED);
      //--- leave a trace of intermediate setup state that must be cleared
      ctx.setups[0].active=true;
      ctx.setups[0].stage=2;
      ctx.setups[0].poiId=77;
      ctx.setups[1].barsSince=9;

      int rearmed=CStrategyHelpers::ReArmTerminalStrategies(GetPointer(ctx),
                                                           "unit-test re-arm");
      t.CheckInt(rearmed,2,"P3-004c","exactly the two terminal machines are re-armed");
      t.CheckTrue(sm1.State()==STRAT_IDLE,"P3-004d","expired machine is back to IDLE");
      t.CheckTrue(sm2.State()==STRAT_IDLE,"P3-004e","rejected machine is back to IDLE");
      t.CheckTrue(sm3.State()==STRAT_IDLE,"P3-004f","idle machine stays IDLE");
      t.CheckFalse(ctx.setups[0].active,"P3-004g","setup 0 active flag cleared");
      t.CheckInt(ctx.setups[0].stage,0,"P3-004h","setup 0 stage cleared");
      t.CheckTrue(ctx.setups[0].poiId==0,"P3-004i","setup 0 POI id cleared");
      t.CheckInt(ctx.setups[1].barsSince,0,"P3-004j","setup 1 expiry counter cleared");

      //--- a second call must be a no-op (nothing terminal any more)
      int again=CStrategyHelpers::ReArmTerminalStrategies(GetPointer(ctx),"again");
      t.CheckInt(again,0,"P3-004k","re-arm is idempotent when no machine is terminal");
     }

   //=== P3-005 - D1/D6: a campaign does not block the re-arm =======
   t.Suite("PHASE3 / P3-005 re-arm is independent of the campaign");
     {
      CSymbolContext ctx;
      ctx.Init("SMC_P3_FAKE2",0,NULL);
      ctx.campaignId=4242;
      CStrategyStateMachine *sm=ctx.StrategyMachine(ENTRY_TYPE_1);
      sm.ForceState(STRAT_EXPIRED);
      int rearmed=CStrategyHelpers::ReArmTerminalStrategies(GetPointer(ctx),"campaign active");
      t.CheckInt(rearmed,1,"P3-005a","a live campaign does NOT block the re-arm");
      t.CheckTrue(sm.State()==STRAT_IDLE,
                  "P3-005b","the machine returns to IDLE so the scanner keeps looking");
     }

   //=== P3-006 - D1: only terminal states are touched ==============
   t.Suite("PHASE3 / P3-006 active setup states are never reset");
     {
      CSymbolContext ctx;
      ctx.Init("SMC_P3_FAKE3",0,NULL);
      ctx.campaignId=0;
      CStrategyStateMachine *sm=ctx.StrategyMachine(ENTRY_TYPE_1);
      sm.ForceState(STRAT_WAITING_FOR_RETEST);
      ctx.setups[0].active=true;
      ctx.setups[0].stage=1;
      int rearmed=CStrategyHelpers::ReArmTerminalStrategies(GetPointer(ctx),"mid-setup");
      t.CheckInt(rearmed,0,"P3-006a","a mid-setup machine is not re-armed");
      t.CheckTrue(sm.State()==STRAT_WAITING_FOR_RETEST,
                  "P3-006b","the mid-setup state is preserved");
      t.CheckTrue(ctx.setups[0].active,"P3-006c","the mid-setup state is not cleared");
     }

   //=== P3-007 - configuration default reflects the fixed behaviour =
   t.Suite("PHASE3 / P3-007 configuration default");
     {
      SReplayConfig cfg;
      SMCReplayConfigDefaults(cfg);
      t.CheckTrue(cfg.rearmAfterTerminalState,
                  "P3-007a","the re-arm rule is ON by default (production parity)");
      t.CheckFalse(cfg.verboseProgress,
                   "P3-007b","progress logging is OFF by default (deterministic logs)");
     }

   //=== P3-008 - D7: capacity hygiene keeps the stores usable ======
   t.Suite("PHASE3 / P3-008 capacity pruning");
     {
      //--- (a) liquidity map: pressure pruning frees capacity for new levels
      CLiquidityEngine liq;
      t.CheckTrue(liq.Init(8),"P3-008a","liquidity engine initialises with capacity 8");
      datetime t0=(datetime)1720000000;
      for(int i=0;i<8;i++)
         liq.AddLevel(LIQ_SWING_HIGH,1.10000+i*0.00100,t0+i*900,SIDE_SELL);
      t.CheckInt(liq.Count(),8,"P3-008b","the map is filled to its hard capacity");
      int pruned=liq.PruneStale(t0+8*900,0);   // horizon 0 -> pressure rule only
      t.Check(pruned>0,"P3-008c","pressure pruning removes levels at capacity",IntegerToString(pruned));
      t.CheckTrue(liq.Count()<8,"P3-008d","capacity headroom now exists");
      int added=liq.AddLevel(LIQ_SWING_HIGH,1.20000,t0+9*900,SIDE_SELL);
      t.CheckTrue(added>=0,"P3-008e","a NEW level can be registered after pruning");

      //--- (b) age-based pruning removes terminal levels only
      CLiquidityEngine liq2;
      liq2.Init(16);
      datetime base=(datetime)1721000000;
      liq2.AddLevel(LIQ_SWING_HIGH,1.11000,base,SIDE_SELL);
      //--- a bar that wicks above the level and closes back below = bearish sweep
      MqlRates sb[];
      ArrayResize(sb,1);
      sb[0].time=base+900;
      sb[0].open=1.11050; sb[0].high=1.11200; sb[0].low=1.10900; sb[0].close=1.10950;
      sb[0].tick_volume=100; sb[0].real_volume=0; sb[0].spread=1;
      liq2.UpdateOnBar(sb,0);
      int removed=liq2.PruneStale(base+900+3600*24*10,3600*6);
      t.Check(removed>=1,"P3-008f","an old SWEPT level is pruned",IntegerToString(removed));

      //--- (c) order-block manager: old blocks prune, capacity is reusable
      COrderBlockManager obs;
      t.CheckTrue(obs.Init(4),"P3-008g","OB manager initialises with capacity 4");
      for(int i=0;i<4;i++)
        {
         SOrderBlock ob;
         ZeroMemory(ob);
         ob.id=SMC_ID_NONE; ob.side=SIDE_BUY;
         ob.time=base+i*900; ob.barIndex=i;
         ob.high=1.10000; ob.low=1.09900;
         ob.open=1.09950; ob.close=1.09980;
         ob.state=OB_FRESH;
         obs.Register(ob);
        }
      t.CheckInt(obs.Count(),4,"P3-008h","the OB store is filled to capacity");
      int obRemoved=obs.PruneOld(base+900*100,900*10);
      t.Check(obRemoved>=4,"P3-008i","old order blocks are pruned",IntegerToString(obRemoved));
      SOrderBlock fresh;
      ZeroMemory(fresh);
      fresh.side=SIDE_BUY; fresh.time=base+900*200; fresh.high=1.2; fresh.low=1.1;
      fresh.open=1.12; fresh.close=1.11; fresh.state=OB_FRESH;
      t.CheckTrue(obs.Register(fresh)!=SMC_ID_NONE,
                  "P3-008j","a NEW order block can be registered after pruning");

      //--- (d) POI store: aged POIs are compacted away
      CPOIManager pois;
      t.CheckTrue(pois.Init(4),"P3-008k","POI manager initialises with capacity 4");
      for(int i=0;i<4;i++)
        {
         SOrderBlock ob;
         ZeroMemory(ob);
         ob.side=SIDE_BUY; ob.time=base+i*900;
         ob.high=1.10000; ob.low=1.09900;
         ob.open=1.09950; ob.close=1.09980; ob.state=OB_FRESH;
         pois.Register(ob,PERIOD_M15,STRUCT_BULLISH);
        }
      t.CheckInt(pois.Count(),4,"P3-008l","the POI store is filled to capacity");
      int poiRemoved=pois.PruneOld(base+900*100,900*10);
      t.Check(poiRemoved>=4,"P3-008m","aged POIs are compacted away",IntegerToString(poiRemoved));
      t.CheckInt(pois.Count(),0,"P3-008n","the POI store is empty again");
     }

   //=== P3-009 - D9: the Type 2 retest path is legal ===============
   t.Suite("PHASE3 / P3-009 Type 2 legal transition path");
     {
      CStrategyStateMachine sm;
      sm.Init("SMC_P3_FAKE9",ENTRY_TYPE_2,NULL);
      t.CheckTrue(sm.Transition(STRAT_HTF_CONTEXT_READY,"campaign active","armed"),
                  "P3-009a","IDLE -> HTF_CONTEXT_READY is legal");
      t.CheckTrue(sm.Transition(STRAT_POI_IDENTIFIED,"engineered sweep","liq"),
                  "P3-009b","HTF_CONTEXT_READY -> POI_IDENTIFIED is legal");
      t.CheckTrue(sm.Transition(STRAT_WAITING_FOR_PRICE,"waiting","liq"),
                  "P3-009c","POI_IDENTIFIED -> WAITING_FOR_PRICE is legal");
      t.CheckTrue(sm.Transition(STRAT_LIQUIDITY_CONFIRMED,"sweep confirmed","scan"),
                  "P3-009d","WAITING_FOR_PRICE -> LIQUIDITY_CONFIRMED is legal");
      //--- the OLD (illegal) jump must still be refused by the machine
      t.CheckFalse(sm.Transition(STRAT_WAITING_FOR_RETEST,"old jump","ob"),
                   "P3-009e","LIQUIDITY_CONFIRMED -> WAITING_FOR_RETEST is ILLEGAL (why D9 existed)");
      //--- the FIXED two-step path is legal
      t.CheckTrue(sm.Transition(STRAT_ENTRY_CONFIRMATION,"M1 OB identified","ob"),
                  "P3-009f","LIQUIDITY_CONFIRMED -> ENTRY_CONFIRMATION is legal");
      t.CheckTrue(sm.Transition(STRAT_WAITING_FOR_RETEST,"awaiting retest","ob"),
                  "P3-009g","ENTRY_CONFIRMATION -> WAITING_FOR_RETEST is legal");
      t.CheckTrue(sm.State()==STRAT_WAITING_FOR_RETEST,
                  "P3-009h","the machine reaches the retest stage");
     }
  }

#endif // SMC_TESTS_PHASE3FIXES_MQH
//+------------------------------------------------------------------+
