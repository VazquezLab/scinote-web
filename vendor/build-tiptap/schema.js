// SPDX-License-Identifier: MPL-2.0
// THE editor schema, shared by the browser bundle and the sync server (convert.js), so both produce identical documents.
// Collaboration-specific extensions (Collaboration, picker UI, size guard) are added on top by the browser only.
import { getSchema } from '@tiptap/core';
import StarterKit from '@tiptap/starter-kit';
import { TableKit } from '@tiptap/extension-table';
import { ObtMention } from './mention-node.js';

// EXPLICIT compatibility version: bump on ANY change to the editor schema's meaning that the structural fingerprint below cannot see
// (attribute semantics, parse/render rules, normalization plugins such as TrailingNode / fixTables, extension options).
// The fingerprint is a second, automatic line of defence for structural drift between builds.
export const SCHEMA_VERSION = 1;

export const schemaExtensions = (mention = ObtMention) => [
  StarterKit.configure({ undoRedo: false, link: { openOnClick: false, autolink: true } }),
  TableKit.configure({ table: { resizable: false } }),
  mention
];

// Yjs fragment the Collaboration extension binds to (its default).
export const FIELD = 'default';

// Schema fingerprint: identical in the browser bundle and the sync server only if both have the same SCHEMA_VERSION and the same
// node/mark structure (types, content expressions, groups, inline/atom flags, allowed marks, attribute names AND defaults).
// A client with ANY other schema would silently delete content it cannot represent (y-prosemirror drops unknown nodes and that deletion
// syncs), so the server makes such a client read-only and tells it to reload; its drafts are keyed by this fingerprint too.
export function schemaFingerprint(extensions = schemaExtensions()) {
  const s = getSchema(extensions), parts = [`v${SCHEMA_VERSION}`];
  const attrs = (spec) => Object.keys(spec.attrs || {}).sort().map((a) => `${a}=${JSON.stringify(spec.attrs[a].default ?? null)}`).join(',');
  for (const name of Object.keys(s.nodes).sort()) {
    const sp = s.nodes[name].spec;
    parts.push(`n:${name}[${sp.content || ''}|${sp.group || ''}|${sp.marks ?? '*'}|${sp.inline ? 'i' : ''}${sp.atom ? 'a' : ''}${sp.code ? 'c' : ''}](${attrs(sp)})`);
  }
  for (const name of Object.keys(s.marks).sort()) {
    const sp = s.marks[name].spec;
    parts.push(`m:${name}[${sp.excludes ?? ''}|${sp.inclusive === false ? 'x' : ''}](${attrs(sp)})`);
  }
  const str = parts.join(';');
  let h1 = 0x811c9dc5, h2 = 0x01000193;           // two FNV-1a variants -> 64-bit hex (no crypto dependency in the browser)
  for (let i = 0; i < str.length; i++) { const c = str.charCodeAt(i); h1 = Math.imul(h1 ^ c, 16777619) >>> 0; h2 = Math.imul(h2 ^ c, 2246822519) >>> 0; }
  return h1.toString(16).padStart(8, '0') + h2.toString(16).padStart(8, '0');
}
