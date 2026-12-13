#!/usr/bin/env bash
# Test of itsm-seed.sh, itsm-reset.sh --servicenow and itsm-cleanup.sh against sn-mock (no instance, no real
# credentials). Starts the mock (java, port SN_MOCK_PORT, default 18080) with untagged records of "someone else"
# preloaded and DELETE refused with 403 (the integration user has no admin role), then checks: counts after seed;
# state after reset equals seed; cleanup retires every record and sends no DELETE; reads see no leftovers; a second
# seed over the leftovers reuses them and gives the same demo state; the untagged records unchanged throughout.
# Usage: scripts/test/itsm-seed-test.sh     (MVN=mvn to use an installed Maven instead of ./mvnw)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
ITSM="$ROOT/apps/mcp-servers/itsm"
MVN="${MVN:-./mvnw}"
PORT="${SN_MOCK_PORT:-18080}"
W="$(mktemp -d "${TMPDIR:-/tmp}/itsm-seed-test.XXXXXX")"
MOCK_PID=""
cleanup() { [ -n "$MOCK_PID" ] && kill "$MOCK_PID" 2>/dev/null; rm -rf "$W"; }
trap cleanup EXIT

pass=0
check() { # check "description" <condition command...>
  local what="$1"; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $what"; else echo "FAIL $what" >&2; exit 1; fi
}
eq() { [ "$1" = "$2" ] || { echo "     expected [$2], got [$1]" >&2; return 1; }; }

echo "building sn-mock"
(cd "$ITSM" && $MVN -q -pl sn-mock -am install -DskipTests \
  && $MVN -q -pl sn-mock org.apache.maven.plugins:maven-dependency-plugin:3.11.0:build-classpath \
     -Dmdep.outputFile="$W/cp" -Dmdep.includeScope=runtime)
java -cp "$ITSM/sn-mock/target/classes:$(cat "$W/cp")" desk.itsm.mock.SnMock "$PORT" --foreign --no-delete > "$W/mock.log" 2>&1 &
MOCK_PID=$!
for _ in $(seq 1 60); do grep -q listening "$W/mock.log" && break; sleep 0.5; done
grep -q listening "$W/mock.log" || { cat "$W/mock.log" >&2; exit 1; }

export SN_URL="http://127.0.0.1:$PORT" SN_ALLOW_HTTP=true SN_AUTH=oauth SN_CLIENT_ID=mock SN_CLIENT_SECRET=mock
export ITSM_MANIFEST="$W/manifest.json" ITSM_TAG=DEMO-ITSM
unset SN_SCOPE SN_TOKEN_URL SN_MAP_FILE ITSM_DATA_DIR SN_USER SN_PASSWORD
ctl() { curl -sS -X POST "$SN_URL/mock/$1"; }
snap() { ctl "snapshot?table=$1"; }
count() { snap "$1" | jq length; }
# direct writes "as the tools would", with the basic fallback of the mock
api() {
  if [ -n "${3:-}" ]; then set -- "$1" "$2" --data-binary "$3"; else set -- "$1" "$2"; fi
  local method="$1" path="$2"; shift 2
  curl -sS -o /dev/null -w '%{http_code}' -u mock:mock -X "$method" "$SN_URL/api/now/table/$path" \
    -H 'Accept: application/json' -H 'Content-Type: application/json' "$@"
}
sysid() { snap "$1" | jq -r --arg n "$2" '.[] | select(.number == $n) | .sys_id'; }
deletes() { ctl requests | jq '[.[] | select(startswith("DELETE "))] | length'; }
tagged() { snap "$1" | jq --arg t "${2:-DEMO-ITSM}" '[.[] | select(.correlation_id == $t)] | length'; }
published() { snap kb_knowledge | jq '[.[] | select(.workflow_state == "published")] | length'; }
foreign() { for t in incident change_request; do snap $t | jq -c '[.[] | select(.correlation_id != "DEMO-ITSM" and .correlation_id != "DEMO-ITSM-retired")]'; done; }
FIELDS='["state","approval","impact","urgency","priority","close_code","close_notes","short_description","description","type","cmdb_ci","rfc","parent","backout_plan","correlation_id"]'
seedstate() { # the seeded records' non-time fields, by number
  jq -n -c --argjson f "$FIELDS" --slurpfile i <(snap incident) --slurpfile c <(snap change_request) \
    '[($i[0] + $c[0])[] | select(.correlation_id == "DEMO-ITSM" and (.number | test("^(INC00100|CHG00300)")))
      | {(.number): (with_entries(select((.key as $k | $f | index($k)) and .value != "")))}] | add'
}

