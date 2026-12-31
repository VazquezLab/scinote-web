// SPDX-License-Identifier: MPL-2.0
// Writes THIRD_PARTY_NOTICES.md (to stdout) for the esbuild bundles, from the metafiles of the build that produced them.
// Usage (in vendor/build-tiptap, after building both bundles into DIR with --metafile, see vendor/assets/obt/VENDORED.md):
//   node third-party-notices.mjs DIR > DIR/THIRD_PARTY_NOTICES.md
// Fails (exit 1, nothing on stdout) on: a metafile whose output is not DIR/notes.js resp. DIR/convert.bundle.mjs, an input that is
// neither the add-on's own source nor inside node_modules/<package>, a package license other than ALLOWED, a package root without
// exactly one non-empty license file, or `/*!`, `//!`, `@license` or `@preserve` anywhere in any input (an esbuild legal comment,
// which --legal-comments=none would drop silently: add it to the notices by hand and extend this script). Exception: LEGAL_COVERED
// lists packages whose legal comment was checked to be their own license text (reproduced here from the package's license file).
// Additional notice files of a package (NOTICE*, CopyrightNotice*) are reproduced after its license text; scripts (.js/.mjs/.cjs/.ts)
// are never license files.
import fs from 'node:fs';
import path from 'node:path';

const ALLOWED = new Set(['MIT', 'ISC', 'BSD-2-Clause', 'BSD-3-Clause', '0BSD', 'Apache-2.0']);   // Apache-2.0: rxjs (Mol*), plan-v35
const BUNDLES = [['notes.js', 'vendor/assets/obt/notes.js'], ['convert.bundle.mjs', 'sync/convert.bundle.mjs'],
  ['notes-molstar.js', 'vendor/assets/obt/notes-molstar.js'], ['notes-cytoscape.js', 'vendor/assets/obt/notes-cytoscape.js'],
  ['evaluate.bundle.mjs', 'sync/evaluate.bundle.mjs'],
  ['formula-ui.js', 'vendor/assets/obt/formula-ui.js']];
// (checked 2026-12-14: immutable's only legal comment is its own MIT license header; cytoscape's are its own MIT header plus the MIT
// notices of code it embeds (Promises/A+ thenable, jQuery event object, bezier-easing, a Framer.js spring), all `/*! … */` comments:
// every `/*! … */` comment of a covered input is reproduced verbatim after the package's license text)
const LEGAL_COVERED = new Set(['node_modules/immutable/dist/immutable.es.js', 'node_modules/cytoscape/dist/cytoscape.esm.mjs',
  'node_modules/decimal.js/decimal.mjs']);   // decimal.js: its header names the MIT licence file reproduced below
const LEGAL = /\/\*!|\/\/!|@license|@preserve/;   // esbuild's legal comments; broader on purpose (also strings)
const LICENSE_LIKE = /licen[cs]e|copying|notice|authors|patents/i;
const SCRIPT = /\.(m?js|cjs|ts)$/i;
const LICENSE_FILE = /^(licen[cs]e|copying)(\.(md|txt))?$/i;

const dir = process.argv[2];
const errors = [];
if (!dir || process.argv.length !== 3) { console.error('usage: node third-party-notices.mjs DIR'); process.exit(1); }

