//+------------------------------------------------------------------+
//|                                             Test_Strategies.mqh  |
//|  SMC Multi-Symbol EA — unit tests for the three entry-strategy    |
//|  engines (Type 1 conservative, Type 2 scaling-only, Type 3        |
//|  liquidity hunt).                                                 |
//|                                                                  |
//|  Testability boundary (deliberate, documented):                   |
//|    The strategy Evaluate() implementations read M15/M1 bars from   |
//|    CSymbolContext -> terminal CopyRates. That data path is NOT     |
//|    deterministic in a unit test, so this module tests the pieces   |
//|    that ARE deterministic and broker-free:                        |
//|      * the explicit strategy / campaign state machines,           |
//|      * the Type 2 campaign-scaling restriction in CCampaignRisk,  |
//|      * the Type 3 tick-volume configuration gate in CSMCConfig,   |
//|      * signal construction and sweep predicates,                  |
//|      * the fail-closed gates that run BEFORE any market data is    |
//|        touched in Evaluate() (Type 2 campaign gate, Type 3 volume  |
//|        gate).                                                      |
//|    A full end-to-end Type 1/2/3 evaluation against synthetic bars  |
//|    is intentionally NOT asserted here: CSymbolContext cannot be    |
//|    fed a synthetic bar series without replacing its data source,   |
//|    so faking such a pass would be dishonest. See the placeholder   |
//|    at the bottom of RunStrategyTests().                            |
//|                                                                  |
//|  IDs are the acceptance contract:                                 |
//|    T1-SEQ-001/002/003, T1-NOSWEEP-001/002,                        |
//|    CAMP-SEQ-001/002,                                              |
//|    BLOCK-001..005, VOL-001..004, SIG-001/002, DIR-001/002,        |
//|    plus T2-GATE-001 / T3-GATE-001 (fail-closed Evaluate gates).    |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_STRATEGIES_MQH
#define SMC_TEST_STRATEGIES_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Core/StateMachine.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Core/Ids.mqh>
#include <SMC/Risk/CampaignRisk.mqh>
#include <SMC/Strategies/IEntryStrategy.mqh>
#include <SMC/Strategies/Type2Scaling.mqh>
#include <SMC/Strategies/Type3LiquidityHunt.mqh>
#include <SMC/Liquidity/LiquiditySweepDetector.mqh>

//--- deterministic timestamps (2025-01-06 00:00 UTC, +15 min per bar)
#define SMC_STRAT_TEST_EPOCH 1736121600

datetime SMCStratTest_T(const int bar)
  {
   return (datetime)((long)SMC_STRAT_TEST_EPOCH+(long)bar*900);
  }

//+------------------------------------------------------------------+
//| State-machine helpers                                            |
//+------------------------------------------------------------------+
bool SMCStratTest_To(CSMCTestRunner &t, CStrategyStateMachine &sm,
                     const ENUM_STRATEGY_STATE target,
                     const string id, const string what)
  {
   const bool ok=sm.Transition(target,"unit-test precondition","unit-test output");
   t.Check(ok,id,what);
   return ok;
  }

bool SMCStratTest_CampTo(CSMCTestRunner &t, CCampaignStateMachine &cm,
                         const ENUM_CAMPAIGN_STATE target,
                         const string id, const string what)
  {
   const bool ok=cm.Transition(target,"unit-test precondition");
   t.Check(ok,id,what);
   return ok;
  }

//+------------------------------------------------------------------+
//| Synthetic sweep fixtures (chronological, index 0 = oldest)       |
//+------------------------------------------------------------------+
void SMCStratTest_BullishSweepBars(CSMCBars &bars)
  {
   bars.Clear();
   bars.Add(1.2000,1.2010,1.1990,1.2000,SMCStratTest_T(0));
   // test bar: low pierces the previous low, close recovers above it
   bars.Add(1.2000,1.2010,1.1950,1.1990,SMCStratTest_T(1));
   bars.Add(1.1990,1.2010,1.1980,1.2000,SMCStratTest_T(2));
  }

void SMCStratTest_BearishSweepBars(CSMCBars &bars)
  {
   bars.Clear();
   bars.Add(1.2000,1.2010,1.1990,1.2000,SMCStratTest_T(0));
   // test bar: high pierces the previous high, close recovers below it
   bars.Add(1.2000,1.2050,1.1980,1.2005,SMCStratTest_T(1));
   bars.Add(1.2005,1.2025,1.1990,1.2010,SMCStratTest_T(2));
  }

void SMCStratTest_NoSweepBars(CSMCBars &bars)
  {
   bars.Clear();
   bars.Add(1.2000,1.2010,1.1990,1.2000,SMCStratTest_T(0));
   // test bar: low stays ABOVE the reference low -> no sweep is possible
   bars.Add(1.2000,1.2010,1.1990,1.2005,SMCStratTest_T(1));
   bars.Add(1.2005,1.2015,1.1995,1.2010,SMCStratTest_T(2));
  }

