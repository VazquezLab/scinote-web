// SPDX-License-Identifier: MPL-2.0
// The evaluator for Rails: one JSON request on stdin, one JSON reply on stdout (built into sync/evaluate.bundle.mjs).
// Request: { "tables": [{ "header": [...], "rows": [[...]], "columns": { name: expression } }] }
// Reply:   { "tables": [{ "values": { "columnIndex": [...] }, "problems": [...] }] }
import { computeColumns } from './formula.js';

const chunks = [];
for await (const chunk of process.stdin) chunks.push(chunk);
const { tables } = JSON.parse(Buffer.concat(chunks).toString('utf8'));
process.stdout.write(JSON.stringify({ tables: tables.map(computeColumns) }));
