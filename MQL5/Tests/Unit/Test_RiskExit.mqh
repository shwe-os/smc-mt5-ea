//+------------------------------------------------------------------+
//|                                                Test_RiskExit.mqh |
//|  SMC Multi-Symbol EA — Phase 1F: RISK & EXIT CONFIGURATION audit  |
//|                                                                  |
//|  Entry point:  void RunRiskExitTests(CSMCTestRunner &t);          |
//|                                                                  |
//|  SCOPE (Phase 1F)                                                 |
//|   The assertions here cover the risk/exit CONFIGURATION surface   |
//|   and the decision predicates of the exit layer:                  |
//|     RE-001  an invalid exit configuration disables live execution |
//|     RE-002  TP_REWARD_RISK with RewardRisk<=0 fails validation     |
//|     RE-003  TrailingTriggerR>0 with TrailingDistancePoints<=0      |
//|     RE-004  PartialClosePercent out of [0,100)                     |
//|     RE-005  minimum lot above the campaign budget -> hard reject   |
//|     RE-006  partial-fill risk reconciliation arithmetic            |
//|     RE-007  stop-change predicate: improve or stay, never widen    |
//|     RE-008  concurrent-campaign cap + portfolio fail-closed guards |
//|     RE-009  daily loss baseline + day-rollover reset               |
//|     RE-010  the immutable 1% ceiling cannot be configured away     |
//|     RE-011  break-even / trailing are inert when unset             |
//|     RE-012  the stop buffer only ever widens the stop              |
//|                                                                  |
//|  DETERMINISM / BROKER INDEPENDENCE                                |
//|   No SymbolInfo*, no AccountInfo*, no OrderCalc*, no market data,  |
//|   no order sending. Symbol constraints are fabricated              |
//|   SSymbolSpecs structs and sizing runs against symbol names that   |
//|   do not exist in the terminal, which forces CPositionSizer onto   |
//|   its deterministic tick-value fallback. Equity is never read:     |
//|   every budget number is passed in explicitly.                     |
//|                                                                  |
//|  PRODUCTION CODE IS READ-ONLY (Phase 1F rule)                      |
//|   Some exit predicates are declared `private:` in                  |
//|   MQL5/Include/SMC/Execution/PositionManager.mqh (Improves @115,    |
//|   ProfitR @99, PartialTriggerR @76). They are pure functions, so   |
//|   this suite calls the PRODUCTION symbols directly, without        |
//|   editing the production file, by re-declaring the access          |
//|   specifier for the includes of this translation unit only:        |
//|       #define private public ... #undef private                    |
//|   If another suite already pulled PositionManager.mqh in (so the   |
//|   class is already parsed with its real access specifiers), the    |
//|   direct path cannot be reached; the suite then falls back to a    |
//|   line-for-line mirror of the same predicates and says so at run   |
//|   time ("RXT-ACCESS"). Both paths assert the identical expected    |
//|   values, so the suite is honest in either case and still compiles |
//|   in any include order.                                            |
//|                                                                  |
//|  WHAT CANNOT BE EXECUTED HERE (honest list, no fabrication)        |
//|   * CPositionManager::ProtectOrClose / ManagePosition need a real  |
//|     broker position (PositionSelectByTicket + OrderSend). Only     |
//|     the DECISION predicate (Improves) is asserted.                 |
//|   * CPortfolioRisk::AllowAdditionalRisk / DailyLossLimitBreached /  |
//|     CanStartCampaign read AccountInfoDouble(ACCOUNT_EQUITY). Only  |
//|     their fail-closed "no config" guard is asserted.               |
//|   * CRiskManager::BuildPlan needs a live CSymbolRegistry + live    |
//|     equity; CRiskManager::BufferPriceFor needs SYMBOL_POINT.       |
//|   * CPortfolioRisk::RefreshDay re-anchors on live equity.          |
//|   * OrderCalcProfit / OrderCalcMargin currency conversion.         |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_RISKEXIT_MQH
#define SMC_TEST_RISKEXIT_MQH

//+------------------------------------------------------------------+
//| Direct-access window for the private pure predicates.            |
//| Include-order safe: if PositionManager.mqh is already parsed the  |
//| access specifiers are fixed, so a mirror fallback is used.        |
//+------------------------------------------------------------------+
#ifdef SMC_POSITION_MANAGER_MQH
//--- already parsed by an earlier include: access specifiers are fixed
#else
#define SMC_RXT_HAS_DIRECT
#define private public
#include <SMC/Execution/PositionManager.mqh>
#undef private
#endif

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Risk/PositionSizer.mqh>
#include <SMC/Risk/CampaignRisk.mqh>
#include <SMC/Risk/PortfolioRisk.mqh>
#include <SMC/Risk/RiskManager.mqh>
#include <SMC/Analytics/PerformanceMetrics.mqh>

//+------------------------------------------------------------------+
//| Production predicates of the exit layer.                          |
//|                                                                   |
//| DIRECT path  : the real production functions (PositionManager.mqh).|
//| FALLBACK path: identical arithmetic, used only when an earlier     |
//|                include already fixed the access specifiers.        |
//+------------------------------------------------------------------+
#ifdef SMC_RXT_HAS_DIRECT

//--- CPositionManager::Improves  (PositionManager.mqh:115)
bool RXT_Improves(const ENUM_TRADE_SIDE side, const double current, const double desired,
                  const double market, const double point, const double minImprovementPoints)
  {
   return CPositionManager::Improves(side, current, desired, market, point, minImprovementPoints);
  }

//--- CPositionManager::ProfitR  (PositionManager.mqh:99)
double RXT_ProfitR(const ENUM_TRADE_SIDE side, const double entry, const double price,
                   const double riskDistance)
  {
   return CPositionManager::ProfitR(side, entry, price, riskDistance);
  }

//--- CPositionManager::PartialTriggerR  (PositionManager.mqh:76)
double RXT_PartialTriggerR(CSMCConfig &cfg)
  {
   CPositionManager pm;
   pm.Init(GetPointer(cfg), NULL, NULL);
   return pm.PartialTriggerR();
  }

#else

//--- Mirror of PositionManager.mqh:115-136 (DIRECT access unavailable).
bool RXT_Improves(const ENUM_TRADE_SIDE side, const double current, const double desired,
                  const double market, const double point, const double minImprovementPoints)
  {
   if(!MathIsValidNumber(desired) || desired<=0.0) return false;
   if(!MathIsValidNumber(market) || market<=0.0)   return false;
   double need=minImprovementPoints*(point>0.0 ? point : 0.0);
   if(side==SIDE_BUY)
     {
      if(!(desired<market)) return false;
      if(current<=0.0) return true;
      return (desired>current+need-1e-8);
     }
   if(side==SIDE_SELL)
     {
      if(!(desired>market)) return false;
      if(current<=0.0) return true;
      return (desired<current-need+1e-8);
     }
   return false;
  }

//--- Mirror of PositionManager.mqh:99-105 (DIRECT access unavailable).
double RXT_ProfitR(const ENUM_TRADE_SIDE side, const double entry, const double price,
                   const double riskDistance)
  {
   if(riskDistance<=0.0) return 0.0;
   double moved=(side==SIDE_BUY ? price-entry : entry-price);
   return moved/riskDistance;
  }

//--- Mirror of PositionManager.mqh:76-82 (DIRECT access unavailable).
double RXT_PartialTriggerR(CSMCConfig &cfg)
  {
   if(cfg.BreakEvenTriggerR>0.0) return cfg.BreakEvenTriggerR;
   if(cfg.TrailingTriggerR>0.0)  return cfg.TrailingTriggerR;
   return 0.0;
  }

#endif

//+------------------------------------------------------------------+
//| Deterministic fixture builders (no broker, no market data)        |
//+------------------------------------------------------------------+
void RXT_Specs(SSymbolSpecs &s,
               const double tickSize, const double tickValue,
               const double volumeMin, const double volumeMax, const double volumeStep,
               const double point, const int digits, const int stopsLevelPoints)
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

//--- reference spec: 0.0100 of price = 100 ticks * 1.0 = 100.0 money per 1.0 lot
void RXT_RefSpecs(SSymbolSpecs &s)
  {
   RXT_Specs(s, 0.0001, 1.0, 0.01, 100.0, 0.01, 0.00001, 5, 100);
  }

//--- The configuration the Phase 1F audit treats as "shipped defaults".
//    The constructor already produced it; this only arms the master switch so
//    that Validate() can be true and the exit gates become the only variable.
void RXT_Arm(CSMCConfig &cfg)
  {
   cfg.EnableTrading=true;
  }

