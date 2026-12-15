#!/usr/bin/env bash
# Desk identities in the desk's Keycloak realm (ITSM_REALM in gitops/envs/secured/itsm-realm.env: parasol or msg,
# scripts/itsm-realm.sh). Idempotent.
# Usage: scripts/itsm-identities.sh users|roles|all
#   users: groups itsm-readers, itsm-agents, itsm-change-managers; users lena (Lena Brandt, service-desk agent:
#          readers + agents) and omar (Omar Haddad, change manager: readers + agents + change-managers).
#          Passwords come from Secret keycloak/desk-users (keys lena, omar). Set it yourself first, e.g.
#            oc create secret generic desk-users -n keycloak --from-literal=lena=... --from-literal=omar=...
#          or let this script create it with random passwords. They are never printed; read one with
#            oc extract secret/desk-users -n keycloak --keys=lena --to=-
#          Re-running applies the Secret's current passwords.
#          Realm msg only: msg-admin (Desk Admin), the sign-in of the Showroom Identity tab (/admin/msg/console/).
#          One role, realm-management realm-admin, which administers realm msg only: no role in master or parasol,
#          no group, no tool role. Its password is key msg-admin of the same Secret; if that key is missing it is
#          added with a random password (never printed; the other keys are not touched). It holds no desk role of
#          its own, but as realm administrator it can change anyone's access in realm msg (give itself any tool role,
#          impersonate lena or omar, reset their passwords): keep its password off screen. Read it with
#            oc extract secret/desk-users -n keycloak --keys=msg-admin --to=-
#   roles: (R2, secured path) one resource client per gateway registration (itsm-secured/<server>) with its
#          tool: roles, and each group's grants as in the permission table. The same lives in
#          gitops/platform/keycloak/realm-import.yaml and realm-msg-import.yaml (KeycloakRealmImport only creates a
#          realm, so an existing realm gets it from here). Realm parasol: the agent's ceiling is scripts/agent-clients.sh
#          (run it after this); realm msg: this step also sets the ceiling of msg-desk-agent (as the realm import).
#          package-ops is set up in realm msg only (realm-msg-import.yaml); in realm parasol this step skips it.
#          Re-running is safe: existing clients and roles are kept, grants and the ceiling are added, never removed.
set -euo pipefail
MODE="${1:-}"
case "$MODE" in users|roles|all) ;; *) echo "usage: $0 users|roles|all" >&2; exit 2;; esac

# shellcheck source=keycloak-admin.sh
. "$(dirname "$0")/keycloak-admin.sh"   # KC_USER / KC_PASS
# shellcheck source=itsm-realm.sh
. "$(dirname "$0")/itsm-realm.sh"       # ITSM_REALM, the one setting

SECRET_NS=keycloak SECRET=desk-users
if [ "$MODE" != roles ] && ! oc get secret "$SECRET" -n "$SECRET_NS" >/dev/null 2>&1; then
  oc create secret generic "$SECRET" -n "$SECRET_NS" \
    --from-literal=lena="$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-16)" \
    --from-literal=omar="$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-16)" >/dev/null
  echo "created Secret $SECRET_NS/$SECRET with random passwords (not printed)"
fi
pw() { oc get secret "$SECRET" -n "$SECRET_NS" -o jsonpath="{.data.$1}" | base64 -d; }
# Realm msg: the Secret gets key msg-admin when it lacks one (a JSON patch "add" from a private file, so the password is
# in no command line); an existing key is kept as it is.
if [ "$MODE" != roles ] && [ "$ITSM_REALM" = msg ] \
    && [ -z "$(oc get secret "$SECRET" -n "$SECRET_NS" -o jsonpath='{.data.msg-admin}')" ]; then
  patch_file="$(umask 077 && mktemp "${TMPDIR:-/tmp}/desk-users.XXXXXX")"
  # the file holds the new password (base64): removed on any exit, an interrupt included
  trap 'rm -f "$patch_file"' EXIT; trap 'exit 130' INT TERM
  openssl rand -base64 18 | tr -d '/+=\n' | cut -c1-16 | tr -d '\n' | base64 | tr -d '\n' \
    | jq -Rc '[{op:"add", path:"/data/msg-admin", value:.}]' > "$patch_file"
  oc patch secret "$SECRET" -n "$SECRET_NS" --type=json --patch-file="$patch_file" >/dev/null \
    || { rm -f "$patch_file"; echo "could not add key msg-admin to Secret $SECRET_NS/$SECRET" >&2; exit 1; }
  rm -f "$patch_file"
  echo "added key msg-admin to Secret $SECRET_NS/$SECRET with a random password (not printed)"
