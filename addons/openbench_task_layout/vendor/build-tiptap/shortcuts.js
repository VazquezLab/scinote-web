// SPDX-License-Identifier: MPL-2.0
// Keyboard shortcuts of the Notes editor: THE single source (plan .trial/plans/shortcut-reference/plan-v4.md). Toolbar titles,
// aria-keyshortcuts, menu <kbd> labels, the add-on's own keymap and the quick-reference dialog are all derived from these tables, so a key
// cannot be shown in one place and bound differently in another. Pure data + formatting: no DOM, no callbacks (each editor instance
// dispatches the ADDON ids to its own toolbar handlers), so the node unit test (test/shortcuts_registry_unit.mjs) can import it.
// Key syntax is ProseMirror's ("Mod-Shift-s": Mod = Command on macOS, Control elsewhere).

// The reference's opener: the ONLY definition of the chord (matcher, reference row, button title and aria-keyshortcuts use it).
export const OPENER = Object.freeze({ id: 'reference', keys: Object.freeze(['Alt-Shift-k']), when: 'any' });

// The add-on's own bindings (registered by toolbar.js shortcutExtension; handlers per toolbar instance, keyed by id).
export const ADDON = Object.freeze([
  { id: 'toolbarFocus', keys: ['Alt-F10'] },
  { id: 'code', keys: ['Mod-e'] },               // guarded: refuses where it would remove formatting or items (shadows Tiptap's Mod-e)
  { id: 'codeBlock', keys: ['Mod-Alt-c'] },      // insert-only, BELOW the current block (shadows Tiptap's toggle)
  { id: 'link', keys: ['Mod-k'] },
  { id: 'section', keys: ['Mod-\\'] },
  { id: 'symbol', keys: ['Mod-;'] }
].map((e) => Object.freeze({ ...e, keys: Object.freeze([...e.keys]) })));

// Documented upstream bindings of the pinned Tiptap 3.35.1 extensions (ext = the extension's name). The unit test checks that every
// key listed here is still declared by that extension; keys declared but not listed are reported (non-failing) after an upgrade.
export const UPSTREAM = Object.freeze([
  { id: 'bold', ext: 'bold', keys: ['Mod-b'] },
  { id: 'italic', ext: 'italic', keys: ['Mod-i'] },
  { id: 'underline', ext: 'underline', keys: ['Mod-u'] },
  { id: 'strike', ext: 'strike', keys: ['Mod-Shift-s'] },
  { id: 'subscript', ext: 'subscript', keys: ['Mod-,'] },
  { id: 'superscript', ext: 'superscript', keys: ['Mod-.'] },
  { id: 'paragraph', ext: 'paragraph', keys: ['Mod-Alt-0'] },
  { id: 'h1', ext: 'heading', keys: ['Mod-Alt-1'] },
  { id: 'h2', ext: 'heading', keys: ['Mod-Alt-2'] },
  { id: 'h3', ext: 'heading', keys: ['Mod-Alt-3'] },
  { id: 'h456', ext: 'heading', keys: ['Mod-Alt-4', 'Mod-Alt-5', 'Mod-Alt-6'], sep: ' / ' },
  { id: 'bulletList', ext: 'bulletList', keys: ['Mod-Shift-8'] },
  { id: 'orderedList', ext: 'orderedList', keys: ['Mod-Shift-7'] },
  { id: 'taskList', ext: 'taskList', keys: ['Mod-Shift-9'] },
  { id: 'blockquote', ext: 'blockquote', keys: ['Mod-Shift-b'] },
  { id: 'alignLeft', ext: 'textAlign', keys: ['Mod-Shift-l'] },
  { id: 'alignCenter', ext: 'textAlign', keys: ['Mod-Shift-e'] },
  { id: 'alignRight', ext: 'textAlign', keys: ['Mod-Shift-r'] },
  { id: 'alignJustify', ext: 'textAlign', keys: ['Mod-Shift-j'] },
  { id: 'hardBreak', ext: 'hardBreak', keys: ['Shift-Enter'] },
  { id: 'listIndent', ext: 'listItem', keys: ['Tab', 'Shift-Tab'], sep: ' / ' },
  { id: 'tableTab', ext: 'table', keys: ['Tab', 'Shift-Tab'], sep: ' / ' },
  { id: 'undo', ext: 'collaboration', keys: ['Mod-z'] },
  { id: 'redo', ext: 'collaboration', keys: ['Mod-Shift-z', 'Mod-y'] }
].map((e) => Object.freeze({ ...e, keys: Object.freeze([...e.keys]) })));

