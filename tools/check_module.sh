#!/usr/bin/env bash
# Compile-check a single header by generating a throwaway EA that includes it.
#
#   tools/check_module.sh <path-relative-to-MQL5-Include, e.g. SMC/Structure/SwingDetector.mqh>
#   tools/check_module.sh --src <unix-path-to-any-.mq5>
#
# Exit code mirrors mql_compile.sh (0 = 0 errors).
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/mql_env.sh"

NAME="$(basename "${1:?usage: check_module.sh <header-rel-to-Include>}")"
NAME="${NAME%.mqh}"
SAFE="$(echo "$NAME" | tr -c 'A-Za-z0-9_' '_')"

"$HERE/mql_sync.sh" >/dev/null 2>&1 || true

PROBE_DIR="$MT5_MQL5/Experts/SMC/_probe"
mkdir -p "$PROBE_DIR"
PROBE="$PROBE_DIR/chk_${SAFE}.mq5"

cat > "$PROBE" <<EOF
//+------------------------------------------------------------------+
//| Auto-generated include probe for $1
//+------------------------------------------------------------------+
#property strict
#include <$1>

int OnInit()
  {
   return(INIT_SUCCEEDED);
  }
void OnTick() { }
EOF

"$HERE/mql_compile.sh" "$PROBE" "${2:-120}"
RC=$?
# Remove the generated probe on success (keeps compile logs available on failure).
[ "$RC" = "0" ] && rm -f "$PROBE"
exit "$RC"
