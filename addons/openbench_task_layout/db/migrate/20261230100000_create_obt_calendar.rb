# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# The lab calendar: days entered by hand and read-only ICS feeds (lib/openbench_task_layout/calendar.rb).
class CreateObtCalendar < ActiveRecord::Migration[8.1]
  def change
    create_table :obt_calendar_days do |t|
      t.references :team, null: false, foreign_key: { on_delete: :cascade }
      t.string :title, null: false
      t.date :start_date, null: false
      t.date :end_date, null: false
      t.string :kind, null: false
      t.bigint :created_by_id, null: false
      t.timestamps
    end

    create_table :obt_calendar_feeds do |t|
      t.references :team, null: false, foreign_key: { on_delete: :cascade }
      t.bigint :user_id
      t.string :name, null: false
      t.text :url_ciphertext
      t.string :url_host
      t.string :color, null: false
      t.string :title_filter
      t.string :holiday_filter
      t.text :ics_text
      t.string :etag
      t.string :last_modified
      t.datetime :last_success_at
      t.string :last_error_class
      t.timestamps
    end
  end
end
