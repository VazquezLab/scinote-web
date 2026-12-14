// SPDX-License-Identifier: MPL-2.0
// Keyboard shortcut registry (plan .trial/plans/shortcut-reference/plan-v4.md §2.1): every advertised upstream key is still declared by
// its named Tiptap extension; every ADDON key is registered by the add-on keymap and has a handler in the toolbar; toolbar / menu
// shortcut strings come from the registry; display() / aria() for macOS and other platforms (no glyphs in aria-keyshortcuts).
// Keys declared by the editor's extensions but not documented are PRINTED (non-failing), so an upgrade's new keys are visible.
// Run: node test/shortcuts_registry_unit.mjs   (from addons/openbench_task_layout, after `npm ci` in vendor/build-tiptap)
import { Window } from '../vendor/build-tiptap/node_modules/happy-dom/lib/index.js';
const win = new Window({ url: 'http://localhost/' });
for (const k of ['window', 'document', 'DOMParser', 'navigator', 'Node', 'HTMLElement', 'Element', 'getComputedStyle', 'MutationObserver', 'KeyboardEvent', 'Event'])
  if (!(k in globalThis) || k === 'window' || k === 'document' || k === 'navigator') Object.defineProperty(globalThis, k, { value: k === 'window' ? win : win[k], configurable: true, writable: true });
globalThis.requestAnimationFrame = (f) => setTimeout(f, 0); globalThis.cancelAnimationFrame = (h) => clearTimeout(h);
const Y = await import('../vendor/build-tiptap/node_modules/yjs/dist/yjs.mjs');
const { Editor, getExtensionField } = await import('../vendor/build-tiptap/node_modules/@tiptap/core/dist/index.js');
const Collaboration = (await import('../vendor/build-tiptap/node_modules/@tiptap/extension-collaboration/dist/index.js')).default;
const { schemaExtensions } = await import('../vendor/build-tiptap/schema.js');
const S = await import('../vendor/build-tiptap/shortcuts.js');
const { createMenuShells, createToolbar, shortcutExtension } = await import('../vendor/build-tiptap/toolbar.js');

const failures = []; let checks = 0;
const eq = (name, got, want) => { checks += 1; if (JSON.stringify(got) !== JSON.stringify(want)) failures.push(`${name}:\n  got  ${JSON.stringify(got)}\n  want ${JSON.stringify(want)}`); };
const truthy = (name, v, detail = '') => { checks += 1; if (!v) failures.push(`${name} ${detail}`); };

// ---- a real editor: the shared schema + Collaboration + the add-on keymap + the toolbar ------------------------------------------------
const holder = { handlers: null };
const shells = createMenuShells();
const mount = document.createElement('div'); document.body.append(mount);
const editor = new Editor({ element: mount, extensions: [...schemaExtensions(), Collaboration.configure({ document: new Y.Doc() }), ...shells.extensions, shortcutExtension(holder)] });
const bar = document.createElement('div'); document.body.append(bar);
const tb = createToolbar({ editor, bar, shells, live: null, notice: () => {}, heading: null, pickImage: () => {}, slashClose: () => {}, onPopup: () => {} });
holder.handlers = tb.handlers;

const declared = new Map();                           // extension name -> Map(normalized key -> run)
for (const ext of editor.extensionManager.extensions) {
  const ctx = { name: ext.name, options: ext.options, storage: ext.storage, editor, type: editor.schema.nodes[ext.name] || editor.schema.marks[ext.name] };
  const f = getExtensionField(ext, 'addKeyboardShortcuts', ctx);
  const keys = typeof f === 'function' ? f() : null;
  if (keys) declared.set(ext.name, new Map(Object.entries(keys).map(([k, run]) => [S.normalize(k), run])));
}

