#!/bin/bash
# Live tests for the ins-motorquotes API. See tests/lib.sh for configuration.
cd "$(dirname "$0")" && . ./lib.sh
api_init ins-motorquotes

THIS_YEAR=$(date +%Y)
reg() { printf 'R%06d' $((RANDOM * 30 + RANDOM % 30)); }

# quote [name=value ...]  with overrides: age licence convictions claims value year cover excess reg dob
quote() {
  local age=35 licence=10 conv=0 claims=0 value=10000 year=$((THIS_YEAR - 3)) cover=comprehensive excess=250 r dob=""
  r=$(reg)
  local kv
  for kv in "$@"; do
    case "$kv" in
      age=*) age=${kv#age=};; licence=*) licence=${kv#licence=};; conv=*) conv=${kv#conv=};;
      claims=*) claims=${kv#claims=};; value=*) value=${kv#value=};; year=*) year=${kv#year=};;
      cover=*) cover=${kv#cover=};; excess=*) excess=${kv#excess=};; reg=*) r=${kv#reg=};;
      dob=*) dob=${kv#dob=};;
    esac
  done
  [ -z "$dob" ] && dob=$(dob_for_age "$age")
  QUOTE_BODY=$(jq -nc --arg dob "$dob" --argjson lic "$licence" --argjson cv "$conv" --argjson cl "$claims" \
    --arg reg "$r" --argjson yr "$year" --argjson val "$value" --arg cover "$cover" --argjson ex "$excess" \
    '{driver:{dateOfBirth:$dob,licenceYears:$lic,convictions:$cv,claimsLast5Years:$cl},
      vehicle:{registration:$reg,make:"Ford",year:$yr,value:$val,annualMileage:8000},cover:$cover,voluntaryExcess:$ex}')
  post_json /quotes/motor "$QUOTE_BODY" ${QEXTRA[@]+"${QEXTRA[@]}"}
}

section "access control"
NOAUTH=1 quote
assert_status "no client credentials are refused" 401

section "happy path"
quote
assert_status "a standard quote is answered" 200
assert_json "status" .status QUOTED
assert_json "driver age is worked out from the date of birth" .driverAge 35
assert_json "annual premium: (420 + 80) x 1.00 x 0.94" .annualPremium 470
assert_json "monthly premium: 470 x 1.1 / 12" .monthlyPremium 43.08
assert_json "currency" .currency GBP
assert_json "cover is echoed" .cover comprehensive
assert_json_match "quote id is a gateway transaction id" .quoteId '^[0-9a-f-]{36}$'
assert_json_match "the quote was stored on an instance" .storedBy '.+'
[ "$(printf '%s' "$BODY" | jq -r .storedBy)" != unavailable ] && ok "the store was available" || bad "the store was available" "storedBy is unavailable"

section "pricing"
quote age=22 licence=5;        assert_json "age 22 (x1.8)" .annualPremium 846
quote age=27;                   assert_json "age 27 (x1.3)" .annualPremium 611
quote age=70;                   assert_json "age 70 (x1.25)" .annualPremium 587.5
quote conv=1;                   assert_json "one conviction (+20 points)" .annualPremium 564
quote claims=2;                 assert_json "two claims (+24 points)" .annualPremium 582.8
quote licence=1;                assert_json "licence under two years (+30 points)" .annualPremium 611
quote cover=tpft;               assert_json "third party, fire and theft" .annualPremium 338.4
quote cover=tpo;                assert_json "third party only" .annualPremium 225.6
quote excess=0;                 assert_json "no excess, no discount" .annualPremium 500
quote excess=100;               assert_json "100 excess is 3% off" .annualPremium 485
quote excess=500;               assert_json "500 excess is 10% off" .annualPremium 450
quote age=19 licence=1 conv=2 claims=2 value=80000
assert_status "a risky quote is still answered" 200
assert_json "over 2500 a year" .annualPremium 3128.7
assert_json "is referred to an underwriter" .status REFERRED

section "appetite rules"
quote age=17 licence=0;         assert_status "under 18" 422; assert_body "with the reason" "not eligible: driver is under 18"
quote age=18 licence=0;         assert_status "exactly 18 is accepted" 200
quote age=86;                   assert_status "over 85" 422; assert_body "with the reason" "not eligible: driver is over 85"
quote age=85;                   assert_status "exactly 85 is accepted" 200
quote age=30 licence=14;        assert_status "a licence held longer than the driver could have" 422
assert_body "with the reason" "not eligible: licence history is longer than the driver's age allows"
quote age=30 licence=13;        assert_status "a licence held since 17 is accepted" 200
quote conv=4;                   assert_status "four convictions" 422; assert_body "with the reason" "not eligible: more than 3 convictions"
quote conv=3;                   assert_status "three convictions are accepted" 200
quote value=100001;             assert_status "a vehicle worth more than 100000" 422
assert_body "with the reason" "not eligible: vehicle is worth more than 100000"
quote value=100000;             assert_status "a vehicle worth exactly 100000 is accepted" 200
quote year=$((THIS_YEAR - 26)); assert_status "a vehicle over 25 years old" 422
assert_body "with the reason" "not eligible: vehicle is more than 25 years old"
quote year=$((THIS_YEAR - 25)); assert_status "a 25 year old vehicle is accepted" 200
quote dob=2000-02-31;           assert_status "a date of birth that does not exist" 422
assert_body "with the reason" "not eligible: dateOfBirth is not a real date"
quote age=17 licence=0 conv=9;  assert_status "the first failing rule is the one reported" 422
assert_body "age comes before convictions" "not eligible: driver is under 18"
QEXTRA=(-H 'X-Eligibility: ok'); quote age=17 licence=0
assert_status "a forged X-Eligibility header changes nothing" 422
QEXTRA=(-H 'X-Premium-Annual: 1.00' -H 'X-Quote-Status: QUOTED'); quote age=19 licence=1 conv=2 claims=2 value=80000
assert_json "forged premium headers change nothing" .annualPremium 3128.7
assert_json "and the status stays REFERRED" .status REFERRED
QEXTRA=()

