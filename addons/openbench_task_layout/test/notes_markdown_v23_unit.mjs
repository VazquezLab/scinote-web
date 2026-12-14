// SPDX-License-Identifier: MPL-2.0
// Notes Markdown (plan-v23 phase 1, .trial/plans/notes-toolbar): the four pre-existing export bugs found in plan-v22 and the
// Critical / Pause callouts, on the browser's real converter sources (vendor/build-tiptap/markdown.js, the Export / Import .md path):
//   1. sub/superscript kept (inline-HTML fragments), 2. code blocks with a "```" line (tilde fences) + language normalization,
//   3. (converter side, sync/test/convert_fixtures.mjs), 4. merged cells / legacy languages reported before export (exportReport),
//   callouts: `> [!CRITICAL] <title>` blockquotes.
// Run: node test/notes_markdown_v23_unit.mjs   (from addons/openbench_task_layout, after `npm ci` in vendor/build-tiptap)
// inline HTML (<sub>, <sup>) is parsed with the browser's DOMParser: provide one (happy-dom, as the sync server's converter does)
import { Window } from '../vendor/build-tiptap/node_modules/happy-dom/lib/index.js';
const win = new Window(); globalThis.window = win; globalThis.document = win.document; globalThis.DOMParser = win.DOMParser;
const { markdown, toMarkdown, exportReport, normLanguage } = await import('../vendor/build-tiptap/markdown.js');
import { splitTokens } from '../vendor/build-tiptap/tokens.js';

const failures = []; let checks = 0;
const eq = (name, got, want) => { checks += 1; if (JSON.stringify(got) !== JSON.stringify(want)) failures.push(`${name}:\n  got  ${JSON.stringify(got)}\n  want ${JSON.stringify(want)}`); };
const truthy = (name, v, detail = '') => { checks += 1; if (!v) failures.push(`${name} ${detail}`); };
const imp = (text) => splitTokens(markdown().parse(text));
// structure + text + marks (with link href) + mention + attrs that matter
const norm = (n) => {
  if (n.type === 'text') return { t: n.text, m: (n.marks || []).map((m) => m.type + (m.attrs?.href ? `=${m.attrs.href}` : '')).sort() };
  const o = { type: n.type };
  if (n.type === 'mention') o.id = `${n.attrs.kind}:${n.attrs.id}`;
  if (n.type === 'details') o.kind = n.attrs?.kind ?? null;
  if (n.type === 'codeBlock') o.lang = n.attrs?.language ?? null;
  if (n.type === 'heading') o.level = n.attrs.level;
  if (n.content?.length) o.c = mergeText(n.content.map(norm));
  return o;
};
const mergeText = (arr) => arr.reduce((out, x) => { const p = out[out.length - 1]; if (p && 't' in p && 't' in x && JSON.stringify(p.m) === JSON.stringify(x.m)) p.t += x.t; else out.push({ ...x }); return out; }, []);
const doc = (...content) => ({ type: 'doc', content });
const P = (...c) => ({ type: 'paragraph', content: c });
const T = (text, ...marks) => ({ type: 'text', text, ...(marks.length ? { marks: marks.map((m) => (typeof m === 'string' ? { type: m } : m)) } : {}) });
const link = (href) => ({ type: 'link', attrs: { href } });
const CB = (text, language = null) => ({ type: 'codeBlock', attrs: { language }, content: text ? [T(text)] : [] });
const CALL = (kind, title, ...content) => ({ type: 'details', attrs: { kind }, content: [{ type: 'detailsSummary', content: title }, { type: 'detailsContent', content }] });
const roundTrip = (name, d) => {
  const md = toMarkdown(d);
  const back = imp(md);
  eq(`${name} (export -> import)`, norm(back).c, norm(d).c);
  eq(`${name} (stable second export)`, toMarkdown(back), md);
  return md;
};

