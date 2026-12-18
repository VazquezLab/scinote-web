# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

class CreateObtTaskNotes < ActiveRecord::Migration[8.1]
  def change
    create_table :obt_task_notes do |t|
      t.references :my_module, null: false, index: { unique: true }, foreign_key: true
      t.text :markdown, null: false, default: ''
      t.integer :revision, null: false, default: 0
      t.references :updated_by, foreign_key: { to_table: :users }
      t.datetime :last_activity_logged_at
      t.timestamps
    end
  end
end
