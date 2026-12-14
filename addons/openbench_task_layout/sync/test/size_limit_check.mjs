// SPDX-License-Identifier: MPL-2.0
// Notes size limit (bugs-codex/notes-store-envelope-reaches-cap-before-document-limit.md): the effective limit is the rendered HTML
// (1,000,000 characters = core's task-description limit), checked before any store request; the Yjs-state and request caps are
// backstops; a refused, UNCHANGED note is never re-attempted (re-offered flushes are answered from the refusal), any change - an own
// trim or a collaborator's - is saved, and non-repeatable size failures retry with backoff.
// Deterministic: a fake Rails (Node http) and PRIVATE child sync servers on 127.0.0.1 (random secrets and ports; the shared sync server
// is not touched); clients are the real @hocuspocus/provider from vendor/build-tiptap. Synthetic content only.
// Run (from the add-on directory):
//   apptainer exec --bind sync:/sync --bind vendor/build-tiptap:/tiptap --pwd /sync <.trial/node22.sif> node test/size_limit_check.mjs
// Options (env): ONLY=a,d (run a subset), SYNC_SERVER=<path> (run against another copy of server.mjs, e.g. a mutation check).
import http from 'node:http';
import net from 'node:net';
import crypto from 'node:crypto';
import { spawn, execFileSync } from 'node:child_process';
import * as Y from '/tiptap/node_modules/yjs/dist/yjs.mjs';
import { HocuspocusProvider } from '/tiptap/node_modules/@hocuspocus/provider/dist/hocuspocus-provider.esm.js';

const SERVER = process.env.SYNC_SERVER || '/sync/server.mjs';
const ONLY = (process.env.ONLY || '').split(',').filter(Boolean);
const FP = execFileSync(process.execPath, ['-e', "import('/sync/convert.bundle.mjs').then((m) => process.stdout.write(m.SCHEMA_FP))"]).toString().trim();
const MSG_B = "this note is too large to save (the stored note would exceed the server's size limit); remove content";
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
// elapsed time and deadlines: monotonic clock (the wall clock can be stepped, e.g. by WSL2 time sync: ~2.9 s every ~35 s observed)
const now = () => performance.now();
const b64 = (u8) => Buffer.from(u8).toString('base64');
const cps = (s) => { let n = 0; for (const _ of s) n++; return n; };
let pass = 0; const failures = [];
const ok = (name, cond, detail = '') => { if (cond) pass++; else failures.push(`${name} ${detail}`); console.log(`${cond ? 'ok  ' : 'FAIL'} ${name}${cond ? '' : ` ${detail}`}`); };
async function waitFor(fn, ms = 10_000, step = 25) { const end = now() + ms; for (;;) { const v = await fn(); if (v) return v; if (now() > end) return null; await sleep(step); } }
const freePort = () => new Promise((res) => { const s = net.createServer(); s.listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => res(port)); }); });

// ---- fake Rails ------------------------------------------------------------------------------------------------------------------
const rails = { reqs: [], docs: new Map(), seeds: new Map(), handlers: new Map() };   // handlers: task id -> async (body) => [status, json|text]
const storesOf = (task) => rails.reqs.filter((q) => q.method === 'POST' && q.path === `/obt/internal/docs/${task}`);
const loadsOf = (task) => rails.reqs.filter((q) => q.method === 'GET' && q.path.startsWith(`/obt/internal/docs/${task}?load=1`));
async function defaultStore(task, body) {
  const n = cps(body.html);
  if (n > 1_000_000) return [413, { error: 'too_large', chars: n, limit: 1_000_000 }];   // as InternalController#store (sanitizing aside)
  const doc = rails.docs.get(task);
  const gen = (doc?.gen || 0) + 1;
  rails.docs.set(task, { gen, ydoc: body.ydoc, room_id: body.room_id, seed_digest: doc?.seed_digest || body.seed_digest, html: body.html });
  return [200, { generation: gen, load_token: 'f'.repeat(32) }];
}
const fake = http.createServer((req, res) => {
  const chunks = []; req.on('data', (c) => chunks.push(c));
  req.on('end', async () => {
    const text = Buffer.concat(chunks).toString(); let body = null; try { body = text ? JSON.parse(text) : null; } catch { /* */ }
    const q = { method: req.method, path: req.url, body, t: now() }; rails.reqs.push(q);
    const send = (status, payload) => {
      if (typeof payload === 'string') { res.writeHead(status, { 'content-type': 'text/plain' }); res.end(payload); return; }
      const s = JSON.stringify(payload ?? {}); res.writeHead(status, { 'content-type': 'application/json' }); res.end(s);
    };
    const m = /^\/obt\/internal\/docs\/(\d+)(\?load=1)?$/.exec(req.url);
    if (req.url === '/obt/internal/authz') return send(200, { can_read: true, can_edit: true });
    if (m && req.method === 'GET') {
      const task = Number(m[1]); const doc = rails.docs.get(task);
      if (doc) return send(200, { generation: doc.gen, ydoc: doc.ydoc, seed_digest: doc.seed_digest, room_id: doc.room_id, schema_fp: FP, load_token: 'f'.repeat(32) });
      return send(200, { generation: 0, seed_html: rails.seeds.get(task) || '', approved_room_ids: [], toast_markdown: false });
    }
    if (m && req.method === 'POST') {
      const task = Number(m[1]); const h = rails.handlers.get(task);
      const [status, payload] = h ? await h(body, q) : await defaultStore(task, body);
      q.status = status; q.done = now();
      return send(status, payload);
    }
    return send(200, {});
  });
});
await new Promise((r) => fake.listen(0, '127.0.0.1', r));
const RAILS_URL = `http://127.0.0.1:${fake.address().port}`;

