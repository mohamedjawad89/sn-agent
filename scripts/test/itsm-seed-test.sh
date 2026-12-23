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
MOCK_PID="" MOCK2_PID="" MOCK3_PID=""
cleanup() { for p in $MOCK_PID $MOCK2_PID $MOCK3_PID; do kill "$p" 2>/dev/null || true; done; rm -rf "$W"; }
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

echo '{"stale":true}' > "$ITSM_MANIFEST.partial"   # left by a part-way seed that cleanup has since retired
echo "--- seed"
"$ROOT/scripts/itsm-seed.sh" > "$W/seed.out"
check "a plain seed over a cleaned manifest removes a .partial left from the retired seed" bash -c "[ ! -e '$ITSM_MANIFEST.partial' ]"
cat "$W/seed.out"
check "incidents: 20 seeded + 1 foreign" eq "$(count incident)" 21
check "changes: 10 seeded + 2 foreign" eq "$(count change_request)" 12
grp="$(snap sys_user_group | jq -r '.[] | select(.name == "Change Management") | .sys_id')"
check "every seeded change has the assignment group Change Management (the change model needs it before Scheduled)" eq \
  "$(snap change_request | jq -r --arg g "$grp" '[.[] | select(.correlation_id == "DEMO-ITSM") | select(.assignment_group != $g)] | length'):$(snap change_request | jq '[.[] | select(.correlation_id == "DEMO-ITSM")] | length')" "0:10"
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
nochg() { jq -c '.CHG0030014 |= del(.state, .approval)'; }
check "state after reset equals seed, but for CHG0030014's state and approval (not sent: the change model's part)" eq \
  "$(seedstate | nochg)" "$(nochg <<<"$seeded")"
check "CHG0030014 keeps the take's state and approval, the reset says so and names it alone" eq \
  "$(snap change_request | jq -r '.[] | select(.number == "CHG0030014") | "\(.state) \(.approval)"'):$(grep -c '^changes: state and approval not sent' "$W/reset.out"):$(grep '^LEFT TO THE ADMIN SCRIPT:' "$W/reset.out")" \
  "-2 approved:1:LEFT TO THE ADMIN SCRIPT: chg:CHG0030014"
check "a reset note on each of the 30 seeded incidents and changes but the closed INC0010012 (not sent, named)" eq \
  "$(snap sys_journal_field | jq '[.[] | select(.value == "reset to the seed state by itsm-reset.sh")] | length'):$(grep -c '^inc:INC0010012: closed, as in the seed: not sent' "$W/reset.out")" "29:1"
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
echo "--- an instance that refuses an incident created resolved or closed; a seed that stops part way and resumes"
# a second, empty mock (same options), so this part starts from nothing as on the real instance
P1_URL="$SN_URL" P1_MANIFEST="$ITSM_MANIFEST"
java -cp "$ITSM/sn-mock/target/classes:$(cat "$W/cp")" desk.itsm.mock.SnMock "$((PORT + 1))" --foreign --no-delete > "$W/mock2.log" 2>&1 &
MOCK2_PID=$!
for _ in $(seq 1 60); do grep -q listening "$W/mock2.log" && break; sleep 0.5; done
export SN_URL="http://127.0.0.1:$((PORT + 1))" ITSM_MANIFEST="$W/m2/manifest.json"
mkdir -p "$W/m2"
ctl "openfirst?on=true" >/dev/null
check "the mock now refuses an incident created resolved (as the instance did)" eq \
  "$(api POST incident '{"number":"INC0099999","short_description":"probe","state":"6","close_code":"Solution provided","close_notes":"x"}')" "403"
# stop part way, at the first incident create (CIs, links, changes and approval rows are made)
ctl "fail?method=POST&table=incident&status=403" >/dev/null
if "$ROOT/scripts/itsm-seed.sh" > "$W/part.out" 2>&1; then rc=0; else rc=1; fi
made="$(jq '.records | length' "$ITSM_MANIFEST")"
check "the seed stops part way: exit 1, manifest complete:false with the records made so far" eq \
  "$rc:$(jq -r .complete "$ITSM_MANIFEST"):$([ "$made" -gt 0 ] && echo some)" "1:false:some"
check "a plain seed refuses the part-way manifest and names --resume" bash -c \
  "! '$ROOT/scripts/itsm-seed.sh' > '$W/part2.out' 2>&1 && grep -q -- '--resume' '$W/part2.out'"
