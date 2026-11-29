# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Periodic snapshots of the committed note ("checkpoint" versions) with the generation they were taken at.
class ObtNoteVersionsCheckpoints < ActiveRecord::Migration[8.1]
  def change
    add_column :obt_note_versions, :generation, :integer
    add_index :obt_note_versions, %i(my_module_id kind created_at)
  end
end
