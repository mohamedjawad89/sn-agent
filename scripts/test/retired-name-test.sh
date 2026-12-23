#!/usr/bin/env bash
# Test (no cluster): the retired name of the upstream demo is nowhere in the tree, in paths, text or binary files, in any
# case, except on the credit lines that scripts/test/retired-name-allow.txt pins. It reads one Git tree, the index or a
# named commit, never the working copy: a change that is not staged cannot hide a hit. Anything it cannot read is a failure.
# Compressed content (a picture's or an archive's inside) is searched as the bytes it is stored in, not unpacked.
# The name itself is put together from two halves below, so this file is no hit.
# Usage: scripts/test/retired-name-test.sh [--commit <rev>] [--report|--strict] [--retired <file>] [--list]
#   --commit <rev>    check that commit instead of the index
#   --strict          any hit fails;  --report  hits are counted, and only the names of --retired fail
#   --retired <file>  names, one per line, that must be gone, each matched as a whole name (kept outside the repository)
#   --list            print every hit, not only the count per folder
# Allow list: "<sha256 of the line> <path>", one line and one occurrence each. The digest, so the list is no hit itself.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
MODE=strict   # what a run without --report or --strict does
REV="" RETIRED="" LIST=""
while [ $# -gt 0 ]; do
  case "$1" in
    --commit) REV="${2:?--commit needs a revision}"; shift 2;;
    --retired) RETIRED="${2:?--retired needs a file}"; shift 2;;
    --report) MODE=report; shift;;
    --strict) MODE=strict; shift;;
    --list) LIST=1; shift;;
    *) sed -n '/^# Usage/p' "$0" >&2; exit 2;;
  esac
done
W="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/retired-name-test.XXXXXX")" && pwd -P)"; trap 'rm -rf "$W"' EXIT
cat > "$W/scan.py" <<'PY'
"""scan.py <report|strict> <rev or empty> <file of retired names or empty> <list or empty>: scans the repository in the
current folder. Exit 0 clean, 1 something is wrong."""
import collections, hashlib, re, subprocess, sys
mode, rev, retired_file, show = sys.argv[1:5]
TERM, ALLOW = "para" + "sol", "scripts/test/retired-name-allow.txt"
problems, hits = [], []

def git(*args, stdin=None):
    r = subprocess.run(("git",) + args, input=stdin, capture_output=True)
    if r.returncode:
        sys.exit("FAIL cannot read the tree: git %s: %s" % (args[0], r.stderr.decode(errors="replace").strip()))
    return r.stdout

if rev:   # <mode> <type> <hash>\t<path>
    rows = [(m.split()[0], m.split()[2], p) for m, p in (x.split(b"\t", 1) for x in git("ls-tree", "-r", "-z", "--full-tree", rev).split(b"\0") if x)]
else:     # <mode> <hash> <stage>\t<path>
    rows = []
    for x in git("ls-files", "--cached", "-s", "-z").split(b"\0"):
        if not x: continue
        head, p = x.split(b"\t", 1); m, h, stage = head.split()
        if stage != b"0": sys.exit("FAIL the index holds an unmerged path: " + p.decode(errors="replace"))
        rows.append((m, h, p))
if not rows: sys.exit("FAIL the tree is empty: nothing was checked")
files = []
for m, h, p in rows:
    path = p.decode("utf-8", "surrogateescape")
    if m == b"160000": problems.append("%s: a submodule, its files cannot be read" % path)
    else: files.append((path, h))

data = git("cat-file", "--batch", stdin=b"\n".join(h for _, h in files) + b"\n")
blobs, at = {}, 0
for path, h in files:
    end = data.index(b"\n", at); head = data[at:end].split()
    if len(head) != 3 or head[1] != b"blob": sys.exit("FAIL cannot read %s: %s" % (path, data[at:end].decode(errors="replace")))
    size = int(head[2]); blobs[path] = data[end + 1:end + 1 + size]; at = end + 1 + size + 1
    if len(blobs[path]) != size: sys.exit("FAIL cannot read all of " + path)

# the allow list: each entry is one line of one file, there exactly once, with the name in it exactly once
word = re.compile(TERM.encode(), re.I)
allowed = collections.defaultdict(set)
for n, line in enumerate(blobs.get(ALLOW, b"").decode().splitlines(), 1):
    if not line.strip() or line.startswith("#"): continue
    digest, _, path = line.partition(" ")
    found = [i for i, l in enumerate(blobs.get(path, b"").split(b"\n")) if hashlib.sha256(l).hexdigest() == digest]
    if len(found) != 1 or len(word.findall(blobs[path].split(b"\n")[found[0]])) != 1:
        problems.append("%s:%d: the credit line in %s is there %d time(s), it must be there once, unchanged" % (ALLOW, n, path, len(found)))
    else: allowed[path].add(found[0])

names = []
if retired_file:
    names = [l.strip() for l in open(retired_file, encoding="utf-8") if l.strip()]
    if not names: sys.exit("FAIL %s names nothing" % retired_file)
