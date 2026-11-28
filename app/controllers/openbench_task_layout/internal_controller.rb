# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Called only by the sync server (shared secret + IP allow-list). No session, no CSRF.
  class InternalController < ::ActionController::API
    include Canaid::Helpers::PermissionsHelper
    include ::InputSanitizeHelper

    before_action :verify_caller

    # Existing doc -> its state and identity. No doc yet -> the seed: the current description (the sync server converts it in memory;
    # nothing is written until the first real edit is committed), plus approvals for lossy conversions and whether a Toast UI note exists.
    def show
      task = ::MyModule.find_by(id: params[:id])
      return head :not_found unless task

      doc = NoteDoc.find_by(my_module_id: task.id)
      if doc
        render json: { generation: doc.generation, ydoc: Base64.strict_encode64(doc.ydoc), seed_digest: doc.seed_digest, room_id: doc.room_id,
                       schema_fp: doc.schema_fp }
      else
        render json: { generation: 0, seed_html: task.description.to_s,
                       approved_digests: NoteApproval.where(my_module_id: task.id).pluck(:seed_digest),
                       toast_markdown: TaskNote.exists?(my_module_id: task.id) }
      end
    end

    # Body: { base_generation, room_id (identity of the history this state belongs to), ydoc (base64 full state),
    #         html (mirror rendered from that exact state), seed_digest (first commit), seed_html (first commit, original to preserve) }.
    # ONE transaction with the task row locked; "Saved" (the sync server's ack) means Yjs state AND mirror committed together.
    #   403 readonly | 409 generation (+ current state) / seed_changed / replaced | 413 too_large | 422 bad request
    def store
      base = params.require(:base_generation).to_i
      room_id = params.require(:room_id).to_s
      return render(json: { error: 'bad room_id' }, status: :unprocessable_entity) unless room_id.match?(/\A[0-9a-f]{64}\z/)
      seed_html = params[:seed_html]&.to_s
      # validated BEFORE the transaction (a `next` inside it would commit rows already written)
      if seed_html && digest(seed_html) != params[:seed_digest].to_s
        return render(json: { error: 'seed_html does not match seed_digest' }, status: :unprocessable_entity)
      end
      state = Base64.strict_decode64(params.require(:ydoc))
      html = sanitize_input(params.require(:html).to_s).to_str
      return render(json: { error: 'too_large' }, status: :payload_too_large) if html.length > ::Constants::RICH_TEXT_MAX_LENGTH

      result = nil
      ::MyModule.transaction do
        task = ::MyModule.lock.find_by(id: params[:id])
        next result = [:not_found] unless task
        next result = [:readonly] if task.archived_branch?

        doc = NoteDoc.lock.find_by(my_module_id: task.id)
        # a state from ANOTHER history (other seed / conversion) must never be stored over this one, at any generation
        next result = [:replaced, doc] if doc && doc.room_id.present? && doc.room_id != room_id
        next result = [:conflict, doc] if (doc.nil? && !base.zero?) || (doc && doc.generation != base)

        current = task.description.to_s
        expected = doc ? doc.mirrored_digest : params.require(:seed_digest).to_s
        # first commit: the description must still be the exact revision the room was seeded from (a newer revision may need its own
        # conversion approval) -> refuse; the sync server reloads the room from the current description
        next result = [:seed_changed, digest(current)] if doc.nil? && digest(current) != expected
        # drift: the description changed outside the editor since we last wrote (or since the seed was read) -> keep that version
        if expected.present? && digest(current) != expected
          NoteVersion.create!(my_module: task, kind: 'external', content: current, created_at: Time.current)
        end
        if doc.nil?
          NoteVersion.create!(my_module: task, kind: 'original_html', content: seed_html, created_at: Time.current) if seed_html
          toast = TaskNote.find_by(my_module_id: task.id)
          if toast&.markdown.present?
            NoteVersion.create!(my_module: task, kind: 'original_markdown', content: toast.markdown, created_at: Time.current)
          end
          doc = NoteDoc.new(my_module_id: task.id, generation: 0, seed_digest: expected, room_id: room_id)
        end
        task.update!(description: html)
        doc.assign_attributes(ydoc: state, generation: doc.generation + 1, mirrored_digest: digest(task.description.to_s),
                              schema_fp: params[:schema_fp].to_s.first(32).presence)
        doc.save!
        result = [:ok, doc.generation]
      end

      case result&.first
      when :ok then render json: { generation: result[1] }
      when :conflict then render_conflict(result[1])
      when :seed_changed then render json: { error: 'seed_changed', generation: 0, seed_digest: result[1] }, status: :conflict
      when :replaced then render json: { error: 'replaced', generation: result[1].generation, room_id: result[1].room_id }, status: :conflict
      when :readonly then render json: { error: 'readonly' }, status: :forbidden
      when :not_found then head :not_found
      else render_conflict(NoteDoc.find_by(my_module_id: params[:id]))
      end
    rescue ActiveRecord::RecordNotUnique
      render_conflict(NoteDoc.find_by(my_module_id: params[:id]))
    rescue ActiveRecord::RecordInvalid, ArgumentError => e
      render json: { error: e.message }, status: :unprocessable_entity
    end

    # Body: { user_id, my_module_id } -> { can_read, can_edit }. Called by the sync server when a connection opens (fail closed).
    # Evaluated in the TASK's team context: Canaid checks depend on the user's selected team, so it is set in memory only (never saved).
    def authz
      user = ::User.find_by(id: params[:user_id])
      task = ::MyModule.find_by(id: params[:my_module_id])
      return render(json: { can_read: false, can_edit: false }) unless user && task

      user.current_team_id = task.team.id
      member = can_read_team?(user, task.team)
      render json: { can_read: member && can_read_my_module?(user, task),
                     can_edit: member && can_update_my_module_description?(user, task) }
    end

    private

    def render_conflict(doc)
      render json: { error: 'conflict', generation: doc&.generation || 0, ydoc: doc && Base64.strict_encode64(doc.ydoc),
                     seed_digest: doc&.seed_digest, room_id: doc&.room_id, schema_fp: doc&.schema_fp }, status: :conflict
    end

    def digest(text) = Digest::SHA256.hexdigest(text.to_s)

    def verify_caller
      allowed = ENV.fetch('OBT_INTERNAL_ALLOWED_IPS', '127.0.0.1').split(',')
      given = request.headers['X-OBT-Secret'].to_s
      ok = given.present? && ActiveSupport::SecurityUtils.secure_compare(given, Secrets.internal) && allowed.include?(request.remote_ip)
      head :forbidden unless ok
    end
  end
end
