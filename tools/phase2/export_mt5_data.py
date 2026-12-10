#!/usr/bin/env python
"""Phase 2A - export REAL broker history from the user's running MetaTrader 5
terminal into the replay CSV contract.

Provenance rules (enforced here, not assumed):
  * Every bar comes from the connected broker through the MetaTrader5 IPC
    bridge (`copy_rates_range`). Nothing is generated, interpolated or
    downloaded from any third party.
  * The exact broker symbol names are resolved from the terminal's own symbol
    list and recorded verbatim, so a suffix (e.g. XAUUSDm) can never be
    silently substituted.
  * Contract metadata (digits, point, tick size/value, contract size, spread,
    volumes, swaps, path, description) is read from the terminal and stored in
    the manifest.
  * The broker server clock offset is measured from a live tick timestamp and
    recorded; the CSV timestamps keep the terminal's server-clock labels.

Output:
  <repo>/SMC/replay/<SYMBOL>_<TF>.csv       (primary deliverable)
  <Common>/SMC/replay/<SYMBOL>_<TF>.csv     (staging for the in-terminal replay)
  <Common>/SMC/phase2/export_metadata.tsv   (provenance, key<TAB>value)

CLI:
  python tools/phase2/export_mt5_data.py [--from 2026.06.10] [--to 2026.12.10]
                                         [--symbols XAUUSD,EURUSD]
"""

import argparse
import datetime as dt
import hashlib
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, os.path.join(HERE, "pylibs"))

try:
    import MetaTrader5 as mt5
except Exception as exc:  # pragma: no cover - environment failure
    sys.stderr.write("FATAL: cannot import MetaTrader5: %s\n" % exc)
    raise SystemExit(2)

TF_MAP = {
    "M1": mt5.TIMEFRAME_M1,
    "M15": mt5.TIMEFRAME_M15,
    "H4": mt5.TIMEFRAME_H4,
    "D1": mt5.TIMEFRAME_D1,
}
TF_SECONDS = {"M1": 60, "M15": 900, "H4": 14400, "D1": 86400}


def common_files_dir():
    appdata = os.environ.get("APPDATA", "")
    return os.path.join(appdata, "MetaQuotes", "Terminal", "Common", "Files")


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def ensure_dirs(paths):
    for p in paths:
        os.makedirs(p, exist_ok=True)


def resolve_symbol(wanted):
    """Exact match first, then the shortest broker name starting with it."""
    info = mt5.symbol_info(wanted)
    if info is not None:
        return wanted, [wanted]
    matches = []
    for sym in mt5.symbols_get() or []:
        name = sym.name
        if name.upper().startswith(wanted.upper()) or wanted.upper() in name.upper():
            matches.append(name)
    matches.sort(key=lambda s: (len(s), s))
    if not matches:
        return "", []
    return matches[0], matches


def pick_candidates():
    out = []
    for sym in mt5.symbols_get() or []:
        name = sym.name
        up = name.upper()
        if up.startswith("XAU") or up.startswith("EURUSD") or up.startswith("GOLD"):
            out.append(name)
    return sorted(out)


def server_offset_minutes(symbol):
    """Measure the broker server clock offset from a live tick."""
    tick = mt5.symbol_info_tick(symbol)
    if tick is None or not tick.time:
        return None
    now = time.time()
    off = (float(tick.time) - now) / 60.0
    return int(round(off / 15.0) * 15)  # ticks can be a few seconds old


def fmt_time(epoch):
    return dt.datetime.utcfromtimestamp(float(epoch)).strftime("%Y.%m.%d %H:%M")


def _month_chunks(start, end):
    cur = dt.datetime(start.year, start.month, 1, tzinfo=start.tzinfo)
    while cur < end:
        nxt = dt.datetime(cur.year + (1 if cur.month == 12 else 0),
                          1 if cur.month == 12 else cur.month + 1, 1,
                          tzinfo=start.tzinfo)
        yield max(cur, start), min(nxt, end)
        cur = nxt


