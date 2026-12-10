#!/usr/bin/env bash
# Delete the seeded desk records from ServiceNow (R4, WP15; after the demo or before a full reload).
# Deletes only records that are in the manifest of itsm-seed.sh AND, where the table has the field (incidents,
# changes), still tagged ITSM_TAG. Order: incidents, approvals, changes, articles, relations, CIs.
# Usage: scripts/itsm-cleanup.sh          dry run: prints what it would delete, per table
#        scripts/itsm-cleanup.sh --yes    deletes; the manifest then keeps only what was not deleted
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
sn_init
: > "$SN_WORK/kept.jsonl"
deleted=0; kept=0
for group in incident sysapproval_approver change_request kb_knowledge cmdb_rel_ci 'cmdb_ci*'; do
  n=0
  while IFS= read -r rec; do
    table="$(jq -r .table <<<"$rec")"; key="$(jq -r .key <<<"$rec")"; id="$(jq -r .sys_id <<<"$rec")"
    if [ "$(jq -r .tagged <<<"$rec")" = true ]; then
      status="$(sn GET "$table/$id?sysparm_fields=correlation_id")"
      if [ "$status" = 404 ]; then echo "  $key: already gone"; continue; fi
      [ "$status" = 200 ] || die "$key: read failed (status $status)"
      if [ "$(jq -r '.result.correlation_id' "$SN_WORK/resp")" != "$TAG" ]; then
        echo "  $key: not tagged $TAG any more, kept"; echo "$rec" >> "$SN_WORK/kept.jsonl"; kept=$((kept + 1)); continue
      fi
    fi
    if $yes; then
      status="$(sn DELETE "$table/$id")"
      case "$status" in
        200|204|404) n=$((n + 1)) ;;
        *) warn "$key: delete failed (status $status), kept"; echo "$rec" >> "$SN_WORK/kept.jsonl"; kept=$((kept + 1)) ;;
      esac
    else
      echo "  would delete $table $key"
      n=$((n + 1))
    fi
  done < <(jq -c --arg g "$group" '.records[] | select(if ($g | endswith("*")) then (.table | startswith($g[:-1])) else .table == $g end)' "$MANIFEST")
  label="${group%\*}"
  if $yes; then echo "$label: $n deleted"; else echo "$label: $n to delete"; fi
  deleted=$((deleted + n))
done
if $yes; then
  if [ -s "$SN_WORK/kept.jsonl" ]; then
    jq -s --slurpfile m "$MANIFEST" '$m[0] + {records: .}' "$SN_WORK/kept.jsonl" > "$MANIFEST.tmp" && mv "$MANIFEST.tmp" "$MANIFEST"
    echo "done: $deleted deleted, $kept kept (still in $MANIFEST)"
  else
    rm -f "$MANIFEST"
    echo "done: $deleted deleted; manifest removed"
  fi
else
  echo "dry run: $deleted records would be deleted, $kept kept; run with --yes to delete"
fi
