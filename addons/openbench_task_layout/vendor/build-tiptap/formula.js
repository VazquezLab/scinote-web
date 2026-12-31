// SPDX-License-Identifier: MPL-2.0
// Column formulas of Notes and step / result tables: the one evaluator (hand-written parser, no eval, decimal.js).
// OUTPUT IS A FROZEN CONTRACT (test/fixtures/formula_golden.json): never change the result for an existing input.
//
// Language: numbers, [Column Name], + - * / ^, parentheses, = <> < > <= >=, IF(c, a[, b]), ISBLANK(x), ROUND(x[, places]),
// MIN(..), MAX(..), SUM([Column]), FILL(total). Comparisons give 1 / 0. Function names are case-insensitive.
// Values: blank, number, text (#VALUE in arithmetic) or error (#VALUE #DIV/0 #REF #CYCLE), which propagates.
// - arithmetic on a blank operand is blank; IF is lazy (blank condition: blank); MIN / MAX / SUM skip blanks (SUM of blanks: 0)
// - a row whose non-formula cells are all empty stays blank
// - FILL(t) = t minus the numeric values of the other rows of the same column; two FILL rows in a column: #VALUE
// - precision 34; `^` needs an integer exponent |n| <= 100; expression <= 500 characters
// - shown with up to 6 significant digits, unless the whole formula is a ROUND call
import Decimal from 'decimal.js';

const D = Decimal.clone({ precision: 34, rounding: Decimal.ROUND_HALF_UP });
export const MAX_EXPRESSION = 500;
const MAX_EXPONENT = 1000;   // of any number: keeps a result a short string
const FUNCTIONS = { IF: [2, 3], ISBLANK: [1, 1], ROUND: [1, 2], MIN: [1, 64], MAX: [1, 64], SUM: [1, 1], FILL: [1, 1] };
const NUMBER = /^[+-]?(\d+(\.\d*)?|\.\d+)([eE][+-]?\d{1,4})?$/;

export class FormulaError extends Error {}

const err = (code) => ({ err: code });
const TEXT = Object.freeze({ text: true });
const isError = (v) => v !== null && typeof v.err === 'string';

// ---------------------------------------------------------------- parser

export function tokenize(src) {
  const re = /\s*(?:((?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d{1,4})?)|\[([^\[\]|]*)\]|([A-Za-z]+)|(<>|<=|>=|[-+*/^=<>(),]))/y;
  const tokens = [];
  const end = src.replace(/\s+$/, '').length;
  while (re.lastIndex < end) {
    const at = re.lastIndex;
    const m = re.exec(src);
    if (!m) throw new FormulaError(`unexpected "${src.slice(at).trim().slice(0, 20)}"`);
    const e = re.lastIndex;
    if (m[1] !== undefined) tokens.push({ t: 'num', v: m[1], s: e - m[1].length, e });
    else if (m[2] !== undefined) tokens.push({ t: 'col', v: m[2].trim(), s: e - m[2].length - 2, e });
    else if (m[3] !== undefined) tokens.push({ t: 'fn', v: m[3].toUpperCase(), s: e - m[3].length, e });
    else tokens.push({ t: m[4], s: e - m[4].length, e });
  }
  return tokens;
}

