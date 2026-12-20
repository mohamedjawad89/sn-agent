#!/usr/bin/env bash
# Seed the desk data set (the same files the in-memory store reads) into a ServiceNow instance through the
# Table API (release R4, WP15). Bash, curl and jq only.
#
# Usage: scripts/itsm-seed.sh            create every record and write the manifest
#        scripts/itsm-seed.sh --plan     print the records it would create (no network, no credentials)
#        scripts/itsm-seed.sh --resume   continue a seed that stopped part way (manifest complete:false): the records
#                                        it made are found again by the sys_ids of the manifest (incidents and
#                                        changes not by number: an instance may number an insert itself) and taken
#                                        as they are, the rest is created. Not after itsm-cleanup.sh
#        scripts/itsm-seed.sh --admin-script   print a background script for an instance admin that sets the data
#                                        set's numbers and states on the manifest's records by sys_id (where the
#                                        instance ignores the number sent or its change model refuses the state);
#                                        offline; DRY = true at its top only prints
#        scripts/itsm-seed.sh --verify   read only: every manifest record holds the data set's number and state, and
#                                        each number is held by that record alone; prints differences, exit 0 if none
#        scripts/itsm-seed.sh --check    get a token, then read one row (limit 1) of every table the seed reads or
#                                        writes and print OK or the status and ServiceNow's reason per table; writes
#                                        nothing, needs no manifest. Exit 0 only if every table answers 200
#
# Every refused call prints the status and ServiceNow's own reason: error and error_description from the token
# endpoint, error.message and error.detail from the Table API. Never the token, a secret, a header or the body.
#
# Environment (never echoed; nothing here is written to the repository):
#   SN_URL                     instance base URL (https; SN_ALLOW_HTTP=true lifts that for the local mock only)
#   SN_AUTH                    oauth (default) or basic (the stated fallback)
#   SN_CLIENT_ID, SN_CLIENT_SECRET, SN_TOKEN_URL (default $SN_URL/oauth_token.do), SN_SCOPE (optional)
#   SN_USER, SN_PASSWORD       only with SN_AUTH=basic
#   ITSM_TAG                   correlation_id put on every incident and change (default DEMO-ITSM)
#   ITSM_RETIRED_TAG           correlation_id itsm-cleanup.sh gives the records it retires (default $ITSM_TAG-retired)
#   ITSM_DATA_DIR              data set directory (default: the packaged set in sn-common)
#   ITSM_MANIFEST              manifest path (default apps/mcp-servers/itsm/.manifest.json, git-ignored)
#   SN_MAP_FILE                optional JSON overriding the value maps (same sections as the store's SnMaps)
#   SN_KB_BASE                 optional sys_id of the demo knowledge base for the articles
#   SN_CHANGE_GROUP            assignment group of the changes, by name (default Change Management; none: no group).
#                              The change model wants one before Scheduled, so approving a change needs it. The seed
#                              sets it on all ten data-set changes, also on changes it reuses and on closed ones (a
#                              re-seed updates their assignment group). A group missing on the instance is a warning
#                              and the seed goes on without it, so a finished seed does not prove the group exists:
#                              --check does (it fails when the group is not found).
#   ITSM_OWNED                 list of every record a seed made or reused (default <manifest>.owned, git-ignored)
#   ITSM_ADOPT_ARTICLES=yes    recovery only: reuse the one article holding each data-set number even if the owned
#                              list does not name it (the owned list was lost: new clone or new machine). Set it only
#                              when you know those articles are the demo's.
#
# The manifest is written after every record (complete:false until the end), so a run that stops part way
# leaves a manifest of what it did create: itsm-cleanup.sh --yes retires it, then seed again.
# The owned list only grows (one "table sys_id" line per record, never rewritten), so a run that stops part way
# does not make the seed forget the records of earlier runs.
#
# Nothing is ever deleted (the integration user has no admin role), so the seed runs again over what an earlier
# run and itsm-cleanup.sh left behind, and keeps the demo numbers fixed (INC0010001 stays INC0010001):
#   incidents, changes  found by number and tagged ITSM_TAG or ITSM_RETIRED_TAG: PATCHed back to every seed value,
#                       tag included, and the fields a run may fill emptied; a number held by a record with any other
#                       tag stops the seed before it writes anything
#   approval rows       the rows of a reused change are reused in order (state and approver set again)
#   articles            found by number (in SN_KB_BASE when set): PATCHed back to the seed values (published)
#   CIs, relations      found by name, by parent, child and type: reused; a CI is PATCHed only where it differs
#   work notes          a reused record gets only the seeded notes it does not carry yet (the journal keeps notes)
# Order: CIs, relations, changes (and their approval rows), incidents, change parents, articles. One token is
# fetched per run and sent as "Authorization: Bearer"; it lives in a private temp file removed on exit.
# Incidents are written with impact and urgency (the instance derives priority) and a caller; changes with
# choice values. An incident whose seed state is resolved, closed or cancelled is created open, then updated to that
# state with its close fields (as a person would): instances may refuse an incident created directly in an end state. The users (approvers, the demo caller desk.caller) must already exist: the seed creates none.
# This file is also sourced by itsm-reset.sh and itsm-cleanup.sh for the shared functions.
set -euo pipefail
set +x

ITSM_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ITSM_MODULE="$ITSM_ROOT/apps/mcp-servers/itsm"
DATA_DIR="${ITSM_DATA_DIR:-$ITSM_MODULE/sn-common/src/main/resources/itsm-data}"
MANIFEST="${ITSM_MANIFEST:-$ITSM_MODULE/.manifest.json}"
OWNED="${ITSM_OWNED:-$MANIFEST.owned}"
TAG="${ITSM_TAG:-DEMO-ITSM}"

