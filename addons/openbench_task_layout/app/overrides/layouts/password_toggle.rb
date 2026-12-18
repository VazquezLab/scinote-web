# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Password visibility toggles (the eye icons that core's initShowPassword adds after every password field) become native buttons
# reachable with Tab and operable with Enter/Space (vendor/assets/obt/password-toggle.js).
#
# layouts/application covers the main and fluid layouts: sign-in, sign-up, password reset, invitation, settings and the 2FA modal.
# layouts/shareable_links gets the script only, so a Turbolinks visit that starts on a shared link still has the enhancer.
Deface::Override.new(
  virtual_path: 'layouts/application',
  name: 'openbench_password_toggle_styles_layouts_application',
  insert_bottom: 'head',
  partial: 'openbench_task_layout/password_toggle_styles'
)

%w(layouts/application layouts/shareable_links).each do |layout|
  Deface::Override.new(
    virtual_path: layout,
    name: "openbench_password_toggle_script_#{layout.tr('/', '_')}",
    insert_bottom: 'body',
    partial: 'openbench_task_layout/password_toggle_script'
  )
end

# layouts/sign_in_halt is NOT overridden: its source starts with ERB comments before <!DOCTYPE>, so any Deface override there
# makes Nokogiri drop <head> and render everything inside <body>. Its only page with a password field is the simple sign-in
# (users/sessions/new with @simple_sign_in), so the toggle assets are added to that view instead, only when it renders in that layout.
Deface::Override.new(
  virtual_path: 'users/sessions/new',
  name: 'openbench_password_toggle_simple_sign_in',
  insert_after: 'div.sign-in-container',
  partial: 'openbench_task_layout/password_toggle_simple_sign_in'
)
