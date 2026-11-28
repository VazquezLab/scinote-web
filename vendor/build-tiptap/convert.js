// SPDX-License-Identifier: MPL-2.0
// Server-side conversions for the sync server (bundled to sync/convert.bundle.mjs; yjs and happy-dom stay external so the server's own
// single copies are used). Same schema as the browser (schema.js).
//   htmlToUpdate(html)  -> { update, json, report }   legacy/core HTML -> Yjs update (DETERMINISTIC: fixed clientID)
//   ydocToHtml(ydoc)    -> string                     mirror for my_modules.description (mentions as core token text)
import * as Y from 'yjs';
import { createHash } from 'node:crypto';
import { Window } from 'happy-dom';
import { getSchema } from '@tiptap/core';
import { generateHTML, generateJSON } from '@tiptap/html/server';
import { prosemirrorJSONToYXmlFragment, yXmlFragmentToProsemirrorJSON } from '@tiptap/y-tiptap';
import { EditorState } from '@tiptap/pm/state';
import { fixTables } from '@tiptap/pm/tables';
import { schemaExtensions, schemaFingerprint, FIELD } from './schema.js';
export const SCHEMA_FP = schemaFingerprint();
import { ObtMention, validMention, tokenFor } from './mention-node.js';

// The mirror writes mentions as SciNote's own token text, which core renders/links with its own permission checks.
const MirrorMention = ObtMention.configure({
  renderHTML: ({ node }) => (validMention(node.attrs.kind, node.attrs.id) ? tokenFor(node.attrs.kind, node.attrs.id) : '')
});
const editorExtensions = schemaExtensions();
const mirrorExtensions = schemaExtensions(MirrorMention);
const schema = getSchema(editorExtensions);

// The seed's Yjs clientID is DERIVED FROM THE SEED: two initializers converting the same input produce byte-identical structs (a later
// CRDT merge cannot duplicate the seeded content), and different seeds can never claim the same (clientID, clock) for different content.
export const seedClientId = (src) => 1 + (createHash('sha256').update(src, 'utf8').digest().readUInt32BE(0) % 2 ** 30);
export const seedDigest = (src) => createHash('sha256').update(src, 'utf8').digest('hex');

// Core tokens (any label, incl. real names in legacy notes) -> mention nodes; the label is dropped (names are never stored).
const TOKEN = /\[@[^~\]\n]*~([0-9a-zA-Z]{1,12})\]|\[#[^~\]\n]*~rep_item~([0-9a-zA-Z]{1,12})\]/g;
function splitTokens(node, parentType) {
  if (!node.content) return node;
  const out = [];
  for (const child of node.content) {
    if (child.type !== 'text' || node.type === 'codeBlock' || parentType === 'codeBlock') { out.push(splitTokens(child, node.type)); continue; }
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

const UNSUPPORTED = 'img,iframe,video,audio,object,embed,svg,math,canvas,form,input,select,textarea,details';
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
  const doc = new Y.Doc();
  doc.clientID = seedClientId(src);
  prosemirrorJSONToYXmlFragment(schema, json, doc.getXmlFragment(FIELD));
  const update = Y.encodeStateAsUpdate(doc);
  doc.destroy();
  // Report what the conversion could not keep (never silently): unsupported elements, and text that did not survive.
  const win = new Window();
  let unsupported = [], srcText = '';
  try {
    const box = win.document.createElement('div'); box.innerHTML = src;
    unsupported = [...new Set([...box.querySelectorAll(UNSUPPORTED)].map((e) => e.tagName.toLowerCase()))];
    srcText = norm(box.textContent.replace(TOKEN, ' '));
  } finally { win.happyDOM.close(); }
  const outText = norm(jsonText(json));
  const textLoss = srcText.length ? Math.max(0, 1 - outText.length / srcText.length) : 0;
  return { update, json, digest: seedDigest(src), clientId: doc.clientID, report: { unsupported, textLoss, lossy: unsupported.length > 0 || textLoss > 0.02 } };
}

export function ydocToHtml(ydoc) {
  return generateHTML(yXmlFragmentToProsemirrorJSON(ydoc.getXmlFragment(FIELD)), mirrorExtensions);
}
