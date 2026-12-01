// SPDX-License-Identifier: MPL-2.0
// Render gate, step 3/3: canonical comparison of what SciNote DISPLAYS for the source vs for our mirror.
import { readFileSync } from 'node:fs';
import { canonApi } from '../convert.bundle.mjs';
const r = JSON.parse(readFileSync(new URL('./out/gate_rendered.json', import.meta.url), 'utf8'));
let pass = 0, fail = 0;
for (const [name, { source, mirror }] of Object.entries(r)) {
  const diff = canonApi.canonDiff(canonApi.canon(source), canonApi.canon(mirror));
  if (diff) { fail++; console.log(`FAIL ${name}`, JSON.stringify(diff)); } else pass++;
}
console.log(`SUMMARY: ${pass}/${pass + fail} rendered identically`);
process.exit(fail ? 1 : 0);
