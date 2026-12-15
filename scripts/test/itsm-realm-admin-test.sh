#!/usr/bin/env bash
# Test (no cluster, no Keycloak): the Showroom Identity tab's sign-in user msg-admin, made by
# scripts/itsm-identities.sh users against a stub Keycloak admin API (curl) and a stub oc that keep state.
#  - realm msg: msg-admin is created with one role, realm-management realm-admin, posted to realm msg only; no
#    group; no write to realm master or parasol; every other write is the same as without msg-admin (the script
#    before this user, from git, run on the same stubs); the Secret gets key msg-admin (lena and omar kept) and the
#    password is printed nowhere;
#  - a re-run creates nothing and does not change the Secret again;
#  - realm parasol: no msg-admin, no key, the same writes as before.
# The stub directory comes FIRST on PATH by absolute path, so the real oc and curl are never reached.
# Usage: scripts/test/itsm-realm-admin-test.sh     (needs jq, git)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
command -v jq >/dev/null || { echo "jq is required" >&2; exit 2; }
W="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/itsm-realm-admin-test.XXXXXX")" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "$W"' EXIT
mkdir -p "$W/bin" "$W/new/scripts" "$W/old/scripts" "$W/new/gitops/envs/secured" "$W/old/gitops/envs/secured"
for d in new old; do cp "$ROOT/scripts/keycloak-admin.sh" "$ROOT/scripts/itsm-realm.sh" "$W/$d/scripts/"; done
cp "$ROOT/scripts/itsm-identities.sh" "$W/new/scripts/"
# the script before msg-admin: the last commit whose itsm-identities.sh has no msg-admin. Without that history (a
# shallow clone, an export) the two "same writes as before" checks are skipped and say so.
base=""
for c in $(git -C "$ROOT" log --format=%H -- scripts/itsm-identities.sh 2>/dev/null || true); do
  git -C "$ROOT" show "$c:scripts/itsm-identities.sh" > "$W/cand"
  grep -q msg-admin "$W/cand" || { base="$c"; break; }
done
if [ -n "$base" ]; then
  git -C "$ROOT" show "$base:scripts/itsm-identities.sh" > "$W/old/scripts/itsm-identities.sh"
else
  echo "NOTE: no itsm-identities.sh without msg-admin in git history: the comparisons with it are skipped"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$W/old/scripts/itsm-identities.sh"
fi
chmod +x "$W/new/scripts/itsm-identities.sh" "$W/old/scripts/itsm-identities.sh"

# --- stubs: state in $STATE (secret.json, users, writes.log) ----------------------------------------------------
cat > "$W/bin/oc" <<'EOF'
#!/usr/bin/env bash
echo "oc $*" >> "$STATE/oc.log"
case "$*" in
  "get ingresses.config/cluster -o jsonpath={.spec.domain}") echo apps.example.test ;;
  "get secret desk-users -n keycloak") [ -e "$STATE/secret.json" ] || exit 1; echo desk-users ;;
  "get secret desk-users -n keycloak -o jsonpath={.data."*"}")
    k="$(sed 's/.*{\.data\.\(.*\)}$/\1/' <<<"$*")"; jq -r --arg k "$k" '.[$k] // empty' "$STATE/secret.json" ;;
  "create secret generic desk-users -n keycloak "*)
    echo '{}' > "$STATE/secret.json"
    for a in "$@"; do case "$a" in --from-literal=*) kv="${a#--from-literal=}"
      jq --arg k "${kv%%=*}" --arg v "$(printf '%s' "${kv#*=}" | base64)" '.[$k] = $v' "$STATE/secret.json" > "$STATE/s.tmp"
      mv "$STATE/s.tmp" "$STATE/secret.json" ;; esac; done ;;
  "patch secret desk-users -n keycloak --type=json --patch-file="*)
    f="${*: -1}"; f="${f#--patch-file=}"; cp "$f" "$STATE/patch.$(date +%s%N)"; echo "$f" >> "$STATE/patch-paths"
    ls -l "$f" | cut -c1-10 >> "$STATE/patch-modes"
    jq --slurpfile p "$f" 'reduce $p[0][] as $o (.; if $o.op == "add" then .[$o.path | ltrimstr("/data/")] = $o.value else error("op") end)' \
      "$STATE/secret.json" > "$STATE/s.tmp" && mv "$STATE/s.tmp" "$STATE/secret.json" ;;
  *) echo "stub oc: unexpected: $*" >&2; exit 99 ;;
