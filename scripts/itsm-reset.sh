#!/usr/bin/env bash
# Put the Brightline demo back to its start: the tool servers keep their state in memory, so a rollout
# restart reloads the packaged data set. Waits until every server is ready and prints the time it took.
# Usage: scripts/itsm-reset.sh free|secured|all
set -euo pipefail
case "${1:-}" in
  free) set -- itsm-free ;;
  secured) set -- itsm-secured ;;
  all) set -- itsm-free itsm-secured ;;
  *) echo "usage: $0 free|secured|all" >&2; exit 2 ;;
esac
start=$(date +%s)
for ns in "$@"; do
  oc get ns "$ns" >/dev/null 2>&1 || { echo "$ns: not there, skipped"; continue; }
  oc rollout restart deploy -n "$ns" -l app.kubernetes.io/part-of=brightline-itsm
done
for ns in "$@"; do
  oc get ns "$ns" >/dev/null 2>&1 || continue
  for d in $(oc get deploy -n "$ns" -l app.kubernetes.io/part-of=brightline-itsm -o name); do
    oc rollout status "$d" -n "$ns" --timeout=180s
  done
done
echo "reset done in $(( $(date +%s) - start )) s"
