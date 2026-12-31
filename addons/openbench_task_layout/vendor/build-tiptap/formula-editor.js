// SPDX-License-Identifier: MPL-2.0
// Column formulas in the Notes editor (formula-notes.js holds the model). Computed cells are empty in the document; their
// values are decorations. Local edits cannot write into them or take the header row away. "Name := expression" typed into a
// first-row header cell becomes a formula when the caret leaves the cell; the popover does the same.
import { Extension } from '@tiptap/core';
import { Plugin, PluginKey } from '@tiptap/pm/state';
import { Decoration, DecorationSet } from '@tiptap/pm/view';
import { Fragment, Slice } from '@tiptap/pm/model';
import { CellSelection, TableMap } from '@tiptap/pm/tables';
import { ySyncPluginKey, yUndoPluginKey } from '@tiptap/y-tiptap';
import { FormulaError, parse, parseHeader, renameReferences, validName } from './formula.js';
import { cellText, forTables, hasContent, tableModel } from './formula-notes.js';
import { ICON_BUTTON, closePopover, h, hideTip, openPopover, showTip, styles } from './formula-view.js';

const key = new PluginKey('obtFormulas');
const local = (tr) => !tr.getMeta(ySyncPluginKey);

// the first-row header cell around a position: its position, or null
function headerCellAt($pos) {
  for (let d = $pos.depth; d > 2; d--) {
    if ($pos.node(d).type.name === 'tableHeader' && $pos.node(d - 2).type.name === 'table' && $pos.index(d - 2) === 0) return $pos.before(d);
  }
  return null;
}

// { table, start (of its content), col } of the cell at `pos`
function cellInfo(doc, pos) {
  const $pos = doc.resolve(pos);
  if ($pos.parent.type.name !== 'tableRow' || !$pos.nodeAfter) return null;
  const table = $pos.node($pos.depth - 1);
  const start = $pos.start($pos.depth - 1);
  return { table, start, col: TableMap.get(table).findCell(pos - start).left, cell: $pos.nodeAfter };
}

// positions of the cells of a column below the header row
function bodyCells(table, start, col) {
  const map = TableMap.get(table);
  return [...new Set(Array.from({ length: map.height - 1 }, (_, i) => map.map[(i + 1) * map.width + col]))].map((o) => start + o);
}

// ---- guards -----------------------------------------------------------------------------------------------------------------------
function allowed(tr, state) {
  if (!tr.docChanged || !local(tr) || tr.getMeta('obtFormula')) return true;
  const before = new Set();
  let ok = true;
  forTables(state.doc, (table, pos, model) => {
    if (!model) return;
    for (const offset of model.computed.keys()) before.add(table.nodeAt(offset));
    // the header row stays a header row (deleting the whole table, or columns, is fine)
    const mapped = tr.mapping.mapResult(pos, 1);
    const now = mapped.deletedAfter ? null : tr.doc.nodeAt(mapped.pos);
    if (now?.type.name !== 'table') return;
    const allHeaders = (row) => row.content.content.every((c) => c.type.name === 'tableHeader');
    if (allHeaders(table.firstChild) && !allHeaders(now.firstChild)) ok = false;
    now.forEach((row, _, index) => { if (index && row.content.content.some((c) => (c.attrs.obtFormula ?? null) !== null)) ok = false; });
  });
  forTables(tr.doc, (table, pos, model) => {
    if (!model) return;
    for (const offset of model.computed.keys()) {
      const cell = table.nodeAt(offset);
      if (hasContent(cell) && !before.has(cell)) ok = false;
    }
  });
  return ok;
}

// ---- decorations ------------------------------------------------------------------------------------------------------------------
function decorations(doc) {
  const out = [];
  forTables(doc, (table, pos, model) => {
    if (!model) return;
    for (const [offset, col] of model.head) {
      const cell = table.nodeAt(offset);
      const at = pos + 1 + offset;
      const expr = model.formulas.get(col);
      out.push(Decoration.node(at, at + cell.nodeSize, {
        class: 'obt-formula-head', 'data-obt-expr': expr, 'data-obt-name': model.names[col], 'aria-label': `${model.names[col]}, column formula: ${expr}`
      }));
    }
    for (const [offset, { value }] of model.computed) {
      const cell = table.nodeAt(offset);
      const at = pos + 1 + offset;
      out.push(Decoration.node(at, at + cell.nodeSize, { class: 'obt-computed', 'aria-readonly': 'true' }));
      out.push(Decoration.widget(at + (cell.firstChild.isTextblock ? 2 : 1), () => h('span', { class: 'obt-calc', contenteditable: 'false' }, value),
        { side: -1, key: `calc:${value}`, ignoreSelection: true }));
    }
  });
  return DecorationSet.create(doc, out);
}

