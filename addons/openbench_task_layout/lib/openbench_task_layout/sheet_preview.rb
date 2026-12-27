# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'csv'
require 'zip'

module OpenbenchTaskLayout
  # Reads a CSV / TSV / TXT / XLSX attachment into a small table of text for the file viewer's grid (sheet_previews_controller.rb,
  # packs/obt_sheet_preview.js). Read-only; values only (no formatting, merged cells or charts; formulas show their saved result).
  # Everything a file can make expensive is capped: file size, rows, columns, cell text, cells, and for XLSX the real (not declared)
  # decompressed size of every archive entry.
  module SheetPreview
    EXTENSIONS = %w(csv tsv txt xlsx).freeze
    MAX_BYTES = 10 * 1024 * 1024
    MAX_ROWS = 2_000
    MAX_COLUMNS = 100
    MAX_CELL = 500
    MAX_CELLS = 200_000
    MAX_LINE = 1024 * 1024
    SNIFF_BYTES = 64 * 1024
    ZIP_LIMITS = { entries: 2_000, total: 100 * 1024 * 1024, entry: 50 * 1024 * 1024, shared: 20 * 1024 * 1024, sheets: 50 }.freeze
    BIG_XML = %w(xl/sharedStrings.xml xl/styles.xml).freeze

    # A file that cannot be shown as a table; the message is shown to the user as plain text.
    class Unreadable < StandardError; end

    module_function

    def extension(asset) = asset.file.filename.extension.to_s.downcase

    # true when the viewer should show this attachment as a table (the controller also leaves WOPI and PDF previews alone)
    def applies?(asset)
      asset.file.attached? && EXTENSIONS.include?(extension(asset)) && asset.file.byte_size.to_i.between?(1, MAX_BYTES)
    end

    # { sheets:, sheet:, rows:, columns:, truncated: { rows:, columns:, cells: }, separator: }
    def read(asset, sheet: 0)
      if extension(asset) == 'xlsx'
        asset.file.blob.open { |file| xlsx(file.path, sheet.to_i) }
      else
        text_table(asset.file.blob.download, extension(asset))
      end
    end

    def text_table(bytes, ext)
      text = decode(bytes)
      raise Unreadable, 'A line in this file is too long to show as a table. Download it to open it.' if text.each_line.any? { |l| l.bytesize > MAX_LINE }

      separator = separator_for(text[0, SNIFF_BYTES], ext)
      table = Table.new
      CSV.new(text, col_sep: separator, liberal_parsing: true).each do |row|
        break unless table.add(row)
      end
      table.result(sheets: [], sheet: 0, separator: separator)
    rescue CSV::MalformedCSVError
      raise Unreadable, 'Could not read this file as a table. Download it to open it.'
    end

    # UTF-8 (BOM stripped), UTF-16 with a BOM, else Windows-1252 (old instrument exports); NUL bytes otherwise mean a binary file.
    def decode(bytes)
      bytes = bytes.b
      if bytes.start_with?("\xFF\xFE".b) || bytes.start_with?("\xFE\xFF".b)
        enc = bytes.start_with?("\xFF\xFE".b) ? Encoding::UTF_16LE : Encoding::UTF_16BE
        return bytes.byteslice(2..).force_encoding(enc).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      end
      raise Unreadable, 'This file is not a text table. Download it to open it.' if bytes.include?("\x00".b)

      bytes = bytes.byteslice(3..) if bytes.start_with?("\xEF\xBB\xBF".b)
      utf8 = bytes.dup.force_encoding(Encoding::UTF_8)
      utf8.valid_encoding? ? utf8 : bytes.force_encoding(Encoding::Windows_1252).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
    end

    # .tsv: tab. Otherwise the separator that splits the first line into the most fields (tab / semicolon / comma); .txt prefers tab
    # on a tie, like core's import (which reads .txt as tab-separated).
    def separator_for(sample, ext)
      return "\t" if ext == 'tsv'

      first = sample.each_line.first.to_s
      candidates = ext == 'txt' ? ["\t", ';', ','] : [',', ';', "\t"]
      best = candidates.max_by { |c| [first.count(c), -candidates.index(c)] }
      first.count(best).positive? ? best : candidates.first
    end

    def xlsx(path, sheet)
      check_zip!(path)
      book = Roo::Excelx.new(path)
      names = book.sheets
      raise Unreadable, 'This workbook has too many sheets to show.' if names.size > ZIP_LIMITS[:sheets]

      sheet = 0 unless sheet.between?(0, names.size - 1)
      table = Table.new
      book.each_row_streaming(sheet: names[sheet], pad_cells: true) do |cells|
        break unless table.add(cells.map { |cell| cell_text(cell) })
      end
      table.result(sheets: names, sheet: sheet, separator: nil)
    rescue Zip::Error, Nokogiri::XML::SyntaxError, ArgumentError, TypeError, NoMethodError, Roo::Error
      raise Unreadable, 'Could not read this workbook. Download it to open it.'
    end

    # Declared sizes in a zip can lie: inflate every entry, count the real bytes, stop at the limits.
    def check_zip!(path)
      total = 0
      Zip::File.open(path) do |zip|
        raise Unreadable, 'This workbook has too many parts to show.' if zip.size > ZIP_LIMITS[:entries]

        zip.each do |entry|
          next unless entry.file?

          limit = BIG_XML.include?(entry.name) ? ZIP_LIMITS[:shared] : ZIP_LIMITS[:entry]
          size = 0
          stream = entry.get_input_stream
          while (chunk = stream.read(64 * 1024))
            size += chunk.bytesize
            total += chunk.bytesize
            raise Unreadable, 'This workbook is too large to show. Download it to open it.' if size > limit || total > ZIP_LIMITS[:total]
          end
        end
      end
    rescue Zip::Error
      raise Unreadable, 'Could not read this workbook. Download it to open it.'
    end

    def cell_text(cell)
      return '' if cell.nil? || cell.value.nil?

      value = cell.value
      return value.iso8601 if value.is_a?(Date) || value.is_a?(DateTime) || value.is_a?(Time)
      # a number in the General format: as stored (Roo's formatted value rounds it to an integer), like core's import parser
      return number_text(value) if cell.is_a?(Roo::Excelx::Cell::Number) && [nil, '', 'General'].include?(cell.format)

      begin
        cell.formatted_value.to_s
      rescue StandardError
        value.to_s
      end
    end

    def number_text(value)
      return value.to_s unless value.is_a?(Numeric)

      text = value.is_a?(Float) ? value.to_s : value.to_d.to_s('F')
      text.sub(/\.0\z/, '')
    end

    # Collects rows within the limits and remembers what was cut.
    class Table
      def initialize
        @rows = []
        @columns = 0
        @cells = 0
        @cut = { rows: false, columns: false, cells: false }
      end

      # false when no more rows should be read
      def add(row)
        if @rows.size >= MAX_ROWS || @cells >= MAX_CELLS
          @cut[@rows.size >= MAX_ROWS ? :rows : :cells] = true
          return false
        end
        values = Array(row)
        @cut[:columns] = true if values.size > MAX_COLUMNS
        values = values.first(MAX_COLUMNS).map { |v| cut(v.to_s) }
        values.pop while values.any? && values.last.empty? # trailing empty cells (padding)
        @columns = [@columns, values.size].max
        @cells += values.size
        @rows << values
        true
      end

      def result(sheets:, sheet:, separator:)
        @rows.pop while @rows.any? && @rows.last.empty? # trailing empty rows
        { sheets: sheets, sheet: sheet, rows: @rows, columns: @columns, truncated: @cut, separator: separator }
      end

      private

      def cut(text)
        text = text.delete("\u0000")
        text.length > MAX_CELL ? "#{text[0, MAX_CELL - 1]}…" : text
      end
    end
  end
end
