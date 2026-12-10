# Integration Tests (broker-dependent)

These cases cannot run on a machine without a synchronised MetaTrader 5 connection, because they
exercise real broker behaviour (partial fills, rejections, SL modification failures, live history).

They are **not** faked. Each one is either:

* implemented as a broker-free logic test in `../Unit/` where the decision logic allows it, or
* listed here as an outstanding integration case with the exact scenario to run once a terminal is
  connected.

## Mapping to the specification's acceptance table (4.5)

| ID | Scenario | Status |
|---|---|---|
| EXE-001 | XAUUSD and EURUSD receive independent ticks | Design: per-symbol `CSymbolContext` + `OnTimer` scan. Live verification outstanding. |
| EXE-002 | EURUSD candle advances before XAUUSD | Design: per-symbol bar-time detection only. Live verification outstanding. |
| EXE-003 | One symbol's history unavailable → only that symbol blocked | Implemented (`HistoryReady()` per slot → `REJ_HISTORY_NOT_READY`). Live verification outstanding. |
| EXE-004 | Duplicate signal → only one campaign entry | **Executed** (`Test_Execution.mqh`, `EXE-004`). |
| EXE-005 | Order rejected by broker → logged, no phantom position | Implemented (retcode mapping, no local position creation). Live verification outstanding. |
| EXE-006 | Partial fill → actual deal quantity reconciled | Implemented (`TradeTransactionHandler`, fill-ratio risk scaling). Live verification outstanding. |
| EXE-007 | Terminal restart with open position → recovered | Persistence round-trip **executed** (`EXE-REC`); live restart outstanding. |
| EXE-008 | Reconnect during execution → no duplicate order | Implemented (`CSMCSignalDeduper` + `ClaimScaleInMarker`). Live verification outstanding. |
| EXE-009 | Spread exceeds limit → rejected | **Executed** (`EXE-009`). |
| EXE-010 | Insufficient margin → rejected | Implemented (`OrderCalcMargin` gate). Live verification outstanding. |
| EXE-011 | Stop modification rejected → safe failure handling | Implemented (`ProtectOrClose`). Live verification outstanding. |
| EXE-012 | Foreign magic → EA ignores the position | **Executed** (`EXE-012`). |

## How to run the outstanding cases

1. Connect the terminal to a demo account with history for the configured symbols.
2. Attach the EA to a chart with `InpEnableTrading=true` and a validating configuration.
3. Use the MT5 Strategy Tester in *Every tick* (or *real ticks*) mode for EXE-005/006/010/011.
4. For EXE-001/002/003/007/008, run the EA live on a demo account and force a terminal restart /
   network interruption while a campaign is open; verify the Experts log reports
   `RECOVERY_REQUIRED` where appropriate and never duplicates a position.
