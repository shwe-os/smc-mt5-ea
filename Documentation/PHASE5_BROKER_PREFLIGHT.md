# Phase 5A — Broker / Account Preflight

Snapshot of the live terminal that Phase 5A (and every later phase) must be
validated against. **No secret is reproduced in this document:** the account
login is masked and no credentials, tokens or server passwords appear here.

| Field | Value |
|---|---|
| Document status | Phase 5A deliverable — derived from a captured snapshot, reviewed by the lead |
| Snapshot source | `build/phase5/preflight/preflight.json` (capture, not re-captured) |
| Snapshot captured (UTC) | 2026.12.10 06:13:28 |
| Capture origin | LIVE terminal (MetaTrader 5, build 6380), no synthetic data |
| Symbols covered | `XAUUSDm` (research label `XAUUSD`), `EURUSDm` (research label `EURUSD`) |
| Account type | **DEMO** (`trade_mode = 0`) |
| Trading state at capture | Terminal trade permission **OFF**; account permission ON |
| Related documents | `PHASE5_SYMBOL_MAPPING.md` (resolution policy), `PHASE2_DATA_READINESS.md` (history), `PHASE1_FINDINGS.md` (P1-26) |

---

## 1. Purpose

The EA is validated on research labels (`XAUUSD`, `EURUSD`) that this broker
does **not** expose: the broker's symbols are `XAUUSDm` and `EURUSDm`. Before a
single trade can be trusted, the project needs a frozen record of:

* which terminal, account and broker the validation runs on,
* the exact contract specification of every symbol the EA will trade,
* what is still unknown (commission, margin rules, demo-vs-real drift),
* which of these facts the EA actually re-checks at startup today.

Everything numeric below is copied from the captured snapshot; every value that
is **computed** rather than read is labelled `DERIVED` or `ASSUMED` and shows the
arithmetic. Nothing is estimated silently.

---

## 2. Environment and account identity

### 2.1 Terminal

| Fact | Value | Notes |
|---|---|---|
| Terminal build | `6380` | recorded; the EA does not yet gate on a minimum build |
| Terminal name / vendor | `MetaTrader 5` / `MetaQuotes Ltd.` | standard MetaQuotes build |
| Terminal path | `C:\Program Files\MetaTrader 5` | local install |
| Data folder | `...\MetaQuotes\Terminal\D0E8209F77C8CF37AD8BF550E51FF075` | include root for compilation |
| Connected | `true` | trade server reachable at capture time |
| Terminal trade allowed | **`false`** | "Algo Trading" button is OFF (see §2.3) |
| DLL imports allowed | `false` | irrelevant: the EA uses no DLLs |

### 2.2 Account (secrets redacted)

| Fact | Value |
|---|---|
| Login | `4346****` (masked; first four characters only) |
| Trade server | `Exness-MT5Trial7` |
| Broker company | `Exness Technologies Ltd` |
| Deposit currency | `USD` |
| Balance / equity | `500.00` / `500.00` USD |
| Used margin / free margin | `0.00` / `500.00` USD (no open position at capture) |
| Margin mode | `2` = `ACCOUNT_MARGIN_MODE_RETAIL_HEDGING` |
| Leverage | `2000` (1:2000) |
| `trade_mode` | **`0`** |
| Account trade allowed | `true` |
| Account trade expert allowed | `true` |
| Demo flag in snapshot | `is_demo = true` (agrees with `trade_mode`) |

### 2.3 Demo vs real — interpretation and justification

`ACCOUNT_TRADE_MODE` is an `ENUM_ACCOUNT_TRADE_MODE` value. Per the MQL5
documentation the enumeration is `ACCOUNT_TRADE_MODE_DEMO = 0`,
`ACCOUNT_TRADE_MODE_CONTEST = 1`, `ACCOUNT_TRADE_MODE_REAL = 2`.

The snapshot reports `trade_mode = 0`, therefore:

> **This account is a DEMO account** (`ACCOUNT_TRADE_MODE_DEMO`), and the
> independent `is_demo = true` field corroborates it. It is not a contest or a
> real-money account.

`trade_mode` is authoritative; `is_demo` is a convenience duplicate. Any live
run must re-assert the rule rather than trust a stale snapshot: a real account
is `trade_mode = 2`, and going live on a real account is **not** the same
validation run as this one (see the demo/real caveat in §5).

