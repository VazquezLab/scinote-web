// SPDX-License-Identifier: MPL-2.0
// Server-side conversions for the sync server (bundled to sync/convert.bundle.mjs; yjs and happy-dom stay external so the server's own
// single copies are used). Same schema as the browser (schema.js).
//   htmlToUpdate(html)  -> { update, json, digest, roomId, clientId, report }   legacy/core HTML -> Yjs update (deterministic)
//   ydocToHtml(ydoc)    -> string                     mirror for my_modules.description (mentions as core token text)
import * as Y from 'yjs';
import { createHash, randomBytes } from 'node:crypto';
import { Window } from 'happy-dom';
import { getSchema } from '@tiptap/core';
import { generateHTML, generateJSON } from '@tiptap/html/server';
import { prosemirrorJSONToYXmlFragment, yXmlFragmentToProsemirrorJSON } from '@tiptap/y-tiptap';
import { EditorState } from '@tiptap/pm/state';
import { fixTables } from '@tiptap/pm/tables';
import { schemaExtensions, schemaFingerprint, SCHEMA_VERSION, FIELD } from './schema.js';
export const SCHEMA_FP = schemaFingerprint();
// Fingerprints of EARLIER schemas whose stored notes have been VERIFIED to be edited safely by this one (add one only after checking
// that its attribute semantics are unchanged); any other recorded fingerprint locks the note read-only.
export const COMPATIBLE_SCHEMA_FPS = ["d621a1f977fb281b", "bfef369b95e2b5a5", "6cf854d19eb6d40b", "e5d612e09b9091c2", "d2fd55d5fba50a83"];   // + v4 (v5 only adds tableHeader.obtFormula)   // + v3 (schema v4 only adds the five science node types: test/schema_compat_unit.mjs)   // + v2 (schema v3 only adds the three callout node types: checked by test/schema_compat_unit.mjs)   // v1 and v2-before-checklists: additions only   // schema v1 (P1 steps 1-3): v2 only ADDS node types and attributes
// EXPLICIT conversion version: bump on ANY change to how HTML becomes a document (parse rules, token handling, normalization).
// It is part of the room identity, so a different conversion of the same HTML is a different note history (never merged).
export const CONVERT_VERSION = 4;   // 2: Critical / Pause callout markup (callout.js) parses to details nodes
                                    // 3: science block markup (science.js) parses to block nodes
                                    // 4: column formula markup (legacy.js) parses to header cell attributes; computed values are dropped
import { ObtMention, validMention, tokenFor } from './mention-node.js';
import { PRESERVED_PROPS, parseDecls } from './legacy.js';
import { canon, canonDiff } from './canon.js';
import { withLabels } from './callout.js';
import { BLOCK_TYPES, blockParts } from './science.js';
import { mapFormulaTables } from './formula-notes.js';
export const canonApi = { canon, canonDiff };

// The mirror writes mentions as SciNote's own token text, which core renders/links with its own permission checks.
const MirrorMention = ObtMention.configure({
  renderHTML: ({ node }) => (validMention(node.attrs.kind, node.attrs.id) ? tokenFor(node.attrs.kind, node.attrs.id) : '')
});
const editorExtensions = schemaExtensions();
const mirrorExtensions = schemaExtensions(MirrorMention);
const schema = getSchema(editorExtensions);

// seedDigest = sha256 of the raw seed HTML (Rails compares it with the current description on the first commit).
// roomId = the note history's identity: the seed digest under THIS conversion and schema version. The seed's Yjs clientID is derived
// from it, so two initializers of the same input under the same versions produce byte-identical structs (a merge cannot duplicate),
// while any other seed or conversion is a different identity (clients and drafts of another identity are never merged).
export const seedDigest = (src) => createHash('sha256').update(src, 'utf8').digest('hex');
// (the structural fingerprint is included too: two builds whose schemas differ structurally never share a seed history or clientID,
// even if nobody bumped a version number)
export const roomIdFor = (digest) => createHash('sha256').update(`obt-room|c${CONVERT_VERSION}|s${SCHEMA_VERSION}|f${SCHEMA_FP}|${digest}`, 'utf8').digest('hex');
export const seedClientId = (roomId) => 1 + (parseInt(roomId.slice(0, 8), 16) % 2 ** 30);

import { TOKEN, splitTokens } from './tokens.js';

