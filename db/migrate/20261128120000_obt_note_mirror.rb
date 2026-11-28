# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# P1: HTML mirror bookkeeping, preserved versions (originals / external edits) and lossy-conversion approvals.
class ObtNoteMirror < ActiveRecord::Migration[8.1]
  def change
    add_column :obt_note_docs, :seed_digest, :string, limit: 64      # room identity: sha256 of the HTML the doc was seeded from
    add_column :obt_note_docs, :mirrored_digest, :string, limit: 64  # sha256 of the description we last wrote (drift detection)

    create_table :obt_note_versions do |t|
      t.references :my_module, null: false, index: true, foreign_key: { on_delete: :cascade }
      t.string :kind, null: false   # original_html | original_markdown | external
      t.text :content, null: false
      t.datetime :created_at, null: false
    end

    create_table :obt_note_approvals do |t|
      t.references :my_module, null: false, foreign_key: { on_delete: :cascade }
      t.string :seed_digest, null: false, limit: 64
      t.references :approved_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :created_at, null: false
    end
    add_index :obt_note_approvals, %i(my_module_id seed_digest), unique: true
  end
end