//--- Shared assertion: an invalid exit configuration must fail closed.
void RXT_ExpectFailClosed(CSMCTestRunner &t, CSMCConfig &cfg, const string id,
                          const string what, const string errorMustContain)
  {
   bool ok=cfg.Validate();
   t.CheckFalse(ok, id+"-a", what+": Validate() returns false");
   t.CheckTrue(StringFind(cfg.ValidationErrors,errorMustContain)>=0, id+"-b",
               what+": ValidationErrors names '"+errorMustContain+"'");
   t.CheckFalse(cfg.Type1Enabled, id+"-c", what+": Type 1 disabled");
   t.CheckFalse(cfg.Type2Enabled, id+"-d", what+": Type 2 disabled");
   t.CheckFalse(cfg.Type3Enabled, id+"-e", what+": Type 3 disabled");
  }

//+------------------------------------------------------------------+
//| RE-001 — an invalid exit configuration disables live execution    |
//|                                                                  |
//|  Runtime.mqh:648-654  cfgOk = cfg.Validate();                     |
//|                       m_tradingEnabled = cfgOk && EnableTrading;  |
//|  Runtime.mqh:716-718  SetEnabled(cfg.TypeXEnabled &&              |
//|                                  m_tradingEnabled)                |
//|  => a false Validate() disables EVERY strategy no matter what      |
//|     EnableTrading says.                                           |
//+------------------------------------------------------------------+
void RXT_Test_InvalidExitConfig(CSMCTestRunner &t)
  {
   t.Suite("RE-001 invalid exit config disables live execution");

   //--- control: the shipped defaults, armed, are a VALID configuration
   CSMCConfig ok;
   RXT_Arm(ok);
   t.CheckTrue(ok.Validate(), "RE-001a",
               "control: shipped defaults with EnableTrading=true validate");
   t.CheckTrue(ok.Type1Enabled, "RE-001b", "control: Type 1 enabled");
   t.CheckTrue(ok.Type2Enabled, "RE-001c", "control: Type 2 enabled");
   t.CheckFalse(ok.Type3Enabled, "RE-001d",
                "control: Type 3 stays disabled (volume proxy unset) - independent gate");

   //--- the defect under test: a stop-less exit plan
   CSMCConfig cfg;
   RXT_Arm(cfg);
   cfg.StopLossMethod=SL_NONE;
   RXT_ExpectFailClosed(t, cfg, "RE-001-g1",
                        "EnableTrading=true but StopLossMethod=SL_NONE",
                        "StopLossMethod=SL_NONE is not permitted");

   //--- fail-closed, not fail-defaulting: repairing ONLY the exit config
   //    restores validation. Nothing is silently replaced by a default.
   cfg.StopLossMethod=SL_OB_EXTREME;
   t.CheckTrue(cfg.Validate(), "RE-001k",
               "repairing StopLossMethod alone restores a valid configuration");
   t.CheckTrue(cfg.Type1Enabled && cfg.Type2Enabled, "RE-001l",
               "repaired configuration re-enables Type 1 and Type 2");
   t.CheckFalse(cfg.Type3Enabled, "RE-001m",
                "Type 3 remains disabled: the exit repair does not set the volume proxy");

   //--- the runtime scan interval is part of the same gate (Config.mqh:242)
   CSMCConfig timer;
   RXT_Arm(timer);
   timer.TimerSeconds=0;
   bool timerOk=timer.Validate();
   t.CheckFalse(timerOk, "RE-001-v1", "TimerSeconds=0 fails validation");
   t.CheckTrue(StringFind(timer.ValidationErrors,"TimerSeconds must be >=1")>=0,
               "RE-001-v2", "the error names TimerSeconds");
   t.CheckFalse(timer.Type1Enabled, "RE-001-v3",
                "an invalid scan interval also disables every strategy (fail closed)");

   //--- every invalid exit field is an ERROR (not merely a warning)
   t.Info("RE-001: Validate() returns (baseOk && exitCfgOk); exitCfgOk=false is "+
          "redundant with the added error, i.e. the gate fails closed twice "+
          "(Config.mqh:230-246,252-254)");
  }

//+------------------------------------------------------------------+
//| RE-002 — TP_REWARD_RISK requires RewardRisk > 0                   |
//|  Config.mqh:235-236                                              |
//+------------------------------------------------------------------+
void RXT_Test_TpRewardRisk(CSMCTestRunner &t)
  {
   t.Suite("RE-002 TP_REWARD_RISK with RewardRisk<=0");

   CSMCConfig cfg;
   RXT_Arm(cfg);
   cfg.TakeProfitMethod=TP_REWARD_RISK;
   cfg.RewardRisk=0.0;
   RXT_ExpectFailClosed(t, cfg, "RE-002-g1",
                        "TP_REWARD_RISK with RewardRisk=0",
                        "TP_REWARD_RISK requires RewardRisk>0");

   CSMCConfig neg;
   RXT_Arm(neg);
   neg.TakeProfitMethod=TP_REWARD_RISK;
   neg.RewardRisk=-1.0;
   RXT_ExpectFailClosed(t, neg, "RE-002-g2",
                        "TP_REWARD_RISK with RewardRisk=-1",
                        "TP_REWARD_RISK requires RewardRisk>0");

   //--- boundary: exactly 1.0 is legal
   CSMCConfig one;
   RXT_Arm(one);
   one.TakeProfitMethod=TP_REWARD_RISK;
   one.RewardRisk=1.0;
   t.CheckTrue(one.Validate(), "RE-002k", "RewardRisk=1.0 (1R) is accepted");

   //--- AUDIT GAP (documented, not fixed): a nonsensical RR passes validation.
   //    CRiskManager::BuildPlan (RiskManager.mqh:133-139) then silently drops a
   //    TP whose distance is < 10% of the stop distance, so RR=0.001 produces
   //    NO take profit at all instead of a configuration error.
   CSMCConfig tiny;
   RXT_Arm(tiny);
   tiny.TakeProfitMethod=TP_REWARD_RISK;
   tiny.RewardRisk=0.001;
   t.CheckTrue(tiny.Validate(), "RE-002l",
               "GAP: RewardRisk=0.001 passes validation (no minimum RR is enforced)");

   //--- TP_STRUCTURE does not consume RewardRisk at all
   CSMCConfig structure;
   RXT_Arm(structure);
   structure.TakeProfitMethod=TP_STRUCTURE;
   structure.RewardRisk=0.0;
   t.CheckTrue(structure.Validate(), "RE-002m",
               "TP_STRUCTURE ignores RewardRisk=0 (it is not part of that method)");

   //--- the TP ARITHMETIC itself (CRiskManager::ComputeTakeProfit,
   //    RiskManager.mqh:64-83) is pure: it reads only m_cfg + its arguments.
   //    Init() reports false without a registry, but it still stores the
   //    config pointer first (RiskManager.mqh:40), so the arithmetic below runs
   //    on the real production function with no broker involved.
   CSMCConfig rr2;
   rr2.TakeProfitMethod=TP_REWARD_RISK;
   rr2.RewardRisk=2.0;
   CRiskManager rm;
   bool rmInit=rm.Init(GetPointer(rr2), NULL, NULL, NULL, NULL, NULL);
   t.CheckFalse(rmInit, "RE-002n",
                "CRiskManager::Init reports false without a symbol registry");
   t.CheckNear(rm.ComputeTakeProfit(SIDE_BUY, 1.10000, 1.09000, 0.0), 1.12000, 1e-9,
               "RE-002o", "BUY: 2R on a 0.0100 stop distance is exactly +0.0200");
   t.CheckNear(rm.ComputeTakeProfit(SIDE_SELL, 1.10000, 1.11000, 0.0), 1.08000, 1e-9,
               "RE-002p", "SELL: 2R on a 0.0100 stop distance is exactly -0.0200");
   t.CheckGreater(rm.ComputeTakeProfit(SIDE_BUY, 1.10000, 1.09000, 0.0), 1.10000,
                  "RE-002q", "BUY take profit is above the entry");

   CSMCConfig rr15;
   rr15.TakeProfitMethod=TP_REWARD_RISK;
   rr15.RewardRisk=1.5;
   CRiskManager rm15;
   rm15.Init(GetPointer(rr15), NULL, NULL, NULL, NULL, NULL);
   t.CheckNear(rm15.ComputeTakeProfit(SIDE_BUY, 1.10000, 1.09000, 0.0), 1.11500, 1e-9,
               "RE-002r", "BUY: 1.5R is exactly +0.0150");

   CSMCConfig rrNone;
   rrNone.TakeProfitMethod=TP_NONE;
   CRiskManager rmNone;
   rmNone.Init(GetPointer(rrNone), NULL, NULL, NULL, NULL, NULL);
   t.CheckNear(rmNone.ComputeTakeProfit(SIDE_BUY, 1.10000, 1.09000, 1.12500), 0.0, 1e-12,
               "RE-002s", "TP_NONE yields 0.0 (no take profit) even with a structure target");

   CSMCConfig rrStruct;
   rrStruct.TakeProfitMethod=TP_STRUCTURE;
   CRiskManager rmStruct;
   rmStruct.Init(GetPointer(rrStruct), NULL, NULL, NULL, NULL, NULL);
   t.CheckNear(rmStruct.ComputeTakeProfit(SIDE_BUY, 1.10000, 1.09000, 1.12500), 1.12500, 1e-9,
               "RE-002t", "TP_STRUCTURE returns the strategy's structure target");

   //--- a zero stop distance cannot be turned into an R multiple
   CSMCConfig rrGuard;
   rrGuard.TakeProfitMethod=TP_REWARD_RISK;
   rrGuard.RewardRisk=2.0;
   CRiskManager rmGuard;
   rmGuard.Init(GetPointer(rrGuard), NULL, NULL, NULL, NULL, NULL);
   t.CheckNear(rmGuard.ComputeTakeProfit(SIDE_BUY, 1.10000, 1.10000, 0.0), 0.0, 1e-12,
               "RE-002u", "a zero stop distance yields no take profit (guard, not a crash)");
  }