foreign_before="$(foreign)"

echo "--- refusals and a seed that stops part way"
check "a plain-http SN_URL is refused without SN_ALLOW_HTTP" bash -c \
  "SN_ALLOW_HTTP= '$ROOT/scripts/itsm-seed.sh' 2>&1 >/dev/null | grep -q 'must be https' && [ ! -e '$ITSM_MANIFEST' ]"
ctl "fail?method=POST&table=change_request&status=500" >/dev/null
check "the seed stops at the first change" bash -c "! '$ROOT/scripts/itsm-seed.sh' > '$W/partial.out' 2>&1"
check "the partial manifest lists what was created: 6 CIs + 10 relations, complete false" eq \
  "$(jq -r '"\(.records | length) \(.complete)"' "$ITSM_MANIFEST")" "16 false"
check "a seed is refused while the partial manifest exists" bash -c "! '$ROOT/scripts/itsm-seed.sh' >/dev/null 2>&1"
check "the mock refuses DELETE (403), as the integration user's roles do" eq \
  "$(api DELETE "cmdb_ci/$(snap cmdb_ci | jq -r '.[0].sys_id')")" 403
probe_deletes="$(deletes)"   # that probe is the only DELETE the run may contain
"$ROOT/scripts/itsm-cleanup.sh" --yes > "$W/partial-clean.out"
check "cleanup keeps the partial CIs and relations for reuse; manifest cleaned, 16 kept" eq \
  "$(count cmdb_ci):$(count cmdb_rel_ci):$(jq -r '"\(.state) \([.records[] | select(.cleanup == "kept")] | length)"' "$ITSM_MANIFEST")" \
  "6:10:cleaned 16"
check "foreign records unchanged by the partial run" eq "$(foreign)" "$foreign_before"

echo "--- seed"
"$ROOT/scripts/itsm-seed.sh" > "$W/seed.out"
cat "$W/seed.out"
check "incidents: 20 seeded + 1 foreign" eq "$(count incident)" 21
check "changes: 10 seeded + 2 foreign" eq "$(count change_request)" 12
check "approval rows: 7" eq "$(count sysapproval_approver)" 7
check "articles: 10" eq "$(count kb_knowledge)" 10
check "relations: 10" eq "$(count cmdb_rel_ci)" 10
check "CIs: 6" eq "$(count cmdb_ci)" 6
check "manifest: 63 records, complete" eq "$(jq -r '"\(.records | length) \(.complete)"' "$ITSM_MANIFEST")" "63 true"
check "the 6 CIs and 10 relations of the partial run were reused" eq \
  "$(jq '[.records[] | select(.reused)] | length' "$ITSM_MANIFEST")" 16
check "seeded work notes are journal rows" eq "$(count sys_journal_field)" \
  "$(jq '[.[] | (.work_notes // []) | length] | add' "$ITSM/sn-common/src/main/resources/itsm-data/incidents.json" \
     "$ITSM/sn-common/src/main/resources/itsm-data/changes.json" | jq -s add)"
check "INC0010001: impact/urgency 1/1, priority derived 1, caller, tag" eq \
  "$(snap incident | jq -r '.[] | select(.number == "INC0010001") | "\(.impact)/\(.urgency) \(.priority) \(.caller_id | length) \(.correlation_id)"')" \
  "1/1 1 32 DEMO-ITSM"
check "CHG0030014: choice values, approval requested" eq \
  "$(snap change_request | jq -r '.[] | select(.number == "CHG0030014") | "\(.state) \(.approval)"')" "-3 requested"
check "relations reference CIs and the Depends on type" eq \
  "$(snap cmdb_rel_ci | jq '[.[] | select((.parent | length) == 32 and (.child | length) == 32 and (.type | length) == 32)] | length')" 10
check "a second seed is refused while the manifest exists" bash -c "! '$ROOT/scripts/itsm-seed.sh' >/dev/null 2>&1"
check "foreign records unchanged by seed" eq "$(foreign)" "$foreign_before"
seeded="$(seedstate)"

