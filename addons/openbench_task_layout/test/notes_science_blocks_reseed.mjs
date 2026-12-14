// SPDX-License-Identifier: MPL-2.0
// Science blocks, real path step 2 (plan-v35..v38): the description STORED by Rails (core sanitizer applied) and the core copy's
// description reseed losslessly into the SAME ProseMirror document as the room's stored Yjs state (every block, every attribute, the
// network's saved views; timer ids included, as a duplicate keeps the document as is), and the stored description equals the state's own
// mirror. Input: the directory written by notes_science_blocks_realpath.rb.
// Run (sync image): apptainer exec --bind <addon>/sync:/sync --bind <addon>/test:/sync/t --bind <dir>:/rp --pwd /sync node22.sif node t/notes_science_blocks_reseed.mjs /rp
import * as Y from 'yjs';
import { readFileSync } from 'node:fs';
import { htmlToUpdate, ydocToHtml, ydocToJson, canonApi } from '../convert.bundle.mjs';
const dir = process.argv[2];
const failures = [];
const stored = readFileSync(`${dir}/description.html`, 'utf8'), copy = readFileSync(`${dir}/copy.html`, 'utf8');
const state = new Y.Doc(); Y.applyUpdate(state, readFileSync(`${dir}/state.bin`));
const canonJson = (j) => JSON.stringify(j, (k, v) => (k === 'content' && Array.isArray(v) && v.length === 0 ? undefined : v));
const docJson = (u) => { const d = new Y.Doc(); Y.applyUpdate(d, u); return canonJson(ydocToJson(d)); };
const want = canonJson(ydocToJson(state));
for (const [name, html] of [['stored description', stored], ['copy', copy]]) {
  const r = htmlToUpdate(html);
  if (r.report.lossy) failures.push(`${name} reseeds lossy: ${JSON.stringify(r.report)}`);
  if (docJson(r.update) !== want) failures.push(`${name}: reseeded document differs from the stored Yjs state`);
}
if (canonApi.canonDiff(canonApi.canon(stored), canonApi.canon(ydocToHtml(state)))) failures.push('stored description differs (canonically) from the state mirror');
const types = (JSON.parse(want).content || []).map((n) => n.type).filter((t) => t.startsWith('obt'));
for (const t of ['obtStructure', 'obtTimer', 'obtAlignment', 'obtNetwork']) if (!types.includes(t)) failures.push(`state has no ${t}`);
console.log(failures.length ? `FAIL\n${failures.join('\n')}` : `ok science reseed: lossless, same document (${types.join(' ')})`);
process.exit(failures.length ? 1 : 0);
