//+------------------------------------------------------------------+
//|                                              Test_Execution.mqh  |
//|  SMC Multi-Symbol EA — unit tests for the ORDER EXECUTION +       |
//|  RECOVERY layer:                                                  |
//|      COrderValidator, CTradeExecutor, CPositionManager,           |
//|      CTradeTransactionHandler, CRecoveryManager                   |
//|                                                                  |
//|  Entry point:  void RunExecutionTests(CSMCTestRunner &t)          |
//|                                                                  |
//|  WHAT IS TESTED HERE                                              |
//|   Only LOGIC that is deterministic without a broker connection:    |
//|     EXE-009  spread limit logic                                   |
//|     EXE-012  magic-number filtering (pure predicate)              |
//|     EXE-STOP stop side + broker stop-distance / freeze validation  |
//|     EXE-VOL  volume shape + minimum-lot-exceeds-risk-budget        |
//|     EXE-004  duplicate signal key rejection                       |
//|     EXE-REC  recovery journal round-trip + crash tolerance         |
//|     EXE-FILL filling-mode negotiation fallback                    |
//|     EXE-PATH fail-closed guard paths of the broker-facing code     |
//|                                                                  |
//|  WHAT IS NOT TESTED (needs a LIVE tester / broker)                |
//|   Partial fills, real rejections, SL modification confirmations,   |
//|   order sending, OnTradeTransaction delivery and                    |
//|   ReconcileWithBroker() against real positions. Those paths are     |
//|   exercised by asserting that the guard path exists and fails      |
//|   closed; the broker-dependent assertions must be run in a live     |
//|   tester and are marked "[live tester]" below.                     |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_EXECUTION_MQH
#define SMC_TEST_EXECUTION_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Execution/OrderValidator.mqh>
#include <SMC/Execution/TradeExecutor.mqh>
#include <SMC/Execution/PositionManager.mqh>
#include <SMC/Execution/TradeTransactionHandler.mqh>
#include <SMC/Execution/RecoveryManager.mqh>

//+------------------------------------------------------------------+
//| Deterministic fixture builders (no broker, no market data)        |
//+------------------------------------------------------------------+
void ExecT_Specs(SSymbolSpecs &s,
                 const int spreadPoints=10,
                 const double volumeMin=0.01,
                 const double volumeMax=100.0,
                 const double volumeStep=0.01,
                 const int stopsLevelPoints=10,
                 const int freezeLevelPoints=0)
  {
   ZeroMemory(s);
   s.valid             = true;
   s.tickSize          = 0.00001;
   s.tickValue         = 1.0;
   s.tickValueProfit   = 1.0;
   s.tickValueLoss     = 1.0;
   s.contractSize      = 100000.0;
   s.volumeMin         = volumeMin;
   s.volumeMax         = volumeMax;
   s.volumeStep        = volumeStep;
   s.stopsLevelPoints  = stopsLevelPoints;
   s.freezeLevelPoints = freezeLevelPoints;
   s.spreadPoints      = spreadPoints;
   s.digits            = 5;
   s.tradeMode         = (long)SYMBOL_TRADE_MODE_FULL;
   s.currencyProfit    = "USD";
   s.currencyMargin    = "USD";
   s.ask               = 1.10000;
   s.bid               = 1.09990;
   s.point             = 0.00001;
  }

//--- a fully valid risk plan (entry 1.10000, stop 1.09900, tp 1.10200)
void ExecT_Plan(SRiskPlan &p)
  {
   ZeroMemory(p);
   p.valid           = true;
   p.side            = SIDE_BUY;
   p.entryPrice      = 1.10000;
   p.stopPrice       = 1.09900;
   p.takeProfitPrice = 1.10200;
   p.volume          = 0.10;
   p.riskMoney       = 10.0;
   p.riskPercent     = 1.0;
   p.tickSize        = 0.00001;
   p.tickValueLoss   = 1.0;
   p.stopDistance    = 0.00100;
   p.spreadAtPlan    = 10;
   p.reason          = "";
  }

//+------------------------------------------------------------------+
//| EXE-009 — spread limit logic (spec §4)                           |
//+------------------------------------------------------------------+
void ExecTest_Spread(CSMCTestRunner &t)
  {
   t.Suite("EXE-009 spread gate");

   SSymbolSpecs s;
   int got=0;

   ExecT_Specs(s, 10);
   t.CheckTrue(COrderValidator::SpreadOk(s, 50.0, got), "EXE-009a",
               "spread 10pt within a 50pt limit is allowed");
   t.CheckInt(got, 10, "EXE-009b", "SpreadOk reports the observed spread");

   ExecT_Specs(s, 60);
   t.CheckFalse(COrderValidator::SpreadOk(s, 50.0, got), "EXE-009c",
                "spread 60pt above a 50pt limit is rejected");
   t.CheckInt(got, 60, "EXE-009d", "rejected spread is still reported");

   ExecT_Specs(s, 50);
   t.CheckTrue(COrderValidator::SpreadOk(s, 50.0, got), "EXE-009e",
               "spread exactly at the limit is allowed (<=)");

   //--- 0 means "no spread limit configured" (documented decision)
   ExecT_Specs(s, 900);
   t.CheckTrue(COrderValidator::SpreadOk(s, 0.0, got), "EXE-009f",
               "limit 0 disables the spread gate instead of rejecting everything");
   t.CheckInt(got, 900, "EXE-009g", "observed spread reported even when unlimited");

   //--- bad data must fail closed
   ExecT_Specs(s, -5);
   t.CheckFalse(COrderValidator::SpreadOk(s, 50.0, got), "EXE-009h",
                "negative spread (corrupt data) is rejected");

   ExecT_Specs(s, 10);
   s.valid=false;
   t.CheckFalse(COrderValidator::SpreadOk(s, 50.0, got), "EXE-009i",
                "invalid symbol specs fail the spread gate closed");
  }

