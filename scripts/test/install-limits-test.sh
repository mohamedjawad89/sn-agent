#!/usr/bin/env bash
# Test (no cluster): what the install opens, and to whom.
#  1 the guide's pod: only the router reaches it, and only the oauth-proxy's port.
#  2 the guide's Terminal: no right to run commands in pods or to get another account's token.
# Usage: scripts/test/install-limits-test.sh     (needs kustomize, kubectl or oc, and a Python with PyYAML: PYTHON=<path>
#        names another one)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"; cd "$ROOT"
PY="$(command -v "${PYTHON:-python3}")"
"$PY" -c 'import yaml' 2>/dev/null || { echo "a Python with PyYAML is required (PYTHON=<path>)" >&2; exit 2; }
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
holds "$W/showroom.yaml" 'all((x["roleRef"]["kind"], x["roleRef"]["name"]) in [(y["kind"], y["metadata"]["name"]) for y in d]
  for x in d if x["kind"] in ("RoleBinding", "ClusterRoleBinding"))' && ok || bad "a binding names a role that is not in the render"

if [ "$fail" = 0 ]; then echo "OK: $pass checks"; else echo "$fail of $((pass + fail)) checks failed" >&2; exit 1; fi
