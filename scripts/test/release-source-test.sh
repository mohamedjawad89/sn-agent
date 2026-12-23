#!/usr/bin/env bash
# Test (no cluster): a release builds the repository of the install and no other.
#  - the address of the upstream project is in no file but the README credits;
#  - the Pipeline has no default for the repository and the branch;
#  - pipeline-runs.sh and evalhub-gate.sh pass REPO_URL and REPO_REVISION, start nothing without them, and do again what
#    came from another repository; install.sh stops when it knows no repository.
# The stub directory comes FIRST on PATH by absolute path, so the real oc and curl are never reached.
# Usage: scripts/test/release-source-test.sh     (needs a Python with PyYAML: PYTHON=<path> names another one, git, envsubst)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
PY="$(command -v "${PYTHON:-python3}")"
"$PY" -c 'import yaml' 2>/dev/null || { echo "a Python with PyYAML is required (PYTHON=<path>)" >&2; exit 2; }
command -v envsubst >/dev/null || { echo "envsubst is required" >&2; exit 2; }
W="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/release-source-test.XXXXXX")" && pwd -P)"; trap 'rm -rf "$W"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL $*"; }

mkdir -p "$W/bin" "$W/tree/scripts" "$W/tree/gitops/platform/eval" "$W/tree/gitops/platform/pipeline"
printf '#!/bin/sh\nexec "%s" "$@"\n' "$PY" > "$W/bin/python3"
printf '#!/bin/sh\nexit 0\n' > "$W/bin/sleep"; printf '#!/bin/sh\nexit 22\n' > "$W/bin/curl"
cat > "$W/bin/oc" <<'STUB'
#!/usr/bin/env bash
# answers from files in $STATE; every create, apply, delete and start-build is written down
case "$*" in
  "auth can-i"*) echo yes;;
  *"create -f -"*|*"apply -f -"*) echo "---" >> "$STATE/written"; cat >> "$STATE/written";;
  "delete pipelinerun"*|"start-build"*) echo "$*" >> "$STATE/calls"; case "$1" in start-build) echo build/x;; esac;;
  "get build/x"*) echo Complete;;
  "get istag"*) [ -f "$STATE/image" ];;
  "get bc"*) cat "$STATE/bc" 2>/dev/null || true;;
  "get pipelinerun parasol-portal-release-"*reason*) cat "$STATE/reason" 2>/dev/null || true;;
  "get pipelinerun parasol-portal-release-"*git-url*) cat "$STATE/source" 2>/dev/null || true;;
  "get pipelinerun parasol-portal-release-"*DIGEST*) echo sha256:1;;
  "get pipelinerun parasol-portal-release-"*GATE*) echo failed;;
  "get application env-secured"*) echo '["x@sha256:1"]';;
  "get pvc"*) echo '{"items":[]}';;
