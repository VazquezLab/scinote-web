# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The steps of a task for Notes links (lib/openbench_task_layout/step_links.rb): list for readers, uid minting for Notes editors.
  class StepLinksController < ::ApplicationController
    before_action :load_task
    before_action :check_access
    before_action { response.headers['Cache-Control'] = 'no-store' }

    def index
      steps = task_steps.order(:position).pluck(:id, :name, :position)
      uids = StepAnchor.where(step_id: steps.map(&:first)).pluck(:step_id, :uid).to_h
      backlinks = StepLinks.backlinks(@task.description)
      render json: { steps: steps.map do |id, name, position|
        { step_id: id, uid: uids[id], name: name.to_s, position: position + 1, headings: backlinks.fetch(uids[id], []) }
      end }
    end

    def create
      return render_403 unless can_update_my_module_description?(@task)

      step = task_steps.find_by(id: params[:step_id])
      return head :not_found unless step

      render json: { uid: StepAnchor.uid_for(step) }
    end

    private

    def task_steps
      @task.protocol ? @task.protocol.steps.active : ::Step.none
    end

    def load_task
      @task = ::MyModule.find_by(id: params[:id])
      head :not_found unless @task
    end

    def check_access
      return render_403 unless can_read_team?(@task.team) # membership first (team-independent)

      current_user.permission_team = @task.team
      render_403 unless can_read_my_module?(@task)
    end
  end
end
