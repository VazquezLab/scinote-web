// SPDX-License-Identifier: MPL-2.0
// "Create with AI" hidden check (app/overrides/protocols/ai_import_hook.rb, app/views/openbench_task_layout/ai_import/_hook.html.erb).
// For each user (admin and a normal team member from test/ai_import_hidden_fixtures.rb): on /protocols the toolbar's import_ai button
// and on the task page the "Protocol actions" item "Create with AI" are rendered by core but hidden; the rest of the toolbar and the
// menu still show and open; the style survives a Turbolinks round trip; removing only the add-on style shows both again (proves the
// selectors still match what core renders). Read-only: nothing is clicked that changes data. Chromium only here (core and this
// style need CSS :has(); a Firefox/Safari run is still pending).
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`, after setting the constants below.
// USERS: [{ email, passwordFile, task }] (task = a task id whose protocol the user can manage). Passwords are served by
// route.fulfill from the file and filled in inside the page. SHOTS: directory for screenshots (or null). Returns { failures, report }.
async (page) => {
  const BASE = 'http://127.0.0.1:3000';
  const USERS = null;
  const SHOTS = null;
  const failures = [];
  const report = {};
  if (!USERS) return { failures: ['set USERS'] };
  const STYLE = 'style#obt-ai-import-hide';
  const AI_BTN = '[data-e2e="e2e-CO-topToolbar"] [data-e2e="e2e-BT-topToolbar-import_ai"]';
  const MENU_TOGGLE = '[data-e2e="e2e-DD-task-protocol-actions"]';

  for (const u of USERS) {
    const r = (report[u.email] = {});
    const fail = (m) => failures.push(`${u.email}: ${m}`);
    const ctx = await page.context().browser().newContext({ viewport: { width: 1600, height: 1000 } });
    try {
      await ctx.route(BASE + '/__obt_check_pw', (rt) => rt.fulfill({ path: u.passwordFile, contentType: 'text/plain' }));
      const p = await ctx.newPage();
      const pageErrors = [];
      let phase = 'load';
      p.on('pageerror', (e) => pageErrors.push({ phase, error: String(e) }));
      await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
      await p.evaluate(async (email) => {
        document.querySelector('#user_email').value = email;
        document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim();
      }, u.email);
      await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
      if (p.url().includes('/users/sign_in')) { fail('sign-in failed'); continue; }
      const inViewport = async (loc) => {
        const b = await loc.boundingBox();
        const vp = p.viewportSize();
        return !!b && b.x >= 0 && b.y >= 0 && b.x + b.width <= vp.width && b.y + b.height <= vp.height && b.width > 0;
      };

      // --- Templates list toolbar ---
      await p.goto(BASE + '/protocols', { waitUntil: 'load' });
      await p.locator('[data-e2e="e2e-BT-topToolbar-create"]').waitFor({ state: 'visible', timeout: 20000 });
      r.listStyles = await p.locator(STYLE).count();
      if (r.listStyles !== 1) fail(`/protocols renders ${r.listStyles} hide styles (expected 1)`);
      const ai = p.locator('[data-e2e="e2e-BT-topToolbar-import_ai"]');
      r.listAiAttached = await ai.count();
      r.listAiVisible = await ai.isVisible();
      if (r.listAiAttached !== 1) fail('core no longer renders the import_ai toolbar button (re-check the selector)');
      if (r.listAiVisible) fail('import_ai toolbar button visible');
      for (const name of ['create', 'import']) {
        const loc = p.locator(`[data-e2e="e2e-BT-topToolbar-${name}"]`);
        if (!(await loc.isVisible()) || !(await inViewport(loc))) fail(`toolbar ${name} not visible in the viewport`);
      }
      // every other toolbar control (left group and right-hand tools) is still displayed: the tagged element if it is a
      // button/link, else every button/link inside it (core puts some tags on a wrapper)
      r.toolbarHidden = await p.locator('[data-e2e="e2e-CO-topToolbar"] [data-e2e^="e2e-BT-topToolbar-"]').evaluateAll((els) =>
        els.filter((e) => e.dataset.e2e !== 'e2e-BT-topToolbar-import_ai' && !e.closest('.sn-menu-dropdown')).filter((e) => {
          const targets = e.matches('a, button') ? [e] : [...e.querySelectorAll('a, button')];
          return !targets.length || targets.some((t) => !t.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true }));
        }).map((e) => e.dataset.e2e));
      if (r.toolbarHidden.length) fail(`toolbar controls hidden: ${r.toolbarHidden}`);
      await p.locator('[data-e2e="e2e-BT-topToolbar-import"]').first().click(); // the button itself or its wrapper (click lands on the button)
      r.importMenuOpens = await p.locator('[data-e2e="e2e-BT-topToolbar-importEln"]').isVisible();
      if (!r.importMenuOpens) fail('toolbar Import menu does not open');
      await p.keyboard.press('Escape');
      await p.mouse.click(800, 900);
      if (SHOTS) await p.screenshot({ path: `${SHOTS}/protocols-${u.email.split('@')[0]}.png` });
      r.listAiMatchesSelector = await p.locator(AI_BTN).count();
      await p.evaluate((s) => document.querySelector(s).remove(), STYLE);
      r.listAiVisibleWithoutStyle = await ai.isVisible();
      if (!r.listAiVisibleWithoutStyle) fail('import_ai still hidden without the add-on style (hidden by something else?)');

      // --- Task page "Protocol actions" ---
      const taskUrl = `${BASE}/modules/${u.task}/protocols`;
      await p.goto(taskUrl, { waitUntil: 'load' });
      const toggle = p.locator(MENU_TOGGLE);
      await toggle.waitFor({ state: 'visible', timeout: 20000 });
      const checkMenu = async (label) => {
        r[`${label}Styles`] = await p.locator(STYLE).count();
        if (r[`${label}Styles`] !== 1) fail(`${label}: task page renders ${r[`${label}Styles`]} hide styles (expected 1)`);
        await toggle.click();
        const menu = p.locator(`${MENU_TOGGLE} ~ .dropdown-menu`);
        const sibling = menu.locator('[data-e2e="e2e-DO-task-protocol-actions-exportProtocol"], [data-e2e="e2e-DO-task-protocol-actions-loadFromRepository"]').first();
        await sibling.waitFor({ state: 'visible', timeout: 5000 }).catch(() => {});
        r[`${label}MenuOpen`] = await sibling.isVisible();
        if (!r[`${label}MenuOpen`]) fail(`${label}: Protocol actions menu does not open`);
        // By its text (textContent, so it also finds the hidden item; getByRole computes no name inside a display:none subtree).
        const item = menu.locator(':scope > li > button', { hasText: /^\s*Create with AI\s*$/ });
        r[`${label}AiAttached`] = await item.count();
        r[`${label}AiVisible`] = r[`${label}AiAttached`] ? await item.isVisible() : null;
        if (r[`${label}AiAttached`] !== 1) fail(`${label}: core no longer renders the Create with AI item (re-check the selector)`);
        if (r[`${label}AiVisible`]) fail(`${label}: Create with AI item visible`);
        // every other item core rendered is displayed ("Add protocol steps" has the same gate as the AI item, so it must be there)
        const items = await menu.locator(':scope > li').evaluateAll((lis) => lis.map((li) => ({
          text: li.textContent.trim(),
          shown: [...li.querySelectorAll('button, a')].some((b) => b.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true }))
        })));
        r[`${label}Items`] = items.filter((i) => i.shown).map((i) => i.text);
        const wronglyHidden = items.filter((i) => !i.shown && i.text !== 'Create with AI').map((i) => i.text);
        if (wronglyHidden.length) fail(`${label}: other menu items hidden: ${wronglyHidden}`);
        if (!(await menu.locator('[data-e2e="e2e-DO-task-protocol-actions-addProtocolSteps"]').isVisible())) {
          fail(`${label}: "Add protocol steps" not visible`);
        }
        const mb = await menu.boundingBox();
        const vp = p.viewportSize();
        if (!mb || mb.x < 0 || mb.y < 0 || mb.x + mb.width > vp.width || mb.y + mb.height > vp.height) {
          fail(`${label}: menu outside the viewport ${JSON.stringify(mb)}`);
        }
        return { menu, item };
      };
      await checkMenu('task');
      if (SHOTS) await p.screenshot({ path: `${SHOTS}/task-${u.email.split('@')[0]}.png` });
      await p.keyboard.press('Escape');

      // Turbolinks round trip (before any style removal, so no modified snapshot is cached) via the task's Activities page (no hook).
      // Core throws a Vue unmount TypeError ('nextSibling' of null) when Turbolinks leaves some Vue pages (seen leaving /projects
      // and a task's Activities page, also between pages that never render this hook), so errors in this phase are only reported.
      phase = 'turbolinks';
      const otherPath = `/modules/${u.task}/activities`;
      await p.evaluate((path) => window.Turbolinks.visit(path), otherPath);
      await p.waitForFunction(([path, t]) => location.pathname === path && !document.querySelector(t), [otherPath, MENU_TOGGLE], { timeout: 20000 });
      r.otherPageStyles = await p.locator(STYLE).count();
      if (r.otherPageStyles !== 0) fail('hide style left on an unrelated page after a Turbolinks visit');
      await p.evaluate((url) => window.Turbolinks.visit(url), taskUrl);
      await p.waitForURL(taskUrl, { timeout: 20000 });
      await toggle.waitFor({ state: 'visible', timeout: 20000 });
      await p.waitForTimeout(500);
      const { item } = await checkMenu('afterTurbolinks');
      phase = 'after';

      // Selector guard: remove only the add-on style.
      await p.evaluate((s) => document.querySelector(s).remove(), STYLE);
      r.taskAiVisibleWithoutStyle = await item.isVisible();
      if (!r.taskAiVisibleWithoutStyle) fail('Create with AI item still hidden without the add-on style');
      r.pageErrors = pageErrors;
      const own = pageErrors.filter((e) => e.phase !== 'turbolinks');
      if (own.length) fail(`page errors: ${JSON.stringify(own)}`);
    } catch (e) {
      fail(`exception: ${e.message}`);
    } finally {
      await ctx.close();
    }
  }
  return { failures, report };
}
