# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'stock_gate'
require_relative 'stock_guards'

module OpenbenchTaskLayout
  # Stock follows the box slots (owner 2026-12-28: "An item's stock is descriptive, not prescriptive; SciNote should revise the stock
  # based on what's reported and being used in box slots"). For an item counted in containers (vial, tube, bottle, aliquot):
  # - **Raise to match**: after a placement is created or moved (core Assign / replace / move / update, box import, the add-on's own
  #   writes), the item's stock is raised to the number of its filled grid slots minus its open "slot not known" vials, in its own
  #   StockGate transaction after the commit. An item without stock gets one, in the counted unit its inventory uses most.
  # - **Removals never lower the stock** (owner: taking a container out of a slot may be a move or a trip to the bench; a discard is
  #   recorded with Record use or a stock edit). A placement removed by hand (not by the add-on's own Record use / Undo / move)
  #   resolves one open "slot not known" vial of that item, if any.
  # Measured units (mL, mg, ...) are never touched. Errors are logged; the placement itself is never refused because of this.
  module StockFromSlots
    module_function

    # Marks a placement write done by the add-on itself (Record use freeing a slot, Undo or a return filling one, the move): it does
    # not resolve a "slot not known" vial.
    def internal(record)
      record.instance_variable_set(:@obt_slot_internal, true)
      record
    end

    def open_unknown(item_id)
      used = ItemUse.live.where(item_id: item_id).sum(:unknown_quantity)
      [used - ItemMonitoring.where(item_id: item_id).pick(:unknown_resolved).to_i, 0].max
    end

    def grid_slots(item) = ItemUses.placements(item).count

    def raise_to_match(item_id, user)
      StockGate.transaction do
        item = ::RepositoryRow.find_by(id: item_id)
        next unless item && !item.archived && item.repository.is_a?(::Repository)

        required = grid_slots(item) - open_unknown(item.id)
        next unless required.positive?

        value_id = StockGuards.stock_value_id(item.id)
        snap = StockGuards.snapshot(value_id)
        if snap
          next unless ItemUses.counted?(snap.unit) && snap.amount < required

          ::RepositoryStockValue.find(value_id).update_data!(
            { amount: required, unit_item_id: snap.unit_id, revision: snap.revision,
              comment: "Raised to #{required} #{snap.unit} to match the filled box slots" }, user
          )
        else
          create_stock!(item, required, user)
        end
      end
    rescue StandardError => e
      Rails.logger.error("[obt] stock from slots for item #{item_id} failed: #{e.class}: #{e.message}")
    end

    def removed(item_id)
      StockGate.transaction do
        next unless open_unknown(item_id).positive?

        ItemMonitoring.upsert({ item_id: item_id, unknown_resolved: 1 }, unique_by: :item_id,
                                                                         on_duplicate: Arel.sql('unknown_resolved = obt_item_monitoring.unknown_resolved + 1'))
      end
    rescue StandardError => e
      Rails.logger.error("[obt] slot-not-known resolution for item #{item_id} failed: #{e.class}: #{e.message}")
    end

    # No stock yet: a stock value of `amount` in the counted unit used most by stocked items of this inventory (else its first
    # counted unit); none -> nothing (the weekly check lists the item).
    def create_stock!(item, amount, user)
      column = item.repository.repository_stock_column
      return unless column

      units = column.repository_stock_unit_items.select { |u| ItemUses.counted?(u.data) }
      return if units.empty?

      used = ::RepositoryStockValue.joins(:repository_cell).where(repository_cells: { repository_column_id: column.id })
                                   .where(repository_stock_unit_item_id: units.map(&:id)).group(:repository_stock_unit_item_id).count
      unit = units.max_by { |u| [used[u.id].to_i, -u.id] }
      ::RepositoryStockValue.create!(amount: amount, repository_stock_unit_item: unit, created_by: user, last_modified_by: user,
                                     comment: "#{amount} #{unit.data} found in box slots",
                                     repository_cell_attributes: { repository_row: item, repository_column: column })
    end

    # On StorageLocationRepositoryRow.
    module Hooks
      extend ActiveSupport::Concern

      included do
        after_commit :obt_slots_changed, on: %i(create update)
      end

      private

      def obt_slots_changed
        internal = @obt_slot_internal
        @obt_slot_internal = nil
        if saved_change_to_discarded_at? && discarded_at
          StockFromSlots.removed(repository_row_id) unless internal
        elsif discarded_at.nil?
          StockFromSlots.raise_to_match(repository_row_id, created_by)
        end
      end
    end

    def install!
      ::StorageLocationRepositoryRow.include(Hooks) unless ::StorageLocationRepositoryRow < Hooks
    end
  end
end
