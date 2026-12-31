// SPDX-License-Identifier: MPL-2.0
// Column formulas of Notes tables, shared by the browser editor, the Markdown converter and the sync server. A formula is the
// `obtFormula` attribute of a FIRST-ROW header cell. Computed cells are EMPTY in the document: their values exist only as browser
// decorations, in the server's HTML mirror and in exports. Anything typed into them by a concurrent-edit race is ignored.
import { TableMap } from '@tiptap/pm/tables';
import { computeColumns } from './formula.js';

const cache = new WeakMap();   // table node -> model (nodes are immutable)

// what a cell reads as: its text; an image / mention, or a superscript (10^6 is not 106), is not a number
export function cellText(cell) {
  let script = false;
  cell.descendants((n) => { if (n.marks.some((m) => m.type.name === 'superscript' || m.type.name === 'subscript')) script = true; });
  const text = cell.textBetween(0, cell.content.size, '\n', '￼').trim();
  return script ? `${text}￼` : text;
}

export const hasContent = (cell) => !(cell.childCount === 1 && cell.firstChild.type.name === 'paragraph' && cell.firstChild.content.size === 0);

// null when the table has no formula. Else:
//   { invalid, width, names, formulas: Map(col -> expr), head: Map(offset -> col), computed: Map(offset -> { col, row, value }) }
// offsets are cell positions relative to the start of the table's content.
export function tableModel(table) {
  if (cache.has(table)) return cache.get(table);
  const model = build(table);
  cache.set(table, model);
  return model;
}

function build(table) {
  const map = TableMap.get(table);
  const { width, height } = map;
  const at = (row, col) => map.map[row * width + col];
  const formulas = new Map();
  const head = new Map();
  for (let col = 0; col < width; col++) {
    const offset = at(0, col);
    const cell = table.nodeAt(offset);
    if (cell.type.name !== 'tableHeader' || cell.attrs.obtFormula === null || cell.attrs.obtFormula === undefined || head.has(offset)) continue;
    formulas.set(col, String(cell.attrs.obtFormula));
    head.set(offset, col);
  }
  if (!formulas.size) return null;

  let invalid = null;   // no formulas in merged tables, nor in tables with a header column (well plates)
  table.descendants((n) => {
    if (n.type.name === 'tableCell' || n.type.name === 'tableHeader') {
      if (n.attrs.colspan > 1 || n.attrs.rowspan > 1) invalid = 'merged cells';
      return false;
    }
    return true;
  });
  for (let row = 1; row < height && !invalid; row++) if (table.nodeAt(at(row, 0))?.type.name === 'tableHeader') invalid = 'a header column';

  const names = Array.from({ length: width }, (_, col) => cellText(table.nodeAt(at(0, col))));
  const rows = Array.from({ length: height - 1 }, (_, i) => Array.from({ length: width }, (_, col) => {
    const cell = table.nodeAt(at(i + 1, col));
    return cell ? cellText(cell) : '';
  }));

  let values = {};
  if (!invalid) {
    const columns = {};
    for (const [col, expr] of formulas) columns[names[col]] = expr;
    ({ values } = computeColumns({ header: names, rows, columns }));
  }
  const computed = new Map();
  for (const col of formulas.keys()) {
    for (let row = 1; row < height; row++) {
      const offset = at(row, col);
      if (offset === undefined || computed.has(offset)) continue;
      // an unnamed formula column, a merged table: #REF
      computed.set(offset, { col, row, value: values[col]?.[row - 1] ?? '#REF' });
    }
  }
  return { invalid, width, names, formulas, head, computed };
}

// every table of a document with its position: fn(table, pos, model|null)
export function forTables(doc, fn) {
  doc.descendants((node, pos) => {
    if (node.type.name === 'table') fn(node, pos, tableModel(node));
    return true;
  });
}

// ---- JSON transforms (server mirror, Markdown export) --------------------------------------------------------------------------
// Returns `json` with every table that has formulas rewritten by edit(cellJson, { header, expr, name, value }).
export function mapFormulaTables(schema, json, edit) {
  if (json.type === 'table') {
    const node = schema.nodeFromJSON(json);
    const model = tableModel(node);
    const content = (json.content || []).map((row) => ({ ...row, content: (row.content || []).map((c) => mapInside(schema, c, edit)) }));
    if (model) {
      const map = TableMap.get(node);
      const offsets = new Set();   // cells in document order = increasing offsets
      const order = [];
      for (const offset of map.map) if (!offsets.has(offset)) { offsets.add(offset); order.push(offset); }
      order.sort((a, b) => a - b);
      let i = 0;
      for (const row of content) {
        row.content = row.content.map((cell) => {
          const offset = order[i++];
          if (model.head.has(offset)) {
            const col = model.head.get(offset);
            return edit(cell, { header: true, expr: model.formulas.get(col), name: model.names[col] });
          }
          if (model.computed.has(offset)) return edit(cell, { header: false, value: model.computed.get(offset).value });
          return cell;
        });
      }
    }
    return { ...json, content };
  }
  return mapInside(schema, json, edit);
}
const mapInside = (schema, json, edit) => (json.content ? { ...json, content: json.content.map((c) => mapFormulaTables(schema, c, edit)) } : json);
