// SPDX-License-Identifier: MPL-2.0
// Concurrent structural edits that duplicate Notes text are never silent (bugs-codex/concurrent-bullet-list-conversion-duplicates-paragraph.md).
// Headless Tiptap editors with the browser's schema + Collaboration on separate Y.Docs, watched by vendor/build-tiptap/concurrent-dupes.js
// as entry.js does; edits are made before exchanging updates (= at the same time), then the updates are exchanged in both directions.
// The duplicate itself is a CRDT limit that is deliberately NOT removed automatically (it would race with edits made in either copy):
// it must stay visible, the document must converge, and each person whose edit was duplicated is told; nobody else, and nothing else.
// Run: node test/notes_concurrent_dupes_unit.mjs   (from addons/openbench_task_layout, after `npm ci` in vendor/build-tiptap)
// Prints "ok <n> checks" or the failures (exit code 1).
import { Window } from '../vendor/build-tiptap/node_modules/happy-dom/lib/index.js';
const win = new Window();
globalThis.window = win; globalThis.document = win.document;
for (const k of ['Node', 'HTMLElement', 'Element', 'MutationObserver', 'getComputedStyle', 'DOMParser', 'Text']) globalThis[k] ??= win[k];
const Y = await import('../vendor/build-tiptap/node_modules/yjs/dist/yjs.mjs');
const { Editor } = await import('../vendor/build-tiptap/node_modules/@tiptap/core/dist/index.js');
const Collaboration = (await import('../vendor/build-tiptap/node_modules/@tiptap/extension-collaboration/dist/index.js')).default;
const { schemaExtensions } = await import('../vendor/build-tiptap/schema.js');
const { watchConcurrentDuplicates } = await import('../vendor/build-tiptap/concurrent-dupes.js');

const failures = []; let checks = 0;
const eq = (name, got, want) => { checks += 1; if (JSON.stringify(got) !== JSON.stringify(want)) failures.push(`${name}:\n  got  ${JSON.stringify(got)}\n  want ${JSON.stringify(want)}`); };
const tick = () => new Promise((r) => setTimeout(r, 0));

// n peers on one seed; returns { eds, docs, told[i] = texts reported to peer i, sync(), html() }
async function peers(n, seedHtml, ids = null) {
  const docs = [], eds = [], told = [];
  for (let i = 0; i < n; i++) {
    const doc = new Y.Doc();
    if (ids) doc.clientID = ids[i];
    if (i > 0) Y.applyUpdate(doc, Y.encodeStateAsUpdate(docs[0]), 'remote');
    const ed = new Editor({ element: document.createElement('div'), extensions: [...schemaExtensions(), Collaboration.configure({ document: doc })] });
    if (i === 0) ed.commands.setContent(seedHtml);
    const mine = []; told.push(mine); watchConcurrentDuplicates(doc, (t) => mine.push(t));
    docs.push(doc); eds.push(ed);
  }
  for (let i = 1; i < n; i++) Y.applyUpdate(docs[i], Y.encodeStateAsUpdate(docs[0]), 'remote');
  await tick();
  // (merged: each peer receives everything new in ONE transaction instead of one update per peer)
  const sync = async (order = docs.map((_, i) => i), merged = false) => {
    for (let round = 0; round < 3; round++) {
      if (merged) {
        const states = docs.map((d) => Y.encodeStateAsUpdate(d));
        for (const b of order) Y.applyUpdate(docs[b], Y.mergeUpdates(states.filter((_, a) => a !== b)), 'remote');
      } else for (const a of order) for (const b of order) if (a !== b) Y.applyUpdate(docs[b], Y.encodeStateAsUpdate(docs[a]), 'remote');
      await tick();
    }
  };
  return { eds, docs, told, sync, html: () => eds.map((e) => e.getHTML()) };
}
const all = (arr, v) => arr.map(() => v);
const at = (ed, pos) => ed.chain().setTextSelection(pos).run();
const count = (html, s) => html.split(s).length - 1;
const SEED = '<p>Convert me</p><p>Second block</p>';

