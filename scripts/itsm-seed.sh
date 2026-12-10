#!/usr/bin/env bash
# Seed the desk data set (the same files the in-memory store reads) into a ServiceNow instance through the
# Table API (release R4, WP15). Bash, curl and jq only.
#
# Usage: scripts/itsm-seed.sh            create every record and write the manifest
#        scripts/itsm-seed.sh --plan     print the records it would create (no network, no credentials)
#
# Environment (never echoed; nothing here is written to the repository):
#   SN_URL                     instance base URL (https; SN_ALLOW_HTTP=true lifts that for the local mock only)
#   SN_AUTH                    oauth (default) or basic (the stated fallback)
#   SN_CLIENT_ID, SN_CLIENT_SECRET, SN_TOKEN_URL (default $SN_URL/oauth_token.do), SN_SCOPE (optional)
#   SN_USER, SN_PASSWORD       only with SN_AUTH=basic
#   ITSM_TAG                   correlation_id put on every incident and change (default DEMO-ITSM)
#   ITSM_DATA_DIR              data set directory (default: the packaged set in sn-common)
#   ITSM_MANIFEST              manifest path (default apps/mcp-servers/itsm/.manifest.json, git-ignored)
#   SN_MAP_FILE                optional JSON overriding the value maps (same sections as the store's SnMaps)
#   SN_KB_BASE                 optional sys_id of the demo knowledge base for the articles
#
# The manifest is written after every record (complete:false until the end), so a run that stops part way
# leaves a manifest of what it did create: itsm-cleanup.sh --yes removes it, then seed again.
# Order: CIs, relations, changes (and their approval rows), incidents, change parents, articles. One token is
# fetched per run and sent as "Authorization: Bearer"; it lives in a private temp file removed on exit.
# Incidents are written with impact and urgency (the instance derives priority) and a caller; changes with
# choice values. The users (approvers, the demo caller desk.caller) must already exist: the seed creates none.
# This file is also sourced by itsm-reset.sh and itsm-cleanup.sh for the shared functions.
set -euo pipefail
set +x

ITSM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ITSM_MODULE="$ITSM_ROOT/apps/mcp-servers/itsm"
DATA_DIR="${ITSM_DATA_DIR:-$ITSM_MODULE/sn-common/src/main/resources/itsm-data}"
MANIFEST="${ITSM_MANIFEST:-$ITSM_MODULE/.manifest.json}"
TAG="${ITSM_TAG:-DEMO-ITSM}"

die() { echo "itsm: $*" >&2; exit 1; }
warn() { echo "itsm: $*" >&2; }

# ---- value maps (defaults as the store's SnMaps; SN_MAP_FILE overrides) --------------------------------------
sn_maps() {
  local defaults='{
    "incident_state": {"new":"1","in_progress":"2","on_hold":"3","resolved":"6","closed":"7","cancelled":"8"},
    "close_code": {"Duplicate":"Duplicate","Solved":"Solution provided","Workaround":"Workaround provided"},
    "change_state": {"new":"-5","assess":"-4","authorize":"-3","scheduled":"-2","implement":"-1","review":"0","closed":"3","cancelled":"4"},
    "approval_state": {"requested":"requested","approved":"approved","rejected":"rejected","not_requested":"not requested","cancelled":"cancelled"},
    "ci_status": {"operational":"1","non_operational":"2","repair_in_progress":"3","dr_standby":"4","ready":"5","retired":"6"},
    "impact_urgency": {"1":"1/1","2":"1/2","3":"2/2","4":"2/3","5":"3/3"}}'
  if [ -n "${SN_MAP_FILE:-}" ]; then
    jq -c --argjson d "$defaults" '. as $o | $d | with_entries(.value += ($o[.key] // {}))' "$SN_MAP_FILE"
  else
    jq -c -n --argjson d "$defaults" '$d'
  fi
}

