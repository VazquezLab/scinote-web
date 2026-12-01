// SPDX-License-Identifier: MPL-2.0
// Same-name people in the Notes @ picker (bugs-codex/notes-mention-picker-indistinguishable-people.md): each People option shows the
// member's email on a second line (as core's own @ picker does for team readers) and its accessible name is "<name> <email>", so two
// accounts with the same display name are distinguishable; choosing the SECOND one inserts its id and only {kind, id}; the chip still
// shows only the name; typing an email fragment finds exactly that person. Also checks that the notes.js Chromium loaded carries the fix.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename` (own browser context; returns { failures: [] } on
// success). It TYPES into the task's note: use a disposable synthetic task whose team has two members TWINS (same NAME, different
// emails, ordered by id). Sign-in as in narrow_viewports_check.js (PASSWORD_FILE via route.fulfill).
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local admin password file
  const TASK = null;                        // e.g. '/modules/<disposable task id>/protocols'
  const NAME = null;                        // the shared display name of the two twins
  const TWINS = null;                       // [{ id: '<base62>', email: '...' }, { id, email }] in id order
  if (!PASSWORD_FILE || !TASK || !NAME || !TWINS) return { failures: ['PASSWORD_FILE / TASK / NAME / TWINS not set'] };
  const QUERY = [...NAME].slice(0, 8).join('');
  const failures = []; const fail = (m) => failures.push(m); const info = {};
  const ctx = await page.context().browser().newContext({ viewport: { width: 1366, height: 900 } });
  try {
    await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: PASSWORD_FILE, contentType: 'text/plain' }));
    const p = await ctx.newPage();
    let bundleHasFix = null;
    p.on('response', async (r) => { if (/notes\.js(\?|$)/.test(r.url()) && !/boot/.test(r.url())) { try { bundleHasFix = (await r.text()).includes('obt-memail'); } catch { /* body gone */ } } });
    await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
    await p.evaluate(async (email) => {
      document.querySelector('#user_email').value = email;
      document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim();
    }, EMAIL);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    if (p.url().includes('/users/sign_in')) return { failures: ['sign-in failed'] };
    await p.goto(BASE + TASK + (TASK.includes('?') ? '&' : '?') + 'obt_debug=1', { waitUntil: 'load' });
    await p.waitForFunction(() => window.__obt?.editor?.isEditable, null, { timeout: 30000 });
    await p.evaluate(() => { const e = window.__obt.editor; e.commands.clearContent(true); });
    await p.locator('#obt-editor .ProseMirror').click();          // a real click: programmatic focus does not receive keystrokes
    if (bundleHasFix !== true) fail(`loaded notes.js does not carry the fix (marker: ${bundleHasFix})`);

    // 1) "@<shared name prefix>": two options, distinct accessible names "<name> <email>", email on its own line inside the popup
    await p.keyboard.type('@');
    await p.keyboard.insertText(QUERY);                                // CJK / emoji / RTL text as one input event
    const list = p.locator('#obt-mention-list');
    const opt = (t) => list.getByRole('option', { name: `${NAME} ${t.email}`, exact: true });
    try { await opt(TWINS[1]).waitFor({ timeout: 10000 }); } catch { fail('twin option did not appear'); }
    info.snapshot = await list.ariaSnapshot().catch(() => null);
    for (const t of TWINS) if (await opt(t).count() !== 1) fail(`no single option named "${NAME} ${t.email}"`);
    const people = await list.locator('.obt-mperson').count();
    if (people !== 2) fail(`expected 2 people options, got ${people}`);
    const geo = await list.evaluate((el) => {
      const box = el.getBoundingClientRect();
      return [...el.querySelectorAll('.obt-mperson')].map((o) => {
        const n = o.firstElementChild.getBoundingClientRect(), e = o.querySelector('.obt-memail')?.getBoundingClientRect();
        return { nameBottom: n.bottom, emailTop: e?.top, inside: !!e && e.left >= box.left && e.right <= box.right + 0.5, nameDir: o.firstElementChild.dir };
      });
    });
    info.geo = geo;
    geo.forEach((g, i) => {
      if (!(g.emailTop >= g.nameBottom - 0.5)) fail(`option ${i}: email is not on a second line`);
      if (!g.inside) fail(`option ${i}: email overflows the popup`);
      if (g.nameDir !== 'auto') fail(`option ${i}: name not bidi-isolated`);
    });

    // 2) choose the SECOND twin with the keyboard: its id is inserted, nothing else is stored, the chip shows only the name
    const activeIs = (t) => p.evaluate((sel) => { const d = document.querySelector('#obt-editor [aria-activedescendant]'); const id = d?.getAttribute('aria-activedescendant'); return !!id && document.getElementById(id)?.textContent === sel; }, `${NAME} ${t.email}`);
    for (let k = 0; k < 4 && !(await activeIs(TWINS[1])); k++) await p.keyboard.press('ArrowDown');
    if (!(await activeIs(TWINS[1]))) fail('could not make the second twin active');
    await p.keyboard.press('Enter');
    await p.waitForTimeout(300);
    const doc = await p.evaluate(() => { const ms = []; window.__obt.editor.state.doc.descendants((n) => { if (n.type.name === 'mention') ms.push(n.attrs); }); return { ms, json: JSON.stringify(window.__obt.editor.getJSON()) }; });
    info.mentions = doc.ms;
    if (doc.ms.length !== 1 || doc.ms[0].kind !== 'user' || doc.ms[0].id !== TWINS[1].id) fail(`inserted ${JSON.stringify(doc.ms)} instead of twin 2 (${TWINS[1].id})`);
    if (doc.ms[0] && Object.keys(doc.ms[0]).sort().join(',') !== 'id,kind') fail(`mention attrs are not exactly {kind,id}: ${JSON.stringify(doc.ms[0])}`);
    if (TWINS.some((t) => doc.json.includes(t.email))) fail('an email was written into the note');
    try { await p.waitForSelector('#obt-editor .obt-mention[data-state="ok"]', { timeout: 10000 }); } catch { fail('chip never resolved'); }
    const chip = await p.locator('#obt-editor .obt-mention').first().textContent();
    if (chip !== `@${NAME}`) fail(`chip text ${JSON.stringify(chip)}`);

    // 3) an email fragment finds exactly that twin
    const local = TWINS[1].email.split('@')[0];
    await p.keyboard.type('@' + local);
    try { await opt(TWINS[1]).waitFor({ timeout: 10000 }); } catch { fail('email fragment did not find twin 2'); }
    const n2 = await list.locator('.obt-mperson').count();
    if (n2 !== 1) fail(`email fragment listed ${n2} people`);
    await p.keyboard.press('Escape');
    return { failures, info };
  } finally { await ctx.close(); }
}
