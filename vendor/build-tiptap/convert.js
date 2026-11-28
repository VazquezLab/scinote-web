// SPDX-License-Identifier: MPL-2.0
// Server-side conversions for the sync server (bundled to sync/convert.bundle.mjs; yjs and happy-dom stay external so the server's own
// single copies are used). Same schema as the browser (schema.js).
//   htmlToUpdate(html)  -> { update, json, digest, roomId, clientId, report }   legacy/core HTML -> Yjs update (deterministic)
//   ydocToHtml(ydoc)    -> string                     mirror for my_modules.description (mentions as core token text)
import * as Y from 'yjs';
import { createHash } from 'node:crypto';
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
export const COMPATIBLE_SCHEMA_FPS = [];
// EXPLICIT conversion version: bump on ANY change to how HTML becomes a document (parse rules, token handling, normalization).
// It is part of the room identity, so a different conversion of the same HTML is a different note history (never merged).
export const CONVERT_VERSION = 1;
import { ObtMention, validMention, tokenFor } from './mention-node.js';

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

// Core tokens (any label, incl. real names in legacy notes) -> mention nodes; the label is dropped (names are never stored).
const TOKEN = /\[@[^~\]\n]*~([0-9a-zA-Z]{1,12})\]|\[#[^~\]\n]*~rep_item~([0-9a-zA-Z]{1,12})\]/g;
function splitTokens(node, parentType) {
  if (!node.content) return node;
  const out = [];
  for (const child of node.content) {
    // code (block or inline-code mark) stays LITERAL: a token there is example text, not a mention
    const inCode = node.type === 'codeBlock' || parentType === 'codeBlock' || (child.marks || []).some((m) => m.type === 'code');
    if (child.type !== 'text' || inCode) { out.push(splitTokens(child, node.type)); continue; }
    let last = 0; const s = child.text; TOKEN.lastIndex = 0; let m;
    while ((m = TOKEN.exec(s))) {
      const [kind, id] = m[1] ? ['user', m[1]] : ['item', m[2]];
      if (m.index > last) out.push({ ...child, text: s.slice(last, m.index) });
      out.push({ type: 'mention', attrs: { kind, id } });
      last = m.index + m[0].length;
    }
    if (last === 0) out.push(child); else if (last < s.length) out.push({ ...child, text: s.slice(last) });
  }
  return { ...node, content: out };
}

// Legacy HTML the converter keeps faithfully: an ALLOW-LIST of elements and, per element, the attributes that carry no meaning beyond
// what the schema keeps. ANYTHING else (unknown elements such as img/dl/sub/font, or attributes such as style/align/class) is reported,
// even when its text survives, so the note stays read-only until an editor approves the conversion.
const WIDTH_STYLE = /^\s*((min-)?width:\s*[\d.]+px;?\s*)+$/;
const CELL = ['colspan', 'rowspan', 'colwidth', 'data-colwidth', 'style=width'];
const SUPPORTED = {
  p: [], br: [], h1: [], h2: [], h3: [], h4: [], h5: [], h6: [], strong: [], b: [], em: [], i: [], s: [], strike: [], del: [], u: [],
  code: [], pre: [], blockquote: [], ul: [], ol: ['start', 'type'], li: [], hr: [], a: ['href', 'target', 'rel'], div: [],
  table: ['style=width'], thead: [], tbody: [], tfoot: [], tr: [], th: CELL, td: CELL, colgroup: [], col: ['style=width'],
  span: ['data-type', 'data-kind', 'data-id', 'class=obt-mention']
};
function conversionIssues(root) {
  const issues = new Set();
  for (const el of root.querySelectorAll('*')) {
    const tag = el.tagName.toLowerCase(), allowed = SUPPORTED[tag];
    if (!allowed) { issues.add(tag); continue; }
    for (const { name, value } of [...el.attributes]) {
      const ok = allowed.includes(name)
        || (name === 'style' && allowed.includes('style=width') && (value.trim() === '' || WIDTH_STYLE.test(value)))
        || (name === 'class' && allowed.includes('class=obt-mention') && value.trim() === 'obt-mention');
      if (!ok) issues.add(`${tag}[${name}]`);
    }
  }
  return [...issues].sort();
}
const norm = (t) => (t || '').replace(/\s+/g, ' ').trim();
const jsonText = (n) => (n.type === 'text' ? n.text : n.type === 'mention' ? ' ' : (n.content || []).map(jsonText).join(' '));

// Apply the normalizations the browser editor would otherwise perform on load (each would be an unrequested write by the first
// editor who merely opens the note): prosemirror-tables' fixTables, and TrailingNode's empty paragraph after a non-paragraph last block.
function normalize(json) {
  let state = EditorState.create({ schema, doc: schema.nodeFromJSON(json) });
  const tr = fixTables(state);
  if (tr) state = state.apply(tr);
  let doc = state.doc;
  if (doc.lastChild && doc.lastChild.type.name !== 'paragraph') doc = doc.copy(doc.content.addToEnd(schema.nodes.paragraph.create()));
  return doc.toJSON();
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
    srcText = norm(box.textContent.replace(TOKEN, ' '));
  } finally { win.happyDOM.close(); }
  const outText = norm(jsonText(json));
  const textLoss = srcText.length ? Math.max(0, 1 - outText.length / srcText.length) : 0;
  return { update, json, digest, roomId, clientId: doc.clientID, report: { unsupported, textLoss, lossy: unsupported.length > 0 || textLoss > 0.02 } };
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

export function ydocToHtml(ydoc) {
  return generateHTML(yXmlFragmentToProsemirrorJSON(ydoc.getXmlFragment(FIELD)), mirrorExtensions);
}
