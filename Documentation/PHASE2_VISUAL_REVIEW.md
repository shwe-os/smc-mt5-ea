# PHASE 2 — VISUAL REVIEW PACKAGE (2G)

**Status: chart-review records produced; interactive chart inspection NOT claimed.**
Static artefacts cannot prove that a chart "looks right". What this package does
is give an exact, reproducible locator and level set for every approved signal so
the charts can be inspected in an interactive MetaTrader session. Any statement
about visual quality must come from that manual inspection, not from this file.

---

## 1. How to inspect a record in MT5

1. Open the broker symbol that produced the data (**exact broker name**):
   * XAUUSD records → chart symbol **`XAUUSDm`** (research label XAUUSD)
   * EURUSD records → chart symbol **`EURUSDm`** (research label EURUSD)
2. Attach a **M15** chart and go to the record's `time` (broker server clock).
   Open an additional **M1** chart for the `entryBarTime` bar and the OB/retest
   detail.
3. Draw the level set given below (MetaTrader: Insert → Lines → Horizontal Line).
4. Cross-check the chain: H4 bias → M15 POI → swept liquidity → M1 sweep candle →
   M1 breakout close → M1 OB zone → retest candle → entry/stop/target.
5. Note the clock convention: all timestamps in the artefacts are the terminal's
   **server clock** (UTC for this broker). The session label in the TSV is
   already resolved to Europe/London or America/New_York.

A machine-readable index is `build/phase2/visual_review_index.tsv`
(one row per approved signal, 22 columns: ids, symbol, strategy, side, session,
decision time, entry bar, entry/stop/target, bias, POI bounds, sweep level/time,
OB time/range, BOS/CHoCH times).

---

## 2. Reviews

### VR-01 — signalId 1

| Field | Value |
|---|---|
| Symbol (broker) | **XAUUSDm** (CSV label XAUUSD) |
| Strategy / side | TYPE_1_CONSERVATIVE / **SELL** |
| Session | NEWYORK (decision instant inside 08:30–17:00 America/New_York) |
| Decision time (server) | **2026.06.10 15:48:00** |
| Entry reference bar | M1 **2026.06.10 15:47:00**, close **4121.576** |
| HTF bias | H4 **BEARISH** (bias bar 2026.06.10 08:00) |
| POI (M15 OB) | lower **4173.680**, upper **4186.372**, registered 2026.06.10 13:45 |
| Confluence (liquidity) | previous high **4130.902**, swept 2026.06.10 15:46 (M1) |
| M1 sweep candle | 2026.06.10 15:46 — previous HIGH sweep, close back below the level |
| Breakout confirmation | close beyond **4121.971** on 2026.06.10 15:47 (BOS close-only) |
| CHoCH reference | internal structure CHOCH at 2026.06.09 19:30 |
| Entry OB (M1) | candle 2026.06.10 15:46; high **4130.985**, low **4126.088**; state FRESH; touchCount 0 |
| Retest | M1 bar 2026.06.10 15:47 wicked the zone and closed back beyond it |
| Theoretical entry | **4121.576** |
| Structural stop | **4130.985** (OB high for a SELL) |
| Target reference | **4173.680** — **on the wrong side of the entry** (see below) |
| Subsequent price (context only) | next 1,440 M1 bars high 4135.245 / low 4023.773 |

**What to look for on the chart:** the M15 supply POI above price, the previous
high taken out at 15:46 with an immediate close back below it, the M1 bullish
breakout candle closing below 4121.971, the small M1 supply OB at 4130.985 /
4126.088, and the retest of that OB on 15:47 whose close is the entry reference.

**Known defect to observe while inspecting:** for a SELL the target (4173.680)
is *above* the entry (4121.576). It is the POI's lower edge, i.e. the structural
"opposite edge" rule of `CType1Conservative::ComputeTarget`, but price had
already left the POI before the M1 retest. The detector is internally consistent
(stop above entry, both derived from the OB); the **target is not a profit
target** on this occasion. This is reported as finding **D2** in
`PHASE2_SIGNAL_ANALYSIS.md` and the outcome layer refuses to compute R statistics
for it (`PHASE2_OUTCOME_ANALYSIS.md`).

---

## 3. Review status and honesty statement

| Item | Status |
|---|---|
| Chart-review record per approved signal | **DONE** (1 of 1) |
| Machine-readable review index | **DONE** — `build/phase2/visual_review_index.tsv` |
| Interactive chart inspection in MT5 | **NOT DONE in this session** — requires a human at an interactive terminal |
| Visual confirmation of structure/POI/sweep/OB drawings | **NOT CLAIMED** |
| Visual confirmation of any outcome | **NOT CLAIMED** |

The Phase 1 renderer (`CChartObjects`) is unrelated to this package: it is the
live EA's on-chart annotation feature and was validated in Phase 1 by logic tests
(`VIS-001…VIS-009`), which is also not a visual claim.

**No visual validation is asserted anywhere in Phase 2.** The records exist so it
can be performed quickly and unambiguously.
