// SPDX-License-Identifier: MPL-2.0
// Notes pop-out (plan .trial/plans/popout-editors/plan-v6.md §8). Run with the Playwright MCP: browser_run_code_unsafe with this file as
// `filename`, after test/notes_toolbar_v23_fixtures.rb (set TASK below). Own browser contexts (admin editor, synthetic viewer); passwords
// are served by route.fulfill from the local secret files and never appear in the report. The sync socket is proxied with
// ctx.routeWebSocket so the offline cases can sever it deterministically. Writes only into the disposable task's note and RESTORES
// versions of it (the fixture's cleanup removes the project). Returns { failures, info }: `failures` must be empty.
async (page) => {
  const BASE = 'http://127.0.0.1:3000'   /* SciNote app under test: edit for your instance (this MCP script cannot read env vars) */;
  const TASK = null /* task id printed by notes_toolbar_v23_fixtures.rb */;
  const SECRETS = null   /* directory holding admin_password and obt_v23_viewer_password (local secrets, never printed) */;
  const SHOTS = null   /* directory for screenshots (or null: none) */;
  const SYNC = /:3100/;   /* the Notes WebSocket (sync server) */
  const failures = []; const info = {};
  if (!TASK || !SECRETS) return { failures: ['TASK / SECRETS not set'] };
  const fail = (m) => failures.push(m);
  const check = (name, cond, detail = '') => { if (!cond) fail(`${name}${detail ? `: ${detail}` : ''}`); };
  const shot = async (p, name) => { if (SHOTS) await p.screenshot({ path: SHOTS + name }).catch(() => {}); };
  const TASK_URL = `${BASE}/modules/${TASK}/protocols`, POP_URL = `${TASK_URL}?obt_popout=notes`;
  const NEW_TEXT = /This note is also open in another window or tab \(yours or someone else's\)\. Close the others, then try again\./;
  const PROTECTED = /on this device \(offline\)/, UNPROTECTED = /not protected on this device/;
  const browser = page.context().browser();
  const contexts = [];
  // core's own task page throws during Turbolinks Back/Forward ("reading 'nextSibling'" in Vue's removeFragment, a jQuery Data.get key)
  // also WITHOUT the pop-out (verified on the normal task page): exactly these two signatures are recorded in info, not failures, while
  // section 2 runs; any other page error fails
  const coreNav = { on: false, errors: [] };
  const CORE_NAV_ERR = /reading 'nextSibling'|reading 'jQuery\d+'/;
  // a context: signed in, sync socket proxied (net.blocked: new sockets are closed at once), dialogs recorded and accepted
  const session = async (email, pwFile, { viewport = { width: 1400, height: 950 }, init = null, ...extra } = {}) => {
    const ctx = await browser.newContext({ viewport, ...extra }); contexts.push(ctx);
    const net = { blocked: false, live: new Set(), restoreVersions: [] }, dialogs = [];
    await ctx.route(`${BASE}/__obt_check_pw`, (r) => r.fulfill({ path: SECRETS + pwFile, contentType: 'text/plain' }));
    // (both ends explicitly: a page-side close is forwarded to the server and vice versa; severing closes both)
    await ctx.routeWebSocket(SYNC, (ws) => {
      if (net.blocked) { ws.close(); return; }
      const server = ws.connectToServer(); const pair = { ws, server }; net.live.add(pair);
      // page -> server: record the version id of every restore request (the Restore click is bound to a version id only here)
      ws.onMessage((m) => { const t = typeof m === 'string' ? m : Buffer.from(m).toString('latin1'); const x = /"restore":\{"attempt":"[^"]*","version":"([^"]*)"/.exec(t); if (x) net.restoreVersions.push(x[1]); server.send(m); });
      server.onMessage((m) => { ws.send(m); });
      ws.onClose((code, reason) => { net.live.delete(pair); server.close({ code, reason }).catch(() => {}); });
      server.onClose((code, reason) => { net.live.delete(pair); ws.close({ code, reason }).catch(() => {}); });
    });
    if (init) await ctx.addInitScript(init);
    ctx.on('page', (p) => { p.on('dialog', (d) => { dialogs.push({ page: p, type: d.type(), message: d.message() }); d.accept().catch(() => {}); });
      p.on('pageerror', (e) => { const m = `${e.message} @ ${p.url().replace(BASE, '')} ${(e.stack || '').split('\n').slice(1, 3).join(' | ').replace(/https?:\/\/[^/]+/g, '').slice(0, 200)}`;
        if (coreNav.on && CORE_NAV_ERR.test(e.message)) coreNav.errors.push(m); else fail(`${email} pageerror: ${m}`); }); });
    const p = await ctx.newPage();
    await p.goto(`${BASE}/users/sign_in`, { waitUntil: 'load' });
    await p.evaluate(async (em) => { document.querySelector('#user_email').value = em; document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim(); }, email);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    const offline = async (q) => { net.blocked = true; for (const { ws, server } of [...net.live]) { await server.close().catch(() => {}); await ws.close().catch(() => {}); } net.live.clear(); await q.waitForFunction(() => !window.__obt.state().connected, null, { timeout: 15000 }); };
    const online = () => { net.blocked = false; };
    return { ctx, p, net, dialogs, offline, online };
  };
  const synced = (q) => q.waitForFunction(() => window.__obt?.state().synced, null, { timeout: 30000 });
  const editable = (q) => q.waitForFunction(() => window.__obt?.state().canEdit && !document.querySelector('#obt-toolbar').hidden, null, { timeout: 30000 });
  const saved = (q) => q.waitForFunction(() => /^Saved|^Synced/.test(window.__obt.state().status) && window.__obt.state().ackedSeq >= window.__obt.state().localSeq, null, { timeout: 20000 }).then(() => true, () => false);
  const text = (q) => q.evaluate(() => window.__obt.editor.getText());
  // (Tiptap applies focus() on the next animation frame: wait for it before pressing keys)
  const focusEnd = async (q) => { await q.evaluate(() => window.__obt.editor.commands.focus('end')); await q.waitForFunction(() => window.__obt.editor.view.hasFocus(), null, { timeout: 5000 }); };
  const typeEnd = async (q, s) => { await focusEnd(q); await q.keyboard.type(s); };
  const mode = (q) => q.evaluate(() => ({ strip: !!document.getElementById('obt-popout-strip'), title: document.title,
    protocolShown: [...document.querySelectorAll('.task-section')].some((n) => n.checkVisibility()),
    leftNav: [...document.querySelectorAll('.sci--layout-navigation-left')].some((n) => n.checkVisibility()) }));
  const HIDDEN = ['.task-section', '#myModuleShow', '.sci--layout-navigation-navigator', '.sci--layout-navigation-left', '.sci--layout-navigation-top',
    '.sci--layout-navigation-breadcrumbs', '.my-module-header', '#taskSecondaryMenu', '.comments-sidebar'];
  const hiddenState = (q) => q.evaluate((sels) => ({ shown: sels.filter((s) => [...document.querySelectorAll(s)].some((n) => n.checkVisibility())),
    modals: document.querySelectorAll('.modal.in, .modal.show').length }), HIDDEN);
  const openPop = async (s, how) => {
    const [pop] = await Promise.all([s.ctx.waitForEvent('page'), how()]);
    await pop.waitForLoadState('load'); return pop;
  };

  try {
    // ================= 1. opening: button (click, Enter), link, hint, new window per click, bogus value =================
    const S = await session('admin@example.org', 'admin_password', { init: () => {
      const o = window.open; window.open = function (...a) { (window.__opens = window.__opens || []).push(a); return o.apply(this, a); }; } });
    const M = S.p;
    await M.goto(`${TASK_URL}?obt_debug=1`, { waitUntil: 'load' }); await editable(M);
    const btn = M.locator('[data-obt="popout"]'), link = M.locator('[data-obt="popout-tab"]');
    check('button visible with text', (await btn.isVisible()) && (await btn.innerText()).trim() === 'Open in new window');
    check('link: plain new-tab link', (await link.getAttribute('target')) === '_blank' && (await link.getAttribute('rel')) === 'noopener'
      && (await link.getAttribute('href')) === `/modules/${TASK}/protocols?obt_popout=notes` && (await link.innerText()).trim() === 'New tab');
    await M.evaluate(() => localStorage.setItem('obt-popout-geom:notes', JSON.stringify({ w: 700, h: 640, x: 30, y: 40 })));
    const P1 = await openPop(S, () => btn.click());
    const features = await M.evaluate(() => window.__opens?.[0]);
    info.openArgs = features;
    check('window.open: popout URL, _blank, noopener + size/position hint', features && features[0] === `/modules/${TASK}/protocols?obt_popout=notes` && features[1] === '_blank'
      && /noopener/.test(features[2]) && /width=700/.test(features[2]) && /height=640/.test(features[2]) && /left=30/.test(features[2]) && /top=40/.test(features[2]), JSON.stringify(features));
    check('noopener: no opener reference', (await P1.evaluate(() => window.opener)) === null);
    const P2 = await openPop(S, async () => { await btn.focus(); await M.keyboard.press('Enter'); });
    check('Enter on the button opens another window (new window per click)', P2 !== P1 && S.ctx.pages().includes(P1));
    await P2.close();
    const T1 = await openPop(S, () => link.click());
    check('new-tab link opens the pop-out page', T1.url() === POP_URL && (await mode(T1)).strip);
    await T1.close();
    // pop-out mode: strip + title name the task; only the Notes pane is shown
    await P1.waitForSelector('#obt-toolbar:not([hidden])', { timeout: 30000 });   // (opened as a user would: no debug hooks in this window)
    const names = await M.evaluate(() => ({ task: document.querySelector('[data-task-id]') && document.title }));
    const strip = await P1.evaluate(() => { const s = document.getElementById('obt-popout-strip'); return s && { title: s.querySelector('.obt-popout-strip__title').textContent, path: s.querySelector('.obt-popout-strip__path').textContent }; });
    info.strip = strip; info.popTitle = await P1.title(); info.mainTitle = names.task;
    check('strip names the task', strip && /^Notes — OBT QA toolbar$/.test(strip.title) && /^OBT QA Toolbar \d+ \/ OBT QA toolbar$/.test(strip.path), JSON.stringify(strip));
    check('pop-out title', info.popTitle === 'Notes · OBT QA toolbar · SciNote', info.popTitle);
    const h0 = await hiddenState(P1);
    check('only the Notes pane is shown', h0.shown.length === 0, JSON.stringify(h0));
    check('no pop-out controls inside the pop-out', (await P1.locator('[data-obt="popout"], [data-obt="popout-tab"]').count()) === 0);
    check('pane fills the window', await P1.evaluate(() => { const r = document.getElementById('obt-notes-root').getBoundingClientRect(); return r.left <= 2 && r.right >= innerWidth - 20; }));
    await shot(P1, 'popout-notes.png');
    // the pop-out remembers its geometry for the next open (pagehide), only in pop-out mode
    await M.evaluate(() => localStorage.removeItem('obt-popout-geom:notes'));
    const Pg = await openPop(S, () => btn.click()); await Pg.waitForSelector('#obt-toolbar:not([hidden])', { timeout: 30000 }); await Pg.close({ runBeforeUnload: true }); await M.waitForTimeout(300);
    const geom = await M.evaluate(() => JSON.parse(localStorage.getItem('obt-popout-geom:notes') || 'null'));
    check('pop-out stored its geometry', geom && [geom.w, geom.h, geom.x, geom.y].every(Number.isFinite), JSON.stringify(geom));
    // an invalid mode value renders the normal page
    const B0 = await S.ctx.newPage(); await B0.goto(`${TASK_URL}?obt_popout=bogus`, { waitUntil: 'load' });
    const mb = await mode(B0);
    check('?obt_popout=bogus = normal page', !mb.strip && mb.protocolShown && !/^Notes ·/.test(mb.title), JSON.stringify(mb));
    await B0.close();
    // the link works without the bundle (no handler involved): notes.js blocked in a fresh page
    await S.ctx.route(/\/obt\/assets\/notes\.js/, (r) => r.abort());
    const NB = await S.ctx.newPage(); await NB.goto(TASK_URL, { waitUntil: 'load' }); await NB.waitForTimeout(1000);
    check('without notes.js: button stays hidden', await NB.locator('[data-obt="popout"]').isHidden());
    const T2 = await openPop(S, () => NB.locator('[data-obt="popout-tab"]').click());
    check('without notes.js: the link still opens the pop-out page', (await mode(T2)).strip);
    await T2.close(); await NB.close();
    await S.ctx.unroute(/\/obt\/assets\/notes\.js/);
    // controls keep their visible text at 390 px and at 640 CSS px (the layout width of a 1280 px window at 200 % zoom; a real browser
    // zoom pass is a manual check); and a narrow pop-out (390 px) fills its window without sideways scrolling
    for (const [w, dsf] of [[390, 1], [640, 1]]) {
      const c = await browser.newContext({ viewport: { width: w, height: 800 }, deviceScaleFactor: dsf }); contexts.push(c);
      await c.route(`${BASE}/__obt_check_pw`, (r) => r.fulfill({ path: SECRETS + 'admin_password', contentType: 'text/plain' }));
      const q = await c.newPage();
      await q.goto(`${BASE}/users/sign_in`, { waitUntil: 'load' });
      await q.evaluate(async () => { document.querySelector('#user_email').value = 'admin@example.org'; document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim(); });
      await Promise.all([q.waitForNavigation({ waitUntil: 'load' }), q.locator('form#new_user [type=submit]').click()]);
      await q.goto(TASK_URL, { waitUntil: 'load' }); await q.waitForSelector('[data-obt="popout"]:not([hidden])', { timeout: 30000 });
      const m = await q.evaluate(() => ['popout', 'popout-tab'].map((k) => { const e = document.querySelector(`[data-obt="${k}"]`); const r = e.getBoundingClientRect();
        return { k, text: e.innerText.trim(), clipped: e.scrollWidth > e.clientWidth + 1, inside: r.left >= 0 && r.right <= document.documentElement.clientWidth + 1 && r.width > 0 }; }));
      check(`${w}px: controls show their full text`, m.every((x) => !x.clipped && x.inside && x.text), JSON.stringify(m));
      if (w === 390) {
        await shot(q, 'popout-controls-390.png');
        await q.goto(POP_URL, { waitUntil: 'load' }); await q.waitForSelector('#obt-toolbar:not([hidden])', { timeout: 30000 });
        const n = await q.evaluate(() => { const r = document.getElementById('obt-notes-root').getBoundingClientRect(); const de = document.documentElement;
          return { hscroll: de.scrollWidth - de.clientWidth, left: Math.round(r.left), right: Math.round(r.right), vw: de.clientWidth, strip: !!document.getElementById('obt-popout-strip') }; });
        check('390px pop-out: fills the window, no sideways scrolling', n.strip && n.hscroll <= 1 && n.left <= 2 && n.right >= n.vw - 2, JSON.stringify(n));
        await shot(q, 'popout-narrow-390.png');
      }
      await c.close();
    }

    // ================= 2. Back / Forward inside the pop-out =================
    coreNav.on = true;
    // a real link activation (Turbolinks' own click handling): the pop-out shows no core links, so the test adds one to the strip
    await P1.evaluate((u) => { const a = document.createElement('a'); a.href = u; a.id = 'obt-test-link'; a.textContent = 'Results'; document.getElementById('obt-popout-strip').append(a); }, `/modules/${TASK}/results`);
    await P1.locator('#obt-test-link').click();
    // (the normal page is fully rendered - left navigation shown, Turbolinks idle - before asserting and before going Back)
    const normalReady = () => P1.waitForFunction(() => !document.getElementById('obt-popout-strip') && /\/results/.test(location.pathname)
      && [...document.querySelectorAll('.sci--layout-navigation-left')].some((n) => n.checkVisibility()) && !document.documentElement.hasAttribute('data-turbolinks-preview'), null, { timeout: 30000 }).catch(() => {});
    await normalReady(); await P1.waitForTimeout(1000);
    let m1 = await mode(P1);
    check('link from the pop-out -> normal page (no mode, core title, navigation shown)', !m1.strip && !/^Notes ·/.test(m1.title) && m1.leftNav, JSON.stringify(m1));
    await P1.evaluate(() => history.back());
    await P1.waitForFunction(() => !!document.getElementById('obt-popout-strip'), null, { timeout: 30000 }).catch(() => {});
    await P1.waitForTimeout(500);
    m1 = await mode(P1);
    check('Back -> pop-out mode, strip and pop-out title', m1.strip && m1.title === 'Notes · OBT QA toolbar · SciNote' && !m1.leftNav && !m1.protocolShown, JSON.stringify(m1));
    await P1.waitForTimeout(1000);
    await P1.evaluate(() => history.forward());
    await normalReady(); await P1.waitForTimeout(500);
    m1 = await mode(P1);
    check('Forward -> normal page again', !m1.strip && !/^Notes ·/.test(m1.title) && m1.leftNav, JSON.stringify(m1));
    await P1.goto(`${POP_URL}&obt_debug=1`, { waitUntil: 'load' }); await editable(P1); await P1.waitForTimeout(1000);
    coreNav.on = false; info.coreNavErrors = coreNav.errors;

    // ================= 3. Notes mode is usable; hidden core UI stays unreachable =================
    // Tab / Shift+Tab never land in hidden parts
    await P1.evaluate(() => document.activeElement?.blur());
    const focusTrail = [];
    for (let i = 0; i < 45; i++) { await P1.keyboard.press(i < 30 ? 'Tab' : 'Shift+Tab'); focusTrail.push(await P1.evaluate(() => { const a = document.activeElement;
      return { ok: !a || a === document.body || (a.checkVisibility() && !!a.closest('#obt-notes-root, #obt-popout-strip, .obt-menu, .obt-panel, dialog[open]')),
        inHidden: !!a?.closest('.task-section, #myModuleShow, .sci--layout-navigation-left, .sci--layout-navigation-top, .sci--layout-navigation-breadcrumbs, .my-module-header, #taskSecondaryMenu, .comments-sidebar, #obtNavigatorPane'), d: `${a?.tagName}.${a?.className}`.slice(0, 60) }; })); }
    check('Tab / Shift+Tab never reach hidden core UI', focusTrail.every((x) => x.ok && !x.inHidden), JSON.stringify(focusTrail.filter((x) => !x.ok || x.inHidden)));
    // Enter / Escape / Alt+F10 in Notes: hidden containers stay hidden, no core modal opens
    const before = await hiddenState(P1);
    await focusEnd(P1);
    const perKey = [];
    for (const k of ['Enter', 'Escape', 'Alt+F10', 'Escape', 'Escape', 'blur', 'Escape']) {
      if (k === 'blur') { await P1.evaluate(() => document.activeElement?.blur()); continue; }
      await P1.keyboard.press(k); await P1.waitForTimeout(150); perKey.push({ k, ...(await hiddenState(P1)) });
    }
    check('keys in Notes: after EACH key hidden core UI stays hidden and no core modal opens', perKey.every((x) => x.shown.length === 0 && x.modals === before.modals), JSON.stringify({ before, perKey }));
    // Versions dialog opens, pages through and closes
    await P1.getByRole('button', { name: 'Versions', exact: true }).click();
    await P1.waitForSelector('#obt-versions[open] .obt-versions__list button', { timeout: 15000 }).catch(() => fail('Versions list not shown in the pop-out'));
    if (await P1.locator('.obt-versions__list button').count()) { await P1.locator('.obt-versions__list button').first().click(); await P1.waitForTimeout(800); }
    check('Versions: a version is shown', (await P1.locator('.obt-versions__view').innerText()).trim().length > 0);
    await P1.locator('#obt-versions [data-close]').click();
    check('Versions closes', !(await P1.evaluate(() => !!document.getElementById('obt-versions')?.open)));
    await editable(P1).catch(async () => fail(`pop-out not editable after Versions: ${JSON.stringify(await P1.evaluate(() => window.__obt.state()))}`));
    // toolbar menu, "/" list, mention picker and the shortcut reference (no Protocol pointer in the pop-out)
    await P1.locator('#obt-toolbar [data-cmd="insert"]').click();
    check('Insert menu opens', await P1.locator('.obt-menu[role=menu]').isVisible()); await P1.keyboard.press('Escape');
    check('Insert menu closes', (await P1.locator('.obt-menu').count()) === 0);
    await P1.evaluate(() => window.__obt.editor.commands.setContent('<p>popout check</p><p></p>')); await focusEnd(P1);
    await P1.keyboard.type('/');
    check('"/" list opens', await P1.waitForSelector('#obt-slash-list', { timeout: 5000 }).then(() => true, () => false)); await P1.keyboard.press('Escape');
    await P1.keyboard.type('x @');
    check('mention picker opens', await P1.waitForSelector('#obt-mention-list', { timeout: 5000 }).then(() => true, () => false)); await P1.keyboard.press('Escape');
    await P1.keyboard.press('Alt+Shift+K');
    const refRows = await P1.evaluate(() => [...document.querySelectorAll('#obt-shortcuts tr[data-id]')].map((r) => r.dataset.id));
    check('shortcut reference in the pop-out, without the Protocol pointer', refRows.includes('bold') && !refRows.includes('protocolHelp'), JSON.stringify(refRows));
    await P1.keyboard.press('Escape');
    const after2 = await hiddenState(P1);
    check('after menus / pickers: hidden core UI still hidden, no core modal', after2.shown.length === 0 && after2.modals === before.modals, JSON.stringify(after2));

    // ================= 4. collaboration main <-> pop-out =================
    await P1.evaluate(() => window.__obt.editor.commands.setContent('<p>collab base</p>')); await saved(P1);
    await P1.bringToFront(); await typeEnd(P1, ' from-popout');
    await M.waitForFunction(() => window.__obt.editor.getText().includes('from-popout'), null, { timeout: 15000 }).catch(() => fail('main window did not get the pop-out edit'));
    await M.bringToFront(); await typeEnd(M, ' from-main');
    await P1.waitForFunction(() => window.__obt.editor.getText().includes('from-main'), null, { timeout: 15000 }).catch(() => fail('pop-out did not get the main edit'));
    check('both Saved', (await saved(P1)) && (await saved(M)));
    // viewer pop-out: read-only
    const V = await session('obt-v23-viewer@example.invalid', 'obt_v23_viewer_password');
    await V.p.goto(`${POP_URL}&obt_debug=1`, { waitUntil: 'load' });
    await V.p.waitForFunction(() => /Read only/.test(document.getElementById('obt-status')?.textContent || ''), null, { timeout: 30000 }).catch(() => fail('viewer pop-out not read only'));
    check('viewer pop-out: strip, no toolbar, not editable', (await mode(V.p)).strip && (await V.p.locator('#obt-toolbar').isHidden()) && !(await V.p.evaluate(() => window.__obt.editor.isEditable)));
    check('viewer pop-out: shortcut reference button in the header', await V.p.locator('[data-obt="shortcuts"]').isVisible());
    await shot(V.p, 'popout-viewer.png');
    await V.ctx.close();

    // ================= 5. restore: blocked by the other window in both directions, works once it is closed =================
    // normalized text of a note's HTML, the same way for every source (editor getHTML(), the server's fallback, a version), as a JSON
    // string of segments (one per block boundary, in document order) each holding its lines (split at <br>): structured tokens, no
    // sentinel characters. Text around nested blocks is kept; whitespace runs inside a line collapse to one space (meaningful spaces
    // kept); a segment is dropped only when it has neither text nor a <br> (so "<p><br><br></p>" survives as blank lines).
    // Runs in the page (self-contained: Playwright serializes it).
    const normHtml = (html) => {
      const root = document.createElement('div'); root.innerHTML = html;
      const BLOCK = /^(P|H[1-6]|LI|PRE|BLOCKQUOTE|TD|TH|TR|DT|DD|FIGCAPTION|FIGURE|DIV|SECTION|ARTICLE|ASIDE|DETAILS|SUMMARY|TABLE|THEAD|TBODY|UL|OL|DL|HR)$/;
      const segs = []; let seg = { lines: [''], br: false };
      const cut = () => { segs.push(seg); seg = { lines: [''], br: false }; };
      const walk = (n) => {
        if (n.nodeType === 3) {
          if (n.parentElement && n.parentElement.closest('pre')) {   // preformatted text: newlines are visible line breaks
            n.nodeValue.split(/\r?\n/).forEach((part, k) => { if (k) { seg.lines.push(''); seg.br = true; } seg.lines[seg.lines.length - 1] += part; });
          } else seg.lines[seg.lines.length - 1] += n.nodeValue;
          return;
        }
        if (n.nodeType !== 1) return;
        if (n.nodeName === 'BR') { seg.lines.push(''); seg.br = true; return; }
        const block = BLOCK.test(n.nodeName);
        if (block) cut();
        n.childNodes.forEach(walk);
        if (block) cut();
      };
      root.childNodes.forEach(walk); cut();
      return JSON.stringify(segs.map((x) => ({ lines: x.lines.map((l) => l.replace(/\s+/g, ' ').trim()), br: x.br }))
        .filter((x) => x.br || x.lines.some(Boolean)).map((x) => x.lines));
    };
    // select version row i (row i = versions[i] of the list response the dialog rendered) and return the normalized text of EXACTLY
    // that version: the dialog's own response for <versionsUrl>/<that id>, and only after the view shows it with its Restore button
    const selectVersion = async (q, list, i) => {
      const want = `${list.vu}/${list.versions[i].id}`;
      const [resp] = await Promise.all([
        q.waitForResponse((r) => r.request().method() === 'GET' && new URL(r.url()).pathname === want, { timeout: 15000 }),
        q.locator('.obt-versions__list button').nth(i).click()]);
      const j = await resp.json();
      const bound = await q.waitForFunction((lbl) => { const v = document.querySelector('.obt-versions__view');
        return !!v && /Loading/.test(v.textContent) === false && (v.querySelector('.obt-versions__meta')?.textContent || '').startsWith(lbl); }, j.label, { timeout: 15000 }).then(() => true, () => false);
      await q.waitForTimeout(300);
      if (!bound || !j.restorable || !(await q.locator('.obt-versions__restore').count())) return null;
      return q.evaluate(normHtml, j.html);
    };
    // the persisted note as the server renders it (the task page's read-only fallback of a fresh GET): raw text and normalized text
    const persisted = async (q) => { const f = await q.evaluate(async (u) => { const r = await fetch(u, { credentials: 'same-origin', cache: 'no-store' }); if (!r.ok) return null;
      const e = new DOMParser().parseFromString(await r.text(), 'text/html').getElementById('obt-fallback'); return e ? { raw: e.textContent, html: e.innerHTML } : null; }, TASK_URL);
      return f ? { raw: f.raw, norm: await q.evaluate(normHtml, f.html) } : { raw: null, norm: null }; };
    const editorNorm = async (q) => q.evaluate(normHtml, await q.evaluate(() => window.__obt.editor.getHTML()));
    // self-test of the comparison: a changed space, a merged block or a changed word must all count as different
    const n = (h) => M.evaluate(normHtml, h);
    const selfTest = { space: (await n('<p>a b</p>')) !== (await n('<p>ab</p>')), blocks: (await n('<p>a</p><p>b</p>')) !== (await n('<p>ab</p>')),
      word: (await n('<p>a b</p>')) !== (await n('<p>a c</p>')), collapse: (await n('<p>a  \n b</p>')) === (await n('<p>a b</p>')),
      br: (await n('<p>a<br>b</p>')) !== (await n('<p>ab</p>')), emptyBlock: (await n('<p>x y</p><p></p>')) === (await n('<p>x y</p>')),
      nestedText: (await n('<blockquote>before<p>kept</p>after</blockquote>')) !== (await n('<blockquote><p>kept</p></blockquote>')),
      blankLine: (await n('<p>a<br><br>b</p>')) !== (await n('<p>a<br>b</p>')), order: (await n('<p>a</p><p>b</p>')) !== (await n('<p>b</p><p>a</p>')),
      blankSegment: (await n('<p>a</p><p><br><br></p><p>b</p>')) !== (await n('<p>a</p><p>b</p>')),
      preNewline: (await n('<pre>a\nb</pre>')) !== (await n('<pre>a b</pre>')) && (await n('<pre>a\nb</pre>')) === (await n('<pre>a<br>b</pre>')),
      lineBreakVsJoin: (await n('<p>a<br>b</p>')) !== (await n('<p>ab</p>')),
      privateUseChars: (await n('<p>a\uE000b</p>')) !== (await n('<p>a<br>b</p>')) && (await n('<p>a\uE001b</p>')) !== (await n('<p>a</p><p>b</p>')) };
    info.normSelfTest = selfTest;
    check('text comparison self-test ("a b" vs "ab", merged blocks, changed word differ; whitespace runs collapse)', Object.values(selfTest).every(Boolean), JSON.stringify(selfTest));
    const restore = async (q, sess, expectReload) => {
      const vu = await q.evaluate(() => new URL(document.getElementById('obt-notes-root').dataset.versionsUrl, location.href).pathname);
      const [listResp] = await Promise.all([
        q.waitForResponse((r) => r.request().method() === 'GET' && new URL(r.url()).pathname === vu, { timeout: 15000 }),
        q.getByRole('button', { name: 'Versions', exact: true }).click()]);
      const list = { vu, versions: (await listResp.json()).versions };
      await q.waitForSelector('#obt-versions[open] .obt-versions__list button', { timeout: 15000 });
      const nb = await q.locator('.obt-versions__list button').count();
      if (nb !== list.versions.length) return { none: true, mismatch: [nb, list.versions.length] };
      // the first restorable version whose text differs from the live note (a periodic snapshot can equal the live note)
      const live = await editorNorm(q), liveSrv = (await persisted(q)).norm;
      let idx = -1, want = null;
      for (let i = 0; i < nb; i++) {
        if (i >= list.versions.length) break;
        const t = await selectVersion(q, list, i);
        if (t != null && t !== live && t !== liveSrv) { idx = i; want = t; break; }
      }
      if (idx < 0) return { none: true };
      await q.evaluate(() => { window.__sameDocToken = 1; });             // gone in a NEW document
      // (a document navigation resolves with a Response; a same-document history/hash change resolves with null)
      // new-document loads of this page, observed from before the click until the end of the window
      // (and every main-frame navigation commit - a document swap, incl. one restored from the back/forward cache, or a history change)
      let loads = 0, commits = 0; const onLoad = () => { loads += 1; }; const onNav = (f) => { if (f === q.mainFrame()) commits += 1; };
      q.on('load', onLoad); q.on('framenavigated', onNav);
      const nav = expectReload ? q.waitForNavigation({ waitUntil: 'load', timeout: 60000 }).then((resp) => !!resp, () => false) : null;
      // baselines immediately before the click, whitespace kept: the editor and the server's copy
      const edBefore = await q.evaluate(() => window.__obt.editor.getText()), srvBeforeAll = await persisted(q), srvBefore = srvBeforeAll.raw;
      // (success requires BOTH copies to differ from the selected version right before the click)
      const edBeforeNorm = await editorNorm(q), differedBefore = srvBeforeAll.norm != null && edBeforeNorm !== want && srvBeforeAll.norm !== want;
      const n0 = sess.dialogs.length, v0 = sess.net.restoreVersions.length;                                      // dialogs from the Restore click on (confirm + answer)
      await q.locator('.obt-versions__restore').click();
      const navigated = expectReload ? await nav : (await q.waitForTimeout(10000), false);   // refusal: the full 10 s AFTER the click
      q.off('load', onLoad); q.off('framenavigated', onNav);
      // a refusal must keep the SAME document for the whole window: the token must still be there after it (an evaluation that fails
      // because the page was replaced counts as a reload)
      const tokenGone = await q.evaluate(() => window.__sameDocToken === undefined).catch(() => true);
      const newDoc = expectReload ? (navigated && tokenGone) : (tokenGone || loads > 0 || commits > 0);
      const after = sess.dialogs.slice(n0), msgs = after.map((d) => d.message);
      // the refusal must come from THIS page: its first dialog is the Restore confirmation, a later alert carries the refusal text
      const ci = after.findIndex((d) => d.page === q && d.type === 'confirm' && /^Restore the version/.test(d.message));
      const refusedHere = ci >= 0 && after.slice(ci + 1).some((d) => d.page === q && d.type === 'alert' && NEW_TEXT.test(d.message));
      let same = null, syncedAfter = null, unchanged = null, serverSame = null;
      if (!expectReload) {                                                 // refused: nothing restored, in the editor or on the server
        const ed = await q.evaluate(() => window.__obt.editor.getText()).catch(() => null);
        const srvAfter = await persisted(q), edNormAfter = await editorNorm(q).catch(() => null);
        // raw text AND the line/block-preserving form, each against its own pre-click baseline
        unchanged = srvBefore != null && ed === edBefore && srvAfter.raw === srvBefore && edNormAfter === edBeforeNorm && srvAfter.norm === srvBeforeAll.norm;
      }
      if (newDoc) {
        syncedAfter = await q.waitForFunction(() => window.__obt?.state().synced, null, { timeout: 60000 }).then(() => true, () => false);
        same = syncedAfter && (await editorNorm(q)) === want;
        serverSame = (await persisted(q)).norm === want;                   // the server's copy is the selected version too
      }
      // the restore request sent by this click names exactly the selected version (by id)
      const sentIds = sess.net.restoreVersions.slice(v0), idBound = sentIds.length === 1 && sentIds[0] === String(list.versions[idx].id);
      return { msgs, sentIds, idBound, refusedHere, reloaded: newDoc, loads, commits, unchanged, same, serverSame, syncedAfter, differedBefore };
    };
    await saved(M); await saved(P1);
    let r = await restore(P1, S, false);
    info.restoreFromPopout = r;
    check('restore from the pop-out while the main page is open: refused with the new text', !r.none && r.refusedHere && r.idBound && !r.reloaded && r.unchanged, JSON.stringify(r));
    await P1.keyboard.press('Escape').catch(() => {}); await P1.evaluate(() => document.getElementById('obt-versions')?.close());
    await editable(P1);
    r = await restore(M, S, false);
    info.restoreFromMain = r;
    check('restore from the main page while the pop-out is open: refused with the new text', !r.none && r.refusedHere && r.idBound && !r.reloaded && r.unchanged, JSON.stringify(r));
    await M.evaluate(() => document.getElementById('obt-versions')?.close());
    // close the main page -> restore from the pop-out works (the pop-out reloads and stays in pop-out mode)
    await M.close();
    await P1.waitForTimeout(1500);
    await P1.evaluate((t) => window.__obt.editor.commands.setContent(`<p>${t}</p>`), `live before restore ${Date.now()}`); await saved(P1);
    r = await restore(P1, S, true);
    info.restoreFromPopoutAlone = r;
    check('restore from the pop-out alone: done (page reloaded, note = the version)', !r.none && r.reloaded && r.syncedAfter && r.differedBefore && r.idBound && r.same && r.serverSame && !r.msgs.some((m) => NEW_TEXT.test(m)), JSON.stringify(r));
    check('after the restore reload: still in pop-out mode', (await mode(P1)).strip);
    // other direction: main page alone (pop-out closed) -> works
    const M2 = await S.ctx.newPage(); await M2.goto(`${TASK_URL}?obt_debug=1`, { waitUntil: 'load' }); await editable(M2);
    await P1.close(); await M2.waitForTimeout(1500);
    await M2.evaluate((t) => window.__obt.editor.commands.setContent(`<p>${t}</p>`), `live before restore ${Date.now()}`); await saved(M2);
    r = await restore(M2, S, true);
    info.restoreFromMainAlone = r;
    check('restore from the main page alone: done (page reloaded, note = the version)', !r.none && r.reloaded && r.syncedAfter && r.differedBefore && r.idBound && r.same && r.serverSame && !r.msgs.some((m) => NEW_TEXT.test(m)), JSON.stringify(r));
    await M2.close();

    // ================= 6. offline recovery in the pop-out (one context, sync socket severed by the test) =================
    {
      const O = await session('admin@example.org', 'admin_password');
      const main = O.p; await main.goto(`${TASK_URL}?obt_debug=1`, { waitUntil: 'load' }); await editable(main);
      let pop = await O.ctx.newPage(); await pop.goto(`${POP_URL}&obt_debug=1`, { waitUntil: 'load' }); await editable(pop);
      await main.close();
      await O.offline(pop);
      const MARK = `offline-marker-${Date.now()}`;
      await typeEnd(pop, ` ${MARK}`);
      // (the draft key needs the room id, which a page learns only from the sync server: a page reopened while sync is blocked reads
      // the draft under the key recorded before)
      const draftHas = (q, mk, k = null) => q.evaluate(async ([m, k0]) => {
        const key = k0 || window.__obt?.draftKey?.(); if (!key) return null;
        return new Promise((res) => { const o = indexedDB.open('obt-drafts'); o.onerror = () => res(null);
          o.onsuccess = () => { const db = o.result; if (!db.objectStoreNames.contains('drafts')) { db.close(); res(false); return; }
            const g = db.transaction('drafts').objectStore('drafts').get(key);
            g.onsuccess = () => { db.close(); if (!g.result) { res(false); return; } const d = new window.__obt.Y.Doc(); window.__obt.Y.applyUpdate(d, new Uint8Array(g.result)); res(d.getXmlFragment('default').toString().includes(m)); };
            g.onerror = () => { db.close(); res(null); }; }; });
      }, [mk, k]);
      let stored = false;
      for (let i = 0; i < 40 && !stored; i++) { stored = await draftHas(pop, MARK); if (!stored) await pop.waitForTimeout(250); }
      check('offline: the marker reached the local draft', stored);
      const key = await pop.evaluate(() => window.__obt.draftKey());
      check('offline: status says protected on this device', PROTECTED.test(await pop.evaluate(() => window.__obt.state().status)), await pop.evaluate(() => window.__obt.state().status));
      await pop.close({ runBeforeUnload: false });
      pop = await O.ctx.newPage(); await pop.goto(`${POP_URL}&obt_debug=1`, { waitUntil: 'load' });
      await pop.waitForFunction(() => !!window.__obt, null, { timeout: 30000 }).catch(() => {});
      check('reopened pop-out (sync still blocked): the stored draft still has the marker', (await draftHas(pop, MARK, key)) === true);
      await pop.evaluate(() => { window.__noReloadToken = 'same-document'; });   // gone if anything reloads the page
      O.online();
      const back = await pop.waitForFunction((m) => window.__obt?.state().canEdit && window.__obt.editor.getText().includes(m), MARK, { timeout: 60000 }).then(() => true, () => false);
      check('recovered marker shown once sync is back (no reload)', back, JSON.stringify(await pop.evaluate(() => window.__obt?.state())));
      check('recovered and Saved', await saved(pop), await pop.evaluate(() => window.__obt.state().status));
      check('recovered without a reload (same document throughout)', (await pop.evaluate(() => window.__noReloadToken)) === 'same-document');
      // separate, documented case: type and close at once (no wait for the IndexedDB commit)
      await O.offline(pop);
      const QUICK = `quick-close-${Date.now()}`;
      await typeEnd(pop, ` ${QUICK}`); await pop.close({ runBeforeUnload: false });
      const pop2 = await O.ctx.newPage(); await pop2.goto(`${POP_URL}&obt_debug=1`, { waitUntil: 'load' });
      await pop2.waitForFunction(() => !!window.__obt, null, { timeout: 30000 }).catch(() => {});
      info.immediateCloseDraftKept = await draftHas(pop2, QUICK, key);   // recorded only (same as a normal tab)
      O.online();
      check('after the immediate close: the reopened pop-out syncs and is Saved', await saved(pop2), await pop2.evaluate(() => window.__obt.state().status));
      await O.ctx.close();
    }
    // ================= 7. IndexedDB unavailable in the pop-out: "not protected" status, recovery download on leaving =================
    {
      const I = await session('admin@example.org', 'admin_password', { init: () => {
        const o = IDBFactory.prototype.open; IDBFactory.prototype.open = function (n, ...a) { if (n === 'obt-drafts') throw new DOMException('blocked by test', 'SecurityError'); return o.call(this, n, ...a); }; } });
      const pop = I.p; await pop.goto(`${POP_URL}&obt_debug=1`, { waitUntil: 'load' }); await editable(pop);
      await I.offline(pop);
      await typeEnd(pop, ` unprotected-${Date.now()}`);
      check('IndexedDB blocked: "not protected" status in the pop-out', await pop.waitForFunction((src) => new RegExp(src).test(window.__obt.state().status), UNPROTECTED.source, { timeout: 10000 }).then(() => true, () => false),
        await pop.evaluate(() => window.__obt.state().status));
      await pop.evaluate((u) => window.Turbolinks.visit(u), `/modules/${TASK}/results`);   // leave inside the pop-out (the leave prompt is accepted)
      await pop.waitForSelector('.obt-recovery', { timeout: 15000 }).catch(() => {});
      check('recovery notice with a download appears', (await pop.locator('.obt-recovery').count()) > 0 && /Download/.test(await pop.locator('.obt-recovery').first().innerText()));
      info.leavePrompt = I.dialogs.map((d) => d.type);
      I.online();
      await I.ctx.close();
    }
  } catch (e) {
    fail(`exception: ${e.message}`);
    for (const c of contexts) for (const q of c.pages()) info[`state ${q.url().replace(BASE, '')}`] = await q.evaluate(() => window.__obt?.state?.()).catch(() => null);
  } finally {
    for (const c of contexts) await c.close().catch(() => {});
  }
  return { failures, info };
}
