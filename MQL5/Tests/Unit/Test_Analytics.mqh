//+------------------------------------------------------------------+
//|                                              Test_Analytics.mqh  |
//|  SMC Multi-Symbol EA — unit tests for the Analytics + UI layer:   |
//|      CTradeJournal, CSignalLogger, CPerformanceMetrics,           |
//|      CDashboard, CChartObjects                                    |
//|                                                                  |
//|  Entry point:  void RunAnalyticsTests(CSMCTestRunner &t)          |
//|                                                                  |
//|  Every fixture is deterministic: fixed synthetic trade sequences   |
//|  and fixed timestamps. No broker, no market history, no file I/O   |
//|  (the test config has EnableFileLogging=false, so Flush() is the   |
//|  documented in-memory no-op and never touches MQL5/Files).         |
//|                                                                  |
//|  Identifier scheme:                                               |
//|    JRN-001..  journal append / filter / flush bookkeeping          |
//|    JRN-010..  realised-trade statistics (exact numbers)            |
//|    SIG-001..  signal logger counters + rejection-reason counting   |
//|    SIG-010..  one-line explanation contract                        |
//|    MET-001..  equity peak / drawdown                               |
//|    MET-010..  daily loss limit gate                                |
//|    MET-020..  day rollover / expectancy                            |
//|    UI-001..   dashboard + chart-object enable gates                |
//|                                                                  |
//|  NOTE: execution of MQL5 tests is blocked on this machine (no      |
//|  tester synchronisation); these tests are COMPILED and are written |
//|  to be runnable once a terminal session is available.              |
//+------------------------------------------------------------------+
#ifndef SMC_TEST_ANALYTICS_MQH
#define SMC_TEST_ANALYTICS_MQH

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Core/Config.mqh>
#include <SMC/Analytics/TradeJournal.mqh>
#include <SMC/Analytics/SignalLogger.mqh>
#include <SMC/Analytics/PerformanceMetrics.mqh>
#include <SMC/UI/Dashboard.mqh>
#include <SMC/UI/ChartObjects.mqh>

//--- fixed synthetic clock (all fixtures are timestamp independent)
#define ANA_T0        ((datetime)1700000000)
#define ANA_MINUTE    60
#define ANA_DAY       86400

//+------------------------------------------------------------------+
//| Fixture builders (MQL5 structs have no constructors)             |
//+------------------------------------------------------------------+
void AnalyticsT_Entry(SJournalEntry &e, const string symbol, const string ev,
                      const ENUM_ENTRY_TYPE type, const ENUM_TRADE_SIDE side,
                      const double profit, const datetime t, const ulong ticket)
  {
   e.campaignId = 900;
   e.signalId   = 901;
   e.symbol     = symbol;
   e.entryType  = type;
   e.side       = side;
   e.event      = ev;
   e.ticket     = ticket;
   e.volume     = 0.10;
   e.price      = 1.1000;
   e.stop       = 1.0950;
   e.takeProfit = 1.1100;
   e.riskMoney  = 100.0;
   e.profit     = profit;
   e.time       = t;
   e.note       = "";
  }

SSignalRecord AnalyticsT_Signal(const string symbol, const ENUM_ENTRY_TYPE type,
                                const ENUM_TRADE_SIDE side, const ENUM_MARKET_STRUCTURE bias,
                                const ENUM_SIGNAL_DECISION decision,
                                const ENUM_REJECT_REASON reason, const datetime t)
  {
   SSignalRecord r;
   r.signalId       = 77;
   r.symbol         = symbol;
   r.timeframe      = PERIOD_M15;
   r.entryType      = type;
   r.side           = side;
   r.htfBias        = bias;
   r.structureId    = 11;
   r.poiId          = 12;
   r.liquidityId    = 13;
   r.obId           = 14;
   r.sweepConfirmed = true;
   r.bosConfirmed   = false;
   r.chochConfirmed = false;
   r.fvgValid       = false;
   r.obFresh        = true;
   r.session        = SESSION_LONDON;
   r.riskPercent    = 1.0;
   r.state          = STRAT_READY_TO_EXECUTE;
   r.decision       = decision;
   r.rejectReason   = reason;
   r.time           = t;
   r.note           = "";
   return r;
  }

