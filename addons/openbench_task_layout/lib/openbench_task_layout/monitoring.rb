# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'stock_gate'
require_relative 'stock_guards'

module OpenbenchTaskLayout
  # The "Monitor stock" switch of an item, and ONE low-stock alert each time the stock falls to its threshold (0 included).
  #   off (default; owner 2026-12-28: on for everything would be overwhelming): no alert, no weekly check, the amount is optional.
  #   on (switched on by someone on the item card): alert, weekly check, an amount is required when a use is recorded.
  #   Only an explicit switch counts (a row with changed_at): rows the in-use or -80 C jobs create are not an opt-in.
  #   An amount that is given always lowers the stock.
  # Core alerts from inside the transaction, again at every save while the stock is low, and not at 0: replaced here.
  # The person or job saving the stock never sees an error of the alert.
  module Monitoring
    module_function

    def on?(item)
      item.repository.is_a?(::Repository) && !StockGuards.stock_value_id(item.id).nil? && switched_on.exists?(item_id: item.id)
    end

    def set!(item, monitored, user)
      StockGate.transaction do
        raise StockGate::Refused, "#{item.name} has no stock to monitor. Nothing was saved." unless StockGuards.stock_value_id(item.id)

        ItemMonitoring.upsert({ item_id: item.id, monitored: monitored, changed_by_id: user.id, changed_by_name: user.full_name, changed_at: Time.current },
                              unique_by: :item_id)
      end
    end

    # Items someone switched on (the only ones monitored).
    def switched_on = ItemMonitoring.where(monitored: true).where.not(changed_at: nil)

    # For the item card. nil: nothing to monitor.
    def card(item)
      return unless StockGuards.stock_value_id(item.id)

      row = ItemMonitoring.find_by(item_id: item.id)
      { on: !row.nil? && row.monitored && !row.changed_at.nil?, at: row&.changed_at, by: row&.changed_by_name }
    end

    def low?(amount, threshold) = !threshold.nil? && !amount.nil? && amount <= threshold

    module Alert
      extend ActiveSupport::Concern

      included do
        after_update do
          unless is_a?(::RepositoryStockConsumptionValue)
            Monitoring.note(id, was: Monitoring.low?(amount_before_last_save, low_stock_threshold_before_last_save),
                                now: Monitoring.low?(amount, low_stock_threshold), item: repository_cell&.repository_row, transaction: self.class.current_transaction)
          end
        end
        prepend(Module.new do
          private

          def send_low_stock_notification; end
        end)
      end
    end

    # Decided inside the transaction, under the gate: low at its end and not at its start = one crossing, whatever happened in between
    # and whatever others save (or switch) right after the commit. What a savepoint took back does not count.
    def note(value_id, was:, now:, item:, transaction:)
      open = (ActiveSupport::IsolatedExecutionState[:obt_low_stock] ||= {})
      step = { alert: now && !item.nil? && on?(item) }
      if (entry = open[value_id])
        transaction.after_rollback { entry[:steps].delete_if { |other| other.equal?(step) } }
      else
        entry = open[value_id] = { was: was, steps: [] }
        transaction.after_rollback { open.delete(value_id) }
        transaction.after_commit do
          open.delete(value_id)
          alert(value_id) if entry[:steps].last[:alert] && !entry[:was]
        end
      end
      entry[:steps] << step
    end

    def alert(value_id)
      item = ::RepositoryStockValue.find_by(id: value_id)&.repository_cell&.repository_row
      return unless item

      ::LowStockNotification.send_notifications({ repository_row_id: item.id, repository_row_name: item.name,
                                                  repository_id: item.repository_id, repository_name: item.repository.name })
    rescue StandardError => e
      Rails.logger.error("[obt] low-stock alert for stock value #{value_id} failed: #{e.class}: #{e.message}")
    end

    def self.install!
      ::RepositoryStockValue.include(Alert) unless ::RepositoryStockValue < Alert
    end
  end
end
