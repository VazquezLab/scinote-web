// SPDX-License-Identifier: MPL-2.0
// Notes toolbar / bubble / "+" / "/" / Critical-Pause callouts (plan-v34, .trial/plans/notes-toolbar). Run with the Playwright MCP:
// browser_run_code_unsafe with this file as `filename`, after test/notes_toolbar_v23_fixtures.rb (set TASK below). Own browser contexts
// (admin editor A, admin editor B = a second collaborator session, synthetic viewer); passwords are served by route.fulfill from the
// local secret files and never appear in the report. Returns { failures, ... }: `failures` must be empty. Types only into the
// disposable task's note (and leaves it with the inserted test blocks; the fixture's cleanup removes the project).
async (page) => {
  const BASE = 'http://127.0.0.1:3000'   /* SciNote app under test: edit for your instance (this MCP script cannot read env vars) */;
  const TASK = null /* task id printed by notes_toolbar_v23_fixtures.rb */;                                       // from notes_toolbar_v23_fixtures.rb
  const SECRETS = null   /* directory holding admin_password and obt_v23_viewer_password (local secrets, never printed) */;
  const SHOTS = null   /* directory for screenshots (or null: none) */;
  const failures = []; const info = {};
  if (!TASK || !SECRETS) return { failures: ['TASK / SECRETS not set'] };
  const shot = (name) => (SHOTS ? { path: SHOTS + name } : {});
  const fail = (m) => failures.push(m);
  const check = (name, cond, detail = '') => { if (!cond) fail(`${name}${detail ? `: ${detail}` : ''}`); };
  const browser = page.context().browser();
  const contexts = [];
  const login = async (email, pwFile, viewport = { width: 1600, height: 1000 }, extra = {}) => {
    const ctx = await browser.newContext({ viewport, ...extra }); contexts.push(ctx);
    await ctx.route(`${BASE}/__obt_check_pw`, (r) => r.fulfill({ path: SECRETS + pwFile, contentType: 'text/plain' }));
    const p = await ctx.newPage();
    p.on('pageerror', (e) => fail(`${email} pageerror: ${e.message}`));
    await p.goto(`${BASE}/users/sign_in`, { waitUntil: 'load' });
    await p.evaluate(async (em) => { document.querySelector('#user_email').value = em; document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim(); }, email);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    await p.goto(`${BASE}/modules/${TASK}/protocols?obt_debug=1`, { waitUntil: 'load' });
    // the floating Navigator (if its saved state is open) overlays the page: close it through its own button, as a user would
    const nav = p.locator('#obtNavigatorPane');
    if (await nav.isVisible().catch(() => false)) {
      const closeBtn = p.getByRole('button', { name: /close navigator/i }).first();
      if (await closeBtn.count()) await closeBtn.evaluate((b) => b.click()); else await p.keyboard.press('Escape');   // (activation, as Enter would)
      await p.waitForTimeout(300);
    }
    return p;
  };
  const ready = (p) => p.waitForFunction(() => window.__obt?.state().canEdit && !document.querySelector('#obt-toolbar').hidden, null, { timeout: 30000 });
  const json = (p) => p.evaluate(() => JSON.stringify(window.__obt.editor.getJSON()));
  const saved = (p) => p.waitForFunction(() => /Saved|Synced/.test(window.__obt.state().status) && window.__obt.state().ackedSeq >= window.__obt.state().localSeq, null, { timeout: 20000 }).catch(() => fail('not saved in time'));
  const waitSlash = async (p, what) => {
    try { await p.waitForSelector('#obt-slash-list', { timeout: 5000 }); return true; } catch {
      const st = await p.evaluate(() => { const e = window.__obt.editor; const pl = e.state.plugins.find((x) => /obtSlash/.test(x.key)); const s = pl.getState(e.state);
        return { active: s.active, query: s.query, range: s.range, dismissed: s.dismissedRange, sel: e.state.selection.from, text: e.getText(), focus: document.activeElement?.className, editable: e.isEditable }; });
      fail(`slash list not shown (${what}): ${JSON.stringify(st)}`); return false;
    }
  };
  const setDoc = (p, content) => p.evaluate((c) => { const e = window.__obt.editor; e.commands.setContent(c); e.commands.focus('end'); }, content);
  try {
    const A = await login('admin@example.org', 'admin_password');
    await ready(A);
    const ed = A.locator('#obt-editor .tiptap');
    // ---- fixed toolbar: roles, names, roving focus, Alt-F10 / Escape
    const bar = A.locator('#obt-toolbar');
    check('toolbar role', (await bar.getAttribute('role')) === 'toolbar' && (await bar.getAttribute('aria-label')) === 'Formatting');
    const names = await bar.locator('button').evaluateAll((bs) => bs.map((b) => b.getAttribute('aria-label')));
    info.toolbar = names;
    // exact accessible names, each exactly once, tooltip starting with the name (merged from notes_toolbar_names_check.js)
    const buttons = await bar.locator('button').evaluateAll((bs) => bs.map((b) => ({
      ariaLabel: b.getAttribute('aria-label'), title: b.getAttribute('title'), disabled: b.getAttribute('aria-disabled') === 'true' })));
    for (const n of ['Insert', 'Bold', 'Italic', 'Underline', 'Strikethrough', 'Link', 'Inline code', 'Text colour and highlight', 'Subscript', 'Superscript', 'Bulleted list', 'Numbered list', 'Checklist', 'More blocks', 'Undo', 'Redo', 'Keyboard shortcuts']) {
      check(`toolbar has exactly one "${n}"`, (await bar.getByRole('button', { name: n, exact: true }).count()) === 1);
      const b = buttons.find((x) => x.ariaLabel === n);
      // (an unavailable button's tooltip says why it is unavailable, e.g. Link: "Select unlinked text or a single link")
      if (b && !b.disabled) check(`"${n}" tooltip starts with its name`, (b.title || '').startsWith(n), b.title);
    }
    check('a "Text style: ..." button', buttons.some((b) => /^Text style: /.test(b.ariaLabel || '')));
    check('one Tab stop', (await bar.locator('button[tabindex="0"]').count()) === 1);
    await setDoc(A, '<p>hello world</p>');
    await ed.click(); await A.keyboard.press('Alt+F10');
    check('Alt-F10 focuses the toolbar', await A.evaluate(() => document.activeElement?.closest('#obt-toolbar') !== null));
    await A.keyboard.press('ArrowRight');
    check('ArrowRight moves (roving)', await A.evaluate(() => document.activeElement?.getAttribute('aria-label')?.startsWith('Text style')));
    await A.keyboard.press('Escape');
    check('Escape returns to the editor', await A.evaluate(() => document.activeElement?.classList.contains('tiptap')));
    // ---- bold via toolbar sets aria-pressed
    await A.evaluate(() => window.__obt.editor.commands.setTextSelection({ from: 1, to: 6 }));
    await bar.getByRole('button', { name: 'Bold', exact: true }).click();
    await A.waitForTimeout(150);
    check('Bold pressed', (await bar.getByRole('button', { name: 'Bold', exact: true }).getAttribute('aria-pressed')) === 'true');
    check('bold mark applied', (await json(A)).includes('"bold"'));
    // ---- Insert menu by keyboard: Insert -> Divider; greyed items present
    await A.evaluate(() => window.__obt.editor.commands.setTextSelection(3));
    await A.keyboard.press('Alt+F10'); await A.keyboard.press('Home'); await A.keyboard.press('Enter');
    await A.waitForSelector('.obt-menu[role=menu]');
    check('menu focus on first item', await A.evaluate(() => document.activeElement?.getAttribute('role') === 'menuitem'));
    const greyed = await A.locator('.obt-menu [aria-disabled="true"]').allTextContents();
    check('unbuilt items greyed', greyed.some((t) => t.includes('Lookup table')) && greyed.some((t) => t.includes('Attachment')) && !greyed.some((t) => t.includes('Timer')), greyed.join('|'));   // (science blocks built in phase 1b)
    await A.keyboard.press('d');                          // typeahead -> Divider
    check('typeahead to Divider', await A.evaluate(() => document.activeElement?.textContent.startsWith('Divider')));
    await A.keyboard.press('Enter');
    await A.waitForTimeout(200);
    check('divider inserted after the block, text intact', /"horizontalRule"/.test(await json(A)) && (await json(A)).includes('hello'));
    check('focus back in editor', await A.evaluate(() => document.activeElement?.classList.contains('tiptap')));
    // ---- More -> Critical point (selection spanning two paragraphs is never replaced)
    await setDoc(A, '<p>first para</p><p>second para</p>');
    await A.evaluate(() => window.__obt.editor.commands.setTextSelection({ from: 3, to: 17 }));
    await bar.getByRole('button', { name: 'More blocks' }).click();
    await A.getByRole('menuitem', { name: 'Critical point' }).click();
    await A.waitForTimeout(200);
    let j = JSON.parse(await json(A));
    check('selection kept: two paragraphs intact', j.content[0].content?.[0]?.text === 'first para' && j.content[1].content?.[0]?.text === 'second para');
    check('critical callout after them', j.content[2]?.type === 'details' && j.content[2].attrs.kind === 'critical');
    await A.keyboard.type('Keep RNA on ice');
    // (inside the callout Critical/Pause are withheld: block scope) -> caret to the trailing top-level paragraph first
    check('Pause withheld inside a callout', await (async () => { await bar.getByRole('button', { name: 'More blocks' }).click(); const d = await A.getByRole('menuitem', { name: /Pause point/ }).getAttribute('aria-disabled'); await A.keyboard.press('Escape'); return d === 'true'; })());
    await A.evaluate(() => { const e = window.__obt.editor; e.commands.setTextSelection(e.state.doc.content.size - 1); });
    await bar.getByRole('button', { name: 'More blocks' }).click();
    await A.getByRole('menuitem', { name: 'Pause point' }).click();
    await A.keyboard.type('Can freeze at -20 C');
    await saved(A);
    j = JSON.parse(await json(A));
    check('pause callout', j.content.some((n) => n.type === 'details' && n.attrs.kind === 'pause'));
    check('chip label', (await A.locator('#obt-editor .obt-callout--critical .obt-callout__chip').textContent()).includes('CRITICAL'));
    // Backspace at an empty title keeps the callout + kind
    await A.evaluate(() => { const e = window.__obt.editor; let pos = null; e.state.doc.descendants((n, p) => { if (pos == null && n.type.name === 'detailsSummary') pos = p + 1; }); e.commands.setTextSelection(pos); e.commands.focus(); });
    await A.keyboard.press('Backspace');
    check('Backspace at title start keeps the callout', JSON.parse(await json(A)).content.filter((n) => n.type === 'details').length === 2);
    // collapse is local: no document change
    const seq0 = await A.evaluate(() => window.__obt.state().localSeq);
    await A.locator('#obt-editor .obt-callout--critical .obt-callout__chip').click();
    await A.waitForTimeout(200);
    check('collapse hides content', await A.locator('#obt-editor .obt-callout--critical .obt-callout__content').isHidden());
    check('collapse writes nothing', (await A.evaluate(() => window.__obt.state().localSeq)) === seq0);
    check('chip aria-expanded false', (await A.locator('#obt-editor .obt-callout--critical .obt-callout__chip').getAttribute('aria-expanded')) === 'false');
    await A.locator('#obt-editor .obt-callout--critical .obt-callout__chip').click();
    await A.screenshot(shot('v23-callouts-1600.png'));
    // ---- "/" menu: /table in an empty top-level paragraph -> chooser -> replaces the paragraph
    await setDoc(A, '<p>keep</p><p></p>');
    await A.keyboard.type('/tab');
    if (await waitSlash(A, '/tab')) {
    check('slash combobox attrs', (await ed.getAttribute('role')) === 'combobox' && (await ed.getAttribute('aria-controls')) === 'obt-slash-list' && (await ed.getAttribute('aria-expanded')) === 'true');
    await A.keyboard.press('Enter');
    await A.waitForSelector('.obt-panel[aria-label="Insert table"]');
    await A.getByRole('button', { name: '2 rows by 2 columns' }).click();
    await A.waitForTimeout(200);
    j = JSON.parse(await json(A));
    check('/table replaced the query paragraph', j.content[0].content[0].text === 'keep' && j.content[1].type === 'table' && !JSON.stringify(j).includes('/tab'), JSON.stringify(j).slice(0, 300));
    check('slash attrs cleaned', (await ed.getAttribute('aria-expanded')) === null && (await ed.getAttribute('role')) === 'textbox');
    }
    // Escape keeps the text; a/b and mid-word do not open
    await setDoc(A, '<p></p>');
    await A.keyboard.type('/sec'); await waitSlash(A, '/sec'); await A.keyboard.press('Escape');
    check('Escape closes, keeps text', (await A.locator('#obt-slash-list').count()) === 0 && (await json(A)).includes('/sec'));
    await setDoc(A, '<p></p>'); await A.keyboard.type('a/b');
    check('a/b does not open', (await A.locator('#obt-slash-list').count()) === 0);
    // non-empty paragraph: only inline commands
    await setDoc(A, '<p>notes</p>'); await A.keyboard.type(' /');
    await waitSlash(A, 'inline');
    const opts = await A.locator('#obt-slash-list [role=option]').allTextContents();
    check('non-empty paragraph: inline commands only', opts.length && opts.every((o) => /Symbol|image/.test(o)), opts.join('|'));
    await A.keyboard.type('symbol'); await A.keyboard.press('Enter');
    await A.waitForSelector('.obt-panel[aria-label="Insert symbol"]');
    await A.keyboard.type('micro'); await A.keyboard.press('Enter');
    await A.waitForTimeout(200);
    check('/symbol inserted µ in place of the query', (await A.evaluate(() => window.__obt.editor.getText())) === 'notes µ', await A.evaluate(() => window.__obt.editor.getText()));
    // undo: type A, /divider, type B -> undo removes B, then the divider (restoring "/divider")
    await setDoc(A, '<p></p>'); await A.waitForTimeout(600);
    await A.keyboard.type('/divider'); await waitSlash(A, '/divider'); await A.keyboard.press('Enter');
    await A.waitForTimeout(700); await A.keyboard.type('B'); await A.waitForTimeout(700);
    await A.keyboard.press('Control+z'); await A.waitForTimeout(200);
    const u1 = await json(A);
    check('first undo removes B only', !u1.includes('"B"') && u1.includes('horizontalRule'), u1);
    await A.keyboard.press('Control+z'); await A.waitForTimeout(200);
    const u2 = await json(A);
    check('second undo removes the divider and restores /divider', !u2.includes('horizontalRule') && u2.includes('/divider'), u2);
    // ---- well plate via "+" (floating) -> replaces the empty paragraph
    await setDoc(A, '<p>plate below</p><p></p>');
    await A.waitForTimeout(500);
    await A.waitForSelector('.obt-floating__plus', { state: 'visible', timeout: 5000 }).catch(() => fail('"+" not shown on an empty line'));
    check('"+" not in tab order', (await A.locator('.obt-floating__plus').getAttribute('tabindex')) === '-1' && (await A.locator('.obt-floating').getAttribute('tabindex')) === '-1');
    await A.locator('.obt-floating__plus').click();
    await A.getByRole('menuitem', { name: 'Well plate…' }).click();
    await A.getByRole('button', { name: /^96-well plate/ }).click();
    await A.waitForTimeout(300);
    j = JSON.parse(await json(A));
    const plate = j.content.find((n) => n.type === 'table');
    check('96-well plate: 9 rows x 13 cols', plate && plate.content.length === 9 && plate.content[0].content.length === 13);
    check('plate label in the corner cell', plate && plate.content[0].content[0].content[0].content[0].text === '96-well');
    check('"+" replaced the empty paragraph', j.content[0].content[0].text === 'plate below' && j.content[1].type === 'table');
    await A.screenshot(shot('v23-plate-1600.png'));
    // ---- bubble: shown for a mouse selection, not for a keyboard selection
    await setDoc(A, '<p>bubble test words here</p>'); await A.waitForTimeout(300);
    const box = await ed.locator('p').first().boundingBox();
    await A.mouse.move(box.x + 5, box.y + box.height / 2); await A.mouse.down(); await A.mouse.move(box.x + 80, box.y + box.height / 2); await A.mouse.up();
    await A.waitForTimeout(500);
    check('bubble visible on mouse selection', await A.locator('.obt-bubble').isVisible().catch(() => false));
    check('bubble buttons not tabbable', (await A.locator('.obt-bubble button[tabindex="0"]').count()) === 0 && (await A.locator('.obt-bubble').getAttribute('tabindex')) === '-1');
    if (await A.locator('.obt-bubble').isVisible().catch(() => false)) {
      await A.locator('.obt-bubble').getByRole('button', { name: 'Italic' }).click();
      await A.waitForTimeout(150);
      check('bubble Italic applied', (await json(A)).includes('"italic"'));
      await A.screenshot(shot('v23-bubble-1600.png'));
    }
    await A.keyboard.press('End'); await A.keyboard.press('Shift+ArrowLeft'); await A.keyboard.press('Shift+ArrowLeft');
    await A.waitForTimeout(500);
    check('no bubble for a keyboard selection', !(await A.locator('.obt-bubble').isVisible().catch(() => false)));
    // ---- link popover from the bubble/fixed bar, keyboard
    await A.evaluate(() => window.__obt.editor.commands.setTextSelection({ from: 1, to: 7 }));
    await A.keyboard.press('Control+k');
    await A.waitForSelector('.obt-panel[aria-label="Add link"]');
    const linkFocus = await A.evaluate(() => document.activeElement?.outerHTML.slice(0, 80));
    await A.keyboard.press('Control+a'); await A.keyboard.type('https://example.org/x'); await A.keyboard.press('Enter');
    await A.waitForTimeout(150);
    check('link applied', (await json(A)).includes('https://example.org/x'), `${linkFocus} | ${await A.evaluate(() => document.getElementById('obt-status').textContent)} | ${await json(A)}`);
    check('focus back after link', await A.evaluate(() => document.activeElement?.classList.contains('tiptap')));
    // inline code guard: 10^6
    await setDoc(A, '<p>10<sup>6</sup> cells</p>'); await A.evaluate(() => window.__obt.editor.commands.setTextSelection({ from: 1, to: 4 }));
    await A.waitForTimeout(150);
    check('code unavailable over a superscript', (await bar.getByRole('button', { name: 'Inline code' }).getAttribute('aria-disabled')) === 'true');
    await A.keyboard.press('Control+e'); await A.waitForTimeout(100);
    check('Mod-E did nothing', (await json(A)).includes('superscript') && !(await json(A)).includes('"code"'));
    // Mod-Alt-C inserts an empty code block AFTER, never converting
    await A.keyboard.press('Control+Alt+c'); await A.waitForTimeout(150);
    j = JSON.parse(await json(A));
    check('Mod-Alt-C insert-only', j.content[0].type === 'paragraph' && j.content[0].content.length === 3 && j.content[1].type === 'codeBlock');
    // ---- Codex verify r1 regressions ---------------------------------------------------------------------------------------------
    // fixed-toolbar Symbol at a collapsed caret
    await setDoc(A, '<p>temp 37</p>');
    await bar.getByRole('button', { name: 'Insert' }).click();
    await A.getByRole('menuitem', { name: 'Symbol…' }).click();
    await A.waitForSelector('.obt-panel[aria-label="Insert symbol"]');
    await A.keyboard.type('degree C'); await A.keyboard.press('Enter'); await A.waitForTimeout(150);
    check('toolbar Symbol at a caret', (await A.evaluate(() => window.__obt.editor.getText())) === 'temp 37℃', await A.evaluate(() => window.__obt.editor.getText()));
    check('Insert button aria-expanded reset', (await bar.getByRole('button', { name: 'Insert' }).getAttribute('aria-expanded')) === 'false');
    // pending (stored) superscript at the caret: inline code unavailable
    await setDoc(A, '<p>x</p>'); await A.keyboard.press('Control+.'); await A.waitForTimeout(150);
    check('code unavailable with a pending superscript', (await bar.getByRole('button', { name: 'Inline code' }).getAttribute('aria-disabled')) === 'true');
    // moving the caret onto existing "/table" text never opens the list
    await setDoc(A, '<p>/table</p><p>x</p>'); await A.evaluate(() => window.__obt.editor.commands.setTextSelection(7)); await A.waitForTimeout(300);
    check('caret move onto "/table" does not open', (await A.locator('#obt-slash-list').count()) === 0);
    // a collaborator deleting the "/tab" paragraph while the chooser is open: nothing replaced, even with an identical next paragraph
    await setDoc(A, '<p>keep</p><p></p><p>/tab</p>');
    await A.evaluate(() => window.__obt.editor.commands.setTextSelection(7));
    await A.keyboard.type('/tab');
    if (await waitSlash(A, 'remote delete')) {
      await A.keyboard.press('Enter'); await A.waitForSelector('.obt-panel[aria-label="Insert table"]');
      await A.evaluate(() => { const y = window.__obt.ydoc; y.transact(() => y.getXmlFragment('default').delete(1, 1)); });   // not the editor's origin = remote
      await A.waitForTimeout(200);
      await A.getByRole('button', { name: '2 rows by 2 columns' }).click(); await A.waitForTimeout(200);
      const jj = JSON.parse(await json(A));
      check('remote delete: nothing inserted, identical paragraph kept', !jj.content.some((n) => n.type === 'table') && JSON.stringify(jj).includes('/tab'), JSON.stringify(jj).slice(0, 200));
    }
    // a formatting change over existing "/table" text never opens the list
    await setDoc(A, '<p>/table</p>'); await A.evaluate(() => { const e = window.__obt.editor; e.commands.setTextSelection({ from: 1, to: 7 }); e.commands.toggleBold(); e.commands.setTextSelection(7); });
    await A.waitForTimeout(300);
    check('mark-only change over "/table" does not open', (await A.locator('#obt-slash-list').count()) === 0);
    // "/symbol" at the very start of a paragraph (inline command, first character has no left neighbour)
    await setDoc(A, '<p></p>'); await A.keyboard.type('/symbol');
    if (await waitSlash(A, 'symbol at start')) {
      await A.keyboard.press('Enter'); await A.waitForSelector('.obt-panel[aria-label="Insert symbol"]');
      await A.keyboard.type('micro'); await A.keyboard.press('Enter'); await A.waitForTimeout(200);
      check('/symbol at paragraph start inserts µ', (await A.evaluate(() => window.__obt.editor.getText())) === 'µ', await A.evaluate(() => window.__obt.editor.getText()));
    }
    // a collaborator deleting the captured "/symbol" (and its space) while an identical one survives: nothing replaced
    await setDoc(A, '<p>note /symbol tail</p>'); await A.evaluate(() => window.__obt.editor.commands.setTextSelection(13));
    await A.keyboard.type(' /symbol');
    if (await waitSlash(A, 'identical inline query')) {
      await A.keyboard.press('Enter'); await A.waitForSelector('.obt-panel[aria-label="Insert symbol"]');
      // remote: delete the captured " /symbol" (positions 12..20 in the text "note /symbol /symbol tail": index 12 = the typed space)
      await A.evaluate(() => { const y = window.__obt.ydoc; const t = y.getXmlFragment('default').get(0).get(0); y.transact(() => t.delete(12, 8)); });
      await A.waitForTimeout(200); await A.keyboard.type('micro'); await A.keyboard.press('Enter'); await A.waitForTimeout(200);
      check('identical surviving query not replaced', (await A.evaluate(() => window.__obt.editor.getText())) === 'note /symbol tail', await A.evaluate(() => window.__obt.editor.getText()));
    }
    // a collaborator making the "/symbol" query inline code while the chooser is open: nothing written
    await setDoc(A, '<p>note</p>'); await A.keyboard.type(' /symbol');
    if (await waitSlash(A, 'code race')) {
      await A.keyboard.press('Enter'); await A.waitForSelector('.obt-panel[aria-label="Insert symbol"]');
      await A.evaluate(() => { const y = window.__obt.ydoc; const t = y.getXmlFragment('default').get(0).get(0); y.transact(() => t.format(5, 7, { code: {} })); });
      await A.waitForTimeout(200); await A.keyboard.type('micro'); await A.keyboard.press('Enter'); await A.waitForTimeout(200);
      check('code race: query kept, no symbol', !(await json(A)).includes('µ') && (await json(A)).includes('/symbol'), await json(A));
    }
    // Critical / Pause are withheld inside a list item (block scope)
    await setDoc(A, '<ul><li><p>item</p></li></ul>'); await A.evaluate(() => window.__obt.editor.commands.setTextSelection(4));
    await bar.getByRole('button', { name: 'More blocks' }).click();
    check('Critical point unavailable inside a list', (await A.getByRole('menuitem', { name: /Critical point/ }).getAttribute('aria-disabled')) === 'true');
    // Tab in a menu closes it and moves on (out of the one-stop toolbar)
    await A.keyboard.press('Tab'); await A.waitForTimeout(100);
    check('Tab closes the menu and moves on', (await A.locator('.obt-menu').count()) === 0 && await A.evaluate(() => !document.activeElement?.closest('#obt-toolbar') && !document.activeElement?.closest('.obt-menu')));
    // collapsing a callout with the caret inside moves the caret to its title
    await setDoc(A, '<p>c</p>');
    await bar.getByRole('button', { name: 'More blocks' }).click(); await A.getByRole('menuitem', { name: 'Critical point' }).click();
    await A.keyboard.type('body');
    await A.locator('#obt-editor .obt-callout__chip').first().click(); await A.keyboard.type('Z'); await A.waitForTimeout(100);
    const cj = JSON.parse(await json(A)).content.find((n) => n.type === 'details');
    check('collapse moves the caret out of the hidden content', cj?.content[0].content?.[0]?.text === 'Z' && cj.content[1].content[0].content[0].text === 'body', JSON.stringify(cj));
    // ---- final content for viewers / collaborator
    await setDoc(A, '<p>Shared note</p>');
    await A.evaluate(() => { const e = window.__obt.editor; e.commands.setTextSelection(e.state.doc.content.size - 1); });
    await bar.getByRole('button', { name: 'More blocks' }).click();
    await A.getByRole('menuitem', { name: 'Critical point' }).click();
    await A.keyboard.type('Do not vortex');
    await A.evaluate(() => { const e = window.__obt.editor; e.commands.setTextSelection(e.state.doc.content.size - 1); });
    await bar.getByRole('button', { name: 'Insert' }).click(); await A.getByRole('menuitem', { name: 'Well plate…' }).click();
    await A.getByRole('button', { name: /^96-well plate/ }).click();
    await saved(A);
    // ---- collaborator B sees it; B's collapse does not affect A
    const B = await login('admin@example.org', 'admin_password');
    await ready(B);
    await B.waitForSelector('#obt-editor .obt-callout--critical');
    await B.locator('#obt-editor .obt-callout--critical .obt-callout__chip').click();
    await A.waitForTimeout(500);
    check('B collapse is local (A still open)', await A.locator('#obt-editor .obt-callout--critical .obt-callout__content').isVisible());
    // ---- viewer: no toolbar, no "+", no bubble; chip toggles locally; typing "/" changes nothing
    const V = await login('obt-v23-viewer@example.invalid', 'obt_v23_viewer_password', { width: 390, height: 844 });
    await V.waitForFunction(() => window.__obt?.state().synced || document.querySelector('#obt-fallback:not([hidden])'), null, { timeout: 30000 }).catch(() => {});
    await V.waitForTimeout(2000);
    check('viewer: toolbar hidden', await V.locator('#obt-toolbar').isHidden());
    check('viewer: no "+"', !(await V.locator('.obt-floating__plus').isVisible().catch(() => false)));
    const vChip = V.locator('.obt-callout--critical .obt-callout__chip, .obt-callout--critical .obt-callout__label').first();
    check('viewer sees the critical callout', (await V.locator('.obt-callout--critical').count()) >= 1);
    if (await V.locator('#obt-editor:not([hidden]) .obt-callout__chip').count()) {
      await V.locator('#obt-editor .obt-callout__chip').first().focus(); await V.keyboard.press('Enter');
      check('viewer can collapse locally', (await V.locator('#obt-editor .obt-callout__chip').first().getAttribute('aria-expanded')) === 'false');
    }
    await V.waitForTimeout(500);
    const reg = await V.evaluate(() => [...document.querySelectorAll('#obt-editor .tableWrapper, #obt-fallback')].filter((n) => n.offsetParent && n.scrollWidth > n.clientWidth + 1)
      .map((n) => ({ tab: n.getAttribute('tabindex'), role: n.getAttribute('role'), label: n.getAttribute('aria-label') })));
    check('viewer: overflowing plate is a keyboard-scrollable labelled region', reg.length >= 1 && reg.every((r) => r.tab === '0' && r.role === 'region' && r.label), JSON.stringify(reg));
    await V.screenshot(shot('v23-viewer-390.png'));
    info.viewerText = (await vChip.textContent().catch(() => null));
    // ---- narrow widths: no page overflow from the toolbar
    for (const w of [320, 390, 1366]) {
      await A.setViewportSize({ width: w, height: 900 }); await A.waitForTimeout(400);
      const o = await A.evaluate(() => { const b = document.querySelector('#obt-toolbar').getBoundingClientRect(); const pane = document.querySelector('#obt-notes-root').getBoundingClientRect(); return { right: b.right, paneRight: pane.right }; });
      check(`toolbar inside the pane at ${w}px`, o.right <= o.paneRight + 1, JSON.stringify(o));
      await A.locator('#obt-notes-root').screenshot(shot('v23-toolbar-${w}.png'));
    }
    // ---- access loss while a chooser is open: closed, nothing inserted, focus on the Notes heading
    await A.setViewportSize({ width: 1600, height: 1000 });
    await setDoc(A, '<p>revoke</p>'); await saved(A);
    await bar.getByRole('button', { name: 'Insert' }).click();
    await A.getByRole('menuitem', { name: 'Table…' }).click();
    await A.waitForSelector('.obt-panel input');
    await A.locator('.obt-panel input').first().focus();
    const before = await json(A);
    await A.evaluate(() => window.__obt.tb().setVisible(false));      // what every access-loss path calls (setAccess(false) / stop / restore)
    check('chooser closed on hide', (await A.locator('.obt-panel').count()) === 0);
    check('focus on Notes heading', await A.evaluate(() => document.activeElement?.classList.contains('obt-notes__title')));
    check('nothing inserted', (await json(A)) === before);
  } catch (e) { fail(`exception: ${e.message}`); } finally { for (const c of contexts) await c.close().catch(() => {}); }
  return { failures, info };
}
