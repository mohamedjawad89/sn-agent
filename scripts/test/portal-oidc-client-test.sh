#!/usr/bin/env bash
# Test (no cluster, no Keycloak): scripts/portal-oidc-client.sh on realm msg against a stub Keycloak admin API (curl)
# and a stub oc. It writes only to realm msg, writes Secret parasol-portal-oidc in both portal namespaces without
# printing the client secret, and sets identity provider openshift-sa to this cluster's ServiceAccount issuer (its own
# or the default) with the provider's other settings kept. A failed read or write of the issuer ends with an error,
# after the portal Secrets are written.
# Usage: scripts/test/portal-oidc-client-test.sh     (needs jq)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# The only delete: this test's own temporary folder, by its exact name. Each run gets a new folder inside it.
BASE="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
W="$(cd "$(mktemp -d "$BASE/portal-oidc-test.XXXXXX")" && pwd -P)"
cleanup() { [ -z "${KEEP:-}" ] && [ "$(dirname "$W")" = "$BASE" ] && [ "${W##*/}" != "${W##*/portal-oidc-test.}" ] && rm -r -- "$W"; return 0; }
trap cleanup EXIT
fresh() { STATE="$(mktemp -d "$W/run.XXXXXX")"; export STATE; }
mkdir -p "$W/bin" "$W/repo/scripts" "$W/repo/gitops/envs/secured"
cp "$ROOT/scripts/portal-oidc-client.sh" "$ROOT/scripts/keycloak-admin.sh" "$ROOT/scripts/itsm-realm.sh" "$W/repo/scripts/"
echo "ITSM_REALM=msg" > "$W/repo/gitops/envs/secured/itsm-realm.env"
cat > "$W/bin/oc" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "get ingresses.config/cluster -o jsonpath={.spec.domain}") echo apps.example.test ;;
  "get authentication cluster -o jsonpath={.spec.serviceAccountIssuer}") [ ! -e "$STATE/no-issuer-read" ] || exit 1; cat "$STATE/issuer" ;;
  "create secret generic "*"--dry-run=client -o yaml")
    name="$4" ns="$6" url=""
    for a in "$@"; do case "$a" in --from-literal=auth-server-url=*) url="${a#*=}"; url="${url#*=}" ;; esac; done
    printf 'kind: Secret\nmetadata:\n  name: %s\n  namespace: %s\n# url %s\n' "$name" "$ns" "$url" ;;
  "apply -f -") awk '/name:/ {n=$2} /namespace:/ {s=$2} /# url/ {u=$3} END {print s, n, u}' >> "$STATE/applied" ;;
  *) echo "stub oc: unexpected: $*" >&2; exit 99 ;;
esac
EOF
cat > "$W/bin/curl" <<'EOF'
#!/usr/bin/env bash
method=GET url="" wcode="" body=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift ;;
    -d) body=$2; shift ;;
    --data-urlencode|-H|-o) shift ;;
    -w) wcode=1; shift ;;
    http*) url=$1 ;;
  esac; shift
done
path="${url#https://sso.apps.example.test}"
echo "$method $path" >> "$STATE/curl.log"
idp=/admin/realms/msg/identity-provider/instances/openshift-sa
case "$method:$path" in
  *:/realms/master/protocol/openid-connect/token) echo '{"access_token":"stub"}' ;;
  GET:/admin/realms/*/clients\?clientId=*) [ -e "$STATE/created" ] && echo '[{"id":"c1"}]' || echo '[]' ;;
  POST:/admin/realms/*/clients) touch "$STATE/created"; [ -n "$wcode" ] && echo "create http=201" ;;
  GET:$idp) [ ! -e "$STATE/no-idp" ] || exit 22
    echo '{"alias":"openshift-sa","providerId":"kubernetes","enabled":true,"hideOnLogin":true,"config":{"issuer":"https://old","other":"kept"}}' ;;
  PUT:$idp) printf '%s' "$body" > "$STATE/idp"; cat "$STATE/idp-code" 2>/dev/null || printf 204 ;;
  PUT:/admin/realms/msg) [ -n "$wcode" ] && { cat "$STATE/realm-code" 2>/dev/null || printf 204; } ;;
  PUT:*) [ -n "$wcode" ] && printf 204 ;;
  GET:/admin/realms/*/clients/c1/client-secret) echo '{"value":"Sx-client-secret-9"}' ;;
  GET:/admin/realms/msg) echo '{"attributes":{"a":"b"}}' ;;
  *) echo "stub curl: unexpected $method $path" >&2; exit 99 ;;
esac
EOF
chmod +x "$W/bin/oc" "$W/bin/curl"
export PATH="$W/bin:$PATH" KEYCLOAK_ADMIN_USER=stub KEYCLOAK_ADMIN_PASSWORD=stub
pass=0
check() { local what="$1"; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $what"; else echo "FAIL $what" >&2; cat "$W/out" >&2; exit 1; fi; }
eq() { [ "$1" = "$2" ] || { echo "     expected [$2], got [$1]" >&2; return 1; }; }
reset() { fresh; : > "$STATE/issuer"; }
run() { rc=0; "$W/repo/scripts/portal-oidc-client.sh" > "$W/out" 2>&1 || rc=$?; }
secrets="parasol-free parasol-portal-oidc https://sso.apps.example.test/realms/msg;parasol-secured parasol-portal-oidc https://sso.apps.example.test/realms/msg;"

reset; echo "https://issuer.example.test" > "$STATE/issuer"; run
check "exit 0" eq "$rc" 0
check "Secret parasol-portal-oidc in both portal namespaces, realm msg" eq "$(sort "$STATE/applied" | tr '\n' ';')" "$secrets"
check "only realm msg is written" eq "$(grep -v '^GET \|openid-connect/token' "$STATE/curl.log" | tr '\n' ';')" \
  "PUT /admin/realms/msg;POST /admin/realms/msg/clients;PUT /admin/realms/msg/identity-provider/instances/openshift-sa;"
check "the client secret is not printed" bash -c "! grep -q 'Sx-client-secret-9' '$W/out'"
check "a cluster with its own issuer: set, the provider's other settings kept" eq "$(jq -c . "$STATE/idp")" \
  '{"alias":"openshift-sa","providerId":"kubernetes","enabled":true,"hideOnLogin":true,"config":{"issuer":"https://issuer.example.test","other":"kept"}}'
reset; run
check "no issuer in the cluster's settings: the default" eq "$rc:$(jq -r .config.issuer "$STATE/idp")" "0:https://kubernetes.default.svc"
for f in no-issuer-read:"the cluster's issuer cannot be read" no-idp:"the identity provider cannot be read" idp-code:"the write is refused"; do
  reset; printf 403 > "$STATE/${f%%:*}"; run
  check "${f#*:}: exit 1, not DONE, the portal Secrets are there" eq \
    "$rc:$(grep -c '^DONE' "$W/out" || true):$(sort "$STATE/applied" | tr '\n' ';')" "1:0:$secrets"
done
reset; printf 403 > "$STATE/realm-code"; run
check "the realm's public address cannot be set: exit 1 before any Secret or issuer" eq \
  "$rc:$(grep -c '^DONE' "$W/out" || true):$(cat "$STATE/applied" 2>/dev/null | wc -l | tr -d ' '):$([ -e "$STATE/idp" ] && echo idp || echo none)" "1:0:0:none"
echo "portal-oidc-client-test: $pass checks passed"
