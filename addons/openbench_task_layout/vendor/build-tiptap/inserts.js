// SPDX-License-Identifier: MPL-2.0
// Notes "Insert": attachment (file), sub-templates, lookup table (inventory snapshot) and saved search. The server side is
// inserts_controller.rb. Every insertion is an ordinary edit at the place the menu was opened.
import { openPanel } from './ui.js';
import { markdown, toMarkdown, formulaImport, dropImages } from './markdown.js';
import { splitTokens } from './tokens.js';

const el = (tag, props = {}, ...children) => { const n = Object.assign(document.createElement(tag), props); n.append(...children); return n; };
const button = (textContent, onclick, extra = '') => el('button', { type: 'button', className: `obt-panel__btn ${extra}`.trim(), textContent, onclick });
const field = (label, input) => el('label', { className: 'obt-panel__field' }, label, input);
const paragraph = (text, marks) => ({ type: 'paragraph', content: text ? [{ type: 'text', text, ...(marks ? { marks } : {}) }] : [] });

export function createInserts({ root, editor, csrf, signal, notice, owner, taskId }) {
  const base = root.dataset.insertsUrl;
  const call = async (path, { method = 'GET', body, json } = {}) => {
    const headers = { Accept: 'application/json', 'X-CSRF-Token': csrf };
    if (json) headers['Content-Type'] = 'application/json';
    const res = await fetch(`${base}${path}`, { method, credentials: 'same-origin', signal, headers, body: json ? JSON.stringify(json) : body });
    if (!res.ok) throw new Error((await res.json().catch(() => ({}))).error || `HTTP ${res.status}`);
    return res.status === 204 ? null : res.json();
  };
  const editable = () => !editor.isDestroyed && editor.isEditable;
  const failed = (what) => (e) => notice(`${what}: ${e.message}`);
  const panel = (anchor, label, build) => openPanel(owner, { anchor, label, build, onDone: () => editable() && editor.view.focus() });
  // place() -> the range to replace now, or null when it is gone
  const insert = (place, content) => {
    const range = editable() && place();
    if (!range) { notice('The place for it changed meanwhile; nothing was inserted.'); return false; }
    return editor.chain().focus().insertContentAt(range, content).run();
  };

  // ---- attachment ----------------------------------------------------------------------------------------------------------------
  function attachment(place) {
    const input = el('input', { type: 'file' });
    input.addEventListener('change', async () => {
      const file = input.files?.[0];
      if (!file) return;
      const body = new FormData();
      body.append('file', file);
      notice('Uploading the file…');
      try {
        const { name, url } = await call('/attachment', { method: 'POST', body });
        if (insert(place, [{ type: 'text', text: `File: ${name}`, marks: [{ type: 'link', attrs: { href: url } }] }])) notice('The file was added under Results and linked here.');
      } catch (e) { notice(e.message === 'HTTP 403' ? 'You may not add results to this task, so no file was uploaded.' : `The file was not uploaded: ${e.message}`); }
    });
    input.click();
  }

  // ---- sub-templates -------------------------------------------------------------------------------------------------------------
  async function insertTemplate(anchor, place) {
    let templates;
    try { ({ templates } = await call('/templates')); } catch (e) { failed('Templates could not be loaded')(e); return; }
    if (!templates.length) { notice('No templates yet: select part of a note and use "Save selection as template".'); return; }
    panel(anchor, 'Insert template', (body, close) => {
      const list = templates.map((t) => {
        const row = el('div', { className: 'obt-insert-row' });
        row.append(button(t.name, () => {
          close('run');
          const { json, dropped } = dropImages(formulaImport(splitTokens(markdown().parse(t.markdown))), { tokens: true });
          if (insert(place, json.content || []) && dropped) notice('Images are not part of templates: marked [Image not imported].');
        }, 'obt-insert-pick'));
        if (t.mine) row.append(button('Delete', async () => {
          if (!window.confirm(`Delete the template "${t.name}" for the whole team?`)) return;
          try { await call(`/templates/${t.id}`, { method: 'DELETE' }); row.remove(); } catch (e) { failed('Not deleted')(e); }
        }));
        body.append(row);
        return row;
      });
      return list[0].querySelector('button');
    });
  }
  function saveTemplate(anchor) {
    const { selection } = editor.state;
    if (selection.empty) { notice('Select the part of the note to save as a template first.'); return; }
    // a selection inside one paragraph is a fragment of text: keep it as a paragraph
    const nodes = selection.content().content.toJSON() || [];
    const content = nodes.some((n) => n.type === 'text' || n.type === 'mention') ? [{ type: 'paragraph', content: nodes }] : nodes;
    const md = toMarkdown({ type: 'doc', content });
    panel(anchor, 'Save as template', (body, close) => {
      const name = el('input', { type: 'text', maxLength: 100 });
      const save = async () => {
        if (!name.value.trim()) return;
        try { await call('/templates', { method: 'POST', json: { name: name.value.trim(), markdown: md } }); close('run'); notice('Template saved for the team.'); } catch (e) { failed('Not saved')(e); }
      };
      name.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); save(); } });
      body.append(field('Name (shared with the team)', name), button('Save', save, 'obt-panel__btn--primary'));
      return name;
    });
  }

  // ---- inventory -----------------------------------------------------------------------------------------------------------------
  async function inventorySelect(onChange) {
    const { inventories } = await call('/inventories');
    const select = el('select', {}, el('option', { value: '', textContent: 'Choose an inventory…' }),
      ...inventories.map((i) => el('option', { value: i.id, textContent: i.name })));
    select.addEventListener('change', () => onChange(select.value, select.selectedOptions[0].textContent));
    return select;
  }
  const checks = (entries, checked) => entries.map(([value, label]) => {
    const box = el('input', { type: 'checkbox', value, checked });
    return [box, el('label', { className: 'obt-insert-check' }, box, ` ${label}`)];
  });

  async function lookup(anchor, place) {
    const confirmKey = `obt-lookup-confirmed:${taskId}`;
    const results = el('div', { className: 'obt-insert-list' });
    let current = null;
    let close;
    const show = async (repository, query = '') => {
      current = repository;
      results.replaceChildren();
      if (!repository) return;
      let data;
      try { data = await call(`/inventories/${repository}/items?q=${encodeURIComponent(query)}`); } catch (e) { failed('Items could not be loaded')(e); return; }
      if (current !== repository) return;
      const items = checks(data.items.map((i) => [i.id, `${i.name} (${i.code})`]), false);
      const columns = checks(data.columns.map((c) => [c.id, c.name]), false);
      const search = el('input', { type: 'search', value: query, placeholder: 'Name contains… (Enter)' });
      search.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); show(repository, search.value); } });
      const go = button('Insert snapshot', async () => {
        const chosen = items.filter(([b]) => b.checked).map(([b]) => b.value);
        if (!chosen.length) { notice('Choose at least one item.'); return; }
        let remembered = false;
        try { remembered = localStorage.getItem(confirmKey) === '1'; } catch { /* storage off */ }
        if (!remembered && !confirmSnapshot(confirmKey)) return;
        const params = new URLSearchParams();
        chosen.forEach((id) => params.append('item_ids[]', id));
        columns.filter(([b]) => b.checked).forEach(([b]) => params.append('column_ids[]', b.value));
        try {
          const snap = await call(`/inventories/${repository}/lookup?${params}`);
          close('run');
          const row = (cells, type) => ({ type: 'tableRow', content: cells.map((t) => ({ type, content: [paragraph(t)] })) });
          insert(place, [
            paragraph(`Values from inventory "${snap.inventory}", copied ${snap.date} by ${snap.by}`, [{ type: 'italic' }]),
            { type: 'table', content: [row(snap.header, 'tableHeader'), ...snap.rows.map((r) => row(r, 'tableCell'))] }
          ]);
        } catch (e) { failed('Nothing was inserted')(e); }
      }, 'obt-panel__btn--primary');
      results.append(search, el('div', { className: 'obt-insert-checks' }, ...items.map(([, l]) => l)),
        el('div', { textContent: 'Columns to copy' }), el('div', { className: 'obt-insert-checks' }, ...columns.map(([, l]) => l)), go);
    };
    let select;
    try { select = await inventorySelect((id) => show(id)); } catch (e) { failed('Inventories could not be loaded')(e); return; }
    panel(anchor, 'Lookup table', (body, done) => { close = done; body.classList.add('obt-panel--wide'); body.append(field('Inventory', select), results); return select; });
  }
  function confirmSnapshot(key) {
    const ok = window.confirm('The values are COPIED into this note: everyone who can read the note sees them, including people without access to that inventory. They do not update.\n\nInsert the copy?');
    if (ok && window.confirm('Do not ask again for this task? (Cancel: ask every time)')) { try { localStorage.setItem(key, '1'); } catch { /* storage off */ } }
    return ok;
  }

  async function savedSearch(anchor, place) {
    const results = el('div', { className: 'obt-insert-list' });
    let close;
    const show = async (repository, repositoryName) => {
      results.replaceChildren();
      if (!repository) return;
      let filters;
      try { ({ filters } = await call(`/inventories/${repository}/filters`)); } catch (e) { failed('Saved searches could not be loaded')(e); return; }
      if (!filters.length) { results.textContent = 'This inventory has no saved filters. Save one from the inventory’s filter menu.'; return; }
      results.append(...filters.map((f) => button(f.name, () => {
        close('run');
        insert(place, [{ type: 'text', text: `Search: ${f.name} (${repositoryName})`, marks: [{ type: 'link', attrs: { href: `/repositories/${repository}?obt_filter=${f.id}` } }] }]);
      }, 'obt-insert-pick')));
    };
    let select;
    try { select = await inventorySelect(show); } catch (e) { failed('Inventories could not be loaded')(e); return; }
    panel(anchor, 'Saved search', (body, done) => { close = done; body.append(field('Inventory', select), results); return select; });
  }

  return { attachment, insertTemplate, saveTemplate, lookup, savedSearch };
}