counts_before="$(for t in cmdb_ci cmdb_rel_ci change_request sysapproval_approver; do count $t; done | tr '\n' ' ')"
part_ids="$(jq -r '[.records[] | select(.table == "change_request" or .table == "sysapproval_approver") | .sys_id] | join("|")' "$ITSM_MANIFEST")"
links="$("$ROOT/scripts/itsm-seed.sh" --plan | jq -s '[.[] | select(.op == "link")] | length')"
req_before="$(ctl requests | jq length)"
echo "    resumes that stop, earlier than the run before them and more than once, keep every record"
M="$ITSM_MANIFEST"
mn() { echo "$(jq '.records | length' "$M"):$(jq '.records | length' "$M.partial"):$(jq -r .complete "$M")"; }
# the plan starts with CIs; the mock serves every CI class from cmdb_ci, so a fault there stops the first record read
first_t=cmdb_ci
ctl "fail?method=GET&table=$first_t&status=500" >/dev/null
if "$ROOT/scripts/itsm-seed.sh" --resume > "$W/stop1.out" 2>&1; then rc=0; else rc=1; fi
check "a resume that stops at its first record read keeps the manifest and .partial at $made records" eq "$rc:$(mn)" "1:$made:$made:false"
ctl "fail?method=GET&table=$first_t&status=500" >/dev/null
if "$ROOT/scripts/itsm-seed.sh" --resume > "$W/stop2.out" 2>&1; then rc=0; else rc=1; fi
check "a second stop at the same early point: still $made and $made" eq "$rc:$(mn)" "1:$made:$made:false"
ctl "fail?method=POST&table=incident&status=403" >/dev/null
if "$ROOT/scripts/itsm-seed.sh" --resume > "$W/stop3.out" 2>&1; then rc=0; else rc=1; fi
check "a third stop, where the first run stopped: still $made and $made" eq "$rc:$(mn)" "1:$made:$made:false"
jq '.records = []' "$M" > "$W/m2/empty.json" && cp "$W/m2/empty.json" "$M"
ctl "fail?method=GET&table=$first_t&status=500" >/dev/null
if "$ROOT/scripts/itsm-seed.sh" --resume > "$W/stop4.out" 2>&1; then rc=0; else rc=1; fi
check "a manifest an earlier resume had emptied: .partial is not replaced by fewer records, the manifest is whole again" \
  eq "$rc:$(mn)" "1:$made:$made:false"
check "no stopped resume left a .tmp file" bash -c "[ ! -e '$M.tmp' ] && [ ! -e '$M.partial.tmp' ]"
# an approval row the instance added to a part-way change, older than the seed's row
appr="$(jq -c '[.records[] | select(.table == "sysapproval_approver")][0] | {key, sys_id, chg: .seed.sysapproval}' "$M")"
api POST sysapproval_approver "$(jq -c '{sysapproval: .chg, state: "requested", sys_created_on: "2000-01-01 00:00:00"}' <<<"$appr")" >/dev/null
added="$(snap sysapproval_approver | jq -r --arg c "$(jq -r .chg <<<"$appr")" '.[] | select(.sysapproval == $c and .sys_created_on == "2000-01-01 00:00:00") | .sys_id')"
"$ROOT/scripts/itsm-seed.sh" --resume > "$W/resume.out" 2>&1
check "--resume keeps the approval row it recorded and cancels the older one the instance added" eq \
  "$(jq -r --arg k "$(jq -r .key <<<"$appr")" '.records[] | select(.key == $k) | .sys_id' "$M"):$(snap sysapproval_approver | jq -r --arg a "$added" '.[] | select(.sys_id == $a) | .state')" \
  "$(jq -r .sys_id <<<"$appr"):cancelled"
check "--resume completes: 63 records, the $made made before reused" eq \
  "$(jq -r '"\(.records | length) \(.complete) \([.records[] | select(.reused)] | length)"' "$ITSM_MANIFEST")" "63 true $made"
check "--resume does not update the changes and approval rows the part-way run made (beyond the $links change links of the plan)" eq \
  "$(ctl requests | jq --argjson n "$req_before" --arg ids "$part_ids" '[.[$n:][] | select(test("^PATCH /api/now/table/(change_request|sysapproval_approver)/(" + $ids + ")$"))] | length')" "$links"
check "--resume made no second copy of what existed (CIs, links, changes, approval rows)" eq \
  "$(for t in cmdb_ci cmdb_rel_ci change_request sysapproval_approver; do count $t; done | tr '\n' ' ')" "$(awk '{$4 += 1} 1' <<<"$counts_before") "
check "every incident and change number once" eq \
  "$(snap incident | jq '[.[] | select(.correlation_id == "DEMO-ITSM") | .number] | (length == (unique | length))'):$(snap change_request | jq '[.[] | select(.correlation_id == "DEMO-ITSM") | .number] | (length == (unique | length))')" "true:true"
# the second mock gives the referenced records other sys_ids: compare without the two reference fields
noref() { jq -c 'map_values(del(.cmdb_ci, .rfc))'; }
check "the end-state incidents were created open, then resolved and closed: the same demo state as a plain seed" \
  eq "$(seedstate | noref)" "$(noref <<<"$seeded")"
check "INC0010009 resolved and INC0010012 closed, with their close fields" eq \
  "$(snap incident | jq -r '[.[] | select(.number == "INC0010009" or .number == "INC0010012") | "\(.number):\(.state):\(.close_code != "")"] | sort | join(" ")')" \
  "INC0010009:6:true INC0010012:7:true"
echo "    a stop between creating an incident open and resolving it"
jq '(.records | map(.key) | index("inc:INC0010009")) as $i | .complete = false | .records |= .[:$i + 1]' "$ITSM_MANIFEST" > "$W/m2/cut.json"
cp "$W/m2/cut.json" "$ITSM_MANIFEST"
api PATCH "incident/$(sysid incident INC0010009)" '{"state":"2","close_code":"","close_notes":""}' >/dev/null
"$ROOT/scripts/itsm-seed.sh" --resume > "$W/resume3.out" 2>&1
check "--resume resolves an incident the part-way run left open" eq \
  "$(snap incident | jq -r '.[] | select(.number == "INC0010009") | "\(.state):\(.close_code)"'):$(jq -r .complete "$ITSM_MANIFEST")" \
  "6:Solution provided:true"
