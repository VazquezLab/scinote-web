// SPDX-License-Identifier: MPL-2.0
// Collaborative Notes sync server. Relays Yjs; stores ONLY through Rails (system of record).
// "Saved" contract: a client's flush {flush: seq, snap} is acked ONLY after a PostgreSQL commit whose CAPTURED Yjs snapshot contains the client's
// snapshot (state vector AND delete set). Autosave and flush share one persistence path per room.
import { Server } from '@hocuspocus/server';
import * as Y from 'yjs';
import crypto from 'node:crypto';
import * as decoding from 'lib0/decoding';
import { htmlToUpdate, ydocToHtml, schemaIssues, mentionedUsers, restoredState, SCHEMA_FP, COMPATIBLE_SCHEMA_FPS } from './convert.bundle.mjs';

const env = process.env;
const TICKET_SECRET = env.OBT_TICKET_SECRET || '', INTERNAL_SECRET = env.OBT_INTERNAL_SECRET || '';
const RAILS_URL = env.RAILS_URL, HOST = env.HOST || '127.0.0.1', PORT = Number(env.PORT || 3100);
const HEX64 = /^[0-9a-f]{64,}$/;
if (!HEX64.test(TICKET_SECRET) || !HEX64.test(INTERNAL_SECRET) || TICKET_SECRET === INTERNAL_SECRET || !RAILS_URL) {
  console.error('OBT_TICKET_SECRET / OBT_INTERNAL_SECRET (generated hex, >= 64 chars, distinct) and RAILS_URL are required'); process.exit(1);
}
// Behind a TLS-terminating proxy Rails runs with force_ssl and would redirect these plain-HTTP loopback calls; RAILS_FORWARDED_PROTO=https
// marks them as proxied-https. Only allowed when RAILS_URL is exactly the configured loopback web server, http://127.0.0.1:<RAILS_WEB_PORT>
// (the deployment passes both), so the header can never be sent anywhere else.
const FORWARDED_PROTO = env.RAILS_FORWARDED_PROTO || '';
if (FORWARDED_PROTO) {
  const webPort = env.RAILS_WEB_PORT || '';
  const portOk = /^[1-9]\d{0,4}$/.test(webPort) && Number(webPort) <= 65535;
  if (FORWARDED_PROTO !== 'https' || !portOk || RAILS_URL !== `http://127.0.0.1:${webPort}`) {
    console.error('RAILS_FORWARDED_PROTO must be "https", and RAILS_URL must equal http://127.0.0.1:<RAILS_WEB_PORT>'); process.exit(1);
  }
}
const origins = new Set((env.ALLOWED_ORIGINS || '').split(',').filter(Boolean));
// Test-only overrides can only SHORTEN the session / LOWER the cap; anything non-numeric falls back to the default.
const override = (v, def, min) => { const n = Number(v); return Number.isFinite(n) && n > 0 ? Math.min(def, Math.max(min, n)) : def; };
const SESSION_MS = override(env.OBT_SESSION_MS, 5 * 60 * 1000, 10_000);   // hard lifetime = revocation window
// Note size: the EFFECTIVE limit is the rendered HTML (SciNote's task description; core validates <= RICH_TEXT_MAX_LENGTH characters),
// checked here before a store request is built. The Yjs state and request caps below are backstops (README "Notes size limit").
const MAX_HTML_CHARS = 1_000_000;                 // = core Constants::RICH_TEXT_MAX_LENGTH (Ruby String#length = code points)
const MAX_DOC_BYTES = override(env.OBT_MAX_DOC_BYTES, 8 * 1024 * 1024, 64 * 1024);   // Yjs state backstop (= NoteDoc::MAX_BYTES)
const HARD_DOC_BYTES = Math.floor(MAX_DOC_BYTES * 1.25);   // memory ceiling: between the two the note stays editable (so content can be removed) but is not saved
const MAX_MESSAGE_BYTES = 1024 * 1024;            // one inbound message
const MAX_RAILS_RESPONSE = 12 * 1024 * 1024;      // base64 of MAX_DOC_BYTES + JSON
// the Rails route limit (16 MB, BodyLimit) minus headroom: measured on the exact serialized body (test-only override: lower only)
const MAX_STORE_BODY = override(env.OBT_MAX_STORE_BODY, 16 * 1024 * 1024 - 64 * 1024, 64 * 1024);
const DEBUG = env.OBT_SYNC_DEBUG === '1';          // test-only scheduling trace (off by default)
const LEASE_MS = 15_000;                          // per-connection permission re-check (revocation window on an open connection)
const MAX_WAITERS = 100;
const log = (...a) => console.log(new Date().toISOString(), ...a);   // never log tickets or secrets
const debug = (...a) => { if (DEBUG) log('debug', ...a); };
// Only Sync/SyncReply messages carrying sync step 2 or an update can change the document; flushes, awareness and auth must not
// consume the note's size budget. Returns the Yjs update payload, null if the message cannot change the document, or
// 'unknown' if it cannot be decoded (treated conservatively).
function syncPayload(msg) {
  try {
    const d = decoding.createDecoder(msg);
    decoding.readVarString(d);
    const type = decoding.readVarUint(d);
    if (type !== 0 && type !== 4) return null;
    const sub = decoding.readVarUint(d);
    if (sub !== 1 && sub !== 2) return null;
    return decoding.readVarUint8Array(d);
  } catch { return 'unknown'; }
}
const docChanging = (msg) => syncPayload(msg) !== null;
const b64 = (u8) => Buffer.from(u8).toString('base64');
const fromB64 = (s) => new Uint8Array(Buffer.from(s, 'base64'));

