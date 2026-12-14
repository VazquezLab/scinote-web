# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Fixture for the Notes toolbar / callout checks (plan-v34, .trial/plans/notes-toolbar): a disposable synthetic project with one task
# (empty note) and a synthetic team member who is only a VIEWER of that project (random password written ONLY to
# .trial/secrets/obt_v23_viewer_password, mode 600).
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/notes_toolbar_v23_fixtures.rb   -> PROJECT=<id> TASK=<id>
#      .trial/bin/app.sh env OBT_CLEANUP=<project id> bin/rails runner <this file>   removes the project, its tasks, note state, images
#      and the viewer user.
require 'securerandom'
Rails.logger.level = Logger::WARN
ActiveRecord::Base.logger = nil
admin = User.find_by!(email: 'admin@example.org')
team = admin.teams.first
PWFILE = Rails.root.join('.trial/secrets/obt_v23_viewer_password')
VIEWER_EMAIL = 'obt-v23-viewer@example.invalid'
if (pid = ENV['OBT_CLEANUP'].presence)
  project = Project.find_by(id: pid)
  abort 'not a synthetic check project' unless project&.name&.start_with?('OBT QA Toolbar ')
  exp_ids = Experiment.where(project_id: project.id).pluck(:id)
  task_ids = MyModule.where(experiment_id: exp_ids).pluck(:id)
  OpenbenchTaskLayout::NoteDoc.where(my_module_id: task_ids).delete_all
  OpenbenchTaskLayout::NoteVersion.where(my_module_id: task_ids).delete_all
  TinyMceAsset.where(object_type: 'MyModule', object_id: task_ids).find_each(&:destroy)
  Activity.where(project_id: project.id).delete_all
  MyModule.where(id: task_ids).find_each(&:destroy!)
  Experiment.where(id: exp_ids).find_each(&:destroy!)
  project.destroy!
  User.where(email: VIEWER_EMAIL).find_each { |u| (u.destroy rescue puts("viewer: #{$!.message.lines.first}")) }
  File.delete(PWFILE) if File.exist?(PWFILE)
  puts "cleaned #{pid}: tasks #{task_ids}"
  exit!(0)
end
project = Project.create!(name: "OBT QA Toolbar #{Time.now.to_i}", team: team, created_by: admin, visibility: :hidden)
exp = Experiment.create!(name: 'OBT QA toolbar', project: project, created_by: admin, last_modified_by: admin)
task = MyModule.create!(name: 'OBT QA toolbar', experiment: exp, created_by: admin, last_modified_by: admin, x: 0, y: 0, description: '')
User.where(email: VIEWER_EMAIL).find_each(&:destroy)
pw = "Aa1!#{SecureRandom.hex(10)}"
viewer = User.new(full_name: 'Val Viewer', initials: 'VV', email: VIEWER_EMAIL, password: pw, password_confirmation: pw)
viewer.skip_confirmation! if viewer.respond_to?(:skip_confirmation!)
viewer.confirmed_at ||= Time.current
viewer.save!(validate: false)
UserAssignment.create!(user: viewer, assignable: team, user_role: UserRole.find_by!(name: 'Viewer'), assigned: :manually, assigned_by: admin)
viewer.update_columns(current_team_id: team.id)
UserAssignments::PropagateAssignmentJob.perform_now(team) rescue nil
[project, exp, task].each do |obj|
  ua = UserAssignment.find_or_initialize_by(user: viewer, assignable: obj)
  ua.update!(user_role: UserRole.find_by!(name: 'Viewer'), assigned: :manually, assigned_by: admin, team: team)
end
File.open(PWFILE, 'w', 0o600) { |f| f.write(pw) }
h = Object.new.extend(Canaid::Helpers::PermissionsHelper)
puts "PROJECT=#{project.id} TASK=#{task.id} viewer_can_read=#{h.can_read_my_module?(viewer, task)} viewer_can_edit=#{h.can_manage_my_module?(viewer, task)}"
$stdout.flush
exit!(0)
