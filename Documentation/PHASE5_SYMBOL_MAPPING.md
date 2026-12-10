# Phase 5A — Symbol Mapping Policy

How research labels (`XAUUSD`, `EURUSD`) map to the **exact** broker symbols on
this account, why the current registry cannot do it, and the fail-closed policy
implemented in `MQL5/Include/SMC/Market/SymbolResolver.mqh` with tests in
`MQL5/Tests/Unit/Test_SymbolResolver.mqh`.

| Field | Value |
|---|---|
| Document status | Phase 5A deliverable, reviewed by the lead |
| Defect addressed | **P1-26** — symbol suffix handling does not exist (`Documentation/PHASE1_FINDINGS.md:46`) |
| Implementation | `MQL5/Include/SMC/Market/SymbolResolver.mqh` (`CSymbolResolver`) |
| Tests | `MQL5/Tests/Unit/Test_SymbolResolver.mqh` (`RunSymbolResolverTests`) |
| Broker evidence | `build/phase5/preflight/preflight.json` — candidates `XAUUSD -> ["XAUUSD247m","XAUUSDm"]`, `EURUSD -> ["EURUSDm"]` |
| Peer document | `Documentation/PHASE5_BROKER_PREFLIGHT.md` |

---

## 1. The problem

The EA is configured with research labels. This broker does not expose those
labels: it exposes `XAUUSDm` and `EURUSDm` (preflight §3). The Phase 2 replay /
export path already noticed this and carries a research-only resolver, but the
trading path still uses the configured string **literally**:

* a broker with a suffix (`XAUUSDm`, `EURUSD.m`) registers **zero** symbols with
  the default configuration, the runtime initialisation fails, and the EA never
  starts (`SymbolRegistry.mqh:32-54`, `Runtime.mqh:959-963`,
  `SMC_MultiSymbol_EA.mq5:186-190`);
* if the operator hardcodes the broker suffix in the input, the EA becomes
  broker-specific — exactly the P1-26 defect: the suffix is now part of the
  strategy configuration instead of being resolved at startup;
* a *near* match is worse than no match: `XAUUSD247m` is a different instrument
  family (24/7 gold), and silently trading it because its name shares a prefix
  would be an instrument-substitution bug.

Phase 5A fixes this with a resolver that is deterministic, explicit, unit-tested
and fails closed.

---

## 2. Current behaviour (as-is, quoted from the code)

### 2.1 Configuration surface

| Step | Code | Quote |
|---|---|---|
| EA input | `MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5:37` | `input string InpSymbols = "XAUUSD,EURUSD"; // Comma separated symbols` |
| Copied to config | `MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5:122` | `c.SymbolsCsv = InpSymbols;` |
| Config field | `MQL5/Include/SMC/Core/Config.mqh:72` | `string SymbolsCsv; // "XAUUSD,EURUSD"` |
| Config default | `MQL5/Include/SMC/Core/Config.mqh:143` | `SymbolsCsv="XAUUSD,EURUSD"; MaxSymbols=SMC_MAX_SYMBOLS_DEFAULT;` |
| Token count | `MQL5/Include/SMC/Core/Config.mqh:178-186` | `int SymbolCount() const { ... StringSplit(SymbolsCsv, ',', parts) ... }` |
| Token split (trim, drop empty) | `MQL5/Include/SMC/Core/Config.mqh:307-323` | `int GetSymbols(string &out[]) const` |
| Config validation | `MQL5/Include/SMC/Core/Config.mqh:217-221` | `if(SymbolCount()==0) AddError("SymbolsCsv is empty"); ... if(SymbolCount()>MaxSymbols) AddError(...)` |

Note on naming: there is **no** `CSMCConfig::Symbols` field. The configuration
property is **`SymbolsCsv`** (a CSV string); the split helper is
`CSMCConfig::GetSymbols` and the count helper is `CSMCConfig::SymbolCount`.

Critically, the configuration gate only checks *token count*. It never asks the
terminal whether the names exist. `XAUUSD,EURUSD` is syntactically valid and
still registers nothing on this broker.

### 2.2 Resolution inside `CSymbolRegistry`

