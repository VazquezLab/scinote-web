# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'stock_gate'
require_relative 'stock_guards'

module OpenbenchTaskLayout
  # Aliquots (owner 2026-12-28): stock keeps container sizes apart - "10x 1L bottles of DPBS; one bottle makes 10x 100mL aliquots,
  # another 100x 10mL aliquots: the stock shows 8x 1L bottles, 10x 100mL, 100x 10mL - it should not collapse them."
  # Each size is its own row, a child of the source row, named "<source> - <size> aliquot", its stock a count in a counted unit.
  # "Make aliquots" takes containers off the source and adds them to that size's row (created as a copy of the source, or reused),
  # in one StockGate transaction with a ledger entry on both. The item card shows the whole family, never collapsed.
  module Aliquots
    SIZE_UNITS = %w(uL mL L ug mg g).freeze
    SEPARATOR = ' - '
    SUFFIX = ' aliquot'

    module_function

    def size_text(amount, unit) = "#{StockGuards.quantity(amount, nil)} #{unit}"
    def name_for(source, size) = "#{source.name}#{SEPARATOR}#{size}#{SUFFIX}"

    # The family an item belongs to: [source, its aliquot rows]. An aliquot row's source is its parent whose name it extends.
    def family(item)
      source = parent_source(item) || item
      rows = ::RepositoryRow.where(id: ::RepositoryRowConnection.where(parent_id: source.id).select(:child_id), archived: false)
                            .select { |row| row.name.start_with?("#{source.name}#{SEPARATOR}") && row.name.end_with?(SUFFIX) }
      [source, rows.sort_by { |row| [-size_value(row, source), row.name] }]   # largest first, as people list them
    end

    FACTORS = { 'uL' => 1e-6, 'mL' => 1e-3, 'L' => 1.0, 'ug' => 1e-9, 'mg' => 1e-6, 'g' => 1e-3 }.freeze

    # The size in the row's name ("<source> - 100 mL aliquot") in litres or kilograms, for ordering; 0 if unreadable.
    def size_value(row, source)
      text = row.name.delete_prefix("#{source.name}#{SEPARATOR}").delete_suffix(SUFFIX)
      number, unit = text.split(' ', 2)
      Float(number) * FACTORS.fetch(unit.to_s, 0)
    rescue ArgumentError, TypeError
      0
    end

    def parent_source(item)
      return unless item.name.end_with?(SUFFIX)

      ::RepositoryRow.where(id: ::RepositoryRowConnection.where(child_id: item.id).select(:parent_id))
                     .find { |parent| item.name.start_with?("#{parent.name}#{SEPARATOR}") }
    end

    # For the item card: the breakdown and what the form needs. nil when the item has no counted stock and is no aliquot.
    def card(item, user)
      source, rows = family(item)
      lines = ([source] + rows).filter_map do |row|
        snap = StockGuards.snapshot(StockGuards.stock_value_id(row.id))
        next unless snap

        { id: row.id, name: row.name, code: row.code, stock: StockGuards.quantity(snap.amount, snap.unit), this: row.id == item.id,
          url: Rails.application.routes.url_helpers.repository_path(row.repository_id, landing_page: true, row_id: row.id) }
      end
      snap = StockGuards.snapshot(StockGuards.stock_value_id(source.id))
      column = source.repository.repository_stock_column
      units = column ? column.repository_stock_unit_items.select { |u| ItemUses.counted?(u.data) }.map { |u| [u.id, u.data] } : []
      return unless rows.any? || (snap && ItemUses.counted?(snap.unit)) # nothing to show for measured stock without aliquots

      { source_id: source.id, source: source.name, lines: lines, size_units: SIZE_UNITS, units: units,
        default_unit: (units.find { |_, d| d.casecmp?('aliquot') } || units.find { |_, d| d.casecmp?('tube') } || units.first)&.first,
        can_make: !snap.nil? && ItemUses.counted?(snap.unit) && snap.amount.positive? && InUse.permitted?(user, source, stock: true) && InUse.active?(source),
        source_stock: snap && StockGuards.quantity(snap.amount, snap.unit), source_revision: snap&.revision }
    end

    # used: containers of the source taken; size: amount + unit of one aliquot; count: aliquots made; unit_id: their counted unit.
    def make!(source, user, used:, size_amount:, size_unit:, count:, unit_id:, revision: nil)
      used = whole(used, 'source containers')
      count = whole(count, 'aliquots')
      amount = StockConsumption.parse_decimal(size_amount.to_s)
      raise StockGate::Refused, 'Give the size of one aliquot. Nothing was saved.' unless amount&.positive?
      raise StockGate::Refused, "Choose the size unit (#{SIZE_UNITS.join(', ')}). Nothing was saved." unless SIZE_UNITS.include?(size_unit.to_s)

      StockGate.transaction do
        source = ::RepositoryRow.find_by(id: source.id)
        raise StockGate::StaleStock, 'This item no longer exists. Nothing was saved.' unless source && InUse.active?(source)

        value_id = StockGuards.stock_value_id(source.id)
        snap = StockGuards.snapshot(value_id)
        raise StockGate::Refused, "#{source.name} has no stock to make aliquots from. Nothing was saved." unless snap && ItemUses.counted?(snap.unit)
        StockGuards.check_revision!(source.name, snap, revision) if revision.present?
        if used > snap.amount
          raise StockGate::Refused, "There are only #{StockGuards.quantity(snap.amount, snap.unit)} of #{source.name}. Nothing was saved."
        end

        unit = source.repository.repository_stock_column&.repository_stock_unit_items&.find_by(id: unit_id)
        raise StockGate::Refused, 'Choose the container of the aliquots (a counted unit). Nothing was saved.' unless unit && ItemUses.counted?(unit.data)

        size = size_text(amount, size_unit)
        row = family(source).last.find { |r| r.name == name_for(source, size) }
        made = row.nil?
        row ||= new_row!(source, size, user)
        add!(row, count, unit, user, "Made from #{used} #{snap.unit} of #{source.name} (#{source.code})")
        ::RepositoryStockValue.find(value_id).update_data!(
          { amount: snap.amount - used, unit_item_id: snap.unit_id, revision: snap.revision,
            comment: "#{used} #{snap.unit} made into #{count} x #{size} aliquot (#{row.code})" }, user
        )
        { row: row, made: made, text: "#{count} x #{size} aliquot #{made ? 'made' : 'added'} (#{row.name}); #{source.name}: #{used} #{snap.unit} taken." }
      end
    end

    def whole(value, what)
      number = Integer(value.to_s, 10)
      raise ArgumentError unless number.positive? && number <= 10_000

      number
    rescue ArgumentError, TypeError
      raise StockGate::Refused, "The number of #{what} must be a whole number from 1 to 10000. Nothing was saved."
    end

    # A copy of the source (cells, Owner = the person, as Duplicate makes it) with the source as its only parent and no stock yet.
    def new_row!(source, size, user)
      before = ::RepositoryRow.where(repository_id: source.repository_id).maximum(:id).to_i
      ::RepositoryActions::DuplicateRows.new(user, source.repository, [source.id]).call
      row = ::RepositoryRow.where(repository_id: source.repository_id).where('id > ?', before).order(:id).last
      raise StockGate::Refused, "Could not make the aliquot row of #{source.name}. Nothing was saved." unless row

      row.update!(name: name_for(source, size), last_modified_by: user)
      ::RepositoryRowConnection.where(child_id: row.id).where.not(parent_id: source.id).destroy_all
      ::RepositoryRowConnection.find_or_create_by!(parent_id: source.id, child_id: row.id) { |c| c.created_by = user; c.last_modified_by = user }
      ::RepositoryCell.where(repository_row_id: row.id, value_type: 'RepositoryStockValue').destroy_all
      ::RepositoryRow.find(row.id)
    end

    def add!(row, count, unit, user, comment)
      value_id = StockGuards.stock_value_id(row.id)
      snap = StockGuards.snapshot(value_id)
      if snap
        unless snap.unit_id == unit.id
          raise StockGate::Refused, "#{row.name} is counted in #{snap.unit}; choose #{snap.unit} for these aliquots. Nothing was saved."
        end

        ::RepositoryStockValue.find(value_id).update_data!({ amount: snap.amount + count, unit_item_id: unit.id, revision: snap.revision, comment: comment }, user)
      else
        ::RepositoryStockValue.create!(amount: count, repository_stock_unit_item: unit, created_by: user, last_modified_by: user, comment: comment,
                                       repository_cell_attributes: { repository_row: row, repository_column: row.repository.repository_stock_column })
      end
    end
  end
end
