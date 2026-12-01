// SPDX-License-Identifier: MPL-2.0
// Offline-draft loss check (bugs-codex/notes-offline-draft-status-stale-after-site-data-clear.md, QA scenario 44): while edits exist
// only offline, removing the local draft store must switch Notes to the "not protected" warning (status + leave-page prompt) at once,
// and the next keystroke must store the draft again. Cases: (a) site IndexedDB cleared (CDP Storage.clearDataForOrigin, cookies kept),
// (b) another page deletes the database, (c) a clear while everything is saved changes nothing, (d) another page upgrades the database,
// (e) blocked storage (open() throws) -> warning, then storage back -> protected again.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`. Each case uses its own browser context. TYPES into
// the note of TASK, so point it at a disposable task the admin can edit. Returns a JSON report whose `failures` array must be empty.
// Sign-in as in narrow_viewports_check.js: PASSWORD_FILE is served to the page by route.fulfill, never shown in the report.
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local admin password file
  const TASK = null;                        // a DISPOSABLE task the admin can edit, e.g. '/modules/<id>/protocols'
  const SYNC = /:3100/;                     // the Notes WebSocket (sync server)
  const PROTECTED = /on this device \(offline\)/, UNPROTECTED = /not protected on this device/;
  const failures = [];
  const report = {};
  if (!PASSWORD_FILE || !TASK) return { failures: ['PASSWORD_FILE / TASK not set'] };
  const browser = page.context().browser();

  async function open(name, initScript) {
    const ctx = await browser.newContext({ viewport: { width: 1366, height: 900 } });
    const net = { blocked: false, live: new Set() };
    await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: PASSWORD_FILE, contentType: 'text/plain' }));
    await ctx.routeWebSocket(SYNC, (ws) => {
      if (net.blocked) { ws.close(); return; }
      ws.connectToServer(); net.live.add(ws); ws.onClose(() => net.live.delete(ws));
    });
    if (initScript) await ctx.addInitScript(initScript);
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
    const offline = async () => { net.blocked = true; for (const ws of [...net.live]) await ws.close();
      await p.waitForFunction(() => !window.__obt.state().connected, null, { timeout: 15000 }); };
    const type = async (s) => { await p.locator('#obt-editor .ProseMirror').click(); await p.keyboard.press('End'); await p.keyboard.type(s); };
    const status = (re, ms = 10000) => p.waitForFunction((src) => new RegExp(src).test(window.__obt.state().status), re.source, { timeout: ms })
      .then(() => true, () => false);
    const state = () => p.evaluate(() => ({ status: window.__obt.state().status, draftOk: window.__obt.state().draftOk }));
    // is this note's draft key stored? (never creates the database: a bare open would create an empty v1 without the store)
    const stored = () => p.evaluate(async () => {
      if (!(await indexedDB.databases()).some((d) => d.name === 'obt-drafts')) return false;
      return new Promise((res) => { const r = indexedDB.open('obt-drafts'); r.onerror = () => res(null);
        r.onsuccess = () => { const db = r.result; if (!db.objectStoreNames.contains('drafts')) { db.close(); res(false); return; }
          const q = db.transaction('drafts').objectStore('drafts').get(window.__obt.draftKey()); q.onsuccess = () => { db.close(); res(q.result !== undefined); }; q.onerror = () => { db.close(); res(null); }; }; });
    });
    // leaving now: does the browser ask (beforeunload)? the prompt is dismissed, the page stays
    const leaveWarns = async () => {
      let asked = false; const h = async (d) => { asked = d.type() === 'beforeunload'; await d.dismiss(); };
      p.on('dialog', h); await p.close({ runBeforeUnload: true }); await p.waitForTimeout(1000); p.off('dialog', h);
      return asked && !p.isClosed();
    };
    return { ctx, p, net, offline, type, status, state, stored, leaveWarns, tag: name };
  }
  const check = (tag, cond, msg, extra) => { if (!cond) failures.push(`${tag}: ${msg}${extra ? ` ${JSON.stringify(extra)}` : ''}`); };
  // offline edit stored -> lose the store via `lose` -> warning before any further edit -> one keystroke stores it again
  async function lossCase(tag, lose, { recovers = true, removes = true, reconnect = false } = {}) {
    const s = await open(tag);
    const marker = `${tag}-${Date.now()}`;
    try {
      await s.offline(); await s.type(` ${marker}`);
      check(tag, await s.status(PROTECTED), 'never reached the protected offline status', await s.state());
      check(tag, await s.stored(), 'draft key not stored before the loss');
      await lose(s);
      check(tag, await s.status(UNPROTECTED, 5000), 'status not switched to "not protected" after the loss', await s.state());
      const st = await s.state(); report[tag] = { afterLoss: st };
      check(tag, st.draftOk === false, 'draftOk still true after the loss');
      if (removes) check(tag, (await s.stored()) === false, 'draft key still stored after the loss (the loss was not real)');
      check(tag, await s.leaveWarns(), 'leaving did not raise the beforeunload prompt');
      await s.type('x');
      if (recovers) {
        check(tag, await s.status(PROTECTED), 'next keystroke did not restore the protected status', await s.state());
        check(tag, await s.stored(), 'draft key not stored again after the next keystroke');
      } else {
        await s.p.waitForTimeout(1500);
        check(tag, UNPROTECTED.test((await s.state()).status), 'claims protection although the store cannot be written', await s.state());
      }
      report[tag].end = await s.state();
      if (reconnect) {                      // back online: the offline marker reaches the server (fresh page shows it)
        s.net.blocked = false;
        check(tag, await s.status(/^Saved$/, 45000), 'not saved after reconnecting', await s.state());
        const q = await s.ctx.newPage(); await q.goto(BASE + TASK + '?obt_debug=1', { waitUntil: 'load' });
        await q.waitForFunction(() => window.__obt?.state().synced, null, { timeout: 30000 }).catch(() => {});
        const has = await q.evaluate((m) => document.querySelector('#obt-editor')?.textContent.includes(m), marker);
        check(tag, has, 'offline marker missing on a fresh page after reconnecting'); report[tag].markerSaved = has;
      }
    } finally { await s.ctx.close(); }
  }
  const cdpClear = async (s) => { const cdp = await s.ctx.newCDPSession(s.p);
    await cdp.send('Storage.clearDataForOrigin', { origin: BASE, storageTypes: 'indexeddb' }); await cdp.detach(); };
  const otherPage = async (s, fn) => { const o = await s.ctx.newPage(); await o.goto(BASE + '/', { waitUntil: 'load' });
    const r = await o.evaluate(fn); await o.close(); return r; };

  try {
    // (a) the reported reproduction
    await lossCase('a-clear', cdpClear, { reconnect: true });
    // (b) devtools-style deletion from another page: must not be blocked by Notes' connection
    await lossCase('b-delete', async (s) => {
      const r = await otherPage(s, () => new Promise((res) => { const d = indexedDB.deleteDatabase('obt-drafts');
        d.onsuccess = () => res('deleted'); d.onerror = () => res('error'); d.onblocked = () => res('blocked'); setTimeout(() => res('timeout'), 5000); }));
      check('b-delete', r === 'deleted', `deleteDatabase -> ${r}`);
    });
    // (d) another page upgrades the database (store kept): Notes lets go and no longer claims protection (its v1 writes now fail)
    await lossCase('d-upgrade', async (s) => {
      const r = await otherPage(s, () => new Promise((res) => { const o = indexedDB.open('obt-drafts', 2);
        o.onsuccess = () => { o.result.close(); res('upgraded'); }; o.onerror = () => res('error'); o.onblocked = () => res('blocked'); setTimeout(() => res('timeout'), 5000); }));
      check('d-upgrade', r === 'upgraded', `open v2 -> ${r}`);
    }, { recovers: false, removes: false });
    // (c) everything saved: a clear changes nothing
    {
      const s = await open('c-saved');
      try {
        await s.type(` c-saved-${Date.now()}`);
        check('c-saved', await s.status(/^Saved$/, 15000), 'edit not saved online', await s.state());
        await cdpClear(s); await s.p.waitForTimeout(1500);
        const st = await s.state(); report['c-saved'] = st;
        check('c-saved', st.status === 'Saved', 'status changed by a clear with nothing unsaved', st);
      } finally { await s.ctx.close(); }
    }
    // (e) blocked storage: open() throws -> warning (scenario 43 path); storage back -> the next keystroke protects again
    {
      const s = await open('e-blocked', () => {
        window.__obtBlockIdb = true; const o = IDBFactory.prototype.open;
        IDBFactory.prototype.open = function (n, ...a) { if (n === 'obt-drafts' && window.__obtBlockIdb) throw new DOMException('blocked by test', 'SecurityError'); return o.call(this, n, ...a); };
      });
      try {
        await s.offline(); await s.type(` e-blocked-${Date.now()}`);
        check('e-blocked', await s.status(UNPROTECTED), 'blocked storage did not show "not protected"', await s.state());
        await s.p.evaluate(() => { window.__obtBlockIdb = false; });
        await s.type('y');
        check('e-blocked', await s.status(PROTECTED), 'storage available again but not protected after a keystroke', await s.state());
        check('e-blocked', await s.stored(), 'draft key not stored after storage came back');
        report['e-blocked'] = await s.state();
      } finally { await s.ctx.close(); }
    }
  } catch (e) { failures.push(`error: ${e.message}`); }
  return { failures, report };
}
