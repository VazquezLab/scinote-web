// SPDX-License-Identifier: MPL-2.0
// Canonical form of note HTML, used to VERIFY a conversion on its result: lossless <=> canon(source) == canon(our mirror of it).
// Meaningful: block structure and type (+ heading level, list kind/start), alignment, preserved block styles, direction, table structure
// (rows, cells, header cells, spans, column widths, border), text in order with its exact mark set (code whitespace verbatim), link hrefs,
// anchors, mention identities, images (token or src, alt, size, source type) and their position.
// Benign (ignored): whitespace between blocks, attribute order, tag spelling (b/strong, i/em, strike/del/s, u/underline-style), wrapper
// divs/tbody/thead, a <p> that only wraps a list item's or cell's content, an empty trailing paragraph, generated min-width styles,
// link target/rel, nbsp vs space, mention LABELS (core renders the current name from the id).
import { Window } from 'happy-dom';
import { parseDecls } from './legacy.js';

const BLOCK = new Set(['p', 'h1', 'h2', 'h3', 'h4', 'h5', 'h6', 'blockquote', 'ul', 'ol', 'li', 'table', 'tr', 'td', 'th', 'pre', 'hr']);
const TOKEN = /\[@[^~\]\n]*~([0-9a-zA-Z]{1,12})\]|\[#[^~\]\n]*~rep_item~([0-9a-zA-Z]{1,12})\]/g;
const IGNORED_DECL = new Set(['min-width']);

const hex2 = (h) => parseInt(h, 16);
function normColor(v) {
  const s = v.trim().toLowerCase().replace(/\s+/g, '');
  let m = /^#([0-9a-f]{3})$/.exec(s);
  if (m) return `rgb(${[...m[1]].map((c) => hex2(c + c)).join(',')})`;
  m = /^#([0-9a-f]{6})$/.exec(s);
  if (m) return `rgb(${hex2(m[1].slice(0, 2))},${hex2(m[1].slice(2, 4))},${hex2(m[1].slice(4))})`;
  return s;
}
const normDecls = (style) => parseDecls(style).filter(([p]) => !IGNORED_DECL.has(p))
  .map(([p, v]) => [p, /color/.test(p) ? normColor(v) : v.toLowerCase().replace(/\s+/g, ' ').replace(/(\d)\.0+%/g, '$1%')])
  .sort((a, b) => (a[0] < b[0] ? -1 : 1)).map(([p, v]) => `${p}:${v}`).join(';');

function marksOf(el, marks) {
  const t = el.tagName.toLowerCase(), m = new Set(marks);
  if (t === 'strong' || t === 'b') m.add('bold');
  if (t === 'em' || t === 'i') m.add('italic');
  if (t === 's' || t === 'strike' || t === 'del') m.add('strike');
  if (t === 'u') m.add('underline');
  if (t === 'code') m.add('code');
  if (t === 'sub') m.add('sub');
  if (t === 'sup') m.add('sup');
  if (t === 'a' && el.getAttribute('href')) m.add(`link:${el.getAttribute('href')}${el.getAttribute('id') ? `#id=${el.getAttribute('id')}` : ''}`);
  for (const [p, v] of parseDecls(el.getAttribute('style'))) {
    if (p === 'color') m.add(`color:${normColor(v)}`);
    else if (p === 'background-color' && !BLOCK.has(t)) m.add(`bg:${normColor(v)}`);
    else if (p === 'text-decoration' && /underline/.test(v)) m.add('underline');
    else if (p === 'text-decoration' && /line-through/.test(v)) m.add('strike');
  }
  return m;
}

export function canon(html) {
  const win = new Window();
  const out = [];
  try {
    const box = win.document.createElement('div'); box.innerHTML = String(html || '');
    const text = (s, marks, pre) => {
      if (!pre) s = s.replace(/ /g, ' ').replace(/\s+/g, ' ');
      if (!s) return;
      const key = [...marks].sort().join('+');
      TOKEN.lastIndex = 0; let last = 0, m;
      const push = (t) => { if (!t) return; const prev = out[out.length - 1]; if (prev && prev.t === 'text' && prev.m === key) prev.s += t; else out.push({ t: 'text', m: key, s: t }); };
      if (!marks.has('code') && !pre) {
        while ((m = TOKEN.exec(s))) { push(s.slice(last, m.index)); out.push({ t: 'mention', k: m[1] ? 'user' : 'item', id: m[1] || m[2] }); last = m.index + m[0].length; }
      }
      push(s.slice(last));
    };
    const walk = (node, marks, pre, parentTag) => {
      for (const child of [...node.childNodes]) {
        if (child.nodeType === 3) { text(child.textContent, marks, pre); continue; }
        if (child.nodeType !== 1) continue;
        const tag = child.tagName.toLowerCase();
        if (tag === 'br') { out.push({ t: 'br' }); continue; }
        if (tag === 'span' && child.getAttribute('class') === 'obt-calc') continue;   // generated column-formula values: not content
        if (tag === 'img') {
          const token = child.getAttribute('data-mce-token');
          out.push({ t: 'img', token: token || null, src: token ? null : child.getAttribute('src'), alt: child.getAttribute('alt') || null,
                     w: child.getAttribute('width') || null, h: child.getAttribute('height') || null, st: child.getAttribute('data-source-type') || null });
          continue;
        }
        // every element id that can be a fragment target is meaningful, also on links and on EMPTY links (no text to carry a mark)
        if (tag === 'a' && child.getAttribute('id')) out.push({ t: 'anchor', id: child.getAttribute('id') });
        if (tag === 'a' && !child.getAttribute('href')) { walk(child, marks, pre, parentTag); continue; }
        // a <col> without a width (e.g. Tiptap's generated min-width-only colgroup) carries no presentation
        if (tag === 'col') { const st = normDecls(child.getAttribute('style')); if (st) out.push({ t: 'col', s: st }); continue; }
        if (tag === 'colgroup') { walk(child, marks, pre, parentTag); continue; }
        // Critical / Pause callouts (callout.js): the callout and its content wrapper are structure (any other div is a transparent
        // wrapper); the class string is part of the token, so a changed kind or an unknown class is a difference
        // science blocks (science.js) likewise: `div.obt-block…` is structure, its title paragraph and data <pre> are ordinary blocks with class
        if (tag === 'div' && /(^|\s)(obt-callout(__content)?(\s|$|--)|obt-block(\s|$))/.test(child.getAttribute('class') || '')) {
          out.push({ t: 'open', tag: 'div', cls: (child.getAttribute('class') || '').trim().replace(/\s+/g, ' '), s: normDecls(child.getAttribute('style')) });
          walk(child, marks, pre, 'div');
          out.push({ t: 'close', tag: 'div' });
          continue;
        }
        if (BLOCK.has(tag)) {
          // a single wrapper paragraph inside a list item / cell is not structure (Tiptap always wraps; TinyMCE often does not)
          const wrapper = tag === 'p' && ['li', 'td', 'th'].includes(parentTag) && !child.getAttribute('style') && !child.getAttribute('dir')
            && child.getAttribute('class') !== 'obt-formula';
          if (!wrapper) {
            const attrs = { s: normDecls(child.getAttribute('style')), dir: child.getAttribute('dir') || '' };
            if (tag === 'ol') attrs.start = child.getAttribute('start') || '1';
            if (tag === 'li') { const c = ` ${child.getAttribute('class') || ''} `; attrs.task = c.includes(' task-list-item ') ? (c.includes(' checked ') ? 'done' : 'open') : ''; }
            if (tag === 'td' || tag === 'th') { attrs.cs = child.getAttribute('colspan') || '1'; attrs.rs = child.getAttribute('rowspan') || '1'; }
            if (tag === 'table') attrs.border = child.getAttribute('border') || '';
            if (tag === 'pre') attrs.cls = child.getAttribute('class') || '';
            if (tag === 'p' && child.getAttribute('class')) attrs.cls = child.getAttribute('class').trim().replace(/\s+/g, ' ');
            out.push({ t: 'open', tag, ...attrs });
          } else if (out.length && out[out.length - 1].t !== 'open') out.push({ t: 'sep' });   // paragraph boundary inside a container
          walk(child, tag === 'pre' ? new Set() : marks, pre || tag === 'pre', tag === 'p' && wrapper ? parentTag : tag);
          if (!wrapper) out.push({ t: 'close', tag });
          continue;
        }
        walk(child, marksOf(child, marks), pre, parentTag);   // inline element: its marks apply to its content
      }
    };
    walk(box, new Set(), false, '');
  } finally { win.happyDOM.close(); }
  // trim text at block edges, drop empty paragraphs at the very end, drop a 'sep' directly before a close
  for (let i = 0; i < out.length; i++) {
    const o = out[i];
    if (o.t !== 'text' || o.m.includes('code')) continue;
    const prev = out[i - 1], next = out[i + 1];
    if (!prev || ['open', 'close', 'sep', 'br'].includes(prev.t)) o.s = o.s.replace(/^ +/, '');
    if (!next || ['open', 'close', 'sep', 'br'].includes(next.t)) o.s = o.s.replace(/ +$/, '');
  }
  let res = out.filter((o) => !(o.t === 'text' && o.s === ''));
  res = res.filter((o, i) => !(o.t === 'sep' && (res[i + 1]?.t === 'close' || res[i + 1]?.t === 'sep')));
  while (res.length >= 2 && res[res.length - 1].t === 'close' && res[res.length - 1].tag === 'p' && res[res.length - 2].t === 'open' && res[res.length - 2].tag === 'p') res = res.slice(0, -2);
  return res;
}

// First difference between two canonical forms (null when equal), for reports.
export function canonDiff(a, b) {
  const n = Math.max(a.length, b.length);
  for (let i = 0; i < n; i++) {
    if (JSON.stringify(a[i]) !== JSON.stringify(b[i])) return { at: i, source: a[i] ?? null, result: b[i] ?? null };
  }
  return null;
}
