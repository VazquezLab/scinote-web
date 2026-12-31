// SPDX-License-Identifier: MPL-2.0
// Dark mode spike measurements (go/no-go criteria G2, G4, G6). Test instance only, synthetic data.
//   PLAYWRIGHT=<path to the playwright package> BASE=<url> PASSWORD_FILE=<file with the admin password> \
//     node dark_mode_spike_check.js <light|dark> <label> <output dir> [click-through]
// Writes <label>-<page>.png screenshots and <label>.json (computed colors, light backgrounds, contrast failures).
const fs = require('fs');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');

const BASE = process.env.BASE;
const [scheme, label, out, clickThrough] = process.argv.slice(2);
const PAGES = [
  ['sign-in', '/users/sign_in', false],
  ['dashboard', '/dashboard'],
  ['projects', '/projects'],
  ['task-protocol', '/modules/3/protocols'],
  ['inventory', '/repositories/67'],
  ['canvas', '/experiments/1/canvas'],
  ['preferences', '/users/settings/account/preferences'],
  ['modal', '/projects']
];

async function settle(page) {
  await page.waitForLoadState('networkidle', { timeout: 60000 }).catch(() => {});
  await page.addStyleTag({ content: '*,*::before,*::after{transition:none!important;animation:none!important;caret-color:auto}' });
  await page.mouse.move(0, 0);
  await page.waitForTimeout(2500);
}

async function openModal(page) {
  await page.getByText(/^\s*New project\s*$/i).first().click();
  await page.locator('.modal.in, .sci-modal, .modal-dialog').filter({ visible: true }).first().waitFor({ timeout: 20000 });
  await page.mouse.move(0, 0);
  await page.waitForTimeout(1500);
}

// Runs in the page.
function measure() {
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
  const dark = matchMedia('(prefers-color-scheme: dark)').matches;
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
    if (el.closest('svg, img, canvas, video')) return;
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

(async () => {
  const browser = await chromium.launch();
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: scheme });
  const page = await context.newPage();
  page.setDefaultTimeout(120000);
  const report = {};

  const shoot = async (key) => {
    await page.screenshot({ path: `${out}/${label}-${key}.png` });
    report[key] = await page.evaluate(measure);
    const r = report[key];
    console.log(`${key}: theme=${r.theme} elements=${Object.keys(r.colors).length} lightBackgrounds=${r.light.length} `
      + `contrastFail=${r.failures.length}/${r.texts} (${(100 * r.failures.length / (r.texts || 1)).toFixed(1)}%)`);
  };

  const signIn = async () => {
    await page.fill('#user_email', 'admin@example.org');
    await page.fill('#user_password', fs.readFileSync(process.env.PASSWORD_FILE, 'utf8').trim());
    await Promise.all([page.waitForNavigation(), page.click('form#new_user [type=submit]')]);
    if (page.url().includes('/users/sign_in')) throw new Error('sign-in failed');
  };

  await page.goto(`${BASE}/users/sign_in`);
  await settle(page);
  await shoot('sign-in');
  await signIn();

  if (clickThrough) {
    // G6: in-app navigation through Turbolinks keeps the theme. The marker survives only if the document was not reloaded.
    await page.goto(`${BASE}/dashboard`);
    await settle(page);
    await page.evaluate(() => { window.obtSameDocument = true; });
    for (const path of ['/projects', '/modules/3/protocols', '/repositories/67', '/experiments/1/canvas', '/dashboard']) {
      await page.evaluate((p) => new Promise((resolve) => {
        document.addEventListener('turbolinks:load', () => resolve(), { once: true });
        window.Turbolinks.visit(p);
      }), path);
      await page.waitForTimeout(3000);
      const state = await page.evaluate(() => ({ theme: document.documentElement.getAttribute('data-obt-theme'),
        scheme: getComputedStyle(document.documentElement).colorScheme, same: !!window.obtSameDocument,
        body: getComputedStyle(document.body).backgroundColor, url: location.pathname }));
      console.log('click-through', JSON.stringify(state));
    }
    await browser.close();
    return;
  }

  for (const [key, path] of PAGES.slice(1)) {
    await page.goto(BASE + path);
    await settle(page);
    if (key === 'modal') await openModal(page);
    await shoot(key);
  }
  fs.writeFileSync(`${out}/${label}.json`, JSON.stringify(report));
  await browser.close();
})().catch((e) => { console.error(e.message); process.exit(1); });
