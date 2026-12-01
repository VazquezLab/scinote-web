# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Inventory import must reject a malformed stock cell instead of truncating it (StrictStockText in
# lib/openbench_task_layout/inventory_import.rb).
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/inventory_import_stock_text_check.rb
# Creates disposable synthetic inventories in the current database, runs SciNote's import service (preview, then the
# confirmed import) on CSV and XLSX files, and deletes the inventories afterwards. Any failed assertion => exit 1.
require 'csv'
require 'tmpdir'
ActiveRecord::Base.logger = nil

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end

USER = User.find_by!(email: 'admin@example.org')
REPOS = []

def import(path, mappings, repo, preview)
  RepositoryImportParser::Importer.new(SpreadsheetParser.open_spreadsheet(File.open(path)), mappings, USER,
                                       repo.reload, true, true, preview).run
end

# { row name => { 'status', 'message', column id => formatted_value } } from a preview result, after a JSON round trip.
def preview_table(result)
  json = JSON.parse(result.to_json)
  cells = json.dig('changes', 'included').to_h { |c| [c['id'], c['attributes']] }
  json.dig('changes', 'data').to_h do |row|
    ids = row.dig('relationships', 'repository_cells', 'data').map { |c| c['id'] }
    [row.dig('attributes', 'name'),
     ids.to_h { |id| [cells[id]['repository_column_id'], cells[id]['formatted_value']] }
        .merge('status' => row.dig('attributes', 'import_status'), 'message' => row.dig('attributes', 'import_message'))]
  end
end

def new_inventory(label)
  repo = Repository.create!(name: "OBT QA Stock Text #{label} #{Time.now.to_i}", team: USER.teams.first, created_by: USER)
  REPOS << repo
  stock = RepositoryColumn.create!(repository: repo, name: 'QA Stock', data_type: 'RepositoryStockValue', created_by: USER,
                                   metadata: { decimals: '2' })
  %w(mL cm2 .foo).each do |unit|
    RepositoryStockUnitItem.create!(repository_column: stock, data: unit, created_by: USER, last_modified_by: USER)
  end
  [repo, stock]
end

def units(stock) = RepositoryStockUnitItem.where(repository_column_id: stock.id).pluck(:data).sort

# { name => [amount as string, unit or nil] } read fresh from the database.
def stored(repo)
  RepositoryRow.where(repository_id: repo.id).includes(repository_cells: :value).to_h do |row|
    value = row.repository_cells.find { |c| c.value.is_a?(RepositoryStockValue) }&.value
    [row.name, value && [value.amount.to_s('F'), value.repository_stock_unit_item&.data]]
  end
end

INCORRECT = I18n.t('activerecord.errors.models.repository_cell.incorrect_format').downcase
INITIAL_UNITS = ['.foo', 'cm2', 'mL'].freeze
STRING_ROWS = [['QA Imported Good', '0.75 mL'], ['QA Imported Bad', '1.2.3 mL'], ['QA Digit Unit', '5 cm2'],
               ['QA New Unit', '2 QA vials']].freeze

# Preview, then confirm; expected: { name => [preview formatted_value or :invalid, stored [amount, unit] or nil] }.
def run_file(label, path, repo, stock, expected)
  mappings = { '0' => '-1', '1' => stock.id.to_s }
  table = preview_table(import(path, mappings, repo, true))
  expected.each do |name, (shown, _)|
    row = table[name] || {}
    ok = if shown == :invalid
           row['status'] == 'invalid' && row['message'].to_s.include?(INCORRECT)
         else
           row['status'] == 'created' && row[stock.id] == shown
         end
    check "#{label} preview #{name}: #{shown.inspect}", ok, row.inspect
  end
  check "#{label} preview persisted no unit", units(stock) == INITIAL_UNITS, units(stock).inspect
  result = import(path, mappings, repo, false)
  valid = expected.reject { |_, (shown, _)| shown == :invalid }
  check "#{label} import status ok, #{valid.size} created", result[:status] == :ok && result[:created_rows_count] == valid.size,
        result.except(:changes).inspect
  check "#{label} import stored only the valid rows, exact amounts and units",
        stored(repo) == valid.transform_values(&:last), stored(repo).inspect
  check "#{label} import created only the new valid unit", units(stock) == ['.foo', 'QA vials', 'cm2', 'mL'], units(stock).inspect
end

