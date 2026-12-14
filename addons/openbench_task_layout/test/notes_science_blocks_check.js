// SPDX-License-Identifier: MPL-2.0
// Science blocks (plan-v35..v38, .trial/plans/notes-toolbar): protein structure (Mol*, RCSB on click), sequence alignment, network with
// saved views (Cytoscape.js), timer (local countdown), Aggregate time. Run with the Playwright MCP: browser_run_code_unsafe with this file
// as `filename`, after test/notes_toolbar_v23_fixtures.rb (set TASK below). Own browser contexts: admin editor A, admin editor B (a second
// collaborator session), the synthetic viewer V. RCSB is NEVER contacted: files.rcsb.org is route-fulfilled with a SYNTHETIC mmCIF (a
// generated poly-Ala helix) or aborted. Passwords come from local secret files via route.fulfill and never appear in the report.
// Returns { failures, info }: `failures` must be empty. Writes only into the disposable task's note.
async (page) => {
  const BASE = 'http://127.0.0.1:3000'   /* SciNote app under test: edit for your instance (this MCP script cannot read env vars) */;
  const SYNC = 'ws://127.0.0.1:3100'   /* the sync server's websocket origin */;
  const TASK = null /* task id printed by notes_toolbar_v23_fixtures.rb */;
  const SECRETS = null   /* directory holding admin_password and obt_v23_viewer_password (local secrets, never printed) */;
  const OLD_BUNDLE = null   /* a copy of the pre-change (schema v3) notes.js, or null to skip the stale-client check */;
  const SHOTS = null   /* directory for screenshots (or null: none) */;
  const failures = []; const info = {};
  if (!TASK || !SECRETS) return { failures: ['TASK / SECRETS not set'] };
  const fail = (m) => failures.push(m);
  const check = (name, cond, detail = '') => { if (!cond) fail(`${name}${detail ? `: ${detail}` : ''}`); };
  const shot = async (p, name) => { if (SHOTS) await p.screenshot({ path: SHOTS + name, fullPage: false }).catch(() => {}); };
  const browser = page.context().browser();
  const contexts = [], requests = [];
  // synthetic mmCIF: 12 alanines on an ideal alpha helix (no real structure data)
  const cif = (() => {
    const rows = []; let id = 1;
    for (let i = 0; i < 12; i++) {
      const a = (i * 100 * Math.PI) / 180, z = i * 1.5;
      const at = (name, el, r, da, dz) => rows.push(`ATOM ${id++} ${el} ${name} . ALA A 1 ${i + 1} ${(r * Math.cos(a + da)).toFixed(3)} ${(r * Math.sin(a + da)).toFixed(3)} ${(z + dz).toFixed(3)} 1.00 20.00 ${i + 1} A 1`);
      at('N', 'N', 1.6, -0.5, -0.6); at('CA', 'C', 2.3, 0, 0); at('C', 'C', 1.7, 0.6, 0.5); at('O', 'O', 1.9, 0.9, 1.6); at('CB', 'C', 3.6, 0.1, 0.2);
    }
    return ['data_SYNTHETIC', '_entry.id SYNTHETIC', '_entity.id 1', '_entity.type polymer', 'loop_', '_entity_poly.entity_id', '_entity_poly.type', "1 'polypeptide(L)'",
      'loop_', ...['group_PDB', 'id', 'type_symbol', 'label_atom_id', 'label_alt_id', 'label_comp_id', 'label_asym_id', 'label_entity_id', 'label_seq_id',
        'Cartn_x', 'Cartn_y', 'Cartn_z', 'occupancy', 'B_iso_or_equiv', 'auth_seq_id', 'auth_asym_id', 'pdbx_PDB_model_num'].map((c) => `_atom_site.${c}`), ...rows, '#', ''].join('\n');
  })();
  const login = async (email, pwFile, { webgl = true, name } = {}) => {
    const ctx = await browser.newContext({ viewport: { width: 1600, height: 1000 } }); contexts.push(ctx);
    ctx.on('request', (r) => requests.push({ who: name, url: r.url() }));
    await ctx.route(`${BASE}/__obt_check_pw`, (r) => r.fulfill({ path: SECRETS + pwFile, contentType: 'text/plain' }));
    await ctx.route('https://files.rcsb.org/**', (r) => (/\/download\/1CRN\.cif$/.test(r.request().url())
      ? r.fulfill({ status: 200, body: cif, contentType: 'text/plain', headers: { 'access-control-allow-origin': '*' } }) : r.abort('internetdisconnected')));
    if (!webgl) await ctx.addInitScript(() => { const g = HTMLCanvasElement.prototype.getContext; HTMLCanvasElement.prototype.getContext = function (t, ...a) { return /webgl/i.test(t) ? null : g.call(this, t, ...a); }; });
    const p = await ctx.newPage();
    p.on('pageerror', (e) => fail(`${name} pageerror: ${e.message}`));
    await p.goto(`${BASE}/users/sign_in`, { waitUntil: 'load' });
    await p.evaluate(async (em) => { document.querySelector('#user_email').value = em; document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim(); }, email);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    await p.goto(`${BASE}/modules/${TASK}/protocols?obt_debug=1`, { waitUntil: 'load' });
    const nav = p.locator('#obtNavigatorPane');
    if (await nav.isVisible().catch(() => false)) { const c = p.getByRole('button', { name: /close navigator/i }).first(); if (await c.count()) await c.evaluate((b) => b.click()); await p.waitForTimeout(300); }
    return p;
  };
  const ready = (p) => p.waitForFunction(() => window.__obt?.state().canEdit && !document.querySelector('#obt-toolbar').hidden, null, { timeout: 30000 });
  const synced = (p) => p.waitForFunction(() => window.__obt?.state().synced, null, { timeout: 30000 });
  const saved = (p) => p.waitForFunction(() => /Saved|Synced/.test(window.__obt.state().status) && window.__obt.state().ackedSeq >= window.__obt.state().localSeq, null, { timeout: 20000 }).catch(() => fail('not saved in time'));
  const setDoc = (p, content) => p.evaluate((c) => { const e = window.__obt.editor; e.commands.setContent(c); e.commands.focus('end'); }, content);
  const insert = async (p, item) => {   // Insert ▾ -> item (caret at the end of the note)
    await p.evaluate(() => { const e = window.__obt.editor; e.commands.focus('end'); });
    await p.locator('#obt-toolbar').getByRole('button', { name: 'Insert', exact: true }).click();
    await p.locator('.obt-menu[role=menu]').getByRole('menuitem', { name: item, exact: true }).click();
    await p.waitForSelector('.obt-panel[role=dialog]');
  };
  const panel = (p) => p.locator('.obt-panel[role=dialog]');
  const nodesOf = (p, type) => p.evaluate((t) => window.__obt.editor.getJSON().content.filter((n) => n.type === t), type);
  try {
    const A = await login('admin@example.org', 'admin_password', { name: 'A' });
    const B = await login('admin@example.org', 'admin_password', { name: 'B' });
    await ready(A); await ready(B);
    await setDoc(A, '<p>Science blocks check</p>'); await saved(A);

    // ---- Insert menu: the four blocks are working items now; Lookup table stays greyed
    await A.evaluate(() => window.__obt.editor.commands.focus('end'));
    await A.locator('#obt-toolbar').getByRole('button', { name: 'Insert', exact: true }).click();
    const items = await A.locator('.obt-menu [role=menuitem]').evaluateAll((xs) => xs.map((x) => `${x.textContent}${x.getAttribute('aria-disabled') === 'true' ? ' [greyed]' : ''}`));
    info.insertMenu = items;
    for (const n of ['Timer…', 'Protein structure…', 'Sequence alignment…', 'Network / pathway…']) check(`Insert has working ${n}`, items.includes(n), items.join('|'));
    check('Lookup table still greyed', items.some((t) => t.startsWith('Lookup table') && t.endsWith('[greyed]')));
    await A.keyboard.press('Escape');

    // ---- protein structure
    await insert(A, 'Protein structure…');
    await panel(A).locator('input[type=text]').fill('ABCD');
    await panel(A).getByRole('button', { name: 'Insert' }).click();
    check('invalid PDB ID refused', /4-character PDB ID/.test(await panel(A).locator('[role=alert]').textContent()));
    await panel(A).locator('input[type=text]').fill('1crn');
    await panel(A).getByRole('button', { name: 'Insert' }).click();
    await A.waitForSelector('.obt-sb--structure');
    check('structure stored upper case', JSON.stringify(await nodesOf(A, 'obtStructure')).includes('"pdbId":"1CRN"'));
    await saved(A);
    await B.waitForSelector('.obt-sb--structure', { timeout: 10000 }).catch(() => fail('B does not see the structure block'));
    check('no RCSB request before the click', !requests.some((r) => /rcsb\.org/.test(r.url)), JSON.stringify(requests.filter((r) => /rcsb/.test(r.url))));
    check('disclosure shown before loading', /sends the ID 1CRN to RCSB PDB/.test(await A.locator('.obt-sb--structure .obt-sb__note').first().textContent()));
    const seqBefore = await A.evaluate(() => window.__obt.state().localSeq);
    await A.locator('.obt-sb--structure').getByRole('button', { name: 'Load 3D structure' }).click();
    await A.waitForFunction(() => document.querySelector('.obt-sb--structure')?.dataset.loaded === '1' || /could not|WebGL/.test(document.querySelector('.obt-sb--structure .obt-sb__status')?.textContent || ''), null, { timeout: 60000 });
    info.structureStatus = await A.locator('.obt-sb--structure .obt-sb__status').textContent();
    check('3D viewer loaded (synthetic mmCIF)', (await A.locator('.obt-sb--structure').getAttribute('data-loaded')) === '1', info.structureStatus);
    const rcsb = requests.filter((r) => /rcsb\.org/.test(r.url)).map((r) => r.url);
    check('exactly one RCSB request, the mmCIF of 1CRN', rcsb.length === 1 && rcsb[0] === 'https://files.rcsb.org/download/1CRN.cif', JSON.stringify(rcsb));
    check('Mol* chunk loaded from our own assets', requests.some((r) => r.who === 'A' && /\/obt\/assets\/notes-molstar\.js\?v=/.test(r.url)));
    check('loading a structure writes nothing', (await A.evaluate(() => window.__obt.state().localSeq)) === seqBefore);
    if ((await A.locator('.obt-sb--structure').getAttribute('data-loaded')) === '1') {
      const reps = {};
      for (const style of ['cartoon', 'sticks', 'surface']) {
        await A.locator('.obt-sb--structure select').selectOption(style);
        await A.waitForTimeout(1500);
        reps[style] = await A.evaluate(() => document.querySelector('.obt-sb--structure .obt-sb__canvas').obtViewer.representations());
      }
      info.representations = reps;
      check('cartoon style -> cartoon representation', reps.cartoon.includes('cartoon'), JSON.stringify(reps));
      check('sticks style -> ball-and-stick', reps.sticks.includes('ball-and-stick'), JSON.stringify(reps));
      check('surface style -> molecular surface', reps.surface.includes('molecular-surface'), JSON.stringify(reps));
      await shot(A, 'v35-structure-1600.png');
      await A.locator('.obt-sb--structure').getByRole('button', { name: 'Close viewer' }).click();
    }
    // RCSB unavailable (route aborted) -> readable failure + link, nothing written
    await A.evaluate(() => { const e = window.__obt.editor; let pos = null; e.state.doc.descendants((n, p) => { if (n.type.name === 'obtStructure') pos = p; }); e.view.dispatch(e.state.tr.setNodeMarkup(pos, null, { pdbId: '2ABC', style: 'cartoon' })); });
    await A.locator('.obt-sb--structure').getByRole('button', { name: 'Load 3D structure' }).click();
    await A.waitForFunction(() => /could not be loaded|not found/.test(document.querySelector('.obt-sb--structure .obt-sb__status')?.textContent || ''), null, { timeout: 30000 }).catch(() => {});
    info.offlineStatus = await A.locator('.obt-sb--structure .obt-sb__status').textContent();
    check('offline: failure text + RCSB link', /could not be loaded/.test(info.offlineStatus) && (await A.locator('.obt-sb--structure a.obt-sb__link').getAttribute('href')) === 'https://www.rcsb.org/structure/2ABC', info.offlineStatus);
    await A.evaluate(() => { const e = window.__obt.editor; let pos = null; e.state.doc.descendants((n, p) => { if (n.type.name === 'obtStructure') pos = p; }); e.view.dispatch(e.state.tr.setNodeMarkup(pos, null, { pdbId: '1CRN', style: 'cartoon' })); });
    await saved(A);

    // ---- timer: insert (2 s), local countdown, no writes, B independent, Done announced
    await insert(A, 'Timer…');
    const tf = panel(A).locator('input');
    await tf.nth(0).fill('Synthetic spin'); await tf.nth(1).fill('0'); await tf.nth(2).fill('0'); await tf.nth(3).fill('2');
    await panel(A).getByRole('button', { name: 'Insert' }).click();
    await A.waitForSelector('.obt-sb--timer'); await saved(A);
    await B.waitForSelector('.obt-sb--timer', { timeout: 10000 }).catch(() => fail('B does not see the timer'));
    const tSeq = await A.evaluate(() => window.__obt.state().localSeq);
    await A.locator('.obt-sb--timer').getByRole('button', { name: 'Start' }).click();
    await A.waitForTimeout(800);
    check('B timer not started by A', (await B.locator('.obt-sb--timer .obt-timer__clock').textContent()) === '00:00:02');
    await A.waitForFunction(() => /Done/.test(document.querySelector('.obt-sb--timer .obt-timer__done')?.textContent || ''), null, { timeout: 8000 }).catch(() => fail('timer did not finish'));
    await A.waitForFunction(() => /Timer Synthetic spin finished/.test(document.getElementById('obt-mention-live')?.textContent || ''), null, { timeout: 3000 }).catch(() => {});
    check('Done announced in the live region', /Timer Synthetic spin finished/.test(await A.locator('#obt-mention-live').textContent()), await A.locator('#obt-mention-live').textContent());
    check('timer writes nothing', (await A.evaluate(() => window.__obt.state().localSeq)) === tSeq);
    // a running countdown survives a reload (local storage, wall clock)
    await A.locator('.obt-sb--timer').getByRole('button', { name: 'Reset' }).click();
    await A.evaluate(() => { const e = window.__obt.editor; let pos = null; e.state.doc.descendants((n, p) => { if (n.type.name === 'obtTimer') pos = p; }); const n = e.state.doc.nodeAt(pos); e.view.dispatch(e.state.tr.setNodeMarkup(pos, null, { ...n.attrs, seconds: 600 })); });
    await saved(A);
    await A.locator('.obt-sb--timer').getByRole('button', { name: 'Start' }).click();
    await A.waitForTimeout(1500);
    await A.reload({ waitUntil: 'load' }); await synced(A);
    await A.waitForSelector('.obt-sb--timer');
    info.timerAfterReload = await A.locator('.obt-sb--timer .obt-timer__clock').textContent();
    check('running timer resumes after reload', /^00:09:[0-5]\d$/.test(info.timerAfterReload) && await A.locator('.obt-sb--timer.is-running').count() === 1, info.timerAfterReload);
    await A.locator('.obt-sb--timer').getByRole('button', { name: 'Pause' }).click();
    await ready(A);
    // a second tab of the same person (shared local storage): a reset there stops this tab's countdown
    await A.locator('.obt-sb--timer').getByRole('button', { name: /Resume|Start/ }).click();
    const A2 = await A.context().newPage();
    await A2.goto(`${BASE}/modules/${TASK}/protocols?obt_debug=1`, { waitUntil: 'load' }); await synced(A2);
    await A2.waitForSelector('.obt-sb--timer.is-running', { timeout: 10000 }).catch(() => fail('second tab does not show the running timer'));
    await A2.locator('.obt-sb--timer').getByRole('button', { name: 'Reset' }).click();
    await A.waitForFunction(() => !document.querySelector('.obt-sb--timer.is-running'), null, { timeout: 5000 }).catch(() => fail('reset in another tab did not stop this tab'));
    await A2.close();
    // pasting a copy of a timer gives it a fresh id
    const tHtml = await A.evaluate(() => window.__obt.editor.getHTML().match(/<div class="obt-block obt-block--timer">.*?<\/div>/)[0]);
    // (as copied from the editor: ProseMirror marks the first copied element with data-pm-slice)
    await A.evaluate((html) => { const e = window.__obt.editor; e.commands.focus('end'); e.view.pasteHTML(html.replace('<div class="obt-block obt-block--timer"', '<div class="obt-block obt-block--timer" data-pm-slice="0 0 []"')); }, tHtml);
    const ids = (await nodesOf(A, 'obtTimer')).map((n) => n.attrs.timerId);
    check('pasted timer copy (clipboard-marked) is a block with a fresh id', ids.length === 2 && ids[0] !== ids[1] && ids.every(Boolean), JSON.stringify(ids));
    const delTimers = () => A.evaluate(() => { const e = window.__obt.editor; let tr = e.state.tr; const ps = []; e.state.doc.descendants((n, p) => { if (n.type.name === 'obtTimer') ps.push(p); }); for (const p of ps.reverse()) tr = tr.delete(p, p + 1); e.view.dispatch(tr); });
    // drag and drop inside the note: a COPY drop (copy modifier at drop time) gets a fresh id, a MOVE keeps it
    const drag = (copy) => A.evaluate((cp) => {
      const e = window.__obt.editor, v = e.view; let pos = null;
      e.state.doc.descendants((n, p) => { if (pos === null && n.type.name === 'obtTimer') pos = p; });
      e.commands.setNodeSelection(pos);
      v.dragging = { slice: v.state.selection.content(), move: true, node: v.state.selection };   // as ProseMirror's dragstart leaves it
      const r = v.dom.querySelector('p').getBoundingClientRect(), dt = new DataTransfer();
      v.dom.dispatchEvent(new DragEvent('drop', { dataTransfer: dt, clientX: r.left + 2, clientY: r.top + 2, ctrlKey: cp, altKey: cp, bubbles: true, cancelable: true }));
      v.dragging = null;
    }, copy);
    await delTimers(); await A.evaluate((html) => { const e = window.__obt.editor; e.commands.focus('end'); e.view.pasteHTML(html); }, tHtml);
    const id0 = (await nodesOf(A, 'obtTimer'))[0]?.attrs.timerId;
    await drag(true);
    const afterCopy = (await A.evaluate(() => { const o = []; window.__obt.editor.state.doc.descendants((n) => { if (n.type.name === 'obtTimer') o.push(n.attrs.timerId); }); return o; }));
    check('drag COPY of a timer: fresh id, original kept', afterCopy.length === 2 && afterCopy.includes(id0) && new Set(afterCopy).size === 2, JSON.stringify(afterCopy));
    await delTimers(); await A.evaluate((html) => { const e = window.__obt.editor; e.commands.focus('end'); e.view.pasteHTML(html); }, tHtml);
    const id1 = (await nodesOf(A, 'obtTimer'))[0]?.attrs.timerId;
    await drag(false);
    const afterMove = (await A.evaluate(() => { const o = []; window.__obt.editor.state.doc.descendants((n) => { if (n.type.name === 'obtTimer') o.push(n.attrs.timerId); }); return o; }));
    check('drag MOVE of a timer keeps its id', afterMove.length === 1 && afterMove[0] === id1, JSON.stringify(afterMove));
    await delTimers();
    await saved(A);

    // ---- sequence alignment (synthetic): 2 sequences x 250 columns, paging, colours, plain text; dialog limits
    const fasta = `>syn_alpha\n${'MKVLAAGIRSTNDEC'.repeat(17).slice(0, 250)}\n>syn_beta\n${'MKV-AAGLRSTNDEW'.repeat(17).slice(0, 250)}`;
    await insert(A, 'Sequence alignment…');
    await panel(A).locator('textarea').fill(Array.from({ length: 201 }, (_, i) => `>s${i}\nA`).join('\n'));
    await panel(A).getByRole('button', { name: 'Insert' }).click();
    check('201 sequences refused', /at most 200/.test(await panel(A).locator('[role=alert]').textContent()));
    await panel(A).locator('textarea').fill('>bad\nAC1T');
    await panel(A).getByRole('button', { name: 'Insert' }).click();
    check('invalid FASTA refused', /only letters/.test(await panel(A).locator('[role=alert]').textContent()));
    await panel(A).locator('textarea').fill(fasta.replace(/\n/g, '\r\n') + '   \r\n');
    await panel(A).getByRole('button', { name: 'Insert' }).click();
    await A.waitForSelector('.obt-sb--alignment'); await saved(A);
    check('stored FASTA normalised (line endings, trailing spaces)', (await nodesOf(A, 'obtAlignment'))[0]?.attrs.fasta === fasta);
    const al = A.locator('.obt-sb--alignment');
    const posText = () => al.locator('.obt-sb__pos').textContent();
    check('columns 1-100 of 250', /Columns 1–100 of 250/.test(await posText()), await posText());
    check('protein colouring classes', (await al.locator('.obt-msa .obt-r--hyd').count()) > 0 && (await al.locator('.obt-msa .obt-r--gap').count()) > 0);
    check('grid is a focusable labelled region', (await al.locator('.obt-msa').getAttribute('tabindex')) === '0' && /Alignment columns 1 to 100 of 250/.test(await al.locator('.obt-msa').getAttribute('aria-label')), await al.locator('.obt-msa').getAttribute('aria-label'));
    await al.getByRole('button', { name: 'Next columns' }).click(); await al.getByRole('button', { name: 'Next columns' }).click();
    check('paging to 201-250', /Columns 201–250 of 250/.test(await posText()), await posText());
    check('DOM bounded to the window', (await al.locator('.obt-msa .obt-r').count()) <= 2 * 100);
    await al.getByRole('button', { name: 'Plain text' }).click();
    check('plain text shows the FASTA', (await al.locator('pre.obt-msa__plain').textContent()) === fasta && (await al.getByRole('button', { name: 'Plain text' }).getAttribute('aria-pressed')) === 'true');
    await shot(A, 'v35-alignment-1600.png');
    await B.waitForSelector('.obt-sb--alignment', { timeout: 10000 }).catch(() => fail('B does not see the alignment'));
    // stale-dialog check: A opens Edit, B changes the alignment, A's save is refused; A sees "Updated by a collaborator"
    await al.getByRole('button', { name: 'Edit…' }).click();
    await A.waitForSelector('.obt-panel[role=dialog] textarea');
    await B.evaluate(() => { const e = window.__obt.editor; let pos = null; e.state.doc.descendants((n, p) => { if (n.type.name === 'obtAlignment') pos = p; }); const n = e.state.doc.nodeAt(pos); e.view.dispatch(e.state.tr.setNodeMarkup(pos, null, { ...n.attrs, fasta: '>syn_b_edit\nMKVL' })); });
    await A.waitForFunction(() => /1 sequence/.test(document.querySelector('.obt-sb--alignment .obt-sb__title')?.textContent || ''), null, { timeout: 10000 }).catch(() => fail('A did not receive B\'s change'));
    check('remote change marked on the block', /Updated by a collaborator/.test(await al.locator('.obt-sb__updated').textContent()));
    await panel(A).locator('textarea').fill('>syn_a_edit\nMKVLA');
    await panel(A).getByRole('button', { name: 'Save' }).click();
    check('stale edit refused', /changed this block while you were editing/.test(await panel(A).locator('[role=alert]').textContent()));
    check('B\'s value kept', (await nodesOf(A, 'obtAlignment'))[0]?.attrs.fasta === '>syn_b_edit\nMKVL');
    await A.keyboard.press('Escape');
    await saved(B);

    // ---- network: insert, concurrent saves of DIFFERENT views both survive, re-save one view, lastView, same-name offline saves
    await insert(A, 'Network / pathway…');
    await panel(A).locator('textarea').fill(JSON.stringify(Array.from({ length: 501 }, (_, i) => ({ data: { id: `n${i}` } }))));
    await panel(A).getByRole('button', { name: 'Insert' }).click();
    check('501 elements refused', /at most 500/.test(await panel(A).locator('[role=alert]').textContent()));
    await panel(A).locator('textarea').fill(JSON.stringify([{ data: { id: 'g1', label: 'Gene one' } }, { data: { id: 'g2', label: 'Gene two' } }, { data: { id: 'g3' } },
      { data: { id: 'e12', source: 'g1', target: 'g2' } }, { data: { id: 'e23', source: 'g2', target: 'g3', label: 'activates' } }]));
    await panel(A).getByRole('button', { name: 'Insert' }).click();
    await A.waitForSelector('.obt-sb--network'); await saved(A);
    await B.waitForSelector('.obt-sb--network', { timeout: 10000 });
    check('no Cytoscape chunk before the click', !requests.some((r) => /notes-cytoscape\.js/.test(r.url)));
    check('text alternative lists the edges', /Gene two → g3 \(activates\)/.test(await A.locator('.obt-sb--network details.obt-net__text').textContent()));
    for (const P of [A, B]) {
      await P.locator('.obt-sb--network').getByRole('button', { name: 'Show interactive view' }).click();
      await P.waitForFunction(() => document.querySelector('.obt-sb--network')?.dataset.loaded === '1', null, { timeout: 30000 }).catch(() => fail('network viewer not loaded'));
    }
    const openSave = async (P, name, replace = null) => {
      await P.locator('.obt-sb--network').getByRole('button', { name: 'Save view…' }).click();
      await P.waitForSelector('.obt-panel[role=dialog]');
      await panel(P).locator('input[type=text]').fill(name);
      if (replace !== null && await panel(P).locator('input[type=checkbox]').count()) await panel(P).locator('input[type=checkbox]').setChecked(replace);
    };
    await openSave(A, 'One'); await openSave(B, 'Two');
    await Promise.all([panel(A).getByRole('button', { name: 'Save' }).click(), panel(B).getByRole('button', { name: 'Save' }).click()]);
    await saved(A); await saved(B); await A.waitForTimeout(1000);
    const viewNames = async (P) => (await nodesOf(P, 'obtNetwork'))[0]?.content?.map((c) => JSON.parse(c.attrs.data).name) || [];
    info.viewsAfterConcurrent = { A: await viewNames(A), B: await viewNames(B) };
    check('concurrent saves of different views: both kept on both sides', ['One', 'Two'].every((n) => info.viewsAfterConcurrent.A.includes(n) && info.viewsAfterConcurrent.B.includes(n)), JSON.stringify(info.viewsAfterConcurrent));
    // B re-saves "One" (replace): only that view child is rewritten, and lastView follows the save
    await A.locator('.obt-sb--network select[aria-label="Saved view"]').selectOption({ label: 'One' });
    await B.locator('.obt-sb--network select[aria-label="Saved view"]').selectOption({ label: 'One' });
    await openSave(B, 'One', true);
    await panel(B).getByRole('button', { name: 'Save' }).click();
    await saved(B); await A.waitForTimeout(800);
    // stale overwrite: A opens "Save view" replacing "One", B re-saves "One" meanwhile -> A's save is refused, B's kept
    await openSave(A, 'One', true);
    await B.evaluate(() => document.querySelector('.obt-sb--network .obt-net').obtCy.zoom(2.5));   // so B's re-save really changes "One"
    await openSave(B, 'One', true); await panel(B).getByRole('button', { name: 'Save' }).click(); await saved(B);
    await A.waitForTimeout(800);
    const oneBefore = (await nodesOf(A, 'obtNetwork'))[0]?.content?.find((c) => JSON.parse(c.attrs.data).name === 'One')?.attrs.data;
    await panel(A).getByRole('button', { name: 'Save' }).click();
    check('stale "Save view" over a re-saved view refused', /changed the view "One" while you were saving/.test(await panel(A).locator('[role=alert]').textContent()));
    check('... and the other save kept', (await nodesOf(A, 'obtNetwork'))[0]?.content?.find((c) => JSON.parse(c.attrs.data).name === 'One')?.attrs.data === oneBefore);
    await A.keyboard.press('Escape');
    const nets = await nodesOf(A, 'obtNetwork');
    check('re-saving "One" rewrites only that view (still two views)', nets[0]?.content?.length === 2, JSON.stringify(nets[0]?.content?.map((c) => JSON.parse(c.attrs.data).name)));
    check('lastView is the view saved last (B)', nets[0]?.attrs.lastView === nets[0]?.content?.find((c) => JSON.parse(c.attrs.data).name === 'One')?.attrs.viewId);
    // A picks "Two" -> lastView written (one write), B sees it in the document
    const s0 = await A.evaluate(() => window.__obt.state().localSeq);
    await A.locator('.obt-sb--network select[aria-label="Saved view"]').selectOption({ label: 'Two' });
    await saved(A); await B.waitForTimeout(800);
    const nb = (await nodesOf(B, 'obtNetwork'))[0];
    check('picking a view writes lastView once', (await A.evaluate(() => window.__obt.state().localSeq)) === s0 + 1 && nb.attrs.lastView === nb.content.find((c) => JSON.parse(c.attrs.data).name === 'Two').attrs.viewId);
    // same-name saves while B is offline: both kept and shown as "Overview" / "Overview (2)"
    await B.evaluate(() => window.__obt.provider.disconnect());
    await openSave(B, 'Overview', false); await panel(B).getByRole('button', { name: 'Save' }).click();
    await openSave(A, 'Overview', false); await panel(A).getByRole('button', { name: 'Save' }).click();
    await saved(A);
    await B.evaluate(() => window.__obt.provider.connect());
    await saved(B); await A.waitForTimeout(1500);
    const labels = await A.locator('.obt-sb--network select[aria-label="Saved view"] option').allTextContents();
    info.viewLabels = labels;
    check('offline same-name saves: both shown', labels.includes('Overview') && labels.includes('Overview (2)'), labels.join('|'));
    check('duplicate-name note shown', /More than one view is named "Overview"/.test(await A.locator('.obt-sb--network .obt-sb__warn').textContent()));
    await shot(A, 'v35-network-1600.png');
    // delete one of them (editor) -> gone for both
    A.once('dialog', (d) => d.accept());
    await A.locator('.obt-sb--network select[aria-label="Saved view"]').selectOption({ label: 'Overview (2)' });
    await A.locator('.obt-sb--network').getByRole('button', { name: 'Delete view' }).click();
    await saved(A); await B.waitForTimeout(800);
    check('deleted view gone for B', (await viewNames(B)).filter((n) => n === 'Overview').length === 1, JSON.stringify(await viewNames(B)));

    // ---- Aggregate time over a selection (two durations + one whole timer block)
    await setDoc(A, '<p>Spin 5 min, then incubate 1 h.</p><p>tail</p>');
    await A.evaluate(() => { const e = window.__obt.editor; const t = e.schema.nodes.obtTimer.create({ timerId: 'tsynthetic01', label: 'Wash', seconds: 90 }); e.view.dispatch(e.state.tr.insert(e.state.doc.child(0).nodeSize, t)); });
    await A.evaluate(() => { const e = window.__obt.editor; const end = e.state.doc.child(0).nodeSize + e.state.doc.child(1).nodeSize; e.commands.setTextSelection({ from: 1, to: end }); e.commands.focus(); });
    await A.locator('#obt-toolbar').getByRole('button', { name: 'More blocks' }).click();
    await A.locator('.obt-menu').getByRole('menuitem', { name: 'Aggregate time' }).click();
    const texts = await A.evaluate(() => window.__obt.editor.getJSON().content.map((n) => (n.content || []).map((c) => c.text || '').join('')));
    info.aggregate = texts;
    check('aggregate paragraph inserted after the selection', texts.some((t) => /^Sum of selected durations: 1 h 6 min 30 s \(3 durations, computed \d{4}-\d\d-\d\d\)$/.test(t)), JSON.stringify(texts));
    await A.evaluate(() => window.__obt.editor.commands.setTextSelection(1));
    await A.locator('#obt-toolbar').getByRole('button', { name: 'More blocks' }).click();
    await A.locator('.obt-menu').getByRole('menuitem', { name: 'Aggregate time' }).click();
    check('empty selection: notice, nothing inserted', /Select the steps/.test(await A.locator('#obt-status').textContent()));
    // a cell selection over two table cells (one range per cell): both cells count
    await setDoc(A, '<table><tbody><tr><td><p>5 min</p></td><td><p>10 min</p></td></tr></tbody></table><p>after</p>');
    { const c = A.locator('.ProseMirror td'); const b1 = await c.nth(0).boundingBox(), b2 = await c.nth(1).boundingBox();
      await A.mouse.move(b1.x + 5, b1.y + b1.height / 2); await A.mouse.down(); await A.mouse.move(b2.x + b2.width - 5, b2.y + b2.height / 2, { steps: 8 }); await A.mouse.up(); }
    check('cell selection made', await A.evaluate(() => window.__obt.editor.state.selection.ranges.length) === 2);
    await A.locator('#obt-toolbar').getByRole('button', { name: 'More blocks' }).click();
    await A.locator('.obt-menu').getByRole('menuitem', { name: 'Aggregate time' }).click();
    const cellTexts = await A.evaluate(() => window.__obt.editor.getText());
    check('cell selection: both cells summed', /Sum of selected durations: 15 min \(2 durations/.test(cellTexts), cellTexts);
    // put every block back for the viewer part and the screenshots
    await setDoc(A, '<p>Blocks for the viewer</p>');
    await insert(A, 'Protein structure…'); await panel(A).locator('input[type=text]').fill('1CRN'); await panel(A).getByRole('button', { name: 'Insert' }).click();
    await insert(A, 'Timer…'); await panel(A).locator('input').nth(0).fill('Viewer timer'); await panel(A).getByRole('button', { name: 'Insert' }).click();
    await insert(A, 'Sequence alignment…'); await panel(A).locator('textarea').fill(fasta); await panel(A).getByRole('button', { name: 'Insert' }).click();
    await insert(A, 'Network / pathway…'); await panel(A).getByRole('button', { name: 'Insert' }).click();
    await saved(A);
    await shot(A, 'v35-blocks-editor-1600.png');

    // ---- viewer V: blocks visible, no persisting control, local interactions allowed and nothing written
    const V = await login('obt-v23-viewer@example.invalid', 'obt_v23_viewer_password', { name: 'V' });
    await synced(V);
    await V.waitForSelector('.obt-sb--network', { timeout: 20000 });
    check('viewer: no visible Edit / Save view buttons', (await V.locator('.obt-sb__edit:visible').count()) === 0, String(await V.locator('.obt-sb__edit:visible').count()));
    await V.locator('.obt-sb--timer').getByRole('button', { name: 'Start' }).click();
    await V.waitForTimeout(1200);
    check('viewer can run a timer locally', await V.locator('.obt-sb--timer.is-running').count() === 1);
    await V.locator('.obt-sb--network').getByRole('button', { name: 'Show interactive view' }).click();
    await V.waitForFunction(() => document.querySelector('.obt-sb--network')?.dataset.loaded === '1', null, { timeout: 30000 }).catch(() => fail('viewer: network not loaded'));
    check('viewer: still nothing written', (await V.evaluate(() => window.__obt.state().localSeq)) === 0);
    await shot(V, 'v35-viewer-1600.png');
    // fallback (server-rendered) shows the readable mirror before the editor syncs: the stored description has titles + data
    const fb = await V.evaluate(async (t) => (await (await fetch(`/modules/${t}/protocols`)).text()), TASK);
    check('server fallback has block titles and data', /obt-block__title">Protein structure 1CRN \(cartoon\)/.test(fb) && /obt-block__data/.test(fb));
    // no WebGL: readable fallback
    const W = await login('admin@example.org', 'admin_password', { webgl: false, name: 'W' });
    await synced(W); await W.waitForSelector('.obt-sb--structure');
    await W.locator('.obt-sb--structure').getByRole('button', { name: 'Load 3D structure' }).click();
    await W.waitForFunction(() => /WebGL/.test(document.querySelector('.obt-sb--structure .obt-sb__status')?.textContent || ''), null, { timeout: 60000 }).catch(() => {});
    check('no WebGL: fallback text', /needs WebGL/.test(await W.locator('.obt-sb--structure .obt-sb__status').textContent()), await W.locator('.obt-sb--structure .obt-sb__status').textContent());
    // a stale schema-v3 page against the v4 sync server: read-only + reload path, writes nothing
    if (OLD_BUNDLE) {
      const ctx = await browser.newContext({ viewport: { width: 1600, height: 1000 } }); contexts.push(ctx);
      await ctx.route(`${BASE}/__obt_check_pw`, (r) => r.fulfill({ path: SECRETS + 'admin_password', contentType: 'text/plain' }));
      await ctx.route(/\/notes\.js(\?|$)/, (r) => r.fulfill({ path: OLD_BUNDLE, contentType: 'application/javascript' }));
      const O = await ctx.newPage();
      await O.goto(`${BASE}/users/sign_in`, { waitUntil: 'load' });
      await O.evaluate(async () => { document.querySelector('#user_email').value = 'admin@example.org'; document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim(); });
      await Promise.all([O.waitForNavigation({ waitUntil: 'load' }), O.locator('form#new_user [type=submit]').click()]);
      await O.goto(`${BASE}/modules/${TASK}/protocols`, { waitUntil: 'load' });
      await O.waitForFunction(() => /different versions|page was updated|Reloading/i.test(document.getElementById('obt-status')?.textContent || ''), null, { timeout: 45000 }).catch(() => {});
      info.staleStatus = await O.evaluate(() => document.getElementById('obt-status')?.textContent);
      check('v3 page vs v4 server: told to reload / read-only', /different versions|page was updated|Reloading/i.test(info.staleStatus || ''), info.staleStatus);
    }
    // ---- network requests: only this app, its sync server and the one RCSB download
    const outside = [...new Set(requests.map((r) => r.url).filter((u) => !u.startsWith(BASE) && !u.startsWith(SYNC) && !u.startsWith('data:') && !u.startsWith('blob:')
      && u !== 'https://files.rcsb.org/download/1CRN.cif' && u !== 'https://files.rcsb.org/download/2ABC.cif'))];
    check('no other network requests', outside.length === 0, outside.join(' '));
    info.rcsbRequests = requests.filter((r) => /rcsb/.test(r.url)).map((r) => `${r.who} ${r.url}`);
  } catch (e) {
    fail(`exception: ${e.message}`);
  } finally {
    for (const c of contexts) await c.close().catch(() => {});
  }
  return { failures, info };
}
