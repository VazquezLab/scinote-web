// SPDX-License-Identifier: MPL-2.0
// Science blocks in the browser (plan-v35..v38): node views, insert / edit dialogs and the lazy viewers (Mol*, Cytoscape.js).
// Rules: every reader shows NORMALISED data (blocks.js); local interactions (load a structure, rotate, page an alignment, flip / drag a
// network, run a timer) never write; persisting controls (Edit…, Save view…, Delete view, a view pick by an editor) exist only while the
// editor is editable and re-check that at commit. Whole-attribute edits are stale-dialog checked (refused when the block changed or
// vanished since the dialog opened). A data change that arrived from a collaborator shows "Updated by a collaborator" on the block.
// Network requests: only the click-started RCSB download (files.rcsb.org, the ID only) and our own lazy chunks.
import { Plugin, PluginKey, NodeSelection } from '@tiptap/pm/state';
import { Fragment, Slice } from '@tiptap/pm/model';
import { dropPoint } from '@tiptap/pm/transform';
import { ySyncPluginKey, yUndoPluginKey } from '@tiptap/y-tiptap';
import { openPanel } from './ui.js';
import { ObtStructure, ObtTimer, ObtAlignment, ObtNetwork, ObtNetworkView, blockParts } from './science.js';
import {
  LIMITS, STRUCTURE_STYLES, PDB_ID, normStructure, normTimer, normAlignment, normNetwork, parseFasta, isNucleotide, clock, humanDuration,
  checkElements, elementsJson, shownViews, viewJson, validViewName, newId, LOCAL_ID, normView, AUTO_LABEL
} from './blocks.js';

// ---- shared -------------------------------------------------------------------------------------------------------------------------
export const remoteKey = new PluginKey('obtRemoteBlock');
// state: was the LAST applied transaction a collaborator's (y-prosemirror marks those with isChangeOrigin)?
// (undo / redo are marked as change-origin too, but they are this person's own)
export const remotePlugin = () => new Plugin({ key: remoteKey, state: { init: () => false, apply: (tr) => { const m = tr.getMeta(ySyncPluginKey); return !!m?.isChangeOrigin && !m.isUndoRedoOperation; } } });
const scripts = new Map();
function loadScript(url, global) {
  if (window[global]) return Promise.resolve(window[global]);
  if (!url) return Promise.reject(new Error('viewer not configured'));
  if (!scripts.has(url)) {
    scripts.set(url, new Promise((resolve, reject) => {
      const s = document.createElement('script'); s.src = url; s.async = true;
      s.onload = () => (window[global] ? resolve(window[global]) : reject(new Error('viewer did not load')));
      s.onerror = () => { scripts.delete(url); s.remove(); reject(new Error('viewer could not be loaded')); };
      document.head.append(s);
    }));
  }
  return scripts.get(url);
}
const h = (tag, props = {}, ...kids) => {
  const e = document.createElement(tag);
  for (const [k, v] of Object.entries(props)) {
    if (v == null || v === false) continue;
    if (k === 'class') e.className = v; else if (k === 'text') e.textContent = v; else if (k.startsWith('on')) e.addEventListener(k.slice(2), v);
    else if (k in e && typeof v !== 'string') e[k] = v; else e.setAttribute(k, v === true ? '' : v);
  }
  for (const c of kids.flat()) if (c != null) e.append(c);
  return e;
};
const btn = (text, onclick, extra = {}) => h('button', { type: 'button', class: `obt-sb__btn${extra.cls ? ` ${extra.cls}` : ''}`, text, onclick, ...(extra.attrs || {}) });
const undoBoundary = (state) => yUndoPluginKey.getState(state)?.undoManager?.stopCapturing();

// The frame shared by every block: head (kind, title, "updated" status, actions) + body. contenteditable=false: the block is an atom.
function frame(kind, label) {
  const dom = h('div', { class: `obt-sb obt-sb--${kind}`, contenteditable: 'false' });
  const title = h('span', { class: 'obt-sb__title' });
  const updated = h('span', { class: 'obt-sb__updated', role: 'status', 'aria-live': 'polite' });
  const actions = h('span', { class: 'obt-sb__actions' });
  const head = h('div', { class: 'obt-sb__head' }, h('span', { class: 'obt-sb__kind', text: label }), title, updated, actions);
  const body = h('div', { class: 'obt-sb__body' });
  dom.append(head, body);
  let timer = null;
  const flagUpdated = () => { updated.textContent = 'Updated by a collaborator'; clearTimeout(timer); timer = setTimeout(() => { updated.textContent = ''; }, 10_000); };
  return { dom, head, title, actions, body, flagUpdated, destroy: () => clearTimeout(timer) };
}

// A small form in the shared chooser panel. fields(body) -> { focus, read() -> value | { error } }; submit(value) -> error text | null.
function formPanel(ctx, { anchor, label, okText, build, submit }) {
  const owner = ctx.owner();
  if (!owner) return;
  openPanel(owner, { anchor, label, onDone: (how) => { if (how === 'escape' && ctx.editor()?.isEditable) ctx.editor().view.focus(); }, build: (body, close) => {
    const err = h('p', { class: 'obt-panel__err', role: 'alert' });
    const f = build(body);
    const go = h('button', { type: 'button', class: 'obt-panel__btn obt-panel__btn--primary', text: okText });
    const cancel = h('button', { type: 'button', class: 'obt-panel__btn', text: 'Cancel', onclick: () => close('escape') });
    go.addEventListener('click', () => {
      const v = f.read();
      if (v && v.error) { err.textContent = v.error; return; }
      const problem = submit(v);
      if (problem) { err.textContent = problem; return; }
      close('run');
    });
    body.append(err, h('div', { class: 'obt-panel__row' }, go, cancel));
    body.addEventListener('keydown', (e) => { if (e.key === 'Enter' && e.target.tagName === 'INPUT') { e.preventDefault(); go.click(); } });
    return f.focus;
  } });
}
const field = (label, input) => h('label', { class: 'obt-panel__field' }, label, input);

