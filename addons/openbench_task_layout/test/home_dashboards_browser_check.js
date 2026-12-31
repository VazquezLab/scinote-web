// SPDX-License-Identifier: MPL-2.0
// Home tabs, the Lab view with its quick widget, the PI view and notes in a real browser. Playwright MCP: browser_run_code_unsafe with
// this file as `filename`, after test/home_dashboards_browser_fixtures.rb and with the app started with OBT_PI_USER_IDS=<admin id>.
// Returns { failures, info }: `failures` must be empty.
async (page) => {
  const BASE = 'http://100.73.224.36:3203'; /* edit for your checkout (no env vars here) */
  const DATA = '/home/mvazquez/projects/scinote-wt/dashboards/tmp/obt-home-browser.json'; /* edit too */
  const SHOTS = '/home/mvazquez/projects/scinote-wt/dashboards/tmp'; /* and this */
  const failures = []; const info = {}; const errors = [];
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail ? `: ${String(detail).slice(0, 300)}` : ''}`); };
  let shown = null; // the page in use, for a screenshot of a failed step
  const step = async (name, fn) => {
    try { await fn(); } catch (e) {
      failures.push(`${name}: ${e.message.split('\n').slice(0, 3).join(' ')}`);
      if (shown) await shown.screenshot({ path: `${SHOTS}/obt-home-fail-${failures.length}.png`, fullPage: true });
    }
  };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1400, height: 950 } });
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    const p = await ctx.newPage();
    shown = p;
    p.on('pageerror', (e) => errors.push(e.message));
    p.on('console', (m) => { if (m.type() === 'error') errors.push(m.text()); });
    await p.goto(`${BASE}/users/sign_in`);
    const d = await p.evaluate(async () => (await fetch('/__data')).json());
    await p.fill('input[name="user[email]"]', d.email);
    await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    const quick = p.locator('#obt-quick');
    const said = quick.locator('[role=status]');
    const source = `QA Source ${d.tag}`;
    const find = async (text) => { await quick.locator('#obt-q').fill(''); await quick.locator('#obt-q').fill(text); };

    await step('Home opens on the PI view', async () => {
      await p.goto(`${BASE}/dashboard`);
      check('redirected', p.url().endsWith('/obt/home/pi'), p.url());
      await p.screenshot({ path: `${SHOTS}/obt-home-pi.png`, fullPage: true });
    });
    await step('Home tab keeps the core Home, with the strip', async () => {
      await p.getByRole('navigation', { name: 'Home views' }).getByRole('link', { name: 'Home' }).click();
      await p.locator('.dashboard-view .obt-home-tabs').waitFor();
      check('core Home', p.url().includes('home=all'), p.url());
      await p.screenshot({ path: `${SHOTS}/obt-home-core.png` });
    });
    await step('Lab view sections', async () => {
      await p.locator('.obt-home-tabs').getByRole('link', { name: 'Lab' }).click(); // a Turbolinks visit: the widget script must run
      await quick.waitFor();
      check('low stock listed', (await p.locator('[data-obt=low-stock]').innerText()).includes(source));
      check('expiry listed', (await p.locator('[data-obt=dates]').innerText()).includes(source));
      check('booking listed', (await p.locator('[data-obt=equipment]').innerText()).includes(`QA service ${d.tag}`));
      await p.screenshot({ path: `${SHOTS}/obt-home-lab.png`, fullPage: true });
    });
    await step('quick stock update', async () => {
      await find(source);
      await quick.locator('.obt-match', { hasText: source }).click();
      await quick.locator('#obt-current').waitFor();
      check('current stock', (await quick.locator('#obt-current').innerText()) === 'Current stock: 5.00 vial');
      await quick.getByLabel('Change').selectOption('remove');
      await quick.getByLabel('Amount').fill('9');
      await quick.getByRole('button', { name: 'Save stock' }).click();
      check('cannot remove too much', (await said.innerText()).includes('more than the current stock'));
      await quick.getByLabel('Amount').fill('2');
      await quick.getByRole('button', { name: 'Save stock' }).click();
      await quick.getByText('Current stock: 3.00 vial').waitFor({ timeout: 15000 });
      check('saved message', (await said.innerText()).includes('is now 3 vial'), await said.innerText());
    });
    await step('stale stock form is refused and reloaded', async () => {
      const other = await ctx.newPage();
      await other.goto(`${BASE}/obt/home/lab`);
      await other.locator('#obt-q').fill(source);
      await other.locator('.obt-match', { hasText: source }).click();
      await other.getByLabel('Amount').fill('1');
      await other.getByRole('button', { name: 'Save stock' }).click();
      await other.getByText('Current stock: 4.00 vial').waitFor({ timeout: 15000 });
      await other.close();
      await quick.getByLabel('Change').selectOption('add');
      await quick.getByLabel('Amount').fill('1');
      await quick.getByRole('button', { name: 'Save stock' }).click();
      await quick.getByText('Current stock: 4.00 vial').waitFor({ timeout: 15000 });
      check('conflict said', (await said.innerText()).includes('changed since you opened'), await said.innerText());
    });
    await step('quick add from a template', async () => {
      await quick.getByRole('button', { name: 'Use as template for a new item' }).click();
      const vendor = quick.getByLabel('Vendor (copied)');
      await vendor.waitFor();
      check('copied value', (await vendor.inputValue()) === 'QA vendor');
      check('date left blank', (await quick.getByLabel('Expires', { exact: true }).inputValue()) === '');
      check('amount blank', (await quick.getByLabel('Stock amount').inputValue()) === '');
      check('parent checked', await quick.locator('[aria-label="Parent links (copied)"] input').isChecked());
      await quick.getByText('This name exists here').waitFor();
      await quick.getByLabel('Name', { exact: true }).fill(`QA Lot two ${d.tag}`);
      await vendor.fill('QA vendor edited');
      await quick.getByLabel('Box').selectOption(String(d.box));
      await quick.getByRole('button', { name: 'Add item' }).click();
      await quick.getByText('Choose one or more slots').waitFor({ timeout: 15000 });
      await quick.locator('[aria-label="Free slots"] label', { hasText: 'A2' }).click();
      await quick.getByRole('button', { name: 'Add item' }).click();
      await quick.getByText('needs a stock amount and unit').waitFor({ timeout: 15000 });
      await quick.getByLabel('Stock amount').fill('2');
      await p.screenshot({ path: `${SHOTS}/obt-home-quickadd.png`, fullPage: true });
      await quick.getByRole('button', { name: 'Add item' }).click();
      await said.getByText(`Added QA Lot two ${d.tag}`).waitFor({ timeout: 15000 });
      check('form closed', (await quick.getByRole('button', { name: 'Add item' }).count()) === 0);
    });
    await step('add a new item that does not exist', async () => {
      await find(`QA Never seen ${d.tag}`);
      await quick.locator('.obt-new').click();
      await quick.getByLabel('Inventory').selectOption(String(d.repo));
      await quick.getByLabel('Vendor').waitFor();
      check('empty form', (await quick.getByLabel('Vendor').inputValue()) === '');
      await quick.getByRole('button', { name: 'Add item' }).click();
      await said.getByText(`Added QA Never seen ${d.tag}`).waitFor({ timeout: 15000 });
    });
    await step('narrow screen', async () => {
      await p.setViewportSize({ width: 420, height: 900 });
      await p.goto(`${BASE}/obt/home/lab`);
      await p.screenshot({ path: `${SHOTS}/obt-home-narrow.png` });
      await p.setViewportSize({ width: 1400, height: 950 });
    });
    await step('PI notes: add, edit, delete', async () => {
      await p.goto(`${BASE}/obt/home/pi/members/${d.member}`);
      await p.getByLabel('Note', { exact: true }).fill(`QA note ${d.tag}\nsecond line`);
      await p.getByRole('button', { name: 'Add note' }).click();
      const note = p.locator('article', { hasText: `QA note ${d.tag}` });
      await note.waitFor();
      await note.getByRole('link', { name: /Edit note/ }).click();
      await p.getByRole('heading', { name: /^Edit note/ }).waitFor(); // a Turbolinks visit: not the page's own new-note field
      await p.getByLabel('Note', { exact: true }).fill(`QA note ${d.tag} edited`);
      await p.getByRole('button', { name: 'Save note' }).click();
      const edited = p.locator('article', { hasText: `QA note ${d.tag} edited` });
      await edited.waitFor();
      await p.screenshot({ path: `${SHOTS}/obt-home-notes.png`, fullPage: true });
      p.once('dialog', (dialog) => dialog.dismiss());
      await edited.getByRole('button', { name: /Delete note/ }).click();
      await p.waitForTimeout(800);
      check('cancelled delete keeps the note', (await edited.count()) === 1);
      p.once('dialog', (dialog) => dialog.accept());
      await edited.getByRole('button', { name: /Delete note/ }).click();
      await edited.waitFor({ state: 'detached' });
    });
    info.errors = errors;
  } finally { await ctx.close(); }
  return { failures, info };
}
