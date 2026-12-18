// SPDX-License-Identifier: MPL-2.0
// Science blocks (plan-v35): the DATA side, shared by the browser and the sync server. Pure functions, no DOM.
// Every reader (node views, mirror HTML, Markdown, canon input) goes through the normalisers below, so an invalid or oversized attribute
// value (a buggy or tampered client; our own dialogs never write one) shows as the same documented empty block everywhere (the v34 §13
// precedent for callout kinds and mentions). Parsing stored text (HTML mirror, Markdown) is EXACT: a value is accepted only when it is
// valid as written (nothing is silently fixed); otherwise the caller keeps it as ordinary text / code (reported lossy).

export const LIMITS = {
  alignmentSequences: 200, alignmentResidues: 10_000, alignmentBytes: 512 * 1024, alignmentName: 100,
  networkElements: 500, networkElementsBytes: 128 * 1024, networkViews: 10, networkViewBytes: 64 * 1024,   /* (>= the largest valid view: 500 positions of 64-character ids at +-1e7) */ networkLabel: 200, viewName: 60, zoomMin: 0.05, zoomMax: 20,   /* (the viewer's own zoom bounds: every stored view can be restored) */
  timerLabel: 80, timerMax: 7 * 24 * 3600
};
const has = (o, k) => Object.prototype.hasOwnProperty.call(o, k);
const plainObject = (v) => !!v && typeof v === 'object' && !Array.isArray(v) && Object.getPrototypeOf(v) === Object.prototype;
const exactKeys = (o, required, optional = []) => plainObject(o) && required.every((k) => has(o, k))
  && Object.keys(o).every((k) => required.includes(k) || optional.includes(k));
const utf8Length = (s) => { let n = 0; for (let i = 0; i < s.length; i++) { const c = s.charCodeAt(i); n += c < 0x80 ? 1 : c < 0x800 ? 2 : (c >= 0xd800 && c < 0xdc00) ? (i++, 4) : 3; } return n; };
// labels and names: no control characters (line breaks would break the one-line title), trimmed, bounded
const cleanText = (v, max) => (typeof v === 'string' && v.length <= max && !/[\u0000-\u001f\u007f]/.test(v) && v === v.trim() ? v : null);
const round1 = (x) => Math.round(x * 10) / 10;
const finite = (x, lim = 1e7) => typeof x === 'number' && Number.isFinite(x) && Math.abs(x) <= lim;
const json = (v) => JSON.stringify(v);
const tryJson = (text) => { try { return { ok: true, v: JSON.parse(text) }; } catch { return { ok: false }; } };

// ---- protein structure ---------------------------------------------------------------------------------------------------------------
export const STRUCTURE_STYLES = ['cartoon', 'sticks', 'surface'];
export const PDB_ID = /^[0-9][A-Za-z0-9]{3}$/;
export function normStructure(a) {
  const id = typeof a?.pdbId === 'string' && PDB_ID.test(a.pdbId) ? a.pdbId.toUpperCase() : null;
  return { pdbId: id, style: STRUCTURE_STYLES.includes(a?.style) ? a.style : 'cartoon' };
}
export const structureData = (a) => { const n = normStructure(a); return json({ pdbId: n.pdbId, style: n.style }); };
export const structureTitle = (a) => { const n = normStructure(a); return n.pdbId ? `Protein structure ${n.pdbId} (${n.style})` : 'Protein structure (no PDB ID)'; };
export function parseStructure(text) {
  const r = tryJson(text);
  if (!r.ok || !exactKeys(r.v, ['pdbId', 'style'])) return null;
  const n = normStructure(r.v);
  return n.pdbId === r.v.pdbId && n.style === r.v.style ? n : null;   // (lower-case ids are not "as written": the mirror writes upper case)
}

