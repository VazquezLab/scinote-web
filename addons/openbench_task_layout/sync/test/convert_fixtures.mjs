// SPDX-License-Identifier: MPL-2.0
// Gate for P1 step 1: shared schema + server conversions on the pinned Node 22 image. Synthetic content only.
// Run: apptainer exec --bind <addon>/sync:/sync --pwd /sync node22.sif node test/convert_fixtures.mjs
import * as Y from 'yjs';
import { htmlToUpdate, ydocToHtml, schemaIssues, mentionedUsers, restoredState, canonApi as canonMod, SCHEMA_FP, COMPATIBLE_SCHEMA_FPS } from '../convert.bundle.mjs';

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

// 4. unsupported content is REPORTED, never silent; images are supported now (token kept, stored src never kept)
const img = '<p>before</p><p><img src="x.png" data-mce-token="1"></p><iframe src="https://example.org"></iframe><p>after</p>';
const c4 = htmlToUpdate(img);
ok('iframe flagged (image supported)', c4.report.lossy && c4.report.unsupported.includes('iframe') && !c4.report.unsupported.includes('img'), JSON.stringify(c4.report));
ok('text around unsupported kept', roundTrip(img).includes('before') && roundTrip(img).includes('after'));
const tokImg = roundTrip('<p><img src="/rails/active_storage/blobs/secret.png" data-mce-token="2jA" alt="gel" width="320"></p>');
ok('token image keeps its token, never the stored src', tokImg.includes('data-mce-token="2jA"') && !tokImg.includes('secret.png'), tokImg);
ok('token image written with src="" (as core stores it), never a data: URI', /<img[^>]*src=""/.test(tokImg) && !/data:/.test(tokImg), tokImg);
ok('a data: image is never kept (core would extract it into a new attachment on every save)', htmlToUpdate('<p><img src="data:image/png;base64,iVBORw0KGgo="></p>').report.lossy && !roundTrip('<p><img src="data:image/png;base64,iVBORw0KGgo="></p>').includes('data:'));
ok('core-saved token image (src="" + img-responsive) re-seeds lossless', !htmlToUpdate('<p><img src="" data-mce-token="2jA" class="img-responsive" alt="gel"></p>').report.lossy, JSON.stringify(htmlToUpdate('<p><img src="" data-mce-token="2jA" class="img-responsive" alt="gel"></p>').report));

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

// 7d. SciNote's own formats are LOSSLESS now; anything else is still flagged even when its text survives
const lossless = (html) => { const r = htmlToUpdate(html).report; return !r.lossy; };
const flagged = (html, issue) => { const r = htmlToUpdate(html).report; return r.lossy && r.textLoss === 0 && (!issue || r.unsupported.includes(issue)); };
ok('alignment lossless', lossless('<p style="text-align: right;">Result</p>'), JSON.stringify(htmlToUpdate('<p style="text-align: right;">Result</p>').report));
ok('sub/sup lossless', lossless('<p>H<sub>2</sub>O and x<sup>2</sup></p>'));
ok('text color lossless', lossless('<p><span style="color: rgb(224, 62, 45);">red</span></p>'));
ok('cell background lossless', lossless('<table><tbody><tr><td style="background-color: #ff0;"><p>x</p></td></tr></tbody></table>'));
ok('legacy align attribute flagged', flagged('<p align="center">Result</p>', 'p[align]'));
ok('definition list flagged', flagged('<dl><dt>term</dt><dd>definition</dd></dl>', 'dl'));
ok('font family flagged', flagged('<p><span style="font-family: Courier;">x</span></p>', 'span[style]'));
ok('class flagged', flagged('<p class="text-right">x</p>', 'p[class]'));
ok('unknown block style flagged', flagged('<p style="line-height: 3;">x</p>', 'p[style]'));
ok('supported table attrs not flagged', lossless('<table style="min-width: 50px;"><colgroup><col style="min-width: 25px;"></colgroup><tbody><tr><td colspan="2" rowspan="1"><p>x</p></td></tr></tbody></table>'), JSON.stringify(htmlToUpdate('<table style="min-width: 50px;"><colgroup><col style="min-width: 25px;"></colgroup><tbody><tr><td colspan="2" rowspan="1"><p>x</p></td></tr></tbody></table>').report));
ok('links with target/rel not flagged', lossless('<p><a href="https://example.org" target="_blank" rel="noopener noreferrer nofollow">l</a></p>'));

