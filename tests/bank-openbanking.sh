#!/bin/bash
# Live tests for the bank-openbanking API. See tests/lib.sh for configuration.
cd "$(dirname "$0")" && . ./lib.sh
api_init bank-openbanking

TPP=https://tpp.example.test
# `SetAuthorization` with `jwt: useIncoming` forwards the caller's token, but it
# only forwards a token it can *parse*: the value must be three dot-separated
# base64url segments whose header and payload decode as JSON. Anything else -
# `Bearer test.jwt.token`, or an opaque API key - is answered with a bare
# `400 Bad Request` before any policy in the assembly runs. The gateway does not
# verify the signature or the expiry here (it forwards them); this token is
# unsigned and expires in the year 2286.
BEARER='Bearer eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJzdWIiOiJuYW5vZ3ctdGVzdCIsImlzcyI6InRlc3QiLCJleHAiOjk5OTk5OTk5OTl9.'
# A consent covering everything, from an online customer.
GOOD=(-H "Authorization: $BEARER" -H "X-Consent-Id: consent-1" \
      -H "X-Consent-Scope: accounts,balances,transactions" -H "PSU-IP-Address: 203.0.113.9")
acct() { printf 'ACC-%s%s' "$(date +%s)" "$RANDOM"; }

consent() { post_json /consents "{\"permissions\":$1,\"expirationDate\":\"$2\"}"; }

section "access control"
NOAUTH=1 call GET "/accounts/$(acct)/balances" "${GOOD[@]}"
assert_status "no client credentials are refused" 401

section "consents: expiry"
consent '["balances"]' "$(date_plus 30)"
assert_status "30 days ahead is accepted" 200
assert_json "status is AWAITING_AUTHORISATION" .status AWAITING_AUTHORISATION
assert_json "validDays is 30" .validDays 30
assert_json_match "consentId is a gateway transaction id" .consentId '^[0-9a-f-]{36}$'
assert_json "permissions are echoed" '.permissions|join(",")' balances
consent '["accounts","balances","transactions"]' "$(date_plus 0)"
assert_status "today is accepted" 200
consent '["accounts"]' "$(date_plus 90)"
assert_status "exactly 90 days is accepted" 200
consent '["accounts"]' "$(date_plus 91)"
assert_status "91 days is refused" 422
assert_body "with a message" "expirationDate is more than 90 days away"
consent '["accounts"]' "$(date_plus -1)"
assert_status "yesterday is refused" 422
assert_body "with a message" "expirationDate is in the past"
consent '["accounts"]' "2026-02-31"
assert_status "a date that does not exist is refused" 422
assert_body "with a message" "expirationDate must be a real date written YYYY-MM-DD"
consent '["accounts"]' "31/12/2026"
assert_status "the wrong format is refused" 422

section "consents: schema"
post_json /consents '{"permissions":["accounts"]}'
assert_status "missing expirationDate" 400
post_json /consents "{\"expirationDate\":\"$(date_plus 10)\"}"
assert_status "missing permissions" 400
consent '[]' "$(date_plus 10)"
assert_status "an empty permission list" 400
consent '["payments"]' "$(date_plus 10)"
assert_status "a permission that is not in the enum" 400
post_json /consents '{"permissions":"accounts","expirationDate":"2027-01-01"}'
assert_status "permissions that is not an array" 400
post_json /consents 'not json'
assert_status "a body that is not JSON" 400

section "balances: happy path and request id"
A=$(acct)
call GET "/accounts/$A/balances" "${GOOD[@]}" -H 'X-Request-Id: req-abc'
assert_status "a covered call is answered" 200
assert_json "the account id is returned" .accountId "$A"
assert_json "X-Request-Id was upper-cased by Transform" .requestId REQ-ABC
assert_json "two balances" '.balances|length' 2
assert_json "the account system saw the account" .upstream.accountId "$A"
assert_json "and the balances type" .upstream.type balances
assert_json "the TPP's bearer was forwarded" .upstream.bearerForwarded true
call GET "/accounts/$A/balances" "${GOOD[@]}" -H 'X-Request-Id: req-second'
assert_status "a second read inside 10 seconds" 200
assert_json "is answered from the cache, with the first caller's request id" .requestId REQ-ABC
B=$(acct)
call GET "/accounts/$B/balances" "${GOOD[@]}" -H 'X-Request-Id: req-other'
assert_json "another account is a different cache entry" .requestId REQ-OTHER
if slow_enabled; then
  sleep 11
  call GET "/accounts/$A/balances" "${GOOD[@]}" -H 'X-Request-Id: req-after'
  assert_json "after the TTL the read goes upstream again" .requestId REQ-AFTER
else
  skip "cache expiry after 10 seconds (set NANOGW_SLOW_TESTS=1)"
fi

section "balances: consent"
call GET "/accounts/$(acct)/balances" -H "PSU-IP-Address: 1.2.3.4" -H "X-Consent-Id: c" -H "X-Consent-Scope: balances"
assert_status "no bearer" 401
call GET "/accounts/$(acct)/balances" -H "Authorization: $BEARER" -H "PSU-IP-Address: 1.2.3.4" -H "X-Consent-Scope: balances"
assert_status "no consent id" 403
assert_body "with a message" "no consent supplied"
call GET "/accounts/$(acct)/balances" -H "Authorization: $BEARER" -H "PSU-IP-Address: 1.2.3.4" -H "X-Consent-Id: c"
assert_status "no consent scope" 403
assert_body "with a message" "consent scope is missing"
call GET "/accounts/$(acct)/balances" -H "Authorization: $BEARER" -H "PSU-IP-Address: 1.2.3.4" -H "X-Consent-Id: c" -H "X-Consent-Scope: transactions"
assert_status "a consent that does not cover balances" 403
assert_body "with a message" "consent does not cover balances"

