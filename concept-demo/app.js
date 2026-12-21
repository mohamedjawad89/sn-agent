/* Concept demo. Plain JavaScript, no build step: open index.html in a browser.
   Content lives in data/*.js. This file only draws it, and makes no request: links are followed only by a click. */
(function () {
  'use strict';
  var CD = window.CD || {};
  var app = document.getElementById('app');
  var nav = document.getElementById('rail');
  var drawer = document.getElementById('drawer');
  var reduceMotion = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  var STEP_MS = 4200;

  /* the reviewed controls, in their order, joined with what the views need (icon, short line, map, flow) */
  var CONTROLS = CD.controls.map(function (c, i) {
    var v = CD.controlViews[c.id];
    return { n: i + 1, id: c.id, name: c.title, brief: v.brief || c.title, what: c.what, limit: c.limit, claims: c.claims, icon: v.icon, short: v.short, map: v.map, tech: v.tech, flow: v.flow };
  });

  var state = { route: 'home', cap: 1, scene: 0, view: 'case', side: 'free', step: 0, part: '',
                rule: { who: 'lena', via: 'assistant', tool: '' }, filter: 0, src: 'all', capView: 'why', evView: 'records', tstep: -1, link: 'decision', playing: false, flip: false };
  var timer = null, raf = null;

  var VIEWS = [['case', 'The case'], ['play', 'Play it'], ['built', 'How it is built'], ['rule', 'Try the rule'], ['record', 'The record']];
  var CAPVIEWS = [['why', '', 'What it adds'], ['tech', '/tech', 'Red Hat technology'], ['map', '/map', 'Where it sits'], ['together', '/together', 'How it works together'], ['demo', '/demo', 'In our demo']];
  var EVVIEWS = [['records', '', 'What is recorded'], ['chain', '/chain', 'One approval, followed back'], ['stops', '/stops', 'What was stopped'], ['checks', '/checks', 'The checks, in order']];

  function esc(s) { return String(s == null ? '' : s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;'); }
  function cap(n) { return CONTROLS.filter(function (c) { return c.n === n; })[0]; }
  function capById(id) { return CONTROLS.filter(function (c) { return c.id === id; })[0]; }
  function scenes() { return CD.scenes || []; }
  function sceneV(i) { return CD.sceneViews[scenes()[i].id]; }
  function letter(i) { return String.fromCharCode(65 + i); }
  function scenesOf(c) { return scenes().map(function (_, i) { return i; }).filter(function (i) { return sceneV(i).parts.some(function (p) { return p.control === c.id; }); }); }
  function viewsOf(i) { return VIEWS.filter(function (v) { return v[0] !== 'rule' || sceneV(i).rule; }); }

  /* ------------------------------------------------------------------ claims: every outcome carries its label */
  function claim(id) { return (CD.claim && CD.claim[id]) || null; }
  function label(status) { return (CD.statusLabel && CD.statusLabel[status]) || 'Unknown'; }
  function badge(id) { return pills([id]); }
  /* one pill per label, with the number of claims behind it when there are several; it opens their sources */
  function pills(ids) {
    var out = '', by = { unverified: [], run: [], code: [] };
    (ids || []).forEach(function (id) { var c = claim(id); if (!c) out += '<span class="badge missing">missing claim ' + esc(id) + '</span>'; else if (by[c.status].indexOf(id) < 0) by[c.status].push(id); });
    ['code', 'run', 'unverified'].forEach(function (s) { var l = by[s]; if (l.length) out += (out ? ' ' : '') + '<button type="button" class="badge ' + s + '" data-claim="' + esc(l.join(' ')) + '" title="' + esc(l.length > 1 ? l.length + ' claims: open their sources' : claim(l[0]).text) + '">' + esc(label(s)) + (l.length > 1 ? ' \u00b7 ' + l.length : '') + '</button>'; });
    return out;
  }
  function badges(ids, extra) { return '<div class="badges">' + pills(ids) + (extra || '') + '</div>'; }
  function tagOf(status) { return '<span class="badge ' + status + '">' + esc(label(status)) + '</span>'; }
  /* the weakest claim decides what an outcome may say: one unverified claim makes it unverified */
  function weakest(ids) {
    var rank = { code: 2, run: 1, unverified: 0 }, w = 'code';
    (ids || []).forEach(function (id) { var c = claim(id); if (c && rank[c.status] < rank[w]) w = c.status; });
    return w;
  }

  /* ------------------------------------------------------------------ fit: each screen is laid out on a canvas of at least
     1600 x 900 (wider or taller when the window is) and scaled to the window, like a slide */
  var stage = document.getElementById('stage'), root = document.documentElement;
  /* the hands-on guide. Served by a cluster's Showroom (/antora/concept-demo/), it is the Showroom itself, at its start.
     On Pages it is the static guide next to this page, at the scene's page. From disk it is only named */
  var SHOWROOM = /\/antora\/concept-demo\//.test(location.pathname) ? location.pathname.replace(/antora\/concept-demo\/.*$/, '') : null;
  var HOSTED = location.protocol !== 'file:' && /\/concept-demo\//.test(location.pathname);
  function guide(page) { return SHOWROOM || '../modules/' + (page || 'index.html'); }
  function fit() {
    var w = window.innerWidth, h = window.innerHeight;
    root.classList.toggle('narrow', w < 900); root.classList.toggle('fit', w >= 900);
    if (w < 900) { stage.style.zoom = stage.style.width = stage.style.height = ''; return; }   // a phone: the screens stack and the page scrolls
    var s = Math.min(w / 1600, h / 900);
    stage.style.zoom = s; stage.style.width = (w / s) + 'px'; stage.style.height = (h / s) + 'px';
  }
  window.addEventListener('resize', fit);   // fill() follows, registered below

  /* ------------------------------------------------------------------ routing: one screen per address, in one order */
  function viewOf(list, v) { return list.some(function (x) { return x[0] === v; }) ? v : null; }
  function suffixOf(list, v) { return list.filter(function (x) { return x[0] === v; })[0][1]; }
  function here() {
    var r = state.route;
    return r === 'cap' ? '#/c/' + state.cap + suffixOf(CAPVIEWS, state.capView) : r === 'evidence' ? '#/evidence' + suffixOf(EVVIEWS, state.evView)
      : r === 'scenes' ? '#/scenes' : r === 'scene' ? '#/s/' + (state.scene + 1) + '/' + state.view : r === 'sources' ? '#/sources' : r === 'home' ? '#/' : '';
  }
  var ORDER = null;
  function order() {   // the menu order: overview, the controls, the scenes, the evidence, the sources. The pager and the keys walk this list
    if (ORDER) return ORDER;
    var o = [['#/', 'Overview']];
    CONTROLS.forEach(function (c) { CAPVIEWS.forEach(function (v) { o.push(['#/c/' + c.n + v[1], c.name + ': ' + v[2]]); }); });
    o.push(['#/scenes', 'Demo scenes']);
    scenes().forEach(function (s, i) { viewsOf(i).forEach(function (v) { o.push(['#/s/' + (i + 1) + '/' + v[0], 'Scene ' + letter(i) + ': ' + v[1]]); }); });
    EVVIEWS.forEach(function (v) { o.push(['#/evidence' + v[1], 'Evidence: ' + v[2]]); });
    o.push(['#/sources', 'Sources']);
    return (ORDER = o);
  }
  function pos(h) { var o = order(); for (var i = 0; i < o.length; i++) if (o[i][0] === h) return i; return -1; }
  function go(dir) { var t = order()[pos(here()) + (dir === 'fwd' ? 1 : -1)]; if (t) location.hash = t[0]; }

  /* a step has an address of its own: #/s/2/secured/4 is scene B, secured, step 4 */
  function steps() { var sc = scenes()[state.scene]; return (sc && sc.paths[state.side]) || []; }
  function stepHash(i, side, k) { return '#/s/' + (i + 1) + '/' + side + (k ? '/' + (k + 1) : ''); }
  /* addresses of the earlier showcase version that have no counterpart, and short names for screens */
  var RETIRED = /^(s\/[4-9]\d*|s\/\d{2,}|evidence\/(night|kill)|night|kill)(\/.*)?$/;
  var ALIAS = { controls: 'c/1', chain: 'evidence/chain', showcases: 'scenes' };

  function readHash() {
    var h = (location.hash || '').replace(/^#\/?/, '').replace(/\/+$/, ''), from = pos(here()), was = here(), x;
    h = ALIAS[h] || h;
    stopPlay(); closeDrawer();
    if (h === '') state.route = 'home';
    else if ((x = /^c\/(\d+)(?:\/([a-z]+))?$/.exec(h)) && cap(+x[1]) && viewOf(CAPVIEWS, x[2] || 'why')) { state.route = 'cap'; state.cap = +x[1]; state.capView = x[2] || 'why'; state.tstep = -1; }
    else if ((x = /^evidence(?:\/([a-z]+))?$/.exec(h)) && viewOf(EVVIEWS, x[1] || 'records')) { state.route = 'evidence'; state.evView = x[1] || 'records'; }
    else if (h === 'scenes' || h === 'sources') state.route = h;
    else if ((x = /^s\/([1-9])(?:\/([a-z]+))?(?:\/(\d+))?$/.exec(h)) && +x[1] <= scenes().length && (/^(free|secured)$/.test(x[2]) || (!x[3] && viewOf(viewsOf(+x[1] - 1), x[2] || 'case')))) {
      var i = +x[1] - 1;
      if (state.scene !== i || !state.part) { state.scene = i; state.step = 0; state.side = 'free'; state.part = sceneV(i).parts[0].control; state.rule.tool = (sceneV(i).rule || [''])[1] || ''; }
      state.route = 'scene';
      if (/^(free|secured)$/.test(x[2])) { state.view = 'play'; state.side = x[2]; state.step = Math.max(0, Math.min(steps().length - 1, x[3] ? +x[3] - 1 : 0)); }
      else state.view = x[2] || 'case';
    }
    else state.route = RETIRED.test(h) ? 'retired' : 'missing';
    var to = pos(here());
    render(was && was === here() ? null : from < 0 || to < 0 ? 'fade' : to > from ? 'fwd' : 'back');
    window.scrollTo(0, 0);
  }

  function drawNav() {
    var items = [['home', '#/', 'Overview'], ['cap', '#/c/' + state.cap, 'Controls'], ['scenes', '#/scenes', 'Demo scenes'], ['evidence', '#/evidence', 'Evidence']];
    nav.innerHTML = items.map(function (i) {
      var on = i[0] === 'scenes' ? state.route === 'scene' || state.route === 'scenes' : state.route === i[0];
      return '<a class="nav-item' + (on ? ' is-on' : '') + '" href="' + i[1] + '"' + (on ? ' aria-current="page"' : '') + '>' + i[2] + '</a>';
    }).join('');
    document.getElementById('top-links').innerHTML = (HOSTED ? '<a href="' + esc(guide()) + '" target="_blank" rel="noopener">The hands-on guide</a>' : '') +
      '<a class="no-arrow" href="#/sources"' + (state.route === 'sources' ? ' aria-current="page"' : '') + '>The sources</a>' +
      '<a id="repo-link" href="' + esc(CD.site.repoOnline) + '" target="_blank" rel="noopener">The source code</a>';
  }

  /* ------------------------------------------------------------------ the frame of a screen: a compact head, the views, the pager */
  function pager() {
    var o = order(), i = pos(here()), p = o[i - 1], n = o[i + 1];
    return '<nav class="pager" aria-label="Screens">' +
      (p ? '<a class="pg pg-prev" href="' + p[0] + '" title="' + esc(p[1]) + '" aria-label="Previous: ' + esc(p[1]) + '">←</a>' : '') +
      (n ? '<a class="pg pg-next" href="' + n[0] + '"><i>Next</i>' + esc(n[1]) + ' →</a>' : '') + '</nav>';
  }
  function tabs(list, cur, base) {
    return '<nav class="tabs" aria-label="Views">' + list.map(function (v) { var on = v[0] === cur;
      return '<a class="tab' + (on ? ' is-on' : '') + '" href="' + base + v[1] + '"' + (on ? ' aria-current="page"' : '') + '>' + esc(v[2]) + '</a>'; }).join('') + '</nav>';
  }
  function shead(o) {
    return '<header class="sh">' + (o.icon ? '<span class="sh-ico">' + ico(o.icon, 34) + '</span>' : '') +
        '<div class="sh-t"><p class="sh-crumb">' + o.crumb + '</p><h1>' + esc(o.title) + '</h1>' + (o.sub ? '<p class="sh-sub">' + esc(o.sub) + (o.claims ? ' ' + pills(o.claims) : '') + '</p>' : '') + '</div>' +
        (o.side ? '<div class="sh-side">' + o.side + '</div>' : '') + '</header>' +
      '<div class="sh-bar">' + (o.nav || '<span></span>') + pager() + '</div>';
  }
  /* the icon of a technology card: OpenShift, or the hat */
  function prodIcon(by) { return /OpenShift/.test(by) ? 'img/logo-openshift-icon.svg' : 'img/redhat-hat.svg'; }

  /* ------------------------------------------------------------------ icons: simple line drawings, 24 by 24 */
  var ICON = {
    shield: '<path d="M12 3l7 3v5c0 4.5-3 8-7 10-4-2-7-5.5-7-10V6z"/><path d="M9 11.5l2.2 2.2 3.8-4.2"/>',
    id: '<rect x="3" y="5.5" width="18" height="13" rx="2.2"/><circle cx="9" cy="10.8" r="2"/><path d="M5.8 15.6c.7-2 5.7-2 6.4 0M15 10h3.2M15 13.5h3.2"/>',
    tool: '<path d="M15.5 3.5a5 5 0 0 0-4.6 6.9l-7.4 7.4a1.9 1.9 0 0 0 2.7 2.7l7.4-7.4a5 5 0 0 0 6.9-4.6l-3 3-3-1-1-3z"/>',
    filter: '<path d="M3.5 5h17l-6.5 7.5v5.5l-4 2v-7.500z"/>',
    key: '<circle cx="8" cy="15.5" r="4"/><path d="M11 12.5L20 3.500M17 6.500l3 3M14 9.500l2.200 2.200"/>',
    seal: '<circle cx="12" cy="12" r="9"/><path d="M7.800 12.300l3 3 5.400-6.200"/>',
    eye: '<path d="M2 12c3.200-6.500 16.800-6.500 20 0-3.200 6.500-16.800 6.500-20 0z"/><circle cx="12" cy="12" r="3.200"/>',
    trace: '<path d="M4 4v16M4 7h8M8 12h10M12 17h8"/>',
    chart: '<path d="M3 20h18M6 20v-8M11 20V6M16 20v-5M20 9l-2.500-3-2.500 3"/>',
    box: '<path d="M12 3l8 4.200v9.600L12 21l-8-4.200V7.200z"/><path d="M4 7.200l8 4.300 8-4.300M12 11.500V21"/>',
    agent: '<rect x="4" y="8" width="16" height="11.500" rx="3.200"/><path d="M12 8V5.200M1.800 12.500v3M22.200 12.500v3M9.500 16.200h5"/><circle cx="12" cy="3.800" r="1.400"/><circle class="dot" cx="9" cy="12.400" r="1.300"/><circle class="dot" cx="15" cy="12.400" r="1.300"/>'
  };
  function ico(name, size) { return '<svg class="ico" viewBox="0 0 24 24" width="' + size + '" height="' + size + '" aria-hidden="true">' + ICON[name] + '</svg>'; }
  function icoAt(name, cx, cy, size) { var s = size / 24; return '<g class="ico" transform="translate(' + (cx - size / 2) + ' ' + (cy - size / 2) + ') scale(' + s + ')">' + ICON[name] + '</g>'; }

  /* ------------------------------------------------------------------ the platform map (SVG) */
  var P = {
    people: { x: 10, y: 146, w: 150, h: 70, t: 'People', s: 'lena, omar', kind: 'person' },
    agent: { x: 206, y: 146, w: 170, h: 70, t: 'Desk assistant', s: 'in the desk portal', kind: 'app' },
    keycloak: { x: 450, y: 20, w: 210, h: 66, t: 'Keycloak', s: 'a token naming both', kind: 'control' },
    guard: { x: 450, y: 114, w: 166, h: 66, t: 'Guardrails', s: 'checks the message', kind: 'control' },
    aigw: { x: 640, y: 114, w: 204, h: 66, t: 'Model service', s: 'staff or contractor key', kind: 'control' },
    models: { x: 868, y: 114, w: 122, h: 66, t: 'Model', s: 'plans the calls', kind: 'app' },
    gateway: { x: 450, y: 208, w: 394, h: 74, t: 'MCP gateway', s: 'both names, the role per tool, ticket results', kind: 'control' },
    tools: { x: 868, y: 212, w: 122, h: 66, t: 'Tools', s: 'six servers', kind: 'app' },
    pipeline: { x: 10, y: 352, w: 380, h: 74, t: 'Release pipeline', s: 'build, sign, check again, set the digest', kind: 'control' },
    observe: { x: 450, y: 352, w: 540, h: 74, t: 'Trace and attribution', s: 'the trace, the work notes, the trace id on an answer', kind: 'control' }
  };
  var PE = [
    [[160, 181], [206, 181]],
    [[291, 146], [291, 53], [450, 53]],
    [[376, 168], [420, 168], [420, 147], [450, 147]],
    [[616, 147], [640, 147]], [[844, 147], [868, 147]],
    [[376, 196], [420, 196], [420, 245], [450, 245]],
    [[844, 245], [868, 245]],
    [[291, 352], [291, 216]]
  ];
  function pmap(hi) {
    hi = hi || [];
    function cls(id) { return hi.length ? (hi.indexOf(id) >= 0 ? ' is-lit' : ' is-quiet') : ''; }
    var nodes = Object.keys(P).map(function (id) {
      var n = P[id], tx = n.kind === 'person' ? n.x + 16 : n.x + 16;
      return '<g class="node node-' + (n.kind === 'person' ? 'app' : n.kind) + cls(id) + '" data-part="' + id + '">' +
        '<rect x="' + n.x + '" y="' + n.y + '" width="' + n.w + '" height="' + n.h + '" rx="10"/>' +
        '<text class="node-t" x="' + tx + '" y="' + (n.y + 30) + '">' + esc(n.t) + '</text>' +
        '<text class="node-s" x="' + tx + '" y="' + (n.y + 52) + '">' + esc(n.s) + '</text></g>';
    }).join('');
    var edges = PE.map(function (p) { return '<path class="edge" d="' + pathD(p) + '" marker-end="url(#arrow2)"/>'; }).join('');
    return '<div class="board pmap" id="pmap"><svg class="board-svg" viewBox="0 0 1000 446" role="img" aria-label="The platform around the desk assistant">' +
      '<defs><marker id="arrow2" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M0 0 L10 5 L0 10 z"/></marker></defs>' +
      '<g class="bound"><rect x="3" y="7" width="994" height="432" rx="16"/>' +
        '<text x="16" y="30">the secured side</text></g>' +
      '<g class="bound' + cls('boundary') + '" data-part="boundary"><rect x="856" y="200" width="138" height="90" rx="14"/><text x="858" y="308">network policy</text></g>' +
      edges + nodes + '</svg></div>';
  }
  function lightMap(parts, root) {
    var els = document.querySelectorAll((root || '#pmap') + ' [data-part]');
    Array.prototype.forEach.call(els, function (el) {
      var id = el.getAttribute('data-part');
      el.classList.toggle('is-lit', !!parts && parts.indexOf(id) >= 0);
      el.classList.toggle('is-quiet', !!parts && parts.indexOf(id) < 0);
    });
  }
  /* ------------------------------------------------------------------ one agent, the controls around it (SVG) */
  var RC = { x: 570, y: 298 };
  var RP = { 2: [570, 102, 'top'], 3: [800, 172, 'right'], 4: [866, 326, 'right'], 5: [720, 468, 'right'], 7: [420, 468, 'left'], 6: [274, 326, 'left'], 1: [340, 172, 'left'] };
  function wrap(s, max) {
    var out = [], line = '';
    s.split(' ').forEach(function (w) { if (line && (line + ' ' + w).length > max) { out.push(line); line = w; } else line = line ? line + ' ' + w : w; });
    if (line) out.push(line);
    return out;
  }
  /* the platform: the Red Hat OpenShift icon and wordmark, then Red Hat AI (img/), named by home.platform for screen readers.
     The Red Hat AI letters are kept no taller than the OpenShift ones. Reverse (white) versions on the dark board. */
  var PM = { icon: 44, word: 40, wordAR: 157.5 / 66.5, ai: 24, aiAR: 900 / 181 };
  function platformMark() {
    var y = 560, ww = PM.word * PM.wordAR, aw = PM.ai * PM.aiAR, gap = 40;
    var x0 = RC.x - (PM.icon + 10 + ww + gap + aw) / 2, xd = x0 + PM.icon + 10 + ww + gap / 2;
    return '<g class="pmark" role="img" aria-label="' + esc(CD.home.platform) + '">' +
      '<image href="img/logo-openshift-icon-reverse.svg" x="' + x0 + '" y="' + y + '" width="' + PM.icon + '" height="' + PM.icon + '"/>' +
      '<image href="img/openshift-wordmark-reverse.svg" x="' + (x0 + PM.icon + 10) + '" y="' + (y + (PM.icon - PM.word) / 2) + '" width="' + ww + '" height="' + PM.word + '"/>' +
      '<path class="pm-div" d="M' + xd + ' ' + (y + 4) + ' V' + (y + PM.icon - 4) + '"/>' +
      '<image href="img/logo-redhat-ai-reverse.png" x="' + (xd + gap / 2) + '" y="' + (y + (PM.icon - PM.ai) / 2) + '" width="' + aw + '" height="' + PM.ai + '"/></g>';
  }

  function ring() {
    var ag = CD.home.agent;
    var spokes = CONTROLS.map(function (c) { var p = RP[c.n];
      return '<path class="spoke" data-part="c' + c.n + '" d="M' + RC.x + ' ' + RC.y + ' L' + p[0] + ' ' + p[1] + '"/>'; }).join('');
    var nodes = CONTROLS.map(function (c) {
      var p = RP[c.n], side = p[2], x = p[0], y = p[1], label;
      if (side === 'top') label = '<text class="rn-t" x="' + x + '" y="' + (y - 74) + '" text-anchor="middle">' + esc(c.name) + '</text>' +
        '<text class="rn-s" x="' + x + '" y="' + (y - 51) + '" text-anchor="middle">' + esc(c.short) + '</text>';
      else { var tx = side === 'right' ? x + 52 : x - 52, anchor = side === 'right' ? 'start' : 'end';
        label = '<text class="rn-t" x="' + tx + '" y="' + (y - 8) + '" text-anchor="' + anchor + '">' + esc(c.name) + '</text>' +
          wrap(c.short, 25).map(function (l, i) { return '<text class="rn-s" x="' + tx + '" y="' + (y + 16 + i * 22) + '" text-anchor="' + anchor + '">' + esc(l) + '</text>'; }).join(''); }
      return '<a href="#/c/' + c.n + '" class="rnode" data-part="c' + c.n + '" data-cap="' + c.n + '" aria-label="' + esc(c.name + '. ' + c.short) + '">' +
        '<circle class="rn-b" cx="' + x + '" cy="' + y + '" r="38"/>' + icoAt(c.icon, x, y, 40) + label + '</a>';
    }).join('');
    return '<div id="ring"><div class="board ring"><svg class="board-svg" viewBox="0 0 1140 624" role="img" aria-label="The desk assistant and the seven controls around it">' +
      '<defs><radialGradient id="glow" cx="50%" cy="50%" r="50%"><stop offset="0%" stop-color="#6ec6ff" stop-opacity=".30"/><stop offset="100%" stop-color="#6ec6ff" stop-opacity="0"/></radialGradient></defs>' +
      '<ellipse class="orbit" cx="' + RC.x + '" cy="' + RC.y + '" rx="300" ry="196"/>' +
      '<circle cx="' + RC.x + '" cy="' + RC.y + '" r="190" fill="url(#glow)"/>' + spokes +
      '<circle class="sandbox" cx="' + RC.x + '" cy="' + RC.y + '" r="116"/>' +
      '<g class="agent-core"><circle cx="' + RC.x + '" cy="' + RC.y + '" r="94"/>' + icoAt('agent', RC.x, RC.y - 30, 66) +
        '<text class="core-t" x="' + RC.x + '" y="' + (RC.y + 40) + '" text-anchor="middle">' + esc(ag.title) + '</text>' +
        '<text class="core-s" x="' + RC.x + '" y="' + (RC.y + 62) + '" text-anchor="middle">' + esc(ag.line) + '</text></g>' +
      platformMark() +
      nodes + '</svg></div></div>';
  }
  /* ------------------------------------------------------------------ home: the overview, then the scenes */
  function home() {
    var h = CD.home;
    var asks = h.asks.map(function (d, i) { return '<li><button type="button" class="diff" data-diff="' + i + '">' + esc(d.text) + '</button></li>'; }).join('');
    return '<section class="first"><div class="first-head"><h1>' + esc(h.headline) + '</h1><p class="lede">' + esc(CD.site.lede) + '</p></div>' +
        '<div class="first-main"><div class="first-diff"><h2>' + esc(h.askTitle) + '</h2><ul class="diffs">' + asks + '</ul>' +
            '<p class="hint">Point at a line. The controls that belong to it light up.</p></div>' +
          '<div class="first-ring' + (state.flip ? ' is-flow' : '') + '">' + (state.flip ? pmap() : ring()) +
            '<button type="button" class="flip" data-flip aria-pressed="' + state.flip + '">' + (state.flip ? '\u21BA The controls' : '\u21BB The full flow') + '</button></div></div>' +
        '<div class="first-foot"><p class="prod-links"><span>Every claim carries a label:</span>' + ['code', 'run', 'unverified'].map(tagOf).join('') +
          '<button type="button" class="link" data-sources="home">Sources for this page</button></p>' +
          '<a class="btn btn-primary btn-down" href="#/scenes">See it in our demo →</a></div></section>';
  }

  /* ------------------------------------------------------------------ the scene list */
  function sceneList() {
    var controls = CONTROLS.map(function (c) {
      return '<button type="button" class="cpill' + (state.filter === c.n ? ' is-on' : '') + '" data-filter="' + c.n + '" aria-pressed="' + (state.filter === c.n) + '">' +
        ico(c.icon, 22) + '<span>' + esc(c.brief) + '</span></button>'; }).join('');
    var pick = state.filter ? cap(state.filter) : null, hits = pick ? scenesOf(pick) : [];
    function group(title, cards, n) { return '<section class="cgroup" style="grid-column: span ' + n + '"><h3>' + esc(title) + '</h3><div class="cards" style="grid-template-columns: repeat(' + n + ', minmax(0, 1fr))">' + cards + '</div></section>'; }
    function fact(f) { return '<div class="card"><span class="card-h"><span class="card-t">' + esc(f.title) + '</span></span><span class="card-l">' + esc(f.text) + '</span><span class="card-s">' + pills(f.claims) + '</span></div>'; }
    var cards = scenes().map(function (s, i) {
      var hot = pick && hits.indexOf(i) >= 0 ? ' is-hot' : '', dim = pick && !hot ? ' is-dim' : '';
      return '<a class="card' + hot + dim + '" href="#/s/' + (i + 1) + '/case"><span class="card-h"><b class="card-n">' + letter(i) + '</b><span class="card-t">' + esc(s.title) + '</span></span>' +
        '<span class="card-l">' + esc(sceneV(i).line) + '</span><span class="card-s">Open →</span></a>'; }).join('');
    var side = '<p class="btns"><a class="btn btn-primary" href="#/s/1/play">Play Scene A</a><a class="btn" href="#/evidence">What is left as evidence</a></p>';
    var bar = '<div class="demos-pick"><span class="pick-t">Select a control to see the scenes it works in</span><div class="cpills">' + controls + '</div></div>';
    return shead({ crumb: '<a href="#/">Overview</a> / Demo scenes', title: 'See it in our demo', sub: 'The same assistant runs twice: once unsecured, once secured. Each scene is played on both sides.', side: side, nav: bar }) +
      '<div class="sb demos">' + (pick ? '<a class="pick-go" href="#/c/' + pick.n + '">' + esc(pick.name) + (hits.length ? '' : ' works in no scene') + ': see how it works →</a>' : '') +
        '<div class="cgroups">' + group('The scenes', cards, 3) + group('The people', CD.situation.people.map(fact).join(''), 1) +
          group('The situation, in the demo data', CD.situation.facts.map(fact).join(''), 4) + '</div>' +
        '<p class="demos-foot">' + esc(CD.home.sample + ' ' + CD.site.notThis.split('. ')[0] + '.') + '</p></div>';
  }

  /* ------------------------------------------------------------------ a control */
  function srcTable(ids) {
    var rows = [];
    ids.forEach(function (id) { (claim(id).src || []).forEach(function (s) {
      var f = s.path.replace(/\/$/, '').split('/').pop(), at = (s.lines || '').replace(/\s*\(.*\)/, '');
      if (!rows.some(function (r) { return r[2] === s.path && r[1] === at; })) rows.push([f, at, s.path]); }); });
    return rows;
  }
  function srcCode(ids, title, max) {   // the files that define it, as the original's code block
    var rows = srcTable(ids), shown = rows.slice(0, max || 99);
    if (!rows.length) return '';
    return '<figure class="code"><figcaption>' + esc(title) + '</figcaption><pre>' + shown.map(function (r) { return esc(r[0] + (r[1] ? ':' + r[1] : '')); }).join('\n') + '</pre>' +
      '<p class="file">' + (rows.length > shown.length ? 'and ' + (rows.length - shown.length) + ' more, ' : '') + 'at revision ' + esc(CD.revision) + '; full paths in the sources</p></figure>';
  }

  /* how it works together: a sequence of steps between the components (SVG) */
  function seq(t, s) {
    var W = 1200, n = t.actors.length, gap = 980 / (n - 1), x = {}, top = 86, rowH = 50;
    t.actors.forEach(function (ac, i) { x[ac.id] = 110 + i * gap; });
    var H = top + 30 + t.steps.length * rowH + 6, pw = Math.min(190, gap - 14);
    var heads = t.actors.map(function (ac) {
      var lines = wrap(ac.name, Math.floor(pw / 9.4)), cx = x[ac.id];
      return '<g class="sq-actor sq-' + (ac.kind || 'platform') + '"><path class="sq-life" d="M' + cx + ' 72 V' + (H - 4) + '"/>' +
        '<rect x="' + (cx - pw / 2) + '" y="10" width="' + pw + '" height="62" rx="12"/>' +
        lines.map(function (l, k) { return '<text x="' + cx + '" y="' + (46 - (lines.length - 1) * 9.5 + k * 19) + '" text-anchor="middle">' + esc(l) + '</text>'; }).join('') + '</g>';
    }).join('');
    var steps = t.steps.map(function (st, k) {
      var y = top + 30 + k * rowH, a0 = x[st.from], b0 = x[st.to], cls = s < 0 ? '' : k === s ? ' is-now' : k < s ? ' is-past' : ' is-next', line, tx, anchor = 'middle', est = st.label.length * 7.7;
      if (st.from === st.to) {
        var dir = a0 + 56 + est > W - 8 ? -1 : 1;
        line = '<path class="sq-line" pathLength="1" marker-end="url(#sqa)" d="M' + a0 + ' ' + (y - 12) + ' h' + (44 * dir) + ' v20 h' + (-34 * dir) + '"/>';
        tx = a0 + 56 * dir; anchor = dir > 0 ? 'start' : 'end';
      } else {
        var d = b0 > a0 ? 1 : -1;
        line = '<path class="sq-line" pathLength="1" marker-end="url(#sqa)" d="M' + (a0 + 14 * d) + ' ' + y + ' H' + (b0 - 5 * d) + '"/>';
        if (d > 0) { anchor = 'start'; tx = Math.min(a0 + 22, W - 8 - est); } else { anchor = 'end'; tx = Math.max(a0 - 22, 8 + est); }
      }
      return '<g class="sq-step' + cls + '" data-tstep="' + k + '" role="button" tabindex="0" aria-label="Step ' + (k + 1) + ': ' + esc(st.label) + '">' +
        '<rect class="sq-hit" x="0" y="' + (y - 26) + '" width="' + W + '" height="' + rowH + '"/>' + line +
        '<text class="sq-label" x="' + tx + '" y="' + (st.from === st.to ? y + 3 : y - 9) + '" text-anchor="' + anchor + '">' + esc(st.label) + '</text>' +
        '<circle class="sq-num" cx="' + a0 + '" cy="' + (st.from === st.to ? y - 12 : y) + '" r="12"/><text class="sq-numt" x="' + a0 + '" y="' + ((st.from === st.to ? y - 12 : y) + 4.5) + '" text-anchor="middle">' + (k + 1) + '</text></g>';
    }).join('');
    return '<div class="board sq"><svg class="board-svg" viewBox="0 0 ' + W + ' ' + H + '" role="img" aria-label="How the components work together, step by step">' +
      '<defs><marker id="sqa" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M0 0 L10 5 L0 10 z"/></marker></defs>' +
      heads + steps + '</svg></div>';
  }
  function flowOf(c) {
    return { lede: c.flow.lede, actors: c.flow.actors.map(function (a) { return { id: a[0], name: a[1], kind: a[2] }; }),
      steps: c.flow.steps.map(function (s) { return { from: s[0], to: s[1], label: s[2], text: s[3], claims: s[4] }; }) };
  }
  function tflow() { return flowOf(cap(state.cap)); }
  function together(c) {
    var t = tflow(), s = state.tstep, n = t.steps.length, st = s >= 0 ? t.steps[s] : null;
    var pips = t.steps.map(function (_, k) { return '<button type="button" class="pip' + (k === s ? ' is-on' : k < s ? ' is-past' : '') + '" data-tstep="' + k + '" aria-label="Step ' + (k + 1) + '"></button>'; }).join('');
    var cap2 = st ? '<p class="sq-step-n">Step ' + (s + 1) + ' of ' + n + '</p><p class="sq-step-t">' + esc(st.text) + '</p>' + badges(st.claims)
      : '<p class="sq-step-n">' + n + ' steps</p><p class="sq-step-t">' + esc(t.lede) + '</p>' + badges(c.claims);
    var also = CONTROLS.filter(function (k) { return k.n !== c.n; }).map(function (k) {
      return '<a class="also" href="#/c/' + k.n + '/together">' + ico(k.icon, 26) + '<span><b>' + esc(k.name) + '</b>' + esc(k.short) + '.</span></a>'; }).join('');
    return '<section class="tg"><div class="tg-board">' + seq(t, s) + '</div>' +
        '<div class="sq-cap"><div class="sq-cap-t">' + cap2 + '</div>' +
          '<div class="ctl"><button type="button" class="btn" data-tact="back"' + (s <= 0 ? ' disabled' : '') + '>Back</button><div class="pips">' + pips + '</div>' +
            '<button type="button" class="btn" data-tact="next"' + (s >= n - 1 ? ' disabled' : '') + '>Next</button>' +
            '<button type="button" class="btn btn-primary" data-tact="auto">' + (state.playing ? 'Pause' : s >= 0 ? 'Play on' : 'Play the flow') + '</button>' +
            (s >= 0 ? '<button type="button" class="btn btn-ghost" data-tact="all">Show all</button>' : '') + '</div></div></section>' +
      '<section class="tg-also"><h3>The other controls</h3><div class="alsos">' + also + '</div></section>';
  }
  /* the steps of the scenes that rest on a claim of this control */
  function seenIn(c) {
    var out = [];
    scenes().forEach(function (sc, i) { ['free', 'secured'].forEach(function (side) { sc.paths[side].forEach(function (st, k) {
      if (st.claims.some(function (id) { return c.claims.indexOf(id) >= 0; })) out.push({ i: i, side: side, k: k, st: st }); }); }); });
    return out;
  }
  function capability() {
    var c = cap(state.cap), v = state.capView, base = '#/c/' + c.n, body;
    var picks = CONTROLS.map(function (k) { var on = k.n === c.n;
      return '<a class="cdot' + (on ? ' is-on' : '') + '" href="#/c/' + k.n + suffixOf(CAPVIEWS, v) + '" title="' + esc(k.name) + '" aria-label="' + esc(k.name) + '"' + (on ? ' aria-current="page"' : '') + '>' + ico(k.icon, 22) + '</a>'; }).join('');
    var head = shead({ crumb: '<a href="#/">Overview</a> / Control ' + c.n + ' of ' + CONTROLS.length, icon: c.icon, title: c.name, sub: c.short + '.',
      side: '<nav class="cdots" aria-label="Controls">' + picks + '</nav>', nav: tabs(CAPVIEWS, v, base) });
    if (v === 'together') body = together(c);
    else if (v === 'demo') {
      var seen = seenIn(c), rows = scenesOf(c);
      var see = '<h3>Where you see it working</h3>' + (seen.length ? '<ul class="see">' + seen.slice(0, 3).map(function (s) {
          return '<li><p>' + esc(s.st.outcome) + '</p><p class="where"><a href="' + stepHash(s.i, s.side, s.k) + '">Scene ' + letter(s.i) + ', ' + esc(CD.sides[s.side].label.toLowerCase()) + ', step ' + (s.k + 1) + '</a> ' + tagOf(weakest(s.st.claims)) + '</p></li>'; }).join('') + '</ul>'
        : '<p class="group-note">No scene step rests on it directly. Its flow shows it: <a href="' + base + '/together">How it works together</a>.</p>');
      var proves = '<h3>The scenes it works in</h3>' + (rows.length ? rows.map(function (i) { return '<a class="row row-min" href="#/s/' + (i + 1) + '/case"><b class="row-n">' + letter(i) + '</b><span class="row-t">' + esc(scenes()[i].title) + '</span><span class="row-s">Open</span></a>'; }).join('')
        : '<p class="group-note">None. It works before a request arrives.</p>');
      body = '<section class="cap2"><div><h3>How it is built in the demo</h3><p class="cap2-intro">' + esc(c.what) + ' ' + pills(c.claims) + '</p>' + srcCode(c.claims, 'Where it is defined', 12) + '</div><div>' + see + proves + '</div></section>';
    }
    else if (v === 'map') body = '<section class="mapv"><p class="hint" style="max-width:none">The path of a request on the secured side. ' + esc(c.name) + ' is highlighted. ' + pills(c.claims) + '</p>' + pmap(c.map) + '</section>';
    else if (v === 'tech') {
      var tech = c.tech.map(function (x) {
        return '<li class="tcard"><img class="tcard-i" src="' + prodIcon(x.by + x.name) + '" alt=""><div><div class="tech-h"><b>' + esc(x.name) + '</b></div>' +
          '<p class="tech-by">' + esc(x.by) + '</p><p class="tech-n">' + esc(x.note) + '</p>' + badges(x.claims) + '</div></li>'; }).join('');
      var files = srcTable(c.claims).map(function (r) { return r[0]; }).filter(function (f, i, a) { return a.indexOf(f) === i; }).slice(0, 7);
      body = '<section class="techv"><ul class="tcards" style="--cols:' + Math.max(2, Math.min(4, c.tech.length)) + '">' + tech + '</ul>' +
        '<div class="docrow in-page"><b>Defined in</b>' + files.map(function (f) { return '<a href="' + base + '/demo">' + esc(f) + '</a>'; }).join('') + '</div></section>';
    }
    else {
      var list = c.claims.map(function (id, i) { return '<li><b>' + (i + 1) + '</b><div><p>' + esc(claim(id).text) + '</p>' + badges([id]) + '</div></li>'; }).join('');
      body = '<section class="why"><div class="why-l"><h3>What it adds</h3><p class="stake">' + esc(c.what) + '</p>' + (c.limit ? '<p class="callout"><b>Limit:</b> ' + esc(c.limit) + '</p>' : '') + badges(c.claims) + '</div>' +
        '<div class="why-r"><h3>What backs it</h3><ol class="does-c">' + list + '</ol></div></section>';
    }
    return head + '<div class="sb sb-cap sb-' + v + '">' + body + '</div>';
  }

  /* ------------------------------------------------------------------ evidence */
  function stopped(st) { var e = st.hops[st.hops.length - 1]; return e === 'x' || e === '?' || !!st.back; }
  function evidence() {
    var e = CD.evidenceViews, v = state.evView, body, sub, subClaims = null, title = e.title;
    if (v === 'chain') {
      var link = CD.chain.filter(function (l) { return l.id === state.link; })[0] || CD.chain[0], lv = e.chain[link.id];
      var keys = e.chainKeys.map(function (k) { return '<span class="key' + (lv.keys.indexOf(k[0]) >= 0 ? ' is-on' : '') + '">' + esc(k[1]) + '</span>'; }).join('');
      // the line into a link is solid only when its tie to the link before is proven in code
      var list = CD.chain.map(function (l, i) { var j = i && l.joinClaims && l.joinClaims.length ? weakest(l.joinClaims) : 'code';
        return '<li class="' + (j === 'unverified' ? 'j-open' : j === 'run' ? 'j-run' : 'j-code') + '"><button type="button" class="lnk' + (l.id === link.id ? ' is-on' : '') + '" data-link="' + l.id + '"' + (l.id === link.id ? ' aria-current="true"' : '') + '><b>' + (i + 1) + '</b>' + esc(l.title) + '</button></li>'; }).join('');
      title = CD.chainTitle; sub = CD.chainLede;
      body = '<div class="chain"><div><ol class="chain-list">' + list + '</ol><p class="point">' + esc(e.chainClose) + '</p>' + badges(['k-trace-join']) + '</div>' +
        '<article class="chain-detail" aria-live="polite"><p class="asks">' + esc(lv.asks) + '</p><h3>' + esc(link.title) + '</h3><p>' + esc(link.what) + '</p>' +
          (link.example ? '<pre class="rec-code">' + esc(link.example) + '</pre><p class="keys-l">Illustrative: placeholders, not values from a run.</p>' : '') +
          '<p class="keys"><span class="keys-l">What this link names</span>' + keys + '</p>' +
          (link.gap ? '<p class="where"><b>Gap</b> ' + esc(link.gap) + '</p>' : '') + badges(link.claims.concat(link.joinClaims || [])) + '</article></div>';
    } else if (v === 'stops') {
      title = e.stopsTitle; sub = e.stopsLede;
      var items = [], calls = [];
      scenes().forEach(function (sc, i) { sc.paths.secured.forEach(function (st, k) { if (!stopped(st)) return;
        items.push({ i: i, k: k, st: st });
        (st.calls || []).forEach(function (c) { if (c.result !== 'ok') calls.push([letter(i) + (k + 1), c.tool, CALL_TEXT[c.result]]); }); }); });
      body = '<div class="nightv"><ol class="night" style="grid-template-columns: repeat(' + Math.ceil(items.length / 2) + ', minmax(0, 1fr))">' + items.map(function (s, n) { return '<li><b>' + (n + 1) + '</b><h4><a href="' + stepHash(s.i, 'secured', s.k) + '">Scene ' + letter(s.i) + ', step ' + (s.k + 1) + '</a></h4><p>' + esc(s.st.outcome) + '</p>' +
          '<div class="badges">' + tagOf(weakest(s.st.claims)) + '</div></li>'; }).join('') + '</ol>' +
        '<figure class="code"><figcaption>The calls that did not go through, by step</figcaption><pre>' + calls.map(function (c) { return esc((c[0] + '   ').slice(0, 4) + (c[1] + '                      ').slice(0, 22) + c[2]); }).join('\n') + '</pre></figure></div>';
    } else if (v === 'checks') {
      title = e.checksTitle; sub = e.checksLede;
      body = '<div class="killv"><ol class="kills">' + e.checks.map(function (k, i) { return '<li class="kill" style="--w:' + (30 + i * 14) + '%"><div class="kill-bar">' + esc(k.level) + '</div><p>' + esc(k.stops) + '</p><p class="where">' + esc(k.keeps) + ' ' + pills(k.claims) + '</p></li>'; }).join('') + '</ol>' +
        '<figure class="code"><figcaption>' + esc(e.refusal.title) + '</figcaption><pre>' + e.refusal.lines.map(esc).join('\n') + '</pre>' + badges(e.refusal.claims) + '</figure></div>';
    } else {
      sub = e.lede; subClaims = e.ledeClaims;
      body = '<div class="srcs">' + e.sources.map(function (s) { return '<div class="src"><span class="src-i">' + ico(s.icon, 26) + '</span><h4>' + esc(s.name) + '</h4><p>' + esc(s.what) + '</p><p class="where">' + esc(s.by) + '</p>' + badges(s.claims) + '</div>'; }).join('') + '</div>';
    }
    return shead({ crumb: '<a href="#/">Overview</a> / <a href="#/c/7">' + esc(cap(7).name) + '</a>', icon: 'eye', title: title, sub: sub, claims: subClaims, nav: tabs(EVVIEWS, v, '#/evidence') }) +
      '<div class="sb sb-ev sb-' + v + '">' + body + '</div>';
  }

  /* ------------------------------------------------------------------ sources */
  function claimItem(c) {
    return '<li class="claim-item"><p>' + tagOf(c.status) + ' ' + esc(c.text) + '</p>' +
      (c.src && c.src.length ? '<ul>' + c.src.map(function (s) { return '<li><code>' + esc(s.path) + (s.lines ? ':' + esc(s.lines) : '') + '</code>' + (s.symbol ? ' <span class="where">' + esc(s.symbol) + '</span>' : '') + '</li>'; }).join('') + '</ul>' : '') +
      (c.how ? '<p class="how"><b>Run:</b> ' + esc(c.how) + '</p>' : '') + (c.guide ? '<p class="how"><b>Guide page:</b> <code>' + esc(c.guide.split('/').pop()) + '</code></p>' : '') +
      (c.limit ? '<p class="how"><b>Limit:</b> ' + esc(c.limit) + '</p>' : '') + '<p class="file">' + esc(c.id) + '</p></li>';
  }
  function sources() {
    var all = CD.claims, f = state.src;
    function count(s) { return s === 'all' ? all.length : all.filter(function (c) { return c.status === s; }).length; }
    var pills = ['all', 'code', 'run', 'unverified'].map(function (s) { return '<button type="button" class="cpill' + (f === s ? ' is-on' : '') + '" data-src="' + s + '" aria-pressed="' + (f === s) + '"><span>' + (s === 'all' ? 'All' : esc(label(s))) + ' (' + count(s) + ')</span></button>'; }).join('');
    return shead({ crumb: '<a href="#/">Overview</a> / Sources', title: 'Sources', sub: 'Every claim on these pages, with its label. Paths are in the repository at revision ' + CD.revision + '.',
      nav: '<div class="demos-pick"><span class="pick-t">Select a label</span><div class="cpills">' + pills + '</div></div>' }) +
      '<div class="sb sb-src"><ul class="claims">' + all.filter(function (c) { return f === 'all' || c.status === f; }).map(claimItem).join('') + '</ul></div>';
  }

  /* ------------------------------------------------------------------ the board (SVG): nodes on the original's grid */
  var N = {
    lena: { x: 8, y: 150, w: 162, h: 72, t: 'lena', s: 'service desk', kind: 'person' },
    omar: { x: 8, y: 336, w: 162, h: 72, t: 'omar', s: 'change manager', kind: 'person' },
    portal: { x: 216, y: 150, w: 190, h: 72, t: 'Desk portal', s: 'with the desk assistant', kind: 'app' },
    model: { x: 216, y: 28, w: 190, h: 62, t: 'Model', s: 'plans the tool calls', kind: 'app' },
    keycloak: { x: 470, y: 28, w: 220, h: 62, t: 'Keycloak', s: 'token exchange', kind: 'control' },
    gateway: { x: 470, y: 130, w: 220, h: 112, t: 'MCP gateway', s: '', kind: 'control' },
    check: { x: 470, y: 336, w: 220, h: 72, t: 'Ticket result check', s: 'NeMo Guardrails', kind: 'control' },
    tools: { x: 744, y: 118, w: 248, h: 136, t: 'Tool servers', s: '', kind: 'app' },
    data: { x: 744, y: 318, w: 248, h: 100, t: '', s: '', kind: 'store' }
  };
  var EDGES = {
    lena_portal: [[170, 186], [216, 186]],
    omar_portal: [[170, 372], [311, 372], [311, 222]],
    portal_model: [[311, 150], [311, 90]],
    portal_keycloak: [[406, 166], [438, 166], [438, 59], [470, 59]],
    portal_gateway: [[406, 198], [470, 198]],
    gateway_tools: [[690, 186], [744, 186]],
    portal_tools: [[406, 198], [744, 198]],
    gateway_check: [[580, 242], [580, 336]],
    tools_data: [[868, 254], [868, 318]]
  };

  function pts(id) { var rev = id.slice(-1) === '!'; var p = EDGES[rev ? id.slice(0, -1) : id].slice(); return rev ? p.reverse() : p; }
  function pathD(p) { return p.map(function (q, i) { return (i ? 'L' : 'M') + q[0] + ' ' + q[1]; }).join(' '); }

  /* one step on the board: the hops of the scene data become moves along the edges */
  function plan(st, side) {
    var hops = st.hops, end = hops[hops.length - 1], lit = hops.filter(function (h) { return h !== 'x' && h !== '?'; }), moves = [], sec = side === 'secured';
    function has(id) { return lit.indexOf(id) >= 0; }
    if (has('portal')) moves.push(st.who + '_portal');
    if (has('model')) { moves.push('portal_model'); if (has('tools') || has('gateway')) moves.push('portal_model!'); }
    if (sec && has('gateway')) { moves.push('portal_keycloak', 'portal_keycloak!', 'portal_gateway'); lit = lit.concat(['keycloak']); }
    if (has('tools')) moves.push(sec ? 'gateway_tools' : 'portal_tools');
    if (st.back) { moves.push('gateway_tools!', 'gateway_check', 'gateway_check!'); lit = lit.filter(function (h) { return h !== 'data'; }).concat(['check']); }
    else if (has('data')) moves.push('tools_data');
    var last = hops[hops.length - 2], refused = (st.calls || []).some(function (c) { return c.result === 'refused'; });
    return { moves: moves, lit: lit, checks: sec && has('gateway') ? ['ok', refused ? 'no' : 'ok'] : [],
      stop: end === 'x' || end === '?' ? { at: last, open: end === '?' } : st.back ? { at: 'check', back: st.back.text } : null };
  }
  function pathText(st) {
    var end = st.hops[st.hops.length - 1], lit = st.hops.filter(function (h) { return h !== 'x' && h !== '?'; });
    return 'Path: ' + lit.map(function (h) { return (CD.actors[h] || {}).label || h; }).join(' \u2192 ') + (end === 'x' ? ', where it stops' : end === '?' ? ', then it stops; where is not proven' : '') + (st.back ? '; ' + st.back.text : '');
  }

  function node(id, cls, inner) {
    var n = N[id], title = n.t || CD.sceneViews[scenes()[state.scene].id].data;
    var avatar = n.kind === 'person' ? '<circle class="avatar" cx="' + (n.x + 28) + '" cy="' + (n.y + n.h / 2) + '" r="15"/><text class="avatar-t" x="' + (n.x + 28) + '" y="' + (n.y + n.h / 2 + 5) + '" text-anchor="middle">' + n.t.charAt(0).toUpperCase() + '</text>' : '';
    var tx = n.kind === 'person' ? n.x + 54 : n.x + 16;
    return '<g class="node node-' + n.kind + ' ' + cls + '" data-node="' + id + '">' +
      '<rect x="' + n.x + '" y="' + n.y + '" width="' + n.w + '" height="' + n.h + '" rx="10"/>' + avatar +
      '<text class="node-t" x="' + tx + '" y="' + (n.y + (n.s ? 31 : 30)) + '">' + esc(title) + '</text>' +
      (n.s ? '<text class="node-s" x="' + tx + '" y="' + (n.y + 51) + '">' + esc(n.s) + '</text>' : '') + (inner || '') + '</g>';
  }
  function board(i, side, k, opt) {
    opt = opt || {};
    var v = sceneV(i), sc = scenes()[i], st = sc.paths[side][k], secured = side === 'secured', p = opt.full ? { moves: [], lit: [], checks: [], stop: null } : plan(st, side);
    var lit = opt.focus ? [opt.focus] : p.lit, active = p.moves.map(function (m) { return m.replace('!', ''); }), check = sc.id === 'c';
    var withOmar = secured && sc.paths.secured.some(function (s) { return s.who === 'omar'; });
    function cls(id) { return (lit.indexOf(id) >= 0 ? 'is-lit ' : '') + (opt.focus && opt.focus !== id ? 'is-quiet ' : ''); }
    var edges = secured ? ['lena_portal', 'portal_model', 'portal_keycloak', 'portal_gateway', 'gateway_tools', 'tools_data'].concat(withOmar ? ['omar_portal'] : [], check ? ['gateway_check'] : []) : ['lena_portal', 'portal_model', 'portal_tools', 'tools_data'];
    var edgeSvg = edges.map(function (id) { return '<path class="edge' + (active.indexOf(id) >= 0 ? ' is-on' : '') + '" d="' + pathD(EDGES[id]) + '" marker-end="url(#arrow)"/>'; }).join('');

    /* gateway: two checks */
    var gw = ['Through an approved agent', 'Role for this tool'].map(function (l, n) {
      var y = N.gateway.y + 62 + n * 30, c = p.checks[n] || 'none';
      var mark = c === 'ok' ? '<path class="mark mark-ok late" d="M' + (N.gateway.x + 18) + ' ' + (y - 4) + ' l4 4 l8 -9"/>' : c === 'no' ? '<path class="mark mark-no late" d="M' + (N.gateway.x + 19) + ' ' + (y - 8) + ' l9 9 m0 -9 l-9 9"/>' : '';
      return '<circle class="check check-' + c + '" cx="' + (N.gateway.x + 24) + '" cy="' + (y - 4) + '" r="10"/>' + mark + '<text class="node-row" x="' + (N.gateway.x + 42) + '" y="' + y + '">' + esc(l) + '</text>';
    }).join('');

    /* tools: the line of a called tool lights up */
    var called = opt.full ? [] : (st.calls || []).filter(function (c) { return c.result === 'ok' || c.result === 'blocked'; }).map(function (c) { return c.tool; });
    var tl = v.rows[side].map(function (r, n) {
      var y = N.tools.y + 62 + n * 27, on = r[2].some(function (t) { return called.indexOf(t) >= 0; }) ? ' is-on' : '';
      return '<text class="tool' + on + '" x="' + (N.tools.x + 14) + '" y="' + y + '">' + esc(r[0]) + '</text><text class="tool-note' + on + '" x="' + (N.tools.x + N.tools.w - 12) + '" y="' + y + '" text-anchor="end">' + esc(r[1]) + '</text>';
    }).join('');

    /* the record this step leaves */
    var rec = '';
    if (!opt.full) { var s = v.states[side][k], d = N.data;
      rec = '<g class="late"><rect class="pill pill-' + s[1] + '" x="' + (d.x + 16) + '" y="' + (d.y + 42) + '" width="' + (s[0].length * 7.6 + 26) + '" height="26" rx="13"/>' +
        '<text class="pill-t pill-t-' + s[1] + '" x="' + (d.x + 28) + '" y="' + (d.y + 60) + '">' + esc(s[0]) + '</text><text class="money money-' + s[1] + '" x="' + (d.x + 16) + '" y="' + (d.y + 88) + '">' + esc(s[2]) + '</text></g>'; }

    /* where the step stopped: a cross where that is proven, a question mark after the last known part where it is not */
    var stop = '';
    if (p.stop) { var n = N[p.stop.at], cx = n.x + n.w - 20, cy = n.y + 20, q = p.stop.open, words = p.stop.back || (q ? 'stops after this; where is not proven' : 'stops here'), above = p.stop.at === 'model';
      if (p.stop.at !== 'gateway') stop = '<circle class="check check-' + (q ? 'q' : 'no') + ' gmark" cx="' + cx + '" cy="' + cy + '" r="11"/>' + (q ? '<text class="mark-q" x="' + cx + '" y="' + (cy + 5) + '" text-anchor="middle">?</text>' : '<path class="mark mark-no" d="M' + (cx - 5) + ' ' + (cy - 5) + ' l10 10 m0 -10 l-10 10"/>');
      stop = '<g class="late">' + stop + '<text class="stop-t' + (q ? ' is-q' : '') + '" x="' + (p.stop.at === 'portal' ? n.x + 106 : n.x + n.w / 2) + '" y="' + (above ? n.y - 10 : n.y + n.h + 20) + '" text-anchor="' + (p.stop.at === 'portal' ? 'start' : 'middle') + '">' + esc(words) + '</text></g>'; }

    var ghost = !secured ? ' is-ghost' : '';
    return '<div class="board board-' + side + (opt.full ? ' is-done' : '') + '" id="board"><svg class="board-svg" viewBox="0 0 1000 436" role="img" aria-label="' + esc(CD.sides[side].label + '. ' + (opt.full ? 'The parts around the assistant' : pathText(st))) + '">' +
      '<defs><marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M0 0 L10 5 L0 10 z"/></marker></defs>' +
      edgeSvg + node('lena', cls('lena')) + (withOmar ? node('omar', cls('omar')) : '') + node('model', cls('model')) + node('portal', cls('portal')) +
      node('keycloak', cls('keycloak') + ghost) + node('gateway', cls('gateway') + ghost, secured ? gw : '') + (secured && check ? node('check', cls('check')) : '') +
      (!secured ? '<text class="ghost-t" x="' + (N.gateway.x + 110) + '" y="' + (N.gateway.y + N.gateway.h + 20) + '" text-anchor="middle">no gateway, no check on the person</text>' : '') +
      node('tools', cls('tools'), tl) + node('data', cls('data'), rec) + stop + '<circle id="dot" class="dot" r="7" cx="-20" cy="-20"/></svg></div>';
  }

  function animate(moves, done) {
    var dot = document.getElementById('dot'), boardEl = document.getElementById('board');
    if (raf) cancelAnimationFrame(raf);
    function finish() { if (boardEl) boardEl.classList.add('is-done'); var t = document.getElementById('talk'); if (t) { t.classList.add('is-done'); t.scrollTop = t.scrollHeight; } if (done) done(); }
    if (!dot || !moves || !moves.length || reduceMotion) { finish(); return; }
    var segs = [];
    moves.forEach(function (m) { var p = pts(m); for (var i = 0; i < p.length - 1; i++) segs.push([p[i], p[i + 1]]); });
    var lens = segs.map(function (s) { return Math.hypot(s[1][0] - s[0][0], s[1][1] - s[0][1]); });
    var total = lens.reduce(function (a, b) { return a + b; }, 0), dur = Math.min(2600, 500 + total * 2.2), t0 = null;
    function frame(ts) {
      if (!t0) t0 = ts;
      var k = Math.min(1, (ts - t0) / dur), dist = k * total, i = 0;
      while (i < segs.length - 1 && dist > lens[i]) { dist -= lens[i]; i++; }
      var f = lens[i] ? Math.min(1, dist / lens[i]) : 1, a = segs[i][0], b = segs[i][1];
      dot.setAttribute('cx', a[0] + (b[0] - a[0]) * f); dot.setAttribute('cy', a[1] + (b[1] - a[1]) * f);
      if (k < 1) raf = requestAnimationFrame(frame); else { dot.setAttribute('cx', -20); finish(); }
    }
    raf = requestAnimationFrame(frame);
  }
  /* ------------------------------------------------------------------ scene views */
  var CALL_TEXT = { ok: 'called', refused: 'refused', blocked: 'result stopped', absent: 'not called' };
  var RECORD_TEXT = { committed: 'written', attempted: 'attempted', refused: 'refused', none: 'no change', unknown: 'expected, not seen' };
  function talkStep(st, side, late) {
    var c = late ? ' late' : '', click = /^Click /.test(st.say), who = CD.actors[st.who].label, out;
    out = '<div class="say say-' + st.who + c + '"><span>' + esc(who) + (click ? ' clicks' : '') + '</span><p' + (click ? ' class="clicked"' : '') + '>' + esc(st.say.replace(/^Click /, '')) + '</p></div>';
    if (side === 'secured' && st.hops.indexOf('gateway') >= 0) out += '<div class="token' + c + '"><div><i>user</i>' + esc(who) + '</div><div><i>agent</i>desk-assistant</div></div>';
    (st.calls || []).forEach(function (k) { var bad = k.result === 'refused' || k.result === 'blocked';
      out += '<div class="chip' + (bad ? ' chip-deny' : k.result === 'absent' ? ' chip-off' : '') + c + '">' + (k.result === 'blocked' ? esc(k.tool) + ': result stopped' : esc(CALL_TEXT[k.result] + ' ' + k.tool) + (k.times ? ' \u00d7' + k.times : '')) + '</div>'; });
    (st.records || []).forEach(function (r) { out += '<div class="rec' + c + '"><b>' + esc(r.id) + '</b>: ' + esc(r.change) + ' (' + esc(RECORD_TEXT[r.kind]) + ')</div>'; });
    return out;
  }

  function viewCase(sc, v) {
    var people = v.people.map(function (p) { var a = CD.actors[p.id];
      return '<div class="person"><span class="face">' + a.label.charAt(0).toUpperCase() + '</span><div><h4>' + esc(a.label) + '</h4><p class="person-role">' + esc(a.role) + '</p><p>' + esc(p.can) + '</p></div></div>'; }).join('');
    return '<div class="case">' +
      '<div class="case-who"><h3>Who</h3>' + people + badges(v.peopleClaims) +
        '<div class="claimcard"><h4>' + esc(v.subject.title) + '</h4><dl>' + v.subject.rows.map(function (r) { return '<dt>' + esc(r[0]) + '</dt><dd>' + esc(r[1]) + '</dd>'; }).join('') + '</dl>' + badges(sc.claims) + '</div></div>' +
      '<div class="case-what"><h3>What is at stake</h3><p class="stake">' + esc(sc.question) + '</p>' +
        '<div class="twoway"><div class="way way-free"><h4>Unsecured</h4><p>' + esc(v.without) + '</p>' + badges(v.withoutClaims) + '</div>' +
        '<div class="way way-sec"><h4>Secured</h4><p>' + esc(v.withPlatform) + '</p>' + badges(v.withClaims) + '</div></div>' +
        '<div class="msgs"><h4>The messages to land</h4><ul>' + v.messages.map(function (m) { return '<li>' + esc(m.text) + ' ' + pills(m.claims) + '</li>'; }).join('') + '</ul></div>' +
        '<a class="btn btn-primary" href="#/s/' + (state.scene + 1) + '/play">Play it →</a></div></div>';
  }

  function viewPlay(sc) {
    var list = steps(), i = state.step, st = list[i], talk = '';
    for (var s = 0; s <= i; s++) talk += (list.length > 1 ? '<div class="scene' + (s === i ? ' late' : '') + '">Step ' + (s + 1) + '</div>' : '') + talkStep(list[s], state.side, s === i);
    var dots = list.map(function (_, k) { return '<button type="button" class="pip' + (k === i ? ' is-on' : k < i ? ' is-past' : '') + '" data-step="' + k + '" aria-label="Step ' + (k + 1) + '"' + (k === i ? ' aria-current="step"' : '') + '></button>'; }).join('');
    var n = st.inset, inset = n ? '<p class="callout inset"><b>' + esc(n.title) + '</b> ' + tagOf(n.status) + ' <button type="button" class="link" data-sources="inset">What happens then, with an example and its sources</button></p>' : '';
    return '<div class="play">' +
      '<div class="play-bar">' +
        '<div class="seg" role="group" aria-label="Side">' + ['free', 'secured'].map(function (k) { return '<button type="button" class="seg-b' + (state.side === k ? ' is-on' : '') + '" data-mode="' + k + '" aria-pressed="' + (state.side === k) + '" title="' + esc(CD.sides[k].note) + '">' + esc(CD.sides[k].label) + '</button>'; }).join('') + '</div>' +
        '<div class="ctl"><button type="button" class="btn" data-act="back"' + (i === 0 ? ' disabled' : '') + '>Back</button>' +
          '<span class="pips">' + dots + '</span>' +
          '<button type="button" class="btn" data-act="next"' + (i === list.length - 1 ? ' disabled' : '') + '>Next step</button>' +
          '<button type="button" class="btn btn-ghost" data-act="auto">' + (state.playing ? 'Pause' : 'Play all') + '</button></div>' +
      '</div>' +
      '<div class="play-main">' +
        '<div class="talk" id="talk" tabindex="0" aria-label="The conversation" aria-live="polite">' + talk + '</div>' +
        '<div class="stage">' + board(state.scene, state.side, i) + '<p class="path-text">' + esc(pathText(st)) + '</p>' +
          '<p class="caption"><b>Step ' + (i + 1) + ' of ' + list.length + ' ' + tagOf(weakest(st.claims)) + '</b> ' + esc(st.outcome) + '</p>' +
          badges(st.claims, '<button type="button" class="link" data-sources="step">Sources for this step</button>') + inset + '</div>' +
      '</div></div>';
  }

  function viewBuilt(sc, v) {
    var p = v.parts.filter(function (x) { return x.control === state.part; })[0] || v.parts[0], c = capById(p.control);
    var list = v.parts.map(function (x) { var k = capById(x.control); return '<button type="button" class="part' + (x === p ? ' is-on' : '') + '" data-part-id="' + x.control + '" aria-pressed="' + (x === p) + '">' + esc(k.name) + '</button>'; }).join('');
    return '<div class="built">' +
      '<div class="built-list"><p class="hint">' + esc(CD.sides.free.note) + '</p><p class="hint">' + esc(CD.sides.secured.note) + ' Select a part.</p>' + list + badges(CD.sides.free.claims.concat(CD.sides.secured.claims)) + '</div>' +
      '<div class="built-board">' + board(state.scene, 'secured', 0, { full: true, focus: p.node }) + '</div>' +
        '<article class="detail"><h3>' + esc(c.name) + '</h3><p class="product">' + esc(c.tech[0].name + ', ' + c.tech[0].by) + '</p><p>' + esc(c.what) + '</p>' + srcCode(c.claims, 'Where it is defined', 6) +
        '<p class="where"><b>Limit</b> ' + esc(c.limit) + '</p>' + badges(c.claims) + '</article></div>';
  }

  /* the two checks of the gateway policy, in its order, with the roles of the realm */
  function decide(r) {
    var held = r.who === 'omar' || CD.rule.managersOnly.indexOf(r.tool) < 0;
    if (r.via !== 'assistant') return { c1: 'no', c2: 'none', code: 403, reason: 'MCP gateway: calls must come through an approved agent', note: 'A person\'s own token, without an approved agent, does not reach a tool.' };
    if (!held) return { c1: 'ok', c2: 'no', code: 403, reason: 'MCP gateway: ' + r.who + ' may not call ' + r.tool + '.', note: 'The role for this tool is granted to change managers only.' };
    return { c1: 'ok', c2: 'ok', code: 200, reason: 'The gateway lets the call through', note: (r.tool === 'approve_change' ? 'No chat model is offered this tool: the call comes from the Approve button. ' : '') + 'The tool server still applies its own rules.' };
  }
  function viewRule(sc, v) {
    var r = state.rule, res = decide(r);
    function seg(key, opts) { return '<div class="seg seg-wrap">' + opts.map(function (o) { return '<button type="button" class="seg-b' + (r[key] === o[0] ? ' is-on' : '') + '" data-rule="' + key + '" data-val="' + o[0] + '" aria-pressed="' + (r[key] === o[0]) + '">' + esc(o[1]) + '</button>'; }).join('') + '</div>'; }
    function line(c, l) { return '<li class="chk chk-' + c + '"><span class="chk-i" aria-hidden="true"></span>' + esc(l) + '<em>' + (c === 'ok' ? 'yes' : c === 'no' ? 'no' : 'not reached') + '</em></li>'; }
    return '<div class="rule">' +
      '<div class="rule-ask"><p class="hint">Choose a tool call on the secured side. The outcome is worked out here, from the same two rules as the gateway policy in Git. No call is made.</p>' +
        '<h4>Who is asking</h4>' + seg('who', [['lena', 'lena, service desk agent'], ['omar', 'omar, change manager']]) +
        '<h4>How the call arrives</h4>' + seg('via', [['assistant', 'Through the desk assistant'], ['direct', 'Directly, with their own token']]) +
        '<h4>Which tool</h4>' + seg('tool', v.rule.map(function (t) { return [t, t]; })) +
        '<p class="toolwhat">' + esc(CD.rule.what[r.tool]) + '</p></div>' +
      '<div class="rule-ans rule-' + (res.code === 200 ? 'allow' : 'deny') + '" aria-live="polite">' +
        '<p class="verdict"><span>' + (res.code === 200 ? 'Allowed' : 'HTTP ' + res.code) + '</span>' + esc(res.reason) + '</p>' +
        '<ul class="chks">' + line(res.c1, 'Came through an approved agent') + line(res.c2, 'Holds the role for this tool') + '</ul>' +
        '<p class="rule-note">' + esc(res.note) + '</p>' + badges(CD.rule.claims) + '</div></div>';
  }

  function viewRecord(sc, v) {
    var lines = [];
    ['free', 'secured'].forEach(function (side) { sc.paths[side].forEach(function (st, k) { (st.records || []).forEach(function (r) {
      lines.push({ side: side, k: k, r: r, level: weakest(st.claims), tone: side === 'free' ? 'deny' : r.kind === 'committed' ? 'allow' : 'ready' }); }); }); });
    var pickL = v.boxes ? v.boxes.map(function (n) { return lines[n]; }) : lines;   // at most four boxes; the table below holds every step
    var boxes = '<div class="logs" style="--n:' + pickL.length + '">' + pickL.map(function (l) { return '<div class="log log-' + l.tone + '"><span>' + esc(CD.sides[l.side].label) + '</span><code>' + esc(l.r.id + ': ' + l.r.change) + '</code><div class="badges">' + tagOf(l.level) + '</div></div>'; }).join('') + '</div>';
    var rows = '';
    ['free', 'secured'].forEach(function (side) { sc.paths[side].forEach(function (st, k) {
      rows += '<tr><td><a href="' + stepHash(state.scene, side, k) + '">' + esc(CD.sides[side].label) + ', step ' + (k + 1) + '</a>, ' + esc(CD.actors[st.who].label) + '</td>' +
        '<td class="mono">' + ((st.calls || []).map(function (c) { return '<span class="http http-' + (c.result === 'ok' ? 'allow' : 'deny') + '">' + esc(CALL_TEXT[c.result]) + '</span> ' + esc(c.tool); }).slice(0, 2).join('<br>') + ((st.calls || []).length > 2 ? '<br>and ' + (st.calls.length - 2) + ' more' : '') || 'no tool call') + '</td>' +
        '<td>' + esc(st.outcome) + '</td><td>' + tagOf(weakest(st.claims)) + '</td></tr>'; }); });
    return '<div class="record"><section class="rec-top"><div><h3>What each side wrote down</h3>' + boxes + '</div><div class="rec-point"><p class="point">' + esc(v.point) + '</p>' + badges(v.pointClaims) +
        '<a class="btn btn-primary" href="#/evidence/chain">Follow an approval back →</a></div></section>' +
      '<section><h3>Each step, and what is known about it</h3><table class="tbl tbl-proof"><thead><tr><th>Step</th><th>Tool calls</th><th>Outcome</th><th>Label</th></tr></thead><tbody>' + rows + '</tbody></table></section></div>';
  }

  function guideRef(key) {
    var page = CD.site.guidePages[key];
    return HOSTED ? '<a class="sh-guide" href="' + esc(guide(page)) + '" target="_blank" rel="noopener">Run it yourself in the guide</a>'
      : '<span class="sh-guide is-text">In the hands-on guide: ' + esc(page.replace(/\.html$/, '')) + '</span>';
  }
  function scene() {
    var sc = scenes()[state.scene], v = sceneV(state.scene);
    var list = viewsOf(state.scene).map(function (x) { return [x[0], '/' + x[0], x[1]]; });
    var body = state.view === 'play' ? viewPlay(sc) : state.view === 'built' ? viewBuilt(sc, v) : state.view === 'rule' ? viewRule(sc, v) : state.view === 'record' ? viewRecord(sc, v) : viewCase(sc, v);
    var tags = v.parts.map(function (p) { var c = capById(p.control); return '<a class="tag" href="#/c/' + c.n + '">' + ico(c.icon, 16) + esc(c.brief) + '</a>'; }).join('');
    var side = '<div class="sh-caps"><span>Controls at work</span><p>' + tags + '</p>' + guideRef(sc.id) + '</div>';
    return shead({ crumb: '<a href="#/scenes">Scenes</a> / Scene ' + letter(state.scene) + ', ' + (state.scene + 1) + ' of ' + scenes().length, title: sc.title, sub: v.summary, claims: v.summaryClaims, side: side, nav: tabs(list, state.view, '#/s/' + (state.scene + 1)) }) +
      '<div class="sb sb-sc sb-' + state.view + '">' + body + '</div>';
  }
  function notice(title, text, href, link) {
    return shead({ crumb: '<a href="#/">Overview</a> / ' + esc(title), title: title }) + '<div class="sb"><div class="screen-note"><p class="stake">' + esc(text) + '</p><p class="btns"><a class="btn btn-primary" href="' + href + '">' + esc(link) + '</a></p></div></div>';
  }

  /* ------------------------------------------------------------------ the drawer: sources of one claim, a step, a card or the overview */
  var lastFocus = null;
  function openDrawer(ids, title, intro) {
    lastFocus = document.activeElement;
    drawer.innerHTML = '<div class="drawer-h"><h2>' + esc(title) + '</h2><button type="button" class="btn" data-act="close">Close</button></div>' + (intro || '') + '<ul class="claims">' + ids.map(function (id) { return claimItem(claim(id)); }).join('') + '</ul>';
    drawer.hidden = false; drawer.scrollTop = 0; drawer.querySelector('[data-act="close"]').focus();
  }
  function closeDrawer() {
    if (drawer.hidden) return;
    drawer.hidden = true; drawer.innerHTML = '';
    if (lastFocus && document.body.contains(lastFocus)) lastFocus.focus();
  }

  /* ------------------------------------------------------------------ render and events */
  function render(dir) {
    drawNav();
    var r = state.route;
    var html = r === 'cap' ? capability() : r === 'evidence' ? evidence() : r === 'scene' ? scene() : r === 'scenes' ? sceneList() : r === 'sources' ? sources() : r === 'home' ? home()
      : r === 'retired' ? notice('This part was retired', 'This address belonged to an earlier version of the concept demo. It is not part of the service desk story.', '#/scenes', 'Go to the scenes →')
      : notice('Nothing here', 'This address is not part of the concept demo.', '#/', 'Go to the overview →');
    app.innerHTML = '<div class="screen screen-' + (r === 'scenes' ? 'showcases' : r) + (dir && !reduceMotion ? ' in-' + dir : '') + '">' + html + '</div>';
    document.title = app.querySelector('h1').textContent + ': ' + 'the concept demo';
    fill();
    if (r === 'scene' && state.view === 'play') animate(plan(steps()[state.step], state.side).moves, null);
  }

  /* fill: the content of a screen is enlarged to use its space, at most 1.2 times. Content taller than the space keeps
     its normal size and scrolls inside the screen. The scale is kept per screen, so the text does not change size
     while the screen is used. Boards that fill their space themselves (play, flows, map, overview) are left alone. */
  var FILL = {};
  function fill() {
    var sb = document.querySelector('.fit .sb'), inner = sb && sb.firstElementChild;
    if (!inner || /sb-(play|together|map)\b/.test(sb.className)) return;
    if (sb.children.length > 1) { inner = document.createElement('div'); while (sb.firstChild) inner.appendChild(sb.firstChild); sb.appendChild(inner); }
    inner.classList.add('sb-in');
    var key = here(), room = function () { var a = sb.getBoundingClientRect(), pt = parseFloat(getComputedStyle(sb).paddingTop) * (a.height / sb.offsetHeight || 1); return a.height - pt; };
    function fits(z) { inner.style.zoom = z; return inner.getBoundingClientRect().height <= room() + 0.5; }
    var z = FILL[key] || (/sb-built\b/.test(sb.className) ? 1 : 1.2);   // how it is built: the board takes the width
    while (z > 1 && !fits(z)) z = Math.round((z - 0.04) * 100) / 100;
    if (z <= 1) { z = 1; fits(1); }
    FILL[key] = z;
    sb.classList.toggle('is-long', inner.getBoundingClientRect().height > room() + 0.5);
  }
  window.addEventListener('resize', function () { FILL = {}; fill(); });
  function stopPlay() { state.playing = false; if (timer) { clearTimeout(timer); timer = null; } }
  function setStep(k, quiet) {
    var h = stepHash(state.scene, state.side, Math.max(0, Math.min(steps().length - 1, k)));
    if (location.hash === h) { state.step = k; render(); return; }
    if (!quiet) { location.hash = h; return; }
    history.replaceState(null, '', h); state.step = k; render();   // while playing: no new history entry, and playing goes on
  }
  function setSide(side, k) { stopPlay(); state.side = side; setStep(k || 0); }
  function autoNext() {
    if (!state.playing) return;
    timer = setTimeout(function () {
      if (!state.playing || state.route !== 'scene' || state.view !== 'play') return;
      if (state.step >= steps().length - 1) { stopPlay(); render(); return; }
      setStep(state.step + 1, true); autoNext();
    }, reduceMotion ? STEP_MS * 1.5 : STEP_MS);
  }
  function togglePlay() {
    if (state.playing) { stopPlay(); render(); return; }
    state.playing = true;
    if (state.step >= steps().length - 1) setStep(0, true); else render();
    autoNext();
  }

  document.addEventListener('click', function (ev) {
    if (ev.target.closest('[data-flip]')) { flip(); return; }
    var t = ev.target.closest('[data-claim],[data-sources],[data-src],[data-filter],[data-link],[data-mode],[data-act],[data-step],[data-part-id],[data-rule],[data-tstep],[data-tact]');
    if (!t) return;
    if (t.dataset.claim) { var ids = t.dataset.claim.split(' '); openDrawer(ids, label(claim(ids[0]).status)); }
    else if (t.dataset.sources) {
      var st = steps()[state.step], w = t.dataset.sources;
      if (w === 'home') openDrawer(CD.overview.claims, 'Sources for the overview');
      else if (w === 'inset') openDrawer(st.inset.claims, st.inset.title, '<div class="callout inset"><p>' + tagOf(st.inset.status) + ' ' + esc(st.inset.text) + '</p><p class="eg"><b>Example answer:</b> ' + esc(st.inset.example) + '</p></div>'); else openDrawer(st.claims, 'Sources for step ' + (state.step + 1));
    }
    else if (t.dataset.tstep || t.dataset.tact) tClick(t);
    else if (t.dataset.src) { state.src = t.dataset.src; render(); }
    else if (t.dataset.filter) { var n = +t.dataset.filter; state.filter = state.filter === n ? 0 : n; render(); }
    else if (t.dataset.link) { state.link = t.dataset.link; render(); }
    else if (t.dataset.mode) setSide(t.dataset.mode);
    else if (t.dataset.step) { stopPlay(); setStep(+t.dataset.step); }
    else if (t.dataset.partId) { state.part = t.dataset.partId; render(); }
    else if (t.dataset.rule) { state.rule[t.dataset.rule] = t.dataset.val; render(); }
    else if (t.dataset.act === 'close') closeDrawer();
    else if (t.dataset.act === 'back') { stopPlay(); setStep(state.step - 1); }
    else if (t.dataset.act === 'next') { stopPlay(); setStep(state.step + 1); }
    else if (t.dataset.act === 'auto') togglePlay();
  });

  function tClick(t) {
    var n = tflow().steps.length, act = t.dataset.tact;
    if (t.dataset.tstep) { stopPlay(); state.tstep = +t.dataset.tstep; }
    else if (act === 'back') { stopPlay(); state.tstep = Math.max(0, state.tstep - 1); }
    else if (act === 'next') { stopPlay(); state.tstep = Math.min(n - 1, state.tstep + 1); }
    else if (act === 'all') { stopPlay(); state.tstep = -1; }
    else if (act === 'auto') {
      if (state.playing) stopPlay();
      else { state.playing = true; if (state.tstep >= n - 1) state.tstep = -1; state.tstep++; tAuto(); }
    }
    render();
  }
  function tAuto() {
    if (!state.playing) return;
    var n = tflow().steps.length;
    timer = setTimeout(function () {
      if (!state.playing || state.route !== 'cap' || state.capView !== 'together') return;
      if (state.tstep >= n - 1) { stopPlay(); render(); return; }
      state.tstep++; render(); tAuto();
    }, STEP_MS);
  }
  function hoverCap(ev, on) {
    if (state.route !== 'home' || !ev.target.closest) return;
    var d = ev.target.closest('[data-diff]'), c = ev.target.closest('[data-cap]');
    if (d && state.flip) {   // the full flow: the parts of every control that answers the line
      var parts = []; if (on) CD.home.asks[+d.dataset.diff].caps.forEach(function (id) { capById(id).map.forEach(function (id) { if (parts.indexOf(id) < 0) parts.push(id); }); });
      lightMap(on ? parts : null, '#pmap');
    }
    else if (d) lightMap(on ? CD.home.asks[+d.dataset.diff].caps.map(function (id) { return 'c' + capById(id).n; }) : null, '#ring');
    else if (c) lightMap(on ? ['c' + c.dataset.cap] : null, '#ring');
  }
  app.addEventListener('mouseover', function (ev) { hoverCap(ev, true); });
  app.addEventListener('mouseout', function (ev) { hoverCap(ev, false); });
  app.addEventListener('focusin', function (ev) { hoverCap(ev, true); });
  app.addEventListener('focusout', function (ev) { hoverCap(ev, false); });
  /* the overview diagram flips between the controls around one agent and the full flow with every component */
  function flip() {
    state.flip = !state.flip; render();
    var b = document.querySelector('.first-ring');
    if (b && !reduceMotion) b.classList.add('is-flipping');
  }
  /* keys: the arrows and PageDown / PageUp (a presenter remote) step through a flow first, then move to the next screen.
     In a scene: space plays or pauses, R goes back to step 1, S switches the side. Esc closes the sources */
  document.addEventListener('keydown', function (ev) {
    if (ev.target.closest && ev.target.closest('input,textarea,select') || ev.altKey || ev.ctrlKey || ev.metaKey) return;
    var k = ev.key, fwd = k === 'ArrowRight' || k === 'PageDown', back = k === 'ArrowLeft' || k === 'PageUp';
    if (k === 'Escape') { closeDrawer(); return; }
    if (!drawer.hidden) return;
    if (state.route === 'home' && (k === 'f' || k === 'F')) { flip(); return; }
    if (state.route === 'cap' && state.capView === 'together') {
      if ((k === 'Enter' || k === ' ') && ev.target.closest && ev.target.closest('.sq-step')) { ev.preventDefault(); tClick(ev.target.closest('.sq-step')); return; }
      var tn = tflow().steps.length;
      if (fwd && state.tstep < tn - 1) { stopPlay(); state.tstep++; render(); return; }
      if (back && state.tstep > 0) { stopPlay(); state.tstep--; render(); return; }
    }
    if (state.route === 'scene' && state.view === 'play') {
      var n = steps().length;
      if (k === ' ' && !(ev.target.closest && ev.target.closest('button,a'))) { ev.preventDefault(); togglePlay(); return; }
      if (k === 'r' || k === 'R') { stopPlay(); setStep(0); return; }
      if (k === 's' || k === 'S') { setSide(state.side === 'free' ? 'secured' : 'free'); return; }
      if (fwd) {
        if (state.step < n - 1) { ev.preventDefault(); stopPlay(); setStep(state.step + 1); return; }
        if (state.side === 'free') { ev.preventDefault(); setSide('secured'); return; }
      }
      if (back) {
        if (state.step > 0) { ev.preventDefault(); stopPlay(); setStep(state.step - 1); return; }
        if (state.side === 'secured') { ev.preventDefault(); setSide('free', scenes()[state.scene].paths.free.length - 1); return; }
      }
    }
    if (fwd || back) { ev.preventDefault(); go(fwd ? 'fwd' : 'back'); }
  });
  window.addEventListener('hashchange', readHash);
  fit();
  readHash();
})();
