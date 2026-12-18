# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Restore an earlier version: a restorable version keeps the note's Yjs state at that moment (rebuilding from the mirror HTML is not
# exact), and every room LOAD rotates a token under the task row lock so a restore request from an earlier load can never commit.
class ObtNoteRestore < ActiveRecord::Migration[8.1]
  def change
    add_column :obt_note_versions, :ydoc, :binary          # NULL = view-only (older snapshots, originals, external changes)
    add_column :obt_note_docs, :load_token, :string
  end
end
