// SPDX-License-Identifier: MPL-2.0
// "Where used" panel, links to mentions and clickable chips in a real browser. Playwright MCP: browser_run_code_unsafe with this file as
// `filename`, after test/item_mentions_browser_fixtures.rb on the disposable copy (guards.sh KEEP=1) and its own sync server.
// The fixtures' JSON file (sign-in, ids) is read through route.fulfill. Returns { failures, info }: `failures` must be empty.
async (page) => {
  const BASE = 'http://127.0.0.1:3110';
  const DATA = '/home/mvazquez/projects/scinote/tmp/obt-mentions-browser.json'   /* edit for your checkout (no env vars here) */;
  const failures = []; const info = {};
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail ? `: ${detail}` : ''}`); };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1500, height: 900 } });
  const errors = [];
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
    // every outline ever set, with where it was at that moment (it is removed again after 4 s, which a slow page load can outlast)
    await ctx.addInitScript(() => {
      window.__marks = [];
      new MutationObserver((all) => all.forEach(({ target: e }) => {
        if (!e.style?.outline.includes('3px') || window.__marks.some((m) => m.e === e)) return;
        const m = { e }; window.__marks.push(m);
        setTimeout(() => { const b = e.getBoundingClientRect(), box = e.closest('.content__text-container');
          m.at = { box: (box?.dataset.e2e || '').replace(/.*textElement/, ''), pane: e.closest('#obt-editor, #obt-fallback')?.id || null,
            visible: b.top >= 0 && b.bottom <= innerHeight, cls: e.className }; }, 300);
      })).observe(document, { subtree: true, attributes: true, attributeFilter: ['style'] });
    });
    const p = await ctx.newPage();
    const watch = (x) => x.on('pageerror', (e) => errors.push(`${e.message} @ ${x.url().replace(BASE, '')}`));
    watch(p);
    await p.goto(`${BASE}/users/sign_in`);
    const d = await p.evaluate(async () => (await fetch('/__data')).json());
    await p.fill('input[name="user[email]"]', d.email); await p.fill('input[name="user[password]"]', d.password);
    await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    const landing = (row) => `${BASE}/repositories/${d.repo}?landing_page=true&row_id=${row}`;
    const panel = p.locator('#obt-item-panel');
    const ready = async () => { await panel.getByText(/^Mentioned \(/).waitFor({ timeout: 20000 }); };
    const step = async (name, fn) => { try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n')[0]}`); } };

    await step('panel', async () => {
      await p.goto(landing(d.a)); await ready();
      const text = await panel.innerText(); info.panel = text.slice(0, 900);
      check('headings and counts', /Used \(1\)/.test(text) && /Assigned \(0\)/.test(text) && /Mentioned \([78]\)/.test(text), text.slice(0, 200));
      check('amount', /used 1 vial/.test(text));
      const color = (l) => l.evaluate((e) => getComputedStyle(e).color);
      check('archived is red, with the word', (await color(panel.locator('a', { hasText: '(text archived)' }))) === 'rgb(180, 35, 24)');
      const gone = panel.locator('summary', { hasText: 'deleted)' });
      check('deleted is red, with the word', (await color(gone)) === 'rgb(180, 35, 24)');
      await gone.click();
      check('deleted line opens its box', await panel.getByText(/^Deleted: .*(unknown|\d)/).isVisible() && await panel.getByText('Open the task').isVisible());
      check('nothing to write in; only the Monitor switch', (await panel.locator('textarea, select, form, input:not([type=checkbox])').count()) === 0 && (await panel.locator('input[type=checkbox]').count()) === 1);
      const sw = panel.getByLabel('Monitor stock'); check('switch is on by default', await sw.isChecked()); await sw.uncheck(); await panel.getByText('No alert, no weekly check').waitFor(); await p.goto(landing(d.a)); await ready(); check('and stays off', !(await sw.isChecked())); await sw.check(); await panel.getByText('Changed').waitFor();
      const [rep] = await Promise.all([ctx.waitForEvent('page'), panel.getByRole('link', { name: 'Recall report' }).click()]); await rep.getByRole('heading', { name: /^Recall report/ }).waitFor({ timeout: 20000 }); await rep.screenshot({ path: '/tmp/recall.png', fullPage: true });
      const [file] = await Promise.all([rep.waitForEvent('download'), rep.getByRole('link', { name: 'Download CSV' }).click()]); check('CSV', /^recall-.*\.csv$/.test(file.suggestedFilename())); await rep.goto(`${BASE}/obt/audit`); await rep.getByRole('heading', { name: /^Weekly inventory check/ }).waitFor(); await rep.screenshot({ path: '/tmp/audit.png' }); await rep.close();
      check('one panel, inside the card', (await p.locator('#repository-item-sidebar #obt-item-panel').count()) === 1);
    });

    await step('show all', async () => {
      await p.goto(landing(d.many)); await ready();
      check('200 of 205 first', (await panel.locator('li').count()) === 200 && /Mentioned \(205\)/.test(await panel.innerText()));
      await panel.getByRole('button', { name: 'Show all' }).click();
      await p.waitForFunction(() => document.querySelectorAll('#obt-item-panel li').length === 205, null, { timeout: 15000 });
      check('button gone', (await panel.getByRole('button', { name: 'Show all' }).count()) === 0);
    });

    await step('fast switching', async () => {
      await p.goto(landing(d.b)); await ready();
      let n = 0;                                   // the first answer for A comes last
      await p.route(new RegExp(`/repository_rows/${d.a}(\\?|$)`), async (r) => { if (n++ === 0) await new Promise((x) => { setTimeout(x, 2500); }); await r.continue(); });
      await p.evaluate(({ repo, a, b }) => {
        const c = window.repositoryItemSidebarComponent, u = (i) => `/repositories/${repo}/repository_rows/${i}`;
        c.toggleShowHideSidebar(u(a)); c.toggleShowHideSidebar(u(b));
      }, d);
      await p.waitForTimeout(4500);
      const name = await p.locator('#repository-item-sidebar').innerText();
      check('the last item asked for stays on the card, with its own lines', /vial B/.test(name) && !/vial A/.test(name) && /Mentioned \(1\)/.test(name), name.slice(0, 120));
      await p.unroute(new RegExp(`/repository_rows/${d.a}(\\?|$)`));
    });

    await step('error and retry', async () => {
      await p.route('**/where_used*', (r) => r.abort());
      await p.goto(landing(d.b)); await panel.getByText('Could not load').waitFor({ timeout: 20000 });
      await p.unroute('**/where_used*'); await panel.getByRole('button', { name: 'Retry' }).click(); await ready();
    });

    // links: which element is outlined, and is it on screen?
    const marked = async (x) => (await x.waitForFunction(() => window.__marks.find((m) => m.at)?.at, null, { timeout: 30000, polling: 200 })).jsonValue();
    const follow = async (name, filter, test) => step(name, async () => {
      await p.goto(landing(d.a)); await ready();
      const href = await panel.locator('a', { hasText: filter }).first().getAttribute('href');
      await p.goto(BASE + href);
      const m = await marked(p); info[name] = m;
      check(name, test(m) && m.visible, JSON.stringify(m));
    });
    await follow('link to Notes', /^Notes/, (m) => m.pane === 'obt-editor' || m.pane === 'obt-fallback');
    await step('Notes: the chip in the editor is outlined too', async () => {
      await p.locator('#obt-editor .obt-mention[data-kind=item]').first().waitFor({ timeout: 20000 });
      const inView = await p.waitForFunction(() => { const e = document.querySelector('#obt-editor .obt-mention[data-kind=item]'); const b = e.getBoundingClientRect(); return b.top >= 0 && b.bottom <= innerHeight; }, null, { timeout: 15000 });
      check('chip on screen in the editor', !!inView);
    });
    await follow('link to the first of two texts', /\(first\)/, (m) => m.box === String(d.first));
    await follow('link to the second of two texts', /\(second\)/, (m) => m.box === String(d.second));
    await follow('link to an archived text', /\(archived\)/, (m) => m.box === String(d.old));
    await follow('link to a result', /Result 00/, (m) => m.box === String(d.far[0]));
    await follow('link to a result on another page', /Result 24/, (m) => m.box === String(d.far[1]));

    await step('chip opens the card', async () => {
      await p.goto(`${BASE}/modules/${d.task}/protocols`);
      const chip = p.locator('#obt-editor .obt-mention[data-kind=item][data-state=ok]').first();
      await chip.waitFor({ timeout: 25000 }); await chip.scrollIntoViewIfNeeded(); await chip.click();
      await ready();
      check('card shows the item', /vial A/.test(await p.locator('#repository-item-sidebar').innerText()));
      await p.waitForTimeout(500);
      check('and stays open', await p.locator('#repository-item-sidebar-wrapper').isVisible());
      await p.locator('#close-icon').click(); await p.waitForTimeout(800);
      await chip.focus(); await p.keyboard.press('Enter'); await ready();
      check('Enter on a chip opens the card too', await p.locator('#repository-item-sidebar-wrapper').isVisible());
      const text = await p.evaluate(() => document.querySelector('#obt-editor').innerText.includes('Thawed'));
      check('note text untouched by the clicks', text);
    });

    await step('card in the task\'s team when another team is selected', async () => {
      const get = (q) => p.evaluate(async (u) => (await fetch(u, { headers: { Accept: 'application/json' } })).status, `/repositories/${d.repo}/repository_rows/${d.a}.json${q}`);
      check('selected team: open', (await get('')) === 200);
      if (d.otherTeam) {
        const pick = (team) => p.evaluate(async (t) => (await fetch(`/users/settings/teams/switch`, { method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json', 'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]').content }, body: JSON.stringify({ team_id: t }) })).status, team);
        info.switched = await pick(d.otherTeam);
        check('other team selected: closed without the task', (await get('')) === 404); check('open with the task', (await get(`?my_module_id=${d.task}`)) === 200);
        await pick(d.team);
      } else failures.push('no other team in the fixtures');
    });

    await step('Notes-only window', async () => {
      const w = await ctx.newPage(); watch(w);
      await w.goto(`${BASE}/modules/${d.task}/protocols?obt_popout=notes`);
      const chip = w.locator('#obt-editor .obt-mention[data-kind=item][data-state=ok]').first();
      await chip.waitFor({ timeout: 25000 }); await chip.scrollIntoViewIfNeeded();
      const [tab] = await Promise.all([ctx.waitForEvent('page', { timeout: 10000 }), chip.click()]);
      await tab.locator('#obt-item-panel').getByText(/^Mentioned \(/).waitFor({ timeout: 20000 });
      check('new tab shows the item card', /vial A/.test(await tab.locator('#repository-item-sidebar').innerText()));
      await tab.close(); await w.close();
    });

    await step('read-only view', async () => {     // no sync server: only the saved note is shown
      const w = await ctx.newPage(); watch(w);
      await w.routeWebSocket(/:3101/, (ws) => ws.close());
      await w.goto(`${BASE}/modules/${d.task}/protocols?obt_item=${d.a}-${d.a62}`);
      const m = await marked(w); info.readonly = m;
      check('link outlined in the saved note', m.pane === 'obt-fallback' && m.visible, JSON.stringify(m));
      await w.goto(`${BASE}/modules/${d.task}/protocols?obt_popout=notes`);
      const a = w.locator('#obt-fallback a.record-info-link').first(); await a.waitFor({ timeout: 15000 });
      const [tab] = await Promise.all([ctx.waitForEvent('page', { timeout: 10000 }), a.click()]);
      await tab.locator('#obt-item-panel').getByText(/^Mentioned \(/).waitFor({ timeout: 20000 }).catch(async (e) => { info.tab = [tab.url(), (await tab.locator('#obt-item-panel').innerText({ timeout: 1000 }).catch(() => 'no panel')).slice(0, 300)]; await tab.screenshot({ path: '/tmp/tab.png' }); throw e; });
      await tab.close();
      await w.close();
    });

    await step('typing a mention', async () => {     // who typed is recorded through the real sync server
      // held: what a browser sends to the sync server waits here, so two people's edits can arrive within one save
      const held = { p: null, q: null };
      const hold = (x, who) => x.routeWebSocket(/:3101/, (ws) => { const s = ws.connectToServer(); s.onMessage((m) => ws.send(m)); ws.onMessage((m) => { if (held[who]) held[who].push(() => s.send(m)); else s.send(m); }); });
      await hold(p, 'p');
      await p.goto(`${BASE}/modules/${d.other}/protocols`);
      const ed = p.locator('#obt-editor [contenteditable=true]').first(); await ed.waitFor({ timeout: 25000 });
      await ed.click(); await p.keyboard.press('Control+End'); await p.keyboard.type(' and @QA Browser vial A', { delay: 25 });
      await p.locator('#obt-mention-list [role=option]', { hasText: 'vial A' }).first().click();
      let l;
      for (let i = 0; i < 40 && !l; i++) {
        await p.waitForTimeout(500);
        l = await p.evaluate(async ({ a, other }) => (await (await fetch(`/obt/items/${a}/where_used`)).json()).mentioned.lines.find((x) => x.url?.startsWith(`/modules/${other}/`)), d);
      }
      info.typed = l;
      check('new line with the person who typed', l?.by === d.name, JSON.stringify(l));
      // two people in one note: the one who typed last is named
      const ctx2 = await page.context().browser().newContext();
      try {
        await ctx2.route(`${BASE}/__data`, (r) => r.fulfill({ path: DATA, contentType: 'application/json' }));
        const q = await ctx2.newPage(); await hold(q, 'q'); await q.goto(`${BASE}/users/sign_in`);
        await q.fill('input[name="user[email]"]', d.email2); await q.fill('input[name="user[password]"]', d.password);
        await Promise.all([q.waitForURL((u) => !/sign_in/.test(String(u))), q.click('[type=submit]')]);
        await q.goto(`${BASE}/modules/${d.other}/protocols`);
        const ed2 = q.locator('#obt-editor [contenteditable=true]').first(); await ed2.waitFor({ timeout: 25000 });
        // both edits inside one save (the server waits 500 ms after the last edit): the save must name the later person
        await ed.click(); await p.keyboard.press('Control+End'); await ed2.focus(); /* a new person's Navigator pane covers Notes */ await q.keyboard.press('Control+End'); await p.waitForTimeout(1500);
        held.p = []; held.q = []; await p.keyboard.type(' one'); await q.keyboard.type(' two'); await p.waitForTimeout(600);
        const [one, two] = [held.p, held.q]; held.p = null; held.q = null; info.held = [one.length, two.length];
        check('both edits were held', one.length > 0 && two.length > 0, info.held.join());
        one.forEach((send) => send()); await p.waitForTimeout(200); two.forEach((send) => send());   // one after the other, inside the 500 ms the server waits before it saves
        let by;
        for (let i = 0; i < 40 && by !== d.name2; i++) {
          await p.waitForTimeout(500);
          by = await p.evaluate(async ({ a, other }) => (await (await fetch(`/obt/items/${a}/where_used`)).json()).mentioned.lines.find((x) => x.url?.startsWith(`/modules/${other}/`))?.by, d);
        }
        check('the later of two people is named', by === d.name2, by);
      } finally { await ctx2.close(); }
    });

    for (const path of ['/dashboard', '/projects', `/modules/${d.task}/results`, `/repositories/${d.repo}`]) await step(path, async () => { await p.goto(BASE + path); await p.waitForTimeout(800); });
    // core's archive page lacks Prism (code colouring) and says so whenever it shows a text, with or without this add-on
    await p.goto(`${BASE}/modules/${d.task}/archive?mode=steps`); await p.waitForTimeout(1500);
    info.corePrism = errors.filter((e) => /Prism is not defined/.test(e)).map((e) => e.replace(/.*@ /, ''));
    errors.splice(0, errors.length, ...errors.filter((e) => !/Prism is not defined @ \/modules\/\d+\/archive/.test(e)));
    check('no script error', errors.length === 0, errors.slice(0, 4).join(' ; '));
  } finally { await ctx.close(); }
  return { failures, info };
}
