#!/usr/bin/env bash
# Gateway test (no cluster): the approved-agent rule of the two MCP gateway AuthPolicies
# (gitops/platform/mcp-gateway/authpolicy-mcp.yaml, authpolicy-tools.yaml) against the issuer x azp cross-product.
# 1 renders gitops/platform/mcp-gateway with the Argo CD Application's issuer patches applied the way Argo CD does
#   (inline patches in the same kustomization), cluster domain example.test;
# 2 checks all six expressions (predicate, 403 message, 403 body, in both policies) open with the same rule and hold
#   the patched msg issuer, never the placeholder;
# 3 evaluates that rule (a small CEL-subset translation, enough for this one expression) for each token in the
#   table below: only azp msg-desk-agent from exactly realm msg gets in. The rule before the old realm was removed
#   must fail the same table, so the table does tell them apart.
# Usage: scripts/test/gateway-approved-agent-test.sh      (needs oc or kustomize, yq v4 and python3)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
command -v yq >/dev/null || { echo "yq (v4) is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 2; }
if command -v kustomize >/dev/null; then KZ=(kustomize build); else KZ=(oc kustomize); fi
W="$(mktemp -d "${TMPDIR:-/tmp}/gateway-approved-agent.XXXXXX")"
trap 'rm -rf "$W"' EXIT

cp -R "$ROOT/gitops/platform/mcp-gateway" "$W/gw"
D=example.test
yq '{"patches": .spec.source.kustomize.patches}' "$ROOT/gitops/bootstrap/apps/platform-mcp-gateway.yaml" \
  | sed "s/\${CLUSTER_DOMAIN}/$D/g" >> "$W/gw/kustomization.yaml"
"${KZ[@]}" "$W/gw" > "$W/render.yaml"
yq ea -o=json '[select(.kind == "AuthPolicy")]' "$W/render.yaml" > "$W/policies.json"

python3 - "$W/policies.json" "$D" <<'PY'
import json, re, sys

policies = json.load(open(sys.argv[1]))
D = sys.argv[2]
PARASOL, MSG = f"https://sso.apps.{D}/realms/parasol", f"https://sso.apps.{D}/realms/msg"
GW_AUD = f"https://mcp.apps.{D}/mcp"
# The rule while the gateway served both realms, verbatim (f"" only for the issuer).
OLD = ("((has(auth.identity.azp) && (auth.identity.azp in ['parasol-claims-agent', 'parasol-fraud-agent'] || "
       "(auth.identity.azp.startsWith('agent-') && has(auth.identity.owner_enabled) && auth.identity.owner_enabled == true "
       "&& has(auth.identity.aud) && (type(auth.identity.aud) == string ? [auth.identity.aud] : auth.identity.aud)"
       ".exists(a, a == auth.identity.iss.replace('https://sso.', 'https://mcp.').replace('/realms/parasol', '/mcp'))))) || "
       f"(has(auth.identity.azp) && auth.identity.azp == 'msg-desk-agent' && has(auth.identity.iss) && auth.identity.iss == '{MSG}'))")

passed = 0
def check(what, ok, detail=""):
    global passed
    if not ok:
        print(f"FAIL {what} {detail}", file=sys.stderr); sys.exit(1)
    passed += 1; print(f"ok   {what}")

# --- 2: the six expressions -------------------------------------------------------------------------------------
assert len(policies) == 2, [p["metadata"]["name"] for p in policies]
rules = []
for p in policies:
    name, r = p["metadata"]["name"], p["spec"]["rules"]
    check(f"{name}: one issuer, realm msg, patched", [a["jwt"]["issuerUrl"] for a in r["authentication"].values()] == [MSG])
    check(f"{name}: nothing of the old realm or its agents", not re.search(r"parasol-(claims|fraud)-agent|realms/parasol|'agent-|owner", json.dumps(p)))
    exprs = {"predicate": r["authorization"]["approved-agent"]["patternMatching"]["patterns"][0]["predicate"],
             "message": r["response"]["unauthorized"]["message"]["expression"],
             "body": r["response"]["unauthorized"]["body"]["expression"]}
    pred = exprs["predicate"]
    rules.append(pred)
    for k, e in exprs.items():
        check(f"{name} {k}: placeholder replaced", "CLUSTER_DOMAIN" not in e)
        check(f"{name} {k}: names the msg issuer exactly once", e.count(f"'{MSG}'") == 1)
        # message: "(" + rule + " ? ..."; body: rule + "\n ? ..."; predicate: the rule itself
        check(f"{name} {k}: opens with the same approved-agent rule", e.startswith("(" + pred if k == "message" else pred))
check("both policies hold the same rule", rules[0] == rules[1])
NEW = rules[0]

# --- 3: evaluate -----------------------------------------------------------------------------------------------
def to_python(cel):
    """Translate this rule's CEL subset to a Python expression over a dict `t` (the token claims)."""
    s = cel.replace("(type(auth.identity.aud) == string ? [auth.identity.aud] : auth.identity.aud)", "auds(t)")
    s = re.sub(r"\.exists\(a, a == ([^()]*(?:\([^()]*\)[^()]*)*)\)", r".exists(lambda a: a == \1)", s)
    s = re.sub(r"has\(auth\.identity\.(\w+)\)", r"('\1' in t)", s)
    s = re.sub(r"auth\.identity\.(\w+)", r"t['\1']", s)
    s = s.replace("&&", " and ").replace("||", " or ").replace("startsWith", "startswith").replace("== true", "== True")
    assert "?" not in s and "!" not in s, s
    return s

class L(list):
    def exists(self, f): return any(f(a) for a in self)
def auds(t): return L([t["aud"]] if isinstance(t["aud"], str) else t["aud"])
new_rule, old_rule = (eval("lambda t: " + to_python(c), {"auds": auds}) for c in (NEW, OLD))

def tok(iss, azp, **kw): return dict(iss=iss, azp=azp, **kw)
own = dict(owner_enabled=True, aud=["parasol-portal", GW_AUD])
# (token, expected new result, what)
table = [
    (tok(MSG, "msg-desk-agent"), True, "realm msg + msg-desk-agent: accepted"),
    (tok(PARASOL, "msg-desk-agent"), False, "old realm + msg-desk-agent: refused"),
    ({"azp": "msg-desk-agent"}, False, "msg-desk-agent, no issuer: refused"),
    ({"iss": MSG}, False, "realm msg, no azp: refused"),
    ({}, False, "neither issuer nor azp: refused"),
    *((tok(iss, "msg-desk-agent"), False, f"look-alike issuer {what} + msg-desk-agent: refused") for iss, what in (
        (MSG + "2", "msg2"), (MSG + "/", "with a slash"), (MSG.upper(), "in capitals"), (MSG.replace("https", "http"), "over http"),
        (MSG.replace(D, D + ".evil.test"), "on another host"), ("https://evil.test/?" + MSG, "inside another address"), ("", "empty"))),
    *((tok(iss, azp), False, f"{where} + {azp}: refused") for iss, where in ((PARASOL, "old realm"), (MSG, "realm msg"))
      for azp in ("parasol-claims-agent", "parasol-fraud-agent", "parasol-portal", "msg-desk-portal", "msg-desk-cli", "msg-desk-agent2", "MSG-DESK-AGENT", "")),
    *((tok(iss, "agent-lena", **own), False, f"{where} + agent-lena, enabled, gateway aud: refused") for iss, where in ((PARASOL, "old realm"), (MSG, "realm msg"))),
]
for t, want, what in table:
    got = new_rule(t)
    check(what, got == want, f"(got {got})")
wrong = [what for t, want, what in table if old_rule(t) != want]
check(f"the rule for both realms fails this table ({len(wrong)} rows)", len(wrong) >= 5)
print(f"{passed} checks passed")
PY