// Curated, non-keymap entries (handled by the toolbar / "/" / "@" code or by the dialog itself).
export const UI = Object.freeze([
  { id: 'slash', keys: ['/'] },
  { id: 'mention', keys: ['@'] },
  { id: 'toolbarArrows', keys: ['ArrowLeft', 'ArrowRight', 'Home', 'End'], sep: ' / ' },
  { id: 'toolbarEscape', keys: ['Escape'] },
  { id: 'referenceClose', keys: ['Escape'], when: 'any' },
  { id: 'protocolHelp', keys: ['Alt-0'], when: 'any', context: 'protocol' }
].map((e) => Object.freeze({ ...e, keys: Object.freeze([...e.keys]) })));

// The reference's content: groups in order, rows by id (a group without rows for the current context is not rendered).
export const REFERENCE = Object.freeze([
  { group: 'formatting', rows: ['bold', 'italic', 'underline', 'strike', 'code', 'subscript', 'superscript', 'link'] },
  { group: 'text', rows: ['paragraph', 'h1', 'h2', 'h3', 'h456', 'bulletList', 'orderedList', 'taskList', 'blockquote',
    'alignLeft', 'alignCenter', 'alignRight', 'alignJustify', 'hardBreak', 'listIndent', 'tableTab'] },
  { group: 'insert', rows: ['section', 'codeBlock', 'symbol', 'slash', 'mention'] },
  { group: 'editing', rows: ['undo', 'redo'] },
  { group: 'navigation', rows: ['toolbarFocus', 'toolbarArrows', 'toolbarEscape', 'reference', 'referenceClose'] },
  { group: 'protocol', rows: ['protocolHelp'] }
].map((g) => Object.freeze({ ...g, rows: Object.freeze([...g.rows]) })));

// All visible text (English now; one table so a translation replaces only this).
export const MESSAGES = Object.freeze({
  'dialog.title': 'Keyboard shortcuts', 'dialog.close': 'Close', 'dialog.open': 'Keyboard shortcuts',
  'dialog.viewerNote': 'Editing shortcuts appear when you can edit these notes.',
  'dialog.col.action': 'Action', 'dialog.col.keys': 'Keys',
  'group.formatting': 'Formatting', 'group.text': 'Text and blocks', 'group.insert': 'Insert', 'group.editing': 'Editing',
  'group.navigation': 'Navigation', 'group.protocol': 'Protocol steps',
  bold: 'Bold', italic: 'Italic', underline: 'Underline', strike: 'Strikethrough', code: 'Inline code', subscript: 'Subscript',
  superscript: 'Superscript', link: 'Link',
  paragraph: 'Normal text', h1: 'Heading 1', h2: 'Heading 2', h3: 'Heading 3', h456: 'Heading 4 / 5 / 6',
  bulletList: 'Bulleted list', orderedList: 'Numbered list', taskList: 'Checklist', blockquote: 'Quote',
  alignLeft: 'Align left', alignCenter: 'Align center', alignRight: 'Align right', alignJustify: 'Justify', hardBreak: 'Line break',
  listIndent: 'In a list: indent / outdent the item', tableTab: 'In a table: next / previous cell',
  section: 'Section', codeBlock: 'Code block (inserted below)', symbol: 'Symbol',
  slash: 'Command list (incl. Critical / Pause points), at the start of a line or after a space',
  mention: 'Mention a person, item or task',
  undo: 'Undo', redo: 'Redo',
  toolbarFocus: 'Move to the toolbar', toolbarArrows: 'In the toolbar: previous / next / first / last button',
  toolbarEscape: 'In the toolbar: back to the text', reference: 'Show this reference', referenceClose: 'Close this reference',
  protocolHelp: "In a step's text editor: that editor's own keyboard help",
  'key.Mod': 'Ctrl', 'key.Ctrl': 'Ctrl', 'key.Alt': 'Alt', 'key.Shift': 'Shift', 'key.Enter': 'Enter', 'key.Tab': 'Tab', 'key.Escape': 'Esc',
  'key.ArrowLeft': '←', 'key.ArrowRight': '→', 'key.ArrowUp': '↑', 'key.ArrowDown': '↓', 'key.Home': 'Home', 'key.End': 'End',
  'key.or': ' or ',
  // macOS: the glyph is shown (aria-hidden), the word is read
  'mac.Mod': 'Command', 'mac.Ctrl': 'Control', 'mac.Alt': 'Option', 'mac.Shift': 'Shift',
  'word.ArrowLeft': 'Left arrow', 'word.ArrowRight': 'Right arrow', 'word.ArrowUp': 'Up arrow', 'word.ArrowDown': 'Down arrow'
});
export const t = (id) => MESSAGES[id] ?? id;

export const IS_MAC = typeof navigator !== 'undefined' && /Mac|iPhone|iPad/.test(navigator.platform || '');
const MAC_GLYPH = { Mod: '⌘', Ctrl: '⌃', Alt: '⌥', Shift: '⇧' };
const MODS = ['Mod', 'Ctrl', 'Alt', 'Shift'];

const ALL = new Map([...ADDON, ...UPSTREAM, ...UI, OPENER].map((e) => [e.id, e]));
export const entry = (id) => ALL.get(id) || null;
export const keysOf = (id) => entry(id)?.keys || [];

