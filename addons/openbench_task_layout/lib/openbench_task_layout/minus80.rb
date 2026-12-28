# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'item_uses'

module OpenbenchTaskLayout
  # Cells stay at -80 C for one week at most: every morning each lot still there whose Move_By is missing or past is set to Hold, and the
  # team's owners (lab manager, PI) get one notice. Moving a lot to another -80 C freezer changes nothing; a new Move_By that passes
  # too brings a new notice.
  # A lot: an item with stock, not archived or Closed, in an inventory with a date column Move_By. At -80 C: one of its places, or any
  # location above it, has "-80" in its name (OBT_MINUS80_NAME).
  # Also by hand: bin/rails runner 'OpenbenchTaskLayout::Minus80.run'
  module Minus80
    MISSING = 'missing'

    module_function

    def zone = ActiveSupport::TimeZone[ENV.fetch('OBT_LAB_TIME_ZONE', 'America/New_York')]
    def today = zone.today

    # [[item, Move_By or nil], ...]; only: just this item
    def overdue(only: nil)
      columns = ::RepositoryColumn.joins(:repository).where(data_type: 'RepositoryDateValue').where("LOWER(repository_columns.name) = 'move_by'")
                                  .where(repositories: { type: 'Repository', archived: false, discarded_at: nil })
      columns = columns.where(repository_id: ::RepositoryRow.where(id: only).select(:repository_id)) if only
      cold = cold_items(only: only)
      columns.flat_map do |column|
        items = ::RepositoryRow.where(repository_id: column.repository_id, archived: false, id: cold).includes(:repository).order(:id)
        dates = ::RepositoryCell.where(repository_column_id: column.id, repository_row_id: items.map(&:id)).includes(:value).to_h { |cell| [cell.repository_row_id, cell.value&.data] }
        items.filter_map do |item|
          date = dates[item.id]&.to_date
          next if date && date >= today

          stock = ItemUses.stock(item)
          [item, date] if stock && stock.amount.positive? && ItemUses.status(item).to_s.downcase != 'closed'
        end
      end
    end

    # Ids of the items with a place at -80 C.
    def cold_items(only: nil)
      word = ENV.fetch('OBT_MINUS80_NAME', '-80')
      parents = ::StorageLocation.kept.pluck(:id, :parent_id, :name).to_h { |id, parent, name| [id, [parent, name.tr("\u2212\u2013", '--').include?(word)]] }
      cold = parents.keys.select do |id|
        seen = []
        while id && parents[id] && seen.exclude?(id)
          break true if parents[id][1]

          seen << id
          id = parents[id][0]
        end == true
      end
      places = ::StorageLocationRepositoryRow.kept.where(storage_location_id: cold)
      places = places.where(repository_row_id: only) if only
      places.distinct.pluck(:repository_row_id)
    end

    def run
      late = overdue
      ItemMonitoring.where.not(move_notice: nil).where.not(item_id: late.map { |item, _| item.id }).pluck(:item_id).each do |id|
        StockGate.transaction { ItemMonitoring.where(item_id: id).update_all(move_notice: nil) if still_overdue(id).nil? }
      end
      late.count { |item, _| hold!(item.id) }
    end

    # Under the gate, which every edit of Status and Move_By takes too (stock_guards.rb). Its places are locked first: someone taking it out
    # of the freezer right now is either done (and seen here) or waits.
    def still_overdue(item_id)
      ::StorageLocationRepositoryRow.kept.where(repository_row_id: item_id).order(:id).lock.load
      overdue(only: item_id).first
    end

    # One lot, read again under the gate. True when a notice was sent. The notices are jobs in the same database: Hold, the mark that
    # the owners were told and the jobs are saved together or not at all, so a crash means "again tomorrow", never "told nobody".
    def hold!(item_id)
      sent = false
      StockGate.transaction do
        item, date = still_overdue(item_id)
        next unless item

        held = set_hold!(item)
        key = date&.iso8601 || MISSING
        next if ItemMonitoring.where(item_id: item.id).pick(:move_notice) == key

        ItemMonitoring.upsert({ item_id: item.id, move_notice: key }, unique_by: :item_id, update_only: :move_notice)
        notify(item, date, held)
        sent = true
      end
      sent
    rescue StandardError => e
      Rails.logger.error("[obt] -80 C check of item #{item_id} failed: #{e.class}: #{e.message}")
      false
    end

    def notify(item, date, held)
      url = Rails.application.routes.url_helpers.repository_path(item.repository_id, landing_page: true, row_id: item.id)
      why = date ? "Move_By was #{date.iso8601}" : 'it has no Move_By date'
      InventoryNotification.to_owners(item.repository.team, title: "Move #{ERB::Util.html_escape(item.name)} out of -80 °C now",
                                                            message: "<a href=\"#{url}\">#{ERB::Util.html_escape(item.name)}</a>: #{why}. " \
                                                                     "#{held ? 'It is set to Hold.' : 'Set it to Hold by hand: its Status has no such option.'}")
    end

    # False when there is no Status column with the option Hold.
    def set_hold!(item)
      return true if ItemUses.status(item).to_s.casecmp?('hold')

      column = item.repository.repository_columns.where(data_type: %w(RepositoryListValue RepositoryStatusValue)).find_by("LOWER(name) = 'status'")
      list = column&.data_type == 'RepositoryListValue'
      options = list ? column.repository_list_items : column&.repository_status_items
      hold = options&.find_by("LOWER(#{list ? 'data' : 'status'}) = 'hold'")
      return false unless hold

      cell = item.repository_cells.find_by(repository_column_id: column.id)
      if cell # the last editor stays: the job is nobody
        cell.value.update!(list ? { repository_list_item: hold } : { repository_status_item: hold })
      else
        ::RepositoryCell.create_with_value!(item, column, hold.id, item.last_modified_by || item.created_by)
      end
      true
    end

    def schedule(scheduler)
      scheduler.cron("0 6 * * * #{zone.tzinfo.name}", tag: 'obt_minus80') do
        ActiveRecord::Base.connection_pool.with_connection { Rails.logger.info("[obt] lots overdue at -80 C, notices: #{run}") }
      end
    end
  end
end
