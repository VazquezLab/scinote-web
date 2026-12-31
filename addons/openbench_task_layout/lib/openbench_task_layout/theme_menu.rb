# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Light / Dark / Match System Default in the header Settings menu. NavigationsController calls every private method named
  # settings_menu_links_<letters>_extension; theme.js handles the clicks and marks the current choice.
  module ThemeMenu
    private

    def settings_menu_links_obttheme_extension(links)
      links + %w(light dark system).map do |mode|
        { name: I18n.t("openbench_task_layout.theme.#{mode}"), url: "#obt-theme-#{mode}" }
      end
    end
  end
end
