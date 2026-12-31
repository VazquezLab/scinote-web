// SPDX-License-Identifier: MPL-2.0
// Notes toolbar (plan-v22 1.1-1.8 + plan-v34): the fixed toolbar (the accessible entry point: role=toolbar, one Tab stop, roving focus,
// Alt-F10), the BubbleMenu (pointer shortcut for a text selection), the FloatingMenu "+" (pointer shortcut on an empty top-level line),
// and the menus / choosers they open. All of them call the same handlers (commands.js) and share one popup owner (ui.js).
import { Extension } from '@tiptap/core';
import { TextSelection } from '@tiptap/pm/state';
import BubbleMenu from '@tiptap/extension-bubble-menu';
import FloatingMenu from '@tiptap/extension-floating-menu';
import { createPopupOwner, openMenu, openPanel, buildFilterList } from './ui.js';
import { captureTarget, resolveTarget, resolveInlineQuery, insertBlock, insertTextAt, codeMarkAvailable, linkRange, COLORS, HIGHLIGHTS, SYMBOLS, PLATES } from './commands.js';
import { anchorAt } from './upload.js';
import { structureDialog, timerDialog, alignmentDialog, networkDialog, blockNode, selectionDurations } from './science-views.js';
import { sumDurations, humanDuration } from './blocks.js';
import { ySyncPluginKey, relativePositionToAbsolutePosition } from '@tiptap/y-tiptap';
import { ADDON, displayId, ariaId, t as msg } from './shortcuts.js';

const GONE = 'The place for this insertion changed meanwhile (edited by someone else?); nothing was inserted.';

// Elements + extensions that must exist before the editor is created (BubbleMenu / FloatingMenu take their element at creation).
export function createMenuShells() {
  const bubble = document.createElement('div');
  bubble.className = 'obt-bubble'; bubble.setAttribute('role', 'toolbar'); bubble.setAttribute('aria-label', 'Selection formatting');
  const floating = document.createElement('div');
  floating.className = 'obt-floating';
  const state = { pointer: false, shouldBubble: () => false, shouldFloat: () => false };
  const coarse = typeof matchMedia === 'function' && matchMedia('(pointer: coarse)').matches;
  const extensions = [
    BubbleMenu.configure({ element: bubble, pluginKey: 'obtBubble', updateDelay: 150,
      options: { strategy: 'fixed', placement: coarse ? 'bottom' : 'top', offset: 8, flip: {}, shift: { padding: 8 } },
      shouldShow: (p) => state.shouldBubble(p) }),
    FloatingMenu.configure({ element: floating, pluginKey: 'obtFloat',
      options: { strategy: 'fixed', placement: 'left', offset: 6, flip: {}, shift: { padding: 4 } },
      shouldShow: (p) => state.shouldFloat(p) })
  ];
  return { bubble, floating, state, extensions };
}