fi

DOMAIN="$(oc get ingresses.config/cluster -o jsonpath='{.spec.domain}')"
KC="https://sso.${DOMAIN}"
API="$KC/admin/realms/$ITSM_REALM"
echo "desk realm: $ITSM_REALM ($API)"
# The master realm's admin token lives 60 s; on a slow network a run takes longer, so fresh_auth (called at the top
# of every loop step) fetches a new one when the current one is older than 40 s.
admin_auth() {
  TOKEN="$(curl -sk "$KC/realms/master/protocol/openid-connect/token" \
    -d grant_type=password -d client_id=admin-cli \
    --data-urlencode "username=$KC_USER" --data-urlencode "password=$KC_PASS" | jq -r .access_token)"
  [ -n "$TOKEN" ] && [ "$TOKEN" != null ] || { echo "failed to get admin token"; exit 1; }
  AUTH=(-H "Authorization: Bearer $TOKEN"); TOKEN_AT=$SECONDS
}
fresh_auth() { [ $((SECONDS - TOKEN_AT)) -le 40 ] || admin_auth; }
admin_auth

# A Keycloak admin call that must answer one of the expected HTTP codes; any other code (or no answer) fails
# the run. Prints only the step and the code, never a request or response body (password bodies included).
call() {  # call "<step>" "<codes>" curl-args...
  local step="$1" ok="$2" code; shift 2
  code="$(curl -sk -o /dev/null -w '%{http_code}' "${AUTH[@]}" "$@")" || code=000
  case " $ok " in
    *" $code "*) echo "$step http=$code" ;;
    *) echo "$step FAILED http=$code" >&2; exit 1 ;;
  esac
}

group_id() { curl -sk "${AUTH[@]}" -G "$API/groups" --data-urlencode "search=$1" | jq -r ".[] | select(.name==\"$1\") | .id" | head -1; }
user_id()  { curl -sk "${AUTH[@]}" "$API/users?username=$1&exact=true" | jq -r 'if type == "array" then .[0].id // empty else empty end'; }

# --- roles (R2): the permission table, per server: group -> tools ---
PERMS='
sn-incident     itsm-readers         search_incidents get_incident
sn-incident     itsm-agents          create_incident add_work_note
sn-incident     itsm-change-managers resolve_incident
sn-change       itsm-readers         list_recent_changes get_change
sn-change       itsm-agents          create_change_request start_change_implementation
sn-change       itsm-change-managers approve_change
sn-knowledge    itsm-readers         search_articles get_article
sn-cmdb         itsm-agents          get_ci get_ci_relationships
service-health  itsm-readers         get_service_health
package-ops     itsm-readers         get_shipment_impact get_shipment list_customer_notices
package-ops     itsm-change-managers send_customer_notice
'
# Realm parasol also keeps the desk's earlier knowledge-search role tool:search_knowledge (realm-import.yaml): it is
# created and granted there next to search_articles, never removed.
if [ "$ITSM_REALM" != msg ]; then PERMS="${PERMS//search_articles get_article/search_knowledge search_articles get_article}"; fi
# an error answer (an expired token: {"error": ...}) gives empty, so the caller says what is missing, not a jq error
client_uuid() { curl -sk "${AUTH[@]}" -G "$API/clients" --data-urlencode "clientId=$1" | jq -r 'if type == "array" then .[0].id // empty else empty end'; }
# package-ops lives in realm msg only. Realm parasol stays as it is: it gets no package-ops client or roles, so the
# gateway refuses the package tools there (the portal explains the refusal; see the realm flip runbook).
SERVERS="sn-incident sn-change sn-knowledge sn-cmdb service-health"
if [ "$ITSM_REALM" = msg ]; then SERVERS="$SERVERS package-ops"; fi

