// SPDX-License-Identifier: MPL-2.0
// RAILS_FORWARDED_PROTO is accepted only with RAILS_URL === http://127.0.0.1:<RAILS_WEB_PORT> (server.mjs boot check).
// Run: apptainer exec --cleanenv --bind <addon>/sync:/sync --pwd /sync node22.sif node test/forwarded_proto_check.mjs
// Starts server.mjs with synthetic secrets on an ephemeral loopback port; a refused config exits 1 with the message,
// an accepted one is still running after the boot check (it is then killed).
import { spawn } from 'node:child_process';
import crypto from 'node:crypto';

const MSG = 'RAILS_FORWARDED_PROTO must be';
const base = { PATH: process.env.PATH, HOST: '127.0.0.1', PORT: '0',
  OBT_TICKET_SECRET: crypto.randomBytes(32).toString('hex'), OBT_INTERNAL_SECRET: crypto.randomBytes(32).toString('hex') };
const run = (env) => new Promise((resolve) => {
  const p = spawn(process.execPath, ['server.mjs'], { env: { ...base, ...env }, stdio: ['ignore', 'pipe', 'pipe'] });
  let out = '';
  p.stdout.on('data', (d) => { out += d; }); p.stderr.on('data', (d) => { out += d; });
  p.on('error', (e) => { out += `spawn error: ${e.message}`; });
  // deadline: a refused config exits within it; an accepted one is still running (killed here)
  const t = setTimeout(() => p.kill('SIGKILL'), 4000);
  // 'close': all output read; running = it was still alive when our SIGKILL ended it (not a natural exit near the deadline)
  p.on('close', (code, signal) => { clearTimeout(t); resolve({ running: signal === 'SIGKILL', code, out }); });
});
let pass = 0, fail = 0;
const expect = async (name, env, accepted) => {
  const r = await run(env);
  const ok = accepted ? (r.running && !r.out.includes(MSG) && r.out.includes('obt-sync listening')) : (!r.running && r.code === 1 && r.out.includes(MSG));
  if (ok) pass++; else fail++;
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${ok ? '' : `  (${JSON.stringify(r).slice(0, 300)})`}`);
};
await expect('no forwarded proto: any RAILS_URL accepted', { RAILS_URL: 'http://web.example.org:3000' }, true);
await expect('exact loopback URL + port: accepted', { RAILS_URL: 'http://127.0.0.1:3300', RAILS_WEB_PORT: '3300', RAILS_FORWARDED_PROTO: 'https' }, true);
await expect('port mismatch: refused', { RAILS_URL: 'http://127.0.0.1:3000', RAILS_WEB_PORT: '3300', RAILS_FORWARDED_PROTO: 'https' }, false);
await expect('RAILS_WEB_PORT missing: refused', { RAILS_URL: 'http://127.0.0.1:3300', RAILS_FORWARDED_PROTO: 'https' }, false);
await expect('non-loopback host: refused', { RAILS_URL: 'http://web:3300', RAILS_WEB_PORT: '3300', RAILS_FORWARDED_PROTO: 'https' }, false);
await expect('trailing slash: refused', { RAILS_URL: 'http://127.0.0.1:3300/', RAILS_WEB_PORT: '3300', RAILS_FORWARDED_PROTO: 'https' }, false);
await expect('https backend: refused', { RAILS_URL: 'https://127.0.0.1:3300', RAILS_WEB_PORT: '3300', RAILS_FORWARDED_PROTO: 'https' }, false);
await expect('proto http: refused', { RAILS_URL: 'http://127.0.0.1:3300', RAILS_WEB_PORT: '3300', RAILS_FORWARDED_PROTO: 'http' }, false);
await expect('port with leading zero: refused', { RAILS_URL: 'http://127.0.0.1:03300', RAILS_WEB_PORT: '03300', RAILS_FORWARDED_PROTO: 'https' }, false);
await expect('port 70000: refused', { RAILS_URL: 'http://127.0.0.1:70000', RAILS_WEB_PORT: '70000', RAILS_FORWARDED_PROTO: 'https' }, false);
console.log(`SUMMARY: ${pass}/${pass + fail} passed`);
process.exit(fail ? 1 : 0);
