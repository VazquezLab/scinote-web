// SPDX-License-Identifier: MPL-2.0
// The browser's Markdown export / import / draft-recovery converter (the sync server never parses Markdown).
//   toMarkdown(json)      -> string   (ALWAYS use this for export; never markdown().serialize directly)
//   exportReport(json)    -> { mergedTables, legacyLanguages, styled, richCells }   what the export changes (confirm / notice)
//   markdown().parse(md)  -> ProseMirror JSON
import { Node } from '@tiptap/core';
import { MarkdownManager } from '@tiptap/markdown';
import { Marked } from 'marked';
import Underline from '@tiptap/extension-underline';
import { CodeBlock } from '@tiptap/extension-code-block';
import Blockquote from '@tiptap/extension-blockquote';
import { MD_KIND } from './callout.js';
import { FENCES } from './science.js';
import { parseStructure, parseTimer, parseAlignment, parseNetwork, newId } from './blocks.js';
import { schemaExtensions } from './schema.js';
import { MD_TOKEN, validMention, tokenFor } from './mention-node.js';
import { getSchema } from '@tiptap/core';
import { mapFormulaTables } from './formula-notes.js';
import { FormulaError, parse, parseHeader } from './formula.js';

// ONE Markdown manager per page, on its OWN marked instance (a MarkdownManager registers its tokenizers with its marked instance; the
// default is the global one, which gained another copy on every export / import). Its `def` rule never takes a mention token for a link
// reference definition: `[#item~rep_item~7]: thawed` is a paragraph that starts with a chip, not a definition (it vanished on import).
const TOKEN_DEF = new RegExp(`^ {0,3}${MD_TOKEN.source.slice(1)}:`, 'i');   // i: marked matches reference labels case-insensitively
const tokenGuards = {
  def: (src) => (TOKEN_DEF.test(src) ? undefined : false)     // undefined: no definition here; false: marked's own rule
};
// Underline's own Markdown start() hint lowercases and searches the rest of the paragraph at every inline step (quadratic on a paragraph
// full of chips); marked's text rule already stops before every '<', so the hint is not needed (same as the mention tokenizer).
const MdUnderline = Underline.extend({ markdownTokenizer: { ...Underline.config.markdownTokenizer, start: () => -1 } });

