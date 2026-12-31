# Built assets (collaborative Notes)

`notes.js` (browser), the click-loaded viewers `notes-molstar.js` (Mol*) and `notes-cytoscape.js` (Cytoscape.js), and
`../../sync/convert.bundle.mjs` (sync server) are esbuild bundles built from the pinned inputs in
`vendor/build-tiptap/` (`package.json` with exact versions + `package-lock.json` with npm integrity hashes, and the add-on sources
`entry.js`, `schema.js`, `legacy.js`, `canon.js`, `tokens.js`, `convert.js`, `mention-node.js`, `mention-ui.js`,
`markdown.js`, `paste-guard.js`, `upload.js`, `concurrent-dupes.js`, `callout.js`, `callout-view.js`, `commands.js`, `toolbar.js`, `slash.js`, `ui.js`, `shortcuts.js`, `reference.js`, `blocks.js`, `science.js`,
`science-views.js`, `molstar-entry.js`, `cytoscape-entry.js`; `formula.js`, `formula-cli.js`, `formula-view.js`, `formula-ui.js`, `formula-notes.js`, `formula-editor.js`, `step-links.js`, `inserts.js`), with Node 22 in the pinned Apptainer image (`.trial/node22.sif`):

    npm ci --ignore-scripts
    T=$(mktemp -d)
    npx esbuild entry.js --bundle --format=iife --minify --target=es2020 --legal-comments=none \
      --outfile=$T/notes.js --metafile=$T/notes.meta.json &&
    npx esbuild convert.js --bundle --platform=node --format=esm --target=node22 --external:yjs --external:happy-dom \
      --legal-comments=none --outfile=$T/convert.bundle.mjs --metafile=$T/convert.bundle.meta.json &&
    npx esbuild molstar-entry.js --bundle --format=iife --minify --target=es2020 --legal-comments=none \
      --outfile=$T/notes-molstar.js --metafile=$T/notes-molstar.meta.json &&
    npx esbuild cytoscape-entry.js --bundle --format=iife --minify --target=es2020 --legal-comments=none \
      --outfile=$T/notes-cytoscape.js --metafile=$T/notes-cytoscape.meta.json &&
    npx esbuild formula-cli.js --bundle --platform=node --format=esm --target=node20 --legal-comments=none \
      --outfile=$T/evaluate.bundle.mjs --metafile=$T/evaluate.bundle.meta.json &&
    npx esbuild formula-ui.js --bundle --format=iife --minify --target=es2020 --legal-comments=none \
      --outfile=$T/formula-ui.js --metafile=$T/formula-ui.meta.json &&
    node third-party-notices.mjs $T > $T/THIRD_PARTY_NOTICES.md &&
    cp $T/notes.js $T/notes-molstar.js $T/notes-cytoscape.js $T/formula-ui.js ../assets/obt/ && cp $T/convert.bundle.mjs $T/evaluate.bundle.mjs ../../sync/ &&
    cp $T/THIRD_PARTY_NOTICES.md ../../THIRD_PARTY_NOTICES.md

The bundles are built into a scratch directory first and copied into place only when both builds and the notices generator
succeed (`--metafile` does not change the output; the generator reads all the metafiles). `third-party-notices.mjs` writes
[`THIRD_PARTY_NOTICES.md`](../../../THIRD_PARTY_NOTICES.md) (name, version, license and full license text of every npm package
compiled into each bundle) and stops with an error on a license outside MIT / ISC / BSD-2-Clause / BSD-3-Clause / 0BSD / Apache-2.0, a package
without exactly one license file, or an esbuild legal comment in an input it does not reproduce (inputs listed in its `LEGAL_COVERED`
have their `/*! */` notices copied into the notices file; any other would be dropped by `--legal-comments=none`);
review its diff on every rebuild. If a copy fails part way, `git checkout --` the copied files. To regenerate only the notices,
run the two esbuild commands and the generator, check `cmp $T/notes.js ../assets/obt/notes.js` and
`cmp $T/convert.bundle.mjs ../../sync/convert.bundle.mjs`, and copy just the notices.

`formula-ui.js` is the column-formula popover and hover of step tables. `evaluate.bundle.mjs` is the column-formula evaluator that Rails runs (`node`, 20 or newer). Its results are a frozen
contract: `node test/formula_unit.mjs` (golden fixtures) must pass after every rebuild. Notes formula columns: `formula-notes.js` (model, browser and sync server) and `formula-editor.js` (editor); `sync/test/formula_notes_convert.mjs` covers the stored HTML <-> Yjs side.

Main inputs (all MIT, actively released): decimal.js 10.6.0 (formulas), Tiptap 3.35.1 (core, pm, starter-kit, extension-collaboration, -mention, suggestion, -table,
-text-align, -text-style (TextStyleKit), -subscript, -superscript, -image, -link, -details, -bubble-menu, -floating-menu, html, markdown; -underline is listed directly because `markdown.js`
imports it), @tiptap/y-tiptap 3.3.1, marked 17.0.6 (@tiptap/markdown's own dependency, imported directly by `markdown.js`), yjs 13.6.33,
@hocuspocus/provider 4.9.0, happy-dom 21.0.4 (server conversion only), molstar 5.14.0 (MIT; its rxjs dependency is Apache-2.0) and
cytoscape 3.35.1 (MIT, no dependencies) for the two click-loaded viewers. `notes.css`, `float-nav.js` and `password-toggle.js` are hand-written (no build step). The bundles make no network requests
except to this SciNote instance and its sync server, and (protein structure, on a click only) `https://files.rcsb.org/download/<ID>.cif`.

Replaced: the earlier Toast UI Editor bundle (deprecated upstream; removed at the collaborative-Notes cutover, still in git history).

Editor font (`fonts/`, MesloLGS Nerd Font Mono WOFF2, not built here): provenance, conversion and licenses in [`fonts/README.md`](fonts/README.md).