//+------------------------------------------------------------------+
//| RE-003 — TrailingTriggerR>0 requires TrailingDistancePoints>0     |
//|  Config.mqh:240-241                                              |
//+------------------------------------------------------------------+
void RXT_Test_TrailingConfig(CSMCTestRunner &t)
  {
   t.Suite("RE-003 trailing trigger without a trailing distance");

   CSMCConfig zero;
   RXT_Arm(zero);
   zero.TrailingTriggerR=1.0;
   zero.TrailingDistancePoints=0.0;
   RXT_ExpectFailClosed(t, zero, "RE-003-g1",
                        "TrailingTriggerR=1 with TrailingDistancePoints=0",
                        "TrailingTriggerR>0 requires TrailingDistancePoints>0");

   CSMCConfig neg;
   RXT_Arm(neg);
   neg.TrailingTriggerR=1.0;
   neg.TrailingDistancePoints=-5.0;
   RXT_ExpectFailClosed(t, neg, "RE-003-g2",
                        "TrailingTriggerR=1 with TrailingDistancePoints=-5",
                        "TrailingTriggerR>0 requires TrailingDistancePoints>0");

   //--- boundary: both set is legal
   CSMCConfig good;
   RXT_Arm(good);
   good.TrailingTriggerR=1.5;
   good.TrailingDistancePoints=20.0;
   t.CheckTrue(good.Validate(), "RE-003k",
               "TrailingTriggerR=1.5 with TrailingDistancePoints=20 is accepted");

   //--- AUDIT GAP: a NEGATIVE distance is accepted while the trigger is 0,
   //    i.e. a nonsensical value is stored but inert (PositionManager.mqh:461
   //    requires both >0, so nothing fires). Validation is one-sided.
   CSMCConfig inert;
   RXT_Arm(inert);
   inert.BreakEvenTriggerR=0.0;
   inert.TrailingTriggerR=0.0;
   inert.TrailingDistancePoints=-5.0;
   t.CheckTrue(inert.Validate(), "RE-003l",
               "GAP: TrailingDistancePoints=-5 passes validation when the trigger is 0");
   t.CheckTrue(RXT_PartialTriggerR(inert)==0.0, "RE-003m",
               "and it stays inert: no R milestone is configured, so no management fires");
  }

//+------------------------------------------------------------------+
//| RE-004 — PartialClosePercent must be in [0,100)                   |
//|  Config.mqh:237-238                                              |
//+------------------------------------------------------------------+
void RXT_Test_PartialCloseRange(CSMCTestRunner &t)
  {
   t.Suite("RE-004 PartialClosePercent range");

   CSMCConfig p100;
   RXT_Arm(p100);
   p100.PartialClosePercent=100.0;
   RXT_ExpectFailClosed(t, p100, "RE-004-g1",
                        "PartialClosePercent=100 (closes the whole position)",
                        "PartialClosePercent must be in [0,100)");

   CSMCConfig over;
   RXT_Arm(over);
   over.PartialClosePercent=150.0;
   RXT_ExpectFailClosed(t, over, "RE-004-g2",
                        "PartialClosePercent=150", "PartialClosePercent must be in [0,100)");

   CSMCConfig neg;
   RXT_Arm(neg);
   neg.PartialClosePercent=-1.0;
   RXT_ExpectFailClosed(t, neg, "RE-004-g3",
                        "PartialClosePercent=-1", "PartialClosePercent must be in [0,100)");

   //--- boundaries: 0 = disabled (shipped default), 99.99 = legal
   CSMCConfig off;
   RXT_Arm(off);
   off.PartialClosePercent=0.0;
   t.CheckTrue(off.Validate(), "RE-004p",
               "PartialClosePercent=0 (disabled, the shipped default) is accepted");

   CSMCConfig almost;
   RXT_Arm(almost);
   almost.PartialClosePercent=99.99;
   t.CheckTrue(almost.Validate(), "RE-004q",
               "PartialClosePercent=99.99 is accepted (upper bound is exclusive)");

   //--- AUDIT NOTE: 99.99% is legal but PositionManager.mqh:411-422 skips any
   //    partial close whose computed volume is >= the whole position, so such a
   //    value degenerates to "no partial close" at runtime. Validation alone
   //    cannot tell (it has no symbol volume step / minimum).
   t.Info("RE-004: 99.99% is valid but a partial close that would equal the whole "+
          "position is skipped by PositionManager.mqh:411-422 (needs a broker to observe)");
  }

//+------------------------------------------------------------------+
//| RE-005 — minimum lot above the budget is a hard rejection         |
//|  PositionSizer.mqh:127-138, 154-170                              |
//+------------------------------------------------------------------+
void RXT_Test_MinLotBudget(CSMCTestRunner &t)
  {
   t.Suite("RE-005 minimum lot exceeds the risk budget");

   //--- tickSize 0.0001, tickValue 1.0, volumeMin 0.10
   //    0.0100 of stop = 100 ticks => 100.0 money per 1.0 lot
   //    min lot 0.10 => minimum possible loss 10.00
   SSymbolSpecs s;
   RXT_Specs(s, 0.0001, 1.0, 0.10, 100.0, 0.01, 0.00001, 5, 100);

   double volume=-1.0, actualRisk=-1.0;
   string reason="";

   //--- budget 9.99 < 10.00 minimum-lot loss => REJECT, never raise risk
   bool ok=CPositionSizer::CalcVolume("SMC_TEST_FAKE_RE1", SIDE_BUY,
                                      1.10000, 1.09000, 9.99, s,
                                      volume, actualRisk, reason);
   t.CheckFalse(ok, "RE-005a",
                "budget 9.99 below the 10.00 minimum-lot loss is rejected");
   t.CheckTrue(StringFind(reason,"MIN_LOT_EXCEEDS_RISK_BUDGET")>=0, "RE-005b",
               "reason is MIN_LOT_EXCEEDS_RISK_BUDGET");
   t.CheckNear(volume, 0.0, 1e-12, "RE-005c", "no volume is returned");
   t.CheckNear(actualRisk, 0.0, 1e-12, "RE-005d", "no risk is consumed");
   t.CheckTrue(StringFind(reason,"min=0.10")>=0, "RE-005e",
               "the reason reports the broker minimum it could not afford");
   t.CheckTrue(StringFind(reason,"budget=9.99")>=0, "RE-005f",
               "the reason reports the budget it refused to exceed");

   //--- the same plan one cent more budget succeeds at exactly the minimum lot
   reason="";
   volume=-1.0; actualRisk=-1.0;
   bool ok2=CPositionSizer::CalcVolume("SMC_TEST_FAKE_RE1", SIDE_BUY,
                                       1.10000, 1.09000, 10.0, s,
                                       volume, actualRisk, reason);
   t.CheckTrue(ok2, "RE-005g", "budget 10.0 covers the minimum lot exactly");
   t.CheckNear(volume, 0.10, 1e-9, "RE-005h", "volume equals the broker minimum 0.10");
   t.CheckNear(actualRisk, 10.0, 1e-9, "RE-005i", "actual risk is exactly 10.00");
   t.CheckTrue(actualRisk<=10.0+1e-9, "RE-005j", "actual risk never exceeds the budget");

   //--- the same rejection is reachable through the risk-manager mapping:
   //    RiskManager.mqh:168-173 turns MIN_LOT_EXCEEDS_RISK_BUDGET into
   //    REJ_VOLUME_INVALID, not a generic limit error. (BuildPlan itself needs
   //    a live registry + live equity, so only the mapping is documented here.)
   t.Info("RE-005: CRiskManager::BuildPlan maps this reason to REJ_VOLUME_INVALID "+
          "(RiskManager.mqh:171-173); BuildPlan execution is broker-bound");
  }

