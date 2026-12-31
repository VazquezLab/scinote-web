// SPDX-License-Identifier: MPL-2.0
// Notes templates: images that cannot travel become a marker, and the result stays valid for the schema.
// Run: node test/notes_drop_images_unit.mjs   (from addons/openbench_task_layout, after `npm ci` in vendor/build-tiptap)
import { Window } from '../vendor/build-tiptap/node_modules/happy-dom/lib/index.js';
const win = new Window(); globalThis.window = win; globalThis.document = win.document; globalThis.DOMParser = win.DOMParser;
const { markdown, dropImages } = await import('../vendor/build-tiptap/markdown.js');
const { splitTokens } = await import('../vendor/build-tiptap/tokens.js');
const { getSchema } = await import('../vendor/build-tiptap/node_modules/@tiptap/core/dist/index.js');
const { schemaExtensions } = await import('../vendor/build-tiptap/schema.js');

const schema = getSchema(schemaExtensions());
let fails = 0, n = 0;
for (const md of ['![x](data:image/png;base64,AAAA)', '> ![x](scinote-image:abc123)', '- [ ] ![x](scinote-image:abc123)', '- ![x](SCINOTE-IMAGE:abc123)',
  '> [!CRITICAL] Safety\n>\n> ![x](scinote-image:abc123)', '# T ![x](data:image/png;base64,AAAA)', '| a |\n|---|\n| ![x](scinote-image:abc123) |']) {
  n += 1;
  const { json, dropped } = dropImages(splitTokens(markdown().parse(md)), { tokens: true });
  try {
    schema.nodeFromJSON(json).check();
    if (dropped !== 1 || /"type":"image"/.test(JSON.stringify(json))) throw new Error(`dropped ${dropped}`);
  } catch (e) { fails += 1; console.log(`FAIL ${JSON.stringify(md)}: ${e.message}`); }
}
console.log(fails ? `${fails} failures` : `ok ${n} checks`);
process.exit(fails ? 1 : 0);
