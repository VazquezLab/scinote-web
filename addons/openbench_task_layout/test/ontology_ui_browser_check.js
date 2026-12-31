// SPDX-License-Identifier: MPL-2.0
// Ontology-backed tissue / cell-type values, UI side (plan .trial/plans/ontology-menus/plan-v4.md). Playwright MCP: browser_run_code_unsafe
// with this file as `filename`, after .trial/bin/guards-browser.sh start addons/openbench_task_layout/test/ontology_ui_browser_fixtures.rb.
// The backend contracts are STUBBED with page routes so the UI can be checked on its own: option CURIEs in the column payload and in the
// item card, GET /obt/ontology/children and /search, POST add_option, and import preview warnings.
// Cases: search by ID and by synonym; "Browse ontology" lazy levels with relation labels; adding a term from browse (POST carries the
// CURIE, the new value is saved); checklist grouped menu saves several values and adds a term from browse; hover shows the CURIE as a PURL
// link (and "lab term"); item card shows the links; Manage columns sends option ids (rename keeps the id); import preview shows warnings
// and needs the confirmation; a plain list keeps the usual dropdown (control); negative control (no ontology -> no browse, no hover).
// Returns { failures, info }.
async (page) => {
  const BASE = 'http://127.0.0.1:3110';
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-ontology-ui.json';
  const failures = []; const info = {}; const errors = [];
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail !== '' ? `: ${String(JSON.stringify(detail)).slice(0, 300)}` : ''}`); };
  const step = async (name, fn) => { try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n').slice(0, 2).join(' ')}`); } };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1500, height: 900 } });
  const CURIES = { heart: 'UBERON:0000948', lung: 'UBERON:0002048', trachea: 'UBERON:0003126', kidney: 'UBERON:0002113',
                   fibroblast: 'CL:0000057', 'epithelial cell': 'CL:0000066' }; // tumor, fibroblast-like = lab terms
  const added = new Set(); // options "added" through the stubbed add_option (hidden from the payload until then)
  const posts = []; const columnPatches = [];
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    const p = await ctx.newPage(); p.on('pageerror', (e) => errors.push(e.message));
    await p.goto(`${BASE}/users/sign_in`); const d = await p.evaluate(async () => (await fetch('/__data')).json());
    const HIDDEN = { [d.tissue]: 'trachea', [d.cell]: 'epithelial cell' }; // not an option yet, as far as the UI knows
    const labelOf = (colId) => (colId === String(d.tissue) ? 'tissue' : 'cell');
    const optionId = (colId, label) => (String(colId) === String(d.tissue) ? d.tissue_items : d.cell_items)[label];

    // ---- stubs for the backend contracts ----
    await ctx.route('**/repository_columns/index_new**', async (route) => {
      const res = await route.fetch(); const json = await res.json();
      (json.data || []).forEach((col) => {
        const id = String(col.id);
        if (id !== String(d.tissue) && id !== String(d.cell)) return;
        col.attributes.column_items = (col.attributes.column_items || [])
          .filter((it) => it.label !== HIDDEN[id] || added.has(`${id}:${it.label}`))
          .map((it) => ({ ...it, curie: CURIES[it.label] || null }));
        col.attributes.add_option_path = `/repositories/${d.repo}/repository_columns/${id === String(d.tissue) ? 'list' : 'checklist'}_columns/${id}/options`;
      });
      await route.fulfill({ response: res, json });
    });
    await ctx.route(/\/repositories\/\d+\/repository_rows\/\d+(\?.*)?$/, async (route) => {
      if (route.request().resourceType() !== 'xhr' && route.request().resourceType() !== 'fetch') return route.continue();
      const res = await route.fetch(); let json;
      try { json = await res.json(); } catch (e) { return route.fulfill({ response: res }); }
      (json.custom_columns || []).forEach((col) => {
        const id = String(col.id);
        if (!col.list_settings || (id !== String(d.tissue) && id !== String(d.cell))) return;
        col.list_settings.items = (col.list_settings.items || [])
          .filter((it) => it[1] !== HIDDEN[id] || added.has(`${id}:${it[1]}`))
          .map((it) => [it[0], it[1], CURIES[it[1]] || null]);
      });
      await route.fulfill({ response: res, json });
    });
    await ctx.route('**/obt/ontology/children**', async (route) => {
      const u = new URL(route.request().url()); const node = u.searchParams.get('node'); const col = u.searchParams.get('column_id');
      const anatomy = col === String(d.tissue);
      let out;
      if (!node) out = anatomy ? [{ curie: 'UBERON:0001062', label: 'anatomical entity', relation: null, has_children: true }]
                               : [{ curie: 'CL:0000000', label: 'cell', relation: null, has_children: true }];
      else if (node === 'UBERON:0001062') out = [{ curie: 'UBERON:0000062', label: 'organ', relation: 'is_a', has_children: true }];
      else if (node === 'UBERON:0000062') out = [{ curie: 'UBERON:0003126', label: 'trachea', relation: 'part_of', has_children: false }];
      else if (node === 'CL:0000000') out = [{ curie: 'CL:0000066', label: 'epithelial cell', relation: 'is_a', has_children: false }];
      else out = [];
      await route.fulfill({ json: out });
    });
    await ctx.route('**/obt/ontology/search**', async (route) => {
      const q = (new URL(route.request().url()).searchParams.get('q') || '').toLowerCase();
      const out = q.includes('windpipe') ? [{ curie: 'UBERON:0003126', label: 'trachea', path: ['anatomical entity', 'organ'] }] : [];
      await route.fulfill({ json: out });
    });
    await ctx.route('**/repository_columns/*_columns/*/options', async (route) => {
      if (route.request().method() !== 'POST') return route.continue();
      const body = JSON.parse(route.request().postData() || '{}'); const col = route.request().url().match(/_columns\/(\d+)\/options/)[1];
      posts.push({ col, body });
      const label = HIDDEN[col]; added.add(`${col}:${label}`);
      await route.fulfill({ status: 201, json: { id: optionId(col, label), label, curie: body.curie, created: true } });
    });

    await p.fill('input[name="user[email]"]', d.email); await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    const open = async () => {
      await p.goto(`${BASE}/repositories/${d.repo}`, { waitUntil: 'load' });
      await p.locator(`.ag-header-cell[col-id="col_${d.tissue}"]`).waitFor({ timeout: 30000 }); await p.waitForTimeout(2500);
    };
    const rowIdx = async (name) => p.evaluate((n) => [...document.querySelectorAll('.ag-row[row-index]')].find((r) => r.innerText.includes(n))?.getAttribute('row-index'), name);
    const cell = (row, col) => p.locator(`.ag-row[row-index="${row}"] .ag-cell[col-id="col_${col}"]`);
    const flyout = () => p.locator('[data-obt-list-flyout]');
    let r1; let r2;
    const reload = async () => { await open(); r1 = await rowIdx('QA onto row 1'); r2 = await rowIdx('QA onto row 2'); };
    await reload();

    await step('search by ID and by synonym', async () => {
      await cell(r1, d.tissue).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      await p.keyboard.type('uberon 948'); await p.waitForTimeout(600);
      const hits = await flyout().locator('[data-obt-list-option]').allInnerTexts();
      check('typing an ID (any spelling) finds the option by its CURIE', hits.length === 1 && hits[0].includes('heart') && hits[0].includes('UBERON:0000948'), hits);
      await p.keyboard.press('Control+A'); await p.keyboard.type('windpipe'); await p.waitForTimeout(800);
      const terms = await flyout().locator('[data-obt-list-term]').allInnerTexts();
      check('a synonym finds the ontology term (with its path and ID)', terms.length === 1 && /trachea/.test(terms[0]) && /anatomical entity › organ/.test(terms[0]) && /UBERON:0003126/.test(terms[0]), terms);
      await p.keyboard.press('Escape'); await p.waitForTimeout(200);
    });

    await step('browse ontology and add a term', async () => {
      await cell(r1, d.tissue).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      const groups = await flyout().locator('[data-obt-list-group]').allInnerTexts();
      check('curated groups first', groups.map((g) => g.split('\n')[0].trim()).slice(0, 2).join('|') === 'Cardiovascular|Respiratory', groups);
      check('a "Browse ontology" branch after the groups', await flyout().locator('[data-obt-list-browse]').count() === 1);
      check('nothing loaded before expanding', await flyout().locator('[data-obt-list-node]').count() === 0);
      await flyout().locator('[data-obt-list-browse]').click(); await p.waitForTimeout(600);
      check('expanding loads the roots (one level)', (await flyout().locator('[data-obt-list-node]').allInnerTexts()).join('|').includes('anatomical entity') &&
            await flyout().locator('[data-obt-list-node]').count() === 1);
      await flyout().locator('[data-obt-list-node][data-curie="UBERON:0001062"] [data-obt-list-node-toggle]').click(); await p.waitForTimeout(600);
      const organ = flyout().locator('[data-obt-list-node][data-curie="UBERON:0000062"]');
      check('the next level appears, with its relation ("is a")', await organ.count() === 1 && /is a/.test(await organ.innerText()), await organ.innerText().catch(() => ''));
      await organ.locator('[data-obt-list-node-toggle]').click(); await p.waitForTimeout(600);
      const trachea = flyout().locator('[data-obt-list-node][data-curie="UBERON:0003126"]');
      check('anatomy shows part_of children ("part of")', await trachea.count() === 1 && /part of/.test(await trachea.innerText()));
      await trachea.locator('[data-obt-list-node-label]').click(); await p.waitForTimeout(2500);
      check('picking a term that is not an option posts its CURIE', posts.some((x) => x.col === String(d.tissue) && x.body.curie === 'UBERON:0003126'), posts);
      check('the menu closed and the cell shows the term', await flyout().count() === 0 && (await cell(r1, d.tissue).innerText()).includes('trachea'), await cell(r1, d.tissue).innerText());
      await reload();
      check('saved (after a reload)', (await cell(r1, d.tissue).innerText()).includes('trachea'), await cell(r1, d.tissue).innerText());
    });

    await step('checklist: grouped menu with checkboxes, several values, add from browse', async () => {
      const field = cell(r1, d.cell).locator('[data-obt-list="tree"][data-obt-multiple="true"] [role="combobox"]');
      check('the multi-select column uses the grouped menu', await field.count() === 1);
      await field.click(); await p.waitForTimeout(400);
      await flyout().locator('[data-obt-list-group]', { hasText: 'Common in the lab' }).click(); await p.waitForTimeout(300);
      check('options carry checkboxes', await flyout().locator('[data-obt-list-option] input[type="checkbox"]').count() >= 2);
      await flyout().locator('[data-obt-list-option]', { hasText: /^fibroblast$/ }).first().click(); await p.waitForTimeout(1500);
      await flyout().locator('[data-obt-list-option]', { hasText: 'fibroblast-like' }).click(); await p.waitForTimeout(1500);
      check('the menu stays open while choosing several', await flyout().count() === 1);
      check('… with both ticked', await flyout().locator('[data-obt-list-option][aria-selected="true"]').count() === 2);
      await flyout().locator('[data-obt-list-browse]').click(); await p.waitForTimeout(600);
      await flyout().locator('[data-obt-list-node][data-curie="CL:0000000"] [data-obt-list-node-toggle]').click(); await p.waitForTimeout(600);
      await flyout().locator('[data-obt-list-node][data-curie="CL:0000066"] [data-obt-list-node-label]').click(); await p.waitForTimeout(2500);
      check('a cell-type term from browse is posted with its CURIE (checklist endpoint)', posts.some((x) => x.col === String(d.cell) && x.body.curie === 'CL:0000066'), posts);
      const shown = await cell(r1, d.cell).innerText();
      check('three values shown', /fibroblast/.test(shown) && /fibroblast-like/.test(shown) && /epithelial cell/.test(shown), shown);
      await p.keyboard.press('Escape'); await p.waitForTimeout(300);
      await reload();
      const after = await cell(r1, d.cell).innerText();
      check('saved as several values (after a reload)', /fibroblast-like/.test(after) && /epithelial cell/.test(after), after);
    });

    await step('checklist: ticks alone are saved when the menu closes', async () => {
      await cell(r2, d.cell).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      await flyout().locator('[data-obt-list-group]', { hasText: 'Common in the lab' }).click(); await p.waitForTimeout(300);
      const box = flyout().locator('[data-obt-list-option]', { hasText: /^fibroblast$/ }).first().locator('.sci-checkbox-container');
      check('the checkbox is visible', await box.isVisible());
      await flyout().locator('[data-obt-list-option]', { hasText: /^fibroblast$/ }).first().click(); await p.waitForTimeout(300);
      await flyout().locator('[data-obt-list-option]', { hasText: 'fibroblast-like' }).click(); await p.waitForTimeout(300);
      await p.keyboard.press('Escape'); await p.waitForTimeout(2000);
      check('Escape closes the menu after clicking options', await flyout().count() === 0);
      await reload();
      const after = await cell(r2, d.cell).innerText();
      check('two ticked values saved on close (after a reload)', /fibroblast/.test(after) && /2|fibroblast-like/.test(after), after);
    });

    await step('hover shows the CURIE as a PURL link', async () => {
      await cell(r1, d.tissue).hover(); await p.waitForTimeout(900);
      const link = p.locator('[data-obt-curie-popover] [data-obt-curie-link]').first();
      check('hovering a tissue value shows its ID linked to the OBO PURL', await link.count() === 1 && (await link.getAttribute('href')) === 'http://purl.obolibrary.org/obo/UBERON_0003126' &&
            (await link.getAttribute('target')) === '_blank', await link.getAttribute('href').catch(() => null));
      await p.mouse.move(5, 5); await p.waitForTimeout(500);
      await cell(r1, d.cell).hover(); await p.waitForTimeout(900);
      const pop = p.locator('[data-obt-curie-popover]');
      const links = await pop.locator('[data-obt-curie-link]').allInnerTexts();
      check('a checklist value lists each term with its ID', links.includes('CL:0000057') && links.includes('CL:0000066'), links);
      check('a lab term says so (no link)', await pop.locator('[data-obt-lab-term]').count() === 1);
      await p.mouse.move(5, 5); await p.waitForTimeout(400);
      await cell(r1, d.plain).hover(); await p.waitForTimeout(900);
      check('negative control: a column without an ontology shows no ID popover', await p.locator('[data-obt-curie-popover]').count() === 0);
    });

    await step('plain list keeps the usual dropdown (control)', async () => {
      check('no grouped / ontology menu on a plain list', await cell(r1, d.plain).locator('[data-obt-list]').count() === 0);
    });

    await step('item card shows the IDs as links', async () => {
      await p.goto(`${BASE}/repositories/${d.repo}?landing_page=true&row_id=${d.rows[0]}`, { waitUntil: 'load' }); await p.waitForTimeout(5000);
      const side = p.locator('#repository-item-sidebar-wrapper');
      const links = await side.locator('[data-obt-card-curie] [data-obt-curie-link]').evaluateAll((els) => els.map((e) => [e.textContent.trim(), e.getAttribute('href')]));
      info.cardLinks = links;
      check('tissue ID link on the card', links.some(([t, h]) => t === 'UBERON:0003126' && h === 'http://purl.obolibrary.org/obo/UBERON_0003126'), links);
      check('cell-type ID links on the card', links.some(([t]) => t === 'CL:0000066') && links.some(([t]) => t === 'CL:0000057'), links);
      check('lab term marked on the card', await side.locator('[data-obt-card-curie] [data-obt-lab-term]').count() >= 1);
      check('the card uses the grouped multi-select editor', await side.locator('[data-obt-list="tree"][data-obt-multiple="true"]').count() === 1);
      await side.locator('[data-obt-card-curie]').first().scrollIntoViewIfNeeded(); await p.waitForTimeout(500);
      await p.screenshot({ path: '/home/mvazquez/projects/scinote/.playwright-mcp/ontology-ui-card.png' });
    });

    await step('Manage columns sends option ids (a rename keeps the option)', async () => {
      await ctx.route('**/repository_columns/list_columns/*', async (route) => {
        if (['PUT', 'PATCH'].includes(route.request().method())) { columnPatches.push(JSON.parse(route.request().postData() || '{}')); return route.fulfill({ status: 200, json: {} }); }
        return route.continue();
      });
      await open();
      await p.locator('[data-e2e="e2e-BT-topToolbar-manageColumns"]').click(); await p.waitForTimeout(1200);
      await p.locator(`[data-e2e="e2e-TX-manageColumnsModal-col_${d.tissue}-columnName"]`).hover();
      await p.locator(`[data-e2e="e2e-BT-manageColumnsModal-col_${d.tissue}-edit"]`).click({ force: true }); await p.waitForTimeout(800);
      const ta = p.locator('[data-e2e="e2e-IF-invItems-manageColumns-items"]');
      const text = await ta.inputValue();
      await ta.fill(text.replace(/^kidney$/m, 'kidney renamed'));
      await p.locator('[data-e2e="e2e-BT-invItems-manageColumns-save"]').click(); await p.waitForTimeout(2000);
      const body = columnPatches[0] || {};
      const attrs = (body.repository_column || body).repository_list_items_attributes || [];
      info.patchItems = attrs;
      check('the renamed option is sent with its id', attrs.some((a) => a.data === 'kidney renamed' && Number(a.id) === Number(d.tissue_items.kidney)), attrs);
      check('unchanged options are sent with their ids', attrs.some((a) => a.data === 'heart' && Number(a.id) === Number(d.tissue_items.heart)), attrs);
      await p.keyboard.press('Escape');
    });

    await step('import preview: warnings and confirmation', async () => {
      await ctx.route('**/import_records**', async (route) => {
        const body = JSON.parse(route.request().postData() || '{}');
        if (!body.preview) return route.fulfill({ status: 200, json: { message: 'stubbed' } });
        const res = await route.fetch(); const json = await res.json();
        const rows = json?.changes?.data || [];
        if (rows[0]) rows[0].attributes.warnings = ["matched by similarity: 'lungg' -> lung (UBERON:0002048)"];
        await route.fulfill({ response: res, json });
      });
      await open();
      await p.getByText('Import items', { exact: false }).first().click(); await p.waitForTimeout(1500);
      await p.locator('.modal:visible input[type="file"]').first().setInputFiles({ name: 'onto.csv', mimeType: 'text/csv', buffer: Buffer.from('Name,Tissue\nQA onto import,lungg\n') });
      await p.waitForTimeout(3000);
      const next = p.locator('.modal:visible .btn-primary').last();
      if (await next.isDisabled()) {
        const auto = p.locator('.modal:visible input.sci-checkbox').first();
        if (await auto.count()) { await auto.check(); await p.waitForTimeout(800); }
      }
      await next.click(); await p.waitForTimeout(4000);
      const modal = p.locator('.modal:visible').last();
      check('the preview counts rows with warnings', await modal.locator('[data-obt-import-warnings-count]').count() === 1);
      check('the warning is shown in amber on the row', (await modal.locator('[data-obt-import-warning]').allInnerTexts()).some((t) => /matched by similarity/.test(t)));
      const btn = modal.locator('[data-obt-import-button]');
      check('the confirmation checkbox is visible', await modal.locator('[data-obt-import-confirm] .sci-checkbox-container').isVisible());
      check('import is disabled until the warnings are confirmed', await btn.isDisabled());
      await modal.locator('[data-obt-import-confirm-box]').check({ force: true }); await p.waitForTimeout(300);
      check('… and enabled after ticking "I checked"', !(await btn.isDisabled()));
      await p.screenshot({ path: '/home/mvazquez/projects/scinote/.playwright-mcp/ontology-ui-preview.png' });
      await p.keyboard.press('Escape');
    });

    await step('screenshot of the browse branch', async () => {
      await reload();
      await cell(r2, d.tissue).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      await flyout().locator('[data-obt-list-browse]').click(); await p.waitForTimeout(600);
      await flyout().locator('[data-obt-list-node][data-curie="UBERON:0001062"] [data-obt-list-node-toggle]').click(); await p.waitForTimeout(600);
      await flyout().locator('[data-obt-list-node][data-curie="UBERON:0000062"] [data-obt-list-node-toggle]').click(); await p.waitForTimeout(600);
      const fb = await flyout().boundingBox();
      check('the menu opens towards the left near the right edge (stays on screen)', fb && fb.x + fb.width <= 1500, fb);
      check('labels are not broken mid-word', (await flyout().locator('[data-obt-list-node][data-curie="UBERON:0003126"] [data-obt-list-node-label]').boundingBox()).height < 30);
      await p.screenshot({ path: '/home/mvazquez/projects/scinote/.playwright-mcp/ontology-ui-browse.png' });
      await p.keyboard.press('Escape');
    });
  } catch (e) { failures.push(`exception: ${e.message.split('\n')[0]}`); } finally { await ctx.close().catch(() => {}); }
  if (errors.length) { info.pageErrors = errors.slice(0, 5); failures.push(`page errors: ${errors.slice(0, 2).join(' | ')}`); }
  return { failures, info };
}
