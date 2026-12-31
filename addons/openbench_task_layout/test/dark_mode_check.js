// SPDX-License-Identifier: MPL-2.0
// Dark mode check in a real browser (README "Dark mode"). Test instance only, synthetic data.
//   PLAYWRIGHT=<playwright package> BASE=<url> PASSWORD_FILE=<file with the admin password> [PAGES=<pages.json>] \
//     node dark_mode_check.js pages <dark|light> <output dir>   screenshots + <output dir>/<scheme>.json (computed colors,
//                                                               light backgrounds outside graphics, contrast failures)
//     node dark_mode_check.js behaviour <output dir>            menu, saving, sign-in, print, Turbolinks, content, iframes
//     node dark_mode_check.js compare <a.json> <b.json>         computed colors identical? (light mode before and after)
// The page list below uses ids of the development data; PAGES replaces it with [["key", "/path", "modal button text"?], ...].
// "pages" sets the mode through the OS scheme (the account's saved choice should be "Match System Default").
const fs = require('fs');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');

const BASE = process.env.BASE;
const GRAPHICS = '.obt-sb__canvas, .obt-net, .obt-msa, .obt-msa__plain, .label-preview__image, .label-preview-image-container, .pdf-canvas, .veCircularView, .veLinearView, .veRowView, .obt-heatmap-cell'; // heatmap cells: a data scale with its own dark values
const PAGES = process.env.PAGES ? JSON.parse(fs.readFileSync(process.env.PAGES, 'utf8')) : [
  ['dashboard', '/dashboard'],
  ['projects', '/projects'],
  ['project-modal', '/projects', 'New project'],
  ['experiments', '/projects/1/experiments'],
  ['task-list', '/experiments/1/modules'],
  ['canvas', '/experiments/1/canvas'],
  ['task-protocol', '/modules/1/protocols'],
  ['task-results', '/modules/1/results'],
  ['task-activities', '/modules/1/activities'],
  ['task-archive', '/modules/1/archive'],
  ['protocols', '/protocols'],
  ['protocol', '/protocols/607'],
  ['inventories', '/repositories'],
  ['inventory', '/repositories/67'],
  ['samples', '/repositories/219'],
  ['locations', '/storage_locations'],
  ['location', '/storage_locations/52'],
  ['label-templates', '/label_templates'],
  ['label-template', '/label_templates/2'],
  ['reports', '/reports'],
  ['forms', '/forms'],
  ['activities', '/global_activities'],
  ['search', '/search?q=sample'],
  ['preferences', '/users/settings/account/preferences'],
  ['profile', '/users/edit'],
  ['connected', '/users/settings/account/connected_accounts'],
  ['teams', '/users/settings/teams'],
  ['team', '/users/settings/teams/1'],
  ['automations', '/teams/1/automations'],
  ['addons', '/users/settings/account/addons'],
  ['webhooks', '/users/settings/webhooks'],
  ['audit', '/obt/audit'],
  // add-on screens of the QoL features (Home views need OBT_PI_USER_IDS for the PI page; the rest is team data)
  ['home-heatmap', '/?home=all'],
  ['home-lab', '/obt/home/lab'],
  ['home-pi', '/obt/home/pi'],
  ['find', '/obt/find?q=plate'],
  ['floor-map', '/obt/map'],
  ['calendar', '/obt/calendar'],
  ['protocol-import', '/obt/protocol_imports/new']
];
const EXPECTED_MENU = ['Light', 'Dark', 'Match System Default'];

async function settle(page) {
  await page.waitForLoadState('networkidle', { timeout: 30000 }).catch(() => {});
  await page.addStyleTag({ content: '*,*::before,*::after{transition:none!important;animation:none!important;caret-color:auto}' });
  await page.mouse.move(0, 0);
  await page.waitForTimeout(2000);
}

