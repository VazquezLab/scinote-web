# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'ipaddr'
require 'net/http'
require 'tempfile'
require 'timeout'

module OpenbenchTaskLayout
  module ProtocolsIo
    # Images of an imported protocol are COPIED into SciNote (owner decision D7), at `create`:
    # - Only srcs on files.protocols.io / content.protocols.io (ProtocolsIo.image_src?) that the conversion itself produced: `new`
    #   puts a signed, expiring list of its image URLs (bound to team and user) in the form (obt_pio_images); others -> marker.
    # - Download with a plain client (no token, no cookies, no proxy, TLS verified), redirects never followed, the host resolved
    #   once and every address required public (the connection is pinned to it), body capped while streaming. ONE deadline for
    #   the whole phase; every image's resolve + download + decode + store runs under the time left.
    # - Validated like a pasted note image (NoteImages: magic bytes PNG/JPEG/WebP, no animation, decode, size/pixel caps).
    # - Stored as an unattached blob (one per URL); inside core's import transaction the TinyMceAsset.update_images hook (Bind)
    #   creates one TinyMceAsset per occurrence ON the new StepText / Protocol (team quota under the team row lock, as NoteImages),
    #   attaches the blob and writes the data-mce-token, and does NOT call core's raw-text claim scan. Blobs left unattached
    #   (rollback, refused, quota) are purged after the request.
    # - Any failure -> a visible marker with a link to the original file; the import goes on. Logged by error class only.
    module Images
      ATTR = 'data-obt-pio-image'
      MAX_URLS = 30
      MAX_OCCURRENCES = 60
      MAX_TOTAL = 60 * 1024 * 1024
      BUDGET = 40.0 # seconds for the whole image phase
      PAUSE = 1.0   # between image requests (protocols.io's servers; the owner's rate rule)
      OPEN_TIMEOUT = 5
      READ_TIMEOUT = 10
      PURPOSE = 'obt_pio_images'
      BUSY = 'Another protocols.io import is copying images; try again in a minute'
      PHASE = Mutex.new
      BLOCKED = %w(0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24 192.0.2.0/24
                   192.88.99.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/4 240.0.0.0/4
                   ::/128 ::1/128 ::ffff:0:0/96 64:ff9b::/96 64:ff9b:1::/48 100::/64 2001::/23 2001:db8::/32 2002::/16
                   3fff::/20 5f00::/16 fc00::/7 fe80::/10 fec0::/10 ff00::/8).map { |n| IPAddr.new(n) }.freeze
      GLOBAL_UNICAST = IPAddr.new('2000::/3') # IPv6 outside it is not public

      class Refused < StandardError; end

      class Expired < StandardError; end

      # Runs the block unless another image phase runs in this process (true), else false at once.
      def self.phase
        return false unless PHASE.try_lock

        begin
          yield
          true
        ensure
          PHASE.unlock
        end
      end

      def self.with_staging(staging)
        previous = Thread.current[:obt_pio_staging]
        Thread.current[:obt_pio_staging] = staging
        yield
      ensure
        Thread.current[:obt_pio_staging] = previous
      end

      def self.verifier
        Rails.application.message_verifier(PURPOSE)
      end

      # file-host image URLs of an HTML fragment
      def self.urls_in(html)
        Nokogiri::HTML5.fragment(html.to_s).css('img').filter_map { |img| img['src'].to_s.strip if ProtocolsIo.image_src?(img['src']) }
      rescue ::ArgumentError
        []
      end

      # The import form's signed list of the conversion's image URLs (Deface partial on core's import form).
      def self.form_token(protocol, steps_json, team, user)
        steps = begin
          JSON.parse(steps_json.to_s)
        rescue JSON::ParserError
          []
        end
        urls = urls_in(protocol.description) + Array(steps).flat_map { |s| s.is_a?(Hash) ? urls_in(s['description']) : [] }
        verifier.generate(JSON.generate('t' => team.id, 'u' => user.id, 'urls' => urls.uniq), expires_in: 2.hours, purpose: :import)
      end

      def self.allowed_urls(token, team_id:, user_id:)
        data = JSON.parse(verifier.verified(token.to_s, purpose: :import).to_s)
        return Set.new unless data.is_a?(Hash) && data['t'] == team_id && data['u'] == user_id && data['urls'].is_a?(Array)

        data['urls'].grep(String).to_set
      rescue StandardError
        Set.new
      end

      def self.public_ip?(address)
        ip = IPAddr.new(address)
        return false if ip.ipv6? && !GLOBAL_UNICAST.include?(ip)

        BLOCKED.none? { |net| net.family == ip.family && net.include?(ip) }
      rescue IPAddr::Error
        false
      end

      # The address to connect to: every address the host resolves to must be public (stubbed in specs).
      def self.resolve(host)
        addresses = Addrinfo.getaddrinfo(host, 443, nil, :STREAM).map(&:ip_address).uniq
        raise Refused, 'no address' if addresses.empty?
        raise Refused, 'non-public address' unless addresses.all? { |a| public_ip?(a) }

        addresses.first
      end

      def self.marker(img, src, note: nil)
        name = ProtocolsIo.text_safe(img['alt'].to_s.squish.presence || File.basename(URI.parse(src).path.to_s).presence || 'image')
        link = ProtocolsIo.safe_href(src)
        html = Draft.marker("Image not imported#{note}: #{name}")
        html += %( (<a href="#{Draft.h(link)}">original on protocols.io</a>)) if link && ProtocolsIo.image_src?(link)
        html
      rescue URI::Error
        Draft.marker('Image not imported')
      end

      class Staging
        attr_reader :description

        def initialize(team:)
          @team = team
          @blobs = {}   # key -> blob
          @created = [] # every blob this request built (registered before its upload starts)
          @total = 0
          @available = nil
        end

        # Downloads and validates the images of the rebuilt steps and description (in place: imgs get ATTR or become markers).
        def stage!(steps, description, allowed)
          @deadline = ProtocolsIo.clock + BUDGET
          docs = steps.map { |s| [s, Nokogiri::HTML5.fragment(s['description'])] }
          desc = Nokogiri::HTML5.fragment(description)
          results = {}
          occurrences = 0
          @attempts = 0
          (docs.map(&:last) + [desc]).each do |frag|
            frag.css('img').each do |img|
              src = img['src'].to_s.strip
              occurrences += 1
              # nothing new is downloaded once the occurrence cap is reached
              results[src] = fetch(src, allowed) unless results.key?(src) || occurrences > MAX_OCCURRENCES
              key = results[src]
              if key && occurrences <= MAX_OCCURRENCES
                img[ATTR] = key
              else
                img.replace(Nokogiri::HTML5.fragment(Images.marker(img, src)))
              end
            end
          end
          docs.each { |s, frag| s['description'] = frag.to_html }
          @description = desc.to_html
        end

        # Inside core's import transaction (TinyMceAsset.update_images hook): one asset per staged image on `object`.
        def bind!(object)
          field = ::Extends::RICH_TEXT_FIELD_MAPPINGS[object.class.name]
          html = field && object.read_attribute(field).to_s
          return unless html&.include?(ATTR)

          frag = Nokogiri::HTML5.fragment(html)
          tokens = []
          frag.css("img[#{ATTR}]").each do |img|
            blob = @blobs[img[ATTR]]
            if blob.nil? || available < blob.byte_size
              img.replace(Nokogiri::HTML5.fragment(Images.marker(img, img['src'].to_s, note: (' (team image storage is full)' if blob))))
              next
            end
            asset = ::TinyMceAsset.create!(team_id: @team.id, object: object, saved: true)
            asset.image.attach(blob)
            @available -= blob.byte_size
            img.remove_attribute(ATTR)
            img['src'] = ''
            img['class'] = 'img-responsive'
            img['data-mce-token'] = Base62.encode(asset.id)
            tokens << asset.id
          end
          html = frag.to_html
          raise 'protocols.io text too long after images' if html.size > ::Constants::RICH_TEXT_MAX_LENGTH
          raise 'protocols.io image text not written' unless object.update_column(field, html)
          tokens.each do |id|
            asset = object.tiny_mce_assets.find_by(id: id)
            raise 'protocols.io image not bound' unless asset&.image&.attached?
          end
        end

        # unattached staged blobs (rollback, refused, over quota) are removed with their files
        def cleanup!
          @created.each do |blob|
            fresh = blob.id && ::ActiveStorage::Blob.find_by(id: blob.id)
            if fresh
              fresh.purge if fresh.attachments.none?
            else
              blob.service.delete(blob.key) # never saved (interrupted): only its file may exist
            end
          rescue StandardError => e
            Rails.logger.error("openbench_task_layout: protocols.io image cleanup failed: #{e.class}")
          end
        end

        private

        # the team's remaining image bytes, read once per import under the team row lock (inside core's transaction)
        def available
          @available ||= begin
            ::Team.lock.find(@team.id)
            NoteImages.team_bytes_limit - NoteImages.team_bytes(@team.id)
          end
        end

        def remaining
          @deadline - ProtocolsIo.clock
        end

        # -> blob key or nil (marker). Only srcs of this conversion count against MAX_URLS.
        def fetch(src, allowed)
          return nil unless ProtocolsIo.image_src?(src) && allowed.include?(src) && @attempts < MAX_URLS
          return nil if remaining <= 0 || @total >= MAX_TOTAL

          sleep([PAUSE, remaining].min) if @attempts.positive? && PAUSE.positive?
          @attempts += 1
          left = remaining
          return nil if left <= 0

          Timeout.timeout(left, Expired) do
            blob = store(src, left)
            key = SecureRandom.hex(16)
            @blobs[key] = blob
            key
          end
        rescue StandardError => e # Expired, Refused, NoteImages::Refused, network, storage
          Rails.logger.info("openbench_task_layout: protocols.io image not imported: #{e.class}")
          nil
        end

        def store(src, left)
          uri = URI.parse(src)
          file = Tempfile.new('obt-pio-image', binmode: true)
          download(uri, file, left)
          type = NoteImages.detect(file)
          raise Refused, 'type' unless NoteImages::TYPES.key?(type)

          width, height = NoteImages.inspect!(file.path, type)
          base = File.basename(uri.path).sub(/\.[A-Za-z0-9]{1,5}\z/, '').gsub(/[^A-Za-z0-9_-]/, '_')[0, 60].presence || 'image'
          file.rewind
          blob = ::ActiveStorage::Blob.build_after_unfurling(io: file, filename: "protocols-io-#{base}.#{NoteImages::TYPES[type][0]}",
                                                             content_type: type, identify: false,
                                                             metadata: { analyzed: true, width: width, height: height })
          file.rewind
          @created << blob # known before the first byte is written: cleanup! removes it whatever happens next
          blob.upload_without_unfurling(file)
          blob.save!
          blob
        ensure
          file&.close!
        end

        def download(uri, file, left)
          address = Images.resolve(uri.host)
          http = Net::HTTP.new(uri.host, 443, nil) # nil: no proxy from the environment
          http.use_ssl = true
          http.verify_mode = OpenSSL::SSL::VERIFY_PEER
          http.ipaddr = address # pinned; SNI and certificate check still use the host name
          http.open_timeout = http.ssl_timeout = [OPEN_TIMEOUT, left].min
          http.read_timeout = http.write_timeout = [READ_TIMEOUT, left].min
          http.max_retries = 0 # one GET per image, never a silent second one
          size = 0
          http.start do |conn|
            request = Net::HTTP::Get.new(uri.request_uri)
            request['Accept'] = 'image/png, image/jpeg, image/webp'
            request['User-Agent'] = 'SciNote protocols.io import'
            conn.request(request) do |response|
              raise Refused, "HTTP #{response.code.to_i}" unless response.code == '200' # 3xx too: never followed

              response.read_body do |chunk|
                size += chunk.bytesize
                @total += chunk.bytesize # counted as it arrives, also for refused or interrupted transfers
                raise Refused, 'too large' if size > NoteImages::MAX_BYTES || @total > MAX_TOTAL
                raise Expired if remaining <= 0

                file.write(chunk)
              end
            end
          end
          file.flush
        end
      end

      # Prepended on TinyMceAsset's singleton: during a protocols.io import (staging set by ControllerHook#create) binds the
      # staged images instead of core's claim scan; otherwise core's method unchanged.
      module Bind
        def update_images(object, images, current_user)
          staging = Thread.current[:obt_pio_staging]
          return super unless staging

          staging.bind!(object)
        end
      end
    end
  end
end
