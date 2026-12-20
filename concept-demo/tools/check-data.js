#!/usr/bin/env node
/*
 * Checks the concept demo's data offline: every claim id a scene, control or chain step uses exists; every claim has
 * a known status; every cited repository path exists and its line range is inside the file; claims "run" say how.
 * Usage: node concept-demo/tools/check-data.js   (from the repository root or anywhere)
 */
"use strict";
const fs = require("fs"), path = require("path"), vm = require("vm");
const root = path.resolve(__dirname, "..", "..");
const dir = path.resolve(__dirname, "..");
const ctx = {}; ctx.window = ctx; vm.createContext(ctx);
const files = fs.readdirSync(path.join(dir, "data")).filter(f => f.endsWith(".js")).sort((a, b) => (a === "sources.js" ? -1 : b === "sources.js" ? 1 : a.localeCompare(b)));
for (const f of files.filter(f => /^var CD = window.CD/m.test(fs.readFileSync(path.join(dir, "data", f), "utf8")))) vm.runInContext(fs.readFileSync(path.join(dir, "data", f), "utf8"), ctx, { filename: f });
const CD = ctx.CD;
let errors = 0, checks = 0;
const fail = m => { errors++; console.error("FAIL " + m); };
const ok = () => { checks++; };

const ids = new Set();
for (const c of CD.claims) {
  ok(); if (ids.has(c.id)) fail("duplicate claim " + c.id); ids.add(c.id);
  ok(); if (!CD.statusLabel[c.status]) fail(c.id + ": unknown status " + c.status);
  ok(); if (!c.text || c.text.length < 10) fail(c.id + ": no text");
  if (c.status === "run") { ok(); if (!c.how) fail(c.id + ": a run claim must say who ran it and how"); }
  if (c.status === "code") { ok(); if (!c.src || !c.src.length) fail(c.id + ": a code claim needs a source"); }
  for (const s of c.src || []) {
    const p = path.join(root, s.path);
    ok(); if (!fs.existsSync(p)) { fail(c.id + ": missing path " + s.path); continue; }
    if (s.lines && fs.statSync(p).isFile()) {
      const n = fs.readFileSync(p, "utf8").split("\n").length;
      for (const m of String(s.lines).matchAll(/\d+/g)) { ok(); if (+m[0] > n) fail(c.id + ": line " + m[0] + " beyond " + s.path + " (" + n + ")"); }
    }
  }
  if (c.guide) { ok(); if (!fs.existsSync(path.join(root, c.guide))) fail(c.id + ": missing guide page " + c.guide); }
}
const used = new Set();
function use(where, list) { for (const id of list || []) { used.add(id); ok(); if (!ids.has(id)) fail(where + ": unknown claim " + id); } }
if (CD.overview) use("overview", CD.overview.claims);
for (const k of Object.keys(CD.sides || {})) use("side " + k, CD.sides[k].claims);
for (const sc of CD.scenes || []) {
  use("scene " + sc.id, sc.claims);
  for (const side of ["free", "secured"]) {
    ok(); if (!sc.paths[side] || !sc.paths[side].length) fail("scene " + sc.id + ": no " + side + " steps");
    (sc.paths[side] || []).forEach((st, i) => {
      const w = "scene " + sc.id + " " + side + " step " + (i + 1);
      ok(); if (!st.claims || !st.claims.length) fail(w + ": no claims");
      use(w, st.claims); if (st.inset) use(w + " inset", st.inset.claims);
      for (const h of st.hops || []) { ok(); if (h !== "x" && h !== "?" && !CD.actors[h]) fail(w + ": unknown actor " + h); }
      // a typed prompt must be the guide's text, word for word; a click is described, not quoted
      if (!/^Click /.test(st.say)) {
        const page = { a: "03-scene-a.adoc", b: "04-scene-b.adoc", c: "05-scene-c.adoc" }[sc.id];
        const g = fs.readFileSync(path.join(root, "showroom/content/modules/ROOT/pages", page), "utf8");
        ok(); if (!g.includes(st.say)) fail(w + ": prompt is not in " + page + ": " + st.say);
      }
      ok(); if (!CD.sides[side].actors.includes(st.who)) fail(w + ": " + st.who + " is not on the " + side + " side");
    });
  }
}
for (const c of CD.controls || []) use("control " + c.id, c.claims);
for (const e of CD.chain || []) { use("chain " + e.id, e.claims); use("chain " + e.id + " join", e.joinClaims); }
// until the controls and the chain exist (later work), an unused claim is only listed
const complete = !!(CD.controls && CD.chain);
for (const id of ids) { if (!used.has(id)) { if (complete) { ok(); fail("claim " + id + " is used nowhere"); } else console.log("not yet used: " + id); } }
// the folder works offline: every file index.html loads exists, parses, and nothing names a remote address
const html = fs.readFileSync(path.join(dir, "index.html"), "utf8");
for (const m of html.matchAll(/(?:src|href)="([^"#][^"]*)"/g)) {
  if (m[1].startsWith("data:")) continue;
  ok(); if (/^[a-z]+:/i.test(m[1]) || m[1].startsWith("//")) { fail("index.html loads a remote address: " + m[1]); continue; }
  ok(); if (!fs.existsSync(path.join(dir, m[1]))) fail("index.html loads a missing file: " + m[1]);
  if (m[1].endsWith(".js")) { ok(); try { new vm.Script(fs.readFileSync(path.join(dir, m[1]), "utf8"), { filename: m[1] }); } catch (e) { fail(m[1] + ": " + e.message); } }
}
for (const f of ["index.html", "app.js", "styles.css"].concat(fs.readdirSync(path.join(dir, "data")).filter(f => f.endsWith(".js")).map(f => "data/" + f))) {
  ok(); const t = fs.readFileSync(path.join(dir, f), "utf8");
  const u = /\b(?:https?:)?\/\/[a-z0-9.-]+\.[a-z]{2,}/i.exec(t.replace(/\/\*[\s\S]*?\*\//g, ""));
  if (u) fail(f + " names a remote address: " + u[0]);
  ok(); if (/@import|url\(\s*['"]?https?:|fetch\(|XMLHttpRequest|navigator\.sendBeacon|new WebSocket/.test(t)) fail(f + " can make a request");
}
console.log((errors ? "FAILED" : "OK") + ": " + checks + " checks, " + errors + " failures, " + CD.claims.length + " claims");
process.exit(errors ? 1 : 0);
