# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic records for vials_browser_check.js. Run through .trial/bin/guards.sh with KEEP=1 (disposable copies only).
load File.expand_path('inventory_helpers.rb', __dir__)
Repository.where('LOWER(TRIM(name)) IN (?)', %w(cell_lines cell_lots)).each { |r| r.update_columns(name: "old #{r.id}") }
LINES, LOTS, OTHER = Array.new(3) { inventory }
LINES.repo.update!(name: 'Cell_Lines'); LOTS.repo.update!(name: 'Cell_Lots')
COLS = %w(Passage Owner Status).to_h { |n| [n, RepositoryColumn.create!(repository: LOTS.repo, name: n, data_type: 'RepositoryTextValue', created_by: U)] }
line = item(LINES, nil, name: 'QA Line one'); empty = item(LINES, nil, name: 'QA Line empty'); plain = item(OTHER, 5, name: 'QA Plain item')
box = StorageLocation.create!(name: 'QA LN2 Box 3', team: TEAM, created_by: U, container: true, metadata: { display_type: 'grid', dimensions: [10, 10] })
[['QA_F01', 9, 'P12', 'QA Ana'], ['QA_F02', 5, 'P12', 'QA Ben'], ['QA_F03', 3, 'P3', 'QA Ana', 'Hold']].each_with_index do |(name, n, passage, owner, status), i|
  lot = item(LOTS, n, name: name)
  { 'Passage' => passage, 'Owner' => owner, 'Status' => status }.each { |c, v| RepositoryCell.create_with_value!(lot, COLS[c], v, U) if v }
  RepositoryRowConnection.create!(parent: line, child: lot, created_by: U, last_modified_by: U)
  n.times { |k| StorageLocationRepositoryRow.create!(repository_row: lot, storage_location: box, created_by: U, metadata: { position: [i + 1, k + 1] }) }
end
t = task; wait_for { UserAssignment.exists?(assignable: t, user: U) }
tok = "[#QA /repositories/1/repository_rows/#{plain.id}~rep_item~#{line.id.base62_encode}]"
OpenbenchTaskLayout.with_note_writer { t.update!(description: "<p>Thawed #{tok} today</p>") }
step = t.protocol.steps.create!(name: 'QA Step', position: 0, completed: false, user: U, last_modified_by: U)
text = step.step_texts.create!(text: "<p>Seed #{tok}</p>", name: 'text'); step.step_orderable_elements.create!(position: 0, orderable: text)
File.write(Rails.root.join('tmp/obt-vials-browser.json'), { email: U.email, password: PASSWORD, lines: LINES.repo.id, other: OTHER.repo.id, task: t.id,
  mention: "obt_item=#{line.id}-#{line.id.base62_encode}&obt_text=#{text.id}&step_id=#{step.id}" }.to_json, perm: 0o600)
puts 'fixtures ready'
