# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The argument is the feed's id only, never its URL. Feeds.refresh! never raises, so no failed job row (with a message and
  # backtrace) is kept.
  class CalendarFeedRefreshJob < ::ApplicationJob
    queue_as :default

    def perform(feed_id)
      feed = CalendarFeed.find_by(id: feed_id)
      Calendar::Feeds.refresh!(feed) if feed
    end
  end
end