// Code blocks: the language is normalized ONCE, at import, to the first word of the info string if it is a plain token
// (`python linenos` -> python, anything else -> none); export writes a TILDE fence one longer than the longest tilde run in the body
// (a "```" line inside the code can no longer end it).
export const normLanguage = (lang) => { const w = String(lang || '').trim().split(/\s+/)[0] || ''; return /^[\w+-]{1,30}$/.test(w) ? w : null; };
// Science blocks (science.js): a fence whose info string is EXACTLY a reserved word and whose body is valid as written becomes the
// block; anything else stays a code block. An ORDINARY code block whose language is a reserved word is exported as `<lang> obt-code`, so
// it never turns into a block on re-import (the language normalisation below restores `<lang>`). Imported timers get fresh ids (a copy
// never shares another timer's local countdown).
const RESERVED = Object.fromEntries(Object.entries(FENCES).map(([type, word]) => [word, type]));
function scienceBlock(token, h) {
  // the info string AS WRITTEN (token.lang is unescaped by marked: "obt\\-timer" must not count)
  const info = /^ {0,3}(?:`{3,}|~{3,})([^\n]*)/.exec(String(token.raw || ''))?.[1].trim() ?? '';
  const type = Object.hasOwn(RESERVED, info) ? RESERVED[info] : null;
  if (!type) return null;
  const body = String(token.text || '');
  switch (type) {
    case 'obtStructure': { const a = parseStructure(body); return a && h.createNode(type, a); }
    case 'obtAlignment': { const a = parseAlignment(body); return a && h.createNode(type, a); }
    case 'obtTimer': { const a = parseTimer(body); return a && h.createNode(type, { ...a, timerId: newId('t') }); }
    case 'obtNetwork': { const n = parseNetwork(body, { exact: false }); return n && h.createNode(type, n.attrs, n.views.map((v) => h.createNode('obtNetworkView', v))); }
    default: return null;
  }
}
const MdCodeBlock = CodeBlock.extend({
  parseMarkdown: (token, h) => {
    // (a fence may be indented up to 3 spaces, also inside list items: marked already classified the token as code)
    const raw = String(token.raw || '').replace(/^[ \t]+/, '');
    if (!raw.startsWith('```') && !raw.startsWith('~~~') && token.codeBlockStyle !== 'indented') return [];
    if (token.codeBlockStyle !== 'indented') { const b = scienceBlock(token, h); if (b) return b; }
    return h.createNode('codeBlock', { language: normLanguage(token.lang) }, token.text ? [h.createTextNode(token.text)] : []);
  },
  renderMarkdown: (node) => {
    const text = (node.content || []).map((c) => c.text || '').join('');
    let longest = 0, run = 0;                          // bounded scan (no spread of a huge match list)
    for (let i = 0; i < text.length; i++) { run = text[i] === '~' ? run + 1 : 0; if (run > longest) longest = run; }
    const fence = '~'.repeat(Math.max(3, longest + 1)), lang = normLanguage(node.attrs?.language);
    return `${fence}${lang ? ` ${lang}${Object.hasOwn(RESERVED, lang) ? ' obt-code' : ''}` : ''}\n${text}\n${fence}`;
  }
});
// Callouts (callout.js) are exported as a blockquote whose FIRST paragraph is exactly the marker line `[!CRITICAL] title`; on import such
// a quote becomes a callout again. The marker must be unescaped in the source (token raw): a quote that only starts with the text "[!"
// is exported escaped (`\[!`) and stays a quote.
const MARKER = /^\[!(CRITICAL|PAUSE|CALLOUT)\](?=[ \t]|$)/;
const MdBlockquote = Blockquote.extend({
  parseMarkdown: (token, h) => {
    const quote = () => h.createNode('blockquote', undefined, (h.parseBlockChildren || h.parseChildren)(token.tokens || []));
    const blocks = (token.tokens || []).filter((t) => t.type !== 'space');
    const first = blocks[0];
    const m = first?.type === 'paragraph' && !/\n/.test(first.raw.trim()) ? MARKER.exec(first.raw) : null;
    if (!m) return quote();
    // remove the marker at the TOKEN level, before the title's inline Markdown is read (a `[!CRITICAL]: /x` definition elsewhere makes
    // the marker a link token; a marker split over text tokens is consumed piecewise); anything else spanning it -> an ordinary quote
    let drop = m[0].length; const rest = [];
    for (const t of first.tokens || []) {
      if (drop === 0) { rest.push(t); continue; }
      const raw = t.raw || '';
      if (raw.length <= drop) { drop -= raw.length; continue; }
      if (t.type !== 'text' && t.type !== 'escape') return quote();
      const cut = raw.slice(drop); drop = 0;
      rest.push({ ...t, raw: cut, text: cut, tokens: undefined });
    }
    if (drop > 0) return quote();
    if (rest[0] && (rest[0].type === 'text') && /^[ \t]+/.test(rest[0].raw)) {
      const t = rest[0].raw.replace(/^[ \t]+/, '');
      if (t) rest[0] = { ...rest[0], raw: t, text: t }; else rest.shift();
    }
    const title = h.parseInline(rest).filter((n) => n.type === 'text');
    const body = (h.parseBlockChildren || h.parseChildren)(blocks.slice(1));
    return h.createNode('details', { kind: MD_KIND[m[1]] }, [
      h.createNode('detailsSummary', null, title),
      h.createNode('detailsContent', null, body.length ? body : [h.createNode('paragraph', null, [])])
    ]);
  }
});
// A raw inline HTML fragment written by the sub/superscript pre-pass below (Markdown export only; never part of a document).
const RawInline = Node.create({ name: 'obtRawInline', group: 'inline', inline: true, atom: true,
  addAttributes() { return { html: { default: '' } }; }, renderMarkdown: (node) => node.attrs?.html || '' });

