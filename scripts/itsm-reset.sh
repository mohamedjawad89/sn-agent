#!/usr/bin/env bash
# Put the desk demo back to its start: the tool servers keep their state in memory, so a rollout
# restart reloads the packaged data set. Waits until every server is ready and prints the time it took.
# Usage: scripts/itsm-reset.sh free|secured|all
#        scripts/itsm-reset.sh --servicenow   (R4) PATCH the seeded incidents, changes and approval rows back to
#        their seed values by the manifest of itsm-seed.sh, times re-anchored at now, a "reset" work note on each.
#        Deletes nothing (no DELETE is ever sent: the integration user may not delete); approval rows added
#        during a run are cancelled. A record no longer tagged ITSM_TAG is left alone, and so are the approval
#        rows of such a change. Refused after itsm-cleanup.sh (seed again instead). Same environment as itsm-seed.sh.
#        A change's state and approval are not sent: an instance's change model refuses a step back (403 Check State
#        Transition), and an update with the rules on may recompute a change's approval; so the admin script
#        (itsm-seed.sh --admin-script, run AFTER this, then itsm-seed.sh --verify) resets those; the changes that
#        differ from the seed are listed on a line "LEFT TO THE ADMIN SCRIPT: <keys>". A closed incident that is
#        still closed is not sent (an instance's ACL refuses updates to a closed incident).
set -euo pipefail

