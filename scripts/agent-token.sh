#!/usr/bin/env bash
# agent-token.sh <user> : print the token the desk agent presents for <user> at the MCP gateway: the user's login
# token (scripts/token.sh) exchanged at Keycloak realm msg by msg-desk-agent. The agent authenticates with a
# short-lived token of ServiceAccount claims-agent in parasol-secured, exactly like the portal's pod does.
# sub = the user, azp = msg-desk-agent, roles = the user's AND the agent's ceiling.
# agent-token.sh --self : the desk agent's OWN token (client credentials; no user, no password), as the secured
# portal takes it when nobody is signed in. It carries no tool role: enough for the gateway's handshake
# (scripts/authorino-tls.sh), not for a tool.
set -euo pipefail
u=${1:?user}
here="$(dirname "$0")"
KC=${KC_URL:-https://sso.apps.$(oc get dns cluster -o jsonpath='{.spec.baseDomain}')}
if [ "$u" = --self ]; then   # realm msg: msg-desk-agent exists only there
  a=$(oc create token claims-agent -n parasol-secured --audience="$KC/realms/msg" --duration=10m)
  curl -sk --connect-timeout 5 --max-time 15 -X POST "$KC/realms/msg/protocol/openid-connect/token" -d grant_type=client_credentials \
    -d client_assertion_type=urn:ietf:params:oauth:client-assertion-type:jwt-bearer --data-urlencode "client_assertion=$a" \
    | python3 -c 'import sys,json; r=json.load(sys.stdin); print(r["access_token"]) if "access_token" in r else sys.exit("agent login failed: %s" % r.get("error_description", r.get("error")))'
  exit
fi
exchange() {  # exchange <subject token>
  local a; a=$(oc create token claims-agent -n parasol-secured --audience="$KC/realms/msg" --duration=10m)
  curl -sk -X POST "$KC/realms/msg/protocol/openid-connect/token" \
    -d grant_type=urn:ietf:params:oauth:grant-type:token-exchange \
    -d client_assertion_type=urn:ietf:params:oauth:client-assertion-type:jwt-bearer --data-urlencode "client_assertion=$a" \
    --data-urlencode "subject_token=$1" -d subject_token_type=urn:ietf:params:oauth:token-type:access_token \
    | python3 -c 'import sys,json; r=json.load(sys.stdin); print(r["access_token"]) if "access_token" in r else sys.exit("exchange failed: %s" % r.get("error_description", r.get("error")))'
}
# USER_PASSWORD: the login password; without it scripts/token.sh reads it from Secret keycloak/desk-users
t=$(exchange "$("$here/token.sh" "$u" ${USER_PASSWORD:+"$USER_PASSWORD"})")
echo "$t"