//+------------------------------------------------------------------+
//| EXE-012 — magic-number filtering (never touch another EA's trade) |
//+------------------------------------------------------------------+
void ExecTest_Magic(CSMCTestRunner &t)
  {
   t.Suite("EXE-012 magic filtering");

   const long base=771000;

   t.CheckTrue(CPositionManager::OwnsMagic(771001, base), "EXE-012a",
               "base+strategy1 magic is owned");
   t.CheckTrue(CPositionManager::OwnsMagic(771002, base), "EXE-012b",
               "base+strategy2 magic is owned");
   t.CheckTrue(CPositionManager::OwnsMagic(771003, base), "EXE-012c",
               "base+strategy3 magic is owned");
   t.CheckTrue(CPositionManager::OwnsMagic(base, base), "EXE-012d",
               "the executor's own magic is owned");

   t.CheckFalse(CPositionManager::OwnsMagic(771004, base), "EXE-012e",
                "base+4 is outside the strategy id range and is NOT owned");
   t.CheckFalse(CPositionManager::OwnsMagic(0, base), "EXE-012f",
                "zero magic (manual / unset) is NOT owned");
   t.CheckFalse(CPositionManager::OwnsMagic(-7, base), "EXE-012g",
                "negative magic is NOT owned");
   t.CheckFalse(CPositionManager::OwnsMagic(123456, base), "EXE-012h",
                "a foreign EA magic is NOT owned");
   t.CheckFalse(CPositionManager::OwnsMagic(771001, 0), "EXE-012i",
                "an unset base magic owns nothing (fail closed)");

   //--- the executor predicate must be exactly the same rule
   t.CheckTrue(CTradeExecutor::MagicOwned(771003, base), "EXE-012j",
               "CTradeExecutor::MagicOwned agrees with CPositionManager::OwnsMagic");
   t.CheckFalse(CTradeExecutor::MagicOwned(771004, base), "EXE-012k",
                "CTradeExecutor::MagicOwned rejects foreign magic too");
  }

