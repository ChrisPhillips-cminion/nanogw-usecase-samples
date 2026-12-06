#!/bin/bash
# Live tests for the bank-cardfraud API. See tests/lib.sh for configuration.
cd "$(dirname "$0")" && . ./lib.sh
api_init bank-cardfraud

EXPIRY=$(python3 -c 'import datetime; d=datetime.date.today(); print("%02d/%02d" % (d.month, (d.year+2) % 100))')

# auth PAN AMOUNT CHANNEL MCC COUNTRY [extra curl args]
auth() {
  local pan="$1" amount="$2" channel="$3" mcc="$4" country="$5"; shift 5
  post_json /authorisations "$(jq -nc --arg p "$pan" --argjson a "$amount" --arg ch "$channel" \
    --arg m "$mcc" --arg c "$country" --arg e "$EXPIRY" \
    '{card:{pan:$p,expiry:$e,cvv:"987"},amount:$a,currency:"GBP",channel:$ch,merchant:{id:"M-100",mcc:$m,country:$c}}')" "$@"
}
low()    { auth "$1" "${2:-20}" pos 5411 GB "${@:3}"; }        # score 0
medium() { auth "$1" 600 ecom 5411 GB "${@:2}"; }             # score 3
high()   { auth "$1" 2500 ecom 7995 US "${@:2}"; }            # score 9

section "access control"
NOAUTH=1 low "$(make_pan)"
assert_status "no client credentials are refused" 401

section "happy path"
P=$(make_pan)
low "$P"
assert_status "a small card-present payment is approved" 200
assert_json "decision" .decision APPROVED
assert_json "answered by the engine" .mode ONLINE
assert_json "risk band is low" .riskBand low
assert_json "risk score is 0" .riskScore 0
assert_json "BIN is the first six digits" .card.bin "${P:0:6}"
assert_json "last four is the last four" .card.last4 "${P:12:4}"
assert_json "the engine was called with POST /echo" .upstream.path /echo
assert_json "the engine saw a redacted card number" .upstream.panSeen '*****'
assert_json "the engine saw no security code" .upstream.cvvSeen false
assert_body_lacks "the response never contains the card number" "$P"
assert_json_match "authorisation id is a gateway transaction id" .authorisationId '^[0-9a-f-]{36}$'

section "contract validation"
for bad in \
  '{"amount":10,"currency":"GBP","channel":"pos","merchant":{"id":"m","mcc":"5411","country":"GB"}}' \
  '{"card":{"pan":"4111111111111111","expiry":"12/40"},"amount":10,"currency":"GBP","channel":"pos","merchant":{"id":"m","mcc":"5411","country":"GB"}}' \
  '{"card":{"pan":"4111111111111111","expiry":"12/40","cvv":"123"},"currency":"GBP","channel":"pos","merchant":{"id":"m","mcc":"5411","country":"GB"}}' \
  '{"card":{"pan":"4111111111111111","expiry":"12/40","cvv":"123"},"amount":0,"currency":"GBP","channel":"pos","merchant":{"id":"m","mcc":"5411","country":"GB"}}' \
  '{"card":{"pan":"4111111111111111","expiry":"12/40","cvv":"123"},"amount":10,"currency":"JPY","channel":"pos","merchant":{"id":"m","mcc":"5411","country":"GB"}}' \
  '{"card":{"pan":"4111111111111111","expiry":"12/40","cvv":"123"},"amount":10,"currency":"GBP","channel":"phone","merchant":{"id":"m","mcc":"5411","country":"GB"}}' \
  '{"card":{"pan":"4111111111111111","expiry":"12/40","cvv":"123"},"amount":10,"currency":"GBP","channel":"pos"}' \
  '{"card":{"pan":"4111111111111111","expiry":"12/40","cvv":"123"},"amount":10,"currency":"GBP","channel":"pos","merchant":{"id":"m","mcc":"54","country":"GB"}}' \
  '{"card":{"pan":"4111111111111111","expiry":"12/40","cvv":"abc"},"amount":10,"currency":"GBP","channel":"pos","merchant":{"id":"m","mcc":"5411","country":"GB"}}' \
  '{"card":{"pan":"4111111111111111","expiry":"soon","cvv":"123"},"amount":10,"currency":"GBP","channel":"pos","merchant":{"id":"m","mcc":"5411","country":"GB"}}'; do
  post_json /authorisations "$bad"
  assert_status "rejected: $(printf '%s' "$bad" | head -c 80)" 400
