#!/usr/bin/env bash
# Test (no cluster): what the install opens, and to whom.
#  1 the guide's pod: only the router reaches it, and only the oauth-proxy's port.
#  2 the guide's Terminal can only read, and no Secret.
#  3 FRAME_CONSOLES: the router's headers change only when it is 1, and the setting reaches the step;
#    --revert says "removed" only when the headers are gone.
#  4 the Argo CD project: only the repository of the install.
#  5 --servicenow writes one Secret and nothing else, and says no when it was not written.
#  6 ITSM_BACKEND: the data of the secured desk, in the rendered servers; a wrong value stops before any call.
# The stub directory comes FIRST on PATH by absolute path, so the real oc is never reached by the scripts under test.
# Usage: scripts/test/install-limits-test.sh     (needs helm, kustomize, kubectl or oc, and a Python with PyYAML:
#        PYTHON=<path> names another one)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
PY="$(command -v "${PYTHON:-python3}")"
"$PY" -c 'import yaml' 2>/dev/null || { echo "a Python with PyYAML is required (PYTHON=<path>)" >&2; exit 2; }
command -v helm >/dev/null || { echo "helm is required" >&2; exit 2; }
if command -v kustomize >/dev/null; then KZ=(kustomize build); elif command -v kubectl >/dev/null; then KZ=(kubectl kustomize); else KZ=(oc kustomize); fi
W="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/install-limits-test.XXXXXX")" && pwd -P)"; trap 'rm -rf "$W"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); }
bad() { fail=$((fail + 1)); echo "FAIL $*"; }
# holds <file> <Python expression over d, the list of its objects>
holds() { "$PY" -c 'import sys, yaml; d = [x for x in yaml.safe_load_all(open(sys.argv[1])) if x]; sys.exit(not eval("(" + sys.argv[2] + ")"))' "$1" "$2"; }

# ---- 1 the guide's pod ---------------------------------------------------------------------------------------------
"${KZ[@]}" gitops/platform/showroom > "$W/showroom.yaml"
holds "$W/showroom.yaml" '[(x["metadata"]["namespace"], x["spec"]) for x in d if x["kind"] == "NetworkPolicy"] == [("desk-guide", {
  "podSelector": {"matchLabels": {"app": "showroom"}}, "policyTypes": ["Ingress"],
  "ingress": [{"from": [{"namespaceSelector": {"matchLabels": {"network.openshift.io/policy-group": "ingress"}}}],
               "ports": [{"protocol": "TCP", "port": 4180}]}]})]' && ok || bad "the guide has exactly one network policy: the router, port 4180"
holds "$W/showroom.yaml" '[x["spec"]["template"]["metadata"]["labels"]["app"] for x in d if x["kind"] == "Deployment"] == ["showroom"]
  and [p["targetPort"] for x in d if x["kind"] == "Service" for p in x["spec"]["ports"]] == [4180]' \
  && ok || bad "the policy selects the guide's pod, and the Service uses the open port"

# ---- 2 the guide's Terminal ----------------------------------------------------------------------------------------
holds "$W/showroom.yaml" '[(x["metadata"]["name"], r) for x in d if x["kind"] in ("Role", "ClusterRole") for r in x["rules"]
  if {"*", "pods/*", "*/exec", "pods/exec", "pods/attach", "*/token", "serviceaccounts/*", "serviceaccounts/token", "secrets"} & set(r["resources"]) or "*" in r["verbs"]] == []' \
  && ok || bad "a role of the Terminal allows exec, a token or a Secret"
holds "$W/showroom.yaml" '[(x["metadata"]["name"], r["verbs"]) for x in d if x["kind"] in ("Role", "ClusterRole") for r in x["rules"]
  if not r["verbs"] or set(r["verbs"]) - {"get", "list", "watch"}] == []' && ok || bad "a role of the Terminal can change something"
holds "$W/showroom.yaml" 'all((x["roleRef"]["kind"], x["roleRef"]["name"]) in [(y["kind"], y["metadata"]["name"]) for y in d]
  for x in d if x["kind"] in ("RoleBinding", "ClusterRoleBinding"))' && ok || bad "a binding names a role that is not in the render"

