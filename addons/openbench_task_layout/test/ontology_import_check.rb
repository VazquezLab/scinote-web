# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Import into and export from ontology-bound columns (plan .trial/plans/ontology-menus/plan-v4.md §6, §7): IDs, names, "name [ID]",
# synonyms, typos (warning), unknown / ambiguous (invalid), name-ID disagreement (warning), several values per checklist cell, the lab's
# "Mixed (fibroblast+epithelial)" shorthand, a paired "<column> ID" column, blank cells keep the value, preview writes nothing; export adds
# "<column> ID" columns (CSV, XLSX, empty template) and the export re-imports unchanged. Synthetic fixture only.
# Run only through .trial/bin/guards.sh.
load File.expand_path('ontology_helpers.rb', __dir__)
require 'csv'
require 'tmpdir'

DIR = Dir.mktmpdir('obt-ontology-import')
def csv_file(rows)
  path = File.join(DIR, "import-#{SecureRandom.hex(3)}.csv")
  File.write(path, CSV.generate { |csv| rows.each { |r| csv << r } })
  path
end

def import(path, mappings, repo, preview)
  RepositoryImportParser::Importer.new(SpreadsheetParser.open_spreadsheet(File.open(path)), mappings, U, repo.reload, true, true, preview).run
end

# { row name => { 'status', 'warnings', 'message', column id => formatted } } as the browser gets it.
def preview_rows(result)
  json = JSON.parse(result.to_json)
  cells = json.dig('changes', 'included').to_a.to_h { |c| [c['id'], c['attributes']] }
  json.dig('changes', 'data').to_a.to_h do |row|
    ids = row.dig('relationships', 'repository_cells', 'data').to_a.map { |c| c['id'] }
    a = row['attributes']
    [a['name'], ids.to_h { |id| [cells[id]['repository_column_id'], cells[id]['formatted_value']] }
                   .merge('status' => a['import_status'], 'warnings' => a['warnings'], 'message' => a['import_message'])]
  end
end

def cell_text(row, column)
  v = RepositoryRow.find(row.id).repository_cells.find { |c| c.repository_column_id == column.id }&.value
  v&.formatted.to_s
end

load_fixture!
HID = I18n.t('repositories.table.id') # the item ID column's header ("Item ID" in the fork)

section '1. Values in mixed forms (preview, then import)' do
  inv = inventory
  tissue = bound_col(inv, 'anatomy', ['lung'])
  map!(items_of(tissue).first, 'UBERON:0002048')
  rows = [['Name', tissue.name],
          ['R ID', 'UBERON_0000948'],
          ['R name', 'Skin of body'],
          ['R both', 'plagiopatagium [UBERON:0010867]'],
          ['R synonym', 'pulmo'],
          ['R typo', 'plagiopatagum'],
          ['R unknown', 'zzzzqqq'],
          ['R disagree', 'heart [UBERON:0002048]'],
          ['R old', 'UBERON:0009999'],
          ['R wrong scope', 'CL:0000057']]
  path = csv_file(rows)
  map = { '0' => '-1', '1' => tissue.id.to_s }
  before = [items_of(tissue).size, OT.count]
  p = preview_rows(import(path, map, inv.repo, true))
  check 'preview writes nothing (no options, no ID rows)', [items_of(tissue).size, OT.count] == before
  check 'an ID', p.dig('R ID', tissue.id) == 'heart' && p.dig('R ID', 'status') == 'created', p['R ID']
  check 'a name (case-insensitive)', p.dig('R name', tissue.id) == 'skin of body', p['R name']
  check '"name [ID]"', p.dig('R both', tissue.id) == 'plagiopatagium' && p.dig('R both', 'warnings') == [], p['R both']
  check 'a synonym: the existing option', p.dig('R synonym', tissue.id) == 'lung' && p.dig('R synonym', 'warnings') == [], p['R synonym']
  check 'a typo: matched, with a warning', p.dig('R typo', tissue.id) == 'plagiopatagium' && p.dig('R typo', 'warnings').to_a.join.include?('similarity') &&
                                           p.dig('R typo', 'status') == 'created', p['R typo']
  check 'unknown: invalid, the message names the column and value', p.dig('R unknown', 'status') == 'invalid' &&
                                                                    p.dig('R unknown', 'message').to_s.include?('zzzzqqq'), p['R unknown']
  check 'name and ID disagree: the ID wins, with a warning', p.dig('R disagree', tissue.id) == 'lung' && p.dig('R disagree', 'warnings').to_a.join.include?('disagree'), p['R disagree']
  check 'an obsolete ID: its replacement', p.dig('R old', tissue.id) == 'lung', p['R old']
  check 'an ID outside the scope: invalid', p.dig('R wrong scope', 'status') == 'invalid', p['R wrong scope']
  res = import(path, map, inv.repo, false)
  names = inv.repo.repository_rows.pluck(:name)
  check 'import: invalid rows skipped, the rest created', res[:status] == :ok && names.sort == ['R ID', 'R both', 'R disagree', 'R name', 'R old', 'R synonym', 'R typo'].sort, [res.except(:changes), names]
  heart = items_of(tissue).find { |o| o.data == 'heart' }
  check 'new options carry their IDs', heart && curie_of(heart) == 'UBERON:0000948' && curie_of(items_of(tissue).find { |o| o.data == 'skin of body' }) == 'UBERON:0002097'
  check 'no option named after an ID or a typo', (items_of(tissue).map(&:data) & %w(UBERON_0000948 plagiopatagum pulmo zzzzqqq)).empty?, items_of(tissue).map(&:data)
