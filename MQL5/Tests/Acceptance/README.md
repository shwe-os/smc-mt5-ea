# Acceptance Tests — index

The specification's acceptance tables (§4.1–4.5) are implemented as executable MQL5 tests under
`../Unit/`. They all run in a single pass via `Experts/SMC/Tests/SMC_UnitTestRunner.mq5`, driven by
`tools/mql_run_tester.sh` (see `Documentation/INSTALLATION_AND_TESTING.md`).

| Spec table | Suite file | ID prefixes |
|---|---|---|
| 4.1 Core mechanical | `../Unit/Test_Structure.mqh`, `../Unit/Test_Liquidity.mqh`, `../Unit/Test_Zones.mqh` | STR-001…STR-020, FVG-*, OBX-*, POI-* |
| 4.2 Entry strategies | `../Unit/Test_Strategies.mqh` | T1-SEQ, T1-NOSWEEP, DIR, SIG, CAMP-SEQ, BLOCK, VOL |
| 4.3 Risk engine | `../Unit/Test_Risk.mqh` | RISK-001…RISK-012, RISK-ROUND |
| 4.4 Sessions | `../Unit/Test_Sessions.mqh` | SES-001…SES-008, SES-BOUND |
| 4.5 Multi-symbol & execution | `../Unit/Test_Execution.mqh` (+ `../Integration/README.md` for broker-bound cases) | EXE-004, EXE-009, EXE-012, EXE-STOP, EXE-VOL, EXE-FILL, EXE-PATH, EXE-REC, EXE-TX |

## Gates

* **Gate A — mechanical correctness:** STR suite (mechanism), T1/DIR suites (sequence).
* **Gate B — risk and execution:** RISK suite + EXE-004/009/012/STOP/VOL.
* **Gate C — multi-symbol:** design-verified (`CSymbolContext` isolation); live multi-symbol tester
  run outstanding.
* **Gate D — reliability:** persistence round-trip executed; live restart/reconnect outstanding.
* **Gate E — strategy validation:** requires a connected terminal (real ticks, visual, out-of-sample,
  demo forward test) — **not performed**.

Concrete results are recorded in `Documentation/VALIDATION_STATUS.md`.
