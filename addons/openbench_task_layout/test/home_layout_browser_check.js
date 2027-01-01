// SPDX-License-Identifier: MPL-2.0
// Movable Home and Lab blocks and the Lab card grid in a real browser (plan .trial/plans/home-layout/plan-v9.md). Playwright MCP:
// browser_run_code_unsafe with this file as `filename`, after
// .trial/bin/guards-browser.sh start addons/openbench_task_layout/test/home_layout_browser_fixtures.rb (disposable copy).
// Writes screenshots home-layout-{home,lab}-{light,dark}.png under .playwright-mcp/. Returns { failures, info }: `failures` must be empty.
async (page) => {
  const BASE = 'http://127.0.0.1:3110';
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-home-layout.json';
  const SHOTS = '/home/mvazquez/projects/scinote/.playwright-mcp';
  const HOME = ['current_tasks', 'calendar', 'recent_work', 'activity_heatmap'];
  const LAB = ['quick', 'needs_action', 'low_stock', 'used', 'dates', 'equipment'];
  const failures = []; const info = {}; const errors = [];
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail !== '' ? `: ${String(JSON.stringify(detail)).slice(0, 300)}` : ''}`); };
  let current = 'setup';
  const step = async (name, fn) => { current = name; try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n').slice(0, 5).join(' ')}`); } };
  const browser = page.context().browser();
  let d;

  async function context(options = {}) {
    const ctx = await browser.newContext({ viewport: { width: 1400, height: 900 }, ...options });
    ctx.setDefaultTimeout(20000); ctx.setDefaultNavigationTimeout(45000); // a wrong step fails, it never hangs the run
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    // counts beforeunload registrations (the pack must add one handler per full page load, however often it runs)
    await ctx.addInitScript(() => {
      document.addEventListener('turbolinks:load', () => { window.obtLoads = (window.obtLoads || 0) + 1; });
      window.obtUnloadHandlers = 0;
      const add = window.addEventListener;
      window.addEventListener = function (type, ...rest) { if (type === 'beforeunload') window.obtUnloadHandlers += 1; return add.call(this, type, ...rest); };
    });
    return ctx;
  }
  async function signIn(ctx) {
    const p = await ctx.newPage();
    p.on('pageerror', (e) => errors.push(`[${current}] ${e.message} @ ${(e.stack || '').split('\n').slice(1, 3).join(' < ')}`));
    await p.goto(`${BASE}/users/sign_in`);
    d = await p.evaluate(async () => (await fetch('/__data')).json());
    await p.fill('input[name="user[email]"]', d.email); await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    return p;
  }
  const container = (tab) => (tab === 'home' ? '.dashboard-container' : '[data-obt-layout-container][data-tab="lab"]');
  const domIds = (p, tab) => p.evaluate((sel) => [...document.querySelectorAll(`${sel} > [data-obt-layout-id]`)].map((e) => e.dataset.obtLayoutId), container(tab));
  // ids sorted by position on screen (row by row, then left to right)
  const visualIds = (p, tab) => p.evaluate((sel) => [...document.querySelectorAll(`${sel} > [data-obt-layout-id]`)]
    .map((e) => { const r = e.getBoundingClientRect(); return [e.dataset.obtLayoutId, Math.round(r.top / 8), r.left]; })
    .sort((a, b) => a[1] - b[1] || a[2] - b[2]).map((x) => x[0]), container(tab));
  const stored = (p, tab) => p.evaluate(async (t) => (await (await fetch(`/obt/home/layout/${t}`, { headers: { Accept: 'application/json' } })).json()).order, tab);
  const reset = async (p, tab) => p.evaluate(async (t) => {
    const token = document.querySelector('meta[name="csrf-token"]').content;
    await fetch(`/obt/home/layout/${t}`, { method: 'PATCH', headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': token }, body: JSON.stringify({ reset: true }) });
  }, tab);
  const openHome = async (p) => { await p.goto(`${BASE}/?home=all`, { waitUntil: 'load' }); await p.locator('.dashboard-container [data-obt-layout-handle]').first().waitFor({ timeout: 30000 }); await p.waitForTimeout(800); };
  const openLab = async (p) => { await p.goto(`${BASE}/obt/home/lab`, { waitUntil: 'load' }); await p.locator('[data-obt-layout-container] [data-obt-layout-handle]').first().waitFor({ timeout: 30000 }); await p.waitForTimeout(500); };
  // in-app navigation: Turbolinks changes the URL before the new page is rendered, so wait for its load event
  const afterLoad = async (p, action) => {
    const n = await p.evaluate(() => window.obtLoads || 0);
    await action();
    await p.waitForFunction((m) => (window.obtLoads || 0) > m, n, { timeout: 30000 });
    await p.waitForTimeout(300);
  };
  const tab = (p, name) => afterLoad(p, () => p.locator('nav.obt-home-tabs a', { hasText: name }).click());
  const back = (p) => afterLoad(p, () => p.goBack());
  const grip = (p, tab, id) => p.locator(`${container(tab)} > [data-obt-layout-id="${id}"] [data-obt-layout-handle]`).first();
  const status = (p) => p.locator('[data-obt-layout-status]').innerText();
  const idle = async (p) => { await p.waitForFunction(() => !Object.values(window.obtHomeLayout?.queues || {}).some((q) => q.pending !== null || q.inFlight), null, { timeout: 15000 }); };
  // drag a grip onto another block, checking mid-drag that the neighbours already moved on screen
  async function drag(p, tab, id, targetId, { midCheck = null } = {}) {
    const from = await grip(p, tab, id).boundingBox();
    const target = await p.locator(`${container(tab)} > [data-obt-layout-id="${targetId}"]`).boundingBox();
    await p.mouse.move(from.x + from.width / 2, from.y + from.height / 2);
    await p.mouse.down();
    await p.mouse.move(from.x + from.width / 2 + 10, from.y + from.height / 2 + 10, { steps: 4 });
    await p.mouse.move(target.x + target.width * 0.75, target.y + target.height * 0.6, { steps: 25 });
    await p.waitForTimeout(400);
    if (midCheck) await midCheck();
    await p.mouse.up();
    await p.waitForTimeout(300);
  }

  let ctx;
  try {
    ctx = await context();
    const p = await signIn(ctx);
    const patches = [];
    p.on('request', (r) => { if (r.method() === 'PATCH' && r.url().includes('/obt/home/layout/')) patches.push(r.url()); });
    await reset(p, 'home'); await reset(p, 'lab');

    await step('Home: grips and ids', async () => {
      await openHome(p);
      const m = await p.evaluate(() => ({
        grips: document.querySelectorAll('.dashboard-container > .basic-widget [data-obt-layout-handle]').length,
        widgets: document.querySelectorAll('.dashboard-container > .basic-widget').length,
        mismatch: document.querySelector('.dashboard-container').dataset.obtLayoutMismatch || null,
        labels: [...document.querySelectorAll('[data-obt-layout-handle]')].map((g) => g.getAttribute('aria-label'))
      }));
      info.homeGrips = m;
      check('four grips, one per widget, ids match the widgets', m.grips === 4 && m.widgets === 4 && !m.mismatch, m);
      check('grip labels name the block', m.labels.includes('Move Calendar') && m.labels.includes('Move Lab activity'), m.labels);
      check('default order', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(HOME));
    });

    await step('Home: drag by the grip', async () => {
      let mid = null;
      await drag(p, 'home', 'calendar', 'recent_work', { midCheck: async () => { mid = await visualIds(p, 'home'); } });
      check('neighbours move during the drag (before release)', mid && mid.indexOf('calendar') > mid.indexOf('recent_work'), mid);
      await idle(p);
      const after = await domIds(p, 'home');
      check('dropped after Recent work', after.indexOf('calendar') > after.indexOf('recent_work'), after);
      check('DOM order equals visual order', JSON.stringify(after) === JSON.stringify(await visualIds(p, 'home')), [after, await visualIds(p, 'home')]);
      check('live region announces the move', /Calendar moved to position \d of 4/.test(await p.locator('[data-obt-layout-live]').innerText()));
      await openHome(p);
      check('survives a reload', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(after), await domIds(p, 'home'));
    });

    await step('Move panel by keyboard and mouse', async () => {
      await reset(p, 'home'); await openHome(p);
      await grip(p, 'home', 'current_tasks').focus();
      await p.keyboard.press('Enter'); await p.waitForTimeout(200);
      const panel = p.locator('[data-obt-layout-panel]');
      check('Enter opens the panel', await panel.count() === 1);
      check('grip shows aria-expanded', (await grip(p, 'home', 'current_tasks').getAttribute('aria-expanded')) === 'true');
      const disabled = await panel.locator('button:disabled').allInnerTexts();
      check('at the start: earlier and to-start disabled', disabled.join('|') === 'Move earlier|Move to start', disabled);
      check('focus on the first enabled action', await p.evaluate(() => document.activeElement?.dataset.obtLayoutMove) === 'later');
      await p.keyboard.press('Tab');
      check('Tab moves among the actions', await p.evaluate(() => document.activeElement?.dataset.obtLayoutMove) === 'end');
      await p.keyboard.press('Escape'); await p.waitForTimeout(150);
      check('Escape closes and returns focus to the grip', await panel.count() === 0 && await p.evaluate(() => document.activeElement?.hasAttribute('data-obt-layout-handle')));
      await p.keyboard.press('Space'); await p.waitForTimeout(150);
      await p.keyboard.press('Enter'); await p.waitForTimeout(400); // "Move later"
      await idle(p);
      check('Move later by keyboard', (await domIds(p, 'home'))[1] === 'current_tasks', await domIds(p, 'home'));
      check('focus back on the moved block grip', await p.evaluate(() => document.activeElement?.closest('[data-obt-layout-id]')?.dataset.obtLayoutId) === 'current_tasks');
      check('announced', /Current tasks moved to position 2 of 4/.test(await p.locator('[data-obt-layout-live]').innerText()));
      await grip(p, 'home', 'activity_heatmap').click(); await p.waitForTimeout(150);
      await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to start' }).click(); await p.waitForTimeout(300);
      await idle(p);
      check('Move to start by mouse', (await domIds(p, 'home'))[0] === 'activity_heatmap', await domIds(p, 'home'));
      await grip(p, 'home', 'calendar').click(); await p.waitForTimeout(150);
      await p.mouse.click(5, 300); await p.waitForTimeout(150);
      check('a click outside closes the panel', await p.locator('[data-obt-layout-panel]').count() === 0);
    });

    await step('Calendar still navigates with the grip present', async () => {
      await openHome(p);
      const title = () => p.locator('.calendar-widget .clndr-title').innerText();
      const before = await title();
      await p.locator('.calendar-widget .clndr-previous-button .btn').click(); await p.waitForTimeout(500);
      const prev = await title();
      await p.locator('.calendar-widget .clndr-next-button .btn').click(); await p.waitForTimeout(500);
      check('Previous and Next month work', prev !== before && (await title()) === before, [before, prev, await title()]);
      const g = await grip(p, 'home', 'calendar').boundingBox();
      const prevBtn = await p.locator('.calendar-widget .clndr-previous-button .btn').boundingBox();
      check('the grip does not cover Previous', g.x + g.width <= prevBtn.x || g.y + g.height <= prevBtn.y, [g, prevBtn]);
    });

    await step('clicks inside blocks never start a drag or a save', async () => {
      await openHome(p);
      const count = patches.length;
      await p.locator('.recent-work-widget .navbar-link[data-mode="projects"]').click(); await p.waitForTimeout(300);
      await p.locator('.calendar-widget .clndr-title').click(); await p.waitForTimeout(200);
      await p.mouse.move(300, 300); await p.mouse.down(); await p.mouse.move(600, 650, { steps: 10 }); await p.mouse.up(); // drag on a block body
      await p.waitForTimeout(300);
      await openLab(p);
      await p.locator('#obt-q').click(); await p.keyboard.type('QA'); await p.waitForTimeout(300);
      check('no save and no reorder', patches.length === count && JSON.stringify(await domIds(p, 'lab')) === JSON.stringify(LAB), [patches.length - count, await domIds(p, 'lab')]);
    });

    await step('Lab: drag', async () => {
      await openLab(p);
      let mid = null;
      await drag(p, 'lab', 'used', 'needs_action', { midCheck: async () => { mid = await visualIds(p, 'lab'); } });
      await idle(p);
      const after = await domIds(p, 'lab');
      check('neighbours move during the drag', mid && mid.indexOf('used') < mid.indexOf('low_stock'), mid);
      check('Lab reordered', after.indexOf('used') < after.indexOf('low_stock'), after);
      await openLab(p);
      check('survives a reload', JSON.stringify(await domIds(p, 'lab')) === JSON.stringify(after));
    });

    await step('rapid moves then Reset with a slow server', async () => {
      await reset(p, 'home'); await openHome(p);
      await p.route('**/obt/home/layout/home', async (r) => { if (r.request().method() === 'PATCH') await new Promise((s) => setTimeout(s, 900)); await r.continue(); });
      await grip(p, 'home', 'current_tasks').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to end' }).click();
      await grip(p, 'home', 'calendar').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move later' }).click();
      check('"Saving…" while the queue is busy', (await status(p)).includes('Saving'));
      await p.locator('[data-obt-layout-reset]').click();
      check('Reset shows the default order at once', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(HOME));
      await idle(p);
      check('final saved order is the default', JSON.stringify(await stored(p, 'home')) === JSON.stringify(HOME), await stored(p, 'home'));
      check('status clears after saving', (await status(p)) === '');
      await openHome(p);
      check('reload shows it', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(HOME));
      // an in-app link right after queuing still saves
      await grip(p, 'home', 'current_tasks').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to end' }).click();
      await p.locator('[data-obt-layout-reset]').click();
      await tab(p, 'Lab');
      await idle(p); // the queue lives on across the visit
      check('queued Reset saved after an in-app link', JSON.stringify(await stored(p, 'home')) === JSON.stringify(HOME), await stored(p, 'home'));
      await p.unroute('**/obt/home/layout/home');
    });

    await step('Back while a Reset is still queued, and Back whose response holds the old order', async () => {
      // (1) Back while the Reset PATCH is still held: the page shows the intended (default) order and "Saving…"
      await openHome(p);
      await grip(p, 'home', 'current_tasks').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to end' }).click();
      await idle(p);
      let release;
      const held = new Promise((s) => { release = s; });
      await p.route('**/obt/home/layout/home', async (r) => { if (r.request().method() === 'PATCH') await held; await r.continue(); });
      await p.locator('[data-obt-layout-reset]').click();
      await tab(p, 'Lab');
      await back(p);
      await p.waitForTimeout(500);
      check('Back while queued: the default order', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(HOME), await domIds(p, 'home'));
      check('… and "Saving…"', (await status(p)).includes('Saving'));
      release(); await idle(p); await p.waitForTimeout(800);
      check('… then saved', (await status(p)) === '' && JSON.stringify(await stored(p, 'home')) === JSON.stringify(HOME));
      await p.unroute('**/obt/home/layout/home');

      // (2) browser Back whose page response is read before the Reset commits and delivered after it succeeded
      await grip(p, 'home', 'current_tasks').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to end' }).click();
      await idle(p);
      const moved = await domIds(p, 'home');
      let releasePatch; let patchDone;
      const patchHeld = new Promise((s) => { releasePatch = s; });
      const patchFinished = new Promise((s) => { patchDone = s; });
      await p.route('**/obt/home/layout/home', async (r) => {
        if (r.request().method() !== 'PATCH') return r.continue();
        await patchHeld; const res = await r.fetch(); await r.fulfill({ response: res }); patchDone();
      });
      await p.locator('[data-obt-layout-reset]').click(); // held: the server still has the moved order
      await tab(p, 'Lab');
      await p.route(/\/\?home=all$/, async (r) => {
        const res = await r.fetch(); // read now: the old (moved) order
        releasePatch(); await patchFinished; await new Promise((s) => setTimeout(s, 300)); // the Reset has committed and answered
        await r.fulfill({ response: res });
      });
      await back(p);
      await idle(p); await p.waitForTimeout(1500);
      check('the delayed Back response held the old order', moved.join() !== HOME.join());
      check('… the page still ends on the default order (re-read)', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(HOME), await domIds(p, 'home'));
      await p.unroute(/\/\?home=all$/); await p.unroute('**/obt/home/layout/home');

      // (3) a move made while the re-read is in flight wins. A real overlap: the move's PATCH is held while the user goes to Lab and
      // back, so the Home page mounts "overlapping"; its re-read (GET) is held too
      await reset(p, 'home'); await openHome(p);
      let releasePatch3; let releaseGet3;
      const patch3 = new Promise((s) => { releasePatch3 = s; });
      const get3 = new Promise((s) => { releaseGet3 = s; });
      let heldOnce = false; let captured; const gotOld = new Promise((s) => { captured = s; });
      await p.route('**/obt/home/layout/home', async (r) => {
        if (r.request().method() === 'PATCH' && !heldOnce) { heldOnce = true; await patch3; }
        if (r.request().method() === 'GET') { // read now, answer late
          const res = await r.fetch(); captured(JSON.parse(await res.text()).order); await get3; return r.fulfill({ response: res });
        }
        await r.continue();
      });
      await grip(p, 'home', 'current_tasks').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to end' }).click();
      await tab(p, 'Lab');
      await tab(p, 'Home');
      releasePatch3(); // queue drains: the re-read GET reads the stored order now, its answer is held
      const oldAnswer = await gotOld;
      check('the held re-read answer holds the older order', JSON.stringify(oldAnswer) === JSON.stringify(['calendar', 'recent_work', 'activity_heatmap', 'current_tasks']), oldAnswer);
      await grip(p, 'home', 'activity_heatmap').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to start' }).click();
      const mine = await domIds(p, 'home');
      const rereads = await p.evaluate(() => window.obtHomeLayout.rereads || 0);
      releaseGet3();
      await p.waitForFunction((n) => (window.obtHomeLayout.rereads || 0) > n, rereads, { timeout: 15000 }); // the late answer has been handled
      await idle(p);
      check('a move during the re-read is kept on screen', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(mine), [mine, await domIds(p, 'home')]);
      check('… and saved', JSON.stringify(await stored(p, 'home')) === JSON.stringify(mine), await stored(p, 'home'));
      await p.unroute('**/obt/home/layout/home');
    });

    await step('a drag dropped in place while the re-read is in flight', async () => {
      await reset(p, 'home'); await openHome(p);
      let releasePatch4; let releaseGet4;
      const patch4 = new Promise((s) => { releasePatch4 = s; });
      const get4 = new Promise((s) => { releaseGet4 = s; });
      let heldOnce = false;
      await p.route('**/obt/home/layout/home', async (r) => {
        if (r.request().method() === 'PATCH' && !heldOnce) { heldOnce = true; await patch4; }
        if (r.request().method() === 'GET') await get4;
        await r.continue();
      });
      await grip(p, 'home', 'current_tasks').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to end' }).click();
      const moved = await domIds(p, 'home');
      await tab(p, 'Lab');
      await tab(p, 'Home');
      releasePatch4(); await p.waitForTimeout(800); // saved; the re-read GET is held
      await reset(p, 'home'); // changed elsewhere meanwhile: the re-read will answer the default order
      check('the page shows the moved order before the re-read answers', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(moved), await domIds(p, 'home'));
      const g = await grip(p, 'home', 'recent_work').boundingBox();
      await p.mouse.move(g.x + 10, g.y + 10); await p.mouse.down(); await p.mouse.move(g.x + 30, g.y + 30, { steps: 5 });
      const during = await domIds(p, 'home');
      releaseGet4();
      await p.waitForFunction(() => window.obtHomeLayout.mounts.some((m) => m.held), null, { timeout: 15000 }); // answered during the drag
      check('cards do not rearrange during the drag', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(during), [during, await domIds(p, 'home')]);
      await p.mouse.move(g.x + 10, g.y + 10, { steps: 5 }); await p.mouse.up(); await p.waitForTimeout(800);
      check('dropped in place: the held answer is applied (default order)', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(HOME), await domIds(p, 'home'));
      await p.unroute('**/obt/home/layout/home');
    });

    await step('failed saves and Retry', async () => {
      await reset(p, 'home'); await openHome(p);
      await p.route('**/obt/home/layout/home', (r) => (r.request().method() === 'PATCH' ? r.fulfill({ status: 500, body: '' }) : r.continue()));
      await grip(p, 'home', 'current_tasks').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move later' }).click();
      await idle(p);
      check('500: "Not saved" and Retry', (await status(p)).includes('Not saved') && await p.locator('[data-obt-layout-retry]').isVisible());
      await p.unroute('**/obt/home/layout/home');
      await p.route('**/obt/home/layout/home', (r) => (r.request().method() === 'PATCH' ? r.fulfill({ status: 302, headers: { Location: '/' }, body: '' }) : r.continue()));
      await p.locator('[data-obt-layout-retry]').click(); await idle(p);
      check('CSRF-style redirect: still "Not saved"', (await status(p)).includes('Not saved'));
      await p.unroute('**/obt/home/layout/home');
      await p.locator('[data-obt-layout-retry]').click(); await idle(p);
      check('Retry saves', (await status(p)) === '' && (await stored(p, 'home'))[1] === 'current_tasks', await stored(p, 'home'));
      // a failed save, then the page is shown again from the server (old order): Retry puts the intended order back on screen and saves it
      await reset(p, 'home'); await openHome(p);
      await p.route('**/obt/home/layout/home', (r) => (r.request().method() === 'PATCH' ? r.fulfill({ status: 500, body: '' }) : r.continue()));
      await grip(p, 'home', 'activity_heatmap').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to start' }).click();
      await idle(p);
      const intended = await domIds(p, 'home');
      await tab(p, 'Lab'); await tab(p, 'Home');
      check('after the visit: server order on screen, "Not saved" still offered', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(HOME) && (await status(p)).includes('Not saved'), [await domIds(p, 'home'), await status(p)]);
      await p.unroute('**/obt/home/layout/home');
      await p.locator('[data-obt-layout-retry]').click(); await idle(p);
      check('Retry shows the order it saves', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(intended), [intended, await domIds(p, 'home')]);
      await openHome(p);
      check('… and it is what a reload shows', JSON.stringify(await domIds(p, 'home')) === JSON.stringify(intended), await domIds(p, 'home'));
    });

    await step('a newer action is sent after a failed one (no stranded Reset)', async () => {
      await reset(p, 'home'); await openHome(p);
      let first = true;
      await p.route('**/obt/home/layout/home', async (r) => {
        if (r.request().method() !== 'PATCH') return r.continue();
        if (first) { first = false; await new Promise((s) => setTimeout(s, 700)); return r.fulfill({ status: 500, body: '' }); }
        return r.continue();
      });
      await grip(p, 'home', 'current_tasks').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to end' }).click();
      await p.locator('[data-obt-layout-reset]').click(); // queued behind the failing move
      await idle(p);
      check('the queued Reset is sent and saved, no "Not saved"', JSON.stringify(await stored(p, 'home')) === JSON.stringify(HOME) && (await status(p)) === '', [await stored(p, 'home'), await status(p)]);
      await p.unroute('**/obt/home/layout/home');
      // a move answered "page changed" (422), with a Reset queued behind it: the Reset is saved (204), then the page reloads
      await p.evaluate(async () => { // a saved order that is not the default, so only a real Reset brings the default back
        const token = document.querySelector('meta[name="csrf-token"]').content;
        await fetch('/obt/home/layout/home', { method: 'PATCH', headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': token },
                                                body: JSON.stringify({ order: ['activity_heatmap', 'recent_work', 'calendar', 'current_tasks'] }) });
      });
      await openHome(p);
      let firstStale = true; let releaseStale; const staleHeld = new Promise((s) => { releaseStale = s; });
      await p.route('**/obt/home/layout/home', async (r) => {
        if (r.request().method() !== 'PATCH') return r.continue();
        if (firstStale) { firstStale = false; await staleHeld; return r.fulfill({ status: 422, body: '' }); }
        return r.continue();
      });
      await p.evaluate(() => { window.obtBeforeReload = 1; });
      await grip(p, 'home', 'current_tasks').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to start' }).click();
      await p.locator('[data-obt-layout-reset]').click(); // queued behind the held stale move
      const resetSaved = p.waitForResponse((r) => r.url().endsWith('/obt/home/layout/home') && r.request().method() === 'PATCH' && r.status() === 204, { timeout: 15000 });
      const reloaded = p.waitForEvent('load', { timeout: 15000 }).then(() => true, () => false);
      releaseStale();
      check('the queued Reset is answered 204', (await resetSaved).status() === 204);
      check('after a stale answer and a saved Reset, the page reloads', await reloaded && await p.evaluate(() => !window.obtBeforeReload));
      check('… and the Reset was saved', JSON.stringify(await stored(p, 'home')) === JSON.stringify(HOME), await stored(p, 'home'));
      await p.unroute('**/obt/home/layout/home');
    });

    await step('"page changed" answers belong to the page that made the change', async () => {
      // (a) a move queued on an old Lab page answered 422 after a new Lab page is shown: the new page is not reloaded
      await reset(p, 'lab'); await openLab(p);
      let n = 0; let releaseFirst; const firstHeld = new Promise((s) => { releaseFirst = s; });
      await p.route('**/obt/home/layout/lab', async (r) => {
        if (r.request().method() !== 'PATCH') return r.continue();
        n += 1;
        if (n === 1) { await firstHeld; return r.continue(); }
        if (n === 2) return r.fulfill({ status: 422, body: '' });
        return r.continue();
      });
      await grip(p, 'lab', 'used').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to start' }).click();
      await grip(p, 'lab', 'dates').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to start' }).click(); // queued
      await tab(p, 'Home'); await tab(p, 'Lab');
      await p.evaluate(() => { window.obtBeforeReload = 1; });
      releaseFirst(); await idle(p); await p.waitForTimeout(1500);
      check('an old page\'s 422 does not reload the new page', await p.evaluate(() => window.obtBeforeReload === 1));
      await p.unroute('**/obt/home/layout/lab');
      // (b) an overlapping re-read that lists a different set of blocks (Equipment turned off meanwhile) reloads the page
      await reset(p, 'lab'); await openLab(p);
      let releaseMove; const moveHeld = new Promise((s) => { releaseMove = s; }); let heldMove = false;
      await p.route('**/obt/home/layout/lab', async (r) => {
        if (r.request().method() === 'PATCH' && !heldMove) { heldMove = true; await moveHeld; return r.continue(); }
        if (r.request().method() === 'GET') return r.fulfill({ contentType: 'application/json', body: JSON.stringify({ order: ['quick', 'needs_action', 'low_stock', 'used', 'dates'] }) });
        return r.continue();
      });
      await grip(p, 'lab', 'used').click(); await p.locator('[data-obt-layout-panel] button', { hasText: 'Move to start' }).click();
      await tab(p, 'Home'); await tab(p, 'Lab'); // mounts overlapping the held save
      await p.evaluate(() => { window.obtBeforeReload = 1; });
      // from now on the server renders the Lab without Equipment (bookings turned off), as the re-read says
      await p.route(/\/obt\/home\/lab$/, async (r) => {
        const res = await r.fetch(); const html = (await res.text()).replace(/<section data-obt="equipment"[\s\S]*?<\/section>/, '');
        await r.fulfill({ response: res, body: html });
      });
      const reloaded = p.waitForEvent('load', { timeout: 15000 }).then(() => true, () => false);
      releaseMove();
      check('a re-read with a different set of blocks reloads the page', await reloaded && await p.evaluate(() => !window.obtBeforeReload));
      await p.locator('[data-obt-layout-container] [data-obt-layout-handle]').first().waitFor();
      check('… and the reloaded page no longer shows Equipment', !(await domIds(p, 'lab')).includes('equipment'), await domIds(p, 'lab'));
      await p.unroute(/\/obt\/home\/lab$/);
      await p.unroute('**/obt/home/layout/lab');
      await reset(p, 'lab');
    });

    await step('touch code path (SortableJS fallback): a drop in place saves nothing, a move saves once', async () => {
      const fctx = await context();
      await fctx.addInitScript(() => { window.obtHomeLayoutForceFallback = true; });
      const f = await fctx.newPage(); f.on('pageerror', (e) => errors.push(`[${current}] ${e.message}`));
      await f.goto(`${BASE}/users/sign_in`);
      await f.fill('input[name="user[email]"]', d.email); await f.fill('input[name="user[password]"]', d.password);
      await Promise.all([f.waitForURL((u) => !/sign_in/.test(String(u))), f.click('[type=submit]')]);
      await openHome(f); await reset(f, 'home'); await openHome(f);
      const sent = [];
      f.on('request', (r) => { if (r.method() === 'PATCH' && r.url().includes('/obt/home/layout/')) sent.push(r.url()); });
      const g = await grip(f, 'home', 'recent_work').boundingBox();
      await f.mouse.move(g.x + 10, g.y + 10); await f.mouse.down(); await f.mouse.move(g.x + 40, g.y + 40, { steps: 6 });
      const ghost = await f.evaluate(() => { const g = document.querySelector('.dashboard-container > .sortable-fallback'); return g ? getComputedStyle(g).backgroundColor : null; });
      check('the fallback drag image is a styled card inside the dashboard', ghost && ghost !== 'rgba(0, 0, 0, 0)', ghost);
      await f.mouse.move(g.x + 10, g.y + 10, { steps: 6 }); await f.mouse.up(); await f.waitForTimeout(800);
      check('drop in place: no PATCH, order unchanged', sent.length === 0 && JSON.stringify(await domIds(f, 'home')) === JSON.stringify(HOME), [sent.length, await domIds(f, 'home')]);
      await drag(f, 'home', 'calendar', 'recent_work'); await idle(f);
      check('a fallback move saves once', sent.length === 1 && (await domIds(f, 'home')).indexOf('calendar') > (await domIds(f, 'home')).indexOf('recent_work'), [sent.length, await domIds(f, 'home')]);
      // the held re-read during a fallback drag: nothing moves during the drag; a drop in place applies the held order, no PATCH
      await reset(f, 'home'); await openHome(f);
      let rp; let rg; const hp = new Promise((s) => { rp = s; }); const hg = new Promise((s) => { rg = s; }); let once = false;
      await f.route('**/obt/home/layout/home', async (r) => {
        if (r.request().method() === 'PATCH' && !once) { once = true; await hp; }
        if (r.request().method() === 'GET') await hg;
        await r.continue();
      });
      await grip(f, 'home', 'current_tasks').click(); await f.locator('[data-obt-layout-panel] button', { hasText: 'Move to end' }).click();
      await tab(f, 'Lab'); await tab(f, 'Home');
      rp(); await f.waitForTimeout(800); // saved; the re-read GET is held
      await reset(f, 'home'); // changed elsewhere: the re-read will answer the default order
      const before = sent.length;
      const h = await grip(f, 'home', 'recent_work').boundingBox();
      await f.mouse.move(h.x + 10, h.y + 10); await f.mouse.down(); await f.mouse.move(h.x + 40, h.y + 40, { steps: 6 });
      const during = await domIds(f, 'home');
      rg();
      await f.waitForFunction(() => window.obtHomeLayout.mounts.some((m) => m.held), null, { timeout: 15000 }); // answered during the drag
      check('fallback: no rearranging during the drag', JSON.stringify(await domIds(f, 'home')) === JSON.stringify(during), [during, await domIds(f, 'home')]);
      await f.mouse.move(h.x + 10, h.y + 10, { steps: 6 }); await f.mouse.up(); await f.waitForTimeout(800);
      check('fallback: the drop in place applies the held order and sends no PATCH', JSON.stringify(await domIds(f, 'home')) === JSON.stringify(HOME) && sent.length === before, [await domIds(f, 'home'), sent.length - before]);
      await f.unroute('**/obt/home/layout/home');
      await fctx.close();
    });

    await step('Home -> Lab -> Back, one drop = one PATCH; pack run twice keeps one queue', async () => {
      // its own tab, so no drag state from the steps above can linger
      const q = await ctx.newPage(); q.on('pageerror', (e) => errors.push(`[${current}] ${e.message} @ ${(e.stack || '').split('\n').slice(1, 3).join(' < ')}`));
      const sent = [];
      q.on('request', (r) => { if (r.method() === 'PATCH' && r.url().includes('/obt/home/layout/')) sent.push(r.url()); });
      await openHome(q); await reset(q, 'home'); await openHome(q);
      await q.evaluate(() => { document.querySelector('.dashboard-container').dataset.obtStamp = 'old'; });
      await tab(q, 'Lab');
      await back(q);
      check('Back fetched the page (no Turbolinks snapshot)', await q.evaluate(() => !document.querySelector('.dashboard-container').dataset.obtStamp));
      const singletons = await q.evaluate(() => ({ handlers: window.obtUnloadHandlers, mounts: window.obtHomeLayout.mounts.length, grips: document.querySelectorAll('[data-obt-layout-handle]').length }));
      check('one beforeunload handler and one mount after several visits', singletons.handlers === 1 && singletons.mounts === 1 && singletons.grips === 4, singletons);
      const count = sent.length;
      await drag(q, 'home', 'calendar', 'recent_work'); // the same move as the first drag test
      await idle(q);
      check('the drop moved the block', (await domIds(q, 'home')).indexOf('calendar') > (await domIds(q, 'home')).indexOf('recent_work'), await domIds(q, 'home'));
      check('one drop sent exactly one PATCH', sent.length - count === 1, sent.length - count);
      await q.close();
    });

    await step('reload while a save is pending shows the leave warning', async () => {
      const p2 = await ctx.newPage(); p2.on('pageerror', (e) => errors.push(`[${current}] ${e.message}`));
      await openHome(p2);
      await p2.route('**/obt/home/layout/home', async (r) => { await new Promise((s) => setTimeout(s, 5000)); await r.continue().catch(() => {}); });
      await grip(p2, 'home', 'current_tasks').click(); await p2.locator('[data-obt-layout-panel] button', { hasText: 'Move later' }).click();
      let dialog = null;
      p2.on('dialog', async (dg) => { dialog = dg.type(); await dg.dismiss(); });
      await p2.close({ runBeforeUnload: true }); await p.waitForTimeout(800);
      check('beforeunload warning while pending', dialog === 'beforeunload', dialog);
      if (!p2.isClosed()) await p2.close();
    });

    await step('two browser tabs: the newer order wins', async () => {
      await reset(p, 'home');
      const a = p; const b = await ctx.newPage(); b.on('pageerror', (e) => errors.push(`[${current}] ${e.message}`));
      await openHome(a); await openHome(b);
      await grip(a, 'home', 'current_tasks').click(); await a.locator('[data-obt-layout-panel] button', { hasText: 'Move to end' }).click(); await idle(a);
      await grip(b, 'home', 'activity_heatmap').click(); await b.locator('[data-obt-layout-panel] button', { hasText: 'Move to start' }).click(); await idle(b);
      const bOrder = await domIds(b, 'home');
      await tab(a, 'Lab');
      await tab(a, 'Home');
      check('tab A shows tab B\'s newer order', JSON.stringify(await domIds(a, 'home')) === JSON.stringify(bOrder), [bOrder, await domIds(a, 'home')]);
      await b.close();
    });

    await step('first in-app visit without the pack loaded shows the grips', async () => {
      const p3 = await ctx.newPage(); p3.on('pageerror', (e) => errors.push(`[${current}] ${e.message}`));
      await p3.goto(`${BASE}/projects`, { waitUntil: 'load' }); await p3.waitForTimeout(1500);
      const loaded = await p3.evaluate(() => !!window.obtHomeLayout);
      await afterLoad(p3, () => p3.evaluate(() => window.Turbolinks.visit('/obt/home/lab')));
      // the pack is a new script on this visit: it mounts once it has loaded
      await p3.locator('[data-obt-layout-container] [data-obt-layout-handle]').first().waitFor({ timeout: 10000 }).catch(() => {});
      const labGrips = await p3.locator('[data-obt-layout-container] [data-obt-layout-handle]').count();
      await p3.goto(`${BASE}/projects`, { waitUntil: 'load' }); await p3.waitForTimeout(1500);
      await afterLoad(p3, () => p3.evaluate(() => window.Turbolinks.visit('/?home=all')));
      await p3.locator('.dashboard-container [data-obt-layout-handle]').first().waitFor({ timeout: 10000 }).catch(() => {});
      const homeGrips = await p3.locator('.dashboard-container [data-obt-layout-handle]').count();
      check('pack not loaded before', !loaded);
      check('grips on the first in-app visit (Lab 6, Home 4)', labGrips === 6 && homeGrips === 4, [labGrips, homeGrips]);
      await p3.close();
    });

    await step('Lab grid breakpoints and wrapping', async () => {
      await reset(p, 'lab'); await openLab(p);
      const at = async (width) => p.evaluate((w) => {
        const wrap = document.querySelector('.obt-lab-cards-wrap');
        wrap.style.width = w ? `${w}px` : '';
        const grid = document.querySelector('.obt-lab-cards');
        const tracks = getComputedStyle(grid).gridTemplateColumns.split(' ').length;
        const span = (id) => { const e = document.querySelector(`[data-obt-layout-id="${id}"]`); return Math.round(e.getBoundingClientRect().width); };
        return { tracks, quick: span('quick'), equipment: span('equipment'), low: span('low_stock'), grid: Math.round(grid.getBoundingClientRect().width) };
      }, width);
      const w719 = await at(719); const w721 = await at(721); const w1099 = await at(1099); const w1101 = await at(1101);
      info.lab = { w719, w721, w1099, w1101 };
      check('below 720 px: one track, every card full width', w719.tracks === 1 && w719.low === w719.grid && w719.equipment === w719.grid, w719);
      check('from 720 px: two tracks, Equipment spans both, others one', w721.tracks === 2 && w721.equipment === w721.grid && w721.low < w721.grid * 0.6, w721);
      check('below 1100 px: still two tracks', w1099.tracks === 2, w1099);
      check('from 1100 px: three tracks, Quick full row', w1101.tracks === 3 && w1101.quick === w1101.grid && w1101.low < w1101.grid * 0.4, w1101);
      await at(null);
      const page1400 = await p.evaluate(() => {
        const rows = {};
        document.querySelectorAll('.obt-lab-cards > [data-obt-layout-id]').forEach((e) => { const t = Math.round(e.getBoundingClientRect().top); rows[t] = (rows[t] || 0) + 1; });
        const wrapper = document.querySelector('.obt-home');
        const cells = [...document.querySelectorAll('[data-obt-layout-id="low_stock"] tbody td:first-child a')];
        // no text runs past its cell into the next column (any card)
        const spill = [...document.querySelectorAll('.obt-lab-cards td, .obt-lab-cards th')].filter((c) => c.scrollWidth > c.clientWidth + 1).map((c) => c.innerText.slice(0, 30));
        // a short word such as "Chondrocyte" is never split: words that fit their column stay whole
        const split = [...document.querySelectorAll('.obt-lab-cards td a')].filter((a) => {
          const range = document.createRange(); const node = a.firstChild; if (!node) return false;
          const re = /[^\s-]+/g; let m; while ((m = re.exec(node.textContent))) { // a break after a hyphen is a normal line break
            range.setStart(node, m.index); range.setEnd(node, m.index + m[0].length);
            const tops = new Set([...range.getClientRects()].filter((r) => r.width > 1).map((r) => Math.round(r.top))); // empty line-end boxes do not count
            if (tops.size > 1 && m[0].length <= 12) return true;
          } return false;
        }).map((a) => a.innerText.slice(0, 30));
        return { maxPerRow: Math.max(...Object.values(rows)), overflow: wrapper.scrollWidth - wrapper.clientWidth,
                 wraps: cells.some((a) => a.getBoundingClientRect().height > 30), spill, split };
      });
      info.lab1400 = page1400;
      check('1400 px: at least three cards share a row', page1400.maxPerRow >= 3, page1400);
      check('1400 px: the cards add no horizontal overflow', page1400.overflow <= 0, page1400);
      check('long names wrap', page1400.wraps, page1400);
      check('no text runs into the next column', page1400.spill.length === 0, page1400.spill);
      check('words that fit their column are not split', page1400.split.length === 0, page1400.split);
    });

    await step('heatmap card width', async () => {
      await reset(p, 'home');
      await p.route('**/obt/activity_heatmap?*', (r) => r.fulfill({ contentType: 'application/json', body: JSON.stringify({ from: '2026-01-04', to: '2027-01-09', days: { '2027-01-02': [40, 4] } }) }));
      await p.route('**/obt/activity_heatmap/day?*', (r) => r.fulfill({ contentType: 'application/json', body: JSON.stringify({ tasks: Array.from({ length: 40 }, (_, i) => ({ name: `QA task ${i + 1}`, url: '#' })), hidden: 0 }) }));
      await openHome(p); await p.waitForTimeout(1200);
      const measure = () => p.evaluate(() => {
        const card = document.querySelector('.obt-heatmap-widget'); const grid = card.querySelector('.obt-heatmap-grid'); const scroll = card.querySelector('.obt-heatmap-scroll');
        return { card: Math.round(card.getBoundingClientRect().width), grid: Math.round(grid.getBoundingClientRect().width), inner: scroll.scrollWidth - scroll.clientWidth };
      });
      const lastLabel = await p.evaluate(() => {
        const labels = [...document.querySelectorAll('.obt-heatmap-grid .obt-heatmap-label')].filter((l) => l.style.gridRow === '1');
        const last = labels[labels.length - 1];
        return last ? { text: last.textContent, column: last.style.gridColumn, rtl: last.style.direction === 'rtl' } : null;
      });
      check('the month label "Jan" sits in the last week column, extending inward', lastLabel && /Jan/.test(lastLabel.text) && lastLabel.column.startsWith('54') && lastLabel.rtl, lastLabel);
      const m = await measure();
      check('card width ≈ year grid + padding, no inner scrollbar (range ending with a January label)', Math.abs(m.card - (m.grid + 32)) <= 6 && m.inner <= 0, m);
      await p.locator('.obt-heatmap-grid button.obt-heatmap-cell').first().click(); await p.waitForTimeout(800);
      const m2 = await measure();
      check('after opening a busy day: still no inner scrollbar', m2.inner <= 0, m2);
      const list = await p.evaluate(() => { const ul = document.querySelector('.obt-heatmap-day ul'); return ul && { across: ul.scrollWidth - ul.clientWidth, down: ul.scrollHeight - ul.clientHeight }; });
      check('the busy day list scrolls down, never sideways', list && list.across <= 0 && list.down > 0, list);
      const narrow = await p.evaluate(() => {
        document.querySelector('.dashboard-container').style.width = '700px';
        const card = document.querySelector('.obt-heatmap-widget'); const scroll = card.querySelector('.obt-heatmap-scroll');
        const r = { card: Math.round(card.getBoundingClientRect().width), slot: 700, inner: scroll.scrollWidth - scroll.clientWidth };
        document.querySelector('.dashboard-container').style.width = '';
        return r;
      });
      check('narrower than the cap: full width, the grid scrolls inside', narrow.card <= 700 && narrow.inner > 0, narrow);
      await p.unroute('**/obt/activity_heatmap?*'); await p.unroute('**/obt/activity_heatmap/day?*');
      await p.screenshot({ path: `${SHOTS}/home-layout-home-light.png` });
      await openLab(p); await p.screenshot({ path: `${SHOTS}/home-layout-lab-light.png`, fullPage: true });
    });
  } catch (e) { failures.push(`exception: ${e.message.split('\n')[0]}`); } finally { if (ctx) await ctx.close().catch(() => {}); }

  // light and dark: legible grip, focus ring, sticky table header, drag state
  for (const scheme of ['light', 'dark']) {
    let c;
    await step(`colours (${scheme})`, async () => {
      c = await context({ colorScheme: scheme });
      const p = await signIn(c);
      // follow the system theme (a saved Light or Dark choice would win over the browser's scheme)
      await p.evaluate(async () => {
        const token = document.querySelector('meta[name="csrf-token"]').content;
        await fetch('/user_settings/theme', { method: 'PATCH', headers: { 'Content-Type': 'application/json', 'X-CSRF-Token': token }, body: JSON.stringify({ user_setting: { value: { mode: 'system' } } }) });
      });
      await openLab(p);
      await grip(p, 'lab', 'low_stock').focus();
      const m = await p.evaluate(() => {
        const rgb = (s) => (s.match(/[\d.]+/g) || []).slice(0, 4).map(Number);
        const lum = ([r, g, b]) => { const f = (v) => { v /= 255; return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; }; return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b); };
        const ratio = (a, b) => { const [x, y] = [lum(rgb(a)), lum(rgb(b))].sort((m, n) => n - m); return (x + 0.05) / (y + 0.05); };
        const card = document.querySelector('[data-obt-layout-id="low_stock"]');
        const bg = getComputedStyle(card).backgroundColor;
        const g = document.activeElement; const gs = getComputedStyle(g);
        const th = card.querySelector('thead th'); const ths = getComputedStyle(th);
        return { dark: document.documentElement.hasAttribute('data-obt-dark'), bg, grip: ratio(gs.color, bg), ring: ratio(gs.outlineColor, bg), ringWidth: gs.outlineWidth,
                 thOpaque: rgb(ths.backgroundColor)[3] !== 0 && ths.backgroundColor !== 'rgba(0, 0, 0, 0)', thSame: ths.backgroundColor === bg, thText: ratio(ths.color, bg) };
      });
      info[`colours_${scheme}`] = m;
      check(`${scheme}: theme as asked`, m.dark === (scheme === 'dark'), m);
      check(`${scheme}: grip icon contrast >= 3`, m.grip >= 3, m);
      check(`${scheme}: focus ring visible, contrast >= 3`, m.ringWidth !== '0px' && m.ring >= 3, m);
      check(`${scheme}: sticky header opaque, card colour, text >= 4.5`, m.thOpaque && m.thSame && m.thText >= 4.5, m);
      // drag state
      const from = await grip(p, 'lab', 'used').boundingBox();
      await p.mouse.move(from.x + 10, from.y + 10); await p.mouse.down(); await p.mouse.move(from.x + 80, from.y + 120, { steps: 8 });
      const chosen = await p.evaluate(() => { const e = document.querySelector('.obt-layout-chosen'); return e ? getComputedStyle(e).boxShadow : null; });
      await p.mouse.up();
      check(`${scheme}: drag state visible`, chosen && chosen !== 'none', chosen);
      await openHome(p);
      await p.screenshot({ path: `${SHOTS}/home-layout-home-${scheme}.png` });
      await openLab(p); await p.screenshot({ path: `${SHOTS}/home-layout-lab-${scheme}.png`, fullPage: true });
    });
    if (c) await c.close().catch(() => {});
  }
  const real = errors.filter((e) => !/unload is not allowed/.test(e));
  if (real.length) { info.pageErrors = real.slice(0, 5); failures.push(`page errors: ${real.slice(0, 2).join(' | ')}`); }
  return { failures, info };
}
