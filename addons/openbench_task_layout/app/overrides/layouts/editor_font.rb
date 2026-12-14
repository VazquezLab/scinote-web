# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Editor font: MesloLGS NF (vendor/assets/obt/fonts/) is the default font of the editors' writing surfaces:
# - collaborative Notes (#obt-editor .tiptap, also read-only for viewers) and its sync fallback (#obt-fallback);
# - every TinyMCE editor (step and result text, protocol description, project / experiment description modals, ...): the style
#   element has the id core's TinyMCE wrappers clone into each editor iframe (see the partial);
# - the label template ZPL editor (.label-textarea).
# Not changed: read-only rendered views, Handsontable tables, ordinary form fields, comments, and all UI chrome (menus, toolbars,
# buttons). Editors exist only in layouts/application. The style is also added to layouts/shareable_links (no selector matches there,
# so no font is fetched) because it is Turbolinks-tracked: a tracked element present in one layout and missing in the other would turn
# every Turbolinks visit between them into a full page load. layouts/sign_in_halt cannot carry a Deface override (see
# narrow_viewports.rb) and is left by a full form submit anyway.
# test/editor_font_check.js checks every surface, the TinyMCE hook included; run it after a core upgrade.
%w(layouts/application layouts/shareable_links).each do |layout|
  Deface::Override.new(
    virtual_path: layout,
    name: "openbench_editor_font_styles_#{layout.tr('/', '_')}",
    insert_bottom: 'head',
    partial: 'openbench_task_layout/editor_font_styles'
  )
end
