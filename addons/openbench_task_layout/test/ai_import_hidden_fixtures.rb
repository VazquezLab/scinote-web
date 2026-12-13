# SPDX-License-Identifier: MPL-2.0
# Fixtures for test/ai_import_hidden_check.js (normal team member). Usage (dev stack + jobs worker running):
#   .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/ai_import_hidden_fixtures.rb setup|teardown
# setup: a team member "Avery Member" (team role "User"; random password written ONLY to .trial/secrets/obt_ai_member_password,
# mode 600) and a disposable project "OBT AI Hidden" (created by the admin, member assigned as "User") with one experiment and task.
# Prints "SETUP task=<id>". The ids it creates go to tmp/obt_ai_hidden_fixture.json; teardown deletes exactly those. Seeded data is not touched.
ActiveRecord.query_transformers.delete(ActiveRecord::QueryLogs) if defined?(ActiveRecord::QueryLogs)
Rails.logger.level = Logger::WARN
ActiveRecord::Base.logger = nil
require 'securerandom'
PWFILE = Rails.root.join('.trial/secrets/obt_ai_member_password')
STATE = Rails.root.join('tmp/obt_ai_hidden_fixture.json') # ids of the records setup created; teardown deletes exactly those
EMAIL = 'obt-ai-member@example.invalid'
PROJECT = 'OBT AI Hidden'
team = Team.first
admin = User.find_by!(email: 'admin@example.org')

def state
  File.exist?(STATE) ? JSON.parse(File.read(STATE)) : {}
end

def remember(key, id) # atomic replace: a failed write never loses the ids recorded before
  tmp = "#{STATE}.tmp"
  File.write(tmp, JSON.generate(state.merge(key => id)))
  File.rename(tmp, STATE)
end

# The state file is kept (and the run aborts) unless every recorded record is gone, so a failed deletion can be retried.
def purge
  s = state
  Project.where(id: s['project']).find_each(&:destroy!)
  User.where(id: s['user']).find_each(&:destroy!)
  File.delete(STATE) if File.exist?(STATE)
  File.delete(PWFILE) if File.exist?(PWFILE)
rescue StandardError => e
  abort("PURGE FAILED (state kept in #{STATE}): #{e.class}: #{e.message.lines.first}")
end

def permissions_now(h, member, team, task)
  m = User.find(member.id)
  m.permission_team = team
  { create_template: h.can_create_protocols_in_repository?(m, team),
    manage_task_protocol: h.can_manage_protocol_in_module?(m, MyModule.find(task.id).protocol) }
end

case ARGV.first
when 'setup'
  purge
  abort("SETUP FAILED: a user #{EMAIL} exists that this fixture did not create") if User.exists?(email: EMAIL)
  pw = "Aa1!#{SecureRandom.hex(10)}"
  member = User.new(full_name: 'Avery Member', initials: 'AM', email: EMAIL, password: pw, password_confirmation: pw)
  member.skip_confirmation! if member.respond_to?(:skip_confirmation!)
  member.confirmed_at ||= Time.current
  # create + record in one transaction: if the state file cannot be written, the record is rolled back
  ActiveRecord::Base.transaction { member.save!(validate: false); remember('user', member.id) }
  normal = UserRole.find_predefined_normal_user_role
  UserAssignment.create!(user: member, assignable: team, team: team, user_role: normal, assigned: :manually, assigned_by: admin)
  member.update_columns(current_team_id: team.id)
  File.open(PWFILE, 'w', 0o600) { |f| f.write(pw) }
  project = ActiveRecord::Base.transaction do
    Project.create!(name: PROJECT, team: team, visibility: :hidden, created_by: admin, last_modified_by: admin).tap { |pr| remember('project', pr.id) }
  end
  UserAssignment.create!(user: member, assignable: project, team: team, user_role: normal, assigned: :manually, assigned_by: admin)
  experiment = Experiment.create!(name: 'OBT AI Hidden experiment', project: project, created_by: admin, last_modified_by: admin)
  task = MyModule.create!(name: 'OBT AI Hidden task', experiment: experiment, x: 0, y: 0, workflow_order: 0,
                          created_by: admin, last_modified_by: admin)
  h = Object.new.extend(Canaid::Helpers::PermissionsHelper)
  # rails runner runs inside the executor (query cache on): read fresh rows on every poll.
  checks = lambda do
    ActiveRecord::Base.uncached { permissions_now(h, member, team, task) }
  end
  deadline = Time.now + 180
  sleep 1 until checks.call.values.all? || Time.now > deadline
  missing = checks.call.reject { |_, ok| ok }.keys
  abort("SETUP FAILED: member lacks #{missing.join(', ')}") if missing.any?
  puts "SETUP task=#{task.id}"
when 'teardown'
  ids = state
  purge
  puts "TEARDOWN project=#{Project.where(id: ids['project']).count} user=#{User.where(id: ids['user']).count} pwfile=#{File.exist?(PWFILE)}"
else
  puts 'usage: setup|teardown'
end
