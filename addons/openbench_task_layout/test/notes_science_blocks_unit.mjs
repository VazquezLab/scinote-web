// SPDX-License-Identifier: MPL-2.0
// Science blocks (plan-v35..v38, .trial/plans/notes-toolbar): data validation (blocks.js), Markdown export / import (markdown.js, the
// Export / Import .md path) and the duration parser of "Aggregate time". Synthetic data only.
// Run: node test/notes_science_blocks_unit.mjs   (from addons/openbench_task_layout, after `npm ci` in vendor/build-tiptap)
import { Window } from '../vendor/build-tiptap/node_modules/happy-dom/lib/index.js';
const win = new Window(); globalThis.window = win; globalThis.document = win.document; globalThis.DOMParser = win.DOMParser;
const { markdown, toMarkdown } = await import('../vendor/build-tiptap/markdown.js');
const B = await import('../vendor/build-tiptap/blocks.js');

const failures = []; let checks = 0;
const eq = (name, got, want) => { checks += 1; if (JSON.stringify(got) !== JSON.stringify(want)) failures.push(`${name}:\n  got  ${JSON.stringify(got)}\n  want ${JSON.stringify(want)}`); };
const truthy = (name, v, detail = '') => { checks += 1; if (!v) failures.push(`${name} ${detail}`); };
const doc = (...content) => ({ type: 'doc', content });
const p = (t) => ({ type: 'paragraph', content: t ? [{ type: 'text', text: t }] : [] });
const strip = (n) => { const o = { type: n.type }; if (n.attrs) o.attrs = { ...n.attrs }; if (n.type === 'obtTimer') delete o.attrs.timerId; if (n.text) o.text = n.text; if (n.content?.length) o.content = n.content.map(strip); return o; };
const roundTrip = (name, json, { timerIdsChange = false } = {}) => {
  const md = toMarkdown(json), back = markdown().parse(md);
  eq(`${name} (round trip)`, strip(back).content.filter((n) => !(n.type === 'paragraph' && !n.content)), strip(json).content.filter((n) => !(n.type === 'paragraph' && !n.content)));
  return { md, back };
};

// ---- fixtures (synthetic) --------------------------------------------------------------------------------------------------------------
const structure = { type: 'obtStructure', attrs: { pdbId: '1CRN', style: 'sticks' } };
const timer = { type: 'obtTimer', attrs: { timerId: 'tabcdefghij', label: 'Incubate ~~~ at 37 °C', seconds: 1800 } };
const fasta = '>seq_one synthetic\nACGTACGT--ACGT\n>seq_two\nACGAACGTTTACGT';
const alignment = { type: 'obtAlignment', attrs: { fasta } };
const els = [{ data: { id: 'a', label: 'Gene A' } }, { data: { id: 'b' } }, { data: { id: 'ab', source: 'a', target: 'b' } }];
const view = (id, name, x) => ({ type: 'obtNetworkView', attrs: { viewId: id, data: B.viewJson({ name, zoom: 1.25, pan: { x: 10, y: -5.55 }, positions: { a: { x, y: 1 }, b: { x: 2, y: 3 } } }) } });
const network = { type: 'obtNetwork', attrs: { elements: B.elementsJson(els), lastView: 'vtwo0000000' }, content: [view('vone0000000', 'Overview', 1), view('vtwo0000000', 'Overview', 5)] };

