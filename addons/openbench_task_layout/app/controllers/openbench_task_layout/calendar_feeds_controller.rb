# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Feed management, team admins only. The URL comes in once (params ics_url, filtered from logs) and never goes out again.
  class CalendarFeedsController < CalendarBaseController
    before_action :check_admin
    before_action :load_feed, except: :create

    def create
      feed = CalendarFeed.new(feed_params.merge(team_id: current_team.id))
      feed.color = '#1f7a5c' if feed.color.blank? # obt-dark-ok: a feed's own color (the calendar derives dark tints)
      url = params[:ics_url].to_s.strip
      file = params[:ics_file]
      return back('obt-feeds', alert: t_cal('feeds.url_or_file')) if url.present? == file.respond_to?(:read)

      if url.present?
        return back('obt-feeds', alert: t_cal('feeds.no_key')) unless Calendar::Feeds.enabled?

        url = Calendar::Feeds.normalize(url)
        return back('obt-feeds', alert: t_cal('feeds.bad_url', hosts: Calendar::Feeds.hosts.join(', '))) unless url

        feed.url_ciphertext = Calendar::Feeds.encrypt(url)
        feed.url_host = URI.parse(url).host
      else
        return unless (text = read_file(file))

        feed.ics_text = text
        feed.last_success_at = Time.current
      end
      return back('obt-feeds', alert: feed.errors.full_messages.to_sentence) unless feed.save

      CalendarFeedRefreshJob.perform_later(feed.id) if feed.url?
      back('obt-feeds', notice: t_cal(feed.url? ? 'feeds.added_url' : 'feeds.added_file'))
    end

    def update
      return back('obt-feeds', notice: t_cal('feeds.saved')) if @feed.update(feed_params)

      back('obt-feeds', alert: @feed.errors.full_messages.to_sentence)
    end

    # a new copy of an uploaded calendar; a failure keeps the previous one
    def file
      return back('obt-feeds', alert: t_cal('feeds.url_or_file')) if @feed.url? || !params[:ics_file].respond_to?(:read)
      return unless (text = read_file(params[:ics_file]))

      @feed.update!(ics_text: text, last_success_at: Time.current, last_error_class: nil)
      back('obt-feeds', notice: t_cal('feeds.saved'))
    end

    def refresh
      CalendarFeedRefreshJob.perform_later(@feed.id) if @feed.url?
      back('obt-feeds', notice: t_cal('feeds.refreshing'))
    end

    def destroy
      @feed.destroy!
      back('obt-feeds', notice: t_cal('feeds.deleted'))
    end

    private

    def check_admin
      render_403 unless team_admin?
    end

    def load_feed
      @feed = CalendarFeed.find_by(id: params[:id], team_id: current_team.id)
      render_404 unless @feed
    end

    def feed_params = params.require(:feed).permit(:name, :color, :title_filter, :holiday_filter)

    def read_file(file)
      Calendar::IcsSanitizer.call(file.read(Calendar::IcsSanitizer::MAX_BYTES + 1))
    rescue Calendar::IcsSanitizer::NotCalendar
      back('obt-feeds', alert: t_cal('feeds.not_calendar'))
      nil
    end
  end
end
