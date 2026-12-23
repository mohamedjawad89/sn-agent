#!/usr/bin/env bash
# Test (no cluster): scripts/maas-ready.sh and its place in step maas, against a stub oc. It must pass only after maas-api
# is rolled out and two calls in a row without a token are refused with 401.
# Usage: scripts/test/maas-ready-test.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
W="$(mktemp -d "${TMPDIR:-/tmp}/maas-ready-test.XXXXXX")"; [ -d "$W" ] || exit 1
trap 'rm -r -- "${W:?}"' EXIT
mkdir -p "$W/bin" "$W/repo/scripts"
cp "$ROOT/scripts/maas-ready.sh" "$ROOT/scripts/install-step.sh" "$W/repo/scripts/"
cat > "$W/bin/oc" <<'EOF'
#!/usr/bin/env bash
echo "oc $*" >> "$W/log"
case "$*" in
  "rollout status deploy/maas-api -n redhat-ai-gateway-infra "*) exit "${ROLLOUT:-0}" ;;
  "exec -n desk-secured deploy/guardrails-proxy -- python3 "*)   # the next word of CODES; the last one repeats
    n=$(($(cat "$W/n") + 1)); echo $n > "$W/n"; set -- $CODES; [ $n -le $# ] || n=$#
    [ "${!n}" != execfails ] || exit 1; echo "${!n}" ;;
  "get datasciencecluster "*) echo True ;;
esac
EOF
printf '#!/usr/bin/env bash\n' > "$W/bin/sleep"
printf '#!/usr/bin/env bash\ncat > /dev/null\n' > "$W/bin/envsubst"; cp "$W/bin/envsubst" "$W/bin/kustomize"; sed -i.bak 's/^cat.*//' "$W/bin/kustomize"
for s in kuadrant-ready authorino-tls maas-key maas-portal-keys maas-tier-keys maas-model-keys maas-eval-key; do
  printf '#!/usr/bin/env bash\necho "script %s" >> "$W/log"\n' $s > "$W/repo/scripts/$s.sh"; done
chmod +x "$W"/bin/* "$W"/repo/scripts/*.sh; export W PATH="$W/bin:$PATH"
pass=0
check() { local what="$1"; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $what"; else echo "FAIL $what" >&2; cat "$W/out" >&2; exit 1; fi; }
eq() { [ "$1" = "$2" ] || { echo "     expected [$2], got [$1]" >&2; return 1; }; }
run() { : > "$W/log"; echo 0 > "$W/n"; local rc=0; env "$@" > "$W/out" 2>&1 || rc=$?; echo "$rc $(cat "$W/n")"; }   # <exit code> <calls>
R="$W/repo/scripts/maas-ready.sh"
check "401 twice: ready" eq "$(run CODES="401" "$R")" "0 2"
check "500 first, then 401 twice: waits, then ready" eq "$(run CODES="500 500 no-answer:URLError 401" "$R")" "0 5"
check "a single 401 between two 500 does not count" eq "$(run CODES="401 500 401 401" "$R")" "0 4"
for c in 500 200 403 404 503 no-answer:URLError execfails; do
  check "always $c: not ready, exit 1" eq "$(run CODES="$c" "$R")" "1 30"; done
check "the last answer is named" grep -q 'not ready: last answer no-answer:exec, expected 401' "$W/out"
check "maas-api not rolled out: exit 1 without a call" eq "$(run ROLLOUT=1 CODES=401 "$R")" "1 0"
check "the call sends no token and creates nothing" bash -c "! grep -qiE 'authorization|bearer|create|token' '$W/log'"
check "step maas ends" eq "$(run CODES=401 "$W/repo/scripts/install-step.sh" maas)" "0 2"
check "step maas: Authorino TLS, then ready, then the first key" eq \
  "$(grep -nE 'script authorino-tls|deploy/maas-api|script maas-key' "$W/log" | sed 's/^[0-9]*://; s/ -n .*//' | tr '\n' ';')" \
  "script authorino-tls;oc rollout status deploy/maas-api;script maas-key;"
run CODES=500 "$W/repo/scripts/install-step.sh" maas > /dev/null
check "step maas warns when the gateway is not ready" grep -q '^WARN: the MaaS gateway is not ready' "$W/out"
echo "maas-ready-test: $pass checks passed"