// ---- dialogs (shared by Insert and Edit) ---------------------------------------------------------------------------------------------
export function structureDialog(ctx, anchor, initial, submit, okText = 'Insert') {
  formPanel(ctx, { anchor, label: 'Protein structure', okText, submit, build: (body) => {
    const id = h('input', { type: 'text', value: initial.pdbId || '', maxlength: '4', spellcheck: 'false', autocomplete: 'off', 'aria-describedby': 'obt-pdb-hint' });
    const hint = h('p', { class: 'obt-panel__note', id: 'obt-pdb-hint', text: 'A 4-character PDB ID, e.g. 1CRN. The 3D view downloads the structure from RCSB PDB only when someone clicks "Load 3D structure".' });
    const group = h('div', { class: 'obt-panel__row', role: 'radiogroup', 'aria-label': 'Style' });
    const radios = STRUCTURE_STYLES.map((s) => { const r = h('input', { type: 'radio', name: 'obt-pdb-style', value: s }); r.checked = s === (initial.style || 'cartoon'); group.append(h('label', { class: 'obt-panel__check' }, r, ` ${s}`)); return r; });
    body.append(field('PDB ID', id), hint, group);
    return { focus: id, read: () => {
      const v = id.value.trim();
      if (!PDB_ID.test(v)) return { error: 'Enter a 4-character PDB ID (a digit, then 3 letters or digits).' };
      return { pdbId: v.toUpperCase(), style: radios.find((r) => r.checked)?.value || 'cartoon' };
    } };
  } });
}
export function timerDialog(ctx, anchor, initial, submit, okText = 'Insert') {
  formPanel(ctx, { anchor, label: 'Timer', okText, submit, build: (body) => {
    const label = h('input', { type: 'text', value: initial.label || '', maxlength: String(LIMITS.timerLabel) });
    const s = initial.seconds || 300;
    const num = (v, max) => h('input', { type: 'number', min: '0', max: String(max), value: String(v), inputmode: 'numeric', class: 'obt-panel__num' });
    const hh = num(Math.floor(s / 3600), 168), mm = num(Math.floor((s % 3600) / 60), 59), ss = num(s % 60, 59);
    body.append(field('Label (optional)', label), h('div', { class: 'obt-panel__row' }, field('Hours', hh), field('Minutes', mm), field('Seconds', ss)));
    return { focus: label, read: () => {
      const l = label.value.trim();
      if (/[\u0000-\u001f\u007f]/.test(l) || l.length > LIMITS.timerLabel) return { error: `The label must be one line of at most ${LIMITS.timerLabel} characters.` };
      const n = (i) => (i.value.trim() === '' ? 0 : Number(i.value));
      const total = n(hh) * 3600 + n(mm) * 60 + n(ss);
      if (![n(hh), n(mm), n(ss)].every((x) => Number.isInteger(x) && x >= 0) || total < 1 || total > LIMITS.timerMax) return { error: 'Enter a duration between 1 second and 7 days (whole numbers).' };
      return { label: l, seconds: total };
    } };
  } });
}
export function alignmentDialog(ctx, anchor, initial, submit, okText = 'Insert') {
  formPanel(ctx, { anchor, label: 'Sequence alignment (FASTA)', okText, submit, build: (body) => {
    const ta = h('textarea', { class: 'obt-panel__text', rows: '10', spellcheck: 'false', 'aria-describedby': 'obt-fasta-report' });
    ta.value = initial.fasta || '';
    ta.placeholder = '>sequence_1\nMKV-LLA...\n>sequence_2\nMKVALLA...';
    const report = h('p', { class: 'obt-panel__note', id: 'obt-fasta-report', 'aria-live': 'polite' });
    const check = () => {
      const f = parseFasta(ta.value);
      if (!ta.value.trim()) report.textContent = `Paste FASTA: at most ${LIMITS.alignmentSequences} sequences of ${LIMITS.alignmentResidues.toLocaleString('en')} residues, ${LIMITS.alignmentBytes / 1024} KB in total.`;
      else report.textContent = f.errors.length ? f.errors.slice(0, 3).join(' ') : `${f.seqs.length} sequences, up to ${Math.max(...f.seqs.map((x) => x.seq.length))} columns. Line endings and trailing spaces are tidied when stored.`;
      return f;
    };
    let t = 0; ta.addEventListener('input', () => { clearTimeout(t); t = setTimeout(check, 250); });
    check();
    body.append(field('FASTA', ta), report);
    return { focus: ta, read: () => {
      const f = check();
      if (!f.text) return { error: 'Paste at least one sequence.' };
      if (f.errors.length) return { error: f.errors[0] };
      return { fasta: f.text };
    } };
  } });
}
const SAMPLE_ELEMENTS = '[\n {"data":{"id":"a","label":"A"}},\n {"data":{"id":"b","label":"B"}},\n {"data":{"id":"ab","source":"a","target":"b"}}\n]';
export function networkDialog(ctx, anchor, initial, submit, okText = 'Insert') {
  formPanel(ctx, { anchor, label: 'Network / pathway elements (Cytoscape JSON)', okText, submit, build: (body) => {
    const ta = h('textarea', { class: 'obt-panel__text', rows: '10', spellcheck: 'false', 'aria-describedby': 'obt-net-report' });
    ta.value = initial.elements && initial.elements !== '[]' ? JSON.stringify(JSON.parse(initial.elements), null, 1) : okText === 'Insert' ? SAMPLE_ELEMENTS : '[]';   // (the sample only when inserting)
    const report = h('p', { class: 'obt-panel__note', id: 'obt-net-report', text: `Nodes {"data":{"id","label"}} and edges {"data":{"id","source","target"}}; at most ${LIMITS.networkElements} elements. Positions are saved with named views.` });
    body.append(field('Elements', ta), report);
    return { focus: ta, read: () => {
      let v; try { v = JSON.parse(ta.value); } catch (e) { return { error: `Not valid JSON: ${e.message}` }; }
      const c = checkElements(v);
      return c.errors.length ? { error: c.errors[0] } : { elements: elementsJson(c.elements) };
    } };
  } });
}

// ---- commits --------------------------------------------------------------------------------------------------------------------------
// Stale-dialog check + editability re-check, then ONE transaction (one undo step). -> error text | null
function commitAttrs(ctx, getPos, typeName, openedKey, keyOf, attrs) {
  const editor = ctx.editor();
  if (!ctx.canWrite()) return 'Editing is not possible right now (no edit access, or the page is restoring / stopped); nothing was saved.';
  const pos = typeof getPos === 'function' ? getPos() : null;
  const node = pos == null ? null : editor.state.doc.nodeAt(pos);
  if (!node || node.type.name !== typeName) return 'This block was removed meanwhile; nothing was saved.';
  if (keyOf(node) !== openedKey) return 'Someone changed this block while you were editing; nothing was saved. Your text is still in the box: copy it, close this and try again.';
  undoBoundary(editor.state);
  const before = editor.state.doc;
  editor.view.dispatch(editor.state.tr.setNodeMarkup(pos, null, { ...node.attrs, ...attrs }));
  undoBoundary(editor.state);
  return editor.state.doc === before ? REFUSED : null;   // (a size guard may filter the transaction out: keep the dialog and its text)
}
const REFUSED = 'This change was not saved: the note would exceed its size limit. Your text is still in the box.';