| Step | Code | Quote / behaviour |
|---|---|---|
| Registration | `MQL5/Include/SMC/Market/SymbolRegistry.mqh:32-54` | `bool RegisterOne(const string symbol)` — trims the string, then `SymbolSelect(sym, true)` at `:37` and `SymbolInfoInteger(sym, SYMBOL_EXIST)` at `:42` |
| Failure logging | `:39`, `:44` | `"SymbolSelect failed for '"+sym+"' err="+...`, `"symbol does not exist: '"+sym+"'"` |
| CSV split | `:69` | `int n=StringSplit(symbolsCsv, ',', parts);` |
| Trimming | `:75-77` | `StringTrimLeft(sym); StringTrimRight(sym);` — the only normalisation that exists |
| De-duplication | `:79-82` | `if(seen[k]==sym)` — **case-sensitive** string equality |
| Max symbols | `:87-91` | `if(m_count>=m_maxSymbols) { warn; break; }` |
| Registration log | `:96`, `:100-101` | `"registered "+sym`, `"symbols registered="+count` |
| Lookup | `:120-127` | `IndexOf` / `Contains` — **case-sensitive** `m_symbols[i]==symbol` |
| Startup wiring | `MQL5/Include/SMC/Expert/Runtime.mqh:959-963` | `if(!m_reg.Init(...)) { m_log.Error("runtime","no tradeable symbols registered"); return false; }` |
| EA outcome | `MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5:186-190` | `Print("SMC EA: initialisation FAILED — ", ...); return(INIT_FAILED);` |
| Per-symbol context | `MQL5/Include/SMC/Expert/Runtime.mqh:966-973` | a failed context is **blacklisted** rather than fatal — partial registration is tolerated |

### 2.3 What happens on a suffix broker today

With the shipped default `InpSymbols = "XAUUSD,EURUSD"` on this broker
(`XAUUSDm`/`EURUSDm` only):

1. `Config::Validate()` passes — two non-empty tokens (`Config.mqh:217-221`).
2. `RegisterOne("XAUUSD")` calls `SymbolSelect("XAUUSD", true)`; the symbol does
   not exist, `SymbolSelect` returns false → error logged
   (`SymbolRegistry.mqh:39`) → symbol not registered.
3. Same for `EURUSD`.
4. `m_reg.Init()` returns `false` (`m_count == 0`, `SymbolRegistry.mqh:99-102`).
5. `Runtime::Init()` logs `"no tradeable symbols registered"` and returns false
   (`Runtime.mqh:959-963`).
6. `OnInit()` returns **`INIT_FAILED`** (`SMC_MultiSymbol_EA.mq5:186-190`): the
   EA is dead. No research, no trades, no chart output.

With a *partially* correct list (e.g. `XAUUSDm,EURUSD`), step 4 succeeds
(`m_count == 1`) and the EA silently runs on one symbol: the failure is now a
quiet scope reduction. Both outcomes are unacceptable.

### 2.4 The Phase 2 research resolver is not a trading resolver

`MQL5/Include/SMC/Phase2/DataExport.mqh:94-126` contains
`SMCExpResolveSymbol(want, allMatches)`:

```cpp
if(nu == wu) { ... return n; }                       // :108-113  exact (uppercase)
if(StringFind(nu, wu) == 0) {                        // :114      any prefix match
   if(best == "" || StringLen(n) < StringLen(best)) best = n;   // :117  shortest wins
}
if(best != "") { SymbolSelect(best, true); return best; }       // :120-124 always returns a name
```

Why this must **not** be reused for trading:

* it accepts **any** prefix (`XAUUSD247m`, `XAUUSDm`, even `XAUUSDXYZ`);
* it breaks ties by *shortest name* and returns a symbol even when several
  candidates exist — on the counter-example list `["XAUUSDm","XAUUSD.a"]` it
  would silently pick `XAUUSDm` (a **guess**, forbidden by P1-26);
* it has a side effect (`SymbolSelect` at `:111`/`:122`) inside the matching
  function, so it cannot be unit-tested offline;
* it only upper-cases; it does not trim or de-duplicate.

It stayed in the export tool because Phase 2 needed a research mapping and had
no trading consequence. The trading path needs the stricter policy below.

---

## 3. Required policy (normative)

> **Resolution rule (one sentence):** a label resolves only to a single broker
> name — either the exact case-insensitive equality, or the one name that begins
> with the complete label and ends in a short, digit-free broker suffix; if no
> such name exists, or more than one does, resolution **fails closed** and no
> symbol is substituted.

### 3.1 Algorithm

Implemented in `CSymbolResolver::ResolveDetailed`
(`MQL5/Include/SMC/Market/SymbolResolver.mqh:305-394`).