roles() {
  local server client cuuid group tools t body gid acuuid
  for server in $SERVERS; do
    fresh_auth
    client="itsm-secured/$server"
    cuuid="$(client_uuid "$client")"
    if [ -z "$cuuid" ]; then
      jq -n --arg c "$client" --arg n "$server ITSM tool server (resource server)" \
        '{clientId:$c, name:$n, publicClient:true, standardFlowEnabled:false, directAccessGrantsEnabled:false,
          protocol:"openid-connect", enabled:true, fullScopeAllowed:true}' \
        | call "create client $client" "201" -X POST "$API/clients" -H 'Content-Type: application/json' -d @-
      cuuid="$(client_uuid "$client")"
    else
      echo "client $client exists"
    fi
    [ -n "$cuuid" ] || { echo "client $client missing after create" >&2; exit 1; }
    for t in $(echo "$PERMS" | awk -v s="$server" '$1==s {for (i=3;i<=NF;i++) print $i}'); do
      jq -n --arg r "tool:$t" '{name:$r}' \
        | call "role $client tool:$t" "201 409" -X POST "$API/clients/$cuuid/roles" -H 'Content-Type: application/json' -d @-
    done
  done
  echo "$PERMS" | while read -r server group tools; do
    fresh_auth
    [ -n "$server" ] || continue
    case " $SERVERS " in *" $server "*) ;; *) continue;; esac
    cuuid="$(client_uuid "itsm-secured/$server")"
    gid="$(group_id "$group")"
    [ -n "$cuuid" ] && [ -n "$gid" ] || { echo "missing client or group for $server/$group" >&2; exit 1; }
    body="$(for t in $tools; do curl -sk "${AUTH[@]}" "$API/clients/$cuuid/roles/$(jq -rn --arg r "tool:$t" '$r|@uri')"; done | jq -s -c .)"
    [ "$(echo "$body" | jq 'map(select(.id != null)) | length')" = "$(echo $tools | wc -w | tr -d ' ')" ] \
      || { echo "roles for $server/$group not all found" >&2; exit 1; }
    printf '%s' "$body" | call "grant $group itsm-secured/$server: $tools" "204" \
      -X POST "$API/groups/$gid/role-mappings/clients/$cuuid" -H 'Content-Type: application/json' -d @-
  done
  # Realm msg: the agent's ceiling is every desk tool role of each server (the same as clientScopeMappings in
  # realm-msg-import.yaml). Set here as well, so a realm msg imported before a server was added gets it too.
  # Realm parasol: scripts/agent-clients.sh sets the ceiling; this step only adds tool:search_articles to the
  # claims agent's ceiling on sn-knowledge (a POST adds, nothing is removed), so a realm imported or set up
  # before that role existed gets it too.
  if [ "$ITSM_REALM" != msg ]; then
    fresh_auth
    acuuid="$(client_uuid "$ITSM_AGENT_CLIENT")"; cuuid="$(client_uuid itsm-secured/sn-knowledge)"
    [ -n "$acuuid" ] && [ -n "$cuuid" ] || { echo "agent client $ITSM_AGENT_CLIENT or sn-knowledge missing" >&2; exit 1; }
    body="$(curl -sk "${AUTH[@]}" "$API/clients/$cuuid/roles/$(jq -rn '"tool:search_articles"|@uri')" | jq -s -c .)"
    [ "$(echo "$body" | jq 'map(select(.id != null)) | length')" = 1 ] || { echo "role tool:search_articles missing" >&2; exit 1; }
    printf '%s' "$body" | call "ceiling $ITSM_AGENT_CLIENT itsm-secured/sn-knowledge: add search_articles" "204" \
      -X POST "$API/clients/$acuuid/scope-mappings/clients/$cuuid" -H 'Content-Type: application/json' -d @-
    return 0
  fi
  fresh_auth
  acuuid="$(client_uuid "$ITSM_AGENT_CLIENT")"
  [ -n "$acuuid" ] || { echo "agent client $ITSM_AGENT_CLIENT missing" >&2; exit 1; }
  for server in $SERVERS; do
    fresh_auth
    cuuid="$(client_uuid "itsm-secured/$server")"
    tools="$(echo "$PERMS" | awk -v s="$server" '$1==s {for (i=3;i<=NF;i++) print $i}')"
    body="$(for t in $tools; do curl -sk "${AUTH[@]}" "$API/clients/$cuuid/roles/$(jq -rn --arg r "tool:$t" '$r|@uri')"; done | jq -s -c .)"
    [ "$(echo "$body" | jq 'map(select(.id != null)) | length')" = "$(echo $tools | wc -w | tr -d ' ')" ] \
      || { echo "roles for the ceiling on $server not all found" >&2; exit 1; }
    printf '%s' "$body" | call "ceiling $ITSM_AGENT_CLIENT itsm-secured/$server: $(echo $tools)" "204" \
      -X POST "$API/clients/$acuuid/scope-mappings/clients/$cuuid" -H 'Content-Type: application/json' -d @-
  done
}