end

section '2. Multi-select cells, the Mixed shorthand, a paired ID column, blanks' do
  inv = inventory
  cell = bound_col(inv, 'cell', ['fibroblast-like'], type: 'RepositoryChecklistValue')
  rows = [['Name', cell.name],
          ['C two', 'fibroblast | B lymphocyte'],
          ['C mixed', 'Mixed (fibroblast+epithelial)'],
          ['C lab', 'fibroblast-like']]
  map = { '0' => '-1', '1' => cell.id.to_s }
  res = import(csv_file(rows), map, inv.repo, false)
  r = inv.repo.repository_rows.to_h { |x| [x.name, x] }
  check 'two values in one cell', cell_text(r['C two'], cell).split(' | ').sort == ['B cell', 'fibroblast'], [res.except(:changes), cell_text(r['C two'], cell)]
  check '"Mixed (fibroblast+epithelial)" -> fibroblast + epithelial cell', cell_text(r['C mixed'], cell).split(' | ').sort == ['epithelial cell', 'fibroblast'],
        cell_text(r['C mixed'], cell)
  check 'a lab term (no ID) matches by name', cell_text(r['C lab'], cell) == 'fibroblast-like' && curie_of(items_of(cell).find { |o| o.data == 'fibroblast-like' }).nil?
  check 'no "Mixed" option created', items_of(cell).none? { |o| o.data.start_with?('Mixed') }, items_of(cell).map(&:data)

  tissue = bound_col(inv, 'anatomy')
  t_rows = [['ID', 'Name', tissue.name, "#{tissue.name} ID"],
            [r['C two'].code, 'C two', '', 'UBERON:0002048'],
            [r['C lab'].code, 'C lab', 'wrong name', 'UBERON:0000948']]
  t_map = { '0' => '0', '1' => '-1', '2' => tissue.id.to_s, '3' => tissue.id.to_s } # the browser may map both to the column
  res = import(csv_file(t_rows), t_map, inv.repo, false)
  check 'a paired "<column> ID" column feeds the same column (mapped twice is fine)', res[:status] == :ok && cell_text(r['C two'], tissue) == 'lung' &&
                                                                                     cell_text(r['C lab'], tissue) == 'heart', [res.except(:changes), cell_text(r['C two'], tissue)]
  blank = [['ID', 'Name', tissue.name, cell.name], [r['C two'].code, 'C two', '', '']]
  import(csv_file(blank), { '0' => '0', '1' => '-1', '2' => tissue.id.to_s, '3' => cell.id.to_s }, inv.repo, false)
  check 'blank cells keep the current values (import set to overwrite with empty cells)', cell_text(r['C two'], tissue) == 'lung' &&
                                                                                          cell_text(r['C two'], cell).include?('fibroblast')
