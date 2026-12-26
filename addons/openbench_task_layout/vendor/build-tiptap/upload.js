// SPDX-License-Identifier: MPL-2.0
// Images pasted or dropped into Notes (screenshots, "Copy image", image files) are uploaded as task images and inserted as ordinary
// token images. The spot is kept as a Yjs relative position (remote changes replace the whole ProseMirror document, so ProseMirror's
// own position mapping would not survive them); the document is not touched until the file is stored, then ONE exact, insert-only
// step adds the image (nothing is ever deleted, also not a selection). One image per paste / drop.
import { Fragment, Slice } from '@tiptap/pm/model';
import { ReplaceStep } from '@tiptap/pm/transform';
import { ySyncPluginKey, yUndoPluginKey, absolutePositionToRelativePosition, relativePositionToAbsolutePosition } from '@tiptap/y-tiptap';

export const UPLOAD_TYPES = ['image/png', 'image/jpeg', 'image/webp'];
export const MAX_BYTES = 10 * 1024 * 1024;
export const UNSUPPORTED = 'Only PNG, JPEG or WebP images can be pasted or dropped into Notes; nothing was inserted. Attach other files to a protocol step or a result instead.';

// null when the files may be uploaded, else the notice.
export function precheck(files) {
  if (files.length > 1) return 'Paste or drop one image at a time; nothing was inserted.';
  // (an empty or generic declared type - missing OS / drag-source metadata - is left to the server's content check)
  if (files.some((f) => f.type && f.type !== 'application/octet-stream' && !UPLOAD_TYPES.includes(f.type))) return UNSUPPORTED;
  if (files.some((f) => f.size > MAX_BYTES)) return `Images over ${MAX_BYTES / 1024 / 1024} MB cannot be added to Notes; nothing was inserted.`;
  return null;
}

// Uploads one file; resolves with its token or rejects with a user-facing reason.
export async function uploadImage(file, { url, csrf, signal }) {
  const body = new FormData(); body.append('file', file, file.name || 'image');
  let r;
  try {
    r = await fetch(url, { method: 'POST', body, credentials: 'same-origin', headers: { Accept: 'application/json', 'X-CSRF-Token': csrf() },
                           signal: AbortSignal.any([signal, AbortSignal.timeout(60_000)]) });
  } catch (e) { throw new Error(signal.aborted ? 'cancelled' : (e.name === 'TimeoutError' ? 'the upload timed out' : 'no connection')); }
  let j = null; try { j = await r.json(); } catch { /* not JSON */ }
  if (!r.ok || !j?.token) throw new Error(j?.error || (r.status === 413 ? 'the image is too large' : `HTTP ${r.status}`));
  return j.token;
}

const bindingOf = (state) => ySyncPluginKey.getState(state)?.binding;

// The insertion point as a Yjs relative position (null when the editor is not bound to the shared document).
export function anchorAt(state, pos) {
  const b = bindingOf(state);
  return b ? absolutePositionToRelativePosition(pos, b.type, b.mapping) : null;
}

// Where the anchor is now, or null when that place no longer exists.
export function positionOf(state, anchor) {
  const b = bindingOf(state);
  const pos = b && anchor ? relativePositionToAbsolutePosition(b.doc, b.type, anchor, b.mapping) : null;
  return pos == null || pos < 0 || pos > state.doc.content.size ? null : pos;
}

// The content to insert at `pos` under the ONE placement rule (inline images where the parent takes them, else one paragraph of them at a
// block boundary), or null when no image can go there (e.g. inside a code block). Used before uploading and again at insertion.
export function placement(state, pos, tokens = ['x']) {
  const { image, paragraph } = state.schema.nodes;
  const nodes = tokens.map((token) => image.create({ token }));
  const $pos = state.doc.resolve(pos);
  if ($pos.parent.inlineContent && $pos.parent.canReplaceWith($pos.index(), $pos.index(), image)) return Fragment.from(nodes);
  if (!$pos.parent.inlineContent && $pos.parent.canReplaceWith($pos.index(), $pos.index(), paragraph)) return Fragment.from(paragraph.create(null, nodes));
  return null;
}

// Inserts the token images at the anchor with ONE exact step. Returns 'ok', 'gone' (the place no longer exists), 'place' (no image can
// go there) or 'filtered' (the editor did not apply it).
export function insertImages(view, anchor, tokens) {
  const { state } = view;
  const b = bindingOf(state);
  const pos = b && anchor ? relativePositionToAbsolutePosition(b.doc, b.type, anchor, b.mapping) : null;
  if (pos == null || pos < 0 || pos > state.doc.content.size) return 'gone';
  const { image } = state.schema.nodes;
  const content = placement(state, pos, tokens);
  if (!content) return 'place';
  const step = new ReplaceStep(pos, pos, new Slice(content, 0, 0));
  if (step.apply(state.doc).failed) return 'place';
  const count = (doc) => { let n = 0; doc.descendants((x) => { if (x.type === image && tokens.includes(x.attrs.token)) n += 1; }); return n; };
  const before = count(state.doc);
  const undo = yUndoPluginKey.getState(state)?.undoManager;
  undo?.stopCapturing();                              // one undo removes exactly the pasted images
  view.dispatch(state.tr.step(step));
  undo?.stopCapturing();
  return count(view.state.doc) === before + tokens.length ? 'ok' : 'filtered';
}
