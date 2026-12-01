// SPDX-License-Identifier: MPL-2.0
// Sanitized SVG display, browser side (ImagesController#svg; plan: .trial/bugfix/svg-display-plan/plan-v7.md). Scope: Chromium only
// (local evaluation); Firefox and Safari must repeat it before any production claim.
//  1. display: the matplotlib figure renders in the editor, the version viewer and the pre-sync fallback, with the expected colors at
//     known points (scatter marker, solid line, a painted dash AND a gap of the dashed line); an unsanitizable SVG shows the text box;
//  2. containment, with a POSITIVE CONTROL: an UNSANITIZED SVG whose script sets a DOM marker is served (route.fulfill) once without
//     headers (marker must appear: proves the check detects execution) and once with the exact headers of a real #svg response (marker
//     must stay absent); the real svg URL opened top-level: opaque origin, no request besides the document; an <img> of it on an app
//     page: no request besides the SVG.
// Prepare: .trial/bin/app.sh env OBT_KEEP=1 bin/rails runner addons/openbench_task_layout/test/svg_display_check.rb (prints task + tokens;
// delete afterwards with OBT_CLEANUP=<project id>). Set TASK_ID / FIGURE / BROKEN below.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`; own contexts only; returns { failures, report }.
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local admin password file
  const TASK_ID = null;                     // e.g. 123
  const FIGURE = null;                      // token of the matplotlib figure, e.g. '1J'
  const BROKEN = null;                      // token of the unsanitizable SVG
  const failures = [];
  const fail = (m) => failures.push(m);
  if (!PASSWORD_FILE || !TASK_ID || !FIGURE || !BROKEN) return { failures: ['PASSWORD_FILE, TASK_ID, FIGURE or BROKEN not set'] };
  const TASK = `/modules/${TASK_ID}/protocols`;
  const SVG_URL = `${BASE}/obt/tasks/${TASK_ID}/images/${FIGURE}/svg`;
  const browser = page.context().browser();
  const newCtx = async (state) => {
    const ctx = await browser.newContext({ viewport: { width: 1366, height: 900 }, ...(state ? { storageState: state } : {}) });
    ctx.setDefaultTimeout(120000);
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
  const report = {};

  // pixel probes in the figure's own coordinates (viewBox 0 0 288 216 at 288pt x 216pt = 384 x 288 px): [label, x, y, rgb]
  const PROBES = [
    ['scatter marker', 147.6, 90.18, [44, 160, 44]],
    ['solid red line', 79.963, 146.88, [214, 39, 40]],
    ['dash (painted)', 53.545, 71.28, [31, 119, 180]],
    ['dash gap', 64.145, 71.28, [255, 255, 255]],
  ];
  // draw the <img> at natural size on a canvas and read the probes (same-origin SVG: the canvas stays readable)
  const probe = (p, sel) => p.evaluate(({ sel, probes }) => {
    const img = document.querySelector(sel);
    if (!img || !img.complete || !img.naturalWidth) return { error: 'image not loaded', natural: img && [img.naturalWidth, img.naturalHeight] };
    const c = document.createElement('canvas'); c.width = img.naturalWidth; c.height = img.naturalHeight;
    const g = c.getContext('2d'); g.fillStyle = '#fff'; g.fillRect(0, 0, c.width, c.height); g.drawImage(img, 0, 0);
    const k = img.naturalWidth / 288;
    try {
      return { natural: [img.naturalWidth, img.naturalHeight], shown: [img.clientWidth, img.clientHeight],
               px: probes.map(([label, x, y]) => [label, [...g.getImageData(Math.round(x * k), Math.round(y * k), 1, 1).data].slice(0, 3)]) };
    } catch (e) { return { error: e.message }; }
  }, { sel, probes: PROBES });
  const near = (a, b) => a.every((v, i) => Math.abs(v - b[i]) <= 40);
  const expectFigure = (res, label) => {
    if (res.error) return fail(`${label}: ${res.error} ${JSON.stringify(res.natural || '')}`);
    if (res.natural[0] !== 384 || res.natural[1] !== 288) fail(`${label}: natural size ${res.natural} (expected 384x288)`);
    PROBES.forEach(([name, , , rgb], i) => { if (!near(res.px[i][1], rgb)) fail(`${label}: ${name} is ${res.px[i][1]} (expected ~${rgb})`); });
  };
  const settle = (p, sel) => p.waitForFunction((s) => [...document.querySelectorAll(`${s} img:not(.ProseMirror-separator)`)]
    .every((x) => !x.classList.contains('obt-img--loading') && x.complete), sel, { timeout: 30000 }).catch(() => {});

  // 1. display: editor + version viewer
  {
    const ctx = await newCtx(state);
    try {
      const p = await ctx.newPage();
      await p.goto(BASE + TASK, { waitUntil: 'load' });
      await p.waitForFunction(() => /Synced|Saved/.test(document.querySelector('#obt-status')?.textContent || ''), null, { timeout: 60000 });
      await p.waitForSelector('#obt-editor img[alt="svg figure"][src$="/svg"]', { timeout: 30000 }).catch(() => {});
      await settle(p, '#obt-editor');
      report.editor = await probe(p, '#obt-editor img[alt="svg figure"]');
      expectFigure(report.editor, 'editor');
      const box = await p.locator('#obt-editor .obt-img--missing', { hasText: 'Image unavailable: broken svg' }).count();
      if (box !== 1) fail(`editor: unsanitizable SVG box count ${box}`);
      const mh = await p.$eval('#obt-editor img[alt="svg figure"]', (i) => getComputedStyle(i).maxHeight);
      if (!mh.endsWith('px') || parseFloat(mh) > 900 * 0.8 + 1) fail(`editor: svg max-height not bounded (${mh})`);
      await p.locator('.obt-versions-button').click();
      const entry = p.locator('.obt-versions__list button', { hasText: 'Before conversion' }).first();
      await entry.waitFor({ timeout: 30000 });
      await entry.click();
      await p.waitForSelector('.obt-versions__view .obt-versions__meta', { timeout: 30000 });
      await settle(p, '.obt-versions__view');
      report.versions = await probe(p, '.obt-versions__view img[alt="svg figure"]');
      expectFigure(report.versions, 'version viewer');
      const vbox = await p.locator('.obt-versions__view .obt-img--missing').count();
      if (vbox !== 1) fail(`version viewer: expected 1 box (unsanitizable SVG), got ${vbox}`);
    } catch (e) { fail(`display: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
  }
  // 1b. pre-sync fallback (no sync)
  {
    const ctx = await newCtx(state);
    try {
      await ctx.route(/\/obt\/tasks\/\d+\/notes\/ticket/, (r) => r.abort());
      const p = await ctx.newPage();
      await p.goto(BASE + TASK, { waitUntil: 'load' });
      await settle(p, '#obt-fallback');
      report.fallback = await probe(p, '#obt-fallback img[alt="svg figure"]');
      expectFigure(report.fallback, 'fallback');
    } catch (e) { fail(`fallback: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
  }

  // 2. containment
  {
    const ctx = await newCtx(state);
    try {
      // the real response's headers (as served through the full Rails middleware stack)
      const real = await ctx.request.get(SVG_URL);
      const h = real.headers();
      report.realHeaders = { status: real.status(), 'content-type': h['content-type'], csp: h['content-security-policy'],
                             nosniff: h['x-content-type-options'], cache: h['cache-control'], corp: h['cross-origin-resource-policy'] };
      if (real.status() !== 200 || !String(h['content-security-policy']).startsWith('sandbox;')) fail(`real svg response: ${JSON.stringify(report.realHeaders)}`);
      const copied = {};
      for (const k of ['content-type', 'content-security-policy', 'x-content-type-options', 'cache-control', 'cross-origin-resource-policy',
                       'referrer-policy', 'content-disposition']) if (h[k]) copied[k] = h[k];
      const EVIL = '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><rect width="40" height="40" fill="#c00"/>'
        + '<script>document.documentElement.setAttribute("data-ran","1")</script></svg>';
      await ctx.route(BASE + '/obt-svg-probe/plain.svg', (r) => r.fulfill({ status: 200, contentType: 'image/svg+xml', body: EVIL }));
      await ctx.route(BASE + '/obt-svg-probe/locked.svg', (r) => r.fulfill({ status: 200, headers: copied, body: EVIL }));
      const marker = async (url) => {
        const p = await ctx.newPage();
        await p.goto(url, { waitUntil: 'load' });
        await p.waitForTimeout(500);
        const v = await p.locator('svg').first().getAttribute('data-ran');
        await p.close();
        return v;
      };
      report.positiveControl = await marker(BASE + '/obt-svg-probe/plain.svg');
      if (report.positiveControl !== '1') fail(`positive control: script did not run without headers (marker ${report.positiveControl}) - the check cannot detect execution`);
      report.withRealHeaders = await marker(BASE + '/obt-svg-probe/locked.svg');
      if (report.withRealHeaders !== null) fail(`with the real headers the unsanitized script ran (marker ${report.withRealHeaders})`);

      // the real URL top-level: opaque origin, nothing but the document requested
      const p = await ctx.newPage();
      const reqs = [];
      p.on('request', (r) => reqs.push(r.url()));
      await p.goto(SVG_URL, { waitUntil: 'load' });
      await p.waitForTimeout(500);
      report.topLevel = { requests: reqs, origin: await p.evaluate(() => self.origin).catch((e) => `evaluate failed: ${e.message.split('\n')[0]}`) };
      if (reqs.length !== 1 || reqs[0] !== SVG_URL) fail(`top-level: unexpected requests ${JSON.stringify(reqs)}`);
      if (report.topLevel.origin !== 'null') fail(`top-level: origin ${report.topLevel.origin} (expected opaque "null")`);
      await p.close();

      // an <img> of it on a real app page (subresources of a route-fulfilled page fail in this harness): while it loads, the only request
      // (images, styles, fonts, documents) is the SVG itself: an SVG in <img> loads nothing else
      const q = await ctx.newPage();
      await q.goto(BASE + '/users/edit', { waitUntil: 'load' });
      await q.waitForTimeout(1500);
      const ireqs = [];
      q.on('request', (r) => { if (!['xhr', 'fetch', 'websocket', 'eventsource'].includes(r.resourceType())) ireqs.push(r.url()); });   // page polling aside
      const natural = await q.evaluate(async (u) => {
        const i = new Image(); i.src = `${u}?img=1`; document.body.append(i);
        await i.decode().catch(() => {});
        await new Promise((r) => setTimeout(r, 1000));
        return [i.naturalWidth, i.naturalHeight];
      }, SVG_URL);
      report.imgOnly = { requests: ireqs, natural };
      if (ireqs.length !== 1 || ireqs[0] !== `${SVG_URL}?img=1` || natural[0] !== 384) fail(`img: requests ${JSON.stringify(ireqs)}, natural ${natural}`);
      await q.close();
    } catch (e) { fail(`containment: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
  }
  return { failures, report };
}