// ---- 1. sub / superscript
roundTrip('H2O and 10^6', doc(P(T('H'), T('2', 'subscript'), T('O and 10'), T('6', 'superscript'), T(' cells'))));
roundTrip('adjacent sub + sup', doc(P(T('x'), T('a', 'subscript'), T('b', 'superscript'))));
roundTrip('sub inside bold', doc(P(T('b', 'bold'), T('2', 'bold', 'subscript'), T('b', 'bold'))));
roundTrip('bold inside sub', doc(P(T('a', 'subscript'), T('b', 'subscript', 'bold'))));
roundTrip('partial link inside sup', doc(P(T('r'), T('ab', 'superscript'), T('cd', 'superscript', link('https://e.test/x')))));
roundTrip('punctuation in the mark', doc(P(T('v'), T('max_obs a*b <5 & `x` [y] | ~z', 'subscript'), T(' end'))));
roundTrip('adjacent runs with backticks', doc(P(T('a`', 'subscript'), T('b`', 'superscript'))));
// (plan-v22 1.9: a subscripted edge space is written outside the fragment: the text stays "H2 and", "2" subscript)
eq('space-only marked between words', norm(imp(toMarkdown(doc(P(T('H'), T('2 ', 'subscript'), T('and')))))).c,
   [{ type: 'paragraph', c: [{ t: 'H', m: [] }, { t: '2', m: ['subscript'] }, { t: ' and', m: [] }] }]);
roundTrip('mention next to sub', doc(P(T('c'), T('2', 'subscript'), { type: 'mention', attrs: { kind: 'item', id: '7' } }, T('x'))));
{
  const plate = { type: 'table', content: [
    { type: 'tableRow', content: [{ type: 'tableHeader', content: [P(T('96-well'))] }, { type: 'tableHeader', content: [P(T('1'))] }, { type: 'tableHeader', content: [P(T('2'))] }] },
    { type: 'tableRow', content: [{ type: 'tableHeader', content: [P(T('A', 'bold'))] }, { type: 'tableCell', content: [P(T('k'), T('a|b', 'subscript'))] }, { type: 'tableCell', content: [P(T('filled'))] }] }] };
  const md = toMarkdown(doc(plate));
  const back = imp(md);
  const cells = back.content[0].content[1].content.map((c) => norm(c).c);
  eq('plate cell with a | in a subscript: exact text and marks', cells[1], [{ type: 'paragraph', c: [{ t: 'k', m: [] }, { t: 'a|b', m: ['subscript'] }] }]);
  eq('plate: the neighbour stays in its column', cells[2], [{ type: 'paragraph', c: [{ t: 'filled', m: [] }] }]);
}
truthy('sub export is an HTML fragment', toMarkdown(doc(P(T('H'), T('2', 'subscript'), T('O')))).includes('H<sub>2</sub>O'));

// ---- 2. code blocks: "```" line inside, tilde runs, language normalization
roundTrip('code block with a ``` line, then a paragraph', doc(CB('a\n```\nb', 'python'), P(T('after'))));
const tildes = toMarkdown(doc(CB('x ~~~~ y\n~~~', null), P(T('p'))));
truthy('tilde fence longer than the longest tilde run', tildes.startsWith('~~~~~\n'), tildes);
roundTrip('code block with tilde runs', doc(CB('x ~~~~ y\n~~~'), P(T('p'))));
eq('language normalized at import (first word)', norm(imp('```python linenos\nx\n```\n\npara')).c, [{ type: 'codeBlock', lang: 'python', c: [{ t: 'x', m: [] }] }, { type: 'paragraph', c: [{ t: 'para', m: [] }] }]);
eq('info string backslash escape is CommonMark (lang\\+ = lang+)', imp('```lang\\+\nx\n```').content[0].attrs.language, 'lang+');
eq('info string with a dot: none', imp('```foo.bar\nx\n```').content[0].attrs.language, null);
eq('normLanguage', [normLanguage('c++ x'), normLanguage('foo.bar'), normLanguage('')], ['c++', null, null]);
{
  const once = imp('~~~ py `weird` info\ncode\n~~~\n\np');
  eq('import -> export -> import identical (multiword / backtick info string)', norm(imp(toMarkdown(once))), norm(once));
}

