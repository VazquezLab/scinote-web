// SPDX-License-Identifier: MPL-2.0
// protocols.io preview check (lib/openbench_task_layout/protocols_io.rb, app/overrides/protocols/protocols_io.rb): drives core's real
// modal JS (protocols/protocolsio.js) under the app's real CSP, with the three protocols.io JSON answers stubbed by route.fulfill, so
// no token is needed and nothing reaches protocols.io. Run with the Playwright MCP: browser_run_code_unsafe with this file as
// `filename`. FIXTURES: the directory written by test/protocols_io_preview_fixtures.rb (modal.json, list.json, show.json, one.png;
// show.json's html is OpenbenchTaskLayout::ProtocolsIo.render_preview of the synthetic Draft.js fixture plus a hostile step). PASSWORD_FILE holds the admin password (served by route.fulfill, filled in inside the page). Returns { failures, report }.
async (page) => {
  const BASE = 'http://127.0.0.1:3000';
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;
  const FIXTURES = null;
  const failures = [];
  const report = {};
  const fail = (m) => failures.push(m);
  if (!PASSWORD_FILE || !FIXTURES) return { failures: ['set PASSWORD_FILE and FIXTURES'] };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1600, height: 1000 } });
  try {
    await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: PASSWORD_FILE, contentType: 'text/plain' }));
    await ctx.route(/\/protocols\/protocolsio(\?|$)/, (r) => r.fulfill({ path: FIXTURES + '/modal.json', contentType: 'application/json' }));
    await ctx.route(/\/list_external_protocol(\?|$)/, (r) => r.fulfill({ path: FIXTURES + '/list.json', contentType: 'application/json' }));
    await ctx.route(/\/show_external_protocol(\?|$)/, (r) => r.fulfill({ path: FIXTURES + '/show.json', contentType: 'application/json' }));
    await ctx.route(/^https:\/\//, (r) => { fail('unexpected external request ' + r.request().url()); r.abort(); });
    const p = await ctx.newPage();
    const dialogs = [];
    const consoleErrors = [];
    p.on('dialog', (d) => { dialogs.push(d.message()); d.dismiss(); });
    p.on('console', (m) => { if (m.type() === 'error') consoleErrors.push(m.text()); });
    await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
    await p.evaluate(async (email) => {
      document.querySelector('#user_email').value = email;
      document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim();
    }, EMAIL);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    if (p.url().includes('/users/sign_in')) return { failures: ['sign-in failed'] };

    await p.goto(BASE + '/protocols', { waitUntil: 'load' });
    report.buttonShown = await p.locator('[data-e2e="e2e-BT-topToolbar-importProtocolsIo"]').count();
    if (report.buttonShown !== 0) fail('import button shown while protocols.io is disabled');
    // the hidden legacy link opens core's modal (what the toolbar button does when enabled)
    await p.evaluate(() => document.querySelector('#importProtocolsIo').click());
    await p.locator('.protocolsio-container').waitFor({ state: 'attached', timeout: 15000 });
    report.sandbox = await p.locator('iframe.preview-iframe').getAttribute('sandbox');
    if (report.sandbox !== 'allow-same-origin') fail('iframe sandbox ' + report.sandbox);
    await p.locator('input[name="key"]').fill('synthetic');
    await p.locator('.protocol-card').first().waitFor({ state: 'visible', timeout: 15000 });

    const after = [];
    const fromPreview = [];
    const duringInteraction = [];
    let interacting = false;
    const previewFrame = await (await p.$('iframe.preview-iframe')).contentFrame();
    const showDone = p.waitForResponse(/\/show_external_protocol/);
    consoleErrors.length = 0;
    p.on('request', (r) => {
      after.push(r.url());
      if (r.frame() === previewFrame) fromPreview.push(r.url());
      else if (r.frame() !== p.mainFrame()) fail('request from an unexpected frame: ' + r.url());
      if (interacting) duringInteraction.push(r.url());
      if (r.frame() === p.mainFrame() && new URL(r.url()).origin !== new URL(BASE).origin) fail('main-frame request off SciNote: ' + r.url());
    });
    await p.locator('.protocol-card').first().click();
    await showDone;
    await p.waitForTimeout(2000);
    const frame = await (await p.$('iframe.preview-iframe')).contentFrame();
    const f = await frame.evaluate(() => ({
      text: document.body.innerText, url: location.href,
      imgs: document.querySelectorAll('img').length,
      links: document.querySelectorAll('a').length,
      scripts: document.querySelectorAll('script').length,
      hrefs: document.querySelectorAll('[href]').length - document.querySelectorAll('base[href]').length
    }));
    report.frame = f;
    const want = ['OBT synthetic plasmid check', 'Thaw the', 'Step 1: Preparation', 'Hostile step text',
      '<script src="/obt-probe.js">', 'Gel image', '1000 x g, 4 °C, 5 min', 'Safety information'];
    if (!want.every((t) => f.text.includes(t))) fail('preview text missing');
    if (f.imgs !== 0 || f.links !== 0) fail('images or links left in the preview');
    if (f.scripts !== 0 || f.hrefs !== 0) fail('scripts or links left in the preview');
    if (/allow-scripts/.test(report.sandbox || '')) fail('sandbox allows scripts');
    // interactions inside the preview: a former link and the form submit change nothing and request nothing
    // (element clicks: the preview may be scrolled out of view)
    if (frame !== previewFrame) fail('the preview iframe was replaced');
    interacting = true;
    report.clicked = await frame.evaluate(() => {
      const a = [...document.querySelectorAll('*')].reverse().find((x) => x.textContent.includes('Hostile step text'));
      const b = document.querySelector('button');
      if (a) a.click();
      if (b) b.click();
      return { link: !!a, button: !!b };
    }).catch((e) => ({ error: String(e) }));
    if (report.clicked.error || !report.clicked.link) fail('could not click the former link text: ' + JSON.stringify(report.clicked));
    if (report.clicked.button) fail('a form button survived the cleaning');
    await p.waitForTimeout(1500);
    interacting = false;
    report.duringInteraction = duringInteraction;
    if (duringInteraction.length) fail('requests while clicking in the preview: ' + duringInteraction.join(' '));
    report.frameUrlAfter = frame.isDetached() ? 'detached' : await frame.evaluate(() => location.href);
    if (report.frameUrlAfter !== f.url) fail('the preview frame navigated: ' + report.frameUrlAfter);
    if (!p.url().endsWith('/protocols')) fail('the page navigated: ' + p.url());
    report.pwned = await p.evaluate(() => window.obtPwned || null);
    if (report.pwned) fail('injected code ran: ' + report.pwned);
    if (dialogs.length) fail('dialogs: ' + dialogs.join('|'));
    const sameOrigin = (u) => new URL(u).origin === new URL(BASE).origin;
    report.obtRequests = after.filter((u) => (sameOrigin(u) && /\/obt-/.test(u)) || /evil\.example/.test(u));
    if (report.obtRequests.length) fail('requests from the preview: ' + report.obtRequests.join(' '));
    report.requestsAfterClick = after.filter(sameOrigin).map((u) => u.replace(BASE, ''));
    // the preview frame makes no request at all (no images, links, scripts or styles survive the cleaning)
    report.fromPreview = fromPreview;
    if (fromPreview.length) fail('preview frame requests: ' + JSON.stringify(fromPreview));
    // the parent must not have fetched anything named in the preview (jQuery script fetches would come from the main frame)
    const parentObt = after.filter((u) => /\/obt-/.test(u) && !u.startsWith('https://files.protocols.io/'));
    if (parentObt.length) fail('requests for preview resources: ' + parentObt.join(' '));
    // expected and harmless: core's protocolsio.js sets <base href=protocols.io> in the frame, which the app's CSP (base-uri 'self')
    // blocks; relative URLs cannot exist in the cleaned preview anyway
    report.consoleErrors = consoleErrors.filter((m) => !/document's base URI .*base-uri 'self'/.test(m));
    if (report.consoleErrors.length) fail('console errors: ' + report.consoleErrors.join(' | '));
  } finally { await ctx.close(); }
  return { failures, report };
}