//+------------------------------------------------------------------+
//| T1-SEQ-001 — the exact Type 1 sequence is legal from start to end|
//+------------------------------------------------------------------+
void SMCStratTest_RunT1Seq001(CSMCTestRunner &t)
  {
   t.Suite("Entry strategies / Type 1 sequence");

   CStrategyStateMachine sm;
   sm.Init("EURUSD",ENTRY_TYPE_1,NULL);

   t.Check(sm.State()==STRAT_IDLE,"T1-SEQ-001","fresh Type 1 machine starts in IDLE");

   const bool seqOk =
      SMCStratTest_To(t,sm,STRAT_HTF_CONTEXT_READY,"T1-SEQ-001","IDLE -> HTF_CONTEXT_READY") &&
      SMCStratTest_To(t,sm,STRAT_POI_IDENTIFIED,"T1-SEQ-001","HTF_CONTEXT_READY -> POI_IDENTIFIED") &&
      SMCStratTest_To(t,sm,STRAT_WAITING_FOR_PRICE,"T1-SEQ-001","POI_IDENTIFIED -> WAITING_FOR_PRICE") &&
      SMCStratTest_To(t,sm,STRAT_LIQUIDITY_CONFIRMED,"T1-SEQ-001","WAITING_FOR_PRICE -> LIQUIDITY_CONFIRMED") &&
      SMCStratTest_To(t,sm,STRAT_ENTRY_CONFIRMATION,"T1-SEQ-001","LIQUIDITY_CONFIRMED -> ENTRY_CONFIRMATION") &&
      SMCStratTest_To(t,sm,STRAT_WAITING_FOR_RETEST,"T1-SEQ-001","ENTRY_CONFIRMATION -> WAITING_FOR_RETEST") &&
      SMCStratTest_To(t,sm,STRAT_RISK_VALIDATION,"T1-SEQ-001","WAITING_FOR_RETEST -> RISK_VALIDATION") &&
      SMCStratTest_To(t,sm,STRAT_READY_TO_EXECUTE,"T1-SEQ-001","RISK_VALIDATION -> READY_TO_EXECUTE") &&
      SMCStratTest_To(t,sm,STRAT_EXECUTING,"T1-SEQ-001","READY_TO_EXECUTE -> EXECUTING") &&
      SMCStratTest_To(t,sm,STRAT_ACTIVE_CAMPAIGN,"T1-SEQ-001","EXECUTING -> ACTIVE_CAMPAIGN") &&
      SMCStratTest_To(t,sm,STRAT_COMPLETED,"T1-SEQ-001","ACTIVE_CAMPAIGN -> COMPLETED");

   t.Check(seqOk,"T1-SEQ-001","the mandated Type 1 sequence completes without a refused step");
   t.Check(sm.State()==STRAT_COMPLETED,"T1-SEQ-001","the sequence terminates in COMPLETED");
   t.CheckInt(sm.TransitionCount(),11,"T1-SEQ-001","exactly 11 transitions were counted");
  }

//+------------------------------------------------------------------+
//| T1-SEQ-002 — skipping the sweep stage is refused                 |
//+------------------------------------------------------------------+
void SMCStratTest_RunT1Seq002(CSMCTestRunner &t)
  {
   CStrategyStateMachine sm;
   sm.Init("EURUSD",ENTRY_TYPE_1,NULL);

   SMCStratTest_To(t,sm,STRAT_HTF_CONTEXT_READY,"T1-SEQ-002","setup: IDLE -> HTF_CONTEXT_READY");
   SMCStratTest_To(t,sm,STRAT_POI_IDENTIFIED,"T1-SEQ-002","setup: HTF_CONTEXT_READY -> POI_IDENTIFIED");
   SMCStratTest_To(t,sm,STRAT_WAITING_FOR_PRICE,"T1-SEQ-002","setup: POI_IDENTIFIED -> WAITING_FOR_PRICE");

   const bool jumped=sm.Transition(STRAT_ENTRY_CONFIRMATION,"skip sweep","illegal jump");
   t.CheckFalse(jumped,"T1-SEQ-002","WAITING_FOR_PRICE -> ENTRY_CONFIRMATION is refused");
   t.Check(sm.State()==STRAT_WAITING_FOR_PRICE,"T1-SEQ-002","a refused jump leaves the state unchanged");
  }

//+------------------------------------------------------------------+
//| T1-SEQ-003 — execution without risk validation is refused        |
//+------------------------------------------------------------------+
void SMCStratTest_RunT1Seq003(CSMCTestRunner &t)
  {
   CStrategyStateMachine sm;
   sm.Init("EURUSD",ENTRY_TYPE_1,NULL);

   SMCStratTest_To(t,sm,STRAT_HTF_CONTEXT_READY,"T1-SEQ-003","setup: IDLE -> HTF_CONTEXT_READY");
   SMCStratTest_To(t,sm,STRAT_POI_IDENTIFIED,"T1-SEQ-003","setup: HTF_CONTEXT_READY -> POI_IDENTIFIED");
   SMCStratTest_To(t,sm,STRAT_WAITING_FOR_PRICE,"T1-SEQ-003","setup: POI_IDENTIFIED -> WAITING_FOR_PRICE");
   SMCStratTest_To(t,sm,STRAT_LIQUIDITY_CONFIRMED,"T1-SEQ-003","setup: WAITING_FOR_PRICE -> LIQUIDITY_CONFIRMED");
   SMCStratTest_To(t,sm,STRAT_ENTRY_CONFIRMATION,"T1-SEQ-003","setup: LIQUIDITY_CONFIRMED -> ENTRY_CONFIRMATION");

   const bool jumped=sm.Transition(STRAT_EXECUTING,"skip risk validation","illegal execution");
   t.CheckFalse(jumped,"T1-SEQ-003","ENTRY_CONFIRMATION -> EXECUTING is refused");
   t.Check(sm.State()==STRAT_ENTRY_CONFIRMATION,"T1-SEQ-003","a refused skip leaves the state at ENTRY_CONFIRMATION");
  }

