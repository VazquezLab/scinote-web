// SPDX-License-Identifier: MPL-2.0
// Spreadsheet preview in SciNote's file viewer: the cells of a CSV / TSV / TXT / XLSX attachment in a read-only AG Grid (sortable,
// filterable, resizable, text selectable). Core's webpack builds every add-on app/javascript/packs/*.js; this pack is loaded only when
// a spreadsheet is opened (_sheet_preview_script.html.erb). The data comes from /obt/files/:id/sheet_preview; every value is shown as
// text (AG Grid's default renderer uses textContent) and every label here is set with textContent. No CSS import: ag-grid.css and
// ag-theme-alpine.css are already global (packs/application.scss).
import { createGrid } from 'ag-grid-community';

const NUMBER = /^[-+]?(\d+([.,]\d*)?|[.,]\d+)([eE][-+]?\d+)?$/;
const asNumber = (v) => (typeof v === 'string' && NUMBER.test(v.trim()) ? Number(v.trim().replace(',', '.')) : null);
// numbers sort as numbers, text as text, numbers before text, blanks last
function compare(a, b) {
  const x = asNumber(a); const y = asNumber(b);
  if (x !== null && y !== null) return x - y;
  if (x !== null) return -1;
  if (y !== null) return 1;
  if (!a) return b ? 1 : 0;
  if (!b) return -1;
  return String(a).localeCompare(String(b), undefined, { numeric: true, sensitivity: 'base' });
}

// A first row is a header when it is all distinct text and, below it, some column holds mostly numbers (a column title over
// values). A sheet of label/value pairs ("Instrument | QuantStudio") has no such column, so its first row stays a row.
function guessHeader(rows) {
  if (rows.length < 2) return false;
  const first = rows[0].map((v) => String(v ?? '').trim());
  if (!first.length || first.some((v) => !v || asNumber(v) !== null) || new Set(first).size !== first.length) return false;
  const below = rows.slice(1, 51);
  return first.some((_, col) => {
    const values = below.map((r) => String(r[col] ?? '').trim()).filter(Boolean);
    return values.length > 0 && values.filter((v) => asNumber(v) !== null).length / values.length > 0.5;
  });
}

const letters = (i) => { let s = ''; let n = i + 1; while (n > 0) { const r = (n - 1) % 26; s = String.fromCharCode(65 + r) + s; n = Math.floor((n - 1) / 26); } return s; };
const el = (tag, text, cls) => { const e = document.createElement(tag); if (text != null) e.textContent = text; if (cls) e.className = cls; return e; };

function notice(data) {
  const t = data.truncated || {};
  const parts = [];
  if (t.rows) parts.push(`the first ${data.rows.length.toLocaleString()} rows`);
  if (t.columns) parts.push('the first 100 columns');
  if (t.cells) parts.push(`the first ${data.rows.length.toLocaleString()} rows (cell limit)`);
  return parts.length ? `Showing ${parts.join(' and ')}. Download the file to see all of it.` : '';
}

// mount(container, url) -> { destroy }. url: the sheet_preview address (without ?sheet).
function mount(container, url, first) {
  let grid = null;
  let request = 0;
  let current = first;
  let header = guessHeader(first.rows || []);
  const root = el('div', null, 'obt-sheet');
  const bar = el('div', null, 'obt-sheet__bar');
  const tabs = el('div', null, 'obt-sheet__tabs');
  tabs.setAttribute('role', 'tablist');
  const toggleLabel = el('label', null, 'obt-sheet__toggle');
  const toggle = el('input'); toggle.type = 'checkbox'; toggle.checked = header;
  toggleLabel.append(toggle, el('span', 'First row is a header'));
  const info = el('div', null, 'obt-sheet__info'); info.setAttribute('role', 'status');
  const gridBox = el('div', null, 'obt-sheet__grid ag-theme-alpine');
  bar.append(tabs, toggleLabel);
  root.append(bar, info, gridBox);
  container.replaceChildren(root);

  function render() {
    const data = current;
    const rows = data.rows || [];
    const width = Math.max(data.columns || 0, 1);
    const head = header && rows.length ? rows[0] : null;
    const body = head ? rows.slice(1) : rows;
    const columnDefs = [{ headerName: '#', field: 'n', width: 70, pinned: 'left', sortable: false, filter: false, suppressMovable: true, cellClass: 'obt-sheet__n' }];
    for (let i = 0; i < width; i += 1) {
      const name = head && head[i] ? head[i] : letters(i);
      // full text of a long cell on hover; columns are sized to their content (up to a limit) and can be dragged wider
      columnDefs.push({ headerName: name, headerTooltip: name, field: `c${i}`, comparator: compare, filter: 'agTextColumnFilter', minWidth: 80,
        maxWidth: 1200, tooltipValueGetter: (p) => (p.value && String(p.value).length > 20 ? String(p.value) : undefined) });
    }
    const rowData = body.map((r, k) => { const o = { n: k + (head ? 2 : 1) }; for (let i = 0; i < width; i += 1) o[`c${i}`] = r[i] ?? ''; return o; });
    if (grid) grid.destroy();
    gridBox.replaceChildren();
    grid = createGrid(gridBox, {
      columnDefs, rowData,
      defaultColDef: { sortable: true, resizable: true, filter: true, flex: 0, width: 140 },
      enableCellTextSelection: true, ensureDomOrder: true, suppressFieldDotNotation: true,
      autoSizeStrategy: { type: 'fitCellContents' },
      tooltipShowDelay: 400,
      overlayNoRowsTemplate: '<span>This sheet is empty.</span>'
    });
    info.textContent = notice(data);
  }

  function paintTabs() {
    tabs.replaceChildren();
    const names = current.sheets || [];
    if (names.length < 2) return;
    names.forEach((name, i) => {
      const b = el('button', name, `btn btn-light obt-sheet__tab${i === current.sheet ? ' obt-sheet__tab--on' : ''}`);
      b.type = 'button'; b.setAttribute('role', 'tab'); b.setAttribute('aria-selected', i === current.sheet ? 'true' : 'false');
      b.addEventListener('click', () => load(i));
      tabs.append(b);
    });
  }

  function load(sheet) {
    const mine = ++request;
    info.textContent = 'Loading…';
    fetch(`${url}?sheet=${sheet}`, { credentials: 'same-origin', headers: { Accept: 'application/json' } })
      .then((r) => r.json().then((j) => ({ ok: r.ok, j })))
      .then(({ ok, j }) => {
        if (mine !== request) return; // a newer choice won
        if (!ok) { info.textContent = j.error || 'Could not read this file as a table.'; return; }
        current = j; header = guessHeader(j.rows || []); toggle.checked = header; paintTabs(); render();
      })
      .catch(() => { if (mine === request) info.textContent = 'Could not load the table. Try again.'; });
  }

  toggle.addEventListener('change', () => { header = toggle.checked; render(); });
  paintTabs();
  render();
  return { destroy() { request += 1; if (grid) grid.destroy(); grid = null; } };
}

window.obtSheetPreview = { mount };
document.dispatchEvent(new Event('obt:sheet-preview-ready'));