# ---- 3 FRAME_CONSOLES ----------------------------------------------------------------------------------------------
mkdir -p "$W/bin" "$W/tree/scripts" "$W/tree/gitops/platform/mcp-catalog"
cat > "$W/bin/oc" <<'STUB'
#!/usr/bin/env bash
# writes down every call and every manifest; answers what install.sh needs to reach the end of a finished sync
echo "$*" >> "$CALLS"
case "$*" in
  "auth can-i"*) echo yes;;
  "apply -f -") { echo "---"; cat; } >> "$CALLS.yaml";;
  "apply --server-side"*) cat > "$CALLS.secret"; [ -z "${APPLY_FAILS:-}" ] || { echo "$APPLY_FAILS" >&2; exit 1; };;
  *"apply"*"-f -"*) cat >/dev/null;;
  "get ns itsm-secured"*) [ -z "${NO_NS:-}" ] || exit 1;;
  "get dns cluster"*) echo cluster.example;;
  "get ingresses.config"*) echo apps.cluster.example;;
  "get argocd"*|"get sts"*) echo 4Gi;;
  "get ingresscontroller"*) n=$(cat "$CALLS.reads" 2>/dev/null || echo 0); echo $((n + 1)) > "$CALLS.reads"
    [ "$n" != "${READ_FAILS:-}" ] || exit 1
    [ ! -f "$CALLS.actions" ] || cat "$CALLS.actions";;
  "patch ingresscontroller"*remove*) [ -z "${PATCH_FAILS:-}" ] || exit 1; [ -n "${PATCH_IDLE:-}" ] || rm -f "$CALLS.actions";;
  "get application parasol"*operationState.phase*) echo Succeeded;;
  "get application parasol"*valuesObject.env.ITSM_BACKEND*) [ -z "${READ_LIVE_FAILS:-}" ] || exit 1; echo -n "${LIVE:-}";;
  "get application parasol"*metadata.name*) echo parasol;;
  "get application parasol"*status.resources*) printf '%b' "${ROWS:-env-itsm-secured OutOfSync\\nenv-secured Synced\\n}";;
  "get application env-itsm-secured"*patches*) [ -z "${PATCHES_FAIL:-}" ] || exit 1; cat "${APPLIED:-/dev/null}";;
esac
STUB
chmod +x "$W/bin/oc"; printf '#!/bin/sh\nexit 0\n' > "$W/bin/sleep"; chmod +x "$W/bin/sleep"
cp scripts/install-step.sh scripts/showroom-framing.sh scripts/repo-source.sh "$W/tree/scripts/"; cp install.sh "$W/tree/"
cp gitops/platform/mcp-catalog/gen-ai-mcp-servers.yaml "$W/tree/gitops/platform/mcp-catalog/"
for s in seed-demo console-plugins; do printf '#!/bin/sh\nexit 0\n' > "$W/tree/scripts/$s.sh"; chmod +x "$W/tree/scripts/$s.sh"; done
run() {   # run <name> <script> <argument, or -> [NAME=value ...]: a fresh environment, stopped after 20 s; out and rc
  export CALLS="$W/$1.calls"; local s="$2" a="$3"; shift 3; [ "$a" != - ] || a=""
  : > "$CALLS"; : > "$CALLS.yaml"; rc=0
  out="$(cd "$W/tree" && env -i PATH="$W/bin:$PATH" HOME="$W" CALLS="$CALLS" INSTALL_ENV=none "$@" perl -e 'alarm 20; exec @ARGV' bash "$s" ${a:+"$a"} 2>&1 < /dev/null)" || rc=$?
}
for v in "" 0 true; do
  run "off$v" scripts/install-step.sh demo CLUSTER_DOMAIN=cluster.example ${v:+"FRAME_CONSOLES=$v"}
  [ "$rc" = 0 ] && ! grep -q ingresscontroller "$CALLS" && [ "$(grep -c '^FRAME_CONSOLES is not 1' <<<"$out")" = 1 ] && ! grep -q WARN <<<"$out" \
    && ok || bad "FRAME_CONSOLES='$v' leaves the router alone, with one line and no WARN ($rc): $out"
