# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Data for the Home "Lab activity" widget (lib/openbench_task_layout/activity_heatmap.rb). Signed in, current team only.
  class ActivityHeatmapController < ::ApplicationController
    before_action :check_team_and_scope

    # ?scope=lab|me -> { from, to, days: { "YYYY-MM-DD": [contributions, level 1..4] } } (days without activity omitted)
    def index
      range = ActivityHeatmap.range
      counts = cached_counts(range)
      levels = ActivityHeatmap.levels(counts)
      render json: { from: range.first, to: range.last,
                     days: counts.to_h { |date, n| [date.iso8601, [n, levels[date]]] } }
    end

    # ?date=YYYY-MM-DD&scope=lab|me -> { tasks: [{ name, url }], hidden }: the tasks of that day. No person names.
    def day
      date = parse_date(params[:date])
      return head :unprocessable_content unless date

      ids = ActivityHeatmap.task_ids(current_team, date, owner: owner)
      tasks = ::MyModule.readable_by_user(current_user, current_team).where(id: ids).order(:name, :id).to_a.uniq
      render json: { tasks: tasks.map { |t| { name: t.name, url: main_app.protocols_my_module_path(t) } },
                     hidden: ids.size - tasks.size }
    end

    private

    # The lab-wide counts take ~150 ms at 500,000 activities (no index helps: they read most of the year): kept for 5 minutes.
    # "Me" is read every time.
    def cached_counts(range)
      return ActivityHeatmap.counts(current_team, range, owner: owner) if owner

      Rails.cache.fetch(['obt_activity_heatmap', current_team.id, Time.zone.name, range.last], expires_in: 5.minutes) do
        ActivityHeatmap.counts(current_team, range)
      end
    end

    def check_team_and_scope
      return head :forbidden unless current_team

      head :unprocessable_content unless %w(lab me).include?(params[:scope])
    end

    def owner = params[:scope] == 'me' ? current_user : nil

    def parse_date(value)
      Date.iso8601(value) if value.to_s.match?(/\A\d{4}-\d{2}-\d{2}\z/)
    rescue Date::Error
      nil
    end
  end
end
