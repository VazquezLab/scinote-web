# SPDX-License-Identifier: MPL-2.0
# UI test fixtures through core's REAL flows. Usage (dev stack + worker running):
#   .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/test/ui_fixtures.rb setup|teardown
# setup: inventories "OBT UI Plasmids" (all team members, Viewer) + "OBT UI Private" (owner only), and a team member user
# whose random password is written ONLY to .trial/secrets/obt_ui_member_password (mode 600). teardown removes all of it.
require 'securerandom'
include Warden::Test::Helpers
Warden.test_mode!
ActionController::Base.allow_forgery_protection = false
ActiveRecord.query_transformers.delete(ActiveRecord::QueryLogs) if defined?(ActiveRecord::QueryLogs)
Rails.logger.level = Logger::WARN
ActiveRecord::Base.logger = nil
PWFILE = Rails.root.join('.trial/secrets/obt_ui_member_password')
team = Team.first; admin = User.first

def purge
  Repository.where('name LIKE ?', 'OBT UI %').find_each { |r| (r.destroy rescue puts("purge repo: #{$!.message.lines.first}")) }
  User.where('email LIKE ?', 'obt-ui-%@example.invalid').find_each { |u| (u.destroy rescue puts("purge user: #{$!.message.lines.first}")) }
  File.delete(PWFILE) if File.exist?(PWFILE)
end

case ARGV.first
when 'setup'
  purge
  pw = "Aa1!#{SecureRandom.hex(10)}"
  member = User.new(full_name: 'Morgan Member', initials: 'MM', email: "obt-ui-member@example.invalid", password: pw, password_confirmation: pw)
  member.skip_confirmation! if member.respond_to?(:skip_confirmation!)
  member.confirmed_at ||= Time.current
  member.save!(validate: false)
  UserAssignment.create!(user: member, assignable: team, user_role: UserRole.find_by(name: 'User'), assigned: :manually, assigned_by: admin)
  member.update_columns(current_team_id: team.id)
  File.open(PWFILE, 'w', 0o600) { |f| f.write(pw) }
  s = ActionDispatch::Integration::Session.new(Rails.application); s.host! 'localhost'; login_as(admin, scope: :user)
  s.post "/teams/#{team.id}/repositories", params: { repository: { name: 'OBT UI Plasmids', default_public_user_role_id: UserRole.find_by(name: 'Viewer').id } }
  s.post "/teams/#{team.id}/repositories", params: { repository: { name: 'OBT UI Private' } }
  shared = Repository.find_by!(name: 'OBT UI Plasmids'); priv = Repository.find_by!(name: 'OBT UI Private')
  %w(pUC19 pET-28a pLenti-GFP pX330 pcDNA3.1 pGEX-4T1).each { |n| shared.repository_rows.create!(name: "Plasmid #{n}", created_by: admin, last_modified_by: admin) }
  %w(alpha beta).each { |n| priv.repository_rows.create!(name: "PRIVATE-CONFIDENTIAL plasmid #{n}", created_by: admin, last_modified_by: admin) }
  h = Object.new.extend(Canaid::Helpers::PermissionsHelper)
  deadline = Time.now + 90
  sleep 1 until h.can_read_repository?(User.find(member.id), Repository.find(shared.id)) || Time.now > deadline
  puts "SETUP shared=#{shared.id} private=#{priv.id} member_can_read_shared=#{h.can_read_repository?(User.find(member.id), Repository.find(shared.id))} member_can_read_private=#{h.can_read_repository?(User.find(member.id), Repository.find(priv.id))}"
when 'teardown'
  purge
  puts "TEARDOWN users=#{User.count} repos=#{Repository.count} rows=#{RepositoryRow.count} pwfile=#{File.exist?(PWFILE)}"
else
  puts 'usage: setup|teardown'
end
