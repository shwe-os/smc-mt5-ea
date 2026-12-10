#!/usr/bin/env python3
"""Phase 2F - post-signal outcome study (independent of the signal detector).

WHAT THIS TOOL DOES
-------------------
It reads the APPROVED signals emitted by the Phase 2 replay engine and the raw
M1 broker candles, then answers one question for every signal:

    "what happened to price AFTER the assumed entry reference, under
     deliberately conservative assumptions?"

It is an OUTCOME STUDY. It is NOT a profitability backtest:

  * no fills, no spread, no slippage, no commission, no swap,
    no position sizing, no partials, no break-even, no trailing stop;
  * no currency P&L is computed anywhere;
  * only theoretical, gross R multiples are written as plain numbers.

DESIGN RULES (see also Documentation/PHASE2_OUTCOME_ANALYSIS.md)
---------------------------------------------------------------
1. Independence: this module never imports, calls or re-implements the signal
   detector. The only inputs are the emitted signal table and raw M1 candles.
2. No look-ahead: the entry reference is the CLOSE of the `entryBarTime` M1 bar.
   Tracking starts at the NEXT M1 bar. The entry bar's own high/low are never
   used for MFE/MAE or for stop/target touches (those prices printed before the
   assumed entry).
3. Conservatism: a bar that touches both the stop and the target is classified
   AMBIGUOUS (intra-bar ordering is unknowable) and is never counted as a win.
   A gap through the stop exits at the bar OPEN (worse than the stop). A gap
   through the target exits at the target price (never at the better open).
4. Same clock: signal timestamps and M1 CSV timestamps are both broker-server
   time, so no timezone conversion is performed (asserted in the report).
5. Determinism: the same inputs always produce byte-identical outputs; no wall
   clock, random state or dict ordering leaks into the results.

USAGE
-----
    python tools/phase2/outcome_study.py \
        --signals build/phase2/signals.tsv \
        --data-dir SMC/replay \
        --out-dir build/phase2 \
        --horizon-bars 1440

    python tools/phase2/outcome_study.py --self-test

EXIT CODES
----------
    0  success (outputs written; may be a valid run with zero approved signals)
    2  command-line usage error
    3  signals file missing or unreadable
    4  M1 candle data missing for a symbol that has approved signals
    5  signals file contract error (header/field/time/value)
    6  M1 candle CSV parse/contract error
    7  unexpected internal error
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import math
import os
import statistics
import sys
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Tuple

# ---------------------------------------------------------------------------
# Exit codes and shared constants
# ---------------------------------------------------------------------------
EXIT_OK = 0
EXIT_USAGE = 2
EXIT_MISSING_SIGNALS = 3
EXIT_MISSING_DATA = 4
EXIT_BAD_SIGNALS = 5
EXIT_BAD_DATA = 6
EXIT_INTERNAL = 7

APPROVED = "APPROVED"
ONE_MINUTE = timedelta(minutes=1)

STRATEGY_ORDER = ["TYPE_1_CONSERVATIVE", "TYPE_2_SCALING", "TYPE_3_LIQUIDITY_HUNT"]
SYMBOL_ORDER = ["XAUUSD", "EURUSD"]
SESSION_ORDER = ["LONDON", "NEWYORK", "OFF"]
OUTCOME_ORDER = ["TARGET", "STOP", "AMBIGUOUS", "EXPIRED", "INVALID_REFERENCES"]

#: Full Phase 2 signal header, in the exact order written by the replay engine.
PHASE2_SIGNAL_HEADER = [
    "signalId", "symbol", "timeframe", "time", "strategy", "side", "htfBias",
    "structureId", "poiId", "liquidityId", "obId", "sweep", "bos", "choch",
    "fvg", "obFresh", "state", "decision", "reason", "note", "session",
    "entryPrice", "stopPrice", "targetPrice", "entryBarTime", "entryBarClose",
    "poiUpper", "poiLower", "poiTime", "obTime", "obHigh", "obLow", "obState",
    "obTouchCount", "obMitigatedTime", "sweepTime", "sweepLevel", "sweepKind",
    "bosLevel", "bosTime", "chochTime", "htfBiasTime",
]

#: Columns this tool cannot work without.
REQUIRED_SIGNAL_COLUMNS = [
    "signalId", "symbol", "strategy", "side", "session", "time",
    "entryBarTime", "entryPrice", "stopPrice", "targetPrice",
]

TIME_FORMATS = (
    "%Y.%m.%d %H:%M:%S",
    "%Y.%m.%d %H:%M",
    "%Y-%m-%d %H:%M:%S",
    "%Y-%m-%d %H:%M",
    "%Y.%m.%d",
    "%Y-%m-%d",
)

CANDLE_REQUIRED_COLUMNS = ["time", "open", "high", "low", "close"]

#: Tolerance used for OHLC sanity checks and for "verbose enough" comparisons.
_REL_EPS = 1e-9


class StudyError(Exception):
    """Fatal, user-facing input problem carrying a process exit code."""

    def __init__(self, message: str, code: int) -> None:
        super().__init__(message)
        self.code = code


# ---------------------------------------------------------------------------
# Small formatting helpers (deterministic, locale independent)
# ---------------------------------------------------------------------------
def fmt_time(t: Optional[datetime]) -> str:
    if t is None:
        return ""
    return t.strftime("%Y.%m.%d %H:%M")


def _trim_decimal(value: float, places: int) -> str:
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


def fmt_bool(value: bool) -> str:
    return "true" if value else "false"


def sha256_of_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def parse_time(text: str, context: str) -> datetime:
    raw = (text or "").strip()
    if not raw:
        raise StudyError(f"{context}: empty timestamp", EXIT_BAD_SIGNALS)
    for fmt in TIME_FORMATS:
        try:
            return datetime.strptime(raw, fmt)
        except ValueError:
            continue
    raise StudyError(
        f"{context}: unrecognised timestamp {raw!r} "
        f"(expected one of {', '.join(TIME_FORMATS)})",
        EXIT_BAD_SIGNALS,
    )


def parse_float(text: str, context: str, *, empty_as_zero: bool = False) -> float:
    raw = (text or "").strip()
    if raw == "":
        if empty_as_zero:
            return 0.0
        raise StudyError(f"{context}: empty numeric field", EXIT_BAD_SIGNALS)
    try:
        value = float(raw)
    except ValueError as exc:
        raise StudyError(f"{context}: not a number: {raw!r}", EXIT_BAD_SIGNALS) from exc
    if not math.isfinite(value):
        raise StudyError(f"{context}: non-finite number: {raw!r}", EXIT_BAD_SIGNALS)
    return value


# ---------------------------------------------------------------------------
# Data model
# ---------------------------------------------------------------------------
@dataclass(frozen=True)
class Candle:
    time: datetime
    open: float
    high: float
    low: float
    close: float


@dataclass
class CandleSeries:
    """One M1 CSV plus provenance and data-quality counters."""

    symbol: str
    path: Path
    candles: Tuple[Candle, ...]
    index: Dict[datetime, int]
    sha256: str
    rows_read: int
    duplicate_timestamps: int
    ohlc_anomalies: int

    @property
    def bar_count(self) -> int:
        return len(self.candles)

    @property
    def first_time(self) -> Optional[datetime]:
        return self.candles[0].time if self.candles else None

    @property
    def last_time(self) -> Optional[datetime]:
        return self.candles[-1].time if self.candles else None


@dataclass(frozen=True)
class Signal:
    signal_id: str
    symbol: str
    strategy: str
    side: str
    session: str
    entry_bar_time: datetime
    entry_price: float
    stop_price: float
    target_price: float
    line_no: int
    entry_bar_close: Optional[float] = None


@dataclass
class Outcome:
    signal: Signal
    exit_type: str
    risk_r: Optional[float] = None
    target_r: Optional[float] = None
    entry_time: Optional[datetime] = None
    exit_time: Optional[datetime] = None
    exit_price: Optional[float] = None
    bars_to_exit: Optional[int] = None
    minutes_to_exit: Optional[int] = None
    mfe_price: Optional[float] = None
    mae_price: Optional[float] = None
    mfe_r: Optional[float] = None
    mae_r: Optional[float] = None
    gap_stop: bool = False
    gap_target: bool = False
    bars_tracked: int = 0
    notes: List[str] = field(default_factory=list)
    reason_code: str = ""

    @property
    def is_valid(self) -> bool:
        return self.exit_type != "INVALID_REFERENCES"

    @property
    def r_at_exit(self) -> Optional[float]:
        """Theoretical gross R multiple at exit. No costs, not a P&L claim."""
        if not self.is_valid or self.exit_price is None:
            return None
        risk = self.risk_r
        if risk is None or risk <= 0:
            return None
        move = self.exit_price - self.signal.entry_price
        if self.signal.side == "SELL":
            move = -move
        return move / risk


# ---------------------------------------------------------------------------
# Signal table loading
# ---------------------------------------------------------------------------
def load_signals(path: Path) -> Tuple[List[Signal], Dict[str, object]]:
    """Read the Phase 2 signals TSV and return APPROVED rows plus metadata."""
    if not path.is_file():
        raise StudyError(f"signals file not found: {path}", EXIT_MISSING_SIGNALS)
    try:
        text = path.read_text(encoding="utf-8-sig")
    except OSError as exc:
        raise StudyError(f"cannot read signals file {path}: {exc}", EXIT_MISSING_SIGNALS) from exc

    lines = text.splitlines()
    header: Optional[List[str]] = None
    header_line_no = 0
    data_rows: List[Tuple[int, List[str]]] = []
    for offset, line in enumerate(lines, start=1):
        if line == "":
            continue
        fields = line.split("\t")
        if header is None:
            header = [f.strip() for f in fields]
            header_line_no = offset
            continue
        data_rows.append((offset, fields))

    if header is None:
        raise StudyError(f"signals file is empty: {path}", EXIT_BAD_SIGNALS)

    missing = [c for c in REQUIRED_SIGNAL_COLUMNS if c not in header]
    if missing:
        raise StudyError(
            "signals file does not match the Phase 2 signal header contract; "
            f"missing required column(s): {', '.join(missing)}. "
            "Refusing to analyse a different signal format.",
            EXIT_BAD_SIGNALS,
        )

    col = {name: idx for idx, name in enumerate(header)}
    signals: List[Signal] = []
    ragged_rows = 0
    decided_rows = 0
    approved_rows = 0
    skipped_other_decision = 0
    duplicate_signal_ids = 0
    seen_signal_ids: set[str] = set()

    for line_no, fields in data_rows:
        if len(fields) < len(header):
            padded = fields + [""] * (len(header) - len(fields))
            missing_tail = [header[i] for i in range(len(fields), len(header))]
            if any(name in REQUIRED_SIGNAL_COLUMNS for name in missing_tail):
                raise StudyError(
                    f"signals line {line_no}: row has {len(fields)} fields but the "
                    f"header has {len(header)}; required column(s) missing",
                    EXIT_BAD_SIGNALS,
                )
            ragged_rows += 1
            fields = padded
        elif len(fields) > len(header):
            raise StudyError(
                f"signals line {line_no}: row has {len(fields)} fields but the "
                f"header has {len(header)}",
                EXIT_BAD_SIGNALS,
            )

        decision = (fields[col["decision"]] or "").strip().upper() if "decision" in col else ""
        if decision == APPROVED:
            approved_rows += 1
        else:
            skipped_other_decision += 1
            continue
        decided_rows += 1

        raw_id = (fields[col["signalId"]] or "").strip()
        context = f"signals line {line_no} (signalId={raw_id or '<empty>'})"
        symbol = (fields[col["symbol"]] or "").strip()
        if not symbol:
            raise StudyError(f"{context}: empty symbol", EXIT_BAD_SIGNALS)
        strategy = (fields[col["strategy"]] or "").strip().upper()
        if not strategy:
            raise StudyError(f"{context}: empty strategy", EXIT_BAD_SIGNALS)
        side = (fields[col["side"]] or "").strip().upper()
        if side not in ("BUY", "SELL"):
            raise StudyError(f"{context}: side must be BUY or SELL, got {side!r}", EXIT_BAD_SIGNALS)
        session = (fields[col["session"]] or "").strip().upper()
        if not session:
            session = "OFF"
        # `time` is the decision (M15 bar close) timestamp; validated for the
        # contract but not used for tracking (entryBarTime drives everything).
        parse_time(fields[col["time"]], f"{context}: time")
        entry_bar_time = parse_time(fields[col["entryBarTime"]], f"{context}: entryBarTime")
        entry_price = parse_float(fields[col["entryPrice"]], f"{context}: entryPrice")
        stop_price = parse_float(fields[col["stopPrice"]], f"{context}: stopPrice")
        target_price = parse_float(
            fields[col["targetPrice"]], f"{context}: targetPrice", empty_as_zero=True
        )
        entry_bar_close: Optional[float] = None
        if "entryBarClose" in col:
            raw_close = (fields[col["entryBarClose"]] or "").strip()
            if raw_close != "":
                entry_bar_close = parse_float(
                    raw_close, f"{context}: entryBarClose"
                )
        signal_id_key = raw_id if raw_id else f"<line {line_no}>"
        if signal_id_key in seen_signal_ids:
            duplicate_signal_ids += 1
        seen_signal_ids.add(signal_id_key)
        signals.append(
            Signal(
                signal_id=raw_id,
                symbol=symbol,
                strategy=strategy,
                side=side,
                session=session,
                entry_bar_time=entry_bar_time,
                entry_price=entry_price,
                stop_price=stop_price,
                target_price=target_price,
                line_no=line_no,
                entry_bar_close=entry_bar_close,
            )
        )

    meta: Dict[str, object] = {
        "path": path,
        "sha256": sha256_of_file(path),
        "header": header,
        "header_line_no": header_line_no,
        "data_rows": len(data_rows),
        "approved_rows": approved_rows,
        "decided_rows": decided_rows,
        "skipped_other_decision": skipped_other_decision,
        "ragged_rows": ragged_rows,
        "duplicate_signal_ids": duplicate_signal_ids,
    }
    return signals, meta


# ---------------------------------------------------------------------------
# M1 candle loading
# ---------------------------------------------------------------------------
def load_candles(path: Path, symbol: str) -> CandleSeries:
    """Read one `<SYMBOL>_M1.csv` broker series and index it by bar open time."""
    if not path.is_file():
        raise StudyError(f"M1 candle file not found: {path}", EXIT_MISSING_DATA)
    try:
        text = path.read_text(encoding="utf-8-sig")
    except OSError as exc:
        raise StudyError(f"cannot read candle file {path}: {exc}", EXIT_BAD_DATA) from exc

    lines = text.splitlines()
    header: Optional[List[str]] = None
    rows: List[Tuple[int, List[str]]] = []
    for offset, line in enumerate(lines, start=1):
        if line == "" or line.startswith("#"):
            continue
        fields = [f.strip() for f in line.split(",")]
        if header is None:
            header = fields
            continue
        rows.append((offset, fields))

    if header is None:
        raise StudyError(f"candle file is empty: {path}", EXIT_BAD_DATA)
    missing = [c for c in CANDLE_REQUIRED_COLUMNS if c not in header]
    if missing:
        raise StudyError(
            f"candle file {path} is missing required column(s): {', '.join(missing)}",
            EXIT_BAD_DATA,
        )
    col = {name: idx for idx, name in enumerate(header)}

    candles: List[Candle] = []
    duplicate_timestamps = 0
    ohlc_anomalies = 0
    last_time: Optional[datetime] = None
    for line_no, fields in rows:
        if len(fields) < len(header):
            raise StudyError(
                f"{path} line {line_no}: expected {len(header)} fields, got {len(fields)}",
                EXIT_BAD_DATA,
            )
        try:
            bar_time = parse_time(fields[col["time"]], f"{path} line {line_no}")
            # Candle files are broker data; a bad row is a hard contract error.
            open_px = parse_float(fields[col["open"]], f"{path} line {line_no}: open")
            high_px = parse_float(fields[col["high"]], f"{path} line {line_no}: high")
            low_px = parse_float(fields[col["low"]], f"{path} line {line_no}: low")
            close_px = parse_float(fields[col["close"]], f"{path} line {line_no}: close")
        except StudyError as exc:
            raise StudyError(str(exc), EXIT_BAD_DATA) from exc

        if last_time is not None and bar_time == last_time:
            duplicate_timestamps += 1
            continue
        if last_time is not None and bar_time < last_time:
            raise StudyError(
                f"{path} line {line_no}: timestamps are not in ascending order "
                f"({fmt_time(bar_time)} follows {fmt_time(last_time)})",
                EXIT_BAD_DATA,
            )
        last_time = bar_time

        tol = _REL_EPS * max(1.0, abs(high_px), abs(low_px), abs(open_px), abs(close_px))
        if (
            high_px + tol < max(open_px, close_px, low_px)
            or low_px - tol > min(open_px, close_px, high_px)
        ):
            ohlc_anomalies += 1

        candles.append(
            Candle(time=bar_time, open=open_px, high=high_px, low=low_px, close=close_px)
        )

    if not candles:
        raise StudyError(f"candle file contains no usable bars: {path}", EXIT_BAD_DATA)

    index = {candle.time: pos for pos, candle in enumerate(candles)}
    return CandleSeries(
        symbol=symbol,
        path=path,
        candles=tuple(candles),
        index=index,
        sha256=sha256_of_file(path),
        rows_read=len(rows),
        duplicate_timestamps=duplicate_timestamps,
        ohlc_anomalies=ohlc_anomalies,
    )


# ---------------------------------------------------------------------------
# The outcome analysis (the only place where prices are interpreted)
# ---------------------------------------------------------------------------
def _invalid_outcome(
    signal: Signal,
    reason_code: str,
    notes: List[str],
    *,
    risk_r: Optional[float] = None,
    target_r: Optional[float] = None,
) -> Outcome:
    """An unusable reference row: listed, but excluded from R statistics."""
    return Outcome(
        signal=signal,
        exit_type="INVALID_REFERENCES",
        risk_r=risk_r,
        target_r=target_r,
        entry_time=signal.entry_bar_time + ONE_MINUTE,
        reason_code=reason_code,
        notes=notes,
    )


def analyze_signal(
    signal: Signal,
    series: CandleSeries,
    horizon_bars: Optional[int],
    *,
    horizon_label: str = "",
) -> Outcome:
    """Walk M1 bars after the entry bar and classify the outcome.

    `horizon_bars` is the maximum number of M1 bars tracked after the entry bar;
    ``None`` means unlimited (track to the end of the available data).
    """
    entry_index = series.index.get(signal.entry_bar_time)
    if entry_index is None:
        return _invalid_outcome(
            signal,
            "ENTRY_BAR_MISSING",
            [
                f"entry bar {fmt_time(signal.entry_bar_time)} is absent from "
                f"{series.path.name}; outcome not computable"
            ],
        )

    entry_time = signal.entry_bar_time + ONE_MINUTE
    risk_r: Optional[float] = None
    target_r: Optional[float] = None

    # --- risk unit and geometric consistency -----------------------------
    if not math.isfinite(signal.entry_price):
        return _invalid_outcome(
            signal, "ENTRY_PRICE_INVALID", ["entryPrice is not a finite number"]
        )
    if not math.isfinite(signal.stop_price) or signal.stop_price <= 0:
        return _invalid_outcome(
            signal,
            "STOP_INVALID",
            [f"stopPrice={fmt_price(signal.stop_price)} is <= 0; R undefined"],
        )
    risk_r = abs(signal.entry_price - signal.stop_price)
    if risk_r <= 0.0:
        return _invalid_outcome(
            signal,
            "RISK_ZERO",
            ["stopPrice equals entryPrice; R == 0, outcome R multiples undefined"],
            risk_r=0.0,
        )

    target = signal.target_price
    target_defined = target > 0.0
    if not math.isfinite(target):
        return _invalid_outcome(
            signal,
            "TARGET_INVALID",
            ["targetPrice is not a finite number"],
            risk_r=risk_r,
        )
    if target_defined:
        target_r = abs(target - signal.entry_price) / risk_r
        if target == signal.entry_price:
            return _invalid_outcome(
                signal,
                "TARGET_INVALID",
                ["targetPrice equals entryPrice; target distance is zero"],
                risk_r=risk_r,
                target_r=0.0,
            )

    side = signal.side
    if side == "BUY":
        if signal.stop_price >= signal.entry_price:
            return _invalid_outcome(
                signal,
                "GEOMETRY_INCONSISTENT",
                [
                    f"BUY stopPrice {fmt_price(signal.stop_price)} is not below "
                    f"entryPrice {fmt_price(signal.entry_price)}"
                ],
            )
        if target_defined and target <= signal.entry_price:
            return _invalid_outcome(
                signal,
                "GEOMETRY_INCONSISTENT",
                [
                    f"BUY targetPrice {fmt_price(target)} is not above "
                    f"entryPrice {fmt_price(signal.entry_price)}"
                ],
            )
    else:  # SELL
        if signal.stop_price <= signal.entry_price:
            return _invalid_outcome(
                signal,
                "GEOMETRY_INCONSISTENT",
                [
                    f"SELL stopPrice {fmt_price(signal.stop_price)} is not above "
                    f"entryPrice {fmt_price(signal.entry_price)}"
                ],
            )
        if target_defined and target >= signal.entry_price:
            return _invalid_outcome(
                signal,
                "GEOMETRY_INCONSISTENT",
                [
                    f"SELL targetPrice {fmt_price(target)} is not below "
                    f"entryPrice {fmt_price(signal.entry_price)}"
                ],
            )

    notes: List[str] = []

    # --- data-quality cross-checks against the entry bar -------------------
    entry_bar = series.candles[entry_index]
    close_diff = abs(signal.entry_price - entry_bar.close)
    if close_diff > 1e-6 * max(1.0, abs(entry_bar.close)):
        notes.append(
            f"entryPrice {fmt_price(signal.entry_price)} differs from entry-bar close "
            f"{fmt_price(entry_bar.close)} by {fmt_price(close_diff)}"
        )
    if signal.entry_bar_close is not None:
        declared_diff = abs(signal.entry_bar_close - entry_bar.close)
        if declared_diff > 1e-6 * max(1.0, abs(entry_bar.close)):
            notes.append(
                f"signal entryBarClose {fmt_price(signal.entry_bar_close)} differs from "
                f"M1 candle close {fmt_price(entry_bar.close)} by "
                f"{fmt_price(declared_diff)} (clock or export mismatch?)"
            )

    # --- tracking window --------------------------------------------------
    start = entry_index + 1
    if start >= len(series.candles):
        return Outcome(
            signal, "EXPIRED",
            risk_r=risk_r, target_r=target_r,
            entry_time=entry_time,
            exit_time=entry_time,
            exit_price=signal.entry_price,
            bars_to_exit=0, minutes_to_exit=0,
            bars_tracked=0,
            notes=notes + ["no M1 bars exist after the entry bar; nothing to track"],
        )
    if horizon_bars is None:
        stop_index = len(series.candles)
    else:
        stop_index = min(len(series.candles), start + int(horizon_bars))

    tracked = series.candles[start:stop_index]
    if not tracked:
        return Outcome(
            signal, "EXPIRED",
            risk_r=risk_r, target_r=target_r,
            entry_time=entry_time, exit_time=entry_time,
            exit_price=signal.entry_price,
            bars_to_exit=0, minutes_to_exit=0,
            bars_tracked=0,
            notes=notes + ["horizon is zero bars; nothing to track"],
        )

    if tracked[0].time > entry_time:
        gap_minutes = int((tracked[0].time - entry_time).total_seconds() // 60)
        notes.append(
            f"first bar after entry starts {gap_minutes} min late (M1 data gap); "
            "tracking begins there"
        )

    stop_level = signal.stop_price
    target_level = target if target_defined else None
    entry = signal.entry_price
    mfe = 0.0
    mae = 0.0
    exit_type: Optional[str] = None
    exit_bar: Optional[Candle] = None
    exit_price: Optional[float] = None
    gap_stop = False
    gap_target = False
    bars_to_exit: Optional[int] = None
    bars_tracked = 0

    for offset, bar in enumerate(tracked):
        # Excursions are clipped at the protective levels: after a stop-out the
        # position is closed, so a further adverse wick cannot increase MAE;
        # after a target fill the position is closed, so a further favourable
        # wick cannot increase MFE. This keeps every excursion attainable.
        if side == "BUY":
            eff_high = min(bar.high, target_level) if target_level is not None else bar.high
            eff_low = max(bar.low, stop_level)
            fav = max(0.0, eff_high - entry)
            adv = max(0.0, entry - eff_low)
            stop_hit = bar.low <= stop_level
            target_hit = target_level is not None and bar.high >= target_level
            open_beyond_stop = bar.open < stop_level
            open_beyond_target = (
                target_level is not None and bar.open > target_level
            )
        else:  # SELL
            eff_low = max(bar.low, target_level) if target_level is not None else bar.low
            eff_high = min(bar.high, stop_level)
            fav = max(0.0, entry - eff_low)
            adv = max(0.0, eff_high - entry)
            stop_hit = bar.high >= stop_level
            target_hit = target_level is not None and bar.low <= target_level
            open_beyond_stop = bar.open > stop_level
            open_beyond_target = (
                target_level is not None and bar.open < target_level
            )

        # A gap through the stop filled worse than the stop price: the true
        # adverse excursion on that bar is measured from the OPEN, not from the
        # stop level.
        if stop_hit and open_beyond_stop:
            adv = max(adv, abs(bar.open - entry))
        mfe = max(mfe, fav)
        mae = max(mae, adv)
        bars_tracked = offset + 1

        if stop_hit and open_beyond_stop:
            # Opened beyond the stop: the stop is necessarily the first print.
            exit_type = "STOP"
            exit_price = bar.open
            gap_stop = True
            notes.append(
                f"gap through stop: bar opened at {fmt_price(bar.open)} beyond stop "
                f"{fmt_price(stop_level)}; exit at bar open (worse than the stop)"
            )
        elif target_hit and open_beyond_target:
            # Opened beyond the target favourably: exit at the target price only.
            exit_type = "TARGET"
            exit_price = target_level
            gap_target = True
            notes.append(
                f"gap through target: bar opened at {fmt_price(bar.open)} beyond target "
                f"{fmt_price(target_level)}; exit at target price (better price not claimed)"
            )
        elif stop_hit and target_hit:
            exit_type = "AMBIGUOUS"
            exit_price = None
            notes.append(
                "same-bar both-side touch: stop and target both inside this bar's "
                "range; intra-bar ordering unknowable, so neither TARGET nor STOP is claimed"
            )
        elif target_hit:
            exit_type = "TARGET"
            exit_price = target_level
        elif stop_hit:
            exit_type = "STOP"
            exit_price = stop_level

        if exit_type is not None:
            exit_bar = bar
            bars_to_exit = offset + 1
            break

    if exit_type is None:
        # Horizon / data exhaustion: mark at the close of the last tracked bar.
        last = tracked[-1]
        exit_type = "EXPIRED"
        exit_price = last.close
        exit_bar = last
        bars_to_exit = bars_tracked
        if horizon_bars is None:
            notes.append(
                f"tracked to the end of the available M1 data ({bars_tracked} bars, "
                "unlimited horizon); marked at last close (EXPIRED)"
            )
        elif len(tracked) >= horizon_bars:
            notes.append(
                f"neither stop nor target within the {horizon_label or horizon_bars} "
                "horizon; marked at horizon close (EXPIRED)"
            )
        else:
            notes.append(
                f"M1 data ended after {bars_tracked} tracked bar(s), before the "
                f"{horizon_label or horizon_bars} horizon; marked at last close (EXPIRED)"
            )

    assert exit_bar is not None
    exit_time = exit_bar.time + ONE_MINUTE
    minutes_to_exit = int((exit_time - entry_time).total_seconds() // 60)
    if minutes_to_exit < 0:
        minutes_to_exit = 0

    mfe_price = mfe
    mae_price = mae
    mfe_r = mfe_price / risk_r if risk_r > 0 else None
    mae_r = mae_price / risk_r if risk_r > 0 else None

    return Outcome(
        signal=signal,
        exit_type=exit_type,
        risk_r=risk_r,
        target_r=target_r,
        entry_time=entry_time,
        exit_time=exit_time,
        exit_price=exit_price,
        bars_to_exit=bars_to_exit,
        minutes_to_exit=minutes_to_exit,
        mfe_price=mfe_price,
        mae_price=mae_price,
        mfe_r=mfe_r,
        mae_r=mae_r,
        gap_stop=gap_stop,
        gap_target=gap_target,
        bars_tracked=bars_tracked,
        notes=notes,
    )


# ---------------------------------------------------------------------------
# Run orchestration
# ---------------------------------------------------------------------------
@dataclass
class StudyResult:
    outcomes: List[Outcome]
    signals_meta: Dict[str, object]
    series_by_symbol: Dict[str, CandleSeries]
    horizon_bars: Optional[int]
    horizon_label: str
    missing_symbols: List[str]
    signals_path: Path
    data_dir: Path
    out_dir: Path
    tool_path: Path
    tool_sha256: str
    available_symbols: List[str] = field(default_factory=list)
    #: (filename, absolute path, sha256) for every *_M1.csv present in the data dir.
    m1_fingerprints: List[Tuple[str, str, str]] = field(default_factory=list)

    @property
    def approved_count(self) -> int:
        return len(self.outcomes)


def _resolve_horizon(horizon_bars: Optional[int], horizon_mode: str) -> Tuple[Optional[int], str]:
    if horizon_mode == "unlimited" or horizon_bars is None:
        return None, "unlimited"
    if horizon_bars <= 0:
        raise StudyError("--horizon-bars must be a positive integer or 'unlimited'", EXIT_USAGE)
    label = f"{horizon_bars} M1 bars"
    if horizon_bars == 1440:
        label += " (24 h)"
    elif horizon_bars % 1440 == 0:
        label += f" ({horizon_bars // 1440} x 24 h)"
    return horizon_bars, label


def _resolve_series_path(data_dir: Path, symbol: str) -> Optional[Path]:
    """Locate ``<SYMBOL>_M1.csv``: exact name first, then case-insensitive.

    Broker symbol names vary (``XAUUSD`` vs ``XAUUSDm``). This tool maps the
    signals' ``symbol`` field to a file of the same name, tolerating case
    differences only. It NEVER renames or rewrites a market-data file.
    """
    exact = data_dir / f"{symbol}_M1.csv"
    if exact.is_file():
        return exact
    wanted = exact.name.lower()
    matches = sorted(
        (p for p in data_dir.iterdir() if p.is_file() and p.name.lower() == wanted),
        key=lambda p: p.name,
    )
    return matches[0] if matches else None


def _symbol_hint(symbol: str, available: Sequence[str]) -> str:
    """Explain a likely broker-name mismatch without renaming anything."""
    prefix = symbol.lower()
    candidates = [name for name in available if name.lower().startswith(prefix)]
    if not candidates:
        return ""
    return (
        "Broker naming hint: found "
        + ", ".join(candidates)
        + "; if that is this broker's name for the symbol, the signals' symbol "
        "field must use it exactly (this tool never renames market-data files). "
    )


def run_study(
    signals_path: Path,
    data_dir: Path,
    out_dir: Path,
    *,
    horizon_bars: Optional[int] = 1440,
    horizon_mode: str = "bars",
    skip_missing_data: bool = False,
) -> StudyResult:
    """Full pipeline: load inputs, analyse every APPROVED signal, write outputs."""
    signals, meta = load_signals(signals_path)
    horizon, horizon_label = _resolve_horizon(horizon_bars, horizon_mode)

    symbols_in_signals: List[str] = []
    for signal in signals:
        if signal.symbol not in symbols_in_signals:
            symbols_in_signals.append(signal.symbol)

    # The M1 series is only required when there is something to analyse; a
    # valid signals file with zero APPROVED rows is still a complete run.
    if symbols_in_signals and not data_dir.is_dir():
        raise StudyError(f"M1 data directory not found: {data_dir}", EXIT_MISSING_DATA)

    series_by_symbol: Dict[str, CandleSeries] = {}
    missing_symbols: List[str] = []
    available_csvs = sorted(
        p.name for p in data_dir.glob("*_M1.csv") if p.is_file()
    ) if data_dir.is_dir() else []
    for symbol in symbols_in_signals:
        path = _resolve_series_path(data_dir, symbol)
        if path is None:
            if skip_missing_data:
                missing_symbols.append(symbol)
                continue
            raise StudyError(
                f"M1 candle file missing for symbol {symbol}: expected "
                f"{data_dir / (symbol + '_M1.csv')}. "
                f"Available *_M1.csv files in {data_dir}: "
                f"{', '.join(available_csvs) if available_csvs else '(none)'}. "
                + _symbol_hint(symbol, available_csvs)
                + " Refusing to analyse without the raw data (no synthetic prices are used).",
                EXIT_MISSING_DATA,
            )
        series_by_symbol[symbol] = load_candles(path, symbol)

    outcomes: List[Outcome] = []
    for signal in signals:
        if signal.symbol in missing_symbols:
            outcomes.append(
                _invalid_outcome(
                    signal,
                    "SYMBOL_DATA_MISSING",
                    [f"M1 data for {signal.symbol} was not supplied; skipped"],
                )
            )
            continue
        outcomes.append(
            analyze_signal(
                signal,
                series_by_symbol[signal.symbol],
                horizon,
                horizon_label=horizon_label,
            )
        )

    outcomes.sort(key=_outcome_sort_key)

    # Symbols discovered on disk (used only to show zero-signal rows in the
    # report's per-symbol table; they are never analysed unless a signal needs
    # them). Files are named "<symbol>_M1.csv".
    available_symbols = sorted(
        name[: -len("_M1.csv")]
        for name in available_csvs
        if name.lower().endswith("_m1.csv")
    )
    m1_fingerprints: List[Tuple[str, str, str]] = []
    for name in available_csvs:
        if not name.lower().endswith("_m1.csv"):
            continue
        raw_path = data_dir / name
        m1_fingerprints.append(
            (name, str(raw_path.resolve()), sha256_of_file(raw_path))
        )

    out_dir.mkdir(parents=True, exist_ok=True)
    write_outcomes_tsv(outcomes, out_dir / "outcomes.tsv")
    result = StudyResult(
        outcomes=outcomes,
        signals_meta=meta,
        series_by_symbol=series_by_symbol,
        horizon_bars=horizon,
        horizon_label=horizon_label,
        missing_symbols=missing_symbols,
        signals_path=signals_path,
        data_dir=data_dir,
        out_dir=out_dir,
        tool_path=Path(__file__).resolve(),
        tool_sha256=sha256_of_file(Path(__file__).resolve()),
        available_symbols=available_symbols,
        m1_fingerprints=m1_fingerprints,
    )
    write_report(result, out_dir / "outcome_report.txt")
    return result


def _id_sort_key(signal_id: str):
    raw = (signal_id or "").strip()
    try:
        return (0, int(raw), "")
    except ValueError:
        return (1, 0, raw)


def _outcome_sort_key(outcome: Outcome):
    signal = outcome.signal
    return (
        signal.symbol,
        signal.entry_bar_time,
        _id_sort_key(signal.signal_id),
        signal.line_no,
    )


# ---------------------------------------------------------------------------
# Output: outcomes.tsv
# ---------------------------------------------------------------------------
OUTCOMES_HEADER = [
    "signalId", "symbol", "strategy", "side", "session", "entryTime",
    "entryPrice", "stopPrice", "targetPrice", "riskR", "targetR", "exitType",
    "exitTime", "exitPrice", "barsToExit", "minutesToExit", "mfePrice",
    "maePrice", "mfeR", "maeR", "gapStop", "gapTarget", "barsTracked", "notes",
]


def _sanitize_note(text: str) -> str:
    return " ".join(text.replace("\t", " ").replace("\r", " ").replace("\n", " ").split())


def outcome_row(outcome: Outcome) -> List[str]:
    signal = outcome.signal
    return [
        signal.signal_id,
        signal.symbol,
        signal.strategy,
        signal.side,
        signal.session,
        fmt_time(outcome.entry_time),
        fmt_price(signal.entry_price),
        fmt_price(signal.stop_price),
        fmt_price(signal.target_price),
        fmt_price(outcome.risk_r),
        fmt_r(outcome.target_r),
        outcome.exit_type,
        fmt_time(outcome.exit_time),
        fmt_price(outcome.exit_price),
        str(outcome.bars_to_exit) if outcome.bars_to_exit is not None else "",
        str(outcome.minutes_to_exit) if outcome.minutes_to_exit is not None else "",
        fmt_price(outcome.mfe_price),
        fmt_price(outcome.mae_price),
        fmt_r(outcome.mfe_r),
        fmt_r(outcome.mae_r),
        fmt_bool(outcome.gap_stop),
        fmt_bool(outcome.gap_target),
        str(outcome.bars_tracked),
        _sanitize_note("; ".join(outcome.notes)),
    ]


def write_outcomes_tsv(outcomes: Sequence[Outcome], path: Path) -> None:
    lines = ["\t".join(OUTCOMES_HEADER)]
    for outcome in outcomes:
        lines.append("\t".join(outcome_row(outcome)))
    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


# ---------------------------------------------------------------------------
# Output: outcome_report.txt
# ---------------------------------------------------------------------------
def _order_names(present: Iterable[str], preferred: Sequence[str]) -> List[str]:
    found = set(present)
    ordered = [name for name in preferred if name in found]
    ordered += sorted(found - set(ordered))
    return ordered


def _group(outcomes: Sequence[Outcome], attribute: str) -> Dict[str, List[Outcome]]:
    grouped: Dict[str, List[Outcome]] = {}
    for outcome in outcomes:
        key = getattr(outcome.signal, attribute)
        grouped.setdefault(key, []).append(outcome)
    return grouped


def _scope_groups(
    outcomes: Sequence[Outcome],
    attribute: str,
    universe: Sequence[str],
) -> List[Tuple[str, List[Outcome]]]:
    """Group by attribute, keeping the full research universe with zero rows."""
    grouped = _group(outcomes, attribute)
    names: List[str] = []
    for name in universe:
        if name not in names:
            names.append(name)
    for name in sorted(grouped):
        if name not in names:
            names.append(name)
    return [(name, grouped.get(name, [])) for name in names]


def _counts(outcomes: Sequence[Outcome]) -> Dict[str, int]:
    counts = {name: 0 for name in OUTCOME_ORDER}
    for outcome in outcomes:
        counts[outcome.exit_type] = counts.get(outcome.exit_type, 0) + 1
    return counts


def _stat(value: float) -> str:
    """Fixed 3-decimal display with a normalised zero (no '-0.000')."""
    if abs(value) < 5e-4:
        value = 0.0
    return f"{value:.3f}"


def _dist(values: Sequence[float]) -> str:
    if not values:
        return "n=0"
    mean = statistics.fmean(values)
    median = statistics.median(values)
    return (
        f"n={len(values):<5} mean={_stat(mean):<10} median={_stat(median):<10} "
        f"min={_stat(min(values)):<10} max={_stat(max(values)):<10}"
    )


def _counts_table(
    title: str,
    groups: Sequence[Tuple[str, Sequence[Outcome]]],
    *,
    scope_width: int = 36,
) -> List[str]:
    rows: List[str] = []
    rows.append(title)
    rows.append("-" * len(title))
    header = (
        f"{'scope':<{scope_width}}{'approved':>9}{'TARGET':>8}{'STOP':>7}{'AMBIG':>7}"
        f"{'EXPIRED':>9}{'INVALID':>9}{'gapStop':>9}{'gapTarget':>10}"
    )
    rows.append(header)
    rows.append("-" * len(header))
    for name, outcomes in groups:
        counts = _counts(outcomes)
        gap_stop = sum(1 for o in outcomes if o.gap_stop)
        gap_target = sum(1 for o in outcomes if o.gap_target)
        rows.append(
            f"{name:<{scope_width}}{len(outcomes):>9}{counts['TARGET']:>8}"
            f"{counts['STOP']:>7}{counts['AMBIGUOUS']:>7}{counts['EXPIRED']:>9}"
            f"{counts['INVALID_REFERENCES']:>9}{gap_stop:>9}{gap_target:>10}"
        )
    rows.append("")
    return rows


def _scopes(result: StudyResult) -> List[Tuple[str, List[Outcome]]]:
    outcomes = result.outcomes
    scopes: List[Tuple[str, List[Outcome]]] = [("ALL", list(outcomes))]
    strategies = _order_names(
        (o.signal.strategy for o in outcomes), STRATEGY_ORDER
    )
    for name in strategies:
        scopes.append((f"strategy:{name}", _group(outcomes, "strategy")[name]))
    symbols = _order_names((o.signal.symbol for o in outcomes), SYMBOL_ORDER)
    for name in symbols:
        scopes.append((f"symbol:{name}", _group(outcomes, "symbol")[name]))
    sessions = _order_names((o.signal.session for o in outcomes), SESSION_ORDER)
    for name in sessions:
        scopes.append((f"session:{name}", _group(outcomes, "session")[name]))
    return scopes


def write_report(result: StudyResult, path: Path) -> None:
    outcomes = result.outcomes
    meta = result.signals_meta
    lines: List[str] = []

    def add(text: str = "") -> None:
        lines.append(text)

    add("=" * 100)
    add("PHASE 2F - POST-SIGNAL OUTCOME STUDY")
    add("Theoretical, gross, conservative outcome references - NOT a profitability backtest.")
    add("=" * 100)
    add()
    add("WHAT THIS FILE IS")
    add("-----------------")
    add("Every row of this study starts from a signal that the Phase 2 replay engine")
    add("APPROVED. It then replays raw M1 broker candles FORWARD from the assumed")
    add("entry reference and records the first structural event that occurred:")
    add("stop, target, an unresolvable same-bar ambiguity, or the end of the horizon.")
    add("MFE/MAE are recorded as theoretical excursions in price and in R.")
    add()
    add("WHAT THIS FILE IS NOT")
    add("---------------------")
    add("This is not a P&L, not a backtest and not evidence that the strategy is")
    add("profitable. No fills, spread, slippage, commission, swap, position sizing,")
    add("partial exits, break-even moves or trailing stops are modelled. No currency")
    add("amount is computed anywhere. R multiples below are theoretical and gross.")
    add("Signal counts are NOT profitability claims.")
    add()
    add("1. INPUTS AND REPRODUCIBILITY")
    add("-----------------------------")
    add(f"signals file      : {result.signals_path.resolve()}")
    add(f"signals sha256    : {meta['sha256']}")
    add(f"M1 data directory : {result.data_dir.resolve()}")
    add(f"analysis tool     : {result.tool_path}")
    add(f"tool sha256       : {result.tool_sha256}")
    add(f"horizon           : {result.horizon_label}")
    add(f"entry reference   : CLOSE of the entryBarTime M1 bar; tracking starts")
    add(f"                    at the NEXT M1 bar (entryBarTime + 60 s)")
    add(f"clock assumption  : signal timestamps and M1 CSV timestamps are both")
    add(f"                    broker-server time; no timezone conversion is applied")
    add()
    add("M1 candle series actually used:")
    if result.series_by_symbol:
        for symbol in sorted(result.series_by_symbol):
            series = result.series_by_symbol[symbol]
            add(f"  {symbol:<10} bars={series.bar_count:<7} "
                f"first={fmt_time(series.first_time)} last={fmt_time(series.last_time)}")
            add(f"  {'':<10} file={series.path.resolve()}")
            add(f"  {'':<10} sha256={series.sha256}")
            add(f"  {'':<10} rows_read={series.rows_read} "
                f"duplicate_timestamps_dropped={series.duplicate_timestamps} "
                f"ohlc_anomalies={series.ohlc_anomalies}")
    else:
        add("  (none - no candle series could be used)")
    used_paths = {
        str(series.path.resolve()).lower() for series in result.series_by_symbol.values()
    }
    unused_m1 = [
        fingerprint for fingerprint in result.m1_fingerprints
        if fingerprint[1].lower() not in used_paths
    ]
    if unused_m1:
        add()
        add("Other M1 series present in the data directory (NOT loaded: no APPROVED")
        add("signal referenced that symbol in this run; the raw file is still")
        add("fingerprinted so the run's inputs are fully identified):")
        for name, file_path, sha in unused_m1:
            add(f"  {name}")
            add(f"    file={file_path}")
            add(f"    sha256={sha}")
    if result.missing_symbols:
        add()
        add("Symbols skipped because their M1 data was not supplied "
            "(--skip-missing-data):")
        for symbol in result.missing_symbols:
            add(f"  {symbol}")
    add()
    add("Signal table structure:")
    add(f"  header line           : {meta['header_line_no']}")
    add(f"  data rows             : {meta['data_rows']}")
    add(f"  decision=APPROVED rows: {meta['approved_rows']} (analysed)")
    add(f"  other decisions       : {meta['skipped_other_decision']} (ignored)")
    add(f"  ragged rows tolerated : {meta['ragged_rows']}")
    add(f"  duplicate signalIds   : {meta['duplicate_signal_ids']}")
    add()
    add("Reproduce with:")
    add("  python tools/phase2/outcome_study.py \\")
    add(f"      --signals {result.signals_path.as_posix()} \\")
    add(f"      --data-dir {result.data_dir.as_posix()} \\")
    add(f"      --out-dir {result.out_dir.as_posix()} \\")
    add(f"      --horizon-bars {result.horizon_bars if result.horizon_bars is not None else 'unlimited'}")
    add()

    # --- signal counts ----------------------------------------------------
    add("2. SIGNAL COUNTS (decision=APPROVED only)")
    add("------------------------------------------")
    add(f"approved signals analysed: {len(outcomes)}")
    if outcomes:
        by_strategy = _group(outcomes, "strategy")
        by_symbol = _group(outcomes, "symbol")
        by_session = _group(outcomes, "session")
        by_side = _group(outcomes, "side")
        add()
        add("by strategy:")
        for name in _order_names(by_strategy, STRATEGY_ORDER):
            add(f"  {name:<24}{len(by_strategy[name]):>7}")
        add("by symbol:")
        for name in _order_names(by_symbol, SYMBOL_ORDER):
            add(f"  {name:<24}{len(by_symbol[name]):>7}")
        add("by session:")
        for name in _order_names(by_session, SESSION_ORDER):
            add(f"  {name:<24}{len(by_session[name]):>7}")
        add("by side:")
        for name in _order_names(by_side, ("BUY", "SELL")):
            add(f"  {name:<24}{len(by_side[name]):>7}")
    else:
        add()
        add("No APPROVED signals are present in the supplied signals.tsv.")
        add("There is nothing to analyse, so no outcome statistics follow.")
    add()

    # --- outcome counts ---------------------------------------------------
    add("3. OUTCOME COUNTS")
    add("-----------------")
    add("TARGET   : target price touched first (taken at targetPrice, never better)")
    add("STOP     : stop price touched first (at stopPrice, or at the bar OPEN on a gap)")
    add("AMBIG    : stop and target both inside the same M1 bar; ordering unknowable")
    add("EXPIRED  : neither stop nor target inside the horizon; marked at horizon close")
    add("INVALID  : entry references unusable; listed but excluded from R statistics")
    add()
    scopes = _scopes(result)
    lines.extend(_counts_table("Overall outcome counts", [("ALL", outcomes)]))
    invalid_outcomes = [o for o in outcomes if o.exit_type == "INVALID_REFERENCES"]
    if invalid_outcomes:
        reasons: Dict[str, int] = {}
        for outcome in invalid_outcomes:
            reasons[outcome.reason_code or "UNSPECIFIED"] = (
                reasons.get(outcome.reason_code or "UNSPECIFIED", 0) + 1
            )
        add("INVALID_REFERENCES breakdown (excluded from every R statistic):")
        for reason in sorted(reasons):
            add(f"  {reason:<28}{reasons[reason]:>6}")
        add()
    symbol_universe = list(SYMBOL_ORDER) + [
        name for name in sorted(result.available_symbols) if name not in SYMBOL_ORDER
    ]
    strategy_groups = _scope_groups(outcomes, "strategy", STRATEGY_ORDER)
    symbol_groups = _scope_groups(outcomes, "symbol", symbol_universe)
    session_groups = _scope_groups(outcomes, "session", SESSION_ORDER)
    lines.extend(_counts_table("Outcome counts by strategy", strategy_groups))
    lines.extend(_counts_table("Outcome counts by symbol", symbol_groups))
    lines.extend(_counts_table("Outcome counts by session", session_groups))
    add("Rows with approved=0 are part of the research universe but supplied no")
    add("signals; they carry no observations and must not be read as results.")
    add()

    # --- why some rows carry no R statistics ------------------------------
    if invalid_outcomes:
        add("WHY THIS SIGNAL HAS NO R STATISTICS")
        add("-----------------------------------")
        verb = "is" if len(invalid_outcomes) == 1 else "are"
        add(f"{len(invalid_outcomes)} of {len(outcomes)} APPROVED row(s) {verb} "
            "INVALID_REFERENCES. No R multiple, no MFE/MAE in R and no barsToExit is")
        add("published for them, and they are excluded from every R aggregate. Each")
        add("row is quoted exactly as the engine emitted it; this layer never")
        add("reinterprets, re-derives or repairs the detector's references.")
        add()
        for outcome in invalid_outcomes[:20]:
            signal = outcome.signal
            add(f"  signalId={signal.signal_id or '<empty>'}  symbol={signal.symbol}  "
                f"strategy={signal.strategy}  side={signal.side}  "
                f"session={signal.session}")
            add(f"    entryTime={fmt_time(outcome.entry_time)}  "
                f"entryPrice={fmt_price(signal.entry_price)}  "
                f"stopPrice={fmt_price(signal.stop_price)}  "
                f"targetPrice={fmt_price(signal.target_price)}")
            add(f"    reason={outcome.reason_code}")
            add(f"    note={_sanitize_note('; '.join(outcome.notes))}")
            add()
        if len(invalid_outcomes) > 20:
            add(f"  ... and {len(invalid_outcomes) - 20} more INVALID_REFERENCES rows; "
                "see outcomes.tsv.")
            add()

    # --- distributions ----------------------------------------------------
    add("4. DISTRIBUTION STATISTICS (theoretical, gross, no costs)")
    add("---------------------------------------------------------")
    add("MFE/MAE are measured from bar highs/lows AFTER the entry bar, clipped at")
    add("the protective levels (a closed position is no longer exposed): MFE cannot")
    add("exceed the target distance and MAE cannot exceed the stop distance, except")
    add("on a gap through the stop where the true worse fill is recorded.")
    add("barsToExit covers resolved exits only (TARGET/STOP/AMBIGUOUS); EXPIRED is")
    add("censored at the horizon and is therefore reported separately as barsTracked.")
    add("Sample size (n) is printed for every statistic.")
    valid_count = sum(1 for o in outcomes if o.is_valid)
    resolved_count = sum(
        1 for o in outcomes if o.exit_type in ("TARGET", "STOP", "AMBIGUOUS")
    )
    add(f"Sample sizes in this run: approved={len(outcomes)}, "
        f"valid={valid_count}, resolved={resolved_count}.")
    if valid_count < 30:
        add("A sample of this size cannot support statistical inference of any kind.")
        add("Every number below is descriptive of the listed rows only; no conclusion")
        add("about the strategy, its edge or its profitability may be drawn from it.")
    add()
    for name, subset in scopes:
        valid = [o for o in subset if o.is_valid]
        resolved = [
            o for o in subset
            if o.exit_type in ("TARGET", "STOP", "AMBIGUOUS")
        ]
        add(f"[{name}]  approved={len(subset)}  valid={len(valid)}  "
            f"resolved={len(resolved)}")
        add(f"  MFE R            : {_dist([o.mfe_r for o in valid if o.mfe_r is not None])}")
        add(f"  MAE R            : {_dist([o.mae_r for o in valid if o.mae_r is not None])}")
        add(f"  barsToExit       : {_dist([float(o.bars_to_exit) for o in resolved if o.bars_to_exit is not None])}")
        add(f"  barsTracked      : {_dist([float(o.bars_tracked) for o in valid])}")
        add(f"  minutesToExit    : {_dist([float(o.minutes_to_exit) for o in resolved if o.minutes_to_exit is not None])}")
        add(f"  targetR (defined): {_dist([o.target_r for o in valid if o.target_r is not None])}")
        add()

    # --- theoretical gross R at exit --------------------------------------
    add("5. THEORETICAL GROSS R AT EXIT (not a P&L; no costs of any kind)")
    add("--------------------------------------------------------------")
    add("TARGET exits score +targetR, STOP exits score -(exit move / R) which is")
    add("-1 for a normal stop and worse on a gap, EXPIRED is marked to market at the")
    add("horizon close (censored, not realised). AMBIGUOUS and INVALID are excluded")
    add("because no defensible exit price exists. These are R multiples only.")
    add()
    for name, subset in scopes:
        scored = [o for o in subset if o.r_at_exit is not None]
        signed = [o.r_at_exit for o in scored]
        add(f"  {name:<34}{_dist(signed)}")
    add()

    # --- assumptions & policy --------------------------------------------
    add("6. ASSUMPTIONS, CONSERVATISM AND POLICY")
    add("---------------------------------------")
    add("A1. Entry assumption. The entry reference is entryPrice, the close of the")
    add("    M1 bar starting at entryBarTime. Entry is assumed exactly at that close")
    add("    with no spread, no slippage and no delay. The entry bar's own high/low")
    add("    are NEVER used for stop/target touches or for MFE/MAE.")
    add("A2. Clock assumption. Signal and candle timestamps are broker-server time.")
    add("    No timezone or DST conversion is applied: the two files are on the same")
    add("    clock by construction.")
    add("A3. Traversal. Candles are walked forward one M1 bar at a time, within the")
    add(f"    configured horizon: {result.horizon_label}. Only data that existed")
    add("    after the entry bar is read; nothing before or inside the entry bar is used.")
    add("A4. Touch definition. A touch is a price equality or penetration using bar")
    add("    high/low (BUY: stop if low <= stopPrice, target if high >= targetPrice;")
    add("    SELL mirrored). Bar granularity means intrabar ordering is unknown.")
    add("A5. Same-bar both-side touch => AMBIGUOUS. It is counted separately, never")
    add("    as a win, never as a loss, and receives no exit price. This is the")
    add("    conservative policy: the favourable side is never assumed first.")
    add("A6. Gap through the stop => exit at the bar OPEN (worse than the stop) and")
    add("    gapStop=true. Gap through the target => exit at targetPrice (the better")
    add("    price is never claimed) and gapTarget=true.")
    add("A7. No structural target (targetPrice == 0, typical for TYPE_2_SCALING):")
    add("    only stop and expiry can terminate tracking; targetR is blank.")
    add("A8. MFE/MAE are clipped at target/stop distance because a closed position is")
    add("    no longer exposed; on a gap stop the true worse fill is recorded.")
    add("A9. Missing or broken data. A signal whose entry bar is absent, whose")
    add("    stopPrice <= 0 or whose R == 0 is INVALID_REFERENCES: it is listed but")
    add("    excluded from every R statistic. Inconsistent stop/target geometry")
    add("    relative to the entry (e.g. a BUY stop above entry) is treated the same")
    add("    way, because the R unit would not describe the risk.")
    add("A10. Data gaps. If M1 bars are missing after the entry bar (weekend/rollover),")
    add("    tracking starts at the first available bar and the gap is noted. Moves")
    add("    inside the gap are not reconstructed and not claimed.")
    add()
    add("What is NOT modelled (by design):")
    add("  - order fills, requotes, rejection, execution latency")
    add("  - spread, slippage, commission, swap, financing")
    add("  - position sizing, equity, margin, account currency, currency P&L")
    add("  - partial exits, break-even, trailing stops, targets-by-ATR, pyramiding")
    add("  - news filters, spread filters, weekend/flat-market rules")
    add("  - detector state changes after the signal (the detector is not re-run)")
    add("  - any re-entry, hedging, netting or portfolio interaction")
    add()
    add("7. SEPARATION FROM THE SIGNAL DETECTOR")
    add("-------------------------------------")
    add("This study never imports or re-implements the detector. Its only inputs are")
    add("the emitted signals.tsv (decision=APPROVED rows) and the raw M1 candles.")
    add("It does not read detector state files, MQL5 sources, or rejection logs, and")
    add("it cannot influence signal generation. The detector decides; this layer only")
    add("observes what price did next.")
    add()
    add("8. LIMITATIONS")
    add("--------------")
    add("L1. Theoretical entries: real fills would differ in price and time.")
    add("L2. No costs anywhere, so gross R multiples overstate any realistic result.")
    add("L3. M1 granularity: intrabar ordering is unknowable, hence AMBIGUOUS. The")
    add("    count of AMBIGUOUS rows is a direct measure of this limitation.")
    add("L4. Horizon choice is arbitrary: 1440 M1 bars (24 h) is the default primary")
    add("    view; a longer horizon can only add information but also adds exposure")
    add("    that the strategy may never have intended to hold.")
    add("L5. Censoring: EXPIRED rows are censored observations, not resolutions.")
    add("L6. Outcomes are conditional on the detector's entry timing; they say nothing")
    add("    about signals the detector never emitted.")
    add("L7. The signal file is taken as-is. If the engine's entryPrice/entryBarTime")
    add("    are wrong, the outcome is wrong; entryPrice-vs-entry-bar-close")
    add("    mismatches are reported as data-quality notes in outcomes.tsv.")
    add()
    add("9. ARTEFACTS")
    add("------------")
    add(f"  outcomes.tsv  : {result.out_dir.resolve() / 'outcomes.tsv'}")
    add(f"  this report   : {path.resolve()}")
    add(f"  generated rows: {len(outcomes)}")
    add()
    add("END OF REPORT")
    add("=" * 100)

    path.write_text("\n".join(lines) + "\n", encoding="utf-8", newline="\n")


# ---------------------------------------------------------------------------
# Self-tests
# ---------------------------------------------------------------------------
def run_self_tests() -> int:
    test_path = Path(__file__).resolve().with_name("test_outcome_study.py")
    if not test_path.is_file():
        print(f"ERROR: self-test module not found: {test_path}", file=sys.stderr)
        return EXIT_INTERNAL
    sys.path.insert(0, str(test_path.parent))
    spec = importlib.util.spec_from_file_location("outcome_study_selftest", test_path)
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
          f"(synthetic data only, created in temporary directories)")
    if result.skipped:
        print(f"SELF-TESTS: {len(result.skipped)} skipped")
    return EXIT_OK if result.wasSuccessful() else 1


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------
def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="outcome_study.py",
        description=(
            "Phase 2F post-signal outcome study: replay raw M1 broker candles "
            "forward from each APPROVED signal's entry reference. Theoretical, "
            "gross, conservative references only - not a profitability backtest."
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "Exit codes:\n"
            "  0 success (outputs written; a valid run may still contain zero signals)\n"
            "  2 usage error\n"
            "  3 signals file missing/unreadable\n"
            "  4 M1 candle data missing for an approved-signal symbol\n"
            "  5 signals file contract error\n"
            "  6 candle CSV parse/contract error\n"
            "  7 internal error\n"
        ),
    )
    parser.add_argument(
        "--signals",
        default="build/phase2/signals.tsv",
        help="signals TSV written by the Phase 2 replay engine "
             "(default: build/phase2/signals.tsv)",
    )
    parser.add_argument(
        "--data-dir",
        default="SMC/replay",
        help="directory containing <SYMBOL>_M1.csv raw broker candles "
             "(default: SMC/replay)",
    )
    parser.add_argument(
        "--out-dir",
        default="build/phase2",
        help="output directory for outcomes.tsv and outcome_report.txt "
             "(default: build/phase2)",
    )
    parser.add_argument(
        "--horizon-bars",
        default="1440",
        metavar="N|unlimited",
        help="maximum M1 bars tracked after the entry bar; default 1440 (24 h); "
             "pass 'unlimited' to track to the end of the data",
    )
    parser.add_argument(
        "--skip-missing-data",
        action="store_true",
        help="if a symbol with approved signals has no M1 CSV, mark those signals "
             "INVALID_REFERENCES and continue instead of failing (default: fail)",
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
    except ValueError as exc:
        raise SystemExit(
            f"ERROR: --horizon-bars must be a positive integer or 'unlimited', got {text!r}"
        ) from exc
    if value <= 0:
        raise SystemExit(
            f"ERROR: --horizon-bars must be positive, got {value}"
        )
    return value, "bars"


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_tests()

    try:
        horizon_bars, horizon_mode = _parse_horizon(args.horizon_bars)
        result = run_study(
            Path(args.signals),
            Path(args.data_dir),
            Path(args.out_dir),
            horizon_bars=horizon_bars,
            horizon_mode=horizon_mode,
            skip_missing_data=args.skip_missing_data,
        )
    except StudyError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return exc.code
    except SystemExit as exc:  # argparse/--horizon-bars style failures
        if isinstance(exc.code, int):
            return EXIT_USAGE if exc.code == 0 else exc.code
        print(str(exc), file=sys.stderr)
        return EXIT_USAGE
    except Exception as exc:  # noqa: BLE001 - CLI boundary
        print(f"ERROR: unexpected failure: {exc!r}", file=sys.stderr)
        return EXIT_INTERNAL

    approved = len(result.outcomes)
    counts = _counts(result.outcomes)
    print("Phase 2F outcome study complete.")
    print(f"  signals file : {result.signals_path}")
    print(f"  approved rows: {approved}")
    print(f"  horizon      : {result.horizon_label}")
    print(
        "  outcomes     : "
        + " ".join(f"{name}={counts[name]}" for name in OUTCOME_ORDER)
    )
    print(f"  wrote        : {result.out_dir / 'outcomes.tsv'}")
    print(f"  wrote        : {result.out_dir / 'outcome_report.txt'}")
    if result.missing_symbols:
        print("  missing data : " + ", ".join(result.missing_symbols))
    return EXIT_OK


if __name__ == "__main__":
    sys.exit(main())
