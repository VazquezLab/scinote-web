// SPDX-License-Identifier: MPL-2.0
// Dark mode lint: hard-coded colors that the build step cannot reach (README "Dark mode"). SCSS/Tailwind/Vue <style> blocks of
// core go through app/assets/builds and are themed automatically; the add-on's own CSS, inline <style> partials, JavaScript
// styles and inline style attributes are not.
//
//   node dark_lint.mjs                        all of this add-on
//   node dark_lint.mjs --root <checkout>      another checkout (for example a feature branch's worktree)
//   node dark_lint.mjs [--root <checkout>] --diff <base>   only lines added since <base>, core inline styles included
//
// Only colors the dark mode mapping would actually change for their property are findings (a blue button or a mid grey label
// stays as it is in dark, so it is fine). A line also passes when its color is inside light-dark() or var(--obt-*, ...), when the same property follows with light-dark(),
// or when it carries the comment marker "obt-dark-ok" (give the reason next to it). Exit status 1 = findings.
import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import '../app/javascript/dark_mode/color_map.js';

const args = process.argv.slice(2);
const option = (name) => (args.includes(name) ? args[args.indexOf(name) + 1] : null);
const HERE = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(option('--root') || path.join(HERE, '../../..'));
const base = option('--diff');
const ADDON = 'addons/openbench_task_layout';

// not scanned: generated or third-party bundles, the dark mode code itself, mail (stays light), tests
const SKIP = [
  /\/(notes-cytoscape|notes-molstar|notes)\.js$/, // built from vendor/build-tiptap (its sources are scanned)
  /\/vendor\/assets\/obt\/(ical|fonts)\//, /node_modules\//, /\/dark_mode\//, /\/script\//, /\/test\/|\/spec\//,
  /_mailer\b|\/mailers\//, /third-party|\.min\./
];
// reviewed: these colors are meant to be the same in both themes
const ACCEPTED = [
  [/build-tiptap\/science-views\.js$/, /selector:/, 'network graph drawn on its light canvas'],
  [/build-tiptap\/commands\.js$|build-tiptap\/(convert|markdown|legacy|schema|canon)\.js$/, /./, 'colors stored in content; theme.js adjusts them on screen'],
  [/build-tiptap\/entry\.js$/, /box\.style\.cssText/, 'offline recovery box: self-contained light box with dark text'],
  [/build-tiptap\/toolbar\.js$/, /swatch:/, 'color samples show the stored color'],
  [/vendor\/assets\/obt\/notes\.css$/, /text-decoration: underline/, 'blue accent under the color button'],
  [/_password_toggle_styles/, /outline:/, 'focus ring, visible on both']
];

// the surface/text tokens of app/assets/stylesheets/shared_styles/constants/colors.scss that the mapping changes
const TOKENS = { white: '#ffffff', black: '#000000', 'super-light-grey': '#f9f9f9', 'super-light-blue': '#f0f8ff',
  'light-grey': '#eaecf0', 'sleepy-grey': '#d0d5dd', 'dark-grey': '#475467', grey: '#98a2b3' };
const NAMED = { white: '#ffffff', black: '#000000', whitesmoke: '#f5f5f5', lightgray: '#d3d3d3', lightgrey: '#d3d3d3',
  darkgray: '#a9a9a9', darkgrey: '#a9a9a9', gray: '#808080', grey: '#808080', silver: '#c0c0c0' };
const LITERAL = new RegExp('(?<![&\\w])#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|[0-9a-fA-F]{3,4})(?![0-9a-zA-Z_-])'
  + '|rgba?\\(\\s*[\\d.]+[ ,]+[\\d.]+[ ,]+[\\d.]+[^)]*\\)'
  + `|(?<=(?:color|background|fill|stroke|border[a-z-]*|Style)\\s*[:=][^;'"{}]{0,30}['"]?)\\b(?:${Object.keys(NAMED).join('|')})\\b(?![\\w-])`
  + '|var\\(\\s*--sn-[a-z-]+', 'g');