async function rails(path, body, method = 'POST') {
  const res = await fetch(RAILS_URL + path, {
    method, redirect: 'error',   // never follow a redirect (e.g. force_ssl) with the secret
    headers: { 'X-OBT-Secret': INTERNAL_SECRET, 'Content-Type': 'application/json', Accept: 'application/json',
               ...(FORWARDED_PROTO && { 'X-Forwarded-Proto': FORWARDED_PROTO }) },
    body: body ? JSON.stringify(body) : undefined, signal: AbortSignal.timeout(10_000)
  });
  if (Number(res.headers.get('content-length') || 0) > MAX_RAILS_RESPONSE) throw new Error('Rails response too large');
  const reader = res.body.getReader(), chunks = []; let total = 0;          // count bytes while streaming; never buffer past the cap
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    total += value.length;
    if (total > MAX_RAILS_RESPONSE) { await reader.cancel(); throw new Error('Rails response too large'); }
    chunks.push(value);
  }
  const text = Buffer.concat(chunks).toString('utf8');
  let json = null; try { json = JSON.parse(text); } catch { /* non-JSON */ }
  return { status: res.status, json };
}

// Canonical room names only: "note:<positive integer>" with no leading zeros, and it must equal the signed task id.
const taskIdOf = (name) => { const m = /^note:([1-9][0-9]*)$/.exec(name); return m ? Number(m[1]) : null; };

function verifyTicket(token, documentName) {
  const [body, sig] = String(token || '').split('.');
  if (!body || !sig) throw new Error('bad ticket');
  const want = crypto.createHmac('sha256', TICKET_SECRET).update(body).digest('hex');
  const a = Buffer.from(sig), b = Buffer.from(want);
  if (a.length !== b.length || !crypto.timingSafeEqual(a, b)) throw new Error('bad signature');
  const t = JSON.parse(Buffer.from(body, 'base64url').toString());
  if (!Number.isSafeInteger(t.t) || !Number.isSafeInteger(t.u)) throw new Error('bad ticket payload');
  if (t.x * 1000 < Date.now()) throw new Error('expired ticket');
  if (documentName !== `note:${t.t}`) throw new Error('ticket is for another note');
  return t;
}

// ---- snapshot containment (ranges, no per-clock loop) ----------------------------------------------------------
function mergedRanges(items) {
  const s = [...items].sort((x, y) => x.clock - y.clock), out = [];
  for (const { clock, len } of s) {
    const last = out[out.length - 1];
    if (last && clock <= last[1]) last[1] = Math.max(last[1], clock + len); else out.push([clock, clock + len]);
  }
  return out;
}
function covered(ranges, from, to) {               // is [from, to) inside one merged range? (binary search)
  let lo = 0, hi = ranges.length - 1;
  while (lo <= hi) { const mid = (lo + hi) >> 1; if (ranges[mid][1] <= from) lo = mid + 1; else if (ranges[mid][0] > from) hi = mid - 1; else return ranges[mid][1] >= to; }
  return false;
}
function snapshotContains(a, b) {                  // does snapshot a contain snapshot b?
  for (const [client, clock] of b.sv) if ((a.sv.get(client) || 0) < clock) return false;
  for (const [client, items] of b.ds.clients) {
    const ranges = mergedRanges(a.ds.clients.get(client) || []);
    for (const { clock, len } of items) if (len > 0 && !covered(ranges, clock, clock + len)) return false;
  }
  return true;
}