# ---- the plan: every record to write, with references by key ------------------------------------------------
# One JSON object per line: {op, table, key, body, refs:{field:"ci:<name>"|"chg:<number>"|"inc:<number>"|
# "user:<user_name>"|"reltype:<name>"}, notes:[...] , tagged}. Times are resolved against now.
sn_plan() {
  local maps; maps="$(sn_maps)"
  for f in services relations changes incidents articles; do
    [ -f "$DATA_DIR/$f.json" ] || die "data file missing: $DATA_DIR/$f.json"
  done
  jq -n -c --argjson m "$maps" --arg tag "$TAG" --arg kb "${SN_KB_BASE:-}" \
    --slurpfile ci "$DATA_DIR/services.json" --slurpfile rel "$DATA_DIR/relations.json" \
    --slurpfile chg "$DATA_DIR/changes.json" --slurpfile inc "$DATA_DIR/incidents.json" \
    --slurpfile kbs "$DATA_DIR/articles.json" '
    def t: if . == null or . == "" then null
      elif test("^[+-][0-9]+[smhd]$") then
        (capture("^(?<s>[+-])(?<n>[0-9]+)(?<u>[smhd])$")) as $c
        | ($c.n | tonumber) * ({"s":1,"m":60,"h":3600,"d":86400}[$c.u]) * (if $c.s == "-" then -1 else 1 end)
        | (now + .) | floor | strftime("%Y-%m-%d %H:%M:%S")
      else (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601 | strftime("%Y-%m-%d %H:%M:%S")) end;
    def map($s): . as $v | ($m[$s][$v] // $v);
    def clean: with_entries(select(.value != null and .value != ""));
    ( $ci[0][] | {op:"create", table:.sys_class_name, key:("ci:" + .name), tagged:false,
        body:({name, sys_class_name, operational_status:(.operational_status | map("ci_status")), owned_by} | clean),
        refs:{}, notes:[]} ),
    ( $rel[0][] | {op:"create", table:"cmdb_rel_ci", key:("rel:" + .key), tagged:false, body:{},
        refs:{parent:("ci:" + .parent), child:("ci:" + .child), type:("reltype:" + .type)}, notes:[]} ),
    ( $chg[0][] | . as $c | {op:"create", table:"change_request", key:("chg:" + .number), tagged:true,
        body:({number, short_description, description, type, state:(.state | map("change_state")),
          approval:(.approval | map("approval_state")), start_date:(.start_date | t), end_date:(.end_date | t),
          requested_by_date:(.requested_at | t),
          backout_plan:(if .rollback_of then "Rollback of " + .rollback_of else null end),
          correlation_id:$tag} | clean),
        refs:{cmdb_ci:("ci:" + .cmdb_ci)}, notes:[(.work_notes // [])[] | .text]},
      ( (.approvals // []) | to_entries[] | {op:"create", table:"sysapproval_approver",
          key:("appr:" + $c.number + ":" + (.key | tostring)), tagged:false,
          body:{state:(.value.state | map("approval_state"))},
          refs:{sysapproval:("chg:" + $c.number), approver:("user:" + .value.approver)}, notes:[]} ) ),
    ( $inc[0][] | ($m.impact_urgency[(.priority | tostring)] | split("/")) as $iu
      | {op:"create", table:"incident", key:("inc:" + .number), tagged:true,
        body:({number, short_description, description, impact:$iu[0], urgency:$iu[1],
          state:(.state | map("incident_state")), opened_at:(.opened_at | t),
          close_code:(if .close_code then (.close_code | map("close_code")) else null end), close_notes,
          correlation_id:$tag} | clean),
        refs:({cmdb_ci:("ci:" + .cmdb_ci), caller_id:"user:desk.caller"}
          + (if .related_change then {rfc:("chg:" + .related_change)} else {} end)),
        notes:[(.work_notes // [])[] | .text]} ),
    ( $chg[0][] | select(.related_incident) | {op:"link", table:"change_request", key:("chg:" + .number),
        tagged:true, body:{}, refs:{parent:("inc:" + .related_incident)}, notes:[]} ),
    ( $kbs[0][] | {op:"create", table:"kb_knowledge", key:("kb:" + .number), tagged:false,
        body:({number, short_description, text:("<p>" + .text + "</p>"), kb_category, workflow_state,
          kb_knowledge_base:$kb} | clean), refs:{}, notes:[]} )
  '
}

# ---- HTTP -----------------------------------------------------------------------------------------------------
SN_WORK=""
sn_cleanup() { [ -n "$SN_WORK" ] && rm -rf "$SN_WORK"; return 0; }

sn_init() {
  [ -n "${SN_URL:-}" ] || die "SN_URL is not set"
  command -v jq >/dev/null || die "jq is required"
  SN_BASE="${SN_URL%/}"
  local u
  for u in "$SN_BASE" "${SN_TOKEN_URL:-$SN_BASE/oauth_token.do}"; do
    case "$u" in
      https://*) ;;
      http://*) [ "${SN_ALLOW_HTTP:-}" = true ] || die "SN_URL and SN_TOKEN_URL must be https (SN_ALLOW_HTTP=true only for the local mock)" ;;
      *) die "SN_URL and SN_TOKEN_URL must be https URLs" ;;
    esac
  done
  SN_WORK="$(umask 077 && mktemp -d "${TMPDIR:-/tmp}/itsm-sn.XXXXXX")"
  trap sn_cleanup EXIT
  case "${SN_AUTH:-oauth}" in
    oauth)
      [ -n "${SN_CLIENT_ID:-}" ] && [ -n "${SN_CLIENT_SECRET:-}" ] || die "SN_CLIENT_ID and SN_CLIENT_SECRET are required"
      local status
      # the credentials go to curl through private files, never on a command line
      (umask 077 && printf %s "$SN_CLIENT_ID" > "$SN_WORK/cid" && printf %s "$SN_CLIENT_SECRET" > "$SN_WORK/csec" \
        && printf %s "${SN_SCOPE:-}" > "$SN_WORK/scope")
      if [ -n "${SN_SCOPE:-}" ]; then set -- --data-urlencode "scope@$SN_WORK/scope"; else set --; fi
      status="$(curl -sS -o "$SN_WORK/token.json" -w '%{http_code}' -X POST "${SN_TOKEN_URL:-$SN_BASE/oauth_token.do}" \
        -H 'Accept: application/json' --data-urlencode grant_type=client_credentials \
        --data-urlencode "client_id@$SN_WORK/cid" --data-urlencode "client_secret@$SN_WORK/csec" "$@")" \
        || die "token request failed"
      rm -f "$SN_WORK/cid" "$SN_WORK/csec" "$SN_WORK/scope"
      [ "$status" = 200 ] || die "token request refused (status $status)"
      (umask 077 && jq -r '"Authorization: Bearer " + .access_token' "$SN_WORK/token.json" > "$SN_WORK/auth")
      rm -f "$SN_WORK/token.json"
      ;;
    basic)
      [ -n "${SN_USER:-}" ] && [ -n "${SN_PASSWORD:-}" ] || die "SN_USER and SN_PASSWORD are required with SN_AUTH=basic"
      (umask 077 && printf 'Authorization: Basic %s\n' "$(printf '%s:%s' "$SN_USER" "$SN_PASSWORD" | base64 | tr -d '\n')" > "$SN_WORK/auth")
      ;;
    *) die "SN_AUTH must be oauth or basic" ;;
  esac
}

# sn METHOD PATH [BODY_FILE]: the answer goes to $SN_WORK/resp; prints the HTTP status.
sn() {
  local method="$1" path="$2" body="${3:-}"
  if [ -n "$body" ]; then
    curl -sS -o "$SN_WORK/resp" -w '%{http_code}' -X "$method" "$SN_BASE/api/now/table/$path" \
      -H @"$SN_WORK/auth" -H 'Accept: application/json' -H 'Content-Type: application/json' --data-binary @"$body"
  else
    curl -sS -o "$SN_WORK/resp" -w '%{http_code}' -X "$method" "$SN_BASE/api/now/table/$path" \
      -H @"$SN_WORK/auth" -H 'Accept: application/json' -H 'Content-Type: application/json'
  fi
}

uri() { jq -rn --arg v "$1" '$v | @uri'; }

# sn_find TABLE QUERY: the sys_id of the first match, or empty.
sn_find() {
  local status
  status="$(sn GET "$1?sysparm_fields=sys_id&sysparm_limit=1&sysparm_query=$(uri "$2")")"
  [ "$status" = 200 ] || die "GET $1 failed (status $status)"
  jq -r '.result[0].sys_id // empty' "$SN_WORK/resp"
}

# sn_note TABLE SYS_ID TEXT: one work note (PATCH work_notes; never a journal insert).
sn_note() {
  jq -n --arg t "$3" '{work_notes:$t}' > "$SN_WORK/note.json"
  local status; status="$(sn PATCH "$1/$2" "$SN_WORK/note.json")"
  [ "$status" = 200 ] || die "work note on $1 failed (status $status)"
}

# Resolves a plan line's refs against $SN_WORK/refs.json; prints the body.
sn_body() {
  jq -c --slurpfile r "$SN_WORK/refs.json" '.body + (.refs | with_entries(.value = ($r[0][.value] // null)) | with_entries(select(.value != null)))' <<<"$1"
}

sn_missing_refs() {
  jq -r --slurpfile r "$SN_WORK/refs.json" '.refs | to_entries[] | select($r[0][.value] == null) | "\(.key)=\(.value)"' <<<"$1"
}

# The references the seed cannot create: users and the relationship type.
sn_lookup_fixed() {
  echo '{}' > "$SN_WORK/refs.json"
  local u id
  for u in $(jq -r '[.[] | (.approvals // [])[] | .approver] + ["desk.caller"] | unique | .[]' "$DATA_DIR/changes.json"); do
    id="$(sn_find sys_user "user_name=$u")"
    if [ -n "$id" ]; then sn_ref "user:$u" "$id"; else warn "user $u not found on the instance; fields that name it stay empty"; fi
  done
  id="$(sn_find cmdb_rel_type "name=Depends on::Used by")"
  [ -n "$id" ] && sn_ref "reltype:Depends on::Used by" "$id" || warn "relationship type 'Depends on::Used by' not found"
}

# Writes $MANIFEST from the records so far; complete is true only at the end of a full run.
seed_manifest() {
  jq -s --arg tag "$TAG" --arg at "$SEEDED_AT" --argjson done "$1" '{tag:$tag, seeded_at:$at, complete:$done, records:.}' \
    "$SN_WORK/manifest.jsonl" > "$MANIFEST.tmp" && mv "$MANIFEST.tmp" "$MANIFEST"
}

sn_ref() {
  jq -c --arg k "$1" --arg v "$2" '. + {($k): $v}' "$SN_WORK/refs.json" > "$SN_WORK/refs.tmp"
  mv "$SN_WORK/refs.tmp" "$SN_WORK/refs.json"
}

seed_main() {
  if [ "${1:-}" = "--plan" ]; then sn_plan; return; fi
  [ ! -e "$MANIFEST" ] || die "$MANIFEST exists: the data set is already seeded, or a seed stopped part way (run itsm-cleanup.sh --yes first)"
  sn_init
  sn_lookup_fixed
  : > "$SN_WORK/manifest.jsonl"
  SEEDED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  seed_manifest false
  local line op table key body status id missing
  sn_plan > "$SN_WORK/plan.jsonl"
  while IFS= read -r line; do
    op="$(jq -r .op <<<"$line")"; table="$(jq -r .table <<<"$line")"; key="$(jq -r .key <<<"$line")"
    missing="$(sn_missing_refs "$line")"
    [ -z "$missing" ] || [ "$op" = link ] || warn "$key: unresolved $(echo $missing)"
    sn_body "$line" > "$SN_WORK/body.json"
    if [ "$op" = link ]; then
      id="$(jq -r --arg k "$key" '.[$k] // empty' "$SN_WORK/refs.json")"
      [ -n "$id" ] && [ "$(jq 'length' "$SN_WORK/body.json")" -gt 0 ] || continue
      status="$(sn PATCH "$table/$id" "$SN_WORK/body.json")"
      [ "$status" = 200 ] || die "$key: link failed (status $status)"
      jq -c --arg k "$key" --slurpfile b "$SN_WORK/body.json" \
        'if .key == $k then .seed += $b[0] else . end' "$SN_WORK/manifest.jsonl" > "$SN_WORK/m.tmp"
      mv "$SN_WORK/m.tmp" "$SN_WORK/manifest.jsonl"
      seed_manifest false
      continue
    fi
    status="$(sn POST "$table" "$SN_WORK/body.json")"
    [ "$status" = 201 ] || [ "$status" = 200 ] || die "$key: create on $table failed (status $status)"
    id="$(jq -r '.result.sys_id | if type == "object" then .value else . end' "$SN_WORK/resp")"
    sn_ref "$key" "$id"
    jq -c --arg t "$table" --arg k "$key" --arg id "$id" --argjson tagged "$(jq .tagged <<<"$line")" \
      --slurpfile b "$SN_WORK/body.json" '{table:$t, key:$k, sys_id:$id, tagged:$tagged, seed:$b[0]}' -n \
      >> "$SN_WORK/manifest.jsonl"
    seed_manifest false
    jq -r '.notes[]' <<<"$line" | while IFS= read -r note; do sn_note "$table" "$id" "$note"; done
  done < "$SN_WORK/plan.jsonl"
  seed_manifest true
  echo "seeded (manifest: $MANIFEST):"
  jq -r '.records | group_by(.table)[] | "  \(.[0].table): \(length)"' "$MANIFEST"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  seed_main "$@"
fi
