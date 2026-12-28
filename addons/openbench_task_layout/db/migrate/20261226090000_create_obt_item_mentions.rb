# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Which note mentions which item (lib/openbench_task_layout/item_mentions.rb). No foreign keys on purpose: lines outlive the task,
# the text and the account. Run it with the app stopped (the deploy kit's upgrade does): the backfill then sees every text.
# One short transaction per text; an interrupted run can simply be started again.
class CreateObtItemMentions < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def up
    create_table :obt_item_mentions, if_not_exists: true do |t|
      t.string :place, null: false # note | step | result
      t.bigint :place_id, null: false # task | step_text | result_text
      t.bigint :item_id, null: false
      t.bigint :task_id, null: false
      t.bigint :team_id, null: false
      t.string :task_name
      t.string :parent_name # step or result
      t.string :text_name
      t.bigint :saved_by_id
      t.string :saved_by_name
      t.datetime :first_seen_at, null: false
      t.datetime :last_seen_at
      t.datetime :removed_at
      t.datetime :deleted_at
      t.string :deleted_by_name
      t.string :deleted_what # result: it was deleted before its text was removed for good
    end
    add_index :obt_item_mentions, %i(place place_id item_id), unique: true, if_not_exists: true
    add_index :obt_item_mentions, :item_id, if_not_exists: true
    add_index :obt_item_mentions, :task_id, if_not_exists: true
    add_column :obt_link_history, :team_id, :bigint, if_not_exists: true
    add_column :obt_link_history, :task_deleted, :boolean, if_not_exists: true
    # Rows written before this column existed: with one team in the database there is no doubt whose they are.
    execute 'UPDATE obt_link_history SET team_id = (SELECT MIN(id) FROM teams) WHERE team_id IS NULL AND (SELECT COUNT(*) FROM teams) = 1'
    return if Rails.env.test?

    OpenbenchTaskLayout::ItemMention.reset_column_information
    say "Lines written: #{OpenbenchTaskLayout::ItemMentions.repair!}"
  end

  def down
    remove_column :obt_link_history, :task_deleted
    remove_column :obt_link_history, :team_id
    drop_table :obt_item_mentions
  end
end