echo "    an article created but its answer lost; a damaged .partial"
O="$ITSM_MANIFEST.owned"
read -r akey aid anum <<<"$(jq -r '[.records[] | select(.table == "kb_knowledge")][-1] | "\(.key) \(.sys_id) \(.seed.number)"' "$ITSM_MANIFEST")"
check "the owned list notes each article as sent before its create" bash -c "grep -qx 'kb_knowledge-sent $anum' '$O'"
lose_answer() { # the manifest and the owned list as after a stop between the article's create and its record
  jq --arg k "$akey" '.complete = false | .records |= map(select(.key != $k))' "$ITSM_MANIFEST" > "$W/m2/cut3.json"
  cp "$W/m2/cut3.json" "$ITSM_MANIFEST"
  grep -vx "kb_knowledge $aid" "$O" > "$W/m2/owned.tmp"; cp "$W/m2/owned.tmp" "$O"
}
lose_answer
kb_before="$(count kb_knowledge)"
if "$ROOT/scripts/itsm-seed.sh" --resume > "$W/resume5.out" 2>&1; then rc=0; else rc=1; fi
check "--resume takes the article whose create was sent (no second article, the same sys_id, complete)" eq \
  "$rc:$(count kb_knowledge):$(jq -r --arg k "$akey" '.records[] | select(.key == $k) | .sys_id' "$ITSM_MANIFEST"):$(jq -r .complete "$ITSM_MANIFEST")" \
  "0:$kb_before:$aid:true"
lose_answer
grep -vx "kb_knowledge-sent $anum" "$O" > "$W/m2/owned.tmp"; cp "$W/m2/owned.tmp" "$O"
if "$ROOT/scripts/itsm-seed.sh" --resume > "$W/resume6.out" 2>&1; then rc=0; else rc=1; fi
check "without the sent note the same article stops --resume (not made by this seed)" eq \
  "$rc:$(grep -c "$anum(article not made by this seed)" "$W/resume6.out")" "1:1"
echo "kb_knowledge-sent $anum" >> "$O"
echo 'not json' > "$ITSM_MANIFEST.partial"
if "$ROOT/scripts/itsm-seed.sh" --resume > "$W/resume7.out" 2>&1; then rc=0; else rc=1; fi
check "a damaged .partial stops --resume, is kept as it was, and the message says what to do" eq \
  "$rc:$(cat "$ITSM_MANIFEST.partial"):$(grep -c 'partial.bad) and run --resume again' "$W/resume7.out")" "1:not json:1"
mv "$ITSM_MANIFEST.partial" "$ITSM_MANIFEST.partial.bad"
"$ROOT/scripts/itsm-seed.sh" --resume > "$W/resume8.out" 2>&1
check "after moving it aside, --resume completes from the manifest" eq "$(jq -r '"\(.records | length) \(.complete)"' "$ITSM_MANIFEST")" "63 true"
echo "    an incident made but not recorded, still open: resolved, then closed, in steps"
jq '(.records | map(.key) | index("inc:INC0010012")) as $i | .complete = false | .records |= .[:$i]' "$ITSM_MANIFEST" > "$W/m2/cut2.json"
cp "$W/m2/cut2.json" "$ITSM_MANIFEST"
rm -f "$ITSM_MANIFEST.partial" "$ITSM_MANIFEST.partial.bad"   # recorded nowhere, not in an earlier .partial either
i12="$(sysid incident INC0010012)"
api PATCH "incident/$i12" '{"state":"2","close_code":"","close_notes":""}' >/dev/null
req_before="$(ctl requests | jq length)"
"$ROOT/scripts/itsm-seed.sh" --resume > "$W/resume4.out" 2>&1
check "--resume brings an unrecorded open incident to closed in three updates (open, resolved, closed)" eq \
  "$(ctl requests | jq --argjson n "$req_before" --arg i "$i12" '[.[$n:][] | select(. == "PATCH /api/now/table/incident/" + $i)] | length'):$(snap incident | jq -r '.[] | select(.number == "INC0010012") | "\(.state):\(.close_code != "")"'):$(jq -r .complete "$ITSM_MANIFEST")" \
  "3:7:true:true"
check "--resume refuses a complete manifest" bash -c "! '$ROOT/scripts/itsm-seed.sh' --resume > '$W/resume2.out' 2>&1"
check "no DELETE on the second mock" eq "$(deletes)" "0"
export SN_URL="$P1_URL" ITSM_MANIFEST="$P1_MANIFEST"

echo "--- an instance that numbers inserts itself and keeps changes New (change model); --resume by sys_id; admin script"
# a third, empty mock: inserts get the mock's own numbers (step 2 from CHG0030002 and INC0010002, as the instance), a change is created
# New and moves only one step at a time; incidents cannot be created resolved (as the real instance)
java -cp "$ITSM/sn-mock/target/classes:$(cat "$W/cp")" desk.itsm.mock.SnMock "$((PORT + 2))" --foreign --no-delete > "$W/mock3.log" 2>&1 &
MOCK3_PID=$!
for _ in $(seq 1 60); do grep -q listening "$W/mock3.log" && break; sleep 0.5; done
export SN_URL="http://127.0.0.1:$((PORT + 2))" ITSM_MANIFEST="$W/m3/manifest.json"
mkdir -p "$W/m3"
M="$ITSM_MANIFEST"
ctl "openfirst?on=true" >/dev/null; ctl "instancelike?on=true" >/dev/null
# the seed stops at the 9th incident, as the seed of 2026-12-14 did on the instance
ctl "fail?method=POST&table=incident&status=403&after=8" >/dev/null
if "$ROOT/scripts/itsm-seed.sh" > "$W/m3-part.out" 2>&1; then rc=0; else rc=1; fi
made3="$(jq '.records | length' "$M")"
# the state the instance held after it (scripts/test/fixtures, read from the instance): key, number, state, approval
fixture_state() {
  jq -r '.records[] | select(.table == "change_request" or .table == "incident" or .table == "sysapproval_approver")
    | [.key, .table, .sys_id] | @tsv' "$M" | while IFS=$'\t' read -r k t i; do
    snap "$t" | jq -r --arg k "$k" --arg i "$i" '.[] | select(.sys_id == $i)
      | "\($k) \(if ($k | startswith("appr:")) then "-" else .number end) \(.state) \(if ($k | startswith("chg:")) then .approval else "-" end)"'
  done
}
check "after the part-way seed the mock holds what the instance held (fixture: numbers, states, approvals by key)" eq \
  "$(fixture_state | sort)" "$(grep -v '^#' "$ROOT/scripts/test/fixtures/sn-instance-after-partial-seed.txt" | sort)"
