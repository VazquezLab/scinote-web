# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module Calendar
    # What SciNote itself puts on the calendar, limited to what the user can read in the current team. One item:
    # { uid:, kind:, title:, url:, all_day:, start:, end: (Date inclusive, or Time), rrule: nil or {freq:, interval:, count:, until:} }
    class Items
      include ::Canaid::Helpers::PermissionsHelper

      SHOWN = %w(DAILY WEEKLY MONTHLY YEARLY).freeze

      def initialize(user:, team:)
        @user = user
        @team = team
        @routes = ::Rails.application.routes.url_helpers
      end

      # from / to: Dates, or nil for everything (download); mine: only the user's own tasks, their experiments, their bookings
      def all(from: nil, to: nil, mine: false)
        tasks(from, to, mine) + experiments(from, to, mine) + bookings(from, to, mine)
      end

      def tasks(from, to, mine)
        scope = readable_tasks
        scope = scope.where(id: ::UserMyModule.where(user_id: @user.id).select(:my_module_id)) if mine
        if from
          window = Calendar.zone.local(from.year, from.month, from.day)..Calendar.zone.local(to.year, to.month, to.day).end_of_day
          scope = scope.where(started_on: window).or(scope.where(due_date: window))
        end
        scope.pluck(:id, :name, :started_on, :due_date).flat_map do |id, name, started, due|
          url = @routes.protocols_my_module_path(id)
          [['start', started, 'Task starts'], ['due', due, 'Task due']].filter_map do |part, time, label|
            date = time&.in_time_zone(Calendar.zone)&.to_date
            item("obt-task-#{id}-#{part}", 'task', "#{label}: #{name}", url, date, from, to)
          end
        end
      end

      def experiments(from, to, mine)
        scope = ::Experiment.readable_by_user(@user).joins(:project)
                            .where(experiments: { archived: false }, projects: { archived: false, team_id: @team.id })
        scope = scope.where(id: readable_tasks.where(id: ::UserMyModule.where(user_id: @user.id).select(:my_module_id)).select(:experiment_id)) if mine
        scope = scope.where(start_date: from..to).or(scope.where(due_date: from..to)) if from
        ::Experiment.where(id: scope.select(:id)).pluck(:id, :name, :start_date, :due_date).flat_map do |id, name, started, due|
          url = @routes.my_modules_experiment_path(id)
          [['start', started, 'Experiment starts'], ['due', due, 'Experiment due']].filter_map do |part, date, label|
            item("obt-experiment-#{id}-#{part}", 'experiment', "#{label}: #{name}", url, date, from, to)
          end
        end
      end

      def bookings(from, to, mine)
        return [] unless ::Repository.equipment_booking_enabled?

        repositories = ::Repository.readable_by_user(@user).where(archived: false)
                                   .select { |r| can_read_equipment_bookings?(@user, r) }
        return [] if repositories.empty?

        events = ::CalendarEvent.with_active_repository_rows.where(repository_rows: { repository_id: repositories.map(&:id) })
                                .where(event_type: :equipment_booking)
        events = events.assigned_users_filter(@user.id) if mine
        events = in_window(events, from, to) if from
        events.includes(:subject).order(:id).filter_map { |event| booking(event) }
      end

      private

      def readable_tasks
        ::MyModule.readable_by_user(@user).active.joins(experiment: :project)
                  .where(experiments: { archived: false }, projects: { archived: false, team_id: @team.id })
      end

      def item(uid, kind, title, url, date, from, to)
        return unless date && (!from || date.between?(from, to))

        { uid: uid, kind: kind, title: title, url: url, all_day: true, start: date, end: date, rrule: nil }
      end

      # core's datetime_filter drops a recurring series that began before the window: those are selected by their start and end
      def in_window(events, from, to)
        first = Calendar.zone.local(from.year, from.month, from.day)
        last = Calendar.zone.local(to.year, to.month, to.day).end_of_day
        events.where(<<~SQL.squish, first: first.utc, last: last.utc, from: from, to: to)
          (calendar_events.start_datetime <= :last AND calendar_events.end_datetime >= :first)
          OR (calendar_events.start_date <= :to AND calendar_events.end_date >= :from)
          OR (calendar_events.frequency IS NOT NULL AND calendar_events.frequency <> 'ONCE'
              AND (calendar_events.start_datetime <= :last OR calendar_events.start_date <= :to)
              AND (calendar_events.repeat_until IS NULL OR calendar_events.repeat_until >= :first))
        SQL
      end

      def booking(event)
        all_day = event.start_date.present? && event.end_date.present?
        first = all_day ? event.start_date : event.start_datetime
        last = all_day ? event.end_date : event.end_datetime
        return unless first && last

        row = event.subject
        { uid: "obt-booking-#{event.id}", kind: 'booking', title: [event.name.presence || 'Booking', row.name].join(' - '),
          url: @routes.repository_repository_row_path(row.repository_id, row.id), all_day: all_day, start: first, end: last,
          rrule: rule(event) }
      end

      # as the bookings page maps it (calendar_view.vue buildRRule); unknown values are not repeated
      def rule(event)
        frequency = event.frequency.to_s
        return if frequency.empty? || frequency == 'ONCE'
        return (SHOWN.include?(frequency) ? { freq: frequency } : nil) unless frequency == 'CUSTOM'
        return unless SHOWN.include?(event.interval_unit.to_s)

        rule = { freq: event.interval_unit }
        rule[:interval] = event.interval if event.interval.to_i > 1
        if event.repeat_count.to_i.positive?
          rule[:count] = event.repeat_count
        elsif event.repeat_until
          rule[:until] = event.repeat_until
        end
        rule
      end
    end
  end
end
