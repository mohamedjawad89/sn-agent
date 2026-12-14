#!/usr/bin/env bash
# Retire the seeded desk records in ServiceNow (after the demo or before a full reload). Deletes nothing: the
# integration user has no admin role and may not DELETE, so every record stays on the instance in a state the
# desk does not show, and itsm-seed.sh reuses it on its next run (the demo numbers stay the same).
#   incidents  cancelled (state cancelled); where the state model does not allow it (resolved), closed with a close
#              code; already closed or cancelled: state kept. All get correlation_id ITSM_RETIRED_TAG, so the desk's
#              reads (tagged ITSM_TAG only) no longer see them
#   changes    cancelled; where not allowed, closed (close code unsuccessful); already closed: state kept; tag as above
#   approvals  every row of a retired change is set to cancelled
#   articles   workflow_state retired (the desk reads published articles only)
#   CIs, relations  left as they are; the next seed reuses them by name (no churn in the CMDB)
# Only records in the manifest of itsm-seed.sh are touched, and incidents and changes only while still tagged
# ITSM_TAG; incidents and changes tagged ITSM_TAG that a demo run made (not in the manifest) are retired the same way.
# The manifest stays, with state "cleaned" and per record what was done (cleanup: cancelled, closed, retagged,
# retired, kept, gone); itsm-seed.sh accepts a cleaned manifest and writes a new one.
# Usage: scripts/itsm-cleanup.sh          dry run: prints what it would do, per table
#        scripts/itsm-cleanup.sh --yes    does it
# Same environment as itsm-seed.sh.
set -euo pipefail
# shellcheck source=itsm-seed.sh
. "$(dirname "$0")/itsm-seed.sh"

yes=false
case "${1:-}" in
  --yes) yes=true ;;
  "") ;;
  *) echo "usage: $0 [--yes]" >&2; exit 2 ;;
esac
[ -f "$MANIFEST" ] || die "no manifest at $MANIFEST: nothing to clean up"
[ "$RETIRED_TAG" != "$TAG" ] || die "ITSM_RETIRED_TAG must differ from ITSM_TAG"
sn_init
MAPS="$(sn_maps)"
st() { jq -r --arg s "$1" --arg v "$2" '.[$s][$v]' <<<"$MAPS"; }
: > "$SN_WORK/done.jsonl"      # every manifest record, with .cleanup
: > "$SN_WORK/counts"
: > "$SN_WORK/retired"         # sys_ids of the changes retired here (their approval rows follow them)

# try BODY_JSON TABLE SYS_ID: PATCH, true on 200.
try() {
  echo "$1" > "$SN_WORK/patch.json"
  [ "$(sn PATCH "$2/$3" "$SN_WORK/patch.json")" = 200 ]
}

# retire TABLE SYS_ID STATE: prints what was done (cancelled, closed, retagged) or nothing when every PATCH failed.
retire() {
  local table="$1" id="$2" state="$3" closed cancelled code tag close
  tag="$(jq -n -c --arg t "$RETIRED_TAG" '{correlation_id:$t}')"
  if [ "$table" = incident ]; then
    closed="$(st incident_state closed)"; cancelled="$(st incident_state cancelled)"
    code="$(jq -r '.result.close_code // ""' "$SN_WORK/cur.json")"
    [ -n "$code" ] || code="$(st close_code Solved)"
    close="$(jq -n -c --arg s "$closed" --arg c "$code" '{state:$s, close_code:$c, close_notes:"Closed by itsm-cleanup.sh: demo data set retired"}')"
  else
    closed="$(st change_state closed)"; cancelled="$(st change_state cancelled)"
    close="$(jq -n -c --arg s "$closed" '{state:$s, close_code:"unsuccessful", close_notes:"Closed by itsm-cleanup.sh: demo data set retired"}')"
  fi
  if [ "$state" = "$closed" ] || [ "$state" = "$cancelled" ]; then
    try "$tag" "$table" "$id" && echo retagged
    return 0
  fi
  if try "$(jq -c --arg s "$cancelled" '. + {state:$s}' <<<"$tag")" "$table" "$id"; then echo cancelled
  elif try "$(jq -c --argjson c "$close" '. + $c' <<<"$tag")" "$table" "$id"; then echo closed
  elif try "$tag" "$table" "$id"; then echo retagged
  fi
}

# A write the instance refused: warned now, and the run ends incomplete (exit 1, manifest state cleanup-incomplete)
# so a later run retries it; the manifest says "cleaned" only when every retirement went through.
: > "$SN_WORK/refused"
refused() { warn "$*"; echo "$*" >> "$SN_WORK/refused"; }

# one RECORD_JSON: handles one tagged record (incident or change); appends it to done.jsonl with .cleanup.
one() {
  local rec="$1" table key id status what
  table="$(jq -r .table <<<"$rec")"; key="$(jq -r .key <<<"$rec")"; id="$(jq -r .sys_id <<<"$rec")"
  status="$(sn GET "$table/$id?sysparm_fields=correlation_id,state,close_code")"
  if [ "$status" = 404 ]; then what=gone
  else
    [ "$status" = 200 ] || die "$key: read failed (status $status)$(sn_reason)"
    cp "$SN_WORK/resp" "$SN_WORK/cur.json"
    case "$(jq -r .result.correlation_id "$SN_WORK/cur.json")" in
      "$RETIRED_TAG") what="$(jq -r '.cleanup // "retagged"' <<<"$rec")" ;;
      "$TAG")
        if $yes; then
          what="$(retire "$table" "$id" "$(jq -r .result.state "$SN_WORK/cur.json")")"
          [ -n "$what" ] || { refused "$key: every update was refused, kept$(sn_reason)"; what=kept; }
        else
          what="to retire"
        fi ;;
      *) echo "  $key: not tagged $TAG any more, kept"; what=kept ;;
    esac
  fi
  [ "$table" != change_request ] || [ "$what" = kept ] || [ "$what" = gone ] || echo "$id" >> "$SN_WORK/retired"
  jq -c --arg w "$what" '. + {cleanup:$w}' <<<"$rec" >> "$SN_WORK/done.jsonl"
  echo "$table:$what" >> "$SN_WORK/counts"
}

