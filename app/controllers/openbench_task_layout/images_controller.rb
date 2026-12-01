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
        [token, asset&.image&.attached? ? NoteRenderer.image_path(asset.image) : nil]   # TIFF: PNG preview; SVG: null (NoteRenderer)
      end
      render json: { images: images }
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
