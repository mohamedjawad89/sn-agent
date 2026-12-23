#!/usr/bin/env bash
# Test (no cluster): a release builds the repository of the install and no other.
#  - the address of the upstream project is in no file but the README credits;
#  - the Pipeline has no default for the repository and the branch;
#  - pipeline-runs.sh and evalhub-gate.sh pass REPO_URL and REPO_REVISION, start nothing without them, and do again what
#    came from another repository; install.sh stops when it knows no repository;
#  - no release run starts, from either path, unless a completed build of that repository made the gate's image;
#  - an address with a user or password in it is refused before it is printed or stored.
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
  "delete pipelinerun"*) echo "$*" >> "$STATE/calls";;
  "start-build"*) echo "$*" >> "$STATE/calls"; echo build/x
    # a build that completes: a new image, and a Build that records where it came from ($STATE/made: what it writes)
    if [ ! -f "$STATE/phase" ]; then cp "$STATE/made" "$STATE/builds"; [ -f "$STATE/tag-stays" ] || echo sha256:new > "$STATE/image"; fi;;
  "get build/x"*) cat "$STATE/phase" 2>/dev/null || echo Complete;;
  "get istag"*) [ ! -f "$STATE/no-istag" ] || exit 1; cat "$STATE/image" 2>/dev/null || true;;
  "get builds"*) [ ! -f "$STATE/no-builds" ] || exit 1; cat "$STATE/builds" 2>/dev/null || echo '{"items": []}';;
  "get pipelinerun parasol-portal-release-"*reason*) cat "$STATE/reason" 2>/dev/null || true;;
  "get pipelinerun parasol-portal-release-"*git-url*) cat "$STATE/source" 2>/dev/null || true;;
  "get pipelinerun parasol-portal-release-"*DIGEST*) echo sha256:1;;
  "get pipelinerun parasol-portal-release-"*GATE*) echo failed;;
  "get application env-secured"*) echo '["x@sha256:1"]';;
  "get pvc"*) echo '{"items":[]}';;