// ---- blocks.js ---------------------------------------------------------------------------------------------------------------------------
eq('structure norm upper', B.normStructure({ pdbId: '1crn', style: 'x' }), { pdbId: '1CRN', style: 'cartoon' });
eq('structure parse exact', B.parseStructure('{"pdbId":"1CRN","style":"cartoon"}'), { pdbId: '1CRN', style: 'cartoon' });
eq('structure parse lower = not as written', B.parseStructure('{"pdbId":"1crn","style":"cartoon"}'), null);
eq('structure parse extra key', B.parseStructure('{"pdbId":"1CRN","style":"cartoon","x":1}'), null);
eq('structure empty default', B.parseStructure(B.structureData({})), { pdbId: null, style: 'cartoon' });
eq('timer junk normalised', B.normTimer({ label: 'a\nb', seconds: 1e9, timerId: 'X' }), { timerId: null, label: '', seconds: 60 });
eq('timer clock', B.clock(3725), '01:02:05');
eq('timer human', B.humanDuration(90061), '1 d 1 h 1 min 1 s');
eq('fasta ok', B.parseFasta(fasta).errors, []);
eq('fasta CRLF + trailing spaces normalised', B.fastaText('>a  \r\nAC GT\r\n\r\n'), '>a\nAC GT');
truthy('fasta residues before header', B.parseFasta('ACGT\n>a\nAC').errors.length === 1);
truthy('fasta bad residue', /only letters/.test(B.parseFasta('>a\nAC1T').errors[0] || ''));
truthy('fasta 201 sequences refused', /at most 200/.test(B.parseFasta(Array.from({ length: 201 }, (_, i) => `>s${i}\nA`).join('\n')).errors.join(' ')));
truthy('fasta 10,001 residues refused', /at most 10000/.test(B.parseFasta(`>a\n${'A'.repeat(10_001)}`).errors.join(' ')));
truthy('fasta 200 x 10,000 too large (512 KB cap)', /larger than 512 KB/.test(B.parseFasta(Array.from({ length: 200 }, (_, i) => `>s${i}\n${'A'.repeat(10_000)}`).join('\n')).errors.join(' ')));
eq('fasta 200 x 2,500 fits', B.parseFasta(Array.from({ length: 200 }, (_, i) => `>s${i}\n${'A'.repeat(2_500)}`).join('\n')).errors, []);
eq('alignment parse exact', B.parseAlignment(fasta), { fasta });
eq('alignment parse not normalised', B.parseAlignment(`${fasta}\n`), null);
eq('alignment junk -> empty', B.normAlignment({ fasta: 'nope' }), { fasta: '' });
truthy('nucleotide detection', B.isNucleotide(B.parseFasta(fasta).seqs) && !B.isNucleotide([{ seq: 'MKVL' }]));
eq('elements ok', B.checkElements(els).errors, []);
truthy('elements dangling edge', /does not exist/.test(B.checkElements([{ data: { id: 'e', source: 'x', target: 'y' } }]).errors.join(' ')));
truthy('elements extra key', B.checkElements([{ data: { id: 'a' }, position: { x: 1, y: 1 } }]).errors.length === 1);
truthy('elements 501 refused', /at most 500/.test(B.checkElements(Array.from({ length: 501 }, (_, i) => ({ data: { id: `n${i}` } }))).errors.join(' ')));
eq('elements 500 ok', B.checkElements(Array.from({ length: 500 }, (_, i) => ({ data: { id: `n${i}` } }))).errors, []);
eq('elements junk -> []', B.normElements('[{"data":{"id":"a","x":1}}]'), '[]');
eq('view junk -> unreadable', B.shownViews([{ viewId: 'vabc1234567', data: '{"name":"A","zoom":1}' }, network.content[0].attrs]).unreadable, 1);
eq('view name lives in the view data', B.normView(network.content[0].attrs)?.name, 'Overview');
truthy('view without a name unreadable', B.normView({ viewId: 'vabc1234567', data: '{"zoom":1,"pan":{"x":0,"y":0},"positions":{}}' }) === null);
eq('11 views in a payload accepted (cap = creating only)', B.parseNetwork(JSON.stringify({ format: 'obt-network/1', elements: [], views: Array.from({ length: 11 }, (_, i) => ({ id: `vview${String(i).padStart(6, '0')}`, data: { name: `V${i}`, zoom: 1, pan: { x: 0, y: 0 }, positions: {} } })), lastView: null }), { exact: false })?.views.length, 11);
eq('duplicate view ids in a payload refused', B.parseNetwork(JSON.stringify({ format: 'obt-network/1', elements: [], views: [0, 1].map((i) => ({ id: 'vsame000000', data: { name: `V${i}`, zoom: 1, pan: { x: 0, y: 0 }, positions: {} } })), lastView: null }), { exact: false }), null);
eq('stored duplicate view id: later child unreadable', B.shownViews([network.content[0].attrs, { ...network.content[1].attrs, viewId: 'vone0000000' }]).bad, [1]);
truthy('position key "constructor" is an own key only', B.normView({ viewId: 'vabc1234567', data: B.viewJson({ name: 'c', zoom: 1, pan: { x: 0, y: 0 }, positions: { constructor: { x: 1, y: 2 } } }) }) !== null);
eq('same-name views both shown', B.shownViews(network.content.map((c) => c.attrs)).views.map((v) => v.label), ['Overview', 'Overview (2)']);
const payload = B.networkData(network.attrs, network.content.map((c) => c.attrs));
eq('network payload exact parse', B.parseNetwork(payload)?.views.length, 2);
eq('network payload pretty = not exact (HTML)', B.parseNetwork(JSON.stringify(JSON.parse(payload), null, 2)), null);
eq('network payload pretty ok (Markdown)', B.parseNetwork(JSON.stringify(JSON.parse(payload), null, 2), { exact: false })?.attrs, network.attrs);
eq('network without format marker', B.parseNetwork(JSON.stringify({ elements: [], views: [], lastView: null }), { exact: false }), null);

