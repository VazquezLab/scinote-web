# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module Calendar
    # US federal holidays by the statutory rules (5 U.S.C. 6103): a fixed date on a Saturday is observed the Friday before,
    # on a Sunday the Monday after. Computed, not fetched. PSU works on some of them.
    module Holidays
      FIXED = { [1, 1] => "New Year's Day", [6, 19] => 'Juneteenth', [7, 4] => 'Independence Day', [11, 11] => 'Veterans Day',
                [12, 25] => 'Christmas Day' }.freeze
      # [month, weekday (0 = Sunday), nth (-1 = last)]
      MOVING = { 'Martin Luther King Jr. Day' => [1, 1, 3], "Washington's Birthday" => [2, 1, 3], 'Memorial Day' => [5, 1, -1],
                 'Labor Day' => [9, 1, 1], 'Columbus Day' => [10, 1, 2], 'Thanksgiving Day' => [11, 4, 4] }.freeze

      module_function

      # [[observed date, label], ...] of the calendar year the holiday belongs to (New Year may be observed on Dec 31 before).
      def for_year(year)
        fixed = FIXED.filter_map do |(month, day), name|
          next if month == 6 && year < 2021

          date = Date.new(year, month, day)
          observed = if date.saturday?
                       date - 1
                     elsif date.sunday?
                       date + 1
                     else
                       date
                     end
          [observed, observed == date ? name : "#{name} (observed)"]
        end
        moving = MOVING.map { |name, (month, wday, nth)| [nth_weekday(year, month, wday, nth), name] }
        (fixed + moving).sort_by(&:first)
      end

      def between(from, to)
        (from.year..(to.year + 1)).flat_map { |y| for_year(y) }.select { |date, _| date.between?(from, to) }.sort_by(&:first)
      end

      def nth_weekday(year, month, wday, nth)
        if nth.negative?
          last = Date.new(year, month, -1)
          last - ((last.wday - wday) % 7)
        else
          first = Date.new(year, month, 1)
          first + ((wday - first.wday) % 7) + (7 * (nth - 1))
        end
      end
    end
  end
end
