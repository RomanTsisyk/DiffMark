// node tests/patch.test.js — checks patch.js against real git output.
const fs = require('fs'), os = require('os'), path = require('path'), cp = require('child_process'), assert = require('assert');
require('../Resources/web/patch.js');
const P = globalThis.DMPatch;
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'diffmark-'));
const git = (args, input) => cp.spawnSync('git', args, { cwd: dir, input, encoding: 'utf8' });
const squash = s => s.replace(/[^\S\n]+/g, '');

let seed = 7, ran = 0;
const rnd = n => (seed = (seed * 48271) % 2147483647) % n;
const word = () => ['if (a) {', '}', 'val x = 1', 'return y', '', '-- sql comment', '++i', 'foo(bar)'][rnd(8)];

for (let t = 0; t < 400; t++) {
  const old = Array.from({ length: 5 + rnd(40) }, word);
  const now = [];
  for (const l of old) {
    const r = rnd(10);
    if (r === 0) continue;
    if (r === 1) now.push(word());
    if (r <= 3) now.push('    ' + l); else if (r === 4) now.push(word()); else now.push(l);
  }
  const a = old.join('\n') + (rnd(3) ? '\n' : ''), b = now.join('\n') + (rnd(3) ? '\n' : '');
  fs.writeFileSync(path.join(dir, 'a.txt'), a);
  fs.writeFileSync(path.join(dir, 'b.txt'), b);
  const diff = git(['diff', '--no-index', 'a.txt', 'b.txt']).stdout;
  if (!diff) continue;
  const parsed = P.parse(diff);
  assert.strictEqual(P.toText(parsed.files).trimEnd(), diff.trimEnd(), 'round trip');
  const f = P.ignoreWhitespace(parsed.files);
  if (f.hidden) { assert.strictEqual(squash(a).trimEnd(), squash(b).trimEnd()); continue; }
  // Apply the filtered hunks by line number; every context and removed line must match.
  const src = a.split('\n'), out = [];
  let at = 0;
  for (const h of f.files[0].hunks) {
    const m = /-(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))?/.exec(h.header);
    let o = m[2] === undefined ? 1 : +m[2], n = m[4] === undefined ? 1 : +m[4];
    while (at < +m[1] - 1) out.push(src[at++]);
    for (const l of h.lines) {
      if (l[0] === '\\') continue;
      if (l[0] !== '+') { assert.strictEqual(squash(src[at++]), squash(l.slice(1))); o--; }
      if (l[0] !== '-') { out.push(l.slice(1)); n--; }
    }
    assert.deepStrictEqual([o, n], [0, 0], 'hunk counts');
  }
  while (at < src.length) out.push(src[at++]);
  assert.strictEqual(squash(out.join('\n')).trimEnd(), squash(b).trimEnd(), 'same result');
  ran++;
  for (const h of f.files[0].hunks) for (const l of h.lines) assert.ok(/^[ +\\-]/.test(l));
}

const mail = fs.readFileSync(path.join(__dirname, '../docs/demo/cache-forecasts.patch'), 'utf8');
const m = P.parse(mail);
assert.ok(m.preamble.join('\n').includes('Subject:'));
const stat = git(['apply', '--numstat', '-'], mail).stdout.trim().split('\n').map(l => l.split('\t'));
assert.deepStrictEqual(m.files.map(x => [String(x.add), String(x.del)]), stat.map(x => x.slice(0, 2)));
fs.rmSync(dir, { recursive: true });
assert.ok(ran > 300);
console.log(`patch.js: OK (${ran} random diffs)`);