check "the mock ignores the number sent and creates a change New" eq \
  "$(api POST change_request '{"number":"CHG0099999","short_description":"probe","state":"-1","correlation_id":"probe"}'):$(snap change_request | jq -r '.[] | select(.correlation_id == "probe") | "\(.number) \(.state)"')" \
  "201:CHG0030022 -5"
check "and refuses a change state that skips a step (the change model)" eq \
  "$(api PATCH "change_request/$(snap change_request | jq -r '.[] | select(.correlation_id == "probe") | .sys_id')" '{"state":"-1"}')" "403"
check "a seed on that instance stops at the 9th incident: its changes hold the instance's numbers, all New" eq \
  "$rc:$(jq -r '[.records[] | select(.table == "change_request") | .sys_id] | join(" ")' "$M" | tr ' ' '\n' | while read -r i; do snap change_request | jq -r --arg i "$i" '.[] | select(.sys_id == $i) | .state'; done | sort -u | tr '\n' ' ')" \
  "1:-5 "
check "and a change's data-set number now names another demo change" bash -c \
  "[ \"\$(jq -r '.records[] | select(.key == \"chg:CHG0030012\") | .sys_id' '$M')\" != \"\$(curl -sS -X POST '$SN_URL/mock/snapshot?table=change_request' | jq -r '.[] | select(.number == \"CHG0030012\") | .sys_id')\" ]"
# the earlier --resume (matching by number) on the same state: refused by the change model, as on the instance. Without
# that commit (a shallow clone, an export) the check of it is skipped and says so.
mkdir -p "$W/old/scripts"; ln -s "$ROOT/apps" "$W/old/apps"
cp "$M" "$W/m3/before-old.json"; cp "$M.owned" "$W/m3/before-old.owned"
skipped=0
if git -C "$ROOT" cat-file -e 'b7e2e02^{commit}' 2>/dev/null; then
  check "the earlier itsm-seed.sh can be read from commit b7e2e02" \
    bash -c "git -C '$ROOT' show b7e2e02:scripts/itsm-seed.sh > '$W/old/scripts/itsm-seed.sh'"
  chmod +x "$W/old/scripts/itsm-seed.sh"
  if "$W/old/scripts/itsm-seed.sh" --resume > "$W/m3-old.out" 2>&1; then rc=0; else rc=1; fi
  check "reproduced: a --resume that matches by number updates another demo change and is refused (Check State Transition)" eq \
    "$rc:$(grep -c 'reuse of change_request .* failed (status 403) (reason: .*Check State Transition' "$W/m3-old.out")" "1:1"
else
  skipped=1
  echo "NOTE: commit b7e2e02 is not available here: the check of the earlier --resume is skipped"
fi
cp "$W/m3/before-old.json" "$M"; cp "$W/m3/before-old.owned" "$M.owned"; rm -f "$M.partial"
# a key the manifest lacks (its create answer lost, say) is looked up by number; the record holding that number is
# another key's (the instance numbered it), so it is not taken: the key is created. The create is refused here so
# the run stops right there, and the state is put back after.
holder="$(snap change_request | jq -r '.[] | select(.number == "CHG0030012") | .sys_id')"
jq '.records |= map(select(.key != "chg:CHG0030012"))' "$W/m3/before-old.json" > "$M"
check "set-up: CHG0030012 is held by a change the manifest records under another key" eq \
  "$(jq -r --arg i "$holder" '[.records[] | select(.sys_id == $i) | .key] | length' "$M"):$(jq -r '[.records[] | select(.key == "chg:CHG0030012")] | length' "$M")" "1:0"
ctl "fail?method=POST&table=change_request&status=403" >/dev/null
reqc="$(ctl requests | jq length)"
if "$ROOT/scripts/itsm-seed.sh" --resume > "$W/m3-claimed.out" 2>&1; then rc=0; else rc=1; fi
check "--resume does not take another key's record for a key the manifest lacks: it creates it (no update of the holder)" eq \
  "$rc:$(ctl requests | jq --argjson n "$reqc" --arg h "$holder" '[.[$n:][] | select(startswith("PATCH /api/now/table/change_request/" + $h))] | length'):$(jq -r --arg i "$holder" '[.records[] | select(.sys_id == $i)] | length' "$M.partial"):$(grep -c 'chg:CHG0030012: create on change_request failed (status 403)' "$W/m3-claimed.out")" \
  "1:0:1:1"
cp "$W/m3/before-old.json" "$M"; cp "$W/m3/before-old.owned" "$M.owned"; rm -f "$M.partial"
req3="$(ctl requests | jq length)"
"$ROOT/scripts/itsm-seed.sh" --resume > "$W/m3-resume.out" 2>&1
check "--resume by sys_id completes: 63 records, the $made3 made before taken as they are" eq \
  "$(jq -r '"\(.records | length) \(.complete) \([.records[] | select(.reused)] | length)"' "$M")" "63 true $made3"
