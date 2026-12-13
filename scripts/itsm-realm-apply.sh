#!/usr/bin/env bash
# itsm-realm-apply.sh: point the service desk at the realm the ONE setting names, after it was changed.
# The setting: ITSM_REALM=parasol|msg in gitops/envs/secured/itsm-realm.env (README, "Desk realm").
# Order: 1 change that line, commit and push it to the branch the cluster tracks; 2 let Argo CD sync env-secured
# (the secured portal reads the realm from ConfigMap itsm-realm); 3 run this script. Switching back: the same with
# parasol. Realm parasol itself is never changed by a switch to msg, and the realm msg stays when switching back.
# This script: checks the live ConfigMap matches the file, writes the portal login Secret for that realm
# (scripts/portal-oidc-client.sh), creates the desk groups, users and grants in it (scripts/itsm-identities.sh all),
# then restarts both portals so they log in against it. Then: scripts/itsm-smoke.sh free|secured.
set -euo pipefail
here="$(dirname "$0")"
# shellcheck source=itsm-realm.sh
. "$here/itsm-realm.sh"
echo "desk realm (gitops/envs/secured/itsm-realm.env): $ITSM_REALM"
live="$(oc get configmap itsm-realm -n parasol-secured -o jsonpath='{.data.ITSM_REALM}' 2>/dev/null || true)"
if [ "$live" != "$ITSM_REALM" ]; then
  echo "the secured portal still has ITSM_REALM=${live:-unset} (ConfigMap parasol-secured/itsm-realm): commit and push" >&2
  echo "the file, let Argo CD sync env-secured, then run this again" >&2
  exit 1
fi
"$here/portal-oidc-client.sh"
"$here/itsm-identities.sh" all
for ns in parasol-free parasol-secured; do
  if oc get deploy portal -n "$ns" >/dev/null 2>&1; then
    oc rollout restart deploy/portal -n "$ns" >/dev/null && echo "restarted portal in $ns"
    oc rollout status deploy/portal -n "$ns" --timeout=300s || echo "portal in $ns not ready yet: oc get pods -n $ns" >&2
  fi
done
echo "DONE: the desk uses realm $ITSM_REALM. Check it: scripts/itsm-smoke.sh free; scripts/itsm-smoke.sh secured"
