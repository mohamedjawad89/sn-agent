#!/usr/bin/env bash
# itsm-realm-apply.sh: point the service desk at the realm the ONE setting names, after it was changed.
# The setting: ITSM_REALM=parasol|msg in gitops/envs/secured/itsm-realm.env (README, "Desk realm").
# Order: 1 change that line, commit and push it to the branch the cluster tracks; 2 let Argo CD sync env-secured
# (the secured portal reads the realm from ConfigMap itsm-realm); 3 run this script. Switching back: the same with
# parasol. Then: scripts/itsm-smoke.sh free|secured.
#
# Realm parasol is never changed by this script, in either direction:
#   to msg:     first saves the portal login Secret parasol-portal-oidc (the parasol one) as parasol-portal-oidc-parasol
#               in parasol-free and parasol-secured (contents never printed); then provisions realm msg only: its portal
#               client into parasol-portal-oidc (scripts/portal-oidc-client.sh) and the desk groups, users and grants
#               (scripts/itsm-identities.sh all).
#   to parasol: restores parasol-portal-oidc from that saved copy. No Keycloak call at all: no client, user, password
#               or grant is touched in realm parasol. Without the saved copy it refuses (and changes nothing).
# Then it restarts the portal in parasol-free and parasol-secured and waits until both are ready. Any failed lookup,
# restart or readiness wait stops it with a non-zero exit and no DONE. It prints how long the flip took.
set -euo pipefail
start=$SECONDS
here="$(dirname "$0")"
# shellcheck source=itsm-realm.sh
. "$here/itsm-realm.sh"
NAMESPACES=(parasol-free parasol-secured)
SECRET=parasol-portal-oidc
BACKUP=parasol-portal-oidc-parasol
ERR="$(mktemp "${TMPDIR:-/tmp}/itsm-realm-apply.XXXXXX")"
trap 'rm -f "$ERR"' EXIT
fail() { echo "FAILED after $((SECONDS - start))s: $*" >&2; [ -s "$ERR" ] && sed 's/^/  oc: /' "$ERR" >&2; exit 1; }

echo "desk realm (gitops/envs/secured/itsm-realm.env): $ITSM_REALM"
live="$(oc get configmap itsm-realm -n parasol-secured -o jsonpath='{.data.ITSM_REALM}' 2>"$ERR")" \
  || fail "cannot read ConfigMap parasol-secured/itsm-realm"
if [ "$live" != "$ITSM_REALM" ]; then
  echo "the secured portal still has ITSM_REALM=${live:-unset} (ConfigMap parasol-secured/itsm-realm): commit and push" >&2
  echo "the file, let Argo CD sync env-secured, then run this again" >&2
  exit 1
fi

# The realm URL a login Secret points at (key auth-server-url; not a credential); empty when the Secret does not
# exist. Any other lookup error fails the run (call it as an assignment, var="$(realm_url ...)", so set -e sees it).
realm_url() {  # realm_url <namespace> <secret>
  local out
  if out="$(oc get secret "$2" -n "$1" -o jsonpath='{.data.auth-server-url}' 2>"$ERR")"; then
    printf '%s' "$out" | base64 -d
  elif grep -qiE 'notfound|not found' "$ERR"; then
    : >"$ERR"
  else
    fail "cannot read Secret $1/$2"
  fi
}
is_parasol() { case "$1" in */realms/parasol) return 0 ;; *) return 1 ;; esac; }
# Copy Secret <from> to <to> in <namespace>: the data travels oc -> jq -> oc, never printed.
copy_secret() {  # copy_secret <namespace> <from> <to>
  oc get secret "$2" -n "$1" -o json 2>"$ERR" \
    | jq --arg n "$3" '{apiVersion: "v1", kind: "Secret", type: .type, data: .data,
                        metadata: {name: $n, namespace: .metadata.namespace}}' \
    | oc apply -f - >/dev/null 2>>"$ERR"
}

case "$ITSM_REALM" in
  msg)
    # Check both namespaces before writing anything.
    save=()
    for ns in "${NAMESPACES[@]}"; do
      cur="$(realm_url "$ns" "$SECRET")"; bak="$(realm_url "$ns" "$BACKUP")"
      if is_parasol "$cur"; then save+=("$ns")                 # the parasol Secret: save it (again)
      elif is_parasol "$bak"; then :                            # already msg, the parasol copy is saved: keep it
      else fail "$ns: no parasol login Secret to save ($SECRET points at ${cur:-nothing}, no $BACKUP); switching to msg would leave no way back without Keycloak calls"
      fi
    done
    for ns in ${save[@]+"${save[@]}"}; do
      copy_secret "$ns" "$SECRET" "$BACKUP" || fail "cannot save $ns/$SECRET as $BACKUP"
      echo "saved the parasol login Secret as $ns/$BACKUP"
    done
    "$here/portal-oidc-client.sh" || fail "portal-oidc-client.sh (realm msg)"
    "$here/itsm-identities.sh" all || fail "itsm-identities.sh all (realm msg)"
    ;;
  parasol)
    for ns in "${NAMESPACES[@]}"; do
      bak="$(realm_url "$ns" "$BACKUP")"
      is_parasol "$bak" \
        || fail "$ns: no saved parasol login Secret $BACKUP; refusing to switch back (it would need Keycloak calls in realm parasol). Nothing was changed. Make the copy first, while still on msg: scripts/portal-oidc-client.sh --save-parasol"
    done
    for ns in "${NAMESPACES[@]}"; do
      copy_secret "$ns" "$BACKUP" "$SECRET" || fail "cannot restore $ns/$SECRET from $BACKUP"
      echo "restored $ns/$SECRET from $BACKUP (no Keycloak call)"
    done
    ;;
esac

for ns in "${NAMESPACES[@]}"; do
  oc get deploy portal -n "$ns" >/dev/null 2>"$ERR" || fail "cannot find Deployment portal in $ns"
done
for ns in "${NAMESPACES[@]}"; do
  oc rollout restart deploy/portal -n "$ns" >/dev/null 2>"$ERR" || fail "cannot restart the portal in $ns"
  echo "restarted portal in $ns"
done
for ns in "${NAMESPACES[@]}"; do
  oc rollout status deploy/portal -n "$ns" --timeout=300s >/dev/null 2>"$ERR" \
    || fail "the portal in $ns is not ready (oc get pods -n $ns)"
  echo "portal ready in $ns"
done
echo "DONE in $((SECONDS - start))s: the desk uses realm $ITSM_REALM. Check it: scripts/itsm-smoke.sh free; ITSM_SMOKE_WRITE=yes scripts/itsm-smoke.sh secured"
