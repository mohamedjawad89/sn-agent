#!/usr/bin/env node
/*
 * Regression check for walk.js: a walk that could not run must exit non-zero and say so. It points CHROME at fake
 * programs that exit at once, never start, or do not exist, and requires exit status 2 and "WALK DID NOT RUN".
 * Needs Node only (no Chrome). Usage: node concept-demo/tools/test-walk-fail.js
 */
"use strict";
const { spawnSync } = require("child_process");
const fs = require("fs"), os = require("os"), path = require("path");

const walk = path.join(__dirname, "walk.js");
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "cd-walk-test-"));
const stub = (name, body) => { const f = path.join(tmp, name); fs.writeFileSync(f, "#!/bin/sh\n" + body + "\n"); fs.chmodSync(f, 0o755); return f; };
const cases = [
  ["exits at once", stub("exits", "exit 0")],
  ["exits with an error", stub("fails", "echo broken >&2; exit 3")],
  ["never starts", stub("silent", "sleep 30")],
  ["does not exist", path.join(tmp, "missing-chrome")]
];
let failed = 0;
for (const [what, chrome] of cases) {
  const t0 = Date.now();
  const r = spawnSync(process.execPath, [walk], { env: { ...process.env, CHROME: chrome, WALK_START_MS: "1500" }, encoding: "utf8", timeout: 20000 });
  const out = (r.stdout || "") + (r.stderr || "");
  const ok = r.status === 2 && /WALK DID NOT RUN/.test(out);
  if (!ok) failed++;
  console.log((ok ? "ok   " : "FAIL ") + "Chrome " + what + ": exit " + r.status + (r.signal ? " signal " + r.signal : "") + " in " + (Date.now() - t0) + " ms");
  if (!ok) console.log(out.trim().split("\n").map(l => "     " + l).join("\n"));
}
fs.rmSync(tmp, { recursive: true, force: true });
console.log(failed ? failed + " of " + cases.length + " failed" : "OK: " + cases.length + " of " + cases.length);
process.exit(failed ? 1 : 0);