//+------------------------------------------------------------------+
//| EXE-STOP — stop side / stop distance / freeze level              |
//+------------------------------------------------------------------+
void ExecTest_Stops(CSMCTestRunner &t)
  {
   t.Suite("EXE-STOP stop-loss validation");

   //--- side ------------------------------------------------------
   t.CheckTrue(COrderValidator::StopSideOk(SIDE_BUY, 1.10000, 1.09900, 1.10200, true),
               "EXE-STOPa", "BUY: stop below entry and tp above entry is valid");
   t.CheckTrue(COrderValidator::StopSideOk(SIDE_SELL, 1.10000, 1.10100, 1.09800, true),
               "EXE-STOPb", "SELL: stop above entry and tp below entry is valid");

   t.CheckFalse(COrderValidator::StopSideOk(SIDE_BUY, 1.10000, 1.10100, 0.0, false),
                "EXE-STOPc", "BUY with the stop ABOVE entry is rejected");
   t.CheckFalse(COrderValidator::StopSideOk(SIDE_BUY, 1.10000, 1.10000, 0.0, false),
                "EXE-STOPd", "BUY with the stop AT the entry is rejected (equality is no stop)");
   t.CheckFalse(COrderValidator::StopSideOk(SIDE_BUY, 1.10000, 0.0, 0.0, false),
                "EXE-STOPe", "BUY with stop=0 is rejected (rule 1: no SL, no order)");
   t.CheckFalse(COrderValidator::StopSideOk(SIDE_SELL, 1.10000, 1.09900, 0.0, false),
                "EXE-STOPf", "SELL with the stop BELOW entry is rejected");
   t.CheckFalse(COrderValidator::StopSideOk(SIDE_BUY, 1.10000, 1.09900, 1.09950, true),
                "EXE-STOPg", "BUY with the tp on the loss side is rejected");
   t.CheckFalse(COrderValidator::StopSideOk(SIDE_NONE, 1.10000, 1.09900, 0.0, false),
                "EXE-STOPh", "an undefined side is rejected");
   t.CheckFalse(COrderValidator::StopSideOk(SIDE_BUY, 0.0, 1.09900, 0.0, false),
                "EXE-STOPi", "a zero entry price is rejected");
   t.CheckTrue(COrderValidator::StopSideOk(SIDE_BUY, 1.10000, 1.09900, 0.0, true),
               "EXE-STOPj", "tp=0 with TP enabled means 'no tp' and is accepted");

   //--- broker minimum distance (100 points = 0.00100 at point 0.00001) ---
   SSymbolSpecs s;
   int required=0, actual=0;
   ExecT_Specs(s, 10, 0.01, 100.0, 0.01, 10);

   t.CheckTrue(COrderValidator::StopDistanceOk(s, 1.10000, 1.09900, required, actual),
               "EXE-STOPk", "100pt stop distance satisfies a 10pt broker minimum");
   t.CheckInt(required, 10, "EXE-STOPl", "required points = SYMBOL_TRADE_STOPS_LEVEL");
   t.CheckInt(actual, 100, "EXE-STOPm", "actual points are computed from the symbol point size");

   t.CheckFalse(COrderValidator::StopDistanceOk(s, 1.10000, 1.09995, required, actual),
                "EXE-STOPn", "5pt stop distance is rejected by a 10pt broker minimum");
   t.CheckInt(actual, 5, "EXE-STOPo", "rejected actual distance is reported");

   t.CheckTrue(COrderValidator::StopDistanceOk(s, 1.10000, 1.09990, required, actual),
               "EXE-STOPp", "distance exactly at the broker minimum is accepted");

   ExecT_Specs(s, 10, 0.01, 100.0, 0.01, 0);
   t.CheckTrue(COrderValidator::StopDistanceOk(s, 1.10000, 1.09999, required, actual),
               "EXE-STOPq", "broker minimum 0 still requires a non-zero distance");
   t.CheckInt(required, 0, "EXE-STOPr", "required points is 0 when the broker declares none");
   t.CheckFalse(COrderValidator::StopDistanceOk(s, 1.10000, 1.10000, required, actual),
                "EXE-STOPs", "a zero stop distance is rejected even with no broker minimum");

   ExecT_Specs(s, 10);
   s.point=0.0;
   t.CheckFalse(COrderValidator::StopDistanceOk(s, 1.10000, 1.09900, required, actual),
                "EXE-STOPt", "unusable point size fails the distance gate closed");

   //--- freeze level ---------------------------------------------
   ExecT_Specs(s, 10, 0.01, 100.0, 0.01, 10, 20);
   t.CheckFalse(COrderValidator::FreezeLevelOk(s, 1.10000, 1.09990, required, actual),
                "EXE-STOPu", "a stop 10pt from price is inside the 20pt freeze band");
   t.CheckInt(required, 20, "EXE-STOPv", "freeze requirement reported");
   t.CheckTrue(COrderValidator::FreezeLevelOk(s, 1.10000, 1.09900, required, actual),
               "EXE-STOPw", "a stop 100pt from price is outside the freeze band");
  }

//+------------------------------------------------------------------+
//| EXE-VOL — volume shape + minimum lot vs risk budget (rule 2)     |
//+------------------------------------------------------------------+
void ExecTest_Volume(CSMCTestRunner &t)
  {
   t.Suite("EXE-VOL volume + risk budget");

   SSymbolSpecs s;
   string detail="";
   ExecT_Specs(s, 10, 0.01, 100.0, 0.01);

   t.CheckTrue(COrderValidator::VolumeShapeOk(0.01, s, detail), "EXE-VOLa",
               "the broker minimum volume has a valid shape");
   t.CheckTrue(COrderValidator::VolumeShapeOk(2.50, s, detail), "EXE-VOLb",
               "a step-multiple volume has a valid shape");

   t.CheckFalse(COrderValidator::VolumeShapeOk(0.005, s, detail), "EXE-VOLc",
                "volume below the broker minimum is rejected");
   t.CheckFalse(COrderValidator::VolumeShapeOk(0.015, s, detail), "EXE-VOLd",
                "volume that is not a multiple of the step is rejected");
   t.CheckFalse(COrderValidator::VolumeShapeOk(150.0, s, detail), "EXE-VOLe",
                "volume above the broker maximum is rejected");
   t.CheckFalse(COrderValidator::VolumeShapeOk(0.0, s, detail), "EXE-VOLf",
                "zero volume is rejected");
   t.CheckFalse(COrderValidator::VolumeShapeOk(-0.1, s, detail), "EXE-VOLg",
                "negative volume is rejected");
   ExecT_Specs(s);
   s.valid=false;
   t.CheckFalse(COrderValidator::VolumeShapeOk(0.10, s, detail), "EXE-VOLh",
                "invalid symbol specs fail the volume gate closed");

   //--- rule 2: the broker minimum must never exceed the risk budget ---
   ExecT_Specs(s);
   t.CheckTrue(COrderValidator::VolumeBudgetOk(0.01, 500.0, 10.0, detail), "EXE-VOLi",
               "min lot 0.01 x 500 = 5.00 stays inside a 10.00 budget");
   t.CheckFalse(COrderValidator::VolumeBudgetOk(0.01, 500.0, 3.0, detail), "EXE-VOLj",
                "min lot 0.01 x 500 = 5.00 EXCEEDS a 3.00 budget -> reject, never raise risk");
   t.CheckFalse(COrderValidator::VolumeBudgetOk(1.00, 500.0, 10.0, detail), "EXE-VOLk",
                "a volume whose risk exceeds the budget is rejected");
   t.CheckFalse(COrderValidator::VolumeBudgetOk(0.10, 500.0, 0.0, detail), "EXE-VOLL",
                "a zero risk budget rejects every volume (fail closed)");
   t.CheckFalse(COrderValidator::VolumeBudgetOk(0.0, 500.0, 10.0, detail), "EXE-VOLm",
                "zero volume is rejected by the budget gate too");

   //--- loss per lot derivation used by the minimum-lot gate ----------
   SRiskPlan plan;
   ExecT_Plan(plan);                          // 100 ticks of distance, 1.0 per tick
   t.CheckNear(COrderValidator::RiskPerLot(plan, s), 100.0, 1e-6, "EXE-VOLn",
               "risk per lot = stop distance in ticks x tick value");
  }

