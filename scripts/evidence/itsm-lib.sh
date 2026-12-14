# shellcheck shell=bash
# Shared by the desk evidence scripts (itsm-permissions.sh, scenario-a.sh, scenario-b.sh) and itsm-smoke.sh.
# Passwords come from Secret keycloak/desk-users (scripts/itsm-identities.sh) and are never printed; tokens
# neither. Needs `oc` logged in to the cluster.
ITSM_SERVERS="sn-incident sn-change sn-knowledge sn-cmdb service-health package-ops"
ITSM_GW="https://mcp.apps.$(oc get dns cluster -o jsonpath='{.spec.baseDomain}')/mcp"
ITSM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# the desk's realm and clients: ITSM_REALM in gitops/envs/secured/itsm-realm.env (the one setting)
# shellcheck source=../itsm-realm.sh
. "$ITSM_ROOT/scripts/itsm-realm.sh"

itsm_password() { oc extract secret/desk-users -n keycloak --keys="$1" --to=- 2>/dev/null; }
# the token the secured portal's agent presents for <user> at the gateway (token exchange, scripts/agent-token.sh)
itsm_agent_token() { USER_PASSWORD="$(itsm_password "$1")" KC_REALM="$ITSM_REALM" KC_CLI_CLIENT="$ITSM_CLI_CLIENT" \
  "$ITSM_ROOT/scripts/agent-token.sh" "$1"; }
# the user's own login token (what the portal's /agent/ask receives as the caller)
itsm_user_token() { KC_REALM="$ITSM_REALM" KC_CLI_CLIENT="$ITSM_CLI_CLIENT" "$ITSM_ROOT/scripts/token.sh" "$1" "$(itsm_password "$1")"; }

itsm_portal() {  # itsm_portal free|secured: the portal host
  case "$1" in
    free) oc get route portal-free -n parasol-free -o jsonpath='{.spec.host}';;
    secured) oc get route portal -n parasol-secured -o jsonpath='{.spec.host}';;
    *) echo "unknown env $1" >&2; return 2;;
  esac
}