1. **Trim** the label and every broker name; drop empty entries and **exactly
   repeated** entries (`NormaliseList`, `:216-235`). A same-name-different-case
   pair is *not* merged — it is contradictory input and surfaces as
   `FAIL_AMBIGUOUS` (`AMBIGUOUS_EXACT`) instead of a silent choice.
2. **Empty label** → status `FAIL_EMPTY_LABEL`, `resolved=""`.
3. **Empty broker list** → status `FAIL_EMPTY_LIST`, `resolved=""`.
4. **Exact pass** — case-insensitive equality (`CollectExact`, `:237-251`).
   Exactly one hit → `OK_EXACT`. Two hits (the same spelling twice, different
   case) → `FAIL_AMBIGUOUS` (`AMBIGUOUS_EXACT`).
5. **Suffix pass** — a name is a suffix candidate iff
   (`CollectSuffix`, `:253-286`):
   * it is **longer** than the label and its upper-cased prefix equals the
     upper-cased label, **and**
   * its remainder (the suffix) is **non-empty and at most
     `SMC_SYMBOLRESOLVER_SUFFIX_MAX_LEN = 5`** characters (`:55`), **and**
   * the suffix contains **no digit** (`XAUUSD247m`'s `247m` is a different
     instrument family, not a suffix), **and**
   * `StringLen(label) >= SMC_SYMBOLRESOLVER_MIN_LABEL_LEN = 6` (`:58`) — a
     partial label (`XA`, `XAU`) is a prefix of an instrument, never an
     instrument code, so it can never be completed into a broker name.
6. **Uniqueness** — exactly one candidate → `OK_SUFFIX`; **two or more →
   `FAIL_AMBIGUOUS`, fail closed**; zero → `FAIL_NO_MATCH`, fail closed.
7. **Determinism** — candidates are insertion-sorted by upper-case form then raw
   form (`SMCSymbolResolverSort`, `:169-186`), so the reason string and candidate
   list are byte-identical for any input order. The resolver never returns
   "first hit wins".

### 3.2 Deliberate design decisions

| Decision | Rationale |
|---|---|
| **No "shortest name wins" fallback** | Ranking candidates by length would resolve the ambiguity test case `["XAUUSDm","XAUUSD.a"]` to `XAUUSDm` — a silent guess. The contract requires **fail closed** whenever two candidates match. Length is used only to make the *failure report* deterministic. |
| **Digit-free suffix requirement** | `XAUUSD247m` is a 24/7 gold contract, not `XAUUSD` with a suffix. The rule excludes it from candidacy rather than ranking it below `XAUUSDm`, so it can never be selected even when it is the only name (fail closed). |
| **Minimum label length 6** | Makes partial-word matching impossible: `XA` (2) and `XAU` (3) cannot match `XAUUSDm` because the suffix window would have to swallow instrument characters. |
| **Exact pass before suffix pass** | On a broker that lists both `XAUUSD` and `XAUUSDm`, the unsuffixed contract is the one the research label names; the suffixed one is a different listing. Exact wins. |
| **Only exact repeats are de-duplicated** | A duplicated entry must not create a fake ambiguity, but `XAUUSDm` + `xauusdm` must not be silently merged either: contradictory input fails closed. |
| **No terminal API in the matching path** | The resolver is pure over the supplied array, so the policy is unit-testable offline. Only `CollectBrokerNames` (`:439-457`, `SymbolsTotal`/`SymbolName`) and `ResolveLive` (`:460-467`) touch the terminal, and `SymbolSelect` is deliberately **not** done inside the resolver. |
| **`Configure` can only tighten** | `Configure(allowSuffix, suffixMaxLen, minLabelLen)` (`:290-302`) can disable suffix matching or narrow the window; uniqueness is not configurable, so no configuration can turn the resolver back into a guesser. |

**Known limitation (deliberate, fail-closed):** a label shorter than six
characters — e.g. an index label such as `US30` or a short commodity label such
as `USOIL` — can only resolve by **exact** match; a suffix variant of such a
label fails closed. A four-to-five character label cannot be told apart from a
partial instrument code, so completing it into a longer broker name would be the
guess P1-26 forbids. The operator's escape hatch is always the same: configure
the exact broker name (the exact pass accepts it verbatim). If short labels must
resolve on suffix brokers later, the policy needs a broker-suffix **whitelist**,
which is a Phase 5B decision with its own acceptance tests — not a silent change
of this rule.

### 3.3 Failure semantics

"Fail closed" means, for the EA at startup:

