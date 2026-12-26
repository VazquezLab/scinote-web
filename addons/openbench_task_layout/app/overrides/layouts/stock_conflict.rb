# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Shows the inventory guards' own message (lib/openbench_task_layout/stock_gate.rb: { obt_stock_conflict: true, obt_message }) where
# core's pages only say "Something went wrong": Consume, stock dialogs, unassign, and item / column / inventory deletion.
Deface::Override.new(
  virtual_path: 'layouts/application',
  name: 'openbench_stock_conflict_script',
  insert_bottom: 'body',
  partial: 'openbench_task_layout/stock_conflict_script'
)
