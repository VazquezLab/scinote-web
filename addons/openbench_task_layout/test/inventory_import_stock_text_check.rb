# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Inventory import of stock cells (StockImportText, StockText, XlsxStockCells, RolledBackRowReset in
# lib/openbench_task_layout/inventory_import.rb): whole-token amounts (1e3, 1,234.5, 1,5; ambiguous 1,234 rejected), units
# matched exactly against the column's configured units (digits allowed), Excel number cells by their raw value, the 50-unit
# cap, and preview == confirm for rows that end invalid.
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

CONFIGURED = ['mL', 'cm2', 'µL/well', 'x10^6 cells', '96-well plate', '.foo', 'e6', 'e.5', "µL\u00a0per well", 'e٣', '٣x',
              'foo'].freeze

def new_inventory(label, unit_names = CONFIGURED)
  repo = Repository.create!(name: "OBT QA Stock Text #{label} #{Time.now.to_i}", team: USER.teams.first, created_by: USER)
  REPOS << repo
  stock = RepositoryColumn.create!(repository: repo, name: 'QA Stock', data_type: 'RepositoryStockValue', created_by: USER,
                                   metadata: { decimals: '2' })
  unit_names.each do |unit|
    RepositoryStockUnitItem.create!(repository_column: stock, data: unit, created_by: USER, last_modified_by: USER)
  end
  [repo, stock]
end

def units(stock) = RepositoryStockUnitItem.where(repository_column_id: stock.id).pluck(:data).sort

# { name => [amount, unit or nil] } read fresh from the database (amount as BigDecimal).
def stored(repo)
  RepositoryRow.where(repository_id: repo.id).includes(repository_cells: :value).to_h do |row|
    value = row.repository_cells.find { |c| c.value.is_a?(RepositoryStockValue) }&.value
    [row.name, value && [value.amount, value.repository_stock_unit_item&.data]]
  end
end

def parse(text, stock)
  RepositoryStockValue.import_from_text(
    text, { created_by: USER, last_modified_by: USER, repository_cell_attributes: { repository_column: stock } }
  )
end

def same?(got, want)
  return got.nil? if want.nil?

  !got.nil? && got[0] == BigDecimal(want[0]) && got[1] == want[1]
end

INCORRECT = I18n.t('activerecord.errors.models.repository_cell.incorrect_format').downcase

# Preview, then confirm. expected: { name => [preview formatted stock value or :invalid, [amount, unit] stored or nil] }.
def run_file(label, path, repo, stock, mappings, expected, new_units)
  before = units(stock)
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
  check "#{label} preview persisted no unit", units(stock) == before, units(stock).inspect
  result = import(path, mappings, repo, false)
  valid = expected.reject { |_, (shown, _)| shown == :invalid }
  check "#{label} import status ok, #{valid.size} created", result[:status] == :ok && result[:created_rows_count] == valid.size,
        result.except(:changes).inspect
  got = stored(repo)
  ok = got.keys.sort == valid.keys.sort && valid.all? { |name, (_, want)| want.nil? ? got[name].nil? : same?(got[name], want) }
  check "#{label} import stored only the valid rows, exact amounts and units", ok, got.inspect
  check "#{label} import created only #{new_units.inspect}", units(stock) == (before + new_units).sort, units(stock).inspect
end

# Replace the <c> element of cell `ref` in the first sheet of an xlsx file by `xml` (error / formula cells caxlsx can't write).
def patch_cell(path, ref, xml)
  Zip::File.open(path) do |zip|
    entry = 'xl/worksheets/sheet1.xml'
    sheet = zip.read(entry)
    patched = sheet.sub(%r{<c r="#{ref}"[^>]*?(?:/>|>.*?</c>)}m, xml)
    raise "cell #{ref} not found" if patched == sheet

    zip.get_output_stream(entry) { |io| io.write(patched) }
  end
end

