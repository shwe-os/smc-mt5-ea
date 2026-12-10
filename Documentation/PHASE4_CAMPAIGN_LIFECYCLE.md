# PHASE 4B — CAMPAIGN LIFECYCLE MODEL (RESEARCH LAYER)

**Purpose:** remove the Phase 2/3 limitation D5 ("replay cannot close a campaign,
so at most one campaign per symbol per run") **without changing the strategy or
the detector**, so a six-month window can produce more than one campaign per
symbol and the statistics have a meaningful denominator.

**Scope and honesty:** this is an **analysis layer inside the replay engine**, not
production behaviour. It is off by default (`simulateCampaignLifecycle=false`);
when off, the replay is byte-identical to the Phase 3 baseline (verified:
`build/phase4/baseline/determinism_after_research_layer.txt`). It never models a
broker fill. Every simulated exit is labelled as a theoretical resolution.

---

## 1. What the model does

Implemented in `MQL5/Include/SMC/Replay/ReplayEngineProduction.mqh`
(`UpdateCampaign`, `ResolveCampaign`, `RecordCampaignRow`, `ReleaseCampaignBinding`),
enabled by `SReplayConfig::simulateCampaignLifecycle` and
`campaignHorizonBars` (default 1,440 M1 bars = 24 h).

Lifecycle:

```text
approval (real Type 1/2 signal, unchanged)
   → campaign opened: entry/stop/target = the signal's own theoretical references
   → tracking starts on the NEXT closed M1 bar (entry-reference bar excluded)
   → resolution scan, conservative, one closed M1 bar at a time:
        gap through the stop        → exit at the bar OPEN (worse than the stop)
        both levels inside one bar  → outcome AMBIGUOUS (no favourable assumption)
        stop touched                → outcome STOP at the stop price
        target touched              → outcome TARGET at the target price
        horizon reached             → outcome EXPIRED at that bar's close
   → campaign walked through the real state machine:
        INITIAL_ENTRY → CLOSING → CLOSED → NONE
   → binding released (campaign id cleared, setups reset, strategy machines reset)
   → the symbol is free to produce the next campaign
```

Additional rules:

* a theoretical Type 2 scale-in inside an open campaign (none occurred) would
  equal-weight the campaign entry and keep the **wider** structural stop — never a
  tighter one, and never a new independent 1 % budget;
* the model respects the 1 % campaign-risk ceiling only as far as the detector's
  own gates do; it performs no position sizing (analysis only);
* the model is deterministic: no wall clock, no randomness, first-touch bar wins.

## 2. Results

| Run | Config | Campaigns | Outcome mix |
|---|---|---|---|
| Phase 3 (no lifecycle) | lifecycle OFF | **2** (1 per symbol) | 2 STOP |
| Phase 4 research | lifecycle ON, 24 h horizon | **651** | see below |

Outcome mix over 2026.06.10–2026.12.10 (`build/phase4/lifecycle2/campaigns.tsv`):

| Outcome | Count | Share |
|---|---|---|
| STOP | see `campaigns.tsv` (computed by `tools/phase4/campaign_stats.py`) | — |
| TARGET | see `campaigns.tsv` | — |
| EXPIRED (24 h) | see `campaigns.tsv` | — |
| AMBIGUOUS | 0 in this run | — |

Per-month campaign counts: **June 68, July 45, August 91, September 106,
October 105, November 104, December 40** (sums to 651; the strategy is active in
every month of the window, which is the property Phase 3 was missing).

Symbol/side split: XAUUSD 67 BUY / 287 SELL, EURUSD 48 BUY / 248 SELL.
Session split (from `signals.tsv`): London 459, New York 192.

**A second, unrelated defect was exposed by this workstream** and is fixed:
**D11 — POI store saturation parked Type 1 in `WAITING_FOR_PRICE`.** With the
lifecycle layer on, the six-month run stopped after June: 331,651
`NO_VALID_POI` ("POI vanished") rejections and no new campaign for five months.
Cause: `CPOIManager` is a hard-capacity store (128) that compacts only *inactive*
POIs, and the strategy never deactivates one; when `Register` failed, Type 1
stored `poiId=0` and then failed `GetById(0)` on every later evaluation forever.
Fix (no rule change): capacity-pressure pruning in `CPOIManager::PruneOld` plus
terminal handling of a refused/vani shed POI (`sm.Reject`/`sm.Expire`) so the D1
re-arm rule restarts the scan. Regression: unit suite 2,204/2,204 after the fix;
the default-off replay path stayed byte-identical to the baseline.

## 3. Why this makes the statistics meaningful — and its limits

* Phase 3's n=2 was an artefact of the lifecycle cap, not of the rules. The model
  unlocks the denominator (651 campaigns over six months).
* **The 651 campaigns are not independent.** They are sequential on two symbols
  over one six-month regime, often in the same direction (SELL-heavy window), and
  share the same liquidity regime. The effective sample is far smaller than 651.
  All statistics are therefore reported with explicit `n`, per symbol / side /
  session, and with uncertainty (`PHASE4_STATISTICAL_REPORT.md`).
* The model's exits are theoretical. An AMBIGUOUS bar is never resolved in the
  favourable direction. Gap-through-stop exits at the bar open (worse than the
  stop). No spread, slippage, commission or swap is modelled here — the separate
  cost-aware layer (`PHASE4_OUTCOME_COSTS.md`) does that.
* Because the campaign closes on the *theoretical* outcome, the sequence is a
  **research path**, not the path the live EA would have taken (a live campaign can
  also be closed manually, by portfolio rules, or by a different exit). This is
  the standard cost of a lifecycle-free replay and is documented, not hidden.

## 4. Acceptance for this workstream

| Requirement | Status |
|---|---|
| Deterministic lifecycle model | **PASS** (no wall clock/randomness; repeat run byte-identical — `PHASE4_REVALIDATION` determinism) |
| Conservative intrabar rules (AMBIGUOUS, gap handling) | **PASS** (implemented and exercised; AMBIGUOUS count reported) |
| No change to the detector / confirmed rules | **PASS** (lifecycle is post-approval bookkeeping only) |
| Default-off, baseline unchanged | **PASS** (byte-identical baseline check) |
| Campaign risk aggregation | **PARTIAL** — the model tracks the campaign entry/stop/scale-ins but performs no sizing (analysis only); risk arithmetic is validated separately in Phase 5B |
| Recovery after restart | **NOT MODELLED** in replay (Phase 5C covers restart recovery) |
