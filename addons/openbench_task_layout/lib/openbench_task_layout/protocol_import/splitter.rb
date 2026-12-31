# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module ProtocolImport
    # Parsed nodes to a Draft: title, description (the text before the first step) and steps of text / table / checklist
    # blocks, in document order. Every string is final here (sanitised, neutralised, images decided, formulas checked).
    class Splitter
      SANITIZE = {
        elements: %w(p br strong em u s sub sup code pre ul ol li h3 h4 h5 h6 blockquote hr a),
        attributes: { 'a' => %w(href), 'ol' => %w(start) },
        protocols: { 'a' => { 'href' => %w(http https) } }
      }.freeze
      MAX_FORMULA_TABLES = 20
      NAME_AS_IS = 80 # a numbered item's line up to this length is the step name alone

      def initialize(nodes, images, warnings, rule, filename)
        @nodes = nodes
        @images = images
        @warnings = warnings
        @rule = rule
        @filename = filename
        @tables = 0
        @formula_tables = 0
        @checklists = 0
        @blocks = 0
        @items = 0
      end

      def call
        nodes = @nodes.dup
        title, title_images = take_title(nodes)
        preamble, steps = split(nodes, title)
        preamble.unshift(image_node(title_images)) if title_images.any?

        description = render(preamble) # once: rendering counts tables and placeholders
        steps = steps.each_with_index.map do |step, i|
          body = step[:images].any? ? [image_node(step[:images])] + step[:nodes] : step[:nodes]
          { name: ProtocolImport.clean_name(@images.finalize_plain(step[:name]), "Step #{i + 1}"), blocks: render(body) }
        end
        if description.any? { |b| b[:type] != :text }
          steps.unshift(name: 'Overview', blocks: description)
          description = []
        end
        raise Refused, "The document splits into #{steps.size} steps; at most #{MAX_STEPS} can be imported." if steps.size > MAX_STEPS

        description = description.map { |b| b[:html] }.join
        raise Refused, 'The document has no content to import.' if description.empty? && steps.empty?

        Draft.new(ProtocolImport.clean_name(title, 'Imported protocol'), checked(description, ::Constants::RICH_TEXT_MAX_LENGTH, 'the description'),
                  steps, @images, @warnings)
      end

      private

      # "Title" style, or the only heading of the highest level when it is level 1 or opens the document
      def take_title(nodes)
        headings = nodes.select { |n| n[:t] == :heading }
        top = headings.map { |n| n[:level] }.min
        candidates = headings.select { |n| n[:level] == top }
        heading = candidates.first
        if candidates.size == 1 && (top <= 1 || heading.equal?(nodes.first)) && !plain(heading).empty?
          nodes.delete_if { |n| n.equal?(heading) }
          [plain(heading), heading[:images]]
        else
          [@filename, []]
        end
      end

      def plain(node) = node[:plain].gsub(@images.marker, '').squish

      def image_node(markers)
        { t: :para, html: markers.join(' '), plain: markers.join(' '), images: markers }
      end

      def split(nodes, title)
        return [[], nodes.empty? ? [] : [{ name: title, nodes: nodes, images: [] }]] if @rule == 'single'

        levels = nodes.select { |n| n[:t] == :heading }.map { |n| n[:level] }
        repeated = levels.tally.select { |_, count| count > 1 }.keys.min
        numbered = nodes.any? { |n| step_list?(n) }
        result = case @rule
                 when 'headings' then by_headings(nodes, repeated || levels.min)
                 when 'numbered' then numbered && by_numbers(nodes)
                 else
                   if repeated then by_headings(nodes, repeated)
                   elsif numbered then by_numbers(nodes)
                   end
                 end
        return result if result

        @warnings << "No #{@rule == 'headings' ? 'headings' : 'numbered list'} found to split on; imported as one step." unless @rule == 'auto'
        [[], nodes.empty? ? [] : [{ name: title, nodes: nodes, images: [] }]]
      end

      def by_headings(nodes, level)
        return unless level

        preamble = []
        steps = []
        nodes.each do |node|
          if node[:t] == :heading && node[:level] == level
            name = plain(node)
            body = name.size > ::Constants::NAME_MAX_LENGTH ? [node.merge(t: :para, images: [], html: node[:html].gsub(@images.marker, ''))] : []
            placed = node[:images]
            steps << { name: name, nodes: body, images: placed }
          else
            (steps.empty? ? preamble : steps.last[:nodes]) << node
          end
        end
        [preamble, steps]
      end

      def step_list?(node)
        node[:t] == :list && node[:ordered] && !node[:items].all? { |i| i[:task] }
      end

      def by_numbers(nodes)
        preamble = []
        steps = []
        nodes.each do |node|
          next (steps.empty? ? preamble : steps.last[:nodes]) << node unless step_list?(node)

          node[:items].each { |item| steps << numbered_step(item, steps.size + 1) }
        end
        [preamble, steps]
      end

      def numbered_step(item, number)
        first, *rest = item[:nodes]
        return { name: "Step #{number}", nodes: item[:nodes], images: [] } unless first && %i(para heading).include?(first[:t])

        line = plain(first)
        name = line.size > NAME_AS_IS ? "#{line[0, NAME_AS_IS - 1].strip}\u2026" : line
        bare = first[:html].gsub(@images.marker, '').strip
        # repeated as text when the name cannot carry it (too long, formatting, links, further lines)
        keep = name != line || bare != ProtocolImport.escape(line)
        body = keep ? [first.merge(t: :para, html: bare, images: [])] + rest : rest
        { name: name.sub(/[.:]\z/, ''), nodes: body, images: first[:images] }
      end

      # nodes -> [{ type: :text, html: } | { type: :table, ... } | { type: :checklist, ... }]
      def render(nodes)
        out = []
        nodes.each { |node| emit(node, out) }
        out.filter_map do |block|
          next block unless block[:type] == :text

          html = sanitise(block[:html])
          html.empty? ? nil : { type: :text, html: checked(html, step_text_limit, 'a step text') }
        end
      end

      def emit_text(out, html)
        return if html.empty?

        if out.last&.dig(:type) == :text
          out.last[:html] << html
        else
          add_block(out, type: :text, html: +html)
        end
      end

      def add_block(out, block)
        raise Refused, 'The document is too long to import.' if (@blocks += 1) > MAX_BLOCKS

        out << block
      end

      def emit(node, out)
        case node[:t]
        when :para then emit_text(out, node[:html].empty? ? '' : "<p>#{node[:html]}</p>")
        when :heading
          tag = "h#{(node[:level] + 1).clamp(3, 6)}"
          emit_text(out, "<#{tag}>#{node[:html].gsub(@images.marker, '')}</#{tag}>")
          emit_text(out, "<p>#{node[:images].join(' ')}</p>") if node[:images].any?
        when :code then emit_text(out, node[:html])
        when :quote then emit_wrapped(out, node[:nodes], 'blockquote')
        when :list then emit_list(node, out)
        when :table then emit_table(node[:rows], out)
        end
      end

      # tables and checklists cannot sit inside HTML: the wrapper is closed around them
      def emit_wrapped(out, nodes, tag)
        inner = []
        nodes.each { |n| emit(n, inner) }
        inner.each { |b| b[:type] == :text ? emit_text(out, "<#{tag}>#{b[:html]}</#{tag}>") : out << b }
      end

      def emit_list(node, out)
        tag = node[:ordered] ? 'ol' : 'ul'
        number = node[:start].to_i
        items = +''
        open_at = number
        close = lambda do
          next if items.empty?

          start = node[:ordered] && open_at != 1 ? " start=\"#{open_at}\"" : ''
          emit_text(out, "<#{tag}#{start}>#{items}</#{tag}>")
          items = +''
        end
        tasks = []
        flush_tasks = lambda do
          next if tasks.empty?

          emit_checklist(tasks, out)
          tasks.clear
        end
        node[:items].each do |item|
          if item[:task]
            close.call
            task_texts(item[:nodes], tasks, out, flush_tasks)
          else
            flush_tasks.call
            inner = []
            item[:nodes].each { |n| emit(n, inner) }
            text = inner.take_while { |b| b[:type] == :text }.map { |b| b[:html] }.join
            open_at = number if items.empty?
            items << "<li>#{text.sub(%r{\A<p>((?:(?!<p>).)*?)</p>}m, '\1')}</li>" unless text.empty?
            others = inner.drop_while { |b| b[:type] == :text }
            if others.any?
              close.call
              others.each { |b| b[:type] == :text ? emit_text(out, b[:html]) : out << b }
            end
          end
          number += 1
        end
        close.call
        flush_tasks.call
      end

      # a task item and everything under it become checklist items
      def task_texts(nodes, tasks, out, flush)
        nodes.each do |node|
          case node[:t]
          when :list then node[:items].each { |item| task_texts(item[:nodes], tasks, out, flush) }
          when :quote then task_texts(node[:nodes], tasks, out, flush)
          when :table
            flush.call # the items before the table stay before it
            emit_table(node[:rows], out)
          else
            text = node[:plain].to_s
            tasks << text unless text.blank?
          end
        end
      end

      def emit_checklist(texts, out)
        items = texts.filter_map do |text|
          item = ProtocolImport.neutralise(@images.finalize_plain(text).strip)
          checked(item, ::Constants::TEXT_MAX_LENGTH, 'a checklist item') unless item.blank?
        end
        return if items.empty?
        raise Refused, 'The document has too many checklist items.' if (@items += items.size) > MAX_CHECKLIST_ITEMS

        add_block(out, type: :checklist, name: "Checklist #{@checklists += 1}", items: items)
      end

      def emit_table(rows, out)
        width = rows.map(&:size).max.to_i
        return if width.zero?
        raise Refused, "A table has more than #{MAX_ROWS} rows or #{MAX_COLUMNS} columns." if rows.size > MAX_ROWS || width > MAX_COLUMNS
        raise Refused, "The document has more than #{MAX_TABLES} tables." if (@tables += 1) > MAX_TABLES

        rows = rows.map { |row| Array.new(width) { |i| @images.finalize_plain(row[i].to_s) } }
        formulas = rows.first.any? { |cell| cell.include?(':=') }
        @formula_tables += 1 if formulas
        data, metadata, rejected, warnings = Formulas.apply(rows, enabled: !formulas || @formula_tables <= MAX_FORMULA_TABLES)
        name = "Table #{@tables}"
        warnings.each { |w| @warnings << "#{name}: #{w}" }
        add_block(out, type: :table, name: name, rows: data, metadata: metadata)
        return if rejected.empty?

        note = rejected.map { |f| "Formula not applied: <code>#{ProtocolImport.escape(f)}</code>" }.join('<br>')
        emit_text(out, "<p>#{note}</p>")
      end

      def sanitise(html)
        # before the HTML parser sees it: far more markup than any text block may hold
        raise Refused, 'The document is too long to import.' if html.size > 4 * ::Constants::RICH_TEXT_MAX_LENGTH

        html = Sanitize.fragment(@images.finalize_html(html), SANITIZE).strip
        ProtocolImport.neutralise(html)
      rescue ::ArgumentError => e
        raise unless e.message.include?('depth')

        raise Refused, 'The document nests its formatting too deeply.'
      end

      def step_text_limit
        ENV['STEP_TEXT_MAX_LENGTH'].present? ? ENV['STEP_TEXT_MAX_LENGTH'].to_i : ::Constants::RICH_TEXT_MAX_LENGTH
      end

      # an image marker is shorter than the <img> tag that replaces it
      def checked(text, limit, place)
        size = text.size + (text.scan(@images.marker).size * 120)
        raise Refused, "Too long: #{place} has more than #{limit} characters." if size > limit

        text
      end
    end
  end
end
