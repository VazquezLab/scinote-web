// SPDX-License-Identifier: MPL-2.0
// Browser-only UI primitives for the Notes toolbar, bubble / "+" menus and the "/" list: ONE popup owner per editor (at most one menu,
// chooser or list open; opening one closes the others), APG menu (menu button pattern) and a small chooser panel. Plain DOM.
// Popups live in <body>, are position: fixed, clamped to the viewport and anchored to a rectangle captured when they open (they never
// depend on the element that opened them staying visible).
import { displayId, ariaId } from './shortcuts.js';

export function createPopupOwner() {
  let current = null;                                  // { el, close(reason) }
  const owner = {
    current: () => current,
    isOpen: () => !!current,
    // registers a popup; closes the previous one first
    open(popup) { owner.closeAll('replaced'); current = popup; return popup; },
    release(popup) { if (current === popup) current = null; },
    closeAll(reason = 'closed') { const c = current; current = null; if (c) c.close(reason); },
    contains: (node) => !!(current && node && current.el.contains(node))
  };
  return owner;
}

const clamp = (el, rect) => {
  const w = el.offsetWidth || 240, h = el.offsetHeight || 200, m = 8;
  const left = Math.max(m, Math.min(rect.left, window.innerWidth - w - m));
  const below = rect.bottom + 4;
  const top = below + h > window.innerHeight - m && rect.top - h - 4 > m ? rect.top - h - 4 : Math.max(m, Math.min(below, window.innerHeight - h - m));
  el.style.left = `${left}px`; el.style.top = `${top}px`;
};
const rectOf = (x) => (x && typeof x.getBoundingClientRect === 'function' ? x.getBoundingClientRect() : x);

let seq = 0;
// APG menu. items: { label, hint?, sc? (a shortcuts.js id), disabled?, role?: 'menuitem'|'menuitemradio', checked?, run() } | { separator: true }
// | { group: 'Name' }. onDone(how): 'run' | 'escape' | 'tab' | 'outside' | 'replaced' | <revocation reason>.
export function openMenu(owner, { anchor, label, items, onDone }) {
  const id = `obt-menu-${++seq}`;
  const el = document.createElement('div');
  el.className = 'obt-menu'; el.id = id; el.setAttribute('role', 'menu'); el.setAttribute('aria-label', label); el.tabIndex = -1;
  const entries = [];
  let groupEl = el;
  for (const it of items) {
    if (it.separator) { const s = document.createElement('div'); s.setAttribute('role', 'separator'); s.className = 'obt-menu__sep'; el.append(s); groupEl = el; continue; }
    if (it.group) {
      groupEl = document.createElement('div'); groupEl.setAttribute('role', 'group');
      const h = document.createElement('div'); h.className = 'obt-menu__group'; h.id = `${id}-g${entries.length}`; h.textContent = it.group;
      groupEl.setAttribute('aria-labelledby', h.id); groupEl.append(h); el.append(groupEl); continue;
    }
    const b = document.createElement('div');
    b.className = 'obt-menu__item'; b.setAttribute('role', it.role || 'menuitem'); b.tabIndex = -1;
    if (it.role === 'menuitemradio') b.setAttribute('aria-checked', String(!!it.checked));
    if (it.disabled) { b.setAttribute('aria-disabled', 'true'); b.classList.add('is-disabled'); }
    const main = document.createElement('span'); main.className = 'obt-menu__label'; main.textContent = it.label; b.append(main);
    if (it.swatch) { const sw = document.createElement('span'); sw.className = 'obt-menu__swatch'; sw.style.cssText = it.swatch; sw.setAttribute('aria-hidden', 'true'); b.prepend(sw); }
    if (it.hint) { const h = document.createElement('span'); h.className = 'obt-menu__hint'; h.textContent = it.hint; b.append(h); }
    // (shortcut text and aria-keyshortcuts both from shortcuts.js: ARIA key names, never the macOS glyphs)
    if (it.sc) { const k = document.createElement('kbd'); k.className = 'obt-menu__kbd'; k.textContent = displayId(it.sc); b.append(k); b.setAttribute('aria-keyshortcuts', ariaId(it.sc)); }
    if (it.title) b.title = it.title;
    b.addEventListener('pointerdown', (e) => e.preventDefault());
    b.addEventListener('click', () => activate(entries.findIndex((x) => x.b === b)));
    groupEl.append(b); entries.push({ b, it });
  }
  let done = false;
  const finish = (how) => {
    if (done) return; done = true;
    document.removeEventListener('pointerdown', outside, true); window.removeEventListener('resize', relayout);
    owner.release(popup); el.remove(); onDone?.(how);
  };
  const popup = { el, close: finish };
  const focusAt = (i) => { if (!entries.length) return; const n = (i + entries.length) % entries.length; entries.forEach((x, k) => { x.b.tabIndex = k === n ? 0 : -1; }); entries[n].b.focus(); };
  const index = () => entries.findIndex((x) => x.b === document.activeElement);
  function activate(i) {
    const e = entries[i]; if (!e || e.it.disabled) return;
    finish('run'); e.it.run?.();
  }
  el.addEventListener('keydown', (e) => {
    const i = index();
    if (e.key === 'ArrowDown') { e.preventDefault(); focusAt(i + 1); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); focusAt(i - 1); }
    else if (e.key === 'Home') { e.preventDefault(); focusAt(0); }
    else if (e.key === 'End') { e.preventDefault(); focusAt(entries.length - 1); }
    else if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); activate(i); }
    else if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); finish('escape'); }
    else if (e.key === 'Tab') { finish('tab'); }          // onDone focuses the trigger; the browser's Tab then moves on from it
    else if (e.key.length === 1 && /\S/.test(e.key) && !e.ctrlKey && !e.metaKey && !e.altKey) {   // first-letter typeahead
      const k = e.key.toLowerCase();
      for (let s = 1; s <= entries.length; s++) { const n = (i + s) % entries.length; if (entries[n].it.label.toLowerCase().startsWith(k)) { focusAt(n); break; } }
    }
  });
  const outside = (e) => { if (!el.contains(e.target)) finish('outside'); };
  const rect = rectOf(anchor);
  const relayout = () => clamp(el, rect);
  owner.open(popup);
  document.body.append(el);
  clamp(el, rect);
  document.addEventListener('pointerdown', outside, true); window.addEventListener('resize', relayout);
  focusAt(Math.max(0, entries.findIndex((x) => x.it.checked && !x.it.disabled)));
  return popup;
}

