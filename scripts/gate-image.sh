#!/usr/bin/env bash
# Sourced. gate_image_proof: is the release gate's image (ImageStreamTag parasol-agent-gate:latest) the output of a
# completed Build of REPO_URL at REPO_REVISION? The Build's own record decides, by digest. The BuildConfig does not: it
# names the new repository before anything is built from it, and a tag can be moved.
# Returns 0 proven, 1 not proven (no image, or no such Build), 2 the cluster could not be read.
# Used by evalhub-gate.sh (build or keep) and pipeline-runs.sh (no release run starts without it).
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
