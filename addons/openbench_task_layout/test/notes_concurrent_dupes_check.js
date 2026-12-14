// SPDX-License-Identifier: MPL-2.0
// Simultaneous "• list" in two Notes sessions (bugs-codex/concurrent-bullet-list-conversion-duplicates-paragraph.md, QA scenario 22).
// The race is FORCED: each page's outgoing sync frames are held until both editors have applied their own click, then released.
// Expected (mitigation, see README "Known limitation"): both sessions converge on the same note (two "Convert me" lists, "Second block"
// once, nothing lost), BOTH people get the "Edited at the same moment as someone else" notice, removing the extra copy in one session
// converges both to one list, both report Saved, and a fresh page shows the cleaned-up note.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`. Uses its own browser contexts. EDITS the note of
// TASK: point it at a DISPOSABLE task whose description is <p>Convert me</p><p>Second block</p> (never opened before). Returns a JSON
// report whose `failures` array must be empty. Sign-in as in narrow_viewports_check.js: PASSWORD_FILE is served by route.fulfill.
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local admin password file
  const TASK = null;                        // a DISPOSABLE task, e.g. '/modules/<id>/protocols'
  const SYNC = /:3100/;                     // the Notes WebSocket (sync server)
  const NOTICE = /Edited at the same moment as someone else: nearby blocks now contain the same text \("Convert me"\)/;
  const failures = [], report = {};
  if (!PASSWORD_FILE || !TASK) return { failures: ['PASSWORD_FILE / TASK not set'] };
  const browser = page.context().browser();
  const check = (cond, msg, extra) => { if (!cond) failures.push(`${msg}${extra !== undefined ? ` ${JSON.stringify(extra)}` : ''}`); };

  async function open(tag) {
    const ctx = await browser.newContext({ viewport: { width: 1366, height: 900 } });
    const net = { hold: false, held: [] };
    await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: PASSWORD_FILE, contentType: 'text/plain' }));
    await ctx.routeWebSocket(SYNC, (ws) => {
      const server = ws.connectToServer();
      ws.onMessage((m) => { if (net.hold) net.held.push([server, m]); else server.send(m); });   // page -> server (held while racing)
      server.onMessage((m) => ws.send(m));                                                          // server -> page
    });
    const p = await ctx.newPage();
    await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
    await p.evaluate(async (email) => {
      document.querySelector('#user_email').value = email;
      document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim();
    }, EMAIL);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    if (p.url().includes('/users/sign_in')) throw new Error('sign-in failed');
    await p.goto(BASE + TASK + '?obt_debug=1', { waitUntil: 'load' });
    await p.waitForFunction(() => window.__obt?.state().synced && window.__obt.state().canEdit, null, { timeout: 30000 });
    // record every status text (the notice is transient)
    await p.evaluate(() => { window.__statusLog = []; const el = document.querySelector('#obt-status');
      new MutationObserver(() => window.__statusLog.push(el.textContent)).observe(el, { childList: true, characterData: true, subtree: true }); });
    const release = () => { net.hold = false; for (const [server, m] of net.held.splice(0)) server.send(m); };
    const html = () => p.evaluate(() => window.__obt.editor.getHTML());
    return { ctx, p, net, release, html, tag };
  }
  const count = (h, s) => h.split(s).length - 1;

  let a, b;
  try {
    a = await open('A'); b = await open('B');
    const seed = '<p>Convert me</p><p>Second block</p>';
    report.seed = [await a.html(), await b.html()];
    check(report.seed.every((h) => h === seed), 'unexpected seed note (use a fresh disposable task)', report.seed);
    // both cursors in the first paragraph, then hold outgoing frames and click "• list" in both at the same time
    for (const s of [a, b]) { await s.p.locator('#obt-editor .ProseMirror p', { hasText: 'Convert me' }).first().click(); s.net.hold = true; }
    await Promise.all([a, b].map((s) => s.p.locator('#obt-toolbar').getByRole('button', { name: 'Bulleted list', exact: true }).click()));
    report.local = [await a.html(), await b.html()];
    check(report.local.every((h) => h === '<ul><li><p>Convert me</p></li></ul><p>Second block</p>'), 'local click did not make one list', report.local);
    a.release(); b.release();
    // converge: both show the same note with both lists (visible), nothing lost
    await Promise.all([a, b].map((s) => s.p.waitForFunction(() => (window.__obt.editor.getHTML().match(/Convert me/g) || []).length === 2, null, { timeout: 20000 }).catch(() => {})));
    await a.p.waitForTimeout(1500);
    report.merged = [await a.html(), await b.html()];
    check(report.merged[0] === report.merged[1], 'sessions did not converge', report.merged);
    check(count(report.merged[0], 'Convert me') === 2 && count(report.merged[0], 'Second block') === 1, 'merged note is not "two copies + Second block"', report.merged[0]);
    report.notices = await Promise.all([a, b].map((s) => s.p.evaluate(() => window.__statusLog)));
    report.notices.forEach((log, i) => check(log.some((t) => NOTICE.test(t)), `session ${'AB'[i]} was not told`, log));
    // one person removes the extra copy by hand -> both converge to one list and Saved
    await a.p.evaluate(() => { const ed = window.__obt.editor; let from = null, to = null, n = 0;
      ed.state.doc.forEach((node, pos) => { if (node.type.name === 'bulletList' && ++n === 2) { from = pos; to = pos + node.nodeSize; } });
      ed.chain().focus().deleteRange({ from, to }).run(); });
    const one = '<ul><li><p>Convert me</p></li></ul><p>Second block</p>';
    await Promise.all([a, b].map((s) => s.p.waitForFunction((h) => window.__obt.editor.getHTML() === h && /^Saved$|^Synced$/.test(window.__obt.state().status), one, { timeout: 30000 }).catch(() => {})));
    report.cleaned = [await a.html(), await b.html(), ...(await Promise.all([a, b].map((s) => s.p.evaluate(() => window.__obt.state().status))))];
    check(report.cleaned[0] === one && report.cleaned[1] === one, 'manual cleanup did not converge to one list', report.cleaned);
    check(report.cleaned[2] === 'Saved' && report.cleaned[3] === 'Saved', 'sessions not Saved after the cleanup', report.cleaned.slice(2));
    // a fresh page shows the cleaned note
    const q = await a.ctx.newPage(); await q.goto(BASE + TASK + '?obt_debug=1', { waitUntil: 'load' });
    await q.waitForFunction(() => window.__obt?.state().synced, null, { timeout: 30000 }).catch(() => {});
    report.fresh = await q.evaluate(() => window.__obt?.editor.getHTML());
    check(report.fresh === one, 'fresh page does not show the cleaned note', report.fresh);
  } catch (e) { failures.push(`error: ${e.message}`); }
  finally { await a?.ctx.close(); await b?.ctx.close(); }
  return { failures, report };
}