//+------------------------------------------------------------------+
//| EXE-004 — duplicate signal key rejection                         |
//+------------------------------------------------------------------+
void ExecTest_Dedupe(CSMCTestRunner &t)
  {
   t.Suite("EXE-004 duplicate signal key");

   const string key=CSMCSignalDeduper::MakeKey("XAUUSD", ENTRY_TYPE_1, SIDE_BUY,
                                               11, 22, D'2024.01.02 10:00');
   const string otherKey=CSMCSignalDeduper::MakeKey("XAUUSD", ENTRY_TYPE_1, SIDE_BUY,
                                                    11, 23, D'2024.01.02 10:00');
   CSMCSignalDeduper ded;
   ded.Clear();                       // deterministic across repeated test runs
   string detail="";

   t.CheckTrue(COrderValidator::DuplicateKeyOk(NULL, key, detail), "EXE-004a",
               "no deduper means no duplicate gate");
   t.CheckTrue(COrderValidator::DuplicateKeyOk(GetPointer(ded), key, detail), "EXE-004b",
               "a signal key that was never seen is accepted");
   t.CheckTrue(COrderValidator::DuplicateKeyOk(GetPointer(ded), "", detail), "EXE-004c",
               "an empty key means 'no key supplied' and is accepted");

   t.CheckTrue(ded.Register(key, D'2024.01.02 10:01'), "EXE-004d",
               "first registration of a signal key succeeds");
   t.CheckTrue(ded.Contains(key), "EXE-004e", "the registered key is present");
   t.CheckFalse(ded.Register(key, D'2024.01.02 10:02'), "EXE-004f",
                "the same signal key can never be registered twice");

   t.CheckFalse(COrderValidator::DuplicateKeyOk(GetPointer(ded), key, detail), "EXE-004g",
                "a duplicate signal key is rejected by the validator gate");
   t.CheckTrue(StringLen(detail)>0, "EXE-004h",
               "the duplicate rejection carries a detail string");
   t.CheckTrue(COrderValidator::DuplicateKeyOk(GetPointer(ded), otherKey, detail), "EXE-004i",
               "a different signal key is still accepted");

   //--- the validator must NOT consume the key (registration is the caller's job)
   CSMCSignalDeduper fresh;
   fresh.Clear();
   COrderValidator::DuplicateKeyOk(GetPointer(fresh), key, detail);
   t.CheckFalse(fresh.Contains(key), "EXE-004j",
                "validation is side-effect free: it does not register the key");

   ded.Clear();
   fresh.Clear();
  }

