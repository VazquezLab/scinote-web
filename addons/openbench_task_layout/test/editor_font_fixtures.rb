# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Fixture for test/editor_font_check.js: a disposable synthetic project with one task whose saved Notes (description, shown by the
# Notes fallback) and one protocol step text contain regular, bold, italic and bold italic text plus a Powerline glyph (U+E0B0), and
# a protocol description, a step TABLE and a result (text + table) whose cells hold medium-length text (their auto column widths
# differ between SciNote's font and the editor font, so a grid measured with the wrong font is detectable), a synthetic protocol
# TEMPLATE (team protocols) with one table step and a synthetic INVENTORY with one item (both outside the project: their ids are in
# the state file and cleanup destroys them), and
# a synthetic team member who is only a VIEWER of that project (read-only Notes; one per fixture project: e-mail
# obt-font-viewer-p<project id>-<random>@example.invalid, random password written ONLY to
# .trial/secrets/obt_font_viewer_password_p<project id>, mode 600), and a shareable link of the task. Setup records the ids it
# created in tmp/obt_font_fixture_p<project id>.json (git-ignored, written atomically inside the setup transaction); cleanup deletes
# exactly those (viewer by id, its password
# file, then the project) and removes the state file last, so an interrupted cleanup can simply be run again.
# Run: .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/editor_font_fixtures.rb        -> PROJECT=<id> TASK=<id>
#      .trial/bin/app.sh env OBT_CLEANUP=<project id> bin/rails runner <this file>   removes the project, everything in it and the
#      viewer user.
require 'securerandom'
Rails.logger.level = Logger::WARN
ActiveRecord::Base.logger = nil
admin = User.find_by!(email: 'admin@example.org')
team = admin.teams.first
PREFIX = 'OBT QA Editor font '
pwfile = ->(pid) { Rails.root.join(".trial/secrets/obt_font_viewer_password_p#{pid}") }
statefile = ->(pid) { Rails.root.join("tmp/obt_font_fixture_p#{pid}.json") }
# atomic (write a temp file, then rename): the state file is never torn
write_state = ->(pid, h) { tmp = "#{statefile.call(pid)}.tmp"; File.write(tmp, JSON.generate(h)); File.rename(tmp, statefile.call(pid)) }
if (pid = ENV['OBT_CLEANUP'].presence)
  # the state file, or its temp file if setup stopped between write and rename; never run this while that setup is still running
  file = [statefile.call(pid), "#{statefile.call(pid)}.tmp"].find { |f| File.exist?(f) }
  abort "no fixture state #{statefile.call(pid)}" unless file
  st = JSON.parse(File.read(file))
  abort 'state does not match the project id' unless st['project_id'].to_s == pid.to_s
  project = Project.find_by(id: pid)
  abort 'not a synthetic check project' if project && !project.name.start_with?(PREFIX)
  User.find_by(id: st['viewer_id'])&.destroy! if st['viewer_id']
  if st['template_id'] && (tpl = Protocol.find_by(id: st['template_id']))
    abort 'not a synthetic template' unless tpl.name.to_s.start_with?(PREFIX)
    tpl.destroy!
  end
  if st['inventory_id'] && (inv = Repository.find_by(id: st['inventory_id']))
    abort 'not a synthetic inventory' unless inv.name.to_s.start_with?(PREFIX)
    inv.destroy!
  end
  File.delete(pwfile.call(pid)) if File.exist?(pwfile.call(pid))
  task_ids = []
  if project
    exp_ids = Experiment.where(project_id: project.id).pluck(:id)
    task_ids = MyModule.where(experiment_id: exp_ids).pluck(:id)
    OpenbenchTaskLayout::NoteDoc.where(my_module_id: task_ids).delete_all
    OpenbenchTaskLayout::NoteVersion.where(my_module_id: task_ids).delete_all
    Activity.where(project_id: project.id).delete_all
    MyModule.where(id: task_ids).find_each(&:destroy!)
    Experiment.where(id: exp_ids).find_each(&:destroy!)
    project.destroy!
  end
  [statefile.call(pid), "#{statefile.call(pid)}.tmp"].each { |f| File.delete(f) if File.exist?(f) }   # last: re-runnable until here
  puts "cleaned #{pid}: tasks #{task_ids}"
  exit!(0)
end
TABLE = { data: [['Synthetic reagent', 'Volume per sample (uL)', 'Notes 0O1lI'],
                 ['Buffer alpha beta', '12.5', 'mix gently before use'],
                 ['Enzyme mix gamma', '0.75', 'keep on ice at all times'],
                 ['Water nuclease free', '6.75', 'room temperature is fine']] }.to_json
# a longer and wider step table (40 rows, 12 columns): the grid geometry check scrolls past the first screen and to the right after
# the late font load (columns off-screen at that moment)
LONG_TABLE = { data: [['Synthetic sample', 'Volume (uL)', 'Comment 0O1lI'] + (4..12).map { |c| "Synthetic column #{c} heading"}] +
                     (1..39).map do |i|
                       ["Synthetic sample #{i}", format('%.2f', i * 0.25), i.even? ? 'mix gently before use' : 'on ice'] +
                         (4..12).map { |c| "value #{i}-#{c} synthetic text" }
                     end }.to_json
# code formatting inside rich text (core styles pre/code with its own monospace stack and sizes)
CODE_SAMPLE = '<pre>pre sample 0O1lI {}</pre><p>inline <code>code sample</code></p>'
SAMPLE = '<p>Plain sample text 0O1lI <strong>bold sample</strong> <em>italic sample</em> ' \
         '<strong><em>bold italic sample</em></strong> powerline &#xE0B0;</p>'
