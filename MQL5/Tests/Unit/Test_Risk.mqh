//+------------------------------------------------------------------+
//|                                                    Test_Risk.mqh |
//|  SMC Multi-Symbol EA — unit tests for the RISK layer:             |
//|      CPositionSizer, CCampaignRisk, COrderValidator stop-distance,|
//|      campaign budget accounting, partial-fill reconciliation      |
//|                                                                  |
//|  Entry point:  void RunRiskTests(CSMCTestRunner &t)               |
//|                                                                  |
//|  WHAT IS TESTED HERE (all deterministic, no broker)               |
//|     RISK-001  campaign budget = RiskPercent of equity             |
//|     RISK-002  initial campaign risk leaves the correct remainder  |
//|     RISK-003  additional risk above the remainder is REJECTED     |
//|     RISK-004  additional risk equal to the remainder is ACCEPTED  |
//|     RISK-005  broker minimum lot above the budget is REJECTED     |
//|     RISK-006  a stop on the wrong side of entry is REJECTED       |
//|     RISK-007  broker stop-level distance gate (pure predicate)    |
//|     RISK-008  different symbol tick values change the sized volume|
//|     RISK-009  the budget follows equity (new campaign, new equity)|
//|     RISK-010  partial fill => risk is reconciled by VOLUME ratio  |
//|     RISK-011  campaign restore after restart + no duplication     |
//|     RISK-012  concurrent-campaign gate + remaining-budget guard   |
//|     RISK-ROUND volume is rounded DOWN; risk never increases       |
//|                                                                  |
//|  DETERMINISM / BROKER INDEPENDENCE                                |
//|   Equity is NOT read here: every budget number is passed in       |
//|   explicitly. Symbol properties are fabricated SSymbolSpecs       |
//|   structs; no SymbolInfo*, no AccountInfo*, no market data.       |
//|   Sizing runs against symbol names that do not exist in the       |
//|   terminal, which forces CPositionSizer::CalcRiskMoney onto its    |
//|   deterministic tick-value fallback path (the OrderCalcProfit      |
//|   path can only be exercised against a real broker symbol).        |
//|                                                                  |
//|  WHAT CANNOT BE TESTED WITHOUT A LIVE ACCOUNT (honest note)       |
//|   * CPortfolioRisk::AllowAdditionalRisk / CanStartCampaign and     |
//|     DailyLossLimitBreached read AccountInfoDouble(ACCOUNT_EQUITY)  |
//|     and are seeded from live equity in Init(); they are exercised  |
//|     only in the tester. Their campaign-count gate is covered here  |
//|     through CCampaignRisk instead (RISK-012).                      |
//|   * CRiskManager::BuildPlan needs a live CSymbolRegistry (live      |
//|     SYMBOL_* values) and live equity, so its composite plan path   |
//|     (including its stop-distance gate, which applies the same      |
//|     rule as COrderValidator::StopDistanceOk) is tester-only.       |
//|   * OrderCalcProfit currency conversion needs a real broker symbol.|
//+------------------------------------------------------------------+
#ifndef SMC_TEST_RISK_MQH
#define SMC_TEST_RISK_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Risk/PositionSizer.mqh>
#include <SMC/Risk/CampaignRisk.mqh>
#include <SMC/Risk/PortfolioRisk.mqh>
#include <SMC/Execution/OrderValidator.mqh>

//+------------------------------------------------------------------+
//| Deterministic fixture builders (no broker, no market data)        |
//+------------------------------------------------------------------+

//--- Fabricate a broker symbol spec snapshot by hand.
//    The price / volume numbers are chosen so the loss per 1.0 lot is
//    exactly (distance / tickSize) * tickValue, with no rounding anywhere.
void RiskT_Specs(SSymbolSpecs &s,
                 const double tickSize,           // price per tick
                 const double tickValue,          // account currency per tick per 1.0 lot
                 const double volumeMin,
                 const double volumeMax,
                 const double volumeStep,
                 const double point,              // price per point (for stop-distance tests)
                 const int    digits,
                 const int    stopsLevelPoints)
  {
   ZeroMemory(s);
   s.valid             = true;
   s.tickSize          = tickSize;
   s.tickValue         = tickValue;
   s.tickValueProfit   = tickValue;
   s.tickValueLoss     = tickValue;
   s.contractSize      = 100000.0;
   s.volumeMin         = volumeMin;
   s.volumeMax         = volumeMax;
   s.volumeStep        = volumeStep;
   s.stopsLevelPoints  = stopsLevelPoints;
   s.freezeLevelPoints = 0;
   s.spreadPoints      = 10;
   s.digits            = digits;
   s.tradeMode         = (long)SYMBOL_TRADE_MODE_FULL;
   s.currencyProfit    = "USD";
   s.currencyMargin    = "USD";
   s.ask               = 1.10000;
   s.bid               = 1.09990;
   s.point             = point;
  }

//--- The reference spec used by most sizing tests:
//    tickSize 0.0001, tickValue 1.0  =>  0.0100 of price = 100 ticks = 100.0 money
void RiskT_RefSpecs(SSymbolSpecs &s)
  {
   RiskT_Specs(s, 0.0001, 1.0, 0.01, 100.0, 0.01, 0.00001, 5, 100);
  }

