// SPDX-License-Identifier: MPL-2.0
// Dark mode SPIKE (.trial/plans/dark-mode/plan.md, section 3.1): rewrite the built CSS in app/assets/builds so that every
// color becomes light-dark(original, mapped), and append theme.js and the override CSS. The output is never committed.
// Selectors, order, !important and at-rules stay as they are; the original declaration stays in front as the fallback.
// Run after `yarn build`, `yarn build:css` and `tailwindcss:build` (rake obt:dark:build). Running it twice changes nothing.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import postcss from 'postcss';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SOURCES = path.join(HERE, '../app/javascript/dark_mode');
const BUILDS = process.argv[2] || path.join(HERE, '../../../app/assets/builds');
const MARK = '/*! obt-dark */';
const SKIP = /^(print_protocol|reports_pdf)/;

const NAMED = { white: '#ffffff', black: '#000000', gray: '#808080', grey: '#808080', silver: '#c0c0c0', red: '#ff0000',
  green: '#008000', blue: '#0000ff', yellow: '#ffff00', orange: '#ffa500', whitesmoke: '#f5f5f5', lightgray: '#d3d3d3',
  lightgrey: '#d3d3d3', darkgray: '#a9a9a9' };

// ---- color maths (sRGB <-> OKLCH) ------------------------------------------------------------------------------------
const lin = (v) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
const gam = (v) => (v <= 0.0031308 ? v * 12.92 : 1.055 * v ** (1 / 2.4) - 0.055);
function toOklch([r, g, b]) {
  const [x, y, z] = [r, g, b].map((v) => lin(v / 255));
  const l = Math.cbrt(0.4122214708 * x + 0.5363325363 * y + 0.0514459929 * z);
  const m = Math.cbrt(0.2119034982 * x + 0.6806995451 * y + 0.1073969566 * z);
  const s = Math.cbrt(0.0883024619 * x + 0.2817188376 * y + 0.6299787005 * z);
  const L = 0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s;
  const A = 1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s;
  const B = 0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s;
  return [L, Math.hypot(A, B), Math.atan2(B, A)];
}
function fromOklch(L, C, h) {
  const a = C * Math.cos(h);
  const b = C * Math.sin(h);
  const l = (L + 0.3963377774 * a + 0.2158037573 * b) ** 3;
  const m = (L - 0.1055613458 * a - 0.0638541728 * b) ** 3;
  const s = (L - 0.0894841775 * a - 1.291485548 * b) ** 3;
  return [4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
    -0.0041960863 * l - 0.7034186147 * m + 1.707614701 * s].map((v) => Math.round(255 * Math.min(1, Math.max(0, gam(v)))));
}
const hex = (h) => [1, 3, 5].map((i) => parseInt(h.slice(i, i + 2), 16));
const PAGE = hex('#14181f');
const PANEL = hex('#1b212b');
const RAISED = hex('#242b36');
const BORDER = hex('#343c49');
const TEXT = hex('#e5e7eb');
const MUTED = hex('#a9b4c2');
const LINK = hex('#79b4f3');

// The mapping: returns the dark [r, g, b], or null to keep the color.
function mapColor(rgb, role) {
  const [L, C, h] = toOklch(rgb);
  const neutral = C < 0.04;
  if (role === 'surface') {
    if (L <= 0.65) return null;
    if (!neutral) return fromOklch(0.29 + (1 - L) * 0.3, Math.min(C, 0.07), h);
    if (L >= 0.99) return PANEL;
    if (L >= 0.955) return PAGE;
    if (L >= 0.89) return RAISED;
    return BORDER;
  }
  if (role === 'border') {
    if (L > 0.65) return neutral ? BORDER : fromOklch(0.45, Math.min(C, 0.1), h);
    if (L < 0.45 && neutral) return hex('#8a94a6');
    return null;
  }
  // text, icons
  if (L >= 0.68) return null;
  if (!neutral) {
    if (L < 0.55 && C > 0.1 && h < -1.4 && h > -2.1) return LINK; // SciNote blues
    return L < 0.72 ? fromOklch(0.76, Math.min(C, 0.13), h) : null;
  }
  return L < 0.45 ? TEXT : MUTED;
}

// ---- parsing values ---------------------------------------------------------------------------------------------------
const NUM = '[\\d.]+%?';
const COLOR_RE = new RegExp(
  `rgb\\(\\s*(\\d+)[ ,]+(\\d+)[ ,]+(\\d+)\\s*\\/\\s*(var\\(--tw-[a-z-]+(?:,\\s*[\\d.]+)?\\))\\s*\\)`
  + `|rgba?\\(\\s*(\\d+)\\s*[, ]\\s*(\\d+)\\s*[, ]\\s*(\\d+)\\s*(?:[,/]\\s*(${NUM})\\s*)?\\)`
  + `|#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3,4})(?![0-9a-zA-Z_-])`
  + `|(?<![\\w#.-])(?:${Object.keys(NAMED).join('|')})(?![\\w(.-])`, 'g'
);
const fmt = (rgb, alpha) => (alpha === 1
  ? `#${rgb.map((v) => v.toString(16).padStart(2, '0')).join('')}`
  : `rgba(${rgb.join(', ')}, ${+alpha.toFixed(3)})`);

function parseHex(token) {
  let h = token.slice(1);
  if (h.length < 6) h = [...h].map((c) => c + c).join('');
  return [[0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16)), h.length === 8 ? parseInt(h.slice(6), 16) / 255 : 1];
}