whole = [(n, re.compile(rb"(?<![A-Za-z0-9_-])" + re.escape(n.encode()) + rb"(?![A-Za-z0-9_-])")) for n in names]
wide = [re.compile(re.escape(TERM.encode(c)), re.I) for c in ("utf-16-le", "utf-16-be")]
for path, blob in blobs.items():
    raw = path.encode("utf-8", "surrogateescape")
    if word.search(raw): hits.append((path, 0, "in the path"))
    for n, rx in whole:
        if rx.search(raw): problems.append("%s: retired name %s in the path" % (path, n))
    if not word.search(blob) and not any(w.search(blob) for w in wide) and not any(rx.search(blob) for _, rx in whole): continue
    for i, line in enumerate(blob.split(b"\n")):
        if i in allowed.get(path, ()): continue
        for _ in word.findall(line): hits.append((path, i + 1, line[:160].decode("utf-8", "replace").strip()))
        for n, rx in whole:
            if rx.search(line): problems.append("%s:%d: retired name %s" % (path, i + 1, n))
    for w in wide:
        for _ in w.findall(blob): hits.append((path, 0, "in 16-bit text"))

if hits and show:
    for path, i, text in hits: print("%s:%d: %s" % (path, i, text))
elif hits:
    for folder, n in sorted(collections.Counter("/".join(p.split("/")[:2]) for p, _, _ in hits).items()): print("%6d  %s" % (n, folder))
print("%d hits in %d of %d files (%s), %d credit lines allowed" % (len(hits), len({p for p, _, _ in hits}), len(blobs), rev or "index", sum(map(len, allowed.values()))))
if mode == "strict" and hits: problems.append("%d hits of the retired name (--list prints them)" % len(hits))
for p in problems: print("FAIL " + p)
sys.exit(1 if problems else 0)
PY

# ---- the check's own tests, in a small repository -------------------------------------------------------------------
N="para""sol" pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL $*"; }
g() { git -C "$W/r" -c user.name=t -c user.email=t@example.com -c core.autocrlf=false "$@"; }
digest() { printf %s "$1" | python3 -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())'; }
credit="Built on https://example.com/$N-upstream"
fresh() {   # a clean repository: this script, a credit line, its entry in the allow list, a binary file
  rm -rf "$W/r"; mkdir -p "$W/r/scripts/test"; g init -q
  cp "$ROOT/scripts/test/retired-name-test.sh" "$W/r/scripts/test/"
  printf 'Desk\n%s\n' "$credit" > "$W/r/README.md"; echo "$(digest "$credit") README.md" > "$W/r/scripts/test/retired-name-allow.txt"
  printf '\0\1desk\377' > "$W/r/logo.bin"; g add -A; g commit -qm clean
}
scan() { rc=0; out="$(cd "$W/r" && python3 "$W/scan.py" "$@" 2>&1)" || rc=$?; }
says() {   # says <what> <rc> <words> <scan arguments>
  local what="$1" want="$2" words="$3"; shift 3; scan "$@"
  [ "$rc" = "$want" ] && grep -q -- "$words" <<<"$out" && ok || bad "own test: $what ($rc): $out"
}
fresh; says "a clean tree passes, this script and its list included" 0 "^0 hits in 0 of 4 files (index), 1 credit" strict "" "" ""
says "a clean commit passes" 0 "^0 hits" strict HEAD "" ""
echo "the $N desk" > "$W/r/a.txt"; g add a.txt; echo "the desk" > "$W/r/a.txt"
says "a staged hit under a clean working copy" 1 "^1 hits" strict "" "" ""
says "the same, in report mode" 0 "^1 hits" report "" "" ""
says "the commit below it is still clean" 0 "^0 hits" strict HEAD "" ""
fresh; mkdir "$W/r/x"; echo desk > "$W/r/x/$N.txt"; g add -A; says "a hit only in the path" 1 "^1 hits" strict "" "" ""
fresh; printf '\0\2%s\377\0' "$N" > "$W/r/logo.bin"; g add -A; says "a hit in a binary file, counted once" 1 "^1 hits" strict "" "" ""
fresh; echo "$(printf %s "$N" | tr a-z A-Z)_KEY" > "$W/r/a.txt"; g add -A; says "a hit in capitals" 1 "^1 hits" strict "" "" ""
fresh; printf 'Desk\n%s, changed\n' "$credit" > "$W/r/README.md"; g add -A; says "a changed credit line" 1 "there 0 time" report "" "" ""
fresh; echo "$credit" >> "$W/r/README.md"; g add -A; says "a credit line that is there twice" 1 "there 2 time" report "" "" ""
fresh; echo "$credit" > "$W/r/other.md"; g add -A; says "a credit line in another file" 1 "^1 hits" strict "" "" ""
fresh; echo "ns: $N-build, $N-builder" > "$W/r/a.yaml"; g add -A; echo "$N-build" > "$W/names"
says "a name that this commit retires" 1 "retired name $N-build$" report "" "$W/names" ""
echo "ns: $N-builder" > "$W/r/a.yaml"; g add -A; says "a longer name is not that name" 0 "^1 hits" report "" "$W/names" ""
says "a commit that does not exist" 1 "cannot read the tree" strict no-such-commit "" ""
fresh; echo x > "$W/r/a.txt"; g add -A; h="$(g rev-parse :a.txt)"; rm -f "$W/r/.git/objects/${h:0:2}/${h:2}"; says "a file that cannot be read" 1 "cannot read a.txt" report "" "" ""
echo "own tests: $pass passed, $fail failed"

rc=0; python3 "$W/scan.py" "$MODE" "$REV" "$RETIRED" "$LIST" || rc=$?
[ "$rc" = 0 ] && [ "$fail" = 0 ] && echo "OK ($MODE)" || { echo "NOT OK ($MODE)" >&2; exit 1; }