//+------------------------------------------------------------------+
//| JRN-001..: append, filter, get, flush bookkeeping                |
//+------------------------------------------------------------------+
void AnalyticsTest_JournalBasics(CSMCTestRunner &t)
  {
   t.Suite("Analytics / TradeJournal — basics");

   CSMCConfig cfg;
   cfg.EnableFileLogging=false;         // tests must not touch MQL5/Files

   CTradeJournal j;
   t.CheckFalse(j.Init(NULL, NULL), "JRN-001", "journal rejects a NULL config");
   t.CheckFalse(j.Initialised(), "JRN-002", "rejected journal is not initialised");

   t.CheckTrue(j.Init(&cfg, NULL), "JRN-003", "journal initialises with a valid config");
   t.CheckInt(j.Count(), 0, "JRN-004", "fresh journal is empty");
   t.CheckInt(j.ClosedTrades(), 0, "JRN-005", "fresh journal has no closed trades");
   t.CheckNear(j.ProfitFactor(), 0.0, SMC_TEST_EPS, "JRN-006",
               "profit factor of an empty journal is 0");
   t.CheckNear(j.WinRate(), 0.0, SMC_TEST_EPS, "JRN-007",
               "win rate of an empty journal is 0");
   t.CheckNear(j.MaxDrawdown(), 0.0, SMC_TEST_EPS, "JRN-008",
               "max drawdown of an empty journal is 0");

   //--- mixed lifecycle events; OPEN/SCALE_IN/REJECT must be ignored by stats
   SJournalEntry e;
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_OPEN,          ENTRY_TYPE_1, SIDE_BUY,    0.0,   ANA_T0+0*ANA_MINUTE, 1000); j.Append(e);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_CLOSE,         ENTRY_TYPE_1, SIDE_BUY,  100.0,   ANA_T0+1*ANA_MINUTE, 1001); j.Append(e);
   AnalyticsT_Entry(e, "XAUUSD", SMC_EVENT_CLOSE,         ENTRY_TYPE_2, SIDE_SELL, -50.0,   ANA_T0+2*ANA_MINUTE, 1002); j.Append(e);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_SCALE_IN,      ENTRY_TYPE_1, SIDE_BUY,    0.0,   ANA_T0+3*ANA_MINUTE, 1003); j.Append(e);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_CLOSE,         ENTRY_TYPE_1, SIDE_BUY,  200.0,   ANA_T0+4*ANA_MINUTE, 1004); j.Append(e);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_CLOSE,         ENTRY_TYPE_1, SIDE_BUY, -100.0,   ANA_T0+5*ANA_MINUTE, 1005); j.Append(e);
   AnalyticsT_Entry(e, "XAUUSD", SMC_EVENT_REJECT,        ENTRY_TYPE_2, SIDE_SELL,   0.0,   ANA_T0+6*ANA_MINUTE, 1006); j.Append(e);
   AnalyticsT_Entry(e, "XAUUSD", SMC_EVENT_CLOSE,         ENTRY_TYPE_2, SIDE_SELL,  50.0,   ANA_T0+7*ANA_MINUTE, 1007); j.Append(e);
   AnalyticsT_Entry(e, "XAUUSD", SMC_EVENT_CLOSE,         ENTRY_TYPE_2, SIDE_SELL, -25.0,   ANA_T0+8*ANA_MINUTE, 1008); j.Append(e);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_CLOSE,         ENTRY_TYPE_1, SIDE_BUY,    0.0,   ANA_T0+9*ANA_MINUTE, 1009); j.Append(e);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_PARTIAL_CLOSE, ENTRY_TYPE_1, SIDE_BUY,   25.0,   ANA_T0+10*ANA_MINUTE,1010); j.Append(e);
   //--- an OPEN event carrying a bogus profit must NEVER leak into stats
   AnalyticsT_Entry(e, "XAUUSD", SMC_EVENT_OPEN,          ENTRY_TYPE_2, SIDE_SELL, 9999.0, ANA_T0+11*ANA_MINUTE,1011); j.Append(e);

   t.CheckInt(j.Count(), 12, "JRN-020", "all appended entries are stored");
   t.CheckInt(j.CountBySymbol("EURUSD"), 7, "JRN-021", "per-symbol filter EURUSD");
   t.CheckInt(j.CountBySymbol("XAUUSD"), 5, "JRN-022", "per-symbol filter XAUUSD");
   t.CheckInt(j.CountBySymbol("GBPUSD"), 0, "JRN-023", "per-symbol filter unknown symbol");

   //--- random access
   SJournalEntry got;
   t.CheckTrue(j.Get(1, got), "JRN-024", "Get(1) succeeds");
   t.Check(got.symbol=="EURUSD", "JRN-025", "Get(1) returns the right symbol", got.symbol);
   t.Check(got.event==SMC_EVENT_CLOSE, "JRN-026", "Get(1) returns the right event", got.event);
   t.CheckNear(got.profit, 100.0, SMC_TEST_EPS, "JRN-027", "Get(1) returns the right profit");
   t.CheckInt((long)got.ticket, 1001, "JRN-028", "Get(1) returns the right ticket");
   t.CheckFalse(j.Get(-1, got), "JRN-029", "Get(-1) is rejected");
   t.CheckFalse(j.Get(12, got), "JRN-030", "Get(out of range) is rejected");

   //--- Flush() must not disturb in-memory bookkeeping.
   //    With EnableFileLogging=false it is a documented in-memory no-op.
   t.CheckTrue(j.Flush(), "JRN-031", "Flush with file logging disabled succeeds");
   t.CheckInt(j.Count(), 12, "JRN-032", "Flush does not drop journal entries");
   t.CheckTrue(j.Flush(), "JRN-033", "second Flush is idempotent");
   t.CheckInt(j.Count(), 12, "JRN-034", "second Flush does not drop entries");
  }