function rewriteColors(value, role) {
  // url(...) and quoted strings are left alone (data URIs hold their own colors)
  return value.split(/(url\((?:"[^"]*"|'[^']*'|[^)]*)\)|"[^"]*"|'[^']*')/).map((part, i) => {
    if (i % 2) return part;
    return part.replace(COLOR_RE, (token, tr, tg, tb, twAlpha, r, g, b, a) => {
      if (twAlpha) {
        const rgb = [tr, tg, tb].map(Number);
        const dark = mapColor(rgb, role);
        return dark ? `color-mix(in srgb, light-dark(${fmt(rgb, 1)}, ${fmt(dark, 1)}) calc(${twAlpha} * 100%), transparent)` : token;
      }
      let rgb;
      let alpha = 1;
      if (r !== undefined) {
        rgb = [r, g, b].map(Number);
        if (a !== undefined) alpha = a.endsWith('%') ? parseFloat(a) / 100 : Number(a);
      } else {
        [rgb, alpha] = parseHex(token.startsWith('#') ? token : NAMED[token]);
      }
      if (alpha === 0) return token;
      // a translucent black/dark surface is a shade over what is below: keep it
      const dark = mapColor(rgb, role);
      return dark ? `light-dark(${token}, ${fmt(dark, alpha)})` : token;
    });
  }).join('');
}

// ---- which declarations, in which role ---------------------------------------------------------------------------------
function roleOf(prop) {
  if (prop.startsWith('--')) {
    if (/^--(ag|dp|sx|tw-gradient|tw-ring)-/.test(prop)) {
      if (/shadow(?!.*color)|opacity|size|width|offset-width|position/.test(prop)) return null;
      if (/border|ring/.test(prop)) return 'border';
      if (/(^--sx.*-on-)|foreground|(?<!background-)text|icon|font-color|-data-color|secondary-color/.test(prop)
          && !/background|bg/.test(prop)) return 'text';
      return 'surface';
    }
    return null;
  }
  if (/^background(-color|-image)?$/.test(prop)) return 'surface';
  if (/^(color|fill|stroke|caret-color|-webkit-text-fill-color)$/.test(prop)) return 'text';
  if (/^(border|outline)(-(top|right|bottom|left|block|inline)(-(start|end))?)?(-color)?$/.test(prop)) return 'border';
  if (prop === 'box-shadow') return 'surface'; // light rings darken; dark drop shadows stay
  return null;
}

// Global tokens (--sn-* and friends): only names that have one color value across all builds are resolved.
function collectTokens(roots) {
  const seen = new Map();
  roots.forEach((root) => root.walkDecls(/^--(?!tw-)/, (decl) => {
    if (!seen.has(decl.prop)) seen.set(decl.prop, new Set());
    seen.get(decl.prop).add(decl.value.trim().toLowerCase());
  }));
  const tokens = new Map();
  seen.forEach((values, name) => { if (values.size === 1) tokens.set(name, [...values][0]); });
  return tokens;
}
function resolveVars(value, tokens, depth = 0) {
  return value.replace(/var\(\s*(--[\w-]+)\s*(?:,\s*([^()]*(?:\([^()]*\))?))?\)/g, (all, name) => {
    const v = tokens.get(name);
    if (!v || depth > 4) return all;
    const resolved = resolveVars(v, tokens, depth + 1);
    return /^(#[0-9a-f]{3,8}|rgba?\([^()]*\)|[a-z]+)$/.test(resolved) ? resolved : all;
  });
}

function rewrite(root, tokens) {
  let count = 0;
  root.walkDecls((decl) => {
    const role = roleOf(decl.prop);
    if (!role || decl.value.includes('light-dark(')) return;
    for (let p = decl.parent; p; p = p.parent) {
      if (p.type === 'atrule' && p.name === 'media' && /\bprint\b/.test(p.params)) return;
    }
    const resolved = resolveVars(decl.value, tokens);
    const value = rewriteColors(resolved, role);
    if (value === resolved) return;
    decl.cloneAfter({ value });
    count += 1;
  });
  return count;
}

// ---- run ----------------------------------------------------------------------------------------------------------------
const files = fs.readdirSync(BUILDS).filter((f) => f.endsWith('.css') && !SKIP.test(f));
const sources = new Map(files.map((f) => [f, fs.readFileSync(path.join(BUILDS, f), 'utf8')]));
const roots = new Map([...sources].map(([f, css]) => [f, postcss.parse(css, { from: path.join(BUILDS, f) })]));
const tokens = collectTokens([...roots.values()]);
let total = 0;
roots.forEach((root, file) => {
  if (sources.get(file).includes(MARK)) return;
  const count = rewrite(root, tokens);
  total += count;
  let css = `${root.toString()}\n${MARK}\n`;
  // the hand-written rules go last into application.css: every layout loads it
  if (file === 'application.css') css += fs.readFileSync(path.join(SOURCES, 'overrides.css'), 'utf8');
  fs.writeFileSync(path.join(BUILDS, file), css);
});

const pack = path.join(BUILDS, 'application_pack.js');
const js = fs.readFileSync(pack, 'utf8');
if (!js.includes(MARK)) fs.writeFileSync(pack, `${js}\n;${MARK}\n${fs.readFileSync(path.join(SOURCES, 'theme.js'), 'utf8')}`);

console.log(`obt dark: ${total} declarations added in ${files.length} CSS files`);
