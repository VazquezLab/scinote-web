// SPDX-License-Identifier: MPL-2.0
// Real-path step 1 (plan-v34 / v22 1.10): writes a note with every phase-1 block through the live editor (sync server -> Rails store,
// core sanitize_input) on the disposable task of notes_toolbar_v23_fixtures.rb, waits for "Saved", and returns the editor's JSON.
// Step 2: notes_toolbar_v23_realpath.rb (rails runner) checks the stored description, reseed, renderer and a task copy.
async (page) => {
  const BASE = 'http://127.0.0.1:3000'   /* SciNote app under test: edit for your instance (this MCP script cannot read env vars) */, TASK = null /* task id printed by notes_toolbar_v23_fixtures.rb */;
  const ctx = await page.context().browser().newContext({ viewport: { width: 1600, height: 1000 } });
  const out = { failures: [] };
  const PW = null;   /* the local admin password file */
  if (!TASK || !PW) return { failures: ['TASK / PW not set'] };
  try {
    await ctx.route(`${BASE}/__obt_check_pw`, (r) => r.fulfill({ path: null   /* the local admin password file */, contentType: 'text/plain' }));
    const p = await ctx.newPage();
    await p.goto(`${BASE}/users/sign_in`);
    await p.evaluate(async () => { document.querySelector('#user_email').value = 'admin@example.org'; document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim(); });
    await Promise.all([p.waitForNavigation(), p.locator('form#new_user [type=submit]').click()]);
    await p.goto(`${BASE}/modules/${TASK}/protocols?obt_debug=1`);
    await p.waitForFunction(() => window.__obt?.state().canEdit, null, { timeout: 30000 });
    // a task image through the real upload endpoint (synthetic 1x1 PNG): the copy must re-point its token and still reseed identically
    const token = await p.evaluate(async () => {
      const png = Uint8Array.from(atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='), (c) => c.charCodeAt(0));
      const fd = new FormData(); fd.append('file', new File([png], 'qa.png', { type: 'image/png' }));
      const r = await fetch(document.getElementById('obt-notes-root').dataset.imageUploadUrl, { method: 'POST', body: fd, credentials: 'same-origin',
        headers: { Accept: 'application/json', 'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]').content } });
      return (await r.json()).token;
    });
    if (!token) out.failures.push('image upload failed');
    out.json = await p.evaluate((tok) => {
      const e = window.__obt.editor, s = e.schema;
      const P = (...c) => s.nodes.paragraph.create(null, c);
      const T = (t, ...m) => s.text(t, m.map((x) => (typeof x === 'string' ? s.marks[x].create() : x)));
      const call = (kind, title, ...content) => s.nodes.details.create({ kind }, [s.nodes.detailsSummary.create(null, title ? T(title) : null), s.nodes.detailsContent.create(null, content)]);
      const cell = (type, text, bold) => s.nodes[type].create(null, P(...(text ? [bold ? T(text, 'bold') : T(text)] : [])));
      const row = (cells) => s.nodes.tableRow.create(null, cells);
      const plate = s.nodes.table.create(null, [row([cell('tableHeader', '6-well'), cell('tableHeader', '1'), cell('tableHeader', '2'), cell('tableHeader', '3')]),
        row([cell('tableHeader', 'A', true), cell('tableCell', 'ctrl'), cell('tableCell', ''), cell('tableCell', 'KO')]),
        row([cell('tableHeader', 'B', true), cell('tableCell', ''), cell('tableCell', 'x'), cell('tableCell', '')])]);
      const task = (checked, t) => s.nodes.taskItem.create({ checked }, P(T(t)));
      const doc = s.nodes.doc.create(null, [
        s.nodes.horizontalRule.create(), s.nodes.heading.create({ level: 2 }, T('Day 1 section')),
        P(T('H'), T('2', 'subscript'), T('O, 10'), T('6', 'superscript'), T(' cells, '), T('link', s.marks.link.create({ href: 'https://example.org/p' })), T(' and '), T('blue', s.marks.textStyle.create({ color: '#1d4ed8' }))),
        call('critical', 'RNA work', P(T('Keep on ice')), s.nodes.bulletList.create(null, s.nodes.listItem.create(null, P(T('no RNase'))))),
        call('pause', null, P(T('Freeze at -80 °C'))),
        plate,
        s.nodes.codeBlock.create({ language: 'python' }, s.text('print("µ")\n```')),
        s.nodes.taskList.create(null, [task(true, 'thawed'), task(false, 'spun')]),
        s.nodes.blockquote.create(null, P(T('quoted'))),
        P(T('± ° µ symbols')), P(T('gel: '), s.nodes.image.create({ token: tok, alt: 'synthetic gel' })),
        s.nodes.table.create(null, [row([cell('tableHeader', 'Sample'), cell('tableHeader', 'Who')]), row([cell('tableCell', 'S1'), s.nodes.tableCell.create(null, P(s.nodes.mention.create({ kind: 'user', id: 'a1B' }), T(' prepared')))])])
      ]);
      e.view.dispatch(e.state.tr.replaceWith(0, e.state.doc.content.size, doc.content));
      return e.getJSON().content.length;
    }, token);
    await p.waitForFunction(() => /Saved/.test(window.__obt.state().status) && window.__obt.state().ackedSeq >= window.__obt.state().localSeq, null, { timeout: 30000 }).catch(() => out.failures.push('not saved'));
    out.status = await p.evaluate(() => window.__obt.state().status);
  } finally { await ctx.close(); }
  return { failures: out.failures, status: out.status, blocks: out.json };
}