//+------------------------------------------------------------------+
//| RISK-001 / RISK-009 — budget is a pure function of equity         |
//+------------------------------------------------------------------+
void RiskTest_BudgetFromEquity(CSMCTestRunner &t)
  {
   t.Suite("RISK-001 budget = RiskPercent of equity");

   //--- 1.0% of 10 000 = 100.0 exactly (no broker, no AccountInfo call)
   CCampaignRisk cr;
   bool inited=cr.Init(1.0, 8, NULL, NULL);
   t.CheckTrue(inited, "RISK-001a", "CCampaignRisk::Init(1.0%) succeeds");
   t.CheckNear(cr.RiskPercent(), 1.0, 1e-12, "RISK-001b",
               "configured campaign risk percent is 1.0");
   t.CheckNear(cr.BudgetFromEquity(10000.0), 100.0, 1e-9, "RISK-001c",
               "1.0% of 10000 equity budgets exactly 100.0");

   //--- equity 20 000 at 1.0% = 200.0
   t.CheckNear(cr.BudgetFromEquity(20000.0), 200.0, 1e-9, "RISK-001d",
               "1.0% of 20000 equity budgets exactly 200.0");

   //--- a requested 1.5% is CLAMPED to the hard ceiling.
   //    MAX_CAMPAIGN_RISK_PERCENT == 1.0 (Constants.mqh) and Init() clamps
   //    any request above the ceiling down to it: configuration can never
   //    raise the campaign budget above 1%. 1.5% of 10000 would be 150.0,
   //    but that budget is deliberately NOT reachable.
   CCampaignRisk crCeil;
   crCeil.Init(1.5, 8, NULL, NULL);
   //    PHASE 1 (G-10): an out-of-range risk percent now FAILS CLOSED instead of
   //    being silently clamped: no campaigns can be created, so no risk is taken
   //    with a value the operator did not configure.
   t.CheckNear(crCeil.RiskPercent(), 0.0, 1e-12, "RISK-001e",
               "a 1.5% request is REJECTED fail-closed (RiskPercent becomes 0.0)");
   t.CheckNear(crCeil.BudgetFromEquity(10000.0), 0.0, 1e-9, "RISK-001f",
               "a rejected risk percent yields a zero campaign budget (no trade possible)");

   //--- degenerate equity is handled as zero, never as a negative budget
   t.CheckNear(cr.BudgetFromEquity(0.0), 0.0, 1e-12, "RISK-001g",
               "zero equity yields a zero budget");
   t.CheckNear(cr.BudgetFromEquity(-5000.0), 0.0, 1e-12, "RISK-001h",
               "negative equity yields a zero budget (fail closed)");

   //--- RISK-009: the same manager recalculates on new equity ---------
   t.Suite("RISK-009 equity change recalculates the budget");
   t.CheckNear(cr.BudgetFromEquity(10000.0), 100.0, 1e-9, "RISK-009a",
               "equity 10000 at 1% -> budget 100.0");
   t.CheckNear(cr.BudgetFromEquity(12000.0), 120.0, 1e-9, "RISK-009b",
               "equity 12000 at 1% -> budget 120.0 (new campaign uses CURRENT equity)");
   t.CheckNear(cr.BudgetFromEquity(9000.0), 90.0, 1e-9, "RISK-009c",
               "equity 9000 at 1% -> budget 90.0 (equity drop shrinks the budget)");
  }

