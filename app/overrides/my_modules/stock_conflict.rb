# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Clear message when a Consume save on a task's Assigned Items is refused because the stock changed since the dialog opened
# (lib/openbench_task_layout/stock_consumption.rb answers 409/422 with { obt_stock_conflict: true, message }). Core's Vue
# catch only shows "Something went wrong."; the inlined script replaces that flash with the server's message.
# Added to the task header partial (rendered by my_module_repositories/index), not to that view itself: Deface re-serializes
# the whole template it overrides, and it mangles that view's Vue binding `:can-assign="<%= ... %>"` into `: can-assign`,
# which breaks the Assigned Items component. The partial renders the script only on the Assigned Items page.
Deface::Override.new(
  virtual_path: 'my_modules/_header',
  name: 'openbench_stock_conflict_script',
  insert_after: 'div.my-module-header',
  partial: 'openbench_task_layout/stock_conflict_script'
)