const packages = new Map();   // root -> { name, version, license, text }
const bundles = BUNDLES.map(([file, label]) => {
  const meta = JSON.parse(fs.readFileSync(path.join(dir, file.replace(/\.m?js$/, '.meta.json')), 'utf8'));
  const outs = Object.entries(meta.outputs);
  if (outs.length !== 1 || path.resolve(outs[0][0]) !== path.resolve(dir, file)) {
    errors.push(`${file}: metafile output is ${outs.map(([k]) => k).join(', ')}, expected ${path.join(dir, file)}`);
    return { label, roots: new Set(), own: [], externals: [] };
  }
  const out = outs[0][1];
  const roots = new Set(); const own = [];
  for (const input of Object.keys(meta.inputs)) {
    if (LEGAL.test(fs.readFileSync(input, 'utf8')) && !LEGAL_COVERED.has(input)) errors.push(`${input}: may have an esbuild legal comment`);
  }
  for (const [input, { bytesInOutput }] of Object.entries(out.inputs)) {
    const m = input.match(/^(.*node_modules\/(?:@[^/]+\/)?[^/]+)\//);
    if (!m) {
      if (input.includes('node_modules') || input.startsWith('..') || path.isAbsolute(input)) errors.push(`${input}: not mappable to a package`);
      else if (bytesInOutput > 0) own.push(input);
      continue;
    }
    if (bytesInOutput > 0) roots.add(m[1]);
  }
  const externals = [...new Set((out.imports || []).filter((i) => i.external && !i.path.startsWith('node:')).map((i) => i.path))].sort();
  return { label, roots, own: own.sort(), externals };
});

for (const root of new Set(bundles.flatMap((b) => [...b.roots]))) {
  const pkg = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8'));
  if (typeof pkg.license !== 'string' || !ALLOWED.has(pkg.license)) errors.push(`${root}: license ${JSON.stringify(pkg.license)} not allowed`);
  const all = fs.readdirSync(root).filter((f) => LICENSE_LIKE.test(f) && !SCRIPT.test(f) && fs.statSync(path.join(root, f)).isFile());
  const files = all.filter((f) => LICENSE_FILE.test(f)), extra = all.filter((f) => !LICENSE_FILE.test(f));
  if (files.length !== 1) { errors.push(`${root}: license files ${JSON.stringify(all)}, expected exactly one LICENSE / COPYING`); continue; }
  const read = (f) => fs.readFileSync(path.join(root, f), 'utf8').replace(/\r\n/g, '\n').trim();
  let text = read(files[0]);
  if (!text) errors.push(`${root}: ${files[0]} is empty`);
  for (const f of extra.sort()) text += `\n\n--- ${f} ---\n${read(f)}`;
  for (const input of [...LEGAL_COVERED].filter((i) => i.startsWith(`${root}/`)).sort()) {
    const embedded = fs.readFileSync(input, 'utf8').match(/\/\*![\s\S]*?\*\//g) || [];
    if (embedded.length) text += `\n\n--- notices embedded in ${input.slice(root.length + 1)} ---\n${embedded.join('\n\n')}`;
  }
  packages.set(root, { name: pkg.name, version: pkg.version, license: pkg.license, text });
}
if (errors.length) { console.error(errors.join('\n')); process.exit(1); }

const id = (p) => `${p.name}@${p.version}`;
const lines = [
  '# Third-party notices',
  '',
  'Generated by `vendor/build-tiptap/third-party-notices.mjs` from the esbuild metafiles of the build that produced the committed',
  'bundles (see `vendor/assets/obt/VENDORED.md`); do not edit by hand. The bundles are built with `--legal-comments=none`, so this',
  'file carries the license notices of the npm packages compiled into them. A package is listed when at least one of its files',
  'contributes code to the bundle. No input file has an esbuild legal comment (`/*!`, `//!`, `@license`, `@preserve`) other than a',
  'package\'s own license header (immutable, cytoscape: the same MIT text as their license file below). `notes-molstar.js` and',
  '`notes-cytoscape.js` are loaded by the Notes editor only on demand (3D structure / network blocks). `evaluate.bundle.mjs`',
  'is the column-formula evaluator that Rails runs.',
  '',
  'The add-on\'s own sources in the bundles are MPL-2.0 (see the SPDX headers).',
];
for (const b of bundles) {
  const rows = [...b.roots].map((r) => packages.get(r)).sort((x, y) => id(x).localeCompare(id(y)));
  lines.push('', `## \`${b.label}\` (${rows.length} packages)`, '', '| Package | Version | License |', '| --- | --- | --- |',
    ...rows.map((p) => `| ${p.name} | ${p.version} | ${p.license} |`));
  if (b.externals.length) {
    lines.push('', `Not bundled: ${b.externals.map((e) => `\`${e}\``).join(', ')} (imported at run time from the sync server's own`,
      'dependencies, below).');
  }
}
lines.push('', '## Sync server runtime dependencies (not bundled)', '',
  '`sync/server.mjs` and the externals of `sync/convert.bundle.mjs` use the packages pinned in `sync/package.json` /',
  '`sync/package-lock.json` (`@hocuspocus/server`, `yjs`, `happy-dom` and their dependencies). They are not committed (`node_modules/`',
  'is ignored): they are installed with `npm ci` from that lockfile at deploy time and carry their own license files in',
  '`sync/node_modules/`.', '', '## Ruby gems of the add-on (not committed)', '',
  '`commonmarker` (MIT, with the `comrak` parser, BSD-2-Clause, compiled in): the Markdown parser of the template import, installed',
  'by Bundler with its own license files.', '', '## License texts', '');
const groups = new Map();   // text -> packages
for (const p of packages.values()) groups.set(p.text, [...(groups.get(p.text) || []), p]);
const sorted = [...groups.entries()].map(([text, ps]) => [text, ps.sort((x, y) => id(x).localeCompare(id(y)))])
  .sort((a, b) => id(a[1][0]).localeCompare(id(b[1][0])));
for (const [text, ps] of sorted) {
  const fence = '`'.repeat(Math.max(3, ...[...text.matchAll(/`+/g)].map((m) => m[0].length + 1)));
  lines.push(`### ${ps.map(id).join(', ')}`, '', fence + 'text', text, fence, '');
}
// The editor font is not bundled by esbuild: a pointer to its own record (provenance and license texts live beside the font files).
lines.push('## Fonts (not part of the bundles)', '', 'MesloLGS Nerd Font Mono (Nerd Fonts v3.5.1), the editor font: provenance, modifications and license texts in ' +
  '[`vendor/assets/obt/fonts/README.md`](vendor/assets/obt/fonts/README.md) and [`vendor/assets/obt/fonts/LICENSE`](vendor/assets/obt/fonts/LICENSE).', '');
process.stdout.write(lines.join('\n'));