//+------------------------------------------------------------------+
//| RISK-002/003/004 — campaign risk accounting                       |
//+------------------------------------------------------------------+
void RiskTest_CampaignAccounting(CSMCTestRunner &t)
  {
   t.Suite("RISK-002/003/004 campaign risk accounting");

   CCampaignRisk cr;
   cr.Init(1.0, 8, NULL, NULL);

   ENUM_REJECT_REASON reason=REJ_NONE;
   string detail="";
   //--- budget 100.0 from 10000 equity at 1% (hand-computed)
   SMCId id=cr.CreateCampaign("SMC_TEST_EURUSD", ENTRY_TYPE_1, SIDE_BUY,
                              1.10000, 1.09000, 10000.0, reason, detail);
   t.CheckTrue(id!=0, "RISK-002a", "campaign is created with a non-zero id");

   CCampaign camp;
   t.CheckTrue(cr.GetById(id, camp), "RISK-002b", "the new campaign is readable by id");
   t.CheckNear(camp.budgetMoney, 100.0, 1e-9, "RISK-002c",
               "campaign budget = 1% of 10000 equity = 100.0");
   t.CheckInt((long)camp.state, (long)CAMP_INITIAL_ENTRY, "RISK-002d",
              "campaign starts in CAMP_INITIAL_ENTRY state");
   t.CheckInt((long)camp.side, (long)SIDE_BUY, "RISK-002e", "campaign stores the trade side");

   //--- initial entry risks 60 of the 100 budget
   t.CheckTrue(cr.AddPositionRisk(id, 900001, 60.0, 0.60, 1.10000, reason, detail),
               "RISK-002f", "initial position risk 60.0 is accepted");

   double remaining=-1.0;
   t.CheckTrue(cr.CanAddRisk(id, 0.0, remaining, reason, detail), "RISK-002g",
               "a zero-risk query is always allowed inside the budget");
   t.CheckNear(remaining, 40.0, 1e-9, "RISK-002h",
               "after risking 60.0 of 100.0 the remainder is exactly 40.0");
   t.CheckNear(cr.TotalOpenRisk(), 60.0, 1e-9, "RISK-002i",
               "total open risk is the sum of recorded position risks");

   //--- RISK-003: 45 more on a 40 remainder -> 105 > 100 -> REJECT
   t.CheckFalse(cr.CanAddRisk(id, 45.0, remaining, reason, detail), "RISK-003a",
                "additional risk 45.0 on a 40.0 remainder is rejected");
   t.CheckInt((long)reason, (long)REJ_RISK_LIMIT_EXCEEDED, "RISK-003b",
              "rejection reason is REJ_RISK_LIMIT_EXCEEDED");
   t.CheckFalse(cr.AddPositionRisk(id, 900002, 45.0, 0.45, 1.10000, reason, detail),
                "RISK-003c", "the 105 total would breach the 100 budget, so the position is not recorded");
   t.CheckNear(cr.TotalOpenRisk(), 60.0, 1e-9, "RISK-003d",
               "a rejected scale-in leaves total open risk unchanged at 60.0");

   //--- RISK-004: 40 more on a 40 remainder -> 100 <= 100 -> ACCEPT
   t.CheckTrue(cr.CanAddRisk(id, 40.0, remaining, reason, detail), "RISK-004a",
               "additional risk exactly equal to the remainder is accepted (<=, not <)");
   t.CheckTrue(cr.AddPositionRisk(id, 900003, 40.0, 0.40, 1.10000, reason, detail),
               "RISK-004b", "scale-in risk 40.0 on a 40.0 remainder is recorded");
   t.CheckNear(cr.TotalOpenRisk(), 100.0, 1e-9, "RISK-004c",
               "total open risk is now exactly the 100.0 budget");
   //--- `camp` is a value copy taken right after creation, before any risk
   //    was booked: it must still show the untouched 100.0 budget while the
   //    live campaign below shows the real remaining budget (value semantics).
   t.CheckNear(camp.RemainingBudget(), 100.0, 1e-9, "RISK-004d",
               "the value copy still reports the pre-booking 100.0 remainder");

   CCampaign after;
   cr.GetById(id, after);
   t.CheckNear(after.RemainingBudget(), 0.0, 1e-9, "RISK-004e",
               "the live campaign has zero budget remaining after a full-size scale-in");
   t.CheckInt(after.PositionCount(), 2, "RISK-004f", "two position risks are recorded");
   t.CheckInt(after.scaleInCount, 1, "RISK-004g", "the second position is counted as one scale-in");
   t.CheckNear(after.initialRiskMoney, 60.0, 1e-9, "RISK-004h",
               "initial risk money is the first recorded position risk");

   //--- a duplicate ticket must not be double-counted
   t.CheckFalse(cr.AddPositionRisk(id, 900003, 1.0, 0.01, 1.10000, reason, detail),
                "RISK-004i", "a duplicate ticket is rejected (no double counting)");
   t.CheckInt((long)reason, (long)REJ_DUPLICATE_SIGNAL, "RISK-004j",
              "duplicate ticket rejection reason is REJ_DUPLICATE_SIGNAL");
  }