RETIRED_TAG="${ITSM_RETIRED_TAG:-$TAG-retired}"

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
  jq -n -c --argjson m "$maps" --arg tag "$TAG" --arg kb "${SN_KB_BASE:-}" --arg grp "$(change_group)" \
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
        refs:({cmdb_ci:("ci:" + .cmdb_ci)} + (if $grp == "" then {} else {assignment_group:"group:change"} end)),
        notes:[(.work_notes // [])[] | .text]},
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
      [ "$status" = 200 ] || die "token request refused (status $status)$(sn_reason "$SN_WORK/token.json")"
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

# sn_reason [FILE]: ServiceNow's reason for a refused call as " (reason: ...)", or nothing. Reads only the fields
# error and error_description (token endpoint) or error.message and error.detail (Table API) of FILE (default the last
# answer, $SN_WORK/resp): never the token, a header or the rest of the body. One line, at most 300 characters. The
# client secret, the password and the credential of the Authorization header (bearer token or basic value) are
# masked in the whole text first, and only then is it cut, so no part of one is printed.
sn_reason() {
  local f="${1:-$SN_WORK/resp}" r s
  [ -s "$f" ] || return 0
  r="$(jq -r '[if (.error | type) == "object" then .error.message, .error.detail else .error, .error_description end]
      | map(select(type == "string" and length > 0)) | join(": ")' "$f" 2>/dev/null | tr -d '\000-\037')" || r=""
  [ -n "$r" ] || return 0
  for s in "${SN_CLIENT_SECRET:-}" "${SN_PASSWORD:-}" "$(awk '{print $3}' "${SN_WORK:-/nonexistent}/auth" 2>/dev/null)"; do
    [ -z "$s" ] || r="${r//"$s"/***}"
  done
  printf ' (reason: %s)' "${r:0:300}"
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

# sn_rows TABLE QUERY FIELDS [LIMIT]: the matching rows as one JSON array (reference fields as plain sys_ids).
sn_rows() {
  local status
  status="$(sn GET "$1?sysparm_fields=$3&sysparm_limit=${4:-1}&sysparm_exclude_reference_link=true&sysparm_query=$(uri "$2")")"
  [ "$status" = 200 ] || die "GET $1 failed (status $status)$(sn_reason)"
  jq -c '[.result[] | map_values(if type == "object" then .value else . end)]' "$SN_WORK/resp"
}

# sn_find TABLE QUERY: the sys_id of the first match, or empty.
sn_find() {
  sn_rows "$1" "$2" sys_id | jq -r '.[0].sys_id // empty'
}

# sn_note TABLE SYS_ID TEXT: one work note (PATCH work_notes; never a journal insert).
sn_note() {
  jq -n --arg t "$3" '{work_notes:$t}' > "$SN_WORK/note.json"
  local status; status="$(sn PATCH "$1/$2" "$SN_WORK/note.json")"
  [ "$status" = 200 ] || die "work note on $1 failed (status $status)$(sn_reason)"
}

# Resolves a plan line's refs against $SN_WORK/refs.json; prints the body.
sn_body() {
  jq -c --slurpfile r "$SN_WORK/refs.json" '.body + (.refs | with_entries(.value = ($r[0][.value] // null)) | with_entries(select(.value != null)))' <<<"$1"
}

sn_missing_refs() {
  jq -r --slurpfile r "$SN_WORK/refs.json" '.refs | to_entries[] | select($r[0][.value] == null) | "\(.key)=\(.value)"' <<<"$1"
}

# change_group: the changes' assignment group name, empty for none (SN_CHANGE_GROUP, default Change Management).
change_group() {
  case "${SN_CHANGE_GROUP:-Change Management}" in none|NONE|None) echo "" ;; *) echo "${SN_CHANGE_GROUP:-Change Management}" ;; esac
}

# The references the seed cannot create: users, the relationship type and the changes' assignment group.
sn_lookup_fixed() {
  echo '{}' > "$SN_WORK/refs.json"
  local u id
  for u in $(jq -r '[.[] | (.approvals // [])[] | .approver] + ["desk.caller"] | unique | .[]' "$DATA_DIR/changes.json"); do
    id="$(sn_find sys_user "user_name=$u")"
    if [ -n "$id" ]; then sn_ref "user:$u" "$id"; else warn "user $u not found on the instance; fields that name it stay empty"; fi
  done
  id="$(sn_find cmdb_rel_type "name=Depends on::Used by")"
  [ -n "$id" ] && sn_ref "reltype:Depends on::Used by" "$id" || warn "relationship type 'Depends on::Used by' not found"
  local grp; grp="$(change_group)"
  if [ -n "$grp" ]; then
    id="$(sn_find sys_user_group "name=$grp")"
    [ -n "$id" ] && sn_ref "group:change" "$id" || warn "assignment group '$grp' not found; the changes get none (approval to Scheduled needs one)"
  fi
}

# Writes $MANIFEST from the records so far; complete is true only at the end of a full run. Under --resume every
# record of $MANIFEST.partial whose key this run has not reached yet is kept, so a resume that stops earlier than the
# run before it never drops a record the instance holds. The file is written whole to $MANIFEST.tmp and moved over
# $MANIFEST only then; a write that would list fewer records than $MANIFEST.partial stops the seed, the old file kept.
seed_manifest() {
  local old=/dev/null
  if $RESUME; then old="$MANIFEST.partial"; fi
  jq -s --arg tag "$TAG" --arg at "$SEEDED_AT" --argjson done "$1" --slurpfile old "$old" \
    '. as $new | [$new[].key] as $k | {tag:$tag, seeded_at:$at, complete:$done,
      records:($new + [($old[0].records // [])[] | select(.key as $x | $k | index($x) | not)])}' \
    "$SN_WORK/manifest.jsonl" > "$MANIFEST.tmp" || die "the manifest could not be written ($MANIFEST kept as it was)"
  if $RESUME && [ "$(jq '.records | length' "$MANIFEST.tmp")" -lt "$(jq '.records | length' "$MANIFEST.partial")" ]; then
    die "the manifest would lose records of $MANIFEST.partial ($MANIFEST kept as it was)"
  fi
  mv "$MANIFEST.tmp" "$MANIFEST"
}

sn_ref() {
  jq -c --arg k "$1" --arg v "$2" '. + {($k): $v}' "$SN_WORK/refs.json" > "$SN_WORK/refs.tmp"
  mv "$SN_WORK/refs.tmp" "$SN_WORK/refs.json"
}

# seed_existing: the record a create line can reuse, as {sys_id, ...}, or nothing. Approval rows are looked up
# by seed_main from the rows of their change.
seed_existing() {
  local line="$1" table key q
  table="$(jq -r .table <<<"$line")"; key="$(jq -r .key <<<"$line")"
  case "$table" in
    incident|change_request)
      jq -c --arg k "$key" '.[$k] // empty' "$SN_WORK/existing.json" ;;
    kb_knowledge)   # found by seed_precheck, and only if a previous run of ours made it
      jq -c --arg k "$key" '.[$k] // empty' "$SN_WORK/existing.json" ;;
    cmdb_rel_ci)
      jq -e 'has("parent") and has("child") and has("type")' "$SN_WORK/body.json" >/dev/null || return 0
      q="$(jq -r '"parent=\(.parent)^child=\(.child)^type=\(.type)"' "$SN_WORK/body.json")"
      sn_rows cmdb_rel_ci "$q" sys_id | jq -c '.[0] // empty' ;;
    cmdb_ci*)
      sn_rows "$table" "name=$(jq -r .body.name <<<"$line")^ORDERBYsys_created_on" \
        "sys_id,$(jq -r '.body | keys | join(",")' <<<"$line")" | jq -c '.[0] // empty' ;;
  esac
}

