#!/bin/bash
# Live tests for the bank-payments API. See tests/lib.sh for configuration.
cd "$(dirname "$0")" && . ./lib.sh
api_init bank-payments

CREDITOR=DE89370400440532013000
# `SetAuthorization` with `jwt: useIncoming` forwards the caller's token, but it
# only forwards a token it can *parse*: the value must be three dot-separated
# base64url segments whose header and payload decode as JSON. Anything else -
# `Bearer test.jwt.token`, or an opaque API key - is answered with a bare
# `400 Bad Request` before any policy in the assembly runs. The gateway does not
# verify the signature or the expiry here (it forwards them); this token is
# unsigned and expires in the year 2286.
BEARER='Bearer eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJzdWIiOiJuYW5vZ3ctdGVzdCIsImlzcyI6InRlc3QiLCJleHAiOjk5OTk5OTk5OTl9.'

payload() { # debtor creditor amount [currency]
  jq -nc --arg d "$1" --arg c "$2" --argjson a "$3" --arg cur "${4:-GBP}" \
    '{debtorIban:$d,creditorIban:$c,amount:$a,currency:$cur,reference:"INV-1"}'
}
pay() { # idempotency-key debtor creditor amount [extra curl args]
  local k="$1" d="$2" c="$3" a="$4"; shift 4
  post_json /payments "$(payload "$d" "$c" "$a")" -H "Idempotency-Key: $k" -H "Authorization: $BEARER" "$@"
}

section "access control"
NOAUTH=1 pay "$(unique k)" "$(make_iban)" $CREDITOR 10
assert_status "no client credentials are refused" 401
CLIENT_SAVE=$NANOGW_CLIENT_SECRET; NANOGW_CLIENT_SECRET=wrong
pay "$(unique k)" "$(make_iban)" $CREDITOR 10
assert_status "a wrong client secret is refused" 401
NANOGW_CLIENT_SECRET=$CLIENT_SAVE

section "happy path"
D=$(make_iban); K=$(unique k)
pay "$K" "$D" $CREDITOR 120.5
assert_status "a valid payment is accepted" 200
assert_json "status is ACCEPTED" .status ACCEPTED
assert_json "amount reaches the core system unchanged" .amount 120.5
assert_json "currency reaches the core system" .currency GBP
assert_json "reference reaches the core system" .reference INV-1
assert_json "creditor IBAN is returned in full" .creditorIban $CREDITOR
assert_json_match "debtor account is masked" .debtorAccount '^GB[0-9]{2}\*{10}[0-9]{4}$'
assert_body_lacks "the full debtor IBAN is not in the receipt" "$D"
assert_json "the core system was called with POST" .core.method POST
assert_json "the core system was called on /echo" .core.path /echo
assert_json "the caller's bearer token was forwarded" .bearerForwarded true
assert_json "standard band" .band standard
assert_json "the idempotency key is echoed" .idempotencyKey "$K"
assert_json_match "payment id is a gateway transaction id" .paymentId '^[0-9a-f-]{36}$'
FIRST_ID=$(printf '%s' "$BODY" | jq -r .paymentId)

section "idempotency"
pay "$K" "$D" $CREDITOR 120.5
assert_status "a replay is answered" 200
assert_json "a replay returns the first payment id (served from the cache)" .paymentId "$FIRST_ID"
pay "$K" "$D" $CREDITOR 121
assert_status "same key, different amount is a different request" 200
assert_json_match "and gets its own payment id" .paymentId '^[0-9a-f-]{36}$'
[ "$(printf '%s' "$BODY" | jq -r .paymentId)" != "$FIRST_ID" ] && ok "payment id differs from the first" || bad "payment id differs from the first" "same id returned"

section "required headers"
post_json /payments "$(payload "$(make_iban)" $CREDITOR 10)" -H "Authorization: $BEARER"
assert_status "missing Idempotency-Key" 400
assert_body "with a message" "Idempotency-Key header is required"
post_json /payments "$(payload "$(make_iban)" $CREDITOR 10)" -H "Idempotency-Key: $(unique k)"
assert_status "missing bearer token" 401
assert_body "with a message" "Authorization bearer token is required"
post_json /payments "$(payload GB00BAD $CREDITOR 10)" -H "Authorization: $BEARER"
assert_status "the key check runs before the IBAN check" 400