dir = Dir.mktmpdir('obt-stock-text')
begin
  # (a) Parser matrix: nil = rejected, else [amount, unit]. Rows rolled back.
  _, stock = new_inventory('Matrix')
  matrix = {
    '0.75 mL' => ['0.75', 'mL'], '0.75mL' => ['0.75', 'mL'], '2 QA vials' => ['2.0', 'QA vials'], '5' => ['5.0', nil],
    '12 ' => ['12.0', nil], '.5 mL' => ['0.5', 'mL'], '5. mL' => ['5.0', 'mL'], '1.' => ['1.0', nil], '-3 mL' => ['-3.0', 'mL'],
    '7 µL' => ['7.0', 'µL'], '5 mL.' => ['5.0', 'mL.'], '150%' => ['150.0', '%'],
    '1.2.3 mL' => nil, '1,5 mL' => nil, '1,000 mL' => nil, '1e3 mL' => nil, '1.5e-3 mL' => nil, '5 2 mL' => nil,
    '3 mL 4' => nil, '5 .' => nil, '1,' => nil, '1.2. mL' => nil, '1.2.mL' => nil, '5 ,5 mL' => nil, "5 \0." => nil,
    '5 cm2' => nil, '5 .foo' => nil, 'abc' => nil, ' 4 mL' => nil, '+2 mL' => nil, "1 m\xFFL" => nil
  }
  ActiveRecord::Base.transaction do
    matrix.each do |text, want|
      value = RepositoryStockValue.import_from_text(
        text.dup, { created_by: USER, last_modified_by: USER, repository_cell_attributes: { repository_column: stock.reload } }
      )
      got = value && [value.amount.to_s('F'), value.repository_stock_unit_item&.data]
      check "parse #{text.inspect} => #{want.inspect}", got == want, got.inspect
    end
    raise ActiveRecord::Rollback
  end

  # (b) CSV.
  repo, stock = new_inventory('CSV')
  path = File.join(dir, 'qa_stock.csv')
  File.write(path, CSV.generate { |csv| ([['Name', 'QA Stock']] + STRING_ROWS).each { |r| csv << r } })
  run_file('CSV', path, repo, stock,
           'QA Imported Good' => ['0.75 mL', ['0.75', 'mL']], 'QA Imported Bad' => [:invalid],
           'QA Digit Unit' => [:invalid], 'QA New Unit' => ['2.00 QA vials', ['2.0', 'QA vials']])

  # (c) XLSX: string cells plus numeric cells (General and formatted).
  repo, stock = new_inventory('XLSX')
  path = File.join(dir, 'qa_stock.xlsx')
  pkg = Axlsx::Package.new
  styles = pkg.workbook.styles
  pkg.workbook.add_worksheet(name: 'QA') do |ws|
    ws.add_row(['Name', 'QA Stock'])
    STRING_ROWS.each { |r| ws.add_row(r, types: %i(string string)) }
    ws.add_row(['QA General Float', 1.5], types: %i(string float))
    ws.add_row(['QA General Int', 2], types: %i(string integer))
    { 'QA Fixed 2dp' => ['0.00', 1.5], 'QA Thousands' => ['#,##0.00', 1234.5], 'QA Scientific' => ['0.00E+00', 1234.5] }
      .each { |name, (code, v)| ws.add_row([name, v], types: %i(string float), style: [nil, styles.add_style(format_code: code)]) }
  end
  pkg.serialize(path)
  sheet = SpreadsheetParser.open_spreadsheet(File.open(path))
  texts = SpreadsheetParser.spreadsheet_enumerator(sheet).drop(1).map do |row|
    SpreadsheetParser.parse_row(row, sheet).then { |r| [r[0], r[1].is_a?(BigDecimal) ? "#{r[1].to_s('F')} (BigDecimal)" : r[1]] }
  end
  puts "XLSX cells as parsed: #{texts.inspect}"
  run_file('XLSX', path, repo, stock,
           'QA Imported Good' => ['0.75 mL', ['0.75', 'mL']], 'QA Imported Bad' => [:invalid],
           'QA Digit Unit' => [:invalid], 'QA New Unit' => ['2.00 QA vials', ['2.0', 'QA vials']],
           'QA General Float' => ['1.50 ', ['1.5', nil]], 'QA General Int' => ['2.00 ', ['2.0', nil]],
           'QA Fixed 2dp' => ['1.50 ', ['1.5', nil]], 'QA Thousands' => [:invalid], 'QA Scientific' => [:invalid])

  # (b2) Rollback after an earlier cell of the same row saved a new label (list column mapped BEFORE the stock column).
  repo, stock = new_inventory('Rollback')
  kind = RepositoryColumn.create!(repository: repo, name: 'QA Kind', data_type: 'RepositoryListValue', created_by: USER)
  old_kind = RepositoryListItem.create!(repository_column: kind, data: 'QA old', created_by: USER, last_modified_by: USER)
  ml = stock.repository_stock_unit_items.find_by!(data: 'mL')
  existing = RepositoryRow.create!(repository: repo, name: 'QA Existing Sample', created_by: USER, last_modified_by: USER)
  RepositoryStockValue.create!(amount: 5, repository_stock_unit_item: ml, created_by: USER, last_modified_by: USER,
                               repository_cell_attributes: { repository_row: existing, repository_column: stock })
  RepositoryListValue.create!(repository_list_item: old_kind, created_by: USER, last_modified_by: USER,
                              repository_cell_attributes: { repository_row: existing, repository_column: kind })
  mappings = { '0' => '0', '1' => '-1', '2' => kind.id.to_s, '3' => stock.id.to_s }
  bad = [existing.code, 'QA Existing Sample', 'QA fresh', '1.2.3 mL']
  good = ['', 'QA Next Sample', 'QA fresh', '3 mL']
  both = File.join(dir, 'qa_rollback.csv')
  only_bad = File.join(dir, 'qa_rollback_bad.csv')
  File.write(both, CSV.generate { |csv| [['ID', 'Name', 'QA Kind', 'QA Stock'], bad, good].each { |r| csv << r } })
  File.write(only_bad, CSV.generate { |csv| [['ID', 'Name', 'QA Kind', 'QA Stock'], bad].each { |r| csv << r } })
  kinds = -> { RepositoryListItem.where(repository_column_id: kind.id).pluck(:data).sort }
  existing_values = lambda do
    row = RepositoryRow.includes(repository_cells: :value).find(existing.id)
    row.repository_cells.sort_by(&:repository_column_id).map { |c| c.value.formatted }
  end
  original = existing_values.call

  table = preview_table(import(both, mappings, repo, true))
  check 'rollback preview: existing item invalid (incorrect format)',
        table.dig('QA Existing Sample', 'status') == 'invalid' &&
        table.dig('QA Existing Sample', 'message').to_s.include?(INCORRECT), table['QA Existing Sample'].inspect
  check 'rollback preview: next row created with the new label and 3 mL',
        table.dig('QA Next Sample', 'status') == 'created' && table.dig('QA Next Sample', kind.id) == 'QA fresh' &&
        table.dig('QA Next Sample', stock.id) == '3.00 mL', table['QA Next Sample'].inspect
  result = import(only_bad, mappings, repo, false)
  nothing = result[:status] == :ok && result[:created_rows_count].zero? && result[:updated_rows_count].zero?
  check 'rollback import (invalid row alone): nothing imported', nothing, result.except(:changes).inspect
  check 'rollback import (invalid row alone): existing item unchanged', existing_values.call == original, existing_values.call.inspect
  check 'rollback import (invalid row alone): new label not leaked', kinds.call == ['QA old'], kinds.call.inspect
  result = import(both, mappings, repo, false)
  check 'rollback import (both rows): 1 created, 0 updated', result[:status] == :ok && result[:created_rows_count] == 1 &&
                                                             result[:updated_rows_count].zero?, result.except(:changes).inspect
  check 'rollback import (both rows): existing item unchanged', existing_values.call == original, existing_values.call.inspect
  check 'rollback import (both rows): label created once', kinds.call == ['QA fresh', 'QA old'], kinds.call.inspect
  next_row = RepositoryRow.includes(repository_cells: :value).find_by(repository_id: repo.id, name: 'QA Next Sample')
  next_values = next_row ? next_row.repository_cells.sort_by(&:repository_column_id).map { |c| c.value.formatted } : []
  check 'rollback import (both rows): next row has the label and 3.00 mL', next_values == ['3.00 mL', 'QA fresh'],
        next_values.inspect
rescue StandardError => e
  check "no exception (#{e.class}: #{e.message})", false
  puts e.backtrace.first(8)
ensure
  REPOS.each { |repo| Repository.find_by(id: repo.id)&.destroy! }
  check 'cleanup removed the synthetic inventories', REPOS.none? { |repo| Repository.exists?(repo.id) } # rubocop:disable Lint/AmbiguousBlockAssociation
  FileUtils.remove_entry(dir) if File.directory?(dir)
end

failed = RESULTS.reject(&:last)
puts "SUMMARY: #{RESULTS.size - failed.size}/#{RESULTS.size} passed#{failed.empty? ? '' : "  FAILED: #{failed.map(&:first).join(' | ')}"}"
$stdout.flush
exit!(failed.empty? ? 0 : 1)
