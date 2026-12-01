# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Task copies (duplicate task, copy to another experiment, experiment copied as a template) while collaborative Notes are on.
  # Core creates the copy WITH the source description and provisioning_status `in_progress`; MyModules::CopyContentJob then copies the
  # attachments and re-points the copy's image tokens at them (MyModule#copy_content -> clone_tinymce_assets -> a plain update of the
  # saved copy). The Notes room of a copy can only be loaded once that is done (InternalController#show answers 503 while in_progress),
  # so its Yjs doc is seeded from the corrected description. All three hooks are no-ops with OBT_COLLAB_NOTES=off.
  module TaskCopy
    def self.install!
      ::MyModule.prepend(ImageWriter) unless ::MyModule < ImageWriter
      ::MyModules::CopyContentJob.prepend(JobFailSafe) unless ::MyModules::CopyContentJob < JobFailSafe
      ::MyModulesController.prepend(LegacyDescriptionGate) unless ::MyModulesController < LegacyDescriptionGate
    end

    class RemapRejected < StandardError; end

    # The token remap is part of creating the copy, not a Notes edit, so it may write the description (DescriptionGuard). Receiver = the
    # SOURCE task; core's only MyModule caller is copy_content. A remap that is still rejected (a core validation, e.g. the length limit)
    # raises, so CopyContentJob rolls the copy back and marks it `failed` instead of reporting success with Notes pointing at the source
    # image. nil (no description to rewrite) is fine.
    module ImageWriter
      def clone_tinymce_assets(target, team)
        return super unless OpenbenchTaskLayout.collab_notes_enabled?

        # only the claimed images the copy's notes show are cloned, and every spelling of their tokens is re-pointed (note_images.rb;
        # core's own loop would also clone never-saved uploads and miss alias spellings)
        require_relative 'note_images'
        result = OpenbenchTaskLayout.with_note_writer { NoteImages.clone_referenced(self, target, team) }
        raise RemapRejected, "task #{target.id}: #{target.errors.full_messages.to_sentence}" if result == false

        result
      end
    end

    # Around core's CopyContentJob#perform:
    # - one execution per copy at a time: a SESSION-level advisory lock (not a transaction, so core's own MyModule.transaction keeps its
    #   rollback boundary), taken by polling pg_try_advisory_lock, so an interrupted wait (delayed_job's max_run_time) never leaves a
    #   lock request behind. A second execution waits, then re-checks the status; if the first worker died, PostgreSQL released its lock
    #   and rolled its transaction back, and the waiter performs the copy;
    # - `done` and `failed` are terminal: a re-executed job never copies over a finished task (its Notes may already be seeded);
    # - a job that has ended never leaves its task in_progress: after a rollback Rails keeps the job instance's rolled-back description
    #   as a DIRTY attribute, so core's rescue `update(provisioning_status: :failed)` is refused by DescriptionGuard.
    # Lock and status reads bypass the query cache (ActiveJob runs with it enabled).
    module JobFailSafe
      LOCK_NS = 0x0B7C   # namespace above bit 47; the task id (bigint) below. No other advisory locks exist in core or the add-on.
      POLL = 1

      def self.lock_key(id)
        id = Integer(id)
        raise ArgumentError, "task id out of range: #{id}" unless id.between?(1, (2**47) - 1)

        (LOCK_NS << 47) | id
      end

      def perform(user_id, source_my_module_id, target_my_module_id, **)
        return super unless OpenbenchTaskLayout.collab_notes_enabled?

        conn = ::MyModule.connection
        key = JobFailSafe.lock_key(target_my_module_id)
        query = ->(fn) { conn.uncached { conn.select_value(::ActiveRecord::Base.sanitize_sql_array(["SELECT #{fn}(?)", key])) } }
        locked = false
        begin
          sleep(POLL) until (locked = query.call('pg_try_advisory_lock'))
          return unless conn.uncached { ::MyModule.where(id: target_my_module_id, provisioning_status: :in_progress).exists? }

          begin
            super
          ensure
            ::MyModule.where(id: target_my_module_id, provisioning_status: :in_progress)
                      .update_all(provisioning_status: ::MyModule.provisioning_statuses[:failed], updated_at: Time.current)
          end
        ensure
          query.call('pg_advisory_unlock') if locked
        end
      end
    end

    # Core's update_description saves the description and then runs TinyMceAsset.update_images on the same instance. For a copy still in
    # progress that instance can hold the PRE-remap description: unchanged HTML passes DescriptionGuard, and update_images would compare
    # the stale text with the copy's fresh attachments and delete the copied image. Refused while the copy is in progress (on the
    # instance the action writes with, set by load_vars), and only where core's own description permission check would pass, so an
    # unauthorized caller still gets core's 403. Finished tasks keep core's behaviour.
    module LegacyDescriptionGate
      def update_description
        if OpenbenchTaskLayout.collab_notes_enabled? && @my_module&.in_progress? && can_update_my_module_description?(@my_module)
          return render(json: { description: ['is still being copied'] }, status: :unprocessable_entity)
        end

        super
      end
    end
  end
end
