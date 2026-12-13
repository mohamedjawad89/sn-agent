#!/usr/bin/env bash
# itsm-permissions.sh: R2 evidence that the gateway offers each person exactly the tools of the permission table.
# For lena (service-desk agent) and omar (change manager), through the secured agent's exchanged token, it lists
# tools/list on each of the six virtual servers (itsm-secured/<server>) and compares with the table below.
# Checks: lena does not see resolve_incident or send_customer_notice; nobody sees approve_change (it is in no virtual server: the
# Approve button calls it directly); no tool name appears on two servers. Exit 0 only if every list matches.
# Usage: scripts/evidence/itsm-permissions.sh
set -euo pipefail
. "$(dirname "$0")/itsm-lib.sh"
# expected per person and server (groups: lena itsm-readers+agents; omar + itsm-change-managers)
EXPECT='
lena sn-incident    add_work_note create_incident get_incident search_incidents
lena sn-change      create_change_request get_change list_recent_changes start_change_implementation
lena sn-knowledge   get_article search_knowledge
lena sn-cmdb        get_ci get_ci_relationships
lena service-health get_service_health
lena package-ops    get_shipment get_shipment_impact list_customer_notices
omar sn-incident    add_work_note create_incident get_incident resolve_incident search_incidents
omar sn-change      create_change_request get_change list_recent_changes start_change_implementation
omar sn-knowledge   get_article search_knowledge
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
[ $fail = 0 ] && echo "PERMISSIONS MATCH the table (lena: no resolve_incident, no send_customer_notice; nobody: approve_change)" || echo "PERMISSIONS DO NOT MATCH"
exit $fail
