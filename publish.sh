#!/usr/bin/env bash
# Publish the six use-case projects to the sandbox catalog and subscribe the
# shared test application to every product, so one client-id/secret pair covers
# all six APIs.
#
#   ./publish.sh                 # publish all six (stage, build, publish, subscribe)
#   ./publish.sh bank-payments   # publish only the named project(s)
#   ./publish.sh --no-build ...  # reuse /tmp/uc-build-<project>.zip
#
# Why one publish per project: `apic projects:publish` accepts a projects file
# that describes exactly one project. A build of the whole tree holds six such
# files and the server answers
#   Error: OpenAPI/WSDL files must be located in resources/{project-name}/ directory
# so each project is staged and published on its own.
#
# The toolkit's HTTP client gives up after ~8 minutes ("timeout was reached")
# while the server-side pipeline keeps applying products, so a non-zero exit
# from projects:publish is reported, not treated as failure - the runtime gate
# below is the real verdict.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SERVER="${NANOGW_SERVER:-https://api.apic12.apps.ocp.example.com}"
CA="${NANOGW_CACERT:-/tmp/apic-ca.pem}"
ORG="${NANOGW_ORG:-sample-org}"
CAT="${NANOGW_CATALOG:-sandbox}"
CONSUMER_ORG="${NANOGW_CONSUMER_ORG:-sandbox-test-org}"
APP="${NANOGW_APP:-nanogw-policy-tester}"
STAGE="${STAGE:-/tmp/uc-stage}"
AC=(apic --certificate-authority "$CA" -s "$SERVER")

ALL="bank-payments bank-openbanking bank-cardfraud ins-motorquotes ins-claims fin-marketdata"
NOBUILD=""
PROJECTS=""
for a in "$@"; do
  case "$a" in
    --no-build) NOBUILD=1 ;;
    -*) echo "unknown flag $a"; exit 2 ;;
    *) PROJECTS="$PROJECTS $a" ;;
  esac
done
PROJECTS="${PROJECTS:- $ALL}"
PROJECTS="${PROJECTS# }"

cd "$HERE"

# --- publish --------------------------------------------------------------
for p in $PROJECTS; do
  echo "== $p: lint"
  apic lint "$p" -l . 2>&1 | sed 's/\x1b\[[0-9;]*m//g' | grep -E "No errors|error|warning" | tail -2

  ZIP="/tmp/uc-build-$p.zip"
  if [[ -z "$NOBUILD" ]]; then
    echo "== $p: build"
    rm -rf "$STAGE"; mkdir -p "$STAGE/$p"
    (cd "$HERE" && tar -cf - -C "$p" .) | (cd "$STAGE/$p" && tar -xf -)
    python3 - "$p" <<'PY' > "$STAGE/.apistudio-projects"
import json, sys
reg = json.load(open('.apistudio-projects'))
reg['projects'] = {sys.argv[1]: reg['projects'][sys.argv[1]]}
print(json.dumps(reg, indent=2))
PY
    ( cd "$STAGE" && apic build -l . --all -o "$ZIP" >/dev/null 2>&1 )
    ls -l "$ZIP" | awk '{print "   "$5" bytes"}'
  fi

  echo "== $p: publish $(date +%H:%M:%S)"
  set +e
  out=$("${AC[@]}" projects:publish "$ZIP" -o "$ORG" -c "$CAT" \
        --migrate_subscriptions --format json 2>&1)
  rc=$?
  set -e
  if [[ $rc -ne 0 ]]; then
    printf '%s\n' "$out" | tail -3 | sed 's/^/   /'
    echo "   !! projects:publish returned $rc (client timeout or partial);"
    echo "      the gateway gate after the loop decides whether it landed"
  else
    echo "   published"
  fi
done

