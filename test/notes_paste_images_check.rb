# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Fixture for test/notes_paste_images_check.js (bugs-codex/notes-silently-discards-pasted-screenshots.md): a disposable synthetic project with
# one task whose note is "Synthetic gel notes." and one PNG image owned by the task (its token is printed: the browser check pastes it the
# way the editor copies a task image).
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/notes_paste_images_check.rb   -> PROJECT=<id> TASK=<id> TOKEN=<t>
#      OBT_CLEANUP=<project id> ... (same command) removes the project, its task, note state and images.
Rails.logger.level = Logger::WARN
ActiveRecord::Base.logger = nil
admin = User.find_by!(email: 'admin@example.org')
team = admin.teams.first
if (pid = ENV['OBT_CLEANUP'].presence)
  project = Project.find_by(id: pid)
  abort 'not a synthetic check project' unless project&.name&.start_with?('OBT QA Paste Images ')
  exp_ids = Experiment.where(project_id: project.id).pluck(:id)
  task_ids = MyModule.where(experiment_id: exp_ids).pluck(:id)
  OpenbenchTaskLayout::NoteDoc.where(my_module_id: task_ids).delete_all
  OpenbenchTaskLayout::NoteVersion.where(my_module_id: task_ids).delete_all
  TinyMceAsset.where(object_type: 'MyModule', object_id: task_ids).find_each(&:destroy)
  Activity.where(project_id: project.id).delete_all
  MyModule.where(id: task_ids).find_each(&:destroy!)
  Experiment.where(id: exp_ids).find_each(&:destroy!)
  project.destroy!
  puts "cleaned #{pid}: tasks #{task_ids}"
  exit!(0)
end
project = Project.create!(name: "OBT QA Paste Images #{Time.now.to_i}", team: team, created_by: admin)
exp = Experiment.create!(name: 'OBT QA paste images', project: project, created_by: admin, last_modified_by: admin)
task = MyModule.create!(name: 'OBT QA paste images', experiment: exp, created_by: admin, last_modified_by: admin, x: 0, y: 0,
                        description: '<p>Synthetic paste check note.</p>')
png = Base64.decode64('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')
asset = TinyMceAsset.create!(object: task, team: team, estimated_size: png.bytesize, saved: true)
asset.image.attach(io: StringIO.new(png), filename: 'qa-paste.png', content_type: 'image/png')
puts "PROJECT=#{project.id} TASK=#{task.id} TOKEN=#{Base62.encode(asset.id)}"
$stdout.flush
exit!(0)
