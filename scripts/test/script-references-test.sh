#!/usr/bin/env bash
# Offline check that the scripts the repository still runs, or tells a person to run, exist. No cluster, no network.
#  1 references: every script name (*.sh, *.py, *.mjs) in the files below resolves to a tracked file, matched as a whole
#    path component (reset.sh never matches itsm-reset.sh). Scope: everything under scripts/, install.sh, README.md,
#    gitops/bootstrap, the published guide (showroom/content) and the Showroom settings, and the non-comment lines of
#    gitops YAML (an alert's text is advice a person follows). Not in scope: comments in gitops YAML and gitops READMEs,
#    application source comments (apps/), and concept-demo/.
#  2 calls between shell scripts: in scripts/, install.sh and the shell scripts of gitops/, every path built from the
#    script's own directory ($(dirname "$0")/x.sh, ${BASH_SOURCE[0]}, or a variable set from them such as $HERE/x.sh or
#    $ROOT/scripts/x.sh, also one set in a sourced file) and every sourced or executed relative path is resolved against
#    the calling script and must exist. Deliberately broken copies then prove that each of these styles is caught.
#    Limits: a name built at run time (evidence/$s.sh) is listed, not checked. A path under a variable that is not set
#    from the script's directory is checked from its scripts/ part, or, without one, by file name only (*.sh). In
#    scripts/test, "own directory" may also mean scripts/, because the tests write small scripts for a copy of it.
#  3 installer dispatch: runs every step of install-step.sh, then seed-demo.sh and reset.sh, in a copy of the tree in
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
    | grep -v '^scripts/test/script-references-test.sh$' | while read -r f; do { grep -InoE '(^|[^$A-Za-z0-9_./-])[A-Za-z0-9_./-]+\.(sh|py|mjs)\b|scripts/[A-Za-z0-9_./-]+\.(sh|py|mjs)\b' "$f" || true; } \
      | sed -E "s|^([0-9]+:)[^A-Za-z0-9_./-]|\\1|; s|^|$f:|"; done
  files 'gitops/*.yaml' 'gitops/*.yml' | grep -v '^gitops/bootstrap/' | while read -r f; do
    { grep -nvE '^[[:space:]]*#' "$f" || true; } | { grep -oE '^[0-9]+:|(^|[^$A-Za-z0-9_./-])[A-Za-z0-9_./-]+\.(sh|py|mjs)\b' || true; } | sed -E 's/^[^0-9A-Za-z_./-]//' \
      | awk -v f="$f" '/^[0-9]+:$/{n=$0; next} {print f ":" n $0}'
  done
} > "$W/refs"
while IFS= read -r line; do
  ref="${line##*:}" where="${line%:*}" file="${line%%:*}"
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

# ---- 2 calls between shell scripts ------------------------------------------------------------------------------
cat > "$W/calls.py" <<'PY'
"""calls.py <root> <file with the repository's paths>: checks the calls between the shell scripts under <root>."""
import os, re, sys
root, listing = sys.argv[1:3]
paths = set(open(listing).read().split("\n")) - {""}
names = {os.path.basename(p) for p in paths}
SELF_TEST = "scripts/test/script-references-test.sh"   # holds the broken examples
shell = sorted(p for p in paths if p.endswith(".sh") and p != SELF_TEST
               and (p == "install.sh" or p.startswith(("scripts/", "gitops/"))))
EXT = r"\.(?:sh|py|mjs|js)(?![\w-])"
ME = r"(?:\$0|\$\{0\}|\$\{BASH_SOURCE(?:\[0\])?\}|\$BASH_SOURCE)"
VAR = r"\$(?:\{(\w+)\}|(\w+))"

def norm(p):
    p = os.path.normpath(p)
    return "" if p == "." else p

def load(f):
    """The script without quotes and comment lines; its own directory written as @."""
    t = open(os.path.join(root, f), encoding="utf-8").read().replace("\\\n", " ")
    t = "\n".join(l for l in t.split("\n") if not re.match(r"\s*#", l)).replace("@", " ")
    t = re.sub(r"[\"']", "", t)
    t = re.sub(r"\$\((?:realpath|readlink -f) +(" + ME + r")\)", r"\1", t)
    t = re.sub(r"\$\( *dirname +(?:-- +)?" + ME + r" *\)|`dirname +" + ME + r"`|\$\{(?:0|BASH_SOURCE(?:\[0\])?)%/\*\}", "@", t)
    return t

