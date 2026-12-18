# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# "Create with AI": core's two buttons are dead without SciNote's closed add-on; the hook partial hides them (see the partial).
# Templates list: after the protocol preview modal, a plain-HTML partial rendered only near the end of protocols/index. Not on
# protocols/index itself: Deface re-serializes the whole view through Nokogiri, which breaks the Vue props of <protocols-table>
# (`:actions-url="'<%= ... %>'"` becomes `: actions-url=...`, the others lose their colon), so the templates list never mounts.
Deface::Override.new(
  virtual_path: 'protocols/index/_protocol_preview_modal',
  name: 'openbench_ai_import_hook_protocols_index',
  insert_after: 'div#protocol-preview-modal',
  partial: 'openbench_task_layout/ai_import/hook'
)

# Task page (Protocol actions menu): same anchor as side_by_side.rb.
Deface::Override.new(
  virtual_path: 'my_modules/protocols',
  name: 'openbench_ai_import_hook_my_modules_protocols',
  insert_before: 'div.my-module-position-container',
  partial: 'openbench_task_layout/ai_import/hook'
)
