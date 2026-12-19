// Patch parsing and the "ignore whitespace" filter. No DOM access, so Node can test it.
(function (root) {
  'use strict';

  var HUNK = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/;
  var MAX_CELLS = 4000000;

  function parse(text) {
    var lines = text.split('\n');
    var files = [], preamble = [], cur = null, i = 0;

    function start(line) {
      cur = { head: [line], hunks: [], trail: [], oldPath: '', newPath: '', add: 0, del: 0, hasNames: false };
      files.push(cur);
    }

    while (i < lines.length) {
      var l = lines[i], m;
      if (/^(diff |Index: )/.test(l)) {
        if (cur && !cur.hunks.length && !cur.hasNames && cur.head[0].indexOf('Index: ') === 0) cur.head.push(l);
        else start(l);
        i++;
      } else if (l.indexOf('--- ') === 0 && i + 1 < lines.length && lines[i + 1].indexOf('+++ ') === 0) {
        if (!cur || cur.hunks.length || cur.hasNames) start(l); else cur.head.push(l);
        cur.head.push(lines[i + 1]);
        cur.hasNames = true;
        cur.oldPath = name(l);
        cur.newPath = name(lines[i + 1]);
        i += 2;
      } else if (cur && cur.hasNames && (m = HUNK.exec(l))) {
        var h = { header: l, lines: [] };
        var o = m[2] === undefined ? 1 : +m[2], n = m[4] === undefined ? 1 : +m[4];
        i++;
        while (i < lines.length && (o > 0 || n > 0 || lines[i][0] === '\\')) {
          var c = lines[i].replace(/\r$/, '') === '' ? ' ' : lines[i][0];
          if (c === '+') { n--; cur.add++; }
          else if (c === '-') { o--; cur.del++; }
          else if (c === ' ') { o--; n--; }
          else if (c !== '\\') break;
          h.lines.push(lines[i++]);
        }
        cur.hunks.push(h);
      } else {
        if (!cur) preamble.push(l);
        else if (cur.hunks.length) cur.trail.push(l);
        else cur.head.push(l);
        i++;
      }
    }
    return { preamble: preamble, files: files };
  }

  function name(line) {
    return line.slice(4).split('\t')[0].replace(/\r$/, '');
  }

  function bare(line) { return line.slice(1).replace(/\s+/g, ''); }

  // Pairs of [deleted, inserted] entries that differ only in whitespace, in order.
  function match(dels, inss) {
    var a = dels.map(function (e) { return bare(e[0]); });
    var b = inss.map(function (e) { return bare(e[0]); });
    var pairs = [], s = 0, ea = a.length, eb = b.length, tail = [];
    while (s < ea && s < eb && a[s] === b[s]) { pairs.push([s, s]); s++; }
    while (ea > s && eb > s && a[ea - 1] === b[eb - 1]) { ea--; eb--; tail.unshift([ea, eb]); }
    var n = ea - s, m = eb - s;
    if (n && m && n * m <= MAX_CELLS) {
      var w = m + 1, t = new Uint32Array((n + 1) * w), x, y;
      for (x = n - 1; x >= 0; x--) {
        for (y = m - 1; y >= 0; y--) {
          t[x * w + y] = a[s + x] === b[s + y]
            ? t[(x + 1) * w + y + 1] + 1
            : Math.max(t[(x + 1) * w + y], t[x * w + y + 1]);
        }
      }
      x = 0; y = 0;
      while (x < n && y < m) {
        if (a[s + x] === b[s + y]) { pairs.push([s + x, s + y]); x++; y++; }
        else if (t[(x + 1) * w + y] >= t[x * w + y + 1]) x++;
        else y++;
      }
    }
    return pairs.concat(tail);
  }

  function filterHunk(h) {
    var entries = [];
    h.lines.forEach(function (l) {
      if (l[0] === '\\' && entries.length) entries[entries.length - 1].push(l);
      else entries.push([l]);
    });
    var out = [], changed = false, i = 0;
    function emit(list) { list.forEach(function (e) { changed = true; out.push.apply(out, e); }); }
    while (i < entries.length) {
      var c = entries[i][0][0];
      if (c !== '-' && c !== '+') { out.push.apply(out, entries[i++]); continue; }
      var dels = [], inss = [];
      while (i < entries.length && (entries[i][0][0] === '-' || entries[i][0][0] === '+')) {
        (entries[i][0][0] === '-' ? dels : inss).push(entries[i]);
        i++;
      }
      var a = 0, b = 0;
      match(dels, inss).forEach(function (p) {
        emit(dels.slice(a, p[0])); emit(inss.slice(b, p[1]));
        out.push(' ' + inss[p[1]][0].slice(1));
        a = p[0] + 1; b = p[1] + 1;
      });
      emit(dels.slice(a)); emit(inss.slice(b));
    }
    return changed ? { header: h.header, lines: out } : null;
  }

  // Returns the files without whitespace-only changes, and how many files vanished.
  function ignoreWhitespace(files) {
    var hidden = 0, kept = [];
    files.forEach(function (f) {
      if (!f.hunks.length) { kept.push(f); return; }
      var hunks = f.hunks.map(filterHunk).filter(Boolean);
      if (!hunks.length) { hidden++; return; }
      var g = Object.assign({}, f, { hunks: hunks, add: 0, del: 0 });
      hunks.forEach(function (h) {
        h.lines.forEach(function (l) { if (l[0] === '+') g.add++; else if (l[0] === '-') g.del++; });
      });
      kept.push(g);
    });
    return { files: kept, hidden: hidden };
  }

  function fileText(f) {
    return f.head.concat.apply(f.head, f.hunks.map(function (h) { return [h.header].concat(h.lines); })).join('\n');
  }

  function toText(files) { return files.map(fileText).join('\n') + '\n'; }

  root.DMPatch = { parse: parse, ignoreWhitespace: ignoreWhitespace, toText: toText, fileText: fileText };
})(typeof window !== 'undefined' ? window : globalThis);