esac
EOF
cat > "$W/bin/curl" <<'EOF'
#!/usr/bin/env bash
method=GET url="" wcode="" data=""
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
  /realms/master/protocol/openid-connect/token) echo '{"access_token":"stub"}'; exit 0 ;;
esac
if [ -n "$wcode" ]; then
  # a password body is logged by its length only
  case "$path" in */reset-password) data="$(jq -c '.value |= "len:\(length)"' <<<"$data")" ;; esac
  echo "$method $path $(jq -c . <<<"$data" 2>/dev/null || echo "$data")" >> "$STATE/writes.log"
  case "$method:$path" in
    POST:*/users) u="$(jq -r .username <<<"$data")"; echo "$u" >> "$STATE/users"; printf 201 ;;
    POST:*/roles|POST:*/clients|POST:*/groups) printf 201 ;;
    *) printf 204 ;;
  esac
  exit 0
fi
case "$path" in
  */groups) g="$(sed -n 's/.*search=\([^&]*\).*/\1/p' <<<"$data")"; echo "[{\"name\":\"$g\",\"id\":\"g-$g\"}]" ;;
  */clients) c="$(sed -n 's/.*clientId=\([^&]*\).*/\1/p' <<<"$data")"; echo "[{\"id\":\"c-${c//\//_}\"}]" ;;
  */users\?username=*) u="${path#*username=}"; u="${u%%&*}"
    if grep -qx "$u" "$STATE/users" 2>/dev/null; then echo "[{\"id\":\"u-$u\"}]"; else echo '[]'; fi ;;
  */roles/*) r="${path##*/roles/}"; r="${r//%3A/:}"; echo "{\"id\":\"r-$r\",\"name\":\"$r\"}" ;;
  *) echo "stub curl: unexpected GET $path" >&2; exit 99 ;;
esac
EOF
chmod +x "$W/bin/oc" "$W/bin/curl"
export PATH="$W/bin:$PATH" KEYCLOAK_ADMIN_USER=stub KEYCLOAK_ADMIN_PASSWORD=stub

