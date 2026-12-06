#!/bin/bash
# Live tests for the fin-marketdata API. See tests/lib.sh for configuration.
#
# The primary feed has a circuit breaker (opens after 3 failures in 30 s, stays
# open 10 s). The failover tests below open it on purpose, so wait a minute
# between runs. Every price test uses a random symbol so the per-symbol
# allowance and the cache never carry over.
cd "$(dirname "$0")" && . ./lib.sh
api_init fin-marketdata

DASH=https://dashboard.example.test
sym() { LC_ALL=C tr -dc 'A-Z' < /dev/urandom | head -c 5; echo; }
snapshot() { printf '%s' "$BODY" | jq -r .snapshotId; }

section "access control"
NOAUTH=1 call GET "/prices/$(sym)"
assert_status "no client credentials are refused" 401

section "query and symbol validation"
call GET "/prices/$(sym)?depth=deep"
assert_status "depth must be top or full" 400
call GET "/prices/aapl"
assert_status "a lower-case symbol" 400
assert_body "with a message" "symbol must be 1 to 5 upper-case characters"
call GET "/prices/GOOGLE"
assert_status "a six character symbol" 400
call GET "/prices/Aapl"
assert_status "a mixed-case symbol" 400

section "happy path (primary feed)"
S=$(sym)
call GET "/prices/$S"
assert_status "a price is answered" 200
assert_json "the symbol is echoed" .symbol "$S"
assert_json "top-of-book costs 1" .weight 1
assert_json "the primary feed answered" .feed primary
assert_json_match "snapshot id is a gateway transaction id" .snapshotId '^[0-9a-f-]{36}$'
call GET "/prices/$(sym)?depth=top"
assert_json "depth=top costs 1" .weight 1
call GET "/prices/$(sym)?depth=full"
assert_status "depth=full is answered" 200
assert_json "depth=full costs 5" .weight 5

section "cache"
C=$(sym)
call GET "/prices/$C"; FIRST=$(snapshot)
call GET "/prices/$C"
assert_json "a repeat inside 5 seconds returns the first snapshot" .snapshotId "$FIRST"
call GET "/prices/$C?depth=full"
[ "$(snapshot)" != "$FIRST" ] && ok "full depth is a different cache entry" || bad "full depth is a different cache entry" "same snapshot"
call GET "/prices/$(sym)"
[ "$(snapshot)" != "$FIRST" ] && ok "another symbol is a different cache entry" || bad "another symbol is a different cache entry" "same snapshot"
if slow_enabled; then
  sleep 6
  call GET "/prices/$C"
  [ "$(snapshot)" != "$FIRST" ] && ok "after 5 seconds the feed is called again" || bad "after 5 seconds the feed is called again" "same snapshot"
else
  skip "cache expiry after 5 seconds (set NANOGW_SLOW_TESTS=1)"
fi

section "allowance (5 a minute per client and symbol, charged only on a cache miss)"
A=$(sym)
call GET "/prices/$A?depth=full"
assert_status "a full-depth call takes the whole allowance" 200
for n in 1 2 3 4 5; do
  call GET "/prices/$A?depth=full"
  assert_status "repeat $n is a cache hit and costs nothing" 200
done
call GET "/prices/$A"
assert_status "a top-of-book call for the same symbol is over the allowance" 429
assert_body "with the plain Too Many Requests text" "Too Many Requests"
call GET "/prices/$(sym)"
assert_status "another symbol has its own allowance" 200

section "failover and circuit breaker"
call GET "/prices/$(sym)" -H 'X-Test-Feed: both-down'
assert_status "both feeds down" 503
assert_body "with a message" "market data unavailable"
call GET "/prices/$(sym)" -H 'X-Test-Feed: primary-down'
assert_status "primary down: the call is still answered" 200
assert_json "by the secondary feed" .feed secondary
call GET "/prices/$(sym)" -H 'X-Test-Feed: primary-down'
assert_status "primary down again (third reported failure)" 200
assert_json "by the secondary feed" .feed secondary
call GET "/prices/$(sym)"
assert_status "no hook, but the breaker is open" 200
assert_json "the secondary answers without trying the primary" .feed secondary
if slow_enabled; then
  # recoveryDuration is a minimum: earlier live testing saw 20 to 32 seconds, so poll
  for _ in 1 2 3 4 5 6 7 8 9; do
    sleep 5
    call GET "/prices/$(sym)"
    [ "$(printf '%s' "$BODY" | jq -r .feed 2>/dev/null)" = primary ] && break
  done
  assert_status "after the recovery time" 200
  assert_json "the primary is used again" .feed primary
else
  skip "breaker recovery after 10 seconds (set NANOGW_SLOW_TESTS=1)"
fi

section "FX conversion"
call_fx() { post_json /fx/convert "$1" "${@:2}"; }
call_fx '{"from":"GBP","to":"EUR","amount":100}'
assert_status "GBP to EUR" 200
assert_json "from" .from GBP
assert_json "to" .to EUR
assert_json "rate" .rate 1.164557
assert_json "100 GBP is 116.46 EUR" .converted 116.46
call_fx '{"from":"USD","to":"JPY","amount":100}'
assert_json "100 USD is 15000 JPY" .converted 15000
call_fx '{"from":"JPY","to":"USD","amount":100}'
assert_json "100 JPY is 0.67 USD" .converted 0.67
call_fx '{"from":"EUR","to":"GBP","amount":10}'
assert_json "10 EUR is 8.59 GBP" .converted 8.59
call_fx '{"from":"GBP","to":"GBP","amount":12.34}'
assert_json "the same currency keeps the amount" .converted 12.34
call_fx '{"from":"GBP","to":"EUR","amount":100}' -H 'X-Fx-Converted: 999.00'
assert_json "a forged X-Fx-Converted header changes nothing" .converted 116.46
call_fx '{"from":"GBP","to":"XXX","amount":100}'
assert_status "an unsupported currency" 422
assert_body "with a message" "unsupported currency"
call_fx '{"from":"ZZZ","to":"GBP","amount":100}'
assert_status "an unsupported source currency" 422

section "FX contract validation"
for bad in \
  '{"to":"EUR","amount":100}' '{"from":"GBP","amount":100}' '{"from":"GBP","to":"EUR"}' \
  '{"from":"gbp","to":"EUR","amount":100}' '{"from":"GBPX","to":"EUR","amount":100}' \
  '{"from":"GBP","to":"EUR","amount":0}' '{"from":"GBP","to":"EUR","amount":-5}' \
  '{"from":"GBP","to":"EUR","amount":"lots"}' '{"from":"GBP","to":"EUR","amount":2000000000}'; do
  call_fx "$bad"
  assert_status "rejected: $bad" 400
done
call_fx 'not json'
assert_status "a body that is not JSON" 400

section "CORS"
call OPTIONS "/prices/$(sym)" -H "Origin: $DASH" -H 'Access-Control-Request-Method: GET'
assert_status "a preflight from the dashboard" 200 204
assert_header "the dashboard origin is allowed" Access-Control-Allow-Origin "$DASH"
call OPTIONS "/prices/$(sym)" -H 'Origin: https://other.example.test' -H 'Access-Control-Request-Method: GET'
assert_no_header "another origin gets no Allow-Origin (the catch-all deny rule)" Access-Control-Allow-Origin

finish
