# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Column formulas of step / result / protocol-template tables: header icon, typeset hover and popover, wherever core loads
# the libraries of its table formulas (so Handsontable is defined there).
Deface::Override.new(
  virtual_path: 'shared/_formulas_libraries',
  name: 'openbench_formula_tables',
  insert_after: "erb[loud]:contains('stylesheet_link_tag')",
  partial: 'openbench_task_layout/formula_tables'
)
