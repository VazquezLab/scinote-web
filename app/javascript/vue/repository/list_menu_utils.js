// Nested menus and open lists for inventory list columns (fork, owner 2026-12-30). Pure helpers shared by the table cell editor and the
// item card: grouping options by the column's `tree`, and ranking suggestions for an open list (e.g. Species).

export const squish = (text) => String(text ?? '').replace(/\s+/g, ' ').trim();

// items: [[id, label], ...]; tree: [{ label, items: [labels], groups: [...] }]. Returns groups with options [[id, label]] in tree order;
// options not placed in the tree go to a final "Other" group (merged into an existing top-level "Other" group if there is one).
export function buildGroups(items, tree, otherLabel = 'Other') {
  const byLabel = new Map(items.map((item) => [item[1], item]));
  const placed = new Set();
  const walk = (groups) => (Array.isArray(groups) ? groups : []).map((group) => {
    const options = (group.items || []).map((label) => byLabel.get(label)).filter(Boolean);
    options.forEach((option) => placed.add(option[0]));
    return { label: group.label, options, groups: walk(group.groups) };
  }).filter((group) => group.options.length > 0 || group.groups.length > 0);
  const groups = walk(tree);
  const rest = items.filter((item) => !placed.has(item[0]));
  if (rest.length > 0) {
    const other = groups.find((group) => group.label.toLowerCase() === otherLabel.toLowerCase());
    if (other) other.options = other.options.concat(rest);
    else groups.push({ label: otherLabel, options: rest, groups: [] });
  }
  return groups;
}

// Every option with its group path, in menu order (for search results and keyboard order).
export function flattenGroups(groups, path = []) {
  return groups.flatMap((group) => {
    const here = path.concat(group.label);
    return group.options.map((option) => ({ option, path: here })).concat(flattenGroups(group.groups, here));
  });
}

const trigrams = (text) => {
  const padded = `  ${text.toLowerCase()} `;
  const set = new Set();
  for (let i = 0; i < padded.length - 2; i += 1) set.add(padded.slice(i, i + 3));
  return set;
};

// Trigram similarity (as PostgreSQL pg_trgm): shared / (a + b - shared).
export function similarity(a, b) {
  const ta = trigrams(a);
  const tb = trigrams(b);
  let shared = 0;
  ta.forEach((t) => { if (tb.has(t)) shared += 1; });
  return shared / (ta.size + tb.size - shared || 1);
}

// At most `limit` suggestions: exact, then starts with, then a word starts with, then contains, then (from 3 typed characters) similar
// spellings (typos). Case-insensitive, spaces squished.
export function rankSuggestions(items, query, limit = 5) {
  const q = squish(query).toLowerCase();
  if (!q) return [];
  const scored = items.map((item) => {
    const label = squish(item[1]).toLowerCase();
    let rank = null;
    if (label === q) rank = 0;
    else if (label.startsWith(q)) rank = 1;
    else if (label.split(/[\s(),;/-]+/).some((word) => word.startsWith(q))) rank = 2;
    else if (label.includes(q)) rank = 3;
    else if (q.length >= 3) {
      const sim = Math.max(similarity(label, q), ...label.split(' ').map((word) => similarity(word, q)));
      if (sim >= 0.3) rank = 4 - sim; // 3.0 .. 3.7, better similarity first
    }
    return { item, rank };
  }).filter((entry) => entry.rank !== null);
  scored.sort((a, b) => a.rank - b.rank || a.item[1].localeCompare(b.item[1]));
  return scored.slice(0, limit).map((entry) => entry.item);
}

// An existing option equal to the typed text (case and spaces ignored), or undefined.
export function exactOption(items, text) {
  const q = squish(text).toLowerCase();
  return items.find((item) => squish(item[1]).toLowerCase() === q);
}

// ---- ontology-backed options (fork, plan .trial/plans/ontology-menus/plan-v4.md) ----

// Items as [id (integer), label, curie or null], from [[id, label, curie?]] arrays or { id|value, label, curie } objects.
export function normalizeItems(input) {
  return (Array.isArray(input) ? input : []).map((item) => {
    if (Array.isArray(item)) return [Number(item[0]), item[1], item[2] || null];
    return [Number(item.id ?? item.value), item.label, item.curie || null];
  }).filter((item) => Number.isFinite(item[0]));
}

// A typed UBERON / CL ID in any accepted spelling -> "UBERON:0002107" (7 digits, zero-padded), else null.
// UBERON:0002107, uberon_0002107, "UBERON 2107", CL:57 ... ; non-numeric or longer than 7 digits -> null.
export function normalizeCurie(text) {
  const m = String(text ?? '').trim().match(/^(uberon|cl)\s*[:_ ]\s*(\d{1,7})$/i);
  if (!m) return null;
  return `${m[1].toUpperCase()}:${m[2].padStart(7, '0')}`;
}

// The OBO PURL of a CURIE (opens the ontology browser): UBERON:0002107 -> http://purl.obolibrary.org/obo/UBERON_0002107
export function purlFor(curie) {
  return curie ? `http://purl.obolibrary.org/obo/${String(curie).replace(':', '_')}` : null;
}

// True when the column is bound to an ontology (metadata.ontology with a scope).
export function ontologyScope(metadata) {
  const o = metadata?.ontology;
  return o && (o.scope === 'anatomy' || o.scope === 'cell') ? o.scope : null;
}
