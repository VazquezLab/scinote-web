// SPDX-License-Identifier: MPL-2.0
// Nested menus and open lists in a real browser (core change, owner 2026-12-30). Playwright MCP: browser_run_code_unsafe with this file as
// `filename`, after .trial/bin/guards-browser.sh start addons/openbench_task_layout/test/nested_lists_browser_fixtures.rb (disposable copy).
// Cases: grouped menu opens collapsed, groups in tree order, "Other" holds the option left out, expand by click and by keyboard, search
// shows group paths, choosing a leaf saves the plain value; open list: no full list on focus, <= 5 ranked suggestions, a typo still finds
// the species, Escape after typing adds nothing, an exact match in another case selects the existing option, a new species is added and
// suggested at once in the other row (no reload); item card uses the same editors; a plain list keeps the usual dropdown (control).
// Returns { failures, info }: `failures` must be empty.
async (page) => {
  const BASE = 'http://127.0.0.1:3110';
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-nested-lists.json';
  const failures = []; const info = {}; const errors = [];
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail !== '' ? `: ${String(JSON.stringify(detail)).slice(0, 300)}` : ''}`); };
  const step = async (name, fn) => { try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n').slice(0, 2).join(' ')}`); } };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1400, height: 900 } });
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    const p = await ctx.newPage(); p.on('pageerror', (e) => errors.push(e.message));
    await p.goto(`${BASE}/users/sign_in`); const d = await p.evaluate(async () => (await fetch('/__data')).json());
    await p.fill('input[name="user[email]"]', d.email); await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    const open = async () => {
      await p.goto(`${BASE}/repositories/${d.repo}`, { waitUntil: 'load' });
      await p.locator(`.ag-header-cell[col-id="col_${d.tissue}"]`).waitFor({ timeout: 30000 }); await p.waitForTimeout(2500);
    };
    const cell = (row, col) => p.locator(`.ag-row[row-index="${row}"] .ag-cell[col-id="col_${col}"]`);
    const flyout = () => p.locator('[data-obt-list-flyout]');
    const options = async (col) => p.evaluate(async ([repo, c]) => (await (await fetch(`/repositories/${repo}/repository_columns/list_columns/${c}/items?all_options=1`)).json()).map((o) => o.label), [d.repo, col]);
    const rowByName = async (name) => p.evaluate((n) => [...document.querySelectorAll('.ag-row[row-index]')].find((r) => r.innerText.includes(n))?.getAttribute('row-index'), name);
    let r1; let r2;
    const reload = async () => { await open(); r1 = await rowByName('QA nested row 1'); r2 = await rowByName('QA nested row 2'); };
    await reload();

    await step('grouped menu', async () => {
      await cell(r1, d.tissue).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(500);
      const groups = await flyout().locator('[data-obt-list-group]').allInnerTexts();
      info.groups = groups;
      check('opens with group headers only, in tree order, "Other" last', groups.map((g) => g.split('\n')[0].trim()).join('|') === 'Integument|Respiratory|Cardiovascular|Other', groups);
      check('no option shown before a group is expanded', await flyout().locator('[data-obt-list-option]').count() === 0);
      await flyout().locator('[data-obt-list-group]', { hasText: 'Other' }).click(); await p.waitForTimeout(200);
      check('"Other" holds the option left out of the tree', (await flyout().locator('[data-obt-list-option]').allInnerTexts()).map((t) => t.trim()).includes('kidney'));
      await flyout().locator('[data-obt-list-group]', { hasText: 'Other' }).click();
      check('after clicking a group the search box keeps the focus', await p.evaluate(() => document.activeElement?.hasAttribute('data-obt-list-search')));
      // keyboard from a fresh menu: focus starts on the first group; Right expands it, Left collapses it
      await p.keyboard.press('Escape'); await p.waitForTimeout(200);
      await cell(r1, d.tissue).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      await p.keyboard.press('ArrowRight'); await p.waitForTimeout(200);
      check('ArrowRight expands the focused group', (await flyout().locator('[data-obt-list-option]').allInnerTexts()).map((t) => t.trim()).join('|') === 'skin of body|plagiopatagium',
            await flyout().locator('[data-obt-list-option]').allInnerTexts());
      await p.keyboard.press('ArrowLeft'); await p.waitForTimeout(200);
      check('ArrowLeft collapses it', await flyout().locator('[data-obt-list-option]').count() === 0);
      await p.keyboard.type('trach'); await p.waitForTimeout(300);
      const hits = await flyout().locator('[data-obt-list-option]').allInnerTexts();
      check('search shows the hit with its group path', hits.length === 1 && hits[0].includes('Respiratory › Upper airway') && hits[0].includes('trachea'), hits);
      await p.keyboard.press('Enter'); await p.waitForTimeout(2500);
      check('the menu closes after choosing', await flyout().count() === 0);
      await reload();
      check('the plain value is saved', (await cell(r1, d.tissue).innerText()).includes('trachea'), await cell(r1, d.tissue).innerText());
      await cell(r1, d.tissue).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      check('reopened, the group holding the current value is expanded', (await flyout().locator('[data-obt-list-option]').allInnerTexts()).map((t) => t.trim()).includes('trachea'));
      await p.keyboard.press('Escape'); await p.waitForTimeout(200);
    });

    await step('open list (species)', async () => {
      await cell(r1, d.species).locator('[data-obt-list="open"] [data-obt-list-value]').click(); await p.waitForTimeout(400);
      check('no full list on focus', await flyout().count() === 0);
      await p.keyboard.type('myotis'); await p.waitForTimeout(300);
      const s1 = await flyout().locator('[data-obt-list-suggestion]').allInnerTexts();
      check('at most 5 suggestions', s1.length === 5, s1);
      await p.keyboard.press('Control+A'); await p.keyboard.type('lucifugis'); await p.waitForTimeout(300);
      const s2 = await flyout().locator('[data-obt-list-suggestion]').allInnerTexts();
      check('a typo still finds the species', s2[0]?.trim() === 'Myotis lucifugus', s2);
      await p.keyboard.press('Control+A'); await p.keyboard.type('Zzz half typed'); await p.waitForTimeout(200);
      await p.keyboard.press('Escape'); await p.waitForTimeout(500);
      check('Escape after typing adds nothing', !(await options(d.species)).some((o) => o.startsWith('Zzz')));
      await cell(r1, d.species).locator('[data-obt-list-value]').click(); await p.waitForTimeout(300);
      await p.keyboard.type('myotis LUCIFUGUS'); await p.waitForTimeout(300);
      check('an exact match in another case offers no "Add"', await flyout().locator('[data-obt-list-add]').count() === 0);
      await p.keyboard.press('Enter'); await p.waitForTimeout(2000);
      check('… and Enter selects the existing option (no duplicate)', (await options(d.species)).filter((o) => o.toLowerCase() === 'myotis lucifugus').length === 1);
      check('the cell shows it', (await cell(r1, d.species).innerText()).includes('Myotis lucifugus'), await cell(r1, d.species).innerText());
      await cell(r1, d.species).locator('[data-obt-list-value]').click(); await p.waitForTimeout(300);
      await p.keyboard.type('Myotis evotis'); await p.waitForTimeout(300);
      await flyout().locator('[data-obt-list-add]').click(); await p.waitForTimeout(2500);
      check('a new species is added as an option', (await options(d.species)).includes('Myotis evotis'));
      check('… and saved in the cell', (await cell(r1, d.species).innerText()).includes('Myotis evotis'));
      // the other row, without a reload
      await cell(r2, d.species).locator('[data-obt-list-value]').click(); await p.waitForTimeout(300);
      await p.keyboard.type('evot'); await p.waitForTimeout(300);
      const s3 = await flyout().locator('[data-obt-list-suggestion]').allInnerTexts();
      check('the new species is suggested in another row at once', s3.map((t) => t.trim()).includes('Myotis evotis'), s3);
      await p.keyboard.press('Escape');
    });

    await step('plain list keeps the usual dropdown (control)', async () => {
      check('no nested/open editor on a plain list', await cell(r1, d.plain).locator('[data-obt-list]').count() === 0);
    });

    await step('item card uses the same editors', async () => {
      await p.goto(`${BASE}/repositories/${d.repo}?landing_page=true&row_id=${d.rows[0]}`, { waitUntil: 'load' }); await p.waitForTimeout(5000);
      const side = p.locator('#repository-item-sidebar-wrapper');
      check('grouped editor on the card', await side.locator('[data-obt-list="tree"]').count() === 1);
      check('open editor on the card', await side.locator('[data-obt-list="open"]').count() === 1);
      await side.locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      await p.locator('[data-obt-list-flyout] [data-obt-list-group]', { hasText: 'Cardiovascular' }).click(); await p.waitForTimeout(200);
      await p.locator('[data-obt-list-flyout] [data-obt-list-option]', { hasText: 'heart' }).click(); await p.waitForTimeout(2500);
      check('the card stays open after choosing in the menu', await side.isVisible());
      check('the card saved the value', (await side.innerText()).includes('heart'), (await side.innerText()).slice(0, 200));
      await p.screenshot({ path: '/home/mvazquez/projects/scinote/.playwright-mcp/nested-lists-card.png' });
    });

    await step('screenshot of the grouped menu', async () => {
      await reload();
      await cell(r2, d.tissue).locator('[data-obt-list="tree"] [role="combobox"]').click(); await p.waitForTimeout(400);
      await flyout().locator('[data-obt-list-group]', { hasText: 'Respiratory' }).click(); await p.waitForTimeout(300);
      await p.screenshot({ path: '/home/mvazquez/projects/scinote/.playwright-mcp/nested-lists-menu.png' });
      await p.keyboard.press('Escape');
    });
  } catch (e) { failures.push(`exception: ${e.message.split('\n')[0]}`); } finally { await ctx.close().catch(() => {}); }
  if (errors.length) { info.pageErrors = errors.slice(0, 5); failures.push(`page errors: ${errors.slice(0, 2).join(' | ')}`); }
  return { failures, info };
}
