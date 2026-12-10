# PHASE 4G — VISUAL VALIDATION STATUS

**Status: NOT DONE (interactive MT5 chart inspection was not performed).**
This document is intentionally explicit: nothing here claims visual validation.

## 1. What was produced instead (so the review can be done quickly)

| Item | Path |
|---|---|
| Chart-review index for every approved signal of the official Phase 3 run | `build/phase2/visual_review_index.tsv` (1 row) |
| Chart-review index for the 651 Phase 4 research signals | `build/phase4/lifecycle2/visual_review_index.tsv` |
| Per-signal evidence chain (42 columns: POI, sweep, BOS/CHoCH, OB zone/state/touch, retest, entry/stop/target) | `signals.tsv` / `campaigns.tsv` in the run folders |
| Phase 3 review record with the exact level set for the one official signal | `Documentation/PHASE2_VISUAL_REVIEW.md` |
| Rejection evidence sample for Type 2 | `build/phase4/type2/type2_diagnostics.tsv` |

## 2. Interactive checklist (to be executed by a human in MT5)

For each reviewed signal open the **exact broker symbol** (`XAUUSDm` /
`EURUSDm`), M15 chart at the decision time, plus an M1 chart at the entry bar:

1. H4 external structure matches `htfBias` and `htfBiasTime`.
2. M15 POI (OB) zone matches `poiUpper/poiLower/poiTime`.
3. Liquidity level matches `sweepLevel`; sweep candle time matches `sweepTime`
   and the wick-through + close-back rule is visible.
4. BOS/CHoCH confirmation is a **close** beyond the level (no wick-only break).
5. M1 entry OB matches `obTime/obHigh/obLow`; OB is full-wick and **untouched**
   at the approval instant (`obState=FRESH`, `obTouchCount=0`).
6. Retest candle is `entryBarTime` and its close equals `entryPrice`.
7. Stop/target are on the correct sides (BUY: stop<entry<target; SELL:
   target<entry<stop).
8. Session label matches the clock (08:00–16:30 London / 08:30–17:00 New York).
9. For rejected/expired setups: the reason in `rejections.tsv` is visible on the
   chart (no fresh OB, no retest close, wrong-side stop, session closed ...).

## 3. Honest statement

* No interactive chart was opened in this session (headless evaluation). The
  Phase 1 renderer tests (`VIS-001…009`) verify *drawing logic*, not visual
  correctness, and are not a substitute.
* Therefore **no visual sign-off exists**. Any statement that the drawings
  "look right" would be unsupported.
* The records above exist so the inspection is mechanical and reproducible:
  same symbol, same timestamps, same level set, same expected outcome.
