#!/bin/bash
# Live tests for the ins-claims API. See tests/lib.sh for configuration.
#
# The duplicate check (CountLimit) never resets, so every claim here uses a
# policy number nobody has used before.
cd "$(dirname "$0")" && . ./lib.sh
api_init ins-claims

NIN=QQ123456C
pol() { printf 'POL-%06d' $(( (RANDOM * 32768 + RANDOM) % 1000000 )); }

# claim POLICY DATE TYPE LOSS DESCRIPTION [extra curl args]
claim() {
  local pol="$1" date="$2" type="$3" loss="$4" desc="$5"; shift 5
  post_json /claims "$(jq -nc --arg p "$pol" --arg d "$date" --arg t "$type" --argjson l "$loss" \
    --arg desc "$desc" --arg nin "$NIN" \
    '{policyNumber:$p,claimant:{name:"Ada Lovelace",nationalId:$nin,dateOfBirth:"1985-12-10",phone:"07700900123"},
      incident:{date:$d,type:$t,description:$desc,estimatedLoss:$l}}')" "$@"
}
RECENT=$(date_plus -2)

section "access control"
NOAUTH=1 claim "$(pol)" "$RECENT" motor 1200 "Rear-ended"
assert_status "no client credentials are refused" 401

section "happy path"
P=$(pol)
claim "$P" "$RECENT" motor 1200 "Rear-ended at traffic lights"
assert_status "a motor claim is received" 200
assert_json "status" .status RECEIVED
assert_json "triage is standard" .triage standard
assert_json "no injury" .injury false
assert_json "the claimant's name is passed on" .claimantName "Ada Lovelace"
assert_json "routed to the motor queue" .assessor.queue motor-assessors
assert_json "the assessor was called with POST /echo" .assessor.path /echo
assert_json "the assessor did not receive the national id" .assessor.receivedNationalId false
assert_json "the assessor did not receive the date of birth" .assessor.receivedDateOfBirth false
assert_body_lacks "the national id is nowhere in the response" "$NIN"
assert_json_match "claim reference" .claimRef '^CLM-[0-9a-f-]{36}$'
REF=$(printf '%s' "$BODY" | jq -r .claimRef)

section "queue routing"
claim "$(pol)" "$RECENT" property 1200 "Burst pipe";   assert_json "property claims go to the property queue" .assessor.queue property-assessors
claim "$(pol)" "$RECENT" travel 1200 "Lost luggage";   assert_json "travel claims go to the travel queue" .assessor.queue travel-assessors

section "triage"
claim "$(pol)" "$RECENT" motor 100 "Scratch";          assert_json "100 is fast-track" .triage fast-track
claim "$(pol)" "$RECENT" motor 500 "Scratch";          assert_json "500 is fast-track" .triage fast-track
claim "$(pol)" "$RECENT" motor 20000 "Total loss";     assert_json "20000 is complex" .triage complex
claim "$(pol)" "$RECENT" motor 100 "Driver injured";   assert_json "an injury makes a small claim complex" .triage complex
assert_json "and sets the injury flag" .injury true
claim "$(pol)" "$RECENT" motor 100 "Taken to HOSPITAL"; assert_json "hospital counts as an injury" .injury true
claim "$(pol)" "$RECENT" motor 50000 "Total loss" -H 'X-Triage: fast-track'
assert_json "a forged X-Triage header changes nothing" .triage complex

section "incident date"
claim "$(pol)" "$(date_plus 0)" motor 1200 "Today";    assert_status "today is accepted" 200
claim "$(pol)" "$(date_plus -30)" motor 1200 "Old";    assert_status "exactly 30 days ago is accepted" 200
claim "$(pol)" "$(date_plus -31)" motor 1200 "Older"
assert_status "31 days ago is refused" 422
assert_body "with a message" "claims must be reported within 30 days of the incident"
claim "$(pol)" "$(date_plus 1)" motor 1200 "Future"
assert_status "tomorrow is refused" 422
assert_body "with a message" "incident date is in the future"
claim "$(pol)" "2026-02-31" motor 1200 "Never"
assert_status "a date that does not exist is refused" 422
assert_body "with a message" "incident date must be a real date written YYYY-MM-DD"
claim "$(pol)" "$(date_plus -60)" motor 1200 "Old" -H 'X-Incident-Status: ok'
assert_status "a forged X-Incident-Status header changes nothing" 422

section "duplicate claims (CountLimit)"
D=$(pol); DATE=$(date_plus -3)
claim "$D" "$DATE" motor 1200 "First report"
assert_status "the first report is accepted" 200
claim "$D" "$DATE" motor 1200 "Second report"
assert_status "the same policy, date and type again is refused" 429
assert_body "with the plain Too Many Requests text" "Too Many Requests"
claim "$D" "$(date_plus -4)" motor 1200 "Other day"
assert_status "another incident date is accepted" 200
claim "$D" "$DATE" travel 1200 "Other type"
assert_status "another claim type is accepted" 200
claim "$(pol)" "$DATE" motor 1200 "Other policy"
assert_status "another policy is accepted" 200
E=$(pol)
claim "$E" "$(date_plus -40)" motor 1200 "Too old"; assert_status "a late claim is refused" 422
claim "$E" "$(date_plus -40)" motor 1200 "Too old"; assert_status "and refused again, not as a duplicate" 422
claim "$E" "$(date_plus -1)" motor 1200 "In time"
assert_status "a refused claim does not use up the policy's one report" 200

section "assessor outage"
F=$(pol); FD=$(date_plus -5)
claim "$F" "$FD" motor 100 "Scratch" -H 'X-Test-Assessor: down'
assert_status "the claim is accepted although the assessor is down" 202
assert_json "status is QUEUED" .status QUEUED
assert_json_match "it still has a claim reference" .claimRef '^CLM-[0-9a-f-]{36}$'
assert_json "and a triage" .triage fast-track
assert_body_has "and tells the claimant what happens next" "An assessor will be assigned shortly."
claim "$F" "$FD" motor 100 "Scratch"
assert_status "filing it again is a duplicate (the first one counted)" 429

section "contract validation"
good='{"policyNumber":"POL-123456","claimant":{"name":"Ada","nationalId":"QQ123456C","dateOfBirth":"1985-12-10"},"incident":{"date":"'$RECENT'","type":"motor","description":"x","estimatedLoss":100}}'
for mut in \
  'del(.policyNumber)' 'del(.claimant)' 'del(.incident)' 'del(.claimant.nationalId)' 'del(.claimant.dateOfBirth)' \
  'del(.incident.type)' 'del(.incident.description)' 'del(.incident.estimatedLoss)' \
  '.policyNumber="123456"' '.policyNumber="POL-12"' '.incident.type="marine"' '.incident.estimatedLoss=-1' \
  '.incident.estimatedLoss="lots"' '.incident.date="yesterday"'; do
  post_json /claims "$(printf '%s' "$good" | jq -c "$mut")"
  assert_status "rejected: $mut" 400
done
post_json /claims 'not json'
assert_status "a body that is not JSON" 400

section "lookup"
call GET "/claims/$REF"
assert_status "a claim reference is found" 200
assert_json "the claims system saw the id" .claimId "$REF"
assert_json "status" .status UNDER_ASSESSMENT
call GET "/claims/PAY-1"
assert_status "an id that does not start CLM-" 400
assert_body "with a message" "claimId must start with CLM-"
call GET "/claims/12345"
assert_status "an id with no prefix" 400
call GET "/claims/CLM-1%27+OR+1%3D1--"
assert_status "an injection pattern in the id is stopped" 400 403 500

finish
