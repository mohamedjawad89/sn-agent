#!/usr/bin/env bash
# authorino-tls.sh [apply|revert] : Authorino listener TLS for OpenShift AI MaaS, the documented way.
# TLS on Authorino alone breaks every gateway that calls it in plaintext; each Gateway needs the
# security.opendatahub.io/authorino-tls-bootstrap annotation so the platform creates a TLS EnvoyFilter
# for it (interim until Connectivity Link supports this natively, CONNLINK-528).
# The platform looks at a Gateway only when that Gateway changes, and creates the filter only if Authorino has TLS at that
# moment; it does not watch Authorino. So both Gateways get a changed annotation (a nudge) AFTER TLS is on: without it a
# quiet gateway keeps calling Authorino in plaintext and answers every request with HTTP 500.
# apply: annotate both gateways, enable TLS, nudge, wait for the MaaS gateway's TLS EnvoyFilter and a working MCP gateway.
#        If the MCP gateway does not pass within the deadline, it reverts on its own. If only the MaaS filter is missing,
#        TLS stays on (the MCP gateway works) and the exit code is 1. scripts/maas-ready.sh tests the MaaS gateway itself.
# The gateway test needs no MCP server and no user. It passes only when the gateway (a) answers initialize, sent as the
# desk agent itself, with a real MCP result, and (b) refuses the same call without a token. HTTP 200 alone is no pass:
# it can carry a JSON-RPC error. A transfer that did not end by itself in time is no pass either, whatever its HTTP code.
set -uo pipefail
cd "$(dirname "$0")/.."
NS=kuadrant-system
TMP=$(mktemp -d "${TMPDIR:-/tmp}/authorino-tls.XXXXXX"); trap 'rm -rf "$TMP"' EXIT
GW_URL="https://mcp.apps.$(oc get dns cluster -o jsonpath='{.spec.baseDomain}')/mcp"

revert() {
  echo "== revert: Authorino listener TLS off"
  oc patch authorino authorino -n $NS --type merge -p '{"spec":{"listener":{"tls":{"enabled":false,"certSecretRef":null}}}}'
  oc rollout status deploy/authorino -n $NS --timeout=180s
  # the platform keeps its TLS filters when TLS goes off; left in place they would break the gateways the other way round
  local f
  for f in $(tls_filters); do
    case "$f" in openshift-ingress/maas-default-gateway-authn-ssl|gateway-system/mcp-gateway-authn-ssl)
      oc delete envoyfilter "${f#*/}" -n "${f%/*}" --ignore-not-found;; esac
  done
}

envoyfilters() {
  oc get envoyfilter -A -o json | python3 -c 'import sys,json
for e in json.load(sys.stdin)["items"]:
  s=json.dumps(e["spec"])
  if "authorino" in s: print("  %s/%s: %s" % (e["metadata"]["namespace"], e["metadata"]["name"], "tls" if ("transport_socket" in s or "UpstreamTlsContext" in s) else "plaintext"))'
}
# <namespace>/<name> of each filter that calls Authorino with TLS. The platform names its own <gateway>-authn-ssl.
tls_filters() { envoyfilters | sed -n 's/^  \(.*\): tls$/\1/p'; }
nudge() {  # change an annotation of each gateway that has no TLS filter yet: the platform then looks at it again
  local g have; have=$(tls_filters)
  for g in openshift-ingress/maas-default-gateway gateway-system/mcp-gateway; do
    grep -qx "$g-authn-ssl" <<<"$have" || oc annotate gateway "${g#*/}" -n "${g%/*}" "desk-demo/authorino-tls-nudge=$(date +%s)-$1" --overwrite
  done
}

