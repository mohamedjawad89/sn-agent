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

itsm_http() {  # itsm_http <METHOD> <env> <user> <path> [json body]: the portal as the user's login. Writes the
              # response body to stdout and its HTTP status to the file $ITSM_CODE_FILE; non-zero if no response.
  local host tok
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
  out=$("$ITSM_ROOT/scripts/evidence/mcp-call.sh" "$ITSM_GW" "$(itsm_agent_token "$2")" "itsm-secured/$3" "$4" "$5")
  code=${out##*|}
  echo "  $2 -> $4 $5 (virtual server itsm-secured/$3): HTTP $code (expected $want)"
  [ "$code" = 200 ] || echo "  reason: $(printf '%s' "${out%|*}" | head -c 300)"
  [ "$code" = "$want" ]
}