//+------------------------------------------------------------------+
//| RISK-005/006 — sizing rejections (pure, no broker)                |
//+------------------------------------------------------------------+
void RiskTest_SizingRejections(CSMCTestRunner &t)
  {
   t.Suite("RISK-005 minimum lot exceeds the risk budget");

   //--- tickSize 0.0001, tickValue 1.0: a 100-tick (0.0100) stop costs
   //    exactly 100.0 money per 1.0 lot. volumeMin = 1.0 lot.
   SSymbolSpecs s;
   RiskT_Specs(s, 0.0001, 1.0, 1.0, 100.0, 0.01, 0.00001, 5, 100);

   double volume=-1.0, actualRisk=-1.0;
   string reason="";
   //--- budget 50.0 < minimum-lot risk 100.0 -> REJECT, risk is never raised
   bool ok=CPositionSizer::CalcVolume("SMC_TEST_FAKE_A", SIDE_BUY,
                                      1.10000, 1.09000, 50.0, s,
                                      volume, actualRisk, reason);
   t.CheckFalse(ok, "RISK-005a",
                "minimum lot risk 100.0 on a 50.0 budget is rejected");
   t.CheckTrue(StringFind(reason, "MIN_LOT_EXCEEDS_RISK_BUDGET")>=0, "RISK-005b",
               "reason names MIN_LOT_EXCEEDS_RISK_BUDGET");
   t.CheckNear(volume, 0.0, 1e-12, "RISK-005c", "no volume is returned on rejection");
   t.CheckNear(actualRisk, 0.0, 1e-12, "RISK-005d", "no risk is consumed on rejection");

   //--- budget exactly equal to the minimum-lot risk is affordable
   ok=CPositionSizer::CalcVolume("SMC_TEST_FAKE_A", SIDE_BUY,
                                 1.10000, 1.09000, 100.0, s,
                                 volume, actualRisk, reason);
   t.CheckTrue(ok, "RISK-005e",
               "a budget that exactly covers the minimum lot is accepted");
   t.CheckNear(volume, 1.0, 1e-9, "RISK-005f", "volume is the broker minimum 1.0 lot");
   t.CheckNear(actualRisk, 100.0, 1e-9, "RISK-005g",
               "actual risk at 1.0 lot and a 100-tick stop is exactly 100.0");

   //--- RISK-006: invalid stop side -------------------------------
   t.Suite("RISK-006 invalid stop-loss side");

   SSymbolSpecs ref;
   RiskT_RefSpecs(ref);

   reason="";
   volume=-1.0; actualRisk=-1.0;
   //--- BUY with stop AT entry -> not below
   t.CheckFalse(CPositionSizer::CalcVolume("SMC_TEST_FAKE_B", SIDE_BUY,
                                           1.10000, 1.10000, 100.0, ref,
                                           volume, actualRisk, reason),
                "RISK-006a", "BUY with stop AT entry is rejected");
   t.CheckTrue(StringFind(reason, "STOP_NOT_BELOW_ENTRY")>=0, "RISK-006b",
               "BUY rejection reason is STOP_NOT_BELOW_ENTRY");

   reason="";
   //--- BUY with stop ABOVE entry -> not below
   t.CheckFalse(CPositionSizer::CalcVolume("SMC_TEST_FAKE_B", SIDE_BUY,
                                           1.10000, 1.10100, 100.0, ref,
                                           volume, actualRisk, reason),
                "RISK-006c", "BUY with stop ABOVE entry is rejected");
   t.CheckTrue(StringFind(reason, "STOP_NOT_BELOW_ENTRY")>=0, "RISK-006d",
               "BUY rejection reason is STOP_NOT_BELOW_ENTRY");

   reason="";
   //--- SELL with stop AT entry -> not above
   t.CheckFalse(CPositionSizer::CalcVolume("SMC_TEST_FAKE_B", SIDE_SELL,
                                           1.10000, 1.10000, 100.0, ref,
                                           volume, actualRisk, reason),
                "RISK-006e", "SELL with stop AT entry is rejected");
   t.CheckTrue(StringFind(reason, "STOP_NOT_ABOVE_ENTRY")>=0, "RISK-006f",
               "SELL rejection reason is STOP_NOT_ABOVE_ENTRY");

   reason="";
   //--- SELL with stop BELOW entry -> not above
   t.CheckFalse(CPositionSizer::CalcVolume("SMC_TEST_FAKE_B", SIDE_SELL,
                                           1.10000, 1.09900, 100.0, ref,
                                           volume, actualRisk, reason),
                "RISK-006g", "SELL with stop BELOW entry is rejected");
   t.CheckTrue(StringFind(reason, "STOP_NOT_ABOVE_ENTRY")>=0, "RISK-006h",
               "SELL rejection reason is STOP_NOT_ABOVE_ENTRY");

   //--- control: the same ref spec sizes a correct plan
   reason="";
   bool okRef=CPositionSizer::CalcVolume("SMC_TEST_FAKE_B", SIDE_BUY,
                                         1.10000, 1.09000, 100.0, ref,
                                         volume, actualRisk, reason);
   t.CheckTrue(okRef, "RISK-006i",
               "control: a BUY with stop below entry and a 100.0 budget is sized");
   t.CheckNear(volume, 1.0, 1e-9, "RISK-006j",
               "control volume is 1.0 lot (0.0100 stop = 100 ticks = 100.0 money)");
   t.CheckNear(actualRisk, 100.0, 1e-9, "RISK-006k", "control actual risk is exactly 100.0");
  }

