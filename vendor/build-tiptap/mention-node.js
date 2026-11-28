// SPDX-License-Identifier: MPL-2.0
// Mention node shared by browser and (later, P1) the sync server. Stores ONLY {kind, id}: never a name.
// Text form = SciNote's own token grammar with fixed, non-identifying labels, so it is identical for every viewer.
import Mention from '@tiptap/extension-mention';

export const KINDS = ['user', 'item'];
export const ID_FORMAT = /^[0-9a-zA-Z]{1,12}$/;
// strict: both must be primitive strings (arrays/objects from a malicious collaborator are rejected, never coerced)
export const validMention = (kind, id) => typeof kind === 'string' && KINDS.includes(kind) && typeof id === 'string' && ID_FORMAT.test(id);
export const mentionKey = (kind, id) => `${kind}:${id}`;
export const tokenFor = (kind, id) => (kind === 'user' ? `[@user~${id}]` : `[#item~rep_item~${id}]`);

export const ObtMention = Mention.extend({
  // Markdown (export, draft recovery): SciNote's own token text, so a re-import restores the mention and core can still render it
  renderMarkdown: (node) => (validMention(node.attrs?.kind, node.attrs?.id) ? tokenFor(node.attrs.kind, node.attrs.id) : ''),
  // replace the parent's id/label/char attributes: no label may ever be stored
  addAttributes() {
    return {
      kind: {
        default: null,
        parseHTML: (el) => (KINDS.includes(el.getAttribute('data-kind')) ? el.getAttribute('data-kind') : null),
        renderHTML: (a) => ({ 'data-kind': a.kind })
      },
      id: {
        default: null,
        parseHTML: (el) => (ID_FORMAT.test(el.getAttribute('data-id') || '') ? el.getAttribute('data-id') : null),
        renderHTML: (a) => ({ 'data-id': a.id })
      }
    };
  }
}).configure({
  deleteTriggerWithBackspace: false,
  renderText: ({ node }) => (validMention(node.attrs.kind, node.attrs.id) ? tokenFor(node.attrs.kind, node.attrs.id) : ''),
  // keep the validated ids so copy/paste round-trips; the visible HTML text stays generic (never a name or code)
  renderHTML: ({ node }) => {
    const { kind, id } = node.attrs, ok = validMention(kind, id);
    return ['span', { 'data-type': 'mention', class: 'obt-mention', ...(ok ? { 'data-kind': kind, 'data-id': id } : {}) }, ok && kind === 'user' ? '@person' : '@item'];
  }
});
