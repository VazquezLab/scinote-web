// SPDX-License-Identifier: MPL-2.0
// Browser regressions for the fixes found in the 2026-12 agent trial (bug-test plan v2, Tier 1). Run with the Playwright MCP:
// browser_run_code_unsafe with this file as `filename`, after test/trial_fixes_browser_fixtures.rb (it writes DATA below); clean up with
// OBT_CLEANUP=1. Ordering bugs are provoked with delayed answers (page.route), not with speed. Own browser context; the admin password is
// served by route.fulfill from the local secret file and never printed. Returns { failures, info }: `failures` must be empty.
// Cases: typed dates (date-time saved, unfinished date not applied); grant-access default role; Notes @ picker "Searching…" while the
// answer is delayed; relationship search answered out of order; Owner shown on a new row at once; in-use mark / still using / finished;
// in-use panel after a date edit; upload to a Result; stock with 8 decimals in a 0-decimal column; Navigator closed from the keyboard returns focus to its opener.
async (page) => {
  const BASE = 'http://100.73.224.36:3000'   /* the app under test (this MCP script cannot read env vars) */;
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-trial-fixes.json'   /* written by the fixture */;
  const SECRETS = '/home/mvazquez/projects/scinote/.trial/secrets/'   /* holds admin_password */;
  const failures = []; const info = {};
  const fail = (m) => failures.push(m);
  const check = (name, cond, detail = '') => { if (!cond) fail(`${name}${detail ? `: ${detail}` : ''}`); };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1500, height: 950 } });
  const errors = [];
  const step = async (name, fn) => { try { await fn(); } catch (e) { fail(`${name}: exception ${e.message.split('\n')[0]}`); } };
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    await ctx.route(`${BASE}/__obt_check_pw`, (r) => r.fulfill({ path: SECRETS + 'admin_password', contentType: 'text/plain' }));
    const p = await ctx.newPage();
    p.on('pageerror', (e) => errors.push(e.message));
    await p.goto(`${BASE}/users/sign_in`, { waitUntil: 'load' });
    const d = await p.evaluate(async () => (await fetch('/__data')).json());   // (p.request bypasses the context's routes)
    await p.evaluate(async () => { document.querySelector('#user_email').value = 'admin@example.org'; document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim(); });
    await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
    if (p.url().includes('/users/sign_in')) return { failures: ['sign-in failed'] };

    await step('typed dates', async () => {
      await p.goto(`${BASE}/modules/${d.task}/protocols`, { waitUntil: 'load' }); await p.waitForTimeout(2500);
      await p.locator('[data-e2e="e2e-BT-task-details-visibilityToggle"]').click(); await p.waitForTimeout(800);
      const due = p.locator('input[aria-label="Datepicker input"]').nth(1);
      await due.click(); await due.fill('12/27/20'); await p.locator('h1').first().click(); await p.waitForTimeout(1200);
      await p.reload({ waitUntil: 'load' }); await p.waitForTimeout(2500);
      await p.locator('[data-e2e="e2e-BT-task-details-visibilityToggle"]').click(); await p.waitForTimeout(800);
      check('an unfinished date is not applied', (await p.locator('input[aria-label="Datepicker input"]').nth(1).inputValue()) === '');
      const due2 = p.locator('input[aria-label="Datepicker input"]').nth(1);
      await due2.click(); await due2.fill('03/05/2027 14:30'); await p.keyboard.press('Enter'); await p.waitForTimeout(1500);
      await p.reload({ waitUntil: 'load' }); await p.waitForTimeout(2500);
      await p.locator('[data-e2e="e2e-BT-task-details-visibilityToggle"]').click(); await p.waitForTimeout(800);
      const kept = await p.locator('input[aria-label="Datepicker input"]').nth(1).inputValue();
      check('a typed date with time is saved', kept === '03/05/2027 14:30', kept);
    });

    await step('grant access default role', async () => {
      await p.goto(`${BASE}/projects`, { waitUntil: 'load' }); await p.getByText('New project').first().waitFor(); await p.waitForTimeout(800);
      await p.getByText('New project').first().click(); await p.waitForTimeout(600);
      const m = p.locator('.modal.in'); await p.waitForTimeout(800);
      // lab rule: a new project is open to everyone in the lab unless someone unticks it (owner 2026-12-28)
      check('grant access starts ticked', await m.locator('#project_grant_access').isChecked());
      const roles = (await m.innerText()).match(/\b(User|Viewer|Owner|Technician)\b/g) || [];
      check('grant access proposes User', roles.includes('User') && !roles.includes('Viewer'), roles.join(','));
      await m.getByRole('button', { name: 'Cancel' }).click();
    });

    await step('Notes @ picker while searching', async () => {
      await p.goto(`${BASE}/modules/${d.task}/protocols`, { waitUntil: 'load' }); await p.waitForTimeout(3000);
      const ed = p.locator('#obt-editor .ProseMirror').first(); await ed.waitFor({ timeout: 15000 });
      await p.route('**/mentions/search**', async (r) => { await new Promise((res) => setTimeout(res, 1500)); await r.continue(); });
      await ed.click(); await p.keyboard.press('Control+End'); await p.keyboard.press('Enter');
      await p.keyboard.type('@QA trial bott', { delay: 25 }); await p.waitForTimeout(500);
      const during = await p.locator('#obt-mention-list').innerText().catch(() => '');
      check('picker says Searching… while the answer is pending', /Searching/.test(during) && !/No matches/.test(during), during);
      await p.waitForTimeout(2500);
      const after = await p.locator('#obt-mention-list').innerText().catch(() => '');
      check('then shows the item', after.includes('QA trial bottle'), after.slice(0, 120));
      await p.keyboard.press('Escape'); for (let i = 0; i < 15; i++) await p.keyboard.press('Backspace');
      await p.unroute('**/mentions/search**');
    });

    await step('relationship search out of order', async () => {
      await p.goto(`${BASE}/repositories/${d.inventory}?landing_page=true&row_id=${d.bottle}`, { waitUntil: 'load' }); await p.waitForTimeout(4000);
      // early (short) queries answer LATE, the last one answers first: the list must end up showing the last query's answer
      await p.route('**/rows_list**', async (r) => { const q = JSON.parse(r.request().postData() || '{}').query || ''; await new Promise((res) => setTimeout(res, q.length < 9 ? 2500 : 150)); await r.continue(); });
      await p.locator('[data-e2e="e2e-BT-itemCard-addParent"]').click(); await p.waitForTimeout(1000);
      const dlg = p.getByRole('dialog').filter({ hasText: 'Add relationship' });
      await dlg.getByText('Select inventory').click(); await p.waitForTimeout(600);
      await p.keyboard.type(d.inventory_name.slice(0, 18), { delay: 20 }); await p.waitForTimeout(1500);
      await p.getByText(d.inventory_name, { exact: true }).last().click(); await p.waitForTimeout(1200);
      await dlg.getByText('Select item').click(); await p.waitForTimeout(600);
      await p.keyboard.type(d.needle_name.split(' lot')[0], { delay: 15 }); await p.waitForTimeout(4500);
      // the dropdown's option rows only (the item card and the table behind the dialog also show these names)
      const shown = await p.evaluate(() => [...document.querySelectorAll('div.py-1\\.5.px-3')].filter((e) => e.offsetParent && !e.closest('.ag-root-wrapper')).map((e) => e.textContent.trim()));
      check('the last query\'s answer is shown (the needle, not the stale full list)', shown.some((t) => t.startsWith('QA needle')) && !shown.includes('QA trial bottle'), shown.join(' | '));
      await p.unroute('**/rows_list**');
      await p.keyboard.press('Escape'); await dlg.getByRole('button', { name: 'Cancel' }).click().catch(() => {});
    });

    await step('in use', async () => {
      await p.goto(`${BASE}/repositories/${d.inventory}?landing_page=true&row_id=${d.bottle}`, { waitUntil: 'load' }); await p.waitForTimeout(5000);
      const box = p.locator('#obt-in-use'); await box.waitFor({ timeout: 15000 });
      await box.getByRole('button', { name: 'Mark in use' }).click(); await p.waitForTimeout(300);
      check('mark asks "Make me the Owner"', (await box.innerText()).includes('Make me the Owner'));
      await box.locator('input[type=checkbox]').check(); await box.getByRole('button', { name: 'Mark in use' }).click(); await p.waitForTimeout(4000);
      const marked = (await p.locator('#obt-in-use').innerText()).replace(/\s+/g, ' ');
      check('marked: in use since today by admin', /In use since \d{4}-\d{2}-\d{2} by /.test(marked), marked);
      await p.locator('#obt-in-use').getByRole('button', { name: 'Still using' }).click(); await p.waitForTimeout(3500);
      await p.locator('#obt-in-use').getByRole('button', { name: 'Finished' }).click(); await p.waitForTimeout(300);
      check('finished asks to take 1 off', (await p.locator('#obt-in-use').innerText()).includes('take 1 off the stock (now 3 bottle)'));
      await p.locator('#obt-in-use').getByRole('button', { name: 'Finished' }).click(); await p.waitForTimeout(4500);
      const done = (await p.locator('#obt-in-use').innerText()).replace(/\s+/g, ' ');
      check('finished: stock 2, mark cleared, message kept', done.includes('Not marked in use') && done.includes('Stock is now 2 bottle'), done);
      check('history lists marked, still using, finished', /History \(3\)/.test(done), done);
    });

    await step('in-use panel follows an edit of "In use since" on the card', async () => {
      await p.goto(`${BASE}/repositories/${d.inventory}?landing_page=true&row_id=${d.bottle}`, { waitUntil: 'load' }); await p.waitForTimeout(5000);
      const box = p.locator('#obt-in-use'); await box.waitFor({ timeout: 15000 });
      await box.getByRole('button', { name: 'Mark in use' }).click(); await p.waitForTimeout(300);
      await box.getByRole('button', { name: 'Mark in use' }).click(); await p.waitForTimeout(3500);
      const side = p.locator('#repository-item-sidebar-wrapper');
      const input = side.locator('div.flex.flex-col.gap-2', { has: p.locator('div[title="In use since"]') }).first().locator('input[aria-label="Datepicker input"]');
      await input.click(); await input.fill('03/05/2027'); await p.keyboard.press('Enter'); await p.waitForTimeout(800);
      await side.locator('div[title="In use since"]').click(); await p.waitForTimeout(3000);
      const text = (await p.locator('#obt-in-use').innerText()).replace(/\s+/g, ' ');
      check('the panel shows the edited date without reopening the card (QA 5)', text.includes('In use since 2027-03-05'), text.slice(0, 120));
    });

    await step('Owner on a new row', async () => {
      await p.goto(`${BASE}/repositories/${d.inventory}`, { waitUntil: 'load' }); await p.waitForTimeout(4000);
      await p.getByText('New item', { exact: true }).first().click(); await p.waitForTimeout(1200);
      await p.locator('input[placeholder="Enter name"]').fill('QA trial new row'); await p.keyboard.press('Enter'); await p.waitForTimeout(3500);
      // the Owner cell of the new row, by the grid's column id (other list columns of the row may say "Select an option")
      const owner = await p.evaluate(() => {
        const col = [...document.querySelectorAll('.ag-header-cell')].find((h) => h.innerText.trim() === 'Owner')?.getAttribute('col-id');
        const idx = [...document.querySelectorAll('.ag-row[row-index]')].find((r) => r.innerText.includes('QA trial new row'))?.getAttribute('row-index');
        const cell = col && idx && document.querySelector(`.ag-row[row-index="${idx}"] .ag-cell[col-id="${col}"]`);
        return cell ? cell.innerText.trim() : `(no cell: col ${col}, row ${idx})`;
      });
      check('the new row shows its creator as Owner without a reload', owner === d.admin_name, owner);
    });

    await step('upload to a Result', async () => {
      await p.goto(`${BASE}/modules/${d.task}/results`, { waitUntil: 'load' }); await p.waitForTimeout(3000);
      await p.getByRole('button', { name: 'New result' }).click(); await p.waitForTimeout(2500);
      await p.getByRole('button', { name: /Insert content/ }).first().click(); await p.waitForTimeout(600);
      await p.getByText('File', { exact: true }).last().hover(); await p.waitForTimeout(600);
      const [chooser] = await Promise.all([p.waitForEvent('filechooser', { timeout: 8000 }), p.getByText(/From your PC/i).last().click()]);
      await chooser.setFiles({ name: 'qa-trial-upload.csv', mimeType: 'text/csv', buffer: Buffer.from('wavelength,abs\n260,0.5\n') });
      await p.waitForTimeout(6000);
      const body = await p.locator('body').innerText();
      check('the file attaches (no "Failed to upload")', body.includes('qa-trial-upload.csv') && !/Failed to upload/.test(body));
    });

    await step('stock with 8 decimals (column shows 0)', async () => {
      await p.goto(`${BASE}/repositories/${d.inventory}`, { waitUntil: 'load' }); await p.waitForTimeout(4000);
      const idx = await p.evaluate(() => [...document.querySelectorAll('.ag-row[row-index]')].find((r) => r.innerText.includes('QA trial reagent'))?.getAttribute('row-index'));
      await p.locator(`.ag-row[row-index="${idx}"] .ag-cell[col-id="stock"] span.cursor-pointer`).click(); await p.waitForTimeout(2000);
      const m = p.locator('.modal.in, .modal[style*="display: block"]').last();
      const amt = m.locator('[data-e2e="e2e-IF-invItems-manageStockModal-amount"]');
      await amt.fill(''); await amt.pressSequentially('4.998812345', { delay: 30 }); await p.waitForTimeout(400);
      check('the dialog keeps 8 decimals and takes no 9th', (await amt.inputValue()) === '4.99881234', await amt.inputValue());
      await m.getByRole('button', { name: 'Save stock' }).click(); await p.waitForTimeout(3000);
      const cell = await p.locator(`.ag-row[row-index="${idx}"] .ag-cell[col-id="stock"]`).innerText();
      check('the table shows the exact amount, not rounded to the column', cell.trim() === '4.99881234 mg', cell);
      await p.goto(`${BASE}/repositories/${d.inventory}?landing_page=true&row_id=${d.reagent}`, { waitUntil: 'load' }); await p.waitForTimeout(4500);
      check('the item card shows it too', (await p.locator('body').innerText()).includes('4.99881234'));
    });

    await step('Navigator close from the keyboard', async () => {
      await p.goto(`${BASE}/projects`, { waitUntil: 'load' }); await p.waitForTimeout(2500);
      const opener = p.locator('.sci--layout--navigator-open').first();
      if (await opener.isVisible().catch(() => false)) { await opener.click(); await p.waitForTimeout(800); }
      const close = p.locator('.sci-navigator-close').first(); await close.focus(); await p.keyboard.press('Enter'); await p.waitForTimeout(800);
      const focused = await p.evaluate(() => document.activeElement?.className || '');
      check('focus returns to the Open navigator control', /sci--layout--navigator-open/.test(focused), focused);
    });
  } catch (e) { fail(`exception: ${e.message.split('\n')[0]}`); } finally { await ctx.close().catch(() => {}); }
  // a script error on any page is a failure (a quote inside a Ruby heredoc once broke the item card's script)
  if (errors.length) { info.pageErrors = errors.slice(0, 5); fail(`page errors: ${errors.slice(0, 2).join(' | ')}`); }
  return { failures, info };
}
