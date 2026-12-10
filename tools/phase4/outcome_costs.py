#!/usr/bin/env python3
"""Phase 4C - cost-aware post-signal outcome model (spread + slippage overlay).

WHAT THIS TOOL DOES
-------------------
It is the COST-AWARE EXTENSION of the Phase 2F outcome study
(``tools/phase2/outcome_study.py``). For every ``decision=APPROVED`` signal it
first reproduces the Phase 2 outcome classification exactly - by importing and
calling the Phase 2 tracking function, not by re-implementing it - and then
overlays an explicitly modelled transaction-cost layer:

    spread (HALF the observed entry-bar spread)
  + entry slippage (scenario ticks, adverse)
  + stop-exit slippage (scenario ticks, adverse, never better)
  + optional commission probe (default 0; UNKNOWN in the data)
  = NET R

Phase 2 rules that are inherited BY CONSTRUCTION (because the Phase 2 tracking
function is called directly):

  * no look-ahead: entry reference is the CLOSE of the ``entryBarTime`` M1 bar;
    tracking starts at the NEXT M1 bar; the entry bar's own high/low are never
    used for stop/target touches or excursions;
  * same-bar both-side touch => AMBIGUOUS (never a win, never an exit price);
  * gap through the stop => exit at the bar OPEN (worse than the stop);
    gap through the target => exit at the target price (never the better open);
  * EXPIRED => censored mark at the last tracked close;
  * deterministic, sorted outputs.

WHAT THIS TOOL IS NOT
---------------------
This is NOT a profitability backtest and NOT an execution model. It computes no
currency P&L, no position size, no equity curve and no margin. R multiples are
theoretical, descriptive and conditional on the cost assumptions printed next to
them. Commission is UNKNOWN (default 0). Swap/financing is NOT MODELLED. The
approved signals are clustered campaigns on the same two price paths, so the
effective sample is far smaller than the row count; no inference of any kind may
be drawn from it.

USAGE
-----
    python tools/phase4/outcome_costs.py \
        --signals build/phase3/signals.tsv \
        --data-dir SMC/replay \
        --specs build/phase5/preflight/preflight.json \
        --out-dir build/phase4/outcomes \
        --horizon-bars 1440 \
        --scenario all

    python tools/phase4/outcome_costs.py --self-test

EXIT CODES
----------
    0  success (outputs written; may be a valid run with zero approved signals)
    1  self-tests failed
    2  command-line usage error
    3  signals file missing or unreadable
    4  M1 candle data missing for a symbol that has approved signals
    5  signals file contract error (header/field/time/value)
    6  M1 candle CSV parse/contract error, or the observed spread column is
       missing/unusable
    7  unexpected internal error
    8  symbol-spec (preflight.json) missing, unreadable or contract error
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import math
import statistics
import sys
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Sequence, Tuple

# ---------------------------------------------------------------------------
# Exit codes, ordering constants and labels
# ---------------------------------------------------------------------------
EXIT_OK = 0
EXIT_SELFTEST_FAILED = 1
EXIT_USAGE = 2
EXIT_MISSING_SIGNALS = 3
EXIT_MISSING_DATA = 4
EXIT_BAD_SIGNALS = 5
EXIT_BAD_DATA = 6
EXIT_INTERNAL = 7
EXIT_BAD_SPECS = 8

ONE_MINUTE = timedelta(minutes=1)

APPROVED = "APPROVED"
VALID = "VALID"
INVALID = "INVALID"

STRATEGY_ORDER = ["TYPE_1_CONSERVATIVE", "TYPE_2_SCALING", "TYPE_3_LIQUIDITY_HUNT"]
SYMBOL_ORDER = ["XAUUSD", "EURUSD"]
SESSION_ORDER = ["LONDON", "NEWYORK", "OFF"]
OUTCOME_ORDER = ["TARGET", "STOP", "AMBIGUOUS", "EXPIRED", "INVALID_REFERENCES"]

#: Slippage scenarios, in ticks of ``trade_tick_size`` per side. ASSUMPTIONS.
SCENARIO_ORDER = ["normal", "elevated", "stress"]
DEFAULT_SLIP_TICKS = {"normal": 1, "elevated": 3, "stress": 6}

#: Default probe values (NOT broker facts). Labelled ASSUMPTION in every report.
DEFAULT_COMMISSION_PROBE_USD_PER_LOT_SIDE = 3.5
DEFAULT_COMMISSION_ASSUMED_USD_PER_LOT_SIDE = 0.0

#: Integrity checks, in evaluation order (first failure is the primary reason).
INTEGRITY_CHECKS: List[Tuple[str, str]] = [
    ("ENTRY_BAR_MISSING", "entryBarTime bar absent from the M1 series"),
    ("PRICE_NOT_FINITE", "entryPrice/stopPrice/targetPrice is not a finite number"),
    ("ENTRY_NOT_POSITIVE", "entryPrice <= 0"),
    ("STOP_NOT_POSITIVE", "stopPrice <= 0"),
    ("TARGET_NEGATIVE", "targetPrice < 0"),
    ("TARGET_EQUALS_ENTRY", "targetPrice == entryPrice (zero target distance)"),
    ("RISK_ZERO", "stopPrice == entryPrice (R == 0)"),
    ("STOP_WRONG_SIDE", "BUY stopPrice >= entryPrice or SELL stopPrice <= entryPrice"),
    ("TARGET_WRONG_SIDE", "BUY targetPrice <= entryPrice or SELL targetPrice >= entryPrice"),
    ("STOP_INSIDE_STOPS_LEVEL", "stop distance below the broker trade_stops_level"),
    ("TARGET_INSIDE_STOPS_LEVEL", "target distance below the broker trade_stops_level"),
    ("TICK_MISALIGNED", "price is not an exact multiple of trade_tick_size"),
    ("ENTRY_SPREAD_MISSING", "no observed spread for the entry bar"),
    ("SYMBOL_DATA_MISSING", "M1 series not supplied for the symbol (--skip-missing-data)"),
]
INTEGRITY_REASONS = [name for name, _ in INTEGRITY_CHECKS]

#: Tolerance constants. Money/price comparisons stay well above float noise.
_TICK_ALIGN_EPS = 1e-6        # fraction-of-a-tick tolerance for alignment
_PRICE_NOTE_EPS = 1e-6        # relative tolerance for data-quality notes
_NET_R_NEG_EPS = -1e-9        # a cost may never make netR *better* than grossR


class CostModelError(Exception):
    """Fatal, user-facing input problem carrying a process exit code."""

    def __init__(self, message: str, code: int) -> None:
        super().__init__(message)
        self.code = code


# ---------------------------------------------------------------------------
# Phase 2 module access (the outcome classification is NOT re-implemented)
# ---------------------------------------------------------------------------
_PHASE2_MODULE: Optional[Any] = None


def _locate_phase2_module() -> Path:
    """Find ``tools/phase2/outcome_study.py`` relative to this tool."""
    here = Path(__file__).resolve().parent
    for candidate_root in [here.parent, *here.parents]:
        candidate = candidate_root / "phase2" / "outcome_study.py"
        if candidate.is_file():
            return candidate
    raise CostModelError(
        "cannot locate tools/phase2/outcome_study.py relative to "
        f"{Path(__file__).resolve()}; Phase 4C imports the Phase 2 outcome "
        "classification instead of re-implementing it",
        EXIT_INTERNAL,
    )


def phase2_module() -> Any:
    """Import (once) and return the Phase 2 outcome-study module, read-only."""
    global _PHASE2_MODULE
    if _PHASE2_MODULE is not None:
        return _PHASE2_MODULE
    path = _locate_phase2_module()
    spec = importlib.util.spec_from_file_location("phase4_phase2_outcome_study", path)
    if spec is None or spec.loader is None:
        raise CostModelError(
            f"cannot load the Phase 2 outcome module for import: {path}", EXIT_INTERNAL
        )
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)  # type: ignore[union-attr]
    _PHASE2_MODULE = module
    return module


def phase2_sha256() -> str:
    return sha256_of_file(_locate_phase2_module())


def signal_header() -> List[str]:
    return list(phase2_module().PHASE2_SIGNAL_HEADER)


def _translate_phase2_error(exc: BaseException) -> CostModelError:
    """Map a Phase 2 StudyError onto this tool's identical signal/data codes."""
    code = getattr(exc, "code", EXIT_INTERNAL)
    if code not in (
        EXIT_MISSING_SIGNALS,
        EXIT_MISSING_DATA,
        EXIT_BAD_SIGNALS,
        EXIT_BAD_DATA,
        EXIT_INTERNAL,
    ):
        code = EXIT_INTERNAL
    return CostModelError(str(exc), code)


# ---------------------------------------------------------------------------
# Deterministic formatting helpers (mirrors the Phase 2 conventions)
# ---------------------------------------------------------------------------
def fmt_time(t: Optional[datetime]) -> str:
    if t is None:
        return ""
    return t.strftime("%Y.%m.%d %H:%M")


def _trim_decimal(value: Optional[float], places: int) -> str:
    if value is None or not math.isfinite(value):
        return ""
    text = f"{value:.{places}f}"
    if "." in text:
        text = text.rstrip("0").rstrip(".")
    if text in ("-0", ""):
        text = "0"
    return text


def fmt_price(value: Optional[float]) -> str:
    """Prices and price distances: up to 10 decimals, trailing zeros removed."""
    return _trim_decimal(value, 10)


def fmt_r(value: Optional[float]) -> str:
    """R multiples: up to 6 decimals, trailing zeros removed."""
    return _trim_decimal(value, 6)


def fmt_points(value: Optional[float]) -> str:
    """Point counts: up to 3 decimals, trailing zeros removed."""
    return _trim_decimal(value, 3)


def fmt_bool(value: bool) -> str:
    return "true" if value else "false"


def _stat(value: float) -> str:
    """Fixed 3-decimal display with a normalised zero (no '-0.000')."""
    if not math.isfinite(value):
        return ""
    if abs(value) < 5e-4:
        value = 0.0
    return f"{value:.3f}"


def _stat_signed(value: float) -> str:
    if not math.isfinite(value):
        return ""
    if abs(value) < 5e-4:
        value = 0.0
    return f"{value:+.3f}"


def _sanitize_note(text: str) -> str:
    return " ".join(text.replace("\t", " ").replace("\r", " ").replace("\n", " ").split())


def sha256_of_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


# ---------------------------------------------------------------------------
# Symbol specs (preflight.json) - observed broker facts only
# ---------------------------------------------------------------------------
@dataclass(frozen=True)
class SymbolSpec:
    """One broker symbol spec captured by the live Phase 5A preflight."""

    research_label: str
    resolved: str
    digits: Optional[int]
    point: float
    tick_size: float
    tick_value: Optional[float]
    tick_value_profit: Optional[float]
    tick_value_loss: Optional[float]
    contract_size: Optional[float]
    volume_min: Optional[float]
    volume_step: Optional[float]
    volume_max: Optional[float]
    stops_level: float
    freeze_level: Optional[float]
    currency_profit: str
    currency_margin: str
    swap_long: Optional[float]
    swap_short: Optional[float]
    swap_mode: Optional[int]

    def price_per_usd(self) -> Optional[float]:
        """Price distance per 1 USD per 1.00 lot, or None if not convertible.

        ``trade_tick_value`` is by definition the account-currency value of one
        ``trade_tick_size`` move for 1.00 lot, so
        ``price_per_usd = tick_size / tick_value``. This is a broker fact, not an
        assumption; it is used ONLY for the explicitly labelled probes.
        """
        if self.tick_value is None or self.tick_value <= 0.0 or self.tick_size <= 0.0:
            return None
        return self.tick_size / self.tick_value

    def usd_to_price(self, usd_per_lot: float) -> Optional[float]:
        scale = self.price_per_usd()
        if scale is None:
            return None
        return usd_per_lot * scale

    def swap_points(self, side: str) -> Optional[float]:
        value = self.swap_long if side == "BUY" else self.swap_short
        return value

    def swap_usd_per_lot_per_day(self, side: str) -> Optional[float]:
        """USD per 1.00 lot per day from a swap quoted in POINTS (swap_mode=1)."""
        points = self.swap_points(side)
        if points is None or self.swap_mode != 1:
            return None
        return points * self.tick_value * self.point / self.tick_size if self.tick_value else None


