# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'loofah'

module OpenbenchTaskLayout
  # protocols.io import (core's ProtocolImporters, on when PROTOCOLS_IO_ACCESS_TOKEN is set; deploy kit: PROTOCOLS_IO_ENABLED and
  # secrets/protocols_io_token), ported to protocols.io API v4 for the protocol detail. Installed from the engine's to_prepare
  # block (re-applied after every reload); core files are unchanged and keep the source key 'protocolsio/v3' everywhere.
  # - Search / latest publications: core's v3 client (v4 has no public protocol search), with the shared response checker.
  # - Detail: GET https://www.protocols.io/api/v4/protocols/<numeric id>?content_format=html (V4Client), normalized here into
  #   the hash core's ProtocolIntermediateObject builds from (V4Normalizer). Only a linear chain of steps is accepted;
  #   protocols with step cases (branches) are refused in this release.
  # - Preview: rendered from the same v4 API data (the public /view/<uri>.html page is client-rendered now), cleaned to a
  #   strict allowlist (no scripts, styles, links, images), shown in a sandboxed iframe (Deface). Nothing is scraped.
  # - AttachmentsBuilder.generate never downloads: core opens every attachment URL of the CLIENT-SUBMITTED step JSON with
  #   URI(url).open (any host, redirects followed), a server-side request forgery. Step files are not imported (form note).
  # - Ids: the numeric protocol id only (the card's data-id; a Deface override puts the same id in data-show-protocol-id).
  # - The API client never follows redirects (it carries the lab's bearer token), parses JSON only, and maps answers with one
  #   checker (3xx / 429 / 1266 / 1218 / 1219 / non-200 / status_code != 0) to core's typed errors with FIXED local messages;
  #   upstream text never reaches the user or the log. Core's public-page fetch (protocol_html_preview) is disabled.
  # - A protocol is used only if protocols.io marks it public (payload.public == true); private and missing look the same.
  # - index/show/new need read access to the team before the lab's token is used; create forces the only source there is.
  # CHECK ON EVERY SCINOTE UPGRADE: install! refuses to boot if a hooked core method disappears.
  module ProtocolsIo
    SOURCE = 'protocolsio/v3'
    SITE = 'https://www.protocols.io'
    API_V4_PROTOCOL = 'https://www.protocols.io/api/v4/protocols/%s'
    IMAGE_HOSTS = %w(files.protocols.io content.protocols.io).freeze
    ID_FORMAT = /\A[1-9][0-9]{0,11}\z/
    # The preview is for reading: these elements stay (others are unwrapped to their text), with these attributes only.
    PREVIEW_ELEMENTS = %w(h1 h2 h3 h4 h5 h6 p div span br hr b strong i em u s sub sup small blockquote pre code ul ol li dl dt dd
                          table thead tbody tfoot tr th td caption figure figcaption section article header footer).freeze
    PREVIEW_ATTRIBUTES = %w(colspan rowspan alt title start value).freeze
    MAX_TABLE_CELLS = 10_000
    INTEGER = /\A-?[0-9]{1,6}\z/
    BLOCKS = %w(p div li dt dd h1 h2 h3 h4 h5 h6 blockquote pre).freeze
    EXTRA_SECTIONS = [%w(before_start Before\ start), %w(guidelines Guidelines), %w(warning Warnings),
                      %w(disclaimer Disclaimer), %w(materials_text Materials)].freeze

    def self.install!
      client = ::ProtocolImporters::ProtocolsIo::V3::ApiClient
      normalizer = ::ProtocolImporters::ProtocolsIo::V3::ProtocolNormalizer
      [[::ProtocolImporters::AttachmentsBuilder.singleton_class, :generate],
       [::ProtocolImporters::TablesBuilder.singleton_class, :extract_tables_from_html_string], [client, :single_protocol],
       [client, :protocol_html_preview], [client, :check_for_response_errors], [client, :with_handle_network_errors],
       [normalizer, :normalize_protocol], [normalizer, :normalize_list], [::ExternalProtocolsController, :index],
       [::ExternalProtocolsController, :show], [::ExternalProtocolsController, :new],
       [::ExternalProtocolsController, :create]].each do |owner, name|
        next if owner.method_defined?(name, false) || owner.private_method_defined?(name, false)

        raise "openbench_task_layout: #{owner}##{name} is gone; review lib/openbench_task_layout/protocols_io.rb"
      end
      sb = ::ProtocolImporters::AttachmentsBuilder.singleton_class
      sb.prepend(NoDownloads) unless sb < NoDownloads
      tb = ::ProtocolImporters::TablesBuilder.singleton_class
      tb.prepend(PlainCells) unless tb < PlainCells
      client.follow_redirects(false)
      client.format(:json)
      override(client, V4Client)
      override(normalizer, V4Normalizer)
      ::ExternalProtocolsController.prepend(ControllerHook) unless ::ExternalProtocolsController < ControllerHook
    end

    # Defines the module's methods ON the core class (not a prepend: RSpec's any_instance, used by core's own specs, cannot
    # stub a method that lives in a prepended module). Core's original of each method stays callable as
    # ProtocolsIo.core(klass, name) (captured once per class object, so a reload or a second install! changes nothing).
    def self.override(klass, mod)
      originals = klass.instance_variable_get(:@obt_core_methods) || {}
      (mod.instance_methods(false) + mod.private_instance_methods(false)).each do |name|
        originals[name] ||= klass.instance_method(name)
        private = mod.private_method_defined?(name)
        klass.define_method(name, mod.instance_method(name))
        klass.send(:private, name) if private
      end
      klass.instance_variable_set(:@obt_core_methods, originals)
    end

    def self.core(klass, name)
      klass.instance_variable_get(:@obt_core_methods).fetch(name)
    end

    def self.overridden?(klass, mod)
      (mod.instance_methods(false) + mod.private_instance_methods(false)).all? do |name|
        klass.instance_method(name).source_location == mod.instance_method(name).source_location
      end
    end

    def self.installed?
      client = ::ProtocolImporters::ProtocolsIo::V3::ApiClient
      ::ProtocolImporters::AttachmentsBuilder.singleton_class < NoDownloads &&
        ::ProtocolImporters::TablesBuilder.singleton_class < PlainCells && client.default_options[:follow_redirects] == false && client.default_options[:format] == :json &&
        overridden?(client, V4Client) && overridden?(::ProtocolImporters::ProtocolsIo::V3::ProtocolNormalizer, V4Normalizer) &&
        ::ExternalProtocolsController < ControllerHook
    end

    def self.valid_id?(id)
      (id.is_a?(String) || id.is_a?(Integer)) && id.to_s.match?(ID_FORMAT)
    end

    def self.message
      I18n.t('protocol_importers.errors.cannot_import_protocol')
    end

    # Core's typed errors (its services rescue ProtocolImporters::ProtocolsIo::V3::Error), always with a fixed local message.
    def self.error(type, klass = :Error)
      ::ProtocolImporters::ProtocolsIo::V3.const_get(klass).new(type).exception(message)
    end

    # API bodies are UTF-8 JSON; HTTParty hands over BINARY when the answer names no charset.
    def self.parse_json(body)
      text = body.to_s.dup.force_encoding(Encoding::UTF_8)
      raise JSON::ParserError, 'not UTF-8' unless text.valid_encoding?

      JSON.parse(text)
    end

    # One checker for every protocols.io API answer (v3 lists and v4 detail). Returns the parsed JSON Hash. For the v4 detail
    # (detail: true) every refusal other than rate limit and token problems is the same api_response_error, so a private and a
    # nonexistent id cannot be told apart.
    def self.check_response!(response, detail: false)
      code = response.code.to_i
      raise error(:api_response_error) if code.between?(300, 399) # redirects are not followed (the bearer would go along)
      raise error(:rate_limited) if code == 429 # before parsing: the body need not be JSON

      body = begin
        parse_json(response.body)
      rescue JSON::ParserError
        Rails.logger.info('openbench_task_layout: protocols.io answer is not JSON')
        nil
      end
      raise error(:api_response_error) unless body.is_a?(Hash)

      case body['status_code']
      when 1 then raise(detail ? error(:api_response_error) : error(:missing_or_empty_parameters, :ArgumentError)) # v3: as core
      when 1266 then raise error(:rate_limited)
      when 1218 then raise error(:invalid_token, :UnauthorizedError)
      when 1219 then raise error(:token_expires, :UnauthorizedError)
      end
      raise error(:api_response_error) unless code == 200 && body['status_code'].is_a?(Integer) && body['status_code'].zero?

      body
    end

    # The v4 detail as [payload, ordered steps] for the preview: the same validation as the import (normalize runs and must
    # succeed), so the preview never shows a protocol the import would refuse.
    def self.fetch_protocol(id)
      response = ::ProtocolImporters::ProtocolsIo::V3::ApiClient.new.single_protocol(id)
      payload = parse_json(response.body)['payload']
      normalize(payload, SITE)
      [payload, ordered_steps(payload)]
    end

    # The steps of a v4 protocol in order: one root (previous_guid null), every other step names an existing predecessor, no
    # step has two successors, and the chain from the root reaches every step exactly once. Step cases are not supported.
    def self.ordered_steps(payload)
      steps = payload['steps']
      raise error(:no_steps, :NormalizerError) unless steps.is_a?(Array) && steps.any? && steps.all?(Hash)
      steps.each do |s|
        next if s['cases'].nil? || s['cases'] == []
        raise error(:unsupported_branches, :NormalizerError) if s['cases'].is_a?(Array)

        raise error(:invalid_steps, :NormalizerError) # an unexpected shape could hide branches
      end

      by_guid = {}
      steps.each do |s|
        guid = s['guid']
        raise error(:invalid_steps, :NormalizerError) unless guid.is_a?(String) && guid.present? && !by_guid.key?(guid)

        by_guid[guid] = s
      end
      roots = steps.select { |s| s.key?('previous_guid') && s['previous_guid'].nil? } # an explicit null only
      raise error(:invalid_steps, :NormalizerError) unless roots.size == 1

      successor = {}
      steps.each do |s|
        prev = s['previous_guid']
        next if roots.first.equal?(s)
        raise error(:invalid_steps, :NormalizerError) unless prev.is_a?(String) && by_guid.key?(prev) && !successor.key?(prev)

        successor[prev] = s
      end
      order = [roots.first]
      while (nxt = successor[order.last['guid']])
        raise error(:invalid_steps, :NormalizerError) if order.size >= steps.size

        order << nxt
      end
      raise error(:invalid_steps, :NormalizerError) unless order.size == steps.size

      order
    end

    def self.step_label(step, index)
      number = step['number']
      number.is_a?(String) && number.match?(/\A[0-9]+(\.[0-9]+){0,5}\z/) ? number : (index + 1).to_s
    end

    def self.step_name(step, index)
      section = text_of(step['section'])[0, 200]
      "Step #{step_label(step, index)}#{": #{section}" if section.present?}"
    end

    def self.text_of(html)
      return '' unless html.is_a?(String)

      Nokogiri::HTML5.fragment(html).text.squish
    rescue ::ArgumentError
      ''
    end

    # Structured materials (public items only) as escaped text lines: "• name — vendor, cat. sku".
    def self.materials_lines(materials)
      Array(materials).select { |m| m.is_a?(Hash) && m['is_public'] != false }.filter_map do |m|
        name = text_of(m['name'])
        next if name.blank?

        vendor = m['vendor'].is_a?(Hash) ? text_of(m['vendor']['name']) : ''
        sku = text_of(m['sku'])
        detail = [vendor.presence, ("cat. #{sku}" if sku.present?)].compact.join(', ')
        "• #{name}#{" — #{detail}" if detail.present?}"
      end
    end

    # v4 payload -> core's normalized hash (see ProtocolIntermediateObject). HTML is flattened for core's a/img/i/br allowlist.
    def self.normalize(payload, uri)
      steps = ordered_steps(payload)
      published = [payload['published_on'], payload['created_on']].find { |t| t.is_a?(Integer) && t.positive? }
      raise error(:invalid_date, :NormalizerError) unless published
      # rich-text fields are HTML strings or null; content_format=html was asked for, so Draft.js JSON (the API's default
      # format) or any other shape is refused rather than imported as text or silently dropped
      (%w(description) + EXTRA_SECTIONS.map(&:first)).each do |key|
        next if payload[key].nil?
        raise error(:unexpected_format, :NormalizerError) unless payload[key].is_a?(String) && !draft_json?(payload[key])
      end

      extra = EXTRA_SECTIONS.filter_map do |key, title|
        body = flatten_html(payload[key], tables: :text)
        { title: title, body: body } if content?(body)
      end
      materials = materials_lines(payload['materials'])
      extra << { title: 'Materials list', body: materials.map { |l| ERB::Util.html_escape(l) }.join('<br>') } if materials.any?
      authors = Array(payload['authors']).filter_map { |a| text_of(a['name']).presence if a.is_a?(Hash) }
      { protocol: {
        uri: uri, source: SOURCE, doi: payload['doi'], published_on: published, version: payload['version_id'],
        source_id: payload['id'], name: text_of(payload['title']), authors: authors.join(', '),
        description: { body: flatten_html(payload['description'], tables: :text), image: nil, extra_content: extra },
        steps: steps.each_with_index.map do |s, i|
          raise error(:invalid_steps, :NormalizerError) unless s['step'].is_a?(String)
          raise error(:unexpected_format, :NormalizerError) if draft_json?(s['step'])

          { source_id: s['id'], name: step_name(s, i), attachments: [], position: i,
            description: { body: flatten_html(s['step'], tables: :keep), components: [] } }
        end
      } }
    end

    # A Draft.js document serialized as JSON (what v4 sends unless content_format=html takes effect).
    def self.draft_json?(value)
      return false unless value.is_a?(String) && value.lstrip.start_with?('{')

      data = JSON.parse(value)
      data.is_a?(Hash) && (data.key?('blocks') || data.key?('entityMap'))
    rescue JSON::ParserError
      false
    end

    # Upstream HTML re-serialized on its own, so a stray closing tag cannot break out of the preview's structure.
    def self.balanced(html)
      return '' unless html.is_a?(String)

      Nokogiri::HTML5.fragment(html).to_html
    rescue ::ArgumentError
      ''
    end

    # Text or an image: an image-only section is content too.
    def self.content?(html)
      text_of(html).present? || html.to_s.match?(/<img\b/i)
    end

    def self.text_node(doc, text)
      Nokogiri::XML::Text.new(text.to_s, doc)
    end

    # An image shown as text: "[alt]" or "[image]".
    def self.image_label(img)
      "[#{img['alt'].to_s.squish.presence || 'image'}]"
    end

    def self.absolute_href(href)
      href = href.to_s.strip
      return nil if href.empty?
      return "#{SITE}#{href}" if href.start_with?('/') && !href.start_with?('//')

      uri = URI.parse(href)
      %w(http https).include?(uri.scheme&.downcase) && uri.host.present? ? href : nil # "https:x" would be relative
    rescue URI::Error
      nil
    end

    # For import: core keeps only a/img/i/br (as text otherwise), so structure is made explicit before that: list markers,
    # line breaks after blocks, ^/_ for sup/sub, images only from protocols.io's file hosts, absolute links only. Step tables
    # (:keep) stay tables for core's TablesBuilder; protocol-level tables (:text) become "a | b" rows.
    def self.flatten_html(html, tables:)
      return '' unless html.is_a?(String) && html.strip.present?

      frag = begin
        Nokogiri::HTML5.fragment(html)
      rescue ::ArgumentError # beyond the parser's tree-depth/attribute limits: refuse rather than drop the content
        raise error(:unparsable_html, :NormalizerError)
      end
      doc = frag.document
      frag.css('sup').each { |n| n.replace(text_node(doc, "^#{n.text}")) }
      frag.css('sub').each { |n| n.replace(text_node(doc, "_#{n.text}")) }
      frag.css('img').each { |n| n.replace(text_node(doc, image_label(n))) unless image_url?(n['src'].to_s) }
      frag.css('a').each do |n|
        href = absolute_href(n['href'])
        href ? n['href'] = href : n.remove_attribute('href')
      end
      frag.css('ol').each do |ol|
        items = ol.xpath('./li')
        step = ol.key?('reversed') ? -1 : 1
        number = if ol['start'].to_s.match?(INTEGER) then ol['start'].to_i
                 elsif step.negative? then items.size
                 else 1
                 end
        items.each do |li|
          number = li['value'].to_i if li['value'].to_s.match?(INTEGER)
          li.prepend_child(text_node(doc, "#{number}. "))
          number += step
        end
      end
      # a list nested in an item starts on its own line
      frag.css('li > ol, li > ul').each { |list| list.add_previous_sibling(Nokogiri::XML::Node.new('br', doc)) }
      frag.css('ul').each { |ul| ul.xpath('./li').each { |li| li.prepend_child(text_node(doc, '• ')) } }
      # preformatted text keeps its lines (core strips <pre>)
      frag.css('pre').each do |pre|
        pre.xpath('.//text()').each do |node|
          next unless node.text.include?("\n")

          # leading spaces become no-break spaces, so indentation survives outside <pre>
          parts = node.text.split("\n", -1).map { |line| line.sub(/\A[ \t]+/) { |ws| "\u00a0" * ws.gsub("\t", '    ').size } }
          parts.each_with_index do |part, i|
            node.add_previous_sibling(Nokogiri::XML::Node.new('br', doc)) if i.positive?
            node.add_previous_sibling(text_node(doc, part))
          end
          node.remove
        end
      end
      frag.css('td, th').each do |cell|
        cell.css('br').each { |b| b.replace(text_node(doc, ' ')) }
        cell.css(BLOCKS.join(',')).each { |b| b.add_next_sibling(text_node(doc, ' ')) }
        cell.css('img').each { |img| img.replace(text_node(doc, image_label(img))) } # cells keep text only
        cell.css('a[href]').each { |a| a.add_next_sibling(text_node(doc, " (#{a['href']})")) } # (already made absolute above)
      end
      frag.css('table').each do |table|
        next unless table.parent # inside a table already replaced

        grid = table_grid(table)
        caption = table.xpath('./caption').map { |c| c.text.squish }.reject(&:blank?).join(' ')
        if caption.present? # the caption stays as a line of text before the table
          table.add_previous_sibling(text_node(doc, caption))
          table.add_previous_sibling(Nokogiri::XML::Node.new('br', doc))
        end
        if tables == :text
          holder = Nokogiri::HTML5.fragment('')
          grid.map { |row| row.join(' | ') }.reject { |r| r.delete('|').blank? }.each do |r|
            holder.add_child(text_node(doc, r))
            holder.add_child(Nokogiri::XML::Node.new('br', doc))
          end
          table.replace(holder)
        else
          table.replace(plain_table(grid, doc))
        end
      end
      frag.css(BLOCKS.join(',')).each do |b|
        next if b.ancestors('table').any?

        b.add_next_sibling(Nokogiri::XML::Node.new('br', doc))
      end
      frag.to_html
    end

    # A table's cell texts as a rectangular grid: rowspan/colspan are expanded (the spanning text repeated in every covered
    # position), so each value stays under its column. HTML's own limits apply (colspan <= 1000, rowspan <= 65534); a table
    # that would exceed MAX_TABLE_CELLS is refused before anything is allocated for it.
    def self.table_grid(table)
      rows = table.xpath('./tr|./thead/tr|./tbody/tr|./tfoot/tr')
      # rowspan="0" spans to the end of the row's group (thead/tbody/tfoot or the table itself)
      group_end = rows.each_with_index.map { |tr, r| r + rows[r..].take_while { |x| x.parent == tr.parent }.size }
      down_of = lambda do |cell, r|
        cell['rowspan'].to_s.strip == '0' ? group_end[r] - r : [span(cell['rowspan'], 65_534), rows.size - r].min
      end
      # the effective size, counted before anything is allocated
      cells = rows.each_with_index.sum { |tr, r| tr.xpath('./td|./th').sum { |c| span(c['colspan'], 1000) * down_of.call(c, r) } }
      raise error(:table_too_large, :NormalizerError) if cells > MAX_TABLE_CELLS

      grid = Array.new(rows.size) { [] }
      rows.each_with_index do |tr, r|
        col = 0
        tr.xpath('./td|./th').each do |cell|
          col += 1 while grid[r][col]
          text = cell.text.squish
          down = down_of.call(cell, r)
          across = span(cell['colspan'], 1000)
          down.times { |dr| across.times { |dc| grid[r + dr][col + dc] = text } }
          col += across
        end
      end
      width = grid.map(&:size).max.to_i
      raise error(:table_too_large, :NormalizerError) if width * grid.size > MAX_TABLE_CELLS

      grid.map { |row| Array.new(width) { |i| row[i].to_s } }
    end

    # A span attribute as HTML parses it (a positive integer; 0 or junk means 1), clamped to HTML's own maximum.
    def self.span(value, max)
      value.to_s.strip.match?(/\A[0-9]{1,9}\z/) ? value.to_i.clamp(1, max) : 1
    end

    # Core's TablesBuilder reads only td text and always drops the first row and the first column (v3's labelled grids): the
    # grid becomes a plain td table with an empty first row and first column, so no data is dropped.
    def self.plain_table(grid, doc)
      table = Nokogiri::XML::Node.new('table', doc)
      ([Array.new(grid.first.to_a.size, '')] + grid).each do |row|
        tr = Nokogiri::XML::Node.new('tr', doc)
        ([''] + row).each do |value|
          td = Nokogiri::XML::Node.new('td', doc)
          td.add_child(text_node(doc, value))
          tr.add_child(td)
        end
        table.add_child(tr)
      end
      table
    end

    def self.image_url?(url)
      uri = URI.parse(url.strip)
      uri.is_a?(URI::HTTPS) && IMAGE_HOSTS.include?(uri.host&.downcase) && uri.userinfo.nil? && uri.port == 443
    rescue URI::Error
      false
    end

    # The preview HTML (cleaned) from the v4 payload and its ordered steps: rendered from the raw API HTML (lists keep their
    # own numbering), then cleaned by clean_preview.
    def self.render_preview(payload, steps)
      materials = materials_lines(payload['materials'])
      html = ApplicationController.render(partial: 'openbench_task_layout/protocols_io_preview',
                                          locals: { payload: payload, steps: steps, materials: materials })
      clean_preview(html)
    end

    # Cleans HTML for the preview: Loofah's prune (drops script, style, iframe, ... with their content), images replaced by
    # "[alt]" text, then a strict allowlist: other elements are unwrapped, attributes removed as nodes (namespaced
    # ones too). The result loads nothing: no images, links, styles or scripts.
    def self.clean_preview(html)
      fragment = begin
        Loofah.html5_fragment(html.to_s)
      rescue ::ArgumentError # the parser refuses input beyond its tree-depth/attribute limits: nothing to preview
        return ''
      end
      doc = fragment.document
      fragment.css('picture').each { |pic| pic.replace(pic.at_css('img') || '') }
      fragment.css('img').each { |img| img.replace(text_node(doc, image_label(img))) }
      # Loofah drops `reversed`: a reversed list gets explicit item numbers instead
      fragment.css('ol[reversed]').each do |ol|
        items = ol.xpath('./li')
        number = ol['start'].to_s.match?(INTEGER) ? ol['start'].to_i : items.size
        items.each do |li|
          number = li['value'].to_i if li['value'].to_s.match?(INTEGER)
          li['value'] = number.to_s
          number -= 1
        end
      end
      fragment.scrub!(:prune)
      fragment.css('*').reverse_each do |node|
        unless PREVIEW_ELEMENTS.include?(node.name)
          node.replace(node.children)
          next
        end
        node.attribute_nodes.each do |attr|
          attr.remove unless PREVIEW_ATTRIBUTES.include?(attr.name) && attr.namespace.nil?
        end
      end
      fragment.to_s
    end

    module NoDownloads
      def generate(step_json, user: nil, team: nil)
        count = step_json[:attachments]&.size.to_i
        Rails.logger.info("openbench_task_layout: protocols.io import: #{count} step file(s) not downloaded") if count.positive?
        []
      end
    end

    # Core's TablesBuilder stores strip_tags(cell.inner_html): serialized HTML, so "pH < 7" would be saved as "pH &lt; 7".
    # Cell values are plain text: entities are decoded (only the protocols.io importer uses TablesBuilder).
    module PlainCells
      def extract_tables_from_html_string(*args)
        super.each do |table|
          contents = JSON.parse(table.contents)
          contents['data'] = contents['data'].map { |row| row.map { |cell| cell.is_a?(String) ? CGI.unescapeHTML(cell) : cell } }
          table.contents = contents.to_json
        end
      end
    end

    # Defined on core's V3::ApiClient (see override): detail from v4, one response checker, class-only error logging, no public-page fetch.
    module V4Client
      def single_protocol(id)
        raise ProtocolsIo.error(:invalid_id, :ArgumentError) unless ProtocolsIo.valid_id?(id)

        response = with_handle_network_errors do
          self.class.get(format(API_V4_PROTOCOL, id.to_s), query: { content_format: 'html' })
        end
        body = ProtocolsIo.check_response!(response, detail: true)
        payload = body['payload']
        # private and nonexistent look the same to the user (no oracle for private records the token can read); the answer
        # must be the protocol that was asked for
        unless payload.is_a?(Hash) && payload['public'] == true && payload['id'].is_a?(Integer) && payload['id'].to_s == id.to_s
          raise ProtocolsIo.error(:api_response_error)
        end

        response
      end

      def protocol_html_preview(_uri)
        raise ProtocolsIo.error(:not_supported) # the add-on's preview is built from API data (ControllerHook#show)
      end

      private

      def check_for_response_errors(response)
        ProtocolsIo.check_response!(response)
        response
      end

      def with_handle_network_errors
        yield
      rescue StandardError => e
        Rails.logger.error("openbench_task_layout: protocols.io request failed: #{e.class}")
        raise ProtocolsIo.error(e.class, :NetworkError)
      end
    end

    # Defined on core's V3::ProtocolNormalizer (see override): v4 bodies (payload key) normalized here, anything else by core's
    # v3 code; fixed messages on every error.
    module V4Normalizer
      def normalize_protocol(client_data)
        data = begin
          ProtocolsIo.parse_json(client_data.body) if client_data.respond_to?(:body)
        rescue StandardError
          nil
        end
        # not a v4 body (core's own v3 specs feed v3 data): core's normalizer
        unless data.is_a?(Hash) && data.key?('payload')
          return ProtocolsIo.core(::ProtocolImporters::ProtocolsIo::V3::ProtocolNormalizer, :normalize_protocol)
                            .bind_call(self, client_data)
        end


        ProtocolsIo.normalize(data['payload'], client_data.request.last_uri.to_s)
      rescue ::ProtocolImporters::ProtocolsIo::V3::Error => e
        raise ProtocolsIo.error(e.error_type, e.class.name.demodulize.to_sym)
      rescue StandardError => e
        Rails.logger.error("openbench_task_layout: protocols.io detail not usable: #{e.class}")
        raise ProtocolsIo.error(e.class.to_s.downcase.to_sym, :NormalizerError)
      end

      def normalize_list(client_data)
        ProtocolsIo.core(::ProtocolImporters::ProtocolsIo::V3::ProtocolNormalizer, :normalize_list).bind_call(self, client_data)
      rescue ::ProtocolImporters::ProtocolsIo::V3::Error => e
        raise ProtocolsIo.error(e.error_type, e.class.name.demodulize.to_sym)
      end
    end

    module ControllerHook
      def index
        return render_403 unless can_read_team?(@team)

        upstream_errors_as_bad_request { super }
      end

      # Same JSON as core's show, but the HTML is rendered from the v4 API data (by the card's numeric id) and cleaned.
      def show
        return render_403 unless can_read_team?(@team)

        payload, steps = begin
          unless params[:protocol_source] == SOURCE && ProtocolsIo.valid_id?(params[:protocol_id])
            raise ::ArgumentError, 'Unsupported source or id'
          end

          ProtocolsIo.fetch_protocol(params[:protocol_id])
        rescue ::ArgumentError, ::ProtocolImporters::ProtocolsIo::V3::Error => e # rendering and cleaning below stay a 500
          Rails.logger.info("openbench_task_layout: protocols.io preview failed: #{e.class}")
          return render json: { errors: [protocol_html_preview: ProtocolsIo.message] }, status: :bad_request
        end
        render json: { protocol_source: SOURCE, protocol_id: params[:protocol_id].to_s, base_uri: SITE,
                       html: ProtocolsIo.render_preview(payload, steps) }
      end

      def new
        return render_403 unless can_read_team?(@team)
        unless ProtocolsIo.valid_id?(params[:protocol_client_id])
          return render json: { errors: { invalid_protocol_id: 'Invalid protocol id' } }, status: :bad_request
        end

        upstream_errors_as_bad_request { super }
      end

      def create
        params[:source] = SOURCE
        super
      end

      private

      # Core's v3 list path can still raise outside its typed errors on an odd answer; answer like the services' own errors
      # (400 JSON) instead of HTTP 500.
      def upstream_errors_as_bad_request
        yield
      rescue NoMethodError, TypeError, JSON::ParserError, HTTParty::Error => e
        # only failures raised inside core's protocols.io client/normalizer; anything else (e.g. a template defect) stays a 500
        raise if performed? || e.backtrace_locations.to_a.none? { |l| l.path.to_s.include?('/protocol_importers/protocols_io/') }

        Rails.logger.error("openbench_task_layout: protocols.io API answer not usable: #{e.class}")
        render json: { errors: { api_response_error: ProtocolsIo.message } }, status: :bad_request
      end
    end
  end
end