# Before anything is written: every incident and change number of the data set that is already on the instance
# must be a demo record (tagged ITSM_TAG or ITSM_RETIRED_TAG); those are reused. A knowledge article has no tag:
# one already holding a data-set number is reused only if an earlier run made it: the cleaned manifest lists its sys_id
# (ours) or the owned list names it; any other stops the seed. Under --resume, an article whose create this seed sent
# but whose answer it never recorded (the owned list notes "kb_knowledge-sent <number>" before each create) is taken
# too, if it is the only article with that number. Writes $SN_WORK/existing.json.
seed_precheck() {
  local line key table number rows tag q ours='[]' sent='[]' clash=""
  echo '{}' > "$SN_WORK/existing.json"
  [ ! -e "$MANIFEST" ] || ours="$(jq -c '[.records[]? | select(.table == "kb_knowledge") | .sys_id]' "$MANIFEST")"
  [ ! -e "$OWNED" ] || ours="$(awk '$1 == "kb_knowledge" {print $2}' "$OWNED" | jq -R . | jq -s -c --argjson o "$ours" '$o + .')"
  if $RESUME && [ -e "$OWNED" ]; then sent="$(awk '$1 == "kb_knowledge-sent" {print $2}' "$OWNED" | jq -R . | jq -s -c .)"; fi
  while IFS= read -r line; do
    key="$(jq -r .key <<<"$line")"; number="$(jq -r .body.number <<<"$line")"
    q="number=$number"; [ -z "${SN_KB_BASE:-}" ] || q="$q^kb_knowledge_base=$SN_KB_BASE"
    rows="$(sn_rows kb_knowledge "$q" sys_id 2)"
    [ "$(jq length <<<"$rows")" -gt 0 ] || continue
    if [ "$(jq length <<<"$rows")" -eq 1 ] && { [ "${ITSM_ADOPT_ARTICLES:-}" = yes ] \
         || jq -e --argjson o "$ours" '.[0].sys_id as $id | $o | index($id)' <<<"$rows" >/dev/null \
         || jq -e --argjson s "$sent" --arg n "$number" '$s | index($n)' -n >/dev/null; }; then
      jq -c --arg k "$key" --argjson r "$rows" '. + {($k): $r[0]}' "$SN_WORK/existing.json" > "$SN_WORK/e.tmp"
      mv "$SN_WORK/e.tmp" "$SN_WORK/existing.json"
    else
      clash="$clash $number(article not made by this seed$(jq -e --argjson s "$sent" --arg n "$number" '$s | index($n)' -n >/dev/null \
        && echo ': more than one with this number' || true))"
    fi
  done < <(jq -c 'select(.op == "create" and .table == "kb_knowledge")' "$SN_WORK/plan.jsonl")
  # --resume: an incident or change .partial records is found by its sys_id, not by number (an instance may give an
  # insert its own number, so a number can point at another demo record); one .partial lacks is looked up by number,
  # and a record found so is taken only if .partial names it under no other key. A recorded record
  # is taken even without the tag (the manifest proves it is ours; --admin-script sets the tag); one the instance no
  # longer has is created again.
  if $RESUME; then
    local id status
    while IFS=$'\t' read -r key table id; do
      status="$(sn GET "$table/$id?sysparm_fields=sys_id,correlation_id")"
      case "$status" in
        200)
          tag="$(jq -r '.result.correlation_id // ""' "$SN_WORK/resp")"
          [ "$tag" = "$TAG" ] || warn "$key: $table $id (from the manifest) is not tagged $TAG (tag: '${tag}'): taken by its sys_id"
          jq -c --arg k "$key" --arg id "$id" --arg t "$tag" '. + {($k): {sys_id:$id, correlation_id:$t}}' \
            "$SN_WORK/existing.json" > "$SN_WORK/e.tmp"
          mv "$SN_WORK/e.tmp" "$SN_WORK/existing.json" ;;
        404) warn "$key: $table $id (from the manifest) is not on the instance: it is created again" ;;
        *) die "$key: read of $table $id failed (status $status)$(sn_reason)" ;;
      esac
    done < <(jq -r '.records[] | select(.table == "incident" or .table == "change_request") | [.key, .table, .sys_id] | @tsv' \
      "$MANIFEST.partial")
  fi
  while IFS= read -r line; do
    key="$(jq -r .key <<<"$line")"; table="$(jq -r .table <<<"$line")"; number="$(jq -r .body.number <<<"$line")"
    if $RESUME && jq -e --arg k "$key" 'has($k)' "$SN_WORK/existing.json" >/dev/null; then continue; fi
    rows="$(sn_rows "$table" "number=$number" sys_id,correlation_id 2)"
    [ "$(jq length <<<"$rows")" -gt 0 ] || continue
    [ "$(jq length <<<"$rows")" -eq 1 ] || { clash="$clash $number(more than one record)"; continue; }
    # --resume: a record the manifest names under another key is not this one (its number came from the instance)
    if $RESUME && jq -e --arg i "$(jq -r '.[0].sys_id' <<<"$rows")" --slurpfile p "$MANIFEST.partial" \
        '$p[0].records | any(.sys_id == $i)' -n >/dev/null; then continue; fi
    tag="$(jq -r '.[0].correlation_id' <<<"$rows")"
    if [ "$tag" = "$TAG" ] || [ "$tag" = "$RETIRED_TAG" ]; then
      jq -c --arg k "$key" --argjson r "$rows" '. + {($k): $r[0]}' "$SN_WORK/existing.json" > "$SN_WORK/e.tmp"
      mv "$SN_WORK/e.tmp" "$SN_WORK/existing.json"
    else
      clash="$clash $number"
    fi
  done < <(jq -c 'select(.op == "create" and .tagged)' "$SN_WORK/plan.jsonl")
  [ -z "$clash" ] || die "these numbers are held by records this seed may not reuse (incidents and changes: not tagged $TAG or $RETIRED_TAG; articles: not made by this seed, see ITSM_ADOPT_ARTICLES in the header if the owned list was lost); nothing was written:$clash"
}