//+------------------------------------------------------------------+
//| EXE-FILL — filling-mode negotiation fallback                     |
//+------------------------------------------------------------------+
void ExecTest_Filling(CSMCTestRunner &t)
  {
   t.Suite("EXE-FILL filling mode");

   //--- an unusable symbol cannot advertise a mode: RETURN is the fallback,
   //    never a hardcoded FOK (rule 8 of the task contract).
   t.CheckTrue(CTradeExecutor::ResolveFillingMode("")==ORDER_FILLING_RETURN, "EXE-FILLa",
               "empty symbol resolves to ORDER_FILLING_RETURN, not FOK");
   t.CheckTrue(CTradeExecutor::ResolveFillingMode("__SMC_NO_SUCH_SYMBOL__")==ORDER_FILLING_RETURN,
               "EXE-FILLb", "unknown symbol resolves to ORDER_FILLING_RETURN, not FOK");

   CSMCLogger log;
   log.Init("test", LOG_LEVEL_NONE, false);
   CTradeExecutor ex;
   ex.Init(GetPointer(log), 771000);
   t.CheckTrue(ex.FillingMode("__SMC_NO_SUCH_SYMBOL__")==ORDER_FILLING_RETURN, "EXE-FILLc",
               "the executor's cached filling mode falls back to RETURN");

   //--- broker retcode classification (pure)
   t.CheckTrue(CTradeExecutor::IsSuccessRetcode(TRADE_RETCODE_DONE), "EXE-FILLd",
               "TRADE_RETCODE_DONE is a success");
   t.CheckTrue(CTradeExecutor::IsSuccessRetcode(TRADE_RETCODE_DONE_PARTIAL), "EXE-FILLe",
               "TRADE_RETCODE_DONE_PARTIAL is a (partial) success");
   t.CheckFalse(CTradeExecutor::IsSuccessRetcode(TRADE_RETCODE_REQUOTE), "EXE-FILLf",
                "a requote is not a success");
   t.CheckTrue(CTradeExecutor::IsRetryableRetcode(TRADE_RETCODE_REQUOTE), "EXE-FILLg",
               "a requote is retryable");
   t.CheckTrue(CTradeExecutor::IsRetryableRetcode(TRADE_RETCODE_PRICE_CHANGED), "EXE-FILLh",
               "a price change is retryable");
   t.CheckFalse(CTradeExecutor::IsRetryableRetcode(TRADE_RETCODE_NO_MONEY), "EXE-FILLi",
                "insufficient margin is NOT retryable");
  }

//+------------------------------------------------------------------+
//| EXE-PATH — fail-closed guard paths of the broker-facing code     |
//|                                                                  |
//|  These assertions prove that the guard path EXISTS and rejects     |
//|  before any broker request is built. They are deterministic and    |
//|  need no connection. Real sends / partial fills / broker           |
//|  rejections are "[live tester]" only.                              |
//+------------------------------------------------------------------+
void ExecTest_GuardPaths(CSMCTestRunner &t)
  {
   t.Suite("EXE-PATH fail-closed guards");

   CSMCLogger log;
   log.Init("test", LOG_LEVEL_NONE, false);
   CTradeExecutor ex;
   ex.Init(GetPointer(log), 771000);

   ulong ticket=123;          // pre-set: the executor must clear these
   ulong dealTicket=456;
   double filled=9.99;
   ENUM_REJECT_REASON reason=REJ_NONE;
   string detail="";

   SRiskPlan plan;
   ExecT_Plan(plan);
   plan.valid=false;          // rule 1: no valid plan -> no order

   bool sent=ex.ExecuteMarket("XAUUSD", plan, 30, "test", ticket, dealTicket, filled,
                              reason, detail);
   t.CheckFalse(sent, "EXE-PATHa",
                "ExecuteMarket refuses a risk plan that is not valid");
   t.CheckTrue(reason==REJ_INVALID_STOP_LOSS, "EXE-PATHb",
               "the refusal reason is REJ_INVALID_STOP_LOSS");
   t.CheckTrue(StringLen(detail)>0, "EXE-PATHc", "the refusal carries a detail string");
   t.CheckInt((long)ticket, 0, "EXE-PATHd", "no ticket is reported for a refused order");
   t.CheckInt((long)dealTicket, 0, "EXE-PATHe", "no deal ticket is reported for a refused order");
   t.CheckNear(filled, 0.0, 1e-12, "EXE-PATHf", "no filled volume is reported");

   //--- a plan with no stop at all must be refused even when marked valid
   ExecT_Plan(plan);
   plan.stopPrice=0.0;
   sent=ex.ExecuteMarket("XAUUSD", plan, 30, "test", ticket, dealTicket, filled, reason, detail);
   t.CheckFalse(sent, "EXE-PATHg", "ExecuteMarket refuses a plan with stopPrice=0");
   t.CheckTrue(reason==REJ_INVALID_STOP_LOSS, "EXE-PATHh",
               "a zero stop is reported as REJ_INVALID_STOP_LOSS");

   //--- volume guard: a zero-volume plan is refused before any send
   ExecT_Plan(plan);
   plan.volume=0.0;
   sent=ex.ExecuteMarket("XAUUSD", plan, 30, "test", ticket, dealTicket, filled, reason, detail);
   t.CheckFalse(sent, "EXE-PATHi", "ExecuteMarket refuses a zero-volume plan");
   t.CheckTrue(reason==REJ_VOLUME_INVALID, "EXE-PATHj",
               "a zero volume is reported as REJ_VOLUME_INVALID");

   //--- EXE-012 on the modify path: unknown ticket can never be modified
   string modDetail="";
   t.CheckFalse(ex.ModifyStop(999999999, 1.09900, 0.0, modDetail), "EXE-PATHk",
                "ModifyStop refuses an unknown position ticket");
   t.CheckTrue(StringLen(modDetail)>0, "EXE-PATHl",
               "the refused modification carries a detail string");
   t.CheckFalse(ex.ClosePosition("XAUUSD", 999999999, modDetail), "EXE-PATHm",
                "ClosePosition refuses an unknown position ticket");

   //--- position manager: nothing is managed before any position exists
   CSMCConfig cfg;
   cfg.MagicBase=771000;
   CPositionManager pm;
   pm.Init(GetPointer(cfg), GetPointer(log), GetPointer(ex));
   t.CheckInt(pm.ManagedCount(), 0, "EXE-PATHn",
              "a fresh position manager manages nothing");
   t.CheckFalse(pm.IsTicketManaged(12345), "EXE-PATHo",
                "an unregistered ticket is not managed");
   t.CheckFalse(pm.Forget(12345), "EXE-PATHp",
                "forgetting an unknown ticket returns false");

   //--- [live tester] ManagePosition on a non-existent ticket must not
   //    invent a position: it drops the ticket from management and reports it.
   string action="";
   t.CheckFalse(pm.ManagePosition(999999999, action), "EXE-PATHq",
                "[live tester] ManagePosition on a missing ticket returns false");
   t.CheckTrue(action=="position_missing", "EXE-PATHr",
               "the missing position is reported as 'position_missing'");

   //--- [live tester] an empty book has zero open risk
   double risk=pm.SumOpenRiskMoney("XAUUSD", 771000);
   t.CheckNear(risk, 0.0, 1e-9, "EXE-PATHs",
               "[live tester] open risk of an empty book is 0.0");
  }

