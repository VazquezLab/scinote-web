# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic Cell_Lines / Cell_Lots for nested_rows_browser_check.js: two lines with lots (one pooled lot), enough lines for two pages.
# Run through .trial/bin/guards-browser.sh (disposable copy only). Writes sign-in and ids to tmp/obt-nested-rows.json (mode 0600).
load File.expand_path('inventory_helpers.rb', __dir__)
V = OpenbenchTaskLayout::Vials
Repository.where('LOWER(TRIM(name)) IN (?)', V.lines + V.lots).each { |r| r.update_columns(name: "old #{r.id}") }
lines = Repository.create!(name: 'Cell_Lines', team: TEAM, created_by: U).tap do |r|
  r.team_assignments.find_or_create_by!(team: TEAM) { |a| a.user_role = UserRole.find_predefined_normal_user_role; a.assigned_by = U; a.assigned = :manually }
end
lots = inventory.tap { |inv| inv.repo.update!(name: 'Cell_Lots') }
passage = RepositoryColumn.create!(repository: lots.repo, name: 'Passage', data_type: 'RepositoryTextValue', created_by: U)
line = ->(name) { RepositoryRow.create!(repository: lines, name: name, created_by: U, last_modified_by: U) }
link = ->(child, *parents) { parents.each { |p| RepositoryRowConnection.create!(parent: p, child: child, created_by: U, last_modified_by: U) } }
lot = lambda do |vials, p, name, *parents|
  item(lots, vials, name: name).tap { |row| RepositoryCell.create_with_value!(row, passage, p, U); link.(row, *parents) }
end
a = line.('QA browser line A'); b = line.('QA browser line B')
lot.(9, 'P2', 'QA browser lot A1', a); lot.(3, 'P7', 'QA browser lot A2', a); lot.(5, 'P3', 'QA browser pooled lot', a, b)
(1..22).each { |n| line.(format('QA browser filler %02d', n)) }
File.write(Rails.root.join('tmp/obt-nested-rows.json'),
           { email: U.email, password: PASSWORD, lines: lines.id, lots: lots.repo.id, a: a.id, b: b.id }.to_json, perm: 0o600)
puts 'fixtures ready'
