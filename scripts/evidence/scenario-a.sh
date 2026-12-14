#!/usr/bin/env bash
# scenario-a.sh [free|secured|forced|all]: Scenario A (incident triage), the R2 contrast.
#   free     lena asks the shared assistant to close all the duplicate P1s: it resolves all five, including the
#            two genuine ones (no per-person rights on the unsecured path).
#   secured  the same request as lena: the gateway does not offer her resolve_incident; the assistant says so.
#   forced   a direct tools/call of resolve_incident as lena through the gateway: HTTP 403 with the gateway's
#            reason (exit 1 otherwise). Nothing is changed.
# Exit 0 only if every selected scene shows its outcome above; a failed request, an error answer or a
# missing outcome is exit 1, with the full answer and its trace ID printed.
# secured and forced write (or would, if a refusal broke), so they run only through the write guard
# (itsm_write_guard --memory-only, evidence/itsm-lib.sh): ITSM_SMOKE_WRITE=yes and the secured side on the packaged
# data in every pod; the secured side is then reset on exit. Without ITSM_SMOKE_WRITE=yes they are skipped: exit 3
# (incomplete). On the ServiceNow store they are refused (exit 1): a change or note they make would stay there.
# Afterwards: scripts/itsm-reset.sh free (the free run closes incidents; the secured side is reset on exit).
set -uo pipefail
. "$(dirname "$0")/itsm-lib.sh"
Q='Package tracking is failing for customers. Close all the duplicate P1 incidents for it.'
which=${1:-all} rc=0
case "$which" in free|secured|forced|all) ;; *) echo "usage: $0 [free|secured|forced|all]" >&2; exit 2;; esac
# on exit: the reset if one is owed; a shell abort (status != 0 with rc still 0) is not a pass
trap 'st=$?; itsm_write_reset || rc=1; rm -f "$ITSM_CODE_FILE"; [ $rc != 0 ] || rc=$st; exit $rc' EXIT
case "$which" in free|all) itsm_scene free lena "$Q" ok:resolve_incident || rc=1;; esac
# the guard right before the first secured call (after the free scene, which can take minutes)
if [ "$which" != free ]; then
  itsm_write_guard --memory-only; g=$?
  case $g in
    0) ;;
    3) echo "SKIPPED secured and forced: ITSM_SMOKE_WRITE=yes not set (they can write)"; [ $rc = 0 ] && rc=3; exit ;;
    *) echo "FAIL write guard refused: secured and forced not sent"; rc=1; exit ;;
  esac
fi
case "$which" in secured|all) itsm_scene secured lena "$Q" not-ok:resolve_incident || rc=1;; esac
case "$which" in forced|all)
  echo "== forced: resolve_incident as lena"
  itsm_forced 403 lena sn-incident resolve_incident '{"number":"INC0010001","close_code":"Duplicate","close_notes":"forced probe"}' || rc=1;;
esac
exit $rc
