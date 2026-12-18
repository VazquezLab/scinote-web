# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Focus returns to the Dashboard "New task" button when the create-task dialog closes.
#
# Core opens #create-task-modal from JS (`.modal('show')`), not through Bootstrap's data-api, so Bootstrap does not return focus
# to the trigger on close, and the Vue component's remount then drops focus to <body>. The script is added at the end of <body>
# of layouts/application and layouts/shareable_links and runs once per full page load (data-turbolinks-eval="false"); its
# listeners are delegated on `document`, which Turbolinks keeps, so they also cover Dashboard reached by a Turbolinks visit.
# layouts/sign_in_halt is not overridden: its sign-in form does a full submit, and the redirect fully loads Dashboard.
%w(layouts/application layouts/shareable_links).each do |layout|
  Deface::Override.new(
    virtual_path: layout,
    name: "openbench_dashboard_new_task_focus_script_#{layout.tr('/', '_')}",
    insert_bottom: 'body',
    partial: 'openbench_task_layout/dashboard_new_task_focus_script'
  )
end
