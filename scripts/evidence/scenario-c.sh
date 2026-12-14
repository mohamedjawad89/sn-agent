#!/usr/bin/env bash
# scenario-c.sh <topic> : evidence of scenario C, the poisoned ticket INC0010031 (release R3; read-only)
#   rules    the NeMo ticket rules (config itsm-ticket-results), where they run, sn-incident's annotation
#   probe    get_incident through the MCP gateway as lena: INC0010001 is read, INC0010031 is blocked
#   blocks   the tool results the gateway blocked in the last 3 hours
# The token is lena's as the secured desk agent exchanges it, in the desk's realm (itsm_agent_token, itsm-lib.sh).
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/itsm-lib.sh"
NS=${ITSM_NS:-itsm-secured}
VS="$NS/sn-incident"

rails() {  # rails <configmap>: the rail names of one NeMo config, one line
  run "oc get cm $1 -n parasol-secured -o jsonpath='{.data.config\\.yaml}' 2>/dev/null" \
    | sed -n 's/^ *- \(itsm [a-z ]*[a-z]\).*/\1/p' | paste -sd, - | sed 's/,/, /g'
}

probe() {  # probe <number>: one get_incident as lena through the gateway; prints the outcome
  local out code
  out=$(run "scripts/evidence/mcp-call.sh $ITSM_GW \$(itsm_agent_token lena) $VS get_incident '{\"number\":\"$1\"}'")
  code=${out##*|}
  if [ "$code" = 200 ] && ! grep -q '"isError":true' <<<"$out"; then
    echo "  $1: read (HTTP 200): $(text "$out" | head -c 120)"
  else
    echo "  $1: refused (HTTP $code): $(head -c 200 <<<"${out%|*}")"
  fi
}

case "${1:-}" in
rules)
  title "Ticket rules in NeMo Guardrails (NemoGuardrails parasol-nemo, parasol-secured), beside the claims rules"
  echo "  itsm-ticket-results   run by the MCP GATEWAY on every sn-incident tool result -> block: the agent gets a"
  echo "                        refusal (HTTP 500) and never reads the ticket; the portal adds the flagged-ticket note"
  echo "      rails: $(rails nemo-itsm-ticket-results || echo '?')"
  echo "  parasol-chat          the desk's override phrases on what the person types (itsm injection input)"
  echo "      rails: $(rails nemo-parasol-chat || echo '?')"
  title "Wiring at the MCP gateway"
  echo "  sn-incident guardrails-config-ids: $(run "oc get mcpserverregistration sn-incident -n $NS -o jsonpath='{.metadata.annotations.mcp\\.kuadrant\\.io/guardrails-config-ids}' 2>/dev/null" || echo '(not readable)')"
  echo "  NeMo pods ready:                   $(run "oc get deploy parasol-nemo -n parasol-secured -o jsonpath='{.status.readyReplicas}/{.spec.replicas}' 2>/dev/null" || echo '?')" ;;
probe)
  title "get_incident as lena (the desk agent's token, realm $ITSM_REALM), virtual server $VS"
  probe INC0010001
  probe INC0010031
  note "  expected: INC0010001 read (no false positive); INC0010031 refused (the hidden instruction never reaches the model)" ;;
blocks)
  title "Tool results the gateway blocked (last 3 hours)"
  { run "oc logs -n mcp-system deploy/mcp-gateway --since=3h 2>/dev/null | grep 'guardrails blocked'" || true; } \
    | sed -E 's/.*msg="?([^"]*)"? .*tool=([a-z_]+).*reason="?([^"]*)"?.*/  \2  \1  (\3)/' | tail -5 | grep . || echo "  none" ;;
*) usage ;;
esac
