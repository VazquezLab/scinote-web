// SPDX-License-Identifier: MPL-2.0
// Render gate, step 1/3: for every real TinyMCE fixture, write {source, mirror} (mirror = our HTML for the converted note).
import * as Y from 'yjs';
import { readFileSync, writeFileSync } from 'node:fs';
import { htmlToUpdate, ydocToHtml } from '../convert.bundle.mjs';
const fx = JSON.parse(readFileSync(new URL('./tinymce_fixtures.json', import.meta.url), 'utf8'));
const out = {};
for (const [name, source] of Object.entries(fx)) {
  if (name.startsWith('_')) continue;
  const d = new Y.Doc(); Y.applyUpdate(d, htmlToUpdate(source).update);
  out[name] = { source, mirror: ydocToHtml(d) }; d.destroy();
}
writeFileSync(new URL('./out/gate_in.json', import.meta.url), JSON.stringify(out));
console.log(`prepared ${Object.keys(out).length} fixtures`);
