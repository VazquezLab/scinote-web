# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'securerandom'
require_relative 'note_images'
require_relative 'bug_report_github'

module OpenbenchTaskLayout
  # In-app bug reports: one folder per report on the lab server (report.md, status.json, screenshots, one recording), files only (no
  # database). The ONLY text that leaves the server is issue_text(), and only when the reporter chose to post it (bug_report_github.rb).
  module BugReports
    MAX_SHOTS = 10
    MAX_FILE = 10 * 1024 * 1024
    MAX_REPORT = 30 * 1024 * 1024
    MAX_FOLDER = 500 * 1024 * 1024
    MAX_TITLE = 150
    MAX_TEXT = 4000
    MAX_META = 500
    ID = /\ABUG-\d{8}-\d{6}-[0-9a-f]{6}\z/
    SHOT_TYPES = { 'image/png' => 'png', 'image/jpeg' => 'jpg', 'image/webp' => 'webp' }.freeze
    DEV_DIR = '/home/scinote/scinote-bugs'
    STALE_TMP = 3600

    class Refused < StandardError
      attr_reader :status

      def initialize(message, status = :unprocessable_entity)
        super(message)
        @status = status
      end
    end

    class << self
      def install!
        nav = OpenbenchTaskLayout::BugReports::GearMenu
        ::NavigationsController.prepend(nav) unless ::NavigationsController < nav
        # The recording preview is a blob: URL and core sets no media-src (default-src blocks it). App-wide on purpose: Turbolinks
        # keeps the first page's CSP for later pages.
        Rails.application.config.content_security_policy&.media_src(:self, :https, :blob)
      end

      # The folder is never created here: a missing one means "not configured" (creating it inside the container would lose reports).
      def dir
        path = ENV['OBT_BUG_REPORT_DIR'].presence || (Rails.env.development? ? DEV_DIR : nil)
        path if path && File.directory?(path) && File.writable?(path)
      end

      def dir!
        dir || raise(Refused.new('Bug reports are not set up on this server (no report folder)', :service_unavailable))
      end

      def new_id(now = Time.now.utc) = "BUG-#{now.strftime('%Y%m%d-%H%M%S')}-#{SecureRandom.hex(3)}"

      # ---- text ----------------------------------------------------------------------------------------------------------------------
      # Checked and normalized form fields; the SAME result for the preview (JSON, "\n") and the submit (multipart, "\r\n").
      def fields(title, expected, saw)
        title = one_line(title, MAX_TITLE + 1)
        expected = block(expected)
        saw = block(saw)
        raise Refused, 'Give the report a title' if title.empty?
        raise Refused, "The title is too long (at most #{MAX_TITLE} characters)" if title.length > MAX_TITLE
        raise Refused, 'Describe what you saw' if saw.empty?
        raise Refused, "Each description is limited to #{MAX_TEXT} characters" if expected.length > MAX_TEXT || saw.length > MAX_TEXT

        { title: title, expected: expected, saw: saw }
      end

      def one_line(value, max = MAX_META)
        string(value).gsub(/[\p{Cc}\p{Cf}\u2028\u2029\s]+/, ' ').strip[0, max].to_s
      end

      # THE issue text (preview and posting): bug ID, title, expected, observed. Nothing else, ever.
      def issue_text(id, fields)
        title = "[#{id}] #{fields[:title].gsub('@', "@\u200B")}"
        body = "Bug ID: #{id}\n\n## Expected\n\n#{fence(fields[:expected])}\n\n## What happened\n\n#{fence(fields[:saw])}\n"
        { title: title, body: body }
      end

      # A code fence longer than any backtick run inside, so the text can neither close it nor be rendered (mentions, links, HTML).
      def fence(text)
        ticks = '`' * [3, text.scan(/`+/).map(&:length).max.to_i + 1].max
        "#{ticks}text\n#{text.empty? ? '(not given)' : text}\n#{ticks}"
      end

      # ---- saving --------------------------------------------------------------------------------------------------------------------
      # Saves the report and returns its status. The same ID again from the same user returns the stored status (double click, lost
      # response). Returns [status, created].
      def save(id:, reporter:, fields:, post:, shots:, recording:, meta:)
        root = dir!
        raise Refused, 'Bad bug ID' unless id.to_s.match?(ID)

        existing = existing_report(root, id, reporter)
        return [existing, false] if existing

        files = media(shots, recording)
        with_folder_lock(root) do
          existing = existing_report(root, id, reporter)
          next [existing, false] if existing

          remove_stale_tmp(root)
          incoming = files.sum { |f| f[:size] } + 32 * 1024
          raise Refused.new('The bug report folder on the server is full; tell the lab manager', :insufficient_storage) if folder_size(root) + incoming > MAX_FOLDER

          status = new_status(id, reporter, fields, post, files, meta)
          publish(root, id, status, files)
          [status, true]
        end
      end

      def report_dir(id)
        raise Refused.new('Not found', :not_found) unless id.to_s.match?(ID)

        path = File.join(dir!, id)
        raise Refused.new('Not found', :not_found) unless File.directory?(path) && !File.symlink?(path)

        path
      end

      def read_status(path)
        data = JSON.parse(File.read(File.join(path, 'status.json'), encoding: 'UTF-8'))
        data.is_a?(Hash) ? data : nil
      rescue SystemCallError, JSON::ParserError
        nil
      end

      def write_status(path, status)
        write_atomic(File.join(path, 'status.json'), JSON.pretty_generate(status))
        write_atomic(File.join(path, 'report.md'), report_md(status))
      end

      # The reporter's own reports that were meant for GitHub and have not arrived.
      def unsent(reporter)
        root = dir!
        Dir.children(root).grep(ID).sort.reverse.filter_map do |id|
          status = read_status(File.join(root, id))
          status if status && status['reporter_id'] == reporter.id && %w(pending failed).include?(status['state'])
        end.first(20)
      end

      def report_md(s)
        md = +"# #{s['id']}: #{s['report_title']}\n\n"
        md << "- Reported: #{s['reported_at']} by #{s['reporter_name']}\n"
        md << "- GitHub: #{github_line(s)}\n\n"
        md << "## Expected\n\n#{fence(s['expected'])}\n\n## What happened\n\n#{fence(s['saw'])}\n\n## Diagnostics\n\n"
        { 'Page' => 'page_path', 'SciNote version' => 'version', 'Release commit' => 'release', 'Browser' => 'user_agent',
          'Viewport' => 'viewport', 'Shared surface' => 'surface' }.each do |label, key|
          md << "- #{label}: `#{s[key].to_s.delete('`')}`\n" if s[key].present?
        end
        md << "\n## Media\n\n"
        md << "none\n" if s['media'].empty?
        s['media'].each_with_index do |name, i|
          md << (name.start_with?('recording') ? "[recording](#{name})\n\n" : "![screenshot #{i + 1}](#{name})\n\n")
        end
        md
      end

      private

      def string(value) = value.is_a?(String) ? value.dup.force_encoding('UTF-8').scrub('?') : ''

      def block(value)
        string(value).gsub(/\r\n?|\u2028|\u2029/, "\n").gsub(/[^\P{Cc}\n\t]|[\u202A-\u202E\u2066-\u2069]/, '').strip
      end

      def github_line(s)
        case s['state']
        when 'sent' then s['issue_url'].to_s
        when 'failed' then "failed: #{s['error']}"
        when 'pending' then 'pending'
        else 'not posted (saved on lab server only)'
        end
      end

      def existing_report(root, id, reporter)
        path = File.join(root, id)
        return unless File.exist?(path) || File.symlink?(path)

        status = read_status(path)
        raise Refused.new('This bug ID is already in use', :conflict) unless status && status['reporter_id'] == reporter.id

        status
      end

      # Every part checked before anything is written. Types by header only; client file names are never used.
      def media(shots, recording)
        shots = Array(shots)
        raise Refused, "At most #{MAX_SHOTS} screenshots" if shots.size > MAX_SHOTS

        files = shots.each_with_index.map do |file, i|
          check_part!(file)
          type = SHOT_TYPES[NoteImages.detect(file.tempfile)]
          raise Refused, 'Screenshots must be PNG, JPEG or WebP images' unless type

          { name: format('screenshot-%02d.%s', i + 1, type), path: file.tempfile.path, size: file.size }
        end
        if recording.present?
          check_part!(recording)
          type = video_type(recording.tempfile)
          raise Refused, 'The recording must be a WebM or MP4 video' unless type

          files << { name: "recording.#{type}", path: recording.tempfile.path, size: recording.size }
        end
        raise Refused.new("The report is too large (at most #{MAX_REPORT / 1024 / 1024} MB)", :content_too_large) if files.sum { |f| f[:size] } > MAX_REPORT

        files
      end

      def check_part!(file)
        raise Refused, 'A file was not received' unless file.is_a?(ActionDispatch::Http::UploadedFile)
        raise Refused, 'A file is empty' if file.size.zero?
        raise Refused.new("A file is too large (at most #{MAX_FILE / 1024 / 1024} MB each)", :content_too_large) if file.size > MAX_FILE
      end

      # 'webm' (EBML header whose DocType is webm), 'mp4' (ISO base media "ftyp" box first) or nil.
      def video_type(io)
        io.rewind
        head = io.read(4096).to_s.b
        io.rewind
        return 'mp4' if head.byteslice(4, 4) == 'ftyp'

        'webm' if head.start_with?("\x1A\x45\xDF\xA3".b) && ebml_doctype(head) == 'webm'
      end

      def ebml_doctype(head)
        size, pos = vint(head, 4)
        return unless size

        finish = [pos + size, head.bytesize].min
        while pos < finish
          width = vint_width(head.getbyte(pos))
          return unless width

          element = head.byteslice(pos, width)
          length, pos = vint(head, pos + width)
          return unless length && pos + length <= finish
          return head.byteslice(pos, length).delete("\0") if element == "\x42\x82".b

          pos += length
        end
        nil
      end

      def vint_width(byte) = byte&.positive? ? 9 - byte.bit_length : nil

      def vint(data, pos)
        width = vint_width(data.getbyte(pos))
        return unless width && pos + width <= data.bytesize

        value = data.getbyte(pos) & (0xFF >> width)
        (1...width).each { |i| value = (value << 8) | data.getbyte(pos + i) }
        [value, pos + width]
      end

      def new_status(id, reporter, fields, post, files, meta)
        issue = issue_text(id, fields)
        {
          'id' => id, 'reporter_id' => reporter.id, 'reporter_name' => one_line(reporter.full_name),
          'state' => post && BugReportGithub.enabled? ? 'pending' : 'local_only',
          'title' => issue[:title], 'body' => issue[:body], 'report_title' => fields[:title], 'expected' => fields[:expected],
          'saw' => fields[:saw], 'issue_number' => nil, 'issue_url' => nil, 'error' => nil,
          'reported_at' => Time.current.in_time_zone(Minus80.zone).strftime('%F %T %Z'),
          'page_path' => one_line(meta[:page_path]), 'viewport' => one_line(meta[:viewport], 40),
          'surface' => one_line(meta[:surface], 40), 'user_agent' => one_line(meta[:user_agent]),
          'version' => version, 'release' => release_commit, 'media' => files.map { |f| f[:name] }
        }
      end

      def version
        File.read(Rails.root.join('VERSION')).strip
      rescue SystemCallError
        nil
      end

      def release_commit
        File.foreach(Rails.root.join('RELEASE')).grep(/\ACOMMIT=/).first&.delete_prefix('COMMIT=')&.strip
      rescue SystemCallError
        nil
      end

      # Built aside and renamed into place: a report folder is complete or absent.
      def publish(root, id, status, files)
        tmp = File.join(root, ".tmp-#{id}-#{SecureRandom.hex(4)}")
        Dir.mkdir(tmp, 0o700)
        File.chmod(0o700, tmp)
        files.each do |f|
          target = File.join(tmp, f[:name])
          File.open(target, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |out|
            out.chmod(0o600)
            File.open(f[:path], 'rb') { |input| IO.copy_stream(input, out) }
          end
        end
        write_status(tmp, status)
        File.rename(tmp, File.join(root, id))
      ensure
        FileUtils.rm_rf(tmp) if tmp && File.exist?(tmp)
      end

      def write_atomic(path, content)
        tmp = "#{path}.#{SecureRandom.hex(4)}.part"
        File.open(tmp, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |out|
          out.chmod(0o600)
          out.write(content)
        end
        File.rename(tmp, path)
      ensure
        FileUtils.rm_f(tmp) if tmp && File.exist?(tmp)
      end

      # One submit at a time: the size cap and the same-ID check hold when two requests arrive together.
      def with_folder_lock(root)
        File.open(File.join(root, '.lock'), File::RDWR | File::CREAT, 0o600) do |lock|
          lock.flock(File::LOCK_EX)
          yield
        end
      end

      def remove_stale_tmp(root)
        Dir.glob(File.join(root, '.tmp-*')).each do |path|
          FileUtils.rm_rf(path) if File.mtime(path) < Time.now - STALE_TMP
        rescue Errno::ENOENT
          next
        end
      end

      def folder_size(root)
        Dir.glob('**/*', File::FNM_DOTMATCH, base: root).sum do |name|
          stat = File.lstat(File.join(root, name))
          stat.file? ? stat.size : 0
        rescue Errno::ENOENT
          0
        end
      end
    end

    # The gear (Settings) menu item. Core collects private methods named settings_menu_links_*_extension.
    module GearMenu
      private

      def settings_menu_links_obtbug_extension(links)
        links + [{ name: I18n.t('obt_bug.menu'), url: '#obt-bug' }]
      end
    end
  end
end
