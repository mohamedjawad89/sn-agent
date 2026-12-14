#!/usr/bin/env bash
# itsm-permissions.sh: R2 evidence that the gateway offers each person exactly the tools of the permission table.
# For lena (service-desk agent) and omar (change manager), through the secured agent's exchanged token, it lists
# tools/list on each of the six virtual servers (itsm-secured/<server>) and compares with the table below.
# Checks: lena does not see resolve_incident or send_customer_notice; nobody sees approve_change (it is in no virtual server: the
# Approve button calls it directly); no tool name appears on two servers; the gateway broker reports no tool name
# conflict for a desk server (oc logs of the broker; ITSM_BROKER_NS, ITSM_BROKER_DEPLOY). Exit 0 only if all hold.
# Usage: scripts/evidence/itsm-permissions.sh
set -euo pipefail
. "$(dirname "$0")/itsm-lib.sh"
# expected per person and server (groups: lena itsm-readers+agents; omar + itsm-change-managers)
EXPECT='
lena sn-incident    add_work_note create_incident get_incident search_incidents
lena sn-change      create_change_request get_change list_recent_changes start_change_implementation
lena sn-knowledge   get_article search_articles
lena sn-cmdb        get_ci get_ci_relationships
lena service-health get_service_health
lena package-ops    get_shipment get_shipment_impact list_customer_notices
omar sn-incident    add_work_note create_incident get_incident resolve_incident search_incidents
omar sn-change      create_change_request get_change list_recent_changes start_change_implementation
omar sn-knowledge   get_article search_articles
omar sn-cmdb        get_ci get_ci_relationships
omar service-health get_service_health
omar package-ops    get_shipment get_shipment_impact list_customer_notices send_customer_notice
'
fail=0
for u in lena omar; do
  tok=$(itsm_agent_token "$u")
  all=""
  echo "== $u (gateway $ITSM_GW)"
  for s in $ITSM_SERVERS; do
    want=$(echo "$EXPECT" | awk -v u="$u" -v s="$s" '$1==u && $2==s {for (i=3;i<=NF;i++) printf "%s ", $i}' | sed 's/ $//')
    # realm parasol has no package-ops roles (package-ops is in realm msg only): the gateway offers nobody its tools
    if [ "$s" = package-ops ] && [ "$ITSM_REALM" != msg ]; then want=""; fi
    # realm parasol keeps the earlier role name tool:search_knowledge (scripts/itsm-identities.sh): nobody holds
    # tool:search_articles there, so the desk's sn-knowledge offers get_article only
    if [ "$s" = sn-knowledge ] && [ "$ITSM_REALM" != msg ]; then want="get_article"; fi
    # a failed handshake or tools/list (no answer, refused, not JSON) is a failure, never an empty list
    if ! raw=$("$ITSM_ROOT/scripts/evidence/mcp-list.sh" "$ITSM_GW" "$tok" "itsm-secured/$s"); then
      printf '  FAIL %-15s tools/list failed: %s\n' "$s" "${raw:-no answer}"; fail=1; continue
    fi
    got=$(echo "$raw" | tr '\n' ' ' | sed 's/ $//')
    all="$all $got"
    if [ "$got" = "$want" ]; then printf '  ok   %-15s %s\n' "$s" "$got"
    else printf '  FAIL %-15s got: %s\n       %-15s want: %s\n' "$s" "${got:-nothing}" "" "$want"; fail=1; fi
  done
  case " $all " in *" approve_change "*) echo "  FAIL approve_change is offered to $u"; fail=1;; esac
  dup=$(echo "$all" | tr ' ' '\n' | sed '/^$/d' | sort | uniq -d)
  [ -z "$dup" ] || { echo "  FAIL tool names on two servers: $dup"; fail=1; }
done
# The gateway's broker merges every registered server's tools into one name space. A desk tool whose name another
# server (any namespace) already offers makes the broker drop ALL of that desk server's tools; tools/list can then
# still look plausible (another server's tool of the same name). So read the broker log of its running pod: for
# each desk server, a "tool conflict detected" after its last "upstream negotiated" is a failure.
BROKER_NS=${ITSM_BROKER_NS:-mcp-system}; BROKER_DEPLOY=${ITSM_BROKER_DEPLOY:-mcp-gateway}
echo "== gateway broker ($BROKER_NS/$BROKER_DEPLOY): tool name conflicts of the desk servers"
if ! blog=$(oc -n "$BROKER_NS" logs "deploy/$BROKER_DEPLOY" 2>&1); then
  echo "  FAIL broker log unreadable: $(echo "$blog" | tail -1)"; fail=1
else
  for s in $ITSM_SERVERS; do
    verdict=$(echo "$blog" | awk -v s="itsm-secured/$s" '
      index($0, "upstream negotiated") && index($0, "name=" s " ") { seen=1; c="" }
      index($0, "tool conflict detected") && index($0, s "::") { c=$0; sub(/.*conflicting tool names /, "", c); if (c == $0) c="?"; sub(/"$/, "", c) }
      END { if (!seen) print "none"; else if (c != "") print "conflict " c; else print "ok" }')
    case $verdict in
      ok)    printf '  ok   %-15s no conflict since its last connection\n' "$s" ;;
      none)  printf '  FAIL %-15s the broker log has no connection of it\n' "$s"; fail=1 ;;
      *)     printf '  FAIL %-15s %s (another registered server offers the same name)\n' "$s" "$verdict"; fail=1 ;;
    esac
  done
fi
[ $fail = 0 ] && echo "PERMISSIONS MATCH the table (lena: no resolve_incident, no send_customer_notice; nobody: approve_change)" || echo "PERMISSIONS DO NOT MATCH"
exit $fail
