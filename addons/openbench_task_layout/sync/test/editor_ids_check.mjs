// SPDX-License-Identifier: MPL-2.0
// The sync server names everyone who edited since the previous successful save (`editor_ids`; SciNote records their activity):
// kept across a failed save and a 409 retry, cleared by a success, an edit made while a save is in flight goes with the next one.
// A fake Rails and a PRIVATE child sync server on 127.0.0.1 (random secrets and ports). Synthetic content only.
// Run (from the add-on directory):
//   apptainer exec --cleanenv --bind sync:/sync --bind vendor/build-tiptap:/tiptap --pwd /sync <.trial/node22.sif> node test/editor_ids_check.mjs
import http from 'node:http';
import net from 'node:net';
import crypto from 'node:crypto';
import { spawn, execFileSync } from 'node:child_process';
import * as Y from '/tiptap/node_modules/yjs/dist/yjs.mjs';
import { HocuspocusProvider } from '/tiptap/node_modules/@hocuspocus/provider/dist/hocuspocus-provider.esm.js';

const SERVER = process.env.SYNC_SERVER || '/sync/server.mjs';
const FP = execFileSync(process.execPath, ['-e', "import('/sync/convert.bundle.mjs').then((m) => process.stdout.write(m.SCHEMA_FP))"]).toString().trim();
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let pass = 0, fail = 0;
const ok = (name, cond, detail = '') => { if (cond) pass++; else fail++; console.log(`${cond ? 'ok  ' : 'FAIL'} ${name}${cond ? '' : ` ${detail}`}`); };
async function waitFor(fn, ms = 15_000) { const end = performance.now() + ms; for (;;) { const v = fn(); if (v) return v; if (performance.now() > end) return null; await sleep(25); } }
const freePort = () => new Promise((res) => { const s = net.createServer(); s.listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => res(port)); }); });

const stores = [];            // { ids, status }
let next = [];                // scripted answers for the coming stores: 'fail' | 'conflict' | 'slow'
let doc = null;
const fake = http.createServer((req, res) => {
  const chunks = []; req.on('data', (c) => chunks.push(c));
  req.on('end', async () => {
    const body = chunks.length ? JSON.parse(Buffer.concat(chunks).toString()) : null;
    const send = (status, payload) => { res.writeHead(status, { 'content-type': 'application/json' }); res.end(JSON.stringify(payload ?? {})); };
    if (req.url === '/obt/internal/authz') return send(200, { can_read: true, can_edit: true });
    if (req.method === 'GET') return send(200, { generation: 0, seed_html: '', approved_room_ids: [], toast_markdown: false });
    if (!req.url.startsWith('/obt/internal/docs/')) return send(200, {});
    const how = next.shift();
    const entry = { ids: body.editor_ids, last: body.last_editor_id, how };
    stores.push(entry);
    if (how === 'fail') return send(500, {});
    if (how === 'conflict') return send(409, { error: 'conflict', generation: doc.gen, ydoc: doc.ydoc, room_id: body.room_id, schema_fp: FP });
    if (how === 'slow') await sleep(1500);
    doc = { gen: (doc?.gen || 0) + 1, ydoc: body.ydoc };
    entry.done = true;
    return send(200, { generation: doc.gen, load_token: 'f'.repeat(32) });
  });
});
await new Promise((r) => fake.listen(0, '127.0.0.1', r));

const port = await freePort();
const ticketSecret = crypto.randomBytes(32).toString('hex');
const lines = [];
const server = spawn(process.execPath, [SERVER], {
  env: { PATH: process.env.PATH, HOST: '127.0.0.1', PORT: String(port), OBT_TICKET_SECRET: ticketSecret,
         OBT_INTERNAL_SECRET: crypto.randomBytes(32).toString('hex'), RAILS_URL: `http://127.0.0.1:${fake.address().port}` },
  stdio: ['ignore', 'pipe', 'pipe'] });
server.stdout.on('data', (d) => lines.push(String(d))); server.stderr.on('data', (d) => lines.push(String(d)));

function ticket(user) {
  const body = Buffer.from(JSON.stringify({ t: 1, u: user, e: 1, x: Math.floor(Date.now() / 1000) + 600 })).toString('base64url');
  return `${body}.${crypto.createHmac('sha256', ticketSecret).update(body).digest('hex')}`;
}
async function client(user) {
  const d = new Y.Doc(); let declared = false;
  const provider = new HocuspocusProvider({
    url: `ws://127.0.0.1:${port}`, name: 'note:1', document: d, token: `${ticket(user)}|${FP}|`,
    onStateless: ({ payload }) => {
      const m = JSON.parse(payload);
      if (m.room && !declared) { declared = true; provider.sendStateless(JSON.stringify({ editing: true, room: m.room })); }
    }
  });
  if (!await waitFor(() => provider.isSynced && declared)) throw new Error('client did not sync');
  const write = (text) => d.transact(() => {
    const p = new Y.XmlElement('paragraph'); const t = new Y.XmlText(); p.insert(0, [t]); t.insert(0, text); d.getXmlFragment('default').push([p]);
  });
  return { provider, write };
}
const sorted = (ids) => [...(ids || [])].sort((a, b) => a - b).join(',');
const successAfter = (from) => waitFor(() => stores.slice(from).find((s) => s.done));

try {
  if (!await waitFor(() => lines.join('').includes('obt-sync listening'))) throw new Error(`no server: ${lines.join('')}`);
  const a = await client(11), b = await client(22);

  next = ['fail'];
  a.write('from a'); b.write('from b');
  let first = await successAfter(0);
  ok('a failed save keeps the editors for the retry', stores[0].how === 'fail' && sorted(first?.ids) === '11,22', JSON.stringify(stores));
  await sleep(1500);

  let from = stores.length;
  b.write('b again');
  first = await successAfter(from);
  ok('a success clears them: only the next editor', sorted(first?.ids) === '22', JSON.stringify(stores.slice(from)));
  await sleep(1500);

  from = stores.length; next = ['slow'];
  a.write('slow one');
  await waitFor(() => stores.length > from);
  a.write('typed while the save was in flight');
  await waitFor(() => stores.slice(from).filter((s) => s.done).length >= 2);
  const both = stores.slice(from).filter((s) => s.done);
  ok('an edit during a save goes with the next save', both.length >= 2 && sorted(both[0].ids) === '11' && sorted(both[1].ids) === '11', JSON.stringify(both));
  await sleep(1500);

  from = stores.length; next = ['conflict'];
  a.write('a conflicts'); b.write('b conflicts');
  first = await successAfter(from);
  ok('kept across a 409 merge and retry', stores[from].how === 'conflict' && sorted(first?.ids) === '11,22', JSON.stringify(stores.slice(from)));
  a.provider.destroy(); b.provider.destroy();
} catch (e) {
  ok('no exception', false, e.stack);
} finally {
  server.kill(); fake.close();
  console.log(`\n${pass} passed, ${fail} failed`);
  process.exit(fail ? 1 : 0);
}
