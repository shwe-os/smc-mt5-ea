//+------------------------------------------------------------------+
//|                                        SMC_UnitTestRunner.mq5    |
//|                                                                  |
//|  Executable unit-test harness for the SMC mechanical engines.      |
//|                                                                  |
//|  HOW IT RUNS (this is how the test suite is actually executed):    |
//|    The EA runs inside the MT5 Strategy Tester in "Math calculations"|
//|    mode. OnInit() executes every suite synchronously against       |
//|    synthetic bar fixtures (no broker connection, no market data),   |
//|    writes the report to the terminal COMMON files folder and then   |
//|    returns INIT_FAILED so the test run terminates immediately.      |
//|                                                                  |
//|  Driver: tools/mql_run_tester.sh 'SMC\Tests\SMC_UnitTestRunner'    |
//|          smc_unit_test_report.txt 300 EURUSD M15 3                 |
//|                                                                  |
//|  The report is TAB/plain text; a non-zero FAILED count means the    |
//|  suite failed. Nothing here fabricates a result: every assertion is |
//|  evaluated by running this code.                                   |
//+------------------------------------------------------------------+
#property copyright "SMC Multi-Symbol EA"
#property version   "1.00"
#property strict

#include <SMC/Core/TestFramework.mqh>
#include <SMC/Tests/Unit/Test_Structure.mqh>
#include <SMC/Tests/Unit/Test_Liquidity.mqh>
#include <SMC/Tests/Unit/Test_Zones.mqh>
#include <SMC/Tests/Unit/Test_Execution.mqh>
#include <SMC/Tests/Unit/Test_Analytics.mqh>
#include <SMC/Tests/Unit/Test_Risk.mqh>
#include <SMC/Tests/Unit/Test_Sessions.mqh>
#include <SMC/Tests/Unit/Test_Strategies.mqh>
#include <SMC/Tests/Unit/Test_StrategyGaps.mqh>
#include <SMC/Tests/Unit/Test_RiskExit.mqh>
#include <SMC/Tests/Unit/Test_Runtime.mqh>
#include <SMC/Tests/Unit/Test_Visual.mqh>
#include <SMC/Tests/Unit/Test_Replay.mqh>
#include <SMC/Tests/Unit/Test_ReplaySession.mqh>
#include <SMC/Tests/Unit/Test_ReplayProduction.mqh>
#include <SMC/Tests/Unit/Test_Phase3Fixes.mqh>
#include <SMC/Tests/Unit/Test_SymbolResolver.mqh>

#define SMC_REPORT_FILE "smc_unit_test_report.txt"

//--- write the accumulated report to the shared COMMON files folder so the
//--- harness can read it no matter which tester agent executed the run
bool WriteCommonReport(CSMCTestRunner &t)
  {
   int h=FileOpen(SMC_REPORT_FILE, FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON);
   if(h==INVALID_HANDLE)
     {
      Print("TEST RUNNER: cannot open report file, error=",GetLastError());
      return false;
     }
   int n=t.LineCount();
   for(int i=0; i<n; i++)
      FileWrite(h, t.Line(i));
   FileClose(h);
   return true;
  }

int OnInit()
  {
   CSMCTestRunner t;
   t.SetEcho(false);
   t.Begin();

   Print("=== SMC UNIT TEST RUN START ===");

   //--- mechanical core (spec §13 / acceptance tables)
   RunStructureTests(t);
   RunLiquidityTests(t);
   RunZoneTests(t);
   RunExecutionTests(t);
   RunAnalyticsTests(t);
   RunRiskTests(t);
   RunSessionTests(t);
   RunStrategyTests(t);
   RunStrategyGapTests(t);
   RunRiskExitTests(t);
   RunRuntimeTests(t);
   RunVisualTests(t);
   RunReplayTests(t);
   RunReplaySessionTests(t);
   RunReplayProductionTests(t);
   RunPhase3FixTests(t);
   RunSymbolResolverTests(t);

   t.End();

   bool written=WriteCommonReport(t);

   Print("=== SMC UNIT TEST RUN END: total=",t.Total(),
         " passed=",t.Passed()," failed=",t.Failed(),
         " reportWritten=",(written?"yes":"no")," ===");

   // Stop the tester immediately: the whole suite has already executed.
   return(INIT_FAILED);
  }

void OnTick() { }
//+------------------------------------------------------------------+
