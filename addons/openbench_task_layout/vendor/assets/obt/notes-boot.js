// SPDX-License-Identifier: MPL-2.0
// Loaded by the Notes pane on every page visit (Turbolinks re-runs body scripts): loads the editor bundle ONCE per window, then mounts.
(function () {
  // Notes pop-out (?obt_popout=notes, _notes_popout.html.erb): the window title names the task, so several pop-outs can be told apart in
  // the window switcher. Taken from the server-escaped strip on every render (incl. Turbolinks visits / Back), never from an inline script.
  var strip = document.getElementById('obt-popout-strip');
  if (strip && strip.getAttribute('data-title')) document.title = strip.getAttribute('data-title');
  // Never keep this page in Turbolinks' cache: a restored snapshot (Back) could show the saved note before the account/access check.
  // (Head <meta> elements are "provisional" in Turbolinks: the next page's head replaces this one, so other pages are unaffected.)
  var cc = document.querySelector('meta[name="turbolinks-cache-control"]');
  if (!cc) { cc = document.createElement('meta'); cc.name = 'turbolinks-cache-control'; document.head.appendChild(cc); }
  cc.content = 'no-cache';
  // The BROWSER's back/forward cache is separate: hide the pane (and close the Versions dialog) when the page is put into it. On restore
  // the bundle decides (fresh access check; reload unless edits exist only in memory); before the bundle runs, simply reload. (Once.)
  if (!window.__obtBfcache) {
    window.__obtBfcache = true;
    window.addEventListener('pagehide', function (e) {
      if (!e.persisted) return;
      var r = document.getElementById('obt-notes-root'); if (r) r.style.visibility = 'hidden';
      var d = document.getElementById('obt-versions'); if (d) d.remove();
    });
    window.addEventListener('pageshow', function (e) { if (e.persisted && !window.ObtNotes && document.getElementById('obt-notes-root')) location.reload(); });
  }
  if (window.ObtNotes) { window.ObtNotes.mount(); return; }
  if (document.getElementById('obt-notes-bundle')) return;   // still loading: the bundle mounts itself when it runs
  var s = document.createElement('script');
  s.id = 'obt-notes-bundle';
  s.src = document.currentScript.getAttribute('data-bundle');
  document.head.appendChild(s);
})();
