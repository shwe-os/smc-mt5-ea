# PHASE 5D — FAILURE TESTS (matrix and honest status)

**Rule applied:** a mock test is not proof of broker behaviour. Every row says
which evidence type exists.

Evidence: executed unit/acceptance suite **2,305/2,305 passed**
(`build/phase4/baseline/unit_test_report_2305.txt`).
`build/phase5/failure-tests/STATUS.txt` records that no real-broker failure
injection was performed.

| Scenario | Evidence type | Status |
|---|---|---|
| Order accepted (normal path) | mock (`EXE-PATH`, `EXE-FILL`) | PASS (mock) |
| Order rejected by broker | mock retcode mapping (`EXE-PATH`) | PASS (mock) |
| Invalid stops / stop distance | `EXE-STOP` | PASS (mock) |
| Invalid volume / step rounding / min-lot-over-budget | `EXE-VOL` | PASS (mock) |
| Insufficient margin | validator gate (mock) | PASS (mock) |
| Market closed | validator gate (mock) | PASS (mock) |
| Off quotes / requote | mock mapping only | PARTIAL (mock) |
| Partial fill | mock fill logic | PARTIAL (mock) |
| Delayed fill | mock | PARTIAL (mock) |
| Multiple deals for one order | transaction handler mock | PARTIAL (mock) |
| Duplicate transaction callback | dedupe/marker logic | PASS (mock) |
| Network disconnection during submit | **NOT TESTED** | NOT RUN |
| Terminal restart after submit / after partial fill | journal round-trip only (`EXE-REC`) | PARTIAL (mock) |
| Manual position closure / manual SL change | reconcile logic (mock) | PARTIAL (mock) |
| Broker SL/TP rejection | `ProtectOrClose` path (mock) | PASS (mock) |
| Close failure | `ProtectOrClose` (mock) | PASS (mock) |
| Reconciliation after missing transaction event | `Reconcile` (mock) | PARTIAL (mock) |
| Real broker acceptance / rejection / slippage | **NONE** | **NOT TESTED** |

## Explicit non-claims

* No real order was submitted, so **no broker-dependent behaviour is proven**.
* The failure-injection harness required by the brief (fault injection against a
  demo account, repeated restart/reconciliation cycles) was **not built**; only
  the existing unit/mock coverage was executed.
* `OnTradeTransaction` integration is exercised only through mock transaction
  objects.

## Required next step

1. Build the deterministic execution harness with injectable broker responses
   (accepted, rejected, partial, duplicate, timeout, disconnect).
2. Run the full matrix against the demo account **only after Phase 5E and explicit
   human approval**, and record every request/response/ticket.