esac
STUB
chmod +x "$W"/bin/*
cp scripts/repo-source.sh scripts/gate-image.sh scripts/pipeline-runs.sh scripts/evalhub-gate.sh scripts/seed-demo.sh scripts/install-step.sh scripts/itsm-release.sh "$W/tree/scripts/"
printf '#!/bin/sh\nexit 0\n' > "$W/tree/scripts/results-prune.sh"; chmod +x "$W/tree/scripts/results-prune.sh"
cp gitops/platform/eval/evalhub-gate.yaml "$W/tree/gitops/platform/eval/"; cp gitops/platform/pipeline/pipelinerun.yaml "$W/tree/gitops/platform/pipeline/"
mkdir -p "$W/tree/gitops/platform/eval/mlflow-agent-eval"; echo '{"cases": []}' > "$W/tree/gitops/platform/eval/mlflow-agent-eval/golden-set.json"
URL=https://git.example/desk.git REV=release-1

run() {   # run <script> [NAME=value ...]: a fresh environment, in a folder that is no clone, stopped after 20 s; out and rc
  local s="$1"; shift
  rm -f "$STATE/written" "$STATE/calls"; touch "$STATE/written" "$STATE/calls"
  rc=0; out="$(cd "$W/tree" && env -i PATH="$W/bin:$PATH" HOME="$W" STATE="$STATE" GIT_CEILING_DIRECTORIES="$W" "$@" perl -e 'alarm 20; exec @ARGV' bash "$s" 2>&1)" || rc=$?
}
build() {   # build <digest> <repository> <branch> [phase] [output tag]: one Build, as the cluster records it
  printf '{"items": [{"spec": {"source": {"git": {"uri": "%s", "ref": "%s"}}, "output": {"to": {"kind": "ImageStreamTag", "name": "%s"}}}, "status": {"phase": "%s", "output": {"to": {"imageDigest": "%s"}}}}]}' \
    "$2" "$3" "${5:-parasol-agent-gate:latest}" "${4:-Complete}" "$1"
}
state() {   # a cluster with a proven gate image; "none" as argument: with no gate image
  STATE="$W/state$RANDOM$RANDOM"; mkdir "$STATE"; build sha256:new $URL $REV > "$STATE/made"
  [ "${1:-}" = none ] || { echo sha256:old > "$STATE/image"; build sha256:old $URL $REV > "$STATE/builds"; }
}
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

# without proof: no run is made and no old one deleted; the reasons, one at a time
unproven() {
  case "$1" in
    "no image") rm "$STATE/image";;
    "no build") rm "$STATE/builds";;
    "failed build") build sha256:old $URL $REV Failed > "$STATE/builds";;
    "other repository") build sha256:old https://git.example/other.git $REV > "$STATE/builds";;
    "other branch") build sha256:old $URL main > "$STATE/builds";;
    "moved tag") echo sha256:moved > "$STATE/image";;
    "other output") build sha256:old $URL $REV Complete other:latest > "$STATE/builds";;
    "tag unreadable") touch "$STATE/no-istag";;
    "builds unreadable") touch "$STATE/no-builds";;
    "builds garbled") echo '{' > "$STATE/builds";;
  esac
}
reasons=("no image" "no build" "failed build" "other repository" "other branch" "moved tag" "other output" "tag unreadable" "builds unreadable" "builds garbled")
for why in "${reasons[@]}"; do
  for old in none finished; do
    state; unproven "$why"; [ $old = none ] || { echo Succeeded > "$STATE/reason"; echo " " > "$STATE/source"; }
    run scripts/pipeline-runs.sh REPO_URL=$URL REPO_REVISION=$REV
    [ "$rc" != 0 ] && [ ! -s "$STATE/written" ] && [ ! -s "$STATE/calls" ] && grep -q 'not started' <<<"$out" && ok || bad "gate image not proven ($why, old runs: $old) ($rc): $out"
  done
done
# the manual release of the desk, which a person may promote with the signed bypass: the same proof
echo 'exec bash scripts/itsm-release.sh --git-url '"$URL"' --revision '"$REV" > "$W/tree/manual-release"
state; run manual-release
[ "$rc" = 0 ] && [ "$(sources)" = "PipelineRun $URL $REV source/gitops/envs/secured/system-prompt.txt" ] && ok || bad "manual release with a proven gate image ($rc): $out"
for why in "${reasons[@]}"; do
  state; unproven "$why"; run manual-release
  [ "$rc" = 1 ] && [ ! -s "$STATE/written" ] && grep -q 'not started' <<<"$out" && ok || bad "manual release, gate image not proven ($why) ($rc): $out"
done

# ---- 3 evalhub-gate.sh: it ends at the first call to EvalHub (the stub curl fails) -----------------------------------
cat > "$W/bin/curl" <<'STUB'
#!/bin/sh
echo register >> "$STATE/calls"; exit 22
STUB
gate() { run scripts/evalhub-gate.sh REPO_URL=$URL REPO_REVISION=$REV "$@"; built="$(grep -c '^start-build' "$STATE/calls" || true)"; reg="$(grep -c '^register' "$STATE/calls" || true)"; }
state; gate;         [ "$(sources) $built $reg" = "BuildConfig $URL $REV 0 1" ] && ok || bad "a proven gate image is kept: $(sources) $built $reg $out"
state; gate BUILD=1; [ "$built $reg" = "1 1" ] && ok || bad "BUILD=1 builds again: $built $reg $out"
for why in "${reasons[@]}"; do
  state; unproven "$why"; gate
  case "$why" in *unreadable|*garbled) want="0 0";; *) want="1 1";; esac
  [ "$built $reg" = "$want" ] && ok || bad "gate image, $why: builds and registrations are '$built $reg', not '$want': $out"
done
# a build that fails, then the same again: the old image is never taken, and no run starts, also from the step release
state; build sha256:old https://git.example/other.git main > "$STATE/builds"; echo Failed > "$STATE/phase"
for try in 1 2; do gate; [ "$rc" != 0 ] && [ "$built $reg" = "1 0" ] && ok || bad "failed gate build, try $try ($rc): $built $reg $out"; done
echo 'exec bash scripts/install-step.sh release' > "$W/tree/step-release"
run step-release REPO_URL=$URL REPO_REVISION=$REV
[ "$rc" = 0 ] && [ ! -s "$STATE/written" ] && grep -q '^WARN: production release not promoted' <<<"$out" && ok || bad "step release after a failed gate build ($rc): $out"
rm "$STATE/phase"; gate; [ "$built $reg" = "1 1" ] && ok || bad "the next good build is taken: $built $reg $out"
state none; touch "$STATE/tag-stays"; echo sha256:moved > "$STATE/image"; gate
[ "$rc" != 0 ] && [ "$built $reg" = "1 0" ] && ok || bad "a completed build that is not the image of the tag ($rc): $built $reg $out"
# seed-demo.sh with every other step a stub: the gate setup fails, so its release step starts nothing
for s in mlflow-experiment evalhub-run; do printf '#!/bin/sh\nexit 0\n' > "$W/tree/scripts/$s.sh"; chmod +x "$W/tree/scripts/$s.sh"; done
for d in pipeline/prompts model-registry; do mkdir -p "$W/tree/gitops/platform/$d"; printf '#!/bin/sh\nexit 0\n' > "$W/tree/gitops/platform/$d/register.sh"; chmod +x "$W/tree/gitops/platform/$d/register.sh"; done
cp gitops/platform/eval/lmevaljob-agent-model.yaml "$W/tree/gitops/platform/eval/"; cp gitops/platform/model-registry/instance.yaml "$W/tree/gitops/platform/model-registry/"
state none; echo Failed > "$STATE/phase"; run scripts/seed-demo.sh REPO_URL=$URL REPO_REVISION=$REV AGENT_ENDPOINT=https://model.example/v1 AGENT_MODEL=x
[ "$rc" != 0 ] && [ "$(grep -c '^start-build' "$STATE/calls")" = 1 ] && ! grep -q 'kind: PipelineRun' "$STATE/written" && grep -q 'not started' <<<"$out" \
  && ok || bad "seed-demo.sh after a failed gate build ($rc): $out"

# ---- 4 install.sh --------------------------------------------------------------------------------------------------
cp install.sh "$W/tree/"; keys=()
for m in AGENT GUARD JUDGE; do keys+=("${m}_ENDPOINT=https://model.example/v1" "${m}_KEY=x"); done
state; run install.sh INSTALL_ENV=none "${keys[@]}"
[ "$rc" = 1 ] && [ ! -s "$STATE/written" ] && grep -q 'set REPO_URL in install.env' <<<"$out" && ok || bad "install.sh without a repository ($rc): $out"
# an address with a password: refused, not printed, nothing written. From the setting, and from the clone's origin.
secret=pw-marker-7; bad_url="https://me:$secret@git.example/desk.git"
state; run install.sh INSTALL_ENV=none "${keys[@]}" "REPO_URL=$bad_url"
[ "$rc" = 1 ] && [ ! -s "$STATE/written" ] && ! grep -q "$secret" <<<"$out" && ok || bad "install.sh with a password in REPO_URL ($rc): $out"
for pat in 'https://git.example/team/*' 'https://git.example/*' '*' 'https://git.example/team/[ab]' 'https://git.example/?' '!https://git.example/x'; do
  state; run install.sh INSTALL_ENV=none "${keys[@]}" "REPO_URL=$pat"   # the Argo CD project would read it as a pattern
  [ "$rc" = 1 ] && [ ! -s "$STATE/written" ] && ok || bad "install.sh with the pattern $pat ($rc): $out"
done
git -C "$W/tree" init -q; git -C "$W/tree" remote add origin "$bad_url"
for s in "install.sh INSTALL_ENV=none" "scripts/itsm-release.sh" "scripts/pipeline-runs.sh REPO_REVISION=$REV" "scripts/evalhub-gate.sh REPO_REVISION=$REV"; do
  state; run $s "${keys[@]}"
  [ "$rc" != 0 ] && [ ! -s "$STATE/written" ] && ! grep -q "$secret" <<<"$out" && ok || bad "$s with a password in the origin ($rc): $out"
done

if [ "$fail" = 0 ]; then echo "OK: $pass checks"; else echo "$fail of $((pass + fail)) checks failed" >&2; exit 1; fi
