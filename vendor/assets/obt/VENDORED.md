# Built assets (collaborative Notes)

`notes.js` (browser) and `../../sync/convert.bundle.mjs` (sync server) are esbuild bundles built from the pinned inputs in
`vendor/build-tiptap/` (`package.json` with exact versions + `package-lock.json` with npm integrity hashes, and the add-on sources
`entry.js`, `schema.js`, `legacy.js`, `canon.js`, `tokens.js`, `convert.js`, `mention-node.js`, `mention-ui.js`,
`markdown.js`, `paste-guard.js`, `concurrent-dupes.js`), with Node 22 in the pinned Apptainer image (`.trial/node22.sif`):

    npm ci --ignore-scripts
    npx esbuild entry.js --bundle --format=iife --minify --target=es2020 --legal-comments=none --outfile=../assets/obt/notes.js
    npx esbuild convert.js --bundle --platform=node --format=esm --target=node22 --external:yjs --external:happy-dom \
      --legal-comments=none --outfile=../../sync/convert.bundle.mjs

Main inputs (all MIT, actively released): Tiptap 3.35.1 (core, pm, starter-kit, extension-collaboration, -mention, suggestion, -table,
-text-align, -text-style, -subscript, -superscript, -image, -link, html, markdown; -underline is listed directly because `markdown.js`
imports it), @tiptap/y-tiptap 3.3.1, marked 17.0.6 (@tiptap/markdown's own dependency, imported directly by `markdown.js`), yjs 13.6.33,
@hocuspocus/provider 4.9.0, happy-dom 21.0.4 (server conversion only). `notes.css`, `float-nav.js` and `password-toggle.js` are hand-written (no build step). The bundles make no network requests
except to this SciNote instance and its sync server.

Replaced: the earlier Toast UI Editor bundle (deprecated upstream; removed at the collaborative-Notes cutover, still in git history).
