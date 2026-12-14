#!/usr/bin/env bash
# itsm-backend.sh [memory|servicenow]: which store the secured desk runs on, read from the cluster (read-only).
#  1 the switch: ConfigMap itsm-backend-* in itsm-secured (kustomization.yaml) and, per tool server, the
#    ITSM_BACKEND the running pod actually has
#  2 Secret itsm-servicenow: present or not (the API returns the object, values included; this prints only its name)
#  3 the data the gateway serves: get_incident INC0010001 as lena through the MCP gateway. Its sys_id is compared
#    with the one the packaged data set gives INC0010001: equal = mock data; different = not the packaged data (with
#    the switch on servicenow, the ServiceNow store's answer; which instance it came from is the Secret's SN_URL);
#    an error is printed as it came (instance slow, down, refused, or the record missing)
# With an argument, exit 1 unless every switchable server runs on that store and the probe agrees.
set -uo pipefail
. "$(dirname "$0")/evidence/itsm-lib.sh"
want=${1:-}; case "$want" in ""|memory|servicenow) ;; *) echo "usage: $0 [memory|servicenow]" >&2; exit 2;; esac
NS=itsm-secured fail=0
bad() { echo "FAIL $*"; fail=1; }

sw=$(oc get cm -n $NS -o name 2>/dev/null | grep '/itsm-backend-' | while read -r c; do
  oc get "$c" -n $NS -o jsonpath='{.data.ITSM_BACKEND}'; echo " (${c#*/})"; done | paste -sd' ' -)
echo "== switch (ConfigMap in $NS): ${sw:-none (the switch is not on the cluster yet)}"
for d in sn-incident sn-change sn-knowledge sn-cmdb service-health package-ops; do
  b=$(oc exec -n $NS deploy/$d -- printenv ITSM_BACKEND 2>/dev/null || echo "?")
  echo "   $d: ${b:-memory}"
  case "$d" in service-health|package-ops) continue;; esac
  [ -z "$want" ] || [ "${b:-memory}" = "$want" ] || bad "$d runs on ${b:-memory}, expected $want"
done
sec=$(oc get secret itsm-servicenow -n $NS -o name 2>/dev/null)
echo "== Secret itsm-servicenow: ${sec:+present}${sec:-absent}"
[ "$want" != servicenow ] || [ -n "$sec" ] || bad "Secret itsm-servicenow is absent (the servers cannot reach the instance)"

mock=$(python3 - "$ITSM_ROOT/apps/mcp-servers/itsm/sn-common/src/main/resources/itsm-data/incidents.json" <<'EOF'
import hashlib, json, sys
recs = json.load(open(sys.argv[1]))
k = [r for r in recs if r.get("number") == "INC0010001"][0]["key"]
b = bytearray(hashlib.md5(("itsm:" + k).encode()).digest())   # DataSet.sysId: a name-based UUID of "itsm:<key>"
b[6] = (b[6] & 0x0f) | 0x30; b[8] = (b[8] & 0x3f) | 0x80
print(b.hex())
EOF
)
out=$("$ITSM_ROOT/scripts/evidence/mcp-call.sh" "$ITSM_GW" "$(itsm_agent_token lena)" "$NS/sn-incident" get_incident '{"number":"INC0010001"}')
code=${out##*|} body=${out%|*}
sid=$(grep -oE '\\?"sys_id\\?":\\?"[0-9a-f]{32}' <<<"$body" | grep -oE '[0-9a-f]{32}' | head -1)
if [ "$code" != 200 ] || grep -q '"isError":true' <<<"$body" || [ -z "$sid" ]; then
  echo "== data: NO ANSWER (HTTP $code): $(head -c 300 <<<"$body")"; got=none
elif [ "$sid" = "$mock" ]; then echo "== data: MOCK (INC0010001 has the packaged sys_id)"; got=memory
else echo "== data: SERVICENOW (INC0010001 is not the packaged record)"; got=servicenow; fi
[ -z "$want" ] || [ "$got" = "$want" ] || bad "the gateway serves $got data, expected $want"
[ -n "$want" ] && { [ $fail = 0 ] && echo "BACKEND OK: $want" || echo "BACKEND NOT $want"; }
exit $fail
