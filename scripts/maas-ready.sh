#!/usr/bin/env bash
# maas-ready.sh : wait until the MaaS gateway can mint keys; exit 1 when it cannot within the time below.
# The condition ModelsAsAServiceReady is not enough: it stays True while maas-api restarts, and it says nothing about the
# gateway's way to Authorino. So: maas-api is rolled out, and a call WITHOUT a token to the address that mints keys is
# refused with 401, twice in a row. Only Authorino answers 401 there. HTTP 500 means that the gateway does not reach
# Authorino (no TLS filter, scripts/authorino-tls.sh), or that no AuthPolicy is enforced.
# Runs the call from inside the cluster, as scripts/maas-key.sh does. Sends no token, mints nothing.
set -uo pipefail
GW=https://maas-default-gateway-openshift-default.openshift-ingress.svc.cluster.local
API=redhat-ai-gateway-infra
oc rollout status deploy/maas-api -n $API --timeout=300s || { echo "maas-api is not rolled out in $API"; exit 1; }

code() {  # the HTTP code, or the kind of failure
  oc exec -n desk-secured deploy/guardrails-proxy -- python3 -c '
import ssl, sys, urllib.error as e, urllib.request as u
c = ssl.create_default_context(cafile="/etc/service-ca/service-ca.crt")
try: print(u.urlopen(sys.argv[1] + "/maas-api/v1/api-keys", context=c, timeout=15).status)
except e.HTTPError as x: print(x.code)
except Exception as x: print("no-answer:" + type(x).__name__)' "$GW" || echo "no-answer:exec"
}
start=$SECONDS ok=0
for i in $(seq 1 30); do
  c=$(code); [ "$c" = 401 ] && ok=$((ok + 1)) || ok=0
  echo "$(date +%T) MaaS gateway, a call without a token: $c ($i/30)"
  [ $ok = 2 ] && { echo "MaaS gateway ready: Authorino refuses a call without a token"; exit 0; }
  [ $((SECONDS - start)) -lt 285 ] || break
  sleep 10
done
echo "MaaS gateway not ready: last answer $c, expected 401"
exit 1