reset_servicenow() {
  # shellcheck source=itsm-seed.sh
  . "$(dirname "$0")/itsm-seed.sh"
  [ -f "$MANIFEST" ] || die "no manifest at $MANIFEST: seed first (itsm-seed.sh)"
  case "$(jq -r '.state // empty' "$MANIFEST")" in
    cleaned) die "the data set was cleaned up (itsm-cleanup.sh): seed first" ;;
    cleanup-incomplete) die "a cleanup stopped part way: run itsm-cleanup.sh --yes again, then seed" ;;
  esac
  local start; start=$(date +%s)
  sn_init
  sn_lookup_fixed
  jq -c '[.records[] | {(.key): .sys_id}] | add + $r[0]' --slurpfile r "$SN_WORK/refs.json" "$MANIFEST" > "$SN_WORK/refs.tmp"
  mv "$SN_WORK/refs.tmp" "$SN_WORK/refs.json"
  sn_plan > "$SN_WORK/plan.jsonl"
  local rec table key id status line patched=0 skipped=0 closed=0 approvals=0 extra=0 left=""
  local CLOSED; CLOSED="$(jq -r '.incident_state.closed' <<<"$(sn_maps)")"
  : > "$SN_WORK/checked"   # keys of the changes that passed the tag check; only their approval rows are reset
  while IFS= read -r rec; do
    table="$(jq -r .table <<<"$rec")"; key="$(jq -r .key <<<"$rec")"; id="$(jq -r .sys_id <<<"$rec")"
    status="$(sn GET "$table/$id?sysparm_fields=correlation_id,state")"
    if [ "$status" = 404 ]; then warn "$key: gone, skipped"; skipped=$((skipped + 1)); continue; fi
    [ "$status" = 200 ] || die "$key: read failed (status $status)$(sn_reason)"
    if [ "$(jq -r '.result.correlation_id' "$SN_WORK/resp")" != "$TAG" ]; then
      warn "$key: no longer tagged $TAG, left alone"; skipped=$((skipped + 1)); continue
    fi
    # a closed incident that is still closed is not sent: no tool closes or reopens one, and an instance's ACL
    # refuses any update to a closed incident (403 ACL Exception Update Failed)
    if [ "$table" = incident ] && [ "$(jq -r '.result.state' "$SN_WORK/resp")" = "$CLOSED" ] \
       && [ "$(jq -r --arg k "$key" '.records[] | select(.key == $k) | .seed.state' "$MANIFEST")" = "$CLOSED" ]; then
      echo "$key: closed, as in the seed: not sent"; closed=$((closed + 1)); continue
    fi
    : > "$SN_WORK/body.json"
    jq -c --arg k "$key" 'select(.key == $k)' "$SN_WORK/plan.jsonl" | while IFS= read -r line; do
      sn_body "$line"
    done | jq -s -c --arg t "$table" '
      # fields a run may have filled that the seed leaves empty go back to empty
      (if $t == "incident" then {close_code:"", close_notes:"", rfc:""} else {backout_plan:"", parent:""} end)
      + add | del(.number) | if $t == "change_request" then del(.state, .approval) else . end' > "$SN_WORK/body.json"
    status="$(sn PATCH "$table/$id" "$SN_WORK/body.json")"
    [ "$status" = 200 ] || die "$key: reset failed (status $status)$(sn_reason)"
    sn_note "$table" "$id" "reset to the seed state by itsm-reset.sh"
    patched=$((patched + 1))
    if [ "$table" = change_request ]; then
      echo "$key" >> "$SN_WORK/checked"
      # state and approval were not sent: name the change if they differ from the seed (the admin script's part)
      status="$(sn GET "change_request/$id?sysparm_fields=state,approval")"
      [ "$status" = 200 ] || die "$key: read back failed (status $status)$(sn_reason)"
      jq -e --argjson s "$(jq -c --arg k "$key" '.records[] | select(.key == $k) | .seed | {state, approval}' "$MANIFEST")" \
        '.result | {state, approval} == $s' "$SN_WORK/resp" >/dev/null || left="$left $key"
      # approval rows added during a run (not in the manifest) are cancelled, not deleted
      status="$(sn GET "sysapproval_approver?sysparm_fields=sys_id&sysparm_query=$(uri "sysapproval=$id")")"
      [ "$status" = 200 ] || die "$key: approvals read failed (status $status)$(sn_reason)"
      for a in $(jq -r '.result[].sys_id' "$SN_WORK/resp"); do
        if ! jq -e --arg a "$a" '.records[] | select(.sys_id == $a)' "$MANIFEST" >/dev/null; then
          jq -n '{state:"cancelled"}' > "$SN_WORK/appr.json"
          status="$(sn PATCH "sysapproval_approver/$a" "$SN_WORK/appr.json")"
          [ "$status" = 200 ] || die "approval $a: cancel failed (status $status)$(sn_reason)"
          extra=$((extra + 1))
        fi
      done
    fi
  done < <(jq -c '.records[] | select(.tagged)' "$MANIFEST")
  while IFS= read -r rec; do
    id="$(jq -r .sys_id <<<"$rec")"
    # appr:<change number>:<n> belongs to chg:<change number>; a change skipped above keeps its approvals as they are
    if ! grep -qxF "chg:$(jq -r '.key | split(":")[1]' <<<"$rec")" "$SN_WORK/checked"; then
      warn "$(jq -r .key <<<"$rec"): its change was skipped, left alone"; skipped=$((skipped + 1)); continue
    fi
    jq -c '.seed | {state}' <<<"$rec" > "$SN_WORK/appr.json"
    status="$(sn PATCH "sysapproval_approver/$id" "$SN_WORK/appr.json")"
    if [ "$status" = 200 ]; then approvals=$((approvals + 1)); else warn "$(jq -r .key <<<"$rec"): status $status$(sn_reason)"; fi
  done < <(jq -c '.records[] | select(.table == "sysapproval_approver")' "$MANIFEST")
  echo "reset: $patched records, $closed closed incident(s) not sent, $approvals approval rows," \
    "$extra added approval rows cancelled, $skipped skipped, in $(( $(date +%s) - start )) s"
  echo "changes: state and approval not sent (the change model refuses a step back); the admin script, run after this, resets them"
  if [ -n "$left" ]; then echo "LEFT TO THE ADMIN SCRIPT:$left"; fi
}

if [ "${1:-}" = "--servicenow" ]; then
  reset_servicenow
  exit 0
fi
case "${1:-}" in
  free) set -- itsm-free ;;
  secured) set -- itsm-secured ;;
  all) set -- itsm-free itsm-secured ;;
  *) echo "usage: $0 free|secured|all|--servicenow" >&2; exit 2 ;;
esac
start=$(date +%s)
for ns in "$@"; do
  oc get ns "$ns" >/dev/null 2>&1 || { echo "$ns: not there, skipped"; continue; }
  oc rollout restart deploy -n "$ns" -l app.kubernetes.io/part-of=desk-itsm
done
for ns in "$@"; do
  oc get ns "$ns" >/dev/null 2>&1 || continue
  for d in $(oc get deploy -n "$ns" -l app.kubernetes.io/part-of=desk-itsm -o name); do
    oc rollout status "$d" -n "$ns" --timeout=180s
  done
done
echo "reset done in $(( $(date +%s) - start )) s"
