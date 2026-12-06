#!/bin/bash
# Run every Lua unit test. The gateway runs Lua 5.1, so when LuaJIT (which
# follows 5.1 semantics) is installed the suites run under it as well, and each
# script is syntax-checked with it. Needs `lua` or `luajit` on PATH.
cd "$(dirname "$0")/lua" || exit 1
LUAS=""
command -v lua >/dev/null && LUAS="lua"
command -v luajit >/dev/null && LUAS="$LUAS luajit"
[ -n "$LUAS" ] || { echo "neither lua nor luajit found - install one to run the Lua unit tests"; exit 2; }
rc=0
for interp in $LUAS; do
  echo "--- $interp"
  for t in *_test.lua; do
    [ -e "$t" ] || continue
    $interp "$t" | grep -E "FAIL|got:|want:|passed" || rc=1
    [ "${PIPESTATUS[0]}" -eq 0 ] || rc=1
  done
done
if command -v luajit >/dev/null; then
  for f in ../../lua/*/*.lua; do
    luajit -bl "$f" >/dev/null 2>&1 || { echo "SYNTAX FAIL $f"; rc=1; }
  done
  echo "--- luajit syntax check: done"
fi
exit $rc
