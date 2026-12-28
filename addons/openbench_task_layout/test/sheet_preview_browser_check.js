// SPDX-License-Identifier: MPL-2.0
// Spreadsheet preview in the file viewer, in a real browser. Playwright MCP: browser_run_code_unsafe with this file as `filename`,
// after .trial/bin/guards-browser.sh start addons/openbench_task_layout/test/sheet_preview_browser_fixtures.rb (disposable copy).
// Cases: a CSV opens as a grid with its header row and values; numeric sort; header toggle; XLSX sheet tabs (a label/value sheet gets
// no header row, long values shown whole); a PNG keeps core's image
// preview; the gallery arrow moves to another file and the grid follows; closing the modal leaves no grid behind.
// Returns { failures, info }: `failures` must be empty.
async (page) => {
  const BASE = 'http://127.0.0.1:3110';
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-sheet-browser.json'   /* edit for your checkout (no env vars here) */;
  const failures = []; const info = {}; const errors = [];
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail ? `: ${String(detail).slice(0, 300)}` : ''}`); };
  const step = async (name, fn) => { try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n').slice(0, 2).join(' ')}`); } };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1500, height: 950 } });
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    const p = await ctx.newPage(); p.on('pageerror', (e) => errors.push(e.message));
    await p.goto(`${BASE}/users/sign_in`); const d = await p.evaluate(async () => (await fetch('/__data')).json());
    await p.fill('input[name="user[email]"]', d.email); await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    await p.goto(`${BASE}/modules/${d.task}/results`, { waitUntil: 'load' }); await p.waitForTimeout(4000);
    const modal = p.locator('#filePreviewModal');
    // as a user does: hover the thumbnail, then click the file name its overlay shows
    const open = async (id) => {
      await p.locator('.attachment-container', { has: p.locator(`a.file-preview-link[data-id="${id}"]`) }).first().hover({ position: { x: 20, y: 20 } });
      await p.waitForTimeout(400);
      await p.locator(`.hovered-thumbnail a.file-preview-link[data-id="${id}"]`).click(); await p.waitForTimeout(3500);
    };
    const headers = () => modal.locator('.ag-header-cell-text').allInnerTexts();
    const column = (i) => modal.evaluate((m, col) => [...m.querySelectorAll(`.ag-center-cols-container .ag-row`)]
      .sort((a, b) => Number(a.getAttribute('row-index')) - Number(b.getAttribute('row-index')))
      .map((r) => r.querySelector(`[col-id="${col}"]`)?.textContent.trim()), `c${i}`);

    await step('CSV grid', async () => {
      await open(d.csv);
      check('the grid replaces the file icon', await modal.locator('.obt-sheet .ag-root').count() === 1);
      const h = await headers();
      check('first row used as headers', h.includes('Sample') && h.includes('Conc (ng/uL)'), h.join('|'));
      check('values shown', (await column(0)).join('|') === 'D0101 A-PIC r1|D0102 A-PIC r1|D0104 A-PIC r1', (await column(0)).join('|'));
      await modal.locator('.ag-header-cell', { hasText: 'Conc (ng/uL)' }).locator('.ag-header-cell-label').click(); await p.waitForTimeout(500);
      check('numeric sort (9.5 < 101 < 1000.25, not text order)', (await column(1)).join('|') === '9.5|101.0|1000.25', (await column(1)).join('|'));
      await modal.getByText('First row is a header').click(); await p.waitForTimeout(500);
      const h2 = await headers();
      check('header toggle: letters as headers, the header row becomes data', h2.includes('A') && h2.includes('B') && (await column(0)).includes('Sample'), h2.join('|'));
      check('download link still there', await modal.locator('.file-download-link').count() === 1);
    });

    await step('gallery moves to the next file and the grid follows', async () => {
      // the CSV may be first or last among the Result's files: use whichever arrow it has
      const arrow = modal.locator('.gallery-switcher').first();
      check('the viewer shows gallery arrows', await arrow.count() === 1);
      if (await arrow.count() === 0) return;
      await arrow.click(); await p.waitForTimeout(3500);
      const name = (await modal.locator('.modal-header .file-name').innerText()).trim();
      info.afterNext = name;
      const grids = await modal.locator('.obt-sheet').count();
      if (/\.png$/i.test(name)) check('a PNG after a CSV: no grid left', grids === 0, grids);
      else check('another spreadsheet: one grid', grids === 1, grids);
    });

    await step('XLSX sheet tabs', async () => {
      await p.keyboard.press('Escape'); await p.waitForTimeout(800);
      await open(d.xlsx);
      const tabs = await modal.locator('.obt-sheet__tab').allInnerTexts();
      check('three sheet tabs', tabs.join('|') === 'Qubit|UV-vis|Run info', tabs.join('|'));
      check('first sheet values', (await column(1)).join('|') === '12.5', (await column(1)).join('|'));
      await modal.locator('.obt-sheet__tab', { hasText: 'UV-vis' }).click(); await p.waitForTimeout(2000);
      const h = await headers();
      check('second sheet shown', h.includes('Well') && (await column(0)).join('|') === 'B7' && (await column(1)).join('|') === '0.75', `${h.join('|')} / ${(await column(1)).join('|')}`);
      // a sheet of label/value pairs: its first row stays a row, and a long value is shown whole (QA 7)
      await modal.locator('.obt-sheet__tab', { hasText: 'Run info' }).click(); await p.waitForTimeout(2000);
      check('label/value sheet: no header row guessed', !(await modal.locator('.obt-sheet__toggle input').isChecked()) && (await column(0)).join('|') === 'Instrument|Run date',
            (await column(0)).join('|'));
      const cut = await modal.evaluate((m) => { const c = [...m.querySelectorAll('.ag-cell')].find((x) => x.textContent.includes('long model name')); return c ? c.scrollWidth > c.clientWidth + 1 : 'no cell'; });
      check('a long value is not cut off', cut === false, cut);
    });

    await step('PNG keeps core\'s image preview', async () => {
      await p.keyboard.press('Escape'); await p.waitForTimeout(800);
      await open(d.png);
      check('no grid for an image', await modal.locator('.obt-sheet').count() === 0);
      check('core\'s image preview is there', await modal.locator('.file-preview-container img.asset-image').count() === 1);
    });

    await step('closing the modal', async () => {
      await p.keyboard.press('Escape'); await p.waitForTimeout(800);
      await open(d.csv);
      await p.keyboard.press('Escape'); await p.waitForTimeout(800);
      check('modal closed', !(await modal.isVisible()));
    });
  } catch (e) { failures.push(`exception: ${e.message.split('\n')[0]}`); } finally { await ctx.close().catch(() => {}); }
  if (errors.length) { info.pageErrors = errors.slice(0, 5); failures.push(`page errors: ${errors.slice(0, 2).join(' | ')}`); }
  return { failures, info };
}
