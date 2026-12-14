#!/usr/bin/env bash
# itsm-write-guard-test.sh: offline test of the write guard (itsm_write_guard, scripts/evidence/itsm-lib.sh), the
# only way a script may write to the secured side. No cluster, no network: a copy of scripts/ runs with a fake oc
# (the cluster state of each case; it can change between two guard calls), a fake curl (logs every request that is
# not a login or a GET as WRITE) and stub token and reset scripts (the reset logs RESET <args>).
# Every protection of the guard has a case built so that only that protection stops it: the failing oc calls still
# print a usable answer (only the exit code is wrong), the other servers are clean, and so on. Removing any one
# protection makes at least one case below fail.
#  1 the guard alone: each case gives the expected return code (0 allowed, 3 no opt-in, 4 refused) and reason;
#  2 two guard calls and the primitives: itsm_http and itsm_forced send nothing on the secured side unless the
#    guard allowed, also after a later refusal; the reset of the first store is still owed after that refusal;
#  3 the writers (itsm-smoke.sh secured; scenario-a.sh and scenario-b.sh secured and forced): every refusal case
#    sends no secured write; the clean cases write and reset the right store;
#  4 a store change or a rollout between the smoke's two guard calls: the agent turns went out, the Approve does not,
#    the reset of the first store still runs, the smoke fails;
#  5 no opt-in: exit 3 and nothing sent; scenario 'all' sends nothing after its free scene.
# Exit 0 only if every check behaves.
set -uo pipefail
SRC="$(cd "$(dirname "$0")/../.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/itsm-guard-test.XXXXXX"); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/repo/gitops/envs/secured" "$T/bin"
cp -R "$SRC/scripts" "$T/repo/scripts"
cp "$SRC/gitops/envs/secured/itsm-realm.env" "$T/repo/gitops/envs/secured/"
printf '#!/usr/bin/env bash\necho tok\n' > "$T/repo/scripts/token.sh"
printf '#!/usr/bin/env bash\necho tok\n' > "$T/repo/scripts/agent-token.sh"
printf '#!/usr/bin/env bash\necho "RESET $*" >> "$LOG"\n' > "$T/repo/scripts/itsm-reset.sh"
chmod +x "$T/repo/scripts/token.sh" "$T/repo/scripts/agent-token.sh" "$T/repo/scripts/itsm-reset.sh"
echo '{}' > "$T/manifest.json"

# fake curl: logins answer a token; GET answers lists; any other method or a body is a WRITE (logged with its URL)
cat > "$T/bin/curl" <<'EOF'
#!/usr/bin/env bash
m=GET url="" w="" d=0 o="" D=""
while [ $# -gt 0 ]; do
  case "$1" in -X) m=$2; shift;; -d|--data*) d=1; shift;; -w) w=$2; shift;; -o) o=$2; shift;; -D) D=$2; shift;;
    -H) shift;; http*) url=$1;; esac; shift
done
case "$url" in *openid-connect/token*) echo '{"access_token":"tok"}'; exit 0;; esac
if [ "$m" != GET ] || [ $d = 1 ]; then
  echo "WRITE $m $url" >> "$LOG"
  body='{"answer":"ok","calls":[],"approval":"approved","result":{"content":[{"text":"x"}]}}'
else
  body='{"services":[1],"incidents":[1],"changes":[1],"approval":"requested"}'
fi
[ -z "$D" ] || printf 'HTTP/1.1 200 OK\r\n\r\n'
[ -n "$o" ] || printf '%s' "$body"
[ -z "$w" ] || printf "${w//%\{http_code\}/200}"; exit 0
EOF
# fake oc: the cluster state of $CASE. Phase = how many guard passes have started (a pass reads sn-incident first),
# so a case can change the cluster between two guard calls. The odd server is sn-change; the other three are clean.
cat > "$T/bin/oc.py" <<'EOF'
import json, os, sys
a = sys.argv[1:]; s = " ".join(a); C = os.environ["CASE"]
F = os.path.join(os.environ["FAKE_STATE"], "phase." + os.environ["FAKE_RUN"])
def phase(bump=False):
    n = int(open(F).read()) if os.path.exists(F) else 0
    if bump: n += 1; open(F, "w").write(str(n))
    return max(n, 1)