// "Shift-Mod-z" -> { mods: Set(['Mod','Shift']), key: 'z' } (ProseMirror accepts modifiers in any order; "Cmd"/"Meta" = Mod here)
export function parse(spec) {
  const parts = spec.split(/-(?!$)/);
  let key = parts.pop();
  if (key === '') key = '-';
  const mods = new Set(parts.map((m) => (/^(cmd|meta|m)$/i.test(m) ? 'Mod' : /^(a|alt)$/i.test(m) ? 'Alt' : /^(c|ctrl|control)$/i.test(m) ? 'Ctrl' : /^(s|shift)$/i.test(m) ? 'Shift' : m)));
  return { mods, key };
}
// canonical form (modifiers in a fixed order, a single letter lower-cased) for comparisons
export function normalize(spec) {
  const { mods, key } = parse(spec);
  return [...MODS.filter((m) => mods.has(m)), key.length === 1 ? key.toLowerCase() : key].join('-');
}
const keyName = (key) => (key.length === 1 ? key.toUpperCase() : (MESSAGES[`key.${key}`] ?? key));
const order = (mac) => (mac ? ['Ctrl', 'Alt', 'Shift', 'Mod'] : ['Mod', 'Ctrl', 'Alt', 'Shift']);

// Visible parts of one chord: [{ text, word }] (word = what a screen reader should hear when text is a glyph; null otherwise)
export function chordParts(spec, mac = IS_MAC) {
  const { mods, key } = parse(spec);
  const out = order(mac).filter((m) => mods.has(m)).map((m) => (mac ? { text: MAC_GLYPH[m], word: t(`mac.${m}`) } : { text: t(`key.${m}`), word: null }));
  out.push({ text: keyName(key), word: MESSAGES[`word.${key}`] ?? null });
  return out;
}
// Plain text (toolbar titles, menu <kbd>): "Ctrl+Shift+S" / "⇧⌘S"; several chords joined by the entry's separator
export function display(keys, mac = IS_MAC, sep = t('key.or')) {
  return keys.map((k) => chordParts(k, mac).map((p) => p.text).join(mac ? '' : '+')).join(sep);
}
export const displayId = (id, mac = IS_MAC) => { const e = entry(id); return e ? display(e.keys, mac, e.sep || t('key.or')) : ''; };
// aria-keyshortcuts value: ARIA's own key names (Control, Meta, Alt, Shift), never glyphs; alternatives separated by a space
const ARIA_KEY = { Enter: 'Enter', Tab: 'Tab', Escape: 'Escape', ArrowLeft: 'ArrowLeft', ArrowRight: 'ArrowRight', Home: 'Home', End: 'End' };
export function aria(keys, mac = IS_MAC) {
  return keys.map((spec) => {
    const { mods, key } = parse(spec);
    const m = [];
    if (mods.has('Ctrl') || (mods.has('Mod') && !mac)) m.push('Control');
    if (mods.has('Mod') && mac) m.push('Meta');
    if (mods.has('Alt')) m.push('Alt');
    if (mods.has('Shift')) m.push('Shift');
    return [...m, ARIA_KEY[key] || (key.length === 1 ? key.toUpperCase() : key)].join('+');
  }).join(' ');
}
export const ariaId = (id, mac = IS_MAC) => aria(keysOf(id), mac);

// Does a keydown event match one of the chords? Modifiers must match exactly. A letter matches by `key` (case-insensitive) or by its
// keyCode (macOS Option+Shift+K reports the Apple-logo character U+F8FF as `key`; keyCode stays 75).
export function matches(event, keys, mac = IS_MAC) {
  return keys.some((spec) => {
    const { mods, key } = parse(spec);
    const wantCtrl = mods.has('Ctrl') || (mods.has('Mod') && !mac), wantMeta = mods.has('Mod') && mac;
    if (!!event.ctrlKey !== wantCtrl || !!event.metaKey !== wantMeta || !!event.altKey !== mods.has('Alt') || !!event.shiftKey !== mods.has('Shift')) return false;
    if (key.length === 1 && /[a-z]/i.test(key)) return (event.key || '').toLowerCase() === key.toLowerCase() || event.keyCode === key.toUpperCase().charCodeAt(0);
    return event.key === key;
  });
}

// The reference's groups for a context: { editable, protocol } -> [{ group, title, rows: [{ id, label, keys, sep }] }]
export function referenceGroups({ editable, protocol }) {
  return REFERENCE.map(({ group, rows }) => ({
    group, title: t(`group.${group}`),
    rows: rows.map(entry).filter((e) => e && (editable || e.when === 'any') && (!e.context || (e.context === 'protocol' && protocol)))
      .map((e) => ({ id: e.id, label: t(e.id), keys: e.keys, sep: e.sep || t('key.or') }))
  })).filter((g) => g.rows.length);
}