# seed_notes TABLE SYS_ID REUSED LINE: the line's work notes; on a reused record only those it lacks.
seed_notes() {
  local have='[]' status note
  if [ "$3" = true ]; then
    status="$(sn GET "sys_journal_field?sysparm_fields=value&sysparm_limit=1000&sysparm_query=$(uri "element_id=$2^element=work_notes")")"
    if [ "$status" = 200 ]; then
      have="$(jq -c '[.result[].value]' "$SN_WORK/resp")"
    else
      warn "$(jq -r .key <<<"$4"): the journal is not readable (status $status)$(sn_reason); its seeded notes are not added again"
      return 0
    fi
  fi
  jq -r --argjson have "$have" '.notes[] | select(. as $n | $have | index($n) | not)' <<<"$4" \
    | while IFS= read -r note; do sn_note "$1" "$2" "$note"; done
}

# seed_check: one read (limit 1) per table the seed reads or writes; OK or the status and reason; writes nothing.
# OK only for status 200 with a JSON body whose result is a list (a sign-in or sleep page answers 200 in HTML).
seed_check() {
  local t status bad=0 classes grp group_table="" groups_ok=0
  classes="$(jq -r '.[].sys_class_name' "$DATA_DIR/services.json" | sort -u)" && [ -n "$classes" ] \
    || die "cannot read the CI classes from $DATA_DIR/services.json"
  grp="$(change_group)"
  [ -z "$grp" ] || group_table=sys_user_group
  sn_init
  for t in sys_user cmdb_rel_type $classes cmdb_rel_ci change_request sysapproval_approver incident \
      sys_journal_field kb_knowledge $group_table; do
    rm -f "$SN_WORK/resp"   # no reason left over from the previous table
    status="$(sn GET "$t?sysparm_fields=sys_id&sysparm_limit=1")" || status=000
    if [ "$status" = 200 ] && jq -e '.result | type == "array"' "$SN_WORK/resp" >/dev/null 2>&1; then
      printf '  %-22s OK\n' "$t"
      [ "$t" != sys_user_group ] || groups_ok=1
    elif [ "$status" = 200 ]; then printf '  %-22s status 200 but not a Table API answer (no JSON result list)\n' "$t"; bad=1
    else printf '  %-22s status %s%s\n' "$t" "$status" "$(sn_reason)"; bad=1; fi
  done
  if [ $groups_ok = 1 ]; then
    if [ -n "$(sn_find sys_user_group "name=$grp")" ]; then printf '  %-22s found (%s)\n' "change group" "$grp"
    else printf '  %-22s not found (%s): approving a change to Scheduled needs it\n' "change group" "$grp"; bad=1; fi
  fi
  [ $bad = 0 ] && echo "check: every table readable" || { echo "check: some tables refused or the change group is missing (above)"; return 1; }
}

# inc_end_state: the seed state in $SN_WORK/body.json is resolved, closed or cancelled
inc_end_state() {
  jq -e --argjson m "$(sn_maps)" \
    '.state as $s | [$m.incident_state.resolved, $m.incident_state.closed, $m.incident_state.cancelled] | index($s)' \
    "$SN_WORK/body.json" >/dev/null
}

# seed_expected: per manifest record of an incident, change, article or approval row, the fields an admin script
# sets and --verify checks (from the record's seed values), and the guard it must match before anything is set.
seed_expected() {
  jq -c --arg tag "$TAG" '.records[]
    | select(.table == "incident" or .table == "change_request" or .table == "kb_knowledge" or .table == "sysapproval_approver")
    | {table, key, sys_id,
       fields: (if .table == "incident" then
                  {number: .seed.number, state: .seed.state, incident_state: .seed.state, correlation_id: $tag}
                  + (.seed | {close_code, close_notes} | with_entries(select(.value != null and .value != "")))
                elif .table == "change_request" then
                  {number: .seed.number, state: .seed.state, approval: .seed.approval, type: .seed.type, correlation_id: $tag}
                  + (.seed | {parent} | with_entries(select(.value != null and .value != "")))
                elif .table == "kb_knowledge" then {number: .seed.number}
                else {state: .seed.state} end),
       guard: (if .table == "kb_knowledge" then (.seed | {kb_knowledge_base} | with_entries(select(.value != null and .value != "")))
               elif .table == "sysapproval_approver" then {sysapproval: .seed.sysapproval}
               else {} end)}' "$MANIFEST"
}

