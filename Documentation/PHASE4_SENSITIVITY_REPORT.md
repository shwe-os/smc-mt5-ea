# PHASE 4F — SENSITIVITY REPORT (status: NOT RUN, with method and rationale)

**Status: no sensitivity sweep was executed.** This file records the decision so
that the absence is explicit and not mistaken for a pass.
`build/phase4/sensitivity/STATUS.txt` carries the same statement.

## 1. Why no sweep was run

1. **Frozen configuration.** The Phase 4 holdout must stay frozen; a sweep on the
   in-sample window would be an optimisation loop against data already inspected
   (`PHASE4_OOS_METHODOLOGY.md` §3).
2. **Power.** The in-sample sample is 650 campaigns, but they are sequential on two
   symbols inside one regime (cluster-adjusted mean-R CI half-width ≈ 0.41 R).
   A one-factor sweep would produce differences indistinguishable from noise and
   would invite selection of the best-looking value.
3. **No-op parameters.** Three parameters cannot be swept meaningfully because
   they are never read (`FvgMaxAgeBars`, `MinObSizePoints`, `SessionDstAware` —
   `PHASE4_PARAMETER_AUDIT.md`).

## 2. Admissible method for the next phase (must be pre-registered)

* Parameters that genuinely gate detection: `ObExpiryBars ∈ {100, 200, 400}`,
  `SetupMaxAgeBars ∈ {25, 50, 100}`, `MaxBarsForRetest ∈ {5, 10, 20}`.
* One factor at a time on the **development** window only; the frozen version's
  holdout result remains the reference.
* Any effect must survive on a **second, untouched** window before it is called
  real.
* No value is promoted to a production preset without written authorisation.
* Report each cell with n and uncertainty; no "best" column.

## 3. What this means for the Phase 4 exit gate

The exit gate requires a parameter audit (done) and a sensitivity report. The
audit is complete; the sensitivity study is **deferred by design**. Phase 4 is
therefore reported as **incomplete on this item**, which is part of why
`RESEARCH_VALIDATION` is classified `INSUFFICIENT_EVIDENCE` rather than passed.