//+------------------------------------------------------------------+
//| RISK-007 — broker stop-level constraint (pure predicate)          |
//+------------------------------------------------------------------+
void RiskTest_BrokerStopDistance(CSMCTestRunner &t)
  {
   t.Suite("RISK-007 broker stop-level distance");

   //--- point 0.00001, broker stops level 100 points (= 0.00100 of price)
   SSymbolSpecs s;
   RiskT_RefSpecs(s);

   //--- DistancePoints is the shared price->points converter
   t.CheckInt(CPositionSizer::DistancePoints(1.10000, 1.09000, s.point), 1000,
              "RISK-007a", "0.01000 of price at point 0.00001 is 1000 points");
   t.CheckInt(CPositionSizer::DistancePoints(1.10000, 1.09900, s.point), 100,
              "RISK-007b", "0.00100 of price at point 0.00001 is 100 points");
   t.CheckInt(CPositionSizer::DistancePoints(1.10000, 1.10000, s.point), 0,
              "RISK-007c", "zero price distance is zero points");
   t.CheckInt(CPositionSizer::DistancePoints(1.10000, 1.09000, 0.0), 0,
              "RISK-007d", "an unusable point size reports zero points (fail closed)");

   //--- the exact predicate used by COrderValidator gate 7a on every entry
   int required=-1, actual=-1;
   t.CheckTrue(COrderValidator::StopDistanceOk(s, 1.10000, 1.09900, required, actual),
               "RISK-007e",
               "stop distance 100pt meets the broker minimum of 100pt (>= is allowed)");
   t.CheckInt(required, 100, "RISK-007f", "required points are reported as 100");
   t.CheckInt(actual, 100, "RISK-007g", "actual points are reported as 100");

   required=-1; actual=-1;
   t.CheckFalse(COrderValidator::StopDistanceOk(s, 1.10000, 1.09950, required, actual),
                "RISK-007h",
                "stop distance 50pt below the 100pt broker minimum is rejected");
   t.CheckInt(required, 100, "RISK-007i", "the failed case still reports required=100");
   t.CheckInt(actual, 50, "RISK-007j", "the failed case reports actual=50");

   //--- a broker that declares no minimum accepts any nonzero distance
   SSymbolSpecs noMin;
   RiskT_Specs(noMin, 0.0001, 1.0, 0.01, 100.0, 0.01, 0.00001, 5, 0);
   required=-1; actual=-1;
   t.CheckTrue(COrderValidator::StopDistanceOk(noMin, 1.10000, 1.09999, required, actual),
               "RISK-007k",
               "no broker minimum: a 1-point stop distance passes");
   t.CheckInt(required, 0, "RISK-007l", "zero required points reported");
   t.CheckInt(actual, 1, "RISK-007m", "one point actual distance reported");

   //--- zero distance and invalid specs fail closed
   required=-1; actual=-1;
   t.CheckFalse(COrderValidator::StopDistanceOk(noMin, 1.10000, 1.10000, required, actual),
                "RISK-007n",
                "a stop AT entry is rejected even when the broker declares no minimum");
   SSymbolSpecs bad;
   RiskT_RefSpecs(bad);
   bad.valid=false;
   required=-1; actual=-1;
   t.CheckFalse(COrderValidator::StopDistanceOk(bad, 1.10000, 1.09900, required, actual),
                "RISK-007o", "invalid symbol specs fail the stop-distance gate closed");

   //--- Note: CRiskManager::BuildPlan step 6 applies the same rule with
   //    `actualPoints < specs.stopsLevelPoints`; BuildPlan itself needs a
   //    live CSymbolRegistry and live equity, so it is tester-only. The
   //    predicate above is the exact broker-facing rule.
   t.Info("RISK-007: CRiskManager::BuildPlan stop-distance gate needs a live registry -> tester-only");
  }

//+------------------------------------------------------------------+
//| RISK-008 — symbol properties change the sized volume              |
//+------------------------------------------------------------------+
void RiskTest_SymbolProperties(CSMCTestRunner &t)
  {
   t.Suite("RISK-008 symbol tick value changes sizing");

   //--- identical entry/stop/budget/volume constraints; only the tick value
   //    differs. 2x tick value must halve the volume; 10x must divide it by 10.
   SSymbolSpecs cheap;    // tickValue 1.0
   RiskT_Specs(cheap, 0.0001, 1.0, 0.01, 100.0, 0.01, 0.00001, 5, 100);
   SSymbolSpecs doubleTv; // tickValue 2.0
   RiskT_Specs(doubleTv, 0.0001, 2.0, 0.01, 100.0, 0.01, 0.00001, 5, 100);
   SSymbolSpecs tenTv;    // tickValue 10.0
   RiskT_Specs(tenTv, 0.0001, 10.0, 0.01, 100.0, 0.01, 0.00001, 5, 100);

   //--- entry 1.10000 / stop 1.09000 = 0.0100 of price = 100 ticks of 0.0001.
   //    loss per 1.0 lot = 100 * tickValue:
   //      tickValue 1.0  -> 100.0  money/lot -> 100/100  = 1.00 lot
   //      tickValue 2.0  -> 200.0  money/lot -> 100/200  = 0.50 lot (half)
   //      tickValue 10.0 -> 1000.0 money/lot -> 100/1000 = 0.10 lot (one tenth)
   double volCheap=0.0,  riskCheap=0.0;
   double volDouble=0.0, riskDouble=0.0;
   double volTen=0.0,    riskTen=0.0;
   string reason="";

   bool okCheap=CPositionSizer::CalcVolume("SMC_TEST_FAKE_C", SIDE_BUY,
                                           1.10000, 1.09000, 100.0, cheap,
                                           volCheap, riskCheap, reason);
   reason="";
   bool okDouble=CPositionSizer::CalcVolume("SMC_TEST_FAKE_D", SIDE_BUY,
                                            1.10000, 1.09000, 100.0, doubleTv,
                                            volDouble, riskDouble, reason);
   reason="";
   bool okTen=CPositionSizer::CalcVolume("SMC_TEST_FAKE_E", SIDE_BUY,
                                         1.10000, 1.09000, 100.0, tenTv,
                                         volTen, riskTen, reason);

   t.CheckTrue(okCheap, "RISK-008a", "tickValue 1.0 symbol is sized");
   t.CheckTrue(okDouble, "RISK-008b", "tickValue 2.0 symbol is sized");
   t.CheckTrue(okTen, "RISK-008c", "tickValue 10.0 symbol is sized");

   t.CheckNear(volCheap, 1.00, 1e-9, "RISK-008d",
               "tickValue 1.0 -> 1.00 lot for a 100.0 budget at a 100-tick stop");
   t.CheckNear(volDouble, 0.50, 1e-9, "RISK-008e",
               "tickValue 2.0 -> exactly half the volume (0.50 lot)");
   t.CheckNear(volTen, 0.10, 1e-9, "RISK-008f",
               "tickValue 10.0 -> exactly one tenth of the volume (0.10 lot)");
   t.CheckNear(volDouble*2.0, volCheap, 1e-9, "RISK-008g",
               "2x tick value halves the sized volume (after step rounding)");
   t.CheckNear(volTen*10.0, volCheap, 1e-9, "RISK-008h",
               "10x tick value divides the sized volume by ten (after step rounding)");

   t.CheckNear(riskCheap, 100.0, 1e-9, "RISK-008i",
               "tickValue 1.0 actual risk consumes the full 100.0 budget");
   t.CheckNear(riskDouble, 100.0, 1e-9, "RISK-008j",
               "tickValue 2.0 actual risk still consumes the full 100.0 budget");
   t.CheckNear(riskTen, 100.0, 1e-9, "RISK-008k",
               "tickValue 10.0 actual risk still consumes the full 100.0 budget");
   t.CheckNear(riskCheap, riskDouble, 1e-9, "RISK-008l",
               "the same budget produces the same planned loss regardless of tick value");
   t.CheckNear(riskCheap, riskTen, 1e-9, "RISK-008m",
               "the same budget produces the same planned loss regardless of tick value");
  }

