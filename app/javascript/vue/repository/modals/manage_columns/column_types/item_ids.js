// Manage columns (fork, plan ontology-menus v4): send each retained option's id with its text so a renamed option keeps its row (and its
// ontology ID). originals: [{ id, label }] as loaded; lines: the edited option texts in order. A line equal to an original keeps that id;
// otherwise the original at the same position, if its text is gone, is taken as renamed; anything else is a new option (no id).
export function itemsWithIds(originals, lines) {
  const remaining = new Map();
  (originals || []).forEach((o) => { if (!remaining.has(o.label)) remaining.set(o.label, o); });
  const result = lines.map((data) => {
    const same = remaining.get(data);
    if (same) { remaining.delete(data); return { id: same.id, data }; }
    return { data };
  });
  const lineSet = new Set(lines);
  result.forEach((item, i) => {
    if (item.id) return;
    const original = (originals || [])[i];
    if (original && !lineSet.has(original.label) && remaining.get(original.label) === original) {
      remaining.delete(original.label);
      item.id = original.id;
    }
  });
  return result;
}