//+------------------------------------------------------------------+
//| JRN-040..: realised-trade statistics — exact numbers             |
//|                                                                  |
//|  Realised sequence (entry order): +100, -50, +200, -100, +50,    |
//|  -25, 0, +25  -> 8 realised trades, 4 wins, 3 losses, 1 break-even|
//|  GrossProfit 375, GrossLoss 175, Net 200, PF 375/175 = 2.142857..|
//|  WinRate 4/7, LargestWin 200, LargestLoss 100.                    |
//|  Cumulative curve: 100, 50, 250, 150, 200, 175, 175, 200          |
//|  -> peak 250, deepest trough 150 -> MaxDrawdown 100.              |
//+------------------------------------------------------------------+
void AnalyticsTest_JournalStats(CSMCTestRunner &t)
  {
   t.Suite("Analytics / TradeJournal — realised statistics");

   CSMCConfig cfg;
   cfg.EnableFileLogging=false;
   CTradeJournal j;
   j.Init(&cfg, NULL);

   SJournalEntry e;
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_CLOSE, ENTRY_TYPE_1, SIDE_BUY,  100.0, ANA_T0, 1); j.Append(e);
   AnalyticsT_Entry(e, "XAUUSD", SMC_EVENT_CLOSE, ENTRY_TYPE_1, SIDE_SELL, -50.0, ANA_T0, 2); j.Append(e);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_CLOSE, ENTRY_TYPE_1, SIDE_BUY,  200.0, ANA_T0, 3); j.Append(e);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_CLOSE, ENTRY_TYPE_1, SIDE_BUY, -100.0, ANA_T0, 4); j.Append(e);
   AnalyticsT_Entry(e, "XAUUSD", SMC_EVENT_CLOSE, ENTRY_TYPE_1, SIDE_SELL,  50.0, ANA_T0, 5); j.Append(e);
   AnalyticsT_Entry(e, "XAUUSD", SMC_EVENT_CLOSE, ENTRY_TYPE_1, SIDE_SELL, -25.0, ANA_T0, 6); j.Append(e);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_CLOSE, ENTRY_TYPE_1, SIDE_BUY,    0.0, ANA_T0, 7); j.Append(e);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_PARTIAL_CLOSE, ENTRY_TYPE_1, SIDE_BUY, 25.0, ANA_T0, 8); j.Append(e);

   t.CheckInt(j.ClosedTrades(), 8, "JRN-040",
              "CLOSE and PARTIAL_CLOSE are both realised trades");
   t.CheckInt(j.Wins(), 4, "JRN-041", "wins: 4 profitable realised trades");
   t.CheckInt(j.Losses(), 3, "JRN-042", "losses: 3 losing realised trades");
   t.CheckNear(j.GrossProfit(), 375.0, SMC_TEST_EPS, "JRN-043", "gross profit = 375");
   t.CheckNear(j.GrossLoss(), 175.0, SMC_TEST_EPS, "JRN-044",
               "gross loss is a positive magnitude = 175");
   t.CheckNear(j.NetProfit(), 200.0, SMC_TEST_EPS, "JRN-045", "net profit = 200");
   t.CheckNear(j.ProfitFactor(), 375.0/175.0, 1e-9, "JRN-046",
               "profit factor = grossProfit/grossLoss = 2.142857...");
   t.CheckNear(j.WinRate(), 4.0/7.0, 1e-9, "JRN-047",
               "win rate = wins/(wins+losses), break-even excluded");
   t.CheckNear(j.LargestWin(), 200.0, SMC_TEST_EPS, "JRN-048", "largest win = 200");
   t.CheckNear(j.LargestLoss(), 100.0, SMC_TEST_EPS, "JRN-049",
               "largest loss is a positive magnitude = 100");
   t.CheckNear(j.MaxDrawdown(), 100.0, SMC_TEST_EPS, "JRN-050",
               "max drawdown of the realised curve = 250-150 = 100");

   //--- profit factor without losing trades is capped, never infinite
   CTradeJournal clean;
   clean.Init(&cfg, NULL);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_CLOSE, ENTRY_TYPE_1, SIDE_BUY, 10.0, ANA_T0, 1); clean.Append(e);
   AnalyticsT_Entry(e, "EURUSD", SMC_EVENT_CLOSE, ENTRY_TYPE_1, SIDE_BUY, 20.0, ANA_T0, 2); clean.Append(e);
   t.CheckNear(clean.ProfitFactor(), SMC_PROFIT_FACTOR_MAX, SMC_TEST_EPS, "JRN-051",
               "profit factor with no losses is capped at SMC_PROFIT_FACTOR_MAX");
   t.CheckNear(clean.WinRate(), 1.0, SMC_TEST_EPS, "JRN-052",
               "win rate with only winners is 100%");
   t.CheckNear(clean.MaxDrawdown(), 0.0, SMC_TEST_EPS, "JRN-053",
               "monotonic winners have no drawdown");
  }

