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

# Task header: the Navigator opener becomes a native, keyboard-operable button (core binds its click by class, so behavior is unchanged).
Deface::Override.new(
  virtual_path: 'my_modules/_header',
  name: 'openbench_task_navigator_open_button',
  replace: 'i.sci--layout--navigator-open',
  text: '<button type="button" class="sn-icon sn-icon-navigator sci--layout--navigator-open cursor-pointer p-1.5 border rounded ' \
        'border-sn-light-grey mr-4 bg-transparent" aria-label="Open navigator" title="Open navigator"></button>'
)

# All pages (the fluid and main layouts render layouts/application; shared links have their own layout): pop-ups fit narrow screens.
%w(layouts/application layouts/shareable_links).each do |layout|
  Deface::Override.new(
    virtual_path: layout,
    name: "openbench_mobile_modals_#{layout.tr('/', '_')}",
    insert_bottom: 'head',
    partial: 'openbench_task_layout/mobile_modals'
  )
end
