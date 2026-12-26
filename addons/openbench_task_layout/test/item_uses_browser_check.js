// SPDX-License-Identifier: MPL-2.0
// "Used..." in Notes, "Items used", Record use, Undo in a real browser. Playwright MCP: browser_run_code_unsafe with this file as `filename`,
// after test/item_uses_browser_fixtures.rb on the disposable copy with its sync server. Returns { failures, info }: `failures` must be empty.
async (page) => {
  const BASE = 'http://127.0.0.1:3110';
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-uses-browser.json'   /* edit for your checkout (no env vars here) */;
  const SHOTS = '/tmp';
  const failures = []; const info = {}; const errors = [];
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail ? `: ${String(detail).slice(0, 300)}` : ''}`); };
  const step = async (name, fn) => { try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n').slice(0, 2).join(' ')}`); } };
  const contexts = [];
  const signIn = async (which, viewport) => {
    const ctx = await page.context().browser().newContext({ viewport }); contexts.push(ctx);
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    const p = await ctx.newPage(); p.on('pageerror', (e) => errors.push(e.message));
    await p.goto(`${BASE}/users/sign_in`); const d = await p.evaluate(async () => (await fetch('/__data')).json());
    await p.fill('input[name="user[email]"]', d[which]); await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    return [p, d];
  };
  try {
    const [p, d] = await signIn('email', { width: 1500, height: 950 });
    const url = `${BASE}/modules/${d.task}/protocols`;
    const ed = p.locator('#obt-editor [contenteditable=true]').first(), dlg = p.locator('dialog.obt-use-dialog'), list = p.locator('#obt-uses');
    const note = () => ed.innerText();
    const panel = (id) => p.evaluate(async (i) => (await fetch(`/obt/items/${i}/where_used`)).json(), id);
    const type = async (name) => { await ed.focus(); await p.keyboard.press('Control+End'); await p.keyboard.type(` @${name}`, { delay: 25 });
      const o = p.locator('#obt-mention-list [role=option]', { hasText: name }).first(); await o.waitFor({ timeout: 15000 }); return o; };
    await p.goto(url); await ed.waitFor({ timeout: 40000 }); await p.waitForTimeout(1500);

    await step('mouse: Used… with the only slot', async () => {
      const o = await type('QA Lot one'); await o.getByRole('button', { name: 'Used…' }).click();
      await dlg.locator('select').first().waitFor({ timeout: 15000 });
      await p.screenshot({ path: `${SHOTS}/use-form.png` });
      check('one slot preselected', (await dlg.locator('select').first().inputValue()) !== '');
      check('no mention inserted before Save', !(await note()).includes('used'));
      await dlg.getByRole('button', { name: 'Save' }).click(); await dlg.waitFor({ state: 'detached' });
      await p.waitForTimeout(800);
      const n = await note(); check('chip and text in place of the typed name', /@QA Lot one slot\s*\(used 1 vial, QA LN2 box A3\)/.test(n) && !n.includes('@QA Lot one\n'), n);
      check('exactly one chip', (await p.locator('#obt-editor .obt-mention').count()) === 1);
      await list.getByText('used 1 vial, QA LN2 box A3').waitFor({ timeout: 10000 });
    });
    await step('keyboard: Shift+Enter, two slots, cancel', async () => {
      await type('QA Lot two'); await p.keyboard.press('Shift+Enter'); await dlg.locator('select').first().waitFor({ timeout: 15000 });
      check('several slots: none preselected', (await dlg.locator('select').first().inputValue()) === '');
      await dlg.getByRole('button', { name: 'Save' }).click(); check('Save needs the choice', await dlg.isVisible());
      await p.keyboard.press('Escape'); await dlg.waitFor({ state: 'detached' });
      check('cancel keeps the typed text', (await note()).includes('@QA Lot two'));
      check('cancel records nothing', (await panel(d.two)).used.total === 0);
    });
    await step('colleague types above while the form is open', async () => {
      const [q] = await signIn('email2', { width: 1500, height: 950 }); await q.goto(url);
      const ed2 = q.locator('#obt-editor [contenteditable=true]').first(); await ed2.waitFor({ timeout: 40000 }); await q.waitForTimeout(1500);
      await p.keyboard.press('Control+End'); await p.keyboard.press('Enter'); await type('QA Lot two'); await p.keyboard.press('Shift+Enter'); await dlg.locator('select').first().waitFor();
      await ed2.focus(); await q.keyboard.press('Control+Home'); await q.keyboard.type('Typed above. ', { delay: 30 }); await p.waitForTimeout(1500);
      await dlg.locator('input[type=number]').fill('2'); await dlg.locator('select').nth(1).waitFor();
      await dlg.locator('select').nth(0).selectOption({ label: 'QA LN2 box B1' }); await dlg.locator('select').nth(1).selectOption('unknown');
      let sent = 0; await p.route('**/uses', async (r) => { if (r.request().method() !== 'POST') return r.continue(); sent += 1; if (sent === 1) { await r.fetch(); return r.abort(); } return r.continue(); });
      await dlg.getByRole('button', { name: 'Save' }).click(); await dlg.getByRole('button', { name: 'Retry' }).waitFor({ timeout: 10000 });
      await dlg.getByRole('button', { name: 'Retry' }).click(); await dlg.waitFor({ state: 'detached' }); await p.unroute('**/uses'); await p.waitForTimeout(800);
      const n = await note(); info.note = n;
      check('text at the right place', /Typed above\. First line/.test(n) && /@QA Lot two slots\s*\(used 2 vials, QA LN2 box B1, 1 slot not known\)/.test(n), n);
      const got = await panel(d.two); check('answer lost, then Retry: one use', got.used.total === 1 && sent === 2, JSON.stringify(got.used));
      await q.waitForTimeout(1500); check('the colleague sees it', (await ed2.innerText()).includes('used 2 vials'));
      check('box warning on the card', got.warning === null || /boxes show/.test(got.warning), got.warning); info.warning = got.warning;
    });
    await step('Record use from the task, Insert into Notes', async () => {
      await list.getByRole('button', { name: 'Record use' }).click(); await dlg.locator('input[type=search]').fill('QA Buffer');
      await dlg.getByText('QA Buffer tube').click(); await dlg.getByRole('button', { name: 'Next' }).click();
      await dlg.locator('input[type=number]').waitFor(); await dlg.locator('input[type=number]').fill('2.5');
      check('no slot asked before it is empty', !(await dlg.getByText('Slot to free').isVisible())); await dlg.getByLabel('The container is now empty').check(); check('slot to free offered', await dlg.getByText('Slot to free').isVisible());
      await dlg.getByLabel('Sent to someone else').check(); await dlg.getByLabel('Recipient').fill('Partner lab');
      await dlg.getByRole('button', { name: 'Save' }).click(); await dlg.waitFor({ state: 'detached' });
      const row = list.locator('li', { hasText: 'QA Buffer tube' }).first(); await row.getByText('sent to Partner lab').waitFor();
      await row.getByRole('button', { name: 'Insert into Notes' }).click(); await p.waitForTimeout(800);
      check('inserted', (await note()).includes('used 2.5 mL, container empty'), await note());
      await p.screenshot({ path: `${SHOTS}/items-used.png`, fullPage: true });
    });
    await step('Undo into another slot', async () => {
      await list.locator('li', { hasText: 'QA Buffer tube' }).first().getByRole('button', { name: 'Undo' }).click();
      await dlg.getByLabel('Why').selectOption('returned'); await dlg.getByLabel('The container is now').selectOption(`box:${d.box}`);
      await dlg.locator('select').nth(2).locator('option', { hasText: 'QA LN2 box J10' }).waitFor({ state: 'attached' }); await dlg.locator('select').nth(2).selectOption({ label: 'QA LN2 box J10' });
      await p.screenshot({ path: `${SHOTS}/undo-form.png` });
      await dlg.getByRole('button', { name: 'Undo', exact: true }).click(); await dlg.waitFor({ state: 'detached' });
      const row = list.locator('li', { hasText: 'QA Buffer tube' }).first(); await row.getByText('went back unused').waitFor();
      check('undone line has no actions', (await row.getByRole('button').count()) === 0, await row.innerText()); check('new place shown', (await row.innerText()).includes('QA LN2 box J10'));
    });
    await step('people rows and plain Enter', async () => {
      await type('QA Colleague'); check('no Used… for people', (await p.locator('#obt-mention-list [role=option]', { hasText: 'QA Colleague' }).first().getByRole('button').count()) === 0);
      await p.keyboard.press('Shift+Enter'); await p.waitForTimeout(500); check('Shift+Enter on a person opens no form', (await dlg.count()) === 0);
      await type('QA Lot one'); await p.keyboard.press('Enter'); await p.waitForTimeout(500);
      check('Enter still just mentions', (await dlg.count()) === 0 && (await panel(d.one)).used.total === 1);
    });
    await step("Consume lowered for a boxed item: where is it now?", async () => {
      await p.goto(`${BASE}/modules/${d.task}/repositories`);
      await p.locator('#assignedItems h3').first().waitFor({ timeout: 30000 }); await p.getByText('Expand All').click();
      await p.getByText('QA Returned lot').first().waitFor({ timeout: 20000 });
      const cell = p.locator('.ag-row .text-sn-blue', { hasText: /^\s*4 vial\s*$/ }); await cell.click();
      const m = p.locator('.modal.in, .modal.show').first(); const amount = m.locator('input').first(); await amount.waitFor(); await amount.fill('2'); await m.locator('input').nth(1).fill('not thawed');
      await m.getByRole('button', { name: 'Save' }).click(); await dlg.locator('select').first().waitFor({ timeout: 15000 });
      check('no error message behind the form', (await p.getByText(/went wrong/i).count()) === 0); check('comment taken over', (await dlg.getByLabel('Comment').inputValue()) === 'not thawed');
      await dlg.locator('label', { hasText: 'Container 1 is now' }).locator('select').selectOption('kept'); await dlg.locator('label', { hasText: 'Container 2 is now' }).locator('select').selectOption(`box:${d.box}`);
      const slots = dlg.locator('label:visible', { hasText: /^Slot/ }); check('Slot only for the container that needs it', (await slots.count()) === 1, await slots.count()); const slot = slots.locator('select'); await slot.locator('option', { hasText: 'QA LN2 box H8' }).waitFor({ state: 'attached' }); await slot.selectOption({ label: 'QA LN2 box H8' });
      await p.screenshot({ path: `${SHOTS}/where-now.png` });
      await dlg.getByRole('button', { name: 'Save' }).click(); await dlg.waitFor({ state: 'detached' }); await p.locator('.ag-row', { hasText: '6.00 vial' }).first().waitFor({ timeout: 15000 });
      await p.waitForTimeout(1000); check('the list is still there', await p.locator('#assignedItems h3').first().isVisible() && await p.locator('.ag-row .text-sn-blue', { hasText: /^\s*2 vial\s*$/ }).last().isVisible());
      await p.screenshot({ path: `${SHOTS}/after-return.png` });
    });
    await step('Notes-only window, narrow', async () => {
      const w = await p.context().newPage(); w.on('pageerror', (e) => errors.push(e.message)); await w.setViewportSize({ width: 375, height: 700 }); await w.goto(`${url}?obt_popout=notes`);
      const e2 = w.locator('#obt-editor [contenteditable=true]').first(); await e2.waitFor({ timeout: 40000 }); await w.waitForTimeout(1500);
      check('list hidden there', !(await w.locator('#obt-uses').isVisible()));
      await e2.focus(); await w.keyboard.press('Control+End'); await w.keyboard.type(' @QA Lot one', { delay: 25 }); await w.locator('#obt-mention-list [role=option]', { hasText: 'QA Lot one' }).first().waitFor();
      await w.keyboard.press('Shift+Enter'); const dd = w.locator('dialog.obt-use-dialog'); await dd.locator('select').first().waitFor({ timeout: 15000 });
      const b = await dd.boundingBox(); check('form fits 375 px', b.x >= 0 && b.x + b.width <= 375, JSON.stringify(b)); await w.screenshot({ path: `${SHOTS}/use-narrow.png` });
      // answer lost: Cancel only after a question, then the list with the saved use is shown here too
      await w.route('**/uses', async (r) => { if (r.request().method() !== 'POST') return r.continue(); await r.fetch(); return r.abort(); });
      await dd.getByRole('button', { name: 'Save' }).click(); await dd.getByRole('button', { name: 'Retry' }).waitFor({ timeout: 10000 }); await w.unroute('**/uses');
      const asked = []; w.on('dialog', (x) => { asked.push(x.message()); return asked.length === 1 ? x.dismiss() : x.accept(); });
      await dd.getByRole('button', { name: 'Cancel' }).click(); check('stays open when told to', await dd.isVisible()); await dd.getByRole('button', { name: 'Cancel' }).click(); await dd.waitFor({ state: 'detached' });
      check('asked before closing', asked.length === 2 && /may already be saved/.test(asked[0]), asked.join('|')); await w.locator('#obt-uses').getByText('not from a box').first().waitFor({ timeout: 10000 });
      await e2.focus(); await w.keyboard.press('Control+End'); await w.keyboard.press('Enter'); await w.keyboard.type(' @QA Lot one', { delay: 25 }); await w.locator('#obt-mention-list [role=option]', { hasText: 'QA Lot one' }).first().waitFor(); await w.keyboard.press('Shift+Enter'); await dd.locator('select').first().waitFor({ timeout: 15000 });
      await dd.getByRole('button', { name: 'Save' }).click(); await dd.waitFor({ state: 'detached' }); await w.waitForTimeout(800); check('recorded there too', (await e2.innerText()).includes('not from a box'), await e2.innerText()); await w.close();
    });
    check('no script error', errors.length === 0, errors.slice(0, 3).join(' ; '));
  } finally { for (const c of contexts) await c.close(); }
  return { failures, info };
}
