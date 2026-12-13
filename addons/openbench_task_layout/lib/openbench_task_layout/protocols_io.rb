# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'loofah'

module OpenbenchTaskLayout
  # protocols.io import (core's ProtocolImporters, on when PROTOCOLS_IO_ACCESS_TOKEN is set; deploy kit: PROTOCOLS_IO_ENABLED and
  # secrets/protocols_io_token). Hardening installed from the engine's to_prepare block (re-applied after every reload):
  # - AttachmentsBuilder.generate never downloads: core opens every attachment URL of the CLIENT-SUBMITTED step JSON with
  #   URI(url).open (any http/https/ftp host, redirects followed) and stores the body as a step file the user can download, a
  #   server-side request forgery. Step files are not imported; the import form says so (Deface override app/overrides/protocols/protocols_io.rb).
  # - The protocol id (detail; v3 accepts the numeric id or the uri) and uri (preview) may only contain letters, digits and
  #   dashes, so a client-chosen value cannot change the request path or add a query (checked in the controller actions).
  # - The public preview page is fetched WITHOUT the token, without redirects, and only HTTP 200 text/html is used; its HTML is
  #   pruned before core's jQuery writes it into the (sandboxed) preview iframe: no scripts, styles, links or event handlers,
  #   images only from protocols.io's file hosts, so nothing in it can run or make the browser call SciNote.
  # - The API client never follows redirects (it carries the lab's bearer token, which HTTParty would forward to another host);
  #   on a redirect (or any non-JSON answer) search and detail answer 400 JSON, nothing else is requested.
  # - A single protocol is used only if protocols.io marks it public (PublicOnly); the preview never carries the token.
  # - ExternalProtocolsController#create uses the only source there is ('protocolsio/v3'), so the import activity and the
  #   requested team-wide access are never skipped by a client-chosen value.
  # CHECK ON EVERY SCINOTE UPGRADE: install! refuses to boot if a hooked core method disappears.
  module ProtocolsIo
    SOURCE = 'protocolsio/v3'
    PREVIEW_URL = 'https://www.protocols.io/view/%s.html'
    IMAGE_HOSTS = %w(files.protocols.io content.protocols.io).freeze
    # The preview is for reading: these elements stay (others are unwrapped to their text), with these attributes only.
    PREVIEW_ELEMENTS = %w(h1 h2 h3 h4 h5 h6 p div span br hr b strong i em u s sub sup small blockquote pre code ul ol li dl dt dd
                          table thead tbody tfoot tr th td caption figure figcaption section article header footer img a).freeze
    PREVIEW_ATTRIBUTES = %w(class colspan rowspan alt title).freeze
    URI_FORMAT = /\A[A-Za-z0-9-]+\z/

    Preview = Struct.new(:request, :body)

    def self.install!
      [[::ProtocolImporters::AttachmentsBuilder.singleton_class, :generate], [::ExternalProtocolsController, :index],
       [::ExternalProtocolsController, :show], [::ExternalProtocolsController, :new],
       [::ExternalProtocolsController, :create]].each do |owner, name|
        next if owner.method_defined?(name, false)

        raise "openbench_task_layout: #{owner}##{name} is gone; review lib/openbench_task_layout/protocols_io.rb"
      end
      sb = ::ProtocolImporters::AttachmentsBuilder.singleton_class
      sb.prepend(NoDownloads) unless sb < NoDownloads
      client = ::ProtocolImporters::ProtocolsIo::V3::ApiClient
      client.follow_redirects(false)
      client.singleton_class.prepend(PublicOnly) unless client.singleton_class < PublicOnly
      ::ExternalProtocolsController.prepend(ControllerHook) unless ::ExternalProtocolsController < ControllerHook
    end

    def self.installed?
      ::ProtocolImporters::AttachmentsBuilder.singleton_class < NoDownloads &&
        ::ProtocolImporters::ProtocolsIo::V3::ApiClient.default_options[:follow_redirects] == false &&
        ::ProtocolImporters::ProtocolsIo::V3::ApiClient.singleton_class < PublicOnly &&
        ::ExternalProtocolsController < ControllerHook
    end

    # Returns the cleaned HTML of a protocols.io page (see the module comment): Loofah's prune (drops script, style, iframe, ...
    # with their content), then a strict allowlist: other elements are unwrapped, attributes are removed as nodes (namespaced ones
    # too), and only <img> keeps a src, if it is on protocols.io's file hosts.
    def self.clean_preview(html)
      fragment = begin
        Loofah.html5_fragment(html.to_s)
      rescue ::ArgumentError # the parser refuses input beyond its tree-depth/attribute limits: nothing to preview
        return ''
      end
      # protocols.io wraps figures as <picture><source><img></picture>; Loofah's prune would drop <picture> with its <img>
      fragment.css('picture').each { |pic| pic.replace(pic.at_css('img') || '') }
      fragment.scrub!(:prune)
      fragment.css('*').reverse_each do |node|
        unless PREVIEW_ELEMENTS.include?(node.name)
          node.replace(node.children)
          next
        end
        node.attribute_nodes.each do |attr|
          keep = PREVIEW_ATTRIBUTES.include?(attr.name) && attr.namespace.nil? ||
                 (node.name == 'img' && attr.name == 'src' && attr.namespace.nil? && image_url?(attr.value))
          attr.remove unless keep
        end
      end
      fragment.to_s
    end

    def self.image_url?(url)
      uri = URI.parse(url.strip)
      uri.is_a?(URI::HTTPS) && IMAGE_HOSTS.include?(uri.host&.downcase) && uri.userinfo.nil? && uri.port == 443
    rescue URI::Error
      false
    end

    module NoDownloads
      def generate(step_json, user: nil, team: nil)
        count = step_json[:attachments]&.size.to_i
        Rails.logger.info("openbench_task_layout: protocols.io import: #{count} step file(s) not downloaded") if count.positive?
        []
      end
    end

    # Class-level GET of the API client (instance methods stay unprepended: core's specs stub them with any_instance): a single
    # protocol is used only if protocols.io marks it public. The token can also read its account's private protocols, and the id
    # comes from the browser. Raised inside core's network-error wrapper, so the user sees core's "cannot import" error.
    module PublicOnly
      def get(path, options = {}, &block)
        response = super
        if path.to_s.match?(%r{\A/?protocols/[^/]+\z})
          body = response.parsed_response
          if body.is_a?(Hash) && body['status_code'].to_i.zero? && ![1, true].include?(body.dig('protocol', 'public'))
            raise ::ProtocolImporters::ProtocolsIo::V3::UnauthorizedError.new(:not_public), 'Not a public protocol'
          end
        end
        response
      end
    end

    # The public protocols.io page of a protocol, without the token and without redirects; only HTTP 200 text/html is used.
    def self.fetch_page(uri)
      raise ::ArgumentError, 'Invalid protocol uri' unless uri.to_s.match?(URI_FORMAT)

      response = HTTParty.get(format(PREVIEW_URL, uri), follow_redirects: false, timeout: 10)
      unless response.code == 200 && response.headers['content-type'].to_s.split(';').first.to_s.strip.casecmp?('text/html')
        raise "protocols.io preview: HTTP #{response.code}"
      end

      response
    end

    # The page cleaned for the preview (used by the shipped check).
    def self.fetch_preview(uri)
      response = fetch_page(uri)
      Preview.new(response.request, clean_preview(response.body))
    end

    module ControllerHook
      # Same JSON as core's show, from fetch_preview (core's client would send the bearer to the public page and follow redirects).
      def show
        page = begin
          raise ::ArgumentError, 'Unsupported source' unless params[:protocol_source] == SOURCE

          ProtocolsIo.fetch_page(params[:protocol_id])
        rescue StandardError => e # only the source check and the upstream fetch: cleaning and rendering below stay a 500
          Rails.logger.info("openbench_task_layout: protocols.io preview failed: #{e.class}")
          return render json: { errors: [protocol_html_preview: I18n.t('protocol_importers.errors.cannot_import_protocol')] },
                        status: :bad_request
        end
        base_uri = URI.parse(page.request.last_uri.to_s)
        render json: { protocol_source: params[:protocol_source], protocol_id: params[:protocol_id],
                       base_uri: "#{base_uri.scheme}://#{base_uri.host}", html: ProtocolsIo.clean_preview(page.body) }
      end

      def index
        upstream_errors_as_bad_request { super }
      end

      def new
        if params[:protocol_client_id].present? && !params[:protocol_client_id].to_s.match?(URI_FORMAT)
          return render json: { errors: { invalid_protocol_id: 'Invalid protocol id' } }, status: :bad_request
        end

        upstream_errors_as_bad_request { super }
      end

      def create
        params[:source] = SOURCE
        super
      end

      private

      # A non-JSON answer from the API (e.g. a redirect, which is not followed) makes core's response check raise outside its
      # client errors; answer like the services' own errors (400 JSON) instead of HTTP 500.
      def upstream_errors_as_bad_request
        yield
      rescue NoMethodError, TypeError, JSON::ParserError, HTTParty::Error => e
        # only failures raised inside core's protocols.io client/normalizer; anything else (e.g. a template defect) stays a 500
        raise if performed? || e.backtrace_locations.to_a.none? { |l| l.path.to_s.include?('/protocol_importers/protocols_io/') }

        Rails.logger.error("openbench_task_layout: protocols.io API answer not usable: #{e.class}")
        render json: { errors: { api_response_error: I18n.t('protocol_importers.errors.cannot_import_protocol') } },
               status: :bad_request
      end
    end
  end
end
