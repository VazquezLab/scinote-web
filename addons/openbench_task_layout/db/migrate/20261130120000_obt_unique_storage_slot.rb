# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# One kept placement per storage slot, enforced by PostgreSQL: core's "Position already taken" is an app-level check that two
# overlapping transactions both pass (lib/openbench_task_layout/storage_slots.rb turns a violation into core's message).
# Covers kept rows with any non-null position (grid placements; core never writes a position on a non-grid placement).
# Fails, by design, if a database already holds two kept placements at the same position of the same location.
class ObtUniqueStorageSlot < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL.squish
      CREATE UNIQUE INDEX obt_storage_slot_unique ON storage_location_repository_rows
        (storage_location_id, (metadata->'position'))
        WHERE discarded_at IS NULL AND (metadata->'position') <> 'null'::jsonb
    SQL
  end

  def down
    execute 'DROP INDEX IF EXISTS obt_storage_slot_unique'
  end
end
