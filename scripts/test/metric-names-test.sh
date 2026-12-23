#!/usr/bin/env bash
# Test (no cluster): every desk_* metric that an alert rule or a dashboard reads is one that the code emits. A panel or an
# alert on a metric that nobody emits stays empty without any error.
# Read: every file with a PrometheusRule or a PersesDashboard. Emitted: the counters and timers of the Java code (a timer has
# _bucket only with .publishPercentileHistogram()) and the sample lines the Python exporters write (guardrails proxy, tool
# scanner); a "# TYPE" line alone is no sample.
# Usage: scripts/test/metric-names-test.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - <<'PY'
import re, subprocess, sys
files = [f for f in subprocess.run(["git", "ls-files", "-z", "gitops", "apps"], check=True, capture_output=True, text=True).stdout.split("\0")
         if f.endswith((".yaml", ".yml", ".java", ".py")) and "/src/test/" not in f]
text = {f: open(f, encoding="utf-8").read() for f in files}

def java(t):
    """The series of one Java file. Comments do not count."""
    t, out = re.sub(r"(?m)(^|\s)//.*$", "", re.sub(r"(?s)/\*.*?\*/", "", t)), set()
    for m in re.finditer(r'\b(?:(Timer|DistributionSummary|Counter|Gauge)\s*\.\s*builder|(counter|gauge|timer|summary))\(\s*"(desk_\w+)"', t):
        out.add(m[3])
        if m[1] in ("Timer", "DistributionSummary") or m[2] in ("timer", "summary"): out |= {m[3] + s for s in ("_sum", "_count", "_max")}
        # the builder's own chain, up to its .register(
        if m[1] in ("Timer", "DistributionSummary") and re.search(r"\.publishPercentileHistogram\(\s*(true)?\s*\)", re.split(r"\.register\(|;", t[m.end():])[0]): out.add(m[3] + "_bucket")
    return out

def python(t):
    """The series of one Python exporter: the f-strings that start with a name and its labels, f"desk_x{{{labels}}} value"."""
    return set(re.findall(r"""\bf["'](desk_\w+)\{\{""", re.sub(r"(?m)^\s*#.*$", "", t)))

def check(text):
    """(problems, number of names read)"""
    emitted, read = set(), {}
    for f, t in text.items():
        emitted |= java(t) if f.endswith(".java") else python(t)
        if re.search(r"^kind: (PrometheusRule|PersesDashboard)\s*$", t, re.M):
            for n, l in enumerate(t.split("\n"), 1):
                for m in re.findall(r"\bdesk_\w+", l): read.setdefault(m, "%s:%d" % (f, n))
    return ["%s reads %s, which nothing emits" % (w, m) for m, w in sorted(read.items()) if m not in emitted], len(read)

bad, n = check(text)
# the check's own tests: a metric that lost its emitter, in Java and in Python, and a metric with a wrong name in a rule
def without(kind, old, new=None):
    """The same files with old replaced (by gone_<old>) in the Java files or in the exporters; old must be there."""
    out = {f: t.replace(old, "gone_" + old if new is None else new) if f.endswith(".java") == (kind == ".java") and (kind == ".java" or "# TYPE desk_" in t) else t for f, t in text.items()}
    if out == text: bad.append("own test: %r is not in the %s files" % (old, kind))
    return out
rule = next(f for f, t in text.items() if re.search(r"^kind: PrometheusRule\s*$", t, re.M) and "desk_agent_tokens_total" in t)
own = [("the Java counter is renamed", without(".java", "desk_tool_calls_total"), "desk_tool_calls_total"),
       ("the Java timer is renamed", without(".java", "desk_agent_latency_seconds"), "desk_agent_latency_seconds_bucket"),
       ("the timer publishes no histogram", without(".java", ".publishPercentileHistogram()", ""), "desk_agent_latency_seconds_bucket"),
       ("the histogram is in a comment", without(".java", ".publishPercentileHistogram()", "// .publishPercentileHistogram()"), "desk_agent_latency_seconds_bucket"),
       ("the histogram is in a block comment after code", without(".java", ".publishPercentileHistogram()", "/* .publishPercentileHistogram() */"), "desk_agent_latency_seconds_bucket"),
       ("the exporter's gauge is renamed", without(".py", "desk_mcp_tool_scan_tools"), "desk_mcp_tool_scan_tools"),
       ("only the scanner's sample is renamed, its TYPE line stays", without(".py", "desk_mcp_tool_definition_drift{{", "changed_metric{{"), "desk_mcp_tool_definition_drift"),
       ("only the proxy's sample is renamed, its TYPE line stays", without(".py", "desk_guardrails_detections_total{{", "changed_metric{{"), "desk_guardrails_detections_total"),
       ("a rule reads another name", {**text, rule: text[rule].replace("desk_agent_tokens_total", "desk_agent_token_total")}, "desk_agent_token_total")]
for what, t, name in own:
    if not any("reads %s," % name in p for p in check(t)[0]): bad.append("own test: %s, and it was not caught" % what)
if n < 10: bad.append("only %d metric names read: the rules or the dashboards were not found" % n)
for p in bad: print("FAIL " + p)
print("%s: %d metric names read, %d own tests" % ("NOT OK" if bad else "OK", n, len(own)))
sys.exit(1 if bad else 0)
PY
