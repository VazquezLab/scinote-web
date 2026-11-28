# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Browser-facing side of the collaborative editor: the P0 spike page and the sync-server ticket.
  class SyncController < ::ApplicationController
    include ::TeamsHelper

    before_action :load_my_module
    before_action :check_read_permissions

    def spike
      @can_edit = can_update_my_module_description?(@my_module)
      render :spike, layout: false
    end

    def ticket
      can_edit = can_update_my_module_description?(@my_module)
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
      current_team_switch(@my_module.team) if current_team != @my_module.team
      render_403 unless can_read_my_module?(@my_module) && can_read_team?(@my_module.team)
    end
  end
end
