// SPDX-License-Identifier: MPL-2.0
// Password visibility toggles become native, keyboard-operable buttons.
//
// SciNote core (app/assets/javascripts/sitewide/show_password.js) has a global initShowPassword() that inserts a bare
// <i class="sn-icon sn-icon-visibility-show show-password"> after every password input, and a delegated
// $(document).on('click', '.show-password') handler that swaps sn-icon-visibility-show/-hide and flips the input type.
// An <i> cannot take focus and has no role or name, so keyboard and screen-reader users could not use it.
//
// This script (inlined once per full page load, near the end of <body>, with data-turbolinks-eval="false"):
// - wraps window.initShowPassword (the only code that inserts the icon) and, after each call, replaces every
//   i.show-password with a <button type="button"> carrying the same classes, so core's delegated click handler still
//   applies and Enter/Space work natively;
// - derives aria-pressed from the class (hide icon shown = password revealed = pressed) on every upgrade pass and after
//   every click on a toggle, so no state is tied to element identity (Turbolinks restores cloned bodies).
(function () {
  'use strict';
  if (window.__obtPwToggle) return;
  window.__obtPwToggle = true;

  var SELECTOR_ICON = 'i.show-password';
  var SELECTOR_BUTTON = 'button.show-password';

  function sync(b) {
    b.setAttribute('aria-pressed', b.classList.contains('sn-icon-visibility-hide') ? 'true' : 'false');
  }

  function syncAll() {
    var list = document.querySelectorAll(SELECTOR_BUTTON);
    for (var i = 0; i < list.length; i += 1) sync(list[i]);
  }

  function upgradeAll() {
    var icons = document.querySelectorAll(SELECTOR_ICON);
    for (var i = 0; i < icons.length; i += 1) {
      var icon = icons[i];
      var button = document.createElement('button');
      button.type = 'button';
      button.className = icon.className; // keeps sn-icon, the visibility class and show-password (core's click target)
      button.setAttribute('aria-label', 'Show password');
      button.setAttribute('title', 'Show password');
      var input = icon.previousElementSibling;
      if (input && input.tagName === 'INPUT' && input.id) button.setAttribute('aria-controls', input.id);
      icon.replaceWith(button); // core's inline style (cursor, z-index) is not copied; the add-on stylesheet sets both
    }
    syncAll();
  }

  // Primary hook: every insertion goes through initShowPassword (turbolinks:load, settings edit mode).
  if (typeof window.initShowPassword === 'function' && !window.initShowPassword.__obt) {
    var original = window.initShowPassword;
    var wrapper = function () {
      var result = original.apply(this, arguments);
      upgradeAll();
      return result;
    };
    wrapper.__obt = true;
    window.initShowPassword = wrapper;
  } else if (typeof window.initShowPassword !== 'function' && window.MutationObserver) {
    // Fallback only if core renames or removes initShowPassword: one document observer, one upgrade pass per batch.
    // No loop: upgradeAll inserts <button> nodes, which never match i.show-password. Keep the check narrow.
    new MutationObserver(function (records) {
      for (var r = 0; r < records.length; r += 1) {
        var added = records[r].addedNodes;
        for (var n = 0; n < added.length; n += 1) {
          var node = added[n];
          if (node.nodeType !== 1) continue;
          if (node.matches(SELECTOR_ICON) || node.querySelector(SELECTOR_ICON)) {
            upgradeAll();
            return;
          }
        }
      }
    }).observe(document.documentElement, { childList: true, subtree: true });
  }

  // Belt and braces: also upgrade after each Turbolinks load (no-op when nothing is left to upgrade).
  document.addEventListener('turbolinks:load', function () { setTimeout(upgradeAll, 0); });

  // Keep aria-pressed in step with core's class swap. setTimeout runs after core's delegated jQuery handler, whatever the
  // listener order. Keyboard Enter/Space on a native button fire click too.
  document.addEventListener('click', function (e) {
    if (e.target && e.target.closest && e.target.closest(SELECTOR_BUTTON)) setTimeout(syncAll, 0);
  });

  upgradeAll();
}());
