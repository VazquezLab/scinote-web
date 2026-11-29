# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Mention notifications for collaborative Notes: the user mentions in the last committed state, and a durable delivery intent per newly
# mentioned recipient (written in the SAME transaction as the note; delivered by a job; idempotent per task + generation + recipient).
class ObtNoteNotifications < ActiveRecord::Migration[8.1]
  def change
    # NULL = not known yet (notes committed before notifications existed): the next commit takes the PUBLISHED note's mentions as the
    # previous set, so upgrading never re-notifies existing mentions
    add_column :obt_note_docs, :mentioned_user_ids, :integer, array: true
    create_table :obt_note_notifications do |t|
      t.references :my_module, null: false, foreign_key: { on_delete: :cascade }
      t.integer :generation, null: false
      t.integer :recipient_id, null: false            # no FK: a deleted user's intent is simply skipped
      t.string :status, null: false, default: 'pending'
      t.datetime :delivered_at
      t.datetime :created_at, null: false
    end
    add_index :obt_note_notifications, %i(my_module_id generation recipient_id), unique: true, name: 'index_obt_note_notifications_once'
    add_index :obt_note_notifications, %i(status my_module_id)
  end
end