// ---- one persistence path per room ----------------------------------------------------------------------------
const rooms = new Map();
const room = (name) => {
  if (!rooms.has(name)) rooms.set(name, { gen: 0, dirty: false, inflight: null, timer: null, backoff: 0, waiters: new Map(), stored: 0, pending: 0, refused: null, doc: null,
    seedDigest: null, roomId: null, seedHtml: null, locked: null, replaced: false, committedSnap: null, seedLossy: false, lockInfo: null, drift: false,
    loadToken: null, restoring: false, admitting: 0, editor: null, editors: new Set() });
  return rooms.get(name);
};
function schedule(name, delay = 0) {
  const r = room(name);
  if (r.replaced || r.timer || r.inflight || r.restoring) {         // a retired room never saves again; none during a restore
    if (DEBUG && (r.inflight || r.timer)) debug('schedule declined', name, r.inflight ? '(save in flight)' : '(retry timer armed)');
    return;
  }
  r.timer = setTimeout(() => { r.timer = null; runSave(name); }, delay);
}
// A size refusal. `snap` = the captured state it refused when the refusal is repeatable for that state (cached in `r.refused`); null when
// it depends on something else (a conflict merge, a bare 413): then it is retried with backoff like other transient failures.
class TooLarge extends Error { constructor(message, snap = null) { super(message); this.snap = snap; } }
const TOO_LARGE = 'this note is too large to save (the stored note would exceed the server\'s size limit); remove content';
const tooLargeHtml = (what, n, limit) => `this note is too large to save: its ${what} HTML has ${n.toLocaleString('en-US')} characters (limit ${limit.toLocaleString('en-US')}); remove content`;
const codePoints = (s) => { let n = 0; for (const _ of s) n++; return n; };   // = Ruby String#length, without an array
// the live room has nothing beyond the state that was refused: saving it again cannot succeed (any change clears this)
const refusedStill = (r) => !!r.refused && !!r.doc && snapshotContains(r.refused.snap, Y.snapshot(r.doc));
class ReadOnly extends Error {}
class Replaced extends Error {}
class RenderFailed extends Error {}
class InvalidState extends Error {}
class Drift extends Error {}
class NeedsApproval extends Error {}
// the load gate's fingerprint rule, shared with conflict merges: a state last written by another, unlisted schema is never adopted
const foreignSchema = (fp) => !!fp && fp !== SCHEMA_FP && !COMPATIBLE_SCHEMA_FPS.includes(fp);
// `editors`: everyone who changed the document since the last successful save (SciNote records their activity). Each capture
// takes them over from the room, so an edit made while the request is in flight goes with the next save; a failed save puts
// them back.
async function commit(name, r) {
  const taken = new Set();
  try {
    return await store(name, r, taken);
  } catch (e) {
    for (const u of taken) r.editors.add(u);
    throw e;
  }
}
async function store(name, r, taken) {
  const id = taskIdOf(name);
  const capture = () => {
    for (const u of r.editors) taken.add(u);
    r.editors.clear();
    return { bytes: Y.encodeStateAsUpdate(r.doc), snap: Y.snapshot(r.doc), editor: r.editor };
  };
  let cap = capture();
  for (let attempt = 0; attempt < 6; attempt++) {
    if (cap.bytes.length > MAX_DOC_BYTES) throw new TooLarge(TOO_LARGE, cap.snap);
    // the SciNote copy is rendered from the EXACT captured state that is posted (re-rendered after every merge)
    // Never persist a state this schema would refuse to load: concurrent edits can merge into a transiently invalid structure (e.g. an
    // empty list) that the connected editors repair immediately; retry instead of storing it.
    let html, mentioned;
    const d = new Y.Doc();
    try {
      Y.applyUpdate(d, cap.bytes);
      const bad = schemaIssues(d);
      if (bad.length) throw new InvalidState(bad.join(' '));
      try { html = ydocToHtml(d); } catch (e) { throw new RenderFailed(e.message); }
      mentioned = mentionedUsers(d);                 // from the SAME captured state as the mirror
    } finally { d.destroy(); }
    const chars = codePoints(html);                  // the effective limit, before any request is built
    if (chars > MAX_HTML_CHARS) throw new TooLarge(tooLargeHtml('rendered', chars, MAX_HTML_CHARS), cap.snap);
    const body = { base_generation: r.gen, room_id: r.roomId, schema_fp: SCHEMA_FP, ydoc: b64(cap.bytes), html, mentioned_users: mentioned, editor_ids: [...taken] };
    if (cap.editor) body.last_editor_id = cap.editor;      // the last person who changed this state (SciNote's item record names them)
    if (r.gen === 0) { body.seed_digest = r.seedDigest; if (r.seedHtml !== null) body.seed_html = r.seedHtml; if (r.seedLossy) body.lossy_seed = true; }
    if (Buffer.byteLength(JSON.stringify(body)) > MAX_STORE_BODY) throw new TooLarge(TOO_LARGE, cap.snap);
    const res = await rails(`/obt/internal/docs/${id}`, body);
    if (res.status === 200) {
      r.gen = res.json.generation; r.seedHtml = null; r.committedSnap = cap.snap; r.loadToken = res.json.load_token || r.loadToken;
      r.stored = Y.encodeStateAsUpdate(r.doc).length; r.pending = 0;   // re-measure the LIVE room (includes edits accepted meanwhile)
      return cap.snap;                                                // acks are still checked against the CAPTURED snapshot
    }
    if (res.status === 403 && res.json?.error === 'readonly') throw new ReadOnly('this task is read-only');
    if (res.status === 413) {                       // Rails' check of the SANITIZED HTML is repeatable; a bare 413 (no counts) is not cached
      const { error, chars: n, limit } = res.json || {};
      if (error === 'too_large' && Number.isSafeInteger(n) && Number.isSafeInteger(limit)) throw new TooLarge(tooLargeHtml('sanitized', n, limit), cap.snap);
      throw new TooLarge(TOO_LARGE);
    }
    if (res.status === 409) {                       // stale base: merge what Rails has (CRDT) - size-checked BEFORE touching the live room
      // Another history (description changed since the seed, another seed or conversion won, or the doc vanished): NEVER merge two
      // histories - the room is retired; clients reload onto the current note and keep their drafts aside (keyed by room identity).
      if (res.json?.error === 'description_changed') throw Object.assign(new Drift('description changed outside the editor'), { digest: res.json.current_digest, version: res.json.version_id });
      if (res.json?.error === 'approval_required') throw new NeedsApproval('conversion not approved');
      if (res.json?.error === 'seed_changed' || res.json?.error === 'replaced') throw new Replaced(res.json.error);
      if (!res.json?.room_id || res.json.room_id !== r.roomId) throw new Replaced('conflict from another history');
      // the committed state was last written by another, unlisted schema (e.g. a newer server): same rule as on load -> retire
      if (foreignSchema(res.json?.schema_fp)) throw new Replaced(`conflict state written by editor schema ${res.json.schema_fp}`);
      const remote = res.json?.ydoc ? fromB64(res.json.ydoc) : null;
      if (remote) {   // stage on a SCRATCH copy of the CURRENT live state (includes edits accepted while Rails was answering)
        // the COMMITTED state on its own may come from another (e.g. newer) server: if this schema cannot represent it, never expose it to
        // editors (retire -> reload -> read-only lock). Checked FIRST, before any size decision. The UNION with our live edits may be
        // transiently invalid (e.g. an empty list): that is merged and goes through the normal repair-and-retry path, not retirement.
        const scratch = new Y.Doc(); Y.applyUpdate(scratch, remote); const issues = schemaIssues(scratch); scratch.destroy();
        if (issues.length) throw new Replaced(`committed state incompatible with this schema: ${issues.join(' ')}`);
        const merged = Y.mergeUpdates([Y.encodeStateAsUpdate(r.doc), remote]);
        if (merged.length > HARD_DOC_BYTES) throw new TooLarge(TOO_LARGE);   // depends on the remote state: not cached
        Y.applyUpdate(r.doc, remote);
      }
      r.gen = res.json?.generation ?? r.gen;
      cap = capture();
      r.stored = cap.bytes.length; r.pending = 0;     // the merge may have grown the room: refresh the estimate immediately
      log('store conflict, merged', name, 'gen', r.gen);
      continue;
    }
    throw new Error(`store failed: HTTP ${res.status}`);
  }
  throw new Error('store: too many conflicts');
}
// Near the save cap, decide on a scratch copy: accept if the result stays under the memory ceiling, or if it SHRINKS the note (so the
// deletion we ask users to make is never refused). Throws to refuse (the connection closes; the client keeps its change as a draft).
function sizeGate(r, payload, update) {
  if (r.stored + r.pending + update.length <= MAX_DOC_BYTES) return;          // fast path: the upper bound is still under the SAVE cap
  if (payload === 'unknown' || !r.doc) {                                       // cannot measure: conservative ceiling check
    if (r.stored + r.pending + update.length > HARD_DOC_BYTES) throw new Error('note size limit reached');
    return;
  }
  const current = Y.encodeStateAsUpdate(r.doc);
  const tmp = new Y.Doc(); Y.applyUpdate(tmp, current); Y.applyUpdate(tmp, payload);
  const after = Y.encodeStateAsUpdate(tmp).length; tmp.destroy();
  r.stored = current.length; r.pending = 0;
  if (after > HARD_DOC_BYTES && after > current.length) throw new Error('note size limit reached');
}
const reply = (conn, o) => { try { conn.sendStateless(JSON.stringify(o)); } catch { /* closed */ } };
const broadcast = (r, o) => { for (const c of r.doc?.getConnections?.() || []) reply(c, o); };
const kick = (conn) => { reply(conn, { replaced: true }); setTimeout(() => { try { conn.webSocket?.close?.(4001, 'note replaced'); } catch { /* closed */ } }, 50); };
// TERMINAL for this room instance: its in-memory state is not this note's history (any more). Nothing is stored from it again, every
// pending save is cancelled, every connection is told to reload, new connections are refused (gate below), and the room may unload so
// the next connection loads the current note from Rails.
function retire(name, why) {
  const r = room(name);
  if (r.replaced) return;
  r.replaced = true; r.dirty = false; r.refused = null;
  clearTimeout(r.timer); r.timer = null;
  r.waiters.clear();
  for (const c of r.doc?.getConnections?.() || []) kick(c);
  // nobody connected (e.g. the restorer left while the restore ran): unload now, so the next visitor loads the current note directly
  setTimeout(() => { if (r.doc && r.doc.getConnectionsCount() === 0) server.hocuspocus.unloadDocument(r.doc); }, 0);
  log('room retired', name, why);
}
async function runSave(name) {
  const r = room(name);
  if (r.inflight || !r.doc || r.replaced || r.restoring) return;
  if (refusedStill(r)) {                            // unchanged since it was refused: answer, stay dirty (unsaved), do not retry
    for (const [, w] of r.waiters) reply(w.conn, { flushError: w.seq, message: r.refused.message });
    r.waiters.clear();
    return;
  }
  r.dirty = false;
  r.inflight = commit(name, r);
  try {
    const committed = await r.inflight;
    r.backoff = 0; r.refused = null;
    if (r.drift) { r.drift = false; broadcast(r, { drift: false }); }   // Rails accepted the save: the external change was acknowledged
    for (const [sid, w] of r.waiters) {
      if (snapshotContains(committed, w.snap)) { reply(w.conn, { flushed: w.seq }); r.waiters.delete(sid); }
    }
    if (r.waiters.size) r.dirty = true;             // registered after this capture: needs the next store
  } catch (e) {
    if (e instanceof Replaced) retire(name, e.message);
    else if (e instanceof Drift) {                   // an editor must review + acknowledge; retried slowly (and at once after acknowledgment)
      r.dirty = true; r.drift = true; r.backoff = 30_000;
      for (const [, w] of r.waiters) reply(w.conn, { flushError: w.seq, message: 'this note was changed outside the editor: review it under Versions, then choose Continue editing' });
      r.waiters.clear();
      broadcast(r, { drift: { digest: e.digest, version: e.version } });
      log('save paused (description changed outside the editor)', name);
    } else if (e instanceof NeedsApproval) {         // never store a lossy conversion without an approval for THIS room identity
      r.dirty = true; r.locked = r.lockInfo || { reason: 'lossy', unsupported: [] }; r.backoff = 30_000;
      for (const [, w] of r.waiters) reply(w.conn, { flushError: w.seq, message: 'read-only until the conversion is approved' });
      r.waiters.clear();
      broadcast(r, { room: r.roomId, locked: r.locked });
      log('save refused (conversion not approved)', name);
    } else if (e instanceof ReadOnly) {
      r.dirty = true; r.backoff = 30_000;
      for (const [, w] of r.waiters) reply(w.conn, { flushError: w.seq, message: 'read-only access: changes cannot be saved (task is archived)' });
      r.waiters.clear();
      log('save refused (task read-only)', name);
    } else if (e instanceof TooLarge) {
      r.dirty = true;                               // still unsaved => still protected from unload; deleting content can recover it
      if (e.snap && r.doc && !snapshotContains(e.snap, Y.snapshot(r.doc))) {
        r.backoff = 0;                              // stale: the room changed while this state was checked -> save the newer state now
        log('save refused (size limit), room changed meanwhile: retrying', name);
      } else if (e.snap) {                          // retrying the same state cannot help: no retries until the note changes
        r.refused = { snap: e.snap, message: e.message };
        for (const [, w] of r.waiters) reply(w.conn, { flushError: w.seq, message: e.message });
        r.waiters.clear();
        log('save refused (size limit)', name, e.message);
      } else {                                      // not repeatable for this state: retried with backoff
        r.backoff = Math.min(Math.max(1000, r.backoff * 2), 30_000);
        for (const [, w] of r.waiters) reply(w.conn, { flushError: w.seq, message: e.message });
        r.waiters.clear();
        log('save refused (size limit)', name, e.message, 'retry in', r.backoff, 'ms');
      }
    } else {
      r.dirty = true;
      r.backoff = Math.min(Math.max(1000, r.backoff * 2), 30_000);
      const message = e instanceof RenderFailed ? 'could not prepare the SciNote copy, retrying'
        : e instanceof InvalidState ? 'waiting for the editors to repair the note structure, retrying' : 'storage unavailable, retrying';
      for (const [, w] of r.waiters) reply(w.conn, { flushPending: w.seq, message });
      log('save failed', name, e.message, 'retry in', r.backoff, 'ms');
    }
  } finally {
    r.inflight = null;
    if (r.dirty && !r.replaced && !refusedStill(r)) schedule(name, r.backoff);
    else if (r.doc && r.doc.getConnectionsCount() === 0) server.hocuspocus.unloadDocument(r.doc);
  }
}

