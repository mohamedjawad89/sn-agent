#!/usr/bin/env bash
# Idempotent: create/update the portal's confidential OIDC client in the desk's realm (ITSM_REALM in
# gitops/envs/secured/itsm-realm.env, scripts/itsm-realm.sh: parasol -> client parasol-portal, msg -> msg-desk-portal)
# (quarkus-oidc web-app for the portal login), and mirror its secret and realm URL into a k8s Secret in
# parasol-free and parasol-secured. The client secret is NEVER printed or committed. In realm msg it also sets the
# issuer of this cluster's ServiceAccount tokens, which the desk agent signs in with.
# The portals log in against that realm only: with msg, the Parasol personas cannot log in to the portals.
# Browser login only (authorization code). The scripts log personas in through the public client
# parasol-demo-cli (scripts/agent-clients.sh), so direct grants stay off here.
# Usage: scripts/portal-oidc-client.sh   (oc login as admin; Keycloak admin login via scripts/keycloak-admin.sh)
#        scripts/portal-oidc-client.sh --save-parasol
#          with the desk on realm msg: ensures realm parasol's client parasol-portal and writes its login as Secret
#          parasol-portal-oidc-parasol only, the copy scripts/itsm-realm-apply.sh restores for the switch back to
#          parasol. The live Secret parasol-portal-oidc and the portals are not touched. On a cluster installed with
#          msg from the start nothing else makes that copy, so without it there is no parasol fallback.
set -euo pipefail

# shellcheck source=keycloak-admin.sh
. "$(dirname "$0")/keycloak-admin.sh"   # KC_USER / KC_PASS
# shellcheck source=itsm-realm.sh
. "$(dirname "$0")/itsm-realm.sh"       # ITSM_REALM, the one setting

DOMAIN="$(oc get ingresses.config/cluster -o jsonpath='{.spec.domain}')"
KC="https://sso.${DOMAIN}"
REALM=$ITSM_REALM
CLIENT_ID=$ITSM_PORTAL_CLIENT
SECRET_NAME=parasol-portal-oidc
case "${1:-}" in
  "") ;;
  --save-parasol)
    [ "$ITSM_REALM" = msg ] || { echo "--save-parasol is for a desk on realm msg (ITSM_REALM is $ITSM_REALM)" >&2; exit 2; }
    REALM=parasol CLIENT_ID=parasol-portal SECRET_NAME=parasol-portal-oidc-parasol ;;
  *) echo "usage: $0 [--save-parasol]" >&2; exit 2 ;;
esac

echo "keycloak=$KC realm=$REALM client=$CLIENT_ID"

TOKEN="$(curl -sk "$KC/realms/master/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=admin-cli \
  --data-urlencode "username=$KC_USER" --data-urlencode "password=$KC_PASS" \
  | jq -r .access_token)"
[ -n "$TOKEN" ] && [ "$TOKEN" != null ] || { echo "failed to get admin token"; exit 1; }

# Realm msg only: its public URL, so its tokens carry the issuer the portal and the gateway expect. The import sets it
# through the platform-keycloak Application; a realm msg imported before that Application was re-rendered keeps the
# CLUSTER_DOMAIN placeholder (an import never updates a realm), so it is set here as well. Realm parasol: never.
if [ "$REALM" = msg ]; then
  # the realm's whole attribute map with frontendUrl set: a PUT replaces the map, so the other attributes are sent back
  attrs="$(curl -skf "$KC/admin/realms/msg" -H "Authorization: Bearer $TOKEN" | jq -c --arg u "$KC" '(.attributes // {}) + {frontendUrl:$u}')"
  [ -n "$attrs" ] && [ "$attrs" != null ] || { echo "realm msg not readable"; exit 1; }
  code="$(curl -sk -X PUT "$KC/admin/realms/msg" -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -d "$(jq -nc --argjson a "$attrs" '{attributes:$a}')" -o /dev/null -w '%{http_code}')"
  [ "$code" = 204 ] || { echo "realm msg frontendUrl FAILED http=$code"; exit 1; }
  echo "realm msg frontendUrl $KC http=$code"
fi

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
  --arg name "$([ "$REALM" = msg ] && echo 'MSG Service Desk portal (web-app)' || echo 'Parasol claims portal (web-app)')" \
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
if [ "$REALM" = msg ]; then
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
fi
echo "DONE"