def fetch_rates(symbol, tf_name, start, end, digits, meta, log):
    """Fetch [start, end) server-clock bars, month by month.

    The MetaTrader5 Python bridge returns bar timestamps as epoch seconds that
    decode (via UTC) to the terminal's SERVER-CLOCK bar-open label. The request
    window is therefore widened and the result is trimmed in LABEL space, so a
    UTC-vs-server interpretation difference can never silently shift the window.

    Fetching is chunked because a single multi-month request exceeds the
    terminal's internal request size for M1. Each chunk is retried until its
    bar count stops growing (the terminal downloads history asynchronously).
    """
    tf = TF_MAP[tf_name]
    period = TF_SECONDS[tf_name]
    label_from = start.strftime("%Y.%m.%d %H:%M")
    label_to = end.strftime("%Y.%m.%d %H:%M")
    req_start = start - dt.timedelta(days=3)
    req_end = end + dt.timedelta(days=3)

    merged = {}
    for cs, ce in _month_chunks(req_start, req_end):
        expected = int((ce - cs).total_seconds() / period * (5.0 / 7.0) * 0.85)
        best = None
        best_n = 0
        for attempt in range(12):
            rates = mt5.copy_rates_range(symbol, tf, cs, ce)
            n = 0 if rates is None else len(rates)
            if n > best_n:
                best_n = n
                best = rates
            if n > 0 and n >= expected:
                break
            time.sleep(1.0 + 0.5 * attempt)
        if best is None or best_n == 0:
            log.append("    chunk %s %s %s..%s EMPTY"
                       % (symbol, tf_name, cs.strftime("%Y.%m.%d"),
                          ce.strftime("%Y.%m.%d")))
            continue
        log.append("    chunk %s %s %s..%s n=%d expected>=%d"
                   % (symbol, tf_name, cs.strftime("%Y.%m.%d"),
                      ce.strftime("%Y.%m.%d"), best_n, expected))
        for r in best:
            merged[int(r["time"])] = r

    if not merged:
        return None
    rows = []
    for t in sorted(merged):
        label = fmt_time(t)
        if label < label_from or label >= label_to:
            continue
        r = merged[t]
        rows.append((float(t), float(r["open"]), float(r["high"]), float(r["low"]),
                     float(r["close"]), int(r["tick_volume"]), int(r["spread"])))
    return rows