for table in incident change_request; do
  while IFS= read -r rec; do one "$rec"; done < <(jq -c --arg t "$table" '.records[] | select(.table == $t)' "$MANIFEST")
  # tagged records a demo run made: not in the manifest, retired the same way and added to it
  rows="$(sn_rows "$table" "correlation_id=$TAG" sys_id,number 10000)"
  while IFS= read -r rec; do one "$rec"; done < <(jq -c --arg t "$table" --slurpfile m "$MANIFEST" \
    '.[] | select(.sys_id as $i | [$m[0].records[].sys_id] | index($i) | not)
     | {table:$t, key:("extra:" + .number), sys_id, tagged:true, extra:true}' <<<"$rows")
done

# approval rows: those of a retired change are cancelled; the others are kept as they are
echo '{"state":"cancelled"}' > "$SN_WORK/cancel.json"
while IFS= read -r chg; do
  rows="$(sn_rows sysapproval_approver "sysapproval=$chg" sys_id,state 1000)"
  for a in $(jq -r '.[] | select(.state != "cancelled") | .sys_id' <<<"$rows"); do
    if $yes; then
      [ "$(sn PATCH "sysapproval_approver/$a" "$SN_WORK/cancel.json")" = 200 ] || refused "approval row $a: cancel refused$(sn_reason)"
    fi
  done
done < "$SN_WORK/retired"
while IFS= read -r rec; do
  chg_id="$(jq -r --arg c "chg:$(jq -r '.key | split(":")[1]' <<<"$rec")" '.records[] | select(.key == $c) | .sys_id' "$MANIFEST")"
  if grep -qxF "$chg_id" "$SN_WORK/retired"; then what="$($yes && echo cancelled || echo "to cancel")"; else what=kept; fi
  jq -c --arg w "$what" '. + {cleanup:$w}' <<<"$rec" >> "$SN_WORK/done.jsonl"
  echo "sysapproval_approver:$what" >> "$SN_WORK/counts"
done < <(jq -c '.records[] | select(.table == "sysapproval_approver")' "$MANIFEST")

# articles: retired
echo '{"workflow_state":"retired"}' > "$SN_WORK/retire.json"
while IFS= read -r rec; do
  key="$(jq -r .key <<<"$rec")"; id="$(jq -r .sys_id <<<"$rec")"
  status="$(sn GET "kb_knowledge/$id?sysparm_fields=workflow_state")"
  if [ "$status" = 404 ]; then what=gone
  elif [ "$status" != 200 ]; then die "$key: read failed (status $status)$(sn_reason)"
  elif [ "$(jq -r .result.workflow_state "$SN_WORK/resp")" = retired ]; then what=retired
  elif $yes; then
    if [ "$(sn PATCH "kb_knowledge/$id" "$SN_WORK/retire.json")" = 200 ]; then what=retired
    else refused "$key: retire refused, kept$(sn_reason)"; what=kept; fi
  else what="to retire"; fi
  jq -c --arg w "$what" '. + {cleanup:$w}' <<<"$rec" >> "$SN_WORK/done.jsonl"
  echo "kb_knowledge:$what" >> "$SN_WORK/counts"
done < <(jq -c '.records[] | select(.table == "kb_knowledge")' "$MANIFEST")

# CIs and relations: left for the next seed to reuse
while IFS= read -r rec; do
  jq -c '. + {cleanup:"kept"}' <<<"$rec" >> "$SN_WORK/done.jsonl"
  t="$(jq -r 'if .table == "cmdb_rel_ci" then "cmdb_rel_ci" else "cmdb_ci" end' <<<"$rec")"
  echo "$t:kept" >> "$SN_WORK/counts"
done < <(jq -c '.records[] | select(.table == "cmdb_rel_ci" or (.table | startswith("cmdb_ci")))' "$MANIFEST")

sort "$SN_WORK/counts" | uniq -c | while read -r n k; do echo "${k%%:*}: $n ${k#*:}"; done
if $yes && [ -s "$SN_WORK/refused" ]; then
  jq -s --slurpfile m "$MANIFEST" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '$m[0] + {state:"cleanup-incomplete", cleaned_at:$at, records:.}' "$SN_WORK/done.jsonl" > "$MANIFEST.tmp"
  mv "$MANIFEST.tmp" "$MANIFEST"
  echo "INCOMPLETE: $(wc -l < "$SN_WORK/refused" | tr -d ' ') write(s) refused (above); the desk may still show some demo records." \
    "Fix the cause (roles, state model), then run itsm-cleanup.sh --yes again (manifest state cleanup-incomplete)" >&2
  exit 1
elif $yes; then
  jq -s --slurpfile m "$MANIFEST" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '$m[0] + {state:"cleaned", cleaned_at:$at, records:.}' "$SN_WORK/done.jsonl" > "$MANIFEST.tmp"
  mv "$MANIFEST.tmp" "$MANIFEST"
  echo "done: nothing deleted; $(jq '[.records[] | select(.cleanup == "kept")] | length' "$MANIFEST") kept as they are," \
    "the rest retired (manifest: $MANIFEST, state cleaned)"
else
  echo "dry run: nothing changed; run with --yes to retire"
fi
