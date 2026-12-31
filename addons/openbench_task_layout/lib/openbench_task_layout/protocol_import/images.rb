# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module ProtocolImport
    # Image references of one document. A parser gets a random marker per occurrence (a document cannot forge one); what a
    # marker becomes is decided after parsing, when all references are known: a picture to store (the marker stays in the
    # HTML until Writer replaces it) or a visible placeholder. Attached files match by basename, exact and case-sensitive.
    # Nothing is ever fetched.
    class Images
      MAX_IMAGES = 30
      MAX_TOTAL = 40 * 1024 * 1024
      MAX_BYTES = NoteImages::MAX_BYTES
      DATA_URI = %r{\Adata:image/[a-z0-9.+-]+;base64,}i
      SCHEME = %r{\A([a-z][a-z0-9+.-]+:|//)}i

      Picture = Struct.new(:data, :type, :width, :height, :filename, :label)

      attr_reader :pictures, :warnings, :placeholders

      # uploads: [[basename, path]]
      def initialize(uploads)
        @uploads = uploads.group_by(&:first).transform_values { |list| list.map(&:last) }
        @prefix = "OBTIMG#{SecureRandom.hex(12)}"
        @marker = /#{@prefix}\d+Q/
        @refs = {}       # marker -> Hash
        @pictures = {}   # marker -> Picture (the ones that will be stored)
        @placeholders = []
        @results = {}    # marker -> [:image] | [:placeholder, text]
        @checked = {}    # source -> [type, width, height] or String (why not)
        @used = {}
        @total = 0
        @warnings = []
      end

      attr_reader :marker

      # a destination / src written in the document (Markdown, or a Word picture linked to a file)
      def ref(src, alt: nil, title: nil)
        src = src.to_s.strip
        return add(kind: :data, src: src, name: 'inline image', alt: alt, title: title) if src.match?(/\Adata:/i)

        path = self.class.normalise(src)
        add(kind: :name, path: path, name: File.basename(path), remote: src.match?(SCHEME), alt: alt, title: title)
      end

      # bytes carried by the document itself (word/media)
      def embedded(name, data, alt: nil, title: nil)
        add(kind: :bytes, data: data, name: name, alt: alt, title: title)
      end

      def refused(name, reason, alt: nil, title: nil)
        add(kind: :refused, name: name, reason: reason, alt: alt, title: title)
      end

      def self.normalise(src)
        path = src.to_s.tr('\\', '/').split(/[?#]/, 2).first.to_s
        decoded = path.b.gsub(/%(\h\h)/) { Regexp.last_match(1).hex.chr }.force_encoding(Encoding::UTF_8)
        path = decoded if decoded.valid_encoding? && !decoded.include?("\0")
        path.tr('\\', '/').sub(%r{\A(\./)+}, '').unicode_normalize(:nfc)
      end

      # HTML: markers of pictures stay, the others become escaped placeholder text
      def finalize_html(html)
        html.gsub(@marker) do |marker|
          kind, text = resolve(marker)
          kind == :image ? marker : ProtocolImport.escape(text)
        end
      end

      # table cells, checklist items, names: placeholder text only
      def finalize_plain(text, reason: 'images cannot be placed in table cells or checklists')
        text.gsub(@marker) do |marker|
          ref = @refs.fetch(marker)
          match(ref) if ref[:kind] == :name # the attached file counts as used
          placeholder(ref, ref[:kind] == :refused ? ref[:reason] : reason)
        end
      end

      def unused
        @uploads.keys - @used.keys
      end

      private

      def add(ref)
        marker = "#{@prefix}#{@refs.size}Q"
        @refs[marker] = ref
        raise Refused, 'The document has too many image references.' if @refs.size > 1_000

        marker
      end

      def resolve(marker)
        @results[marker] ||= begin
          ref = @refs.fetch(marker)
          picture = picture_for(ref)
          if picture.is_a?(Picture)
            @pictures[marker] = picture
            [:image]
          else
            [:placeholder, placeholder(ref, picture)]
          end
        end
      end

      def placeholder(ref, reason)
        parts = ["Image not included: #{ref[:name].to_s.empty? ? 'image' : ref[:name][0, 200]}"]
        %i(alt title).each { |key| parts << "#{key}: #{ref[key].to_s.squish[0, 500]}" unless ref[key].to_s.squish.empty? }
        parts << reason
        text = ProtocolImport.neutralise("[#{parts.join('; ')}]")
        @placeholders << text
        @warnings << text
        text
      end

      # -> Picture, or why not
      def picture_for(ref)
        data = case ref[:kind]
               when :refused then return ref[:reason]
               when :bytes then ref[:data]
               when :data then decode(ref[:src])
               else
                 found = match(ref)
                 return found unless found.is_a?(Array)

                 return 'the file is larger than 10 MB' if File.size(found[0]) > MAX_BYTES

                 File.binread(found[0])
               end
        return data.reason if data.is_a?(Skip)

        admit(ref, data)
      end

      Skip = Struct.new(:reason)

      def decode(src)
        head = src[DATA_URI]
        return Skip.new('only PNG, JPEG and WebP images are imported') unless head
        return Skip.new('the image is larger than 10 MB') if src.bytesize - head.bytesize > (MAX_BYTES * 4 / 3) + 8
        return Skip.new('too many images') if @pictures.size >= MAX_IMAGES || @total >= MAX_TOTAL

        src.byteslice(head.bytesize..).unpack1('m')
      end

      # -> [path] or why not
      def match(ref)
        name = ref[:name]
        return 'no file name' if name.empty? || name == '.'
        if ambiguous.include?(name)
          @used[name] = true if @uploads[name]
          return 'the document uses this file name in different folders'
        end

        paths = @uploads[name]
        unless paths
          near = @uploads.keys.find { |key| key.casecmp?(name) }
          return "the attached file \"#{near}\" differs in upper / lower case" if near
          return 'web images are never downloaded; attach a file with this name' if ref[:remote]

          return 'no attached file has this name'
        end
        @used[name] = true
        return 'two attached files have this name' if paths.size > 1

        @warnings << "The web image \"#{name}\" was not downloaded; the attached file with that name is used." if ref[:remote]
        paths
      end

      def ambiguous
        @ambiguous ||= @refs.values.select { |r| r[:kind] == :name }.group_by { |r| r[:name] }
                            .select { |_, list| list.map { |r| r[:path] }.uniq.size > 1 }.keys
      end

      def admit(ref, data)
        return 'the image is larger than 10 MB' if data.bytesize > MAX_BYTES
        return "more than #{MAX_IMAGES} images" if @pictures.size >= MAX_IMAGES
        return 'the images together are larger than 40 MB' if @total + data.bytesize > MAX_TOTAL

        checked = (@checked[Digest::SHA256.digest(data)] ||= check(data))
        return checked if checked.is_a?(String)

        type, width, height = checked
        @total += data.bytesize
        base = File.basename(ref[:name].to_s, '.*').gsub(/[^A-Za-z0-9_-]/, '_')[0, 60]
        Picture.new(data, type, width, height, "#{base.empty? ? 'image' : base}.#{NoteImages::TYPES[type][0]}", ref[:name])
      end

      def check(data)
        Tempfile.create('obt-import-image', binmode: true) do |file|
          file.write(data)
          file.flush
          type = NoteImages.detect(file)
          next 'only PNG, JPEG and WebP images are imported' unless NoteImages::TYPES.key?(type)

          [type, *NoteImages.inspect!(file.path, type)]
        end
      rescue NoteImages::Refused => e
        e.message
      end
    end
  end
end
