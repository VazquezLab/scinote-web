# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Home | Lab | PI above SciNote's Home (the add-on's Lab and PI pages carry the same strip).
Deface::Override.new(
  virtual_path: 'dashboards/show',
  name: 'openbench_home_tabs',
  insert_before: 'div.dashboard-header',
  partial: 'openbench_task_layout/home/tabs'
)
