// SPDX-License-Identifier: MPL-2.0
// The lab calendar page in a real browser. Playwright MCP: browser_run_code_unsafe with this file as `filename`, while
// KEEP=1 .trial/bin/guards.sh addons/openbench_task_layout/test/calendar_browser_fixtures.rb runs (disposable copy, port 3115).
// Cases: menu entry; recurrence with EXDATE, moved and cancelled instance; wall-clock time kept across the DST change; UTC event
// in lab time; private shows Busy; all-day span; title filter; recurring booking begun before the window; task date; holidays;
// event text never becomes HTML; layer toggles (and their memory); week view; adding a day; a feed file upload; member view.
async (page) => {
  const BASE = 'http://127.0.0.1:3115';
  const ROOT = '/home/mvazquez/projects/scinote-wt/external-calendars';
  const failures = []; const info = {}; const errors = [];
  const check = (name, ok, detail = '') => { if (!ok) failures.push(`${name}${detail !== '' ? `: ${String(JSON.stringify(detail)).slice(0, 600)}` : ''}`); };
  const step = async (name, fn) => { try { await fn(); } catch (e) { failures.push(`${name}: ${e.message.split('\n').slice(0, 3).join(' ')}`); } };
  const ctx = await page.context().browser().newContext({ viewport: { width: 1440, height: 1000 }, timezoneId: 'Europe/Madrid' });
  try {
    await ctx.route(`${BASE}/__data`, (r) => r.fulfill({ path: `${ROOT}/tmp/obt-calendar.json`, contentType: 'application/json' }));
    const p = await ctx.newPage();
    p.on('pageerror', (e) => errors.push(e.message));
    p.on('console', (m) => { if (m.type() === 'error' || m.type() === 'warning') info.console = [...(info.console || []), m.text().slice(0, 200)]; });
    const signIn = async (who) => {
      await ctx.clearCookies();
      await p.goto(`${BASE}/users/sign_in`);
      const d = await p.evaluate(async () => (await fetch('/__data')).json());
      await p.fill('input[name="user[email]"]', d[who]); await p.fill('input[name="user[password]"]', d.password);
      await Promise.all([p.waitForURL((u) => !/sign_in/.test(String(u))), p.click('[type=submit]')]);
    };
    const cell = (date) => p.locator(`.sx__month-grid-day[data-date="${date}"]`);
    const titles = async (date) => (await cell(date).locator('.sx__month-grid-event').allInnerTexts()).map((t) => t.replace(/\s+/g, ' ').trim());
    const has = async (date, text) => (await titles(date)).some((t) => t.includes(text));
    const detail = async (date, text) => {
      await cell(date).locator('.sx__month-grid-event', { hasText: text }).first().click();
      return p.locator('#obt-calendar-detail').innerText();
    };
    const toMarch = async () => {
      for (let i = 0; i < 12; i += 1) {
        if (await cell('2027-03-10').count()) break;
        await p.getByRole('button', { name: /next period/i }).click();
      }
      await cell('2027-03-12').locator('.sx__month-grid-event').first().waitFor({ timeout: 20000 });
      await p.waitForTimeout(1000);
    };

    await signIn('email');
    await step('menu and page', async () => {
      await p.goto(`${BASE}/dashboard`);
      await p.locator('a[href="/obt/calendar"]').first().click();
      await p.locator('#obt-calendar .sx__calendar').waitFor({ timeout: 60000 });
      check('one grid after a Turbolinks visit', await p.locator('#obt-calendar .sx__calendar').count() === 1);
      await toMarch();
    });
    await step('recurrence', async () => {
      check('weekly instance on Mar 3 and Mar 10', await has('2027-03-03', 'Synthetic meeting') && await has('2027-03-10', 'Synthetic meeting'), await titles('2027-03-10'));
      check('moved instance: not on the 17th, on the 18th', !(await has('2027-03-17', 'meeting')) && await has('2027-03-18', 'Moved meeting'), [await titles('2027-03-17'), await titles('2027-03-18')]);
      check('EXDATE (24th) and cancelled instance (31st)', !(await has('2027-03-24', 'meeting')) && !(await has('2027-03-31', 'meeting')), [await titles('2027-03-24'), await titles('2027-03-31')]);
      check('after COUNT nothing', !(await has('2027-04-07', 'meeting')));
      const changed = await titles('2027-03-26');
      check('"this and all following": later instances kept, once, at the new time', changed.filter((t) => t.includes('standup later') && t.startsWith('3:00 PM')).length === 1
        && (await titles('2027-03-19')).filter((t) => t.includes('standup')).length === 1 && await has('2027-03-12', '9:00 AM Friday standup'), [await titles('2027-03-19'), changed]);
    });
    await step('time zones and DST', async () => {
      const before = await detail('2027-03-03', 'Synthetic meeting');
      const after = await detail('2027-03-18', 'Moved meeting');
      info.before = before;
      check('10:00 lab time before the change (browser is in Madrid)', before.includes('2027-03-03 10:00') && before.includes('11:00') && before.includes('Room 1'), before);
      check('moved instance at 14:00 lab time after the change', after.includes('2027-03-18 14:00'), after);
      const busy = await detail('2027-03-06', 'Busy');
      check('UTC 15:00 shown as 10:00, private shown as Busy', busy.includes('2027-03-06 10:00') && !busy.includes('Hidden'), busy);
    });
    await step('all-day, filter, SciNote layers, holidays', async () => {
      // a span is one bar starting in its first cell: it must end inside the cell of its last day
      const bar = await cell('2027-03-09').locator('.sx__month-grid-event', { hasText: 'conference' }).boundingBox();
      const last = await cell('2027-03-11').boundingBox();
      const end = bar.x + bar.width;
      check('conference one bar from the 9th to the 11th', end > last.x + last.width / 2 && end <= last.x + last.width + 2, { bar, last });
      check('title filter: the break shows, the deadline does not', await has('2027-03-15', 'Spring Break') && !(await has('2027-03-22', 'Registration')), await titles('2027-03-22'));
      check('task due date', await has('2027-03-12', 'Task due: Synthetic harvest'), await titles('2027-03-12'));
      check('booking series begun in February, on Mondays', await has('2027-03-01', 'Imaging slot') && await has('2027-03-29', 'Imaging slot'), await titles('2027-03-01'));
      const slot = await detail('2027-03-29', 'Imaging slot');
      check('booking still 09:00 after DST', slot.includes('2027-03-29 09:00'), slot);
    });
    await step('text stays text', async () => {
      check('markup in a title is shown as text', await has('2027-03-02', '<img'), await titles('2027-03-02'));
      check('and never runs', await p.evaluate(() => window.__xss === undefined) && await p.locator('#obt-calendar img[onerror]').count() === 0);
    });
    await p.screenshot({ path: `${ROOT}/tmp/obt-calendar-month.png`, fullPage: true });
    await step('toggles', async () => {
      const box = (layer) => p.locator(`input[data-layer="${layer}"]`);
      await box('task').uncheck();
      await p.waitForTimeout(300); // the grid redraws on the next frame
      check('tasks hidden', !(await has('2027-03-12', 'harvest')));
      const id = await p.locator('#obt-calendar-layers label', { hasText: 'Synthetic lab' }).locator('input').getAttribute('data-layer');
      await box(id).uncheck();
      await p.waitForTimeout(300);
      check('a subscribed calendar hidden', !(await has('2027-03-03', 'meeting')) && await has('2027-03-15', 'Spring Break'), [id, await titles('2027-03-03'), await titles('2027-03-15')]);
      await p.reload(); await p.locator('#obt-calendar .sx__calendar').waitFor(); await p.waitForTimeout(1500);
      check('remembered after a reload', !(await box('task').isChecked()) && !(await box(id).isChecked()));
      await box('task').check(); await box(id).check();
      await toMarch();
      check('shown again', await has('2027-03-12', 'harvest') && await has('2027-03-03', 'meeting'));
    });
    await step('adding a day', async () => {
      const form = p.locator('#obt-day-new');
      await form.locator('[name="day[title]"]').fill('Synthetic field trip');
      await form.locator('[name="day[kind]"]').selectOption('field_trip');
      await form.locator('[name="day[start_date]"]').fill('2027-03-26');
      await Promise.all([p.waitForNavigation(), form.locator('[type=submit]').click()]);
      await p.locator('#obt-calendar .sx__calendar').waitFor({ timeout: 30000 });
      check('one grid after the redirect', await p.locator('#obt-calendar .sx__calendar').count() === 1);
      await toMarch();
      check('the day is on the grid', await has('2027-03-26', 'Synthetic field trip'), await titles('2027-03-26'));
    });
    await step('week view', async () => {
      await p.locator('.sx__view-selection-selected-item, .sx__view-selection').first().click();
      await p.locator('.sx__view-selection-item', { hasText: 'Week' }).click();
      await p.waitForTimeout(1500);
      check('week view shows timed events', await p.locator('.sx__time-grid-event').count() > 0);
      await p.screenshot({ path: `${ROOT}/tmp/obt-calendar-week.png` });
    });
    await step('feed upload and delete by an admin', async () => {
      await p.goto(`${BASE}/obt/calendar`);
      const form = p.locator('#obt-feed-new');
      await form.locator('[name="feed[name]"]').fill('Synthetic upload');
      await form.locator('[name="ics_file"]').setInputFiles({ name: 'u.ics', mimeType: 'text/calendar', buffer: Buffer.from('BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:u\r\nDTSTART;VALUE=DATE:20270323\r\nSUMMARY:Uploaded day\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n') });
      await Promise.all([p.waitForNavigation(), form.locator('[type=submit]').click()]);
      await toMarch();
      check('uploaded event on the grid', await has('2027-03-23', 'Uploaded day'), await titles('2027-03-23'));
      p.once('dialog', (d) => d.accept());
      const feed = p.locator('.obt-cal__feed', { hasText: 'Synthetic upload' });
      await Promise.all([p.waitForNavigation(), feed.getByRole('button', { name: 'Delete' }).click()]);
      check('deleted', await p.locator('.obt-cal__feed', { hasText: 'Synthetic upload' }).count() === 0);
    });
    await p.screenshot({ path: `${ROOT}/tmp/obt-calendar-full.png`, fullPage: true });
    await step('member', async () => {
      await signIn('member');
      await p.goto(`${BASE}/obt/calendar`);
      await p.locator('#obt-calendar .sx__calendar').waitFor({ timeout: 30000 });
      check('no feed forms', await p.locator('#obt-feed-new').count() === 0 && await p.locator('#obt-feeds form').count() === 0);
      check('no holiday kinds offered', await p.locator('#obt-day-new option[value="closure"]').count() === 0);
    });
    check('no page errors', errors.length === 0, errors);
  } finally {
    await ctx.close();
  }
  return { failures, info };
}