//+------------------------------------------------------------------+
//| CAMP-SEQ-001 — legitimate campaign scaling transitions           |
//+------------------------------------------------------------------+
void SMCStratTest_RunCampSeq001(CSMCTestRunner &t)
  {
   t.Suite("Entry strategies / campaign state");

   CCampaignStateMachine cm;
   cm.Init(1,NULL);

   t.Check(cm.State()==CAMP_NONE,"CAMP-SEQ-001","fresh campaign machine starts in CAMP_NONE");

   const bool seqOk =
      SMCStratTest_CampTo(t,cm,CAMP_INITIAL_ENTRY,"CAMP-SEQ-001","CAMP_NONE -> CAMP_INITIAL_ENTRY") &&
      SMCStratTest_CampTo(t,cm,CAMP_SCALING_ALLOWED,"CAMP-SEQ-001","CAMP_INITIAL_ENTRY -> CAMP_SCALING_ALLOWED") &&
      SMCStratTest_CampTo(t,cm,CAMP_SCALING_BLOCKED,"CAMP-SEQ-001","CAMP_SCALING_ALLOWED -> CAMP_SCALING_BLOCKED") &&
      SMCStratTest_CampTo(t,cm,CAMP_SCALING_ALLOWED,"CAMP-SEQ-001","CAMP_SCALING_BLOCKED -> CAMP_SCALING_ALLOWED");

   t.Check(seqOk,"CAMP-SEQ-001","INITIAL_ENTRY -> ALLOWED -> BLOCKED -> ALLOWED is legal");
   t.Check(cm.State()==CAMP_SCALING_ALLOWED,"CAMP-SEQ-001","campaign ends in CAMP_SCALING_ALLOWED");
  }

//+------------------------------------------------------------------+
//| CAMP-SEQ-002 — a closed campaign cannot be re-opened             |
//+------------------------------------------------------------------+
void SMCStratTest_RunCampSeq002(CSMCTestRunner &t)
  {
   CCampaignStateMachine cm;
   cm.Init(2,NULL);
   cm.ForceState(CAMP_CLOSED);

   const bool reopened=cm.Transition(CAMP_INITIAL_ENTRY,"re-open closed campaign");
   t.CheckFalse(reopened,"CAMP-SEQ-002","CAMP_CLOSED -> CAMP_INITIAL_ENTRY is refused");
   t.Check(cm.State()==CAMP_CLOSED,"CAMP-SEQ-002","the refused re-open leaves CAMP_CLOSED unchanged");
  }

//+------------------------------------------------------------------+
//| BLOCK-001 — BlockScaling persists in the campaign record         |
//+------------------------------------------------------------------+
void SMCStratTest_RunBlock001(CSMCTestRunner &t)
  {
   t.Suite("Entry strategies / Type 2 campaign scaling restriction");

   CSMCIdGenerator ids;
   CCampaignRisk risk;
   risk.Init(1.0,8,NULL,&ids);

   ENUM_REJECT_REASON reason=REJ_NONE;
   string detail="";
   const SMCId id=risk.CreateCampaign("EURUSD",ENTRY_TYPE_2,SIDE_BUY,
                                      1.1950,1.1900,10000.0,reason,detail);

   t.CheckInt(id,1,"BLOCK-001","CreateCampaign allocates campaign id 1");
   t.Check(reason==REJ_NONE,"BLOCK-001","campaign creation reports no rejection");
   t.CheckNear(risk.BudgetFromEquity(10000.0),100.0,1e-10,"BLOCK-001",
               "1% of 10000 equity is a 100.00 campaign budget");

   const bool blocked=risk.BlockScaling(id,1.2000,"M1 swing target not reached");
   t.CheckTrue(blocked,"BLOCK-001","BlockScaling accepts the known campaign");
   t.CheckTrue(risk.IsScalingBlocked(id),"BLOCK-001","IsScalingBlocked reports the campaign blocked");

   CCampaign c;
   t.CheckTrue(risk.GetById(id,c),"BLOCK-001","the blocked campaign can be read back");
   t.CheckTrue(c.scalingBlocked,"BLOCK-001","scalingBlocked is persisted in the campaign record");
   t.CheckNear(c.scalingReleasePrice,1.2000,1e-10,"BLOCK-001",
               "the release target is persisted in the campaign record");
   t.Check(c.scalingBlockReason=="M1 swing target not reached","BLOCK-001",
           "the block reason is persisted verbatim");
  }

