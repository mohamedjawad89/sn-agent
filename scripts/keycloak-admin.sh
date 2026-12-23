#!/usr/bin/env bash
# Sourced by the Keycloak admin-API scripts: sets KC_USER / KC_PASS for the master realm admin.
# Order: KEYCLOAK_ADMIN_USER/KEYCLOAK_ADMIN_PASSWORD env, then the lab credentials file (a lab-provided
# Keycloak), then Secret keycloak/keycloak-initial-admin (the instance gitops/platform/keycloak-instance
# creates). Values are never printed.
# KC_TLS holds curl's options for Keycloak. KC_CA_FILE=<file with the certificate authority> makes curl check Keycloak's
# certificate; without it the certificate is not checked, and a warning says so.
# kc_admin_token <Keycloak address> prints a token of the master realm's admin.
KC_USER="${KEYCLOAK_ADMIN_USER:-}" KC_PASS="${KEYCLOAK_ADMIN_PASSWORD:-}"
_cred_file="${CREDENTIALS_FILE:-$(dirname "${BASH_SOURCE[0]}")/../../credentials.txt}"
if [ -z "$KC_USER" ] && [ -r "$_cred_file" ]; then
  KC_USER="$(awk '$0=="keycloak_admin_user" {getline; print; exit}' "$_cred_file")"
  KC_PASS="$(awk '$0=="keycloak_admin_password" {getline; print; exit}' "$_cred_file")"
fi
if [ -z "$KC_USER" ] && oc get secret keycloak-initial-admin -n keycloak >/dev/null 2>&1; then
  KC_USER="$(oc get secret keycloak-initial-admin -n keycloak -o jsonpath='{.data.username}' | base64 -d)"
  KC_PASS="$(oc get secret keycloak-initial-admin -n keycloak -o jsonpath='{.data.password}' | base64 -d)"
fi
[ -n "$KC_USER" ] && [ -n "$KC_PASS" ] || { echo "no Keycloak admin login: set KEYCLOAK_ADMIN_USER/KEYCLOAK_ADMIN_PASSWORD" >&2; exit 1; }
if [ -n "${KC_CA_FILE:-}" ]; then
  [ -r "$KC_CA_FILE" ] || { echo "KC_CA_FILE is not readable: $KC_CA_FILE" >&2; exit 1; }
  KC_TLS=(-s --cacert "$KC_CA_FILE")
else
  KC_TLS=(-sk)
  echo "WARN: Keycloak's certificate is not checked while the admin password is sent (set KC_CA_FILE to check it)" >&2
fi
# the password goes in on standard input: a command line can be read by every process of the machine
kc_admin_token() {
  printf '%s' "$KC_PASS" | curl "${KC_TLS[@]}" "$1/realms/master/protocol/openid-connect/token" \
    -d grant_type=password -d client_id=admin-cli \
    --data-urlencode "username=$KC_USER" --data-urlencode password@- | jq -r .access_token
}
unset _cred_file
