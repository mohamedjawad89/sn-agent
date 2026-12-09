#!/usr/bin/env bash
# itsm-smoke.sh free|secured: smoke test of the built portal and the desk tools on one path.
#  1 the five tool servers in itsm-<env> are Ready;  2 the portal answers /q/health/ready;
#  3 lena asks "Is parcel tracking healthy?" on /agent/ask: get_service_health is called and succeeds, no error.
# On secured, (3) goes through token exchange and the gateway. Exit 0 only if all three pass.
set -uo pipefail
. "$(dirname "$0")/evidence/itsm-lib.sh"
env=${1:-}; case "$env" in free|secured) ;; *) echo "usage: $0 free|secured" >&2; exit 2;; esac
fail=0
ready=$(oc get pods -n "itsm-$env" -l app.kubernetes.io/part-of=brightline-itsm \
  -o jsonpath='{range .items[*]}{.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' 2>/dev/null | grep -c True)
[ "$ready" -ge 5 ] && echo "ok   tool servers ready in itsm-$env: $ready" || { echo "FAIL tool servers ready in itsm-$env: $ready of 5"; fail=1; }
host=$(itsm_portal "$env")
code=$(curl -sk -o /dev/null -w '%{http_code}' "https://$host/q/health/ready")
[ "$code" = 200 ] && echo "ok   portal $host ready" || { echo "FAIL portal ${host:-route missing} /q/health/ready: $code"; fail=1; }
ans=$(itsm_ask "$env" lena "Is parcel tracking healthy?")
itsm_calls "$ans"
python3 -c '
import sys, json
r = json.loads(sys.argv[1])
ok = not r.get("error") and any(c.get("tool") == "get_service_health" and c.get("outcome") == "success" for c in r.get("toolCalls") or [])
sys.exit(0 if ok else 1)' "$ans" 2>/dev/null && echo "ok   get_service_health answered for lena" || { echo "FAIL no successful get_service_health"; fail=1; }
[ $fail = 0 ] && echo "SMOKE PASSED ($env)" || echo "SMOKE FAILED ($env)"
exit $fail