// AST: {k:'num', v} {k:'col', name} {k:'neg', a} {k:'bin', op, a, b} {k:'call', fn, args}
export function parse(expression) {
  const src = String(expression);
  if (src.length > MAX_EXPRESSION) throw new FormulaError(`formula longer than ${MAX_EXPRESSION} characters`);
  const tokens = tokenize(src);
  let i = 0;
  const peek = () => tokens[i]?.t;
  const expect = (t) => {
    if (peek() !== t) throw new FormulaError(tokens[i] ? `expected "${t}"` : `"${t}" is missing`);
    i += 1;
  };
  const comparison = () => {
    const a = sum();
    const op = peek();
    if (!['=', '<>', '<', '>', '<=', '>='].includes(op)) return a;
    i += 1;
    return { k: 'bin', op, a, b: sum() };
  };
  const chain = (next, ops) => () => {
    let a = next();
    while (ops.includes(peek())) {
      const op = tokens[i++].t;
      a = { k: 'bin', op, a, b: next() };
    }
    return a;
  };
  const unary = () => {
    if (peek() === '-') { i += 1; return { k: 'neg', a: unary() }; }
    if (peek() === '+') { i += 1; return unary(); }
    return power();
  };
  const power = () => {
    const a = primary();
    if (peek() !== '^') return a;
    i += 1;
    return { k: 'bin', op: '^', a, b: unary() };
  };
  const primary = () => {
    const tok = tokens[i++];
    if (!tok) throw new FormulaError('formula is incomplete');
    if (tok.t === 'num') return { k: 'num', v: tok.v };
    if (tok.t === 'col') {
      if (!tok.v) throw new FormulaError('empty column name []');
      return { k: 'col', name: tok.v };
    }
    if (tok.t === '(') {
      const a = comparison();
      expect(')');
      return a;
    }
    if (tok.t !== 'fn') throw new FormulaError(`unexpected "${tok.t}"`);
    const arity = Object.hasOwn(FUNCTIONS, tok.v) ? FUNCTIONS[tok.v] : null;
    if (!arity) throw new FormulaError(`unknown word "${tok.v.slice(0, 20)}" (column names go in [ ])`);
    expect('(');
    const args = [];
    if (peek() !== ')') {
      args.push(comparison());
      while (peek() === ',') { i += 1; args.push(comparison()); }
    }
    expect(')');
    if (args.length < arity[0] || args.length > arity[1]) throw new FormulaError(`wrong number of arguments for ${tok.v}`);
    if (tok.v === 'SUM' && args[0].k !== 'col') throw new FormulaError('SUM takes one column: SUM([Name])');
    return { k: 'call', fn: tok.v, args };
  };
  const product = chain(unary, ['*', '/']);
  const sum = chain(product, ['+', '-']);

  if (!tokens.length) throw new FormulaError('formula is empty');
  const ast = comparison();
  if (i < tokens.length) throw new FormulaError('unexpected text after the formula');
  checkFill(ast, true);
  return ast;
}

// FILL gives "whatever is left", so it may only be the whole formula or an IF branch
function checkFill(node, allowed) {
  if (node.k === 'neg') checkFill(node.a, false);
  if (node.k === 'bin') { checkFill(node.a, false); checkFill(node.b, false); }
  if (node.k !== 'call') return;
  if (node.fn === 'FILL' && !allowed) throw new FormulaError('FILL must be the whole formula or a branch of IF');
  node.args.forEach((a, n) => checkFill(a, allowed && node.fn === 'IF' && n > 0));
}

// every column name the formula reads
export function references(ast, into = new Set()) {
  if (ast.k === 'col') into.add(ast.name);
  if (ast.k === 'neg') references(ast.a, into);
  if (ast.k === 'bin') { references(ast.a, into); references(ast.b, into); }
  if (ast.k === 'call') ast.args.forEach((a) => references(a, into));
  return into;
}

// renames [Old] references, leaving the rest of the text as typed
export function renameReferences(expression, renames) {
  let tokens;
  try { tokens = tokenize(String(expression)); } catch { return String(expression); }
  return tokens.filter((t) => t.t === 'col' && Object.hasOwn(renames, t.v)).reverse()
    .reduce((s, t) => `${s.slice(0, t.s)}[${renames[t.v]}]${s.slice(t.e)}`, String(expression));
}

export const validName = (name) => name !== '' && !/[\[\]|]|:=/.test(name);

// "Name := expression" -> { name, expr } (expr '' means: remove the formula), else null
export function parseHeader(text) {
  const s = String(text ?? '');
  const at = s.indexOf(':=');
  if (at < 0) return null;
  const name = s.slice(0, at).trim();
  return validName(name) ? { name, expr: s.slice(at + 2).trim() } : null;
}

// ---------------------------------------------------------------- evaluator