// ---- private sync servers ---------------------------------------------------------------------------------------------------------
const children = [];
async function startSync(extraEnv = {}) {
  const port = await freePort();
  const s = { port, ticketSecret: crypto.randomBytes(32).toString('hex'), lines: [] };
  const env = { PATH: process.env.PATH, OBT_TICKET_SECRET: s.ticketSecret, OBT_INTERNAL_SECRET: crypto.randomBytes(32).toString('hex'), RAILS_URL,
                HOST: '127.0.0.1', PORT: String(port), OBT_SYNC_DEBUG: '1', ...extraEnv };
  s.proc = spawn(process.execPath, [SERVER], { env, stdio: ['ignore', 'pipe', 'pipe'] });
  let buf = '';
  const onData = (d) => { buf += d; let i; while ((i = buf.indexOf('\n')) >= 0) { s.lines.push(buf.slice(0, i)); buf = buf.slice(i + 1); } };
  s.proc.stdout.on('data', onData); s.proc.stderr.on('data', onData);
  children.push(s.proc);
  if (!await waitFor(() => s.lines.some((l) => l.includes('obt-sync listening')), 15_000)) throw new Error(`sync server did not start: ${s.lines.join('\n')}`);
  s.logIndex = () => s.lines.length;
  s.waitLog = (re, from = 0, ms = 10_000) => waitFor(() => { for (let i = from; i < s.lines.length; i++) if (re.test(s.lines[i])) return i + 1; return null; }, ms);
  s.count = (re, from = 0) => s.lines.slice(from).filter((l) => re.test(l)).length;
  return s;
}
function ticket(s, task) {
  const body = Buffer.from(JSON.stringify({ t: task, u: 1, e: 1, x: Math.floor(Date.now() / 1000) + 600 })).toString('base64url');
  return `${body}.${crypto.createHmac('sha256', s.ticketSecret).update(body).digest('hex')}`;
}

// ---- clients ----------------------------------------------------------------------------------------------------------------------
const clients = [];
async function client(s, task) {
  const doc = new Y.Doc(); const c = { doc, replies: [], room: null, declared: false, seq: 0 };
  c.provider = new HocuspocusProvider({
    url: `ws://127.0.0.1:${s.port}`, name: `note:${task}`, document: doc, token: `${ticket(s, task)}|${FP}|`,
    onStateless: ({ payload }) => {
      let m; try { m = JSON.parse(payload); } catch { return; }
      c.replies.push({ ...m, t: now() });
      if ('room' in m && m.room && !c.declared) { c.room = m.room; c.declared = true; c.provider.sendStateless(JSON.stringify({ editing: true, room: m.room })); }
    }
  });
  clients.push(c);
  if (!await waitFor(() => c.provider.isSynced && c.declared, 15_000)) throw new Error(`client for note:${task} did not sync`);
  c.frag = () => doc.getXmlFragment('default');
  c.text = () => c.frag().toArray().map((p) => p.toArray().map((t) => t.toString()).join('')).join('\n');
  c.clear = () => doc.transact(() => { if (c.frag().length) c.frag().delete(0, c.frag().length); });
  c.para = (text) => doc.transact(() => { const p = new Y.XmlElement('paragraph'); const t = new Y.XmlText(); p.insert(0, [t]); t.insert(0, text); c.frag().push([p]); });
  c.firstText = () => c.frag().get(0).get(0);
  c.flush = (snap = Y.snapshot(doc)) => { c.seq += 1; c.provider.sendStateless(JSON.stringify({ flush: c.seq, snap: b64(Y.encodeSnapshot(snap)) })); return c.seq; };
  c.reply = (seq, ms = 10_000) => waitFor(() => c.replies.find((m) => m.flushed === seq || m.flushError === seq), ms);
  c.close = () => { c.provider.destroy(); doc.destroy(); };
  return c;
}
const saved = async (c) => { const seq = c.flush(); const r = await c.reply(seq); return r?.flushed === seq; };

