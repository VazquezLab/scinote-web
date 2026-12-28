# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# The weekly "still using?" clock of an item marked in use (lib/openbench_task_layout/in_use.rb). The mark itself lives in the inventory's
# columns "In use since" / "In use by"; this holds only the clock.
class AddInUseToObtItemMonitoring < ActiveRecord::Migration[8.1]
  def change
    change_table :obt_item_monitoring, bulk: true do |t|
      t.date :in_use_since_seen      # the "In use since" date the clock belongs to (a different date = a new mark)
      t.date :in_use_confirmed_on    # marked or "Still using"
      t.string :in_use_confirmed_by  # name, for the card
      t.date :in_use_notice_on       # last reminder
      t.integer :in_use_unanswered, null: false, default: 0
    end
  end
end
