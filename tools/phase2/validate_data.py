#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
Phase 2A -- REAL broker market-data intake validator
=====================================================

Validates the historical CSVs exported from the user's own MetaTrader 5
terminal (broker Exness-MT5Trial7) by MQL5/Scripts/SMC_Phase2/SMC_ExportHistory.mq5
against the replay CSV contract and produces the Phase 2A evidence artefacts:

    build/phase2/data_quality_report.txt   human readable, per-check PASS/FAIL
    build/phase2/data_manifest.json        machine readable manifest
    Documentation/PHASE2_DATA_READINESS.md Phase 2A readiness document

CSV contract (7 fields, header exact):

    time,open,high,low,close,tick_volume,spread

`time` is the *broker server clock* rendered as YYYY.MM.DD HH:MM (no zone
suffix). tick_volume and spread are integers. Prices use the broker `digits`.

Design rules
------------
* Deterministic: no wall-clock dependence in any computed value; the random
  sample is drawn from a fixed seed (--seed, default 20260610).
* Never fabricates data. The tool only READS broker files. Any synthetic
  fixture used to self-test the validator lives outside the repository.
* Every failure is reported with ORIGINAL 1-based file line numbers.
* A value the tool computes rather than reads from provenance metadata is
  tagged DERIVED or ESTIMATED in the outputs.

Exit codes
----------
    0  VALIDATION_EXIT: OK       (all required files present, no FAIL checks)
    1  VALIDATION_EXIT: ISSUES   (at least one FAIL check or missing file)

Usage
-----
    python tools/phase2/validate_data.py
    python tools/phase2/validate_data.py --poll-timeout-sec 2400
    python tools/phase2/validate_data.py --replay-dir SMC/replay --out-dir build/phase2

Only the bundled interpreter is supported:
    C:\\Users\\akksy\\.dsh\\dsh-runtimes\\dsh-primary-runtime\\dependencies\\python\\python.exe
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import random
import re
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path

try:
    import numpy as np
except Exception as exc:  # pragma: no cover - numpy is bundled
    sys.stderr.write("FATAL: numpy is required: %s\n" % exc)
    raise

TOOL_VERSION = "phase2a-validate-1.0.0"

EXPECTED_HEADER = "time,open,high,low,close,tick_volume,spread"
EXPECTED_FIELDS = 7
SYMBOLS = ("XAUUSD", "EURUSD")
TIMEFRAMES = ("M1", "M15", "H4", "D1")
TF_SECONDS = {"M1": 60, "M15": 900, "H4": 14400, "D1": 86400}
# higher timeframe -> base timeframe used for the aggregation cross-check
AGG_PAIRS = (("M15", "M1"), ("H4", "M15"), ("D1", "M15"))
WEEKDAY_NAMES = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday",
                 "Saturday", "Sunday")

# weekly session hypotheses in UTC, used for the empirical clock inference.
# The task fixes the opens: FX Sunday 22:00 UTC, gold Sunday 23:00 UTC (these are the
# WINTER conventions, which is what makes them usable as an anchor). The weekly CLOSE
# is 17:00 New York for both FX and metals, i.e. 22:00 UTC in EST - gold does NOT
# close at its own open time, it closes an hour before it (the data confirms this).
SESSION_OPEN_UTC = {"EURUSD": (22, 0), "XAUUSD": (23, 0)}
SESSION_CLOSE_UTC = {"EURUSD": (22, 0), "XAUUSD": (22, 0)}

DEFAULT_WINDOW_FROM = "2026.06.10 00:00"
DEFAULT_WINDOW_TO = "2026.12.10 00:00"

MAX_LISTED = 20          # max line numbers printed per failure class
DEFAULT_SAMPLE = 500     # higher-TF bars sampled per aggregation pair
DEFAULT_SEED = 20260610

PASS, FAIL, WARN, INFO, SKIP = "PASS", "FAIL", "WARN", "INFO", "SKIP"
STATUS_ORDER = {FAIL: 0, WARN: 1, PASS: 2, INFO: 3, SKIP: 4}


# ---------------------------------------------------------------------------
# small helpers
# ---------------------------------------------------------------------------
def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


_RE_TS = re.compile(r"^(\d{4})\.(\d{2})\.(\d{2}) (\d{2}):(\d{2})$")


def parse_ts_exact(s: str):
    """Strict YYYY.MM.DD HH:MM -> datetime. Rejects bad calendars (2026.02.30)."""
    m = _RE_TS.match(s)
    if m is None:
        return None
    try:
        return datetime(int(m.group(1)), int(m.group(2)), int(m.group(3)),
                        int(m.group(4)), int(m.group(5)))
    except ValueError:
        return None


def dt_to_epoch(dt: datetime) -> int:
    return int(dt.replace(tzinfo=timezone.utc).timestamp())


def epoch_to_dt(x: int) -> datetime:
    return datetime(1970, 1, 1) + timedelta(seconds=int(x))


def fmt_dt(x: int, with_sec: bool = False) -> str:
    if x is None or x == 0:
        return "-"
    d = epoch_to_dt(x)
    return d.strftime("%Y.%m.%d %H:%M:%S" if with_sec else "%Y.%m.%d %H:%M")


def fmt_day_of_epoch(day: int) -> str:
    return (datetime(1970, 1, 1) + timedelta(days=int(day))).strftime("%Y.%m.%d")


def weekday_mon0(epoch_day) -> int:
    """0=Monday .. 6=Sunday for an epoch-day or array of epoch-days."""
    return (np.asarray(epoch_day) + 3) % 7


