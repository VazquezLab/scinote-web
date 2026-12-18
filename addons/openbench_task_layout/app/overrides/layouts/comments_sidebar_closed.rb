# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# A closed comments sidebar leaves the keyboard tab order and the accessibility tree.
#
# Core hides the closed sidebar only by giving .comments-sidebar width 0 with overflow hidden, so its "Add a new comment..."
# textarea stays focusable off-screen: Tab from the sign-in and password reset forms (and Shift+Tab on signed-in pages) lands
# there. The styles make the closed panel's .sidebar-content visibility: hidden (after core's 0.3 s slide-out), on every page of
# layouts/application and on the step/result comment sidebars of layouts/shareable_links.
#
# Core's CommentsSidebar.open focuses the textarea before it adds .open, i.e. while the panel is still hidden, so the script
# focuses it again once the panel is open. It is also added to layouts/shareable_links (a no-op there) so a Turbolinks visit that
# starts on a shared link still has it. layouts/sign_in_halt renders no comments sidebar and is not overridden.
%w(layouts/application layouts/shareable_links).each do |layout|
  Deface::Override.new(
    virtual_path: layout,
    name: "openbench_comments_sidebar_closed_styles_#{layout.tr('/', '_')}",
    insert_bottom: 'head',
    partial: 'openbench_task_layout/comments_sidebar_closed_styles'
  )

  Deface::Override.new(
    virtual_path: layout,
    name: "openbench_comments_sidebar_focus_script_#{layout.tr('/', '_')}",
    insert_bottom: 'body',
    partial: 'openbench_task_layout/comments_sidebar_focus_script'
  )
end
