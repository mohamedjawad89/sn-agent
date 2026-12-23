#!/usr/bin/env bash
# Build the ITSM tool servers in-cluster from the local source (binary builds, BuildConfigs in
# gitops/platform/builds), two at a time, then restart them in itsm-free and itsm-secured.
# Usage: scripts/itsm-build.sh [module ...|all]   modules: sn-incident sn-change sn-knowledge sn-cmdb service-health package-ops
# Exit: 0 all built and rolled out, 1 a build failed (nothing was restarted), 3 the images are built but a server is not
# ready or a namespace is not there, 2 wrong arguments. Its waits add up to 8,100 s: 900 for the BuildConfigs, three
# pairs of builds at 1,200, twelve rollouts at 300. The other oc calls come on top and have no limit of their own, so on its own this
# can take longer. The install step desk-images (scripts/install-step.sh) stops it after 8,100 s, whatever it is doing.
set -euo pipefail
cd "$(dirname "$0")/.."
ALL="sn-incident sn-change sn-knowledge sn-cmdb service-health package-ops"
want="${*:-all}"; [ "$want" = all ] && want="$ALL"
for m in $want; do
  case " $ALL " in *" $m "*) ;; *) echo "unknown module: $m (one of: $ALL)" >&2; exit 2;; esac
done
for i in $(seq 1 45); do oc get bc -n parasol-build sn-incident >/dev/null 2>&1 && break; echo "$(date +%T) waiting for BuildConfigs from Argo ($i/45)"; sleep 20; done

# One source upload per build: the context is apps/mcp-servers/itsm (parent POM, sn-common, the six servers);
# the BuildConfig's MODULE build argument picks the server. Two builds at a time keep the build nodes free.
build() {  # build <module>: one binary build, log in $TMPDIR (or /tmp)
  local log="${TMPDIR:-/tmp}/itsm-build-$1.log"
  if timeout 1200 oc start-build "$1" -n parasol-build --from-dir=apps/mcp-servers/itsm --follow --wait >"$log" 2>&1; then
    echo "built $1"
  else
    echo "build $1 FAILED (log: $log)"; return 1
  fi
}
fail=0; set -- $want   # pairs: start two, wait for both (bash 3.2 on macOS has no wait -n)
while [ $# -gt 0 ]; do
  build "$1" & p1=$!; p2=
  if [ $# -gt 1 ]; then build "$2" & p2=$!; fi
  wait "$p1" || fail=1
  [ -z "$p2" ] || wait "$p2" || fail=1
  shift; [ $# -gt 0 ] && shift
done
[ $fail = 0 ] || { echo "a build failed: oc get builds -n parasol-build; re-run scripts/itsm-build.sh <module>"; exit 1; }

# Roll the new images out. Both namespaces must be there, and in each every server must have its Deployment: a missing
# namespace or Deployment, any lookup error (Forbidden, no
# connection), a failed restart or a server that does not become ready fails the run. --ignore-not-found prints
# nothing for "not found" and still fails on errors.
for ns in itsm-free itsm-secured; do
  found=$(oc get ns "$ns" --ignore-not-found -o name) || { echo "$ns: lookup FAILED"; fail=1; continue; }
  [ -n "$found" ] || { echo "$ns: namespace missing, its servers are not deployed"; fail=1; continue; }
  here=""
  for m in $want; do
    found=$(oc get "deploy/$m" -n "$ns" --ignore-not-found -o name) || { echo "$ns/$m: lookup FAILED"; fail=1; continue; }
    if [ -n "$found" ]; then here="$here $m"
    else echo "$ns/$m: Deployment missing"; fail=1; fi
  done
  for m in $here; do oc rollout restart "deploy/$m" -n "$ns" || { echo "restart $ns/$m FAILED"; fail=1; }; done
  for m in $here; do oc rollout status "deploy/$m" -n "$ns" --timeout=300s || { echo "$ns/$m not ready"; fail=1; }; done
done
[ $fail = 0 ] || { echo "the images are built, but not every server runs them (lines above): oc get pods -n itsm-free; oc get pods -n itsm-secured"; exit 3; }
