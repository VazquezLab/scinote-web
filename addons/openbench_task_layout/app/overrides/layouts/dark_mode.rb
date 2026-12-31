# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Dark mode: the signed-in user's choice as <meta> tags at the top of <head>, before application_pack.js (which holds theme.js).
# Only layouts/application: signed-out pages have no setting and follow the system. Not layouts/sign_in_halt (Deface drops its
# <head>, its ERB comments precede the DOCTYPE).
Deface::Override.new(
  virtual_path: 'layouts/application',
  name: 'openbench_dark_mode_meta',
  insert_top: 'head',
  partial: 'openbench_task_layout/theme_meta'
)
