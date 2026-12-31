# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# The PI's research notes per lab member (app/models/openbench_task_layout/pi_note.rb). No foreign keys, like obt_item_uses.
class CreateObtPiNotes < ActiveRecord::Migration[8.1]
  def change
    create_table :obt_pi_notes do |t|
      t.bigint :team_id, null: false
      t.bigint :member_id, null: false
      t.integer :kind, null: false
      t.date :note_date, null: false
      t.text :body, null: false
      t.bigint :author_id
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_index :obt_pi_notes, %i(team_id member_id kind note_date), name: 'obt_pi_notes_member'
  end
end
