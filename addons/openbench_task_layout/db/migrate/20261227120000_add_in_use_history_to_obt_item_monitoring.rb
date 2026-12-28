# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# The in-use history of an item (in_use.rb): each mark, "still using", reminder and finish, shown on the item card. "Still using"
# changes no field, so it has no activity entry; this keeps every confirmation, not only the last.
class AddInUseHistoryToObtItemMonitoring < ActiveRecord::Migration[8.1]
  def change
    add_column :obt_item_monitoring, :in_use_history, :jsonb, null: false, default: []
  end
end