echo "--- a demo run changes things"
check "resolve INC0010002" eq "$(api PATCH "incident/$(sysid incident INC0010002)" '{"state":"6","close_code":"Solution provided","close_notes":"x","work_notes":"[resolve_incident] by user=unknown"}')" 200
check "approve CHG0030014" eq "$(api PATCH "change_request/$(sysid change_request CHG0030014)" '{"state":"-2","approval":"approved"}')" 200
row="$(jq -n -c --arg c "$(sysid change_request CHG0030014)" '{sysapproval:$c, state:"approved"}')"
check "add an approval row" eq "$(api POST sysapproval_approver "$row")" 201
check "it is there" eq "$(count sysapproval_approver)" 8
check "the assistant creates a tagged incident" eq "$(api POST incident '{"short_description":"made in the demo","impact":"2","urgency":"2","correlation_id":"DEMO-ITSM"}')" 201
check "state differs before reset" bash -c '[ "$1" != "$2" ]' _ "$(seedstate)" "$seeded"

echo "--- reset"
"$ROOT/scripts/itsm-reset.sh" --servicenow | tee "$W/reset.out"
check "state after reset equals seed" eq "$(seedstate)" "$seeded"
check "a reset note on each of the 30 seeded incidents and changes" eq \
  "$(snap sys_journal_field | jq '[.[] | select(.value == "reset to the seed state by itsm-reset.sh")] | length')" 30
check "the added approval row is cancelled, not deleted" eq \
  "$(snap sysapproval_approver | jq -r '[.[] | select(.state == "cancelled")] | length'):$(count sysapproval_approver)" "1:8"
check "times re-anchored: CHG0030012 started within the last hour" eq \
  "$(snap change_request | jq -r --arg h "$(date -u -v-1H +'%Y-%m-%d %H:%M:%S' 2>/dev/null || date -u -d '-1 hour' +'%Y-%m-%d %H:%M:%S')" \
     '.[] | select(.number == "CHG0030012") | .start_date > $h')" true
check "foreign records unchanged by reset" eq "$(foreign)" "$foreign_before"

echo "--- reset leaves an untagged change's approval rows alone"
appr="$(jq -r '[.records[] | select(.table == "sysapproval_approver")][0] | "\(.key) \(.sys_id)"' "$ITSM_MANIFEST")"
akey="${appr% *}"; aid="${appr#* }"; chg="$(echo "$akey" | cut -d: -f2)"
check "$chg taken over by someone (untagged)" eq "$(api PATCH "change_request/$(sysid change_request "$chg")" '{"correlation_id":"TAKEN-OVER"}')" 200
check "they decide its approval row $akey" eq "$(api PATCH "sysapproval_approver/$aid" '{"state":"rejected"}')" 200
"$ROOT/scripts/itsm-reset.sh" --servicenow > "$W/reset2.out" 2>&1
check "the row keeps their decision" eq "$(snap sysapproval_approver | jq -r --arg a "$aid" '.[] | select(.sys_id == $a) | .state')" rejected
api PATCH "change_request/$(sysid change_request "$chg")" '{"correlation_id":"DEMO-ITSM"}' >/dev/null
"$ROOT/scripts/itsm-reset.sh" --servicenow > "$W/reset3.out" 2>&1
check "re-tagged, the next reset restores the row" eq "$(snap sysapproval_approver | jq -r --arg a "$aid" '.[] | select(.sys_id == $a) | .state')" \
  "$(jq -r --arg k "$akey" '.records[] | select(.key == $k) | .seed.state' "$ITSM_MANIFEST")"

echo "--- cleanup (DELETE refused: nothing is deleted)"
"$ROOT/scripts/itsm-cleanup.sh" > "$W/dry.out"
tail -1 "$W/dry.out"
check "the basic-authentication fallback reaches the instance too" bash -c \
  "SN_AUTH=basic SN_USER=mock SN_PASSWORD=mock '$ROOT/scripts/itsm-cleanup.sh' | tail -1 | grep -q 'dry run'"
check "dry run changes nothing" eq "$(tagged incident):$(tagged change_request):$(published)" "21:10:9"
check "a seeded incident someone untagged" eq "$(api PATCH "incident/$(sysid incident INC0010005)" '{"correlation_id":"TAKEN-OVER"}')" 200
"$ROOT/scripts/itsm-cleanup.sh" --yes | tee "$W/clean.out"
check "cleanup sent no DELETE request" eq "$(deletes)" "$probe_deletes"
check "every record is still there" eq \
  "$(count incident):$(count change_request):$(count sysapproval_approver):$(count kb_knowledge):$(count cmdb_rel_ci):$(count cmdb_ci)" \
  "22:12:8:10:10:6"
check "reads see no leftovers: no incident or change tagged DEMO-ITSM, no published article" eq \
  "$(tagged incident):$(tagged change_request):$(published)" "0:0:0"