// A small labelled panel (role=dialog, non-modal) for choosers: build(body, close) fills it and returns the element to focus first.
// Escape closes ('escape'); clicking outside closes ('outside'); Tab stays inside (cycles) so a chooser never leaks focus into the page.
export function openPanel(owner, { anchor, label, build, onDone }) {
  const el = document.createElement('div');
  el.className = 'obt-panel'; el.setAttribute('role', 'dialog'); el.setAttribute('aria-label', label);
  const h = document.createElement('div'); h.className = 'obt-panel__title'; h.textContent = label; el.append(h);
  let done = false;
  const finish = (how) => {
    if (done) return; done = true;
    document.removeEventListener('pointerdown', outside, true);
    owner.release(popup); el.remove(); onDone?.(how);
  };
  const popup = { el, close: finish };
  const outside = (e) => { if (!el.contains(e.target)) finish('outside'); };
  el.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); finish('escape'); return; }
    if (e.key === 'Tab') {
      const f = [...el.querySelectorAll('button, input, select, textarea, [tabindex="0"]')].filter((x) => !x.disabled && x.offsetParent !== null);
      if (!f.length) return;
      const i = f.indexOf(document.activeElement);
      if (e.shiftKey && i <= 0) { e.preventDefault(); f[f.length - 1].focus(); } else if (!e.shiftKey && i === f.length - 1) { e.preventDefault(); f[0].focus(); }
    }
  });
  owner.open(popup);
  const first = build(el, finish);
  document.body.append(el);
  clamp(el, rectOf(anchor));
  document.addEventListener('pointerdown', outside, true);
  const f = first || el.querySelector('input, button');
  f?.focus();
  if (f && typeof f.select === 'function') f.select();   // synchronously: a deferred select() could swallow the first typed characters
  return popup;
}

// Filterable listbox inside a panel (Symbol chooser): options { label, name, value }; pick(option) on Enter / click.
export function buildFilterList(body, { options, placeholder, pick, live }) {
  const input = document.createElement('input');
  input.type = 'text'; input.className = 'obt-panel__filter'; input.setAttribute('aria-label', placeholder); input.placeholder = placeholder;
  input.setAttribute('role', 'combobox'); input.setAttribute('aria-autocomplete', 'list'); input.setAttribute('aria-expanded', 'true');
  const list = document.createElement('div'); list.className = 'obt-panel__list'; list.setAttribute('role', 'listbox'); list.id = `obt-flist-${++seq}`;
  list.setAttribute('aria-label', placeholder);
  input.setAttribute('aria-controls', list.id);
  let shown = [], active = 0;
  const render = () => {
    const q = input.value.trim().toLowerCase();
    shown = options.filter((o) => !q || o.name.toLowerCase().includes(q) || o.label.toLowerCase().includes(q));
    list.textContent = '';
    shown.forEach((o, i) => {
      const d = document.createElement('div'); d.id = `${list.id}-${i}`; d.className = 'obt-panel__opt'; d.setAttribute('role', 'option');
      const g = document.createElement('span'); g.className = 'obt-panel__glyph'; g.textContent = o.label;
      const n = document.createElement('span'); n.className = 'obt-panel__name'; n.textContent = o.name;
      d.append(g, n); d.setAttribute('aria-label', `${o.label} ${o.name}`);
      d.addEventListener('pointerdown', (e) => e.preventDefault());
      d.addEventListener('click', () => pick(o));
      list.append(d);
    });
    active = Math.min(active, Math.max(0, shown.length - 1));
    mark();
    if (live) live.textContent = `${shown.length} symbols`;
  };
  const mark = () => {
    [...list.children].forEach((c, i) => c.setAttribute('aria-selected', String(i === active)));
    if (shown.length) { input.setAttribute('aria-activedescendant', `${list.id}-${active}`); list.children[active]?.scrollIntoView({ block: 'nearest' }); }
    else input.removeAttribute('aria-activedescendant');
  };
  input.addEventListener('input', () => { active = 0; render(); });
  input.addEventListener('keydown', (e) => {
    if (e.key === 'ArrowDown') { e.preventDefault(); active = Math.min(shown.length - 1, active + 1); mark(); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); active = Math.max(0, active - 1); mark(); }
    else if (e.key === 'Enter') { e.preventDefault(); if (shown[active]) pick(shown[active]); }
  });
  body.append(input, list);
  render();
  return input;
}
