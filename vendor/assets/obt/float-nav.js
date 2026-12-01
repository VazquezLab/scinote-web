// SPDX-License-Identifier: MPL-2.0
// Task page with the floating Navigator: keyboard support around core's own open/close. Core's close icon is not focusable, so a
// keyboard-reachable "Close navigator" button is added at the top of the panel on every render of such a page (visually hidden until
// focused). Document listeners are registered once per window and every handler first checks that the CURRENT page is a task page
// with the side-by-side layout, so other pages are unaffected. Loaded by every task page with the add-on's opener button (after the
// header), whose aria-expanded follows core's data-navigator-collapsed here on every open/close path.
(function () {
  // the layout of a side-by-side task page (no :has(): engines without it throw on such a selector)
  var scoped = function () {
    var L = document.querySelector('.sci--layout');
    return L && L.querySelector('.obt-task-side-by-side') ? L : null;
  };
  var isOpen = function (L) { return L && L.getAttribute('data-navigator-collapsed') !== 'true'; };

  // per render (Turbolinks re-runs body scripts; the pane is re-rendered by the server, so the button is added again). On a full page
  // load this script runs before the parser reaches the side-by-side container that follows it: wait for the document then.
  var addClose = function () {
    var pane = scoped() && document.querySelector('.sci--layout-navigation-navigator');
    if (!pane || pane.querySelector('.obt-nav-close')) return;
    var btn = document.createElement('button');
    btn.type = 'button'; btn.className = 'obt-nav-close'; btn.textContent = 'Close navigator';
    pane.insertBefore(btn, pane.firstChild);
  };
  // the opener's aria-expanded mirrors core's state (core shows the opener only while the pane is closed)
  var syncOpeners = function () {
    var L = document.querySelector('.sci--layout');
    if (!L) return;
    var v = isOpen(L) ? 'true' : 'false';
    var bs = document.querySelectorAll('button.sci--layout--navigator-open');
    for (var i = 0; i < bs.length; i += 1) bs[i].setAttribute('aria-expanded', v);
  };
  var perRender = function () { addClose(); syncOpeners(); };
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', perRender, { once: true }); else perRender();

  if (window.__obtFloatNav) return;
  window.__obtFloatNav = true;
  // every open/close (core's opener and close icon, the add-on's close button and Escape) changes this attribute; a new Turbolinks
  // body is not an attribute change, so also run the per-render work at turbolinks:render (the re-run copy of this external script
  // executes later, which left the opener's state and the keyboard close button missing for a moment; both steps are idempotent)
  new MutationObserver(syncOpeners).observe(document.documentElement,
    { subtree: true, attributes: true, attributeFilter: ['data-navigator-collapsed'] });
  document.addEventListener('turbolinks:render', perRender);
  var closeNav = function () {
    window.navigatorContainer.toggleNavigatorState(true);   // core's own (persisted) close
    syncOpeners();                                          // before focus: the observer runs later, focus must see "false"
    var o = document.querySelector('.sci--layout--navigator-open');
    if (o) o.focus();
  };
  document.addEventListener('click', function (e) {
    var t = e.target;
    if (!t.closest) return;
    if (t.closest('.obt-nav-close')) { if (isOpen(scoped()) && window.navigatorContainer) closeNav(); return; }
    // opened from the keyboard (click.detail === 0): core's delegated handler (registered earlier) has just opened the panel and the
    // opener is now hidden -> focus the panel's close button at once (no timer: nothing can change pages in between)
    var opener = t.closest('button.sci--layout--navigator-open');
    if (!opener || e.detail !== 0) return;
    var L = scoped();
    if (!isOpen(L)) return;
    syncOpeners();
    var c = document.querySelector('.sci--layout-navigation-navigator .obt-nav-close');
    if (c) c.focus();
  });
  // Escape closes the floating panel when focus is in it (or nowhere); an open modal/dialog or any open dropdown handles Escape first
  document.addEventListener('keydown', function (e) {
    if (e.key !== 'Escape' || e.defaultPrevented) return;
    if (!isOpen(scoped()) || !window.navigatorContainer) return;
    if (document.querySelector('.modal.in, .modal.show, dialog[open]')) return;
    var menus = document.querySelectorAll('.dropdown-menu');
    for (var i = 0; i < menus.length; i += 1) {         // any open dropdown (also one in the panel) first
      if (menus[i].offsetParent && getComputedStyle(menus[i]).visibility !== 'hidden') return;
    }
    var a = document.activeElement;
    if (a && a !== document.body && !a.closest('.sci--layout-navigation-navigator')) return;
    closeNav();
  });
})();