//+------------------------------------------------------------------+
//| BLOCK-002 — target NOT reached keeps scaling blocked             |
//+------------------------------------------------------------------+
void SMCStratTest_RunBlock002(CSMCTestRunner &t)
  {
   CSMCIdGenerator ids;
   CCampaignRisk risk;
   risk.Init(1.0,8,NULL,&ids);

   ENUM_REJECT_REASON reason=REJ_NONE;
   string detail="";
   const SMCId id=risk.CreateCampaign("EURUSD",ENTRY_TYPE_2,SIDE_BUY,
                                      1.1950,1.1900,10000.0,reason,detail);

   t.CheckTrue(risk.BlockScaling(id,1.2000,"target not reached"),"BLOCK-002",
               "scaling is blocked at the M1 swing target 1.2000");

   detail="";
   const bool released=risk.TryReleaseScaling(id,1.1970,1.1990,1.1950,detail);
   t.CheckFalse(released,"BLOCK-002","a high of 1.1990 has NOT reached the 1.2000 target");
   t.Check(detail=="target not reached","BLOCK-002",
           "the release attempt explains that the target was not reached");
   t.CheckTrue(risk.IsScalingBlocked(id),"BLOCK-002",
               "the block STAYS true while the target is unreached");

   CCampaign c;
   t.CheckTrue(risk.GetById(id,c),"BLOCK-002","the still-blocked campaign can be read back");
   t.CheckTrue(c.scalingBlocked,"BLOCK-002",
               "the persisted campaign record still says scalingBlocked");
  }

//+------------------------------------------------------------------+
//| BLOCK-003 — target reached releases the scaling restriction      |
//+------------------------------------------------------------------+
void SMCStratTest_RunBlock003(CSMCTestRunner &t)
  {
   CSMCIdGenerator ids;
   CCampaignRisk risk;
   risk.Init(1.0,8,NULL,&ids);

   ENUM_REJECT_REASON reason=REJ_NONE;
   string detail="";
   const SMCId id=risk.CreateCampaign("EURUSD",ENTRY_TYPE_2,SIDE_BUY,
                                      1.1950,1.1900,10000.0,reason,detail);

   t.CheckTrue(risk.BlockScaling(id,1.2000,"target not reached"),"BLOCK-003",
               "scaling is blocked until the 1.2000 target");

   detail="";
   const bool released=risk.TryReleaseScaling(id,1.2000,1.2000,1.1950,detail);
   t.CheckTrue(released,"BLOCK-003","a BUY high of 1.2000 reaches the 1.2000 target");
   t.Check(StringFind(detail,"scaling released")>=0,"BLOCK-003",
           "the release detail records that scaling was released");
   t.CheckFalse(risk.IsScalingBlocked(id),"BLOCK-003",
                "the block is released once the target is reached");

   CCampaign c;
   t.CheckTrue(risk.GetById(id,c),"BLOCK-003","the released campaign can be read back");
   t.CheckFalse(c.scalingBlocked,"BLOCK-003",
                "the persisted campaign record now says scalingBlocked=false");
  }

//+------------------------------------------------------------------+
//| BLOCK-004 — the block survives state persistence / restore       |
//+------------------------------------------------------------------+
void SMCStratTest_RunBlock004(CSMCTestRunner &t)
  {
   CSMCIdGenerator ids;
   CCampaignRisk risk;
   risk.Init(1.0,8,NULL,&ids);

   ENUM_REJECT_REASON reason=REJ_NONE;
   string detail="";
   const SMCId id=risk.CreateCampaign("EURUSD",ENTRY_TYPE_2,SIDE_BUY,
                                      1.1950,1.1900,10000.0,reason,detail);

   t.CheckTrue(risk.BlockScaling(id,1.2000,"target not reached"),"BLOCK-004",
               "BlockScaling records the restriction");
   t.CheckTrue(risk.SetState(id,CAMP_SCALING_BLOCKED),"BLOCK-004",
               "the campaign state is set to CAMP_SCALING_BLOCKED");

   CCampaign c;
   t.CheckTrue(risk.GetById(id,c),"BLOCK-004","the campaign can be read back");
   t.Check(c.state==CAMP_SCALING_BLOCKED,"BLOCK-004",
           "the campaign state is expressed as CAMP_SCALING_BLOCKED");
   t.CheckTrue(c.scalingBlocked,"BLOCK-004",
               "the campaign record carries the block, not a local variable");

   //--- restart / recovery: rebuild the campaign in a fresh risk manager
   CSMCIdGenerator restoredIds;
   CCampaignRisk restored;
   restored.Init(1.0,8,NULL,&restoredIds);
   t.CheckTrue(restored.RestoreCampaign(id,"EURUSD",ENTRY_TYPE_2,SIDE_BUY,
                                        CAMP_SCALING_BLOCKED,100.0,1.1900,1.1950,
                                        0,true,1.2000),
               "BLOCK-004","RestoreCampaign accepts the persisted campaign");

   CCampaign rc;
   t.CheckTrue(restored.GetById(id,rc),"BLOCK-004","the restored campaign can be read back");
   t.Check(rc.state==CAMP_SCALING_BLOCKED,"BLOCK-004",
           "the restored campaign state is CAMP_SCALING_BLOCKED");
   t.CheckTrue(rc.scalingBlocked,"BLOCK-004",
               "the restored campaign still reports scalingBlocked=true");
   t.CheckNear(rc.scalingReleasePrice,1.2000,1e-10,"BLOCK-004",
               "the restored campaign keeps the release target");
   t.CheckTrue(restored.IsScalingBlocked(id),"BLOCK-004",
               "the restarted risk manager blocks scaling for the restored campaign");
  }