* the label is **not** registered in `CSymbolRegistry`;
* the mapping failure is logged as an `ERROR` with the reason verbatim;
* if any configured label fails, `Runtime::Init()` must return `false`
  (`INIT_FAILED`) rather than silently trading a smaller symbol set;
* no fallback instrument, no "closest match", no retry with a different suffix.

### 3.4 Logging contract

Every mapping must be recorded — success and failure alike. The resolver
provides the line (`SMCSymbolResolutionLogLine`, `:129-140`):

```
SYMBOL_MAP label='XAUUSD' status=OK_SUFFIX resolved='XAUUSDm' candidates=1[XAUUSDm] reason=SUFFIX_UNIQUE: 'XAUUSD' -> 'XAUUSDm' (suffix 'm')
SYMBOL_MAP label='XAUUSD' status=FAIL_AMBIGUOUS resolved='<none>' candidates=2[XAUUSD.a|XAUUSDm] reason=AMBIGUOUS: 2 suffix candidates for 'XAUUSD' [XAUUSD.a|XAUUSDm]; refusing to guess
```

The reason string always starts with the status token, so both a human reading
the log and a parser can classify the outcome. The candidate list is sorted, so
two runs with the same broker list produce identical log lines.

---

## 4. Worked examples (this broker's real list + counter-examples)

Broker evidence from `preflight.json`: `XAUUSD` candidates `["XAUUSD247m","XAUUSDm"]`,
`EURUSD` candidates `["EURUSDm"]`. Expected outcomes below are exactly what
`MQL5/Tests/Unit/Test_SymbolResolver.mqh` asserts.

| # | Label | Broker list | Result | Status | Why |
|---|---|---|---|---|---|
| E1 | `XAUUSD` | `["XAUUSD247m","XAUUSDm"]` | **`XAUUSDm`** | `OK_SUFFIX` | unique candidate; suffix `m`; `247m` rejected as digit-bearing |
| E2 | `EURUSD` | `["EURUSDm"]` | **`EURUSDm`** | `OK_SUFFIX` | unique candidate; suffix `m` |
| E3 | `XAUUSDm` | `["XAUUSDm","EURUSDm"]` | **`XAUUSDm`** | `OK_EXACT` | exact case-insensitive equality (an already-suffixed label is legal) |
| E4 | `xauusd` | `["XAUUSD247m","XAUUSDm"]` | **`XAUUSDm`** | `OK_SUFFIX` | comparisons are case-insensitive |
| E5 | `XAUUSD` | `["XAUUSDm","XAUUSD"]` | **`XAUUSD`** | `OK_EXACT` | exact suffix-free form preferred over a suffix variant |
| E6 | `XAUUSD` | `["XAUUSDm","XAUUSD.a"]` | **fail closed** | `FAIL_AMBIGUOUS` | two different suffix families; never pick one (the ambiguity test case) |
| E7 | `XAUUSD` | `["XAUUSD247m"]` | **fail closed** | `FAIL_NO_MATCH` | counter-example: the 24/7 contract is **not** accepted as `XAUUSD`, even alone |
| E8 | `XA` | `["XAUUSD247m","XAUUSDm"]` | **fail closed** | `FAIL_NO_MATCH` | partial word; label shorter than a complete instrument code |
| E9 | `EURUSD` | `["EURUSD.m"]` | **`EURUSD.m`** | `OK_SUFFIX` | dot suffix `.m` is a valid broker suffix |
| E10 | `GBPUSD` | `["XAUUSDm","EURUSDm"]` | **fail closed** | `FAIL_NO_MATCH` | instrument absent; nothing is substituted |
| E11 | `XAUUSD` | `["XAUUSDm","xauusdm"]` | **fail closed** | `FAIL_AMBIGUOUS` | two spellings of the same name; a real broker cannot hold both, refuse |
| E12 | `XAUUSDm` | `["XAUUSDm","EURUSDm"]` | **`XAUUSDm`** | `OK_EXACT` | the label can already be a broker name — no suffix logic runs |

### 4.1 Counter-examples — what must never happen

* **`XAUUSD247m` must never be chosen while `XAUUSDm` is available.** Under this
  policy `XAUUSD247m` is not even a candidate (digit in suffix), so E1 resolves
  to `XAUUSDm` by exclusion, not by ranking. The Phase 2 helper would have
  removed it only because it happens to be the longer name.