@dataclass
class SpecMeta:
    path: Path
    sha256: str
    export_utc: str
    account_currency: str
    leverage: Optional[int]
    labels: List[str]
    resolved_by_label: Dict[str, str]


def _require_spec_number(spec: Dict[str, Any], field_name: str, label: str) -> float:
    raw = spec.get(field_name)
    if raw is None:
        raise CostModelError(
            f"preflight symbol {label}: spec field {field_name!r} is missing; "
            "refusing to invent broker facts",
            EXIT_BAD_SPECS,
        )
    try:
        value = float(raw)
    except (TypeError, ValueError) as exc:
        raise CostModelError(
            f"preflight symbol {label}: spec field {field_name!r} is not a number: {raw!r}",
            EXIT_BAD_SPECS,
        ) from exc
    if not math.isfinite(value):
        raise CostModelError(
            f"preflight symbol {label}: spec field {field_name!r} is not finite: {raw!r}",
            EXIT_BAD_SPECS,
        )
    return value


def _optional_number(spec: Dict[str, Any], field_name: str) -> Optional[float]:
    raw = spec.get(field_name)
    if raw is None or raw == "":
        return None
    try:
        value = float(raw)
    except (TypeError, ValueError):
        return None
    return value if math.isfinite(value) else None


def load_specs(path: Path) -> Tuple[Dict[str, SymbolSpec], SpecMeta]:
    """Read the Phase 5A preflight capture and return specs keyed by research label."""
    if not path.is_file():
        raise CostModelError(f"symbol-spec file not found: {path}", EXIT_BAD_SPECS)
    try:
        text = path.read_text(encoding="utf-8-sig")
    except OSError as exc:
        raise CostModelError(f"cannot read symbol-spec file {path}: {exc}", EXIT_BAD_SPECS) from exc
    try:
        payload = json.loads(text)
    except json.JSONDecodeError as exc:
        raise CostModelError(
            f"symbol-spec file is not valid JSON: {path}: {exc}", EXIT_BAD_SPECS
        ) from exc
    if not isinstance(payload, dict):
        raise CostModelError(f"symbol-spec file is not a JSON object: {path}", EXIT_BAD_SPECS)
    symbols = payload.get("symbols")
    if not isinstance(symbols, dict) or not symbols:
        raise CostModelError(
            f"symbol-spec file has no non-empty 'symbols' object: {path}", EXIT_BAD_SPECS
        )

    account = payload.get("account") or {}
    account_currency = str(account.get("currency") or "").strip().upper()
    leverage_raw = account.get("leverage")
    leverage = int(leverage_raw) if isinstance(leverage_raw, (int, float)) else None

    specs: Dict[str, SymbolSpec] = {}
    resolved_by_label: Dict[str, str] = {}
    for label in sorted(symbols):
        entry = symbols[label]
        if not isinstance(entry, dict):
            raise CostModelError(
                f"preflight symbol {label}: entry is not a JSON object", EXIT_BAD_SPECS
            )
        spec = entry.get("spec")
        if not isinstance(spec, dict):
            raise CostModelError(
                f"preflight symbol {label}: 'spec' object is missing", EXIT_BAD_SPECS
            )
        point = _require_spec_number(spec, "point", label)
        tick_size = _require_spec_number(spec, "trade_tick_size", label)
        if point <= 0:
            raise CostModelError(
                f"preflight symbol {label}: point must be > 0, got {point}", EXIT_BAD_SPECS
            )
        if tick_size <= 0:
            raise CostModelError(
                f"preflight symbol {label}: trade_tick_size must be > 0, got {tick_size}",
                EXIT_BAD_SPECS,
            )
        stops_level = _optional_number(spec, "trade_stops_level")
        resolved = str(entry.get("resolved") or spec.get("name") or label)
        digits_raw = spec.get("digits")
        specs[label] = SymbolSpec(
            research_label=label,
            resolved=resolved,
            digits=int(digits_raw) if isinstance(digits_raw, (int, float)) else None,
            point=point,
            tick_size=tick_size,
            tick_value=_optional_number(spec, "trade_tick_value"),
            tick_value_profit=_optional_number(spec, "trade_tick_value_profit"),
            tick_value_loss=_optional_number(spec, "trade_tick_value_loss"),
            contract_size=_optional_number(spec, "trade_contract_size"),
            volume_min=_optional_number(spec, "volume_min"),
            volume_step=_optional_number(spec, "volume_step"),
            volume_max=_optional_number(spec, "volume_max"),
            stops_level=stops_level if stops_level is not None else 0.0,
            freeze_level=_optional_number(spec, "trade_freeze_level"),
            currency_profit=str(spec.get("currency_profit") or "").strip().upper(),
            currency_margin=str(spec.get("currency_margin") or "").strip().upper(),
            swap_long=_optional_number(spec, "swap_long"),
            swap_short=_optional_number(spec, "swap_short"),
            swap_mode=int(spec["swap_mode"]) if isinstance(spec.get("swap_mode"), (int, float)) else None,
        )
        resolved_by_label[label] = resolved

    meta = SpecMeta(
        path=path,
        sha256=sha256_of_file(path),
        export_utc=str(payload.get("export_utc") or ""),
        account_currency=account_currency,
        leverage=leverage,
        labels=sorted(specs),
        resolved_by_label=resolved_by_label,
    )
    return specs, meta


def resolve_spec(symbol: str, specs: Dict[str, SymbolSpec]) -> SymbolSpec:
    """Map a signal ``symbol`` onto a spec: exact research label, then resolved name."""
    if symbol in specs:
        return specs[symbol]
    wanted = symbol.lower()
    for label in sorted(specs):
        spec = specs[label]
        if label.lower() == wanted or spec.resolved.lower() == wanted:
            return spec
    available = ", ".join(
        f"{label} (resolved {specs[label].resolved})" for label in sorted(specs)
    )
    raise CostModelError(
        f"no symbol spec for signal symbol {symbol!r} in the preflight capture; "
        f"available labels: {available}. Refusing to invent point/tick/stops-level values.",
        EXIT_BAD_SPECS,
    )


# ---------------------------------------------------------------------------
# Observed spread column (the only observed cost input)
# ---------------------------------------------------------------------------
@dataclass
class SpreadTable:
    """The ``spread`` column of one M1 CSV, indexed by bar open time (POINTS)."""

    symbol: str
    path: Path
    sha256: str
    by_time: Dict[datetime, float]
    rows_read: int
    rows_with_spread: int
    rows_blank_spread: int
    rows_negative_spread: int
    duplicate_timestamps: int
    values: Tuple[float, ...]  # sorted, for deterministic distribution reporting


def load_spread_table(path: Path, symbol: str) -> SpreadTable:
    """Read only the ``time`` and ``spread`` columns of an M1 CSV.

    The column contract is owned by the Phase 2 data intake; this loader applies
    the same row rules (blank lines and '#' comments skipped, first header row,
    comma separated) and keeps the FIRST occurrence of a duplicate timestamp,
    exactly like the Phase 2 candle loader. Duplicated rows cost no information
    here because the cost model only needs the entry bar's observed spread.
    """
    if not path.is_file():
        raise CostModelError(f"M1 candle file not found: {path}", EXIT_MISSING_DATA)
    try:
        text = path.read_text(encoding="utf-8-sig")
    except OSError as exc:
        raise CostModelError(f"cannot read candle file {path}: {exc}", EXIT_BAD_DATA) from exc

    p2 = phase2_module()
    header: Optional[List[str]] = None
    by_time: Dict[datetime, float] = {}
    values: List[float] = []
    rows_read = 0
    rows_with_spread = 0
    rows_blank = 0
    rows_negative = 0
    duplicates = 0
    saw_spread_columns = False

    for line_no, line in enumerate(text.splitlines(), start=1):
        if line == "" or line.startswith("#"):
            continue
        fields = [f.strip() for f in line.split(",")]
        if header is None:
            header = fields
            if "time" not in header:
                raise CostModelError(
                    f"candle file {path} is missing required column(s): time", EXIT_BAD_DATA
                )
            if "spread" not in header:
                raise CostModelError(
                    f"candle file {path} has no 'spread' column; the observed spread "
                    "is the only cost input this tool is allowed to use",
                    EXIT_BAD_DATA,
                )
            saw_spread_columns = True
            time_idx = header.index("time")
            spread_idx = header.index("spread")
            continue
        rows_read += 1
        if len(fields) <= max(time_idx, spread_idx):
            # A row shorter than the columns we need cannot supply a spread; it is
            # counted as a blank-spread row rather than a hard data error, because
            # the candle loader (Phase 2) is the authority on candle validity.
            rows_blank += 1
            continue
        try:
            bar_time = p2.parse_time(fields[time_idx], f"{path} line {line_no}")
        except Exception as exc:  # Phase 2 StudyError
            raise _translate_phase2_error(exc) from exc
        raw = fields[spread_idx]
        if raw == "":
            rows_blank += 1
            continue
        try:
            spread_points = float(raw)
        except ValueError:
            raise CostModelError(
                f"{path} line {line_no}: spread is not a number: {raw!r}", EXIT_BAD_DATA
            ) from None
        if not math.isfinite(spread_points):
            raise CostModelError(
                f"{path} line {line_no}: spread is not finite: {raw!r}", EXIT_BAD_DATA
            )
        rows_with_spread += 1
        if spread_points < 0:
            rows_negative += 1
            continue
        if bar_time in by_time:
            duplicates += 1
            continue
        by_time[bar_time] = spread_points
        values.append(spread_points)

    if header is None:
        raise CostModelError(f"candle file is empty: {path}", EXIT_BAD_DATA)
    if not saw_spread_columns or not by_time:
        raise CostModelError(
            f"candle file contains no usable observed spread rows: {path}", EXIT_BAD_DATA
        )

    return SpreadTable(
        symbol=symbol,
        path=path,
        sha256=sha256_of_file(path),
        by_time=by_time,
        rows_read=rows_read,
        rows_with_spread=rows_with_spread,
        rows_blank_spread=rows_blank,
        rows_negative_spread=rows_negative,
        duplicate_timestamps=duplicates,
        values=tuple(sorted(values)),
    )


# ---------------------------------------------------------------------------
# Data model
# ---------------------------------------------------------------------------
@dataclass(frozen=True)
class Scenario:
    name: str
    slip_ticks: int

    @property
    def label(self) -> str:
        return f"{self.name} ({self.slip_ticks} tick(s) of slippage per side)"


@dataclass(frozen=True)
class IntegrityVerdict:
    ok: bool
    reason_code: str
    detail: str
    warnings: Tuple[str, ...] = ()


@dataclass
class GrossRow:
    """One APPROVED signal: Phase 2 gross classification + observed cost inputs."""

    signal: Any  # phase2.Signal
    spec: SymbolSpec
    integrity_ok: bool
    integrity_reason: str
    integrity_detail: str
    warnings: Tuple[str, ...]
    outcome: Optional[Any]  # phase2.Outcome
    spread_points: Optional[float]
    spread_price: Optional[float]
    risk_price: Optional[float]
    risk_points: Optional[float]

    @property
    def exit_type(self) -> str:
        return self.outcome.exit_type if self.outcome is not None else "INVALID_REFERENCES"

    @property
    def gross_r(self) -> Optional[float]:
        if self.outcome is None:
            return None
        return self.outcome.r_at_exit

    @property
    def status(self) -> str:
        return VALID if self.integrity_ok else INVALID


@dataclass
class NetRow:
    """Cost overlay for one gross row under one slippage scenario."""

    gross: GrossRow
    scenario: Scenario
    point: float
    tick_size: float
    spread_points: Optional[float]
    spread_price: Optional[float]
    half_spread_price: Optional[float]
    entry_slippage_price: Optional[float]
    entry_cost_price: Optional[float]
    entry_fill_price: Optional[float]
    gross_exit_price: Optional[float]
    exit_kind: str
    exit_slippage_price: Optional[float]
    exit_fill_price: Optional[float]
    risk_price: Optional[float]
    gross_r: Optional[float]
    spread_slippage_cost_r: Optional[float]
    commission_assumed_price: Optional[float]
    commission_assumed_r: Optional[float]
    cost_r: Optional[float]
    net_r: Optional[float]
    mfe_r_net: Optional[float]
    mae_r_net: Optional[float]
    censored: bool
    bars_to_exit: Optional[int]
    minutes_to_exit: Optional[int]
    commission_assumed_usd_per_lot_side: float
    commission_probe_usd_per_lot_side: float
    commission_probe_price: Optional[float]
    commission_probe_r: Optional[float]
    net_r_commission_probe: Optional[float]
    swap_probe_usd_per_lot_per_day: Optional[float]
    swap_probe_r: Optional[float]
    net_r_swap_probe: Optional[float]
    notes: str = ""

    @property
    def scored(self) -> bool:
        return self.net_r is not None