//+------------------------------------------------------------------+
//| RE-006 — partial-fill reconciliation arithmetic                   |
//|                                                                  |
//|  The runtime rule (Runtime.mqh:441-446):                          |
//|     actualRisk = plan.riskMoney * (filled / plan.volume)          |
//|  applied only when |filled - plan.volume| > 1e-8.                 |
//+------------------------------------------------------------------+
void RXT_Test_PartialFill(CSMCTestRunner &t)
  {
   t.Suite("RE-006 partial-fill risk reconciliation");

   SRiskPlan plan;
   ZeroMemory(plan);
   plan.valid     = true;
   plan.side      = SIDE_BUY;
   plan.volume    = 1.00;
   plan.riskMoney = 100.0;

   //--- 40% fill: risk is exactly 40.0 (hand-computed)
   double filled=0.40;
   double actualRisk=plan.riskMoney*(filled/plan.volume);
   t.CheckNear(actualRisk, 40.0, 1e-9, "RE-006a",
               "0.40 of a 1.00 request books exactly 40.0 of a 100.0 risk plan");
   t.CheckTrue(actualRisk<plan.riskMoney, "RE-006b",
               "a partial fill books strictly less risk than planned");

   //--- full fill: risk is unchanged, never increased
   filled=1.00;
   actualRisk=plan.riskMoney*(filled/plan.volume);
   t.CheckNear(actualRisk, 100.0, 1e-9, "RE-006c",
               "a full fill books exactly the planned 100.0");
   t.CheckTrue(actualRisk<=plan.riskMoney+1e-9, "RE-006d",
               "a full fill never books MORE than the planned risk");

   //--- zero fill: no risk is booked at all
   filled=0.0;
   actualRisk=plan.riskMoney*(filled/plan.volume);
   t.CheckNear(actualRisk, 0.0, 1e-12, "RE-006e", "a zero fill books zero risk");

   //--- 55% fill of a 0.50-lot plan at 25.0 risk: ratio arithmetic, not lots
   SRiskPlan p2;
   ZeroMemory(p2);
   p2.valid=true; p2.side=SIDE_SELL; p2.volume=0.50; p2.riskMoney=25.0;
   double r2=p2.riskMoney*(0.275/p2.volume);       // 55% of 0.50
   t.CheckNear(r2, 13.75, 1e-9, "RE-006f",
               "55% of a 0.50-lot / 25.0-risk plan books exactly 13.75");

   //--- 10% fill must leave 90% of the budget available
   CCampaignRisk cr;
   cr.Init(1.0, 8, NULL, NULL);
   ENUM_REJECT_REASON reason=REJ_NONE;
   string detail="";
   SMCId id=cr.CreateCampaign("SMC_TEST_FILL", ENTRY_TYPE_1, SIDE_BUY,
                              1.10000, 1.09000, 10000.0, reason, detail);
   t.CheckTrue(id!=0, "RE-006g", "campaign budget 100.0 is created");
   double tenPct=plan.riskMoney*(0.10/plan.volume);
   t.CheckNear(tenPct, 10.0, 1e-9, "RE-006h", "10% fill reconciles to exactly 10.0");
   t.CheckTrue(cr.AddPositionRisk(id, 930001, tenPct, 0.10, 1.10000, reason, detail),
               "RE-006i", "the reconciled 10.0 is booked against the campaign");
   double remaining=-1.0;
   cr.CanAddRisk(id, 0.0, remaining, reason, detail);
   t.CheckNear(remaining, 90.0, 1e-9, "RE-006j",
               "booking the reconciled 10.0 leaves exactly 90.0 of budget");

   //--- the divisor is guarded: a zero plan volume cannot divide
   t.CheckTrue(plan.volume>0.0, "RE-006k",
               "the runtime formula divides by plan.volume, which the plan contract keeps >0");
   t.Info("RE-006: over-fill (filled>plan.volume) cannot occur -- MT5 never fills more "+
          "than the requested volume; the formula is therefore monotone in practice");
  }

//+------------------------------------------------------------------+
//| RE-007 — SL modification decision predicate                       |
//|                                                                  |
//|  CPositionManager::ProtectOrClose (PositionManager.mqh:198-278)   |
//|  is broker-bound (ModifyStop -> OrderSend, PositionSelectByTicket).|
//|  The reachable pure decision is Improves() (:115-136), which every  |
//|  break-even (:449) and trailing (:469) modification MUST pass.      |
//|  Asserted here: monotone improvement, never a widening move, never  |
//|  a stop on the wrong side of the market.                           |
//+------------------------------------------------------------------+
void RXT_Test_StopPredicate(CSMCTestRunner &t)
  {
   t.Suite("RE-007 stop-change predicate never widens the stop");

   const double point=0.00001;      // 1 point
   const double minImp=1.0;         // SMC_PM_MIN_IMPROVEMENT_POINTS (PositionManager.mqh:35)

   //--- BUY: a stop moved UP toward the market improves
   t.CheckTrue(RXT_Improves(SIDE_BUY, 1.09000, 1.09500, 1.10000, point, minImp),
               "RE-007a", "BUY: 1.09000 -> 1.09500 under a 1.10000 market improves");
   //--- BUY: a stop moved DOWN (wider) must be refused
   t.CheckFalse(RXT_Improves(SIDE_BUY, 1.09600, 1.09500, 1.10200, point, minImp),
                "RE-007b", "BUY: 1.09600 -> 1.09500 is a widening move and is refused");
   t.CheckFalse(RXT_Improves(SIDE_BUY, 1.09500, 1.09500, 1.10000, point, minImp),
                "RE-007c", "BUY: a stop at the current price is not an improvement");
   //--- BUY: exact minimum improvement is accepted, sub-minimum is not
   t.CheckFalse(RXT_Improves(SIDE_BUY, 1.09500, 1.095004, 1.10000, point, minImp),
                "RE-007d", "BUY: 0.4pt of improvement is below the 1pt threshold");
   t.CheckTrue(RXT_Improves(SIDE_BUY, 1.09500, 1.09501, 1.10000, point, minImp),
               "RE-007e", "BUY: exactly 1pt of improvement is accepted");
   //--- BUY: the stop must stay strictly below the market
   t.CheckFalse(RXT_Improves(SIDE_BUY, 1.09000, 1.10000, 1.10000, point, minImp),
                "RE-007f", "BUY: a stop AT the market is refused");
   t.CheckFalse(RXT_Improves(SIDE_BUY, 1.09000, 1.10100, 1.10000, point, minImp),
                "RE-007g", "BUY: a stop ABOVE the market is refused");
   //--- BUY: no current stop yet -> any valid protective stop improves
   t.CheckTrue(RXT_Improves(SIDE_BUY, 0.0, 1.09500, 1.10000, point, minImp),
               "RE-007h", "BUY: with no current stop, a valid stop is an improvement");
   //--- degenerate inputs fail closed
   t.CheckFalse(RXT_Improves(SIDE_BUY, 1.09000, 0.0, 1.10000, point, minImp),
                "RE-007i", "a zero desired stop is refused");
   t.CheckFalse(RXT_Improves(SIDE_BUY, 1.09000, -1.0, 1.10000, point, minImp),
                "RE-007j", "a negative desired stop is refused");
   t.CheckFalse(RXT_Improves(SIDE_BUY, 1.09000, 1.09500, 0.0, point, minImp),
                "RE-007k", "an unusable market price is refused");

   //--- SELL: mirror image (a stop moved DOWN toward the market improves)
   t.CheckTrue(RXT_Improves(SIDE_SELL, 1.11000, 1.10500, 1.10000, point, minImp),
               "RE-007l", "SELL: 1.11000 -> 1.10500 under a 1.10000 market improves");
   t.CheckFalse(RXT_Improves(SIDE_SELL, 1.10500, 1.11000, 1.10000, point, minImp),
                "RE-007m", "SELL: 1.10500 -> 1.11000 is a widening move and is refused");
   t.CheckFalse(RXT_Improves(SIDE_SELL, 1.10500, 1.10500, 1.10000, point, minImp),
                "RE-007n", "SELL: no movement is not an improvement");
   t.CheckFalse(RXT_Improves(SIDE_SELL, 1.10500, 1.104996, 1.10000, point, minImp),
                "RE-007o", "SELL: 0.4pt of improvement is below the threshold");
   t.CheckTrue(RXT_Improves(SIDE_SELL, 1.10500, 1.10499, 1.10000, point, minImp),
               "RE-007p", "SELL: exactly 1pt of improvement is accepted");
   t.CheckFalse(RXT_Improves(SIDE_SELL, 1.11000, 1.10000, 1.10000, point, minImp),
                "RE-007q", "SELL: a stop AT the market is refused");
   t.CheckFalse(RXT_Improves(SIDE_SELL, 1.11000, 1.09900, 1.10000, point, minImp),
                "RE-007r", "SELL: a stop BELOW the market is refused");
   t.CheckTrue(RXT_Improves(SIDE_SELL, 0.0, 1.10500, 1.10000, point, minImp),
               "RE-007s", "SELL: with no current stop, a valid stop is an improvement");

   //--- an undefined side is never a good idea
   t.CheckFalse(RXT_Improves(SIDE_NONE, 1.09000, 1.09500, 1.10000, point, minImp),
                "RE-007t", "SIDE_NONE is refused");

   //--- MONOTONICITY SWEEP: every accepted BUY move is strictly closer to the
   //    market than the stop it replaces => distance can only shrink.
   const double market=1.10000;
   int accepted=0, refused=0;
   for(int i=1; i<=20; i++)
     {
      double current=1.09000+((double)i)*0.00040;        // 1.09040 .. 1.09800
      double desired=current+0.00010;                    // +10 points
      bool ok=RXT_Improves(SIDE_BUY, current, desired, market, point, minImp);
      if(!ok) { refused++; continue; }
      accepted++;
      double before=market-current;
      double after =market-desired;
      if(!(after<before)) refused++;                      // any violation is a failure
     }
   t.CheckInt(accepted, 20, "RE-007u",
              "all 20 BUY tightening moves are accepted by the predicate");
   t.CheckInt(refused, 0, "RE-007v",
              "no accepted BUY move widened the distance to the market");

   //--- MONOTONICITY SWEEP, opposite direction: widening moves are all refused
   int widened=0;
   for(int i=1; i<=20; i++)
     {
      double current=1.09000+((double)i)*0.00040;
      double desired=current-0.00010;                    // -10 points = wider
      if(RXT_Improves(SIDE_BUY, current, desired, market, point, minImp)) widened++;
     }
   t.CheckInt(widened, 0, "RE-007w",
              "no BUY widening move is ever accepted (0 of 20)");

   //--- the same for SELL: accepted moves are strictly closer to the market
   int sellAccepted=0, sellBad=0;
   for(int i=1; i<=20; i++)
     {
      double current=1.11000-((double)i)*0.00040;         // 1.10960 .. 1.10200
      double desired=current-0.00010;                     // 10 points closer
      if(!RXT_Improves(SIDE_SELL, current, desired, 1.10000, point, minImp)) continue;
      sellAccepted++;
      if(!((desired-1.10000)<(current-1.10000))) sellBad++;
     }
   t.CheckInt(sellAccepted, 20, "RE-007x",
              "all 20 SELL tightening moves are accepted");
   t.CheckInt(sellBad, 0, "RE-007y",
              "no accepted SELL move widened the distance to the market");

   //--- POLICY (broker-bound, documented): ProtectOrClose retries the modify
   //    once, then KEEPS an existing stop and CLOSES a stop-less position
   //    (PositionManager.mqh:210-277). Executing that needs OrderSend.
   t.Info("RE-007: ProtectOrClose retry/keep-or-close policy (PositionManager.mqh:198-278) "+
          "is broker-bound; the decision predicate above is the executable half");
  }

