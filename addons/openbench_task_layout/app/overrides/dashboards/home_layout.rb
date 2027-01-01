# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Home blocks in the user's saved order (home_layout.rb): the widget loop is replaced by one over request-local copies, so the shared
# Extends::DEFAULT_DASHBOARD_CONFIGURATION is never changed; the grips are added by the obt_home_layout pack.
Deface::Override.new(
  virtual_path: 'dashboards/show',
  name: 'openbench_home_layout',
  replace_contents: 'div.dashboard-container',
  partial: 'openbench_task_layout/home/dashboard_widgets'
)

# Reset link, save status and the live region below the widgets; the pack and the no-cache directive (Back always asks the server).
Deface::Override.new(
  virtual_path: 'dashboards/show',
  name: 'openbench_home_layout_controls',
  insert_after: 'div.dashboard-container',
  partial: 'openbench_task_layout/home/layout_controls'
)
