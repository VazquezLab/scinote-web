# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Days entered by hand: members edit lab, conference and field trip days; team admins also holidays and closures.
  class CalendarDaysController < CalendarBaseController
    before_action :load_day, only: %i(update destroy)

    def create
      day = CalendarDay.new(day_params.merge(team_id: current_team.id, created_by_id: current_user.id))
      return render_403 unless may_edit?(day.kind)

      save(day)
    end

    def update
      return render_403 unless may_edit?(@day.kind)

      @day.assign_attributes(day_params)
      return render_403 unless may_edit?(@day.kind)

      save(@day)
    end

    def destroy
      return render_403 unless may_edit?(@day.kind)

      @day.destroy!
      back('obt-days', notice: t_cal('days.deleted'))
    end

    private

    def load_day
      @day = CalendarDay.find_by(id: params[:id], team_id: current_team.id)
      render_404 unless @day
    end

    # an unknown kind passes here and is refused by the model
    def may_edit?(kind) = team_admin? || !Calendar::ADMIN_KINDS.include?(kind)

    def day_params
      data = params.require(:day).permit(:title, :kind, :start_date, :end_date)
      data[:end_date] = data[:start_date] if data[:end_date].blank?
      data
    end

    def save(day)
      return back('obt-days', notice: t_cal('days.saved')) if day.save

      back('obt-days', alert: day.errors.full_messages.to_sentence)
    end
  end
end
