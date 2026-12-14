#!/usr/bin/env bash
# Test (no cluster, no Keycloak, no gateway): the desk's tool roles in both realms.
#  1 scripts/itsm-identities.sh roles against a stub Keycloak admin API (curl) and a stub oc: in realm msg it creates
#    and grants tool:search_articles (and the msg-desk-agent ceiling); in realm parasol it creates and grants
#    tool:search_articles next to the earlier tool:search_knowledge and adds search_articles to the claims agent's
#    ceiling, with no DELETE, no package-ops and no other ceiling.
#  2 scripts/evidence/itsm-permissions.sh against a stub gateway (mcp-list.sh, agent-token.sh) and a stub broker log:
#    both realms expect get_article + search_articles on sn-knowledge (realm parasol: no package-ops); a gateway that
#    drops search_articles fails, and so does a broker tool conflict for a desk server.
# The stub directory comes FIRST on PATH by absolute path, so the real oc and curl are never reached.
# Usage: scripts/test/itsm-desk-roles-test.sh     (needs jq)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
command -v jq >/dev/null || { echo "jq is required" >&2; exit 2; }
W="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/itsm-desk-roles-test.XXXXXX")" && pwd -P)"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/repo/scripts/evidence" "$W/repo/gitops/envs/secured" "$W/state"
cp "$ROOT/scripts/itsm-identities.sh" "$ROOT/scripts/keycloak-admin.sh" "$ROOT/scripts/itsm-realm.sh" "$W/repo/scripts/"
cp "$ROOT/scripts/evidence/itsm-permissions.sh" "$ROOT/scripts/evidence/itsm-lib.sh" "$W/repo/scripts/evidence/"
export STATE="$W/state"

# --- stubs ---------------------------------------------------------------------------------------------------
cat > "$W/bin/oc" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "get ingresses.config/cluster -o jsonpath={.spec.domain}") echo apps.example.test ;;
  "get dns cluster -o jsonpath={.spec.baseDomain}") echo example.test ;;
  extract*) echo stub-password ;;
  "-n mcp-system logs deploy/mcp-gateway") cat "$STATE/broker.log" ;;
  *) echo "stub oc: unexpected: $*" >&2; exit 99 ;;
esac
EOF
# Keycloak admin API: every write is logged as "<METHOD> <path> <body>"; lookups answer as if everything exists
cat > "$W/bin/curl" <<'EOF'
#!/usr/bin/env bash
method=GET url="" body="" wcode="" data=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method=$2; shift ;;
    -d) data=$2; shift ;;
    --data-urlencode) data="$data&$2"; shift ;;
    -w) wcode=1; shift ;;
    -H|-o) shift ;;
    -G|-s|-k|-sk) ;;
    http*) url=$1 ;;
  esac; shift
done
[ "$data" = @- ] && data="$(cat)"
path="${url#https://sso.apps.example.test}"
case "$path" in
  */protocol/openid-connect/token) echo '{"access_token":"stub"}'; exit 0 ;;
esac
if [ -n "$wcode" ]; then
  echo "$method $path $(jq -c . <<<"$data" 2>/dev/null || echo "$data")" >> "$STATE/writes.log"
  case "$method" in POST) case "$path" in */roles) printf 201 ;; *) printf 204 ;; esac ;; *) printf 204 ;; esac
  exit 0
fi
case "$path" in
  */groups) g="$(sed -n 's/.*search=\([^&]*\).*/\1/p' <<<"$data")"; echo "[{\"name\":\"$g\",\"id\":\"g-$g\"}]" ;;
  */clients) c="$(sed -n 's/.*clientId=\([^&]*\).*/\1/p' <<<"$data")"; echo "[{\"id\":\"c-${c//\//_}\"}]" ;;
  */roles/*) r="${path##*/roles/}"; r="${r//%3A/:}"; echo "{\"id\":\"r-$r\",\"name\":\"$r\"}" ;;
  *) echo "stub curl: unexpected GET $path" >&2; exit 99 ;;
esac
EOF
cat > "$W/repo/scripts/agent-token.sh" <<'EOF'
#!/usr/bin/env bash
echo "token-$1"
EOF
# the gateway: tools/list per virtual server from $STATE/gateway.<realm> ("<server> <tools...>", same for both people
# except the change manager's extra tools, which this test does not vary)
cat > "$W/repo/scripts/evidence/mcp-list.sh" <<'EOF'
#!/usr/bin/env bash
s="${3#itsm-secured/}" u="${2#token-}"
awk -v s="$s" -v u="$u" '($1==s && ($2==u || $2=="*")) {for (i=3;i<=NF;i++) print $i}' "$STATE/gateway" | sort
EOF
chmod +x "$W/bin/oc" "$W/bin/curl" "$W/repo/scripts/agent-token.sh" "$W/repo/scripts/evidence/mcp-list.sh"
export PATH="$W/bin:$PATH" KEYCLOAK_ADMIN_USER=stub KEYCLOAK_ADMIN_PASSWORD=stub