text = {f: load(f) for f in shell}
def own_dirs(f):
    d = [os.path.dirname(f)]
    return d + ["scripts"] if f.startswith("scripts/test/") else d

def dirs_of(expr, f, vs):
    """The directories a path expression may mean; None when it does not start at the script's own directory."""
    if expr.startswith("@"):
        return {norm(os.path.join(d, expr[1:].lstrip("/"))) for d in own_dirs(f)}
    m = re.match(VAR, expr)
    if m and (m[1] or m[2]) in vs:
        return {norm(os.path.join(d, expr[m.end():].lstrip("/"))) for d in vs[m[1] or m[2]]}
    return None

CD = r"\$\( *cd +(?:-P +)?([^\s()&;]+)(?: *\d?>\S+)* *(?:&&|;) *pwd(?: -P)? *\)"
def variables(f, seen=()):
    vs = {}
    if f in seen or f not in text:
        return vs
    for _ in range(4):   # until sources and variables set from other variables are known
        for m in re.finditer(r"(?:^|[\s;&|({])(?:\.|source) +([^\s;&|)]+)", text[f], re.M):
            for p in dirs_of(m[1], f, vs) or ():
                for k, v in variables(p, (*seen, f)).items():
                    vs.setdefault(k, set()).update(v)
        for m in re.finditer(r"(?:^|[\s;&(])(\w+)=(?:" + CD + r"([\w./-]*)|([@$][^\s;&|()]*))", text[f], re.M):
            d = dirs_of(m[2] + (m[3] or "") if m[2] else m[4], f, vs)
            if d is not None:
                vs.setdefault(m[1], set()).update(d)
    return vs

checked, bad, dynamic = 0, [], set()
def need(f, shown, options):
    global checked
    checked += 1
    if not any(o in paths for o in options):
        bad.append("%s calls %s: %s is not in the repository" % (f, shown.replace("@", "<its own directory>"), " or ".join(sorted(options))))

for f in shell:
    vs, t = variables(f), text[f]
    t = re.sub(CD, r"\1", t)
    for m in re.finditer(r"(?:@|" + VAR + r")/[\w./-]+" + EXT, t):
        d = dirs_of(m[0], f, vs)
        if d is not None:
            need(f, m[0], d)
        elif "/scripts/" in m[0]:
            need(f, m[0], {"scripts/" + m[0].rsplit("/scripts/", 1)[1]})
        elif m[0].endswith(".sh"):
            checked += 1
            if os.path.basename(m[0]) not in names:
                bad.append("%s calls %s: no script of that name in the repository" % (f, m[0]))
    # sourced or executed relative paths: from the script's directory, a directory it changes to, or the repository root
    bases = set(own_dirs(f)) | {""}
    for m in re.finditer(r"(?:^|[\s;&|(])cd +([^\s;&|)]+)", t, re.M):
        bases |= dirs_of(m[1], f, vs) or set()
    run = r"(?:^|[\s;&|({`])(?:\.|source|bash|sh|exec|python3|node) +(?:-\w+ +)*((?:\.{1,2}/)*\w[\w./-]*" + EXT + ")"
    for m in list(re.finditer(run, t, re.M)) + list(re.finditer(r"(?:^|[\s;&|({`])(\.{1,2}/[\w./-]+" + EXT + ")", t, re.M)):
        need(f, m[1], {norm(os.path.join(b, m[1])) for b in bases})
    for m in re.finditer(r"[^\s;&|()]*" + VAR + r"[\w-]*\.(?:sh|py|mjs)(?![\w-])", t):
        dynamic.add("%s: %s" % (f, m[0].replace("@", "<its own directory>")))

for b in bad:
    print("FAIL " + b)
print("calls between scripts: %d checked in %d shell scripts, %d missing; names built at run time, not checked: %s"
      % (checked, len(shell), len(bad), "; ".join(sorted(dynamic)) or "none"))
sys.exit(1 if bad else 0)
PY
if python3 "$W/calls.py" "$ROOT" "$W/tracked"; then ok; else bad "a script calls a script that does not exist (above)"; fi