// Runs in the page.
function measure(GRAPHICS) {
  const ctx = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
  const rgba = (value) => {
    ctx.clearRect(0, 0, 1, 1);
    ctx.fillStyle = 'rgba(0,0,0,0)';
    ctx.fillStyle = value;
    ctx.fillRect(0, 0, 1, 1);
    const d = ctx.getImageData(0, 0, 1, 1).data;
    return [d[0], d[1], d[2], d[3] / 255];
  };
  const over = (top, bottom) => [0, 1, 2].map((i) => top[i] * top[3] + bottom[i] * (1 - top[3])).concat(1);
  const lum = (c) => {
    const [r, g, b] = c.slice(0, 3).map((v) => (v / 255 <= 0.04045 ? v / 255 / 12.92 : (((v / 255) + 0.055) / 1.055) ** 2.4));
    return 0.2126 * r + 0.7152 * g + 0.0722 * b;
  };
  const oklabL = (c) => {
    const [r, g, b] = c.slice(0, 3).map((v) => (v / 255 <= 0.04045 ? v / 255 / 12.92 : (((v / 255) + 0.055) / 1.055) ** 2.4));
    return 0.2104542553 * Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
      + 0.793617785 * Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
      - 0.0040720468 * Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
  };
  const path = (el) => {
    const parts = [];
    for (let e = el; e && e !== document.documentElement; e = e.parentElement) {
      parts.unshift(`${e.tagName.toLowerCase()}:${[...e.parentElement.children].indexOf(e)}`);
    }
    return parts.join('>');
  };
  const name = (el) => `${el.tagName.toLowerCase()}${el.id ? `#${el.id}` : ''}${[...el.classList].slice(0, 3).map((c) => `.${c}`).join('')}`;
  const visible = (el) => {
    const r = el.getBoundingClientRect();
    return r.width > 0 && r.height > 0 && el.checkVisibility({ opacityProperty: true, visibilityProperty: true });
  };
  const dark = document.documentElement.hasAttribute('data-obt-dark');
  const canvasColor = dark ? [18, 18, 18, 1] : [255, 255, 255, 1];
  const backdrop = (el) => {
    const layers = [];
    for (let e = el; e; e = e.parentElement) {
      const c = rgba(getComputedStyle(e).backgroundColor);
      if (c[3] > 0) layers.push(c);
      if (c[3] === 1) break;
    }
    return layers.reverse().reduce((acc, c) => over(c, acc), canvasColor);
  };
  const colors = {};
  const light = [];
  let texts = 0;
  const failures = [];
  const els = [document.documentElement, document.body, ...document.body.querySelectorAll('*')];
  els.forEach((el) => {
    if (!visible(el)) return;
    const s = getComputedStyle(el);
    colors[path(el) || name(el)] = [s.color, s.backgroundColor, s.borderTopColor, s.borderRightColor, s.borderBottomColor, s.borderLeftColor]
      .map((v) => rgba(v).map((n) => Math.round(n * 1000) / 1000).join(',')).join('|');
    if (el.closest(`svg, img, canvas, video, ${GRAPHICS}`)) return;
    const rect = el.getBoundingClientRect();
    const bg = rgba(s.backgroundColor);
    if (bg[3] > 0.5 && rect.width * rect.height >= 64 && oklabL(bg) > 0.65) {
      light.push({ el: name(el), bg: s.backgroundColor, w: Math.round(rect.width), h: Math.round(rect.height) });
    }
    const own = [...el.childNodes].filter((n) => n.nodeType === 3 && n.textContent.trim().length);
    if (!own.length || rect.width < 2 || rect.height < 2 || el.matches('option, script, style, noscript')) return;
    const under = backdrop(el);
    const fg = over(rgba(s.color), under);
    const [a, b] = [lum(fg), lum(under)].sort((x, y) => y - x);
    const ratio = (a + 0.05) / (b + 0.05);
    const size = parseFloat(s.fontSize);
    const large = size >= 24 || (size >= 18.66 && parseInt(s.fontWeight, 10) >= 700);
    own.forEach(() => { texts += 1; });
    if (ratio < (large ? 3 : 4.5)) {
      own.forEach((n) => failures.push({ el: name(el), text: n.textContent.trim().slice(0, 30), ratio: Math.round(ratio * 100) / 100,
        color: s.color, bg: `rgb(${under.slice(0, 3).map(Math.round).join(',')})` }));
    }
  });
  return { theme: document.documentElement.getAttribute('data-obt-theme'), colors, light, texts, failures };
}

const password = () => fs.readFileSync(process.env.PASSWORD_FILE, 'utf8').trim();

