#!/usr/bin/env bash
# One-shot verification: sync -> compile everything -> execute the full test suite.
#
#   tools/verify_all.sh [timeout_seconds_for_tester]
#
# Exit 0 only when: every target compiles with 0 errors AND the executed suite reports 0 failures.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/mql_env.sh"

TIMEOUT="${1:-360}"
FAILED=0

echo "=============================================================="
echo " 1/4  sync repo MQL5/ -> terminal MQL5/"
echo "=============================================================="
"$HERE/mql_sync.sh"

echo
echo "=============================================================="
echo " 2/4  compile all modules (include probes)"
echo "=============================================================="
while IFS= read -r h; do
  rel="${h#"$PROJECT_ROOT/MQL5/Include/"}"
  out=$("$HERE/check_module.sh" "$rel" 180 2>&1)
  rc=$?
  if [ "$rc" = "0" ]; then
    printf "  OK   %s\n" "$rel"
  else
    printf "  FAIL %s\n%s\n" "$rel" "$out"
    FAILED=1
  fi
done < <(find "$PROJECT_ROOT/MQL5/Include/SMC" -name '*.mqh' | sort)

echo
echo "=============================================================="
echo " 3/4  compile EA + test runner"
echo "=============================================================="
for f in "$MT5_MQL5/Experts/SMC/SMC_MultiSymbol_EA.mq5" \
         "$MT5_MQL5/Experts/SMC/Tests/SMC_UnitTestRunner.mq5"; do
  out=$("$HERE/mql_compile.sh" "$f" 300 2>&1)
  rc=$?
  printf "%s\n" "$out" | head -2
  [ "$rc" = "0" ] || { echo "  COMPILE FAILED: $f"; FAILED=1; }
done

echo
echo "=============================================================="
echo " 4/4  execute unit/acceptance suite in the Strategy Tester"
echo "=============================================================="
if "$HERE/mql_run_tester.sh" 'SMC\Tests\SMC_UnitTestRunner' smc_unit_test_report.txt \
      "$TIMEOUT" EURUSD M15 3; then
  SUMMARY=$(grep -E '^# TOTAL' "$PROJECT_ROOT/build/tester/smc_unit_test_report.txt" | tail -1)
  RESULT=$(grep -E '^# RESULT' "$PROJECT_ROOT/build/tester/smc_unit_test_report.txt" | tail -1)
  echo "$SUMMARY"
  echo "$RESULT"
  echo "$SUMMARY" | grep -q 'FAILED=0' || FAILED=1
else
  echo "  TESTER RUN FAILED (no report produced)"
  FAILED=1
fi

echo
if [ "$FAILED" = "0" ]; then
  echo "=== VERIFY ALL: PASS ==="
else
  echo "=== VERIFY ALL: FAIL (see output above) ==="
fi
exit "$FAILED"