@dataclass
class ModelResult:
    signals_path: Path
    data_dir: Path
    specs_path: Path
    out_dir: Path
    signals_meta: Dict[str, Any]
    spec_meta: SpecMeta
    specs: Dict[str, SymbolSpec]
    series_by_symbol: Dict[str, Any]
    spread_by_symbol: Dict[str, SpreadTable]
    missing_symbols: List[str]
    horizon_bars: Optional[int]
    horizon_label: str
    scenarios: List[Scenario]
    gross_rows: List[GrossRow]
    net_rows: Dict[str, List[NetRow]]
    out_files: List[Path] = field(default_factory=list)
    commission_assumed_usd_per_lot_side: float = 0.0
    commission_probe_usd_per_lot_side: float = DEFAULT_COMMISSION_PROBE_USD_PER_LOT_SIDE

    @property
    def approved_count(self) -> int:
        return len(self.gross_rows)

    @property
    def valid_count(self) -> int:
        return sum(1 for row in self.gross_rows if row.integrity_ok)

    def scenario(self, name: str) -> Scenario:
        for scenario in self.scenarios:
            if scenario.name == name:
                return scenario
        raise KeyError(name)


# ---------------------------------------------------------------------------
# Integrity validation (extends, never replaces, the Phase 2 reference rules)
# ---------------------------------------------------------------------------
def tick_alignment_error(price: float, tick_size: float) -> Optional[float]:
    """Absolute distance to the nearest tick multiple, or None if aligned."""
    if tick_size <= 0:
        return None
    ratio = price / tick_size
    nearest = round(ratio)
    error_ticks = abs(ratio - nearest)
    if error_ticks <= _TICK_ALIGN_EPS:
        return 0.0
    return abs(price - nearest * tick_size)


def validate_references(
    signal: Any,
    series: Any,
    spec: SymbolSpec,
    spread_points: Optional[float],
) -> IntegrityVerdict:
    """Validate one signal's *references* before any price is interpreted.

    Returns the FIRST failing check (deterministic order) as the primary reason,
    so the integrity report can count failures per check. All checks operate on
    the signal's own emitted values and on the broker spec; none of them repairs
    or re-derives a reference.
    """
    warnings: List[str] = []

    def bad(code: str, detail: str) -> IntegrityVerdict:
        return IntegrityVerdict(False, code, detail, tuple(warnings))

    entry = float(signal.entry_price)
    stop = float(signal.stop_price)
    target = float(signal.target_price)

    if series.index.get(signal.entry_bar_time) is None:
        return bad(
            "ENTRY_BAR_MISSING",
            f"entry bar {fmt_time(signal.entry_bar_time)} is absent from {series.path.name}",
        )

    for name, value in (("entryPrice", entry), ("stopPrice", stop), ("targetPrice", target)):
        if not math.isfinite(value):
            return bad("PRICE_NOT_FINITE", f"{name} is not a finite number")
    if entry <= 0.0:
        return bad("ENTRY_NOT_POSITIVE", f"entryPrice={fmt_price(entry)} is <= 0")
    if stop <= 0.0:
        return bad("STOP_NOT_POSITIVE", f"stopPrice={fmt_price(stop)} is <= 0")
    if target < 0.0:
        return bad("TARGET_NEGATIVE", f"targetPrice={fmt_price(target)} is < 0")
    target_defined = target > 0.0
    if target_defined and target == entry:
        return bad("TARGET_EQUALS_ENTRY", f"targetPrice equals entryPrice ({fmt_price(entry)})")
    if stop == entry:
        return bad("RISK_ZERO", f"stopPrice equals entryPrice ({fmt_price(entry)}); R == 0")

    side = str(signal.side)
    if side == "BUY":
        if stop >= entry:
            return bad(
                "STOP_WRONG_SIDE",
                f"BUY stopPrice {fmt_price(stop)} is not below entryPrice {fmt_price(entry)}",
            )
        if target_defined and target <= entry:
            return bad(
                "TARGET_WRONG_SIDE",
                f"BUY targetPrice {fmt_price(target)} is not above entryPrice {fmt_price(entry)}",
            )
    elif side == "SELL":
        if stop <= entry:
            return bad(
                "STOP_WRONG_SIDE",
                f"SELL stopPrice {fmt_price(stop)} is not above entryPrice {fmt_price(entry)}",
            )
        if target_defined and target >= entry:
            return bad(
                "TARGET_WRONG_SIDE",
                f"SELL targetPrice {fmt_price(target)} is not below entryPrice {fmt_price(entry)}",
            )
    else:
        return bad("STOP_WRONG_SIDE", f"side {side!r} is not BUY or SELL")

    # Broker minimum stop distance (points). trade_stops_level == 0 => no floor.
    if spec.stops_level > 0 and spec.point > 0:
        stop_points = abs(entry - stop) / spec.point
        target_points = abs(target - entry) / spec.point if target_defined else None
        if stop_points < spec.stops_level:
            return bad(
                "STOP_INSIDE_STOPS_LEVEL",
                f"stop distance {fmt_points(stop_points)} points is below the broker "
                f"trade_stops_level {fmt_points(spec.stops_level)} points",
            )
        if target_points is not None and target_points < spec.stops_level:
            return bad(
                "TARGET_INSIDE_STOPS_LEVEL",
                f"target distance {fmt_points(target_points)} points is below the broker "
                f"trade_stops_level {fmt_points(spec.stops_level)} points",
            )

    for name, value in (("entryPrice", entry), ("stopPrice", stop)):
        error = tick_alignment_error(value, spec.tick_size)
        if error:
            return bad(
                "TICK_MISALIGNED",
                f"{name}={fmt_price(value)} is not an exact multiple of "
                f"trade_tick_size={fmt_price(spec.tick_size)} "
                f"(off by {fmt_price(error)})",
            )
    if target_defined:
        error = tick_alignment_error(target, spec.tick_size)
        if error:
            return bad(
                "TICK_MISALIGNED",
                f"targetPrice={fmt_price(target)} is not an exact multiple of "
                f"trade_tick_size={fmt_price(spec.tick_size)} "
                f"(off by {fmt_price(error)})",
            )

    if spread_points is None:
        return bad(
            "ENTRY_SPREAD_MISSING",
            f"no observed spread for entry bar {fmt_time(signal.entry_bar_time)}",
        )
    if spread_points < 0:
        return bad("ENTRY_SPREAD_MISSING", "observed entry spread is negative")

    # Non-fatal data-quality notes (never exclude a signal).
    entry_index = series.index[signal.entry_bar_time]
    entry_bar = series.candles[entry_index]
    close_diff = abs(entry - entry_bar.close)
    if close_diff > _PRICE_NOTE_EPS * max(1.0, abs(entry_bar.close)):
        warnings.append(
            f"entryPrice {fmt_price(entry)} differs from entry-bar close "
            f"{fmt_price(entry_bar.close)} by {fmt_price(close_diff)}"
        )
    if signal.entry_bar_close is not None:
        declared = abs(float(signal.entry_bar_close) - entry_bar.close)
        if declared > _PRICE_NOTE_EPS * max(1.0, abs(entry_bar.close)):
            warnings.append(
                f"signal entryBarClose {fmt_price(signal.entry_bar_close)} differs from "
                f"M1 close {fmt_price(entry_bar.close)} by {fmt_price(declared)}"
            )

    return IntegrityVerdict(True, "", "", tuple(warnings))


# ---------------------------------------------------------------------------
# Cost model
# ---------------------------------------------------------------------------
def entry_cost_price(
    spread_points: float, spec: SymbolSpec, scenario: Scenario
) -> Tuple[float, float, float]:
    """Return (half spread, slippage, total entry cost) in PRICE units.

    ASSUMPTION: a market entry pays HALF the observed quoted spread relative to
    the mid plus an adverse slippage of ``scenario.slip_ticks`` ticks. The CSV
    OHLC is quote data, so this is a model of an entry, not a fill.
    """
    spread_price = float(spread_points) * spec.point
    half_spread = 0.5 * spread_price
    slippage = scenario.slip_ticks * spec.tick_size
    return half_spread, slippage, half_spread + slippage


def _exit_kind(outcome: Any) -> str:
    if outcome is None:
        return ""
    if outcome.exit_type == "TARGET":
        return "TARGET_FILL"
    if outcome.exit_type == "STOP":
        return "GAP_STOP_FILL" if outcome.gap_stop else "STOP_FILL"
    if outcome.exit_type == "EXPIRED":
        return "EXPIRED_CENSORED_MARK"
    if outcome.exit_type == "AMBIGUOUS":
        return "UNRESOLVED_AMBIGUOUS"
    return ""