for g in itsm-readers itsm-agents itsm-change-managers; do
  fresh_auth
  if [ -z "$(group_id "$g")" ]; then
    call "create group $g" "201" -X POST "$API/groups" -H 'Content-Type: application/json' -d "{\"name\":\"$g\"}"
  else
    echo "group $g exists"
  fi
  [ -n "$(group_id "$g")" ] || { echo "group $g missing after create" >&2; exit 1; }
done

user() {  # user <username> <first> <last> <group ...>
  fresh_auth
  local u="$1" first="$2" last="$3"; shift 3
  local id
  id="$(user_id "$u")"
  if [ -z "$id" ]; then
    jq -n --arg u "$u" --arg f "$first" --arg l "$last" \
      '{username:$u, enabled:true, emailVerified:true, firstName:$f, lastName:$l, email:($u+"@desk.example"), requiredActions:[]}' \
      | call "create user $u" "201" -X POST "$API/users" -H 'Content-Type: application/json' -d @-
    id="$(user_id "$u")"
  else
    echo "user $u exists"
  fi
  [ -n "$id" ] || { echo "missing user id for $u"; exit 1; }
  # password from the Secret, sent on stdin so it is in no command line or log
  local secret_pw
  secret_pw="$(pw "$u")"
  [ -n "$secret_pw" ] || { echo "Secret $SECRET_NS/$SECRET has no password for $u" >&2; exit 1; }
  printf '%s' "$secret_pw" | jq -Rs '{type:"password", value:., temporary:false}' \
    | call "set password $u" "204" -X PUT "$API/users/$id/reset-password" -H 'Content-Type: application/json' -d @-
  unset secret_pw
  for g in "$@"; do
    local gid
    gid="$(group_id "$g")"
    [ -n "$gid" ] || { echo "group $g missing" >&2; exit 1; }
    call "join $u to $g" "204" -X PUT "$API/users/$id/groups/$gid"
  done
}
if [ "$MODE" != roles ]; then
  user lena Lena Brandt itsm-readers itsm-agents
  user omar Omar Haddad itsm-readers itsm-agents itsm-change-managers
  if [ "$ITSM_REALM" = msg ]; then
    # no group: msg-admin holds no tool role and cannot use the desk; its one role is realm-admin of realm msg
    user msg-admin Desk Admin
    fresh_auth
    rm_uuid="$(client_uuid realm-management)"; admin_id="$(user_id msg-admin)"
    [ -n "$rm_uuid" ] && [ -n "$admin_id" ] || { echo "client realm-management or user msg-admin missing" >&2; exit 1; }
    body="$(curl -sk "${AUTH[@]}" "$API/clients/$rm_uuid/roles/realm-admin" | jq -s -c 'map(select(.name == "realm-admin"))')"
    [ "$(jq length <<<"$body")" = 1 ] || { echo "role realm-management realm-admin missing in realm $ITSM_REALM" >&2; exit 1; }
    printf '%s' "$body" | call "grant msg-admin realm-management realm-admin (realm $ITSM_REALM only)" "204" \
      -X POST "$API/users/$admin_id/role-mappings/clients/$rm_uuid" -H 'Content-Type: application/json' -d @-
  fi
fi
if [ "$MODE" != users ]; then roles; fi
