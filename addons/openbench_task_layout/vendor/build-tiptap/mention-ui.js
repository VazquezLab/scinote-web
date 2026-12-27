// SPDX-License-Identifier: MPL-2.0
// Browser-only: unified `@` picker (People + Inventory) and the chip node view.
import { PluginKey } from '@tiptap/pm/state';
import { exitSuggestion } from '@tiptap/suggestion';
import { ySyncPluginKey } from '@tiptap/y-tiptap';
import { ObtMention, validMention, mentionKey } from './mention-node.js';

// Per-page, in-memory names (never written to the shared doc). M1c's resolver fills it for mentions made by others.
export function createNameStore() {
  const map = new Map(); const subs = new Map();
  return {
    get: (key) => map.get(key),
    set(key, value) { map.set(key, value); (subs.get(key) || []).forEach((fn) => fn()); },
    subscribe(key, fn) { if (!subs.has(key)) subs.set(key, new Set()); subs.get(key).add(fn); return () => subs.get(key).delete(fn); },
    keys: () => [...map.keys()]
  };
}

export const mentionPluginKey = new PluginKey('obtMention');

// A resolved name/code is trusted for NAME_TTL_MS only: the 60 s refresh normally renews it first; if a refresh is slow or failing,
// the name is blanked at expiry, and an expired entry is a cache miss when a chip (re)mounts (undo, collaborator edit).
export const NAME_TTL_MS = 90_000;
const isFresh = (n) => !!n && (n.state !== 'ok' || Date.now() - n.at < NAME_TTL_MS);

// Links come from this SciNote only: a plain path, nothing else is ever opened.
const localPath = (u) => (typeof u === 'string' && /^\/repositories\/\d+[/?]/.test(u) ? u : null);

// Batch resolver. One drain loop; a key stays "in flight" until its batch settles (no duplicate requests, no older answer
// overwriting a newer one). Each POST (<= 200 keys) has a deadline and one retry; after that the chips show the generic
// "unavailable" state until the next refresh. Every mounted chip is re-resolved every refreshMs, which bounds how long a name stays
// visible after the viewer loses access with the note open. Names are never seeded from picker results.
export function createResolver({ url, taskId, names, csrf, refreshMs = 60_000, timeoutMs = 8_000 }) {
  const MAX_BATCH = 200;
  const queue = new Set(), inflight = new Set(), mounted = new Map();   // mounted: key -> number of chips showing it
  let draining = false;
  const parts = (key) => { const i = key.indexOf(':'); return { kind: key.slice(0, i), id: key.slice(i + 1) }; };
  async function post(chunk) {
    for (let attempt = 0; attempt < 2; attempt++) {
      try {
        const r = await fetch(url, {
          method: 'POST', credentials: 'same-origin', signal: AbortSignal.timeout(timeoutMs),
          headers: { 'Content-Type': 'application/json', Accept: 'application/json', 'X-CSRF-Token': csrf() },
          body: JSON.stringify({ task_id: taskId, tags: chunk.map(parts) })
        });
        if (r.status === 403 || r.status === 404) return { denied: true };
        if (!r.ok) throw new Error(`HTTP ${r.status}`);
        const j = await r.json();
        return { tags: Array.isArray(j?.tags) ? j.tags : [] };
      } catch { /* deadline, network or server error: retry once */ }
    }
    return { failed: true };
  }
  async function drain() {
    if (draining) return;
    draining = true;
    try {
      while (queue.size) {
        const chunk = [...queue].slice(0, MAX_BATCH);
        chunk.forEach((k) => { queue.delete(k); inflight.add(k); });
        const res = await post(chunk);
        chunk.forEach((k, n) => {
          inflight.delete(k);
          const t = res.tags?.[n], want = parts(k);
          const ok = t && t.state === 'ok' && t.kind === want.kind && t.id === want.id && typeof t.name === 'string';
          names.set(k, ok ? { state: 'ok', name: t.name, code: typeof t.code === 'string' ? t.code : '', url: localPath(t.url), inventoryUrl: localPath(t.inventory_url), archived: t.archived === true, at: Date.now() } : { state: 'unavailable' });
        });
      }
    } finally { draining = false; }
  }
  const enqueue = (k) => { if (!inflight.has(k)) queue.add(k); if (!draining) queueMicrotask(drain); };
  const timers = [];
  timers.push(setInterval(() => { for (const k of mounted.keys()) enqueue(k); }, refreshMs));
  timers.push(setInterval(() => {                       // expiry sweep: never show a name past its TTL, even while a refresh is pending
    for (const k of mounted.keys()) if (!isFresh(names.get(k))) { names.set(k, { state: 'pending' }); enqueue(k); }
  }, 5_000));
  return {
    stop() { timers.forEach(clearInterval); },          // page teardown (Turbolinks navigation)
    mount(key) {
      mounted.set(key, (mounted.get(key) || 0) + 1);
      const n = names.get(key);
      if (!isFresh(n)) { names.set(key, { state: 'pending' }); enqueue(key); }
      else if (n.state !== 'ok') enqueue(key);          // pending/unavailable: keep the fallback visible but look it up again (deduplicated)
    },
    unmount(key) { const n = (mounted.get(key) || 1) - 1; if (n <= 0) { mounted.delete(key); queue.delete(key); } else mounted.set(key, n); },
    refreshNow() { for (const k of mounted.keys()) enqueue(k); }
  };
}