// 7d2. REAL TinyMCE output (generated from SciNote's TinyMCE 6.8.6 plugin set): every format converts losslessly
import { readFileSync } from 'node:fs';
const tiny = JSON.parse(readFileSync(new URL('./tinymce_fixtures.json', import.meta.url), 'utf8'));
for (const [name, html] of Object.entries(tiny)) {
  if (name.startsWith('_')) continue;
  const r = htmlToUpdate(html).report;
  ok(`TinyMCE ${name}: lossless`, !r.lossy, JSON.stringify(r));
  ok(`TinyMCE ${name}: mirror re-seeds lossless + stable`, !htmlToUpdate(roundTrip(html)).report.lossy && roundTrip(roundTrip(html)) === roundTrip(html));
}

// 7d2b. links that are also fragment targets keep their id; an uppercase DATA: image is not kept; a data: image in Yjs state is rejected
ok('link id kept (lossless)', !htmlToUpdate('<p><a href="https://example.org" id="ref1">x</a></p>').report.lossy && roundTrip('<p><a href="https://example.org" id="ref1">x</a></p>').includes('id="ref1"'));
ok('EMPTY linked anchor (href + id, no text) is flagged, never silently dropped', htmlToUpdate('<p><a href="#x" id="t1"></a>text</p>').report.lossy);
ok('uppercase DATA: image not kept', !roundTrip('<p><img src="DATA:image/png;base64,iVBORw0KGgo="></p>').toLowerCase().includes('data:'));
{ const d = new Y.Doc(); const f = d.getXmlFragment('default'); const p = new Y.XmlElement('paragraph'); const im = new Y.XmlElement('image'); im.setAttribute('src', 'data:image/png;base64,AAAA'); p.insert(0, [im]); f.insert(0, [p]);
  ok('data: image in Yjs state is rejected before saving', schemaIssues(d).includes('image[src=data:]'), JSON.stringify(schemaIssues(d))); }

// 7d4. checklists written by the earlier Toast UI pane are lossless; the checked state is meaningful
const toastChecklist = '<ul><li class="task-list-item checked"><p>Weigh 30 mg tissue</p></li><li class="task-list-item"><p>Record RIN</p></li></ul>';
ok('Toast UI checklist lossless', !htmlToUpdate(toastChecklist).report.lossy, JSON.stringify(htmlToUpdate(toastChecklist).report));
ok('Toast UI checklist keeps checked state in the mirror', roundTrip(toastChecklist).includes('class="task-list-item checked"') && roundTrip(toastChecklist).includes('class="task-list-item"'), roundTrip(toastChecklist));
ok('checked vs unchecked is a meaningful difference', (() => { const { canon: c, canonDiff: d } = canonMod; return d(c('<ul><li class="task-list-item checked"><p>a</p></li></ul>'), c('<ul><li class="task-list-item"><p>a</p></li></ul>')) !== null; })());

// 7d3. the result comparison catches what the allow-list cannot: same tags, different meaning
ok('reordered/changed content detected by canon', (() => { const { canon: c, canonDiff: d } = canonMod; return d(c('<p>ab</p>'), c('<p>ba</p>')) !== null && d(c('<p>a  b</p>'), c('<p>a b</p>')) === null && d(c('<pre>a  b</pre>'), c('<pre>a b</pre>')) !== null; })());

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

// 7h. mentioned users come from mention NODES only (a token inside code is text)
ok('mentionedUsers: nodes only, users only, unique', JSON.stringify(mentionedUsers(docFrom(htmlToUpdate('<p>[@A~a1B] and [@A~a1B] and [#I~rep_item~2jD]</p><pre><code>[@B~zz9]</code></pre><p><code>[@C~cc1]</code></p>').update))) === '["a1B"]');

