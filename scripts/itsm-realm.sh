# shellcheck shell=bash
# Sourced by the desk scripts: the service desk's Keycloak realm and its client names in that realm.
# The realm is msg, written as ITSM_REALM=msg in gitops/envs/secured/itsm-realm.env; the secured portal reads the same
# file through ConfigMap itsm-realm (README, "Desk realm"). Any other value stops the script.
#   ITSM_REALM          msg
#   ITSM_PORTAL_CLIENT  the portal login client (Secret parasol-portal-oidc, scripts/portal-oidc-client.sh)
#   ITSM_AGENT_CLIENT   the secured portal's agent identity (token exchange; azp at the MCP gateway)
#   ITSM_CLI_CLIENT     the headless login of the scripts (scripts/token.sh)
_itsm_realm_file="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/gitops/envs/secured/itsm-realm.env"
ITSM_REALM="$(sed -n 's/^ITSM_REALM=//p' "$_itsm_realm_file" 2>/dev/null | tail -1 | tr -d '[:space:]')"
case "$ITSM_REALM" in
  msg) ITSM_PORTAL_CLIENT=msg-desk-portal ITSM_AGENT_CLIENT=msg-desk-agent ITSM_CLI_CLIENT=msg-desk-cli ;;
  *) echo "ITSM_REALM must be msg in $_itsm_realm_file (got '${ITSM_REALM}'); the desk has no other realm" >&2
     unset _itsm_realm_file; return 1 2>/dev/null || exit 1 ;;
esac
unset _itsm_realm_file