//+------------------------------------------------------------------+
//| BLOCK-005 — unknown campaign id fails closed                     |
//+------------------------------------------------------------------+
void SMCStratTest_RunBlock005(CSMCTestRunner &t)
  {
   CSMCIdGenerator ids;
   CCampaignRisk risk;
   risk.Init(1.0,8,NULL,&ids);

   t.CheckTrue(risk.IsScalingBlocked(999999),"BLOCK-005",
               "an unknown campaign id is treated as scaling-blocked");

   CCampaign c;
   t.CheckFalse(risk.GetById(999999,c),"BLOCK-005",
                "the unknown campaign id has no campaign record");
  }

//+------------------------------------------------------------------+
//| VOL-001 — missing Type 3 volume configuration disables Type 3    |
//+------------------------------------------------------------------+
void SMCStratTest_RunVol001(CSMCTestRunner &t)
  {
   t.Suite("Entry strategies / Type 3 volume configuration gate");

   CSMCConfig cfg;
   t.CheckInt(cfg.TickVolumeLookback,0,"VOL-001","default TickVolumeLookback is unset (0)");
   t.CheckNear(cfg.RelativeVolumeThreshold,0.0,1e-10,"VOL-001",
               "default RelativeVolumeThreshold is unset (0.0)");
   t.CheckInt(cfg.MinimumVolumeSamples,0,"VOL-001","default MinimumVolumeSamples is unset (0)");
   t.CheckFalse(cfg.ValidateVolumeConfig(),"VOL-001",
                "the default volume configuration is invalid");

   t.CheckTrue(cfg.EnableType3,"VOL-001","EnableType3 is requested by the user");
   cfg.EnableTrading=true;
   t.CheckTrue(cfg.Validate(),"VOL-001","all non-volume configuration is valid");
   t.CheckTrue(cfg.Type1Enabled,"VOL-001","the otherwise-valid config enables Type 1");
   t.CheckFalse(cfg.Type3Enabled,"VOL-001",
                "Validate() disables Type 3 because its volume config is invalid");
   t.Check(StringFind(cfg.VolumeInvalidReason(),"VOLUME_CONFIGURATION_INVALID")>=0,
           "VOL-001","VolumeInvalidReason names VOLUME_CONFIGURATION_INVALID");
   t.Check(SMCRejectText(REJ_VOLUME_CONFIGURATION_INVALID)=="VOLUME_CONFIGURATION_INVALID",
           "VOL-001","the rejection reason text is VOLUME_CONFIGURATION_INVALID");

   //--- the actual Type 3 engine must reject before touching market data
   CType3LiquidityHunt hunt;
   hunt.Init(&cfg,NULL,ENTRY_TYPE_3);
   hunt.SetEnabled(true);

   CSymbolContext ctx;
   SStrategySignal sig;
   t.CheckFalse(hunt.Evaluate(&ctx,0,sig),"T3-GATE-001",
                "Type 3 with invalid volume config does not execute");
   t.Check(sig.reject==REJ_VOLUME_CONFIGURATION_INVALID,"T3-GATE-001",
           "Type 3 surfaces REJ_VOLUME_CONFIGURATION_INVALID");
   t.Check(StringFind(sig.note,"VOLUME_CONFIGURATION_INVALID")>=0,"T3-GATE-001",
           "Type 3's rejection note explains the invalid volume configuration");
  }

//+------------------------------------------------------------------+
//| VOL-002 — a fully specified volume configuration is valid        |
//+------------------------------------------------------------------+
void SMCStratTest_RunVol002(CSMCTestRunner &t)
  {
   CSMCConfig cfg;
   cfg.TickVolumeLookback=50;
   cfg.RelativeVolumeThreshold=1.5;
   cfg.MinimumVolumeSamples=40;
   cfg.EnableTrading=true;

   t.CheckTrue(cfg.ValidateVolumeConfig(),"VOL-002",
               "lookback=50, threshold=1.5, minSamples=40 is a valid volume config");
   t.CheckTrue(cfg.Validate(),"VOL-002","Validate() accepts the fully specified config");
   t.CheckTrue(cfg.Type3Enabled,"VOL-002",
               "Validate() enables Type 3 when its volume config is valid");
  }

//+------------------------------------------------------------------+
//| VOL-003 — lookback shorter than the minimum sample count is bad  |
//+------------------------------------------------------------------+
void SMCStratTest_RunVol003(CSMCTestRunner &t)
  {
   CSMCConfig cfg;
   cfg.TickVolumeLookback=30;
   cfg.RelativeVolumeThreshold=1.5;
   cfg.MinimumVolumeSamples=40;

   t.CheckFalse(cfg.ValidateVolumeConfig(),"VOL-003",
                "lookback 30 < minSamples 40 is an invalid volume config");
   t.Check(StringFind(cfg.VolumeInvalidReason(),"TickVolumeLookback<MinimumVolumeSamples")>=0,
           "VOL-003","VolumeInvalidReason names lookback<MinimumVolumeSamples");
  }

//+------------------------------------------------------------------+
//| VOL-004 — a non-positive relative volume threshold is bad        |
//+------------------------------------------------------------------+
void SMCStratTest_RunVol004(CSMCTestRunner &t)
  {
   CSMCConfig zeroThreshold;
   zeroThreshold.TickVolumeLookback=50;
   zeroThreshold.RelativeVolumeThreshold=0.0;
   zeroThreshold.MinimumVolumeSamples=40;

   t.CheckFalse(zeroThreshold.ValidateVolumeConfig(),"VOL-004",
                "RelativeVolumeThreshold=0.0 is invalid");

   CSMCConfig negativeThreshold;
   negativeThreshold.TickVolumeLookback=50;
   negativeThreshold.RelativeVolumeThreshold=-1.5;
   negativeThreshold.MinimumVolumeSamples=40;

   t.CheckFalse(negativeThreshold.ValidateVolumeConfig(),"VOL-004",
                "RelativeVolumeThreshold<0 is invalid");
   t.Check(StringFind(negativeThreshold.VolumeInvalidReason(),"RelativeVolumeThreshold unset")>=0,
           "VOL-004","VolumeInvalidReason names the unset RelativeVolumeThreshold");
  }

