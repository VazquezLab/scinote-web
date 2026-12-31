# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module ProtocolImport
    # "Name := expression" header cells to column formulas (tables.metadata.obtFormulas), checked with the same evaluator the
    # save uses (TableFormulas.check). A column that cannot be applied stays as a plain empty column and its expression is
    # returned in `rejected`. No other cell may look like a formula.
    module Formulas
      UNAVAILABLE = /could not be calculated/

      module_function

      # -> [rows, metadata, rejected ["Name := expr"], warnings]
      def apply(rows, enabled: true)
        header = rows.first.dup
        columns = {}   # index -> [name, expr]
        rejected = []
        warnings = []
        header.each_with_index do |cell, col|
          next unless cell.include?(':=')

          name, _, expr = cell.partition(':=')
          columns[col] = [name.strip, expr.strip]
          header[col] = name.strip
        end
        header = header.map { |cell| literal(cell, warnings) }
        dropped = false
        body = rows.drop(1).map do |row|
          row.each_with_index.map do |cell, col|
            next literal(cell, warnings) unless columns.key?(col)

            dropped ||= !cell.strip.empty?
            ''
          end
        end
        warnings << 'Values typed into computed columns were left out.' if dropped
        data = [header] + body

        names = header.map(&:strip)
        columns.keys.each do |col|
          name, expr = columns[col]
          reason = if !enabled then 'more than 20 tables with formulas'
                   elsif name.empty? || name.match?(/[\[\]|]|:=/) then 'the column name is empty or has [ ] or |'
                   elsif expr.empty? then 'the formula is empty'
                   elsif names.count(name) > 1 then 'two columns have this name'
                   end
          rejected << reject(columns, col, reason, warnings) if reason
        end

        metadata = check(data, columns, rejected, warnings)
        [data, metadata, rejected, warnings.uniq]
      end

      def reject(columns, col, reason, warnings)
        name, expr = columns.delete(col)
        warnings << "Column \"#{name}\": formula not applied (#{reason}); it is written under the table."
        "#{name} := #{expr}"
      end

      def check(data, columns, rejected, warnings)
        until columns.empty?
          metadata = { 'obtFormulas' => { 'v' => 1, 'headerRow' => 0, 'columns' => columns.values.to_h } }
          result = TableFormulas.check(contents: { 'data' => data }, metadata: metadata)
          raise Refused, 'The column formulas could not be checked, so nothing was imported. Try again.' if result.errors.grep(UNAVAILABLE).any?
          return metadata if result.errors.empty? && result.warnings.empty?

          problems = columns.to_h do |col, (name, _)|
            message = result.errors.find { |e| e.start_with?("formula of \"#{name}\": ") }&.delete_prefix("formula of \"#{name}\": ") ||
                      result.warnings.find { |w| w.start_with?("#{name}: ") }&.delete_prefix("#{name}: ")
            [col, message]
          end.compact
          if problems.empty?
            return metadata if result.errors.empty?

            columns.keys.each { |col| rejected << reject(columns, col, result.errors.first, warnings) }
          else
            problems.each { |col, message| rejected << reject(columns, col, message, warnings) }
          end
        end
        {}
      end

      # a cell starting with "=" is a per-cell formula in the table component, ":=" a column formula: neither may come in
      def literal(cell, warnings)
        out = cell
        if out.start_with?('=')
          out = " #{out}"
          warnings << 'A table cell starting with "=" was kept as text (a space was added).'
        end
        if out.include?(':=')
          out = out.gsub(':=', ': =')
          warnings << 'A ":=" outside a column header was kept as text (": =").'
        end
        out
      end
    end
  end
end