esac
STUB
chmod +x "$W"/bin/*
cp scripts/repo-source.sh scripts/pipeline-runs.sh scripts/evalhub-gate.sh "$W/tree/scripts/"
printf '#!/bin/sh\nexit 0\n' > "$W/tree/scripts/results-prune.sh"; chmod +x "$W/tree/scripts/results-prune.sh"
cp gitops/platform/eval/evalhub-gate.yaml "$W/tree/gitops/platform/eval/"; cp gitops/platform/pipeline/pipelinerun.yaml "$W/tree/gitops/platform/pipeline/"
mkdir -p "$W/tree/gitops/platform/eval/mlflow-agent-eval"; echo '{"cases": []}' > "$W/tree/gitops/platform/eval/mlflow-agent-eval/golden-set.json"
URL=https://git.example/desk.git REV=release-1

run() {   # run <script> [NAME=value ...]: a fresh environment, in a folder that is no clone, stopped after 20 s; out and rc
  local s="$1"; shift
  rm -f "$STATE/written" "$STATE/calls"; touch "$STATE/written" "$STATE/calls"
  rc=0; out="$(cd "$W/tree" && env -i PATH="$W/bin:$PATH" HOME="$W" STATE="$STATE" GIT_CEILING_DIRECTORIES="$W" "$@" perl -e 'alarm 20; exec @ARGV' bash "$s" 2>&1)" || rc=$?
}
state() { STATE="$W/state$RANDOM$RANDOM"; mkdir "$STATE"; }
sources() {   # what the written objects build: one line for each
  "$PY" - "$STATE/written" <<'P'
import sys, yaml
for d in yaml.safe_load_all(open(sys.argv[1])):
    if d and d["kind"] == "PipelineRun":
        p = {x["name"]: x["value"] for x in d["spec"]["params"]}
        print(d["kind"], p.get("git-url"), p.get("revision"), p["prompt-file"])
    if d and d["kind"] == "BuildConfig":
        print(d["kind"], d["spec"]["source"]["git"]["uri"], d["spec"]["source"]["git"]["ref"])
P
}

# ---- 1 the upstream address and the Pipeline -----------------------------------------------------------------------
UP='parasol-agent''-prod'
[ "$(git grep -l "$UP" -- . || true)" = README.md ] && ok || bad "the upstream address is in: $(git grep -l "$UP" -- . | tr '\n' ' ')"
[ "$("$PY" -c 'import yaml; print([(p["name"], "default" in p) for p in yaml.safe_load(open("gitops/platform/pipeline/pipeline.yaml"))["spec"]["params"][:2]])')" = "[('git-url', False), ('revision', False)]" ] \
  && ok || bad "the Pipeline has a default for git-url or revision"
state; export REPO_URL=$URL REPO_REVISION=$REV
envsubst '$REPO_URL $REPO_REVISION' < gitops/platform/pipeline/pipelinerun.yaml > "$STATE/written"
unset REPO_URL REPO_REVISION
[ "$(sources)" = "PipelineRun $URL $REV source/gitops/envs/secured/system-prompt.txt" ] && ok || bad "pipelinerun.yaml by hand: $(sources)"

# ---- 2 pipeline-runs.sh --------------------------------------------------------------------------------------------
both="PipelineRun $URL $REV source/gitops/platform/pipeline/prompts/v2.txt
PipelineRun $URL $REV source/gitops/envs/secured/system-prompt.txt"
state; run scripts/pipeline-runs.sh REPO_URL=$URL REPO_REVISION=$REV
[ "$rc" = 0 ] && [ "$(sources)" = "$both" ] && ok || bad "first runs ($rc): $out $(sources)"
for set in "REPO_URL=$URL" "REPO_REVISION=$REV" "REPO_URL=git@git.example:desk.git REPO_REVISION=$REV" "REPO_URL=https://me:x@git.example/desk.git REPO_REVISION=$REV" "REPO_URL=$URL REPO_REVISION=a\$b"; do
  for s in scripts/pipeline-runs.sh scripts/evalhub-gate.sh; do
    state; run $s $set
    [ "$rc" != 0 ] && [ ! -s "$STATE/written" ] && [ ! -s "$STATE/calls" ] && grep -q '^REPO_' <<<"$out" && ok || bad "$s with only $set ($rc): $out"
  done
done
state; echo Succeeded > "$STATE/reason"; echo "$URL $REV" > "$STATE/source"; run scripts/pipeline-runs.sh REPO_URL=$URL REPO_REVISION=$REV
[ "$rc" = 0 ] && [ ! -s "$STATE/written" ] && ok || bad "runs of this repository are kept ($rc): $out"
for old in " " "https://git.example/other.git $REV" "$URL main"; do
  state; echo Succeeded > "$STATE/reason"; echo "$old" > "$STATE/source"; run scripts/pipeline-runs.sh REPO_URL=$URL REPO_REVISION=$REV
  [ "$rc" = 0 ] && [ "$(sources)" = "$both" ] && [ "$(grep -c '^delete pipelinerun' "$STATE/calls")" = 2 ] && ok || bad "runs that built '$old' are made again ($rc): $out"
done
state; echo Running > "$STATE/reason"; echo " " > "$STATE/source"; run scripts/pipeline-runs.sh REPO_URL=$URL REPO_REVISION=$REV
[ "$rc" != 0 ] && [ ! -s "$STATE/written" ] && [ ! -s "$STATE/calls" ] && ok || bad "a running release of another repository is reported ($rc): $out"

# ---- 3 evalhub-gate.sh: it ends at the first call to EvalHub (the stub curl fails) -----------------------------------
gate() { state; [ -z "$1" ] || { echo "$1" > "$STATE/bc"; touch "$STATE/image"; }; run scripts/evalhub-gate.sh REPO_URL=$URL REPO_REVISION=$REV; built="$(grep -c '^start-build' "$STATE/calls" || true)"; }
gate "";                                       [ "$(sources) $built" = "BuildConfig $URL $REV 1" ] && ok || bad "first gate image: $(sources) $built $out"
gate "$URL $REV";                              [ "$(sources) $built" = "BuildConfig $URL $REV 0" ] && ok || bad "the gate image is kept: $(sources) $built $out"
gate "https://git.example/other.git main";     [ "$(sources) $built" = "BuildConfig $URL $REV 1" ] && ok || bad "a gate image from another repository is built again: $(sources) $built $out"

# ---- 4 install.sh --------------------------------------------------------------------------------------------------
cp install.sh "$W/tree/"; keys=()
for m in AGENT GUARD JUDGE ASSISTANT; do keys+=("${m}_ENDPOINT=https://model.example/v1" "${m}_KEY=x"); done
state; run install.sh INSTALL_ENV=none "${keys[@]}"
[ "$rc" = 1 ] && [ ! -s "$STATE/written" ] && grep -q 'set REPO_URL in install.env' <<<"$out" && ok || bad "install.sh without a repository ($rc): $out"

if [ "$fail" = 0 ]; then echo "OK: $pass checks"; else echo "$fail of $((pass + fail)) checks failed" >&2; exit 1; fi
