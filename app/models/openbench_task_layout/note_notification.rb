# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # A durable intent to notify one newly mentioned user about one committed generation of a task's note.
  class NoteNotification < ::ApplicationRecord
    self.table_name = 'obt_note_notifications'
    STATUSES = %w(pending delivered skipped).freeze
    belongs_to :my_module, class_name: '::MyModule'
    validates :status, inclusion: { in: STATUSES }
    scope :pending, -> { where(status: 'pending') }
  end
end