//+------------------------------------------------------------------+
//| SIG-001..: decision counters and rejection-reason counting       |
//+------------------------------------------------------------------+
void AnalyticsTest_SignalLogger(CSMCTestRunner &t)
  {
   t.Suite("Analytics / SignalLogger");

   CSMCConfig cfg;
   cfg.EnableFileLogging=false;

   CSignalLogger sl;
   t.CheckFalse(sl.Init(NULL, NULL), "SIG-001", "signal logger rejects a NULL config");
   t.CheckTrue(sl.Init(&cfg, NULL), "SIG-002", "signal logger initialises");

   t.CheckInt(sl.ApprovedCount(), 0, "SIG-003", "no approvals initially");
   t.CheckInt(sl.RejectedCount(), 0, "SIG-004", "no rejections initially");
   t.Check(sl.LastRejection()=="", "SIG-005", "last rejection is empty initially",
           sl.LastRejection());

   //--- one approval
   sl.Record(AnalyticsT_Signal("EURUSD", ENTRY_TYPE_1, SIDE_BUY, STRUCT_BULLISH,
                               DECISION_APPROVED, REJ_NONE, ANA_T0));
   t.CheckInt(sl.ApprovedCount(), 1, "SIG-010", "approved counter increments");
   t.CheckInt(sl.RejectedCount(), 0, "SIG-011", "rejections unaffected by an approval");

   //--- three rejections, spread rejection twice
   sl.Record(AnalyticsT_Signal("EURUSD", ENTRY_TYPE_1, SIDE_BUY, STRUCT_BULLISH,
                               DECISION_REJECTED, REJ_SPREAD_TOO_HIGH, ANA_T0));
   sl.Record(AnalyticsT_Signal("EURUSD", ENTRY_TYPE_1, SIDE_BUY, STRUCT_BULLISH,
                               DECISION_REJECTED, REJ_NO_VALID_POI, ANA_T0));
   sl.Record(AnalyticsT_Signal("EURUSD", ENTRY_TYPE_1, SIDE_BUY, STRUCT_BULLISH,
                               DECISION_REJECTED, REJ_SPREAD_TOO_HIGH, ANA_T0));

   t.CheckInt(sl.ApprovedCount(), 1, "SIG-012", "approved counter unaffected by rejections");
   t.CheckInt(sl.RejectedCount(), 3, "SIG-013", "rejected counter counts every rejection");
   t.CheckInt(sl.RejectionCount(REJ_SPREAD_TOO_HIGH), 2, "SIG-014",
              "duplicate rejection reasons are counted individually");
   t.CheckInt(sl.RejectionCount(REJ_NO_VALID_POI), 1, "SIG-015",
              "each reason has its own counter");
   t.CheckInt(sl.RejectionCount(REJ_RISK_LIMIT_EXCEEDED), 0, "SIG-016",
              "unused rejection reason stays at zero");
   t.CheckInt(sl.RejectionCount(REJ_NONE), 0, "SIG-017",
              "REJ_NONE is never counted for approvals");
   t.CheckInt(sl.Pending(), 4, "SIG-018", "every decided setup is buffered for Flush");

   //--- DECISION_PENDING is a non-event
   sl.Record(AnalyticsT_Signal("EURUSD", ENTRY_TYPE_1, SIDE_BUY, STRUCT_BULLISH,
                               DECISION_PENDING, REJ_NONE, ANA_T0));
   t.CheckInt(sl.ApprovedCount(), 1, "SIG-019", "pending record is not an approval");
   t.CheckInt(sl.RejectedCount(), 3, "SIG-020", "pending record is not a rejection");
   t.CheckInt(sl.Pending(), 4, "SIG-021", "pending record is not buffered");

   //--- convenience Reject() builds a complete record
   sl.Reject("XAUUSD", ENTRY_TYPE_3, SIDE_SELL, REJ_OUTSIDE_SESSION, "outside london window");
   t.CheckInt(sl.RejectedCount(), 4, "SIG-022", "Reject() increments the rejection counter");
   t.CheckInt(sl.RejectionCount(REJ_OUTSIDE_SESSION), 1, "SIG-023",
              "Reject() records the rejection reason");
   t.CheckInt(sl.Pending(), 5, "SIG-024", "Reject() buffers its explanation");

   //--- last rejection memory
   t.Check(StringFind(sl.LastRejection(), "OUTSIDE_SESSION")>=0, "SIG-025",
           "last rejection carries the reason text", sl.LastRejection());
   t.Check(StringFind(sl.LastRejection(), "XAUUSD")>=0, "SIG-026",
           "last rejection carries the symbol", sl.LastRejection());

   //--- Flush() must not lose counted state
   t.CheckTrue(sl.Flush(), "SIG-027", "Flush with file logging disabled succeeds");
   t.CheckInt(sl.ApprovedCount(), 1, "SIG-028", "Flush keeps counters");
   t.CheckInt(sl.RejectedCount(), 4, "SIG-029", "Flush keeps rejection counters");
   t.CheckInt(sl.Pending(), 5, "SIG-030",
              "Flush with file logging disabled keeps the in-memory buffer");
  }