def build_net_row(
    gross: GrossRow,
    scenario: Scenario,
    *,
    account_currency: str,
    commission_assumed_usd_per_lot_side: float,
    commission_probe_usd_per_lot_side: float,
    swap_probe_days_scale: float = 1.0,
) -> NetRow:
    """Apply the explicit cost model to one gross row under one scenario."""
    signal = gross.signal
    spec = gross.spec
    outcome = gross.outcome
    side = str(signal.side)
    risk = gross.risk_price
    notes: List[str] = []

    row = NetRow(
        gross=gross,
        scenario=scenario,
        point=spec.point,
        tick_size=spec.tick_size,
        spread_points=gross.spread_points,
        spread_price=gross.spread_price,
        half_spread_price=None,
        entry_slippage_price=None,
        entry_cost_price=None,
        entry_fill_price=None,
        gross_exit_price=None,
        exit_kind="",
        exit_slippage_price=None,
        exit_fill_price=None,
        risk_price=risk,
        gross_r=gross.gross_r,
        spread_slippage_cost_r=None,
        commission_assumed_price=None,
        commission_assumed_r=None,
        cost_r=None,
        net_r=None,
        mfe_r_net=None,
        mae_r_net=None,
        censored=False,
        bars_to_exit=outcome.bars_to_exit if outcome is not None else None,
        minutes_to_exit=outcome.minutes_to_exit if outcome is not None else None,
        commission_assumed_usd_per_lot_side=commission_assumed_usd_per_lot_side,
        commission_probe_usd_per_lot_side=commission_probe_usd_per_lot_side,
        commission_probe_price=None,
        commission_probe_r=None,
        net_r_commission_probe=None,
        swap_probe_usd_per_lot_per_day=None,
        swap_probe_r=None,
        net_r_swap_probe=None,
        notes="",
    )
    if not gross.integrity_ok or outcome is None or risk is None or risk <= 0:
        row.notes = gross.integrity_detail or "reference not costable"
        return row

    if gross.spread_points is None:
        row.notes = "entry spread unavailable; cannot cost"
        return row

    half_spread, slippage, entry_cost = entry_cost_price(gross.spread_points, spec, scenario)
    entry = float(signal.entry_price)
    entry_fill = entry + entry_cost if side == "BUY" else entry - entry_cost
    row.half_spread_price = half_spread
    row.entry_slippage_price = slippage
    row.entry_cost_price = entry_cost
    row.entry_fill_price = entry_fill

    row.exit_kind = _exit_kind(outcome)
    gross_exit = outcome.exit_price
    row.gross_exit_price = gross_exit
    exit_slip = 0.0
    exit_fill: Optional[float] = None
    if outcome.exit_type == "TARGET":
        # ASSUMPTION: a structural target is a resting order filled exactly at the
        # level. No favourable slippage is ever booked; no spread is charged on a
        # limit fill in this model (documented limitation, see the doc).
        exit_fill = float(gross_exit)
        exit_slip = 0.0
    elif outcome.exit_type == "STOP":
        # ASSUMPTION: the protective stop is a market fill, so it pays adverse
        # slippage and can never fill better than the stop. On a gap the Phase 2
        # bar-open exit is already worse than the stop; the slippage is added on
        # top of it.
        exit_slip = slippage
        exit_fill = float(gross_exit) - exit_slip if side == "BUY" else float(gross_exit) + exit_slip
    elif outcome.exit_type == "EXPIRED":
        # CENSORED mark-to-market. The Phase 2 close is a mark, not a fill; the
        # overlay charges adverse slippage so the censored mark is not flattered.
        exit_slip = slippage
        exit_fill = float(gross_exit) - exit_slip if side == "BUY" else float(gross_exit) + exit_slip
        row.censored = True
    else:  # AMBIGUOUS: no defensible exit price exists
        exit_fill = None
        exit_slip = 0.0

    row.exit_slippage_price = exit_slip if exit_fill is not None else None
    row.exit_fill_price = exit_fill

    # MFE/MAE overlay: the entry fill is worse than the reference by entry_cost,
    # so the favourable excursion shrinks and the adverse one grows by exactly
    # that amount. Both are still bounded by the protective levels.
    if outcome.mfe_price is not None:
        mfe_net = max(0.0, float(outcome.mfe_price) - entry_cost)
        row.mfe_r_net = mfe_net / risk
    if outcome.mae_price is not None:
        mae_net = float(outcome.mae_price) + entry_cost
        row.mae_r_net = mae_net / risk

    if exit_fill is None:
        row.notes = "AMBIGUOUS: no defensible exit price, excluded from every R aggregate"
        return row

    gross_r = gross.gross_r
    if gross_r is None:
        row.notes = "Phase 2 could not score this exit; overlay not computed"
        return row

    move = (exit_fill - entry_fill) if side == "BUY" else (entry_fill - exit_fill)
    net_r = move / risk
    spread_slippage_cost_r = (entry_cost + exit_slip) / risk
    row.spread_slippage_cost_r = spread_slippage_cost_r

    # Commission: UNKNOWN in the data. The default assumed value is 0 and is
    # stated explicitly; a non-zero user value is honoured in the headline.
    commission_price = None
    commission_r = 0.0
    if commission_assumed_usd_per_lot_side != 0.0:
        commission_price = spec.usd_to_price(2.0 * commission_assumed_usd_per_lot_side)
        if commission_price is None:
            raise CostModelError(
                f"cannot convert a commission of {commission_assumed_usd_per_lot_side} "
                f"USD/lot/side into price units for {spec.research_label} "
                f"(trade_tick_value={spec.tick_value}); refusing to fabricate a "
                "commission-in-R number",
                EXIT_USAGE,
            )
        commission_r = commission_price / risk
    row.commission_assumed_price = commission_price
    row.commission_assumed_r = commission_r

    row.cost_r = spread_slippage_cost_r + commission_r
    row.net_r = gross_r - row.cost_r
    if row.net_r - gross_r > 1e-12:
        raise CostModelError(
            f"internal invariant broken: overlay improved netR ({row.net_r}) over "
            f"grossR ({gross_r}) for signalId={signal.signal_id!r}",
            EXIT_INTERNAL,
        )

    # ---- explicitly labelled probes (never part of the headline netR) ----
    probe_scale = spec.price_per_usd()
    if probe_scale is not None and account_currency == "USD":
        commission_probe_price = (2.0 * commission_probe_usd_per_lot_side) * probe_scale
        row.commission_probe_price = commission_probe_price
        row.commission_probe_r = commission_probe_price / risk
        row.net_r_commission_probe = row.net_r - row.commission_probe_r
    else:
        notes.append("COMMISSION_PROBE_UNAVAILABLE")

    swap_usd_per_day = spec.swap_usd_per_lot_per_day(side)
    row.swap_probe_usd_per_lot_per_day = swap_usd_per_day
    days = 0.0
    if outcome.minutes_to_exit is not None:
        days = max(0.0, float(outcome.minutes_to_exit)) / 1440.0
    if swap_usd_per_day is not None and probe_scale is not None:
        swap_price_per_day = swap_usd_per_day * probe_scale
        row.swap_probe_r = (swap_price_per_day * days * swap_probe_days_scale) / risk
        row.net_r_swap_probe = row.net_r + row.swap_probe_r
    else:
        notes.append("SWAP_PROBE_UNAVAILABLE")

    row.notes = "; ".join(notes)
    return row


# ---------------------------------------------------------------------------
# Run orchestration
# ---------------------------------------------------------------------------
def _resolve_horizon(horizon_bars: Optional[int], horizon_mode: str) -> Tuple[Optional[int], str]:
    if horizon_mode == "unlimited" or horizon_bars is None:
        return None, "unlimited"
    if horizon_bars <= 0:
        raise CostModelError("--horizon-bars must be a positive integer or 'unlimited'", EXIT_USAGE)
    label = f"{horizon_bars} M1 bars"
    if horizon_bars == 1440:
        label += " (24 h)"
    elif horizon_bars % 1440 == 0:
        label += f" ({horizon_bars // 1440} x 24 h)"
    return horizon_bars, label


def _id_sort_key(signal_id: str):
    raw = (signal_id or "").strip()
    try:
        return (0, int(raw), "")
    except ValueError:
        return (1, 0, raw)


def _signal_sort_key(signal: Any):
    return (
        signal.symbol,
        signal.entry_bar_time,
        _id_sort_key(signal.signal_id),
        signal.line_no,
    )


def _order_names(present: Iterable[str], preferred: Sequence[str]) -> List[str]:
    found = set(present)
    ordered = [name for name in preferred if name in found]
    ordered += sorted(found - set(ordered))
    return ordered


def _group(rows: Sequence[Any], attribute: str) -> Dict[str, List[Any]]:
    grouped: Dict[str, List[Any]] = {}
    for row in rows:
        key = getattr(row.signal, attribute)
        grouped.setdefault(key, []).append(row)
    return grouped


def _scenarios_from_names(
    names: Sequence[str], slip_ticks: Dict[str, int]
) -> List[Scenario]:
    selected: List[Scenario] = []
    for name in SCENARIO_ORDER:
        if name in names:
            selected.append(Scenario(name=name, slip_ticks=int(slip_ticks[name])))
    if not selected:
        raise CostModelError("no slippage scenario selected", EXIT_USAGE)
    return selected


def run_model(
    signals_path: Path,
    data_dir: Path,
    specs_path: Path,
    out_dir: Path,
    *,
    horizon_bars: Optional[int] = 1440,
    horizon_mode: str = "bars",
    scenario_names: Sequence[str] = ("normal", "elevated", "stress"),
    slip_ticks: Optional[Dict[str, int]] = None,
    commission_assumed_usd_per_lot_side: float = DEFAULT_COMMISSION_ASSUMED_USD_PER_LOT_SIDE,
    commission_probe_usd_per_lot_side: float = DEFAULT_COMMISSION_PROBE_USD_PER_LOT_SIDE,
    swap_probe_days_scale: float = 1.0,
    skip_missing_data: bool = False,
) -> ModelResult:
    """Load inputs, classify every APPROVED signal, overlay costs, write outputs."""
    p2 = phase2_module()
    horizon, horizon_label = _resolve_horizon(horizon_bars, horizon_mode)
    scenarios = _scenarios_from_names(tuple(scenario_names), slip_ticks or DEFAULT_SLIP_TICKS)

    try:
        signals, signals_meta = p2.load_signals(signals_path)
    except Exception as exc:  # Phase 2 StudyError
        raise _translate_phase2_error(exc) from exc

    specs, spec_meta = load_specs(specs_path)

    symbols_in_signals: List[str] = []
    for signal in signals:
        if signal.symbol not in symbols_in_signals:
            symbols_in_signals.append(signal.symbol)

    series_by_symbol: Dict[str, Any] = {}
    spread_by_symbol: Dict[str, SpreadTable] = {}
    missing_symbols: List[str] = []
    available_csvs = (
        sorted(p.name for p in data_dir.glob("*_M1.csv") if p.is_file())
        if data_dir.is_dir()
        else []
    )
    if symbols_in_signals and not data_dir.is_dir():
        raise CostModelError(f"M1 data directory not found: {data_dir}", EXIT_MISSING_DATA)

    for symbol in symbols_in_signals:
        try:
            resolve_spec(symbol, specs)
        except CostModelError:
            raise
        path = p2._resolve_series_path(data_dir, symbol)
        if path is None:
            if skip_missing_data:
                missing_symbols.append(symbol)
                continue
            hint = p2._symbol_hint(symbol, available_csvs)
            raise CostModelError(
                f"M1 candle file missing for symbol {symbol}: expected "
                f"{data_dir / (symbol + '_M1.csv')}. Available *_M1.csv files in "
                f"{data_dir}: {', '.join(available_csvs) if available_csvs else '(none)'}. "
                + hint
                + "Refusing to analyse without the raw data (no synthetic prices are used).",
                EXIT_MISSING_DATA,
            )
        try:
            series_by_symbol[symbol] = p2.load_candles(path, symbol)
        except Exception as exc:  # Phase 2 StudyError
            raise _translate_phase2_error(exc) from exc
        spread_by_symbol[symbol] = load_spread_table(path, symbol)

    signals = sorted(signals, key=_signal_sort_key)

    gross_rows: List[GrossRow] = []
    for signal in signals:
        spec = resolve_spec(signal.symbol, specs)
        series = series_by_symbol.get(signal.symbol)
        if series is None:
            verdict = IntegrityVerdict(
                False,
                "SYMBOL_DATA_MISSING",
                f"M1 data for {signal.symbol} was not supplied; skipped",
                (),
            )
            spread_points = None
        else:
            spread_table = spread_by_symbol[signal.symbol]
            spread_points = spread_table.by_time.get(signal.entry_bar_time)
            verdict = validate_references(signal, series, spec, spread_points)

        risk_price: Optional[float] = None
        entry = float(signal.entry_price)
        stop = float(signal.stop_price)
        if math.isfinite(entry) and math.isfinite(stop) and entry != stop:
            risk_price = abs(entry - stop)
        risk_points = risk_price / spec.point if risk_price is not None and spec.point > 0 else None

        outcome = None
        analysis_notes: List[str] = list(verdict.warnings)
        if verdict.ok:
            try:
                outcome = p2.analyze_signal(
                    signal, series, horizon, horizon_label=horizon_label
                )
            except Exception as exc:  # Phase 2 StudyError
                raise _translate_phase2_error(exc) from exc
            analysis_notes.extend(outcome.notes)
            if outcome.exit_type == "INVALID_REFERENCES":
                # Defensive: the Phase 2 layer rejected what we accepted.
                verdict = IntegrityVerdict(
                    False,
                    outcome.reason_code or "PHASE2_INVALID_REFERENCES",
                    _sanitize_note("; ".join(outcome.notes)),
                    verdict.warnings,
                )
                outcome = None

        spread_price = (
            spread_points * spec.point if spread_points is not None else None
        )
        gross_rows.append(
            GrossRow(
                signal=signal,
                spec=spec,
                integrity_ok=verdict.ok,
                integrity_reason=verdict.reason_code,
                integrity_detail=verdict.detail,
                warnings=tuple(analysis_notes),
                outcome=outcome,
                spread_points=spread_points,
                spread_price=spread_price,
                risk_price=risk_price,
                risk_points=risk_points,
            )
        )

    net_rows: Dict[str, List[NetRow]] = {}
    for scenario in scenarios:
        net_rows[scenario.name] = [
            build_net_row(
                row,
                scenario,
                account_currency=spec_meta.account_currency,
                commission_assumed_usd_per_lot_side=commission_assumed_usd_per_lot_side,
                commission_probe_usd_per_lot_side=commission_probe_usd_per_lot_side,
                swap_probe_days_scale=swap_probe_days_scale,
            )
            for row in gross_rows
        ]

    result = ModelResult(
        signals_path=signals_path,
        data_dir=data_dir,
        specs_path=specs_path,
        out_dir=out_dir,
        signals_meta=signals_meta,
        spec_meta=spec_meta,
        specs=specs,
        series_by_symbol=series_by_symbol,
        spread_by_symbol=spread_by_symbol,
        missing_symbols=missing_symbols,
        horizon_bars=horizon,
        horizon_label=horizon_label,
        scenarios=scenarios,
        gross_rows=gross_rows,
        net_rows=net_rows,
        commission_assumed_usd_per_lot_side=commission_assumed_usd_per_lot_side,
        commission_probe_usd_per_lot_side=commission_probe_usd_per_lot_side,
    )

    out_dir.mkdir(parents=True, exist_ok=True)
    write_gross_tsv(result, out_dir / "outcomes_gross.tsv")
    for scenario in scenarios:
        write_net_tsv(
            result, scenario, out_dir / f"outcomes_net_{scenario.name}.tsv"
        )
    write_scenario_assumptions(result, out_dir / "scenario_assumptions.txt")
    write_integrity_report(result, out_dir / "integrity_report.txt")
    write_summary(result, out_dir / "summary.txt")

    result.out_files = sorted(out_dir.glob("*"))
    return result


