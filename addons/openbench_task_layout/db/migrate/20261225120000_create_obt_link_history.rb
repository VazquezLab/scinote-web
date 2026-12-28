# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Removed item links (lib/openbench_task_layout/link_history.rb). No foreign keys on purpose: rows outlive what they describe.
class CreateObtLinkHistory < ActiveRecord::Migration[8.1]
  def change
    create_table :obt_link_history do |t|
      t.string :kind, null: false
      t.bigint :removed_id, null: false
      t.bigint :task_id, index: true
      t.string :task_name
      t.bigint :item_id, index: true
      t.string :item_name
      t.string :inventory_name
      t.bigint :child_item_id, index: true
      t.string :child_item_name
      t.decimal :consumption
      t.bigint :user_id
      t.string :user_name
      t.string :source, null: false
      t.datetime :created_at, null: false
      t.index %i(kind removed_id), unique: true
    end

    reversible do |dir|
      dir.up do
        old = select_value("SELECT COUNT(*) FROM repository_ledger_records WHERE reference_type = 'MyModuleRepositoryRow' " \
                           'AND my_module_references IS NULL')
        say "Older consumption records without a task reference (still protect their item): #{old}"
      end
    end
  end
end