// 1. the reported case and its siblings: same structural edit, same block, same time -> converged, visible duplicate, both told once
const OPS = {
  bullet: (e) => e.commands.toggleBulletList(), ordered: (e) => e.commands.toggleOrderedList(), task: (e) => e.commands.toggleTaskList(),
  quote: (e) => e.commands.toggleBlockquote(), heading: (e) => e.commands.toggleHeading({ level: 2 }), code: (e) => e.commands.toggleCodeBlock()
};
for (const [name, op] of Object.entries(OPS)) {
  const p = await peers(3, SEED);                                   // peer 2 only watches
  for (const e of p.eds.slice(0, 2)) { at(e, 3); op(e); }
  await p.sync();
  const h = p.eds[0].getHTML();
  eq(`${name}: converged`, p.html(), all(p.eds, h));
  eq(`${name}: duplicate visible, rest intact`, [count(h, 'Convert me'), count(h, 'Second block')], [2, 1]);
  eq(`${name}: both editors told once, bystander not`, p.told, [['Convert me'], ['Convert me'], []]);
}
eq('reported shape', (await (async () => { const p = await peers(2, SEED); for (const e of p.eds) { at(e, 3); e.commands.toggleBulletList(); } await p.sync(); return p.html(); })()),
   all([0, 1], '<ul><li><p>Convert me</p></li></ul><ul><li><p>Convert me</p></li></ul><p>Second block</p>'));
{
  // three at once: each is told about each copy it now sees next to its own; one-way delivery first
  const p = await peers(3, SEED);
  for (const e of p.eds) { at(e, 3); e.commands.toggleBulletList(); }
  Y.applyUpdate(p.docs[0], Y.encodeStateAsUpdate(p.docs[1]), 'remote'); await tick();
  await p.sync([2, 1, 0]);
  eq('three at once: converged', p.html(), all(p.eds, p.eds[0].getHTML()));
  eq('three at once: everyone told', p.told.map((t) => t.length > 0 && t.every((x) => x === 'Convert me')), [true, true, true]);
}
{
  // different structural edits of the same text: duplicated as well -> told too
  const p = await peers(2, SEED);
  at(p.eds[0], 3); p.eds[0].commands.toggleBulletList();
  at(p.eds[1], 3); p.eds[1].commands.toggleHeading({ level: 1 });
  await p.sync();
  eq('bullet vs heading: converged, two copies', [p.html()[0] === p.html()[1], count(p.eds[0].getHTML(), 'Convert me')], [true, 2]);
  eq('bullet vs heading: both told', p.told, [['Convert me'], ['Convert me']]);
  // a block in the middle, and a block inside a quote
  const m = await peers(2, '<p>One</p><p>Convert me</p><p>Three</p>');
  for (const e of m.eds) { at(e, 8); e.commands.toggleBulletList(); }
  await m.sync();
  eq('middle block: told', m.told, [['Convert me'], ['Convert me']]);
  const q = await peers(2, '<blockquote><p>Inner</p><p>Other</p></blockquote>');
  for (const e of q.eds) { at(e, 3); e.commands.toggleHeading({ level: 1 }); }
  await q.sync();
  eq('nested block: told', q.told, [['Inner'], ['Inner']]);
}