INIT='{"jsonrpc":"2.0","id":4711,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"tls-check","version":"1"}}}'
initialize() {  # initialize <body file> [curl option ...]: send it, print the HTTP code. Exit code: that of curl
  local body=$1; shift
  curl -sk --connect-timeout 5 --max-time 15 -o "$body" -w '%{http_code}' "$GW_URL" \
    -H 'content-type: application/json' -H 'accept: application/json, text/event-stream' "$@" -d "$INIT"
}
mcp_result() {  # mcp_result <body file>: does it hold the result of OUR initialize? Plain JSON or an event stream.
  python3 - "$1" <<'PY'
import json, sys
text = open(sys.argv[1], encoding="utf-8", errors="replace").read().strip()
found = [text]
for event in text.replace("\r\n", "\n").split("\n\n"):
    found.append("\n".join(l[5:].lstrip() for l in event.split("\n") if l.startswith("data:")))
for part in found:
    try:
        m = json.loads(part)
    except ValueError:
        continue
    if isinstance(m, dict) and m.get("id") == 4711 and "error" not in m:
        r = m.get("result")
        if isinstance(r, dict) and r.get("protocolVersion"):
            sys.exit(0)
sys.exit(1)
PY
}
gateway_ok() {  # the gateway's auth path works: the desk agent gets in, a call without a token does not
  local t code b="$TMP/body"; : > "$b"
  t=$(scripts/agent-token.sh --self) || { echo "  no token for the desk agent (realm msg, scripts/agent-token.sh --self)"; return 1; }
  code=$(initialize "$b" -H "Authorization: Bearer $t") || { echo "  MCP gateway: initialize as the desk agent did not complete: curl exit $?, http=$code"; return 1; }
  [ "$code" = 200 ] || { echo "  MCP gateway: initialize as the desk agent: http=$code"; return 1; }
  mcp_result "$b" || { echo "  MCP gateway: initialize as the desk agent: http=200 without an MCP result"; return 1; }
  code=$(initialize /dev/null) || { echo "  MCP gateway: the call without a token did not complete: curl exit $?, http=$code"; return 1; }
  case "$code" in 401|403) ;; *) echo "  MCP gateway: a call without a token was not refused: http=$code"; return 1;; esac
}

[ "${1:-apply}" = revert ] && { revert; exit 0; }

echo "== before"; envoyfilters
gateway_ok && echo "  MCP gateway OK" || { echo "  MCP gateway already failing; not touching anything"; exit 1; }

echo "== annotate gateways"
oc annotate gateway maas-default-gateway -n openshift-ingress security.opendatahub.io/authorino-tls-bootstrap=true opendatahub.io/managed=false --overwrite
oc annotate gateway mcp-gateway -n gateway-system security.opendatahub.io/authorino-tls-bootstrap=true --overwrite
echo "== Authorino: serving cert, listener TLS, CA bundle (service-account path)"
oc annotate service authorino-authorino-authorization -n $NS service.beta.openshift.io/serving-cert-secret-name=authorino-server-cert --overwrite
oc patch authorino authorino -n $NS --type merge -p '{"spec":{"listener":{"tls":{"enabled":true,"certSecretRef":{"name":"authorino-server-cert"}}}}}'
oc set env deployment/authorino -n $NS \
  SSL_CERT_FILE=/var/run/secrets/kubernetes.io/serviceaccount/service-ca.crt \
  REQUESTS_CA_BUNDLE=/var/run/secrets/kubernetes.io/serviceaccount/service-ca.crt
oc rollout status deploy/authorino -n $NS --timeout=180s

echo "== waiting for the MaaS gateway's TLS EnvoyFilter and a working MCP gateway (12 tries, no new one after 5 min)"
start=$SECONDS
for i in $(seq 1 12); do
  nudge "$i"; echo "$(date +%T) try $i"; envoyfilters
  mcp=no maas=no
  gateway_ok && mcp=yes
  tls_filters | grep -qx 'openshift-ingress/maas-default-gateway-authn-ssl' && maas=yes
  [ "$mcp$maas" = yesyes ] && { echo "== MCP gateway OK with Authorino TLS; the MaaS gateway has its TLS filter"; break; }
  if [ "$i" = 12 ] || [ $((SECONDS - start)) -ge 285 ]; then
    [ "$mcp" = yes ] || { echo "== MCP gateway still failing"; revert; exit 1; }
    echo "== MCP gateway OK, but the platform created no TLS filter for the MaaS gateway: MaaS answers HTTP 500. TLS stays on"; exit 1
  fi
  sleep 15
done

echo "== restart maas-api (scripts/maas-ready.sh waits for it)"
oc rollout restart deploy/maas-api -n redhat-ai-gateway-infra 2>/dev/null || echo "  (maas-api deployment not present yet)"