check "the retired ones carry DEMO-ITSM-retired: 20 incidents (one made in the demo), 10 changes" eq \
  "$(tagged incident DEMO-ITSM-retired):$(tagged change_request DEMO-ITSM-retired)" "20:10"
check "retired incidents are cancelled or closed (the 8 resolved ones closed, the state model refuses cancel)" eq \
  "$(snap incident | jq -r '[.[] | select(.correlation_id == "DEMO-ITSM-retired") | .state] | group_by(.)
     | map("\(.[0])x\(length)") | join(",")')" "7x9,8x11"
check "retired changes are cancelled or closed" eq \
  "$(snap change_request | jq -r '[.[] | select(.correlation_id == "DEMO-ITSM-retired") | .state] | unique | join(",")')" "3,4"
check "every approval row is cancelled" eq \
  "$(snap sysapproval_approver | jq '[.[] | select(.state == "cancelled")] | length')" 8
check "articles retired" eq "$(snap kb_knowledge | jq '[.[] | select(.workflow_state == "retired")] | length')" 10
check "manifest: cleaned; per record what was done; only the untagged incident kept of the tagged ones" eq \
  "$(jq -r '[.state, ([.records[] | select(.tagged and .cleanup == "kept") | .key] | join(",")),
     ([.records[] | .cleanup] | unique | join(","))] | join(" ")' "$ITSM_MANIFEST")" \
  "cleaned inc:INC0010005 cancelled,closed,kept,retagged,retired"
check "the incident made in the demo is in the manifest as an extra record" eq \
  "$(jq '[.records[] | select(.extra)] | length' "$ITSM_MANIFEST")" 1
if "$ROOT/scripts/itsm-seed.sh" > "$W/refused.out" 2>&1; then refused=no; else refused=yes; fi
check "a seed is refused while INC0010005 belongs to someone else" eq \
  "$refused:$(grep -c INC0010005 "$W/refused.out"):$(jq -r .state "$ITSM_MANIFEST")" "yes:1:cleaned"
check "that refused seed wrote nothing" eq "$(tagged incident):$(published)" "0:0"
api PATCH "incident/$(sysid incident INC0010005)" '{"correlation_id":"DEMO-ITSM"}' >/dev/null
"$ROOT/scripts/itsm-cleanup.sh" --yes > "$W/clean2.out"
check "re-tagged, a second cleanup retires it too" eq \
  "$(jq -r '.records[] | select(.key == "inc:INC0010005") | .cleanup' "$ITSM_MANIFEST"):$(tagged incident)" "cancelled:0"
check "foreign records unchanged by cleanup" eq "$(foreign | jq -c 'map(select(.short_description != "made in the demo"))')" \
  "$(echo "$foreign_before" | jq -c .)"

# An article holding a data-set number that no run of ours made (here: one the manifest does not list) is not reused.
cp "$ITSM_MANIFEST" "$W/manifest.keep"; cp "$ITSM_MANIFEST.owned" "$W/owned.keep"
jq '.records |= map(select(.key != "kb:KB0010003"))' "$W/manifest.keep" > "$ITSM_MANIFEST"
grep -v -x "kb_knowledge $(sysid kb_knowledge KB0010003)" "$W/owned.keep" > "$ITSM_MANIFEST.owned"
if "$ROOT/scripts/itsm-seed.sh" > "$W/refused-kb.out" 2>&1; then refused=no; else refused=yes; fi
check "a seed is refused while KB0010003 is an article it did not make" eq \
  "$refused:$(grep -c 'KB0010003(article not made by this seed)' "$W/refused-kb.out")" "yes:1"
check "that refused seed wrote nothing" eq "$(tagged incident):$(published)" "0:0"
cp "$W/manifest.keep" "$ITSM_MANIFEST"; cp "$W/owned.keep" "$ITSM_MANIFEST.owned"

echo "--- seed again over the leftovers"
journal_before="$(count sys_journal_field)"
"$ROOT/scripts/itsm-seed.sh" 2>&1 | tee "$W/seed2.out"
check "every record reused, none created" eq \
  "$(jq -r '"\(.records | length) \(.complete) \([.records[] | select(.reused)] | length)"' "$ITSM_MANIFEST"):$(count incident):$(count change_request):$(count sysapproval_approver):$(count kb_knowledge):$(count cmdb_rel_ci):$(count cmdb_ci)" \
  "63 true 63:22:12:8:10:10:6"
