# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # GET /obt/files/:id/sheet_preview[?sheet=n] - the cells of a CSV / TSV / TXT / XLSX attachment for the file viewer's grid
  # (lib/openbench_task_layout/sheet_preview.rb). Who may see it is exactly who may open core's viewer: the same steps as
  # AssetsController#load_vars + #check_read_permission. 204 = not shown as a table (the viewer stays as core made it).
  class SheetPreviewsController < ::ApplicationController
    before_action { response.headers['Cache-Control'] = 'no-store' }
    before_action :load_asset

    def show
      return head :no_content unless shown_as_table?

      render json: SheetPreview.read(@asset, sheet: params[:sheet].to_i)
    rescue SheetPreview::Unreadable => e
      render json: { error: e.message }, status: :unprocessable_entity
    rescue ActiveStorage::FileNotFoundError
      render json: { error: 'The file is missing from storage.' }, status: :unprocessable_entity
    end

    private

    def load_asset
      @asset = ::Asset.find_by(id: params[:id])
      return head :not_found unless @asset

      # as core's AssetsController#load_vars: an inventory file keeps the user's own team (sharing rules depend on it)
      current_user.permission_team = @asset.team unless @asset.repository_cell
      render_403 unless can_read_asset?(@asset)
    end

    # Core's own viewer wins where it has one: the WOPI (Office Online) viewer and PDF previews.
    def shown_as_table?
      return false unless SheetPreview.applies?(@asset)
      return false if helpers.wopi_enabled? && helpers.wopi_file?(@asset)

      !@asset.pdf_previewable?
    end
  end
end
