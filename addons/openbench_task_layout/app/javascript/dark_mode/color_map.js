// SPDX-License-Identifier: MPL-2.0
// The dark mode color mapping, shared by the build step (script/build_dark.mjs imports it) and theme.js (the build step appends
// this file in front of theme.js). Plain script: it only sets globalThis.obtDarkColor.
(() => {
  const lin = (v) => (v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4);
  const gam = (v) => (v <= 0.0031308 ? v * 12.92 : 1.055 * v ** (1 / 2.4) - 0.055);

  // sRGB <-> OKLCH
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

  // Returns the dark [r, g, b], or null to keep the color. role: 'surface' | 'border' | 'text'.
  function map(rgb, role) {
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

  globalThis.obtDarkColor = { map };
})();
