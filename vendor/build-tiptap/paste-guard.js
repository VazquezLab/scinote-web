// SPDX-License-Identifier: MPL-2.0
// Pasted / dropped images (bugs-codex/notes-silently-discards-pasted-screenshots.md). Notes keep only task images referenced by token, so a
// screenshot or image file from the clipboard / a drop, an inline data: image or an inline <svg> cannot be inserted. Instead of dropping
// it silently, the editor refuses the whole action when nothing else would be inserted (the note is untouched) and says that images were
// left out when the rest (text, tables, token images) is inserted. Clipboard HTML is only inspected in an unmounted <template>: inert,
// no scripts run and nothing is fetched.
import { TOKEN_FORMAT } from './legacy.js';

// (files: a pasted / dropped file of any type is never inserted either, so the wording covers both)
export const REFUSED = 'Images and files cannot be pasted or dropped into Notes; nothing was inserted. Attach them to a protocol step or a result instead.';
export const LEFT_OUT = 'Images or files were left out: they cannot be pasted or dropped into Notes.';

const DATA_SRC = /^\s*data:/i;
const inert = (html) => { const t = document.createElement('template'); t.innerHTML = html; return t; };
// the images the editor would drop: a data: source (whatever its token: never kept), no usable source at all, an inline <svg> (outermost)
const droppedIn = (root) => [...root.querySelectorAll('img, svg')].filter((n) => (n.localName === 'svg'
  ? !n.parentElement?.closest('svg')
  : DATA_SRC.test(n.getAttribute('src') || '') || (!TOKEN_FORMAT.test(n.getAttribute('data-mce-token') || '') && !(n.getAttribute('src') || '').trim())));

// ProseMirror's transformPastedHTML (every external paste and drop it parses): removes those images, so a malformed token with a data:
// source can never reach the document; returns the HTML unchanged when there is nothing to remove.
export function stripDroppedImages(html) {
  const t = inert(html), dropped = droppedIn(t.content);
  if (!dropped.length) return { html, count: 0 };
  dropped.forEach((n) => n.remove());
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
    r.kept = !!root.querySelector('img[data-mce-token], hr, table') || (!r.files && !!root.querySelector('img'));
    r.table = !!root.querySelector('table');
  }
  return r;
}

// Refused before ProseMirror sees it: (1) on the paths where ProseMirror inserts nothing itself or leaves the paste to the browser (an IME
// composition paste, a drop without a resolvable position: `skipped`), whenever an image would be lost; (2) otherwise when the clipboard /
// drag is ONLY images the editor cannot keep: files (a screenshot, Chrome's "Copy image" = file + <img src=url>, a dropped file) or HTML
// whose only content is dropped images, with no text and no task image / rule.
export function refuseOutright(dt, skipped) {
  if (!dt) return false;
  const c = inspect(dt);
  if (!c.files && !c.lost) return false;
  return skipped || (!c.text && !c.kept);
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
