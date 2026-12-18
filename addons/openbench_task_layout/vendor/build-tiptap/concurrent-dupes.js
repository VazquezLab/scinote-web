// SPDX-License-Identifier: MPL-2.0
// Tell an editor when a collaborator's simultaneous edit put the same text right next to its own new block (bugs-codex/
// concurrent-bullet-list-conversion-duplicates-paragraph.md).
// y-prosemirror turns a structural edit (wrap in a list / quote, paragraph <-> heading / code block) into "delete the old block, insert a
// new one". When two people make the same structural edit to the same block before seeing each other's, both new blocks survive the
// merge and the text appears twice. That is a limit of the CRDT mapping (no upstream fix in @tiptap/y-tiptap / y-prosemirror), and removing
// one copy automatically would race with edits made in it meanwhile (silent loss of typed text), so it is NOT resolved automatically:
// both blocks stay visible, and this module tells the people whose edits collided (best effort: e.g. not when one of them already changed
// its copy before the other's arrived; see README "Known limitation").
// Signature in the Yjs history: two sibling element items inserted by different clients with the SAME left and right origins were created
// without either seeing the other (concurrently); if they also hold the same (non-empty) plain text, one of them is this session's own and
// the other one arrived in THIS remote transaction, report it (whatever the two structural edits were: the same list twice, or a bullet
// and a numbered list of the same text). Plain text only: the blocks may still differ (formatting, link targets), hence "review both".
// Read-only: it never changes the document.
import * as Y from 'yjs';

const sameId = (a, b) => (a === null ? b === null : b !== null && a.client === b.client && a.clock === b.clock);
const isElement = (item) => !item.deleted && item.content instanceof Y.ContentType && item.content.type instanceof Y.XmlElement;   // blocks, not Y.XmlText runs
const textOf = (t) => (t instanceof Y.XmlText ? t.toDelta().map((d) => (typeof d.insert === 'string' ? d.insert : '')).join('')
  : t.toArray().map(textOf).join(' '));

// onDuplicate(text): called once per newly detected pair, with the duplicated block's plain text.
export function watchConcurrentDuplicates(ydoc, onDuplicate) {
  const reported = new Set();
  const onAfter = (tr) => {
    if (tr.local) return;                                         // only a remote change can bring in the concurrent twin
    const arrived = (it) => it.id.clock >= (tr.beforeState.get(it.id.client) ?? 0);   // inserted by this transaction
    tr.changed.forEach((_keys, parent) => {
      if (!(parent instanceof Y.XmlFragment)) return;             // (Y.XmlElement extends Y.XmlFragment)
      let prev = null;
      for (let item = parent._start; item; item = item.right) {
        if (item.deleted) continue;
        if (prev && isElement(prev) && isElement(item) && prev.id.client !== item.id.client &&
            (prev.id.client === ydoc.clientID ? arrived(item) : item.id.client === ydoc.clientID && arrived(prev)) &&
            sameId(prev.origin, item.origin) && sameId(prev.rightOrigin, item.rightOrigin)) {
          const text = textOf(item.content.type), key = `${prev.id.client}:${prev.id.clock}|${item.id.client}:${item.id.clock}`;
          if (text.trim() && text === textOf(prev.content.type) && !reported.has(key)) { reported.add(key); onDuplicate(text); }
        }
        prev = item;
      }
    });
  };
  ydoc.on('afterTransaction', onAfter);
  return () => ydoc.off('afterTransaction', onAfter);
}