# caxlsx writes a format code containing quotes unescaped (formatCode=""mL"0.00"), which Roo then reads as "": escape them.
def fix_format_codes(path)
  Zip::File.open(path) do |zip|
    styles = zip.read('xl/styles.xml')
    fixed = styles.gsub(/formatCode="(.*?)" numFmtId=/) { %(formatCode="#{Regexp.last_match(1).gsub('"', '&quot;')}" numFmtId=) }
    zip.get_output_stream('xl/styles.xml') { |io| io.write(fixed) }
  end
end

# Core's parse_row (the method our prepend wraps), or the class of the exception it raises; same for the patched method.
def core_parse_row(row, sheet)
  SpreadsheetParser.method(:parse_row).super_method.call(row, sheet)
rescue StandardError => e
  e.class
end

def ours_parse_row(row, sheet)
  SpreadsheetParser.parse_row(row, sheet)
rescue StandardError => e
  e.class
end

dir = Dir.mktmpdir('obt-stock-text')
begin
  # (a) Parser matrix: nil = rejected, else [amount, unit]. One transaction, rolled back.
  _, stock = new_inventory('Matrix')
  tiny = "0.#{'0' * 99}1 mL"
  matrix = {
    '0.75 mL' => ['0.75', 'mL'], '0.75mL' => ['0.75', 'mL'], '5' => ['5', nil], '5.' => ['5', nil], '05' => ['5', nil],
    '12 ' => ['12', nil], '1.' => ['1', nil], '.5 mL' => ['0.5', 'mL'], '5. mL' => ['5', 'mL'], '-3 mL' => ['-3', 'mL'],
    '7 µL' => ['7', 'µL'], '2 QA vials' => ['2', 'QA vials'], '5 cm²' => ['5', 'cm²'], '5eq' => ['5', 'eq'],
    '5 eq' => ['5', 'eq'], '1 e' => ['1', 'e'], '50%' => ['50', '%'], '5 mL.' => ['5', 'mL.'],
    '1e3 mL' => ['1000', 'mL'], '1.5E-3 mL' => ['0.0015', 'mL'], '1,234.5 mL' => ['1234.5', 'mL'],
    '1,234,567' => ['1234567', nil], '1,5 mL' => ['1.5', 'mL'], '0,750 mL' => ['0.75', 'mL'], '-0,750' => ['-0.75', nil],
    '1234,567' => ['1234.567', nil], '1,5e3' => ['1500', nil], '5 cm2' => ['5', 'cm2'], '5cm2' => ['5', 'cm2'],
    '10 µL/well' => ['10', 'µL/well'], '2 x10^6 cells' => ['2', 'x10^6 cells'], '2x10^6 cells' => ['2', 'x10^6 cells'],
    '3 96-well plate' => ['3', '96-well plate'], '5e6 cells' => ['5000000', 'cells'], '5e6' => ['5000000', nil],
    '5 e6' => ['5', 'e6'], '5 .foo' => ['5', '.foo'], "5 mL\n" => ['5', 'mL'], "5\u00a0mL" => ['5', 'mL'],
    "5 mL \u00a0" => ['5', 'mL'], "5\u2009mL" => ['5', 'mL'], "5 mL\u2009" => ['5', 'mL'], '5 e٣' => ['5', 'e٣'],
    '5 ٣x' => ['5', '٣x'], "5 µL\u00a0per well" => ['5', "µL\u00a0per well"], '9.99e99' => ['9.99e99', nil],
    # stock precision is 8 decimals (2026-12-27): 1e-8 is the smallest amount; anything finer is refused, never rounded
    '1e-8' => ['1e-8', nil], '0.00000001 mL' => ['1e-8', 'mL'], '1.5e-8' => nil,
    '1e-99' => nil, '10e-100' => nil, '1e-100' => nil, '1e-999' => nil, tiny => nil,
    '1.2.3 mL' => nil, '1,234 mL' => nil, '12,500' => nil, '1,234e3' => nil, '1.234,5 mL' => nil, '0,123,456' => nil,
    '01,234' => nil, '5 2 mL' => nil, '3 mL 4' => nil, '5 cm3' => nil, '5 ٣y' => nil, '1_000' => nil, '1 234' => nil,
    '1.2.mL' => nil, '1.2. mL' => nil, '1e999' => nil, '1e100' => nil, '1e' => nil, '1e mL' => nil, '1e+' => nil,
    '1e- mL' => nil, '1e3e' => nil, '1e3.5 mL' => nil, '1e.' => nil, '1e,' => nil, '1e.5' => nil, '5 .' => nil,
    '1,' => nil, ',5' => nil, '+2 mL' => nil, ' 4 mL' => nil, 'abc' => nil, '396-well plate' => nil, '1e1000' => nil,
    '5٣x' => nil, '5e٣' => nil, "1e\u2009mL" => nil, '5.foo' => nil, '5.mL' => nil, "5 \u2009.bar" => nil,
    '5 ,5 mL' => nil, "5 \0." => nil, "5\0" => nil, "5\0mL" => nil, "5 mL\0" => nil, "5 m\0L" => nil, "5\tmL" => nil,
    "5\nmL" => nil, "5 #{'u' * 256}" => nil, "1 m\xFFL" => nil, "5 \xC2\xB5L".b => nil
  }
  ActiveRecord::Base.transaction do
    matrix.each do |text, want|
      value = parse(text.dup, stock.reload)
      got = value && [value.amount, value.repository_stock_unit_item&.data]
      check "parse #{text.inspect[0, 60]} => #{want.inspect}", same?(got, want), got.inspect
    end
    [1.5, 2, Date.today].each { |obj| check "parse #{obj.class} object => nil", parse(obj, stock.reload).nil? }
    created = ['µL', 'QA vials', 'cm²', 'eq', 'e', '%', 'mL.', 'cells']
    check 'matrix: only the accepted new units exist', units(stock) == (CONFIGURED + created).sort, units(stock).inspect
    check 'matrix: no unsaved unit left in the association (256-char label, room under the cap)',
          stock.repository_stock_unit_items.none?(&:new_record?) && units(stock).size < 50
    raise ActiveRecord::Rollback
  end
  check 'raw XLSX value with an incompatible encoding => nil',
        parse(OpenbenchTaskLayout::InventoryImport::XlsxStockNumber.new("1\xFF".b), stock.reload).nil?

  # (a1) Cell length guard: 319 chars max (a 255-char configured unit + amount + spacing still fits).
  long = 'L' * 255
  _, long_col = new_inventory('Long', [long])
  { "5 #{long}" => true, "5#{' ' * 63}#{long}" => true, "5#{' ' * 64}#{long}" => false }.each do |text, ok|
    got = parse(text, long_col.reload)
    check "length #{text.length} => #{ok ? 'accepted' : 'nil'}", ok ? got&.repository_stock_unit_item&.data == long : got.nil?
  end

  # (a2) Legacy labels with edge non-breaking spaces match as in core (core's strip first): direct, then preview + confirm by id.
  legacy_repo, legacy = new_inventory('Legacy', ['mL', "\u00a0mL", "mL\u00a0"])
  legacy_cases = { "5\u00a0mL" => "\u00a0mL", "5 mL\u00a0" => "mL\u00a0", '5 mL' => 'mL' }
  legacy_cases.each do |text, want|
    item = parse(text.dup, legacy.reload)&.repository_stock_unit_item
    check "legacy #{text.inspect} => unit #{want.inspect}", item&.data == want && item.persisted?, item&.data.inspect
  end
  path = File.join(dir, 'qa_legacy.csv')
  File.write(path, CSV.generate do |csv|
    csv << %w(Name Stock)
    legacy_cases.keys.each_with_index { |text, i| csv << ["QA Legacy #{i}", text] }
  end)
  ids = legacy.repository_stock_unit_items.reload.to_h { |u| [u.data, u.id] }
  run_file('Legacy', path, legacy_repo, legacy, { '0' => '-1', '1' => legacy.id.to_s },
           legacy_cases.values.each_with_index.to_h { |want, i| ["QA Legacy #{i}", ["5.00 #{want}", ['5', want]]] }, [])
  stored_ids = RepositoryRow.where(repository_id: legacy_repo.id).includes(repository_cells: :value).order(:name)
                            .map { |r| r.repository_cells.first.value.repository_stock_unit_item_id }
  check 'legacy confirm: exact unit ids', stored_ids == legacy_cases.values.map { |w| ids[w] }, stored_ids.inspect

  # (b) CSV (the CSV library quotes the comma cells).
  repo, stock = new_inventory('CSV')
  path = File.join(dir, 'qa_stock.csv')
  rows = [['QA Good', '0.75 mL'], ['QA Bad', '1.2.3 mL'], ['QA Digit Unit', '5 cm2'], ['QA Unknown Digit Unit', '5 cm3'],
          ['QA Decimal Comma', '1,5 mL'], ['QA Thousands', '1,234.5 mL'], ['QA Ambiguous', '1,234 mL'],
          ['QA Exponent', '1e3 mL'], ['QA Tiny', tiny], ['QA New Unit', '2 QA vials']]
  File.write(path, CSV.generate { |csv| ([['Name', 'QA Stock']] + rows).each { |r| csv << r } })
  run_file('CSV', path, repo, stock, { '0' => '-1', '1' => stock.id.to_s },
           { 'QA Good' => ['0.75 mL', ['0.75', 'mL']], 'QA Bad' => [:invalid], 'QA Digit Unit' => ['5.00 cm2', ['5', 'cm2']],
             'QA Unknown Digit Unit' => [:invalid], 'QA Decimal Comma' => ['1.50 mL', ['1.5', 'mL']],
             'QA Thousands' => ['1234.50 mL', ['1234.5', 'mL']], 'QA Ambiguous' => [:invalid],
             'QA Exponent' => ['1000.00 mL', ['1000', 'mL']], 'QA Tiny' => [:invalid],
             'QA New Unit' => ['2.00 QA vials', ['2', 'QA vials']] }, ['QA vials'])

  # (c) XLSX: sparse layout (unmapped column B, stock C, text column D), string cells, number cells in many formats.
  repo, stock = new_inventory('XLSX')
  text_col = RepositoryColumn.create!(repository: repo, name: 'QA Text', data_type: 'RepositoryTextValue', created_by: USER)
  path = File.join(dir, 'qa_stock.xlsx')
  pkg = Axlsx::Package.new
  styles = pkg.workbook.styles
  numeric = {
    'QA General Float' => ['General', 1.5, ['1.50 ', ['1.5', nil]]], 'QA General Lower' => ['general', 5, ['5.00 ', ['5', nil]]],
    'QA General Tiny' => ['General', 1e-100, [:invalid]],
    'QA Fixed 2dp' => ['0.00', 1.555, ['1.555 ', ['1.555', nil]]], 'QA Fixed Tiny' => ['0.00', 1e-100, [:invalid]],
    'QA Zeros' => ['00', 5, ['5.00 ', ['5', nil]]], 'QA Grouped Int' => ['#,##0', 1234, ['1234.00 ', ['1234', nil]]],
    'QA Grouped' => ['#,##0.00', 1234.567, ['1234.567 ', ['1234.567', nil]]],
    'QA Scientific' => ['0.00E+00', 1234.5, ['1234.50 ', ['1234.5', nil]]],
    'QA Parens Neg' => ['#,##0.00;(#,##0.00)', -1234.5, ['-1234.50 ', ['-1234.5', nil]]],
    'QA Parens Pos' => ['#,##0.00;(#,##0.00)', 1234.567, ['1234.567 ', ['1234.567', nil]]],
    'QA Red Int' => ['#,##0 ;[Red](#,##0)', -7, ['-7.00 ', ['-7', nil]]],
    'QA Percent' => ['0%', 0.5, [:invalid]], 'QA Percent 1dp' => ['0.0%', 0.5, [:invalid]],
    'QA Leading Literal' => ['"mL"0.00', 1.5, [:invalid]], 'QA Trailing Literal' => ['0.0 "mL"', 1.5, [:invalid]],
    'QA Currency' => ['$#,##0.00', 1.5, [:invalid]], 'QA Month' => ['mmm', 45_000, [:invalid]],
    'QA Date' => ['yyyy-mm-dd', 45_000, [:invalid]]
  }
  pkg.workbook.add_worksheet(name: 'QA') do |ws|
    ws.add_row(['Name', 'Note', 'QA Stock', 'QA Text'])
    rows.each { |name, value| ws.add_row([name, 'n', value], types: %i(string string string)) }
    numeric.each do |name, (code, v, _)|
      ws.add_row([name, nil, v], types: [:string, :string, v.is_a?(Integer) ? :integer : :float],
                                 style: [nil, nil, styles.add_style(format_code: code)])
    end
    ws.add_row(['QA Text Grouped', nil, nil, 1234.5], types: %i(string string string float),
                                                       style: [nil, nil, nil, styles.add_style(format_code: '#,##0.00')])
    ws.add_row(['QA Error', nil, 1], types: %i(string string integer))
    ws.add_row(['QA Formula Cached', nil, 1], types: %i(string string integer))
    ws.add_row(['QA Short'])
  end
  pkg.serialize(path)
  fix_format_codes(path)
  last = rows.size + numeric.size + 2 # header + rows + numeric + text row
  patch_cell(path, "C#{last + 1}", %(<c r="C#{last + 1}" t="e"><v>#DIV/0!</v></c>))
  patch_cell(path, "C#{last + 2}", %(<c r="C#{last + 2}"><f>1+1</f><v>2</v></c>))
  plain = SpreadsheetParser.open_spreadsheet(File.open(path))
  rows_seen = SpreadsheetParser.spreadsheet_enumerator(plain).to_a
  diffs = rows_seen.each_with_index.reject { |row, i| i.zero? || ours_parse_row(row, plain) == core_parse_row(row, plain) }
  check 'XLSX parse_row outside the importer == core parse_row on every row (incl. raised errors)', diffs.empty?,
        diffs.map { |row, _| row[0]&.value }.inspect
  literal_row = rows_seen.find { |row| row[0]&.value == 'QA Leading Literal' }
  check 'fixture: the leading-literal cell reaches Roo with its format', literal_row[2].format == '"mL"0.00',
        literal_row[2].format.inspect
  check 'fixture: core parse_row raises on that row (documented core/Roo defect)',
        core_parse_row(literal_row, plain) == NoMethodError, core_parse_row(literal_row, plain).inspect
  header, first = SpreadsheetParser.first_two_rows(SpreadsheetParser.open_spreadsheet(File.open(path)))
  check 'XLSX mapping step rows are plain strings', [*header, *first].all? { |v| v.nil? || v.is_a?(String) }, first.inspect
  expected = { 'QA Good' => ['0.75 mL', ['0.75', 'mL']], 'QA Bad' => [:invalid], 'QA Digit Unit' => ['5.00 cm2', ['5', 'cm2']],
               'QA Unknown Digit Unit' => [:invalid], 'QA Decimal Comma' => ['1.50 mL', ['1.5', 'mL']],
               'QA Thousands' => ['1234.50 mL', ['1234.5', 'mL']], 'QA Ambiguous' => [:invalid],
               'QA Exponent' => ['1000.00 mL', ['1000', 'mL']], 'QA Tiny' => [:invalid],
               'QA New Unit' => ['2.00 QA vials', ['2', 'QA vials']] }
  numeric.each { |name, (_, _, want)| expected[name] = want }
  expected.merge!('QA Text Grouped' => [nil, nil], 'QA Error' => [:invalid], 'QA Formula Cached' => ['2.00 ', ['2', nil]],
                  'QA Short' => [nil, nil])
  run_file('XLSX', path, repo, stock, { '0' => '-1', '1' => 'do_not_import', '2' => stock.id.to_s, '3' => text_col.id.to_s },
           expected, ['QA vials'])
  text_row = RepositoryRow.includes(repository_cells: :value).find_by(repository_id: repo.id, name: 'QA Text Grouped')
  text_value = text_row&.repository_cells&.find { |c| c.repository_column_id == text_col.id }&.value&.data
  check 'XLSX text column still gets the display text "1,234.50"', text_value == '1,234.50', text_value.inspect
  ledger = RepositoryStockValue.joins(repository_cell: :repository_row).where(repository_rows: { repository_id: repo.id })
                               .includes(:repository_ledger_records).to_a
  ledger_ok = ledger.any? && ledger.all? do |v|
    v.repository_ledger_records.size == 1 && v.repository_ledger_records.first.amount == v.amount &&
      v.repository_ledger_records.first.balance == v.amount
  end
  check "XLSX ledger records carry the exact amounts (#{ledger.size} values, incl. 1.555 and 1234.567)", ledger_ok,
        ledger.map { |v| [v.amount, v.repository_ledger_records.map { |l| [l.amount, l.balance] }] }.inspect

  # (d) Unit cap walk in one import: 49 units -> new (50) -> new rejected -> same label again rejected -> existing accepted.
  cap_units = ['mL'] + ('aa'..'zz').first(48).map { |s| "QA cap #{s}" }
  repo, stock = new_inventory('Cap', cap_units)
  path = File.join(dir, 'qa_cap.csv')
  File.write(path, CSV.generate do |csv|
    [%w(Name Stock), ['QA Cap 1', '1 vials'], ['QA Cap 2', '1 tubes'], ['QA Cap 3', '1 tubes'], ['QA Cap 4', '2 mL']]
      .each { |r| csv << r }
  end)
  run_file('Cap', path, repo, stock, { '0' => '-1', '1' => stock.id.to_s },
           { 'QA Cap 1' => ['1.00 vials', ['1', 'vials']], 'QA Cap 2' => [:invalid], 'QA Cap 3' => [:invalid],
             'QA Cap 4' => ['2.00 mL', ['2', 'mL']] }, ['vials'])
  # A 256-char new label fails validation: invalid, nothing left behind in the association.
  ActiveRecord::Base.transaction do
    column = stock.reload
    check '256-char new label => nil', parse("1 #{'w' * 256}", column).nil?
    check '256-char label not left in the association', column.repository_stock_unit_items.none?(&:new_record?)
    raise ActiveRecord::Rollback
  end

  # (e) Preview == confirm when an invalid row created a unit (49 units): A creates vials but fails in a later column,
  # B creates tubes (slot 50), C wants vials (cap). Expected in both: A invalid, B created, C invalid.
  repo, stock = new_inventory('ABC', cap_units)
  number = RepositoryColumn.create!(repository: repo, name: 'QA Number', data_type: 'RepositoryNumberValue', created_by: USER,
                                    metadata: { decimals: '0' })
  path = File.join(dir, 'qa_abc.csv')
  File.write(path, CSV.generate do |csv|
    [%w(Name Stock Number), ['QA A', '1 vials', 'abc'], ['QA B', '1 tubes', '1'], ['QA C', '1 vials', '1']].each { |r| csv << r }
  end)
  mappings = { '0' => '-1', '1' => stock.id.to_s, '2' => number.id.to_s }
  table = preview_table(import(path, mappings, repo, true))
  statuses = %w(A B C).map { |n| table.dig("QA #{n}", 'status') }
  check 'ABC preview statuses == [invalid, created, invalid]', statuses == %w(invalid created invalid), statuses.inspect
  check 'ABC preview still shows A\'s stock text', table.dig('QA A', stock.id) == '1.00 vials', table['QA A'].inspect
  check 'ABC preview persisted no unit', units(stock) == cap_units.sort, units(stock).inspect
  result = import(path, mappings, repo, false)
  check 'ABC confirm: 1 created', result[:status] == :ok && result[:created_rows_count] == 1, result.except(:changes).inspect
  check 'ABC confirm stored only B', stored(repo).keys == ['QA B'], stored(repo).inspect
  check 'ABC confirm units: + tubes only', units(stock) == (cap_units + ['tubes']).sort, units(stock).inspect

  # (f) Rollback after an earlier cell of the same row saved a new label (list column mapped BEFORE the stock column).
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
  check 'rollback preview: existing item invalid (existing stock is never changed)',
        table.dig('QA Existing Sample', 'status') == 'invalid' &&
        table.dig('QA Existing Sample', 'message').to_s.include?('Stock of existing items cannot be changed by import'), table['QA Existing Sample'].inspect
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