// ---- timer -----------------------------------------------------------------------------------------------------------------------------
// id: a stable random id written at insertion; it keys each person's LOCAL running state (localStorage), never anything shared
export const LOCAL_ID = /^[a-z][a-z0-9]{6,15}$/;
export const newId = (prefix) => `${prefix}${Array.from({ length: 10 }, () => '0123456789abcdefghijklmnopqrstuvwxyz'[Math.floor(Math.random() * 36)]).join('')}`;
export function normTimer(a) {
  const label = cleanText(a?.label, LIMITS.timerLabel) ?? '';
  const s = a?.seconds;
  return { timerId: typeof a?.timerId === 'string' && LOCAL_ID.test(a.timerId) ? a.timerId : null, label,
           seconds: Number.isInteger(s) && s >= 1 && s <= LIMITS.timerMax ? s : 60 };
}
export const timerData = (a) => { const n = normTimer(a); return json({ id: n.timerId, label: n.label, seconds: n.seconds }); };
export const clock = (sec) => { const s = Math.max(0, Math.ceil(sec)); const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = s % 60; return `${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:${String(r).padStart(2, '0')}`; };
export function humanDuration(sec) {
  const s = Math.round(sec), d = Math.floor(s / 86400), h = Math.floor((s % 86400) / 3600), m = Math.floor((s % 3600) / 60), r = s % 60;
  const parts = [d && `${d} d`, h && `${h} h`, m && `${m} min`, r && `${r} s`].filter(Boolean);
  return parts.length ? parts.join(' ') : '0 s';
}
export const timerTitle = (a) => { const n = normTimer(a); return `Timer${n.label ? `: ${n.label}` : ''} — ${humanDuration(n.seconds)}`; };
export function parseTimer(text) {
  const r = tryJson(text);
  if (!r.ok || !exactKeys(r.v, ['id', 'label', 'seconds'])) return null;
  const n = normTimer({ timerId: r.v.id, label: r.v.label, seconds: r.v.seconds });
  return n.timerId === r.v.id && n.label === r.v.label && n.seconds === r.v.seconds ? n : null;
}

// ---- multiple sequence alignment (FASTA) ---------------------------------------------------------------------------------------------
// The stored text is the FASTA as the user gave it, with line endings normalised to \n, trailing spaces of each line and leading /
// trailing blank lines removed (the dialog shows exactly this before storing it).
export const fastaText = (t) => String(t ?? '').replace(/\r\n?/g, '\n').split('\n').map((l) => l.replace(/[ \t]+$/, '')).join('\n').replace(/^\n+|\n+$/g, '');
const RESIDUES = /^[A-Za-z*.-]*$/;
// -> { seqs: [{ name, seq }], errors: [string], text }   (errors empty = valid; '' = an empty alignment, valid)
export function parseFasta(input) {
  const text = fastaText(input), errors = [], seqs = [];
  if (utf8Length(text) > LIMITS.alignmentBytes) errors.push(`The alignment is larger than ${LIMITS.alignmentBytes / 1024} KB.`);
  let cur = null;
  text.split('\n').forEach((line, i) => {
    if (errors.length > 20) return;
    if (line.startsWith('>')) {
      const name = line.slice(1).trim();
      if (!name) errors.push(`Line ${i + 1}: a sequence header needs a name.`);
      else if (name.length > LIMITS.alignmentName || /[\u0000-\u001f\u007f]/.test(name)) errors.push(`Line ${i + 1}: the name is longer than ${LIMITS.alignmentName} characters.`);
      cur = { name, seq: '' }; seqs.push(cur);
      return;
    }
    const r = line.replace(/[ \t]+/g, '');
    if (!r) return;
    if (!cur) { errors.push(`Line ${i + 1}: sequence text before the first ">name" header.`); return; }
    if (!RESIDUES.test(r)) errors.push(`Line ${i + 1}: only letters, "-", "." and "*" are allowed in a sequence.`);
    cur.seq += r;
  });
  if (seqs.length > LIMITS.alignmentSequences) errors.push(`${seqs.length} sequences: at most ${LIMITS.alignmentSequences} are allowed.`);
  const long = seqs.find((s) => s.seq.length > LIMITS.alignmentResidues);
  if (long) errors.push(`Sequence "${long.name.slice(0, 40)}" has ${long.seq.length} residues: at most ${LIMITS.alignmentResidues} are allowed.`);
  const empty = seqs.find((s) => !s.seq.length);
  if (empty) errors.push(`Sequence "${empty.name.slice(0, 40)}" is empty.`);
  return { seqs, errors, text };
}
export const normAlignment = (a) => { const f = typeof a?.fasta === 'string' ? parseFasta(a.fasta) : null; return { fasta: f && !f.errors.length && f.text === a.fasta ? a.fasta : '' }; };
export function alignmentTitle(a) {
  const { fasta } = normAlignment(a);
  if (!fasta) return 'Sequence alignment (empty)';
  const { seqs } = parseFasta(fasta), cols = Math.max(...seqs.map((s) => s.seq.length));
  return `Sequence alignment: ${seqs.length} sequence${seqs.length === 1 ? '' : 's'}, ${cols} column${cols === 1 ? '' : 's'}`;
}
export function parseAlignment(text) {
  const f = parseFasta(text);
  return !f.errors.length && f.text === text ? { fasta: text } : null;
}
// nucleotide scheme when every residue (gaps aside) is a nucleotide letter
export const isNucleotide = (seqs) => seqs.every((s) => /^[ACGTUNacgtun.*-]*$/.test(s.seq));

