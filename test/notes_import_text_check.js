// SPDX-License-Identifier: MPL-2.0
// Notes "Import .md" content check (bugs-codex/notes-markdown-import-accepts-binary.md): binary or non-text files (NUL / control
// characters, bytes that are not UTF-8, UTF-32) and empty files are refused with a status notice and leave the note untouched; UTF-8
// (with or without BOM, CRLF) and UTF-16 with a BOM still import with their Markdown structure; the 1 MB limit message is unchanged.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`. It opens and closes its own browser context and
// returns a JSON report whose `failures` array must be empty. It CLEARS and then writes the task's note: use a disposable synthetic task
// (?obt_debug=1 is added for the window.__obt test hooks). Sign-in as in narrow_viewports_check.js (PASSWORD_FILE via route.fulfill).
async (page) => {
  const BASE = 'http://127.0.0.1:3000';   // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local admin password file
  const TASK = null;                        // e.g. '/modules/<disposable task id>/protocols'
  if (!PASSWORD_FILE || !TASK) return { failures: ['PASSWORD_FILE / TASK not set'] };
  const NOT_TEXT = 'Nothing was imported: choose a Markdown or plain-text file saved as UTF-8 (or UTF-16 with a BOM)';
  const EMPTY = 'That file is empty; nothing was imported';
  const TOO_LARGE = 'That file is too large to import (1 MB maximum)';
  const B = (...xs) => Buffer.concat(xs.map((x) => (typeof x === 'string' ? Buffer.from(x, 'utf8') : Buffer.from(x))));
  const le = (s) => Buffer.from(s, 'utf16le');
  const be = (s) => { const b = Buffer.from(s, 'utf16le'); for (let i = 0; i + 1 < b.length; i += 2) [b[i], b[i + 1]] = [b[i + 1], b[i]]; return b; };
  const u32le = (s) => { const b = Buffer.alloc(s.length * 4); [...s].forEach((c, i) => b.writeUInt32LE(c.codePointAt(0), i * 4)); return b; };
  // [name, bytes, expectation]: a notice text (refused), or { html: [regexes the editor HTML must match after the import] }
  const CASES = [
    ['qa-riff-binary', B('RIFF', [0x00, 0x00, 0x00, 0xff, 0xfe, 0x80, 0xc3]), NOT_TEXT],          // 11 bytes like the QA fixture
    ['utf8-with-nul', B('abc', [0x00], 'def\n'), NOT_TEXT],
    ['utf8-escape-controls', B('ctrl', [0x01, 0x02, 0x1b], '[0mtext\n'), NOT_TEXT],
    ['png-header', B([0x89], 'PNG', [0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d], 'IHDR'), NOT_TEXT],
    ['latin1-byte', B('caf', [0xe9], ' latin one\n'), NOT_TEXT],
    ['utf32le-bom', B([0xff, 0xfe, 0x00, 0x00], u32le('# Thirty two\n')), NOT_TEXT],
    ['empty', B(''), EMPTY],
    ['utf8-bom-only', B([0xef, 0xbb, 0xbf]), EMPTY],
    ['utf16le-bom-only', B([0xff, 0xfe]), EMPTY],
    ['whitespace-only', B(' \r\n\t\n'), EMPTY],
    ['over-1mb', Buffer.alloc(1024 * 1024 + 1, 0x61), TOO_LARGE],
    ['50mb', Buffer.alloc(50_000_000, 0x61), TOO_LARGE],               // 50 MB (decimal: Playwright caps buffers at 50 MiB)
    ['utf16le-bom-crlf', B([0xff, 0xfe], le('# Sixteen LE\r\n\r\nbody le é中\r\n')), { html: [/<h1>Sixteen LE<\/h1>/, /<p>body le é中<\/p>/] }],
    ['utf16be-bom', B([0xfe, 0xff], be('# Sixteen BE\n\nbody be ü\n')), { html: [/<h1>Sixteen BE<\/h1>/, /<p>body be ü<\/p>/] }],
    ['utf8-bom-crlf', B([0xef, 0xbb, 0xbf], '# Eight BOM\r\n\r\nline crlf one\r\nline crlf two\r\n'), { html: [/<h1>Eight BOM<\/h1>/, /<p>line crlf one\s*(<br[^>]*>)?\s*line crlf two<\/p>/] }],
    ['utf8-plain-list', B('## Plain list\n\n- item\tone\n- café ☃ 🧪 中\n'), { html: [/<h2>Plain list<\/h2>/, /<li><p>café ☃ 🧪 中<\/p><\/li>/] }],
    ['utf8-form-feed', B('form\ffeed para\n'), { html: [/form\ffeed para/] }],
    ['utf8-encoded-fffd', B('kept � replacement\n'), { html: [/kept � replacement/] }],
  ];
  const failures = []; const results = [];
  const fail = (m) => failures.push(m);
  const ctx = await page.context().browser().newContext({ viewport: { width: 1366, height: 900 } });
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
    await p.goto(BASE + TASK + (TASK.includes('?') ? '&' : '?') + 'obt_debug=1', { waitUntil: 'load' });
    await p.waitForSelector('[data-obt="import"]:not([disabled])', { timeout: 30000 });
    await p.waitForFunction(() => window.__obt?.editor?.isEditable, null, { timeout: 30000 });
    await p.evaluate(() => window.__obt.editor.commands.clearContent(true));   // disposable task: start from an empty note
    await p.evaluate(() => { window.__obtTx = 0; window.__obt.editor.on('transaction', ({ transaction }) => { if (transaction.docChanged) window.__obtTx += 1; }); });
    const snap = () => p.evaluate(() => { const e = window.__obt.editor, { from, to } = e.state.selection;
      return { json: JSON.stringify(e.getJSON()), html: e.getHTML(), text: e.getText(), tx: window.__obtTx, seq: window.__obt.state().localSeq, sel: e.state.doc.textBetween(from, to) }; });
    for (const [name, buffer, expect] of CASES) {
      // fresh paragraph at the end with a selected marker word (an import replaces the selection, like a paste)
      await p.evaluate((n) => { const e = window.__obt.editor; e.chain().focus('end').insertContent(`<p>sel-${n}</p>`).run();
        const end = e.state.doc.content.size - 1; e.commands.setTextSelection({ from: end - `sel-${n}`.length, to: end }); }, name);
      const before = await snap();
      await p.locator('[data-obt="file"]').setInputFiles({ name: `${name}.md`, mimeType: 'text/markdown', buffer });
      await p.waitForTimeout(name === '50mb' ? 2000 : 800);
      const after = await snap();
      const status = await p.locator('#obt-status').textContent(), kind = await p.locator('#obt-status').getAttribute('data-kind');
      results.push({ name, status, kind, tx: after.tx - before.tx });
      if (typeof expect === 'string') {
        if (status !== expect || kind !== 'error') fail(`${name}: status ${JSON.stringify(status)} (${kind}), expected ${JSON.stringify(expect)}`);
        if (after.json !== before.json) fail(`${name}: document changed`);
        if (after.tx !== before.tx || after.seq !== before.seq) fail(`${name}: editor transaction / local change (${after.tx - before.tx}, seq ${before.seq}->${after.seq})`);
        if (after.sel !== before.sel) fail(`${name}: selection ${JSON.stringify(before.sel)} -> ${JSON.stringify(after.sel)}`);
        await p.waitForTimeout(6300);                                   // the notice clears after 6 s
        const later = await p.locator('#obt-status').textContent();
        if (later === expect) fail(`${name}: notice did not clear`);
      } else {
        if (after.json === before.json) fail(`${name}: nothing inserted`);
        if (after.html.includes(`sel-${name}`)) fail(`${name}: selection was not replaced`);
        for (const re of expect.html) if (!re.test(after.html)) fail(`${name}: HTML lacks ${re}`);
        const prefix = before.text.slice(0, before.text.lastIndexOf(`sel-${name}`));
        if (!after.text.startsWith(prefix)) fail(`${name}: text before the selection changed`);
        const added = after.text.slice(prefix.length);
        if (/[\u0000-\u0008\u000b\u000e-\u001f\u007f﻿]/.test(added)) fail(`${name}: control or BOM characters inserted`);
        if (name !== 'utf8-encoded-fffd' && added.includes('�')) fail(`${name}: U+FFFD inserted`);
        if (kind === 'error') fail(`${name}: error status ${JSON.stringify(status)}`);
      }
    }
    await p.waitForTimeout(2500);
    const finalStatus = await p.locator('#obt-status').textContent();
    if (finalStatus !== 'Saved') fail(`final status ${JSON.stringify(finalStatus)}`);
    return { failures, results, finalStatus };
  } finally { await ctx.close(); }
}
