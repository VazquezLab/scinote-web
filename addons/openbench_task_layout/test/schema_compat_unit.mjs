// SPDX-License-Identifier: MPL-2.0
// Every Notes schema step is ADDITIONS only: removing the node types a step added (and those of all later steps) from the current
// extensions and fingerprinting as the previous version gives exactly that version's recorded fingerprint, and every older part is
// present unchanged. That is the condition for listing the older fingerprints in COMPATIBLE_SCHEMA_FPS (convert.js): stored notes of
// an older schema are edited safely. One row per step; a new schema version adds a row (replaces schema_v3/v4_additions_check.mjs).
// Run: node test/schema_compat_unit.mjs   (from addons/openbench_task_layout, after `npm ci` in vendor/build-tiptap)
import { schemaExtensions, schemaParts, fingerprintOf, schemaFingerprint, SCHEMA_VERSION } from '../vendor/build-tiptap/schema.js';
import { COMPATIBLE_SCHEMA_FPS } from '../vendor/build-tiptap/convert.js';

const STEPS = [
  { version: 3, parentFp: '6cf854d19eb6d40b', added: ['details', 'detailsSummary', 'detailsContent'], pattern: /^n:details(Summary|Content)?\[/ },          // callouts
  { version: 4, parentFp: 'e5d612e09b9091c2', added: ['obtStructure', 'obtTimer', 'obtAlignment', 'obtNetwork', 'obtNetworkView'],
    pattern: /^n:obt(Structure|Timer|Alignment|Network|NetworkView)\[/ },                                                                                 // science blocks
  { version: 5, parentFp: 'd2fd55d5fba50a83', added: [], attribute: ['tableHeader', 'obtFormula'] },                                                       // column formulas
];
const failures = [];
const all = schemaExtensions();
for (const step of STEPS) {
  const later = STEPS.filter((s) => s.version > step.version).flatMap((s) => s.added);
  // an ATTRIBUTE addition of a later step is taken out of the fingerprint parts of this one
  const addedLater = STEPS.filter((s) => s.version > step.version && s.attribute).map((s) => s.attribute);
  const without = (parts, list) => list.reduce((out, [node, attr]) => out.map((x) => (x.startsWith(`n:${node}[`)
    ? x.replace(new RegExp(`(\\(|,)${attr}=null`), '$1').replace('(,', '(').replace(',,', ',').replace(',)', ')') : x)), parts);
  const mine = all.filter((e) => !later.includes(e.name));
  const parent = mine.filter((e) => !step.added.includes(e.name));
  const pm = without(schemaParts(mine, step.version === SCHEMA_VERSION ? SCHEMA_VERSION : step.version), addedLater);
  const own = step.attribute ? [...addedLater, step.attribute] : addedLater;
  const pp = without(schemaParts(parent, step.version - 1), own);
  const tag = `v${step.version}`;
  if (fingerprintOf(pp) !== step.parentFp) failures.push(`${tag} minus its additions is not v${step.version - 1}: ${fingerprintOf(pp)} != ${step.parentFp}`);
  const older = step.attribute ? without(pm, [step.attribute]) : pm;
  const missing = pp.slice(1).filter((x) => !older.includes(x));
  if (missing.length) failures.push(`${tag}: older parts changed: ${missing.join(' | ')}`);
  const added = older.slice(1).filter((x) => !pp.includes(x));
  if (added.length !== step.added.length || !added.every((x) => step.pattern.test(x))) failures.push(`${tag}: unexpected additions: ${added.join(' | ')}`);
  if (!COMPATIBLE_SCHEMA_FPS.includes(step.parentFp)) failures.push(`${tag}: v${step.version - 1} fingerprint missing from COMPATIBLE_SCHEMA_FPS`);
  console.log(`${tag} additions only: ${added.length} node types`);
}
const top = Math.max(...STEPS.map((s) => s.version));
if (SCHEMA_VERSION !== top) failures.push(`SCHEMA_VERSION is ${SCHEMA_VERSION}: add its step to STEPS (latest listed: ${top})`);
if (schemaFingerprint() === STEPS.at(-1).parentFp) failures.push('fingerprint not bumped');
console.log(failures.length ? `FAIL\n${failures.join('\n')}` : 'ok');
process.exit(failures.length ? 1 : 0);
