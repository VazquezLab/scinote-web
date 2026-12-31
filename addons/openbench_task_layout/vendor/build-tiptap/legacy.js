// SPDX-License-Identifier: MPL-2.0
// Lossless coverage of what SciNote's own TinyMCE produces (alignment, colors, sub/superscript, indentation, list styles, table styling,
// anchors, text direction, images incl. MarvinJS drawings, code samples). Shared by the browser bundle and the sync server via schema.js.
import { Extension, Node, mergeAttributes } from '@tiptap/core';
import Image from '@tiptap/extension-image';
import { Table } from '@tiptap/extension-table';

// ---- style declarations kept VERBATIM (normalised), each CSS property has ONE owner -------------------------------------------------
// text-align on paragraphs/headings belongs to TextAlign; color / background-color on text belong to the textStyle mark. Everything
// SciNote's editor sets on BLOCKS is kept here, so it survives the editor untouched (not editable in the toolbar, never lost).
export const PRESERVED_PROPS = new Set([
  'padding-left', 'margin-left', 'list-style-type', 'width', 'height', 'border', 'border-collapse', 'border-color', 'border-style',
  'border-width', 'background-color', 'vertical-align', 'text-align'
]);
const OWNED_BY_TEXTALIGN = new Set(['paragraph', 'heading']);
export function parseDecls(style) {
  const out = [];
  for (const part of String(style || '').split(';')) {
    const i = part.indexOf(':');
    if (i < 0) continue;
    const prop = part.slice(0, i).trim().toLowerCase(), value = part.slice(i + 1).trim().replace(/\s+/g, ' ');
    if (prop && value) out.push([prop, value]);
  }
  return out;
}
const keepStyle = (nodeType) => (el) => {
  const decls = parseDecls(el.getAttribute('style')).filter(([p]) => PRESERVED_PROPS.has(p) && !(p === 'text-align' && OWNED_BY_TEXTALIGN.has(nodeType)));
  return decls.length ? decls.map(([p, v]) => `${p}: ${v}`).join('; ') : null;
};
const BLOCKS = ['paragraph', 'heading', 'bulletList', 'orderedList', 'listItem', 'taskList', 'taskItem', 'blockquote', 'codeBlock', 'table', 'tableRow', 'tableCell', 'tableHeader'];

export const PreservedAttrs = Extension.create({
  name: 'obtPreservedAttrs',
  addGlobalAttributes() {
    return [
      ...BLOCKS.map((type) => ({
        types: [type],
        attributes: {
          preservedStyle: { default: null, parseHTML: keepStyle(type), renderHTML: (a) => (a.preservedStyle ? { style: a.preservedStyle } : {}) }
        }
      })),
      { types: ['paragraph', 'heading', 'listItem', 'blockquote', 'tableCell', 'tableHeader', 'bulletList', 'orderedList'],
        attributes: { dir: { default: null, parseHTML: (el) => (['rtl', 'ltr', 'auto'].includes(el.getAttribute('dir')) ? el.getAttribute('dir') : null),
                             renderHTML: (a) => (a.dir ? { dir: a.dir } : {}) } } },
      { types: ['table'],
        attributes: { border: { default: null, parseHTML: (el) => (/^\d{1,2}$/.test(el.getAttribute('border') || '') ? el.getAttribute('border') : null),
                                renderHTML: (a) => (a.border ? { border: a.border } : {}) } } },
      // TinyMCE code samples carry the language on <pre class="language-x"> (Tiptap reads it from <code>): keep the <pre> class verbatim
      { types: ['codeBlock'],
        attributes: { preClass: { default: null, parseHTML: (el) => (/^language-[\w+-]{1,30}$/.test(el.getAttribute('class') || '') ? el.getAttribute('class') : null),
                                  renderHTML: (a) => (a.preClass ? { class: a.preClass } : {}) } } }
    ];
  }
});

