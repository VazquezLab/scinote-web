# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Inventory import preview must not persist anything (lib/openbench_task_layout/inventory_import.rb).
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/inventory_import_preview_check.rb
# Creates a disposable synthetic inventory in the current database, runs SciNote's import service (preview, then the
# confirmed import), and deletes the inventory afterwards. Any failed assertion => exit 1.
require 'csv'
require 'tmpdir'
ActiveRecord::Base.logger = nil

RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail ? "  (#{detail})" : ''}"
end

def import(path, mappings, user, repo, preview)
  RepositoryImportParser::Importer.new(SpreadsheetParser.open_spreadsheet(File.open(path)), mappings, user,
                                       repo.reload, true, true, preview).run
end

# { row name => { column id => formatted_value } } from a preview result, after a JSON round trip (as the browser gets it).
def preview_table(result)
  json = JSON.parse(result.to_json)
  cells = json.dig('changes', 'included').to_h { |c| [c['id'], c['attributes']] }
  json.dig('changes', 'data').to_h do |row|
    ids = row.dig('relationships', 'repository_cells', 'data').map { |c| c['id'] }
    [row.dig('attributes', 'name'),
     ids.to_h { |id| [cells[id]['repository_column_id'], cells[id]['formatted_value']] }.merge('status' => row.dig('attributes', 'import_status'))]
  end
end

