#!/usr/bin/env bash
# Test (no cluster, no Keycloak): scripts/portal-oidc-client.sh --save-parasol against a stub Keycloak admin API
# (curl) and a stub oc. With the desk on realm msg it ensures client parasol-portal in realm parasol and writes only
# Secret parasol-portal-oidc-parasol (auth-server-url .../realms/parasol) in parasol-free and parasol-secured: no
# write to realm msg, no change to the live Secret parasol-portal-oidc, the client secret not printed. On realm
# parasol, or with an unknown argument, it refuses before any call.
# Usage: scripts/test/portal-oidc-save-parasol-test.sh     (needs jq)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
W="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/portal-oidc-save-test.XXXXXX")" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/repo/scripts" "$W/repo/gitops/envs/secured" "$W/state"
cp "$ROOT/scripts/portal-oidc-client.sh" "$ROOT/scripts/keycloak-admin.sh" "$ROOT/scripts/itsm-realm.sh" "$W/repo/scripts/"
export STATE="$W/state"
cat > "$W/bin/oc" <<'EOF'
#!/usr/bin/env bash
echo "oc $*" >> "$STATE/oc.log"
case "$*" in
  "get ingresses.config/cluster -o jsonpath={.spec.domain}") echo apps.example.test ;;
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
method=GET url="" wcode=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift ;;
    -d|--data-urlencode|-H|-o) shift ;;
    -w) wcode=1; shift ;;
    http*) url=$1 ;;
  esac; shift
done
path="${url#https://sso.apps.example.test}"
echo "$method $path" >> "$STATE/curl.log"
case "$method:$path" in
  *:/realms/master/protocol/openid-connect/token) echo '{"access_token":"stub"}' ;;
  GET:/admin/realms/*/clients\?clientId=*) [ -e "$STATE/created" ] && echo '[{"id":"c1"}]' || echo '[]' ;;
  POST:/admin/realms/*/clients) touch "$STATE/created"; [ -n "$wcode" ] && echo "create http=201" ;;
  PUT:*) [ -n "$wcode" ] && printf 204 ;;
  GET:/admin/realms/*/clients/c1/client-secret) echo '{"value":"Sx-client-secret-9"}' ;;
  GET:/admin/realms/msg) echo '{"attributes":{}}' ;;
  *) echo "stub curl: unexpected $method $path" >&2; exit 99 ;;
esac
EOF
chmod +x "$W/bin/oc" "$W/bin/curl"
export PATH="$W/bin:$PATH" KEYCLOAK_ADMIN_USER=stub KEYCLOAK_ADMIN_PASSWORD=stub
pass=0
check() { local what="$1"; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $what"; else echo "FAIL $what" >&2; exit 1; fi; }
eq() { [ "$1" = "$2" ] || { echo "     expected [$2], got [$1]" >&2; return 1; }; }

echo "ITSM_REALM=msg" > "$W/repo/gitops/envs/secured/itsm-realm.env"
"$W/repo/scripts/portal-oidc-client.sh" --save-parasol > "$W/out" 2>&1
check "only Secret parasol-portal-oidc-parasol, in parasol-free and parasol-secured, with realm parasol's URL" eq \
  "$(sort "$STATE/applied" | tr '\n' ';')" \
  "parasol-free parasol-portal-oidc-parasol https://sso.apps.example.test/realms/parasol;parasol-secured parasol-portal-oidc-parasol https://sso.apps.example.test/realms/parasol;"
check "the client is made in realm parasol; realm msg is not written" eq \
  "$(grep -v '^GET \|openid-connect/token' "$STATE/curl.log" | tr '\n' ';')" "POST /admin/realms/parasol/clients;"
# (the script hands the secret to `oc create secret --from-literal`, as it always has: not checked here)
check "the client secret is not printed" bash -c "! grep -q 'Sx-client-secret-9' '$W/out'"

: > "$STATE/curl.log"
echo "ITSM_REALM=parasol" > "$W/repo/gitops/envs/secured/itsm-realm.env"
if "$W/repo/scripts/portal-oidc-client.sh" --save-parasol > "$W/out2" 2>&1; then rc=0; else rc=$?; fi
check "on realm parasol it refuses (exit 2) before any call" eq "$rc:$(wc -l < "$STATE/curl.log" | tr -d ' ')" "2:0"
echo "ITSM_REALM=msg" > "$W/repo/gitops/envs/secured/itsm-realm.env"
if "$W/repo/scripts/portal-oidc-client.sh" --save > "$W/out3" 2>&1; then rc=0; else rc=$?; fi
check "an unknown argument: usage, exit 2, no call" eq "$rc:$(grep -c '^usage:' "$W/out3"):$(wc -l < "$STATE/curl.log" | tr -d ' ')" "2:1:0"
echo "portal-oidc-save-parasol-test: $pass checks passed"