// 1. advertised upstream keys still declared by their extension
for (const u of S.UPSTREAM) {
  const m = declared.get(u.ext);
  truthy(`extension ${u.ext} exists with shortcuts`, !!m, `(for ${u.id})`);
  for (const k of u.keys) truthy(`${u.id}: ${u.ext} declares ${k}`, !!m?.get(S.normalize(k)));
}
// 2. every ADDON key registered by the add-on keymap, each with a handler of its id in the toolbar
const own = declared.get('obtToolbarShortcuts');
eq('add-on keymap = exactly the ADDON keys', [...(own?.keys() || [])].sort(), S.ADDON.flatMap((a) => a.keys.map(S.normalize)).sort());
for (const a of S.ADDON) {
  truthy(`toolbar handler for ${a.id}`, typeof tb.handlers[a.id] === 'function');
  for (const k of a.keys) truthy(`${a.id}: ${k} has a run`, typeof own?.get(S.normalize(k)) === 'function');
}
eq('no toolbar handler without an ADDON key', Object.keys(tb.handlers).sort(), S.ADDON.map((a) => a.id).sort());
// each wrapper dispatches to the handler of ITS id on THIS editor's holder (spies swapped in, then restored)
{
  const real = holder.handlers, calls = [];
  holder.handlers = Object.fromEntries(S.ADDON.map((x) => [x.id, () => { calls.push(x.id); return true; }]));
  for (const x of S.ADDON) for (const k of x.keys) { calls.length = 0; const r = own.get(S.normalize(k))(); eq(`${k} dispatches to ${x.id}`, [calls.join(','), r], [x.id, true]); }
  const other = { handlers: null };      // a second editor's holder without a toolbar: its keys do nothing (return false)
  const ext2 = shortcutExtension(other); const f2 = getExtensionField(ext2, 'addKeyboardShortcuts', { name: ext2.name, options: {}, storage: {}, editor });
  const m2 = f2(); eq('a holder without handlers lets the key fall through', Object.values(m2).map((fn) => fn()), S.ADDON.flatMap((x) => x.keys.map(() => false)));
  holder.handlers = real;
}
// 3. every reference row resolves to a registry entry with a label and keys; every id is unique
const ids = [...S.ADDON, ...S.UPSTREAM, ...S.UI, S.OPENER].map((e) => e.id);
eq('ids unique', ids.length, new Set(ids).size);
for (const g of S.REFERENCE) for (const id of g.rows) { truthy(`reference row ${id} in registry`, !!S.entry(id)); truthy(`reference row ${id} has a label`, S.t(id) !== id); }
truthy('opener listed in the reference', S.REFERENCE.some((g) => g.rows.includes(S.OPENER.id)));
// 4. toolbar buttons: aria-keyshortcuts / title from the registry (no literal key strings left in toolbar.js / ui.js)
const btns = [...bar.querySelectorAll('button')];
truthy('toolbar has buttons', btns.length > 10);
const help = bar.querySelector('[data-cmd="help"]');
truthy('toolbar ? button', !!help && help.getAttribute('aria-label') === 'Keyboard shortcuts' && help.getAttribute('aria-haspopup') === 'dialog');
eq('? button aria-keyshortcuts', help?.getAttribute('aria-keyshortcuts'), S.ariaId('reference', false));
for (const b of btns) {
  const a = b.getAttribute('aria-keyshortcuts');
  if (a) { truthy(`aria of ${b.dataset.cmd} is ARIA names`, /^(Control|Meta|Alt|Shift)(\+(Control|Meta|Alt|Shift))*\+\S+( \S+)*$/.test(a), a); truthy(`aria of ${b.dataset.cmd} no glyph`, !/[⌘⌥⇧⌃]/.test(a), a); }
}
// exact titles / aria on representative controls (non-macOS in node)
const title = (cmd) => bar.querySelector(`[data-cmd="${cmd}"]`)?.title, ariaOf = (cmd) => bar.querySelector(`[data-cmd="${cmd}"]`)?.getAttribute('aria-keyshortcuts');
eq('bold title', title('bold'), 'Bold (Ctrl+B)'); eq('bold aria', ariaOf('bold'), 'Control+B');
eq('strike title', title('strike'), 'Strikethrough (Ctrl+Shift+S)'); eq('strike aria', ariaOf('strike'), 'Control+Shift+S');
eq('code title', title('code'), 'Inline code (Ctrl+E)'); eq('subscript aria', ariaOf('subscript'), 'Control+,');
eq('orderedList title', title('orderedList'), 'Numbered list (Ctrl+Shift+7)'); eq('redo aria', ariaOf('redo'), 'Control+Shift+Z Control+Y');
eq('? title', title('help'), 'Keyboard shortcuts (Alt+Shift+K)');
// a menu built from registry ids: <kbd> text and aria-keyshortcuts per item
{
  const { createPopupOwner, openMenu } = await import('../vendor/build-tiptap/ui.js');
  const owner = createPopupOwner();
  openMenu(owner, { anchor: { left: 0, top: 0, right: 0, bottom: 0 }, label: 'T', items: ['section', 'codeBlock', 'symbol', 'h2', 'paragraph'].map((sc) => ({ label: sc, sc, run: () => {} })), onDone: () => {} });
  const got = [...document.querySelectorAll('.obt-menu [role=menuitem]')].map((x) => `${x.querySelector('kbd').textContent}|${x.getAttribute('aria-keyshortcuts')}`);
  eq('menu kbd + aria', got, ['Ctrl+\\|Control+\\', 'Ctrl+Alt+C|Control+Alt+C', 'Ctrl+;|Control+;', 'Ctrl+Alt+2|Control+Alt+2', 'Ctrl+Alt+0|Control+Alt+0']);
  owner.closeAll();
}
// the registry cannot be changed at run time
{
  let threw = false; try { S.OPENER.keys.push('Mod-x'); } catch { threw = true; } truthy('OPENER keys frozen', threw);
  threw = false; try { S.ADDON[0].keys.push('Mod-x'); } catch { threw = true; } truthy('ADDON keys frozen', threw);
  threw = false; try { S.UPSTREAM[0].keys[0] = 'Mod-x'; } catch { threw = true; } truthy('UPSTREAM keys frozen', threw && S.UPSTREAM[0].keys[0] === 'Mod-b');
  threw = false; try { S.REFERENCE[0].rows.push('x'); } catch { threw = true; } truthy('REFERENCE rows frozen', threw);
}
const fs = await import('node:fs');
for (const f of ['toolbar.js', 'ui.js']) {
  const src = fs.readFileSync(new URL(`../vendor/build-tiptap/${f}`, import.meta.url), 'utf8');
  truthy(`${f}: no literal shortcut strings`, !/['"`]Mod[+-]/.test(src), (src.match(/['"`]Mod[+-][^'"`]*/g) || []).join(', '));
}
// 5. display / aria for mac and others
eq('display ctrl', S.display(['Mod-Shift-s'], false), 'Ctrl+Shift+S');
eq('display mac', S.display(['Mod-Shift-s'], true), '⇧⌘S');
eq('display opener', S.displayId('reference', false), 'Alt+Shift+K');
eq('display opener mac', S.displayId('reference', true), '⌥⇧K');
eq('display alternatives', S.displayId('redo', false), 'Ctrl+Shift+Z or Ctrl+Y');
eq('display sep', S.displayId('h456', false), 'Ctrl+Alt+4 / Ctrl+Alt+5 / Ctrl+Alt+6');
eq('display backslash', S.displayId('section', false), 'Ctrl+\\');
eq('aria ctrl', S.ariaId('strike', false), 'Control+Shift+S');
eq('aria mac', S.ariaId('strike', true), 'Meta+Shift+S');
eq('aria mac opener', S.ariaId('reference', true), 'Alt+Shift+K');
eq('aria alternatives', S.ariaId('redo', true), 'Meta+Shift+Z Meta+Y');
eq('chord parts mac words', S.chordParts('Mod-Alt-c', true).map((p) => p.word), ['Option', 'Command', null]);
eq('normalize order', S.normalize('Shift-Mod-z'), 'Mod-Shift-z');
// 6. opener matcher
const ev = (o) => ({ key: 'k', keyCode: 75, altKey: false, shiftKey: false, ctrlKey: false, metaKey: false, ...o });
truthy('matches Alt+Shift+K', S.matches(ev({ key: 'K', altKey: true, shiftKey: true }), S.OPENER.keys, false));
truthy('matches macOS U+F8FF by keyCode', S.matches(ev({ key: '', altKey: true, shiftKey: true }), S.OPENER.keys, true));
truthy('no match with Ctrl too', !S.matches(ev({ key: 'K', altKey: true, shiftKey: true, ctrlKey: true }), S.OPENER.keys, false));
truthy('no match without Shift', !S.matches(ev({ altKey: true }), S.OPENER.keys, false));
truthy('no match other key', !S.matches(ev({ key: 'j', keyCode: 74, altKey: true, shiftKey: true }), S.OPENER.keys, false));
// 7. context filtering
const viewer = S.referenceGroups({ editable: false, protocol: true }).flatMap((g) => g.rows.map((r) => r.id));
eq('viewer rows', viewer, ['reference', 'referenceClose', 'protocolHelp']);
const pop = S.referenceGroups({ editable: true, protocol: false }).flatMap((g) => g.rows.map((r) => r.id));
truthy('no Protocol pointer without Protocol', !pop.includes('protocolHelp'));
truthy('editor rows include Quote / align / H4-6', ['blockquote', 'alignCenter', 'h456'].every((x) => pop.includes(x)));

// non-failing report: declared but not documented (structural keys included)
const documented = new Set([...S.UPSTREAM.flatMap((u) => u.keys.map((k) => `${u.ext}:${S.normalize(k)}`)), ...S.ADDON.flatMap((a) => a.keys.map((k) => `obtToolbarShortcuts:${S.normalize(k)}`))]);
const addonKeys = new Set(S.ADDON.flatMap((a) => a.keys.map(S.normalize)));
const report = [];
for (const [ext, m] of declared) for (const k of m.keys()) if (!documented.has(`${ext}:${k}`)) report.push(`${ext} ${k}${addonKeys.has(k) ? ' (shadowed by the add-on)' : ''}`);
console.log(`REPORT (non-failing): declared but not in the reference: ${report.join(', ') || 'none'}`);

tb.destroy(); editor.destroy();
if (failures.length) { console.log(`FAIL ${failures.length}/${checks}\n${failures.join('\n')}`); process.exit(1); }
console.log(`ok ${checks} checks`);
process.exit(0);