// After an editor approved a lossy conversion or acknowledged an external change (Rails endpoints), re-read the decision and resume.
async function recheck(name) {
  const r = rooms.get(name);
  if (!r || r.replaced) return;
  if (r.locked?.reason === 'lossy' && r.gen === 0) {
    const res = await rails(`/obt/internal/docs/${taskIdOf(name)}`, null, 'GET');
    if (res.status === 200 && !res.json.ydoc && (res.json.approved_room_ids || []).includes(r.roomId)) {
      r.locked = null; broadcast(r, { room: r.roomId, locked: null }); log('conversion approved', name);
    }
  }
  // drift: retry now; the banner clears only when Rails accepts the save (runSave), never on a client's say-so
  if (r.dirty) { clearTimeout(r.timer); r.timer = null; r.backoff = 0; schedule(name); }
}

function grantEditing(connection, rr) {
  const context = connection.context || {};
  const deny = context.authReadOnly || context.staleSchema || context.revoked || !!rr.locked;
  if (!deny) { context.editing = true; connection.readOnly = false; }
}

// ---- restore an earlier version ---------------------------------------------------------------------------------------------
// The requester must be the ONLY editor and the room clean (its frozen state committed). Rails commits the version as a FRESH history
// (new room_id) in one transaction; the room is then retired and every connection reloads onto it. A definite refusal that leaves the
// room current releases the gate; anything that shows the room is stale, or an unknown outcome, retires it (the reload goes through
// the LOAD operation, whose token rotation fences a delayed request).
const CANON_ID = /^[1-9][0-9]{0,18}$/, HEX64_ONLY = /^[0-9a-f]{64}$/;
// During a restore, a connection that declares editing or sends a document change is CLOSED (never silently ignored): its client's
// normal reconnect re-authenticates, re-declares and re-sends its state (drafts included) after the restore - or reloads onto the
// restored note if it committed.
function restoreBounce(connection) { try { connection.webSocket?.close?.(4005, 'restore in progress'); } catch { /* closed */ } }
const RESTORE_MESSAGES = {
  forbidden: 'You cannot restore versions of this note.', readonly: 'This task is read-only.',
  version_not_found: 'That version no longer exists.', not_restorable: 'This version cannot be restored.',
  digest_mismatch: 'That version changed; reopen Versions and try again.', description_changed: 'The note was changed outside the editor; review it under Versions first.',
  restore_mismatch: 'This version cannot be restored exactly.', too_large: 'This version is too large to restore.'
};
function startRestore(name, connection, document, req) {
  const context = connection.context || {};
  const attempt = typeof req?.attempt === 'string' && /^[0-9a-f]{16}$/.test(req.attempt) ? req.attempt : null;   // echoed: the client matches its own attempt
  const fail = (message) => reply(connection, { restoreError: String(req?.version ?? ''), attempt, message });
  if (!attempt) return fail('Bad request.');
  const r = rooms.get(name);
  if (!r || r.replaced || r.doc !== document) return fail('Reload the page and try again.');
  if (typeof req.version !== 'string' || !CANON_ID.test(req.version) || typeof req.digest !== 'string' || !HEX64_ONLY.test(req.digest)
      || typeof req.snap !== 'string' || req.snap.length > 1_500_000) return fail('Bad request.');
  if (req.room !== r.roomId) return fail('This page shows an older state of the note; reload and try again.');
  if (!context.userId || context.taskId !== taskIdOf(name)) return fail('Bad request.');   // actor + task from the authenticated connection
  if (!context.editing || connection.readOnly || context.authReadOnly || context.staleSchema || context.revoked || r.locked || r.drift || refusedStill(r)) {
    return fail('You cannot edit this note right now.');
  }
  if (r.restoring) return fail('A restore is already in progress.');
  const others = (r.doc.getConnections?.() || []).filter((c) => c !== connection && c.context?.editing);
  if (others.length) return fail("This note is also open in another window or tab (yours or someone else's). Close the others, then try again.");
  let snap; try { snap = Y.decodeSnapshot(fromB64(req.snap)); } catch { return fail('Bad request.'); }
  // the requester's FROZEN state (incl. deletions) and the whole room are committed; nothing applied, admitted, queued or saving
  const clean = !r.inflight && !r.timer && !r.dirty && !r.waiters.size && !r.admitting && r.committedSnap
    && snapshotContains(r.committedSnap, Y.snapshot(r.doc)) && snapshotContains(r.committedSnap, snap);
  if (!clean) return fail('Your latest changes are not saved yet; try again in a moment.');
  if (!r.loadToken) return fail('Reload the page and try again.');
  r.restoring = true;                                  // set in the same turn as the checks above
  runRestore(name, r, connection, context, req).catch((e) => { log('restore failed', name, e.message); endRestore(name, r, connection, req, { error: 'Restore failed.' }); });
}
function endRestore(name, r, connection, req, o) {
  const current = rooms.get(name) === r && !r.replaced;   // bound to THIS room instance (it is pinned while restoring)
  if (o.ok) { reply(connection, { restored: req.version, attempt: req.attempt }); if (current) retire(name, 'version restored'); log('version restored', name, req.version); return; }
  if (o.retire) { reply(connection, { restoreError: req.version, attempt: req.attempt, message: o.error }); if (current) retire(name, `restore: ${o.why}`); return; }
  reply(connection, { restoreError: req.version, attempt: req.attempt, message: o.error });
  if (!current) return;
  r.restoring = false;
  if (r.dirty && !refusedStill(r)) schedule(name);
}
async function runRestore(name, r, connection, context, req) {
  const id = taskIdOf(name);
  const src = await rails(`/obt/internal/docs/${id}/versions/${req.version}?actor_id=${context.userId}`, null, 'GET');
  if (src.status !== 200) return endRestore(name, r, connection, req, { error: RESTORE_MESSAGES[src.json?.error] || 'Could not read that version.' });
  if (src.json.digest !== req.digest) return endRestore(name, r, connection, req, { error: RESTORE_MESSAGES.digest_mismatch });
  const built = restoredState(fromB64(src.json.ydoc));
  if (built.issues.length) return endRestore(name, r, connection, req, { error: RESTORE_MESSAGES.not_restorable });
  if (built.state.length > MAX_DOC_BYTES) return endRestore(name, r, connection, req, { error: RESTORE_MESSAGES.too_large });
  const roomId = crypto.createHash('sha256').update(`obt-restore|${id}|${req.version}|${crypto.randomBytes(16).toString('hex')}`).digest('hex');
  const body = { base_generation: r.gen, room_id: roomId, ydoc: b64(built.state), html: built.html, schema_fp: SCHEMA_FP, mentioned_users: built.mentioned,
                 restore: { version_id: req.version, digest: req.digest, actor_id: context.userId, load_token: r.loadToken, old_room_id: r.roomId } };
  if (Buffer.byteLength(JSON.stringify(body)) > MAX_STORE_BODY) return endRestore(name, r, connection, req, { error: RESTORE_MESSAGES.too_large });
  let res;
  try { res = await rails(`/obt/internal/docs/${id}/restore`, body); } catch (e) {
    return endRestore(name, r, connection, req, { retire: true, why: `outcome unknown (${e.message})`, error: 'Could not confirm the restore; reloading shows the current note.' });
  }
  if (res.status === 200) return endRestore(name, r, connection, req, { ok: true });
  const err = res.json?.error;
  if (res.status >= 500 || !err) return endRestore(name, r, connection, req, { retire: true, why: `outcome unknown (HTTP ${res.status})`, error: 'Could not confirm the restore; reloading shows the current note.' });
  // the room's basis changed (another load / history / generation): the live room is stale -> reload everyone
  if (err === 'restore_fenced' || err === 'conflict') return endRestore(name, r, connection, req, { retire: true, why: err, error: 'The note changed meanwhile; reloading.' });
  return endRestore(name, r, connection, req, { error: RESTORE_MESSAGES[err] || 'Restore failed.' });
}

