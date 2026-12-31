// SPDX-License-Identifier: MPL-2.0
// Named command handlers shared by the fixed toolbar, the bubble, the "+" and the "/" list (plan-v22 1.2-1.4, plan-v23+).
// Rules: block insertions go to the boundary AFTER the selection's last top-level block (a selection is never replaced); "/" and "+"
// replace only their validated paragraph; every chooser holds its target as Yjs relative positions and re-checks it at commit;
// one Undo removes exactly one inserted block (stopCapturing around each command). Nothing here writes while the editor is read-only.
import { TextSelection } from '@tiptap/pm/state';
import { getMarkRange } from '@tiptap/core';
import { yUndoPluginKey } from '@tiptap/y-tiptap';
import * as Y from 'yjs';
import { anchorAt } from './upload.js';
import { ySyncPluginKey, relativePositionToAbsolutePosition } from '@tiptap/y-tiptap';

const undoBoundary = (state) => yUndoPluginKey.getState(state)?.undoManager?.stopCapturing();
const resolveRel = (state, rel) => {
  const b = ySyncPluginKey.getState(state)?.binding;
  if (!b || !rel) return null;
  const pos = relativePositionToAbsolutePosition(b.doc, b.type, rel, b.mapping);
  return pos == null || pos < 0 || pos > state.doc.content.size ? null : pos;
};

// ---- targets -------------------------------------------------------------------------------------------------------------------
// 'after': insert after the top-level block that contains `pos` (selection end).  'replace': replace the top-level paragraph that
// starts at `pos` and whose ENTIRE content is exactly `text` ("/query"; "" for the "+" on an empty paragraph).
// The shared (Yjs) element of the top-level block at `from`: a 'replace' target is bound to that element's IDENTITY, so a collaborator
// deleting it makes the commit refuse (a position would slide onto the next, possibly identical, paragraph).
const bindingOf = (state) => ySyncPluginKey.getState(state)?.binding;
function yElementAt(state, from) {
  const b = bindingOf(state), node = state.doc.nodeAt(from);
  if (!b || !node) return null;
  for (const [y, pm] of b.mapping) if (pm === node) return y;
  return null;
}
function posOfYElement(state, y) {
  const b = bindingOf(state);
  if (!b || !y || y._item?.deleted) return null;
  const node = b.mapping.get(y);
  if (!node) return null;
  let at = null;
  state.doc.forEach((n, off) => { if (at === null && n === node) at = off; });
  return at;
}
export function captureTarget(editor, source) {
  const { state } = editor;
  if (source?.kind === 'replace') return { kind: 'replace', el: yElementAt(state, source.from), text: source.text };
  return { kind: 'after', rel: anchorAt(state, state.selection.to) };
}
// The top-level paragraph at `pos` (its start) if its entire content is one text node equal to `text` (or empty for ''), else null.
export function queryParagraph(doc, start, text) {
  const $p = doc.resolve(Math.min(start, doc.content.size));
  const para = $p.depth === 1 ? $p.parent : (doc.nodeAt(start)?.type.name === 'paragraph' && doc.resolve(start).depth === 0 ? doc.nodeAt(start) : null);
  let from;
  if ($p.depth === 1 && $p.parent.type.name === 'paragraph') from = $p.before(1);
  else if (para) from = start;
  else return null;
  const node = doc.nodeAt(from);
  if (!node || node.type.name !== 'paragraph') return null;
  if (text === '') return node.content.size === 0 ? { from, to: from + node.nodeSize } : null;
  if (node.childCount !== 1 || !node.firstChild.isText || node.firstChild.text !== text) return null;
  if (node.firstChild.marks.some((m) => m.type.name === 'code')) return null;   // became inline code meanwhile: no longer a command
  return { from, to: from + node.nodeSize };
}
// Re-resolves a target at commit -> { from, to } (to === from for an insertion) or null (gone / changed: nothing is inserted).
export function resolveTarget(editor, target) {
  const { state } = editor;
  if (target.kind === 'replace') { const at = posOfYElement(state, target.el); return at == null ? null : queryParagraph(state.doc, at, target.text); }
  const pos = resolveRel(state, target.rel);
  if (pos == null) return null;
  const $pos = state.doc.resolve(pos);
  const at = $pos.depth >= 1 ? $pos.after(1) : pos;
  return { from: at, to: at };
}
// Inserts / replaces with `nodes` (ProseMirror nodes) at a resolved target, puts the caret in the first text position inside them.
function place(editor, range, nodes, caretOffset = 1) {
  const { state, view } = editor;
  undoBoundary(state);
  const tr = state.tr.replaceWith(range.from, range.to, nodes);
  const at = Math.min(range.from + caretOffset, tr.doc.content.size);
  tr.setSelection(TextSelection.near(tr.doc.resolve(at), 1)).scrollIntoView();
  view.dispatch(tr);
  undoBoundary(view.state);
  view.focus();
  return true;
}