# --admin-script: prints a background script (System Definition > Scripts - Background, run by an admin) that sets
# the data set's numbers and states on the manifest's records by sys_id, past the change model and the number
# counter (setWorkflow(false), autoSysFields(false)). Offline: reads only the manifest. DRY is true at the top: it
# only prints the plan. It changes nothing if any record is missing, an incident or change is untagged (unless listed
# in ALSO_UNTAGGED), an article is outside its knowledge base (checked only when the seed had SN_KB_BASE), a row is
# outside its change, or a target number is held by a record outside the manifest. Numbers move in two phases, so
# chains and swaps among the demo records cannot collide: first every record whose number changes takes a temporary
# number (DEMOTMP-<its target>), then every record gets its final fields. Each update() is checked and the record
# read back; the first failure stops the script, which prints what was done and not done. A re-run finishes it.
seed_admin_script() {
  [ -e "$MANIFEST" ] || die "no manifest at $MANIFEST"
  local data max
  data="$(seed_expected | jq -s -c .)"
  max="$(jq -c '[.[] | select(.fields.number) | {t: .table, n: (.fields.number | sub("^[A-Z]+"; "") | tonumber)}]
    | group_by(.t) | map({(.[0].t): (map(.n) | max)}) | add // {}' <<<"$data")"
  cat <<EOF
// Demo data: numbers and states of the demo records, set by sys_id. Generated offline by
// scripts/itsm-seed.sh --admin-script from the seed manifest ($(jq -r '"\(.records | length) records, complete: \(.complete)"' "$MANIFEST")).
// Run in System Definition > Scripts - Background. First with DRY = true: it only prints what it would change.
var DRY = true;
// true: raise each number counter above the highest demo number, so a record made later does not get a demo number
var BUMP_COUNTERS = false;
// sys_ids of manifest records without the demo tag that you checked are the seed's (the dry run lists them)
var ALSO_UNTAGGED = [];
var TAG = $(jq -n --arg t "$TAG" '$t');
var MAX = $max;
var DATA = $data;
var TMP = 'DEMOTMP-';
EOF
  cat <<'EOF'
(function () {
  var ids = {}, problems = [], i, d, gr, q, k, f, diff, changed = 0, moved = 0, c, cur, seen, why, moves = [], sets = [];
  for (i = 0; i < DATA.length; i++) { ids[DATA[i].table + ':' + DATA[i].sys_id] = true; }
  for (i = 0; i < DATA.length; i++) {
    d = DATA[i];
    gr = new GlideRecord(d.table);
    if (!gr.get(d.sys_id)) { problems.push(d.key + ': ' + d.table + ' ' + d.sys_id + ' not found'); continue; }
    if ((d.table == 'incident' || d.table == 'change_request') && gr.getValue('correlation_id') != TAG
        && ALSO_UNTAGGED.indexOf(d.sys_id) < 0) {
      problems.push(d.key + ': ' + d.table + ' ' + d.sys_id + ' (number ' + gr.getValue('number') + ') is not tagged ' + TAG
        + ' (tag: ' + gr.getValue('correlation_id') + '); if it is the seed\'s, add its sys_id to ALSO_UNTAGGED');
    }
    for (k in d.guard) {
      if (gr.getValue(k) != d.guard[k]) { problems.push(d.key + ': ' + k + ' is ' + gr.getValue(k) + ', expected ' + d.guard[k]); }
    }
    if (d.fields.number) {
      q = new GlideRecord(d.table);
      q.addQuery('number', d.fields.number);
      q.query();
      while (q.next()) {
        if (!ids[d.table + ':' + q.getUniqueValue()]) {
          problems.push(d.key + ': number ' + d.fields.number + ' is held by ' + d.table + ' ' + q.getUniqueValue() + ', not a demo record');
        }
      }
    }
  }
  // two records of one table may not share a target number; a temporary number held outside the manifest stops too
  seen = {};
  for (i = 0; i < DATA.length; i++) {
    d = DATA[i];
    if (!d.fields.number) { continue; }
    k = d.table + ':' + d.fields.number;
    if (seen[k]) { problems.push(d.key + ': target number ' + d.fields.number + ' is also the target of ' + seen[k]); }
    seen[k] = d.key;
    q = new GlideRecord(d.table);
    q.addQuery('number', TMP + d.fields.number);
    q.query();
    while (q.next()) {
      if (!ids[d.table + ':' + q.getUniqueValue()]) {
        problems.push(d.key + ': temporary number ' + TMP + d.fields.number + ' is held by ' + d.table + ' ' + q.getUniqueValue() + ', not a demo record');
      }
    }
  }
  if (problems.length) {
    gs.print('NOTHING CHANGED: ' + problems.length + ' problem(s)');
    for (i = 0; i < problems.length; i++) { gs.print('  ' + problems[i]); }
    return;
  }
  // the plan: phase 1 moves, phase 2 sets (the same plan is printed with DRY)
  for (i = 0; i < DATA.length; i++) {
    d = DATA[i];
    gr = new GlideRecord(d.table);
    gr.get(d.sys_id);
    diff = [];
    for (f in d.fields) {
      if (String(gr.getValue(f) || '') != String(d.fields[f])) { diff.push(f + ': ' + gr.getValue(f) + ' -> ' + d.fields[f]); }
    }
    if (!diff.length) { continue; }
    cur = String(gr.getValue('number') || '');
    if (d.fields.number && cur != d.fields.number && cur != TMP + d.fields.number) { moves.push({d: d, from: cur}); }
    sets.push({d: d, diff: diff});
  }
  function write(d, vals) {
    var g = new GlideRecord(d.table), x, back;
    if (!g.get(d.sys_id)) { return 'not found'; }
    g.setWorkflow(false);
    g.autoSysFields(false);
    for (x in vals) { g.setValue(x, vals[x]); }
    if (!g.update()) { return 'update() refused'; }
    back = new GlideRecord(d.table);
    back.get(d.sys_id);
    for (x in vals) {
      if (String(back.getValue(x) || '') != String(vals[x])) { return x + ' is ' + back.getValue(x) + ' after the update, not ' + vals[x]; }
    }
    return '';
  }
  function stop(what, d, why) {
    var j, left = [];
    gs.print('STOPPED in ' + what + ' at ' + d.key + ' (' + d.table + ' ' + d.sys_id + '): ' + why);
    gs.print('so far: ' + moved + ' of ' + moves.length + ' number move(s), ' + changed + ' of ' + sets.length + ' record(s) set');
    for (j = changed; j < sets.length; j++) { left.push(sets[j].d.key); }
    gs.print('not done: ' + left.join(' '));
    gs.print('Nothing is lost: run the same script again (DRY first); it continues from here.');
  }
  for (i = 0; i < moves.length; i++) {
    d = moves[i].d;
    gs.print((DRY ? 'would move ' : 'move ') + d.key + ' (' + d.table + ' ' + d.sys_id + '): number ' + moves[i].from + ' -> ' + TMP + d.fields.number);
    if (!DRY) {
      why = write(d, {number: TMP + d.fields.number});
      if (why) { stop('phase 1 (temporary numbers)', d, why); return; }
      moved++;
    }
  }
  for (i = 0; i < sets.length; i++) {
    d = sets[i].d;
    gs.print((DRY ? 'would set ' : 'set ') + d.key + ' (' + d.table + ' ' + d.sys_id + '): ' + sets[i].diff.join(', '));
    if (!DRY) {
      why = write(d, d.fields);
      if (why) { stop('phase 2 (final fields)', d, why); return; }
      changed++;
    }
  }
  for (k in MAX) {
    c = new GlideRecord('sys_number_counter');
    c.addQuery('table', k);
    c.query();
    if (!c.next()) { gs.print('number counter ' + k + ': not found'); continue; }
    cur = parseInt(c.getValue('number'), 10);
    gs.print('number counter ' + k + ': ' + cur + (cur <= MAX[k] ? ' (not above the highest demo number ' + MAX[k]
      + ': a new record may get a demo number; BUMP_COUNTERS = true raises it)' : ''));
    if (BUMP_COUNTERS && !DRY && cur <= MAX[k]) {
      c.setValue('number', MAX[k] + 100);
      if (!c.update()) { gs.print('  number counter ' + k + ': update() refused, left as it was'); continue; }
      gs.print('  raised to ' + (MAX[k] + 100));
    }
  }
  gs.print(DRY ? 'DRY RUN, nothing changed: ' + sets.length + ' of ' + DATA.length + ' record(s) to change, '
    + moves.length + ' number move(s) first' : 'done: ' + changed + ' of ' + DATA.length + ' record(s) changed, '
    + moved + ' number move(s) first');
})();
EOF
}

