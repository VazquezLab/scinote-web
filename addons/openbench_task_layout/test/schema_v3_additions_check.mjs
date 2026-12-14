// SPDX-License-Identifier: MPL-2.0
// Schema v3 (Critical / Pause callouts) is v2 + ADDITIONS only: removing the three details node types from the v3 extensions and
// fingerprinting as version 2 gives exactly the recorded v2 fingerprint, and every v2 part is present unchanged in v3. That is the
// condition for listing the v2 fingerprint in COMPATIBLE_SCHEMA_FPS (convert.js): stored v2 notes are edited safely by v3.
// Run: node test/schema_v3_additions_check.mjs   (from addons/openbench_task_layout, after `npm ci` in vendor/build-tiptap)
import { schemaExtensions, schemaParts, fingerprintOf, schemaFingerprint, SCHEMA_VERSION } from '../vendor/build-tiptap/schema.js';

const V2_FP = '6cf854d19eb6d40b';
const failures = [];
// (schema v4 added the science blocks: they are removed first, see schema_v4_additions_check.mjs)
const SCIENCE = ['obtStructure', 'obtTimer', 'obtAlignment', 'obtNetwork', 'obtNetworkView'];
const v3 = schemaExtensions().filter((e) => !SCIENCE.includes(e.name));
const v2like = v3.filter((e) => !['details', 'detailsSummary', 'detailsContent'].includes(e.name));
const p2 = schemaParts(v2like, 2), p3 = schemaParts(v3, 3);
if (fingerprintOf(p2) !== V2_FP) failures.push(`v3 minus callouts is not v2: ${fingerprintOf(p2)} != ${V2_FP}`);
const missing = p2.slice(1).filter((x) => !p3.includes(x));
if (missing.length) failures.push(`v2 parts changed in v3: ${missing.join(' | ')}`);
const added = p3.slice(1).filter((x) => !p2.includes(x));
if (added.length !== 3 || !added.every((x) => /^n:details(Summary|Content)?\[/.test(x))) failures.push(`unexpected additions: ${added.join(' | ')}`);
if (SCHEMA_VERSION < 3 || schemaFingerprint() === V2_FP) failures.push('SCHEMA_VERSION / fingerprint not bumped');
console.log(failures.length ? `FAIL\n${failures.join('\n')}` : `ok additions-only: ${added.join(' ; ')}`);
process.exit(failures.length ? 1 : 0);
