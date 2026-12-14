// SPDX-License-Identifier: MPL-2.0
// Notes toolbar accessible-name check (bugs-codex/notes-toolbar-formatting-names-ambiguous.md, updated for the plan-v34 toolbar): every
// button has an exact accessible name and a matching tooltip; the bar is one Tab stop. Full behaviour: notes_toolbar_v23_check.js.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`. It opens and closes its own browser context,
// only LOOKS at the toolbar (types nothing), and returns a JSON report whose `failures` array must be empty.
// Sign-in as in narrow_viewports_check.js: PASSWORD_FILE is served to the page by route.fulfill, never shown in the report.
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local admin password file
  const TASK = '/modules/3/protocols';      // any task the admin can edit
  // plan-v34 toolbar: compact visible glyphs, every button has an accessible name and a tooltip (with its shortcut where it has one)
  const NAMES = ['Insert', 'Bold', 'Italic', 'Underline', 'Strikethrough', 'Link', 'Inline code', 'Text colour and highlight', 'Subscript',
    'Superscript', 'Bulleted list', 'Numbered list', 'Checklist', 'More blocks', 'Undo', 'Redo', 'Keyboard shortcuts'];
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
      text: b.textContent, ariaLabel: b.getAttribute('aria-label'), title: b.getAttribute('title'), keys: b.getAttribute('aria-keyshortcuts'), disabled: b.getAttribute('aria-disabled') === 'true' })));
    for (const name of NAMES) {
      const n = await bar.getByRole('button', { name, exact: true }).count();
      if (n !== 1) fail(`${n} buttons named "${name}"`);
      const b = buttons.find((x) => x.ariaLabel === name);
      // (an unavailable button's tooltip says why it is unavailable, e.g. Link: "Select unlinked text or a single link")
      if (b && !b.disabled && !(b.title || '').startsWith(name)) fail(`button "${name}": tooltip ${JSON.stringify(b.title)}`);
    }
    if (!buttons.some((b) => /^Text style: /.test(b.ariaLabel || ''))) fail('no "Text style: ..." button');
    // aria-keyshortcuts uses ARIA key names (Control / Meta / Alt / Shift), never display glyphs (shortcut reference plan-v4 §2)
    for (const b of buttons) if (b.keys && (/[⌘⌥⇧⌃]/.test(b.keys) || !/^(Control|Meta|Alt|Shift)\+/.test(b.keys))) fail(`button "${b.ariaLabel}": aria-keyshortcuts ${JSON.stringify(b.keys)}`);
    // one Tab stop (roving tabindex); Arrow keys move between buttons
    if ((await bar.locator('button[tabindex="0"]').count()) !== 1) fail('toolbar is not a single Tab stop');
    return { failures, buttons, snapshot: await bar.ariaSnapshot() };
  } finally { await ctx.close(); }
}