// indented fences (up to 3 spaces) and fences inside list items are code, never dropped (Codex verify r1)
eq('two-space-indented fence imports as code', norm(imp('para\n\n  ```js\n  x = 1\n  ```\n')).c.map((n) => n.type), ['paragraph', 'codeBlock']);
eq('fence inside a list item imports as code', JSON.stringify(imp('- item\n\n  ```\n  y\n  ```\n')).includes('"type":"codeBlock"'), true);
{
  const big = '~ '.repeat(175000);
  let md = null; try { md = toMarkdown(doc(CB(big))); } catch (e) { md = `THROW ${e.message}`; }
  truthy('350 KB code block with many tilde runs exports (bounded scan)', md.startsWith('~~~\n'), md.slice(0, 40));
}
eq('token-shaped callout title stays text on import', JSON.stringify(splitTokens(markdown().parse('> [!CRITICAL] [@user~a1B]\n>\n> x'))).includes('"type":"mention"'), false);
// ---- 4. what an export changes (confirm / notice inputs)
{
  const merged = { type: 'table', content: [{ type: 'tableRow', content: [{ type: 'tableCell', attrs: { colspan: 2, rowspan: 1 }, content: [P(T('m'))] }] },
    { type: 'tableRow', content: [{ type: 'tableCell', attrs: { colspan: 1, rowspan: 1 }, content: [P(T('a'))] }, { type: 'tableCell', attrs: { colspan: 1, rowspan: 1 }, content: [P(T('b'), T('c'))] }] }] };
  const r = exportReport(doc(merged, CB('x', 'foo.bar'), CB('y', 'python'), P(T('c', { type: 'textStyle', attrs: { color: '#1d4ed8' } }))));
  eq('report: merged tables / legacy languages / styled', [r.mergedTables, r.legacyLanguages, r.styled], [1, 1, true]);
  eq('report: plain note', exportReport(doc(P(T('x')))), { mergedTables: 0, legacyLanguages: 0, styled: false, richCells: 0 });
  truthy('legacy language exported normalized', toMarkdown(doc(CB('x', 'foo.bar'))) === '~~~\nx\n~~~', toMarkdown(doc(CB('x', 'foo.bar'))));
}

