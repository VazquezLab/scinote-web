# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Browser-facing side of the collaborative editor: the sync-server ticket.
  class SyncController < ::ApplicationController
    before_action :load_my_module
    before_action :check_read_permissions

    def ticket
      can_edit = can_update_my_module_description?(@my_module) && OpenbenchTaskLayout.collab_notes_enabled?   # flag off: read-only
      response.headers['Cache-Control'] = 'no-store'
      render json: {
        ticket: Ticket.sign(my_module_id: @my_module.id, user_id: current_user.id, can_edit: can_edit),
        ws_url: "ws://#{request.host}:#{ENV.fetch('OBT_SYNC_PORT', '3100')}",
        doc: "note:#{@my_module.id}", user_id: current_user.id, can_edit: can_edit
      }
    end

    private

    def load_my_module
      @my_module = ::MyModule.find_by(id: params[:id])
      head :not_found unless @my_module
    end

    def check_read_permissions
      return render_403 unless can_read_team?(@my_module.team)   # membership first (team-independent)
      # task's team for this request's permission checks only; NOT current_team_switch, which saves the selection all tabs share
      current_user.permission_team = @my_module.team
      render_403 unless can_read_my_module?(@my_module)
    end
  end
end
