#!/usr/bin/env bash
# Shared environment for driving MetaTrader 5 / MetaEditor headlessly on macOS.
# Source this file:  . "$(dirname "$0")/mql_env.sh"
#
# ---------------------------------------------------------------------------
# Phase 0 audit facts about THIS machine (all verified by execution):
#
#  * MT5 runs under a Wine wrapper app bundle:
#      /Applications/MetaTrader 5.app/Contents/SharedSupport/wine
#  * The MT5/MQL5 data folder lives INSIDE the install dir (not AppData):
#      <prefix>/drive_c/Program Files/MetaTrader 5/MQL5
#  * The app auto-updated during the project (MT5 5660 -> 6380, wine 10.0 -> 11.7).
#    Wine 11.7 unified `bin/wine64` into `bin/wine`; resolve either.
#  * IMPORTANT: MetaEditor /compile ARGUMENTS ARE SPLIT AT SPACES by wine 11.7.
#    A path containing "Program Files" silently fails (exit 0, no .ex5, no log).
#    => We map the install dir to drive T: (dosdevices/t:) and always pass
#       T:\... paths to /compile. This is the ONLY reliable invocation.
#  * MetaEditor never exits after compiling. The caller must poll for the .ex5 /
#    per-file .log and then kill metaeditor64.exe.
#  * MetaEditor writes "<source>.log" (UTF-16LE) next to the source, containing
#    "path(line,col) : error N: msg" lines and "Result: N errors, M warnings".
# ---------------------------------------------------------------------------

export WINEDEBUG="${WINEDEBUG:--all}"
MT5_PREFIX="${MT5_PREFIX:-$HOME/Library/Application Support/net.metaquotes.wine.metatrader5}"
MT5_WINE_BUNDLE="${MT5_WINE_BUNDLE:-/Applications/MetaTrader 5.app/Contents/SharedSupport/wine}"

die() { echo "ERROR: $*" >&2; exit 1; }

# Resolve the wine binary (wine64 on wine10, wine on wine11+).
MT5_WINE=""
for cand in "$MT5_WINE_BUNDLE/bin/wine64" "$MT5_WINE_BUNDLE/bin/wine"; do
  [ -x "$cand" ] && { MT5_WINE="$cand"; break; }
done
if [ -z "$MT5_WINE" ]; then
  for cand in /opt/homebrew/bin/wine64 /opt/homebrew/bin/wine; do
    [ -x "$cand" ] && { MT5_WINE="$cand"; break; }
  done
fi
[ -n "$MT5_WINE" ] || die "no wine binary found"

export WINEPREFIX="$MT5_PREFIX"

# Locate the MT5 install dir (has metaeditor64.exe + MQL5/). Dynamic because a
# liveupdate can relocate the working folder.
_mt5_find_install() {
  local c
  for c in "$MT5_PREFIX/drive_c/Program Files/MetaTrader 5" \
           "$MT5_PREFIX"/drive_c/users/*/AppData/Roaming/MetaQuotes/Terminal/*; do
    [ -f "$c/metaeditor64.exe" ] && [ -d "$c/MQL5" ] && { echo "$c"; return 0; }
  done
  return 1
}
MT5_DIR="${MT5_DIR:-$(_mt5_find_install)}"
[ -n "$MT5_DIR" ] || die "MetaTrader 5 install dir not found under $MT5_PREFIX"

MT5_MQL5="$MT5_DIR/MQL5"
MT5_METAEDITOR_LOG="$MT5_DIR/logs/metaeditor.log"
MT5_LOGS="$MT5_DIR/logs"

# Drive letter mapped to the install dir (space-free compile args).
MT5_DRIVE="T:"
ensure_drive_mapping() {
  local d="$MT5_PREFIX/dosdevices"
  mkdir -p "$d"
  [ -L "$d/t:" ] || ln -sfn "$MT5_DIR" "$d/t:"
  [ -L "$d/t" ]  || ln -sfn "$MT5_DIR" "$d"
}
ensure_drive_mapping

PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Unix path (inside the prefix) -> space-free Windows path using T:.
unix_to_win() {
  local p="$1"
  case "$p" in
    "$MT5_DIR"/*) echo "${MT5_DRIVE}\\${p#"$MT5_DIR"/}";;
    "$MT5_PREFIX"/drive_c/*) echo "C:\\${p#"$MT5_PREFIX"/drive_c/}";;
    "$PROJECT_ROOT"/*) echo "Z:$(echo "${p#"$PROJECT_ROOT"}" | tr '/' '\\')";;
    /*) die "cannot map path into wine: $p";;
    *)  die "need absolute path: $p";;
  esac
}

read_utf16() {
  iconv -f UTF-16LE -t UTF-8 "$1" 2>/dev/null || cat "$1"
}

kill_metaeditor() {
  pkill -f "metaeditor64.exe" 2>/dev/null
  return 0
}

wine_started() { pgrep -qf "wineserver" ; }