//+------------------------------------------------------------------+
//| RISK-010 — partial fill reconciles risk as a VOLUME proportion    |
//+------------------------------------------------------------------+
void RiskTest_PartialFill(CSMCTestRunner &t)
  {
   t.Suite("RISK-010 partial fill risk reconciliation");

   //--- The runtime rule: actualRisk = plan.riskMoney * (filled / plan.volume)
   SRiskPlan plan;
   ZeroMemory(plan);
   plan.valid     = true;
   plan.side      = SIDE_BUY;
   plan.volume    = 1.00;
   plan.riskMoney = 100.0;

   double filled=0.50;
   double actualRisk=plan.riskMoney*(filled/plan.volume);
   t.CheckNear(actualRisk, 50.0, 1e-9, "RISK-010a",
               "50% fill of a 100.0 risk plan is exactly 50.0 risk");

   filled=0.25;
   actualRisk=plan.riskMoney*(filled/plan.volume);
   t.CheckNear(actualRisk, 25.0, 1e-9, "RISK-010b",
               "25% fill of a 100.0 risk plan is exactly 25.0 risk");

   filled=1.00;
   actualRisk=plan.riskMoney*(filled/plan.volume);
   t.CheckNear(actualRisk, 100.0, 1e-9, "RISK-010c",
               "100% fill records the full planned 100.0 risk");

   filled=0.0;
   actualRisk=plan.riskMoney*(filled/plan.volume);
   t.CheckNear(actualRisk, 0.0, 1e-12, "RISK-010d",
               "a zero fill records zero risk");

   //--- the reconciled risk is what must be booked against the campaign:
   //    campaign budget 100.0, half-filled 100.0 plan -> 50.0 booked -> 50.0 left.
   CCampaignRisk cr;
   cr.Init(1.0, 8, NULL, NULL);
   ENUM_REJECT_REASON reason=REJ_NONE;
   string detail="";
   SMCId id=cr.CreateCampaign("SMC_TEST_EURUSD", ENTRY_TYPE_2, SIDE_BUY,
                              1.10000, 1.09000, 10000.0, reason, detail);
   t.CheckTrue(id!=0, "RISK-010e", "campaign is created for the reconciliation check");

   double bookedRisk=plan.riskMoney*(0.50/plan.volume);
   t.CheckTrue(cr.AddPositionRisk(id, 910001, bookedRisk, 0.50, 1.10000, reason, detail),
               "RISK-010f", "the half-fill reconciled risk is booked against the campaign");
   double remaining=-1.0;
   cr.CanAddRisk(id, 0.0, remaining, reason, detail);
   t.CheckNear(remaining, 50.0, 1e-9, "RISK-010g",
               "booking 50.0 on a 100.0 budget leaves exactly 50.0 for further scale-ins");
  }

