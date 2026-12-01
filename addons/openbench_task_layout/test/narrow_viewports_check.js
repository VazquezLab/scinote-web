// SPDX-License-Identifier: MPL-2.0
// Narrow-viewport regression check (app/overrides/layouts/narrow_viewports.rb; bugs-codex/auth-forms-overflow-narrow-viewports.md).
// Run against a TEST instance with the Playwright MCP: browser_run_code_unsafe with this file as `filename`. It opens and closes
// its own browser contexts and returns a JSON report whose `failures` array must be empty. Run it after every core upgrade: it
// also checks the core hooks the CSS depends on (see the header of narrow_viewports.rb).
//
// Signed-in checks need the admin password. Set PASSWORD_FILE to a local file that holds it: the file is served to the page by
// route.fulfill and filled in inside the page, so the value never appears in the report or in tool arguments. Leave it null to
// run the signed-out checks only. The signed-in session is kept in memory (storageState object), never written to disk.
async (page) => {
  const BASE = 'http://127.0.0.1:3200';
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;
  const TASK = '/modules/3/protocols';
  const TABLE_PAGES = ['/projects', '/projects/1/experiments', '/repositories', '/repositories/65', '/protocols', '/reports',
    '/storage_locations'];
  const AUTH_PAGES = ['/users/sign_in', '/users/password/new', '/users/password/edit?reset_password_token=x', '/users/unlock/new',
    '/users/confirmation/new', '/users/sign_in?simple_sign_in=true'];
  const SIZES = [[320, 568], [390, 844], [844, 390], [768, 1024], [1366, 768], [1920, 1080]];
  const browser = page.context().browser();
  const failures = [];
  const report = { auth: [], dashboard: [], toolbar: [], task: [] };
  const fail = (msg) => failures.push(msg);
  const ctxFor = (w, h, state) => browser.newContext({ viewport: { width: w, height: h }, isMobile: w < 900, hasTouch: w < 900,
    ...(state ? { storageState: state } : {}) });

  // 1. Signed-out auth pages fit, autofocus does not pan, the logo/home link is visible.
  for (const [w, h] of SIZES) {
    const ctx = await ctxFor(w, h);
    try {
      const p = await ctx.newPage();
      for (const path of AUTH_PAGES) {
        await p.goto(BASE + path, { waitUntil: 'load' });
        await p.waitForTimeout(300);
        const m = await p.evaluate(() => {
          const logo = document.querySelector('.sci--layout-navigation-top a[href="/"], nav.navbar-sign-in-halt #logo');
          const form = document.querySelector('form#new_user, form#edit_user, form.new_user, form.edit_user, .sign-in-container form, form');
          const a = document.activeElement;
          return { sw: document.documentElement.scrollWidth, iw: innerWidth, sx: scrollX, bodyMin: getComputedStyle(document.body).minWidth,
            logoLeft: logo ? Math.round(logo.getBoundingClientRect().left) : null,
            formL: form ? Math.round(form.getBoundingClientRect().left) : null, formR: form ? Math.round(form.getBoundingClientRect().right) : null,
            active: a && a !== document.body ? (a.id || a.name || a.tagName) : null };
        });
        report.auth.push({ w, h, path, ...m });
        const tag = `auth ${path} @${w}x${h}`;
        if (m.sw > m.iw) fail(`${tag}: scrollWidth ${m.sw} > ${m.iw}`);
        if (m.sx !== 0) fail(`${tag}: scrollX ${m.sx}`);
        if (m.logoLeft === null || m.logoLeft < 0) fail(`${tag}: logo left ${m.logoLeft}`);
        if (m.formL === null || m.formL < 0 || m.formR > m.iw) fail(`${tag}: form ${m.formL}-${m.formR}`);
      }
    } finally { await ctx.close(); }
  }

  if (!PASSWORD_FILE) return { failures, report, note: 'PASSWORD_FILE not set: signed-in checks skipped' };

  // Sign in once; reuse the session (in memory) for every width.
  let state;
  {
    const ctx = await ctxFor(1366, 768);
    try {
      await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: PASSWORD_FILE, contentType: 'text/plain' }));
      const p = await ctx.newPage();
      await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
      await p.evaluate(async (email) => {
        document.querySelector('#user_email').value = email;
        document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim();
      }, EMAIL);
      await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
      if (p.url().includes('/users/sign_in')) { fail('sign-in failed'); return { failures, report }; }
      state = await ctx.storageState();
    } finally { await ctx.close(); }
  }

  for (const [w, h] of SIZES) {
    const ctx = await ctxFor(w, h, state);
    try {
      const p = await ctx.newPage();
      // 2. Signed-in pages never match the signed-out reset; core's minimum width stays.
      await p.goto(BASE + '/dashboard', { waitUntil: 'load' });
      const d = await p.evaluate(() => ({ authMatch: !!document.querySelector('.sci--layout[data-left-navigation-collapsed="true"]'),
        bodyMin: getComputedStyle(document.body).minWidth, sw: document.documentElement.scrollWidth }));
      report.dashboard.push({ w, h, ...d });
      if (d.authMatch || !['900px', '1140px'].includes(d.bodyMin)) fail(`dashboard @${w}: authMatch ${d.authMatch} bodyMin ${d.bodyMin}`);

      // 3. Datatable toolbar: every control inside the toolbar and the viewport, no overlaps; left group is the first child.
      for (const path of TABLE_PAGES) {
        await p.goto(BASE + path, { waitUntil: 'load' });
        const tb = p.locator('[data-e2e="e2e-CO-topToolbar"]').first();
        try { await tb.waitFor({ state: 'visible', timeout: 15000 }); } catch { report.toolbar.push({ w, path, toolbar: false }); continue; }
        await p.waitForTimeout(400);
        const m = await p.evaluate(() => {
          const t = document.querySelector('[data-e2e="e2e-CO-topToolbar"]');
          const tr = t.getBoundingClientRect();
          const els = [...t.querySelectorAll('a, button, input')].filter((e) => {
            const r = e.getBoundingClientRect(); return r.width > 0 && r.height > 0 && getComputedStyle(e).visibility !== 'hidden';
          });
          const rs = els.map((e) => e.getBoundingClientRect());
          let overlaps = 0;
          for (let i = 0; i < els.length; i++) for (let j = i + 1; j < els.length; j++) {
            if (els[i].contains(els[j]) || els[j].contains(els[i])) continue;
            const a = rs[i]; const b = rs[j];
            if (a.left < b.right - 0.5 && b.left < a.right - 0.5 && a.top < b.bottom - 0.5 && b.top < a.bottom - 0.5) overlaps++;
          }
          return { tbL: Math.round(tr.left), tbR: Math.round(tr.right), tbH: Math.round(tr.height), iw: innerWidth,
            maxR: Math.round(Math.max(...rs.map((r) => r.right))), minL: Math.round(Math.min(...rs.map((r) => r.left))), n: els.length, overlaps,
            firstChildFlex1: t.firstElementChild && t.firstElementChild.classList.contains('flex-1'), maxWidth: getComputedStyle(t).maxWidth };
        });
        report.toolbar.push({ w, path, ...m });
        const tag = `toolbar ${path} @${w}`;
        if (!m.firstChildFlex1) fail(`${tag}: first element child is not the flex-1 left group (core changed?)`);
        if (w < 900 && (m.maxR > m.tbR + 0.5 || m.tbR > m.iw)) fail(`${tag}: control right ${m.maxR}, toolbar right ${m.tbR}, viewport ${m.iw}`);
        if (m.overlaps) fail(`${tag}: ${m.overlaps} overlapping controls`);
        if (w >= 900 && m.maxWidth !== 'none') fail(`${tag}: max-width ${m.maxWidth} applied at >= 900 px`);
      }

      // 4. Task page: Notes pane and its controls fit below 900 px; side-by-side unchanged above.
      await p.goto(BASE + TASK, { waitUntil: 'load' });
      await p.locator('.obt-notes').waitFor({ state: 'visible', timeout: 15000 });
      // Versions and the editor toolbar appear once the pane has synced (needs the sync server).
      await p.locator('#obt-status:has-text("Synced")').waitFor({ timeout: 20000 }).catch(() => fail(`task @${w}: Notes pane never showed "Synced"`));
      await p.waitForTimeout(500);
      const t = await p.evaluate(() => {
        const pane = document.querySelector('.obt-notes').getBoundingClientRect();
        const btn = (re) => [...document.querySelectorAll('.obt-notes button, .obt-notes label, .obt-notes a')].find((e) => re.test(e.textContent));
        const box = (e) => (e ? { l: Math.round(e.getBoundingClientRect().left), r: Math.round(e.getBoundingClientRect().right) } : null);
        const tools = [...document.querySelectorAll('#obt-toolbar button')].map((e) => e.getBoundingClientRect()).filter((r) => r.width > 0);
        const proto = document.querySelector('.obt-task-side-by-side > .task-section');
        return { iw: innerWidth, paneL: Math.round(pane.left), paneR: Math.round(pane.right), exp: box(btn(/Export \.md/)), imp: box(btn(/Import \.md/)),
          versions: box(btn(/Versions/)), toolsMaxR: tools.length ? Math.round(Math.max(...tools.map((r) => r.right))) : null,
          proto: box(proto) };
      });
      report.task.push({ w, h, ...t });
      if (w < 900) {
        const tag = `task @${w}`;
        if (t.paneR > t.iw) fail(`${tag}: pane right ${t.paneR} > ${t.iw}`);
        for (const k of ['exp', 'imp', 'versions']) if (!t[k] || t[k].r > t.paneR) fail(`${tag}: ${k} ${JSON.stringify(t[k])} outside pane`);
        if (t.toolsMaxR !== null && t.toolsMaxR > t.paneR) fail(`${tag}: toolbar button right ${t.toolsMaxR} > pane ${t.paneR}`);
      }
    } finally { await ctx.close(); }
  }
  return { failures, report };
}