check "--resume sent no change state (only the plan's parent links touch changes)" eq \
  "$(ctl requests | jq --argjson n "$req3" '[.[$n:][] | select(startswith("PATCH /api/now/table/change_request/"))] | length'):$(grep -c 'Check State Transition' "$W/m3-resume.out" || true)" \
  "$links:0"
if "$ROOT/scripts/itsm-seed.sh" --verify > "$W/m3-verify1.out" 2>&1; then rc=0; else rc=1; fi
check "--verify before the admin script: exit 1, the numbers and change states differ" eq \
  "$rc:$(grep -c '^DIFF chg:CHG0030014: number is ' "$W/m3-verify1.out"):$(grep -c '^NOT VERIFIED' "$W/m3-verify1.out")" "1:1:1"
w3="$(ctl requests | jq '[.[] | select(test("^(POST|PATCH|PUT|DELETE) /api/"))] | length')"
"$ROOT/scripts/itsm-seed.sh" --admin-script > "$W/m3-admin.js"
check "the admin script holds no URL, host or secret, and DRY is true" bash -c \
  "! grep -q -E 'http|127\\.0\\.0\\.1|mock:mock|$SN_CLIENT_SECRET' '$W/m3-admin.js' && grep -qx 'var DRY = true;' '$W/m3-admin.js'"
check "the instance was not contacted to make it, and --verify wrote nothing" eq \
  "$(ctl requests | jq '[.[] | select(test("^(POST|PATCH|PUT|DELETE) /api/"))] | length')" "$w3"
admin_tables() { for t in incident change_request kb_knowledge sysapproval_approver; do printf '%s\t' "$t"; snap "$t"; echo; done \
  | jq -R -s -c 'split("\n") | map(select(length > 0) | split("\t") | {(.[0]): (.[1] | fromjson)}) | add' > "$W/m3/tables.json"; }
admin_run() { # admin_run <out> [env...]: the script against the mock's tables; its updates posted to the mock
  admin_tables
  env "${@:2}" node "$ROOT/scripts/test/sn-background-script.js" "$W/m3-admin.js" "$W/m3/tables.json" "$W/m3/updates.json" > "$1"
  for t in $(jq -r 'keys[]' "$W/m3/updates.json"); do
    jq -c --arg t "$t" '.[$t]' "$W/m3/updates.json" | curl -sS -X POST "$SN_URL/mock/admin?table=$t" --data-binary @- >/dev/null
  done
}
admin_run "$W/m3-dry.out"
check "DRY run: lists what it would set (CHG0030014 number and state included) and changes nothing" eq \
  "$(grep -c '^would set chg:CHG0030014 .*number: CHG00300[0-9]* -> CHG0030014.*state: -5 -> -3' "$W/m3-dry.out"):$(jq -c . "$W/m3/updates.json"):$(grep -c '^DRY RUN, nothing changed' "$W/m3-dry.out")" "1:{}:1"
# guards: a record outside the manifest holding a demo number; a manifest record without the tag
foreign_inc="$(snap incident | jq -r '[.[] | select(.correlation_id != "DEMO-ITSM")][0].sys_id')"
foreign_num="$(snap incident | jq -r --arg i "$foreign_inc" '.[] | select(.sys_id == $i) | .number')"
echo "[{\"sys_id\":\"$foreign_inc\",\"fields\":{\"number\":\"INC0010001\"}}]" | curl -sS -X POST "$SN_URL/mock/admin?table=incident" --data-binary @- >/dev/null
admin_run "$W/m3-guard1.out" DRY=false
check "a demo number held by a record outside the manifest: NOTHING CHANGED, the holder named" eq \
  "$(grep -c "^NOTHING CHANGED" "$W/m3-guard1.out"):$(grep -c "number INC0010001 is held by incident $foreign_inc" "$W/m3-guard1.out"):$(jq -c . "$W/m3/updates.json")" "1:1:{}"
echo "[{\"sys_id\":\"$foreign_inc\",\"fields\":{\"number\":\"$foreign_num\"}}]" | curl -sS -X POST "$SN_URL/mock/admin?table=incident" --data-binary @- >/dev/null
untag="$(jq -r '.records[] | select(.key == "chg:CHG0030010") | .sys_id' "$M")"
[ -n "$untag" ] || { echo "no chg:CHG0030010 in the manifest" >&2; exit 1; }
echo "[{\"sys_id\":\"$untag\",\"fields\":{\"correlation_id\":\"\"}}]" | curl -sS -X POST "$SN_URL/mock/admin?table=change_request" --data-binary @- >/dev/null
admin_run "$W/m3-guard2.out" DRY=false
check "a manifest change without the tag: NOTHING CHANGED, it asks for ALSO_UNTAGGED" eq \
  "$(grep -c "chg:CHG0030010: change_request $untag .* is not tagged DEMO-ITSM .*ALSO_UNTAGGED" "$W/m3-guard2.out"):$(jq -c . "$W/m3/updates.json")" "1:{}"
admin_run "$W/m3-real.out" DRY=false ALSO_UNTAGGED="$untag"
check "the real-shaped numbers are chains (a target held by a demo record that moves too): the dry run moves numbers first" bash -c \
  "[ \$(grep -c '^would move ' '$W/m3-dry.out') -gt 0 ] && grep -q 'would move chg:CHG0030012 .*number CHG0030002 -> DEMOTMP-CHG0030012' '$W/m3-dry.out'"