// ---- Markdown round trips ------------------------------------------------------------------------------------------------------------
roundTrip('structure', doc(p('before'), structure, p('after')));
const t = roundTrip('timer (label with ~~~)', doc(timer));
truthy('timer fence longer than ~~~ in the label', /^~~~~obt-timer$/m.test(t.md), t.md);
truthy('timer gets a fresh id on import', B.LOCAL_ID.test(t.back.content[0].attrs.timerId) && t.back.content[0].attrs.timerId !== timer.attrs.timerId);
roundTrip('alignment', doc(alignment));
const n = roundTrip('network with two same-name views + lastView', doc(network));
truthy('network fence is cytoscape-json', /^~~~cytoscape-json$/m.test(n.md), n.md);
eq('network views kept with ids', n.back.content[0].content.map((c) => c.attrs.viewId), ['vone0000000', 'vtwo0000000']);
roundTrip('empty defaults', doc({ type: 'obtStructure', attrs: { pdbId: null, style: 'cartoon' } }, { type: 'obtAlignment', attrs: { fasta: '' } },
  { type: 'obtNetwork', attrs: { elements: '[]', lastView: null } }));
// blocks inside containers
roundTrip('inside a list item', doc({ type: 'bulletList', content: [{ type: 'listItem', content: [p('step'), structure] }] }));
roundTrip('inside a quote', doc({ type: 'blockquote', content: [timer] }));
roundTrip('inside a callout', doc({ type: 'details', attrs: { kind: 'critical' }, content: [{ type: 'detailsSummary' }, { type: 'detailsContent', content: [alignment] }] }));
// ordinary code blocks with reserved languages stay code blocks
for (const lang of ['obt-structure', 'obt-alignment', 'obt-timer', 'cytoscape-json']) {
  const body = lang === 'cytoscape-json' ? payload : lang === 'obt-alignment' ? fasta : lang === 'obt-timer' ? B.timerData(timer.attrs) : B.structureData(structure.attrs);
  const cb = { type: 'codeBlock', attrs: { language: lang }, content: [{ type: 'text', text: body }] };
  const { md } = roundTrip(`code block ${lang} stays code`, doc(cb, p('x')));
  truthy(`code block ${lang} exported with obt-code`, md.includes(`${lang} obt-code`), md);
  roundTrip(`code block ${lang} in a list item`, doc({ type: 'bulletList', content: [{ type: 'listItem', content: [p('step'), cb] }] }));   // (listItem = paragraph block*)
}
const imp = (md) => markdown().parse(md).content.map((x) => x.type);
eq('hand-written ```cytoscape-json without marker = code', imp('```cytoscape-json\n{"elements":[]}\n```'), ['codeBlock']);
eq('hand-written invalid structure = code', imp('```obt-structure\n{"pdbId":"XXXXX","style":"cartoon"}\n```'), ['codeBlock']);
eq('hand-written pretty network = block', imp(`\`\`\`cytoscape-json\n${JSON.stringify(JSON.parse(payload), null, 2)}\n\`\`\``), ['obtNetwork']);
eq('info string with extra word = code', imp('```obt-structure x\n{"pdbId":"1CRN","style":"cartoon"}\n```'), ['codeBlock']);
eq('indented code = code', imp('    {"pdbId":"1CRN","style":"cartoon"}'), ['codeBlock']);
eq('escaped info string = code (as written)', imp('~~~obt\\-structure\n{"pdbId":"1CRN","style":"cartoon"}\n~~~'), ['codeBlock']);
eq('info string "constructor" = code', imp('~~~constructor\nx\n~~~'), ['codeBlock']);

// ---- Aggregate time --------------------------------------------------------------------------------------------------------------------
eq('durations: units', B.sumDurations('spin 5 min, incubate 1 h, wait 30 s and 2 days'), { seconds: 300 + 3600 + 30 + 172800, count: 4, ranges: 0 });
eq('durations: decimals + comma', B.sumDurations('2.5 h then 1,5 min'), { seconds: 9000 + 90, count: 2, ranges: 0 });
eq('durations: h:mm / m:ss', B.sumDurations('1:30 h and 0:45 min and 1:00:30 h'), { seconds: 5400 + 45 + 3630, count: 3, ranges: 0 });
eq('durations: range counts upper bound', B.sumDurations('10-15 min'), { seconds: 900, count: 1, ranges: 1 });
eq('durations: clock time without unit is not a duration', B.sumDurations('start at 10:30, room 5'), { seconds: 0, count: 0, ranges: 0 });
eq('durations: words are not units', B.sumDurations('5 samples, 3 mice, 2 hydrogens, 4 ml'), { seconds: 0, count: 0, ranges: 0 });
eq('durations: glued units (one compound duration)', B.sumDurations('5min 2h 10sec'), { seconds: 300 + 7200 + 10, count: 1, ranges: 0 });
eq('durations: compound range counts its larger end', B.sumDurations('1 h 30 min–2 h'), { seconds: 7200, count: 1, ranges: 1 });
eq('durations: spaces around a range dash', B.sumDurations('1 h 30 min  –  2 h'), { seconds: 7200, count: 1, ranges: 1 });
{ const mk = (id, name) => ({ viewId: id, data: B.viewJson({ name, zoom: 1, pan: { x: 0, y: 0 }, positions: {} }) });
  eq('a view named like the automatic entry is numbered', B.shownViews([mk('va000000000', 'Automatic layout')]).views.map((v) => v.label), ['Automatic layout (2)']); }
