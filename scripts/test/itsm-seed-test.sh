#!/usr/bin/env bash
# WP15 test: itsm-seed.sh, itsm-reset.sh --servicenow and itsm-cleanup.sh against sn-mock (no instance, no
# real credentials). Starts the mock (java, port SN_MOCK_PORT, default 18080) with untagged records of "someone
# else" preloaded, then checks: counts after seed; state after reset equals seed; zero manifest records after
# cleanup; the untagged records unchanged throughout.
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
java -cp "$ITSM/sn-mock/target/classes:$(cat "$W/cp")" desk.itsm.mock.SnMock "$PORT" --foreign > "$W/mock.log" 2>&1 &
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
foreign() { for t in incident change_request; do snap $t | jq -c '[.[] | select(.correlation_id != "DEMO-ITSM")]'; done; }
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
"$ROOT/scripts/itsm-cleanup.sh" --yes > "$W/partial-clean.out"
check "cleanup removes the partial records and the manifest" eq \
  "$(count cmdb_ci):$(count cmdb_rel_ci):$([ -e "$ITSM_MANIFEST" ] && echo present || echo gone)" "0:0:gone"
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

echo "--- cleanup"
"$ROOT/scripts/itsm-cleanup.sh" > "$W/dry.out"
tail -1 "$W/dry.out"
check "the basic-authentication fallback reaches the instance too" bash -c \
  "SN_AUTH=basic SN_USER=mock SN_PASSWORD=mock '$ROOT/scripts/itsm-cleanup.sh' | tail -1 | grep -q 'would be deleted'"
check "dry run deletes nothing" eq "$(count incident):$(count change_request):$(count cmdb_ci)" "22:12:6"
check "a seeded incident someone untagged" eq "$(api PATCH "incident/$(sysid incident INC0010005)" '{"correlation_id":"TAKEN-OVER"}')" 200
"$ROOT/scripts/itsm-cleanup.sh" --yes | tee "$W/clean.out"
check "only the untagged one stays in the manifest" eq "$(jq -r '[.records[].key] | join(",")' "$ITSM_MANIFEST")" "inc:INC0010005"
check "it was kept on the instance" eq "$(sysid incident INC0010005 | wc -c | tr -d ' ')" 33
check "every other manifest record is gone" eq "$(count change_request):$(count kb_knowledge):$(count cmdb_rel_ci):$(count cmdb_ci)" "2:0:0:0"
check "approval rows: only the one added during the run is left" eq "$(count sysapproval_approver)" 1
check "incidents left: foreign, taken over, made in the demo" eq "$(count incident)" 3
api PATCH "incident/$(sysid incident INC0010005)" '{"correlation_id":"DEMO-ITSM"}' >/dev/null
"$ROOT/scripts/itsm-cleanup.sh" --yes > "$W/clean2.out"
check "zero manifest records after cleanup (manifest removed)" eq "$([ -e "$ITSM_MANIFEST" ] && echo present || echo gone)" gone
check "foreign records unchanged by cleanup" eq "$(foreign | jq -c 'map(select(.short_description != "made in the demo"))')" \
  "$(echo "$foreign_before" | jq -c .)"
check "no secret or token in any script output" bash -c "! grep -h -i -E 'mock:mock|client_secret|Bearer [0-9a-f]{8}' '$W'/*.out"
echo "itsm-seed-test: $pass checks passed"