// ---- callouts: `> [!CRITICAL] title` + `>` + quoted content (a blockquote: CommonMark's own container defines the boundaries)
const crit = CALL('critical', [T('RNA '), T('work', 'bold'), T('2', 'subscript')], P(T('Keep on ice')), { type: 'bulletList', content: [{ type: 'listItem', content: [P(T('no RNase'))] }] });
const md1 = roundTrip('critical callout with formatted title + list', doc(crit, P(T('after'))));
truthy('critical marker line', md1.startsWith('> [!CRITICAL] RNA **work**<sub>2</sub>\n>\n> Keep on ice'), md1);
roundTrip('pause callout, empty title', doc(CALL('pause', [], P(T('Freeze at -20 °C'))), P(T('p'))));
roundTrip('plain callout (kind null)', doc(CALL(null, [T('Note')], P(T('x')))));
roundTrip('nested callout', doc(CALL('critical', [T('outer')], P(T('a')), CALL('pause', [T('inner')], P(T('b'))), P(T('c'))), P(T('d'))));
roundTrip('code block with ::: and > lines inside a callout', doc(CALL('critical', [T('t')], CB(':::\n> [!PAUSE] x\n```'), P(T('after code'))), P(T('outside'))));
roundTrip('quote whose text starts with [!CRITICAL] stays a quote', doc({ type: 'blockquote', content: [P(T('[!CRITICAL] not a callout'))] }, P(T('z'))));
roundTrip('callout ending with a quote', doc(CALL('critical', [T('q')], { type: 'blockquote', content: [P(T('quoted'))] }), P(T('after'))));
roundTrip('callout ending with a list', doc(CALL('pause', [T('l')], { type: 'bulletList', content: [{ type: 'listItem', content: [P(T('item'))] }] }), P(T('after'))));
roundTrip('list item with a fenced code block inside a callout', doc(CALL('critical', [T('f')], { type: 'bulletList', content: [{ type: 'listItem', content: [P(T('item')), CB('a\n> b\nc')] }] }), P(T('after'))));
roundTrip('paragraph starting with an inline code span of three backticks', doc(CALL('critical', [T('c')], P(T('```x``` y', 'code'))), P(T('after'))));
roundTrip('title with a literal | and [!', doc(CALL('critical', [T('a | b [!PAUSE]')], P(T('x')))));
roundTrip('mention in a callout', doc(CALL('critical', [T('m')], P({ type: 'mention', attrs: { kind: 'user', id: 'a1B' } }, T(' ok')))));
roundTrip('callout followed directly by a quote', doc(CALL('pause', [T('p')], P(T('x'))), { type: 'blockquote', content: [P(T('separate quote'))] }));
roundTrip('callouts in a table-free list item', doc({ type: 'bulletList', content: [{ type: 'listItem', content: [P(T('step')), CALL('critical', [T('in list')], P(T('x')))] }] }));
roundTrip('duplicate link definitions before content', doc(CALL('critical', [T('d')], P(T('[a]: /x'))), P(T('after'))));
eq('hand-written: marker with its title, then content, then a lazy line', norm(imp('> [!PAUSE] Stop here\n>\n> Freeze.\nlazy')).c,
   [{ type: 'details', kind: 'pause', c: [{ type: 'detailsSummary', c: [{ t: 'Stop here', m: [] }] }, { type: 'detailsContent', c: [{ type: 'paragraph', c: [{ t: 'Freeze.\nlazy', m: [] }] }] }] }]);
eq('hand-written GitHub alert stays a quote', imp('> [!WARNING] x').content[0].type, 'blockquote');
eq('hand-written: marker line merged with text (no blank line) stays a quote', imp('> [!CRITICAL] t\n> more').content[0].type, 'blockquote');
eq('a [!CRITICAL] reference definition elsewhere does not corrupt the title', norm(imp('> [!CRITICAL] Keep this title\n>\n> body\n\n[!CRITICAL]: /ref')).c[0],
   { type: 'details', kind: 'critical', c: [{ type: 'detailsSummary', c: [{ t: 'Keep this title', m: [] }] }, { type: 'detailsContent', c: [{ type: 'paragraph', c: [{ t: 'body', m: [] }] }] }] });
{
  const code = 'line1\n  \n\t\n \t \nend';
  const d = doc(CALL('pause', [T('ws')], CB(code, 'python')), P(T('after')));
  const back = imp(toMarkdown(d));
  eq('whitespace-only code lines inside a callout survive byte for byte', back.content[0].content[1].content[0].content[0].text, code);
}
eq('invalid kind exports as a plain callout', toMarkdown(doc(CALL('user', [T('t')], P(T('x'))))).split('\n')[0], '> [!CALLOUT] t');
{
  // bounded work: 2000 sibling callouts import in one pass of the ordinary blockquote rule
  const many = doc(...Array.from({ length: 2000 }, (_, i) => CALL(i % 2 ? 'pause' : 'critical', [T(`c${i}`)], P(T(`body ${i}`)))), P(T('end')));
  const md = toMarkdown(many);
  const t0 = Date.now();
  const back = imp(md);
  eq('2000 callouts: structure kept', norm(back).c.length, 2001);
  truthy('2000 callouts: fast (linear)', Date.now() - t0 < 5000, `${Date.now() - t0} ms`);
}
win.happyDOM.close();
console.log(failures.length ? `FAIL ${failures.length}/${checks}\n${failures.join('\n')}` : `ok ${checks} checks`);
process.exit(failures.length ? 1 : 0);