eq('durations: several spaces between number and unit', B.sumDurations('1 h 30  min  –  2 h'), { seconds: 7200, count: 1, ranges: 1 });
eq('durations: decimal without a leading zero', B.sumDurations('Incubate .5 h, then wash for 10 min.'), { seconds: 2400, count: 2, ranges: 0 });
eq('durations: 3D / 16S / 1H are not durations', B.sumDurations('Place it in the 3D-printed holder; 16S rRNA; 1H NMR'), { seconds: 0, count: 0, ranges: 0 });
eq('durations: 3d / 3 d / 2h still are', B.sumDurations('3d, 3 d, 2h'), { seconds: 6 * 86400 + 7200, count: 3, ranges: 0 });
eq('durations: compound duration', B.sumDurations('incubate 1 h 30 min'), { seconds: 5400, count: 1, ranges: 0 });
{ const mk = (id, name) => ({ viewId: id, data: B.viewJson({ name, zoom: 1, pan: { x: 0, y: 0 }, positions: {} }) });
  eq('numbered labels skip names in use', B.shownViews([mk('va000000000', 'Overview (2)'), mk('vb000000000', 'Overview'), mk('vc000000000', 'Overview')]).views.map((v) => v.label), ['Overview (2)', 'Overview', 'Overview (3)']); }
eq('durations: h:mm:ss needs an hour unit', B.sumDurations('1:30:15 min and 1:30:15 h'), { seconds: 5415, count: 1, ranges: 0 });
eq('durations: separate runs are not joined', B.sumDurations('1\n5 min'), { seconds: 300, count: 1, ranges: 0 });
eq('durations: a line break never joins number and unit', B.sumDurations('5\nmin'), { seconds: 0, count: 0, ranges: 0 });
eq('durations: reversed range counts its larger end', B.sumDurations('10–5 min'), { seconds: 600, count: 1, ranges: 1 });
eq('durations: unrounded (runs add up before rounding)', B.sumDurations('0.4 s').seconds + B.sumDurations('0.4 s').seconds, 0.8);
eq('shown view carries its child index (earlier unreadable twin skipped)', B.shownViews([{ viewId: 'vtwin000000', data: 'junk' }, network.content[0].attrs].map((x, i) => (i ? { ...x, viewId: 'vtwin000000' } : x))).views.map((v) => v.index), [1]);
eq('durations: range with a unit on both ends is one range', B.sumDurations('1 h–90 min'), { seconds: 5400, count: 1, ranges: 1 });
eq('durations: comma-separated list', B.sumDurations('5 min,10 min'), { seconds: 900, count: 2, ranges: 0 });
eq('durations: decimal comma stays one duration', B.sumDurations('1,5 h'), { seconds: 5400, count: 1, ranges: 0 });
{ const pos = {}; for (let i = 0; i < 500; i++) pos[`n${String(i).padStart(63, '0')}`] = { x: -9999999.9, y: -9999999.9 };
  eq('largest valid view fits the per-view cap', !!B.normView({ viewId: 'vbig0000000', data: B.viewJson({ name: '\u4E2D'.repeat(60), zoom: 20, pan: { x: -9999999.9, y: -9999999.9 }, positions: pos }) }), true); }
eq('view zoom below the viewer minimum refused', B.checkView({ name: 'z', zoom: 0.01, pan: { x: 0, y: 0 }, positions: {} }), false);
eq('view zoom at the viewer bounds accepted', [0.05, 20].map((z) => B.checkView({ name: 'z', zoom: z, pan: { x: 0, y: 0 }, positions: {} })), [true, true]);
eq('durations: absurd values skipped', B.sumDurations(`${'9'.repeat(400)} days`), { seconds: 0, count: 0, ranges: 0 });

console.log(failures.length ? `FAIL (${failures.length} of ${checks})\n${failures.join('\n')}` : `ok ${checks} checks`);
process.exit(failures.length ? 1 : 0);
