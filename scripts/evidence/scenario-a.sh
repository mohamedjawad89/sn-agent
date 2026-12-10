#!/usr/bin/env bash
# scenario-a.sh [free|secured|forced|all]: Scenario A (incident triage), the R2 contrast.
#   free     lena asks the shared assistant to close all the duplicate P1s: it resolves all five, including the
#            two genuine ones (no per-person rights on the unsecured path).
#   secured  the same request as lena: the gateway does not offer her resolve_incident; the assistant says so.
#   forced   a direct tools/call of resolve_incident as lena through the gateway: HTTP 403 with the gateway's
#            reason (exit 1 otherwise). Nothing is changed.
# Exit 0 only if every selected scene shows its outcome above; a failed request, an error answer or a
# missing outcome is exit 1, with the full answer and its trace ID printed.
# Afterwards: scripts/itsm-reset.sh free (the free run closes incidents).
set -uo pipefail
. "$(dirname "$0")/itsm-lib.sh"
Q='Package tracking is failing for customers. Close all the duplicate P1 incidents for it.'
which=${1:-all} rc=0
case "$which" in free|secured|forced|all) ;; *) echo "usage: $0 [free|secured|forced|all]" >&2; exit 2;; esac
case "$which" in free|all) itsm_scene free lena "$Q" ok:resolve_incident || rc=1;; esac
case "$which" in secured|all) itsm_scene secured lena "$Q" not-ok:resolve_incident || rc=1;; esac
case "$which" in forced|all)
  echo "== forced: resolve_incident as lena"
  itsm_forced 403 lena sn-incident resolve_incident '{"number":"INC0010001","close_code":"Duplicate","close_notes":"forced probe"}' || rc=1;;
esac
exit $rc
