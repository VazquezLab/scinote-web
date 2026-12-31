# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module Calendar
    # Read-only ICS feeds. A feed's URL is a secret: stored encrypted with OBT_CALENDAR_KEY, never shown, logged, put in a
    # job's arguments or in an error message. Only the error's class name is kept.
    module Feeds
      HOSTS = %w(outlook.office365.com outlook.office.com calendar.google.com www.registrar.psu.edu).freeze
      MAX_BYTES = IcsSanitizer::MAX_BYTES

      class Disabled < StandardError; end

      module_function

      def enabled? = ENV['OBT_CALENDAR_KEY'].present?

      def hosts = HOSTS + ENV['OBT_CALENDAR_HOSTS'].to_s.split(/[\s,]+/).map(&:downcase).reject(&:empty?)

      def encryptor
        raise Disabled unless enabled?

        ActiveSupport::MessageEncryptor.new(OpenSSL::Digest::SHA256.digest(ENV.fetch('OBT_CALENDAR_KEY')),
                                            cipher: 'aes-256-gcm', serializer: JSON)
      end

      def encrypt(url) = encryptor.encrypt_and_sign(url, purpose: :obt_ics_url)

      def decrypt(ciphertext) = encryptor.decrypt_and_verify(ciphertext, purpose: :obt_ics_url)

      # The URL as it will be fetched (webcal is https), or nil when it is not one the server may fetch.
      def normalize(url)
        url = url.to_s.strip.sub(/\Awebcals?:/i, 'https:')
        return if url.length > 2000

        SafeFetch.allowed_uri(url, hosts)
        url
      rescue SafeFetch::Refused
        nil
      end

      # Never raises: a failure keeps the last good copy and records the error class.
      def refresh!(feed)
        return if feed.url_ciphertext.blank?

        headers = {}
        if feed.ics_text.present?
          headers['If-None-Match'] = feed.etag if feed.etag.present?
          headers['If-Modified-Since'] = feed.last_modified if feed.last_modified.present?
        end
        result = SafeFetch.get(decrypt(feed.url_ciphertext), hosts: hosts, max_bytes: MAX_BYTES, headers: headers)
        changes = { last_success_at: Time.current, last_error_class: nil }
        changes.merge!(ics_text: IcsSanitizer.call(result.body), etag: result.etag, last_modified: result.last_modified) if result.status == 200
        feed.update!(changes)
      rescue StandardError => e
        Rails.logger.warn("[obt] calendar feed #{feed.id} not refreshed: #{e.class}")
        ::OpenbenchTaskLayout::CalendarFeed.where(id: feed.id).update_all(last_error_class: e.class.name, updated_at: Time.current)
      end

      def enqueue_all
        return 0 unless enabled?

        ids = ::OpenbenchTaskLayout::CalendarFeed.where.not(url_ciphertext: nil).pluck(:id)
        ids.each { |id| ::OpenbenchTaskLayout::CalendarFeedRefreshJob.perform_later(id) }
        ids.size
      end

      def schedule(scheduler)
        scheduler.every('1h', first_in: '2m', tag: 'obt_calendar_feeds') do
          ActiveRecord::Base.connection_pool.with_connection { enqueue_all }
        end
      end
    end
  end
end
