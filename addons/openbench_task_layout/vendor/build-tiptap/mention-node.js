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
// Markdown import: an exported token (tokenFor's fixed labels) is read as ONE inline Markdown token, before Markdown's own inline rules, so
// `~rep_item~` is never taken for strikethrough and `[@user~id]` never for the parent extension's `[@ id="..."]` shortcode (which made an
// empty, kind-less mention). Other (legacy) labels are not Markdown syntax here; tokens.js's splitTokens still converts them when they
// reach the document as plain text.
export const MD_TOKEN = /^(?:\[@user~([0-9a-zA-Z]{1,12})\]|\[#item~rep_item~([0-9a-zA-Z]{1,12})\])/;

export const ObtMention = Mention.extend({
  // Markdown (export, draft recovery): SciNote's own token text, so a re-import restores the mention and core can still render it
  renderMarkdown: (node) => (validMention(node.attrs?.kind, node.attrs?.id) ? tokenFor(node.attrs.kind, node.attrs.id) : ''),
  markdownTokenizer: {
    name: 'mention',
    level: 'inline',
    // no start hint needed: every token starts with `[`, and marked's text rule always stops before a `[` (a search here would rescan the
    // rest of the paragraph at every inline step)
    start: () => -1,
    tokenize: (src) => {
      const m = src.charCodeAt(0) === 91 ? MD_TOKEN.exec(src) : null;   // '['
      return m ? { type: 'mention', raw: m[0], attributes: m[1] ? { kind: 'user', id: m[1] } : { kind: 'item', id: m[2] } } : undefined;
    }
  },
  parseMarkdown: (token, h) => h.createNode('mention', { kind: token.attributes.kind, id: token.attributes.id }),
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