// FAST FIRST GATE: an allow-list of the elements and attributes SciNote's TinyMCE produces (see legacy.js). Anything outside it is lossy.
// The AUTHORITY is the result comparison below (canon(source) == canon(mirror)); the allow-list only catches the unknown cheaply.
const WIDTH_STYLE = /^\s*(((min-)?width):\s*[\d.]+(px|%);?\s*)+$/;
const INLINE_STYLE_PROPS = new Set(['color', 'background-color', 'text-decoration']);
const BLOCK_ATTRS = ['style=block', 'dir'];
const CELL = ['colspan', 'rowspan', 'colwidth', 'data-colwidth', ...BLOCK_ATTRS];
const SUPPORTED = {
  p: [...BLOCK_ATTRS, 'class=callout-summary', 'class=block-title', 'class=formula'], h1: BLOCK_ATTRS, h2: BLOCK_ATTRS, h3: BLOCK_ATTRS, h4: BLOCK_ATTRS, h5: BLOCK_ATTRS, h6: BLOCK_ATTRS,
  blockquote: BLOCK_ATTRS, ul: BLOCK_ATTRS, ol: ['start', 'type', ...BLOCK_ATTRS], li: [...BLOCK_ATTRS, 'class=task'], hr: [], br: [], div: ['class=callout', 'class=block'],
  strong: [], b: [], em: [], i: [], s: [], strike: [], del: [], u: [], sub: [], sup: [], code: ['class=language-under-pre'], pre: ['class=language', 'class=block-data'],
  a: ['href', 'target', 'rel', 'id'], img: ['src', 'alt', 'title', 'width', 'height', 'data-mce-token', 'data-source-type', 'class=img-responsive'],
  table: ['style=block', 'border'], thead: [], tbody: [], tfoot: [], tr: ['style=block'], th: CELL, td: CELL,
  colgroup: [], col: ['style=width'],
  span: ['data-type', 'data-kind', 'data-id', 'class=obt-mention', 'class=calc', 'style=inline']
};
const declsOk = (value, pred) => parseDecls(value).every(([prop, v]) => pred(prop, v));
function conversionIssues(root) {
  const issues = new Set();
  for (const el of root.querySelectorAll('*')) {
    const tag = el.tagName.toLowerCase(), allowed = SUPPORTED[tag];
    if (!allowed) { issues.add(tag); continue; }
    for (const { name, value } of [...el.attributes]) {
      const ok = allowed.includes(name)
        || (name === 'style' && allowed.includes('style=block') && declsOk(value, (prop) => PRESERVED_PROPS.has(prop) || prop === 'min-width'))   // min-width: generated by the editor's tables
        || (name === 'style' && allowed.includes('style=inline') && declsOk(value, (prop, v) => INLINE_STYLE_PROPS.has(prop) && (prop !== 'text-decoration' || /^(underline|line-through)$/.test(v))))
        || (name === 'class' && allowed.includes('class=callout') && /^obt-callout( obt-callout--(critical|pause))?$|^obt-callout__content$/.test(value.trim()))
        || (name === 'class' && allowed.includes('class=callout-summary') && /^obt-callout__(summary|label)$/.test(value.trim()))
        || (name === 'class' && allowed.includes('class=block') && /^obt-block obt-block--(structure|alignment|timer|network)$/.test(value))   // science blocks (science.js)
        || (name === 'class' && allowed.includes('class=block-title') && value === 'obt-block__title')
        || (name === 'class' && allowed.includes('class=block-data') && value === 'obt-block__data')
        || (name === 'class' && allowed.includes('class=language-under-pre') && el.parentElement?.tagName.toLowerCase() === 'pre' && /^language-[\w+-]{1,30}$/.test(value.trim()))
        || (name === 'style' && allowed.includes('style=width') && (value.trim() === '' || WIDTH_STYLE.test(value)))
        || (name === 'class' && allowed.includes('class=obt-mention') && value.trim() === 'obt-mention')
        || (name === 'class' && allowed.includes('class=language') && /^language-[\w+-]{1,30}$/.test(value.trim()))
        || (name === 'class' && allowed.includes('class=img-responsive') && value.trim() === 'img-responsive')   // added by core on save
        || (name === 'class' && allowed.includes('class=formula') && value === 'obt-formula' && el.parentElement?.tagName.toLowerCase() === 'th')   // column formulas
        || (name === 'class' && allowed.includes('class=calc') && value === 'obt-calc')
        || (name === 'class' && allowed.includes('class=task') && /^task-list-item( checked)?$/.test(value.trim()));   // checklists
      if (!ok) issues.add(`${tag}[${name}]`);
      if (tag === 'img' && name === 'src' && /^data:/i.test(value)) issues.add('img[src=data:]');   // never kept (see legacy.js)
    }
  }
  return [...issues].sort();
}
const norm = (t) => (t || '').replace(/\s+/g, ' ').trim();
// (a science block's text is its generated title + data, as in its mirror)
const jsonText = (n) => (n.type === 'text' ? n.text : n.type === 'mention' ? ' ' : BLOCK_TYPES.includes(n.type) ? (({ title, data }) => `${title} ${data}`)(blockParts(n))
  : (n.content || []).map(jsonText).join(' '));

