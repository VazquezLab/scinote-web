# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Serves the add-on's built assets (notes.js / notes.css) and the editor font (FONT_FILES). The former Toast UI Notes JSON endpoints are
  # retired by the collaborative-Notes cutover: a tab opened before it gets 410 Gone and cannot read or write through them.
  class NotesController < ::ApplicationController
    ASSET_DIR = OpenbenchTaskLayout::Engine.root.join('vendor/assets/obt')
    ASSET_TYPES = { '.js' => 'text/javascript', '.css' => 'text/css', '.woff2' => 'font/woff2', '.txt' => 'text/plain; charset=utf-8' }.freeze
    ASSET_FILES = %w(bug.js heatmap.js uses.js vials.js notes.js notes.css notes-boot.js float-nav.js notes-molstar.js notes-cytoscape.js formula-ui.js
                     protocol_imports.js floor-map.js).freeze   # only the shipped files, by exact name
    # (notes-molstar.js / notes-cytoscape.js: the 3D-structure and network viewers, loaded by notes.js only on a click)
    # editor font (vendor/assets/obt/fonts/README.md): served name => path below ASSET_DIR
    FONT_FILES = %w(Regular Bold Italic BoldItalic).to_h do |f|
      ["MesloLGSNerdFontMono-#{f}.woff2", "fonts/MesloLGSNerdFontMono-#{f}.woff2"]
    end.freeze
    # the fonts' licenses and notices, served beside them (linked from each font response and from the @font-face style)
    FONT_NOTICE = 'MesloLGSNerdFontMono-LICENSE.txt'
    PUBLIC_FILES = FONT_FILES.merge(FONT_NOTICE => 'fonts/LICENSE').freeze

    # served font name => first 12 hex digits of its sha256 (the `?v=` of its URL), computed once per process, not per page render;
    # nil for a missing file (its URL then has no version and the asset action answers 404)
    def self.font_versions
      @font_versions ||= FONT_FILES.to_h do |name, file|
        path = ASSET_DIR.join(file)
        [name, path.file? ? Digest::SHA256.file(path).hexdigest[0, 12] : nil]
      end.freeze
    end
    GONE = { error: 'gone', message: 'Notes moved to the collaborative editor; reload the page' }.freeze

    # Rails refuses non-XHR GETs that return JavaScript (cross-origin <script> protection); the asset action serves static, non-secret
    # files, so a <script src> tag must be allowed.
    skip_after_action :verify_same_origin_request, only: :asset
    # The four font files and their notice (open-licensed, no data) are also served to signed-out visitors: shareable-link pages
    # (anonymous viewers) render their text and tables in the editor font. Same exact PUBLIC_FILES lookup as the file resolution
    # below; every other asset still requires sign-in. One combined condition on purpose: Rails ORs `only:` and `if:` on a skip
    # (either one alone would skip it).
    skip_before_action :authenticate_user!, if: -> { action_name == 'asset' && PUBLIC_FILES.key?(params[:file].to_s) }

    def show = render(json: GONE, status: :gone)
    def update = render(json: GONE, status: :gone)

    def asset
      name = params[:file].to_s
      file = ASSET_FILES.include?(name) ? name : PUBLIC_FILES[name]
      path = file && ASSET_DIR.join(file)
      return head :not_found unless path&.file?

      expires_in 1.hour, public: false
      response.headers['Link'] = %(<#{main_app.obt_asset_path(FONT_NOTICE)}>; rel="license") if FONT_FILES.key?(name)
      send_file path, type: ASSET_TYPES[File.extname(name)], disposition: 'inline'
    end
  end
end
