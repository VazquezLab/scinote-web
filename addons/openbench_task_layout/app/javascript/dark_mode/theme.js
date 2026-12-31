// SPDX-License-Identifier: MPL-2.0
// Dark mode SPIKE: sets data-obt-theme on <html> before first paint (appended to application_pack.js, loaded in <head>).
// The mode comes from <meta name="obt-theme">; without it, "system". Turbolinks keeps <html>, so only re-sync after renders.
(() => {
  const sync = () => {
    const meta = document.querySelector('meta[name="obt-theme"]');
    const mode = meta && ['light', 'dark', 'system'].includes(meta.content) ? meta.content : 'system';
    document.documentElement.setAttribute('data-obt-theme', mode);
  };
  sync();
  document.addEventListener('DOMContentLoaded', sync);
  document.addEventListener('turbolinks:load', sync);
})();