// ---- table: keep the original <colgroup> widths (TinyMCE: percentage widths; Tiptap would regenerate pixel min-widths) ---------------
export const ObtTable = Table.extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      colStyles: {
        default: null,
        parseHTML: (el) => {
          const cols = [...el.querySelectorAll(':scope > colgroup > col')];
          const widths = cols.map((c) => parseDecls(c.getAttribute('style')).filter(([p]) => p === 'width').map(([p, v]) => `${p}: ${v}`).join('; '));
          return widths.some(Boolean) ? widths.join('|') : null;   // no width anywhere (e.g. generated min-widths): regenerate
        },
        renderHTML: () => ({})
      }
    };
  },
  renderHTML({ node, HTMLAttributes }) {
    const out = this.parent({ node, HTMLAttributes });
    if (!node.attrs.colStyles) return out;
    const table = out[0] === 'div' ? out[2] : out;
    const cols = node.attrs.colStyles.split('|').map((st) => ['col', st ? { style: st } : {}]);
    table[2] = ['colgroup', {}, ...cols];                  // the original widths instead of the generated ones
    if (!node.attrs.preservedStyle) table[1] = { ...table[1], style: undefined };   // no generated min-width when the source had none
    return out;
  }
});

// ---- column formulas (formula-notes.js): an attribute of a header cell. The server's mirror writes it as <p class="obt-formula"> in the
// header cell and the values as <span class="obt-calc"> in the (empty) computed cells: both are read back / dropped here.
export const ObtTableHeader = TableHeader.extend({
  addAttributes() {
    return {
      ...this.parent?.(),
      obtFormula: {
        default: null,
        parseHTML: (el) => (el.getAttribute('data-obt-formula') ?? el.querySelector(':scope > p.obt-formula')?.textContent ?? null)?.slice(0, 500) ?? null,
        renderHTML: (a) => (a.obtFormula === null ? {} : { 'data-obt-formula': a.obtFormula })
      }
    };
  },
  parseHTML() {
    return [...(this.parent?.() || []), { tag: 'th > p.obt-formula', ignore: true, priority: 70 }, { tag: 'span.obt-calc', ignore: true, priority: 70 }];
  }
});

// ---- anchors: TinyMCE inserts empty <a id="..."></a> targets ---------------------------------------------------------------------
export const ObtAnchor = Node.create({
  name: 'obtAnchor',
  inline: true, group: 'inline', atom: true, selectable: false,
  addAttributes() {
    return { id: { default: null, parseHTML: (el) => (/^[A-Za-z][\w:.-]{0,63}$/.test(el.getAttribute('id') || '') ? el.getAttribute('id') : null) } };
  },
  parseHTML() { return [{ tag: 'a[id]:not([href])', priority: 60 }]; },
  renderHTML({ node }) { return ['a', node.attrs.id ? { id: node.attrs.id } : {}]; },
  renderText() { return ''; },
  renderMarkdown: () => ''
});

