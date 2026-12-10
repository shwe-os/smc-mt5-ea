#!/usr/bin/env bash
# Run an Expert Advisor in the MT5 Strategy Tester headlessly and collect a report.
#
#   tools/mql_run_tester.sh <expert-rel-path-no-ext> <report-filename-in-Common-Files> [timeout] [symbol] [period] [model]
#
# Example:
#   tools/mql_run_tester.sh 'SMC\Tests\SMC_UnitTestRunner' smc_test_report.txt 240 EURUSD M15 3
#
# Model: 0=every tick, 1=1min OHLC, 2=open prices, 3=math calculations, 4=real ticks.
# Tests use Model=3 (math calculations): deterministic, fast, no tick history needed.
#
# The EA must write its report with FILE_COMMON so it lands in
#   <prefix>/drive_c/users/<user>/AppData/Roaming/MetaQuotes/Terminal/Common/Files
# which is shared between the terminal and every tester agent.
#
# Exit: 0 = report produced, 1 = not produced / tester failed, 124 = timeout.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/mql_env.sh"

EXPERT="${1:?usage: mql_run_tester.sh <expert-rel> <report-file> [timeout] [symbol] [period] [model]}"
REPORT="${2:?need report filename}"
TIMEOUT="${3:-240}"
SYMBOL="${4:-EURUSD}"
PERIOD_="${5:-M15}"
MODEL="${6:-3}"

# FILE_COMMON resolves to the COMMON data folder of the Windows user wine runs as.
# On this machine that is users/aungkyaw (NOT users/user), so resolve dynamically.
_common_files() {
  local c
  for c in "$MT5_PREFIX"/drive_c/users/*/AppData/Roaming/MetaQuotes/Terminal/Common/Files; do
    [ -d "$c" ] && { echo "$c"; return 0; }
  done
  # none exists yet -> create under the first user dir
  for c in "$MT5_PREFIX"/drive_c/users/*; do
    [ -d "$c" ] && { mkdir -p "$c/AppData/Roaming/MetaQuotes/Terminal/Common/Files"; \
                     echo "$c/AppData/Roaming/MetaQuotes/Terminal/Common/Files"; return 0; }
  done
  return 1
}
COMMON_FILES="$(_common_files)"
[ -n "$COMMON_FILES" ] || die "cannot resolve the MT5 Common/Files folder"
mkdir -p "$COMMON_FILES"
RUNDIR="$PROJECT_ROOT/build/tester"
mkdir -p "$RUNDIR"

# Clean previous report + agent leftovers so we never read a stale result.
rm -f "$COMMON_FILES/$REPORT"
find "$MT5_DIR/Tester" -maxdepth 1 -name 'Agent-*' -type d -exec rm -rf {} + 2>/dev/null || true

INI="$MT5_DIR/temp_smc_tester.ini"
{
  # NOTE: this is a demo account NUMBER used only to satisfy the tester's
  # "account must be specified" check. No password is stored here — MT5 uses its
  # own saved credentials. Override with MT5_TEST_LOGIN (and MT5_TEST_SERVER) or
  # set MT5_TEST_LOGIN="" to omit the block and let MT5 pick the saved account.
  echo "[Common]"
  if [ -n "${MT5_TEST_LOGIN-51966903}" ]; then
    echo "Login=${MT5_TEST_LOGIN-51966903}"
    echo "Server=${MT5_TEST_SERVER:-MetaQuotes-Demo}"
  fi
  echo "NewsEnable=0"
  echo "[Tester]"
  echo "Expert=$EXPERT"
  echo "Symbol=$SYMBOL"
  echo "Period=$PERIOD_"
  echo "Model=$MODEL"
  echo "FromDate=2024.01.02"
  echo "ToDate=2024.01.10"
  echo "Deposit=10000"
  echo "Currency=USD"
  echo "Optimization=0"
  echo "Visual=0"
  echo "ShutdownTerminal=1"
  echo "ReplaceReport=1"
} > "$INI"

pkill -f "[t]erminal64\.exe" 2>/dev/null   # bracket: never matches this shell
sleep 2

"$MT5_WINE" "$MT5_DIR/terminal64.exe" /config:"$(unix_to_win "$INI")" >"$RUNDIR/terminal_stdout.txt" 2>&1 &
TPID=$!

deadline=$(( $(date +%s) + TIMEOUT ))
found=0
while [ "$(date +%s)" -lt "$deadline" ]; do
  sleep 3
  if [ -f "$COMMON_FILES/$REPORT" ]; then sleep 2; found=1; break; fi
done

# Capture the tester log for diagnostics.
TL="$MT5_DIR/Tester/logs"
LATEST=$(ls -1t "$TL"/*.log 2>/dev/null | head -1)
[ -n "$LATEST" ] && iconv -f UTF-16LE -t UTF-8 "$LATEST" 2>/dev/null > "$RUNDIR/tester_log.txt"

pkill -f "[t]erminal64\.exe" 2>/dev/null   # bracket: never matches this shell
sleep 1
rm -f "$INI"

if [ "$found" = "1" ]; then
  cp "$COMMON_FILES/$REPORT" "$RUNDIR/$REPORT"
  echo "REPORT: $COMMON_FILES/$REPORT ($(wc -l < "$COMMON_FILES/$REPORT" | tr -d ' ') lines)"
  echo "copied: $RUNDIR/$REPORT"
  exit 0
fi

echo "=== NO REPORT within ${TIMEOUT}s ($REPORT) ==="
if [ -f "$RUNDIR/tester_log.txt" ]; then
  grep -iE "error|not started|failed|stopped|OnInit|OnTick|initialize" "$RUNDIR/tester_log.txt" | tail -20
  echo "--- tail ---"
  tail -12 "$RUNDIR/tester_log.txt"
fi
exit 1
