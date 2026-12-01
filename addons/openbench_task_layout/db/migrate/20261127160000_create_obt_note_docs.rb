# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# P0 spike: one Yjs snapshot per task + generation counter (optimistic concurrency for the sync server).
class CreateObtNoteDocs < ActiveRecord::Migration[8.1]
  def change
    create_table :obt_note_docs do |t|
      t.references :my_module, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.binary :ydoc, null: false
      t.integer :generation, null: false, default: 1
      t.timestamps
    end
  end
end
