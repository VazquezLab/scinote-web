# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'uri'

module OpenbenchTaskLayout
  # Where browsers open the Notes WebSocket. OBT_SYNC_PUBLIC_URL (e.g. wss://eln.example.org/notes-sync/ws) is used when the sync server
  # sits behind the same HTTPS proxy as Rails; the path must not end in "/" because the Hocuspocus provider strips a trailing slash on
  # connect and reconnect. Unset: the development default ws://<request host>:OBT_SYNC_PORT (CSP origin from OBT_SYNC_ORIGIN).
  module SyncUrl
    module_function

    def public_url = ENV['OBT_SYNC_PUBLIC_URL'].presence

    def ws_url(request_host)
      public_url || "ws://#{request_host}:#{ENV.fetch('OBT_SYNC_PORT', '3100')}"
    end

    # connect-src source: the exact public URL (a slashless CSP path matches only itself), else the dev origin.
    def csp_source = public_url || ENV['OBT_SYNC_ORIGIN'].to_s.split(',').first.presence

    # Refuse to boot with a malformed public URL (called from the engine's after_initialize, like Secrets.validate!).
    def validate!(env = Rails.env)
      url = public_url or return
      uri = begin
        URI.parse(url)
      rescue URI::InvalidURIError
        nil
      end
      schemes = env.development? ? %w[wss ws] : %w[wss]
      problem =
        if uri.nil? then 'is not a valid URL'
        elsif !schemes.include?(uri.scheme) then "scheme must be #{schemes.join(' or ')}"
        elsif uri.host.blank? then 'host missing'
        elsif uri.userinfo then 'must not contain credentials'
        elsif uri.query || uri.fragment then 'must not contain a query or fragment'
        elsif !(1..65_535).cover?(uri.port) then 'invalid port'
        elsif uri.path.length > 1 && uri.path.end_with?('/') then 'path must not end with "/" (the provider strips it)'
        end
      raise ArgumentError, "OBT_SYNC_PUBLIC_URL #{problem}" if problem
    end
  end
end
