# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'tmpdir'

module OpenbenchTaskLayout
  module ProtocolImport
    # PDF: plain text only, through poppler (pdfinfo, pdftotext, pdfimages -list), each in its own process group with a
    # wall-clock limit and an output cap. Lines are kept as lines (numbers must be checkable against the source).
    class Pdf
      MAX_PAGES = 40
      TIMEOUT = 30
      MAX_OUTPUT = 4 * 1024 * 1024
      NUMBERED = /\A\s*(\d{1,3})[.)][ \t]+(\S.*)\z/
      WARNING = 'PDF text only: tables and headings are lost, columns may be mixed, superscripts can flatten (10^6 becomes 106) ' \
                'and micro or Greek letters may be garbled. Check every number against the PDF.'

      def self.parse(path, images, warnings)
        raise Refused, 'This is not a PDF file.' unless File.binread(path, 1024).to_s.include?('%PDF-')

        info = run('pdfinfo', '--', path)
        pages = info[/^Pages:\s+(\d+)/, 1].to_i
        raise Refused, "The PDF has #{pages} pages; at most #{MAX_PAGES} can be imported." if pages > MAX_PAGES

        text = run('pdftotext', '-enc', 'UTF-8', '--', path, '-')
        raise Refused, 'No text could be read from this PDF (a scan?).' unless text.match?(/[[:alnum:]]/)

        with_images = run('pdfimages', '-list', '--', path).lines.drop(2).filter_map { |line| line[/\A\s*(\d+)\s+\d+\s+(image|stencil)\s/, 1]&.to_i }.uniq
        warnings << WARNING
        new(images).nodes(text, with_images)
      end

      def self.run(*command)
        read, write = IO.pipe
        pid = Process.spawn({ 'PATH' => ENV.fetch('PATH', ''), 'LANG' => 'C.UTF-8' }, *command,
                            in: File::NULL, out: write, err: File::NULL, pgroup: true, unsetenv_others: true)
        write.close
        output = +''.b
        deadline = clock + TIMEOUT
        loop do
          left = deadline - clock
          raise Refused, 'Reading the PDF took too long.' unless left.positive? && read.wait_readable(left)

          chunk = read.read_nonblock(64 * 1024, exception: false)
          next if chunk == :wait_readable
          break if chunk.nil?

          output << chunk
          raise Refused, 'The PDF holds too much text to import.' if output.bytesize > MAX_OUTPUT
        end
        sleep 0.02 until (status = Process.wait2(pid, Process::WNOHANG)&.last) || clock > deadline
        raise Refused, 'Reading the PDF took too long.' unless status

        pid = nil
        raise Refused, 'This PDF could not be read (damaged or password-protected?).' unless status.success?

        output.force_encoding(Encoding::UTF_8).scrub
      rescue Errno::ENOENT
        raise Refused, 'PDF import is not available on this server (poppler is not installed).'
      ensure
        read&.close
        write&.close unless write&.closed?
        if pid
          begin
            Process.kill('KILL', -pid)
          rescue Errno::ESRCH
            nil
          end
          Process.wait(pid)
        end
      end

      def self.clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def initialize(images)
        @images = images
        @out = []
        @number = nil
        @lines = []
        @item = nil
      end

      def nodes(text, pages_with_images)
        text.split("\f", -1).each_with_index do |page, index|
          page.each_line do |line|
            line = line.gsub(/[\u0000-\u0008\u000B-\u001F]/, '').rstrip
            match = line.match(NUMBERED)
            # only the next number in sequence starts an item (a wrapped "...for\n5. " or a sub-list does not)
            if match && match[1].to_i == (@number ? @number + 1 : 1)
              flush
              @number = match[1].to_i
              @item = @number
              @lines << match[2].strip
            elsif line.strip.empty?
              flush
            else
              @lines << line.strip
            end
          end
          next unless pages_with_images.include?(index + 1)

          flush
          marker = @images.refused("page #{index + 1} of the PDF", 'PDF images are not extracted')
          @out << { t: :para, html: marker, plain: marker, images: [marker] }
        end
        flush
        @out
      end

      private

      def flush
        return if @lines.empty?

        node = { t: :para, html: @lines.map { |l| ProtocolImport.escape(l) }.join('<br>'), plain: @lines.first, images: [] }
        @out << (@item ? { t: :list, ordered: true, start: @item, items: [{ task: false, nodes: [node] }] } : node)
        @item = nil
        @lines = []
      end
    end
  end
end
