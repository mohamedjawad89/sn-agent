#!/usr/bin/env bash
# Test (no cluster, no Keycloak): scripts/itsm-realm-apply.sh against a stub oc that keeps Secrets in files, and
# stub portal-oidc-client.sh / itsm-identities.sh / curl that only log they were called. The stub directory comes
# FIRST on PATH by absolute path, so the real oc is never reached. Cases: switch to msg (saves the parasol Secret),
# re-run on msg (keeps the saved copy), back to parasol (restores it, no Keycloak call, no provisioning), refusals
# (no saved copy; nothing to save), and failures (ConfigMap mismatch, Secret lookup error, Deployment lookup error,
# failed restart, readiness timeout): non-zero exit and no DONE.
# Usage: scripts/test/itsm-realm-apply-test.sh     (needs jq)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
command -v jq >/dev/null || { echo "jq is required" >&2; exit 2; }
W="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/itsm-realm-apply-test.XXXXXX")" && pwd -P)"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/repo/scripts" "$W/repo/gitops/envs/secured"
cp "$ROOT/scripts/itsm-realm-apply.sh" "$ROOT/scripts/itsm-realm.sh" "$W/repo/scripts/"

# --- stubs ---------------------------------------------------------------------------------------------------
cat > "$W/bin/oc" <<'EOF'
#!/usr/bin/env bash
# state: $STATE/secret.<ns>.<name>.json, $STATE/calls.log; STUB_FAIL = lookup | restart | status | secret
echo "oc $*" >> "$STATE/calls.log"
args=" $* "; ns="$(sed -n 's/.* -n \([^ ]*\) .*/\1/p' <<<"$args")"
case "$1 $2" in
  "get configmap") printf '%s' "$STUB_LIVE"; exit 0 ;;
  "get secret")
    [ "${STUB_FAIL:-}" = secret ] && { echo 'error: You must be logged in to the server (Unauthorized)' >&2; exit 1; }
    f="$STATE/secret.$ns.$3.json"
    [ -f "$f" ] || { echo "Error from server (NotFound): secrets \"$3\" not found" >&2; exit 1; }
    case "$args" in
      *auth-server-url*) jq -j '.data["auth-server-url"]' "$f" ;;
      *"-o json "*) cat "$f" ;;
    esac ;;
  "apply -f")
    j="$(cat)"; n="$(jq -r .metadata.name <<<"$j")"; s="$(jq -r .metadata.namespace <<<"$j")"
    printf '%s' "$j" > "$STATE/secret.$s.$n.json"; echo "secret/$n configured" ;;
  "get deploy")
    [ "${STUB_FAIL:-}" = lookup ] && { echo 'error: the server could not find the requested resource' >&2; exit 1; }; exit 0 ;;
  "rollout restart")
    [ "${STUB_FAIL:-}" = restart ] && { echo 'error: failed to patch: forbidden' >&2; exit 1; }; exit 0 ;;
  "rollout status")
    [ "${STUB_FAIL:-}" = status ] && { echo 'error: timed out waiting for the condition' >&2; exit 1; }; exit 0 ;;
  *) echo "stub oc: unexpected: $*" >&2; exit 99 ;;
esac
EOF
cat > "$W/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl $*" >> "$STATE/calls.log"; exit 1
EOF
# the provisioning scripts: log, and (portal client) write the msg login Secret as the real one does
cat > "$W/repo/scripts/portal-oidc-client.sh" <<'EOF'
#!/usr/bin/env bash
. "$(dirname "$0")/itsm-realm.sh"
echo "portal-oidc-client.sh realm=$ITSM_REALM" >> "$STATE/calls.log"
[ "${STUB_FAIL:-}" = provision ] && exit 1
for ns in parasol-free parasol-secured; do
  jq -n --arg ns "$ns" --arg u "$(printf 'https://sso.apps.example.test/realms/%s' "$ITSM_REALM" | base64)" \
    --arg c "$(printf 'msg-secret' | base64)" \
    '{apiVersion:"v1",kind:"Secret",type:"Opaque",metadata:{name:"parasol-portal-oidc",namespace:$ns},
      data:{"auth-server-url":$u,"client-id":"bXNnLWRlc2stcG9ydGFs","client-secret":$c}}' \
    > "$STATE/secret.$ns.parasol-portal-oidc.json"
