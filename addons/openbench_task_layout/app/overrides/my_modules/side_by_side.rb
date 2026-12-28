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

# "Items used" below Notes: recorded uses of inventory items.
Deface::Override.new(
  virtual_path: 'my_modules/protocols',
  name: 'openbench_task_item_uses',
  insert_after: '#myModuleShow',
  partial: 'openbench_task_layout/item_uses',
  sequence: { before: 'openbench_task_notes_panel' }
)

# uses.js on every task page: "Assigned items" opens its form "Where is it now?" (core component assigned_items/repository.vue).
# Not in my_module_repositories/index itself: Deface breaks the Vue attributes (`:can-assign`) of any template it touches.
Deface::Override.new(
  virtual_path: 'my_modules/_header',
  name: 'openbench_task_uses_script',
  insert_after: 'div.my-module-header',
  partial: 'openbench_task_layout/uses_script'
)

# Task header: the Navigator opener becomes a native, keyboard-operable button (core binds its click by class, so behavior is unchanged).
# aria-expanded: "false" is right whenever the button is shown (core hides it while the pane is open); float-nav.js keeps it in sync.
Deface::Override.new(
  virtual_path: 'my_modules/_header',
  name: 'openbench_task_navigator_open_button',
  replace: 'i.sci--layout--navigator-open',
  text: '<button type="button" class="sn-icon sn-icon-navigator sci--layout--navigator-open cursor-pointer p-1.5 border rounded ' \
        'border-sn-light-grey mr-4 bg-transparent" aria-label="Open navigator" title="Open navigator" aria-expanded="false" ' \
        'aria-controls="obtNavigatorPane"></button>'
)

# float-nav.js on every task page that has the opener (the header is rendered by protocols, activities, archive, results, inventories
# and reports). After the header box, not next to the button: core's `.sci--layout--navigator-open + h1` rule must keep matching.
Deface::Override.new(
  virtual_path: 'my_modules/_header',
  name: 'openbench_task_float_nav_script',
  insert_after: 'div.my-module-header',
  partial: 'openbench_task_layout/float_nav_script'
)

# The Navigator pane gets an id so the opener's aria-controls can point at it (every page; core's div has no id).
Deface::Override.new(
  virtual_path: 'layouts/application',
  name: 'openbench_navigator_pane_id',
  set_attributes: 'div.sci--layout-navigation-navigator',
  attributes: { id: 'obtNavigatorPane' }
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
