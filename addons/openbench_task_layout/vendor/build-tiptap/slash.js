// SPDX-License-Identifier: MPL-2.0
// The "/" command list (plan-v22 1.4): a second @tiptap/suggestion instance. Opens only from LOCAL typing of "/" (never a paste, a
// collaborator's change or an IME composition) at a block start or after a space / NBSP (checked on the document across text nodes);
// block commands are offered only when the caret's top-level paragraph holds exactly the "/query" (they replace that paragraph); inline
// commands (Symbol, Insert image) anywhere text is allowed except code (they replace just the query). Tab / Escape close the list and keep
// the text; the caret must stay at the end of the query. Every commit re-checks the query range (relative positions) first.
import { Extension } from '@tiptap/core';
import { PluginKey } from '@tiptap/pm/state';
import { ReplaceStep } from '@tiptap/pm/transform';
import Suggestion, { exitSuggestion } from '@tiptap/suggestion';
import { ySyncPluginKey } from '@tiptap/y-tiptap';
import { captureTarget, queryParagraph, captureInlineQuery } from './commands.js';

export const slashPluginKey = new PluginKey('obtSlash');
const MAX_QUERY = 30;

// registry entries: { id, label, group, keywords, scope: 'block' | 'inline', run(target, rect) }
export function slashExtension({ registry, liveRegion, owner, onOpen }) {
  return Extension.create({
    name: 'obtSlash',
    addProseMirrorPlugins() {
      const editor = this.editor;
      return [Suggestion({
        editor, pluginKey: slashPluginKey, char: '/', allowSpaces: false, allowedPrefixes: [' ', ' '],
        // open only from local typing; once open, remote changes keep it open while the range exists
        shouldShow: ({ transaction, range, query }) => {
          const active = !!slashPluginKey.getState(editor.state)?.active;
          if (active) return true;
          if (transaction.getMeta(ySyncPluginKey)?.isChangeOrigin || transaction.getMeta('uiEvent') === 'paste' || transaction.getMeta('uiEvent') === 'drop') return false;
          if (editor.view.composing) return false;
          // typed: THIS transaction inserted the "/" that starts the match (a selection move, a formatting change, or text typed after
          // an existing "/tabl" never opens it); the list opens on the "/" itself, so the query is still empty
          if (query !== '' || !range) return false;
          return transaction.steps.some((st) => st instanceof ReplaceStep && st.from === range.from
            && st.slice.content.textBetween(0, st.slice.content.size, '', '').endsWith('/'));
        },
        allow: ({ state, range }) => {
          if (!editor.isEditable) return false;
          const $f = state.doc.resolve(range.from);
          if ($f.parent.type.spec.code || $f.marks().some((m) => m.type.name === 'code')) return false;
          if (range.to - range.from > MAX_QUERY + 1) return false;
          // the character before "/" in the text block (across text nodes; a non-text inline node counts as a non-space)
          if ($f.parentOffset > 0) {
            const before = state.doc.textBetween(range.from - 1, range.from, '\n', '￼');
            if (before !== ' ' && before !== ' ') return false;
          }
          // the caret must be at the END of the query (a word character right after it: the caret is inside "/sym|bol")
          if (!state.selection.empty || state.selection.from !== range.to) return false;
          const after = range.to < $f.end() ? state.doc.textBetween(range.to, range.to + 1, '\n', '\ufffc') : '';
          return !after || /\s/.test(after);
        },
        items: ({ query, editor: ed }) => {
          const { state } = ed;
          const { $from } = state.selection;
          const q = query.toLowerCase();
          const blockOk = $from.depth === 1 && $from.parent.type.name === 'paragraph' && !!queryParagraph(state.doc, $from.before(1), `/${query}`);
          return registry().filter((c) => (c.scope === 'inline' || blockOk) && (!q || c.label.toLowerCase().includes(q) || c.keywords.some((w) => w.startsWith(q))));
        },
        command: ({ editor: ed, range, props: item }) => {
          if (!ed.isEditable || !item) return;
          const live = slashPluginKey.getState(ed.state);
          if (!live?.active || !live.range) return;
          const text = ed.state.doc.textBetween(live.range.from, live.range.to, '\n', '￼');
          if (text !== `/${live.query}`) return;
          const $f = ed.state.doc.resolve(live.range.from);
          let target;
          if (item.scope === 'block') {
            const para = $f.depth === 1 ? queryParagraph(ed.state.doc, $f.before(1), text) : null;
            if (!para) return;
            target = captureTarget(ed, { kind: 'replace', from: para.from, text });
          } else target = captureInlineQuery(ed, live.range, text);
          let rect = null;
          try { const c = ed.view.coordsAtPos(live.range.from); rect = { left: c.left, right: c.right, top: c.top, bottom: c.bottom }; } catch { /* none */ }
          exitSuggestion(ed.view, slashPluginKey);
          item.run(target, rect);
        },
        render: () => renderer({ liveRegion, owner, onOpen })
      })];
    }
  });
}

