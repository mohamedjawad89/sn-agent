#!/usr/bin/env bash
# Idempotent: create/update the portal's confidential OIDC client msg-desk-portal in the desk's realm msg
# (gitops/envs/secured/itsm-realm.env, scripts/itsm-realm.sh) for the portal login (quarkus-oidc web-app), and mirror
# its secret and realm URL into Secret parasol-portal-oidc in parasol-free and parasol-secured. The client secret is
# NEVER printed or committed. It also sets the issuer of this cluster's ServiceAccount tokens, which the desk agent
# signs in with. Browser login only (authorization code). The scripts log desk users in through the public client
# msg-desk-cli (scripts/token.sh), so direct grants stay off here.
# Usage: scripts/portal-oidc-client.sh   (oc login as admin; Keycloak admin login via scripts/keycloak-admin.sh)
set -euo pipefail

# shellcheck source=keycloak-admin.sh
. "$(dirname "$0")/keycloak-admin.sh"   # KC_USER / KC_PASS
# shellcheck source=itsm-realm.sh
. "$(dirname "$0")/itsm-realm.sh"       # ITSM_REALM: msg

DOMAIN="$(oc get ingresses.config/cluster -o jsonpath='{.spec.domain}')"
KC="https://sso.${DOMAIN}"
REALM=$ITSM_REALM
CLIENT_ID=$ITSM_PORTAL_CLIENT
SECRET_NAME=parasol-portal-oidc
[ $# -eq 0 ] || { echo "usage: $0" >&2; exit 2; }

echo "keycloak=$KC realm=$REALM client=$CLIENT_ID"

TOKEN="$(curl -sk "$KC/realms/master/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=admin-cli \
  --data-urlencode "username=$KC_USER" --data-urlencode "password=$KC_PASS" \
  | jq -r .access_token)"
[ -n "$TOKEN" ] && [ "$TOKEN" != null ] || { echo "failed to get admin token"; exit 1; }

# Realm msg: its public URL, so its tokens carry the issuer the portal and the gateway expect. The import sets it
# through the platform-keycloak Application; a realm msg imported before that Application was re-rendered keeps the
# CLUSTER_DOMAIN placeholder (an import never updates a realm), so it is set here as well.
# the realm's whole attribute map with frontendUrl set: a PUT replaces the map, so the other attributes are sent back
attrs="$(curl -skf "$KC/admin/realms/msg" -H "Authorization: Bearer $TOKEN" | jq -c --arg u "$KC" '(.attributes // {}) + {frontendUrl:$u}')"
[ -n "$attrs" ] && [ "$attrs" != null ] || { echo "realm msg not readable"; exit 1; }
code="$(curl -sk -X PUT "$KC/admin/realms/msg" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d "$(jq -nc --argjson a "$attrs" '{attributes:$a}')" -o /dev/null -w '%{http_code}')"
[ "$code" = 204 ] || { echo "realm msg frontendUrl FAILED http=$code"; exit 1; }
echo "realm msg frontendUrl $KC http=$code"

REDIRECTS="$(jq -nc --arg d "$DOMAIN" '[
  "https://portal-free."+$d+"/*",
  "https://portal."+$d+"/*"
]')"
ORIGINS="$(jq -nc --arg d "$DOMAIN" '[
  "https://portal-free."+$d,
  "https://portal."+$d
]')"

CLIENT_JSON="$(jq -nc \
  --arg cid "$CLIENT_ID" \
  --argjson redirects "$REDIRECTS" \
  --argjson origins "$ORIGINS" \
  --arg name 'MSG Service Desk portal (web-app)' \
  '{clientId:$cid, name:$name, enabled:true,
    protocol:"openid-connect", publicClient:false, standardFlowEnabled:true,
    directAccessGrantsEnabled:false, serviceAccountsEnabled:false,
    redirectUris:$redirects, webOrigins:$origins, fullScopeAllowed:true,
    attributes:{"post.logout.redirect.uris":"+"},
    defaultClientScopes:["roles","profile","email"],
    optionalClientScopes:["groups"]}')"

UUID="$(curl -sk "$KC/admin/realms/$REALM/clients?clientId=$CLIENT_ID" \
  -H "Authorization: Bearer $TOKEN" | jq -r '.[0].id // empty')"

if [ -z "$UUID" ]; then
  echo "creating client..."
  curl -sk -X POST "$KC/admin/realms/$REALM/clients" \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -d "$CLIENT_JSON" -o /dev/null -w "create http=%{http_code}\n"
  UUID="$(curl -sk "$KC/admin/realms/$REALM/clients?clientId=$CLIENT_ID" \
    -H "Authorization: Bearer $TOKEN" | jq -r '.[0].id // empty')"
else
  echo "client exists ($UUID), updating config..."
  curl -sk -X PUT "$KC/admin/realms/$REALM/clients/$UUID" \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -d "$CLIENT_JSON" -o /dev/null -w "update http=%{http_code}\n"
fi
[ -n "$UUID" ] || { echo "client uuid not found after create"; exit 1; }

SECRET="$(curl -sk "$KC/admin/realms/$REALM/clients/$UUID/client-secret" \
  -H "Authorization: Bearer $TOKEN" | jq -r '.value // empty')"
[ -n "$SECRET" ] || { echo "no client secret returned"; exit 1; }
echo "client secret retrieved (length ${#SECRET})"

AUTH_URL="$KC/realms/$REALM"
for NS in parasol-free parasol-secured; do
  oc create secret generic "$SECRET_NAME" -n "$NS" \
    --from-literal=client-id="$CLIENT_ID" \
    --from-literal=client-secret="$SECRET" \
    --from-literal=auth-server-url="$AUTH_URL" \
    --dry-run=client -o yaml | oc apply -f - >/dev/null
  echo "secret $SECRET_NAME applied in $NS"
done

# Realm msg: identity provider openshift-sa trusts this cluster's ServiceAccount tokens, the desk agent's login (no
# client secret). The import carries the default issuer; a cluster with its own issuer needs that one. Last, so that a
# failure here does not keep the portals from starting: without it the agent gets no token and the desk no tools.
SA_ISSUER="$(oc get authentication cluster -o jsonpath='{.spec.serviceAccountIssuer}')" \
  || { echo "cluster ServiceAccount issuer not readable"; exit 1; }
SA_ISSUER="${SA_ISSUER:-https://kubernetes.default.svc}"
IDP_URL="$KC/admin/realms/msg/identity-provider/instances/openshift-sa"
# the provider as it is with the issuer set: a PUT replaces it, so its other settings are sent back
idp="$(curl -skf "$IDP_URL" -H "Authorization: Bearer $TOKEN" | jq -c --arg iss "$SA_ISSUER" 'select(.alias=="openshift-sa") | .config.issuer=$iss')" || idp=""
[ -n "$idp" ] || { echo "identity provider openshift-sa not readable in realm msg"; exit 1; }
code="$(curl -sk -X PUT "$IDP_URL" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d "$idp" -o /dev/null -w '%{http_code}')"
[ "$code" = 204 ] || { echo "identity provider openshift-sa issuer FAILED http=$code"; exit 1; }
echo "identity provider openshift-sa issuer $SA_ISSUER http=$code"
echo "DONE"