export function cellValue(raw) {
  const s = raw === null || raw === undefined ? '' : String(raw).trim();
  if (s === '') return null;
  if (!NUMBER.test(s)) return TEXT;
  return bounded(new D(s));
}

function bounded(d) {
  if (!d.isFinite() || Math.abs(d.e) > MAX_EXPONENT) return err('#VALUE');
  return d;
}

// the error of the first bad operand, else undefined
function bad(...values) {
  return values.find((v) => v !== null && isError(v)) || (values.includes(TEXT) ? err('#VALUE') : undefined);
}

const truth = (b) => new D(b ? 1 : 0);

function operate(op, a, b) {
  const wrong = bad(a, b);
  if (wrong) return wrong;
  if (a === null || b === null) return null;
  switch (op) {
    case '+': return bounded(a.plus(b));
    case '-': return bounded(a.minus(b));
    case '*': return bounded(a.times(b));
    case '/': return b.isZero() ? err('#DIV/0') : bounded(a.div(b));
    case '^':
      if (!b.isInteger() || b.abs().gt(100)) return err('#VALUE');
      return a.isZero() && b.isNegative() ? err('#DIV/0') : bounded(a.pow(b));
    case '=': return truth(a.eq(b));
    case '<>': return truth(!a.eq(b));
    case '<': return truth(a.lt(b));
    case '>': return truth(a.gt(b));
    case '<=': return truth(a.lte(b));
    default: return truth(a.gte(b));
  }
}

// ctx: value(name) of this row, column(name) -> array of values or an error
function evaluate(node, ctx) {
  if (node.k === 'num') return bounded(new D(node.v));
  if (node.k === 'col') return ctx.value(node.name);
  if (node.k === 'neg') {
    const a = evaluate(node.a, ctx);
    return bad(a) || (a === null ? null : a.neg());
  }
  if (node.k === 'bin') return operate(node.op, evaluate(node.a, ctx), evaluate(node.b, ctx));

  const { fn, args } = node;
  if (fn === 'IF') {
    const c = evaluate(args[0], ctx);
    const wrong = bad(c);
    if (wrong) return wrong;
    if (c === null) return null;
    if (!c.isZero()) return evaluate(args[1], ctx);
    return args[2] ? evaluate(args[2], ctx) : null;
  }
  if (fn === 'SUM') {
    const values = ctx.column(args[0].name);
    if (!Array.isArray(values)) return values;
    return bad(...values) || bounded(values.reduce((s, v) => (v === null ? s : s.plus(v)), new D(0)));
  }
  const values = args.map((a) => evaluate(a, ctx));
  if (fn === 'ISBLANK') return isError(values[0]) ? values[0] : truth(values[0] === null);
  if (values.some((v) => v?.fill)) return err('#VALUE');
  const wrong = bad(...values);
  if (wrong) return wrong;
  if (fn === 'MIN' || fn === 'MAX') {
    const numbers = values.filter((v) => v !== null);
    return numbers.length ? D[fn === 'MIN' ? 'min' : 'max'](...numbers) : null;
  }
  if (fn === 'FILL') return values[0] === null ? null : { fill: values[0] };
  // ROUND
  const [x, places = new D(0)] = values;
  if (x === null || places === null) return null;
  if (!places.isInteger() || places.abs().gt(100)) return err('#VALUE');
  const factor = new D(10).pow(places);
  return bounded(x.times(factor).toDecimalPlaces(0, D.ROUND_HALF_UP).div(factor));
}

export function format(value, rounded = false) {
  if (value === null) return '';
  if (isError(value)) return value.err;
  const d = rounded ? value : value.toSignificantDigits(6, D.ROUND_HALF_UP);
  return d.isZero() ? '0' : d.toString();
}

const trimmed = (v) => (v === null || v === undefined ? '' : String(v).trim());