done
EOF
cat > "$W/repo/scripts/itsm-identities.sh" <<'EOF'
#!/usr/bin/env bash
. "$(dirname "$0")/itsm-realm.sh"
echo "itsm-identities.sh $* realm=$ITSM_REALM" >> "$STATE/calls.log"
EOF
chmod +x "$W/bin/"* "$W/repo/scripts/"*.sh
export PATH="$W/bin:$PATH"
[ "$(command -v oc)" = "$W/bin/oc" ] || { echo "stub oc is not first on PATH" >&2; exit 1; }

parasol_secret() {  # the parasol login Secret as install leaves it
  jq -n --arg ns "$1" --arg u "$(printf 'https://sso.apps.example.test/realms/parasol' | base64)" \
    --arg c "$(printf 'parasol-secret-%s' "$1" | base64)" \
    '{apiVersion:"v1",kind:"Secret",type:"Opaque",metadata:{name:"parasol-portal-oidc",namespace:$ns,uid:"u-1"},
      data:{"auth-server-url":$u,"client-id":"cGFyYXNvbC1wb3J0YWw=","client-secret":$c}}'
}
fresh() {  # fresh state with the parasol Secrets in both namespaces
  export STATE="$W/state.$1"; rm -rf "$STATE"; mkdir -p "$STATE"; : > "$STATE/calls.log"
  for ns in parasol-free parasol-secured; do parasol_secret "$ns" > "$STATE/secret.$ns.parasol-portal-oidc.json"; done
}
realm() { echo "ITSM_REALM=$1" > "$W/repo/gitops/envs/secured/itsm-realm.env"; export STUB_LIVE="$1"; }
run() {  # run -> $rc, $out
  set +e; out="$("$W/repo/scripts/itsm-realm-apply.sh" 2>&1)"; rc=$?; set -e
}
data() { jq -cS .data "$STATE/secret.$1.$2.json"; }

