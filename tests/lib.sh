#!/bin/bash
# Shared helpers for the live test scripts. Source it, then call api_init.
#
# Needs: bash 3.2+, curl, jq, python3 (python3 only builds IBANs, card numbers and dates).
#
# Configuration, all from the environment - nothing is stored in these files:
#   NANOGW_CLIENT_ID / NANOGW_CLIENT_SECRET   credentials of a subscribed app
#   NANOGW_DOMAIN    ingress domain, e.g. nanogw.apps.example.com
#   NANOGW_CATALOG   catalog name  (default: sandbox)
#   NANOGW_ORG       provider org  (default: myorg)
#   NANOGW_VERSION   API version   (default: 1.0.0)
#   NANOGW_CACERT    CA bundle that signed the gateway certificate (optional)
#   NANOGW_URL_<API> full base URL for one API, overrides the above. The API
#                    name is upper-cased with dashes as underscores, e.g.
#                    NANOGW_URL_BANK_PAYMENTS=https://host/1.0.0/bank-payments
#   NANOGW_SLOW_TESTS=1   also run the tests that wait for a TTL to expire
#
# TLS is always verified. There is no insecure option.

PASS=0; FAIL=0; SKIP=0
STATUS=""; HEADERS=""; BODY=""

api_init() {
  API="$1"
  local var="NANOGW_URL_$(echo "$API" | tr 'a-z-' 'A-Z_')"
  eval "local override=\${$var:-}"
  if [ -n "$override" ]; then
    BASE="$override"
  else
    : "${NANOGW_DOMAIN:?set NANOGW_DOMAIN (or $var)}"
    BASE="https://${API}-product-${NANOGW_CATALOG:-sandbox}-${NANOGW_ORG:-myorg}.${NANOGW_DOMAIN}/${NANOGW_VERSION:-1.0.0}/${API}"
  fi
  : "${NANOGW_CLIENT_ID:?set NANOGW_CLIENT_ID}"
  : "${NANOGW_CLIENT_SECRET:?set NANOGW_CLIENT_SECRET}"
  command -v jq >/dev/null || { echo "jq is required"; exit 2; }
  echo "=========== $API ==========="
  echo "base: $BASE"
}

# call METHOD PATH [curl args...]  -> sets STATUS HEADERS BODY
# Credentials are sent unless NOAUTH=1 is set for the call.
call() {
  local m="$1" p="$2"; shift 2
  local hf bf; hf=$(mktemp); bf=$(mktemp)
  local auth=()
  if [ -z "$NOAUTH" ]; then
    auth=(-H "X-IBM-Client-Id: $NANOGW_CLIENT_ID" -H "X-IBM-Client-Secret: $NANOGW_CLIENT_SECRET")
  fi
  local ca=()
  [ -n "$NANOGW_CACERT" ] && ca=(--cacert "$NANOGW_CACERT")
  STATUS=$(curl -sS -m 60 "${ca[@]}" -X "$m" "${auth[@]}" -D "$hf" -o "$bf" \
           -w '%{http_code}' "$@" "$BASE$p" 2>/dev/null)
  [ -z "$STATUS" ] && STATUS="000"
  HEADERS=$(tr -d '\r' < "$hf")
  BODY=$(cat "$bf")
  rm -f "$hf" "$bf"
}

# post_json PATH JSON [curl args...]
post_json() {
  local p="$1" j="$2"; shift 2
  call POST "$p" -H 'Content-Type: application/json' -d "$j" "$@"
}

ok()   { PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf '  FAIL  %s\n          %s\n' "$1" "$2"; printf '          status=%s body=%s\n' "$STATUS" "$(printf '%s' "$BODY" | head -c 300)"; }
skip() { SKIP=$((SKIP+1)); printf '  skip  %s\n' "$1"; }

section() { printf '\n--- %s\n' "$1"; }

assert_status() { # label expected...   (several expected values = any of them)
  local label="$1"; shift
  local s
  for s in "$@"; do [ "$STATUS" = "$s" ] && { ok "$label (HTTP $STATUS)"; return; }; done
  bad "$label" "expected HTTP $*, got $STATUS"
}

