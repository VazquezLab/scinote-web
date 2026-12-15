// SPDX-License-Identifier: MPL-2.0
// Editor font check (app/overrides/layouts/editor_font.rb, vendor/assets/obt/fonts/README.md): MesloLGS Nerd Font Mono is the
// rendered font of every editor writing surface, of spreadsheet (Handsontable) cells, rendered read-only text, the Notes versions
// viewer and inventory item cells; UI chrome keeps SciNote's font and the font size is unchanged.
// - collaborative Notes (#obt-editor .tiptap) and its sync fallback (#obt-fallback, kept visible by aborting the ticket request);
// - TinyMCE through both core wrappers, each reached by a Turbolinks visit and opened twice (the step editor at 1366 then 1280 px,
//   with its layout and in-iframe overflow measured): a protocol step text (packs/tiny_mce.js)
//   and the "New project" modal (vue/shared/tinymce_editor.vue). Inside each iframe: exactly one cloned <style id="font-css-pack">;
// - the label template ZPL editor (.label-textarea);
// - read-only Notes as a project Viewer (fixture user) and Turbolinks: no full reload on a normal visit (also into the task's
//   shareable-link page, layouts/shareable_links), a full reload (and still one style element) when the tracked style differs, as
//   after a font update; each @font-face URL's ?v= equals the sha256 prefix of the bytes it serves.
// Per surface: computed font-family, the faces' status in the document that renders the text (page or iframe), and Chromium's
// CSS.getPlatformFontsForNode on the element that directly holds the text (custom font FAMILY, glyphCount > 0).
// Sections 7-11 (v2): read-only views and grids as admin, Viewer and an anonymous visitor of the task's shareable link (fonts served
// without sign-in, other assets not), the Handsontable cell editor and context menu, the versions viewer, a protocol template, an
// import-preview style grid, an inventory, and the Handsontable geometry after a late font load (_editor_font_hot_script): a warm
// reference, a cold run with the font held until the grid rendered with the fallback, and a control with the re-render disabled. Also: font
// responses (each: same origin, 200/304, font/woff2, "max-age=3600, private"), no CSP violation events (page and iframes), no console
// errors at all, Notes toolbar / layout not broken, and chrome unchanged: the chrome's families with the style disabled equal those with it.
// Read-only: TinyMCE editors are cancelled / modals closed without saving; sample text typed into the project modal is discarded.
// Fixture: test/editor_font_fixtures.rb (prints TASK=<id> TEMPLATE=<id> INVENTORY=<id> and the viewer). Run with the Playwright MCP: browser_run_code_unsafe with this file
// as `filename` after setting the constants; the JSON report's `failures` must be empty. Sign-in as in narrow_viewports_check.js.
async (page) => {
  const BASE = 'http://127.0.0.1:3000';     // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local file with that user's password
  const FONTS_README = null;                // set to the local addons/openbench_task_layout/vendor/assets/obt/fonts/README.md (checksum source)
  const TASK = null;                        // TASK=<id> printed by test/editor_font_fixtures.rb
  const VIEWER_EMAIL = null;                // VIEWER_EMAIL=... printed by the fixture (one viewer per fixture project)
  const VIEWER_PASSWORD_FILE = null;        // VIEWER_PASSWORD_FILE=... printed by the fixture (local secret file, never printed)
  const TEMPLATE = null;                    // TEMPLATE=<id> printed by the fixture (synthetic protocol template with a table)
  const INVENTORY = null;                   // INVENTORY=<id> printed by the fixture (synthetic inventory with one item)
  const LABEL_TEMPLATE = 1;                 // a ZPL label template id (seeded "SciNote Item (ZPL, 300dpi)")
  const SHOTS = null;                       // directory for screenshots, or null
  const FAMILY = 'MesloLGS Nerd Font Mono';
  // SHA-256 in the test runner (WebCrypto; the page's crypto.subtle is unavailable on a plain-http origin)
  const sha256 = async (buf) => Buffer.from(await globalThis.crypto.subtle.digest('SHA-256', buf)).toString('hex');
  const fontUrls = (p) => p.evaluate(() => [...document.querySelector('style#font-css-pack').textContent.matchAll(/url\(["']?([^"')]+)["']?\)/g)].map((m) => m[1]));
  const FONT_RE = /\/obt\/assets\/MesloLGSNerdFontMono-(Regular|Bold|Italic|BoldItalic)\.woff2/;
  const failures = [];
  const report = {};
  const fail = (m) => failures.push(m);
  if (!PASSWORD_FILE || !FONTS_README || !TASK || !VIEWER_EMAIL || !VIEWER_PASSWORD_FILE || !TEMPLATE || !INVENTORY) {
    return { failures: ['PASSWORD_FILE / FONTS_README / TASK / VIEWER_* / TEMPLATE / INVENTORY not set'] };
  }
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
  let tableState404 = 0;
  const ignored = {};
  const ANON = 'anonymous';                 // newCtx(w, h, ANON): no session (shareable-link visitor)
  const newCtx = async (w, h, st = state) => {
    const ctx = await browser.newContext({ viewport: { width: w, height: h }, ...(st === ANON ? {} : { storageState: st }) });
    // CSP violation events in every document (page and same-origin iframes such as TinyMCE's), collected on the top window
    await ctx.addInitScript(() => {
      const top = window.top === window ? window : window.top;
      top.__obtCsp = top.__obtCsp || [];
      document.addEventListener('securitypolicyviolation', (e) => top.__obtCsp.push(`${e.violatedDirective} ${e.blockedURI}`));
    });
    ctx.on('response', (r) => {
      if (FONT_RE.test(r.url())) {
        const hd = r.headers();
        fontResponses.push({ url: r.url().replace(BASE, ''), status: r.status(), type: hd['content-type'], cache: hd['cache-control'] });
      }
    });
    ctx.on('page', (pg) => {
      pg.on('console', (m) => {
        if (m.type() !== 'error') return;
        const t = m.text();
        // core asks for a saved inventory table state that a fresh (fixture) inventory does not have yet: its 404 and console line
        const freshInventory = tableState404 > 0 && pg.url().includes(`/repositories/${INVENTORY}`)
          && t === 'Failed to load resource: the server responded with a status of 404 (Not Found)';
        if (freshInventory) tableState404 -= 1;
        const known = KNOWN_ERRORS.some((re) => re.test(t)) || (abortingTicket && t === 'Failed to load resource: net::ERR_FAILED') || freshInventory;
        if (known) ignored[t] = (ignored[t] || 0) + 1;
        else consoleErrors.push(`${pg.url().replace(BASE, '')}: ${t.slice(0, 300)}`);
      });
      pg.on('pageerror', (e) => consoleErrors.push(`${pg.url().replace(BASE, '')}: pageerror ${String(e.message).slice(0, 300)} @ ${String(e.stack || '').split('\n').slice(1, 3).join(' | ').slice(0, 300)}`));
      pg.on('response', (r) => {
        if (r.status() !== 404) return;
        if (r.url() === `${BASE}/user_settings/repository_table_${INVENTORY}_active_table_state`) { tableState404 += 1; ignored['404 fresh inventory table state'] = (ignored['404 fresh inventory table state'] || 0) + 1; return; }
        consoleErrors.push(`404 ${r.url().replace(BASE, '')}`);
      });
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
  // CDP: platform fonts of the text inside a form control's user-agent shadow root (a textarea's inner editor)
  const platformFontsUA = async (p, selector) => {
    const cdp = await p.context().newCDPSession(p);
    try {
      await cdp.send('DOM.enable'); await cdp.send('CSS.enable');
      const { root } = await cdp.send('DOM.getDocument', { depth: 0 });
      const { nodeId } = await cdp.send('DOM.querySelector', { nodeId: root.nodeId, selector });
      if (!nodeId) return [];
      const { node } = await cdp.send('DOM.describeNode', { nodeId, depth: -1, pierce: true });
      const ids = [];
      const walk = (n) => { if (n.nodeType === 1 && n.backendNodeId) ids.push(n.backendNodeId); (n.children || []).concat(n.shadowRoots || []).forEach(walk); };
      (node.shadowRoots || []).forEach(walk);
      if (!ids.length) return [];
      const { nodeIds } = await cdp.send('DOM.pushNodesByBackendIdsToFrontend', { backendNodeIds: ids });
      const out = [];
      for (const id of nodeIds) { if (id) { const { fonts } = await cdp.send('CSS.getPlatformFontsForNode', { nodeId: id }); if (fonts.length) out.push(fonts.map((f) => ({ family: f.familyName, custom: f.isCustomFont, glyphs: f.glyphCount }))); } }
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
  // expected sha256 per served font file, read from the fonts README's table (the single checksum source)
  const readmeDigests = async () => {
    const ctx = await browser.newContext();
    try {
      await ctx.route(BASE + '/__obt_fonts_readme', (r) => r.fulfill({ path: FONTS_README, contentType: 'text/plain' }));
      const p = await ctx.newPage();
      await p.goto(BASE + '/__obt_fonts_readme');
      const text = await p.evaluate(() => document.body.innerText);
      return Object.fromEntries([...text.matchAll(/\| `(MesloLGSNerdFontMono-\w+\.woff2|LICENSE)` \| ([0-9a-f]{64}) \|/g)].map((m) => [m[1], m[2]]));
    } finally { await ctx.close(); }
  };
  const EXPECTED = await readmeDigests();
  if (Object.keys(EXPECTED).length !== 5) return { failures: [`fonts README: ${Object.keys(EXPECTED).length} digests found (4 fonts + LICENSE)`] };
  const expectedFor = (u) => EXPECTED[(u.match(/MesloLGSNerdFontMono-\w+\.woff2/) || [])[0]];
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
    // exactly one copy of the head style and of the head Handsontable script after every visit (Turbolinks merges <head> by outerHTML)
    const heads = await p.evaluate(() => ({ style: document.querySelectorAll('head style#font-css-pack').length,
      script: [...document.head.querySelectorAll('script')].filter((x) => x.textContent.includes('__obtEditorFontHot')).length }));
    if (heads.style !== 1 || heads.script !== 1) fail(`Turbolinks visit to ${path}: head has ${heads.style} font styles, ${heads.script} Handsontable scripts`);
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
      const dig = [];
      for (const u of await fontUrls(p)) {   // authenticated (the context's session cookie)
        const r = await ctx.request.get(BASE + u);
        dig.push({ url: u, v: new URL(BASE + u).searchParams.get('v'), status: r.status(), sha256: await sha256(await r.body()) });
      }
      report.digests = dig;
      if (dig.length !== 4) fail(`digests: ${dig.length} @font-face URLs`);
      for (const d of dig) if (d.status !== 200 || !d.v || d.sha256 !== expectedFor(d.url) || !d.sha256.startsWith(d.v)) fail(`digest mismatch ${d.url}: ${d.sha256}`);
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

  // ---- v2 surfaces: grids, read-only views, inventory, anonymous shareable link ----
  // computed family of the first element matching each selector + font size with the style on and off (size must not change)
  const fontOf = (target, sels) => target.evaluate((list) => {
    const st = document.querySelector('style#font-css-pack');
    const read = () => list.map((s) => { const e = document.querySelector(s); return e ? [getComputedStyle(e).fontFamily, getComputedStyle(e).fontSize] : null; });
    const on = read(); if (st) st.media = 'not all'; const off = read(); if (st) st.removeAttribute('media');
    return list.map((s, i) => ({ sel: s, fam: on[i] && on[i][0], size: on[i] && on[i][1], sizeOff: off[i] && off[i][1] }));
  }, sels);
  // each selector: Meslo family, same size as without the style, rendered glyphs from the font (CDP)
  const expectSurfaces = async (p, tag, sels) => {
    const r = await fontOf(p, sels);
    report[tag] = r;
    for (const x of r) {
      if (!x.fam) { fail(`${tag}: ${x.sel} not found`); continue; }
      expectFamily(`${tag} ${x.sel}`, x.fam);
      if (x.size !== x.sizeOff) fail(`${tag} ${x.sel}: font-size ${x.sizeOff} -> ${x.size}`);
      const pf = await platformFonts(p, x.sel, false);
      report[`${tag} ${x.sel} platform`] = pf; expectRendered(`${tag} ${x.sel}`, pf.slice(0, 3));
    }
  };
  const shareUuid = (p) => p.evaluate(async (t) => {
    const r = await fetch(`/modules/${t}/shareable_link`, { headers: { Accept: 'application/json' } });
    const j = r.ok ? await r.json() : null;
    const url = j && (j.data?.attributes?.shareable_url || j.shareable_url);
    return url && (url.match(/\/shared\/([^/]+)\/protocol/) || [])[1];
  }, TASK);
  const HOT_CELL = '.ht_master tbody td';
  // the protocols.io import preview: core's own preview modal (#protocol-preview-modal on the protocols list) filled the way
  // protocolsio.js does it (modal body html, initHandsOnTable, show, initHandsOnTable again) with the markup the server renders for a
  // table step ([data-role=hot-table] > [data-role=step-hot-table] + .hot-contents); synthetic data, nothing imported or saved
  const BUILD_PREVIEW = (data) => {
    if (!window.initHandsOnTable && window.protocolSteps) window.protocolSteps();
    const modal = window.jQuery('#protocol-preview-modal');
    const body = modal.find('.modal-body');
    body.html('<div id="obt-font-preview-grid"><div data-role="hot-table"><div data-role="step-hot-table"></div>'
      + '<input type="hidden" class="hot-contents"></div></div>');
    body.find('.hot-contents').attr('value', JSON.stringify({ data }));
    window.initHandsOnTable(body);
    modal.modal('show');
    window.initHandsOnTable(body);
    return !!body.find('[data-role="step-hot-table"]').data('handsontable');
  };
  const CLOSE_PREVIEW = () => {
    const el = window.jQuery('#obt-font-preview-grid [data-role="step-hot-table"]');
    if (el.data('handsontable')) el.handsontable('destroy');
    window.jQuery('#protocol-preview-modal').modal('hide').find('.modal-body').empty();
  };
  let SHARE = null;
  {
    const ctx = await newCtx(1366, 768);
    try { const p = await ctx.newPage(); await p.goto(`${BASE}/modules/${TASK}/protocols`, { waitUntil: 'domcontentloaded' }); SHARE = await shareUuid(p); }
    finally { await ctx.close(); }
  }

  // 7. Admin: step text view (.tinymce-view), protocol description, step table cells, result text + table; cell editor, context menu.
  {
    const ctx = await newCtx(1366, 768);
    try {
      const p = await ctx.newPage();
      await p.goto(`${BASE}/modules/${TASK}/protocols`, { waitUntil: 'load' });
      await p.waitForSelector(`.step-container ${HOT_CELL}`, { timeout: 30000 });
      await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(800);
      await expectSurfaces(p, 'task admin', ['.step-container .content__text-container .tinymce-view p',
        '#protocolContainer .tinymce-view p', `.step-container ${HOT_CELL}`, '.step-container .tinymce-view pre',
        '.step-container .tinymce-view code', '#protocolContainer .tinymce-view pre']);
      await chromeUnchanged(p, 'task admin chrome', ['.step-container .ht_clone_top thead th', '.step-container .ht_clone_left tbody th',
        '.step-container .step-header', '.step-container .table-header']);
      await shot(p, 'v2-task-table');
      // cell editor: enter table edit mode, open a cell editor, Escape (nothing typed), check, leave edit mode
      await p.locator(`.step-container .hot-table-container ${HOT_CELL}`).nth(1).click();
      await p.waitForTimeout(800);
      await p.locator(`.step-container .hot-table-container ${HOT_CELL}`).nth(1).dblclick();
      await p.waitForSelector('.handsontableInputHolder textarea.handsontableInput', { state: 'visible', timeout: 10000 });
      const ed = await fontOf(p, ['.handsontableInputHolder textarea.handsontableInput']);
      report['cell editor'] = ed;
      expectFamily('cell editor', ed[0].fam);
      if (ed[0].size !== ed[0].sizeOff) fail(`cell editor: font-size ${ed[0].sizeOff} -> ${ed[0].size}`);
      const edpf = await platformFontsUA(p, '.handsontableInputHolder textarea.handsontableInput');
      report['cell editor platform'] = edpf; expectRendered('cell editor', edpf);
      await p.keyboard.press('Escape');
      // context menu (chrome): right-click a cell in edit mode
      await p.locator(`.step-container .hot-table-container ${HOT_CELL}`).nth(1).click({ button: 'right' });
      const menu = await p.waitForSelector('.htContextMenu td', { state: 'visible', timeout: 10000 }).then(() => true, () => false);
      if (!menu) fail('context menu: not shown');
      else {
        const [mf] = await chromeUnchanged(p, 'context menu', ['.htContextMenu td']);
        expectChrome('context menu', mf);
        await shot(p, 'v2-context-menu');
      }
      await p.keyboard.press('Escape');
      await p.mouse.click(5, 300);   // leave the table (core's afterUnlisten ends edit mode)
      await cspEvents(p, 'task admin');
      // results page: result text (click-to-edit view) and table
      await turboVisit(p, `/modules/${TASK}/results`);
      await p.waitForSelector(`.result-container ${HOT_CELL}, #results ${HOT_CELL}, ${HOT_CELL}`, { timeout: 30000 });
      await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(800);
      await expectSurfaces(p, 'results admin', ['.tinymce-view p', HOT_CELL, '.tinymce-view pre', '.tinymce-view code']);
      await shot(p, 'v2-results');
      await cspEvents(p, 'results admin');
    } catch (e) { fail(`section 7: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
  }

  // 8. Viewer: read-only rendered text (.view-text-element) for the step text and the protocol description, results page.
  {
    const vstate = await signIn(VIEWER_EMAIL, VIEWER_PASSWORD_FILE);
    if (!vstate) fail('viewer sign-in failed (section 8)');
    else {
      const ctx = await newCtx(1366, 768, vstate);
      try {
        const p = await ctx.newPage();
        await p.goto(`${BASE}/modules/${TASK}/protocols`, { waitUntil: 'load' });
        await p.waitForSelector('.step-container .view-text-element p', { timeout: 30000 });
        await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(800);
        await expectSurfaces(p, 'task viewer', ['.step-container .view-text-element p', '#protocolContainer .view-text-element p',
          `.step-container ${HOT_CELL}`, '.step-container .view-text-element pre', '.step-container .view-text-element code']);
        await turboVisit(p, `/modules/${TASK}/results`);
        await p.waitForSelector('.view-text-element p', { timeout: 30000 });
        await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(800);
        await expectSurfaces(p, 'results viewer', ['.view-text-element p', HOT_CELL, '.view-text-element pre', '.view-text-element code']);
        await cspEvents(p, 'viewer views');
      } catch (e) { fail(`section 8: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
    }
  }

  // 9. Anonymous visitor of the shareable link: protocol and results text (.rtf-view) and tables (core renders them there as native
  // HTML tables, .report-native-table, not Handsontable); fonts served without a session, notes.js not.
  if (!SHARE) fail('section 9: no shareable link');
  else {
    const ctx = await newCtx(1366, 768, ANON);
    try {
      const p = await ctx.newPage();
      await p.goto(`${BASE}/shared/${SHARE}/protocol`, { waitUntil: 'load' });
      await p.waitForSelector('.step-container .rtf-view p', { timeout: 30000 });
      await p.waitForSelector('.report-native-table td', { timeout: 30000 });
      await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(800);
      await expectSurfaces(p, 'shared protocol', ['.step-container .rtf-view p', '.report-native-table td', '.step-container .rtf-view pre',
        '.step-container .rtf-view code']);
      await chromeUnchanged(p, 'shared chrome', ['.report-native-table th', '.step-container .step-header']);
      await shot(p, 'v2-shared-protocol');
      await p.goto(`${BASE}/shared/${SHARE}/protocol/results`, { waitUntil: 'load' });
      await p.waitForSelector('.result-container .report-native-table td', { timeout: 30000 });
      await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(800);
      await expectSurfaces(p, 'shared results', ['.result-container .rtf-view p', '.result-container .report-native-table td']);
      // the four fonts without a session: 200, font/woff2, the README's sha256, and the ?v= is its prefix
      const anon = {};
      for (const u of await fontUrls(p)) {
        const r = await ctx.request.get(BASE + u, { maxRedirects: 0 });
        const hex = await sha256(await r.body());
        const v = new URL(BASE + u).searchParams.get('v');
        anon[u] = { status: r.status(), type: r.headers()['content-type'], sha256: hex, v, link: r.headers().link };
        if (r.status() !== 200 || anon[u].type !== 'font/woff2' || hex !== expectedFor(u) || !v || !hex.startsWith(v)) fail(`anonymous font ${u}: ${JSON.stringify(anon[u])}`);
      }
      if (Object.keys(anon).length !== 4) fail(`anonymous fonts: ${Object.keys(anon).length} URLs`);
      // the notices travel with the fonts: each font response links the served LICENSE, the style names it, and it is public
      const NOTICE = '/obt/assets/MesloLGSNerdFontMono-LICENSE.txt';
      for (const [u, a] of Object.entries(anon)) if (a.link !== `<${NOTICE}>; rel="license"`) fail(`font ${u}: Link header ${a.link}`);
      const css = await p.evaluate(() => document.querySelector('style#font-css-pack').textContent);
      if (!css.includes(NOTICE)) fail('style: no pointer to the font notices');
      const nr = await ctx.request.get(BASE + NOTICE, { maxRedirects: 0 });
      const nt = await nr.text();
      report.anonymousNotice = { status: nr.status(), type: nr.headers()['content-type'], bytes: nt.length };
      report.anonymousNotice.sha256 = await sha256(await nr.body());
      if (nr.status() !== 200 || !nr.headers()['content-type'].startsWith('text/plain') || report.anonymousNotice.sha256 !== EXPECTED.LICENSE) fail(`anonymous notice: ${JSON.stringify(report.anonymousNotice)} (README: ${EXPECTED.LICENSE})`);
      // everything else of the add-on still requires sign-in: every other shipped asset and a Notes action -> 302 to sign-in, same origin
      for (const path of ['notes.js', 'notes.css', 'notes-boot.js', 'float-nav.js', 'notes-molstar.js', 'notes-cytoscape.js'].map((f) => `/obt/assets/${f}`)
        .concat([`/obt/tasks/${TASK}/notes/ticket`, '/obt/assets/MesloLGS-NF-Regular.woff2'])) {
        const r = await ctx.request.get(BASE + path, { maxRedirects: 0 });
        const loc = r.headers().location || '';
        anon[path] = { status: r.status(), location: loc.replace(BASE, '') };
        if (r.status() !== 302 || loc !== `${BASE}/users/sign_in`) fail(`anonymous ${path}: ${r.status()} ${loc}`);
      }
      report.anonymous = anon;

      await cspEvents(p, 'shared');
    } catch (e) { fail(`section 9: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
  }

  // 10. Versions viewer (rendered version area), protocol template grid, import-preview style grid, inventory item cells.
  {
    const ctx = await newCtx(1366, 768);
    try {
      const p = await ctx.newPage();
      await p.goto(`${BASE}/modules/${TASK}/protocols`, { waitUntil: 'load' });
      await p.waitForSelector('.obt-versions-button', { timeout: 30000 });
      await p.locator('.obt-versions-button').first().click();
      await p.waitForSelector('#obt-versions .obt-versions__view > p', { state: 'visible', timeout: 15000 });
      const v = await fontOf(p, ['#obt-versions .obt-versions__view > p:not(.obt-versions__meta)', '#obt-versions .obt-versions__head h2']);
      report.versionsViewer = v;
      expectFamily('versions viewer content', v[0].fam); expectChrome('versions viewer title', v[1].fam);
      if (v[0].size !== v[0].sizeOff) fail(`versions viewer: font-size ${v[0].sizeOff} -> ${v[0].size}`);
      const vpf = await platformFonts(p, '#obt-versions .obt-versions__view > p:not(.obt-versions__meta)', false);
      report['versions viewer platform'] = vpf; expectRendered('versions viewer', vpf);
      await p.keyboard.press('Escape');
      // protocol template (team protocols): table cells. A full load: a Turbolinks visit task page -> template -> protocols list
      // makes Vue's unmount throw "Cannot read properties of null (reading 'nextSibling')", with or without the editor-font overrides
      // (pre-existing); this check is about the template's table font, not that navigation
      await p.goto(`${BASE}/protocols/${TEMPLATE}`, { waitUntil: 'load' });
      await p.waitForSelector(HOT_CELL, { timeout: 30000 });
      await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(800);
      await expectSurfaces(p, 'protocol template', [HOT_CELL]);
      // import preview path: protocols index builds preview grids with the jQuery wrapper (initHandsOnTable); same call, fixture-like data
      await turboVisit(p, '/protocols');
      await p.waitForFunction(() => window.Handsontable && window.jQuery && window.jQuery.fn.handsontable && (window.initHandsOnTable || window.protocolSteps)
        && document.querySelector('#protocol-preview-modal .modal-body'), null, { timeout: 20000 });
      await p.evaluate(BUILD_PREVIEW, [['Synthetic reagent', 'Volume per sample (uL)'], ['Buffer alpha beta', '12.5']]);
      await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(800);
      await expectSurfaces(p, 'import preview grid', [`#obt-font-preview-grid ${HOT_CELL}`]);
      await shot(p, 'v2-import-preview');
      await p.evaluate(CLOSE_PREVIEW);
      // inventory: item cells (ag-grid) in Meslo, headers chrome
      await turboVisit(p, `/repositories/${INVENTORY}`);
      await p.waitForSelector('#repositoryTable .ag-cell', { timeout: 30000 });
      await p.waitForFunction(() => [...document.querySelectorAll('#repositoryTable .ag-cell')].some((c) => c.textContent.includes('Synthetic item')), null, { timeout: 20000 });
      await p.evaluate(() => document.fonts.ready); await p.waitForTimeout(800);
      const cellSel = '#repositoryTable .ag-cell[col-id="name"], #repositoryTable .ag-cell';
      const inv = await p.evaluate((sel) => {
        const c = [...document.querySelectorAll(sel)].find((e) => e.textContent.includes('Synthetic item'));
        if (c) c.setAttribute('data-obt-font-check', '1');
        return !!c;
      }, cellSel);
      if (!inv) fail('inventory: item cell not found');
      else {
        const r = await fontOf(p, ['[data-obt-font-check="1"]']);
        report.inventoryCell = r;
        expectFamily('inventory cell', r[0].fam);
        if (r[0].size !== r[0].sizeOff) fail(`inventory cell: font-size ${r[0].sizeOff} -> ${r[0].size}`);
        const pf = await platformFonts(p, '[data-obt-font-check="1"] *', false);
        report['inventory platform'] = pf;
        if (!pf.some((fonts) => fonts.some((f) => f.family === FAMILY && f.custom && f.glyphs > 0))) fail(`inventory cell: rendered with ${JSON.stringify(pf)}`);
        await chromeUnchanged(p, 'inventory chrome', ['#repositoryTable .ag-header-cell', '#repository-toolbar']);
        await shot(p, 'v2-inventory');
      }
      await cspEvents(p, 'versions/template/preview/inventory');
    } catch (e) { fail(`section 10: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
  }

  // 11. Handsontable geometry after a late font load (_editor_font_hot_script). Per path:
  //  (a) reference: the font loaded BEFORE the grid's first render and the re-render disabled (window.obtEditorFontHotOff): an init
  //      script loads the four faces as soon as the @font-face rules exist on the protocols list (which shows no grid), and once they
  //      are loaded a Turbolinks visit (same document, same FontFace objects) opens the page with the grid;
  //  (b) cold: the font files are held until the grid has rendered with the fallback font, then released; after the re-render the
  //      geometry must equal (a) and the clones must match the master;
  //  (c) control: (b) with the re-render disabled must show the bug (column widths of the fallback measurement or clones out of step).
  // An init script records, when the first grid cell appears, whether the font was loaded at that moment.
  const geometry = (p, scope) => p.evaluate((sc) => {
    const m = document.querySelector(`${sc} .handsontable.ht_master`);
    if (!m) return null;
    const root = m.parentElement;
    const hs = (rows) => [...rows].map((r) => r.offsetHeight).join(',');
    // columns the user can see: header cells of the top clone that intersect the grid's scroll viewport (Handsontable also mounts
    // a few off-screen columns, a number that depends on timing, so only visible ones are compared); per column: header label,
    // header width and the width of the master's first-row cell in the same column
    const hold = m.querySelector('.wtHolder')?.getBoundingClientRect();
    const heads = [...(root.querySelector('.ht_clone_top thead tr')?.cells || [])];
    const firstRow = [...(m.querySelector('tbody tr')?.cells || [])];
    const visible = heads.map((h, i) => [h, i]).filter(([h]) => { const r = h.getBoundingClientRect(); return hold && r.right > hold.left + 1 && r.left < hold.right - 1; });
    return {
      cols: visible.map(([h, i]) => `${h.textContent.trim()}:${Math.round(firstRow[i]?.getBoundingClientRect().width || 0)}`).join(','),
      rows: hs(m.querySelectorAll('tbody tr')),
      topCols: visible.map(([h, i]) => `${h.textContent.trim()}:${Math.round(h.getBoundingClientRect().width)}`).join(','),
      leftRows: hs(root.querySelector('.ht_clone_left tbody')?.rows || []),
      // row identity: the row-header numbers of the clone (1..n) — every logical row is mounted, in order
      labels: [...(root.querySelector('.ht_clone_left tbody')?.rows || [])].map((r) => r.querySelector('th')?.textContent.trim()).join(','),
      colLabels: visible.map(([h]) => h.textContent.trim()).join(','),
      // largest vertical offset between row i of the master and row i of the row-header clone (top and bottom edges)
      offset: (() => {
        const mr = [...m.querySelectorAll('tbody tr')]; const cr = [...(root.querySelector('.ht_clone_left tbody')?.rows || [])];
        if (!cr.length || mr.length !== cr.length) return null;
        return Math.max(...mr.map((r, i) => { const a = r.getBoundingClientRect(); const b = cr[i].getBoundingClientRect();
          return Math.max(Math.abs(a.top - b.top), Math.abs(a.bottom - b.bottom)); }));
      })(),
      // the last row intersects the viewport (lastRowBelow: it lies entirely below it)
      lastRowInView: (() => { const r = [...m.querySelectorAll('tbody tr')].pop()?.getBoundingClientRect(); return !!r && r.top < innerHeight && r.bottom > 0; })(),
      lastRowBelow: (() => { const r = [...m.querySelectorAll('tbody tr')].pop()?.getBoundingClientRect(); return !!r && r.top >= innerHeight; })(),
    };
  }, scope);
  // core may re-layout a grid shortly after it appears (results list, panels): settle, then require three equal samples in a row
  const stableGeometry = async (p, scope) => {
    await p.waitForTimeout(1500);
    let last = null; let same = 0;
    for (let i = 0; i < 30 && same < 2; i++) {
      await p.waitForTimeout(300);
      const g = await geometry(p, scope);
      same = g && last && JSON.stringify(g) === JSON.stringify(last) ? same + 1 : 0;
      last = g;
    }
    return same >= 2 ? last : null;   // never settled: the caller fails
  };
  const geoCtx = async (st, { hotOff, preload, holdFonts, scope }) => {
    const ctx = await newCtx(1366, 900, st);
    await ctx.addInitScript(({ off, pre, fam, cell }) => {
      if (off) window.obtEditorFontHotOff = true;
      // the actual @font-face of the regular face is loaded (document.fonts.check is also true when no face matches)
      window.__obtRegularLoaded = () => [...document.fonts].some((f) => f.family.replace(/["']/g, '') === fam && f.weight === '400'
        && f.style === 'normal' && f.status === 'loaded');
      window.__obtGridAtInit = null; window.__obtFontDoneAt = null;
      document.fonts.addEventListener('loadingdone', (e) => {
        if ((e.fontfaces || []).some((f) => f.family.replace(/["']/g, '') === fam)) window.__obtFontDoneAt = performance.now();
      });
      new MutationObserver((recs) => {
        if (pre && !window.__obtPreloaded && document.querySelector('style#font-css-pack')) {
          window.__obtPreloaded = true;
          for (const f of ['400 1em', '700 1em', 'italic 400 1em', 'italic 700 1em']) document.fonts.load(`${f} "${fam}"`);
        }
        // the measured grid's first cell (scoped to the target)
        if (window.__obtGridAtInit === null && document.querySelector(cell)) window.__obtGridAtInit = window.__obtRegularLoaded();
      }).observe(document, { childList: true, subtree: true });
    }, { off: !!hotOff, pre: !!preload, fam: FAMILY, cell: `${scope} ${HOT_CELL}` });
    let release; const released = new Promise((r) => { release = r; });
    if (holdFonts) await ctx.route(FONT_RE, async (r) => { await released; await r.continue(); });
    return { ctx, release };
  };
  // reference start: the protocols list (no grid, no editor-font text), faces loaded by the init script; then a Turbolinks visit
  const viaPreloaded = async (p, path) => {
    await p.goto(`${BASE}/protocols`, { waitUntil: 'load' });
    await p.waitForFunction(() => window.__obtRegularLoaded(), null, { timeout: 30000 });
    return turboVisit(p, path);
  };
  const runGeo = async (tag, st, scope, open, logicalRows) => {
    const res = {};
    for (const mode of ['reference', 'cold', 'control']) {
      const { ctx, release } = await geoCtx(st, { hotOff: mode !== 'cold', preload: mode === 'reference', holdFonts: mode !== 'reference', scope });
      try {
        const p = await ctx.newPage();
        const info = await open(p, mode);
        await p.waitForSelector(`${scope} ${HOT_CELL}`, { timeout: 30000 });
        await p.evaluate(() => new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r))));
        const atInit = await p.evaluate(() => window.__obtGridAtInit);
        const before = await geometry(p, scope);
        // a Handsontable afterRender hook (global, on the grid's own constructor) records renders of THIS grid after a Meslo face loaded
        const hooked = await p.evaluate((sc) => {
          const root = document.querySelector(`${sc} .handsontable.ht_master`)?.parentElement;
          window.__obtGridRenderAfterFont = false;
          if (!root || !window.Handsontable) return false;
          window.Handsontable.hooks.add('afterRender', function () {
            if (this.rootElement === root && window.__obtFontDoneAt !== null) window.__obtGridRenderAfterFont = true;
          });
          return true;
        }, scope);
        if (!hooked) fail(`${tag} ${mode}: could not hook the target grid`);
        release();
        await p.evaluate(() => document.fonts.ready);
        if (mode !== 'reference') await p.waitForFunction(() => window.__obtFontDoneAt !== null, null, { timeout: 30000 }).catch(() => {});
        if (mode === 'cold') await p.waitForFunction(() => window.__obtGridRenderAfterFont, null, { timeout: 10000 }).catch(() => {});
        const after = await stableGeometry(p, scope);
        if (!after) fail(`${tag} ${mode}: geometry never settled`);
        const rerendered = await p.evaluate(() => window.__obtGridRenderAfterFont);   // before any scrolling (scrolls render too)
        // past the first screen: scroll the grid's last row into view, then measure again (rows rendered after the font swap)
        await p.evaluate((sc) => { const rows = document.querySelectorAll(`${sc} .ht_master tbody tr`); rows[rows.length - 1]?.scrollIntoView({ block: 'end' }); }, scope);
        const scrolled = await stableGeometry(p, scope);
        if (!scrolled) fail(`${tag} ${mode}: geometry never settled after scrolling`);
        // and to the right end of the grid (columns that were off-screen when the font arrived)
        await p.evaluate((sc) => { const h = document.querySelector(`${sc} .ht_master .wtHolder`); if (h) h.scrollLeft = h.scrollWidth; }, scope);
        const right = await stableGeometry(p, scope);
        if (!right) fail(`${tag} ${mode}: geometry never settled after scrolling right`);
        if (info.sameDocument === false) fail(`${tag} ${mode}: the Turbolinks visit was a full reload`);
        const loaded = await p.evaluate(() => window.__obtRegularLoaded());
        const fontDone = await p.evaluate(() => window.__obtFontDoneAt !== null);
        res[mode] = { atInit, before, after, scrolled, right, loaded, fontDone, rerendered, ...info };
        if (mode !== 'reference' && !fontDone) fail(`${tag} ${mode}: no loadingdone event for the font after the release`);
        if (mode === 'cold' && !rerendered) fail(`${tag} cold: no grid re-render after the font loaded`);
        if (mode === 'control' && rerendered) fail(`${tag} control: the grid re-rendered after the font loaded (not attributable to the add-on)`);
        if (mode === 'reference' && atInit !== true) fail(`${tag} reference: font not loaded at the grid's first render`);
        if (mode !== 'reference' && atInit !== false) fail(`${tag} ${mode}: font already loaded at the grid's first render`);
        if (!loaded) fail(`${tag} ${mode}: font not loaded at the end`);
        if (mode === 'cold') await cspEvents(p, `${tag} cold`);
      } catch (e) { fail(`${tag} ${mode}: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
    }
    report[`geometry ${tag}`] = res;
    const ref = res.reference?.after; const cold = res.cold?.after; const ctl = res.control?.after;
    if (!ref || !cold || !ctl) { fail(`${tag}: geometry missing`); return; }
    if (cold.cols !== ref.cols || cold.rows !== ref.rows) fail(`${tag}: cold geometry ${JSON.stringify(cold)} != reference ${JSON.stringify(ref)}`);
    const rs = res.reference.scrolled; const cs = res.cold.scrolled;
    const want = Array.from({ length: logicalRows }, (_, i) => String(i + 1)).join(',');
    for (const [m, g] of [['reference', rs], ['cold', cs]]) {
      if (!g || g.labels !== want || g.rows.split(',').length !== logicalRows) fail(`${tag} ${m}: not every logical row (1..${logicalRows}) is mounted in order: ${g && g.labels}`);
      for (const [w, x] of [['before scrolling', res[m].after], ['after scrolling', g]]) {
        if (!x || x.offset === null || x.offset > 0.5) fail(`${tag} ${m}: master and row-header rows not aligned ${w} (offset ${x && x.offset})`);
      }
      if (!g || !g.lastRowInView) fail(`${tag} ${m}: the last row is not in view after scrolling`);
      if (logicalRows >= 40 && !(res[m].after && res[m].after.lastRowBelow)) fail(`${tag} ${m}: the last row was not below the viewport before scrolling (scroll not exercised)`);
    }
    if (!rs || !cs || cs.cols !== rs.cols || cs.rows !== rs.rows || cs.leftRows !== cs.rows) fail(`${tag}: after scrolling, cold ${JSON.stringify(cs)} vs reference ${JSON.stringify(rs)}`);
    const rr = res.reference.right; const cr = res.cold.right;
    if (!rr || !cr || cr.cols !== rr.cols || cr.colLabels !== rr.colLabels || cr.topCols !== cr.cols) fail(`${tag}: after scrolling right, cold ${JSON.stringify(cr)} vs reference ${JSON.stringify(rr)}`);
    if (logicalRows >= 40 && rr && rs && rr.colLabels === rs.colLabels) fail(`${tag}: scrolling right did not change the rendered columns (no off-screen columns exercised)`);
    if (cold.topCols !== cold.cols || cold.leftRows !== cold.rows) fail(`${tag}: cold clones out of step ${JSON.stringify(cold)}`);
    const stale = ctl.cols === res.control.before.cols && ctl.cols !== ref.cols;
    const desync = ctl.leftRows !== ctl.rows || ctl.topCols !== ctl.cols;
    if (!stale && !desync) fail(`${tag}: control did not reproduce the bug ${JSON.stringify(res.control)}`);
  };
  // Vue step grid, task page reached by a Turbolinks visit from the protocols list (a fresh Handsontable constructor)
  {
  await runGeo('task step grid (Turbolinks)', state, '.step-container', async (p, mode) => {
    await p.goto(`${BASE}/protocols`, { waitUntil: 'load' });
    await p.waitForFunction(() => !!window.Handsontable, null, { timeout: 20000 });
    if (mode === 'reference') await p.waitForFunction(() => window.__obtRegularLoaded(), null, { timeout: 30000 });
    await p.evaluate(() => { window.__obtOldHot = window.Handsontable; });
    const same = await turboVisit(p, `/modules/${TASK}/protocols`);
    await p.waitForSelector(`.step-container ${HOT_CELL}`, { timeout: 30000 });
    const fresh = await p.evaluate(() => !!window.Handsontable && window.Handsontable !== window.__obtOldHot);
    if (!fresh) fail('task step grid: Turbolinks visit did not create a new Handsontable constructor');
    return { sameDocument: same, freshConstructor: fresh };
  }, 40);   // the fixture's 40-row step table
  // Vue result grid (cold load of the results page)
  // (held fonts delay the load event: wait for DOMContentLoaded only)
  await runGeo('result grid', state, '', async (p, mode) => {
    if (mode === 'reference') return { sameDocument: await viaPreloaded(p, `/modules/${TASK}/results`) };
    await p.goto(`${BASE}/modules/${TASK}/results`, { waitUntil: 'domcontentloaded' });
    return {};
  }, 4);
  // jQuery-wrapper grid (the protocols.io import preview path, initHandsOnTable) built in the protocols list page
  await runGeo('import preview grid (core modal)', state, '#obt-font-preview-grid', async (p, mode) => {
    await p.goto(`${BASE}/protocols`, { waitUntil: 'domcontentloaded' });
    await p.waitForFunction(() => window.Handsontable && window.jQuery && window.jQuery.fn.handsontable && (window.initHandsOnTable || window.protocolSteps)
      && document.querySelector('#protocol-preview-modal .modal-body'), null, { timeout: 30000 });
    if (mode === 'reference') await p.waitForFunction(() => window.__obtRegularLoaded(), null, { timeout: 30000 });
    await p.evaluate(BUILD_PREVIEW, [['Synthetic reagent', 'Volume per sample (uL)', 'Notes 0O1lI'], ['Buffer alpha beta', '12.5', 'mix gently before use'],
      ['Enzyme mix gamma', '0.75', 'keep on ice at all times']]);
    return {};
  }, 3);
  }

  // 12. Handsontable 6.2.2 batch boundary: its all-columns measurement works in batches of 51 and skips the last column of a grid with
  // 52 columns. A synthetic 52-column grid (not a core surface): the unfixed recovery (the plugin's own recalculateAllColumnsWidth + render,
  // what the script did before) leaves the off-screen last column unmeasured (upstream defect, a control), the script's handler measures it.
  {
    const ctx = await browser.newContext({ storageState: state, viewport: { width: 1366, height: 768 } });
    try {
      const p = await ctx.newPage();
      await p.goto(`${BASE}/protocols`, { waitUntil: 'load' });
      await p.waitForFunction(() => !!window.Handsontable, null, { timeout: 20000 });
      const res = await p.evaluate(async (fam) => {
        // the real faces must be loaded (the grids' cells use the editor font once the style rules exist on the page)
        await Promise.all(['400 1em', '700 1em', 'italic 400 1em', 'italic 700 1em'].map((f) => document.fonts.load(`${f} "${fam}"`)));
        const loaded = document.fonts.check(`1em "${fam}"`) && [...document.fonts].some((f) => f.family.replace(/["']/g, '') === fam && f.status === 'loaded');
        const make = (id) => {
          const el = document.createElement('div'); el.id = id; el.style.cssText = 'width:400px;height:120px;overflow:hidden';
          document.body.appendChild(el);
          const row = Array.from({ length: 52 }, (_, i) => 'c' + i); row[51] = 'Synthetic last column value 0O1lI';
          return new window.Handsontable(el, { data: [row], autoColumnSize: true, width: 400, height: 120, licenseKey: 'non-commercial-and-evaluation' });
        };
        const wait = () => new Promise((r) => setTimeout(r, 600));
        const ctl = make('obt-batch-control'); const fixed = make('obt-batch-fixed'); const warm = make('obt-batch-warm');
        const cp = ctl.getPlugin('autoColumnSize'); const fp = fixed.getPlugin('autoColumnSize'); const wp = warm.getPlugin('autoColumnSize');
        // warm reference: the last column measured directly with the faces loaded
        wp.calculateColumnsWidth(51, undefined, true);
        const warmLast = wp.widths[51];
        // control: the plugin's own recovery without the explicit last-column measurement (what the script did before)
        cp.recalculateAllColumnsWidth(); ctl.render(); await wait();
        const controlLast = cp.widths[51];
        // the script's handler, triggered by a loadingdone event carrying a face of the editor font
        fp.clearCache();
        document.fonts.dispatchEvent(new FontFaceSetLoadEvent('loadingdone', { fontfaces: [new FontFace(fam, 'local(serif)')] }));
        await wait();
        const n = (v) => (v === undefined ? null : v);
        const out = { loaded, warmLast: n(warmLast), controlLast: n(controlLast), fixedLast: n(fp.widths[51]), fixedFirst: n(fp.widths[0]) };
        for (const g of [ctl, fixed, warm]) { const el = g.rootElement; g.destroy(); el.remove(); }
        return out;
      }, FAMILY);
      report.batchBoundary = res;
      if (res.controlLast !== null) fail(`batch boundary: the unfixed recovery measured column 51 (${res.controlLast}): Handsontable changed, re-evaluate the workaround`);
      if (!res.loaded) fail(`batch boundary: the editor font was not loaded ${JSON.stringify(res)}`);
      if (!(res.warmLast > 60) || res.fixedLast !== res.warmLast || !(res.fixedFirst > 0)) fail(`batch boundary: the handler's column 51 width differs from the font-loaded measurement ${JSON.stringify(res)}`);
    } catch (e) { fail(`batch boundary: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
  }

  // 6. Font responses and console.
  report.fontResponses = { count: fontResponses.length, distinct: [...new Set(fontResponses.map((r) => JSON.stringify(r)))].map((j) => JSON.parse(j)) };
  for (const r of fontResponses) {          // every response, not deduplicated
    if (!/^\/obt\/assets\/MesloLGSNerdFontMono-(Regular|Bold|Italic|BoldItalic)\.woff2\?v=[0-9a-f]{12}$/.test(r.url)) fail(`font URL ${r.url}`);
    if (r.status !== 200 && r.status !== 304) fail(`font ${r.url}: HTTP ${r.status}`);
    if (r.status === 200 && r.type !== 'font/woff2') fail(`font ${r.url}: content-type ${r.type}`);
    if (r.status === 200 && r.cache !== 'max-age=3600, private') fail(`font ${r.url}: cache-control ${r.cache}`);
  }
  for (const face of ['Regular', 'Bold', 'Italic', 'BoldItalic']) {
    if (!fontResponses.some((r) => r.url.startsWith(`/obt/assets/MesloLGSNerdFontMono-${face}.woff2?`) && r.status === 200)) fail(`no 200 response for ${face}`);
  }
  report.consoleErrors = consoleErrors; report.ignoredConsoleErrors = ignored;
  if (consoleErrors.length) fail(`console errors: ${consoleErrors.length}`);
  return { failures, report };
}
