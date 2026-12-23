#!/usr/bin/env bash
# token.sh <user> : print a Keycloak access token for a desk user of realm msg, logged in headlessly
# through the public client msg-desk-cli (password grant only; the portal client is browser-only). The
# password comes from USER_PASSWORD, else from Secret keycloak/desk-users (scripts/itsm-identities.sh). It is never
# printed and in no command line: every process of the machine can read those. At the MCP
# gateway this token is refused as "not via an approved agent" (azp=msg-desk-cli): only the agent's on-behalf-of
# token gets through (scripts/agent-token.sh). Scope groups: the token names the user's groups, like a portal login.
set -euo pipefail
u=${1:?user}
# shellcheck source=itsm-realm.sh
. "$(dirname "$0")/itsm-realm.sh"
p=${USER_PASSWORD:-$(oc extract secret/desk-users -n keycloak --keys="$u" --to=- 2>/dev/null || true)}
[ -n "$p" ] || { echo "no password for $u (Secret keycloak/desk-users, scripts/itsm-identities.sh)" >&2; exit 1; }
KC=${KC_URL:-https://sso.apps.$(oc get dns cluster -o jsonpath='{.spec.baseDomain}')}
printf '%s' "$p" | curl -sk -X POST "$KC/realms/$ITSM_REALM/protocol/openid-connect/token" \
  -d grant_type=password -d client_id="$ITSM_CLI_CLIENT" \
  -d username="$u" --data-urlencode password@- -d "scope=openid groups" \
  | python3 -c 'import sys,json; r=json.load(sys.stdin); print(r["access_token"]) if "access_token" in r else sys.exit("login failed: %s" % r.get("error_description", r.get("error")))'
