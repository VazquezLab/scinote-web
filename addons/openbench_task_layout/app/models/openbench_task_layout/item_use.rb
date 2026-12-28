# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # One recorded use of an item in a task (lib/openbench_task_layout/item_uses.rb writes them). Never deleted; changed once, by Undo.
  class ItemUse < ::ApplicationRecord
    self.table_name = 'obt_item_uses'
    UNDO = %w(undone_at undone_by_id undone_by_name undo_reason undo_comment undo_slots undo_outside_quantity undo_kept_quantity undo_ledger_id).freeze

    scope :live, -> { where(undone_at: nil) }

    before_update do
      raise ActiveRecord::ReadOnlyRecord, 'a recorded use only changes by Undo' unless undone_at_in_database.nil? && (changed - UNDO).empty?
    end
    before_destroy { raise ActiveRecord::ReadOnlyRecord, 'a recorded use is never deleted' }

    def delete = raise(ActiveRecord::ReadOnlyRecord, 'a recorded use is never deleted')
    def undone? = undone_at.present?
  end
end