function handleStateless(payload, connection, documentName, document) {
  const context = connection.context || {};
    let msg; try { msg = JSON.parse(payload); } catch { return; }
    if (msg.recheck === true) { recheck(documentName).catch((e) => log('recheck failed', documentName, e.message)); return; }
    if (msg.editing === true) {                         // the client's declaration: it edits THIS identity (else: other history)
      const rr = room(documentName);
      if (msg.room !== rr.roomId) { connection.readOnly = true; context.replaced = true; kick(connection); return; }
      if (rr.restoring && !rr.replaced) { restoreBounce(connection); return; }   // nobody starts editing during a restore
      grantEditing(connection, rr);
      return;
    }
    if (msg.restore && typeof msg.restore === 'object') { startRestore(documentName, connection, document, msg.restore); return; }
    if (typeof msg.flush !== 'number') return;
    const no = (message) => reply(connection, { flushError: msg.flush, message });
    const rq = room(documentName);
    const denied = context.authReadOnly || context.staleSchema || context.revoked || !!rq.locked;
    if (!denied && !context.editing) return no('not ready yet, retrying');   // editing not declared on this connection yet (retryable)
    if (connection.readOnly) return no(room(documentName).locked ? 'read-only until the conversion is approved' : 'read-only access: changes cannot be saved');
    const r = room(documentName);
    if (r.replaced) return;                             // the client has been told to reload
    if (typeof msg.snap !== 'string' || msg.snap.length > 1_500_000) return no('bad flush');
    let snap; try { snap = Y.decodeSnapshot(fromB64(msg.snap)); } catch { return no('bad flush'); }
    // ONE containment check (no waiting loop): if our room has not applied all of this client's changes yet, the client retries.
    if (!snapshotContains(Y.snapshot(document), snap)) return no('server has not received all changes yet, retrying');
    // already covered by the last COMMITTED state (e.g. a restored draft the server already has): ack, never write a new generation
    if (r.committedSnap && snapshotContains(r.committedSnap, snap)) return reply(connection, { flushed: msg.flush });
    r.doc = document;
    if (refusedStill(r)) return no(r.refused.message);   // the unchanged room was refused: answer at once, no new save attempt
    const sid = connection.socketId;
    if (!r.waiters.has(sid) && r.waiters.size >= MAX_WAITERS) return no('server busy, retrying');
    r.doc = document;
    r.waiters.set(sid, { conn: connection, seq: msg.flush, snap });   // one pending flush per connection (a newer flush replaces it)
    r.dirty = true; schedule(documentName);
}

