#!/usr/bin/env bash
# install-step.sh <step> : one step of the install, run by an Argo CD hook Job of the root Application desk
# (gitops/bootstrap, started by install.sh) from a clone of this repository, in the installer image.
# Environment: the values ConfigMap install-values (non-secret settings computed by install.sh) and the Secret
# install-secrets (AGENT_KEY, GUARD_KEY, JUDGE_KEY). A WARN is printed with its re-run command and the
# step continues (install.sh lists them at the end); only a failed precondition exits 1.
# Steps, in order: operators secrets keycloak rhoai | images identities maas supply-chain demo release desk-images status
{ set +x; } 2>/dev/null   # never trace: the environment holds the keys of install-secrets
set -uo pipefail
cd "$(dirname "$0")/.."
STEP="${1:?usage: $0 <step>}"
log(){ printf '\n==> %s\n' "$*"; }
warn(){ printf 'WARN: %s\n  re-run: %s\n' "$1" "$2"; }

case "$STEP" in
operators)
  log "Operators (each: already installed, or installing) and wait for all CSVs"
  kustomize build gitops/bootstrap/operators | scripts/ensure-operators.py \
    || { echo "An operator did not reach Succeeded (see FAILED above). Fix or wait, then re-run: ./install.sh --step operators"; exit 1; }
  ;;
secrets)
  log "Secrets that never go to Git"
  for ns in desk-free desk-secured desk-build desk-eval models-as-a-service redhat-ai-gateway-infra; do
    oc get ns $ns >/dev/null 2>&1 || oc create ns $ns >/dev/null
  done
  scripts/gen-trusted-keys.sh
  for ns in desk-free desk-secured; do   # desk-secured's is replaced by a MaaS key in step maas
    oc -n $ns create secret generic maas-credentials --from-literal=GENAI_API_KEY="$AGENT_KEY" --dry-run=client -o yaml | oc apply -f - >/dev/null
  done
  oc -n desk-secured delete secret agent-service-identity --ignore-not-found >/dev/null   # retired dev/dev service identity
  scripts/maas-ext-model-secrets.sh   # upstream keys: agent model <- AGENT_KEY, guard <- GUARD_KEY, judge <- JUDGE_KEY
  ns=redhat-ai-gateway-infra   # MaaS API database (gitops/platform/rhoai/maas-db.yaml): password generated once, never printed
  if ! oc get secret maas-postgres -n $ns >/dev/null 2>&1; then
    pw=$(openssl rand -hex 16)
    oc -n $ns create secret generic maas-postgres --from-literal=user=maas --from-literal=password="$pw" >/dev/null
    oc -n $ns create secret generic maas-db-config --from-literal=DB_CONNECTION_URL="postgresql://maas:${pw}@maas-postgres.${ns}.svc:5432/maas?sslmode=disable" >/dev/null
    unset pw; echo "MaaS database secrets created"
  fi
  ;;
keycloak)
  log "Keycloak instance"
  if [ "$KC_APP" = 1 ]; then   # this demo's own instance (Application platform-keycloak-instance, rendered by the chart)
    echo "Keycloak: this demo's instance (gitops/platform/keycloak-instance) at https://sso.apps.$CLUSTER_DOMAIN"
    oc get ns keycloak >/dev/null 2>&1 || oc create ns keycloak >/dev/null
    oc get secret keycloak-db -n keycloak >/dev/null 2>&1 || \
      oc -n keycloak create secret generic keycloak-db --from-literal=username=keycloak --from-literal=password="$(openssl rand -hex 16)" >/dev/null
  else
    echo "already installed: Keycloak ($(oc get keycloaks.k8s.keycloak.org -n keycloak -o name | head -1)), realm msg is imported into it"
    [ -n "$(oc get keycloaks.k8s.keycloak.org keycloak -n keycloak -o name 2>/dev/null)" ] || \
      warn "the lab Keycloak in namespace keycloak is not named 'keycloak' (keycloakCRName)" "edit gitops/platform/keycloak/realm-msg-import.yaml"
  fi
  scripts/java4shell-keycloak.sh || warn "java4shell mitigation not applied to Keycloak" "./install.sh --step keycloak"
  ;;
rhoai)
  log "OpenShift AI platform (DSCInitialization, DataScienceCluster, dashboard config)"
  scripts/rhoai-enable.sh || warn "OpenShift AI platform objects not complete" "./install.sh --step rhoai"
  ;;
images)
  log "Images (built from this revision; the secured portal is built by the release pipeline)"
  if [ "${SKIP_BUILDS:-0}" = 1 ]; then echo "SKIP_BUILDS=1"
  else scripts/build-images.sh || warn "an image build failed" "./install.sh --step images"
    # Keycloak with the agent mapper (the desk does not use the mapper); an image change restarts Keycloak once
    scripts/keycloak-agent-image.sh || warn "Keycloak agent image not applied; the desk does not need it" "./install.sh --step images"
  fi
  ;;
identities)
  log "Keycloak realm msg, portal login client, the desk agent's sign-in, the people who sign in"
  for i in $(seq 1 60); do curl -skf "https://sso.apps.$CLUSTER_DOMAIN/realms/msg" >/dev/null && break
    echo "$(date +%T) waiting for realm msg at https://sso.apps.$CLUSTER_DOMAIN ($i/60)"; sleep 15; done
  scripts/portal-oidc-client.sh || warn "portal login or the desk agent's sign-in not complete (the last line above says which)" "./install.sh --step identities"
  # lena, omar and msg-admin; random passwords in Secret keycloak/desk-users, made once, never printed
  scripts/itsm-identities.sh users || warn "the users lena, omar and msg-admin are not complete: nobody can sign in to the desk (the last line above says why)" "./install.sh --step identities"
  ;;