# One transaction: a setup that stops midway leaves no records; the state file (written as soon as each id exists, before commit)
# may then name rolled-back ids, which cleanup skips.
out = []   # printed only after the commit
ActiveRecord::Base.transaction do
  project = Project.create!(name: "#{PREFIX}#{Time.now.to_i}", team: team, created_by: admin, visibility: :hidden)
  write_state.call(project.id, project_id: project.id)
  exp = Experiment.create!(name: 'OBT QA editor font', project: project, created_by: admin, last_modified_by: admin)
  task = MyModule.create!(name: 'OBT QA editor font', experiment: exp, created_by: admin, last_modified_by: admin, x: 0, y: 0,
                          description: SAMPLE)
  protocol = task.protocol || task.protocols.first
  protocol.update!(description: SAMPLE + CODE_SAMPLE)
  step = Step.create!(protocol: protocol, name: 'OBT QA font step', position: 0, user: admin, last_modified_by: admin, completed: false)
  text = step.step_texts.create!(text: SAMPLE + CODE_SAMPLE, last_modified_by: admin)
  StepOrderableElement.create!(step: step, orderable: text, position: 0)
  step_table = step.step_tables.create!(table: Table.new(name: 'OBT QA font table', contents: LONG_TABLE, metadata: {}, created_by: admin,
                                                         team: team))
  StepOrderableElement.create!(step: step, orderable: step_table, position: 1)
  result = Result.create!(name: 'OBT QA font result', my_module: task, user: admin, last_modified_by: admin)
  result_text = ResultText.create!(result: result, text: SAMPLE + CODE_SAMPLE, name: 'OBT QA font result text', last_modified_by: admin)
  ResultOrderableElement.create!(result_id: result.id, orderable: result_text, position: 0)
  result_table = ResultTable.create!(result: result,
                                     table: Table.new(name: 'OBT QA font result table', contents: TABLE, metadata: {},
                                                      created_by: admin, team: team))
  ResultOrderableElement.create!(result_id: result.id, orderable: result_table, position: 1)
  template = Protocol.create!(name: "#{PREFIX}template #{Time.now.to_i}", team: team, protocol_type: :in_repository_draft,
                              added_by: admin, last_modified_by: admin)
  write_state.call(project.id, project_id: project.id, template_id: template.id)
  tstep = Step.create!(protocol: template, name: 'OBT QA font template step', position: 0, user: admin, last_modified_by: admin,
                       completed: false)
  ttable = tstep.step_tables.create!(table: Table.new(name: 'OBT QA font template table', contents: TABLE, metadata: {},
                                                      created_by: admin, team: team))
  StepOrderableElement.create!(step: tstep, orderable: ttable, position: 0)
  inventory = Repository.create!(name: "#{PREFIX}inventory #{Time.now.to_i}", team: team, created_by: admin)
  write_state.call(project.id, project_id: project.id, template_id: template.id, inventory_id: inventory.id)
  RepositoryRow.create!(repository: inventory, name: 'Synthetic item 0O1lI alpha', created_by: admin, last_modified_by: admin)
  viewer_email = "obt-font-viewer-p#{project.id}-#{SecureRandom.hex(4)}@example.invalid"
  pw = "Aa1!#{SecureRandom.hex(10)}"
  viewer = User.new(full_name: 'Vera Viewer', initials: 'VV', email: viewer_email, password: pw, password_confirmation: pw)
  viewer.skip_confirmation! if viewer.respond_to?(:skip_confirmation!)
  viewer.confirmed_at ||= Time.current
  viewer.save!(validate: false)
  write_state.call(project.id, project_id: project.id, template_id: template.id, inventory_id: inventory.id, viewer_id: viewer.id)
  UserAssignment.create!(user: viewer, assignable: team, user_role: UserRole.find_by!(name: 'Viewer'), assigned: :manually, assigned_by: admin)
  viewer.update_columns(current_team_id: team.id)
  [project, exp, task].each do |obj|
    ua = UserAssignment.find_or_initialize_by(user: viewer, assignable: obj)
    ua.update!(user_role: UserRole.find_by!(name: 'Viewer'), assigned: :manually, assigned_by: admin, team: team)
  end
  File.open(pwfile.call(project.id), 'w', 0o600) { |f| f.write(pw) }
  # a shareable link for the task (as core's MyModuleShareableLinksController#create): the check visits its public protocol page
  # (layouts/shareable_links) to prove the Turbolinks-tracked style matches across layouts. Removed with the task.
  task.create_shareable_link!(uuid: task.signed_id(expires_in: 999.years), team: task.team, created_by: admin)
  h = Object.new.extend(Canaid::Helpers::PermissionsHelper)
  out << "viewer_can_read=#{h.can_read_my_module?(viewer, task)} viewer_can_edit=#{h.can_manage_my_module?(viewer, task)}"
  out << "PROJECT=#{project.id} TASK=#{task.id} STEP=#{step.id} STEP_TEXT=#{text.id} RESULT=#{result.id} " \
         "TEMPLATE=#{template.id} INVENTORY=#{inventory.id}"
  out << "VIEWER_EMAIL=#{viewer_email} VIEWER_PASSWORD_FILE=#{pwfile.call(project.id)}"
end
puts out
$stdout.flush
exit!(0)   # after the transaction block: exit! skips at_exit hooks, and inside the block it would also skip the commit