# --verify: read only. Each manifest record holds the data set's fields (as seed_expected), and each data-set number
# is held by that record alone. Prints the differences; exit 0 only when there are none.
seed_verify() {
  [ -e "$MANIFEST" ] || die "no manifest at $MANIFEST"
  sn_init
  local line table key id fields status bad=0 n=0 got
  while IFS= read -r line; do
    table="$(jq -r .table <<<"$line")"; key="$(jq -r .key <<<"$line")"; id="$(jq -r .sys_id <<<"$line")"
    fields="$(jq -r '[(.fields, .guard) | keys[]] | unique | join(",")' <<<"$line")"
    n=$((n + 1))
    status="$(sn GET "$table/$id?sysparm_fields=$fields&sysparm_exclude_reference_link=true")"
    if [ "$status" != 200 ]; then echo "DIFF $key: $table $id: read status $status$(sn_reason)"; bad=$((bad + 1)); continue; fi
    got="$(jq -c '.result | map_values(if type == "object" then .value else . end)' "$SN_WORK/resp")"
    jq -r --arg k "$key" --argjson g "$got" '(.fields + .guard) | to_entries[] | select(($g[.key] // "") != .value)
      | "DIFF \($k): \(.key) is \"\($g[.key] // "")\", expected \"\(.value)\""' <<<"$line" | grep . && bad=$((bad + 1))
    if jq -e '.fields.number' <<<"$line" >/dev/null; then
      got="$(sn_rows "$table" "number=$(jq -r .fields.number <<<"$line")" sys_id 5)"
      [ "$(jq -c '[.[].sys_id]' <<<"$got")" = "$(jq -nc --arg i "$id" '[$i]')" ] \
        || { echo "DIFF $key: number $(jq -r .fields.number <<<"$line") is held by $(jq -c '[.[].sys_id]' <<<"$got"), expected only $id"; bad=$((bad + 1)); }
    fi
  done < <(seed_expected)
  [ "$(jq -r .complete "$MANIFEST")" = true ] || { echo "DIFF the manifest says complete:false (run --resume first)"; bad=$((bad + 1)); }
  if [ "$bad" -eq 0 ]; then echo "VERIFIED: $n records hold the data set's numbers and states"; else echo "NOT VERIFIED: $bad difference(s) in $n records"; return 1; fi
}

