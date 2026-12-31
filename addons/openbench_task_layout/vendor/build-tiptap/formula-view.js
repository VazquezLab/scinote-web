// SPDX-License-Identifier: MPL-2.0
// What Notes and step tables share to show and set a column formula: the typeset equation (native MathML built with DOM
// APIs, never HTML strings), its hover tip and the small popover.
import { FormulaError, parse, validName } from './formula.js';

export const ICON = '\u{F0FC9}';           // "this column has a formula" (Nerd Font)
export const ICON_BUTTON = '\u{F0FC8}';    // "make this a formula column"
const FONT = "'MesloLGS Nerd Font Mono', monospace";

const MATHML = 'http://www.w3.org/1998/Math/MathML';
const math = (tag, ...children) => {
  const el = document.createElementNS(MATHML, tag);
  el.append(...children);
  return el;
};
const mo = (t) => math('mo', t);

const PRECEDENCE = { '=': 1, '<>': 1, '<': 1, '>': 1, '<=': 1, '>=': 1, '+': 2, '-': 2, '*': 3, '/': 6, '^': 5 };
const SYMBOL = { '<>': '\u2260', '<=': '\u2264', '>=': '\u2265', '*': '\u00d7', '-': '\u2212' };
const precedence = (n) => (n.k === 'bin' ? PRECEDENCE[n.op] : n.k === 'neg' ? 4 : 6);

function typeset(node, min = 0) {
  let out;
  if (node.k === 'num') out = math('mn', node.v);
  else if (node.k === 'col') out = math('mtext', node.name);
  else if (node.k === 'neg') out = math('mrow', mo('\u2212'), typeset(node.a, 4));
  else if (node.k === 'bin') {
    if (node.op === '/') out = math('mfrac', typeset(node.a), typeset(node.b));
    else if (node.op === '^') out = math('msup', typeset(node.a, 6), typeset(node.b));
    else {
      const p = PRECEDENCE[node.op];
      // the right side of a same-level operator was written in parentheses: a - (b + c)
      out = math('mrow', typeset(node.a, p === 1 ? 2 : p), mo(SYMBOL[node.op] || node.op), typeset(node.b, p + 1));
    }
  } else if (node.fn === 'SUM') out = math('mrow', mo('\u2211'), typeset(node.args[0]));
  else {
    const args = node.args.flatMap((a, i) => (i ? [mo(','), typeset(a)] : [typeset(a)]));
    out = math('mrow', math('mi', node.fn === 'ISBLANK' ? 'isblank' : node.fn.toLowerCase()), mo('('), ...args, mo(')'));
  }
  return precedence(node) < min ? math('mrow', mo('('), out, mo(')')) : out;
}

// name = expression; an expression that cannot be read is shown as text
export function equation(name, expr) {
  let right;
  try { right = typeset(parse(expr)); } catch (e) {
    if (!(e instanceof FormulaError)) throw e;
    right = math('mtext', expr);
  }
  const el = math('math', math('mrow', math('mtext', name), mo('='), right));
  el.setAttribute('display', 'block');
  return el;
}

export function h(tag, attrs = {}, ...children) {
  const el = document.createElement(tag);
  Object.entries(attrs).forEach(([k, v]) => {
    if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (v !== null && v !== undefined && v !== false) el.setAttribute(k, v === true ? '' : v);
  });
  el.append(...children.filter((c) => c !== null && c !== false));
  return el;
}

const STYLES = `
.obt-fx-tip, .obt-fx-pop { position: fixed; z-index: 10050; background: #fff; background: light-dark(#fff, #1b212b); color: #1d2939; color: light-dark(#1d2939, #e5e7eb); border: 1px solid #d0d5dd; border: 1px solid light-dark(#d0d5dd, #343c49);
  border-radius: 6px; box-shadow: 0 6px 20px rgba(16, 24, 40, .16); font-size: 14px; }
.obt-fx-tip { padding: 8px 12px; pointer-events: none; max-width: min(520px, 92vw); }
.obt-fx-pop { padding: 12px; width: 360px; max-width: 94vw; display: flex; flex-direction: column; gap: 8px; }
.obt-fx-pop label { font-weight: 600; margin: 0; }
.obt-fx-pop input, .obt-fx-pop textarea { width: 100%; border: 1px solid #d0d5dd; border: 1px solid light-dark(#d0d5dd, #6b7486); border-radius: 4px; padding: 4px 8px;
  font-family: ${FONT}; font-size: 13px; background: #fff; background: light-dark(#fff, #1b212b); color: inherit; }
.obt-fx-chips { display: flex; flex-wrap: wrap; gap: 4px; max-height: 96px; overflow: auto; }
.obt-fx-chips button { border: 1px solid #d0d5dd; border: 1px solid light-dark(#d0d5dd, #6b7486); border-radius: 10px; background: #f2f4f7; background: light-dark(#f2f4f7, #14181f); padding: 0 8px; font-size: 12px; color: inherit; }
.obt-fx-preview { min-height: 28px; overflow: auto; }
.obt-fx-error { color: #b42318; color: light-dark(#b42318, #f99080); font-size: 12px; min-height: 16px; }
.obt-fx-actions { display: flex; gap: 8px; justify-content: flex-end; }
.obt-fx-actions button { border: 1px solid #d0d5dd; border: 1px solid light-dark(#d0d5dd, #6b7486); border-radius: 4px; background: #fff; background: light-dark(#fff, #1b212b); padding: 4px 12px; color: inherit; }
.obt-fx-actions button[data-primary] { background: #2563eb; border-color: #2563eb; color: #fff; }
.obt-fx-actions button[data-remove] { margin-right: auto; }
.obt-fx-button { position: fixed; z-index: 10040; border: 1px solid #d0d5dd; border: 1px solid light-dark(#d0d5dd, #6b7486); border-radius: 4px; background: #fff; background: light-dark(#fff, #1b212b); color: #1d2939; color: light-dark(#1d2939, #e5e7eb);
  font-family: ${FONT}; font-size: 16px; line-height: 1; padding: 4px 6px; cursor: pointer; }
.obt-fx-head::after { content: ' ${ICON}'; font-family: ${FONT}; font-weight: normal; }
`;