// ---- network (Cytoscape elements + saved views) ---------------------------------------------------------------------------------------
// Node attrs: elements (JSON text), lastView (a view id or null). Each saved view is a CHILD node obtNetworkView { viewId, name, data }
// (own Yjs element: concurrent saves of different views both survive; re-saving one view rewrites only that child).
// Mirror / Markdown payload (ONE JSON object): {"format":"obt-network/1","elements":[…],"views":[{"id","name","data":{…}}],"lastView":id|null}
export const NETWORK_FORMAT = 'obt-network/1';
export const ELEMENT_ID = /^[\w.:-]{1,64}$/;
// elements: [{ data: { id, label?, source?, target? } }] (nodes: no source/target; edges: both, to existing nodes); -> { errors, elements }
export function checkElements(els) {
  const errors = [];
  if (!Array.isArray(els)) return { errors: ['The data must be a JSON array of elements.'], elements: [] };
  if (els.length > LIMITS.networkElements) errors.push(`${els.length} elements: at most ${LIMITS.networkElements} are allowed.`);
  const ids = new Set(), nodes = new Set();
  els.forEach((e, i) => {
    if (errors.length > 20) return;
    const d = e?.data;
    if (!exactKeys(e, ['data']) || !exactKeys(d, ['id'], ['label', 'source', 'target'])) { errors.push(`Element ${i + 1}: expected {"data": {"id", "label"?, "source"?, "target"?}} and nothing else.`); return; }
    if (typeof d.id !== 'string' || !ELEMENT_ID.test(d.id)) { errors.push(`Element ${i + 1}: the id must be 1-64 letters, digits, "_", ".", ":" or "-".`); return; }
    if (ids.has(d.id)) errors.push(`Element ${i + 1}: the id "${d.id}" is used twice.`);
    ids.add(d.id);
    if (has(d, 'label') && cleanText(d.label, LIMITS.networkLabel) === null) errors.push(`Element ${i + 1}: the label must be one line of at most ${LIMITS.networkLabel} characters.`);
    const edge = has(d, 'source') || has(d, 'target');
    if (edge && !(typeof d.source === 'string' && typeof d.target === 'string')) errors.push(`Element ${i + 1}: an edge needs both "source" and "target".`);
    if (!edge) nodes.add(d.id);
  });
  if (!errors.length) els.forEach((e, i) => { const d = e.data; if (has(d, 'source') && (!nodes.has(d.source) || !nodes.has(d.target))) errors.push(`Element ${i + 1}: the edge refers to a node that does not exist.`); });
  if (!errors.length && utf8Length(elementsJson(els)) > LIMITS.networkElementsBytes) errors.push(`The elements are larger than ${LIMITS.networkElementsBytes / 1024} KB.`);
  return { errors: errors.slice(0, 20), elements: errors.length ? [] : els };
}
// canonical key order (id, label, source, target)
const elementOut = (e) => { const d = e.data, o = { id: d.id }; for (const k of ['label', 'source', 'target']) if (has(d, k)) o[k] = d[k]; return { data: o }; };
export const elementsJson = (els) => json(els.map(elementOut));
export function normElements(text) {
  const r = typeof text === 'string' ? tryJson(text) : { ok: false };
  if (!r.ok) return '[]';
  const c = checkElements(r.v);
  return c.errors.length || elementsJson(c.elements) !== text ? '[]' : text;
}
// a view's data: { name, zoom, pan: {x, y}, positions: { id: {x, y} } } (numbers rounded on the way in by viewJson). The name lives in
// the SAME attribute as the geometry, so two concurrent saves of one view never merge into a mix of both (one wins whole).
export function checkView(v) {
  if (!exactKeys(v, ['name', 'zoom', 'pan', 'positions']) || !validViewName(v.name) || !finite(v.zoom, 1000) || v.zoom < LIMITS.zoomMin || v.zoom > LIMITS.zoomMax) return false;
  if (!exactKeys(v.pan, ['x', 'y']) || !finite(v.pan.x) || !finite(v.pan.y) || !plainObject(v.positions)) return false;
  const keys = Object.keys(v.positions);
  if (keys.length > LIMITS.networkElements) return false;
  return keys.every((k) => ELEMENT_ID.test(k) && exactKeys(v.positions[k], ['x', 'y']) && finite(v.positions[k].x) && finite(v.positions[k].y));
}
export const viewJson = (v) => json({ name: v.name, zoom: Math.round(v.zoom * 1000) / 1000, pan: { x: round1(v.pan.x), y: round1(v.pan.y) },
  positions: Object.fromEntries(Object.keys(v.positions).sort().map((k) => [k, { x: round1(v.positions[k].x), y: round1(v.positions[k].y) }])) });