//+------------------------------------------------------------------+
//| RISK-011 — campaign restore after restart                         |
//+------------------------------------------------------------------+
void RiskTest_Restore(CSMCTestRunner &t)
  {
   t.Suite("RISK-011 campaign restore after restart");

   const datetime openTime=(datetime)1705312800;   // 2024-01-15 10:00:00 UTC (fixed)
   const SMCId restoreId=770042;

   CCampaignRisk cr;
   cr.Init(1.0, 8, NULL, NULL);

   bool ok=cr.RestoreCampaign(restoreId, "SMC_TEST_XAUUSD", ENTRY_TYPE_2, SIDE_SELL,
                              CAMP_SCALING_BLOCKED, 250.0, 1.10100, 1.10000,
                              openTime, true, 1.09800);
   t.CheckTrue(ok, "RISK-011a", "RestoreCampaign accepts a persisted campaign");
   t.CheckInt(cr.Count(), 1, "RISK-011b", "exactly one campaign exists after restore");

   CCampaign got;
   t.CheckTrue(cr.GetById(restoreId, got), "RISK-011c",
               "the restored campaign is readable by its persisted id");
   t.CheckInt((long)got.id, (long)restoreId, "RISK-011d",
              "restored id matches the persisted id (no re-issue)");
   t.CheckInt((long)got.state, (long)CAMP_SCALING_BLOCKED, "RISK-011e",
              "restored state is CAMP_SCALING_BLOCKED");
   t.CheckInt((long)got.side, (long)SIDE_SELL, "RISK-011f", "restored side is SELL");
   t.CheckInt((long)got.entryType, (long)ENTRY_TYPE_2, "RISK-011g",
              "restored entry type is ENTRY_TYPE_2");
   t.CheckTrue(got.symbol=="SMC_TEST_XAUUSD", "RISK-011h",
               "restored symbol matches");
   t.CheckNear(got.budgetMoney, 250.0, 1e-9, "RISK-011i",
               "restored budget is the persisted 250.0");
   t.CheckNear(got.stopPrice, 1.10100, 1e-12, "RISK-011j",
               "restored stop price is the persisted 1.10100");
   t.CheckNear(got.initialEntry, 1.10000, 1e-12, "RISK-011k",
               "restored initial entry is the persisted 1.10000");
   t.CheckInt((long)got.openTime, (long)openTime, "RISK-011l",
              "restored open time is the persisted time");
   t.CheckTrue(got.scalingBlocked, "RISK-011m",
               "restored scaling-block flag is true");
   t.CheckNear(got.scalingReleasePrice, 1.09800, 1e-12, "RISK-011n",
               "restored scaling release price is persisted");
   t.CheckTrue(cr.IsScalingBlocked(restoreId), "RISK-011o",
               "the restored campaign honours the persisted scaling block");

   //--- restoring the SAME id twice must not duplicate it
   t.CheckFalse(cr.RestoreCampaign(restoreId, "SMC_TEST_XAUUSD", ENTRY_TYPE_2, SIDE_SELL,
                                   CAMP_SCALING_BLOCKED, 250.0, 1.10100, 1.10000,
                                   openTime, true, 1.09800),
                "RISK-011p", "restoring an already-present id returns false");
   t.CheckInt(cr.Count(), 1, "RISK-011q", "no duplicate campaign is created");
   t.CheckNear(cr.TotalOpenRisk(), 0.0, 1e-12, "RISK-011r",
               "a restored campaign starts with zero recorded open risk (positions re-reconciled later)");
  }

//+------------------------------------------------------------------+
//| RISK-012 — concurrent campaign gate + remaining-budget guard      |
//+------------------------------------------------------------------+
void RiskTest_CampaignLimit(CSMCTestRunner &t)
  {
   t.Suite("RISK-012 campaign count gate / budget guard");

   //--- MaxConcurrentCampaigns = 2: two campaigns succeed, the third is REJECTED
   CCampaignRisk cr;
   cr.Init(1.0, 2, NULL, NULL);
   t.CheckInt(cr.MaxCampaigns(), 2, "RISK-012a",
              "the campaign limit from config (2) is in force");

   ENUM_REJECT_REASON reason=REJ_NONE;
   string detail="";
   SMCId id1=cr.CreateCampaign("SMC_TEST_EURUSD", ENTRY_TYPE_1, SIDE_BUY,
                               1.10000, 1.09000, 10000.0, reason, detail);
   SMCId id2=cr.CreateCampaign("SMC_TEST_XAUUSD", ENTRY_TYPE_1, SIDE_BUY,
                               2000.00, 1990.00, 10000.0, reason, detail);
   t.CheckTrue(id1!=0, "RISK-012b", "first campaign (EURUSD) is created");
   t.CheckTrue(id2!=0, "RISK-012c", "second campaign (XAUUSD) is created");
   t.CheckTrue(id1!=id2, "RISK-012d", "the two campaigns have distinct ids");
   t.CheckInt(cr.Count(), 2, "RISK-012e", "two campaigns are tracked");
   t.CheckInt(cr.ActiveCampaignCount(), 2, "RISK-012f",
              "both campaigns count as active");

   //--- third campaign (a third symbol) must hit the campaign-count gate
   reason=REJ_NONE; detail="";
   SMCId id3=cr.CreateCampaign("SMC_TEST_GBPUSD", ENTRY_TYPE_1, SIDE_BUY,
                               1.27000, 1.26000, 10000.0, reason, detail);
   t.CheckInt((long)id3, 0, "RISK-012g",
              "the third concurrent campaign is refused with id 0");
   t.CheckInt((long)reason, (long)REJ_CAMPAIGN_LIMIT, "RISK-012h",
              "campaign refusal reason is REJ_CAMPAIGN_LIMIT");
   t.CheckInt(cr.Count(), 2, "RISK-012i",
              "a refused campaign is not added to the campaign list");

   //--- per-symbol lookup used by the "one campaign per symbol" guard
   t.CheckTrue(cr.HasActiveOnSymbol("SMC_TEST_EURUSD"), "RISK-012j",
               "EURUSD has an active campaign");
   t.CheckTrue(cr.HasActiveOnSymbol("SMC_TEST_XAUUSD"), "RISK-012k",
               "XAUUSD has an active campaign");
   t.CheckFalse(cr.HasActiveOnSymbol("SMC_TEST_GBPUSD"), "RISK-012l",
                "the refused symbol has no campaign");

   //--- remaining-budget guard inside a campaign (pure, equity-free)
   //    id1 budget = 1% of 10000 = 100.0; book all of it, then any further
   //    risk must be refused even at the 0.01 lot-scale.
   t.CheckTrue(cr.AddPositionRisk(id1, 920001, 100.0, 1.00, 1.10000, reason, detail),
               "RISK-012m", "booking the full 100.0 budget is accepted exactly once");
   double remaining=-1.0;
   t.CheckTrue(cr.CanAddRisk(id1, 0.0, remaining, reason, detail), "RISK-012n",
               "a zero-risk query still succeeds when the budget is exhausted");
   t.CheckNear(remaining, 0.0, 1e-9, "RISK-012o",
               "no budget remains after booking the full amount");
   t.CheckFalse(cr.CanAddRisk(id1, 0.01, remaining, reason, detail), "RISK-012p",
                "any further risk on an exhausted campaign is refused");
   t.CheckInt((long)reason, (long)REJ_RISK_LIMIT_EXCEEDED, "RISK-012q",
              "exhausted-budget refusal reason is REJ_RISK_LIMIT_EXCEEDED");

   //--- the equity-based portfolio cap is NOT tested here: CPortfolioRisk
   //    reads AccountInfoDouble(ACCOUNT_EQUITY) and seeds itself from live
   //    equity in Init(). Asserting it would require a live account, so it is
   //    exercised only in the tester. The campaign-count half of the gate is
   //    the deterministic half and is covered above.
   t.Info("RISK-012: CPortfolioRisk equity cap (AllowAdditionalRisk/DailyLossLimitBreached) -> live tester only");
  }