realm() { echo "ITSM_REALM=$1" > "$W/repo/gitops/envs/secured/itsm-realm.env"; }
pass=0 out="" rc=0
check() { local what="$1"; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $what"; else echo "FAIL $what"; echo "$out" | sed 's/^/     | /'; exit 1; fi; }
wrote() { grep -qF -- "$1" "$STATE/writes.log"; }
not_wrote() { ! grep -qF -- "$1" "$STATE/writes.log"; }

# --- 1 itsm-identities.sh roles --------------------------------------------------------------------------------
for r in msg parasol; do
  realm $r; : > "$STATE/writes.log"
  rc=0; out="$(bash "$W/repo/scripts/itsm-identities.sh" roles 2>&1)" || rc=$?
  cp "$STATE/writes.log" "$STATE/writes.$r.log"
  check "$r roles: exit 0" [ "$rc" -eq 0 ]
done
cp "$STATE/writes.msg.log" "$STATE/writes.log"
check "msg: creates tool:search_articles on sn-knowledge" wrote 'POST /admin/realms/msg/clients/c-itsm-secured_sn-knowledge/roles {"name":"tool:search_articles"}'
check "msg: grants itsm-readers search_articles + get_article" wrote 'POST /admin/realms/msg/groups/g-itsm-readers/role-mappings/clients/c-itsm-secured_sn-knowledge [{"id":"r-tool:search_articles","name":"tool:search_articles"},{"id":"r-tool:get_article","name":"tool:get_article"}]'
check "msg: ceiling of msg-desk-agent gets search_articles" wrote 'POST /admin/realms/msg/clients/c-msg-desk-agent/scope-mappings/clients/c-itsm-secured_sn-knowledge [{"id":"r-tool:search_articles"'
check "msg: no tool:search_knowledge anywhere" not_wrote 'search_knowledge'
check "msg: package-ops provisioned" wrote 'c-itsm-secured_package-ops/roles'
cp "$STATE/writes.parasol.log" "$STATE/writes.log"
check "parasol: every write goes to realm parasol" bash -c '! grep -v " /admin/realms/parasol/" "$1"' _ "$STATE/writes.log"
check "parasol: creates tool:search_articles on sn-knowledge" wrote 'POST /admin/realms/parasol/clients/c-itsm-secured_sn-knowledge/roles {"name":"tool:search_articles"}'
check "parasol: sn-knowledge keeps tool:search_knowledge" wrote 'POST /admin/realms/parasol/clients/c-itsm-secured_sn-knowledge/roles {"name":"tool:search_knowledge"}'
check "parasol: itsm-readers granted search_knowledge + search_articles + get_article" wrote 'POST /admin/realms/parasol/groups/g-itsm-readers/role-mappings/clients/c-itsm-secured_sn-knowledge [{"id":"r-tool:search_knowledge","name":"tool:search_knowledge"},{"id":"r-tool:search_articles","name":"tool:search_articles"},{"id":"r-tool:get_article","name":"tool:get_article"}]'
check "parasol: claims agent ceiling gets exactly search_articles on sn-knowledge" wrote 'POST /admin/realms/parasol/clients/c-parasol-claims-agent/scope-mappings/clients/c-itsm-secured_sn-knowledge [{"id":"r-tool:search_articles","name":"tool:search_articles"}]'
check "parasol: one ceiling write only" [ "$(grep -c scope-mappings "$STATE/writes.log")" = 1 ]
check "parasol: nothing removed (no DELETE)" not_wrote 'DELETE '
check "parasol: no package-ops" not_wrote 'package-ops'

# --- 2 itsm-permissions.sh -------------------------------------------------------------------------------------
gateway() {  # gateway <knowledge tools for both people> [package-ops on|off]
  { echo "sn-incident lena add_work_note create_incident get_incident search_incidents"
    echo "sn-incident omar add_work_note create_incident get_incident resolve_incident search_incidents"
    echo "sn-change * create_change_request get_change list_recent_changes start_change_implementation"
    echo "sn-knowledge * $1"
    echo "sn-cmdb * get_ci get_ci_relationships"
    echo "service-health * get_service_health"
    if [ "${2:-on}" = on ]; then
      echo "package-ops lena get_shipment get_shipment_impact list_customer_notices"
      echo "package-ops omar get_shipment get_shipment_impact list_customer_notices send_customer_notice"
    fi; } > "$STATE/gateway"
}
broker() {  # broker [conflict]: one connection per desk server; with "conflict", sn-knowledge's is refused
  : > "$STATE/broker.log"
  for s in sn-incident sn-change sn-knowledge sn-cmdb service-health package-ops; do
    echo "time=t level=INFO msg=\"upstream negotiated\" component=broker name=itsm-secured/$s upstream=itsm-secured/$s::$s.itsm.mcp.local" >> "$STATE/broker.log"
  done
  [ "${1:-}" = conflict ] && echo 'time=t level=ERROR msg="tool conflict detected" "upstream mcp server"=itsm-secured/sn-knowledge::sn-knowledge.itsm.mcp.local error="conflicting tools discovered. conflicting tool names [search_articles]"' >> "$STATE/broker.log"
  return 0
}
perms() { rc=0; out="$(bash "$W/repo/scripts/evidence/itsm-permissions.sh" 2>&1)" || rc=$?; }

realm msg; gateway "get_article search_articles"; broker; perms
check "msg, gateway as the table: exit 0" [ "$rc" -eq 0 ]
realm msg; gateway "get_article"; broker; perms
check "msg, search_articles missing: fails" [ "$rc" -ne 0 ]
realm msg; gateway "get_article search_articles"; broker conflict; perms
check "msg, broker conflict on sn-knowledge: fails" [ "$rc" -ne 0 ]
check "msg, broker conflict: names the server and tool" grep -q 'FAIL sn-knowledge .*conflict \[search_articles\]' <<<"$out"
realm parasol; gateway "get_article search_articles" off; broker; perms
check "parasol, knowledge search and no package-ops: exit 0" [ "$rc" -eq 0 ]
realm parasol; gateway "get_article" off; broker; perms
check "parasol, search_articles missing: fails" [ "$rc" -ne 0 ]
echo "$pass checks passed"
