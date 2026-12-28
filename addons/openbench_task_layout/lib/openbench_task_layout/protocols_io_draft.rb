# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module ProtocolsIo
    # Renders protocols.io's rich text (Draft.js raw JSON, the API v4 default `content_format=json`) to HTML for a SciNote step
    # or protocol description. Output is a block fragment (p, lists, tables, boxes, figures); ProtocolsIo.sanitize_import runs
    # over it afterwards. Text and attribute values are HTML-escaped here; links and image sources go through ProtocolsIo's
    # URL policy. One Budget per protocol bounds the work (blocks, ranges, table cells, output), whatever the nesting.
    # Offsets and lengths are Unicode code points (Draft.js' encoder uses UnicodeUtils.strlen), i.e. Ruby String#chars indices.
    module Draft
      MAX_DEPTH = 3          # nested documents (notes / safety / result bodies, legends)
      MAX_LIST_DEPTH = 4
      MAX_WORK = 5_000_000   # budget units per protocol
      MAX_OUTPUT = 8_000_000 # characters of HTML per protocol

      # Fixed inline styles (D2/D3). sanitize_import keeps a style attribute only if it equals one of these.
      CHIP = 'background-color: #eef2ff; color: #1f2937; border: 1px solid #6366f1; border-radius: 4px; padding: 0 4px;'
      CHIP_NOWRAP = "#{CHIP} white-space: nowrap;".freeze
      REAGENT = 'background-color: #ecfdf5; color: #1f2937; border: 1px solid #059669; border-radius: 4px; padding: 0 4px;'
      MARKER = 'background-color: #f3f4f6; color: #1f2937; border: 1px dashed #6b7280; border-radius: 4px; padding: 0 4px;'
      BOXES = {
        'notes' => ['Note', 'background-color: #eff6ff; color: #1f2937; border: 1px solid #93c5fd; ' \
                            'border-left: 4px solid #1d4ed8; padding: 8px 12px; margin: 8px 0;'],
        'safety' => ['Safety information', 'background-color: #fffbeb; color: #1f2937; border: 1px solid #fcd34d; ' \
                                           'border-left: 4px solid #b45309; padding: 8px 12px; margin: 8px 0;'],
        'result' => ['Expected result', 'background-color: #f0fdf4; color: #1f2937; border: 1px solid #86efac; ' \
                                        'border-left: 4px solid #15803d; padding: 8px 12px; margin: 8px 0;']
      }.freeze
      STYLES = [CHIP, CHIP_NOWRAP, REAGENT, MARKER, *BOXES.values.map(&:last)].freeze
      INLINE_TAGS = [%w(bold strong), %w(italic em), %w(underline u), %w(strikethrough s), %w(sup sup), %w(superscript sup),
                     %w(sub sub), %w(subscript sub), %w(code code)].freeze
      STYLE_TAG = INLINE_TAGS.to_h
      TAG_ORDER = %w(strong em u s sup sub code).freeze
      ALIGN = { 'align-left' => 'left', 'align-center' => 'center', 'align-right' => 'right', 'align-justify' => 'justify' }.freeze
      HEADERS = { 'header-one' => 'h3', 'header-two' => 'h4', 'header-three' => 'h5', 'header-four' => 'h6',
                  'header-five' => 'h6', 'header-six' => 'h6' }.freeze
      LISTS = { 'unordered-list-item' => 'ul', 'ordered-list-item' => 'ol' }.freeze
      UNIT_NAME_ONLY = [32, 165].freeze # "Room temperature", "On ice"
      MAX_TABLE_CELLS = 10_000
      EMOJI = { ':tm:' => '™', ':registered:' => '®', ':copyright:' => '©' }.freeze # others: the name, e.g. ":snowflake:"

      class Budget
        def initialize(work = MAX_WORK, output = MAX_OUTPUT)
          @work = work
          @output = output
        end

        def charge!(units = 1)
          @work -= units
          raise ProtocolsIo.error(:too_large, :NormalizerError) if @work.negative?
        end

        def emit!(string)
          output!(string.size)
          string
        end

        def output!(size)
          @output -= size
          raise ProtocolsIo.error(:too_large, :NormalizerError) if @output.negative?
        end
      end

      # escaped text as a plain String (an html_safe buffer would escape whatever is appended to it)
      def self.h(text)
        ERB::Util.html_escape(text.to_s).to_str
      end

      # The visible marker for something that could not be rendered (D9).
      def self.marker(text)
        %(<span style="#{MARKER}">[#{h(text)}]</span>)
      end

      class Renderer
        attr_reader :unknown

        # units: the payload's `units` list; steps_by_guid: guid -> protocols.io step number (go-to-step references)
        def initialize(units: [], steps_by_guid: {}, budget: Budget.new)
          @units = {}
          Array(units).each do |u|
            next unless u.is_a?(Hash) && u['name'].is_a?(String)

            id = Draft.int(u['id'])
            @units[id] = u['name'] if id
          end
          @steps = steps_by_guid
          @budget = budget
          @unknown = []
          @cache = {}.compare_by_identity # entity hash -> rendered pieces (a repeated reference is not rendered again)
        end

        # A Draft document (JSON string, parsed Hash, nil or "") -> HTML block fragment. Anything else is refused.
        def render(raw, depth: 0)
          doc = parse(raw)
          return '' unless doc

          blocks = doc['blocks'].nil? ? [] : doc['blocks']
          map = doc['entityMap']
          raise ProtocolsIo.error(:unexpected_format, :NormalizerError) unless blocks.is_a?(Array) && (map.nil? || map.is_a?(Hash) || map.is_a?(Array))

          blocks_html(blocks, map || {}, depth)
        end

        # true if the document has visible content (text, or an atomic entity)
        def content?(raw)
          doc = parse(raw)
          return false unless doc && doc['blocks'].is_a?(Array)

          doc['blocks'].any? { |b| b.is_a?(Hash) && (b['type'] == 'atomic' || b['text'].to_s.strip.present?) }
        rescue ::ProtocolImporters::ProtocolsIo::V3::Error
          true # the render refuses it
        end

        private

        def parse(raw)
          return nil if raw.nil? || (raw.is_a?(String) && raw.strip.empty?)
          if raw.is_a?(Hash)
            raise ProtocolsIo.error(:unexpected_format, :NormalizerError) unless raw.key?('blocks')

            return raw
          end
          raise ProtocolsIo.error(:unexpected_format, :NormalizerError) unless raw.is_a?(String)

          @budget.charge!(raw.size / 64)
          data = JSON.parse(raw)
          raise ProtocolsIo.error(:unexpected_format, :NormalizerError) unless data.is_a?(Hash) && data.key?('blocks')

          data
        rescue JSON::ParserError
          raise ProtocolsIo.error(:unexpected_format, :NormalizerError)
        end

        def entity_range?(block, map)
          size = block['text'].to_s.chars.size
          Array(block['entityRanges']).any? do |r|
            r.is_a?(Hash) && (off = Draft.int(r['offset'])) && off < size && Draft.int(r['length'])&.positive? && entity(map, r['key'])
          end
        end

        def entity(map, key)
          return nil if key.nil?

          e = if map.is_a?(Array)
                k = Draft.int(key)
                k ? map[k] : nil
              else
                map[key.to_s]
              end
          e.is_a?(Hash) ? e : nil
        end

        def note_unknown(name)
          @unknown << name unless @unknown.include?(name) || @unknown.size >= 50
        end

        def blocks_html(blocks, map, depth)
          out = +''
          lists = [] # open list tags; each level has an open <li>
          code = nil # lines of a code block being collected
          close_lists = lambda do
            out << @budget.emit!("</li></#{lists.pop}>") while lists.any?
          end
          flush_code = lambda do
            if code
              out << @budget.emit!("<pre>#{code.join("\n")}</pre>")
              code = nil
            end
          end
          blocks.each do |b|
            @budget.charge!
            next unless b.is_a?(Hash)

            type = b['type'].to_s
            if type == 'code-block'
              close_lists.call
              (code ||= []) << pieces(b, map, depth).map { |kind, html| kind == :inline ? html : '' }.join
              next
            end
            flush_code.call
            if (tag = LISTS[type])
              d = (Draft.int(b['depth']) || 0).clamp(0, MAX_LIST_DEPTH - 1)
              d = [d, lists.size].min # never more than one level deeper than the open list
              out << @budget.emit!("</li></#{lists.pop}>") while lists.size > d + 1
              item = paragraphs(pieces(b, map, depth), bare: true)
              if lists.size == d + 1 && lists.last == tag
                out << @budget.emit!("</li><li>#{item}")
              else
                out << @budget.emit!("</li></#{lists.pop}>") if lists.size == d + 1
                out << @budget.emit!("<#{tag}><li>#{item}")
                lists << tag
              end
              next
            end
            close_lists.call
            parts = pieces(b, map, depth)
            # an atomic block without a usable entity range shows the marker (not its placeholder text)
            parts = [[:inline, Draft.marker('protocols.io item not imported')]] if type == 'atomic' && !entity_range?(b, map)
            out << @budget.emit!(case type
                   when 'atomic' then paragraphs(parts) # an entity block; an inline entity (citation, file) gets its own <p>
                   when 'blockquote' then "<blockquote>#{paragraphs(parts)}</blockquote>"
                   else
                     if (htag = HEADERS[type])
                       paragraphs(parts, tag: htag)
                     elsif (align = ALIGN[type])
                       paragraphs(parts, style: "text-align: #{align}")
                     else
                       note_unknown("block:#{type}") unless type == 'unstyled' || type.empty?
                       paragraphs(parts)
                     end
                   end) # each block's HTML charged (conservatively: its inline runs were charged already)
          end
          flush_code.call
          close_lists.call
          out
        end

        # Inline runs become <tag>; block pieces (tables, figures, boxes) go between them, never inside. An empty block keeps the
        # author's spacing as <p><br></p>.
        def paragraphs(parts, tag: 'p', style: nil, bare: false)
          open = style ? %(<#{tag} style="#{style}">) : "<#{tag}>"
          out = +''
          run = +''
          flush = lambda do
            unless run.strip.empty? && out.present?
              out << (bare ? run : "#{open}#{run.strip.empty? ? '<br>' : run}</#{tag}>")
            end
            run = +''
          end
          parts.each do |kind, html|
            if kind == :inline
              run << html
            else
              flush.call unless run.strip.empty?
              out << html
            end
          end
          flush.call if out.empty? || !run.strip.empty?
          out
        end

        # [[:inline | :block, html], ...] for one block's text with its style and entity ranges.
        def pieces(block, map, depth)
          chars = block['text'].to_s.chars
          n = chars.size
          @budget.charge!(n + 1)
          events = Hash.new { |hsh, k| hsh[k] = [] }
          Array(block['inlineStyleRanges']).each do |r|
            @budget.charge!
            next unless r.is_a?(Hash)

            off = Draft.int(r['offset'])
            len = Draft.int(r['length'])
            next unless off && len && len.positive? && off < n

            name = r['style'].to_s.downcase
            unless STYLE_TAG.key?(name)
              note_unknown("style:#{name}")
              next
            end
            events[off] << [STYLE_TAG[name], 1]
            events[[off + len, n].min] << [STYLE_TAG[name], -1]
          end
          entities = []
          Array(block['entityRanges']).each do |r|
            @budget.charge!
            next unless r.is_a?(Hash)

            off = Draft.int(r['offset'])
            len = Draft.int(r['length'])
            next unless off && len && len.positive? && off < n && !r['key'].nil?

            entities << [off, [off + len, n].min, r['key']]
          end
          entities.sort_by!(&:first)
          kept = []
          entities.each { |e| kept << e if kept.empty? || e[0] >= kept.last[1] } # overlapping entity ranges: first wins
          bounds = ([0, n] + events.keys + kept.flat_map { |a, b, _| [a, b] }).uniq.sort
          @budget.charge!(bounds.size)
          active = Hash.new(0)
          out = []
          link = nil # [end, href] of the open link
          ent_i = 0
          bounds.each_cons(2) do |a, b|
            events[a].each { |tag, d| active[tag] += d }
            ent_i += 1 while ent_i < kept.size && kept[ent_i][1] <= a
            ent = kept[ent_i] if ent_i < kept.size && kept[ent_i][0] <= a
            if link && a >= link[0]
              out << [:inline, @budget.emit!('</a>')]
              link = nil
            end
            text = chars[a...b].join
            e = ent && entity(map, ent[2])
            ent = nil if ent && e.nil? && block['type'] != 'atomic' # a missing entity: the text stays (an atomic block shows a marker)
            if ent
              type = e && e['type'].to_s.downcase
              if type == 'link'
                if !link && (href = link_target(e))
                  out << [:inline, @budget.emit!(%(<a href="#{Draft.h(href)}">))]
                  link = [ent[1], href]
                end
                out << [:inline, @budget.emit!(styled(text, active))]
              elsif a == ent[0] # a replacement entity is emitted once, at its start
                if link
                  out << [:inline, '</a>']
                  link = nil
                end
                rendered = (@cache[e || block] ||= entity_pieces(e, type, map, depth))
                rendered.each { |_, html| @budget.emit!(html) }
                out.concat(rendered)
              end
            else
              out << [:inline, @budget.emit!(styled(text, active))]
            end
          end
          # closing events at the end
          out << [:inline, @budget.emit!('</a>')] if link
          out
        end

        # a link entity's checked target, once per entity object
        def link_target(e)
          @links ||= {}.compare_by_identity
          return @links[e] if @links.key?(e)

          @budget.charge!
          @links[e] = ProtocolsIo.safe_href(e['data'].is_a?(Hash) ? e['data']['url'] : nil)
        end

        def styled(text, active)
          html = Draft.h(text).gsub("\n", '<br>')
          tags = TAG_ORDER.select { |t| active[t].positive? }
          tags.each { |t| html = "<#{t}>#{html}</#{t}>" }
          html
        end

        def entity_pieces(e, type, _map, depth)
          @budget.charge!
          data = e && e['data']
          return [[:inline, Draft.marker("protocols.io #{type.presence || 'item'} not imported")]] unless data.is_a?(Hash) || data.is_a?(Array)

          html = case type
                 when 'amount' then quantity(data, 'amount', 'Amount')
                 when 'concentration' then quantity(data, 'concentration', 'Concentration')
                 when 'temperature' then temperature(data)
                 when 'duration' then duration_chip(data)
                 when 'centrifuge' then centrifuge(data)
                 when 'reagents', 'reagent' then reagent(data)
                 when 'file' then file(data)
                 when 'software' then software(data)
                 when 'citation' then citation(data)
                 when 'gotostep', 'go_to_step', 'goto' then gotostep(data)
                 when 'tables', 'table' then return [[:block, table(data, depth)]]
                 when 'image' then return [[:block, image(data, depth)]]
                 when 'notes', 'safety', 'result' then return [[:block, box(type, data, depth)]]
                 when 'command' then return [[:block, command(data)]]
                 when 'emoji' then emoji(data)
                 end
          return [[:inline, html]] if html

          note_unknown("entity:#{type}")
          [[:inline, Draft.marker("protocols.io #{type.presence || 'item'} not imported")]]
        end

        def str(value)
          value.is_a?(String) || value.is_a?(Numeric) ? value.to_s.strip : ''
        end

        # "micromolar (µM)" -> "µM"
        def unit_name(id)
          name = @units[Draft.int(id)]
          return nil unless name

          name[/\(([^()]+)\)\s*\z/, 1] || name
        end

        def chip(text, title, label: nil, style: nil)
          text = "#{label}: #{text}" if label.present?
          style ||= label.present? ? CHIP : CHIP_NOWRAP
          %(<span style="#{style}" title="#{Draft.h(title)}">#{Draft.h(text)}</span>)
        end

        def label(data)
          data.is_a?(Hash) ? str(data['label']).presence : nil
        end

        def quantity(data, key, title)
          return nil unless data.is_a?(Hash)

          value = str(data[key])
          unit = unit_name(data['unit'])
          return nil if value.empty? || unit.nil?

          chip("#{value} #{unit}", title, label: label(data))
        end

        def temperature(data)
          return nil unless data.is_a?(Hash)

          unit_id = Draft.int(data['unit'])
          unit = unit_name(unit_id)
          return nil unless unit

          value = str(data['temperature'])
          return nil if value.empty? && !UNIT_NAME_ONLY.include?(unit_id)

          text = UNIT_NAME_ONLY.include?(unit_id) ? @units[unit_id] : "#{value} #{unit}"
          chip(text, 'Temperature', label: label(data))
        end

        # seconds -> "1 h 1 min 1 s"; 0 / missing -> nil
        def self_duration(seconds)
          s = Draft.int(seconds)
          return nil unless s&.positive?

          parts = []
          parts << "#{s / 86_400} d" if s >= 86_400
          parts << "#{s % 86_400 / 3600} h" if (s % 86_400 / 3600).positive?
          parts << "#{s % 3600 / 60} min" if (s % 3600 / 60).positive?
          parts << "#{s % 60} s" if (s % 60).positive?
          parts.join(' ')
        end

        def duration_chip(data)
          return nil unless data.is_a?(Hash)

          preset = data['preset'].is_a?(String) ? data['preset'].strip : ''
          text = [preset.presence, self_duration(data['duration'])].compact.first
          return nil unless text

          chip(text, 'Duration', label: label(data))
        end

        def centrifuge(data)
          return nil unless data.is_a?(Hash)

          value = str(data['centrifuge'])
          unit = unit_name(data['unit'])
          return nil if value.empty? || unit.nil?

          parts = ["#{value} #{unit}"]
          temp = str(data['temperature'])
          tunit = unit_name(data['temperatureUnit'])
          parts << "#{temp} #{tunit}" if temp.present? && tunit
          time = self_duration(data['duration'])
          parts << time if time
          chip(parts.join(', '), 'Centrifuge', label: label(data))
        end

        def reagent(data)
          return nil unless data.is_a?(Hash)

          name = str(data['name'])
          return nil if name.empty?

          inner = if data['is_public'] != false && (href = ProtocolsIo.safe_href(data['url']))
                    %(<a href="#{Draft.h(href)}">#{Draft.h(name)}</a>)
                  else
                    Draft.h(name)
                  end
          unless data['is_public'] == false
            vendor = data['vendor'].is_a?(Hash) ? str(data['vendor']['name']) : ''
            sku = str(data['sku'])
            detail = [vendor.presence, ("cat. #{sku}" if sku.present?)].compact.join(', ')
            inner << " (#{Draft.h(detail)})" if detail.present?
          end
          %(<span style="#{REAGENT}" title="Reagent">#{inner}</span>)
        end

        def file(data)
          return nil unless data.is_a?(Hash)

          name = str(data['original_name']).presence || 'file'
          name = ProtocolsIo.text_safe(name)
          href = ProtocolsIo.safe_href(data['source'])
          link = href ? %(<a href="#{Draft.h(href)}">#{Draft.h(name)}</a>) : Draft.h(name)
          "File: #{link}"
        end

        def software(data)
          return nil unless data.is_a?(Hash)

          name = str(data['name'])
          return nil if name.empty?

          os = [str(data['os_name']), str(data['os_version'])].reject(&:empty?).join(' ')
          text = +"Software: #{Draft.h([name, str(data['version']).presence].compact.join(' '))}"
          text << " (#{Draft.h(os)})" if os.present?
          %w(link repository).each do |k|
            href = ProtocolsIo.safe_href(data[k])
            text << %(, <a href="#{Draft.h(href)}">#{Draft.h(href)}</a>) if href
          end
          text
        end

        def citation(data)
          return nil unless data.is_a?(Hash)

          title = str(data['title'])
          return nil if title.empty?

          year = str(data['date'])[/\A[0-9]{4}/]
          parts = [str(data['authors']).presence, title, [str(data['journal']).presence, ("(#{year})" if year)].compact.join(' ').presence]
          text = Draft.h(parts.compact.map { |p| p.sub(/\.\z/, '') }.join('. ') + '.')
          href = ProtocolsIo.safe_href(data['doi'])
          text << %( <a href="#{Draft.h(href)}">#{Draft.h(href)}</a>) if href
          text
        end

        def gotostep(data)
          return nil unless data.is_a?(Hash)

          guid = [data['step_guid'], data['guid'], data['stepGuid']].find { |g| g.is_a?(String) && @steps.key?(g) }
          return nil unless guid

          title = str(data['title'])
          "Go to step #{Draft.h(@steps[guid])}#{": #{Draft.h(title)}" if title.present?}"
        end

        # the text under an emoji is a placeholder character: the meaning is only in its name
        def emoji(data)
          name = data.is_a?(Hash) ? str(data['name']) : ''
          name.empty? ? nil : EMOJI.fetch(name, Draft.h(name))
        end

        def command(data)
          return Draft.marker('protocols.io command not imported') unless data.is_a?(Hash)

          cmd = str(data['name'])
          title = str(data['command_name'])
          os = [str(data['os_name']), str(data['os_version'])].reject(&:empty?).join(' ')
          head = "<p><strong>Command</strong>#{": #{Draft.h(title)}" if title.present?}#{" (#{Draft.h(os)})" if os.present?}</p>"
          desc = str(data['description'])
          "#{head}<pre><code>#{Draft.h(cmd)}</code></pre>#{"<p>#{Draft.h(desc)}</p>" if desc.present?}"
        end

        # a nested document (box body, legend): a malformed one becomes a visible marker; budget and size errors still refuse
        def nested(raw, depth, what)
          return Draft.marker("protocols.io #{what} not imported (nested too deep)") if depth + 1 >= MAX_DEPTH

          render(raw, depth: depth + 1)
        rescue ::ProtocolImporters::ProtocolsIo::V3::Error => e
          raise if %i(too_large table_too_large).include?(e.error_type)

          note_unknown("malformed:#{what}")
          Draft.marker("protocols.io #{what} not imported")
        end

        def box(type, data, depth)
          label, style = BOXES.fetch(type)
          body = nested(data, depth, label.downcase)
          %(<div style="#{style}" title="#{label}"><p><strong>#{label}</strong></p>#{body}</div>)
        end

        def legend(raw, depth)
          return '' if raw.nil? || raw == '' || raw == '{"blocks":null,"entityMap":null}'

          nested(raw, depth, 'legend')
        end

        def image(data, depth)
          return Draft.marker('protocols.io image not imported') unless data.is_a?(Hash)

          name = ProtocolsIo.text_safe(str(data['original_name']).presence || 'image')
          alt = ProtocolsIo.text_safe(str(data['alt']).presence || name)
          caption = legend(data['legend'], depth)
          src = data['source']
          media = if data['is_video'] == true
                    href = ProtocolsIo.safe_href(src)
                    href ? %(<p>Video: <a href="#{Draft.h(href)}">#{Draft.h(name)}</a></p>) : "<p>#{Draft.marker("video: #{name}")}</p>"
                  elsif ProtocolsIo.image_src?(src)
                    width = data['width'].is_a?(Numeric) && data['width'].positive? ? [data['width'].round, 1000].min : nil
                    %(<img src="#{Draft.h(src.strip)}" alt="#{Draft.h(alt)}"#{%( width="#{width}") if width}>)
                  else
                    Draft.marker("image: #{name}")
                  end
          "<figure>#{media}#{"<figcaption>#{caption}</figcaption>" if caption.present?}</figure>"
        end

        # A grid is usable: a non-empty array of arrays of scalars with at least one non-blank cell.
        def usable_grid(grid)
          return nil unless grid.is_a?(Array) && grid.any? && grid.all? { |r| r.is_a?(Array) }

          @budget.charge!(grid.sum(&:size) + grid.size)
          return nil unless grid.all? { |r| r.all? { |c| c.nil? || c.is_a?(String) || c.is_a?(Numeric) || c == true || c == false } }
          return nil unless grid.any? { |r| r.any? { |c| c.to_s.strip.present? } }

          grid
        end

        def table(data, depth)
          return Draft.marker('protocols.io table not imported') unless data.is_a?(Hash)

          raw = usable_grid(data['data'])
          printed = usable_grid(data['printData'])
          shape = data['data'].is_a?(Array) && data['data'].all?(Array) ? data['data'] : nil
          printed = nil if printed && shape && (printed.size != shape.size || printed.zip(shape).any? { |p, r| p.size != r.size })
          grid = printed || raw
          return Draft.marker('protocols.io table not imported') unless grid

          width = grid.map(&:size).max
          raise ProtocolsIo.error(:table_too_large, :NormalizerError) if width * grid.size > MAX_TABLE_CELLS

          @budget.charge!(width * grid.size)
          cells = grid.map { |r| Array.new(width) { |i| r[i].to_s } }
          meta = cell_meta(data['cellsMeta'], grid.size, width)
          spans, covered = merges(data['mergeCells'], cells)
          titles = data['colTitles'].is_a?(Array) ? data['colTitles'].first(width).map { |t| t.is_a?(String) ? t.strip : '' } : []
          # the spreadsheet widget's default titles (A, B, C, ...) are not headers
          titles = [] if titles.each_with_index.all? { |t, i| t.empty? || t == Draft.letters(i) }
          out = +'<table border="1" style="border-collapse: collapse;">'
          if titles.any?(&:present?)
            out << '<thead><tr>' << Array.new(width) { |i| "<th>#{Draft.h(titles[i])}</th>" }.join << '</tr></thead>'
          end
          out << '<tbody>'
          cells.each_with_index do |row, r|
            tr = +'<tr>'
            row.each_with_index do |value, c|
              next if covered[[r, c]]

              attrs = +''
              if (span = spans[[r, c]])
                attrs << %( colspan="#{span[0]}") if span[0] > 1
                attrs << %( rowspan="#{span[1]}") if span[1] > 1
              end
              classes = meta[[r, c]].to_s
              align = classes[/_dt-h-(center|right|left|justify)/, 1]
              attrs << %( style="text-align: #{align}") if align
              text = Draft.h(value).gsub(/\r?\n/, '<br>')
              text = "<strong>#{text}</strong>" if classes.include?('_dt-bold') && value.strip.present?
              tr << "<td#{attrs}>#{text}</td>"
            end
            tr << '</tr>'
            out << @budget.emit!(tr) # each row's actual HTML, before it is appended
          end
          out << '</tbody></table>'
          caption = legend(data['legend'], depth)
          caption.present? ? "<figure>#{out}<figcaption>#{caption}</figcaption></figure>" : out
        end

        # cellsMeta: {"A_1" => {"className" => "_dt-bold"}} (column letters, 1-based row) or {"0_1" => "_dt-bold"} (row_col,
        # 0-based). -> {[row, col] => classes}
        def cell_meta(meta, rows, cols)
          out = {}
          return out unless meta.is_a?(Hash)

          meta.each do |key, value|
            @budget.charge!
            classes = value.is_a?(Hash) ? value['className'] : value
            next unless classes.is_a?(String) && classes.present? && key.is_a?(String)

            pos = if (m = key.match(/\A([A-Z]{1,3})_([1-9][0-9]{0,5})\z/))
                    [m[2].to_i - 1, Draft.column(m[1])]
                  elsif (m = key.match(/\A([0-9]{1,6})_([0-9]{1,6})\z/))
                    [m[1].to_i, m[2].to_i]
                  end
            out[pos] = classes if pos && pos[0] < rows && pos[1] < cols
          end
          out
        end

        # mergeCells: [{"row","col","rowspan","colspan"}] or {"A1" => [colspan, rowspan]}. A merge is honoured only in bounds,
        # without overlapping another, and when every covered cell other than its anchor is blank.
        def merges(spec, cells)
          list = case spec
                 when Array
                   spec.filter_map do |m|
                     next unless m.is_a?(Hash)

                     [Draft.int(m['row']), Draft.int(m['col']), Draft.int(m['colspan']), Draft.int(m['rowspan'])]
                   end
                 when Hash
                   spec.filter_map do |key, v|
                     m = key.to_s.match(/\A([A-Z]{1,3})([1-9][0-9]{0,5})\z/)
                     next unless m && v.is_a?(Array) && v.size >= 2

                     [m[2].to_i - 1, Draft.column(m[1]), Draft.int(v[0]), Draft.int(v[1])]
                   end
                 else []
                 end
          spans = {}
          covered = {}
          list.each do |r, c, cs, rs|
            @budget.charge!
            next unless r && c && cs&.positive? && rs&.positive? && (cs > 1 || rs > 1)
            next unless r + rs <= cells.size && c + cs <= cells.first.size

            area = (r...r + rs).to_a.product((c...c + cs).to_a)
            @budget.charge!(area.size)
            next if area.any? { |p| covered[p] || spans[p] }
            next unless area.all? { |p| p == [r, c] || cells[p[0]][p[1]].strip.empty? }

            spans[[r, c]] = [cs, rs]
            area.each { |p| covered[p] = true unless p == [r, c] }
          end
          [spans, covered]
        end
      end

      # A non-negative integer from an Integer or a digit string, else nil.
      def self.int(value)
        return value if value.is_a?(Integer) && value >= 0
        return value.to_i if value.is_a?(String) && value.match?(/\A[0-9]{1,9}\z/)
        return value.to_i if value.is_a?(Float) && value.finite? && value >= 0 && value == value.floor

        nil
      end

      # 0 -> "A", 25 -> "Z", 26 -> "AA"
      def self.letters(index)
        out = +''
        index += 1
        while index.positive?
          index, rem = (index - 1).divmod(26)
          out.prepend((65 + rem).chr)
        end
        out
      end

      def self.column(letters)
        letters.each_char.reduce(0) { |acc, ch| (acc * 26) + (ch.ord - 64) } - 1
      end
    end
  end
end