* **`XAUUSDm` and `XAUUSD.a` both matching must not produce a winner.** The
  required behaviour is `FAIL_AMBIGUOUS` (E6). Any implementation that "prefers
  the shortest" would silently trade `XAUUSDm`; that is precisely the guess
  P1-26 forbids.
* **If both a suffix-free and a suffixed name exist, the suffix-free (exact) name
  wins** (E5) — the research label names that contract directly.
* **A failed mapping must not be replaced by a different instrument** (E7, E10):
  no "closest", no "first", no "default".
* **No partial-word completion** (E8): `XA`/`XAU` never resolve to `XAUUSDm`.

---

## 5. API reference (implemented)

```cpp
// MQL5/Include/SMC/Market/SymbolResolver.mqh

enum ENUM_SYMBOL_RESOLVE_STATUS        // :65  OK_EXACT, OK_SUFFIX,
                                       //      FAIL_EMPTY_LABEL, FAIL_EMPTY_LIST,
                                       //      FAIL_NO_MATCH, FAIL_AMBIGUOUS

struct SSymbolResolution                // :101  label, resolved, status, reason,
                                       //      candidateCount, candidates
bool  SMCSymbolResolutionOk(const SSymbolResolution &r);              // :121
string SMCSymbolResolutionLogLine(const SSymbolResolution &r);        // :129

class CSymbolResolver
  {
   //--- pure over the supplied name list (unit-testable offline)
   bool Resolve(const string label, const string &brokerNames[],
                string &resolved, string &reason);                    // :400
   bool ResolveDetailed(const string label, const string &brokerNames[],
                        SSymbolResolution &out);                       // :305
   int  ResolveAll(const string &labels[], const string &brokerNames[],
                   string &resolved[], string &reasons[]);             // :415
   void Configure(const bool allowSuffix, const int suffixMaxLen,
                  const int minLabelLen);                              // :290
   //--- terminal adapters (the ONLY terminal calls in this module)
   static int CollectBrokerNames(string &names[]);                     // :439
   bool ResolveLive(const string label, string &resolved, string &reason); // :460
  };
```

Contract for callers: `resolved` is `""` on **every** failure; `reason` is never
empty; `candidateCount`/`candidates` explain the failure. A caller must check the
status/`resolved` before using a name — never assume success.

---

## 6. Tests

`MQL5/Tests/Unit/Test_SymbolResolver.mqh` → `void RunSymbolResolverTests(CSMCTestRunner &t)`
follows the project's existing assertion style (`t.Suite`, `t.Check`,
`t.CheckTrue`, `t.CheckFalse`, `t.CheckInt`) and asserts **101 conditions** across
15 cases:

| Case | Coverage |
|---|---|
| `SYMRES-001` | exact match, `OK_EXACT`, log line marker, exact-repeat de-dupe |
| `SYMRES-002` | `XAUUSD -> XAUUSDm`, and `XAUUSD247m` never selected |
| `SYMRES-003` | dot suffix `EURUSD -> EURUSD.m` |
| `SYMRES-004` | case-insensitivity, label/broker-name trimming |
| `SYMRES-005` | ambiguity `["XAUUSDm","XAUUSD.a"]` and a case-variant duplicate → fail closed |
| `SYMRES-006` | digit-bearing `XAUUSD247m` is not a suffix |
| `SYMRES-007` | empty list (and blank-only list) → `FAIL_EMPTY_LIST` |
| `SYMRES-008` | empty/whitespace label → `FAIL_EMPTY_LABEL` |
| `SYMRES-009` | unrelated names → `FAIL_NO_MATCH` |
| `SYMRES-010` | `XA`/`XAU` cannot match `XAUUSDm` |
| `SYMRES-011` | determinism: repeated call and reversed input order |
| `SYMRES-012` | every failure path has a non-empty reason and status text |
| `SYMRES-013` | batch `ResolveAll` (2 of 3 labels) |
| `SYMRES-014` | exact preferred over suffix |
| `SYMRES-015` | `Configure` can tighten the policy, never widen it |

The suite asserts only the pure policy. `CollectBrokerNames`/`ResolveLive` are
terminal adapters and are covered by the live preflight, not by an offline unit
test — the test file says so explicitly rather than faking coverage.

---

## 7. Integration plan (Phase 5B) and what must change later

**Not done in this phase (no existing file was modified):** wiring the resolver
into the runtime. The intended shape, for `Runtime::Init()` immediately before
`m_reg.Init(...)` (`Runtime.mqh:959`):