check "DRY = false with that sys_id in ALSO_UNTAGGED: every move and set made, numbers unique throughout, past the change model" eq \
  "$(grep -c '^done: ' "$W/m3-real.out"):$(grep -c '^STOPPED' "$W/m3-real.out" || true):$(jq '[.[] | length] | add' "$W/m3/updates.json")" \
  "1:0:$(( $(grep -c '^would set ' "$W/m3-dry.out") + $(grep -c '^would move ' "$W/m3-dry.out") ))"
if "$ROOT/scripts/itsm-seed.sh" --verify > "$W/m3-verify2.out" 2>&1; then rc=0; else rc=1; fi
check "--verify after it: exit 0, every record holds the data set's number and state, each number once" eq \
  "$rc:$(grep -c '^VERIFIED: ' "$W/m3-verify2.out")" "0:1"
check "the on-stage change: CHG0030014 once, in Assess (-3), approval requested (the data set gives it no approval row)" eq \
  "$(snap change_request | jq -r '[.[] | select(.number == "CHG0030014")] | "\(length) \(.[0].state) \(.[0].approval)"'):$(snap sysapproval_approver | jq -r --arg c "$(sysid change_request CHG0030014)" '[.[] | select(.sysapproval == $c) | .state] | join(",")')" \
  "1 -3 requested:"
admin_run "$W/m3-again.out" DRY=false
check "running the admin script again changes nothing" eq "$(jq -c . "$W/m3/updates.json"):$(grep -c '^done: 0 of ' "$W/m3-again.out")" "{}:1"
# reset between takes: a take moves the on-stage change one step on (the change model allows it), the reset cannot
# move it back over REST and an update with the rules on may recompute its approval; so itsm-reset.sh --servicenow
# first, then the admin script, then --verify. The closed incident refuses any update (ACL): the reset does not send it
c14="$(sysid change_request CHG0030014)"
check "a take moves CHG0030014 from Assess on, and REST cannot move it back (the change model)" eq \
  "$(api PATCH "change_request/$c14" '{"state":"-2"}'):$(api PATCH "change_request/$c14" '{"state":"-3"}')" "200:403"
i12="$(sysid incident INC0010012)"
check "the closed incident INC0010012 refuses any update on the instance-like mock (403 ACL)" eq \
  "$(snap incident | jq -r '.[] | select(.number == "INC0010012") | .state'):$(api PATCH "incident/$i12" '{"short_description":"x"}')" "7:403"
reqr="$(ctl requests | jq length)"
"$ROOT/scripts/itsm-reset.sh" --servicenow > "$W/m3-reset.out" 2>&1 && rc=0 || rc=1
check "the reset: exit 0, the closed incident named and not sent (no PATCH to it), no ACL refusal" eq \
  "$rc:$(grep -c '^inc:INC0010012: closed, as in the seed: not sent' "$W/m3-reset.out"):$(grep -c '1 closed incident(s) not sent' "$W/m3-reset.out"):$(ctl requests | jq --argjson n "$reqr" --arg i "$i12" '[.[$n:][] | select(startswith("PATCH /api/now/table/incident/" + $i))] | length'):$(grep -c 'ACL Exception' "$W/m3-reset.out" || true)" \
  "0:1:1:0:0"
admin_run "$W/m3-reset-admin.out" DRY=false
if "$ROOT/scripts/itsm-seed.sh" --verify > "$W/m3-verify3.out" 2>&1; then rc2=0; else rc2=1; fi
check "reset between takes: itsm-reset.sh --servicenow, then the admin script, then --verify: CHG0030014 back in Assess, VERIFIED" eq \
  "$(grep -c '^LEFT TO THE ADMIN SCRIPT: chg:CHG0030014' "$W/m3-reset.out"):$(grep -c '^set chg:CHG0030014 .*state: -2 -> -3' "$W/m3-reset-admin.out"):$rc2:$(snap change_request | jq -r '.[] | select(.number == "CHG0030014") | "\(.state) \(.approval)"')" \
  "1:1:0:-3 requested"
# a second take: the reset alone sends no change state (no refusal), names the change, and leaves it
check "a take moves CHG0030014 on again" eq "$(api PATCH "change_request/$c14" '{"state":"-2"}')" 200
"$ROOT/scripts/itsm-reset.sh" --servicenow > "$W/m3-reset-alone.out" 2>&1 && rc=0 || rc=1
check "the reset alone on the change-model mock: exit 0, no Check State Transition, CHG0030014 left to the admin script" eq \
  "$rc:$(grep -c 'Check State Transition' "$W/m3-reset-alone.out" || true):$(grep '^LEFT TO THE ADMIN SCRIPT:' "$W/m3-reset-alone.out"):$(snap change_request | jq -r '.[] | select(.number == "CHG0030014") | .state')" \
  "0:0:LEFT TO THE ADMIN SCRIPT: chg:CHG0030014:-2"
admin_run "$W/m3-reset-admin2.out" DRY=false
if "$ROOT/scripts/itsm-seed.sh" --verify > "$W/m3-verify3b.out" 2>&1; then rc2=0; else rc2=1; fi
check "then the admin script puts it back: VERIFIED" eq "$rc2" 0
# a true swap cycle: two demo changes hold each other's numbers (made through the mock's admin control, which keeps
# numbers unique, so in three steps)
make_swap() {
  local a b; a="$(sysid change_request CHG0030010)"; b="$(sysid change_request CHG0030011)"
  printf '[{"sys_id":"%s","fields":{"number":"X-SWAP"}},{"sys_id":"%s","fields":{"number":"CHG0030010"}},{"sys_id":"%s","fields":{"number":"CHG0030011"}}]' \
    "$a" "$b" "$a" | curl -sS -X POST "$SN_URL/mock/admin?table=change_request" --data-binary @- >/dev/null
}
check "the mock refuses an admin update that would duplicate a number (409)" eq \
  "$(printf '[{"sys_id":"%s","fields":{"number":"CHG0030011"}}]' "$(sysid change_request CHG0030010)" \
    | curl -sS -o /dev/null -w '%{http_code}' -X POST "$SN_URL/mock/admin?table=change_request" --data-binary @-)" "409"
