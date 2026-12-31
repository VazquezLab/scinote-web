# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Lab activity heatmap: the unit is one distinct (person, task, local day) of task notebook work, taken from core's activities.
  # "Local" = Time.zone, which core sets to the viewer's zone for every request.
  module ActivityHeatmap
    WEEKS = 52

    # task_protocol + task_results without save-to-template (236) and link sharing (246-248), plus: task description (12),
    # start / uncheck step (35, 36), task results comments etc. (53), inventory items assigned (55), status (148), stock use (183).
    # Delete and archive types stay in: it is still notebook work, and each person/task/day counts once.
    def self.activity_types
      ::Extends::ACTIVITY_GROUPS[:task_protocol] + ::Extends::ACTIVITY_GROUPS[:task_results] -
        [236, 246, 247, 248] + [12, 35, 36, 53, 55, 148, 183]
    end

    def self.range(today = Date.current)
      (today - WEEKS.weeks).beginning_of_week(:sunday)..today
    end

    # { Date => number of distinct (person, task) pairs } for the local days in `dates`. owner: nil = everyone in the team.
    def self.counts(team, dates, owner: nil)
      sql = <<~SQL.squish
        SELECT local_date, COUNT(*) AS n
        FROM (SELECT DISTINCT ((activities.created_at AT TIME ZONE 'UTC') AT TIME ZONE :tz)::date AS local_date,
                              activities.owner_id, #{TASK_ID} AS task_id
              #{from_where(owner)}) AS contributions
        WHERE task_id IS NOT NULL
        GROUP BY local_date
      SQL
      select_rows(sql, team, dates, owner).to_h { |date, n| [date.to_date, n.to_i] }
    end

    # Ids of the tasks worked on during the local day `date`.
    def self.task_ids(team, date, owner: nil)
      sql = "SELECT DISTINCT #{TASK_ID} AS task_id #{from_where(owner)}"
      select_rows(sql, team, date..date, owner).flatten.compact.map(&:to_i)
    end

    # 0, else 1 + how many of the quartiles of the non-zero days lie strictly below the count (the minimum is always 1,
    # so all-equal or sparse data never renders dark).
    def self.levels(counts)
      sorted = counts.values.select(&:positive?).sort
      return counts.transform_values { 0 } if sorted.empty?

      quartiles = [0.25, 0.5, 0.75].map { |q| quantile(sorted, q) }
      counts.transform_values { |n| n.positive? ? 1 + quartiles.count { |q| q < n } : 0 }
    end

    def self.quantile(sorted, fraction)
      position = (sorted.size - 1) * fraction
      low = sorted[position.floor]
      low + ((sorted[position.ceil] - low) * (position - position.floor))
    end
    private_class_method :quantile

    # Protocol templates have no my_module_id and drop out. Raw SQL so soft-deleted results are still joined.
    TASK_ID = <<~SQL.squish
      CASE activities.subject_type
        WHEN 'MyModule' THEN activities.subject_id
        WHEN 'Protocol' THEN protocols.my_module_id
        WHEN 'ResultBase' THEN results.my_module_id
      END
    SQL
    private_constant :TASK_ID

    def self.from_where(owner)
      <<~SQL.squish
        FROM activities
        LEFT JOIN protocols ON activities.subject_type = 'Protocol' AND protocols.id = activities.subject_id
        LEFT JOIN results ON activities.subject_type = 'ResultBase' AND results.id = activities.subject_id
        WHERE activities.team_id = :team_id AND activities.owner_id IS NOT NULL AND activities.type_of IN (:types)
          AND activities.created_at >= :from AND activities.created_at < :to
          #{'AND activities.owner_id = :owner_id' if owner}
      SQL
    end
    private_class_method :from_where

    # The UTC bounds of the local days (a day is 23 or 25 hours long around a DST change); compared with the plain column.
    def self.select_rows(sql, team, dates, owner)
      binds = { tz: Time.zone.tzinfo.name, team_id: team.id, types: activity_types, owner_id: owner&.id,
                from: dates.first.in_time_zone.beginning_of_day.utc,
                to: (dates.last + 1.day).in_time_zone.beginning_of_day.utc }
      ::Activity.connection.select_rows(::Activity.sanitize_sql([sql, binds]))
    end
    private_class_method :select_rows
  end
end
