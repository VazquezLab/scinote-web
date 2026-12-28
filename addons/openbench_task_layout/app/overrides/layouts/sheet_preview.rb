# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# CSV / TSV / TXT / XLSX attachments shown as a table in SciNote's file viewer (see _sheet_preview_script.html.erb).
Deface::Override.new(
  virtual_path: 'layouts/application',
  name: 'openbench_sheet_preview_script',
  insert_bottom: 'body',
  partial: 'openbench_task_layout/sheet_preview_script'
)