// 8. mirror is a fixed point (html -> doc -> html -> doc -> html)
const once = roundTrip(rich + table + legacy), twice = roundTrip(once);
ok('mirror round trip is stable', once === twice, `\n${once}\n${twice}`);

// 9. lossy text detection
const div = '<div><p>keep</p></div><details><summary>sum</summary>hidden text here</details>';
console.log('info details report', JSON.stringify(htmlToUpdate(div).report), roundTrip(div));

// 10. schema v3: Critical / Pause callouts (class-based mirror that survives core's sanitizer: div/p + class are kept, details is not)
const firstKind = (u) => docFrom(u).getXmlFragment('default').get(0).getAttribute('kind');
const crit = '<div class="obt-callout obt-callout--critical"><p class="obt-callout__label">Critical point</p><p class="obt-callout__summary">RNA</p><div class="obt-callout__content"><p>Keep RNA on ice [@user~a1B] H<sub>2</sub>O</p><ul><li><p>no RNase</p></li></ul></div></div>';
const pause = '<div class="obt-callout obt-callout--pause"><p class="obt-callout__label">Pause point</p><p class="obt-callout__summary">Freeze at <strong>-20 °C</strong></p><div class="obt-callout__content"><p>Can freeze overnight</p></div></div>';
const plain = '<div class="obt-callout"><p class="obt-callout__summary">Note</p><div class="obt-callout__content"><p>x</p></div></div>';
for (const [name, html, kind] of [['critical', crit, 'critical'], ['pause', pause, 'pause'], ['plain', plain, null]]) {
  const c = htmlToUpdate(html);
  ok(`callout ${name}: lossless`, !c.report.lossy, JSON.stringify(c.report));
  const mir = ydocToHtml(docFrom(c.update)).replace(/<span data-type="mention" data-kind="(\w+)" data-id="(\w+)">(\[[^\]]+\])<\/span>/g, '$3');   // (mention wrapper: data-* is dropped by core)
  ok(`callout ${name}: mirror identical`, mir === html + '<p></p>', mir);
  ok(`callout ${name}: schemaIssues clean`, schemaIssues(docFrom(c.update)).length === 0);
  ok(`callout ${name}: kind ${kind}`, (firstKind(c.update) ?? null) === kind, String(firstKind(c.update)));
}
ok('mention inside a callout stays a mention', JSON.stringify(htmlToUpdate(crit).json).includes('"type":"mention","attrs":{"kind":"user","id":"a1B"}'));
// strict shape: anything but summary + content in order is reported, never silently "fixed"
for (const [name, html] of [
  ['missing content wrapper', '<div class="obt-callout obt-callout--critical"><p class="obt-callout__summary">C</p><p>x</p></div>'],
  ['duplicate summary', '<div class="obt-callout obt-callout--critical"><p class="obt-callout__summary">C</p><p class="obt-callout__summary">D</p><div class="obt-callout__content"><p>x</p></div></div>'],
  ['reordered', '<div class="obt-callout obt-callout--pause"><div class="obt-callout__content"><p>x</p></div><p class="obt-callout__summary">P</p></div>'],
  ['unknown modifier', '<div class="obt-callout obt-callout--danger"><p class="obt-callout__summary">C</p><div class="obt-callout__content"><p>x</p></div></div>'],
  ['native details', '<details><summary>s</summary><p>t</p></details>']])
  ok(`callout ${name}: reported lossy`, htmlToUpdate(html).report.lossy, JSON.stringify(htmlToUpdate(html).report));