done
post_json /authorisations 'not json'
assert_status "a body that is not JSON" 400

section "card checks (Lua)"
low 4111111111111112
assert_status "a number that fails the Luhn check" 422
assert_body "with a message" "card number failed the checksum"
auth abcdabcdabcdabcd 10 pos 5411 GB
assert_status "a number made of letters" 422
auth "4111 1111 1111 1111" 10 pos 5411 GB
assert_status "spaces in the number are tolerated" 200 429
auth "$(make_pan)" 10 pos 5411 GB -H 'X-Pan-Valid: true'
assert_status "a forged X-Pan-Valid header changes nothing" 200
post_json /authorisations "$(jq -nc --arg p "$(make_pan)" '{card:{pan:$p,expiry:"01/20",cvv:"123"},amount:10,currency:"GBP",channel:"pos",merchant:{id:"m",mcc:"5411",country:"GB"}}')"
assert_status "an expired card" 422
assert_body "with a message" "card has expired"
post_json /authorisations "$(jq -nc --arg p "$(make_pan)" '{card:{pan:$p,expiry:"13/30",cvv:"123"},amount:10,currency:"GBP",channel:"pos",merchant:{id:"m",mcc:"5411",country:"GB"}}')"
assert_status "month 13" 422
assert_body "with a message" "expiry must be a real month written MM/YY"

section "risk bands"
medium "$(make_pan)"
assert_status "a medium-risk payment is approved" 200
assert_json "band" .riskBand medium
assert_json "score" .riskScore 3
high "$(make_pan)"
assert_status "a high-risk payment is declined" 403
assert_body "with a message" "declined: risk"
low "$(make_pan)" 20 -H 'X-Risk-Band: high'
assert_status "a forged X-Risk-Band header changes nothing" 200
assert_json "band is still low" .riskBand low

section "weighted allowance (6 a minute per card)"
M=$(make_pan)
medium "$M"; assert_status "medium authorisation 1 costs 3" 200
medium "$M"; assert_status "medium authorisation 2 costs 3 (6 used)" 200
medium "$M"; assert_status "medium authorisation 3 is over the allowance" 429
low "$M"; assert_status "even a low one is refused once the allowance is spent" 429
medium "$(make_pan)"; assert_status "another card has its own allowance" 200
L=$(make_pan)
for n in 1 2 3 4 5 6; do low "$L"; assert_status "low authorisation $n costs 1" 200; done
low "$L"; assert_status "the seventh low authorisation is over the allowance" 429
H=$(make_pan)
high "$H"; high "$H"; high "$H"
assert_status "declined high-risk requests..." 403
low "$H"
assert_status "...do not use any of the allowance" 200

section "retry"
low "$(make_pan)" 20 -H 'X-Test-Engine: flaky'
assert_status "an engine that fails once is retried" 200
assert_json "the caller still gets an online answer" .mode ONLINE
assert_json "the engine saw a second attempt" .upstream.engineCall 2

section "stand-in"
low "$(make_pan)" 25 -H 'X-Test-Engine: down'
assert_status "engine down, 25 is approved in stand-in" 200
assert_json "mode is STAND_IN" .mode STAND_IN
assert_json "decision is APPROVED" .decision APPROVED
low "$(make_pan)" 30 -H 'X-Test-Engine: down'
assert_status "engine down, exactly 30 is approved in stand-in" 200
assert_json "mode is STAND_IN" .mode STAND_IN
low "$(make_pan)" 30.01 -H 'X-Test-Engine: down'
assert_status "engine down, 30.01 is refused" 503
assert_body "with a message" "authorisation service unavailable"

section "CORS"
low "$(make_pan)" 20 -H 'Origin: https://shop.example.test'
assert_no_header "no origin is allowed to call this API from a browser" Access-Control-Allow-Origin

finish