export function validViewName(n) { return typeof n === 'string' && n.length > 0 && cleanText(n, LIMITS.viewName) !== null; }
export function normView(a) {
  if (typeof a?.viewId !== 'string' || !LOCAL_ID.test(a.viewId)) return null;
  const r = typeof a?.data === 'string' && utf8Length(a.data) <= LIMITS.networkViewBytes ? tryJson(a.data) : { ok: false };
  return r.ok && checkView(r.v) && viewJson(r.v) === a.data ? { viewId: a.viewId, name: r.v.name, data: a.data } : null;   // null: unreadable
}
// views as readers show them: every valid child in document order (same names numbered "X (2)"), plus the unreadable ones (invalid,
// or a later child repeating an earlier child's id) as their child offsets
export const AUTO_LABEL = 'Automatic layout';
export function shownViews(children) {
  const views = [], ids = new Set(), bad = []; let unreadable = 0;
  for (const [i, c] of (children || []).entries()) {
    const v = normView(c);
    if (!v || ids.has(v.viewId)) { unreadable += 1; bad.push(i); continue; }
    ids.add(v.viewId); v.index = i;   // (the child index: display, replace and delete all resolve a view by it, never by id)
    views.push(v);
  }
  // labels: the first view of a name shows it as is; later ones get "name (k)", skipping every label already used (including a view
  // literally named "Overview (2)"), so no two entries look the same
  // ("Automatic layout" is the picker's own entry: a view with that name is always numbered)
  const used = new Set([AUTO_LABEL]), first = new Set();
  for (const v of views) if (!first.has(v.name) && v.name !== AUTO_LABEL) { first.add(v.name); used.add(v.name); v.label = v.name; }
  for (const v of views) {
    if (v.name !== AUTO_LABEL && v === views.find((x) => x.name === v.name)) continue;   // (the first of its name keeps the plain name)
    let k = 2; while (used.has(`${v.name} (${k})`)) k += 1;
    v.label = `${v.name} (${k})`; used.add(v.label);
  }
  return { views, unreadable, bad };
}
export const normNetwork = (a) => ({ elements: normElements(a?.elements), lastView: typeof a?.lastView === 'string' && LOCAL_ID.test(a.lastView) ? a.lastView : null });
const payload = (a, children) => { const n = normNetwork(a);
  return { format: NETWORK_FORMAT, elements: JSON.parse(n.elements), views: shownViews(children).views.map((v) => ({ id: v.viewId, data: JSON.parse(v.data) })), lastView: n.lastView }; };
export const networkData = (a, children) => json(payload(a, children));
export const networkMarkdown = (a, children) => JSON.stringify(payload(a, children), null, 1);
export function networkTitle(a, children) {
  const els = JSON.parse(normNetwork(a).elements), n = els.filter((e) => !has(e.data, 'source')).length, views = shownViews(children).views.length;
  return `Network: ${n} node${n === 1 ? '' : 's'}, ${els.length - n} edge${els.length - n === 1 ? '' : 's'}${views ? ` (${views} saved view${views === 1 ? '' : 's'})` : ''}`;
}
// payload text -> { attrs: { elements, lastView }, views: [{ viewId, data }] } | null (view ids unique).  exact: the mirror's own form only (HTML);
// loose: any JSON formatting (Markdown), still every value valid as written
export function parseNetwork(text, { exact = true } = {}) {
  const r = tryJson(text);
  // (no view-count limit when READING: LIMITS.networkViews caps creating a view, and two offline saves may legitimately exceed it;
  // the note's size limit bounds the rest)
  if (!r.ok || !exactKeys(r.v, ['format', 'elements', 'views', 'lastView']) || r.v.format !== NETWORK_FORMAT || !Array.isArray(r.v.views)) return null;
  const c = checkElements(r.v.elements);
  if (c.errors.length) return null;
  if (r.v.lastView !== null && !(typeof r.v.lastView === 'string' && LOCAL_ID.test(r.v.lastView))) return null;
  const views = [];
  for (const v of r.v.views) {
    if (!exactKeys(v, ['id', 'data']) || !checkView(v.data)) return null;
    const nv = normView({ viewId: v.id, data: viewJson(v.data) });
    if (!nv || views.some((x) => x.viewId === nv.viewId)) return null;
    views.push({ viewId: nv.viewId, data: nv.data });
  }
  const out = { attrs: { elements: elementsJson(c.elements), lastView: r.v.lastView }, views };
  if (exact && networkData(out.attrs, views) !== text) return null;
  return out;
}

