(function () {
  'use strict';

  var state = { kind: null, text: '', mode: 'side-by-side', key: null };

  function post(msg) {
    try { window.webkit.messageHandlers.dm.postMessage(msg); } catch (e) { /* not in the app */ }
  }

  function escapeHtml(s) {
    return s.replace(/[&<>"]/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c];
    });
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

  function splitPatch(text) {
    var lines = text.split('\n');
    var start = -1;
    for (var i = 0; i < lines.length; i++) {
      var l = lines[i];
      if (l.indexOf('diff --git ') === 0 || l.indexOf('Index: ') === 0 ||
          (l.indexOf('--- ') === 0 && i + 1 < lines.length && lines[i + 1].indexOf('+++ ') === 0)) {
        start = i;
        break;
      }
    }
    if (start <= 0) return { header: '', diff: text };
    return { header: lines.slice(0, start).join('\n').trim(), diff: lines.slice(start).join('\n') };
  }

  function renderDiff(app) {
    var parts = splitPatch(state.text);
    var wrap = document.createElement('div');
    wrap.className = 'dm-diff';
    if (parts.header) {
      var h = document.createElement('pre');
      h.className = 'dm-header';
      h.textContent = parts.header;
      wrap.appendChild(h);
    }
    var target = document.createElement('div');
    wrap.appendChild(target);
    app.appendChild(wrap);

    var ui = new Diff2HtmlUI(target, parts.diff, {
      outputFormat: state.mode,
      drawFileList: true,
      fileListToggle: true,
      fileListStartVisible: false,
      fileContentToggle: true,
      matching: 'lines',
      diffStyle: 'word',
      synchronisedScroll: true,
      highlight: true,
      colorScheme: 'auto',
      renderNothingWhenEmpty: false
    });
    ui.draw();
    ui.highlightCode();

    if (!target.querySelector('.d2h-file-wrapper')) {
      target.innerHTML = '<div class="dm-empty">No changes found in this file.</div>';
    }
  }

  function renderMarkdown(app) {
    var article = document.createElement('article');
    article.className = 'markdown-body';
    article.innerHTML = marked.parse(state.text, { gfm: true, breaks: false });
    app.appendChild(article);

    var used = {};
    article.querySelectorAll('h1,h2,h3,h4,h5,h6').forEach(function (h) {
      if (!h.id) h.id = slug(h.textContent, used);
    });
    article.querySelectorAll('pre code').forEach(function (el) {
      try { hljs.highlightElement(el); } catch (e) { /* unknown language */ }
    });
    article.querySelectorAll('input[type=checkbox]').forEach(function (c) { c.disabled = true; });
  }

  function renderText(app) {
    var pre = document.createElement('pre');
    pre.className = 'dm-text';
    pre.innerHTML = escapeHtml(state.text);
    app.appendChild(pre);
  }

  function draw(keepScroll) {
    var x = window.scrollX, y = window.scrollY;
    var app = document.getElementById('app');
    app.innerHTML = '';
    try {
      if (state.kind === 'diff') renderDiff(app);
      else if (state.kind === 'markdown') renderMarkdown(app);
      else renderText(app);
    } catch (e) {
      app.innerHTML = '<pre class="dm-text">Render error: ' + escapeHtml(String(e)) + '</pre>';
      post({ type: 'error', message: String(e) });
    }
    if (keepScroll) window.scrollTo(x, y);
  }

  window.DM = {
    render: function (p) {
      var sameDoc = state.key && state.key === p.key;
      state.kind = p.kind;
      state.text = p.text;
      state.mode = p.mode || state.mode;
      state.key = p.key;
      document.getElementById('dm-base').href = p.baseHref || '';
      draw(sameDoc);
    },
    setMode: function (mode) {
      if (state.mode === mode) return;
      state.mode = mode;
      if (state.kind === 'diff') draw(false);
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

  document.addEventListener('DOMContentLoaded', function () { post({ type: 'ready' }); });
})();