make_swap
admin_run "$W/m3-swap-dry.out"
admin_run "$W/m3-swap-real.out" DRY=false
check "a swap cycle: DRY prints the same plan the real run makes (2 moves, then 2 sets), and the real run finishes it" eq \
  "$(sed -n -E 's/^would (move|set) /\1 /p' "$W/m3-swap-dry.out"):$(grep -c '^done: 2 of .* changed, 2 number move(s) first' "$W/m3-swap-real.out")" \
  "$(grep -E '^(move|set) ' "$W/m3-swap-real.out"):1"
check "the swap plan: both moved to temporary numbers before either gets its final number" eq \
  "$(grep -E '^(move|set) ' "$W/m3-swap-real.out" | cut -c1-4 | tr '\n' ' ')" "move move set  set  "
if "$ROOT/scripts/itsm-seed.sh" --verify > "$W/m3-verify4.out" 2>&1; then rc=0; else rc=1; fi
check "--verify after the swap: VERIFIED" eq "$rc" 0
# a stop between the phases: the first update of phase 2 refused (the 3rd update: 2 moves come first)
make_swap
admin_run "$W/m3-stop.out" DRY=false FAIL_UPDATE_AT=3
check "a refused update() stops the script: STOPPED in phase 2, not counted, not done listed, no done line" eq \
  "$(grep -c -E '^STOPPED in phase 2 \(final fields\) at chg:CHG00300(10|11) .*update\(\) refused' "$W/m3-stop.out"):$(grep -c '^so far: 2 of 2 number move(s), 0 of 2 record(s) set' "$W/m3-stop.out"):$(grep -c -E '^not done: (chg:CHG0030011 chg:CHG0030010|chg:CHG0030010 chg:CHG0030011)$' "$W/m3-stop.out"):$(grep -c '^done: ' "$W/m3-stop.out" || true)" \
  "1:1:1:0"
check "and leaves both on their temporary numbers; --verify says NOT VERIFIED" eq \
  "$(snap change_request | jq -r '[.[] | select(.number | startswith("DEMOTMP-")) | .number] | sort | join(" ")'):$("$ROOT/scripts/itsm-seed.sh" --verify 2>&1 | grep -c '^NOT VERIFIED')" \
  "DEMOTMP-CHG0030010 DEMOTMP-CHG0030011:1"
admin_run "$W/m3-rerun.out" DRY=false
if "$ROOT/scripts/itsm-seed.sh" --verify > "$W/m3-verify5.out" 2>&1; then rc=0; else rc=1; fi
check "the re-run finishes it (no move left, 2 set) and --verify says VERIFIED" eq \
  "$(grep -c '^move ' "$W/m3-rerun.out" || true):$(grep -c '^done: 2 of .* changed, 0 number move(s) first' "$W/m3-rerun.out"):$rc" "0:1:0"
kill "$MOCK3_PID" 2>/dev/null || true
export SN_URL="$P1_URL" ITSM_MANIFEST="$P1_MANIFEST"

echo "--- --check, and a refused call says ServiceNow's reason (no secret, no token, no write)"
writes() { ctl requests | jq '[.[] | select(test("^(POST|PATCH|PUT|DELETE) /api/"))] | length'; }
w0="$(writes)"
if "$ROOT/scripts/itsm-seed.sh" --check > "$W/check1.out" 2>&1; then rc=0; else rc=1; fi
check "--check on a healthy instance: exit 0, 12 tables OK (with sys_user_group), the change group found" eq \
  "$rc:$(grep -c ' OK$' "$W/check1.out"):$(grep -c 'change group  *found (Change Management)' "$W/check1.out")" "0:12:1"
check "--check writes nothing" eq "$(writes)" "$w0"
if SN_CHANGE_GROUP="No Such Group" "$ROOT/scripts/itsm-seed.sh" --check > "$W/check4.out" 2>&1; then rc=0; else rc=1; fi
check "--check fails when the configured change group is not on the instance" eq \
  "$rc:$(grep -c "change group  *not found (No Such Group)" "$W/check4.out")" "1:1"
if SN_CHANGE_GROUP=none "$ROOT/scripts/itsm-seed.sh" --check > "$W/check5.out" 2>&1; then rc=0; else rc=1; fi
check "--check with SN_CHANGE_GROUP=none skips sys_user_group" eq \
  "$rc:$(grep -c ' OK$' "$W/check5.out"):$(grep -c 'sys_user_group\|change group' "$W/check5.out")" "0:11:0"
WRONG='wr0ng-Secret-7Q2x'
if SN_CLIENT_SECRET="$WRONG" "$ROOT/scripts/itsm-seed.sh" --check > "$W/check2.out" 2>&1; then rc=0; else rc=1; fi
check "a refused token request prints the token endpoint's error and error_description" eq \
  "$rc:$(grep -c 'token request refused (status 401) (reason: access_denied: access_denied)' "$W/check2.out")" "1:1"