//+------------------------------------------------------------------+
//| EXE-REC — recovery journal round-trip + crash tolerance           |
//+------------------------------------------------------------------+
void ExecTest_Recovery(CSMCTestRunner &t)
  {
   t.Suite("EXE-REC recovery persistence");

   CSMCLogger log;
   log.Init("test", LOG_LEVEL_NONE, false);
   CSMCConfig cfg;
   cfg.MagicBase=771900;              // dedicated magic: never collides with live data
   CSMCIdGenerator ids;

   CRecoveryManager rm;
   t.CheckTrue(rm.Init(GetPointer(cfg), GetPointer(log), GetPointer(ids)), "EXE-RECa",
               "recovery manager initialises");
   t.CheckTrue(StringLen(rm.FilePath())>0, "EXE-RECb",
               "the journal path is reported (recovery_<magic>.dat)");

   //--- deterministic start: delete any journal left by a previous run
   FileDelete(rm.FilePath());
   rm.LoadCampaigns();
   t.CheckInt(rm.CampaignCount(), 0, "EXE-RECc",
              "a missing journal loads as a clean state (first run)");

   //--- save three record types
   t.CheckTrue(rm.SaveCampaign(101, "XAUUSD", ENTRY_TYPE_1, SIDE_BUY,
                               CAMP_SCALING_ALLOWED, 100.0, 12.5, 1.09000, 1.10000,
                               "OB=FRESH;FVG=1", "initial entry"), "EXE-RECd",
               "campaign record saved");
   t.CheckTrue(rm.SaveObMitigation(555, "XAUUSD", D'2024.01.02 10:00', 1.09550, 2),
               "EXE-ReCe", "OB first-touch mitigation saved");
   t.CheckTrue(rm.SaveScaleInMarker(101, "XAUUSD|1|1|11|22|1700000000"), "EXE-RECf",
               "scale-in marker saved");
   t.CheckTrue(rm.SaveScaleInMarker(101, "XAUUSD|1|1|11|22|1700000000"), "EXE-RECg",
               "re-saving the same scale-in marker is idempotent");
   t.CheckInt(rm.ScaleInMarkerCount(), 1, "EXE-RECg2",
              "the idempotent save did not duplicate the marker");

   //--- a later record for the same campaign supersedes the earlier one
   t.CheckTrue(rm.SaveCampaign(101, "XAUUSD", ENTRY_TYPE_1, SIDE_BUY,
                               CAMP_CLOSED, 100.0, 0.0, 1.09500, 1.10000,
                               "OB=MITIGATED", "closed at tp"), "EXE-RECg3",
               "a superseding campaign record is appended");

   //--- round-trip through a NEW manager instance (simulates a restart)
   CRecoveryManager rm2;
   t.CheckTrue(rm2.Init(GetPointer(cfg), GetPointer(log), GetPointer(ids)), "EXE-RECh",
               "a second manager initialises on the same journal");
   t.CheckTrue(rm2.LoadCampaigns(), "EXE-RECi", "campaigns load from the journal");
   t.CheckInt(rm2.CampaignCount(), 1, "EXE-RECj",
              "one campaign id produces exactly one in-memory record (last wins)");

   SRecoveryCampaign c;
   t.CheckTrue(rm2.FindCampaign(101, c), "EXE-RECk", "the saved campaign is found by id");
   t.CheckInt((long)c.campaignId, 101, "EXE-RECl", "campaign id round-trips");
   t.CheckTrue(c.symbol=="XAUUSD", "EXE-RECm", "symbol round-trips");
   t.CheckTrue(c.type==ENTRY_TYPE_1, "EXE-RECn", "entry type round-trips");
   t.CheckTrue(c.side==SIDE_BUY, "EXE-RECo", "side round-trips");
   t.CheckTrue(c.state==CAMP_CLOSED, "EXE-RECp",
               "the newest state wins (append-only journal)");
   t.CheckNear(c.budgetMoney, 100.0, 1e-9, "EXE-RECq", "budget round-trips");
   t.CheckNear(c.currentRiskMoney, 0.0, 1e-9, "EXE-RECr", "current risk round-trips");
   t.CheckNear(c.stopPrice, 1.09500, 1e-9, "EXE-RECs", "stop price round-trips");
   t.CheckNear(c.initialEntry, 1.10000, 1e-9, "EXE-RECt", "initial entry round-trips");
   t.CheckTrue(c.obStateBlob=="OB=MITIGATED", "EXE-RECu", "OB state blob round-trips");
   t.CheckTrue(c.note=="closed at tp", "EXE-RECv",
               "the free-text note round-trips (tab-safe)");

   t.CheckTrue(rm2.LoadObMitigations(), "EXE-RECw", "OB mitigations load");
   t.CheckTrue(rm2.IsObMitigated(555), "EXE-RECx",
               "a persisted OB stays mitigated across a restart (STR-018)");
   t.CheckFalse(rm2.IsObMitigated(999), "EXE-RECy", "an unknown OB is not mitigated");
   SRecoveryObMitigation o;
   t.CheckTrue(rm2.GetObMitigation(555, o), "EXE-RECz", "the mitigation record is readable");
   t.CheckNear(o.mitigationPrice, 1.09550, 1e-9, "EXE-RECaa", "mitigation price round-trips");
   t.CheckInt(o.touchCount, 2, "EXE-RECab", "touch count round-trips");

   //--- scale-in markers block duplicate scale-ins after a restart
   t.CheckTrue(rm2.HasScaleInMarker(101, "XAUUSD|1|1|11|22|1700000000"), "EXE-RECac",
               "the scale-in marker survives the restart");
   t.CheckFalse(rm2.ClaimScaleInMarker(101, "XAUUSD|1|1|11|22|1700000000"), "EXE-RECad",
                "the same scale-in cannot be claimed twice after a restart");
   t.CheckTrue(rm2.ClaimScaleInMarker(101, "XAUUSD|1|1|11|22|1700003600"), "EXE-RECae",
               "a new scale-in key can still be claimed");

   //--- validation of the write API
   t.CheckFalse(rm2.SaveCampaign(0, "XAUUSD", ENTRY_TYPE_1, SIDE_BUY, CAMP_INITIAL_ENTRY,
                                 1.0, 1.0, 1.0, 1.0, "", ""), "EXE-RECaf",
                "SaveCampaign rejects an invalid campaign id");
   t.CheckFalse(rm2.SaveScaleInMarker(0, "x"), "EXE-RECag",
                "SaveScaleInMarker rejects an invalid campaign id");
   t.CheckFalse(rm2.SaveScaleInMarker(101, ""), "EXE-RECah",
                "SaveScaleInMarker rejects an empty key");

   //--- CRASH TOLERANCE: a truncated / malformed journal must not lose the
   //    valid records, and the malformed lines are counted and skipped.
   FileDelete(rm2.FilePath());
   int h=FileOpen(rm2.FilePath(), FILE_WRITE|FILE_TXT|FILE_ANSI, '\n');
   t.CheckTrue(h!=INVALID_HANDLE, "EXE-RECai", "test journal can be created");
   if(h!=INVALID_HANDLE)
     {
      FileWrite(h, "C\t201\tXAUUSD\t1\t1\t4\t50\t5\t1.09000\t1.10000\tb\tnote\t1700000000");
      FileWrite(h, "C\t202\tXAUUSD\t1");                    // truncated tail (crash)
      FileWrite(h, "Z\tgarbage\tline");                     // unknown tag
      FileWrite(h, "C\t203\tEURUSD\t2\t2\t1\t20\t2\t1.05000\t1.06000\t~\t~\t1700003600");
      FileClose(h);
     }
   CRecoveryManager rm3;
   rm3.Init(GetPointer(cfg), GetPointer(log), GetPointer(ids));
   t.CheckTrue(rm3.LoadCampaigns(), "EXE-RECaj", "a damaged journal still loads");
   t.CheckInt(rm3.CampaignCount(), 2, "EXE-RECak",
              "both valid records survive; the truncated one is ignored");
   t.CheckInt(rm3.SkippedLines(), 2, "EXE-RECal",
              "malformed + unknown lines are counted, not silently accepted");
   SRecoveryCampaign c2;
   t.CheckTrue(rm3.FindCampaign(201, c2), "EXE-RECam", "the first valid record loaded");
   t.CheckTrue(rm3.FindCampaign(203, c2), "EXE-RECan", "the record after the damage loaded");
   t.CheckTrue(c2.symbol=="EURUSD", "EXE-RECao", "post-damage record fields are intact");
   t.CheckTrue(c2.obStateBlob=="", "EXE-RECap", "empty blob decodes back to \"\"");

   //--- initialisation guards
   CRecoveryManager rm4;
   t.CheckFalse(rm4.LoadCampaigns(), "EXE-RECaq",
                "an uninitialised manager cannot load");
   t.CheckFalse(rm4.SaveCampaign(1, "XAUUSD", ENTRY_TYPE_1, SIDE_BUY, CAMP_INITIAL_ENTRY,
                                 1.0, 1.0, 1.0, 1.0, "", ""), "EXE-RECar",
                "an uninitialised manager cannot save");

   //--- recovery flags start clean; ReconcileWithBroker() itself is
   //    "[live tester]" because it enumerates REAL positions.
   t.CheckFalse(rm3.IsRecoveryRequired("XAUUSD"), "EXE-RECas",
                "no recovery flag is raised before reconciliation");
   t.CheckTrue(rm3.RecoveryDetail()=="", "EXE-RECat",
               "the recovery detail is empty before reconciliation");

   FileDelete(rm3.FilePath());
  }