RESUME=false
seed_main() {
  case "$#:${1:-}" in
    0:|1:--plan|1:--check|1:--resume|1:--admin-script|1:--verify) ;;
    *) echo "usage: $0 [--plan|--check|--resume|--admin-script|--verify]" >&2; exit 2 ;;
  esac
  if [ "${1:-}" = "--admin-script" ]; then seed_admin_script; return; fi
  if [ "${1:-}" = "--verify" ]; then seed_verify; return; fi
  if [ "${1:-}" = "--plan" ]; then sn_plan; return; fi
  if [ "${1:-}" = "--check" ]; then seed_check; return; fi
  if [ "${1:-}" = "--resume" ]; then
    [ -e "$MANIFEST" ] && [ "$(jq -r '.complete' "$MANIFEST")" = false ] && [ -z "$(jq -r '.state // empty' "$MANIFEST")" ] \
      || die "--resume continues a seed that stopped part way: $MANIFEST must exist with complete:false and no cleanup state"
    # .partial is the manifest plus any record an earlier .partial holds that the manifest lacks (a manifest written
    # before this rule could have lost some); it is replaced whole, never by fewer records
    if [ -e "$MANIFEST.partial" ]; then
      jq -s '.[0] as $m | [$m.records[].key] as $k
        | $m + {records: ($m.records + [(.[1].records // [])[] | select(.key as $x | $k | index($x) | not)])}' \
        "$MANIFEST" "$MANIFEST.partial" > "$MANIFEST.partial.tmp" \
        || die "$MANIFEST.partial could not be merged (kept as it was): if jq cannot read it, it was changed outside this script; keep a copy (mv $MANIFEST.partial $MANIFEST.partial.bad) and run --resume again, which then starts from $MANIFEST alone"
    else
      cp "$MANIFEST" "$MANIFEST.partial.tmp"
    fi
    mv "$MANIFEST.partial.tmp" "$MANIFEST.partial"; RESUME=true
    echo "resuming over the part-way seed (its manifest kept as $MANIFEST.partial)"
  elif [ -e "$MANIFEST" ] && [ "$(jq -r '.state // empty' "$MANIFEST")" != cleaned ]; then
    die "$MANIFEST exists: the data set is already seeded, or a seed stopped part way (--resume continues it; itsm-cleanup.sh --yes retires it)"
  else
    # a .partial left from an earlier, retired seed belongs to no run of this one
    rm -f "$MANIFEST.partial"
  fi
  sn_init
  sn_lookup_fixed
  sn_plan > "$SN_WORK/plan.jsonl"
  seed_precheck
  : > "$SN_WORK/manifest.jsonl"
  SEEDED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  seed_manifest false
  local line op table key body status id missing found reused chg n cur inpartial endstate=false
  while IFS= read -r line; do
    op="$(jq -r .op <<<"$line")"; table="$(jq -r .table <<<"$line")"; key="$(jq -r .key <<<"$line")"
    missing="$(sn_missing_refs "$line")"
    [ -z "$missing" ] || [ "$op" = link ] || warn "$key: unresolved $(echo $missing)"
    sn_body "$line" > "$SN_WORK/body.json"
    if [ "$op" = link ]; then
      id="$(jq -r --arg k "$key" '.[$k] // empty' "$SN_WORK/refs.json")"
      [ -n "$id" ] && [ "$(jq 'length' "$SN_WORK/body.json")" -gt 0 ] || continue
      status="$(sn PATCH "$table/$id" "$SN_WORK/body.json")"
      [ "$status" = 200 ] || die "$key: link failed (status $status)$(sn_reason)"
      jq -c --arg k "$key" --slurpfile b "$SN_WORK/body.json" \
        'if .key == $k then .seed += $b[0] else . end' "$SN_WORK/manifest.jsonl" > "$SN_WORK/m.tmp"
      mv "$SN_WORK/m.tmp" "$SN_WORK/manifest.jsonl"
      seed_manifest false
      continue
    fi
    if [ "$table" = sysapproval_approver ]; then
      # appr:<change>:<n> takes the n-th row (oldest first) of a reused change, if there is one. Under --resume only
      # the row .partial records for this key is taken: a row the instance added is not overwritten (and is
      # cancelled by seed_approvals_left), and a row made but not recorded is replaced by a new one.
      chg="chg:$(cut -d: -f2 <<<"$key")"; n="$(cut -d: -f3 <<<"$key")"
      if $RESUME; then
        found="$(jq -c --arg c "$chg" --slurpfile p "$MANIFEST.partial" --arg k "$key" \
          '[$p[0].records[] | select(.key == $k) | .sys_id] as $ids | first(.[$c][]? | select(.sys_id as $i | $ids | index($i))) // empty' \
          "$SN_WORK/approvals.json" 2>/dev/null || true)"
      else
        found="$(jq -c --arg c "$chg" --argjson n "$n" '.[$c][$n] // empty' "$SN_WORK/approvals.json" 2>/dev/null || true)"
      fi
    else
      found="$(seed_existing "$line")"
    fi
    endstate=false
    if [ -n "$found" ]; then
      reused=true; id="$(jq -r .sys_id <<<"$found")"
      case "$table" in
        # every field a run may fill is emptied, then the seed values go back (the tag included)
        incident) jq -c '{close_code:"", close_notes:"", rfc:""} + . | del(.number)' "$SN_WORK/body.json" > "$SN_WORK/patch.json" ;;
        change_request) jq -c '{backout_plan:"", parent:""} + . | del(.number)' "$SN_WORK/body.json" > "$SN_WORK/patch.json" ;;
        kb_knowledge) jq -c 'del(.number)' "$SN_WORK/body.json" > "$SN_WORK/patch.json" ;;
        sysapproval_approver) cp "$SN_WORK/body.json" "$SN_WORK/patch.json" ;;
        # a CI is written only where it differs; a relation never
        cmdb_ci*) jq -c --argjson cur "$found" 'with_entries(select(.value != ($cur[.key] // "")))' \
            "$SN_WORK/body.json" > "$SN_WORK/patch.json" ;;
        *) echo '{}' > "$SN_WORK/patch.json" ;;
      esac
      case "$table" in cmdb_ci*)
        # a CI no seed of ours made is referenced as it is, never changed
        if [ "$(jq length "$SN_WORK/patch.json")" -gt 0 ] && ! grep -qx "$table $id" "$OWNED" 2>/dev/null; then
          echo "WARN $key: CI $id (found by name) was not made by this seed: used as it is, not changed ($(jq -c 'keys' "$SN_WORK/patch.json") differ)" >&2
          echo '{}' > "$SN_WORK/patch.json"
        fi ;;
      esac
      # --resume: a record the part-way run made already holds the seed values and is not updated again (an update
      # of a closed record may be refused); an incident it left open on the way to an end state is brought there
      inpartial=false
      if $RESUME && jq -e --arg k "$key" --arg id "$id" 'any(.records[]; .key == $k and .sys_id == $id)' \
          "$MANIFEST.partial" >/dev/null; then
        inpartial=true; echo '{}' > "$SN_WORK/patch.json"
      fi
      if [ "$table" = incident ] && inc_end_state; then
        status="$(sn GET "incident/$id?sysparm_fields=state")"
        [ "$status" = 200 ] || die "$key: read of incident $id failed (status $status)$(sn_reason)"
        cur="$(jq -r .result.state "$SN_WORK/resp")"
        if $inpartial; then
          [ "$cur" = "$(jq -r .state "$SN_WORK/body.json")" ] || endstate=true
        elif ! jq -e --argjson m "$(sn_maps)" --arg s "$cur" \
            '[$m.incident_state.resolved, $m.incident_state.closed, $m.incident_state.cancelled] | index($s)' -n >/dev/null; then
          # an open incident (one made but not recorded, say) is updated open, then resolved or closed in two steps
          jq -c 'del(.state, .close_code, .close_notes)' "$SN_WORK/patch.json" > "$SN_WORK/p.tmp"
          mv "$SN_WORK/p.tmp" "$SN_WORK/patch.json"; endstate=true
        fi
      fi
      if [ "$(jq length "$SN_WORK/patch.json")" -gt 0 ]; then
        status="$(sn PATCH "$table/$id" "$SN_WORK/patch.json")"
        [ "$status" = 200 ] || die "$key: reuse of $table $id failed (status $status)$(sn_reason)"
      fi
    else
      reused=false
      # an incident in an end state is created open; seed_end_state sets the state once it is in the manifest
      if [ "$table" = incident ] && inc_end_state; then
        endstate=true
        jq -c 'del(.state, .close_code, .close_notes)' "$SN_WORK/body.json" > "$SN_WORK/open.json"
        status="$(sn POST "$table" "$SN_WORK/open.json")"
      else
        # an article is noted as sent before its create, so a resume can take it if the answer is lost
        if [ "$table" = kb_knowledge ]; then
          grep -qx "kb_knowledge-sent $(jq -r .number "$SN_WORK/body.json")" "$OWNED" 2>/dev/null \
            || echo "kb_knowledge-sent $(jq -r .number "$SN_WORK/body.json")" >> "$OWNED"
        fi
        status="$(sn POST "$table" "$SN_WORK/body.json")"
      fi
      [ "$status" = 201 ] || [ "$status" = 200 ] || die "$key: create on $table failed (status $status)$(sn_reason)"
      id="$(jq -r '.result.sys_id | if type == "object" then .value else . end' "$SN_WORK/resp")"
    fi
    if [ "$table" = change_request ]; then
      # the approval rows a reused change already has, oldest first
      if $reused; then
        sn_rows sysapproval_approver "sysapproval=$id^ORDERBYsys_created_on" sys_id 1000 > "$SN_WORK/appr.rows"
      else
        echo '[]' > "$SN_WORK/appr.rows"
      fi
      [ -f "$SN_WORK/approvals.json" ] || echo '{}' > "$SN_WORK/approvals.json"
      jq -c --arg k "$key" --slurpfile r "$SN_WORK/appr.rows" '. + {($k): $r[0]}' "$SN_WORK/approvals.json" > "$SN_WORK/a.tmp"
      mv "$SN_WORK/a.tmp" "$SN_WORK/approvals.json"
    fi
    sn_ref "$key" "$id"
    # owned: what this seed created, and the reused records it verified (tag, owned list, adoption). A CI or a
    # relation found by name is not proof of ownership, so reuse never adds one.
    case "$reused:$table" in true:cmdb_*) ;; *) grep -qx "$table $id" "$OWNED" 2>/dev/null || echo "$table $id" >> "$OWNED" ;; esac
    jq -c --arg t "$table" --arg k "$key" --arg id "$id" --argjson tagged "$(jq .tagged <<<"$line")" \
      --argjson reused "$reused" --slurpfile b "$SN_WORK/body.json" \
      '{table:$t, key:$k, sys_id:$id, tagged:$tagged, reused:$reused, seed:$b[0]}' -n >> "$SN_WORK/manifest.jsonl"
    seed_manifest false
    if $endstate; then seed_end_state "$key" "$id"; fi
    seed_notes "$table" "$id" "$reused" "$line"
  done < "$SN_WORK/plan.jsonl"
  seed_approvals_left
  seed_manifest true
  echo "seeded (manifest: $MANIFEST):"
  jq -r '.records | group_by(.table)[] | "  \(.[0].table): \(length) (\(map(select(.reused)) | length) reused)"' "$MANIFEST"
}