section "caching"
R=$(reg)
quote reg="$R"; FIRST=$(printf '%s' "$BODY" | jq -r .quoteId)
assert_status "first request" 200
quote reg="$R"
assert_json "an identical request inside 60 seconds returns the first quote id" .quoteId "$FIRST"
quote reg="$R" excess=500
assert_json_match "a different excess is priced afresh" .quoteId '^[0-9a-f-]{36}$'
[ "$(printf '%s' "$BODY" | jq -r .quoteId)" != "$FIRST" ] && ok "with its own quote id" || bad "with its own quote id" "same id"
quote reg="$(reg)"
[ "$(printf '%s' "$BODY" | jq -r .quoteId)" != "$FIRST" ] && ok "a different vehicle is a different quote" || bad "a different vehicle is a different quote" "same id"
if slow_enabled; then
  sleep 61
  quote reg="$R"
  [ "$(printf '%s' "$BODY" | jq -r .quoteId)" != "$FIRST" ] && ok "after 60 seconds the quote is priced again" || bad "after 60 seconds the quote is priced again" "same id"
else
  skip "cache expiry after 60 seconds (set NANOGW_SLOW_TESTS=1)"
fi

section "load-balanced quote store"
SEEN=""
for n in 1 2 3 4 5 6; do
  quote
  SEEN="$SEEN $(printf '%s' "$BODY" | jq -r .storedBy)"
done
DISTINCT=$(printf '%s\n' $SEEN | sort -u | wc -l | tr -d ' ')
[ "$DISTINCT" -ge 2 ] && ok "six quotes were stored on $DISTINCT different instances" || bad "quotes were spread across instances" "only saw:$SEEN"

section "store outage"
QEXTRA=(-H 'X-Test-Store: down'); quote
assert_status "a quote is still answered when the store is down" 200
assert_json "the response says the store was unavailable" .storedBy unavailable
assert_json "and the premium is unaffected" .annualPremium 470
QEXTRA=()

section "contract validation"
good='{"driver":{"dateOfBirth":"1990-01-01","licenceYears":10,"convictions":0,"claimsLast5Years":0},"vehicle":{"registration":"AB12CDE","year":2022,"value":10000},"cover":"comprehensive","voluntaryExcess":250}'
for mut in \
  'del(.driver)' 'del(.vehicle)' 'del(.cover)' 'del(.voluntaryExcess)' \
  '.cover="gold"' '.voluntaryExcess=300' '.driver.licenceYears=-1' '.driver.convictions="none"' \
  '.driver.dateOfBirth="1 Jan 1990"' '.vehicle.value=-5' '.vehicle.registration="TOOLONGREG"'; do
  post_json /quotes/motor "$(printf '%s' "$good" | jq -c "$mut")"
  assert_status "rejected: $mut" 400
done
post_json /quotes/motor 'not json'
assert_status "a body that is not JSON" 400

section "policy schedule"
SCHED='{"quoteId":"Q-1","holder":{"name":"Ada Lovelace"},"vehicle":{"registration":"AB12CDE"},"cover":"comprehensive","annualPremium":470,"startDate":"2027-01-01"}'
post_json /quotes/motor/schedule "$SCHED"
assert_status "a schedule is rendered" 200
assert_header "as plain text" Content-Type "text/plain; charset=utf-8"
assert_body_has "with a title" "POLICY SCHEDULE"
assert_body_has "the quote" "Quote: Q-1"
assert_body_has "the holder" "Policyholder: Ada Lovelace"
assert_body_has "the vehicle" "Vehicle: AB12CDE"
assert_body_has "the premium" "Annual premium: GBP 470"
assert_body_has "the start date" "Starts: 2027-01-01"
post_json /quotes/motor/schedule "$(printf '%s' "$SCHED" | jq -c '.holder.name="O'"'"'Brien & Sons <Ltd>"')"
assert_status "a name with punctuation" 200
assert_body_has "is not HTML-escaped in a plain text document" "Policyholder: O'Brien & Sons <Ltd>"
post_json /quotes/motor/schedule "$(printf '%s' "$SCHED" | jq -c 'del(.holder)')"
assert_status "a schedule without a holder" 400
post_json /quotes/motor/schedule "$(printf '%s' "$SCHED" | jq -c '.annualPremium="lots"')"
assert_status "a premium that is not a number" 400

finish