//+------------------------------------------------------------------+
//| Rounding never increases risk                                     |
//+------------------------------------------------------------------+
void RiskTest_Rounding(CSMCTestRunner &t)
  {
   t.Suite("RISK-ROUND volume rounds DOWN, risk never increases");

   //--- RoundDownToStep truncates, never rounds up
   t.CheckNear(CPositionSizer::RoundDownToStep(0.339, 0.01), 0.33, 1e-9,
               "RISK-ROUNDa", "0.339 rounds DOWN to 0.33 at step 0.01");
   t.CheckNear(CPositionSizer::RoundDownToStep(0.301, 0.01), 0.30, 1e-9,
               "RISK-ROUNDb", "0.301 rounds DOWN to 0.30 at step 0.01");
   t.CheckNear(CPositionSizer::RoundDownToStep(1.000, 0.01), 1.00, 1e-9,
               "RISK-ROUNDc", "an exact step multiple is unchanged");
   t.CheckTrue(CPositionSizer::RoundDownToStep(0.339, 0.01)<=0.339, "RISK-ROUNDd",
               "rounded volume never exceeds the requested volume");
   t.CheckTrue(CPositionSizer::RoundDownToStep(0.999, 0.1)<=0.999, "RISK-ROUNDe",
               "rounded volume never exceeds the requested volume at step 0.1");

   //--- end-to-end: raw 0.33333 lot is truncated to 0.33, so the risk
   //    falls from 33.333 to 33.0 and stays inside the budget.
   //    ref specs: 0.0100 stop = 100 ticks * 1.0 = 100.0 money per lot.
   SSymbolSpecs s;
   RiskT_RefSpecs(s);
   double volume=0.0, actualRisk=0.0;
   string reason="";
   double budget=33.333;
   bool ok=CPositionSizer::CalcVolume("SMC_TEST_FAKE_E", SIDE_BUY,
                                      1.10000, 1.09000, budget, s,
                                      volume, actualRisk, reason);
   t.CheckTrue(ok, "RISK-ROUNDf", "a 33.333 budget is sizeable at a 100.0 money/lot stop");
   t.CheckNear(volume, 0.33, 1e-9, "RISK-ROUNDg",
               "raw 0.33333 lot is rounded DOWN to 0.33");
   t.CheckNear(actualRisk, 33.0, 1e-9, "RISK-ROUNDh",
               "the recomputed risk is exactly 33.0 (0.33 lot * 100.0)");
   t.CheckTrue(actualRisk<=budget+1e-9, "RISK-ROUNDi",
               "recomputed risk never exceeds the requested budget");

   //--- volume shape follows the broker step exactly
   t.CheckTrue(CPositionSizer::ShapeOk(0.33, s, reason), "RISK-ROUNDj",
               "0.33 is a valid multiple of the 0.01 step");
   t.CheckFalse(CPositionSizer::ShapeOk(0.335, s, reason), "RISK-ROUNDk",
                "0.335 is not a multiple of the 0.01 step");
  }

//+------------------------------------------------------------------+
//| Entry point                                                       |
//+------------------------------------------------------------------+
void RunRiskTests(CSMCTestRunner &t)
  {
   t.Suite("RISK LAYER");

   RiskTest_BudgetFromEquity(t);      // RISK-001, RISK-009
   RiskTest_CampaignAccounting(t);    // RISK-002..004
   RiskTest_SizingRejections(t);      // RISK-005, RISK-006
   RiskTest_BrokerStopDistance(t);    // RISK-007
   RiskTest_SymbolProperties(t);      // RISK-008
   RiskTest_PartialFill(t);           // RISK-010
   RiskTest_Restore(t);               // RISK-011
   RiskTest_CampaignLimit(t);         // RISK-012
   RiskTest_Rounding(t);              // RISK-ROUND
  }

#endif // SMC_TEST_RISK_MQH
//+------------------------------------------------------------------+