# ---------------------------------------------------------------------------
# Output: outcomes_gross.tsv
# ---------------------------------------------------------------------------
GROSS_HEADER = [
    "signalId", "symbol", "strategy", "side", "session", "entryBarTime",
    "entryTime", "entryPrice", "stopPrice", "targetPrice", "riskPrice",
    "riskPoints", "targetR", "spreadPointsEntry", "spreadPriceEntry",
    "integrityStatus", "integrityReason", "exitType", "exitTime", "exitPrice",
    "grossR", "barsToExit", "minutesToExit", "mfePrice", "maePrice", "mfeR",
    "maeR", "gapStop", "gapTarget", "barsTracked", "notes",
]


def gross_row_values(row: GrossRow) -> List[str]:
    signal = row.signal
    outcome = row.outcome
    target_r = outcome.target_r if outcome is not None else None
    return [
        signal.signal_id,
        signal.symbol,
        signal.strategy,
        signal.side,
        signal.session,
        fmt_time(signal.entry_bar_time),
        fmt_time(outcome.entry_time if outcome is not None else signal.entry_bar_time + ONE_MINUTE),
        fmt_price(signal.entry_price),
        fmt_price(signal.stop_price),
        fmt_price(signal.target_price),
        fmt_price(row.risk_price),
        fmt_points(row.risk_points),
        fmt_r(target_r),
        fmt_points(row.spread_points),
        fmt_price(row.spread_price),
        row.status,
        row.integrity_reason,
        row.exit_type,
        fmt_time(outcome.exit_time if outcome is not None else None),
        fmt_price(outcome.exit_price if outcome is not None else None),
        fmt_r(row.gross_r),
        str(outcome.bars_to_exit) if outcome is not None and outcome.bars_to_exit is not None else "",
        str(outcome.minutes_to_exit) if outcome is not None and outcome.minutes_to_exit is not None else "",
        fmt_price(outcome.mfe_price if outcome is not None else None),
        fmt_price(outcome.mae_price if outcome is not None else None),
        fmt_r(outcome.mfe_r if outcome is not None else None),
        fmt_r(outcome.mae_r if outcome is not None else None),
        fmt_bool(bool(outcome.gap_stop) if outcome is not None else False),
        fmt_bool(bool(outcome.gap_target) if outcome is not None else False),
        str(outcome.bars_tracked) if outcome is not None else "",
        _sanitize_note("; ".join(row.warnings)),
    ]


def write_gross_tsv(result: ModelResult, path: Path) -> None:
    lines = ["\t".join(GROSS_HEADER)]
    for row in result.gross_rows:
        lines.append("\t".join(gross_row_values(row)))
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


# ---------------------------------------------------------------------------
# Output: outcomes_net_<scenario>.tsv
# ---------------------------------------------------------------------------
NET_HEADER = [
    "signalId", "symbol", "strategy", "side", "session", "entryBarTime",
    "scenario", "slipTicks", "point", "tickSize",
    "spreadPointsEntry", "spreadPriceEntry", "halfSpreadPrice",
    "entrySlippagePrice", "entryCostPrice", "entryFillPrice",
    "grossExitPrice", "exitKind", "exitSlippagePrice", "exitFillPrice",
    "riskPrice", "grossR", "spreadSlippageCostR",
    "commissionAssumedUsdPerLotSide", "commissionAssumedPrice", "commissionAssumedR",
    "costR", "netR", "mfeRNet", "maeRNet", "censored", "barsToExit",
    "minutesToExit", "commissionProbeUsdPerLotSide", "commissionProbePrice",
    "commissionProbeR", "netRCommissionProbe", "swapProbeUsdPerLotPerDay",
    "swapProbeR", "netRSwapProbe", "integrityStatus", "notes",
]


def net_row_values(row: NetRow) -> List[str]:
    signal = row.gross.signal
    return [
        signal.signal_id,
        signal.symbol,
        signal.strategy,
        signal.side,
        signal.session,
        fmt_time(signal.entry_bar_time),
        row.scenario.name,
        str(row.scenario.slip_ticks),
        fmt_price(row.point),
        fmt_price(row.tick_size),
        fmt_points(row.spread_points),
        fmt_price(row.spread_price),
        fmt_price(row.half_spread_price),
        fmt_price(row.entry_slippage_price),
        fmt_price(row.entry_cost_price),
        fmt_price(row.entry_fill_price),
        fmt_price(row.gross_exit_price),
        row.exit_kind,
        fmt_price(row.exit_slippage_price),
        fmt_price(row.exit_fill_price),
        fmt_price(row.risk_price),
        fmt_r(row.gross_r),
        fmt_r(row.spread_slippage_cost_r),
        fmt_price(row.commission_assumed_usd_per_lot_side),
        fmt_price(row.commission_assumed_price),
        fmt_r(row.commission_assumed_r),
        fmt_r(row.cost_r),
        fmt_r(row.net_r),
        fmt_r(row.mfe_r_net),
        fmt_r(row.mae_r_net),
        fmt_bool(row.censored),
        str(row.bars_to_exit) if row.bars_to_exit is not None else "",
        str(row.minutes_to_exit) if row.minutes_to_exit is not None else "",
        fmt_price(row.commission_probe_usd_per_lot_side),
        fmt_price(row.commission_probe_price),
        fmt_r(row.commission_probe_r),
        fmt_r(row.net_r_commission_probe),
        fmt_price(row.swap_probe_usd_per_lot_per_day),
        fmt_r(row.swap_probe_r),
        fmt_r(row.net_r_swap_probe),
        row.gross.status,
        _sanitize_note(row.notes),
    ]


def write_net_tsv(result: ModelResult, scenario: Scenario, path: Path) -> None:
    lines = ["\t".join(NET_HEADER)]
    for row in result.net_rows[scenario.name]:
        lines.append("\t".join(net_row_values(row)))
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


# ---------------------------------------------------------------------------
# Distribution helpers
# ---------------------------------------------------------------------------
def _quantile(sorted_values: Sequence[float], q: float) -> float:
    if not sorted_values:
        raise ValueError("empty sample")
    if len(sorted_values) == 1:
        return float(sorted_values[0])
    position = q * (len(sorted_values) - 1)
    lower = int(math.floor(position))
    upper = min(lower + 1, len(sorted_values) - 1)
    fraction = position - lower
    return float(sorted_values[lower]) * (1.0 - fraction) + float(sorted_values[upper]) * fraction


def _spread_stats(values: Sequence[float]) -> str:
    if not values:
        return "n=0"
    ordered = sorted(float(v) for v in values)
    return (
        f"n={len(ordered):<6} mean={_trim_decimal(statistics.fmean(ordered), 3):<8} "
        f"min={_trim_decimal(ordered[0], 3):<8} "
        f"p25={_trim_decimal(_quantile(ordered, 0.25), 3):<8} "
        f"median={_trim_decimal(_quantile(ordered, 0.50), 3):<8} "
        f"p75={_trim_decimal(_quantile(ordered, 0.75), 3):<8} "
        f"p99={_trim_decimal(_quantile(ordered, 0.99), 3):<8} "
        f"max={_trim_decimal(ordered[-1], 3)}"
    )


def _dist(values: Sequence[float], *, signed: bool = True) -> str:
    if not values:
        return "n=0"
    formatter = _stat_signed if signed else _stat
    mean = statistics.fmean(values)
    median = statistics.median(values)
    return (
        f"n={len(values):<3} mean={formatter(mean):<9} median={formatter(median):<9} "
        f"min={formatter(min(values)):<9} max={formatter(max(values)):<9} "
        f"sum={formatter(sum(values))}"
    )


def _counts_by_exit_type(rows: Sequence[GrossRow]) -> Dict[str, int]:
    counts = {name: 0 for name in OUTCOME_ORDER}
    for row in rows:
        counts[row.exit_type] = counts.get(row.exit_type, 0) + 1
    return counts


def _scored(rows: Sequence[NetRow], *, include_censored: bool) -> List[float]:
    values: List[float] = []
    for row in rows:
        if not row.gross.integrity_ok or row.net_r is None:
            continue
        if not include_censored and row.censored:
            continue
        values.append(row.net_r)
    return values


def _net_rows_for(result: ModelResult, scenario: Scenario) -> List[NetRow]:
    return result.net_rows.get(scenario.name, [])


def _entry_spread_values(result: ModelResult) -> List[float]:
    return [
        float(row.spread_points)
        for row in result.gross_rows
        if row.spread_points is not None
    ]


def _median_entry_spread_by_symbol(result: ModelResult) -> Dict[str, Optional[float]]:
    grouped: Dict[str, List[float]] = {}
    for row in result.gross_rows:
        if row.spread_points is not None:
            grouped.setdefault(row.signal.symbol, []).append(float(row.spread_points))
    return {
        symbol: (statistics.median(values) if values else None)
        for symbol, values in grouped.items()
    }


