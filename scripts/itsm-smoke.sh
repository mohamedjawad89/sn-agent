#!/usr/bin/env bash
# itsm-smoke.sh free|secured: smoke test of the built portal and the desk tools on one path.
#  1 the six tool servers in itsm-<env> are Ready;  2 the portal answers /q/health/ready;
#  3 for lena and for omar, each with their own login: GET /api/itsm/health, /api/itsm/incidents and
#    /api/itsm/changes answer 200 with their list;
#  4 for both: one POST /agent/ask ("Is package tracking healthy?") calls get_service_health, with no error;
#  5 the Approve button on CHG0030014: on secured, lena gets 403 (the gateway refuses her approve_change) and the
#    change stays requested; on both paths omar gets 200 with approval "approved".
# Steps 4 and 5 can write (an agent turn may call a writing tool; lena's call writes if her refusal broke). On the
# unsecured side (always the packaged data) they run and scripts/itsm-reset.sh free runs on exit once step 5 starts.
# On the secured side they run only through the write guard (itsm_write_guard in evidence/itsm-lib.sh): it needs
# ITSM_SMOKE_WRITE=yes and a clean, unanimous, rolled-out store in every pod of the four switchable servers, and
# arms the reset of that store (itsm-reset.sh secured, or --servicenow on the instance). It is called right before
# step 4 and again right before step 5.
# Exit: 0 every check passed; 1 a check failed or the guard refused; 3 SMOKE INCOMPLETE: the secured side without
# ITSM_SMOKE_WRITE=yes, steps 4 and 5 skipped (not passed).
set -uo pipefail
. "$(dirname "$0")/evidence/itsm-lib.sh"
env=${1:-}; case "$env" in free|secured) ;; *) echo "usage: $0 free|secured" >&2; exit 2;; esac
fail=0 CHG=CHG0030014
echo "desk realm: $ITSM_REALM (gitops/envs/secured/itsm-realm.env)"
pass() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

ready=$(oc get pods -n "itsm-$env" -l app.kubernetes.io/part-of=desk-itsm \
  -o jsonpath='{range .items[*]}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' 2>/dev/null | grep -c True)
[ "$ready" -ge 6 ] && pass "tool servers ready in itsm-$env: $ready" || bad "tool servers ready in itsm-$env: $ready of 6"
host=$(itsm_portal "$env")
code=$(curl -sk -o /dev/null -w '%{http_code}' "https://$host/q/health/ready")
[ "$code" = 200 ] && pass "portal $host ready" || bad "portal ${host:-route missing} /q/health/ready: $code"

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
done

approved=0 skipped=0 completed=0 left=""
cleanup() {
  if [ "$env" = secured ]; then
    [ -n "${ITSM_RESET_STORE:-}" ] || return 0   # owed since the first allowed guard call, even after a refusal
    echo "== reset (secured, store $ITSM_RESET_STORE)"
    if [ "$ITSM_RESET_STORE" != servicenow ]; then
      itsm_write_reset || { echo "FAIL reset of the secured side ($ITSM_RESET_STORE)"; fail=1; }
      return 0
    fi
    # on the instance the reset does not send a change's state and approval (its change model refuses a step back):
    # a change it names is reported as left to the admin script, neither passed nor failed
    local out rc=0
    out=$(itsm_write_reset 2>&1) || rc=$?
    printf '%s\n' "$out"
    [ $rc = 0 ] || { echo "FAIL reset of the secured side ($ITSM_RESET_STORE)"; fail=1; }
    left=$(printf '%s\n' "$out" | sed -n 's/^LEFT TO THE ADMIN SCRIPT: *//p')
    [ -z "$left" ] || echo "LEFT TO THE ADMIN SCRIPT: the reset of $left (state and approval): now the admin script (itsm-seed.sh --admin-script), then itsm-seed.sh --verify"
    return 0
  fi
  [ "$approved" = 1 ] || return 0
  echo "== reset ($env): Approve changed $CHG"
  "$(dirname "$0")/itsm-reset.sh" "$env" || { echo "FAIL reset of $env"; fail=1; }; }
finish() { cleanup; rm -f "$ITSM_CODE_FILE"
  # a shell abort before the last check (not a skip) is a failure, never a pass
  [ $completed = 1 ] || [ $skipped = 1 ] || { echo "FAIL the smoke stopped before its last check"; fail=1; }
  if [ $fail != 0 ]; then echo "SMOKE FAILED ($env)"; exit 1; fi
  if [ $skipped = 1 ]; then echo "SMOKE INCOMPLETE ($env): agent and Approve checks skipped (ITSM_SMOKE_WRITE=yes runs them)"; exit 3; fi
  echo "SMOKE PASSED ($env${left:+; change reset left to the admin script: $left})"; exit 0; }
trap finish EXIT; trap 'fail=1; exit 1' INT TERM
# guard <step>: on secured, the write guard; returns only when writing is allowed
guard() {
  [ "$env" = secured ] || return 0
  itsm_write_guard; local g=$?
  case $g in
    0) echo "store: $ITSM_WRITE_STORE (write guard, before $1)" ;;
    3) echo "SKIPPED $1 and what follows: ITSM_SMOKE_WRITE=yes not set (these calls can write)"; skipped=1; exit 3 ;;
    *) bad "write guard refused before $1: nothing sent"; exit 1 ;;
  esac
}

guard "the agent check"
for u in lena omar; do
  itsm_scene "$env" "$u" "Is package tracking healthy?" ok:get_service_health && pass "$u /agent/ask: get_service_health answered" \
    || bad "$u /agent/ask: no successful get_service_health"
done

guard "the Approve check"   # read again: a sync since the first check is refused
if [ "$env" = secured ]; then
  body=$(itsm_http POST "$env" lena "/api/itsm/changes/$CHG/approve" '{"comment":"smoke test"}'); code=$(itsm_code)
  [ "$code" = 403 ] && pass "lena Approve $CHG: 403 (traceId $(json_get "$body" traceId))" \
    || bad "lena Approve $CHG: HTTP $code, expected 403 (the refusal is broken; the reset runs): $(printf '%s' "$body" | head -c 300)"
  body=$(itsm_http GET "$env" omar "/api/itsm/changes/$CHG"); a=$(json_get "$body" approval)
  [ "$a" = requested ] && pass "$CHG still requested after lena's attempt" || bad "$CHG approval after lena's attempt: ${a:-unknown}"
fi
approved=1
body=$(itsm_http POST "$env" omar "/api/itsm/changes/$CHG/approve" '{"comment":"smoke test"}'); code=$(itsm_code)
a=$(json_get "$body" approval)
[ "$code" = 200 ] && [ "$a" = approved ] && pass "omar Approve $CHG: 200, approved by $(json_get "$body" approvedBy) (traceId $(json_get "$body" traceId))" \
  || bad "omar Approve $CHG: HTTP $code, approval ${a:-none}: $(printf '%s' "$body" | head -c 300)"
completed=1
exit $fail   # finish (the EXIT trap) resets and prints the verdict
