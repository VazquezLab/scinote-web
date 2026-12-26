# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# One row per recorded use of an inventory item in a task (lib/openbench_task_layout/item_uses.rb). No foreign keys: a use outlives the
# account that recorded it; its task and item cannot be deleted (delete_guards.rb).
class CreateObtItemUses < ActiveRecord::Migration[8.1]
  def change
    create_table :obt_item_uses do |t|
      t.uuid :uuid, null: false, index: { unique: true } # made by the form: the same form can never be saved twice
      t.string :request_digest, null: false
      t.bigint :task_id, null: false, index: true
      t.string :task_name
      t.bigint :team_id, null: false
      t.bigint :item_id, null: false, index: true
      t.string :item_name
      t.bigint :user_id, null: false
      t.string :user_name
      t.decimal :amount # blank: no stock change
      t.string :unit
      t.jsonb :slots, null: false, default: [] # freed: [{ location_id, box, position: [row, column], label }]
      t.integer :outside_quantity, null: false, default: 0
      t.integer :unknown_quantity, null: false, default: 0
      t.boolean :emptied, null: false, default: false
      t.text :comment
      t.string :recipient # sent to someone else
      t.string :destination
      t.bigint :ledger_id # repository_ledger_records
      t.datetime :created_at, null: false
      t.datetime :undone_at
      t.bigint :undone_by_id
      t.string :undone_by_name
      t.string :undo_reason # mistake | returned
      t.text :undo_comment
      t.jsonb :undo_slots
      t.integer :undo_outside_quantity
      t.integer :undo_kept_quantity
      t.bigint :undo_ledger_id
    end
  end
end