1. `CollectBrokerNames(brokerNames)` once per startup;
2. split `m_cfg.SymbolsCsv`, `ResolveAll(labels, brokerNames, resolved, reasons)`;
3. log one `SYMBOL_MAP ...` line per label;
4. if any label failed → log `ERROR` and return `false` (`INIT_FAILED`);
5. otherwise rebuild the CSV from the **resolved** broker names and hand that to
   `m_reg.Init(...)`, keeping the research label as the analytics key.

Known weaknesses of the current registry that the integration must address
(listed, deliberately not changed now):

| # | Issue | Current code | Required change |
|---|---|---|---|
| R1 | Literal name only, no label resolution | `SymbolRegistry.mqh:32-54` | accept label → broker-name mapping (or a resolved CSV) from the resolver |
| R2 | De-duplication is case-sensitive | `SymbolRegistry.mqh:79-82` | case-insensitive, so `xauusdm`/`XAUUSDm` cannot both register |
| R3 | `IndexOf`/`Contains` are case-sensitive | `SymbolRegistry.mqh:120-127` | canonical (upper-case) comparison, or resolve before registering |
| R4 | Partial registration is tolerated | `SymbolRegistry.mqh:92-98` + `Runtime.mqh:966-973` | fail the whole init when a configured label is unresolved (fail closed) |
| R5 | No mapping is logged, only `"registered X"` | `SymbolRegistry.mqh:96` | log the mapping (`SYMBOL_MAP ...`) at INFO and failures at ERROR |
| R6 | `IsTradeModeAllowed` / `CanTradeSide` / `IsMarketOpen` have no callers | `SymbolRegistry.mqh:140-166` | either wire them into a startup preflight or delete them (dead code today) |
| R7 | `GetSpecs` does not read swap/filling/calc/margin-currency fields | `SymbolRegistry.mqh:169-208` | extend `SSymbolSpecs` for the Phase 5A/5B preflight snapshot |
| R8 | `SymbolsCsv` may contain more tokens than resolved symbols | `SymbolRegistry.mqh:87-91` | enforce `MaxSymbols` on the **resolved** set, and report the label→symbol count |
| R9 | No selection/visibility re-assertion for already-registered symbols | `SymbolRegistry.mqh:37` only | verify selected/visible after registration (preflight G9) |

The unit-test runner (`MQL5/Experts/SMC/Tests/SMC_UnitTestRunner.mq5`) still needs
a `#include <SMC/Tests/Unit/Test_SymbolResolver.mqh>` and a
`RunSymbolResolverTests(t);` call in `OnInit()`; that file is pre-existing and was
therefore **not** modified in this phase.

---

## 8. Evidence

* **Compilation** (MetaEditor of terminal build 6380, against the terminal data
  folder): both new files compile through a probe EA that includes
  `<SMC/Market/SymbolResolver.mqh>` and
  `<SMC/Tests/Unit/Test_SymbolResolver.mqh>` (full probe path in the terminal:
  `MQL5\Experts\Temp\SMC_P5A_SymbolResolverProbe.mq5`), and the terminal-adapter
  surface compiles through a second probe
  (`SMC_P5A_SymbolResolverProbeLive.mq5`). Both report
  `Result: 0 errors, 0 warnings`. A third, include-only, compile is not needed:
  the probe's include chain compiles the whole module either way.
* **Purity of the matching path**: a grep for
  `SymbolsTotal|SymbolName|SymbolSelect|SymbolInfo|TerminalInfo|AccountInfo|MQLInfo`
  over the module matches exactly two executable lines — both inside
  `CollectBrokerNames` (`:442` `SymbolsTotal`, `:446` `SymbolName`). `Resolve`,
  `ResolveDetailed`, `ResolveAll` and every helper they call use **string
  functions only**, so the policy is unit-testable without a terminal.
* **Test coverage**: 101 assertions across 15 cases, including the two required
  counter-examples (`XAUUSD247m` exclusion and the `XAUUSDm`/`XAUUSD.a`
  ambiguity) and the `XA` partial-word rejection.
* **Execution status**: the tests were **compiled, not executed**, in this phase.
  Running them needs the MT5 Strategy Tester (or the unit-test runner EA), which
  is owned by the lead — this agent is not permitted to start the terminal or the
  tester. The expected values in §4 are derived by tracing the policy through the
  implementation line by line; the suite is ready to be added to
  `SMC_UnitTestRunner.mq5` (see §7) and run by the lead.