check "the same demo state as the first seed" eq "$(seedstate)" "$seeded"
check "reads see the demo set only: 20 incidents, 10 changes, 9 published articles" eq \
  "$(tagged incident):$(tagged change_request):$(published)" "20:10:9"
check "approval rows back to their seed states; the one added in the demo stays cancelled" eq \
  "$(snap sysapproval_approver | jq -r '[.[] | .state] | sort | join(",")')" \
  "$(jq -r '[.records[] | select(.table == "sysapproval_approver") | .seed.state] + ["cancelled"] | sort | join(",")' "$ITSM_MANIFEST")"
check "seeded work notes not added again" eq "$(count sys_journal_field)" "$journal_before"
"$ROOT/scripts/itsm-reset.sh" --servicenow > "$W/reset4.out"
check "reset works on the reused records" eq "$(seedstate)" "$seeded"

echo "--- a repeat seed that stops part way, then cleanup and seed again"
"$ROOT/scripts/itsm-cleanup.sh" --yes > "$W/clean3.out"
ctl "fail?method=PATCH&table=change_request&status=500" >/dev/null
check "the repeat seed stops at the first change" bash -c "! '$ROOT/scripts/itsm-seed.sh' > '$W/partial2.out' 2>&1"
"$ROOT/scripts/itsm-cleanup.sh" --yes > "$W/clean4.out"
"$ROOT/scripts/itsm-seed.sh" > "$W/seed3.out" 2>&1 || true
check "the next seed still knows the earlier run's articles and reuses everything" eq \
  "$(jq -r '"\(.records | length) \(.complete) \([.records[] | select(.reused)] | length)"' "$ITSM_MANIFEST")" "63 true 63"
check "the same demo state again" eq "$(seedstate)" "$seeded"
check "no CI warning for the seed's own CIs" bash -c "! grep -h 'WARN' '$W/seed2.out' '$W/seed3.out'"

echo "--- a cleanup whose writes are refused ends incomplete, and a retry finishes it"
ctl "fail?method=PATCH&table=kb_knowledge&status=403" >/dev/null
if "$ROOT/scripts/itsm-cleanup.sh" --yes > "$W/clean5.out" 2>&1; then rc=0; else rc=1; fi
check "the refused retirement makes cleanup exit non-zero with state cleanup-incomplete" eq \
  "$rc:$(jq -r .state "$ITSM_MANIFEST")" "1:cleanup-incomplete"
check "seed and reset refuse an incomplete cleanup" bash -c \
  "! '$ROOT/scripts/itsm-seed.sh' >/dev/null 2>&1 && ! '$ROOT/scripts/itsm-reset.sh' --servicenow >/dev/null 2>&1"
"$ROOT/scripts/itsm-cleanup.sh" --yes > "$W/clean6.out"
check "the retry retires the rest: cleaned, no tagged incident or change, no published article" eq \
  "$(jq -r .state "$ITSM_MANIFEST"):$(tagged incident):$(tagged change_request):$(published)" "cleaned:0:0:0"

echo "--- a CI the seed did not make is used as it is"
ci_line="$(awk '$1 ~ /^cmdb_ci/ {print; exit}' "$ITSM_MANIFEST.owned")"; ci_t="${ci_line%% *}"; ci_id="${ci_line##* }"
grep -v -x "$ci_line" "$ITSM_MANIFEST.owned" > "$W/owned.tmp" && cp "$W/owned.tmp" "$ITSM_MANIFEST.owned"
api PATCH "$ci_t/$ci_id" '{"operational_status":"2"}' >/dev/null
"$ROOT/scripts/itsm-seed.sh" > "$W/seed4.out" 2>&1
check "the seed warns and leaves that CI unchanged" eq \
  "$(grep -c "CI $ci_id (found by name) was not made by this seed" "$W/seed4.out"):$(snap cmdb_ci | jq -r --arg i "$ci_id" '.[] | select(.sys_id == $i) | .operational_status')" "1:2"
check "and does not take it into the owned list" bash -c "! grep -qx '$ci_line' '$ITSM_MANIFEST.owned'"
check "no DELETE request from any script in the whole run" eq "$(deletes)" "$probe_deletes"
check "foreign records unchanged" eq "$(foreign | jq -c 'map(select(.short_description != "made in the demo"))')" \
  "$(echo "$foreign_before" | jq -c .)"
check "no secret or token in any script output" bash -c "! grep -h -i -E 'mock:mock|client_secret|Bearer [0-9a-f]{8}' '$W'/*.out"
echo "itsm-seed-test: $pass checks passed"
