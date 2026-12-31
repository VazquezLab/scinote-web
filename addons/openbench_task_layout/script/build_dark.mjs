// SPDX-License-Identifier: MPL-2.0
// Dark mode (README "Dark mode"): rewrite the built CSS in app/assets/builds so that every color becomes
// light-dark(original, mapped), append overrides.css to application.css, append theme.js to application_pack.js, and write
// the dark copy of the sequence editor's stylesheet (obt_ove_dark.css). The output is never committed.
// Selectors, order, !important and at-rules stay as they are; the original declaration stays in front as the fallback.
// Run after `yarn build`, `yarn build:css` and `tailwindcss:build` (rake obt:dark:build). Running it twice changes nothing.
//
//   node build_dark.mjs [builds dir]             the build step
//   node build_dark.mjs --convert file.css ...   add light-dark() to hand-written add-on CSS in place (also <style> in .erb)
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import postcss from 'postcss';
import '../app/javascript/dark_mode/color_map.js';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const SOURCES = path.join(HERE, '../app/javascript/dark_mode');
const ROOT = path.join(HERE, '../../..');
const CONVERT = process.argv[2] === '--convert';
const BUILDS = (!CONVERT && process.argv[2]) || path.join(ROOT, 'app/assets/builds');
const OVE = path.join(ROOT, 'public/vendor/ove/ove.css');
const OVE_DARK = 'obt_ove_dark.css';
const MARK = '/*! obt-dark */';
const SKIP = /^(print_protocol|reports_pdf|obt_ove_dark)/;
const mapColor = globalThis.obtDarkColor.map;

const NAMED = { white: '#ffffff', black: '#000000', gray: '#808080', grey: '#808080', silver: '#c0c0c0', red: '#ff0000',
  green: '#008000', blue: '#0000ff', yellow: '#ffff00', orange: '#ffa500', whitesmoke: '#f5f5f5', lightgray: '#d3d3d3',
  lightgrey: '#d3d3d3', darkgray: '#a9a9a9' };

