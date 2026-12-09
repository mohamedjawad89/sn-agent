# shellcheck shell=bash
# Shared by the Brightline evidence scripts (itsm-permissions.sh, scenario-a.sh, scenario-b.sh) and itsm-smoke.sh.
# Passwords come from Secret keycloak/brightline-users (scripts/itsm-identities.sh) and are never printed; tokens
# neither. Needs `oc` logged in to the cluster.
ITSM_SERVERS="sn-incident sn-change sn-knowledge sn-cmdb service-health"
ITSM_GW="https://mcp.apps.$(oc get dns cluster -o jsonpath='{.spec.baseDomain}')/mcp"
ITSM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

itsm_password() { oc extract secret/brightline-users -n keycloak --keys="$1" --to=- 2>/dev/null; }
# the token the secured portal's agent presents for <user> at the gateway (token exchange, scripts/agent-token.sh)
itsm_agent_token() { USER_PASSWORD="$(itsm_password "$1")" "$ITSM_ROOT/scripts/agent-token.sh" "$1"; }
# the user's own login token (what the portal's /agent/ask receives as the caller)
itsm_user_token() { "$ITSM_ROOT/scripts/token.sh" "$1" "$(itsm_password "$1")"; }

itsm_portal() {  # itsm_portal free|secured: the portal host
  case "$1" in
    free) oc get route portal-free -n parasol-free -o jsonpath='{.spec.host}';;
    secured) oc get route portal -n parasol-secured -o jsonpath='{.spec.host}';;
    *) echo "unknown env $1" >&2; return 2;;
  esac
}

itsm_ask() {  # itsm_ask <env> <user> <question>: POST /agent/ask as the user; prints the JSON answer
  local host tok
  host=$(itsm_portal "$1") && [ -n "$host" ] || { echo "{\"error\":\"no portal route in $1\"}"; return 1; }
  tok=$(itsm_user_token "$2") || { echo "{\"error\":\"login failed for $2\"}"; return 1; }
  curl -sk -m 180 "https://$host/agent/ask" -H "Authorization: Bearer $tok" -H 'content-type: application/json' \
    -d "{\"question\":$(printf '%s' "$3" | python3 -c 'import sys,json;print(json.dumps(sys.stdin.read()))')}"
}

itsm_calls() {  # itsm_calls <answer JSON>: one line per tool call: tool, number, outcome; then the answer text
  python3 -c '
import sys, json
r = json.loads(sys.argv[1])
if r.get("error"): print("  error:", r["error"])
for c in r.get("toolCalls") or []:
    print("  %-28s %-12s %s" % (c.get("tool"), c.get("number") or "", c.get("outcome")))
if not r.get("toolCalls"): print("  (no tool calls)")
a = (r.get("answer") or "").strip().replace("\n", " ")
print("  answer:", a[:300] + ("..." if len(a) > 300 else ""))' "$1"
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
