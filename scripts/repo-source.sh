#!/usr/bin/env bash
# Sourced. repo_source sets and exports REPO_URL and REPO_REVISION: the repository and branch that a release builds. In the
# install both come from the ConfigMap install-values. By hand: REPO_URL falls back to this checkout's origin;
# REPO_REVISION has no fallback. It stops when one is missing: nothing else is ever built instead. Its messages never
# print the address: a refused one may hold a password. Also used by install.sh and itsm-release.sh.
repo_source() {
  REPO_URL="${REPO_URL:-$(git remote get-url origin 2>/dev/null || true)}"
  [ -n "$REPO_URL" ] || { echo "REPO_URL is not set and this checkout has no origin: set it to the repository to build" >&2; return 1; }
  [ -n "${REPO_REVISION:-}" ] || { echo "REPO_REVISION is not set: set it to the branch to build" >&2; return 1; }
  [[ "$REPO_URL" =~ ^https://[A-Za-z0-9._~:/-]+$ ]] || { echo "REPO_URL must be an https address the cluster can clone, without a user or password in it" >&2; return 1; }
  [[ "$REPO_REVISION" =~ ^[A-Za-z0-9._/-]+$ ]] || { echo "REPO_REVISION holds a character that is not allowed" >&2; return 1; }
  export REPO_URL REPO_REVISION
}
