#!/usr/bin/env bash
# Offline check that the scripts the repository still runs, or tells a person to run, exist. No cluster, no network.
#  1 references: every script name (*.sh, *.py, *.mjs) in the files below resolves to a tracked file, matched as a whole
#    path component (reset.sh never matches itsm-reset.sh). Scope: everything under scripts/, install.sh, README.md,
#    gitops/bootstrap, the published guide (showroom/content) and the Showroom settings, and the non-comment lines of
#    gitops YAML (an alert's text is advice a person follows). Not in scope: comments in gitops YAML and gitops READMEs,
#    application source comments (apps/), and concept-demo/.
#  2 installer dispatch: runs every step of install-step.sh, then seed-demo.sh and reset.sh, in a copy of the tree in
#    which every script is a stub that records its call and every cluster command (oc, kustomize, curl, ...) succeeds
#    without doing anything. Fails on a call to a missing script, and checks the order of the steps that depend on
#    each other (MLflow experiment before prompts, EvalHub server before its gate provider, release runs last).
# Usage: scripts/test/script-references-test.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
W="$(mktemp -d "${TMPDIR:-/tmp}/script-references-test.XXXXXX")"
trap 'rm -rf "$W"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL $*" >&2; }

# ---- 1 references -----------------------------------------------------------------------------------------------
# the files of the work tree (tracked or new, not ignored) that exist on disk: a deletion counts before it is committed
files() { git ls-files --cached --others --exclude-standard "$@" | while IFS= read -r f; do [ ! -e "$f" ] || printf '%s\n' "$f"; done; }
files > "$W/tracked"
{
  files scripts install.sh README.md gitops/bootstrap showroom/content showroom/site.yml showroom/ui-config.yml \
    | grep -v '^scripts/test/script-references-test.sh$' | while read -r f; do { grep -InoE '(^|[^$A-Za-z0-9_./-])[A-Za-z0-9_./-]+\.(sh|py|mjs)\b' "$f" || true; } \
      | sed -E "s|^([0-9]+:)[^A-Za-z0-9_./-]|\\1|; s|^|$f:|"; done
  files 'gitops/*.yaml' 'gitops/*.yml' | grep -v '^gitops/bootstrap/' | while read -r f; do
    { grep -nvE '^[[:space:]]*#' "$f" || true; } | { grep -oE '^[0-9]+:|(^|[^$A-Za-z0-9_./-])[A-Za-z0-9_./-]+\.(sh|py|mjs)\b' || true; } | sed -E 's/^[^0-9A-Za-z_./-]//' \
      | awk -v f="$f" '/^[0-9]+:$/{n=$0; next} {print f ":" n $0}'
  done
} > "$W/refs"
IMAGE_FILES=" openclaw.mjs "   # bare names of files inside images, not in this repository
while IFS= read -r line; do
  ref="${line##*:}" where="${line%:*}" file="${line%%:*}"
  case "$IMAGE_FILES" in *" $ref "*) continue;; esac
  case "$ref" in
    /scripts/*) continue;;                                                 # a mount path inside a pod
    *scripts/*) want="scripts/${ref##*scripts/}"; exact=1;;                 # a repository path, whatever prefix it has
    */*) case "$ref" in evidence/*|test/*) want="$ref"; exact=0;; *) continue;; esac;;   # a path inside an image
    *) case "$file" in gitops/*) continue;; esac; want="$ref"; exact=0;;      # a bare name: a sibling script
  esac
  if [ "$exact" = 1 ]; then grep -qxF "$want" "$W/tracked"
  else grep -qE "(^|/)$(printf '%s' "$want" | sed 's/[.]/\\./g')\$" "$W/tracked"; fi && ok || bad "$where names $ref, which is not a tracked file"
done < "$W/refs"
echo "references: $(wc -l < "$W/refs" | tr -d ' ') script names checked"

# ---- 2 installer dispatch ---------------------------------------------------------------------------------------
T="$W/tree"; mkdir -p "$T/bin" "$T/scripts"
cp -R gitops "$T/gitops"
LOG="$W/calls"; : > "$LOG"
# every tracked script becomes a stub that logs its own path; install-step.sh, seed-demo.sh and reset.sh stay real
files scripts gitops | grep -E '\.(sh|py)$' | while read -r f; do
  mkdir -p "$T/$(dirname "$f")"
  printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 0\n' "$f" "$LOG" > "$T/$f"; chmod +x "$T/$f"
done
# install-step.sh runs real, so its calls of the stubs are recorded; seed-demo.sh and reset.sh run real as copies
# beside the stubs (same directory, so their relative calls resolve the same way)
cp scripts/install-step.sh "$T/scripts/install-step.sh"
cp scripts/seed-demo.sh "$T/scripts/real-seed-demo.sh"; cp scripts/reset.sh "$T/scripts/real-reset.sh"
for c in oc kustomize curl envsubst openssl sleep kubectl jq; do
  printf '#!/usr/bin/env bash\nexit 0\n' > "$T/bin/$c"; chmod +x "$T/bin/$c"
done
export PATH="$T/bin:$PATH" KC_APP=1 CLUSTER_DOMAIN=example.test AGENT_KEY=x GUARD_KEY=x JUDGE_KEY=x ASSISTANT_KEY=x \
  AGENT_ENDPOINT=http://example.test AGENT_MODEL=m
steps="$(sed -n 's/^# Steps, in order: //p' scripts/install-step.sh | tr -d '|')"
[ -n "$steps" ] && ok || bad "install-step.sh does not list its steps"
for s in $steps; do
  echo "== step $s" >> "$LOG"
  if out="$(cd "$T" && bash scripts/install-step.sh "$s" 2>&1)"; then ok; else bad "install-step.sh $s exited $?"; fi
  if grep -qE 'No such file|command not found' <<<"$out"; then bad "install-step.sh $s: $(grep -E 'No such file|command not found' <<<"$out" | head -3)"; else ok; fi
done
echo "== seed-demo" >> "$LOG"
out="$(cd "$T" && bash scripts/real-seed-demo.sh 2>&1)" || true
if grep -qE 'No such file|command not found' <<<"$out"; then bad "seed-demo.sh: $(grep -E 'No such file|command not found' <<<"$out" | head -3)"; else ok; fi
echo "== reset" >> "$LOG"
out="$(cd "$T" && bash scripts/real-reset.sh 2>&1)" || true
if grep -qE 'No such file|command not found' <<<"$out"; then bad "reset.sh: $(grep -E 'No such file|command not found' <<<"$out" | head -3)"; else ok; fi

# order: line of the first call of $2 after the marker $1 must come before the first call of $3 after it
order() {
  local a b
  a="$(awk -v m="== $1" -v p="$2" '$0==m{on=1; next} /^== /{on=0} on && index($1,p)==1 {print NR; exit}' "$LOG")"
  b="$(awk -v m="== $1" -v p="$3" '$0==m{on=1; next} /^== /{on=0} on && index($1,p)==1 {print NR; exit}' "$LOG")"
  if [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; then ok; else bad "$1: expected $2 before $3 (lines ${a:-none}, ${b:-none})"; fi
}
called() { if awk -v m="== $1" -v p="$2" '$0==m{on=1; next} /^== /{on=0} on && index($1,p)==1 {f=1} END{exit !f}' "$LOG"; then ok; else bad "$1: $2 not called"; fi; }
order seed-demo scripts/mlflow-experiment.sh gitops/platform/pipeline/prompts/register.sh
order seed-demo scripts/evalhub-run.sh scripts/evalhub-gate.sh
order seed-demo scripts/evalhub-gate.sh scripts/pipeline-runs.sh
called "step maas" scripts/maas-eval-key.sh
called "step demo" scripts/seed-demo.sh
called "step identities" scripts/portal-oidc-client.sh
called "step identities" scripts/agent-clients.sh
called "step release" scripts/pipeline-runs.sh
called "step secrets" scripts/gen-trusted-keys.sh

echo "calls recorded: $(grep -vc '^== ' "$LOG")"
[ "$fail" = 0 ] && echo "OK: $pass checks" || { echo "$fail of $((pass + fail)) checks failed" >&2; exit 1; }