// ---- block builders ---------------------------------------------------------------------------------------------------------------
const S = (editor) => editor.schema;
const p = (editor, text, marks) => S(editor).nodes.paragraph.create(null, text ? S(editor).text(text, marks) : null);
const cell = (editor, type, text, bold) => S(editor).nodes[type].create(null, p(editor, text, bold ? [S(editor).marks.bold.create()] : null));
export function buildTable(editor, rows, cols, header) {
  const { table, tableRow } = S(editor).nodes;
  const out = [];
  for (let r = 0; r < rows; r++) {
    const cells = [];
    for (let c = 0; c < cols; c++) cells.push(cell(editor, header && r === 0 ? 'tableHeader' : 'tableCell', ''));
    out.push(tableRow.create(null, cells));
  }
  return table.create(null, out);
}
// Well plate: header row (top-left "N-well", then 1..cols) and a header column of bold row letters; wells are ordinary cells.
export const PLATES = [[6, 2, 3], [12, 3, 4], [24, 4, 6], [48, 6, 8], [96, 8, 12], [384, 16, 24]];
export function buildPlate(editor, wells) {
  const [, rows, cols] = PLATES.find(([w]) => w === wells) || PLATES[4];
  const { table, tableRow } = S(editor).nodes;
  const head = [cell(editor, 'tableHeader', `${wells}-well`)];
  for (let c = 1; c <= cols; c++) head.push(cell(editor, 'tableHeader', String(c)));
  const out = [tableRow.create(null, head)];
  for (let r = 0; r < rows; r++) {
    const cells = [cell(editor, 'tableHeader', String.fromCharCode(65 + r), true)];
    for (let c = 0; c < cols; c++) cells.push(cell(editor, 'tableCell', ''));
    out.push(tableRow.create(null, cells));
  }
  return table.create(null, out);
}
export const MIXTURE = [
  ['Component'], ['Stock'], ['Final'],
  ['Vol per rxn (uL)', 'IF(ISBLANK([Stock]), FILL(20), [Final] / [Stock] * 20)'],
  ['Total (uL)', '[Vol per rxn (uL)] * 96 * 1.1']
];
export function buildMixture(editor) {
  const { table, tableRow, tableHeader } = S(editor).nodes;
  const head = MIXTURE.map(([name, expr]) => tableHeader.create({ obtFormula: expr || null }, p(editor, name)));
  const out = [tableRow.create(null, head)];
  for (let r = 0; r < 4; r++) out.push(tableRow.create(null, MIXTURE.map(() => cell(editor, 'tableCell', ''))));
  return table.create(null, out);
}
export function buildCallout(editor, kind) {
  const { details, detailsSummary, detailsContent } = S(editor).nodes;
  return details.create({ kind }, [detailsSummary.create(), detailsContent.create(null, p(editor))]);
}

// ---- availability ------------------------------------------------------------------------------------------------------------------
const inCode = (state) => !!state.selection.$from.parent.type.spec.code || state.selection.$from.marks().some((m) => m.type.name === 'code');
// Inline code would strip marks it excludes (sub/sup, link, colours, bold...) or cannot hold inline nodes: unavailable then.
export function codeMarkAvailable(state) {
  const { from, to, empty, $from } = state.selection;
  const code = state.schema.marks.code;
  if ($from.parent.type.spec.code) return false;
  if (empty) return !(state.storedMarks || $from.marks()).some((m) => m.type !== code && code.excludes(m.type));   // incl. pending marks
  let ok = true;
  state.doc.nodesBetween(from, to, (n) => {
    if (!ok) return false;
    if (n.isInline && !n.isText) ok = false;
    if (n.isText && n.marks.some((m) => m.type !== code && code.excludes(m.type))) ok = false;
    return true;
  });
  return ok;
}
// Link popover: one text block, text only, and either no link or ONE contiguous link (identical attributes) -> { from, to, href } | null
export function linkRange(state) {
  const { selection, schema } = state;
  const link = schema.marks.link;
  let { from, to } = selection;
  const { $from, $to, empty } = selection;
  if (!$from.parent.isTextblock || $from.parent.type.spec.code || !$from.sameParent($to)) return null;
  if (empty) {
    const r = getMarkRange($from, link);
    if (!r) return null;
    ({ from, to } = r);
  }
  let marks = null, ok = true, mixed = false;
  state.doc.nodesBetween(from, to, (n) => {
    if (!ok) return false;
    if (!n.isInline) return true;                       // block ancestors (list items, cells...) are descended into
    if (!n.isText) { ok = false; return false; }
    const l = n.marks.find((m) => m.type === link) || null;
    if (marks === null) marks = l || false;
    else if ((marks || null) !== l && !(marks && l && marks.eq(l))) mixed = true;
    return false;
  });
  if (!ok || mixed || from === to) return null;
  return { from, to, href: marks ? marks.attrs.href : '' };
}

