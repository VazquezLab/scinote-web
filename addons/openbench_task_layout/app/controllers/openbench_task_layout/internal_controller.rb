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
    # `?load=1` = a room LOAD (not a plain re-read): under the task row lock (so a restore transaction in progress has finished) the
    # doc's load_token is rotated, which fences every restore request issued by an earlier load of this note.
    # A task copy still in progress has no room yet (503; the sync server fails the load and the client retries): core re-points the
    # copy's image tokens after creating it, and the room must be seeded from that corrected description (task_copy.rb).
    def show
      task = doc = nil
      if params[:load] == '1'
        ::MyModule.transaction do
          task = ::MyModule.lock.find_by(id: params[:id])   # ONE locked read: status and seed come from the same row
          next if task.nil? || task.in_progress?

          doc = NoteDoc.lock.find_by(my_module_id: task.id)
          doc&.update_columns(load_token: SecureRandom.hex(16))
        end
      else
        task = ::MyModule.find_by(id: params[:id])
        doc = NoteDoc.find_by(my_module_id: task.id) if task && !task.in_progress?
      end
      return head :not_found unless task
      return render(json: { error: 'provisioning' }, status: :service_unavailable) if task.in_progress?

      if doc
        render json: { generation: doc.generation, ydoc: Base64.strict_encode64(doc.ydoc), seed_digest: doc.seed_digest, room_id: doc.room_id,
                       schema_fp: doc.schema_fp, load_token: doc.load_token }
      else
        render json: { generation: 0, seed_html: task.description.to_s,
                       approved_room_ids: NoteApproval.where(my_module_id: task.id).where.not(room_id: nil).pluck(:room_id),
                       toast_markdown: TaskNote.exists?(my_module_id: task.id) }
      end
    end

    # Body: { base_generation, room_id (identity of the history this state belongs to), ydoc (base64 full state),
    #         html (mirror rendered from that exact state), seed_digest (first commit), seed_html (first commit, original to preserve) }.
    # ONE transaction with the task row locked; "Saved" (the sync server's ack) means Yjs state AND mirror committed together.
    #   403 readonly | 409 generation (+ current state) / seed_changed / replaced | 413 too_large (+ chars, limit) | 422 bad request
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
      # core's task-description limit, on the SANITIZED html; the counts let the sync server tell the user how much is too much
      if html.length > ::Constants::RICH_TEXT_MAX_LENGTH
        return render(json: { error: 'too_large', chars: html.length, limit: ::Constants::RICH_TEXT_MAX_LENGTH }, status: 413)
      end

      result = nil
      ::MyModule.transaction do
        task = ::MyModule.lock.find_by(id: params[:id])
        next result = [:not_found] unless task
        next result = [:readonly] if task.archived_branch? || !OpenbenchTaskLayout.collab_notes_enabled?   # cutover flag off: no writer
        next result = [:provisioning] if task.in_progress?   # a copy still in progress has no room (see #show); backstop

        doc = NoteDoc.lock.find_by(my_module_id: task.id)
        # a state from ANOTHER history (other seed / conversion) must never be stored over this one, at any generation
        next result = [:replaced, doc] if doc && doc.room_id.present? && doc.room_id != room_id
        next result = [:conflict, doc] if (doc.nil? && !base.zero?) || (doc && doc.generation != base)

        current = task.description.to_s
        expected = doc ? doc.mirrored_digest : params.require(:seed_digest).to_s
        # first commit: the description must still be the exact revision the room was seeded from (a newer revision may need its own
        # conversion approval) -> refuse; the sync server reloads the room from the current description
        next result = [:seed_changed, digest(current)] if doc.nil? && digest(current) != expected
        # drift: the description changed outside the editor since we last wrote -> NOTHING is written; an editor must review it
        # (Versions) and acknowledge it (NoteActionsController#acknowledge_external archives it) before the note may replace it
        if doc && expected.present? && digest(current) != expected
          # archived NOW (once per revision) so editors can review exactly this revision under Versions before acknowledging it
          last_ext = NoteVersion.where(my_module_id: task.id, kind: 'external').order(created_at: :desc).first
          last_ext = NoteVersion.create!(my_module: task, kind: 'external', content: current, created_at: Time.current) unless last_ext&.content == current
          next result = [:description_changed, digest(current), last_ext.id]
        end
        # a seed whose conversion loses content may be committed only with an approval for THIS room identity
        next result = [:approval_required] if doc.nil? && params[:lossy_seed].to_s == 'true' &&
                                              !NoteApproval.exists?(my_module_id: task.id, room_id: room_id)
        if doc.nil?
          NoteVersion.create!(my_module: task, kind: 'original_html', content: seed_html, created_at: Time.current) if seed_html
          toast = TaskNote.find_by(my_module_id: task.id)
          if toast&.markdown.present?
            NoteVersion.create!(my_module: task, kind: 'original_markdown', content: toast.markdown, created_at: Time.current)
          end
          doc = NoteDoc.new(my_module_id: task.id, generation: 0, seed_digest: expected, room_id: room_id, load_token: SecureRandom.hex(16))
        end
        # mention notification intents: users mentioned now but not in the previously PUBLISHED note (on the first commit: the description
        # being replaced, so converting a note never re-notifies its existing mentions); written in this same transaction
        mentioned = Array(params[:mentioned_users]).map(&:to_s).grep(/\A[0-9a-zA-Z]{1,12}\z/).filter_map { |b| OpenbenchTaskLayout.db_id(b) }.uniq
        previous = doc.persisted? && !doc.mentioned_user_ids.nil? ? doc.mentioned_user_ids : current.scan(/\[@[^~\]]*~([0-9a-zA-Z]+)\]/).flatten.filter_map { |b| OpenbenchTaskLayout.db_id(b) }
        newly = mentioned - previous
        # the sync server names the last person who changed the document (item_mentions.rb records them); unknown if it does not
        StockGate.as_job(params[:last_editor_id].to_s[/\A[1-9]\d{0,18}\z/]&.to_i) do
          OpenbenchTaskLayout.with_note_writer { task.update!(description: html) }   # the ONLY allowed description writer
        end
        NoteImages.claim!(task, task.description.to_s)   # images this note shows are kept for good (note_images.rb)
        doc.assign_attributes(ydoc: state, generation: doc.generation + 1, mirrored_digest: digest(task.description.to_s),
                              schema_fp: params[:schema_fp].to_s.first(32).presence, mentioned_user_ids: mentioned)
        doc.save!
        if newly.any?
          now = Time.current
          NoteNotification.insert_all(newly.map { |uid| { my_module_id: task.id, generation: doc.generation, recipient_id: uid, status: 'pending', created_at: now } },
                                      unique_by: 'index_obt_note_notifications_once')
        end
        @notify_task = task.id if NoteNotification.pending.exists?(my_module_id: task.id)   # also drains intents left by an earlier failure
        NoteVersion.checkpoint!(task, task.description.to_s, doc.generation, state)   # periodic snapshot (+ state: restorable), same transaction
        result = [:ok, doc.generation, doc.load_token]
      end

      # delivery AFTER the commit (a rolled-back save never notifies); pending intents of earlier commits are drained too
      DeliverNoteNotificationsJob.perform_later(@notify_task) if result&.first == :ok && @notify_task
      NoteActivity.record(params[:id], note_editor_ids) if result&.first == :ok   # after the commit; never raises
      case result&.first
      when :ok then render json: { generation: result[1], load_token: result[2] }
      when :conflict then render_conflict(result[1])
      when :seed_changed then render json: { error: 'seed_changed', generation: 0, seed_digest: result[1] }, status: :conflict
      when :description_changed then render json: { error: 'description_changed', current_digest: result[1], version_id: result[2] }, status: :conflict
      when :approval_required then render json: { error: 'approval_required' }, status: :conflict
      when :replaced then render json: { error: 'replaced', generation: result[1].generation, room_id: result[1].room_id }, status: :conflict
      when :readonly then render json: { error: 'readonly' }, status: :forbidden
      when :provisioning then render json: { error: 'provisioning' }, status: :service_unavailable   # sync server: transient, retried
      when :not_found then head :not_found
      else render_conflict(NoteDoc.find_by(my_module_id: params[:id]))
      end
    rescue ActiveRecord::RecordNotUnique
      render_conflict(NoteDoc.find_by(my_module_id: params[:id]))
    rescue ActiveRecord::RecordInvalid, ArgumentError => e
      render json: { error: e.message }, status: :unprocessable_entity
    end

    # Independent retry path for mention notifications (called by the sync server every few minutes): re-enqueue delivery for every task
    # that still has pending intents older than a grace period (e.g. the process died between the commit and the enqueue).
    def sweep_notifications
      task_ids = NoteNotification.pending.where(created_at: ...30.seconds.ago).distinct.pluck(:my_module_id)
      task_ids.each { |id| DeliverNoteNotificationsJob.perform_later(id) }
      render json: { enqueued: task_ids.size }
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
                     can_edit: member && can_update_my_module_description?(user, task) && OpenbenchTaskLayout.collab_notes_enabled? }
    end

    # Restore source for the sync server: the version's Yjs state (a restore never re-parses HTML). Only for an actor allowed to restore.
    def version_source
      task = ::MyModule.find_by(id: params[:id])
      actor = ::User.find_by(id: params[:actor_id])
      return head :not_found unless task
      return render(json: { error: 'forbidden' }, status: :forbidden) unless actor && restore_allowed?(actor, task)

      v = NoteVersion.find_by(my_module_id: task.id, id: params[:version_id])
      return render(json: { error: 'version_not_found' }, status: :not_found) unless v
      return render(json: { error: 'not_restorable' }, status: :unprocessable_entity) unless v.restorable?

      render json: { ydoc: Base64.strict_encode64(v.ydoc), digest: digest(v.content), kind: v.kind }
    end

    class RestoreMismatch < StandardError; end

    # Restore an earlier version as a FRESH note history (new room_id), in ONE transaction under the task row lock:
    # the replaced mirror + state are archived as `before_restore`; the persisted description must be byte-identical to the version's
    # content (else everything rolls back); no notification intents (mention baseline = the restored mentions); no periodic checkpoint.
    # Body: { base_generation, room_id (NEW), ydoc, html, schema_fp, mentioned_users,
    #         restore: { version_id, digest, actor_id, load_token, old_room_id } }
    #   200 { generation, load_token } | 403 forbidden/readonly | 404 | 409 conflict/restore_fenced/description_changed |
    #   413 too_large | 422 bad request/not_restorable/digest_mismatch/restore_mismatch
    def restore
      r = params.require(:restore)
      version_id = r[:version_id].to_s
      given = r[:digest].to_s
      room_id = params.require(:room_id).to_s
      unless version_id.match?(/\A[1-9][0-9]{0,18}\z/) && given.match?(/\A[0-9a-f]{64}\z/) && room_id.match?(/\A[0-9a-f]{64}\z/)
        return render(json: { error: 'bad request' }, status: :unprocessable_entity)
      end
      base = params.require(:base_generation).to_i
      token = r[:load_token].to_s
      old_room = r[:old_room_id].to_s
      actor = ::User.find_by(id: r[:actor_id])
      state = Base64.strict_decode64(params.require(:ydoc))
      html = sanitize_input(params.require(:html).to_s).to_str
      return render(json: { error: 'too_large' }, status: :payload_too_large) if html.length > ::Constants::RICH_TEXT_MAX_LENGTH

      mentioned = Array(params[:mentioned_users]).map(&:to_s).grep(/\A[0-9a-zA-Z]{1,12}\z/).filter_map { |b| OpenbenchTaskLayout.db_id(b) }.uniq
      result = nil
      ::MyModule.transaction do
        task = ::MyModule.lock.find_by(id: params[:id])
        next result = [:not_found] unless task
        next result = [:readonly] if task.archived_branch? || !OpenbenchTaskLayout.collab_notes_enabled?
        next result = [:forbidden] unless actor && restore_allowed?(actor, task)

        doc = NoteDoc.lock.find_by(my_module_id: task.id)
        # issued by an earlier load of this note (a restarted / reloaded room), or for another history: can never commit
        unless doc && doc.load_token.present? && token.present? && ActiveSupport::SecurityUtils.secure_compare(doc.load_token, token) && doc.room_id == old_room
          next result = [:fenced]
        end
        next result = [:conflict, doc] if doc.generation != base

        current = task.description.to_s
        next result = [:description_changed] if doc.mirrored_digest.present? && digest(current) != doc.mirrored_digest

        v = NoteVersion.find_by(my_module_id: task.id, id: version_id)
        next result = [:version_not_found] unless v
        next result = [:not_restorable] unless v.restorable?
        next result = [:digest_mismatch] unless ActiveSupport::SecurityUtils.secure_compare(digest(v.content), given)

        NoteVersion.create!(my_module: task, kind: 'before_restore', content: current, generation: doc.generation, ydoc: doc.ydoc,
                            created_at: Time.current)
        StockGate.as_job(actor.id) { OpenbenchTaskLayout.with_note_writer { task.update!(description: html) } }
        # exact, on the PERSISTED bytes; computed column-formula values are not content (a newer evaluator may write others)
        raise RestoreMismatch unless without_computed(task.reload.description.to_s) == without_computed(v.content)
        NoteImages.claim!(task, task.description.to_s)

        doc.assign_attributes(ydoc: state, generation: doc.generation + 1, room_id: room_id, mirrored_digest: digest(task.description.to_s),
                              schema_fp: params[:schema_fp].to_s.first(32).presence, mentioned_user_ids: mentioned)
        doc.save!
        @notify_task = task.id if NoteNotification.pending.exists?(my_module_id: task.id)   # earlier intents still deliver
        result = [:ok, doc.generation, doc.load_token]
      end

      DeliverNoteNotificationsJob.perform_later(@notify_task) if result&.first == :ok && @notify_task
      NoteActivity.record(params[:id], [actor.id]) if result&.first == :ok
      case result&.first
      when :ok then render json: { generation: result[1], load_token: result[2] }
      when :not_found then head :not_found
      when :readonly then render json: { error: 'readonly' }, status: :forbidden
      when :forbidden then render json: { error: 'forbidden' }, status: :forbidden
      when :fenced then render json: { error: 'restore_fenced' }, status: :conflict
      when :conflict then render json: { error: 'conflict', generation: result[1].generation }, status: :conflict
      when :description_changed then render json: { error: 'description_changed' }, status: :conflict
      when :version_not_found then render json: { error: 'version_not_found' }, status: :not_found
      when :not_restorable then render json: { error: 'not_restorable' }, status: :unprocessable_entity
      when :digest_mismatch then render json: { error: 'digest_mismatch' }, status: :unprocessable_entity
      else render json: { error: 'restore failed' }, status: :unprocessable_entity
      end
    rescue RestoreMismatch
      render json: { error: 'restore_mismatch' }, status: :unprocessable_entity
    rescue ActiveRecord::RecordInvalid, ArgumentError => e
      render json: { error: e.message }, status: :unprocessable_entity
    end

    private

    def without_computed(html)
      html.to_s.gsub(%r{(<span class="obt-calc">)[^<]*(</span>)}, '\\1\\2')
    end

    # Everyone who changed the note since the sync server's previous save. A server that sends no list: the last editor.
    # An empty list (nothing edited, e.g. an initial conversion) names nobody.
    def note_editor_ids
      given = params.key?(:editor_ids) ? Array(params[:editor_ids]) : [params[:last_editor_id]]
      given.map(&:to_s).grep(/\A[1-9]\d{0,18}\z/).map(&:to_i).uniq
    end

    # Who may restore: task read + the existing description-write check, evaluated in the TASK's team context (in memory only), with
    # the cutover flag on and the task writable. Used by the source read AND the commit.
    def restore_allowed?(user, task)
      user.current_team_id = task.team.id
      can_read_team?(user, task.team) && can_read_my_module?(user, task) && can_update_my_module_description?(user, task) &&
        OpenbenchTaskLayout.collab_notes_enabled? && !task.archived_branch?
    end

    def render_conflict(doc)
      render json: { error: 'conflict', generation: doc&.generation || 0, ydoc: doc && Base64.strict_encode64(doc.ydoc),
                     seed_digest: doc&.seed_digest, room_id: doc&.room_id, schema_fp: doc&.schema_fp }, status: :conflict
    end

    def digest(text) = Digest::SHA256.hexdigest(text.to_s)

    # The direct socket peer (remote_addr, never remote_ip: Rails derives that from forwarding headers and trusts private ranges such
    # as fc00::/7, which covers Tailscale IPv6 addresses) must be allow-listed, AND the request must carry no forwarding header: a reverse
    # proxy on the same host (tailscale serve) also connects from loopback but always adds X-Forwarded-For; the sync server never does.
    def verify_caller
      allowed = ENV.fetch('OBT_INTERNAL_ALLOWED_IPS', '127.0.0.1').split(',')
      given = request.headers['X-OBT-Secret'].to_s
      proxied = request.has_header?('HTTP_X_FORWARDED_FOR') || request.has_header?('HTTP_FORWARDED')
      ok = given.present? && ActiveSupport::SecurityUtils.secure_compare(given, Secrets.internal) &&
           allowed.include?(request.remote_addr) && !proxied
      head :forbidden unless ok
    end
  end
end
