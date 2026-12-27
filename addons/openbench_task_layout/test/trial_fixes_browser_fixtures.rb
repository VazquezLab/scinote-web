# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Fixture for trial_fixes_browser_check.js (fixes found in the 2026-12 agent trial): a synthetic hidden project with one task, and a
# synthetic inventory with Stock, Owner, In use since, In use by and two items. Writes the ids to tmp/obt-trial-fixes.json (mode 600).
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/trial_fixes_browser_fixtures.rb
#      .trial/bin/app.sh env OBT_CLEANUP=1 bin/rails runner <this file>   removes every project and inventory this fixture made
ActiveRecord::Base.logger = nil
PREFIX = 'OBT QA Trial fixes '
admin = User.find_by!(email: 'admin@example.org')
team = admin.teams.first
DATA = Rails.root.join('tmp/obt-trial-fixes.json')

if ENV['OBT_CLEANUP'].present?
  Project.where('name LIKE ?', "#{PREFIX}%").find_each do |project|
    exp_ids = Experiment.where(project_id: project.id).pluck(:id)
    task_ids = MyModule.where(experiment_id: exp_ids).pluck(:id)
    OpenbenchTaskLayout::NoteDoc.where(my_module_id: task_ids).delete_all
    OpenbenchTaskLayout::NoteVersion.where(my_module_id: task_ids).delete_all
    TinyMceAsset.where(object_type: 'MyModule', object_id: task_ids).find_each(&:destroy)
    Result.where(my_module_id: task_ids).find_each(&:destroy!)
    Activity.where(project_id: project.id).delete_all
    MyModule.where(id: task_ids).find_each(&:destroy!)
    Experiment.where(id: exp_ids).find_each(&:destroy!)
    project.destroy!
  end
  Repository.where('name LIKE ?', "#{PREFIX}%").find_each do |repo|
    OpenbenchTaskLayout::ItemMonitoring.where(item_id: repo.repository_rows.select(:id)).delete_all
    repo.repository_rows.each { |r| r.repository_cells.destroy_all }
    repo.destroy!
  end
  File.delete(DATA) if File.exist?(DATA)
  puts 'cleaned'
  exit!(0)
end

stamp = Time.now.to_i
project = Project.create!(name: "#{PREFIX}#{stamp}", team: team, created_by: admin, visibility: :hidden)
exp = Experiment.create!(name: 'OBT QA trial fixes', project: project, created_by: admin, last_modified_by: admin)
task = MyModule.create!(name: 'OBT QA trial fixes', experiment: exp, created_by: admin, last_modified_by: admin, x: 0, y: 0, description: '')

repo = Repository.create!(name: "#{PREFIX}#{stamp}", team: team, created_by: admin)
repo.team_assignments.find_or_create_by!(team: team) { |a| a.user_role = UserRole.find_predefined_normal_user_role; a.assigned_by = admin; a.assigned = :manually }
stock = RepositoryColumn.create!(repository: repo, name: 'Stock', data_type: 'RepositoryStockValue', created_by: admin, metadata: { decimals: '0' })
bottle = RepositoryStockUnitItem.create!(repository_column: stock, data: 'bottle', created_by: admin, last_modified_by: admin)
mg = RepositoryStockUnitItem.create!(repository_column: stock, data: 'mg', created_by: admin, last_modified_by: admin)
%w(Owner).each { |n| RepositoryColumn.create!(repository: repo, name: n, data_type: 'RepositoryListValue', created_by: admin) }
RepositoryColumn.create!(repository: repo, name: 'In use since', data_type: 'RepositoryDateValue', created_by: admin)
RepositoryColumn.create!(repository: repo, name: 'In use by', data_type: 'RepositoryListValue', created_by: admin)
mk = lambda do |name, amount|
  row = RepositoryRow.create!(repository: repo, name: name, created_by: admin, last_modified_by: admin)
  RepositoryStockValue.create!(amount: amount, repository_stock_unit_item: bottle, created_by: admin, last_modified_by: admin,
                               repository_cell_attributes: { repository_row: row, repository_column: stock })
  row
end
bottle_row = mk.call('QA trial bottle', 3)
reagent = mk.call('QA trial reagent', 5)
RepositoryRow.find(reagent.id).repository_stock_value.update!(repository_stock_unit_item: mg)
needle = mk.call("QA needle #{stamp} lot EX-QA-9#{stamp % 1000}", 1)

File.open(DATA, 'w', 0o600) do |f|
  f.write({ project: project.id, task: task.id, inventory: repo.id, inventory_name: repo.name, bottle: bottle_row.id, reagent: reagent.id, needle: needle.id,
            needle_name: needle.name, admin_name: admin.full_name }.to_json)
end
puts "PROJECT=#{project.id} TASK=#{task.id} INVENTORY=#{repo.id} DATA=#{DATA}"
$stdout.flush
exit!(0)