pass=0
check() { local what="$1"; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $what"; else echo "FAIL $what" >&2; exit 1; fi; }
eq() { [ "$1" = "$2" ] || { echo "     expected [$2], got [$1]" >&2; return 1; }; }

# run <new|old> <realm> <state dir>: a run of `users` on the given state (users lena and omar already exist, Secret
# with lena and omar only, as on the cluster today)
run() {
  export STATE="$3"; mkdir -p "$STATE"
  [ -e "$STATE/secret.json" ] || jq -n --arg l "$(printf lena-pw | base64)" --arg o "$(printf omar-pw | base64)" \
    '{lena:$l, omar:$o}' > "$STATE/secret.json"
  [ -e "$STATE/users" ] || printf 'lena\nomar\n' > "$STATE/users"
  echo "ITSM_REALM=$2" > "$W/$1/gitops/envs/secured/itsm-realm.env"
  : > "$STATE/writes.log"
  "$W/$1/scripts/itsm-identities.sh" users > "$STATE/out" 2>&1
}

echo "--- realm msg, first run"
run old msg "$W/o-msg"
run new msg "$W/n-msg"
S="$W/n-msg"
admin_pw="$(jq -r '."msg-admin"' "$S/secret.json" | base64 -d)"
check "the Secret gets key msg-admin, 16 characters; lena and omar are kept as they were" eq \
  "${#admin_pw}:$(jq -c '{lena, omar}' "$S/secret.json")" "16:$(jq -c '{lena, omar}' "$W/o-msg/secret.json")"
check "the password is in no output, no oc command line and no write" bash -c \
  "! grep -rqF -- '$admin_pw' '$S/out' '$S/oc.log' '$S/writes.log'"
check "the Secret patch adds key msg-admin only, from a private file that is removed afterwards" eq \
  "$(jq -c '[.[] | {op, path}]' "$S"/patch.*):$(head -1 "$S/patch-modes"):$([ -e "$(head -1 "$S/patch-paths")" ] && echo present || echo gone)" \
  '[{"op":"add","path":"/data/msg-admin"}]:-rw-------:gone'
check "user msg-admin is created once, enabled, with its password set" eq \
  "$(grep -c '^POST /admin/realms/msg/users {"username":"msg-admin","enabled":true' "$S/writes.log"):$(grep -c '^PUT /admin/realms/msg/users/u-msg-admin/reset-password {"type":"password","value":"len:16","temporary":false}' "$S/writes.log")" "1:1"
check "msg-admin gets exactly one role: realm-management realm-admin, in realm msg" eq \
  "$(grep '/users/u-msg-admin/role-mappings' "$S/writes.log")" \
  'POST /admin/realms/msg/users/u-msg-admin/role-mappings/clients/c-realm-management [{"id":"r-realm-admin","name":"realm-admin"}]'
check "msg-admin joins no group" eq "$(grep -c '/users/u-msg-admin/groups/' "$S/writes.log" || true)" "0"
check "no write to realm master or parasol" eq "$(grep -vc '^[A-Z]* /admin/realms/msg/' "$S/writes.log" || true)" "0"
[ -z "$base" ] || check "every other write is the same as without msg-admin" eq \
  "$(grep -v 'msg-admin' "$S/writes.log")" "$(cat "$W/o-msg/writes.log")"
check "the output says the key was added and does not print it" eq \
  "$(grep -c 'added key msg-admin to Secret keycloak/desk-users with a random password (not printed)' "$S/out")" "1"

echo "--- realm msg, re-run"
key_before="$(jq -c . "$S/secret.json")"; patches_before="$(ls "$S" | grep -c '^patch\.')"
run new msg "$S"
check "a re-run creates no user and does not patch the Secret again" eq \
  "$(grep -c '^POST /admin/realms/msg/users ' "$S/writes.log" || true):$(ls "$S" | grep -c '^patch\.'):$(jq -c . "$S/secret.json")" \
  "0:$patches_before:$key_before"
check "a re-run sets the same password and the same one role again (Keycloak answers 204 to both)" eq \
  "$(grep -c 'u-msg-admin/reset-password {"type":"password","value":"len:16"' "$S/writes.log"):$(grep -c 'u-msg-admin/role-mappings/clients/c-realm-management' "$S/writes.log")" "1:1"
check "a re-run says the user exists" eq "$(grep -c '^user msg-admin exists$' "$S/out")" "1"

echo "--- realm parasol"
run old parasol "$W/o-par"
run new parasol "$W/n-par"
check "realm parasol: no msg-admin, no key added, the same writes as before" eq \
  "$(grep -c msg-admin "$W/n-par/writes.log" "$W/n-par/oc.log" | awk -F: '{s += $2} END {print s}'):$(jq -c 'keys' "$W/n-par/secret.json")" "0:[\"lena\",\"omar\"]"
[ -z "$base" ] || check "realm parasol: writes unchanged" eq "$(cat "$W/n-par/writes.log")" "$(cat "$W/o-par/writes.log")"

echo "--- an existing key is kept"
S2="$W/n-key"; mkdir -p "$S2"
jq -n --arg l "$(printf lena-pw | base64)" --arg o "$(printf omar-pw | base64)" --arg a "$(printf set-by-hand-1234 | base64)" \
  '{lena:$l, omar:$o, "msg-admin":$a}' > "$S2/secret.json"
run new msg "$S2"
check "a msg-admin key set by hand is used as it is" eq \
  "$(jq -r '."msg-admin"' "$S2/secret.json" | base64 -d):$(ls "$S2" | grep -c '^patch\.' || true):$(grep -c 'u-msg-admin/reset-password {"type":"password","value":"len:16"' "$S2/writes.log")" \
  "set-by-hand-1234:0:1"

echo "PASS $pass checks"