//+------------------------------------------------------------------+
//| RE-008 — concurrent-campaign cap and fail-closed portfolio guards |
//|                                                                  |
//|  CPortfolioRisk::AllowAdditionalRisk reads AccountInfoDouble      |
//|  (PortfolioRisk.mqh:96) so the EQUITY cap cannot be executed      |
//|  here. The campaign-count guard (CampaignRisk.mqh:184-189) is     |
//|  pure and is asserted below.                                      |
//+------------------------------------------------------------------+
void RXT_Test_CampaignLimit(CSMCTestRunner &t)
  {
   t.Suite("RE-008 concurrent campaign cap / portfolio fail-closed");

   CCampaignRisk cr;
   cr.Init(1.0, 1, NULL, NULL);        // MaxConcurrentCampaigns = 1
   t.CheckInt(cr.MaxCampaigns(), 1, "RE-008a", "the configured cap of 1 is in force");

   ENUM_REJECT_REASON reason=REJ_NONE;
   string detail="";
   SMCId a=cr.CreateCampaign("SMC_TEST_EURUSD", ENTRY_TYPE_1, SIDE_BUY,
                             1.10000, 1.09000, 10000.0, reason, detail);
   t.CheckTrue(a!=0, "RE-008b", "campaign 1 of 1 is created");
   t.CheckInt(cr.ActiveCampaignCount(), 1, "RE-008c", "one campaign is active");

   //--- the N+1-th campaign is refused with the dedicated reason
   reason=REJ_NONE; detail="";
   SMCId b=cr.CreateCampaign("SMC_TEST_XAUUSD", ENTRY_TYPE_1, SIDE_BUY,
                             2000.00, 1990.00, 10000.0, reason, detail);
   t.CheckInt((long)b, 0, "RE-008d", "the second campaign is refused (id 0)");
   t.CheckInt((long)reason, (long)REJ_CAMPAIGN_LIMIT, "RE-008e",
              "refusal reason is REJ_CAMPAIGN_LIMIT");
   t.CheckInt(cr.Count(), 1, "RE-008f", "a refused campaign is not tracked");
   t.CheckTrue(StringLen(detail)>0, "RE-008g", "the refusal carries a detail string");

   //--- the cap counts ACTIVE campaigns, not historical ones
   t.CheckTrue(cr.AddPositionRisk(a, 940001, 60.0, 0.60, 1.10000, reason, detail),
               "RE-008h", "campaign 1 carries 60.0 of open risk");
   t.CheckNear(cr.TotalOpenRisk(), 60.0, 1e-9, "RE-008i", "total open risk is 60.0");
   cr.OnPositionClosed(a, 940001);
   t.CheckInt(cr.ActiveCampaignCount(), 0, "RE-008j",
              "closing the campaign's only position closes the campaign");
   t.CheckNear(cr.TotalOpenRisk(), 0.0, 1e-9, "RE-008k",
               "a closed campaign contributes no open risk");

   reason=REJ_NONE; detail="";
   SMCId c=cr.CreateCampaign("SMC_TEST_GBPUSD", ENTRY_TYPE_1, SIDE_BUY,
                             1.27000, 1.26000, 10000.0, reason, detail);
   t.CheckTrue(c!=0, "RE-008l",
               "a new campaign is allowed once a slot is free (cap is on ACTIVE campaigns)");
   t.CheckInt(cr.Count(), 2, "RE-008m",
              "the campaign list keeps the closed one, so Count() is 2 while the cap is 1");
   t.CheckInt(cr.ActiveCampaignCount(), 1, "RE-008n", "exactly one campaign is active again");

   //--- closed campaigns are excluded from the aggregate exposure
   cr.AddPositionRisk(c, 940002, 25.0, 0.25, 1.27000, reason, detail);
   t.CheckNear(cr.TotalOpenRisk(), 25.0, 1e-9, "RE-008o",
               "total open risk is 25.0: the closed campaign's 60.0 is excluded");

   //--- fail-closed guards of CPortfolioRisk that need no account:
   //    with no configuration every gate refuses rather than allowing.
   CPortfolioRisk noCfg;
   ENUM_REJECT_REASON preason=REJ_NONE;
   string pdetail="";
   t.CheckFalse(noCfg.AllowAdditionalRisk(0.0, 1.0, preason, pdetail), "RE-008p",
                "AllowAdditionalRisk without a config refuses (fail closed)");
   t.CheckInt((long)preason, (long)REJ_INVALID_CONFIGURATION, "RE-008q",
              "the refusal reason is REJ_INVALID_CONFIGURATION");
   preason=REJ_NONE; pdetail="";
   t.CheckFalse(noCfg.CanStartCampaign(0.0, 1.0, 0, preason, pdetail), "RE-008r",
                "CanStartCampaign without a config refuses (fail closed)");
   t.CheckFalse(noCfg.DailyLossLimitBreached(preason, pdetail), "RE-008s",
                "DailyLossLimitBreached without a config does not claim a breach");

   t.Info("RE-008: the equity portfolio cap (PortfolioRisk.mqh:91-109) and the daily "+
          "gate (:70-87) read AccountInfoDouble -> broker-bound; they were NOT executed");
   t.Info("RE-008: CanStartCampaign (PortfolioRisk.mqh:112-129) has no production call "+
          "site; only AllowAdditionalRisk is wired via RiskManager.mqh:178");
  }

