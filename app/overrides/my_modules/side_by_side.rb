# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Task page (my_modules/protocols): put Notes and Protocol side by side.
# Only adds a class and a style partial; SciNote's template and Vue components are unchanged.
Deface::Override.new(
  virtual_path: 'my_modules/protocols',
  name: 'openbench_task_side_by_side_class',
  add_to_attributes: 'div.my-module-position-container',
  attributes: { class: 'obt-task-side-by-side' }
)

Deface::Override.new(
  virtual_path: 'my_modules/protocols',
  name: 'openbench_task_side_by_side_styles',
  insert_before: 'div.my-module-position-container',
  partial: 'openbench_task_layout/side_by_side_styles'
)

# Markdown Notes panel, placed right after Details so it sits next to the Protocol.
Deface::Override.new(
  virtual_path: 'my_modules/protocols',
  name: 'openbench_task_notes_panel',
  insert_after: '#myModuleShow',
  partial: 'openbench_task_layout/notes_panel'
)
