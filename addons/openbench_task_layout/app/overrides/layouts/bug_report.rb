# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# "Report a bug" (vendor/assets/obt/bug.js): the panel on signed-in pages, and on the sign-in page only the removal of any saved draft
# (sign-out and session expiry both end there; not layouts/main, which signed-in pages use too).
Deface::Override.new(
  virtual_path: 'layouts/application',
  name: 'openbench_bug_report_script',
  insert_bottom: 'body',
  partial: 'openbench_task_layout/bug_report_script'
)

Deface::Override.new(
  virtual_path: 'users/sessions/new',
  name: 'openbench_bug_report_purge_draft',
  insert_after: 'div.sign-in-container',
  partial: 'openbench_task_layout/bug_report_purge'
)