done
run on scripts/install-step.sh demo CLUSTER_DOMAIN=cluster.example FRAME_CONSOLES=1
[ "$rc" = 0 ] && [ "$(grep -c '^patch ingresscontroller default' "$CALLS")" = 1 ] && grep -q "frame-ancestors 'self' https://showroom-desk-guide.apps.cluster.example" "$CALLS" \
  && ! grep -qE 'WARN|is not 1' <<<"$out" && ok || bad "FRAME_CONSOLES=1 sets the headers once ($rc): $out"
revert() {   # revert <name> <actions there: 1 or 0> <rc> <words> [NAME=value]
  local n="$1" want="$3" words="$4"; [ "$2" = 0 ] || echo '{"response":[{"name":"X"}]}' > "$W/$n.calls.actions"; shift 4
  run "$n" scripts/showroom-framing.sh --revert "$@"
  [ "$rc" = "$want" ] && grep -q "$words" <<<"$out" && { [ "$want" = 0 ] || ! grep -q 'header actions removed' <<<"$out"; } && ok || bad "--revert, $n ($rc): $out"
}
revert removed 1 0 'header actions removed'
revert absent 0 0 'nothing to remove'
! grep -q '^patch' "$W/absent.calls" && ok || bad "--revert patches a router without header actions"
revert unreadable 1 1 'cannot be read' READ_FAILS=0
revert refused 1 1 'the removal failed' PATCH_FAILS=1
revert still-there 1 1 'NOT removed' PATCH_IDLE=1
revert unread-after 1 1 'cannot be read again' READ_FAILS=1
URL=https://git.example/desk.git; keys=(REPO_URL=$URL REPO_REVISION=release-1)
for m in AGENT GUARD JUDGE; do keys+=("${m}_ENDPOINT=https://model.example/v1" "${m}_KEY=x"); done
value() { "$PY" -c 'import sys, yaml
for d in yaml.safe_load_all(open(sys.argv[1])):
    if d and d["kind"] == "Application": print(d["spec"]["source"]["helm"]["valuesObject"]["env"].get("FRAME_CONSOLES"))' "$CALLS.yaml"; }
run install-on install.sh - "${keys[@]}" FRAME_CONSOLES=1
[ "$rc" = 0 ] && [ "$(value)" = 1 ] && ok || bad "install.sh passes FRAME_CONSOLES=1 on ($rc): $(value) $out"
run install-off install.sh - "${keys[@]}"
[ "$rc" = 0 ] && [ "$(value)" = None ] && ok || bad "install.sh passes no FRAME_CONSOLES when it is not set ($rc): $(value) $out"

# ---- 4 the Argo CD project: rendered with the values install.sh passed above --------------------------------------
"$PY" -c 'import sys, yaml
for d in yaml.safe_load_all(open(sys.argv[1])):
    if d and d["kind"] == "Application": print(yaml.safe_dump(d["spec"]["source"]["helm"]["valuesObject"]))' "$CALLS.yaml" > "$W/values.yaml"
helm template parasol gitops/bootstrap -f "$W/values.yaml" > "$W/root.yaml"
holds "$W/root.yaml" "[x['spec']['sourceRepos'] for x in d if x['kind'] == 'AppProject'] == [['$URL']]" && ok || bad "the project accepts only $URL"
holds "$W/root.yaml" "{s['repoURL'] for x in d if x['kind'] == 'Application' and x['spec']['project'] == 'parasol' for s in x['spec'].get('sources', [x['spec'].get('source')])} == {'$URL'}" \
  && ok || bad "an Application of the project uses another repository"
holds "$W/root.yaml" "not any('\${' in yaml.safe_dump(x) for x in d if x['kind'] in ('AppProject', 'Application'))" && ok || bad "a variable is not replaced"

# ---- 5 the ServiceNow settings alone ------------------------------------------------------------------------------
sn=(SN_URL=https://sn.example SN_CLIENT_ID=made-up-id SN_CLIENT_SECRET=made-up-secret SN_KB_BASE=made-up-kb)
# only the sign-in check and the one apply: no namespace, no Job, no patch, no other Secret
only_secret() { ! grep -vE '^(auth can-i|apply --server-side --field-manager=parasol-install-servicenow -f -$)' "$CALLS"; }
quiet() { ! grep -q 'made-up' <<<"$out" && ! grep -q 'made-up' "$CALLS"; }
run sn-written install.sh --servicenow "${sn[@]}"
[ "$rc" = 0 ] && grep -q '^Secret itsm-servicenow: written' <<<"$out" && [ "$(grep -c '^apply' "$CALLS")" = 1 ] && only_secret && quiet && ok || bad "--servicenow writes one Secret ($rc): $out"
"$PY" -c 'import sys, yaml, base64
d = yaml.safe_load(open(sys.argv[1])); got = {k: base64.b64decode(v).decode() for k, v in d["data"].items()}
sys.exit((d["metadata"]["name"], d["metadata"]["namespace"]) != ("itsm-servicenow", "itsm-secured") or got != dict(x.split("=", 1) for x in sys.argv[2:]))' \
  "$W/sn-written.calls.secret" "${sn[@]}" && ok || bad "the Secret holds the four values"
refused() {   # refused <name> <applies> <words> [NAME=value ...]: exit 1, and the output never says written
  local n="$1" applies="$2" words="$3"; shift 3; run "$n" install.sh --servicenow "$@"
  [ "$rc" = 1 ] && grep -q "$words" <<<"$out" && ! grep -q 'itsm-servicenow: written' <<<"$out" && [ "$(grep -c '^apply' "$CALLS")" = "$applies" ] && only_secret && quiet \
    && ok || bad "--servicenow, $n ($rc): $out"
}
refused sn-none 0 'skipped'
refused sn-partial 0 'not written: install.env sets SN_URL but not' SN_URL=https://sn.example
refused sn-placeholder 0 'but not SN_URL' "${sn[@]}" SN_URL='https://<instance>.service-now.com'
refused sn-conflict 1 'left unchanged' "${sn[@]}" APPLY_FAILS='Apply failed with 1 conflict: made-up-secret'
refused sn-failed 1 'oc apply failed' "${sn[@]}" APPLY_FAILS='forbidden: made-up-secret'
refused sn-no-namespace 1 'oc apply failed' "${sn[@]}" NO_NS=1 APPLY_FAILS='namespaces "itsm-secured" not found'
run sn-first install.sh - "${keys[@]}" "${sn[@]}" NO_NS=1
[ "$rc" = 0 ] && [ "$(grep -c '^create ns itsm-secured' "$CALLS")" = 1 ] && grep -q 'itsm-servicenow: written' <<<"$out" && quiet && ok || bad "a first install makes the namespace for the Secret ($rc): $out"
run sn-install install.sh - "${keys[@]}" SN_URL=https://sn.example
[ "$rc" = 0 ] && grep -q 'WARN: Secret itsm-servicenow not written' <<<"$out" && grep -q '^sync started' <<<"$out" && ok || bad "a full install goes on with a warning ($rc): $out"

# ---- 6 ITSM_BACKEND ------------------------------------------------------------------------------------------------
root_values() { "$PY" -c 'import sys, yaml
for d in yaml.safe_load_all(open(sys.argv[1])):
    if d and d["kind"] == "Application": print(yaml.safe_dump(d["spec"]["source"]["helm"]["valuesObject"]))' "$CALLS.yaml"; }
# desk <values file> <out>: the secured servers as Argo CD renders them, with the patches of their Application
desk() {
  helm template parasol gitops/bootstrap -f "$1" > "$W/desk-root.yaml"
  rm -rf "$W/desk"; mkdir "$W/desk"; cp -R gitops/envs/itsm-secured "$W/desk/base"
  "$PY" -c 'import sys, yaml
app = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["kind"] == "Application" and d["metadata"]["name"] == "env-itsm-secured"][0]
p = sys.argv[2]; k = yaml.safe_load(open(p)); k["patches"] = k.get("patches", []) + app["spec"]["source"]["kustomize"]["patches"]
yaml.safe_dump(k, open(p, "w"), sort_keys=False)' "$W/desk-root.yaml" "$W/desk/base/kustomization.yaml"
  "${KZ[@]}" "$W/desk/base" > "$2"
}
# stores <render>: "<server> <store>" as each server gets it, a reference followed to its ConfigMap
stores() { "$PY" -c 'import sys, yaml
d = [x for x in yaml.safe_load_all(open(sys.argv[1])) if x]
cm = {x["metadata"]["name"]: x["data"] for x in d if x["kind"] == "ConfigMap"}
for x in sorted((x for x in d if x["kind"] == "Deployment"), key=lambda x: x["metadata"]["name"]):
    e = [e for c in x["spec"]["template"]["spec"]["containers"] for e in c["env"] if e["name"] == "ITSM_BACKEND"][0]
    r = e.get("valueFrom", {}).get("configMapKeyRef")
    print(x["metadata"]["name"], cm[r["name"]][r["key"]] if r else e["value"])' "$1"; }
want() { printf '%s\n' "package-ops memory" "service-health memory" "sn-change $1" "sn-cmdb $1" "sn-incident $1" "sn-knowledge $1"; }
"${KZ[@]}" gitops/envs/itsm-secured > "$W/desk-git.yaml"
backend() {   # backend <name> <store expected> [NAME=value ...]: a full install, then the servers it leads to
  local n="$1" b="$2"; shift 2; run "$n" install.sh - "${keys[@]}" "$@"
  root_values > "$W/$n.values"; desk "$W/$n.values" "$W/$n.desk"
  [ "$rc" = 0 ] && [ "$(stores "$W/$n.desk")" = "$(want "$b")" ] && grep -qx "data of the secured desk: $b" <<<"$out" && ok || bad "ITSM_BACKEND, $n ($rc): $(stores "$W/$n.desk") $out"
}
backend be-unset servicenow
backend be-servicenow servicenow ITSM_BACKEND=servicenow
cmp -s "$W/be-unset.desk" "$W/desk-git.yaml" && cmp -s "$W/be-servicenow.desk" "$W/desk-git.yaml" && ok || bad "the default renders what Git holds"
backend be-memory memory ITSM_BACKEND=memory
backend be-again memory ITSM_BACKEND=memory LIVE=memory
backend be-kept memory LIVE=memory
backend be-back servicenow ITSM_BACKEND=servicenow LIVE=memory
echo '{}' > "$W/none.values"; desk "$W/none.values" "$W/none.desk"
[ "$(stores "$W/none.desk")" = "$(want servicenow)" ] && ok || bad "a root Application without the value renders the default"
for b in Memory mock "memory x"; do for a in - --apps --servicenow; do
  run be-wrong install.sh "$a" "${keys[@]}" "${sn[@]}" "ITSM_BACKEND=$b"
  [ "$rc" = 1 ] && grep -q 'must be memory or servicenow' <<<"$out" && [ ! -s "$CALLS" ] && ok || bad "ITSM_BACKEND='$b' $a stops before any call ($rc): $out"
done; done
run be-unread install.sh - "${keys[@]}" READ_LIVE_FAILS=1
[ "$rc" = 1 ] && grep -q 'could not read the installed settings' <<<"$out" && ! grep -q 'name: parasol, ' "$CALLS.yaml" && ok || bad "an unreadable cluster is not taken as the default ($rc): $out"
run be-stored install.sh - "${keys[@]}" LIVE=mock
[ "$rc" = 1 ] && grep -q 'neither memory nor servicenow' <<<"$out" && ! grep -q 'mock' <<<"$out" && ! grep -q 'name: parasol, ' "$CALLS.yaml" && ok || bad "a stored value that the servers refuse is not kept ($rc): $out"
env_patch() { grep -c '^patch application parasol .*valuesObject' "$CALLS" || true; }
# applied <values file>: the patches of ConfigMap itsm-backend in the rendered Application, as the question to oc prints them
applied() { helm template parasol gitops/bootstrap -f "$1" | "$PY" -c 'import sys, yaml
for d in yaml.safe_load_all(sys.stdin):
    if d and d["kind"] == "Application" and d["metadata"]["name"] == "env-itsm-secured":
        for p in d["spec"]["source"]["kustomize"]["patches"]:
            if p["target"]["name"] == "itsm-backend": print("%s\n%s\n---" % (p["target"]["kind"], p["patch"]))'; }
applied "$W/be-memory.values" > "$W/has-memory"; applied "$W/be-servicenow.values" > "$W/has-servicenow"
run be-apps install.sh --apps ITSM_BACKEND=memory APPLIED="$W/has-memory"
[ "$rc" = 0 ] && [ "$(env_patch)" = 1 ] && grep -q '"env":{"ITSM_BACKEND":"memory"}' "$CALLS" && grep -q '"name":"env-itsm-secured"' "$CALLS" \
  && [ "$(grep -n 'valuesObject' "$CALLS" | cut -d: -f1)" -lt "$(grep -n 'refresh=normal' "$CALLS" | cut -d: -f1)" ] && ok || bad "--apps applies the setting, then syncs ($rc): $out"
run be-apps-unset install.sh --apps
[ "$rc" = 0 ] && [ "$(env_patch)" = 0 ] && ok || bad "--apps without the setting leaves the cluster's value ($rc): $out"
run be-apps-same install.sh --apps ITSM_BACKEND=memory APPLIED="$W/has-memory" ROWS='env-itsm-secured Synced\nenv-secured Synced\n'
[ "$rc" = 0 ] && grep -q 'in sync with Git' <<<"$out" && ok || bad "--apps with the value already there ($rc): $out"
no_success() {   # no_success <name> <words> <NAME=value ...>: --apps ends with 1 and never says that all is well
  local n="$1" words="$2"; shift 2; run "$n" install.sh --apps "$@"
  [ "$rc" = 1 ] && grep -q "$words" <<<"$out" && ! grep -q 'in sync with Git' <<<"$out" && ok || bad "--apps, $n ($rc): $out"
}
for b in memory servicenow; do
  no_success "unknown-$b" 'does not know the state of: env-itsm-secured' ITSM_BACKEND=$b ROWS='env-itsm-secured Unknown\nenv-secured Synced\n'
  no_success "no-status-$b" 'does not know the state of: env-itsm-secured' ITSM_BACKEND=$b ROWS='env-itsm-secured \nenv-secured Synced\n'
  no_success "no-row-$b" 'is not among' ITSM_BACKEND=$b APPLIED="$W/has-$b" ROWS='env-secured Synced\n'
  other=memory; [ $b = servicenow ] || other=servicenow; cp "$W/has-$other" "$W/not-other"
  sed "s/value: $b/&-invalid/" "$W/has-$b" > "$W/not-longer"; sed "s/value: $b/value: old-$b/" "$W/has-$b" > "$W/not-prefix"
  cat "$W/has-$b" "$W/has-$other" > "$W/not-two"; sed "s/ITSM_BACKEND/OTHER/" "$W/has-$b" > "$W/not-key"; : > "$W/not-there"
  for n in other longer prefix two key there; do
    no_success "synced-$n-$b" 'did not reach' ITSM_BACKEND=$b APPLIED="$W/not-$n" ROWS='env-itsm-secured Synced\n'
    no_success "after-sync-$n-$b" 'did not reach' ITSM_BACKEND=$b APPLIED="$W/not-$n"
  done
done
no_success unread 'could not read' ITSM_BACKEND=memory APPLIED="$W/has-memory" PATCHES_FAIL=1
no_success unknown-other 'does not know the state of: env-secured' ROWS='env-itsm-secured Synced\nenv-secured Unknown\n'

if [ "$fail" = 0 ]; then echo "OK: $pass checks"; else echo "$fail of $((pass + fail)) checks failed" >&2; exit 1; fi