pass=0
check() { local what="$1"; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $what"; else echo "FAIL $what"; echo "$out" | sed 's/^/     | /'; exit 1; fi; }
has() { grep -qF -- "$1" <<<"$out"; }
logged() { grep -qF -- "$1" "$STATE/calls.log"; }
failed_no_done() { [ "$rc" -ne 0 ] && ! has DONE; }

# 1 switch to msg
fresh a; realm msg; run
check "to msg: exit 0" [ "$rc" -eq 0 ]
for ns in parasol-free parasol-secured; do
  check "to msg: $ns parasol Secret saved byte for byte" [ "$(data $ns parasol-portal-oidc-parasol)" = "$(parasol_secret $ns | jq -cS .data)" ]
  check "to msg: $ns login Secret now points at realm msg" [ "$(jq -r '.data["auth-server-url"]' "$STATE/secret.$ns.parasol-portal-oidc.json" | base64 -d)" = https://sso.apps.example.test/realms/msg ]
  check "to msg: $ns portal restarted and waited for" logged "oc rollout status deploy/portal -n $ns --timeout=300s"
done
check "to msg: provisions realm msg only" logged "portal-oidc-client.sh realm=msg"
check "to msg: identities in realm msg only" logged "itsm-identities.sh all realm=msg"
check "to msg: no Secret contents printed" bash -c '! grep -q "parasol-secret\|cGFyYXNvbC1zZWNyZXQ" <<<"$1"' _ "$out"
check "to msg: DONE with the elapsed seconds" bash -c 'grep -qE "^DONE in [0-9]+s: the desk uses realm msg" <<<"$1"' _ "$out"

# 2 re-run on msg: the saved parasol copy is kept, not overwritten with the msg Secret
saved="$(data parasol-free parasol-portal-oidc-parasol)"; : > "$STATE/calls.log"; run
check "re-run on msg: exit 0" [ "$rc" -eq 0 ]
check "re-run on msg: saved parasol copy unchanged" [ "$(data parasol-free parasol-portal-oidc-parasol)" = "$saved" ]

# 3 back to parasol: restore from the copy, no Keycloak call, no provisioning
realm parasol; : > "$STATE/calls.log"; run
check "to parasol: exit 0" [ "$rc" -eq 0 ]
for ns in parasol-free parasol-secured; do
  check "to parasol: $ns login Secret restored byte for byte" [ "$(data $ns parasol-portal-oidc)" = "$(parasol_secret $ns | jq -cS .data)" ]
done
check "to parasol: no portal client provisioning" bash -c '! grep -q portal-oidc-client "$1"' _ "$STATE/calls.log"
check "to parasol: no identities run (no user/password/grant reset)" bash -c '! grep -q itsm-identities "$1"' _ "$STATE/calls.log"
check "to parasol: no Keycloak (curl) call" bash -c '! grep -q "^curl" "$1"' _ "$STATE/calls.log"
check "to parasol: DONE with the elapsed seconds" bash -c 'grep -qE "^DONE in [0-9]+s: the desk uses realm parasol" <<<"$1"' _ "$out"

# 4 back to parasol without the saved copy (one namespace): refuse, change nothing
fresh b; realm msg; run; realm parasol
rm "$STATE/secret.parasol-secured.parasol-portal-oidc-parasol.json"
before="$(data parasol-free parasol-portal-oidc)"; : > "$STATE/calls.log"; run
check "to parasol, copy missing: refused, no DONE" failed_no_done
check "to parasol, copy missing: says why" has "no saved parasol login Secret parasol-portal-oidc-parasol"
check "to parasol, copy missing: nothing written" bash -c '! grep -q "^oc apply" "$1"' _ "$STATE/calls.log"
check "to parasol, copy missing: parasol-free Secret untouched" [ "$(data parasol-free parasol-portal-oidc)" = "$before" ]
check "to parasol, copy missing: no restart" bash -c '! grep -q "rollout" "$1"' _ "$STATE/calls.log"

# 5 to msg with nothing parasol to save (no copy, current Secret not parasol): refuse before provisioning
fresh c; realm msg
rm "$STATE/secret.parasol-free.parasol-portal-oidc.json"; run
check "to msg, nothing to save: refused, no DONE" failed_no_done
check "to msg, nothing to save: no provisioning" bash -c '! grep -q "portal-oidc-client\|itsm-identities" "$1"' _ "$STATE/calls.log"
check "to msg, nothing to save: nothing written" bash -c '! grep -q "^oc apply" "$1"' _ "$STATE/calls.log"

# 6 failures: non-zero, no DONE
fresh d; realm msg; export STUB_LIVE=parasol; run
check "ConfigMap differs from the file: exit 1, no provisioning" bash -c '[ "$1" -eq 1 ] && ! grep -q "portal-oidc-client" "$2"' _ "$rc" "$STATE/calls.log"
for f in secret lookup restart status provision; do
  fresh "f-$f"; realm msg; export STUB_FAIL=$f; run; unset STUB_FAIL
  check "STUB_FAIL=$f: non-zero exit, no DONE" failed_no_done
  check "STUB_FAIL=$f: FAILED with the elapsed seconds" bash -c 'grep -qE "^FAILED after [0-9]+s: " <<<"$1"' _ "$out"
done
fresh g; realm msg; run; realm parasol; export STUB_FAIL=status; run; unset STUB_FAIL
check "to parasol, readiness timeout: non-zero exit, no DONE" failed_no_done
check "to parasol, readiness timeout: names the namespace" has "the portal in parasol-free is not ready"
echo "$pass checks passed"
