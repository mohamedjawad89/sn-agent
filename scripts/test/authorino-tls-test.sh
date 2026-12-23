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
# "$STATE/fail": one pattern per line; a call that matches fails before it does anything
while read -r p; do [[ "$*" != $p ]] || { echo "stub oc: failed: $*" >&2; exit 1; }; done < <(cat "$STATE/fail" 2>/dev/null)
case "$*" in
  # like the operator: the Deployment follows the Authorino object, late if $STATE/lag says so
  "get deploy authorino "*" -o json")
    n=$(cat "$STATE/lag" 2>/dev/null || echo 0)
    if [ "$n" -gt 0 ]; then echo $((n - 1)) > "$STATE/lag"; elif [ -e "$STATE/tls" ]; then touch "$STATE/dep-tls"; else rm -f "$STATE/dep-tls"; fi
    v=; [ ! -e "$STATE/dep-tls" ] || v=',{"name":"tls-cert","secret":{"secretName":"authorino-server-cert"}}'
    # the annotation names the certificate too: only a mounted volume counts
    if [ -e "$STATE/dep-json" ]; then cat "$STATE/dep-json"
    else echo '{"metadata":{"annotations":{"cert":"authorino-server-cert"}},"spec":{"template":{"spec":{"containers":[{"name":"authorino"}],"volumes":[{"name":"x","configMap":{"name":"authorino-server-cert"}}'"$v"']}}}}'; fi ;;
  "rollout status deploy/authorino "*) echo "rolled out: $([ -e "$STATE/dep-tls" ] && echo tls || echo plain)" >> "$STATE/oc.log" ;;
  "get deploy maas-api "*) [ -e "$STATE/no-api" ] || echo deployment.apps/maas-api ;;
  "get dns cluster "*) echo example.test ;;
  "create token claims-agent -n desk-secured --audience=https://sso.apps.example.test/realms/msg "*) echo Sx-assertion ;;
  "create token "*) echo "stub oc: wrong service account or audience: $*" >&2; exit 1 ;;
  "get envoyfilter -A -o json")   # the plaintext filters are always there, a TLS one per file $STATE/ef-<gateway>
    printf '{"items":['
    for g in openshift-ingress/maas-default-gateway gateway-system/mcp-gateway; do
      printf '{"metadata":{"namespace":"%s","name":"kuadrant-auth-%s"},"spec":{"a":"authorino"}},' "${g%/*}" "${g#*/}"
      [ ! -e "$STATE/ef-${g#*/}" ] || printf '{"metadata":{"namespace":"%s","name":"%s-authn-ssl"},"spec":{"a":"authorino","transport_socket":{}}},' "${g%/*}" "${g#*/}"
    done
    # TLS, same namespace, another gateway: must not count as ours
    echo '{"metadata":{"namespace":"openshift-ingress","name":"other-gateway-authn-ssl"},"spec":{"a":"authorino","transport_socket":{}}}]}' ;;
  # like the platform: a CHANGED annotation makes it look at the gateway; a filter only if Authorino has TLS at that moment
  "annotate gateway "*"desk-demo/authorino-tls-nudge="*)
    n=$(($(cat "$STATE/nudges-$3" 2>/dev/null || echo 0) + 1)); echo $n > "$STATE/nudges-$3"
    [ ! -e "$STATE/tls" ] || [ -e "$STATE/no-filter-$3" ] || [ "$n" -lt "$(cat "$STATE/filter-after" 2>/dev/null || echo 1)" ] || touch "$STATE/ef-$3" ;;
  "delete envoyfilter "*) f=${3%-authn-ssl}; rm -f "$STATE/ef-$f"; echo "$3" >> "$STATE/deleted" ;;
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
  local rc=0 changed=no; KC_REALM=other "$W/repo/scripts/authorino-tls.sh" > "$W/out" 2>&1 || rc=$?
  ! grep -qE '^oc (annotate|patch|set|rollout)' "$STATE/oc.log" || changed=yes
  echo "$rc $([ -e "$STATE/tls" ] && echo tls || echo plain) $([ -e "$STATE/reverted" ] && echo reverted || echo kept) $changed"
}

fresh; check "a JSON result: TLS on, exit 0" eq "$(run json)" "0 tls kept yes"
check "every gateway and login call has a connect and a total limit" eq \
  "$(grep -c '' "$STATE/curl.log"):$(grep -c -- '--connect-timeout 5 --max-time 15' "$STATE/curl.log")" "6:6"
