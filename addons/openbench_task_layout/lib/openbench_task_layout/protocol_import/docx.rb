# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'zip'

module OpenbenchTaskLayout
  module ProtocolImport
    # A small .docx reader: paragraphs, headings, lists, basic run formatting, http links, tables, pictures. What it cannot
    # read is marked "[... not imported]" where it stood. XML is parsed with NONET only (never NOENT) and a DOCTYPE is
    # refused; every archive entry is read through a byte cap (declared sizes are not trusted); nothing is written to disk.
    class Docx
      NS = {
        'w' => 'http://schemas.openxmlformats.org/wordprocessingml/2006/main',
        'r' => 'http://schemas.openxmlformats.org/officeDocument/2006/relationships',
        'a' => 'http://schemas.openxmlformats.org/drawingml/2006/main',
        'wp' => 'http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing',
        'v' => 'urn:schemas-microsoft-com:vml'
      }.freeze
      R = NS['r']
      LIMITS = SheetPreview::ZIP_LIMITS
      MAX_XML = 20 * 1024 * 1024
      MAX_BLOCK_ELEMENTS = 20_000 # paragraphs and tables, cell paragraphs included
      MAX_TEXT_NODES = 200_000
      TAGS = { sup: 'sup', sub: 'sub', s: 's', u: 'u', i: 'em', b: 'strong' }.freeze

      def self.parse(path, images, warnings)
        Zip::File.open(path) { |zip| new(zip, images, warnings).parse }
      rescue Zip::Error, Zlib::Error
        raise Refused, 'This is not a readable Word (.docx) document.'
      end

      def initialize(zip, images, warnings)
        @zip = zip
        @images = images
        @warnings = warnings
        @read = 0
        @media = {}
        @counters = Hash.new(0)
        @blocks = 0
        @text_nodes = 0
        raise Refused, 'This Word document has too many parts.' if zip.size > LIMITS[:entries]
      end

      def parse
        document = xml('word/document.xml') or raise Refused, 'This is not a Word (.docx) document.'
        @rels = relationships
        @styles = styles
        @numbering = numbering
        body = document.at_xpath('/w:document/w:body', NS) or raise Refused, 'This Word document has no text.'
        nodes = []
        stack = [] # open lists: [level, list node]
        walk_blocks(body) { |element| element.name == 'tbl' ? (stack.clear; nodes << table(element)) : paragraph(element, nodes, stack) }
        nodes
      end

      private

      def read(name, cap)
        entry = @zip.find_entry(name)
        return unless entry&.file?

        data = +''.b
        entry.get_input_stream do |io|
          while (chunk = io.read(64 * 1024))
            data << chunk
            @read += chunk.bytesize
            raise Refused, 'This Word document is too large to import when unpacked.' if @read > LIMITS[:total]
            break if data.bytesize > cap
          end
        end
        data.bytesize > cap ? :too_big : data
      end

      def xml(name)
        data = read(name, MAX_XML)
        return unless data
        raise Refused, 'This Word document is too large to import.' if data == :too_big
        # Word writes UTF-8; anything else (NUL bytes: UTF-16) could hide a DOCTYPE from this test
        raise Refused, 'This Word document uses XML that is not accepted (DOCTYPE or unusual encoding).' if data.include?("\0") || data.match?(/<!DOCTYPE/in)

        document = Nokogiri::XML(data) { |config| config.strict.nonet }
        raise Refused, 'This Word document uses XML that is not accepted (DOCTYPE or unusual encoding).' if document.internal_subset

        document
      rescue Nokogiri::XML::SyntaxError
        raise Refused, 'This Word document is damaged.'
      end

      def relationships
        (xml('word/_rels/document.xml.rels')&.root&.element_children || []).to_h do |rel|
          [rel['Id'], { target: rel['Target'].to_s, external: rel['TargetMode'] == 'External' }]
        end
      end

      def val(node, path)
        node&.at_xpath(path, NS)&.attribute_with_ns('val', NS['w'])&.value
      end

      def attr(node, name) = node&.attribute_with_ns(name, NS['w'])&.value

      def styles
        list = xml('word/styles.xml')&.xpath('//w:style', NS) || []
        raw = list.to_h do |style|
          [attr(style, 'styleId'), { name: val(style, 'w:name').to_s, based: val(style, 'w:basedOn'),
                                     outline: val(style, 'w:pPr/w:outlineLvl'), num: val(style, 'w:pPr/w:numPr/w:numId'),
                                     ilvl: val(style, 'w:pPr/w:numPr/w:ilvl') }]
        end
        raw.to_h do |id, style|
          merged = style.dup
          parent = style[:based]
          10.times do
            break unless (p = raw[parent])

            %i(outline num ilvl).each { |k| merged[k] ||= p[k] }
            parent = p[:based]
          end
          [id, merged]
        end
      end

      # numId -> { level => true (numbered) / false (bullet) }
      def numbering
        document = xml('word/numbering.xml')
        return {} unless document

        formats = lambda do |node|
          node.xpath('w:lvl', NS).to_h { |lvl| [attr(lvl, 'ilvl').to_i, !%w(bullet none).include?(val(lvl, 'w:numFmt'))] }
        end
        abstract = document.xpath('//w:abstractNum', NS).to_h { |a| [attr(a, 'abstractNumId'), formats.call(a)] }
        document.xpath('//w:num', NS).to_h do |num|
          levels = (abstract[val(num, 'w:abstractNumId')] || {}).dup
          num.xpath('w:lvlOverride', NS).each { |o| levels.merge!(formats.call(o)) }
          [attr(num, 'numId'), levels]
        end
      end

      # paragraphs and tables in document order, through content controls and tracked insertions
      def walk_blocks(node, &block)
        node.element_children.each do |child|
          case child.name
          when 'p', 'tbl'
            raise Refused, 'This Word document is too large to import.' if (@blocks += 1) > MAX_BLOCK_ELEMENTS

            yield child
          when 'sdt' then child.xpath('w:sdtContent', NS).each { |c| walk_blocks(c, &block) }
          when 'customXml', 'ins', 'moveTo', 'smartTag' then walk_blocks(child, &block)
          when 'AlternateContent' then child.element_children.first(1).each { |c| walk_blocks(c, &block) }
          when 'altChunk' then @warnings << 'An embedded sub-document was not imported.'
          end
        end
      end

      def paragraph(element, nodes, stack)
        pr = element.at_xpath('w:pPr', NS)
        style = @styles[val(pr, 'w:pStyle')] || {}
        content = runs(element)
        level = heading_level(pr, style)
        return if content[:plain].strip.empty? && content[:images].empty?

        node = { t: :para, html: render(content[:parts]), plain: content[:plain].strip, images: content[:images] }
        if level
          stack.clear
          return nodes << node.merge(t: :heading, level: level)
        end

        num = val(pr, 'w:numPr/w:numId') || style[:num]
        levels = num && num != '0' && @numbering[num]
        unless levels
          stack.clear
          return nodes << node
        end

        ilvl = (val(pr, 'w:numPr/w:ilvl') || style[:ilvl]).to_i.clamp(0, 8)
        list_item(node, nodes, stack, num, ilvl, levels.fetch(ilvl, false))
      end

      def list_item(node, nodes, stack, num, ilvl, ordered)
        stack.pop while stack.any? && stack.last[0] > ilvl
        stack.pop if stack.any? && stack.last[0] == ilvl && stack.last[1][:ordered] != ordered
        @counters.delete_if { |(n, l), _| n == num && l > ilvl }
        count = (@counters[[num, ilvl]] += 1)
        if stack.empty? || stack.last[0] < ilvl
          list = { t: :list, ordered: ordered, start: ordered ? count : 1, items: [] }
          target = stack.empty? ? nodes : stack.last[1][:items].last[:nodes]
          target << list
          stack << [ilvl, list]
        end
        stack.last[1][:items] << { task: false, nodes: [node] }
      end

      def heading_level(pr, style)
        return 0 if style[:name].to_s.casecmp?('title')

        named = style[:name].to_s[/\Aheading ([1-9])\z/i, 1]
        return named.to_i if named

        outline = val(pr, 'w:outlineLvl') || style[:outline]
        outline.to_i + 1 if outline && outline.to_i.between?(0, 8)
      end

      # -> { parts: [[:text, format, href, text] | [:raw, html]], plain:, images: }
      def runs(paragraph)
        out = { parts: [], plain: +'', images: [] }
        walk_inline(paragraph, out, nil)
        out
      end

      def walk_inline(node, out, href)
        node.element_children.each do |child|
          case child.name
          when 'r' then run(child, out, href)
          when 'hyperlink'
            rel = @rels[child.attribute_with_ns('id', R)&.value]
            walk_inline(child, out, rel && rel[:external] ? rel[:target] : href)
          when 'ins', 'moveTo', 'smartTag', 'customXml', 'fldSimple', 'dir', 'bdo' then walk_inline(child, out, href)
          when 'sdt' then child.xpath('w:sdtContent', NS).each { |c| walk_inline(c, out, href) }
          when 'oMath', 'oMathPara' then missing(out, 'equation')
          when 'AlternateContent' then child.element_children.first(1).each { |c| walk_inline(c, out, href) }
          end # del, moveFrom, comment ranges, bookmarks and properties are skipped
        end
      end

      def on?(pr, name)
        element = pr&.at_xpath("w:#{name}", NS)
        element && !%w(0 false none off).include?(attr(element, 'val'))
      end

      def format_of(pr)
        format = []
        align = val(pr, 'w:vertAlign')
        format << :sup if align == 'superscript'
        format << :sub if align == 'subscript'
        format << :s if on?(pr, 'strike') || on?(pr, 'dstrike')
        format << :u if on?(pr, 'u')
        format << :i if on?(pr, 'i')
        format << :b if on?(pr, 'b')
        format
      end

      def run(element, out, href)
        pr = element.at_xpath('w:rPr', NS)
        format = format_of(pr)
        fonts = pr&.at_xpath('w:rFonts', NS)
        symbol_font = %w(ascii hAnsi).any? { |k| attr(fonts, k).to_s.match?(/\A(symbol|wingdings.*|webdings)\z/i) }
        element.element_children.each do |child|
          case child.name
          when 't'
            next missing(out, 'symbol') if symbol_font && !child.text.strip.empty? # "m" in the Symbol font is a micro sign

            text(out, format, href, child.text)
          when 'tab' then text(out, format, href, ' ')
          when 'br', 'cr' then raw(out, '<br>', "\n") unless attr(child, 'type') == 'page'
          when 'noBreakHyphen' then text(out, format, href, "\u2011")
          when 'sym' then missing(out, 'symbol')
          when 'footnoteReference', 'endnoteReference' then missing(out, 'footnote')
          when 'drawing' then drawing(child, out)
          when 'pict', 'object' then vml(child, out)
          when 'ruby' then missing(out, 'phonetic guide text')
          when 'AlternateContent' then child.element_children.first(1).each { |c| c.element_children.each { |g| g.name == 'drawing' ? drawing(g, out) : vml(g, out) } }
          end
        end
      end

      def text(out, format, href, string)
        raise Refused, 'This Word document is too large to import.' if (@text_nodes += 1) > MAX_TEXT_NODES

        last = out[:parts].last
        # 10 + superscript 6 must read 10^6 wherever formatting is lost (table cells, step names)
        caret = format.include?(:sup) && string.match?(/\A[-+\u2212]?\d+\z/) && !(last && last[0] == :text && last[1].include?(:sup))
        out[:plain] << '^' if caret
        out[:plain] << string
        if last && last[0] == :text && last[1] == format && last[2] == href
          last[3] << string
        else
          out[:parts] << [:text, format, href, +string]
        end
      end

      def raw(out, html, plain)
        raise Refused, 'This Word document is too large to import.' if (@text_nodes += 1) > MAX_TEXT_NODES

        out[:parts] << [:raw, html]
        out[:plain] << plain
      end

      def missing(out, what)
        article = what.match?(/\A[aeiou]/i) ? 'An' : 'A'
        warning = "#{article} #{what} was not imported; look for \"[#{what} not imported]\"."
        @warnings << warning unless @warnings.include?(warning)
        raw(out, "[#{what} not imported]", "[#{what} not imported]")
      end

      def render(parts)
        parts.map do |part|
          next part[1] if part[0] == :raw

          _, format, href, string = part
          html = format.reduce(ProtocolImport.escape(string)) { |inner, f| "<#{TAGS[f]}>#{inner}</#{TAGS[f]}>" }
          href ? ProtocolImport.link(href, html) : html
        end.join.strip
      end

      def image(out, marker)
        out[:parts] << [:raw, marker]
        out[:plain] << marker
        out[:images] << marker
      end

      def drawing(element, out)
        element.element_children.each do |frame|
          props = frame.at_xpath('wp:docPr', NS)
          alt = props&.[]('descr')
          title = props&.[]('title')
          data = frame.at_xpath('.//a:graphicData', NS)
          uri = data&.[]('uri').to_s
          next missing(out, 'chart') if uri.include?('chart')
          next missing(out, 'SmartArt graphic') if uri.include?('diagram')

          text_box = data&.at_xpath(".//*[local-name()='txbx']")
          missing(out, 'text box') if text_box
          blips = data ? data.xpath('.//a:blip', NS) : []
          missing(out, 'drawing') if blips.empty? && !text_box
          blips.each { |blip| image(out, picture(blip, alt, title)) }
        end
      end

      def vml(element, out)
        return missing(out, 'text box') if element.at_xpath(".//*[local-name()='txbxContent']")

        data = element.xpath('.//v:imagedata', NS)
        return missing(out, element.name == 'object' ? 'embedded object' : 'drawing') if data.empty?

        data.each do |node|
          rel = @rels[node.attribute_with_ns('id', R)&.value]
          cropped = %w(cropleft croptop cropright cropbottom).any? { |k| node[k].to_s.to_f != 0 }
          image(out, from_relationship(rel, cropped, node['title'], nil))
        end
      end

      def picture(blip, alt, title)
        id = blip.attribute_with_ns('embed', R)&.value || blip.attribute_with_ns('link', R)&.value
        crop = blip.parent.at_xpath('a:srcRect', NS)
        cropped = crop && %w(l t r b).any? { |k| crop[k].to_s.to_f != 0 } # "0.5%" is a crop too
        from_relationship(@rels[id], cropped, alt, title)
      end

      def from_relationship(rel, cropped, alt, title)
        return @images.refused('picture', 'the picture could not be found in the document', alt: alt, title: title) unless rel

        name = File.basename(Images.normalise(rel[:target]))
        # embedding a cropped picture would reveal the cut-away area
        return @images.refused(name, 'cropped picture', alt: alt, title: title) if cropped
        return @images.ref(rel[:target], alt: alt, title: title) if rel[:external]

        target = rel[:target]
        path = File.expand_path(target.start_with?('/') ? target : "/word/#{target}", '/').delete_prefix('/')
        return @images.refused(name, 'the picture is not stored with the other pictures of the document', alt: alt, title: title) unless path.start_with?('word/media/')

        data = (@media[path] ||= read(path, Images::MAX_BYTES))
        return @images.refused(name, 'the picture is missing from the document', alt: alt, title: title) unless data
        return @images.refused(name, 'the image is larger than 10 MB', alt: alt, title: title) if data == :too_big

        @images.embedded(name, data, alt: alt, title: title)
      end

      def table(element)
        rows = []
        merged = false
        table_rows(element).each do |tr|
          next if tr.at_xpath('w:trPr/w:del', NS)

          cells = []
          table_cells(tr).each do |tc|
            pr = tc.at_xpath('w:tcPr', NS)
            next if pr&.at_xpath('w:cellDel', NS)

            vmerge = pr&.at_xpath('w:vMerge', NS)
            merged ||= !vmerge.nil?
            continued = vmerge && attr(vmerge, 'val') != 'restart'
            cells << (continued ? '' : cell_text(tc))
            span = val(pr, 'w:gridSpan').to_i
            if span > 1
              merged = true
              cells.concat([''] * [span - 1, MAX_COLUMNS].min)
            end
            raise Refused, "A table has more than #{MAX_COLUMNS} columns." if cells.size > MAX_COLUMNS
          end
          rows << cells
          raise Refused, "A table has more than #{MAX_ROWS} rows." if rows.size > MAX_ROWS
        end
        @warnings << 'Merged table cells were split; the text is in the first of them.' if merged
        { t: :table, rows: rows }
      end

      def table_rows(node)
        node.element_children.flat_map do |child|
          case child.name
          when 'tr' then [child]
          when 'sdt' then child.xpath('w:sdtContent', NS).flat_map { |c| table_rows(c) }
          when 'customXml', 'ins', 'moveTo' then table_rows(child)
          else []
          end
        end
      end

      def table_cells(node)
        node.element_children.flat_map do |child|
          case child.name
          when 'tc' then [child]
          when 'sdt' then child.xpath('w:sdtContent', NS).flat_map { |c| table_cells(c) }
          when 'customXml', 'ins', 'moveTo' then table_cells(child)
          else []
          end
        end
      end

      def cell_text(cell)
        lines = []
        walk_blocks(cell) do |element|
          if element.name == 'tbl'
            @warnings << 'A table inside a table cell was turned into text.'
            table(element)[:rows].each { |row| lines << row.join(' ') }
          else
            lines << runs(element)[:plain].strip
          end
        end
        lines.reject(&:empty?).join("\n")
      end
    end
  end
end
