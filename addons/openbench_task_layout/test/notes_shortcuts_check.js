// SPDX-License-Identifier: MPL-2.0
// Keyboard shortcut quick reference + every documented shortcut pressed for real (plan .trial/plans/shortcut-reference/plan-v4.md §2.2,
// §8). Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`, after test/notes_toolbar_v23_fixtures.rb (set
// TASK below). Own browser contexts (admin editor A, admin editor B = a second session, synthetic viewer, a macOS-emulated editor, a
// reduced-motion viewer); passwords are served by route.fulfill from the local secret files and never appear in the report. Returns
// { failures, ... }: `failures` must be empty. Types only into the disposable task's note (the fixture's cleanup removes the project).
async (page) => {
  const BASE = 'http://127.0.0.1:3000'   /* SciNote app under test: edit for your instance (this MCP script cannot read env vars) */;
  const TASK = null /* task id printed by notes_toolbar_v23_fixtures.rb */;
  const SECRETS = null   /* directory holding admin_password and obt_v23_viewer_password (local secrets, never printed) */;
  const SHOTS = null   /* directory for screenshots (or null: none) */;
  const failures = []; const info = {};
  if (!TASK || !SECRETS) return { failures: ['TASK / SECRETS not set'] };
  const shot = (name) => (SHOTS ? { path: SHOTS + name } : {});
  const fail = (m) => failures.push(m);
  const check = (name, cond, detail = '') => { if (!cond) fail(`${name}${detail ? `: ${detail}` : ''}`); };
  const browser = page.context().browser();
  const contexts = [];
  const login = async (email, pwFile, { viewport = { width: 1600, height: 1000 }, init = null, ...extra } = {}) => {
    const ctx = await browser.newContext({ viewport, ...extra }); contexts.push(ctx);
    if (init) await ctx.addInitScript(init);
    await ctx.route(`${BASE}/__obt_check_pw`, (r) => r.fulfill({ path: SECRETS + pwFile, contentType: 'text/plain' }));
    const p = await ctx.newPage();
    p.on('pageerror', (e) => fail(`${email} pageerror: ${e.message}`));
    await p.goto(`${BASE}/users/sign_in`, { waitUntil: 'load' });
    await p.evaluate(async (em) => { document.querySelector('#user_email').value = em; document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim(); }, email);
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    await p.goto(`${BASE}/modules/${TASK}/protocols?obt_debug=1`, { waitUntil: 'load' });
    const nav = p.locator('#obtNavigatorPane');
    if (await nav.isVisible().catch(() => false)) {
      const closeBtn = p.getByRole('button', { name: /close navigator/i }).first();
      if (await closeBtn.count()) await closeBtn.evaluate((b) => b.click()); else await p.keyboard.press('Escape');
      await p.waitForTimeout(300);
    }
    return p;
  };
  const ready = (p) => p.waitForFunction(() => window.__obt?.state().canEdit && !document.querySelector('#obt-toolbar').hidden, null, { timeout: 30000 });
  const setDoc = async (p, content) => { await p.evaluate((c) => { const e = window.__obt.editor; e.commands.setContent(c); e.commands.focus('end'); }, content); await p.waitForTimeout(650); };
  // caret (or selection) at the first occurrence of `text`
  const select = (p, text, caret = false, offset = 0) => p.evaluate(([t, c, o]) => {
    const e = window.__obt.editor; let at = null;
    e.state.doc.descendants((n, pos) => { if (at == null && n.isText) { const i = n.text.indexOf(t); if (i >= 0) at = pos + i; } });
    if (at == null) return false;
    e.commands.focus(); e.commands.setTextSelection(c ? at + o : { from: at, to: at + t.length }); return true;
  }, [text, caret, offset]);
  const ev = (p, fn, arg) => p.evaluate(fn, arg);
  const dlgOpen = (p) => p.evaluate(() => !!document.getElementById('obt-shortcuts')?.open);
  // (the dialog's `close` event, which returns focus, is dispatched asynchronously after close(): let it run first)
  const active = async (p) => { await p.waitForTimeout(80); return activeNow(p); };
  const activeNow = (p) => p.evaluate(() => { const a = document.activeElement; return { tag: a?.tagName, cls: a?.className || '', obt: a?.dataset?.obt || null, cmd: a?.dataset?.cmd || null,
    inEditor: !!a?.closest?.('#obt-editor'), inDialog: !!a?.closest?.('#obt-shortcuts'), heading: !!a?.classList?.contains('obt-notes__title'), tabindex: a?.getAttribute?.('tabindex') }; });
  const rows = (p) => p.evaluate(() => [...document.querySelectorAll('#obt-shortcuts tr[data-id]')].map((r) => r.dataset.id));

  try {
    const A = await login('admin@example.org', 'admin_password');
    await ready(A);
    // ================= 1. every documented chord, pressed for real (Linux: Mod = Control) =================
    const marks = [['Control+b', 'bold'], ['Control+i', 'italic'], ['Control+u', 'underline'], ['Control+Shift+S', 'strike'], ['Control+e', 'code'],
      ['Control+,', 'subscript'], ['Control+.', 'superscript']];
    for (const [key, mark] of marks) {
      await setDoc(A, '<p>hello world</p>'); await select(A, 'world');
      await A.keyboard.press(key);
      check(`${key} -> ${mark}`, await ev(A, (m) => window.__obt.editor.isActive(m), mark));
    }
    // the add-on's guarded Mod+E: over a superscript it must refuse (Tiptap's own Mod+E would replace the formatting)
    await setDoc(A, '<p>10<sup>6</sup> cells</p>'); await ev(A, () => { window.__obt.editor.commands.focus(); window.__obt.editor.commands.setTextSelection({ from: 1, to: 4 }); });
    await A.keyboard.press('Control+e');
    check('Control+E guarded: superscript kept, no code mark', await ev(A, () => { const j = JSON.stringify(window.__obt.editor.getJSON()); return j.includes('"superscript"') && !j.includes('"code"'); }));
    const blocks = [['Control+Alt+1', { heading: 1 }], ['Control+Alt+2', { heading: 2 }], ['Control+Alt+3', { heading: 3 }], ['Control+Alt+4', { heading: 4 }],
      ['Control+Alt+5', { heading: 5 }], ['Control+Alt+6', { heading: 6 }], ['Control+Shift+8', 'bulletList'], ['Control+Shift+7', 'orderedList'],
      ['Control+Shift+9', 'taskList'], ['Control+Shift+B', 'blockquote'], ['Control+Shift+L', { align: 'left' }], ['Control+Shift+E', { align: 'center' }],
      ['Control+Shift+R', { align: 'right' }], ['Control+Shift+J', { align: 'justify' }]];
    for (const [key, want] of blocks) {
      await setDoc(A, want.align === 'left' ? '<p style="text-align:center">hello world</p>' : '<p>hello world</p>'); await select(A, 'hello', true, 2);
      await A.keyboard.press(key);
      const ok = await ev(A, (w) => { const e = window.__obt.editor; if (typeof w === 'string') return e.isActive(w); if (w.heading) return e.isActive('heading', { level: w.heading }); return e.isActive({ textAlign: w.align }); }, want);
      check(`${key} -> ${JSON.stringify(want)}`, ok);
    }
    await setDoc(A, '<h2>hello world</h2>'); await select(A, 'hello', true, 2);
    await A.keyboard.press('Control+Alt+0');
    check('Control+Alt+0 -> paragraph', await ev(A, () => window.__obt.editor.isActive('paragraph') && !window.__obt.editor.isActive('heading')));
    await setDoc(A, '<p>hello world</p>'); await select(A, 'hello', true, 5);
    await A.keyboard.press('Shift+Enter');
    check('Shift+Enter -> hard break', await ev(A, () => JSON.stringify(window.__obt.editor.getJSON()).includes('"hardBreak"')));
    // list: Tab / Shift+Tab indent / outdent
    await setDoc(A, '<ul><li><p>one</p></li><li><p>two</p></li></ul>'); await select(A, 'two', true, 1);
    await A.keyboard.press('Tab');
    check('Tab in list -> nested', await ev(A, () => { const l = window.__obt.editor.getJSON().content[0]; return l.content.length === 1 && l.content[0].content.some((n) => n.type === 'bulletList'); }));
    await A.keyboard.press('Shift+Tab');
    check('Shift+Tab in list -> outdented', await ev(A, () => window.__obt.editor.getJSON().content[0].content.length === 2));
    // table: Tab / Shift+Tab next / previous cell
    await setDoc(A, '<table><tbody><tr><td><p>c1</p></td><td><p>c2</p></td></tr><tr><td><p>c3</p></td><td><p>c4</p></td></tr></tbody></table>');
    await select(A, 'c1', true, 1);
    await A.keyboard.press('Tab');
    check('Tab in table -> next cell', (await ev(A, () => window.__obt.editor.state.selection.$from.parent.textContent)) === 'c2');
    await A.keyboard.press('Shift+Tab');
    check('Shift+Tab in table -> previous cell', (await ev(A, () => window.__obt.editor.state.selection.$from.parent.textContent)) === 'c1');
    // insert: Section, Code block (insert-only, below), Symbol, Link
    await setDoc(A, '<p>hello world</p>'); await select(A, 'hello', true, 2);
    await A.keyboard.press('Control+\\');
    check('Control+\\ -> section', await ev(A, () => window.__obt.editor.getJSON().content.some((n) => n.type === 'horizontalRule')));
    await setDoc(A, '<p>hello world</p>'); await select(A, 'hello', true, 2);
    await A.keyboard.press('Control+Alt+c');
    const cb = await ev(A, () => window.__obt.editor.getJSON().content.map((n) => `${n.type}:${(n.content || []).map((c) => c.text || '').join('')}`));
    check('Control+Alt+C inserts a code block BELOW, paragraph unchanged', cb[0] === 'paragraph:hello world' && cb[1]?.startsWith('codeBlock'), JSON.stringify(cb));
    await setDoc(A, '<p>hello world</p>'); await select(A, 'hello', true, 2);
    await A.keyboard.press('Control+;');
    check('Control+; -> symbol chooser', await A.locator('.obt-panel[aria-label="Insert symbol"]').isVisible().catch(() => false));
    await A.keyboard.press('Escape');
    await select(A, 'world');
    await A.keyboard.press('Control+k');
    check('Control+K -> link popover', await A.locator('.obt-panel[aria-label="Add link"]').isVisible().catch(() => false));
    await A.keyboard.press('Escape');
    // "/" and "@"
    await setDoc(A, '<p></p>'); await A.keyboard.type('/');
    check('"/" -> command list', await A.waitForSelector('#obt-slash-list', { timeout: 5000 }).then(() => true, () => false));
    await A.keyboard.press('Escape');
    await setDoc(A, '<p>hi</p>'); await A.keyboard.type(' @');
    check('"@" -> mention picker', await A.waitForSelector('#obt-mention-list', { timeout: 5000 }).then(() => true, () => false));
    await A.keyboard.press('Escape');
    // undo / redo (the collaboration undo manager)
    await setDoc(A, '<p>base</p>'); await A.keyboard.type(' typed'); await A.waitForTimeout(700);
    await A.keyboard.press('Control+z');
    check('Control+Z undoes', (await ev(A, () => window.__obt.editor.getText())) === 'base');
    await A.keyboard.press('Control+Shift+Z');
    check('Control+Shift+Z redoes', (await ev(A, () => window.__obt.editor.getText())) === 'base typed');
    await A.keyboard.press('Control+z'); await A.keyboard.press('Control+y');
    check('Control+Y redoes', (await ev(A, () => window.__obt.editor.getText())) === 'base typed');
    // toolbar navigation: Alt+F10, arrows, Home / End, Escape
    await A.keyboard.press('Alt+F10');
    let a = await active(A);
    check('Alt+F10 -> toolbar', a.cmd === 'insert', JSON.stringify(a));
    await A.keyboard.press('ArrowRight'); a = await active(A); check('ArrowRight in toolbar', a.cmd === 'heading', JSON.stringify(a));
    await A.keyboard.press('End'); a = await active(A); check('End in toolbar -> ? button', a.cmd === 'help', JSON.stringify(a));
    await A.keyboard.press('Home'); a = await active(A); check('Home in toolbar', a.cmd === 'insert', JSON.stringify(a));
    await A.keyboard.press('ArrowLeft'); a = await active(A); check('ArrowLeft wraps', a.cmd === 'help', JSON.stringify(a));
    await A.keyboard.press('Escape'); a = await active(A); check('Escape -> text', a.inEditor, JSON.stringify(a));
    // German-layout regression: Ctrl+Shift+7 reports key "/" (keyCode 55) and must still toggle the numbered list
    await setDoc(A, '<p>hello</p>'); await select(A, 'hello', true, 1);
    await ev(A, () => { const ev2 = new KeyboardEvent('keydown', { key: '/', code: 'Digit7', ctrlKey: true, shiftKey: true, bubbles: true, cancelable: true });
      Object.defineProperty(ev2, 'keyCode', { get: () => 55 }); window.__obt.editor.view.dom.dispatchEvent(ev2); });
    check('German Ctrl+Shift+7 ("/") -> numbered list', await ev(A, () => window.__obt.editor.isActive('orderedList')));
    check('German chord did not open the reference', !(await dlgOpen(A)));

    // ================= 2. the reference dialog (editor) =================
    const toolbarAria = await A.locator('#obt-toolbar button[aria-keyshortcuts]').evaluateAll((bs) => bs.map((b) => `${b.dataset.cmd}=${b.getAttribute('aria-keyshortcuts')}|${b.title}`));
    info.toolbarAria = toolbarAria;
    check('? button aria', toolbarAria.some((x) => x.startsWith('help=Alt+Shift+K|Keyboard shortcuts (Alt+Shift+K)')), JSON.stringify(toolbarAria));
    check('header button hidden for editors', await A.locator('[data-obt="shortcuts"]').isHidden());
    // chord in the editor -> Close focused, Tab stays inside, Escape closes, focus back in the editor with the same caret
    await setDoc(A, '<p>hello world</p>'); await select(A, 'world', true, 2);
    await A.keyboard.press('Alt+Shift+K');
    check('Alt+Shift+K opens', await dlgOpen(A));
    a = await active(A); check('focus on Close', a.inDialog && /obt-ref__close/.test(a.cls), JSON.stringify(a));
    for (let i = 0; i < 3; i++) { await A.keyboard.press('Tab'); a = await active(A); check(`Tab ${i + 1} stays inside`, a.inDialog, JSON.stringify(a)); }
    await A.keyboard.press('Shift+Tab'); a = await active(A); check('Shift+Tab stays inside', a.inDialog, JSON.stringify(a));
    const r1 = await rows(A);
    info.editorRows = r1;
    check('editor rows: exactly the documented list, in order', JSON.stringify(r1) === JSON.stringify(['bold', 'italic', 'underline', 'strike', 'code', 'subscript', 'superscript', 'link',
      'paragraph', 'h1', 'h2', 'h3', 'h456', 'bulletList', 'orderedList', 'taskList', 'blockquote', 'alignLeft', 'alignCenter', 'alignRight', 'alignJustify', 'hardBreak',
      'listIndent', 'tableTab', 'section', 'codeBlock', 'symbol', 'slash', 'mention', 'undo', 'redo', 'toolbarFocus', 'toolbarArrows', 'toolbarEscape', 'reference',
      'referenceClose', 'protocolHelp']), JSON.stringify(r1));
    const boldKeys = await A.locator('#obt-shortcuts tr[data-id="bold"] td .obt-ref__key').allInnerTexts();
    check('kbd shows Ctrl B', JSON.stringify(boldKeys) === '["Ctrl","B"]', JSON.stringify(boldKeys));
    check('opaque panel', (await ev(A, () => getComputedStyle(document.getElementById('obt-shortcuts')).backgroundColor)) === 'rgb(255, 255, 255)');
    check('fade without reduced motion', (await ev(A, () => getComputedStyle(document.getElementById('obt-shortcuts')).animationName)) === 'obt-ref-fade');
    if (SHOTS) await A.screenshot(shot('ref-editor-1600.png'));
    await A.keyboard.press('Escape');
    check('Escape closes', !(await dlgOpen(A)));
    a = await active(A); check('focus back in editor', a.inEditor, JSON.stringify(a));
    const around = await ev(A, () => { const e = window.__obt.editor; const f = e.state.selection.from; return [e.state.doc.textBetween(f - 2, f), e.state.doc.textBetween(f, f + 2)]; });
    check('caret at the same text', around[0] === 'wo' && around[1] === 'rl', JSON.stringify(around));
    // chord on the Notes header (collapse toggle) -> back to the toggle
    await A.locator('[data-obt="toggle"]').focus();
    await A.keyboard.press('Alt+Shift+K');
    check('Alt+Shift+K on the header opens', await dlgOpen(A));
    await A.keyboard.press('Escape'); a = await active(A); check('focus back on the header toggle', a.obt === 'toggle', JSON.stringify(a));
    // toolbar ? button: pointer, then keyboard -> focus back on the button (even if the editor had focus before the click)
    await select(A, 'world', true, 1);
    await A.locator('#obt-toolbar [data-cmd="help"]').click();
    check('? click opens', await dlgOpen(A));
    await A.locator('.obt-ref__close').click();
    a = await active(A); check('pointer open -> focus back on ?', a.cmd === 'help', JSON.stringify(a));
    await A.keyboard.press('Escape');                   // back to the text
    await A.keyboard.press('Alt+F10'); await A.keyboard.press('End'); await A.keyboard.press('Enter');
    check('? Enter opens', await dlgOpen(A));
    await A.keyboard.press('Escape'); a = await active(A); check('keyboard open -> focus back on ?', a.cmd === 'help' && a.tabindex === '0', JSON.stringify(a));
    // chord on a toolbar button -> back to that button, which is the roving stop
    await A.keyboard.press('Home'); await A.keyboard.press('ArrowRight'); await A.keyboard.press('ArrowRight');   // Bold
    a = await active(A); const chordFrom = a.cmd;
    await A.keyboard.press('Alt+Shift+K');
    check('chord on a toolbar button opens', await dlgOpen(A));
    await A.keyboard.press('Escape'); a = await active(A);
    check('chord on toolbar button -> back to it as roving stop', a.cmd === chordFrom && a.tabindex === '0', `${chordFrom} ${JSON.stringify(a)}`);
    check('one Tab stop in the bar', (await A.locator('#obt-toolbar button[tabindex="0"]').count()) === 1);
    await A.keyboard.press('Escape');
    // guards: "/" list open, key repeat, IME composition, an event already handled
    await setDoc(A, '<p></p>'); await A.keyboard.type('/');
    check('"/" list really open before the chord', await A.waitForSelector('#obt-slash-list', { timeout: 5000 }).then(() => true, () => false));
    const slashGuard = await ev(A, () => { const e = new KeyboardEvent('keydown', { key: 'K', code: 'KeyK', altKey: true, shiftKey: true, bubbles: true, cancelable: true });
      window.__obt.editor.view.dom.dispatchEvent(e); return { prevented: e.defaultPrevented, open: !!document.getElementById('obt-shortcuts')?.open, list: !!document.getElementById('obt-slash-list') }; });
    check('"/" list open: chord neither opens the reference nor is consumed', !slashGuard.open && !slashGuard.prevented && slashGuard.list, JSON.stringify(slashGuard));
    await A.keyboard.press('Escape');
    await setDoc(A, '<p>guard</p>');
    const guard = await ev(A, () => {
      const dom = window.__obt.editor.view.dom; const out = {};
      const fire = (o) => { const e = new KeyboardEvent('keydown', { key: 'K', code: 'KeyK', altKey: true, shiftKey: true, bubbles: true, cancelable: true, ...o }); dom.dispatchEvent(e); return !!document.getElementById('obt-shortcuts')?.open; };
      const fire2 = (o) => { const e = new KeyboardEvent('keydown', { key: 'K', code: 'KeyK', altKey: true, shiftKey: true, bubbles: true, cancelable: true, ...o }); dom.dispatchEvent(e); return e.defaultPrevented; };
      out.repeatConsumed = fire2({ repeat: true });
      out.repeat = fire({ repeat: true });
      out.composing = fire({ isComposing: true });
      const stop = (e) => e.preventDefault(); dom.addEventListener('keydown', stop, { capture: true, once: true });
      out.prevented = fire({});
      return out;
    });
    check('guards (repeat / composing / already handled)', !guard.repeat && !guard.composing && !guard.prevented && !guard.repeatConsumed, JSON.stringify(guard));
    // close then reopen before the first close event runs: the second dialog keeps its own return target
    await setDoc(A, '<p>race text</p>');
    await A.keyboard.press('Alt+F10'); await A.keyboard.press('End'); await A.keyboard.press('Enter');
    // (the second opening's target - the Notes header toggle - differs from the first target and from what has focus at showModal, the
    // ? button the browser restores focus to: only the second record can bring focus to the toggle)
    await ev(A, () => { const d = document.getElementById('obt-shortcuts'); d.querySelector('.obt-ref__close').click(); window.__obt.ref().open('chord', document.querySelector('[data-obt="toggle"]')); });
    await A.waitForTimeout(100);
    check('reopen in the same turn: dialog open again', await dlgOpen(A));
    await A.keyboard.press('Escape'); a = await active(A);
    check('reopen in the same turn: Escape returns to the second target (header toggle)', a.obt === 'toggle', JSON.stringify(a));
    await A.locator('#obt-toolbar [data-cmd="help"]').focus();         // the ? button for the next case (Alt+F10 works only from the text)
    // the return target became invisible (visibility:hidden) while open -> the Notes heading
    await A.keyboard.press('Enter');
    await ev(A, () => { document.querySelector('#obt-toolbar [data-cmd="help"]').style.visibility = 'hidden'; });
    await A.keyboard.press('Escape'); a = await active(A);
    check('hidden return target -> Notes heading', a.heading, JSON.stringify(a));
    await ev(A, () => { document.querySelector('#obt-toolbar [data-cmd="help"]').style.visibility = ''; });
    // an editor-origin close, then (before any later frame) a second opening with another target closed again: focus stays on that target
    await setDoc(A, '<p>stale case</p>'); await select(A, 'stale', true, 2);
    await A.keyboard.press('Alt+Shift+K');
    const stale = await ev(A, () => new Promise((res) => {
      const d = document.getElementById('obt-shortcuts'), toggle = document.querySelector('[data-obt="toggle"]');
      // registered after the application's own 'close' listener, so it runs right AFTER the editor-origin return of the first opening
      d.addEventListener('close', () => {
        window.__obt.ref().open('chord', toggle);                           // second opening (other target) ...
        d.querySelector('.obt-ref__close').click();                         // ... closed again: its own 'close' returns to the toggle
        requestAnimationFrame(() => requestAnimationFrame(() => requestAnimationFrame(() => res({ toggle: document.activeElement === toggle, active: document.activeElement?.className }))));
      }, { once: true });
      d.dispatchEvent(new Event('cancel')); d.close();                       // (what Escape does): first close, editor-origin
    }));
    check('stale editor-origin step cannot move focus from a later target', stale.toggle, JSON.stringify(stale));
    // the editor cannot take focus back (made inert while open) -> the Notes heading
    await setDoc(A, '<p>inert case</p>'); await select(A, 'inert', true, 2);
    await A.keyboard.press('Alt+Shift+K');
    await ev(A, () => { document.getElementById('obt-editor').inert = true; });
    await A.keyboard.press('Escape'); await A.waitForTimeout(150); a = await active(A);
    check('editor inert while open -> Notes heading', a.heading, JSON.stringify(a));
    await ev(A, () => { document.getElementById('obt-editor').inert = false; });
    // remote insertion before the caret while open -> the caret stays at the same logical text
    const B = await login('admin@example.org', 'admin_password');
    await ready(B);
    await setDoc(A, '<p>alpha bravo charlie</p>');
    await B.waitForFunction(() => window.__obt.editor.getText().includes('alpha bravo'), null, { timeout: 15000 }).catch(() => fail('B did not get the doc'));
    await select(A, 'bravo', true, 2);
    await A.keyboard.press('Alt+Shift+K');
    await ev(B, () => window.__obt.editor.commands.insertContentAt(1, 'REMOTE '));
    await A.waitForFunction(() => window.__obt.editor.getText().startsWith('REMOTE '), null, { timeout: 15000 }).catch(() => fail('A did not get the remote insertion'));
    await A.keyboard.press('Escape');
    const around2 = await ev(A, () => { const e = window.__obt.editor; const f = e.state.selection.from; return [e.state.doc.textBetween(f - 2, f), e.state.doc.textBetween(f, f + 3)]; });
    check('remote insertion: caret at the same logical text', around2[0] === 'br' && around2[1] === 'avo', JSON.stringify(around2));
    a = await active(A); check('remote insertion: focus in editor', a.inEditor, JSON.stringify(a));
    // access lost while open -> the Notes heading
    await select(A, 'alpha', true, 1);
    await A.keyboard.press('Alt+Shift+K');
    await ev(A, () => window.__obt.editor.setEditable(false));
    await A.keyboard.press('Escape');
    a = await active(A); check('edit mode switched off while open (setEditable; real revocation not simulated) -> heading', a.heading, JSON.stringify(a));
    await ev(A, () => window.__obt.editor.setEditable(true));
    // narrow: 390 and 320 px -> one column, no horizontal scroll, labels wrap
    for (const w of [390, 320]) {
      await A.setViewportSize({ width: w, height: 800 }); await A.waitForTimeout(200);
      await A.locator('#obt-toolbar [data-cmd="help"]').evaluate((b) => b.click());
      const m = await ev(A, () => {
        const d = document.getElementById('obt-shortcuts'), body = d.querySelector('.obt-ref__body');
        const lefts = [...d.querySelectorAll('.obt-ref__group')].map((s) => Math.round(s.getBoundingClientRect().left));
        const ths = [...d.querySelectorAll('th[scope=row]')];
        return { open: d.open, cols: new Set(lefts).size, dScroll: d.scrollWidth - d.clientWidth, bScroll: body.scrollWidth - body.clientWidth,
          width: Math.round(d.getBoundingClientRect().width), vw: innerWidth, clipped: ths.filter((t) => t.scrollWidth > t.clientWidth + 1).length,
          headerTop: Math.round(d.querySelector('.obt-ref__header').getBoundingClientRect().top) };
      });
      check(`${w}px: one column`, m.open && m.cols === 1, JSON.stringify(m));
      check(`${w}px: no horizontal scroll`, m.dScroll <= 1 && m.bScroll <= 1, JSON.stringify(m));
      check(`${w}px: full width`, m.width >= m.vw - 1, JSON.stringify(m));
      check(`${w}px: labels wrap`, m.clipped === 0, JSON.stringify(m));
      const scrolled = await A.evaluate(() => { const b = document.querySelector('#obt-shortcuts .obt-ref__body'); b.scrollTop = 400; return b.scrollTop; });
      check(`${w}px: the body is the scroll region (it scrolled)`, scrolled > 0, String(scrolled));
      const top = await ev(A, () => Math.round(document.querySelector('#obt-shortcuts .obt-ref__close').getBoundingClientRect().top));
      check(`${w}px: Close stays reachable after scrolling`, top >= 0 && top < 80, String(top));
      if (SHOTS && w === 390) { await A.evaluate(() => { document.querySelector('#obt-shortcuts .obt-ref__body').scrollTop = 0; }); await A.waitForTimeout(300); await A.screenshot(shot('ref-editor-390.png')); }
      await A.keyboard.press('Escape');
    }
    await A.setViewportSize({ width: 1600, height: 1000 });
    // a Turbolinks visit with the dialog open: the dialog goes with the old pane; the remounted pane opens its own
    await setDoc(A, '<p>visit</p>'); await A.keyboard.press('Alt+Shift+K');
    check('before the visit: open', await dlgOpen(A));
    await ev(A, (u) => window.Turbolinks.visit(u), `/modules/${TASK}/protocols?obt_debug=1`);
    await A.waitForFunction(() => !document.getElementById('obt-shortcuts'), null, { timeout: 15000 }).catch(() => fail('dialog left behind after a Turbolinks visit'));
    await ready(A);
    await ev(A, () => { window.__obt.editor.commands.focus('end'); }); await A.waitForFunction(() => window.__obt.editor.view.hasFocus());
    await A.keyboard.press('Alt+Shift+K');
    check('after the visit: the new pane opens its own dialog', await dlgOpen(A) && (await A.locator('#obt-shortcuts').count()) === 1);
    await A.keyboard.press('Escape');

    // ================= 3. viewer: header button, reduced list; reduced motion =================
    const V = await login('obt-v23-viewer@example.invalid', 'obt_v23_viewer_password', { reducedMotion: 'reduce' });
    await V.waitForFunction(() => /Read only/.test(document.querySelector('#obt-status')?.textContent || ''), null, { timeout: 30000 }).catch(() => fail('viewer: not read only'));
    check('viewer: toolbar hidden', await V.locator('#obt-toolbar').isHidden());
    const hb = V.locator('[data-obt="shortcuts"]');
    check('viewer: header button visible', await hb.isVisible());
    check('viewer: header button attrs', (await hb.getAttribute('aria-keyshortcuts')) === 'Alt+Shift+K' && (await hb.getAttribute('aria-haspopup')) === 'dialog');
    await hb.click();
    check('viewer: opens', await dlgOpen(V));
    const vr = await rows(V);
    check('viewer: reduced list', JSON.stringify(vr) === JSON.stringify(['reference', 'referenceClose', 'protocolHelp']), JSON.stringify(vr));
    check('viewer: note', /Editing shortcuts appear when you can edit/.test(await V.locator('#obt-shortcuts').innerText()));
    check('viewer: no fade with reduced motion', (await ev(V, () => getComputedStyle(document.getElementById('obt-shortcuts')).animationName)) === 'none');
    if (SHOTS) await V.screenshot(shot('ref-viewer-1600.png'));
    await V.keyboard.press('Escape');
    a = await active(V); check('viewer: focus back on the header button', a.obt === 'shortcuts', JSON.stringify(a));
    await V.locator('[data-obt="toggle"]').focus(); await V.keyboard.press('Alt+Shift+K');
    check('viewer: chord opens', await dlgOpen(V));
    await V.keyboard.press('Escape');

    // ================= 4. macOS-emulated: ARIA names, glyphs only in visible text, Option+Shift+K (U+F8FF) =================
    const M = await login('admin@example.org', 'admin_password', { init: () => { Object.defineProperty(Navigator.prototype, 'platform', { get: () => 'MacIntel' }); } });
    await ready(M);
    const mac = await M.locator('#obt-toolbar button[aria-keyshortcuts]').evaluateAll((bs) => bs.map((b) => ({ cmd: b.dataset.cmd, aria: b.getAttribute('aria-keyshortcuts'), title: b.title })));
    info.macToolbar = mac.slice(0, 4);
    check('mac: no glyph in aria', mac.every((x) => !/[⌘⌥⇧⌃]/.test(x.aria)), JSON.stringify(mac));
    check('mac: Meta in aria', mac.find((x) => x.cmd === 'bold')?.aria === 'Meta+B');
    check('mac: glyph in title', /⌘B/.test(mac.find((x) => x.cmd === 'bold')?.title || ''));
    await M.locator('#obt-toolbar [data-cmd="insert"]').click();
    const menuAria = await M.locator('.obt-menu [aria-keyshortcuts]').evaluateAll((xs) => xs.map((x) => x.getAttribute('aria-keyshortcuts')));
    info.macMenu = menuAria;
    check('mac: menu aria without glyphs', menuAria.length >= 3 && menuAria.every((x) => !/[⌘⌥⇧⌃]/.test(x) && /^Meta\+/.test(x)), JSON.stringify(menuAria));
    await M.keyboard.press('Escape');
    await setDoc(M, '<p>mac text</p>'); await select(M, 'text', true, 1);
    const macOpen = await ev(M, () => { const e = new KeyboardEvent('keydown', { key: '', code: 'KeyK', altKey: true, shiftKey: true, bubbles: true, cancelable: true });
      Object.defineProperty(e, 'keyCode', { get: () => 75 }); window.__obt.editor.view.dom.dispatchEvent(e); return { prevented: e.defaultPrevented, open: !!document.getElementById('obt-shortcuts')?.open }; });
    check('mac: Option+Shift+K (U+F8FF) opens and is consumed', macOpen.open && macOpen.prevented, JSON.stringify(macOpen));
    const macKbd = await M.locator('#obt-shortcuts tr[data-id="reference"] td').evaluate((td) => ({ seen: [...td.querySelectorAll('[aria-hidden=true]')].map((x) => x.textContent).join(''), read: [...td.querySelectorAll('.obt-sr-only')].map((x) => x.textContent).join(' ') }));
    check('mac: glyphs hidden, words read', macKbd.seen === '⌥⇧' && macKbd.read === 'Option Shift', JSON.stringify(macKbd));
    const macA11y = await M.locator('#obt-shortcuts tr[data-id="reference"]').ariaSnapshot();
    info.macA11y = macA11y;
    check('mac: accessibility tree has the words, not the glyphs', /Option/.test(macA11y) && /Shift/.test(macA11y) && !/[⌥⇧]/.test(macA11y), macA11y);
    if (SHOTS) await M.screenshot(shot('ref-mac-1600.png'));
    await M.keyboard.press('Escape');
    check('mac: text unchanged (no U+F8FF typed)', (await ev(M, () => window.__obt.editor.getText())) === 'mac text');
  } catch (e) {
    fail(`exception: ${e.message}`);
  } finally {
    for (const c of contexts) await c.close().catch(() => {});
  }
  return { failures, info };
}
