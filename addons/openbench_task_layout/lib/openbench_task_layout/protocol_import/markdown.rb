# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'commonmarker'

module OpenbenchTaskLayout
  module ProtocolImport
    # Markdown (GFM tables and task lists) to nodes. The HTML is built here from the parse tree: raw HTML is never passed
    # through (read only for <img>; the bare <sup> <sub> <u> <br> tags are re-created, so that 10<sup>6</sup> stays a power).
    class Markdown
      OPTIONS = {
        parse: { smart: false },
        extension: { table: true, tasklist: true, strikethrough: true, subscript: false, autolink: true, superscript: false,
                     shortcodes: false, header_ids: nil, footnotes: false, front_matter_delimiter: '---' }
      }.freeze
      SAFE_TAG = %r{\A<(/?)(sup|sub|u|br)\s*/?>\s*\z}i
      DELIMITER = /\A[ \t>]*\|?[ \t]*:?-+:?[ \t]*(\|[ \t]*:?-+:?[ \t]*)*\|?[ \t]*\z/
      FENCE = /\A[ \t>]*(`{3,}|~{3,})/
      MAX_DEPTH = 60 # nested quotes, lists and formatting

      def self.parse(path, images, warnings)
        new(images, warnings).parse(File.binread(path))
      end

      def initialize(images, warnings)
        @images = images
        @warnings = warnings
        @token = "OBTH#{SecureRandom.hex(12)}"
        @formulas = []
        @depth = 0
      end

      def parse(bytes)
        text = SheetPreview.decode(bytes).gsub(/\r\n?/, "\n")
        source = protect_headers(text)
        @lines = source.lines
        document = Commonmarker.parse(source, options: OPTIONS)
        blocks(document)
      rescue SheetPreview::Unreadable
        raise Refused, 'This file is not a text document.'
      end

      private

      # "[A]*[B]*[C]" in a table header would be read as emphasis or links: header cells with ":=" are swapped for a token
      # before parsing and put back as typed (Markdown backslash escapes removed).
      def protect_headers(text)
        lines = text.lines(chomp: true)
        fence = nil
        lines.each_with_index do |line, i|
          if (mark = line[FENCE, 1])
            if fence.nil? then fence = mark
            elsif mark[0] == fence[0] && mark.size >= fence.size then fence = nil
            end
            next
          end
          next if fence || i.zero? || !line.include?('-') || !line.match?(DELIMITER)

          header = lines[i - 1]
          next unless header.include?(':=') && (header.include?('|') || line.include?('|'))

          prefix = header[/\A[ \t>]*/]
          cells = header[prefix.size..].split(/(?<!\\)\|/, -1)
          lines[i - 1] = prefix + cells.map { |cell| cell.include?(':=') ? " #{protect(cell)} " : cell }.join('|')
        end
        lines.join("\n")
      end

      def protect(cell)
        raw = cell.strip
        raw = raw[/\A(\*\*|__|`)(.*)\1\z/, 2] || raw
        @formulas << raw.gsub(/\\([[:punct:]])/) { Regexp.last_match(1) }
        "#{@token}N#{@formulas.size - 1}Q"
      end

      def restore(text)
        text.to_s.gsub(/#{@token}N(\d+)Q/) { @formulas[Regexp.last_match(1).to_i] }
      end

      def deeper
        raise Refused, 'The document nests its formatting too deeply.' if (@depth += 1) > MAX_DEPTH

        yield
      ensure
        @depth -= 1
      end

      def blocks(parent)
        deeper { read_blocks(parent) }
      end

      def read_blocks(parent)
        nodes = []
        parent.each do |node|
          case node.type
          when :paragraph then nodes << inline_node(:para, node)
          when :heading then nodes << inline_node(:heading, node).merge(level: node.header_level)
          when :code_block
            code = restore(node.string_content).chomp
            nodes << { t: :code, html: "<pre><code>#{ProtocolImport.escape(code)}</code></pre>", plain: code, images: [] }
          when :block_quote, :multiline_block_quote then nodes << { t: :quote, nodes: blocks(node) }
          when :list then nodes << list(node)
          when :table then nodes << table(node)
          when :thematic_break then nodes << { t: :code, html: '<hr>', plain: '', images: [] }
          when :html_block
            found = html_images(node.to_commonmark)
            nodes << { t: :para, html: found.join(' '), plain: found.join(' '), images: found } if found.any?
          when :frontmatter then @warnings << 'The front matter block at the top was left out.'
          else nodes.concat(blocks(node))
          end
        end
        nodes
      end

      def list(node)
        items = []
        node.each do |item|
          task = item.type == :taskitem
          items << { task: task, nodes: blocks(item) }
        end
        ordered = node.list_type == :ordered
        { t: :list, ordered: ordered, start: ordered ? node.list_start : 1, items: items }
      end

      def table(node)
        rows = []
        node.each do |row|
          cells = []
          row.each { |cell| cells << inline(cell)[1].strip }
          rows << cells
          raise Refused, "A table has more than #{MAX_ROWS} rows." if rows.size > MAX_ROWS
        end
        { t: :table, rows: rows }
      end

      def inline_node(type, node)
        html, plain, images = inline(node)
        { t: type, html: html.strip, plain: plain.strip, images: images }
      end

      # -> [html, plain, image markers]
      def inline(parent)
        deeper { read_inline(parent) }
      end

      def read_inline(parent)
        html = +''
        plain = +''
        images = []
        open = []
        parent.each do |node|
          case node.type
          when :text
            text = restore(node.string_content)
            html << ProtocolImport.escape(text)
            plain << text
          when :softbreak
            html << ' '
            plain << ' '
          when :linebreak
            html << '<br>'
            plain << "\n"
          when :code
            text = restore(node.string_content)
            html << "<code>#{ProtocolImport.escape(text)}</code>"
            plain << text
          when :image
            marker = @images.ref(restore(node.url), alt: text_of(node), title: restore(node.title))
            html << marker
            plain << marker
            images << marker
          when :html_inline
            raw_inline(node.to_commonmark, html, plain, images, open)
          else
            inner_html, inner_plain, inner_images = inline(node)
            mark = delimiter(node)
            if mark && between_digits?(node)
              inner_html = "#{mark}#{inner_html}#{mark}"
              inner_plain = "#{mark}#{inner_plain}#{mark}"
              html << inner_html
            elsif node.type == :strikethrough
              # "~5 mL ... H~2~O" must keep its tildes; only "~~text~~" is struck (and names / cells keep the marks)
              html << (mark == '~~' ? "<s>#{inner_html}</s>" : "~#{inner_html}~")
              inner_plain = "#{mark}#{inner_plain}#{mark}"
            else
              html << wrap(node, inner_html)
            end
            plain << inner_plain
            images.concat(inner_images)
          end
        end
        open.reverse_each { |tag| html << "</#{tag}>" }
        [html, plain, images]
      end

      # the Markdown characters that made an emphasis / strong / strikethrough node, else nil
      def delimiter(node)
        size = { emph: 1, strong: 2, strikethrough: 2 }[node.type] or return

        at = node.source_position
        text = @lines[at[:start_line] - 1].to_s.b.byteslice(at[:start_column] - 1, size).to_s # bytes: columns are byte positions
        return text.start_with?('~~') ? '~~' : '~' if node.type == :strikethrough

        text.match?(/\A(\*+|_+)\z/) ? text : '*' * size
      end

      # "2*3*4" is arithmetic, not an italic 3: keep the characters when a digit touches the pair
      def between_digits?(node)
        at = node.source_position
        before = at[:start_column] > 1 ? @lines[at[:start_line] - 1].to_s.getbyte(at[:start_column] - 2) : nil
        after = @lines[at[:end_line] - 1].to_s.getbyte(at[:end_column])
        [before, after].any? { |byte| byte&.between?('0'.ord, '9'.ord) }
      end

      def raw_inline(raw, html, plain, images, open)
        raw = raw.strip
        if (tag = raw.match(SAFE_TAG))
          name = tag[2].downcase
          if name == 'br'
            html << '<br>'
            plain << "\n"
          elsif tag[1].empty?
            raise Refused, 'The document nests its formatting too deeply.' if open.size >= MAX_DEPTH

            open << name
            html << "<#{name}>"
            plain << '^' if name == 'sup' # 10<sup>6</sup> must not become 106 in a table cell or a name
          elsif (at = open.rindex(name))
            open.delete_at(at)
            html << "</#{name}>"
          end
        elsif raw.match?(/\A<img[\s>\/]/i)
          html_images(raw).each do |marker|
            html << marker
            plain << marker
            images << marker
          end
        elsif !raw.start_with?('<!--')
          @warnings << 'Raw HTML in the document was left out (only images are read from it).'
        end
      end

      def html_images(raw)
        fragment = Nokogiri::HTML5.fragment(restore(raw))
        found = fragment.css('img').filter_map { |img| @images.ref(img['src'], alt: img['alt'], title: img['title']) if img['src'].to_s.strip != '' }
        rest = fragment.dup.tap { |f| f.css('img').remove }.text.strip
        @warnings << 'Raw HTML in the document was left out (only images are read from it).' if rest != '' || (found.empty? && fragment.elements.any?)
        found
      rescue ArgumentError
        @warnings << 'Raw HTML in the document could not be read and was left out.'
        []
      end

      def wrap(node, inner)
        case node.type
        when :emph then "<em>#{inner}</em>"
        when :strong then "<strong>#{inner}</strong>"
        when :link then ProtocolImport.link(restore(node.url), inner)
        else inner
        end
      end

      def text_of(node)
        deeper { read_text(node) }
      end

      def read_text(node)
        out = +''
        node.each do |child|
          case child.type
          when :text, :code then out << restore(child.string_content)
          when :softbreak, :linebreak then out << ' '
          else out << text_of(child)
          end
        end
        out
      end
    end

    # http / https only; other targets (#obt-step-..., files) are reduced to their label
    def self.link(url, inner)
      url = url.to_s.strip
      return inner unless url.match?(%r{\Ahttps?://}i)

      url = url.gsub(/data-mce-token=/i) { |m| m.sub('=', '%3D') }.gsub(/data:(?=image)/i, 'data%3A').gsub(/\[(?=[#@])/, '%5B')
      "<a href=\"#{escape(url)}\">#{inner}</a>"
    end
  end
end