# ---------------------------------------------------------------------------
# Output: scenario_assumptions.txt
# ---------------------------------------------------------------------------
def write_scenario_assumptions(result: ModelResult, path: Path) -> None:
    lines: List[str] = []

    def add(text: str = "") -> None:
        lines.append(text)

    add("=" * 100)
    add("PHASE 4C - SCENARIO ASSUMPTIONS AND EXACT COST MODEL")
    add("Descriptive overlay on the Phase 2F gross outcome study. NOT a profitability backtest.")
    add("=" * 100)
    add()
    add("LABELS USED THROUGHOUT")
    add("-----------------------")
    add("OBSERVED     : read from a supplied file; not invented by this tool.")
    add("ASSUMPTION   : chosen by this tool because the data does not contain the number;")
    add("               justified below and accompanied by a sensitivity.")
    add("UNKNOWN      : the broker fact is absent from every supplied file. No value is")
    add("               fabricated; the default is stated explicitly.")
    add("NOT MODELLED : deliberately outside this layer; the reason is stated.")
    add()
    add("1. PROVENANCE")
    add("--------------")
    add(f"signals file          : {result.signals_path.resolve()}")
    add(f"signals sha256        : {result.signals_meta.get('sha256', '')}")
    add(f"M1 data directory     : {result.data_dir.resolve()}")
    add(f"symbol-spec file      : {result.specs_path.resolve()}")
    add(f"symbol-spec sha256    : {result.spec_meta.sha256}")
    add(f"preflight export_utc  : {result.spec_meta.export_utc or '(absent)'}")
    add(f"account currency      : {result.spec_meta.account_currency or '(absent)'}")
    add(f"account leverage      : {result.spec_meta.leverage if result.spec_meta.leverage is not None else '(absent)'}")
    add(f"Phase 4C tool         : {Path(__file__).resolve()}")
    add(f"Phase 4C tool sha256  : {sha256_of_file(Path(__file__).resolve())}")
    add(f"Phase 2F tool         : {_locate_phase2_module()}")
    add(f"Phase 2F tool sha256  : {phase2_sha256()}")
    add("The gross classification is produced by calling the Phase 2F tracking function")
    add("directly; this document describes only the cost overlay added on top of it.")
    add()
    for symbol in sorted(result.spread_by_symbol):
        table = result.spread_by_symbol[symbol]
        add(f"M1 series {symbol}:")
        add(f"  file={table.path.resolve()}")
        add(f"  sha256={table.sha256}")
        add(f"  rows_read={table.rows_read} rows_with_spread={table.rows_with_spread} "
            f"blank_spread={table.rows_blank_spread} negative_spread={table.rows_negative_spread} "
            f"duplicate_timestamps={table.duplicate_timestamps}")
    add()
    add("2. EXACT COST MODEL (all quantities in PRICE units unless stated)")
    add("---------------------------------------------------------------")
    add("  point          p  = spec.point                       [OBSERVED]")
    add("  tick size      ts = spec.trade_tick_size             [OBSERVED]")
    add("  spread points  s  = spread column of the ENTRY bar   [OBSERVED]")
    add("  spread price   sp = s * p                            [OBSERVED]")
    add("  half spread    hs = sp / 2                            [ASSUMPTION: model of a market entry]")
    add("  slippage       sl = slip_ticks * ts                   [ASSUMPTION: scenario]")
    add("  entry cost     ec = hs + sl")
    add("  BUY  entry fill = entryPrice + ec")
    add("  SELL entry fill = entryPrice - ec")
    add("  STOP exit:  BUY fill = stopPrice/gap-open - sl ; SELL fill = stopPrice/gap-open + sl")
    add("  TARGET exit: fill = targetPrice exactly (no favourable slippage is booked)")
    add("  EXPIRED mark: last tracked close - sl (BUY) / + sl (SELL); CENSORED, not realised")
    add("  spread+slippage cost in R = (ec + exit_slippage) / riskPrice")
    add("  riskPrice = |entryPrice - stopPrice|  (identical to the Phase 2 R unit)")
    add("  netR = grossR - spread+slippage cost in R - commission assumed in R")
    add()
    add("The risk unit is NOT widened to the worse entry fill: netR is measured against")
    add("the signal's own reference R so gross and net are directly comparable and the")
    add("entry cost appears explicitly as an R loss instead of being hidden in a larger")
    add("denominator. This is a presentation choice, documented, and it is conservative")
    add("in the sense that no cost is omitted.")
    add()
    add("3. CLASSIFICATION OF EVERY NUMBER IN THE MODEL")
    add("----------------------------------------------")
    add("  point (p)                 OBSERVED   preflight spec")
    add("  tick size (ts)            OBSERVED   preflight spec")
    add("  stops level               OBSERVED   preflight spec (used by integrity, not cost)")
    add("  entry spread s            OBSERVED   '<SYMBOL>_M1.csv' spread column, entry bar")
    add("  entry half spread         ASSUMPTION modelled as half the quoted spread relative")
    add("                                       to the mid; the CSV OHLC is quote data, so")
    add("                                       this is a model of an entry, never a fill.")
    add("  entry slippage            ASSUMPTION per scenario, in ticks (see section 4)")
    add("  stop-exit slippage        ASSUMPTION same ticks, adverse, never better")
    add("  target exit price         OBSERVED   structural level; no favourable slippage")
    add("  exit spread               NOT MODELLED (see section 8 limitation L4)")
    add("  commission                UNKNOWN    default 0.00 USD/lot/side, explicit")
    add("  commission probe          ASSUMPTION 3.50 USD/lot/side, sensitivity only")
    add("  swap / financing          NOT MODELLED (see section 7)")
    add("  swap probe                ASSUMPTION current terminal snapshot, sensitivity only")
    add("  position size / equity    NOT MODELLED (no money P&L anywhere)")
    add()
    add("4. SLIPPAGE SCENARIOS (ASSUMPTIONS)")
    add("-----------------------------------")
    add("Why these numbers: the M1 CSV has no execution log and no tick data, so the only")
    add("defensible choice is a small, explicit, monotone ladder. 1 tick is a plausible")
    add("normal-condition market-fill deviation on the symbols quoted (EURUSD 0.1 pip,")
    add("XAUUSD 0.001 USD); 3 and 6 ticks are stress multiples of it, not measurements.")
    add("They are parameters (--slip-ticks-normal/elevated/stress) and every table is")
    add("reported per scenario so the sensitivity is visible rather than assumed away.")
    add()
    header = (
        f"{'scenario':<10}{'slip ticks':>11}"
        + "".join(f"{symbol + ' slip':>18}" for symbol in sorted(result.specs))
    )
    add(header)
    add("-" * len(header))
    for scenario in result.scenarios:
        row = f"{scenario.name:<10}{scenario.slip_ticks:>11}"
        for symbol in sorted(result.specs):
            spec = result.specs[symbol]
            row += f"{fmt_price(scenario.slip_ticks * spec.tick_size):>18}"
        add(row)
    add()
    add("Sensitivity (cost in R per side) is printed in section 6 for this run's signals.")
    add()
    add("5. COMMISSION - UNKNOWN, DEFAULT 0, EXPLICIT")
    add("--------------------------------------------")
    add("No commission schedule is present in signals.tsv, the M1 CSVs or preflight.json.")
    add("  headline commission assumed in netR : "
        f"{fmt_price(result.commission_assumed_usd_per_lot_side)} USD/lot/side")
    add("  (0.00 means commission is NOT in the headline netR. This is stated, not hidden.)")
    add()
    add(f"  sensitivity probe                    : {fmt_price(result.commission_probe_usd_per_lot_side)}"
        " USD/lot/side, round-trip = 2x")
    add("  Conversion used: price_per_USD = trade_tick_size / trade_tick_value, because")
    add("  trade_tick_value is by definition the account-currency value of one tick for")
    add("  1.00 lot. It is defensible only when the probe currency equals the account")
    add(f"  currency; preflight account currency = {result.spec_meta.account_currency or '(absent)'}.")
    if result.spec_meta.account_currency != "USD":
        add("  -> account currency is not USD: the USD probe is NOT converted and is left")
        add("     blank (COMMISSION_PROBE_UNAVAILABLE). No schedule is invented.")
    else:
        add("  -> probe is convertible for every symbol with a positive trade_tick_value:")
        for symbol in sorted(result.specs):
            spec = result.specs[symbol]
            price = spec.usd_to_price(2.0 * result.commission_probe_usd_per_lot_side)
            if price is None:
                add(f"     {symbol}: conversion unavailable (trade_tick_value={spec.tick_value})")
            else:
                add(f"     {symbol}: {fmt_price(2.0 * result.commission_probe_usd_per_lot_side)} USD"
                    f" -> {fmt_price(price)} price units per lot per round trip")
    add("  The probe NEVER enters the headline netR; it is a separate column in every")
    add("  outcomes_net_<scenario>.tsv and a separate row in summary.txt.")
    add()
    add("6. WHAT ONE TICK / ONE POINT IS WORTH IN R (this run)")
    add("----------------------------------------------------")
    any_row = False
    add(f"{'signalId':<10}{'symbol':<9}{'riskPrice':>14}{'1 tick in R':>14}{'1 point in R':>15}")
    add("-" * 62)
    for row in result.gross_rows:
        if row.risk_price is None or row.risk_price <= 0:
            continue
        any_row = True
        add(f"{row.signal.signal_id or '<empty>':<10}{row.signal.symbol:<9}"
            f"{fmt_price(row.risk_price):>14}"
            f"{fmt_r(row.spec.tick_size / row.risk_price):>14}"
            f"{fmt_r(row.spec.point / row.risk_price):>15}")
    if not any_row:
        add("(no costable signal in this run)")
    add()
    add("A stop only a few points away makes spread and slippage dominate R. That is a")
    add("property of the approved reference, not of this overlay: the risk unit is tiny")
    add("relative to the observed spread, so the cost-to-risk ratio is large. It is")
    add("reported, not corrected.")
    add()
    add("7. SWAP / FINANCING - NOT MODELLED")
    add("----------------------------------")
    add("Reason: the repository has no historical swap/financing series. preflight.json")
    add("holds the CURRENT terminal snapshot (swap_long / swap_short in points, swap_mode),")
    add("which is a broker fact at capture time but not at signal time, and it does not")
    add("tell us how many rollovers the position actually crossed.")
    add("Therefore swap is excluded from the headline netR.")
    add("A clearly labelled probe is reported instead: swap_usd_per_lot_per_day = swap_points")
    add("* point * trade_tick_value / trade_tick_size, prorated by tracked holding time")
    add("(minutesToExit / 1440) and converted to price with trade_tick_size/trade_tick_value.")
    add("ASSUMPTION: prorating a daily charge by tracked holding time is not how MT5 charges")
    add("swap (it charges at the rollover instant, with a triple charge on the configured")
    add("weekday); the probe is therefore illustrative only. The horizon is short")
    add("(" + result.horizon_label + "), so at most one rollover can fall inside it.")
    add()
    if result.specs:
        add(f"{'symbol':<9}{'swap_long':>12}{'swap_short':>12}{'swap_mode':>11}"
            f"{'BUY USD/lot/day':>17}{'SELL USD/lot/day':>18}")
        add("-" * 79)
        for symbol in sorted(result.specs):
            spec = result.specs[symbol]
            long_usd = spec.swap_usd_per_lot_per_day("BUY")
            short_usd = spec.swap_usd_per_lot_per_day("SELL")
            add(f"{symbol:<9}"
                f"{fmt_price(spec.swap_long):>12}{fmt_price(spec.swap_short):>12}"
                f"{(str(spec.swap_mode) if spec.swap_mode is not None else ''):>11}"
                f"{(fmt_price(long_usd) if long_usd is not None else 'unavailable'):>17}"
                f"{(fmt_price(short_usd) if short_usd is not None else 'unavailable'):>18}")
        add()
        add("These are CURRENT snapshot values, not historical swap for the signal dates.")
    add()
    add("8. RESIDUAL LIMITATIONS OF THE COST MODEL")
    add("-----------------------------------------")
    add("L1. No fills: entries, stops and marks are modelled prices, not executions.")
    add("L2. Half the quoted spread is charged on entry only; intrabar spread widening,")
    add("    spread spikes at news and variable spread are not modelled beyond the entry")
    add("    bar's observed value.")
    add("L3. Slippage is a constant tick count per side; no volume, latency, requote or")
    add("    rejection model exists.")
    add("L4. Exit spread is NOT modelled. A market stop that crosses the spread would pay")
    add("    roughly another half spread; target exits are modelled as limit fills at the")
    add("    level. Net R on STOP exits is therefore mildly optimistic and STOP losses")
    add("    mildly understated. Direction of the residual bias is stated, not hidden.")
    add("L5. Commission is unknown and defaults to 0 in the headline.")
    add("L6. Swap is not modelled in the headline; the probe is snapshot-based.")
    add("L7. MFE/MAE net overlay only shifts the entry reference by the entry cost; it does")
    add("    not charge an exit cost, because MFE/MAE are excursions before the exit.")
    add("L8. The sample is small and the signals are clustered along two price paths; the")
    add("    effective number of independent observations is far below the row count.")
    add("    Every number here is descriptive of the listed rows only.")
    add()
    add("9. NO PROFITABILITY CLAIM")
    add("-------------------------")
    add("Nothing in this layer is a P&L, an equity curve, an expectancy or a profitability")
    add("claim. Costs are modelled from a spread column and an assumed slippage ladder,")
    add("not from an execution log. The signals are correlated campaigns, so the effective")
    add("sample is far smaller than the row count and results are descriptive.")
    add()
    add("END OF ASSUMPTIONS")
    add("=" * 100)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