// 2. no false alarms
{
  // identical blocks written one after another (not concurrently)
  const p = await peers(2, '<p>Start</p>');
  p.eds[0].commands.insertContentAt(p.eds[0].state.doc.content.size, '<p>Same</p>'); await p.sync();
  p.eds[1].commands.insertContentAt(p.eds[1].state.doc.content.size, '<p>Same</p>'); await p.sync();
  eq('sequential identical blocks: not told', p.told, [[], []]);
  // two people add different lines at the same place at the same time
  const d = await peers(2, SEED);
  d.eds[0].commands.insertContentAt(d.eds[0].state.doc.content.size, '<p>Alpha</p>');
  d.eds[1].commands.insertContentAt(d.eds[1].state.doc.content.size, '<p>Beta</p>');
  await d.sync();
  eq('different concurrent lines: not told', d.told, [[], []]);
  // concurrent Enter at the same place (two empty paragraphs) and concurrent identical typing
  const q = await peers(2, SEED);
  for (const e of q.eds) { at(e, 11); e.commands.splitBlock(); }
  for (const e of q.eds) e.commands.insertContentAt(2, 'x');
  await q.sync();
  eq('concurrent Enter / typing: not told', q.told, [[], []]);
  // two people type the same character into the same EMPTY paragraph (two concurrent Y.XmlText runs, one paragraph): not a block
  const t = await peers(2, '<p></p><p>Second block</p>');
  for (const e of t.eds) e.commands.insertContentAt(1, 'x');
  await t.sync();
  eq('concurrent typing into an empty paragraph: merged', t.html(), all(t.eds, '<p>xx</p><p>Second block</p>'));
  eq('concurrent typing into an empty paragraph: not told', t.told, [[], []]);
  // the same at the Yjs level, before any editor binding normalizes it: two concurrent Y.XmlText runs in one paragraph are not blocks
  const seed = new Y.Doc(); const para = new Y.XmlElement('paragraph'); seed.getXmlFragment('default').insert(0, [para]);
  const raw = [new Y.Doc(), new Y.Doc()], rawTold = [[], []];
  raw.forEach((d, i) => { Y.applyUpdate(d, Y.encodeStateAsUpdate(seed), 'remote'); watchConcurrentDuplicates(d, (x) => rawTold[i].push(x));
    const tx = new Y.XmlText(); d.getXmlFragment('default').get(0).insert(0, [tx]); tx.insert(0, 'x'); });
  Y.applyUpdate(raw[0], Y.encodeStateAsUpdate(raw[1]), 'remote'); Y.applyUpdate(raw[1], Y.encodeStateAsUpdate(raw[0]), 'remote');
  eq('concurrent text runs (Yjs level): not told', rawTold, [[], []]);
  // same block, owner typed into its copy before seeing the twin: the texts differ, nothing is lost and both copies stay
  const o = await peers(2, SEED);
  for (const e of o.eds) { at(e, 3); e.commands.toggleBulletList(); }
  o.eds[1].commands.insertContentAt(5, '!');
  await o.sync();
  eq('edited copy kept', [o.html()[0] === o.html()[1], o.eds[0].getHTML().includes('!')], [true, true]);
  eq('edited copy: not told (documented best-effort gap)', o.told, [[], []]);
  // a much later, unrelated deletion that makes two old same-text concurrent blocks adjacent: no stale notice
  // (client ids fix YATA's order of same-place inserts: Protocol(1), Control(2), Protocol(3))
  const s = await peers(3, SEED, [1, 2, 3]);
  for (const [i, t] of [[0, 'Protocol'], [1, 'Control'], [2, 'Protocol']]) s.eds[i].commands.insertContentAt(s.eds[i].state.doc.content.size, `<p>${t}</p>`);
  await s.sync(undefined, true);
  eq('three same-place blocks merged', s.eds[0].getHTML(), SEED + '<p>Protocol</p><p>Control</p><p>Protocol</p>');
  eq('three same-place blocks: not adjacent, not told', s.told, [[], [], []]);
  const e1 = s.eds[1], pos = e1.state.doc.content.size - '<Protocol>'.length - '<Control>'.length;
  e1.commands.deleteRange({ from: pos, to: pos + '<Control>'.length }); await s.sync();
  eq('later deletion: blocks now adjacent', s.eds[0].getHTML(), SEED + '<p>Protocol</p><p>Protocol</p>');
  eq('later deletion: no stale notice', s.told, [[], [], []]);
}

if (failures.length) { console.log(failures.join('\n')); process.exit(1); }
console.log(`ok ${checks} checks`);
process.exit(0);
