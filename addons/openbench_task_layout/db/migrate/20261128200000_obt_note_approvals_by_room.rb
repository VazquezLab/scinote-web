# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Lossy-conversion approvals are bound to the ROOM IDENTITY (seed digest + conversion/schema versions), not only to the raw seed digest:
# a different description, or a different conversion of it, needs a fresh approval.
class ObtNoteApprovalsByRoom < ActiveRecord::Migration[8.1]
  def change
    add_column :obt_note_approvals, :room_id, :string, limit: 64
    change_column_null :obt_note_approvals, :seed_digest, true
    add_index :obt_note_approvals, %i(my_module_id room_id), unique: true
  end
end
