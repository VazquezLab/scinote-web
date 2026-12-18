# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Resolves SciNote image tokens (TinyMceAsset, Base62 id) for the collaborative Notes editor and its version viewer.
  # Bound to a task: only images OWNED BY THAT TASK resolve (the same scope core's TinyMceAsset.generate_url uses); anything else -> null
  # (the client shows an "image unavailable" placeholder). The returned paths never enter the shared document, versions or exports.
  class ImagesController < ::ApplicationController
    MAX_TOKENS = 200
    TOKEN = /\A[0-9a-zA-Z]{1,16}\z/

    before_action :load_task
    before_action :check_access
    before_action { response.headers['Cache-Control'] = 'no-store' }

    def resolve
      tokens = Array(params[:tokens]).map(&:to_s).select { |t| t.match?(TOKEN) }.uniq
      return render(json: { error: 'too many tokens' }, status: :unprocessable_entity) if tokens.size > MAX_TOKENS

      ids = tokens.to_h { |t| [t, (Base62.decode(t) rescue nil)] }
      assets = @task.tiny_mce_assets.where(id: ids.values.compact).index_by(&:id)
      images = ids.to_h do |token, id|
        asset = assets[id]
        [token, asset&.image&.attached? ? NoteRenderer.image_path(asset.image, task: @task, token: token) : nil]   # TIFF: PNG preview; SVG: #svg
      end
      render json: { images: images }
    end

    # A task SVG image, sanitized (SvgSanitizer) and served for <img> only. Second layer for a direct visit (top-level navigation, where an
    # SVG's script would run): CSP `sandbox` without allowances (opaque origin, no scripts) and `default-src 'none'` (no loads). Anything
    # wrong (not this task's SVG, too large - checked before and during the read -, not sanitizable) -> 404, i.e. the placeholder.
    SVG_TYPE = 'image/svg+xml'
    SVG_CSP = "sandbox; default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'"

    def svg
      token = params[:token].to_s
      id = token.match?(TOKEN) ? (Base62.decode(token) rescue nil) : nil
      blob = id && @task.tiny_mce_assets.find_by(id: id)&.image&.blob
      return head(:not_found) unless blob&.content_type == SVG_TYPE && blob.byte_size.to_i.between?(1, SvgSanitizer::MAX_BYTES)

      bytes = blob.service.download_chunk(blob.key, 0..SvgSanitizer::MAX_BYTES)   # at most MAX_BYTES + 1 bytes, whatever the metadata says
      return head(:not_found) if bytes.blank? || bytes.bytesize > SvgSanitizer::MAX_BYTES

      svg = SvgSanitizer.call(bytes)
      response.headers['Content-Security-Policy'] = SVG_CSP
      response.headers['X-Content-Type-Options'] = 'nosniff'
      response.headers['Cache-Control'] = 'private, no-store'
      response.headers['Cross-Origin-Resource-Policy'] = 'same-origin'
      response.headers['Referrer-Policy'] = 'no-referrer'
      send_data svg, type: 'image/svg+xml; charset=utf-8', disposition: 'inline'
    rescue SvgSanitizer::Invalid, ActiveStorage::FileNotFoundError
      head :not_found
    end

    private

    def load_task
      @task = ::MyModule.find_by(id: params[:task_id])
      head :not_found unless @task
    end

    def check_access
      return render_403 unless can_read_team?(@task.team)   # membership first (team-independent)
      # task's team for this request's permission checks only; NOT current_team_switch, which saves the selection all tabs share
      current_user.permission_team = @task.team
      render_403 unless can_read_my_module?(@task)
    end
  end
end