// what core's sanitizer stores is the same markup (probe: Sanitize RELAXED + core config keeps it byte for byte) -> reseed = same doc
ok('callout mirror reseeds to the same document', JSON.stringify(htmlToUpdate(ydocToHtml(docFrom(htmlToUpdate(crit + pause).update))).json) === JSON.stringify(htmlToUpdate(crit + pause).json));
// an invalid kind (only a tampered client can write one) reads as null EVERYWHERE, like an invalid mention renders as nothing
{
  const d = docFrom(htmlToUpdate(crit).update);
  d.getXmlFragment('default').get(0).setAttribute('kind', 'user');
  const m = ydocToHtml(d);
  ok('invalid kind mirrors as a plain callout (no label)', m.startsWith('<div class="obt-callout"><p class="obt-callout__summary">'), m);
  ok('invalid kind: reseed lossless with kind null', !htmlToUpdate(m).report.lossy && (firstKind(htmlToUpdate(m).update) ?? null) === null);
  ok('invalid kind: no schema lock', schemaIssues(d).length === 0);
  const rs = restoredState(Y.encodeStateAsUpdate(d));
  ok('invalid kind: restore works and shows the same', rs.issues.length === 0 && rs.html === m, JSON.stringify(rs.issues));
}
ok('empty title keeps the generated label', ydocToHtml(docFrom(htmlToUpdate('<div class="obt-callout obt-callout--pause"><p class="obt-callout__label">Pause point</p><p class="obt-callout__summary"></p><div class="obt-callout__content"><p>x</p></div></div>').update)).startsWith('<div class="obt-callout obt-callout--pause"><p class="obt-callout__label">Pause point</p><p class="obt-callout__summary"></p>'));
ok('a label that disagrees with the kind is reported', htmlToUpdate('<div class="obt-callout obt-callout--critical"><p class="obt-callout__label">Pause point</p><p class="obt-callout__summary">t</p><div class="obt-callout__content"><p>x</p></div></div>').report.lossy);
ok('the label never becomes content', !JSON.stringify(htmlToUpdate(crit).json).includes('Critical point'));
ok('font sizes / families still outside the allow-list (deferred)', htmlToUpdate('<p><span style="font-size: 0.875em">x</span></p>').report.lossy);
ok('language-tagged code block reseeds lossless (v22 bug 3)', !htmlToUpdate('<pre><code class="language-python">print(1)</code></pre>').report.lossy, JSON.stringify(htmlToUpdate('<pre><code class="language-python">print(1)</code></pre>').report));
ok('language class on inline code is still unsupported', htmlToUpdate('<p><code class="language-python">x</code></p>').report.lossy);
const once3 = roundTrip(crit + pause + plain), twice3 = roundTrip(once3);
ok('v3 mirror is a fixed point', once3 === twice3, `\n${once3}\n${twice3}`);
ok('schema v2 fingerprint listed as compatible', COMPATIBLE_SCHEMA_FPS.includes('6cf854d19eb6d40b') && SCHEMA_FP !== '6cf854d19eb6d40b');

// 12. rollout: a Yjs state WRITTEN BY THE SCHEMA-v2 CONVERTER (fixtures/v2_state.json, generated with the pre-change bundle) opens,
// mirrors identically and restores under v3
{
  const v2 = JSON.parse(readFileSync(new URL('./fixtures/v2_state.json', import.meta.url), 'utf8'));
  const d = docFrom(Buffer.from(v2.state, 'base64'));
  ok('v2 state: fingerprint listed compatible', COMPATIBLE_SCHEMA_FPS.includes(v2.fp));
  ok('v2 state: no schema issues under v3', schemaIssues(d).length === 0, JSON.stringify(schemaIssues(d)));
  ok('v2 state: v3 mirror identical to the v2 mirror', ydocToHtml(d) === v2.mirror, `\n${ydocToHtml(d)}\n${v2.mirror}`);
  const rs = restoredState(Buffer.from(v2.state, 'base64'));
  ok('v2 state: restorable under v3', rs.issues.length === 0 && rs.html === v2.mirror, JSON.stringify(rs.issues));
}
// 13. a callout title is TEXT only: token-shaped text stays literal (never a mention node, which the title cannot hold)
{
  const t = '<div class="obt-callout obt-callout--critical"><p class="obt-callout__label">Critical point</p><p class="obt-callout__summary">[@user~a1B]</p><div class="obt-callout__content"><p>[@user~a1B]</p></div></div>';
  const c = htmlToUpdate(t);
  ok('token in a callout title: lossless and schema-valid', !c.report.lossy && schemaIssues(docFrom(c.update)).length === 0, JSON.stringify(c.report) + JSON.stringify(schemaIssues(docFrom(c.update))));
  const j = JSON.stringify(c.json);
  ok('token in a callout title stays text; in the content it is a mention', j.includes('"type":"detailsSummary","content":[{"type":"text","text":"[@user~a1B]"}]') && j.includes('"type":"mention"'), j);
}

