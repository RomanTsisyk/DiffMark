(function () {
  'use strict';

  var state = { kind: null, text: '', mode: 'side-by-side', key: null, sidebar: true, ignoreWs: false, series: null, apply: null };
  var entries = [];      // sidebar rows that point into the page: { el, row }
  var pending = Promise.resolve();

  function post(msg) {
    try { window.webkit.messageHandlers.dm.postMessage(msg); } catch (e) { /* not in the app */ }
  }

  function make(tag, cls, text) {
    var e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text !== undefined) e.textContent = text;
    return e;
  }

  function slug(text, used) {
    var s = text.trim().toLowerCase()
      .replace(/[^\p{L}\p{N}\s_-]/gu, '')
      .replace(/\s/g, '-');
    var base = s, n = 1;
    while (used[s]) { s = base + '-' + n++; }
    used[s] = true;
    return s;
  }

  // ---------- "Viewed" marks: kept per file content, so a changed file is not viewed any more ----------

  var VIEWED_KEY = 'dm-viewed', VIEWED_MAX = 3000;
  var viewed = [];
  try { viewed = JSON.parse(localStorage.getItem(VIEWED_KEY)) || []; } catch (e) { /* first run */ }

  function hash(s) {
    var a = 0x811c9dc5, b = 5381;
    for (var i = 0; i < s.length; i++) {
      var c = s.charCodeAt(i);
      a = Math.imul(a ^ c, 0x01000193);
      b = (Math.imul(b, 33) + c) | 0;
    }
    return (a >>> 0).toString(36) + (b >>> 0).toString(36);
  }

  function setViewed(id, on) {
    viewed = viewed.filter(function (v) { return v !== id; });
    if (on) viewed.push(id);
    if (viewed.length > VIEWED_MAX) viewed = viewed.slice(-VIEWED_MAX);
    try { localStorage.setItem(VIEWED_KEY, JSON.stringify(viewed)); } catch (e) { /* private mode */ }
  }

  // ---------- Diff ----------

  function renderDiff(app) {
    entries = [];
    var parsed = DMPatch.parse(state.text);
    var files = parsed.files, hidden = 0;
    if (state.ignoreWs) {
      var f = DMPatch.ignoreWhitespace(files);
      files = f.files;
      hidden = f.hidden;
    }
    var wrap = make('div', 'dm-diff');
    var preamble = parsed.files.length ? parsed.preamble.join('\n').trim() : '';
    if (preamble) wrap.appendChild(make('pre', 'dm-header', preamble));
    if (state.ignoreWs) {
      wrap.appendChild(make('div', 'dm-note', 'Whitespace changes are hidden' +
        (hidden ? ', with ' + hidden + (hidden === 1 ? ' file' : ' files') + ' that had no other change.' : '.')));
    }
    var target = make('div');
    wrap.appendChild(target);
    app.appendChild(wrap);

    var ui = new Diff2HtmlUI(target, parsed.files.length ? DMPatch.toText(files) : state.text, {
      outputFormat: state.mode,
      drawFileList: true,
      fileListToggle: true,
      fileListStartVisible: false,
      fileContentToggle: false,
      matching: 'lines',
      diffStyle: 'word',
      synchronisedScroll: true,
      highlight: true,
      colorScheme: 'auto',
      renderNothingWhenEmpty: false
    });
    ui.draw();
    ui.highlightCode();

    var blocks = Array.from(target.querySelectorAll('.d2h-file-wrapper'));
    if (!blocks.length) {
      target.replaceChildren(make('div', 'dm-empty', hidden ? 'Only whitespace changes in this file.' : 'No changes found in this file.'));
    }
    var known = blocks.length === files.length;
    entries = blocks.map(function (el, i) {
      var nameEl = el.querySelector('.d2h-file-name');
      var file = known ? files[i] : null;
      var label = nameEl ? nameEl.textContent.trim() : 'File ' + (i + 1);
      var entry = { el: el, file: file, label: label, id: hash(label + '\n' + (file ? DMPatch.fileText(file) : el.textContent)) };
      entry.box = el.querySelector('.d2h-file-collapse-input');
      if (entry.box) {
        entry.box.closest('.d2h-file-collapse').style.display = 'flex';
        entry.box.addEventListener('change', function () { mark(entry, entry.box.checked, true); });
      }
      return entry;
    });
  }

  function mark(entry, on, save) {
    if (save) setViewed(entry.id, on);
    if (entry.box) {
      entry.box.checked = on;
      entry.box.closest('.d2h-file-collapse').classList.toggle('d2h-selected', on);
    }
    entry.el.querySelectorAll('.d2h-file-diff, .d2h-files-diff').forEach(function (d) { d.classList.toggle('d2h-d-none', on); });
    if (entry.row) entry.row.classList.toggle('viewed', on);
    updateProgress();
  }

  function updateProgress() {
    var p = document.getElementById('dm-progress');
    if (!p) return;
    var done = entries.filter(function (e) { return e.box && e.box.checked; }).length;
    p.textContent = done + ' / ' + entries.length + ' viewed';
  }

  // ---------- Markdown ----------

  function renderMarkdown(app) {
    var article = make('article', 'markdown-body');
    article.innerHTML = marked.parse(state.text, { gfm: true, breaks: false });
    app.appendChild(article);

    var used = {};
    entries = [];
    article.querySelectorAll('h1,h2,h3,h4,h5,h6').forEach(function (h) {
      if (!h.id) h.id = slug(h.textContent, used);
      var level = +h.tagName[1];
      if (level <= 3) entries.push({ el: h, label: h.textContent.trim(), level: level });
    });
    var diagrams = [];
    article.querySelectorAll('pre code').forEach(function (el) {
      if (el.classList.contains('language-mermaid')) { diagrams.push(el); return; }
      try { hljs.highlightElement(el); } catch (e) { /* unknown language */ }
    });
    article.querySelectorAll('input[type=checkbox]').forEach(function (c) { c.disabled = true; });
    if (diagrams.length) pending = drawDiagrams(diagrams);
  }

  // ---------- Mermaid: loaded only when a document has a diagram ----------

  var dark = window.matchMedia('(prefers-color-scheme: dark)');
  var mermaidLoad = null, svgCache = {}, svgCount = 0;

  function loadMermaid() {
    if (!mermaidLoad) {
      mermaidLoad = new Promise(function (resolve, reject) {
        var s = make('script');
        s.src = new URL('vendor/mermaid.min.js', location.href).href;
        s.onload = resolve;
        s.onerror = function () { mermaidLoad = null; reject(new Error('Cannot load Mermaid')); };
        document.head.appendChild(s);
      });
    }
    return mermaidLoad;
  }

  function place(code, svg) {
    var box = make('div', 'dm-mermaid');
    box.innerHTML = svg;
    if (code.parentElement && code.parentElement.isConnected) code.parentElement.replaceWith(box);
  }

  async function drawDiagrams(list) {
    var theme = dark.matches ? 'dark' : 'default';
    var todo = [];
    list.forEach(function (code) {
      var svg = svgCache[theme + code.textContent];
      if (svg) place(code, svg); else todo.push(code);
    });
    if (!todo.length) return;
    try { await loadMermaid(); } catch (e) { return; }
    mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', theme: theme, suppressErrorRendering: true });
    for (var i = 0; i < todo.length; i++) {
      var src = todo[i].textContent;
      try {
        var r = await mermaid.render('dm-mermaid-' + (++svgCount), src);
        svgCache[theme + src] = r.svg;
        place(todo[i], r.svg);
      } catch (e) {
        var pre = todo[i].parentElement;
        if (pre && pre.isConnected) pre.after(make('div', 'dm-mermaid-error', 'Mermaid: ' + String(e.message || e).split('\n')[0]));
      }
    }
  }

  dark.addEventListener('change', function () {
    if (state.kind === 'markdown' && document.querySelector('.dm-mermaid')) draw(true);
  });

  // ---------- Sidebar ----------

  function counts(add, del) {
    var c = make('span', 'dm-counts');
    if (add) c.appendChild(make('span', 'add', '+' + add));
    if (del) c.appendChild(make('span', 'del', '−' + del));
    return c;
  }

  var jumped = 0;

  function jump(entry) {
    entry.el.scrollIntoView({ block: 'start' });
    jumped = Date.now();
    highlight(entry);
  }

  function highlight(entry) {
    entries.forEach(function (e) { if (e.row) e.row.classList.toggle('current', e === entry); });
  }

  function fileRow(entry) {
    var row = make('div', 'dm-row dm-file');
    var slash = entry.label.indexOf('→') < 0 ? entry.label.lastIndexOf('/') : -1;
    var check = make('button', 'dm-check');
    check.title = 'Viewed';
    check.setAttribute('aria-label', 'Viewed: ' + entry.label);
    check.addEventListener('click', function (ev) { ev.stopPropagation(); mark(entry, !row.classList.contains('viewed'), true); });
    var text = make('button', 'dm-label');
    text.title = entry.label;
    text.appendChild(make('span', 'dm-name', entry.label.slice(slash + 1)));
    if (slash > 0) text.appendChild(make('span', 'dm-dir', entry.label.slice(0, slash)));
    text.addEventListener('click', function () { jump(entry); });
    row.append(check, text);
    if (entry.file) row.appendChild(counts(entry.file.add, entry.file.del));
    if (entry.box && entry.box.checked) row.classList.add('viewed');
    entry.row = row;
    return row;
  }

  function heading(title, extraId) {
    var h = make('div', 'dm-side-title', title);
    if (extraId) { var e = make('span', 'dm-side-extra'); e.id = extraId; h.appendChild(e); }
    return h;
  }

  function renderSidebar() {
    var side = document.getElementById('side');
    var y = side.scrollTop;
    side.replaceChildren();
    var useful = state.kind === 'diff' ? (state.series || entries.length > 1) : entries.length > 1;
    if (state.kind === 'text') useful = false;
    var show = state.sidebar && !!useful;
    side.hidden = !show;
    document.body.classList.toggle('has-side', show);
    if (!show) { entries.forEach(function (e) { e.row = null; }); return; }

    if (state.kind === 'markdown') {
      side.appendChild(heading('Contents'));
      var min = Math.min.apply(null, entries.map(function (e) { return e.level; }));
      entries.forEach(function (e) {
        var row = make('button', 'dm-row dm-heading l' + (e.level - min), e.label);
        row.title = e.label;
        row.addEventListener('click', function () { jump(e); });
        e.row = row;
        side.appendChild(row);
      });
    } else if (state.series) {
      renderSeries(side);
    } else {
      side.appendChild(heading('Files', 'dm-progress'));
      entries.forEach(function (e) { side.appendChild(fileRow(e)); });
    }
    side.scrollTop = y;
    spy();
  }

  function renderSeries(side) {
    var s = state.series, add = 0, del = 0;
    side.appendChild(heading(s.items.length + (s.items.length === 1 ? ' patch' : ' patches'), 'dm-progress'));
    s.items.forEach(function (it, i) {
      add += it.add; del += it.del;
      var row = make('button', 'dm-row dm-patch' + (i === s.selected ? ' selected' : ''));
      row.title = it.file;
      var text = make('span', 'dm-label');
      text.appendChild(make('span', 'dm-name', it.title));
      text.appendChild(make('span', 'dm-dir', it.file));
      var meta = counts(it.add, it.del);
      meta.prepend(make('span', 'files', it.files + (it.files === 1 ? ' file' : ' files')));
      text.appendChild(meta);
      row.appendChild(text);
      row.addEventListener('click', function () { if (i !== s.selected) post({ type: 'selectPatch', index: i }); });
      side.appendChild(row);
      if (i === s.selected) {
        var box = make('div', 'dm-nested');
        entries.forEach(function (e) { box.appendChild(fileRow(e)); });
        side.appendChild(box);
      }
    });
    var total = make('div', 'dm-total', 'Total');
    total.appendChild(counts(add, del));
    side.appendChild(total);
  }

  function spy() {
    if (!entries.length || !entries[0].row || Date.now() - jumped < 200) return;
    var cur = entries[0];
    for (var i = 0; i < entries.length; i++) {
      if (entries[i].el.getBoundingClientRect().top <= 80) cur = entries[i]; else break;
    }
    highlight(cur);
  }

  var spying = false;
  window.addEventListener('scroll', function () {
    if (spying) return;
    spying = true;
    requestAnimationFrame(function () { spying = false; spy(); });
  }, { passive: true });

  // ---------- Result of the apply check ----------

  function samePath(a, b) { return a === b || a.slice(a.indexOf('/') + 1) === b; }

  function renderBanner() {
    var b = document.getElementById('banner'), r = state.apply;
    b.replaceChildren();
    document.querySelectorAll('.dm-hunk-bad').forEach(function (e) { e.classList.remove('dm-hunk-bad'); });
    b.hidden = !r || state.kind !== 'diff';
    if (b.hidden) return;
    b.className = 'dm-banner ' + r.status;
    var top = make('div', 'dm-banner-top');
    top.appendChild(make('span', 'dm-banner-title', r.title));
    var change = make('button', 'dm-link', 'Change folder…');
    change.addEventListener('click', function () { post({ type: 'chooseRepo' }); });
    var close = make('button', 'dm-link', 'Close');
    close.addEventListener('click', function () { post({ type: 'closeApply' }); });
    top.append(change, close);
    b.append(top, make('div', 'dm-banner-sub', r.detail));
    (r.files || []).forEach(function (f) {
      var entry = entries.find(function (e) {
        return e.file && (samePath(e.file.newPath, f.path) || samePath(e.file.oldPath, f.path));
      });
      var line = make('div', 'dm-banner-file');
      var link = make('button', 'dm-link path', f.path);
      if (entry) link.addEventListener('click', function () { mark(entry, false, false); jump(entry); }); else link.disabled = true;
      line.append(link, make('span', '', f.message));
      var original = entry && DMPatch.parse(state.text).files.find(function (p) {
        return samePath(p.newPath, f.path) || samePath(p.oldPath, f.path);
      });
      (f.rejected || []).forEach(function (n) {
        var h = original && original.hunks[n - 1];
        var cell = h && Array.from(entry.el.querySelectorAll('.d2h-info')).find(function (c) {
          return c.textContent.trim().indexOf(h.header.split(' @@')[0]) === 0;
        });
        var btn = make('button', 'dm-hunk', 'Hunk ' + n);
        if (cell) {
          cell.closest('tr').classList.add('dm-hunk-bad');
          btn.addEventListener('click', function () { mark(entry, false, false); cell.scrollIntoView({ block: 'center' }); });
        } else btn.disabled = true;
        line.appendChild(btn);
      });
      b.appendChild(line);
    });
  }

  // ---------- Drawing ----------

  function draw(keepScroll) {
    var x = window.scrollX, y = window.scrollY;
    var app = document.getElementById('app');
    app.replaceChildren();
    entries = [];
    pending = Promise.resolve();
    try {
      if (state.kind === 'diff') renderDiff(app);
      else if (state.kind === 'markdown') renderMarkdown(app);
      else app.appendChild(make('pre', 'dm-text', state.text));
      renderSidebar();
      if (state.kind === 'diff') {
        entries.forEach(function (e) { if (viewed.indexOf(e.id) >= 0) mark(e, true, false); });
        updateProgress();
      }
      renderBanner();
    } catch (e) {
      app.replaceChildren(make('pre', 'dm-text', 'Render error: ' + e));
    }
    window.scrollTo(keepScroll ? x : 0, keepScroll ? y : 0);
  }

  window.DM = {
    render: function (p) {
      var sameDoc = state.key && state.key === p.key;
      state.kind = p.kind;
      state.text = p.text;
      state.mode = p.mode || state.mode;
      state.key = p.key;
      state.sidebar = p.sidebar !== false;
      state.ignoreWs = !!p.ignoreWhitespace;
      state.series = p.series || null;
      state.apply = p.apply || null;
      document.getElementById('dm-base').href = p.baseHref || '';
      draw(sameDoc);
    },
    setMode: function (mode) {
      if (state.mode === mode) return;
      state.mode = mode;
      if (state.kind === 'diff') draw(false);
    },
    setSidebar: function (on) { state.sidebar = on; renderSidebar(); updateProgress(); },
    setIgnoreWhitespace: function (on) {
      state.ignoreWs = on;
      if (state.kind === 'diff') draw(true);
    },
    setApply: function (r) {
      state.apply = r;
      renderBanner();
      if (r) window.scrollTo(0, 0);
    },
    // Resolves when diagrams and images are ready, for the PDF export.
    ready: async function () {
      await pending;
      await Promise.all(Array.from(document.images).map(function (i) { return i.decode().catch(function () {}); }));
      await document.fonts.ready;
      return true;
    }
  };

  document.addEventListener('click', function (ev) {
    var a = ev.target.closest && ev.target.closest('a[href^="#"]');
    if (!a) return;
    ev.preventDefault();
    var id = decodeURIComponent(a.getAttribute('href').slice(1));
    var el = document.getElementById(id) || document.querySelector('[name="' + CSS.escape(id) + '"]');
    if (el) el.scrollIntoView({ block: 'start' });
  }, true);
})();
