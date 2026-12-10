#!/usr/bin/env bash
# Mirror the repo's MQL5/ tree into the MT5 terminal's MQL5 tree so MetaEditor can
# compile it. The repo stays canonical; the terminal tree is a build output.
#
# Only the SMC subtrees are touched. Other MT5 content is never deleted.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/mql_env.sh"


# ---------------------------------------------------------------------------
# Serialise the mirror: several agents may sync concurrently and rsync --delete
# is not safe to run in parallel against the same target.
# ---------------------------------------------------------------------------
SYNC_LOCK="$PROJECT_ROOT/build/sync.lock"
mkdir -p "$PROJECT_ROOT/build"
waited=0
while ! mkdir "$SYNC_LOCK" 2>/dev/null; do
  if [ -d "$SYNC_LOCK" ]; then
    age=$(( $(date +%s) - $(stat -f %m "$SYNC_LOCK" 2>/dev/null || echo 0) ))
    [ "$age" -gt 600 ] && rm -rf "$SYNC_LOCK"
  fi
  sleep 1
  waited=$((waited+1))
  [ "$waited" -gt 600 ] && { echo "ERROR: sync lock timeout"; exit 124; }
done
trap 'rm -rf "$SYNC_LOCK"' EXIT INT TERM

mkdir -p "$MT5_MQL5/Experts/SMC" "$MT5_MQL5/Include/SMC" "$MT5_MQL5/Scripts/SMC_Tests" "$MT5_MQL5/Files"

sync_tree() { # <repo-subdir-relative-to-MQL5> <terminal-target>
  local rel="$1" dst="$2"
  if [ -d "$PROJECT_ROOT/MQL5/$rel" ]; then
    mkdir -p "$dst"
    rsync -a --delete \
      --exclude='_probe/' \
      --include='*/' --include='*.mq5' --include='*.mqh' --include='*.set' --include='*.md' \
      --exclude='*' \
      "$PROJECT_ROOT/MQL5/$rel/" "$dst/"
  fi
}

sync_tree "Experts/SMC"       "$MT5_MQL5/Experts/SMC"
sync_tree "Include/SMC"       "$MT5_MQL5/Include/SMC"
sync_tree "Scripts/SMC_Tests" "$MT5_MQL5/Scripts/SMC_Tests"
sync_tree "Presets"           "$MT5_MQL5/Presets"
sync_tree "Tests"             "$MT5_MQL5/Tests"
# Tests are also mirrored under Include so `#include <SMC/Tests/...>` resolves.
sync_tree "Tests"             "$MT5_MQL5/Include/SMC/Tests"

echo "synced -> $MT5_MQL5"
