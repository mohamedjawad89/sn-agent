#!/usr/bin/env node
/*
 * Click-through check of the concept demo in headless Chrome, with no dependency beyond Node 22+ and a Chrome or
 * Chromium binary. It opens index.html from disk (or a base URL), visits every route and every scene step on both
 * sides, clicks the player and a source badge, and fails on any console error, uncaught exception, request that is
 * not to the page's own origin, or screen whose content overflows sideways.
 *
 * Usage: node concept-demo/tools/walk.js [--base <url>] [--shots <dir>]
 *   CHROME=/path/to/chrome   when Chrome is not at the usual macOS or Linux path
 *   WALK_START_MS=15000      how long to wait for Chrome to start
 *
 * Exit status: 0 only when the walk ran and found no problem; 1 when it found problems; 2 when it could not run
 * (Chrome missing, failed to start, exited early, or nothing was checked).
 */
"use strict";
const { spawn } = require("child_process");
const fs = require("fs"), os = require("os"), path = require("path"), vm = require("vm");

const args = process.argv.slice(2);
const opt = n => { const i = args.indexOf(n); return i >= 0 ? args[i + 1] : null; };
const dir = path.resolve(__dirname, "..");
const base = opt("--base") || "file://" + path.join(dir, "index.html");
const shots = opt("--shots");
const chrome = process.env.CHROME || ["/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", "/usr/bin/google-chrome",
  "/usr/bin/chromium", "/usr/bin/chromium-browser"].find(p => fs.existsSync(p));
if (!chrome) { console.error("no Chrome found; set CHROME"); process.exit(2); }

// the routes come from the data, so a new step is walked without editing this file
const ctx = {}; ctx.window = ctx; vm.createContext(ctx);
for (const f of ["sources.js", "site.js", "scenes.js", "capabilities.js", "evidence.js", "views.js"]) vm.runInContext(fs.readFileSync(path.join(dir, "data", f), "utf8"), ctx);
const routes = ["#/", "#/scenes", "#/sources"];
ctx.CD.controls.forEach((_, i) => ["", "/tech", "/map", "/together", "/demo"].forEach(v => routes.push("#/c/" + (i + 1) + v)));
["", "/chain", "/stops", "/checks"].forEach(v => routes.push("#/evidence" + v));
ctx.CD.scenes.forEach((sc, i) => ["case", "built", "record"].concat(ctx.CD.sceneViews[sc.id].rule ? ["rule"] : []).forEach(v => routes.push("#/s/" + (i + 1) + "/" + v)));
ctx.CD.scenes.forEach((sc, i) => ["free", "secured"].forEach(side =>
  (sc.paths[side] || []).forEach((_, k) => routes.push("#/s/" + (i + 1) + "/" + side + "/" + (k + 1)))));
const legacy = ["#/s/4", "#/s/8/play", "#/night", "#/kill", "#/evidence/night", "#/evidence/kill", "#/c/8", "#/c/1/bogus", "#/nowhere", "#/s/1/bogus", "#/s/3/rule"];
const alias = { "#/controls": "What it adds", "#/chain": "One approval, followed back", "#/showcases": "", "#/s/2": "The case" };
const sizes = [[1600, 900], [1280, 720], [390, 844]];

const profile = fs.mkdtempSync(path.join(os.tmpdir(), "cd-walk-"));
const proc = spawn(chrome, ["--headless=new", "--remote-debugging-port=0", "--user-data-dir=" + profile, "--no-first-run",
  "--no-default-browser-check", "--disable-extensions", "--allow-file-access-from-files", "about:blank"], { stdio: ["ignore", "ignore", "pipe"] });
let exited = false, spawnError = null;
const exitWaiters = [];
proc.on("error", e => { spawnError = e; exited = true; exitWaiters.splice(0).forEach(f => f()); });
proc.on("exit", () => { exited = true; exitWaiters.splice(0).forEach(f => f()); });
const startMs = Number(process.env.WALK_START_MS) || 15000;
process.exitCode = 2;   // until finish() records a real result: an unexpected end never reads as a pass

