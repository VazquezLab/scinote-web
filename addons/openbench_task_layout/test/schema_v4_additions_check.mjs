// SPDX-License-Identifier: MPL-2.0
// Schema v4 (science blocks, plan-v35) is v3 + ADDITIONS only: removing the five science node types from the v4 extensions and
// fingerprinting as version 3 gives exactly the recorded v3 fingerprint, and every v3 part is present unchanged in v4. That is the
// condition for listing the v3 fingerprint in COMPATIBLE_SCHEMA_FPS (convert.js): stored v3 notes are edited safely by v4.
// Run: node test/schema_v4_additions_check.mjs   (from addons/openbench_task_layout, after `npm ci` in vendor/build-tiptap)
import { schemaExtensions, schemaParts, fingerprintOf, schemaFingerprint, SCHEMA_VERSION } from '../vendor/build-tiptap/schema.js';

const V3_FP = 'e5d612e09b9091c2';
const SCIENCE = ['obtStructure', 'obtTimer', 'obtAlignment', 'obtNetwork', 'obtNetworkView'];
const failures = [];
const v4 = schemaExtensions();
const v3like = v4.filter((e) => !SCIENCE.includes(e.name));
const p3 = schemaParts(v3like, 3), p4 = schemaParts(v4, SCHEMA_VERSION);
if (fingerprintOf(p3) !== V3_FP) failures.push(`v4 minus science blocks is not v3: ${fingerprintOf(p3)} != ${V3_FP}`);
const missing = p3.slice(1).filter((x) => !p4.includes(x));
if (missing.length) failures.push(`v3 parts changed in v4: ${missing.join(' | ')}`);
const added = p4.slice(1).filter((x) => !p3.includes(x));
if (added.length !== 5 || !added.every((x) => /^n:obt(Structure|Timer|Alignment|Network|NetworkView)\[/.test(x))) failures.push(`unexpected additions: ${added.join(' | ')}`);
if (SCHEMA_VERSION !== 4 || schemaFingerprint() === V3_FP) failures.push('SCHEMA_VERSION / fingerprint not bumped');
console.log(failures.length ? `FAIL\n${failures.join('\n')}` : `ok additions-only: ${added.join(' ; ')}`);
process.exit(failures.length ? 1 : 0);