export function createToolbar({ editor, bar, shells, live, notice, heading, pickImage, stepLink, inserts, slashClose, onPopup, onHelp, onVisible }) {
  const owner = createPopupOwner();
  { const open = owner.open; owner.open = (popup) => { onPopup?.(); return open(popup); }; }   // e.g. the @ picker closes first
  const say = (t) => { if (live) { live.textContent = ''; setTimeout(() => { live.textContent = t; }, 30); } };
  const editable = () => !!editor && !editor.isDestroyed && editor.isEditable;
  const focusEditor = () => { if (editable()) editor.view.focus(); };
  const rel = (pos) => anchorAt(editor.state, pos);
  const unrel = (r) => {
    const b = ySyncPluginKey.getState(editor.state)?.binding;
    if (!b || !r) return null;
    const pos = relativePositionToAbsolutePosition(b.doc, b.type, r, b.mapping);
    return pos == null || pos < 0 || pos > editor.state.doc.content.size ? null : pos;
  };

  // ---- block commands with a target ------------------------------------------------------------------------------------------------
  const runBlock = (target, kind, arg) => {
    if (!editable()) return;
    const range = resolveTarget(editor, target);
    if (!range) { notice(GONE); return; }
    if (insertBlock(editor, range, kind, arg)) say(`${LABEL[kind] || 'Block'} inserted`);
  };
  const LABEL = { section: 'Section', divider: 'Divider', codeBlock: 'Code block', quote: 'Quote', table: 'Table', plate: 'Well plate',
    critical: 'Critical point', pause: 'Pause point', text: 'Total' };
  // science blocks (plan-v35): a dialog, then ONE insertion at the target captured when the command started
  const SCIENCE_NAMES = { obtStructure: 'Protein structure', obtTimer: 'Timer', obtAlignment: 'Sequence alignment', obtNetwork: 'Network' };
  const science = (type, dialog) => (target, anchor, back) => dialog(scienceCtx, anchor, {}, (attrs) => {
    if (!editable()) return 'Editing is not possible right now; nothing was inserted.';
    const range = resolveTarget(editor, target);
    if (!range) return GONE;
    const node = blockNode(editor.schema, type, type === 'obtNetwork' ? { elements: attrs.elements, lastView: null } : attrs);
    if (!insertBlock(editor, range, 'science', node)) return 'Nothing was inserted.';
    say(`${SCIENCE_NAMES[type]} inserted`);
    return null;
  });
  const scienceCtx = { owner: () => owner, editor: () => editor, canWrite: () => editable(), notice, say };
  const structureChooser = science('obtStructure', structureDialog), timerChooser = science('obtTimer', timerDialog);
  const alignmentChooser = science('obtAlignment', alignmentDialog), networkChooser = science('obtNetwork', networkDialog);
  // Aggregate time: a fixed paragraph after the selection's last top-level block
  // (the total is computed from the selection as it was when the menu opened, like the insertion target: a collaborator's edit while the
  // menu is open can make the editor restore a table cell selection as a plain text selection, which would total only one cell)
  const captureDurations = () => (editor.state.selection.empty ? null : selectionDurations(editor.state, sumDurations));
  function aggregateTime(target, captured = captureDurations()) {
    if (!editable()) return;
    if (!captured) { notice('Select the steps to total first (text with durations such as "5 min", or timer blocks).'); return; }
    const r = captured;
    if (!r.count) { notice('No durations were found in the selection (e.g. "5 min", "1.5 h", "1:30 h", or timer blocks); nothing was inserted.'); return; }
    const day = new Date().toISOString().slice(0, 10);
    const text = `Sum of selected durations: ${humanDuration(r.seconds)} (${r.count} duration${r.count === 1 ? '' : 's'}${r.ranges ? `; ranges count their upper bound` : ''}, computed ${day})`;
    runBlock(target, 'text', text);
  }
  const anchorRect = (el) => (el && el.isConnected ? el.getBoundingClientRect() : (() => { try { const c = editor.view.coordsAtPos(editor.state.selection.from); return { left: c.left, right: c.right, top: c.top, bottom: c.bottom }; } catch { return { left: 16, top: 16, right: 16, bottom: 16 }; } })());
  const done = (back) => (how) => { if (back?.getAttribute('aria-haspopup')) back.setAttribute('aria-expanded', 'false'); if (how === 'escape' || how === 'run' || how === 'tab') { if (back && back.isConnected && back.offsetParent !== null && !back.closest('.obt-bubble, .obt-floating') && how !== 'run') back.focus(); else focusEditor(); } };

  // choosers -----------------------------------------------------------------------------------------------------------------------
  function tableChooser(target, anchor, back) {
    openPanel(owner, { anchor, label: 'Insert table', onDone: done(back), build: (body, close) => {
      const presets = document.createElement('div'); presets.className = 'obt-panel__row';
      const mk = (r, c) => { const b = document.createElement('button'); b.type = 'button'; b.className = 'obt-panel__btn'; b.textContent = `${r}×${c}`; b.setAttribute('aria-label', `${r} rows by ${c} columns`);
        b.addEventListener('click', () => { close('run'); runBlock(target, 'table', { rows: r, cols: c, header: header.checked }); }); return b; };
      presets.append(mk(2, 2), mk(3, 3), mk(4, 4), mk(6, 4));
      const num = (lbl, v, max) => { const l = document.createElement('label'); l.className = 'obt-panel__field'; l.textContent = lbl;
        const i = document.createElement('input'); i.type = 'number'; i.min = '1'; i.max = String(max); i.value = String(v); i.inputMode = 'numeric'; l.append(i); return [l, i]; };
      const [rl, rows] = num('Rows', 3, 30), [cl, cols] = num('Columns', 3, 12);
      const hl = document.createElement('label'); hl.className = 'obt-panel__check'; const header = document.createElement('input'); header.type = 'checkbox'; header.checked = true; hl.append(header, ' Header row');
      const go = document.createElement('button'); go.type = 'button'; go.className = 'obt-panel__btn obt-panel__btn--primary'; go.textContent = 'Insert';
      const commit = () => {
        const r = Math.max(1, Math.min(30, parseInt(rows.value, 10) || 0)), c = Math.max(1, Math.min(12, parseInt(cols.value, 10) || 0));
        close('run'); runBlock(target, 'table', { rows: r, cols: c, header: header.checked });
      };
      go.addEventListener('click', commit);
      [rows, cols].forEach((i) => i.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); commit(); } }));
      body.append(presets, rl, cl, hl, go);
      return presets.firstChild;
    } });
  }
  function plateChooser(target, anchor, back) {
    openPanel(owner, { anchor, label: 'Insert well plate', onDone: done(back), build: (body, close) => {
      const row = document.createElement('div'); row.className = 'obt-panel__row';
      for (const [w, r, c] of PLATES) {
        const b = document.createElement('button'); b.type = 'button'; b.className = 'obt-panel__btn'; b.textContent = `${w}`;
        b.setAttribute('aria-label', `${w}-well plate (${r} rows, ${c} columns)`);
        b.addEventListener('click', () => { close('run'); runBlock(target, 'plate', w); });
        row.append(b);
      }
      const note = document.createElement('p'); note.className = 'obt-panel__note'; note.textContent = 'A table with row letters and column numbers; wells take text and @mentions.';
      body.append(row, note);
      return row.children[4];
    } });
  }
  function symbolChooser(target, anchor, back) {
    openPanel(owner, { anchor, label: 'Insert symbol', onDone: done(back), build: (body, close) => buildFilterList(body, {
      options: SYMBOLS.map(([label, name]) => ({ label, name })), placeholder: 'Filter symbols', live,
      pick: (o) => { close('run'); if (!insertTextAt(editor, target, o.label)) notice(GONE); else say(`${o.name} inserted`); }
    }) });
  }
  function linkPopover(anchor, back) {
    const r = linkRange(editor.state);
    if (!r || !editable()) { notice('Select unlinked text or a single link first.'); return; }
    const snap = JSON.stringify(editor.state.doc.slice(r.from, r.to).content.toJSON());
    const from = rel(r.from), to = rel(r.to);
    openPanel(owner, { anchor, label: r.href ? 'Edit link' : 'Add link', onDone: done(back), build: (body, close) => {
      const l = document.createElement('label'); l.className = 'obt-panel__field'; l.textContent = 'URL';
      const i = document.createElement('input'); i.type = 'url'; i.value = r.href || 'https://'; i.spellcheck = false; l.append(i);
      const err = document.createElement('p'); err.className = 'obt-panel__err'; err.setAttribute('role', 'alert');
      const apply = document.createElement('button'); apply.type = 'button'; apply.className = 'obt-panel__btn obt-panel__btn--primary'; apply.textContent = 'Apply';
      const commit = (href) => {
        if (!editable()) { close('closed'); return; }
        const a = unrel(from), b = unrel(to);
        if (a == null || b == null || b <= a || JSON.stringify(editor.state.doc.slice(a, b).content.toJSON()) !== snap) {
          close('run'); notice('The text changed while you were editing the link; select it again.'); return;
        }
        const link = editor.schema.marks.link;
        const tr = editor.state.tr.removeMark(a, b, link);
        if (href) tr.addMark(a, b, link.create({ href }));
        editor.view.dispatch(tr); close('run'); focusEditor(); say(href ? 'Link applied' : 'Link removed');
      };
      apply.addEventListener('click', () => {
        const v = i.value.trim();
        if (!/^(https?:\/\/[^\s]+|mailto:[^\s]+)$/i.test(v)) { err.textContent = 'Enter an http(s):// or mailto: address.'; i.focus(); return; }
        commit(v);
      });
      i.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); apply.click(); } });
      body.append(l, err, apply);
      if (r.href) { const rm = document.createElement('button'); rm.type = 'button'; rm.className = 'obt-panel__btn'; rm.textContent = 'Remove link'; rm.addEventListener('click', () => commit(null)); body.append(rm); }
      return i;
    } });
  }

  // ---- menus ---------------------------------------------------------------------------------------------------------------------
  const LATER = '— coming later';
  const soon = (label) => ({ label, hint: LATER, disabled: true, title: 'Not available yet' });
  function insertItems(target, anchor, back) {
    return [
      { label: 'Section', sc: 'section', run: () => runBlock(target, 'section') },
      { label: 'Table…', run: () => tableChooser(target, anchor, back) },
      { label: 'Well plate…', run: () => plateChooser(target, anchor, back) },
      { label: 'Insert image…', run: () => pickImage(target) },
      { label: 'Protocol step link…', run: () => stepLink(target, anchor) },
      { label: 'Code block', sc: 'codeBlock', run: () => runBlock(target, 'codeBlock') },
      { label: 'Symbol…', sc: 'symbol', run: () => symbolChooser(target.kind === 'after' ? { kind: 'at', rel: rel(editor.state.selection.to) } : target, anchor, back) },
      { label: 'Quote', run: () => runBlock(target, 'quote') },
      { label: 'Divider', run: () => runBlock(target, 'divider') },
      { separator: true },
      { label: 'Timer…', run: () => timerChooser(target, anchor, back) },
      { label: 'Protein structure…', run: () => structureChooser(target, anchor, back) },
      { label: 'Sequence alignment…', run: () => alignmentChooser(target, anchor, back) },
      { label: 'Network / pathway…', run: () => networkChooser(target, anchor, back) },
      { separator: true },
      { label: 'Attachment (file)…', run: () => inserts.attachment(target) },
      { label: 'Insert template…', run: () => inserts.insertTemplate(target, anchor) },
      { label: 'Save selection as template…', run: () => inserts.saveTemplate(target, anchor) },
      { label: 'Saved search…', run: () => inserts.savedSearch(target, anchor) },
      { label: 'Mixture prep table', run: () => runBlock(target, 'mixture') },
      { label: 'Lookup table…', run: () => inserts.lookup(target, anchor) },
      soon('Registration table')
    ];
  }
  // block scope: offered only when the caret is in a top-level block (not inside a table cell, list item, quote or another callout)
  const topLevel = () => editor.state.selection.$from.depth <= 1 && editor.state.selection.$to.depth <= 1;
  const scoped = (label, kind, target) => (topLevel() ? { label, run: () => runBlock(target, kind) }
    : { label, disabled: true, hint: '— not inside lists, tables, quotes or callouts', title: 'Place the cursor in a top-level paragraph' });
  const moreItems = (target, durations = captureDurations()) => [
    scoped('Critical point', 'critical', target),
    scoped('Pause point', 'pause', target),
    { label: 'Aggregate time', run: () => aggregateTime(target, durations), title: 'Sum the durations in the selection and insert the total as text' }
  ];
  function headingItems() {
    const level = [1, 2, 3].find((l) => editor.isActive('heading', { level: l })) || 0;
    const set = (l) => () => { if (!editable()) return; const c = editor.chain().focus(); (l ? c.setHeading({ level: l }) : c.setParagraph()).run(); };
    return [['Normal text', 0], ['Heading 1', 1], ['Heading 2', 2], ['Heading 3', 3]].map(([label, l]) => ({ label, role: 'menuitemradio', checked: level === l,
      sc: l ? `h${l}` : 'paragraph', run: set(l) }));
  }
  function colorItems() {
    const a = editor.getAttributes('textStyle');
    return [{ group: 'Text colour' }, ...COLORS.map(([label, c]) => ({ label, role: 'menuitemradio', checked: (a.color || null) === c, swatch: c ? `background:${c}` : 'background:#fff;border:1px solid #9ca3af',
      run: () => editable() && (c ? editor.chain().focus().setColor(c).run() : editor.chain().focus().unsetColor().run()) })),
    { group: 'Highlight' }, ...HIGHLIGHTS.map(([label, c]) => ({ label: `${label} highlight`, role: 'menuitemradio', checked: (a.backgroundColor || null) === c, swatch: c ? `background:${c}` : 'background:#fff;border:1px solid #9ca3af',
      run: () => editable() && (c ? editor.chain().focus().setBackgroundColor(c).run() : editor.chain().focus().unsetBackgroundColor().run()) }))];
  }
  const menu = (label, items, anchor, back) => openMenu(owner, { anchor, label, items, onDone: done(back) });

  // ---- buttons (shared definitions for the fixed bar and the bubble) -------------------------------------------------------------
  const markBtn = (name, text, label, sc, toggle, extra = {}) => ({ name, text, label, sc, run: () => editable() && toggle(), pressed: () => editor.isActive(name), ...extra });
  const B = {
    insert: { name: 'insert', text: 'Insert', label: 'Insert', menu: true, run: (btn) => { const t = captureTarget(editor); menu('Insert', insertItems(t, btn, btn), btn, btn); } },
    heading: { name: 'heading', text: 'H', label: 'Text style', menu: true, run: (btn) => menu('Text style', headingItems(), btn, btn),
      dynLabel: () => { const l = [1, 2, 3, 4, 5, 6].find((x) => editor.isActive('heading', { level: x })); return `Text style: ${l ? `Heading ${l}` : 'Normal text'}`; } },
    bold: markBtn('bold', 'B', 'Bold', 'bold', () => editor.chain().focus().toggleBold().run()),
    italic: markBtn('italic', 'I', 'Italic', 'italic', () => editor.chain().focus().toggleItalic().run()),
    underline: markBtn('underline', 'U', 'Underline', 'underline', () => editor.chain().focus().toggleUnderline().run()),
    strike: markBtn('strike', 'S', 'Strikethrough', 'strike', () => editor.chain().focus().toggleStrike().run()),
    link: { name: 'link', text: '🔗', label: 'Link', sc: 'link', run: (btn) => linkPopover(btn, btn), pressed: () => editor.isActive('link'), available: () => !!linkRange(editor.state),
      unavailableTitle: 'Select unlinked text or a single link' },
    code: markBtn('code', '</>', 'Inline code', 'code', () => codeMarkAvailable(editor.state) && editor.chain().focus().toggleCode().run(),
      { available: () => codeMarkAvailable(editor.state), unavailableTitle: 'Inline code would remove formatting or items here' }),
    color: { name: 'color', text: 'A', label: 'Text colour and highlight', menu: true, run: (btn) => menu('Text colour and highlight', colorItems(), btn, btn) },
    sub: markBtn('subscript', 'X₁', 'Subscript', 'subscript', () => editor.chain().focus().toggleSubscript().run()),
    sup: markBtn('superscript', 'X¹', 'Superscript', 'superscript', () => editor.chain().focus().toggleSuperscript().run()),
    bullet: { name: 'bulletList', text: '•', label: 'Bulleted list', sc: 'bulletList', run: () => editable() && editor.chain().focus().toggleBulletList().run(), pressed: () => editor.isActive('bulletList'), available: () => editor.can().toggleBulletList() },
    ordered: { name: 'orderedList', text: '1.', label: 'Numbered list', sc: 'orderedList', run: () => editable() && editor.chain().focus().toggleOrderedList().run(), pressed: () => editor.isActive('orderedList'), available: () => editor.can().toggleOrderedList() },
    task: { name: 'taskList', text: '☑', label: 'Checklist', sc: 'taskList', run: () => editable() && editor.chain().focus().toggleTaskList().run(), pressed: () => editor.isActive('taskList'), available: () => editor.can().toggleTaskList() },
    more: { name: 'more', text: 'More', label: 'More blocks', menu: true, run: (btn) => { const t = captureTarget(editor); menu('More blocks', moreItems(t), btn, btn); } },
    undo: { name: 'undo', text: '↶', label: 'Undo', sc: 'undo', run: () => editable() && editor.chain().focus().undo().run(), available: () => editor.can().undo() },
    redo: { name: 'redo', text: '↷', label: 'Redo', sc: 'redo', run: () => editable() && editor.chain().focus().redo().run(), available: () => editor.can().redo() },
    help: { name: 'help', text: '?', label: msg('dialog.open'), sc: 'reference', dialog: true, run: (btn) => onHelp?.(btn) }
  };
  const titleOf = (def) => (def.sc ? `${def.label} (${displayId(def.sc)})` : def.label);
  const makeButton = (def, inBubble) => {
    const b = document.createElement('button');
    b.type = 'button'; b.className = `obt-tb__btn obt-tb__btn--${def.name}${def.menu ? ' obt-tb__btn--menu' : ''}`; b.dataset.cmd = def.name;
    const t = document.createElement('span'); t.setAttribute('aria-hidden', 'true'); t.textContent = def.text; b.append(t);
    if (def.menu) { b.setAttribute('aria-haspopup', 'menu'); b.setAttribute('aria-expanded', 'false'); const caret = document.createElement('span'); caret.className = 'obt-tb__caret'; caret.setAttribute('aria-hidden', 'true'); caret.textContent = '▾'; b.append(caret); }
    b.setAttribute('aria-label', def.label);
    if (def.dialog) b.setAttribute('aria-haspopup', 'dialog');
    b.title = titleOf(def);
    if (def.sc) b.setAttribute('aria-keyshortcuts', ariaId(def.sc));
    if (def.pressed) b.setAttribute('aria-pressed', 'false');
    b.tabIndex = -1;
    b.addEventListener('pointerdown', (e) => e.preventDefault());   // keeps the editor selection (mouse, touch, pen)
    b.addEventListener('click', () => {
      if (b.getAttribute('aria-disabled') === 'true') { notice(b.title); return; }
      if (def.menu) { b.setAttribute('aria-expanded', 'true'); def.run(b); if (!owner.isOpen()) b.setAttribute('aria-expanded', 'false'); return; }
      def.run(b);
    });
    return b;
  };

  // ---- fixed toolbar -------------------------------------------------------------------------------------------------------------
  bar.textContent = '';
  bar.setAttribute('role', 'toolbar'); bar.setAttribute('aria-label', 'Formatting'); bar.classList.add('obt-tb');
  if (editor.view.dom.id) bar.setAttribute('aria-controls', editor.view.dom.id);
  const layout = [['insert', 'heading'], ['bold', 'italic', 'underline', 'strike'], ['link', 'code', 'color'], ['sub', 'sup'], ['bullet', 'ordered', 'task'], ['more'], ['undo', 'redo', 'help']];
  const barButtons = [];
  layout.forEach((group, gi) => {
    const g = document.createElement('div'); g.className = `obt-tb__group${gi === layout.length - 1 ? ' obt-tb__group--end' : ''}`; g.setAttribute('role', 'group');
    for (const name of group) { const b = makeButton(B[name], false); g.append(b); barButtons.push([b, B[name]]); }
    bar.append(g);
  });
  let rove = 0;
  const setRove = (i) => { rove = (i + barButtons.length) % barButtons.length; barButtons.forEach(([b], n) => { b.tabIndex = n === rove ? 0 : -1; }); };
  setRove(0);
  bar.addEventListener('keydown', (e) => {
    const i = barButtons.findIndex(([b]) => b === document.activeElement);
    if (i < 0) return;
    const move = (n) => { e.preventDefault(); setRove(n); barButtons[rove][0].focus(); };
    if (e.key === 'ArrowRight') move(i + 1);
    else if (e.key === 'ArrowLeft') move(i - 1);
    else if (e.key === 'Home') move(0);
    else if (e.key === 'End') move(barButtons.length - 1);
    else if (e.key === 'Escape') { e.preventDefault(); focusEditor(); }
    else if ((e.key === 'ArrowDown' || e.key === ' ' || e.key === 'Enter') && barButtons[i][1].menu) { e.preventDefault(); barButtons[i][0].click(); }
  });
  // (focus return from the shortcut reference: a bar button becomes the roving Tab stop again)
  const focusButton = (btn) => { const i = barButtons.findIndex(([b]) => b === btn); if (i < 0) return false; setRove(i); btn.focus(); return true; };
  bar.addEventListener('focusin', (e) => { const i = barButtons.findIndex(([b]) => b === e.target); if (i >= 0) setRove(i); });

  // ---- bubble + floating -------------------------------------------------------------------------------------------------------------
  const { bubble, floating, state: shellState } = shells;
  bubble.textContent = '';
  const bubbleButtons = ['bold', 'italic', 'underline', 'strike', 'link', 'code', 'color', 'sub', 'sup'].map((n) => { const b = makeButton(B[n], true); bubble.append(b); return [b, B[n]]; });
  bubble.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.preventDefault(); focusEditor(); } });
  floating.textContent = '';
  const plus = document.createElement('button');
  plus.type = 'button'; plus.className = 'obt-floating__plus'; plus.setAttribute('aria-label', 'Insert block'); plus.title = 'Insert block (or type /)';
  plus.setAttribute('aria-haspopup', 'menu'); plus.tabIndex = -1; plus.textContent = '+';
  plus.addEventListener('pointerdown', (e) => e.preventDefault());
  plus.addEventListener('click', () => {
    if (!editable()) return;
    const { $from } = editor.state.selection;
    if ($from.depth !== 1 || $from.parent.type.name !== 'paragraph' || $from.parent.content.size) return;
    const target = captureTarget(editor, { kind: 'replace', from: $from.before(1), text: '' });
    const r = plus.getBoundingClientRect();
    const working = insertItems(target, r, null).filter((it) => !it.separator && !it.disabled);
    menu('Insert block', [...working.slice(0, 8), { separator: true }, ...working.slice(8), { separator: true }, ...moreItems(target).slice(0, 2)], r, null);
  });
  plus.addEventListener('keydown', (e) => { if (e.key === 'Escape') { e.preventDefault(); focusEditor(); } });
  floating.append(plus);
  // Tiptap's plugins set tabIndex = 0 on their containers once, at creation: these shortcuts are not in the Tab sequence
  bubble.tabIndex = -1; floating.tabIndex = -1;
  // the bubble appears only for a selection made with the pointer (a keyboard selection never pops it over the text)
  const dom = editor.view.dom;
  const onPointer = () => { shellState.pointer = true; };
  const onKey = (e) => { if (!['Shift', 'Control', 'Meta', 'Alt'].includes(e.key)) shellState.pointer = false; if (e.shiftKey && e.key.startsWith('Arrow')) shellState.pointer = false; };
  dom.addEventListener('pointerdown', onPointer); dom.addEventListener('keydown', onKey);
  let visible = false;
  shellState.shouldBubble = ({ state, view, from, to }) => {
    if (!visible || !editable() || !shellState.pointer || state.selection.empty || !(state.selection instanceof TextSelection)) return false;
    if (!(view.hasFocus() || bubble.contains(document.activeElement))) return false;
    if (state.selection.$from.parent.type.spec.code || !state.doc.textBetween(from, to).length) return false;
    return true;
  };
  shellState.shouldFloat = ({ state, view }) => {
    if (!visible || !editable() || !view.hasFocus()) return false;
    const { $from, empty } = state.selection;
    return empty && $from.depth === 1 && $from.parent.type.name === 'paragraph' && $from.parent.content.size === 0;
  };

  // ---- state rendering ---------------------------------------------------------------------------------------------------------------
  let raf = 0;
  const paint = () => {
    raf = 0;
    if (!editor || editor.isDestroyed) return;
    for (const [b, def] of [...barButtons, ...bubbleButtons]) {
      if (def.pressed) b.setAttribute('aria-pressed', String(!!def.pressed()));
      const avail = def.available ? !!def.available() : true;
      if (avail) { b.removeAttribute('aria-disabled'); b.title = titleOf(def); }
      else { b.setAttribute('aria-disabled', 'true'); b.title = def.unavailableTitle || `${def.label} (not available here)`; }
      if (def.dynLabel) b.setAttribute('aria-label', def.dynLabel());
    }
    const h = barButtons.find(([, d]) => d.name === 'heading')?.[0];
    if (h) { const l = [1, 2, 3, 4, 5, 6].find((x) => editor.isActive('heading', { level: x })); h.firstChild.textContent = l ? `H${l}` : 'H'; }
  };
  const schedule = () => { if (!raf) raf = requestAnimationFrame(paint); };
  editor.on('transaction', schedule); editor.on('selectionUpdate', schedule); editor.on('focus', schedule);
  // sticky only while the bar fits on one row (a wrapped bar scrolls away with the content); scroll padding keeps the caret visible
  const ro = typeof ResizeObserver === 'function' ? new ResizeObserver(() => {
    const oneRow = bar.scrollHeight <= 48;
    bar.classList.toggle('obt-tb--sticky', oneRow);
    const sc = bar.closest('.obt-notes__body');
    if (sc) sc.style.scrollPaddingTop = oneRow ? `${bar.offsetHeight + 8}px` : '';
  }) : null;
  ro?.observe(bar);

  // ---- the add-on's keyboard shortcuts, keyed by the ADDON ids of shortcuts.js (this instance's handlers; keys live in shortcuts.js) ---
  const handlers = {
    toolbarFocus: () => { if (!visible) return false; setRove(rove); barButtons[rove][0].focus(); return true; },
    code: () => { if (codeMarkAvailable(editor.state)) editor.chain().focus().toggleCode().run(); else notice('Inline code would remove formatting or items here; nothing changed.'); return true; },
    codeBlock: () => { if (editable()) runBlock(captureTarget(editor), 'codeBlock'); return true; },
    link: () => { if (editable()) linkPopover(anchorRect(null), null); return true; },
    section: () => { if (editable()) runBlock(captureTarget(editor), 'section'); return true; },
    symbol: () => { if (editable() && !editor.state.selection.$from.parent.type.spec.code) symbolChooser({ kind: 'at', rel: rel(editor.state.selection.to) }, anchorRect(null), null); return true; }
  };

  // ---- visibility: only while editable; on hide every popup closes, focus never falls to the page -------------------------------------
  function setVisible(on) {
    if (visible === on) { if (!on) closeAll('hidden'); return; }
    visible = on;
    if (!on) closeAll('hidden');
    bar.hidden = !on;
    onVisible?.(on);
    schedule();
  }
  function closeAll(reason) {
    const active = document.activeElement;
    const inside = active && (owner.contains(active) || bar.contains(active) || bubble.contains(active) || floating.contains(active));
    if (inside && heading) { heading.tabIndex = -1; heading.focus(); }
    owner.closeAll(reason);
    slashClose?.();
    try { editor.view.dispatch(editor.state.tr.setMeta('obtBubble', 'hide').setMeta('obtFloat', 'hide')); } catch { /* destroyed */ }
  }
  const destroy = () => { closeAll('teardown'); ro?.disconnect(); cancelAnimationFrame(raf); dom.removeEventListener('pointerdown', onPointer); dom.removeEventListener('keydown', onKey); };
  return { owner, setVisible, closeAll, destroy, handlers, focusButton, isVisible: () => visible, runBlock, insertItems, tableChooser, plateChooser, symbolChooser, say,
    structureChooser, timerChooser, alignmentChooser, networkChooser, aggregateTime,
    blockRun: (target, kind, arg) => runBlock(target, kind, arg) };
}

// The add-on's keyboard shortcuts as an extension: exactly the ADDON keys of shortcuts.js, each dispatched to the handler of the same id
// of THIS editor's toolbar (holder.handlers, filled in once the toolbar exists; one holder per editor instance).
export function shortcutExtension(holder) {
  return Extension.create({
    name: 'obtToolbarShortcuts',
    priority: 1000,
    addKeyboardShortcuts() {
      return Object.fromEntries(ADDON.flatMap(({ id, keys }) => keys.map((key) => [key, () => (holder.handlers?.[id] ? holder.handlers[id]() : false)])));
    }
  });
}