// ---- parsing values ---------------------------------------------------------------------------------------------------
const NUM = '[\\d.]+%?';
const COLOR_RE = new RegExp(
  `rgb\\(\\s*(\\d+)[ ,]+(\\d+)[ ,]+(\\d+)\\s*\\/\\s*(var\\(--tw-[a-z-]+(?:,\\s*[\\d.]+)?\\))\\s*\\)`
  // Sass color functions print fractions: rgb(239.95, 241.38, 244.25)
  + `|rgba?\\(\\s*([\\d.]+)\\s*[, ]\\s*([\\d.]+)\\s*[, ]\\s*([\\d.]+)\\s*(?:[,/]\\s*(${NUM})\\s*)?\\)`
  + `|hsla?\\(\\s*(?<hue>[\\d.]+)(?:deg)?\\s*[, ]\\s*(?<sat>[\\d.]+)%\\s*[, ]\\s*(?<lum>[\\d.]+)%\\s*(?:[,/]\\s*(?<hslAlpha>${NUM})\\s*)?\\)`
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

function fromHsl(hue, sat, lum) {
  const [s, l] = [sat / 100, lum / 100];
  const channel = (n) => {
    const k = (n + hue / 30) % 12;
    return Math.round(255 * (l - s * Math.min(l, 1 - l) * Math.max(-1, Math.min(k - 3, 9 - k, 1))));
  };
  return [channel(0), channel(8), channel(4)];
}
const fraction = (v) => (v.endsWith('%') ? parseFloat(v) / 100 : Number(v));

function rewriteColors(value, role) {
  // url(...) and quoted strings are left alone (data URIs hold their own colors)
  return value.split(/(url\((?:"[^"]*"|'[^']*'|[^)]*)\)|"[^"]*"|'[^']*')/).map((part, i) => {
    if (i % 2) return part;
    return part.replace(COLOR_RE, (...match) => {
      const [token, tr, tg, tb, twAlpha, r, g, b, a] = match;
      const { hue, sat, lum, hslAlpha } = match[match.length - 1];
      if (twAlpha) {
        const rgb = [tr, tg, tb].map(Number);
        const dark = mapColor(rgb, role);
        return dark ? `color-mix(in srgb, light-dark(${fmt(rgb, 1)}, ${fmt(dark, 1)}) calc(${twAlpha} * 100%), transparent)` : token;
      }
      let rgb;
      let alpha = 1;
      if (r !== undefined) {
        rgb = [r, g, b].map(Number);
        if (a !== undefined) alpha = fraction(a);
      } else if (hue !== undefined) {
        rgb = fromHsl(Number(hue), Number(sat), Number(lum));
        if (hslAlpha !== undefined) alpha = fraction(hslAlpha);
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
    return /^(#[0-9a-f]{3,8}|(?:rgb|hsl)a?\([^()]*\)|[a-z]+)$/.test(resolved) ? resolved : all;
  });
}

// A custom property, or a declaration with light-dark() that still holds var(), is only checked when the style is computed, so a browser without
// light-dark() would drop the property instead of using the fallback in front of it. Such declarations go into an @supports
// copy of the rule, right behind it, together with the rule's related declarations (so their order among themselves stays).
const family = (prop) => (prop.startsWith('--') ? prop : prop.replace(/^-webkit-/, '').split('-')[0]);
const SUPPORTS = '(color: light-dark(red, red))';

function inKeyframes(node) {
  for (let p = node.parent; p; p = p.parent) if (p.type === 'atrule' && /keyframes$/.test(p.name)) return true;
  return false;
}

function rewrite(root, tokens) {
  let count = 0;
  const rules = new Map(); // rule -> [[decl, value, late]]
  root.walkDecls((decl) => {
    const role = roleOf(decl.prop);
    if (!role || decl.value.includes('light-dark(')) return;
    for (let p = decl.parent; p; p = p.parent) {
      if (p.type === 'atrule' && (p.name === 'media' && /\bprint\b/.test(p.params))) return;
    }
    const resolved = resolveVars(decl.value, tokens);
    const value = rewriteColors(resolved, role);
    if (value === resolved) return;
    // a custom property accepts any text, so an older browser would take light-dark() and break every var() that reads it
    const late = (decl.prop.startsWith('--') || /var\(/.test(value)) && decl.parent.type === 'rule' && !inKeyframes(decl);
    if (!rules.has(decl.parent)) rules.set(decl.parent, []);
    rules.get(decl.parent).push([decl, value, late]);
    count += 1;
  });
  rules.forEach((changes, rule) => {
    const late = new Set(changes.filter((c) => c[2]).map((c) => family(c[0].prop)));
    if (late.size) {
      const values = new Map(changes.map(([decl, value]) => [decl, value]));
      const copy = rule.clone({ nodes: [] });
      rule.each((node) => {
        if (node.type === 'decl' && late.has(family(node.prop))) copy.append(node.clone({ value: values.get(node) || node.value }));
      });
      const supports = postcss.atRule({ name: 'supports', params: SUPPORTS });
      supports.append(copy);
      rule.after(supports);
    }
    changes.forEach(([decl, value]) => { if (!late.has(family(decl.prop))) decl.cloneAfter({ value }); });
  });
  return count;
}

// ---- run ----------------------------------------------------------------------------------------------------------------
if (CONVERT) {
  const builds = fs.readdirSync(BUILDS).filter((f) => f.endsWith('.css') && !SKIP.test(f));
  const tokens = collectTokens(builds.map((f) => postcss.parse(fs.readFileSync(path.join(BUILDS, f), 'utf8'))));
  process.argv.slice(3).forEach((file) => {
    let total = 0;
    const convert = (css) => {
      const root = postcss.parse(css);
      root.walkDecls((decl) => {
        const role = roleOf(decl.prop);
        const prev = decl.prev();
        if (!role || decl.value.includes('light-dark(') || (decl.next()?.prop === decl.prop && decl.next().value.includes('light-dark('))) return;
        if (prev?.prop === decl.prop && prev.value.includes('light-dark(')) return;
        const value = rewriteColors(resolveVars(decl.value, tokens), role);
        if (value === resolveVars(decl.value, tokens)) return;
        decl.cloneAfter({ value }).raws.before = ' ';
        total += 1;
      });
      return root.toString();
    };
    const source = fs.readFileSync(file, 'utf8');
    const out = file.endsWith('.css') ? convert(source)
      : source.replace(/(<style[^>]*>)([\s\S]*?)(<\/style>)/g, (all, open, css, close) => open + convert(css) + close);
    fs.writeFileSync(file, out);
    console.log(`${file}: ${total} declarations added`);
  });
} else {
  const files = fs.readdirSync(BUILDS).filter((f) => f.endsWith('.css') && !SKIP.test(f));
  const sources = new Map(files.map((f) => [f, fs.readFileSync(path.join(BUILDS, f), 'utf8')]));
  const roots = new Map([...sources].map(([f, css]) => [f, postcss.parse(css, { from: path.join(BUILDS, f) })]));
  const tokens = collectTokens([...roots.values()]);
  let total = 0;
  roots.forEach((root, file) => {
    if (sources.get(file).includes(MARK)) return;
    total += rewrite(root, tokens);
    let css = `${root.toString()}\n${MARK}\n`;
    // the hand-written rules go last into application.css: every layout loads it
    if (file === 'application.css') css += fs.readFileSync(path.join(SOURCES, 'overrides.css'), 'utf8');
    fs.writeFileSync(path.join(BUILDS, file), css);
  });

  // the sequence editor's library CSS is global and unscoped: a separate copy, loaded by theme.js into its iframe only
  if (fs.existsSync(OVE)) {
    const root = postcss.parse(fs.readFileSync(OVE, 'utf8'));
    total += rewrite(root, tokens);
    // relative url()s are written for /vendor/ove/
    root.walkDecls((decl) => {
      decl.value = decl.value.replace(/url\(\s*(['"]?)(?!data:|https?:|\/|#)/g, 'url($1/vendor/ove/');
    });
    fs.writeFileSync(path.join(BUILDS, OVE_DARK), `${root.toString()}\n${MARK}\n`);
  }

  const pack = path.join(BUILDS, 'application_pack.js');
  const js = fs.readFileSync(pack, 'utf8');
  if (!js.includes(MARK)) {
    const read = (name) => fs.readFileSync(path.join(SOURCES, name), 'utf8');
    const editor = `window.obtDarkEditorCss = ${JSON.stringify(read('editor.css'))};`;
    fs.writeFileSync(pack, `${js}\n;${MARK}\n${read('color_map.js')}\n${editor}\n${read('theme.js')}`);
  }

  console.log(`obt dark: ${total} declarations added in ${files.length} CSS files`);
}