// ---- copy and paste ---------------------------------------------------------------------------------------------------------------
const textCell = (cell, value) => cell.type.create(cell.attrs,
  cell.type.schema.nodes.paragraph.create(null, value ? cell.type.schema.text(value) : null));

const mapNodes = (fragment, fn) => {
  const out = [];
  fragment.forEach((node) => out.push(fn(node) || (node.isLeaf ? node : node.copy(mapNodes(node.content, fn)))));
  return Fragment.fromArray(out);
};

// fill (true) or empty (false) the computed cells of every formula table in a slice
function computedInSlice(slice, fill) {
  return new Slice(mapNodes(slice.content, (node) => {
    if (node.type.name !== 'table') return null;
    const model = tableModel(node);
    if (!model) return null;
    // by position, not by node: identical empty cells can be one shared object
    const rows = [];
    node.forEach((row, rowOffset) => {
      const cells = [];
      row.forEach((cell, offset) => {
        const computed = model.computed.get(rowOffset + 1 + offset);
        cells.push(computed ? textCell(cell, fill ? computed.value : '') : cell);
      });
      rows.push(row.copy(Fragment.fromArray(cells)));
    });
    return node.copy(Fragment.fromArray(rows));
  }), slice.openStart, slice.openEnd);
}

// copying cells without their header: carry the values that are shown
function copied(slice, view) {
  const { selection, doc } = view.state;
  if (!(selection instanceof CellSelection) || selection.isColSelection()) return computedInSlice(slice, true);
  const values = [];
  const table = selection.$anchorCell.node(-1);
  const model = tableModel(table);
  if (!model) return slice;
  selection.forEachCell((_, pos) => values.push(model.computed.get(pos - selection.$anchorCell.start(-1))?.value));
  let i = 0;
  return new Slice(mapNodes(slice.content, (node) => {
    if (node.type.name !== 'tableCell' && node.type.name !== 'tableHeader') return null;
    const value = values[i++];
    return value === undefined ? node : textCell(node, value);
  }), slice.openStart, slice.openEnd);
}

// the plain-text flavour: Tiptap's own serializer reads the document (where computed cells are empty), not the copied slice
export function formulaClipboardText(slice) {
  let formulas = false;
  slice.content.descendants((node) => { if ((node.attrs.obtFormula ?? null) !== null) formulas = true; return !formulas; });
  return formulas ? slice.content.textBetween(0, slice.content.size, '\n\n', (leaf) => leaf.type.spec.toText?.({ node: leaf }) || '') : '';
}

export function transformFormulaPaste(slice) { return computedInSlice(slice, false); }

