# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# The Dashboard quick action "New task" is a keyboard-operable button.
#
# Core renders it as <div class="new-task btn btn-secondary"> (no role, not focusable), so it is skipped by Tab and not
# announced as a button. The replacement is a native <button type="button"> with the same classes and the same i18n key:
# core's dashboard/quick_start.js binds its click handler (which opens #create-task-modal) to `.quick-start-buttons .new-task`,
# and core's `.btn` / `.btn-secondary` styles (including the `.btn:focus` outline) still apply. Enter and Space activate a
# native button through the same click event. Focus returns to it when the dialog closes (see
# app/overrides/layouts/dashboard_new_task_focus.rb).
#
# `original:` is the exact current core markup. If the core line changes, Deface only logs `Deface: [ERROR]` and still applies
# the override; if core turns the div into a button itself, the `div.new-task` selector no longer matches and this does nothing.
Deface::Override.new(
  virtual_path: 'dashboards/_quick_start',
  name: 'openbench_dashboard_new_task_button',
  replace: 'div.new-task',
  original: '<div class="new-task btn btn-secondary"><i class="sn-icon sn-icon-new-task"></i>' \
            '<%= t("dashboard.quick_start.new_task") %></div>',
  text: '<button type="button" class="new-task btn btn-secondary"><i class="sn-icon sn-icon-new-task" aria-hidden="true"></i>' \
        '<%= t("dashboard.quick_start.new_task") %></button>'
)

# The quick-start icons are decorative icon-font glyphs; hide them from the accessibility tree so the New protocol and
# New report names are just their text. In Deface 1.9 a set_attributes value is literal attribute text (stored as
# data-erb-aria-hidden and written back as aria-hidden="true"), not Ruby, so it must not be quoted again.
Deface::Override.new(
  virtual_path: 'dashboards/_quick_start',
  name: 'openbench_dashboard_quick_start_icons_aria_hidden',
  set_attributes: 'div.quick-start-buttons i.sn-icon',
  attributes: { 'aria-hidden' => 'true' }
)