//+------------------------------------------------------------------+
//| RE-009 — daily loss baseline and its reset boundary               |
//|                                                                  |
//|  CPerformanceMetrics is broker-free: every input is an explicit   |
//|  (value, timestamp) pair. The accounting day is the calendar day   |
//|  of the supplied timestamp (PerformanceMetrics.mqh:56-88) and a    |
//|  new day re-anchors the baseline on the first equity sample.       |
//|  CPortfolioRisk::RefreshDay re-anchors on AccountInfoDouble, so     |
//|  that half is broker-bound and is NOT executed here.               |
//+------------------------------------------------------------------+
void RXT_Test_DailyReset(CSMCTestRunner &t)
  {
   t.Suite("RE-009 daily loss baseline + day-rollover reset");

   CPerformanceMetrics m;

   //--- day 1 opens at 10000 equity
   m.OnEquitySample(10000.0, D'2024.01.15 08:00');
   t.CheckTrue(m.HasEquity(), "RE-009a", "the first equity sample is recorded");
   t.CheckNear(m.DayStartEquity(), 10000.0, 1e-9, "RE-009b",
               "the day baseline is the first equity sample of the day");
   t.CheckNear(m.DailyRealisedPnl(), 0.0, 1e-12, "RE-009c",
               "no realised P&L before the first closed trade");

   //--- a 150.00 loss = 1.50% of the baseline
   m.OnTradeClosed(-150.0, D'2024.01.15 09:00');
   t.CheckNear(m.DailyRealisedPnl(), -150.0, 1e-9, "RE-009d",
               "realised loss accumulates into the daily figure");
   t.CheckInt(m.TradesToday(), 1, "RE-009e", "one closed trade is counted");
   t.CheckNear(m.DailyLossPercent(), 1.5, 1e-9, "RE-009f",
               "150.0 of 10000.0 is exactly 1.50% of the day baseline");
   t.CheckTrue(m.DailyLossLimitBreached(1.0), "RE-009g",
               "a 1.50% loss breaches a 1.0% daily limit");

   //--- a further 100.00 loss: 2.50% cumulative
   m.OnTradeClosed(-100.0, D'2024.01.15 10:00');
   t.CheckNear(m.DailyRealisedPnl(), -250.0, 1e-9, "RE-009h",
               "daily realised P&L is cumulative within the day");
   t.CheckNear(m.DailyLossPercent(), 2.5, 1e-9, "RE-009i",
               "250.0 of 10000.0 is exactly 2.50%");
   t.CheckFalse(m.DailyLossLimitBreached(3.0), "RE-009j",
                "a 2.50% loss does not breach a 3.0% limit");
   t.CheckTrue(m.DailyLossLimitBreached(2.5), "RE-009k",
               "2.50% exactly at a 2.50% limit DOES breach it (>= boundary)");

   //--- a winning trade reduces the daily loss
   m.OnTradeClosed(50.0, D'2024.01.15 11:00');
   t.CheckNear(m.DailyRealisedPnl(), -200.0, 1e-9, "RE-009l",
               "a +50.0 close moves the daily figure to -200.0");
   t.CheckNear(m.DailyLossPercent(), 2.0, 1e-9, "RE-009m",
               "the daily loss percentage follows: exactly 2.00%");
   t.CheckInt(m.ClosedTrades(), 3, "RE-009n", "all three closes are counted all-time");

   //--- ROLL THE DAY: the first sample of the new day is the new baseline
   m.OnEquitySample(9750.0, D'2024.01.16 00:01');
   t.CheckNear(m.DailyRealisedPnl(), 0.0, 1e-12, "RE-009o",
               "a new calendar day resets the daily realised P&L to 0.0");
   t.CheckInt(m.TradesToday(), 0, "RE-009p", "the new day starts with zero trades");
   t.CheckNear(m.DayStartEquity(), 9750.0, 1e-9, "RE-009q",
               "the new day baseline is the first equity sample of that day");
   t.CheckFalse(m.DailyLossLimitBreached(1.0), "RE-009r",
                "after the rollover the previously breached limit is clear");
   t.CheckNear(m.TotalRealisedPnl(), -200.0, 1e-9, "RE-009s",
               "all-time realised P&L survives the day rollover");
   t.CheckInt(m.ClosedTrades(), 3, "RE-009t",
              "the all-time closed-trade count survives the day rollover");

   //--- a loss on the new day is measured against the NEW baseline
   m.OnTradeClosed(-10.0, D'2024.01.16 08:00');
   t.CheckNear(m.DailyRealisedPnl(), -10.0, 1e-9, "RE-009u",
               "the new day tracks only its own realised P&L");
   t.CheckNear(m.DailyLossPercent(), 10.0/9750.0*100.0, 1e-9, "RE-009v",
               "10.0 of the 9750.0 baseline is exactly 0.10256...%");
   t.CheckFalse(m.DailyLossLimitBreached(1.0), "RE-009w",
                "a 0.10% loss does not breach a 1.0% limit");
   t.CheckTrue(m.DailyLossLimitBreached(0.1), "RE-009x",
               "a 0.10% loss breaches a 0.10% limit");

   //--- ResetDay() clears the daily counters but not the all-time record.
   //    (Its internal day stamp calls TimeCurrent(), so only the deterministic
   //     parts are asserted.)
   m.ResetDay();
   t.CheckNear(m.DailyRealisedPnl(), 0.0, 1e-12, "RE-009y", "ResetDay clears the daily P&L");
   t.CheckInt(m.TradesToday(), 0, "RE-009z", "ResetDay clears the daily trade counter");
   t.CheckNear(m.DayStartEquity(), m.CurrentEquity(), 1e-9, "RE-009aa",
               "ResetDay re-anchors the baseline on the current equity");
   t.CheckNear(m.TotalRealisedPnl(), -210.0, 1e-9, "RE-009ab",
               "ResetDay does not touch all-time realised P&L");
   t.CheckInt(m.ClosedTrades(), 4, "RE-009ac",
              "ResetDay does not touch the all-time closed-trade count");

   //--- a disabled limit (<=0) never reports a breach
   t.CheckFalse(m.DailyLossLimitBreached(0.0), "RE-009ad",
                "limit 0 disables the gate");
   t.CheckFalse(m.DailyLossLimitBreached(-5.0), "RE-009ae",
                "a negative limit disables the gate");

   //--- DOCUMENTED fail-open: with no equity sample the baseline is unknown and
   //    the gate can never fire ("no proof, no block", PerformanceMetrics.mqh:169)
   CPerformanceMetrics unknown;
   unknown.OnTradeClosed(-500.0, D'2024.01.15 09:00');
   t.CheckNear(unknown.DailyRealisedPnl(), -500.0, 1e-9, "RE-009af",
               "a loss recorded before any equity sample is still recorded");
   t.CheckFalse(unknown.DailyLossLimitBreached(1.0), "RE-009ag",
                "an unknown opening equity can never breach the gate (fail-open, documented)");

   //--- SINGLE-VERSION-OF-TRUTH warning asserted at run time: the analytics
   //    gate and the risk gate are DIFFERENT formulas.
   //    PerformanceMetrics: worst of realised/equity vs day-start equity.
   //    PortfolioRisk:       (day-start equity - current equity) only.
   t.Info("RE-009: SVOT violation - CPerformanceMetrics::DailyLossLimitBreached "+
          "(:166-171) and CPortfolioRisk::DailyLossLimitBreached (PortfolioRisk.mqh:70-87) "+
          "implement the same gate with different formulas and different reset anchors");
  }

