// SPDX-License-Identifier: MPL-2.0
// Ontology-backed tissue / cell-type values: the UI against the REAL backend (no stubs; plan .trial/plans/ontology-menus/plan-v4.md).
// Playwright MCP: browser_run_code_unsafe with this file as `filename`, after
// .trial/bin/guards-browser.sh start addons/openbench_task_layout/test/ontology_ui_real_browser_fixtures.rb (synthetic ontology_mini.obo).
// Cases: search by ID and by synonym (server search, with path); browse lazy levels with relation labels down to a part_of child; adding
// that term from browse creates the option with its CURIE and saves the value; checklist grouped menu: several values + a term added from
// browse, and ticks alone saved on Escape; hover and card show the IDs as PURL links ("lab term" for the others); Manage columns rename
// keeps the option id; import: the "<column> ID" sheet column is shown as paired in the mapping step, a typo gives an amber warning that
// must be confirmed, and the import then runs; plain list unchanged (control); a column without an ontology shows no ID popover (negative).
// Writes screenshots ontology-ui-real-{browse,card,mapping,preview}.png under .playwright-mcp/. Returns { failures, info }.
async (page) => {
  const BASE = 'http://127.0.0.1:3110';
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-ontology-ui-real.json';
  const SHOTS = '/home/mvazquez/projects/scinote/.playwright-mcp';
  const failures = []; const info = {}; const errors = [];
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail !== '' ? `: ${String(JSON.stringify(detail)).slice(0, 300)}` : ''}`); };
  const step = async (name, fn) => { try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n').slice(0, 2).join(' ')}`); } };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1500, height: 900 } });
  const posts = [];
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    const p = await ctx.newPage(); p.on('pageerror', (e) => errors.push(e.message));
    p.on('request', (r) => { if (r.method() === 'POST' && /_columns\/\d+\/options/.test(r.url())) posts.push(JSON.parse(r.postData() || '{}')); });
    await p.goto(`${BASE}/users/sign_in`); const d = await p.evaluate(async () => (await fetch('/__data')).json());
    await p.fill('input[name="user[email]"]', d.email); await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    const open = async () => {
      await p.goto(`${BASE}/repositories/${d.repo}`, { waitUntil: 'load' });
      await p.locator(`.ag-header-cell[col-id="col_${d.tissue}"]`).waitFor({ timeout: 30000 }); await p.waitForTimeout(2500);
    };
    const rowIdx = async (name) => p.evaluate((n) => [...document.querySelectorAll('.ag-row[row-index]')].find((r) => r.innerText.includes(n))?.getAttribute('row-index'), name);
    const cell = (row, col) => p.locator(`.ag-row[row-index="${row}"] .ag-cell[col-id="col_${col}"]`);
    const flyout = () => p.locator('[data-obt-list-flyout]');
    const node = (curie) => flyout().locator(`[data-obt-list-node][data-curie="${curie}"]`);
    const expand = async (curie) => { await node(curie).locator('[data-obt-list-node-toggle]').click(); await p.waitForTimeout(800); };
    const listItems = async (col) => p.evaluate(async ([repo, c]) => (await (await fetch(`/repositories/${repo}/repository_columns/list_columns/${c}/items?all_options=1`)).json()), [d.repo, col]);
    let r1; let r2;
    const reload = async () => { await open(); r1 = await rowIdx('QA onto row 1'); r2 = await rowIdx('QA onto row 2'); };
    await reload();

    await step('search by ID and by synonym (server)', async () => {
      await cell(r1, d.tissue).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      await p.keyboard.type('uberon 948'); await p.waitForTimeout(800);
      const hits = await flyout().locator('[data-obt-list-option]').allInnerTexts();
      check('typing an ID (loose spelling) finds the option by its CURIE', hits.length === 1 && hits[0].includes('heart') && hits[0].includes('UBERON:0000948'), hits);
      await p.keyboard.press('Control+A'); await p.keyboard.type('flight membrane'); await p.waitForTimeout(1200);
      const terms = await flyout().locator('[data-obt-list-term]').allInnerTexts();
      info.synonymHits = terms;
      check('a synonym finds the ontology term, with its path and ID', terms.some((t) => /patagium/.test(t) && /UBERON:0010856/.test(t) && /anatomical/.test(t)), terms);
      await p.keyboard.press('Escape'); await p.waitForTimeout(200);
    });

    await step('browse ontology and add a term', async () => {
      await cell(r1, d.tissue).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      const groups = await flyout().locator('[data-obt-list-group]').allInnerTexts();
      check('curated groups first', groups.map((g) => g.split('\n')[0].trim()).slice(0, 2).join('|') === 'Cardiovascular|Respiratory', groups);
      check('nothing loaded before expanding "Browse ontology"', await flyout().locator('[data-obt-list-node]').count() === 0);
      await flyout().locator('[data-obt-list-browse]').click(); await p.waitForTimeout(800);
      check('expanding loads the root only', (await flyout().locator('[data-obt-list-node]').count()) === 1 && await node('UBERON:0001062').count() === 1);
      await expand('UBERON:0001062');
      check('next level: anatomical structure, "is a"', /is a/.test(await node('UBERON:0000061').innerText()));
      await expand('UBERON:0000061');
      check('next level: patagium', await node('UBERON:0010856').count() === 1);
      await expand('UBERON:0010856');
      // plagiopatagium sits twice in the expanded tree: "is a" anatomical structure and "part of" patagium
      check('a term with two parents shows under both', await node('UBERON:0010867').count() === 2);
      const plagio = node('UBERON:0010867').filter({ has: p.locator('[data-obt-list-relation]', { hasText: 'part of' }) });
      check('a part_of child is labelled "part of"', await plagio.count() === 1, await node('UBERON:0010867').allInnerTexts());
      await plagio.locator('[data-obt-list-node-label]').click(); await p.waitForTimeout(3000);
      check('the POST carries the CURIE', posts.some((x) => x.curie === 'UBERON:0010867'), posts);
      check('the cell shows the new term', (await cell(r1, d.tissue).innerText()).includes('plagiopatagium'), await cell(r1, d.tissue).innerText());
      await reload();
      check('saved (after a reload)', (await cell(r1, d.tissue).innerText()).includes('plagiopatagium'), await cell(r1, d.tissue).innerText());
      check('the new option exists once', (await listItems(d.tissue)).filter((o) => o.label === 'plagiopatagium').length === 1);
    });

    await step('checklist: several values and a term added from browse', async () => {
      const field = cell(r1, d.cell).locator('[data-obt-list="tree"][data-obt-multiple="true"] [role="combobox"]');
      check('the multi-select column uses the grouped menu', await field.count() === 1);
      await field.click(); await p.waitForTimeout(400);
      await flyout().locator('[data-obt-list-group]', { hasText: 'Common in the lab' }).click(); await p.waitForTimeout(300);
      await flyout().locator('[data-obt-list-option]', { hasText: /^fibroblast$/ }).first().click(); await p.waitForTimeout(300);
      await flyout().locator('[data-obt-list-option]', { hasText: 'fibroblast-like' }).click(); await p.waitForTimeout(300);
      check('both ticked, menu still open', await flyout().locator('[data-obt-list-option][aria-selected="true"]').count() === 2);
      await flyout().locator('[data-obt-list-browse]').click(); await p.waitForTimeout(800);
      await expand('CL:0000000');
      await node('CL:0000066').locator('[data-obt-list-node-label]').click(); await p.waitForTimeout(3000);
      check('the cell-type term is posted with its CURIE', posts.some((x) => x.curie === 'CL:0000066'), posts);
      await p.keyboard.press('Escape'); await p.waitForTimeout(500);
      await reload();
      const after = await cell(r1, d.cell).innerText();
      check('three values saved (after a reload)', /fibroblast-like/.test(after) && /epithelial cell/.test(after), after);
    });

    await step('checklist: ticks alone saved on Escape', async () => {
      await cell(r2, d.cell).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      await flyout().locator('[data-obt-list-group]', { hasText: 'Common in the lab' }).click(); await p.waitForTimeout(300);
      await flyout().locator('[data-obt-list-option]', { hasText: /^fibroblast$/ }).first().click(); await p.waitForTimeout(300);
      await flyout().locator('[data-obt-list-option]', { hasText: 'fibroblast-like' }).click(); await p.waitForTimeout(300);
      await p.keyboard.press('Escape'); await p.waitForTimeout(2000);
      check('Escape closes the menu', await flyout().count() === 0);
      await reload();
      const after = await cell(r2, d.cell).innerText();
      check('two values saved', /fibroblast/.test(after) && /2|fibroblast-like/.test(after), after);
    });

    await step('hover shows IDs as PURL links', async () => {
      await cell(r1, d.tissue).hover(); await p.waitForTimeout(900);
      const link = p.locator('[data-obt-curie-popover] [data-obt-curie-link]').first();
      check('tissue value: PURL link', (await link.getAttribute('href').catch(() => null)) === 'http://purl.obolibrary.org/obo/UBERON_0010867');
      await p.mouse.move(5, 5); await p.waitForTimeout(500);
      await cell(r1, d.cell).hover(); await p.waitForTimeout(900);
      const pop = p.locator('[data-obt-curie-popover]');
      const links = await pop.locator('[data-obt-curie-link]').allInnerTexts();
      check('checklist value: each term with its ID', links.includes('CL:0000057') && links.includes('CL:0000066'), links);
      check('a lab term says so', await pop.locator('[data-obt-lab-term]').count() === 1);
      await p.mouse.move(5, 5); await p.waitForTimeout(400);
      await cell(r1, d.plain).hover(); await p.waitForTimeout(900);
      check('negative: no popover on a column without an ontology', await p.locator('[data-obt-curie-popover]').count() === 0);
      check('control: plain list keeps the usual dropdown', await cell(r1, d.plain).locator('[data-obt-list]').count() === 0);
    });

    await step('item card shows the IDs', async () => {
      await p.goto(`${BASE}/repositories/${d.repo}?landing_page=true&row_id=${d.rows[0]}`, { waitUntil: 'load' }); await p.waitForTimeout(5000);
      const side = p.locator('#repository-item-sidebar-wrapper');
      const lines = await side.locator('[data-obt-card-curie]').allInnerTexts();
      info.cardLines = lines;
      const text = lines.join('\n');
      check('"label: ID" with a space', /plagiopatagium: UBERON:0010867/.test(text) && /epithelial cell: CL:0000066/.test(text), lines);
      check('lab term worded and muted', /fibroblast-like: lab term \(no ontology ID\)/.test(text), lines);
      const links = await side.locator('[data-obt-card-curie] [data-obt-curie-link]').evaluateAll((els) => els.map((e) => e.getAttribute('href')));
      check('IDs link to their PURLs', links.includes('http://purl.obolibrary.org/obo/UBERON_0010867') && links.includes('http://purl.obolibrary.org/obo/CL_0000057'), links);
      const fs = await side.locator('[data-obt-card-curie]').first().evaluate((el) => parseFloat(getComputedStyle(el).fontSize));
      check('the ID line is small (secondary)', fs <= 12.5, fs);
      await side.locator('[data-obt-card-curie]').first().scrollIntoViewIfNeeded(); await p.waitForTimeout(500);
      await p.screenshot({ path: `${SHOTS}/ontology-ui-real-card.png` });
    });

    await step('Manage columns: a rename keeps the option id', async () => {
      const before = (await listItems(d.tissue)).find((o) => o.label === 'kidney');
      await open();
      await p.locator('[data-e2e="e2e-BT-topToolbar-manageColumns"]').click(); await p.waitForTimeout(1200);
      await p.locator(`[data-e2e="e2e-TX-manageColumnsModal-col_${d.tissue}-columnName"]`).hover();
      await p.locator(`[data-e2e="e2e-BT-manageColumnsModal-col_${d.tissue}-edit"]`).click({ force: true }); await p.waitForTimeout(800);
      const ta = p.locator('[data-e2e="e2e-IF-invItems-manageColumns-items"]');
      await ta.fill((await ta.inputValue()).replace(/^kidney$/m, 'kidney renamed'));
      await p.locator('[data-e2e="e2e-BT-invItems-manageColumns-save"]').click(); await p.waitForTimeout(3000);
      const after = await listItems(d.tissue);
      const renamed = after.find((o) => o.label === 'kidney renamed');
      info.rename = { before, renamed };
      check('the renamed option keeps its id', before && renamed && Number(renamed.value) === Number(before.value), info.rename);
      check('the other options keep theirs', after.some((o) => o.label === 'heart' && Number(o.value) === Number(d.tissue_items.heart)), after);
      await p.keyboard.press('Escape');
    });

    await step('import: paired ID column, warnings, confirmation', async () => {
      await open();
      await p.getByText('Import items', { exact: false }).first().click(); await p.waitForTimeout(1500);
      const csv = `Name,${d.tissue_name},${d.tissue_name} ID\nQA onto import,plagiopatagum,\nQA onto import 2,heart,UBERON:0000948\n`;
      await p.locator('.modal:visible input[type="file"]').first().setInputFiles({ name: 'onto.csv', mimeType: 'text/csv', buffer: Buffer.from(csv) });
      await p.waitForTimeout(3000);
      const modal = () => p.locator('.modal:visible').last();
      const paired = modal().locator('[data-obt-import-paired]');
      check('the ID column is shown as paired with its column', await paired.count() === 1 && (await paired.innerText()).includes(`paired with ${d.tissue_name}`), await paired.allInnerTexts());
      const auto = modal().locator('input.sci-checkbox').first();
      if (await auto.count() && !(await auto.isChecked())) { await auto.check({ force: true }); await p.waitForTimeout(800); }
      await p.screenshot({ path: `${SHOTS}/ontology-ui-real-mapping.png` });
      await modal().locator('.btn-primary').last().click(); await p.waitForTimeout(5000);
      check('preview: rows with warnings counted', await modal().locator('[data-obt-import-warnings-count]').count() === 1);
      const warns = await modal().locator('[data-obt-import-warning]').allInnerTexts();
      info.warnings = warns;
      check('preview: the typo warning in amber', warns.some((t) => /similarity/.test(t)), warns);
      const btn = modal().locator('[data-obt-import-button]');
      check('import disabled until confirmed', await btn.isDisabled());
      await modal().locator('[data-obt-import-confirm-box]').check({ force: true }); await p.waitForTimeout(300);
      check('… enabled after "I checked"', !(await btn.isDisabled()));
      await p.screenshot({ path: `${SHOTS}/ontology-ui-real-preview.png` });
      await btn.click(); await p.waitForTimeout(5000);
      await reload();
      const ri = await rowIdx('QA onto import 2');
      check('the import ran (the rows exist, values resolved)', ri !== undefined && ri !== null && (await cell(ri, d.tissue).innerText()).includes('heart'));
    });

    await step('screenshot of the browse branch', async () => {
      await reload();
      await cell(r2, d.tissue).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      await flyout().locator('[data-obt-list-browse]').click(); await p.waitForTimeout(800);
      await expand('UBERON:0001062'); await expand('UBERON:0000061'); await expand('UBERON:0010856');
      await p.screenshot({ path: `${SHOTS}/ontology-ui-real-browse.png` });
      await p.keyboard.press('Escape');
    });
  } catch (e) { failures.push(`exception: ${e.message.split('\n')[0]}`); } finally { await ctx.close().catch(() => {}); }
  if (errors.length) { info.pageErrors = errors.slice(0, 5); failures.push(`page errors: ${errors.slice(0, 2).join(' | ')}`); }
  return { failures, info };
}
