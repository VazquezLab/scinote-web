// SPDX-License-Identifier: MPL-2.0
// Browser-only node view of a Critical / Pause callout: a non-editable chip (glyph + fixed kind label) that is also the collapse
// button, then the editable title (detailsSummary) and the content. The collapsed state is LOCAL to this page (never written to the
// document: collaborators and viewers each keep their own), and every callout starts OPEN (a critical point is never hidden by default).
// Viewers (editor not editable) can collapse too: the chip is an ordinary focusable button then.
import { TextSelection } from '@tiptap/pm/state';
import { ObtDetails, CALLOUT_KINDS, calloutClass } from './callout.js';

const LOOK = { critical: { glyph: '▼', label: 'CRITICAL', name: 'critical point' }, pause: { glyph: '■', label: 'PAUSE', name: 'pause point' } };

export const BrowserDetails = ObtDetails.extend({
  addNodeView() {
    return ({ node, editor, getPos }) => {
      const dom = document.createElement('div');
      const chip = document.createElement('button');
      chip.type = 'button'; chip.contentEditable = 'false'; chip.className = 'obt-callout__chip';
      const glyph = document.createElement('span'); glyph.className = 'obt-callout__glyph'; glyph.setAttribute('aria-hidden', 'true');
      const label = document.createElement('span'); label.className = 'obt-callout__chiplabel';
      chip.append(glyph, label);
      const body = document.createElement('div'); body.className = 'obt-callout__body';
      dom.append(chip, body);
      let collapsed = false, current = node;
      const paint = () => {
        const kind = CALLOUT_KINDS.includes(current.attrs.kind) ? current.attrs.kind : null;
        const look = LOOK[kind] || { glyph: '▸', label: 'NOTE', name: 'callout' };
        dom.className = `${calloutClass(kind)}${collapsed ? ' is-collapsed' : ''}`;
        glyph.textContent = look.glyph; label.textContent = look.label;
        chip.setAttribute('aria-expanded', String(!collapsed));
        chip.setAttribute('aria-label', `${collapsed ? 'Expand' : 'Collapse'} ${look.name}`);
        chip.title = collapsed ? 'Show the content' : 'Hide the content (only on this page)';
      };
      chip.addEventListener('mousedown', (e) => e.preventDefault());           // keeps the editor's selection
      chip.addEventListener('click', () => {
        collapsed = !collapsed; paint();
        // a caret inside the content that just disappeared moves to the end of the title (a selection-only change: nothing is written)
        const pos = typeof getPos === 'function' ? getPos() : null;
        if (!collapsed || pos == null || !editor || editor.isDestroyed) return;
        const { state } = editor, sel = state.selection;
        const summary = current.child(0), contentStart = pos + 1 + summary.nodeSize, end = pos + current.nodeSize;
        if (sel.to > contentStart && sel.from < end) {
          editor.view.dispatch(state.tr.setSelection(TextSelection.create(state.doc, pos + 2 + summary.content.size)));
        }
      });
      paint();
      return {
        dom, contentDOM: body,
        update: (n) => { if (n.type !== current.type) return false; current = n; paint(); return true; },
        stopEvent: (e) => chip.contains(e.target),
        ignoreMutation: (m) => m.type === 'selection' ? false : (chip.contains(m.target) || (m.target === dom && m.type === 'attributes'))
      };
    };
  }
});
