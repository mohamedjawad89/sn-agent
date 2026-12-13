#!/usr/bin/env bash
# Gateway test (no cluster): the approved-agent rule of the two MCP gateway AuthPolicies
# (gitops/platform/mcp-gateway/authpolicy-mcp.yaml, authpolicy-tools.yaml) against the issuer x azp cross-product.
# 1 renders gitops/platform/mcp-gateway with the Argo CD Application's issuer patches applied the way Argo CD does
#   (inline patches in the same kustomization), cluster domain example.test;
# 2 checks all six expressions (predicate, 403 message, 403 body, in both policies) open with the same rule and hold
#   the patched msg issuer, never the placeholder;
# 3 evaluates that rule (a small CEL-subset translation, enough for this one expression) for each token in the
#   table below, and against the rule as it was before realm msg (commit dbf69ce): for the parasol issuer, and for
#   every azp except msg-desk-agent, the result must be the same as before.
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
cat >> "$W/gw/kustomization.yaml" <<EOF
patches:
  - target: {kind: AuthPolicy, name: mcp-auth-policy}
    patch: |-
      - {op: replace, path: /spec/rules/authentication/keycloak/jwt/issuerUrl, value: "https://sso.apps.$D/realms/parasol"}
      - {op: replace, path: /spec/rules/authentication/keycloak-msg/jwt/issuerUrl, value: "https://sso.apps.$D/realms/msg"}
  - target: {kind: AuthPolicy, name: mcp-tool-auth-policy}
    patch: |-
      - {op: replace, path: /spec/rules/authentication/keycloak/jwt/issuerUrl, value: "https://sso.apps.$D/realms/parasol"}
      - {op: replace, path: /spec/rules/authentication/keycloak-msg/jwt/issuerUrl, value: "https://sso.apps.$D/realms/msg"}
EOF
"${KZ[@]}" "$W/gw" > "$W/render.yaml"
yq ea -o=json '[select(.kind == "AuthPolicy")]' "$W/render.yaml" > "$W/policies.json"

python3 - "$W/policies.json" "$D" <<'PY'
import json, re, sys

policies = json.load(open(sys.argv[1]))
D = sys.argv[2]
PARASOL, MSG = f"https://sso.apps.{D}/realms/parasol", f"https://sso.apps.{D}/realms/msg"
GW_AUD = f"https://mcp.apps.{D}/mcp"
# The rule before realm msg (dbf69ce), verbatim.
OLD = ("(has(auth.identity.azp) && (auth.identity.azp in ['parasol-claims-agent', 'parasol-fraud-agent'] || "
       "(auth.identity.azp.startsWith('agent-') && has(auth.identity.owner_enabled) && auth.identity.owner_enabled == true "
       "&& has(auth.identity.aud) && (type(auth.identity.aud) == string ? [auth.identity.aud] : auth.identity.aud)"
       ".exists(a, a == auth.identity.iss.replace('https://sso.', 'https://mcp.').replace('/realms/parasol', '/mcp')))))")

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
    check(f"{name}: issuers patched", r["authentication"]["keycloak"]["jwt"]["issuerUrl"] == PARASOL
          and r["authentication"]["keycloak-msg"]["jwt"]["issuerUrl"] == MSG)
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
check("the parasol rule is kept verbatim inside the new one", OLD in NEW)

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
    (tok(PARASOL, "msg-desk-agent"), False, "parasol issuer + msg-desk-agent: refused"),
    (tok(MSG, "msg-desk-agent"), True, "msg issuer + msg-desk-agent: accepted"),
    (tok(MSG.replace("/msg", "/msg2"), "msg-desk-agent"), False, "other issuer + msg-desk-agent: refused"),
    (tok(MSG + "/", "msg-desk-agent"), False, "msg issuer + trailing slash + msg-desk-agent: refused (exact match)"),
    (tok(PARASOL, "parasol-claims-agent"), True, "parasol issuer + parasol-claims-agent: accepted (unchanged)"),
    (tok(PARASOL, "parasol-fraud-agent"), True, "parasol issuer + parasol-fraud-agent: accepted (unchanged)"),
    (tok(PARASOL, "parasol-portal"), False, "parasol issuer + parasol-portal (own login): refused (unchanged)"),
    (tok(PARASOL, "agent-lena", **own), True, "parasol issuer + agent-<owner>, enabled, gateway aud: accepted (unchanged)"),
    (tok(PARASOL, "agent-lena", owner_enabled=False, aud=GW_AUD), False, "parasol issuer + agent-<owner> disabled: refused (unchanged)"),
    (tok(PARASOL, "agent-lena", owner_enabled=True, aud="other"), False, "parasol issuer + agent-<owner>, wrong aud: refused (unchanged)"),
    # realm msg has no client parasol-claims-agent / parasol-fraud-agent; the rule (as before realm msg) has no issuer
    # condition for them, so a msg-issued token with that azp passes this rule, exactly as the parasol part did.
    (tok(MSG, "parasol-claims-agent"), True, "msg issuer + parasol-claims-agent: accepted, as the parasol rule had it (no issuer condition)"),
    (tok(MSG, "parasol-fraud-agent"), True, "msg issuer + parasol-fraud-agent: accepted, as the parasol rule had it"),
    (tok(MSG, "msg-desk-portal"), False, "msg issuer + msg-desk-portal (own login): refused"),
    # agent-<owner> derives the gateway aud by replacing /realms/parasol: under the msg issuer that yields .../realms/msg
    # with the mcp host, never the gateway, so a msg-issued personal-assistant token is refused (as the parasol rule had it)
    (tok(MSG, "agent-lena", **own), False, "msg issuer + agent-<owner> with the gateway aud: refused, as the parasol rule had it"),
    ({"iss": MSG}, False, "msg issuer, no azp: refused"),
    ({"azp": "msg-desk-agent"}, False, "msg-desk-agent, no iss: refused"),
]
for t, want, what in table:
    got = new_rule(t)
    check(what, got == want, f"(got {got})")
    if t.get("azp") != "msg-desk-agent":
        check(f"  same as before realm msg: {what.split(':')[0]}", got == old_rule(t))
    elif t.get("iss") != MSG:
        check(f"  same as before realm msg: {what.split(':')[0]}", got == old_rule(t) == False)
print(f"{passed} checks passed")
PY
