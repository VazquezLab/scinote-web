// SPDX-License-Identifier: MPL-2.0
// Golden fixtures of the column-formula evaluator, against its source and the committed CLI bundle.
//   node test/formula_unit.mjs      (needs vendor/build-tiptap/node_modules for the source)
import fs from 'node:fs';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { computeColumns, parseHeader, renameReferences } from '../vendor/build-tiptap/formula.js';

const file = (p) => fileURLToPath(new URL(p, import.meta.url));
const golden = JSON.parse(fs.readFileSync(file('./fixtures/formula_golden.json'), 'utf8'));
const byName = (header, values) => Object.fromEntries(Object.entries(values).map(([i, v]) => [header[i].trim(), v]));
const shape = (c, r) => ({ values: byName(c.header, r.values), problems: r.problems.map((p) => `${p.column} ${p.code}`) });

let failures = 0;
const bundled = JSON.parse(execFileSync(process.execPath, [file('../sync/evaluate.bundle.mjs')],
  { input: JSON.stringify({ tables: golden }), encoding: 'utf8' })).tables;
golden.forEach((c, n) => {
  for (const [label, result] of [['source', computeColumns(c)], ['bundle', bundled[n]]]) {
    try {
      assert.deepEqual(shape(c, result), { values: c.values, problems: c.problems || [] });
    } catch {
      failures += 1;
      console.log(`FAIL (${label}) ${c.name}\n  got ${JSON.stringify(shape(c, result))}`);
    }
  }
});
assert.deepEqual(parseHeader('Mass := [MW] * [Vol]'), { name: 'Mass', expr: '[MW] * [Vol]' });
assert.deepEqual(parseHeader('Mass :='), { name: 'Mass', expr: '' });
assert.equal(parseHeader(':= 1'), null);
assert.equal(parseHeader('[a] := 1'), null);
assert.equal(parseHeader('a = 1'), null);
assert.equal(renameReferences('[a]+SUM([a b]) * [ab] + [ a ]', { a: 'x y', 'a b': 'c' }), '[x y]+SUM([c]) * [ab] + [x y]');
console.log(`${golden.length} golden cases, ${failures} failures`);
process.exit(failures ? 1 : 0);