# Each broken example is appended to a copy of a kept script; the check must fail and name the missing script. The good
# examples use the same styles for scripts that exist and must pass.
M="$W/mutant"; mkdir -p "$M"
example() {   # example <caught|passes> <script to extend> <lines to append>
  local want="$1" f="$2" out rc=0
  rm -rf "$M"; mkdir -p "$M"
  grep -E '\.sh$' "$W/tracked" | while IFS= read -r p; do mkdir -p "$M/$(dirname "$p")"; cp "$p" "$M/$p"; done
  printf '\n%s\n' "$3" >> "$M/$f"
  out="$(python3 "$W/calls.py" "$M" "$W/tracked")" || rc=$?
  if [ "$want" = caught ]; then
    if [ "$rc" = 1 ] && grep -qE "^FAIL $f calls .*no-such-script\.sh" <<<"$out"; then ok; else bad "a broken call in $f was not caught: $3"; fi
  elif [ "$rc" = 0 ]; then ok; else bad "a good call in $f was refused: $3: $out"; fi
}
k=scripts/maas-key.sh
example caught $k '"$(dirname "$0")/no-such-script.sh" break-glass on'
example caught $k '"$(dirname "$0")"/no-such-script.sh'
example caught $k '. "$(dirname "${BASH_SOURCE[0]}")/no-such-script.sh"'
example caught $k 'source "${BASH_SOURCE[0]%/*}/no-such-script.sh"'
example caught $k 'DIR="$(cd "$(dirname "$0")" && pwd)"; "$DIR/no-such-script.sh"'
example caught $k 'HERE="$(dirname "$0")"
if "${HERE}/no-such-script.sh" on; then :; fi'
example caught $k 'HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
"$ROOT/scripts/no-such-script.sh"'
example caught $k '"$SOME_DIR/no-such-script.sh"'
example caught $k 'bash no-such-script.sh'
example caught $k '. ./no-such-script.sh'
example caught $k '"$(dirname "$0")/evidence/../no-such-script.sh"'
example caught scripts/itsm-backend.sh '"$ITSM_ROOT/scripts/no-such-script.sh"'   # the variable is set in a sourced file
example passes $k '"$(dirname "$0")/token.sh"; . "$(dirname "$0")/evidence/lib.sh"
HERE="$(cd "$(dirname "$0")" && pwd)"; "$HERE/itsm-reset.sh"; "$HERE/../install.sh"'
# a script of the same name in another directory is not the one called: lib.sh exists only in scripts/evidence
lib="$(python3 - "$W/calls.py" "$M" "$W/tracked" "$k" <<'PY'
import subprocess, sys
calls, m, tracked, k = sys.argv[1:]
open(m + "/" + k, "a").write('\n. "$(dirname "$0")/lib.sh"\n')
r = subprocess.run([sys.executable, calls, m, tracked], capture_output=True, text=True)
print("caught" if r.returncode == 1 and "scripts/lib.sh is not in the repository" in r.stdout else "missed")
PY
)"
if [ "$lib" = caught ]; then ok; else bad "a call of scripts/lib.sh was taken for scripts/evidence/lib.sh"; fi

# ---- 3 installer dispatch ---------------------------------------------------------------------------------------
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
export PATH="$T/bin:$PATH" KC_APP=1 CLUSTER_DOMAIN=example.test AGENT_KEY=x GUARD_KEY=x JUDGE_KEY=x \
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
called "step identities" scripts/itsm-identities.sh
# one realm: nothing sets up, signs in to or trusts a realm by name but msg, and Keycloak's own master (tests may name another, to see it refused)
if grep -rnoE 'realms/[A-Za-z0-9_-]+|agent-clients\.sh' install.sh scripts gitops --include='*.sh' --include='*.yaml' --exclude-dir=test \
    | grep -vE ':realms/(msg|master)$'; then bad "another realm is named (lines above)"; else ok; fi
called "step release" scripts/pipeline-runs.sh
called "step secrets" scripts/gen-trusted-keys.sh

echo "calls recorded: $(grep -vc '^== ' "$LOG")"
[ "$fail" = 0 ] && echo "OK: $pass checks" || { echo "$fail of $((pass + fail)) checks failed" >&2; exit 1; }