assert_json() { # label jq-filter expected
  local got
  got=$(printf '%s' "$BODY" | jq -r "$2" 2>/dev/null)
  if [ "$got" = "$3" ]; then ok "$1"; else bad "$1" "$2 -> '$got', expected '$3'"; fi
}

assert_json_match() { # label jq-filter egrep-pattern
  local got
  got=$(printf '%s' "$BODY" | jq -r "$2" 2>/dev/null)
  if printf '%s' "$got" | grep -Eq "$3"; then ok "$1"; else bad "$1" "$2 -> '$got', expected to match '$3'"; fi
}

assert_body() { # label expected-exact-text
  if [ "$BODY" = "$2" ]; then ok "$1"; else bad "$1" "body '$BODY', expected '$2'"; fi
}

assert_body_has() { # label substring
  case "$BODY" in *"$2"*) ok "$1";; *) bad "$1" "body does not contain '$2'";; esac
}

assert_body_lacks() { # label substring
  case "$BODY" in *"$2"*) bad "$1" "body contains '$2'";; *) ok "$1";; esac
}

header_value() { printf '%s\n' "$HEADERS" | grep -i "^$1:" | head -1 | sed 's/^[^:]*:[[:space:]]*//'; }

assert_header() { # label name expected
  local got; got=$(header_value "$2")
  if [ "$got" = "$3" ]; then ok "$1"; else bad "$1" "header $2 = '$got', expected '$3'"; fi
}

assert_no_header() { # label name
  local got; got=$(header_value "$2")
  if [ -z "$got" ]; then ok "$1"; else bad "$1" "header $2 present: '$got'"; fi
}

assert_eq() { # label got expected
  if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', expected '$3'"; fi
}

# unique TOKEN: a fresh value for keys that must not collide between runs
unique() { printf '%s%s' "$1" "$(date +%s)$RANDOM"; }

# make_iban PREFIX -> a syntactically valid GB IBAN with a random account number
make_iban() {
  python3 - "$1" <<'PY'
import random, sys
bank = "WEST"; sort = "123456"
acct = "%08d" % random.randint(0, 99999999)
bban = bank + sort + acct
def check(country, bban):
    s = bban + country + "00"
    n = "".join(str(int(c, 36)) for c in s)
    return "%02d" % (98 - int(n) % 97)
print("GB" + check("GB", bban) + bban)
PY
}

# make_pan -> a Luhn-valid 16 digit test card number (random, so each run gets fresh rate-limit keys)
make_pan() {
  python3 - <<'PY'
import random
d = [4] + [random.randint(0, 9) for _ in range(14)]
s = 0
for i, x in enumerate(reversed(d)):
    x = x * 2 if i % 2 == 0 else x
    s += x - 9 if x > 9 else x
print("".join(map(str, d)) + str((10 - s % 10) % 10))
PY
}

# date_plus N -> today plus N days (negative allowed) as YYYY-MM-DD, in UTC
date_plus() {
  python3 -c 'import datetime,sys; print((datetime.datetime.now(datetime.timezone.utc).date()+datetime.timedelta(days=int(sys.argv[1]))).isoformat())' "$1"
}

# dob_for_age N -> a date of birth that makes someone exactly N years old today
# (born N years and 100 days ago, so the answer does not flip around a birthday)
dob_for_age() {
  python3 - "$1" <<'PY'
import datetime, sys
n = int(sys.argv[1]); t = datetime.datetime.now(datetime.timezone.utc).date()
try:
    d = t.replace(year=t.year - n)
except ValueError:
    d = t.replace(year=t.year - n, day=28)
print((d - datetime.timedelta(days=100)).isoformat())
PY
}

slow_enabled() { [ -n "$NANOGW_SLOW_TESTS" ]; }

finish() {
  printf '\n%s: %d passed, %d failed, %d skipped\n' "$API" "$PASS" "$FAIL" "$SKIP"
  [ "$FAIL" -eq 0 ]
}
