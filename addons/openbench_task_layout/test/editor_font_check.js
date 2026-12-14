// SPDX-License-Identifier: MPL-2.0
// Editor font check (app/overrides/layouts/editor_font.rb, vendor/assets/obt/fonts/README.md): MesloLGS NF is the rendered font of
// every editor writing surface, and UI chrome keeps SciNote's font.
// - collaborative Notes (#obt-editor .tiptap) and its sync fallback (#obt-fallback, kept visible by aborting the ticket request);
// - TinyMCE through both core wrappers, each reached by a Turbolinks visit and opened twice (the step editor at 1366 then 1280 px,
//   with its layout and in-iframe overflow measured): a protocol step text (packs/tiny_mce.js)
//   and the "New project" modal (vue/shared/tinymce_editor.vue). Inside each iframe: exactly one cloned <style id="font-css-pack">;
// - the label template ZPL editor (.label-textarea);
// - read-only Notes as a project Viewer (fixture user) and Turbolinks: no full reload on a normal visit (also into the task's
//   shareable-link page, layouts/shareable_links), a full reload (and still one style element) when the tracked style differs, as
//   after a font update; each @font-face URL's ?v= equals the sha256 prefix of the bytes it serves.
// Per surface: computed font-family, the faces' status in the document that renders the text (page or iframe), and Chromium's
// CSS.getPlatformFontsForNode on the element that directly holds the text (custom font "MesloLGS NF", glyphCount > 0). Also: font
// responses (each: same origin, 200/304, font/woff2, "max-age=3600, private"), no CSP violation events (page and iframes), no console
// errors at all, Notes toolbar / layout not broken, and chrome unchanged: the chrome's families with the style disabled equal those with it.
// Read-only: TinyMCE editors are cancelled / modals closed without saving; sample text typed into the project modal is discarded.
// Fixture: test/editor_font_fixtures.rb (prints TASK=<id>). Run with the Playwright MCP: browser_run_code_unsafe with this file
// as `filename` after setting the constants; the JSON report's `failures` must be empty. Sign-in as in narrow_viewports_check.js.
async (page) => {
  const BASE = 'http://127.0.0.1:3000';     // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local file with that user's password
  const TASK = null;                        // TASK=<id> printed by test/editor_font_fixtures.rb
  const VIEWER_EMAIL = null;                // VIEWER_EMAIL=... printed by the fixture (one viewer per fixture project)
  const VIEWER_PASSWORD_FILE = null;        // VIEWER_PASSWORD_FILE=... printed by the fixture (local secret file, never printed)
  const LABEL_TEMPLATE = 1;                 // a ZPL label template id (seeded "SciNote Item (ZPL, 300dpi)")
  const SHOTS = null;                       // directory for screenshots, or null
  const FAMILY = 'MesloLGS NF';
  const failures = [];
  const report = {};
  const fail = (m) => failures.push(m);
  if (!PASSWORD_FILE || !TASK || !VIEWER_EMAIL || !VIEWER_PASSWORD_FILE) return { failures: ['PASSWORD_FILE / TASK / VIEWER_* not set'] };
  const browser = page.context().browser();

  const signIn = async (email, file) => {
    const ctx = await browser.newContext({ viewport: { width: 1366, height: 768 } });
    try {
      await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: file, contentType: 'text/plain' }));
      const p = await ctx.newPage();
      await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
      await p.evaluate(async (em) => {
        document.querySelector('#user_email').value = em;
        document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim();
      }, email);
      await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
      return p.url().includes('/users/sign_in') ? null : await ctx.storageState();
    } finally { await ctx.close(); }
  };
  const state = await signIn(EMAIL, PASSWORD_FILE);
  if (!state) return { failures: ['sign-in failed'] };

  const fontResponses = [];
  const consoleErrors = [];
  // Console errors that are not this change's: core's Permissions-Policy forbids `unload`, which jQuery/Turbolinks listeners trip on every
  // page; and the ticket request the fallback check aborts on purpose (only while that check runs). Everything else fails the run.
  const KNOWN_ERRORS = [/^Permissions policy violation: unload is not allowed in this document\.$/];
  let abortingTicket = false;
  const ignored = {};
  const newCtx = async (w, h, st = state) => {
    const ctx = await browser.newContext({ viewport: { width: w, height: h }, storageState: st });
    // CSP violation events in every document (page and same-origin iframes such as TinyMCE's), collected on the top window
    await ctx.addInitScript(() => {
      const top = window.top === window ? window : window.top;
      top.__obtCsp = top.__obtCsp || [];
      document.addEventListener('securitypolicyviolation', (e) => top.__obtCsp.push(`${e.violatedDirective} ${e.blockedURI}`));
    });
    ctx.on('response', (r) => {
      if (r.url().includes('/obt/assets/MesloLGS-NF-')) {
        const hd = r.headers();
        fontResponses.push({ url: r.url().replace(BASE, ''), status: r.status(), type: hd['content-type'], cache: hd['cache-control'] });
      }
    });
    ctx.on('page', (pg) => {
      pg.on('console', (m) => {
        if (m.type() !== 'error') return;
        const t = m.text();
        const known = KNOWN_ERRORS.some((re) => re.test(t)) || (abortingTicket && t === 'Failed to load resource: net::ERR_FAILED');
        if (known) ignored[t] = (ignored[t] || 0) + 1;
        else consoleErrors.push(`${pg.url().replace(BASE, '')}: ${t.slice(0, 300)}`);
      });
      pg.on('pageerror', (e) => consoleErrors.push(`${pg.url().replace(BASE, '')}: pageerror ${String(e.message).slice(0, 300)}`));
    });
    return ctx;
  };

  // CDP: platform fonts used for the text directly inside each element matching `selector`, in the page or in its iframes.
  const platformFonts = async (p, selector, inIframe) => {
    const cdp = await p.context().newCDPSession(p);
    try {
      await cdp.send('DOM.enable'); await cdp.send('CSS.enable');
      const { root } = await cdp.send('DOM.getDocument', { depth: -1, pierce: true });
      const docs = [];
      const walk = (n) => { if (n.contentDocument) docs.push(n.contentDocument.nodeId); (n.children || []).forEach(walk); };
      if (inIframe) walk(root); else docs.push(root.nodeId);
      const out = [];
      for (const d of docs) {
        const { nodeIds } = await cdp.send('DOM.querySelectorAll', { nodeId: d, selector });
        for (const id of nodeIds) {
          const { fonts } = await cdp.send('CSS.getPlatformFontsForNode', { nodeId: id });
          out.push(fonts.map((f) => ({ family: f.familyName, custom: f.isCustomFont, glyphs: f.glyphCount })));
        }
      }
      return out;
    } finally { await cdp.detach(); }
  };
  const expectRendered = (tag, list) => {
    if (!list.length) { fail(`${tag}: no element matched for the platform-font check`); return; }
    list.forEach((fonts, i) => {
      const m = fonts.find((f) => f.family === FAMILY && f.custom && f.glyphs > 0);
      if (!m) fail(`${tag}[${i}]: rendered with ${JSON.stringify(fonts)}`);
    });
  };
  const expectFamily = (tag, fam) => { if (!fam || !fam.startsWith(`"${FAMILY}"`)) fail(`${tag}: font-family ${fam}`); };
  const expectChrome = (tag, fam) => { if (!fam || fam.includes(FAMILY)) fail(`${tag}: chrome font-family ${fam}`); };
  // which of the 4 faces are loaded in a document (page or frame); `need` = faces whose text is shown
  const faceStatus = (target) => target.evaluate(async (fam) => {
    await document.fonts.ready;
    return [...document.fonts].filter((f) => f.family.replace(/"/g, '') === fam).map((f) => `${f.weight}/${f.style}:${f.status}`).sort();
  }, FAMILY);
  const ALL4 = ['400/italic:loaded', '400/normal:loaded', '700/italic:loaded', '700/normal:loaded'];
  const expectFaces = (tag, got) => { for (const f of ALL4) if (!got.includes(f)) fail(`${tag}: face ${f} missing (${got})`); };
  const SAMPLE_SEL = 'p, strong, em';
  // CSP events seen by this page (and its iframes, where init scripts run) so far; console "Refused to ..." errors cover all frames too
  const cspEvents = async (p, tag) => {
    const ev = await p.evaluate(() => window.__obtCsp || []);
    if (ev.length) fail(`${tag}: CSP violations ${JSON.stringify(ev)}`);
  };
  // chrome families with our style enabled vs disabled (media="not all"): must be identical
  const chromeUnchanged = async (target, tag, selectors) => {
    const r = await target.evaluate((sels) => {
      const st = document.querySelector('style#font-css-pack');
      const read = () => sels.map((s) => { const e = document.querySelector(s); return e ? getComputedStyle(e).fontFamily : null; });
      const on = read(); if (st) st.media = 'not all'; const off = read(); if (st) st.removeAttribute('media');
      return { on, off, hasStyle: !!st };
    }, selectors);
    selectors.forEach((sel, i) => {
      if (r.on[i] === null) fail(`${tag}: chrome element ${sel} not found`);
      else if (r.on[i] !== r.off[i]) fail(`${tag}: chrome ${sel} changed: ${r.off[i]} -> ${r.on[i]}`);
    });
    if (!r.hasStyle) fail(`${tag}: no style#font-css-pack`);
    return r.on;
  };
  const shot = async (p, name) => { if (SHOTS) await p.screenshot({ path: `${SHOTS}/editor-font-${name}.png` }); };
  // Turbolinks visit; returns true if the document survived (no full reload). `expectReload` flips the assertion.
  const turboVisit = async (p, path, expectReload = false) => {
    await p.evaluate(() => { window.__obtMarker = 'same-document'; });
    // a full reload fires a new `load` event; Turbolinks reloads only after the response arrived, so wait for it (or time out)
    const reloaded = p.waitForEvent('load', { timeout: expectReload ? 30000 : 3000 }).then(() => true, () => false);
    await p.evaluate((u) => window.Turbolinks.visit(u), path);
    await p.waitForURL((u) => u.pathname === path.split('?')[0], { timeout: 20000 });
    if (expectReload) await reloaded;
    await p.waitForLoadState('load');
    await p.waitForSelector('body', { timeout: 20000 });
    if (!expectReload) await reloaded;
    const same = await p.evaluate(() => window.__obtMarker === 'same-document');
    if (same === expectReload) fail(`Turbolinks visit to ${path}: ${same ? 'no full reload' : 'full reload'} (expected ${expectReload ? 'reload' : 'none'})`);
    return same;
  };

  // 1. Task page: Notes editor (cold load, then a Turbolinks visit), chrome, layout. 1366x768 and 1920x1080, plus 1280x800 layout.
  for (const [w, h] of [[1366, 768], [1920, 1080], [1280, 800]]) {
    const ctx = await newCtx(w, h);
    try {
      const p = await ctx.newPage();
      await p.goto(`${BASE}/projects`, { waitUntil: 'load' });
      for (const mode of ['cold', 'turbolinks']) {
        if (mode === 'cold') await p.goto(`${BASE}/modules/${TASK}/protocols`, { waitUntil: 'load' });
        else { await p.goto(`${BASE}/projects`, { waitUntil: 'load' }); await turboVisit(p, `/modules/${TASK}/protocols`); }
        await p.waitForSelector('#obt-editor:not([hidden]) .tiptap strong', { timeout: 30000 });
        const tag = `notes ${w}x${h} ${mode}`;
        const m = await p.evaluate(async () => {
          await document.fonts.ready;   // measure the layout with the editor font in place
          const cs = (sel) => { const e = document.querySelector(sel); return e ? getComputedStyle(e).fontFamily : null; };
          const tb = document.querySelector('#obt-toolbar');
          const notes = document.querySelector('.obt-notes')?.getBoundingClientRect();
          const proto = document.querySelector('.obt-task-side-by-side > .task-section')?.getBoundingClientRect();
          return {
            editor: cs('#obt-editor .tiptap p'), toolbarBtn: cs('#obt-toolbar button'), notesTitle: cs('.obt-notes__title'),
            protocolHeader: cs('.task-section-header h2') || cs('.task-section-header'), body: getComputedStyle(document.body).fontFamily,
            stylesInHead: document.querySelectorAll('head style#font-css-pack').length,
            tbOverflow: tb ? tb.scrollWidth - tb.clientWidth : null, docOverflow: document.documentElement.scrollWidth - innerWidth,
            columns: !!(notes && proto), overlap: notes && proto ? Math.round(notes.right - proto.left) : null,
          };
        });
        report[tag] = m;
        expectFamily(tag, m.editor);
        for (const k of ['toolbarBtn', 'notesTitle', 'protocolHeader', 'body']) expectChrome(`${tag} ${k}`, m[k]);
        await chromeUnchanged(p, tag, ['#obt-toolbar button', '.obt-notes__title', '.task-section-header', 'body',
          '.obt-notes__actions .btn', '.step-container .step-header']);
        await cspEvents(p, tag);
        if (m.stylesInHead !== 1) fail(`${tag}: ${m.stylesInHead} #font-css-pack in head`);
        if (m.tbOverflow === null || m.tbOverflow > 0) fail(`${tag}: Notes toolbar overflow ${m.tbOverflow}`);
        if (m.docOverflow > 0) fail(`${tag}: page overflows by ${m.docOverflow}px`);
        if (!m.columns) fail(`${tag}: Notes / Protocol column not found`);
        else if (m.overlap > 0) fail(`${tag}: Notes overlaps Protocol by ${m.overlap}px`);
        const faces = await faceStatus(p); report[`${tag} faces`] = faces; expectFaces(tag, faces);
        const pf = await platformFonts(p, `#obt-editor .tiptap :is(${SAMPLE_SEL})`, false);
        report[`${tag} platform`] = pf; expectRendered(tag, pf);
        if (w === 1366) await shot(p, `notes-${mode}`);
      }
      if (w === 1920) await shot(p, 'task-1920');
      if (w === 1280) await shot(p, 'task-1280');
    } finally { await ctx.close(); }
  }

  // 1b. Turbolinks after a font update: the tracked style differs from the server's -> full load, still exactly one style element.
  {
    const ctx = await newCtx(1366, 768);
    try {
      const p = await ctx.newPage();
      await p.goto(`${BASE}/modules/${TASK}/protocols`, { waitUntil: 'load' });
      await p.evaluate(() => { document.querySelector('head style#font-css-pack').append('/* stale digest */'); });
      await turboVisit(p, '/projects', true);
      const n = await p.evaluate(() => document.querySelectorAll('style#font-css-pack').length);
      report.turbolinksAfterUpdate = { styles: n };
      if (n !== 1) fail(`Turbolinks after a font update: ${n} style elements`);
    } finally { await ctx.close(); }
  }

  // 1b'. Digests and the shareable-link layout: each @font-face URL's v= is the served file's sha256 prefix; a Turbolinks visit from
  // the app into the task's public protocol page (layouts/shareable_links) and back stays same-document (same tracked signature).
  {
    const ctx = await newCtx(1366, 768);
    try {
      const p = await ctx.newPage();
      await p.goto(`${BASE}/modules/${TASK}/protocols`, { waitUntil: 'load' });
      const dig = await p.evaluate(async () => {
        // SHA-256 (FIPS 180-4) in plain JS: crypto.subtle exists only in secure contexts, and the app may be served over plain http
        const sha256 = (bytes) => {
          const K = new Uint32Array(64); const H = new Uint32Array([0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]);
          const frac = (x) => ((x - Math.floor(x)) * 2 ** 32) >>> 0;
          for (let i = 0, n = 2; i < 64; n++) { let pr = true; for (let d = 2; d * d <= n; d++) if (n % d === 0) { pr = false; break; } if (pr) K[i++] = frac(Math.cbrt(n)); }
          const len = bytes.length; const padded = new Uint8Array(((len + 9 + 63) >> 6) << 6); padded.set(bytes); padded[len] = 0x80;
          const dv = new DataView(padded.buffer); dv.setUint32(padded.length - 8, Math.floor(len / 2 ** 29)); dv.setUint32(padded.length - 4, (len * 8) >>> 0);
          const W = new Uint32Array(64); const r = (x, n) => (x >>> n) | (x << (32 - n));
          for (let o = 0; o < padded.length; o += 64) {
            for (let t = 0; t < 16; t++) W[t] = dv.getUint32(o + t * 4);
            for (let t = 16; t < 64; t++) W[t] = (W[t - 16] + (r(W[t - 15], 7) ^ r(W[t - 15], 18) ^ (W[t - 15] >>> 3)) + W[t - 7] + (r(W[t - 2], 17) ^ r(W[t - 2], 19) ^ (W[t - 2] >>> 10))) >>> 0;
            let [a, b, c, d, e, f, g, h] = H;
            for (let t = 0; t < 64; t++) {
              const t1 = (h + (r(e, 6) ^ r(e, 11) ^ r(e, 25)) + ((e & f) ^ (~e & g)) + K[t] + W[t]) >>> 0;
              const t2 = ((r(a, 2) ^ r(a, 13) ^ r(a, 22)) + ((a & b) ^ (a & c) ^ (b & c))) >>> 0;
              h = g; g = f; f = e; e = (d + t1) >>> 0; d = c; c = b; b = a; a = (t1 + t2) >>> 0;
            }
            [a, b, c, d, e, f, g, h].forEach((v, i) => { H[i] = (H[i] + v) >>> 0; });
          }
          return [...H].map((v) => v.toString(16).padStart(8, '0')).join('');
        };
        if (sha256(new TextEncoder().encode('abc')) !== 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad') return [{ url: 'sha256 self-test failed' }];
        const css = document.querySelector('style#font-css-pack').textContent;
        const urls = [...css.matchAll(/url\(["']?([^"')]+)["']?\)/g)].map((m) => m[1]);
        const out = [];
        for (const u of urls) {
          const buf = await (await fetch(u, { cache: 'no-store' })).arrayBuffer();
          const hex = sha256(new Uint8Array(buf));
          out.push({ url: u, v: new URL(u, location.href).searchParams.get('v'), sha256: hex, bytes: buf.byteLength });
        }
        return out;
      });
      report.digests = dig;
      if (dig.length !== 4) fail(`digests: ${dig.length} @font-face URLs`);
      for (const d of dig) if (!d.v || !d.sha256.startsWith(d.v)) fail(`digest mismatch ${d.url}: ${d.sha256}`);
      const share = await p.evaluate(async (t) => {
        const r = await fetch(`/modules/${t}/shareable_link`, { headers: { Accept: 'application/json' } });
        const j = r.ok ? await r.json() : null;
        const url = j && (j.data?.attributes?.shareable_url || j.shareable_url);   // ShareableLinksSerializer: .../shared/<uuid>/protocol
        return url && (url.match(/\/shared\/([^/]+)\/protocol/) || [])[1];
      }, TASK);
      if (!share) fail('shareable link: none for the fixture task');
      else {
        const sig = () => p.evaluate(() => [...document.head.querySelectorAll('[data-turbolinks-track="reload"]')].map((e) => e.outerHTML).join(''));
        const before = await sig();
        await turboVisit(p, `/shared/${share}/protocol`);
        const shared = { sig: await sig(), styles: await p.evaluate(() => document.querySelectorAll('style#font-css-pack').length) };
        if (shared.sig !== before) fail('shareable link page: tracked signature differs from the app');
        if (shared.styles !== 1) fail(`shareable link page: ${shared.styles} style elements`);
        const back = await p.evaluate(() => typeof window.Turbolinks === 'object');
        if (!back) fail('shareable link page: no Turbolinks (return trip not testable)');
        else await turboVisit(p, `/modules/${TASK}/protocols`);
        report.shareableLink = { sameSignature: shared.sig === before, styles: shared.styles, turbolinksOnSharedPage: back };
      }
    } finally { await ctx.close(); }
  }

  // 1c. Read-only Notes (project Viewer): same element, not editable.
  {
    const vstate = await signIn(VIEWER_EMAIL, VIEWER_PASSWORD_FILE);
    if (!vstate) fail('viewer sign-in failed');
    else {
      const ctx = await newCtx(1366, 768, vstate);
      try {
        const p = await ctx.newPage();
        await p.goto(`${BASE}/modules/${TASK}/protocols`, { waitUntil: 'load' });
        await p.waitForSelector('#obt-editor:not([hidden]) .tiptap strong', { timeout: 30000 });
        await p.waitForTimeout(1000);
        const m = await p.evaluate(() => {
          const t = document.querySelector('#obt-editor .tiptap');
          return { editable: t.getAttribute('contenteditable'), fam: getComputedStyle(t.querySelector('p')).fontFamily };
        });
        report.readOnlyNotes = m;
        if (m.editable !== 'false') fail(`read-only Notes: contenteditable=${m.editable}`);
        expectFamily('read-only Notes', m.fam);
        const pf = await platformFonts(p, `#obt-editor .tiptap :is(${SAMPLE_SEL})`, false);
        report['readOnlyNotes platform'] = pf; expectRendered('read-only Notes', pf);
        await cspEvents(p, 'read-only Notes');
      } finally { await ctx.close(); }
    }
  }

  // 2. Notes fallback, kept visible: the editor never gets a ticket.
  {
    const ctx = await newCtx(1366, 768);
    try {
      abortingTicket = true;
      await ctx.route(/\/obt\/tasks\/\d+\/notes\/ticket/, (r) => r.abort());
      const p = await ctx.newPage();
      await p.goto(`${BASE}/modules/${TASK}/protocols`, { waitUntil: 'load' });
      await p.waitForSelector('#obt-fallback strong', { state: 'visible', timeout: 15000 });
      await p.waitForTimeout(1000);
      const fam = await p.evaluate(() => getComputedStyle(document.querySelector('#obt-fallback p')).fontFamily);
      const vis = await p.isVisible('#obt-fallback');
      report.fallback = { fam, vis };
      if (!vis) fail('fallback: not visible');
      expectFamily('fallback', fam);
      const faces = await faceStatus(p); report['fallback faces'] = faces; expectFaces('fallback', faces);
      const pf = await platformFonts(p, `#obt-fallback :is(${SAMPLE_SEL})`, false);
      report['fallback platform'] = pf; expectRendered('fallback', pf);
      await cspEvents(p, 'fallback');
    } finally { await ctx.close(); abortingTicket = false; }
  }

  const iframeChecks = async (p, tag) => {
    const handle = await p.waitForSelector('.tox-edit-area iframe', { timeout: 20000 });
    const frame = await handle.contentFrame();
    await frame.waitForSelector('body.mce-content-body strong', { timeout: 15000 });
    await p.waitForTimeout(500);
    const m = await frame.evaluate(() => ({
      packs: document.querySelectorAll('head style#font-css-pack').length,
      body: getComputedStyle(document.body).fontFamily,
      p: getComputedStyle(document.querySelector('body p')).fontFamily,
    }));
    const [menubar] = await chromeUnchanged(p, `${tag} TinyMCE chrome`, ['.tox-menubar .tox-mbtn', '.tox-toolbar__primary button']);
    report[tag] = { ...m, menubar };
    if (m.packs !== 1) fail(`${tag}: ${m.packs} #font-css-pack in the iframe head`);
    expectFamily(`${tag} body`, m.body); expectFamily(`${tag} p`, m.p);
    expectChrome(`${tag} TinyMCE menubar`, menubar);
    const faces = await faceStatus(frame); report[`${tag} faces`] = faces; expectFaces(tag, faces);
    const pf = await platformFonts(p, `body.mce-content-body :is(${SAMPLE_SEL})`, true);
    report[`${tag} platform`] = pf; expectRendered(tag, pf);
    await cspEvents(p, tag);
    return frame;
  };

  // 3. TinyMCE via packs/tiny_mce.js: the fixture step's text, reached by a Turbolinks visit, opened twice, cancelled.
  {
    const ctx = await newCtx(1366, 768);
    try {
      const p = await ctx.newPage();
      await p.goto(`${BASE}/projects`, { waitUntil: 'load' });
      await turboVisit(p, `/modules/${TASK}/protocols`);
      for (const round of [1, 2]) try {
        if (round === 2) { await p.setViewportSize({ width: 1280, height: 800 }); await p.waitForTimeout(500); }   // narrowest side-by-side
        await p.locator('.step-container .content__text-container .tinymce-view').first().click();   // click-to-edit view
        await iframeChecks(p, `step text open ${round}`);
        // layout with the editor open: no page overflow, the editor inside its step, Notes and Protocol columns still apart
        const frameOverflow = await (await (await p.$('.tox-edit-area iframe')).contentFrame()).evaluate(async () => {
          await document.fonts.ready;
          return document.documentElement.scrollWidth - document.documentElement.clientWidth;
        });
        const lay = await p.evaluate(async () => {
          await document.fonts.ready;
          const ed = document.querySelector('.step-container .tox-tinymce')?.getBoundingClientRect();
          const step = document.querySelector('.step-container .tox-tinymce')?.closest('.step-container')?.getBoundingClientRect();
          const notes = document.querySelector('.obt-notes')?.getBoundingClientRect();
          const proto = document.querySelector('.obt-task-side-by-side > .task-section')?.getBoundingClientRect();
          return { docOverflow: document.documentElement.scrollWidth - innerWidth, inStep: !!(ed && step) && ed.left >= step.left - 1 && ed.right <= step.right + 1,
            overlap: notes && proto ? Math.round(notes.right - proto.left) : null };
        });
        lay.width = await p.evaluate(() => innerWidth); lay.frameOverflow = frameOverflow;
        report[`step text open ${round} layout`] = lay;
        if (frameOverflow > 0) fail(`step text open ${round}: editor content overflows horizontally by ${frameOverflow}px`);
        if (lay.docOverflow > 0) fail(`step text open ${round}: page overflows by ${lay.docOverflow}px`);
        if (!lay.inStep) fail(`step text open ${round}: editor not inside its step`);
        if (lay.overlap === null || lay.overlap > 0) fail(`step text open ${round}: Notes / Protocol overlap ${lay.overlap}`);
        if (round === 1) await shot(p, 'step-tinymce');
        const cancel = p.locator('.tox-menubar .tinymce-cancel-button button');   // core moves Cancel into the menubar
        await cancel.click();
        await p.waitForSelector('.tox-edit-area iframe', { state: 'detached', timeout: 15000 });
      } catch (e) { fail(`step text round ${round}: ${e.message.split('\n')[0]}`); break; }
    } finally { await ctx.close(); }
  }

  // 4. TinyMCE via vue/shared/tinymce_editor.vue: "New project" modal, reached by a Turbolinks visit, opened twice, never saved.
  {
    const ctx = await newCtx(1366, 768);
    try {
      const p = await ctx.newPage();
      await p.goto(`${BASE}/dashboard`, { waitUntil: 'load' });
      await turboVisit(p, '/projects');
      for (const round of [1, 2]) try {
        await p.locator('[data-e2e="e2e-BT-topToolbar-create"]').click();   // "New project"
        const handle = await p.waitForSelector('[data-e2e="e2e-MD-projects-newProject"] .tox-edit-area iframe', { timeout: 20000 });
        const frame = await handle.contentFrame();
        await frame.waitForSelector('body.mce-content-body', { timeout: 15000 });
        await frame.click('body');
        await p.keyboard.type('Sample plain ');
        await p.keyboard.press('Control+b'); await p.keyboard.type('bold ');
        await p.keyboard.press('Control+i'); await p.keyboard.type('bold italic ');
        await p.keyboard.press('Control+b'); await p.keyboard.type('italic');
        await p.keyboard.press('Control+i');
        await iframeChecks(p, `project modal open ${round}`);
        if (round === 1) await shot(p, 'project-modal');
        await p.locator('[data-e2e="e2e-BT-projects-newProjectModal-cancel"]').click();
        await p.waitForSelector('[data-e2e="e2e-MD-projects-newProject"]', { state: 'detached', timeout: 15000 });
      } catch (e) { fail(`project modal round ${round}: ${e.message.split('\n')[0]}`); break; }
    } finally { await ctx.close(); }
  }

  // 5. Label template ZPL editor (edit mode, not saved).
  {
    const ctx = await newCtx(1366, 768);
    try {
      const p = await ctx.newPage();
      await p.goto(`${BASE}/label_templates/${LABEL_TEMPLATE}`, { waitUntil: 'load' });
      await p.waitForTimeout(800);
      const before = await faceStatus(p);
      if (!before.includes('400/normal:unloaded')) fail(`zpl: regular face already loaded before the editor opened (${before})`);
      await p.locator('.label-view-container').click();
      await p.waitForSelector('.label-textarea', { timeout: 15000 });
      await p.waitForTimeout(800);
      const fam = await p.evaluate(() => getComputedStyle(document.querySelector('.label-textarea')).fontFamily);
      report.zpl = { fam };
      expectFamily('zpl', fam);
      // CDP cannot reach a textarea's text (it lives in the user-agent shadow DOM). The regular face is unloaded before the editor
      // opens and loaded after (faces load only when text uses them), so the textarea's text is what uses it.
      const faces = await faceStatus(p); report['zpl faces'] = { before, after: faces };
      await chromeUnchanged(p, 'zpl', ['.label-view-container ~ *, .refresh-preview', 'body']);
      await cspEvents(p, 'zpl');
      if (!faces.includes('400/normal:loaded')) fail(`zpl: regular face not loaded (${faces})`);
      await shot(p, 'zpl');
    } finally { await ctx.close(); }
  }

  // 6. Font responses and console.
  report.fontResponses = { count: fontResponses.length, distinct: [...new Set(fontResponses.map((r) => JSON.stringify(r)))].map((j) => JSON.parse(j)) };
  for (const r of fontResponses) {          // every response, not deduplicated
    if (!/^\/obt\/assets\/MesloLGS-NF-(Regular|Bold|Italic|BoldItalic)\.woff2\?v=[0-9a-f]{12}$/.test(r.url)) fail(`font URL ${r.url}`);
    if (r.status !== 200 && r.status !== 304) fail(`font ${r.url}: HTTP ${r.status}`);
    if (r.status === 200 && r.type !== 'font/woff2') fail(`font ${r.url}: content-type ${r.type}`);
    if (r.status === 200 && r.cache !== 'max-age=3600, private') fail(`font ${r.url}: cache-control ${r.cache}`);
  }
  for (const face of ['Regular', 'Bold', 'Italic', 'BoldItalic']) {
    if (!fontResponses.some((r) => r.url.startsWith(`/obt/assets/MesloLGS-NF-${face}.woff2?`) && r.status === 200)) fail(`no 200 response for ${face}`);
  }
  report.consoleErrors = consoleErrors; report.ignoredConsoleErrors = ignored;
  if (consoleErrors.length) fail(`console errors: ${consoleErrors.length}`);
  return { failures, report };
}