export const COLORS = [['Default', null], ['Gray', '#4b5563'], ['Red', '#b91c1c'], ['Orange', '#c2410c'], ['Green', '#15803d'], ['Teal', '#0f766e'],
  ['Blue', '#1d4ed8'], ['Purple', '#7e22ce'], ['Pink', '#be185d']];
export const HIGHLIGHTS = [['None', null], ['Yellow', '#fef08a'], ['Green', '#bbf7d0'], ['Blue', '#bfdbfe'], ['Pink', '#fbcfe8'], ['Gray', '#e5e7eb'], ['Orange', '#fed7aa']];
export const SYMBOLS = [['µ', 'micro'], ['°', 'degree'], ['±', 'plus-minus'], ['×', 'times'], ['÷', 'divide'], ['≈', 'approximately'], ['≠', 'not equal'],
  ['≤', 'less or equal'], ['≥', 'greater or equal'], ['→', 'arrow right'], ['←', 'arrow left'], ['⇌', 'equilibrium'], ['Δ', 'delta (capital)'],
  ['α', 'alpha'], ['β', 'beta'], ['γ', 'gamma'], ['δ', 'delta'], ['λ', 'lambda'], ['σ', 'sigma'], ['Ω', 'ohm / omega'], ['Å', 'angstrom'],
  ['‰', 'per mille'], ['²', 'superscript two'], ['³', 'superscript three'], ['⁻', 'superscript minus'], ['¹', 'superscript one'],
  ['₂', 'subscript two'], ['₃', 'subscript three'], ['℃', 'degree Celsius'], ['✓', 'check mark'], ['✗', 'cross mark'], ['†', 'dagger']];

