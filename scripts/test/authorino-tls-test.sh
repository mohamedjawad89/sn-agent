#!/usr/bin/env bash
# Test (no cluster): the gateway check of scripts/authorino-tls.sh, with scripts/agent-token.sh --self, against a stub
# gateway, a stub Keycloak (curl) and a stub oc. It must pass only on a real MCP initialize result for the desk agent
# (JSON or event stream) with the call without a token refused; touch nothing when the gateway already fails; and
# switch Authorino TLS off again when the gateway stops passing after the change.
# Usage: scripts/test/authorino-tls-test.sh     (needs python3)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# The only delete: this test's own temporary folder, by its exact name. Each run gets a new folder inside it.
BASE="$(cd "${TMPDIR:-/tmp}" && pwd -P)"
W="$(cd "$(mktemp -d "$BASE/authorino-tls-test.XXXXXX")" && pwd -P)"
cleanup() { [ -z "${KEEP:-}" ] && [ "$(dirname "$W")" = "$BASE" ] && [ "${W##*/}" != "${W##*/authorino-tls-test.}" ] && rm -r -- "$W"; return 0; }
trap cleanup EXIT
fresh() { STATE="$(mktemp -d "$W/run.XXXXXX")"; export STATE; }
mkdir -p "$W/bin" "$W/repo/scripts"
cp "$ROOT/scripts/authorino-tls.sh" "$ROOT/scripts/agent-token.sh" "$W/repo/scripts/"
cat > "$W/bin/oc" <<'EOF'
#!/usr/bin/env bash
echo "oc $*" >> "$STATE/oc.log"
case "$*" in
  "get dns cluster "*) echo example.test ;;
  "create token claims-agent -n parasol-secured --audience=https://sso.apps.example.test/realms/msg "*) echo Sx-assertion ;;
  "create token "*) echo "stub oc: wrong service account or audience: $*" >&2; exit 1 ;;
  "get envoyfilter -A -o json") echo '{"items":[]}' ;;
  *'"enabled":true'*) touch "$STATE/tls" ;;
  *'"enabled":false'*) rm -f "$STATE/tls"; touch "$STATE/reverted" ;;
esac
EOF
cat > "$W/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$STATE/curl.log"
out=/dev/stdout tok="" url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out=$2; shift ;;
    -H) case "$2" in "Authorization: Bearer "*) tok=${2#*Bearer } ;; esac; shift ;;
    -w|-d|-X|--data-urlencode|--connect-timeout|--max-time) shift ;;
    http*) url=$1 ;;
  esac; shift
done
mode=$(cat "$STATE/mode")
case "$mode" in after-*) if [ -e "$STATE/tls" ]; then mode=${mode#after-}; else mode=json; fi ;; esac
if [ "$url" = https://sso.apps.example.test/realms/msg/protocol/openid-connect/token ]; then
  if [ "$mode" = nologin ]; then echo '{"error":"invalid_client","error_description":"no such issuer"}'
  else echo '{"access_token":"Sx-agent-token"}'; fi; exit 0
fi
[ "$url" = https://mcp.apps.example.test/mcp ] || { echo "stub curl: unexpected $url" >&2; exit 99; }
ok='{"jsonrpc":"2.0","id":4711,"result":{"protocolVersion":"2025-03-26","capabilities":{},"serverInfo":{"name":"gw","version":"1"}}}'
if [ "$tok" != Sx-agent-token ]; then
  case "$mode" in open) echo "$ok" > "$out"; printf 200 ;; broken-open) printf 500 ;; refuse403) printf 403 ;; *) printf 401 ;; esac; exit 0
