// SPDX-License-Identifier: MPL-2.0
// Notes Markdown import of mention tokens (bugs-codex/notes-markdown-import-breaks-inventory-mentions.md), on the browser's real converter
// sources (vendor/build-tiptap/markdown.js + tokens.js splitTokens, the same path as Import .md): exported person and inventory tokens
// become {kind, id} mentions (never strikethrough, never a kind-less chip), also before `: word` (not a link reference definition); code
// stays literal; export -> import -> export is stable; no tokenizer accumulation. Legacy (non-exported) labels: documented behavior only.
// Run: node test/notes_markdown_mentions_unit.mjs   (from addons/openbench_task_layout, after `npm ci` in vendor/build-tiptap)
// Prints "ok <n> checks" or the failures (exit code 1).
import { marked as globalMarked } from '../vendor/build-tiptap/node_modules/marked/lib/marked.esm.js';
import { markdown } from '../vendor/build-tiptap/markdown.js';
import { splitTokens } from '../vendor/build-tiptap/tokens.js';

const failures = []; let checks = 0;
const eq = (name, got, want) => { checks += 1; if (JSON.stringify(got) !== JSON.stringify(want)) failures.push(`${name}: got ${JSON.stringify(got)}, want ${JSON.stringify(want)}`); };
const fixImages = (n) => { if (n.type === 'image' && /^scinote-image:[0-9a-zA-Z]{1,16}$/.test(n.attrs?.src || '')) n.attrs = { ...n.attrs, token: n.attrs.src.slice(14), src: null }; (n.content || []).forEach(fixImages); return n; };
const imp = (text) => fixImages(splitTokens(markdown().parse(text)));         // what entry.js's Import .md does before insertContent
const flat = (n, out = []) => {
  if (n.type === 'mention') out.push(`@${n.attrs?.kind}:${n.attrs?.id}`);
  else if (n.type === 'text') out.push(`${(n.marks || []).map((m) => m.type + (m.attrs?.href ? `=${m.attrs.href}` : '')).join('+')}"${n.text}"`);
  else if (n.type === 'image') out.push(`img:${n.attrs.token || n.attrs.src}`);
  (n.content || []).forEach((c) => flat(c, out));
  return out;
};
const mentions = (n, o = []) => { if (n.type === 'mention') o.push(`${n.attrs?.kind}:${n.attrs?.id}`); (n.content || []).forEach((c) => mentions(c, o)); return o; };