let ws, seq = 0;
const pending = new Map(), problems = [], requests = [];
let checks = 0;
proc.on("exit", () => pending.forEach(p => p.rej(new Error("Chrome exited during the walk"))));
function send(method, params, sessionId) {
  const id = ++seq;
  ws.send(JSON.stringify({ id, method, params: params || {}, sessionId }));
  return new Promise((res, rej) => pending.set(id, { res, rej }));
}
const sleep = ms => new Promise(r => setTimeout(r, ms));

async function main() {
  const wsUrl = await new Promise((res, rej) => {
    let buf = "";
    const timer = setTimeout(() => rej(new Error("Chrome did not start within " + startMs + " ms")), startMs);
    const gone = () => { clearTimeout(timer); rej(new Error(spawnError ? "Chrome could not be started: " + spawnError.message
      : "Chrome exited before it started (exit " + proc.exitCode + (proc.signalCode ? ", signal " + proc.signalCode : "") + ")")); };
    if (exited) return gone();
    exitWaiters.push(gone);
    if (proc.stderr) proc.stderr.on("data", d => { buf += d; const m = /DevTools listening on (ws:\/\/\S+)/.exec(buf); if (m) { clearTimeout(timer); res(m[1]); } });
  });
  ws = new WebSocket(wsUrl);
  await new Promise((res, rej) => { ws.addEventListener("open", res); ws.addEventListener("error", () => rej(new Error("could not connect to Chrome"))); });
  let sid = null;
  ws.addEventListener("message", ev => {
    const m = JSON.parse(ev.data);
    if (m.id && pending.has(m.id)) { const p = pending.get(m.id); pending.delete(m.id); m.error ? p.rej(new Error(m.error.message)) : p.res(m.result); return; }
    if (m.method === "Runtime.consoleAPICalled" && (m.params.type === "error" || m.params.type === "warning" || m.params.type === "assert"))
      problems.push("console " + m.params.type + ": " + m.params.args.map(a => a.value || a.description).join(" "));
    if (m.method === "Runtime.exceptionThrown") problems.push("exception: " + (m.params.exceptionDetails.exception || {}).description);
    if (m.method === "Log.entryAdded" && m.params.entry.level === "error") problems.push("log: " + m.params.entry.text + " " + (m.params.entry.url || ""));
    if (m.method === "Network.requestWillBeSent") requests.push(m.params.request.url);
  });
  const { targetId } = await send("Target.createTarget", { url: "about:blank" });
  ({ sessionId: sid } = await send("Target.attachToTarget", { targetId, flatten: true }));
  for (const d of ["Runtime.enable", "Log.enable", "Network.enable", "Page.enable"]) await send(d, {}, sid);
  const evalJs = async expr => {
    const e = await send("Runtime.evaluate", { expression: expr, returnByValue: true }, sid);
    if (e.exceptionDetails) problems.push("walk step failed: " + (e.exceptionDetails.exception || {}).description + " in " + expr.slice(0, 120));
    return e.result.value;
  };
  const origin = base.startsWith("file:") ? "file:" : new URL(base).origin;

  const runs = sizes.map(([w, h]) => [w, h, "dark"]).concat([[1600, 900, "light"], [390, 844, "light"]]);
  for (const [w, h, scheme] of runs) {
    await send("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: scheme }] }, sid);
    await send("Emulation.setDeviceMetricsOverride", { width: w, height: h, deviceScaleFactor: 1, mobile: w < 600 }, sid);
    await send("Page.navigate", { url: "about:blank" }, sid); await sleep(100);   // a fresh load per size, as a person opening it
    await send("Page.navigate", { url: base + "#/" }, sid);
    await sleep(500);
    for (const r of routes.concat(legacy)) {
      await evalJs("location.hash = " + JSON.stringify(r));
      await sleep(60);
      const v = await evalJs(`(function(){var a=document.getElementById('app'),h=a.querySelector('h1');
        var over=document.documentElement.classList.contains('narrow')&&document.documentElement.scrollWidth>window.innerWidth+1;
        var miss=a.querySelectorAll('.badge.missing').length;
        var off=[].slice.call(document.querySelectorAll('a[href]')).map(function(l){return new URL(l.getAttribute('href'),location.href).href;})
          .filter(function(u){return u.indexOf(location.href.split('#')[0])!==0&&u.indexOf(location.origin==='null'?'file:':location.origin)!==0;});
        var cut=document.documentElement.classList.contains('fit')?[].slice.call(a.querySelectorAll('h1,.pg,.btn,.tab,.cpill,.card,.board,.callout,.tcard,.claim-item')).filter(function(e){return e.getBoundingClientRect().right>window.innerWidth+1;}).length:0;
        return {cut:cut,h1:h?h.textContent:'',over:over,miss:miss,len:a.textContent.length,off:off,repo:(document.querySelector('#top-links #repo-link[target=_blank][rel=noopener]')||{}).textContent==='The source code'};})()`);
      checks++;
      // the only link out is the source code address, once, in the top bar
      if (v.off.join() !== ctx.CD.site.repoOnline || !v.repo) problems.push(w + "x" + h + " " + r + ": links off the page's origin: " + (v.off.join(", ") || "none, the source code link is missing"));
      checks++;
      if (!v.h1) problems.push(w + "x" + h + scheme + " " + r + ": no heading");
      if (v.over) problems.push(w + "x" + h + " " + r + ": sideways overflow");
      if (v.cut) problems.push(w + "x" + h + " " + r + ": content wider than the window: " + v.cut);
      if (v.miss) problems.push(w + "x" + h + " " + r + ": " + v.miss + " missing claim badges");
      if (legacy.includes(r) && !/retired|Nothing here/.test(v.h1)) problems.push(r + ": legacy address shows " + v.h1);
      if (shots && (w === 1600 && scheme === "dark" ? (r.endsWith("/1") || r === "#/s/1/secured/2" || !r.startsWith("#/s/")) : /^#\/(s\/2\/secured\/4|evidence\/chain|c\/3|)$/.test(r))) await shot(w, h, scheme + "-" + r);
    }
    for (const [r, tab] of Object.entries(alias)) {   // short names still open their screen
      await evalJs("location.hash = " + JSON.stringify(r)); await sleep(60);
      const got = await evalJs("(document.querySelector('.tab.is-on')||{textContent:''}).textContent + '|' + document.querySelector('h1').textContent");
      checks++; if (!got.startsWith(tab + "|") || /retired|Nothing here/.test(got)) problems.push(r + " opens " + got);
    }
    // every image and the three fonts load from the folder
    await evalJs("location.hash = '#/c/1/tech'"); await sleep(120);
    const media = await evalJs("JSON.stringify([[].slice.call(document.images).filter(function(i){return !i.complete||!i.naturalWidth;}).length, ['Display','Text','Mono'].map(function(f){return document.fonts.check('500 16px \"Red Hat '+f+'\"');})])");
    checks++; if (media !== "[0,[true,true,true]]") problems.push(w + "x" + h + " images or fonts did not load: " + media);
    // keyboard focus: Tab reaches the menu, the tabs, the labels and the player, each one visible
    await evalJs("location.hash = '#/s/2/secured/4'"); await sleep(60);
    await evalJs("document.activeElement && document.activeElement.blur(); document.body.focus()");
    const seen = new Set(); let hidden = 0;
    for (let i = 0; i < 45; i++) {
      await send("Input.dispatchKeyEvent", { type: "keyDown", key: "Tab", code: "Tab", windowsVirtualKeyCode: 9 }, sid);
      await send("Input.dispatchKeyEvent", { type: "keyUp", key: "Tab", code: "Tab", windowsVirtualKeyCode: 9 }, sid);
      const f = await evalJs(`(function(){var e=document.activeElement;if(!e||e===document.body)return null;var r=e.getBoundingClientRect();
        return {t:(e.className||e.tagName)+'',v:r.width>0&&r.height>0,
        ring:getComputedStyle(e).outlineStyle!=='none'};})()`);
      if (!f) continue;
      seen.add(f.t.split(' ')[0]); if (!f.v || !f.ring) hidden++;
    }
    checks++;
    if (hidden) problems.push(w + "x" + h + " " + scheme + ": " + hidden + " focused elements without a visible focus ring");
    checks++;
    for (const want of ["nav-item", "tab", "seg-b", "btn", "badge"]) if (![...seen].some(t => t.startsWith(want))) problems.push(w + "x" + h + " " + scheme + ": Tab never reached ." + want);
    // the player, keyboard and drawer on scene B secured
    await evalJs("location.hash = '#/s/2/secured/1'"); await sleep(60);
    const steps = [];
    for (const k of ["ArrowRight", "ArrowRight", "ArrowLeft", "r", "s"]) {
      await send("Input.dispatchKeyEvent", { type: "keyDown", key: k, code: k.length > 1 ? k : "Key" + k.toUpperCase() }, sid);
      await send("Input.dispatchKeyEvent", { type: "keyUp", key: k }, sid);
      await sleep(60); steps.push(await evalJs("location.hash"));
    }
    checks++;
    const want = ["#/s/2/secured/2", "#/s/2/secured/3", "#/s/2/secured/2", "#/s/2/secured", "#/s/2/free"];
    if (JSON.stringify(steps) !== JSON.stringify(want)) problems.push(w + "x" + h + " keys gave " + steps.join(" "));
    await evalJs("location.hash = '#/s/2/secured/4'"); await sleep(60);
    const drawer = await evalJs(`(function(){document.querySelector('[data-sources=inset]').click();var d=document.getElementById('drawer');
      var n=d.hidden?0:d.querySelectorAll('.claim-item').length;document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape'}));return [n,d.hidden];})()`);
    checks++;
    if (!(drawer[0] > 0 && drawer[1] === true)) problems.push(w + "x" + h + " inset sources drawer: " + JSON.stringify(drawer));
    if (shots && scheme === "dark") { await evalJs("document.querySelector('[data-sources=inset]').click()"); await sleep(60); await shot(w, h, "dark-#/s/2/secured/4-drawer"); await evalJs("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape'}))"); }
    const play = await evalJs(`(function(){location.hash='#/s/1/free/1';return 0;})()`); void play; await sleep(60);
    await evalJs("document.querySelector('[data-act=auto]').click()");
    let afterPlay = "";
    for (let t = 0; t < 40 && !/\/2 /.test(afterPlay); t++) { await sleep(200); afterPlay = await evalJs("location.hash + ' ' + document.querySelector('[data-act=auto]').textContent"); }
    await evalJs("document.querySelector('[data-act=auto]').click()");
    checks++;
    if (afterPlay !== "#/s/1/free/2 Pause") problems.push(w + "x" + h + " play gave " + afterPlay);
    await evalJs("location.hash='#/sources'"); await sleep(60);
    const filt = await evalJs("document.querySelector('[data-src=unverified]').click(); document.querySelectorAll('.claim-item').length");
    checks++;
    if (filt !== ctx.CD.claims.filter(c => c.status === "unverified").length) problems.push(w + "x" + h + " filter shows " + filt);
    // the flows of a control, the diagram flip, the chain and Try the rule
    const flow = await evalJs(`(function(){location.hash='#/c/3/together';return 0;})()`); void flow; await sleep(60);
    const flowN = await evalJs("document.querySelector('[data-tstep=\"2\"]').dispatchEvent(new MouseEvent('click',{bubbles:true})); document.querySelector('.sq-step-n').textContent + document.querySelectorAll('.sq-cap .badge').length");
    checks++; if (!/^Step 3 of 6[1-9]/.test(flowN)) problems.push(w + "x" + h + " flow step shows " + flowN);
    await evalJs("location.hash='#/'"); await sleep(60);
    const flip = await evalJs("document.querySelector('[data-flip]').click(); var a = !!document.getElementById('pmap'); document.querySelector('[data-flip]').click(); a && !!document.getElementById('ring')");
    checks++; if (flip !== true) problems.push(w + "x" + h + " the overview diagram does not flip");
    await evalJs("location.hash='#/evidence/chain'"); await sleep(60);
    const link = await evalJs("document.querySelector('[data-link=write]').click(); document.querySelector('.chain-detail').textContent");
    checks++; if (!/not atomic/.test(link)) problems.push(w + "x" + h + " the chain does not show the gap of a link");
    await evalJs("location.hash='#/s/2/rule'"); await sleep(60);
    const pick = (k, v) => evalJs(`document.querySelector('[data-rule=${k}][data-val=${v}]').click(); document.querySelector('.verdict').textContent`);
    const rule = [await pick("tool", "approve_change"), await pick("who", "omar"), await pick("via", "direct"), await pick("via", "assistant"), await pick("who", "lena")];
    checks++; if (!/403.*lena may not call approve_change/.test(rule[0]) || !/^Allowed/.test(rule[1]) || !/403.*approved agent/.test(rule[2]) || !/^Allowed/.test(rule[3]) || !/403/.test(rule[4])) problems.push(w + "x" + h + " Try the rule gave " + rule.join(" | "));
  }
  await evalJs("location.hash = '#/s/1/free/1'"); await sleep(60);
  const guide = await evalJs("[].slice.call(document.querySelectorAll('.sh-caps a[target=_blank]')).map(function(a){return a.textContent+' '+a.href;}).join(' | ') || (document.querySelector('.sh-guide')||{}).textContent");
  console.log("scene A guide link: " + guide);
  const foreign = requests.filter(u => !(u.startsWith(origin) || u.startsWith("data:") || u === "about:blank"));
  checks++;
  if (foreign.length) problems.push("requests outside the page: " + [...new Set(foreign)].join(", "));
  console.log("walked " + (routes.length + legacy.length) + " addresses x " + runs.length + " size and colour runs, " + checks + " checks, "
    + requests.length + " requests (all " + origin + "), " + problems.length + " problems");
  problems.forEach(p => console.log("PROBLEM " + p));
  if (!checks) { console.error("WALK DID NOT RUN: nothing was checked"); return 2; }
  return problems.length ? 1 : 0;

  async function shot(w, h, r) {
    fs.mkdirSync(shots, { recursive: true });
    const { data } = await send("Page.captureScreenshot", { format: "png" }, sid);
    fs.writeFileSync(path.join(shots, w + "x" + h + "-" + r.replace(/[^a-z0-9]+/gi, "_").replace(/^_|_$/g, "") + ".png"), Buffer.from(data, "base64"));
  }
}
// The exit code is set first, so no later event (or its absence) can turn a failure into a pass.
function finish(code) {
  process.exitCode = code;
  const done = () => { try { fs.rmSync(profile, { recursive: true, force: true }); } catch (e) { /* Chrome may still hold files */ } process.exit(code); };
  if (exited || proc.exitCode !== null || proc.signalCode !== null) return done();
  exitWaiters.push(done);
  setTimeout(done, 5000).unref();
  try { proc.kill(); } catch (e) { done(); }
}
main().then(finish, e => { problems.forEach(p => console.error("PROBLEM " + p)); console.error("WALK DID NOT RUN: " + (e && e.message || e)); finish(2); });