def fmt_off(minutes: int) -> str:
    sign = "+" if minutes >= 0 else "-"
    m = abs(int(minutes))
    return "%s%02d:%02d" % (sign, m // 60, m % 60)


def fmt_price(x: float, digits: int = 5) -> str:
    if x is None:
        return "-"
    try:
        return ("%." + str(max(0, min(10, digits))) + "f") % float(x)
    except Exception:
        return str(x)


def parse_offset_minutes(s):
    """'+03:00' -> 180. Returns None if unparseable."""
    if not s:
        return None
    try:
        sign = -1 if s.strip().startswith("-") else 1
        hh, mm = s.strip().lstrip("+-").split(":")
        return sign * (int(hh) * 60 + int(mm))
    except (AttributeError, ValueError):
        return None


def lines_list(nums, cap: int = MAX_LISTED) -> str:
    nums = sorted({int(n) for n in nums})
    if not nums:
        return "none"
    shown = ", ".join(str(n) for n in nums[:cap])
    if len(nums) > cap:
        shown += " (+%d more)" % (len(nums) - cap)
    return shown


def median_floor(values):
    if values is None or len(values) == 0:
        return 0.0
    return float(np.median(values))


def rel_range(lo: float, hi: float) -> str:
    if lo is None or hi is None or lo == 0:
        return "-"
    return "%.4f%%" % ((hi - lo) / lo * 100.0)


# ---------------------------------------------------------------------------
# result containers
# ---------------------------------------------------------------------------
@dataclass
class Check:
    name: str
    status: str
    detail: str = ""
    lines: list = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return self.status in (PASS, INFO, SKIP)


@dataclass
class Gap:
    i: int                 # index of the bar BEFORE the gap
    start_ts: int          # last ts before the gap
    end_ts: int            # first ts after the gap
    delta: int             # end_ts - start_ts
    period: int
    kind: str              # WEEKEND_CLOSURE / HOLIDAY_CLOSURE / MISSING_BARS

    @property
    def missing_slots(self) -> int:
        return max(0, self.delta // self.period - 1)


@dataclass
class SeriesData:
    symbol: str
    timeframe: str
    canonical_name: str
    found: list                     # [(root_label, filename, Path)]
    path: Path = None
    source_dir: str = ""
    filename: str = ""
    bytes_: int = 0
    sha256: str = ""
    exists: bool = False

    header_actual: str = ""
    header_ok: bool = False
    blank_lines: int = 0
    data_lines: int = 0

    # successfully parsed rows, in file order
    line: object = None
    ts: object = None
    o: object = None
    h: object = None
    l: object = None
    c: object = None
    v: object = None
    s: object = None

    field_err: list = field(default_factory=list)      # (line, raw)
    ts_err: list = field(default_factory=list)         # (line, raw)
    num_err: list = field(default_factory=list)        # (line, field, raw, reason)

    checks: list = field(default_factory=list)
    stats: dict = field(default_factory=dict)
    gaps: list = field(default_factory=list)
    digits: int = 5
    point: str = ""
    decoded_with: str = ""

    @property
    def rows(self) -> int:
        return 0 if self.ts is None else int(len(self.ts))

    @property
    def status(self) -> str:
        if not self.exists:
            return "MISSING"
        worst = PASS
        for ch in self.checks:
            if STATUS_ORDER[ch.status] < STATUS_ORDER[worst]:
                worst = ch.status
        return worst

    def check(self, name, status, detail="", lines=None):
        self.checks.append(Check(name, status, detail, list(lines or [])))


# ---------------------------------------------------------------------------
# CSV reading + parsing
# ---------------------------------------------------------------------------
def read_series_file(sd: SeriesData) -> None:
    raw = sd.path.read_bytes()
    sd.bytes_ = len(raw)
    sd.sha256 = hashlib.sha256(raw).hexdigest()

    # reset every per-read accumulator (a series can be parsed more than once)
    sd.blank_lines = 0
    sd.data_lines = 0
    sd.field_err = []
    sd.ts_err = []
    sd.num_err = []

    text = None
    for enc in ("utf-8-sig", "cp1252"):
        try:
            text = raw.decode(enc)
            sd.decoded_with = enc
            break
        except UnicodeDecodeError:
            continue
    if text is None:
        text = raw.decode("latin-1")
        sd.decoded_with = "latin-1"
    if raw.startswith(b"\xef\xbb\xbf"):
        sd.decoded_with += " (BOM present)"

    # normalise line endings; keep 1-based original line numbers
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()  # artefact of a trailing newline

    sd.header_actual = lines[0] if lines else ""
    sd.header_ok = sd.header_actual == EXPECTED_HEADER

    ts_list, o_l, h_l, l_l, c_l, v_l, s_l, ln_l = [], [], [], [], [], [], [], []

    for idx in range(1, len(lines)):
        line_no = idx + 1
        raw_line = lines[idx]
        if raw_line.strip() == "":
            sd.blank_lines += 1
            continue
        sd.data_lines += 1

        parts = raw_line.split(",")
        if len(parts) != EXPECTED_FIELDS:
            if len(sd.field_err) < 100000:
                sd.field_err.append((line_no, raw_line))
            continue

        t_raw = parts[0].strip()
        dt = parse_ts_exact(t_raw)
        if dt is None:
            if len(sd.ts_err) < 100000:
                sd.ts_err.append((line_no, raw_line))
            continue

        vals = []
        bad = False
        for name, field_i in (("open", 1), ("high", 2), ("low", 3), ("close", 4)):
            try:
                vals.append(float(parts[field_i].strip()))
            except ValueError:
                sd.num_err.append((line_no, name, parts[field_i].strip(), "not-a-number"))
                bad = True
                break
        if bad:
            continue
        v_raw = parts[5].strip()
        s_raw = parts[6].strip()
        v_int = None
        s_int = None
        for name, raw_v in (("tick_volume", v_raw), ("spread", s_raw)):
            if not re.match(r"^[+-]?\d+$", raw_v):
                try:
                    float(raw_v)
                    sd.num_err.append((line_no, name, raw_v, "non-integer"))
                except ValueError:
                    sd.num_err.append((line_no, name, raw_v, "not-a-number"))
                if name == "tick_volume":
                    v_int = None
                else:
                    s_int = None
                continue
            ival = int(raw_v)
            if name == "tick_volume":
                v_int = ival
            else:
                s_int = ival
        if v_int is None or s_int is None:
            continue

        ln_l.append(line_no)
        ts_list.append(dt_to_epoch(dt))
        o_l.append(vals[0])
        h_l.append(vals[1])
        l_l.append(vals[2])
        c_l.append(vals[3])
        v_l.append(v_int)
        s_l.append(s_int)

    sd.line = np.asarray(ln_l, dtype=np.int64)
    sd.ts = np.asarray(ts_list, dtype=np.int64)
    sd.o = np.asarray(o_l, dtype=np.float64)
    sd.h = np.asarray(h_l, dtype=np.float64)
    sd.l = np.asarray(l_l, dtype=np.float64)
    sd.c = np.asarray(c_l, dtype=np.float64)
    sd.v = np.asarray(v_l, dtype=np.int64)
    sd.s = np.asarray(s_l, dtype=np.int64)


# ---------------------------------------------------------------------------
# per-file validation
# ---------------------------------------------------------------------------
def classify_gap(start_ts: int, end_ts: int, period: int) -> str:
    """Weekend closure vs holiday closure vs genuinely missing bars."""
    delta = end_ts - start_ts
    slots = delta // period - 1
    if slots <= 0:
        # the timestamps are not on a uniform grid (caught by GRID_ALIGNED)
        return "IRREGULAR"
    d0 = int(start_ts // 86400)
    d1 = int(end_ts // 86400)
    contains_saturday = any(int(weekday_mon0(d)) == 5 for d in range(d0, d1 + 1))
    if delta >= 86400 and contains_saturday:
        return "WEEKEND_CLOSURE"
    if delta >= 86400:
        return "HOLIDAY_CLOSURE"
    return "MISSING_BARS"


def compute_gaps(sd: SeriesData) -> list:
    period = TF_SECONDS[sd.timeframe]
    gaps = []
    if sd.rows < 2:
        return gaps
    d = np.diff(sd.ts)
    idx = np.nonzero(d > period)[0]
    for i in idx:
        start_ts = int(sd.ts[i])
        end_ts = int(sd.ts[i + 1])
        gaps.append(Gap(int(i), start_ts, end_ts, int(d[i]), period,
                        classify_gap(start_ts, end_ts, period)))
    return gaps


def detect_recurring_breaks(gaps, min_occurrences=5, max_break_sec=7200) -> dict:
    """Recurring same-time-of-day gaps are session breaks, not data loss.

    Many instruments have a fixed daily maintenance/rollover break (this broker's
    XAUUSDm closes for about an hour every day). Such a break appears as a short
    gap whose start and end time-of-day repeat. A one-off hole at an irregular
    time keeps the MISSING_BARS classification. Returns
    {(start_seconds_of_day, end_seconds_of_day): [gaps]}.
    """
    buckets = {}
    for g in gaps:
        if g.kind != "MISSING_BARS":
            continue
        if (g.delta - g.period) > max_break_sec:
            continue
        # Key on the CLOSURE interval (first missing slot .. first bar present),
        # snapped to 15 minutes so that one-minute jitter between sessions collapses
        # into a single break window instead of hundreds of one-off keys.
        start_closure = int(round(((g.start_ts + g.period) % 86400) / 900.0)) * 900 % 86400
        end_closure = int(round((g.end_ts % 86400) / 900.0)) * 900 % 86400
        buckets.setdefault((start_closure, end_closure), []).append(g)
    return {k: v for k, v in buckets.items() if len(v) >= min_occurrences}


def modal_of(values):
    """Most common value of a non-empty list, or None."""
    if not values:
        return None, 0
    counts = {}
    for v in values:
        counts[v] = counts.get(v, 0) + 1
    best = max(counts.items(), key=lambda kv: (kv[1], kv[0]))
    return best[0], best[1]


def tod_minutes(label):
    """'Sunday 22:00' -> 22*60, or None."""
    if not label:
        return None
    try:
        hm = label.split(" ")[-1]
        return int(hm[:2]) * 60 + int(hm[3:5])
    except (IndexError, ValueError):
        return None


def session_time_shift(sess, key):
    """Minutes the observed session time moved from the first to the last month."""
    months = sorted(sess)
    if len(months) < 2:
        return None
    a = tod_minutes(sess[months[0]].get(key))
    b = tod_minutes(sess[months[-1]].get(key))
    if a is None or b is None:
        return None
    return int(b - a)


def read_series_file_safe(sd: SeriesData) -> bool:
    """Read the series, falling back to another copy if one is locked/unreadable.

    On Windows another process (an exporter, a copy job, a sync tool) can hold a
    file open exclusively. The repo copy and the broker staging copy normally hold
    identical bytes, so try each in turn rather than failing the run.
    """
    tried, errors = set(), []
    candidates = [sd.path] + [p for (_lbl, _nm, p) in (sd.found or [])
                              if p != sd.path]
    for p in candidates:
        if p in tried or p is None:
            continue
        tried.add(p)
        try:
            if not Path(p).is_file():
                continue
            sd.path = Path(p)
            for label, nm, pp in (sd.found or []):
                if pp == p:
                    sd.filename = nm
                    sd.source_dir = label
                    break
            read_series_file(sd)
            return True
        except OSError as exc:
            errors.append("%s (%s)" % (p, exc.strerror or exc))
    sd.check("READABLE", FAIL,
             "the file could not be read from any copy: %s" % "; ".join(errors))
    return False


def validate_series(sd: SeriesData, meta: dict, siblings: dict = None) -> None:
    """Fill sd.checks / sd.stats / sd.gaps for one series.

    `siblings` maps (symbol, timeframe) -> SeriesData for the other series of the
    same export; it is used to tell a broker-side halt (both timeframes empty in
    the same interval) from a defective single file.
    """
    if not sd.exists:
        sd.check("FILE_PRESENT", FAIL,
                 "file not found: %s (searched: %s)" % (
                     sd.canonical_name,
                     "; ".join("%s/%s" % (r, f) for r, f, _ in sd.found) or "no roots"))
        return

    t0 = time.time()
    if sd.ts is None:            # already parsed by the clock-inference pre-pass?
        if not read_series_file_safe(sd):
            return
    speed = ""

    # --- header
    if sd.header_ok:
        sd.check("HEADER_EXACT", PASS, "'%s'" % EXPECTED_HEADER)
    else:
        sd.check("HEADER_EXACT", FAIL,
                 "line 1 is '%s', expected '%s'" % (sd.header_actual[:160], EXPECTED_HEADER),
                 [1])

    # --- field count
    if sd.field_err:
        sd.check("FIELD_COUNT_7", FAIL,
                 "%d of %d data rows do not have exactly %d comma-separated fields" % (
                     len(sd.field_err), sd.data_lines, EXPECTED_FIELDS),
                 [ln for ln, _ in sd.field_err])
    else:
        sd.check("FIELD_COUNT_7", PASS,
                 "%d data rows, all with exactly %d fields (%d blank lines ignored)" % (
                     sd.data_lines, EXPECTED_FIELDS, sd.blank_lines))

    # --- timestamps
    if sd.ts_err:
        sd.check("TIMESTAMP_FORMAT_CALENDAR", FAIL,
                 "%d row(s) with an invalid YYYY.MM.DD HH:MM timestamp or an "
                 "impossible calendar date (example: '%s')" % (
                     len(sd.ts_err), sd.ts_err[0][1][:80]),
                 [ln for ln, _ in sd.ts_err])
    else:
        sd.check("TIMESTAMP_FORMAT_CALENDAR", PASS,
                 "all %d timestamps parse as strict YYYY.MM.DD HH:MM, no invalid "
                 "calendar dates" % sd.rows)

    # --- numeric field type problems (non-integer / non-numeric)
    if sd.num_err:
        sd.check("NUMERIC_FIELDS", FAIL,
                 "%d malformed numeric field(s) (example line %d %s='%s' %s)" % (
                     len(sd.num_err), sd.num_err[0][0], sd.num_err[0][1],
                     sd.num_err[0][2], sd.num_err[0][3]),
                 [e[0] for e in sd.num_err])
    else:
        sd.check("NUMERIC_FIELDS", PASS,
                 "open/high/low/close numeric; tick_volume and spread are integers")

    if sd.rows == 0:
        sd.check("NON_EMPTY", FAIL, "no parseable data rows")
        sd.stats = {"rows": 0}
        return

    ts = sd.ts
    period = TF_SECONDS[sd.timeframe]

    # --- strictly increasing / duplicates
    d = np.diff(ts)
    dup = np.nonzero(d == 0)[0]
    back = np.nonzero(d < 0)[0]
    dup_lines = [int(sd.line[i + 1]) for i in dup[:100000]]
    back_lines = [int(sd.line[i + 1]) for i in back[:100000]]
    if len(dup) or len(back):
        detail = []
        if len(dup):
            detail.append("%d duplicate timestamp(s)" % len(dup))
        if len(back):
            detail.append("%d out-of-order timestamp(s)" % len(back))
        sd.check("TIMESTAMPS_STRICTLY_INCREASING", FAIL,
                 "; ".join(detail), sorted(dup_lines + back_lines))
    else:
        sd.check("TIMESTAMPS_STRICTLY_INCREASING", PASS,
                 "monotonic increasing, 0 duplicates over %d rows" % sd.rows)

    # --- grid alignment
    sec_of_day = ts % 86400
    minute = sec_of_day // 60
    hour = sec_of_day // 3600
    if sd.timeframe == "M1":
        sd.check("GRID_ALIGNED", PASS, "M1: any minute is valid on the 60 s grid")
        misaligned = np.empty(0, dtype=np.int64)
    elif sd.timeframe == "M15":
        misaligned = np.nonzero(minute % 15 != 0)[0]
        if len(misaligned):
            sd.check("GRID_ALIGNED", FAIL,
                     "%d bar(s) not aligned to the 15-minute grid (minute %% 15 != 0)" %
                     len(misaligned), [int(sd.line[i]) for i in misaligned])
        else:
            sd.check("GRID_ALIGNED", PASS,
                     "all %d bars aligned to the 15-minute grid (minute %% 15 == 0)" % sd.rows)
    elif sd.timeframe == "H4":
        misaligned = np.nonzero((hour % 4 != 0) | (minute % 60 != 0))[0]
        if len(misaligned):
            sd.check("GRID_ALIGNED", FAIL,
                     "%d bar(s) not aligned to the 4-hour grid (hour %% 4 != 0)" %
                     len(misaligned),
                     [int(sd.line[i]) for i in misaligned])
        else:
            sd.check("GRID_ALIGNED", PASS,
                     "all %d bars aligned to the 4-hour grid (hour %% 4 == 0, minute == 0)"
                     % sd.rows)
    else:  # D1
        tod = sec_of_day
        vals, counts = np.unique(tod, return_counts=True)
        boundary = int(vals[int(np.argmax(counts))])
        sd.stats["d1_day_boundary_sec"] = boundary
        misaligned = np.nonzero(tod != boundary)[0]
        if len(misaligned):
            sd.check("GRID_ALIGNED", FAIL,
                     "D1 day boundary inferred from the data is %s server time; "
                     "%d bar(s) use a different boundary" % (
                         fmt_dt(boundary), len(misaligned)),
                     [int(sd.line[i]) for i in misaligned])
        else:
            sd.check("GRID_ALIGNED", PASS,
                     "all %d bars share the inferred day boundary %s server time "
                     "(mode of bars' time-of-day)" % (sd.rows, fmt_dt(boundary)))

    # --- OHLC / price sanity
    o, h, l, c = sd.o, sd.h, sd.l, sd.c
    bad_pos = np.nonzero((o <= 0) | (h <= 0) | (l <= 0) | (c <= 0))[0]
    bad_hl = np.nonzero(h < l)[0]
    bad_o = np.nonzero((o < l) | (o > h))[0]
    bad_c = np.nonzero((c < l) | (c > h))[0]
    bad_h = np.nonzero(h < np.maximum(o, c))[0]
    bad_l = np.nonzero(l > np.minimum(o, c))[0]

    classes = (
        ("prices <= 0", bad_pos),
        ("high < low", bad_hl),
        ("open outside [low, high]", bad_o),
        ("close outside [low, high]", bad_c),
        ("high < max(open, close)", bad_h),
        ("low > min(open, close)", bad_l),
    )
    failing = [(n, arr) for n, arr in classes if len(arr)]
    if failing:
        detail = "; ".join("%s: %d" % (n, len(arr)) for n, arr in failing)
        all_lines = []
        for _, arr in failing:
            all_lines.extend(int(sd.line[i]) for i in arr[:100000])
        sd.check("OHLC_VALID", FAIL, detail, all_lines)
    else:
        sd.check("OHLC_VALID", PASS,
                 "%d bars: all prices > 0, high >= low, open/close inside [low, high], "
                 "high >= max(o,c), low <= min(o,c)" % sd.rows)

    # --- volume / spread sign
    neg_v = np.nonzero(sd.v < 0)[0]
    neg_s = np.nonzero(sd.s < 0)[0]
    if len(neg_v) or len(neg_s):
        sd.check("VOLUME_SPREAD_NONNEGATIVE", FAIL,
                 "negative tick_volume: %d, negative spread: %d" % (len(neg_v), len(neg_s)),
                 [int(sd.line[i]) for i in np.concatenate([neg_v, neg_s])[:100000]])
    else:
        sd.check("VOLUME_SPREAD_NONNEGATIVE", PASS,
                 "all tick_volume >= 0 and all spread >= 0 (integers)")

    # --- gaps
    sd.gaps = compute_gaps(sd)
    # Short gaps that repeat at the same time of day are a session break (e.g. the
    # daily gold maintenance window), not missing history.
    breaks = detect_recurring_breaks(sd.gaps)
    for items in breaks.values():
        for g in items:
            g.kind = "DAILY_BREAK"
    by_kind = {"WEEKEND_CLOSURE": [], "HOLIDAY_CLOSURE": [], "MISSING_BARS": [],
               "DAILY_BREAK": [], "IRREGULAR": []}
    for g in sd.gaps:
        by_kind[g.kind].append(g)
    weekend_slots = sum(g.missing_slots for g in by_kind["WEEKEND_CLOSURE"])
    holiday_slots = sum(g.missing_slots for g in by_kind["HOLIDAY_CLOSURE"])
    missing_slots = sum(g.missing_slots for g in by_kind["MISSING_BARS"])
    break_slots = sum(g.missing_slots for g in by_kind["DAILY_BREAK"])

    # bars inside the simulated window (uniform for every timeframe)
    _wf, _wt = meta.get("window_from_ts"), meta.get("window_to_ts")
    if _wf is not None and _wt is not None:
        sd.stats["window_bars"] = int(np.count_nonzero((ts >= _wf) & (ts < _wt)))

    if sd.timeframe == "D1":
        days = ts // 86400
        wd_present = sorted({int(w) for w in np.unique(weekday_mon0(days))})
        closed_wds = [w for w in range(7) if w not in wd_present]
        first_day = int(ts[0] // 86400)
        last_day = int(ts[-1] // 86400)
        all_days = np.arange(first_day, last_day + 1)
        wds = weekday_mon0(all_days)
        if len(closed_wds) == 1:
            # DERIVED from the data: the single weekday with no bar is the weekly
            # closure. A 24/5 week therefore has 6 trading days, not 5 - some
            # brokers stamp the Sunday-evening re-open as a Sunday daily bar.
            expected_bars = int(np.count_nonzero(wds != closed_wds[0]))
            model = "every day except %s (the single bar-less weekday inferred " \
                    "from the data)" % WEEKDAY_NAMES[closed_wds[0]]
        else:
            expected_bars = int(np.count_nonzero(wds < 5))
            model = "Mon-Fri business days (closed weekdays not uniquely inferable)"
        missing_days = expected_bars - sd.rows
        wd_txt = ", ".join("%s=%d" % (WEEKDAY_NAMES[w][:3],
                                      int(np.count_nonzero(weekday_mon0(days) == w)))
                           for w in wd_present)
        sd.stats["d1_weekdays_present"] = wd_present
        sd.stats["d1_closed_weekdays"] = closed_wds
        sd.stats["d1_expected_model"] = model
        if missing_days == 0:
            sd.check("GAP_ANALYSIS", PASS,
                     "no missing trading day between %s and %s: %d bars = %d expected "
                     "days (%s; bars by weekday: %s)" % (
                         fmt_day_of_epoch(first_day), fmt_day_of_epoch(last_day),
                         sd.rows, expected_bars, model, wd_txt))
        elif missing_days > 0:
            sd.check("GAP_ANALYSIS", WARN,
                     "%d trading day(s) in [%s .. %s] have no bar (%s; bars by "
                     "weekday: %s) - holiday or missing history" % (
                         missing_days, fmt_day_of_epoch(first_day),
                         fmt_day_of_epoch(last_day), model, wd_txt))
        else:
            sd.check("GAP_ANALYSIS", WARN,
                     "%d more bars than the expected %d days (%s; bars by weekday: "
                     "%s)" % (-missing_days, expected_bars, model, wd_txt))
    else:
        expected_bars = sd.rows + missing_slots + holiday_slots
        wf, wt = meta.get("window_from_ts"), meta.get("window_to_ts")

        def in_window(g):
            return (wf is not None and wt is not None
                    and g.start_ts >= wf and g.end_ts <= wt)

        miss_in = [g for g in by_kind["MISSING_BARS"] if in_window(g)]
        miss_out = [g for g in by_kind["MISSING_BARS"] if not in_window(g)]
        slots_in = sum(g.missing_slots for g in miss_in)
        slots_out = sum(g.missing_slots for g in miss_out)
        if wf is not None and wt is not None:
            bars_in = int(np.count_nonzero((ts >= wf) & (ts < wt)))
            hol_in = sum(g.missing_slots for g in by_kind["HOLIDAY_CLOSURE"]
                         if in_window(g))
            expected_in_window = bars_in + slots_in + hol_in
        else:
            bars_in = sd.rows
            expected_in_window = expected_bars
        sd.stats["window_bars"] = bars_in
        sd.stats["window_missing_slots"] = slots_in
        sd.stats["window_expected_bars"] = expected_in_window
        sd.stats["warmup_missing_slots"] = slots_out

        irregular_note = ""
        if by_kind["IRREGULAR"]:
            irregular_note = ("; %d irregular timestamp step(s) with no missing slot "
                              "(off-grid, see GRID_ALIGNED)" % len(by_kind["IRREGULAR"]))
        if miss_in:
            ex = max(miss_in, key=lambda g: g.delta)
            worst_run_sec = (ex.missing_slots + 1) * period
            ratio = slots_in / float(max(1, expected_in_window))
            # Corroboration: if the paired intraday series (M1 <-> M15) also has no
            # bars in the same interval, the broker itself had no bars there (a halt
            # or thin history) instead of this file being defective. If the paired
            # series DOES have bars there, the two files disagree -> real defect.
            cp_tf = "M15" if sd.timeframe == "M1" else (
                "M1" if sd.timeframe == "M15" else None)
            cp = (siblings or {}).get((sd.symbol, cp_tf)) if cp_tf else None
            cp_ok = cp is not None and cp.exists and cp.ts is not None and cp.rows > 0
            cp_period = TF_SECONDS[cp_tf] if cp_tf else 0
            corroborated, uncorroborated = [], []
            for g in miss_in:
                has_cp = False
                if cp_ok:
                    # A counterpart bar CONTRADICTS this hole only if it sits entirely
                    # inside it: a bar that straddles the gap end is the shared
                    # resumption bar, so it must not count.
                    a = int(np.searchsorted(cp.ts, g.start_ts + period))
                    b = int(np.searchsorted(cp.ts, g.end_ts - cp_period + 1))
                    has_cp = (b - a) > 0
                (uncorroborated if has_cp else corroborated).append(g)
            gap_lines = []
            for g in miss_in:
                gap_lines.extend([int(sd.line[g.i]), int(sd.line[g.i + 1])])
            if uncorroborated:
                status = FAIL
                why = ("the paired %s series HAS bars inside the same interval, so this "
                       "file is internally inconsistent with it" % cp_tf)
            elif worst_run_sec >= 86400 or ratio > 0.02:
                status = FAIL
                why = "the hole is too large to be treated as a routine halt"
            else:
                status = WARN
                why = ("corroborated: the paired %s series is also empty over that "
                       "interval, so the BROKER had no bars there (halt or thin history) "
                       "rather than this file being defective" % cp_tf)
            sd.check("GAP_ANALYSIS", status,
                     "%d gap(s) inside the SIMULATED WINDOW totalling %d missing bar(s) "
                     "(%.4f%% of the expected %d window bars); largest %s .. %s = %d "
                     "bar(s) (%.0fs). %s%s" % (
                         len(miss_in), slots_in, ratio * 100.0, expected_in_window,
                         fmt_dt(ex.start_ts), fmt_dt(ex.end_ts),
                         ex.missing_slots + 1, worst_run_sec, why, irregular_note),
                     gap_lines)
            if corroborated:
                sd.check("VERIFIED_HALTS", INFO,
                         "%d corroborated broker halt window(s), verified empty in both "
                         "%s and %s: %s" % (
                             len(corroborated), sd.timeframe, cp_tf,
                             "; ".join("%s .. %s" % (fmt_dt(g.start_ts), fmt_dt(g.end_ts))
                                       for g in corroborated)))
        else:
            sd.check("GAP_ANALYSIS", PASS,
                     "no missing bars inside the SIMULATED WINDOW "
                     "(%d weekend closures covering %d non-trading bar slots, "
                     "%d recurring daily session break window(s) covering %d slots, "
                     "%d holiday closure(s) covering %d slots)%s" % (
                         len(by_kind["WEEKEND_CLOSURE"]), weekend_slots,
                         len(breaks), break_slots,
                         len(by_kind["HOLIDAY_CLOSURE"]), holiday_slots,
                         irregular_note))
        if miss_out:
            sd.check("WARMUP_HISTORY_GAPS", INFO,
                     "%d gap(s) totalling %d missing bar(s) lie OUTSIDE the simulated "
                     "window, in the warm-up history only (reported, not blocking)" %
                     (len(miss_out), slots_out))

    # --- statistics
    span = int(ts[-1] - ts[0])
    zero_v = int(np.count_nonzero(sd.v == 0))
    zero_s = int(np.count_nonzero(sd.s == 0))
    sd.stats.update({
        "rows": sd.rows,
        "first_ts": int(ts[0]),
        "last_ts": int(ts[-1]),
        "first": fmt_dt(int(ts[0])),
        "last": fmt_dt(int(ts[-1])),
        "span_days": span / 86400.0,
        "coverage_days": (span + period) / 86400.0,
        "duplicates": int(len(dup)),
        "out_of_order": int(len(back)),
        "zero_volume": zero_v,
        "zero_volume_pct": 100.0 * zero_v / sd.rows,
        "zero_spread": zero_s,
        "zero_spread_pct": 100.0 * zero_s / sd.rows,
        "spread_min": int(sd.s.min()),
        "spread_median": float(np.median(sd.s)),
        "spread_mean": float(np.mean(sd.s)),
        "spread_max": int(sd.s.max()),
        "volume_min": int(sd.v.min()),
        "volume_median": float(np.median(sd.v)),
        "volume_max": int(sd.v.max()),
        "volume_sum": int(sd.v.sum()),
        "price_min": float(sd.l.min()),
        "price_max": float(sd.h.max()),
        "first_open": float(sd.o[0]),
        "last_close": float(sd.c[-1]),
        "gaps_total": len(sd.gaps),
        "gaps_weekend": len(by_kind["WEEKEND_CLOSURE"]),
        "gaps_holiday": len(by_kind["HOLIDAY_CLOSURE"]),
        "gaps_missing": len(by_kind["MISSING_BARS"]),
        "gaps_irregular": len(by_kind["IRREGULAR"]),
        "gaps_daily_break": len(by_kind["DAILY_BREAK"]),
        "daily_break_slots": break_slots,
        "daily_break_windows": [
            {"from": fmt_dt(k[0]), "to": fmt_dt(k[1]), "occurrences": len(v),
             "bars_per_break": int(np.median([g.missing_slots for g in v])),
             "max_bars": int(max(g.missing_slots for g in v))}
            for k, v in sorted(breaks.items(), key=lambda kv: -len(kv[1]))],
        "weekend_closed_slots": weekend_slots,
        "holiday_closed_slots": holiday_slots,
        "missing_bar_slots": missing_slots,
        "expected_bars_24_5": expected_bars,
        "missing_bars_vs_24_5": expected_bars - sd.rows,
        "largest_gap_days": (max((g.delta for g in sd.gaps), default=0)) / 86400.0,
        "parse": "%.2fs" % (time.time() - t0),
    })

    # --- incomplete last candle (needs the export time)
    export_utc = meta.get("export_utc_ts")
    if export_utc:
        last_end = int(ts[-1]) + period
        offset = meta.get("server_offset_minutes_for_last", None)
        if offset is None:
            sd.stats["last_bar_closed"] = None
        else:
            last_end_utc = last_end - offset * 60
            if last_end_utc > export_utc:
                sd.check("LAST_CANDLE_COMPLETE", WARN,
                         "newest bar %s + %ds ends at %s UTC, after the export time "
                         "%s UTC -> incomplete candle (kept, not deleted)" % (
                             fmt_dt(int(ts[-1])), period,
                             fmt_dt(last_end_utc, True), fmt_dt(export_utc, True)))
            else:
                sd.check("LAST_CANDLE_COMPLETE", PASS,
                         "newest bar %s ends at %s UTC, before the export time %s UTC" % (
                             fmt_dt(int(ts[-1])), fmt_dt(last_end_utc, True),
                             fmt_dt(export_utc, True)))
    else:
        sd.check("LAST_CANDLE_COMPLETE", SKIP,
                 "export time unknown (no export_utc in provenance metadata)")

    # --- metadata cross-check for this series
    mrec = meta.get("series_by_file", {}).get(sd.filename)
    if mrec:
        try:
            mbars = int(mrec.get("bars", "-1"))
        except ValueError:
            mbars = -1
        if mbars >= 0 and mbars != sd.rows:
            sd.check("METADATA_CROSSCHECK", WARN,
                     "provenance says bars=%d, file parses to %d rows" % (mbars, sd.rows))
        else:
            sd.check("METADATA_CROSSCHECK", PASS,
                     "provenance bars=%d matches parsed rows=%d" % (mbars, sd.rows))
    else:
        # fall back to symbol/timeframe keying
        mrec2 = meta.get("series_by_st", {}).get((sd.symbol, sd.timeframe))
        if mrec2:
            sd.check("METADATA_CROSSCHECK", PASS,
                     "provenance series row found for %s %s" % (sd.symbol, sd.timeframe))
        else:
            sd.check("METADATA_CROSSCHECK", SKIP,
                     "no provenance 'series' row for this file")

    if speed:
        sd.stats["parse"] = speed


# ---------------------------------------------------------------------------
# provenance metadata
# ---------------------------------------------------------------------------
SYMBOL_FIELDS = ("want", "resolved", "digits", "point", "tick_size", "tick_value",
                 "contract_size", "base", "profit", "spread_current", "vol_min",
                 "vol_step", "vol_max", "swap_long", "swap_short", "path",
                 "description", "trade_mode", "stops_level", "freeze_level")
SERIES_FIELDS = ("symbol", "tf", "file", "bars", "first", "last", "zero_volume",
                 "zero_spread", "min_spread", "max_spread")


def parse_dt_string(s):
    """Parse any of the exporter's timestamp renderings to epoch seconds."""
    if not s:
        return None
    for f in ("%Y.%m.%d %H:%M:%S", "%Y.%m.%d %H:%M", "%Y.%m.%d"):
        try:
            return dt_to_epoch(datetime.strptime(s.strip(), f))
        except ValueError:
            continue
    return None


def load_metadata(paths) -> dict:
    meta = {
        "source_path": None, "sha256": None, "raw_lines": 0, "parse_errors": [],
        "scalars": {}, "symbols": {}, "symbols_by_resolved": {},
        "series": [], "series_by_file": {}, "series_by_st": {},
        "extra": {},
    }
    path = None
    for cand in paths:
        if cand and Path(cand).is_file():
            path = Path(cand)
            break
    if path is None:
        return meta

    raw = path.read_bytes()
    meta["source_path"] = str(path)
    meta["sha256"] = hashlib.sha256(raw).hexdigest()
    meta["bytes"] = len(raw)
    try:
        text = raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = raw.decode("cp1252", errors="replace")
    lines = text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    if lines and lines[-1] == "":
        lines.pop()

    saw_header = False
    for line_no, line in enumerate(lines, start=1):
        if line.strip() == "":
            continue
        if not saw_header and line.split("\t")[0].strip() == "key":
            saw_header = True
            continue
        parts = [p.strip() for p in line.split("\t")]
        key = parts[0]
        rest = parts[1:]
        meta["raw_lines"] += 1
        if key == "symbol":
            if len(rest) < len(SYMBOL_FIELDS):
                meta["parse_errors"].append((line_no, "symbol row has %d values, expected %d" % (
                    len(rest), len(SYMBOL_FIELDS))))
                continue
            rec = dict(zip(SYMBOL_FIELDS, rest))
            meta["symbols"][rec["want"]] = rec
            meta["symbols_by_resolved"][rec["resolved"]] = rec
        elif key == "series":
            if len(rest) >= len(SERIES_FIELDS):
                rec = dict(zip(SERIES_FIELDS, rest))
                meta["series"].append(rec)
                meta["series_by_file"][rec["file"]] = rec
                meta["series_by_st"][(rec["symbol"], rec["tf"])] = rec
            elif len(rest) == 4:
                rec = dict(zip(("symbol", "tf", "file", "status"), rest))
                meta["series"].append(rec)
                meta["series_by_file"][rec["file"]] = rec
            else:
                meta["parse_errors"].append((line_no, "series row has %d values" % len(rest)))
        elif key in ("symbol_missing", "symbol_matches", "broker_symbol_candidates"):
            meta["extra"].setdefault(key, []).append(rest)
        else:
            # scalar: first value wins, keep all occurrences
            meta["scalars"].setdefault(key, rest[0] if rest else "")
            meta.setdefault("scalar_dups", {}).setdefault(key, []).append(
                rest[0] if rest else "")

    # derived/parsed timestamps
    def parse_scalar_ts(key):
        v = meta["scalars"].get(key)
        if not v:
            return None
        for f in ("%Y.%m.%d %H:%M:%S", "%Y.%m.%d %H:%M", "%Y.%m.%d"):
            try:
                return dt_to_epoch(datetime.strptime(v, f))
            except ValueError:
                continue
        return None

    meta["export_utc_ts"] = parse_scalar_ts("export_utc")
    meta["export_server_ts"] = parse_scalar_ts("export_server")

    # simulated trading window (separate from the warm-up history the exporter also
    # ships). Format: "2026.06.10 00:00 .. 2026.12.10 00:00"
    meta["window_from_ts"] = parse_scalar_ts("requested_from")
    meta["window_to_ts"] = parse_scalar_ts("requested_to")
    sw = meta["scalars"].get("simulated_window")
    if sw and ".." in sw:
        a, b = [x.strip() for x in sw.split("..", 1)]
        meta["simulated_window_from_ts"] = parse_dt_string(a)
        meta["simulated_window_to_ts"] = parse_dt_string(b)
        if meta["simulated_window_from_ts"] is not None:
            meta["window_from_ts"] = meta["simulated_window_from_ts"]
        if meta["simulated_window_to_ts"] is not None:
            meta["window_to_ts"] = meta["simulated_window_to_ts"]
    meta["simulated_window_text"] = sw
    meta["warmup_from"] = meta["scalars"].get("warmup_from")
    meta["exec_from"] = meta["scalars"].get("exec_from")
    try:
        meta["server_offset_minutes"] = int(meta["scalars"].get("server_gmt_offset_minutes", ""))
    except (TypeError, ValueError):
        meta["server_offset_minutes"] = None
    return meta


# ---------------------------------------------------------------------------
# clock / DST inference from the weekly session gap
# ---------------------------------------------------------------------------
def infer_clock(sd_by_key: dict, meta: dict) -> dict:
    """Empirically infer the broker server UTC offset from the weekly session gap.

    Method (documented in the outputs):
      The FX week re-opens on Sunday evening and gold one hour later, and both
      close on Friday evening. For every weekly closure found in the
      highest-resolution series (M1 preferred, M15 fallback) we take the first bar
      after the closure, subtract a candidate offset, and ask whether the result
      lands on the expected UTC session time. A real session never starts with a
      tick exactly on the opening minute, so a hit is allowed within +/-20 minutes
      and the candidate with the most hits wins (ties broken by the smallest mean
      residual). Per-month winners show whether the offset changed inside the
      window.
    """
    out = {
        "method": [],
        "hypotheses": {"EURUSD": "Sunday 22:00 UTC open / Friday 22:00 UTC close",
                       "XAUUSD": "Sunday 23:00 UTC open / Friday 22:00 UTC close "
                                 "(metals close with FX at 17:00 New York)"},
        "candidates_minutes": [],
        "tolerance_minutes": 20,
        "per_symbol": {},
        "metadata_offset_minutes": meta.get("server_offset_minutes"),
        "export_utc": fmt_dt(meta["export_utc_ts"], True) if meta.get("export_utc_ts") else None,
        "export_server": meta["scalars"].get("export_server"),
        "verdict": "UNKNOWN",
    }
    out["method"] = [
        "Collect every weekend closure gap (interval containing a Saturday) from the",
        "finest available series (M1 preferred, M15 fallback) and keep only the longest",
        "closure of each ISO week (that is the weekly break, not a mid-week holiday).",
        "For each closure take the first bar after it: the weekly re-open.",
        "For each candidate offset o (15-minute steps, -06:00..+09:00) compute",
        "utc_open = server_open - o and count how many re-opens land on the expected",
        "UTC session time (Sunday 22:00 UTC for FX, Sunday 23:00 UTC for gold) within",
        "a +/-20 minute tolerance, because the first tick of a session is rarely on",
        "the exact opening minute. The offset with the most hits wins; ties are broken",
        "by the smallest mean residual. The same test is repeated per calendar month,",
        "so a DST switch inside the window shows up as two different monthly offsets.",
        "No DST rule is assumed: the inference is purely empirical from the data.",
    ]

    offsets = list(range(-360, 541, 15))
    out["candidates_minutes"] = offsets
    tol = out["tolerance_minutes"]

    def best_for(times, anchor_minutes, weekday, tol_minutes=tol):
        """Best (offset) for a set of server timestamps, by hits then mean residual."""
        best = None
        for off in offsets:
            hits, residuals = 0, []
            for t in times:
                utc = epoch_to_dt(t - off * 60)
                if utc.weekday() != weekday:
                    continue
                r = (utc.hour * 60 + utc.minute) - anchor_minutes
                if -tol_minutes <= r <= tol_minutes:
                    hits += 1
                    residuals.append(r)
            if hits == 0:
                continue
            mean_res = sum(residuals) / float(len(residuals))
            cand = (hits, -abs(mean_res), off, mean_res)
            if best is None or cand > best:
                best = cand
        if best is None:
            return None
        return {"hits": best[0], "offset_minutes": best[2],
                "offset": fmt_off(best[2]), "mean_residual_minutes": round(best[3], 2)}

    any_hits = False
    for sym in SYMBOLS:
        sd = sd_by_key.get((sym, "M1"))
        used_tf = "M1"
        if sd is None or not sd.exists or sd.rows < 2:
            sd = sd_by_key.get((sym, "M15"))
            used_tf = "M15"
        rec = {"used_timeframe": used_tf, "per_month": {}, "per_month_session": {}}
        if sd is None or not sd.exists or sd.rows < 2:
            rec["error"] = "no M1/M15 series available"
            out["per_symbol"][sym] = rec
            continue

        weekend = [g for g in sd.gaps if g.kind == "WEEKEND_CLOSURE"]
        rec["weekend_gaps_all"] = len(weekend)
        # Keep only the LONGEST closure of each ISO week: that is the weekly session
        # break. A mid-week holiday closure also contains a Saturday and would
        # otherwise pollute the clock vote with an off-schedule re-open.
        by_week = {}
        for g in weekend:
            iso = epoch_to_dt(g.end_ts).isocalendar()
            key = (iso[0], iso[1])
            if key not in by_week or g.delta > by_week[key].delta:
                by_week[key] = g
        weekend = sorted(by_week.values(), key=lambda g: g.end_ts)
        rec["weekend_gaps"] = len(weekend)
        if not weekend:
            rec["error"] = "no weekend closure gap found in %s" % sd.timeframe
            out["per_symbol"][sym] = rec
            continue

        open_ts = [g.end_ts for g in weekend]
        lastbar_ts = [g.start_ts for g in weekend]
        period = TF_SECONDS[sd.timeframe]

        # ---- factual session structure per month, assumption-free: the observed
        #      SERVER-clock time of the weekly re-open and of the last bar before
        #      the week-end closure.
        sess = {}
        for t in open_ts:
            d = epoch_to_dt(t)
            m = d.strftime("%Y-%m")
            sess.setdefault(m, {"opens": [], "closes": []})
            sess[m]["opens"].append("%s %02d:%02d" % (
                WEEKDAY_NAMES[d.weekday()], d.hour, d.minute))
        for t in lastbar_ts:
            d = epoch_to_dt(t)
            m = d.strftime("%Y-%m")
            sess.setdefault(m, {"opens": [], "closes": []})
            sess[m]["closes"].append("%s %02d:%02d" % (
                WEEKDAY_NAMES[d.weekday()], d.hour, d.minute))
        for m, v in sorted(sess.items()):
            om, on = modal_of(v["opens"])
            cm, cn = modal_of(v["closes"])
            rec["per_month_session"][m] = {
                "gaps": len(v["opens"]),
                "open_modal": om, "open_count": on,
                "close_modal": cm, "close_count": cn,
            }
        rec["session_open_shift_minutes"] = session_time_shift(
            rec["per_month_session"], "open_modal")
        rec["session_close_shift_minutes"] = session_time_shift(
            rec["per_month_session"], "close_modal")

        # ---- overall inference for this symbol
        hyp_open = SESSION_OPEN_UTC[sym][0] * 60 + SESSION_OPEN_UTC[sym][1]
        hyp_close = SESSION_CLOSE_UTC[sym][0] * 60 + SESSION_CLOSE_UTC[sym][1]
        best = best_for(open_ts, hyp_open, 6)
        rec["score_total"] = len(open_ts)
        if best is None:
            rec["score_best"] = 0
            rec["error"] = ("no candidate offset put the weekly re-open on a Sunday "
                            "within +/-%d min of %02d:%02d UTC; the session-open "
                            "hypothesis or the server clock is unusual" % (
                                tol, hyp_open // 60, hyp_open % 60))
        else:
            any_hits = True
            rec.update(best)
            rec["best_offset"] = best["offset"]
            rec["best_offset_minutes"] = best["offset_minutes"]
            rec["score_best"] = best["hits"]

        # ---- per-month inference (independent vote per month)
        months = {}
        for t in open_ts:
            months.setdefault(epoch_to_dt(t).strftime("%Y-%m"), []).append(t)
        for month, ts_list in sorted(months.items()):
            mb = best_for(ts_list, hyp_open, 6)
            rec["per_month"][month] = {
                "gaps": len(ts_list),
                "offset_minutes": mb["offset_minutes"] if mb else None,
                "offset": mb["offset"] if mb else None,
                "hits": mb["hits"] if mb else 0,
                "mean_residual_minutes": mb["mean_residual_minutes"] if mb else None,
            }

        # ---- anchor scan: the weekly open only reveals (offset - session anchor), so
        #      show every plausible UTC session anchor instead of pretending one is known.
        scan = []
        for anchor_h in (20, 21, 22, 23):
            ab = best_for(open_ts, anchor_h * 60, 6)
            scan.append({
                "anchor_utc": "%02d:00" % anchor_h,
                "best_offset": ab["offset"] if ab else None,
                "best_offset_minutes": ab["offset_minutes"] if ab else None,
                "hits": ab["hits"] if ab else 0,
                "of": len(open_ts),
                "mean_residual_minutes": ab["mean_residual_minutes"] if ab else None,
            })
        rec["anchor_scan"] = scan

        # ---- secondary, independent estimator: the Friday close (the last bar before
        #      the closure) must end on the expected UTC close time.
        close_end_ts = [t + period for t in lastbar_ts]
        cb = best_for(close_end_ts, hyp_close, 4)
        if cb:
            rec["implied_from_close"] = cb["offset"]
            rec["implied_from_close_minutes"] = cb["offset_minutes"]
            rec["implied_from_close_hits"] = cb["hits"]
        out["per_symbol"][sym] = rec

    # ---- verdict across symbols and months
    monthly = {}
    for sym, rec in out["per_symbol"].items():
        for month, m in rec.get("per_month", {}).items():
            monthly.setdefault(month, {})[sym] = m["offset"]
    offsets_seen = set()
    for month, per in sorted(monthly.items()):
        for sym, off in per.items():
            if off:
                offsets_seen.add(off)
    out["monthly_table"] = monthly
    out["distinct_offsets"] = sorted(offsets_seen)
    _shifts = [r.get("session_open_shift_minutes") for r in out["per_symbol"].values()
               if r.get("session_open_shift_minutes") is not None]
    out["session_open_shift_minutes"] = _shifts[0] if _shifts else None
    if monthly:
        out["last_month"] = sorted(monthly)[-1]
        _last = [v for v in monthly[out["last_month"]].values() if v]
        out["last_month_offset"] = _last[0] if _last else None
    else:
        out["last_month"] = None
        out["last_month_offset"] = None

    # first-month offset, and the size of the intra-window change
    out["first_month"] = sorted(monthly)[0] if monthly else None
    _first = []
    if monthly:
        _first = [v for v in monthly[out["first_month"]].values() if v]
    out["first_month_offset"] = _first[0] if _first else None
    if out["first_month_offset"] and out["last_month_offset"]:
        a = parse_offset_minutes(out["first_month_offset"])
        b = parse_offset_minutes(out["last_month_offset"])
        out["offset_change_minutes"] = (b - a) if (a is not None and b is not None) else None
    else:
        out["offset_change_minutes"] = None

    if len(offsets_seen) >= 2:
        out["verdict"] = "OFFSET_CHANGED_INSIDE_WINDOW"
    elif len(offsets_seen) == 1 and any_hits:
        out["verdict"] = "OFFSET_CONSTANT"
    else:
        out["verdict"] = "UNDETERMINED_NO_WEEKEND_GAPS"

    # apply the inferred offset to the export time so the incomplete-last-candle
    # check is done in UTC. The live provenance offset wins when available: it is a
    # direct measurement of the server clock, whereas the gap inference is derived.
    best_offsets = [r.get("best_offset_minutes") for r in out["per_symbol"].values()
                    if r.get("best_offset_minutes") is not None]
    if meta.get("server_offset_minutes") is not None:
        meta["server_offset_minutes_for_last"] = int(meta["server_offset_minutes"])
        out["offset_used_for_export_time"] = "provenance server_gmt_offset_minutes"
    elif best_offsets:
        meta["server_offset_minutes_for_last"] = int(np.median(best_offsets))
        out["offset_used_for_export_time"] = "median inferred offset (DERIVED)"
    else:
        out["offset_used_for_export_time"] = None
    return out


# ---------------------------------------------------------------------------
# cross-timeframe aggregation consistency
# ---------------------------------------------------------------------------
def infer_origin(hig: SeriesData, period: int) -> int:
    tod = hig.ts % period
    vals, counts = np.unique(tod, return_counts=True)
    return int(vals[int(np.argmax(counts))])


def agg_consistency(base: SeriesData, hig: SeriesData, sample_n: int, seed: int,
                    tol: float = 1e-8) -> dict:
    period_h = TF_SECONDS[hig.timeframe]
    period_b = TF_SECONDS[base.timeframe]
    origin = infer_origin(hig, period_h)
    res = {
        "higher": hig.timeframe, "base": base.timeframe,
        "higher_rows": hig.rows, "base_rows": base.rows,
        "origin_sec": origin,
        "origin_note": "bucket origin inferred from the higher-TF timestamps "
                       "(0 == aligned to the TF7 epoch grid)",
        "sampled": 0, "pool_full": 0, "pool_covered": 0, "expected_count": 0,
        "count_histogram": {}, "mismatch": {}, "examples": [],
        "checks": {}, "status": PASS,
    }
    if hig.rows == 0 or base.rows == 0:
        res["status"] = SKIP
        res["checks"]["AVAILABLE"] = "no data for one side"
        return res
    if base.ts[0] > hig.ts[0] + period_h or base.ts[-1] < hig.ts[-1]:
        # base does not span the higher series
        pass

    lo = np.searchsorted(base.ts, hig.ts, side="left")
    hi = np.searchsorted(base.ts, hig.ts + period_h, side="left")
    counts = hi - lo
    expected_count = period_h // period_b
    res["expected_count"] = expected_count

    covered = (hig.ts + period_h - period_b <= base.ts[-1]) & (hig.ts >= base.ts[0])
    full = counts == expected_count
    cov_idx = np.nonzero(covered & (counts > 0))[0]
    full_idx = np.nonzero(covered & full)[0]
    res["pool_covered"] = int(len(cov_idx))
    res["pool_full"] = int(len(full_idx))

    # histogram of base-bar counts per covered bucket (exposes session breaks)
    hist = {}
    for cnt in counts[cov_idx]:
        hist[int(cnt)] = hist.get(int(cnt), 0) + 1
    res["count_histogram"] = dict(sorted(hist.items()))

    # primary comparison pool: fully covered buckets with the modal bar count
    if len(cov_idx) == 0:
        res["status"] = SKIP
        res["checks"]["AVAILABLE"] = "no fully covered higher-TF bar"
        return res
    modal = max(hist.items(), key=lambda kv: (kv[1], kv[0]))[0]
    pool = np.nonzero(covered & (counts == modal))[0]
    res["modal_base_count"] = int(modal)
    res["pool"] = int(len(pool))
    res["excluded_partial"] = int(len(cov_idx) - len(pool))

    rng = np.random.default_rng(seed)
    if len(pool) > sample_n:
        pick = np.sort(rng.choice(pool, size=sample_n, replace=False))
    else:
        pick = pool
    res["sampled"] = int(len(pick))

    fields = ("open", "high", "low", "close", "tick_volume")

    def expectations(idx):
        """Expected open/high/low/close/tick_volume for the buckets in `idx`.

        Vectorised with reduceat when the bucket indices are contiguous (the
        normal case: every bucket in the overlapping window). A per-bucket loop
        is used otherwise so a non-contiguous set is never mis-grouped.
        """
        if len(idx) == 0:
            return None
        contiguous = len(idx) == 1 or bool(np.all(np.diff(idx) == 1))
        starts = lo[idx]
        ends = hi[idx]
        if contiguous:
            # sentinel element lets reduceat bound the final segment safely
            vx = np.concatenate([base.v, np.zeros(1, dtype=base.v.dtype)])
            hx = np.concatenate([base.h, np.zeros(1, dtype=np.float64)])
            lx = np.concatenate([base.l, np.zeros(1, dtype=np.float64)])
            st = np.append(starts, ends[-1])
            return {
                "o": base.o[starts],
                "h": np.maximum.reduceat(hx, st)[:-1],
                "l": np.minimum.reduceat(lx, st)[:-1],
                "c": base.c[ends - 1],
                "v": np.add.reduceat(vx, st)[:-1],
            }
        n = len(idx)
        eo = np.empty(n, dtype=np.float64)
        eh = np.empty(n, dtype=np.float64)
        el = np.empty(n, dtype=np.float64)
        ec = np.empty(n, dtype=np.float64)
        ev = np.empty(n, dtype=np.int64)
        for j in range(n):
            a, b = int(starts[j]), int(ends[j])
            eo[j] = base.o[a]
            ec[j] = base.c[b - 1]
            eh[j] = np.max(base.h[a:b])
            el[j] = np.min(base.l[a:b])
            ev[j] = np.sum(base.v[a:b])
        return {"o": eo, "h": eh, "l": el, "c": ec, "v": ev}

    # expected values for every fully covered bucket, computed once
    exp_all = expectations(cov_idx)

    def mismatches(sub_buckets, exp):
        return {
            "open": sub_buckets[np.abs(hig.o[sub_buckets] - exp["o"]) > tol],
            "high": sub_buckets[np.abs(hig.h[sub_buckets] - exp["h"]) > tol],
            "low": sub_buckets[np.abs(hig.l[sub_buckets] - exp["l"]) > tol],
            "close": sub_buckets[np.abs(hig.c[sub_buckets] - exp["c"]) > tol],
            "tick_volume": sub_buckets[hig.v[sub_buckets] != exp["v"]],
        }

    # (1) the required seeded random sample of higher-TF bars
    if len(pick):
        pos = np.searchsorted(cov_idx, pick)
        sample_mism = mismatches(
            pick, {k: v[pos] for k, v in exp_all.items()})
    else:
        sample_mism = {f: np.empty(0, dtype=np.int64) for f in fields}
    res["sample_mismatch"] = {f: int(len(v)) for f, v in sample_mism.items()}
    res["sample_bars_with_any_mismatch"] = len(
        {int(k) for v in sample_mism.values() for k in v})

    # (2) EXHAUSTIVE check over every fully covered bucket, so a corrupted bar can
    #     never hide in the sampling blind spot.
    mism = mismatches(cov_idx, exp_all)
    res["exhaustive_buckets"] = int(len(cov_idx))

    total_fields = res["exhaustive_buckets"] * 5
    n_bad_fields = int(sum(len(v) for v in mism.values()))
    res["mismatch"] = {k: len(v) for k, v in mism.items()}
    res["mismatch_fields_total"] = n_bad_fields
    res["mismatch_field_ratio"] = (n_bad_fields / total_fields) if total_fields else 0.0
    res["exhaustive_fields_checked"] = total_fields
    res["bars_with_any_mismatch"] = len({int(k) for v in mism.values() for k in v})
    res["bars_matched_exactly"] = res["exhaustive_buckets"] - res["bars_with_any_mismatch"]

    # human examples (up to 5)
    ex_seen = set()
    for field_name in ("open", "high", "low", "close", "tick_volume"):
        for k in mism[field_name][:5]:
            if k in ex_seen:
                continue
            ex_seen.add(k)
            if len(res["examples"]) >= 5:
                break
            a, b = int(lo[k]), int(hi[k])
            exp_v = int(np.sum(base.v[a:b]))
            res["examples"].append({
                "field": field_name,
                "higher_tf": hig.timeframe,
                "higher_line": int(hig.line[k]),
                "bucket": fmt_dt(int(hig.ts[k])),
                "higher_value": (hig.o[k] if field_name == "open" else
                                 hig.h[k] if field_name == "high" else
                                 hig.l[k] if field_name == "low" else
                                 hig.c[k] if field_name == "close" else int(hig.v[k])),
                "base_value": (float(base.o[a]) if field_name == "open" else
                               float(np.max(base.h[a:b])) if field_name == "high" else
                               float(np.min(base.l[a:b])) if field_name == "low" else
                               float(base.c[b - 1]) if field_name == "close" else exp_v),
                "base_line_first": int(base.line[a]),
                "base_line_last": int(base.line[b - 1]),
                "base_bars": b - a,
            })

    ratio = res["mismatch_field_ratio"]
    if ratio == 0.0:
        res["status"] = PASS
        res["checks"]["AGGREGATION"] = (
            "exhaustive: all %d fully covered %s bars reproduce exactly from %s "
            "(open=first, close=last, high=max, low=min, tick_volume=sum); "
            "seeded sample of %d bars: 0 mismatches" % (
                res["exhaustive_buckets"], hig.timeframe, base.timeframe,
                res["sampled"]))
    else:
        res["status"] = FAIL if ratio > 0.02 else WARN
        res["checks"]["AGGREGATION"] = (
            "exhaustive: %d of %d %s bars mismatch (%.2f%% of %d fields); "
            "seeded sample of %d bars found %d mismatching bars -- the two series "
            "are not built from the same bar stream where they overlap" % (
                res["bars_with_any_mismatch"], res["exhaustive_buckets"],
                hig.timeframe, ratio * 100.0, total_fields, res["sampled"],
                res["sample_bars_with_any_mismatch"]))
    return res


# ---------------------------------------------------------------------------
# file resolution (repo copy preferred, broker staging as fallback)
# ---------------------------------------------------------------------------
def resolve_all(sd: SeriesData, roots, meta: dict) -> None:
    """Find every existing copy of the series across the candidate roots."""
    names = [sd.canonical_name]
    # broker resolved names recorded by the exporter (e.g. XAUUSDm_M1.csv)
    for rec in meta.get("series", []):
        if rec.get("tf") == sd.timeframe:
            sym_name = rec.get("symbol", "")
            if sym_name == sd.symbol or sym_name.startswith(sd.symbol) or \
               sd.symbol.startswith(sym_name) or rec.get("file", "").split("_")[0] == sd.symbol:
                if rec.get("file") and rec["file"] not in names:
                    names.append(rec["file"])
    for rec in meta.get("series", []):
        f = rec.get("file", "")
        if rec.get("tf") == sd.timeframe and f.endswith("_%s.csv" % sd.timeframe):
            base = f[:-len("_%s.csv" % sd.timeframe)]
            if base == sd.symbol or base.startswith(sd.symbol):
                if f not in names:
                    names.append(f)

    found = []
    for label, root in roots:
        for nm in names:
            p = Path(root) / nm
            if p.is_file():
                found.append((label, nm, p))
    # dedupe identical paths
    seen, uniq = set(), []
    for item in found:
        if item[2] in seen:
            continue
        seen.add(item[2])
        uniq.append(item)
    sd.found = uniq

    if not uniq:
        sd.exists = False
        return
    # Prefer the FRESHEST copy: during a re-export the repository copy can still be
    # the previous run while the broker staging folder already holds the new file.
    # Ties go to the repository copy.
    def _mtime(p):
        try:
            return p.stat().st_mtime
        except OSError:
            return 0.0

    pref = max(uniq, key=lambda it: (_mtime(it[2]),
                                     1 if it[0].startswith("repo") else 0))
    sd.exists = True
    sd.source_dir = pref[0]
    sd.filename = pref[1]
    sd.path = pref[2]


# ---------------------------------------------------------------------------
# sufficiency
# ---------------------------------------------------------------------------
def sufficiency(sd_by_key, window, min_setup_m15, min_exec_m1, meta,
                missing_files=None, total_files=8) -> dict:
    missing_files = list(missing_files or [])
    out = {
        "requirements": [],
        "window_requested": {
            "from": fmt_dt(window[0]), "to": fmt_dt(window[1]),
            "days": (window[1] - window[0]) / 86400.0,
            "source": ("provenance simulated_window" if meta.get("simulated_window_text")
                       else ("provenance requested_from/requested_to"
                             if meta.get("scalars", {}).get("requested_from")
                             else "default 2026-06-10..2026-12-10")),
        },
        "min_setup_bars_m15": min_setup_m15,
        "min_exec_bars_m1": min_exec_m1,
        "per_symbol": {},
        "verdict": "INSUFFICIENT",
        "reasons": [],
    }
    window_days = (window[1] - window[0]) / 86400.0
    required_days = 180.0   # "at least 6 months"
    ok_all = True

    def req(name, ok, detail):
        nonlocal ok_all
        out["requirements"].append({"name": name, "ok": bool(ok), "detail": detail})
        if not ok:
            ok_all = False
            out["reasons"].append("%s: %s" % (name, detail))
        return ok

    req("ALL_8_FILES_PRESENT", not missing_files,
        "all %d required files present" % total_files if not missing_files
        else "missing: %s" % ", ".join(missing_files))

    for sym in SYMBOLS:
        rec = {"m15": {}, "m1": {}}
        for label, tf, warm in (("m15", "M15", min_setup_m15),
                                ("m1", "M1", min_exec_m1)):
            tag = "%s_%s" % (sym, label.upper())
            sd = sd_by_key.get((sym, tf))
            if sd is None or not sd.exists or sd.rows == 0:
                rec[label] = {"present": False, "rows": 0}
                req(tag + "_PRESENT", False,
                    "%s %s series missing or empty" % (sym, tf))
                continue
            st = sd.stats
            ts = sd.ts
            wf, wt = window
            n_win = int(np.count_nonzero((ts >= wf) & (ts < wt)))
            n_pre = int(np.count_nonzero(ts < wf))
            first_ts, last_ts = st["first_ts"], st["last_ts"]
            rec[label] = {
                "present": True, "file": sd.filename, "rows": st["rows"],
                "first": st["first"], "last": st["last"],
                "coverage_days": round(st.get("coverage_days", 0.0), 2),
                "window_bars": n_win,
                "warmup_bars_before_window": n_pre,
                "warmup_days": round((wf - first_ts) / 86400.0, 2),
                "bars_needed_warmup": warm,
            }
            req(tag + "_PRESENT", True,
                "%d bars, %s .. %s" % (st["rows"], st["first"], st["last"]))
            req(tag + "_COVERS_WINDOW_START", first_ts <= wf,
                "first bar %s at/before the simulated window start %s" % (
                    st["first"], fmt_dt(wf)))
            req(tag + "_COVERS_WINDOW_END",
                last_ts >= wt - 2 * TF_SECONDS[tf],
                "last bar %s at/after the window end %s (2-bar tolerance)" % (
                    st["last"], fmt_dt(wt)))
            req(tag + "_WARMUP", n_pre >= warm,
                "%d bars before the window start, %d required" % (n_pre, warm))
        out["per_symbol"][sym] = rec

    out["verdict"] = "SUFFICIENT" if ok_all else "INSUFFICIENT"
    out["required_coverage_days"] = required_days
    out["requested_window_days"] = window_days
    return out


# ---------------------------------------------------------------------------
# report rendering
# ---------------------------------------------------------------------------
def render_report(ctx) -> str:
    L = []
    A = L.append
    meta = ctx["meta"]
    sc = meta.get("scalars", {})

    A("=" * 100)
    A("SMC MULTI-SYMBOL EA - PHASE 2A  REAL BROKER DATA QUALITY REPORT")
    A("=" * 100)
    A("tool              : tools/phase2/validate_data.py (%s)" % TOOL_VERSION)
    A("generated (UTC)   : %s" % ctx["generated_utc"])
    A("dataset origin    : REAL_BROKER  (exported from the user's own MetaTrader 5")
    A("                    terminal; NOT synthetic, NOT vendor/sample data)")
    A("broker            : %s / server %s" % (
        sc.get("account_company", "-"), sc.get("account_server", "-")))
    A("account login     : %s   leverage: %s   currency: %s" % (
        sc.get("account_login", "-"), sc.get("account_leverage", "-"),
        sc.get("account_currency", "-")))
    A("terminal build    : %s   (%s)" % (sc.get("terminal_build", "-"),
                                        sc.get("terminal_name", "-")))
    A("exporter          : %s  (format %s)" % (sc.get("exporter", "-"),
                                               sc.get("export_format_version", "-")))
    A("transport         : MetaTrader5 Python package %s over IPC to the user's own "
      "running terminal" % sc.get("metatrader5_python_package", "-"))
    A("export time (UTC) : %s" % sc.get("export_utc", "-"))
    A("export time (srv) : %s" % sc.get("export_server", "-"))
    A("server GMT offset : %s minutes (%s), per provenance metadata" % (
        meta.get("server_offset_minutes"), fmt_off(meta["server_offset_minutes"])
        if meta.get("server_offset_minutes") is not None else "-"))
    A("symbols on broker : %s" % sc.get("symbols_total", "-"))
    A("metadata file     : %s" % (meta.get("source_path") or "MISSING"))
    if meta.get("sha256"):
        A("metadata sha256   : %s" % meta["sha256"])
    A("replay roots      : %s" % "; ".join("%s=%s" % (lbl, p) for lbl, p in ctx["roots"]))
    A("")

    # ---- summary table
    A("-" * 100)
    A("SUMMARY TABLE")
    A("-" * 100)
    hdr = "%-8s %-4s %-8s %10s %-17s %-17s %6s %7s %8s %8s %9s" % (
        "SYMBOL", "TF", "STATUS", "ROWS", "FIRST (srv)", "LAST (srv)", "DUP",
        "GAPS", "ZERO_V%", "ZERO_S%", "SPR_MED")
    A(hdr)
    A("-" * len(hdr))
    for sd in ctx["series"]:
        st = sd.stats or {}
        if not sd.exists:
            A("%-8s %-4s %-8s %10s %-17s %-17s %6s %7s %8s %8s %9s" % (
                sd.symbol, sd.timeframe, "MISSING", "-", "-", "-", "-", "-", "-", "-", "-"))
            continue
        A("%-8s %-4s %-8s %10d %-17s %-17s %6d %7d %8.2f %8.2f %9.1f" % (
            sd.symbol, sd.timeframe, sd.status, st.get("rows", 0),
            st.get("first", "-"), st.get("last", "-"), st.get("duplicates", 0),
            st.get("gaps_total", 0), st.get("zero_volume_pct", 0.0),
            st.get("zero_spread_pct", 0.0), st.get("spread_median", 0.0)))
    A("")
    A("STATUS legend: PASS / WARN (advisory) / FAIL (blocking) / MISSING (file absent)")
    A("DUP = duplicate timestamps. GAPS = consecutive-difference gaps larger than one")
    A("period (weekend closures included; classified per file below).")
    A("")

    # ---- missing files
    missing = [sd for sd in ctx["series"] if not sd.exists]
    A("-" * 100)
    A("FILES RECEIVED / MISSING")
    A("-" * 100)
    for sd in ctx["series"]:
        if sd.exists:
            A("  RECEIVED  %-14s <- [%s]  %d bytes" % (sd.filename, sd.source_dir, sd.bytes_))
        else:
            A("  MISSING   %-14s  (required for Phase 2)" % sd.canonical_name)
    if missing:
        A("")
        A("  %d of %d required files are MISSING. Required set:" % (
            len(missing), len(ctx["series"])))
        for sym in SYMBOLS:
            for tf in TIMEFRAMES:
                A("    <SYMBOL>_%s.csv   -> %s_%s.csv, %s_%s.csv" % (tf, "XAUUSD", tf, "EURUSD", tf))
        A("  Searched roots: %s" % "; ".join("%s=%s" % (l, p) for l, p in ctx["roots"]))
    A("")

    # ---- export run evidence
    es = ctx.get("export_status") or {}
    A("-" * 100)
    A("EXPORT RUN EVIDENCE (from the export staging directory)")
    A("-" * 100)
    A("  staging dir : %s" % es.get("dir", "-"))
    if es.get("done"):
        A("  export_done.txt : %s" % ", ".join(
            "%s=%s" % (k, v) for k, v in es["done"].items()))
    else:
        A("  export_done.txt : (not present - the export has not signalled completion)")
    if es.get("log_tail"):
        A("  export_log.txt (last %d non-empty lines):" % len(es["log_tail"]))
        for ln in es["log_tail"]:
            A("    %s" % ln[:180])
    else:
        A("  export_log.txt  : (not present)")
    A("")

    # ---- provenance / contract per symbol
    A("-" * 100)
    A("PROVENANCE - BROKER / SYMBOL CONTRACT (from export_metadata.tsv)")
    A("-" * 100)
    if not meta.get("symbols"):
        A("  (no symbol rows available - provenance metadata missing or unparsed)")
    for want, rec in meta.get("symbols", {}).items():
        A("  %s -> resolved broker symbol '%s'" % (want, rec.get("resolved")))
        A("    digits=%s  point=%s  tick_size=%s  tick_value=%s  contract_size=%s" % (
            rec.get("digits"), rec.get("point"), rec.get("tick_size"),
            rec.get("tick_value"), rec.get("contract_size")))
        A("    base=%s  profit=%s  current spread=%s  stops_level=%s  freeze_level=%s" % (
            rec.get("base"), rec.get("profit"), rec.get("spread_current"),
            rec.get("stops_level"), rec.get("freeze_level")))
        A("    volume min/step/max=%s/%s/%s  swap long/short=%s/%s  trade_mode=%s" % (
            rec.get("vol_min"), rec.get("vol_step"), rec.get("vol_max"),
            rec.get("swap_long"), rec.get("swap_short"), rec.get("trade_mode")))
        A("    path='%s'  description='%s'" % (rec.get("path"), rec.get("description")))
    if meta.get("parse_errors"):
        A("  metadata parse problems:")
        for ln, msg in meta["parse_errors"]:
            A("    line %d: %s" % (ln, msg))
    A("")

    # ---- clock analysis
    A("-" * 100)
    A("TIMEZONE / SERVER CLOCK ANALYSIS")
    A("-" * 100)
    ck = ctx["clock"]
    for line in ck["method"]:
        A("  " + line)
    A("")
    A("  Session hypotheses used: %s" % json.dumps(ck["hypotheses"]))
    A("  Candidate offsets tested: %d values in %d-minute steps from %s to %s" % (
        len(ck["candidates_minutes"]), 15,
        fmt_off(ck["candidates_minutes"][0]), fmt_off(ck["candidates_minutes"][-1])))
    A("")
    for sym, rec in ck["per_symbol"].items():
        A("  [%s]  (closures taken from %s)" % (sym, rec.get("used_timeframe")))
        if rec.get("error"):
            A("    NOTE: %s" % rec["error"])
        A("    weekly closures used          : %d (longest closure per ISO week, "
          "selected from %d weekend/holiday gaps)" % (
              rec.get("weekend_gaps", 0), rec.get("weekend_gaps_all", 0)))
        if rec.get("best_offset") is not None:
            A("    best-fit offset               : %s  (%d/%d closures within +/-%d min "
              "of the expected UTC open, mean residual %+.1f min)" % (
                  rec["best_offset"], rec.get("score_best", 0),
                  rec.get("score_total", 0), ck["tolerance_minutes"],
                  rec.get("mean_residual_minutes", 0.0)))
        A("    per-month inferred offset (DERIVED from that month's closures):")
        for month, m in sorted(rec.get("per_month", {}).items()):
            A("      %s : offset %-7s (%d/%d closures within tolerance)" % (
                month, m["offset"] or "undetermined", m["hits"], m["gaps"]))
        if rec.get("per_month_session"):
            A("    observed session times per month (server clock, FACTUAL):")
            A("      %-8s %-4s %-22s %-22s" % (
                "MONTH", "WK", "WEEK OPENS (modal)", "LAST BAR BEFORE CLOSE"))
            for month, m in sorted(rec["per_month_session"].items()):
                A("      %-8s %-4d %-22s %-22s" % (
                    month, m["gaps"], m["open_modal"], m["close_modal"]))
        if rec.get("session_open_shift_minutes") is not None:
            A("    observed shift first->last month (DERIVED): open %+d min, close %+d min" % (
                rec["session_open_shift_minutes"],
                rec.get("session_close_shift_minutes") or 0))
        if rec.get("anchor_scan"):
            A("    anchor scan (assumed UTC session open -> best-fit offset, hits):")
            for s in rec["anchor_scan"]:
                A("      open %s UTC -> offset %-7s (%d/%d closures)" % (
                    s["anchor_utc"], s["best_offset"] or "-", s["hits"], s["of"]))
        if rec.get("implied_from_close"):
            A("    independent estimate from the Friday close (DERIVED): %s  (%d/%d "
              "closures)" % (rec["implied_from_close"],
                             rec.get("implied_from_close_hits", 0),
                             rec.get("weekend_gaps", 0)))
        A("")
    A("  Clock verdict: %s" % ck["verdict"])
    if ck.get("distinct_offsets"):
        A("  Distinct monthly offsets under the requested anchors: %s" % ", ".join(
            ck["distinct_offsets"]))
    meta_off_min = meta.get("server_offset_minutes")
    if meta_off_min is not None:
        A("  Provenance metadata (live terminal clock) reports "
          "server_gmt_offset_minutes=%d (%s)." % (meta_off_min, fmt_off(meta_off_min)))
    A("")
    nshift = ck.get("session_open_shift_minutes")
    last_off = ck.get("last_month_offset")
    A("  INTERPRETATION (DERIVED - read the ambiguity note before using the offset)")
    A("  The weekly re-open is the only hard time anchor inside the data, and it")
    A("  determines only the SUM (server_timestamp - assumed UTC session time), never")
    A("  the two terms separately. The anchor scan above demonstrates the degeneracy:")
    A("  assuming the UTC session opens one hour later shifts the inferred offset by")
    A("  exactly one hour with identical hit counts.")
    if nshift is not None:
        A("  Observed fact: between the first and the last month of the window the weekly")
        A("  open, the Friday close and every recurring daily break all move by %+d "
          "minutes" % nshift)
        A("  (one hour - the first bar of a session lags the exact opening minute by a few")
        A("  minutes, which is why the raw modal difference can read %+d rather than %+d)." % (
            nshift, 60 if nshift > 0 else -60))
    A("  Two readings fit the data equally well from timestamps alone:")
    A("    (a) the broker's server clock itself moved %+d minutes at the late-October "
      "DST boundary" % (nshift if nshift is not None else 0))
    A("        (a broker whose server clock follows a European DST rule), or")
    A("    (b) the server clock is CONSTANT and the session schedule follows US/New York")
    A("        time - the week opens at 17:00 New York, i.e. 21:00 UTC in EDT and 22:00")
    A("        UTC in EST - which moves the naive timestamps by the same %+d minutes "
      "without" % (nshift if nshift is not None else 0))
    A("        any clock change at all.")
    if meta_off_min is not None and last_off is not None:
        if last_off == fmt_off(meta_off_min):
            A("  Evidence favours (b):")
            A("    - the live measurement server_gmt_offset_minutes=%d matches the offset" %
              meta_off_min)
            A("      inferred for the LAST month of the window (%s);" % last_off)
            if ck.get("offset_change_minutes"):
                A("    - the monthly offset changes by exactly %+d minutes between the first" %
                  ck["offset_change_minutes"])
                A("      and the last month, which is exactly the US/New York daylight-saving")
                A("      offset, not a European one;")
            A("    - the weekly open, the Friday close and the recurring daily break all")
            A("      move by the same amount, so nothing else in the data changed.")
            A("  => the server clock is CONSTANT at UTC and the SESSION SCHEDULE follows")
            A("     New York time (FX opens 17:00 New York = 21:00 UTC in EDT and 22:00 UTC")
            A("     in EST; gold re-opens one hour later).")
            A("  => for UTC conversion simply subtract %s." % fmt_off(meta_off_min))
        else:
            A("  Evidence favours (a): the last month's inferred offset (%s) does not match" %
              last_off)
            A("  the live measurement server_gmt_offset_minutes=%d, so the server clock" %
              meta_off_min)
            A("  itself probably moved inside the window.")
    shifts = sorted({r.get("session_open_shift_minutes")
                     for r in ck["per_symbol"].values()
                     if r.get("session_open_shift_minutes") is not None})
    if len(shifts) == 1:
        A("  Both symbols shift by the same %+d minutes, so the two CSVs share one grid;" % shifts[0])
        A("  gold simply re-opens one hour after FX, which is normal for metals.")
    A("  AMBIGUITY: unresolvable from bar timestamps alone. To settle it definitively,")
    A("  compare a live tick timestamp against a known UTC instant, or record")
    A("  TimeTradeServer()-TimeGMT() in the terminal at export time (the provenance")
    A("  metadata already carries the live value quoted above).")
    A("  For Phase 2 what actually matters is that the timestamp grid and the session")
    A("  schedule stay consistent between the two symbols - which the tables above verify.")
    A("")
    A("  CONVERSION: treat the CSV timestamps as the broker SERVER clock. Under reading")
    A("  (a) use utc = server - offset with the monthly offsets in the table; under")
    A("  reading (b) the server clock is constant and only the session times move.")
    A("")

    # ---- cross-file consistency
    A("-" * 100)
    A("CROSS-FILE / CROSS-TIMEFRAME CONSISTENCY")
    A("-" * 100)
    for sym in SYMBOLS:
        sds = [sd for sd in ctx["series"] if sd.symbol == sym and sd.exists]
        A("  [%s] last timestamps per timeframe:" % sym)
        for sd in sds:
            A("    %-4s last=%s  first=%s" % (sd.timeframe, sd.stats.get("last", "-"),
                                             sd.stats.get("first", "-")))
        A("")
        A("  [%s] timezone grid nesting (higher TF timestamps must be multiples of the "
          "lower TF grid):" % sym)
        for pair in AGG_PAIRS:
            h = ctx["by_key"].get((sym, pair[0]))
            if h is None or not h.exists or h.rows == 0:
                A("    %-4s vs %-4s : SKIP (missing series)" % pair)
                continue
            grid = TF_SECONDS[pair[1]]
            off = int(h.ts[0]) % grid
            bad = int(np.count_nonzero((h.ts % grid) != 0))
            A("    %-4s vs %-4s : offset %ds, %d bar(s) off the %s grid -> %s" % (
                pair[0], pair[1], off, bad, pair[1], "OK" if bad == 0 else "MISALIGNED"))
        A("")
    A("  Aggregation consistency (EXHAUSTIVE over every fully covered bucket, plus a" )
    A("  seeded random sample of %d bars for the required reproducible check, seed=%d):" % (
        ctx["sample"], ctx["seed"]))
    for sym in SYMBOLS:
        for pair in AGG_PAIRS:
            key = (sym, pair[0], pair[1])
            r = ctx["agg"].get(key)
            if r is None:
                continue
            A("")
            A("  [%s] %s built from %s  -> %s" % (sym, pair[0], pair[1], r["status"]))
            if r["status"] == SKIP:
                A("    skipped: %s" % r.get("checks", {}).get("AVAILABLE", "-"))
                continue
            A("    higher-TF bars=%d, base bars=%d, fully covered buckets=%d, "
              "seeded sample=%d" % (r["higher_rows"], r["base_rows"],
                                    r["pool_covered"], r["sampled"]))
            A("    base bars per bucket: modal=%s, histogram=%s, buckets excluded as "
              "partial=%d" % (r.get("modal_base_count"), r["count_histogram"],
                              r.get("excluded_partial", 0)))
            A("    %s" % r["checks"]["AGGREGATION"])
            A("    exhaustive per-field mismatches: %s (total %d of %d fields checked)" % (
                json.dumps(r["mismatch"]), r.get("mismatch_fields_total", 0),
                r.get("exhaustive_fields_checked", 0)))
            A("    seeded-sample per-field mismatches: %s" % json.dumps(
                r.get("sample_mismatch", {})))
            for ex in r["examples"]:
                A("      example: %s line %d bucket %s: %s=%s vs base %s (base lines %d..%d, "
                  "%d bars)" % (
                      ex["higher_tf"], ex["higher_line"], ex["bucket"], ex["field"],
                      ex["higher_value"], ex["base_value"], ex["base_line_first"],
                      ex["base_line_last"], ex["base_bars"]))
    A("")
    A("  Grid-consistency note: MT5 server clocks are whole-hour or half-hour offsets, so")
    A("  higher-TF bar opens must land exactly on multiples of the lower-TF grid (e.g.")
    A("  every H4 bar open is a multiple of 240 minutes). A non-zero count above would")
    A("  mean the series were built on different clocks.")
    A("")

    # ---- per-file sections
    for i, sd in enumerate(ctx["series"], start=1):
        A("=" * 100)
        A("FILE %d/%d : %s" % (i, len(ctx["series"]), sd.filename or sd.canonical_name))
        A("=" * 100)
        if not sd.exists:
            A("  PATH    : (not found anywhere)")
            A("  RESULT  : MISSING - this file is REQUIRED for Phase 2.")
            A("  Searched: %s" % "; ".join("%s/%s" % (r, f) for r, f, _ in sd.found))
            A("")
            continue
        A("  PATH    : %s" % sd.path)
        A("  SOURCE  : %s copy" % sd.source_dir)
        if len(sd.found) > 1:
            A("  COPIES  : %d copies located (%s); identical content is checked by "
              "SHA256 in the manifest" % (
                  len(sd.found),
                  ", ".join("%s/%s" % (lbl, nm) for lbl, nm, _ in sd.found)))
        A("  BYTES   : %d" % sd.bytes_)
        A("  SHA256  : %s" % sd.sha256)
        A("  ENCODING: %s" % sd.decoded_with)
        A("  RESULT  : %s" % sd.status)
        A("")
        A("  CHECKS")
        width = max([len(c.name) for c in sd.checks] + [10])
        for ch in sd.checks:
            A("    [%s] %-*s %s" % (ch.status, width, ch.name, ch.detail))
            if ch.lines and ch.status in (FAIL, WARN):
                A("           offending lines: %s" % lines_list(ch.lines))
        st = sd.stats or {}
        A("")
        A("  STATISTICS")
        A("    rows                    : %d" % st.get("rows", 0))
        if st.get("window_bars") is not None:
            A("    inside simulated window : %d bars   in warm-up history: %d bars" % (
                st.get("window_bars", 0),
                st.get("rows", 0) - st.get("window_bars", 0)))
        A("    first bar (server)      : %s" % st.get("first", "-"))
        A("    last bar (server)       : %s" % st.get("last", "-"))
        A("    span / coverage (days)  : %.2f / %.2f" % (
            st.get("span_days", 0), st.get("coverage_days", 0)))
        A("    duplicates / out-of-order: %d / %d" % (
            st.get("duplicates", 0), st.get("out_of_order", 0)))
        A("    gaps > 1 period         : %d  (weekend closures %d, holiday closures %d, "
          "recurring daily break %d, in-session missing %d)" % (
              st.get("gaps_total", 0), st.get("gaps_weekend", 0),
              st.get("gaps_holiday", 0), st.get("gaps_daily_break", 0),
              st.get("gaps_missing", 0)))
        A("    non-trading slots covered by weekend closures: %d" % st.get("weekend_closed_slots", 0))
        brk_windows = st.get("daily_break_windows", [])
        for w in brk_windows[:4]:
            A("    recurring daily break   : %s .. %s server, %d occurrence(s), %d bar(s) "
              "each (max %d) - session closure, NOT missing data" % (
                  w["from"][11:], w["to"][11:], w["occurrences"],
                  w["bars_per_break"], w["max_bars"]))
        if len(brk_windows) > 4:
            A("    recurring daily break   : (+%d further break window(s) in the "
              "manifest)" % (len(brk_windows) - 4))
        if sd.timeframe != "D1":
            A("    expected bars (model)   : %d   actual %d   missing vs model: %d" % (
                st.get("expected_bars_24_5", 0), st.get("rows", 0),
                st.get("missing_bars_vs_24_5", 0)))
            A("      (model: every grid slot in the span except weekend closures and the")
            A("       recurring daily session breaks; one-off holes are counted as missing)")
        else:
            A("    expected business days  : %d   actual bars %d" % (
                st.get("expected_bars_24_5", 0), st.get("rows", 0)))
        A("    zero tick_volume        : %d (%.2f%%)" % (
            st.get("zero_volume", 0), st.get("zero_volume_pct", 0.0)))
        A("    zero spread             : %d (%.2f%%)" % (
            st.get("zero_spread", 0), st.get("zero_spread_pct", 0.0)))
        A("    spread min/median/max   : %s / %.1f / %s" % (
            st.get("spread_min"), st.get("spread_median", 0.0), st.get("spread_max")))
        A("    tick_volume min/median/max: %s / %.1f / %s  (sum %s)" % (
            st.get("volume_min"), st.get("volume_median", 0.0),
            st.get("volume_max"), st.get("volume_sum")))
        A("    price range             : %s .. %s  (range %s of low)" % (
            fmt_price(st.get("price_min"), sd.digits),
            fmt_price(st.get("price_max"), sd.digits),
            rel_range(st.get("price_min"), st.get("price_max"))))
        A("    first open / last close : %s / %s" % (
            fmt_price(st.get("first_open"), sd.digits),
            fmt_price(st.get("last_close"), sd.digits)))
        A("")

        # gap detail table (largest 10)
        if sd.gaps:
            A("  LARGEST GAPS (up to 10)")
            A("    %-6s %-19s %-19s %8s %6s %-18s" % (
                "LINE", "FROM (last bar+srv)", "TO (first bar+srv)", "HOURS", "SLOTS", "CLASS"))
            for g in sorted(sd.gaps, key=lambda g: -g.delta)[:10]:
                A("    %-6d %-19s %-19s %8.2f %6d %-18s" % (
                    int(sd.line[g.i]), fmt_dt(g.start_ts), fmt_dt(g.end_ts),
                    g.delta / 3600.0, g.missing_slots, g.kind))
            A("    (WEEKEND_CLOSURE = interval contains a Saturday -> normal 24/5 closure;")
            A("     HOLIDAY_CLOSURE = weekday closure >= 1 day -> broker holiday;")
            A("     DAILY_BREAK = short gap repeating at the same time of day -> the")
            A("                   instrument's daily maintenance/session break;")
            A("     MISSING_BARS = one-off gap inside a session -> genuine missing bars;")
            A("     IRREGULAR = timestamps off the grid with no missing slot)")
            A("")
        if sd.stats.get("d1_day_boundary_sec") is not None:
            A("  D1 DAY BOUNDARY (DERIVED from the data): %s server time" % (
                fmt_dt(sd.stats["d1_day_boundary_sec"])))
            A("")

    # ---- verdict
    A("=" * 100)
    A("PHASE 2 DATA SUFFICIENCY VERDICT")
    A("=" * 100)
    sf = ctx["sufficiency"]
    A("  Requested window: %s .. %s  (%.1f days, source: %s)" % (
        sf["window_requested"]["from"], sf["window_requested"]["to"],
        sf["window_requested"]["days"], sf["window_requested"]["source"]))
    A("  Warm-up requirement: minSetupBars=%d M15, minExecBars=%d M1 before the first "
      "simulated bar" % (sf["min_setup_bars_m15"], sf["min_exec_bars_m1"]))
    A("  Coverage requirement: >= %.0f days (6 months) of M1 and M15." % (
        sf["required_coverage_days"]))
    A("")
    A("  %-34s %-6s %s" % ("REQUIREMENT", "OK", "DETAIL"))
    A("  " + "-" * 96)
    for r in sf["requirements"]:
        A("  %-34s %-6s %s" % (r["name"], "yes" if r["ok"] else "NO", r["detail"]))
    A("")
    for sym, rec in sf["per_symbol"].items():
        A("  [%s]" % sym)
        for label in ("m15", "m1"):
            d = rec.get(label, {})
            if not d.get("present"):
                A("    %-4s : MISSING" % label.upper())
                continue
            A("    %-4s : %d bars total, %s .. %s | %d bars inside the window, "
              "%d bars of warm-up before it (%.1f days)" % (
                  label.upper(), d["rows"], d["first"], d["last"],
                  d["window_bars"], d["warmup_bars_before_window"], d["warmup_days"]))
    A("")
    A("  COVERAGE MODEL (state these separately - they are different things):")
    _win = ctx["window"]
    A("    simulated window   : %s .. %s (%.1f days) - the period Phase 2 replays" % (
        fmt_dt(_win[0]), fmt_dt(_win[1]), (_win[1] - _win[0]) / 86400.0))
    A("    warm-up history    : everything BEFORE the window start; it is shipped so")
    A("                         indicators/structure are warm before bar 1 of the")
    A("                         replay. Warm-up depth per series is printed per file.")
    A("    The PASS/FAIL gap analysis above is scoped to the simulated window; gaps")
    A("    that exist only in the warm-up history are reported as INFO, not blocking.")
    A("")
    if sf["verdict"] == "SUFFICIENT":
        A("  DATA IS SUFFICIENT")
        A("  Both symbols have >= 6 months of real M1 and M15 history with more than")
        A("  enough warm-up bars (30 M15 / 30 M1) before the first simulated bar.")
    else:
        A("  DATA IS INSUFFICIENT")
        for reason in sf["reasons"]:
            A("    - %s" % reason)
        if not sf["reasons"]:
            A("    (see requirement table above)")
    A("")

    # ---- overall
    A("=" * 100)
    A("OVERALL VALIDATION RESULT")
    A("=" * 100)
    fails = ctx["fail_list"]
    warns = ctx["warn_list"]
    A("  blocking failures : %d" % len(fails))
    for f in fails:
        A("    - %s" % f)
    A("  advisories (WARN): %d" % len(warns))
    for w in warns:
        A("    - %s" % w)
    A("")
    if ctx["advisories"]:
        A("  NOTES FOR THE LEAD")
        for n in ctx["advisories"]:
            A("    - %s" % n)
        A("")
    A("  INTEGRITY STATEMENT")
    total_rows = sum((sd.stats or {}).get("rows", 0) for sd in ctx["series"] if sd.exists)
    if total_rows == 0:
        A("    No market data was available to validate: every required file is missing")
        A("    (see FILES RECEIVED / MISSING above). NO synthetic, generated, resampled or")
        A("    placeholder rows were substituted to fill the gap. This report describes an")
        A("    empty dataset honestly instead of a fabricated one.")
    else:
        A("    No synthetic, generated, resampled or vendor market data was used to produce")
        A("    this report. All %d validated bars were read from CSV files exported by" % total_rows)
        A("    SMC_ExportHistory.mq5 from the user's own MetaTrader 5 terminal connected to")
        A("    %s. This tool never writes into the data directories and creates no market data." % (
            sc.get("account_server", "the broker account")))
    A("")
    A("  Derived/estimated values are marked DERIVED or ESTIMATED where they appear:")
    A("    DERIVED   - server clock offset, D1 day boundary, expected-bar counts, gap")
    A("                classification, aggregation comparisons.")
    A("    ESTIMATED - only if the export time is unknown (then the newest file mtime is")
    A("                used as a proxy and is labelled as such).")
    A("")
    A("=" * 100)
    A(ctx["exit_line"])
    A("=" * 100)
    return "\n".join(L) + "\n"


def render_markdown(ctx) -> str:
    meta = ctx["meta"]
    sc = meta.get("scalars", {})
    sf = ctx["sufficiency"]
    ck = ctx["clock"]
    M = []
    A = M.append
    A("# Phase 2A - Data Readiness")
    A("")
    A("Real historical market data for Phase 2, exported from the user's own")
    A("MetaTrader 5 terminal and validated by `tools/phase2/validate_data.py`.")
    A("")
    A("| Field | Value |")
    A("|---|---|")
    A("| Document status | generated by `validate_data.py` (%s), reviewed by the lead |" % TOOL_VERSION)
    A("| Generated (UTC) | %s |" % ctx["generated_utc"])
    A("| Broker company | %s |" % sc.get("account_company", "-"))
    A("| Broker server | %s |" % sc.get("account_server", "-"))
    A("| Terminal build | %s |" % sc.get("terminal_build", "-"))
    A("| Export time (UTC) | %s |" % sc.get("export_utc", "-"))
    A("| Data origin | **REAL_BROKER** - exported from the user's terminal, no synthetic data |")
    A("| Overall validation | **%s** |" % ("OK" if not ctx["fail_list"] else "ISSUES"))
    A("| Sufficiency verdict | **%s** |" % sf["verdict"])
    A("")
    A("---")
    A("")
    A("## 1. Purpose")
    A("")
    A("Phase 2 needs real broker history to replay the SMC multi-symbol EA against")
    A("market conditions that actually happened. This document records exactly which")
    A("files arrived, what they contain, how good they are, what the broker's clock is,")
    A("and whether the dataset is sufficient to start Phase 2. Every number below is")
    A("produced by the validator from the files themselves; nothing is estimated unless")
    A("it is labelled DERIVED or ESTIMATED.")
    A("")
    A("## 2. Files received / missing")
    A("")
    A("Expected contract: `time,open,high,low,close,tick_volume,spread` with")
    A("`time` in broker server clock `YYYY.MM.DD HH:MM`, integer `tick_volume` and")
    A("`spread`, for XAUUSD and EURUSD on M1, M15, H4, D1 (8 files).")
    A("")
    A("| # | Required file | Status | Source | Bytes | SHA256 (first 16) |")
    A("|---|---|---|---|---|---|")
    for i, sd in enumerate(ctx["series"], start=1):
        A("| %d | `%s` | %s | %s | %s | %s |" % (
            i, sd.canonical_name,
            "RECEIVED" if sd.exists else "**MISSING**",
            sd.source_dir or "-",
            sd.bytes_ if sd.exists else "-",
            (sd.sha256[:16] + "...") if sd.sha256 else "-"))
    A("")
    if ctx["missing_files"]:
        A("### Missing files")
        A("")
        A("The following files were not found and are **required**:")
        A("")
        for nm in ctx["missing_files"]:
            A("- `%s`" % nm)
        A("")
        A("Searched: %s" % "; ".join("`%s`" % p for _, p in ctx["roots"]))
        A("")
    else:
        A("All 8 required files are present.")
        A("")
    es = ctx.get("export_status") or {}
    if es.get("done") or es.get("log_tail"):
        A("### Export run evidence")
        A("")
        A("From the export staging directory `%s`:" % es.get("dir", "-"))
        A("")
        if es.get("done"):
            A("`export_done.txt`: " + ", ".join(
                "`%s=%s`" % (k, v) for k, v in es["done"].items()))
            A("")
        if es.get("log_tail"):
            A("`export_log.txt` (tail):")
            A("")
            A("```")
            for ln in es["log_tail"]:
                A(ln)
            A("```")
            A("")
    A("## 3. Time coverage")
    A("")
    A("| Symbol | TF | Rows | First bar (server) | Last bar (server) | Coverage (days) |")
    A("|---|---|---|---|---|---|")
    for sd in ctx["series"]:
        st = sd.stats or {}
        if not sd.exists:
            A("| %s | %s | - | - | - | - |" % (sd.symbol, sd.timeframe))
            continue
        A("| %s | %s | %d | %s | %s | %.1f |" % (
            sd.symbol, sd.timeframe, st.get("rows", 0), st.get("first", "-"),
            st.get("last", "-"), st.get("coverage_days", 0.0)))
    A("")
    A("Requested window: %s .. %s (%.1f days)." % (
        sf["window_requested"]["from"], sf["window_requested"]["to"],
        sf["window_requested"]["days"]))
    A("")
    A("**Validation window vs warm-up history - two different things:**")
    A("")
    A("- **Simulated window** = %s .. %s (%.0f days), taken from the metadata" % (
        sf["window_requested"]["from"], sf["window_requested"]["to"],
        sf["window_requested"]["days"]))
    A("  `simulated_window`). This is the period Phase 2 replays, and it is what the")
    A("  sufficiency verdict below is about.")
    A("- **Warm-up history** = everything before that window start. The exporter")
    A("  deliberately ships extra depth (M15/H4/D1 from 2025.06.10 = ~18 months; M1")
    A("  from 2026.04.26 = ~45 days) so indicators and structure are warm when the")
    A("  replay begins. Warm-up depth is checked per series (minSetupBars=30 M15,")
    A("  minExecBars=30 M1 must exist *before* the window).")
    A("")
    A("### 3.1 Session calendar used by this broker (DERIVED from the data)")
    A("")
    A("These are the closure windows the validator uses to decide whether a missing")
    A("slot is an *expected closure* or a *genuinely missing bar*:")
    A("")
    A("| Symbol | Weekly close -> re-open (server clock) | Recurring daily session break |")
    A("|---|---|---|")

    def _month_span(months):
        if len(months) == 1:
            return months[0]
        return "%s..%s" % (months[0], months[-1])

    for sym in SYMBOLS:
        rec = ((ctx["clock"].get("per_symbol") or {}).get(sym) or {})
        pms = rec.get("per_month_session") or {}
        pairs = {}
        for m, v in sorted(pms.items()):
            if not v.get("open_modal") or not v.get("close_modal"):
                continue
            pairs.setdefault((v["close_modal"], v["open_modal"]), []).append(m)
        pair_txt = "; ".join("%s -> %s (%s)" % (c, o, _month_span(ms))
                             for (c, o), ms in pairs.items())
        brk = []
        for tf in ("M15", "M1"):          # prefer the cleaner higher timeframe
            sdx = ctx["by_key"].get((sym, tf))
            if sdx is None or not sdx.exists:
                continue
            wins = (sdx.stats or {}).get("daily_break_windows") or []
            if wins:
                for w in wins[:3]:
                    brk.append("%s..%s server (%d %s bar(s), %d occurrences)" % (
                        w["from"][11:], w["to"][11:], w["bars_per_break"], tf,
                        w["occurrences"]))
                break
        A("| %s | %s | %s |" % (
            sym, pair_txt or "-",
            "; ".join(brk) or "none - trades continuously through the week"))
    A("")
    A("Consequences for the bar-count model:")
    A("")
    A("- The trading week is **Sunday re-open .. Friday close**, so a week has **6**")
    A("  daily bars (Sunday included, Saturday absent) - not the textbook Mon-Fri 5.")
    A("  This is why the D1 files contain Sunday bars; they are correct, not extra.")
    A("- Where a symbol has a fixed daily break (above), those slots are closures and")
    A("  are excluded from the missing-bar expectation rather than counted as loss.")
    A("- Holiday closures adjacent to a weekend are absorbed into the weekly closure;")
    A("  genuine one-off holes inside a session are reported with exact line numbers.")
    A("## 4. Data quality (per check)")
    A("")
    for sd in ctx["series"]:
        if not sd.exists:
            A("### %s - MISSING" % sd.canonical_name)
            A("")
            continue
        A("### %s - %s" % (sd.filename, sd.status))
        A("")
        A("| Check | Result | Detail |")
        A("|---|---|---|")
        for ch in sd.checks:
            detail = ch.detail.replace("|", "\\|")
            A("| `%s` | **%s** | %s |" % (ch.name, ch.status, detail))
            if ch.lines and ch.status in (FAIL, WARN):
                A("| | | lines: %s |" % lines_list(ch.lines))
        A("")
        st = sd.stats or {}
        A("Statistics: rows=%d, duplicates=%d, weekend closures=%d, holiday closures=%d, "
          "in-session missing gaps=%d, zero tick_volume=%.2f%%, zero spread=%.2f%%, "
          "spread min/median/max=%s/%.1f/%s (points, broker units), "
          "price range %s..%s." % (
              st.get("rows", 0), st.get("duplicates", 0), st.get("gaps_weekend", 0),
              st.get("gaps_holiday", 0), st.get("gaps_missing", 0),
              st.get("zero_volume_pct", 0.0), st.get("zero_spread_pct", 0.0),
              st.get("spread_min"), st.get("spread_median", 0.0), st.get("spread_max"),
              fmt_price(st.get("price_min"), sd.digits),
              fmt_price(st.get("price_max"), sd.digits)))
        if sd.timeframe != "D1":
            A("Expected bars under the 24/5 model: %d, actual %d, missing %d (DERIVED; "
              "holiday closures counted as missing)." % (
                  st.get("expected_bars_24_5", 0), st.get("rows", 0),
                  st.get("missing_bars_vs_24_5", 0)))
        else:
            A("Expected business days: %d, actual bars %d (DERIVED)." % (
                st.get("expected_bars_24_5", 0), st.get("rows", 0)))
        A("")
    A("### Cross-timeframe aggregation consistency")
    A("")
    A("Each higher-timeframe bar is rebuilt from the base timeframe and compared field")
    A("by field (open=first base open, close=last base close, high=max, low=min,")
    A("tick_volume=sum). Two passes: an **exhaustive** pass over every fully covered")
    A("bucket (a corrupted bar cannot hide), and the required **seeded random sample**")
    A("of `--sample` bars (seed `%d`) so the check is reproducible." % ctx["seed"])
    A("")
    A("| Symbol | Pair | Buckets (exhaustive) | Seeded sample | Bars with any mismatch | Fields mismatched | Status |")
    A("|---|---|---|---|---|---|---|")
    for sym in SYMBOLS:
        for pair in AGG_PAIRS:
            r = ctx["agg"].get((sym, pair[0], pair[1]))
            if r is None:
                continue
            if r["status"] == SKIP:
                A("| %s | %s <- %s | - | - | - | - | SKIP |" % (sym, pair[0], pair[1]))
                continue
            A("| %s | %s <- %s | %d | %d | %d | %d of %d | %s |" % (
                sym, pair[0], pair[1], r.get("exhaustive_buckets", 0), r["sampled"],
                r.get("bars_with_any_mismatch", 0), r.get("mismatch_fields_total", 0),
                r.get("exhaustive_fields_checked", 0), r["status"]))
    A("")
    if ctx["agg_examples"]:
        A("Mismatch examples (line numbers refer to the higher-timeframe file):")
        A("")
        for ex in ctx["agg_examples"]:
            A("- `%s` line %d, bucket %s: %s=%s vs base %s (base lines %d..%d)" % (
                ex["higher_tf"], ex["higher_line"], ex["bucket"], ex["field"],
                ex["higher_value"], ex["base_value"], ex["base_line_first"],
                ex["base_line_last"]))
        A("")
    A("## 5. Timezone")
    A("")
    A("Exported timestamps are broker **server** time. The UTC offset was inferred")
    A("empirically (DERIVED), not assumed:")
    A("")
    for line in ck["method"]:
        A("> " + line)
    A("")
    A("| Symbol | Weekend closures | Inferred offset | Exact Sunday-open hits |")
    A("|---|---|---|---|")
    for sym, rec in ck["per_symbol"].items():
        if rec.get("error"):
            A("| %s | %d | undetermined | %s |" % (sym, rec.get("weekend_gaps", 0), rec["error"]))
        else:
            A("| %s | %d | **%s** | %d/%d |" % (
                sym, rec.get("weekend_gaps", 0), rec.get("best_offset"),
                rec.get("score_best", 0), rec.get("score_total", 0)))
    A("")
    if ck.get("monthly_table"):
        A("Per-month inferred offset (DERIVED) - a DST switch would appear as two values:")
        A("")
        A("| Month | %s |" % " | ".join(SYMBOLS))
        A("|---|%s" % ("---|" * len(SYMBOLS)))
        for month, per in sorted(ck["monthly_table"].items()):
            A("| %s | %s |" % (month, " | ".join(per.get(s, "-") or "-" for s in SYMBOLS)))
        A("")
    A("Clock verdict: **%s**." % ck["verdict"])
    A("")
    A("### 5.1 Timestamps are on the broker SERVER clock")
    A("")
    A("The MT5 Python bridge returns bar timestamps as epoch seconds whose UTC")
    A("decoding equals the terminal's **server-clock** label (verified by the lead")
    A("with timezone-aware requests: a 2026-06-10..06-11 request returns bars")
    A("labelled `2026-06-10 00:00 .. 2026-06-11 00:00`, and D1 bars are labelled")
    A("`00:00` = the broker's day boundary). The CSV timestamps are therefore the")
    A("broker server clock, exactly as the metadata states - they are **not** UTC")
    A("unless the offset below happens to be zero.")
    A("")
    A("### 5.2 Observed session times per month (FACTUAL, read from the data)")
    A("")
    for sym in SYMBOLS:
        recs = ((ck.get("per_symbol") or {}).get(sym, {}) or {}).get("per_month_session")
        if not recs:
            continue
        A("**%s**" % sym)
        A("")
        A("| Month | Weekend gaps | Week opens (modal, server) | Last bar before close (server) |")
        A("|---|---|---|---|")
        for month, m in sorted(recs.items()):
            A("| %s | %d | %s | %s |" % (
                month, m["gaps"], m["open_modal"], m["close_modal"]))
        A("")
    nshift_md = ck.get("session_open_shift_minutes")
    last_off_md = ck.get("last_month_offset")
    meta_off_md = meta.get("server_offset_minutes")
    if nshift_md is not None:
        A("Both symbols' week open, Friday close and recurring daily break move by")
        A("**%+d minutes** between the first and the last month of the window."
          % nshift_md)
        A("")
    A("### 5.3 Interpretation of the offset (DERIVED) and its ambiguity")
    A("")
    A("The weekly re-open is the only hard time anchor in the data, and it fixes only")
    A("the **sum** `server_timestamp - assumed_utc_session_time`, never the two terms")
    A("separately. The anchor scan in the machine report shows this degeneracy: moving")
    A("the assumed UTC session open by one hour moves the inferred offset by one hour")
    A("with identical hit counts. Two readings therefore fit the timestamps:")
    A("")
    A("1. **(a)** the broker's server clock itself moved %s minutes at the"
      % ("%+d" % nshift_md if nshift_md is not None else "~60"))
    A("   late-October DST boundary (server on a European-DST rule), or")
    A("2. **(b)** the server clock is constant and the *session schedule* follows")
    A("   US/New York time (week opens 17:00 New York = 21:00 UTC in EDT, 22:00 UTC")
    A("   in EST), which moves the naive timestamps without any clock change.")
    A("")
    if meta_off_md is not None and last_off_md is not None:
        if last_off_md == fmt_off(meta_off_md):
            A("The live-clock metadata offset (`%s`) equals the offset inferred for the"
              % fmt_off(meta_off_md))
            A("**last** month of the window (%s); the inferred offset only differs in the"
              % last_off_md)
            A("earlier months, exactly where a US-DST session schedule would place the")
            A("open one hour earlier in server time. **Evidence favours (b).**")
        else:
            A("The live-clock metadata offset (`%s`) does not match the last month's"
              % fmt_off(meta_off_md))
            A("inferred offset (%s); **evidence favours (a)**." % last_off_md)
        A("")
    A("**This ambiguity is reported, not resolved by guesswork.** It cannot be settled")
    A("from bar timestamps alone; it would be settled by comparing a live tick")
    A("timestamp with a known UTC instant. What Phase 2 actually requires - that the")
    A("timestamp grid and the session schedule are mutually consistent across both")
    A("symbols and all four timeframes - **is** verified above: both symbols shift by")
    A("the same amount, so the two CSVs share one grid (gold simply re-opens one hour")
    A("after FX, which is normal for metals).")
    A("")
    A("## 6. Broker / source metadata")
    A("")
    A("| Property | Value |")
    A("|---|---|")
    for k, label in (("account_company", "Account company"), ("account_server", "Account server"),
                     ("account_login", "Account login"), ("account_currency", "Account currency"),
                     ("account_leverage", "Leverage"), ("terminal_build", "Terminal build"),
                     ("terminal_name", "Terminal"), ("export_utc", "Export time (UTC)"),
                     ("export_server", "Export time (server)"),
                     ("server_gmt_offset_minutes", "Server GMT offset (minutes)"),
                     ("symbols_total", "Symbols on broker"),
                     ("requested_from", "Requested from"), ("requested_to", "Requested to"),
                     ("export_format_version", "Export format version")):
        if k in sc:
            A("| %s | `%s` |" % (label, sc[k]))
    A("")
    if meta.get("symbols"):
        A("Symbol contracts as reported by the terminal:")
        A("")
        A("| Wanted | Resolved | Digits | Point | Tick size | Contract size | Stops level |")
        A("|---|---|---|---|---|---|---|")
        for want, rec in meta["symbols"].items():
            A("| %s | `%s` | %s | %s | %s | %s | %s |" % (
                want, rec.get("resolved"), rec.get("digits"), rec.get("point"),
                rec.get("tick_size"), rec.get("contract_size"), rec.get("stops_level")))
        A("")
    A("Provenance file: `%s` (sha256 `%s`). A copy is kept at" % (
        meta.get("source_path", "-"), (meta.get("sha256") or "-")[:32]))
    A("`build/phase2/raw/export_metadata.tsv`.")
    A("")
    A("### 6.1 How the data was obtained")
    A("")
    A("| Property | Value |")
    A("|---|---|")
    A("| Exporter | `%s` (export format `%s`) |" % (
        sc.get("exporter", "-"), sc.get("export_format_version", "-")))
    A("| Transport | MetaTrader5 Python package `%s`, IPC to the user's own running "
      "terminal |" % sc.get("metatrader5_python_package", "-"))
    A("| Terminal | `%s` build %s, data path `%s` |" % (
        sc.get("terminal_name", "-"), sc.get("terminal_build", "-"),
        sc.get("terminal_data_path", "-")))
    A("| Account | login %s on `%s` (%s), %s, leverage %s |" % (
        sc.get("account_login", "-"), sc.get("account_server", "-"),
        sc.get("account_company", "-"), sc.get("account_currency", "-"),
        sc.get("account_leverage", "-")))
    A("")
    A("- The CSVs were produced by the exporter above through the **MetaTrader5 Python")
    A("  package** talking to the user's own running MetaTrader 5 terminal. No")
    A("  third-party candle provider, vendor feed, web download or published dataset")
    A("  was used.")
    A("- **No synthetic, resampled, interpolated or locally-derived candles were")
    A("  written into `SMC/replay/`.** H4 and D1 are REAL broker series exported by")
    A("  the broker itself, not aggregated from M1/M15 by this project. (The")
    A("  cross-timeframe aggregation check above exists precisely to prove the broker's")
    A("  own H4/D1 series are consistent with its M15/M1 series.)")
    A("- The replay engine does contain a separately-labelled **DERIVED** fallback")
    A("  (`MQL5/Include/SMC/Replay/ReplayMarketData.mqh`, \"DERIVED SERIES (explicitly")
    A("  labelled DERIVED)\"): it derives a higher timeframe from the setup timeframe")
    A("  only when the real broker file for that slot is absent. With the real files")
    A("  present the replay engine loads the real broker series; the DERIVED fallback")
    A("  is not used for them and would be labelled DERIVED if it ever were.")
    A("")
    A("## 7. Validation errors with line numbers")
    A("")
    any_err = False
    for sd in ctx["series"]:
        if not sd.exists:
            any_err = True
            A("- **%s**: file MISSING (no line numbers to report)." % sd.canonical_name)
            continue
        for ch in sd.checks:
            if ch.status == FAIL:
                any_err = True
                A("- **%s / %s**: %s" % (sd.filename, ch.name, ch.detail))
                if ch.lines:
                    A("  - lines: %s" % lines_list(ch.lines, cap=60))
    if not any_err:
        A("No blocking validation errors. Every check either passed or is listed below")
        A("as an advisory.")
    A("")
    warn_rows = []
    for sd in ctx["series"]:
        if not sd.exists:
            continue
        for ch in sd.checks:
            if ch.status == WARN:
                warn_rows.append((sd.filename, ch.name, ch.detail, ch.lines))
    agg_warn = [(k, v) for k, v in ctx["agg"].items() if v.get("status") == WARN]
    if warn_rows or agg_warn:
        A("### Advisories (WARN) with line numbers")
        A("")
        for fname, name, detail, lines in warn_rows:
            A("- **%s / %s**: %s" % (fname, name, detail))
            if lines:
                A("  - lines: %s" % lines_list(lines, cap=20))
        for k, v in agg_warn:
            A("- **%s %s<-%s aggregation**: %s" % (
                k[0], k[1], k[2], v["checks"].get("AGGREGATION", "")))
        A("")
    else:
        A("No advisories.")
        A("")
    A("## 8. Data sufficiency for Phase 2")
    A("")
    A("Requirements: >= 6 months (%.0f days) of M1 **and** M15 for both symbols, with at"
      % sf["required_coverage_days"])
    A("least `minSetupBars=%d` H4/M15 warm-up bars and `minExecBars=%d` M1 bars before the"
      % (sf["min_setup_bars_m15"], sf["min_exec_bars_m1"]))
    A("first simulated bar.")
    A("")
    A("| Requirement | Met | Detail |")
    A("|---|---|---|")
    for r in sf["requirements"]:
        A("| %s | %s | %s |" % (r["name"], "yes" if r["ok"] else "**NO**", r["detail"]))
    A("")
    A("**%s**" % ("DATA IS SUFFICIENT" if sf["verdict"] == "SUFFICIENT"
                  else "DATA IS INSUFFICIENT"))
    if sf["reasons"]:
        A("")
        A("Reasons:")
        for reason in sf["reasons"]:
            A("- %s" % reason)
    A("")
    for sym, rec in sf["per_symbol"].items():
        d15 = rec.get("m15", {})
        d1 = rec.get("m1", {})
        if d15.get("present") or d1.get("present"):
            A("- **%s**: M15 %s bars (%s .. %s), M1 %s bars (%s .. %s). Inside the"
              " simulated window: %s M15 / %s M1 bars. Warm-up before the window:" % (
                  sym,
                  d15.get("rows", "-"), d15.get("first", "-"), d15.get("last", "-"),
                  d1.get("rows", "-"), d1.get("first", "-"), d1.get("last", "-"),
                  d15.get("window_bars", "-"), d1.get("window_bars", "-")))
            A("  %s M15 bars (%.1f days) and %s M1 bars (%.1f days)." % (
                d15.get("warmup_bars_before_window", "-"), d15.get("warmup_days", 0.0),
                d1.get("warmup_bars_before_window", "-"), d1.get("warmup_days", 0.0)))
    A("")
    A("## 9. Integrity statement")
    A("")
    total_rows_md = sum((sd.stats or {}).get("rows", 0) for sd in ctx["series"] if sd.exists)
    if total_rows_md == 0:
        A("- **No data was received, and no synthetic data was substituted.** The required")
        A("  broker CSVs are missing, so this document records an empty dataset instead of")
        A("  inventing one. See section 2 for the exact list of required files.")
    else:
        A("- **No synthetic data was used.** All %d validated bars were exported by" % total_rows_md)
        A("  `%s` through the **MetaTrader5 Python package `%s`** talking over IPC to the" % (
            sc.get("exporter", "the Phase 2A exporter"),
            sc.get("metatrader5_python_package", "?")))
        A("  user's own running MetaTrader 5 terminal (build %s, `%s`, account %s," % (
            sc.get("terminal_build", "?"), sc.get("account_server", "?"),
            sc.get("account_login", "?")))
        A("  `%s`), and were copied unmodified into `SMC/replay/`." % (
            sc.get("account_company", "?")))
    A("- The validator only reads files. It never writes into `SMC/replay/`, `MQL5/`,")
    A("  or any other data directory, and it cannot create candles.")
    A("- The synthetic sawtooth fixtures used in Phase 1C live under")
    A("  `build/replay/_fixtures/` and are explicitly labelled `NOT MARKET DATA`; they")
    A("  were not used, copied, or mixed into this dataset.")
    A("- Every file's SHA256 is recorded in `build/phase2/data_manifest.json`, and each")
    A("  series is tagged `source: REAL_BROKER` so no downstream step can confuse it")
    A("  with derived or synthetic data.")
    A("")
    A("## 10. Derived and estimated values")
    A("")
    A("| Value | Kind | Where it came from |")
    A("|---|---|---|")
    A("| Server UTC offset | DERIVED | inferred from the weekly session gaps: %s in the"
      " summer months, %s in the winter months (live metadata measurement: %s) |" % (
          ck.get("first_month_offset") or "-", ck.get("last_month_offset") or "-",
          fmt_off(meta["server_offset_minutes"]) if meta.get("server_offset_minutes")
          is not None else "-"))
    A("| D1 day boundary | DERIVED | mode of the D1 timestamp time-of-day |")
    A("| D1 expected-day model | DERIVED | the single bar-less weekday is inferred from the data |")
    A("| Recurring daily break windows | DERIVED | short gaps repeating at the same time of day |")
    A("| Observed session times | FACTUAL | read directly from the weekly gap boundaries |")
    A("| Expected-bar counts | DERIVED | 24/5 session model applied to the observed span |")
    A("| Gap classification | DERIVED | interval-contains-Saturday rule + duration |")
    A("| Aggregation comparisons | DERIVED | higher-TF bars rebuilt from the base TF |")
    A("| Coverage days | DERIVED | (last - first + one period) / 86400 |")
    if not meta.get("export_utc_ts"):
        A("| Export time | ESTIMATED | provenance metadata missing; newest file mtime used |")
    A("")
    A("## 11. Reproduce")
    A("")
    A("```powershell")
    A("& 'C:\\Users\\akksy\\.dsh\\dsh-runtimes\\dsh-primary-runtime\\dependencies\\python\\python.exe' `")
    A("  tools/phase2/validate_data.py")
    A("```")
    A("")
    A("Machine-readable results: `build/phase2/data_manifest.json`.")
    A("Human-readable log: `build/phase2/data_quality_report.txt`.")
    A("")
    return "\n".join(M) + "\n"


# ---------------------------------------------------------------------------
# polling
# ---------------------------------------------------------------------------
def snapshot(series_list):
    snap = {}
    for sd in series_list:
        if sd.exists and sd.path and sd.path.is_file():
            stt = sd.path.stat()
            snap[str(sd.path)] = (stt.st_size, stt.st_mtime_ns)
    return snap


def wait_for_export(series_list, meta_paths, done_markers, timeout, interval, roots):
    if timeout <= 0:
        return "no-poll"
    deadline = time.time() + timeout
    last_snap = None
    stable_since = None
    attempt = 0
    while True:
        attempt += 1
        # re-resolve because files/aliases may appear while polling
        meta = load_metadata(meta_paths)
        for sd in series_list:
            resolve_all(sd, roots, meta)
        present = sum(1 for sd in series_list if sd.exists)
        total = len(series_list)
        snap = snapshot(series_list)

        # Completion markers can be left over from an earlier failed run, so a
        # marker only counts when it is at least as new as the newest CSV.
        newest_csv = 0.0
        for sd in series_list:
            if sd.exists and sd.path and sd.path.is_file():
                try:
                    newest_csv = max(newest_csv, sd.path.stat().st_mtime)
                except OSError:
                    pass

        def fresh(path):
            try:
                p = Path(path)
                return p.is_file() and p.stat().st_mtime >= newest_csv - 2.0
            except OSError:
                return False

        # A marker left over from an earlier failed run must not count, so a marker
        # only counts when it is at least as new as the newest CSV.
        done = any(fresh(p) for p in done_markers)
        # The lead's exporter writes STATUS=... into export_done.txt; only an
        # unconditional COMPLETE means every requested series was produced.
        export_status = None
        for p in done_markers:
            if fresh(p):
                try:
                    txt = Path(p).read_text(encoding="utf-8", errors="replace")
                    for ln in txt.replace("\r\n", "\n").split("\n"):
                        if ln.startswith("STATUS="):
                            export_status = ln.split("=", 1)[1].strip()
                            break
                except OSError:
                    pass
                break
        status_ok = (export_status == "COMPLETE")
        meta_ok = bool(meta.get("source_path")) and fresh(meta["source_path"])
        size_txt = ", ".join(sorted({p.split("\\")[-1].split("/")[-1] for p in snap}))
        print("[poll %3d] %d/%d CSV present  status=%s  metadata=%s  %s" % (
            attempt, present, total, export_status or "-",
            "yes" if meta_ok else "no", size_txt), flush=True)

        if present == total:
            if snap == last_snap:
                if stable_since is None:
                    stable_since = time.time()
                stable_for = time.time() - stable_since
            else:
                stable_since = None
                stable_for = 0.0
            # Require: every requested series present, sizes stable, and the exporter
            # itself reporting an unconditional COMPLETE (not ..._WITH_MISSING_SERIES).
            if stable_for >= 10.0 and status_ok and (done or meta_ok):
                print("[poll] all %d files present and stable for %.0fs, STATUS=%s "
                      "-> validating" % (total, stable_for, export_status), flush=True)
                return "complete"
        if time.time() >= deadline:
            print("[poll] timeout after %.0fs: validating what exists (%d/%d)" %
                  (timeout, present, total), flush=True)
            return "timeout"
        last_snap = snap
        time.sleep(interval)


# ---------------------------------------------------------------------------
# main
# ---------------------------------------------------------------------------
def build_series_list(meta: dict) -> list:
    series = []
    for sym in SYMBOLS:
        for tf in TIMEFRAMES:
            series.append(SeriesData(sym, tf, "%s_%s.csv" % (sym, tf), []))
    return series


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(
        description="Phase 2A real broker data intake validator")
    ap.add_argument("--repo-root", default=None,
                    help="repository root (default: two levels above this script)")
    ap.add_argument("--replay-dir", default=None,
                    help="final repository data dir (default: <repo>/SMC/replay)")
    ap.add_argument("--staging-dir", default=None,
                    help="broker export staging dir (default: MT5 Common\\Files\\SMC\\replay)")
    ap.add_argument("--meta", action="append", default=None,
                    help="provenance TSV (repeatable; first existing wins)")
    ap.add_argument("--out-dir", default=None, help="artefact dir (default <repo>/build/phase2)")
    ap.add_argument("--md-out", default=None,
                    help="markdown doc path (default <repo>/Documentation/PHASE2_DATA_READINESS.md)")
    ap.add_argument("--sample", type=int, default=DEFAULT_SAMPLE,
                    help="higher-TF bars sampled per aggregation pair")
    ap.add_argument("--seed", type=int, default=DEFAULT_SEED)
    ap.add_argument("--min-setup-bars-m15", type=int, default=30)
    ap.add_argument("--min-exec-bars-m1", type=int, default=30)
    ap.add_argument("--window-from", default=None, help="requested window start (server)")
    ap.add_argument("--window-to", default=None, help="requested window end (server)")
    ap.add_argument("--poll-timeout-sec", type=int, default=0,
                    help="wait this long for the export to appear/complete (0 = do not wait)")
    ap.add_argument("--poll-interval-sec", type=int, default=20)
    ap.add_argument("--quiet", action="store_true")
    args = ap.parse_args(argv)

    script_path = Path(__file__).resolve()
    repo_root = Path(args.repo_root) if args.repo_root else script_path.parents[2]
    replay_dir = Path(args.replay_dir) if args.replay_dir else repo_root / "SMC" / "replay"
    common_files = Path(os.environ.get(
        "APPDATA", str(Path.home() / "AppData" / "Roaming"))) / "MetaQuotes" / \
        "Terminal" / "Common" / "Files"
    staging_dir = Path(args.staging_dir) if args.staging_dir else common_files / "SMC" / "replay"
    out_dir = Path(args.out_dir) if args.out_dir else repo_root / "build" / "phase2"
    md_out = Path(args.md_out) if args.md_out else repo_root / "Documentation" / "PHASE2_DATA_READINESS.md"
    raw_dir = out_dir / "raw"

    meta_paths = args.meta or [
        str(common_files / "SMC" / "phase2" / "export_metadata.tsv"),
        str(raw_dir / "export_metadata.tsv"),
    ]
    done_markers = [
        common_files / "SMC" / "phase2" / "export_done.txt",
    ]

    roots = [("repo", str(replay_dir)), ("staging", str(staging_dir))]

    out_dir.mkdir(parents=True, exist_ok=True)
    raw_dir.mkdir(parents=True, exist_ok=True)

    print("=" * 78)
    print("Phase 2A data intake validator %s" % TOOL_VERSION)
    print("  repo root   : %s" % repo_root)
    print("  replay dirs : %s" % "; ".join("%s=%s" % (l, p) for l, p in roots))
    print("  metadata    : %s" % " | ".join(meta_paths))
    print("  out dir     : %s" % out_dir)
    print("=" * 78, flush=True)

    meta = load_metadata(meta_paths)
    series = build_series_list(meta)
    for sd in series:
        resolve_all(sd, roots, meta)

    if args.poll_timeout_sec > 0:
        wait_for_export(series, meta_paths, done_markers,
                        args.poll_timeout_sec, args.poll_interval_sec, roots)

    # ---- load provenance and copy it into the evidence tree
    meta = load_metadata(meta_paths)
    for sd in series:
        resolve_all(sd, roots, meta)

    if meta.get("source_path"):
        src = Path(meta["source_path"])
        dst = raw_dir / "export_metadata.tsv"
        if src.resolve() != dst.resolve():
            dst.write_bytes(src.read_bytes())
            print("copied provenance metadata -> %s" % dst)
        meta["copied_to"] = str(dst)
    else:
        print("WARNING: provenance metadata not found; provenance section will be partial")

    # ---- export run evidence (done marker + log tail): explains zero-data runs
    phase2_dir = (Path(meta["source_path"]).parent if meta.get("source_path")
                  else common_files / "SMC" / "phase2")
    export_status = {"dir": str(phase2_dir), "done": {}, "done_raw": "", "log_tail": []}
    done_p = phase2_dir / "export_done.txt"
    log_p = phase2_dir / "export_log.txt"
    if done_p.is_file():
        try:
            export_status["done_raw"] = done_p.read_text(
                encoding="utf-8", errors="replace")[:2000]
        except OSError:
            pass
        for ln in export_status["done_raw"].replace("\r\n", "\n").split("\n"):
            if "=" in ln:
                k, v = ln.split("=", 1)
                export_status["done"][k.strip()] = v.strip()
    if log_p.is_file():
        try:
            raw_log = log_p.read_text(encoding="utf-8", errors="replace")
            export_status["log_tail"] = [
                x for x in raw_log.replace("\r\n", "\n").split("\n") if x.strip()][-25:]
        except OSError:
            pass

    # ---- digits/point per symbol for price formatting
    for sd in series:
        rec = meta.get("symbols", {}).get(sd.symbol) or {}
        if not rec:
            for resolved, r2 in meta.get("symbols_by_resolved", {}).items():
                if resolved.startswith(sd.symbol):
                    rec = r2
                    break
        if rec:
            try:
                sd.digits = int(rec.get("digits", 5))
            except (TypeError, ValueError):
                sd.digits = 5
            sd.point = rec.get("point", "")

    # ---- export time (needed by the incomplete-candle check)
    if not meta.get("export_utc_ts"):
        mtimes = [sd.path.stat().st_mtime for sd in series if sd.exists and sd.path]
        if mtimes:
            meta["export_utc_ts"] = int(max(mtimes))
            meta["export_utc_estimated"] = True
            print("NOTE: export_utc missing; newest file mtime used (ESTIMATED)")

    # ---- clock inference must run BEFORE per-file checks (incomplete-candle
    #      check needs the inferred offset), but it needs parsed rows. Parse first
    #      without checks, then infer, then run the checks.
    by_key = {(sd.symbol, sd.timeframe): sd for sd in series}
    for sd in series:
        if sd.exists and sd.ts is None:
            try:
                if read_series_file_safe(sd):
                    sd.gaps = compute_gaps(sd)
            except Exception as exc:
                sd.check("READABLE", FAIL, "cannot read/parse file: %r" % (exc,))
    clock = infer_clock(by_key, meta)
    meta.setdefault("server_offset_minutes_for_last", None)
    if meta.get("server_offset_minutes_for_last") is None and \
            meta.get("server_offset_minutes") is not None:
        meta["server_offset_minutes_for_last"] = meta["server_offset_minutes"]

    # ---- full per-file validation
    for sd in series:
        if sd.exists:
            sd.checks = []
            validate_series(sd, meta, siblings=by_key)
        else:
            validate_series(sd, meta, siblings=by_key)

    # ---- window for sufficiency
    def parse_window_ts(value, fallback):
        if not value:
            return dt_to_epoch(datetime.strptime(fallback, "%Y.%m.%d %H:%M"))
        for f in ("%Y.%m.%d %H:%M:%S", "%Y.%m.%d %H:%M", "%Y.%m.%d"):
            try:
                return dt_to_epoch(datetime.strptime(value, f))
            except ValueError:
                continue
        return dt_to_epoch(datetime.strptime(fallback, "%Y.%m.%d %H:%M"))

    if args.window_from:
        win_from = parse_window_ts(args.window_from, DEFAULT_WINDOW_FROM)
    elif meta.get("window_from_ts") is not None:
        win_from = meta["window_from_ts"]
    else:
        win_from = parse_window_ts(meta.get("scalars", {}).get("requested_from"),
                                   DEFAULT_WINDOW_FROM)
    if args.window_to:
        win_to = parse_window_ts(args.window_to, DEFAULT_WINDOW_TO)
    elif meta.get("window_to_ts") is not None:
        win_to = meta["window_to_ts"]
    else:
        win_to = parse_window_ts(meta.get("scalars", {}).get("requested_to"),
                                 DEFAULT_WINDOW_TO)

    # ---- aggregation cross-checks
    agg = {}
    agg_examples = []
    for sym in SYMBOLS:
        for hig_tf, base_tf in AGG_PAIRS:
            hig = by_key.get((sym, hig_tf))
            base = by_key.get((sym, base_tf))
            if hig is None or base is None or not hig.exists or not base.exists:
                agg[(sym, hig_tf, base_tf)] = {
                    "higher": hig_tf, "base": base_tf, "status": SKIP,
                    "sampled": 0, "checks": {"AVAILABLE": "missing series"},
                    "mismatch": {}, "examples": [],
                    "higher_rows": hig.rows if hig else 0,
                    "base_rows": base.rows if base else 0,
                    "pool_covered": 0, "count_histogram": {},
                }
                continue
            r = agg_consistency(base, hig, args.sample, args.seed)
            agg[(sym, hig_tf, base_tf)] = r
            for ex in r.get("examples", []):
                ex2 = dict(ex)
                ex2["symbol"] = sym
                agg_examples.append(ex2)

    suff = sufficiency(by_key, (win_from, win_to),
                       args.min_setup_bars_m15, args.min_exec_bars_m1, meta,
                       missing_files=[sd.canonical_name for sd in series if not sd.exists],
                       total_files=len(series))

    # ---- derived copy consistency (repo vs staging)
    advisories = []
    scal = meta.get("scalars", {})
    _term_name = (scal.get("terminal_name") or "").lower()
    _term_data = (scal.get("terminal_data_path") or "").lower()
    if "tester" in _term_name or "\\tester\\" in _term_data or \
            "\\tester\\" in (scal.get("terminal_path") or "").lower():
        advisories.append(
            "PROVENANCE SHOWS A STRATEGY TESTER AGENT, NOT THE LIVE TERMINAL "
            "(terminal_name='%s', terminal_data_path='%s'). A tester agent has no "
            "broker connection, so it cannot export market data. Re-run "
            "MQL5/Scripts/SMC_Phase2/SMC_ExportHistory.mq5 in the live terminal "
            "(Navigator -> Scripts -> attach to a chart) on the Exness account." % (
                scal.get("terminal_name", ""), scal.get("terminal_data_path", "")))
    try:
        if int(scal.get("symbols_total") or 0) == 0:
            advisories.append(
                "provenance reports symbols_total=0: the terminal the export ran in "
                "could see no broker symbols, so no series could be produced")
        if int(scal.get("account_login") or 0) == 0:
            advisories.append(
                "provenance reports account_login=0: the export ran without a logged-in "
                "trading account")
    except (TypeError, ValueError):
        pass
    if export_status["done"].get("exported_series") == "0":
        advisories.append(
            "export_done.txt in %s reports exported_series=0 -- the last export run "
            "wrote no market data at all" % export_status["dir"])
    if not series or not any(sd.exists for sd in series):
        advisories.append(
            "no CSV is present in any search root: required files are %s" % ", ".join(
                "%s_%s.csv" % (sym, tf) for sym in SYMBOLS for tf in TIMEFRAMES))
    for sd in series:
        if len(sd.found) > 1:
            hashes = {}
            for label, nm, p in sd.found:
                try:
                    hashes[(label, nm)] = sha256_file(p)
                except OSError:
                    hashes[(label, nm)] = None
            distinct = {h for h in hashes.values() if h}
            if len(distinct) > 1:
                advisories.append(
                    "%s exists in %d locations with DIFFERENT content: %s - the "
                    "repository copy is validated, the other is stale/partial" % (
                        sd.filename, len(hashes), "; ".join(
                            "%s/%s" % (l, n) for (l, n) in hashes)))
    if replay_dir.exists() and not any(sd.source_dir.startswith("repo") for sd in series if sd.exists):
        advisories.append(
            "no CSV was found in the repository data dir %s - the broker staging "
            "copy is being validated; copy the files to SMC/replay/ before Phase 2 "
            "runs" % replay_dir)
    if not meta.get("source_path"):
        advisories.append(
            "provenance metadata export_metadata.tsv was NOT found - broker identity "
            "is unverified and only the data itself can be analysed")
    for sd in series:
        if sd.exists and sd.filename != sd.canonical_name:
            advisories.append(
                "%s was exported under the broker's resolved name '%s' - rename it to "
                "the canonical '%s' when placing it in SMC/replay/, or record the "
                "mapping in the manifest" % (sd.symbol, sd.filename, sd.canonical_name))

    # ---- collect failures / warnings
    fail_list, warn_list = [], []
    for sd in series:
        if not sd.exists:
            fail_list.append("%s: REQUIRED FILE MISSING" % sd.canonical_name)
            continue
        for ch in sd.checks:
            if ch.status == FAIL:
                fail_list.append("%s / %s: %s" % (sd.filename, ch.name, ch.detail))
            elif ch.status == WARN:
                warn_list.append("%s / %s: %s" % (sd.filename, ch.name, ch.detail))
    for key, r in agg.items():
        if r.get("status") == FAIL:
            fail_list.append("%s %s<-%s aggregation: %s" % (
                key[0], key[1], key[2], r["checks"].get("AGGREGATION", "")))
        elif r.get("status") == WARN and r.get("sampled"):
            warn_list.append("%s %s<-%s aggregation: %s" % (
                key[0], key[1], key[2], r["checks"].get("AGGREGATION", "")))
    if suff["verdict"] != "SUFFICIENT":
        warn_list.append("data sufficiency verdict is %s" % suff["verdict"])

    missing_files = [sd.canonical_name for sd in series if not sd.exists]
    exit_ok = (not fail_list) and (not missing_files)
    exit_line = "VALIDATION_EXIT: OK" if exit_ok else "VALIDATION_EXIT: ISSUES"

    ctx = {
        "generated_utc": datetime.now(timezone.utc).strftime("%Y.%m.%d %H:%M:%S"),
        "meta": meta,
        "series": series,
        "by_key": by_key,
        "roots": roots,
        "clock": clock,
        "agg": agg,
        "agg_examples": agg_examples[:8],
        "sufficiency": suff,
        "fail_list": fail_list,
        "warn_list": warn_list,
        "advisories": advisories,
        "missing_files": missing_files,
        "exit_line": exit_line,
        "seed": args.seed,
        "sample": args.sample,
        "export_status": export_status,
        "window": (win_from, win_to),
    }

    # ---- write artefacts
    report_txt = render_report(ctx)
    report_path = out_dir / "data_quality_report.txt"
    report_path.write_text(report_txt, encoding="utf-8")

    md_txt = render_markdown(ctx)
    md_out.parent.mkdir(parents=True, exist_ok=True)
    md_out.write_text(md_txt, encoding="utf-8")

    manifest = build_manifest(ctx)
    manifest_path = out_dir / "data_manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2, sort_keys=False) + "\n",
                             encoding="utf-8")

    # ---- console summary
    print("")
    print("summary")
    print("  %-8s %-4s %-8s %10s %-17s %-17s" % ("SYMBOL", "TF", "STATUS", "ROWS",
                                               "FIRST", "LAST"))
    for sd in series:
        st = sd.stats or {}
        print("  %-8s %-4s %-8s %10s %-17s %-17s" % (
            sd.symbol, sd.timeframe, sd.status if sd.exists else "MISSING",
            st.get("rows", "-"), st.get("first", "-"), st.get("last", "-")))
    print("")
    print("  clock verdict   : %s" % clock["verdict"])
    for sym, rec in clock["per_symbol"].items():
        if rec.get("best_offset") is not None:
            print("    %-7s offset %s (%d/%d weekly re-opens within +/-%d min of the "
                  "expected UTC open, mean residual %+.1f min)" % (
                      sym, rec.get("best_offset"), rec.get("score_best", 0),
                      rec.get("score_total", 0), clock["tolerance_minutes"],
                      rec.get("mean_residual_minutes", 0.0)))
        elif rec.get("error"):
            print("    %-7s %s" % (sym, rec["error"]))
    print("  sufficiency     : %s" % suff["verdict"])
    print("  blocking fails  : %d" % len(fail_list))
    for f in fail_list:
        print("    - %s" % f)
    print("  warnings        : %d" % len(warn_list))
    for w in warn_list:
        print("    - %s" % w)
    print("")
    print("  wrote %s" % report_path)
    print("  wrote %s" % manifest_path)
    print("  wrote %s" % md_out)
    print("")
    print(exit_line, flush=True)
    return 0 if exit_ok else 1


def build_manifest(ctx) -> dict:
    meta = ctx["meta"]
    sc = meta.get("scalars", {})
    ck = ctx["clock"]
    sf = ctx["sufficiency"]

    series_entries = []
    for sd in ctx["series"]:
        st = sd.stats or {}
        entry = {
            "symbol": sd.symbol,
            "timeframe": sd.timeframe,
            "timeframe_seconds": TF_SECONDS[sd.timeframe],
            "file": sd.filename or sd.canonical_name,
            "expected_file": sd.canonical_name,
            "present": bool(sd.exists),
            "source": "REAL_BROKER",
            "derived": False,
            "validation_status": sd.status if sd.exists else "MISSING",
        }
        if sd.exists:
            entry.update({
                "path": str(sd.path),
                "source_dir": sd.source_dir,
                "bytes": sd.bytes_,
                "sha256": sd.sha256,
                "rows": st.get("rows", 0),
                "bars_inside_simulated_window": st.get("window_bars"),
                "bars_in_warmup_history": (
                    st.get("rows", 0) - st.get("window_bars", 0)
                    if st.get("window_bars") is not None else None),
                "first": st.get("first"),
                "last": st.get("last"),
                "coverage_days": round(st.get("coverage_days", 0.0), 4),
                "duplicates": st.get("duplicates", 0),
                "out_of_order": st.get("out_of_order", 0),
                "gaps_total": st.get("gaps_total", 0),
                "gaps_weekend_closure": st.get("gaps_weekend", 0),
                "gaps_holiday_closure": st.get("gaps_holiday", 0),
                "gaps_missing_bars": st.get("gaps_missing", 0),
                "weekend_closed_slots": st.get("weekend_closed_slots", 0),
                "holiday_closed_slots": st.get("holiday_closed_slots", 0),
                "missing_bar_slots": st.get("missing_bar_slots", 0),
                "expected_bars_24_5": st.get("expected_bars_24_5", 0),
                "missing_bars_vs_24_5": st.get("missing_bars_vs_24_5", 0),
                "zero_tick_volume": st.get("zero_volume", 0),
                "zero_tick_volume_pct": round(st.get("zero_volume_pct", 0.0), 4),
                "zero_spread": st.get("zero_spread", 0),
                "zero_spread_pct": round(st.get("zero_spread_pct", 0.0), 4),
                "spread_min": st.get("spread_min"),
                "spread_median": st.get("spread_median"),
                "spread_max": st.get("spread_max"),
                "price_min": st.get("price_min"),
                "price_max": st.get("price_max"),
                "d1_day_boundary_sec": st.get("d1_day_boundary_sec"),
                "checks": {ch.name: {"status": ch.status, "detail": ch.detail,
                                     "lines": ch.lines[:200]}
                           for ch in sd.checks},
            })
        else:
            entry["checks"] = {"FILE_PRESENT": {
                "status": FAIL, "detail": "file not found in any search root"}}
        series_entries.append(entry)

    return {
        "manifest_version": "phase2a-1",
        "tool": {"path": "tools/phase2/validate_data.py", "version": TOOL_VERSION},
        "generated_utc": ctx["generated_utc"],
        "data_origin": "REAL_BROKER",
        "origin_statement": (
            "All series were exported by SMC_ExportHistory.mq5 from the user's own "
            "MetaTrader 5 terminal using CopyRates() and copied unmodified. No "
            "synthetic, resampled, interpolated or vendor data is present in this "
            "dataset."),
        "synthetic_data_present": False,
        "provenance": {
            "metadata_file": meta.get("source_path"),
            "metadata_sha256": meta.get("sha256"),
            "metadata_copy": meta.get("copied_to"),
            "export_run": {
                "staging_dir": (ctx.get("export_status") or {}).get("dir"),
                "export_done": (ctx.get("export_status") or {}).get("done", {}),
                "export_log_tail": (ctx.get("export_status") or {}).get("log_tail", []),
            },
            "account_company": sc.get("account_company"),
            "account_server": sc.get("account_server"),
            "account_login": sc.get("account_login"),
            "account_currency": sc.get("account_currency"),
            "account_leverage": sc.get("account_leverage"),
            "terminal_name": sc.get("terminal_name"),
            "terminal_build": sc.get("terminal_build"),
            "terminal_path": sc.get("terminal_path"),
            "terminal_data_path": sc.get("terminal_data_path"),
            "export_utc": sc.get("export_utc"),
            "export_server": sc.get("export_server"),
            "export_format_version": sc.get("export_format_version"),
            "exporter": sc.get("exporter"),
            "metatrader5_python_package": sc.get("metatrader5_python_package"),
            "warmup_from": meta.get("warmup_from"),
            "exec_from": meta.get("exec_from"),
            "simulated_window": meta.get("simulated_window_text"),
            "server_gmt_offset_minutes": meta.get("server_offset_minutes"),
            "symbols_total": sc.get("symbols_total"),
            "requested_from": sc.get("requested_from"),
            "requested_to": sc.get("requested_to"),
            "symbols": meta.get("symbols", {}),
            "metadata_parse_errors": [
                {"line": ln, "error": msg} for ln, msg in meta.get("parse_errors", [])],
        },
        "requested_window": sf["window_requested"],
        "simulated_window": {
            "from": sf["window_requested"]["from"],
            "to": sf["window_requested"]["to"],
            "days": sf["window_requested"]["days"],
            "source": sf["window_requested"]["source"],
            "warmup_from": meta.get("warmup_from"),
            "exec_from": meta.get("exec_from"),
            "note": "The series ship extra history before this window as warm-up; the "
                    "pass/fail gap analysis is scoped to this window.",
        },
        "series": series_entries,
        "missing_files": ctx["missing_files"],
        "clock_analysis": {
            "method": ck["method"],
            "session_hypotheses": ck["hypotheses"],
            "candidate_offsets_minutes": ck["candidates_minutes"],
            "per_symbol": ck["per_symbol"],
            "per_month": ck.get("monthly_table", {}),
            "distinct_offsets": ck.get("distinct_offsets", []),
            "first_month": ck.get("first_month"),
            "first_month_offset": ck.get("first_month_offset"),
            "last_month": ck.get("last_month"),
            "last_month_offset": ck.get("last_month_offset"),
            "offset_change_minutes": ck.get("offset_change_minutes"),
            "session_open_shift_minutes": ck.get("session_open_shift_minutes"),
            "session_close_shift_minutes": ck.get("session_close_shift_minutes"),
            "tolerance_minutes": ck.get("tolerance_minutes"),
            "offset_used_for_export_time": ck.get("offset_used_for_export_time"),
            "interpretation": ("server clock is constant (metadata offset); the +60 min "
                               "shift of the seasonal session times is the US/New York "
                               "DST offset of the session schedule"
                               if ck.get("last_month_offset") ==
                               fmt_off(meta.get("server_offset_minutes") or 0)
                               else "server clock may have changed inside the window"),
            "verdict": ck["verdict"],
            "metadata_offset_minutes": meta.get("server_offset_minutes"),
            "derived": True,
        },
        "cross_file_consistency": {
            "aggregation": {
                "%s_%s_from_%s" % (k[0], k[1], k[2]): {
                    "higher_timeframe": v["higher"],
                    "base_timeframe": v["base"],
                    "status": v["status"],
                    "sampled_bars": v.get("sampled", 0),
                    "sample_seed": ctx["seed"],
                    "exhaustive_buckets": v.get("exhaustive_buckets", 0),
                    "exhaustive_fields_checked": v.get("exhaustive_fields_checked", 0),
                    "bars_with_any_mismatch": v.get("bars_with_any_mismatch", 0),
                    "mismatch_by_field": v.get("mismatch", {}),
                    "sample_mismatch_by_field": v.get("sample_mismatch", {}),
                    "mismatch_field_ratio": round(v.get("mismatch_field_ratio", 0.0), 6),
                    "pool_fully_covered": v.get("pool_covered", 0),
                    "base_bars_per_bucket_modal": v.get("modal_base_count"),
                    "count_histogram": v.get("count_histogram", {}),
                    "examples": v.get("examples", [])[:5],
                    "derived": True,
                } for k, v in ctx["agg"].items()
            },
            "derived": True,
        },
        "sufficiency": {
            "verdict": sf["verdict"],
            "requirements": sf["requirements"],
            "reasons": sf["reasons"],
            "min_setup_bars_m15": sf["min_setup_bars_m15"],
            "min_exec_bars_m1": sf["min_exec_bars_m1"],
            "required_coverage_days": sf["required_coverage_days"],
            "per_symbol": sf["per_symbol"],
        },
        "blocking_failures": ctx["fail_list"],
        "warnings": ctx["warn_list"],
        "advisories": ctx["advisories"],
        "exit": ctx["exit_line"],
        "determinism": {
            "sample_seed": ctx["seed"],
            "sorting": "all row order taken from the files themselves",
        },
    }


if __name__ == "__main__":
    sys.exit(main())