// ---- protein structure --------------------------------------------------------------------------------------------------------------
const liveViewers = [];   // at most 2 Mol* viewers per page (WebGL context limit): the oldest is closed
const STYLE_NAMES = { cartoon: 'cartoon', sticks: 'ball and stick', surface: 'molecular surface' };
const MAX_CIF = 60 * 1024 * 1024;
async function fetchCif(id, signal) {
  const r = await fetch(`https://files.rcsb.org/download/${id}.cif`, { credentials: 'omit', referrerPolicy: 'no-referrer', redirect: 'error', cache: 'force-cache', signal });
  if (!r.ok) throw Object.assign(new Error(`HTTP ${r.status}`), { code: r.status === 404 ? 'notfound' : 'http' });
  if (Number(r.headers.get('content-length') || 0) > MAX_CIF) { r.body?.cancel().catch(() => {}); throw Object.assign(new Error('too large'), { code: 'large' }); }
  const reader = r.body.getReader(), parts = []; let n = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    n += value.length;
    if (n > MAX_CIF) { reader.cancel(); throw Object.assign(new Error('too large'), { code: 'large' }); }
    parts.push(value);
  }
  const all = new Uint8Array(n); let at = 0;
  for (const p of parts) { all.set(p, at); at += p.length; }
  return new TextDecoder().decode(all);
}
function structureView(ctx) {
  return ({ node, getPos }) => {
    let current = node;
    const f = frame('structure', 'Protein structure');
    const editBtn = btn('Edit…', () => {
      if (!ctx.canWrite()) return;
      const a = normStructure(current.attrs), opened = JSON.stringify(a);
      structureDialog(ctx, editBtn, a, (v) => commitAttrs(ctx, getPos, 'obtStructure', opened, (n) => JSON.stringify(normStructure(n.attrs)), v), 'Save');
    }, { cls: 'obt-sb__edit' });
    f.actions.append(editBtn);
    const info = h('p', { class: 'obt-sb__note' });
    const loadBtn = btn('Load 3D structure', () => load());
    const link = h('a', { class: 'obt-sb__link', target: '_blank', rel: 'noopener noreferrer' });
    const controls = h('div', { class: 'obt-sb__row' }, loadBtn, link);
    const status = h('p', { class: 'obt-sb__status', role: 'status' });
    const host = h('div', { class: 'obt-sb__canvas', role: 'img', hidden: true });
    const styleSel = h('select', { 'aria-label': 'Style (this page only)' }, STRUCTURE_STYLES.map((s) => h('option', { value: s, text: STYLE_NAMES[s] })));
    const resetBtn = btn('Reset view', () => viewer?.reset());
    const closeBtn = btn('Close viewer', () => close());
    const viewerBar = h('div', { class: 'obt-sb__row', hidden: true }, resetBtn, styleSel, closeBtn);
    f.body.append(info, controls, status, viewerBar, host);
    // viewer + its slot; busy: resolves when this block's last creation has settled and been disposed or kept (its host is free again)
    let viewer = null, viewerSlot = null, ac = null, gen = 0, busy = Promise.resolve();
    styleSel.addEventListener('change', () => { viewer?.setStyle(styleSel.value).catch(() => {}); host.setAttribute('aria-label', `3D view of ${normStructure(current.attrs).pdbId}, ${STYLE_NAMES[styleSel.value]}`); });
    // each creation takes its OWN slot in liveViewers from just before Mol.create until that viewer is DISPOSED (a creation closed
    // while pending keeps its slot until it settles and is disposed); slot.done resolves when the slot is free
    // (evicting a slot closes only the load that owns it: after a retry the old pending creation is already superseded and simply frees
    // its slot when it settles)
    const newSlot = (my) => {
      let free; const slot = { close: (msg) => { if (my === gen) close(msg); }, done: new Promise((r) => { free = r; }) };
      slot.release = () => { const i = liveViewers.indexOf(slot); if (i >= 0) liveViewers.splice(i, 1); free(); };
      return slot;
    };
    function close(msg = '') {
      gen += 1; ac?.abort(); ac = null;
      if (viewer) { viewer.dispose(); viewer = null; viewerSlot.release(); viewerSlot = null; }
      host.obtViewer = null;
      host.textContent = ''; host.hidden = true; viewerBar.hidden = true; loadBtn.hidden = false; status.textContent = msg;
    }
    async function load() {
      const { pdbId, style } = normStructure(current.attrs);
      if (!pdbId) return;
      close();
      const my = ++gen, ctl = new AbortController(); ac = ctl;
      const timeout = setTimeout(() => ctl.abort(), 20_000);   // (this download's own controller)
      loadBtn.hidden = true; status.textContent = `Loading ${pdbId}…`;
      try {
        const text = await fetchCif(pdbId, ctl.signal);
        clearTimeout(timeout);
        if (my !== gen) return;
        status.textContent = `Preparing the 3D view of ${pdbId}…`;
        const Mol = await loadScript(ctx.assets().molstar, 'ObtMolstar');
        if (my !== gen) return;
        await busy;   // a previous creation in this block's host settles first
        if (my !== gen) return;
        // at most two viewers (WebGL contexts) per page: close the oldest and WAIT until its context is gone
        while (liveViewers.length >= 2) {
          const old = liveViewers[0]; old.close('Closed to free graphics memory (at most two 3D views per page).');
          await old.done;
          if (my !== gen) return;
        }
        const slot = newSlot(my); liveViewers.push(slot);
        let settled; busy = new Promise((r) => { settled = r; });
        host.hidden = false;
        host.setAttribute('aria-label', `3D view of ${pdbId}, ${STYLE_NAMES[style]}`);
        let v;
        try { v = await Mol.create(host, text, style); } catch (e) { slot.release(); settled(); throw e; }
        if (my !== gen) { v.dispose(); slot.release(); settled(); return; }
        settled();
        viewer = v; viewerSlot = slot; host.obtViewer = v; styleSel.value = style; viewerBar.hidden = false; status.textContent = '';
        f.dom.dataset.loaded = '1';
      } catch (e) {
        if (my !== gen) return;
        const why = e.code === 'webgl' ? 'The 3D view needs WebGL, which this browser does not provide.'
          : e.code === 'large' ? `Structure ${pdbId} is too large to show here.`
          : e.code === 'notfound' ? `Structure ${pdbId} was not found at RCSB PDB.`
          : /viewer/.test(e.message) ? 'The 3D viewer could not be loaded.' : `Structure ${pdbId} could not be loaded (offline, blocked or not found).`;
        close(`${why} Use the RCSB link instead.`);
      } finally { clearTimeout(timeout); }
    }
    const paint = () => {
      const a = normStructure(current.attrs);
      f.title.textContent = a.pdbId ? `${a.pdbId} (${a.style})` : '(no PDB ID)';
      info.textContent = a.pdbId ? `Loading sends the ID ${a.pdbId} to RCSB PDB (files.rcsb.org); like any web request it also reveals your IP address and browser.` : 'No PDB ID is set.';
      controls.hidden = !a.pdbId;
      if (a.pdbId) { link.href = `https://www.rcsb.org/structure/${a.pdbId}`; link.textContent = `Open ${a.pdbId} at RCSB PDB`; }
    };
    paint();
    return {
      dom: f.dom,
      update: (n) => {
        if (n.type !== current.type) return false;
        const before = JSON.stringify(normStructure(current.attrs)); current = n;
        if (JSON.stringify(normStructure(n.attrs)) !== before) { if (remoteKey.getState(ctx.editor().state)) f.flagUpdated(); close(); paint(); }
        return true;
      },
      stopEvent: (e) => !!e.target.closest?.('button, a, select, input, .obt-sb__canvas'),
      ignoreMutation: () => true,
      selectNode: () => f.dom.classList.add('is-selected'), deselectNode: () => f.dom.classList.remove('is-selected'),
      destroy: () => { close(); f.destroy(); }
    };
  };
}

