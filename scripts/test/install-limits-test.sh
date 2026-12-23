#!/usr/bin/env bash
# Test (no cluster): what the install opens, and to whom.
#  1 the guide's pod: only the router reaches it, and only the oauth-proxy's port.
#  2 the guide's Terminal can only read, and no Secret.
#  3 FRAME_CONSOLES: the router's headers change only when it is 1, and the setting reaches the step.
#  4 the Argo CD project: only the repository of the install.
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
  *"apply"*"-f -"*) cat >/dev/null;;
  "get dns cluster"*) echo cluster.example;;
  "get ingresses.config"*) echo apps.cluster.example;;
  "get argocd"*|"get sts"*) echo 4Gi;;
  "get application parasol"*operationState.phase*) echo Succeeded;;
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

if [ "$fail" = 0 ]; then echo "OK: $pass checks"; else echo "$fail of $((pass + fail)) checks failed" >&2; exit 1; fi