# ---- The write guard: the only way a script may write to the secured side ----------------------------------
# The secured tool servers may run on the ServiceNow instance (gitops/envs/itsm-secured, store switch), so a
# write there may land in the instance. itsm_write_guard [--memory-only] allows writes only when:
#   ITSM_SMOKE_WRITE=yes is set (otherwise return 3: the caller reports the step SKIPPED);
#   for each of sn-incident, sn-change, sn-knowledge and sn-cmdb: the Deployment and its pods can be read, the
#   rollout is complete (generation observed; replicas = updated = ready = available = pods >= 1; no pod
#   terminating or not ready), and every pod's ITSM_BACKEND equals the store the Deployment declares (a literal
#   value, or the ConfigMap it references, read too);
#   the four agree on one store; with --memory-only that store must be memory; on servicenow the reset must be
#   able to run (SN_URL, SN_CLIENT_ID, SN_CLIENT_SECRET set; the seed's manifest present).
# Anything else returns 4 (refused) and sends nothing. Every oc call is checked for its exit code and for empty
# output; there is no default store. Two separate states: ITSM_WRITE_ARMED=1 (writing is allowed now) and
# ITSM_RESET_STORE=memory|servicenow (a reset is owed). The first allowed call sets both; a later refusal clears
# ITSM_WRITE_ARMED only, so the writes already sent are still reset: itsm_write_reset resets ITSM_RESET_STORE
# (call it on exit, whatever happened). Calling the guard again re-reads everything and refuses if the store is
# not the one of the first allowed call.
ITSM_WRITE_ARMED=0 ITSM_WRITE_STORE="" ITSM_RESET_STORE=""
itsm_guard_refuse() { echo "write guard: REFUSED: $*" >&2; ITSM_WRITE_ARMED=0; return 4; }
itsm_write_guard() {
  local only=${1:-} ns=itsm-secured d dj pj decl cm cmv pods p v store="" prev=$ITSM_RESET_STORE
  if [ "${ITSM_SMOKE_WRITE:-}" != yes ]; then
    echo "write guard: ITSM_SMOKE_WRITE=yes not set: nothing is written to the secured side" >&2; ITSM_WRITE_ARMED=0; return 3
  fi
  for d in sn-incident sn-change sn-knowledge sn-cmdb; do
    dj=$(oc get deploy "$d" -n $ns -o json 2>/dev/null) || { itsm_guard_refuse "cannot read deploy/$d"; return 4; }
    [ -n "$dj" ] || { itsm_guard_refuse "empty answer for deploy/$d"; return 4; }
    # prints "<replicas> literal <value>" or "<replicas> configmap <name>"; exit 1 if the rollout is not complete
    decl=$(python3 -c '
import json, sys
d = json.loads(sys.argv[1]); sp, st = d.get("spec", {}), d.get("status", {})
r = sp.get("replicas")
ok = isinstance(r, int) and r >= 1 and st.get("observedGeneration") == d["metadata"].get("generation") \
     and all(st.get(k) == r for k in ("replicas", "updatedReplicas", "readyReplicas", "availableReplicas")) \
     and not st.get("unavailableReplicas")
envs = [e for c in sp["template"]["spec"]["containers"] for e in c.get("env", []) if e.get("name") == "ITSM_BACKEND"]
if not ok or len(envs) != 1: sys.exit(1)
e = envs[0]
if "value" in e:
    if not e["value"]: sys.exit(1)
    print(r, "literal", e["value"])
else: print(r, "configmap", e["valueFrom"]["configMapKeyRef"]["name"])
' "$dj" 2>/dev/null) || { itsm_guard_refuse "deploy/$d: rollout not complete or store not declared once"; return 4; }
    set -- $decl
    local want=${1:-} kind=${2:-} ref=${3:-}
    if [ "$kind" = configmap ]; then
      cmv=$(oc get cm "$ref" -n $ns -o jsonpath='{.data.ITSM_BACKEND}' 2>/dev/null) || { itsm_guard_refuse "cannot read cm/$ref"; return 4; }
    else cmv=$ref; fi
    case "$cmv" in memory|servicenow) ;; *) itsm_guard_refuse "deploy/$d declares store '${cmv}'"; return 4;; esac
    pj=$(oc get pods -n $ns -l app="$d" -o json 2>/dev/null) || { itsm_guard_refuse "cannot list pods of $d"; return 4; }
    [ -n "$pj" ] || { itsm_guard_refuse "empty pod list for $d"; return 4; }
    pods=$(python3 -c '
import json, sys
items = json.loads(sys.argv[1]).get("items", [])
want = int(sys.argv[2])
good = [p["metadata"]["name"] for p in items if not p["metadata"].get("deletionTimestamp")
        and p.get("status", {}).get("phase") == "Running"
        and any(c.get("type") == "Ready" and c.get("status") == "True" for c in p["status"].get("conditions", []))]
if len(items) != want or len(good) != want: sys.exit(1)
print(" ".join(good))
' "$pj" "$want" 2>/dev/null) || { itsm_guard_refuse "$d: pods not exactly $want running and ready"; return 4; }
    for p in $pods; do
      v=$(oc exec -n $ns "$p" -- printenv ITSM_BACKEND 2>/dev/null) || { itsm_guard_refuse "cannot read the store of pod $p"; return 4; }
      [ "$v" = "$cmv" ] || { itsm_guard_refuse "pod $p runs '${v}', $d declares '$cmv'"; return 4; }
    done
    [ -z "$store" ] || [ "$store" = "$cmv" ] || { itsm_guard_refuse "the servers disagree: $store and $cmv"; return 4; }
    store=$cmv
  done
  [ -z "$prev" ] || [ "$prev" = "$store" ] || { itsm_guard_refuse "the store changed from $prev to $store"; return 4; }
  if [ "$store" = servicenow ]; then
    [ "$only" != --memory-only ] || { itsm_guard_refuse "this script writes on the packaged data only; the store is servicenow"; return 4; }
    [ -n "${SN_URL:-}" ] && [ -n "${SN_CLIENT_ID:-}" ] && [ -n "${SN_CLIENT_SECRET:-}" ] \
      || { itsm_guard_refuse "store servicenow: the reset needs SN_URL, SN_CLIENT_ID and SN_CLIENT_SECRET in this shell"; return 4; }
    [ -f "${ITSM_MANIFEST:-$ITSM_ROOT/apps/mcp-servers/itsm/.manifest.json}" ] \
      || { itsm_guard_refuse "store servicenow: no seed manifest here, the reset could not run"; return 4; }
  fi
  ITSM_WRITE_STORE=$store ITSM_WRITE_ARMED=1 ITSM_RESET_STORE=$store
  echo "write guard: allowed on the $store store (reset armed)" >&2
}
itsm_write_reset() {  # puts back the store of the first allowed guard call, even after a later refusal; 0 if none
  [ -n "${ITSM_RESET_STORE:-}" ] || return 0
  case "$ITSM_RESET_STORE" in
    memory) "$ITSM_ROOT/scripts/itsm-reset.sh" secured ;;
    servicenow) "$ITSM_ROOT/scripts/itsm-reset.sh" --servicenow ;;
    *) echo "write guard: no store to reset" >&2; return 1 ;;
  esac
}
itsm_http() {  # itsm_http <METHOD> <env> <user> <path> [json body]: the portal as the user's login. Writes the
              # response body to stdout and its HTTP status to the file $ITSM_CODE_FILE; non-zero if no response.
  local host tok
  if [ "$2" = secured ] && [ "$1" != GET ] && [ "${ITSM_WRITE_ARMED:-0}" != 1 ]; then
    echo "{\"error\":\"$1 on the secured side without the write guard (itsm_write_guard)\"}"; echo 000 >"$ITSM_CODE_FILE"; return 1
  fi
  host=$(itsm_portal "$2") && [ -n "$host" ] || { echo "{\"error\":\"no portal route in $2\"}"; echo 000 >"$ITSM_CODE_FILE"; return 1; }
  tok=$(itsm_user_token "$3") && [ -n "$tok" ] || { echo "{\"error\":\"login failed for $3\"}"; echo 000 >"$ITSM_CODE_FILE"; return 1; }
  local out
  out=$(curl -sk -m 180 -X "$1" "https://$host$4" -H "Authorization: Bearer $tok" -H 'content-type: application/json' \
    ${5:+-d "$5"} -w '\n%{http_code}') || { echo "{\"error\":\"no response from $host$4\"}"; echo 000 >"$ITSM_CODE_FILE"; return 1; }
  printf '%s\n' "${out%$'\n'*}"; printf '%s\n' "${out##*$'\n'}" >"$ITSM_CODE_FILE"
}
ITSM_CODE_FILE=$(mktemp "${TMPDIR:-/tmp}/itsm-code.XXXXXX"); trap 'rm -f "$ITSM_CODE_FILE"' EXIT
itsm_code() { cat "$ITSM_CODE_FILE"; }