// ---- sequence alignment ---------------------------------------------------------------------------------------------------------------
const WINDOW = 100;
const NUC = { A: 'a', C: 'c', G: 'g', T: 't', U: 't' };
const PROT = { A: 'hyd', I: 'hyd', L: 'hyd', M: 'hyd', V: 'hyd', F: 'aro', W: 'aro', Y: 'aro', K: 'pos', R: 'pos', H: 'pos', D: 'neg', E: 'neg',
  S: 'pol', T: 'pol', N: 'pol', Q: 'pol', G: 'gly', P: 'pro', C: 'cys' };
const LEGEND = { nuc: [['a', 'A'], ['c', 'C'], ['g', 'G'], ['t', 'T / U'], ['gap', 'gap']],
  prot: [['hyd', 'hydrophobic'], ['aro', 'aromatic'], ['pos', 'positive'], ['neg', 'negative'], ['pol', 'polar'], ['gly', 'glycine'], ['pro', 'proline'], ['cys', 'cysteine'], ['gap', 'gap']] };
const resClass = (c, nuc) => (c === '-' || c === '.' ? 'gap' : (nuc ? NUC : PROT)[c.toUpperCase()] || 'x');
function alignmentView(ctx) {
  return ({ node, getPos }) => {
    let current = node, start = 0, plain = false, parsed = null, parsedFrom = {};   // ({}: equal to no attribute value)
    // the FASTA is parsed once per value (paging and the plain-text toggle reuse it)
    const parse = () => {
      const t = current.attrs.fasta;
      if (t !== parsedFrom) { parsedFrom = t; const f = typeof t === 'string' ? parseFasta(t) : null; parsed = f && !f.errors.length && f.text === t ? f : { seqs: [], text: '' }; }
      return parsed;
    };
    const f = frame('alignment', 'Sequence alignment');
    const editBtn = btn('Edit…', () => {
      if (!ctx.canWrite()) return;
      const a = normAlignment(current.attrs), opened = a.fasta;
      alignmentDialog(ctx, editBtn, a, (v) => commitAttrs(ctx, getPos, 'obtAlignment', opened, (n) => normAlignment(n.attrs).fasta, v), 'Save');
    }, { cls: 'obt-sb__edit' });
    f.actions.append(editBtn);
    const prev = btn('Previous columns', () => { start = Math.max(0, start - WINDOW); draw(); });
    const next = btn('Next columns', () => { start += WINDOW; draw(); });
    const pos = h('span', { class: 'obt-sb__pos' });
    const plainBtn = btn('Plain text', () => { plain = !plain; draw(); }, { attrs: { 'aria-pressed': 'false' } });
    const bar = h('div', { class: 'obt-sb__row' }, prev, next, pos, plainBtn);
    const note = h('p', { class: 'obt-sb__note' });
    const legend = h('p', { class: 'obt-msa__legend', 'aria-hidden': 'true' });
    const grid = h('div', { class: 'obt-msa', tabindex: '0', role: 'region' });
    const pre = h('pre', { class: 'obt-msa__plain', tabindex: '0', role: 'region', 'aria-label': 'Alignment as FASTA text', hidden: true });
    f.body.append(bar, note, legend, grid, pre);
    function draw() {
      const fasta = parse().text;
      const seqs = parsed.seqs, cols = seqs.length ? Math.max(...seqs.map((s) => s.seq.length)) : 0, nuc = isNucleotide(seqs);
      f.title.textContent = seqs.length ? `${seqs.length} sequence${seqs.length === 1 ? '' : 's'}, ${cols} column${cols === 1 ? '' : 's'}` : '(empty)';
      if (start >= cols) start = Math.max(0, Math.floor((cols - 1) / WINDOW) * WINDOW);
      const end = Math.min(cols, start + WINDOW);
      bar.hidden = !seqs.length; prev.disabled = start === 0; next.disabled = end >= cols;
      pos.textContent = cols ? `Columns ${start + 1}–${end} of ${cols.toLocaleString('en')}` : '';
      plainBtn.setAttribute('aria-pressed', String(plain));
      note.textContent = seqs.length && new Set(seqs.map((s) => s.seq.length)).size > 1 ? 'Sequences have different lengths (not aligned).' : '';
      note.hidden = !note.textContent;
      pre.hidden = !plain || !seqs.length; grid.hidden = plain || !seqs.length; legend.hidden = plain || !seqs.length;
      if (plain) { pre.textContent = fasta; return; }
      legend.textContent = '';
      for (const [cls, name] of LEGEND[nuc ? 'nuc' : 'prot']) legend.append(h('span', { class: `obt-r obt-r--${cls}`, text: ' ' }), ` ${name}  `);
      grid.setAttribute('aria-label', `Alignment columns ${start + 1} to ${end} of ${cols}; use Plain text for the full FASTA`);
      grid.textContent = '';
      const ruler = h('div', { class: 'obt-msa__row obt-msa__ruler', 'aria-hidden': 'true' }, h('span', { class: 'obt-msa__name' }));
      const rr = h('span', { class: 'obt-msa__res' });
      for (let c = start; c < end; c += 10) rr.append(h('span', { class: 'obt-msa__tick', text: String(c + 1).padEnd(10, ' ') }));
      ruler.append(rr); grid.append(ruler);
      const width = Math.min(18, Math.max(4, ...seqs.map((s) => s.name.length)));
      grid.style.setProperty('--obt-msa-name', `${width}ch`);
      for (const s of seqs) {
        const res = h('span', { class: 'obt-msa__res' });
        const chunk = s.seq.slice(start, end);
        for (const ch of chunk) res.append(h('span', { class: `obt-r obt-r--${resClass(ch, nuc)}`, text: ch }));
        grid.append(h('div', { class: 'obt-msa__row' }, h('span', { class: 'obt-msa__name', title: s.name, text: s.name }), res));
      }
    }
    draw();
    return {
      dom: f.dom,
      update: (n) => {
        if (n.type !== current.type) return false;
        const before = normAlignment(current.attrs).fasta; current = n;
        if (normAlignment(n.attrs).fasta !== before) { if (remoteKey.getState(ctx.editor().state)) f.flagUpdated(); draw(); }
        return true;
      },
      stopEvent: (e) => !!e.target.closest?.('button, .obt-msa, .obt-msa__plain'),
      ignoreMutation: () => true,
      selectNode: () => f.dom.classList.add('is-selected'), deselectNode: () => f.dom.classList.remove('is-selected'),
      destroy: () => f.destroy()
    };
  };
}

