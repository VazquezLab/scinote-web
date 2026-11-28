// SPDX-License-Identifier: MPL-2.0
// Gate for P1 step 1: shared schema + server conversions on the pinned Node 22 image. Synthetic content only.
// Run: apptainer exec --bind <addon>/sync:/sync --pwd /sync node22.sif node test/convert_fixtures.mjs
import * as Y from 'yjs';
import { htmlToUpdate, ydocToHtml } from '../convert.bundle.mjs';

let pass = 0, fail = 0;
const ok = (name, cond, detail = '') => { if (cond) pass++; else { fail++; console.log(`FAIL ${name} ${detail}`); } };
const docFrom = (update) => { const d = new Y.Doc(); Y.applyUpdate(d, update); return d; };
const roundTrip = (html) => ydocToHtml(docFrom(htmlToUpdate(html).update));

// 1. structure survives (headings, marks, nested lists, blockquote, code block, hr, link)
const rich = '<h1>Title</h1><h2>Sub</h2><p><strong>b</strong> <em>i</em> <s>s</s> <code>c</code> <u>u</u> <a href="https://example.org">l</a></p>'
  + '<ul><li><p>a</p><ul><li><p>a1</p></li></ul></li><li><p>b</p></li></ul><ol><li><p>one</p></li></ol>'
  + '<blockquote><p>q</p></blockquote><pre><code>x = 1 [@user~abc]</code></pre><hr>';
const r1 = roundTrip(rich);
for (const frag of ['<h1>Title</h1>', '<h2>Sub</h2>', '<strong>b</strong>', '<em>i</em>', '<s>s</s>', '<code>c</code>', '<u>u</u>', 'href="https://example.org"',
  '<ul><li><p>a</p><ul><li><p>a1</p></li></ul></li>', '<ol><li><p>one</p></li></ol>', '<blockquote><p>q</p></blockquote>', '<hr>'])
  ok(`rich keeps ${frag}`, r1.includes(frag), r1);
ok('token inside code block stays literal text', r1.includes('x = 1 [@user~abc]'), r1);
ok('rich not lossy', !htmlToUpdate(rich).report.lossy, JSON.stringify(htmlToUpdate(rich).report));

// 2. table
const table = '<table><tbody><tr><th><p>h1</p></th><th><p>h2</p></th></tr><tr><td><p>c1</p></td><td><p>c2</p></td></tr></tbody></table>';
const r2 = roundTrip(table);
ok('table kept', /<table/.test(r2) && r2.includes('<th') && r2.includes('c2'), r2);
ok('table not lossy', !htmlToUpdate(table).report.lossy);

// 3. legacy core tokens with REAL names -> mention nodes; names dropped; mirror emits fixed-label tokens
const legacy = '<p>Ask [@Jane Doe~a1B] about [#Plasmid pX330~rep_item~2jD] today</p>';
const c3 = htmlToUpdate(legacy);
const mentions = JSON.stringify(c3.json).match(/"type":"mention"[^}]*}/g) || [];
ok('two mention nodes', mentions.length === 2, JSON.stringify(c3.json));
ok('no names stored in the Yjs update', !Buffer.from(c3.update).toString('latin1').includes('Jane') && !Buffer.from(c3.update).toString('latin1').includes('pX330'));
const r3 = ydocToHtml(docFrom(c3.update));
ok('mirror uses core token text', r3.replace(/<[^>]+>/g, '').includes('Ask [@user~a1B] about [#item~rep_item~2jD] today'), r3);
ok('mirror has no generic chip text', !r3.includes('@person') && !r3.includes('@item<'), r3);

// 4. unsupported content is REPORTED, never silent
const img = '<p>before</p><p><img src="x.png" data-mce-token="1"></p><iframe src="https://example.org"></iframe><p>after</p>';
const c4 = htmlToUpdate(img);
ok('img/iframe flagged', c4.report.lossy && c4.report.unsupported.includes('img') && c4.report.unsupported.includes('iframe'), JSON.stringify(c4.report));
ok('text around unsupported kept', roundTrip(img).includes('before') && roundTrip(img).includes('after'));

// 5. dangerous markup does not survive into the mirror
const evil = '<p><a href="javascript:alert(1)">x</a><script>alert(2)</script><span onclick="alert(3)">y</span></p>';
const r5 = roundTrip(evil);
ok('no javascript: url', !/javascript:/i.test(r5), r5);
ok('no script/onclick', !/<script|onclick/i.test(r5), r5);

// 6. empty / whitespace
ok('empty -> empty paragraph', /^<p><\/p>$|^$/.test(roundTrip('')), roundTrip(''));
ok('empty not lossy', !htmlToUpdate('').report.lossy);

// 7. determinism: two initializers produce identical bytes; merging both does not duplicate
const a = htmlToUpdate(rich + legacy).update, b = htmlToUpdate(rich + legacy).update;
ok('seed bytes identical', Buffer.compare(Buffer.from(a), Buffer.from(b)) === 0);
const d = docFrom(a); Y.applyUpdate(d, b);
ok('merging two seeds does not duplicate', ydocToHtml(d) === ydocToHtml(docFrom(a)));

// 7b. different seeds -> different clientIDs (no struct collision)
const s1 = htmlToUpdate('<p>A</p>'), s2 = htmlToUpdate('<p>B</p>');
ok('different seeds use different clientIDs', s1.clientId !== s2.clientId, `${s1.clientId} ${s2.clientId}`);
ok('digest is sha256 hex', /^[0-9a-f]{64}$/.test(s1.digest));
const m = docFrom(s1.update); Y.applyUpdate(m, s2.update);
const mt = ydocToHtml(m);
ok('merging different seeds keeps both (no silent loss)', mt.includes('A') && mt.includes('B'), mt);

// 8. mirror is a fixed point (html -> doc -> html -> doc -> html)
const once = roundTrip(rich + table + legacy), twice = roundTrip(once);
ok('mirror round trip is stable', once === twice, `\n${once}\n${twice}`);

// 9. lossy text detection
const div = '<div><p>keep</p></div><details><summary>sum</summary>hidden text here</details>';
console.log('info details report', JSON.stringify(htmlToUpdate(div).report), roundTrip(div));

console.log(`SUMMARY: ${pass}/${pass + fail} passed`);
process.exit(fail ? 1 : 0);