//+------------------------------------------------------------------+
//| SIG-001 — SMCInitSignal is fail-closed                           |
//+------------------------------------------------------------------+
void SMCStratTest_RunSig001(CSMCTestRunner &t)
  {
   t.Suite("Entry strategies / signal construction");

   SStrategySignal sig;
   ZeroMemory(sig);
   SMCInitSignal(sig,ENTRY_TYPE_1);

   t.CheckFalse(sig.ready,"SIG-001","a newly constructed signal is not ready");
   t.CheckFalse(sig.waiting,"SIG-001","a newly constructed signal is not waiting");
   t.Check(sig.type==ENTRY_TYPE_1,"SIG-001","the requested entry type is preserved");
   t.Check(sig.side==SIDE_NONE,"SIG-001","side is SIDE_NONE");
   t.Check(sig.htfBias==STRUCT_UNKNOWN,"SIG-001","HTF bias is STRUCT_UNKNOWN");
   t.Check(sig.reject==REJ_NONE,"SIG-001","reject is REJ_NONE");
   t.Check(sig.note=="","SIG-001","note is empty");
   t.Check(sig.state==STRAT_IDLE,"SIG-001","state is STRAT_IDLE");

   t.CheckNear(sig.entryPrice,0.0,1e-10,"SIG-001","entryPrice is zero");
   t.CheckNear(sig.stopPrice,0.0,1e-10,"SIG-001","stopPrice is zero");
   t.CheckNear(sig.targetPrice,0.0,1e-10,"SIG-001","targetPrice is zero");

   t.CheckInt(sig.structureId,0,"SIG-001","structureId is zero");
   t.CheckInt(sig.poiId,0,"SIG-001","poiId is zero");
   t.CheckInt(sig.liquidityId,0,"SIG-001","liquidityId is zero");
   t.CheckInt(sig.obId,0,"SIG-001","obId is zero");

   t.CheckFalse(sig.sweepConfirmed,"SIG-001","sweepConfirmed is false");
   t.CheckFalse(sig.bosConfirmed,"SIG-001","bosConfirmed is false");
   t.CheckFalse(sig.chochConfirmed,"SIG-001","chochConfirmed is false");
   t.CheckFalse(sig.fvgValid,"SIG-001","fvgValid is false");
   t.CheckFalse(sig.obFresh,"SIG-001","obFresh is false");
  }

//+------------------------------------------------------------------+
//| SIG-002 — risk validation is required before execution           |
//+------------------------------------------------------------------+
void SMCStratTest_RunSig002(CSMCTestRunner &t)
  {
   CStrategyStateMachine ready;
   ready.Init("EURUSD",ENTRY_TYPE_1,NULL);
   ready.ForceState(STRAT_READY_TO_EXECUTE);

   const bool executed=ready.Transition(STRAT_EXECUTING,"risk validated","execute");
   t.CheckTrue(executed,"SIG-002","READY_TO_EXECUTE -> EXECUTING is allowed");
   t.Check(ready.State()==STRAT_EXECUTING,"SIG-002","the ready strategy reaches EXECUTING");

   CStrategyStateMachine retest;
   retest.Init("EURUSD",ENTRY_TYPE_1,NULL);
   retest.ForceState(STRAT_WAITING_FOR_RETEST);

   const bool early=retest.Transition(STRAT_EXECUTING,"no risk validation","illegal execution");
   t.CheckFalse(early,"SIG-002","WAITING_FOR_RETEST -> EXECUTING is refused");
   t.Check(retest.State()==STRAT_WAITING_FOR_RETEST,"SIG-002",
           "the refused early execution leaves the state unchanged");
  }