end

section '3. Export: "<column> ID" columns, and the export re-imports unchanged' do
  inv = inventory
  tissue = bound_col(inv, 'anatomy', %w(lung), type: 'RepositoryChecklistValue')
  lab = items_of(tissue).first
  map!(lab, 'UBERON:0002048')
  RepositoryChecklistItem.create!(repository_column: tissue, data: 'lab tissue', created_by: U, last_modified_by: U)
  plain = RepositoryColumn.create!(repository: inv.repo, name: uniq('Notes'), data_type: 'RepositoryTextValue', created_by: U)
  row = item(inv, name: 'E row')
  import(csv_file([['ID', 'Name', tissue.name], [row.code, 'E row', 'lung | lab tissue']]), { '0' => '0', '1' => '-1', '2' => tissue.id.to_s }, inv.repo, false)
  ids = [-3, -4, tissue.id, plain.id]
  csv = CSV.parse(RepositoryCsvExport.to_csv(inv.repo.repository_rows.where(id: row.id), ids, inv.repo, nil, false, U))
  check 'CSV: the ID column right after the bound column', csv[0] == [HID, 'Name', tissue.name, "#{tissue.name} ID", plain.name], csv[0]
  check 'CSV: IDs of the values, lab terms without one', csv[1][3] == 'UBERON:0002048', csv[1]
  xlsx = RepositoryXlsxExport.to_xlsx(inv.repo.repository_rows.where(id: row.id), ids, inv.repo, nil, false, U)
  sheet = Roo::Excelx.new(StringIO.new(xlsx)).sheet(0)
  check 'XLSX: same columns and IDs', sheet.row(1) == [HID, 'Name', tissue.name, "#{tissue.name} ID", plain.name] && sheet.row(2)[3] == 'UBERON:0002048', [sheet.row(1), sheet.row(2)]
  empty = Roo::Excelx.new(StringIO.new(RepositoryXlsxExport.to_empty_xlsx(inv.repo, ids))).sheet(0)
  check 'empty XLSX template: the ID column too', empty.row(1) == [HID, 'Name', tissue.name, "#{tissue.name} ID", plain.name], empty.row(1)
  path = File.join(DIR, 'roundtrip.csv')
  File.write(path, CSV.generate { |c| csv.each { |l| c << l } })
  res = import(path, { '0' => '0', '1' => '-1', '2' => tissue.id.to_s, '3' => 'do_not_import' }, inv.repo, true)
  rt = preview_rows(res)['E row']
  check 'the export re-imports unchanged', rt && rt['status'] == 'unchanged' && rt['warnings'] == [], rt
  core = RepositoryCsvExport.method(:build_header).super_method.call(inv.repo, ids, false)
  check 'negative control: core alone writes no ID column', core == [HID, 'Name', tissue.name, plain.name], core
end

section '3b. The mapping step: paired "<column> ID" columns in the parse payload' do
  inv = inventory
  tissue = bound_col(inv, 'anatomy')
  plain = list_column(inv, uniq('Plain'))
  svc = ImportRepository::ParseRepository.new(file: nil, repository: inv.repo.reload, session: nil)
  got = svc.send(:paired_columns, ['Name', tissue.name, "#{tissue.name} ID", plain.name, "#{plain.name} ID", 'Other ID'])
  check 'paired_columns maps the ID column to its bound column (only bound ones)', got == { '2' => 1 }, got
end

section '4. Negative control: core alone would create an option named after the ID' do
  inv = inventory
  tissue = bound_col(inv, 'anatomy')
  v = RepositoryListValue.import_from_text('UBERON:0002048', { created_by: U, last_modified_by: U,
                                                               repository_cell_attributes: { repository_row: item(inv), repository_column: tissue, importing: true } })
  check 'core import_from_text makes an option "UBERON:0002048" (so section 1 really tests the hook)', v&.repository_list_item&.data == 'UBERON:0002048'
end

restore_release!
FileUtils.rm_rf(DIR)
finish!
