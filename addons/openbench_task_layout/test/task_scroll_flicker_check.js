// SPDX-License-Identifier: MPL-2.0
// Task page scroll-flicker check (side-by-side layout, >= 1280 px). Core's protocol header swaps between two variants on every
// scroll ("Protocol" + status <-> task name once it stacks under the task menu, stackableHeadersMixin.js). If the two variants
// differ in height, the swap shifts the page, Chromium's scroll anchoring (or the bottom clamp) moves scrollY back over the
// threshold and the header swaps again: a flip every frame, seen as flicker at the bottom of short tasks. The add-on's
// _side_by_side_styles gives the header's first row a fixed height so both variants are equally tall.
//
// Per case (viewport x device scale x Navigator open/closed x task x Notes short/long) it measures the header in both variants,
// samples every animation frame at scroll positions across the stack threshold and after wheel-scrolling to the bottom, and also
// runs the bottom test in a viewport sized from the fixture so the page's maximum scroll lands just past the threshold (the
// reported case). Also checks the layout basics: Notes left of the Protocol without overlap, Notes pane sticky, header sticky.
// Read-only: the Navigator open/close POST is answered locally (route.fulfill), so the user's saved Navigator state is not
// changed; "long Notes" is a spacer added to the Notes pane in the test page only. Nothing is written to the database.
// Run with the Playwright MCP: browser_run_code_unsafe with this file as `filename`; the JSON report's `failures` must be empty.
// Sign-in as in narrow_viewports_check.js (PASSWORD_FILE is served by route.fulfill, never shown in the report).
async (page) => {
  const BASE = 'http://127.0.0.1:3000';     // SciNote app under test: edit for your instance (this MCP script cannot read env vars)
  const EMAIL = 'admin@example.org';
  const PASSWORD_FILE = null;               // set to the local file with that user's password
  const TASKS = { short: 1, medium: 2, long: 4 };   // seeded "SciNote Examples" tasks with 1, 3 and 11 protocol steps
  // [width, height, deviceScaleFactor, enlarged header text: stands in for a browser minimum-font-size setting]
  const SIZES = [[1280, 800, 1], [1280, 800, 1, 20], [1280, 800, 1, 28], [1366, 768, 1], [1536, 864, 1.25], [1920, 1080, 1],
    [1920, 1080, 1.5]];
  // header first row (core: h2 18 px, status text smaller) at a minimum font size of `px`
  const BIG_TEXT = (px) => `.task-section-header h2, .task-section-header .my-module-protocol-status * { font-size: max(1em, ${px}px) !important; }`;
  const TOL = 1;   // px: scrollHeight is rounded to an integer while the layout has fractional heights (scrollY may end 1 px past it)
  const FRAMES = 40;
  const failures = [];
  const report = [];
  const fail = (m) => failures.push(m);
  if (!PASSWORD_FILE) return { failures: ['PASSWORD_FILE not set'] };
  const browser = page.context().browser();

  let state;
  {
    const ctx = await browser.newContext({ viewport: { width: 1366, height: 768 } });
    try {
      await ctx.route(BASE + '/__obt_check_pw', (r) => r.fulfill({ path: PASSWORD_FILE, contentType: 'text/plain' }));
      const p = await ctx.newPage();
      await p.goto(BASE + '/users/sign_in', { waitUntil: 'load' });
      await p.evaluate(async (email) => {
        document.querySelector('#user_email').value = email;
        document.querySelector('#user_password').value = (await (await fetch('/__obt_check_pw')).text()).trim();
      }, EMAIL);
      await Promise.all([p.waitForNavigation({ waitUntil: 'load' }), p.locator('form#new_user [type=submit]').click()]);
      if (p.url().includes('/users/sign_in')) return { failures: ['sign-in failed'] };
      state = await ctx.storageState();
    } finally { await ctx.close(); }
  }

  const HDR = '.obt-task-side-by-side > .task-section .task-protocol > .task-section-header';
  // frames in which [scrollY, scrollHeight, header height] changed vs the previous frame (after `skip` settling frames)
  const flips = (p, n, skip) => p.evaluate(([N, S, sel]) => new Promise((res) => {
    const hdr = document.querySelector(sel);
    const out = [];
    const tick = () => {
      out.push([Math.round(scrollY), document.documentElement.scrollHeight, hdr ? hdr.offsetHeight : -1].join('/'));
      if (out.length < N) requestAnimationFrame(tick);
      else { let c = 0; for (let i = S + 1; i < N; i += 1) if (out[i] !== out[i - 1]) c += 1; res({ c, seen: [...new Set(out)].slice(0, 3) }); }
    };
    requestAnimationFrame(tick);
  }), [n, skip, HDR]);
  const scrollAt = (p, y) => p.evaluate(async (yy) => {
    window.scrollTo(0, yy);
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
  }, y);

  const open = async (ctx, task, nav, longNotes, bigText) => {
    const p = await ctx.newPage();
    await p.goto(`${BASE}/modules/${task}/protocols`, { waitUntil: 'load' });
    await p.waitForSelector(HDR, { timeout: 15000 });
    if (bigText) {          // constructed stylesheet: not an inline <style>, so the page's CSP does not apply
      const got = await p.evaluate(([css, sel]) => {
        const sh = new CSSStyleSheet(); sh.replaceSync(css); document.adoptedStyleSheets = [...document.adoptedStyleSheets, sh];
        return getComputedStyle(document.querySelector(`${sel} h2`)).fontSize;
      }, [BIG_TEXT(bigText), HDR]);
      if (got !== `${bigText}px`) fail(`task ${task}: enlarged text not applied (${got})`);
    }
    await p.waitForTimeout(1500);
    const stateUrl = await p.evaluate(() => {
      const c = document.querySelector('#sciNavigationNavigatorContainer');
      return c && new URL(c.getAttribute('data-navigator-state-url'), location.href).href;
    });
    if (stateUrl) await p.route(stateUrl, (r) => r.fulfill({ status: 200, contentType: 'application/json', body: '{}' }));
    await p.evaluate(([want, longN]) => {
      const L = document.querySelector('.sci--layout');
      const isOpen = L.getAttribute('data-navigator-collapsed') !== 'true';
      if ((want === 'open') !== isOpen) window.navigatorContainer.toggleNavigatorState(want !== 'open');
      if (longN) {
        const n = document.querySelector('.obt-task-side-by-side > .obt-notes');
        const d = document.createElement('div'); d.className = 'obt-test-spacer'; d.style.height = '2000px'; n.appendChild(d);
      }
    }, [nav, longNotes]);
    await p.waitForTimeout(600);
    return p;
  };
  const geometry = (p) => p.evaluate((sel) => {
    window.scrollTo(0, 0);
    const hdr = document.querySelector(sel);
    const menu = document.querySelector('#taskSecondaryMenu');
    return { hTop: Math.round(hdr.getBoundingClientRect().top + scrollY), menuH: menu ? menu.offsetHeight : 0,
      maxY: document.documentElement.scrollHeight - innerHeight, iH: innerHeight };
  }, HDR);
  const variant = (p) => p.evaluate((sel) => {
    const hdr = document.querySelector(sel);
    return { stacked: !hdr.querySelector('.task-section-caret'), h: hdr.getBoundingClientRect().height };
  }, HDR);

  // first row usable: its title (and status / Navigator control when shown) visible, inside the header, clear of the toolbar row
  const usable = (p, nav) => p.evaluate(([sel, navState]) => {
    const hdr = document.querySelector(sel);
    const row = hdr.querySelector('.portocol-header-left-part');
    const bar = hdr.querySelector('.actions-block').getBoundingClientRect();
    const hr = hdr.getBoundingClientRect();
    const bad = [];
    const vis = (el) => el && el.getBoundingClientRect().width > 0 && getComputedStyle(el).visibility !== 'hidden';
    const stacked = !row.querySelector('.task-section-caret');
    const title = row.querySelector('.task-section-title h2');
    const status = row.querySelector('.my-module-protocol-status > *');
    if (!vis(title)) bad.push('title hidden');
    if (!stacked && !(vis(status) && status.textContent.trim())) bad.push('status control missing or without a label');
    // the "Protocol" title is never truncated (the stacked task name may end in an ellipsis by design)
    if (!stacked && title && title.scrollWidth > title.clientWidth + 1) bad.push('title clipped horizontally');
    // rendered text and controls: inside the header, above the toolbar row, inside the header's width
    // text line box, clipped horizontally to its element (a `truncate` title ends in an ellipsis inside its own box)
    const textBox = (el) => {
      const rg = document.createRange(); rg.selectNodeContents(el);
      const t = rg.getBoundingClientRect(); const e = el.getBoundingClientRect();
      const left = Math.max(t.left, e.left); const right = Math.min(t.right, e.right);
      return { top: t.top, bottom: t.bottom, left, right, width: right - left };
    };
    // the status label is never cut off: every text node of the control, at its full (unclipped) size, lies inside the control
    // and inside the clip edge (padding box) of every element from its parent up to the header that clips its overflow; a
    // clip-path on any of them is not expected at all (its shape is not evaluated), so it fails outright
    if (vis(status) && status.textContent.trim()) {
      const c = status.getBoundingClientRect();
      const walker = document.createTreeWalker(status, NodeFilter.SHOW_TEXT);
      for (let n = walker.nextNode(); n; n = walker.nextNode()) {
        if (!n.textContent.trim()) continue;
        const rg = document.createRange(); rg.selectNodeContents(n);
        const t = rg.getBoundingClientRect();
        if (!t.width) continue;
        if (t.left < c.left - 0.5 || t.right > c.right + 0.5 || t.top < c.top - 0.5 || t.bottom > c.bottom + 0.5) { bad.push('status label clipped'); break; }
        let clipped = false;
        for (let a = n.parentElement; a && a !== hdr.parentElement; a = a.parentElement) {
          const cs = getComputedStyle(a);
          if (cs.clipPath !== 'none') { bad.push(`unexpected clip-path on ${a.className || a.tagName}`); clipped = true; break; }
          if (cs.overflowX === 'visible' && cs.overflowY === 'visible') continue;
          const ar = a.getBoundingClientRect();
          const l = ar.left + a.clientLeft; const tp = ar.top + a.clientTop;
          const clip = { left: l, top: tp, right: l + a.clientWidth, bottom: tp + a.clientHeight };
          const x = cs.overflowX !== 'visible'; const y = cs.overflowY !== 'visible';
          if ((x && (t.left < clip.left - 0.5 || t.right > clip.right + 0.5)) || (y && (t.top < clip.top - 0.5 || t.bottom > clip.bottom + 0.5))) {
            bad.push(`status label clipped by ${a.className || a.tagName}`); clipped = true; break;
          }
        }
        if (clipped) break;
      }
    }
    const boxes = [['title text', title && vis(title) && textBox(title)], ['status', vis(status) && status.getBoundingClientRect()],
      ['navigator opener', vis(row.querySelector('.sci--layout--navigator-open')) && row.querySelector('.sci--layout--navigator-open').getBoundingClientRect()]];
    for (const [name, r] of boxes) {
      if (!r || !r.width) continue;
      if (r.bottom > bar.top + 0.5) bad.push(`${name} bottom ${r.bottom} over toolbar ${bar.top}`);
      if (r.top < hr.top - 0.5) bad.push(`${name} above header`);
      if (r.left < hr.left - 0.5 || r.right > hr.right + 0.5) bad.push(`${name} outside header width`);
    }
    if (stacked && navState === 'closed') {          // core shows its Navigator opener in the stacked header only while closed
      const o = row.querySelector('.sci--layout--navigator-open');
      const r = o && o.getBoundingClientRect();
      const hit = r && r.width > 0 && document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
      if (!hit || !(hit === o || o.contains(hit))) bad.push('stacked Navigator opener not clickable');
    }
    return bad;
  }, [HDR, nav]);

  for (const [w, h, dpr, big] of SIZES) {
    for (const nav of ['closed', 'open']) {
      const ctx = await browser.newContext({ viewport: { width: w, height: h }, deviceScaleFactor: dpr, storageState: state });
      try {
        for (const [kind, task] of Object.entries(TASKS)) {
          for (const longNotes of (kind === 'medium' ? [false] : [false, true])) {
            const tag = `${w}x${h}@${dpr}${big ? ` text>=${big}px` : ''} nav=${nav} ${kind}(t${task}) notes=${longNotes ? 'long' : 'short'}`;
            const p = await open(ctx, task, nav, longNotes, big);
            const g = await geometry(p);
            const T = g.hTop - 5 - g.menuH;          // the mixin stacks the header once headerTop - 5 < menu height
            const row = { tag, T, maxY: g.maxY };
            // header variants: same height
            const v0 = await variant(p);
            for (const b of await usable(p, nav)) fail(`${tag} normal header: ${b}`);
            let v1 = null;
            if (g.maxY >= T + 20) {
              await scrollAt(p, T + 20); v1 = await variant(p);
              for (const b of await usable(p, nav)) fail(`${tag} stacked header: ${b}`);
            }
            row.heights = [v0.h, v1 && v1.h];
            if (v0.stacked) fail(`${tag}: header stacked at the top`);
            if (v1 && !v1.stacked) fail(`${tag}: header did not stack at T+20`);
            if (v1 && Math.abs(v0.h - v1.h) > 0.5) fail(`${tag}: header ${v0.h}px normal vs ${v1.h}px stacked`);
            if (big && !v1) fail(`${tag}: enlarged-text case never reached the stacked header`);
            // scroll positions across the threshold
            const bad = [];
            for (let y = T - 3; y <= T + 15; y += 3) {
              if (y < 0 || y > g.maxY) continue;
              await p.evaluate((yy) => window.scrollTo(0, yy), y);
              const f = await flips(p, FRAMES, 8);
              if (f.c) bad.push(`${y}:${f.c} ${f.seen.join(' ')}`);
            }
            if (bad.length) fail(`${tag}: oscillates near the threshold ${bad.join('; ')}`);
            // wheel to the bottom (the last 250 px; a long page is first jumped close to it, so a protocol table under the pointer
            // or late-loading content cannot stall a long wheel run)
            await scrollAt(p, Math.max(0, (await geometry(p)).maxY - 250));
            await p.mouse.move(w * 0.75, h * 0.6);
            for (let i = 0; i < 6; i += 1) { await p.mouse.wheel(0, 100); await p.waitForTimeout(16); }
            await p.waitForTimeout(300);
            for (let i = 0; i < 6; i += 1) { await p.mouse.wheel(0, 60); await p.waitForTimeout(16); }
            const fb = await flips(p, FRAMES, 8);
            if (fb.c) fail(`${tag}: oscillates at the bottom ${fb.c} ${fb.seen.join(' ')}`);
            // layout basics at the bottom
            const lay = await p.evaluate((sel) => {
              const n = document.querySelector('.obt-task-side-by-side > .obt-notes').getBoundingClientRect();
              const s = document.querySelector('.obt-task-side-by-side > .task-section').getBoundingClientRect();
              const hd = document.querySelector(sel);
              return { notesR: n.right, protoL: s.left, notesTop: n.top, notesPos: getComputedStyle(document.querySelector('.obt-task-side-by-side > .obt-notes')).position,
                hdrPos: getComputedStyle(hd).position, y: scrollY, maxY: document.documentElement.scrollHeight - innerHeight };
            }, HDR);
            if (!(lay.notesR <= lay.protoL)) fail(`${tag}: Notes (${lay.notesR}) overlaps Protocol (${lay.protoL})`);
            if (lay.notesPos !== 'sticky' || lay.hdrPos !== 'sticky') fail(`${tag}: notes ${lay.notesPos}, header ${lay.hdrPos}`);
            if (Math.abs(lay.y - lay.maxY) > TOL) fail(`${tag}: wheel did not reach the bottom (${lay.y}/${lay.maxY})`);
            row.bottom = lay.y;
            await p.close();
            // the reported case: a viewport whose maximum scroll lands just past the threshold
            if (!longNotes && g.maxY > T + 40) {
              const h2 = h + (g.maxY - (T + 6));
              if (h2 <= 1600) {
                const c2 = await browser.newContext({ viewport: { width: w, height: h2 }, deviceScaleFactor: dpr, storageState: state });
                try {
                  const q = await open(c2, task, nav, false, big);
                  const g2 = await geometry(q);
                  const T2 = g2.hTop - 5 - g2.menuH;
                  // the resized page must really put the bottom inside the band the header's height change used to span
                  if (!(g2.maxY > T2 && g2.maxY <= T2 + 12)) fail(`${tag} @height ${h2}: maxY ${g2.maxY} misses the trigger band (${T2}, ${T2 + 12}]`);
                  await q.mouse.move(w * 0.75, h2 * 0.6);
                  for (let i = 0; i < Math.ceil((g2.maxY + 300) / 100); i += 1) { await q.mouse.wheel(0, 100); await q.waitForTimeout(16); }
                  await q.waitForTimeout(300);
                  for (let i = 0; i < 6; i += 1) { await q.mouse.wheel(0, 60); await q.waitForTimeout(16); }
                  const fq = await flips(q, FRAMES * 2, 8);
                  const end = await q.evaluate(() => scrollY);
                  const vq = await variant(q);
                  row.inBand = { h: h2, maxY: g2.maxY, T: T2, flips: fq.c, y: end, stacked: vq.stacked };
                  if (Math.abs(end - g2.maxY) > TOL) fail(`${tag} @height ${h2}: wheel stopped at ${end}, not the bottom ${g2.maxY}`);
                  if (!(end > T2 && end <= T2 + 12 + TOL)) fail(`${tag} @height ${h2}: resting scrollY ${end} outside the trigger band (${T2}, ${T2 + 12}]`);
                  if (!vq.stacked) fail(`${tag} @height ${h2}: header not stacked at the bottom (trigger not exercised)`);
                  for (const b of await usable(q, nav)) fail(`${tag} @height ${h2} stacked header at the bottom: ${b}`);
                  if (fq.c) fail(`${tag} @height ${h2} (maxY ${g2.maxY}, T ${g2.hTop - 5 - g2.menuH}): bottom oscillates ${fq.c} ${fq.seen.join(' ')}`);
                } finally { await c2.close(); }
              }
            }
            report.push(row);
          }
        }
      } finally { await ctx.close(); }
    }
  }
  // the reported trigger itself must have been exercised (fixture or layout changes must not silently drop that coverage)
  const inBand = report.filter((r) => r.inBand && r.inBand.stacked && r.inBand.y > r.inBand.T && r.inBand.y <= r.inBand.T + 12 + TOL);
  if (!inBand.length) fail('no case reached a stacked bottom inside the trigger band: the reported trigger was not tested');
  const line = (r) => `${r.tag}: T=${r.T} maxY=${r.maxY} header=${r.heights.join('/')} bottom=${r.bottom}`
    + (r.inBand ? ` | in-band h=${r.inBand.h} maxY=${r.inBand.maxY} y=${r.inBand.y} stacked=${r.inBand.stacked} flips=${r.inBand.flips}` : '');
  return { failures, cases: report.length, inBandCases: inBand.length, report: report.map(line) };
}
