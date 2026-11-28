# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Search + resolve for @mentions in the collaborative Notes editor. Bound to a task: the team is derived from it.
  class MentionsController < ::ApplicationController
    include ::TeamsHelper

    before_action :load_task
    before_action :check_access
    before_action { response.headers['Cache-Control'] = 'no-store' }

    def search
      render json: MentionAdapter.search(current_user, @task.team, params[:q])
    end

    def resolve
      tags = params.permit(tags: %i(kind id))[:tags]
      render json: { tags: MentionAdapter.resolve(current_user, @task.team, tags) }
    end

    private

    def load_task
      @task = ::MyModule.find_by(id: params[:task_id])
      head :not_found unless @task
    end

    def check_access
      current_team_switch(@task.team) if current_team != @task.team
      render_403 unless can_read_my_module?(@task) && can_read_team?(@task.team)
    end
  end
end