const server = new Server({
  name: 'obt-sync', address: HOST, port: PORT, quiet: true,
  debounce: 500, maxDebounce: 2000,
  websocketOptions: { maxPayload: HARD_DOC_BYTES + 64 * 1024 },   // frames bounded before decoding (a whole offline draft must fit in one sync reply)

  async onRequest({ request, response }) {
    if (request.url === '/health') {
      response.writeHead(200, { 'Content-Type': 'text/plain' }); response.end('ok');
      return Promise.reject();      // Hocuspocus writes its own response unless the hook rejects (falsy error = handled)
    }
  },

  async onAuthenticate({ token, documentName, requestHeaders, connectionConfig }) {
    const origin = requestHeaders.get('origin');
    if (origins.size && !origins.has(origin)) throw new Error('origin not allowed');
    // token = "<ticket>|<schema fingerprint>|<room identity the local copy was built on, or empty>" (fresh on every authentication)
    const [ticket, schemaFp = '', seed = ''] = String(token || '').split('|');
    const t = verifyTicket(ticket, documentName);
    const a = await rails('/obt/internal/authz', { user_id: t.u, my_module_id: t.t });   // fail CLOSED
    if (a.status !== 200 || !a.json?.can_read) throw new Error('not authorized');
    connectionConfig.readOnly = !(t.e && a.json.can_edit);
    // a client built with another editor schema would delete content it cannot represent: it may read, never write, and is told to reload
    const staleSchema = schemaFp !== SCHEMA_FP;
    if (staleSchema) connectionConfig.readOnly = true;
    // `seed` = the identity (seed digest) this client's local copy was built on; checked against the room per message
    // `editing`: document changes are refused until the client declares (after its own checks) that it is editing this identity
    return { userId: t.u, taskId: t.t, deadline: Date.now() + SESSION_MS, staleSchema, authReadOnly: connectionConfig.readOnly, editing: false,
             revoked: false, announced: false, seed: /^[0-9a-f]{64}$/.test(seed) ? seed : null };
  },

  async connected({ connection, context, documentName }) {   // hard session deadline; the client reconnects with a fresh ticket
    const r = room(documentName);
    if (context?.staleSchema) reply(connection, { reload: 'schema' });
    if (!context.announced) { context.announced = true; reply(connection, { room: r.roomId, locked: r.locked }); }   // fallback
    // read revocation lease (edit permission is checked per message in beforeHandleMessage): a user who lost READ access stops
    // receiving the note within LEASE_MS
    const lease = setInterval(async () => {
      try {
        const a = await rails('/obt/internal/authz', { user_id: context.userId, my_module_id: context.taskId });
        if (a.status === 200 && !a.json?.can_read) { try { connection.webSocket?.close?.(4003, 'access revoked'); } catch { /* closed */ } }
      } catch { /* Rails unreachable: keep the current state; stores fail closed anyway */ }
    }, LEASE_MS);
    lease.unref();
    connection.onClose?.(() => clearInterval(lease));
    const ms = Math.max(0, (context?.deadline || 0) - Date.now());
    setTimeout(() => {
      log('session expired, closing', documentName, 'user', context?.userId);
      // Close the document AND the socket: the provider's normal socket reconnect then re-authenticates with a fresh ticket.
      // (A document-only close leaves the multiplexed socket open and the provider never re-authenticates; re-attaching from the
      // client sends a CLOSE that the server queues and replays into the NEW session, killing it.)
      try { connection.close({ code: 4000, reason: 'session expired' }); } catch (e) { log('session close failed', e.message); }
      try { connection.webSocket?.close?.(4000, 'session expired'); } catch (e) { log('socket close failed', e.message); }
    }, ms).unref();
  },

  async onLoadDocument({ document, documentName }) {     // no degraded load: if Rails cannot load the room, the connection fails and the client retries
    const r = room(documentName);
    // a LOAD (rotates the restore token under the task lock: fences restore requests of any earlier load of this note)
    const res = await rails(`/obt/internal/docs/${taskIdOf(documentName)}?load=1`, null, 'GET');
    if (res.status !== 200) throw new Error(`load failed: HTTP ${res.status}`);
    r.loadToken = res.json.load_token || null; r.restoring = false; r.admitting = 0;
    r.gen = res.json.generation; r.doc = document; r.pending = 0; r.locked = null; r.seedHtml = null; r.replaced = false; r.seedLossy = false; r.drift = false; r.editor = null; r.editors.clear();
    if (res.json.ydoc) {
      Y.applyUpdate(document, fromB64(res.json.ydoc));
      r.seedDigest = res.json.seed_digest || null; r.roomId = res.json.room_id || null;
      r.committedSnap = Y.snapshot(document);        // flushes already covered by this committed state are acked without a write
      // a stored note written by another editor schema must not be edited by this one (it would drop what it cannot represent):
      // checked mechanically on every load (covers notes with no recorded fingerprint); incompatible -> read-only with the reasons
      // also gated: a note last written by ANOTHER known fingerprint (e.g. after a SCHEMA_VERSION bump whose semantics the structural
      // check cannot see) unless that fingerprint is explicitly listed as verified-compatible
      const issues = schemaIssues(document);
      const fp = res.json.schema_fp;
      if (foreignSchema(fp)) issues.push(`written by editor schema ${fp}`);
      if (issues.length) { r.locked = { reason: 'schema', unsupported: issues }; log('stored note locked (schema)', documentName, issues.join(' ')); }
    } else {
      // no doc yet: build it IN MEMORY from the current description (deterministic, seed-derived clientID); nothing is written
      // until the first real edit is committed
      const seedHtml = String(res.json.seed_html || '');
      const conv = htmlToUpdate(seedHtml);
      Y.applyUpdate(document, conv.update);
      r.seedDigest = conv.digest; r.roomId = conv.roomId; r.committedSnap = null;   // nothing committed yet
      if (seedHtml.trim()) r.seedHtml = seedHtml;   // ALWAYS preserve a non-empty original in the first commit (Rails archives Toast UI markdown itself)
      r.seedLossy = conv.report.lossy;
      r.lockInfo = { reason: 'lossy', unsupported: conv.report.unsupported.length ? conv.report.unsupported : conv.report.diff ? ['content the editor would change'] : [] };
      if (conv.report.lossy && !(res.json.approved_room_ids || []).includes(conv.roomId)) r.locked = r.lockInfo;   // approval is bound to the room
    }
    r.stored = Y.encodeStateAsUpdate(document).length;
    log('loaded', documentName, 'gen', r.gen);
  },

  async beforeHandleMessage({ update, documentName, connection, context }) {  // gates + limits BEFORE the update is applied or broadcast
    const r0 = room(documentName);
    // Gates run per message, so they also cover the client's FIRST sync (queued messages are handled before the `connected` hook):
    // a local copy built on another note history is never merged; a lossy conversion awaiting approval accepts no edits.
    if (r0.replaced || (context?.seed && r0.roomId && context.seed !== r0.roomId)) {   // retired room / local copy of another history
      connection.readOnly = true;
      if (!context.replaced) { context.replaced = true; kick(connection); }
      return;
    }
    // Announce the identity (and lock) BEFORE any document state is sent on this connection: the first message (the client's sync
    // step 1) is answered with state only after this hook, and messages on a socket stay in order.
    if (!context.announced) { context.announced = true; reply(connection, { room: r0.roomId, locked: r0.locked }); }
    // Document changes are accepted only from a connection that is allowed to write (scope, schema, lock, live permission) AND whose
    // client has declared it is editing this exact identity ({editing, room}); before that, every change (e.g. the editor's own
    // normalization of content it cannot represent) is refused by Hocuspocus's read-only path. Recomputed for every message.
    const deny = context.authReadOnly || context.staleSchema || context.revoked || !!r0.locked;
    connection.readOnly = deny || !context.editing;
    const payload = syncPayload(update);
    // a WRITABLE connection's document change during a restore: close it (resent after the restore); read-only sync replies follow the
    // normal read-only path (ignored, never bounced)
    if (payload !== null && r0.restoring && !r0.replaced && !connection.readOnly) { connection.readOnly = true; restoreBounce(connection); return; }
    // Edit permission is checked for EVERY document-changing message (as SciNote checks per request): a revoked editor's next
    // change is never applied. Checks are coalesced per connection; Rails unreachable -> fail closed (the connection is closed,
    // the client keeps its change as a draft and resends after re-authenticating).
    if (payload !== null && !connection.readOnly) {
      if (!context.authz) context.authz = rails('/obt/internal/authz', { user_id: context.userId, my_module_id: context.taskId }).finally(() => { context.authz = null; });
      let a; try { a = await context.authz; } catch { a = null; }
      if (!a || a.status !== 200) throw new Error('permission check failed');
      if (!a.json?.can_edit) { context.revoked = true; connection.readOnly = true; return; }   // refused by the read-only path, from now on
    }
    // non-document messages: 1 MB; document-changing sync messages may be as large as the room ceiling (an accumulated offline
    // draft arrives as ONE sync reply on reconnect); the document ceiling check below still governs growth
    if (update.length > (payload === null ? MAX_MESSAGE_BYTES : HARD_DOC_BYTES)) throw new Error('message too large');
    if (payload === null) return;
    const r = room(documentName);
    sizeGate(r, payload, update);
    // re-checked AFTER the awaits above: a restore that started meanwhile refuses this change; otherwise it is counted until applied
    // (afterHandleMessage), so a restore never starts while an admitted change is still on its way into the document
    if (connection.readOnly) return;
    if (r.restoring && !r.replaced) { connection.readOnly = true; restoreBounce(connection); return; }
    r.admitting += 1; connection.obtAdmitted = (connection.obtAdmitted || 0) + 1;   // released by THIS message's afterHandleMessage
  },

  async afterHandleMessage({ update, documentName, connection }) {   // charge only document-changing messages that were actually handled
    const r = room(documentName);
    if (connection?.obtAdmitted > 0) { connection.obtAdmitted -= 1; r.admitting = Math.max(0, r.admitting - 1); }
    if (docChanging(update)) r.pending += update.length;
  },

  async onDisconnect({ documentName, socketId }) {        // a disconnected client keeps no flush slot
    rooms.get(documentName)?.waiters.delete(socketId);
  },

  // Runs only when the document really changed. Loads and conflict merges have no connection: they keep the last person.
  async onChange({ documentName, connection, context }) {
    if (connection && context?.userId) {
      const r = room(documentName);
      r.editor = context.userId;
      r.editors.add(context.userId);
    }
  },

  async onStoreDocument({ documentName }) {              // debounced autosave -> the same path as flushes; a change re-arms a too-large note
    const r = room(documentName);
    if (r.replaced) return;                             // a retired room never saves
    debug('autosave', documentName);
    if (refusedStill(r)) return;                        // a late autosave of the state that was just refused
    r.refused = null; r.dirty = true; schedule(documentName);
  },

  async beforeUnloadDocument({ documentName }) {         // never drop a room with unsaved state
    const r = rooms.get(documentName);
    if (r && !r.replaced && (r.dirty || r.inflight || r.waiters.size || r.restoring)) {
      debug('unload vetoed', documentName);
      throw new Error('room has unsaved changes or a restore running');
    }
    // (the room's state is dropped in afterUnloadDocument: Hocuspocus re-checks after this hook and may keep the document when a client
    //  attached meanwhile; dropping it here left that document without its room state - no room id, so nobody could edit or restore)
  },

  // Only once Hocuspocus has really unloaded it, and only if the room still belongs to that unloaded document (a fresh load of the same
  // note may already have its own room state). Never throws.
  async afterUnloadDocument({ instance, documentName }) {
    const r = rooms.get(documentName);
    if (r && instance.documents.get(documentName) !== r.doc) rooms.delete(documentName);
  },

  // NOTE: Hocuspocus 4 passes no `context` to this hook (it is on the connection), and an exception thrown here would crash the whole
  // process (every room): the handler never throws.
  async onStateless({ payload, connection, documentName, document }) {
    try { handleStateless(payload, connection, documentName, document); } catch (e) { log('stateless handler error', documentName, e.message); }
  }
});

// independent retry path for mention notifications: Rails re-enqueues delivery of stale pending intents (never blocks anything here)
setInterval(() => { rails('/obt/internal/notifications/sweep', {}).catch((e) => log('notification sweep failed', e.message)); }, 120_000).unref();

await server.listen();
log(`obt-sync listening on ${HOST}:${PORT}`);
