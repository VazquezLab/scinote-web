# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# How many "slot not known" vials of an item were resolved by removing one of its placements by hand (stock_from_slots.rb):
# open unknown-slot vials = those of live uses minus this.
class AddUnknownResolvedToObtItemMonitoring < ActiveRecord::Migration[8.1]
  def change
    add_column :obt_item_monitoring, :unknown_resolved, :integer, null: false, default: 0
  end
end
