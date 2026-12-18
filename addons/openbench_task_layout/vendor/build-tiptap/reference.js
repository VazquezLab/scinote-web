// SPDX-License-Identifier: MPL-2.0
// Keyboard shortcut quick reference (plan .trial/plans/shortcut-reference/plan-v4.md §5): a native modal <dialog> (inert background,
// Escape via `cancel`), one per page, filled from shortcuts.js for the current context each time it opens. Plain DOM, browser only.
import { referenceGroups, chordParts, t } from './shortcuts.js';

const DIALOG_ID = 'obt-shortcuts';
// (visibility:hidden and an ancestor's display:none both count as invisible; :disabled also covers a disabled <fieldset> ancestor)
const visible = (n) => !!n && n.isConnected && (typeof n.checkVisibility === 'function' ? n.checkVisibility({ visibilityProperty: true }) : n.offsetParent !== null);
const usable = (n) => visible(n) && !(n.matches?.(':disabled')) && n.getAttribute('aria-disabled') !== 'true';
const focused = (n) => { n.focus(); return document.activeElement === n; };

// ctx: { editor(): Editor|null, heading, closePopups(), protocol(): bool, focusBarButton(btn): bool, bar }
export function createReference(ctx) {
  // opened: the record of the dialog shown now ({ via: 'button'|'chord', target, inEditor, editable }). Closing moves it to `closing`
  // (Close button / Escape `cancel`), and the queued `close` event consumes exactly that record: a reopen before the event runs gets
  // its own record, which the old event can neither clear nor act on.
  let dlg = null, opened = null, closing = null;

  function keysCell(keys, sep) {
    const td = document.createElement('td');
    keys.forEach((spec, i) => {
      if (i) td.append(sep);
      const kbd = document.createElement('kbd'); kbd.className = 'obt-ref__chord';
      for (const part of chordParts(spec)) {
        const k = document.createElement('kbd'); k.className = 'obt-ref__key';
        if (part.word) {                              // macOS glyphs / arrows: the glyph is seen, the word is read
          const g = document.createElement('span'); g.setAttribute('aria-hidden', 'true'); g.textContent = part.text;
          const w = document.createElement('span'); w.className = 'obt-sr-only'; w.textContent = part.word;
          k.append(g, w);
        } else k.textContent = part.text;
        kbd.append(k);
      }
      td.append(kbd);
    });
    return td;
  }
  function fill(body, editable) {
    body.textContent = '';
    if (!editable) { const p = document.createElement('p'); p.className = 'obt-ref__note'; p.textContent = t('dialog.viewerNote'); body.append(p); }
    const grid = document.createElement('div'); grid.className = 'obt-ref__grid';
    for (const g of referenceGroups({ editable, protocol: !!ctx.protocol?.() })) {
      const sec = document.createElement('section'); sec.className = 'obt-ref__group'; sec.dataset.group = g.group;
      const h = document.createElement('h3'); h.className = 'obt-ref__h'; h.id = `obt-ref-${g.group}`; h.textContent = g.title;
      const table = document.createElement('table'); table.className = 'obt-ref__table'; table.setAttribute('aria-labelledby', h.id);
      const head = document.createElement('thead'); head.className = 'obt-sr-only';
      const hr = document.createElement('tr');
      for (const c of ['dialog.col.action', 'dialog.col.keys']) { const th = document.createElement('th'); th.scope = 'col'; th.textContent = t(c); hr.append(th); }
      head.append(hr); table.append(head);
      const tbody = document.createElement('tbody');
      for (const r of g.rows) {
        const tr = document.createElement('tr'); tr.dataset.id = r.id;
        const th = document.createElement('th'); th.scope = 'row'; th.textContent = r.label;
        tr.append(th, keysCell(r.keys, r.sep)); tbody.append(tr);
      }
      table.append(tbody); sec.append(h, table); grid.append(sec);
    }
    body.append(grid);
  }
  function build() {
    document.getElementById(DIALOG_ID)?.remove();     // a leftover of an earlier instance on this page
    dlg = document.createElement('dialog');
    dlg.id = DIALOG_ID; dlg.className = 'obt-ref'; dlg.setAttribute('aria-labelledby', `${DIALOG_ID}-title`);
    const header = document.createElement('div'); header.className = 'obt-ref__header';
    const h2 = document.createElement('h2'); h2.id = `${DIALOG_ID}-title`; h2.className = 'obt-ref__title'; h2.textContent = t('dialog.title');
    const close = document.createElement('button'); close.type = 'button'; close.className = 'obt-ref__close btn btn-secondary'; close.textContent = t('dialog.close');
    close.addEventListener('click', () => { closing = opened; opened = null; dlg.close(); });
    header.append(h2, close);
    const body = document.createElement('div'); body.className = 'obt-ref__body'; body.tabIndex = 0;   // the one scroll region (keyboard scrollable)
    body.setAttribute('role', 'region'); body.setAttribute('aria-labelledby', h2.id);
    dlg.append(header, body);
    // Tab / Shift+Tab cycle between the dialog's two stops (Close, the scroll region) instead of leaving for the browser chrome
    dlg.addEventListener('keydown', (e) => {
      if (e.key !== 'Tab') return;
      const stops = [close, body];
      const i = stops.indexOf(document.activeElement);
      e.preventDefault(); stops[(i + (e.shiftKey ? -1 : 1) + stops.length) % stops.length].focus();
    });
    dlg.addEventListener('cancel', () => { closing = opened; opened = null; });   // Escape (runs before the dialog closes)
    dlg.addEventListener('close', returnFocus);
    document.body.append(dlg);
  }
  // §5 close precedence: button open -> that button; chord open in the editor -> the editor (current, y-mapped selection); chord open
  // on another control -> that control (a toolbar button becomes the roving stop again); otherwise, and always after access loss,
  // the Notes heading
  function returnFocus() {
    const o = closing; closing = null;
    if (!o || dlg?.open) return;                      // superseded by a reopen, or already consumed
    const ed = ctx.editor();
    const editableNow = !!ed && !ed.isDestroyed && ed.isEditable;
    const toHeading = () => { const h = ctx.heading; if (h && h.isConnected) { h.tabIndex = -1; h.focus(); } };
    if (o.editable && !editableNow) { toHeading(); return; }           // edit access lost while open
    if (o.via === 'button') { if (!(usable(o.target) && focused(o.target))) toHeading(); return; }
    if (o.inEditor) {
      if (!(editableNow && visible(ed.view.dom))) { toHeading(); return; }
      // ProseMirror's own focus, synchronously (it puts the current, y-mapped selection back into the DOM); Tiptap's focus command would
      // defer to an animation frame, where it could steal focus from a later opening's return target
      ed.view.focus();
      if (!ed.view.hasFocus()) toHeading();
      return;
    }
    if (usable(o.target)) {
      if (ctx.bar?.contains(o.target) && ctx.focusBarButton?.(o.target) && document.activeElement === o.target) return;
      if (focused(o.target)) return;
    }
    toHeading();
  }
  function open(via, target) {
    if (dlg?.open) return;
    closing = null;                                    // a close event still queued for an earlier opening must not act any more
    const ed = ctx.editor();
    const editable = !!ed && !ed.isDestroyed && ed.isEditable;
    // (the text surface itself: a focusable control embedded in the note, e.g. a block's button, is "another control")
    opened = { via, target, inEditor: via === 'chord' && !!ed && !ed.isDestroyed && target === ed.view.dom, editable };
    ctx.closePopups?.();
    if (!dlg || !dlg.isConnected) build();
    fill(dlg.querySelector('.obt-ref__body'), editable);
    dlg.querySelector('.obt-ref__body').scrollTop = 0;
    dlg.showModal();
    dlg.querySelector('.obt-ref__close').focus();
  }
  const destroy = () => { opened = null; closing = null; if (dlg) { try { if (dlg.open) dlg.close(); } catch { /* gone */ } dlg.remove(); dlg = null; } };
  return { open, isOpen: () => !!dlg?.open, destroy, element: () => dlg };
}
