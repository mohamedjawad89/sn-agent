#!/usr/bin/env bash
# showroom-framing.sh [--revert]
# Lets the Showroom cockpit frame the platform consoles (Keycloak, OpenShift console, Argo CD,
# OpenShift AI, MLflow) by rewriting two response headers on the default IngressController:
#   - delete X-Frame-Options
#   - set Content-Security-Policy to "frame-ancestors 'self' https://<showroom host>"
# This replaces every routed app's own CSP on this cluster with "only this cluster and the Showroom
# may frame me" (lab-only trade-off). OpenShift AI and MLflow are routed through the router too
# (Route data-science-gateway, reencrypt), so they are covered. Passthrough routes (oauth-openshift)
# are not: sign in to a console once in a normal browser tab, then its framed tab reuses the session.
# The install runs it only with FRAME_CONSOLES=1 (install.env). Idempotent; the router pods roll once on the first apply.
# --revert removes all header actions of the default router, also ones that somebody else set.
set -euo pipefail
if [ "${1:-}" = "--revert" ]; then
  # Says "removed" only when the router's settings were read again and hold no header action.
  actions() { oc get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.spec.httpHeaders.actions}'; }
  now="$(actions)" || { echo "showroom framing: the router's settings cannot be read; nothing removed" >&2; exit 1; }
  [ -n "$now" ] || { echo "showroom framing: the router has no header actions; nothing to remove"; exit 0; }
  oc patch ingresscontroller default -n openshift-ingress-operator --type=json \
    -p '[{"op":"remove","path":"/spec/httpHeaders/actions"}]' >/dev/null || { echo "showroom framing: the removal failed; the header actions may still be there" >&2; exit 1; }
  now="$(actions)" || { echo "showroom framing: the removal was accepted, but the settings cannot be read again: check them" >&2; exit 1; }
  [ -z "$now" ] || { echo "showroom framing: NOT removed, the router still has header actions" >&2; exit 1; }
  echo "showroom framing: header actions removed"; exit 0
fi
DOMAIN=$(oc get ingresses.config cluster -o jsonpath='{.spec.domain}')
SHOWROOM="https://showroom-desk-guide.${DOMAIN}"
oc patch ingresscontroller default -n openshift-ingress-operator --type=merge -p "$(cat <<JSON
{"spec":{"httpHeaders":{"actions":{"response":[
  {"name":"X-Frame-Options","action":{"type":"Delete"}},
  {"name":"Content-Security-Policy","action":{"type":"Set","set":{"value":"frame-ancestors 'self' ${SHOWROOM}"}}}
]}}}}
JSON
)"
echo "showroom framing: consoles may be framed by ${SHOWROOM}"
