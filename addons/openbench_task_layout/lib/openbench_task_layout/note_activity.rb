# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Collaborative Notes saves create no core Activity, so Notes work was invisible to the activity feed and the heatmap.
  # Writes core's "task description changed" activity, at most one per person, task and clock hour.
  module NoteActivity
    # Called AFTER the note's transaction has committed. Never raises: an activity must never fail a note save.
    def self.record(my_module_id, user_ids)
      task = ::MyModule.find_by(id: my_module_id)
      return unless task

      ::User.where(id: user_ids).find_each { |user| record_one(task, user) }
    rescue StandardError => e
      Rails.logger.error("openbench_task_layout: note activity for task #{my_module_id} not recorded: #{e.class}: #{e.message}")
    end

    # The exists-check can race with another save: harmless, the heatmap counts distinct (person, task, day).
    def self.record_one(task, user)
      return if ::Activity.exists?(subject_type: 'MyModule', subject_id: task.id, type_of: :change_module_description,
                                  owner_id: user.id, created_at: Time.current.utc.beginning_of_hour..)

      ::Activities::CreateActivityService.call(activity_type: :change_module_description, owner: user, team: task.team,
                                               project: task.project, subject: task, message_items: { my_module: task.id })
    end
    private_class_method :record_one
  end
end