// ---- timer (D5: the countdown is local to each person; the document holds only label + duration + id) ------------------------------
const TIMER_TTL = 7 * 24 * 3600 * 1000;
function timerView(ctx) {
  return ({ node, getPos }) => {
    let current = node, tick = 0;
    const f = frame('timer', 'Timer');
    const editBtn = btn('Edit…', () => {
      if (!ctx.canWrite()) return;
      const a = normTimer(current.attrs), opened = JSON.stringify([a.timerId, a.label, a.seconds]);   // (the id: a replacement timer is another timer)
      // (a new duration is a new timer: a fresh id, so no tab still holding the old duration can reset or overwrite the new countdown)
      timerDialog(ctx, editBtn, a, (v) => commitAttrs(ctx, getPos, 'obtTimer', opened, (n) => { const x = normTimer(n.attrs); return JSON.stringify([x.timerId, x.label, x.seconds]); },
        v.seconds !== a.seconds ? { ...v, timerId: newId('t') } : v), 'Save');
    }, { cls: 'obt-sb__edit' });
    f.actions.append(editBtn);
    const face = h('span', { class: 'obt-timer__clock', role: 'timer', 'aria-live': 'off' });
    const startBtn = btn('Start', () => (st.running ? pause() : start()));
    const resetBtn = btn('Reset', () => reset());
    const done = h('span', { class: 'obt-timer__done', role: 'status' });
    const note = h('p', { class: 'obt-sb__note', text: 'Your countdown runs only on this device; others have their own.' });
    const dup = h('p', { class: 'obt-sb__note obt-sb__warn', hidden: true, text: 'Copy of another timer in this note: their countdowns are shared on this device.' });
    f.body.append(h('div', { class: 'obt-sb__row' }, face, startBtn, resetBtn, done), note, dup);
    const key = () => { const a = normTimer(current.attrs); return a.timerId && ctx.storageKey() ? `obt:timer:${ctx.storageKey()}:${a.timerId}` : null; };
    let st = { running: false, remaining: normTimer(node.attrs).seconds * 1000, endsAt: 0, finished: false };
    let stored = false;   // (did the last save reach local storage? if not, this tab's own run is the only one)
    const save = () => { const k = key(); stored = false; if (!k) return; try { localStorage.setItem(k, JSON.stringify({ seconds: normTimer(current.attrs).seconds, running: st.running, endsAt: st.endsAt, remaining: st.remaining, finished: st.finished, at: Date.now() })); stored = true; } catch { /* storage full / blocked */ } };
    const restore = () => {
      const k = key(), seconds = normTimer(current.attrs).seconds;
      st = { running: false, remaining: seconds * 1000, endsAt: 0, finished: false };
      if (!k) return;
      try {
        const s = JSON.parse(localStorage.getItem(k) || 'null');
        // (kept for a week after it was last touched or, when running, after its deadline)
        // (a record for another duration is ignored, never deleted: it may be a newer run from a tab that already has the new duration)
        if (!s || s.seconds !== seconds) return;
        if (Date.now() - Math.max(Number(s.at) || 0, s.running ? Number(s.endsAt) || 0 : 0) > TIMER_TTL) { localStorage.removeItem(k); return; }
        st = { running: !!s.running, remaining: Number(s.remaining) || 0, endsAt: Number(s.endsAt) || 0, finished: !!s.finished };
        stored = true;
        if (st.running && Date.now() >= st.endsAt) finish(false);   // ran out while the note was closed: Done (not announced)
      } catch { /* ignore */ }
    };
    const remaining = () => (st.running ? Math.max(0, st.endsAt - Date.now()) : st.remaining);
    const paint = () => {
      const a = normTimer(current.attrs), left = remaining();
      f.title.textContent = `${a.label ? `${a.label} — ` : ''}${humanDuration(a.seconds)}`;
      face.textContent = clock(left / 1000);
      startBtn.textContent = st.running ? 'Pause' : st.finished ? 'Start again' : left < a.seconds * 1000 ? 'Resume' : 'Start';
      f.dom.classList.toggle('is-running', st.running); f.dom.classList.toggle('is-done', st.finished);
      done.textContent = st.finished ? 'Done' : '';
    };
    const loop = () => {
      clearInterval(tick); tick = 0;
      if (!st.running) return;
      tick = setInterval(() => {
        if (st.running && Date.now() >= st.endsAt) {
          // (only if the stored run is still this one: a reset / restart in another tab wins)
          let cur = null; const k = key(); try { cur = k ? JSON.parse(localStorage.getItem(k) || 'null') : null; } catch { /* blocked */ }
          if (!k || !stored || (cur && cur.running && cur.endsAt === st.endsAt)) finish(true); else { restore(); loop(); }
        }
        paint();
      }, 250);
    };
    function start() { if (st.finished || st.remaining <= 0) st.remaining = normTimer(current.attrs).seconds * 1000; st = { running: true, remaining: st.remaining, endsAt: Date.now() + st.remaining, finished: false }; save(); paint(); loop(); }
    function finish(announce) {
      st = { running: false, remaining: 0, endsAt: 0, finished: true }; save(); clearInterval(tick); tick = 0;
      if (announce) { const a = normTimer(current.attrs); ctx.say(`Timer ${a.label || ''} finished`.replace(/\s+/g, ' ')); }
    }
    function pause() { if (st.running && Date.now() >= st.endsAt) { finish(true); paint(); return; } st = { running: false, remaining: remaining(), endsAt: 0, finished: false }; save(); paint(); loop(); }
    function reset() { st = { running: false, remaining: normTimer(current.attrs).seconds * 1000, endsAt: 0, finished: false }; const k = key(); if (k) try { localStorage.removeItem(k); } catch { /* blocked */ } paint(); loop(); }
    const checkDup = () => {
      const id = normTimer(current.attrs).timerId; let n = 0;
      if (id) ctx.editor()?.state.doc.descendants((x) => { if (x.type.name === 'obtTimer' && x.attrs.timerId === id) n += 1; return x.isBlock && !x.isAtom; });
      dup.hidden = n < 2;
    };
    // another tab of this person on this device started / paused / reset the same timer: follow it (the stored run is the truth)
    const onStorage = (e) => { if (e.key && e.key === key()) { restore(); paint(); loop(); } };
    window.addEventListener('storage', onStorage);
    restore(); paint(); loop(); setTimeout(checkDup, 0);
    return {
      dom: f.dom,
      update: (n) => {
        if (n.type !== current.type) return false;
        const b = normTimer(current.attrs); current = n; const a = normTimer(n.attrs);
        if (a.seconds !== b.seconds || a.timerId !== b.timerId) {
          const wasRunning = st.running; restore(); if (wasRunning && !st.running) ctx.notice('The timer was changed by an edit; its countdown was reset.');
          loop(); checkDup();
        }
        if (a.seconds !== b.seconds || a.label !== b.label || a.timerId !== b.timerId) { if (remoteKey.getState(ctx.editor().state)) f.flagUpdated(); }
        paint();
        return true;
      },
      stopEvent: (e) => !!e.target.closest?.('button'),
      ignoreMutation: () => true,
      selectNode: () => f.dom.classList.add('is-selected'), deselectNode: () => f.dom.classList.remove('is-selected'),
      destroy: () => { clearInterval(tick); window.removeEventListener('storage', onStorage); f.destroy(); }
    };
  };
}