export function styles() {
  if (document.getElementById('obt-fx-styles')) return;
  const nonce = document.querySelector('meta[name="csp-nonce"]')?.content;
  document.head.append(h('style', { id: 'obt-fx-styles', nonce }, STYLES));
}

function place(el, rect) {
  document.body.append(el);
  const { width, height } = el.getBoundingClientRect();
  const left = Math.max(8, Math.min(rect.left, window.innerWidth - width - 8));
  const below = rect.bottom + 6;
  el.style.left = `${left}px`;
  el.style.top = `${below + height > window.innerHeight - 8 ? Math.max(8, rect.top - height - 6) : below}px`;
}

let tip = null;
export function hideTip() {
  tip?.remove();
  tip = null;
}
export function showTip(rect, name, expr) {
  hideTip();
  styles();
  tip = h('div', { class: 'obt-fx-tip', role: 'tooltip' }, equation(name, expr));
  place(tip, rect);
}

let popover = null;
export function closePopover() {
  popover?.cleanup();
  popover = null;
}

// { rect, name, expr, names: other column names, filled: the column has values, apply(name, expr), remove() }
export function openPopover({ rect, name, expr, names, filled, apply, remove }) {
  closePopover();
  hideTip();
  styles();
  const nameInput = h('input', { type: 'text', value: name, 'aria-label': 'Column name', readonly: name !== '' && validName(name) });
  const input = h('textarea', { rows: 2, 'aria-label': 'Formula', spellcheck: 'false', placeholder: '[Column] * 2' });
  input.value = expr || '';
  const preview = h('div', { class: 'obt-fx-preview', 'aria-live': 'polite' });
  const error = h('div', { class: 'obt-fx-error', role: 'alert' });
  let confirmed = false;

  const check = () => {
    const column = nameInput.value.trim();
    const text = input.value.trim();
    preview.replaceChildren();
    if (!validName(column)) return column ? 'A column name cannot contain [ ] | or :=' : 'Give the column a name';
    if (names.includes(column)) return 'Another column has this name';
    if (!text) return 'Write a formula';
    try {
      const unknown = [...text.matchAll(/\[([^\[\]|]*)\]/g)].map((m) => m[1].trim()).find((n) => n !== column && !names.includes(n));
      parse(text);
      preview.append(equation(column, text));
      return unknown === undefined ? '' : `There is no column named "${unknown}"`;
    } catch (e) {
      if (!(e instanceof FormulaError)) throw e;
      return e.message;
    }
  };
  const update = () => { confirmed = false; submit.textContent = 'Apply'; error.textContent = input.value ? check() : ''; };
  const run = () => {
    const message = check();
    error.textContent = message;
    if (message) return;
    if (filled && !confirmed) {
      confirmed = true;
      error.textContent = 'The values in this column will be replaced by the formula.';
      submit.textContent = 'Replace values';
      return;
    }
    const args = [nameInput.value.trim(), input.value.trim().replace(/\s+/g, ' ')];
    closePopover();
    apply(...args);
  };

  const submit = h('button', { type: 'button', 'data-primary': true, onclick: run }, 'Apply');
  const chips = h('div', { class: 'obt-fx-chips' }, ...names.filter(validName).map((n) => h('button', {
    type: 'button',
    onclick: () => {
      input.setRangeText(`[${n}]`, input.selectionStart, input.selectionEnd, 'end');
      input.focus();
      update();
    }
  }, n)));
  const el = h('div', { class: 'obt-fx-pop', role: 'dialog', 'aria-label': 'Column formula' },
    h('label', {}, 'Column formula'), nameInput, input, chips, preview, error,
    h('div', { class: 'obt-fx-actions' },
      remove ? h('button', { type: 'button', 'data-remove': true, onclick: () => { closePopover(); remove(); } }, 'Remove formula') : null,
      h('button', { type: 'button', onclick: closePopover }, 'Cancel'), submit));

  input.addEventListener('input', update);
  nameInput.addEventListener('input', update);
  el.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') { e.preventDefault(); closePopover(); }
    if (e.key === 'Enter' && !e.shiftKey && e.target.tagName !== 'BUTTON') { e.preventDefault(); run(); }
  });
  // the table and the editor listen on the document: keys and clicks in here are not theirs
  ['keydown', 'keyup', 'keypress', 'mousedown', 'mouseup', 'click', 'touchstart', 'paste', 'copy', 'cut'].forEach((type) => {
    el.addEventListener(type, (e) => e.stopPropagation());
  });
  const outside = (e) => { if (!el.contains(e.target)) closePopover(); };
  document.addEventListener('mousedown', outside, true);
  popover = { cleanup: () => { document.removeEventListener('mousedown', outside, true); el.remove(); } };
  place(el, rect);
  if (expr) preview.append(equation(name, expr));
  (name ? input : nameInput).focus();
}
