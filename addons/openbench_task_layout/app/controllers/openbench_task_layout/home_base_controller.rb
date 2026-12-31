# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Pages of the add-on's Home views, inside SciNote's layout. Always about the selected team.
  # SciNote's routes are reached through main_app here (this controller's namespace is the add-on's own).
  class HomeBaseController < ::ApplicationController
    helper ::Rails.application.routes.url_helpers
    layout 'fluid'

    before_action :require_team

    private

    def require_team
      response.headers['Cache-Control'] = 'no-store'
      render_404 unless current_team && can_read_team?(current_team)
    end
  end
end