export function closeSlash(editor) { try { if (slashPluginKey.getState(editor.state)?.active) exitSuggestion(editor.view, slashPluginKey); } catch { /* nothing open */ } }

function renderer({ liveRegion, owner, onOpen }) {
  let el = null, items = [], active = 0, props = null, popup = null;
  const announce = (t) => { if (liveRegion) liveRegion.textContent = t; };
  const dom = () => props?.editor?.view?.dom;
  const aria = (on) => {
    const d = dom(); if (!d) return;
    // WAI-ARIA combobox on the contenteditable while the list is open (plan-v22 1.4); back to a textbox when it closes
    if (on) { d.setAttribute('role', 'combobox'); d.setAttribute('aria-expanded', 'true'); d.setAttribute('aria-controls', 'obt-slash-list'); d.setAttribute('aria-autocomplete', 'list'); d.setAttribute('aria-haspopup', 'listbox'); }
    else { ['aria-expanded', 'aria-controls', 'aria-activedescendant', 'aria-autocomplete', 'aria-haspopup'].forEach((a) => d.removeAttribute(a)); d.setAttribute('role', 'textbox'); }
  };
  const place = () => {
    const r = props?.clientRect?.(); if (!r || !el) return;
    const w = el.offsetWidth || 260, h = el.offsetHeight || 240;
    el.style.left = `${Math.max(8, Math.min(r.left, window.innerWidth - w - 8))}px`;
    el.style.top = `${r.bottom + 4 + h > window.innerHeight ? Math.max(8, r.top - h - 4) : r.bottom + 4}px`;
  };
  const setActive = (i) => {
    active = i;
    el?.querySelectorAll('[role=option]').forEach((o, n) => o.setAttribute('aria-selected', String(n === i)));
    const d = dom();
    if (d) { if (items[i]) d.setAttribute('aria-activedescendant', `obt-slash-${i}`); else d.removeAttribute('aria-activedescendant'); }
    el?.querySelector(`#obt-slash-${i}`)?.scrollIntoView({ block: 'nearest' });
    if (items[i]) announce(`${items[i].label}`);
  };
  const draw = () => {
    if (!el) return;
    el.textContent = '';
    if (!items.length) { const s = document.createElement('div'); s.className = 'obt-mstate'; s.textContent = 'No matching commands'; el.append(s); announce('No matching commands'); aria(true); dom()?.removeAttribute('aria-activedescendant'); return; }
    let group = null, g = null;
    items.forEach((it, i) => {
      if (it.group !== group) {
        group = it.group; g = document.createElement('div'); g.setAttribute('role', 'group');
        const h = document.createElement('div'); h.className = 'obt-mgroup'; h.id = `obt-slash-g-${i}`; h.textContent = group;
        g.setAttribute('aria-labelledby', h.id); g.append(h); el.append(g);
      }
      const o = document.createElement('div'); o.id = `obt-slash-${i}`; o.className = 'obt-moption'; o.setAttribute('role', 'option'); o.textContent = it.label;
      o.addEventListener('mousedown', (e) => { e.preventDefault(); props?.command(it); });
      g.append(o);
    });
    announce(`${items.length} command${items.length === 1 ? '' : 's'}`);
    setActive(Math.min(active, items.length - 1));
  };
  const close = () => { aria(false); el?.remove(); el = null; items = []; active = 0; announce(''); if (popup) { owner.release(popup); popup = null; } };
  return {
    onStart: (p) => {
      props = p;
      onOpen?.(p.editor);                                // e.g. closes the @ picker first (its aria-* attributes go before ours are set)
      // the popup owner: anything else open (a menu, the @ picker's own owner closes separately) goes first
      popup = owner.open({ el: document.createElement('div'), close: () => { try { exitSuggestion(p.editor.view, slashPluginKey); } catch { /* gone */ } } });
      el = document.createElement('div'); el.id = 'obt-slash-list'; el.className = 'obt-mpopup obt-slash'; el.setAttribute('role', 'listbox'); el.setAttribute('aria-label', 'Insert commands');
      popup.el = el;
      document.body.append(el); aria(true);
      items = p.items || []; active = 0; draw(); place();
    },
    onUpdate: (p) => { props = p; items = p.items || []; active = 0; draw(); place(); },
    onKeyDown: ({ event }) => {
      if (event.isComposing || event.keyCode === 229) return false;
      if (event.key === 'ArrowDown') { if (!items.length) return false; setActive((active + 1) % items.length); return true; }
      if (event.key === 'ArrowUp') { if (!items.length) return false; setActive((active - 1 + items.length) % items.length); return true; }
      if (event.key === 'Enter') { if (items[active]) { props.command(items[active]); return true; } return false; }
      if (event.key === 'Tab' || event.key === 'Escape') { exitSuggestion(props.editor.view, slashPluginKey); return true; }   // keeps the text
      return false;
    },
    onExit: close
  };
}
