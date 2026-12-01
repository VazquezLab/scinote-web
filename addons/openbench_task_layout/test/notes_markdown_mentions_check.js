// SPDX-License-Identifier: MPL-2.0
// Notes Markdown export -> import -> export round trip (bugs-codex/notes-markdown-import-breaks-inventory-mentions.md): person and
// inventory mention tokens come back as VALID mention chips with the same targets (resolved through the task's mention resolve endpoint),
// never as strikethrough text or an "Unavailable reference" chip; a line starting with a chip and `: ...` is kept; images keep their
// task-image reference; tokens inside code stay literal text; the second export equals the first. Also imports the export a second time
// INTO the note (insert at the cursor): exactly one more valid chip of each kind. Finally large imports through the Import action
// (3000 and 40000 chip lines): conversion and insertion timed separately, chip counts, responsiveness. Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename` (own browser context; returns
// { failures: [] } on success). It CLEARS and writes the task's note: use a disposable synthetic task whose team has the person USER and a
// readable inventory row ITEM (base62 ids). Sign-in as in narrow_viewports_check.js (PASSWORD_FILE via route.fulfill).
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local admin password file
  const TASK = null;                        // e.g. '/modules/<disposable task id>/protocols'
  const LARGE = false;                     // true: also time 3000- and 40000-chip imports (leaves a large Yjs history: use a throwaway task)
  const USER = null, ITEM = null;           // base62 ids of a team member and a readable inventory row, e.g. '1', '2l2'
  if (!PASSWORD_FILE || !TASK || !USER || !ITEM) return { failures: ['PASSWORD_FILE / TASK / USER / ITEM not set'] };
  const failures = []; const fail = (m) => failures.push(m); const info = {};
  const ctx = await page.context().browser().newContext({ viewport: { width: 1366, height: 900 }, acceptDownloads: true });
  try {
    await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: PASSWORD_FILE, contentType: 'text/plain' }));
    const p = await ctx.newPage();
    const resolved = [];
    p.on('request', (r) => { if (r.method() === 'POST' && /resolve/.test(r.url()) && (r.postData() || '').includes('"tags"')) resolved.push(r.postData()); });
    await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
    await p.evaluate(async (email) => {
      document.querySelector('#user_email').value = email;
      document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim();
    }, EMAIL);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    if (p.url().includes('/users/sign_in')) return { failures: ['sign-in failed'] };
    await p.goto(BASE + TASK + (TASK.includes('?') ? '&' : '?') + 'obt_debug=1', { waitUntil: 'load' });
    await p.waitForSelector('[data-obt="import"]:not([disabled])', { timeout: 30000 });
    await p.waitForFunction(() => window.__obt?.editor?.isEditable, null, { timeout: 30000 });
    const T = (text, marks) => ({ type: 'text', text, ...(marks ? { marks: marks.map((type) => ({ type })) } : {}) });
    const M = (kind, id) => ({ type: 'mention', attrs: { kind, id } });
    const DOC = { type: 'doc', content: [
      { type: 'heading', attrs: { level: 2 }, content: [T('Round trip')] },
      { type: 'paragraph', content: [T('Person '), M('user', USER), T(' used '), M('item', ITEM), T(' at ~5 mL, '), T('bold', ['bold']), T(' and '), T('gone', ['strike'])] },
      { type: 'paragraph', content: [T('Literal in code: '), T(`[#item~rep_item~${ITEM}]`, ['code'])] },
      { type: 'codeBlock', attrs: { language: null }, content: [T(`[@user~${USER}] stays text`)] },
      { type: 'bulletList', content: [{ type: 'listItem', content: [{ type: 'paragraph', content: [T('in a list '), M('item', ITEM)] }] }] },
      { type: 'paragraph', content: [M('item', ITEM), T(': thawed')] },
      { type: 'paragraph', content: [{ type: 'image', attrs: { token: 'Zz9qQ', src: null, alt: 'gel' } }] }
    ] };
    await p.evaluate((d) => { const e = window.__obt.editor; e.commands.clearContent(true); e.commands.setContent(d, { emitUpdate: true }); }, DOC);
    const exportMd = async () => {
      const [dl] = await Promise.all([p.waitForEvent('download', { timeout: 15000 }), p.locator('[data-obt="export"]').click()]);
      const s = await dl.createReadStream(); const chunks = []; for await (const c of s) chunks.push(c); return Buffer.concat(chunks).toString('utf8');
    };
    const importMd = async (text) => { await p.locator('[data-obt="file"]').setInputFiles({ name: 'notes.md', mimeType: 'text/markdown', buffer: Buffer.from(text, 'utf8') }); await p.waitForTimeout(800); };
    const stats = () => p.evaluate(() => {
      const e = window.__obt.editor, ms = [], strikes = [];
      e.state.doc.descendants((n) => { if (n.type.name === 'mention') ms.push(`${n.attrs.kind}:${n.attrs.id}`); if (n.isText && n.marks.some((m) => m.type.name === 'strike')) strikes.push(n.text); });
      const chips = [...document.querySelectorAll('#obt-editor .obt-mention')].map((c) => ({ state: c.dataset.state, text: c.textContent }));
      return { ms, strikes, chips, html: e.getHTML(), text: e.getText() };
    });
    const md1 = await exportMd(); info.md1 = md1;
    if (!md1.includes(`[@user~${USER}]`) || !md1.includes(`[#item~rep_item~${ITEM}]`)) fail('first export lacks the mention tokens');
    // 1) import into an EMPTY note: the document comes back with the same mentions
    await p.evaluate(() => window.__obt.editor.commands.clearContent(true));
    await importMd(md1);
    await p.waitForTimeout(1500);                                   // chips resolve through the mention resolve endpoint
    const a = await stats(); info.afterImport = { ms: a.ms, strikes: a.strikes, chips: a.chips };
    const want = [`user:${USER}`, `item:${ITEM}`, `item:${ITEM}`, `item:${ITEM}`];
    if (JSON.stringify(a.ms) !== JSON.stringify(want)) fail(`mentions after import ${JSON.stringify(a.ms)}, expected ${JSON.stringify(want)}`);
    if (JSON.stringify(a.strikes) !== JSON.stringify(['gone'])) fail(`strikethrough text after import ${JSON.stringify(a.strikes)}`);
    if (a.chips.length !== 4 || a.chips.some((c) => c.state !== 'ok')) fail(`chips not all resolved: ${JSON.stringify(a.chips)}`);
    if (!a.html.includes(`<code>[#item~rep_item~${ITEM}]</code>`)) fail('token in inline code is not literal code text');
    if (!a.text.includes(`[@user~${USER}] stays text`)) fail('token in code block is not literal text');
    if (!a.html.includes('data-mce-token="Zz9qQ"')) fail('image token lost');
    if (!a.text.includes('~5 mL')) fail('literal tilde lost');
    if (!/<p><span[^>]*data-kind="item"[^>]*>[^<]*<\/span>: thawed<\/p>/.test(a.html)) fail('chip + ": thawed" line lost');
    const md2 = await exportMd(); info.md2 = md2;
    // (importing into an emptied note keeps its empty first paragraph: a leading blank line, an insertion artifact, not content)
    if (md2.replace(/^\n+/, '') !== md1) fail('second export differs from the first');
    // 2) import the export INTO the note (at the end): exactly one more valid chip per mention, nothing unavailable
    await p.evaluate(() => window.__obt.editor.commands.focus('end'));
    await importMd(md1);
    await p.waitForTimeout(1500);
    const b = await stats(); info.afterSecondImport = { ms: b.ms, chips: b.chips.map((c) => c.state) };
    if (JSON.stringify(b.ms) !== JSON.stringify([...want, ...want])) fail(`mentions after the second import ${JSON.stringify(b.ms)}`);
    if (b.chips.length !== 8 || b.chips.some((c) => c.state !== 'ok')) fail(`chips after the second import: ${JSON.stringify(b.chips)}`);
    info.resolveRequests = resolved.length;
    await p.waitForFunction(() => document.querySelector('#obt-status')?.textContent === 'Saved', null, { timeout: 30000 }).catch(() => {});
    // 2b) the IMPORT itself triggers the resolve: fresh page (empty name cache) with an emptied note, record requests from the import only
    await p.evaluate(() => window.__obt.editor.commands.clearContent(true));
    await p.waitForFunction(() => document.querySelector('#obt-status')?.textContent === 'Saved', null, { timeout: 30000 }).catch(() => {});
    await p.goto(BASE + TASK + (TASK.includes('?') ? '&' : '?') + 'obt_debug=1', { waitUntil: 'load' });
    await p.waitForFunction(() => window.__obt?.editor?.isEditable, null, { timeout: 30000 });
    resolved.length = 0;
    await importMd(md1);
    await p.waitForTimeout(1500);
    const c = await stats();
    if (!resolved.some((d) => d.includes(`"kind":"item","id":"${ITEM}"`) && d.includes(`"kind":"user","id":"${USER}"`))) fail('the import did not trigger a resolve request for both mentions');
    if (c.chips.length !== 4 || c.chips.some((x) => x.state !== 'ok')) fail(`fresh-page import: chips ${JSON.stringify(c.chips)}`);
    info.importResolveRequests = resolved.length;
    await p.waitForFunction(() => document.querySelector('#obt-status')?.textContent === 'Saved', null, { timeout: 30000 }).catch(() => {});
    const status = await p.locator('#obt-status').textContent();
    if (status !== 'Saved') fail(`status after the round trip ${JSON.stringify(status)}`);
    // 3) large imports through the Import action, conversion and insertion timed separately (insertion = the editor.chain() call):
    //    3000 and 40000 lines `<item token>: x` (72 KB / 960 KB with a 3-character id): every chip arrives, the page stays responsive.
    //    (Saving such notes is governed by the note size limits, outside this check.)
    const bigImport = async (N) => {
      await p.evaluate(() => { const e = window.__obt.editor; e.commands.clearContent(true); window.__obtChain = null; window.__obtDone = null;
        if (!e.__obtTimed) {
          const chain = e.chain.bind(e); e.chain = () => { window.__obtChain = window.__obtChain || performance.now(); return chain(); };
          // clock starts when the file input's change event fires (capture phase, before the pane's own listener reads the file)
          document.addEventListener('change', (ev) => { if (ev.target.matches?.('[data-obt="file"]')) window.__obtT0 = performance.now(); }, true);
          e.on('transaction', ({ transaction }) => { if (transaction.docChanged && window.__obtChain && !window.__obtDone) {
            window.__obtDone = performance.now(); requestAnimationFrame(() => { window.__obtFrame = performance.now(); }); } });
          e.__obtTimed = true;
        } });
      await p.evaluate(() => { window.__obtT0 = null; window.__obtChain = null; window.__obtDone = null; window.__obtFrame = null; });
      await p.locator('[data-obt="file"]').setInputFiles({ name: 'big.md', mimeType: 'text/markdown', buffer: Buffer.from(`[#item~rep_item~${ITEM}]: x\n`.repeat(N), 'utf8') });
      await p.waitForFunction(() => window.__obtFrame, null, { timeout: 120000 });
      const r = await p.evaluate(() => { const e = window.__obt.editor; let n = 0; e.state.doc.descendants((x) => { if (x.type.name === 'mention') n += 1; });
        return { lines: 0, readConvertMs: Math.round(window.__obtChain - window.__obtT0), insertMs: Math.round(window.__obtDone - window.__obtChain),
                 firstFrameAfterInsertMs: Math.round(window.__obtFrame - window.__obtDone), chips: n,
                 domChips: document.querySelectorAll('#obt-editor .obt-mention').length }; });
      r.lines = N;
      if (r.chips !== N || r.domChips !== N) fail(`large import ${N}: ${r.chips} chips (${r.domChips} in the page)`);
      return r;
    };
    if (LARGE) {
      info.big = await bigImport(3000);
      info.huge = await bigImport(40000);
      if (info.huge.firstFrameAfterInsertMs > 2000) fail(`large import 40000: first frame after ${info.huge.firstFrameAfterInsertMs} ms`);
    }
    await p.evaluate(() => window.__obt.editor.commands.clearContent(true));   // leave the disposable note small again
    await p.waitForFunction(() => document.querySelector('#obt-status')?.textContent === 'Saved', null, { timeout: 120000 }).catch(() => {});
    info.finalStatus = await p.locator('#obt-status').textContent();
    if (!LARGE && info.finalStatus !== 'Saved') fail(`final status ${JSON.stringify(info.finalStatus)}`);
    return { failures, info };
  } finally { await ctx.close(); }
}