//+------------------------------------------------------------------+
//| SIG-040..: one-line explanation contract                         |
//+------------------------------------------------------------------+
void AnalyticsTest_SignalExplain(CSMCTestRunner &t)
  {
   t.Suite("Analytics / SignalLogger — explanation");

   CSMCConfig cfg;
   cfg.EnableFileLogging=false;
   CSignalLogger sl;
   sl.Init(&cfg, NULL);

   SSignalRecord approved=AnalyticsT_Signal("EURUSD", ENTRY_TYPE_2, SIDE_SELL,
                                            STRUCT_BEARISH, DECISION_APPROVED, REJ_NONE, ANA_T0);
   string a=sl.Explain(approved);
   t.Check(StringFind(a, "EURUSD")>=0, "SIG-040", "explanation contains the symbol", a);
   t.Check(StringFind(a, "TYPE_2_SCALING")>=0, "SIG-041",
           "explanation contains the strategy", a);
   t.Check(StringFind(a, "BEARISH")>=0, "SIG-042", "explanation contains the HTF bias", a);
   t.Check(StringFind(a, "APPROVED")>=0, "SIG-043", "explanation contains the decision", a);
   t.Check(StringFind(a, "SELL")>=0, "SIG-044", "explanation contains the side", a);
   t.Check(StringFind(a, "REASON=")<0, "SIG-045",
           "approved explanation carries no rejection reason", a);

   SSignalRecord rejected=AnalyticsT_Signal("XAUUSD", ENTRY_TYPE_3, SIDE_BUY,
                                            STRUCT_BULLISH, DECISION_REJECTED,
                                            REJ_OB_ALREADY_MITIGATED, ANA_T0);
   string r=sl.Explain(rejected);
   t.Check(StringFind(r, "XAUUSD")>=0, "SIG-046", "rejected explanation has the symbol", r);
   t.Check(StringFind(r, "TYPE_3_LIQUIDITY_HUNT")>=0, "SIG-047",
           "rejected explanation has the strategy", r);
   t.Check(StringFind(r, "BULLISH")>=0, "SIG-048", "rejected explanation has the bias", r);
   t.Check(StringFind(r, "REJECTED")>=0, "SIG-049", "rejected explanation has the decision", r);
   t.Check(StringFind(r, "OB_ALREADY_MITIGATED")>=0, "SIG-050",
           "rejected explanation has the reason", r);
  }

