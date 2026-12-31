// SPDX-License-Identifier: MPL-2.0
// Inventory table headers and column descriptions in a real browser (core change, owner 2026-12-29). Playwright MCP:
// browser_run_code_unsafe with this file as `filename`, after
// .trial/bin/guards-browser.sh start addons/openbench_task_layout/test/column_headers_browser_fixtures.rb (disposable copy).
// Cases: Item ID hidden by default; a long underscored header is shown whole (wrapped, not cut); hover text "Name — description";
// "i" button only on described columns, opens the description by click and by keyboard, closes with Escape, never sorts; values wrap
// in a column with "Wrap long values" and stay on one line in one without (control); Manage columns: showing Item ID survives a
// reload (saved state wins); a description typed in the dialog appears on the header. Returns { failures, info }.
async (page) => {
  const BASE = 'http://127.0.0.1:3110';
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-column-headers.json';
  const failures = []; const info = {}; const errors = [];
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail !== '' ? `: ${String(JSON.stringify(detail)).slice(0, 300)}` : ''}`); };
  const step = async (name, fn) => { try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n').slice(0, 2).join(' ')}`); } };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1280, height: 900 } });
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    const p = await ctx.newPage(); p.on('pageerror', (e) => errors.push(e.message));
    await p.goto(`${BASE}/users/sign_in`); const d = await p.evaluate(async () => (await fetch('/__data')).json());
    await p.fill('input[name="user[email]"]', d.email); await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    const open = async () => {
      await p.goto(`${BASE}/repositories/${d.repo}`, { waitUntil: 'load' });
      await p.locator(`.ag-header-cell[col-id="col_${d.species}"]`).waitFor({ timeout: 30000 }); await p.waitForTimeout(2500);
    };
    const header = (id) => p.locator(`.ag-header-cell[col-id="${id}"]`);
    await open();

    await step('Item ID hidden by default', async () => {
      check('no Item ID column for a user without a saved layout', await header('code').count() === 0);
    });

    await step('long header shown whole', async () => {
      const m = await header(`col_${d.long}`).locator('.obt-header-wrap').evaluate((el) => ({
        text: el.textContent, title: el.getAttribute('title'), overflow: el.scrollWidth > el.clientWidth + 1, lines: Math.round(el.getBoundingClientRect().height / parseFloat(getComputedStyle(el).lineHeight || 16))
      }));
      info.longHeader = m;
      check('the label holds the full name (unchanged text)', m.text === 'Bacterial_Resistance_Marker_For_Selection', m.text);
      check('nothing is cut off (no horizontal overflow)', !m.overflow, m);
      check('the name wraps onto more than one line', m.lines >= 2, m);
      check('hover text is "Name — description"', m.title === 'Bacterial_Resistance_Marker_For_Selection — Antibiotic the plasmid resists (for plates). [bad](javascript:alert(1)) <img src=x onerror=alert(2)>', m.title);
    });

    await step('no header anywhere is cut off or split inside a word', async () => {
      const all = await p.evaluate(() => [...document.querySelectorAll('.obt-header-wrap')].map((el) => {
        const span = el.querySelector('span');
        // each word (split at spaces and after underscores) must sit on one line: its own range has a single line box
        const words = []; const text = span.firstChild ? span.textContent : '';
        const walker = document.createTreeWalker(span, NodeFilter.SHOW_TEXT); let node; let splitWord = null;
        while ((node = walker.nextNode())) {
          const re = /[^\s_]+_?/g; let m;
          while ((m = re.exec(node.textContent))) {
            const r = document.createRange(); r.setStart(node, m.index); r.setEnd(node, m.index + m[0].length);
            const tops = new Set([...r.getClientRects()].map((x) => Math.round(x.top)));
            if (tops.size > 1) splitWord = m[0];
            words.push(m[0]);
          }
        }
        return { text, overflow: el.scrollWidth > el.clientWidth + 1, splitWord };
      }));
      info.headers = all.length;
      const bad = all.filter((h) => h.overflow || h.splitWord);
      check('every inventory header shows whole words, none clipped', bad.length === 0, bad);
    });

    await step('"i" button and popover', async () => {
      check('described columns have an "i" button', await header(`col_${d.species}`).locator('.obt-header-info').count() === 1);
      check('a column without a description has none', await header(`col_${d.plain}`).locator('.obt-header-info').count() === 0);
      const sortBefore = await header(`col_${d.species}`).getAttribute('aria-sort');
      await header(`col_${d.species}`).locator('.obt-header-info').click(); await p.waitForTimeout(400);
      const pop = p.locator('[data-e2e="e2e-TX-tableHeader-description"]');
      check('click opens the description', await pop.isVisible() && (await pop.innerText()).includes('Species as identified in the field.'));
      const link = pop.locator('a');
      check('an https link in the description is a real link (new tab, noopener)', await link.count() === 1 &&
            (await link.getAttribute('href')) === 'https://www.ncbi.nlm.nih.gov/taxonomy' && (await link.getAttribute('target')) === '_blank' &&
            /noopener/.test(await link.getAttribute('rel') || '') && (await link.innerText()) === 'NCBI Taxonomy', await pop.innerHTML());
      const nativeTitle = await header(`col_${d.species}`).locator('[title]').first().getAttribute('title');
      check('the native hover text shows the link as "name (address)"', (nativeTitle || '').includes('NCBI Taxonomy (https://www.ncbi.nlm.nih.gov/taxonomy)'), nativeTitle);
      await pop.locator('div').last().click({ position: { x: 2, y: 2 } }); await p.waitForTimeout(300);
      check('clicking inside the popover keeps it open (so the link can be followed)', await pop.isVisible());
      check('clicking "i" does not sort the column', (await header(`col_${d.species}`).getAttribute('aria-sort')) === sortBefore, [sortBefore]);
      await p.keyboard.press('Escape'); await p.waitForTimeout(200);
      await p.mouse.click(5, 5); await p.waitForTimeout(300);
      check('the popover closes', await pop.count() === 0);
      await header(`col_${d.long}`).locator('.obt-header-info').focus(); await p.keyboard.press('Enter'); await p.waitForTimeout(300);
      check('keyboard (focus + Enter) opens it', await pop.isVisible() && (await pop.innerText()).includes('Antibiotic the plasmid resists'));
      check('a javascript: link and HTML stay inert text (no <a>, no <img>)', await pop.locator('a, img').count() === 0 &&
            (await pop.innerText()).includes('[bad](javascript:alert(1)) <img src=x onerror=alert(2)>'), await pop.innerHTML());
      const described = await header(`col_${d.long}`).locator('.obt-header-info').getAttribute('aria-describedby');
      check('the button is linked to the text for screen readers', !!described && await p.locator(`#${described}`).count() === 1, described);
      await p.keyboard.press('Escape'); await p.waitForTimeout(300);
      check('Escape closes it', await pop.count() === 0);
    });

    await step('values wrap only where asked', async () => {
      await header(`col_${d.plain}`).scrollIntoViewIfNeeded(); await p.waitForTimeout(500);
      const row = p.locator('.ag-center-cols-container .ag-row[row-index="0"]');
      const m = await row.evaluate((r, ids) => {
        const span = (id) => r.querySelector(`.ag-cell[col-id="col_${id}"] span.cursor-pointer`); // the text, not AG Grid's wrapper span
        const w = span(ids.wraptext); const n = span(ids.plain);
        const lh = (el) => parseFloat(getComputedStyle(el).lineHeight) || 20;
        return { rowHeight: r.getBoundingClientRect().height, wrapLines: w ? Math.round(w.getBoundingClientRect().height / lh(w)) : null,
                 plainLines: n ? Math.round(n.getBoundingClientRect().height / lh(n)) : null, plainTruncated: n ? n.classList.contains('truncate') : null };
      }, { wraptext: d.wraptext, plain: d.plain });
      info.wrap = m;
      check('the row grows for wrapped values (taller than the default 40 px)', m.rowHeight > 44, m);
      check('the wrapped text column shows the value on several lines', m.wrapLines >= 2, m);
      check('the column without wrap keeps one line, clipped (control)', m.plainLines === 1 && m.plainTruncated === true, m);
      const listLabel = await row.locator(`.ag-cell[col-id="col_${d.species}"]`).evaluate((c) => {
        const el = [...c.querySelectorAll('div')].find((x) => x.textContent.trim().startsWith('Myotis lucifugus lucifugus') && x.children.length === 0);
        return el ? { cut: el.scrollWidth > el.clientWidth + 1, h: el.getBoundingClientRect().height } : null;
      });
      check('the list value (Species) is shown whole', listLabel && !listLabel.cut && listLabel.h > 20, listLabel);
      // normal line spacing in wrapped cells (not the row's 40 px line height), chevron level with the first line, nothing clipped
      const spacing = await row.evaluate((r, ids) => {
        const lh = (el) => { const cs = getComputedStyle(el); return { lh: parseFloat(cs.lineHeight) || 0, fs: parseFloat(cs.fontSize) || 0 }; };
        const text = r.querySelector(`.ag-cell[col-id="col_${ids.wraptext}"] span.cursor-pointer`);
        const cell = r.querySelector(`.ag-cell[col-id="col_${ids.species}"]`);
        const label = [...cell.querySelectorAll('div')].find((x) => x.textContent.trim().startsWith('Myotis lucifugus lucifugus') && x.children.length === 0);
        const chevron = cell.querySelector('i.sn-icon-down, i.sn-icon-close');
        const lr = label.getBoundingClientRect(); const cr = cell.getBoundingClientRect(); const ch = chevron ? chevron.getBoundingClientRect() : null;
        return { text: lh(text), label: lh(label), labelTop: lr.top - cr.top, labelBottomGap: cr.bottom - lr.bottom,
                 chevronOffset: ch ? Math.abs((ch.top + ch.height / 2) - (lr.top + lh(label).lh / 2)) : null };
      }, { wraptext: d.wraptext, species: d.species });
      info.spacing = spacing;
      check('wrapped text uses normal line spacing (line box < 1.8 x font size)', spacing.text.lh > 0 && spacing.text.lh < 1.8 * spacing.text.fs, spacing.text);
      check('the wrapped Species label too', spacing.label.lh > 0 && spacing.label.lh < 1.8 * spacing.label.fs, spacing.label);
      check('the Species label is not clipped at the top or bottom of its cell', spacing.labelTop >= 0 && spacing.labelBottomGap >= 0, spacing);
      check('the chevron sits level with the first line of the Species value', spacing.chevronOffset !== null && spacing.chevronOffset <= 6, spacing);
    });

    await step('minimum width: first view, dragging narrower, an older narrower saved width', async () => {
      const width = async (id) => { await header(`col_${id}`).scrollIntoViewIfNeeded(); return Math.round((await header(`col_${id}`).boundingBox()).width); };
      const drag = async (id, dx) => {
        await header(`col_${id}`).scrollIntoViewIfNeeded();
        const h = await header(`col_${id}`).locator('.ag-header-cell-resize').boundingBox();
        await p.mouse.move(h.x + h.width / 2, h.y + h.height / 2); await p.mouse.down();
        await p.mouse.move(h.x + dx, h.y + h.height / 2, { steps: 12 }); await p.mouse.up(); await p.waitForTimeout(1500);
      };
      const w0 = await width(d.wide);
      check('a column with width 400 is at least 400 px on first view (no saved state)', w0 >= 400, w0);
      const lines = await p.locator(`.ag-row[row-index="0"] .ag-cell[col-id="col_${d.wide}"] span.cursor-pointer`).evaluate((el) => el.classList.contains('truncate'));
      check('and stays on one line (wrap off)', lines === true, lines);
      await drag(d.wide, -300);
      const w1 = await width(d.wide);
      check('dragging it narrower stops at 400 px', w1 >= 400, w1);
      await drag(d.later, -200);
      const narrow = await width(d.later);
      await open();
      const w2 = await width(d.wide);
      check('after a reload (saved state) it is still at least 400 px', w2 >= 400, w2);
      check('the other column kept its narrower saved width', Math.abs((await width(d.later)) - narrow) <= 3, [narrow]);
      await p.locator('[data-e2e="e2e-BT-topToolbar-manageColumns"]').click(); await p.waitForTimeout(1200);
      await p.locator(`[data-e2e="e2e-TX-manageColumnsModal-col_${d.later}-columnName"]`).hover();
      await p.locator(`[data-e2e="e2e-BT-manageColumnsModal-col_${d.later}-edit"]`).click({ force: true }); await p.waitForTimeout(800);
      await p.locator('[data-e2e="e2e-IF-manageColumns-width"]').fill('380');
      await p.locator('[data-e2e="e2e-BT-invItems-manageColumns-save"]').click(); await p.waitForTimeout(2500);
      await open();
      const w3 = await width(d.later);
      check('a minimum width set in the dialog beats an older, narrower saved width', narrow < 380 && w3 >= 380, [narrow, w3]);
    });

    await step('Manage columns: edit a description, then show Item ID', async () => {
      await p.locator('[data-e2e="e2e-BT-topToolbar-manageColumns"]').click(); await p.waitForTimeout(1200);
      // the edit icon shows on hover of its row in the list
      await p.locator(`[data-e2e="e2e-TX-manageColumnsModal-col_${d.plain}-columnName"]`).hover();
      await p.locator(`[data-e2e="e2e-BT-manageColumnsModal-col_${d.plain}-edit"]`).click({ force: true }); await p.waitForTimeout(800);
      await p.locator('[data-e2e="e2e-IF-manageColumns-description"]').fill('Free-text notes; one line.');
      await p.locator('[data-e2e="e2e-BT-invItems-manageColumns-save"]').click(); await p.waitForTimeout(2500);
      await open();
      await header(`col_${d.plain}`).scrollIntoViewIfNeeded(); await p.waitForTimeout(400);
      const t = await header(`col_${d.plain}`).locator('.obt-header-wrap').getAttribute('title');
      check('the description typed in the dialog is on the header', t === 'Plain_Notes — Free-text notes; one line.', t);
      check('and gives the column an "i" button', await header(`col_${d.plain}`).locator('.obt-header-info').count() === 1);
      await p.locator('[data-e2e="e2e-BT-topToolbar-manageColumns"]').click(); await p.waitForTimeout(1200);
      await p.locator('[data-e2e="e2e-BT-manageColumnsModal-code-show"]').click(); await p.waitForTimeout(1500);
      await open();
      check('Item ID shown by the user stays shown after a reload (saved state wins)', await header('code').count() === 1);
    });
  } catch (e) { failures.push(`exception: ${e.message.split('\n')[0]}`); } finally { await ctx.close().catch(() => {}); }
  if (errors.length) { info.pageErrors = errors.slice(0, 5); failures.push(`page errors: ${errors.slice(0, 2).join(' | ')}`); }
  return { failures, info };
}
