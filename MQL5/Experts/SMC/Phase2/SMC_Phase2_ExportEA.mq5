//+------------------------------------------------------------------+
//| SMC_Phase2_ExportEA.mq5                                          |
//| Phase 2A data intake - Strategy-Tester driver.                    |
//|                                                                  |
//| The /config startup-SCRIPT mechanism does not initialise scripts  |
//| on this terminal build (documented in PHASE2_DATA_READINESS.md),  |
//| so the export runs as an EA inside the Strategy Tester in "Math   |
//| calculations" mode: OnInit() performs the export and returns      |
//| INIT_FAILED to stop the tester immediately afterwards.            |
//|                                                                  |
//| READ-ONLY: no orders, no history modification, no synthetic data. |
//+------------------------------------------------------------------+
#property copyright "SMC Multi-Symbol EA - Phase 2A data intake"
#property version   "1.00"
#property description "Exports real terminal bars to the replay CSV contract (read-only)."
#property strict

#include <SMC/Phase2/DataExport.mqh>

//--- exported window (server time). Phase 2A research window: six months.
#define SMC_P2_FROM "2026.06.10 00:00"
#define SMC_P2_TO   "2026.12.10 00:00"

int OnInit()
  {
   SExportConfig cfg;
   cfg.symbolsCsv     = _Symbol;   // tester agent: only the tested symbol has data
   cfg.from           = StringToTime(SMC_P2_FROM);
   cfg.to             = StringToTime(SMC_P2_TO);
   cfg.replayDir      = "SMC\\replay";
   cfg.phase2Dir      = "SMC\\phase2";
   cfg.waitPerChunkSec= 180;
   cfg.skipExisting   = true;
   cfg.testerMode     = true;

   //--- the tester needs a moment before the symbol list is usable
   for(int i = 0; i < 30 && AccountInfoInteger(ACCOUNT_LOGIN) <= 0; i++) Sleep(1000);

   string status = SMCPhase2RunExport(cfg);
   Print("PHASE2_EXPORT_STATUS ", status);

   //--- stop the tester immediately: the export needs no simulated ticks
   return INIT_FAILED;
  }
//+------------------------------------------------------------------+
