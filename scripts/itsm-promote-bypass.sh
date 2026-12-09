#!/usr/bin/env bash
# Brightline R2-R4: release the secured portal by the signed, labelled bypass (no ITSM evaluation gate yet).
#  1 take the digest build-container produced in the given release run (scripts/itsm-release.sh);
#  2 check it now: a fresh TaskRun of the pipeline's verify-conforma task (`ec validate image` against the
#    signature, the SLSA provenance and policy ec-policy); refuse unless it reports verified=true;
#  3 merge-patch the Argo CD Application env-secured as the pipeline's promote does (image digest, portal replicas
#    1) and label the release: annotation parasol.example/release-mode=bypass. The prompt is the desk prompt from
#    Git (ConfigMap agent-prompt-bypass, AGENT_PROMPT_VERSION=bypass-unreleased); agent-prompt-release is not touched.
# On screen: "gate bypassed for this build; signature verified". Admission trusts the pipeline's ServiceAccount for
# the prompt; that is an authorisation boundary, not proof that an evaluated prompt runs.
# Usage: scripts/itsm-promote-bypass.sh <PipelineRun> [--dry-run]
#        scripts/itsm-promote-bypass.sh --digest sha256:<64 hex> [--dry-run]   (a digest from elsewhere)
#   --dry-run  still runs the signature and policy check (it creates a verification TaskRun), then prints the
#              Application patch instead of applying it: the Application env-secured is not changed
set -euo pipefail
NS=parasol-build APP=env-secured APP_NS=openshift-gitops
IMG_NAME=image-registry.openshift-image-registry.svc:5000/parasol-build/parasol-portal
RUN="" DIGEST="" DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1; shift;;
    --digest) DIGEST="$2"; shift 2;;
    -*) echo "usage: $0 <PipelineRun>|--digest sha256:... [--dry-run]" >&2; exit 2;;
    *) RUN="$1"; shift;;
  esac
done
if [ -z "$DIGEST" ]; then
  [ -n "$RUN" ] || { echo "usage: $0 <PipelineRun>|--digest sha256:... [--dry-run]" >&2; exit 2; }
  DIGEST=$(oc get taskrun -n $NS -l "tekton.dev/pipelineRun=$RUN,tekton.dev/pipelineTask=build-container" \
    -o jsonpath='{.items[0].status.results[?(@.name=="IMAGE_DIGEST")].value}')
fi
echo "$DIGEST" | grep -Eq '^sha256:[0-9a-f]{64}$' || { echo "REFUSED: no valid digest (${DIGEST:-none}) for ${RUN:-the given digest}" >&2; exit 1; }
echo "candidate: $IMG_NAME@$DIGEST${RUN:+ (run $RUN)}"

# 2: the signature and policy check, now, in the cluster (the same task and policy the pipeline uses)
CHECK="brightline-bypass-verify-$(date -u +%Y%m%d-%H%M%S)"
oc create -f - >/dev/null <<YAML
apiVersion: tekton.dev/v1
kind: TaskRun
metadata:
  name: $CHECK
  namespace: $NS
  labels: {parasol.example/release-path: bypass}
spec:
  taskRef: {name: verify-conforma}
  serviceAccountName: pipeline
  timeout: 15m
  params:
    - {name: image, value: "$IMG_NAME"}
    - {name: image-digest, value: "$DIGEST"}
YAML
echo "checking signature and policy: TaskRun $NS/$CHECK"
reason=""
for i in $(seq 1 90); do   # 15 min
  reason=$(oc get taskrun "$CHECK" -n $NS -o jsonpath='{.status.conditions[0].reason}' 2>/dev/null || true)
  case "$reason" in Succeeded|Failed|TaskRunTimeout|TaskRunCancelled) break;; esac
  sleep 10
done
verified=$(oc get taskrun "$CHECK" -n $NS -o jsonpath='{.status.results[?(@.name=="verified")].value}' 2>/dev/null || true)
if [ "$reason" != Succeeded ] || [ "$verified" != true ]; then
  echo "REFUSED: signature or policy check failed for $DIGEST (TaskRun $CHECK: ${reason:-no result}, verified=${verified:-none})." >&2
  echo "         Logs: tkn taskrun logs $CHECK -n $NS   (the Application was not changed)" >&2
  exit 1
fi
echo "signature verified ($CHECK)"

# 3: promote as the pipeline does, labelled as a bypass
PATCH=$(cat <<JSON
{"metadata": {"annotations": {
   "argocd.argoproj.io/refresh": "hard",
   "parasol.example/release-mode": "bypass",
   "parasol.example/promoted-digest": "$DIGEST",
   "parasol.example/promoted-by": "itsm-promote-bypass${RUN:+ $RUN}",
   "parasol.example/signature-check": "$CHECK",
   "parasol.example/prompt-version": "bypass-unreleased"}},
 "spec": {"source": {"kustomize": {
   "images": ["$IMG_NAME=$IMG_NAME@$DIGEST"],
   "replicas": [{"name": "portal", "count": 1}]}}}}
JSON
)
if [ $DRY = 1 ]; then
  echo "DRY RUN: would merge-patch Application $APP_NS/$APP with:"; echo "$PATCH"; exit 0
fi
oc patch application "$APP" -n "$APP_NS" --type merge -p "$PATCH" >/dev/null
echo "patched $APP_NS/$APP; waiting for Synced and Healthy on the digest"
ok=0
for i in $(seq 1 60); do
  s=$(oc get application "$APP" -n "$APP_NS" -o jsonpath='{.status.sync.status} {.status.health.status} {.status.summary.images}')
  case "$s" in "Synced Healthy "*"$DIGEST"*) ok=$((ok+1)); [ $ok -ge 2 ] && break;; *) ok=0;; esac
  sleep 10
done
[ $ok -ge 2 ] || { echo "NOT CONVERGED: $APP did not reach Synced/Healthy on $DIGEST in 10 min" >&2; exit 1; }
echo "RELEASED (bypass): $APP runs $IMG_NAME@$DIGEST. Gate bypassed for this build; signature verified."
