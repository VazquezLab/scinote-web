# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Narrow viewports (phones and tablets, 320-899 px wide). Bug report: bugs-codex/auth-forms-overflow-narrow-viewports.md.
#
# Root cause: core's navigation/general.scss gives body a minimum width of 1140 px, or 900 px with body.navigator-collapsed.
# Signed-out pages of layouts/application always get navigator-collapsed, so the sign-in and password forms were 900 px wide and
# the autofocused email field panned the page right, hiding the SciNote logo/home link. layouts/sign_in_halt (simple sign-in)
# never adds the class and was 1140 px wide. Signed in, core's shared Vue datatable toolbar (Search, Filters, Manage columns) is
# right-aligned in that 900 px document, and the task page's Notes pane stretched across it, so those controls started beyond
# the right edge of a phone or tablet.
#
# What the CSS does (openbench_task_layout/_narrow_viewport_styles, _simple_sign_in_reflow and _side_by_side_styles):
# 1. Signed-out pages of layouts/application (sign-in, sign-up, password new/edit, unlock, confirmation, invitation accept, 2FA)
#    drop the body minimum width. Guarded by the signed-out-only attribute: core renders `data-left-navigation-collapsed` as
#    `!user_signed_in?`, so signed-in pages never match and keep core's 900/1140 px layout at every width. Do not widen this
#    selector to signed-in pages; their tables rely on the minimum width.
# 2. Below 900 px only (`@media (max-width: 899.98px)`), with the navigator collapsed and outside modals, core's datatable toolbar
#    (data-e2e="e2e-CO-topToolbar") may wrap and is capped to the visible width, and its left action group (its first element
#    child, `flex flex-1`) may wrap too. It only caps a maximum width and allows wrapping, so wherever the toolbar already fits it
#    is a no-op. The media query is what keeps 900 px and wider pixel-identical: do not drop or widen it.
# 3. Simple sign-in (users/sessions/new with @simple_sign_in, rendered in layouts/sign_in_halt) drops its 1140 px minimum. That
#    layout cannot carry a Deface override (its source starts with ERB comments before <!DOCTYPE>, so Nokogiri drops its <head>),
#    so the style is added to the view after div.sign-in-container, and only when @simple_sign_in is set.
# 4. The task page's Notes pane (side_by_side.rb) is capped to the visible width below 900 px and its Export/Import .md actions wrap.
#
# Turbolinks: the style block in <head> is unconditional and every selector depends on the current <body>, so it stays correct
# when Turbolinks keeps the head across sign-in/sign-out visits.
#
# Core hooks these rules depend on (if core renames one, that rule silently stops applying and the overflow returns; nothing
# breaks): .sci--layout[data-left-navigation-collapsed] and [data-navigator-collapsed], data-e2e="e2e-CO-topToolbar" with the
# left action group as its first element child, .modal, nav.navbar-sign-in-halt, and the add-on's own .obt-notes markup.
# test/narrow_viewports_check.js measures all of them; run it after a core upgrade.
#
# Known limitations (not fixed here):
# - Signed-in pages keep core's 900 px minimum (no responsive conversion); tables below the toolbar stay 900+ px wide.
# - The Filters flyout is clipped on the left in portrait below about 440 px (-96 px at 390 on /projects, -56 px for inventory
#   filters), identical before and after this fix: core's app/javascript/vue/shared/mixins/fixed_flyout.js right-anchors the
#   400+ px panel with no left clamp. Upstream fix: clamp the computed left to >= 8 px in setPosition. Add-on option if needed
#   sooner: a small script that, after a .sn-dropdown.fixed opens (MutationObserver), clamps its left to >= 8 px. A pure CSS
#   clamp was tried and rejected (it narrowed the panel at 768 px and still clipped at 320 px).
# - With the navigator panel open below 900 px (body minimum 1140 px) the toolbar is left as it is.
# - layouts/shareable_links (1140 px when signed out), Doorkeeper consent and registrations/new_with_provider (sign_in_halt)
#   are follow-ups; the last two can reuse _simple_sign_in_reflow.
# - Core's viewport meta disables zoom (maximum-scale=1, user-scalable=no), a separate WCAG 1.4.4 issue.
Deface::Override.new(
  virtual_path: 'layouts/application',
  name: 'openbench_narrow_viewport_styles_layouts_application',
  insert_bottom: 'head',
  partial: 'openbench_task_layout/narrow_viewport_styles'
)

Deface::Override.new(
  virtual_path: 'users/sessions/new',
  name: 'openbench_simple_sign_in_reflow',
  insert_after: 'div.sign-in-container',
  partial: 'openbench_task_layout/simple_sign_in_reflow'
)