async function signIn(page) {
  await page.goto(`${BASE}/users/sign_in`);
  await page.fill('#user_email', 'admin@example.org');
  await page.fill('#user_password', password());
  await Promise.all([page.waitForNavigation(), page.click('form#new_user [type=submit]')]);
  if (page.url().includes('/users/sign_in')) throw new Error('sign-in failed');
}

async function pages(scheme, out) {
  const browser = await chromium.launch();
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: scheme });
  const page = await context.newPage();
  page.setDefaultTimeout(60000);
  const report = {};
  const shoot = async (key) => {
    await page.screenshot({ path: `${out}/${scheme}-${key}.png` });
    report[key] = await page.evaluate(measure, GRAPHICS);
    const r = report[key];
    console.log(`${key}: theme=${r.theme} lightBackgrounds=${scheme === 'dark' ? r.light.length : '-'} `
      + `contrastFail=${r.failures.length}/${r.texts}`);
  };
  await page.goto(`${BASE}/users/sign_in`);
  await settle(page);
  await shoot('sign-in');
  await signIn(page);
  for (const [key, path, button] of PAGES) {
    try {
      const response = await page.goto(BASE + path);
      await settle(page);
      if (button) {
        await page.getByText(new RegExp(`^\\s*${button}\\s*$`, 'i')).first().click();
        await page.locator('.modal.in, .sci-modal, .modal-dialog').filter({ visible: true }).first().waitFor({ timeout: 20000 });
        await page.mouse.move(0, 0);
        await page.waitForTimeout(1500);
      }
      if (response.status() >= 400) console.log(`${key}: HTTP ${response.status()}`);
      await shoot(key);
    } catch (e) {
      console.log(`${key}: ERROR ${e.message.split('\n')[0]}`);
    }
  }
  fs.writeFileSync(`${out}/${scheme}.json`, JSON.stringify(report));
  await browser.close();
}

function compare(a, b) {
  const [x, y] = [a, b].map((f) => JSON.parse(fs.readFileSync(f, 'utf8')));
  let total = 0;
  Object.keys(x).forEach((key) => {
    if (!y[key]) { console.log(`${key}: missing`); total += 1; return; }
    const paths = Object.keys(x[key].colors).filter((p) => p in y[key].colors);
    const different = paths.filter((p) => x[key].colors[p] !== y[key].colors[p]);
    total += different.length;
    console.log(`${key}: ${different.length} of ${paths.length} elements differ`);
    different.slice(0, 3).forEach((p) => console.log(`   ${p}\n     ${x[key].colors[p]}\n     ${y[key].colors[p]}`));
  });
  console.log(`total differences: ${total}`);
}