// ---- the commands ---------------------------------------------------------------------------------------------------------------------
// Each block command takes a resolved range from the caller (toolbar: 'after' target; "/" or "+": the validated paragraph).
export function insertBlock(editor, range, kind, arg) {
  if (!editor.isEditable || !range) return false;
  const s = S(editor);
  switch (kind) {
    case 'section': {
      const h = s.nodes.heading.create({ level: 2 }, s.text('Section title'));
      const ok = place(editor, range, [s.nodes.horizontalRule.create(), h], 2);
      if (ok) { const { state } = editor; const $h = state.selection.$from; editor.view.dispatch(state.tr.setSelection(TextSelection.create(state.doc, $h.start(), $h.end()))); }
      return ok;
    }
    case 'divider': return place(editor, range, [s.nodes.horizontalRule.create(), p(editor)], 2);
    case 'codeBlock': return place(editor, range, [s.nodes.codeBlock.create()], 1);
    case 'quote': return place(editor, range, [s.nodes.blockquote.create(null, p(editor))], 2);
    case 'table': return place(editor, range, [buildTable(editor, arg.rows, arg.cols, arg.header)], 4);
    // Mixture prep: a table with two column formulas (formula-notes.js)
    case 'mixture': return place(editor, range, [buildMixture(editor)], 4);
    case 'plate': return place(editor, range, [buildPlate(editor, arg)], 4);
    case 'critical': case 'pause': return place(editor, range, [buildCallout(editor, kind)], 4);
    // science blocks (science-views.js builds the node; the caret goes right after the atom)
    case 'science': return place(editor, range, [arg], arg.nodeSize);
    // a fixed text paragraph (Aggregate time)
    case 'text': return place(editor, range, [p(editor, arg)], 1 + arg.length);
    case 'heading': return place(editor, range, [s.nodes.heading.create({ level: arg })], 1);
    case 'paragraph': return place(editor, range, [p(editor)], 1);
    case 'bulletList': case 'orderedList': {
      const item = s.nodes.listItem.create(null, p(editor));
      return place(editor, range, [s.nodes[kind].create(null, item)], 3);
    }
    case 'taskList': {
      const item = s.nodes.taskItem.create({ checked: false }, p(editor));
      return place(editor, range, [s.nodes.taskList.create(null, item)], 3);
    }
    default: return false;
  }
}
// Plain text at ONE anchored point (Symbol): never replaces a selection; from "/" it replaces only the validated query text.
export function insertTextAt(editor, target, text) {
  if (!editor.isEditable) return false;
  const { state } = editor;
  if (target.kind === 'replace') {
    const r = resolveTarget(editor, target);
    if (!r) return false;
    undoBoundary(state);
    const from = r.from + 1, to = r.to - 1;
    editor.view.dispatch(state.tr.insertText(text, from, to));
  } else if (target.kind === 'inlineQuery') {
    const r = resolveInlineQuery(editor, target);
    if (!r) return false;
    undoBoundary(state);
    editor.view.dispatch(state.tr.insertText(text, r.from, r.to));
  } else {
    const pos = resolveRel(state, target.rel);
    if (pos == null) return false;
    const $pos = state.doc.resolve(pos);
    if (!$pos.parent.inlineContent || $pos.parent.type.spec.code) return false;
    undoBoundary(state);
    const tr = state.tr.insertText(text, pos, pos);
    editor.view.dispatch(tr.setSelection(TextSelection.create(tr.doc, pos + text.length)));
  }
  undoBoundary(editor.state);
  editor.view.focus();
  return true;
}
// "/query" typed inside a text block that is not a top-level query-only paragraph (inline scope): range + exact text
// bound to the IDENTITY of the query's first and last characters (Yjs items): if a collaborator deletes them, a position would slide onto
// another, identical "/query" - the commit then refuses instead.
// (y-prosemirror's relative positions associate to the LEFT: the position after a character identifies that character)
export function captureInlineQuery(editor, range, text) {
  const st = editor.state;
  return { kind: 'inlineQuery', rel: anchorAt(st, range.from + 1), relLast: anchorAt(st, range.to), text };
}
const charDeleted = (state, rel) => {
  const b = bindingOf(state);
  if (!b || !rel?.item) return true;
  try { const it = Y.getItem(b.doc.store, rel.item); return !it || it.deleted; } catch { return true; }
};
export function resolveInlineQuery(editor, target) {
  if (charDeleted(editor.state, target.rel) || charDeleted(editor.state, target.relLast)) return null;
  const afterFirst = resolveRel(editor.state, target.rel);
  if (afterFirst == null) return null;
  const from = afterFirst - 1;                         // the "/" (first character) itself
  if (resolveRel(editor.state, target.relLast) !== from + target.text.length) return null;
  const to = from + target.text.length;
  if (to > editor.state.doc.content.size) return null;
  const $f = editor.state.doc.resolve(from), $t = editor.state.doc.resolve(to);
  if (!$f.sameParent($t) || !$f.parent.isTextblock) return null;
  let textOnly = true;
  editor.state.doc.nodesBetween(from, to, (n) => { if (n.isInline && !n.isText) textOnly = false; });
  if (!textOnly || editor.state.doc.textBetween(from, to) !== target.text) return null;
  let code = !!$f.parent.type.spec.code;                // code since the query was typed (block, or a code mark on any of its characters)
  editor.state.doc.nodesBetween(from, to, (n) => { if (n.isText && n.marks.some((m) => m.type.name === 'code')) code = true; });
  if (code) return null;
  const before = $f.parentOffset > 0 ? editor.state.doc.textBetween(from - 1, from, '\n', '\ufffc') : '';
  const after = to < $t.end() ? editor.state.doc.textBetween(to, to + 1, '\n', '\ufffc') : '';
  if ((before && !/[ \u00a0]/.test(before)) || (after && !/\s/.test(after))) return null;      // the query is no longer a word of its own
  return { from, to };
}

export const canRun = {
  heading: (editor) => editor.can().setHeading({ level: 1 }) || editor.isActive('heading'),
  list: (editor, name) => editor.can()[name === 'taskList' ? 'toggleTaskList' : name === 'bulletList' ? 'toggleBulletList' : 'toggleOrderedList'](),
  code: (editor) => codeMarkAvailable(editor.state),
  link: (editor) => !!linkRange(editor.state),
  inCode
};
