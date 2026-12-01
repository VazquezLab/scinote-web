// SPDX-License-Identifier: MPL-2.0
// Notes paste / drop of images and files that are NOT uploaded (bugs-codex/notes-silently-discards-pasted-screenshots.md, then the
// owner's decisions of 2026-12-01: an image alone on the clipboard / in a drop is uploaded as a task image - see
// notes_paste_upload_check.js - and data: / inline-svg images in pasted web content are replaced by the text marker "[Image not pasted]").
// Checked with synthetic clipboard / drag events on the editor:
// - refused outright (document, selection and saved note unchanged): an SVG file ("Only PNG, JPEG or WebP ..."), and on the paths
//   ProseMirror skips (IME composition paste, drop without a resolvable position) anything that would be lost ("Nothing was inserted ...");
//   offline an image paste is refused ("... only while Notes is connected");
// - marked: HTML-only data: image / inline svg (also a labelled svg) pasted or dropped, a token image next to a data: image (the token
//   image is kept) -> "[Image not pasted]" text + notice "Some images were not pasted ...";
// - partly inserted: text + data: image, malformed token + data: image, an empty table + data: image, a URL image + data: image -> marker
//   + "Some images were not pasted"; caption (plain or HTML) + PNG file, text + PDF file, a task image token + PNG file -> "Images or
//   files were left out";
// - unchanged (no notice): a spreadsheet range (HTML table + its PNG rendering; also an empty range), a task image token copied from the
//   editor, an internal drag of text; a read-only editor ignores the paste; a second notice gets its full 6 s and the status returns.
// Never a data: URL in the document. Prepare a disposable task first:
//   .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/notes_paste_images_check.rb   (prints PROJECT, TASK, TOKEN;
//   remove it afterwards with OBT_CLEANUP=<project id>). This check REWRITES that task's note.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename` (set PASSWORD_FILE, TASK, TOKEN). It opens and closes
// its own browser contexts and returns a JSON report whose `failures` array must be empty. REPRO=true only records (pre-fix run).
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local admin password file
  const TASK = null;                        // e.g. '/modules/<disposable task id>/protocols'
  const TOKEN = null;                       // the task image token printed by the fixture
  const REPRO = false;                      // true: observe only (no assertions)
  if (!PASSWORD_FILE || !TASK || !TOKEN) return { failures: ['PASSWORD_FILE / TASK / TOKEN not set'] };
  const REFUSED = /^Nothing was inserted: images and files cannot be added this way/;
  const UNSUPPORTED = /^Only PNG, JPEG or WebP images can be pasted or dropped into Notes; nothing was inserted/;
  const OFFLINE = /^Images can be added only while Notes is connected; nothing was inserted/;
  const LEFT_OUT = /^Images or files were left out/;
  const MARKED = /^Some images were not pasted: they are marked \[Image not pasted\]/;
  const MARKER = '[Image not pasted]';
  const PNG_B64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
  const DATA_IMG = `<img src="data:image/png;base64,${PNG_B64}" alt="gel">`;
  const START = '<p>Synthetic gel notes.</p>';
  const failures = []; const report = {};
  const fail = (m) => { if (!REPRO) failures.push(m); };
  const browser = page.context().browser();
  const ctx = await browser.newContext({ viewport: { width: 1366, height: 900 } });
  ctx.setDefaultTimeout(120000);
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
    const open = async (pg) => {
      await pg.goto(BASE + TASK + (TASK.includes('?') ? '&' : '?') + 'obt_debug=1', { waitUntil: 'load' });
      await pg.waitForFunction(() => window.__obt?.editor?.isEditable, null, { timeout: 60000 });
    };
    await open(p);
    await p.evaluate((html) => window.__obt.editor.commands.setContent(html, true), START);
    const settled = (pg = p) => pg.waitForFunction(() => /^(Saved|Synced)$/.test(document.querySelector('#obt-status')?.textContent || ''), null, { timeout: 60000 }).then(() => true, () => false);
    if (!(await settled())) fail('start: not Saved');
    const selectGel = () => p.evaluate(() => {
      const e = window.__obt.editor; let at = null;
      e.state.doc.descendants((n, pos) => { if (at === null && n.isText && n.text.includes('gel')) at = pos + n.text.indexOf('gel'); });
      e.commands.setTextSelection({ from: at, to: at + 3 }); e.commands.focus();
    });
    const state = () => p.evaluate(() => {
      const e = window.__obt.editor, json = JSON.stringify(e.getJSON());
      return { json, images: (json.match(/"type":"image"/g) || []).length, dataUrl: /data:/i.test(json), text: e.getText(),
               sel: [e.state.selection.from, e.state.selection.to], selText: e.state.doc.textBetween(e.state.selection.from, e.state.selection.to) };
    });
    const watch = () => p.evaluate(() => { window.__seen = []; const s = document.querySelector('#obt-status');
      window.__mo?.disconnect(); window.__mo = new MutationObserver(() => window.__seen.push(s.textContent)); window.__mo.observe(s, { childList: true, characterData: true, subtree: true }); });
    const seen = () => p.evaluate(() => window.__seen.slice());
    // a synthetic paste / drop on the editor: spec = { files: [{name,type,svg?}], data: {mime: string}, compose, outside }
    const fire = (kind, spec) => p.evaluate(({ kind, spec, png }) => {
      const view = window.__obt.editor.view, pm = view.dom;
      const bytes = Uint8Array.from(atob(png), (c) => c.charCodeAt(0));
      const dt = new DataTransfer();
      for (const f of spec.files || []) dt.items.add(new File([f.svg ? f.svg : bytes], f.name, { type: f.type }));
      for (const [t, v] of Object.entries(spec.data || {})) dt.setData(t, v);
      const out = {};
      if (spec.compose) { pm.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true, data: '' })); out.composing = view.composing; }
      let res;
      if (kind === 'paste') res = pm.dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
      else {
        const r = pm.querySelector('p').getBoundingClientRect();
        const [x, y] = spec.outside ? [-500, -500] : [r.left + 20, r.top + r.height / 2];
        out.posAtCoords = view.posAtCoords({ left: x, top: y });
        const o = { dataTransfer: dt, clientX: x, clientY: y, bubbles: true, cancelable: true };
        pm.dispatchEvent(new DragEvent('dragover', o));
        res = pm.dispatchEvent(new DragEvent('drop', o));
      }
      if (spec.compose) pm.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true, data: '' }));
      out.defaultPrevented = !res;
      return out;
    }, { kind, spec, png: PNG_B64 });

    // ---- refusals: document, selection and saved note unchanged ----
    const REFUSALS = [
      ['svg file paste', 'paste', { files: [{ name: 'figure.svg', type: 'image/svg+xml', svg: '<svg xmlns="http://www.w3.org/2000/svg"/>' }] }, UNSUPPORTED],
      ['composition paste: html-only data: image', 'paste', { compose: true, data: { 'text/html': DATA_IMG } }],
      ['composition paste: labelled svg', 'paste', { compose: true, data: { 'text/html': '<svg><text>Scale</text></svg>' } }],
      ['drop without position: png file', 'drop', { outside: true, files: [{ name: 'gel-scan.png', type: 'image/png' }] }],
      ['drop without position: labelled svg', 'drop', { outside: true, data: { 'text/html': '<svg><text>Scale</text></svg>' } }],
      ['drop without position: data: image + hidden text', 'drop', { outside: true, data: { 'text/html': `${DATA_IMG}<span hidden>Figure 1</span>` } }],
      ['composition paste: text + data: image', 'paste', { compose: true, data: { 'text/html': `<p>Lane ${DATA_IMG} notes</p>`, 'text/plain': 'Lane  notes' } }],
    ];
    report.refusals = {};
    for (const [label, kind, spec, notice = REFUSED] of REFUSALS) {
      await selectGel();
      const before = await state();
      await watch();
      const ev = await fire(kind, spec);
      await p.waitForTimeout(300);
      const after = await state(); const s = await seen();
      report.refusals[label] = { ev, seen: s, changed: after.json !== before.json, sel: after.selText };
      if (after.json !== before.json) fail(`${label}: document changed`);
      if (after.selText !== 'gel') fail(`${label}: selection not kept (${JSON.stringify(after.selText)})`);
      if (!s.some((t) => notice.test(t))) fail(`${label}: no refusal notice (${JSON.stringify(s)})`);
      if (!ev.defaultPrevented) fail(`${label}: event not cancelled`);
      if (spec.compose && !ev.composing) fail(`${label}: the composition path was not exercised`);
      if (spec.outside && ev.posAtCoords) fail(`${label}: the drop position resolved (unresolved path not exercised)`);
    }
    // the saved note (server-rendered fallback on a fresh page that never syncs) is still the original
    {
      const p2 = await ctx.newPage();
      try {
        await p2.route(/\/obt\/tasks\/\d+\/notes\/ticket/, (r) => r.abort());
        await p2.goto(BASE + TASK, { waitUntil: 'load' });
        const fb = await p2.evaluate(() => ({ text: document.querySelector('#obt-fallback')?.innerText.trim(), imgs: document.querySelectorAll('#obt-fallback img, #obt-fallback .obt-img--missing').length }));
        report.savedAfterRefusals = fb;
        if (fb.text !== 'Synthetic gel notes.' || fb.imgs) fail(`saved note changed after refusals: ${JSON.stringify(fb)}`);
      } finally { await p2.close(); }
    }
    // a second notice gets its full 6 s; afterwards the status returns
    {
      await watch();
      const svgFile = { files: [{ name: 'figure.svg', type: 'image/svg+xml', svg: '<svg xmlns="http://www.w3.org/2000/svg"/>' }] };
      await fire('paste', svgFile);
      await p.waitForTimeout(4000);
      await fire('paste', svgFile);
      await p.waitForTimeout(4000);
      const mid = await p.evaluate(() => document.querySelector('#obt-status').textContent);
      await p.waitForTimeout(2500);
      const end = await p.evaluate(() => document.querySelector('#obt-status').textContent);
      report.timer = { mid, end };
      if (!UNSUPPORTED.test(mid)) fail(`timer: the second notice was cleared early (${mid})`);
      if (!/^(Saved|Synced)$/.test(end)) fail(`timer: status not restored (${end})`);
    }
    // read-only editor: the paste is ignored (no notice, no change)
    {
      await p.evaluate(() => window.__obt.editor.setEditable(false));
      const before = await state(); await watch();
      const ev = await fire('paste', { files: [{ name: 'image.png', type: 'image/png' }] });
      await p.waitForTimeout(300);
      const after = await state(); const s = await seen();
      report.readOnly = { ev, seen: s };
      if (after.json !== before.json || s.some((t) => REFUSED.test(t) || OFFLINE.test(t) || UNSUPPORTED.test(t))) fail(`read-only: reacted (${JSON.stringify(s)})`);
      await p.evaluate(() => window.__obt.editor.setEditable(true));
    }
    // offline: refused locally, nothing changes; back online it settles
    {
      await ctx.setOffline(true);
      await p.waitForTimeout(1500);
      await selectGel();
      const before = await state(); await watch();
      await fire('paste', { files: [{ name: 'image.png', type: 'image/png' }] });
      await p.waitForTimeout(300);
      const after = await state(); const s = await seen();
      await ctx.setOffline(false);
      const back = await settled();
      report.offline = { seen: s, changed: after.json !== before.json, back };
      if (after.json !== before.json) fail('offline: document changed');
      if (!s.some((t) => OFFLINE.test(t))) fail(`offline: no notice (${JSON.stringify(s)})`);
      if (!back) fail('offline: did not settle after reconnecting');
    }

    // ---- partial inserts: the rest goes in; data: / inline-svg images become the text marker, files are left out ----
    const SVG_RECT = '<svg xmlns="http://www.w3.org/2000/svg" width="8" height="8"><rect width="8" height="8"/></svg>';
    const PARTIAL = [
      ['html-only data: image paste', { data: { 'text/html': `<meta charset="utf-8">${DATA_IMG}` } }, null, 0, 0, MARKED, 1],
      ['html-only inline svg paste', { data: { 'text/html': SVG_RECT } }, null, 0, 0, MARKED, 1],
      ['html-only labelled svg paste', { data: { 'text/html': '<svg xmlns="http://www.w3.org/2000/svg"><text x="0" y="10">Scale</text></svg>' } }, null, 0, 0, MARKED, 1],
      ['html-only data: image drop', { drop: true, data: { 'text/html': DATA_IMG } }, null, 0, 0, MARKED, 1],
      ['data: src with a newline inside the scheme (browsers strip it)', { data: { 'text/html': `<p>Nl <img src="da&#10;ta:image/png;base64,${PNG_B64}"> end</p>` } }, /Nl/, 0, 0, MARKED, 1],
      ['task image token WITH a data: src (token kept, src dropped, no marker)', { data: { 'text/html': `<p>Tok <img data-mce-token="${TOKEN}" src="data:image/png;base64,${PNG_B64}"> end</p>` } }, /Tok/, 1, 0, null, 0],
      ['task image token + data: image (token kept)', { data: { 'text/html': `<p><img data-mce-token="${TOKEN}" alt="qa token">${DATA_IMG}</p>` } }, null, 1, 0, MARKED, 1],
      ['text + data: image', { data: { 'text/html': `<p>Lane notes ${DATA_IMG} after</p>`, 'text/plain': 'Lane notes  after' } }, /Lane notes/, 0, 0, MARKED, 1],
      ['malformed token + data: image + text', { data: { 'text/html': `<p>Ladder <img data-mce-token="bad!" src="data:image/png;base64,${PNG_B64}"> marker</p>` } }, /Ladder/, 0, 0, MARKED, 1],
      ['caption + png file', { files: [{ name: 'image.png', type: 'image/png' }], data: { 'text/plain': 'Figure 1 caption' } }, /Figure 1 caption/],
      ['html caption + png file', { files: [{ name: 'image.png', type: 'image/png' }], data: { 'text/html': '<p>Figure 2 caption</p>', 'text/plain': 'Figure 2 caption' } }, /Figure 2 caption/],
      ['text + pdf file', { files: [{ name: 'report.pdf', type: 'application/pdf' }], data: { 'text/html': '<p>Run notes</p>', 'text/plain': 'Run notes' } }, /Run notes/],
      ['empty table + data: image (no files)', { data: { 'text/html': `<table><tr><td><p><br></p></td><td><p><br></p></td></tr></table>${DATA_IMG}` } }, null, 0, 1, MARKED, 1],
      ['url image + data: image (no files)', { data: { 'text/html': `<p><img src="${BASE}/obt-qa-missing.png" alt="url figure">${DATA_IMG}</p>` } }, null, 1, 0, MARKED, 1],
      ['task image token + png file', { files: [{ name: 'image.png', type: 'image/png' }], data: { 'text/html': `<p><img data-mce-token="${TOKEN}" alt="qa token"></p>` } }, null, 1],
    ];
    report.partial = {};
    const markers = (t) => t.split(MARKER).length - 1;
    for (const [label, spec, expectText, addedImages = 0, addedTables = 0, notice = LEFT_OUT, addedMarkers = 0] of PARTIAL) {
      if (!(await settled())) fail(`${label}: earlier notice / save did not settle`);   // no earlier notice still showing
      // (a drop lands at the start of the first paragraph: give it plain text, so it never splits an earlier marker)
      if (spec.drop) { await p.evaluate(() => window.__obt.editor.commands.insertContentAt(0, '<p>Drop target line</p>')); await settled(); }
      await p.evaluate(() => window.__obt.editor.commands.focus('end'));
      const before = await state(); await watch();
      await fire(spec.drop ? 'drop' : 'paste', spec);
      await p.waitForTimeout(300);
      const after = await state(); const s = await seen();
      report.partial[label] = { seen: s, images: after.images, dataUrl: after.dataUrl, markers: markers(after.text) - markers(before.text) };
      if (markers(after.text) !== markers(before.text) + addedMarkers) fail(`${label}: markers ${markers(before.text)} -> ${markers(after.text)} (expected +${addedMarkers})`);
      if (expectText && !expectText.test(after.text)) fail(`${label}: text not inserted`);
      if (after.images !== before.images + addedImages || after.dataUrl) fail(`${label}: images ${before.images} -> ${after.images} (expected +${addedImages}), data: ${after.dataUrl}`);
      if (notice && !s.some((t) => notice.test(t))) fail(`${label}: notice ${notice} not shown (${JSON.stringify(s)})`);
      if (!notice && s.some((t) => MARKED.test(t) || LEFT_OUT.test(t) || REFUSED.test(t))) fail(`${label}: unexpected notice (${JSON.stringify(s)})`);
      const tables = (j) => (j.match(/"type":"table"/g) || []).length;
      if (tables(after.json) !== tables(before.json) + addedTables) fail(`${label}: tables ${tables(before.json)} -> ${tables(after.json)} (expected +${addedTables})`);
    }
    // ---- a paste ProseMirror takes as PLAIN TEXT (into a code block): no marker, but the notice says images were left out ----
    {
      await p.evaluate(() => window.__obt.editor.commands.setContent('<pre><code>code line</code></pre>', true));
      await settled();
      await p.evaluate(() => { const e = window.__obt.editor; /* inside "code line": a trailing empty paragraph follows the block */ e.commands.setTextSelection(3); e.commands.focus(); });
      const before = await state(); await watch();
      await fire('paste', { data: { 'text/html': `<p>Gel ${DATA_IMG} lane</p>`, 'text/plain': 'Gel  lane' } });
      await p.waitForTimeout(300);
      const after = await state(); const s = await seen();
      report.plainTextPaste = { text: after.text, seen: s };
      if (!/Gel\s+lane/.test(after.text) || after.text.includes(MARKER) || after.dataUrl) fail(`plain-text paste: ${JSON.stringify(after.text)}`);
      if (!s.some((t) => LEFT_OUT.test(t))) fail(`plain-text paste: no "left out" notice (${JSON.stringify(s)})`);
      if (before.json === after.json) fail('plain-text paste: nothing inserted');
    }
    // ---- unchanged behaviour: no notice ----
    const NORMAL = [
      ['spreadsheet range (table + png rendering)', { files: [{ name: 'image.png', type: 'image/png' }], data: { 'text/html': '<table><tr><td>A1 cell</td><td>B1 cell</td></tr></table>', 'text/plain': 'A1 cell\tB1 cell' } },
        (b, a) => /"type":"table"/.test(a.json) && /A1 cell/.test(a.text) && a.images === b.images],
      ['empty spreadsheet range (empty table + tabs + png rendering)', { files: [{ name: 'image.png', type: 'image/png' }], data: { 'text/html': '<table><tr><td><p><br></p></td><td><p><br></p></td></tr></table>', 'text/plain': '\t\n' } },
        (b, a) => (a.json.match(/"type":"table"/g) || []).length === (b.json.match(/"type":"table"/g) || []).length + 1],
      ['task image token (as copied from the editor)', { data: { 'text/html': `<p><img data-mce-token="${TOKEN}" alt="qa paste"></p>` } },
        (b, a) => a.images === b.images + 1 && a.json.includes(`"token":"${TOKEN}"`)],
    ];
    // a composition paste of plain text (no image): left to the browser as before, no notice
    {
      if (!(await settled())) fail('composition text: earlier notice / save did not settle');
      await watch();
      const ev = await fire('paste', { compose: true, data: { 'text/plain': 'typed via IME' } });
      await p.waitForTimeout(300);
      const s = await seen();
      report.compositionText = { ev, seen: s };
      if (ev.defaultPrevented || s.some((t) => REFUSED.test(t) || LEFT_OUT.test(t))) fail(`composition text paste: refused (${JSON.stringify(s)})`);
    }
    report.normal = {};
    for (const [label, spec, ok] of NORMAL) {
      if (!(await settled())) fail(`${label}: earlier notice / save did not settle`);   // no earlier notice still showing
      await p.evaluate(() => window.__obt.editor.commands.focus('end'));
      const before = await state(); await watch();
      await fire('paste', spec);
      await p.waitForTimeout(300);
      const after = await state(); const s = await seen();
      report.normal[label] = { seen: s, images: after.images };
      if (!ok(before, after)) fail(`${label}: not inserted as before`);
      if (s.some((t) => REFUSED.test(t) || LEFT_OUT.test(t))) fail(`${label}: unexpected notice (${JSON.stringify(s)})`);
    }
    // internal drag of text (real mouse drag): moved, no notice
    {
      await p.evaluate(() => { const e = window.__obt.editor; e.commands.setContent('<p>Alpha drag word</p><p>Target line</p>', true); });
      await settled();
      await p.evaluate(() => { const e = window.__obt.editor; let at = null;
        e.state.doc.descendants((n, pos) => { if (at === null && n.isText && n.text.includes('drag')) at = pos + n.text.indexOf('drag'); });
        e.commands.setTextSelection({ from: at, to: at + 4 }); e.commands.focus(); });
      const box = await p.evaluate(() => { const v = window.__obt.editor.view, { from, to } = v.state.selection;
        const a = v.coordsAtPos(from), b = v.coordsAtPos(to), t = v.dom.querySelectorAll('p')[1].getBoundingClientRect();
        return { x: (a.left + b.left) / 2, y: (a.top + a.bottom) / 2, tx: t.right - 2, ty: t.top + t.height / 2 }; });
      await settled(); await watch();
      await p.mouse.move(box.x, box.y); await p.mouse.down();
      await p.mouse.move(box.x + 10, box.y + 5, { steps: 3 }); await p.mouse.move(box.tx, box.ty, { steps: 8 }); await p.mouse.up();
      await p.waitForTimeout(500);
      const a = await state(); const s = await seen();
      report.internalDrag = { text: a.text, seen: s };
      if (!/Alpha\s+word/.test(a.text) || !/Target line\s*drag|Target linedrag/.test(a.text.replace(/\n/g, ' '))) fail(`internal drag: text not moved (${JSON.stringify(a.text)})`);
      if (s.some((t) => REFUSED.test(t) || LEFT_OUT.test(t))) fail(`internal drag: unexpected notice (${JSON.stringify(s)})`);
    }
    if (!(await settled())) fail('end: not Saved');
    const fin = await state();
    report.final = { status: await p.evaluate(() => document.querySelector('#obt-status').textContent), dataUrl: fin.dataUrl };
    if (fin.dataUrl) fail('final document holds a data: URL');
  } catch (e) { failures.push(`error: ${e.message.split('\n')[0]}`); } finally { await ctx.close(); }
  return { failures, report };
}
