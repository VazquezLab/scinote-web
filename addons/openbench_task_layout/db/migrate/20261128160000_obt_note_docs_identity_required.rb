# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Every stored note gets a room identity: notes saved before identities existed receive a stable LEGACY identity (they are their own
# history; nothing else can ever claim it), then the column becomes required. schema_fp records the editor schema that last wrote the
# note (diagnostics; editing is gated by the sync server's mechanical compatibility check of the stored document, not by this value).
class ObtNoteDocsIdentityRequired < ActiveRecord::Migration[8.1]
  def up
    add_column :obt_note_docs, :schema_fp, :string, limit: 32
    select_rows('SELECT id, my_module_id FROM obt_note_docs WHERE room_id IS NULL').each do |id, task_id|
      legacy = Digest::SHA256.hexdigest("obt-legacy-room|#{id}|#{task_id}")
      execute("UPDATE obt_note_docs SET room_id = #{quote(legacy)} WHERE id = #{id.to_i}")
    end
    change_column_null :obt_note_docs, :room_id, false
  end

  def down
    change_column_null :obt_note_docs, :room_id, true
    remove_column :obt_note_docs, :schema_fp
  end
end
