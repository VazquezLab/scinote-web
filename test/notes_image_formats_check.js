// SPDX-License-Identifier: MPL-2.0
// Notes image formats check (bugs-codex/notes-svg-attachments-show-broken-images.md). An SVG figure (table cell + list item) renders from
// the sanitized task-bound route (ImagesController#svg; the SVG blob itself is a download, see svg_display_check.js); a tokenless stored
// SVG blob URL shows a visible "Image unavailable: <caption>" text box; a TIFF shows as its PNG preview; a PNG renders; any image the browser cannot decode becomes the same text box, never an invisible 0x0 image:
// in the editor, in the saved-note fallback shown before sync (also when the image failed before notes.js ran), and in the version viewer.
// Prepare a task first: .trial/bin/app.sh env OBT_KEEP=1 bin/rails runner addons/openbench_task_layout/test/notes_image_formats_check.rb
// (prints the task id; delete it afterwards with OBT_CLEANUP=<project id>). Set TASK below.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`. It opens and closes its own browser contexts,
// only LOOKS at the pane (types nothing), and returns a JSON report whose `failures` array must be empty.
// Sign-in as in narrow_viewports_check.js: PASSWORD_FILE is served to the page by route.fulfill, never shown in the report.
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local admin password file
  const TASK = null;                        // e.g. '/modules/123/protocols' (the task printed by the .rb check with OBT_KEEP=1)
  const REPRESENTATIONS = /\/rails\/active_storage\/representations\//;
  const failures = [];
  const fail = (m) => failures.push(m);
  if (!PASSWORD_FILE || !TASK) return { failures: ['PASSWORD_FILE or TASK not set'] };
  const browser = page.context().browser();
  const newCtx = async (state) => {
    const ctx = await browser.newContext({ viewport: { width: 1366, height: 900 }, ...(state ? { storageState: state } : {}) });
    ctx.setDefaultTimeout(120000);   // the shared dev app can be slow
    return ctx;
  };
  let state;
  {
    const ctx = await newCtx();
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
      state = await ctx.storageState();
    } finally { await ctx.close(); }
  }
  // Every figure in a container: an <img> (natural size) or the text box (its visible text).
  const figures = (p, sel) => p.evaluate((sel) => [...document.querySelectorAll(`${sel} img:not(.ProseMirror-separator), ${sel} .obt-img--missing`)]
    .map((n) => {
      const r = n.getBoundingClientRect();
      return { kind: n.tagName === 'IMG' ? 'img' : 'box', alt: n.getAttribute('alt'), text: n.tagName === 'IMG' ? null : n.innerText,
               where: n.closest('td') ? 'table cell' : n.closest('li') ? 'list item' : 'paragraph',
               natural: n.tagName === 'IMG' ? [n.naturalWidth, n.naturalHeight] : null, visible: r.width > 0 && r.height > 0 };
    }), sel);
  // wait until no image in the container is still loading (each is either decoded or replaced by a box)
  const settle = (p, sel) => p.waitForFunction((s) => [...document.querySelectorAll(`${s} img:not(.ProseMirror-separator)`)]
    .every((x) => !x.classList.contains('obt-img--loading') && x.complete && x.naturalWidth > 0), sel, { timeout: 30000 }).catch(() => {});
  const expectImg = (list, alt, where, label) => {
    const f = list.find((x) => x.alt === alt && (!where || x.where === where));
    if (!f || f.kind !== 'img' || !(f.natural[0] > 0 && f.natural[1] > 0) || !f.visible) fail(`${label}: ${alt}${where ? ` in ${where}` : ''} not rendered (${JSON.stringify(f)})`);
  };
  const expectBox = (list, text, where, label, count = 1) => {
    const n = list.filter((x) => x.kind === 'box' && x.text === text && x.visible && (!where || x.where === where)).length;
    if (n !== count) fail(`${label}: expected ${count} visible box(es) "${text}"${where ? ` in ${where}` : ''}, got ${n}`);
  };
  const report = {};

  // a) editor + d) version viewer, normally; b) the same with every PNG preview (representation) failing while the PNG blob loads
  for (const mode of ['normal', 'previews-fail']) {
    const ctx = await newCtx(state);
    try {
      if (mode === 'previews-fail') await ctx.route(REPRESENTATIONS, (r) => r.fulfill({ status: 500, body: 'forced failure' }));
      const p = await ctx.newPage();
      await p.goto(BASE + TASK, { waitUntil: 'load' });
      await p.waitForFunction(() => /Synced|Saved/.test(document.querySelector('#obt-status')?.textContent || ''), null, { timeout: 60000 });
      await p.waitForFunction(() => document.querySelectorAll('#obt-editor .obt-img-node').length >= 5, null, { timeout: 30000 }).catch(() => {});
      await settle(p, '#obt-editor');
      const ed = await figures(p, '#obt-editor');
      report[`editor ${mode}`] = ed;
      const L = `editor (${mode})`;
      if (ed.length !== 5) fail(`${L}: expected 5 figures, got ${ed.length}`);
      expectImg(ed, 'svg figure', 'table cell', L);   // sanitized SVG route (not a representation: unaffected by previews-fail)
      expectImg(ed, 'svg figure', 'list item', L);
      expectBox(ed, 'Image unavailable: stored svg', null, L);   // tokenless stored SVG URL: real octet-stream response from Rails
      expectImg(ed, 'png figure', 'list item', L);
      if (mode === 'normal') expectImg(ed, 'tiff figure', 'table cell', L);
      else expectBox(ed, 'Image unavailable: tiff figure', 'table cell', L);
      // version viewer: the "Before conversion" version holds the same images
      await p.locator('.obt-versions-button').click();
      const entry = p.locator('.obt-versions__list button', { hasText: 'Before conversion' }).first();
      await entry.waitFor({ timeout: 30000 });
      await entry.click();
      await p.waitForSelector('.obt-versions__view .obt-versions__meta', { timeout: 30000 });
      await settle(p, '.obt-versions__view');
      const vv = await figures(p, '.obt-versions__view');
      report[`versions ${mode}`] = vv;
      const V = `version viewer (${mode})`;
      expectBox(vv, 'Image unavailable', null, V, 1);   // the tokenless stored SVG: server-rendered box
      if (vv.filter((x) => x.kind === 'img' && x.alt === 'svg figure' && x.natural[0] > 0 && x.visible).length !== 2) fail(`${V}: both svg figures not rendered`);
      expectImg(vv, 'png figure', null, V);
      if (mode === 'normal') expectImg(vv, 'tiff figure', null, V);
      else expectBox(vv, 'Image unavailable: tiff figure', null, V);
    } catch (e) { fail(`${mode}: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
  }

  // c) pre-sync fallback: the TIFF preview fails BEFORE notes.js runs (the script is held until that failure is complete), no sync
  {
    const ctx = await newCtx(state);
    try {
      let previewFailed = 0, release;
      const held = new Promise((r) => { release = r; });
      await ctx.route(REPRESENTATIONS, (r) => { previewFailed += 1; return r.fulfill({ status: 500, body: 'forced failure' }); });
      await ctx.route(/\/obt\/tasks\/\d+\/notes\/ticket/, (r) => r.abort());               // no sync: the fallback stays on screen
      await ctx.route(/\/obt\/assets\/notes\.js\?/, async (r) => { await held; return r.continue(); });
      const p = await ctx.newPage();
      await p.goto(BASE + TASK, { waitUntil: 'commit' });
      await p.waitForFunction(() => {
        const imgs = [...document.querySelectorAll('#obt-fallback img[alt="tiff figure"]')];
        return imgs.length === 1 && imgs[0].getAttribute('src') && imgs[0].complete && imgs[0].naturalWidth === 0;
      }, null, { timeout: 120000 });
      const before = { previewFailed, tiffBoxes: await p.locator('#obt-fallback .obt-img--missing', { hasText: 'tiff figure' }).count() };
      if (!previewFailed) fail('fallback: the TIFF preview request was not answered with the injected 500 before notes.js ran');
      if (before.tiffBoxes) fail('fallback: TIFF box present before notes.js ran (the startup branch was not exercised)');
      release();
      await p.waitForFunction(() => [...document.querySelectorAll('#obt-fallback .obt-img--missing')].some((b) => b.innerText === 'Image unavailable: tiff figure'),
        null, { timeout: 60000 }).catch(() => {});
      await settle(p, '#obt-fallback');
      const fb = await figures(p, '#obt-fallback');
      const fbVisible = await p.locator('#obt-fallback').isVisible();
      report.fallback = { before, fbVisible, figures: fb };
      const F = 'fallback (pre-sync)';
      if (!fbVisible) fail(`${F}: #obt-fallback not visible`);
      expectBox(fb, 'Image unavailable: tiff figure', null, F);
      expectBox(fb, 'Image unavailable', null, F, 1);
      expectImg(fb, 'png figure', null, F);
      expectImg(fb, 'svg figure', null, F);
    } catch (e) { fail(`fallback: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
  }
  // c') pre-sync fallback, normally: the TIFF preview and the PNG render in the saved note shown before sync (no sync: ticket aborted)
  {
    const ctx = await newCtx(state);
    try {
      await ctx.route(/\/obt\/tasks\/\d+\/notes\/ticket/, (r) => r.abort());
      const p = await ctx.newPage();
      await p.goto(BASE + TASK, { waitUntil: 'load' });
      await settle(p, '#obt-fallback');
      const fb = await figures(p, '#obt-fallback');
      report['fallback normal'] = fb;
      const F = 'fallback (pre-sync, normal)';
      if (!(await p.locator('#obt-fallback').isVisible())) fail(`${F}: #obt-fallback not visible`);
      expectImg(fb, 'tiff figure', null, F);
      expectImg(fb, 'png figure', null, F);
      expectImg(fb, 'svg figure', null, F);
      expectBox(fb, 'Image unavailable', null, F, 1);
    } catch (e) { fail(`fallback normal: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
  }
  return { failures, report };
}
