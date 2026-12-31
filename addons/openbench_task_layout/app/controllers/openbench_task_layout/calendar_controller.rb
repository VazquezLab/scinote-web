# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The lab calendar page, its data and the .ics download.
  class CalendarController < CalendarBaseController
    # SciNote's page around the calendar needs SciNote's routes (this controller's namespace is the add-on's own)
    include ::Rails.application.routes.url_helpers

    helper ::Rails.application.routes.url_helpers
    layout 'fluid'

    def show
      today = Calendar.zone.today
      @days = CalendarDay.where(team_id: current_team.id).where(end_date: (today - 60)..).order(:start_date, :id)
      @feeds = CalendarFeed.where(team_id: current_team.id).order(:id)
      render 'openbench_task_layout/calendar', formats: [:html]
    end

    def events
      from, to = range
      return head :bad_request unless from

      items = Calendar::Items.new(user: current_user, team: current_team).all(from: from, to: to)
      render json: { items: items.map { |i| serialize(i) } + days(from, to) + federal(from, to) }
    end

    # [{date, label, kind}]: federal, manual holidays and closures, and feed days matching the feed's holiday filter
    def holidays
      from, to = range
      return head :bad_request unless from

      list = Calendar::Holidays.between(from, to).map { |date, label| { date: date, label: label, kind: 'federal' } }
      CalendarDay.where(team_id: current_team.id, kind: Calendar::ADMIN_KINDS).between(from, to).find_each do |day|
        each_date(day.start_date, day.end_date, from, to) { |date| list << { date: date, label: day.title, kind: day.kind } }
      end
      CalendarFeed.where(team_id: current_team.id).find_each do |feed|
        next if Calendar.terms(feed.holiday_filter).empty?

        Calendar::IcsSanitizer.all_day_events(feed.ics_text).each do |event|
          next unless Calendar.matches?(feed.holiday_filter, event[:title])

          each_date(event[:start], event[:end], from, to) { |date| list << { date: date, label: event[:title], kind: 'university_holiday' } }
        end
      end
      render json: list.uniq.sort_by { |h| [h[:date], h[:label]] }
    end

    def feed_data
      feeds = CalendarFeed.where(team_id: current_team.id).order(:id).map do |feed|
        { id: feed.id, name: feed.name, color: feed.color, title_filter: Calendar.terms(feed.title_filter), ics: feed.ics_text,
          stale_since: (feed.stale? ? (feed.last_success_at || feed.created_at).in_time_zone(Calendar.zone).to_date : nil) }
      end
      render json: { feeds: feeds }
    end

    def download
      mine = params[:scope] != 'team'
      items = Calendar::Items.new(user: current_user, team: current_team).all(mine: mine)
      send_data Calendar::IcsWriter.call(items), type: 'text/calendar; charset=utf-8', disposition: 'attachment',
                                                 filename: "scinote-#{mine ? 'my' : 'team'}-calendar-#{Calendar.zone.today.iso8601}.ics"
    end

    private

    def range
      from = Date.iso8601(params[:from].to_s)
      to = Date.iso8601(params[:to].to_s)
      [from, to] if from <= to && (to - from) < Calendar::MAX_RANGE_DAYS && from.year.between?(1970, 2200)
    rescue Date::Error
      nil
    end

    def each_date(first, last, from, to, &) = ([first, from].max..[last, to].min).each(&)

    # Timed items carry instants; recurring ones carry the lab's wall-clock times, expanded by the browser.
    def serialize(item)
      data = item.slice(:uid, :kind, :title, :url, :all_day)
      if item[:all_day]
        data.merge!(start: item[:start].iso8601, end: item[:end].iso8601)
      elsif item[:rrule]
        data.merge!(start: wall(item[:start]), end: wall(item[:end]))
      else
        data.merge!(start: item[:start].utc.iso8601, end: item[:end].utc.iso8601)
      end
      data[:rrule] = rule(item) if item[:rrule]
      data
    end

    def wall(time) = time.in_time_zone(Calendar.zone).strftime('%Y-%m-%dT%H:%M:%S')

    def rule(item)
      rule = item[:rrule]
      parts = ["FREQ=#{rule[:freq]}"]
      parts << "INTERVAL=#{rule[:interval]}" if rule[:interval]
      parts << "COUNT=#{rule[:count]}" if rule[:count]
      if rule[:until]
        limit = rule[:until].in_time_zone(Calendar.zone)
        parts << "UNTIL=#{item[:all_day] ? limit.strftime('%Y%m%d') : limit.strftime('%Y%m%dT%H%M%S')}"
      end
      parts.join(';')
    end

    def days(from, to)
      CalendarDay.where(team_id: current_team.id).between(from, to).order(:start_date, :id).map do |day|
        { uid: "obt-day-#{day.id}", kind: day.kind, title: day.title, all_day: true,
          start: day.start_date.iso8601, end: day.end_date.iso8601 }
      end
    end

    def federal(from, to)
      Calendar::Holidays.between(from, to).map do |date, label|
        { uid: "obt-federal-#{date.iso8601}", kind: 'federal', title: label, all_day: true, start: date.iso8601, end: date.iso8601 }
      end
    end
  end
end