const rgbOf = (token) => {
  if (token.startsWith('var(')) token = TOKENS[token.replace(/var\(\s*--sn-/, '')];
  else if (NAMED[token]) token = NAMED[token];
  if (!token) return null;
  if (token.startsWith('rgb')) return token.match(/[\d.]+/g).slice(0, 3).map(Number);
  let h = token.slice(1);
  if (h.length < 6) h = [...h].map((c) => c + c).join('');
  return [0, 2, 4].map((i) => parseInt(h.slice(i, i + 2), 16));
};

// would dark mode paint this color differently, given the property in front of it?
function changes(line, match) {
  const rgb = rgbOf(match[0]);
  if (!rgb) return false;
  const property = [...line.slice(0, match.index).matchAll(/([A-Za-z-]+)['"]?\s*[:=(]/g)].map((m) => m[1].toLowerCase())
    .filter((p) => /color|background|fill|stroke|border|outline|decoration|caret|style/.test(p)).pop() || 'background';
  const role = /background|^fillstyle$/.test(property) ? 'surface' : /border|outline|strokestyle/.test(property) ? 'border' : 'text';
  return globalThis.obtDarkColor.map(rgb, role) !== null;
}
const STYLED = /style\s*=|\.style\b|cssText|setAttribute\(\s*['"](?:style|fill|stroke)|fillStyle|strokeStyle|\b(?:fill|stroke)=|<style/;

const stripSafe = (line) => {
  let s = line;
  const call = /(light-dark|var)\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)/g;
  s = s.replace(call, (m, fn) => (fn === 'light-dark' || m.startsWith('var(--obt-') ? '' : m));
  return s;
};
const covered = (line, next) => {
  const props = [...`${line}\n${next || ''}`.matchAll(/([a-z-]+)\s*:\s*[^;{}]*light-dark\(/g)].map((m) => m[1]);
  let s = line;
  props.forEach((p) => { s = s.replace(new RegExp(`(?<![a-z-])${p}\\s*:\\s*[^;{}'"]*;?`, 'g'), ''); });
  return s;
};

function findings(file, lines, numbers, coreOnlyStyled) {
  const out = [];
  lines.forEach((line, i) => {
    if (numbers && !numbers.has(i + 1)) return;
    if (line.includes('obt-dark-ok') || /^\s*(\/\/|\/?\*|#|<%#)/.test(line)) return;
    if (coreOnlyStyled && !STYLED.test(line)) return;
    if (/box-shadow/.test(line) && !/background|(?<![a-z-])color|border/.test(line)) return;
    const rest = stripSafe(covered(line, lines[i + 1])).replace(/box-shadow\s*:[^;'"]*/g, '')
      .replace(/(?:href|url|data-target)\s*[=(:]\s*['"]?#[\w-]+/g, '').replace(/['"`]#(?:obt|[a-z]+-)[\w-]*/gi, '');
    if (![...rest.matchAll(LITERAL)].some((m) => changes(rest, m))) return;
    if (ACCEPTED.some(([f, l]) => f.test(file) && l.test(line))) return;
    out.push(`${file}:${i + 1}: ${line.trim().slice(0, 160)}`);
  });
  return out;
}

const git = (...a) => execFileSync('git', ['-C', root, ...a], { encoding: 'utf8', maxBuffer: 1 << 28 });

// the added line numbers of a file since base, committed or not
function added(file) {
  const numbers = new Set();
  git('diff', '-U0', base, '--', file).split('\n').forEach((line) => {
    const m = line.match(/^@@ [^+]*\+(\d+)(?:,(\d+))?/);
    if (m) for (let n = 0; n < Number(m[2] ?? 1); n += 1) numbers.add(Number(m[1]) + n);
  });
  return numbers;
}

const files = (base ? git('diff', '--name-only', '--diff-filter=AMR', git('merge-base', base, 'HEAD').trim()) : git('ls-files', ADDON))
  .split('\n').filter((f) => /\.(erb|css|js|vue|rb|html)$/.test(f) && !SKIP.some((re) => re.test(f)))
  // Ruby: only the add-on's views and helpers that build markup
  .filter((f) => !f.endsWith('.rb') || f.startsWith(`${ADDON}/app/`))
  // core: stylesheets and <style> blocks of Vue components are themed by the build step
  .filter((f) => f.startsWith(ADDON) || /^(app\/(javascript|views|assets\/javascripts|helpers)|public\/[^/]+\.html)/.test(f));

const all = files.flatMap((f) => {
  const full = path.join(root, f);
  if (!fs.existsSync(full)) return [];
  const lines = fs.readFileSync(full, 'utf8').split('\n');
  return findings(f, lines, base ? added(f) : null, !f.startsWith(ADDON) && !f.startsWith('public/'));
});

all.forEach((f) => console.log(f));
console.log(`dark lint: ${all.length} finding(s) in ${files.length} file(s)`);
process.exitCode = all.length ? 1 : 0;
