# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'stock_gate'

module OpenbenchTaskLayout
  # Fixes for SciNote's inventory import (core RepositoryImportParser::Importer, app/utilities/repository_import_parser/importer.rb).
  # Installed from the engine's to_prepare block, so they are re-applied after every code reload. CHECK ON EVERY SCINOTE UPGRADE:
  # they depend on Importer#run (no arguments, returns the result already serialized by import_rows!), on the preview flag
  # being @preview, on Importer#import_row(repository_row, values) returning nil when it rolled its row back and the row with
  # import_status 'invalid' otherwise, on the preview only validating rows and building (not saving) cells/values, on
  # Importer#fetch_columns filling @columns (one entry per spreadsheet column, nil if unmapped) and @sheet being the Roo sheet
  # that import_rows! passes to SpreadsheetParser.parse_row(row, sheet, header:, date_format:), on @columns holding the mapped
  # RepositoryColumn objects that Repository{Stock,List,Status,Checklist}Value.import_from_text read their options from, on
  # RepositoryStockValue.import_from_text(text, attributes) being called only by Importer#import_row (StockImportText
  # replaces it completely), and on Roo 3's Excelx cell classes (Cell::Number#cell_value/#format, Cell::DateTime, ERROR_VALUES).
  module InventoryImport
    # An import preview must not persist anything. Core previews by running the real import code, and
    # Repository{Stock,List,Status,Checklist}Value.import_from_text SAVE a new stock unit / list item / status / checklist item
    # for a label the column does not have yet. Run the whole preview in a transaction (a savepoint inside a caller's
    # transaction) and roll it back. The preview result is serialized before the rollback, so it still shows the new labels.
    module PreviewRollback
      def run
        return super unless @preview

        result = nil
        ::ActiveRecord::Base.transaction(requires_new: true) do
          result = super()
          raise ::ActiveRecord::Rollback
        end
        result
      end
    end

    # When the confirmed import rolls a row back (for example a malformed value in a later column), a stock unit / list item /
    # status / checklist item that row created is rolled back too, but stays cached, unsaved, on the mapped column. Later rows
    # would then reuse that phantom option (an existing item's update fails and is silently skipped). Drop the cached options
    # after such a row, so the next row reads them from the database again. (Before the preview stopped persisting new labels,
    # the preview had always saved them first, which hid this.)
    # The preview does the same per row: each row runs in a savepoint that is rolled back when the row ends invalid, so a label
    # created by an invalid row is not seen by later preview rows (near the 50-unit cap the preview would otherwise accept a
    # row that the confirmed import rejects, or the other way round). The preview only saves new labels inside a row, so the
    # rollback does not touch what the preview shows.
    module RolledBackRowReset
      private

      def import_row(*args)
        result = nil
        rolled_back = false
        if @preview
          ::ActiveRecord::Base.transaction(requires_new: true) do
            result = super(*args)
            rolled_back = result.nil? || result.import_status == 'invalid'
            raise ::ActiveRecord::Rollback if rolled_back
          end
        else
          result = super
          rolled_back = result.nil?
        end
        if rolled_back
          @columns.each do |column|
            column&.reload
          rescue ::ActiveRecord::RecordNotFound
            nil # deleted while the import runs: its remaining rows are skipped (ExistingStock)
          end
        end
        result
      end
    end

    # Spreadsheet column indices of the mapped stock columns, stored on the importer's own Roo sheet for XlsxStockCells. The
    # column-mapping step and the storage-location import open their own sheets, so they never see it.
    module StockColumnPositions
      private

      def fetch_columns(*)
        result = super
        if @sheet.is_a?(::Roo::Excelx)
          positions = @columns.each_index.select { |index| @columns[index]&.repository_stock_value? }
          @sheet.instance_variable_set(:@obt_stock_positions, positions)
        end
        result
      end
    end

    # The raw value of an Excel number cell in a stock column (or :invalid), see XlsxStockCells.
    XlsxStockNumber = Data.define(:raw)

    # Excel cells in a stock column: core gives a non-General number cell's DISPLAY text ("1,234", "1.23E+03" rounded from
    # 1234.5), some formats crash Roo's formatter, and a General error cell (#DIV/0!) becomes 0. For stock columns only, take
    # number and date/time cells out of the row before core formats them and pass XlsxStockNumber instead: the raw stored
    # number for plain number formats, :invalid for anything else (percent, currency, accounting with a symbol, custom
    # literals, dates/times, error values). Quantities with units are typed as text ("5 mL"); text cells go through core.
    module XlsxStockCells
      FORMATS = /\A(?:General|@|0+|0\.0+|#,##0(?:\.0+)?|0(?:\.0+)?E\+00|##0\.0E\+0)\z/i
      # Excel's built-in Number formats with negatives in parentheses / red (Roo 3 numFmtId 37-40).
      NEGATIVE_FORMATS = ['#,##0 ;(#,##0)', '#,##0 ;[Red](#,##0)', '#,##0.00;(#,##0.00)', '#,##0.00;[Red](#,##0.00)'].freeze

      def self.raw_for(cell)
        return :invalid unless cell.is_a?(::Roo::Excelx::Cell::Number)

        format = cell.format.to_s
        return :invalid unless FORMATS.match?(format) || NEGATIVE_FORMATS.include?(format)
        return :invalid if ::Roo::Excelx::ERROR_VALUES.include?(cell.cell_value)

        cell.cell_value
      end

      def parse_row(row, sheet, header: false, date_format: nil)
        positions = sheet.instance_variable_get(:@obt_stock_positions) if !header && sheet.is_a?(::Roo::Excelx)
        return super if positions.blank?

        copy = row.dup
        masked = {}
        positions.each do |index|
          cell = copy[index] if index < copy.length
          next unless cell.is_a?(::Roo::Excelx::Cell::Number) || cell.is_a?(::Roo::Excelx::Cell::DateTime)

          masked[index] = cell
          copy[index] = nil
        end
        values = super(copy, sheet, header: header, date_format: date_format)
        masked.each { |index, cell| values[index] = XlsxStockNumber.new(XlsxStockCells.raw_for(cell)) }
        values
      end
    end

    # The stock text grammar (amount, then unit), used by StockImportText. Returns nil for anything it does not accept.
    module StockText
      FORBIDDEN_CONTROL = /[[:cntrl:]&&[^\t\r\n]]/
      LINE_CONTROL = /[\t\r\n]/
      LEX = /\A(-?)([\d.,]+)(?:[eE]([+-]?\d{1,3}))?/
      # Right after the number: a digit/"."/"," (1.2.3, 1e1000, 1e3.5) or an unfinished/extra exponent (1e, 1e mL, 1e+, 1e3e).
      BAD_CONTINUATION = /\A(?:[[:digit:].,]|[eE](?:\z|[[:space:]+\-.,[:digit:]]))/
      PLAIN = /\A(?:\d+\.?\d*|\.\d+)\z/
      THOUSANDS_DECIMAL = /\A[1-9]\d{0,2}(?:,\d{3})+\.\d+\z/
      THOUSANDS = /\A[1-9]\d{0,2}(?:,\d{3})+\z/
      AMBIGUOUS = /\A[1-9]\d{0,2},\d{3}\z/
      DECIMAL_COMMA = /\A(?:0|[1-9]\d*),\d+\z/
      RAW = /\A[+-]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d{1,3})?\z/
      EDGE_SPACE = /\A[[:space:]]+|[[:space:]]+\z/

      module_function

      def max_length
        ::Constants::NAME_MAX_LENGTH + 64
      end

      # [amount, unit as core trims it, unit with all Unicode edge whitespace trimmed] or nil.
      def parse(text)
        text = text.encode(Encoding::UTF_8)
        return nil unless text.valid_encoding?
        return nil if text.length > max_length || text.match?(FORBIDDEN_CONTROL) || text.strip.match?(LINE_CONTROL)

        match = LEX.match(text)
        return nil unless match

        sign, mantissa, exponent = match.captures
        rest = match.post_match
        return nil if rest.match?(BAD_CONTINUATION)
        # "5.foo": the dot may belong to a configured ".foo"; require a separator after a bare trailing dot.
        return nil if mantissa.end_with?('.') && exponent.nil? && !rest.empty? && !rest.match?(/\A[[:space:]]/)

        digits = canonical(mantissa)
        return nil unless digits

        amount = checked(BigDecimal("#{sign}#{digits}#{"e#{exponent}" if exponent}"))
        amount && [amount, rest.strip, rest.gsub(EDGE_SPACE, '')]
      rescue ArgumentError, EncodingError
        nil
      end

      def raw_amount(raw)
        return nil unless raw.is_a?(String) && raw.length <= max_length && RAW.match?(raw)

        checked(BigDecimal(raw))
      rescue ArgumentError, EncodingError
        nil
      end

      def canonical(mantissa)
        commas = mantissa.count(',')
        if PLAIN.match?(mantissa) then mantissa.chomp('.')
        elsif commas.positive? && mantissa.include?('.') then mantissa.delete(',') if THOUSANDS_DECIMAL.match?(mantissa)
        elsif commas >= 2 then mantissa.delete(',') if THOUSANDS.match?(mantissa)
        elsif commas == 1 && !AMBIGUOUS.match?(mantissa) && DECIMAL_COMMA.match?(mantissa) then mantissa.tr(',', '.')
        end
      end

      # finite, not absurdly large, and at most 8 decimals (core's stock precision), checked after the exponent is applied
      def checked(amount)
        amount if amount.finite? && (amount.zero? || amount.exponent <= 100) && ::RepositoryStockValue.decimals_allowed?(amount)
      end

      def new_unit_ok?(unit)
        !unit.match?(/[[:digit:]]|[[:cntrl:]]/) && !unit.start_with?('.', ',', '-', '+')
      end
    end

    # Replaces core's RepositoryStockValue.import_from_text. Core took the longest number-looking prefix and the following run
    # of non-digits as the unit and silently dropped the rest ("1.2.3 mL" -> 1.2 + new unit "."; "5 cm2" -> 5 + new unit "cm").
    # Now: the amount must be a whole number token (StockText: plain, 1e3, 1,234.5, decimal comma 1,5; the ambiguous 1,234 is
    # rejected); the rest of the cell is looked up EXACTLY in the column's configured units (digits allowed: cm2, x10^6 cells);
    # an unknown unit is created as in core only if it has no digit and does not start with . , - +; a unit that cannot be
    # saved (50-unit cap) makes the cell invalid instead of importing the amount without its unit. nil => the importer reports
    # the row invalid ("incorrect format") in the preview and rolls it back on import.
    module StockImportText
      def import_from_text(text, attributes, _options = {})
        parsed = case text
                 when XlsxStockNumber
                   amount = text.raw == :invalid ? nil : StockText.raw_amount(text.raw)
                   amount && [amount, '', '']
                 when String then StockText.parse(text)
                 end
        return nil unless parsed

        amount, core_unit, unit = parsed
        value = new(attributes.merge(amount: amount))
        return value if core_unit.empty? && unit.empty?

        items = attributes.dig(:repository_cell_attributes, :repository_column).repository_stock_unit_items
        # Core's own trim first, so a configured label with edge non-breaking spaces still matches as in core.
        item = items.find { |i| i.data == core_unit } || items.find { |i| i.data == unit }
        if item.nil?
          return value if unit.empty?
          return nil unless StockText.new_unit_ok?(unit)

          item = items.new(data: unit, created_by: value.created_by, last_modified_by: value.last_modified_by)
          unless item.save
            items.delete(item) # an unsaved record: only drops it from the loaded association, so later rows cannot reuse it
            return nil
          end
        end
        value.repository_stock_unit_item = item
        value
      end
    end

    # Import never changes the stock of an existing item (stock_guards.rb: absolute writes need the revision they were based on, and a
    # spreadsheet has none). Same amount and unit: skipped. Anything else: the row is invalid in the preview and skipped by the
    # confirmed import. Items created by the import get their starting stock as before. Runs under the stock gate.
    module ExistingStock
      MESSAGE = 'Stock of existing items cannot be changed by import; leave Stock out of the mapping'

      private

      # A mapped column deleted between preview and import would be dropped silently: refuse the import with core's mapping error.
      def check_for_duplicate_columns
        super || begin
          ids = @mappings.map { |_, value| value.to_s.to_i }.select(&:positive?).uniq # 0, -1, do_not_import: not columns
          if @repository_columns.where(id: ids).count < ids.size
            { status: :error, total_rows_count: total_rows_count, updated_rows_count: 0, created_rows_count: 0 }
          end
        end
      end

      def import_row(repository_row, values)
        index = @columns.index { |column| column&.repository_stock_value? }
        return super unless index

        result = nil
        counts = [@created_rows_count, @updated_rows_count]
        ::ActiveRecord::Base.transaction(requires_new: true) do
          StockGate.take! unless @preview # a preview writes nothing and would hold the gate until its end
          mapped = @columns[index]
          fresh = ::RepositoryColumn.find_by(id: mapped.id, repository_id: @repository.id) if ::Repository.exists?(id: @repository.id)
          raise ::ActiveRecord::Rollback unless fresh

          @columns[index] = fresh
          if repository_row
            repository_row = ::RepositoryRow.active.where(repository_id: @repository.id)
                                            .includes(repository_cells: :value).find_by(id: repository_row.id)
            raise ::ActiveRecord::Rollback unless repository_row

            allowed = same_stock?(repository_row, fresh, values[index])
            raise ::ActiveRecord::Rollback unless allowed || @preview

            @columns[index] = nil # core skips unmapped columns
            result = super(repository_row, values)
            @columns[index] = fresh
            refuse_preview(result, counts) if result && !allowed
          else
            result = super(repository_row, values)
          end
          raise ::ActiveRecord::Rollback if result.nil?
        ensure
          @columns[index] ||= mapped
        end
        result
      end

      def refuse_preview(row, counts)
        @created_rows_count, @updated_rows_count = counts
        row.import_status = 'invalid'
        row.import_message = [row.import_message.presence, MESSAGE].compact.join(', ')
      end

      # true when the cell leaves the item's stock as it is.
      def same_stock?(row, column, value)
        value = try_decimal_to_string(value)
        stock = row.repository_cells.find { |cell| cell.repository_column_id == column.id }&.value
        return stock.nil? if value.blank?
        return false unless stock

        parsed = case value
                 when XlsxStockNumber
                   amount = value.raw == :invalid ? nil : StockText.raw_amount(value.raw)
                   amount && [amount, '', '']
                 when String then StockText.parse(value)
                 end
        return false unless parsed

        amount, core_unit, unit = parsed
        # A sheet exported now shows the exact amount (up to 8 decimals); one exported before 2026-12-27 showed it rounded to the
        # column's decimals, and re-importing that unchanged sheet must not change the stock either.
        old_export = stock.amount.round(column.metadata['decimals'].to_i)
        same_amount = amount == stock.amount || amount == BigDecimal(stock.formatted_value.to_s) || amount == old_export
        same_amount && (unit.empty? || [core_unit, unit].include?(stock.repository_stock_unit_item&.data))
      end
    end

    def self.install!
      importer = ::RepositoryImportParser::Importer
      importer.prepend(ExistingStock) unless importer < ExistingStock # inside RolledBackRowReset, which must see its nil result
      importer.prepend(PreviewRollback) unless importer < PreviewRollback
      importer.prepend(RolledBackRowReset) unless importer < RolledBackRowReset
      importer.prepend(StockColumnPositions) unless importer < StockColumnPositions
      parser = ::SpreadsheetParser.singleton_class
      parser.prepend(XlsxStockCells) unless parser < XlsxStockCells
      stock = ::RepositoryStockValue.singleton_class
      stock.prepend(StockImportText) unless stock < StockImportText
    end
  end
end