// 14. schema v4: science blocks (plan-v35..v38). Mirror shape: div.obt-block--<kind> > p.obt-block__title + pre.obt-block__data
{
  const e = (t) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  const blk = (kind, title, data) => `<div class="obt-block obt-block--${kind}"><p class="obt-block__title">${title}</p><pre class="obt-block__data">${e(data)}</pre></div>`;
  const view = '{"name":"Overview","zoom":1.25,"pan":{"x":10,"y":-5.5},"positions":{"a":{"x":1,"y":2},"b":{"x":30,"y":4}}}';
  const net = `{"format":"obt-network/1","elements":[{"data":{"id":"a","label":"Gene A"}},{"data":{"id":"b"}},{"data":{"id":"ab","source":"a","target":"b"}}],"views":[{"id":"vone0000000","data":${view}},{"id":"vtwo0000000","data":${view}}],"lastView":"vtwo0000000"}`;
  const B = {
    structure: blk('structure', 'Protein structure 1CRN (cartoon)', '{"pdbId":"1CRN","style":"cartoon"}'),
    structureEmpty: blk('structure', 'Protein structure (no PDB ID)', '{"pdbId":null,"style":"cartoon"}'),
    timer: blk('timer', 'Timer: Incubate at 37 °C — 30 min', '{"id":"tabcdefghij","label":"Incubate at 37 °C","seconds":1800}'),
    timerEmpty: blk('timer', 'Timer — 1 min', '{"id":null,"label":"","seconds":60}'),
    alignment: blk('alignment', 'Sequence alignment: 2 sequences, 8 columns', '>seq_one synthetic\nACGT--GT\n>seq_two\nACGTTTGT'),
    alignmentEmpty: blk('alignment', 'Sequence alignment (empty)', ''),
    network: blk('network', 'Network: 2 nodes, 1 edge (2 saved views)', net),
    networkEmpty: blk('network', 'Network: 0 nodes, 0 edges', '{"format":"obt-network/1","elements":[],"views":[],"lastView":null}')
  };
  const TYPE = { structure: 'obtStructure', timer: 'obtTimer', alignment: 'obtAlignment', network: 'obtNetwork' };
  for (const [name, html] of Object.entries(B)) {
    const c = htmlToUpdate(`<p>before</p>${html}<p>after</p>`);
    ok(`block ${name}: lossless`, !c.report.lossy, JSON.stringify(c.report));
    ok(`block ${name}: a block node`, c.json.content[1]?.type === TYPE[name.replace(/Empty$/, '')], JSON.stringify(c.json.content[1]).slice(0, 200));
    const d = docFrom(c.update), m = ydocToHtml(d);
    ok(`block ${name}: mirror identical`, m === `<p>before</p>${html}<p>after</p>`, m);
    ok(`block ${name}: schemaIssues clean`, schemaIssues(d).length === 0, JSON.stringify(schemaIssues(d)));
    const rs = restoredState(Y.encodeStateAsUpdate(d));
    ok(`block ${name}: restorable`, rs.issues.length === 0 && rs.html === m, JSON.stringify(rs.issues));
    ok(`block ${name}: reseed same document`, JSON.stringify(htmlToUpdate(m).json) === JSON.stringify(c.json));
  }
  ok('network views are child nodes with their ids', JSON.stringify(htmlToUpdate(B.network).json).includes('"type":"obtNetworkView","attrs":{"viewId":"vone0000000","data":"{\\"name\\":\\"Overview\\"'));
  const all = Object.values(B).join(''), once = roundTrip(all);
  ok('v4 mirror is a fixed point', once === roundTrip(once));
  // strict: anything but the exact shape, title and data is not a block (lossy, reported)
  for (const [name, html] of [
    ['title mismatch', blk('structure', 'Protein structure 1CRN', '{"pdbId":"1CRN","style":"cartoon"}')],
    ['lower-case id', blk('structure', 'Protein structure 1CRN (cartoon)', '{"pdbId":"1crn","style":"cartoon"}')],
    ['extra key', blk('structure', 'Protein structure 1CRN (cartoon)', '{"pdbId":"1CRN","style":"cartoon","x":1}')],
    ['invalid JSON', blk('timer', 'Timer — 1 min', '{"id":null,"label":"",')],
    ['pretty JSON', blk('structure', 'Protein structure 1CRN (cartoon)', '{"pdbId": "1CRN", "style": "cartoon"}')],
    ['missing title', '<div class="obt-block obt-block--structure"><pre class="obt-block__data">{"pdbId":"1CRN","style":"cartoon"}</pre></div>'],
    ['extra element', blk('structure', 'Protein structure 1CRN (cartoon)', '{"pdbId":"1CRN","style":"cartoon"}').replace('</pre>', '</pre><p>x</p>')],
    ['extra attribute', blk('structure', 'Protein structure 1CRN (cartoon)', '{"pdbId":"1CRN","style":"cartoon"}').replace('class="obt-block obt-block--structure"', 'class="obt-block obt-block--structure" style="color: red"')],
    ['unknown kind', blk('plot', 'Plot', '{}')],
    ['invalid FASTA', blk('alignment', 'Sequence alignment: 1 sequence, 4 columns', '>a\nAC1T')],
    ['201 sequences', blk('alignment', 'Sequence alignment: 201 sequences, 1 column', Array.from({ length: 201 }, (_, i) => `>s${i}\nA`).join('\n'))],
    ['dangling edge', blk('network', 'Network: 1 node, 1 edge', '{"format":"obt-network/1","elements":[{"data":{"id":"a"}},{"data":{"id":"e","source":"a","target":"zz"}}],"views":[],"lastView":null}')],
    ['501 elements', blk('network', 'Network: 501 nodes, 0 edges', JSON.stringify({ format: 'obt-network/1', elements: Array.from({ length: 501 }, (_, i) => ({ data: { id: `n${i}` } })), views: [], lastView: null }))],
    ['duplicate view ids', blk('network', 'Network: 0 nodes, 0 edges (2 saved views)', JSON.stringify({ format: 'obt-network/1', elements: [], views: [0, 1].map((i) => ({ id: 'vsame000000', data: { name: `V${i}`, zoom: 1, pan: { x: 0, y: 0 }, positions: {} } })), lastView: null }))],
    ['comment inside the title', blk('structure', 'Protein structure 1CRN (cartoon)', '{"pdbId":"1CRN","style":"cartoon"}').replace('Protein structure 1CRN', 'Protein structure 1CRN<!-- x -->')],
    ['network without format', blk('network', 'Network: 0 nodes, 0 edges', '{"elements":[],"views":[],"lastView":null}')]])
    ok(`block ${name}: reported lossy, not a block`, htmlToUpdate(html).report.lossy && !JSON.stringify(htmlToUpdate(html).json).includes('"type":"obt'), JSON.stringify(htmlToUpdate(html).report));
  // more than LIMITS.networkViews (10) views - two offline saves past the creation cap - still reads and round-trips (the cap is for creating)
  {
    const over = blk('network', 'Network: 0 nodes, 0 edges (11 saved views)', JSON.stringify({ format: 'obt-network/1', elements: [], views: Array.from({ length: 11 }, (_, i) => ({ id: `vview${String(i).padStart(6, '0')}`, data: { name: `V${i}`, zoom: 1, pan: { x: 0, y: 0 }, positions: {} } })), lastView: null }));
    const c = htmlToUpdate(over);
    ok('11 views (over the creation cap): lossless block', !c.report.lossy && c.json.content[0]?.type === 'obtNetwork' && c.json.content[0].content.length === 11, JSON.stringify(c.report));
    ok('11 views: mirror identical', ydocToHtml(docFrom(htmlToUpdate(`<p>x</p>${over}<p>y</p>`).update)) === `<p>x</p>${over}<p>y</p>`);
  }
  // ProseMirror's clipboard marker on a copied block: the editor reads it as the block (paste), the converter still reports it (a stored
  // mirror never has it: core's sanitizer strips data-*), so it never reseeds a note
  ok('clipboard attribute: reported lossy by the converter', htmlToUpdate(blk('structure', 'Protein structure 1CRN (cartoon)', '{"pdbId":"1CRN","style":"cartoon"}').replace('class="obt-block obt-block--structure"', 'class="obt-block obt-block--structure" data-pm-slice="0 0 []"')).report.lossy);
  // junk attribute values (only a tampered client can write them) read as the normalised empty block EVERYWHERE (v34 §13 precedent)
  {
    const d = docFrom(htmlToUpdate(B.structure + B.timer + B.alignment + B.network).update);
    const f = d.getXmlFragment('default');
    f.get(0).setAttribute('pdbId', 'NOPE!'); f.get(1).setAttribute('seconds', -5); f.get(2).setAttribute('fasta', '>a\n12');
    f.get(3).setAttribute('elements', '{"x":1}'); f.get(3).get(0).setAttribute('data', 'not json');
    const m = ydocToHtml(d);
    ok('junk: structure shows no PDB ID', m.includes('<p class="obt-block__title">Protein structure (no PDB ID)</p>'), m);
    ok('junk: timer falls back to 1 min', m.includes('{&quot;id&quot;:&quot;tabcdefghij&quot;,&quot;label&quot;:&quot;Incubate at 37 °C&quot;,&quot;seconds&quot;:60}') || m.includes('"seconds":60'), m);
    ok('junk: alignment empty, network without elements, unreadable view left out', m.includes('Sequence alignment (empty)') && m.includes('Network: 0 nodes, 0 edges (1 saved view)'), m);
    ok('junk: no schema lock', schemaIssues(d).length === 0, JSON.stringify(schemaIssues(d)));
    ok('junk: reseed lossless', !htmlToUpdate(m).report.lossy, JSON.stringify(htmlToUpdate(m).report));
    const rs = restoredState(Y.encodeStateAsUpdate(d));
    ok('junk: restore works and shows the same', rs.issues.length === 0 && rs.html === m, JSON.stringify(rs.issues));
  }
  // what core's sanitizer stores is the same markup (div / p / pre + class kept) -> the copy reseeds to the same document
  ok('v4 mirror with every block reseeds to the same document', JSON.stringify(htmlToUpdate(ydocToHtml(docFrom(htmlToUpdate(all).update))).json) === JSON.stringify(htmlToUpdate(all).json));
  ok('schema v3 fingerprint listed as compatible', COMPATIBLE_SCHEMA_FPS.includes('e5d612e09b9091c2') && SCHEMA_FP !== 'e5d612e09b9091c2');
}
// 15. rollout: a Yjs state WRITTEN BY THE SCHEMA-v3 CONVERTER (fixtures/v3_state.json, generated with the pre-change bundle) opens,
// mirrors identically and restores under v4
{
  const v3 = JSON.parse(readFileSync(new URL('./fixtures/v3_state.json', import.meta.url), 'utf8'));
  const d = docFrom(Buffer.from(v3.state, 'base64'));
  ok('v3 state: fingerprint listed compatible', COMPATIBLE_SCHEMA_FPS.includes(v3.fp));
  ok('v3 state: no schema issues under v4', schemaIssues(d).length === 0, JSON.stringify(schemaIssues(d)));
  ok('v3 state: v4 mirror identical to the v3 mirror', ydocToHtml(d) === v3.mirror, `\n${ydocToHtml(d)}\n${v3.mirror}`);
  const rs = restoredState(Buffer.from(v3.state, 'base64'));
  ok('v3 state: restorable under v4', rs.issues.length === 0 && rs.html === v3.mirror, JSON.stringify(rs.issues));
}

console.log(`SUMMARY: ${pass}/${pass + fail} passed`);
process.exit(fail ? 1 : 0);
