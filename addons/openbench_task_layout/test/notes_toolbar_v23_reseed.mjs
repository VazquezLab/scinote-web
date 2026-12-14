// SPDX-License-Identifier: MPL-2.0
// Real-path step 3 (plan-v34 / v22 1.10 a, b): the description STORED by Rails (core sanitizer applied) reseeds losslessly into the
// SAME ProseMirror document as the room's stored Yjs state, and the copy's description does too; the mirror of the stored state equals
// the stored description (fixed point). Input: the directory written by notes_toolbar_v23_realpath.rb.
// Run (sync image): apptainer exec --bind <addon>/sync:/sync --bind <addon>/test:/sync/t --bind <dir>:/rp --pwd /sync node22.sif node t/notes_toolbar_v23_reseed.mjs /rp
import * as Y from 'yjs';
import { readFileSync } from 'node:fs';
import { htmlToUpdate, ydocToHtml, ydocToJson, canonApi } from '../convert.bundle.mjs';
const dir = process.argv[2];
const failures = [];
const stored = readFileSync(`${dir}/description.html`, 'utf8'), copy = readFileSync(`${dir}/copy.html`, 'utf8');
const state = new Y.Doc(); Y.applyUpdate(state, readFileSync(`${dir}/state.bin`));
// (representation only: y-prosemirror writes an empty node's content as [], a parsed one omits it)
const canonJson = (j) => JSON.stringify(j, (k, v) => (k === 'content' && Array.isArray(v) && v.length === 0 ? undefined : v));
const docJson = (u) => { const d = new Y.Doc(); Y.applyUpdate(d, u); return canonJson(ydocToJson(d)); };
const r = htmlToUpdate(stored);
if (r.report.lossy) failures.push(`stored description reseeds lossy: ${JSON.stringify(r.report)}`);
const rc = htmlToUpdate(copy);
if (rc.report.lossy) failures.push(`copy reseeds lossy: ${JSON.stringify(rc.report)}`);
// same DOCUMENT (ProseMirror JSON: every node, mark, attribute, checked state, kind), and the stored mirror is the state's own mirror
if (docJson(r.update) !== canonJson(ydocToJson(state))) failures.push('reseeded document (JSON) differs from the stored Yjs state');
// a copy re-points its image tokens at its own attachments: map them back (in order) before comparing
const tokens = (j) => (JSON.stringify(j).match(/"token":"[0-9a-zA-Z]+"/g) || []);
const origTokens = tokens(ydocToJson(state)), copyJson = (() => { const d = new Y.Doc(); Y.applyUpdate(d, rc.update); return ydocToJson(d); })();
const copyTokens = tokens(copyJson);
if (origTokens.length !== copyTokens.length || !origTokens.length) failures.push(`image tokens: original ${origTokens}, copy ${copyTokens}`);
if (origTokens.length && origTokens.join() === copyTokens.join()) failures.push('copy did not re-point its image token');
let mapped = JSON.stringify(copyJson); copyTokens.forEach((t, i) => { mapped = mapped.replace(t, origTokens[i]); });
if (canonJson(JSON.parse(mapped)) !== canonJson(ydocToJson(state))) failures.push('copy reseeds to a different document (JSON, tokens mapped)');
if (canonApi.canonDiff(canonApi.canon(stored), canonApi.canon(ydocToHtml(state)))) failures.push(`stored description differs (canonically) from the stored state's mirror: ${JSON.stringify(canonApi.canonDiff(canonApi.canon(stored), canonApi.canon(ydocToHtml(state))))}`);
const kinds = JSON.stringify(r.json).match(/"kind":"(critical|pause)"/g) || [];
if (kinds.length !== 2) failures.push(`callout kinds after reseed: ${kinds}`);
console.log(failures.length ? `FAIL\n${failures.join('\n')}` : `ok reseed: lossless, same document, kinds ${kinds.join(' ')}`);
process.exit(failures.length ? 1 : 0);