# seed_end_state KEY SYS_ID: an incident created open is brought to its seed state from $SN_WORK/body.json: resolved
# with its close fields, then closed if the seed says closed; cancelled directly. A refusal stops the seed with the
# reason; the incident is already in the manifest, so --resume or itsm-cleanup.sh finds it.
seed_end_state() {
  local m state res clo status
  m="$(sn_maps)"; state="$(jq -r .state "$SN_WORK/body.json")"
  res="$(jq -r .incident_state.resolved <<<"$m")"; clo="$(jq -r .incident_state.closed <<<"$m")"
  if [ "$state" = "$res" ] || [ "$state" = "$clo" ]; then
    jq -c --arg s "$res" '{state:$s} + ({close_code, close_notes} | with_entries(select(.value != null)))' \
      "$SN_WORK/body.json" > "$SN_WORK/end.json"
    status="$(sn PATCH "incident/$2" "$SN_WORK/end.json")"
    [ "$status" = 200 ] || die "$1: created open, resolving it failed (status $status)$(sn_reason)"
  fi
  if [ "$state" != "$res" ]; then
    jq -c --arg s "$state" '{state:$s}' -n > "$SN_WORK/end.json"
    status="$(sn PATCH "incident/$2" "$SN_WORK/end.json")"
    [ "$status" = 200 ] || die "$1: setting state $state failed (status $status)$(sn_reason)"
  fi
}

# Rows a reused change has beyond the seeded ones (added during an earlier run) are cancelled, never deleted.
seed_approvals_left() {
  [ -f "$SN_WORK/approvals.json" ] || return 0
  local a status failed=""
  echo '{"state":"cancelled"}' > "$SN_WORK/cancel.json"
  for a in $(jq -r --slurpfile m <(jq -s . "$SN_WORK/manifest.jsonl") \
      '[.[][] | .sys_id] - [$m[0][] | select(.table == "sysapproval_approver") | .sys_id] | .[]' "$SN_WORK/approvals.json"); do
    status="$(sn PATCH "sysapproval_approver/$a" "$SN_WORK/cancel.json")"
    [ "$status" = 200 ] || failed="$failed $a(status $status$(sn_reason))"
  done
  # an extra approval row left pending could be approved in the demo: the run is not complete until each is cancelled
  [ -z "$failed" ] || die "approval rows from an earlier run could not be cancelled:$failed (manifest stays complete:false; run itsm-cleanup.sh --yes, then seed again)"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  seed_main "$@"
fi