//+------------------------------------------------------------------+
//| DIR-001 — BUY requires a previous-LOW (bullish) sweep            |
//+------------------------------------------------------------------+
void SMCStratTest_RunDir001(CSMCTestRunner &t)
  {
   t.Suite("Entry strategies / sweep direction predicates");

   CSMCBars bars;
   SMCStratTest_BullishSweepBars(bars);
   MqlRates r[];
   bars.Get(r);

   SSweepResult bull;
   t.CheckTrue(CLiquiditySweepDetector::IsBullishSweep(r,1,1.1980,bull),
               "DIR-001","BUY evidence: low pierces the previous low and close recovers above it");
   t.CheckTrue(bull.confirmed,"DIR-001","the bullish sweep result is confirmed");
   t.CheckTrue(bull.isBullishSweep,"DIR-001","the bullish sweep result is flagged bullish");
   t.CheckFalse(bull.isBearishSweep,"DIR-001","the bullish sweep is not flagged bearish");
   t.CheckNear(bull.levelPrice,1.1980,1e-10,"DIR-001","the swept previous-low level is recorded");
   t.CheckNear(bull.extremePrice,1.1950,1e-10,"DIR-001","the Low wick extreme is recorded");
   t.CheckNear(bull.closePrice,1.1990,1e-10,"DIR-001","the close above the level is recorded");
   t.CheckInt(bull.barIndex,1,"DIR-001","the sweeping bar index is recorded");
   t.Check(bull.time==SMCStratTest_T(1),"DIR-001","the sweeping bar time is recorded");

   t.CheckFalse(CLiquiditySweepDetector::IsBearishSweep(r,1,1.1980,bull),
                "DIR-001","the bullish bar is not a bearish sweep of that level");
   t.Check(SMCRejectText(REJ_NO_LIQUIDITY_SWEEP)=="NO_LIQUIDITY_SWEEP","DIR-001",
           "a missing previous-low sweep maps to NO_LIQUIDITY_SWEEP");
   t.Check(SMCSideText(SIDE_BUY)=="BUY","DIR-001","SIDE_BUY maps to the BUY side");

   //--- direction-scoped scanner: BUY accepts this fixture, SELL rejects it
   SSweepResult scan;
   t.CheckTrue(CLiquiditySweepDetector::ScanForSweep(r,bars.Count(),0,bars.Count()-1,
                                                     1.1980,SIDE_BUY,scan),
               "DIR-001","ScanForSweep(SIDE_BUY) accepts the previous-low sweep");
   t.CheckFalse(CLiquiditySweepDetector::ScanForSweep(r,bars.Count(),0,bars.Count()-1,
                                                     1.1980,SIDE_SELL,scan),
                "DIR-001","ScanForSweep(SIDE_SELL) refuses the previous-low sweep");
  }

//+------------------------------------------------------------------+
//| DIR-002 — SELL requires a previous-HIGH (bearish) sweep          |
//+------------------------------------------------------------------+
void SMCStratTest_RunDir002(CSMCTestRunner &t)
  {
   CSMCBars bars;
   SMCStratTest_BearishSweepBars(bars);
   MqlRates r[];
   bars.Get(r);

   SSweepResult bear;
   t.CheckTrue(CLiquiditySweepDetector::IsBearishSweep(r,1,1.2020,bear),
               "DIR-002","SELL evidence: high pierces the previous high and close recovers below it");
   t.CheckTrue(bear.confirmed,"DIR-002","the bearish sweep result is confirmed");
   t.CheckTrue(bear.isBearishSweep,"DIR-002","the bearish sweep result is flagged bearish");
   t.CheckFalse(bear.isBullishSweep,"DIR-002","the bearish sweep is not flagged bullish");
   t.CheckNear(bear.levelPrice,1.2020,1e-10,"DIR-002","the swept previous-high level is recorded");
   t.CheckNear(bear.extremePrice,1.2050,1e-10,"DIR-002","the High wick extreme is recorded");
   t.CheckNear(bear.closePrice,1.2005,1e-10,"DIR-002","the close below the level is recorded");

   t.CheckFalse(CLiquiditySweepDetector::IsBullishSweep(r,1,1.2020,bear),
                "DIR-002","the bearish bar is not a bullish sweep of that level");
   t.Check(SMCRejectText(REJ_NO_LIQUIDITY_SWEEP)=="NO_LIQUIDITY_SWEEP","DIR-002",
           "a missing previous-high sweep maps to NO_LIQUIDITY_SWEEP");
   t.Check(SMCSideText(SIDE_SELL)=="SELL","DIR-002","SIDE_SELL maps to the SELL side");

   //--- direction-scoped scanner: SELL accepts this fixture, BUY rejects it
   SSweepResult scan;
   t.CheckTrue(CLiquiditySweepDetector::ScanForSweep(r,bars.Count(),0,bars.Count()-1,
                                                     1.2020,SIDE_SELL,scan),
               "DIR-002","ScanForSweep(SIDE_SELL) accepts the previous-high sweep");
   t.CheckFalse(CLiquiditySweepDetector::ScanForSweep(r,bars.Count(),0,bars.Count()-1,
                                                     1.2020,SIDE_BUY,scan),
                "DIR-002","ScanForSweep(SIDE_BUY) refuses the previous-high sweep");
  }

//+------------------------------------------------------------------+
//| T1-NOSWEEP-001 — a non-sweeping bar cannot be a bullish sweep    |
//+------------------------------------------------------------------+
void SMCStratTest_RunT1NoSweep001(CSMCTestRunner &t)
  {
   CSMCBars bars;
   SMCStratTest_NoSweepBars(bars);
   MqlRates r[];
   bars.Get(r);

   SSweepResult sr;
   t.CheckFalse(CLiquiditySweepDetector::IsBullishSweep(r,1,1.1980,sr),
                "T1-NOSWEEP-001","a bar whose Low stays above the previous low is not a bullish sweep");
   t.CheckFalse(sr.confirmed,"T1-NOSWEEP-001","the non-sweeping result stays unconfirmed");
   t.CheckFalse(sr.isBullishSweep,"T1-NOSWEEP-001","the non-sweeping result is not flagged bullish");
   t.Check(sr.rejectReason==SMC_SWEEP_REASON_NO_PENETRATION,"T1-NOSWEEP-001",
           "the non-sweeping bar is rejected with NO_PENETRATION");

   SSweepResult scan;
   t.CheckFalse(CLiquiditySweepDetector::ScanForSweep(r,bars.Count(),0,bars.Count()-1,
                                                     1.1980,SIDE_BUY,scan),
                "T1-NOSWEEP-001","a BUY scan of the fixture finds no previous-low sweep");
   t.Check(scan.rejectReason==SMC_SWEEP_REASON_NO_SWEEP_IN_RANGE,"T1-NOSWEEP-001",
           "the BUY scan reports NO_SWEEP_IN_RANGE");
  }

