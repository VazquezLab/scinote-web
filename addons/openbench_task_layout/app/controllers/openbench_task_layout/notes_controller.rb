# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Serves the add-on's built assets (notes.js / notes.css). The former Toast UI Notes JSON endpoints are retired by the
  # collaborative-Notes cutover: a tab opened before it gets 410 Gone and cannot read or write through them.
  class NotesController < ::ApplicationController
    ASSET_DIR = OpenbenchTaskLayout::Engine.root.join('vendor/assets/obt')
    ASSET_TYPES = { '.js' => 'text/javascript', '.css' => 'text/css' }.freeze
    ASSET_FILES = %w(notes.js notes.css notes-boot.js float-nav.js).freeze   # only the shipped files, by exact name
    GONE = { error: 'gone', message: 'Notes moved to the collaborative editor; reload the page' }.freeze

    # Rails refuses non-XHR GETs that return JavaScript (cross-origin <script> protection); the asset action serves static, non-secret
    # files, so a <script src> tag must be allowed.
    skip_after_action :verify_same_origin_request, only: :asset

    def show = render(json: GONE, status: :gone)
    def update = render(json: GONE, status: :gone)

    def asset
      name = params[:file].to_s
      path = ASSET_DIR.join(name)
      return head :not_found unless ASSET_FILES.include?(name) && path.file?

      expires_in 1.hour, public: false
      send_file path, type: ASSET_TYPES[File.extname(name)], disposition: 'inline'
    end
  end
end
