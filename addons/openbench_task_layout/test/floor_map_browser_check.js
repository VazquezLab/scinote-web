// SPDX-License-Identifier: MPL-2.0
// Find and the floor plan in a real browser. Playwright MCP: browser_run_code_unsafe with this file as `filename`, after
// .trial/bin/guards-browser.sh start addons/openbench_task_layout/test/floor_map_browser_fixtures.rb (disposable copy).
// Cases: "Find an item" on the Locations page opens /obt/find; a search tiers and its chips filter; "Floor plan" button; upload a
// room picture; drag a rectangle and link it (mouse); add one by typing numbers (keyboard); click a rectangle for the panel;
// "Show on map" from Find; the marker list works from the keyboard and on a narrow screen; Locations opens the map, table view stays.
// DATA / SHOTS: adjust to the checkout under test. Returns { failures, info }.
async (page) => {
  const BASE = 'http://127.0.0.1:3110';
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-floor-map.json';
  const PICTURE = DATA.replace('.json', '.png');
  const SHOTS = null; // a folder for screenshots, or null
  const failures = []; const info = {}; const errors = [];
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail !== '' ? `: ${String(JSON.stringify(detail)).slice(0, 300)}` : ''}`); };
  const step = async (name, fn) => { try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n').slice(0, 3).join(' ')}`); } };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1500, height: 950 } });
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    const p = await ctx.newPage(); p.on('pageerror', (e) => errors.push(e.message));
    p.on('console', (m) => { if (m.type() === 'error') errors.push(m.text()); });
    await p.goto(`${BASE}/users/sign_in`); const d = await p.evaluate(async () => (await fetch('/__data')).json());
    await p.fill('input[name="user[email]"]', d.email); await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    const shot = async (name) => { if (SHOTS) await p.screenshot({ path: `${SHOTS}/${name}.png` }); };
    const names = async () => p.locator('table[data-e2e="obt-find-main"] td:first-child').allInnerTexts();

    await step('Find an item from the Locations page', async () => {
      await p.goto(`${BASE}/storage_locations`);
      await p.getByText('Find an item', { exact: true }).click();
      await p.waitForURL(/\/obt\/find$/);
      for (const id of d.inventories) await p.check(`input[name="inventory[]"][value="${id}"]`);
      await p.fill('input[name="q"]', 'well plate');
      await p.getByRole('button', { name: 'Search', exact: true }).click();
      await p.waitForURL(/q=well\+plate/);
      const main = await names();
      check('well plates in the main list, the film not', main.includes('384-well PCR plate') && !main.includes('96-well plate sealing film'), main);
      check('the film is in the collapsed other matches', !(await p.locator('table[data-e2e="obt-find-other-rows"]').isVisible()));
      await shot('01-find');
      await p.locator('.obt-find__chips a', { hasText: 'Well plates > PCR plates' }).click();
      await p.waitForURL(/category=/); await p.waitForLoadState('load');
      check('a chip filters', (await names()).length === 2, await names());
    });

    await step('upload a room', async () => {
      await p.goto(`${BASE}/storage_locations`);
      await p.getByText('Floor plan', { exact: true }).click();
      await p.waitForURL(/\/obt\/map$/);
      await p.getByRole('link', { name: 'Edit floor plan' }).click();
      await p.fill('[data-e2e="obt-map-new-name"]', 'Main lab');
      await p.setInputFiles('input[type="file"][required]', PICTURE);
      await p.getByRole('button', { name: 'Add room' }).click();
      await p.waitForURL(/plan=\d+/);
      const loaded = await p.locator('.obt-map__canvas img').evaluate((i) => i.complete && i.naturalWidth);
      check('the picture is shown', loaded === 900, loaded);
    });

    await step('draw with the mouse and link', async () => {
      const box = await p.locator('.obt-map__canvas').boundingBox();
      await p.mouse.move(box.x + box.width * 0.05, box.y + box.height * 0.07);
      await p.mouse.down();
      await p.mouse.move(box.x + box.width * 0.32, box.y + box.height * 0.30, { steps: 8 });
      await p.mouse.up();
      const values = await p.evaluate(() => ['x', 'y', 'w', 'h'].map((n) => Number(document.querySelector('[data-obt-map-form]').elements[n].value)));
      check('the drag filled the numbers', Math.abs(values[0] - 5) < 1 && Math.abs(values[2] - 27) < 1 && Math.abs(values[3] - 23) < 1, values);
      await p.selectOption('[data-obt-map-form] select[name="location"]', String(d.freezer));
      await p.getByRole('button', { name: 'Add rectangle' }).click();
      await p.waitForLoadState('load');
      check('one rectangle', await p.locator('rect.obt-marker').count() === 1);
    });

    await step('add one by typing (keyboard)', async () => {
      const f = '[data-obt-map-form]';
      for (const [n, v] of [['x', '66'], ['y', '10'], ['w', '29'], ['h', '20']]) await p.fill(`${f} input[name="${n}"]`, v);
      await p.locator(`${f} select[name="location"]`).selectOption({ label: '[red] Drawer QA III.I' });
      await p.locator(`${f} button[type="submit"]`).press('Enter');
      await p.waitForLoadState('load'); await p.waitForTimeout(800);
      check('two rectangles', await p.locator('rect.obt-marker').count() === 2);
      await shot('02-edit');
    });

    await step('click a rectangle', async () => {
      await p.getByRole('link', { name: 'Done editing' }).click();
      await p.waitForLoadState('load');
      const rect = await p.locator('rect.obt-marker').first().boundingBox();
      await p.mouse.click(rect.x + 5, rect.y + 5);
      await p.waitForURL(/marker=\d+/);
      check('the panel opens', await p.locator('[data-e2e="obt-map-panel"]').isVisible());
      await shot('03-panel');
    });

    await step('Show on map from Find', async () => {
      await p.goto(`${BASE}/obt/find?q=PBS+10x`);
      await p.getByRole('link', { name: 'Show on map' }).first().click();
      await p.waitForURL(new RegExp(`location_id=${d.box}`));
      const panel = await p.locator('[data-e2e="obt-map-panel"]').innerText();
      check('the box panel lists the item', /Box QA/.test(panel) && /PBS 10x/.test(panel), panel);
      const current = await p.locator('[data-e2e="obt-map-list"] a[aria-current]').allInnerTexts();
      check('its freezer is highlighted', current.length === 1 && /Freezer/.test(current[0]) && /blue/.test(current[0]), current);
      await shot('04-show-on-map');
    });

    await step('keyboard list, narrow screen', async () => {
      await p.setViewportSize({ width: 700, height: 900 });
      await p.goto(`${BASE}/obt/map`);
      const link = p.locator('[data-e2e="obt-map-list"] a', { hasText: 'Drawer QA' });
      await link.focus(); await p.keyboard.press('Enter');
      await p.waitForURL(/marker=\d+/);
      check('Enter on the list opens the panel', /Drawer QA/.test(await p.locator('[data-e2e="obt-map-panel"]').innerText()));
      await shot('05-narrow');
      await p.setViewportSize({ width: 1500, height: 950 });
    });

    await step('default view and table view', async () => {
      await p.goto(`${BASE}/storage_locations`);
      await p.waitForURL(/\/obt\/map/);
      await p.getByRole('link', { name: 'Table view' }).click();
      await p.waitForURL(/view=table/);
      await p.getByText('[red] Drawer QA III.I').first().waitFor({ timeout: 20000 });
      await p.goto(`${BASE}/dashboard`);
      await p.locator('a[href="/storage_locations"]').first().click();
      await p.waitForURL(/\/obt\/map/, { timeout: 20000 });
      check('the left menu entry is lit on the map', await p.locator('a[href="/storage_locations"][data-active="true"]').count() === 1);
    });
    info.errors = errors;
  } finally { await ctx.close(); }
  return { failures, info };
}