// ---- images: SciNote attachments are referenced by TOKEN (TinyMceAsset, Base62 id); the stored src is never kept for them (core
// regenerates it at render time; the editor resolves the token through a task-bound endpoint). Images without a token keep their src.
// Token images are written with src="" exactly as core stores them (TinyMceImages#clean_tiny_mce_image_urls). NEVER a data: URI: core's
// before_validation extract_base64_images turns every data:image src into a NEW attachment on each save.
export const IMAGE_PLACEHOLDER_SRC = '';
export const TOKEN_FORMAT = /^[0-9a-zA-Z]{1,16}$/;
export const ObtImage = Image.extend({
  addOptions() { return { ...this.parent?.(), inline: true, allowBase64: false }; },   // data: images are never kept (see above)
  addAttributes() {
    return {
      ...this.parent?.(),
      src: { default: null, parseHTML: (el) => (TOKEN_FORMAT.test(el.getAttribute('data-mce-token') || '') ? null : el.getAttribute('src')) },
      token: { default: null, parseHTML: (el) => (TOKEN_FORMAT.test(el.getAttribute('data-mce-token') || '') ? el.getAttribute('data-mce-token') : null),
               renderHTML: (a) => (a.token ? { 'data-mce-token': a.token } : {}) },
      sourceType: { default: null, parseHTML: (el) => (/^[\w-]{1,30}$/.test(el.getAttribute('data-source-type') || '') ? el.getAttribute('data-source-type') : null),
                    renderHTML: (a) => (a.sourceType ? { 'data-source-type': a.sourceType } : {}) }
    };
  },
  // (case-insensitive: "DATA:" too)
  parseHTML() { return [{ tag: 'img[data-mce-token]' }, { tag: 'img[src]', getAttrs: (el) => (/^\s*data:/i.test(el.getAttribute('src') || '') ? false : null) }]; },
  renderHTML({ node, HTMLAttributes }) {
    // a token image must carry SOME src (core's TinyMceAsset.generate_url overwrites it); never a stored or resolved URL
    const attrs = node.attrs.token ? { ...HTMLAttributes, src: IMAGE_PLACEHOLDER_SRC } : HTMLAttributes;
    return ['img', mergeAttributes(this.options.HTMLAttributes, attrs)];
  },
  renderMarkdown: (node) => (node.attrs.token ? `![${node.attrs.alt || 'image'}](scinote-image:${node.attrs.token})` : `![${node.attrs.alt || ''}](${node.attrs.src || ''})`)
});

// ---- text style: only spans that actually carry a color / background-color become a textStyle mark (an underline-only span would
// otherwise become an EMPTY textStyle that renders a bare <span> once and then vanishes: unstable round trip)
import { TextStyle } from '@tiptap/extension-text-style';
export const ObtTextStyle = TextStyle.extend({
  parseHTML() {
    return [{ tag: 'span', consuming: false, getAttrs: (el) => (/(^|;)\s*(color|background-color)\s*:/i.test(el.getAttribute('style') || '') ? {} : false) }];
  }
});

// ---- links: TinyMCE links may also carry an id (a fragment target): kept, so links to it keep working
import Link from '@tiptap/extension-link';
import { TableHeader } from '@tiptap/extension-table';
export const ObtLink = Link.extend({
  addAttributes() {
    return { ...this.parent?.(), id: { default: null, parseHTML: (el) => (/^[A-Za-z][\w:.-]{0,63}$/.test(el.getAttribute('id') || '') ? el.getAttribute('id') : null),
                                     renderHTML: (a) => (a.id ? { id: a.id } : {}) } };
  }
});

// ---- task lists (checklists): the earlier Toast UI pane wrote them as <ul><li class="task-list-item [checked]">; kept in exactly that
// form in SciNote's copy (core shows it as a list), with real checkboxes in the editor (TaskItem node view)
import { TaskList, TaskItem } from '@tiptap/extension-list';
export const ObtTaskList = TaskList.extend({
  parseHTML() {
    return [{ tag: 'ul[data-type="taskList"]', priority: 60 },
            { tag: 'ul', priority: 60, getAttrs: (el) => (el.querySelector(':scope > li.task-list-item') ? {} : false) }];
  },
  renderHTML({ HTMLAttributes }) { return ['ul', mergeAttributes(this.options.HTMLAttributes, HTMLAttributes), 0]; }
});
export const ObtTaskItem = TaskItem.configure({ nested: true }).extend({
  addAttributes() {
    return { checked: { default: false, keepOnSplit: false,
                        parseHTML: (el) => el.getAttribute('data-checked') === 'true' || el.classList.contains('checked'), renderHTML: () => ({}) } };
  },
  parseHTML() { return [{ tag: 'li[data-type="taskItem"]', priority: 60 }, { tag: 'li.task-list-item', priority: 60 }]; },
  renderHTML({ node, HTMLAttributes }) {
    return ['li', mergeAttributes(this.options.HTMLAttributes, HTMLAttributes, { class: node.attrs.checked ? 'task-list-item checked' : 'task-list-item' }), 0];
  }
});
