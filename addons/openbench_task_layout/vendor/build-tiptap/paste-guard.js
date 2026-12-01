// SPDX-License-Identifier: MPL-2.0
// Pasted / dropped images. Notes keep only task images referenced by token. A screenshot or image file (alone on the clipboard / in a
// drop) is uploaded as a task image (upload.js). An inline data: image or inline <svg> inside pasted web content is never stored: it is
// replaced by the visible text marker "[Image not pasted]" and the user is told. Files next to other content are left out with a notice.
// Clipboard HTML is only inspected in an unmounted <template>: inert, no scripts run and nothing is fetched.
import { TOKEN_FORMAT } from './legacy.js';

export const REFUSED = 'Nothing was inserted: images and files cannot be added this way. Paste or drop an image on its own to add it; attach other files to a protocol step or a result.';
export const LEFT_OUT = 'Images or files were left out; paste or drop an image on its own to add it.';
export const MARKER = '[Image not pasted]';
export const MARKED = `Some images were not pasted: they are marked ${MARKER}. Paste a screenshot or image file on its own to add it.`;

// a data: source as a browser reads it: URL parsing strips ASCII tab / LF / CR anywhere and leading C0 controls / spaces
const isDataSrc = (src) => /^[\x00-\x20]*data:/i.test((src || '').replace(/[\t\n\r]/g, ''));
const inert = (html) => { const t = document.createElement('template'); t.innerHTML = html; return t; };
// the images the editor would drop: without a valid task-image token, a data: source or no usable source at all; an inline <svg>
// (outermost). A valid token always wins (its src, data: or not, is never read: the schema keeps only the token).
const validToken = (n) => TOKEN_FORMAT.test(n.getAttribute('data-mce-token') || '');
const droppedIn = (root) => [...root.querySelectorAll('img, svg')].filter((n) => (n.localName === 'svg'
  ? !n.parentElement?.closest('svg')
  : !validToken(n) && (isDataSrc(n.getAttribute('src')) || !(n.getAttribute('src') || '').trim())));

// ProseMirror's transformPastedHTML (every external paste and drop it parses): replaces those images by the text marker (a plain text
// node: no image, no data), so a malformed token with a data: source can never reach the document; returns the HTML unchanged when
// there is nothing to replace.
export function stripDroppedImages(html) {
  const t = inert(html), dropped = droppedIn(t.content);
  const dataOnToken = [...t.content.querySelectorAll('img[src]')].filter((n) => validToken(n) && isDataSrc(n.getAttribute('src')));
  dataOnToken.forEach((n) => n.removeAttribute('src'));   // a token image keeps its token; a data: src never travels on
  if (!dropped.length) return dataOnToken.length ? { html: t.innerHTML, count: 0 } : { html, count: 0 };
  dropped.forEach((n) => n.replaceWith(t.ownerDocument.createTextNode(MARKER)));
  return { html: t.innerHTML, count: dropped.length };
}

// What a clipboard / drag carries: text, files, images the editor would drop (lost), task-image tokens or rules it keeps, a table.
function inspect(dt) {
  const r = { text: !!(dt.getData('text/plain') || '').trim(), files: dt.files?.length || 0, lost: 0, kept: false, table: false };
  const html = dt.getData('text/html') || '';
  if (html) {
    const root = inert(html).content, dropped = droppedIn(root);
    r.lost = dropped.length; dropped.forEach((n) => n.remove());
    root.querySelectorAll('style, script, title, meta, template').forEach((n) => n.remove());   // (not visible text)
    r.text = r.text || !!root.textContent.trim();
    // content the editor keeps (B decides on the parsed slice): task images, rules, a table (even empty), and any other surviving image
    // unless files come with it (Chrome's "Copy image" = the file + <img src=url>: that is a screenshot-like paste, refused)
    // (a task image counts only with a VALID token: the same predicate as droppedIn)
    r.kept = [...root.querySelectorAll('img[data-mce-token]')].some(validToken) || !!root.querySelector('hr, table') || (!r.files && !!root.querySelector('img'));
    r.table = !!root.querySelector('table');
  }
  return r;
}

// ONE classification of a clipboard / drag, before ProseMirror sees it:
// - 'upload': files and nothing else to insert (a screenshot, "Copy image" = file + <img src=url> or + a data: image, dropped files):
//   the files are uploaded, the HTML flavour is ignored (so the same image never also produces a marker);
// - 'refuse': on the paths where ProseMirror inserts nothing itself or leaves the paste to the browser (an IME composition paste, a drop
//   without a resolvable position: `skipped`), whenever an image or file would be lost;
// - 'default': ProseMirror pastes; transformPastedHTML marks the images it cannot keep (also HTML that is ONLY such images).
// Also returns `lost`: the images in the HTML flavour the editor cannot keep (for the notice when ProseMirror pastes the text/plain
// flavour instead - a code block, a plain-text paste - so transformPastedHTML never marks them).
// `plain`: a paste that must stay plain text (explicit plain-text paste, or into a code block): never an upload and never HTML. With usable
// text ProseMirror pastes it (files / images are left out with a notice); without, the paste is refused (ProseMirror would otherwise
// fall back to the HTML flavour).
export function classify(dt, skipped, plain = false) {
  if (!dt) return { kind: 'default', lost: 0 };
  // (raw presence: a whitespace-only paste - indentation into a code block - is still text)
  if (plain && !dt.getData('text/plain')) return { kind: (dt.files?.length || dt.getData('text/html')) ? 'noText' : 'default', lost: 0 };
  const c = inspect(dt);
  if (!c.files && !c.lost) return { kind: 'default', lost: 0 };
  if (skipped) return { kind: 'refuse', lost: c.lost };
  if (plain) return { kind: 'default', lost: c.lost };
  return { kind: c.files && !c.text && !c.kept ? 'upload' : 'default', lost: c.lost };
}

// Files lost by an insertion that goes ahead: all of them, except next to an HTML table: one copy puts one selection on the clipboard in
// several formats, and a spreadsheet range comes as HTML table + text + a PNG rendering of the same cells (not an image of its own).
export function lostFiles(dt) {
  if (!dt?.files?.length) return 0;
  const html = dt.getData('text/html') || '';
  return html && inert(html).content.querySelector('table') ? 0 : dt.files.length;
}

// nothing to insert: no visible text, no leaf node (image, mention, rule) and no table (an empty range is still a table)
export function sliceIsEmpty(slice) {
  let content = false;
  slice.content.descendants((n) => {
    if (content) return false;
    if (n.isText ? !!n.text.trim() : ((n.isLeaf && n.type.name !== 'hardBreak') || n.type.name === 'table')) content = true;
    return !content;
  });
  return !content;
}
