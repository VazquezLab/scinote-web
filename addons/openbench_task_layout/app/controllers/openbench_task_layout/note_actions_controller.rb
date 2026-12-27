# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Editor decisions on a collaborative note. Session auth + CSRF (ApplicationController), task-bound, requires edit permission.
  class NoteActionsController < ::ApplicationController
    ROOM = /\A[0-9a-f]{64}\z/

    before_action :load_task
    before_action :check_edit
    before_action { response.headers['Cache-Control'] = 'no-store' }

    # "Convert anyway": approve converting a note whose conversion would lose content. Bound to the room identity, so it cannot be
    # reused for another description or another conversion of it; the original is archived by the first commit.
    def approve
      room_id = params[:room_id].to_s
      return render(json: { error: 'bad room_id' }, status: :unprocessable_entity) unless room_id.match?(ROOM)

      ::MyModule.transaction do
        ::MyModule.lock.find(@task.id)
        NoteApproval.find_or_create_by!(my_module_id: @task.id, room_id: room_id) { |a| a.approved_by = current_user; a.created_at = Time.current }
      end
      render json: { approved: room_id }
    end

    # "Continue editing" after the description changed outside the editor: binds to the EXACT revision the editor was shown (digest);
    # if the description changed again meanwhile -> 409 (review the newer one). The revision was archived when the drift was detected.
    def acknowledge_external
      digest = params[:digest].to_s
      return render(json: { error: 'bad digest' }, status: :unprocessable_entity) unless digest.match?(ROOM)

      outcome = ::MyModule.transaction do
        task = ::MyModule.lock.find(@task.id)
        doc = NoteDoc.lock.find_by(my_module_id: task.id)
        current = task.description.to_s
        current_digest = Digest::SHA256.hexdigest(current)
        next :changed unless current_digest == digest
        if doc && current_digest != doc.mirrored_digest
          last_ext = NoteVersion.where(my_module_id: task.id, kind: 'external').order(created_at: :desc).first
          NoteVersion.create!(my_module: task, kind: 'external', content: current, created_at: Time.current) unless last_ext&.content == current
          doc.update!(mirrored_digest: current_digest)
        end
        :ok
      end
      return render(json: { error: 'changed again' }, status: :conflict) if outcome == :changed

      render json: { acknowledged: true }
    end

    private

    def load_task
      @task = ::MyModule.find_by(id: params[:id])
      head :not_found unless @task
    end

    def check_edit
      return render_403 unless can_read_team?(@task.team)   # membership first (team-independent)
      # task's team for this request's permission checks only; NOT current_team_switch, which saves the selection all tabs share
      current_user.permission_team = @task.team
      # as the sync, internal and image endpoints: collaborative Notes on and the task not being copied (a stale tab must not advance
      # the mirror over a core edit made while Notes was off; then the next save would overwrite that edit without review)
      render_403 unless can_update_my_module_description?(@task) && OpenbenchTaskLayout.collab_notes_enabled? && !@task.in_progress?
    end
  end
end