//+------------------------------------------------------------------+
//| EXE-TX — transaction handler state (pure bookkeeping)            |
//+------------------------------------------------------------------+
void ExecTest_TransactionHandler(CSMCTestRunner &t)
  {
   t.Suite("EXE-TX in-flight request accounting");

   CSMCLogger log;
   log.Init("test", LOG_LEVEL_NONE, false);
   CTradeExecutor ex;
   ex.Init(GetPointer(log), 771000);
   CPositionManager pm;
   CSMCConfig cfg;
   cfg.MagicBase=771000;
   pm.Init(GetPointer(cfg), GetPointer(log), GetPointer(ex));

   CTradeTransactionHandler h;
   h.Init(GetPointer(log), GetPointer(ex), GetPointer(pm));
   t.CheckInt(h.PendingCount(), 0, "EXE-TXa", "a fresh handler has no pending request");
   t.CheckInt(h.ConfirmedCount(), 0, "EXE-TXb", "a fresh handler has no confirmed request");
   t.CheckInt(h.RejectedCount(), 0, "EXE-TXc", "a fresh handler has no rejected request");

   //--- queueing is idempotent: the same order ticket is never queued twice
   //    (that is what prevents a partially filled request being double counted)
   t.CheckTrue(h.TrackRequest(1001, "XAUUSD", SIDE_BUY, 0.10)>=0, "EXE-TXd",
               "an in-flight request can be queued");
   t.CheckTrue(h.TrackRequest(1001, "XAUUSD", SIDE_BUY, 0.10)>=0, "EXE-TXe",
               "re-queueing the same order ticket is accepted");
   t.CheckInt(h.PendingCount(), 1, "EXE-TXf",
              "the same order ticket is tracked exactly once");
   t.CheckFalse(h.TrackRequest(0, "XAUUSD", SIDE_BUY, 0.10)>=0, "EXE-TXg",
                "an order without a ticket is not queued");

   SExecRequestRecord rec;
   t.CheckTrue(h.LookupByOrder(1001, rec), "EXE-TXh", "the queued request is retrievable");
   t.CheckTrue(rec.state==EXEC_REQ_PENDING, "EXE-TXi",
               "a queued request starts in the PENDING state");
   t.CheckNear(rec.volumeRequested, 0.10, 1e-9, "EXE-TXj",
               "the requested volume is remembered");
   t.CheckNear(h.UnfilledVolume(1001), 0.10, 1e-9, "EXE-TXk",
               "with no deal confirmed, the whole request is unfilled");
   t.CheckNear(h.UnfilledVolume(4242), 0.0, 1e-9, "EXE-TXl",
               "an unknown order has no unfilled volume");

   //--- [live tester] DEAL_ADD / REQUEST / ORDER_DELETE delivery and the
   //    broker-confirmed volume accounting of a partial fill. These need a
   //    live terminal event stream; the bookkeeping above is the part that can
   //    be asserted without one.
   h.Reset();
   t.CheckInt(h.PendingCount(), 0, "EXE-TXm", "Reset clears all in-flight state");
   t.CheckFalse(h.LookupByOrder(1001, rec), "EXE-TXn", "Reset forgets the queued request");
  }

//+------------------------------------------------------------------+
//| Entry point                                                      |
//+------------------------------------------------------------------+
void RunExecutionTests(CSMCTestRunner &t)
  {
   ExecTest_Spread(t);              // EXE-009
   ExecTest_Magic(t);               // EXE-012
   ExecTest_Stops(t);               // EXE-STOP
   ExecTest_Volume(t);              // EXE-VOL
   ExecTest_Dedupe(t);              // EXE-004
   ExecTest_Filling(t);             // EXE-FILL
   ExecTest_GuardPaths(t);          // EXE-PATH
   ExecTest_Recovery(t);            // EXE-REC
   ExecTest_TransactionHandler(t);  // EXE-TX
  }

#endif // SMC_TEST_EXECUTION_MQH
//+------------------------------------------------------------------+
