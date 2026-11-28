# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # JSON API for the markdown Notes panel, plus the vendored editor assets.
  class NotesController < ::ApplicationController
    include ::TeamsHelper
    include ::InputSanitizeHelper

    ASSET_DIR = OpenbenchTaskLayout::Engine.root.join('vendor/assets/obt')
    ASSET_TYPES = { '.js' => 'text/javascript', '.css' => 'text/css' }.freeze
    ACTIVITY_INTERVAL = 10.minutes

    # Rails refuses non-XHR GETs that return JavaScript (cross-origin <script> protection); the
    # asset action serves static, non-secret files, so a <script src> tag must be allowed.
    skip_after_action :verify_same_origin_request, only: :asset

    before_action :load_my_module, only: %i(show update)
    before_action :check_read_permissions, only: :show
    before_action :check_update_permissions, only: :update

    def show
      note = TaskNote.find_by(my_module_id: @my_module.id)
      render json: {
        markdown: note&.markdown,
        revision: note&.revision || 0,
        updated_at: note&.updated_at,
        # No markdown yet: the client converts SciNote's existing (already sanitized) HTML once.
        legacy_html: note ? nil : @my_module.description.to_s,
        can_edit: can_update_my_module_description?(@my_module)
      }
    end

    def update
      markdown = params.require(:markdown).to_s
      html = sanitize_input(params[:html].to_s).to_str
      conflict = nil

      TaskNote.transaction do
        note = TaskNote.lock.find_or_initialize_by(my_module_id: @my_module.id)
        if note.revision != params[:base_revision].to_i
          conflict = note
          next
        end

        note.assign_attributes(markdown: markdown, revision: note.revision + 1, updated_by: current_user)
        note.save!
        @my_module.update_columns(description: html, updated_at: Time.current)
        log_activity_if_due(note)
        @note = note
      end

      if conflict
        render json: { error: 'conflict', revision: conflict.revision, markdown: conflict.markdown }, status: :conflict
      else
        render json: { revision: @note.revision, updated_at: @note.updated_at }
      end
    rescue ActiveRecord::RecordInvalid => e
      render json: { error: e.message }, status: :unprocessable_entity
    end

    def asset
      name = params[:file].to_s
      path = ASSET_DIR.join(name)
      return head :not_found unless ASSET_TYPES.key?(File.extname(name)) && path.file?

      expires_in 1.hour, public: false
      send_file path, type: ASSET_TYPES[File.extname(name)], disposition: 'inline'
    end

    private

    def load_my_module
      @my_module = ::MyModule.find_by(id: params[:id])
      head :not_found unless @my_module
    end

    def check_read_permissions
      current_team_switch(@my_module.team) if current_team != @my_module.team
      render_403 unless can_read_my_module?(@my_module)
    end

    def check_update_permissions
      render_403 unless can_update_my_module_description?(@my_module)
    end

    # Autosave fires constantly; keep SciNote's activity feed readable (one entry per 10 minutes).
    def log_activity_if_due(note)
      return if note.last_activity_logged_at && note.last_activity_logged_at > ACTIVITY_INTERVAL.ago

      ::Activities::CreateActivityService.call(
        activity_type: :change_module_description,
        owner: current_user,
        team: @my_module.team,
        project: @my_module.project,
        subject: @my_module,
        message_items: { my_module: @my_module.id }
      )
      note.update_column(:last_activity_logged_at, Time.current)
    end
  end
end
