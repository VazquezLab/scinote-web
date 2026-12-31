# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Rack middleware at the TOP of the stack: caps request bodies of the add-on's POST endpoints by counting actual bytes
  # (works without Content-Length / with chunked bodies) BEFORE Rails logs, instruments or parses parameters.
  class BodyLimit
    LIMITS = { %r{\A/obt/mentions/resolve\z} => 64 * 1024, %r{\A/obt/images/resolve\z} => 64 * 1024, %r{\A/obt/internal/docs/\d+(/restore)?\z} => 16 * 1024 * 1024,
               %r{\A/obt/tasks/\d+/notes/images\z} => (10 * 1024 * 1024) + (64 * 1024), # pasted Notes images: 10 MiB + multipart overhead
               %r{\A/obt/tasks/\d+/inserts/attachment\z} => ((ENV['FILE_MAX_SIZE_MB'] || 50).to_i * 1024 * 1024) + (64 * 1024),
               %r{\A/obt/tasks/\d+/inserts/templates\z} => 512 * 1024,
               %r{\A/obt/tasks/\d+/step_links\z} => 16 * 1024,
               %r{\A/obt/map/plans(/\d+)?\z} => (10 * 1024 * 1024) + (64 * 1024),   # floor plan pictures, as Notes images
               # calendar feeds: an uploaded .ics of up to 10 MiB (the edit and delete forms POST here too)
               %r{\A/obt/calendar/feeds(/\d+(/(file|refresh))?)?\z} => (10 * 1024 * 1024) + (64 * 1024) }.freeze
    IN_MEMORY = 1024 * 1024 # larger bodies go to a temporary file
    # Template import (document 10 MiB + images 40 MiB + overhead): too large to hold in memory, so the declared length is
    # required and checked (Puma sets it, also for chunked bodies) and the body is left where it is.
    UPLOADS = { %r{\A/obt/protocol_imports(/preview)?\z} => 51 * 1024 * 1024 }.freeze

    def initialize(app) = @app = app

    def call(env)
      # matched on the path as the router normalizes it (repeated / trailing slashes), so every form that routes to an action is limited
      path = ::ActionDispatch::Journey::Router::Utils.normalize_path(env['PATH_INFO'].to_s)
      upload = env['REQUEST_METHOD'] == 'POST' && UPLOADS.find { |re, _| path.match?(re) }&.last
      return upload_fits?(env, upload) ? @app.call(env) : too_large if upload

      limit = env['REQUEST_METHOD'] == 'POST' && LIMITS.find { |re, _| path.match?(re) }&.last
      return @app.call(env) unless limit
      return too_large if env['CONTENT_LENGTH'].to_i > limit

      input = env['rack.input']
      if input
        body = buffer(input, limit)
        return too_large unless body

        env['rack.input'] = body
        env['CONTENT_LENGTH'] = body.size.to_s
      end
      @app.call(env)
    ensure
      body.close! if body.respond_to?(:close!)
    end

    private

    # the body as a rewound IO, or nil when it is longer than the limit
    def buffer(input, limit)
      data = input.read([limit, IN_MEMORY].min + 1).to_s
      return (data.bytesize > limit ? nil : StringIO.new(data)) if data.bytesize <= IN_MEMORY

      file = Tempfile.new('obt-body', binmode: true)
      file.write(data)
      while file.size <= limit && (chunk = input.read(64 * 1024))
        file.write(chunk)
      end
      return file.tap(&:rewind) if file.size <= limit

      file.close!
      nil
    end

    def upload_fits?(env, limit)
      length = env['CONTENT_LENGTH'].to_s
      return false unless length.match?(/\A\d+\z/) && length.to_i <= limit

      input = env['rack.input']
      !input.respond_to?(:size) || input.size.to_i <= limit
    end

    def too_large = [413, { 'content-type' => 'text/plain', 'x-obt-limit' => '1' }, ['payload too large']]
  end
end