user = User.find_by!(email: 'admin@example.org')
repo = nil
dir = Dir.mktmpdir('obt-import-preview')
begin
  repo = Repository.create!(name: "OBT QA Import Check #{Time.now.to_i}", team: user.teams.first, created_by: user)
  stock = RepositoryColumn.create!(repository: repo, name: 'QA Stock', data_type: 'RepositoryStockValue', created_by: user,
                                   metadata: { decimals: '2' })
  kind = RepositoryColumn.create!(repository: repo, name: 'QA Kind', data_type: 'RepositoryListValue', created_by: user)
  count = RepositoryColumn.create!(repository: repo, name: 'QA Count', data_type: 'RepositoryNumberValue', created_by: user)
  old_kind = RepositoryListItem.create!(repository_column: kind, data: 'QA old', created_by: user, last_modified_by: user)
  existing = RepositoryRow.create!(repository: repo, name: 'QA Existing Sample', created_by: user, last_modified_by: user)
  RepositoryStockValue.create!(amount: 5, created_by: user, last_modified_by: user,
                               repository_cell_attributes: { repository_row: existing, repository_column: stock })
  RepositoryListValue.create!(repository_list_item: old_kind, created_by: user, last_modified_by: user,
                              repository_cell_attributes: { repository_row: existing, repository_column: kind })

  units = -> { RepositoryStockUnitItem.where(repository_column_id: stock.id).order(:data).pluck(:data) }
  kinds = -> { RepositoryListItem.where(repository_column_id: kind.id).order(:data).pluck(:data) }
  rows = -> { repo.repository_rows.order(:name).pluck(:name) }
  ledger = -> { RepositoryLedgerRecord.where(reference: repo).count }

  # Row 1 is invalid (bad number AFTER the new unit and list label): the confirmed import rolls that row back.
  path = File.join(dir, 'qa_import.csv')
  File.write(path, CSV.generate do |csv|
    csv << ['ID', 'Name', 'QA Stock', 'QA Kind', 'QA Count']
    csv << ['', 'QA Bad Sample', '2 QA vials', 'QA buffer', 'not-a-number']
    csv << [existing.code, 'QA Existing Sample', '5', 'QA buffer', '7'] # same stock: an import never changes existing stock
    csv << ['', 'QA Preview Sample', '4 QA vials', 'QA buffer', '1']
  end)
  mappings = { '0' => '0', '1' => '-1', '2' => stock.id.to_s, '3' => kind.id.to_s, '4' => count.id.to_s }
  before = { units: units.call, kinds: kinds.call, rows: rows.call, ledger: ledger.call }

  # OBT_CHECK_CONFIRM_ONLY=1 skips the preview steps (shows how the confirmed import behaves when no preview ran first).
  confirm_only = ENV['OBT_CHECK_CONFIRM_ONLY'] == '1'

  # 1. Preview: shows the proposed changes, persists nothing.
  result = import(path, mappings, user, repo, true) unless confirm_only
  unless confirm_only
    table = preview_table(result)
    check 'preview status ok, 1 created + 1 updated', result[:status] == :ok && result[:created_rows_count] == 1 &&
                                                      result[:updated_rows_count] == 1, result.except(:changes).inspect
    check 'preview shows the new unit on the new item', table.dig('QA Preview Sample', stock.id) == '4.00 QA vials',
          table['QA Preview Sample'].inspect
    check 'preview shows the existing item updated, stock unchanged', table.dig('QA Existing Sample', stock.id).to_s.strip == '5.00' &&
                                                             table.dig('QA Existing Sample', 'status') == 'updated',
          table['QA Existing Sample'].inspect
    check 'preview shows the new list label', table.dig('QA Preview Sample', kind.id) == 'QA buffer'
    check 'preview marks the bad row invalid', table.dig('QA Bad Sample', 'status') == 'invalid'
    after = { units: units.call, kinds: kinds.call, rows: rows.call, ledger: ledger.call }
    check 'preview persisted no stock unit', after[:units] == before[:units], after[:units].inspect
    check 'preview persisted no list item', after[:kinds] == before[:kinds], after[:kinds].inspect
    check 'preview persisted no rows or ledger records', after.slice(:rows, :ledger) == before.slice(:rows, :ledger)
  end

  # 2. Preview inside a caller's transaction: only the preview is undone, the caller's own write survives.
  confirm_only || ActiveRecord::Base.transaction do
    RepositoryStockUnitItem.create!(repository_column: stock, data: 'QA outer', created_by: user, last_modified_by: user)
    import(path, mappings, user, repo, true)
  end
  unless confirm_only
    check 'nested preview keeps the outer write and drops its own', units.call == ['QA outer'], units.call.inspect
  end
  RepositoryStockUnitItem.where(repository_column_id: stock.id, data: 'QA outer').destroy_all

  # 3. Confirmed import: creates the unit and label once; rows after the rolled-back row still get them.
  result = import(path, mappings, user, repo, false)
  check 'import status ok, 1 created + 1 updated', result[:status] == :ok && result[:created_rows_count] == 1 &&
                                                   result[:updated_rows_count] == 1, result.except(:changes).inspect
  check 'import created the unit once', units.call == ['QA vials'], units.call.inspect
  check 'import created the list label once', kinds.call == ['QA buffer', 'QA old'], kinds.call.inspect
  check 'invalid row not imported', rows.call == ['QA Existing Sample', 'QA Preview Sample'], rows.call.inspect
  values = repo.repository_rows.reload.includes(repository_cells: :value).to_h do |row|
    [row.name, row.repository_cells.to_h { |c| [c.repository_column_id, c.value.formatted] }]
  end
  check 'existing item updated with the label, stock unchanged',
        values['QA Existing Sample']&.values_at(stock.id, kind.id)&.map(&:strip) == ['5.00', 'QA buffer'], values['QA Existing Sample'].inspect
  check 'new item imported with the unit and label',
        values['QA Preview Sample']&.values_at(stock.id, kind.id) == ['4.00 QA vials', 'QA buffer'], values['QA Preview Sample'].inspect
rescue StandardError => e
  check "no exception (#{e.class}: #{e.message})", false
  puts e.backtrace.first(8)
ensure
  if repo
    Repository.find_by(id: repo.id)&.destroy!
    check 'cleanup removed the synthetic inventory', !Repository.exists?(repo.id) &&
                                                     !RepositoryColumn.exists?(repository_id: repo.id)
  end
  FileUtils.remove_entry(dir) if File.directory?(dir)
end

failed = RESULTS.reject(&:last)
puts "SUMMARY: #{RESULTS.size - failed.size}/#{RESULTS.size} passed#{failed.empty? ? '' : "  FAILED: #{failed.map(&:first).join(' | ')}"}"
$stdout.flush
exit!(failed.empty? ? 0 : 1)