section "contract validation"
for bad in \
  '{"creditorIban":"'$CREDITOR'","amount":10,"currency":"GBP"}' \
  '{"debtorIban":"GB82WEST12345698765432","amount":10,"currency":"GBP"}' \
  '{"debtorIban":"GB82WEST12345698765432","creditorIban":"'$CREDITOR'","currency":"GBP"}' \
  '{"debtorIban":"GB82WEST12345698765432","creditorIban":"'$CREDITOR'","amount":10}' \
  '{"debtorIban":"GB82WEST12345698765432","creditorIban":"'$CREDITOR'","amount":-5,"currency":"GBP"}' \
  '{"debtorIban":"GB82WEST12345698765432","creditorIban":"'$CREDITOR'","amount":0,"currency":"GBP"}' \
  '{"debtorIban":"GB82WEST12345698765432","creditorIban":"'$CREDITOR'","amount":10,"currency":"JPY"}' \
  '{"debtorIban":"GB82WEST12345698765432","creditorIban":"'$CREDITOR'","amount":"ten","currency":"GBP"}' \
  '{"debtorIban":"GB82WEST12345698765432","creditorIban":"'$CREDITOR'","amount":10,"currency":"GBP","reference":"0123456789012345678901234567890123456789"}'; do
  post_json /payments "$bad" -H "Idempotency-Key: $(unique k)" -H "Authorization: $BEARER"
  assert_status "rejected: $(printf '%s' "$bad" | head -c 90)" 400
done
post_json /payments 'not json at all' -H "Idempotency-Key: $(unique k)" -H "Authorization: $BEARER"
assert_status "a body that is not JSON" 400

section "business rules"
pay "$(unique k)" GB82WEST12345698765433 $CREDITOR 10
assert_status "debtor IBAN with a bad checksum" 422
assert_body "message names the field" "debtorIban failed the IBAN checksum"
pay "$(unique k)" "$(make_iban)" DE89370400440532013001 10
assert_status "creditor IBAN with a bad checksum" 422
assert_body "message names the field" "creditorIban failed the IBAN checksum"
S=$(make_iban)
pay "$(unique k)" "$S" "$S" 10
assert_status "paying yourself" 422
assert_body "message" "debtorIban and creditorIban must be different accounts"
pay "$(unique k)" "$(make_iban)" $CREDITOR 10.123
assert_status "three decimal places" 422
assert_body "message" "amount must have at most two decimal places"
pay "$(unique k)" "$(make_iban)" $CREDITOR 19.99
assert_status "19.99 is a valid amount" 200
SP=$(make_iban | tr 'A-Z' 'a-z' | sed 's/\(....\)/\1 /g; s/ $//')
pay "$(unique k)" "$SP" $CREDITOR 10
assert_status "an IBAN written in lower case with spaces is valid" 200

section "approval limit"
pay "$(unique k)" "$(make_iban)" $CREDITOR 10000
assert_status "exactly 10000 needs no approval" 200
assert_json "and is standard" .band standard
pay "$(unique k)" "$(make_iban)" $CREDITOR 10000.01
assert_status "10000.01 needs an approval token" 428
assert_body "message" "payments above 10000 need an X-Approval-Token"
pay "$(unique k)" "$(make_iban)" $CREDITOR 10000.01 -H 'X-Approval-Token: appr-1'
assert_status "with a token it is accepted" 200
assert_json "and is marked high value" .band high

section "callers cannot send the gateway's own headers"
pay "$(unique k)" "$(make_iban)" $CREDITOR 50000 -H 'X-Payment-Band: standard'
assert_status "a forged X-Payment-Band does not skip approval" 428
pay "$(unique k)" GB82WEST12345698765433 $CREDITOR 10 -H 'X-Debtor-Iban-Valid: true'
assert_status "a forged X-Debtor-Iban-Valid does not skip the checksum" 422

section "velocity: three payments a minute per debtor"
V=$(make_iban); K1=$(unique v1); K2=$(unique v2); K3=$(unique v3); K4=$(unique v4)
# five rejections first: they must not use up the allowance
for r in 1 2 3 4 5; do pay "$(unique r)" "$V" $CREDITOR 50000; done
assert_status "five approval rejections before any payment" 428
pay "$K1" "$V" $CREDITOR 11; assert_status "payment 1 of 3" 200
pay "$K2" "$V" $CREDITOR 12; assert_status "payment 2 of 3" 200
pay "$K3" "$V" $CREDITOR 13; assert_status "payment 3 of 3" 200
pay "$K4" "$V" $CREDITOR 14; assert_status "payment 4 is refused" 429
pay "$K2" "$V" $CREDITOR 12
assert_status "a replay of payment 2 still answers after the limit is hit" 200
pay "$(unique k)" "$(make_iban)" $CREDITOR 14
assert_status "a different debtor has its own allowance" 200

section "payment status"
call GET /payments/PAY-1001
assert_status "a valid payment id" 200
assert_json "the id reaches the core system as a query parameter" .paymentId PAY-1001
assert_json "status" .status SETTLED
call GET /payments/ABC-1001
assert_status "an id that does not start PAY-" 400
assert_body "message" "paymentId must start with PAY-"
call GET "/payments/PAY-1%27%3BDROP%20TABLE%20payments--"
assert_status "a SQL injection payload in the path is stopped" 500 400
assert_body_lacks "the payload is not echoed back" DROP

finish