section "balances: Block"
call GET "/accounts/$(acct)/balances" "${GOOD[@]}" -H 'User-Agent: sqlmap/1.7.2'
assert_status "a scanner user agent is blocked" 403
call GET "/accounts/$(acct)/balances" "${GOOD[@]}" -H 'User-Agent: Nikto/2.1.6'
assert_status "a second scanner user agent is blocked" 403
call GET "/accounts/$(acct)/balances?debug=true" "${GOOD[@]}"
assert_status "debug=true is blocked" 403
call GET "/accounts/$(acct)/balances?admin" "${GOOD[@]}"
assert_status "the admin flag is blocked" 403
call GET "/accounts/$(acct)/balances?debug=false" "${GOOD[@]}"
assert_status "debug=false is not blocked" 200
call GET "/accounts/$(acct)/balances" "${GOOD[@]}" -H 'User-Agent: curl/8.0'
assert_status "an ordinary user agent is not blocked" 200

section "balances: SQL injection filter"
call GET "/accounts/ACC-1%27+OR+1%3D1--/balances" "${GOOD[@]}"
assert_status "an injection pattern in the account id is stopped" 400 403 500

section "balances: unattended calls"
U=$(acct)
UNATT=(-H "Authorization: $BEARER" -H "X-Consent-Id: consent-1" -H "X-Consent-Scope: balances")
for n in 1 2 3 4; do
  call GET "/accounts/$U/balances" "${UNATT[@]}"
  assert_status "unattended call $n of 4" 200
done
call GET "/accounts/$U/balances" "${UNATT[@]}"
assert_status "the fifth unattended call is limited" 429
call GET "/accounts/$U/balances" "${GOOD[@]}"
assert_status "a call with PSU-IP-Address is not limited" 200
call GET "/accounts/$(acct)/balances" "${UNATT[@]}"
assert_status "another account has its own allowance" 200

section "transactions: query validation"
T=$(acct)
FROM=$(date_plus -30)
call GET "/accounts/$T/transactions" "${GOOD[@]}"
assert_status "fromDate is required" 400
call GET "/accounts/$T/transactions?fromDate=2026/01/01" "${GOOD[@]}"
assert_status "fromDate in the wrong format" 400
call GET "/accounts/$T/transactions?fromDate=$FROM&toDate=yesterday" "${GOOD[@]}"
assert_status "toDate in the wrong format" 400
call GET "/accounts/$T/transactions?fromDate=$FROM&limit=abc" "${GOOD[@]}"
assert_status "a limit that is not a number" 400
call GET "/accounts/$T/transactions?fromDate=$FROM&limit=0" "${GOOD[@]}"
assert_status "a limit of 0" 400
call GET "/accounts/$T/transactions?fromDate=$FROM&limit=5000" "${GOOD[@]}"
assert_status "a limit above 1000" 400
call GET "/accounts/$T/transactions?fromDate=$FROM&toDate=$(date_plus -60)" "${GOOD[@]}"
assert_status "toDate before fromDate" 400
assert_body "with a message" "toDate must not be before fromDate"
call GET "/accounts/$T/transactions" -H "PSU-IP-Address: 1.2.3.4"
assert_status "validation runs before the bearer check" 400
call GET "/accounts/$T/transactions?fromDate=$FROM" -H "PSU-IP-Address: 1.2.3.4"
assert_status "no bearer" 401

section "transactions: consent"
call GET "/accounts/$T/transactions?fromDate=$FROM" -H "Authorization: $BEARER" -H "X-Consent-Scope: transactions"
assert_status "no consent id" 403
call GET "/accounts/$T/transactions?fromDate=$FROM" -H "Authorization: $BEARER" -H "X-Consent-Id: c"
assert_status "no consent scope" 403
call GET "/accounts/$T/transactions?fromDate=$FROM" -H "Authorization: $BEARER" -H "X-Consent-Id: c" -H "X-Consent-Scope: balances"
assert_status "a consent that does not cover transactions" 403
assert_body "with a message" "consent does not cover transactions"

section "transactions: page size"
call GET "/accounts/$T/transactions?fromDate=$FROM&toDate=$(date_plus 0)" "${GOOD[@]}"
assert_status "a valid call" 200
assert_json "fromDate is returned" .fromDate "$FROM"
assert_json "the default page size is 25" .limit 25
assert_json "the account system saw the account" .upstream.accountId "$T"
assert_json "the bearer was forwarded" .upstream.bearerForwarded true
call GET "/accounts/$T/transactions?fromDate=$FROM&limit=7" "${GOOD[@]}"
assert_json "a limit of 7 stays 7" .limit 7
call GET "/accounts/$T/transactions?fromDate=$FROM&limit=100" "${GOOD[@]}"
assert_json "a limit of 100 stays 100" .limit 100
call GET "/accounts/$T/transactions?fromDate=$FROM&limit=500" "${GOOD[@]}"
assert_json "a limit of 500 is clamped to 100" .limit 100
call GET "/accounts/$T/transactions?fromDate=$FROM&limit=1" "${GOOD[@]}"
assert_json "a limit of 1 stays 1" .limit 1

section "CORS"
call OPTIONS "/accounts/$T/balances" -H "Origin: $TPP" -H 'Access-Control-Request-Method: GET'
assert_status "a preflight from the TPP origin" 200 204
assert_header "the TPP origin is allowed" Access-Control-Allow-Origin "$TPP"
call OPTIONS "/accounts/$T/balances" -H 'Origin: https://other.example.test' -H 'Access-Control-Request-Method: GET'
assert_no_header "an unlisted origin gets no Allow-Origin (the catch-all deny rule)" Access-Control-Allow-Origin

finish