itsm_ask() {  # itsm_ask <env> <user> <question>: POST /agent/ask as the user; prints the JSON answer.
              # Non-zero on no response, a status other than 200, a body that is not JSON, or a top-level error.
  local body q
  q=$(printf '%s' "$3" | python3 -c 'import sys,json;print(json.dumps({"question":sys.stdin.read()}))')
  body=$(itsm_http POST "$1" "$2" /agent/ask "$q"); local rc=$?
  printf '%s\n' "$body"
  [ $rc = 0 ] && [ "$(itsm_code)" = 200 ] || return 1
  python3 -c 'import sys,json; r=json.loads(sys.argv[1]); sys.exit(1 if not isinstance(r, dict) or r.get("error") else 0)' "$body" 2>/dev/null
}

itsm_calls() {  # itsm_calls <answer JSON>: one line per tool call (tool, number, outcome, reason), then the full
                # answer and its trace ID. Non-zero if the answer is not JSON or carries an error.
  python3 -c '
import sys, json
try:
    r = json.loads(sys.argv[1]); assert isinstance(r, dict)
except Exception:
    print("  not a JSON answer:", sys.argv[1]); sys.exit(1)
for c in r.get("toolCalls") or []:
    print("  %-28s %-12s %s%s" % (c.get("tool"), c.get("number") or "", c.get("outcome"),
                                  ("  (" + c["reason"] + ")") if c.get("reason") else ""))
if not r.get("toolCalls"): print("  (no tool calls)")
print("  answer:", (r.get("answer") or "").strip().replace("\n", "\n          "))
print("  traceId:", r.get("traceId") or "(none)")
if r.get("error"): print("  error:", r["error"]); sys.exit(1)' "$1"
}

itsm_expect() {  # itsm_expect <answer JSON> <rule>...: rules are ok:<tool> (at least one call of the tool succeeded)
                 # and not-ok:<tool> (no call of the tool succeeded). Prints ok/FAIL per rule; non-zero if any fails.
  python3 -c '
import sys, json
try: r = json.loads(sys.argv[1])
except Exception: r = {}
calls = (r.get("toolCalls") or []) if isinstance(r, dict) else []
fail = 0
for rule in sys.argv[2:]:
    kind, tool = rule.split(":", 1)
    n = sum(1 for c in calls if c.get("tool") == tool and c.get("outcome") == "success")
    good = n > 0 if kind == "ok" else n == 0
    print("  %s %s succeeded %d time(s) (expected %s)" % ("ok  " if good else "FAIL", tool, n, "at least once" if kind == "ok" else "never"))
    fail |= not good
sys.exit(1 if fail else 0)' "$@"
}

itsm_scene() {  # itsm_scene <env> <user> <question> <rule>...: ask, show the calls, check the rules; non-zero on
                # any failure (a failed request counts, so printable output alone never passes)
  local ans rc=0
  echo "== $1: $2 asks: $3"
  ans=$(itsm_ask "$1" "$2" "$3") || { echo "  FAIL request (HTTP $(itsm_code))"; rc=1; }
  itsm_calls "$ans" || rc=1
  if [ $rc = 0 ]; then itsm_expect "$ans" "${@:4}" || rc=1; else echo "  FAIL outcome not checked: the request failed"; fi
  return $rc
}

itsm_forced() {  # itsm_forced <expected code> <user> <server> <tool> <json args>: a direct tools/call through the
                 # gateway with the user's agent token; prints the HTTP code and the gateway's reason; 0 if as expected
  local want=$1 out code
  [ "${ITSM_WRITE_ARMED:-0}" = 1 ] || { echo "  $2 -> $4: not sent (no write guard: itsm_write_guard)"; return 1; }
  out=$("$ITSM_ROOT/scripts/evidence/mcp-call.sh" "$ITSM_GW" "$(itsm_agent_token "$2")" "itsm-secured/$3" "$4" "$5")
  code=${out##*|}
  echo "  $2 -> $4 $5 (virtual server itsm-secured/$3): HTTP $code (expected $want)"
  [ "$code" = 200 ] || echo "  reason: $(printf '%s' "${out%|*}" | head -c 300)"
  [ "$code" = "$want" ]
}
