#!/usr/bin/env bash
# Build the portal image in-cluster from the local source (binary build). Re-run after any code change.
# desk-free runs :latest. The secured portal runs the pipeline-built, signed digest (scripts/pipeline-runs.sh); the
# first build is also kept as parasol-portal:unsigned, an unsigned image that admission refuses.
# The six desk servers are built by scripts/itsm-build.sh.
# Usage: scripts/build-images.sh
set -euo pipefail
cd "$(dirname "$0")/.."
for i in $(seq 1 45); do oc get bc -n desk-build parasol-portal >/dev/null 2>&1 && break; echo "$(date +%T) waiting for BuildConfigs from Argo ($i/45)"; sleep 20; done
timeout 1200 oc start-build parasol-portal -n desk-build --from-dir=apps/parasol-portal/app --follow --wait \
  || { echo "the build failed: oc get builds -n desk-build; re-run scripts/build-images.sh"; exit 1; }
oc get istag parasol-portal:unsigned -n desk-build >/dev/null 2>&1 || \
  oc tag desk-build/parasol-portal:latest desk-build/parasol-portal:unsigned
oc rollout restart deploy/portal -n desk-free 2>/dev/null || true