check "and not the secret" bash -c "! grep -qF '$WRONG' '$W/check2.out'"
ctl "deny?table=sys_user" >/dev/null
if "$ROOT/scripts/itsm-seed.sh" --check > "$W/check3.out" 2>&1; then rc=0; else rc=1; fi
check "--check names the refused table with the Table API's error.message, the others OK" eq \
  "$rc:$(grep -c 'sys_user  *status 403 (reason: Operation Failed: insufficient rights)' "$W/check3.out"):$(grep -c ' OK$' "$W/check3.out")" "1:1:11"
if ITSM_MANIFEST="$W/fresh/manifest.json" "$ROOT/scripts/itsm-seed.sh" > "$W/refused.out" 2>&1; then rc=0; else rc=1; fi
check "the seed stops at the users with the reason" eq \
  "$rc:$(grep -c 'GET sys_user failed (status 403) (reason: Operation Failed: insufficient rights)' "$W/refused.out")" "1:1"
check "the refused runs wrote nothing" eq "$(writes)" "$w0"
check "no header, token or body in the refused output" bash -c \
  "! grep -h -i -E 'authorization|bearer|access_token|\"result\"|\"status\"' '$W/check2.out' '$W/check3.out' '$W/refused.out'"
echo "--- the reason never shows a credential; --check trusts only a Table API answer; an unknown flag runs nothing"
# sn_reason and seed_check on their own (the script is sourced; no network): an instance that echoes credentials
U="$W/unit"; mkdir -p "$U"
unit() {  # unit <bash code>: runs with the seed's functions, a private SN_WORK and known fake credentials
  env SN_CLIENT_SECRET='Sec-ret+[x]*9' SN_PASSWORD='pw-Zq81' UNIT_WORK="$U" ITSM_DATA_DIR="${UNIT_DATA:-$ROOT/apps/mcp-servers/itsm/sn-common/src/main/resources/itsm-data}" \
    bash -c '. "$1/scripts/itsm-seed.sh"; SN_WORK="$UNIT_WORK"; set +e; '"$1" _ "$ROOT" 2>&1 || true
}
printf 'Authorization: Bearer tok-ABCDEF0123456789\n' > "$U/auth"
filler="$(printf '%0290d' 0)"
jq -n --arg f "$filler" '{error:{message:($f + "Sec-ret+[x]*9 and more"), detail:"token tok-ABCDEF0123456789, basic cGFzc3dvcmQ6eA== pw-Zq81"}}' > "$U/resp"
out="$(unit 'sn_reason')"
check "a secret echoed across the 300-character cut is not printed, not even in part" bash -c \
  "! grep -qF 'Sec-ret' <<<'$out' && grep -qF '***' <<<'$out'"
jq -n '{error:{message:"echo tok-ABCDEF0123456789 / pw-Zq81", detail:null}}' > "$U/resp"
out="$(unit 'sn_reason')"
check "an echoed bearer token and password are masked" eq "$out" " (reason: echo *** / ***)"
printf 'Authorization: Basic dXNlcjpwYXNz\n' > "$U/auth"
jq -n '{error:{message:"header was Authorization: Basic dXNlcjpwYXNz", detail:null}}' > "$U/resp"
check "an echoed basic credential is masked" eq "$(unit 'sn_reason')" " (reason: header was Authorization: Basic ***)"
jq -n '{error:"invalid_client", error_description:"client secret Sec-ret+[x]*9 is wrong"}' > "$U/resp"
check "the token endpoint's text is masked too" eq "$(unit 'sn_reason')" " (reason: invalid_client: client secret *** is wrong)"
# --check with a stub transport: an HTML page with 200, a refusal, then a connection failure
out="$(unit 'sn_init() { :; }; sn() { printf "<html>sign in</html>" > "$SN_WORK/resp"; echo 200; }; seed_check; echo "rc=$?"')"
check "--check: a 200 HTML page is not OK" eq "$(grep -c ' OK$' <<<"$out"):$(grep -c 'not a Table API answer' <<<"$out"):$(tail -1 <<<"$out")" "0:12:rc=1"
rm -f "$U/n"
out="$(unit 'sn_init() { :; }; sn() { echo x >> "$SN_WORK/n"; if [ "$(wc -l < "$SN_WORK/n")" -eq 1 ]; then echo "{\"error\":{\"message\":\"first refusal\"}}" > "$SN_WORK/resp"; echo 403; else echo 000; fi; }; seed_check')"
check "--check: no reason left over from the previous table after a connection failure" eq \
  "$(grep -c 'first refusal' <<<"$out"):$(grep -c 'status 000$' <<<"$out")" "1:11"
mkdir -p "$W/nodata"
out="$(UNIT_DATA="$W/nodata" unit 'sn_init() { echo SN_INIT; }; seed_check; echo "rc=$?"')"
check "--check stops when the CI classes cannot be read (before any request)" bash -c \
  "grep -q 'cannot read the CI classes' <<<'$out' && ! grep -q SN_INIT <<<'$out'"
apireq() { ctl requests | jq '[.[] | select(test("/api/|oauth_token"))] | length'; }
r0="$(apireq)"
if "$ROOT/scripts/itsm-seed.sh" --chek > "$W/badflag.out" 2>&1; then rc=0; else rc=$?; fi
check "a mistyped flag stops with usage (exit 2) and sends nothing" eq \
  "$rc:$(grep -c '^usage:' "$W/badflag.out"):$(( $(apireq) - r0 ))" "2:1:0"
check "no secret or token in any script output" bash -c "! grep -h -i -E 'mock:mock|client_secret|Bearer [0-9a-f]{8}' '$W'/*.out"
echo "itsm-seed-test: $pass checks passed$([ "$skipped" = 0 ] || echo ", $skipped skipped")"
