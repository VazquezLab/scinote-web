// SPDX-License-Identifier: MPL-2.0
// Science blocks (plan-v35..v38): schema nodes shared by the browser and the sync server (no DOM at import time). Node views (the
// interactive part) are added by science-views.js in the browser only.
// Mirror / clipboard / server HTML of every block, exactly (core's sanitizer keeps div / p / pre with class):
//   <div class="obt-block obt-block--<kind>"><p class="obt-block__title">generated title</p><pre class="obt-block__data">data</pre></div>
// The title is generated from the data and never read back (an atom consumes its element); the parse rule accepts the element only if
// its WHOLE shape is exactly that, its title is exactly the one we would generate and its data is valid AS WRITTEN; anything else is not a
// block (the div's content then parses as ordinary paragraphs, which the converter reports as lossy). Markdown: one fenced block whose
// info string is exactly the kind's reserved word (see markdown.js).
import { Node } from '@tiptap/core';
import { Fragment } from '@tiptap/pm/model';
import {
  normStructure, structureData, structureTitle, parseStructure, normTimer, timerData, timerTitle, parseTimer,
  normAlignment, alignmentTitle, parseAlignment, normNetwork, networkData, networkTitle, networkMarkdown, parseNetwork, shownViews, normView
} from './blocks.js';

export const FENCES = { obtStructure: 'obt-structure', obtAlignment: 'obt-alignment', obtTimer: 'obt-timer', obtNetwork: 'cytoscape-json' };
export const BLOCK_TYPES = Object.keys(FENCES);
const KIND = { obtStructure: 'structure', obtAlignment: 'alignment', obtTimer: 'timer', obtNetwork: 'network' };

// a node-like value (ProseMirror node or JSON) -> its view children's attributes
const childAttrs = (node) => {
  const out = [];
  if (node?.content?.forEach) node.content.forEach((c) => out.push(c.attrs));
  else for (const c of node?.content || []) out.push(c.attrs || {});
  return out;
};
// title + data text of a block (ProseMirror node or JSON node), the ONE place both are generated
export function blockParts(node) {
  const a = node.attrs || {};
  switch (node.type?.name || node.type) {
    case 'obtStructure': return { title: structureTitle(a), data: structureData(a) };
    case 'obtTimer': return { title: timerTitle(a), data: timerData(a) };
    case 'obtAlignment': return { title: alignmentTitle(a), data: normAlignment(a).fasta };
    case 'obtNetwork': { const kids = childAttrs(node); return { title: networkTitle(a, kids), data: networkData(a, kids) }; }
    default: return null;
  }
}
export const fenceBody = (node) => (node.type === 'obtNetwork' || node.type?.name === 'obtNetwork' ? networkMarkdown(node.attrs || {}, childAttrs(node)) : blockParts(node).data);

// the element's exact shape -> { title, data } | null. (data-pm-slice: ProseMirror marks the first element of every copy with it; it
// never reaches a stored mirror, which core's sanitizer strips of data-* attributes, and the converter's allow-list still rejects it)
function readBlock(el, kind) {
  const extra = el.hasAttribute('data-pm-slice') ? 1 : 0;
  if (el.getAttribute('class') !== `obt-block obt-block--${kind}` || el.attributes.length !== 1 + extra) return null;
  const kids = [...el.children];
  if (kids.length !== 2) return null;
  const [t, d] = kids;
  const textOnly = (e) => [...e.childNodes].every((n) => n.nodeType === 3);   // (no elements, no comments)
  if (t.tagName.toLowerCase() !== 'p' || t.getAttribute('class') !== 'obt-block__title' || t.attributes.length !== 1 || !textOnly(t)) return null;
  if (d.tagName.toLowerCase() !== 'pre' || d.getAttribute('class') !== 'obt-block__data' || d.attributes.length !== 1 || !textOnly(d)) return null;
  for (const n of el.childNodes) if (n.nodeType !== 1 && !(n.nodeType === 3 && !n.textContent.trim())) return null;
  return { title: t.textContent, data: d.textContent };
}
const noAttr = (def) => ({ default: def, parseHTML: () => undefined, renderHTML: () => ({}) });

function blockNode(name, { attrs, parse, content }) {
  const kind = KIND[name];
  return Node.create({
    name, group: 'block', atom: true, selectable: true, draggable: false, isolating: true,
    ...(content ? { content } : {}),
    addAttributes() { return Object.fromEntries(Object.entries(attrs).map(([k, v]) => [k, noAttr(v)])); },
    parseHTML() {
      return [{
        tag: `div.obt-block--${kind}`, priority: 60,
        getAttrs: (el) => {
          const r = readBlock(el, kind);
          const p = r && parse(r.data);
          if (!p) return false;
          const parts = blockParts({ type: name, attrs: p.attrs, content: (p.views || []).map((v) => ({ attrs: v })) });
          return parts.title === r.title && parts.data === r.data ? p.attrs : false;
        },
        ...(content ? { getContent: (el, schema) => {
          const r = readBlock(el, kind), p = r && parse(r.data);
          return Fragment.from((p?.views || []).map((v) => schema.nodes.obtNetworkView.create(v)));
        } } : {})
      }];
    },
    renderHTML({ node }) {
      const { title, data } = blockParts(node);
      return ['div', { class: `obt-block obt-block--${kind}` }, ['p', { class: 'obt-block__title' }, title], ['pre', { class: 'obt-block__data' }, data]];
    },
    renderText: ({ node }) => blockParts(node).title,
    renderMarkdown: (node) => {
      const body = fenceBody(node);
      let longest = 0, run = 0;
      for (let i = 0; i < body.length; i++) { run = body[i] === '~' ? run + 1 : 0; if (run > longest) longest = run; }
      const fence = '~'.repeat(Math.max(3, longest + 1));
      return `${fence}${FENCES[name]}\n${body}\n${fence}`;
    }
  });
}

export const ObtStructure = blockNode('obtStructure', { attrs: { pdbId: null, style: 'cartoon' },
  parse: (t) => { const a = parseStructure(t); return a && { attrs: a }; } });
export const ObtTimer = blockNode('obtTimer', { attrs: { timerId: null, label: '', seconds: 60 },
  parse: (t) => { const a = parseTimer(t); return a && { attrs: a }; } });
export const ObtAlignment = blockNode('obtAlignment', { attrs: { fasta: '' },
  parse: (t) => { const a = parseAlignment(t); return a && { attrs: a }; } });
export const ObtNetwork = blockNode('obtNetwork', { attrs: { elements: '[]', lastView: null }, content: 'obtNetworkView*',
  parse: (t) => parseNetwork(t) });
// one saved view of a network (a child, so concurrent saves of different views both survive; its name and geometry are ONE attribute,
// so concurrent saves of the same view never mix); never rendered on its own
export const ObtNetworkView = Node.create({
  name: 'obtNetworkView', atom: true, selectable: false,
  addAttributes() { return { viewId: noAttr(null), data: noAttr('{}') }; },
  parseHTML() { return []; },
  renderHTML() { return ['span', { hidden: 'hidden' }]; },   // (only inside a network, whose renderHTML never renders its children)
  renderText: () => '',
  renderMarkdown: () => ''
});
export const scienceExtensions = () => [ObtStructure, ObtTimer, ObtAlignment, ObtNetwork, ObtNetworkView];
export { normStructure, normTimer, normAlignment, normNetwork, shownViews, normView };