//+------------------------------------------------------------------+
//| MET-001..: equity, peak and drawdown                             |
//+------------------------------------------------------------------+
void AnalyticsTest_MetricsEquity(CSMCTestRunner &t)
  {
   t.Suite("Analytics / PerformanceMetrics — equity and drawdown");

   CPerformanceMetrics m;
   t.CheckNear(m.CurrentEquity(), 0.0, SMC_TEST_EPS, "MET-001",
               "fresh metrics have no equity");
   t.CheckNear(m.PeakEquity(), 0.0, SMC_TEST_EPS, "MET-002",
               "fresh metrics have no peak");
   t.CheckNear(m.DrawdownPercent(), 0.0, SMC_TEST_EPS, "MET-003",
               "fresh metrics have no drawdown");
   t.CheckFalse(m.DailyLossLimitBreached(1.0), "MET-004",
                "gate cannot breach without an equity baseline");

   m.OnEquitySample(10000.0, ANA_T0);
   t.CheckNear(m.CurrentEquity(), 10000.0, SMC_TEST_EPS, "MET-005",
               "equity sample becomes current equity");
   t.CheckNear(m.PeakEquity(), 10000.0, SMC_TEST_EPS, "MET-006",
               "first equity sample becomes the peak");

   m.OnEquitySample(12000.0, ANA_T0+ANA_MINUTE);
   t.CheckNear(m.PeakEquity(), 12000.0, SMC_TEST_EPS, "MET-007",
               "peak tracks the highest equity");

   m.OnEquitySample(9000.0, ANA_T0+2*ANA_MINUTE);
   t.CheckNear(m.CurrentEquity(), 9000.0, SMC_TEST_EPS, "MET-008",
               "current equity follows the last sample");
   t.CheckNear(m.PeakEquity(), 12000.0, SMC_TEST_EPS, "MET-009",
               "peak never decreases");
   t.CheckNear(m.DrawdownPercent(), 25.0, 1e-9, "MET-010",
               "drawdown = (12000-9000)/12000 = 25%");
   t.CheckNear(m.Expectancy(), 0.0, SMC_TEST_EPS, "MET-011",
               "expectancy is 0 with no closed trades");

   //--- realised losses also move equity once a baseline exists
   CPerformanceMetrics r;
   r.OnEquitySample(10000.0, ANA_T0);
   r.OnTradeClosed(-150.0, ANA_T0+ANA_MINUTE);
   t.CheckNear(r.CurrentEquity(), 9850.0, SMC_TEST_EPS, "MET-012",
               "realised loss applied to the equity baseline");
   t.CheckNear(r.DrawdownPercent(), 1.5, 1e-9, "MET-013",
               "drawdown after the realised loss = 1.5%");
   t.CheckNear(r.Expectancy(), -150.0, SMC_TEST_EPS, "MET-014",
               "expectancy of one losing trade = -150");

   //--- a later sample overwrites the derived equity (no double counting)
   r.OnEquitySample(9800.0, ANA_T0+2*ANA_MINUTE);
   t.CheckNear(r.CurrentEquity(), 9800.0, SMC_TEST_EPS, "MET-015",
               "equity sample overwrites the derived value");
   t.CheckNear(r.Expectancy(), -150.0, SMC_TEST_EPS, "MET-016",
               "expectancy unaffected by equity samples");
  }

