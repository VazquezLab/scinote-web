# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Everything on the lab calendar is per team (the current one): members see it, team admins manage feeds and closures.
  class CalendarBaseController < ::ApplicationController
    # SciNote's error pages, redirects and layout need SciNote's routes. This namespace is an isolated engine, which gives every
    # subclass the engine's own route helpers: the app's are put back on top of them for each one.
    def self.inherited(subclass)
      super
      subclass.include(::Rails.application.routes.url_helpers)
      subclass.helper(::Rails.application.routes.url_helpers)
    end

    before_action :check_team

    private

    def check_team
      render_404 unless current_team && can_read_team?(current_team)
    end

    def team_admin? = can_manage_team?(current_team)
    helper_method :team_admin?

    def back(anchor, notice: nil, alert: nil)
      flash[:success] = notice if notice
      flash[:alert] = alert if alert
      # a literal path: controllers of an isolated engine get the engine's own route helpers
      redirect_to "#{request.script_name}/obt/calendar##{anchor}", status: :see_other
    end

    def t_cal(key, **options) = I18n.t("obt_calendar.#{key}", **options)
  end
end
