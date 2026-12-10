#!/usr/bin/env bash
# Run an MQL5 script headlessly inside a fresh MT5 terminal session and collect
# the files it writes.
#
#   tools/mql_run_script.sh <script-win-relpath-without-.ex5> <output-file-in-MQL5/Files> [timeout] [symbol] [period]
#
# Example:
#   tools/mql_run_script.sh 'Scripts\SMC_Tests\SMC_TestRunner' smc_test_results.txt 120
#
# The terminal is started with a generated /config ini that auto-runs the script.
# Print() output goes to MQL5/Logs/<date>.log and is copied into the results dir.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/mql_env.sh"

SCRIPT="${1:?usage: mql_run_script.sh <script-rel> <outfile> [timeout] [symbol] [period]}"
OUTFILE="${2:?need output file name in MQL5/Files}"
TIMEOUT="${3:-180}"
SYMBOL="${4:-EURUSD}"
PERIOD_="${5:-M5}"

RUNDIR="$PROJECT_ROOT/build/run"
mkdir -p "$RUNDIR"
rm -f "$MT5_MQL5/Files/$OUTFILE"

# Generate terminal startup config (space-free path via T:).
INI_UNIX="$MT5_DIR/temp_smc_run.ini"
{
  echo "[Common]"
  echo "NewsEnable=0"
  echo "[StartUp]"
  echo "Script=$SCRIPT"
  echo "Symbol=$SYMBOL"
  echo "Period=$PERIOD_"
  echo "[Experts]"
  echo "AllowLiveTrading=1"
  echo "AllowDllImport=1"
  echo "Enabled=1"
} > "$INI_UNIX"

# Stop any running terminal so the startup script actually executes.
pkill -f "[t]erminal64\.exe" 2>/dev/null   # bracket: never matches this shell
sleep 2

LOG_BEFORE=$(ls -1 "$MT5_LOGS"/*.log 2>/dev/null | wc -l | tr -d ' ')
"$MT5_WINE" "$MT5_DIR/terminal64.exe" /config:"$(unix_to_win "$INI_UNIX")" >"$RUNDIR/terminal_stdout.txt" 2>&1 &
TPID=$!

deadline=$(( $(date +%s) + TIMEOUT ))
found=0
while [ "$(date +%s)" -lt "$deadline" ]; do
  sleep 2
  if [ -f "$MT5_MQL5/Files/$OUTFILE" ]; then sleep 2; found=1; break; fi
  kill -0 "$TPID" 2>/dev/null || { sleep 3; [ -f "$MT5_MQL5/Files/$OUTFILE" ] && found=1; break; }
done

# Collect the most recent terminal log (Print output).
RECENT=$(ls -1t "$MT5_LOGS"/*.log 2>/dev/null | head -1)
if [ -n "$RECENT" ]; then
  iconv -f UTF-16LE -t UTF-8 "$RECENT" 2>/dev/null > "$RUNDIR/terminal_log.txt" || cp "$RECENT" "$RUNDIR/terminal_log.txt"
fi

pkill -f "[t]erminal64\.exe" 2>/dev/null   # bracket: never matches this shell
sleep 1
rm -f "$INI_UNIX"

if [ "$found" = "1" ]; then
  cp "$MT5_MQL5/Files/$OUTFILE" "$RUNDIR/$OUTFILE"
  echo "RESULT FILE: $MT5_MQL5/Files/$OUTFILE ($(wc -l < "$MT5_MQL5/Files/$OUTFILE") lines)"
  echo "copied to:   $RUNDIR/$OUTFILE"
  exit 0
fi
echo "=== SCRIPT DID NOT PRODUCE $OUTFILE within ${TIMEOUT}s ==="
[ -f "$RUNDIR/terminal_log.txt" ] && tail -25 "$RUNDIR/terminal_log.txt"
exit 1
