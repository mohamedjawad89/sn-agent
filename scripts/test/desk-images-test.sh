#!/usr/bin/env bash
# Test (no cluster): the install step desk-images (scripts/install-step.sh) with the real scripts/itsm-build.sh against a
# stub oc. All six servers are built and rolled out in both desk namespaces; a failed build, a server that is not ready,
# a missing namespace and a run that takes too long each give a warning of their own and exit 0, so the install goes on;
# SKIP_BUILDS=1 does nothing. The Job of the install (gitops/bootstrap) and the Job of ./install.sh --step both have a
# limit above the step's own, and the step runs after release and before status.
# Usage: scripts/test/desk-images-test.sh     (needs yq v4, and helm for the rendered Job)
set -euo pipefail
command -v yq >/dev/null || { echo "yq (v4) is required" >&2; exit 2; }
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
W="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/desk-images-test.XXXXXX")" && pwd -P)"
trap '[ -n "${KEEP:-}" ] || rm -rf "${W:?}"' EXIT
mkdir -p "$W/bin" "$W/repo/scripts" "$W/tmp"
cp "$ROOT/scripts/install-step.sh" "$ROOT/scripts/itsm-build.sh" "$W/repo/scripts/"
cat > "$W/bin/oc" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$STATE/oc.log"
mode=$(cat "$STATE/mode")
case "$*" in
  "get bc -n parasol-build sn-incident") [ "$mode" != no-bc ] ;;
  "start-build "*) [ "$mode" != "build:$2" ] && [ "$mode" != no-bc ] ;;
  "get ns "*) [ "$mode" != ns-error ] || exit 1; [ "$mode" = "no-ns:$3" ] || echo "namespace/$3" ;;
  "get deploy/"*) [ "$mode" = "no-deploy:$2" ] || echo "deployment.apps/${2#deploy/}" ;;
  "rollout restart "*) ;;
  "rollout status "*) [ "$mode" != "not-ready:$3:$5" ] ;;
  *) echo "stub oc: unexpected: $*" >&2; exit 99 ;;
esac
EOF
# timeout: records its limits; in modes too-long and killed the step's own limit is hit, otherwise the command runs
cat > "$W/bin/timeout" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = -k ]; then
  echo "$3" > "$STATE/limit"; shift 3
  case "$(cat "$STATE/mode")" in too-long) exit 124 ;; killed) exit 137 ;; esac
else echo "$1" >> "$STATE/build-limits"; shift; fi
exec "$@"
EOF
printf '#!/usr/bin/env bash\necho "$1" >> "$STATE/sleeps"\n' > "$W/bin/sleep"
chmod +x "$W/bin/oc" "$W/bin/timeout" "$W/bin/sleep"
pass=0
check() { local what="$1"; shift
  if "$@"; then pass=$((pass + 1)); echo "ok   $what"; else echo "FAIL $what" >&2; cat "$W/out" >&2; exit 1; fi; }
eq() { [ "$1" = "$2" ] || { echo "     expected [$2], got [$1]" >&2; return 1; }; }
run() {  # run <mode>: sets got = exit code, number of warnings, what the warning is about. Each run has a new STATE folder.
  local rc=0 about=none
  STATE="$(mktemp -d "$W/state.XXXXXX")"; export STATE; : > "$STATE/oc.log"; echo "$1" > "$STATE/mode"
  PATH="$W/bin:$PATH" TMPDIR="$W/tmp" bash "$W/repo/scripts/install-step.sh" desk-images > "$W/out" 2>&1 || rc=$?
  if grep -q '^WARN: the desk images are built, but not every' "$W/out"; then about=rollout
  elif grep -q '^WARN: a desk image was not built' "$W/out"; then about=build
  elif grep -q '^WARN: the desk images were not finished' "$W/out"; then about=time; fi
  got="$rc $(grep -c '^WARN:' "$W/out" || true) $about"
}
count() { grep -c -- "$1" "$STATE/oc.log" || true; }

