// SPDX-License-Identifier: MPL-2.0
// P0 spike client: Tiptap + Yjs + Hocuspocus. "Saved" == server committed a snapshot containing our exact local state.
import * as Y from 'yjs';
import { Editor, Extension } from '@tiptap/core';
import { Plugin } from '@tiptap/pm/state';
import { ySyncPluginKey } from '@tiptap/y-tiptap';
import { schemaExtensions, schemaFingerprint, FIELD } from './schema.js';
import { yXmlFragmentToProsemirrorJSON } from '@tiptap/y-tiptap';
import { MarkdownManager } from '@tiptap/markdown';
import Collaboration from '@tiptap/extension-collaboration';
import { HocuspocusProvider } from '@hocuspocus/provider';
import { mentionExtension, createNameStore, createResolver, closeMentionPicker } from './mention-ui.js';

const root = document.getElementById('obt-spike');
const statusEl = document.getElementById('obt-status');
const b64 = (u8) => { let s = ''; u8.forEach((x) => { s += String.fromCharCode(x); }); return btoa(s); };
const unb64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));

async function main() {
  let res;
  try { res = await fetch(root.dataset.ticketUrl, { credentials: 'same-origin', headers: { Accept: 'application/json' } }); }
  catch { statusEl.textContent = 'Cannot reach the server (retrying)'; setTimeout(main, 15_000); return; }
  if (res.status === 403 || res.status === 404) { statusEl.textContent = 'You do not have access to these notes (checking again in a minute)'; setTimeout(main, 60_000); return; }
  if (!res.ok) { statusEl.textContent = `Cannot open notes (HTTP ${res.status})`; setTimeout(main, 15_000); return; }
  const cfg = await res.json();
  const ydoc = new Y.Doc();
  const names = createNameStore();
  const resolver = createResolver({ url: root.dataset.mentionResolveUrl, taskId: root.dataset.taskId, names,
                                   csrf: () => document.querySelector('meta[name="csrf-token"]')?.content || '' });
  const mention = mentionExtension({ searchUrl: root.dataset.mentionSearchUrl, taskId: root.dataset.taskId, names, resolver, liveRegion: document.getElementById('obt-mention-live') });
  // the SAME schema as the sync server; its fingerprint is sent on every authentication (another schema = read-only + reload)
  const SCHEMA_FP = schemaFingerprint(schemaExtensions(mention));
  // Room identity (sha256 of the HTML the note was seeded from), announced by the server on connect. A local copy or draft built on
  // another identity is NEVER merged (server refuses it; drafts are keyed by it).
  let roomId = null;

  // ---- local draft (IndexedDB), keyed by account + note + schema + room identity; never cleared by acks -------------
  // (a draft from another schema or another note history stays stored under its own key and is never merged automatically)
  const draftKey = () => (roomId ? `obt:${cfg.user_id}:${cfg.doc}:${SCHEMA_FP}:${roomId}` : null);
  const idb = () => new Promise((resolve, reject) => {
    const r = indexedDB.open('obt-drafts', 1);
    r.onupgradeneeded = () => r.result.createObjectStore('drafts');
    r.onsuccess = () => resolve(r.result); r.onerror = () => reject(r.error);
  });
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
  // The unpublished draft is applied only once the SYNC SERVER has authenticated this session with edit scope AND the latest fresh
  // ticket says can_edit (never at page open): a viewer, or a session not yet authorized, never displays it. It stays stored either way.
  let draftLoaded = false, draftReadFailed = false;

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
      try { return new MarkdownManager({ extensions: schemaExtensions() }).serialize(json); }
      catch { const t = (n) => (n.text || '') + (n.content || []).map(t).join(n.type === 'paragraph' ? '' : '\n'); return t(json); }   // other schema: plain text
    } finally { d.destroy(); }
  };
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
    document.getElementById('obt-drafts-banner')?.remove();
    if (!keys.length) return;
    const others = keys.filter((k) => k !== current);
    const box = document.createElement('div');
    box.id = 'obt-drafts-banner'; box.className = 'obt-banner'; box.setAttribute('role', 'region'); box.setAttribute('aria-label', 'Local drafts');
    box.textContent = `Local drafts of this note are stored on this device (${keys.length}) that cannot be applied here: from a previous version of the note or of the editor${keys.includes(current) ? ', or saved while you had edit access' : ''}. They may already have been saved. `;
    const dl = document.createElement('button'); dl.type = 'button'; dl.textContent = 'Download (.md)';
    dl.addEventListener('click', async () => {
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
        if (!window.confirm('Discard the earlier local drafts of this note (from a previous version of the note or of the editor)? They may contain changes that were never saved. This cannot be undone.')) return;
        let kept = 0;
        try {
          await idbReq((st) => {
            for (const k of others) {
              const g = st.get(k);
              g.onsuccess = () => { if (sameBytes(g.result, seen.get(k))) st.delete(k); else if (g.result !== undefined) kept += 1; };   // gone already: nothing kept
            }
          }, 'readwrite');
        } catch { /* keep the banner */ }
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
  let canEdit = false, ticketEdit = false, grantPending = false, accessEpoch = 0, stopped = false;
  let lastScope = null, locked = null, versionMismatch = false;
  let announced = false;
  let tainted = false, taintStuck = false;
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
  const bar = document.getElementById('obt-toolbar');

  // Stop editing and reload once the latest draft write has committed (nothing is lost: every local change is in this account's draft;
  // after reload a viewer does not apply it). If the draft store failed, keep the text on screen with a persistent copy warning.
  const stopAndReload = (why, minDelayMs = 0) => {
    stopped = true; canEdit = false; grantPending = false; ++accessEpoch;
    try { provider.disconnect(); } catch { /* not yet created */ }   // no further reconnects / tickets for this page
    if (editor) { closeMentionPicker(editor); editor.setEditable(false); } bar.hidden = true;
    const t0 = Date.now();
    const go = () => {
      if (Date.now() - t0 < minDelayMs) { setTimeout(go, 100); return; }   // e.g. let a retired room unload before reconnecting
      if (!draftProtected() && draftFailedRev !== draftRev) {
        // a stalled draft write must not leave the user waiting silently: warn after 5 s, keep waiting, reload once it lands
        if (Date.now() - t0 > 5000 && !copyWarning) { copyWarning = `${why}. Your unsaved changes are still being stored on this device; copy them if this message stays.`; renderStatus(); }
        setTimeout(go, 100); return;
      }
      if (draftProtected() || ackedSeq >= localSeq) location.reload();
      else { copyWarning = `${why}. Your unsaved changes could not be stored on this device; copy them before leaving.`; renderStatus(); }
    };
    go();
  };
  const setAccess = (edit) => {
    if (stopped) return;
    const epoch = ++accessEpoch;                         // a newer access change supersedes any draft read still in flight
    grantPending = false;
    if (edit && tainted) {                               // never edit from a diverged local copy: reload ONCE per 5 min, then stay read-only
      if (!reloadAllowed('obt-taint-reload')) { taintStuck = true; renderStatus(); return; }
      stopAndReload('Reloading to enable editing'); return;
    }
    if (!edit && canEdit && ackedSeq < localSeq) { stopAndReload('You no longer have edit access'); return; }
    canEdit = edit;
    if (edit) readOnlyRefused = false;
    const apply = () => { if (editor) { if (!edit) closeMentionPicker(editor); editor.setEditable(edit); } bar.hidden = !edit; renderStatus(); };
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
    try {
      const r = await fetch(root.dataset.ticketUrl, { credentials: 'same-origin', headers: { Accept: 'application/json' } });
      if (r.status === 403 || r.status === 404) { denied = true; ticketEdit = false; setAccess(false); return ''; }
      if (!r.ok) return '';
      const j = await r.json();
      if (stopped) return '';
      // another account signed in (another tab): never publish this account's document/draft under it
      if (j.user_id !== cfg.user_id) { stopAndReload('You signed in as a different user'); return ''; }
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
    onStatus: ({ status }) => { connected = status === 'connected'; if (!connected) { synced = false; lastScope = null; announced = false; editingDeclared = false; voidPendingRestore(); } renderStatus(); },
    // edit is enabled only when the sync server granted read-write scope to THIS (fresh-ticket) session
    // edit needs: read-write scope for THIS connection, the room identity (drafts are keyed by it), and no pending conversion lock
    onAuthenticated: ({ scope }) => { lastScope = scope; reevaluate(); },
    // The server ends a session (hard 5-minute lifetime) by closing the document and then the socket; the provider's built-in
    // socket reconnect re-authenticates with a fresh ticket (tokenFn). A document closed while the socket stays open is never
    // re-authenticated by the provider itself: close the socket so its reconnect loop does.
    onClose: () => { synced = false; voidPendingRestore(); renderStatus(); setTimeout(() => { if (connected && !synced) reconnect(); }, 2000); },
    onSynced: () => {
      synced = true; everSynced = true; authRetryMs = 3000; connError = null;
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
      if (m.replaced) { stopAndReload('This note was replaced by a newer version', 1500); return; } // never merge into another history
      if ('room' in m) {
        if (roomId && m.room && m.room !== roomId) { stopAndReload('This note was replaced by a newer version', 1500); return; }
        // state received before ANY identity cannot be bound to one (it may belong to a replaced history): start over
        if (!roomId && unboundState) { stopAndReload('Reloading the note'); return; }
        const first = !roomId;
        roomId = m.room || roomId; locked = m.locked || null; announced = true; reevaluate();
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
  setInterval(sendFlush, 4000);
  // Leaving while an edit is neither acknowledged by the server nor safely in the local draft would lose it: ask the browser to warn.
  window.addEventListener('beforeunload', (e) => {
    // (also while stopped: the access-loss / replacement path keeps unprotected text on screen for copying; its own automatic reload
    // only happens once the edit is protected or acknowledged, so it never triggers this warning)
    if (ackedSeq < localSeq && !draftProtected()) { e.preventDefault(); e.returnValue = ''; }
  });
  window.addEventListener('pagehide', () => { if (ackedSeq < localSeq) { try { draftPut(Y.encodeStateAsUpdate(ydoc)).catch(() => {}); } catch { /* best effort */ } } });

  const friendly = (m) => (/fetch failed|HTTP 5|ECONN|timed? ?out|abort/i.test(m) ? 'storage unavailable, retrying' : m);
  function statusText() {
    if (copyWarning) return { t: copyWarning, k: 'error' };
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
  function renderStatus() { const s = statusText(); statusEl.textContent = s.t; statusEl.dataset.kind = s.k; }

  // ---- editor ---------------------------------------------------------------------------------------------
  // Refuse a single LOCAL change that INSERTS more than ~400 KB of text (UTF-8 bytes of the inserted slices, so CJK text and
  // large replacements are measured honestly) with a clear notice; remote/collaborator transactions are not filtered.
  const MAX_CHANGE = 400_000;
  const utf8 = new TextEncoder();
  const showNotice = (t) => { notice = t; renderStatus(); setTimeout(() => { notice = null; renderStatus(); }, 6000); };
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
  editor = new Editor({
    element: document.getElementById('obt-editor'),
    editable: false,                                   // enabled only after the sync server grants edit scope
    editorProps: { attributes: { role: 'textbox', 'aria-multiline': 'true', 'aria-label': 'Notes' } },
    extensions: [...schemaExtensions(mention), Collaboration.configure({ document: ydoc }), sizeGuard]
  });
  {
    [['B', () => editor.chain().focus().toggleBold().run()], ['I', () => editor.chain().focus().toggleItalic().run()],
     ['S', () => editor.chain().focus().toggleStrike().run()], ['H1', () => editor.chain().focus().toggleHeading({ level: 1 }).run()],
     ['H2', () => editor.chain().focus().toggleHeading({ level: 2 }).run()], ['• list', () => editor.chain().focus().toggleBulletList().run()],
     ['1. list', () => editor.chain().focus().toggleOrderedList().run()], ['quote', () => editor.chain().focus().toggleBlockquote().run()],
     ['undo', () => editor.chain().focus().undo().run()], ['redo', () => editor.chain().focus().redo().run()]].forEach(([label, fn]) => {
      const b = document.createElement('button'); b.type = 'button'; b.textContent = label; b.addEventListener('click', fn); bar.appendChild(b);
    });
    bar.hidden = true;
  }
  renderStatus();
  // test hooks for the spike only
  window.__obt = { ydoc, provider, editor, names, resolver, snap: (d) => b64(Y.encodeSnapshot(Y.snapshot(d))), state: () => ({ localSeq, ackedSeq, connected, synced, draftOk: draftProtected(), draftReadFailed, tainted, saveError, connError, copyWarning, readOnlyRefused, canEdit, denied, status: statusEl.textContent, textLen: editor.getText().length }), draftKey };
}
main().catch((e) => { statusEl.textContent = `Error: ${e.message}`; statusEl.dataset.kind = 'error'; });
