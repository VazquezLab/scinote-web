// SPDX-License-Identifier: MPL-2.0
// SciNote mention tokens (any label, incl. real names in legacy notes) -> mention nodes in a ProseMirror JSON document; the label is
// dropped (names are never stored). Code (code blocks and the inline code mark) stays LITERAL: a token there is example text.
// Shared by the server conversion (convert.js) and the browser's Markdown import.
export const TOKEN = /\[@[^~\]\n]*~([0-9a-zA-Z]{1,12})\]|\[#[^~\]\n]*~rep_item~([0-9a-zA-Z]{1,12})\]/g;
export function splitTokens(node, parentType) {
  if (!node.content) return node;
  const out = [];
  for (const child of node.content) {
    // code, and callout titles (detailsSummary holds text only), keep token text literal
    const inCode = node.type === 'codeBlock' || parentType === 'codeBlock' || node.type === 'detailsSummary' || (child.marks || []).some((m) => m.type === 'code');
    if (child.type !== 'text' || inCode) { out.push(splitTokens(child, node.type)); continue; }
    let last = 0; const s = child.text; TOKEN.lastIndex = 0; let m;
    while ((m = TOKEN.exec(s))) {
      const [kind, id] = m[1] ? ['user', m[1]] : ['item', m[2]];
      if (m.index > last) out.push({ ...child, text: s.slice(last, m.index) });
      out.push({ type: 'mention', attrs: { kind, id } });
      last = m.index + m[0].length;
    }
    if (last === 0) out.push(child); else if (last < s.length) out.push({ ...child, text: s.slice(last) });
  }
  return { ...node, content: out };
}