run ok
check "all well: exit 0, no warning" eq "$got" "0 0 none"
check "six builds, six restarts in each namespace, all waited for" eq \
  "$(count '^start-build ') $(count '^rollout restart .* -n itsm-free$') $(count '^rollout restart .* -n itsm-secured$') $(count '^rollout status ')" "6 6 6 12"
run build:sn-change
check "one build fails: a warning about the build, exit 0" eq "$got" "0 1 build"
check "and nothing is restarted" eq "$(count '^rollout ')" 0
for m in "not-ready:deploy/sn-cmdb:itsm-secured" "no-ns:itsm-free" "no-deploy:deploy/sn-change" ns-error; do
  run "$m"; check "$m: a warning about the servers, exit 0" eq "$got" "0 1 rollout"
done
run no-ns:itsm-secured
check "a missing namespace: a warning, exit 0, it is named, and the other one is still rolled out" eq \
  "$got $(grep -c '^itsm-secured: namespace missing' "$W/out") $(count '^rollout status .* -n itsm-free')" "0 1 rollout 1 6"
run too-long; check "too long: a warning about the time, exit 0" eq "$got" "0 1 time"
run killed; check "too long and killed: the same, with the command to run again" eq \
  "$got $(grep -c '  re-run: ./install.sh --step desk-images' "$W/out")" "0 1 time 1"
export SKIP_BUILDS=1; run ok; unset SKIP_BUILDS
check "SKIP_BUILDS=1: nothing happens" eq "$got $(count '')" "0 0 none 0"

# the limits: worst case of itsm-build.sh <= the step's limit < the limit of both Jobs
run ok; rollout=$(sed -n 's/.*--timeout=\([0-9]*\)s.*/\1/p' "$STATE/oc.log" | sort -u) builds=$(sort -u "$STATE/build-limits") own=$(cat "$STATE/limit")
run no-bc; waits=$(awk '{s += $1} END {print s + 0}' "$STATE/sleeps")
check "no BuildConfigs: a warning about the build after a limited wait ($waits s)" eq "$got" "0 1 build"
worst=$((waits + 3 * builds + 12 * rollout))
check "the worst case of the build script ($worst s) fits the step's limit ($own s)" [ "$worst" -le "$own" ]
sed -n '/^job_yaml() {/,/^}/p' "$ROOT/install.sh" > "$W/job-yaml"
job() { (NS=n; . "$W/job-yaml"; job_yaml "$1" j) | yq .spec.activeDeadlineSeconds; }
check "./install.sh --step desk-images leaves at least 300 s more" [ "$(job desk-images)" -ge $((own + 300)) ]
check "the other steps keep their limit" eq "$(job images)" 3600
if command -v helm >/dev/null; then
  helm template parasol "$ROOT/gitops/bootstrap" > "$W/chart.yaml"
  jobs() { yq ea "select(.kind == \"Job\" and .metadata.name == \"install-$1\") | $2" "$W/chart.yaml"; }
  wave() { jobs "$1" '.metadata.annotations["argocd.argoproj.io/sync-wave"]'; }
  check "the Job of the install: the same limit, after release, before status" eq \
    "$(jobs desk-images .spec.activeDeadlineSeconds) $(jobs desk-images '.metadata.annotations["argocd.argoproj.io/hook"]') $([ "$(wave release)" -lt "$(wave desk-images)" ] && [ "$(wave desk-images)" -lt "$(wave status)" ] && echo between)" \
    "$(job desk-images) PostSync between"
  check "and it runs that step" eq "$(jobs desk-images '.spec.template.spec.containers[0].args[0]' | grep -c 'install-step.sh desk-images$')" 1
else echo "NOTE: no helm: the rendered Job of the install is not checked"; fi
check "install.sh watches the step" grep -q '^STEPS="[^"]* release desk-images status"$' "$ROOT/install.sh"
echo "desk-images-test: $pass checks passed"
