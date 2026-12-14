// SPDX-License-Identifier: MPL-2.0
// Critical / Pause points: Tiptap's Details nodes (details > detailsSummary + detailsContent) with OUR HTML and Markdown forms.
// SciNote core's sanitizer removes <details> and data-* attributes, so everything outside the live editor (the task description
// mirror, copies, reports, the fallback and version viewer, the clipboard) uses ONE class-based shape that survives it:
//   <div class="obt-callout obt-callout--critical"><p class="obt-callout__label">Critical point</p><p class="obt-callout__summary">title</p>
//   <div class="obt-callout__content">…</div></div>
// (kind pause: obt-callout--pause + "Pause point"; kind null: no modifier, no label). The label is GENERATED from the kind (withLabels,
// applied by the server mirror) and ignored when parsing, so renaming or clearing the editable title never hides the classification in
// core reports / shareable links. The open / collapsed state is never stored (persist: false): collapsing is local to one page.
// Markdown: `> [!CRITICAL] <title>` + `>` + quoted content (a blockquote). A kind other than critical / pause reads as null everywhere.
import { Details, DetailsSummary, DetailsContent } from '@tiptap/extension-details';

export const CALLOUT_KINDS = ['critical', 'pause'];
const kindOf = (el) => CALLOUT_KINDS.find((k) => el.classList?.contains(`obt-callout--${k}`)) || null;
export const calloutClass = (kind) => (CALLOUT_KINDS.includes(kind) ? `obt-callout obt-callout--${kind}` : 'obt-callout');
export const CALLOUT_LABELS = { critical: 'Critical point', pause: 'Pause point' };
// The mirror's fixed labels: inserted right after each callout opening tag our own renderHTML produced (exact class strings; text
// content is always entity-escaped by the serializer, so it can never contain such a tag).
export const withLabels = (html) => html.replace(/<div class="obt-callout obt-callout--(critical|pause)">/g,
  (m, k) => `${m}<p class="obt-callout__label">${CALLOUT_LABELS[k]}</p>`);
const MD_NAME = { critical: 'CRITICAL', pause: 'PAUSE' };
export const MD_KIND = { CRITICAL: 'critical', PAUSE: 'pause', CALLOUT: null };

export const ObtDetails = Details.extend({
  addOptions() { return { ...this.parent?.(), persist: false }; },
  addAttributes() {
    return { kind: { default: null, parseHTML: (el) => kindOf(el), renderHTML: () => ({}) } };
  },
  parseHTML() { return [{ tag: 'div.obt-callout', priority: 60 }, { tag: 'details' }]; },
  // Backspace at the start of the summary never unwraps a callout (Tiptap's unsetDetails would drop its kind): an EMPTY callout (empty
  // summary, one empty paragraph) is deleted as a whole; otherwise nothing happens.
  addKeyboardShortcuts() {
    const parent = this.parent?.() || {};
    return {
      ...parent,
      Backspace: (props) => {
        const { state } = this.editor, { selection, schema } = state, { empty, $anchor } = selection;
        if (!empty || $anchor.parent.type !== schema.nodes.detailsSummary) return parent.Backspace ? parent.Backspace(props) : false;
        if ($anchor.parentOffset !== 0) return parent.Backspace ? parent.Backspace(props) : false;
        const details = $anchor.node(-1), pos = $anchor.before(-1);
        const content = details.child(1);
        const blank = $anchor.parent.content.size === 0 && content.childCount === 1 && content.firstChild.type === schema.nodes.paragraph && content.firstChild.content.size === 0;
        if (blank) this.editor.commands.command(({ tr }) => { tr.delete(pos, pos + details.nodeSize); return true; });
        return true;
      }
    };
  },
  renderHTML({ node }) { return ['div', { class: calloutClass(node.attrs.kind) }, 0]; },
  // Markdown: a blockquote whose first line is a marker (`> [!CRITICAL] title`, `[!PAUSE]`, `[!CALLOUT]`), then a blank quote line and
  // the content. CommonMark's own blockquote container defines where it ends (no custom tokenizer); markdown.js's blockquote parser
  // turns such a quote back into a callout (only an UNESCAPED marker: a quote whose text merely starts with "[!" is exported as "\[!").
  markdownTokenName: 'obtCalloutUnused', markdownTokenizer: null, parseMarkdown: null,
  renderMarkdown: (node, h) => {
    const [summary, content] = node.content || [];
    const marker = `[!${CALLOUT_KINDS.includes(node.attrs?.kind) ? MD_NAME[node.attrs.kind] : 'CALLOUT'}]`;   // (explicit: no inherited keys)
    const title = summary?.content?.length ? h.renderChildren(summary.content).replace(/\n/g, ' ').trim() : '';
    const body = (content?.content || []).map((c, i) => h.renderChild(c, i)).join('\n\n');
    const quote = (text) => text.split('\n').map((l) => (l === '' ? '>' : `> ${l}`)).join('\n');   // (whitespace-only code lines kept)
    return `> ${marker}${title ? ` ${title}` : ''}\n>\n${quote(body)}`;
  }
});

export const ObtDetailsSummary = DetailsSummary.extend({
  // (the generated label paragraph is never content)
  parseHTML() { return [{ tag: 'p.obt-callout__label', context: 'details/', ignore: true, priority: 70 }, { tag: 'p.obt-callout__summary', context: 'details/', priority: 60 }, { tag: 'summary' }]; },
  renderHTML() { return ['p', { class: 'obt-callout__summary' }, 0]; },
  markdownTokenizer: null, parseMarkdown: null, renderMarkdown: null
});

export const ObtDetailsContent = DetailsContent.extend({
  parseHTML() { return [{ tag: 'div.obt-callout__content', context: 'details/', priority: 60 }, { tag: 'div[data-type="detailsContent"]' }]; },
  renderHTML() { return ['div', { class: 'obt-callout__content' }, 0]; },
  addNodeView: null,          // (Tiptap's starts hidden = collapsed; ours is plain: collapsing is done by the callout's own view)
  markdownTokenizer: null, parseMarkdown: null, renderMarkdown: null
});
