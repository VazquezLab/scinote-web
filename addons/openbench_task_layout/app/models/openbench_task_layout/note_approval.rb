# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # An editor approved converting a note whose conversion loses content; bound to the exact seed (sha256 of its HTML).
  class NoteApproval < ::ApplicationRecord
    self.table_name = 'obt_note_approvals'
    belongs_to :my_module, class_name: '::MyModule'
    belongs_to :approved_by, class_name: '::User', optional: true
  end
end