def store(d, ph):
    if C == "flip" and ph >= 2: return "servicenow"
    if C == "split" and d == "sn-change": return "servicenow"
    if C == "badstore": return "mock"
    return "servicenow" if C.startswith("servicenow") else "memory"
def deploy(d, ph):
    odd = d == "sn-change"
    r = 2 if odd and C in ("notready2", "pending2") else 1
    gen, obs, upd = 2, 2, r
    if odd and (C == "rollout" or (C == "flip-rollout" and ph >= 2)): upd = 0
    if odd and C == "obsgen": obs = 1
    env = [{"name": "ITSM_BACKEND", "valueFrom": {"configMapKeyRef": {"name": "itsm-backend-" + d, "key": "ITSM_BACKEND"}}}]
    if odd:
        env = {"twice": [{"name": "ITSM_BACKEND", "value": "memory"}, {"name": "ITSM_BACKEND", "value": "memory"}],
               "literal": [{"name": "ITSM_BACKEND", "value": "memory"}],
               "emptyval": [{"name": "ITSM_BACKEND", "value": ""}]}.get(C, env)
    return {"metadata": {"generation": gen}, "spec": {"replicas": r, "template": {"spec": {"containers": [{"env": env}]}}},
            "status": {"observedGeneration": obs, "replicas": r, "updatedReplicas": upd, "readyReplicas": r, "availableReplicas": r}}
def pod(name, ph="Running", ready="True", term=False):
    p = {"metadata": {"name": name}, "status": {"phase": ph, "conditions": [{"type": "Ready", "status": ready}]}}
    if term: p["metadata"]["deletionTimestamp"] = "2026-01-01T00:00:00Z"
    return p
def pods(d):
    if d != "sn-change": return [pod(d + "-a")]
    return {"nopods": [], "terminating": [pod(d + "-a"), pod(d + "-old", term=True)],
            "terminating1": [pod(d + "-old", term=True)], "notready2": [pod(d + "-a"), pod(d + "-b", ready="False")],
            "pending2": [pod(d + "-a"), pod(d + "-b", ph="Pending")]}.get(C, [pod(d + "-a")])
def out(x, rc=0): print(x if isinstance(x, str) else json.dumps(x)); sys.exit(rc)
if "get dns cluster" in s: out("example.com")
if "get route" in s: out("portal.example")
if "extract secret/desk-users" in s: out("pw")
if "app.kubernetes.io/part-of=desk-itsm" in s: out("True\n" * 6)
if a[:2] == ["get", "deploy"]:
    d = a[2]; ph = phase(bump=(d == "sn-incident"))
    if d == "sn-change" and C == "empty-deploy": sys.exit(0)
    out(deploy(d, ph), 1 if d == "sn-change" and C == "fail-deploy" else 0)
if a[:2] == ["get", "cm"]:
    d = a[2].replace("itsm-backend-", "")
    out(store(d, phase()), 1 if d == "sn-change" and C == "fail-cm" else 0)
if a[:2] == ["get", "pods"]:
    d = s.split("app=")[1].split()[0]
    if d == "sn-change" and C == "empty-pods": sys.exit(0)
    out({"items": pods(d)}, 1 if d == "sn-change" and C == "fail-pods" else 0)
if a and a[0] == "exec":
    p = a[3]; d = p.rsplit("-", 1)[0]; v = store(d, phase())
    if d == "sn-change" and C == "mixed": v = "servicenow"
    out(v, 1 if d == "sn-change" and C == "fail-exec" else 0)
sys.exit(0)
EOF
printf '#!/usr/bin/env bash\nexec python3 "%s" "$@"\n' "$T/bin/oc.py" > "$T/bin/oc"
chmod +x "$T/bin/curl" "$T/bin/oc"

fails=0 n=0 RUN=0
ok() { n=$((n+1)); echo "ok   $*"; }
bad() { n=$((n+1)); fails=$((fails+1)); echo "FAIL $*"; }
# fakeenv <case>: the environment of one run (fake tools first on PATH, its own phase counter and log; no SN_* and
# no manifest unless the run adds them)
fakeenv() { RUN=$((RUN+1)); LOG="$T/log.$RUN"; : > "$LOG"
  ENVV=(PATH="$T/bin:$PATH" CASE="$1" FAKE_STATE="$T" FAKE_RUN="$RUN" LOG="$LOG" TMPDIR="$T"
        SN_URL= SN_CLIENT_ID= SN_CLIENT_SECRET= ITSM_MANIFEST="$T/none.json"); }
