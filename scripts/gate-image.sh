#!/usr/bin/env bash
# Sourced. gate_image_proof: is the release gate's image (ImageStreamTag parasol-agent-gate:latest) the output of a
# completed Build of REPO_URL at REPO_REVISION? The Build's own record decides, by digest. The BuildConfig does not: it
# names the new repository before anything is built from it, and a tag can be moved.
# Returns 0 proven, 1 not proven (no image, or no such Build), 2 the cluster could not be read.
# gate_ready <run>: the same as a yes or no, with the reason: no release run starts without it (pipeline-runs.sh,
# itsm-release.sh). evalhub-gate.sh uses the proof to build or keep the image.
gate_image_proof() {
  local ns=parasol-eval name=parasol-agent-gate digest builds
  digest="$(oc get istag "$name:latest" -n $ns --ignore-not-found -o jsonpath='{.image.metadata.name}')" || return 2
  [ -n "$digest" ] || return 1
  builds="$(oc get builds -n $ns -l "buildconfig=$name" -o json)" || return 2
  python3 -c 'import json, sys
digest, name, url, rev = sys.argv[1:]
try: items = json.load(sys.stdin)["items"]
except Exception: sys.exit(2)
def proves(b):
    spec, status = b.get("spec", {}), b.get("status", {})
    git, to = spec.get("source", {}).get("git") or {}, spec.get("output", {}).get("to") or {}
    return (status.get("phase") == "Complete" and (git.get("uri"), git.get("ref")) == (url, rev)
            and (to.get("kind"), to.get("name")) == ("ImageStreamTag", name + ":latest")
            and ((status.get("output") or {}).get("to") or {}).get("imageDigest") == digest)
sys.exit(0 if any(map(proves, items)) else 1)' "$digest" "$name" "$REPO_URL" "$REPO_REVISION" <<<"$builds"
}
gate_ready() {
  local rc=0; gate_image_proof || rc=$?
  case $rc in
    0) return 0;;
    1) echo "$1 not started: no completed build of $REPO_URL $REPO_REVISION made the release gate's image. First: REPO_URL=$REPO_URL REPO_REVISION=$REPO_REVISION scripts/evalhub-gate.sh (the install's own: ./install.sh --step demo)" >&2;;
    *) echo "$1 not started: the release gate's image or its builds could not be read" >&2;;
  esac
  return 1
}
