# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Floor plans of the rooms (one uploaded picture each) and the rectangles drawn on them (lib/openbench_task_layout/find/floor_map.rb).
# A rectangle points at a storage location / box OR an equipment item. Cascades: core can hard-delete archived items and inventories.
class CreateObtFloorPlans < ActiveRecord::Migration[8.1]
  def change
    create_table :obt_floor_plans do |t|
      t.bigint :team_id, null: false, index: true
      t.string :name, null: false
      t.integer :position, null: false, default: 0
      t.bigint :created_by_id, null: false
      t.timestamps
    end
    add_foreign_key :obt_floor_plans, :teams, column: :team_id, on_delete: :cascade

    create_table :obt_floor_markers do |t|
      t.bigint :floor_plan_id, null: false, index: true
      t.bigint :storage_location_id
      t.bigint :repository_row_id
      t.float :x, null: false
      t.float :y, null: false
      t.float :w, null: false
      t.float :h, null: false
      t.string :color
      t.timestamps
    end
    add_index :obt_floor_markers, :storage_location_id, unique: true
    add_index :obt_floor_markers, :repository_row_id, unique: true
    add_foreign_key :obt_floor_markers, :obt_floor_plans, column: :floor_plan_id, on_delete: :cascade
    add_foreign_key :obt_floor_markers, :storage_locations, column: :storage_location_id, on_delete: :cascade
    add_foreign_key :obt_floor_markers, :repository_rows, column: :repository_row_id, on_delete: :cascade
    add_check_constraint :obt_floor_markers, 'num_nonnulls(storage_location_id, repository_row_id) = 1', name: 'obt_floor_markers_one_target'
    add_check_constraint :obt_floor_markers, 'x >= 0 AND y >= 0 AND w > 0 AND h > 0 AND x + w <= 1.000001 AND y + h <= 1.000001',
                         name: 'obt_floor_markers_inside'
  end
end