//+------------------------------------------------------------------+
//| MET-020..: daily loss limit gate                                 |
//+------------------------------------------------------------------+
void AnalyticsTest_MetricsDailyGate(CSMCTestRunner &t)
  {
   t.Suite("Analytics / PerformanceMetrics — daily loss gate");

   CPerformanceMetrics m;
   m.OnEquitySample(10000.0, ANA_T0);              // day opens at 10 000
   m.OnTradeClosed(-150.0, ANA_T0+ANA_MINUTE);     // -150 = 1.5% of 10 000

   t.CheckNear(m.DailyRealisedPnl(), -150.0, SMC_TEST_EPS, "MET-020",
               "daily realised P&L accumulates losses");
   t.CheckInt(m.TradesToday(), 1, "MET-021", "trades today counter");
   t.CheckNear(m.DayStartEquity(), 10000.0, SMC_TEST_EPS, "MET-022",
               "day opening equity is captured");
   t.CheckTrue(m.DailyLossLimitBreached(1.0), "MET-023",
               "1.5% daily loss breaches a 1.0% limit");
   t.CheckFalse(m.DailyLossLimitBreached(2.0), "MET-024",
                "1.5% daily loss does not breach a 2.0% limit");
   t.CheckFalse(m.DailyLossLimitBreached(0.0), "MET-025",
                "a 0% limit disables the gate");
   t.CheckFalse(m.DailyLossLimitBreached(-5.0), "MET-026",
                "a negative limit disables the gate");

   //--- a profit does not breach
   CPerformanceMetrics p;
   p.OnEquitySample(10000.0, ANA_T0);
   p.OnTradeClosed(300.0, ANA_T0+ANA_MINUTE);
   t.CheckNear(p.DailyRealisedPnl(), 300.0, SMC_TEST_EPS, "MET-027",
               "daily realised P&L accumulates profits");
   t.CheckFalse(p.DailyLossLimitBreached(0.1), "MET-028",
                "profit never breaches the loss gate");

   //--- floating equity loss also counts (spec §5 daily exposure)
   CPerformanceMetrics e;
   e.OnEquitySample(10000.0, ANA_T0);
   e.OnEquitySample(9700.0, ANA_T0+ANA_MINUTE);     // -3% equity, 0 realised
   t.CheckNear(e.DailyLossPercent(), 3.0, 1e-9, "MET-029",
               "equity-only loss is measured against day opening equity");
   t.CheckNear(e.DailyRealisedPnl(), 0.0, SMC_TEST_EPS, "MET-030",
               "no realised money in that scenario");
   t.CheckTrue(e.DailyLossLimitBreached(2.5), "MET-031",
               "3% equity loss breaches a 2.5% limit");
   t.CheckTrue(e.DailyLossLimitBreached(3.0), "MET-032",
               "limit reached exactly is breached (>=)");
   t.CheckFalse(e.DailyLossLimitBreached(3.1), "MET-033",
                "3% equity loss does not breach a 3.1% limit");

   //--- ResetDay() clears the gate for the rest of the day
   CPerformanceMetrics reset;
   reset.OnEquitySample(10000.0, ANA_T0);
   reset.OnTradeClosed(-200.0, ANA_T0+ANA_MINUTE);
   t.CheckTrue(reset.DailyLossLimitBreached(1.0), "MET-034",
               "gate is breached before the reset");
   reset.ResetDay();
   t.CheckNear(reset.DailyRealisedPnl(), 0.0, SMC_TEST_EPS, "MET-035",
               "ResetDay clears the daily realised P&L");
   t.CheckInt(reset.TradesToday(), 0, "MET-036", "ResetDay clears the trade counter");
   t.CheckNear(reset.DayStartEquity(), 9800.0, SMC_TEST_EPS, "MET-037",
               "ResetDay re-anchors the day opening equity on current equity");
   t.CheckFalse(reset.DailyLossLimitBreached(1.0), "MET-038",
                "gate is clear after the reset");
   t.CheckNear(reset.Expectancy(), -200.0, SMC_TEST_EPS, "MET-039",
               "ResetDay does not change all-time expectancy");
  }

//+------------------------------------------------------------------+
//| MET-040..: day rollover and expectancy                           |
//+------------------------------------------------------------------+
void AnalyticsTest_MetricsRollover(CSMCTestRunner &t)
  {
   t.Suite("Analytics / PerformanceMetrics — day rollover");

   CPerformanceMetrics m;
   m.OnEquitySample(10000.0, ANA_T0);
   m.OnTradeClosed(-200.0, ANA_T0+ANA_MINUTE);     // -2% today
   t.CheckTrue(m.DailyLossLimitBreached(1.0), "MET-040",
               "2% loss breaches the 1% limit on day one");

   //--- next calendar day: counters reset, opening equity = first sample
   m.OnEquitySample(9800.0, ANA_T0+ANA_DAY);
   t.CheckNear(m.DailyRealisedPnl(), 0.0, SMC_TEST_EPS, "MET-041",
               "new day clears the daily realised P&L");
   t.CheckInt(m.TradesToday(), 0, "MET-042", "new day clears the trade counter");
   t.CheckNear(m.DayStartEquity(), 9800.0, SMC_TEST_EPS, "MET-043",
               "first equity sample of the new day is its opening equity");
   t.CheckFalse(m.DailyLossLimitBreached(1.0), "MET-044",
                "new day is not breached");
   t.CheckNear(m.Expectancy(), -200.0, SMC_TEST_EPS, "MET-045",
               "expectancy is all-time, not per day");
   t.CheckInt(m.ClosedTrades(), 1, "MET-046", "all-time closed trade counter survives rollover");

   //--- a losing day-two trade then breaches again against the new baseline
   m.OnTradeClosed(-150.0, ANA_T0+ANA_DAY+ANA_MINUTE);
   t.CheckTrue(m.DailyLossLimitBreached(1.0), "MET-047",
               "day two loss is measured against the day two baseline");
   t.CheckNear(m.Expectancy(), -175.0, SMC_TEST_EPS, "MET-048",
               "expectancy = (-200 + -150) / 2 = -175");
   t.CheckInt(m.ClosedTrades(), 2, "MET-049", "closed trade counter increments");
  }

