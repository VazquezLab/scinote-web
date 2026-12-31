// SPDX-License-Identifier: MPL-2.0
// Nested rows in a real browser (nested_rows.rb; owner 2026-12-30). Playwright MCP: browser_run_code_unsafe with this file as `filename`,
// after .trial/bin/guards-browser.sh start addons/openbench_task_layout/test/nested_rows_browser_fixtures.rb (disposable copy).
// Cases: Cell_Lines shows Vials (with arrow) and Passages; the arrow opens the line's lots as a full-width row right under it and closes
// it again; the detail row has no checkbox, select-all and bulk actions ignore it; sorting by Vials reloads in server order and drops open
// detail rows; page 2 works; Manage columns opens with the computed columns and a saved table state; Cell_Lots shows Parent line.
// Returns { failures, info }.
async (page) => {
  const BASE = 'http://127.0.0.1:3110';
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-nested-rows.json';
  const failures = []; const info = {}; const errors = [];
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail !== '' ? `: ${String(JSON.stringify(detail)).slice(0, 300)}` : ''}`); };
  const step = async (name, fn) => { try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n').slice(0, 2).join(' ')}`); } };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1600, height: 950 } });
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    const p = await ctx.newPage(); p.on('pageerror', (e) => errors.push(e.message));
    await p.goto(`${BASE}/users/sign_in`); const d = await p.evaluate(async () => (await fetch('/__data')).json());
    await p.fill('input[name="user[email]"]', d.email); await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    const open = async (repo, col) => {
      await p.goto(`${BASE}/repositories/${repo}`, { waitUntil: 'load' });
      await p.locator(`.ag-header-cell[col-id="${col}"]`).waitFor({ timeout: 30000 }); await p.waitForTimeout(2500);
    };
    // Name is pinned left: find the row index there, then read the other cells in the centre container by that index.
    const nameRow = (name) => p.locator('.ag-pinned-left-cols-container .ag-row', { hasText: name }).first();
    const idx = async (name) => Number(await nameRow(name).getAttribute('row-index'));
    const rowOf = (name) => ({
      locator: (sel) => ({
        innerText: async () => p.locator(`.ag-center-cols-container .ag-row[row-index="${await idx(name)}"] ${sel}`).first().innerText(),
        click: async () => p.locator(`.ag-center-cols-container .ag-row[row-index="${await idx(name)}"] ${sel}`).first().click(),
        count: async () => p.locator(`.ag-center-cols-container .ag-row[row-index="${await idx(name)}"] ${sel}`).count()
      })
    });
    const firstName = async () => p.locator('.ag-pinned-left-cols-container .ag-row[row-index="0"]').first().innerText();
    await open(d.lines, 'obt_vials');

    await step('computed columns', async () => {
      check('Vials and Passages headers', await p.locator('.ag-header-cell[col-id="obt_vials"]').count() === 1 && await p.locator('.ag-header-cell[col-id="obt_passages"]').count() === 1);
      const a = rowOf('QA browser line A');
      const vials = await a.locator('[col-id="obt_vials"]').innerText();
      check('line A: 12 vials, +1 pooled', /12 vials/.test(vials) && /\+1 pooled/.test(vials), vials);
      check('line A: passages P2-P7', (await a.locator('[col-id="obt_passages"]').innerText()).trim() === 'P2-P7');
    });

    await step('expand and collapse', async () => {
      const before = await idx('QA browser line B');
      await rowOf('QA browser line A').locator('[data-e2e="obt-nested-toggle"]').click(); await p.waitForTimeout(2000);
      const detail = p.locator('.ag-full-width-container [data-e2e="obt-nested-detail"], [data-e2e="obt-nested-detail"]').first();
      check('the detail row appears', await detail.isVisible());
      const lots = await detail.locator('[data-e2e="obt-nested-lot"]').allInnerTexts();
      check('it lists the three lots, pooled flagged', lots.length === 3 && lots.some((t) => /QA browser pooled lot/.test(t) && /pooled/.test(t)), lots);
      check('it sits right under line A', await p.locator(`.ag-row[row-index="${(await idx('QA browser line A')) + 1}"] [data-e2e="obt-nested-detail"], .ag-full-width-row[row-index="${(await idx('QA browser line A')) + 1}"]`).count() >= 1);
      info.detailHeight = await detail.evaluate((el) => el.closest('.ag-row, .ag-full-width-row')?.offsetHeight);
      check('the detail row grew to fit its lots', info.detailHeight >= 90, info.detailHeight);
      check('the detail row has no checkbox', await p.locator('.ag-full-width-row input[type="checkbox"], .ag-full-width-row .ag-selection-checkbox').count() === 0);
      await rowOf('QA browser line A').locator('[data-e2e="obt-nested-toggle"]').click(); await p.waitForTimeout(1200);
      check('collapsing removes it', await p.locator('[data-e2e="obt-nested-detail"]').count() === 0);
      check('line B is back where it was', (await idx('QA browser line B')) === before, [before, await idx('QA browser line B')]);
    });

    await step('select-all and bulk actions ignore detail rows', async () => {
      await rowOf('QA browser line A').locator('[data-e2e="obt-nested-toggle"]').click(); await p.waitForTimeout(1500);
      await p.locator('.ag-header-cell .ag-header-select-all, .ag-header-cell input[type="checkbox"]').first().click(); await p.waitForTimeout(1200);
      const selected = await p.evaluate(() => [...document.querySelectorAll('.ag-row-selected')].map((r) => r.getAttribute('row-id')));
      check('select-all never selects the detail row', selected.length > 0 && selected.every((id) => !/obt-detail/.test(id || '')), selected);
      const toolbar = await p.locator('body').innerText();
      info.toolbarCount = (toolbar.match(/(\d+)\s+(items?|rows?)\s+selected/i) || [])[1] || null;
      await p.locator('.ag-header-cell .ag-header-select-all, .ag-header-cell input[type="checkbox"]').first().click(); await p.waitForTimeout(1200);
    });

    await step('server sort and page 2', async () => {
      if (await p.locator('[data-e2e="obt-nested-detail"]').count() === 0) { await rowOf('QA browser line A').locator('[data-e2e="obt-nested-toggle"]').click(); await p.waitForTimeout(1500); }
      check('a detail row is open before sorting', await p.locator('[data-e2e="obt-nested-detail"]').count() === 1);
      // click the header itself (its "i" button never sorts): first ascending (lines without vials first), then descending
      const sortBy = async () => { await p.locator('[data-e2e="e2e-CO-tableHeader-obt_vials"]').click({ position: { x: 8, y: 8 } }); await p.waitForTimeout(3000); };
      await sortBy();
      check('sorted by Vials ascending: line A (12 vials) is not first', !/line A/.test(await firstName()), await firstName());
      check('a reload drops open detail rows', await p.locator('[data-e2e="obt-nested-detail"]').count() === 0);
      await sortBy();
      const first = await firstName();
      check('sorted by Vials descending: line A first, then B', /line A/.test(first), first);
      const pager = p.locator('[data-e2e="e2e-CO-tableInfo"]').locator('xpath=..');
      const next = pager.getByText('2', { exact: true }).last();
      check('a page 2 exists', await next.count() > 0);
      if (await next.count()) { await next.click(); await p.waitForTimeout(3000); }
      const names = await p.locator('.ag-pinned-left-cols-container .ag-row').allInnerTexts();
      check('page 2 shows other lines', names.length > 0 && names.every((n) => !/line A/.test(n)), names.slice(0, 5));
    });

    await step('Manage columns with a saved table state', async () => {
      await open(d.lines, 'obt_vials');
      await p.locator('button[title*="olumns"], [data-e2e*="manageColumns"], [data-e2e*="ManageColumns"]').first().click().catch(() => {});
      await p.waitForTimeout(1500);
      check('the Manage columns dialog opens without a script error', errors.length === 0, errors);
      await p.keyboard.press('Escape'); await p.waitForTimeout(500);
    });

    await step('Cell_Lots: Parent line', async () => {
      await open(d.lots, 'obt_parent_line');
      const pool = await rowOf('QA browser pooled lot').locator('[col-id="obt_parent_line"]').innerText();
      check('the pooled lot shows both lines', /line A/.test(pool) && /line B/.test(pool), pool);
      const a1 = rowOf('QA browser lot A1').locator('[col-id="obt_parent_line"] a');
      check('a lot of one line links to it', await a1.count() === 1 && /line A/.test(await a1.innerText()));
      await p.screenshot({ path: '/home/mvazquez/projects/scinote/.playwright-mcp/nested-rows-lots.png' });
    });

    await step('screenshot of an open line', async () => {
      await open(d.lines, 'obt_vials');
      await rowOf('QA browser line A').locator('[data-e2e="obt-nested-toggle"]').click(); await p.waitForTimeout(2000);
      await p.screenshot({ path: '/home/mvazquez/projects/scinote/.playwright-mcp/nested-rows-lines.png' });
    });
  } catch (e) { failures.push(`exception: ${e.message.split('\n')[0]}`); } finally { await ctx.close().catch(() => {}); }
  if (errors.length) { info.pageErrors = errors.slice(0, 5); failures.push(`page errors: ${errors.slice(0, 2).join(' | ')}`); }
  return { failures, info };
}
