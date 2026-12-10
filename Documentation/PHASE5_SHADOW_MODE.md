# PHASE 5E — SHADOW MODE (status: NOT RUN; design specified)

**Honest status:** shadow mode was **not run** in this session. No continuous
observation period was recorded, so no observation count, session count or day
count can be reported. What exists is (a) the structural precondition that the EA
runs analysis-only by default, and (b) the recorder specification below.

## 1. What already exists

* `InpEnableTrading = false` is the default: the EA runs the full analysis path
  and **never sends an order**. This is the production "shadow" precondition.
* `CSignalLogger` writes structured signal records (strategy, side, ids,
  timestamps, evidence chain, rejections) and the dashboard renders state.
* `COrderValidator::Validate` produces the exact broker preflight verdict for a
  would-be order, without sending it.
* The risk engine produces the would-be volume, risk and margin figures
  (`SRiskPlan`).

So a shadow run is *operationally possible today* (attach the EA to an
`XAUUSDm`/`EURUSDm` chart with `InpEnableTrading=false`), but the brief requires a
**dedicated, durable shadow recorder** with a fixed observation period. That
recorder is not implemented.

## 2. Recorder specification (required before a shadow claim)

A shadow-mode record must capture, per would-be entry:

```
signal timestamp · signalId · strategy · symbol · side
entry reference · structural stop · structural target
spread at the decision instant
theoretical volume (from the risk engine) · expected risk (money and %)
expected margin (OrderCalcMargin) · broker preflight verdict (pass/fail + reason)
would-submit decision · rejection reason (if any)
symbol mapping used (label -> resolved broker symbol)
later price movement (MFE/MAE) so the record can be scored without fills
```

Outputs: `build/phase5/shadow/shadow_signals.tsv`, `shadow_rejections.tsv`,
`shadow_summary.txt` with the exact observation period, number of decision
instants, sessions and days, and an explicit "NOT STATISTICALLY SUFFICIENT"
statement for short runs.

## 3. What would be needed to complete Phase 5E

1. Implement the recorder above (EA-side, gated by an input, writes to
   `MQL5/Files` or Common).
2. Run the EA continuously on the demo terminal for a stated period (weeks, not
   minutes) with Type 1 only, Type 2/3 disabled, `InpEnableTrading=false`.
3. Verify from the terminal log that **no order was sent** during the period
   (`OnTradeTransaction` count = 0, no deals).
4. Report observations with their denominators; do not call a short run
   sufficient.

## 4. Why it was not done here

The session was a headless engineering/validation run with an interactive MT5
terminal available only through the Strategy Tester. Continuous shadow operation
requires a long wall-clock period and a dedicated recorder; claiming it from a
few replay runs would be dishonest. **Status: NOT RUN.**
