// SPDX-License-Identifier: MPL-2.0
// Rollout + restore checks for schema v3 (plan-v34), on the disposable task of notes_toolbar_v23_fixtures.rb. Run with the Playwright MCP
// (browser_run_code_unsafe, filename). Own browser contexts; the admin password is served by route.fulfill and never reported.
//  a) an UNSYNCED local draft written by a schema-v2 page (IndexedDB key with the v2 fingerprint) holding text the note does not have:
//     the v3 page never merges it (the live note stays without that text), the existing banner offers it, and its Download (.md)
//     contains the text. The synthetic draft is removed afterwards.
//  b) a stale v2 client (the pre-change notes.js, served by route.fulfill from OLD_BUNDLE) against the v3 sync server: told to reload,
//     then read-only ("different versions"); it writes nothing.
//  c) the normal Versions -> "Restore this version" flow on a v3 note with a callout, bound to a version this run created (the "Before
//     restoring a version" entry of a first restore): after a later edit, restoring it gives back exactly that state (JSON) and description.
async (page) => {
  const BASE = 'http://127.0.0.1:3000'   /* SciNote app under test: edit for your instance (this MCP script cannot read env vars) */, TASK = null /* task id printed by notes_toolbar_v23_fixtures.rb */, V2 = '6cf854d19eb6d40b';
  const OLD_BUNDLE = null   /* a copy of the pre-change (schema v2) notes.js */;
  const PW = null   /* the local admin password file */;
  const failures = []; const info = {}; const fail = (m) => failures.push(m);
  if (!TASK || !PW || !OLD_BUNDLE) return { failures: ['TASK / PW / OLD_BUNDLE not set'] };
  const contexts = [];
  const open = async (route) => {
    const ctx = await page.context().browser().newContext({ viewport: { width: 1600, height: 1000 }, acceptDownloads: true }); contexts.push(ctx);
    await ctx.route(`${BASE}/__obt_check_pw`, (r) => r.fulfill({ path: PW, contentType: 'text/plain' }));
    if (route) await route(ctx);
    const p = await ctx.newPage();
    p.on('dialog', (d) => d.accept());
    await p.goto(`${BASE}/users/sign_in`);
    await p.evaluate(async () => { document.querySelector('#user_email').value = 'admin@example.org'; document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim(); });
    await Promise.all([p.waitForNavigation(), p.locator('form#new_user [type=submit]').click()]);
    await p.goto(`${BASE}/modules/${TASK}/protocols?obt_debug=1`);
    return p;
  };
  const text = (p) => p.evaluate(() => window.__obt.editor.getText());
  try {
    // ---- a) unsynced v2 draft
    const A = await open();
    await A.waitForFunction(() => window.__obt?.state().canEdit, null, { timeout: 30000 });
    const key = await A.evaluate(async (v2) => {
      const { Y, ydoc } = window.__obt;
      const d = new Y.Doc(); Y.applyUpdate(d, Y.encodeStateAsUpdate(ydoc));
      const para = new Y.XmlElement('paragraph'); const t = new Y.XmlText(); t.insert(0, 'UNSYNCED V2 DRAFT TEXT'); para.insert(0, [t]);
      d.getXmlFragment('default').push([para]);
      const parts = window.__obt.draftKey().split(':'); parts[parts.length - 2] = v2; const k = parts.join(':');   // obt:<user>:<doc>:<fp>:<room>
      const db = await new Promise((res, rej) => { const r = indexedDB.open('obt-drafts', 1); r.onsuccess = () => res(r.result); r.onerror = () => rej(r.error); });
      await new Promise((res, rej) => { const tx = db.transaction('drafts', 'readwrite'); tx.objectStore('drafts').put(Y.encodeStateAsUpdate(d), k); tx.oncomplete = res; tx.onerror = () => rej(tx.error); });
      db.close(); return k;
    }, V2);
    await A.reload();
    await A.waitForFunction(() => window.__obt?.state().synced && window.__obt.state().canEdit, null, { timeout: 30000 });
    await A.waitForSelector('#obt-drafts-banner', { timeout: 15000 }).catch(() => fail('a) no local-drafts banner'));
    if ((await text(A)).includes('UNSYNCED V2 DRAFT TEXT')) fail('a) the v2 draft was merged into the live note');
    const [dl] = await Promise.all([A.waitForEvent('download', { timeout: 15000 }), A.getByRole('button', { name: /Download \(\.md\)/ }).click()]).catch(() => [null]);
    if (!dl) fail('a) no download');
    else {
      const chunks = []; for await (const c of await dl.createReadStream()) chunks.push(c);
      const md = Buffer.concat(chunks).toString('utf8');
      if (!md.includes('UNSYNCED V2 DRAFT TEXT')) fail(`a) download lacks the draft text: ${md.slice(0, 120)}`);
    }
    await A.evaluate(async (k) => { const db = await new Promise((res) => { const r = indexedDB.open('obt-drafts', 1); r.onsuccess = () => res(r.result); });
      await new Promise((res) => { const tx = db.transaction('drafts', 'readwrite'); tx.objectStore('drafts').delete(k); tx.oncomplete = res; }); db.close(); }, key);
    // ---- b) stale v2 client
    const before = await text(A);
    const OLD = await open((ctx) => ctx.route(/\/notes\.js(\?|$)/, (r) => r.fulfill({ path: OLD_BUNDLE, contentType: 'application/javascript' })));
    await OLD.waitForFunction(() => /different versions|page was updated|Reloading/i.test(document.getElementById('obt-status')?.textContent || ''), null, { timeout: 45000 })
      .catch(() => fail('b) stale client not told to reload / read-only'));
    await OLD.waitForTimeout(3000);
    info.staleStatus = await OLD.evaluate(() => document.getElementById('obt-status')?.textContent);
    if (!/different versions|page was updated|Reloading/i.test(info.staleStatus || '')) fail(`b) stale status: ${info.staleStatus}`);
    if ((await text(A)) !== before) fail('b) the stale client changed the note');
    await OLD.context().close();                        // (a restore needs the requester to be the only editor; the stale page is gone)
    // ---- c) Versions -> Restore this version, bound to a version THIS run created: restoring any version first stores the current note
    // as a "Before restoring a version" entry (restorable, exact Yjs state); restoring that entry must give back exactly that state.
    const MARK = `VERSION ${Date.now()}`;
    // baseline: on a fresh task the first commit creates the first (restorable) checkpoint; save one WITHOUT the marker first, so a
    // version other than this run's exists for the first restore
    // (run-specific text: an unchanged note emits no update and would never reach "Saved"; it never contains MARK)
    await A.evaluate((t) => { window.__obt.editor.commands.setContent(`<p>${t}</p>`); }, `BASELINE ${Date.now()}`);
    await A.waitForFunction(() => /Saved/.test(window.__obt.state().status) && window.__obt.state().ackedSeq >= window.__obt.state().localSeq, null, { timeout: 30000 });
    await A.evaluate((mark) => { const e = window.__obt.editor, s = e.schema;
      const call = s.nodes.details.create({ kind: 'pause' }, [s.nodes.detailsSummary.create(null, s.text('restore me')), s.nodes.detailsContent.create(null, s.nodes.paragraph.create(null, s.text('version body')))]);
      e.view.dispatch(e.state.tr.replaceWith(0, e.state.doc.content.size, [s.nodes.paragraph.create(null, s.text(mark)), call])); }, MARK);
    const savedNow = () => A.waitForFunction(() => /Saved/.test(window.__obt.state().status) && window.__obt.state().ackedSeq >= window.__obt.state().localSeq, null, { timeout: 30000 });
    await savedNow();
    const versionJson = await A.evaluate(() => JSON.stringify(window.__obt.editor.getJSON()));
    const versionsUrl = await A.evaluate(() => document.getElementById('obt-notes-root').dataset.versionsUrl);
    const listVersions = () => A.evaluate(async (u) => { const j = await (await fetch(u, { headers: { Accept: 'application/json' } })).json();
      const out = []; for (const v of j.versions) { const d = await (await fetch(`${u}/${v.id}`, { headers: { Accept: 'application/json' } })).json(); out.push({ id: v.id, label: v.label, restorable: d.restorable, html: d.html }); }
      return out; }, versionsUrl);
    const restore = async (id) => {
      await A.evaluate(() => { window.__obtBeforeRestore = true; });   // gone after the automatic reload
      await A.getByRole('button', { name: 'Versions' }).click();
      await A.waitForSelector('.obt-versions__list button');
      const idx = (await listVersions()).findIndex((v) => v.id === id);
      if (idx < 0) return false;
      await A.locator('.obt-versions__list button').nth(idx).click();
      await A.waitForSelector('.obt-versions__restore', { timeout: 10000 }).catch(() => {});
      if (!(await A.locator('.obt-versions__restore').count())) return false;
      await Promise.all([A.waitForNavigation({ timeout: 60000 }).catch(() => null), A.locator('.obt-versions__restore').click()]);
      await A.waitForFunction(() => window.__obt?.state().synced, null, { timeout: 60000 });
      return A.evaluate(() => !window.__obtBeforeRestore);
    };
    let vs = await listVersions();
    const other = vs.find((v) => v.restorable && !v.html.includes(MARK));
    if (!other) fail('c) no other restorable version to restore first');
    else if (!(await restore(other.id))) fail('c) first restore did not happen');
    else {
      vs = await listVersions();
      const mine = vs.find((v) => v.restorable && v.html.includes(MARK));
      info.versionId = mine?.id; info.versionLabel = mine?.label;
      if (!mine) fail('c) no "Before restoring" version holding this run\'s state');
      else {
        await A.evaluate((t) => { window.__obt.editor.commands.setContent(`<p>${t}</p>`); }, `LATER EDIT ${Date.now()}`); await savedNow();   // (run-specific: never a no-op)
        if (!(await restore(mine.id))) fail('c) restore of this run\'s version did not reload');
        const j = await A.evaluate(() => JSON.stringify(window.__obt.editor.getJSON()));
        if (j !== versionJson) fail(`c) restored JSON differs from the version's state: ${j.slice(0, 200)} vs ${versionJson.slice(0, 200)}`);
        info.restoredStatus = await A.evaluate(() => window.__obt.state().status);
        const same = await A.evaluate(async ([u, id]) => { const v = await (await fetch(`${u}/${id}`, { headers: { Accept: 'application/json' } })).json();
          const page = await (await fetch(location.href.replace(/\?.*$/, ''), { credentials: 'same-origin' })).text();
          const fb = new DOMParser().parseFromString(page, 'text/html').getElementById('obt-fallback');
          const norm = (h) => { const d = document.createElement('div'); d.innerHTML = h; return d.innerHTML.replace(/\s+/g, ' ').trim(); };
          return { equal: norm(fb?.innerHTML || '') === norm(v.html), fb: (fb?.innerHTML || '').slice(0, 120), v: v.html.slice(0, 120) }; }, [versionsUrl, mine.id]);
        info.restoreDescriptionEqual = same.equal;
        if (!same.equal) fail(`c) persisted description != version content: ${JSON.stringify(same)}`);
      }
    }
  } catch (e) { fail(`exception: ${e.message}`); } finally { for (const c of contexts) await c.close().catch(() => {}); }
  return { failures, info };
}
