#!/usr/bin/env bash
# itsm-smoke.sh free|secured: smoke test of the built portal and the desk tools on one path.
#  1 the five tool servers in itsm-<env> are Ready;  2 the portal answers /q/health/ready;
#  3 for lena and for omar, each with their own login: GET /api/itsm/health, /api/itsm/incidents and
#    /api/itsm/changes answer 200 with their list; one POST /agent/ask ("Is package tracking healthy?") calls
#    get_service_health successfully, with no error;
#  4 the Approve button on CHG0030014: on secured, lena gets 403 (the gateway refuses her approve_change) and the
#    change stays requested; on both paths omar gets 200 with approval "approved".
# Step 4 changes data, so once it starts scripts/itsm-reset.sh <env> runs on exit, even after a failure or Ctrl-C
# (exit 1 if the reset fails).
# On secured, the calls go through token exchange and the gateway. Exit 0 only if every check passes.
set -uo pipefail
. "$(dirname "$0")/evidence/itsm-lib.sh"
env=${1:-}; case "$env" in free|secured) ;; *) echo "usage: $0 free|secured" >&2; exit 2;; esac
fail=0 CHG=CHG0030014
echo "desk realm: $ITSM_REALM (gitops/envs/secured/itsm-realm.env)"
pass() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

ready=$(oc get pods -n "itsm-$env" -l app.kubernetes.io/part-of=desk-itsm \
  -o jsonpath='{range .items[*]}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' 2>/dev/null | grep -c True)
[ "$ready" -ge 5 ] && pass "tool servers ready in itsm-$env: $ready" || bad "tool servers ready in itsm-$env: $ready of 5"
host=$(itsm_portal "$env")
ready_body=$(curl -sk -w '\n%{http_code}' "https://$host/q/health/ready"); code=${ready_body##*$'\n'}; ready_body=${ready_body%$'\n'*}
# Secured only, until package-ops is deployed in itsm-secured: the portal's MCP health check is DOWN for
# package-ops alone (its client has no server there yet). Accepted with a note; any other DOWN check still fails.
only_pkgops_down() { python3 -c 'import sys,json
d=json.loads(sys.argv[1]); down=[c for c in d.get("checks",[]) if c.get("status")!="UP"]
bad=[k for k,v in (down[0].get("data") or {}).items() if v!="OK"] if len(down)==1 else None
sys.exit(0 if bad==["package-ops"] else 1)' "$1" 2>/dev/null; }
if [ "$code" = 200 ]; then pass "portal $host ready"
elif [ "$env" = secured ] && [ "$code" = 503 ] && only_pkgops_down "$ready_body"; then
  pass "portal $host ready except package-ops (not deployed in itsm-secured yet; accepted until it is)"
else bad "portal ${host:-route missing} /q/health/ready: $code"; fi

# json_has <body> <key>: the body is a JSON object whose <key> is a non-empty list
json_has() { python3 -c 'import sys,json; r=json.loads(sys.argv[1]); v=r.get(sys.argv[2]) if isinstance(r,dict) else None; sys.exit(0 if isinstance(v,list) and v else 1)' "$1" "$2" 2>/dev/null; }
# json_get <body> <key>: one top-level string field ("" if absent or not JSON)
json_get() { python3 -c 'import sys,json
try: r=json.loads(sys.argv[1]); print(r.get(sys.argv[2]) or "" if isinstance(r,dict) else "")
except Exception: print("")' "$1" "$2"; }

for u in lena omar; do
  for ep in health:services incidents:incidents changes:changes; do
    path=/api/itsm/${ep%%:*} key=${ep##*:}
    body=$(itsm_http GET "$env" "$u" "$path"); code=$(itsm_code)
    if [ "$code" = 200 ] && json_has "$body" "$key"; then pass "$u GET $path: 200 with $key"
    else bad "$u GET $path: HTTP $code: $(printf '%s' "$body" | head -c 300)"; fi
  done
  itsm_scene "$env" "$u" "Is package tracking healthy?" ok:get_service_health && pass "$u /agent/ask: get_service_health answered" \
    || bad "$u /agent/ask: no successful get_service_health"
done

approved=0
cleanup() { [ "$approved" = 1 ] || return 0; echo "== reset ($env): Approve changed $CHG"
  "$(dirname "$0")/itsm-reset.sh" "$env" || { echo "FAIL reset of $env"; fail=1; }; }
finish() { cleanup; rm -f "$ITSM_CODE_FILE"
  [ $fail = 0 ] && echo "SMOKE PASSED ($env)" || echo "SMOKE FAILED ($env)"; exit $fail; }
trap finish EXIT; trap 'fail=1; exit 1' INT TERM
if [ "$env" = secured ]; then
  approved=1   # from here on, reset whatever happens
  body=$(itsm_http POST "$env" lena "/api/itsm/changes/$CHG/approve" '{"comment":"smoke test"}'); code=$(itsm_code)
  [ "$code" = 403 ] && pass "lena Approve $CHG: 403 (traceId $(json_get "$body" traceId))" \
    || bad "lena Approve $CHG: HTTP $code, expected 403: $(printf '%s' "$body" | head -c 300)"
  body=$(itsm_http GET "$env" omar "/api/itsm/changes/$CHG"); a=$(json_get "$body" approval)
  [ "$a" = requested ] && pass "$CHG still requested after lena's attempt" || bad "$CHG approval after lena's attempt: ${a:-unknown}"
fi
approved=1
body=$(itsm_http POST "$env" omar "/api/itsm/changes/$CHG/approve" '{"comment":"smoke test"}'); code=$(itsm_code)
a=$(json_get "$body" approval)
[ "$code" = 200 ] && [ "$a" = approved ] && pass "omar Approve $CHG: 200, approved by $(json_get "$body" approvedBy) (traceId $(json_get "$body" traceId))" \
  || bad "omar Approve $CHG: HTTP $code, approval ${a:-none}: $(printf '%s' "$body" | head -c 300)"
exit $fail   # finish (the EXIT trap) resets and prints the verdict
