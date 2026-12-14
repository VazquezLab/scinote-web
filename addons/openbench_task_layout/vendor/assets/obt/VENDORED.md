# Built assets (collaborative Notes)

`notes.js` (browser) and `../../sync/convert.bundle.mjs` (sync server) are esbuild bundles built from the pinned inputs in
`vendor/build-tiptap/` (`package.json` with exact versions + `package-lock.json` with npm integrity hashes, and the add-on sources
`entry.js`, `schema.js`, `legacy.js`, `canon.js`, `tokens.js`, `convert.js`, `mention-node.js`, `mention-ui.js`,
`markdown.js`, `paste-guard.js`, `upload.js`, `concurrent-dupes.js`, `callout.js`, `callout-view.js`, `commands.js`, `toolbar.js`, `slash.js`, `ui.js`), with Node 22 in the pinned Apptainer image (`.trial/node22.sif`):

    npm ci --ignore-scripts
    T=$(mktemp -d)
    npx esbuild entry.js --bundle --format=iife --minify --target=es2020 --legal-comments=none \
      --outfile=$T/notes.js --metafile=$T/notes.meta.json &&
    npx esbuild convert.js --bundle --platform=node --format=esm --target=node22 --external:yjs --external:happy-dom \
      --legal-comments=none --outfile=$T/convert.bundle.mjs --metafile=$T/convert.bundle.meta.json &&
    node third-party-notices.mjs $T > $T/THIRD_PARTY_NOTICES.md &&
    cp $T/notes.js ../assets/obt/notes.js && cp $T/convert.bundle.mjs ../../sync/convert.bundle.mjs &&
    cp $T/THIRD_PARTY_NOTICES.md ../../THIRD_PARTY_NOTICES.md

The bundles are built into a scratch directory first and copied into place only when both builds and the notices generator
succeed (`--metafile` does not change the output). `third-party-notices.mjs` writes
[`THIRD_PARTY_NOTICES.md`](../../../THIRD_PARTY_NOTICES.md) (name, version, license and full license text of every npm package
compiled into each bundle) and stops with an error on a license outside MIT / ISC / BSD-2-Clause / BSD-3-Clause / 0BSD, a package
without exactly one license file, or an esbuild legal comment in any input (those would be dropped by `--legal-comments=none`);
review its diff on every rebuild. If a copy fails part way, `git checkout --` the three files. To regenerate only the notices,
run the two esbuild commands and the generator, check `cmp $T/notes.js ../assets/obt/notes.js` and
`cmp $T/convert.bundle.mjs ../../sync/convert.bundle.mjs`, and copy just the notices.

Main inputs (all MIT, actively released): Tiptap 3.35.1 (core, pm, starter-kit, extension-collaboration, -mention, suggestion, -table,
-text-align, -text-style (TextStyleKit), -subscript, -superscript, -image, -link, -details, -bubble-menu, -floating-menu, html, markdown; -underline is listed directly because `markdown.js`
imports it), @tiptap/y-tiptap 3.3.1, marked 17.0.6 (@tiptap/markdown's own dependency, imported directly by `markdown.js`), yjs 13.6.33,
@hocuspocus/provider 4.9.0, happy-dom 21.0.4 (server conversion only). `notes.css`, `float-nav.js` and `password-toggle.js` are hand-written (no build step). The bundles make no network requests
except to this SciNote instance and its sync server.

Replaced: the earlier Toast UI Editor bundle (deprecated upstream; removed at the collaborative-Notes cutover, still in git history).

Editor font (`fonts/`, MesloLGS NF WOFF2, not built here): provenance, conversion and licenses in [`fonts/README.md`](fonts/README.md).
