// SPDX-License-Identifier: MPL-2.0
// Gate for P1 step 1: shared schema + server conversions on the pinned Node 22 image. Synthetic content only.
// Run: apptainer exec --bind <addon>/sync:/sync --pwd /sync node22.sif node test/convert_fixtures.mjs
import * as Y from 'yjs';
import { htmlToUpdate, ydocToHtml, schemaIssues } from '../convert.bundle.mjs';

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

// 7c. room identity: deterministic, versioned (not the raw digest), clientID derived from it
const ra = htmlToUpdate('<p>A</p>'), rb = htmlToUpdate('<p>A</p>');
ok('roomId deterministic', ra.roomId === rb.roomId && /^[0-9a-f]{64}$/.test(ra.roomId));
ok('roomId is not the raw html digest', ra.roomId !== ra.digest);
ok('clientId derived from roomId', ra.clientId === 1 + (parseInt(ra.roomId.slice(0, 8), 16) % 2 ** 30));

// 7d. allow-list loss gate: unsupported STRUCTURE is flagged even when all its text survives
const flagged = (html, issue) => { const r = htmlToUpdate(html).report; return r.lossy && r.textLoss === 0 && r.unsupported.includes(issue); };
ok('alignment style flagged', flagged('<p style="text-align:right">Result</p>', 'p[style]'), JSON.stringify(htmlToUpdate('<p style="text-align:right">Result</p>').report));
ok('legacy align attribute flagged', flagged('<p align="center">Result</p>', 'p[align]'));
ok('definition list flagged', flagged('<dl><dt>term</dt><dd>definition</dd></dl>', 'dl'));
ok('sub/sup flagged', flagged('<p>H<sub>2</sub>O and x<sup>2</sup></p>', 'sub'));
ok('font/color flagged', flagged('<p><span style="color:red">red</span></p>', 'span[style]'));
ok('class flagged', flagged('<p class="text-right">x</p>', 'p[class]'));
ok('cell background flagged', flagged('<table><tbody><tr><td style="background:#ff0"><p>x</p></td></tr></tbody></table>', 'td[style]'));
ok('supported table attrs not flagged', !htmlToUpdate('<table style="min-width: 50px;"><colgroup><col style="min-width: 25px;"></colgroup><tbody><tr><td colspan="2" rowspan="1"><p>x</p></td></tr></tbody></table>').report.lossy);
ok('links with target/rel not flagged', !htmlToUpdate('<p><a href="https://example.org" target="_blank" rel="noopener noreferrer nofollow">l</a></p>').report.lossy);

// 7e. our own mirror (e.g. copied by task duplication) re-seeds WITHOUT needing approval
const mirror = roundTrip(rich + table + legacy);
ok('mirror output is not lossy when re-seeded', !htmlToUpdate(mirror).report.lossy, JSON.stringify(htmlToUpdate(mirror).report));

// 7f. tokens inside INLINE code stay literal (no mention, mark kept)
const ic = htmlToUpdate('<p><code>[@example~abc]</code></p>');
ok('inline-code token stays literal', !JSON.stringify(ic.json).includes('"mention"') && roundTrip('<p><code>[@example~abc]</code></p>').includes('<code>[@example~abc]</code>'), JSON.stringify(ic.json));
ok('inline-code token not lossy', !ic.report.lossy);

// 7g. stored-document compatibility check
ok('seeded doc is compatible', schemaIssues(docFrom(htmlToUpdate(rich + table + legacy).update)).length === 0);
{ const d = new Y.Doc(); const f = d.getXmlFragment('default'); const el = new Y.XmlElement('callout'); el.insert(0, [new Y.XmlText('x')]); f.insert(0, [el]);
  ok('unknown node type is reported', schemaIssues(d).includes('node:callout'), JSON.stringify(schemaIssues(d))); }
{ const d = new Y.Doc(); const f = d.getXmlFragment('default'); const p = new Y.XmlElement('paragraph'); p.setAttribute('align', 'right'); p.insert(0, [new Y.XmlText('x')]); f.insert(0, [p]);
  ok('unknown node attribute is reported', schemaIssues(d).includes('paragraph[align]'), JSON.stringify(schemaIssues(d))); }
{ const d = new Y.Doc(); const f = d.getXmlFragment('default'); const p = new Y.XmlElement('paragraph'); const t = new Y.XmlText(); t.insert(0, 'hi', { highlight: {} }); p.insert(0, [t]); f.insert(0, [p]);
  ok('unknown mark is reported', schemaIssues(d).includes('mark:highlight'), JSON.stringify(schemaIssues(d))); }
{ const d = new Y.Doc(); const f = d.getXmlFragment('default'); const li = new Y.XmlElement('listItem'); li.insert(0, [new Y.XmlText('x')]); f.insert(0, [li]);
  ok('content-rule violation is reported', schemaIssues(d).some((i) => i.startsWith('content:')), JSON.stringify(schemaIssues(d))); }

// 8. mirror is a fixed point (html -> doc -> html -> doc -> html)
const once = roundTrip(rich + table + legacy), twice = roundTrip(once);
ok('mirror round trip is stable', once === twice, `\n${once}\n${twice}`);

// 9. lossy text detection
const div = '<div><p>keep</p></div><details><summary>sum</summary>hidden text here</details>';
console.log('info details report', JSON.stringify(htmlToUpdate(div).report), roundTrip(div));

console.log(`SUMMARY: ${pass}/${pass + fail} passed`);
process.exit(fail ? 1 : 0);
