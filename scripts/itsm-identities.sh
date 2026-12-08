#!/usr/bin/env bash
# Brightline identities in Keycloak realm 'parasol'. Idempotent.
# Usage: scripts/itsm-identities.sh users
#   users: groups itsm-readers, itsm-agents, itsm-change-managers; users lena (Lena Brandt, service-desk agent:
#          readers + agents) and omar (Omar Haddad, change manager: readers + agents + change-managers).
#          Passwords come from Secret keycloak/brightline-users (keys lena, omar). Set it yourself first, e.g.
#            oc create secret generic brightline-users -n keycloak --from-literal=lena=... --from-literal=omar=...
#          or let this script create it with random passwords. They are never printed; read one with
#            oc extract secret/brightline-users -n keycloak --keys=lena --to=-
#          Re-running applies the Secret's current passwords.
# The clients and roles for the secured path (R2) are a later part of this script.
set -euo pipefail
[ "${1:-}" = users ] || { echo "usage: $0 users" >&2; exit 2; }

# shellcheck source=keycloak-admin.sh
. "$(dirname "$0")/keycloak-admin.sh"   # KC_USER / KC_PASS

SECRET_NS=keycloak SECRET=brightline-users
if ! oc get secret "$SECRET" -n "$SECRET_NS" >/dev/null 2>&1; then
  oc create secret generic "$SECRET" -n "$SECRET_NS" \
    --from-literal=lena="$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-16)" \
    --from-literal=omar="$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-16)" >/dev/null
  echo "created Secret $SECRET_NS/$SECRET with random passwords (not printed)"
fi
pw() { oc get secret "$SECRET" -n "$SECRET_NS" -o jsonpath="{.data.$1}" | base64 -d; }

DOMAIN="$(oc get ingresses.config/cluster -o jsonpath='{.spec.domain}')"
KC="https://sso.${DOMAIN}"
API="$KC/admin/realms/parasol"
TOKEN="$(curl -sk "$KC/realms/master/protocol/openid-connect/token" \
  -d grant_type=password -d client_id=admin-cli \
  --data-urlencode "username=$KC_USER" --data-urlencode "password=$KC_PASS" | jq -r .access_token)"
[ -n "$TOKEN" ] && [ "$TOKEN" != null ] || { echo "failed to get admin token"; exit 1; }
AUTH=(-H "Authorization: Bearer $TOKEN")

group_id() { curl -sk "${AUTH[@]}" -G "$API/groups" --data-urlencode "search=$1" | jq -r ".[] | select(.name==\"$1\") | .id" | head -1; }
user_id()  { curl -sk "${AUTH[@]}" "$API/users?username=$1&exact=true" | jq -r '.[0].id // empty'; }

for g in itsm-readers itsm-agents itsm-change-managers; do
  if [ -z "$(group_id "$g")" ]; then
    curl -sk "${AUTH[@]}" -X POST "$API/groups" -H 'Content-Type: application/json' -d "{\"name\":\"$g\"}" \
      -o /dev/null -w "create group $g http=%{http_code}\n"
  else
    echo "group $g exists"
  fi
done

user() {  # user <username> <first> <last> <group ...>
  local u="$1" first="$2" last="$3"; shift 3
  local id
  id="$(user_id "$u")"
  if [ -z "$id" ]; then
    jq -n --arg u "$u" --arg f "$first" --arg l "$last" \
      '{username:$u, enabled:true, emailVerified:true, firstName:$f, lastName:$l, email:($u+"@brightline.example"), requiredActions:[]}' \
      | curl -sk "${AUTH[@]}" -X POST "$API/users" -H 'Content-Type: application/json' -d @- -o /dev/null -w "create user $u http=%{http_code}\n"
    id="$(user_id "$u")"
  else
    echo "user $u exists"
  fi
  [ -n "$id" ] || { echo "missing user id for $u"; exit 1; }
  # password from the Secret, sent on stdin so it is in no command line or log
  pw "$u" | jq -R '{type:"password", value:., temporary:false}' \
    | curl -sk "${AUTH[@]}" -X PUT "$API/users/$id/reset-password" -H 'Content-Type: application/json' -d @- \
      -o /dev/null -w "set password $u http=%{http_code}\n"
  for g in "$@"; do
    curl -sk "${AUTH[@]}" -X PUT "$API/users/$id/groups/$(group_id "$g")" -o /dev/null -w "join $u to $g http=%{http_code}\n"
  done
}
user lena Lena Brandt itsm-readers itsm-agents
user omar Omar Haddad itsm-readers itsm-agents itsm-change-managers
