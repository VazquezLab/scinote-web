# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # A read-only calendar shown to the team: fetched from a URL (encrypted, never shown) or uploaded as a file.
  # user_id stays NULL (team feeds) while personal feeds are deferred.
  class CalendarFeed < ::ApplicationRecord
    self.table_name = 'obt_calendar_feeds'

    belongs_to :team, class_name: '::Team'

    validates :name, presence: true, length: { maximum: 100 }
    validates :color, format: { with: /\A#\h{6}\z/ }
    validates :title_filter, :holiday_filter, length: { maximum: 500 }

    def url? = url_ciphertext.present?

    # shown as "stale since" when the last refresh failed
    def stale? = last_error_class.present?

    def inspect = "#<#{self.class.name} id: #{id.inspect}>" # never the ciphertext or the calendar text
  end
end
