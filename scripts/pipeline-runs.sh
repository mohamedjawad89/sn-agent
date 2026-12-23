#!/usr/bin/env bash
# The two release runs of the install, with fixed names:
#   desk-portal-release-production           the production prompt (gitops/envs/secured/system-prompt.txt,
#                                               registered as alias production): if the gate passes, promote pins
#                                               that prompt (ConfigMap agent-prompt-release) and the signed
#                                               digest on the Argo CD Application env-secured (no Git write)
#   desk-portal-release-candidate-shortened  the shortened candidate prompt (prompt alias candidate):
#                                               meant to fail the gate (below 0.95), promote is skipped
# Today the gate stops both with gate_error before scoring, so neither promotes: scripts/itsm-promote-bypass.sh.
# By the rule below every install therefore runs both again.
# Idempotent: an existing run is kept, except a production run that did not promote what env-secured pins
# (not Succeeded, no PROMOTED_DIGEST, or a digest other than the pin) and a candidate run without a gate verdict
# (its evaluation failed), and any run that did not build REPO_URL at REPO_REVISION: those are re-run.
# Both come from the install, or from the shell by hand (scripts/repo-source.sh); without them nothing starts.
# Nothing starts, and no old run is deleted, unless the gate image is proven to come from the same repository and branch
# (scripts/gate-image.sh). To build that image: scripts/evalhub-gate.sh.
# Usage: [RERUN=1] scripts/pipeline-runs.sh [--wait]     (~20-30 min per run; both run in parallel)
#   RERUN=1 re-runs both (after a change to the eval, the golden set or the pipeline)
#   --wait  waits for both runs and exits non-zero unless the production run promoted.
set -euo pipefail
cd "$(dirname "$0")/.."
NS=desk-build
. scripts/repo-source.sh; repo_source || exit 1
. scripts/gate-image.sh
run() {  # run <candidate> <prompt alias> <prompt file in the repo>
  local name="desk-portal-release-$1" st stale="" d pin src
  st=$(oc get pipelinerun "$name" -n $NS -o jsonpath='{.status.conditions[0].reason}' 2>/dev/null || true)
  if [ -n "$st" ]; then
    src=$(oc get pipelinerun "$name" -n $NS -o jsonpath='{.spec.params[?(@.name=="git-url")].value} {.spec.params[?(@.name=="revision")].value}')
    case "$st" in Running|Started)
      [ "$src" = "$REPO_URL $REPO_REVISION" ] || { echo "$name is running, but builds another repository or branch: cancel it (oc delete pipelinerun $name -n $NS), then run this again" >&2; return 1; }
      echo "$name is running"; return 0;; esac
    if [ "${RERUN:-0}" = 1 ]; then stale="RERUN=1"
    elif [ "$src" != "$REPO_URL $REPO_REVISION" ]; then stale="not built from $REPO_URL $REPO_REVISION"
    elif [ "$1" = production ]; then
      # promoted means: Succeeded, a PROMOTED_DIGEST, and that digest is what env-secured actually pins
      # (a run that adopted an old run's TaskRuns can time out at once and still carry a stale digest)
      d=$(oc get pipelinerun "$name" -n $NS -o jsonpath='{.status.results[?(@.name=="PROMOTED_DIGEST")].value}')
      pin=$(oc get application env-secured -n openshift-gitops -o jsonpath='{.spec.source.kustomize.images}' 2>/dev/null || true)
      if [ "$st" != Succeeded ] || [ -z "$d" ]; then stale="finished ($st) without promoting"
      elif [[ "$pin" != *"@$d"* ]]; then stale="promoted $d but env-secured pins ${pin:-nothing}"; fi
    elif [ -z "$(oc get pipelinerun "$name" -n $NS -o jsonpath='{.status.results[?(@.name=="EVAL_GATE")].value}')" ]; then
      stale="finished ($st) without a gate verdict"   # the evaluation itself failed (job error or timeout)
    fi
    [ -n "$stale" ] || { echo "$name already exists ($st)"; return 0; }
    gate_ready "$name" || return 1
    echo "$name: $stale: re-running"
    oc delete pipelinerun "$name" -n $NS --wait=true >/dev/null
    # the re-run gets the SAME TaskRun and workspace PVC names: wait until the old ones are gone, or the
    # new run adopts stale TaskRuns ("completed without ancestors") / loses its PVC to the GC
    for i in $(seq 1 24); do
      [ -z "$(oc get taskrun -n $NS -l tekton.dev/pipelineRun="$name" -o name)" ] || { sleep 5; continue; }
      oc get pvc -n $NS -o json | python3 -c 'import json,sys; n=sys.argv[1]
sys.exit(any(o.get("name")==n for p in json.load(sys.stdin)["items"] for o in p["metadata"].get("ownerReferences",[])))' "$name" && break
      sleep 5
    done
    [ -z "$(oc get taskrun -n $NS -l tekton.dev/pipelineRun="$name" -o name)" ] || {
      echo "$name: old TaskRuns still present after 2 min; not starting (re-run this script)"; return 1; }
    sleep 20   # the controller may still hold the deleted run; a same-name run created at once inherits its status
    scripts/results-prune.sh $NS "$name" || true   # archived same-name runs would show in the console's graph
  else gate_ready "$name" || return 1
  fi
  python3 -c 'import os,yaml,sys
d=yaml.safe_load(open("gitops/platform/pipeline/pipelinerun.yaml"))
d["metadata"].pop("generateName"); d["metadata"]["name"]=sys.argv[1]
d["spec"]["params"]=[{"name":"git-url","value":os.environ["REPO_URL"]},{"name":"revision","value":os.environ["REPO_REVISION"]},
  {"name":"candidate","value":sys.argv[2]},{"name":"prompt-ref","value":"desk-assistant-system-prompt@"+sys.argv[3]},
  {"name":"prompt-file","value":"source/"+sys.argv[4]}]
print(yaml.safe_dump(d))' "$name" "$1" "$2" "$3" | oc create -f - >/dev/null
  echo "$name started (candidate $1)"
}
oc get pipeline desk-portal-secure-build -n $NS >/dev/null || { echo "Pipeline not synced yet (Argo platform-pipeline)"; exit 1; }
run candidate-shortened candidate gitops/platform/pipeline/prompts/v2.txt
run production production gitops/envs/secured/system-prompt.txt
[ "${1:-}" = --wait ] || { echo "watch: oc get pipelinerun -n $NS -w   (console: Pipelines > desk-build)"; exit 0; }
for i in $(seq 1 90); do   # deadline 45 min
  line=$(oc get pipelinerun -n $NS -l tekton.dev/pipeline=desk-portal-secure-build \
    -o jsonpath='{range .items[*]}{.metadata.name}={.status.conditions[0].reason} {end}' 2>/dev/null)
  echo "$(date +%T) $line"
  case "$line" in *Running*|*Started*|*=\ *) sleep 30;; *) break;; esac
done
d=$(oc get pipelinerun desk-portal-release-production -n $NS -o jsonpath='{.status.results[?(@.name=="PROMOTED_DIGEST")].value}' 2>/dev/null)
[ -n "$d" ] || { echo "production did not promote (console: Pipelines > desk-build > desk-portal-release-production)"; exit 1; }
echo "production promoted $d: $(oc get application env-secured -n openshift-gitops -o jsonpath='{.status.sync.status}/{.status.health.status}')"
