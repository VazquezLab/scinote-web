# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Data for the browser check of the guards' messages; run with KEEP=1 .trial/bin/guards.sh <this file> (disposable copy only).
# Prints one JSON line with the ids and a throwaway password for the copy.
abort 'disposable copies only' unless ActiveRecord::Base.connection_db_config.database == 'scinote_obt_guards'
u = User.find_by!(email: 'admin@example.org')
password = "#{SecureRandom.alphanumeric(16)}aA1!"
u.update!(password: password, current_team_id: u.teams.first.id)
repo = Repository.create!(name: 'QA Browser inventory', team: u.teams.first, created_by: u)
col = RepositoryColumn.create!(repository: repo, name: 'Stock', data_type: 'RepositoryStockValue', created_by: u, metadata: { decimals: '0' })
vial = RepositoryStockUnitItem.create!(repository_column: col, data: 'vial', created_by: u, last_modified_by: u)
items = %w(Alpha Beta Gamma).map do |name|
  row = RepositoryRow.create!(repository: repo, name: "QA #{name}", created_by: u, last_modified_by: u)
  RepositoryStockValue.create!(amount: 10, repository_stock_unit_item: vial, created_by: u, last_modified_by: u,
                               repository_cell_attributes: { repository_row: row, repository_column: col })
  row
end
RepositoryRow.create!(repository: repo, name: 'QA Empty', created_by: u, last_modified_by: u)
exp = Experiment.create!(name: 'QA Browser', created_by: u, last_modified_by: u,
                         project: Project.create!(name: 'QA Browser', team: u.teams.first, created_by: u))
task = MyModule.create!(name: 'QA Browser task', experiment: exp, created_by: u, last_modified_by: u, x: 0, y: 0)
items.each { |row| task.my_module_repository_rows.create!(repository_row: row, assigned_by: u) }
consume = lambda do |row|
  value = RepositoryRow.find(row.id).repository_stock_value
  task.my_module_repository_rows.find_by!(repository_row: row).consume_stock(u, 2, nil, revision: OpenbenchTaskLayout::StockGuards.revision(value.id))
end
consume.call(items[1])
gone = Repository.create!(name: 'QA Archived inventory', team: u.teams.first, created_by: u)
gcol = RepositoryColumn.create!(repository: gone, name: 'Stock', data_type: 'RepositoryStockValue', created_by: u, metadata: { decimals: '0' })
grow = RepositoryRow.create!(repository: gone, name: 'QA Old', created_by: u, last_modified_by: u)
RepositoryStockValue.create!(amount: 3, created_by: u, last_modified_by: u, repository_cell_attributes: { repository_row: grow, repository_column: gcol })
task.my_module_repository_rows.create!(repository_row: grow, assigned_by: u)
consume.call(grow)
gone.archive!(u)
puts({ password: password, repo: repo.id, col: col.id, items: items.map(&:id), task: task.id, archived: gone.id }.to_json)
