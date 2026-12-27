// SPDX-License-Identifier: MPL-2.0
// Engines without CSS/JS :has() (bugs-codex/legacy-browser-layout-shows-two-notes-panes.md): on the side-by-side task page core's
// Notes section stays hidden (one Notes surface), the Navigator floats, and float-nav.js works. Each case runs "native" and
// "noHas": every CSS rule whose selector contains ':has(' is deleted via CSSOM (after each load / Turbolinks render), and
// querySelector/querySelectorAll/matches/closest throw SyntaxError for ':has(' selectors (init script), as in such engines.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`; own browser context; `failures` must be [].
// It changes the signed-in user's saved navigator state, so use a disposable synthetic user with a task of its own (sign-in as in
// narrow_viewports_check.js; PASSWORD_FILE is served by route.fulfill, never shown in the report). Requires collaborative Notes on.
// If the task has a read-only description, its section must stay visible too.
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'obt-hastest@example.invalid';   // disposable synthetic user
  const PASSWORD_FILE = null;                     // set to the local file with that user's password
  const TASK = '/modules/266';                    // a task that user can view
  const failures = [];
  const report = {};
  const fail = (m) => failures.push(m);
  const eq = (tag, got, want) => { if (got !== want) fail(`${tag}: ${JSON.stringify(got)} != ${JSON.stringify(want)}`); };
  if (!PASSWORD_FILE) return { failures: ['PASSWORD_FILE not set'] };

  const ctx = await page.context().browser().newContext({ viewport: { width: 1366, height: 900 } });
  const errors = [];
  try {
    await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: PASSWORD_FILE, contentType: 'text/plain' }));
    await ctx.addInitScript(() => {
      if (!sessionStorage.getItem('__noHas')) return;
      const wrap = (proto, name) => {
        const orig = proto[name];
        proto[name] = function (sel) {
          if (typeof sel === 'string' && sel.includes(':has(')) throw new DOMException(`'${sel}' is not a valid selector.`, 'SyntaxError');
          return orig.apply(this, arguments);
        };
      };
      [Document.prototype, Element.prototype, DocumentFragment.prototype].forEach((pr) => { wrap(pr, 'querySelector'); wrap(pr, 'querySelectorAll'); });
      wrap(Element.prototype, 'matches'); wrap(Element.prototype, 'closest');
    });
    const p = await ctx.newPage();
    p.on('pageerror', (e) => errors.push(`${e.message} @ ${String(e.stack || '').split('\n').slice(1, 3).join(' < ').trim()}`));
    await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
    await p.evaluate(async (email) => {
      document.querySelector('#user_email').value = email;
      document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim();
    }, EMAIL);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    if (p.url().includes('/users/sign_in')) return { failures: ['sign-in failed'] };

    const setSaved = (open) => p.evaluate(async (o) => {
      const t = document.querySelector('meta[name="csrf-token"]').content;
      const r = await fetch('/navigations/navigator_state', { method: 'POST', headers: { 'X-CSRF-Token': t,
        'Content-Type': 'application/x-www-form-urlencoded' }, body: `state=${o ? 'open' : 'collapsed'}` });
      if (!r.ok) throw new Error(`navigator_state ${r.status}`);
    }, open);
    const setMode = (m) => p.evaluate((x) => { if (x === 'noHas') sessionStorage.setItem('__noHas', '1'); else sessionStorage.removeItem('__noHas'); }, m);
    const removeHas = () => p.evaluate(() => {
      let n = 0;
      const walk = (list) => {
        for (let i = list.length - 1; i >= 0; i -= 1) {
          const rule = list[i];
          if (rule.selectorText !== undefined && rule.selectorText.includes(':has(')) { (rule.parentRule || rule.parentStyleSheet).deleteRule(i); n += 1; }
          else if (rule.cssRules) walk(rule.cssRules);
        }
      };
      for (const s of document.styleSheets) { try { walk(s.cssRules); } catch (e) { /* cross-origin */ } }
      return n;
    });
    const ready = async (mode) => {
      await p.waitForSelector('[data-e2e="e2e-BT-task-notes-visibilityToggle"]', { state: 'attached', timeout: 20000 });
      await p.waitForTimeout(600);
      if (mode === 'noHas') await removeHas();
      await p.waitForTimeout(150);
    };
    const visit = (u) => p.evaluate((url) => new Promise((res) => {
      document.addEventListener('turbolinks:load', () => res(), { once: true });
      window.Turbolinks.visit(url);
    }), u);
    const taskState = () => p.evaluate(() => {
      const shown = (el) => !!el && el.getClientRects().length > 0;
      const root = document.getElementById('myModuleShow');
      const toggle = root && root.querySelector('[data-e2e="e2e-BT-task-notes-visibilityToggle"]');
      const notes = toggle && toggle.closest('.task-section');
      const sections = root ? Array.from(root.querySelectorAll('.task-section')) : [];
      const obt = document.querySelector('.obt-notes');
      const proto = document.querySelector('.obt-task-side-by-side > .task-section');
      const nav = document.querySelector('.sci--layout-navigation-navigator');
      const L = document.querySelector('.sci--layout');
      const ro = sections.find((s) => !s.querySelector('[data-e2e]'));
      return {
        coreNotesShown: shown(notes), marked: !!notes && notes.classList.contains('obt-core-notes'),
        markedCount: root ? root.querySelectorAll('.obt-core-notes').length : 0,
        otherSectionsShown: sections.filter((s) => s !== notes).map(shown),
        detailsShown: shown(document.querySelector('[data-e2e="e2e-CO-task-details"]')),
        readOnlySection: ro ? shown(ro) : null,
        obtShown: shown(obt), obtLeft: obt && Math.round(obt.getBoundingClientRect().left), obtTop: obt && Math.round(obt.getBoundingClientRect().top),
        protoLeft: proto && Math.round(proto.getBoundingClientRect().left), protoTop: proto && Math.round(proto.getBoundingClientRect().top),
        navPosition: nav && getComputedStyle(nav).position, navCol: L && getComputedStyle(L).gridTemplateColumns.split(' ')[1],
        collapsed: L && L.getAttribute('data-navigator-collapsed'), bodyMinWidth: getComputedStyle(document.body).minWidth,
        closeBtn: document.querySelectorAll('.sci--layout-navigation-navigator .sci-navigator-close').length,   // core's named Close button
        expected: !!notes && (window.__obtOldNotes ? notes !== window.__obtOldNotes : true),
      };
    });
    // the marker comes from a live observer: drop it, cause a child-list change in #myModuleShow, it must come back
    const liveness = () => p.evaluate(async () => {
      const root = document.getElementById('myModuleShow');
      const notes = root.querySelector('[data-e2e="e2e-BT-task-notes-visibilityToggle"]').closest('.task-section');
      notes.classList.remove('obt-core-notes');
      const shownWithout = notes.getClientRects().length > 0;
      const d = document.createElement('span'); root.firstElementChild.appendChild(d); d.remove();
      await new Promise((r) => setTimeout(r, 50));
      const r = { shownWithout, remarked: notes.classList.contains('obt-core-notes'), hiddenAgain: notes.getClientRects().length === 0 };
      // attribute changes alone: the section that loses the toggle's data-e2e is unmarked (shown), and re-marked when it returns
      const t = notes.querySelector('[data-e2e="e2e-BT-task-notes-visibilityToggle"]');
      t.removeAttribute('data-e2e');
      await new Promise((res) => setTimeout(res, 50));
      r.unmarkedOnAttrLoss = !notes.classList.contains('obt-core-notes') && notes.getClientRects().length > 0;
      t.setAttribute('data-e2e', 'e2e-BT-task-notes-visibilityToggle');
      await new Promise((res) => setTimeout(res, 50));
      r.remarkedOnAttrGain = notes.classList.contains('obt-core-notes') && notes.getClientRects().length === 0;
      return r;
    });
    const checkTask = async (tag, wide) => {
      const s = await taskState();
      report[tag] = s;
      eq(`${tag}: core Notes hidden`, s.coreNotesShown, false);
      eq(`${tag}: core Notes marked`, s.marked, true);
      eq(`${tag}: exactly one marked section`, s.markedCount, 1);
      eq(`${tag}: other sections (Details, read-only) shown`, s.otherSectionsShown.every(Boolean), true);
      eq(`${tag}: Details shown`, s.detailsShown, true);
      eq(`${tag}: collaborative pane shown`, s.obtShown, true);
      eq(`${tag}: navigator floats`, s.navPosition, 'fixed');
      eq(`${tag}: navigator grid column`, s.navCol, '0px');
      eq(`${tag}: body min-width`, s.bodyMinWidth, '900px');
      eq(`${tag}: keyboard close button`, s.closeBtn, 1);
      if (wide) { eq(`${tag}: Notes | Protocol same row`, s.obtTop, s.protoTop); if (!(s.obtLeft < s.protoLeft)) fail(`${tag}: Notes not left of Protocol`); }
      const l = await liveness();
      report[tag].liveness = l;
      eq(`${tag}: observer re-marks`, l.remarked, true); eq(`${tag}: hidden again`, l.hiddenAgain, true);
      eq(`${tag}: unmarked when the toggle attribute goes`, l.unmarkedOnAttrLoss, true);
      eq(`${tag}: re-marked when it returns`, l.remarkedOnAttrGain, true);
    };
    const keyboard = async (tag) => {
      await p.locator('button.sci--layout--navigator-open').focus();
      await p.keyboard.press('Enter'); await p.waitForTimeout(400);
      const a = await p.evaluate(() => ({ active: document.activeElement && (document.activeElement.classList.contains('sci-navigator-close') ? 'sci-navigator-close' : document.activeElement.className),
        collapsed: document.querySelector('.sci--layout').getAttribute('data-navigator-collapsed'),
        expanded: document.querySelector('button.sci--layout--navigator-open').getAttribute('aria-expanded') }));
      eq(`${tag}: Enter opens`, a.collapsed, 'false'); eq(`${tag}: Enter focuses Close`, a.active, 'sci-navigator-close');
      eq(`${tag}: aria-expanded true`, a.expanded, 'true');
      await p.keyboard.press('Escape'); await p.waitForTimeout(400);
      const b = await p.evaluate(() => ({ opener: document.activeElement && document.activeElement.matches('button.sci--layout--navigator-open'),
        collapsed: document.querySelector('.sci--layout').getAttribute('data-navigator-collapsed') }));
      eq(`${tag}: Escape closes`, b.collapsed, 'true'); eq(`${tag}: Escape focuses opener`, b.opener, true);
    };
    const away = async (tag) => {   // the page-scoped rules must not apply elsewhere
      const s = await p.evaluate(() => ({ nav: getComputedStyle(document.querySelector('.sci--layout-navigation-navigator')).position,
        style: !!document.querySelector('.obt-task-side-by-side'), body: getComputedStyle(document.body).minWidth,
        coreBody: document.body.classList.contains('navigator-collapsed') ? '900px' : '1140px' }));
      report[tag] = s;
      eq(`${tag}: navigator back in core's grid`, s.nav, 'sticky'); eq(`${tag}: no side-by-side`, s.style, false);
      eq(`${tag}: body min-width back to core's`, s.body, s.coreBody);
    };

    // CSP: inline scripts need the nonce; the page is served with an enforced script-src nonce policy
    const resp = await p.goto(BASE + TASK + '/protocols', { waitUntil: 'load' });
    const csp = resp.headers()['content-security-policy'] || '';
    report.csp = /script-src[^;]*'nonce-/.test(csp);
    eq('enforced CSP with script-src nonce', report.csp, true);

    // 1. Cold loads: both modes, navigator saved open / closed, wide and 1:1 widths
    for (const mode of ['native', 'noHas']) {
      await setMode(mode);
      for (const open of [false, true]) {
        await setSaved(open);
        for (const w of [1100, 1366, 1920]) {      // 1100: one column (no side-by-side grid below 1280 px)
          await p.setViewportSize({ width: w, height: 900 });
          await p.goto(BASE + TASK + '/protocols', { waitUntil: 'load' });
          await ready(mode);
          const tag = `${mode} ${open ? 'open' : 'closed'} @${w}`;
          await checkTask(tag, w >= 1280);
          eq(`${tag}: saved state`, report[tag].collapsed, open ? 'false' : 'true');
        }
      }
    }
    await p.setViewportSize({ width: 1366, height: 900 });

    // 2. Simulated legacy engine: keyboard, Turbolinks round trips, browser Back
    await setMode('noHas');
    await setSaved(false);
    await p.goto(BASE + TASK + '/protocols', { waitUntil: 'load' });
    await ready('noHas');
    await keyboard('noHas cold');
    for (const [other, open] of [[`${TASK}/activities`, false], ['/dashboard', false], [`${TASK}/activities`, true]]) {
      await setSaved(open);
      await p.evaluate(() => { window.__obtOldNotes = document.querySelector('#myModuleShow .task-section.obt-core-notes'); });
      await visit(other); await p.waitForTimeout(600); await removeHas();
      const t = `${other}${open ? ' (open)' : ''}`;
      await away(`noHas away ${t}`);
      await setSaved(false);
      await visit(TASK + '/protocols'); await ready('noHas');
      await checkTask(`noHas back from ${t}`, true);
      eq(`noHas back from ${t}: new Notes node`, report[`noHas back from ${t}`].expected, true);
      await keyboard(`noHas back from ${t}`);
    }
    await p.evaluate(() => { window.__obtOldNotes = document.querySelector('#myModuleShow .task-section.obt-core-notes'); });
    await visit(`${TASK}/activities`); await p.waitForTimeout(600);
    await p.evaluate(() => new Promise((res) => { document.addEventListener('turbolinks:load', () => res(), { once: true }); history.back(); }));
    await ready('noHas');
    await checkTask('noHas history.back', true);
    eq('noHas history.back: new Notes node', report['noHas history.back'].expected, true);
    await keyboard('noHas history.back');

    await setMode('native');
    report.pageErrors = errors;
    const ours = errors.filter((e) => /float-nav|has\(|obt-core-notes/.test(e));
    if (ours.length) fail(`add-on errors: ${ours.join(' | ')}`);
  } catch (e) {
    fail(`exception: ${String(e.message).split('\n')[0]}`);
  } finally { await ctx.close(); }
  return { failures, report };
}
