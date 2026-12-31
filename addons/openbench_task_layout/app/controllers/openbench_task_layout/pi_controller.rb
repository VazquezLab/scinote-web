# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The PI view: experiment and project status at a glance.
  class PiController < PiBaseController
    def show
      @pi = HomeDashboards::Pi.new(current_user, current_team)
    end
  end
end
