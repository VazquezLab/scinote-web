// SPDX-License-Identifier: MPL-2.0
// Column formulas in step / result / protocol-template tables (core's global Handsontable 6.2.2), built into
// vendor/assets/obt/formula-ui.js. The server calculates (table_formulas.rb); this only shows the formulas and writes
// "Name := expression" into the header cell, so the table's own save does the work.
import { ICON_BUTTON, closePopover, h, hideTip, openPopover, showTip, styles } from './formula-view.js';
import { parseHeader } from './formula.js';

const inTable = (hot) => Boolean(hot.rootElement?.closest?.('.content__table-container')) && hot.getSettings().formulas;
const text = (hot, row, col) => String(hot.getSourceDataAtCell(row, col) ?? '').trim();
const headName = (hot, row, col) => parseHeader(text(hot, row, col))?.name ?? text(hot, row, col);

// the row the formulas are keyed in, or -1
function headerRow(hot) {
  const head = hot.getCellsMeta().find((m) => m?.className?.includes('obt-formula-head'));
  return head ? head.row : -1;
}

function edit(hot, row, col) {
  const at = headerRow(hot);
  const header = at >= 0 ? at : 0;
  const meta = hot.getCellMeta(header, col);
  const expr = meta.className?.includes('obt-formula-head') ? meta.obtExpr : parseHeader(text(hot, header, col))?.expr;
  const name = headName(hot, header, col);
  const names = Array.from({ length: hot.countCols() }, (_, c) => (c === col ? '' : headName(hot, header, c))).filter(Boolean);
  const below = Array.from({ length: hot.countRows() - header - 1 }, (_, i) => header + 1 + i);
  const filled = !expr && below.some((r) => text(hot, r, col) !== '');
  const td = hot.getCell(header, col) || hot.getCell(row, col) || hot.rootElement;
  if (!below.length) { window.HelperModule?.flashAlertMsg('A formula column needs at least one row below its name.', 'warning'); return; }

  const write = (changes) => {
    hot.selectCell(header, col);
    hot.setDataAtCell(changes);
  };
  openPopover({
    rect: td.getBoundingClientRect(),
    name,
    expr,
    names,
    filled,
    apply: (column, formula) => write([...(expr ? [] : below.map((r) => [r, col, ''])), [header, col, `${column} := ${formula}`]]),
    remove: expr && meta.obtExpr ? () => write([[header, col, `${name} :=`]]) : null
  });
}

let button = null;
function hideButton() {
  button?.remove();
  button = null;
}

function showButton(hot, row, col) {
  hideButton();
  const at = headerRow(hot);
  if (row !== (at >= 0 ? at : 0)) return;
  const td = hot.getCell(row, col);
  if (!td) return;
  styles();
  button = h('button', {
    type: 'button', class: 'obt-fx-button', title: 'Make this a formula column', 'aria-label': 'Make this a formula column'
  }, ICON_BUTTON);
  // mousedown would close the cell editor (and the table's edit mode) first
  ['mousedown', 'mouseup'].forEach((type) => button.addEventListener(type, (e) => { e.preventDefault(); e.stopPropagation(); }));
  button.obtCell = `${row},${col}`;
  button.addEventListener('click', (e) => {
    e.stopPropagation();
    hideButton();
    hot.getActiveEditor()?.finishEditing(false);
    edit(hot, row, col);
  });
  const rect = td.getBoundingClientRect();
  document.body.append(button);
  button.style.left = `${rect.right - 30}px`;
  button.style.top = `${rect.top - button.offsetHeight - 2}px`;
}

function hook(H) {
  if (!H?.hooks || H.__obtFormulaUi) return;
  H.__obtFormulaUi = true;

  H.hooks.add('afterRenderer', function (td, row, col, prop, value, cellProperties) {
    if (cellProperties.obtExpr && cellProperties.className?.includes('obt-formula-head')) {
      td.dataset.obtExpr = cellProperties.obtExpr;
      td.setAttribute('aria-label', `${value}, column formula: ${cellProperties.obtExpr}`);
    } else if (td.dataset.obtExpr) {
      delete td.dataset.obtExpr;
      td.removeAttribute('aria-label');
    }
  });
  H.hooks.add('afterBeginEditing', function (row, col) { if (inTable(this)) { hideTip(); showButton(this, row, col); } });
  H.hooks.add('afterDeselect', () => hideButton());
  H.hooks.add('afterDestroy', () => { hideButton(); hideTip(); });
  H.hooks.add('afterSelectionEnd', function (row, col, row2, col2) {
    if (!inTable(this)) return;
    // a double click ends its selection after the editor has opened: the button of that cell stays
    if (button?.obtCell !== `${row},${col}`) hideButton();
    const td = row === row2 && col === col2 ? this.getCell(row, col) : null;
    if (td?.dataset.obtExpr) showTip(td.getBoundingClientRect(), headName(this, row, col), td.dataset.obtExpr);
    else hideTip();
  });
  H.hooks.add('afterContextMenuDefaultOptions', function (options) {
    if (!inTable(this)) return;
    options.items.push({ name: '---------' }, {
      key: 'obt_formula',
      name: 'Column formula...',
      disabled() { return !this.getSelectedLast() || this.getSelectedLast()[1] < 0; },
      callback() {
        const [row, col] = this.getSelectedLast();
        setTimeout(() => edit(this, Math.max(row, 0), col)); // after the menu has closed
      }
    });
  });
  H.hooks.add('beforeRemoveRow', function (index, amount) {
    if (!inTable(this)) return undefined;
    const at = headerRow(this);
    if (at < index || at >= index + amount) return undefined;
    window.HelperModule?.flashAlertMsg('This row names the formula columns. Remove the formulas first ("Name :=").', 'warning');
    return false;
  });
}

if (!window.__obtFormulaTips) {
  window.__obtFormulaTips = true;
  document.addEventListener('mouseover', (e) => {
    const td = e.target.closest?.('td[data-obt-expr]');
    if (!td || td.contains(e.relatedTarget)) return;
    showTip(td.getBoundingClientRect(), td.textContent.trim(), td.dataset.obtExpr);
  });
  document.addEventListener('mouseout', (e) => {
    const td = e.target.closest?.('td[data-obt-expr]');
    if (td && !td.contains(e.relatedTarget)) hideTip();
  });
  ['scroll', 'mousedown'].forEach((type) => document.addEventListener(type, () => hideTip(), true));
  document.addEventListener('turbolinks:before-visit', () => { closePopover(); hideButton(); hideTip(); });
}
// core includes handsontable in the page body and Turbolinks runs it again on a visit: hook every constructor once
hook(window.Handsontable);
