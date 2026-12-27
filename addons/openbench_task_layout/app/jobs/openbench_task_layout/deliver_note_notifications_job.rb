# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Delivers pending mention-notification intents of a task (delayed_job; retried on failure). Each intent is handled in ONE transaction:
  # the recipient's CURRENT access is checked (task team context), core's smart_annotation_added notification is created synchronously
  # and the intent is marked delivered - or skipped if the recipient no longer exists or cannot read the task. Never delivered twice.
  class DeliverNoteNotificationsJob < ::ApplicationJob
    queue_as :default
    include Canaid::Helpers::PermissionsHelper

    # One failing intent (e.g. a recipient address the mail server refuses) must not block the others: each is tried on its own; a
    # failed one stays pending and the job is retried (raised at the end), the others are delivered now.
    def perform(task_id)
      failed = nil
      NoteNotification.pending.where(my_module_id: task_id).order(:id).pluck(:id).each do |id|
        deliver(id)
      rescue StandardError => e
        Rails.logger.error("[obt] mention notification #{id} not delivered: #{e.class}: #{e.message}")
        failed ||= e
      end
      raise failed if failed
    end

    private

    def deliver(id)
      NoteNotification.transaction do
        intent = NoteNotification.lock('FOR UPDATE SKIP LOCKED').find_by(id: id, status: 'pending')
        next unless intent

        task = ::MyModule.find_by(id: intent.my_module_id)   # loaded per recipient, inside the transaction (current team / name)
        next intent.update!(status: 'skipped') unless task

        user = ::User.find_by(id: intent.recipient_id)
        if user && can_access?(user, task)
          ::GeneralNotification.send_notifications(
            { type: :smart_annotation_added,
              # the title is shown as HTML (notification_item.vue v-html): the task name is escaped
              title: "You were mentioned in the notes of task #{ERB::Util.html_escape(task.name)}",   # neutral: the author is not attributed
              subject_id: task.id, subject_class: task.class.name, subject_name: task.name, user_id: user.id },
            later: false
          )
          intent.update!(status: 'delivered', delivered_at: Time.current)
        else
          intent.update!(status: 'skipped')
        end
      end
    end

    def can_access?(user, task)
      user.current_team_id = task.team.id   # Canaid checks use the selected team; in memory only, never saved
      can_read_team?(user, task.team) && can_read_my_module?(user, task)
    end
  end
end
