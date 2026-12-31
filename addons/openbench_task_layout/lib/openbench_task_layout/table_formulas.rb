# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'open3'
require 'timeout'

module OpenbenchTaskLayout
  # Column formulas ("Name := expression") of step, result and protocol-template tables. The server calculates: every writer
  # (browser, API, imports, duplicate) goes through Table validation, which runs the one JavaScript evaluator in a bounded
  # subprocess (sync/evaluate.bundle.mjs) and writes plain values into `contents`.
  #
  # tables.metadata.obtFormulas = { "v" => 1, "headerRow" => 0, "columns" => { "Mass" => "[MW] * [Vol]" } }
  # Columns are keyed by name; every row below the header row is computed. Well plates have no formulas.
  module TableFormulas
    EVALUATOR = File.expand_path('../../sync/evaluate.bundle.mjs', __dir__)
    TIMEOUT = 3
    MAX_REPLY = 32 * 1024 * 1024
    CELL_CLASSES = %w(obt-computed obt-formula-head).freeze

    class EvaluatorError < StandardError; end

    # data / metadata: what a save would store. errors: would make the save fail. warnings: the save works, but a column shows
    # an error value (#REF, #CYCLE) or a "Name := ..." header was left as text.
    Result = Struct.new(:data, :metadata, :errors, :warnings)

    class << self
      # The "check only" entry point (template import preview): nothing is read from or written to the database.
      #   contents: { "data" => [[...]] } (Hash or JSON string); metadata: Hash (e.g. with "obtFormulas")
      def check(contents:, metadata: {})
        contents = JSON.parse(contents) if contents.is_a?(String)
        process(contents.to_h.deep_stringify_keys['data'], (metadata || {}).to_h.deep_stringify_keys)
      end

      # previous: [data, metadata] as stored, or nil for a new table
      def process(data, metadata, previous = nil)
        Run.new(data, metadata, previous).call
      end

      # [{ header:, rows:, columns: }] -> [{ "values" => { "index" => [...] }, "problems" => [...] }]
      def evaluate(tables)
        out = run(JSON.generate(tables: tables))
        JSON.parse(out).fetch('tables')
      rescue JSON::ParserError, KeyError
        raise EvaluatorError, 'unreadable reply'
      end

      private

      def run(input)
        node = ENV['OBT_NODE_BIN'].presence || 'node'
        Open3.popen3({ 'PATH' => ENV.fetch('PATH', '') }, node, '--max-old-space-size=256', EVALUATOR,
                     unsetenv_others: true, pgroup: true) do |stdin, stdout, stderr, process|
          writer = Thread.new do
            stdin.write(input)
          rescue IOError, Errno::EPIPE
            nil # the exit status tells
          ensure
            stdin.close unless stdin.closed?
          end
          readers = [stdout, stderr].map do |io|
            Thread.new do
              Thread.current.report_on_exception = false # closed under it after a timeout
              io.read(MAX_REPLY)
            end
          end
          Timeout.timeout(TIMEOUT) do
            out = readers.first.value
            raise EvaluatorError, "exit #{process.value.exitstatus}: #{readers.last.value.to_s[0, 500]}" unless process.value.success?

            writer.join
            out.to_s.force_encoding(Encoding::UTF_8)
          end
        rescue Timeout::Error
          raise EvaluatorError, "no reply within #{TIMEOUT} s"
        ensure
          kill(process)
        end
      rescue SystemCallError => e
        raise EvaluatorError, e.message
      end

      def kill(process)
        Process.kill('KILL', -process.pid) if process.alive?
      rescue Errno::ESRCH
        nil
      end
    end

    # One table through the steps of a save. Never changes its arguments.
    class Run
      def initialize(data, metadata, previous)
        @data = Array(data).map { |row| Array(row).dup }
        @metadata = (metadata || {}).deep_dup
        @previous = previous
        @errors = []
        @warnings = []
      end

      def call
        # an update that leaves obtFormulas out (API, browser) keeps the stored one; only "Name :=" removes a formula
        @metadata['obtFormulas'] = @previous[1]['obtFormulas'].deep_dup if !@metadata.key?('obtFormulas') && @previous&.dig(1, 'obtFormulas')
        stored = @metadata['obtFormulas']
        return result if stored.nil? && !shorthand_anywhere?
        return well_plate if @metadata['plateTemplate'].present? && @metadata['plateTemplate'].to_s != 'false'
        return invalid unless stored.nil? || valid?(stored)

        @columns = stored ? stored['columns'].dup : {}
        @header_row = stored ? stored['headerRow'] : nil
        stored.present? && @columns.present? ? follow_header : @columns.clear
        return result if @errors.any?

        read_shorthand
        return result if @errors.any?

        compute
        result
      end

      private

      def result
        Result.new(@data, @metadata, @errors, @warnings)
      end

      def well_plate
        @errors << 'column formulas are not available in well plates' if @metadata.dig('obtFormulas', 'columns').present?
        result
      end

      def invalid
        @errors << 'obtFormulas must be { "v": 1, "headerRow": n, "columns": { name: expression } }'
        result
      end

      def valid?(formulas)
        formulas.is_a?(Hash) && formulas['headerRow'].is_a?(Integer) && formulas['headerRow'] >= 0 &&
          (formulas['columns'] ||= {}).is_a?(Hash) &&
          formulas['columns'].all? { |name, expr| valid_name?(name) && expr.is_a?(String) }
      end

      def valid_name?(name)
        name.is_a?(String) && name.present? && name == name.strip && !name.match?(/[\[\]|]|:=/)
      end

      # "Name := expr" -> [name, expr], else nil
      def shorthand(cell)
        name, separator, expr = cell.to_s.partition(':=')
        name = name.strip
        separator.present? && valid_name?(name) ? [name, expr.strip] : nil
      end

      def shorthand_anywhere?
        @data.any? { |row| row.any? { |cell| cell.to_s.include?(':=') } }
      end

      def name_of(cell)
        shorthand(cell)&.first || cell.to_s.strip
      end

      def names_in(row)
        (@data[row] || []).map { |cell| name_of(cell) }
      end

      def width
        @data.map(&:size).max.to_i
      end

      # Header location, in this order: renamed cells of the stored header row (same dimensions); the stored row if it names a
      # formula column; else the row naming the most (for a stored table: only the same header row, moved); else columns were
      # deleted (narrower) or the header is gone (refused).
      def follow_header
        old_header = old_header_names
        rename_columns
        if names_in(@header_row).intersect?(@columns.keys)
          @columns.slice!(*names_in(@header_row)) if narrower? # here the header row is certain, rows may have gone too
          return
        end

        counts = @data.each_index.map { |row| (names_in(row) & @columns.keys).size }
        best = counts.index(counts.max) if counts.max.to_i.positive?
        # a data cell that happens to read like a column name is not the header
        if best && (old_header.nil? || names_in(best).compact_blank == old_header.compact_blank)
          @header_row = best
          return
        end

        if narrowed?
          @columns.clear
        else
          @errors << "the header row with #{@columns.keys.map { |n| "\"#{n}\"" }.join(', ')} is missing " \
                     '(to remove a formula, type "Name :=" in its header cell)'
        end
      end

      def old_header_names
        @previous&.first&.[](@header_row)&.map { |cell| name_of(cell) }
      end

      def narrower?
        old = @previous&.first
        old.present? && width < old.map { |row| Array(row).size }.max.to_i
      end

      # columns were removed (and no row)
      def narrowed?
        narrower? && @data.size >= @previous.first.size
      end

      def rename_columns
        old = @previous&.first
        return unless old && old.size == @data.size && old.map(&:size) == @data.map(&:size) && old[@header_row]

        old_names = old[@header_row].map { |cell| name_of(cell) }
        new_names = names_in(@header_row)
        # one edited header cell only: more than one change is another row or a pasted block, not a rename
        changed = old_names.zip(new_names).reject { |was, now| was == now }
        was, now = changed.first
        return if changed.size != 1 || was.blank? || !valid_name?(now) || old_names.include?(now) || new_names.include?(was)

        renames = { was => now }

        # the references of every formula follow, as typed otherwise
        @columns = @columns.to_h do |name, expr|
          [renames.fetch(name, name), expr.gsub(/\[([^\[\]|]*)\]/) { renames.key?(Regexp.last_match(1).strip) ? "[#{renames[Regexp.last_match(1).strip]}]" : Regexp.last_match(0) }]
        end
      end

      def blank_below?(row, col)
        @data.drop(row + 1).all? { |cells| cells[col].to_s.strip.empty? }
      end

      # "Name := expr" in the header row (no formulas yet: in any row with an empty column below)
      def read_shorthand
        rows = @columns.any? ? [@header_row] : @data.each_index.to_a
        @shorthand = {} # name -> [row, col, typed text]
        rows.each do |row|
          (@data[row] || []).each_with_index do |cell, col|
            name, expr = shorthand(cell)
            next unless name

            existing = @columns.key?(name)
            if expr.empty?
              next unless existing

              @columns.delete(name)
              @data[row][col] = name
            elsif existing || (row < @data.size - 1 && blank_below?(row, col))
              @shorthand[name] = [row, col, cell]
              @columns[name] = expr
              @data[row][col] = name
              @header_row = row
            elsif row < @data.size - 1
              @warnings << "\"#{name} :=\" was left as text: the column below is not empty"
            end
          end
          break if @columns.any? && @header_row == row
        end
      end

      def compute
        evaluation = evaluate if @columns.any?
        evaluation = (evaluate if @columns.any?) if evaluation && revert_unreadable(evaluation)
        return if @errors.any?
        return without_formulas if @columns.empty?

        @warnings.concat(evaluation['problems'].map { |p| "#{p['column']}: #{p['message']} (#{p['code']})" })
        computed = evaluation['values'].transform_keys(&:to_i)
        computed.each do |col, values|
          values.each_with_index do |value, i|
            row = @data[@header_row + 1 + i]
            row[col] = value if col < row.size
          end
        end
        @metadata['obtFormulas'] = { 'v' => 1, 'headerRow' => @header_row, 'columns' => @columns }
        rewrite_cells(computed)
      end

      # removed or deleted: keep the (empty) key, so that a second run does not bring the stored formulas back
      def without_formulas
        had_formulas = @metadata.key?('obtFormulas') || @previous&.dig(1, 'obtFormulas')
        @metadata['obtFormulas'] = { 'v' => 1, 'headerRow' => @header_row.to_i, 'columns' => {} } if had_formulas
        rewrite_cells({})
      end

      def evaluate
        TableFormulas.evaluate([{ header: names_in(@header_row), rows: input_rows, columns: @columns }]).first
      rescue EvaluatorError => e
        Rails.logger.error("obt formulas: #{e.message}")
        @errors << 'the column formulas could not be calculated; nothing was saved'
        nil
      end

      # A new "Name := ..." that cannot be read stays as typed; a broken replacement of a formula is refused.
      def revert_unreadable(evaluation)
        broken = evaluation['problems'].select { |p| p['code'] == '#SYNTAX' }
        reverted = false
        broken.each do |problem|
          name = problem['column']
          row, col, typed = @shorthand[name]
          if typed && !@previous&.dig(1, 'obtFormulas', 'columns', name)
            @data[row][col] = typed
            @columns.delete(name)
            @warnings << "\"#{typed}\" was left as text: #{problem['message']}"
            reverted = true
          else
            @errors << "formula of \"#{name}\": #{problem['message']}"
          end
        end
        reverted && @errors.empty?
      end

      # per-cell "=" formulas used as inputs: the value the browser calculated, else #VALUE
      def input_rows
        calculated = cell_entries.to_h { |cell| [[cell['row'], cell['col']], cell['calculated']] }
        @data.drop(@header_row + 1).each_with_index.map do |row, i|
          row.each_with_index.map do |cell, col|
            next cell.to_s unless cell.to_s.start_with?('=')

            value = calculated[[@header_row + 1 + i, col]]
            value.nil? || value.to_s.start_with?('=') ? '#VALUE' : value.to_s
          end
        end
      end

      def cell_entries
        cells = @metadata['cells']
        cells = cells.values if cells.is_a?(Hash) # legacy format
        Array(cells).grep(Hash)
      end

      # Replaces the add-on's cell entries; other classes (alignment) stay.
      def rewrite_cells(computed)
        return if computed.empty? && cell_entries.none? { |c| c['className'].to_s.split.intersect?(CELL_CLASSES) }

        cells = {}
        cell_entries.each do |entry|
          entry = entry.dup
          classes = entry['className'].to_s.split
          if classes.intersect?(CELL_CLASSES)
            classes -= CELL_CLASSES
            entry.except!('readOnly', 'calculated', 'obtExpr')
          end
          entry['className'] = classes.join(' ')
          cells[[entry['row'], entry['col']]] = entry
        end
        computed.each do |col, values|
          add_cell(cells, @header_row, col, 'obt-formula-head', 'obtExpr' => @columns[name_of(@data[@header_row][col])])
          values.each_with_index do |value, i|
            add_cell(cells, @header_row + 1 + i, col, 'obt-computed', 'readOnly' => true, 'calculated' => value)
          end
        end
        @metadata['cells'] = cells.values
      end

      def add_cell(cells, row, col, class_name, extra)
        entry = cells[[row, col]] ||= { 'row' => row, 'col' => col, 'className' => '' }
        entry.except!('calculated')
        entry['className'] = "#{entry['className']} #{class_name}".strip
        entry.merge!(extra)
      end
    end

    # Table callbacks. before_validation (not before_save), so that a failure is a 422 and the size validation sees the result.
    module Model
      extend ActiveSupport::Concern

      included do
        before_validation :obt_compute_columns
        validate :obt_column_formulas_valid
      end

      private

      def obt_compute_columns
        return unless new_record? || will_save_change_to_contents? || will_save_change_to_metadata?

        input = [contents, attributes['metadata']]
        return if @obt_formula_done == input

        @obt_formula_errors = []
        data = obt_data(contents)
        return unless data

        previous = obt_previous
        current = (metadata || {}).as_json # plain Hash, also for controller parameters
        meta = current
        meta = obt_drop_stale_calculated(meta, data) if will_save_change_to_contents? && !new_record?
        outcome = TableFormulas.process(data, meta, previous)
        @obt_formula_errors = outcome.errors
        return if outcome.errors.any?

        self.contents = JSON.generate(JSON.parse(contents_utf_8).merge('data' => outcome.data)) if outcome.data != data
        self.metadata = outcome.metadata if outcome.metadata != current
        @obt_formula_done = [contents, attributes['metadata']]
      end

      def obt_column_formulas_valid
        Array(@obt_formula_errors).each { |message| errors.add(:base, message) }
      end

      def obt_data(raw)
        data = JSON.parse(raw.to_s.dup.force_encoding(Encoding::UTF_8))['data']
        data if data.is_a?(Array) && data.all?(Array)
      rescue JSON::ParserError, TypeError, EncodingError
        nil # not ours to judge: core's validations and readers deal with it
      end

      def obt_previous
        return if new_record?

        data = obt_data(attribute_in_database(:contents))
        meta = attribute_in_database(:metadata)
        meta = JSON.parse(meta) if meta.is_a?(String)
        data && [data, meta || {}]
      end

      # a "calculated" value of a cell that no longer holds a formula would win over the new content in reports
      def obt_drop_stale_calculated(meta, data)
        cells = meta['cells']
        return meta unless cells.is_a?(Array)

        stale = ->(c) { c.is_a?(Hash) && c.key?('calculated') && !data.dig(c['row'].to_i, c['col'].to_i).to_s.start_with?('=') }
        return meta if cells.none?(&stale)

        meta.merge('cells' => cells.map { |c| stale.call(c) ? c.except('calculated') : c })
      end
    end
  end

  # DOCX reports: core's HTML-to-Word converter keeps only <td> cells, so the header row of every Notes table (Tiptap writes <th>),
  # and with it a column formula's name and formula line, was dropped. Header cells are converted as ordinary cells.
  module DocxHeaderCells
    private

    def tiny_mce_table_element(table_element)
      table = table_element.dup(1)   # a copy: the caller's document stays as it was
      table.css('th').each { |cell| cell.name = 'td' }
      super(table)
    end
  end
end
