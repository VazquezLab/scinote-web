# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # A day or span of days entered by hand on the lab calendar (no times, no recurrence).
  class CalendarDay < ::ApplicationRecord
    self.table_name = 'obt_calendar_days'

    belongs_to :team, class_name: '::Team'

    validates :title, presence: true, length: { maximum: 200 }
    validates :kind, inclusion: { in: ->(_) { OpenbenchTaskLayout::Calendar::KINDS } }
    validates :start_date, :end_date, presence: true
    validate :span

    scope :between, ->(from, to) { where('start_date <= ? AND end_date >= ?', to, from) }

    private

    def span
      return unless start_date && end_date

      errors.add(:end_date, 'is before the start date') if end_date < start_date
      errors.add(:end_date, 'is more than a year after the start date') if end_date - start_date > 366
    end
  end
end
