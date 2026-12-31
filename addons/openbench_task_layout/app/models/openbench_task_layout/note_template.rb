# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  class NoteTemplate < ::ApplicationRecord
    self.table_name = 'obt_note_templates'

    MAX_MARKDOWN = 100_000

    validates :name, presence: true, length: { maximum: 100 }
    validates :markdown, presence: true, length: { maximum: MAX_MARKDOWN }
  end
end
