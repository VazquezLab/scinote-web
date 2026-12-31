// SPDX-License-Identifier: MPL-2.0
// Dark mode in the browser. The build step appends color_map.js, the editor CSS and this file to application_pack.js, which
// layouts/application, shareable_links and sign_in_halt load in <head>, so the theme is set before the first paint.
//
// - <html data-obt-theme="light|dark|system"> selects the CSS color-scheme (overrides.css); data-obt-dark marks "dark now".
// - The mode comes from <meta name="obt-theme"> (signed-in users); without it, "system" (Match System Default).
// - Gear menu entries are the links #obt-theme-light|dark|system.
// - Same-origin iframes (TinyMCE, the sequence editor) get the same attributes.
// - Colors a user typed into rich text are adjusted on screen with generated CSS rules. Content is never changed.
(() => {
  if (window.obtTheme) return;
  const MODES = ['light', 'dark', 'system'];
  const EDITOR_CSS = window.obtDarkEditorCss || '';
  const color = window.obtDarkColor;
  // an older browser ignores light-dark(): it must stay wholly light, so it gets no theme attributes and no added styles
  const supported = !!window.CSS?.supports?.('color', 'light-dark(red, red)');
  // where user-authored rich text is shown
  const CONTENT = ':is(.view-text-element, .tinymce-view, .rtf-view, #obt-editor, .obt-notes__fallback, .obt-versions, .ProseMirror)';
  const systemDark = window.matchMedia('(prefers-color-scheme: dark)');

  const meta = (name) => document.querySelector(`meta[name="${name}"]`);
  const mode = () => {
    const value = meta('obt-theme')?.content;
    return MODES.includes(value) ? value : 'system';
  };

  function setAttributes(doc) {
    if (!supported) return;
    const current = mode();
    const root = doc.documentElement;
    const dark = current === 'dark' || (current === 'system' && systemDark.matches);
    if (root.getAttribute('data-obt-theme') !== current) root.setAttribute('data-obt-theme', current);
    if (root.hasAttribute('data-obt-dark') !== dark) root.toggleAttribute('data-obt-dark', dark);
  }

  // ---- user-authored inline colors -----------------------------------------------------------------------------------
  const probe = document.createElement('canvas').getContext('2d', { willReadFrequently: true });
  const parsed = (value) => {
    probe.clearRect(0, 0, 1, 1);
    probe.fillStyle = 'rgba(0, 0, 0, 0)';
    probe.fillStyle = value;
    probe.fillRect(0, 0, 1, 1);
    const [r, g, b, a] = probe.getImageData(0, 0, 1, 1).data;
    return a ? { rgb: [r, g, b], alpha: a / 255 } : null;
  };
  const dark = (value, role) => {
    const c = value && parsed(value);
    const mapped = c && color.map(c.rgb, role);
    return mapped ? `rgba(${mapped.join(', ')}, ${+c.alpha.toFixed(3)})` : null;
  };

  const states = new WeakMap(); // document -> { sheet, seen }
  function stateOf(doc) {
    let state = states.get(doc);
    if (!state) {
      const sheet = new doc.defaultView.CSSStyleSheet();
      doc.adoptedStyleSheets = [...doc.adoptedStyleSheets, sheet];
      state = { sheet, seen: new Set() };
      states.set(doc, state);
    }
    return state;
  }

  // one rule per distinct style attribute, so a re-render with the same style is already covered
  function adjust(doc, el, scope) {
    const key = el.getAttribute('style');
    const state = stateOf(doc);
    if (state.seen.has(key)) return;
    state.seen.add(key);
    const rules = [];
    [['color', 'text'], ['background-color', 'surface']].forEach(([property, role]) => {
      const original = el.style.getPropertyValue(property);
      const mapped = dark(original, role);
      if (mapped) rules.push(`${property}: light-dark(${original}, ${mapped}) !important`);
    });
    if (!rules.length) return;
    const match = `[style="${window.CSS.escape(key)}"]`;
    state.sheet.insertRule(`@media screen { ${scope} ${match}, ${scope}${match} { ${rules.join('; ')}; } }`,
      state.sheet.cssRules.length);
  }

  // ---- watching a document ------------------------------------------------------------------------------------------
  function watch(doc, scope, inScope, onNode) {
    // the cheap test on the style text comes first: most changed styles are sizes and positions
    const check = (el) => {
      if (supported && /color|background/i.test(el.getAttribute('style') || '') && inScope(el)) adjust(doc, el, scope);
    };
    const scan = (node) => {
      if (node.nodeType !== 1) return;
      check(node);
      node.querySelectorAll('[style]').forEach(check);
      if (onNode) onNode(node);
    };
    new doc.defaultView.MutationObserver((records) => {
      records.forEach((record) => {
        if (record.type === 'attributes') check(record.target);
        else record.addedNodes.forEach(scan);
      });
    }).observe(doc.documentElement, { childList: true, subtree: true, attributes: true, attributeFilter: ['style'] });
    scan(doc.documentElement);
  }

  // ---- same-origin iframes ------------------------------------------------------------------------------------------
  const framed = new WeakSet(); // iframe documents already set up
  function mirror(frame) {
    if (!supported) return;
    let doc;
    try {
      doc = frame.contentDocument;
    } catch (e) {
      return; // another origin (Office Online, MarvinJS): not ours to theme
    }
    if (!doc?.documentElement || !doc.body) return;
    setAttributes(doc);

    if (frame.closest('.tox') && !framed.has(doc)) { // a TinyMCE editor body
      framed.add(doc);
      const sheet = new doc.defaultView.CSSStyleSheet();
      sheet.replaceSync(EDITOR_CSS);
      doc.adoptedStyleSheets = [...doc.adoptedStyleSheets, sheet]; // adopted sheets apply after the document's own
      watch(doc, ':root', () => true);
    }

    // the sequence editor: its library stylesheet has its own dark copy, loaded right after the original
    const ove = meta('obt-dark-ove')?.content;
    const original = ove && doc.querySelector('link[href*="/vendor/ove/ove"]');
    if (original && !doc.getElementById('obt-dark-ove')) {
      const link = doc.createElement('link');
      link.id = 'obt-dark-ove';
      link.rel = 'stylesheet';
      link.href = ove;
      original.after(link);
    }
  }

  // TinyMCE writes its iframe document after inserting it, without a reliable load event
  const frames = () => [50, 400, 1500].forEach((delay) => setTimeout(() => {
    document.querySelectorAll('iframe').forEach(mirror);
  }, delay));

  // ---- gear menu and saving -----------------------------------------------------------------------------------------
  const items = () => {
    const current = mode();
    document.querySelectorAll('a[href^="#obt-theme-"]').forEach((a) => {
      const value = String(a.getAttribute('href') === `#obt-theme-${current}`);
      if (a.getAttribute('aria-current') !== value) a.setAttribute('aria-current', value);
    });
  };

  function sync() {
    setAttributes(document);
    items();
    document.querySelectorAll('iframe').forEach(mirror);
  }

  let latest = 0; // saves can overtake each other: only the newest choice may roll back
  let saved = null; // the last mode the server is known to hold
  // the live <meta>, looked up each time: a Turbolinks visit replaces it
  const show = (value) => {
    const tag = meta('obt-theme');
    if (tag) tag.content = value;
    sync();
  };

  async function choose(next) {
    const tag = meta('obt-theme');
    if (!tag || !MODES.includes(next)) return;
    latest += 1;
    const request = latest;
    if (saved === null) saved = tag.content;
    show(next);
    try {
      const response = await fetch('/user_settings/theme', {
        method: 'PUT',
        credentials: 'same-origin',
        headers: {
          'Content-Type': 'application/json',
          Accept: 'application/json',
          'X-CSRF-Token': meta('csrf-token')?.content || ''
        },
        body: JSON.stringify({ user_setting: { value: { mode: next } } })
      });
      // an expired session or CSRF token answers with a redirect, not an error
      if (response.redirected || response.status !== 200) throw new Error(`theme: ${response.status}`);
      if (request !== latest) {
        if (saved !== null) saved = next; // the older of two saves landed: that is what the newer one would fall back to
        return;
      }
      saved = null;
      window.Turbolinks?.clearCache(); // cached pages carry the old meta
    } catch (e) {
      if (request !== latest) return;
      show(saved);
      saved = null;
      window.HelperModule?.flashAlertMsg(meta('obt-theme-error')?.content || e.message, 'danger');
    }
  }

  document.addEventListener('click', (event) => {
    const link = event.target.closest?.('a[href^="#obt-theme-"]');
    if (!link) return;
    event.preventDefault(); // no stopPropagation: the menu still closes
    choose(link.getAttribute('href').slice('#obt-theme-'.length));
  }, true);

  setAttributes(document);
  watch(document, CONTENT, (el) => !!el.closest(CONTENT), (node) => {
    if (node.matches('a[href^="#obt-theme-"]') || node.querySelector('a[href^="#obt-theme-"]')) items();
    if (node.tagName === 'IFRAME' || node.querySelector('iframe')) frames();
  });
  document.addEventListener('load', (event) => { if (event.target.tagName === 'IFRAME') mirror(event.target); }, true);
  window.addEventListener('tinyMCEOpened', frames);
  systemDark.addEventListener('change', sync);
  ['DOMContentLoaded', 'turbolinks:render', 'turbolinks:load'].forEach((name) => document.addEventListener(name, sync));
  window.obtTheme = { sync };
})();
