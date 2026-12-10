#!/usr/bin/env bash
# Headless MQL5 compile driver (verified working on this machine).
#
#   tools/mql_compile.sh <unix-path-to-.mq5-or-dir> [timeout_seconds]
#
# Strategy:
#   1. map the source path to a space-free T:\ windows path
#   2. launch metaeditor64.exe /compile:<T:\...> /log in the background
#   3. poll for the .ex5 (or the per-file .log) then kill MetaEditor
#   4. parse "<src>.log" for "Result: N errors, M warnings" + diagnostics
#
# Exit: 0 = compiled with 0 errors, 1 = compile errors, 124 = timeout.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/mql_env.sh"

SRC="${1:?usage: mql_compile.sh <file.mq5|dir> [timeout]}"
TIMEOUT="${2:-180}"

case "$SRC" in
  /*) : ;;
  *)  SRC="$PROJECT_ROOT/$SRC" ;;
esac
[ -e "$SRC" ] || die "no such path: $SRC"

IS_DIR=0; [ -d "$SRC" ] && IS_DIR=1
WINPATH="$(unix_to_win "$SRC")"

if [ "$IS_DIR" = 1 ]; then
  LOGFILE=""
  # directory compile: MetaEditor writes one .log per source
  marker_pat() { echo "Result:"; }
else
  LOGFILE="${SRC%.mq5}.log"
  rm -f "${SRC%.mq5}.ex5" "$LOGFILE"
fi


# ---------------------------------------------------------------------------
# Serialise compiles: MetaEditor is single-instance per wine prefix and the
# driver kills all metaeditor processes, so concurrent compiles (multiple
# agents) must queue. Atomic mkdir lock with stale-lock recovery.
# ---------------------------------------------------------------------------
LOCKDIR="$PROJECT_ROOT/build/compile.lock"
mkdir -p "$PROJECT_ROOT/build"
_acquire_lock() {
  local waited=0
  while ! mkdir "$LOCKDIR" 2>/dev/null; do
    # stale lock: older than 10 minutes
    if [ -d "$LOCKDIR" ]; then
      local age=$(( $(date +%s) - $(stat -f %m "$LOCKDIR" 2>/dev/null || echo 0) ))
      [ "$age" -gt 600 ] && rm -rf "$LOCKDIR"
    fi
    sleep 1
    waited=$((waited+1))
    [ "$waited" -gt 900 ] && { echo "ERROR: compile lock timeout"; exit 124; }
  done
  echo $$ > "$LOCKDIR/pid"
}
_release_lock() { rm -rf "$LOCKDIR"; }
_acquire_lock
trap _release_lock EXIT INT TERM

kill_metaeditor

# Distance-based compile: start metaeditor, poll, kill.
"$MT5_WINE" "$MT5_DIR/metaeditor64.exe" /compile:"$WINPATH" /log >/tmp/mql_compile_wine.out 2>&1 &
WPID=$!

deadline=$(( $(date +%s) + TIMEOUT ))
ok=""
if [ "$IS_DIR" = 1 ]; then
  # For a directory we cannot watch a single file; poll the directory for any
  # .log whose mtime is fresh, then wait for the wine process to go idle.
  before=$(find "$SRC" -name '*.log' -o -name '*.ex5' 2>/dev/null | wc -l | tr -d ' ')
  while [ "$(date +%s)" -lt "$deadline" ]; do
    sleep 2
    if ! kill -0 "$WPID" 2>/dev/null; then ok="exit"; break; fi
    if read_utf16 "$MT5_METAEDITOR_LOG" 2>/dev/null | grep -q "Compile.*$(basename "$SRC")"; then ok="log"; fi
    # Stop early if nothing new appeared for a while AND we have fresh logs.
    after=$(find "$SRC" -name '*.log' -o -name '*.ex5' 2>/dev/null | wc -l | tr -d ' ')
    [ "$after" -gt "$before" ] && { sleep 3; ok="new"; break; }
  done
else
  while [ "$(date +%s)" -lt "$deadline" ]; do
    sleep 1
    [ -f "${SRC%.mq5}.ex5" ] && { sleep 1; ok="ex5"; break; }
    if [ -f "$LOGFILE" ] && read_utf16 "$LOGFILE" | grep -q "^Result:"; then ok="log"; break; fi
    if ! kill -0 "$WPID" 2>/dev/null; then sleep 1; ok="exit"; break; fi
  done
fi

sleep 1
kill_metaeditor
wait "$WPID" 2>/dev/null

print_log() {
  local f="$1"
  [ -f "$f" ] || return 0
  read_utf16 "$f" | grep -v -E "^$|^﻿$" | grep -v "\.\.\. no errors" | tail -60
}

if [ "$IS_DIR" = 1 ]; then
  ERR=0; WARN=0; FILES=0
  while IFS= read -r lf; do
    FILES=$((FILES+1))
    line=$(read_utf16 "$lf" | grep "^Result:" | tail -1)
    [ -z "$line" ] && continue
    e=$(printf '%s' "$line" | sed -n 's/Result: \([0-9][0-9]*\) errors.*/\1/p')
    w=$(printf '%s' "$line" | sed -n 's/.*errors, \([0-9][0-9]*\) warnings/\1/p')
    ERR=$((ERR+${e:-0})); WARN=$((WARN+${w:-0}))
    if [ "${e:-0}" != "0" ]; then
      echo "--- $lf ---"; read_utf16 "$lf" | grep -E "error|warning" | head -20
    fi
  done < <(find "$SRC" -name '*.log' -newermt '-10 minutes' 2>/dev/null)
  echo "DIRECTORY COMPILE: files=$FILES errors=$ERR warnings=$WARN  ($SRC)"
  [ -z "$ok" ] && { echo "=== TIMEOUT ==="; exit 124; }
  [ "$ERR" = "0" ] || exit 1
  exit 0
fi

if [ -z "$ok" ]; then
  echo "=== COMPILE TIMEOUT (${TIMEOUT}s) for $(basename "$SRC") ==="
  print_log "$LOGFILE"
  exit 124
fi

RESULT="$(read_utf16 "$LOGFILE" 2>/dev/null | grep '^Result:' | tail -1)"
echo "[$(basename "$SRC")] ${RESULT:-<no Result line>}"
print_log "$LOGFILE" | grep -E "error|warning" | head -40

if [ -f "${SRC%.mq5}.ex5" ]; then
  ERR=$(printf '%s' "$RESULT" | sed -n 's/Result: \([0-9][0-9]*\) errors.*/\1/p')
  WARN=$(printf '%s' "$RESULT" | sed -n 's/.*errors, \([0-9][0-9]*\) warnings/\1/p')
  echo "ex5=$(stat -f %z "${SRC%.mq5}.ex5")B errors=${ERR:-?} warnings=${WARN:-?}"
  [ "${ERR:-1}" = "0" ] || exit 1
  exit 0
fi

echo "=== NO .ex5 PRODUCED ==="
print_log "$LOGFILE" | tail -20
exit 1