// ---- network / pathway ------------------------------------------------------------------------------------------------------------------
const LAYOUTS = ['grid', 'circle', 'breadthfirst', 'cose'];
const AUTO = '';
function networkView(ctx) {
  return ({ node, getPos }) => {
    let current = node, cy = null, shown = AUTO, gen = 0;
    const f = frame('network', 'Network / pathway');
    const kids = () => { const out = []; current.content.forEach((c) => out.push(c.attrs)); return out; };
    const editBtn = btn('Edit data…', () => {
      if (!ctx.canWrite()) return;
      // (compared at save: the elements AND the saved views, which refer to node ids; not lastView, which only records a pick)
      const key = (n) => JSON.stringify([normNetwork(n.attrs).elements, (() => { const o = []; n.content.forEach((c) => o.push([c.attrs.viewId, c.attrs.data])); return o; })()]);
      const a = normNetwork(current.attrs), opened = key(current);
      networkDialog(ctx, editBtn, a, (v) => commitAttrs(ctx, getPos, 'obtNetwork', opened, key, v), 'Save');
    }, { cls: 'obt-sb__edit' });
    f.actions.append(editBtn);
    const showBtn = btn('Show interactive view', () => open());
    const status = h('p', { class: 'obt-sb__status', role: 'status' });
    const notes = h('p', { class: 'obt-sb__note obt-sb__warn', hidden: true });
    const viewSel = h('select', { 'aria-label': 'Saved view' });
    const layoutSel = h('select', { 'aria-label': 'Layout (this page only)' }, LAYOUTS.map((l) => h('option', { value: l, text: `Layout: ${l}` })));
    const fitBtn = btn('Fit', () => cy?.fit(undefined, 20));
    const saveBtn = btn('Save view…', () => saveView(), { cls: 'obt-sb__edit' });
    const delBtn = btn('Delete view', () => deleteView(), { cls: 'obt-sb__edit' });
    const closeBtn = btn('Close', () => close());
    const bar = h('div', { class: 'obt-sb__row', hidden: true }, viewSel, layoutSel, fitBtn, saveBtn, delBtn, closeBtn);
    const host = h('div', { class: 'obt-net', role: 'img', hidden: true });
    const text = h('details', { class: 'obt-net__text' });
    f.body.append(h('div', { class: 'obt-sb__row' }, showBtn), status, notes, bar, host, text);
    const nodesOf = () => JSON.parse(normNetwork(current.attrs).elements);
    function paintText() {
      const els = nodesOf(), views = shownViews(kids());
      const nodes = els.filter((e) => e.data.source === undefined), edges = els.filter((e) => e.data.source !== undefined);
      f.title.textContent = `${nodes.length} node${nodes.length === 1 ? '' : 's'}, ${edges.length} edge${edges.length === 1 ? '' : 's'}${views.views.length ? `, ${views.views.length} saved view${views.views.length === 1 ? '' : 's'}` : ''}`;
      host.setAttribute('aria-label', `Network with ${nodes.length} nodes and ${edges.length} edges; the list below has them as text`);
      const name = (id) => nodes.find((n) => n.data.id === id)?.data.label || id;
      text.textContent = '';
      text.append(h('summary', { text: 'Nodes and edges as text' }),
        h('p', { text: `Nodes: ${nodes.map((n) => n.data.label ? `${n.data.label} (${n.data.id})` : n.data.id).join(', ') || 'none'}` }),
        h('ul', {}, edges.map((e) => h('li', { text: `${name(e.data.source)} → ${name(e.data.target)}${e.data.label ? ` (${e.data.label})` : ''}` }))));
      const msgs = [];
      if (views.unreadable) msgs.push(`${views.unreadable} saved view${views.unreadable === 1 ? '' : 's'} could not be read${ctx.canWrite() ? ' (choose it as "Unreadable view" to delete it)' : ''}.`);
      const dupNames = [...new Set(views.views.map((v) => v.name).filter((n, i, all) => all.indexOf(n) !== i))];
      if (dupNames.length) msgs.push(`More than one view is named ${dupNames.map((n) => `"${n}"`).join(', ')} (saved at the same time); rename or delete one.`);
      notes.textContent = msgs.join(' '); notes.hidden = !msgs.length;
      // (an empty graph with saved views still opens: its view picker is where they are deleted)
      showBtn.hidden = !!cy; showBtn.disabled = !nodes.length && !views.views.length && !views.unreadable;
      if (!nodes.length) status.textContent = 'This network has no nodes yet.';
    }
    function fillViews() {
      const { views, bad } = shownViews(kids());
      viewSel.textContent = '';
      viewSel.append(h('option', { value: AUTO, text: AUTO_LABEL }));
      for (const v of views) viewSel.append(h('option', { value: v.viewId, text: v.label }));
      const offs = []; let i = 0;
      current.content.forEach((c, off) => { if (bad.includes(i)) offs.push(off); i += 1; });
      offs.forEach((off, i) => viewSel.append(h('option', { value: `bad:${off}`, text: `Unreadable view ${i + 1}` })));
      if (![...viewSel.options].some((o) => o.value === shown)) shown = AUTO;
      viewSel.value = shown;
      delBtn.disabled = shown === AUTO;
    }
    const viewById = (id) => shownViews(kids()).views.find((v) => v.viewId === id);
    function apply(id) {
      if (!cy) return;
      const v = id && !id.startsWith('bad:') ? viewById(id) : null;
      if (!v) { runLayout(); return; }
      const d = JSON.parse(v.data);
      const placed = cy.nodes().filter((n) => Object.hasOwn(d.positions, n.id()));
      placed.forEach((n) => { n.position({ ...d.positions[n.id()] }); });
      const rest = cy.nodes().filter((n) => !Object.hasOwn(d.positions, n.id()));
      if (rest.length) {   // nodes added since the view was saved: a deterministic grid below the positioned ones
        const bb = placed.length ? placed.boundingBox() : { x1: 0, y2: 0 };
        rest.forEach((n, i) => n.position({ x: bb.x1 + (i % 8) * 70, y: bb.y2 + 70 + Math.floor(i / 8) * 70 }));
      }
      cy.zoom(d.zoom); cy.pan({ ...d.pan });
    }
    function build() {
      const els = nodesOf();
      cy.elements().remove();
      cy.add(els.map((e) => ({ group: e.data.source === undefined ? 'nodes' : 'edges', data: { ...e.data } })));
    }
    async function open() {
      const my = ++gen;
      status.textContent = 'Loading the network viewer…'; showBtn.hidden = true;
      try {
        const cytoscape = await loadScript(ctx.assets().cytoscape, 'ObtCytoscape');
        if (my !== gen) return;
        host.hidden = false; bar.hidden = false;
        cy = cytoscape({ container: host, elements: [], wheelSensitivity: 0.3, minZoom: LIMITS.zoomMin, maxZoom: LIMITS.zoomMax,
          style: [{ selector: 'node', style: { label: 'data(label)', 'background-color': '#2563eb', color: '#111827', 'font-size': 11, 'text-valign': 'bottom', 'text-margin-y': 4, width: 18, height: 18 } },
                  { selector: 'node[!label]', style: { label: 'data(id)' } },
                  { selector: 'edge', style: { width: 1.5, 'line-color': '#9ca3af', 'target-arrow-color': '#9ca3af', 'target-arrow-shape': 'triangle', 'curve-style': 'bezier', label: 'data(label)', 'font-size': 9 } }] });
        host.obtCy = cy;   // (read by the Playwright check)
        build();
        const last = normNetwork(current.attrs).lastView;
        shown = last && viewById(last) ? last : AUTO;
        fillViews(); apply(shown);
        status.textContent = ''; f.dom.dataset.loaded = '1';
      } catch (e) {
        if (my !== gen) return;
        close(); status.textContent = 'The network viewer could not be loaded; the text form below is complete.';
      }
    }
    function close() { gen += 1; host.obtCy = null; if (cy) { cy.destroy(); cy = null; } host.hidden = true; bar.hidden = true; delete f.dom.dataset.loaded; paintText(); }
    viewSel.addEventListener('change', () => {
      shown = viewSel.value; delBtn.disabled = shown === AUTO; apply(shown);
      // the last-used view is stored in the document (D3) - one write per pick, editors only; viewers flip locally
      if (ctx.canWrite() && !shown.startsWith('bad:')) {
        const pos = getPos(), n = pos == null ? null : ctx.editor().state.doc.nodeAt(pos);
        if (n && n.type.name === 'obtNetwork' && (n.attrs.lastView || AUTO) !== shown) ctx.editor().view.dispatch(ctx.editor().state.tr.setNodeMarkup(pos, null, { ...n.attrs, lastView: shown || null }).setMeta('addToHistory', false));
      }
    });
    // the chosen layout, the same for "Automatic layout" and for the layout picker
    function runLayout() { if (!cy) return; cy.layout({ name: layoutSel.value, animate: false, ...(layoutSel.value === 'cose' ? { randomize: false } : {}) }).run(); cy.fit(undefined, 20); }
    layoutSel.addEventListener('change', runLayout);
    // a shown view's position, resolved exactly as it is displayed (shownViews' child index: an earlier unreadable child with the same id
    // is never picked)
    const childPos = (viewId) => {
      const pos = getPos(), n = pos == null ? null : ctx.editor().state.doc.nodeAt(pos);
      if (!n || n.type.name !== 'obtNetwork') return null;
      const o = []; n.forEach((c) => o.push(c.attrs));
      const v = shownViews(o).views.find((x) => x.viewId === viewId);
      if (!v) return null;
      let at = null, i = 0; n.forEach((c, off) => { if (i === v.index) at = pos + 1 + off; i += 1; });
      return at;
    };
    function saveView() {
      if (!cy || !ctx.canWrite()) return;
      // (copies: Cytoscape returns live objects that a collaborator's view, applied while the dialog is open, would change)
      const p0 = cy.pan(), d = { zoom: cy.zoom(), pan: { x: p0.x, y: p0.y }, positions: Object.fromEntries(cy.nodes().map((n) => { const q = n.position(); return [n.id(), { x: q.x, y: q.y }]; })) };
      const sel = shown && !shown.startsWith('bad:') ? viewById(shown) : null;
      const openedEls = normNetwork(current.attrs).elements;   // stale checks at save: the data, and the view being replaced
      formPanel(ctx, { anchor: saveBtn, label: 'Save view', okText: 'Save', build: (body) => {
        const name = h('input', { type: 'text', maxlength: String(LIMITS.viewName), value: sel ? sel.name : '' });
        const overwrite = h('input', { type: 'checkbox' }); overwrite.checked = !!sel;
        body.append(field('View name', name));
        if (sel) body.append(h('label', { class: 'obt-panel__check' }, overwrite, ` Replace the view "${sel.label}" (otherwise a new view is added)`));
        return { focus: name, read: () => {
          const v = name.value.trim();
          if (!validViewName(v)) return { error: `Enter a name (one line, at most ${LIMITS.viewName} characters).` };
          return { name: v, replace: !!sel && overwrite.checked };
        } };
      }, submit: ({ name, replace }) => {
        if (!ctx.canWrite()) return 'Editing is not possible right now; nothing was saved.';
        const ed = ctx.editor(), pos = getPos(), n = pos == null ? null : ed.state.doc.nodeAt(pos);
        if (!n || n.type.name !== 'obtNetwork') return 'This block was removed meanwhile; nothing was saved.';
        if (normNetwork(n.attrs).elements !== openedEls) return 'Someone changed this network while you were saving; close this and save the view again.';
        const data = viewJson({ ...d, name });
        if (!normView({ viewId: 'vcheck00000', data })) return 'This view cannot be saved (nodes were moved too far out); use Fit or a layout and try again.';
        undoBoundary(ed.state);
        let tr = ed.state.tr, id;
        if (replace) {
          const at = childPos(sel.viewId);
          if (at == null) return 'That view was deleted meanwhile; save it as a new view.';
          if (ed.state.doc.nodeAt(at).attrs.data !== sel.data) return `Someone changed the view "${sel.label}" while you were saving; save as a new view, or close this and try again.`;
          id = sel.viewId;
          tr = tr.setNodeMarkup(at, null, { viewId: id, data });
        } else {
          if (n.childCount >= LIMITS.networkViews) return `This network already has ${LIMITS.networkViews} saved views; delete one first.`;
          id = newId('v');
          tr = tr.insert(pos + n.nodeSize - 1, ed.schema.nodes.obtNetworkView.create({ viewId: id, data }));
        }
        tr = tr.setNodeMarkup(pos, null, { ...n.attrs, lastView: id });
        const before = ed.state.doc;
        ed.view.dispatch(tr); undoBoundary(ed.state);
        if (ed.state.doc === before) return 'The view was not saved: the note would exceed its size limit.';
        shown = id; fillViews(); apply(shown); ctx.say(`View ${name} saved`);   // (show the geometry just stored, not a collaborator's applied meanwhile)
        return null;
      } });
    }
    function deleteView() {
      if (!ctx.canWrite() || shown === AUTO) return;
      const ed = ctx.editor(), pos = getPos(), n = pos == null ? null : ed.state.doc.nodeAt(pos);
      if (!n) return;
      let at = null, size = 0;
      if (shown.startsWith('bad:')) { const off = Number(shown.slice(4)); n.forEach((ch, o) => { if (o === off) { at = pos + 1 + o; size = ch.nodeSize; } }); }
      else { at = childPos(shown); if (at != null) size = ed.state.doc.nodeAt(at).nodeSize; }
      if (at == null) { ctx.notice('That view was deleted meanwhile.'); fillViews(); return; }
      if (!window.confirm('Delete this saved view for everyone?')) return;
      undoBoundary(ed.state);
      let tr = ed.state.tr.delete(at, at + size);
      if (!shown.startsWith('bad:') && n.attrs.lastView === shown) tr = tr.setNodeMarkup(pos, null, { ...n.attrs, lastView: null });
      ed.view.dispatch(tr); undoBoundary(ed.state);
      shown = AUTO; fillViews(); apply(AUTO); ctx.say('View deleted');
    }
    paintText();
    return {
      dom: f.dom,
      update: (n) => {
        if (n.type !== current.type) return false;
        const prev = current; current = n;
        if (prev === n) return true;
        const remote = remoteKey.getState(ctx.editor().state);
        const elsChanged = normNetwork(prev.attrs).elements !== normNetwork(n.attrs).elements;
        const prevShown = shown && !shown.startsWith('bad:') ? shownViews((() => { const o = []; prev.content.forEach((c) => o.push(c.attrs)); return o; })()).views.find((v) => v.viewId === shown)?.data ?? null : null;
        if (remote && (elsChanged || !prev.content.eq(n.content))) f.flagUpdated();
        paintText();
        if (cy) {
          if (elsChanged) { build(); apply(shown); }
          const before = shown;
          fillViews();
          const nowShown = shown ? viewById(shown)?.data ?? null : null;   // (its stored data only: another view's deletion shifts indexes, not this)
          if (shown !== before) apply(shown);                                   // the displayed view was deleted: back to the layout
          else if (shown && nowShown !== prevShown) apply(shown);    // the displayed view's stored data changed (a collaborator, or undo)
        }
        return true;
      },
      stopEvent: (e) => !!e.target.closest?.('button, select, details, .obt-net'),
      ignoreMutation: () => true,
      selectNode: () => f.dom.classList.add('is-selected'), deselectNode: () => f.dom.classList.remove('is-selected'),
      destroy: () => { gen += 1; if (cy) cy.destroy(); cy = null; f.destroy(); }
    };
  };
}