//+------------------------------------------------------------------+
//| T1-NOSWEEP-002 — ENTRY_CONFIRMATION is unreachable without the   |
//|                 mandatory LIQUIDITY_CONFIRMED stage              |
//+------------------------------------------------------------------+
void SMCStratTest_RunT1NoSweep002(CSMCTestRunner &t)
  {
   CStrategyStateMachine sm;
   sm.Init("EURUSD",ENTRY_TYPE_1,NULL);

   SMCStratTest_To(t,sm,STRAT_HTF_CONTEXT_READY,"T1-NOSWEEP-002","setup: IDLE -> HTF_CONTEXT_READY");
   SMCStratTest_To(t,sm,STRAT_POI_IDENTIFIED,"T1-NOSWEEP-002","setup: HTF_CONTEXT_READY -> POI_IDENTIFIED");
   SMCStratTest_To(t,sm,STRAT_WAITING_FOR_PRICE,"T1-NOSWEEP-002","setup: POI_IDENTIFIED -> WAITING_FOR_PRICE");

   const bool reached=sm.Transition(STRAT_ENTRY_CONFIRMATION,"no liquidity confirmation","illegal");
   t.CheckFalse(reached,"T1-NOSWEEP-002",
                "WAITING_FOR_PRICE -> ENTRY_CONFIRMATION is refused without LIQUIDITY_CONFIRMED");
   t.Check(sm.State()==STRAT_WAITING_FOR_PRICE,"T1-NOSWEEP-002",
           "the state machine cannot enter ENTRY_CONFIRMATION without the sweep stage");
  }

//+------------------------------------------------------------------+
//| T2-GATE-001 — Type 2 is scaling-only and honours campaign block  |
//+------------------------------------------------------------------+
void SMCStratTest_RunT2Gate001(CSMCTestRunner &t)
  {
   t.Suite("Entry strategies / fail-closed Evaluate gates");

   CSMCConfig cfg;
   CType2Scaling scaling;
   scaling.Init(&cfg,NULL,ENTRY_TYPE_2);
   scaling.SetEnabled(true);

   CSymbolContext ctx;
   SStrategySignal sig;
   t.CheckFalse(scaling.Evaluate(&ctx,0,sig),"T2-GATE-001",
                "Type 2 refuses to open the first position without a campaign");
   t.Check(sig.reject==REJ_SCALING_BLOCKED,"T2-GATE-001",
           "the no-campaign rejection is REJ_SCALING_BLOCKED");

   ctx.campaignId=1;
   ctx.campaignState=CAMP_SCALING_BLOCKED;
   SStrategySignal blockedSig;
   t.CheckFalse(scaling.Evaluate(&ctx,0,blockedSig),"T2-GATE-001",
                "Type 2 refuses to scale while the campaign state is CAMP_SCALING_BLOCKED");
   t.Check(blockedSig.reject==REJ_SCALING_BLOCKED,"T2-GATE-001",
           "the blocked-campaign rejection is REJ_SCALING_BLOCKED");
  }

//+------------------------------------------------------------------+
//| Public entry point                                               |
//+------------------------------------------------------------------+
void RunStrategyTests(CSMCTestRunner &t)
  {
   SMCStratTest_RunT1Seq001(t);
   SMCStratTest_RunT1Seq002(t);
   SMCStratTest_RunT1Seq003(t);
   SMCStratTest_RunT1NoSweep001(t);
   SMCStratTest_RunT1NoSweep002(t);

   SMCStratTest_RunCampSeq001(t);
   SMCStratTest_RunCampSeq002(t);

   SMCStratTest_RunBlock001(t);
   SMCStratTest_RunBlock002(t);
   SMCStratTest_RunBlock003(t);
   SMCStratTest_RunBlock004(t);
   SMCStratTest_RunBlock005(t);

   SMCStratTest_RunVol001(t);
   SMCStratTest_RunVol002(t);
   SMCStratTest_RunVol003(t);
   SMCStratTest_RunVol004(t);

   SMCStratTest_RunSig001(t);
   SMCStratTest_RunSig002(t);

   SMCStratTest_RunDir001(t);
   SMCStratTest_RunDir002(t);

   SMCStratTest_RunT2Gate001(t);

   //--- HONEST PLACEHOLDER — no fake pass.
   //  Full end-to-end Type 1/2/3 Evaluate() runs (real sequence driven by
   //  M15/M1 bars) are NOT covered here. CSymbolContext obtains its series
   //  from the terminal via MarketData/CopyRates, so a unit test cannot feed
   //  it a synthetic fixture without altering production code. Those paths
   //  are left to integration/Strategy-Tester coverage; this unit suite
   //  proves the state-machine, restriction and configuration contracts.
   t.Info("END-TO-END: Type1/2/3 Evaluate() bar-driven paths require CSymbolContext market data; not asserted in this unit module.");
  }

#endif // SMC_TEST_STRATEGIES_MQH
//+------------------------------------------------------------------+
