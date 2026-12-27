# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Images pasted or dropped into the collaborative Notes editor become ordinary SciNote task images (core's TinyMceAsset, owned by the
  # task, in the task's team) referenced by token, the same records core creates for description images, so copy / export / restore keep
  # working. Lifecycle in core's `saved` column: false = stored, not yet in a committed note (resolvable; core's 1-day
  # `delete_unsaved_image` job removes it unless a commit claims it), true = claimed by a committed note (kept for good: version history).
  #
  # Upload (NoteImagesController#create): cheap checks -> one upload at a time per process -> full decode check (static PNG / JPEG / WebP,
  # bounded) BEFORE anything is created -> ONE transaction: task row lock + fresh permission check, team row lock + admission caps, blob,
  # asset, attachment and the Disk write; the token is returned only after COMMIT. Storage is ActiveStorage's Disk service (synchronous
  # writes); a process killed between the write and COMMIT leaves one unreferenced file (documented).
  module NoteImages
    MAX_BYTES = 10 * 1024 * 1024
    MAX_SIDE = 16_384
    MAX_PIXELS = 25_000_000
    TASK_PENDING = 20      # stored but not yet claimed, per task
    TEAM_PENDING = 200     # ... per team (core's own pending TinyMCE uploads count too)
    TYPES = { 'image/png' => %w(png pngload), 'image/jpeg' => %w(jpg jpegload), 'image/webp' => %w(webp webpload) }.freeze
    TOKEN = /\A[0-9a-zA-Z]{1,16}\z/
    SLOT = Mutex.new       # one decode + store per process at a time (non-blocking: a busy slot answers 429)

    class Refused < StandardError
      attr_reader :status

      def initialize(message, status = :unprocessable_entity)
        super(message)
        @status = status
      end
    end

    def self.team_bytes_limit = Integer(ENV.fetch('OBT_NOTE_IMAGES_TEAM_BYTES', 5 * 1024 * 1024 * 1024))

    # Ids of the task images an HTML fragment shows: parsed <img data-mce-token> (any quoting / entities), Base62-decoded (leading-zero
    # aliases included). Text that merely mentions a token never counts. The ONE extractor for claims, copies and the removed-images list.
    def self.referenced_ids(html)
      return [] if html.blank?

      Nokogiri::HTML::DocumentFragment.parse(html.to_s).css('img[data-mce-token]').filter_map do |img|
        t = img['data-mce-token'].to_s
        t.match?(TOKEN) ? OpenbenchTaskLayout.db_id(t) : nil
      end.uniq
    end

    # Inside the store / restore transaction (task row locked): every stored image the committed HTML references is kept for good.
    # One UPDATE (its row locks serialize it with the cleanup job). Missing tokens are not errors.
    def self.claim!(task, html)
      ids = referenced_ids(html)
      return 0 if ids.empty?

      ::TinyMceAsset.where(object_type: 'MyModule', object_id: task.id, id: ids, saved: false).update_all(saved: true, updated_at: Time.current)
    end

    # The content type by magic bytes only (filename and declared type ignored).
    def self.detect(io)
      io.rewind
      type = Marcel::MimeType.for(io)
      io.rewind
      type
    end

    # Full validation of a stored-to-be image, before anything is created. Returns [width, height]; raises Refused.
    def self.inspect!(path, type)
      raise Refused, 'Animated images are not supported' if (type == 'image/png' && animated_png?(path)) || (type == 'image/webp' && animated_webp?(path))
      raise Refused, 'The JPEG image has too many progressive scans' if type == 'image/jpeg' && jpeg_scans(path) > MAX_JPEG_SCANS

      image = ::Vips::Image.public_send(TYPES.fetch(type)[1], path, access: :sequential, fail_on: :error)
      w = image.width
      h = image.height
      if w > MAX_SIDE || h > MAX_SIDE || w * h > MAX_PIXELS
        raise Refused, "The image is too large (#{w} x #{h} pixels; at most #{MAX_SIDE} pixels per side and #{MAX_PIXELS / 1_000_000} megapixels)"
      end

      image.avg   # full decode (streaming for PNG / JPEG): truncated or corrupt data fails here
      [w, h]
    rescue ::Vips::Error
      raise Refused, 'The file is not a readable image'
    end

    MAX_PNG_META = 1024 * 1024   # compressed ancillary metadata (zTXt / iTXt / iCCP) of a PNG, ALL chunks together, INFLATED
    MAX_PNG_META_CHUNKS = 16      # ... and at most this many such chunks
    MAX_PNG_CHUNKS = 20_000       # all chunks of a PNG (encoders write a few thousand IDAT chunks at most for 10 MiB)
    MAX_JPEG_SCANS = 100          # SOS markers of a JPEG (a progressive JPEG has ~10; libvips / libjpeg-turbo here set no limit)

    # APNG: an acTL chunk (anywhere: also refused after IDAT). Every declared length is checked against the file before seeking.
    # Compressed metadata (zTXt / iTXt / iCCP, e.g. the colour profile of a macOS screenshot) is inflated HERE with a hard output budget
    # shared by all chunks, so libvips never inflates more than MAX_PNG_META of metadata (the pixel cap does not bound that).
    def self.animated_png?(path)
      File.open(path, 'rb') do |f|
        size = f.size
        meta = MAX_PNG_META
        compressed = 0
        chunks = 0
        raise Refused, 'The file is not a readable image' unless f.read(8) == "\x89PNG\r\n\x1a\n".b

        loop do
          head = f.read(8)
          raise Refused, 'The file is not a readable image' unless head&.bytesize == 8

          len, kind = head.unpack('Na4')
          raise Refused, 'The image has too many internal chunks' if (chunks += 1) > MAX_PNG_CHUNKS
          raise Refused, 'The file is not a readable image' if f.pos + len + 4 > size
          return true if kind == 'acTL'
          return false if kind == 'IEND'
          if %w(zTXt iTXt iCCP).include?(kind)
            compressed += 1   # a count bound too: empty streams cost an inflater each without using the byte budget
            raise Refused, 'The image carries too much embedded metadata' if compressed > MAX_PNG_META_CHUNKS

            meta -= inflated_size(kind, f.read(len), meta + 1)
            raise Refused, 'The image carries too much embedded metadata' if meta.negative?

            f.seek(4, IO::SEEK_CUR)
            next
          end

          f.seek(len + 4, IO::SEEK_CUR)
        end
      end
    end

    # Start-of-scan markers, counted with a marker-aware walk (segment payloads skipped by their length; after each scan header, the
    # entropy-coded data up to the next real marker - FF not followed by 00 or a restart marker), stopping at MAX_JPEG_SCANS + 1. Bounds the
    # decoder's progressive-scan work before libvips; stray bytes between segments are skipped to the next marker, as libjpeg does.
    def self.jpeg_scans(path)
      data = File.binread(path)
      pos = 2   # after SOI
      scans = 0
      while pos + 4 <= data.bytesize && scans <= MAX_JPEG_SCANS
        unless data.getbyte(pos) == 0xFF   # stray bytes: libjpeg resynchronizes at the next marker (a warning), so does the count
          m = data.match(/\xFF+[^\x00\xFF]/n, pos) or break
          pos = m.end(0) - 2
          next
        end

        marker = data.getbyte(pos + 1)
        if marker == 0xFF then pos += 1; next end          # fill byte
        if marker == 0x00 then pos += 2; next end          # FF 00 between segments is stray data, not a marker (resync below)
        break if marker == 0xD9                             # EOI
        if marker.between?(0xD0, 0xD7) || marker == 0x01 then pos += 2; next end   # RSTn / TEM: no length

        len = data.byteslice(pos + 2, 2).unpack1('n')
        pos += 2 + len
        next unless marker == 0xDA

        scans += 1
        # entropy data ends at the next real marker; fill bytes (FF FF ...) before it and restart markers inside it are skipped
        m = data.match(/\xFF+[^\x00\xFF\xD0-\xD7]/n, pos) or break
        pos = m.end(0) - 2
      end
      scans
    end

    # Inflated size of a compressed PNG text / profile chunk, counting at most `limit` bytes (stops as soon as it is exceeded).
    def self.inflated_size(kind, data, limit)
      key_end = data.index("\0") or return 0
      start = key_end + 2   # keyword NUL + compression method (zTXt, iCCP)
      if kind == 'iTXt'
        return 0 unless data.getbyte(key_end + 1) == 1          # not compressed
        lang_end = data.index("\0", key_end + 3) or return 0
        trans_end = data.index("\0", lang_end + 1) or return 0
        start = trans_end + 1
      end
      z = Zlib::Inflate.new
      out = 0
      rest = data.byteslice(start..).to_s
      (0...rest.bytesize).step(4096) do |o|
        z.inflate(rest.byteslice(o, 4096)) { |chunk| out += chunk.bytesize; return out if out > limit }
      end
      raise Refused, 'The file is not a readable image' unless z.finished?   # an incomplete compressed stream

      out
    rescue Zlib::Error
      raise Refused, 'The file is not a readable image'
    ensure
      z&.close
    end

    # Animated WebP: a VP8X container with the animation flag, or an ANIM / ANMF chunk (also a single-frame animation).
    def self.animated_webp?(path)
      File.open(path, 'rb') do |f|
        size = f.size
        head = f.read(12)
        raise Refused, 'The file is not a readable image' unless head&.bytesize == 12 && head[0, 4] == 'RIFF' && head[8, 4] == 'WEBP'

        while f.pos + 8 <= size
          kind, len = f.read(8).unpack('a4V')
          raise Refused, 'The file is not a readable image' if f.pos + len > size
          return true if %w(ANIM ANMF).include?(kind)
          if kind == 'VP8X'
            return true if len >= 1 && (f.read(1).ord & 0x02) != 0

            f.seek(-1, IO::SEEK_CUR) if len >= 1
          end
          f.seek(len + (len & 1), IO::SEEK_CUR)
        end
        false
      end
    end

    # Bytes of ALL task images (TinyMceAssets) of the team: pasted, legacy TinyMCE and copied alike (original blob sizes).
    def self.team_bytes(team_id)
      ::ActiveStorage::Blob.joins(:attachments)
                           .where(active_storage_attachments: { record_type: 'TinyMceAsset', name: 'image',
                                                                record_id: ::TinyMceAsset.where(team_id: team_id).select(:id) })
                           .sum(:byte_size)
    end

    # The authoritative part of an upload: ONE transaction; returns the new token. `allowed` is called with the locked task and must
    # return true (a FRESH user is used by the caller). The Disk write happens before COMMIT, so a committed row always has its bytes;
    # anything raised before COMMIT rolls back and the written key is deleted; an error AT commit deletes nothing (state unknown).
    def self.store!(task_id, file, type, width, height, allowed:)
      blob = nil
      written = false
      body_done = false
      asset = ::ActiveRecord::Base.transaction do
        # a short lock wait: an upload never queues behind a long transaction (and keeps the per-process slot) past the client's timeout
        ::ActiveRecord::Base.connection.execute("SET LOCAL lock_timeout = '5s'")
        task = ::MyModule.lock.find_by(id: task_id)
        raise Refused.new('Not found', :not_found) unless task
        team = ::Team.lock.find(task.team.id)
        # fresh-user permission check AFTER both locks, immediately before admission
        # (uncached: the request's query cache still holds the first check's permission queries)
        raise Refused.new('You can no longer edit these notes', :forbidden) unless ::ActiveRecord::Base.uncached { allowed.call(task) }
        if ::TinyMceAsset.where(object_type: 'MyModule', object_id: task.id, saved: false).count >= TASK_PENDING ||
           ::TinyMceAsset.where(team_id: team.id, saved: false).count >= TEAM_PENDING
          raise Refused.new('Too many images are waiting to be saved; try again in a few minutes', :too_many_requests)
        end
        if team_bytes(team.id) + file.size > team_bytes_limit
          raise Refused.new("This team's note images have reached the storage limit (#{(team_bytes_limit / 1024.0**3).round(1)} GB); ask an administrator",
                            :payload_too_large)
        end

        file.tempfile.rewind
        blob = ::ActiveStorage::Blob.build_after_unfurling(io: file.tempfile, filename: "pasted-image-#{Time.now.utc.strftime('%Y%m%d-%H%M%S')}.#{TYPES[type][0]}",
                                                         content_type: type, identify: false, metadata: { analyzed: true, width: width, height: height })
        blob.save!
        a = ::TinyMceAsset.create!(team_id: team.id, object: task, saved: false)
        a.image.attach(blob)
        raise 'attachment not saved' unless a.reload.image.attached? && a.image.blob.id == blob.id

        # only an id-guessing editor can already have committed this new id: claimed at once
        a.update_column(:saved, true) if referenced_ids(task.description).include?(a.id)
        file.tempfile.rewind
        written = true
        blob.upload_without_unfurling(file.tempfile)
        body_done = true
        a
      end
      Base62.encode(asset.id)
    rescue ::ActiveRecord::LockWaitTimeout
      raise Refused.new('The note is busy; try again in a moment', :service_unavailable)
    rescue StandardError
      if written && !body_done && blob
        begin
          blob.service.delete(blob.key)
        rescue StandardError => e
          Rails.logger.error("obt note image: could not delete #{blob.key}: #{e.class}")
        end
      end
      raise
    end

    # Task copies (task_copy.rb): clone only the CLAIMED source images the copy's description references, then point the copy's tokens
    # (canonical and alias spellings alike) at the clones. Returns core's update result (false = rejected).
    def self.clone_referenced(source, target, team)
      ids = referenced_ids(target.description)
      map = {}
      source.tiny_mce_assets.where(id: ids, saved: true).find_each do |img|
        next unless img.image.attached? && img.image.service.exist?(img.image.blob.key)

        clone = ::TinyMceAsset.create(estimated_size: img.estimated_size, object: target, team: team)
        img.duplicate_file(clone)
        target.tiny_mce_assets << clone
        map[img.id] = clone.id
      end
      return true if map.empty?

      parsed = Nokogiri::HTML(target.description)
      parsed.css('img[data-mce-token]').each do |el|
        t = el['data-mce-token'].to_s
        id = t.match?(TOKEN) ? OpenbenchTaskLayout.db_id(t) : nil
        el['data-mce-token'] = Base62.encode(map[id]) if id && map[id]
      end
      target.update(description: parsed.css('body').inner_html.to_s)
    end

    # The cleanup job (core's `delete_unsaved_image`, scheduled 1 day after every TinyMceAsset is created), under the row lock that
    # claim! also takes, so a claim and the cleanup never interleave.
    module LockedCleanup
      def delete_unsaved_image(id)
        transaction do
          asset = lock.find_by(id: id)
          asset.destroy if asset && !asset.saved
        end
      end
    end

    def self.install!
      ::TinyMceAsset.singleton_class.prepend(LockedCleanup) unless ::TinyMceAsset.singleton_class < LockedCleanup
    end

    # Claimed images of the task that the current note no longer shows, with the versions that still reference them (versions dialog).
    # Bounded: at most 100 images; the strict newest-first prefix of at most 500 versions / 20 MB of HTML is searched.
    MAX_LISTED = 100
    MAX_VERSIONS = 500
    MAX_HTML = 20 * 1024 * 1024

    # ONE read-only REPEATABLE READ snapshot: the description, the assets and the versions agree with each other.
    # Pages of MAX_LISTED images, newest first; `before` = the `next_before` cursor of the previous page.
    def self.removed_images(task_id, before: nil)
      ::ActiveRecord::Base.transaction(isolation: :repeatable_read) do
        task = ::MyModule.find_by(id: task_id)
        task ? scan_removed(task, before) : { images: [], next_before: nil, searched: 0, scan_truncated: false }
      end
    end

    def self.scan_removed(task, before)
      current = referenced_ids(task.description)
      scope = ::TinyMceAsset.where(object_type: 'MyModule', object_id: task.id, saved: true).where.not(id: current).joins(:image_attachment)
      scope = scope.where(tiny_mce_assets: { id: ...before }) if before
      assets = scope.order(id: :desc).limit(MAX_LISTED + 1).pluck(:id)
      next_before = assets.size > MAX_LISTED ? assets[MAX_LISTED - 1] : nil
      assets = assets.first(MAX_LISTED)
      return { images: [], next_before: nil, searched: 0, scan_truncated: false } if assets.empty?

      rows = NoteVersion.where(my_module_id: task.id).order(created_at: :desc, id: :desc).limit(MAX_VERSIONS + 1)
                        .pluck(:id, Arel.sql('COALESCE(octet_length(content), 0)'))
      covered = []
      budget = MAX_HTML
      rows.first(MAX_VERSIONS).each do |id, bytes|
        break if bytes > budget

        covered << id
        budget -= bytes
      end
      scan_truncated = covered.size < rows.size
      refs = Hash.new { |h, k| h[k] = [] }
      covered.each_slice(20) do |ids|
        NoteVersion.where(id: ids).pluck(:id, :content).each do |vid, html|
          (referenced_ids(html) & assets).each { |aid| refs[aid] << vid }
        end
      end
      order = covered.each_with_index.to_h
      { images: assets.map { |aid| { token: Base62.encode(aid), versions: refs[aid].sort_by { |v| order[v] } } },
        next_before: next_before, searched: covered.size, scan_truncated: scan_truncated }
    end
  end
end
