# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# "Where used" on the item card (core leaves an empty #obt-item-panel there and announces it), and the outline of the mention a link
# from that panel leads to.
Deface::Override.new(
  virtual_path: 'layouts/application',
  name: 'openbench_where_used_script',
  insert_bottom: 'body',
  partial: 'openbench_task_layout/where_used_script'
)

# A saved inventory filter opened from a Notes link (?obt_filter=<id>).
Deface::Override.new(
  virtual_path: 'layouts/application',
  name: 'openbench_saved_filter_script',
  insert_bottom: 'body',
  partial: 'openbench_task_layout/saved_filter_script'
)

# "Vials in stock": its section on that card and the table on hover.
Deface::Override.new(
  virtual_path: 'layouts/application',
  name: 'openbench_vials_script',
  insert_bottom: 'body',
  partial: 'openbench_task_layout/vials_script'
)
