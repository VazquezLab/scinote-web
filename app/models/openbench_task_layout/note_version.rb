# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # A preserved earlier form of a task's note: the original HTML/markdown before conversion, or a description changed outside the editor.
  class NoteVersion < ::ApplicationRecord
    self.table_name = 'obt_note_versions'
    KINDS = %w(original_html original_markdown external).freeze
    belongs_to :my_module, class_name: '::MyModule'
    validates :kind, inclusion: { in: KINDS }
  end
end
