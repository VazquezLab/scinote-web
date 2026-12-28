# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# One kept placement of an item per box without a grid, enforced by PostgreSQL. Core's "already in this box" check
# (StorageLocationRepositoryRow#unique_repository_row) is app-level, so two overlapping requests both passed it and both saved
# (review finding S7). Placements without a position are exactly the gridless-box ones: grid placements always carry a position
# (validated), and items are only placed in containers. lib/openbench_task_layout/storage_slots.rb turns a violation into core's
# message. Fails, by design, if a database already holds such duplicates (none on dev or the rehearsal at the time of writing).
class ObtUniqueGridlessPlacement < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL.squish
      CREATE UNIQUE INDEX obt_gridless_placement_unique ON storage_location_repository_rows (storage_location_id, repository_row_id)
        WHERE discarded_at IS NULL AND ((metadata->'position') IS NULL OR (metadata->'position') = 'null'::jsonb)
    SQL
  end

  def down
    execute 'DROP INDEX IF EXISTS obt_gridless_placement_unique'
  end
end
