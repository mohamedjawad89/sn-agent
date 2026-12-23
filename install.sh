#!/usr/bin/env bash
# Install the "AI Agents in Production" demo on an OpenShift 4.22 cluster. Needs only `oc`, logged in as a cluster
# admin. This script starts the install and watches it; Argo CD does the rest: the root Application parasol
# (gitops/bootstrap) builds the installer image in-cluster, runs each step as a Job (scripts/install-step.sh) and
# creates the demo's Applications. Expected total: 75-120 min on a bare cluster, plus the
# builds of the six desk tool servers. Idempotent: run it again after a
# failure or a WARN (a new sync, every step again).
#   ./install.sh                 install, or re-run every step
#   ./install.sh --step <name>   re-run one step: operators secrets keycloak rhoai images identities maas supply-chain
#                                demo release desk-images status
#   ./install.sh --apps          after a commit that changes gitops/bootstrap/apps: re-render only the demo's
#                                Applications from the root Application (no step runs; promoted image pins are kept).
#                                Also applies ITSM_BACKEND when it is set: the way to change the secured desk's data
#   ./install.sh --servicenow    write only the ServiceNow values to Secret itsm-servicenow: no step runs, no other Secret
#                                changes; exit 0 only if it was written
# Settings: install.env (copy install.env.example; INSTALL_ENV=<file> reads another file). The three keys go to the
# Secret install-secrets in namespace parasol-install, never to Git; everything else is a value of the root Application.
# The ServiceNow values, when set, go from here straight to Secret itsm-servicenow (a full run, --step secrets, --servicenow):
# they reach no step Job and no other Secret.
{ set +x; } 2>/dev/null   # never trace: install.env holds credentials (bash -x install.sh traces nothing past here)
set -euo pipefail
cd "$(dirname "$0")"
NS=parasol-install GNS=openshift-gitops
STEP=""; [ "${1:-}" = --step ] && STEP="${2:?usage: $0 [--step <name>|--apps|--servicenow]}"
ENVF="${INSTALL_ENV:-install.env}"
case "$ENVF" in /*|./*) ;; *) ENVF="./$ENVF";; esac
if [ -f "$ENVF" ]; then set -a; . "$ENVF"; set +a; echo "settings read from $ENVF"; fi

case "${ITSM_BACKEND:-}" in ""|memory|servicenow) ;; *) echo "install.sh: ITSM_BACKEND must be memory or servicenow" >&2; exit 1;; esac
command -v oc >/dev/null || { echo "install.sh: oc is required" >&2; exit 1; }
[ "$(oc auth can-i '*' '*' --all-namespaces 2>/dev/null)" = yes ] || { echo "install.sh: log in with oc as a cluster admin" >&2; exit 1; }
# The desk's ServiceNow instance: Secret itsm-servicenow in itsm-secured, read by its four ServiceNow servers. All four
# values, or none (not set, or still the example's placeholder): none leaves the Secret as it is (made by hand, or
# absent). The values reach oc only as a manifest on standard input, never as command arguments, and oc's own output
# is not shown (it could echo the object). Server-side apply with a field manager of its own and without forcing: the
# install owns only these four keys, keys added by hand (SN_SCOPE) stay, and a key another manager set to a different
# value is a conflict: the Secret is then left unchanged and a WARN says so. Returns 0 only when the Secret was written.
# servicenow_secret [namespace]: with that word (an install, before Argo CD made it) a missing namespace is created first.
servicenow_secret() {
  local v set="" unset=""
  for v in SN_URL SN_CLIENT_ID SN_CLIENT_SECRET SN_KB_BASE; do
    case "${!v:-}" in ""|*"<"*">"*) unset="$unset $v";; *) set="$set $v";; esac
  done
  if [ -z "$set" ]; then echo "Secret itsm-servicenow: skipped (no ServiceNow values in install.env)"; return 1; fi
  if [ -n "$unset" ]; then
    echo "WARN: Secret itsm-servicenow not written: install.env sets$set but not$unset (fill in all four, then ./install.sh --servicenow)"
    return 1
  fi
  [ "${1:-}" != namespace ] || oc get ns itsm-secured >/dev/null 2>&1 || oc create ns itsm-secured >/dev/null 2>&1 || true
  local err rc=1
  if err=$( { printf 'apiVersion: v1\nkind: Secret\nmetadata: {name: itsm-servicenow, namespace: itsm-secured}\ntype: Opaque\ndata:\n'
              for v in SN_URL SN_CLIENT_ID SN_CLIENT_SECRET SN_KB_BASE; do   # printf is a builtin: base64 reads the value on stdin
                printf '  %s: %s\n' "$v" "$(printf '%s' "${!v}" | base64 | tr -d '\n')"
              done; } | oc apply --server-side --field-manager=parasol-install-servicenow -f - 2>&1 >/dev/null ); then
    echo "Secret itsm-servicenow: written from install.env (the servers read it at their next start)"; rc=0
  elif printf '%s' "$err" | grep -qi conflict; then
    echo "WARN: Secret itsm-servicenow left unchanged: it already holds other values for keys of install.env, set by hand or another tool." \
         "Keep it, or delete it (oc delete secret itsm-servicenow -n itsm-secured), then ./install.sh --servicenow"
  else
    echo "WARN: Secret itsm-servicenow not written (oc apply failed; check oc whoami and that namespace itsm-secured is there, then ./install.sh --servicenow)"
  fi
  err=""; return $rc
}
if [ "${1:-}" = --servicenow ]; then rc=0; servicenow_secret || rc=$?; exit $rc; fi

if [ "${1:-}" = --apps ]; then
  # The root Application has no automated sync (a full sync runs every step), so a change to an Application under
  # gitops/bootstrap/apps reaches the cluster only through a sync of the root. This one syncs just the Applications
  # that are OutOfSync there, with no hooks, so no install step runs; ignoreDifferences keeps the promoted pins.
  root() { oc get application parasol -n $GNS -o jsonpath="$1"; }
  [ -n "$(root '{.metadata.name}')" ] || { echo "no root Application parasol: run ./install.sh first" >&2; exit 1; }
  [ -z "$(root '{.operation}')" ] || { echo "a sync of the root is running: try again when it ends" >&2; exit 1; }
  if [ -n "${ITSM_BACKEND:-}" ]; then
    oc patch application parasol -n $GNS --type merge -p '{"spec":{"source":{"helm":{"valuesObject":{"env":{"ITSM_BACKEND":"'"$ITSM_BACKEND"'"}}}}}}' >/dev/null
    echo "data of the secured desk: $ITSM_BACKEND"
  fi
  # Compare with Git now (Argo CD otherwise re-compares only every few minutes): right after a push the status
  # would still say in sync. Argo CD removes the annotation when the comparison is done.
  oc annotate application parasol -n $GNS argocd.argoproj.io/refresh=normal --overwrite >/dev/null
  for i in $(seq 1 36); do [ -z "$(root '{.metadata.annotations.argocd\.argoproj\.io/refresh}')" ] && break; sleep 5; done
  [ -z "$(root '{.metadata.annotations.argocd\.argoproj\.io/refresh}')" ] || { echo "the root did not refresh within 3 min" >&2; exit 1; }
  cond="$(root '{range .status.conditions[*]}{.type}: {.message}{"\n"}{end}' | grep -i error || true)"
  [ -z "$cond" ] || { echo "the root cannot compare with Git: $cond" >&2; exit 1; }
  rows="$(root '{range .status.resources[?(@.kind=="Application")]}{.name} {.status}{"\n"}{end}')"
  [ -n "$rows" ] || { echo "the root lists no Applications (no comparison yet?)" >&2; exit 1; }
  unknown="$(echo "$rows" | awk '$2!="OutOfSync" && $2!="Synced" {print $1}')"
  [ -z "$unknown" ] || { echo "Argo CD does not know the state of:" $unknown "(nothing was synced; try again)" >&2; exit 1; }
  [ -z "${ITSM_BACKEND:-}" ] || grep -q '^env-itsm-secured ' <<<"$rows" \
    || { echo "Application env-itsm-secured is not among the root's Applications: ITSM_BACKEND has nothing to change" >&2; exit 1; }
  data_set() {   # with ITSM_BACKEND: the Application of the secured tool servers must hold the setting, or it was not applied
    [ -n "${ITSM_BACKEND:-}" ] || return 0
    local got want   # every patch of that ConfigMap, as text: exactly the one of gitops/bootstrap/apps/env-itsm-secured.yaml
    want="$(printf 'ConfigMap\n- op: replace\n  path: /data/ITSM_BACKEND\n  value: %s\n---' "$ITSM_BACKEND")"
    got="$(oc get application env-itsm-secured -n $GNS -o jsonpath='{range .spec.source.kustomize.patches[?(@.target.name=="itsm-backend")]}{.target.kind}{"\n"}{.patch}{"\n---\n"}{end}')" \
      || { echo "could not read Application env-itsm-secured: check with scripts/itsm-backend.sh $ITSM_BACKEND" >&2; exit 1; }
    [ "$got" = "$want" ] || { echo "ITSM_BACKEND=$ITSM_BACKEND did not reach Application env-itsm-secured: run ./install.sh --apps again" >&2; exit 1; }
  }
  list="$(echo "$rows" | awk '$2=="OutOfSync" {print $1}')"
  [ -n "$list" ] || data_set
  [ -n "$list" ] || { echo "all Applications of the root are in sync with Git"; exit 0; }
  res="$(for a in $list; do printf '{"group":"argoproj.io","kind":"Application","name":"%s"},' "$a"; done)"
  oc patch application parasol -n $GNS --type merge -p "{\"operation\":{\"initiatedBy\":{\"username\":\"install.sh --apps\"},\"sync\":{\"syncOptions\":[\"RespectIgnoreDifferences=true\"],\"resources\":[${res%,}]}}}" >/dev/null
  echo "syncing:" $list
  for i in $(seq 1 60); do [ -z "$(root '{.operation}')" ] && break; sleep 5; done
  phase="$(root '{.status.operationState.phase}')"
  echo "root sync: $phase $(root '{.status.operationState.message}')"
  [ -z "$(root '{.operation}')" ] || { echo "the sync is still running after 5 min: watch it in Argo CD" >&2; exit 1; }
  [ "$phase" = Succeeded ] || exit 1
  data_set
  exit 0
fi
missing=""
for v in AGENT_ENDPOINT AGENT_KEY GUARD_ENDPOINT GUARD_KEY JUDGE_ENDPOINT JUDGE_KEY; do
  case "${!v:-}" in ""|*"<"*">"*) missing="$missing $v";; esac   # unset, or still the example placeholder
done
[ -z "$missing" ] || { echo "install.sh: missing required settings:$missing (copy install.env.example to install.env and fill it in)" >&2; exit 1; }

# The repository the cluster follows and builds: never another one than this setting or this clone's origin.
REPO_URL="${REPO_URL:-$(git remote get-url origin 2>/dev/null || true)}"
[ -n "$REPO_URL" ] || [ -n "$STEP" ] || { echo "install.sh: set REPO_URL in install.env: this folder is no clone with an origin (a ZIP download?)" >&2; exit 1; }
REPO_REVISION="${REPO_REVISION:-main}"
if [ -z "$STEP" ]; then   # checked before anything prints or stores the address; a step uses the stored settings
  . scripts/repo-source.sh
  repo_source || { echo "install.sh: set REPO_URL (and REPO_REVISION) in install.env" >&2; exit 1; }
fi

job_yaml() {  # $1 step, $2 Job name: the step's Job, as gitops/bootstrap/templates/jobs.yaml renders it
  local limit=3600; [ "$1" != desk-images ] || limit=8400   # that step's own limit is 8,100 s (scripts/install-step.sh)
  cat <<YAML
apiVersion: batch/v1
kind: Job
metadata: {name: $2, namespace: $NS}
spec:
  backoffLimit: 0
  activeDeadlineSeconds: $limit
  template:
    metadata: {labels: {parasol-install/step: $1}}
    spec:
      serviceAccountName: installer
      restartPolicy: Never
      containers:
        - name: step
          image: image-registry.openshift-image-registry.svc:5000/$NS/installer:latest
          imagePullPolicy: Always
          command: [bash, -c]
          args:
            - |
              set -e
              t=/var/run/secrets/kubernetes.io/serviceaccount
              oc login --server=https://kubernetes.default.svc --token="\$(cat \$t/token)" --certificate-authority=\$t/ca.crt >/dev/null
              git clone -q --depth 1 -b "\$REPO_REVISION" "\$REPO_URL" /work/repo
              exec /work/repo/scripts/install-step.sh $1
          env: [{name: HOME, value: /work}]
          envFrom: [{configMapRef: {name: install-values}}, {secretRef: {name: install-secrets}}]
          resources: {requests: {cpu: 100m, memory: 256Mi}, limits: {memory: 1Gi}}
          securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}, runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}
          volumeMounts: [{name: work, mountPath: /work}]
      volumes: [{name: work, emptyDir: {}}]
YAML
}

case "$STEP" in ""|secrets) servicenow_secret namespace || true;; esac   # the lines above say what to do; the install goes on

if [ -n "$STEP" ]; then   # one step, as a Job of its own; the settings are those of the last install.sh run
  oc get cm install-values -n $NS >/dev/null 2>&1 || { echo "install.sh: run ./install.sh first" >&2; exit 1; }
  j="install-$STEP-rerun"
  oc delete job "$j" -n $NS --ignore-not-found --wait >/dev/null
  job_yaml "$STEP" "$j" | oc create -f - >/dev/null
  echo "re-running step $STEP (Job $j)"
  for i in $(seq 1 60); do oc logs "job/$j" -n $NS --tail=1 >/dev/null 2>&1 && break; sleep 5; done
  oc logs -f "job/$j" -n $NS || true
  for i in $(seq 1 12); do
    [ "$(oc get job "$j" -n $NS -o jsonpath='{.status.succeeded}')" = 1 ] && { echo "step $STEP: done"; exit 0; }
    [ "$(oc get job "$j" -n $NS -o jsonpath='{.status.failed}')" = 1 ] && break; sleep 5
  done
  echo "step $STEP: failed (oc logs job/$j -n $NS)"; exit 1
fi

# Settings and the names derived from them (same rules as before: DNS-1123 object names from model ids)
export AGENT_MODEL="${AGENT_MODEL:-qwen3-14b}" GUARD_MODEL="${GUARD_MODEL:-granite-guardian-3-1-8b}"
export JUDGE_MODEL="${JUDGE_MODEL:-gpt-oss-120b}"
dns_name() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g' | cut -c1-63 | sed -E 's/^-+|-+$//g'; }
AGENT_MODEL_NAME="$(dns_name "$AGENT_MODEL")" GUARD_MODEL_NAME="$(dns_name "$GUARD_MODEL")" JUDGE_MODEL_NAME="$(dns_name "$JUDGE_MODEL")"
CLUSTER_DOMAIN="$(oc get dns cluster -o jsonpath='{.spec.baseDomain}')"
host() { echo "$1" | sed -E 's#https?://([^/:]+).*#\1#'; }
port() { local p; p="$(echo "$1" | sed -nE 's#https?://[^/:]+:([0-9]+).*#\1#p')"; echo "${p:-443}"; }
AGENT_HOST="$(host "$AGENT_ENDPOINT")" AGENT_PORT="$(port "$AGENT_ENDPOINT")" GUARD_HOST="$(host "$GUARD_ENDPOINT")"
JUDGE_HOST="$(host "$JUDGE_ENDPOINT")"
# Keycloak: a lab instance in namespace keycloak is reused (realm msg is imported into it); else this demo's own.
# Secured workloads reach it by its in-cluster Service; the tokens keep the public issuer.
KC=true
if oc get application platform-keycloak-instance -n $GNS >/dev/null 2>&1; then KC=true
elif [ -n "$(oc get keycloaks.k8s.keycloak.org -n keycloak -o name 2>/dev/null)" ]; then KC=false; fi
if [ -z "${KEYCLOAK_INTERNAL_URL:-}" ]; then
  if [ $KC = true ]; then KEYCLOAK_INTERNAL_URL=http://keycloak-service.keycloak.svc:8080
  elif oc get svc keycloak -n keycloak >/dev/null 2>&1; then KEYCLOAK_INTERNAL_URL=https://keycloak.keycloak.svc:8443
  else KEYCLOAK_INTERNAL_URL=https://keycloak-service.keycloak.svc:8443; fi
fi
echo "Cluster $CLUSTER_DOMAIN, repo $REPO_URL@$REPO_REVISION, agent $AGENT_MODEL@$AGENT_HOST, guard $GUARD_MODEL@$GUARD_HOST, judge $JUDGE_MODEL@$JUDGE_HOST"
echo "Keycloak: $([ $KC = true ] && echo "this demo's instance" || echo "the lab's instance"), in-cluster $KEYCLOAK_INTERNAL_URL"

echo "==> OpenShift GitOps"
if oc get deploy openshift-gitops-server -n $GNS >/dev/null 2>&1; then echo "already installed: OpenShift GitOps"
else
  echo "installing: OpenShift GitOps"
  oc apply -f - <<'YAML'
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata: {name: openshift-gitops-operator, namespace: openshift-operators}
spec: {channel: latest, installPlanApproval: Automatic, name: openshift-gitops-operator, source: redhat-operators, sourceNamespace: openshift-marketplace}
YAML
  for i in $(seq 1 45); do oc get deploy openshift-gitops-server -n $GNS >/dev/null 2>&1 && break; echo "$(date +%T) waiting for GitOps operator ($i/45)"; sleep 20; done
fi
oc rollout status deploy/openshift-gitops-server -n $GNS --timeout=600s
oc adm policy add-cluster-role-to-user cluster-admin -z openshift-gitops-argocd-application-controller -n $GNS >/dev/null
# The operator default (2Gi) is too small for this demo with OpenShift AI: the controller stalls at the limit and every
# app shows Unknown/Missing. Raise it to 4Gi; the pod is deleted because a StatefulSet does not replace a pod that is not Ready.
lim=$(oc get argocd openshift-gitops -n $GNS -o jsonpath='{.spec.controller.resources.limits.memory}')
small=""
case "$lim" in *Gi) [ "${lim%Gi}" -lt 4 ] 2>/dev/null && small=y;; *Mi) [ "${lim%Mi}" -lt 4096 ] 2>/dev/null && small=y;; "") small=y;; esac
if [ -n "$small" ]; then
  echo "Argo CD application controller memory limit ${lim:-unset} -> 4Gi"
  oc patch argocd openshift-gitops -n $GNS --type merge \
    -p '{"spec":{"controller":{"resources":{"limits":{"cpu":"2","memory":"4Gi"},"requests":{"cpu":"500m","memory":"2Gi"}}}}}'
  for i in $(seq 1 20); do
    [ "$(oc get sts openshift-gitops-application-controller -n $GNS -o jsonpath='{.spec.template.spec.containers[0].resources.limits.memory}')" = 4Gi ] && break; sleep 5
  done
  oc delete pod openshift-gitops-application-controller-0 -n $GNS --ignore-not-found
  oc rollout status sts/openshift-gitops-application-controller -n $GNS --timeout=300s
fi

echo "==> Namespace $NS, Secret install-secrets (the three model keys)"
oc get ns $NS >/dev/null 2>&1 || oc create ns $NS >/dev/null
oc -n $NS create secret generic install-secrets --from-literal=AGENT_KEY="$AGENT_KEY" --from-literal=GUARD_KEY="$GUARD_KEY" \
  --from-literal=JUDGE_KEY="$JUDGE_KEY" --dry-run=client -o yaml | oc apply -f - >/dev/null

echo "==> Root Application parasol"
# The data of the secured desk: the setting, or what this cluster already has, or ServiceNow. Without the second a
# repeated install that lacks the setting would move a desk on built-in data to ServiceNow.
if [ -z "${ITSM_BACKEND:-}" ]; then
  ITSM_BACKEND="$(oc get application parasol -n $GNS --ignore-not-found -o jsonpath='{.spec.source.helm.valuesObject.env.ITSM_BACKEND}')" \
    || { echo "install.sh: could not read the installed settings; set ITSM_BACKEND (memory or servicenow) and run it again" >&2; exit 1; }
  ITSM_BACKEND="${ITSM_BACKEND:-servicenow}"
  case "$ITSM_BACKEND" in memory|servicenow) ;; *)
    echo "install.sh: the cluster holds a data setting that is neither memory nor servicenow; set ITSM_BACKEND and run it again" >&2; exit 1;; esac
fi
echo "data of the secured desk: $ITSM_BACKEND"
q() { printf '"%s"' "$(printf '%s' "$1" | sed 's/[\\"]/\\&/g')"; }   # a YAML double-quoted string
VALS=""
for v in CLUSTER_DOMAIN REPO_URL REPO_REVISION AGENT_ENDPOINT AGENT_MODEL AGENT_MODEL_NAME AGENT_HOST AGENT_PORT \
         GUARD_ENDPOINT GUARD_MODEL GUARD_MODEL_NAME GUARD_HOST JUDGE_ENDPOINT JUDGE_MODEL JUDGE_MODEL_NAME JUDGE_HOST \
         KEYCLOAK_INTERNAL_URL \
         RHOAI_CHANNEL RHOAI_CSV SKIP_BUILDS SKIP_SEED SERVICENOW_URL FRAME_CONSOLES ITSM_BACKEND; do
  [ -n "${!v+x}" ] && VALS="$VALS
          $v: $(q "${!v}")"   # optional ones only when set (RHOAI_CSV set and empty means: latest, Automatic)
done
oc apply -f - <<YAML
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: parasol, namespace: $GNS}
spec:
  project: default
  destination: {server: https://kubernetes.default.svc, namespace: $NS}
  source:
    repoURL: $(q "$REPO_URL")
    targetRevision: $(q "$REPO_REVISION")
    path: gitops/bootstrap
    helm:
      valuesObject:
        keycloakInstance: $KC
        env:$VALS
  # The release pipeline promotes a release onto this Application (images, replicas): a sync keeps the live pin.
  ignoreDifferences:
    - {group: argoproj.io, kind: Application, name: env-secured, jsonPointers: [/spec/source/kustomize/images, /spec/source/kustomize/replicas]}
  # No automated sync: every sync runs every step, so a sync starts only from install.sh.
  syncPolicy:
    syncOptions: [RespectIgnoreDifferences=true]
YAML
if [ -n "$(oc get application parasol -n $GNS -o jsonpath='{.operation}')" ]; then echo "a sync is already running: watching it"
else
  oc patch application parasol -n $GNS --type merge \
    -p '{"operation":{"initiatedBy":{"username":"install.sh"},"sync":{"syncStrategy":{"hook":{}}}}}' >/dev/null
  echo "sync started"
fi

echo "==> Watching (every 30 s): Argo CD console https://$(oc get route openshift-gitops-server -n $GNS -o jsonpath='{.spec.host}')/applications/$GNS/parasol"
STEPS="image operators secrets keycloak rhoai images identities maas supply-chain demo release desk-images status"
last=""
while :; do
  op="$(oc get application parasol -n $GNS -o jsonpath='{.operation.sync}')"
  phase="$(oc get application parasol -n $GNS -o jsonpath='{.status.operationState.phase}')"
  line=""
  for s in $STEPS; do
    st="$(oc get job install-$s -n $NS -o jsonpath='{.status.succeeded}/{.status.failed}/{.status.active}' 2>/dev/null || true)"
    case "$st" in 1/*) line="$line $s:done";; */1/*) line="$line $s:FAILED";; */*/1) line="$line $s:running"; cur=$s;; esac
  done
  msg="$(date +%T) ${phase:-Pending}:${line:- starting}"
  [ -n "${cur:-}" ] && msg="$msg | $(oc logs job/install-$cur -n $NS --tail=1 2>/dev/null | cut -c1-120)"
  [ "$msg" = "$last" ] || echo "$msg"; last="$msg"; cur=""
  if [ -z "$op" ] && [ "$phase" = Succeeded ]; then
    oc logs job/install-status -n $NS 2>/dev/null || true
    w="$(for s in $STEPS; do oc logs job/install-$s -n $NS 2>/dev/null | grep -A1 '^WARN:' | grep -v '^--$' || true; done)"
    [ -n "$w" ] && printf '\nFinished with warnings (each: what, then the command to re-run):\n%s\n' "$w"
    exit 0
  fi
  if [ -z "$op" ] && { [ "$phase" = Failed ] || [ "$phase" = Error ]; }; then
    echo "Install stopped: $(oc get application parasol -n $GNS -o jsonpath='{.status.operationState.message}')"
    for s in $STEPS; do
      [ "$(oc get job install-$s -n $NS -o jsonpath='{.status.failed}' 2>/dev/null)" = 1 ] || continue
      echo "--- step $s failed, last lines:"; oc logs job/install-$s -n $NS --tail=30 2>/dev/null || true
      echo "Fix the cause, then re-run: ./install.sh (all steps) or ./install.sh --step $s (this step only)"
    done
    exit 1
  fi
  sleep 30
done
