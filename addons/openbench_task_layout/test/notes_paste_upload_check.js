// SPDX-License-Identifier: MPL-2.0
// Notes: an image pasted / dropped ON ITS OWN is uploaded as a task image and inserted (lib/openbench_task_layout/note_images.rb,
// vendor/build-tiptap/upload.js). Two editors (A, B: two browser contexts of the same account) on one disposable task; synthetic
// clipboard / drag events on A's editor. Checked: the image appears in A and B and resolves; it goes right AFTER a selected word (kept);
// collaborators' edits around the spot during a delayed upload; a deleted anchor paragraph; a failed (422) and an aborted upload change
// nothing; one image at a time; GIF / PDF / 11 MB / two files refused without a request; an empty file type is left to the server; a
// second paste during an upload is refused; leaving the page during an upload inserts nothing; a filtered insertion and composition at
// completion insert nothing; one undo removes the image and keeps text typed just before; the versions dialog lists a removed image.
// Prepare a disposable task first (prints PROJECT, TASK, TOKEN):
//   .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/notes_paste_images_check.rb
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename` (set PASSWORD_FILE and TASK). It opens and closes its
// own browser contexts and returns { failures, report }; `failures` must be empty. It REWRITES that task's note. Remove the task after
// with OBT_CLEANUP=<project id> (same runner command).
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local admin password file
  const TASK = null;                        // e.g. '/modules/<disposable task id>/protocols'
  if (!PASSWORD_FILE || !TASK) return { failures: ['PASSWORD_FILE / TASK not set'] };
  const UPLOAD = /\/obt\/tasks\/\d+\/notes\/images$/;
  const failures = []; const report = {};
  const fail = (m) => failures.push(m);
  const browser = page.context().browser();
  const contexts = [];
  const login = async () => {
    const ctx = await browser.newContext({ viewport: { width: 1366, height: 900 } }); contexts.push(ctx);
    ctx.setDefaultTimeout(120000);
    await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: PASSWORD_FILE, contentType: 'text/plain' }));
    const p = await ctx.newPage();
    await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
    await p.evaluate(async (email) => { document.querySelector('#user_email').value = email;
      document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim(); }, EMAIL);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    await p.goto(BASE + TASK + '?obt_debug=1', { waitUntil: 'load' });
    await p.waitForFunction(() => window.__obt?.editor?.isEditable, null, { timeout: 60000 });
    return { ctx, p };
  };
  try {
    const A = await login(); const B = await login();
    const a = A.p, b = B.p;
    let requests = 0, delayMs = 0, mode = 'pass';
    await A.ctx.route(UPLOAD, async (r) => {
      requests += 1;
      if (delayMs) await new Promise((res) => setTimeout(res, delayMs));
      if (mode === 'fail') return r.fulfill({ status: 422, contentType: 'application/json', body: '{"error":"Synthetic refusal"}' });
      if (mode === 'abort') return r.abort();
      return r.continue();
    });
    const settled = (pg) => pg.waitForFunction(() => /^(Saved|Synced)$/.test(document.querySelector('#obt-status')?.textContent || ''), null, { timeout: 60000 }).then(() => true, () => false);
    const setNote = async (html) => { await a.evaluate((h) => window.__obt.editor.commands.setContent(h, true), html); await settled(a); await b.waitForTimeout(800); };
    const doc = (pg) => pg.evaluate(() => { const e = window.__obt.editor; const toks = [];
      e.state.doc.descendants((n) => { if (n.type.name === 'image' && n.attrs.token) toks.push(n.attrs.token); });   // task images only
      return { text: e.getText(), toks, json: JSON.stringify(e.getJSON()) }; });
    const watch = () => a.evaluate(() => { window.__seen = []; const s = document.querySelector('#obt-status');
      window.__mo?.disconnect(); window.__mo = new MutationObserver(() => window.__seen.push(s.textContent)); window.__mo.observe(s, { childList: true, characterData: true, subtree: true }); });
    const seen = () => a.evaluate(() => window.__seen.slice());
    // caret right after `word` (or select it)
    const at = (word, select = false) => a.evaluate(({ word, select }) => { const e = window.__obt.editor; let pos = null;
      e.state.doc.descendants((n, p) => { if (pos === null && n.isText && n.text.includes(word)) pos = p + n.text.indexOf(word); });
      e.commands.setTextSelection(select ? { from: pos, to: pos + word.length } : pos + word.length); e.commands.focus(); }, { word, select });
    // a synthetic paste / drop of generated files: [{ kind: 'png'|'gif'|'pdf'|'big', name, type }]
    const fire = (kind, files, extra = {}) => a.evaluate(async ({ kind, files, extra }) => {
      const mk = async (f) => {
        if (f.kind === 'pdf') return new File(['%PDF-1.4 synthetic'], f.name, { type: f.type });
        if (f.kind === 'big') return new File([new Uint8Array(11 * 1024 * 1024)], f.name, { type: f.type });
        const c = new OffscreenCanvas(40, 30); const g = c.getContext('2d'); g.fillStyle = '#2a7'; g.fillRect(0, 0, 40, 30); g.fillStyle = '#fff'; g.fillRect(5, 5, 10, 10);
        return new File([await c.convertToBlob({ type: 'image/png' })], f.name, { type: f.type });
      };
      const dt = new DataTransfer();
      for (const f of files) dt.items.add(await mk(f));
      for (const [t, v] of Object.entries(extra.data || {})) dt.setData(t, v);
      const view = window.__obt.editor.view, pm = view.dom;
      if (kind === 'paste') return !pm.dispatchEvent(new ClipboardEvent('paste', { clipboardData: dt, bubbles: true, cancelable: true }));
      const r = [...pm.querySelectorAll('p')].find((x) => x.textContent.includes(extra.dropOn)).getBoundingClientRect();
      const o = { dataTransfer: dt, clientX: r.left + 3, clientY: r.top + r.height / 2, bubbles: true, cancelable: true };
      pm.dispatchEvent(new DragEvent('dragover', o));
      return !pm.dispatchEvent(new DragEvent('drop', o));
    }, { kind, files, extra });
    const PNG = [{ kind: 'png', name: 'screenshot.png', type: 'image/png' }];
    const waitImages = (pg, n) => pg.waitForFunction((n) => { let k = 0; window.__obt.editor.state.doc.descendants((x) => { if (x.type.name === 'image') k += 1; }); return k === n; }, n, { timeout: 30000 }).then(() => true, () => false);
    const resolved = (pg) => pg.evaluate(() => [...document.querySelectorAll('#obt-editor img')].map((i) => i.naturalWidth > 0));

    // 1. paste on its own -> image in A and B, resolves, saved
    await setNote('<p>Synthetic gel notes.</p>');
    await at('gel'); await watch();
    await fire('paste', PNG);
    const in1 = (await waitImages(a, 1)) && (await waitImages(b, 1));
    await settled(a); await a.waitForTimeout(1000);
    const d1 = await doc(a);
    report.paste = { text: d1.text, toks: d1.toks, seen: await seen(), resolvedA: await resolved(a), resolvedB: await resolved(b) };
    if (!in1) fail('paste: image not in both editors');
    if (!/^Synthetic gel\s*notes\.$/.test(d1.text.replace('￼', ''))) fail(`paste: text changed (${JSON.stringify(d1.text)})`);
    if (!d1.json.match(/"text":"Synthetic gel"\},\{"type":"image"/)) fail(`paste: image not right after "gel" (${d1.json})`);
    if (!(report.paste.resolvedA[0] && report.paste.resolvedB[0])) fail('paste: image did not load in both editors');
    report.firstToken = d1.toks[0];

    // 2. a selected word is kept, the image goes right after it
    await setNote('<p>Lane one gel two.</p>');
    await at('one', true);
    await fire('paste', PNG); await waitImages(a, 1);
    const d2 = await doc(a);
    if (!/"text":"Lane one"\},\{"type":"image"/.test(d2.json)) fail(`selection: not kept / image not after it (${d2.json})`);

    // 3. collaborators edit around the spot while the upload is delayed
    await setNote('<p>Alpha marker omega.</p><p>Second line.</p>');
    await at('marker'); delayMs = 2500;
    await fire('paste', PNG);
    await b.evaluate(() => { const e = window.__obt.editor; e.commands.insertContentAt(1, 'Before '); e.commands.insertContentAt(e.state.doc.content.size - 1, ' tail'); });
    await waitImages(a, 1); delayMs = 0; await settled(a); await b.waitForTimeout(1000);
    const d3 = await doc(b);
    report.concurrent = d3.text;
    if (!/"text":"Before Alpha marker"\},\{"type":"image"/.test(d3.json)) fail(`concurrent: image not right after "marker" in B (${d3.json})`);

    // 4. the anchor paragraph is deleted entirely while the upload is delayed
    await setNote('<p>Keep first.</p><p>Doomed anchor line.</p><p>Keep last.</p>');
    await at('anchor'); delayMs = 2500; await watch();
    await fire('paste', PNG);
    await b.evaluate(() => { const e = window.__obt.editor; let from = null, to = null;
      e.state.doc.forEach((n, off) => { if (n.textContent.includes('Doomed')) { from = off; to = off + n.nodeSize; } });
      e.chain().deleteRange({ from, to }).run(); });
    await a.waitForTimeout(4000); delayMs = 0;
    const d4 = await doc(a); const s4 = await seen();
    report.deletedAnchor = { text: d4.text, toks: d4.toks.length, seen: s4 };
    const gone = s4.some((t) => /no longer exists/.test(t));
    if (!(gone ? d4.toks.length === 0 : d4.toks.length === 1)) fail(`deleted anchor: inconsistent outcome (${JSON.stringify(report.deletedAnchor)})`);
    if (/Doomed/.test(d4.text) || !/Keep first/.test(d4.text) || !/Keep last/.test(d4.text)) fail(`deleted anchor: text wrong (${d4.text})`);

    // 5. a refused (422) and an aborted upload change nothing
    for (const m of ['fail', 'abort']) {
      await setNote('<p>Synthetic gel notes.</p>');
      await at('gel'); mode = m; await watch();
      const before = await doc(a);
      await fire('paste', PNG); await a.waitForTimeout(1500); mode = 'pass';
      const after = await doc(a); const s = await seen();
      report[`upload_${m}`] = s;
      if (after.json !== before.json) fail(`${m}: document changed`);
      if (!s.some((t) => /^The image could not be added \(.+\)\. The note was not changed\.$/.test(t))) fail(`${m}: no notice (${JSON.stringify(s)})`);
    }

    // 6. refused without a request: GIF (by type), PDF, 11 MB, two files
    await setNote('<p>Synthetic gel notes.</p>');
    for (const [label, files, re] of [['gif', [{ kind: 'gif', name: 'plot.gif', type: 'image/gif' }], /^Only PNG, JPEG or WebP/],
      ['pdf', [{ kind: 'pdf', name: 'r.pdf', type: 'application/pdf' }], /^Only PNG, JPEG or WebP/],
      ['11 MB', [{ kind: 'big', name: 'big.png', type: 'image/png' }], /over 10 MB/],
      ['two files', [...PNG, ...PNG], /^Paste or drop one image at a time/]]) {
      const r0 = requests; await watch(); const before = await doc(a);
      const prevented = await fire('paste', files); await a.waitForTimeout(400);
      const s = await seen();
      if (requests !== r0) fail(`${label}: a request was made`);
      if ((await doc(a)).json !== before.json) fail(`${label}: document changed`);
      if (!prevented || !s.some((t) => re.test(t))) fail(`${label}: not refused with its notice (${JSON.stringify(s)})`);
    }

    // 6b. explicit plain-text paste (Shift held) of a PNG + HTML image + no text: no upload, no task image (with no text/plain flavour
    //     ProseMirror falls back to the HTML: its URL image is today's behaviour, unrelated to uploads)
    {
      const r0 = requests; const before = await doc(a); await watch();
      await a.keyboard.down('Shift');
      await fire('paste', PNG, { data: { 'text/html': '<img src="https://example.invalid/x.png">' } });
      await a.keyboard.up('Shift'); await a.waitForTimeout(800);
      const after = await doc(a);
      report.shiftPaste = { seen: await seen(), requests: requests - r0 };
      if (requests !== r0 || after.toks.length !== before.toks.length) fail(`plain-text paste: uploaded / inserted an image (${JSON.stringify(report.shiftPaste)})`);
    }

    // 6c. plain-text mode without usable text: refused, nothing inserted, no request (Shift + token image / data: image; a code block +
    //     screenshot)
    for (const [label, files, data, setup] of [
      ['shift + token image only', [], { 'text/html': `<img data-mce-token="${report.firstToken}">` }, 'shift'],
      ['shift + data: image only', [], { 'text/html': '<img src="data:image/png;base64,iVBORw0KGgo=">' }, 'shift'],
      ['code block + screenshot', PNG, {}, 'code']]) {
      if (setup === 'code') { await setNote('<pre><code>code line</code></pre>'); await a.evaluate(() => { const e = window.__obt.editor; /* inside "code line": a trailing empty paragraph follows the block */ e.commands.setTextSelection(3); e.commands.focus(); }); }
      const r0 = requests; const before = await doc(a); await watch();
      if (setup === 'shift') await a.keyboard.down('Shift');
      await fire('paste', files, { data });
      if (setup === 'shift') await a.keyboard.up('Shift');
      await a.waitForTimeout(600);
      const after = await doc(a); const s = await seen();
      if (requests !== r0 || after.json !== before.json || !s.some((t) => /^Nothing was inserted/.test(t))) fail(`${label}: ${JSON.stringify({ requests: requests - r0, changed: after.json !== before.json, s })}`);
    }
    // 6c'. whitespace-only paste into the code block is text (indentation kept); Shift-paste of formatted text (both flavours, no images)
    //      inserts the text without a notice
    {
      await settled(a);   // the previous refusal notice has expired
      const before = await doc(a); await watch();
      await fire('paste', [], { data: { 'text/plain': '  \t' } });
      await a.waitForTimeout(500);
      const after = await doc(a); const s = await seen();
      if (!after.text.includes('  \t') || s.some((t) => /^Nothing was inserted|left out/.test(t))) fail(`whitespace paste in code block: ${JSON.stringify({ text: after.text, s })}`);
      if (after.json === before.json) fail('whitespace paste in code block: nothing inserted');
    }
    // 6d. a drop inside a code block: refused before any request
    {
      const r0 = requests; const before = await doc(a); await watch();
      await a.evaluate(async () => {
        const c = new OffscreenCanvas(8, 8); c.getContext('2d').fillRect(0, 0, 8, 8); const f = new File([await c.convertToBlob({ type: 'image/png' })], 'x.png', { type: 'image/png' });
        const dt = new DataTransfer(); dt.items.add(f);
        const pm = window.__obt.editor.view.dom, r = pm.querySelector('pre').getBoundingClientRect();
        const o = { dataTransfer: dt, clientX: r.left + 12, clientY: r.top + r.height / 2, bubbles: true, cancelable: true };
        pm.dispatchEvent(new DragEvent('dragover', o)); pm.dispatchEvent(new DragEvent('drop', o));
      });
      await a.waitForTimeout(600);
      const s = await seen();
      if (requests !== r0 || (await doc(a)).json !== before.json || !s.some((t) => /cannot be placed there/.test(t))) fail(`code block drop: ${JSON.stringify({ requests: requests - r0, s })}`);
    }
    await setNote('<p>Synthetic gel notes.</p>');

    {
      await settled(a); await at('gel'); await watch();
      await a.keyboard.down('Shift');
      await fire('paste', [], { data: { 'text/html': '<p><strong>Bold</strong> words</p>', 'text/plain': 'Bold words' } });
      await a.keyboard.up('Shift'); await a.waitForTimeout(500);
      const t = (await doc(a)).text; const s = await seen();
      if (!t.includes('Bold words') || s.some((x) => /^Nothing was inserted|left out/.test(x))) fail(`shift-paste formatted text: ${JSON.stringify({ t, s })}`);
      await setNote('<p>Synthetic gel notes.</p>');
    }

    // 6e. Shift+Insert is an ordinary paste (uploads); an invalid token next to a file does not count as content (uploads)
    await at('gel');
    await a.keyboard.down('Shift'); await a.keyboard.press('Insert');
    await fire('paste', PNG);
    await a.keyboard.up('Shift');
    if (!(await waitImages(a, 1))) fail('shift+insert: not uploaded as an ordinary paste');
    await setNote('<p>Synthetic gel notes.</p>');
    await at('gel');
    await fire('paste', PNG, { data: { 'text/html': '<img src="https://example.test/image.png" data-mce-token="bad!">' } });
    if (!(await waitImages(a, 1)) || (await doc(a)).toks.length !== 1) fail('invalid token + file: not exactly one uploaded image');
    await setNote('<p>Synthetic gel notes.</p>');

    // 7. empty declared type: decided by the server (content is PNG)
    await at('gel');
    await fire('paste', [{ kind: 'png', name: 'clip', type: '' }]);
    if (!(await waitImages(a, 1))) fail('empty type: not uploaded / inserted');
    await setNote('<p>Drop here please.</p>');
    await fire('drop', [{ kind: 'png', name: 'clip.bin', type: 'application/octet-stream' }], { dropOn: 'Drop here' });
    if (!(await waitImages(a, 1))) fail('generic declared type (application/octet-stream) drop: not uploaded / inserted');

    // 8. drop at coordinates
    await setNote('<p>Drop here please.</p><p>Other line.</p>');
    await fire('drop', PNG, { dropOn: 'Drop here' });
    await waitImages(a, 1);
    const d8 = await doc(a);
    if (!/"type":"image"/.test(d8.json.split('Other line')[0])) fail(`drop: image not in the first paragraph (${d8.json})`);

    // 9. second paste during an upload is refused; 10. composition at completion inserts nothing
    await setNote('<p>Synthetic gel notes.</p>');
    await at('gel'); delayMs = 2000; await watch();
    await fire('paste', PNG); await a.waitForTimeout(200);
    await fire('paste', PNG);
    await a.evaluate(() => window.__obt.editor.view.dom.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true, data: '' })));
    await a.waitForTimeout(3000); delayMs = 0;
    await a.evaluate(() => window.__obt.editor.view.dom.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true, data: '' })));
    const s9 = await seen(); const d9 = await doc(a);
    report.secondAndCompose = s9;
    if (!s9.some((t) => /^Wait until the current image upload finishes/.test(t))) fail(`second paste: not refused (${JSON.stringify(s9)})`);
    if (d9.toks.length || !s9.some((t) => /composed there/.test(t))) fail(`composition at completion: inserted or no notice (${JSON.stringify(s9)})`);

    // 11. a filtered insertion: nothing inserted, notice
    await at('gel'); delayMs = 1500; await watch();
    await fire('paste', PNG);
    await a.evaluate(() => { const v = window.__obt.editor.view; window.__realDispatch = v.dispatch; v.dispatch = () => {}; });
    await a.waitForTimeout(2500); delayMs = 0;
    await a.evaluate(() => { window.__obt.editor.view.dispatch = window.__realDispatch; });
    const s11 = await seen(); const d11 = await doc(a);
    if (d11.toks.length || !s11.some((t) => /could not be placed there; nothing was inserted/.test(t))) fail(`filtered: ${JSON.stringify(s11)}`);

    // 12. undo: text typed just before the upload completes stays, one undo removes the image
    await setNote('<p>Synthetic gel notes.</p>');
    await settled(a);
    await at('notes.'); delayMs = 1500;
    await fire('paste', PNG);
    await a.waitForTimeout(700);
    await a.keyboard.type(' typed');
    await waitImages(a, 1); delayMs = 0; await a.waitForTimeout(300);
    await a.evaluate(() => window.__obt.editor.commands.undo());
    const d12 = await doc(a);
    report.undo = d12.text;
    if (d12.toks.length !== 0 || !/typed/.test(d12.text)) fail(`undo: ${JSON.stringify(d12)}`);

    // 13. leaving the page during an upload inserts nothing (B still sees no image)
    await setNote('<p>Synthetic gel notes.</p>');
    await at('gel'); delayMs = 2500;
    await fire('paste', PNG);
    await a.goto(BASE + '/dashboard', { waitUntil: 'load' });
    await b.waitForTimeout(4000); delayMs = 0;
    if ((await doc(b)).toks.length) fail('navigate away: image inserted');

    // 14. versions dialog lists an image the note no longer shows (the first pasted one was saved and later removed)
    await b.evaluate(() => document.querySelector('.obt-versions-button').click());
    await b.waitForSelector('.obt-versions__removed');
    await b.evaluate(() => { document.querySelector('.obt-versions__removed').open = true; });
    const listed = await b.waitForFunction(() => document.querySelectorAll('.obt-removed__item').length > 0, null, { timeout: 20000 }).then(() => true, () => false);
    report.removedListed = await b.evaluate(() => document.querySelectorAll('.obt-removed__item').length);
    if (!listed) fail('versions dialog: removed images not listed');
    report.removedLinks = await b.evaluate(async () => { const d = document.querySelector('.obt-removed__item'); d.open = true;
      await new Promise((r) => setTimeout(r, 300)); return { text: d.querySelector('.obt-removed__links')?.textContent || null, lazy: d.querySelector('img')?.loading }; });
    if (!report.removedLinks.text || report.removedLinks.lazy !== 'lazy') fail(`versions dialog: entry links / lazy thumbnail (${JSON.stringify(report.removedLinks)})`);
  } catch (e) { failures.push(`error: ${e.message.split('\n')[0]}`); } finally { for (const c of contexts) await c.close(); }
  return { failures, report };
}