export function mentionExtension({ searchUrl, taskId, names, resolver, liveRegion, onOpen, openItem, onUsed }) {
  const openMention = (node) => {
    const { kind, id } = node.attrs;
    const n = kind === 'item' && validMention(kind, id) ? names.get(mentionKey(kind, id)) : null;
    if (!openItem || !isFresh(n) || n.state !== 'ok' || !n.url) return false;
    setTimeout(() => openItem(n), 0);                   // after this click's own handlers: an open item card closes on clicks outside it
    return true;
  };
  return ObtMention.extend({
    addNodeView() {
      return ({ node }) => {
        const dom = document.createElement('span');
        dom.className = 'obt-mention'; dom.contentEditable = 'false';
        const { kind, id } = node.attrs;
        const valid = validMention(kind, id);               // validate BEFORE building keys or touching the store
        const key = valid ? mentionKey(kind, id) : null;
        if (valid) { dom.dataset.kind = kind; dom.dataset.id = id; }
        dom.addEventListener('click', (e) => { if (e.button === 0 && !e.shiftKey && !e.ctrlKey && !e.metaKey) openMention(node); });
        dom.addEventListener('keydown', (e) => { if (e.key === 'Enter' && openMention(node)) e.preventDefault(); });
        let expiry = null;
        const paint = () => {
          const got = valid ? names.get(key) : { state: 'unavailable' };
          const n = isFresh(got) ? got : null;               // an expired name is never painted
          clearTimeout(expiry);                               // and it is un-painted exactly at its TTL (the sweep only re-queues)
          if (n?.state === 'ok') expiry = setTimeout(paint, Math.max(0, n.at + NAME_TTL_MS - Date.now()) + 10);
          const fallback = kind === 'user' ? 'person' : 'item';
          dom.textContent = n?.state === 'unavailable' ? '@Unavailable reference' 
            : `@${n?.name || fallback}${n?.archived ? ' (archived)' : ''}`;   // textContent only, never innerHTML
          dom.dataset.state = n?.state || 'pending';
          dom.title = n?.url ? `${n.code} (click to open the item)` : n?.code || '';
          dom.style.cursor = n?.url ? 'pointer' : '';
          if (n?.url) { dom.tabIndex = 0; dom.setAttribute('role', 'link'); } else { dom.removeAttribute('tabindex'); dom.removeAttribute('role'); }
        };
        paint();
        const off = valid ? names.subscribe(key, paint) : () => {};
        if (valid) resolver?.mount(key);
        return { dom, destroy: () => { clearTimeout(expiry); off(); if (valid) resolver?.unmount(key); }, ignoreMutation: () => true,
                 stopEvent: (e) => e.type === 'keydown' && e.target === dom };
      };
    }
  }).configure({
    suggestion: {
      char: '@',
      pluginKey: mentionPluginKey,
      allowSpaces: true,
      allowedPrefixes: [' ', ' '],          // line start is allowed too; `a@b.com` is not
      debounce: 150,
      // A collaborator's (remote) transaction may never OPEN a local popup. It may keep an already-open one open (closing on every
      // remote keystroke makes the picker unusable in a busy note); the range is recomputed from the local selection on every
      // transaction, a remote delete of our "@query" closes it, and `command` re-checks the "@" before inserting.
      // (shouldShow runs while the new state is applied, so editor.state is still the previous state here.)
      shouldShow: ({ editor, transaction }) => !transaction.getMeta(ySyncPluginKey)?.isChangeOrigin
        || !!mentionPluginKey.getState(editor.state)?.active,
      allow: ({ range, state }) => state.doc.textBetween(range.from, range.to).length <= 60,
      items: async ({ query, signal }) => {
        try {
          const r = await fetch(`${searchUrl}?task_id=${encodeURIComponent(taskId)}&q=${encodeURIComponent(query)}`,
                                { credentials: 'same-origin', headers: { Accept: 'application/json' }, signal: AbortSignal.any([signal, AbortSignal.timeout(8000)]) });
          if (!r.ok) return [{ error: `Search failed (HTTP ${r.status})` }];
          const j = await r.json();
          return [
            ...(j.people || []).map((p) => ({ group: 'People', kind: 'user', id: p.id, name: p.name, email: typeof p.email === 'string' ? p.email : '', query })),
            ...(j.inventory || []).map((i) => ({ group: 'Inventory', kind: 'item', id: i.id, name: i.name, code: i.code, inventory: i.inventory, query }))
          ];
        } catch (e) {
          if (e.name === 'AbortError' && signal.aborted) return [];       // superseded by a newer query
          return [{ error: 'Search unavailable' }];                       // network error or the 8 s deadline
        }
      },
      command: ({ editor, props: item }) => {
        if (!editor.isEditable) return;                                    // never write after edit access was removed
        if (!item || item.error || !validMention(item.kind, item.id)) return;
        // read the ACTIVE range from the current plugin state (not the callback's), and require its text to be exactly the query
        // that produced this result
        const live = mentionPluginKey.getState(editor.state);
        if (!live?.active || !live.range) return;
        const range = live.range;
        if (editor.state.doc.textBetween(range.from, range.to, '\n', '\n') !== `@${item.query}`) return;
        if (item.used) { exitSuggestion(editor.view, mentionPluginKey); onUsed(editor, item, range); return; }   // the form first, then the text
        editor.chain().focus().insertContentAt(range, [{ type: 'mention', attrs: { kind: item.kind, id: item.id } }, { type: 'text', text: ' ' }]).run();
      },
      render: () => popupRenderer(liveRegion, onOpen, !!onUsed)
    }
  });
}