// ---- aggregate time ------------------------------------------------------------------------------------------------------------------
const UNIT = { s: 1, sec: 1, secs: 1, second: 1, seconds: 1, min: 60, mins: 60, minute: 60, minutes: 60, h: 3600, hr: 3600, hrs: 3600, hour: 3600, hours: 3600, d: 86400, day: 86400, days: 86400 };
// "1:30 h" (h:mm), "0:45 min" (m:ss), "1:30:00 h"; "2.5 h", "90 min", "10-15 min" (a range: counts its upper bound)
const DURATION = /(?<![\w.:])(?<!\d,)(?:(\d{1,3}):([0-5]\d)(?::([0-5]\d))?[ \t\u00a0]*(h|hr|hrs|hours?|min|mins|minutes?)|(\d+(?:[.,]\d+)?|\.\d+)(?:[ \t\u00a0]*[-–][ \t\u00a0]*(\d+(?:[.,]\d+)?|\.\d+))?[ \t\u00a0]*(s|secs?|seconds?|min|mins|minutes?|h|hrs?|hours?|d|days?))(?![\w])/gi;
// -> { seconds, count, ranges }
export function sumDurations(text) {
  const str = String(text || ''), found = []; let m;
  DURATION.lastIndex = 0;
  while ((m = DURATION.exec(str))) {
    let v, range = false;
    if (m[1] !== undefined) {
      const u = m[4].toLowerCase(), a = +m[1], b = +m[2];
      if (m[3] !== undefined && !u.startsWith('h')) continue;            // "1:30:15 min" is not a duration (h:mm:ss needs an hour unit)
      v = u.startsWith('h') ? a * 3600 + b * 60 + (m[3] !== undefined ? +m[3] : 0) : a * 60 + b;
    } else {
      // ("3D-printed", "16S rRNA", "1H NMR": a single upper-case letter glued to the number is not a time unit)
      if (/^[SDH]$/.test(m[7]) && /\d$/.test(m[0].slice(0, -1))) continue;
      const num = (x) => parseFloat(x.replace(',', '.'));
      v = (m[6] !== undefined ? Math.max(num(m[5]), num(m[6])) : num(m[5])) * UNIT[m[7].toLowerCase()];   // (a range counts its larger end)
      if (!Number.isFinite(v) || v > 1e12) continue;
      range = m[6] !== undefined;
    }
    found.push({ start: m.index, end: m.index + m[0].length, v, range });
  }
  // "1 h 30 min": components separated only by spaces are ONE compound duration (summed)
  const groups = [];
  for (const f of found) {
    const g = groups[groups.length - 1];
    if (g && !g.range && !f.range && /^[ \t\u00a0]+$/.test(str.slice(g.end, f.start))) { g.v += f.v; g.end = f.end; } else groups.push({ ...f });
  }
  // "1 h–90 min", "1 h 30 min–2 h": two durations joined only by a dash are ONE range (its larger end)
  let seconds = 0, count = 0, ranges = 0;
  for (let i = 0; i < groups.length; i++) {
    const a = groups[i], b = groups[i + 1];
    if (b && !a.range && !b.range && /^[ \t\u00a0]*[-–][ \t\u00a0]*$/.test(str.slice(a.end, b.start))) { seconds += Math.max(a.v, b.v); count += 1; ranges += 1; i += 1; continue; }
    seconds += a.v; count += 1; if (a.range) ranges += 1;
  }
  return { seconds, count, ranges };   // (unrounded: callers add several runs and round once for display)
}
