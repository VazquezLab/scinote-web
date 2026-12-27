// SPDX-License-Identifier: MPL-2.0
// Navigator opener state check (bugs-codex/navigator-opener-omits-expanded-state.md): the task header's "Open navigator" button
// exposes aria-expanded (in sync with core's .sci--layout[data-navigator-collapsed] on every open/close path, on load, after
// Turbolinks renders) and aria-controls pointing at the Navigator pane; Enter/Space/Escape/Close keep their focus behaviour.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`. It opens and closes its own browser context
// and returns a JSON report whose `failures` array must be empty. It CHANGES the signed-in user's saved navigator state (core's
// per-user setting), so sign in as a disposable synthetic user with a task of its own, not as a shared account. (Rewriting the
// page HTML with route.fulfill instead does not work: Chromium then blocks the page's own assets as a private-network request.)
// Sign-in as in narrow_viewports_check.js (PASSWORD_FILE is served by route.fulfill, never shown in the report).
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'obt-navtest@example.invalid';   // disposable synthetic user
  const PASSWORD_FILE = null;               // set to the local file with that user's password
  const TASK = '/modules/233';              // a task that user can view
  const OTHER = ['activities', 'archive', 'results', 'repositories', 'my_module_reports'];
  const failures = [];
  const report = {};
  const fail = (m) => failures.push(m);
  const eq = (tag, got, want) => { if (got !== want) fail(`${tag}: ${JSON.stringify(got)} != ${JSON.stringify(want)}`); };
  if (!PASSWORD_FILE) return { failures: ['PASSWORD_FILE not set'] };

  const ctx = await page.context().browser().newContext({ viewport: { width: 1366, height: 800 } });
  const errors = [];
  try {
    await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: PASSWORD_FILE, contentType: 'text/plain' }));

    const p = await ctx.newPage();
    p.on('pageerror', (e) => errors.push(`${e.message} @ ${String(e.stack || '').split('\n').slice(1, 4).join(' < ').trim()}`));
    await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
    await p.evaluate(async (email) => {
      document.querySelector('#user_email').value = email;
      document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim();
    }, EMAIL);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    if (p.url().includes('/users/sign_in')) return { failures: ['sign-in failed'] };

    const state = () => p.evaluate(() => {
      const L = document.querySelector('.sci--layout');
      const b = document.querySelector('button.sci--layout--navigator-open');
      const a = document.activeElement;
      return { collapsed: L && L.getAttribute('data-navigator-collapsed'), expanded: b && b.getAttribute('aria-expanded'),
        controls: b && b.getAttribute('aria-controls'), shown: !!(b && b.offsetParent),
        active: a === b ? 'opener' : (a && a.classList.contains('sci-navigator-close') ? 'close' : (a && a.tagName)),
        atFocus: window.__chkAtFocus || null, scripts: document.querySelectorAll('script[src*="float-nav.js"]').length,
        installed: !!window.__obtFloatNav };
    });
    // the opener's aria-expanded at the moment it receives focus (what a screen reader announces)
    const watchFocus = () => p.evaluate(() => {
      window.__chkAtFocus = null;
      const b = document.querySelector('button.sci--layout--navigator-open');
      b.addEventListener('focus', () => { window.__chkAtFocus = b.getAttribute('aria-expanded'); });
    });
    const settle = () => p.waitForTimeout(400);
    // core's per-user saved state (what the server renders on the next page load)
    const setSaved = (st) => p.evaluate(async (open) => {
      const t = document.querySelector('meta[name="csrf-token"]').content;
      const r = await fetch('/navigations/navigator_state', { method: 'POST', headers: { 'X-CSRF-Token': t,
        'Content-Type': 'application/x-www-form-urlencoded' }, body: `state=${open ? 'open' : 'collapsed'}` });
      if (!r.ok) throw new Error(`navigator_state ${r.status}`);
    }, st === 'open');
    const axButton = async () => {
      const cdp = await ctx.newCDPSession(p);
      const { nodes } = await cdp.send('Accessibility.getFullAXTree');
      await cdp.detach();
      const n = nodes.find((x) => x.role && x.role.value === 'button' && x.name && x.name.value === 'Open navigator' && !x.ignored);
      if (!n) return null;
      const props = Object.fromEntries((n.properties || []).map((x) => [x.name, x.value.value !== undefined ? x.value.value : (x.value.relatedNodes || []).length]));
      return { expanded: props.expanded, controlsRelation: props.controls || 0 };
    };

    // 1. Reported reproduction (cold load, closed) at several widths: Enter / Escape, Space / Close navigator, mouse + core close icon.
    for (const [w, h] of [[1366, 800], [800, 700], [1920, 1080]]) {
      await p.setViewportSize({ width: w, height: h });
      await setSaved('closed');
      await p.goto(BASE + TASK + '/protocols', { waitUntil: 'load' });
      await settle();
      const tag = `protocols @${w}`;
      let s = await state();
      report[tag] = { closed: s };
      eq(`${tag} closed aria-expanded`, s.expanded, 'false');
      eq(`${tag} closed shown`, s.shown, true);
      eq(`${tag} aria-controls`, s.controls, 'obtNavigatorPane');
      eq(`${tag} float-nav.js includes`, s.scripts, 1);
      eq(`${tag} aria-controls target is the pane`, await p.evaluate(() => document.getElementById('obtNavigatorPane') === document.querySelector('.sci--layout-navigation-navigator')), true);
      eq(`${tag} core '+ h1' rule still matches`, await p.evaluate(() => !!document.querySelector('.sci--layout--navigator-open + h1')
        && getComputedStyle(document.querySelector('.sci--layout--navigator-open + h1')).maxWidth !== 'none'), true);
      const ax = await axButton();
      report[tag].ax = ax;
      eq(`${tag} AX expanded`, ax && ax.expanded, false);

      await p.locator('button.sci--layout--navigator-open').focus();
      await p.keyboard.press('Enter'); await settle();
      s = await state(); report[tag].afterEnter = s;
      eq(`${tag} Enter: collapsed`, s.collapsed, 'false'); eq(`${tag} Enter: aria-expanded`, s.expanded, 'true'); eq(`${tag} Enter: focus`, s.active, 'close');
      await watchFocus();
      await p.keyboard.press('Escape'); await settle();
      s = await state(); report[tag].afterEscape = s;
      eq(`${tag} Escape: collapsed`, s.collapsed, 'true'); eq(`${tag} Escape: focus`, s.active, 'opener');
      eq(`${tag} Escape: aria-expanded at focus`, s.atFocus, 'false'); eq(`${tag} Escape: aria-expanded`, s.expanded, 'false');

      await p.keyboard.press(' '); await settle();
      s = await state(); report[tag].afterSpace = s;
      eq(`${tag} Space: aria-expanded`, s.expanded, 'true'); eq(`${tag} Space: focus`, s.active, 'close');
      await watchFocus();
      await p.keyboard.press('Enter'); await settle();          // on the focused "Close navigator" button
      s = await state(); report[tag].afterCloseButton = s;
      eq(`${tag} Close button: collapsed`, s.collapsed, 'true'); eq(`${tag} Close button: focus`, s.active, 'opener');
      eq(`${tag} Close button: aria-expanded at focus`, s.atFocus, 'false'); eq(`${tag} Close button: aria-expanded`, s.expanded, 'false');

      await p.locator('button.sci--layout--navigator-open').click({ timeout: 5000 }); await settle();
      s = await state(); report[tag].afterMouseOpen = s;
      eq(`${tag} mouse open`, s.expanded, 'true');
      await p.locator('.sci--layout-navigation-navigator .navigator-container .sn-icon-close').click({ timeout: 5000 }); await settle();
      s = await state();
      eq(`${tag} core close icon: collapsed`, s.collapsed, 'true'); eq(`${tag} core close icon: aria-expanded`, s.expanded, 'false');
    }
    await p.setViewportSize({ width: 1366, height: 800 });

    // 2. Saved state open on a cold load; direct loads of the other task pages (both states) with toggles there.
    await setSaved('open');
    await p.goto(BASE + TASK + '/protocols', { waitUntil: 'load' }); await settle();
    let s = await state(); report.savedOpen = s;
    eq('saved open: collapsed', s.collapsed, 'false'); eq('saved open: aria-expanded', s.expanded, 'true'); eq('saved open: opener hidden', s.shown, false);
    report.pages = {};
    for (const name of OTHER) {
      for (const st of ['open', 'closed']) {
        await setSaved(st);
        const resp = await p.goto(BASE + `${TASK}/${name}`, { waitUntil: 'load' });
        if (resp.status() !== 200) { report.pages[name] = `HTTP ${resp.status()} (not verifiable here)`; break; }
        await settle();
        s = await state();
        const tag = `${name} direct ${st}`;
        report.pages[tag] = s;
        eq(`${tag}: aria-expanded`, s.expanded, st === 'open' ? 'true' : 'false'); eq(`${tag}: script`, s.scripts, 1);
        await p.evaluate((c) => window.navigatorContainer.toggleNavigatorState(c), st === 'open'); await settle();
        eq(`${tag}: after toggle`, (await state()).expanded, st === 'open' ? 'false' : 'true');
      }
    }

    // 3. Turbolinks: first entry from a page without the script (saved open), then task -> task visits with toggles; keyboard open.
    //    visit() resolves on turbolinks:load, i.e. after the new page is rendered (the URL changes earlier).
    const visit = (u) => p.evaluate((url) => new Promise((res) => {
      document.addEventListener('turbolinks:load', () => res(), { once: true });
      window.Turbolinks.visit(url);
    }), u);
    await p.goto(BASE + '/dashboard', { waitUntil: 'load' }); await settle();
    eq('dashboard has no float-nav', (await state()).installed, false);
    await setSaved('open');
    await visit(TASK + '/protocols');
    await p.waitForFunction(() => window.__obtFloatNav, null, { timeout: 20000 }); await settle();
    s = await state(); report.firstEntry = s;
    eq('first Turbolinks entry (saved open): aria-expanded', s.expanded, 'true');
    await p.evaluate(() => window.navigatorContainer.toggleNavigatorState(true)); await settle();
    eq('first entry, closed by core', (await state()).expanded, 'false');
    await visit(TASK + '/activities'); await settle();
    eq('Turbolinks -> activities (closed)', (await state()).expanded, 'false');
    await p.evaluate(() => window.navigatorContainer.toggleNavigatorState(false)); await settle();
    eq('activities toggled open', (await state()).expanded, 'true');
    await setSaved('closed');
    await visit(TASK + '/protocols'); await settle();
    s = await state();
    eq('Turbolinks -> protocols (closed)', s.expanded, 'false');
    await p.locator('button.sci--layout--navigator-open').focus();
    await p.keyboard.press('Enter'); await settle();
    s = await state(); report.turbolinksKeyboard = s;
    eq('after Turbolinks: Enter focus', s.active, 'close'); eq('after Turbolinks: Enter aria-expanded', s.expanded, 'true');
    await p.keyboard.press('Escape'); await settle();
    eq('after Turbolinks: Escape', (await state()).expanded, 'false');

    // 4. The turbolinks:render listener on its own: a saved-open advance visit. turbolinks:before-render shows the new body's opener at
    //    its markup "false"; a test listener registered after float-nav's records the value in the turbolinks:render event of the SAME
    //    synchronous render. The re-run external float-nav.js cannot have executed in between (dynamically inserted external scripts
    //    run in a later task) and the attribute observer does not fire on body insertion, so "true" there comes from the render
    //    listener. (Core sets turbolinks-cache-control, so advance visits show no cache preview; snapshots are only used by
    //    restoration visits, checked next.)
    const tc = await p.evaluate(() => (document.querySelector('meta[name="turbolinks-cache-control"]') || {}).content || null);
    report.turbolinksCacheControl = tc;
    await setSaved('open');
    await p.evaluate(() => {
      window.__chkRenders = [];
      window.__chkBefore = [];
      document.addEventListener('turbolinks:before-render', (e) => {
        const b = e.data.newBody.querySelector('button.sci--layout--navigator-open');
        window.__chkBefore.push(b && b.getAttribute('aria-expanded'));
      });
      document.addEventListener('turbolinks:render', () => {
        const b = document.querySelector('button.sci--layout--navigator-open');
        window.__chkRenders.push({ preview: document.documentElement.hasAttribute('data-turbolinks-preview'),
          collapsed: document.querySelector('.sci--layout').getAttribute('data-navigator-collapsed'), expanded: b && b.getAttribute('aria-expanded') });
      });
    });
    await p.evaluate((u) => window.Turbolinks.visit(u), TASK + '/activities');
    await p.waitForFunction(() => window.__chkRenders.some((x) => !x.preview), null, { timeout: 20000 });
    const renders = await p.evaluate(() => window.__chkRenders);
    const before = await p.evaluate(() => window.__chkBefore);
    report.renders = renders; report.beforeRender = before;
    eq('new body before render: opener markup value', before[before.length - 1], 'false');
    const fin = renders.find((x) => !x.preview);
    eq('final render: collapsed', fin && fin.collapsed, 'false');
    eq('final render: aria-expanded at turbolinks:render', fin && fin.expanded, 'true');
    await settle();
    eq('final render after script: aria-expanded', (await state()).expanded, 'true');

    // 5. Restoration visit (Back) shows the cached snapshot: its opener must match the snapshot's own state.
    await visit(TASK + '/protocols'); await settle();
    await p.evaluate(() => window.navigatorContainer.toggleNavigatorState(true)); await settle();   // saved: closed now
    await p.evaluate(() => { window.__chkRenders = []; });
    await p.evaluate(() => new Promise((res) => { document.addEventListener('turbolinks:load', () => res(), { once: true }); history.back(); }));
    await settle();
    s = await state(); report.restored = { s, renders: await p.evaluate(() => window.__chkRenders) };
    eq('restoration: aria-expanded matches the restored state', s.expanded, s.collapsed === 'true' ? 'false' : 'true');
    for (const r of report.restored.renders) eq('restoration render event: consistent', r.expanded, r.collapsed === 'true' ? 'false' : 'true');
    // core's own Vue mounts throw on some Turbolinks task-to-task visits (also with float-nav.js blocked); only ours count
    report.pageErrors = errors;
    const ours = errors.filter((e) => e.includes('float-nav.js'));
    if (ours.length) fail(`float-nav.js errors: ${ours.join(' | ')}`);
  } catch (e) {
    fail(`exception: ${String(e.message).split('\n')[0]}`);
  } finally { await ctx.close(); }
  return { failures, report };
}