function popupRenderer(liveRegion, onOpen, canUse) {
  let el = null, items = [], active = -1, props = null, loading = false;
  const selectable = (i) => i >= 0 && i < items.length && !items[i].error;
  const announce = (t) => { if (liveRegion) liveRegion.textContent = t; };
  const editorDom = () => props?.editor?.view?.dom;
  const setAria = (open) => {
    const d = editorDom(); if (!d) return;
    if (open) { d.setAttribute('aria-expanded', 'true'); d.setAttribute('aria-controls', 'obt-mention-list'); d.setAttribute('aria-autocomplete', 'list'); }
    else { ['aria-expanded', 'aria-controls', 'aria-activedescendant', 'aria-autocomplete'].forEach((a) => d.removeAttribute(a)); }
  };
  const optId = (i) => `obt-mopt-${i}`;
  const position = () => {
    const r = props?.clientRect?.(); if (!r || !el) return;
    const w = el.offsetWidth || 320, h = el.offsetHeight || 200;
    el.style.left = `${Math.max(8, Math.min(r.left, window.innerWidth - w - 8))}px`;
    el.style.top = `${r.bottom + 4 + h > window.innerHeight ? Math.max(8, r.top - h - 4) : r.bottom + 4}px`;
  };
  const select = (i, used = false) => { if (selectable(i)) props.command(used ? { ...items[i], used } : items[i]); };
  const draw = () => {
    if (!el) return;
    el.textContent = '';
    if (loading && !items.length) { const s = document.createElement('div'); s.className = 'obt-mstate'; s.textContent = 'Searching…'; el.appendChild(s); announce('Searching'); setActive(-1); return; }
    if (!items.length) { const s = document.createElement('div'); s.className = 'obt-mstate'; s.textContent = 'No matches'; el.appendChild(s); announce('No matches'); setActive(-1); return; }
    const err = items.find((x) => x.error);
    if (err && items.every((x) => x.error)) { const s = document.createElement('div'); s.className = 'obt-mstate obt-merror'; s.textContent = err.error; el.appendChild(s); announce(err.error); setActive(-1); return; }
    let group = null, groupEl = null;
    items.forEach((it, i) => {
      if (it.error) { const s = document.createElement('div'); s.className = 'obt-mstate obt-merror'; s.textContent = it.error; el.appendChild(s); return; }
      if (it.group !== group) {
        group = it.group; groupEl = document.createElement('div'); groupEl.setAttribute('role', 'group');
        const hid = `obt-mgrp-${group}`; const h = document.createElement('div'); h.id = hid; h.className = 'obt-mgroup'; h.textContent = group;
        groupEl.setAttribute('aria-labelledby', hid); groupEl.appendChild(h); el.appendChild(groupEl);
      }
      const o = document.createElement('div');
      o.id = optId(i); o.setAttribute('role', 'option'); o.className = 'obt-moption';
      const main = document.createElement('span'); main.textContent = it.name; o.appendChild(main);
      if (it.kind === 'user') {                    // same-name people: email on a second line, as core's @-picker shows it to team readers
        o.classList.add('obt-mperson'); main.dir = 'auto';        // isolate RTL / emoji names from the email
        if (it.email) { const sub = document.createElement('span'); sub.className = 'obt-msub obt-memail'; sub.dir = 'ltr'; sub.textContent = ` ${it.email}`; o.appendChild(sub); }
      }
      if (it.kind === 'item') { const sub = document.createElement('span'); sub.className = 'obt-msub'; sub.textContent = ` ${it.code || ''} · ${it.inventory || ''}`; o.appendChild(sub);
        if (canUse) {
          const use = document.createElement('button'); use.type = 'button'; use.tabIndex = -1; use.className = 'obt-muse'; use.textContent = 'Used…';
          use.title = 'Record that it was used (Shift+Enter)';
          use.addEventListener('mousedown', (e) => { e.preventDefault(); e.stopPropagation(); select(i, true); });
          o.appendChild(use);
        }
      }
      o.addEventListener('mousedown', (e) => { e.preventDefault(); select(i); });
      groupEl.appendChild(o);
    });
    const people = items.filter((x) => x.kind === 'user').length, inv = items.filter((x) => x.kind === 'item').length;
    announce(`${people} people, ${inv} inventory items${canUse && inv ? '. Shift+Enter records a use' : ''}`);
    setActive(selectable(active) ? active : items.findIndex((x) => !x.error));
  };
  function setActive(i) {
    active = i;
    el?.querySelectorAll('[role=option]').forEach((o) => o.setAttribute('aria-selected', String(o.id === optId(i))));
    const d = editorDom(); if (d) { if (i >= 0) d.setAttribute('aria-activedescendant', optId(i)); else d.removeAttribute('aria-activedescendant'); }
    el?.querySelector(`#${optId(i)}`)?.scrollIntoView({ block: 'nearest' });
  }
  const move = (dir) => {                         // returns whether the key was used (an empty picker leaves the caret keys alone)
    if (!items.some((x) => !x.error)) return false;
    let i = active;
    do { i = (i + dir + items.length) % items.length; } while (!selectable(i));
    setActive(i);
    return true;
  };
  // fixed-position popup: follow the trigger on scroll/resize (closing on scroll broke typing, because the caret scrolls into view)
  let raf = 0;
  const follow = () => { if (!raf) raf = requestAnimationFrame(() => { raf = 0; position(); }); };
  const open = (p) => {
    if (!el) onOpen?.(p.editor);                        // the toolbar's menus / the "/" list close first (one popup at a time)
    props = p;
    if (!el) { window.addEventListener('scroll', follow, true); window.addEventListener('resize', follow); }
    if (!el) { el = document.createElement('div'); el.id = 'obt-mention-list'; el.className = 'obt-mpopup'; el.setAttribute('role', 'listbox'); el.setAttribute('aria-label', 'Mention a person or inventory item'); document.body.appendChild(el); }
    setAria(true);
  };
  return {
    onBeforeStart: (p) => { open(p); loading = true; items = []; draw(); position(); },
    // p.loading: Tiptap reports a search still running (each keystroke restarts it); show "Searching…", never "No matches", then
    onStart: (p) => { open(p); loading = !!p.loading; items = p.items || []; active = -1; draw(); position(); },
    // a changed query clears old options at once: nothing from the previous query can be selected while the new one loads
    onBeforeUpdate: (p) => {
      const changed = p.query !== props?.query; props = p; loading = true;
      if (changed) { items = []; active = -1; draw(); position(); }
    },
    onUpdate: (p) => { props = p; loading = !!p.loading; items = p.items || []; draw(); position(); },
    onKeyDown: ({ event }) => {
      if (event.isComposing || event.keyCode === 229) return false;    // IME confirmation is not a picker command
      if (event.key === 'ArrowDown') return move(1);
      if (event.key === 'ArrowUp') return move(-1);
      if (event.key === 'Enter' && event.shiftKey && canUse && items[active]?.kind === 'item') { select(active, true); return true; }
      if (event.key === 'Enter') { if (selectable(active)) { select(active); return true; } return false; }
      if (event.key === 'Tab') { if (selectable(active)) { select(active); return true; } return false; }   // never trap Tab
      if (event.key === 'Escape') { exitSuggestion(props.editor.view, mentionPluginKey); return true; }
      return false;
    },
    onExit: () => { window.removeEventListener('scroll', follow, true); window.removeEventListener('resize', follow); cancelAnimationFrame(raf); raf = 0; setAria(false); el?.remove(); el = null; items = []; active = -1; announce(''); }
  };
}

// Close an open picker (used when edit access is removed).
export function closeMentionPicker(editor) { try { if (mentionPluginKey.getState(editor.state)?.active) exitSuggestion(editor.view, mentionPluginKey); } catch { /* nothing open */ } }