// header: the header row; rows: the rows below it; columns: { name: expression }.
// -> { values: { columnIndex: [string per row] }, problems: [{ column, code, message }] }
export function computeColumns({ header, rows, columns }) {
  const names = (header || []).map(trimmed);
  const index = new Map();
  names.forEach((n, i) => { if (n !== '') index.set(n, index.has(n) ? -1 : i); });
  const problems = [];
  const problem = (column, code, message) => problems.push({ column, code, message });

  const formulas = new Map();   // name -> { at: [header indices], ast | error }
  for (const [name, expr] of Object.entries(columns || {})) {
    const at = names.map((n, i) => (n === name ? i : -1)).filter((i) => i >= 0);
    const formula = { at };
    if (!at.length) problem(name, '#REF', `no column named "${name}" in the header row`);
    if (at.length > 1) {
      formula.error = '#REF';
      problem(name, '#REF', `two columns are named "${name}"`);
    }
    try {
      formula.ast = parse(expr);
    } catch (e) {
      if (!(e instanceof FormulaError)) throw e;
      formula.error = '#VALUE';
      problem(name, '#SYNTAX', e.message);
    }
    formulas.set(name, formula);
  }

  const deps = new Map([...formulas].map(([name, f]) => [name, f.ast ? [...references(f.ast)] : []]));
  for (const [name, list] of deps) {
    for (const ref of list) {
      if (!index.has(ref)) problem(name, '#REF', `unknown column [${ref}]`);
      else if (index.get(ref) < 0) problem(name, '#REF', `two columns are named "${ref}"`);
    }
  }
  const reaches = (from, to) => {
    const seen = new Set();
    const stack = [...deps.get(from)];
    while (stack.length) {
      const n = stack.pop();
      if (n === to) return true;
      if (!seen.has(n) && deps.has(n)) { seen.add(n); stack.push(...deps.get(n)); }
    }
    return false;
  };
  for (const [name, f] of formulas) {
    if (!f.error && reaches(name, name)) {
      f.error = '#CYCLE';
      problem(name, '#CYCLE', `"${name}" depends on itself`);
    }
  }

  const formulaAt = new Set([...formulas.values()].flatMap((f) => f.at));
  const plain = names.map((_, i) => i).filter((i) => !formulaAt.has(i));
  const width = Math.max(names.length, 0);
  const inputs = (rows || []).map((row) => Array.from({ length: width }, (_, i) => trimmed(row?.[i])));
  const blankRow = inputs.map((row) => plain.length > 0 && plain.every((i) => row[i] === ''));

  const computed = new Map();   // name -> [value per row]
  const read = new Map();       // column index -> [value per row], plain columns
  const columnValues = (name) => {
    const at = index.get(name);
    if (at === undefined || at < 0) return err('#REF');
    if (formulas.has(name)) return compute(name);
    if (!read.has(at)) read.set(at, inputs.map((row) => cellValue(row[at])));
    return read.get(at);
  };

  // recursion is safe: every column in a cycle has .error and reads nothing
  function compute(name) {
    if (computed.has(name)) return computed.get(name);
    const f = formulas.get(name);
    const out = inputs.map((_, r) => {
      if (blankRow[r]) return null;
      if (f.error) return err(f.error);
      const v = evaluate(f.ast, {
        value: (ref) => {
          const values = columnValues(ref);
          return Array.isArray(values) ? values[r] : values;
        },
        column: columnValues
      });
      return v === TEXT ? err('#VALUE') : v;   // a formula that is only [a], on a text cell
    });
    const fills = out.map((v, r) => (v?.fill ? r : -1)).filter((r) => r >= 0);
    if (fills.length > 1) {
      fills.forEach((r) => { out[r] = err('#VALUE'); });
    } else if (fills.length === 1) {
      const rest = out.filter((v) => !v?.fill);
      out[fills[0]] = bad(...rest) || bounded(rest.reduce((t, v) => (v === null ? t : t.minus(v)), out[fills[0]].fill));
    }
    computed.set(name, out);
    return out;
  }

  const values = {};
  for (const [name, f] of formulas) {
    if (!f.at.length) continue;
    const rounded = f.ast?.k === 'call' && f.ast.fn === 'ROUND';
    const strings = compute(name).map((v) => format(v, rounded));
    f.at.forEach((i) => { values[i] = strings; });
  }
  return { values, problems };
}
