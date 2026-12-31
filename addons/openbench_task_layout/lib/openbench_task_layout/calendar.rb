# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'safe_fetch'

module OpenbenchTaskLayout
  # The lab calendar page (/obt/calendar): SciNote's task, experiment and equipment-booking dates, US federal holidays, manual
  # lab days, read-only ICS feeds and an .ics download. Plan: external calendars (owner approved 2026-12-30).
  module Calendar
    MAX_RANGE_DAYS = 62
    ADMIN_KINDS = %w(university_holiday closure).freeze
    MEMBER_KINDS = %w(lab conference field_trip).freeze
    KINDS = (ADMIN_KINDS + MEMBER_KINDS).freeze

    module_function

    # Dates are read in the lab's time zone, not the user's profile zone.
    def zone
      ActiveSupport::TimeZone[ENV.fetch('OBT_LAB_TIME_ZONE', 'America/New_York')] || ActiveSupport::TimeZone['America/New_York']
    end

    # "a|b|c": plain, case-insensitive substrings (never a regular expression).
    def terms(filter) = filter.to_s.split('|').map { |t| t.strip.downcase }.reject(&:empty?)

    def matches?(filter, text)
      down = text.to_s.downcase
      terms(filter).any? { |t| down.include?(t) }
    end
  end
end

%w(holidays ics_sanitizer ics_writer items feeds).each { |file| require_relative "calendar/#{file}" }
