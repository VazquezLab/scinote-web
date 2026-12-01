// SPDX-License-Identifier: MPL-2.0
// Notes toolbar accessible-name check (bugs-codex/notes-toolbar-formatting-names-ambiguous.md): the B / I / S buttons are named
// Bold / Italic / Strikethrough (with a matching hover tooltip), their compact visible text stays, the other buttons are unchanged.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`. It opens and closes its own browser context,
// only LOOKS at the toolbar (types nothing), and returns a JSON report whose `failures` array must be empty.
// Sign-in as in narrow_viewports_check.js: PASSWORD_FILE is served to the page by route.fulfill, never shown in the report.
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local admin password file
  const TASK = '/modules/3/protocols';      // any task the admin can edit
  const TEXTS = ['B', 'I', 'S', 'H1', 'H2', '• list', '1. list', '☑ list', 'quote', 'undo', 'redo'];
  const RENAMED = { B: 'Bold', I: 'Italic', S: 'Strikethrough' };
  const failures = [];
  const fail = (m) => failures.push(m);
  if (!PASSWORD_FILE) return { failures: ['PASSWORD_FILE not set'] };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1366, height: 900 } });
  try {
    await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: PASSWORD_FILE, contentType: 'text/plain' }));
    const p = await ctx.newPage();
    await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
    await p.evaluate(async (email) => {
      document.querySelector('#user_email').value = email;
      document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim();
    }, EMAIL);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    if (p.url().includes('/users/sign_in')) return { failures: ['sign-in failed'] };
    await p.goto(BASE + TASK, { waitUntil: 'load' });
    await p.waitForSelector('#obt-toolbar:not([hidden]) button', { timeout: 20000 });
    const bar = p.locator('#obt-toolbar');
    const buttons = await bar.locator('button').evaluateAll((bs) => bs.map((b) => ({
      text: b.textContent, ariaLabel: b.getAttribute('aria-label'), title: b.getAttribute('title') })));
    if (buttons.map((b) => b.text).join('|') !== TEXTS.join('|')) fail(`visible texts changed: ${buttons.map((b) => b.text).join('|')}`);
    for (const text of TEXTS) {
      const name = RENAMED[text] || text;
      const n = await bar.getByRole('button', { name, exact: true }).count();
      if (n !== 1) fail(`${n} buttons named "${name}"`);
      const b = buttons.find((x) => x.text === text);
      if (b && (b.title || null) !== (RENAMED[text] || null)) fail(`button "${text}": tooltip ${JSON.stringify(b.title)}`);
    }
    // Tab from Bold lands on Italic (plain tab order, nothing added)
    const bold = bar.getByRole('button', { name: 'Bold', exact: true });
    const italic = bar.getByRole('button', { name: 'Italic', exact: true });
    if (await bold.count() === 1 && await italic.count() === 1) {
      await bold.focus();
      await p.keyboard.press('Tab');
      if (!(await italic.evaluate((el) => document.activeElement === el))) fail('Tab from Bold did not reach Italic');
    }
    return { failures, buttons, snapshot: await bar.ariaSnapshot() };
  } finally { await ctx.close(); }
}
