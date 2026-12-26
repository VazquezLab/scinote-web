# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# The "Monitor stock" switch per inventory item (lib/openbench_task_layout/monitoring.rb). No row = monitored. No foreign key on purpose.
class CreateObtItemMonitoring < ActiveRecord::Migration[8.1]
  def change
    create_table :obt_item_monitoring do |t|
      t.bigint :item_id, null: false, index: { unique: true }
      t.boolean :monitored, null: false, default: true
      t.bigint :changed_by_id
      t.string :changed_by_name
      t.datetime :changed_at
      t.string :move_notice # minus80.rb: the Move_By value (or "missing") the last notice was about
    end
  end
end