# ---------------------------------------------------------------------------
# Output: integrity_report.txt
# ---------------------------------------------------------------------------
def write_integrity_report(result: ModelResult, path: Path) -> None:
    lines: List[str] = []

    def add(text: str = "") -> None:
        lines.append(text)

    add("=" * 100)
    add("PHASE 4C - SIGNAL INTEGRITY AND BROKER-SPEC REPORT")
    add("Validated BEFORE any price is interpreted. Invalid references are excluded from")
    add("every R aggregate and are listed here with a reason.")
    add("=" * 100)
    add()
    add("1. INPUTS")
    add("---------")
    add(f"signals file       : {result.signals_path.resolve()}")
    add(f"signals sha256     : {result.signals_meta.get('sha256', '')}")
    add(f"symbol-spec file   : {result.specs_path.resolve()}")
    add(f"symbol-spec sha256 : {result.spec_meta.sha256}")
    add(f"M1 data directory  : {result.data_dir.resolve()}")
    add(f"horizon            : {result.horizon_label}")
    add(f"approved signals   : {result.approved_count}")
    add(f"valid references   : {result.valid_count}")
    add(f"invalid references : {result.approved_count - result.valid_count}")
    if result.signals_meta.get("header"):
        header = list(result.signals_meta["header"])
        add(f"signals header     : {len(header)} columns; required columns present")
        add(f"  first/last       : {header[0]} / {header[-1]}")
    add()
    add("2. SYMBOL SPECS ACTUALLY USED (OBSERVED, from preflight.json)")
    add("-------------------------------------------------------------")
    for label in sorted(result.specs):
        spec = result.specs[label]
        add(f"research label {label} -> resolved broker symbol {spec.resolved}")
        add(f"  digits={spec.digits} point={fmt_price(spec.point)} "
            f"trade_tick_size={fmt_price(spec.tick_size)} "
            f"trade_tick_value={fmt_price(spec.tick_value)} "
            f"contract_size={fmt_price(spec.contract_size)}")
        add(f"  trade_stops_level={fmt_price(spec.stops_level)} "
            f"trade_freeze_level={fmt_price(spec.freeze_level)} "
            f"volume_min={fmt_price(spec.volume_min)} "
            f"volume_step={fmt_price(spec.volume_step)} "
            f"volume_max={fmt_price(spec.volume_max)}")
        add(f"  currency_profit={spec.currency_profit or '?'} "
            f"currency_margin={spec.currency_margin or '?'} "
            f"swap_long={fmt_price(spec.swap_long)} swap_short={fmt_price(spec.swap_short)} "
            f"swap_mode={spec.swap_mode if spec.swap_mode is not None else '?'}")
    add()
    add("3. CHECKS AND FAILURE COUNTS")
    add("----------------------------")
    add("Checks run in the listed order and stop at the first failure, so each invalid")
    add("reference is counted exactly once under its primary reason.")
    add()
    failures: Dict[str, List[GrossRow]] = {}
    for row in result.gross_rows:
        if not row.integrity_ok:
            failures.setdefault(row.integrity_reason or "UNSPECIFIED", []).append(row)
    header = f"{'check':<28}{'evaluated':>11}{'failed':>9}  description"
    add(header)
    add("-" * len(header))
    for code, description in INTEGRITY_CHECKS:
        add(f"{code:<28}{result.approved_count:>11}{len(failures.get(code, [])):>9}  {description}")
    for extra in sorted(set(failures) - set(INTEGRITY_REASONS)):
        add(f"{extra:<28}{result.approved_count:>11}{len(failures[extra]):>9}  "
            "(reason reported by the Phase 2F layer)")
    add()
    add(f"passed all checks: {result.valid_count} / {result.approved_count}")
    if result.missing_symbols:
        add("symbols skipped because M1 data was not supplied (--skip-missing-data): "
            + ", ".join(result.missing_symbols))
    add()
    add("4. INVALID REFERENCES - EVERY FAILING SIGNAL, WITH ITS REASON")
    add("------------------------------------------------------------")
    invalid = [row for row in result.gross_rows if not row.integrity_ok]
    if not invalid:
        add("None. Every APPROVED row passed every check.")
    else:
        add(f"{len(invalid)} APPROVED row(s) failed validation. Their emitted values are")
        add("quoted exactly; this layer never repairs or re-derives a reference.")
        add()
        for row in invalid:
            signal = row.signal
            add(f"  signalId={signal.signal_id or '<empty>'}  symbol={signal.symbol}  "
                f"strategy={signal.strategy}  side={signal.side}  session={signal.session}")
            add(f"    entryBarTime={fmt_time(signal.entry_bar_time)}  "
                f"entryPrice={fmt_price(signal.entry_price)}  "
                f"stopPrice={fmt_price(signal.stop_price)}  "
                f"targetPrice={fmt_price(signal.target_price)}")
            add(f"    reason={row.integrity_reason}")
            add(f"    detail={_sanitize_note(row.integrity_detail)}")
            add("    excluded from every R aggregate (gross and net).")
            add()
    add("5. NON-FATAL DATA-QUALITY NOTES")
    add("-------------------------------")
    noted = [row for row in result.gross_rows if row.integrity_ok and row.warnings]
    if not noted:
        add("None.")
    else:
        for row in noted:
            add(f"  signalId={row.signal.signal_id or '<empty>'}  symbol={row.signal.symbol}")
            add(f"    note={_sanitize_note('; '.join(row.warnings))}")
    add()
    add("6. OBSERVED SPREAD ACTUALLY USED (the only observed cost input)")
    add("---------------------------------------------------------------")
    add("spread is in POINTS in the CSV; spreadPrice = spreadPoints * spec.point.")
    add("The entry-bar value drives the entry cost. Whole-series distribution is shown")
    add("for context so a single entry bar can be judged against normal conditions.")
    add()
    for symbol in sorted(result.spread_by_symbol):
        table = result.spread_by_symbol[symbol]
        add(f"{symbol} full series (spread points):")
        add(f"  {_spread_stats(table.values)}")
        entry_values = [
            float(row.spread_points)
            for row in result.gross_rows
            if row.signal.symbol == symbol and row.spread_points is not None
        ]
        add(f"{symbol} entry bars only (spread points):")
        add(f"  {_spread_stats(entry_values)}")
        spec = result.specs.get(symbol)
        if spec is not None and table.values:
            median_points = statistics.median(table.values)
            add(f"{symbol} median spread in price: {fmt_price(median_points * spec.point)} "
                f"(median {fmt_points(median_points)} points * point {fmt_price(spec.point)})")
        add()
    add("7. EXCLUSION STATEMENT")
    add("----------------------")
    add(f"{result.approved_count - result.valid_count} of {result.approved_count} approved")
    add("reference(s) were excluded. No aggregate in summary.txt or in any outcomes_*.tsv")
    add("R statistic includes them; they are listed with a reason above.")
    add()
    add("END OF INTEGRITY REPORT")
    add("=" * 100)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


# ---------------------------------------------------------------------------
# Output: summary.txt
# ---------------------------------------------------------------------------
def _cost_decomposition_line(result: ModelResult, scenario: Scenario) -> str:
    rows = [
        row for row in _net_rows_for(result, scenario)
        if row.gross.integrity_ok and row.entry_cost_price is not None and row.risk_price
    ]
    entry_r = [row.entry_cost_price / row.risk_price for row in rows]
    exit_r = [
        (row.exit_slippage_price or 0.0) / row.risk_price
        for row in rows
        if row.exit_slippage_price is not None and row.risk_price
    ]
    return (
        f"entryCostR {_dist(entry_r)} | exitSlipR {_dist(exit_r)}"
    )


def _clustering_summary(result: ModelResult) -> str:
    """Describe how correlated the approved rows are (same-price-path clustering)."""
    per_day: Dict[Tuple[str, Any], int] = {}
    for row in result.gross_rows:
        key = (row.signal.symbol, row.signal.entry_bar_time.date())
        per_day[key] = per_day.get(key, 0) + 1
    if not per_day:
        return "no approved signals"
    counts = sorted(per_day.values())
    days = len({day for _symbol, day in per_day})
    return (
        f"{result.approved_count} signals across {days} distinct calendar day(s) and "
        f"{len(per_day)} symbol-day cell(s); signals per symbol-day: "
        f"mean={statistics.fmean(counts):.2f} median={_trim_decimal(statistics.median(counts), 2)} "
        f"max={counts[-1]}. Signals in one cell are not independent observations."
    )


def _net_aggregate_line(label: str, values: Sequence[float]) -> str:
    if not values:
        return f"  {label:<28}n=0"
    return (
        f"  {label:<28}n={len(values):<4} "
        f"mean={_stat_signed(statistics.fmean(values)):<9} "
        f"median={_stat_signed(statistics.median(values)):<9} "
        f"min={_stat_signed(min(values)):<9} max={_stat_signed(max(values))}"
    )


def write_summary(result: ModelResult, path: Path) -> None:
    lines: List[str] = []

    def add(text: str = "") -> None:
        lines.append(text)

    add("=" * 100)
    add("PHASE 4C - COST-AWARE POST-SIGNAL OUTCOME MODEL")
    add("DESCRIPTIVE ONLY - NOT a profitability backtest, NOT an execution model.")
    add("The approved signals are clustered campaigns on the same two price paths, so")
    add("the effective sample is far smaller than the row count. No inference, no")
    add("expectancy and no profitability claim is made here.")
    add("=" * 100)
    add()
    add("0. HEADLINE")
    add("------------")
    add(f"  approved signals        : {result.approved_count}")
    add(f"  valid references        : {result.valid_count}")
    add(f"  invalid references      : {result.approved_count - result.valid_count} "
        "(listed with a reason in integrity_report.txt)")
    counts = _counts_by_exit_type(result.gross_rows)
    add("  outcome classification  : " + "  ".join(
        f"{name}={counts[name]}" for name in OUTCOME_ORDER
    ))
    add(f"  horizon                 : {result.horizon_label}")
    add(f"  scenarios emitted       : {', '.join(s.name for s in result.scenarios)}")
    add(f"  sample structure        : {_clustering_summary(result)}")
    add("  costs in headline netR  : observed half-spread at entry + entry slippage +")
    add("                            adverse stop/mark exit slippage (scenario ticks)")
    add("  commission (headline)   : "
        f"{fmt_price(result.commission_assumed_usd_per_lot_side)} USD/lot/side "
        "(UNKNOWN in the data; default 0 is explicit)")
    add("  swap / financing        : NOT MODELLED (no historical swap data)")
    add("  money P&L               : NOT COMPUTED anywhere (R multiples only)")
    add()
    add("1. INPUTS AND PROVENANCE")
    add("------------------------")
    add(f"  signals file      : {result.signals_path.resolve()}")
    add(f"  signals sha256    : {result.signals_meta.get('sha256', '')}")
    add(f"  data directory    : {result.data_dir.resolve()}")
    add(f"  symbol-spec file  : {result.specs_path.resolve()}")
    add(f"  symbol-spec sha256: {result.spec_meta.sha256}")
    add(f"  Phase 2F tool sha : {phase2_sha256()}")
    add(f"  Phase 4C tool     : {Path(__file__).resolve()}")
    add()
    add("2. SCENARIO PARAMETERS (ASSUMPTIONS, see scenario_assumptions.txt)")
    add("------------------------------------------------------------------")
    for scenario in result.scenarios:
        add(f"  {scenario.name:<9} slippage = {scenario.slip_ticks} tick(s) per side")
    add("  entry spread cost = 0.5 * observed entry-bar spread * point (ASSUMPTION)")
    add()
    add("3. INTEGRITY SUMMARY")
    add("--------------------")
    invalid = [row for row in result.gross_rows if not row.integrity_ok]
    reasons: Dict[str, int] = {}
    for row in invalid:
        reasons[row.integrity_reason or "UNSPECIFIED"] = (
            reasons.get(row.integrity_reason or "UNSPECIFIED", 0) + 1
        )
    add(f"  approved={result.approved_count} valid={result.valid_count} invalid={len(invalid)}")
    for reason in sorted(reasons):
        add(f"    {reason:<28}{reasons[reason]:>6}")
    if not reasons:
        add("    (no check failed)")
    add()
    add("4. OUTCOME COUNTS AND NET R BY SCENARIO (R multiples)")
    add("---------------------------------------------------")
    add("TARGET = target touched first, STOP = stop touched first (gap handled at the")
    add("bar open, worse than the stop), AMBIGUOUS = same-bar both-side touch and is")
    add("excluded from every R aggregate, EXPIRED = censored at the horizon close,")
    add("INVALID = unusable references and excluded from every R aggregate.")
    add()
    for scenario in result.scenarios:
        rows = _net_rows_for(result, scenario)
        counts = {name: 0 for name in OUTCOME_ORDER}
        for row in rows:
            if row.gross.integrity_ok:
                counts[row.gross.exit_type] = counts.get(row.gross.exit_type, 0) + 1
        add(f"[{scenario.name}]  approved={len(rows)}  "
            + "  ".join(f"{name}={counts[name]}" for name in OUTCOME_ORDER))
        add(f"  resolved (TARGET+STOP) netR : {_dist(_scored(rows, include_censored=False))}")
        add(f"  all scored incl EXPIRED    : {_dist(_scored(rows, include_censored=True))}")
        gross_values = [
            row.gross.gross_r for row in rows
            if row.gross.integrity_ok and row.gross.gross_r is not None
            and row.gross.exit_type in ("TARGET", "STOP")
        ]
        add(f"  gross R (same rows)        : {_dist(gross_values)}")
        add(f"  entry cost in R            : {_dist([row.entry_cost_price / row.risk_price for row in rows if row.entry_cost_price is not None and row.risk_price])}")
        add(f"  total cost in R            : {_dist([row.cost_r for row in rows if row.cost_r is not None])}")
        add()
    add("4b. NET R BY SYMBOL AND BY EXIT TYPE (resolved TARGET+STOP only, descriptive)")
    add("-----------------------------------------------------------------------------")
    add("Each cell shows n, mean and median net R. Sample sizes are printed because a")
    add("mean over a handful of extreme target hits says almost nothing.")
    add()
    add(f"  {'scenario':<10}{'group':<28}n     mean      median    min       max")
    add("  " + "-" * 82)
    symbols_present = _order_names(
        (row.signal.symbol for row in result.gross_rows), SYMBOL_ORDER
    )
    for scenario in result.scenarios:
        resolved = [
            row for row in _net_rows_for(result, scenario)
            if row.gross.integrity_ok
            and row.gross.exit_type in ("TARGET", "STOP")
            and row.net_r is not None
        ]
        groups: List[Tuple[str, List[float]]] = []
        for symbol in symbols_present:
            groups.append(
                (f"symbol:{symbol}", [row.net_r for row in resolved if row.gross.signal.symbol == symbol])
            )
        for exit_type in ("TARGET", "STOP"):
            groups.append(
                (f"exit:{exit_type}", [row.net_r for row in resolved if row.gross.exit_type == exit_type])
            )
        for label, values in groups:
            if not values:
                add(f"  {scenario.name:<10}{label:<28}n=0")
                continue
            add(
                f"  {scenario.name:<10}{label:<28}{len(values):<6}"
                f"{_stat_signed(statistics.fmean(values)):<10}"
                f"{_stat_signed(statistics.median(values)):<10}"
                f"{_stat_signed(min(values)):<10}"
                f"{_stat_signed(max(values))}"
            )
    add()
    add("5. PER-SIGNAL NET R (descriptive; blank = unresolved/ambiguous/invalid)")
    add("---------------------------------------------------------------------")
    add("  netR is the headline cost model: half entry spread + scenario slippage.")
    add("  Probe columns (commission / swap assumptions) are in the net TSVs.")
    add()
    detail_header = (
        f"{'signalId':<9}{'symbol':<8}{'side':<5}{'exitType':<10}"
        f"{'grossR':>10}"
        + "".join(f"{'netR_' + s.name:>15}" for s in result.scenarios)
        + f"{'costR_' + result.scenarios[0].name:>18}{'censored':>10}"
    )
    add(detail_header)
    add("-" * len(detail_header))
    for row in result.gross_rows:
        signal = row.signal
        values = [fmt_r(row.gross_r)]
        for scenario in result.scenarios:
            match = None
            for candidate in _net_rows_for(result, scenario):
                if candidate.gross is row:
                    match = candidate
                    break
            values.append(fmt_r(match.net_r) if match is not None else "")
        first = None
        for candidate in _net_rows_for(result, result.scenarios[0]):
            if candidate.gross is row:
                first = candidate
                break
        add(
            f"{signal.signal_id or '<empty>':<9}{signal.symbol:<8}{signal.side:<5}"
            f"{row.exit_type:<10}{values[0]:>10}"
            + "".join(f"{value:>15}" for value in values[1:])
            + f"{(fmt_r(first.cost_r) if first is not None else ''):>18}"
            + f"{fmt_bool(bool(row.outcome is not None and first is not None and first.censored)):>10}"
        )
    add()
    add("6. COST DECOMPOSITION (ASSUMPTIONS, in R)")
    add("-----------------------------------------")
    for scenario in result.scenarios:
        add(f"[{scenario.name}]")
        add(f"  {_cost_decomposition_line(result, scenario)}")
    add()
    add("7. TOP LIMITATIONS")
    add("------------------")
    add("L1. Entries/exits are modelled prices, not fills; no execution log exists.")
    add("L2. Commission is UNKNOWN: 0 in the headline; the 3.50 USD probe is a sensitivity.")
    add("L3. Swap is NOT MODELLED; the swap column is a current-snapshot sensitivity.")
    add("L4. Exit spread is NOT modelled (STOP losses are mildly understated).")
    add("L5. Slippage is a constant tick assumption, not a measurement.")
    add("L6. AMBIGUOUS and INVALID rows are excluded from every R aggregate.")
    add("L7. n is small and highly correlated (clustered campaigns on the same paths);")
    add("    the AMBIGUOUS count also measures the M1 granularity limit directly.")
    add("L8. No profitability, expectancy or money P&L claim of any kind.")
    add()
    add("8. ARTEFACTS")
    add("------------")
    for name in (
        "outcomes_gross.tsv",
        *[f"outcomes_net_{scenario.name}.tsv" for scenario in result.scenarios],
        "scenario_assumptions.txt",
        "integrity_report.txt",
        "summary.txt",
    ):
        add(f"  {result.out_dir.resolve() / name}")
    add()
    add("END OF SUMMARY")
    add("=" * 100)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