def write_csv(path, rows, digits):
    with open(path, "w", encoding="ascii", newline="") as fh:
        fh.write("time,open,high,low,close,tick_volume,spread\r\n")
        for t, o, h, l, c, tv, sp in rows:
            fh.write("%s,%.*f,%.*f,%.*f,%.*f,%d,%d\r\n"
                     % (fmt_time(t), digits, o, digits, h, digits, l,
                        digits, c, tv, sp))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--from", dest="date_from", default="2026.06.10")
    ap.add_argument("--to", dest="date_to", default="2026.12.10")
    ap.add_argument("--symbols", default="XAUUSD,EURUSD")
    ap.add_argument("--terminal", default=r"C:\Program Files\MetaTrader 5\terminal64.exe")
    ap.add_argument("--repo-dir", dest="repo_dir", default="SMC/replay",
                    help="repository CSV folder (use SMC/replay_oos for a frozen holdout)")
    ap.add_argument("--stage-dir", dest="stage_dir", default="",
                    help="Common/Files staging subfolder (default SMC/replay)")
    ap.add_argument("--warmup-from", dest="warmup_from", default="2025.06.10",
                    help="start of the warm-up history for M15/H4/D1 (the replay window itself starts at --from)")
    ap.add_argument("--exec-from", dest="exec_from", default="",
                    help="start of the M1 series (default: --from minus 45 days)")
    args = ap.parse_args()

    common = common_files_dir()
    repo_replay = os.path.join(REPO, *args.repo_dir.replace("\\", "/").split("/"))
    stage_rel = args.stage_dir if args.stage_dir else "SMC/replay"
    stage_replay = os.path.join(common, *stage_rel.replace("\\", "/").split("/"))
    phase2_dir = os.path.join(common, "SMC", "phase2")
    ensure_dirs([repo_replay, stage_replay, phase2_dir])

    log = []
    meta = []          # (key, value) rows for the TSV
    series_rows = []   # per-series metadata dicts

    def say(msg):
        log.append(msg)
        print(msg)

    if not mt5.initialize(path=args.terminal):
        sys.stderr.write("FATAL: mt5.initialize failed: %s\n" % mt5.last_error())
        return 2

    term = mt5.terminal_info()
    acct = mt5.account_info()
    say("# SMC Phase 2A export via MetaTrader5 IPC")
    say("# terminal build=%s name=%s company=%s" % (
        getattr(term, "build", "?"), getattr(term, "name", "?"),
        getattr(term, "company", "?")))
    if acct is not None:
        say("# account login=%s server=%s company=%s currency=%s leverage=%s"
            % (acct.login, acct.server, acct.company, acct.currency, acct.leverage))

    meta.append(("export_format_version", "phase2a-2-mt5ipc"))
    meta.append(("export_utc", dt.datetime.utcnow().strftime("%Y.%m.%d %H:%M:%S")))
    meta.append(("exporter", "tools/phase2/export_mt5_data.py"))
    meta.append(("metatrader5_python_package", getattr(mt5, "__version__", "?")))
    meta.append(("terminal_build", str(getattr(term, "build", ""))))
    meta.append(("terminal_name", str(getattr(term, "name", ""))))
    meta.append(("terminal_company", str(getattr(term, "company", ""))))
    meta.append(("terminal_path", str(getattr(term, "path", ""))))
    meta.append(("terminal_data_path", str(getattr(term, "data_path", ""))))
    meta.append(("account_login", str(getattr(acct, "login", ""))))
    meta.append(("account_server", str(getattr(acct, "server", ""))))
    meta.append(("account_company", str(getattr(acct, "company", ""))))
    meta.append(("account_currency", str(getattr(acct, "currency", ""))))
    meta.append(("account_leverage", str(getattr(acct, "leverage", ""))))
    meta.append(("account_trade_mode", str(getattr(acct, "trade_mode", ""))))
    meta.append(("account_type_demo", str(getattr(acct, "trade_mode", "") == 0)))
    meta.append(("symbols_total", str(mt5.symbols_total())))

    cands = pick_candidates()
    meta.append(("broker_symbol_candidates", " ".join(cands)))
    say("# candidate symbols: %s" % " ".join(cands))

    # NOTE: timezone-aware UTC datetimes are REQUIRED. Naive datetimes are
    # interpreted in the host local zone by the MT5 bridge and would shift the
    # requested window (verified empirically: a naive 2026-06-10 request
    # returned bars labelled from 2026-06-09 17:30 on this GMT+6:30 host).
    date_from = dt.datetime.strptime(args.date_from, "%Y.%m.%d").replace(tzinfo=dt.timezone.utc)
    date_to = dt.datetime.strptime(args.date_to, "%Y.%m.%d").replace(tzinfo=dt.timezone.utc)
    warm_from = dt.datetime.strptime(args.warmup_from, "%Y.%m.%d").replace(tzinfo=dt.timezone.utc)
    if args.exec_from:
        exec_from = dt.datetime.strptime(args.exec_from, "%Y.%m.%d").replace(tzinfo=dt.timezone.utc)
    else:
        exec_from = date_from - dt.timedelta(days=45)
    # Per-timeframe coverage: extra warm-up history on the higher timeframes keeps
    # the replay's history depth comparable to the live cache (M15 600 bars,
    # H4 400, D1 250, W1 120) while the SIMULATED window stays --from..--to.
    series_from = {"M1": exec_from, "M15": warm_from, "H4": warm_from, "D1": warm_from}
    meta.append(("warmup_from", warm_from.strftime("%Y.%m.%d %H:%M")))
    meta.append(("exec_from", exec_from.strftime("%Y.%m.%d %H:%M")))
    meta.append(("simulated_window", "%s .. %s" % (date_from.strftime("%Y.%m.%d %H:%M"),
                                                   date_to.strftime("%Y.%m.%d %H:%M"))))
    meta.append(("requested_from", args.date_from + " 00:00"))
    meta.append(("requested_to", args.date_to + " 00:00"))

    exported = 0
    missing = 0

    for wanted in [s.strip() for s in args.symbols.split(",") if s.strip()]:
        sym, matches = resolve_symbol(wanted)
        meta.append(("symbol_matches", "%s\t%s" % (wanted, " ".join(matches))))
        if not sym:
            say("MISSING SYMBOL '%s' (no candidate on this broker)" % wanted)
            meta.append(("symbol_missing", wanted))
            continue
        say("RESOLVED '%s' -> '%s' (candidates: %s)" % (wanted, sym, " ".join(matches)))
        mt5.symbol_select(sym, True)
        info = mt5.symbol_info(sym)
        if info is None:
            say("MISSING SYMBOL INFO '%s'" % sym)
            meta.append(("symbol_missing_info", sym))
            continue

        offset = server_offset_minutes(sym)
        if offset is not None:
            meta.append(("server_gmt_offset_minutes", str(offset)))
        digits = int(info.digits)

        meta.append((
            "symbol",
            "\t".join([
                wanted, sym, str(info.digits),
                "%.10f" % info.point,
                "%.10f" % info.trade_tick_size,
                "%.10f" % info.trade_tick_value,
                "%.4f" % info.trade_contract_size,
                str(info.currency_base), str(info.currency_profit),
                str(info.spread),
                "%.4f" % info.volume_min, "%.4f" % info.volume_step,
                "%.4f" % info.volume_max,
                "%.4f" % info.swap_long, "%.4f" % info.swap_short,
                str(info.path), str(info.description),
                str(info.trade_mode), str(info.trade_stops_level),
                str(info.trade_freeze_level),
            ])))
        say("  metadata: digits=%d point=%s tick_size=%s contract=%s path=%s"
            % (info.digits, info.point, info.trade_tick_size,
               info.trade_contract_size, info.path))

        for tf_name in ["M1", "M15", "H4", "D1"]:
            # The repository CSV contract uses the RESEARCH LABEL (XAUUSD,
            # EURUSD). The exact broker symbol (e.g. XAUUSDm) is preserved in
            # the provenance metadata, never silently dropped.
            fname = "%s_%s.csv" % (wanted, tf_name)
            rows = fetch_rates(sym, tf_name, series_from[tf_name], date_to, digits, meta, log)
            if not rows:
                say("MISSING %s (no bars returned)" % fname)
                meta.append(("series_missing", "%s\t%s\t%s\t0" % (sym, tf_name, fname)))
                missing += 1
                continue
            repo_path = os.path.join(repo_replay, fname)
            stage_path = os.path.join(stage_replay, fname)
            write_csv(repo_path, rows, digits)
            write_csv(stage_path, rows, digits)
            times = [r[0] for r in rows]
            non_monotonic = sum(1 for i in range(1, len(times)) if times[i] <= times[i - 1])
            zero_vol = sum(1 for r in rows if r[5] == 0)
            zero_sp = sum(1 for r in rows if r[6] == 0)
            spreads = [r[6] for r in rows]
            rec = {
                "symbol": sym, "timeframe": tf_name, "file": fname,
                "bars": len(rows),
                "first": fmt_time(times[0]), "last": fmt_time(times[-1]),
                "zero_tick_volume": zero_vol, "zero_spread": zero_sp,
                "min_spread": min(spreads), "max_spread": max(spreads),
                "non_monotonic": non_monotonic,
                "sha256": sha256_file(repo_path),
                "bytes": os.path.getsize(repo_path),
            }
            series_rows.append(rec)
            meta.append((
                "series",
                "%s\t%s\t%s\t%d\t%s\t%s\t%d\t%d\t%d\t%d"
                % (sym, tf_name, fname, len(rows), rec["first"], rec["last"],
                   zero_vol, zero_sp, rec["min_spread"], rec["max_spread"])))
            say("WROTE %s bars=%d first=%s last=%s zero_vol=%d zero_spread=%d"
                % (fname, len(rows), rec["first"], rec["last"], zero_vol, zero_sp))
            exported += 1

    status = "COMPLETE" if missing == 0 else "COMPLETE_WITH_MISSING_SERIES"
    say("# DONE status=%s exported_series=%d missing_series=%d" % (status, exported, missing))

    meta_path = os.path.join(phase2_dir, "export_metadata.tsv")
    with open(meta_path, "w", encoding="utf-8", newline="") as fh:
        fh.write("key\tvalue\r\n")
        for k, v in meta:
            fh.write("%s\t%s\r\n" % (k, v.replace("\r", " ").replace("\n", " ")))
    say("metadata -> %s" % meta_path)

    log_path = os.path.join(phase2_dir, "export_log.txt")
    with open(log_path, "w", encoding="utf-8", newline="") as fh:
        fh.write("\r\n".join(log) + "\r\n")

    done_path = os.path.join(phase2_dir, "export_done.txt")
    with open(done_path, "w", encoding="utf-8", newline="") as fh:
        fh.write("STATUS=%s\r\n" % status)
        fh.write("exported_series=%d\r\n" % exported)
        fh.write("missing_series=%d\r\n" % missing)
        fh.write("export_utc=%s\r\n" % dt.datetime.utcnow().strftime("%Y.%m.%d %H:%M:%S"))
        for rec in series_rows:
            fh.write("file=%s bars=%d sha256=%s\r\n"
                     % (rec["file"], rec["bars"], rec["sha256"]))

    mt5.shutdown()
    print("EXPORT_EXIT: %s" % status)
    return 0 if missing == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
