#!/usr/bin/env bash
# Test (no cluster): every desk_* metric that an alert rule or a dashboard reads is one that the code emits. A panel or an
# alert on a metric that nobody emits stays empty without any error.
# Read: every file with a PrometheusRule or a PersesDashboard. Emitted: the counters and timers of the Java code and the
# "# TYPE" lines of the Python exporters (guardrails proxy, tool scanner).
# Usage: scripts/test/metric-names-test.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - <<'PY'
import re, subprocess, sys
files = [f for f in subprocess.run(["git", "ls-files", "-z", "gitops", "apps"], check=True, capture_output=True, text=True).stdout.split("\0")
         if f.endswith((".yaml", ".yml", ".java", ".py")) and "/src/test/" not in f]
text = {f: open(f, encoding="utf-8").read() for f in files}

def check(text):
    """(problems, number of names read)"""
    emitted, read = set(), {}
    for f, t in text.items():
        if f.endswith(".java"):
            for m in re.finditer(r'\b(counter|gauge|summary|timer|builder)\(\s*"(desk_\w+)"', t): emitted |= {m[2]} | ({m[2] + s for s in ("_bucket", "_sum", "_count", "_max")} if m[1] in ("timer", "builder", "summary") else set())
        else: emitted |= set(re.findall(r"# TYPE (desk_\w+) ", t))
        if re.search(r"^kind: (PrometheusRule|PersesDashboard)\s*$", t, re.M):
            for n, l in enumerate(t.split("\n"), 1):
                for m in re.findall(r"\bdesk_\w+", l): read.setdefault(m, "%s:%d" % (f, n))
    return ["%s reads %s, which nothing emits" % (w, m) for m, w in sorted(read.items()) if m not in emitted], len(read)

bad, n = check(text)
# the check's own tests: a metric that lost its emitter, in Java and in Python, and a metric with a wrong name in a rule
def without(kind, name): return {f: t.replace(name, "gone_" + name) if f.endswith(kind) or (kind == ".py" and "# TYPE " + name in t) else t for f, t in text.items()}
rule = next(f for f, t in text.items() if re.search(r"^kind: PrometheusRule\s*$", t, re.M) and "desk_agent_tokens_total" in t)
own = [("the Java counter is renamed", without(".java", "desk_tool_calls_total"), "desk_tool_calls_total"),
       ("the Java timer is renamed", without(".java", "desk_agent_latency_seconds"), "desk_agent_latency_seconds_bucket"),
       ("the exporter's gauge is renamed", without(".py", "desk_mcp_tool_scan_tools"), "desk_mcp_tool_scan_tools"),
       ("a rule reads another name", {**text, rule: text[rule].replace("desk_agent_tokens_total", "desk_agent_token_total")}, "desk_agent_token_total")]
for what, t, name in own:
    if not any("reads %s," % name in p for p in check(t)[0]): bad.append("own test: %s, and it was not caught" % what)
if n < 10: bad.append("only %d metric names read: the rules or the dashboards were not found" % n)
for p in bad: print("FAIL " + p)
print("%s: %d metric names read, %d own tests" % ("NOT OK" if bad else "OK", n, len(own)))
sys.exit(1 if bad else 0)
PY
