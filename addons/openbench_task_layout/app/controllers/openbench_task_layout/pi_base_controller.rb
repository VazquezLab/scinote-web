# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Everything of the PI view answers 404 unless the signed-in person is listed in OBT_PI_USER_IDS (a team owner too).
  class PiBaseController < HomeBaseController
    before_action :require_pi

    private

    def require_pi
      render_404 unless performed? || HomeDashboards.pi?(current_user)
    end
  end
end