async function behaviour(out) {
  const browser = await chromium.launch();
  let failed = 0;
  const check = (name, ok, detail = '') => {
    console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${detail ? ` (${detail})` : ''}`);
    if (!ok) failed += 1;
  };
  const state = (page) => page.evaluate(() => ({
    theme: document.documentElement.getAttribute('data-obt-theme'),
    dark: document.documentElement.hasAttribute('data-obt-dark'),
    meta: document.querySelector('meta[name="obt-theme"]')?.content || null,
    body: getComputedStyle(document.body).backgroundColor
  }));
  const isDark = (rgb) => rgb.match(/\d+/g).slice(0, 3).reduce((s, v) => s + Number(v), 0) < 200;

  // signed out: follows the OS, live
  const anonymous = await (await browser.newContext({ colorScheme: 'dark' })).newPage();
  await anonymous.goto(`${BASE}/users/sign_in`);
  await settle(anonymous);
  let s = await state(anonymous);
  check('sign-in follows a dark OS', s.theme === 'system' && s.dark && !s.meta, JSON.stringify(s));
  await anonymous.screenshot({ path: `${out}/sign-in-dark.png` });
  await anonymous.emulateMedia({ colorScheme: 'light' });
  await anonymous.waitForTimeout(500);
  s = await state(anonymous);
  check('an OS change applies without reload', !s.dark && !isDark(s.body), JSON.stringify(s));
  await anonymous.goto(`${BASE}/500.html`);
  await anonymous.emulateMedia({ colorScheme: 'dark' });
  check('static error page is dark on a dark OS', isDark((await state(anonymous)).body));

  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: 'light' });
  const page = await context.newPage();
  page.setDefaultTimeout(60000);
  const errors = [];
  page.on('pageerror', (e) => errors.push(e.message));
  await signIn(page);
  await page.goto(`${BASE}/dashboard`);
  await settle(page);

  const openMenu = async () => {
    await page.locator('[data-e2e="e2e-DD-topMenu-settings"]').click();
    await page.locator('a[href="#obt-theme-dark"]').waitFor();
    await page.waitForTimeout(300);
  };
  const menu = () => page.$$eval('a[href^="#obt-theme-"]', (all) => all.map((a) => [a.textContent.trim(), a.getAttribute('aria-current')]));
  const choose = async (mode) => {
    await openMenu();
    const answered = page.waitForResponse((r) => r.url().endsWith('/user_settings/theme'));
    await page.click(`a[href="#obt-theme-${mode}"]`);
    await answered;
    await page.waitForTimeout(500);
  };

  await choose('system'); // known start
  await openMenu();
  let items = await menu();
  check('menu has the three choices', JSON.stringify(items.map((i) => i[0])) === JSON.stringify(EXPECTED_MENU), JSON.stringify(items));
  check('current choice marked', JSON.stringify(items.map((i) => i[1])) === '["false","false","true"]', JSON.stringify(items));
  await page.screenshot({ path: `${out}/menu-light.png` });
  await page.keyboard.press('Escape');
  await page.mouse.click(5, 400);

  await choose('dark');
  s = await state(page);
  check('Dark applies at once', s.theme === 'dark' && s.dark && isDark(s.body), JSON.stringify(s));
  check('the menu closed', !(await page.locator('a[href="#obt-theme-dark"]').count()));
  await page.reload();
  await settle(page);
  s = await state(page);
  check('Dark is saved across a reload', s.meta === 'dark' && s.dark, JSON.stringify(s));
  await openMenu();
  await page.screenshot({ path: `${out}/menu-dark.png` });
  items = await menu();
  check('menu marks Dark after reload', items[1][1] === 'true', JSON.stringify(items));
  await page.mouse.click(5, 400);

  // Turbolinks click-through in dark
  await page.evaluate(() => { window.obtSameDocument = true; });
  for (const path of ['/projects', '/modules/1/protocols', '/repositories/67', '/experiments/1/canvas', '/dashboard']) {
    await page.evaluate((p) => new Promise((resolve) => {
      document.addEventListener('turbolinks:load', () => resolve(), { once: true });
      window.Turbolinks.visit(p);
    }), path);
    await page.waitForTimeout(2500);
    s = await state(page);
    check(`Turbolinks visit ${path} stays dark`, s.dark && isDark(s.body)
      && await page.evaluate(() => !!window.obtSameDocument), JSON.stringify(s));
  }

  // print stays light
  await page.emulateMedia({ media: 'print' });
  const printed = await page.evaluate(() => [getComputedStyle(document.documentElement).colorScheme, getComputedStyle(document.body).color]);
  check('print is light', printed[0] === 'light' && isDark(printed[1]), printed.join(' '));
  await page.emulateMedia({ media: 'screen' });

  // user-authored colors: adjusted on screen, content untouched
  await page.goto(`${BASE}/modules/1/protocols`);
  await settle(page);
  const sample = '<p><span style="color: rgb(0, 0, 0);">black text</span> <span style="background-color: #fef08a;">highlight</span>'
    + ' <span style="color: #b91c1c;">red</span></p>';
  const before = await page.evaluate((html) => {
    const view = document.createElement('div');
    view.className = 'tinymce-view';
    view.id = 'obt-check-content';
    view.innerHTML = html;
    document.querySelector('#content-wrapper, .content-pane, body').prepend(view);
    return view.innerHTML;
  }, sample);
  await page.waitForTimeout(500);
  const colors = () => page.$$eval('#obt-check-content span', (all) => all.map((e) => [getComputedStyle(e).color, getComputedStyle(e).backgroundColor]));
  let c = await colors();
  check('dark: black text lightens', !isDark(c[0][0]), c[0][0]);
  check('dark: a light highlight darkens', isDark(c[1][1]), c[1][1]);
  check('dark: red text lightens', c[2][0] !== 'rgb(185, 28, 28)', c[2][0]);
  check('content is unchanged', await page.$eval('#obt-check-content', (e) => e.innerHTML) === before);
  await choose('light');
  c = await colors();
  check('light: typed colors as written', c[0][0] === 'rgb(0, 0, 0)' && c[1][1] === 'rgb(254, 240, 138)' && c[2][0] === 'rgb(185, 28, 28)', JSON.stringify(c));
  await choose('dark');

  // TinyMCE: open the editor of the task's first step text (the content is not saved)
  const view = page.locator('.tinymce-view, .view-text-element').filter({ visible: true }).nth(1);
  if (await view.count()) {
    await view.click().catch(() => {});
    const frame = await page.waitForSelector('.tox-edit-area iframe', { timeout: 20000 }).catch(() => null);
    if (frame) {
      await page.waitForTimeout(2500);
      const inner = await frame.evaluate((f) => ({
        dark: f.contentDocument.documentElement.hasAttribute('data-obt-dark'),
        bg: f.contentWindow.getComputedStyle(f.contentDocument.body).backgroundColor,
        html: f.contentDocument.body.innerHTML.includes('data-obt')
      }));
      check('TinyMCE body is dark', inner.dark && isDark(inner.bg), JSON.stringify(inner));
      check('TinyMCE content has no theme markup', !inner.html);
      await page.screenshot({ path: `${out}/tinymce-dark.png` });
    } else console.log('SKIP TinyMCE: no editor opened');
  } else console.log('SKIP TinyMCE: no text element on the page');

  // sequence editor iframe
  await page.goto(`${BASE}/dashboard`);
  await settle(page);
  const step = process.env.STEP_ID || '1';
  await page.evaluate((id) => window.showIFrameModal(`/gene_sequence_assets/new?parent_type=Step&parent_id=${id}`), step);
  await page.waitForTimeout(8000);
  const editor = await page.evaluate(() => {
    const d = document.querySelector('#iFrameModalFrame').contentDocument;
    return { dark: d.documentElement.hasAttribute('data-obt-dark'), link: d.querySelector('#obt-dark-ove')?.getAttribute('href') || null,
      loaded: !!d.querySelector('#obt-dark-ove')?.sheet, ove: !!d.querySelector('#open-vector-editor') };
  });
  check('sequence editor iframe is themed', editor.dark && (!editor.ove || editor.loaded), JSON.stringify(editor));
  await page.screenshot({ path: `${out}/sequence-dark.png` });

  // a failed save rolls back and says so
  await page.goto(`${BASE}/dashboard`);
  await settle(page);
  // the logo (dark lettering in an <img>) is inverted
  const logo = await page.$eval('.sci--navigation--top-menu-container img', (e) => getComputedStyle(e).filter).catch(() => 'no logo');
  check('logo is readable in dark', logo.startsWith('invert'), logo);

  await page.route('**/user_settings/theme', (route) => route.fulfill({ status: 500, body: '' }));
  await openMenu();
  await page.click('a[href="#obt-theme-light"]');
  await page.waitForTimeout(1500);
  s = await state(page);
  check('failed save rolls back', s.meta === 'dark' && s.dark, JSON.stringify(s));
  check('failed save is reported', await page.getByText('The theme choice could not be saved.').count() > 0);
  await page.unroute('**/user_settings/theme');

  await choose('system');
  s = await state(page);
  check('Match System Default follows the light OS', s.meta === 'system' && !s.dark && !isDark(s.body), JSON.stringify(s));
  // these two happen on Turbolinks visits with or without the dark mode code (SciNote's jQuery and Vue teardown)
  const own = errors.filter((e) => !/reading 'jQuery\d+'|reading 'nextSibling'/.test(e));
  check('no new page errors', !own.length, own.slice(0, 3).join(' | '));
  await browser.close();
  console.log(`${failed} failed`);
  process.exitCode = failed ? 1 : 0;
}

(async () => {
  const [command, a, b] = process.argv.slice(2);
  if (command === 'pages') await pages(a, b);
  else if (command === 'behaviour') await behaviour(a);
  else if (command === 'compare') compare(a, b);
  else throw new Error('usage: pages <dark|light> <out> | behaviour <out> | compare <a.json> <b.json>');
})().catch((e) => { console.error(e.message); process.exit(1); });