// --- import of Markdown text
const IMPORTS = [
  ['exported tokens', 'Person [@user~abc] and item [#item~rep_item~7] end', ['"Person "', '@user:abc', '" and item "', '@item:7', '" end"']],
  // legacy labels are not Markdown syntax: a person token in plain text is converted by splitTokens (before this fix the parent's
  // shortcode tokenizer made it a kind-less chip); a legacy item token's `~rep_item~` is strikethrough Markdown (as before this fix);
  // an escaped tilde is never a token separator
  ['legacy person label', 'L [@Jane Q. Doe~Ab9] x', ['"L "', '@user:Ab9', '" x"']],
  ['legacy item label', 'L [#Buffer A~rep_item~zz] x', ['"L [#Buffer A"', 'strike"rep_item"', '"zz] x"']],
  ['escaped separator', 'See [#**check** \\~rep_item~7]', ['"See [#"', 'bold"check"', '" ~rep_item~7]"']],
  ['adjacent', '[@user~1][#item~rep_item~2]tail', ['@user:1', '@item:2', '"tail"']],
  ['in brackets', '[[@user~1]]', ['"["', '@user:1', '"]"']],
  ['text before an inner token kept', 'See [#note **check** [#item~rep_item~7]', ['"See [#note "', 'bold"check"', '" "', '@item:7']],
  ['marks around', '**b [#item~rep_item~7]** ~~s [@user~1] t~~', ['bold"b "', '@item:7', '" "', 'strike"s "', '@user:1', 'strike" t"']],
  ['inline code literal', 'C `[#item~rep_item~7]`', ['"C "', 'code"[#item~rep_item~7]"']],
  ['token in code after a bracket', 'See [#note `[#item~rep_item~7]`', ['"See [#note "', 'code"[#item~rep_item~7]"']],
  ['token in code after a bracket (person)', '[@a `[@user~1]` b', ['"[@a "', 'code"[@user~1]"', '" b"']],
  ['code block literal', '```\n[#item~rep_item~7] [@user~1]: x\n```', ['"[#item~rep_item~7] [@user~1]: x"']],
  ['shortcode stays text', 'S [@ id="5" label="Bob"]', ['"S [@ id="5" label="Bob"]"']],
  ['colon: not a definition', '[#item~rep_item~7]: thawed\n\n[@user~1]: ok', ['@item:7', '": thawed"', '@user:1', '": ok"']],
  ['colon + url suffix kept', '[#item~rep_item~7]: http://e.test "t"', ['@item:7', '": "', 'link=http://e.test"http://e.test"', '" "t""']],
  ['colon in list / quote', '- [#item~rep_item~7]: a\n\n> [@user~1]: b', ['@item:7', '": a"', '@user:1', '": b"']],
  ['table cells', '| a | b |\n|---|---|\n| [#item~rep_item~7] | [@user~1]: c |', ['"a"', '"b"', '@item:7', '@user:1', '": c"']],
  ['real definition still works', '[ref]: http://x.test\n\nsee [l][ref]', ['"see "', 'link=http://x.test"l"']],
  // a bare URL right before a token: the chip is kept; the autolink's address includes the token text (GFM, as before this fix)
  ['bare url before a token', 'see https://e.test/p/[#item~rep_item~7] x', ['"see "', 'link=https://e.test/p/[#item~rep_item~7]"https://e.test/p/"', '@item:7', '" x"']],
  // documented limitation: an angle-bracket autolink keeps the token in its address (the chip is restored in the link text)
  ['angle-bracket autolink', '<https://e.test/p/[#item~rep_item~7]>', ['link=https://e.test/p/[#item~rep_item~7]"https://e.test/p/"', '@item:7']],
  // mentions take precedence over Markdown link syntax for an exact token label (as core's token semantics and the person token before)
  ['token label + relative link', '[#item~rep_item~7](/inventory/7)', ['@item:7', '"(/inventory/7)"']],
  // canonical tokens are reserved: never a reference-definition label (the definition line is a chip + text, the reference stays text)
  ['token as reference label', '[details][@user~1]\n\n[@user~1]: /details', ['"[details]"', '@user:1', '@user:1', '": /details"']],
  ['token as reference label, case variant definition', '[details][@user~1]\n\n[@USER~1]: /details', ['"[details]"', '@user:1', '@user:1', '": /details"']],   // (splitTokens reads the legacy-label text as a mention)
  ['token after link text', '[see](http://x.test)[@user~1]', ['link=http://x.test"see"', '@user:1']],
  ['image reference', '![gel](scinote-image:Zz9qQ) after', ['img:Zz9qQ', '" after"']],
  ['underline after text and between chips', 'a <u>u1</u> [@user~1]<u>u2</u>[#item~rep_item~7] <U>u3</U>', ['"a "', 'underline"u1"', '" "', '@user:1', 'underline"u2"', '@item:7', '" "', 'underline"u3"']],
];
for (const [name, text, want] of IMPORTS) eq(name, flat(imp(text)), want);
checks += 1; if (JSON.stringify(imp('m [@user~1] [#item~rep_item~2]')).includes('"attrs":{}')) failures.push('kind-less mention');
eq('URLs and tokens without spaces keep the chips', mentions(imp('https://e.test/p/[#item~rep_item~7]https://e.test/q/[@user~1]x')), ['item:7', 'user:1']);

