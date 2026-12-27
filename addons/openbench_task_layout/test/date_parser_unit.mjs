// SPDX-License-Identifier: MPL-2.0
// Core date picker's strict parser for typed dates (app/javascript/vue/shared/date_time_picker.vue, parseTyped): complete dates in
// the lab's formats only; unfinished, impossible, out-of-range and DST-gap times refused. Reads the method from the .vue file.
// Run: node test/date_parser_unit.mjs  (from addons/openbench_task_layout; .trial/bin/run-units.sh)
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, resolve } from 'node:path';

process.env.TZ = 'America/New_York';   // the lab's zone, for the DST-gap cases
const here = dirname(fileURLToPath(import.meta.url));
const vue = readFileSync(resolve(here, '../../../app/javascript/vue/shared/date_time_picker.vue'), 'utf8');
const start = vue.indexOf('    parseTyped(text, pattern) {'), end = vue.indexOf('    extractTimeString(date) {');
if (start < 0 || end < 0) { console.log('FAIL parseTyped not found in date_time_picker.vue'); process.exit(1); }
const body = vue.slice(start, end).trim().replace(/,$/, '').replace('parseTyped(text, pattern)', 'function (text, pattern)');
const parseTyped = (0, eval)(`(${body})`);
const f = (d) => (d ? `${d.getFullYear()}-${d.getMonth() + 1}-${d.getDate()} ${d.getHours()}:${d.getMinutes()}` : null);
const cases = [
  ['03/05/2027', 'MM/dd/yyyy', '2027-3-5 0:0'], ['12/27/20', 'MM/dd/yyyy', null], ['02/30/2027', 'MM/dd/yyyy', null],
  ['3/5/2027', 'M/d/yyyy', '2027-3-5 0:0'], ['05.03.2027', 'dd.MM.yyyy', '2027-3-5 0:0'], ['2027-03-05', 'yyyy-MM-dd', '2027-3-5 0:0'],
  ['05-Mar-2027', 'dd-MMM-yyyy', '2027-3-5 0:0'], ['05, March, 2027', 'dd, MMMM, yyyy', '2027-3-5 0:0'],
  ['03/05/2027 14:30', 'MM/dd/yyyy HH:mm', '2027-3-5 14:30'], ['03/05/2027 14:', 'MM/dd/yyyy HH:mm', null],
  ['03/05/2027 24:00', 'MM/dd/yyyy HH:mm', null], ['', 'MM/dd/yyyy', null], ['5. 3. 2027', 'd. M. yyyy', '2027-3-5 0:0'],
  ['03/14/2027 02:30', 'MM/dd/yyyy HH:mm', null], ['03/14/2027 03:30', 'MM/dd/yyyy HH:mm', '2027-3-14 3:30'],
];
const failures = cases.filter(([t, p, want]) => f(parseTyped(t, p)) !== want).map(([t, p, want]) => `${t} (${p}): ${f(parseTyped(t, p))} != ${want}`);
console.log(failures.length ? `FAIL\n${failures.join('\n')}` : `ok ${cases.length} checks`);
process.exit(failures.length ? 1 : 0);