// Apply the normalizations the browser editor would otherwise perform on load (each would be an unrequested write by the first
// editor who merely opens the note): prosemirror-tables' fixTables, and TrailingNode's empty paragraph after a non-paragraph last block.
function normalize(json) {
  let state = EditorState.create({ schema, doc: schema.nodeFromJSON(json) });
  const tr = fixTables(state);
  if (tr) state = state.apply(tr);
  let doc = state.doc;
  if (doc.lastChild && doc.lastChild.type.name !== 'paragraph') doc = doc.copy(doc.content.addToEnd(schema.nodes.paragraph.create()));
  // the parser reads an absent background / text colour as "" (an empty CSS value); the editor's own marks hold null: same meaning, one form
  const out = doc.toJSON();
  const fix = (n) => { for (const m of n.marks || []) if (m.type === 'textStyle' && m.attrs) for (const k of ['color', 'backgroundColor']) if (m.attrs[k] === '') m.attrs[k] = null; (n.content || []).forEach(fix); };
  fix(out);
  return out;
}

export function htmlToUpdate(html) {
  const src = String(html || '');
  const json = normalize(splitTokens(generateJSON(src, editorExtensions)));
  const digest = seedDigest(src), roomId = roomIdFor(digest);
  const doc = new Y.Doc();
  doc.clientID = seedClientId(roomId);
  prosemirrorJSONToYXmlFragment(schema, json, doc.getXmlFragment(FIELD));
  const update = Y.encodeStateAsUpdate(doc);
  doc.destroy();
  // Report what the conversion could not keep (never silently): anything outside the allow-list, and (secondary) text that did not survive.
  const win = new Window();
  let unsupported = [], srcText = '';
  try {
    const box = win.document.createElement('div'); box.innerHTML = src;
    unsupported = conversionIssues(box);
    box.querySelectorAll('div.obt-callout > p.obt-callout__label').forEach((n) => n.remove());   // generated, never content (canon checks it)
    box.querySelectorAll('th > p.obt-formula, span.obt-calc').forEach((n) => n.remove());   // a formula is an attribute, values are generated
    srcText = norm(box.textContent.replace(TOKEN, ' '));
  } finally { win.happyDOM.close(); }
  const outText = norm(jsonText(json));
  const textLoss = srcText.length ? Math.max(0, 1 - outText.length / srcText.length) : 0;
  // AUTHORITY: compare the result. Our mirror of the converted document must be canonically identical to the source.
  let diff = null;
  try { const d = new Y.Doc(); Y.applyUpdate(d, update); diff = canonDiff(canon(src), canon(ydocToHtml(d))); d.destroy(); }
  catch (e) { diff = { error: e.message }; }
  // the converted document must satisfy the schema (e.g. a node where its parent does not allow it): otherwise never "lossless"
  try { schema.nodeFromJSON(json).check(); } catch (e) { diff = diff || { error: `invalid document: ${e.message}` }; }
  const lossy = unsupported.length > 0 || textLoss > 0.02 || diff !== null;
  return { update, json, digest, roomId, clientId: doc.clientID, report: { unsupported, textLoss, diff, lossy } };
}

// Can THIS editor schema represent a stored document exactly? (A stored note written by another schema could otherwise be opened by a
// current editor, which drops what it cannot represent and commits the deletion.) Every element type, element attribute, mark and mark
// attribute must exist in the current schema, and the content must satisfy its content rules. Returns a list of issues ([] = compatible).
const baseMark = (k) => k.replace(/--[A-Za-z0-9+/=]+$/, '');   // y-prosemirror suffixes coexisting marks with --<hash>
export function schemaIssues(ydoc) {
  const issues = new Set();
  const walk = (el) => {
    for (const child of el.toArray()) {
      if (child instanceof Y.XmlElement) {
        const type = schema.nodes[child.nodeName];
        if (!type) { issues.add(`node:${child.nodeName}`); continue; }
        for (const a of Object.keys(child.getAttributes())) if (!(a in (type.spec.attrs || {}))) issues.add(`${child.nodeName}[${a}]`);
        // never store an inline data: image (core would extract it into a NEW attachment on every save) - whatever the client sent
        if (child.nodeName === 'image' && /^\s*data:/i.test(String(child.getAttribute('src') || ''))) issues.add('image[src=data:]');
        walk(child);
      } else if (child instanceof Y.XmlText) {
        for (const op of child.toDelta()) {
          for (const [k, v] of Object.entries(op.attributes || {})) {
            const mark = schema.marks[baseMark(k)];
            if (!mark) { issues.add(`mark:${baseMark(k)}`); continue; }
            for (const a of Object.keys(v && typeof v === 'object' ? v : {})) if (!(a in (mark.spec.attrs || {}))) issues.add(`${baseMark(k)}[${a}]`);
          }
        }
      }
    }
  };
  walk(ydoc.getXmlFragment(FIELD));
  if (!issues.size) {
    try { schema.nodeFromJSON(yXmlFragmentToProsemirrorJSON(ydoc.getXmlFragment(FIELD))).check(); } catch (e) { issues.add(`content: ${e.message}`); }
  }
  return [...issues].sort();
}

