// SPDX-License-Identifier: MPL-2.0
// Column formulas in Notes: stored HTML <-> Yjs. Synthetic content only.
// Run: apptainer exec --bind <addon>/sync:/sync --pwd /sync node22.sif node test/formula_notes_convert.mjs
import * as Y from 'yjs';
import { htmlToUpdate, ydocToHtml, ydocToJson, restoredState, mentionedUsers, schemaIssues } from '../convert.bundle.mjs';

let pass = 0, fail = 0;
const ok = (name, cond, detail = '') => { if (cond) pass++; else { fail++; console.log(`FAIL ${name} ${detail}`); } };
const docFrom = (update) => { const d = new Y.Doc(); Y.applyUpdate(d, update); return d; };

const table = (rows) => `<table><tbody>${rows}</tbody></table>`;
const src = table('<tr><th><p>MW</p></th><th><p>Vol</p></th><th><p>Mass</p><p class="obt-formula">[MW] * [Vol] &lt;= 1</p></th></tr>'
  + '<tr><td><p>2</p></td><td><p>0.25</p></td><td><p><span class="obt-calc">STALE</span></p></td></tr>')
  .replace('[MW] * [Vol] &lt;= 1', '[MW] * [Vol]');
const a = htmlToUpdate(src);
ok('not lossy', !a.report.lossy, JSON.stringify(a.report));
const doc = docFrom(a.update);
ok('no schema issues', schemaIssues(doc).length === 0, JSON.stringify(schemaIssues(doc)));
const rows = ydocToJson(doc).content[0].content;
ok('attribute restored', rows[0].content[2].attrs.obtFormula === '[MW] * [Vol]', JSON.stringify(rows[0].content[2].attrs));
ok('computed cell is empty in the document', !JSON.stringify(rows[1].content[2]).includes('STALE'), JSON.stringify(rows[1].content[2]));
const html = ydocToHtml(doc);
ok('mirror has the formula line', html.includes('<p>Mass</p><p class="obt-formula">[MW] * [Vol]</p></th>'), html);
ok('mirror has the computed value', html.includes('<span class="obt-calc">0.5</span>'), html);
const b = htmlToUpdate(html);
ok('mirror round trip not lossy', !b.report.lossy, JSON.stringify(b.report));
ok('mirror round trip stable', ydocToHtml(docFrom(b.update)) === html);
const restored = restoredState(a.update);
ok('restore', restored.issues.length === 0 && restored.html === html, JSON.stringify(restored.issues));

const special = htmlToUpdate(table('<tr><th><p>A</p></th><th><p>B</p><p class="obt-formula">IF([A] &lt; 2, "&lt;two&gt; &amp; up", [A])</p></th></tr><tr><td><p>1</p></td><td><p></p></td></tr>'));
const specialHtml = ydocToHtml(docFrom(special.update));
ok('escaping (a text result is #VALUE)', !special.report.lossy && specialHtml.includes('IF([A] &lt; 2, "&lt;two&gt; &amp; up", [A])') && specialHtml.includes('<span class="obt-calc">#VALUE</span></p></td></tr>'), `${JSON.stringify(special.report)} ${specialHtml}`);

// what a concurrent edit left in a computed cell is never written to the mirror, nor mentioned
const raced = docFrom(a.update);
const fragment = raced.getXmlFragment('default');
const texts = [];
(function walk(x) { if (x.nodeName === 'tableCell') texts.push(x); else x.toArray?.().forEach(walk); })(fragment);
const mention = new Y.XmlElement('mention');
mention.setAttribute('kind', 'user'); mention.setAttribute('id', 'a1B');
texts[2].get(0).insert(0, [new Y.XmlText('RACED'), mention]);
ok('raced content not shown', !ydocToHtml(raced).includes('RACED') && ydocToHtml(raced) === html, ydocToHtml(raced));
ok('raced mention ignored', mentionedUsers(raced).length === 0, JSON.stringify(mentionedUsers(raced)));

const plain = table('<tr><th><p>a := 1</p></th></tr><tr><td><p>x</p></td></tr>');
ok('existing text is never converted', ydocToHtml(docFrom(htmlToUpdate(plain).update)).includes('<p>a := 1</p>'));

console.log(`SUMMARY: ${pass}/${pass + fail} passed`);
process.exit(fail ? 1 : 0);
