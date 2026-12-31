# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'item_uses'

module OpenbenchTaskLayout
  # "Vials in stock" of a cell line: on the item card and in the table shown when the pointer rests on an item. Read-only and computed on
  # each call from the lots, their stock and their box slots; nothing is stored. A fixed number of queries, whatever the number of lots.
  #
  # Line: an item of the inventory Cell_Lines (OBT_LINE_INVENTORIES). Lot: an active item of the active inventory Cell_Lots
  # (OBT_LOT_INVENTORIES) that has the line as a parent. Columns read, by name: Passage, Owner, Status.
  class Vials
    COLUMNS = %w(passage owner status freeze_date myco).freeze   # freeze_date, myco: nested rows (nested_rows.rb)
    NO_PASSAGE = 'No passage'
    NO_OWNER = 'No owner'

    def self.lines = ItemUses.words('OBT_LINE_INVENTORIES', 'Cell_Lines')
    def self.lots = ItemUses.words('OBT_LOT_INVENTORIES', 'Cell_Lots')

    # P12, p12, 12 and P012 are one passage; any other text stays as it is.
    def self.passage(text)
      number = text.to_s[/\A\s*p?\s*0*(\d+)\s*\z/i, 1]
      number ? "P#{number}" : text.to_s.squish.presence || NO_PASSAGE
    end

    # [[1, 1], [1, 2], [1, 3], [2, 5]] -> "A1-A3, B5"
    def self.runs(positions)
      positions.sort.slice_when { |a, b| b != [a[0], a[1] + 1] }.map do |run|
        [run.first, run.last].uniq.map { |row, column| "#{('A'..'Z').to_a[row - 1]}#{column}" }.join('-')
      end.join(', ')
    end

    def initialize(item, user)
      @item = item
      @user = user
    end

    # nil for every item that is neither a line nor a lot. A lot gets the summary of each of its lines (a pooled lot has several, never
    # added up: it would count twice), or its own when it has no line.
    def as_json(*)
      # One snapshot: a use recorded meanwhile must not show its slot freed and its stock not yet lowered.
      return summary if ActiveRecord::Base.connection.transaction_open?

      ActiveRecord::Base.transaction(isolation: :repeatable_read) { summary }
    end

    private

    def summary
      name = @item.repository.name.strip.downcase
      if self.class.lines.include?(name) then { groups: groups([@item]) }
      elsif self.class.lots.include?(name)
        parents = rows(self.class.lines).where(id: ::RepositoryRowConnection.where(child_id: @item.id).select(:parent_id)).order(:id).to_a
        return { groups: groups(parents) } if parents.any?

        { groups: [group(nil, read(active_lots.where(id: @item.id).to_a))] }
      end
    end

    # Items of the inventories with these names that the person can read.
    def rows(names)
      ::RepositoryRow.where(repository_id: ::Repository.readable_by_user(@user).where('LOWER(TRIM(repositories.name)) IN (?)', names).select(:id))
    end

    def active_lots = rows(self.class.lots).where(archived: false, repository_id: ::Repository.active.select(:id))

    def groups(lines)
      links = ::RepositoryRowConnection.where(parent_id: lines.map(&:id)).pluck(:parent_id, :child_id)
      lots = read(active_lots.where(id: links.map(&:last)).to_a).index_by { |lot| lot[:id] }
      lines.map { |line| group(line, links.filter_map { |parent, child| lots[child] if parent == line.id }) }
    end

    def group(line, lots)
      shown = lots.reject { |lot| lot[:vials]&.zero? && lot[:slots].empty? }
      in_stock = lots.select { |lot| lot[:vials]&.positive? }
      { line: (link(line) if line), total: sum(in_stock), uncounted: lots.count { |lot| lot[:vials].nil? },
        owners: by(in_stock, :owner).map do |owner, own|
          { owner: owner, vials: sum(own), blocked: blocked(own), passages: by(own, :passage).map { |passage, some| { passage: passage, vials: sum(some) } } }
        end,
        passages: by(shown, :passage).map do |passage, some|
          { passage: passage, vials: sum(some & in_stock), lots: some.sort_by { |lot| natural(lot[:name]) }.map { |lot| lot.merge(vials: lot[:vials] && number(lot[:vials])) } }
        end }
    end

    # Same text but for upper and lower case = same group; blanks last.
    def by(lots, key)
      lots.group_by { |lot| lot[key].downcase }.values.map { |some| [some.first[key], some] }
          .sort_by { |name, _| [[NO_OWNER, NO_PASSAGE].include?(name) ? 1 : 0, natural(name)] }
    end

    def natural(text) = text.downcase.scan(/\d+|\D+/).map { |part| part.match?(/\A\d/) ? [0, part.to_i, ''] : [1, 0, part] }
    def number(amount) = StockGuards.quantity(amount, nil)
    def sum(lots) = number(lots.sum { |lot| lot[:vials] || 0 })

    def blocked(lots)
      lots.select { |lot| lot[:status] }.group_by { |lot| lot[:status] }.map { |status, some| "#{sum(some)} #{status}" }.join(', ').presence
    end

    def link(row) = { id: row.id, name: row.name, url: Rails.application.routes.url_helpers.repository_repository_row_path(row.repository_id, row.id) }

    # --- everything about these lots, in bulk ---------------------------------------------------------------------------------------

    def read(lots)
      ids = lots.map(&:id)
      stock = ::RepositoryStockValue.joins(:repository_cell).where(repository_cells: { repository_row_id: ids }).includes(:repository_stock_unit_item)
                                    .select('repository_stock_values.*, repository_cells.repository_row_id AS lot_id').index_by(&:lot_id)
      texts = texts(ids)
      slots = slots(ids)
      lots.map do |lot|
        text = texts[lot.id] || {}
        lot_slots = slots[lot.id] || []
        status = text['status'].to_s.squish
        { **link(lot), current: lot.id == @item.id, owner: text['owner'].to_s.squish.presence || NO_OWNER, passage: self.class.passage(text['passage']),
          status: (status.capitalize if ItemUses::BLOCKED.include?(status.downcase)), **stock_of(stock[lot.id], lot_slots.size),
          state: status.presence, freeze_date: text['freeze_date'].presence, myco: text['myco'].to_s.squish.presence,
          slots: lot_slots.group_by(&:first).values.map { |some| "#{path(some[0][0])}: #{self.class.runs(some.map(&:last))}" }.sort }
      end
    end

    # vials: nil = not counted, and why.
    def stock_of(value, slots)
      unit = value&.repository_stock_unit_item&.data.to_s.strip
      return { vials: nil, note: 'no stock entered' } unless value&.amount
      return { vials: nil, note: "#{ItemUses.amount_text(value.amount, unit)}, not counted as vials" } unless %w(vial vials).include?(unit.downcase)

      missing = value.amount - slots
      { vials: value.amount, note: ("#{number(missing)} without a recorded slot" if missing.positive?),
        warning: ("The boxes show #{slots}, the stock says #{number(value.amount)}: correct the box or the stock." if missing.negative?) }
    end

    def texts(ids)
      cells = ::RepositoryCell.joins(:repository_column).where(repository_row_id: ids).where('LOWER(TRIM(repository_columns.name)) IN (?)', COLUMNS)
                              .order(:repository_column_id).select('repository_cells.*, LOWER(TRIM(repository_columns.name)) AS column_name').includes(:value).to_a
      { 'RepositoryListValue' => :repository_list_item, 'RepositoryStatusValue' => :repository_status_item }.each do |type, option|
        ActiveRecord::Associations::Preloader.new(records: cells.select { |cell| cell.value_type == type }.filter_map(&:value), associations: option).call
      end
      cells.each_with_object({}) do |cell, all|
        text = text(cell.value)
        (all[cell.repository_row_id] ||= {})[cell.column_name] ||= text if text.present?
      end
    end

    def text(value)
      case value
      when ::RepositoryTextValue then value.data
      when ::RepositoryListValue then value.repository_list_item&.data
      when ::RepositoryStatusValue then value.repository_status_item&.status   # its `data` starts with the icon
      when ::RepositoryNumberValue then number(value.data)                    # `formatted` pads: 12.00
      when ::RepositoryDateValue then value.data&.to_date&.iso8601
      end
    end

    # { lot id => [[box id, [row, column]], ...] }
    def slots(ids)
      ::StorageLocationRepositoryRow.kept.where(repository_row_id: ids).joins(:storage_location).merge(::StorageLocation.kept)
                                    .where("storage_locations.metadata->>'display_type' = 'grid'").order(:id)
                                    .pluck(:repository_row_id, :storage_location_id, Arel.sql('storage_location_repository_rows.metadata'))
                                    .select { |_, _, metadata| metadata['position'].present? }
                                    .group_by(&:first).transform_values { |all| all.map { |_, box, metadata| [box, metadata['position'].map(&:to_i)] } }
    end

    # Two racks can both have a "Box 3": the full path.
    def path(box)
      @places ||= ::StorageLocation.kept.pluck(:id, :parent_id, :name).to_h { |id, parent, name| [id, [parent, name]] }
      names = []
      while (parent, name = @places[box]) && names.size < 20
        names.unshift(name)
        box = parent
      end
      names.join(' / ')
    end
  end
end
