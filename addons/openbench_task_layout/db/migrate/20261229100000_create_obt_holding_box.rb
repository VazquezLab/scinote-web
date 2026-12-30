# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Mail-in (holding) box timer (holding_box.rb; owner 2026-12-29): which reminders and daily summaries were sent, and the clock of a
# placement whose item was replaced in place. Also turns the new reminder group "repository_holding_box" on (in the app and by e-mail)
# for every existing user who has no choice for it yet.
class CreateObtHoldingBox < ActiveRecord::Migration[8.1]
  class Setting < ActiveRecord::Base
    self.table_name = 'user_settings'
  end

  def up
    create_table :obt_holding_notices do |t|
      t.string :key, null: false, index: { unique: true } # "m:<placement>:<milestone>:<user>" or "d:<address>:<lab date>"
      t.string :kind, null: false                         # milestone | digest
      t.bigint :placement_id
      t.bigint :user_id
      t.integer :milestone
      t.date :sent_on, null: false
      t.datetime :created_at, null: false
    end
    add_index :obt_holding_notices, :placement_id

    create_table :obt_holding_clocks do |t|
      t.bigint :placement_id, null: false, index: { unique: true }
      t.bigint :repository_row_id, null: false
      t.date :started_on, null: false
      t.datetime :created_at, null: false
    end

    Setting.where(key: 'notifications_settings').find_each do |setting|
      value = setting.value.is_a?(Hash) ? setting.value : {}
      next if value.key?('repository_holding_box')

      setting.update_columns(value: value.merge('repository_holding_box' => { 'email' => true, 'in_app' => true }))
    end
  end

  def down
    drop_table :obt_holding_clocks
    drop_table :obt_holding_notices
  end
end
