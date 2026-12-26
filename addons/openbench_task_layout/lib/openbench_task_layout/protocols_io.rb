# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'loofah'
require_relative 'protocols_io_draft'
require_relative 'protocols_io_images'

module OpenbenchTaskLayout
  # protocols.io import (core's ProtocolImporters, on when PROTOCOLS_IO_ACCESS_TOKEN is set; deploy kit: PROTOCOLS_IO_ENABLED and
  # secrets/protocols_io_token), ported to protocols.io API v4 for the protocol detail. Installed from the engine's to_prepare
  # block (re-applied after every reload); core keeps the source key 'protocolsio/v3' everywhere. The only core file changed is the modal
  # script app/assets/javascripts/protocols/protocolsio.js (paging and error handling, see the README).
  # - Search / latest publications: core's v3 client (v4 has no public protocol search), with the shared response checker.
  # - Detail: GET https://www.protocols.io/api/v4/protocols/<numeric id>?content_format=json (V4Client; Draft.js rich text,
  #   the only format that carries table data), body capped while streaming. Normalized here into the hash core's
  #   ProtocolIntermediateObject builds from (V4Normalizer): rich text rendered by Draft::Renderer (inline tables, chips,
  #   boxes, figures), sanitized by sanitize_import, handed to core through two builder hooks (description[:obt_html]).
  #   Only a linear chain of steps is accepted; protocols with step cases (branches) are refused in this release.
  # - Images: copied into SciNote at create (protocols_io_images.rb): downloaded from the two file hosts only, validated like
  #   pasted images, bound to the new template's step texts / description as TinyMceAssets.
  # - Preview: rendered from the same v4 API data (the public /view/<uri>.html page is client-rendered now), cleaned to a
  #   strict allowlist (no scripts, styles, links, images), shown in a sandboxed iframe (Deface). Nothing is scraped.
  # - AttachmentsBuilder.generate (step files) never downloads: core opens every attachment URL of the CLIENT-SUBMITTED step JSON with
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
    INTEGER = /\A-?[0-9]{1,6}\z/
    MAX_DETAIL_BYTES = 10 * 1024 * 1024 # the v4 detail answer, enforced while reading
    DETAIL_DEADLINE = 30                # seconds for the whole detail read
    EXTRA_SECTIONS = [%w(before_start Before\ start), %w(guidelines Guidelines), %w(warning Warnings),
                      %w(disclaimer Disclaimer), %w(materials_text Materials), %w(protocol_references References),
                      %w(acknowledgements Acknowledgements), %w(ethics_statement Ethics\ statement),
                      %w(manuscript_citation Manuscript\ citation)].freeze

    def self.install!
      client = ::ProtocolImporters::ProtocolsIo::V3::ApiClient
      normalizer = ::ProtocolImporters::ProtocolsIo::V3::ProtocolNormalizer
      [[::ProtocolImporters::AttachmentsBuilder.singleton_class, :generate],
       [::ProtocolImporters::StepDescriptionBuilder.singleton_class, :generate],
       [::ProtocolImporters::ProtocolDescriptionBuilder.singleton_class, :generate],
       [::TinyMceAsset.singleton_class, :update_images], [client, :single_protocol],
       [client, :protocol_html_preview], [client, :check_for_response_errors], [client, :with_handle_network_errors],
       [normalizer, :normalize_protocol], [normalizer, :normalize_list], [::ExternalProtocolsController, :index],
       [::ExternalProtocolsController, :show], [::ExternalProtocolsController, :new],
       [::ExternalProtocolsController, :create]].each do |owner, name|
        next if owner.method_defined?(name, false) || owner.private_method_defined?(name, false)

        raise "openbench_task_layout: #{owner}##{name} is gone; review lib/openbench_task_layout/protocols_io.rb"
      end
      sb = ::ProtocolImporters::AttachmentsBuilder.singleton_class
      sb.prepend(NoDownloads) unless sb < NoDownloads
      [::ProtocolImporters::StepDescriptionBuilder, ::ProtocolImporters::ProtocolDescriptionBuilder].each do |builder|
        builder.singleton_class.prepend(RenderedHtml) unless builder.singleton_class < RenderedHtml
      end
      ::TinyMceAsset.singleton_class.prepend(Images::Bind) unless ::TinyMceAsset.singleton_class < Images::Bind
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
        ::ProtocolImporters::StepDescriptionBuilder.singleton_class < RenderedHtml &&
        ::ProtocolImporters::ProtocolDescriptionBuilder.singleton_class < RenderedHtml &&
        ::TinyMceAsset.singleton_class < Images::Bind && client.default_options[:follow_redirects] == false && client.default_options[:format] == :json &&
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

    # The v4 detail as [payload, ordered steps, normalized] for the preview: the same validation and rendering as the import,
    # so the preview never shows a protocol the import would refuse.
    def self.fetch_protocol(id)
      response = ::ProtocolImporters::ProtocolsIo::V3::ApiClient.new.single_protocol(id)
      payload = parse_json(response.body)['payload']
      normalized = normalize(payload, SITE)
      [payload, ordered_steps(payload), normalized]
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
      number.is_a?(String) && number.match?(/\A[0-9]{1,6}(\.[0-9]{1,6}){0,5}\z/) ? number : (index + 1).to_s
    end

    def self.step_name(step, index)
      section = text_of(step['section'])[0, 200] # with the label: at most ~250 characters (core allows 255)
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

    # The fields core's form posts, URL-encoded as jQuery's serialize sends them (line ends become CRLF), must stay below Rack's
    # 4 MiB urlencoded-parser limit: refused at conversion rather than offering a form the save would reject.
    MAX_FORM_BYTES = 3_670_016 # 3.5 MiB
    MAX_STEPS = 1000

    def self.form_bytes(*values)
      values.sum { |v| URI.encode_www_form_component(v.to_s.gsub(/\r?\n/, "\r\n")).bytesize }
    end

    # A rich-text field: a Draft.js document (JSON string) rendered to HTML; "" / null -> ''. Anything else is refused
    # (Draft::Renderer#render raises unexpected_format).
    def self.rich(renderer, value)
      return '' if value.nil? || (value.is_a?(String) && value.strip.empty?)

      renderer.render(value)
    end

    # Rendered HTML with visible content (text, an image, a table, a box).
    def self.content?(html)
      text_of(html).present? || html.to_s.match?(/<(img|table|figure)\b/i)
    end

    # D5: where the template comes from (also the CC BY attribution: title, authors, source, DOI, conversion notice).
    def self.provenance(payload, authors)
      title = text_of(payload['title']).presence || 'protocol'
      vuri = payload['version_uri']
      href = if vuri.is_a?(String) && vuri.match?(%r{\A[A-Za-z0-9._~-]{1,200}(/v[0-9]{1,4})?\z})
               "#{SITE}/view/#{vuri}"
             else
               safe_href(payload['url'])
             end
      h = ->(t) { Draft.h(t) }
      parts = [href ? %(<a href="#{h.call(href)}">#{h.call(title)}</a>) : h.call(title)]
      parts[0] += " by #{h.call(authors.join(', '))}" if authors.any?
      version = vuri.to_s[%r{/v([0-9]{1,4})\z}, 1]
      parts << "version v#{version}" if version
      doi = payload['doi'].to_s.strip.sub(%r{\A(https?://)?(dx\.)?doi\.org/}i, '')
      if doi.match?(%r{\A10\.[0-9]{4,9}/[A-Za-z0-9._;()/:-]{1,200}\z}) && (doi_href = safe_href("https://doi.org/#{doi}"))
        parts << %(DOI <a href="#{h.call(doi_href)}">#{h.call(doi)}</a>)
      end
      published = [payload['published_on'], payload['created_on']].find { |t| t.is_a?(Integer) && t.positive? }
      parts << "published #{Time.at(published).utc.to_date.iso8601}" if published
      "<p><em>Imported from protocols.io:</em> #{parts.join('; ')}. Converted automatically from protocols.io; formatting " \
        'differs and some components may be omitted; see the original for the authoritative text and its licence.</p>'
    end

    # v4 payload (content_format=json) -> core's normalized hash (see ProtocolIntermediateObject). Rich text is rendered from
    # Draft.js by Draft::Renderer and sanitized here; the HTML travels under description[:obt_html] (internal key, read by the
    # builder hooks). body '' keeps core's TablesBuilder away (tables stay inline, D1).
    def self.normalize(payload, uri)
      steps = ordered_steps(payload)
      raise error(:too_large, :NormalizerError) if steps.size > MAX_STEPS

      published = [payload['published_on'], payload['created_on']].find { |t| t.is_a?(Integer) && t.positive? }
      raise error(:invalid_date, :NormalizerError) unless published

      (%w(description) + EXTRA_SECTIONS.map(&:first)).each do |key|
        raise error(:unexpected_format, :NormalizerError) unless payload[key].nil? || payload[key].is_a?(String)
      end
      numbers = steps.each_with_index.to_h { |s, i| [s['guid'], step_label(s, i)] }
      renderer = Draft::Renderer.new(units: payload['units'], steps_by_guid: numbers)
      authors = Array(payload['authors']).filter_map { |a| text_safe(text_of(a['name'])).presence if a.is_a?(Hash) }
      description = +provenance(payload, authors)
      description << rich(renderer, payload['description'])
      EXTRA_SECTIONS.each do |key, title|
        body = rich(renderer, payload[key])
        description << "<h3>#{ERB::Util.html_escape(title)}</h3>#{body}" if content?(body)
      end
      materials = materials_lines(payload['materials'])
      if materials.any?
        description << '<h3>Materials list</h3><ul>'
        description << materials.map { |l| "<li>#{ERB::Util.html_escape(l.delete_prefix('• '))}</li>" }.join << '</ul>'
      end
      description = sanitize_import(description)
      built = steps.each_with_index.map do |s, i|
        raise error(:invalid_steps, :NormalizerError) unless s['step'].nil? || s['step'].is_a?(String)

        html = sanitize_import(rich(renderer, s['step']))
        raise error(:too_large, :NormalizerError) if html.size > Constants::RICH_TEXT_MAX_LENGTH

        { source_id: s['id'], name: text_safe(step_name(s, i)), attachments: [], position: i,
          description: { obt_html: html, body: '', components: [] } }
      end
      raise error(:too_large, :NormalizerError) if description.size > Constants::RICH_TEXT_MAX_LENGTH

      name = text_safe(text_of(payload['title']))
      steps_json = built.map { |st| { name: st[:name], description: st[:description][:obt_html], position: st[:position] } }.to_json
      raise error(:too_large, :NormalizerError) if form_bytes(steps_json, description, name, authors.join(', ')) > MAX_FORM_BYTES

      if renderer.unknown.any?
        Rails.logger.info("openbench_task_layout: protocols.io items not rendered: #{renderer.unknown.join(',').gsub(/[^a-z0-9_:,.-]/i, '?')[0, 500]}")
      end
      { protocol: {
        uri: uri, source: SOURCE, doi: payload['doi'], published_on: published, version: payload['version_id'],
        source_id: payload['id'], name: name, authors: authors.join(', '),
        description: { obt_html: description, body: '', image: nil, extra_content: [] },
        steps: built
      } }
    end

    # Upstream HTML re-serialized on its own (preview), so a stray closing tag cannot break out of the preview's structure.
    def self.balanced(html)
      return '' unless html.is_a?(String)

      Nokogiri::HTML5.fragment(html).to_html
    rescue ::ArgumentError
      ''
    end

    def self.text_node(doc, text)
      Nokogiri::XML::Text.new(text.to_s, doc)
    end

    # An image shown as text: "[alt]" or "[image]".
    def self.image_label(img)
      "[#{img['alt'].to_s.squish.presence || 'image'}]"
    end

    # A host as browsers compare it: lowercase, one trailing dot removed; percent-escaped or non-ASCII hosts are refused (nil).
    def self.normal_host(host)
      return nil unless host.is_a?(String) && host.present? && host.ascii_only? && !host.include?('%')

      host.downcase.delete_suffix('.')
    end

    # The one URL policy for every link (link, file, video, reagent, software, citation, provenance): http(s) with a host and no
    # userinfo; root-relative "/x" -> https://www.protocols.io/x; anything else -> nil (text only). URLs on protocols.io's file
    # hosts must carry no query and no fragment (a signed or credential-bearing asset URL is never persisted).
    def self.safe_href(url)
      return nil unless url.is_a?(String)

      url = url.strip
      return nil if url.empty? || url.match?(/[[:space:]<>"']/)

      url = "#{SITE}#{url}" if url.start_with?('/') && !url.start_with?('//')
      uri = URI.parse(url)
      return nil unless %w(http https).include?(uri.scheme&.downcase) && uri.userinfo.nil?

      host = normal_host(uri.host)
      return nil unless host
      return nil if IMAGE_HOSTS.include?(host) && (uri.query || uri.fragment)

      url
    rescue URI::Error
      nil
    end

    # Image sources: https on files.protocols.io / content.protocols.io, port 443, no userinfo, query or fragment.
    def self.image_src?(url)
      return false unless url.is_a?(String) && !url.strip.match?(/[[:space:]<>"']/)

      uri = URI.parse(url.strip)
      uri.is_a?(URI::HTTPS) && IMAGE_HOSTS.include?(normal_host(uri.host)) && uri.port == 443 && uri.userinfo.nil? &&
        uri.query.nil? && uri.fragment.nil?
    rescue URI::Error
      false
    end

    SIGNED_FILE_URL = %r{https?://(?:files|content)\.protocols\.io\.?(?::[0-9]+)?(?:/[^[:space:]<>"'?#]*)?[?#][^[:space:]<>"']*}i

    # Visible text / alt text / names: a signed file-host URL (core's auto_link would re-link it) becomes a neutral label, and
    # "data-mce-token=" is broken up (core's update_images scans the RAW stored string, text included, on every later save).
    def self.text_safe(text)
      text.to_s.gsub(SIGNED_FILE_URL, '[protocols.io file]').gsub(/(data-mce-token)=/i, '\\1 =')
    end

    INLINE = %w(a strong em u s sup sub code span b i).freeze
    FILE_LABEL = '[protocols.io file]'

    # Signed file-host URLs in visible text, also when inline formatting splits them: each text run (contiguous text through
    # inline elements; a line break or any other element ends it) is matched as one string and every matched range is
    # replaced by the label, spread over the nodes it covers. Byte offsets throughout: linear in the text.
    def self.redact_signed(frag)
      text_runs(frag).each do |nodes|
        text = nodes.map(&:content).join
        next unless text.match?(SIGNED_FILE_URL)

        ranges = []
        text.scan(SIGNED_FILE_URL) { ranges << Regexp.last_match.byteoffset(0) }
        pos = 0 # byte position of the current node's start in the run
        k = 0
        nodes.each do |node|
          content = node.content
          size = content.bytesize
          out = +''
          cursor = pos
          while cursor < pos + size
            k += 1 while k < ranges.size && cursor >= ranges[k][1]
            if k < ranges.size && cursor >= ranges[k][0] # inside a match: drop up to its end (label at its start)
              out << FILE_LABEL if cursor == ranges[k][0]
              cursor = [ranges[k][1], pos + size].min
            else
              stop = k < ranges.size ? [ranges[k][0], pos + size].min : pos + size
              out << content.byteslice(cursor - pos, stop - cursor)
              cursor = stop
            end
          end
          node.content = out.force_encoding(Encoding::UTF_8)
          pos += size
        end
      end
    end

    # runs of text nodes: contiguous text through inline elements; <br> and every other element end a run
    def self.text_runs(frag)
      runs = [[]]
      walk = lambda do |parent|
        parent.children.each do |child|
          if child.text?
            runs.last << child
          elsif child.element? && INLINE.include?(child.name)
            walk.call(child)
          else
            runs << []
            walk.call(child) if child.element?
            runs << []
          end
        end
      end
      walk.call(frag)
      runs.reject(&:empty?)
    end

    IMPORT_CSS = %w(text-align border-collapse background-color color border border-left border-radius padding margin
                    white-space).freeze
    IMPORT_CONFIG = Sanitize::Config.freeze_config(
      elements: %w(p br strong em u s sup sub code pre ul ol li h3 h4 h5 h6 blockquote hr table thead tbody tr th td figure
                   figcaption a img span div),
      attributes: { 'a' => %w(href), 'img' => %w(src alt width height), 'td' => %w(colspan rowspan style),
                    'th' => %w(colspan rowspan style), 'table' => %w(border style), 'p' => %w(style), 'ol' => %w(start),
                    'span' => %w(style title), 'div' => %w(style title) },
      css: { properties: IMPORT_CSS },
      remove_contents: %w(script style iframe object embed template noscript svg math)
    )

    def self.canonical_style(style)
      Sanitize::CSS.properties(style.to_s, properties: IMPORT_CSS).strip
    end

    # style attributes that may survive: the renderer's fixed chip / box / marker styles (span, div), text alignment (p, td,
    # th) and border-collapse (table), compared in Sanitize's canonical form
    def self.allowed_styles
      @allowed_styles ||= begin
        align = %w(left center right justify).map { |a| canonical_style("text-align: #{a}") }
        { 'span' => [Draft::CHIP, Draft::CHIP_NOWRAP, Draft::REAGENT, Draft::MARKER].map { |s| canonical_style(s) },
          'div' => Draft::BOXES.values.map { |_, s| canonical_style(s) },
          'p' => align, 'td' => align, 'th' => align, 'table' => [canonical_style('border-collapse: collapse;')] }
      end
    end

    # The import policy, for generated AND client-posted HTML: an allowlist that is a subset of core's display config, then the
    # URL policy on parsed href/src, fixed styles only, signed file-host URLs out of the text, images only from the file hosts.
    def self.sanitize_import(html)
      clean = Sanitize.fragment(html.to_s, IMPORT_CONFIG)
      frag = Nokogiri::HTML5.fragment(clean)
      doc = frag.document
      frag.css('[title]').each { |n| n['title'] = text_safe(n['title']) }
      frag.css('[style]').each do |node|
        style = canonical_style(node['style'])
        if allowed_styles.fetch(node.name, []).include?(style)
          node['style'] = style
        else
          node.remove_attribute('style')
        end
      end
      frag.css('a[href]').each do |a|
        href = safe_href(a['href'])
        href ? a['href'] = href : a.remove_attribute('href')
      end
      frag.css('img').each do |img|
        if image_src?(img['src'])
          img['alt'] = text_safe(img['alt']) if img['alt']
          %w(width height).each { |k| img.remove_attribute(k) unless img[k].to_s.match?(/\A[1-9][0-9]{0,3}\z/) }
        else
          img.replace(text_node(doc, image_label(img)))
        end
      end
      frag.css('ol[start]').each { |ol| ol.remove_attribute('start') unless ol['start'].match?(/\A-?[0-9]{1,6}\z/) }
      # text last, so the labels of refused images are covered too; URLs (also split by formatting) per text run first
      redact_signed(frag)
      frag.xpath('.//text()').each do |t|
        safe = text_safe(t.content)
        t.content = safe unless safe == t.content
      end
      frag.to_html
    rescue ::ArgumentError
      raise error(:unparsable_html, :NormalizerError)
    end

    # The preview HTML (cleaned) from the v4 payload, its ordered steps and the normalized hash: the same rendered HTML the
    # import uses, then cleaned by clean_preview (no images, links or styles).
    def self.render_preview(payload, steps, normalized)
      html = ApplicationController.render(partial: 'openbench_task_layout/protocols_io_preview',
                                          locals: { payload: payload, steps: steps, protocol: normalized[:protocol] })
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

    # The detail answer as the client and normalizer use it (HTTParty keeps no body when streaming).
    Detail = Struct.new(:code, :body, :request)
    DetailRequest = Struct.new(:last_uri)

    def self.clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    # GET with the client's options (token, timeouts, no redirects), body streamed and capped at MAX_DETAIL_BYTES and
    # DETAIL_DEADLINE while reading (Content-Length or not); bytes buffered, UTF-8 applied once by parse_json.
    def self.capped_get(client, url, query)
      buffer = String.new(encoding: Encoding::BINARY)
      started = clock
      response = client.send(:with_handle_network_errors) do
        client.class.get(url, query: query, stream_body: true) do |fragment|
          raise error(:too_large) if buffer.bytesize + fragment.to_s.bytesize > MAX_DETAIL_BYTES
          raise error(:timeout) if clock - started > DETAIL_DEADLINE

          buffer << fragment.to_s.b
        end
      end
      Detail.new(response.code, buffer, DetailRequest.new(response.request&.last_uri))
    end

    # Core's step / protocol description builders: a v4 normalization carries its rendered, sanitized HTML (obt_html); anything
    # else (core's own v3 path and specs) goes to core's templates.
    module RenderedHtml
      def generate(json)
        html = json.is_a?(Hash) && json[:description].is_a?(Hash) ? json[:description][:obt_html] : nil
        html.is_a?(String) ? html : super
      end
    end

    class InvalidImport < StandardError; end
    INVALID_IMPORT = 'This protocol is too large or malformed to import'

    # The posted import form (a browser can change every hidden field): protocol a Hash-like with String name / authors /
    # description; steps a JSON Array (<= MAX_STEPS) of Hashes with a String name (<= 255) and a String description
    # (<= core's RICH_TEXT_MAX_LENGTH). Returns [steps rebuilt as {name, position, description} only (position from the array
    # order; tables_attributes, attachments and anything else dropped), the protocol description], both through
    # sanitize_import. Raises InvalidImport.
    def self.validate_import!(protocol)
      raise InvalidImport unless protocol.respond_to?(:key?) && protocol.respond_to?(:[])

      raise InvalidImport unless protocol[:name].is_a?(String) && protocol[:steps].is_a?(String)
      %i(authors description).each { |k| raise InvalidImport unless protocol[k].nil? || protocol[k].is_a?(String) }
      raise InvalidImport if form_bytes(protocol[:steps], protocol[:description], protocol[:name], protocol[:authors]) > MAX_FORM_BYTES

      steps = begin
        JSON.parse(protocol[:steps])
      rescue JSON::ParserError
        raise InvalidImport
      end
      raise InvalidImport unless steps.is_a?(Array) && steps.size <= MAX_STEPS && steps.all?(Hash)

      rebuilt = steps.each_with_index.map do |st, i|
        name = st['name']
        text = st['description']
        raise InvalidImport unless name.is_a?(String) && name.size <= 255 && text.is_a?(String) &&
                                   text.size <= Constants::RICH_TEXT_MAX_LENGTH

        clean = sanitize_import(text)
        raise InvalidImport if clean.size > Constants::RICH_TEXT_MAX_LENGTH

        # posted positions are ignored (the form never reorders steps): the array order is the order
        { 'name' => text_safe(name), 'position' => i, 'description' => clean }
      end
      description = sanitize_import(protocol[:description].to_s)
      raise InvalidImport if description.size > Constants::RICH_TEXT_MAX_LENGTH

      [rebuilt, description]
    rescue ::ProtocolImporters::ProtocolsIo::V3::Error
      raise InvalidImport
    end

    module NoDownloads
      def generate(step_json, user: nil, team: nil)
        count = step_json[:attachments]&.size.to_i
        Rails.logger.info("openbench_task_layout: protocols.io import: #{count} step file(s) not downloaded") if count.positive?
        []
      end
    end

    # Defined on core's V3::ApiClient (see override): detail from v4, one response checker, class-only error logging, no public-page fetch.
    module V4Client
      def single_protocol(id)
        raise ProtocolsIo.error(:invalid_id, :ArgumentError) unless ProtocolsIo.valid_id?(id)

        response = ProtocolsIo.capped_get(self, format(API_V4_PROTOCOL, id.to_s), { content_format: 'json' })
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
      rescue ::ProtocolImporters::ProtocolsIo::V3::Error
        raise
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

        payload, steps, normalized = begin
          unless params[:protocol_source] == SOURCE && ProtocolsIo.valid_id?(params[:protocol_id])
            raise ::ArgumentError, 'Unsupported source or id'
          end

          ProtocolsIo.fetch_protocol(params[:protocol_id])
        rescue ::ArgumentError, ::ProtocolImporters::ProtocolsIo::V3::Error => e # rendering and cleaning below stay a 500
          Rails.logger.info("openbench_task_layout: protocols.io preview failed: #{e.class}")
          return render json: { errors: [protocol_html_preview: ProtocolsIo.message] }, status: :bad_request
        end
        render json: { protocol_source: SOURCE, protocol_id: params[:protocol_id].to_s, base_uri: SITE,
                       html: ProtocolsIo.render_preview(payload, steps, normalized) }
      end

      def new
        return render_403 unless can_read_team?(@team)
        unless ProtocolsIo.valid_id?(params[:protocol_client_id])
          return render json: { errors: { invalid_protocol_id: 'Invalid protocol id' } }, status: :bad_request
        end

        upstream_errors_as_bad_request { super }
        refuse_oversized_form
      end

      # The posted form is checked and rebuilt (validate_import!), then the conversion's images are copied (Images) and bound
      # to the new template inside core's import transaction; staged blobs left unattached are purged afterwards.
      def create
        params[:source] = SOURCE
        raise InvalidImport if request.raw_post.to_s.bytesize > MAX_FORM_BYTES # the whole posted form, as at `new`
        steps, description = ProtocolsIo.validate_import!(params[:protocol])
        allowed = Images.allowed_urls(params[:obt_pio_images], team_id: @team.id, user_id: current_user.id)
        staging = Images::Staging.new(team: @team)
        busy = !Images.phase { staging.stage!(steps, description, allowed) }
        if busy
          return render json: { validation_errors: { protocol: Images::BUSY } }, status: :too_many_requests
        end

        raise InvalidImport if staging.description.size > Constants::RICH_TEXT_MAX_LENGTH ||
                               steps.any? { |st| st['description'].size > Constants::RICH_TEXT_MAX_LENGTH }

        params[:protocol][:steps] = steps.to_json
        params[:protocol][:description] = staging.description
        params[:protocol][:name] = ProtocolsIo.text_safe(params[:protocol][:name])
        params[:protocol][:authors] = ProtocolsIo.text_safe(params[:protocol][:authors]) if params[:protocol][:authors]
        Images.with_staging(staging) { super }
        escape_success_message
      rescue InvalidImport
        render json: { validation_errors: { protocol: INVALID_IMPORT } }, status: :bad_request
      ensure
        staging&.cleanup!
      end

      private

      # core merges every permitted parameter into the protocols.io query: the team id stays here
      def index_params
        super.except(:team_id)
      end

      # core puts the template name (the title from protocols.io, or what the user typed) unescaped into a message shown as HTML
      def escape_success_message
        return unless response.status == 200 && response.media_type == 'application/json'

        body = JSON.parse(response.body)
        name = ERB::Util.html_escape(body.dig('protocol', 'name'))
        response.body = body.merge('message' => I18n.t('protocols.index.protocolsio.import.success_flash', name: name)).to_json
      end

      # The conversion's form as the browser will post it (every named field of the form, URL-encoded): above MAX_FORM_BYTES it
      # would be refused at save (Rack's 4 MiB limit), so the conversion is refused now with the same fixed message.
      def refuse_oversized_form
        return unless response.status == 200 && response.media_type == 'application/json'

        html = JSON.parse(response.body)['html'].to_s
        form = Nokogiri::HTML5.fragment(html).at_css('form')
        return unless form

        fields = form.css('input[name], textarea[name]').map { |f| [f['name'], f.name == 'textarea' ? f.text : f['value'].to_s] }
        size = fields.sum { |n, v| ProtocolsIo.form_bytes(n, v) + 2 }
        values = fields.to_h.transform_keys { |k| k.to_s[/\Aprotocol\[(\w+)\]\z/, 1]&.to_sym }
        valid = begin
          ProtocolsIo.validate_import!(values)
          true
        rescue InvalidImport
          false
        end
        return if valid && size <= MAX_FORM_BYTES

        response.status = 400
        response.body = { errors: { too_large: INVALID_IMPORT } }.to_json
      end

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
