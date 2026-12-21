#!/usr/bin/env bash
# agent-token.sh <user> [agent]  : print the token an agent would present for <user> at the MCP gateway:
# the user's login token (scripts/token.sh) exchanged at Keycloak by the agent (default claims-agent ->
# parasol-claims-agent; fraud-agent -> parasol-fraud-agent, chained through the claims agent as in
# production). The agent authenticates with a short-lived token of its ServiceAccount in parasol-secured,
# exactly like the pod does. sub = the user, azp = the agent, roles = the user's AND the agent's ceiling.
# agent-token.sh --self : the desk agent's OWN token (msg-desk-agent, realm msg, client credentials; no user, no
# password), as the secured portal takes it when nobody is signed in. It carries no tool role: enough for the gateway's
# handshake (scripts/authorino-tls.sh), not for a tool.
# KC_REALM: another realm (the desk: scripts/evidence/itsm-lib.sh); same ServiceAccount, token audience = that realm.
set -euo pipefail
u=${1:?user}; agent=${2:-claims-agent}
here="$(dirname "$0")"
KC=${KC_URL:-https://sso.apps.$(oc get dns cluster -o jsonpath='{.spec.baseDomain}')}
if [ "$u" = --self ]; then   # always realm msg, whatever KC_REALM says: msg-desk-agent exists only there
  a=$(oc create token claims-agent -n parasol-secured --audience="$KC/realms/msg" --duration=10m)
  curl -sk --connect-timeout 5 --max-time 15 -X POST "$KC/realms/msg/protocol/openid-connect/token" -d grant_type=client_credentials \
    -d client_assertion_type=urn:ietf:params:oauth:client-assertion-type:jwt-bearer --data-urlencode "client_assertion=$a" \
    | python3 -c 'import sys,json; r=json.load(sys.stdin); print(r["access_token"]) if "access_token" in r else sys.exit("agent login failed: %s" % r.get("error_description", r.get("error")))'
  exit
fi
REALM=${KC_REALM:-parasol}
exchange() {  # exchange <service account> <subject token>
  local a; a=$(oc create token "$1" -n parasol-secured --audience="$KC/realms/$REALM" --duration=10m)
  curl -sk -X POST "$KC/realms/$REALM/protocol/openid-connect/token" \
    -d grant_type=urn:ietf:params:oauth:grant-type:token-exchange \
    -d client_assertion_type=urn:ietf:params:oauth:client-assertion-type:jwt-bearer --data-urlencode "client_assertion=$a" \
    --data-urlencode "subject_token=$2" -d subject_token_type=urn:ietf:params:oauth:token-type:access_token \
    | python3 -c 'import sys,json; r=json.load(sys.stdin); print(r["access_token"]) if "access_token" in r else sys.exit("exchange failed: %s" % r.get("error_description", r))'
}
# USER_PASSWORD: the login password when it is not the username (desk users: scripts/evidence/itsm-lib.sh)
t=$(exchange claims-agent "$("$here/token.sh" "$u" "${USER_PASSWORD:-$u}")")
[ "$agent" = fraud-agent ] && t=$(exchange fraud-agent "$t")
echo "$t"
