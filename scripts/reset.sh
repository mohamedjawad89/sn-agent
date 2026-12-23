#!/usr/bin/env bash
# Needs a cluster administrator (oc login first): the guide Terminal's own account can only read.
# Operator recovery for the shared gateways (no desk data is touched; the desk's own reset is itsm-reset.sh):
#  - a fresh model allowance: Limitador keeps its token counters in memory, so a restart clears them
#    (skip with --keep-allowance);
#  - a gateway pod whose Kuadrant policy plugin did not load is replaced (below).
# It restarts shared cluster components, so it is run by hand, never as part of a normal desk reset.
if [ "${1:-}" != "--keep-allowance" ]; then
  oc rollout restart deploy/limitador-limitador -n kuadrant-system >/dev/null \
    && oc rollout status deploy/limitador-limitador -n kuadrant-system --timeout=120s >/dev/null \
    && echo " model allowance reset" || echo " model allowance: Limitador restart failed"
fi
# Gateways: each gateway pod fetches Kuadrant's policy plugin from the operator once, at start; the plugin fails
# closed. A pod whose fetch failed (cluster start, operator restart) answers every request 503 (wasm_fail_stream)
# until it is replaced. A loaded plugin reports the Envoy stat wasmcustom.kuadrant.configs; a pod without it is
# replaced and checked again, up to three rounds (a replacement can miss the fetch too). Healthy pods are left alone.
# plugin_state <ns> <pod>: loaded | missing | unknown (the stat could not be read: that is not a missing plugin)
plugin_state() {
  local out; out=$(oc exec -n "$1" "$2" -- pilot-agent request GET 'stats?filter=wasmcustom.kuadrant.configs' 2>/dev/null) \
    || { echo unknown; return; }
  grep -q 'configs: [1-9]' <<<"$out" && echo loaded || echo missing
}
oc rollout status deploy/kuadrant-operator-controller-manager -n kuadrant-system --timeout=180s >/dev/null 2>&1
for gw in gateway-system/mcp-gateway openshift-ingress/maas-default-gateway; do
  ns=${gw%/*} d=${gw#*/}-openshift-default
  if [ "$(oc auth can-i create pods/exec -n "$ns" 2>/dev/null)" != yes ] || [ "$(oc auth can-i delete pods -n "$ns" 2>/dev/null)" != yes ]; then
    echo " gateway $d: policy plugin not checked (this account cannot read or replace gateway pods; a cluster admin's reset checks it)"
    continue
  fi
  for round in 1 2 3 4; do
    bad=$(for p in $(oc get pods -n "$ns" -l gateway.networking.k8s.io/gateway-name="${gw#*/}" -o name); do
            st=$(plugin_state "$ns" "$p")
            if [ "$st" = missing ]; then echo "$p"; elif [ "$st" = unknown ]; then echo " gateway $d: $p could not be checked" >&2; fi
          done)
    [ -z "$bad" ] && { echo " gateway $d: no pod without the policy plugin"; break; }
    [ "$round" = 4 ] && { echo " gateway $d: policy plugin still not loaded after 3 replacements: $bad"; break; }
    echo " gateway $d: policy plugin not loaded in" $bad", replacing"
    oc delete -n "$ns" $bad --timeout=120s >/dev/null
    oc rollout status deploy/"$d" -n "$ns" --timeout=180s >/dev/null; sleep 15
  done
done
