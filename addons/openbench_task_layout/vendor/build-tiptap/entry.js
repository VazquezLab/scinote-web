// SPDX-License-Identifier: MPL-2.0
// Collaborative Notes client (task page pane): Tiptap + Yjs + Hocuspocus. "Saved" == the server committed a snapshot containing our
// exact local state (together with the SciNote copy of the note).
import * as Y from 'yjs';
import { Editor, Extension } from '@tiptap/core';
import { Plugin } from '@tiptap/pm/state';
import { ySyncPluginKey, yUndoPluginKey } from '@tiptap/y-tiptap';
import { schemaExtensions, schemaFingerprint, FIELD } from './schema.js';
import { ObtImage } from './legacy.js';
import { yXmlFragmentToProsemirrorJSON } from '@tiptap/y-tiptap';
import { splitTokens } from './tokens.js';
import { markdown, toMarkdown, exportReport, formulaImport } from './markdown.js';
import { REFUSED, LEFT_OUT, MARKED, stripDroppedImages, classify, lostFiles, sliceIsEmpty } from './paste-guard.js';
import { positionOf, precheck, uploadImage, anchorAt, insertImages, placement } from './upload.js';
import Collaboration from '@tiptap/extension-collaboration';
import { HocuspocusProvider } from '@hocuspocus/provider';
import { watchConcurrentDuplicates } from './concurrent-dupes.js';
import { mentionExtension, createNameStore, createResolver, closeMentionPicker } from './mention-ui.js';
import { BrowserDetails } from './callout-view.js';
import { scienceBrowserExtensions, remotePlugin, freshTimerIds, dropTimerCopy } from './science-views.js';
import { createMenuShells, createToolbar, shortcutExtension } from './toolbar.js';
import { slashExtension, closeSlash } from './slash.js';
import { createReference } from './reference.js';
import { OPENER, matches, ariaId, displayId, t as msg } from './shortcuts.js';
import { openPanel } from './ui.js';
import { resolveTarget, resolveInlineQuery } from './commands.js';
import { createInserts } from './inserts.js';
import { createStepLinks } from './step-links.js';
import { formulaClipboardText, formulaExtension, transformFormulaPaste } from './formula-editor.js';
import { relativePositionToAbsolutePosition } from '@tiptap/y-tiptap';

// The task page's Notes pane. The bundle is loaded ONCE per window (notes-boot.js); every page visit (incl. Turbolinks) calls
// ObtNotes.mount(), which tears the previous instance down first. Each instance gets its own root / status elements, so a late callback
// of a torn-down instance can never touch the next page.
const b64 = (u8) => { let s = ''; u8.forEach((x) => { s += String.fromCharCode(x); }); return btoa(s); };
const unb64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));
// a DEFINITIVE answer that this browser session may not read the note: signed out (401 / followed login redirect) or no access (403/404)
const deniedResp = (r) => r.redirected || r.status === 401 || r.status === 403 || r.status === 404;

// Browser back/forward-cache restore of a page showing the pane (notes-boot.js hid it on pagehide): it is never shown again without a
// fresh access check. If no instance holds edits that exist only in memory: reload (fresh server render). Otherwise every instance
// resolves it (the live one re-checks the account; detached ones keep their recovery notice) and the page reloads once nothing is held.
const restoreHooks = new Set();
const anyHeld = () => [...restoreHooks].some((h) => h.unprotected());
let reloadPending = false;
let restoreGen = 0;                                    // bumped whenever the page enters the back/forward cache: older checks are void
window.addEventListener('pagehide', (e) => { if (e.persisted) restoreGen += 1; });
const reloadWhenSafe = () => {
  if (reloadPending) return; reloadPending = true;
  const go = () => { if (anyHeld()) { setTimeout(go, 500); return; } location.reload(); };
  go();
};
window.addEventListener('pageshow', (e) => {
  const r = document.getElementById('obt-notes-root');
  if (!e.persisted || !r) return;
  if (!anyHeld()) { location.reload(); return; }
  restoreHooks.forEach((h) => h.restored());
  const wait = setInterval(() => {
    if (!r.isConnected || r.style.visibility !== 'hidden') { clearInterval(wait); return; }   // shown again after a fresh check, or left
    if (!anyHeld()) { clearInterval(wait); reloadWhenSafe(); }
  }, 2000);
});

// "Image unavailable" as a text box (textContent only), never an <img> alt that the browser may clip or hide.
const unavailableBox = (caption) => {
  const s = document.createElement('span'); s.className = 'obt-img obt-img--missing'; s.title = 'Image unavailable';
  s.textContent = caption ? `Image unavailable: ${caption}` : 'Image unavailable'; return s;
};
// An <img> the browser cannot show (undecodable, served as a download, a failed preview) becomes that box instead of a 0x0 image.
const guardImage = (img) => {
  const fail = () => { if (img.parentNode && img.getAttribute('src')) img.replaceWith(unavailableBox(img.getAttribute('alt'))); };
  img.addEventListener('error', fail);
  img.addEventListener('load', () => { if (!(img.naturalWidth && img.naturalHeight)) fail(); });
  if (img.complete && img.getAttribute('src') && !(img.naturalWidth && img.naturalHeight)) fail();   // failed before this ran
};

