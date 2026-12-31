# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Synthetic records for home_dashboards_browser_check.js, in a development copy of the database (never the lab's data).
# Writes sign-in and ids to tmp/obt-home-browser.json (mode 0600). The app must run with OBT_PI_USER_IDS naming the admin.
abort 'development only' unless Rails.env.development?

u = User.find_by!(email: 'admin@example.org')
team = u.teams.find(u.current_team_id || u.teams.first.id)
tag = SecureRandom.alphanumeric(4)
repo = Repository.create!(name: "QA Home #{tag}", team: team, created_by: u)
repo.team_assignments.find_or_create_by!(team: team) { |a| a.user_role = UserRole.find_predefined_normal_user_role; a.assigned_by = u; a.assigned = :manually }
column = ->(name, type, **extra) { RepositoryColumn.create!(repository: repo, name: name, data_type: type, created_by: u, **extra) }
stock = column.('Stock', 'RepositoryStockValue', metadata: { decimals: '2' })
vial = RepositoryStockUnitItem.create!(repository_column: stock, data: 'vial', created_by: u, last_modified_by: u)
vendor = column.('Vendor', 'RepositoryTextValue')
expires = column.('Expires', 'RepositoryDateValue')
item = lambda do |name, amount|
  row = RepositoryRow.create!(repository: repo, name: "#{name} #{tag}", created_by: u, last_modified_by: u)
  RepositoryStockValue.create!(amount: amount, repository_stock_unit_item: vial, created_by: u, last_modified_by: u,
                               repository_cell_attributes: { repository_row: row, repository_column: stock })
  RepositoryRow.find(row.id)
end
parent = item.('QA Parent', 1)
source = item.('QA Source', 5)
RepositoryCell.create_with_value!(source, vendor, 'QA vendor', u)
RepositoryCell.create_with_value!(source, expires, (Date.current + 3).iso8601, u)
source.parent_connections.create!(parent: parent, created_by: u, last_modified_by: u)
source.repository_stock_value.update!(low_stock_threshold: 8)
OpenbenchTaskLayout::Monitoring.set!(source, true, u)
box = StorageLocation.create!(name: "QA Home box #{tag}", team: team, created_by: u, container: true, metadata: { display_type: 'grid', dimensions: [3, 3] })
StorageLocationRepositoryRow.create!(repository_row: parent, storage_location: box, metadata: { position: [1, 1] }, created_by: u)
CalendarEvent.create!(name: "QA service #{tag}", subject: source, team: team, created_by: u, event_type: 'equipment_booking', event_sub_type: 'maintenance',
                      start_date: Date.current + 2, end_date: Date.current + 2)
File.write(Rails.root.join('tmp/obt-home-browser.json'), { email: u.email, password: ENV.fetch('ADMIN_PASSWORD'), member: u.id, tag: tag, repo: repo.id,
                                                          source: source.id, box: box.id }.to_json, perm: 0o600)
puts 'fixtures ready'