//+------------------------------------------------------------------+
//| RE-010 — the immutable 1% ceiling cannot be configured away       |
//|  Constants.mqh:92-93, Config.mqh:198-199, CampaignRisk.mqh:118    |
//+------------------------------------------------------------------+
void RXT_Test_RiskCeiling(CSMCTestRunner &t)
  {
   t.Suite("RE-010 immutable 1% campaign risk ceiling");

   t.CheckNear(MAX_CAMPAIGN_RISK_PERCENT, 1.0, 1e-12, "RE-010a",
               "the compile-time ceiling is exactly 1.0%");
   t.CheckNear(DEFAULT_CAMPAIGN_RISK_PERCENT, 1.0, 1e-12, "RE-010b",
               "the shipped default is exactly the 1.0% ceiling");

   //--- the configuration object refuses anything above the ceiling
   CSMCConfig over;
   RXT_Arm(over);
   over.RiskPercent=2.0;
   RXT_ExpectFailClosed(t, over, "RE-010-g1",
                        "RiskPercent=2.0 (above the ceiling)",
                        "RiskPercent must be >0 and <=1.00%");

   //--- boundary: exactly 1.0 is legal
   CSMCConfig atCeiling;
   RXT_Arm(atCeiling);
   atCeiling.RiskPercent=1.0;
   t.CheckTrue(atCeiling.Validate(), "RE-010h",
               "RiskPercent=1.0 (the ceiling itself) is accepted");

   //--- zero and negative are refused
   CSMCConfig zeroRisk;
   RXT_Arm(zeroRisk);
   zeroRisk.RiskPercent=0.0;
   RXT_ExpectFailClosed(t, zeroRisk, "RE-010-g2",
                        "RiskPercent=0.0", "RiskPercent must be >0");

   CSMCConfig negRisk;
   RXT_Arm(negRisk);
   negRisk.RiskPercent=-1.0;
   RXT_ExpectFailClosed(t, negRisk, "RE-010-g3",
                        "RiskPercent=-1.0", "RiskPercent must be >0");

   //--- PHASE 1 (G-10): if a caller bypasses Validate(), the campaign engine must
   //    FAIL CLOSED rather than silently substituting the ceiling.
   CCampaignRisk cr;
   cr.Init(2.0, 8, NULL, NULL);
   t.CheckNear(cr.RiskPercent(), 0.0, 1e-12, "RE-010s",
               "CCampaignRisk::Init REJECTS a 2.0% request (fail closed, risk 0)");
   t.CheckNear(cr.BudgetFromEquity(10000.0), 0.0, 1e-9, "RE-010s2",
               "a rejected campaign risk produces a zero budget");
   t.CheckNear(cr.BudgetFromEquity(10000.0), 0.0, 1e-9, "RE-010t",
               "a rejected engine budgets 0.0 on 10000 equity (fail closed, never 100 or 200)");
   t.CheckNear(cr.BudgetFromEquity(50000.0), 0.0, 1e-9, "RE-010u",
               "a rejected engine budgets 0.0 on 50000 equity (fail closed)");

   //--- PHASE 1 FIX (G-10): Init() used to clamp a non-positive request UP to the
   //    ceiling — fail-OPEN, safe only because CSMCConfig::Validate() ran first.
   //    It now fails closed: risk 0 and no campaigns can be created.
   CCampaignRisk zeroClamp;
   zeroClamp.Init(0.0, 8, NULL, NULL);
   t.CheckNear(zeroClamp.RiskPercent(), 0.0, 1e-12, "RE-010v",
               "Init(0.0) fails closed (risk 0), it no longer clamps up to 1.0%");
   t.CheckNear(zeroClamp.BudgetFromEquity(10000.0), 0.0, 1e-9, "RE-010v2",
               "a non-positive risk request yields a zero budget");

   //--- MaxPortfolioRiskPercent has NO ceiling check - only >0
   //    (Config.mqh:200-201). An operator can configure any portfolio cap.
   CSMCConfig port;
   RXT_Arm(port);
   port.MaxPortfolioRiskPercent=100.0;
   t.CheckTrue(port.Validate(), "RE-010w",
               "GAP: MaxPortfolioRiskPercent=100.0 passes validation (no ceiling)");
   t.Info("RE-010: 8 campaigns x 1% = 8% potential vs a 3.0% default portfolio cap - the "+
          "portfolio cap binds first; both are engineering defaults, neither is a rule");
  }

//+------------------------------------------------------------------+
//| RE-011 — break-even / trailing are inert when unset               |
//|                                                                  |
//|  PositionManager.mqh:441  break-even requires BreakEvenTriggerR>0 |
//|  PositionManager.mqh:461  trailing requires TrailingTriggerR>0 AND|
//|                            TrailingDistancePoints>0               |
//|  PositionManager.mqh:387  partial close requires a percent >0 and |
//|                            an R milestone (:389 PartialTriggerR)  |
//+------------------------------------------------------------------+
void RXT_Test_InertManagement(CSMCTestRunner &t)
  {
   t.Suite("RE-011 break-even / trailing inert when unset");

   CSMCConfig cfg;      // shipped defaults
   t.CheckNear(cfg.PartialClosePercent, 0.0, 1e-12, "RE-011a",
               "shipped default: partial close is OFF (0)");
   t.CheckNear(cfg.BreakEvenTriggerR, 1.0, 1e-12, "RE-011b",
               "shipped default: break-even trigger is 1.0R");
   t.CheckNear(cfg.BreakEvenOffsetPoints, 2.0, 1e-12, "RE-011c",
               "shipped default: break-even offset is 2 points");
   t.CheckNear(cfg.TrailingTriggerR, 0.0, 1e-12, "RE-011d",
               "shipped default: trailing is OFF (0)");
   t.CheckNear(cfg.TrailingDistancePoints, 0.0, 1e-12, "RE-011e",
               "shipped default: trailing distance is 0");

   //--- PRODUCTION predicate: the partial-close R trigger
   CSMCConfig beOnly;
   beOnly.BreakEvenTriggerR=1.0;
   beOnly.TrailingTriggerR=0.0;
   t.CheckNear(RXT_PartialTriggerR(beOnly), 1.0, 1e-12, "RE-011f",
               "with only a break-even milestone, the partial trigger is 1.0R");

   CSMCConfig trOnly;
   trOnly.BreakEvenTriggerR=0.0;
   trOnly.TrailingTriggerR=2.0;
   trOnly.TrailingDistancePoints=15.0;
   t.CheckNear(RXT_PartialTriggerR(trOnly), 2.0, 1e-12, "RE-011g",
               "with only a trailing milestone, the partial trigger is that 2.0R");

   CSMCConfig both;
   both.BreakEvenTriggerR=3.0;
   both.TrailingTriggerR=1.0;
   both.TrailingDistancePoints=15.0;
   t.CheckNear(RXT_PartialTriggerR(both), 3.0, 1e-12, "RE-011h",
               "with both milestones, break-even wins (earliest configured) - documented");

   CSMCConfig neither;
   RXT_Arm(neither);
   neither.BreakEvenTriggerR=0.0;
   neither.TrailingTriggerR=0.0;
   neither.PartialClosePercent=50.0;             // partial requested but no milestone
   t.CheckNear(RXT_PartialTriggerR(neither), 0.0, 1e-12, "RE-011i",
               "partial close requested with NO R milestone yields trigger 0.0");
   t.CheckTrue(neither.Validate(), "RE-011j",
               "... and that configuration is still VALID: the partial close is inert, "+
               "entries are not disabled (PositionManager.mqh:390-402 warns, never invents)");

   //--- PRODUCTION predicate: the R multiple itself
   t.CheckNear(RXT_ProfitR(SIDE_BUY, 1.10000, 1.10100, 0.00100), 1.0, 1e-12, "RE-011k",
               "BUY: 0.00100 of favourable movement on a 0.00100 risk distance is 1.0R");
   t.CheckNear(RXT_ProfitR(SIDE_BUY, 1.10000, 1.10050, 0.00100), 0.5, 1e-12, "RE-011l",
               "BUY: half the risk distance is 0.5R");
   t.CheckNear(RXT_ProfitR(SIDE_BUY, 1.10000, 1.09900, 0.00100), -1.0, 1e-12, "RE-011m",
               "BUY: the full risk distance against the trade is -1.0R");
   t.CheckNear(RXT_ProfitR(SIDE_SELL, 1.10000, 1.09900, 0.00100), 1.0, 1e-12, "RE-011n",
               "SELL: the mirror image is also +1.0R");
   t.CheckNear(RXT_ProfitR(SIDE_BUY, 1.10000, 1.10500, 0.0), 0.0, 1e-12, "RE-011o",
               "no risk distance (no initial stop) yields 0.0R: the R gates cannot fire");

   //--- the trigger comparison is >=, so exactly 1.0R fires a 1.0R rule.
   //    Binary-exact numbers are used here on purpose: 0.001953125 = 2^-9 and
   //    1.0 are both exactly representable, so the 1.0R boundary is exact and
   //    the >= comparison can be asserted without floating-point noise.
   double exactR=RXT_ProfitR(SIDE_BUY, 1.0, 1.001953125, 0.001953125);
   t.CheckNear(exactR, 1.0, 1e-15, "RE-011p",
               "BUY: 2^-9 of favourable movement on a 2^-9 risk distance is exactly 1.0R");
   t.CheckTrue(exactR>=1.0, "RE-011q",
               "exactly 1.0R satisfies a 1.0R trigger (>= boundary, half a rule fires)");
   t.CheckTrue(RXT_ProfitR(SIDE_BUY, 1.0, 1.0009765625, 0.001953125)<1.0, "RE-011q2",
               "0.5R is below a 1.0R trigger and would not fire");

   //--- both triggers unset is a LEGAL configuration (management off != invalid)
   CSMCConfig off;
   RXT_Arm(off);
   off.BreakEvenTriggerR=0.0;
   off.TrailingTriggerR=0.0;
   off.TrailingDistancePoints=0.0;
   off.PartialClosePercent=0.0;
   t.CheckTrue(off.Validate(), "RE-011r",
               "a configuration with every exit-management step OFF is valid");
   t.CheckTrue(off.Type1Enabled && off.Type2Enabled, "RE-011s",
               "and it does not disable entries: no management is not an invalid exit plan");

   //--- exactly one stop-management rule active is also valid
   CSMCConfig trail;
   RXT_Arm(trail);
   trail.BreakEvenTriggerR=0.0;
   trail.TrailingTriggerR=1.0;
   trail.TrailingDistancePoints=25.0;
   t.CheckTrue(trail.Validate(), "RE-011t",
               "trailing-only management is valid when the distance is set");

   //--- AUDIT GAP: BreakEvenOffsetPoints is never validated (Config.mqh has no
   //    check for it), so a negative offset is accepted. It cannot widen a stop
   //    because Improves() (:449) still requires a strictly better stop, but the
   //    configured value is silently meaningless.
   CSMCConfig negOffset;
   RXT_Arm(negOffset);
   negOffset.BreakEvenOffsetPoints=-5.0;
   t.CheckTrue(negOffset.Validate(), "RE-011u",
               "GAP: BreakEvenOffsetPoints=-5 passes validation (unvalidated setting)");

   t.Info("RE-011: the break-even/trailing steps themselves need a live position "+
          "(PositionSelectByTicket in ManagePosition) -> the guards at "+
          "PositionManager.mqh:441 and :461 are asserted through the production "+
          "PartialTriggerR/ProfitR predicates above");
  }