### 2.4 Terminal-level trade permission is OFF — operational finding

Two independent permissions exist and they disagree in this capture:

| Permission | Value | MQL5 source | Consequence |
|---|---|---|---|
| Account allows trading | `true` | `ACCOUNT_TRADE_ALLOWED` | broker side permits orders |
| **Terminal allows trading** | **`false`** | `TERMINAL_TRADE_ALLOWED` | **no EA order can be sent** |
| EA allows trading | not captured | `MQL5_TRADE_ALLOWED` | per-EA checkbox in EA properties |

`OrderValidator` already rejects every entry while the terminal permission is
off (`MQL5/Include/SMC/Execution/OrderValidator.mqh:386-388`,
`"terminal trade permission is OFF"`). This snapshot therefore describes a
**research/analysis-capable but order-incapable** session. It is *expected* for
this phase (no trading is performed), but any Phase 5B live rehearsal must first
turn the terminal permission ON and re-capture `terminal.trade_allowed = true`.

---

## 3. Symbol specifications (exact broker contracts)

Both symbols live under `Standard\Forex\` in the broker tree, are
`SYMBOL_TRADE_MODE_FULL`, are selected in Market Watch at capture time, and have
floating spreads (`spread_float = true`) — every spread number below is a
**live observation**, not a contractual maximum.

### 3.1 `XAUUSDm` — research label `XAUUSD`

| Property | Value | MQL5 constant / meaning |
|---|---|---|
| Symbol name | `XAUUSDm` | `SYMBOL_NAME` |
| Path | `Standard\Forex\XAUUSDm` | `SYMBOL_PATH` |
| Description | `Gold vs US Dollar` | `SYMBOL_DESCRIPTION` |
| Digits | `3` | `SYMBOL_DIGITS` |
| Point | `0.001` | `SYMBOL_POINT` |
| Spread (live) | `200` points = `0.200` USD price distance | `SYMBOL_SPREAD` × point `DERIVED` |
| Spread type | floating (`spread_float = true`) | — |
| Trade tick size | `0.001` | `SYMBOL_TRADE_TICK_SIZE` |
| Trade tick value | `0.1` USD per lot per tick | `SYMBOL_TRADE_TICK_VALUE` |
| Tick value profit / loss | `0.1` / `0.1` USD | `SYMBOL_TRADE_TICK_VALUE_PROFIT/_LOSS` |
| Contract size | `100` (troy ounces per lot) | `SYMBOL_TRADE_CONTRACT_SIZE` |
| Volume min / step / max | `0.01` / `0.01` / `200.0` lots | `SYMBOL_VOLUME_MIN/_STEP/_MAX` |
| Stops level | `0` points | `SYMBOL_TRADE_STOPS_LEVEL` (0 = broker publishes no minimum) |
| Freeze level | `0` points | `SYMBOL_TRADE_FREEZE_LEVEL` |
| Trade mode | `4` = `SYMBOL_TRADE_MODE_FULL` | full, both sides |
| Filling mode | `3` = `SYMBOL_FILLING_FOK (1) \| SYMBOL_FILLING_IOC (2)` | bit mask: both accepted |
| Expiration mode | `15` = GTC(1)\|DAY(2)\|SPECIFIED(4)\|SPECIFIED_DAY(8) | bit mask |
| Calculation mode | `0` = `SYMBOL_CALC_MODE_FOREX` | `SYMBOL_TRADE_CALC_MODE` |
| Currency base / profit / margin | `XAU` / `USD` / `XAU` | `SYMBOL_CURRENCY_BASE/_PROFIT/_MARGIN` |
| Swap long (live) | `-627.4` points | `SYMBOL_SWAP_LONG` |
| Swap short (live) | `0.0` points | `SYMBOL_SWAP_SHORT` |
| Swap mode | `1` = `SYMBOL_SWAP_MODE_POINTS` | swap is charged in points |
| Swap rollover 3 days | `3` = Wednesday | `SYMBOL_SWAP_ROLLOVER3DAYS` (`ENUM_DAY_OF_WEEK`, Sunday = 0) |
| Bid / ask at capture | `3770.502` / `3770.702` | `MqlTick` |
| Selected / visible | `true` / `true` | Market Watch |

`DERIVED` checks (arithmetic only):

* one point = `0.001` price × `100` oz = **0.10 USD per lot** (= the reported
  tick value; the spec is internally consistent);
* swap long, if charged per point per lot: `-627.4 × 0.10` = **-62.74 USD per
  lot per night** — `ASSUMED` conversion, see gap **G2**;
* spread cost on the minimum lot `0.01` (1 oz): `200 points × 0.001 × 1 oz` =
  **0.20 USD** to cross the spread once when entering;
* minimum-lot risk capacity: `0.01` lot = `1` oz, so a `1.00` USD adverse price
  move costs `1.00` USD. With `1%` of `500` USD = **5.00 USD** risk budget, the
  widest stop the 1% rule can size at the minimum volume is ≈ **5.00 USD of
  price distance = 5 000 points** (1 point `0.001` costs `0.001` USD on 1 oz). A
  setup needing a wider gold stop cannot be sized within the risk ceiling at
  this equity; `PositionSizer` returns
  `MIN_LOT_EXCEEDS_RISK_BUDGET` (`MQL5/Include/SMC/Risk/PositionSizer.mqh:127-137`).

### 3.2 `EURUSDm` — research label `EURUSD`

| Property | Value | MQL5 constant / meaning |
|---|---|---|
| Symbol name | `EURUSDm` | `SYMBOL_NAME` |
| Path | `Standard\Forex\EURUSDm` | `SYMBOL_PATH` |
| Description | `Euro vs US Dollar` | `SYMBOL_DESCRIPTION` |
| Digits | `5` | `SYMBOL_DIGITS` |
| Point | `0.00001` | `SYMBOL_POINT` |
| Spread (live) | `6` points = `0.00006` price distance | `SYMBOL_SPREAD` × point `DERIVED` (= 0.6 pip on a 5-digit feed) |
| Spread type | floating (`spread_float = true`) | — |
| Trade tick size | `0.00001` | `SYMBOL_TRADE_TICK_SIZE` |
| Trade tick value | `1.0` USD per lot per tick | `SYMBOL_TRADE_TICK_VALUE` |
| Tick value profit / loss | `1.0` / `1.0` USD | `SYMBOL_TRADE_TICK_VALUE_PROFIT/_LOSS` |
| Contract size | `100000` (base currency units per lot) | `SYMBOL_TRADE_CONTRACT_SIZE` |
| Volume min / step / max | `0.01` / `0.01` / `200.0` lots | `SYMBOL_VOLUME_MIN/_STEP/_MAX` |
| Stops level | `0` points | `SYMBOL_TRADE_STOPS_LEVEL` |
| Freeze level | `0` points | `SYMBOL_TRADE_FREEZE_LEVEL` |
| Trade mode | `4` = `SYMBOL_TRADE_MODE_FULL` | full, both sides |
| Filling mode | `3` = FOK \| IOC | both accepted |
| Expiration mode | `15` = GTC\|DAY\|SPECIFIED\|SPECIFIED_DAY | bit mask |
| Calculation mode | `0` = `SYMBOL_CALC_MODE_FOREX` | `SYMBOL_TRADE_CALC_MODE` |
| Currency base / profit / margin | `EUR` / `USD` / `EUR` | `SYMBOL_CURRENCY_BASE/_PROFIT/_MARGIN` |
| Swap long (live) | `-6.0` points | `SYMBOL_SWAP_LONG` |
| Swap short (live) | `0.0` points | `SYMBOL_SWAP_SHORT` |
| Swap mode | `1` = `SYMBOL_SWAP_MODE_POINTS` | swap is charged in points |
| Swap rollover 3 days | `3` = Wednesday | `SYMBOL_SWAP_ROLLOVER3DAYS` |
| Bid / ask at capture | `1.08815` / `1.08821` | `MqlTick` |
| Selected / visible | `true` / `true` | Market Watch |

`DERIVED` checks (arithmetic only):

* one point `0.00001` × `100000` = **1.00 USD per lot** (= reported tick value);
* swap long: `-6.0 points × 1.00 USD` = **-6.00 USD per lot per night**
  (`ASSUMED` conversion, gap **G2**);
* spread cost on `0.01` lot: `6 × 0.00001 × 1000` = **0.06 USD**;
* minimum-lot risk capacity: `0.01` lot = `1000` EUR; 1 pip (`0.0001`) =
  **0.10 USD**, so a `5.00` USD budget allows a stop of ≈ **50 pips**.
* `currency_profit = USD` equals the account currency for both symbols →
  P/L needs **no currency conversion**; `currency_margin` (`XAU`, `EUR`) is not
  the account currency, so *margin* does need conversion (see gap **G3**).

---

## 4. Snapshot inventory

| Field group | Captured | Used by this phase |
|---|---|---|
| Terminal identity/state (build, connected, trade_allowed, dlls_allowed) | yes | yes — preflight gates |
| Account identity (masked login, server, company, currency, leverage, margin mode, trade_mode) | yes | yes — demo/real and sizing context |
| Account money (balance, equity, margin, free margin) | yes | yes — 1% risk arithmetic |
| Full symbol specs for `XAUUSDm`, `EURUSDm` | yes | yes — contract table above |
| Research-label candidates for `XAUUSD`, `EURUSD` | yes (`["XAUUSD247m","XAUUSDm"]`, `["EURUSDm"]`) | yes — `PHASE5_SYMBOL_MAPPING.md` fixtures |
| Session trading hours (`SYMBOL_SESSION_*`) | **no** | gap G5 |
| Commission schedule | **no** (not exposed by MT5) | gap G1 |
| Broker margin formula / initial margin per lot | **no** | gap G3 |

---

## 5. Gaps and unknowns (KNOWN / UNKNOWN — with what would settle each)

Each item is marked **KNOWN** (snapshot contains it) or **UNKNOWN** (needs
further data), plus the concrete evidence that would close it.

| # | Item | Status | What is known | What would settle it |
|---|---|---|---|---|
| G1 | **Commission schedule** | **UNKNOWN** | MT5 exposes no commission constant; `preflight.json` carries none. The account is on `Standard\Forex` (spread-only) and the snapshot has no commission field to read. | A filled deal in account history whose `DEAL_COMMISSION` field is non-zero, or the broker's contract specification document for `XAUUSDm`/`EURUSDm`. Until then P/L validation must assume **zero commission** and state it. |
| G2 | **Swap rates "as of today"** | **KNOWN at snapshot / UNKNOWN forward** | The captured `swap_long`/`swap_short`/`swap_mode`/`rollover3days` are *live values read at 2026.12.10 06:13 UTC*: `XAUUSDm -627.4 / 0.0` points, `EURUSDm -6.0 / 0.0` points, both `SYMBOL_SWAP_MODE_POINTS`, triple swap Wednesday. They change daily and a zero short swap is very likely a temporary broker setting. | Re-read `SYMBOL_SWAP_LONG/SHORT` at every startup (never cache to disk); reconcile against `DEAL_SWAP` on closed positions. A Phase 5B preflight module must print them with the capture timestamp. |
| G3 | **Margin calculation assumptions** | **UNKNOWN** | Only aggregate facts: margin mode `2` (retail hedging), leverage `2000`, calc mode `0` (forex), margin currencies `XAU` / `EUR`, used margin `0` at capture. Per-symbol `SYMBOL_MARGIN_INITIAL` / `SYMBOL_MARGIN_MAINTENANCE` and any broker-specific margin tier were **not** captured. | `OrderCalcMargin()` for a 0.01-lot probe order on each symbol, and `SYMBOL_MARGIN_INITIAL`/`SYMBOL_MARGIN_MAINTENANCE`; compare with the flat-leverage estimate. Any deviation means the broker uses margin tiers that the EA must model. |
| G4 | **Demo-vs-real caveat** | **KNOWN that it is demo / UNKNOWN for real parity** | `trade_mode = 0` → `ACCOUNT_TRADE_MODE_DEMO`; leverage 1:2000, `Exness-MT5Trial7`. Spreads are floating and swap short is 0.0 — typical trial-server settings. | A second preflight capture on the intended **real** account (`trade_mode = 2`) before any live run: real spreads, swaps, commission, leverage and margin mode may all differ. This document must not be treated as evidence about a real account. |
| G5 | **Trading sessions / instrument schedule** | **UNKNOWN** | Not captured (`SYMBOL_SESSION_TRADE_SESSION_*`, `SYMBOL_SESSION_QUOTE_SESSION_*` absent from the snapshot). The EA's own London/NY session windows are configured, but the broker's actual instrument hours are not. | `SymbolInfoSessionTrade()` / `SymbolInfoSessionQuote()` per symbol, or a `SYMBOL_SESSION_DEALS`-based probe. Needed to explain "no ticks" failures outside EA session gating. |
| G6 | **Stop/freeze level semantics** | **KNOWN value, `ASSUMED` meaning** | `trade_stops_level = 0` and `trade_freeze_level = 0` for both symbols. Zero means *no broker-published minimum*, not "zero risk" — ECN-style servers often publish 0 while still rejecting naked distances server-side. | A deliberate minimum-distance rejection probe (`OrderCheck` with a 1-point stop) on a scratch/demo account; until then the EA must keep its own `StopLossBufferPoints`/`SpreadBufferPoints` floors. |
| G7 | **Terminal trade permission** | **KNOWN (currently OFF)** | `terminal.trade_allowed = false`, while `account.trade_allowed = true`. Orders are impossible in this session (`OrderValidator.mqh:386`). | Turn the "Algo Trading" button ON and re-capture; the preflight must record both permissions with timestamps. |
| G8 | **Filling/expiration bitmap interpretation** | **KNOWN** | `filling_mode = 3` (FOK+IOC), `expiration_mode = 15` (all four expiration flags). `TradeExecutor` negotiates FOK → IOC → RETURN (`TradeExecutor.mqh:209-234`). | Nothing further for now; revisit if the broker changes either mask. |
| G9 | **Market-watch visibility / symbol selection** | **KNOWN at capture** | Both symbols were selected and visible; a symbol must be selected for history/tick updates to be reliable. | Re-assert in code: `IsSelected()` is not currently checked anywhere in the registry. |
| G10 | **Account currency vs symbol currencies** | **KNOWN, not enforced** | Account `USD`; `currency_profit = USD` for both symbols (no P/L conversion); `currency_margin` is `XAU`/`EUR` (margin conversion needed). If the account currency ever changes, cross-currency conversion is required and nothing in the EA models it. | A preflight check that `SYMBOL_CURRENCY_PROFIT == ACCOUNT_CURRENCY` (or explicit conversion in the sizer). Not yet implemented. |

---

## 6. What the EA checks today vs what is missing

*"Where in the code" points at the current repository state; nothing below was
modified by this phase.*

### 6.1 Checks the EA already performs (and where)

| Check | Performed? | Location | Timing |
|---|---|---|---|
| Configuration validates (risk ceilings, sessions, exits) | yes | `Core/Config.mqh:191-277` (`Validate`), called from `Expert/Runtime.mqh:938` | startup |
| Symbol CSV is non-empty / count ≤ `MaxSymbols` | yes | `Core/Config.mqh:217-221` (`SymbolCount` at `178-186`) | startup (config) |
| Magic base > 0 | yes | `Core/Config.mqh:222-223` | startup |
| Symbol exists and can be selected | yes | `Market/SymbolRegistry.mqh:32-54` (`SymbolSelect` + `SYMBOL_EXIST`), driven by `Init` at `59-103` | startup |
| At least one symbol registered | yes | `Expert/Runtime.mqh:959-963` → `Init` fails | startup |
| Duplicate symbol entries | yes, **case-sensitive only** | `Market/SymbolRegistry.mqh:79-82` | startup |
| Per-symbol spec snapshot validity (tick size/value, volume min/step/max) | yes | `Market/SymbolRegistry.mqh:169-208` (gate at `205-206`), consumed at `Risk/RiskManager.mqh:99`, `Expert/Runtime.mqh:486` | startup/at plan |
| Symbol trade mode / side permission | yes | `Execution/OrderValidator.mqh:398-408`; helper `Market/SymbolRegistry.mqh:140-155` (defined, **unused**) | before order |
| Terminal connected | yes | `Execution/OrderValidator.mqh:89-90` (`HistoryFresh`) | before order |
| Terminal "Algo Trading" permission | yes | `Execution/OrderValidator.mqh:386-388` | before order |
| EA `MQL_TRADE_ALLOWED` permission | yes | `Execution/OrderValidator.mqh:389-391` | before order |
| Spread vs `MaxSpreadPoints` | yes | `Execution/OrderValidator.mqh:161-168`, `422-426` | before order |
| Stops level / freeze level distance | yes | `Execution/OrderValidator.mqh:202-250`, `483-486` | before order |
| Volume min/step/max and min-lot-vs-risk-budget | yes | `Execution/OrderValidator.mqh:262-287`, `510`; `Risk/PositionSizer.mqh:106-142` | before order |
| Filling-mode negotiation | yes | `Execution/TradeExecutor.mqh:209-234` | per order |
| Equity sample for risk | yes | `Expert/Runtime.mqh:956` | startup |
| Stale-quote / market-closed detection | yes | `Market/SymbolRegistry.mqh:157-166` (defined, **unused**); `Execution/OrderValidator.mqh:86-120` (`HistoryFresh`) | before order |

### 6.2 Checks that are missing (Phase 5B work)

| Missing check | Consequence today | Where it should live |
|---|---|---|
| `ACCOUNT_TRADE_MODE` demo/real assertion | A real account and a demo account are validated as if identical; no warning is emitted | new `Preflight` module called from `Runtime::Init` |
| Account `trade_allowed` / `trade_expert` at **startup** (not only per order) | EA starts happily, then rejects every entry with `REJ_TRADING_DISABLED` | new `Preflight` module |
| Terminal `trade_allowed` at **startup** | Captured `false` here and undetected until the first signal | new `Preflight` module |
| Minimum terminal build gate | Older terminals may lack used features (build 6380 recorded, not asserted) | new `Preflight` module |
| Broker/company/server identity allow-list | The EA cannot tell it is pointed at an unexpected broker | new `Preflight` module (server/company hash) |
| Account currency vs `SYMBOL_CURRENCY_PROFIT/_MARGIN` compatibility | Silent P/L or margin error if the account currency changes | `Preflight` + `PositionSizer` |
| Leverage / margin-mode plausibility | Margin estimates are only implicit; margin mode 2 and 1:2000 are never checked | new `Preflight` module |
| **Label → broker symbol resolution** (P1-26) | Suffix brokers cannot be configured portably; a hardcoded suffix list is required | `Market/SymbolResolver.mqh` (created in this phase, **not yet wired into `Runtime`**) |
| Commission awareness | All P/L assumes zero commission, silently | `Preflight` (read `DEAL_COMMISSION` from history when available), and analytics |
| Swap awareness | Swaps are never read by the EA, so overnight cost is invisible | `Preflight` + analytics |
| Symbol path / description capture | Audit logs cannot prove which contract was traded | `Preflight` metadata |
| Instrument session hours | "No ticks" cannot be distinguished from "market closed" | `Preflight` metadata |
| Selected/visible re-assertion | Symbols are assumed selected; only `SymbolSelect` in registration does it | `SymbolRegistry::RegisterOne` already selects; add an explicit verify |

### 6.3 Dead/unwired helpers worth noting

`CSymbolRegistry::IsTradeModeAllowed` (`:140-146`), `CanTradeSide` (`:148-155`)
and `IsMarketOpen` (`:157-166`) have **no production callers** — the equivalent
checks live inside `OrderValidator`. Any future preflight work must not assume
these are enforced by the startup path.

---

## 7. Verdict

| Question | Answer |
|---|---|
| Is this account demo? | Yes — `trade_mode = 0` = `ACCOUNT_TRADE_MODE_DEMO` (corroborated by `is_demo = true`) |
| Is the terminal able to trade right now? | **No** — `TERMINAL_TRADE_ALLOWED = false` |
| Are both target instruments tradeable (full mode)? | Yes — `SYMBOL_TRADE_MODE_FULL`, floating spread, FOK/IOC |
| Are the contract specs sufficient for deterministic sizing? | Yes for tick size/value, contract size, volumes and digits; **no** for commission, margin tiers and forward swap rates (G1/G2/G3) |
| Is the snapshot sufficient to start Phase 5A implementation? | Yes — it is recorded and immutable; open items are marked UNKNOWN with the data needed to close them |
| May this document be used as evidence for a real-money run? | **No** — it describes a demo login; a second capture on the real account is mandatory (G4) |

## 8. Reproduce / provenance

* Source file: `build/phase5/preflight/preflight.json` (captured 2026-12-10T06:13:28Z).
* This document **does not re-capture** the snapshot and does not start the
  terminal. It is a reading of the recorded JSON plus the current repository
  code at the line references above.
* If the snapshot is ever refreshed, this document must be regenerated, not
  patched: a stale preflight is worse than none.