# --- gateway gate: one runtime per product (defects/38) -------------------
echo "== gateway: runtime per product"
for p in $PROJECTS; do
  want="${p}-product"
  # A retired product revision keeps its Deployment at 0/0, and older revisions
  # keep Runtime CRs at replicas 0, so counting names lies. The only honest
  # signal is a Runtime CR for the product whose spec.replicas is above zero
  # (defects/38).
  for i in $(seq 1 30); do
    n=$(oc get runtime.nano.datapower.ibm.com -n apic -o json 2>/dev/null | WANT="$want" python3 -c '
import json,os,sys
want=os.environ["WANT"]
n=0
try: d=json.load(sys.stdin)
except Exception: d={"items":[]}
for i in d["items"]:
    if i["metadata"].get("labels",{}).get("apic.ibm.com/product-name")==want \
       and (i["spec"].get("replicas") or 0) > 0:
        n+=1
print(n)' WANT="$want" || true)
    [[ "${n:-0}" -ge 1 ]] && break
    sleep 20
  done
  if [[ "${n:-0}" -ge 1 ]]; then
    echo "   ok    $want running"
  else
    echo "   FAIL  $want has no runtime; gateway said:"
    oc logs deploy/ngw-nanogw-gateway-proxy -n apic --since=20m 2>/dev/null \
      | sed 's/\x1b\[[0-9;]*m//g' \
      | grep -E "parsing action|unknown field|missing field" | tail -3 | sed 's/^/   | /'
  fi
done

# --- wake: lab workaround for a Runtime created at zero replicas ----------
# Newly published products are created with spec.replicas: 0 and no HPA, and
# nothing wakes them: every operation answers 503 Connection error for ever
# (defects/40). Patching the Runtime to one replica is what the platform's own
# scale-from-zero would do if it were wired up here.
echo "== wake runtimes (lab workaround, defects/40)"
for p in $PROJECTS; do
  want="${p}-product"
  names=$(oc get runtime.nano.datapower.ibm.com -n apic -o json | WANT="$want" python3 -c '
import json,os,sys
want=os.environ["WANT"]
try: d=json.load(sys.stdin)
except Exception: d={"items":[]}
for i in d["items"]:
    if i["metadata"].get("labels",{}).get("apic.ibm.com/product-name")==want:
        print(i["metadata"]["name"])') || true
  for r in $names; do
    cur=$(oc get runtime.nano.datapower.ibm.com -n apic "$r" -o jsonpath='{.spec.replicas}')
    if [[ "${cur:-0}" -lt 1 ]]; then
      oc patch runtime.nano.datapower.ibm.com -n apic "$r" --type=merge \
        -p '{"spec":{"replicas":1}}' >/dev/null 2>&1 \
        && echo "   woke $r" || echo "   FAIL could not wake $r"
    fi
  done
done

# --- subscriptions --------------------------------------------------------
echo "== subscriptions"
for p in $PROJECTS; do
  prod="${p}-product"; plan="${p}-plan"; sub="${p}-subscription"
  url=$(python3 - "$prod" <<'PY'
import json, os, sys, urllib.request, urllib.error
# reuse the policy-repo helper: it knows how to read the JWT
sys.path.insert(0, os.environ.get("NANOGW_POLICY_SAMPLES", "../nanogw-policy-samples"))
import catalog
CAT = os.environ.get("NANOGW_CATALOG", "sandbox")
CAT_ID = {"sandbox": "00000000-0000-4000-8000-838bd6e858a3"}[CAT]
d = catalog.get(f"/api/catalogs/{catalog.ORG_ID}/{CAT_ID}/products")
for r in d["results"]:
    if r["name"] == sys.argv[1]:
        print(r["url"]); break
PY
)
  if [[ -z "$url" ]]; then echo "   FAIL  $prod not in catalog"; continue; fi
  if "${AC[@]}" subscriptions:get "$sub" -o "$ORG" -c "$CAT" \
        --consumer-org "$CONSUMER_ORG" -a "$APP" >/dev/null 2>&1; then
    echo "   ok    $sub exists"
    continue
  fi
  cat > "/tmp/$sub.yaml" <<EOF
name: $sub
title: $sub
plan: $plan
product_url: $url
EOF
  if "${AC[@]}" subscriptions:create "/tmp/$sub.yaml" -o "$ORG" -c "$CAT" \
      --consumer-org "$CONSUMER_ORG" -a "$APP" --format json >/dev/null 2>&1; then
    echo "   ok    $sub created -> $prod"
  else
    echo "   FAIL  $sub could not be created"
  fi
done

echo "== done $(date +%H:%M:%S)"
