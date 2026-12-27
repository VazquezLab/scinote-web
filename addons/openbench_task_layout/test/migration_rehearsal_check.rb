# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Migration rehearsal (bug-test plan v2, Tier 2; inventory plan section 7) with SYNTHETIC data shaped like the lab's ~400 cell lines:
# scripted inventories -> CREATE import of lines and lots through SciNote's own importer -> relationships from a crosswalk by script ->
# every box by box import (complete 10x10 manifests) -> counts verified. Run inside a deployed root (or a guards copy):
#   SCINOTE_ROOT=<root> <root>/current/deploy/bin/scinote-run.sh exec bin/rails runner "$(cat this file)"
# Synthetic names only (prefix below); everything it made is removed at the end.
require 'csv'
ActiveRecord::Base.logger = nil
$stdout.sync = true
PREFIX = 'QA Mig'
LINES = 400
RESULTS = []
def check(label, ok, detail = nil)
  RESULTS << [label, ok ? true : false]
  puts "#{ok ? 'PASS' : 'FAIL'} #{label}#{detail && !ok ? "  (#{detail.to_s[0, 300]})" : ''}"
end
def timed(label)
  t0 = Time.now; r = yield; puts format('  %-40s %5.1f s', label, Time.now - t0); r
end
def csv_file(rows)
  f = Tempfile.new(['mig', '.csv']); f.write(CSV.generate { |c| rows.each { |r| c << r } }); f.flush; f.rewind; f
end
def import(repo, rows, mappings, user)
  sheet = SpreadsheetParser.open_spreadsheet(File.open(csv_file(rows).path))
  RepositoryImportParser::Importer.new(sheet, mappings, user, Repository.find(repo.id), true, true, false).run
end

user = User.joins(:user_assignments).where(user_assignments: { assignable_type: 'Team', user_role_id: UserRole.find_predefined_owner_role.id }).order(:id).first
team = user.teams.first
stamp = Time.now.to_i
date_fmt = user.settings&.dig('date_format').presence || '%m/%d/%Y'
rng = Random.new(42)

# ---- 1. inventories and columns (scripted, as the plan's step 3)
inv = lambda do |name|
  r = Repository.create!(name: "#{PREFIX} #{name} #{stamp}", team: team, created_by: user)
  r.team_assignments.find_or_create_by!(team: team) { |a| a.user_role = UserRole.find_predefined_normal_user_role; a.assigned_by = user; a.assigned = :manually }
  r
end
col = ->(repo, name, type, **meta) { RepositoryColumn.create!(repository: repo, name: name, data_type: type, created_by: user, metadata: meta) }
opts = ->(c, list) { list.each { |o| RepositoryListItem.create!(repository_column: c, data: o, created_by: user, last_modified_by: user) } }
lines_repo = inv.('Cell_Lines'); lots_repo = inv.('Cell_Lots')
species = col.(lines_repo, 'Species', 'RepositoryListValue'); opts.(species, ['Myotis lucifugus', 'Eptesicus fuscus', 'Lasiurus borealis', 'Other'])
l_notes = col.(lines_repo, 'Notes', 'RepositoryTextValue')
stock = col.(lots_repo, 'Stock', 'RepositoryStockValue', decimals: '0')
RepositoryStockUnitItem.create!(repository_column: stock, data: 'vial', created_by: user, last_modified_by: user)
passage = col.(lots_repo, 'Passage', 'RepositoryTextValue')
freeze = col.(lots_repo, 'Freeze_Date', 'RepositoryDateValue')
owner = col.(lots_repo, 'Owner', 'RepositoryListValue'); opts.(owner, ['Lab manager'])
status = col.(lots_repo, 'Status', 'RepositoryListValue'); opts.(status, %w(Available Staged Hold Closed))
myco = col.(lots_repo, 'Myco', 'RepositoryListValue'); opts.(myco, %w(Untested Negative Positive))
options_before = RepositoryListItem.where(repository_column_id: [species, owner, status, myco].map(&:id)).count

# ---- 2. source "workbook" (synthetic): 400 lines, one lot each, 3-12 vials
src = (1..LINES).map do |i|
  { line: format('MIG%03d_C1', i), species: ['Myotis lucifugus', 'Eptesicus fuscus', 'Lasiurus borealis', 'Other'][i % 4],
    lot: format('MIG%03d_C1_F01', i), vials: 3 + rng.rand(10), passage: "P#{1 + rng.rand(4)}", frozen: Date.new(2025, 1, 1) + rng.rand(600),
    status: i % 25 == 0 ? 'Hold' : 'Available', myco: i % 10 == 0 ? 'Untested' : 'Negative' }
end
total_vials = src.sum { |s| s[:vials] }

# ---- 3. CREATE imports through SciNote's importer
res = timed('import 400 lines') { import(lines_repo, [%w(Name Species Notes)] + src.map { |s| [s[:line], s[:species], 'synthetic migration rehearsal'] }, { '0' => '-1', '1' => species.id.to_s, '2' => l_notes.id.to_s }, user) }
check 'lines import: 400 created, nothing invalid', res[:status] == :ok && res[:created_rows_count] == LINES, res.except(:changes)
res = timed('import 400 lots with stock') do
  import(lots_repo, [%w(Name Stock Passage Freeze_Date Status Myco)] + src.map { |s| [s[:lot], "#{s[:vials]} vial", s[:passage], s[:frozen].strftime(date_fmt), s[:status], s[:myco]] },
         { '0' => '-1', '1' => stock.id.to_s, '2' => passage.id.to_s, '3' => freeze.id.to_s, '4' => status.id.to_s, '5' => myco.id.to_s }, user)
end
check 'lots import: 400 created', res[:status] == :ok && res[:created_rows_count] == LINES, res.except(:changes)

lines = RepositoryRow.where(repository_id: lines_repo.id).index_by(&:name)
lots = RepositoryRow.where(repository_id: lots_repo.id).index_by(&:name)
check 'every line and lot present by name', src.all? { |s| lines[s[:line]] && lots[s[:lot]] }
check 'stock = the file (all 400)', src.all? { |s| lots[s[:lot]].repository_stock_value&.amount.to_i == s[:vials] }
check 'Freeze_Date = the file (sample of 20)', src.sample(20, random: rng).all? { |s| RepositoryCell.find_by(repository_row: lots[s[:lot]], repository_column: freeze)&.value&.data&.to_date == s[:frozen] }
check 'Owner left blank by the import (no automatic Owner on imports)', RepositoryCell.where(repository_column_id: owner.id).none?
check 'no new list options created', RepositoryListItem.where(repository_column_id: [species, owner, status, myco].map(&:id)).count == options_before
check 'no duplicate names', RepositoryRow.where(repository_id: [lines_repo.id, lots_repo.id]).group(:repository_id, 'LOWER(name)').having('count(*) > 1').count.empty?

# ---- 4. relationships from the crosswalk (one-off script, as the plan says)
timed('link 400 lines -> lots') { src.each { |s| RepositoryRowConnection.create!(parent: lines[s[:line]], child: lots[s[:lot]], created_by: user, last_modified_by: user) } }
check 'every lot has its line as parent', src.all? { |s| RepositoryRowConnection.exists?(parent_id: lines[s[:line]].id, child_id: lots[s[:lot]].id) }

# ---- 5. boxes: complete 10x10 manifests, one vial per slot, by SciNote's box import
slots = src.flat_map { |s| Array.new(s[:vials]) { lots[s[:lot]] } }
boxes = slots.each_slice(100).each_with_index.map do |chunk, b|
  box = StorageLocation.create!(name: "#{PREFIX} box #{format('%02d', b + 1)} #{stamp}", team: team, created_by: user, container: true,
                                metadata: { display_type: 'grid', dimensions: [10, 10] })
  [box, chunk]
end
failures = []
timed("box import #{boxes.size} boxes (#{total_vials} vials)") do
  boxes.each do |box, chunk|
    rows = [['Box position', 'Item ID']] + chunk.each_with_index.map { |row, i| ["#{('A'..'J').to_a[i / 10]}#{(i % 10) + 1}", row.code] }
    r = StorageLocations::ImportService.new(box, File.open(csv_file(rows).path), user).import_items
    failures << [box.name, r] unless r[:status] == :ok
  end
end
check 'every box imported', failures.empty?, failures.first(3)
placed = StorageLocationRepositoryRow.kept.where(storage_location_id: boxes.map { |b, _| b.id })
check 'placements = vials in the file', placed.count == total_vials, [placed.count, total_vials]
check 'one item per slot', placed.group(:storage_location_id, "metadata->'position'").having('count(*) > 1').count.empty?
check 'per lot: slots = stock', src.all? { |s| placed.where(repository_row_id: lots[s[:lot]].id).count == s[:vials] }
puts "  #{LINES} lines, #{LINES} lots, #{total_vials} vials in #{boxes.size} boxes"

# ---- 6. cleanup
timed('cleanup') do
  StorageLocationRepositoryRow.where(storage_location_id: boxes.map { |b, _| b.id }).delete_all
  boxes.each { |b, _| b.destroy! }
  RepositoryRowConnection.where(child_id: lots.values.map(&:id)).delete_all
  [lots_repo, lines_repo].each do |r|
    OpenbenchTaskLayout::LinkHistory.where(item_id: r.repository_rows.select(:id)).delete_all if defined?(OpenbenchTaskLayout::LinkHistory)
    r.repository_rows.find_each { |x| x.repository_cells.destroy_all }
    r.repository_rows.delete_all
    r.destroy!
  end
end
check 'synthetic records removed', !Repository.where('name LIKE ?', "#{PREFIX} %").exists? && !StorageLocation.where('name LIKE ?', "#{PREFIX} box%").exists?

failed = RESULTS.reject(&:last)
puts "\n#{RESULTS.size - failed.size}/#{RESULTS.size} passed"
failed.each { |label, _| puts "FAILED: #{label}" }
exit!(failed.empty? ? 0 : 1)
