// SPDX-License-Identifier: MPL-2.0
// "Vials in stock" on the item card and on hover, in a real browser. Playwright MCP: browser_run_code_unsafe with this file as `filename`,
// after test/vials_browser_fixtures.rb on the disposable copy with its sync server. Returns { failures, info }: `failures` must be empty.
async (page) => {
  const BASE = 'http://127.0.0.1:3110';
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-vials-browser.json'   /* edit for your checkout (no env vars here) */;
  const failures = [], errors = [], info = {}; let asked = 0;
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}: ${String(detail).slice(0, 300)}`); };
  const step = async (name, fn) => { try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n').slice(0, 2).join(' ')}`); } };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1500, height: 950 } });
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    const p = await ctx.newPage(); p.on('pageerror', (e) => errors.push(e.message)); p.on('request', (r) => { if (r.url().includes('/obt/vials?')) asked += 1; });
    await p.goto(`${BASE}/users/sign_in`); const d = await p.evaluate(async () => (await fetch('/__data')).json());
    await p.fill('input[name="user[email]"]', d.email); await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    const tip = p.locator('#obt-vials-tip'), away = () => p.mouse.move(700, 5);
    const link = (name) => p.locator('a.record-info-link', { hasText: name }).first();
    const table = async (where) => { await tip.waitFor({ timeout: 10000 }); const t = await tip.innerText(); check(`${where}: owners and vials`, /1[67] vials in stock/.test(t) && /QA Ana\s+12\s+3 Hold\s+P3: 3, P12: 9/.test(t) && /QA (Ben|Cleo)\s+([45])\s+P12: \2/.test(t) && /Total\s+1[67]/.test(t), t); };

    // scrolled first: scrolling closes the table on purpose
    const rest = async (l, where) => { await l.scrollIntoViewIfNeeded(); await away(); await p.waitForTimeout(500); await l.hover(); await tip.waitFor({ timeout: 5000 }).catch(() => { throw new Error(`no table: ${where}`); }); };

    await step('inventory list', async () => {
      await p.goto(`${BASE}/repositories/${d.lines}`); await link('QA Line one').waitFor({ timeout: 40000 }); await p.waitForTimeout(1000);
      await link('QA Line one').hover(); await p.waitForTimeout(350); await away(); await p.waitForTimeout(700); check('passing over it asks nothing', asked === 0, asked);
      await link('QA Line one').hover(); await table('list'); await p.screenshot({ path: '/tmp/vials-hover.png' });
      await tip.hover(); await p.waitForTimeout(500); check('stays while the pointer is on it', await tip.isVisible());
      await away(); await tip.waitFor({ state: 'detached', timeout: 3000 });
      await link('QA Line one').hover(); await tip.waitFor(); await p.keyboard.press('Escape'); check('Escape closes', (await tip.count()) === 0); await away();
      await link('QA Line empty').hover(); await tip.waitFor(); check('line without lots', /no vials in stock/.test(await tip.innerText()), await tip.innerText()); await away();
    });
    await step('card', async () => {
      await link('QA Line one').click(); const s = p.locator('#obt-vials'); await s.waitFor({ timeout: 20000 }); check('table closed by the click', (await tip.count()) === 0);
      const t = await s.innerText(); info.card = t;
      check('card: passages, lots, slots', /P12: 14 vials in 2 lots/.test(t) && /QA LN2 Box 3: A1-A9/.test(t) && /QA_F03\s+3 vials, QA Ana, Hold/.test(t), t);
      await s.scrollIntoViewIfNeeded(); await p.waitForTimeout(400); await p.screenshot({ path: '/tmp/vials-card.png' });
      await p.setViewportSize({ width: 1500, height: 380 }); const l = s.getByText('QA_F01'); await rest(l, 'low window');
      const [r, a] = [await tip.boundingBox(), await l.boundingBox()]; check('low window: table not over the item', r.y >= a.y + a.height || r.y + r.height <= a.y, JSON.stringify([r, a]));
      await away(); await p.setViewportSize({ width: 1500, height: 950 });
      await s.getByText('QA_F02').click(); await p.locator('#obt-vials').getByText('QA_F02 (this lot)').waitFor({ timeout: 15000 });
      const now = p.locator('#obt-vials table').first(); await p.getByText('QA Ben', { exact: true }).first().click(); await p.keyboard.press('Control+A'); await p.keyboard.type('QA Cleo'); await p.keyboard.press('Tab'); await p.mouse.click(1000, 45);
      await now.getByText('QA Cleo').waitFor({ timeout: 10000 }); check('owner changed on the card: table follows', !(await now.innerText()).includes('QA Ben'));
      await p.locator('#repository-stock-value-wrapper .manage-repository-stock-value-link').click(); const m = p.locator('#manageStockValueModal'); const n = m.locator('input[type=text], input[type=number], input:not([type])').first(); await n.waitFor({ timeout: 15000 }); await p.waitForTimeout(500);
      await n.fill('4'); await m.getByRole('button', { name: 'Save' }).click(); await p.locator('#obt-vials').getByText('The boxes show 5, the stock says 4').waitFor({ timeout: 10000 }); check('stock changed on the card: table follows', /Total\s+16/.test(await now.innerText()), await now.innerText());
      await n.waitFor({ state: 'hidden', timeout: 5000 }); await rest(p.locator('#obt-vials').getByText('QA_F01'), 'after the stock dialog'); await tip.click({ position: { x: 20, y: 60 } }); await p.waitForTimeout(500);
      check('click in the table: card stays open', await p.locator('#obt-vials').isVisible() && await p.locator('#obt-vials').evaluate((x) => x.getBoundingClientRect().left < innerWidth)); await p.keyboard.press('Escape');
      await p.locator('#obt-vials').getByText('QA_F01').focus(); await p.keyboard.press('Tab'); await p.keyboard.press('Shift+Tab'); await tip.waitFor({ timeout: 5000 }).catch(() => { throw new Error('no table: keyboard'); }); await p.keyboard.press('Enter'); check('Enter closes the table', (await tip.count()) === 0); await p.locator('#obt-vials').getByText('QA_F01 (this lot)').waitFor({ timeout: 15000 });
    });
    await step('other items', async () => {
      await p.goto(`${BASE}/repositories/${d.other}`); await link('QA Plain item').waitFor({ timeout: 40000 }); await p.waitForTimeout(1000); asked = 0;
      for (let i = 0; i < 3; i++) { await link('QA Plain item').hover(); await p.waitForTimeout(900); await away(); await p.waitForTimeout(300); }
      check('nothing shown, asked once', (await tip.count()) === 0 && asked === 1, asked);
      await link('QA Plain item').click(); await p.locator('#obt-item-panel').getByText('Where used').first().waitFor({ timeout: 20000 }); check('no section on its card', (await p.locator('#obt-vials').count()) === 0);
    });
    await step('Notes and step', async () => {
      await p.goto(`${BASE}/modules/${d.task}/protocols`); const chip = p.locator('#obt-editor .obt-mention[data-kind="item"]').first(); await chip.waitFor({ timeout: 40000 }); await p.waitForTimeout(1500);
      await chip.hover(); await table('Notes'); await p.screenshot({ path: '/tmp/vials-notes.png' }); await away(); await tip.waitFor({ state: 'detached' });
      await p.goto(`${BASE}/modules/${d.task}/protocols?${d.mention}`);   // opens the step and scrolls to it
      const sa = p.locator('#stepsContainer a.record-info-link, [id^="stepBody"] a.record-info-link').first(); await sa.waitFor({ timeout: 40000 }); await p.waitForTimeout(6000); await sa.hover(); await table('step');
      check('inside the window', await tip.evaluate((e) => { const r = e.getBoundingClientRect(); return r.left >= 0 && r.top >= 0 && r.right <= innerWidth && r.bottom <= innerHeight; }));
    });
    check('no script error', errors.length === 0, errors.slice(0, 3).join(' ; '));
  } finally { await ctx.close(); }
  return { failures, info };
}
