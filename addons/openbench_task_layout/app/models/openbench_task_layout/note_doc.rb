# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Full Yjs state of a task's collaborative note. `generation` increments on every committed store.
  class NoteDoc < ::ApplicationRecord
    self.table_name = 'obt_note_docs'
    MAX_BYTES = 8.megabytes

    belongs_to :my_module, class_name: '::MyModule'
    validates :ydoc, presence: true, length: { maximum: MAX_BYTES }
  end
end