// --- export -> import -> export
const P = (...c) => ({ type: 'paragraph', content: c });
const T = (text, marks) => ({ type: 'text', text, ...(marks ? { marks: marks.map((type) => ({ type })) } : {}) });
const M = (kind, id) => ({ type: 'mention', attrs: { kind, id } });
const DOCS = {
  mixed: [P(T('A '), M('user', 'abc'), T(' at ~5 mL '), M('item', '7'), T('b', ['bold']), M('item', 'Q1'), T(' gone', ['strike'])), P(M('user', '1'), M('item', '2'))],
  colon: [P(M('item', '7'), T(': thawed')), P(M('user', '1'), T(': ok'))],
  list: [{ type: 'bulletList', content: [{ type: 'listItem', content: [P(M('item', '7'), T(': in list'))] }] }],
  table: [{ type: 'table', content: [{ type: 'tableRow', content: [{ type: 'tableHeader', content: [P(T('h'))] }] },
    { type: 'tableRow', content: [{ type: 'tableCell', content: [P(M('item', '7'), T(': c'))] }] }] }],
  url: [P(T('see https://e.test/path/ '), M('item', '7'), T(' end'))],
  code: [P(T('[#item~rep_item~7]', ['code'])), { type: 'codeBlock', content: [T('[@user~1]: x')] }],
  underline: [P(T('u', ['underline']), M('item', '7'), T(' and '), T('bold u', ['bold', 'underline']))],
  image: [P({ type: 'image', attrs: { token: 'Zz9qQ', alt: 'gel' } })],
};
for (const [name, content] of Object.entries(DOCS)) {
  const doc = { type: 'doc', content }, md1 = markdown().serialize(doc), back = imp(md1), md2 = markdown().serialize(back);
  eq(`${name}: mentions after round trip`, mentions(back), mentions(doc));
  if (name !== 'url') eq(`${name}: export stable`, md2, md1);   // (url: bare URL text becomes an autolink on import - GFM, pre-existing)
}

// --- one registration per page; the global marked instance is not touched
const ext = () => markdown().markedInstance.defaults.extensions.inline.length;
const n0 = ext();
for (let i = 0; i < 20; i++) { markdown().parse('x [@user~1]'); markdown().serialize({ type: 'doc', content: DOCS.mixed }); }
eq('no tokenizer accumulation', ext(), n0);
eq('global marked untouched', globalMarked.defaults.extensions, null);

// --- cost: a long unclosed run of `[@` (was cubic) and such a run inside a code span
for (const [name, text, ms] of [['8 KB [@ run', `x ${'[@'.repeat(4000)}`, 1000], ['800 KB [@ run in code', `${'x '.repeat(10)}\`${'[@'.repeat(400000)}\``, 2000]]) {
  const t0 = performance.now(); markdown().parse(text); const took = performance.now() - t0;
  checks += 1; if (took > ms) failures.push(`${name}: ${Math.round(took)} ms > ${ms} ms`);
}
// chip+colon lines (definitions before the fix, so they skipped inline parsing) through the full import path: every chip survives
// (110 KB; their cost is that of any chip or link line in Tiptap's Markdown parser, which is super-linear on its own - pre-existing)
// (one paragraph at the 1 MB limit: 40000 chips; separate paragraphs: 5000 - Tiptap's list/task-list block rules rescan the rest of the
// document per paragraph, pre-existing and identical for paragraphs without chips)
for (const [name, text, n, ms] of [['chip+colon lines, one paragraph (880 KB)', '[#item~rep_item~7]: x\n'.repeat(40000), 40000, 3000],
  ['chips between words, one paragraph (1 MB)', 'a [@user~1] b [#item~rep_item~7]\n'.repeat(30000), 60000, 3000],
  ['chip+colon paragraphs', '[@user~1]: x\n\n'.repeat(5000), 5000, 4000]]) {
  const t0 = performance.now(); const got = mentions(imp(text)).length; const took = performance.now() - t0;
  eq(`${name}: chips`, got, n);
  checks += 1; if (took > ms) failures.push(`${name}: ${Math.round(took)} ms > ${ms} ms`);
}
// the page's manager has exactly one underline and one link extension
{ const names = markdown().extensions.map((e) => e.name);
  eq('one underline / link extension', [names.filter((x) => x === 'underline').length, names.filter((x) => x === 'link').length], [1, 1]); }

if (failures.length) { console.log(failures.join('\n')); process.exit(1); }
console.log(`ok ${checks} checks`);