// User ids (Base62, as in core tokens) of the user MENTION NODES in a document: what was really mentioned (a token typed inside code is
// text, not a mention node, so it never notifies anyone).
export function mentionedUsers(ydoc) {
  const ids = new Set();
  let skip = new Set();                          // content of computed cells is ignored everywhere, mentions too
  const json = yXmlFragmentToProsemirrorJSON(ydoc.getXmlFragment(FIELD));
  const visit = (n) => {
    if (skip.has(n)) return;
    if (n.type === 'mention' && n.attrs?.kind === 'user' && /^[0-9a-zA-Z]{1,12}$/.test(String(n.attrs.id || ''))) ids.add(String(n.attrs.id));
    (n.content || []).forEach(visit);
  };
  let doc = json;
  if (hasFormulas(json)) {
    try { doc = mapFormulaTables(schema, json, (cell, c) => (c.header ? cell : { ...cell, content: [{ type: 'paragraph' }] })); } catch { /* not a valid document: nothing to skip */ }
  }
  visit(doc);
  return [...ids];
}

// RESTORE: rebuild an earlier version as a FRESH document from the Yjs state stored with that version (never from its mirror HTML:
// HTML parsing collapses runs of spaces, so a re-parse is not exact). The new document holds exactly the version's ProseMirror JSON.
// Gates: both documents satisfy this schema, and the new mirror is byte-identical to the version state's own mirror.
//   -> { state, html, mentioned, issues: [] }   (issues non-empty = refuse; state/html absent then)
export function restoredState(versionState) {
  const v = new Y.Doc(), d = new Y.Doc();
  try {
    Y.applyUpdate(v, versionState);
    const issues = schemaIssues(v);
    if (issues.length) return { issues };
    prosemirrorJSONToYXmlFragment(schema, yXmlFragmentToProsemirrorJSON(v.getXmlFragment(FIELD)), d.getXmlFragment(FIELD));
    const more = schemaIssues(d);
    const html = ydocToHtml(d);
    if (!more.length && html !== ydocToHtml(v)) more.push('rebuilt document differs from the version');
    if (more.length) return { issues: more };
    return { issues: [], state: Y.encodeStateAsUpdate(d), html, mentioned: mentionedUsers(d) };
  } finally { v.destroy(); d.destroy(); }
}

// ProseMirror JSON of a document (tests compare documents, not only their mirrors)
export const ydocToJson = (ydoc) => yXmlFragmentToProsemirrorJSON(ydoc.getXmlFragment(FIELD));

export function ydocToHtml(ydoc) {
  const json = yXmlFragmentToProsemirrorJSON(ydoc.getXmlFragment(FIELD));
  return hasFormulas(json) ? formulaHtml(json) : withLabels(generateHTML(json, mirrorExtensions));
}

const hasFormulas = (json) => (json.attrs?.obtFormula ?? null) !== null || (json.content || []).some(hasFormulas);
const escapeText = (t) => String(t).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

// Column formulas in the mirror: the formula as a line of its header cell, the computed values in the body cells (which are empty
// in the document; anything a concurrent edit left there is never written). Placeholders (noncharacters, which no text holds)
// are generated through the schema and then replaced, so the rest of the mirror is rendered as always.
function formulaHtml(json) {
  const parts = [];
  const nonce = randomBytes(8).toString('hex');   // text a user typed can never be taken for a placeholder
  const mark = (html, attrs) => ({ type: 'paragraph', attrs, content: [{ type: 'text', text: `\uFDD0${nonce}:${parts.push(html) - 1}\uFDD1` }] });
  const marked = mapFormulaTables(schema, json, (cell, c) => (c.header
    ? { ...cell, attrs: { ...cell.attrs, obtFormula: null }, content: [...cell.content, mark(`<p class="obt-formula">${escapeText(c.expr)}</p>`)] }
    : { ...cell, content: [mark(`<p><span class="obt-calc">${escapeText(c.value)}</span></p>`)] }));
  return withLabels(generateHTML(marked, mirrorExtensions)).replace(new RegExp(`<p>\uFDD0${nonce}:(\\d+)\uFDD1</p>`, 'g'), (_, i) => parts[i]);
}