const markdownExtensions = () => schemaExtensions().flatMap((e) => (e.name === 'starterKit'
  ? [e.configure({ underline: false, codeBlock: false, blockquote: false }), MdUnderline, MdCodeBlock, MdBlockquote] : [e])).concat(RawInline);
let mdManager = null;
export const markdown = () => {
  if (!mdManager) {
    const marked = new Marked();
    marked.use({ tokenizer: tokenGuards });
    mdManager = new MarkdownManager({ marked, extensions: markdownExtensions() });
  }
  return mdManager;
};

// ---- sub/superscript: Markdown has no syntax for them and the default export DROPPED them (`10<sup>6</sup>` -> `106`). Every maximal run
// of inline content that carries a sub/superscript mark is written ONCE as an inline-HTML fragment from the original content (one fixed
// mark -> tag table, the tags the schema renders); its text is HTML-escaped and every Markdown-significant character is a numeric
// character reference, so marked can never read a code span / emphasis / link / table delimiter across the tags. Whitespace at a run's
// edges is written outside the fragment (an isolated fragment's edge space would be trimmed). Colour / highlight marks are not
// written (the export notice says so). The import already parses these tags.
const TAGS = [['link', 'a'], ['bold', 'strong'], ['italic', 'em'], ['underline', 'u'], ['strike', 's'], ['code', 'code'], ['subscript', 'sub'], ['superscript', 'sup']];
const esc = (t) => String(t).replace(/[&<>"`*_~[\]\\!|:#]/g, (c) => `&#${c.charCodeAt(0)};`);
const isSubSup = (n) => n.type === 'text' && (n.marks || []).some((m) => m.type === 'subscript' || m.type === 'superscript');
function fragmentHtml(nodes) {
  return nodes.map((n) => {
    if (n.type === 'mention') return validMention(n.attrs?.kind, n.attrs?.id) ? esc(tokenFor(n.attrs.kind, n.attrs.id)) : '';
    if (n.type === 'hardBreak') return '<br>';
    let html = esc(n.text || '');
    const marks = new Map((n.marks || []).map((m) => [m.type, m]));
    for (const [type, tag] of [...TAGS].reverse()) {
      const m = marks.get(type); if (!m) continue;
      const attrs = tag === 'a' ? ` href="${esc(m.attrs?.href || '')}"` : '';
      html = `<${tag}${attrs}>${html}</${tag}>`;
    }
    return html;
  }).join('');
}
function subSupPrepass(node) {
  if (!node.content) return node;
  if (!node.content.some(isSubSup)) return { ...node, content: node.content.map(subSupPrepass) };
  const out = [];
  for (let i = 0; i < node.content.length;) {
    if (!isSubSup(node.content[i])) { out.push(subSupPrepass(node.content[i])); i += 1; continue; }
    // the run: sub/sup text plus text / mentions that touch it (no images: they stay Markdown images)
    let j = i;
    while (j < node.content.length && (isSubSup(node.content[j]) || (j > i && ['mention'].includes(node.content[j].type) && isSubSup(node.content[j + 1] || {})))) j += 1;
    const run = node.content.slice(i, j).map((n) => ({ ...n }));
    const first = run[0], last = run[run.length - 1];
    const lead = /^\s*/.exec(first.text || '')[0], trail = last.type === 'text' ? /\s*$/.exec(last.text.slice(first === last ? lead.length : 0))[0] : '';
    if (lead) first.text = first.text.slice(lead.length);
    if (trail) last.text = last.text.slice(0, last.text.length - trail.length);
    if (lead) out.push({ type: 'text', text: lead });
    out.push({ type: 'obtRawInline', attrs: { html: fragmentHtml(run.filter((n) => n.type !== 'text' || n.text)) } });
    if (trail) out.push({ type: 'text', text: trail });
    i = j;
  }
  return { ...node, content: out };
}

export function toMarkdown(json) {
  return markdown().serialize(subSupPrepass(formulaExport(json)));
}

// ---- column formulas (formula-notes.js): the header is written "Name := expression" and the computed cells carry their values;
// on import such a header becomes the formula again and the column's cells are emptied.
const textParagraph = (text) => ({ type: 'paragraph', content: text ? [{ type: 'text', text }] : [] });
let formulaSchema = null;
function formulaExport(json) {
  if (!JSON.stringify(json).includes('"obtFormula":"')) return json;
  formulaSchema ||= getSchema(schemaExtensions());
  return mapFormulaTables(formulaSchema, json, (cell, c) => ({ ...cell, content: [textParagraph(c.header ? `${c.name} := ${c.expr}` : c.value)] }));
}
const plainText = (n) => (n.type === 'text' ? n.text : (n.content || []).map(plainText).join(n.type === 'tableCell' || n.type === 'tableHeader' ? '\n' : ''));
const readable = (expr) => {
  try { parse(expr); return true; } catch (e) { if (e instanceof FormulaError) return false; throw e; }
};
// images that cannot travel: a data: URI is never stored (convert.js refuses it, so the note would stop saving), and, with
// `tokens`, another task's image reference; each becomes a visible marker. Returns { json, dropped }.
const INLINE_PARENTS = new Set(['paragraph', 'heading', 'detailsSummary']);
export function dropImages(json, { tokens = false } = {}) {
  let dropped = 0;
  const clean = (n) => {
    if (!n.content) return n;
    return { ...n, content: n.content.map((c) => {
      const src = String(c.attrs?.src || '');
      if (c.type !== 'image' || !(/^\s*data:/i.test(src) || (tokens && (c.attrs?.token || /^\s*scinote-image:/i.test(src))))) return clean(c);
      dropped += 1;
      const marker = { type: 'text', text: '[Image not imported]' };
      return INLINE_PARENTS.has(n.type) ? marker : { type: 'paragraph', content: [marker] };   // a lone image sits in a block container
    }) };
  };
  const out = clean(json);
  return { json: out, dropped };
}
export function formulaImport(json) {
  if (json.type !== 'table') return json.content ? { ...json, content: json.content.map(formulaImport) } : json;
  const [head, ...rows] = json.content || [];
  if (!head || rows.some((r) => r.content?.[0]?.type === 'tableHeader') || (head.content || []).some((c) => c.type !== 'tableHeader')) return json;
  const columns = new Set();
  const cells = head.content.map((cell, col) => {
    const header = parseHeader(plainText(cell).trim());
    if (!header?.expr || header.expr.length > 500 || !readable(header.expr)) return cell;   // unreadable: stays text
    columns.add(col);
    return { ...cell, attrs: { ...cell.attrs, obtFormula: header.expr }, content: [textParagraph(header.name)] };
  });
  if (!columns.size) return json;
  return { ...json, content: [{ ...head, content: cells }, ...rows.map((row) => ({
    ...row, content: row.content.map((cell, col) => (columns.has(col) ? { ...cell, content: [textParagraph('')] } : cell))
  }))] };
}

// ---- what an export cannot keep (asked before download / named in the notice)
export function exportReport(json) {
  const r = { mergedTables: 0, legacyLanguages: 0, styled: false, richCells: 0 };
  const walk = (n, inCell) => {
    if (n.type === 'table' && JSON.stringify(n).match(/"(colspan|rowspan)":([2-9]|\d\d)/)) r.mergedTables += 1;
    if (n.type === 'codeBlock' && n.attrs?.language && normLanguage(n.attrs.language) !== n.attrs.language) r.legacyLanguages += 1;
    if ((n.type === 'paragraph' || n.type === 'heading') && n.attrs?.textAlign) r.styled = true;
    for (const m of n.marks || []) {
      if (m.type === 'textStyle' && (m.attrs?.color || m.attrs?.backgroundColor)) r.styled = true;
    }
    if ((n.type === 'tableCell' || n.type === 'tableHeader') && ((n.content || []).length > 1 || (n.content || []).some((c) => c.type !== 'paragraph'))) r.richCells += 1;
    (n.content || []).forEach((c) => walk(c, inCell || n.type === 'tableCell' || n.type === 'tableHeader'));
  };
  walk(json, false);
  return r;
}
