# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # See lib/openbench_task_layout/step_links.rb. Step and Protocol are never touched: a changed timestamp would mark a protocol as
  # newer than its parent, and published protocols refuse writes.
  class StepAnchor < ::ApplicationRecord
    self.table_name = 'obt_step_anchors'

    # the step's uid, made on first use (safe when two requests make it at once)
    def self.uid_for(step, uid = nil)
      insert_all([{ step_id: step.id, uid: uid || SecureRandom.alphanumeric(12) }], unique_by: :step_id) # rubocop:disable Rails/SkipsModelValidations -- ON CONFLICT DO NOTHING
      where(step_id: step.id).pick(:uid)
    end
  end
end