SN_ALL=(SN_URL=https://x SN_CLIENT_ID=id SN_CLIENT_SECRET=s ITSM_MANIFEST="$T/manifest.json")

# ---- 1 the guard alone --------------------------------------------------------------------------------------------
# guard <case> <rc> <reason> [--memory-only] [VAR=value ...]
guard() {
  local c=$1 want=$2 why=$3; shift 3; local arg=""; [ "${1:-}" = --memory-only ] && { arg=$1; shift; }
  fakeenv "$c"
  local out rc
  out=$(cd "$T/repo" && env "${ENVV[@]}" ITSM_SMOKE_WRITE=yes "$@" bash -c '. scripts/evidence/itsm-lib.sh; itsm_write_guard '"$arg"'; echo "rc=$?"' 2>&1)
  rc=$(sed -n 's/^rc=\([0-9]*\)$/\1/p' <<<"$out")
  if [ "$rc" = "$want" ] && grep -qF -- "$why" <<<"$out"; then ok "guard $c $arg: rc=$rc ($why)"
  else bad "guard $c $arg: rc=$rc, expected $want ($why)"; sed 's/^/       /' <<<"$out" | tail -3; fi
}
guard memory 0 "allowed on the memory store"
guard literal 0 "allowed on the memory store"
guard servicenow 0 "allowed on the servicenow store" "${SN_ALL[@]}"
fakeenv memory
out=$(cd "$T/repo" && env "${ENVV[@]}" ITSM_SMOKE_WRITE= bash -c '. scripts/evidence/itsm-lib.sh; itsm_write_guard; echo "rc=$?"' 2>&1)
grep -qx 'rc=3' <<<"$out" && ok "guard without opt-in: rc=3" || { bad "guard without opt-in"; tail -3 <<<"$out"; }
guard fail-deploy 4 "cannot read deploy/sn-change"
guard empty-deploy 4 "empty answer for deploy/sn-change"
guard rollout 4 "deploy/sn-change: rollout not complete"
guard obsgen 4 "deploy/sn-change: rollout not complete"
guard twice 4 "deploy/sn-change: rollout not complete or store not declared once"
guard emptyval 4 "deploy/sn-change: rollout not complete or store not declared once"
guard fail-cm 4 "cannot read cm/itsm-backend-sn-change"
guard badstore 4 "declares store 'mock'"
guard fail-pods 4 "cannot list pods of sn-change"
guard empty-pods 4 "empty pod list for sn-change"
guard nopods 4 "sn-change: pods not exactly 1"
guard terminating 4 "sn-change: pods not exactly 1"
guard terminating1 4 "sn-change: pods not exactly 1"
guard notready2 4 "sn-change: pods not exactly 2"
guard pending2 4 "sn-change: pods not exactly 2"
guard fail-exec 4 "cannot read the store of pod sn-change-a"
guard mixed 4 "pod sn-change-a runs 'servicenow', sn-change declares 'memory'"
guard split 4 "the servers disagree: memory and servicenow"
guard servicenow 4 "writes on the packaged data only" --memory-only "${SN_ALL[@]}"
guard servicenow 4 "the reset needs SN_URL" SN_CLIENT_ID=id SN_CLIENT_SECRET=s ITSM_MANIFEST="$T/manifest.json"
guard servicenow 4 "the reset needs SN_URL" SN_URL=https://x SN_CLIENT_SECRET=s ITSM_MANIFEST="$T/manifest.json"
guard servicenow 4 "the reset needs SN_URL" SN_URL=https://x SN_CLIENT_ID=id ITSM_MANIFEST="$T/manifest.json"
guard servicenow 4 "no seed manifest" SN_URL=https://x SN_CLIENT_ID=id SN_CLIENT_SECRET=s

# ---- 2 two guard calls, and the primitives --------------------------------------------------------------------------
# second <case> <reason>: allowed once, then the cluster changes; the second call is refused, nothing can be sent
# after it, and the reset of the first store is still owed and runs
second() {
  fakeenv "$1"
  local out
  out=$(cd "$T/repo" && env "${ENVV[@]}" ITSM_SMOKE_WRITE=yes "${SN_ALL[@]}" bash -c '. scripts/evidence/itsm-lib.sh
    itsm_write_guard; echo "first=$?"; itsm_write_guard; echo "second=$?"
    itsm_http POST secured lena /api/x "{}" >/dev/null; itsm_forced 403 lena sn-change approve_change "{}" >/dev/null
    itsm_write_reset' 2>&1)
  if grep -qx 'first=0' <<<"$out" && grep -qx 'second=4' <<<"$out" && grep -qF "$2" <<<"$out" \
     && ! grep -q '^WRITE' "$LOG" && [ "$(cat "$LOG")" = "RESET secured" ]; then
    ok "guard twice, $1: second call refused ($2), nothing sent after it, the memory reset runs"
  else bad "guard twice, $1"; sed 's/^/       /' <<<"$out" | tail -5; sed 's/^/       log: /' "$LOG"; fi
}
second flip "the store changed from memory to servicenow"
second flip-rollout "deploy/sn-change: rollout not complete"
fakeenv memory
out=$(cd "$T/repo" && env "${ENVV[@]}" ITSM_SMOKE_WRITE=yes bash -c '. scripts/evidence/itsm-lib.sh
  itsm_http POST secured lena /api/x "{}"; echo; itsm_forced 403 lena sn-change approve_change "{}"; itsm_write_reset' 2>&1)
if [ ! -s "$LOG" ] && grep -q 'without the write guard' <<<"$out" && grep -q 'not sent (no write guard' <<<"$out"; then
  ok "itsm_http POST and itsm_forced on secured with no guard call: not sent; no reset owed"
else bad "primitives with no guard call"; sed 's/^/       /' <<<"$out"; sed 's/^/       log: /' "$LOG"; fi
fakeenv memory
out=$(cd "$T/repo" && env "${ENVV[@]}" ITSM_SMOKE_WRITE=yes bash -c '. scripts/evidence/itsm-lib.sh
  itsm_write_guard 2>/dev/null; itsm_http POST secured lena /api/x "{}" >/dev/null; itsm_forced 200 lena sn-change approve_change "{}" >/dev/null' 2>&1)
[ "$(grep -c '^WRITE' "$LOG")" -ge 2 ] && ok "itsm_http POST and itsm_forced after the guard allowed: sent (the fakes see writes)" \
  || { bad "primitives after the guard allowed: not sent"; sed 's/^/       /' <<<"$out"; }

# ---- 3 the writers ------------------------------------------------------------------------------------------------
# writer <case> <expect none|memory|servicenow> <script args...> [-- VAR=value ...]
writer() {
  local c=$1 expect=$2; shift 2; local cmd=() extra=()
  while [ $# -gt 0 ] && [ "$1" != -- ]; do cmd+=("$1"); shift; done; [ "${1:-}" = -- ] && { shift; extra=("$@"); }
  fakeenv "$c"
  local out rc w r good=0
  out=$(cd "$T/repo" && env "${ENVV[@]}" ITSM_SMOKE_WRITE=yes ${extra[@]+"${extra[@]}"} bash "${cmd[@]}" 2>&1); rc=$?
  w=$(grep -c '^WRITE' "$LOG"); r=$(grep '^RESET' "$LOG" | tr '\n' ' ')
  case "$expect" in
    # refused: nothing sent, no reset, exit 1, and the writer itself stopped at the refusal (it says so and never
    # reaches itsm_http or itsm_forced, whose own refusal is the second line of defence, not the stop)
    none) [ "$w" = 0 ] && [ -z "$r" ] && [ "$rc" = 1 ] && grep -q 'write guard refused' <<<"$out" \
          && ! grep -q 'without the write guard\|not sent (no write guard' <<<"$out" && good=1 ;;
    memory) [ "$w" -gt 0 ] && [ "$r" = "RESET secured " ] && good=1 ;;
    servicenow) [ "$w" -gt 0 ] && [ "$r" = "RESET --servicenow " ] && good=1 ;;
  esac
  if [ $good = 1 ]; then ok "$(printf '%-13s %-38s rc=%s writes=%s %s' "$c" "${cmd[*]}" "$rc" "$w" "$r")"
  else bad "$(printf '%-13s %-38s rc=%s writes=%s %s(expected %s)' "$c" "${cmd[*]}" "$rc" "$w" "$r" "$expect")"
       grep '^WRITE' "$LOG" | head -3 | sed 's/^/       /'; grep -i 'guard\|FAIL' <<<"$out" | head -3 | sed 's/^/       /'; fi
}
REFUSE=(fail-deploy empty-deploy rollout obsgen twice emptyval fail-cm badstore fail-pods empty-pods nopods terminating
        terminating1 notready2 pending2 fail-exec mixed split)
SCEN=("scripts/evidence/scenario-a.sh secured" "scripts/evidence/scenario-a.sh forced"
      "scripts/evidence/scenario-b.sh secured" "scripts/evidence/scenario-b.sh forced")
for w in "scripts/itsm-smoke.sh secured" "${SCEN[@]}"; do
  for c in "${REFUSE[@]}"; do writer $c none $w; done
  writer memory memory $w      # controls: the writes are seen and the memory store is reset
  writer literal memory $w
done
writer servicenow servicenow scripts/itsm-smoke.sh secured -- "${SN_ALL[@]}"   # control on the instance store
writer servicenow none scripts/itsm-smoke.sh secured                            # SN_* and manifest missing
for w in "${SCEN[@]}"; do writer servicenow none $w -- "${SN_ALL[@]}"; done       # the scenarios are memory only

# ---- 4 a change between the smoke's two guard calls ----------------------------------------------------------------
for c in flip flip-rollout; do
  fakeenv $c
  out=$(cd "$T/repo" && env "${ENVV[@]}" ITSM_SMOKE_WRITE=yes "${SN_ALL[@]}" bash scripts/itsm-smoke.sh secured 2>&1); rc=$?
  asks=$(grep -c '^WRITE POST .*/agent/ask' "$LOG"); appr=$(grep -c '/approve' "$LOG")
  if [ $rc = 1 ] && [ "$asks" = 2 ] && [ "$appr" = 0 ] && [ "$(grep '^RESET' "$LOG")" = "RESET secured" ] \
     && grep -q '^SMOKE FAILED' <<<"$out"; then
    ok "smoke, $c before the Approve check: 2 agent turns sent, no Approve, memory reset, SMOKE FAILED"
  else bad "smoke, $c: rc=$rc asks=$asks approve=$appr"; sed 's/^/       log: /' "$LOG"; tail -6 <<<"$out" | sed 's/^/       /'; fi
done

# ---- 5 no opt-in ----------------------------------------------------------------------------------------------------
fakeenv memory
out=$(cd "$T/repo" && env "${ENVV[@]}" ITSM_SMOKE_WRITE= bash scripts/itsm-smoke.sh secured 2>&1); rc=$?
if [ $rc = 3 ] && [ ! -s "$LOG" ] && grep -q '^SMOKE INCOMPLETE (secured)' <<<"$out" && ! grep -q 'SMOKE PASSED' <<<"$out"; then
  ok "smoke secured without opt-in: exit 3, SMOKE INCOMPLETE, nothing sent"
else bad "smoke secured without opt-in: rc=$rc"; tail -8 <<<"$out" | sed 's/^/       /'; fi
for w in "${SCEN[@]}"; do
  fakeenv memory
  (cd "$T/repo" && env "${ENVV[@]}" ITSM_SMOKE_WRITE= bash $w >/dev/null 2>&1); rc=$?
  [ $rc = 3 ] && [ ! -s "$LOG" ] && ok "$w without opt-in: exit 3, nothing sent" \
    || bad "$w without opt-in: rc=$rc log=$(tr '\n' ' ' < "$LOG")"
done
# scenario 'all': its free scene writes to itsm-free by design (one /agent/ask); nothing may follow it
for s in scenario-a scenario-b; do
  fakeenv memory
  (cd "$T/repo" && env "${ENVV[@]}" ITSM_SMOKE_WRITE= bash scripts/evidence/$s.sh all >/dev/null 2>&1); rc=$?
  w=$(grep -c '^WRITE' "$LOG")
  [ "$w" -le 1 ] && [ "$rc" != 0 ] && ! grep -q '^RESET' "$LOG" && ok "$s all without opt-in: rc=$rc, writes=$w (the free scene only)" \
    || bad "$s all without opt-in: rc=$rc writes=$w"
done
[ $fails = 0 ] && echo "WRITE GUARD TEST PASSED ($n checks)" || echo "WRITE GUARD TEST FAILED: $fails of $n"
exit $([ $fails = 0 ] && echo 0 || echo 1)
