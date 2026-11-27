# Vendored: Toast UI Editor 3.2.2 (MIT), bundled

npm's `dist/toastui-editor.js` expects ProseMirror as external globals and does not run standalone, so
`toastui-editor.js` here is a self-contained browser bundle built from the pinned inputs in `vendor/build/`
(`package.json`, `package-lock.json` with npm integrity hashes, `entry.js`):

    npm install --ignore-scripts && npx esbuild entry.js --bundle --format=iife --minify \
      --target=es2019 --legal-comments=none --outfile=toastui-editor.js     # esbuild 0.25.0, node 20

Includes @toast-ui/editor 3.2.2, DOMPurify and the ProseMirror packages (all MIT/Apache-2.0 per npm).
sha256 of the bundle: 261888126c83497454d6026e8d47bdba786246a51d1e7cc2965a90f1de7c40b9

`toastui-editor.css` is copied unmodified from the npm tarball (integrity verified against registry metadata):
sha512-ASX7LFjN2ZYQJrwmkUajPs7DRr9FsM1+RQ82CfTO0Y5ZXorBk1VZS4C2Dpxinx9kl55V4F8/A2h2QF4QMDtRbA==
sha256 c0ceb967b8c97038dccaa2a35c2222ec35b53a0022febbb6a22715c23ead9211

Note: @toast-ui/editor is deprecated on npm ("no longer supported"); 3.2.2 is its last release (2023).
Usage statistics (analytics pings) are disabled in notes.js. The bundle makes no network requests of its own.
