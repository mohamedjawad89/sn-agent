/* Concept demo engine. Plain JavaScript, no build step: open index.html in a browser.
   Content lives in data/*.js; this file only draws it and holds no scene, control or claim text.
   It makes no network request: every link to elsewhere is opened only by a click. */
(function () {
  'use strict';
  var CD = window.CD || {};
  var app = document.getElementById('app');
  var rail = document.getElementById('rail');
  var drawer = document.getElementById('drawer');
  var stage = document.getElementById('stage');
  var root = document.documentElement;
  var reduceMotion = window.matchMedia && window.matchMedia('(prefers-reduced-motion: reduce)').matches;
  var STEP_MS = 5000;

  var state = { route: 'overview', scene: 0, side: 'free', step: 0, playing: false, filter: 'all' };
  var timer = null;

  /* ------------------------------------------------------------------ helpers */
  function esc(s) {
    return String(s == null ? '' : s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;').replace(/'/g, '&#39;');
  }
  function claim(id) { return (CD.claim && CD.claim[id]) || null; }
  function label(status) { return (CD.statusLabel && CD.statusLabel[status]) || 'Unknown'; }
  function badge(id) {
    var c = claim(id);
    if (!c) return '<span class="badge missing">missing claim ' + esc(id) + '</span>';
    return '<button type="button" class="badge ' + esc(c.status) + '" data-claim="' + esc(id) + '" title="' + esc(c.text) + '">'
      + esc(label(c.status)) + '</button>';
  }
  function badges(ids) { return (ids || []).map(badge).join(''); }
  /* the worst status of a list decides what the outcome may claim: one unverified claim makes it unverified */
  function weakest(ids) {
    var rank = { code: 2, run: 1, unverified: 0 }, w = 'code';
    (ids || []).forEach(function (id) { var c = claim(id); if (c && rank[c.status] < rank[w]) w = c.status; });
    return w;
  }
  function scenes() { return CD.scenes || []; }

  /* links to the hands-on guide. From disk: the page name only, no link (nothing is opened or fetched). Hosted next
     to the guide (GitHub Pages /concept-demo/, Showroom /antora/concept-demo/): the guide page, relative. In a
     cluster's Showroom also the Showroom itself, which opens at its start, not at the page. */
  var HOSTED = location.protocol === 'http:' || location.protocol === 'https:';
  var SHOWROOM = HOSTED && /\/antora\/concept-demo\//.test(location.pathname)
    ? location.pathname.replace(/antora\/concept-demo\/.*$/, '') : null;
  function guideLink(key) {
    var page = CD.site && CD.site.guidePages && CD.site.guidePages[key];
    if (!page) return '';
    if (!HOSTED) return '<span class="guide-ref">Hands-on guide: page <code>' + esc(page.replace(/\.html$/, '')) + '</code></span>';
    return '<a class="btn" href="../modules/' + esc(page) + '" target="_blank" rel="noopener">Guide page</a>'
      + (SHOWROOM ? '<a class="btn" href="' + esc(SHOWROOM) + '" target="_blank" rel="noopener">Open Showroom</a>' : '');
  }
  function sideOf(k) { return (CD.sides && CD.sides[k]) || { label: k, actors: [] }; }

  /* ------------------------------------------------------------------ fit: a 1600 x 900 canvas scaled like a slide;
     narrow screens get the normal flowing layout instead */
  function fit() {
    var w = window.innerWidth, h = window.innerHeight;
    if (w < 900) {
      root.classList.remove('fit'); root.classList.add('narrow');
      stage.style.zoom = ''; stage.style.width = ''; stage.style.height = '';
      return;
    }
    var s = Math.min(w / 1600, h / 900);
    root.classList.remove('narrow'); root.classList.add('fit');
    stage.style.zoom = s; stage.style.width = (w / s) + 'px'; stage.style.height = (h / s) + 'px';
  }

  /* ------------------------------------------------------------------ routing */
  var RETIRED = /^(s\/[4-9]\d*|s\/\d{2,}|night|kill|c\/.*|cap.*|e\/.*|evidence.*|together.*|showcase.*)$/;
  function readHash() {
    var h = (location.hash || '').replace(/^#\/?/, '').replace(/\/+$/, '');
    var m;
    stopPlay();
    if (h === '') { state.route = 'overview'; }
    else if (h === 'scenes') { state.route = 'scenes'; }
    else if ((m = /^s\/([1-9])(?:\/(free|secured))?(?:\/(\d+))?$/.exec(h)) && +m[1] <= scenes().length) {
      state.route = 'scene'; state.scene = +m[1] - 1; state.side = m[2] || 'free';
      var n = (scenes()[state.scene].paths[state.side] || []).length;
      state.step = Math.max(0, Math.min(n - 1, m[3] ? +m[3] - 1 : 0));
    }
    else if (h === 'controls' || h === 'chain' || h === 'sources') { state.route = h; }
    else if (RETIRED.test(h)) { state.route = 'retired'; }
    else { state.route = 'missing'; }
    closeDrawer();
    render();
  }
  function sceneHash(i, side, step) { return '#/s/' + (i + 1) + '/' + side + (step ? '/' + (step + 1) : ''); }
  function go(hash) { if (location.hash === hash) readHash(); else location.hash = hash; }

  /* ------------------------------------------------------------------ navigation rail */
  function drawRail() {
    var current = state.route === 'scene' ? 'scenes' : state.route === 'overview' ? '' : state.route;
    rail.innerHTML = (CD.sections || []).map(function (s) {
      return '<a href="#/' + esc(s.route) + '"' + (s.route === current ? ' aria-current="page"' : '') + '>' + esc(s.label) + '</a>';
    }).join('');
  }

  /* ------------------------------------------------------------------ screens */
  function legend() {
    return '<div class="legend" aria-label="Evidence labels">'
      + ['code', 'run', 'unverified'].map(function (s) {
        return '<span class="badge ' + s + ' static">' + esc(label(s)) + '</span>';
      }).join('')
      + '<span class="legend-note">Every claim carries one label. Select a label to see its source.</span></div>';
  }

  function overview() {
    var s = CD.site || {};
    var o = CD.overview || { claims: [] };
    return '<section class="screen overview">'
      + '<div class="ov-main"><h1>' + esc(s.title || 'Concept demo') + '</h1>'
      + '<p class="lede">' + esc(s.lede) + '</p>'
      + '<ul class="questions">' + (s.questions || []).map(function (q) { return '<li>' + esc(q) + '</li>'; }).join('') + '</ul>'
      + '<p class="aside-text">' + esc(s.audience) + '</p>'
      + '<p class="aside-text">' + esc(s.notThis) + '</p>'
      + '<p class="actions"><a class="btn primary" href="#/scenes">Start with the three scenes</a>'
      + '<a class="btn" href="#/sources">All sources</a>' + guideLink('index') + '</p>'
      + legend() + '</div>'
      + '<div class="ov-facts"><h2>The situation</h2><ul class="facts">'
      + o.claims.map(function (id) {
        var c = claim(id);
        return c ? '<li><span>' + esc(c.text) + '</span>' + badge(id) + '</li>' : '<li>' + badge(id) + '</li>';
      }).join('') + '</ul></div></section>';
  }

  function sceneList() {
    return '<section class="screen list"><h1>Three scenes</h1>'
      + '<p class="lede">Each scene runs on the unsecured side, then the secured side. Step through it, or press play.</p>'
      + '<ol class="cards">' + scenes().map(function (sc, i) {
        return '<li><a class="card" href="' + sceneHash(i, 'free', 0) + '"><span class="card-num">Scene ' + esc(String.fromCharCode(65 + i)) + '</span>'
          + '<strong>' + esc(sc.title) + '</strong><span>' + esc(sc.question) + '</span></a></li>';
      }).join('') + '</ol>' + legend() + '</section>';
  }

  /* the path of one step: the side's actors in a row, the step's hops lit, and where it stops. A narrow screen gets
     the same path as text. */
  function pathText(st) {
    var hops = (st && st.hops) || [], end = hops[hops.length - 1];
    var lit = hops.filter(function (h) { return h !== 'x' && h !== '?'; });
    return 'Path: ' + lit.map(function (h) { return (CD.actors[h] || {}).label || h; }).join(' \u2192 ')
      + (end === 'x' ? ', where it stops' : end === '?' ? ', then it stops; where is not proven' : '')
      + (st && st.back ? '. ' + st.back.text : '');
  }
  function diagram(side, st) {
    var ids = sideOf(side).actors, W = 1540, H = 150, n = ids.length, gap = W / n, bw = Math.min(200, gap - 40);
    var hops = (st && st.hops) || [], end = hops[hops.length - 1];
    var lit = hops.filter(function (h) { return h !== 'x' && h !== '?'; });
    var x = function (i) { return gap * i + gap / 2; };
    var out = '<svg class="diagram" viewBox="0 0 ' + W + ' ' + H + '" role="img" aria-label="' + esc(pathText(st)) + '">';
    for (var i = 0; i < lit.length - 1; i++) {
      var a = ids.indexOf(lit[i]), b = ids.indexOf(lit[i + 1]);
      if (a < 0 || b < 0) continue;
      var x1 = x(a), x2 = x(b), y = 60, dir = x2 > x1 ? 1 : -1;
      out += '<path class="hop" d="M' + (x1 + dir * bw / 2) + ' ' + y + ' L' + (x2 - dir * (bw / 2 + 6)) + ' ' + y + '" marker-end="url(#arrow)"/>';
    }
    ids.forEach(function (id, k) {
      var a = CD.actors[id] || { label: id, role: '' }, on = lit.indexOf(id) >= 0, who = st && st.who === id;
      out += '<g class="actor ' + esc(a.kind || '') + (on ? ' on' : '') + (who ? ' who' : '') + '">'
        + '<rect x="' + (x(k) - bw / 2) + '" y="16" width="' + bw + '" height="88" rx="10"/>'
        + '<text class="a-label" x="' + x(k) + '" y="56">' + esc(a.label) + '</text>'
        + '<text class="a-role" x="' + x(k) + '" y="82">' + esc(shorten(a.role, Math.floor(bw / 7.4))) + '</text></g>';
    });
    // the stop sits in the gap after the last actor reached; its words go below, centred on that gap
    if ((end === 'x' || end === '?') && lit.length) {
      var li = ids.indexOf(lit[lit.length - 1]);
      if (li >= 0) {
        var gx = x(li) + gap / 2, r = Math.min(12, (gap - bw) / 2 - 3);
        out += end === 'x'
          ? '<g class="stop"><line x1="' + (gx - r) + '" y1="' + (60 - r) + '" x2="' + (gx + r) + '" y2="' + (60 + r) + '"/>'
            + '<line x1="' + (gx + r) + '" y1="' + (60 - r) + '" x2="' + (gx - r) + '" y2="' + (60 + r) + '"/>'
            + '<text x="' + gx + '" y="134">stops here</text></g>'
          : '<g class="unknown-stop"><text class="q" x="' + gx + '" y="70">?</text>'
            + '<text x="' + gx + '" y="134">stops; where is not proven</text></g>';
      }
    }
    if (st && st.back) {
      var bi = ids.indexOf(st.back.at);
      if (bi >= 0) out += '<g class="stop"><line x1="' + (x(bi) - 10) + '" y1="108" x2="' + (x(bi) + 10) + '" y2="124"/>'
        + '<line x1="' + (x(bi) + 10) + '" y1="108" x2="' + (x(bi) - 10) + '" y2="124"/>'
        + '<text x="' + x(bi) + '" y="144">' + esc(st.back.text) + '</text></g>';
    }
    out += '<defs><marker id="arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">'
      + '<path d="M0 0 L10 5 L0 10 z" class="arrowhead"/></marker></defs></svg>'
      + '<p class="path-text">' + esc(pathText(st)) + '</p>';
    return out;
  }
  function shorten(s, n) { s = String(s || ''); return s.length > n ? s.slice(0, n - 1) + '\u2026' : s; }

  var CALL_TEXT = { ok: 'called', refused: 'refused', blocked: 'result stopped', absent: 'not called' };
  var RECORD_TEXT = { committed: 'written', attempted: 'attempted', refused: 'refused', none: 'no change', unknown: 'expected, not seen' };

  function scene() {
    var sc = scenes()[state.scene];
    if (!sc) return missing();
    var steps = (sc.paths && sc.paths[state.side]) || [];
    if (!steps.length) {
      return '<section class="screen"><h1>' + esc(sc.title) + '</h1><p class="notice">This side of the scene has no steps yet.</p></section>';
    }
    var st = steps[state.step], level = weakest(st.claims);
    var who = CD.actors[st.who] || { label: st.who, role: '' };
    var sides = Object.keys(CD.sides || {});
    return '<section class="screen scene">'
      + '<div class="scene-head"><div><span class="kicker">Scene ' + esc(String.fromCharCode(65 + state.scene)) + '</span>'
      + '<h1>' + esc(sc.title) + '</h1><p class="question">' + esc(sc.question) + ' ' + badges(sc.claims) + '</p></div>'
      + '<div class="side-switch" role="group" aria-label="Side">' + guideLink(sc.id) + sides.map(function (k) {
        return '<a class="btn' + (k === state.side ? ' primary' : '') + '" href="' + sceneHash(state.scene, k, 0) + '"'
          + (k === state.side ? ' aria-current="true"' : '') + '>' + esc(sideOf(k).label) + '</a>';
      }).join('') + '</div></div>'
      + '<p class="side-note">' + esc(sideOf(state.side).note) + ' ' + badges(sideOf(state.side).claims) + '</p>'
      + diagram(state.side, st)
      + '<div class="scene-body">'
      + '<ol class="steps" aria-label="Steps">' + steps.map(function (s, i) {
        return '<li><a href="' + sceneHash(state.scene, state.side, i) + '"' + (i === state.step ? ' aria-current="step"' : '') + '>'
          + '<span class="step-num">' + (i + 1) + '</span>' + esc((CD.actors[s.who] || {}).label || s.who) + ': ' + esc(shorten(s.say, 56)) + '</a></li>';
      }).join('') + '</ol>'
      + '<div class="step">'
      + '<p class="who">' + esc(who.label) + ' <span>(' + esc(who.role) + ')</span></p>'
      + '<blockquote class="say">' + esc(st.say) + '</blockquote>'
      + (st.calls && st.calls.length ? '<ul class="chips" aria-label="Tool calls">' + st.calls.map(function (c) {
        return '<li class="chip ' + esc(c.result) + '"><code>' + esc(c.tool) + '</code>' + (c.times ? ' \u00d7' + esc(c.times) : '')
          + ' <span>' + esc(CALL_TEXT[c.result] || c.result) + '</span></li>';
      }).join('') + '</ul>' : '<p class="no-calls">No tool call.</p>')
      + (st.records && st.records.length ? '<ul class="records" aria-label="Records">' + st.records.map(function (r) {
        return '<li class="rec ' + esc(r.kind) + '"><strong>' + esc(r.id) + '</strong>: ' + esc(r.change)
          + ' <span class="rec-kind">' + esc(RECORD_TEXT[r.kind] || r.kind) + '</span></li>';
      }).join('') + '</ul>' : '')
      + '<p class="outcome ' + esc(level) + '"><span class="outcome-label">' + esc(label(level)) + '</span>' + esc(st.outcome) + '</p>'
      + '<p class="claims">' + badges(st.claims) + ' <button type="button" class="link" data-sources="step">Sources for this step</button></p>'
      + (st.inset ? '<div class="inset ' + esc(st.inset.status) + '"><h2>' + esc(st.inset.title) + ' <span class="badge ' + esc(st.inset.status) + ' static">'
        + esc(label(st.inset.status)) + '</span></h2><p>' + esc(st.inset.text) + '</p>'
        + (st.inset.example ? '<p class="example"><span class="illustrative">Example answer</span> ' + esc(st.inset.example) + '</p>' : '')
        + '<p class="claims">' + badges(st.inset.claims)
        + ' <button type="button" class="link" data-sources="inset">Sources for this card</button></p></div>' : '')
      + '</div></div>'
      + '<div class="player" role="group" aria-label="Player">'
      + '<button type="button" class="btn" data-act="prev"' + (state.step === 0 ? ' disabled' : '') + '>Previous</button>'
      + '<button type="button" class="btn primary" data-act="play">' + (state.playing ? 'Pause' : 'Play') + '</button>'
      + '<button type="button" class="btn" data-act="next"' + (state.step === steps.length - 1 ? ' disabled' : '') + '>Next</button>'
      + '<button type="button" class="btn" data-act="restart">Restart</button>'
      + '<span class="player-pos">Step ' + (state.step + 1) + ' of ' + steps.length + '</span>'
      + '<span class="keys">Keys: \u2190 \u2192 step, space play or pause, R restart, S switch side, Esc close sources</span>'
      + '</div></section>';
  }

  function placeholder(title, what) {
    return '<section class="screen"><h1>' + esc(title) + '</h1><p class="notice">' + esc(what) + '</p></section>';
  }
  function controls() {
    var list = CD.controls;
    if (!list || !list.length) return placeholder('Controls', 'The controls are not in this version of the data.');
    return '<section class="screen controls"><h1>' + esc(CD.controlsTitle || 'Controls') + '</h1>'
      + (CD.controlsLede ? '<p class="lede">' + esc(CD.controlsLede) + '</p>' : '')
      + '<ol class="control-grid">' + list.map(function (c, i) {
        return '<li class="control"><h2><span class="card-num">' + (i + 1) + '</span>' + esc(c.title) + '</h2>'
          + '<p>' + esc(c.what) + '</p>'
          + (c.limit ? '<p class="limit"><strong>Limit:</strong> ' + esc(c.limit) + '</p>' : '')
          + '<p class="claims">' + badges(c.claims) + '</p></li>';
      }).join('') + '</ol></section>';
  }
  function chain() {
    var list = CD.chain;
    if (!list || !list.length) return placeholder('One approval followed back', 'The evidence chain is not in this version of the data.');
    return '<section class="screen chain"><h1>' + esc(CD.chainTitle || 'One approval followed back') + '</h1>'
      + (CD.chainLede ? '<p class="lede">' + esc(CD.chainLede) + '</p>' : '')
      + '<ol class="links">' + list.map(function (e, i) {
        // the join to the next link is as strong as the next link's tie to this one (its joinClaims); none means code
        var next = list[i + 1], level = next && next.joinClaims && next.joinClaims.length ? weakest(next.joinClaims) : 'code';
        return '<li class="link-step"><div class="link-head"><span class="card-num">' + (i + 1) + '</span><h2>' + esc(e.title) + '</h2></div>'
          + '<p>' + esc(e.what) + '</p>'
          + (e.example ? '<p class="example"><span class="illustrative">Illustrative</span> ' + esc(e.example) + '</p>' : '')
          + (e.gap ? '<p class="gap"><strong>Gap:</strong> ' + esc(e.gap) + '</p>' : '')
          + '<p class="claims">' + badges(e.claims) + badges(e.joinClaims) + '</p>'
          + (i < list.length - 1 ? '<div class="join ' + esc(level) + '" aria-hidden="true"></div>' : '')
          + '</li>';
      }).join('') + '</ol></section>';
  }
  function ledger() {
    var all = CD.claims || [], f = state.filter;
    var shown = all.filter(function (c) { return f === 'all' || c.status === f; });
    var count = function (s) { return all.filter(function (c) { return c.status === s; }).length; };
    return '<section class="screen ledger"><h1>Sources</h1>'
      + '<p class="lede">Every claim on these pages, with its label. Paths are in the repository at revision <code>' + esc(CD.revision) + '</code>.</p>'
      + '<div class="filters" role="group" aria-label="Filter">' + [['all', 'All (' + all.length + ')'], ['code', label('code') + ' (' + count('code') + ')'],
        ['run', label('run') + ' (' + count('run') + ')'], ['unverified', label('unverified') + ' (' + count('unverified') + ')']].map(function (o) {
        return '<button type="button" class="btn' + (f === o[0] ? ' primary' : '') + '" data-filter="' + o[0] + '"' + (f === o[0] ? ' aria-pressed="true"' : ' aria-pressed="false"') + '>' + esc(o[1]) + '</button>';
      }).join('') + '</div>'
      + '<ul class="claim-list">' + shown.map(claimItem).join('') + '</ul></section>';
  }
  function claimItem(c) {
    return '<li class="claim-item" id="claim-' + esc(c.id) + '"><p><span class="badge ' + esc(c.status) + ' static">' + esc(label(c.status)) + '</span> '
      + esc(c.text) + '</p>'
      + (c.src && c.src.length ? '<ul class="src">' + c.src.map(function (s) {
        return '<li><code>' + esc(s.path) + (s.lines ? ':' + esc(s.lines) : '') + '</code>' + (s.symbol ? ' <span>' + esc(s.symbol) + '</span>' : '') + '</li>';
      }).join('') + '</ul>' : '')
      + (c.how ? '<p class="how"><strong>Run:</strong> ' + esc(c.how) + '</p>' : '')
      + (c.guide ? '<p class="how"><strong>Guide page:</strong> <code>' + esc(c.guide.split('/').pop()) + '</code></p>' : '')
      + (c.limit ? '<p class="how"><strong>Limit:</strong> ' + esc(c.limit) + '</p>' : '')
      + '<p class="claim-id">' + esc(c.id) + '</p></li>';
  }
  function retired() {
    return '<section class="screen"><h1>This part was retired</h1>'
      + '<p class="notice">This address belonged to an earlier version of the concept demo. Its scenarios are not part of the MSG service desk story.</p>'
      + '<p class="actions"><a class="btn primary" href="#/scenes">Go to the three scenes</a></p></section>';
  }
  function missing() {
    return '<section class="screen"><h1>Nothing here</h1><p class="notice">This address is not part of the concept demo.</p>'
      + '<p class="actions"><a class="btn primary" href="#/">Go to the overview</a></p></section>';
  }

  /* ------------------------------------------------------------------ drawer: the sources of a step, a card or one claim */
  var lastFocus = null;
  function openDrawer(ids, title) {
    lastFocus = document.activeElement;
    drawer.innerHTML = '<div class="drawer-head"><h2>' + esc(title) + '</h2><button type="button" class="btn" data-act="close">Close</button></div>'
      + '<ul class="claim-list">' + ids.map(function (id) { var c = claim(id); return c ? claimItem(c) : ''; }).join('') + '</ul>';
    drawer.hidden = false;
    var b = drawer.querySelector('[data-act="close"]'); if (b) b.focus();
  }
  function closeDrawer() {
    if (drawer.hidden) return;
    drawer.hidden = true; drawer.innerHTML = '';
    if (lastFocus && document.body.contains(lastFocus)) lastFocus.focus();
  }

  /* ------------------------------------------------------------------ player */
  function steps() { var sc = scenes()[state.scene]; return sc ? (sc.paths[state.side] || []) : []; }
  function setStep(i) { location.hash = sceneHash(state.scene, state.side, Math.max(0, Math.min(steps().length - 1, i))); }
  function stopPlay() { state.playing = false; if (timer) { clearTimeout(timer); timer = null; } }
  function schedule() {
    if (timer) clearTimeout(timer);
    timer = setTimeout(function () {
      timer = null;
      if (!state.playing || state.route !== 'scene') return;
      if (state.step >= steps().length - 1) { state.playing = false; render(); return; }
      var keep = true;
      history.replaceState(null, '', sceneHash(state.scene, state.side, state.step + 1));
      state.step++; render(); if (keep) schedule();
    }, reduceMotion ? STEP_MS * 1.5 : STEP_MS);
  }
  function togglePlay() {
    if (state.route !== 'scene') return;
    if (state.playing) { stopPlay(); render(); return; }
    if (state.step >= steps().length - 1) { history.replaceState(null, '', sceneHash(state.scene, state.side, 0)); state.step = 0; }
    state.playing = true; render(); schedule();
  }

  /* ------------------------------------------------------------------ render and events */
  function render() {
    drawRail();
    var html;
    switch (state.route) {
      case 'overview': html = overview(); break;
      case 'scenes': html = sceneList(); break;
      case 'scene': html = scene(); break;
      case 'controls': html = controls(); break;
      case 'chain': html = chain(); break;
      case 'sources': html = ledger(); break;
      case 'retired': html = retired(); break;
      default: html = missing();
    }
    app.innerHTML = html;
    var h1 = app.querySelector('h1');
    document.title = (h1 ? h1.textContent + ' \u2013 ' : '') + ((CD.site && CD.site.title) || 'Concept demo');
  }

  document.addEventListener('click', function (e) {
    var t = e.target.closest ? e.target.closest('[data-claim],[data-sources],[data-act],[data-filter]') : null;
    if (!t) return;
    if (t.hasAttribute('data-claim')) { var c = claim(t.getAttribute('data-claim')); if (c) openDrawer([c.id], label(c.status)); return; }
    if (t.hasAttribute('data-filter')) { state.filter = t.getAttribute('data-filter'); render(); return; }
    if (t.hasAttribute('data-sources')) {
      var st = steps()[state.step] || {};
      if (t.getAttribute('data-sources') === 'inset' && st.inset) openDrawer(st.inset.claims, st.inset.title);
      else openDrawer(st.claims || [], 'Sources for step ' + (state.step + 1));
      return;
    }
    switch (t.getAttribute('data-act')) {
      case 'close': closeDrawer(); break;
      case 'prev': stopPlay(); setStep(state.step - 1); break;
      case 'next': stopPlay(); setStep(state.step + 1); break;
      case 'play': togglePlay(); break;
      case 'restart': stopPlay(); setStep(0); break;
    }
  });

  document.addEventListener('keydown', function (e) {
    if (e.altKey || e.ctrlKey || e.metaKey) return;
    if (e.key === 'Escape') { closeDrawer(); return; }
    var tag = (e.target.tagName || '').toLowerCase();
    if (tag === 'input' || tag === 'textarea') return;
    if (state.route !== 'scene' || !drawer.hidden) return;
    if (e.key === 'ArrowRight') { stopPlay(); setStep(state.step + 1); e.preventDefault(); }
    else if (e.key === 'ArrowLeft') { stopPlay(); setStep(state.step - 1); e.preventDefault(); }
    else if (e.key === ' ' && tag !== 'button' && tag !== 'a') { togglePlay(); e.preventDefault(); }
    else if (e.key === 'r' || e.key === 'R') { stopPlay(); setStep(0); }
    else if (e.key === 's' || e.key === 'S') { location.hash = sceneHash(state.scene, state.side === 'free' ? 'secured' : 'free', 0); }
  });

  window.addEventListener('hashchange', readHash);
  window.addEventListener('resize', fit);
  fit();
  readHash();
})();