fi
case "$mode" in
  sse) printf 'event: message\r\ndata: %s\r\n\r\n' "$ok" > "$out"; printf 200 ;;
  sse-ping) printf ': ping\n\nevent: message\ndata: {"jsonrpc":"2.0","method":"notifications/message"}\n\nevent: message\ndata: %s\n\n' "$ok" > "$out"; printf 200 ;;
  error200) echo '{"jsonrpc":"2.0","id":4711,"error":{"code":-32603,"message":"no upstream"}}' > "$out"; printf 200 ;;
  sse-error) printf 'data: {"jsonrpc":"2.0","id":4711,"error":{"code":-32603,"message":"no upstream"}}\n\n' > "$out"; printf 200 ;;
  noresult) echo '{"jsonrpc":"2.0","id":4711}' > "$out"; printf 200 ;;
  emptyresult) echo '{"jsonrpc":"2.0","id":4711,"result":{}}' > "$out"; printf 200 ;;
  otherid) echo "${ok/4711/1}" > "$out"; printf 200 ;;
  html) echo '<html>ok</html>' > "$out"; printf 200 ;;
  empty) printf 200 ;;
  denied) printf 403 ;;
  timeout) printf 000; exit 28 ;;
  *) echo "$ok" > "$out"; printf 200 ;;
esac
EOF
printf '#!/usr/bin/env bash\n' > "$W/bin/sleep"
chmod +x "$W/bin/oc" "$W/bin/curl" "$W/bin/sleep"
export PATH="$W/bin:$PATH"
pass=0
check() { local what="$1"; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $what"; else echo "FAIL $what" >&2; cat "$W/out" >&2; exit 1; fi; }
eq() { [ "$1" = "$2" ] || { echo "     expected [$2], got [$1]" >&2; return 1; }; }
run() {  # run <mode>: exit code, TLS now, reverted?, was the cluster changed?
  : > "$STATE/oc.log"; echo "$1" > "$STATE/mode"
  local rc=0 changed=no; KC_REALM=parasol "$W/repo/scripts/authorino-tls.sh" > "$W/out" 2>&1 || rc=$?
  ! grep -qE '^oc (annotate|patch|set|rollout)' "$STATE/oc.log" || changed=yes
  echo "$rc $([ -e "$STATE/tls" ] && echo tls || echo plain) $([ -e "$STATE/reverted" ] && echo reverted || echo kept) $changed"
}

fresh; check "a JSON result: TLS on, exit 0" eq "$(run json)" "0 tls kept yes"
check "every gateway and login call has a connect and a total limit" eq \
  "$(grep -c '' "$STATE/curl.log"):$(grep -c -- '--connect-timeout 5 --max-time 15' "$STATE/curl.log")" "6:6"
check "the login: client credentials of realm msg, even with KC_REALM=parasol" eq \
  "$(grep -c 'realms/msg/.*grant_type=client_credentials' "$STATE/curl.log"):$(grep -c 'realms/parasol\|grant_type=password' "$STATE/curl.log" || true)" "2:0"
check "no MCP server is named" bash -c "! grep -qi virtualserver '$STATE/curl.log'"
check "neither the token nor the assertion is printed" bash -c "! grep -q 'Sx-' '$W/out'"
fresh; check "an event stream result passes" eq "$(run sse)" "0 tls kept yes"
fresh; check "an event stream with other events before the result passes" eq "$(run sse-ping)" "0 tls kept yes"
fresh; check "a call without a token refused with 403 passes too" eq "$(run refuse403)" "0 tls kept yes"
for m in error200:"200 with a JSON-RPC error" sse-error:"an event stream with an error" noresult:"200 without a result" \
  emptyresult:"200 with an empty result" otherid:"the result of another request" html:"200 with a web page" \
  empty:"200 with no body" denied:"403 for the agent" timeout:"no answer in time" nologin:"no agent token" \
  open:"the call without a token gets in" broken-open:"the call without a token gets a 500"; do
  fresh; check "fails, nothing touched: ${m#*:}" eq "$(run "${m%%:*}")" "1 plain kept no"
done
for m in error200 denied timeout open; do
  fresh; check "passes before, fails after TLS ($m): switched off again, exit 1" eq "$(run "after-$m")" "1 plain reverted yes"
done
echo "authorino-tls-test: $pass checks passed"