maas)
  log "MaaS: Authorino TLS, tiers, keys"
  for i in $(seq 1 40); do oc rollout status deploy/guardrails-proxy -n desk-secured --timeout=5s >/dev/null 2>&1 && break
    echo "$(date +%T) waiting for guardrails-proxy (Argo platform-guardrails) ($i/40)"; sleep 15; done
  scripts/kuadrant-ready.sh || warn "Kuadrant not Ready: no AuthPolicy is enforced (MaaS keys fail with 500)" "./install.sh --step maas"
  scripts/authorino-tls.sh || warn "Authorino TLS not complete (the last == line above says what is missing); MaaS keys fail until it is" "./install.sh --step maas"
  for i in $(seq 1 60); do [ "$(oc get datasciencecluster -o jsonpath='{.items[0].status.conditions[?(@.type=="ModelsAsAServiceReady")].status}')" = True ] && break; echo "$(date +%T) waiting for ModelsAsAServiceReady ($i/60)"; sleep 30; done
  kustomize build gitops/platform/maas-tiers | envsubst '$GUARD_HOST $GUARD_MODEL $GUARD_MODEL_NAME $AGENT_MODEL_NAME' | oc apply -f - \
    || warn "MaaS tiers not applied (MaaS CRDs not ready?)" "./install.sh --step maas"
  scripts/maas-ready.sh || warn "the MaaS gateway is not ready: the keys below fail (the last line above says why)" "./install.sh --step maas"
  scripts/maas-key.sh || warn "no MaaS key minted; desk-secured keeps the upstream key" "./install.sh --step maas"
  scripts/maas-portal-keys.sh || warn "secured portal per-group MaaS keys (STAFF/CONTRACTOR) missing; the secured portal cannot start" "./install.sh --step maas"
  scripts/maas-tier-keys.sh || warn "tier keys missing; NeMo (desk-nemo-judge) cannot start, sn-incident tool calls are refused" "./install.sh --step maas"
  scripts/maas-model-keys.sh || warn "per-model Secrets not all created" "./install.sh --step maas"
  scripts/maas-eval-key.sh || warn "release-eval MaaS key not minted yet" "./install.sh --step maas"
  ;;
supply-chain)
  log "Supply chain (SPIRE, Trusted Artifact Signer, cosign key, admission)"
  scripts/supply-chain.sh || warn "supply chain incomplete" "./install.sh --step supply-chain"
  ;;
demo)
  log "Demo data, consoles, catalogs"
  if [ "${SKIP_SEED:-0}" = 1 ]; then echo "SKIP_SEED=1"
  else scripts/seed-demo.sh || warn "demo data incomplete (the lines above name each step)" "./install.sh --step demo"; fi
  # Off by default: it changes browser security headers for every application on the cluster. Off never undoes it: a
  # cluster may have header rules of its own.
  if [ "${FRAME_CONSOLES:-}" = 1 ]; then
    scripts/showroom-framing.sh || warn "console framing headers not applied; Showroom console tabs stay blank" "./install.sh --step demo"
  else echo "FRAME_CONSOLES is not 1: router headers not touched; open Identity, OpenShift Console and Argo CD in browser tabs of their own"; fi
  scripts/console-plugins.sh || warn "console plugins not enabled; the PipelineRun graph and the Connectivity Link views will be missing" "./install.sh --step demo"
  envsubst '$CLUSTER_DOMAIN' < gitops/platform/mcp-catalog/gen-ai-mcp-servers.yaml | oc apply -f - >/dev/null \
    || warn "MSG MCP gateway missing from Gen AI studio AI asset endpoints" "./install.sh --step demo"
  ;;
release)
  log "First release: two runs build and sign the portal image (~20-30 min). The evaluation gate stops both with gate_error before scoring, so nothing is promoted"
  scripts/pipeline-runs.sh --wait || warn "production release not promoted (expected: gate_error); the secured portal stays at 0 replicas until scripts/itsm-release.sh and scripts/itsm-promote-bypass.sh, see README, Release the secured portal" "./install.sh --step release"
  ;;
desk-images)
  log "Desk tool servers: build the six images, then roll them out (stopped after 2 h 15 min)"
  if [ "${SKIP_BUILDS:-0}" = 1 ]; then echo "SKIP_BUILDS=1"
  else
    # One limit for all of it, below the Job's own (8,400 s, gitops/bootstrap/values.yaml and install.sh): a Job that hits
    # its limit stops the whole install, this only warns. A step of its own after release: it cannot stop the platform steps.
    rc=0; timeout -k 30 8100 scripts/itsm-build.sh || rc=$?
    case $rc in
      0) ;;
      3) warn "the desk images are built, but not every tool server is ready (the lines above name them; a server set to ServiceNow needs Secret itsm-servicenow first)" "./install.sh --step desk-images" ;;
      124|137) warn "the desk images were not finished within 8,100 s" "./install.sh --step desk-images" ;;
      *) warn "a desk image was not built; the desk's tool servers cannot start" "./install.sh --step desk-images" ;;
    esac
  fi
  ;;
status)
  scripts/status.sh || true
  echo; echo "Showroom guide: https://showroom-desk-guide.apps.$CLUSTER_DOMAIN"
  ;;
*) echo "unknown step: $STEP" >&2; exit 2;;
esac
exit 0