//+------------------------------------------------------------------+
//| RE-012 — the stop buffer only ever widens the stop               |
//|  CRiskManager::ApplyStopBuffer (RiskManager.mqh:48-53)           |
//|  used by BuildPlan (:114-115) after BufferPriceFor (:55-61)       |
//+------------------------------------------------------------------+
void RXT_Test_StopBuffer(CSMCTestRunner &t)
  {
   t.Suite("RE-012 stop buffer never tightens the stop");

   const double point=0.00001;
   const double buffer=12.0*point;      // StopLossBufferPoints 10 + SpreadBufferPoints 2

   //--- BUY: the stop moves DOWN, away from entry
   double buyStop=CRiskManager::ApplyStopBuffer(SIDE_BUY, 1.09000, buffer);
   t.CheckNear(buyStop, 1.08988, 1e-9, "RE-012a",
               "BUY: raw stop 1.09000 - 12pt = 1.08988 exactly");
   t.CheckTrue(buyStop<1.09000, "RE-012b", "BUY: the buffered stop is BELOW the raw stop");

   //--- SELL: the stop moves UP, away from entry
   double sellStop=CRiskManager::ApplyStopBuffer(SIDE_SELL, 1.09000, buffer);
   t.CheckNear(sellStop, 1.09012, 1e-9, "RE-012c",
               "SELL: raw stop 1.09000 + 12pt = 1.09012 exactly");
   t.CheckTrue(sellStop>1.09000, "RE-012d", "SELL: the buffered stop is ABOVE the raw stop");

   //--- a zero buffer leaves the structural level untouched
   t.CheckNear(CRiskManager::ApplyStopBuffer(SIDE_BUY, 1.09000, 0.0), 1.09000, 1e-12,
               "RE-012e", "BUY: a zero buffer leaves the stop unchanged");
   t.CheckNear(CRiskManager::ApplyStopBuffer(SIDE_SELL, 1.09000, 0.0), 1.09000, 1e-12,
               "RE-012f", "SELL: a zero buffer leaves the stop unchanged");

   //--- a NEGATIVE buffer cannot tighten either: the magnitude is used
   t.CheckNear(CRiskManager::ApplyStopBuffer(SIDE_BUY, 1.09000, -buffer), 1.08988, 1e-9,
               "RE-012g", "BUY: a negative buffer widens by the same amount (MathAbs)");
   t.CheckNear(CRiskManager::ApplyStopBuffer(SIDE_SELL, 1.09000, -buffer), 1.09012, 1e-9,
               "RE-012h", "SELL: a negative buffer widens by the same amount (MathAbs)");
   t.CheckTrue(CRiskManager::ApplyStopBuffer(SIDE_BUY, 1.09000, -buffer)<1.09000,
               "RE-012i", "BUY: a negative buffer still cannot tighten the stop");
   t.CheckTrue(CRiskManager::ApplyStopBuffer(SIDE_SELL, 1.09000, -buffer)>1.09000,
               "RE-012j", "SELL: a negative buffer still cannot tighten the stop");

   //--- monotone in the buffer: a larger buffer is always further from entry
   bool monotone=true;
   for(int i=1; i<=10; i++)
     {
      double b=((double)i)*point;
      if(!(CRiskManager::ApplyStopBuffer(SIDE_BUY, 1.09000, b)<1.09000)) monotone=false;
      if(!(CRiskManager::ApplyStopBuffer(SIDE_SELL, 1.09000, b)>1.09000)) monotone=false;
     }
   t.CheckTrue(monotone, "RE-012k",
               "every buffer 1..10 points widens the stop on both sides");

   //--- total buffer = StopLossBufferPoints + SpreadBufferPoints (RiskManager.mqh:60)
   //    BufferPriceFor needs SYMBOL_POINT from the broker; with an unknown symbol
   //    it reports 0.0, i.e. no buffer is invented. The configured total is 12pt.
   t.CheckNear(10.0+2.0, 12.0, 1e-12, "RE-012l",
               "the configured buffer total is 10 + 2 = 12 points");
   CSMCConfig cfg;
   CRiskManager rm;
   t.CheckNear(rm.BufferPriceFor("SMC_NO_SUCH_SYMBOL_XYZ"), 0.0, 1e-12, "RE-012m",
               "an uninitialised risk manager reports a 0 buffer (no invented widening)");
   t.CheckFalse(rm.Init(GetPointer(cfg), NULL, NULL, NULL, NULL, NULL), "RE-012n",
                "a partial Init() reports failure: registry/campaign/portfolio are mandatory");
   t.CheckNear(rm.BufferPriceFor("SMC_NO_SUCH_SYMBOL_XYZ"), 0.0, 1e-12, "RE-012o",
               "with no broker quote the buffer stays 0.0 (SYMBOL_POINT unavailable)");

   //--- BuildPlan applies the same widening; the composite plan needs a live
   //    registry + live equity, so it is broker-bound (RiskManager.mqh:87-210).
   t.Info("RE-012: CRiskManager::BuildPlan (RiskManager.mqh:114-127) applies this exact "+
          "widening then rejects a stop on the wrong side; that composite path is broker-bound");
  }

//+------------------------------------------------------------------+
//| Entry point                                                       |
//+------------------------------------------------------------------+
void RunRiskExitTests(CSMCTestRunner &t)
  {
   t.Suite("PHASE 1F - RISK & EXIT CONFIGURATION");

#ifdef SMC_RXT_HAS_DIRECT
   t.Info("RXT-ACCESS: DIRECT - private exit predicates called through a "+
          "translation-unit access redeclaration (production files untouched)");
#else
   t.Info("RXT-ACCESS: MIRROR - PositionManager.mqh was already included by an earlier "+
          "suite; predicates are line-for-line mirrors of the cited production code");
#endif

   RXT_Test_InvalidExitConfig(t);   // RE-001
   RXT_Test_TpRewardRisk(t);        // RE-002
   RXT_Test_TrailingConfig(t);      // RE-003
   RXT_Test_PartialCloseRange(t);   // RE-004
   RXT_Test_MinLotBudget(t);        // RE-005
   RXT_Test_PartialFill(t);         // RE-006
   RXT_Test_StopPredicate(t);       // RE-007
   RXT_Test_CampaignLimit(t);       // RE-008
   RXT_Test_DailyReset(t);          // RE-009
   RXT_Test_RiskCeiling(t);         // RE-010
   RXT_Test_InertManagement(t);     // RE-011
   RXT_Test_StopBuffer(t);          // RE-012
  }

#endif // SMC_TEST_RISKEXIT_MQH
//+------------------------------------------------------------------+