// ---- assembly -------------------------------------------------------------------------------------------------------------------------
// ctx: { editor(), canWrite(), owner(), notice(t), say(t), assets() -> { molstar, cytoscape }, storageKey() -> 'user:doc' | null }
export function scienceBrowserExtensions(ctx) {
  const withView = (ext, make) => ext.extend({ addNodeView() { return make(ctx); } });
  return [withView(ObtStructure, structureView), withView(ObtTimer, timerView), withView(ObtAlignment, alignmentView), withView(ObtNetwork, networkView), ObtNetworkView];
}
// New block nodes for the Insert menu (fresh ids)
export function blockNode(schema, type, attrs) {
  if (type === 'obtTimer') return schema.nodes.obtTimer.create({ ...attrs, timerId: newId('t') });
  return schema.nodes[type].create(attrs);
}
// Paste / drop: every timer in the slice gets a fresh id (a copy never shares another timer's local countdown); views keep theirs
// (they are per block).
export function freshTimerIds(slice) {
  let changed = false;
  const map = (frag) => {
    const out = [];
    frag.forEach((n) => {
      if (n.type.name === 'obtTimer') { changed = true; out.push(n.type.create({ ...n.attrs, timerId: newId('t') }, n.content, n.marks)); }
      else out.push(n.content.size ? n.copy(map(n.content)) : n);
    });
    return Fragment.from(out);
  };
  const content = map(slice.content);
  return changed ? new Slice(content, slice.openStart, slice.openEnd) : slice;
}
// Drag and drop inside the note: ProseMirror runs transformPasted BEFORE it knows whether the drop moves or copies (the copy modifier
// is read at drop time), so internal drags keep their timer ids there and a COPY drop is handled here with fresh ids (a move keeps the
// timer's id, and so its countdown). -> true when handled
export function dropTimerCopy(view, event, slice, moved) {
  if (moved || !view.dragging) return false;
  const fresh = freshTimerIds(slice);
  if (fresh === slice) return false;   // no timer in the dragged content: ProseMirror's own drop
  const at = view.posAtCoords({ left: event.clientX, top: event.clientY });
  if (!at) return false;
  const pos = dropPoint(view.state.doc, at.pos, fresh) ?? at.pos;
  view.dispatch(view.state.tr.replaceRange(pos, pos, fresh).scrollIntoView());
  view.focus();
  return true;
}
// Aggregate time: durations in the selected text (code skipped) + whole timer blocks inside the selection
export function selectionDurations(state, sumDurations) {
  // each contiguous run of plain text is summed on its own: a skipped node (code, timer, hard break, inline atom) or a block boundary
  // ends the run, so "1" + code + "5 min" or "5" / "min" in two paragraphs never read as one duration. Every range of the selection is
  // read (a table CellSelection has one range per cell), and a range boundary ends the run too.
  const runs = []; let run = '', timers = 0, timerSeconds = 0;
  const end = () => { if (run) runs.push(run); run = ''; };
  for (const { $from, $to } of state.selection.ranges) {
    const from = $from.pos, to = $to.pos;
    end();
    state.doc.nodesBetween(from, to, (n, pos) => {
      if (n.type.spec.code) { end(); return false; }
      if (n.type.name === 'obtTimer') { end(); if (pos >= from && pos + n.nodeSize <= to) { timers += 1; timerSeconds += normTimer(n.attrs).seconds; } return false; }
      if (n.isText) { if (n.marks.some((m) => m.type.name === 'code')) end(); else run += n.text.slice(Math.max(0, from - pos), to - pos); }
      else end();
      return true;
    });
  }
  end();
  let seconds = timerSeconds, count = timers, ranges = 0;
  for (const r of runs.map((t) => sumDurations(t))) { seconds += r.seconds; count += r.count; ranges += r.ranges; }
  return { seconds, count, ranges };
}
export { blockParts, LOCAL_ID, NodeSelection };