//+------------------------------------------------------------------+
//| UI-001..: dashboard / chart-object enable gates                  |
//+------------------------------------------------------------------+
void AnalyticsTest_UiGates(CSMCTestRunner &t)
  {
   t.Suite("UI / Dashboard + ChartObjects — enable gates");

   CSMCConfig off;
   off.EnableDashboard=false;
   off.EnableChartObjects=false;

   CDashboard dash;
   t.CheckFalse(dash.Init(NULL, NULL), "UI-001", "dashboard rejects a NULL config");
   t.CheckTrue(dash.Init(&off, NULL), "UI-002",
               "dashboard init succeeds even when disabled");
   t.CheckFalse(dash.Enabled(), "UI-003", "disabled dashboard reports Enabled()=false");

   string rows[2];
   rows[0]="EURUSD  READY";
   rows[1]="XAUUSD  WAITING";
   dash.Update(rows);                       // must be a no-op
   dash.SetRow(0, "ignored");               // must be a no-op
   t.CheckInt(dash.Rows(), 0, "UI-004",
              "disabled dashboard creates no rows or chart objects");
   dash.Destroy();                          // must be safe with no objects

   CSMCConfig on;
   on.EnableDashboard=true;
   on.EnableChartObjects=true;

   CDashboard live;
   t.CheckTrue(live.Init(&on, NULL), "UI-005", "enabled dashboard initialises");
   t.CheckTrue(live.Enabled(), "UI-006", "enabled dashboard reports Enabled()=true");
   live.Destroy();                          // teardown without any Update

   CChartObjects objs;
   t.CheckFalse(objs.Init(NULL, NULL), "UI-010", "chart objects reject a NULL config");
   t.CheckTrue(objs.Init(&off, NULL), "UI-011",
               "chart objects init succeeds even when disabled");
   t.CheckFalse(objs.Enabled(), "UI-012", "disabled renderer reports Enabled()=false");

   //--- every draw call must be a silent no-op when disabled
   objs.DrawOrderBlock(1, "EURUSD", ANA_T0, ANA_T0+3600, 1.2000, 1.1000, OB_FRESH);
   objs.DrawOrderBlock(1, "EURUSD", ANA_T0, ANA_T0+3600, 1.2000, 1.1000, OB_MITIGATED);
   objs.DrawFvg(2, "EURUSD", ANA_T0, ANA_T0+3600, 1.2000, 1.1000, true, false);
   objs.DrawLiquidity(3, "EURUSD", 1.1000, LIQ_STATE_SWEPT);
   objs.DrawSweepMarker(4, "EURUSD", ANA_T0, 1.1000, true);
   t.CheckInt(objs.Tracked(), 0, "UI-013",
              "disabled renderer tracks no chart objects");
   objs.RemoveAll();                        // must not touch foreign objects
   objs.Destroy();
   t.CheckInt(objs.Tracked(), 0, "UI-014", "RemoveAll leaves no tracked objects");

   t.CheckTrue(objs.Init(&on, NULL), "UI-015", "enabled renderer initialises");
   t.CheckTrue(objs.Enabled(), "UI-016", "enabled renderer reports Enabled()=true");
   objs.Destroy();
  }

//+------------------------------------------------------------------+
//| Entry point                                                      |
//+------------------------------------------------------------------+
void RunAnalyticsTests(CSMCTestRunner &t)
  {
   AnalyticsTest_JournalBasics(t);     // JRN-001..034
   AnalyticsTest_JournalStats(t);      // JRN-040..053
   AnalyticsTest_SignalLogger(t);      // SIG-001..030
   AnalyticsTest_SignalExplain(t);     // SIG-040..050
   AnalyticsTest_MetricsEquity(t);     // MET-001..016
   AnalyticsTest_MetricsDailyGate(t);  // MET-020..039
   AnalyticsTest_MetricsRollover(t);   // MET-040..049
   AnalyticsTest_UiGates(t);           // UI-001..016
  }

#endif // SMC_TEST_ANALYTICS_MQH
//+------------------------------------------------------------------+