// one paragraph whose rendered HTML is exactly `n` code points: <p> + 1000 x U+1F9EA (astral) + 1000 x "&" (-> &amp;) + a... + </p>
const exactText = (n) => '\u{1F9EA}'.repeat(1000) + '&'.repeat(1000) + 'a'.repeat(n - 7 - 1000 - 5000);
const run = (id) => !ONLY.length || ONLY.includes(id);

try {
  const S = await startSync();
  // a. exact boundary on the rendered HTML (code points, astral and escaped text)
  if (run('a') || run('b') || run('f')) {
    const A = await client(S, 101);
    A.clear(); A.para(exactText(1_000_000));
    ok('a: HTML of exactly 1,000,000 code points is saved', await saved(A));
    const last = storesOf(101).at(-1);
    ok('a: Rails received exactly 1,000,000 code points of HTML', last && cps(last.body.html) === 1_000_000, last && String(cps(last.body.html)));
    const posts = storesOf(101).length, from = S.logIndex();
    A.firstText().insert(A.firstText().length, 'a');
    const seq = A.flush(); const r = await A.reply(seq);
    ok('a: one more character is refused with the HTML count', r?.flushError === seq && /too large/.test(r.message) && r.message.includes('1,000,001') && r.message.includes('limit 1,000,000') && r.message.includes('rendered HTML'), JSON.stringify(r));
    ok('a: no store request for the refused state', storesOf(101).length === posts);
    // b. unchanged oversized state: re-offers from two clients are answered from the refusal; nothing is re-attempted (past the autosave debounce)
    if (run('b') || run('f')) {
      const B = await client(S, 101);
      ok('b: second client sees the oversized note', B.text().length === A.text().length);
      const refusals = S.count(/save refused \(size limit\) note:101/, from);
      let allCached = true;
      for (let i = 0; i < 6; i++) {
        for (const c of [A, B]) { const sq = c.flush(); const rr = await c.reply(sq, 3000); if (!(rr?.flushError === sq && rr.message === r.message)) allCached = false; }
        await sleep(1000);
      }
      ok('b: every re-offer gets the same refusal at once', allCached);
      ok('b: no further save attempt or store request while unchanged', S.count(/save refused \(size limit\) note:101/, from) === refusals && refusals === 1 && storesOf(101).length === posts,
        `refusals=${S.count(/save refused \(size limit\) note:101/, from)} posts=${storesOf(101).length - posts}`);
      // f. lagging flush: a pre-trim snapshot (in the live room, not committed) after a collaborator's trim is NOT answered from the refusal
      if (run('f')) {
        const pre = Y.snapshot(A.doc), before = A.text().length;
        B.firstText().delete(B.firstText().length - 1, 1);              // trim back to 1,000,000 (B does not flush)
        await waitFor(() => A.text().length === before - 1, 5000, 2);
        const sq = A.flush(pre); const rr = await A.reply(sq);
        ok('f: lagging flush is acked by the commit of the trimmed note (not the cached refusal)', rr?.flushed === sq, JSON.stringify(rr));
        ok('f: the trimmed note was stored', cps(storesOf(101).at(-1).body.html) === 1_000_000);
      }
      B.close();
    }
    A.close();
  }

  // c. collaborator trim while A idles in the error: B's trim is saved and A's next re-offer is acked without an own edit
  if (run('c')) {
    const A = await client(S, 102), B = await client(S, 102);
    A.clear(); A.para('x'.repeat(1_000_050));
    let sq = A.flush(); let r = await A.reply(sq);
    ok('c: oversized note refused', r?.flushError === sq && /too large/.test(r.message));
    await waitFor(() => B.text().length === 1_000_050);
    B.firstText().delete(0, 100);
    ok('c: collaborator trim is saved', await saved(B));
    sq = A.flush(); r = await A.reply(sq);
    ok('c: original editor acked without an own edit', r?.flushed === sq, JSON.stringify(r));
    A.close(); B.close();
  }

  // d. race: the refusal arrives after a collaborator's trim -> stale: no error, and `finally` saves the trimmed note without any flush
  if (run('d')) {
    const A = await client(S, 103), B = await client(S, 103);
    A.clear(); A.para('y'.repeat(900_000));
    ok('d: base note saved', await saved(A));
    await waitFor(() => B.text().length === 900_000);
    let release; const held = new Promise((r) => { release = r; });
    rails.handlers.set(103, async () => { await held; rails.handlers.delete(103); return [413, { error: 'too_large', chars: 1_000_123, limit: 1_000_000 }]; });
    A.firstText().insert(0, 'z'.repeat(10));
    const posts = storesOf(103).length;
    const sq = A.flush();
    const inflightAt = await waitFor(() => storesOf(103).length === posts + 1 && S.logIndex());   // A's save is in flight (held)
    await S.waitLog(/debug autosave note:103/, inflightAt - 1, 5000);   // A's own autosave has run: what follows is B's
    const from = S.logIndex();
    await waitFor(() => B.text().length === 900_010);
    B.firstText().delete(0, 5);                                       // B never flushes
    const autosave = await S.waitLog(/debug autosave note:103/, from, 5000);
    const declined = autosave && await S.waitLog(/debug schedule declined note:103 \(save in flight\)/, autosave - 1, 5000);
    ok('d: barrier - autosave ran during the held save and was declined (no timer armed)', !!declined);
    const tRelease = now(); release();
    const next = await waitFor(() => storesOf(103).find((q, i) => i > posts && q.t >= tRelease), 3000);
    ok('d: the trimmed note is stored right after the stale refusal, with no flush or autosave', !!next && next.t - tRelease < 1000 && cps(next.body.html) === 7 + 900_005,
      next ? `after ${Math.round(next.t - tRelease)} ms, html ${cps(next.body.html)}` : 'no store');
    const rr = await A.reply(sq, 5000);
    ok('d: no error for the stale refusal; A acked by that commit', rr?.flushed === sq, JSON.stringify(rr));
    A.close(); B.close();
  }

  // e. Rails' structured 413 (sanitized HTML) on an unchanged room: Rails' numbers, cached
  if (run('e')) {
    const A = await client(S, 104);
    rails.handlers.set(104, async () => [413, { error: 'too_large', chars: 1_234_567, limit: 1_000_000 }]);
    A.clear(); A.para('small note');
    const sq = A.flush(); const r = await A.reply(sq);
    ok('e: message uses Rails\' sanitized count', r?.flushError === sq && r.message.includes('sanitized HTML has 1,234,567 characters (limit 1,000,000)'), JSON.stringify(r));
    const posts = storesOf(104).length;
    let cached = true;
    for (let i = 0; i < 3; i++) { await sleep(1000); const s2 = A.flush(); const r2 = await A.reply(s2, 3000); if (r2?.flushError !== s2 || r2.message !== r.message) cached = false; }
    ok('e: cached: re-offers answered at once, no new store request', cached && storesOf(104).length === posts, `posts=${storesOf(104).length - posts}`);
    rails.handlers.delete(104); A.close();
    // a 413 with counts but another error code is NOT Rails' HTML refusal: generic message, not cached (retried with backoff)
    const A3 = await client(S, 107);
    rails.handlers.set(107, async () => [413, { error: 'something_else', chars: 5, limit: 1 }]);
    A3.clear(); A3.para('another note');
    const s3 = A3.flush(); const r3 = await A3.reply(s3);
    ok('e: 413 with another error code -> generic message', r3?.flushError === s3 && r3.message === MSG_B, JSON.stringify(r3));
    ok('e: ... and retried (not cached)', !!await waitFor(() => storesOf(107).length >= 2, 4000));
    rails.handlers.delete(107); A3.close();
  }

  // g. bare 413 (no counts): message B, not cached, retried with backoff 1/2/4/8 s; re-offers every ~1 s neither hasten nor postpone it
  if (run('g')) {
    const A = await client(S, 105);
    rails.handlers.set(105, async () => [413, 'payload too large']);
    A.clear(); A.para('note refused by the route limit');
    const sq = A.flush(); const r = await A.reply(sq);
    ok('g: bare 413 -> generic size message', r?.flushError === sq && r.message === MSG_B, JSON.stringify(r));
    const stop = now() + 17_000;
    while (now() < stop && storesOf(105).length < 5) { A.flush(); await sleep(1000); }
    const ps = storesOf(105);
    const gaps = ps.slice(1).map((q, i) => q.t - ps[i].done);
    const want = [1000, 2000, 4000, 8000];
    ok('g: retries follow the backoff despite re-offers', ps.length >= 5 && gaps.slice(0, 4).every((g, i) => g >= want[i] - 5 && g <= want[i] + 1000), `gaps=${gaps.map(Math.round).join(',')}`);
    rails.handlers.delete(105); A.close();
  }

  // i. disconnect after a cached refusal: the unsaved room is kept (unload vetoed), no reload from Rails on reconnect
  if (run('i')) {
    const A = await client(S, 106);
    A.clear(); A.para('w'.repeat(1_000_100));
    const sq = A.flush(); const r = await A.reply(sq);
    ok('i: refused', r?.flushError === sq);
    const loads = loadsOf(106).length, from = S.logIndex();
    A.close();
    ok('i: unload vetoed after the last client left', !!await S.waitLog(/debug unload vetoed note:106/, from, 10_000));
    const C = await client(S, 106);
    ok('i: reconnect: no reload from Rails, oversized content kept', loadsOf(106).length === loads && C.text().length === 1_000_100, `loads=${loadsOf(106).length - loads} len=${C.text().length}`);
    const s2 = C.flush(); const r2 = await C.reply(s2);
    ok('i: reconnected client gets the cached message', r2?.flushError === s2 && r2.message === r.message);
    C.close();
  }

  // h/j. backstops with lowered test caps (separate private servers)
  if (run('h') || run('j')) {
    const T = await startSync({ OBT_MAX_DOC_BYTES: '65536' });      // HARD ceiling 81,920
    if (run('h')) {
      const A = await client(T, 201);
      A.clear(); A.para('v'.repeat(70_000));
      const sq = A.flush(); const r = await A.reply(sq);
      ok('h: Yjs state over its cap -> generic size message, no store request', r?.flushError === sq && r.message === MSG_B && storesOf(201).length === 0, JSON.stringify(r));
      A.close();
    }
    if (run('j')) {
      const A = await client(T, 202);
      A.clear(); A.para('base');
      ok('j: base saved', await saved(A));
      const stored = rails.docs.get(202);
      const remote = new Y.Doc(); Y.applyUpdate(remote, Buffer.from(stored.ydoc, 'base64'));
      remote.transact(() => { const p = new Y.XmlElement('paragraph'); const t = new Y.XmlText(); p.insert(0, [t]); t.insert(0, 'R'.repeat(45_000)); remote.getXmlFragment('default').push([p]); });
      const remoteState = b64(Y.encodeStateAsUpdate(remote));
      rails.handlers.set(202, async () => [409, { error: 'conflict', generation: stored.gen, ydoc: remoteState, seed_digest: stored.seed_digest, room_id: stored.room_id, schema_fp: FP }]);
      const posts = storesOf(202).length;
      A.para('a'.repeat(45_000));
      const sq = A.flush(); const r = await A.reply(sq);
      ok('j: union over the memory ceiling -> generic size message', r?.flushError === sq && r.message === MSG_B, JSON.stringify(r));
      const retried = await waitFor(() => storesOf(202).length >= posts + 2, 5000);
      const ps = storesOf(202).slice(posts);
      ok('j: not cached: retried after the backoff', !!retried && ps[1].t - ps[0].done >= 995, ps.length > 1 ? `gap=${Math.round(ps[1].t - ps[0].done)}` : 'no retry');
      ok('j: the rejected remote state never reached the live room', !A.text().includes('R'));
      rails.handlers.delete(202); A.close();
    }
  }
  // k. science blocks (plan-v38 §10): A inserts one ~400 KB alignment, B (offline) inserts two; the merge exceeds the 1,000,000-character
  //    HTML cap and is refused (no store request); deleting one block saves again. Then a lowered room cap is crossed by one block.
  if (run('k')) {
    const residues = 'ACDEFGHIKLMNPQRSTVWY'.repeat(500);                       // 10,000 synthetic residues
    const fasta = (tag) => Array.from({ length: 40 }, (_, i) => `>${tag}${i}\n${residues}`).join('\n');   // ~400 KB, valid (40 x 10,000)
    const block = (doc, tag) => doc.transact(() => { const el = new Y.XmlElement('obtAlignment'); el.setAttribute('fasta', fasta(tag)); doc.getXmlFragment('default').push([el]); });
    const A = await client(S, 108), B = await client(S, 108);
    A.clear(); A.para('science blocks over the cap');
    ok('k: base saved', await saved(A));
    const offline = new Y.Doc(); Y.applyUpdate(offline, Y.encodeStateAsUpdate(B.doc));   // B's state when it went offline
    block(offline, 'b'); block(offline, 'c');
    block(A.doc, 'a');
    ok('k: A alone (one block) is saved', await saved(A));
    const posts = storesOf(108).length;
    Y.applyUpdate(B.doc, Y.encodeStateAsUpdate(offline));                    // B comes back: its two blocks merge with A's
    ok('k: merged room holds three alignment blocks', !!await waitFor(() => A.frag().toArray().filter((n) => n.nodeName === 'obtAlignment').length === 3, 10_000));
    const sq = A.flush(); const r = await A.reply(sq);
    ok('k: merged note refused with the rendered-HTML count', r?.flushError === sq && /too large/.test(r.message) && r.message.includes('limit 1,000,000') && r.message.includes('rendered HTML'), JSON.stringify(r).slice(0, 300));
    ok('k: no store request for the merged state', storesOf(108).length === posts);
    A.doc.transact(() => { const f = A.frag(); for (let i = f.length - 1; i >= 0; i--) if (f.get(i).nodeName === 'obtAlignment') { f.delete(i, 1); break; } });
    ok('k: after deleting one block the note is saved again', await saved(A));
    const last = storesOf(108).at(-1);
    ok('k: stored HTML carries two block mirrors', last && (last.body.html.match(/class="obt-block obt-block--alignment"/g) || []).length === 2);
    A.close(); B.close(); offline.destroy();
    const T2 = await startSync({ OBT_MAX_DOC_BYTES: '380000' });      // HARD ceiling 475,000: the block lands between save cap and ceiling
    const C = await client(T2, 203);
    C.clear(); C.para('small'); ok('k: lowered-cap room: base saved', await saved(C));
    block(C.doc, 'd');                                                          // ~400 KB Yjs state: over the save cap, under the memory ceiling
    const s2 = C.flush(); const r2 = await C.reply(s2);
    ok('k: one block over the lowered room cap -> generic size message, no store request', r2?.flushError === s2 && r2.message === MSG_B && storesOf(203).length === 1, JSON.stringify(r2).slice(0, 300));
    C.close();
  }
  if (run('h')) {
    const E = await startSync({ OBT_MAX_STORE_BODY: '90000' });
    rails.seeds.set(301, `<p>${'b'.repeat(30_000)}</p>`);           // first save carries seed_html: ~40 KB base64 state + ~30 KB HTML + ~30 KB seed
    const A = await client(E, 301);
    A.firstText().insert(0, 'edit ');
    const sq = A.flush(); const r = await A.reply(sq);
    ok('h: first save over the request cap only because of seed_html -> generic message, no store request', r?.flushError === sq && r.message === MSG_B && storesOf(301).length === 0, JSON.stringify(r));
    const A2 = await client(E, 302);                                 // same size without a seed: fits
    A2.clear(); A2.para(`edit ${'b'.repeat(30_000)}`);
    ok('h: the same note without seed_html fits the request cap', await saved(A2));
    A.close(); A2.close();
  }
} catch (e) {
  failures.push(`harness error: ${e.stack || e}`); console.log(e);
} finally {
  for (const c of clients) { try { c.provider.destroy(); } catch { /* */ } }
  for (const p of children) p.kill('SIGTERM');
  fake.close();
}
console.log(`\n${pass} passed, ${failures.length} failed`);
if (failures.length) console.log(failures.map((f) => ` - ${f}`).join('\n'));
process.exit(failures.length ? 1 : 0);