// ---- editing ----------------------------------------------------------------------------------------------------------------------
export function formulaExtension({ notice, say }) {
  let button = null;
  const hideButton = () => { button?.remove(); button = null; };

  const dispatch = (view, tr) => {
    const undo = yUndoPluginKey.getState(view.state)?.undoManager;
    undo?.stopCapturing();
    view.dispatch(tr.setMeta('obtFormula', true));
    undo?.stopCapturing();
  };

  // "Name := expression" for the header cell at `pos`; an empty expression removes the formula. False: left as it was.
  const apply = (view, pos, name, expr) => {
    const info = view.editable && cellInfo(view.state.doc, pos);
    if (!info || info.cell.type.name !== 'tableHeader') return false;
    const { table, start, col, cell } = info;
    if (!expr) return remove(view, pos, name);
    try { parse(expr); } catch (e) {
      if (!(e instanceof FormulaError)) throw e;
      notice(`The formula of "${name}" was left as text: ${e.message}`);
      return false;
    }
    const trial = table.type.create(table.attrs, mapNodes(table.content, (n) => (n === cell ? n.type.create({ ...n.attrs, obtFormula: expr }, n.content) : null)));
    const { invalid } = tableModel(trial) || {};
    if (invalid) { notice(`Column formulas do not work in a table with ${invalid}.`); return false; }
    const body = bodyCells(table, start, col);
    const filled = (cell.attrs.obtFormula ?? null) === null && body.some((p) => hasContent(view.state.doc.nodeAt(p)));
    if (filled && !window.confirm(`Replace the values of column "${name}" by the formula?`)) return false;
    const { schema } = view.state;
    const tr = view.state.tr;
    [...body].reverse().forEach((p) => {
      const c = tr.doc.nodeAt(p);
      if (hasContent(c)) tr.replaceWith(p + 1, p + c.nodeSize - 1, schema.nodes.paragraph.create());
    });
    tr.replaceWith(pos + 1, pos + cell.nodeSize - 1, schema.nodes.paragraph.create(null, schema.text(name)));
    tr.setNodeMarkup(pos, null, { ...cell.attrs, obtFormula: expr });
    dispatch(view, tr);
    return true;
  };

  // the column keeps the values it showed
  const remove = (view, pos, name) => {
    const info = view.editable && cellInfo(view.state.doc, pos);
    if (!info || (info.cell.attrs.obtFormula ?? null) === null) return false;
    const { table, start, col, cell } = info;
    const model = tableModel(table);
    const { schema } = view.state;
    const tr = view.state.tr;
    [...bodyCells(table, start, col)].reverse().forEach((p) => {
      const value = model.computed.get(p - start)?.value || '';
      const c = tr.doc.nodeAt(p);
      tr.replaceWith(p + 1, p + c.nodeSize - 1, schema.nodes.paragraph.create(null, value ? schema.text(value) : null));
    });
    if (name) tr.replaceWith(pos + 1, pos + cell.nodeSize - 1, schema.nodes.paragraph.create(null, schema.text(name)));
    tr.setNodeMarkup(pos, null, { ...cell.attrs, obtFormula: null });
    dispatch(view, tr);
    return true;
  };

  // a column that formulas refer to was renamed: they follow
  const rename = (view, pos, was, now) => {
    const info = cellInfo(view.state.doc, pos);
    if (!info || !was || !validName(now)) return;
    const model = tableModel(info.table);
    if (!model || model.names.includes(was) || model.names.indexOf(now) !== model.names.lastIndexOf(now)) return;
    const tr = view.state.tr;
    for (const [offset, col] of [...model.head].reverse()) {
      const expr = model.formulas.get(col);
      const next = renameReferences(expr, { [was]: now });
      if (next !== expr) tr.setNodeMarkup(info.start + offset, null, { ...info.table.nodeAt(offset).attrs, obtFormula: next });
    }
    if (tr.docChanged) dispatch(view, tr);
  };

  // the caret left a header cell that was typed into
  const commit = (view, { pos, name, typed, text: left }) => {
    if (view.isDestroyed || !view.editable || !typed) return;
    const at = relocateCell(view.state.doc, pos, left);
    if (at === null) return;
    pos = at;
    const info = cellInfo(view.state.doc, pos);
    if (!info || info.cell.type.name !== 'tableHeader') return;
    const text = info.cell.textContent.trim();
    const header = text.includes(':=') ? parseHeader(text) : null;
    if (header) {
      const was = name;
      if (apply(view, pos, header.name, header.expr)) rename(view, pos, was, header.name);
    } else if (text !== name) rename(view, pos, name, text);
  };

  const popover = (view, pos) => {
    const info = cellInfo(view.state.doc, pos);
    if (!info) return;
    const { table, start, col, cell } = info;
    const map = TableMap.get(table);
    if (map.height < 2) { notice('A formula column needs at least one row below its name.'); return; }
    const names = Array.from({ length: map.width }, (_, c) => cellText(table.nodeAt(map.map[c])));
    const parsed = parseHeader(names[col]);
    const name = parsed?.name ?? names[col];
    const expr = cell.attrs.obtFormula ?? parsed?.expr ?? '';
    const has = (cell.attrs.obtFormula ?? null) !== null;
    // the cell may have moved by the time Apply is pressed (a collaborator): find it again by its node
    const find = () => {
      if (view.state.doc.nodeAt(pos) === cell) return pos;
      let found = null;
      view.state.doc.descendants((node, p) => { if (node === cell || (p === pos && node.type === cell.type)) found = found === null || node === cell ? p : found; });
      return found;
    };
    openPopover({
      rect: view.nodeDOM(pos).getBoundingClientRect(),
      name,
      expr,
      names: names.filter((n, c) => c !== col && n),
      filled: false,   // apply() asks
      apply: (n, e) => { const p = find(); if (p !== null && apply(view, p, n, e)) say?.('Column formula set'); view.focus(); },
      remove: has ? () => { const p = find(); if (p !== null && remove(view, p, name)) say?.('Column formula removed'); view.focus(); } : null
    });
  };

  const placeButton = (view) => {
    const pos = view.editable && view.hasFocus() ? headerCellAt(view.state.selection.$from) : null;
    const dom = pos === null ? null : view.nodeDOM(pos);
    if (!dom?.getBoundingClientRect) { hideButton(); return; }
    if (!button) {
      styles();
      button = h('button', { type: 'button', class: 'obt-fx-button', title: 'Make this a formula column', 'aria-label': 'Make this a formula column' }, ICON_BUTTON);
      button.addEventListener('mousedown', (e) => e.preventDefault());   // the caret stays
      button.addEventListener('click', () => { const at = Number(button.dataset.pos); hideButton(); popover(view, at); });
      document.body.append(button);
    }
    button.dataset.pos = pos;
    const rect = dom.getBoundingClientRect();
    button.style.left = `${rect.right - button.offsetWidth}px`;
    button.style.top = `${rect.top - button.offsetHeight - 2}px`;
  };

  const tipFor = (cell) => showTip(cell.getBoundingClientRect(), cell.dataset.obtName, cell.dataset.obtExpr);

  return Extension.create({
    name: 'obtColumnFormulas',
    priority: 1000,   // before the table's own Enter / Tab
    addKeyboardShortcuts() {
      return {
        Enter: ({ editor }) => {
          const { view } = editor;
          const pos = headerCellAt(view.state.selection.$from);
          const header = pos === null ? null : parseHeader(view.state.doc.nodeAt(pos).textContent.trim());
          return header ? apply(view, pos, header.name, header.expr) : false;
        }
      };
    },
    addProseMirrorPlugins() {
      return [new Plugin({
        key,
        filterTransaction(tr, state) {
          const ok = allowed(tr, state);
          if (!ok) notice('Formula columns are calculated: their cells and the header row cannot be changed by hand.');
          return ok;
        },
        state: {
          // where the caret is in a header row: { pos, name (on entering), typed }, and the cell it just left
          init: () => ({ here: null, left: null }),
          apply(tr, value, oldState, newState) {
            let { here } = value;
            if (here && tr.docChanged) {
              const mapped = tr.mapping.mapResult(here.pos, 1);
              const changed = local(tr) && !tr.getMeta('obtFormula') && newState.doc.nodeAt(mapped.pos)?.textContent !== oldState.doc.nodeAt(here.pos)?.textContent;
              here = mapped.deletedAfter && !local(tr) ? relocate(here, newState) : { ...here, pos: mapped.pos, typed: here.typed || changed };
            }
            const pos = headerCellAt(newState.selection.$from);
            if (pos === (here?.pos ?? null)) return { here, left: value.left };
            const next = pos === null ? null : { pos, name: newState.doc.nodeAt(pos).textContent.trim(), typed: false };
            return { here: next, left: here ? { ...here, text: newState.doc.nodeAt(here.pos)?.textContent } : value.left };
          }
        },
        props: {
          decorations: (state) => decorations(state.doc),
          transformCopied: copied,
          handleDOMEvents: {
            mouseover: (view, e) => { const cell = e.target.closest?.('[data-obt-expr]'); if (cell) tipFor(cell); return false; },
            mouseout: (view, e) => { const cell = e.target.closest?.('[data-obt-expr]'); if (cell && !cell.contains(e.relatedTarget)) hideTip(); return false; },
            blur: (view, e) => {
              if (e.relatedTarget?.closest?.('.obt-fx-pop, .obt-fx-button')) return false;
              hideButton();
              hideTip();
              const { here } = key.getState(view.state);
              // after the click that took the focus: a confirm() during blur would swallow it
              const typed = here?.typed && { ...here, text: view.state.doc.nodeAt(here.pos)?.textContent };
              if (typed) setTimeout(() => { if (!view.isDestroyed && !view.hasFocus()) { commit(view, typed); here.typed = false; } }, 200);
              return false;
            },
            focus: (view) => { setTimeout(() => !view.isDestroyed && placeButton(view)); return false; }
          }
        },
        view() {
          let handled = null;
          return {
            update(view, previous) {
              const { left, here } = key.getState(view.state);
              if (left && left !== handled) {
                handled = left;
                setTimeout(() => commit(view, left));
              }
              placeButton(view);
              if (!previous.selection.eq(view.state.selection)) {
                const cell = here && view.hasFocus() ? view.nodeDOM(here.pos) : null;
                if (cell?.dataset?.obtExpr) tipFor(cell);
                else hideTip();
              }
            },
            destroy() { hideButton(); hideTip(); closePopover(); }
          };
        }
      })];
    }
  });
}

// a deferred conversion: the cell may have moved meanwhile (a collaborator). Its position if it still reads as it did, else the
// only header cell that does, else null
function relocateCell(doc, pos, text) {
  const reads = (node) => node?.type.name === 'tableHeader' && node.textContent === text;
  if (pos >= 0 && pos < doc.content.size && reads(doc.nodeAt(pos))) return pos;
  const found = [];
  doc.descendants((node, at) => { if (reads(node)) found.push(at); });
  return found.length === 1 ? found[0] : null;
}

// a remote change replaced the node the caret was in: it cannot be followed, so nothing is converted
const relocate = (here, state) => {
  const pos = headerCellAt(state.selection.$from);
  return pos === null ? null : { ...here, pos, typed: false };
};

