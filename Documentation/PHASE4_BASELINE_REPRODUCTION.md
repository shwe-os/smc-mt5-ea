# PHASE 4A — BASELINE REPRODUCTION

**Purpose:** independently reproduce the Phase 3 baseline from the current sources
*and* the current artefacts before any Phase 4 research begins.

**Environment:** MT5 terminal build 6380 on Windows 11, Exness-MT5Trial7 demo
(account identity redacted in the public documents), data exported from that
terminal through the MetaTrader5 Python IPC bridge in Phase 2A (SHA-256s frozen in
`build/phase2/data_manifest.json`).

**Change control:** branch `phase4-quant-validation`, base commit **8fe808c**
(`main`). Nothing in Phase 4 is committed; the tree was clean at the start.

---

## 1. What was executed

```powershell
tools/win/phase4_baseline_reproduce.ps1 -RunName P4_baseline
```

It performs, in order:

1. `tools/win/sync_mql5.ps1` — mirror repo MQL5 tree into the terminal data folder;
2. compile every delivered program with MetaEditor64 (log inspected, not just exit code);
3. execute the full unit/acceptance suite in the Strategy Tester (Math calculations);
4. execute the replay with the **exact Phase 3 configuration**:
   `from=2026.06.10 00:00`, `to=2026.12.10 00:00`, `XAUUSD,EURUSD`, M15/M1/H4,
   Type 1 + Type 2, Type 3 off, session gate on, `rearmAfterTerminalState=true`,
   `simulateCampaignLifecycle=false`, `type2Diagnostics=false`;
5. copy every artefact to `build/phase4/baseline/`.

## 2. Results

| Check | Result | Evidence |
|---|---|---|
| `SMC_MultiSymbol_EA.mq5` | **0 errors, 0 warnings** | `build/phase4/baseline/compile_results.txt` |
| `SMC_UnitTestRunner.mq5` | **0 errors, 0 warnings** | same |
| `SMC_ReplayRunner.mq5` | **0 errors, 0 warnings** | same |
| `SMC_Phase2_ReplayEA.mq5` | **0 errors, 0 warnings** | same |
| Executed assertions | **2,204 / 2,204 passed, 0 failed** | `build/phase4/baseline/unit_test_report.txt` |
| Replay run | `RUN_OK`, 367,708 evaluations, 2 approved signals, 34,354 rejections, 249,897 transitions | `run_report.txt` |
| Determinism vs Phase 3 artefacts | **DETERMINISTIC** | `determinism_vs_phase3.txt` |

### 2.1 Byte-for-byte comparison with the Phase 3 evidence

`tools/phase2/compare_runs.py --run-a build/phase3/raw_validation --run-b build/phase4/baseline`
(`determinism_vs_phase3.txt`):

| Artefact | Result | SHA-256 (both runs) |
|---|---|---|
| `signals.tsv` | **IDENTICAL** | `3549eb43…f7f35b0c` |
| `state_transitions.tsv` (28,369,150 B) | **IDENTICAL** | `d3399a81…ed988fa3` |
| `rejections.tsv` (3,603,378 B) | **IDENTICAL** | `39ed5490…6fcd5ed7` |
| `counters.tsv` | **IDENTICAL** | `961081f5…b088b108eb` |
| `summary.txt` | identical after normalising the run-folder label (the only difference is the `outputDir` / `files_written_to` echo) | — |

**Verdict: the Phase 3 baseline is reproducible from the current sources, and the
decision artefacts are byte-identical.** No silent baseline change.

### 2.2 Research-layer isolation check

The Phase 4 research flags (`simulateCampaignLifecycle`, `type2Diagnostics`,
`campaignHorizonBars`) were added to the replay config in this phase. To prove
they cannot change the production-path replay when off, a second run with the
flags explicitly off was compared with the baseline
(`determinism_after_research_layer.txt`):

| Artefact | Result |
|---|---|
| `signals.tsv`, `state_transitions.tsv`, `rejections.tsv`, `counters.tsv` | **IDENTICAL** |
| `summary.txt` | identical after normalising the run-folder label |

## 3. Differences from the Phase 3 report

None in the decision artefacts. The Phase 3 documents remain authoritative for
Phase 3; nothing was overwritten (`build/phase3/` untouched). The Phase 4
artefacts live under `build/phase4/`.

## 4. What this does NOT establish

* That the strategy is profitable, stable, or out-of-sample valid.
* That the two Phase 3 approvals are representative (they are n=2).
* That the research-layer campaign lifecycle produces production-valid signals —
  it is explicitly an analysis layer (see `PHASE4_CAMPAIGN_LIFECYCLE.md`).
* Broker execution behaviour (Phase 5).
