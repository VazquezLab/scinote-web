# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Editor font: MesloLGS Nerd Font Mono (vendor/assets/obt/fonts/) is the font of the writing and reading surfaces:
# - collaborative Notes (#obt-editor .tiptap, also read-only for viewers), its sync fallback (#obt-fallback) and the versions viewer;
# - every TinyMCE editor (step and result text, protocol description, project / experiment description modals, ...): the style
#   element has the id core's TinyMCE wrappers clone into each editor iframe (see the partial);
# - the label template ZPL editor (.label-textarea);
# - Handsontable data cells and cell editor (step and result tables, protocol templates, import previews, shareable links);
# - rendered rich text (.view-text-element, .tinymce-view, shareable links' .rtf-view) and inventory item cells.
# Not changed: UI chrome (menus, toolbars, buttons, table headers, the Handsontable context menu), ordinary form fields, comments,
# other lists, and exported documents (reports, print). Both layouts get the style and the Handsontable script: shareable links show
# text and tables to anonymous viewers (the font files are served without sign-in), and the style is Turbolinks-tracked: a tracked
# element present in one layout and missing in the other would turn every Turbolinks visit between them into a full page load.
# layouts/sign_in_halt cannot carry a Deface override (see narrow_viewports.rb) and is left by a full form submit anyway.
# test/editor_font_check.js checks every surface, the TinyMCE hook and the Handsontable re-render included; run it after a core upgrade.
%w(layouts/application layouts/shareable_links).each do |layout|
  Deface::Override.new(
    virtual_path: layout,
    name: "openbench_editor_font_styles_#{layout.tr('/', '_')}",
    insert_bottom: 'head',
    partial: 'openbench_task_layout/editor_font_styles'
  )

  Deface::Override.new(
    virtual_path: layout,
    name: "openbench_editor_font_hot_script_#{layout.tr('/', '_')}",
    insert_bottom: 'head',
    partial: 'openbench_task_layout/editor_font_hot_script'
  )
end
