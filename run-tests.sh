#!/bin/bash
# Run every check in this project, cheapest first.
#
#   offline (always):  generate, apic lint, JSONata subset check, Lua unit tests,
#                      JSONata unit tests, bash syntax of the live scripts
#   live (when NANOGW_CLIENT_ID, NANOGW_CLIENT_SECRET and NANOGW_DOMAIN, or the
#   per-API NANOGW_URL_<API> variables, are set): tests/<project>.sh
#
# Usage: ./run-tests.sh [project ...]     (default: all six)
# Skip the live tests with NANOGW_OFFLINE_ONLY=1.
cd "$(dirname "$0")" || exit 1

ALL="bank-payments bank-openbanking bank-cardfraud ins-motorquotes ins-claims fin-marketdata"
PROJECTS="${*:-$ALL}"
FAILED=""
step() { printf '\n########## %s\n' "$1"; }
fail() { FAILED="$FAILED\n  - $1"; }

step "generate"
python3 scripts/generate.py || fail "generate"

step "apic lint"
if command -v apic >/dev/null; then
  for p in $PROJECTS; do
    out=$(apic lint "$p" -l . 2>&1 | sed 's/\x1b\[[0-9;]*m//g')
    if printf '%s' "$out" | grep -q "No errors or warnings found"; then
      echo "  ok    $p"
    else
      echo "  FAIL  $p"; printf '%s\n' "$out" | tail -25; fail "lint $p"
    fi
  done
else
  echo "  skip  apic not installed"
fi

step "JSONata subset check"
if [ -d tests/node_modules ]; then
  (cd tests && node check-jsonata.js $PROJECTS) || fail "JSONata subset check"
else
  echo "  skip  run 'cd tests && npm ci' first"; fail "npm packages missing"
fi

step "Lua unit tests"
bash tests/run-lua.sh || fail "Lua unit tests"

step "JSONata unit tests"
if [ -d tests/node_modules ]; then
  (cd tests && node jsonata-unit.js $PROJECTS) || fail "JSONata unit tests"
fi

step "live test scripts: syntax"
for p in $PROJECTS; do
  bash -n "tests/$p.sh" && echo "  ok    tests/$p.sh" || fail "bash -n $p"
done

step "live tests"
if [ -n "$NANOGW_OFFLINE_ONLY" ]; then
  echo "  skip  NANOGW_OFFLINE_ONLY is set"
elif [ -z "$NANOGW_CLIENT_ID" ] || [ -z "$NANOGW_CLIENT_SECRET" ]; then
  echo "  skip  NANOGW_CLIENT_ID and NANOGW_CLIENT_SECRET are not set"
else
  for p in $PROJECTS; do
    var="NANOGW_URL_$(echo "$p" | tr 'a-z-' 'A-Z_')"
    if [ -z "$NANOGW_DOMAIN" ] && [ -z "$(eval "echo \${$var:-}")" ]; then
      echo "  skip  $p: set NANOGW_DOMAIN or $var"; continue
    fi
    bash "tests/$p.sh" || fail "live tests $p"
  done
fi

printf '\n##########\n'
if [ -n "$FAILED" ]; then printf 'FAILED:%b\n' "$FAILED"; exit 1; fi
echo "all checks passed"
