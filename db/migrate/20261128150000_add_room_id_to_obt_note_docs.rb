# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# The note history's identity (seed digest under a conversion + schema version), distinct from the raw seed digest Rails checks
# against the description on the first commit. Every commit must carry the identity it was built on.
class AddRoomIdToObtNoteDocs < ActiveRecord::Migration[8.1]
  def change
    add_column :obt_note_docs, :room_id, :string, limit: 64
  end
end