# ---------------------------------------------------------------------------
# Self-tests
# ---------------------------------------------------------------------------
def run_self_tests() -> int:
    test_path = Path(__file__).resolve().with_name("test_outcome_costs.py")
    if not test_path.is_file():
        print(f"ERROR: self-test module not found: {test_path}", file=sys.stderr)
        return EXIT_INTERNAL
    sys.path.insert(0, str(test_path.parent))
    spec = importlib.util.spec_from_file_location("phase4_test_outcome_costs", test_path)
    if spec is None or spec.loader is None:
        print(f"ERROR: cannot load self-test module: {test_path}", file=sys.stderr)
        return EXIT_INTERNAL
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)  # type: ignore[union-attr]

    import unittest  # local import keeps the CLI import surface small

    suite = unittest.TestLoader().loadTestsFromModule(module)
    runner = unittest.TextTestRunner(verbosity=2, stream=sys.stdout)
    result = runner.run(suite)
    total = result.testsRun
    failures = len(result.failures) + len(result.errors)
    passed = total - failures
    print()
    print(f"SELF-TESTS: {passed}/{total} passed, {failures} failed "
          f"(synthetic fixtures only, created in temporary directories)")
    if result.skipped:
        print(f"SELF-TESTS: {len(result.skipped)} skipped")
    return EXIT_OK if result.wasSuccessful() else EXIT_SELFTEST_FAILED


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------
def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="outcome_costs.py",
        description=(
            "Phase 4C cost-aware post-signal outcome model: reproduce the Phase 2F "
            "gross outcome classification and overlay an explicit spread + slippage "
            "cost model. Descriptive R multiples only - not a profitability backtest."
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "Exit codes:\n"
            "  0 success (outputs written; a valid run may contain zero signals)\n"
            "  1 self-tests failed\n"
            "  2 usage error\n"
            "  3 signals file missing/unreadable\n"
            "  4 M1 candle data missing for an approved-signal symbol\n"
            "  5 signals file contract error\n"
            "  6 candle CSV parse/contract error or observed spread unusable\n"
            "  7 internal error\n"
            "  8 symbol-spec (preflight.json) missing or contract error\n"
        ),
    )
    parser.add_argument(
        "--signals",
        default="build/phase3/signals.tsv",
        help="signals TSV with the Phase 2/3/4 header "
             "(default: build/phase3/signals.tsv)",
    )
    parser.add_argument(
        "--data-dir",
        default="SMC/replay",
        help="directory containing <SYMBOL>_M1.csv raw broker candles "
             "(default: SMC/replay)",
    )
    parser.add_argument(
        "--specs",
        default="build/phase5/preflight/preflight.json",
        help="Phase 5A preflight JSON with per-symbol broker specs "
             "(default: build/phase5/preflight/preflight.json)",
    )
    parser.add_argument(
        "--out-dir",
        default="build/phase4/outcomes",
        help="output directory (default: build/phase4/outcomes)",
    )
    parser.add_argument(
        "--horizon-bars",
        default="1440",
        metavar="N|unlimited",
        help="maximum M1 bars tracked after the entry bar; default 1440 (24 h); "
             "'unlimited' tracks to the end of the data",
    )
    parser.add_argument(
        "--scenario",
        default="all",
        metavar="all|normal|elevated|stress",
        help="which net table(s) to emit; 'all' = normal + elevated + stress "
             "(default: all)",
    )
    parser.add_argument(
        "--slip-ticks-normal", type=int, default=DEFAULT_SLIP_TICKS["normal"],
        help="slippage in ticks per side, normal scenario (default: 1)",
    )
    parser.add_argument(
        "--slip-ticks-elevated", type=int, default=DEFAULT_SLIP_TICKS["elevated"],
        help="slippage in ticks per side, elevated scenario (default: 3)",
    )
    parser.add_argument(
        "--slip-ticks-stress", type=int, default=DEFAULT_SLIP_TICKS["stress"],
        help="slippage in ticks per side, stress scenario (default: 6)",
    )
    parser.add_argument(
        "--commission-per-lot-side", type=float, default=DEFAULT_COMMISSION_ASSUMED_USD_PER_LOT_SIDE,
        help="commission assumed in the HEADLINE netR, USD per 1.00 lot per side "
             "(default: 0.0 = UNKNOWN, explicit). Requires a convertible "
             "trade_tick_value.",
    )
    parser.add_argument(
        "--commission-probe-per-lot-side", type=float,
        default=DEFAULT_COMMISSION_PROBE_USD_PER_LOT_SIDE,
        help="commission sensitivity probe, USD per 1.00 lot per side; never enters "
             "the headline netR (default: 3.5)",
    )
    parser.add_argument(
        "--skip-missing-data",
        action="store_true",
        help="mark approved signals whose symbol has no M1 CSV as INVALID and continue",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="run the synthetic-data self-tests and exit",
    )
    return parser


def _parse_horizon(text: str) -> Tuple[Optional[int], str]:
    raw = (text or "").strip().lower()
    if raw in ("unlimited", "none", "inf", "infinite"):
        return None, "unlimited"
    try:
        value = int(raw)
    except ValueError:
        raise CostModelError(
            f"--horizon-bars must be a positive integer or 'unlimited', got {text!r}",
            EXIT_USAGE,
        ) from None
    if value <= 0:
        raise CostModelError(f"--horizon-bars must be positive, got {value}", EXIT_USAGE)
    return value, "bars"


def _parse_scenarios(text: str) -> List[str]:
    raw = (text or "").strip().lower()
    if raw == "all":
        return list(SCENARIO_ORDER)
    names = [part.strip() for part in raw.split(",") if part.strip()]
    unknown = [name for name in names if name not in SCENARIO_ORDER]
    if not names or unknown:
        raise CostModelError(
            f"--scenario must be all or a comma-separated subset of "
            f"{', '.join(SCENARIO_ORDER)}, got {text!r}",
            EXIT_USAGE,
        )
    return [name for name in SCENARIO_ORDER if name in set(names)]


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_tests()

    try:
        horizon_bars, horizon_mode = _parse_horizon(args.horizon_bars)
        scenario_names = _parse_scenarios(args.scenario)
        slip_ticks = {
            "normal": args.slip_ticks_normal,
            "elevated": args.slip_ticks_elevated,
            "stress": args.slip_ticks_stress,
        }
        for name, ticks in slip_ticks.items():
            if ticks < 0:
                raise CostModelError(
                    f"--slip-ticks-{name} must be >= 0, got {ticks}", EXIT_USAGE
                )
        if args.commission_per_lot_side < 0 or args.commission_probe_per_lot_side < 0:
            raise CostModelError("commission values must be >= 0", EXIT_USAGE)
        result = run_model(
            Path(args.signals),
            Path(args.data_dir),
            Path(args.specs),
            Path(args.out_dir),
            horizon_bars=horizon_bars,
            horizon_mode=horizon_mode,
            scenario_names=scenario_names,
            slip_ticks=slip_ticks,
            commission_assumed_usd_per_lot_side=args.commission_per_lot_side,
            commission_probe_usd_per_lot_side=args.commission_probe_per_lot_side,
            skip_missing_data=args.skip_missing_data,
        )
    except CostModelError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return exc.code
    except SystemExit as exc:  # argparse failures
        if isinstance(exc.code, int):
            return EXIT_USAGE
        print(str(exc), file=sys.stderr)
        return EXIT_USAGE
    except Exception as exc:  # noqa: BLE001 - CLI boundary
        print(f"ERROR: unexpected failure: {exc!r}", file=sys.stderr)
        return EXIT_INTERNAL

    counts = _counts_by_exit_type(result.gross_rows)
    print("Phase 4C cost-aware outcome model complete.")
    print(f"  signals file : {result.signals_path}")
    print(f"  approved rows: {result.approved_count} "
          f"(valid={result.valid_count}, invalid={result.approved_count - result.valid_count})")
    print(f"  horizon      : {result.horizon_label}")
    print("  outcomes     : " + " ".join(f"{name}={counts[name]}" for name in OUTCOME_ORDER))
    print(f"  scenarios    : {', '.join(s.name for s in result.scenarios)}")
    for name in ("outcomes_gross.tsv", *[f"outcomes_net_{s.name}.tsv" for s in result.scenarios],
                 "scenario_assumptions.txt", "integrity_report.txt", "summary.txt"):
        print(f"  wrote        : {result.out_dir / name}")
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main())
