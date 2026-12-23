#!/usr/bin/env bash
# R2-R4: start a release run of the secure supply-chain pipeline on the fork's branch. The run builds
# the portal, scans it and makes the SBOM; Tekton Chains signs the image build-container produced (a controller
# outside the pipeline), and verify-conforma checks that signature. The claims evaluation gate then fails on the
# desk prompt, so promote is skipped: scripts/itsm-promote-bypass.sh <run> releases the signed digest instead.
# Usage: scripts/itsm-release.sh [--git-url URL] [--revision REV] [--wait]
#   defaults: --git-url = this checkout's origin, --revision = development
#   --wait   waits for build-container and verify-conforma and prints the digest and the signature verdict
# The run still starts the evaluation gate, so its image must come from the same repository and branch
# (scripts/gate-image.sh); without that proof nothing starts. To build it: scripts/evalhub-gate.sh.
# One run takes about 20-30 min (unverified on this cluster). Every run gets its own name; nothing is deleted.
set -euo pipefail
cd "$(dirname "$0")/.."
NS=parasol-build
GIT_URL="$(git remote get-url origin 2>/dev/null || true)" REV=development WAIT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --git-url) GIT_URL="$2"; shift 2;;
    --revision) REV="$2"; shift 2;;
    --wait) WAIT=1; shift;;
    *) echo "usage: $0 [--git-url URL] [--revision REV] [--wait]" >&2; exit 2;;
  esac
done
[ -n "$GIT_URL" ] || { echo "no --git-url and no origin remote" >&2; exit 2; }
REPO_URL="$GIT_URL" REPO_REVISION="$REV"
. scripts/repo-source.sh; repo_source || exit 2   # no user or password in the address; the message does not print it
oc get pipeline parasol-portal-secure-build -n $NS >/dev/null || { echo "Pipeline not synced yet (Argo platform-pipeline)" >&2; exit 1; }

NAME="desk-portal-release-$(date -u +%Y%m%d-%H%M%S)"
. scripts/gate-image.sh; gate_ready "$NAME" || exit 1
# Same shape as gitops/platform/pipeline/pipelinerun.yaml, with its own release path label.
oc create -f - >/dev/null <<YAML
apiVersion: tekton.dev/v1
kind: PipelineRun
metadata:
  name: $NAME
  namespace: $NS
  labels: {parasol.example/release-path: bypass}
spec:
  pipelineRef: {name: parasol-portal-secure-build}
  params:
    - {name: git-url, value: "$GIT_URL"}
    - {name: revision, value: "$REV"}
    - {name: candidate, value: production}
    - {name: prompt-ref, value: parasol-claims-assistant-system-prompt@production}
    - {name: prompt-file, value: source/gitops/envs/secured/system-prompt.txt}
  timeouts: {pipeline: 1h30m0s}
  taskRunTemplate:
    serviceAccountName: pipeline
  workspaces:
    - name: workspace
      volumeClaimTemplate:
        spec:
          accessModes: ["ReadWriteOnce"]
          resources: {requests: {storage: 2Gi}}
YAML
echo "$NAME started ($GIT_URL @ $REV)"
[ $WAIT = 1 ] || { echo "next: scripts/itsm-release.sh waits with --wait; then scripts/itsm-promote-bypass.sh $NAME"; exit 0; }

result() {  # result <pipeline task> <result name>
  oc get taskrun -n $NS -l "tekton.dev/pipelineRun=$NAME,tekton.dev/pipelineTask=$1" \
    -o jsonpath="{.items[0].status.results[?(@.name==\"$2\")].value}" 2>/dev/null || true
}
done_reason() {  # done_reason <pipeline task>: Succeeded, Failed, ... or empty while running
  oc get taskrun -n $NS -l "tekton.dev/pipelineRun=$NAME,tekton.dev/pipelineTask=$1" \
    -o jsonpath='{.items[0].status.conditions[0].reason}' 2>/dev/null || true
}
for i in $(seq 1 180); do   # 30 min
  b=$(done_reason build-container) v=$(done_reason verify-conforma)
  case "$b" in Failed|TaskRunCancelled|TaskRunTimeout) echo "build-container $b: see oc get taskrun -n $NS -l tekton.dev/pipelineRun=$NAME"; exit 1;; esac
  case "$v" in Succeeded|Failed|TaskRunTimeout) break;; esac
  sleep 10
done
echo "digest:   $(result build-container IMAGE_DIGEST)"
echo "verified: $(result verify-conforma verified) (verify-conforma $v)"
[ "$(result verify-conforma verified)" = true ] || { echo "signature or policy check did not pass: do not promote"; exit 1; }
echo "next: scripts/itsm-promote-bypass.sh $NAME"