check "the login: client credentials of realm msg, even with KC_REALM=other" eq \
  "$(grep -c 'realms/msg/.*grant_type=client_credentials' "$STATE/curl.log"):$(grep -c 'realms/other\|grant_type=password' "$STATE/curl.log" || true)" "2:0"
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
said() { grep -qF "$1" "$W/out"; }
filters() { (cd "$STATE" && ls ef-* 2>/dev/null | tr '\n' ' '); }
fresh; run json > /dev/null; check "both gateways are nudged after TLS is on, and both get a filter" eq "$(filters)" "ef-maas-default-gateway ef-mcp-gateway "
check "no nudge before TLS is on" bash -c "awk '/\"enabled\":true/{on=1} /tls-nudge/&&!on{bad=1} END{exit bad}' '$STATE/oc.log'"
fresh; echo 3 > "$STATE/filter-after"; check "a filter that comes late: tried again, exit 0" eq "$(run json) $(cat "$STATE/nudges-maas-default-gateway")" "0 tls kept yes 3"
check "every nudge changes the annotation" eq "$(grep -o 'maas-default-gateway .*tls-nudge=[^ ]*' "$STATE/oc.log" | sort -u | wc -l | tr -d ' ')" 3
fresh; touch "$STATE/no-filter-maas-default-gateway"
check "no filter for the MaaS gateway: exit 1, TLS stays on for the MCP gateway" eq "$(run json)" "1 tls kept yes"
check "that message names the MaaS gateway" said "no TLS filter for the MaaS gateway: its key calls will fail"
fresh; touch "$STATE/tls" "$STATE/ef-mcp-gateway"   # the first cluster after its second run
check "a second run on a cluster where only the MCP gateway has its filter" eq "$(run json) $(filters)" "0 tls kept yes ef-maas-default-gateway ef-mcp-gateway "
check "a gateway that has its filter is left alone" bash -c "! [ -e '$STATE/nudges-mcp-gateway' ]"
fresh; run after-denied > /dev/null; check "switched off again: our two TLS filters are deleted, no other" eq "$(sort "$STATE/deleted" | tr '\n' ' ')$(filters)" "maas-default-gateway-authn-ssl mcp-gateway-authn-ssl "
check "they are deleted after TLS is off" bash -c "awk '/\"enabled\":false/{off=1} /delete envoyfilter/&&!off{bad=1} END{exit bad}' '$STATE/oc.log'"
on() { fresh; touch "$STATE/tls" "$STATE/dep-tls" "$STATE/ef-mcp-gateway" "$STATE/ef-maas-default-gateway"; }   # TLS on, both filters there
back() {  # back: run revert -> exit code, TLS now, delete calls, filters left
  : > "$STATE/oc.log"; echo json > "$STATE/mode"; local rc=0; "$W/repo/scripts/authorino-tls.sh" revert > "$W/out" 2>&1 || rc=$?
  echo "$rc $([ -e "$STATE/tls" ] && echo tls || echo plain) $(grep -c '^oc delete' "$STATE/oc.log" || true) $(filters)"
}
both="ef-maas-default-gateway ef-mcp-gateway "
on; check "revert: TLS off, both filters gone, exit 0" eq "$(back)" "0 plain 2 "
on; echo 3 > "$STATE/lag"; check "revert: a Deployment that follows late is waited for" eq "$(back) $(grep 'rolled out' "$STATE/oc.log")" "0 plain 2  rolled out: plain"
on; echo 999 > "$STATE/lag"; check "revert: a Deployment that never follows: exit 1, no filter deleted" eq "$(back)" "1 plain 0 $both"
while IFS='|' read -r pat want what; do
  on; echo "$pat" > "$STATE/fail"; check "revert, $what fails: exit 1" eq "$(back)" "$want"; check "  and it says the rollback is incomplete" said "ROLLBACK INCOMPLETE"
done <<EOF
patch authorino *|1 tls 0 $both|switching TLS off
get deploy authorino *|1 plain 0 $both|reading the Deployment
rollout status *|1 plain 0 $both|the rollout
get envoyfilter *|1 plain 0 $both|reading the filters
delete envoyfilter *|1 plain 2 $both|deleting both
delete envoyfilter mcp*|1 plain 2 ef-mcp-gateway |deleting one
EOF
while IFS='|' read -r pat want what; do
  on; echo "$pat" > "$STATE/fail"; check "apply with both filters there, $what fails: no OK" eq "$(run json) $(filters)" "$want"
done <<EOF
annotate gateway maas*|1 tls kept yes $both|a gateway annotation
annotate service *|1 tls kept yes $both|the certificate annotation
patch authorino *"enabled":true*|1 tls kept yes $both|switching TLS on
rollout status *|1 plain reverted yes $both|the rollout
set env *|1 plain reverted yes |the CA bundle
rollout restart *|1 tls kept yes $both|the restart of maas-api
get envoyfilter *|1 tls kept no $both|reading the filters
get deploy maas-api *|1 tls kept yes $both|reading maas-api
EOF
check "  and it says that maas-api was not restarted" said "maas-api could not be read, so it was not restarted"
on; touch "$STATE/no-api"; check "maas-api not there yet: exit 0, no restart" eq "$(run json) $(grep -c 'rollout restart' "$STATE/oc.log" || true)" "0 tls kept yes 0"
while IFS='|' read -r json what; do   # an answer that does not show the pods' volumes is neither on nor off
  on; printf '%s' "$json" > "$STATE/dep-json"
  check "revert, the Deployment is $what: exit 1, no filter deleted" eq "$(back)" "1 plain 0 $both"
  on; printf '%s' "$json" > "$STATE/dep-json"
  check "apply, the Deployment is $what: exit 1" eq "$(run json)" "1 plain reverted yes"
done <<'EOF'
|empty
not json|not JSON
{"metadata":{"annotations":{"cert":"authorino-server-cert"}}}|without a pod template
{"spec":{"template":{"spec":{"volumes":[]}}}}|without containers
{"spec":{"template":{"spec":{"containers":[{"name":"a"}],"volumes":"authorino-server-cert"}}}}|with malformed volumes
EOF
on; echo '{"spec":{"template":{"spec":{"containers":[{"name":"a"}]}}}}' > "$STATE/dep-json"
check "revert, no volumes at all counts as off" eq "$(back)" "0 plain 2 "
on; echo '{"metadata":{"annotations":{"cert":"authorino-server-cert"}},"spec":{"template":{"spec":{"containers":[{"name":"a"}],"volumes":[]}}}}' > "$STATE/dep-json"
check "apply, the certificate only in an annotation: exit 1" eq "$(run json)" "1 plain reverted yes"
on; echo 999 > "$STATE/lag"; rm "$STATE/dep-tls"; check "apply: the Deployment never gets TLS: exit 1" eq "$(run json)" "1 plain reverted yes"
echo "authorino-tls-test: $pass checks passed"