// Wide content (a 384-well plate) scrolls inside its container; a container that overflows while it is NOT an editable text area gets
// tabindex=0 + role=region + a label so keyboard users can scroll it (plan-v22 1.7). Attributes we added are removed again when not needed.
const setRegion = (n, on, label) => {
  if (!n) return;
  if (on && !n.dataset.obtRegion && n.getAttribute('tabindex') === null) { n.dataset.obtRegion = '1'; n.tabIndex = 0; }
  if (on) { n.setAttribute('role', 'region'); n.setAttribute('aria-label', label); }
  else if (n.dataset.obtRegion) { delete n.dataset.obtRegion; n.removeAttribute('tabindex'); n.removeAttribute('role'); n.removeAttribute('aria-label'); }
};
const overflows = (n) => !!n && n.scrollWidth > n.clientWidth + 1;
async function main(root, statusEl, DEBUG, token) {
  // a cancelled mount (the page changed while starting) or a delayed retry for a page that is gone never attaches anything
  const gone = () => token.cancelled || !root.isConnected;
  if (gone()) return;
  const el = (id) => root.querySelector(`#${id}`);    // pane elements of THIS instance's root only
  el('obt-fallback')?.querySelectorAll('img').forEach(guardImage);   // the saved note shown until sync: same image fallback
  let res;
  try { res = await fetch(root.dataset.ticketUrl, { credentials: 'same-origin', headers: { Accept: 'application/json' } }); }
  catch { if (gone()) return; statusEl.textContent = 'Cannot reach the server (retrying)'; setTimeout(() => main(root, statusEl, DEBUG, token), 15_000); return; }
  if (gone()) return;                                  // cancelled while the ticket was pending: this pane is not ours any more
  if (deniedResp(res)) { const fb = root.querySelector('#obt-fallback'); if (fb) { fb.innerHTML = ''; fb.hidden = true; } statusEl.textContent = 'You do not have access to these notes (checking again in a minute)'; setTimeout(() => main(root, statusEl, DEBUG, token), 60_000); return; }
  if (!res.ok) { statusEl.textContent = `Cannot open notes (HTTP ${res.status})`; setTimeout(() => main(root, statusEl, DEBUG, token), 15_000); return; }
  const cfg = await res.json();
  if (gone()) return;
  const ydoc = new Y.Doc();
  const names = createNameStore();
  const resolver = createResolver({ url: root.dataset.mentionResolveUrl, taskId: root.dataset.taskId, names,
                                   csrf: () => document.querySelector('meta[name="csrf-token"]')?.content || '' });
  const mention = mentionExtension({ searchUrl: root.dataset.mentionSearchUrl, taskId: root.dataset.taskId, names, resolver, liveRegion: el('obt-mention-live'),
                                    onOpen: (ed) => { tb?.owner.closeAll('mention'); closeSlash(ed); },
                                    // the item card, or (Notes-only window, which has no card) the inventory page in a new tab
                                    openItem: (n) => {
                                      const card = document.getElementById('obt-popout-strip') ? null : window.repositoryItemSidebarComponent;
                                      if (card) card.toggleShowHideSidebar(n.url, root.dataset.taskId);
                                      else window.open(n.inventoryUrl, '_blank', 'noopener');
                                    },
                                    onUsed: root.dataset.used === '1' && window.obtUses ? async (ed, item, range) => {
                                      const from = anchorAt(ed.state, range.from), to = anchorAt(ed.state, range.to), typed = `@${item.query}`;
                                      const use = await window.obtUses.record({ taskId: root.dataset.taskId, item: item.id });
                                      if (ed.isDestroyed) return;
                                      if (use) insertUse(ed, use, { from, to, typed }); else ed.commands.focus();
                                    } : null });
  // A recorded use as chip + plain text. In place of the typed "@name" if it is still there, else where it was, else at the end of the
  // note. The use is already saved: when nothing can be written, the task's "Items used" still lists it and can insert it later.
  const insertUse = (ed, use, place) => {
    if (gone() || !ed.isEditable) return;
    const { doc, schema } = ed.state;
    const content = [{ type: 'mention', attrs: { kind: 'item', id: use.item } }, { type: 'text', text: ` (${use.text}) ` }];
    const fits = (pos) => { const at = doc.resolve(pos); return at.parent.inlineContent && at.parent.canReplaceWith(at.index(), at.index(), schema.nodes.mention); };
    const from = place ? positionOf(ed.state, place.from) : null;
    const to = place ? positionOf(ed.state, place.to) : ed.state.selection.to;
    if (from != null && to != null && from < to && doc.textBetween(from, to, '\n', '\n') === place.typed) ed.chain().focus().insertContentAt({ from, to }, content).run();
    else if (to != null && fits(to)) ed.chain().focus().insertContentAt(to, content).run();
    else ed.chain().focus().insertContentAt(doc.content.size, { type: 'paragraph', content }).run();
  };
  const insertFromList = (e) => { if (gone()) document.removeEventListener('obt:insert-use', insertFromList); else if (editor && !editor.isDestroyed) insertUse(editor, e.detail); };
  document.addEventListener('obt:insert-use', insertFromList);
  // Images: the shared document holds only the SciNote token; this page resolves it through a task-bound endpoint (only images owned by
  // THIS task resolve) and sets src on its own DOM only - a resolved URL never enters the document, drafts, versions or exports.
  const imageUrls = new Map(); let imageQueue = new Set(), imageTimer = null;
  const resolveImage = (token) => {
    if (!imageUrls.has(token)) {
      imageUrls.set(token, new Promise((resolve) => { imageQueue.add({ token, resolve }); }));
      clearTimeout(imageTimer);
      imageTimer = setTimeout(async () => {
        const all = [...imageQueue]; imageQueue = new Set();
        for (let i = 0; i < all.length; i += 200) {          // the endpoint takes at most 200 tokens per request
          const batch = all.slice(i, i + 200);
          let images = {};
          try {
            const r = await fetch(root.dataset.imageResolveUrl, { method: 'POST', credentials: 'same-origin',
              headers: { 'Content-Type': 'application/json', Accept: 'application/json', 'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]')?.content || '' },
              body: JSON.stringify({ task_id: root.dataset.taskId, tokens: batch.map((b) => b.token) }), signal: AbortSignal.timeout(10_000) });
            if (r.ok) images = (await r.json()).images || {};
          } catch { /* unavailable */ }
          for (const b of batch) { const url = images[b.token]; if (!url) imageUrls.delete(b.token); b.resolve(url || null); }   // failures retry on next mount
        }
      }, 30);
    }
    return imageUrls.get(token);
  };
  const BrowserImage = ObtImage.extend({
    addNodeView() {
      return ({ node }) => {
        // a stable wrapper: the <img> inside it can be swapped for the "Image unavailable" box (guardImage)
        const dom = document.createElement('span'); dom.className = 'obt-img-node';
        const img = document.createElement('img');
        if (node.attrs.alt) img.alt = node.attrs.alt;
        if (node.attrs.width) img.width = Number(node.attrs.width) || undefined;
        if (node.attrs.height) img.height = Number(node.attrs.height) || undefined;
        dom.appendChild(img);
        guardImage(img);
        if (node.attrs.token) {
          img.className = 'obt-img obt-img--loading';
          resolveImage(node.attrs.token).then((url) => {
            if (url) { img.src = url; img.className = 'obt-img'; }
            else img.replaceWith(unavailableBox(node.attrs.alt));
          });
        } else if (node.attrs.src) img.src = node.attrs.src;
        return { dom, ignoreMutation: () => true };
      };
    }
  });
  // Science blocks (plan-v35): node views with local viewers; persisting controls only while editable (re-checked at commit)
  const scienceCtx = {
    editor: () => editor, canWrite: () => !!editor && !editor.isDestroyed && editor.isEditable && !stopped && !restoring,
    owner: () => tb?.owner || null, notice: (t) => showNotice(t), say: (t) => tb?.say(t),
    assets: () => ({ molstar: root.dataset.molstarUrl, cytoscape: root.dataset.cytoscapeUrl }),
    storageKey: () => (cfg.user_id && cfg.doc ? `${cfg.user_id}:${cfg.doc}` : null)
  };
  const science = scienceBrowserExtensions(scienceCtx);
  // the SAME schema as the sync server; its fingerprint is sent on every authentication (another schema = read-only + reload)
  const SCHEMA_FP = schemaFingerprint(schemaExtensions(mention, BrowserImage, BrowserDetails, science));
  // Room identity (sha256 of the HTML the note was seeded from), announced by the server on connect. A local copy or draft built on
  // another identity is NEVER merged (server refuses it; drafts are keyed by it).
  let roomId = null;

  // ---- local draft (IndexedDB), keyed by account + note + schema + room identity; never cleared by acks -------------
  // (a draft from another schema or another note history stays stored under its own key and is never merged automatically)
  const draftKey = () => (roomId ? `obt:${cfg.user_id}:${cfg.doc}:${SCHEMA_FP}:${roomId}` : null);
  // ONE connection per instance, watched: the browser closes it when the site's storage is cleared or evicted ('close'), another page
  // deletes or upgrades the database ('versionchange': we let go at once). Either way the stored draft may be gone -> draftLost().
  let dbP = null;
  const idb = () => {
    if (dbP) return dbP;
    const p = dbP = new Promise((resolve, reject) => {
      const r = indexedDB.open('obt-drafts', 1);
      r.onupgradeneeded = () => r.result.createObjectStore('drafts');
      r.onsuccess = () => {
        const db = r.result;
        if (finalized) { db.close(); if (dbP === p) dbP = null; reject(new Error('closed')); return; }   // opened after finalize
        db.onclose = () => { if (dbP === p) { dbP = null; draftLost(); } };
        db.onversionchange = () => { db.close(); if (dbP === p) { dbP = null; draftLost(); } };
        resolve(db);
      };
      r.onerror = () => { if (dbP === p) dbP = null; reject(r.error); };
    });
    p.catch(() => { if (dbP === p) dbP = null; });     // also a synchronous throw of open() (blocked storage): retried next time
    return p;
  };
  const draftGet = async () => { const key = draftKey(); if (!key) return null; const db = await idb(); return new Promise((res, rej) => { const q = db.transaction('drafts').objectStore('drafts').get(key); q.onsuccess = () => res(q.result); q.onerror = () => rej(q.error); }); };
  // merge with what another tab may have written, in ONE readwrite transaction: tabs never erase each other's offline edits
  const draftPut = async (bytes) => { const key = draftKey(); if (!key) throw new Error('no room identity yet'); const db = await idb(); return new Promise((res, rej) => {
    const t = db.transaction('drafts', 'readwrite'); const st = t.objectStore('drafts'); const g = st.get(key);
    g.onsuccess = () => { st.put(g.result ? Y.mergeUpdates([g.result, bytes]) : bytes, key); };
    t.oncomplete = res; t.onerror = () => rej(t.error); t.onabort = () => rej(t.error); }); };
  let draftRev = 0, draftDoneRev = 0, draftFailedRev = 0;
  const draftProtected = () => draftDoneRev === draftRev;
  const saveDraft = () => {
    const rev = ++draftRev;
    draftPut(Y.encodeStateAsUpdate(ydoc)).then(
      () => { draftDoneRev = Math.max(draftDoneRev, rev); renderStatus(); },
      () => { draftFailedRev = Math.max(draftFailedRev, rev); renderStatus(); });
  };
  // The stored draft may have been removed by the browser: from now on exactly like a FAILED draft write (blocked storage) until the
  // next draft write (the full state) succeeds. A stopped instance re-runs its stop decision (it may have counted on the draft).
  function draftLost() {
    draftRev += 1; draftFailedRev = draftRev;
    if (stopped && !finalized && unprotected()) stopAndReload(stopReason || 'Saving stopped');
    renderStatus();
  }
  // The unpublished draft is applied only once the SYNC SERVER has authenticated this session with edit scope AND the latest fresh
  // ticket says can_edit (never at page open): a viewer, or a session not yet authorized, never displays it. It stays stored either way.
  let draftLoaded = false, draftReadFailed = false;
  // Local text belongs to the account that wrote it. accountState(): 'same' | 'other' (the server POSITIVELY says another account or nobody)
  // | 'unknown' (unreachable / interrupted answer).
  //  - exportAllowed(): the recovery download of THIS live instance (its text may exist only in memory; it is the note that page was
  //    displaying): allowed unless 'other' - but once THIS instance has seen another account, only 'same' (trial trade-off pending the
  //    owner's decision: data loss is worse than a same-browser disclosure while offline).
  //  - sameAccountConfirmed(): DESTRUCTIVE actions (discarding local copies), downloading STORED earlier drafts (they stay stored, and may
  //    hold text this page never displayed) and exporting the whole SAVED note: only 'same' (fail closed).
  //  Any positive 'other' answer (from any check) is remembered: from then on this instance needs 'same' for every export.
  //  Every answer is bound to stamp() = (accountEpoch, restoreGen): it changes on any observed denial and whenever the page enters the
  //  back/forward cache. An answer whose stamp changed while it was in flight is 'stale': nothing is applied and no action proceeds
  //  (each action handler also re-checks the stamp right after its await).
  let otherAccountSeen = false, accountEpoch = 0, concealed = false, concealReason = '', lastTicketCanEdit = true;   // concealed: see conceal()
  const stamp = () => `${accountEpoch}:${restoreGen}`;
  const accountState = async () => {
    const s0 = stamp();
    let r;
    try { r = await fetch(root.dataset.ticketUrl, { credentials: 'same-origin', headers: { Accept: 'application/json' }, signal: AbortSignal.timeout(5000) }); }
    catch { return s0 === stamp() ? 'unknown' : 'stale'; }
    if (s0 !== stamp()) return 'stale';
    if (deniedResp(r)) { conceal(ACCESS_LOST); return 'other'; }   // signed out / no access
    if (!r.ok) return 'unknown';                         // server hiccup: says nothing about the account
    let j;
    try { j = await r.json(); } catch { return s0 === stamp() ? 'unknown' : 'stale'; }
    if (s0 !== stamp()) return 'stale';
    if (j?.user_id === cfg.user_id) { lastTicketCanEdit = !!j.can_edit; return 'same'; }
    conceal(ACCOUNT_SWITCH);                             // whichever check finds another account: stop and hide
    return 'other';
  };
  const exportAllowed = async () => { const st = await accountState(); if (st === 'stale') return false; return otherAccountSeen ? st === 'same' : st !== 'other'; };
  const sameAccountConfirmed = async () => (await accountState()) === 'same';
  const UNCONFIRMED = 'The signed-in account could not be confirmed right now (no connection?). Nothing was changed; try again when online.';
  const ACCOUNT_SWITCH = 'You signed in as a different user';
  const ACCESS_LOST = 'This browser is no longer signed in with access to these notes';
  const HIDDEN_NOTE = 'The notes are hidden; unsaved changes can be downloaded from the notice by the user who made them.';
  const OTHER_ACCOUNT = 'These changes belong to the account that was signed in before. Sign back in as that user (in this browser), then try again.';

  // ---- earlier drafts: kept under another schema / note identity, NEVER merged automatically; offered for download or discard ----
  const draftPrefix = `obt:${cfg.user_id}:${cfg.doc}:`;
  const idbReq = (fn, mode = 'readonly') => idb().then((db) => new Promise((res, rej) => {
    const t = db.transaction('drafts', mode); const q = fn(t.objectStore('drafts')); let out;
    if (q) q.onsuccess = () => { out = q.result; };
    t.oncomplete = () => res(out); t.onerror = () => rej(t.error); t.onabort = () => rej(t.error);
  }));
  const draftMarkdown = (bytes) => {
    const d = new Y.Doc();
    try {
      Y.applyUpdate(d, bytes);
      const json = yXmlFragmentToProsemirrorJSON(d.getXmlFragment(FIELD));
      try { return toMarkdown(json); }
      catch { const t = (n) => (n.text || '') + (n.content || []).map(t).join(n.type === 'paragraph' ? '' : '\n'); return t(json); }   // other schema: plain text
    } finally { d.destroy(); }
  };
  // ---- earlier versions: list + read-only viewer (server-rendered with SciNote's own rendering and the task-owned image rule) ----
  let versionsSeq = 0, openingSeq = 0, versionsDlg = null;   // this instance's dialog
  function openVersions(focusVersionId = null) {
    if (concealed) return;                               // another account / no access: no note content of the previous one
    let dlg = versionsDlg?.isConnected ? versionsDlg : null;
    if (!dlg) {
      document.getElementById('obt-versions')?.remove();   // a leftover of an earlier instance
      dlg = versionsDlg = document.createElement('dialog'); dlg.id = 'obt-versions'; dlg.className = 'obt-versions'; dlg.setAttribute('aria-label', 'Earlier versions');
      dlg.innerHTML = '<div class="obt-versions__head"><h2>Earlier versions</h2><button type="button" data-close>Close</button></div>'
        + '<div class="obt-versions__body"><div class="obt-versions__side"><ol class="obt-versions__list" aria-label="Versions"></ol>'
        + '<details class="obt-versions__removed"><summary>Images removed from the note</summary><div class="obt-removed"></div></details></div>'
        + '<div class="obt-versions__view" tabindex="0" aria-live="polite"><p>Select a version.</p></div></div>';
      dlg.querySelector('[data-close]').addEventListener('click', () => dlg.close());
      document.body.appendChild(dlg);
    }
    const list = dlg.querySelector('.obt-versions__list'), view = dlg.querySelector('.obt-versions__view');
    const opening = ++openingSeq;                       // list callbacks of an older opening never touch a newer one
    list.textContent = 'Loading…'; view.innerHTML = '<p>Select a version.</p>';
    const versionButtons = new Map(), versionInfo = new Map(), versionWaiters = [];
    let versionsState = 'loading';                      // loading | loaded | failed (removed-image entries re-render when it changes)
    const versionsSettled = (st) => { versionsState = st; versionWaiters.forEach((f) => f()); };
    // D8: images the note no longer shows but the task keeps (earlier versions may show them); loaded only when the section is opened
    const removed = dlg.querySelector('.obt-versions__removed'), removedBox = removed.querySelector('.obt-removed');
    removed.open = false; removedBox.textContent = ''; removed.dataset.loaded = '';
    const loadRemoved = (before) => {
      const status = document.createElement('p'); status.className = 'obt-removed__note'; status.textContent = 'Loading…'; removedBox.append(status);
      fetch(before ? `${root.dataset.removedImagesUrl}?before=${before}` : root.dataset.removedImagesUrl, { credentials: 'same-origin', headers: { Accept: 'application/json' } })
        .then((r) => (r.ok ? r.json() : Promise.reject(new Error(`HTTP ${r.status}`))))
        .then((j) => {
          if (opening !== openingSeq) return;
          status.remove();
          const note = (t) => { const p = document.createElement('p'); p.className = 'obt-removed__note'; p.textContent = t; removedBox.append(p); };
          if (!before) {
            if (!j.images.length) { note('None: every image of this task is in the current note.'); return; }
            note('Kept with the task because earlier versions may show them.');
          }
          for (const im of j.images) {
            const d = document.createElement('details'); d.className = 'obt-removed__item';
            const sum = document.createElement('summary'); const img = document.createElement('img'); img.className = 'obt-removed__thumb'; img.alt = 'Removed image';
            img.loading = 'lazy'; img.decoding = 'async';      // only thumbnails scrolled into view are downloaded
            sum.append(img, document.createTextNode(` in ${im.versions.length} version${im.versions.length === 1 ? '' : 's'}`)); d.append(sum);
            resolveImage(im.token).then((url) => { if (url) { img.src = url; guardImage(img); } else img.replaceWith(unavailableBox('')); });
            // the version links are rendered only when the entry is expanded, and again once the version list has arrived
            const renderLinks = () => {
              if (!d.open) return;
              d.querySelector('.obt-removed__links')?.remove();
              const box = document.createElement('div'); box.className = 'obt-removed__links'; d.append(box);
              if (!im.versions.length) { box.textContent = 'No references found in the versions searched.'; return; }
              if (versionsState === 'loading') { box.textContent = 'Loading the version list…'; return; }
              const ul = document.createElement('ul');
              for (const vid of im.versions) {
                const v = versionInfo.get(vid);
                const li = document.createElement('li'); const b = document.createElement('button'); b.type = 'button';
                if (v) { b.textContent = `${new Date(v.created_at).toLocaleString()} · ${v.label}`; b.addEventListener('click', () => versionButtons.get(vid)?.click()); }
                else { b.textContent = versionsState === 'failed' ? `Version ${vid} (reloads the list and opens it)` : 'A newer version (reloads the list and opens it)'; b.addEventListener('click', () => openVersions(vid)); }
                li.append(b); ul.append(li);
              }
              box.append(ul);
            };
            d.addEventListener('toggle', renderLinks);
            versionWaiters.push(renderLinks);
            removedBox.append(d);
          }
          if (j.scan_truncated) note(`Only the ${j.searched} most recent versions were searched.`);
          if (j.next_before) {
            const more = document.createElement('button'); more.type = 'button'; more.textContent = 'Show more removed images';
            more.addEventListener('click', () => { more.remove(); loadRemoved(j.next_before); });
            removedBox.append(more);
          }
        })
        .catch((e) => {
          if (opening !== openingSeq) return;
          status.textContent = `Could not load the removed images (${e.message}).`;
          if (!before) { removed.dataset.loaded = ''; return; }        // the section loads again when re-opened
          const retry = document.createElement('button'); retry.type = 'button'; retry.textContent = 'Try again';
          retry.addEventListener('click', () => { status.remove(); retry.remove(); loadRemoved(before); });
          removedBox.append(retry);
        });
    };
    removed.ontoggle = () => {
      if (!removed.open || removed.dataset.loaded) return;
      removed.dataset.loaded = '1'; removedBox.textContent = '';
      loadRemoved(null);
    };
    dlg.showModal();
    const sent = stamp();
    fetch(root.dataset.versionsUrl, { credentials: 'same-origin', headers: { Accept: 'application/json' } })
      .then((r) => { if (deniedResp(r)) { if (sent === stamp()) conceal(ACCESS_LOST); throw new Error('no access'); } return r.ok ? r.json() : Promise.reject(new Error(`HTTP ${r.status}`)); })
      .then(({ versions }) => {
        if (opening !== openingSeq) return;
        list.textContent = '';
        if (!versions.length) { list.textContent = 'No earlier versions yet.'; versionsSettled('loaded'); return; }
        for (const v of versions) {
          const li = document.createElement('li'); const b = document.createElement('button'); b.type = 'button';
          b.textContent = `${new Date(v.created_at).toLocaleString()} · ${v.label}`;
          b.addEventListener('click', async () => {
            const sel = ++versionsSeq;                          // only the LATEST selection in this opening may render
            list.querySelectorAll('button').forEach((x) => x.removeAttribute('aria-current')); b.setAttribute('aria-current', 'true');
            view.textContent = 'Loading…';
            const sentV = stamp();
            try {
              const r = await fetch(`${root.dataset.versionsUrl}/${v.id}`, { credentials: 'same-origin', headers: { Accept: 'application/json' } });
              if (deniedResp(r)) { if (sentV === stamp()) conceal(ACCESS_LOST); return; }
              if (!r.ok) throw new Error(`HTTP ${r.status}`);
              const j = await r.json();
              if (sel !== versionsSeq || opening !== openingSeq) return;
              view.innerHTML = `<p class="obt-versions__meta">${j.label} · ${new Date(j.created_at).toLocaleString()}</p>${j.html}`;   // server-sanitized
              view.querySelectorAll('img').forEach(guardImage);
              if (overflows(view)) { view.setAttribute('role', 'region'); view.setAttribute('aria-label', 'Version content'); }
              // the decision binds to EXACTLY the revision on screen (its digest); a newer outside change makes it fail (409)
              if (j.kind === 'external' && drift && ticketEdit) {
                const go = document.createElement('button'); go.type = 'button'; go.textContent = 'Continue editing (replace this version with the note)';
                go.addEventListener('click', async () => {
                  go.disabled = true;
                  try { await postAction(root.dataset.acknowledgeUrl, { digest: j.digest }); provider.sendStateless(JSON.stringify({ recheck: true })); dlg.close(); }
                  catch (e) { go.disabled = false; window.alert(/409/.test(e.message) ? 'The note was changed outside the editor AGAIN: review the newest version first.' : `Could not continue: ${e.message}`); }
                });
                view.prepend(go);
              }
              if (j.restorable && j.digest && canEdit && synced && !stopped && !concealed && !restoring) {
                const rb = document.createElement('button'); rb.type = 'button'; rb.className = 'obt-versions__restore'; rb.textContent = 'Restore this version';
                rb.addEventListener('click', () => restoreVersion(j, dlg));
                view.prepend(rb);
              }
            } catch (e) { if (sel === versionsSeq && opening === openingSeq) view.textContent = `Could not load this version (${e.message}).`; }
          });
          li.append(b); list.append(li); versionButtons.set(v.id, b); versionInfo.set(v.id, v);
          if (focusVersionId && v.id === focusVersionId) b.click();
        }
        versionsSettled('loaded');
      })
      .catch((e) => { if (opening === openingSeq) { list.textContent = `Could not load versions (${e.message}).`; versionsSettled('failed'); } });
  }
  {
    const vb = document.createElement('button'); vb.type = 'button'; vb.textContent = 'Versions'; vb.className = 'obt-versions-button';
    vb.addEventListener('click', () => openVersions());
    statusEl.insertAdjacentElement('beforebegin', vb);
  }

  // ---- restore an earlier version ------------------------------------------------------------------------------------------------
  // The editor is frozen, this page's own edits must be COMMITTED (acked), then the sync server commits the version as a fresh note
  // history (the requester must be the only editor) and reloads every open page onto it. Any refusal unfreezes the editor.
  const unfreeze = () => {
    if (!restoring) return;
    ++editEpoch;
    clearTimeout(restoring.timer); restoring = null;
    if (editor && !stopped) editor.setEditable(canEdit);
    tb?.setVisible(canEdit && !stopped); renderStatus();
  };
  async function restoreVersion(j, dlg) {
    if (restoring || !canEdit || stopped || concealed || !synced || !roomId || !editor) return;
    const when = new Date(j.created_at).toLocaleString();
    // (only the sync server knows who else has the note open, so say up front that restoring needs everyone else out of it)
    if (!window.confirm(`Restore the version of ${when}?\n\nThe note becomes exactly that version for everyone (open pages reload). The current note is kept under Versions as "Before restoring a version".\n\nThis works only when nobody else has this note open (no other window or tab, yours or a colleague's).`)) return;
    const s0 = stamp();
    // THIS attempt (id echoed by the server): an attempt interrupted by a reconnect can never act on a later one
    const attempt = restoring = { id: Array.from(crypto.getRandomValues(new Uint8Array(8)), (x) => x.toString(16).padStart(2, '0')).join(''),
                                  version: String(j.id), timer: null };
    ++editEpoch;                                         // anything an edit tool started before the restore is void
    closeMentionPicker(editor); tb?.setVisible(false); editor.setEditable(false); renderStatus();
    sendFlush();
    const t0 = Date.now();
    while (ackedSeq < localSeq && Date.now() - t0 < 10_000) {
      await new Promise((res) => { setTimeout(res, 100); });
      if (restoring !== attempt || stopped || gone()) return;
    }
    if (restoring !== attempt) return;
    if (ackedSeq < localSeq) { unfreeze(); window.alert('Your latest changes are not saved yet; try again in a moment.'); return; }
    // LAST step before sending: a fresh, positive check that THIS browser session is still the pane's account and may still edit (a
    // stale tab must never restore over the previous account's connection), then everything re-validated with no await in between
    const sameNow = await sameAccountConfirmed();
    if (restoring !== attempt || gone()) return;
    if (!sameNow || s0 !== stamp()) { unfreeze(); window.alert(`${OTHER_ACCOUNT}\n\n${UNCONFIRMED}`); return; }
    if (!lastTicketCanEdit) { unfreeze(); window.alert('You no longer have edit access to this note.'); return; }
    if (stopped || concealed || !canEdit || !synced || !roomId || ackedSeq < localSeq) { unfreeze(); return; }
    attempt.timer = setTimeout(() => {
      if (restoring === attempt) { unfreeze(); window.alert('No answer from the server yet. Reload the page to see the current note.'); }
    }, 60_000);
    provider.sendStateless(JSON.stringify({ restore: { attempt: attempt.id, version: attempt.version, digest: j.digest, room: roomId, snap: b64(Y.encodeSnapshot(Y.snapshot(ydoc))) } }));
    try { dlg.close(); } catch { /* closed */ }
  }
  // ---- editor decisions: "Convert anyway" (lossy conversion) and "Continue editing" (changed outside the editor) ---------------
  const postAction = async (url, body) => {
    const sent = stamp();
    const r = await fetch(url, { method: 'POST', credentials: 'same-origin', body: JSON.stringify(body || {}),
      headers: { 'Content-Type': 'application/json', Accept: 'application/json', 'X-CSRF-Token': document.querySelector('meta[name="csrf-token"]')?.content || '' } });
    if (deniedResp(r)) { if (sent === stamp()) conceal(ACCESS_LOST); throw new Error('no access'); }   // signed out / no access: hide the pane first
    if (!r.ok) throw new Error(`HTTP ${r.status}`);
  };
  function renderActionBanner() {
    if (token.cancelled || concealed) return;
    root.querySelector('#obt-action-banner')?.remove();
    const lossy = locked?.reason === 'lossy', show = (lossy || drift) && ticketEdit && roomId;
    if (!show) return;
    const box = document.createElement('div');
    box.id = 'obt-action-banner'; box.className = 'obt-banner'; box.setAttribute('role', 'region'); box.setAttribute('aria-label', 'Decision needed');
    const btn = document.createElement('button'); btn.type = 'button';
    if (lossy) {
      box.textContent = 'This note contains content the new editor cannot keep exactly. The original is kept under Versions. ';
      btn.textContent = 'Convert anyway';
      btn.addEventListener('click', async () => {
        if (!window.confirm('Convert this note to the new editor? Content it cannot keep will change; the original stays available under Versions.')) return;
        btn.disabled = true;
        try { await postAction(root.dataset.approveUrl, { room_id: roomId }); provider.sendStateless(JSON.stringify({ recheck: true })); }
        catch (e) { btn.disabled = false; window.alert(`Could not approve: ${e.message}`); }
      });
    } else {
      box.textContent = 'This note was changed outside the editor; saving is paused. Review that version, then decide there. ';
      btn.textContent = 'Review the change';
      btn.addEventListener('click', () => openVersions(drift?.version || null));
    }
    box.append(btn);
    statusEl.insertAdjacentElement('afterend', box);
  }

  // The banner reflects the CURRENT access state and is re-rendered on every access change; only the latest render applies.
  // Drafts under OTHER keys (another schema / note identity) can be downloaded or discarded. The CURRENT key's draft is listed only
  // while it cannot be restored in this session (locked note, or a confirmed read-only session) and is DOWNLOAD-ONLY: it is the live
  // draft that this page (or a later edit session) writes to, so discarding it could erase newer, unsaved edits.
  let bannerSeq = 0, readOnlyConfirmed = false;
  const sameBytes = (a, b) => {
    if (!(a instanceof Uint8Array) || !(b instanceof Uint8Array) || a.length !== b.length) return false;
    for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
    return true;
  };
  async function renderDraftBanner() {
    const seq = ++bannerSeq;
    if (!roomId) return;
    const current = draftKey(), showCurrent = !!locked || (readOnlyConfirmed && !canEdit);
    let keys = [];
    try { keys = ((await idbReq((st) => st.getAllKeys())) || []).filter((k) => typeof k === 'string' && k.startsWith(draftPrefix) && (k !== current || showCurrent)); } catch { return; }
    // the exact stored values this banner offers: Discard deletes a key ONLY if it still holds this value (compare-and-delete in one
    // transaction), so a newer draft written meanwhile (e.g. by another tab still editing that version) is never erased
    const seen = new Map();
    try { for (const k of keys) { const v = await idbReq((st) => st.get(k)); if (v instanceof Uint8Array) seen.set(k, v); } } catch { return; }
    keys = keys.filter((k) => seen.has(k));             // drafts removed meanwhile are not listed
    if (seq !== bannerSeq) return;                       // a newer render (access changed meanwhile) wins
    if (token.cancelled || concealed) return;
    root.querySelector('#obt-drafts-banner')?.remove();
    if (!keys.length) return;
    const others = keys.filter((k) => k !== current);
    const box = document.createElement('div');
    box.id = 'obt-drafts-banner'; box.className = 'obt-banner'; box.setAttribute('role', 'region'); box.setAttribute('aria-label', 'Local drafts');
    box.textContent = `Local drafts of this note are stored on this device (${keys.length}) that cannot be applied here: from a previous version of the note or of the editor${keys.includes(current) ? ', or saved while you had edit access' : ''}. They may already have been saved. `;
    const dl = document.createElement('button'); dl.type = 'button'; dl.textContent = 'Download (.md)';
    dl.addEventListener('click', async () => {
      const e = stamp(), ok = await sameAccountConfirmed();
      if (gone()) return;                                // the pane was left while the check was pending: nothing, not even an alert
      if (!ok || e !== stamp()) { window.alert(`${OTHER_ACCOUNT}\n\n${UNCONFIRMED}`); return; }
      for (const [i, k] of keys.entries()) {
        let md; try { md = draftMarkdown(seen.get(k)); } catch (e) { md = `(could not read this draft: ${e.message})`; }   // exactly what was listed
        const a = document.createElement('a');
        a.href = URL.createObjectURL(new Blob([md], { type: 'text/markdown' }));
        a.download = `notes-task-${root.dataset.taskId}-local-draft-${i + 1}.md`; a.click();
        setTimeout(() => URL.revokeObjectURL(a.href), 10_000);
      }
    });
    box.append(dl);
    if (others.length) {                                  // only drafts under OTHER keys may be discarded
      const rm = document.createElement('button'); rm.type = 'button'; rm.textContent = `Discard earlier drafts (${others.length})`;
      rm.addEventListener('click', async () => {
        const e = stamp(), ok = await sameAccountConfirmed();
        if (gone()) return;
        if (!ok || e !== stamp()) { window.alert(`${OTHER_ACCOUNT}\n\n${UNCONFIRMED}`); return; }
        if (!window.confirm('Discard the earlier local drafts of this note (from a previous version of the note or of the editor)? They may contain changes that were never saved. This cannot be undone.') || e !== stamp()) return;
        let kept = 0;
        try {
          await idbReq((st) => {
            for (const k of others) {
              const g = st.get(k);
              g.onsuccess = () => { if (sameBytes(g.result, seen.get(k))) st.delete(k); else if (g.result !== undefined) kept += 1; };   // gone already: nothing kept
            }
          }, 'readwrite');
        } catch { /* keep the banner */ }
        if (e !== stamp()) return;                           // concealed / cached meanwhile: report nothing
        if (kept) window.alert(`${kept} draft(s) changed after this list was shown and were kept.`);
        renderDraftBanner();
      });
      box.append(' ', rm);
    }
    statusEl.insertAdjacentElement('afterend', box);
  }
  const readDraft = async () => { try { return await draftGet(); } catch { draftReadFailed = true; return null; } };

  // ---- saved-state protocol -------------------------------------------------------------------------------
  // everAcked: a commit ack covered at least one of THIS session's own edits (a restored draft never counts).
  let everSynced = false, everAcked = false, firstOwnSeq = null;
  let localSeq = 0, ackedSeq = 0, connected = false, synced = false;
  // Status inputs, each with ONE owner: saveError (server flush errors; cleared only by an ack covering errorSeq), connError (auth /
  // connection; cleared by a sync), notice (transient), copyWarning (persistent, shown above everything).
  let saveError = null, errorSeq = 0, connError = null, notice = null, copyWarning = null;
  let readOnlyRefused = false;                        // the server refused our flush as read-only: never retry until edit access is re-granted
  let flushTimer = null, denied = false, editor = null, authRetryMs = 3000, retryTimer = null;
  let regionsRaf = 0;
  const markScrollRegions = () => {
    regionsRaf = 0;
    const fb = el('obt-fallback'); setRegion(fb, !fb?.hidden && overflows(fb), 'Saved note');
    const ro = !editor || !editor.isEditable;
    document.dispatchEvent(new CustomEvent('obt:notes-writable', { detail: !ro }));
    root.querySelectorAll('#obt-editor .tableWrapper').forEach((w) => setRegion(w, ro && overflows(w), 'Table'));
  };
  const scheduleRegions = () => { if (!regionsRaf) regionsRaf = requestAnimationFrame(markScrollRegions); };
  let canEdit = false, ticketEdit = false, grantPending = false, accessEpoch = 0, stopped = false;
  let editEpoch = 0;          // bumped by every access change, stop, restore start and end: edit tools started before it are void
  let restoring = null, restoredOk = false;   // a restore request of THIS page is pending: the editor stays frozen until it ends
  let lastScope = null, locked = null, versionMismatch = false;
  let announced = false;
  let drift = false;       // the description changed outside the editor: saving paused until an editor acknowledges it
  let tainted = false, taintStuck = false;
  let stopReason = null;
  const instanceId = (window.__obtInstances = (window.__obtInstances || 0) + 1);
  let liveUnavailable = false, updateActions = null;
  // At most one automatic reload per reason per 5 min per tab, and only if the marker was stored (blocked storage -> no reload loop).
  const reloadAllowed = (key) => {
    try {
      if (Date.now() - (Number(sessionStorage.getItem(key)) || 0) < 300_000) return false;
      sessionStorage.setItem(key, String(Date.now()));
      return Number(sessionStorage.getItem(key)) > 0;
    } catch { return false; }
  };
  let editingDeclared = false;  // {editing, room} sent on THIS connection: the server accepts our document changes only after it
  let unboundState = false;     // document state arrived before any identity announcement (never bind it to an identity)     // the local copy changed while read-only (normalization artifact): reload before editing   // the room identity/lock was announced on THIS connection (roomId itself is kept for re-authentication)            // scope granted by the server for THIS connection; conversion lock (needs approval)
  const bar = el('obt-toolbar');
  let tb = null;                                       // toolbar / bubble / "+" / "/" (toolbar.js), created with the editor
  let refHolder = null;                                // the keyboard shortcut reference (reference.js), created with the toolbar

  // The browser's session is POSITIVELY no longer the account that wrote this pane (another user, signed out, or no access to the
  // task): hide the note at once, whichever check found it and whatever stopped the pane before (idempotent). Unsaved text stays in
  // memory; the recovery notice downloads it only for the original account (otherAccountSeen -> exportAllowed requires 'same').
  function conceal(why) {
    otherAccountSeen = true; ++accountEpoch;            // confirmations still in flight are void
    if (concealed) return; concealed = true; concealReason = why;
    ['obt-editor', 'obt-fallback'].forEach((id) => { const n = el(id); if (n) n.hidden = true; });
    const fb = el('obt-fallback'); if (fb) fb.innerHTML = '';   // never re-shown (navigation / Turbolinks cache)
    ++openingSeq; ++versionsSeq; versionsDlg?.remove(); versionsDlg = null;   // in-flight version responses are dropped
    ++bannerSeq; ['obt-drafts-banner', 'obt-action-banner'].forEach((id) => el(id)?.remove());   // no local-draft / note-state banners either
    if (!stopped) stopAndReload(why);
    else if (ackedSeq < localSeq && !draftProtected()) offerDetachedRecovery(why);   // stopped earlier (its loop may be over): hidden text -> notice
    renderStatus();                                      // the generic concealed status replaces whatever the pane showed
  }
  // Stop editing and reload once the latest draft write has committed (nothing is lost: every local change is in this account's draft;
  // after reload a viewer does not apply it). If the draft store failed, keep the text on screen with a persistent copy warning.
  const stopAndReload = (why, minDelayMs = 0) => {
    stopReason = why;
    stopped = true; canEdit = false; grantPending = false; ++accessEpoch; ++editEpoch;
    try { provider.disconnect(); } catch { /* not yet created */ }   // no further reconnects / tickets for this page
    if (editor) { closeMentionPicker(editor); tb?.setVisible(false); editor.setEditable(false); }
    const hideText = () => concealed;                   // a later conceal() (another stop reason first) switches to the notice too
    const t0 = Date.now();
    const go = () => {
      if (finalized) return;                            // dismissed or finished meanwhile: nothing left to do
      if (Date.now() - t0 < minDelayMs) { setTimeout(go, 100); return; }   // e.g. let a retired room unload before reconnecting
      if (detached && ackedSeq >= localSeq) { withdrawRecovery(); finalize(); return; }   // acknowledged: safe, whatever the draft store does
      if (!draftProtected() && draftFailedRev !== draftRev) {
        // a stalled draft write must not leave the user waiting silently: warn after 5 s, keep waiting, reload once it lands
        // (a DETACHED instance offers its recovery download instead: its own page is gone)
        if (Date.now() - t0 > 5000) {
          if (detached || hideText()) offerDetachedRecovery(why);
          else if (!copyWarning) { copyWarning = `${why}. Your unsaved changes are still being stored on this device; copy them if this message stays.`; renderStatus(); }
        }
        setTimeout(go, 100); return;
      }
      const safe = draftProtected() || ackedSeq >= localSeq;
      if (detached) {                                   // the page already shows another note: never reload it
        if (safe) { withdrawRecovery(); finalize(); } else offerDetachedRecovery(why);
        return;
      }
      if (safe) { withdrawRecovery(); reloadWhenSafe(); }   // (waits while another instance holds memory-only edits)
      else if (hideText()) { copyWarning = `${why}. ${HIDDEN_NOTE}`; renderStatus(); offerDetachedRecovery(why); }
      else { copyWarning = `${why}. Your unsaved changes could not be stored on this device; copy them before leaving.`; renderStatus(); }
    };
    go();
  };
  // A DETACHED instance (its page was left) that can no longer sync AND could not store its edits: its text would only live in memory.
  // Offer it on whatever page is shown now (a small fixed notice), as a Markdown download.
  let recoveryBox = null, withdrawRecovery = () => {};
  // all notices of this window share ONE fixed, stacked container (several stranded sessions never cover each other)
  const recoveryStack = () => {
    let st = document.getElementById('obt-recovery-stack');
    if (!st) {
      st = document.createElement('div'); st.id = 'obt-recovery-stack';
      st.style.cssText = 'position:fixed;right:1rem;bottom:1rem;z-index:2000;display:flex;flex-direction:column;gap:.5rem;max-width:28rem;max-height:80vh;overflow:auto';
    }
    if (!st.isConnected) document.body.appendChild(st);
    return st;
  };
  function offerDetachedRecovery(why) {
    if (recoveryBox) return;                             // one notice per INSTANCE (ids are per instance, not per note)
    const box = recoveryBox = document.createElement('div');
    box.id = `obt-recovery-${cfg.doc.replace(':', '-')}-${instanceId}`; box.className = 'obt-banner obt-recovery'; box.setAttribute('role', 'alert');
    // inline styles: the page now shown may not include the Notes stylesheet
    box.style.cssText = 'padding:.75rem;background:#fffbeb;border:1px solid #d97706;color:#78350f;border-radius:4px;box-shadow:0 4px 16px rgb(0 0 0 / .2)';
    box.textContent = `${why}: unsaved changes to the notes of task ${root.dataset.taskId} could not be saved or stored on this device. `;
    const dl = document.createElement('button'); dl.type = 'button'; dl.textContent = 'Download them (.md)';
    dl.addEventListener('click', async () => {
      { const e = stamp(); if (!(await exportAllowed()) || e !== stamp()) { window.alert(OTHER_ACCOUNT); return; } }
      const a = document.createElement('a');
      a.href = URL.createObjectURL(new Blob([draftMarkdown(Y.encodeStateAsUpdate(ydoc))], { type: 'text/markdown' }));
      a.download = `notes-task-${root.dataset.taskId}-unsaved.md`; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 10_000);
    });
    const close = document.createElement('button'); close.type = 'button'; close.textContent = 'Dismiss';
    // Turbolinks replaces <body> on every visit: re-attach the notice after each render until it is dismissed
    const reattach = () => { const st = recoveryStack(); if (box.parentNode !== st) st.appendChild(box); };
    withdrawRecovery = () => { box.remove(); document.removeEventListener('turbolinks:load', reattach); clearInterval(reattachTimer); recoveryBox = null; };
    close.addEventListener('click', async () => {
      // destroying what may be the only copy: only the account that wrote it, positively confirmed (offline or another account: kept)
      const e = stamp(); if (!(await sameAccountConfirmed()) || e !== stamp()) { window.alert(`${OTHER_ACCOUNT}\n\n${UNCONFIRMED}`); return; }
      if (recoveryBox !== box || !window.confirm('Discard these unsaved changes?') || recoveryBox !== box || e !== stamp()) return;   // withdrawn / cached meanwhile
      withdrawRecovery(); finalize();
    });
    box.append(dl, ' ', close);
    reattach();
    document.addEventListener('turbolinks:load', reattach);
    const reattachTimer = setInterval(reattach, 1000);   // also covers a notice appended DURING a body swap
  }
  const setAccess = (edit) => {
    if (stopped) return;
    const epoch = ++accessEpoch;                         // a newer access change supersedes any draft read still in flight
    ++editEpoch;
    grantPending = false;
    if (edit && tainted) {                               // never edit from a diverged local copy: reload ONCE per 5 min, then stay read-only
      if (!reloadAllowed('obt-taint-reload')) { taintStuck = true; renderStatus(); return; }
      stopAndReload('Reloading to enable editing'); return;
    }
    if (!edit && canEdit && ackedSeq < localSeq) { stopAndReload('You no longer have edit access'); return; }
    canEdit = edit;
    if (edit) readOnlyRefused = false;
    const apply = () => { if (editor) { if (!edit) closeMentionPicker(editor); tb?.setVisible(edit && !restoring); editor.setEditable(edit && !restoring); } renderStatus(); };
    // declare editing to the server (it then accepts our changes) and push whatever it lacks (offline edits, the draft)
    const declare = () => { if (!editingDeclared) { provider.sendStateless(JSON.stringify({ editing: true, room: roomId })); editingDeclared = true; } };
    const pushState = () => { try { provider.forceSync(); } catch { /* next sync */ } };
    if (!edit) { apply(); return; }
    if (readOnlyConfirmed) { readOnlyConfirmed = false; renderDraftBanner(); }   // edit access returned: the current draft is live again
    if (draftLoaded) { declare(); apply(); pushState(); return; }
    // merge the draft BEFORE enabling input, and only if this exact grant is still current after the read
    canEdit = false; grantPending = true;
    renderStatus();
    readDraft().then((d) => {
      if (stopped || epoch !== accessEpoch) return;       // superseded: the next grant reads again
      if (tainted) { canEdit = false; grantPending = false; setAccess(true); return; }   // diverged during the read: the taint path decides
      draftLoaded = true; canEdit = true; grantPending = false;
      declare();                                          // BEFORE the draft: the server must accept the draft's update
      if (d) Y.applyUpdate(ydoc, d, 'draft');            // counts as a pending local change -> a covering flush follows
      apply(); pushState();
    });
  };
  // A draft read started under an authenticated session is void once that session ends (close / disconnect / auth failure);
  // a draft that already finished restoring stays (offline editing continues).
  const voidPendingRestore = () => { if (!draftLoaded) { ++accessEpoch; grantPending = false; } };
  // Denials apply at once; a GRANT waits until this connection is authenticated read-write, the initial sync has completed and the
  // room identity is known: the draft is then merged into the server's state (a draft the server already has changes nothing, so a
  // returning editor's open never writes), and drafts are looked up under the right identity.
  const reevaluate = () => {
    if (lastScope === null) return;                    // not authenticated on the current connection yet
    if (!ticketEdit || lastScope !== 'read-write' || locked) {
      setAccess(false);
      if (!readOnlyConfirmed || locked) { readOnlyConfirmed = true; renderDraftBanner(); }   // confirmed read-only session
      return;
    }
    if (roomId && synced && announced) setAccess(true);   // never on a previous connection's identity or lock
  };
  const tokenFn = async () => {
    if (stopped) return '';
    const sent = stamp();                                // a denial that straddles a bfcache cycle / another denial is not applied
    try {
      const r = await fetch(root.dataset.ticketUrl, { credentials: 'same-origin', headers: { Accept: 'application/json' } });
      if (deniedResp(r)) { if (sent !== stamp()) return ''; denied = true; ticketEdit = false; conceal(ACCESS_LOST); return ''; }
      if (!r.ok) return '';
      const j = await r.json();
      if (stopped || sent !== stamp()) return '';         // stale across a bfcache cycle / denial: apply nothing
      // another account signed in (another tab): never publish this account's document/draft under it
      if (j.user_id !== cfg.user_id) { conceal(ACCOUNT_SWITCH); return ''; }
      denied = false; ticketEdit = !!j.can_edit;
      if (!ticketEdit) setAccess(false);                 // downgrades apply at once; grants wait for the server's edit scope
      return `${j.ticket}|${SCHEMA_FP}|${roomId || ''}`;
    } catch { return ''; }
  };
  // Retry authentication even while the multiplexed socket stays open (a failed auth does not close it): close ONLY the socket and
  // let the provider's own reconnect loop (with backoff) re-authenticate with a fresh ticket. (provider.disconnect()+connect() races:
  // disconnect() clears shouldConnect and connect() returns early while the socket still reports "connected", so it never reconnects.)
  const reconnect = (force = false) => { if (stopped || (denied && !force)) return; try { provider.configuration.websocketProvider.webSocket?.close(); } catch { /* next failure retries */ } };
  const provider = new HocuspocusProvider({
    url: cfg.ws_url, name: cfg.doc, document: ydoc, token: tokenFn,
    onStatus: ({ status }) => {
      connected = status === 'connected';
      if (!connected) {
        synced = false; lastScope = null; announced = false; editingDeclared = false; voidPendingRestore();
        // the restore's answer may be lost with this connection: unfreeze; if it committed, the reconnect finds the restored note's new
        // identity and reloads (anything typed meanwhile stays in this history's local draft, offered under earlier drafts)
        if (restoring && !restoredOk) { unfreeze(); showNotice('The connection dropped during the restore; if it was applied, this page reloads when it reconnects.'); }
      }
      renderStatus();
    },
    // edit is enabled only when the sync server granted read-write scope to THIS (fresh-ticket) session
    // edit needs: read-write scope for THIS connection, the room identity (drafts are keyed by it), and no pending conversion lock
    onAuthenticated: ({ scope }) => { lastScope = scope; reevaluate(); },
    // The server ends a session (hard 5-minute lifetime) by closing the document and then the socket; the provider's built-in
    // socket reconnect re-authenticates with a fresh ticket (tokenFn). A document closed while the socket stays open is never
    // re-authenticated by the provider itself: close the socket so its reconnect loop does.
    onClose: () => { synced = false; voidPendingRestore(); renderStatus(); setTimeout(() => { if (connected && !synced) reconnect(); }, 2000); },
    onSynced: () => {
      synced = true; everSynced = true; authRetryMs = 3000; connError = null; revealEditor();
      clearTimeout(retryTimer); retryTimer = null;
      reevaluate();
      sendFlush(); renderStatus();
    },
    onAuthenticationFailed: () => {
      lastScope = null; announced = false; editingDeclared = false;
      // The server maps ANY auth-hook failure to "permission-denied"; only the ticket endpoint knows if access was really revoked.
      voidPendingRestore();
      connError = denied ? null : 'Waiting for the sync server…';
      renderStatus();
      // ONE retry timer for both paths (cancelled by a successful sync): a slow re-check after a denial, backoff otherwise
      if (!retryTimer) {
        const ms = denied ? 60_000 : authRetryMs;
        retryTimer = setTimeout(() => { retryTimer = null; reconnect(denied); }, ms);
        if (!denied) authRetryMs = Math.min(authRetryMs * 2, 30_000);
      }
    },
    onStateless: ({ payload }) => {
      let m; try { m = JSON.parse(payload); } catch { return; }
      if (m.reload === 'schema') {                       // our editor schema differs from the server's: read-only, reload ONCE per 5 min
        // reload only if the throttle marker could be WRITTEN (blocked storage would otherwise mean a reload loop): else stay read-only
        if (!reloadAllowed('obt-schema-reload')) { versionMismatch = true; setAccess(false); renderStatus(); return; }
        stopAndReload('This page was updated'); return;
      }
      if ('restored' in m) {                              // our restore committed; the server reloads every page onto the restored note
        if (restoring && m.attempt === restoring.id) { clearTimeout(restoring.timer); restoredOk = true; renderStatus(); }
        return;
      }
      if ('restoreError' in m) {
        if (restoring && m.attempt === restoring.id) { unfreeze(); window.alert(m.message || 'The version could not be restored.'); }
        return;
      }
      if (m.replaced) { stopAndReload(restoredOk ? 'Version restored' : 'This note was replaced by a newer version', restoredOk ? 200 : 1500); return; } // never merge into another history
      if ('drift' in m) { drift = m.drift || false; renderActionBanner(); renderStatus(); return; }   // the digest of the revision shown
      if ('room' in m) {
        if (roomId && m.room && m.room !== roomId) { stopAndReload('This note was replaced by a newer version', 1500); return; }
        // state received before ANY identity cannot be bound to one (it may belong to a replaced history): start over
        if (!roomId && unboundState) { stopAndReload('Reloading the note'); return; }
        const first = !roomId;
        roomId = m.room || roomId; locked = m.locked || null; announced = true; reevaluate(); renderActionBanner();
        if (first && roomId) renderDraftBanner();
        return;
      }
      if (typeof m.flushed === 'number') {
        ackedSeq = Math.max(ackedSeq, m.flushed);
        if (m.flushed >= errorSeq) saveError = null;     // only an ack covering the error's state clears it
        if (firstOwnSeq !== null && m.flushed >= firstOwnSeq) everAcked = true;
      }
      // progress/errors only for the CURRENT unacknowledged state (older replies are obsolete); read-only always applies
      const current = (seq) => seq === localSeq && seq > ackedSeq;
      // progress never replaces an existing error for the same state (e.g. "too large" stays until a covering ack)
      if (typeof m.flushPending === 'number' && current(m.flushPending) && !(saveError && errorSeq === m.flushPending)) { saveError = m.message; errorSeq = m.flushPending; }
      if (typeof m.flushError === 'number') {
        const ro = /read-only/.test(m.message || '');
        if (!current(m.flushError)) { /* obsolete reply (read-only included): access changes come from tickets/auth */ }
        else if (ro) { readOnlyRefused = true; saveError = m.message; errorSeq = m.flushError; setAccess(false); reconnect(); }   // input off; pending -> draft kept + reload
        else {
          // e.g. "too large": the error stays visible until a covering ack; the 4 s retry re-offers the state, so a collaborator's
          // trim (or our own) is picked up without any further edit
          saveError = m.message; errorSeq = m.flushError;
          if (!/too large/.test(m.message || '')) setTimeout(sendFlush, 1000);
        }
      }
      renderStatus();
    }
  });

  function sendFlush() {
    // every caller goes through here: nothing to send, not editable, read-only refused, or not in sync -> no flush
    if (!connected || !synced || !canEdit || !editingDeclared || readOnlyRefused || stopped || ackedSeq >= localSeq) return;
    provider.sendStateless(JSON.stringify({ flush: localSeq, snap: b64(Y.encodeSnapshot(Y.snapshot(ydoc))) }));
  }
  ydoc.on('update', (_u, origin) => {
    if (origin === provider) { if (!announced && !roomId) unboundState = true; renderStatus(); return; }   // remote change: not ours to save
    // A local change while NOT editable is the editor's own normalization of content it cannot represent (e.g. a node unknown to this
    // schema): never recorded, drafted or flushed. The local copy has diverged, so this page reloads before it may ever edit.
    if (!canEdit && origin !== 'draft') { tainted = true; return; }
    localSeq += 1;
    if (origin !== 'draft' && firstOwnSeq === null) firstOwnSeq = localSeq;   // first own edit of this session
    saveDraft();
    clearTimeout(flushTimer); flushTimer = setTimeout(sendFlush, 250);
    renderStatus();
  });
  // a stuck or refused flush (lost message, server hiccup, size limit) is re-offered; never "Saving…" forever
  const flushInterval = setInterval(sendFlush, 4000);
  // Leaving while an edit is neither acknowledged by the server nor safely in the local draft would lose it: ask the browser to warn.
  // (also while stopped: the access-loss / replacement path keeps unprotected text on screen for copying; its own automatic reload
  // only happens once the edit is protected or acknowledged, so it never triggers this warning)
  const unprotected = () => ackedSeq < localSeq && !draftProtected();
  const onBeforeUnload = (e) => { if (unprotected()) { e.preventDefault(); e.returnValue = ''; } };
  const onPageHide = () => { if (ackedSeq < localSeq) { try { draftPut(Y.encodeStateAsUpdate(ydoc)).catch(() => {}); } catch { /* best effort */ } } };
  // a Turbolinks navigation does not unload the window: ask the same question before leaving the task page in-app
  const onBeforeVisit = (e) => { if (unprotected() && !window.confirm('Your latest changes are not saved yet and not safely stored on this device. Leave this page anyway?')) e.preventDefault(); };
  window.addEventListener('beforeunload', onBeforeUnload);
  window.addEventListener('pagehide', onPageHide);
  document.addEventListener('turbolinks:before-visit', onBeforeVisit);
  // Teardown on leaving the page in-app (incl. browser Back/Forward, which Turbolinks cannot cancel). The UI is detached at once; the
  // socket, the flush loop and the leave-page warning stay alive until every edit of this instance is acknowledged by the server or
  // committed to the local draft - only then is the instance finalized (an unsaved edit is never dropped by navigation).
  let finalized = false, detached = false, waitTimer = null;
  const recheckAfterRestore = async (gen = restoreGen) => {   // one loop per restore: a loop of an older restore stops
    if (gen !== restoreGen || gone() || finalized || root.style.visibility !== 'hidden') return;
    const st = await accountState();                    // 'other' conceals (the note leaves the pane; recovery only for the original account)
    if (gone() || finalized || gen !== restoreGen) return;   // the page was cached again meanwhile: only the newest restore's check counts
    // same account: apply its CURRENT edit permission first (edit access lost -> the usual read-only / stop path, as without a restore)
    if (st === 'same' && !concealed && !lastTicketCanEdit) { ticketEdit = false; setAccess(false); }
    if (st === 'same' || concealed) { if (!concealed) withdrawRecovery(); root.style.visibility = ''; return; }
    if (unprotected()) offerDetachedRecovery('Not saved yet');   // unknown (offline): stays hidden, its edits stay downloadable
    setTimeout(() => recheckAfterRestore(gen), 5000);
  };
  const restoreHook = {
    unprotected: () => !finalized && unprotected(),
    restored: () => { if (finalized) return; if (detached) { if (unprotected()) offerDetachedRecovery(stopReason || 'Not saved yet'); } else recheckAfterRestore(restoreGen); },
  };
  restoreHooks.add(restoreHook);
  const paneAC = new AbortController();               // the pane's own listeners (toggle / export / import), removed on teardown
  // entering the back/forward cache: the Versions dialog lives under <body>, outside the hidden pane -> remove it and void its pending
  // responses (notes-boot.js removes it too, even before the bundle has run)
  window.addEventListener('pagehide', (e) => { if (e.persisted) { ++openingSeq; ++versionsSeq; versionsDlg?.remove(); versionsDlg = null; } }, { signal: paneAC.signal });
  const finalize = () => {
    if (finalized) return; finalized = true;
    restoreHooks.delete(restoreHook);
    clearInterval(waitTimer);
    clearInterval(flushInterval); clearTimeout(flushTimer); clearTimeout(retryTimer);
    window.removeEventListener('beforeunload', onBeforeUnload); window.removeEventListener('pagehide', onPageHide);
    stopped = true;
    try { provider.destroy(); } catch { /* already closed */ }
    const p = dbP; dbP = null; p?.then((db) => db.close(), () => {});   // (an open still pending closes itself on success)
  };
  const teardown = () => {
    token.cancelled = true;
    if (!detached) {
      detached = true;
      if (ackedSeq < localSeq) saveDraft();             // one more, revision-tracked draft write (a success lets the instance finalize)
      resolver.stop(); paneAC.abort();
      document.removeEventListener('turbolinks:before-visit', onBeforeVisit); document.removeEventListener('turbolinks:visit', teardown);
      try { tb?.closeAll('teardown'); } catch { /* gone */ }
      try { refHolder?.destroy(); } catch { /* gone */ } refHolder = null;
      { const hb = root.querySelector('[data-obt="shortcuts"]'); if (hb) hb.hidden = true; }
      try { editor?.destroy(); } catch { /* already destroyed */ }
      editor = null;                                    // later callbacks of this instance never touch an editor again
      ++openingSeq; ++versionsSeq; versionsDlg?.remove(); versionsDlg = null;   // pending version requests are void too
      // reset the pane to its server-rendered state (the page may be cached by Turbolinks and shown again)
      ['obt-drafts-banner', 'obt-action-banner'].forEach((id) => root.querySelector(`#${id}`)?.remove());
      root.querySelector('.obt-versions-button')?.remove();
      const ed = el('obt-editor'), fb = el('obt-fallback');
      if (ed) { ed.innerHTML = ''; ed.hidden = true; }
      if (fb) fb.hidden = concealed;                      // after an account switch / access loss the note stays hidden
      try { tb?.destroy(); } catch { /* gone */ } tb = null; bar.innerHTML = ''; bar.hidden = true; bar.removeAttribute('role');
      delete root.dataset.mounted;
      if (window.__obtTeardown === teardown) window.__obtTeardown = null;
    }
    if (!unprotected()) { withdrawRecovery(); finalize(); return; }   // (a notice offered earlier, e.g. by a restore, goes too)
    // already stopped while the page was shown (it can no longer sync): offer the text right away instead of waiting forever.
    // Either way keep watching: once the edits are protected (the teardown draft write above landed, or an ack) the notice is withdrawn
    // and the instance finalized; if the latest draft write FAILED or stays pending for 5 s (text only in memory), offer the download.
    const t0 = Date.now();
    if (stopped) offerDetachedRecovery(stopReason || 'Saving stopped');
    waitTimer = setInterval(() => {
      if (!unprotected()) { withdrawRecovery(); finalize(); return; }
      if (stopped || draftFailedRev === draftRev || Date.now() - t0 > 5000) offerDetachedRecovery(stopped ? (stopReason || 'Saving stopped') : 'Not saved yet');
    }, 500);
  };
  document.removeEventListener('turbolinks:visit', window.__obtTeardown); // the startup cancel is replaced by the full teardown
  window.__obtTeardown = teardown;
  document.addEventListener('turbolinks:visit', teardown);

  const friendly = (m) => (/fetch failed|HTTP 5|ECONN|timed? ?out|abort/i.test(m) ? 'storage unavailable, retrying' : m);
  function statusText() {
    if (concealed) return { t: ackedSeq < localSeq && !draftProtected() ? `${concealReason}. ${HIDDEN_NOTE}` : `${concealReason}. The notes are hidden.`, k: 'error' };   // nothing note-specific once concealed
    if (copyWarning) return { t: copyWarning, k: 'error' };
    if (restoredOk) return { t: 'Version restored; reloading…', k: 'saved' };
    if (restoring) return { t: 'Restoring the version… (editing is paused)', k: 'saving' };
    if (liveUnavailable && !everSynced) return { t: 'Live editing unavailable: showing the last saved version; retrying', k: 'error' };
    if (denied) return { t: 'You do not have access to these notes', k: 'error' };
    if (taintStuck) return { t: 'Read only: this page changed the note while displaying it and cannot edit it safely; please report this', k: 'error' };
    if (versionMismatch) return { t: 'Read only: this page and the sync server are on different versions; try reloading later', k: 'error' };
    if (locked?.reason === 'schema') return { t: `Read only: this note was saved by an editor version this page cannot edit safely (${(locked.unsupported || []).join(', ')})`, k: 'error' };
    if (locked) return { t: `Read only: this note contains content the new editor cannot keep (${(locked.unsupported || []).join(', ') || 'formatting'}); it must be approved for conversion first`, k: 'error' };
    if (notice) return { t: notice, k: 'error' };
    if (saveError && ackedSeq < localSeq) return { t: `Not saved yet: ${friendly(saveError)}`, k: 'error' };
    if (!synced && !connected && localSeq === 0) return { t: connError || (everSynced ? 'Offline' : 'Connecting…'), k: connError ? 'error' : '' };
    if (ackedSeq >= localSeq) {
      if (!canEdit) return (everSynced && !grantPending) ? { t: 'Read only', k: 'saved' } : { t: connError || 'Connecting…', k: connError ? 'error' : '' };
      // "Saved" only for this client's own edits covered by a commit acknowledgement; merely being in sync with the server is "Synced"
      if (synced) return everAcked ? { t: 'Saved', k: 'saved' } : { t: 'Synced', k: 'saved' };
      if (everAcked) return { t: 'Saved · offline', k: 'saved' };
      return { t: connError || (everSynced ? 'Offline' : 'Connecting…'), k: connError ? 'error' : '' };
    }
    if (connected && synced) return { t: 'Saving…', k: 'saving' };
    return { t: draftProtected() ? 'Unsaved changes on this device (offline)' : 'Unsaved changes (offline, not protected on this device)', k: 'error' };
  }
  function renderStatus() { const s = statusText(); statusEl.textContent = s.t; statusEl.dataset.kind = s.k; updateActions?.(); try { scheduleRegions(); } catch { /* before the pane is wired */ } }

  // ---- editor ---------------------------------------------------------------------------------------------
  // Refuse a single LOCAL change that INSERTS more than ~400 KB of text (UTF-8 bytes of the inserted slices, so CJK text and
  // large replacements are measured honestly) with a clear notice; remote/collaborator transactions are not filtered.
  const MAX_CHANGE = 400_000;
  const utf8 = new TextEncoder();
  let noticeTimer = null;   // one timer: a newer notice gets its full 6 s
  const showNotice = (t) => { notice = t; renderStatus(); clearTimeout(noticeTimer); noticeTimer = setTimeout(() => { notice = null; renderStatus(); }, 6000); };
  // Two people making the same structural change to one block at the same moment (e.g. both "• list") leave two blocks: a CRDT limit,
  // deliberately not resolved automatically (see concurrent-dupes.js); the people involved are told (best effort).
  watchConcurrentDuplicates(ydoc, (t) => showNotice(`Edited at the same moment as someone else: nearby blocks now contain the same text ("${t.length > 40 ? `${t.slice(0, 40)}…` : t}"). Review both before making changes.`));
  const sizeGuard = Extension.create({
    name: 'obtSizeGuard',
    addProseMirrorPlugins() {
      return [new Plugin({ filterTransaction: (tr, state) => {
        if (!tr.docChanged || tr.getMeta(ySyncPluginKey)) return true;
        let bytes = 0;
        for (const step of tr.steps) {
          const c = step.slice?.content;
          if (c) bytes += utf8.encode(c.textBetween(0, c.size, '\n', '\ufffc')).length;
          if (bytes > MAX_CHANGE) break;
        }
        if (bytes <= MAX_CHANGE) return true;
        showNotice('That change is too large for a note (about 400 KB of text at a time); nothing was inserted');
        return false;
      } })];
    }
  });
  // Pasted / dropped images (paste-guard.js, upload.js). A clipboard / drag that is only image files is uploaded as task images and inserted
  // once every file is stored; images inside pasted web content (data: / inline svg) are replaced by a visible text marker; files next to
  // other content are left out with a notice; on the paths ProseMirror skips, anything that would be lost refuses the whole action.
  let droppedImages = 0;                               // images marked by transformPastedHTML in the clipboard being handled now
  let currentUpload = null;                            // the one upload of this editor in flight (its own insertion compares itself)
  const csrf = () => document.querySelector('meta[name="csrf-token"]')?.content || '';
  const mayAddImages = () => navigator.onLine && !stopped && !concealed && connected && synced && canEdit && editingDeclared && !readOnlyRefused && !!editor?.isEditable;
  const uploadImages = async (view, files, pos) => {
    const problem = currentUpload ? 'Wait until the current image upload finishes; nothing was inserted.' : precheck(files);
    if (problem) { showNotice(problem); return; }
    if (!mayAddImages()) { showNotice('Images can be added only while Notes is connected; nothing was inserted.'); return; }
    if (!placement(view.state, pos)) { showNotice('Images cannot be placed there (for example inside a code block); nothing was inserted.'); return; }
    const anchor = anchorAt(view.state, pos);
    if (!anchor) { showNotice('Images can be added only while Notes is connected; nothing was inserted.'); return; }
    const op = currentUpload = {};
    try {
      notice = 'Uploading image…'; clearTimeout(noticeTimer); renderStatus();
      const token = await uploadImage(files[0], { url: root.dataset.imageUploadUrl, csrf, signal: paneAC.signal });
      if (currentUpload !== op || stopped) return;
      if (!mayAddImages()) { showNotice('The image was stored, but the note can no longer be edited here; nothing was inserted.'); return; }
      if (editor.view.composing) { showNotice('The image was not inserted because text was being composed there; paste it again.'); return; }
      const r = insertImages(editor.view, anchor, [token]);
      showNotice(r === 'ok' ? 'Image added.'
        : r === 'gone' ? 'The place where the image was pasted no longer exists; nothing was inserted.'
          : 'The image could not be placed there; nothing was inserted.');
    } catch (e) {
      if (!stopped) showNotice(`The image could not be added (${e.message}). The note was not changed.`);
    } finally { if (currentUpload === op) currentUpload = null; }
  };
  let htmlLost = 0;                                    // images in the HTML flavour the editor cannot keep (classification)
  const route = (view, dt, event, skipped, pos) => {
    droppedImages = 0; htmlLost = 0;
    if (!view.editable) return false;
    // ONE early paste decision: an explicit plain-text paste (Shift held, as ProseMirror tracks it) or a paste into a code block stays
    // plain text - never an upload, never HTML (drops are classified independently of it)
    // (ProseMirror's own rule: Shift+Insert is an ordinary paste, keyCode 45)
    const plain = event.type === 'paste' && ((!!view.input?.shiftKey && view.input?.lastKeyCode !== 45) || !!view.state.selection.$from.parent.type.spec.code);
    const { kind, lost } = classify(dt, skipped, plain);
    if (kind === 'default') { htmlLost = lost; return false; }
    event.preventDefault();
    if (kind === 'refuse') showNotice(REFUSED);
    else if (kind === 'noText') showNotice('Nothing was inserted: there is no plain text to paste.');
    else uploadImages(view, [...dt.files], pos());
    return true;
  };
  const leftOut = (dt, slice) => {
    // (marked: the HTML flavour was pasted and its images became markers; otherwise ProseMirror pasted the text/plain flavour - a code
    // block, a plain-text paste - and the images were simply not part of it)
    const marked = droppedImages, files = lostFiles(dt) + (marked ? 0 : htmlLost);
    droppedImages = 0; htmlLost = 0;
    if (!marked && !files) return false;
    if (sliceIsEmpty(slice)) { showNotice(REFUSED); return true; }   // true: no transaction, a selection is not replaced by nothing
    showNotice(marked ? MARKED : LEFT_OUT); return false;
  };
  // toolbar shells (BubbleMenu / FloatingMenu take their element at creation) and the "/" registry (handlers live in toolbar.js)
  const shells = createMenuShells();
  const tbHolder = { handlers: null };
  const slashRegistry = () => {
    if (!tb) return [];
    const blk = (id, label, group, keywords, kind, arg) => ({ id, label, group, keywords, scope: 'block', run: (t) => tb.blockRun(t, kind, arg) });
    const ch = (id, label, group, keywords, open) => ({ id, label, group, keywords, scope: 'block', run: (t, r) => open(t, r || bar.getBoundingClientRect(), null) });
    return [
      blk('p', 'Text', 'Text', ['text', 'paragraph', 'normal'], 'paragraph'),
      blk('h1', 'Heading 1', 'Text', ['heading', 'h1', 'title'], 'heading', 1), blk('h2', 'Heading 2', 'Text', ['heading', 'h2'], 'heading', 2),
      blk('h3', 'Heading 3', 'Text', ['heading', 'h3'], 'heading', 3),
      blk('ul', 'Bulleted list', 'Lists', ['bullet', 'list', 'ul'], 'bulletList'), blk('ol', 'Numbered list', 'Lists', ['numbered', 'ordered', 'list', 'ol'], 'orderedList'),
      blk('task', 'Checklist', 'Lists', ['checklist', 'todo', 'task'], 'taskList'),
      blk('section', 'Section', 'Insert', ['section', 'divider', 'part'], 'section'),
      ch('table', 'Table…', 'Insert', ['table', 'grid'], tb.tableChooser), ch('plate', 'Well plate…', 'Insert', ['plate', 'well', '96', 'wells'], tb.plateChooser),
      blk('code', 'Code block', 'Insert', ['code', 'script', 'sequence'], 'codeBlock'), blk('quote', 'Quote', 'Insert', ['quote', 'blockquote'], 'quote'),
      blk('hr', 'Divider', 'Insert', ['divider', 'hr', 'line', 'rule'], 'divider'),
      blk('critical', 'Critical point', 'Lab blocks', ['critical', 'warning', 'caution'], 'critical'),
      blk('pause', 'Pause point', 'Lab blocks', ['pause', 'stop', 'freeze'], 'pause'),
      ch('timer', 'Timer…', 'Lab blocks', ['timer', 'countdown', 'clock', 'incubation'], tb.timerChooser),
      ch('structure', 'Protein structure…', 'Science', ['structure', 'protein', 'pdb', '3d', 'molecule'], tb.structureChooser),
      ch('alignment', 'Sequence alignment…', 'Science', ['alignment', 'fasta', 'msa', 'sequences'], tb.alignmentChooser),
      ch('network', 'Network / pathway…', 'Science', ['network', 'pathway', 'graph', 'cytoscape'], tb.networkChooser),
      { id: 'symbol', label: 'Symbol…', group: 'Inline', keywords: ['symbol', 'micro', 'degree', 'greek'], scope: 'inline', run: (t, r) => tb.symbolChooser(t, r || bar.getBoundingClientRect(), null) },
      blk('mixture', 'Mixture prep table', 'Lab blocks', ['mixture', 'mix', 'master', 'pcr'], 'mixture'),
      { id: 'attachment', label: 'Attachment (file)…', group: 'Inline', keywords: ['attachment', 'file', 'upload'], scope: 'inline', run: (t) => inserts.attachment(t) },
      { id: 'steplink', label: 'Protocol step link…', group: 'Inline', keywords: ['step', 'protocol', 'link'], scope: 'inline', run: (t, r) => stepLink(t, r) },
      { id: 'image', label: 'Insert image…', group: 'Inline', keywords: ['image', 'picture', 'photo', 'gel'], scope: 'inline', run: (t) => pickImage(t) }
    ];
  };
  // "Insert image…": file chooser -> optional description (alt text) -> the existing upload path -> ONE insertion at the target (toolbar:
  // after the selection, never replacing it; "/image": replaces the validated "/query" only after a successful upload)
  // Everything started here (file picker, description chooser, upload, insertion) is bound to the access grant it started under: any
  // access change (revocation, re-grant, restore, stop) bumps accessEpoch and voids it.
  function pickImage(target) {
    if (!mayAddImages()) { showNotice('Images can be added only while Notes is connected; nothing was inserted.'); return; }
    const epoch = editEpoch;
    const still = () => epoch === editEpoch && !!tb && !stopped && !restoring && mayAddImages();
    const input = document.createElement('input'); input.type = 'file'; input.accept = 'image/png,image/jpeg,image/webp';
    const atRel = target.kind === 'after' ? anchorAt(editor.state, editor.state.selection.to) : null;
    input.addEventListener('change', () => {
      const files = [...(input.files || [])];
      if (!files.length) return;
      if (!still()) { showNotice('Edit access changed while choosing the file; nothing was inserted.'); return; }
      const problem = currentUpload ? 'Wait until the current image upload finishes; nothing was inserted.' : precheck(files);
      if (problem) { showNotice(problem); return; }
      openPanel(tb.owner, { anchor: bar.getBoundingClientRect(), label: 'Image description', onDone: (how) => { if (how === 'escape' && editor?.isEditable) editor.view.focus(); }, build: (body, close) => {
        const l = document.createElement('label'); l.className = 'obt-panel__field'; l.textContent = 'Description (alt text, optional)';
        const i = document.createElement('input'); i.type = 'text'; i.maxLength = 250; l.append(i);
        const go = document.createElement('button'); go.type = 'button'; go.className = 'obt-panel__btn obt-panel__btn--primary'; go.textContent = 'Insert';
        const cancel = document.createElement('button'); cancel.type = 'button'; cancel.className = 'obt-panel__btn'; cancel.textContent = 'Cancel';
        go.addEventListener('click', () => { close('run'); if (still()) uploadForTarget(files[0], target, atRel, i.value.trim().slice(0, 250), epoch); else showNotice('Edit access changed; nothing was inserted.'); });
        cancel.addEventListener('click', () => close('escape'));
        i.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); go.click(); } });
        body.append(l, go, cancel);
        return i;
      } });
    });
    input.click();
  }
  async function uploadForTarget(file, target, atRel, alt, epoch) {
    if (!mayAddImages()) { showNotice('Images can be added only while Notes is connected; nothing was inserted.'); return; }
    const op = currentUpload = {};
    try {
      notice = 'Uploading image…'; clearTimeout(noticeTimer); renderStatus();
      const token = await uploadImage(file, { url: root.dataset.imageUploadUrl, csrf, signal: paneAC.signal });
      if (currentUpload !== op || stopped) return;
      if (!mayAddImages() || !editor || epoch !== editEpoch || restoring) { showNotice('The image was stored, but the note can no longer be edited here; nothing was inserted.'); return; }
      if (editor.view.composing) { showNotice('The image was not inserted because text was being composed there; insert it again.'); return; }
      const { state } = editor;
      const img = state.schema.nodes.image.create({ token, alt: alt || null });
      let from, to;
      if (target.kind === 'after' || target.kind === 'at') {
        const b = ySyncPluginKey.getState(state)?.binding;
        const pos = b && atRel ? relativePositionToAbsolutePosition(b.doc, b.type, atRel, b.mapping) : null;
        if (pos == null || !placement(state, pos)) { showNotice('The place for the image changed meanwhile; nothing was inserted.'); return; }
        from = to = pos;
      } else if (target.kind === 'inlineQuery') {
        const r = resolveInlineQuery(editor, target); if (!r) { showNotice('The "/" command text changed meanwhile; nothing was inserted.'); return; }
        ({ from, to } = r);
      } else {
        const r = resolveTarget(editor, target); if (!r) { showNotice('The "/" command text changed meanwhile; nothing was inserted.'); return; }
        from = r.from + 1; to = r.to - 1;
      }
      const content = placement(state, from, [token]);
      if (!content) { showNotice('The image could not be placed there; nothing was inserted.'); return; }
      const undo = yUndoPluginKey.getState(state)?.undoManager; undo?.stopCapturing();
      const tr = from === to ? state.tr.insert(from, content.firstChild?.type === state.schema.nodes.paragraph ? state.schema.nodes.paragraph.create(null, img) : img) : state.tr.replaceWith(from, to, img);
      editor.view.dispatch(tr); undo?.stopCapturing();
      showNotice('Image added.');
    } catch (e) {
      if (!stopped) showNotice(`The image could not be added (${e.message}). The note was not changed.`);
    } finally { if (currentUpload === op) currentUpload = null; }
  }
  editor = new Editor({
    element: el('obt-editor'),
    editable: false,                                   // enabled only after the sync server grants edit scope
    editorProps: {
      attributes: { id: `obt-editor-pm-${instanceId}`, role: 'textbox', 'aria-multiline': 'true', 'aria-label': 'Notes' },
      // (skipped: ProseMirror leaves a composition paste to the browser and ignores a drop it cannot place)
      // (paste: the images go right AFTER a selection, which is never deleted; drop: where the pointer is)
      handleDOMEvents: { paste: (view, e) => route(view, e.clipboardData, e, view.composing, () => view.state.selection.to),
                         drop: (view, e) => { const at = view.posAtCoords({ left: e.clientX, top: e.clientY }); return route(view, e.dataTransfer, e, !at, () => at.pos); } },
      transformPastedHTML: (html) => { const r = stripDroppedImages(html); droppedImages = r.count; return r.html; },
      // a pasted / dropped COPY of a timer gets a fresh id (its local countdown is its own); an internal move keeps it
      // timer copies get fresh ids: paste here; an internal drag only at its drop, once copy vs move is known (dropTimerCopy)
      clipboardTextSerializer: (slice) => formulaClipboardText(slice),   // '' (not a formula table): Tiptap's serializer
      transformPasted: (slice, view) => (view?.dragging && slice === view.dragging.slice ? slice : transformFormulaPaste(freshTimerIds(slice))),
      handlePaste: (view, e, slice) => leftOut(e.clipboardData, slice),
      handleDrop: (view, e, slice, moved) => leftOut(e.dataTransfer, slice) || dropTimerCopy(view, e, slice, moved)
    },
    extensions: [...schemaExtensions(mention, BrowserImage, BrowserDetails, science), Collaboration.configure({ document: ydoc }), sizeGuard,
      formulaExtension({ notice: showNotice, say: (t) => tb?.say(t) }),   // column formulas (formula-editor.js)
      Extension.create({ name: 'obtRemoteBlock', addProseMirrorPlugins: () => [remotePlugin()] }),
      ...shells.extensions, shortcutExtension(tbHolder),
      slashExtension({ registry: () => slashRegistry(), liveRegion: el('obt-mention-live'), onOpen: (ed) => closeMentionPicker(ed),
                       owner: { open: (pp) => (tb ? tb.owner.open(pp) : pp), release: (pp) => tb?.owner.release(pp) } })]
  });
  // ---- toolbar, bubble, "+", "/" (plan-v34) -----------------------------------------------------------------------------------------
  const heading = root.querySelector('.obt-notes__title');
  if (heading) heading.tabIndex = -1;                  // focus target when an edit control disappears (access loss, restore)
  const helpBtn = root.querySelector('[data-obt="shortcuts"]');   // header twin of the toolbar's "?" (shown while the toolbar is hidden)
  // protocol step links (step-links.js): the picker of Insert / "/", following a link, the button on step headers
  const stepLinks = createStepLinks({ root, editor, csrf: csrf(), signal: paneAC.signal, notice: showNotice, popout: !!document.getElementById('obt-popout-strip'),
    owner: { closeAll: (how) => tb?.owner.closeAll(how), open: (p) => tb?.owner.open(p), release: (p) => tb?.owner.release(p) } });
  // where a picker inserts: resolved when something is chosen, not when the menu was opened
  const placeFor = (target) => {
    const atRel = target.kind === 'after' || target.kind === 'at' ? anchorAt(editor.state, editor.state.selection.to) : null;
    return () => {
      if (atRel) {
        const b = ySyncPluginKey.getState(editor.state)?.binding;
        const pos = b ? relativePositionToAbsolutePosition(b.doc, b.type, atRel, b.mapping) : null;
        return pos == null || !editor.state.doc.resolve(pos).parent.inlineContent ? null : { from: pos, to: pos };
      }
      if (target.kind === 'inlineQuery') return resolveInlineQuery(editor, target);
      const r = resolveTarget(editor, target);
      return r && { from: r.from + 1, to: r.to - 1 };
    };
  };
  const popupOwner = { closeAll: (how) => tb?.owner.closeAll(how), open: (p) => tb?.owner.open(p), release: (p) => tb?.owner.release(p) };
  const stepLink = (target, anchor) => stepLinks.pick(anchor || bar.getBoundingClientRect(), placeFor(target));
  const insertsApi = createInserts({ root, editor, csrf: csrf(), signal: paneAC.signal, notice: showNotice, owner: popupOwner, taskId: root.dataset.taskId });
  const from = (name) => (target, anchor) => insertsApi[name](anchor || bar.getBoundingClientRect(), placeFor(target));
  const inserts = { attachment: (target) => insertsApi.attachment(placeFor(target)), insertTemplate: from('insertTemplate'),
    saveTemplate: (target, anchor) => insertsApi.saveTemplate(anchor || bar.getBoundingClientRect()), savedSearch: from('savedSearch'), lookup: from('lookup') };
  tb = createToolbar({ editor, bar, shells, live: el('obt-mention-live'), notice: showNotice, heading, pickImage, stepLink, inserts, slashClose: () => editor && closeSlash(editor),
                      onPopup: () => editor && closeMentionPicker(editor), onHelp: (btn) => ref.open('button', btn),
                      onVisible: (on) => { if (helpBtn) helpBtn.hidden = on; } });
  tbHolder.handlers = tb.handlers;
  // ---- keyboard shortcut quick reference (shortcuts.js + reference.js) ------------------------------------------------------------
  const ref = createReference({ editor: () => editor, heading, bar, focusBarButton: (b) => !!tb?.focusButton(b),
    protocol: () => !document.getElementById('obt-popout-strip'),
    closePopups: () => { tb?.owner.closeAll('replaced'); if (editor) { closeSlash(editor); closeMentionPicker(editor); } } });
  refHolder = ref;
  // one of our popups / pickers, the Versions dialog or a core modal is open: the opener chord does nothing then
  const popupOpen = () => !!(tb?.owner.isOpen() || document.getElementById('obt-mention-list') || document.getElementById('obt-slash-list')
    || document.querySelector('dialog[open]') || document.querySelector('.modal.in, .modal.show'));
  editor.on('update', () => scheduleRegions());
  tb.setVisible(false);
  // ---- task-page pane: fallback, collapse toggle, Markdown export / import -----------------------------------------------------
  // The pane shows the last SAVED note (server-rendered, read-only) until the editor has synced; if live editing stays unavailable the
  // fallback remains, with a status saying so.
  function revealEditor() {
    if (gone() || stopped) return;
    const fb = el('obt-fallback'), ed = el('obt-editor');
    if (ed && ed.hidden) { if (fb) fb.hidden = true; ed.hidden = false; }
  }
  function wirePane() {
    window.addEventListener('resize', scheduleRegions, { signal: paneAC.signal });
    // the opener chord: ONE bubbling listener on the pane root (editor, toolbar, header, fallback, read-only editor all inside it)
    root.addEventListener('keydown', (e) => {
      // guards first (plan §4): an event that does not open the reference is left alone
      if (e.defaultPrevented || e.isComposing || e.repeat || !matches(e, OPENER.keys) || popupOpen() || !editor) return;
      e.preventDefault();                               // (macOS: Option+Shift+K would type the Apple-logo character U+F8FF here)
      ref.open('chord', document.activeElement);
    }, { signal: paneAC.signal });
    wirePopout();
    if (helpBtn) {
      helpBtn.textContent = msg('dialog.open'); helpBtn.title = `${msg('dialog.open')} (${displayId(OPENER.id)})`; helpBtn.setAttribute('aria-keyshortcuts', ariaId(OPENER.id));
      helpBtn.hidden = tb.isVisible();
      helpBtn.addEventListener('click', () => ref.open('button', helpBtn), { signal: paneAC.signal });
    }
    scheduleRegions();
    setTimeout(() => { if (!everSynced) { liveUnavailable = true; renderStatus(); } }, 8000);
    const act = (name) => root.querySelector(`[data-obt="${name}"]`);
    const toggle = act('toggle'), body = el('obt-notes-body');
    toggle?.addEventListener('click', () => { const open = toggle.getAttribute('aria-expanded') !== 'true'; toggle.setAttribute('aria-expanded', String(open)); if (body) body.hidden = !open; }, { signal: paneAC.signal });
    act('export')?.addEventListener('click', async () => {
      const e = stamp(); if (concealed || !(await sameAccountConfirmed()) || e !== stamp()) { window.alert(`${OTHER_ACCOUNT}\n\n${UNCONFIRMED}`); return; }
      if (concealed || gone() || !editor) return;   // an account switch detected while waiting
      const json = editor.getJSON();
      // what Markdown cannot keep: asked BEFORE the download (Cancel = no file) or named in a notice after it (plan-v22 1.9)
      const rep = exportReport(json);
      const asks = [];
      if (rep.mergedTables) asks.push(`${rep.mergedTables} table${rep.mergedTables === 1 ? ' has' : 's have'} merged cells; in Markdown, values after a merged cell can appear under the wrong column.`);
      if (rep.legacyLanguages) asks.push(`${rep.legacyLanguages} code-block language${rep.legacyLanguages === 1 ? '' : 's'} will be shortened to a plain name.`);
      if (asks.length && !window.confirm(`${asks.join('\n')}\n\nExport anyway?`)) return;
      const text = toMarkdown(json); // mentions as SciNote tokens; images as scinote-image:<token> references
      const a = document.createElement('a');
      a.href = URL.createObjectURL(new Blob([text.endsWith('\n') ? text : `${text}\n`], { type: 'text/markdown' }));
      a.download = `${root.dataset.filename || 'notes'}.md`; a.click();
      setTimeout(() => URL.revokeObjectURL(a.href), 10_000);
      const lost = [];
      if (rep.styled) lost.push('text colours, highlights and alignment are not kept in Markdown');
      if (rep.richCells) lost.push(`${rep.richCells} table cell${rep.richCells === 1 ? '' : 's'} with several paragraphs or lists ${rep.richCells === 1 ? 'was' : 'were'} simplified`);
      if (lost.length) showNotice(`Exported. ${lost.join('; ')}.`);
    }, { signal: paneAC.signal });
    // Import accepts text only: UTF-8 (BOM optional) or UTF-16 with a BOM, decoded strictly. Undecodable bytes or C0 control
    // characters other than tab / line feed / form feed / carriage return (NUL, ESC, ...; and DEL) mark a binary or mislabeled
    // file: null, and the import is refused (the input's `accept` is only a picker hint). A supported-text check, not a type detector.
    const importText = (buf) => {
      const b = new Uint8Array(buf);
      const enc = b[0] === 0xff && b[1] === 0xfe ? 'utf-16le' : b[0] === 0xfe && b[1] === 0xff ? 'utf-16be' : 'utf-8';
      let text; try { text = new TextDecoder(enc, { fatal: true }).decode(b); } catch { return null; }   // drops the BOM
      return /[\u0000-\u0008\u000b\u000e-\u001f\u007f]/.test(text) ? null : text;
    };
    const file = act('file');
    act('import')?.addEventListener('click', () => file?.click(), { signal: paneAC.signal });
    file?.addEventListener('change', async () => {
      const f = file.files?.[0]; file.value = '';
      if (!f || !canEdit || restoring) return;
      if (f.size > 1024 * 1024) { showNotice('That file is too large to import (1 MB maximum)'); return; }
      let buf;
      try { buf = await f.arrayBuffer(); } catch { showNotice('That file could not be read'); return; }
      if (gone() || !editor || !canEdit || restoring) return;        // left the page, lost edit access or a restore started while reading
      const text = importText(buf);
      if (text == null) { showNotice('Nothing was imported: choose a Markdown or plain-text file saved as UTF-8 (or UTF-16 with a BOM)'); return; }
      if (!text.trim()) { showNotice('That file is empty; nothing was imported'); return; }   // (an empty insert would delete the selection)
      const json = formulaImport(splitTokens(markdown().parse(text)));   // tokens -> mention nodes (never inside code); "Name := expr" headers
      // an inline data: image is never stored (convert.js refuses it, so the note would stop saving): it becomes a visible marker
      let dropped = 0;
      const fixImages = (n) => {                                     // scinote-image:<token> -> the task image reference again
        if (n.type === 'image' && /^scinote-image:[0-9a-zA-Z]{1,16}$/.test(n.attrs?.src || '')) n.attrs = { ...n.attrs, token: n.attrs.src.slice(14), src: null };
        if (n.content) {
          n.content = n.content.map((c) => {
            if (c.type !== 'image' || !/^\s*data:/i.test(String(c.attrs?.src || ''))) return c;
            dropped += 1;
            const marker = { type: 'text', text: '[Image not imported]' };
            return n.type === 'doc' ? { type: 'paragraph', content: [marker] } : marker;
          });
          n.content.forEach(fixImages);
        }
        return n;
      };
      fixImages(json);
      if (dropped) showNotice(`${dropped} embedded image${dropped === 1 ? ' was' : 's were'} not imported: marked [Image not imported]. Paste the image itself to add it.`);
      // INSERTED at the cursor (an ordinary, undoable edit; the size guard applies)
      editor.chain().focus().insertContent(json.content || []).run();
    }, { signal: paneAC.signal });
  }
  // ---- Notes pop-out (plan .trial/plans/popout-editors/plan-v6.md §5): "Open in new window" opens the task page in Notes-only mode as an
  // independent window (noopener: no reference either way; a new window per click). Size / position are a hint only: the pop-out stores
  // its last geometry, the next open passes it (browsers may clamp the position to the opener's screen).
  function wirePopout() {
    const GEOM = 'obt-popout-geom:notes';
    const btn = root.querySelector('[data-obt="popout"]');
    if (btn) {
      btn.hidden = false;
      btn.addEventListener('click', () => {
        let g = null; try { g = JSON.parse(localStorage.getItem(GEOM) || 'null'); } catch { g = null; }
        const int = (v, lo, hi) => (Number.isFinite(v) ? Math.round(Math.min(hi, Math.max(lo, v))) : null);
        const sw = screen.availWidth || 1920, sh = screen.availHeight || 1080;
        const w = int(g?.w, 360, sw) ?? Math.min(900, sw), h = int(g?.h, 320, sh) ?? Math.round(sh * 0.9);
        const x = int(g?.x, -100000, 100000), y = int(g?.y, -100000, 100000);
        const f = ['noopener', 'popup', `width=${w}`, `height=${h}`];
        if (x != null && y != null) f.push(`left=${x}`, `top=${y}`);
        window.open(btn.dataset.popoutUrl, '_blank', f.join(','));
      }, { signal: paneAC.signal });
    }
    if (document.getElementById('obt-popout-strip')) {   // this window IS a pop-out: remember its geometry for the next one
      let t = 0;
      paneAC.signal.addEventListener('abort', () => clearTimeout(t));   // a pending save never runs after this render (e.g. a visit)
      const save = () => { clearTimeout(t); if (paneAC.signal.aborted || !document.getElementById('obt-popout-strip')) return; try { localStorage.setItem(GEOM, JSON.stringify({ w: outerWidth, h: outerHeight, x: screenX, y: screenY })); } catch { /* storage off */ } };
      window.addEventListener('resize', () => { clearTimeout(t); t = setTimeout(save, 500); }, { signal: paneAC.signal });
      window.addEventListener('pagehide', save, { signal: paneAC.signal });
    }
  }
  updateActions = () => {
    const exp = root.querySelector('[data-obt="export"]'), imp = root.querySelector('[data-obt="import"]');
    if (exp) exp.disabled = !everSynced || concealed;
    if (imp) imp.disabled = !canEdit || !!restoring;   // no programmatic edit while a restore is pending
  };
  wirePane();
  renderStatus();
  // test hooks: only with ?obt_debug=1
  if (DEBUG) window.__obt = { Y, ydoc, provider, editor, tb: () => tb, ref: () => ref, names, resolver, snap: (d) => b64(Y.encodeSnapshot(Y.snapshot(d))), state: () => ({ localSeq, ackedSeq, connected, synced, draftOk: draftProtected(), draftReadFailed, tainted, saveError, connError, copyWarning, readOnlyRefused, canEdit, denied, status: statusEl.textContent, textLen: editor?.getText().length ?? 0 }), draftKey };
}
function mount() {
  window.__obtTeardown?.();                            // the previous instance (earlier visit), even if it is still starting
  const root = document.getElementById('obt-notes-root');
  if (!root || root.dataset.mounted === '1') return;
  root.dataset.mounted = '1';
  const statusEl = root.querySelector('#obt-status');
  // cancellation registered BEFORE any await: a mount still waiting for its ticket is cancelled by the next visit
  const token = { cancelled: false };
  const cancel = () => { token.cancelled = true; delete root.dataset.mounted; document.removeEventListener('turbolinks:visit', cancel); if (window.__obtTeardown === cancel) window.__obtTeardown = null; };
  window.__obtTeardown = cancel;
  document.addEventListener('turbolinks:visit', cancel);
  main(root, statusEl, root.dataset.debug === '1', token).catch((e) => { if (!token.cancelled) { statusEl.textContent = `Error: ${e.message}`; statusEl.dataset.kind = 'error'; } });
}
window.ObtNotes = { mount };
mount();
